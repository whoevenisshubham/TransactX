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
$stagingDescendantsFile = Join-Path $logsDir "staging-descendants.json"
$startRole = if ($Foreground) { "supervisor" } else { "launcher" }
Acquire-SupervisorLock -LockFile $supervisorLockFile -PidFile $supervisorPidFile -OwnerPid $PID -OwnerToken $ownerToken -Role $startRole -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile | Out-Null

if ($Foreground) {
    Write-Host "Starting TransactX Local Staging Supervisor in foreground..."
    $params = @{ LockToken = $ownerToken }
    if ($DbUrl) { $params["DbUrl"] = $DbUrl }
    if ($EnvFile) { $params["EnvFile"] = $EnvFile }
    try {
        & "$scriptsDir\supervise-local-staging.ps1" @params
    } finally {
        $remaining = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile
        $preserveTracking = ($remaining.Count -gt 0)
        Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $PID -OwnerToken $ownerToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile -PreserveChildTracking:$preserveTracking | Out-Null
    }
} else {
    Write-Host "Starting TransactX Local Staging Supervisor in background..."

    $argsStr = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptsDir\supervise-local-staging.ps1`" -LockToken `"$ownerToken`""
    if ($DbUrl) { $argsStr += " -DbUrl `"$DbUrl`"" }
    if ($EnvFile) { $argsStr += " -EnvFile `"$EnvFile`"" }

    $p = $null
    try {
        $p = Start-Process powershell.exe -ArgumentList $argsStr -WorkingDirectory $root -PassThru -WindowStyle Hidden
        $supPid = Wait-SupervisorPidAcknowledgement -Process $p -PidFile $supervisorPidFile -TimeoutSeconds 10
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
            $remaining = Get-UnresolvedStagingChildren -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile
            $preserveTracking = ($remaining.Count -gt 0)
            Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $ownerTargetPid -LauncherPid $PID -OwnerToken $ownerToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile -PreserveChildTracking:$preserveTracking | Out-Null
        }
        throw $startupErr
    }
}
