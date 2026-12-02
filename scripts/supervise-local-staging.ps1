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
$stagingDescendantsFile = Join-Path $logsDir "staging-descendants.json"
$supervisorLockFile = Join-Path $logsDir "supervisor.lock"

. (Join-Path $scriptsDir "lib\supervisor-ack.ps1")

New-Item -ItemType Directory -Force -Path $logsDir | Out-Null

if ([string]::IsNullOrWhiteSpace($LockToken)) {
    $LockToken = [System.Guid]::NewGuid().ToString("N")
}
Claim-SupervisorLockOwnership -LockFile $supervisorLockFile -PidFile $supervisorPidFile -OwnerPid $PID -ExpectedToken $LockToken -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile | Out-Null

$serviceConfigs = [ordered]@{
    "bank-a" = @{ Script = "run-bank-a.ps1"; Name = "Bank A" }
    "bank-b" = @{ Script = "run-bank-b.ps1"; Name = "Bank B" }
    "api"    = @{ Script = "run-api.ps1";    Name = "Core API" }
    "worker" = @{ Script = "run-worker.ps1"; Name = "Recovery Worker" }
    "caddy"  = @{ Script = "run-caddy.ps1";  Name = "Caddy Ingress" }
}

$runningProcs = @{}
$descendantPids = @{}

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
        if ($runningProcs[$key]) {
            $descendantPids[$key] = @(Get-DescendantProcessIds -RootPid $runningProcs[$key].Id)
        } else {
            $descendantPids[$key] = @()
        }
    }

    # Supervision loop
    while ($true) {
        # Check for global supervisor stop signal
        if (Test-Path $supervisorStopFile) {
            Write-Host "[SUPERVISOR] Stop flag detected ($supervisorStopFile). Initiating clean shutdown..."
            break
        }

        $pidMap = @{}
        $descMap = @{}
        foreach ($key in $serviceConfigs.Keys) {
            if (Test-Path $supervisorStopFile) {
                break
            }

            $stopFile = Join-Path $logsDir "$key.stop"
            $stopRequested = (Test-Path $stopFile)
            Invoke-SupervisedServiceStep -Key $key -RunningProcs $runningProcs -DescendantPids $descendantPids -StopRequested $stopRequested -StartServiceCallback { param($svcKey) Start-ManagedService -Key $svcKey } | Out-Null

            $curProc = $runningProcs[$key]
            $curDesc = if ($descendantPids.ContainsKey($key)) { @($descendantPids[$key] | Where-Object { Test-LiveProcessId -ProcessId $_ }) } else { @() }
            if ($curProc -and (-not $curProc.HasExited)) {
                $pidMap[$key] = $curProc.Id
            } elseif ($curDesc.Count -gt 0) {
                # Retain live orphaned descendant PID so stop/startup never treats child as dead.
                $pidMap[$key] = $curDesc[0]
            }
            if ($curDesc.Count -gt 0) {
                $descMap[$key] = @($curDesc)
            }
        }

        if (Test-Path $supervisorStopFile) {
            break
        }

        $pidMap | ConvertTo-Json | Set-Content $stagingPidsFile
        $descMap | ConvertTo-Json | Set-Content $stagingDescendantsFile
        Start-Sleep -Seconds 2
    }
} finally {
    Write-Host "[SUPERVISOR] Shutting down all managed services..."
    $unresolvedPids = @{}
    $unresolvedDescs = @{}
    foreach ($key in $serviceConfigs.Keys) {
        $p = $runningProcs[$key]
        $knownDesc = if ($descendantPids.ContainsKey($key)) { @($descendantPids[$key]) } else { @() }
        $procAlive = ($null -ne $p) -and (-not $p.HasExited)
        $liveDescBefore = @((Get-DescendantProcessIds -RootPid $(if ($p) { $p.Id } else { 0 }) -SeedPids $knownDesc) | Where-Object { Test-LiveProcessId -ProcessId $_ })
        if ($procAlive -or $liveDescBefore.Count -gt 0) {
            $targetPid = if ($p) { $p.Id } else { $liveDescBefore[0] }
            Write-Host "[SUPERVISOR] Terminating $key (PID $targetPid and descendants)..."
            try {
                Stop-ProcessTreeAndVerify -ProcessId $targetPid -KnownDescendantPids $liveDescBefore -TimeoutSeconds 5 | Out-Null
            } catch {
                [Console]::Error.WriteLine("[SUPERVISOR] Failed to verify termination of $key (PID $targetPid): $_")
            }

            $rootStillAlive = ($null -ne $p) -and (-not $p.HasExited)
            $descStillAlive = @((Get-DescendantProcessIds -RootPid $(if ($p) { $p.Id } else { 0 }) -SeedPids $liveDescBefore) | Where-Object { Test-LiveProcessId -ProcessId $_ })
            if ($rootStillAlive) {
                $unresolvedPids[$key] = $p.Id
            } elseif ($descStillAlive.Count -gt 0) {
                $unresolvedPids[$key] = $descStillAlive[0]
            }
            if ($descStillAlive.Count -gt 0) {
                $unresolvedDescs[$key] = @($descStillAlive)
            }
        }
    }

    if ($unresolvedPids.Count -eq 0 -and $unresolvedDescs.Count -eq 0) {
        Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $PID -OwnerToken $LockToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile -DescendantsFile $stagingDescendantsFile | Out-Null
        Write-Host "[SUPERVISOR] Supervisor stopped and clean-up complete."
    } else {
        # Persist ONLY unresolved children so subsequent stop/start MUST recover or block before proceeding.
        $unresolvedPids | ConvertTo-Json | Set-Content -Path $stagingPidsFile -Encoding UTF8
        $unresolvedDescs | ConvertTo-Json | Set-Content -Path $stagingDescendantsFile -Encoding UTF8
        Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $PID -OwnerToken $LockToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -PreserveChildTracking | Out-Null
        Write-Host "[SUPERVISOR] Supervisor exiting with unresolved children; preserved $stagingPidsFile."
    }
}
