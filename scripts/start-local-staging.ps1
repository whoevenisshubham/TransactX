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

if ($Foreground) {
    Write-Host "Starting TransactX Local Staging Supervisor in foreground..."
    $params = @{}
    if ($DbUrl) { $params["DbUrl"] = $DbUrl }
    if ($EnvFile) { $params["EnvFile"] = $EnvFile }
    & "$scriptsDir\supervise-local-staging.ps1" @params
} else {
    Write-Host "Starting TransactX Local Staging Supervisor in background..."
    Clear-StaleSupervisorPidFile -PidFile $supervisorPidFile

    $argsStr = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptsDir\supervise-local-staging.ps1`""
    if ($DbUrl) { $argsStr += " -DbUrl `"$DbUrl`"" }
    if ($EnvFile) { $argsStr += " -EnvFile `"$EnvFile`"" }

    $p = Start-Process powershell.exe -ArgumentList $argsStr -WorkingDirectory $root -PassThru -WindowStyle Hidden
    try {
        $supPid = Wait-SupervisorPidAcknowledgement -Process $p -PidFile $supervisorPidFile -TimeoutSeconds 10
        Write-Host "TransactX Local Staging Supervisor started with PID $supPid (Process ID $($p.Id))."
    } catch {
        if ($p -and (-not $p.HasExited)) {
            & taskkill.exe /PID $p.Id /T /F 2>$null | Out-Null
        }
        throw
    }
}
