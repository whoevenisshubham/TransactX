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
Claim-SupervisorLockOwnership -LockFile $supervisorLockFile -PidFile $supervisorPidFile -OwnerPid $PID -ExpectedToken $LockToken -StagingPidsFile $stagingPidsFile | Out-Null

$serviceConfigs = [ordered]@{
    "bank-a" = @{ Script = "run-bank-a.ps1"; Name = "Bank A" }
    "bank-b" = @{ Script = "run-bank-b.ps1"; Name = "Bank B" }
    "api"    = @{ Script = "run-api.ps1";    Name = "Core API" }
    "worker" = @{ Script = "run-worker.ps1"; Name = "Recovery Worker" }
    "caddy"  = @{ Script = "run-caddy.ps1";  Name = "Caddy Ingress" }
}

$runningProcs = @{}
$rootMeta = @{}
$descendantMeta = @{}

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

    # 3. Clean up any leftover per-service .stop flags, but abort if global supervisor.stop already targets this generation
    $existingLock = Read-SupervisorLockInfo -LockFile $supervisorLockFile
    if ((Test-Path $supervisorStopFile) -or ($existingLock -and $existingLock.Cancelled)) {
        Write-Host "[SUPERVISOR] Stop/cancellation already requested prior to child startup; aborting cleanly."
        exit 0
    }
    Get-ChildItem -Path $logsDir -Filter "*.stop" | Where-Object { $_.Name -ne "supervisor.stop" } | Remove-Item -Force -ErrorAction SilentlyContinue

    # 4. Record supervisor PID
    $PID | Set-Content $supervisorPidFile
    Write-Host "[SUPERVISOR] TransactX Resilient Local Staging Supervisor started with PID $PID."

    # 5. Initial start
    foreach ($key in $serviceConfigs.Keys) {
        if (Test-Path $supervisorStopFile) { break }
        $proc = Start-ManagedService -Key $key
        $runningProcs[$key] = $proc
        if ($proc) {
            $cTicks = Get-ProcessCreationTicks -ProcessId $proc.Id
            $rootMeta[$key] = [pscustomobject]@{ Pid = [int]$proc.Id; CreatedTicks = $cTicks }
            $descendantMeta[$key] = @(Get-DescendantProcessIds -RootPid $proc.Id -RootCreatedTicks $cTicks)
        } else {
            $rootMeta[$key] = $null
            $descendantMeta[$key] = @()
        }
    }

    # Supervision loop
    while ($true) {
        if (Test-Path $supervisorStopFile) {
            Write-Host "[SUPERVISOR] Stop flag detected ($supervisorStopFile). Initiating clean shutdown..."
            break
        }

        $manifestEntries = [ordered]@{}
        foreach ($key in $serviceConfigs.Keys) {
            if (Test-Path $supervisorStopFile) {
                break
            }

            $stopFile = Join-Path $logsDir "$key.stop"
            $stopRequested = (Test-Path $stopFile)
            Invoke-SupervisedServiceStep -Key $key -RunningProcs $runningProcs -DescendantMeta $descendantMeta -RootMeta $rootMeta -StopRequested $stopRequested -StartServiceCallback { param($svcKey) Start-ManagedService -Key $svcKey } | Out-Null

            $curProc = $runningProcs[$key]
            $curRoot = if ($rootMeta.ContainsKey($key)) { $rootMeta[$key] } else { $null }
            $curDesc = if ($descendantMeta.ContainsKey($key)) { @($descendantMeta[$key] | Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }) } else { @() }
            $rootAliveNow = ($null -ne $curProc -and (-not $curProc.HasExited))
            if ($rootAliveNow -or $curDesc.Count -gt 0) {
                $manifestEntries[$key] = [pscustomobject]@{
                    Pid          = if ($rootAliveNow) { [int]$curProc.Id } else { 0 }
                    CreatedTicks = if ($rootAliveNow -and $curRoot) { [long]$curRoot.CreatedTicks } else { [long]0 }
                    Descendants  = @($curDesc)
                }
            }
        }

        if (Test-Path $supervisorStopFile) {
            break
        }

        # Atomic single-file snapshot of root + descendants + generation
        Write-StagingManifestAtomic -StagingPidsFile $stagingPidsFile -GenerationToken $LockToken -Services $manifestEntries
        Start-Sleep -Seconds 2
    }
} finally {
    Write-Host "[SUPERVISOR] Shutting down all managed services..."
    $unresolvedEntries = [ordered]@{}
    foreach ($key in $serviceConfigs.Keys) {
        $p = $runningProcs[$key]
        $lastRoot = if ($rootMeta.ContainsKey($key)) { $rootMeta[$key] } else { $null }
        $rPid = if ($p) { [int]$p.Id } elseif ($lastRoot) { [int]$lastRoot.Pid } else { 0 }
        $rTicks = if ($lastRoot) { [long]$lastRoot.CreatedTicks } else { [long]0 }
        $knownDesc = if ($descendantMeta.ContainsKey($key)) { @($descendantMeta[$key]) } else { @() }

        $procAlive = ($null -ne $p) -and (-not $p.HasExited)
        $liveDescBefore = @(
            Get-DescendantProcessIds -RootPid $rPid -RootCreatedTicks $rTicks -SeedEntries $knownDesc |
            Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }
        )

        if ($procAlive -or $liveDescBefore.Count -gt 0) {
            Write-Host "[SUPERVISOR] Terminating $key (PID $rPid and descendants)..."
            try {
                Stop-ProcessTreeAndVerify -ProcessId $rPid -RootCreatedTicks $rTicks -KnownDescendants $liveDescBefore -TimeoutSeconds 5 | Out-Null
            } catch {
                [Console]::Error.WriteLine("[SUPERVISOR] Failed to verify termination of $key (PID $rPid): $_")
            }

            $rootStillAlive = ($null -ne $p) -and (-not $p.HasExited)
            $descStillAlive = @(
                Get-DescendantProcessIds -RootPid $rPid -RootCreatedTicks $rTicks -SeedEntries $liveDescBefore |
                Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }
            )
            if ($rootStillAlive -or $descStillAlive.Count -gt 0) {
                $unresolvedEntries[$key] = [pscustomobject]@{
                    Pid          = if ($rootStillAlive) { [int]$p.Id } else { 0 }
                    CreatedTicks = if ($rootStillAlive) { $rTicks } else { [long]0 }
                    Descendants  = @($descStillAlive)
                }
            }
        }
    }

    $supExitCode = 0
    if ($unresolvedEntries.Count -eq 0) {
        Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $PID -OwnerToken $LockToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -StagingPidsFile $stagingPidsFile | Out-Null
        Write-Host "[SUPERVISOR] Supervisor stopped and clean-up complete."
    } else {
        Write-StagingManifestAtomic -StagingPidsFile $stagingPidsFile -GenerationToken $LockToken -Services $unresolvedEntries
        Release-SupervisorOwnershipFiles -LockFile $supervisorLockFile -OwnerPid $PID -OwnerToken $LockToken -PidFile $supervisorPidFile -StopFile $supervisorStopFile -PreserveChildTracking | Out-Null
        [Console]::Error.WriteLine("[SUPERVISOR] Supervisor exiting with unresolved children; preserved $stagingPidsFile.")
        $supExitCode = 1
    }
}
if ($supExitCode -ne 0) {
    exit $supExitCode
}
