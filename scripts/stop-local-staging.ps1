# Stop TransactX Local Staging Stack
param(
    [int]$TimeoutSeconds = 10
)

$ErrorActionPreference = "SilentlyContinue"
$root = (Get-Item $PSScriptRoot\..).FullName
$binDir = Join-Path $root "bin"
$scriptsDir = Join-Path $root "scripts"
$logsDir = Join-Path $root "logs"
$supervisorPidFile = Join-Path $logsDir "supervisor.pid"
$supervisorStopFile = Join-Path $logsDir "supervisor.stop"
$stagingPidsFile = Join-Path $logsDir "staging-pids.json"
$stagingDescendantsFile = Join-Path $logsDir "staging-descendants.json"
$supervisorLockFile = Join-Path $logsDir "supervisor.lock"

. (Join-Path $scriptsDir "lib\supervisor-ack.ps1")

Write-Host "Stopping TransactX Local Staging Stack..."

# Snapshot initial lock owner identity cleanly inside mutex before signaling shutdown
$initialLockInfo = Invoke-WithSupervisorMutex -LockFile $supervisorLockFile -ScriptBlock {
    Read-SupervisorLockInfo -LockFile $supervisorLockFile
}
$stoppedToken = if ($initialLockInfo) { $initialLockInfo.Token } else { "" }

# 1. Signal supervisor to stop cleanly
"stop" | Set-Content $supervisorStopFile

# 2. Wait up to $TimeoutSeconds for supervisor (via supervisor.pid or role=supervisor lock) to terminate
# Note: Get-LockTrackedSupervisorPids explicitly excludes 'launcher' PIDs so operator shells are never targeted.
$trackedSupPids = @(Get-LockTrackedSupervisorPids -PidFile $supervisorPidFile -LockFile $supervisorLockFile -ExpectedToken $stoppedToken)

foreach ($supPid in $trackedSupPids) {
    if (-not (Test-LiveProcessId -ProcessId $supPid)) {
        continue
    }
    Write-Host "Waiting up to $TimeoutSeconds seconds for supervisor (PID $supPid) to exit cleanly..."
    $elapsed = 0
    while ($elapsed -lt $TimeoutSeconds) {
        if (-not (Test-LiveProcessId -ProcessId $supPid)) {
            Write-Host "Supervisor process (PID $supPid) exited cleanly."
            break
        }
        Start-Sleep -Seconds 1
        $elapsed++
    }
    if (Test-LiveProcessId -ProcessId $supPid) {
        Write-Host "Supervisor (PID $supPid) did not exit within $TimeoutSeconds seconds. Forcing tree termination..."
        try {
            Stop-ProcessTreeAndVerify -ProcessId $supPid -TimeoutSeconds 5 | Out-Null
        } catch {
            [Console]::Error.WriteLine("ERROR: Failed to terminate supervisor PID $($supPid): $_")
        }
    }
}

# Refresh supervisor tracking after wait in case launcher handed off to spawned supervisor mid-stop
$refreshedSupPids = @(Get-LockTrackedSupervisorPids -PidFile $supervisorPidFile -LockFile $supervisorLockFile -ExpectedToken $stoppedToken)
foreach ($supPid in $refreshedSupPids) {
    if (($trackedSupPids -notcontains $supPid) -and (Test-LiveProcessId -ProcessId $supPid)) {
        $trackedSupPids += $supPid
        Write-Host "Stopping newly handed-off supervisor PID $supPid..."
        try {
            Stop-ProcessTreeAndVerify -ProcessId $supPid -TimeoutSeconds 5 | Out-Null
        } catch {
            [Console]::Error.WriteLine("ERROR: Failed to terminate supervisor PID $($supPid): $_")
        }
    }
}

# 3. Terminate any remaining child processes and descendants explicitly tracked in staging-pids.json / staging-descendants.json
$unresolvedChildren = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile
foreach ($key in $unresolvedChildren.Keys) {
    $entry = $unresolvedChildren[$key]
    $targetPid = if ($entry.RootPid -gt 0) { $entry.RootPid } else { $entry.DescendantPids[0] }
    Write-Host "Stopping TransactX $key (PID $targetPid and descendants)..."
    try {
        Stop-ProcessTreeAndVerify -ProcessId $targetPid -KnownDescendantPids $entry.DescendantPids -TimeoutSeconds 5 | Out-Null
    } catch {
        [Console]::Error.WriteLine("ERROR: Failed to stop TransactX $key (PID $targetPid): $_")
    }
}

# 4. Terminate any lingering processes whose binary is located specifically in $root\bin
Get-Process | Where-Object {
    try {
        $_.Path -and ($_.Path.StartsWith($binDir, [System.StringComparison]::OrdinalIgnoreCase))
    } catch {
        $false
    }
} | ForEach-Object {
    Write-Host "Stopping lingering repository process $($_.ProcessName) (PID $($_.Id))..."
    try {
        Stop-ProcessTreeAndVerify -ProcessId $_.Id -TimeoutSeconds 5 | Out-Null
    } catch {
        [Console]::Error.WriteLine("ERROR: Failed to stop lingering binary process $($_.Id): $_")
    }
}

# 5. Verify local staging ports (8080, 8081, 8082, 3000) are released
$ports = @(8080, 8081, 8082, 3000)
$occupiedPorts = @()
foreach ($port in $ports) {
    $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
    if ($conn) {
        $occupiedPorts += $port
        [Console]::Error.WriteLine("ERROR: Port $port is still in use by PID $($conn.OwningProcess)!")
    }
}

# 6. Check if supervisor or any staging process/descendant is still running
$lingeringProcesses = @(Get-Process | Where-Object {
    try {
        $_.Path -and ($_.Path.StartsWith($binDir, [System.StringComparison]::OrdinalIgnoreCase))
    } catch {
        $false
    }
})

$lingeringSupervisors = @($trackedSupPids | Where-Object { Test-LiveProcessId -ProcessId $_ })
$lingeringTrackedChildren = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile

if ($occupiedPorts.Count -gt 0 -or $lingeringProcesses.Count -gt 0 -or $lingeringSupervisors.Count -gt 0 -or $lingeringTrackedChildren.Count -gt 0) {
    [Console]::Error.WriteLine("TransactX local staging shutdown INCOMPLETE. Lingering processes: $($lingeringProcesses.Count), lingering tracked children: $($lingeringTrackedChildren.Count), lingering supervisors: $($lingeringSupervisors.Count), occupied ports: $($occupiedPorts -join ', ').")
    exit 1
}

# 7. Clean up supervisor and staging PID/stop/lock files only if ownership still belongs to the stopped generation
$cleaned = Complete-StopScriptOwnershipCleanup -LockFile $supervisorLockFile -StoppedToken $stoppedToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile -LogsDir $logsDir
if (-not $cleaned) {
    Write-Host "Shutdown completed, but lock ownership transferred to a newer active generation; preserved newer generation state files."
}

Write-Host "All TransactX staging ports (8080, 8081, 8082, 3000) verified free."
Write-Host "TransactX local staging shutdown complete."
exit 0
