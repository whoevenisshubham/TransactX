# Start TransactX Local Staging Stack via Unified Supervisor
param(
    [string]$DbUrl,
    [string]$EnvFile,
    [switch]$IncludeFrontend = $false,
    [switch]$Foreground = $false
)

$ErrorActionPreference = "Stop"
$root = (Get-Item $PSScriptRoot\..).FullName
$scriptsDir = Join-Path $root "scripts"
$logsDir = Join-Path $root "logs"
$supervisorPidFile = Join-Path $logsDir "supervisor.pid"
$supervisorStopFile = Join-Path $logsDir "supervisor.stop"
$stagingPidsFile = Join-Path $logsDir "staging-pids.json"
$supervisorLockFile = Join-Path $logsDir "supervisor.lock"

. (Join-Path $scriptsDir "lib\supervisor-ack.ps1")

New-Item -ItemType Directory -Force -Path $logsDir | Out-Null

if ($IncludeFrontend) {
    Write-Host "Verifying frontend build artifacts in frontend/dist..."
    if (-not (Test-Path "$root\frontend\dist\index.html")) {
        Write-Host "Building frontend assets..."
        Push-Location "$root\frontend"
        try {
            & npm run build
            if ($LASTEXITCODE -ne 0) {
                throw "Frontend build failed with exit code $LASTEXITCODE"
            }
        } finally {
            Pop-Location
        }
    }
}

$ownerToken = [System.Guid]::NewGuid().ToString("N")
Acquire-SupervisorLock -LockFile $supervisorLockFile -PidFile $supervisorPidFile -OwnerPid $PID -OwnerToken $ownerToken -Role "launcher" -StagingPidsFile $stagingPidsFile | Out-Null

$supArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptsDir\supervise-local-staging.ps1`" -LockToken `"$ownerToken`""
if ($DbUrl) { $supArgs += " -DbUrl `"$DbUrl`"" }
if ($EnvFile) { $supArgs += " -EnvFile `"$EnvFile`"" }

if ($Foreground) {
    Write-Host "Starting TransactX Local Staging Supervisor in foreground..."
    $fgProc = $null
    try {
        $fgProc = Start-Process powershell.exe -ArgumentList $supArgs -WorkingDirectory $root -NoNewWindow -PassThru
        $fgProc.WaitForExit()
        if ($fgProc.ExitCode -ne 0) {
            throw "Foreground supervisor exited with code $($fgProc.ExitCode)."
        }
    } finally {
        $targetOwnerPid = if ($fgProc) { $fgProc.Id } else { $PID }
        $stopOk = $true
        if ($fgProc -and (-not $fgProc.HasExited)) {
            try {
                Stop-ProcessTreeAndVerify -ProcessId $fgProc.Id -TimeoutSeconds 5 | Out-Null
            } catch {
                $stopOk = $false
                [Console]::Error.WriteLine("[LAUNCHER] Failed to stop foreground supervisor PID $($fgProc.Id): $_")
            }
        }
        $supStillAlive = ($null -ne $fgProc -and (-not $fgProc.HasExited))
        if ($stopOk -and (-not $supStillAlive)) {
            $preserveTracking = $true
            try {
                $remaining = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile
                $preserveTracking = ($remaining.Count -gt 0)
            } catch {
                $preserveTracking = $true
            }
            Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $targetOwnerPid -LauncherPid $PID -OwnerToken $ownerToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile -PreserveChildTracking:$preserveTracking | Out-Null
        } else {
            [Console]::Error.WriteLine("[LAUNCHER] Preserving supervisor ownership files while foreground supervisor PID $targetOwnerPid remains running.")
        }
    }
} else {
    Write-Host "Starting TransactX Local Staging Supervisor in background..."

    $p = $null
    try {
        $p = Start-Process powershell.exe -ArgumentList $supArgs -WorkingDirectory $root -PassThru -WindowStyle Hidden
        $supPid = Wait-SupervisorPidAcknowledgement -Process $p -PidFile $supervisorPidFile -TimeoutSeconds 10 -LockFile $supervisorLockFile -ExpectedToken $ownerToken
        Write-Host "TransactX Local Staging Supervisor started with PID $supPid (Process ID $($p.Id))."
    } catch {
        $startupErr = $_
        $childExited = $true
        $ownerTargetPid = $PID
        if ($p) {
            $ownerTargetPid = $p.Id
            try {
                Stop-ProcessTreeAndVerify -ProcessId $p.Id -TimeoutSeconds 5 | Out-Null
            } catch {
                $childExited = $false
                throw "Supervisor startup failed ($($startupErr.Exception.Message)); cleanup also failed to verify termination of spawned supervisor PID $($p.Id): $($_.Exception.Message)"
            }
        }
        if ($childExited) {
            $remaining = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile
            $preserveTracking = ($remaining.Count -gt 0)
            Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $ownerTargetPid -LauncherPid $PID -OwnerToken $ownerToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile -PreserveChildTracking:$preserveTracking | Out-Null
        }
        throw $startupErr
    }
}
