# TransactX Local Staging Resilient Supervisor
param(
    [string]$DbUrl,
    [string]$EnvFile,
    [string]$LockToken
)

$ErrorActionPreference = "Stop"
$root = (Get-Item $PSScriptRoot\..).FullName
$logsDir = Join-Path $root "logs"
$scriptsDir = Join-Path $root "scripts"
$supervisorPidFile = Join-Path $logsDir "supervisor.pid"
$supervisorStopFile = Join-Path $logsDir "supervisor.stop"
$stagingPidsFile = Join-Path $logsDir "staging-pids.json"
$supervisorLockFile = Join-Path $logsDir "supervisor.lock"

. (Join-Path $scriptsDir "lib\supervisor-ack.ps1")

New-Item -ItemType Directory -Force -Path $logsDir | Out-Null

if ([string]::IsNullOrWhiteSpace($LockToken)) {
    $LockToken = [System.Guid]::NewGuid().ToString("N")
}
Claim-SupervisorLockOwnership -LockFile $supervisorLockFile -PidFile $supervisorPidFile -OwnerPid $PID -ExpectedToken $LockToken | Out-Null

$serviceConfigs = [ordered]@{
    "bank-a" = @{ Script = "run-bank-a.ps1"; Name = "Bank A" }
    "bank-b" = @{ Script = "run-bank-b.ps1"; Name = "Bank B" }
    "api"    = @{ Script = "run-api.ps1";    Name = "Core API" }
    "worker" = @{ Script = "run-worker.ps1"; Name = "Recovery Worker" }
    "caddy"  = @{ Script = "run-caddy.ps1";  Name = "Caddy Ingress" }
}

$runningProcs = @{}

function Start-ManagedService {
    param([string]$Key)
    $cfg = $serviceConfigs[$Key]
    $stdout = Join-Path $logsDir "$Key.log"
    $stderr = Join-Path $logsDir "$Key.err"
    $scriptPath = Join-Path $scriptsDir $cfg.Script
    $p = Start-Process powershell.exe -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", "& '$scriptPath'" -WorkingDirectory $root -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru -WindowStyle Hidden
    Write-Host "[SUPERVISOR] Started $($cfg.Name) ($Key) with PID $($p.Id)"
    return $p
}

try {
    # 1. Apply CLI $DbUrl override first if explicitly supplied, then load/validate env
    if ($DbUrl) {
        $env:DATABASE_URL = $DbUrl
        $env:BANK_A_DATABASE_URL = $DbUrl
        $env:BANK_B_DATABASE_URL = $DbUrl
    }
    $loaderArgs = @{}
    if ($EnvFile) { $loaderArgs["EnvFile"] = $EnvFile }
    try {
        & "$scriptsDir\load-local-staging-env.ps1" @loaderArgs
    } catch {
        [Console]::Error.WriteLine("Supervisor configuration error: $_")
        exit 1
    }

    # 2. Re-assert CLI parameter precedence after env loader
    if ($DbUrl) {
        $env:DATABASE_URL = $DbUrl
        $env:BANK_A_DATABASE_URL = $DbUrl
        $env:BANK_B_DATABASE_URL = $DbUrl
    }

    # 3. Clean up any leftover .stop flags before publishing supervisor PID
    Get-ChildItem -Path $logsDir -Filter "*.stop" | Remove-Item -Force -ErrorAction SilentlyContinue

    # 4. Record supervisor PID
    $PID | Set-Content $supervisorPidFile
    Write-Host "[SUPERVISOR] TransactX Resilient Local Staging Supervisor started with PID $PID."

    # 5. Initial start
    foreach ($key in $serviceConfigs.Keys) {
        $runningProcs[$key] = Start-ManagedService -Key $key
    }

    # Supervision loop
    while ($true) {
        # Check for global supervisor stop signal
        if (Test-Path $supervisorStopFile) {
            Write-Host "[SUPERVISOR] Stop flag detected ($supervisorStopFile). Initiating clean shutdown..."
            break
        }

        $pidMap = @{}
        foreach ($key in $serviceConfigs.Keys) {
            if (Test-Path $supervisorStopFile) {
                break
            }

            $stopFile = Join-Path $logsDir "$key.stop"
            $proc = $runningProcs[$key]
            $isAlive = ($null -ne $proc) -and (-not $proc.HasExited)

            if (Test-Path $stopFile) {
                if ($isAlive) {
                    Write-Host "[SUPERVISOR] Stop flag detected for $key, stopping PID $($proc.Id)..."
                    try {
                        Stop-ProcessTreeAndVerify -ProcessId $proc.Id -TimeoutSeconds 5 | Out-Null
                    } catch {
                        [Console]::Error.WriteLine("[SUPERVISOR] Warning stopping $($key): $_")
                    }
                    $runningProcs[$key] = $null
                }
            } else {
                if (-not $isAlive) {
                    Write-Host "[SUPERVISOR] Service $key not running, launching..."
                    $runningProcs[$key] = Start-ManagedService -Key $key
                }
            }

            if ($runningProcs[$key] -and (-not $runningProcs[$key].HasExited)) {
                $pidMap[$key] = $runningProcs[$key].Id
            }
        }

        if (Test-Path $supervisorStopFile) {
            break
        }

        $pidMap | ConvertTo-Json | Set-Content $stagingPidsFile
        Start-Sleep -Seconds 2
    }
} finally {
    Write-Host "[SUPERVISOR] Shutting down all managed services..."
    $allChildrenStopped = $true
    foreach ($p in $runningProcs.Values) {
        if ($p -and (-not $p.HasExited)) {
            Write-Host "[SUPERVISOR] Terminating process PID $($p.Id) and tree..."
            try {
                Stop-ProcessTreeAndVerify -ProcessId $p.Id -TimeoutSeconds 5 | Out-Null
            } catch {
                $allChildrenStopped = $false
                [Console]::Error.WriteLine("[SUPERVISOR] Failed to verify termination of child PID $($p.Id): $_")
            }
        }
    }
    if ($allChildrenStopped) {
        Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $PID -OwnerToken $LockToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile | Out-Null
        Write-Host "[SUPERVISOR] Supervisor stopped and clean-up complete."
    } else {
        # Release PID/lock if this supervisor is exiting, but keep staging-pids.json so stop-local-staging.ps1 can still inspect remaining children.
        Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $PID -OwnerToken $LockToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile | Out-Null
        Write-Host "[SUPERVISOR] Supervisor exiting with unverified child termination; preserved $stagingPidsFile."
    }
}
