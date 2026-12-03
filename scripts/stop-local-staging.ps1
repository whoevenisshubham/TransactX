# Stop TransactX Local Staging Stack
param(
    [int]$TimeoutSeconds = 10
)

$ErrorActionPreference = "SilentlyContinue"
$root = (Get-Item $PSScriptRoot\..).FullName
$binDir = (Join-Path $root "bin").TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
$scriptsDir = Join-Path $root "scripts"
$logsDir = Join-Path $root "logs"
$supervisorPidFile = Join-Path $logsDir "supervisor.pid"
$supervisorStopFile = Join-Path $logsDir "supervisor.stop"
$stagingPidsFile = Join-Path $logsDir "staging-pids.json"
$supervisorLockFile = Join-Path $logsDir "supervisor.lock"

. (Join-Path $scriptsDir "lib\supervisor-ack.ps1")

Write-Host "Stopping TransactX Local Staging Stack..."

# 1. Atomically cancel/signal the current generation inside the lifecycle mutex.
$initialLockInfo = Request-SupervisorGenerationCancellation -LockFile $supervisorLockFile -StopFile $supervisorStopFile
$stoppedToken = if ($initialLockInfo) { $initialLockInfo.Token } else { "" }

# 2. Wait up to $TimeoutSeconds for the stopped generation's supervisor or pending launcher to exit/abort cleanly.
# Launcher PIDs are never terminated so an operator's interactive shell is always safe.
$trackedSupPids = @(Get-LockTrackedSupervisorPids -PidFile $supervisorPidFile -LockFile $supervisorLockFile -ExpectedToken $stoppedToken)
$deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)

while ([datetime]::UtcNow -lt $deadline) {
    $refreshed = @(Get-LockTrackedSupervisorPids -PidFile $supervisorPidFile -LockFile $supervisorLockFile -ExpectedToken $stoppedToken)
    foreach ($sp in $refreshed) {
        if ($trackedSupPids -notcontains $sp) {
            $trackedSupPids += $sp
        }
    }

    $liveSups = @($trackedSupPids | Where-Object { Test-LiveProcessId -ProcessId $_ })
    $curLock = Read-SupervisorLockInfo -LockFile $supervisorLockFile
    $pendingSameLauncher = ($null -ne $curLock -and $stoppedToken -and $curLock.Token -eq $stoppedToken -and $curLock.Role -eq "launcher" -and (Test-LiveProcessIdentity -ProcessId $curLock.Pid -ExpectedCreatedTicks $curLock.CreatedTicks))

    if ($liveSups.Count -eq 0 -and (-not $pendingSameLauncher)) {
        break
    }
    Start-Sleep -Milliseconds 500
}

foreach ($supPid in $trackedSupPids) {
    if (Test-LiveProcessId -ProcessId $supPid) {
        Write-Host "Supervisor (PID $supPid) did not exit within $TimeoutSeconds seconds. Forcing tree termination..."
        try {
            Stop-ProcessTreeAndVerify -ProcessId $supPid -TimeoutSeconds 5 | Out-Null
        } catch {
            [Console]::Error.WriteLine("ERROR: Failed to terminate supervisor PID $($supPid): $_")
        }
    }
}

# Re-check whether a newer active generation replaced ownership while waiting; if so, do not touch newer generation processes/files.
$postWaitLock = Read-SupervisorLockInfo -LockFile $supervisorLockFile
$newerLiveGenActive = ($null -ne $postWaitLock -and $postWaitLock.Token -ne $stoppedToken -and (Test-LiveProcessIdentity -ProcessId $postWaitLock.Pid -ExpectedCreatedTicks $postWaitLock.CreatedTicks))
$pendingLauncherStillLive = ($null -ne $postWaitLock -and $stoppedToken -and $postWaitLock.Token -eq $stoppedToken -and $postWaitLock.Role -eq "launcher" -and (Test-LiveProcessIdentity -ProcessId $postWaitLock.Pid -ExpectedCreatedTicks $postWaitLock.CreatedTicks))

if ($pendingLauncherStillLive) {
    [Console]::Error.WriteLine("ERROR: Pending launcher PID $($postWaitLock.Pid) for cancelled generation did not abort within $TimeoutSeconds seconds.")
    exit 1
}

# 3. Terminate only child processes scoped to the stopped generation (or orphaned manifests when no newer live gen owns the directory).
$manifestParseFailed = $false
if (-not $newerLiveGenActive) {
    $unresolvedChildren = @{}
    try {
        $unresolvedChildren = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile -GenerationFilter $stoppedToken
    } catch {
        $manifestParseFailed = $true
        [Console]::Error.WriteLine("ERROR: Could not read staging manifest '$stagingPidsFile': $_")
    }
    foreach ($key in $unresolvedChildren.Keys) {
        $entry = $unresolvedChildren[$key]
        Write-Host "Stopping TransactX $key (PID $($entry.RootPid) and verified descendants)..."
        try {
            Stop-ProcessTreeAndVerify -ProcessId $entry.RootPid -RootCreatedTicks $entry.RootCreatedTicks -KnownDescendants $entry.Descendants -TimeoutSeconds 5 | Out-Null
        } catch {
            [Console]::Error.WriteLine("ERROR: Failed to stop TransactX $key (PID $($entry.RootPid)): $_")
        }
    }

    # 4. Terminate any lingering processes whose binary is specifically in $root\bin when no newer active generation is running
    $guardLock = Read-SupervisorLockInfo -LockFile $supervisorLockFile
    $stillNoNewerGen = (-not ($null -ne $guardLock -and $guardLock.Token -ne $stoppedToken -and (Test-LiveProcessIdentity -ProcessId $guardLock.Pid -ExpectedCreatedTicks $guardLock.CreatedTicks)))
    if ($stillNoNewerGen) {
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
    }
}

# 5. Verify local staging ports (8080, 8081, 8082, 3000) are released unless a newer live generation now owns the stack
$ports = @(8080, 8081, 8082, 3000)
$occupiedPorts = @()
if (-not $newerLiveGenActive) {
    foreach ($port in $ports) {
        $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
        if ($conn) {
            $occupiedPorts += $port
            [Console]::Error.WriteLine("ERROR: Port $port is still in use by PID $($conn.OwningProcess)!")
        }
    }
}

# 6. Check if stopped supervisor, tracked children, or lingering repo binaries remain running
$lingeringProcesses = @()
$lingeringTrackedChildren = @{}
if (-not $newerLiveGenActive) {
    $lingeringProcesses = @(Get-Process | Where-Object {
        try {
            $_.Path -and ($_.Path.StartsWith($binDir, [System.StringComparison]::OrdinalIgnoreCase))
        } catch {
            $false
        }
    })
    try {
        $lingeringTrackedChildren = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile -GenerationFilter $stoppedToken
    } catch {
        $manifestParseFailed = $true
        [Console]::Error.WriteLine("ERROR: Could not re-verify staging manifest '$stagingPidsFile': $_")
    }
}
$lingeringSupervisors = @($trackedSupPids | Where-Object { Test-LiveProcessId -ProcessId $_ })

if ($manifestParseFailed -or $occupiedPorts.Count -gt 0 -or $lingeringProcesses.Count -gt 0 -or $lingeringSupervisors.Count -gt 0 -or $lingeringTrackedChildren.Count -gt 0) {
    [Console]::Error.WriteLine("TransactX local staging shutdown INCOMPLETE. Lingering processes: $($lingeringProcesses.Count), lingering tracked children: $($lingeringTrackedChildren.Count), lingering supervisors: $($lingeringSupervisors.Count), occupied ports: $($occupiedPorts -join ', ').")
    exit 1
}

# 7. Clean up supervisor and staging files strictly scoped to the stopped generation under mutex
$cleaned = Complete-StopScriptOwnershipCleanup -LockFile $supervisorLockFile -StoppedToken $stoppedToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile -LogsDir $logsDir
if (-not $cleaned) {
    Write-Host "Stopped target generation, and preserved files owned by newer active generation."
}

Write-Host "All TransactX staging ports (8080, 8081, 8082, 3000) verified free."
Write-Host "TransactX local staging shutdown complete."
exit 0
