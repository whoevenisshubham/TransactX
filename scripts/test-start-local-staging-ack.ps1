# Deterministic regression tests for scripts/lib/supervisor-ack.ps1 and scripts/start-local-staging.ps1
$ErrorActionPreference = "Stop"
$scriptsDir = $PSScriptRoot
. (Join-Path $scriptsDir "lib\supervisor-ack.ps1")

$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("tx-supervisor-ack-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $tempDir | Out-Null

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

try {
    # 1. Clear-StaleSupervisorPidFile removes dead/invalid PID files and preserves live PID files.
    $deadPidFile = Join-Path $tempDir "dead.pid"
    "999999" | Set-Content $deadPidFile
    Clear-StaleSupervisorPidFile -PidFile $deadPidFile
    Assert-True (-not (Test-Path $deadPidFile)) "Clear-StaleSupervisorPidFile should remove non-existent PID files"

    $badPidFile = Join-Path $tempDir "bad.pid"
    "not-a-pid" | Set-Content $badPidFile
    Clear-StaleSupervisorPidFile -PidFile $badPidFile
    Assert-True (-not (Test-Path $badPidFile)) "Clear-StaleSupervisorPidFile should remove invalid PID files"

    $livePidFile = Join-Path $tempDir "live.pid"
    $PID | Set-Content $livePidFile
    Clear-StaleSupervisorPidFile -PidFile $livePidFile
    Assert-True (Test-Path $livePidFile) "Clear-StaleSupervisorPidFile must not remove a live process PID file"

    # 2. Stale PID file on disk must NOT satisfy acknowledgement when child writes nothing and exits prematurely.
    $pidFile2 = Join-Path $tempDir "stale-and-exit.pid"
    "$PID" | Set-Content $pidFile2
    $exitProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "exit 7" -PassThru -WindowStyle Hidden
    $threwExit = $false
    try {
        Wait-SupervisorPidAcknowledgement -Process $exitProc -PidFile $pidFile2 -TimeoutSeconds 5 -PollMilliseconds 100 | Out-Null
    } catch {
        $threwExit = ($_.Exception.Message -match "exited prematurely with exit code 7")
    }
    Assert-True $threwExit "Premature process exit must throw even when a stale PID file is present"

    # 3. Delayed PID acknowledgement matching the launched child's PID succeeds cleanly even if stale content existed first.
    $pidFile3 = Join-Path $tempDir "delayed-ack.pid"
    $escapedPidFile3 = $pidFile3 -replace "'", "''"
    "$PID" | Set-Content $pidFile3
    $ackCmd = "`$PID | Set-Content '$escapedPidFile3'; Start-Sleep -Seconds 5"
    $validProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Milliseconds 300; $ackCmd" -PassThru -WindowStyle Hidden
    try {
        $ackedPid = Wait-SupervisorPidAcknowledgement -Process $validProc -PidFile $pidFile3 -TimeoutSeconds 5 -PollMilliseconds 100
        Assert-True ($ackedPid -eq $validProc.Id) "Expected acknowledged PID $($validProc.Id), got $ackedPid"
    } finally {
        if (-not $validProc.HasExited) {
            Stop-Process -Id $validProc.Id -Force -ErrorAction SilentlyContinue
        }
    }

    # 4. Deadline expiration fails clearly when process stays alive without matching PID acknowledgement.
    $pidFile4 = Join-Path $tempDir "timeout.pid"
    "123456" | Set-Content $pidFile4
    $silentProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 5" -PassThru -WindowStyle Hidden
    $threwTimeout = $false
    try {
        try {
            Wait-SupervisorPidAcknowledgement -Process $silentProc -PidFile $pidFile4 -TimeoutSeconds 0.8 -PollMilliseconds 100 | Out-Null
        } catch {
            $threwTimeout = ($_.Exception.Message -match "Timed out after 0.8 seconds" -and $_.Exception.Message -match "stale or mismatched PID '123456'")
        }
    } finally {
        if (-not $silentProc.HasExited) {
            Stop-Process -Id $silentProc.Id -Force -ErrorAction SilentlyContinue
        }
    }
    Assert-True $threwTimeout "Deadline expiry with stale PID file must throw a clear timeout error"

    # 5. End-to-end start-local-staging.ps1 syntax parse check.
    foreach ($scriptPath in @(
        (Join-Path $scriptsDir "start-local-staging.ps1"),
        (Join-Path $scriptsDir "supervise-local-staging.ps1"),
        (Join-Path $scriptsDir "stop-local-staging.ps1"),
        (Join-Path $scriptsDir "lib\supervisor-ack.ps1")
    )) {
        $parseErrors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$parseErrors) | Out-Null
        Assert-True ($parseErrors.Count -eq 0) "$scriptPath had PowerShell parse errors"
    }

    # 6. Acquire-SupervisorLock refuses duplicate start when a live process holds either lock or PID file.
    $lockDir6 = Join-Path $tempDir "live-lock"
    New-Item -ItemType Directory -Force -Path $lockDir6 | Out-Null
    $lock6 = Join-Path $lockDir6 "supervisor.lock"
    $pid6 = Join-Path $lockDir6 "supervisor.pid"
    $holderProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 15" -PassThru -WindowStyle Hidden
    try {
        Acquire-SupervisorLock -LockFile $lock6 -PidFile $pid6 -OwnerPid $holderProc.Id -OwnerToken "holder-token" | Out-Null

        $refusedDuplicateLock = $false
        try {
            Acquire-SupervisorLock -LockFile $lock6 -PidFile $pid6 -OwnerPid $PID -OwnerToken "rival-token" | Out-Null
        } catch {
            $refusedDuplicateLock = ($_.Exception.Message -match "already held by active PID $($holderProc.Id)")
        }
        Assert-True $refusedDuplicateLock "Acquire-SupervisorLock must refuse concurrent/duplicate caller while holder process is alive"

        # 7. Ownership transfer via Claim-SupervisorLockOwnership succeeds for matching token, rejects wrong token,
        # and Release-SupervisorOwnershipFiles refuses non-owner cleanup while owner cleanup removes all files.
        $claimedToken = Claim-SupervisorLockOwnership -LockFile $lock6 -PidFile $pid6 -OwnerPid $holderProc.Id -ExpectedToken "holder-token"
        Assert-True ($claimedToken -eq "holder-token") "Claim-SupervisorLockOwnership should retain holder-token"

        $refusedWrongClaim = $false
        try {
            Claim-SupervisorLockOwnership -LockFile $lock6 -PidFile $pid6 -OwnerPid $PID -ExpectedToken "wrong-token" | Out-Null
        } catch {
            $refusedWrongClaim = ($_.Exception.Message -match "different ownership token")
        }
        Assert-True $refusedWrongClaim "Claim-SupervisorLockOwnership must refuse wrong token when lock owner is alive"

        $stop6 = Join-Path $lockDir6 "supervisor.stop"
        $staging6 = Join-Path $lockDir6 "staging-pids.json"
        "$($holderProc.Id)" | Set-Content $pid6
        "stop" | Set-Content $stop6
        "{}" | Set-Content $staging6

        $nonOwnerReleased = Release-SupervisorOwnershipFiles -LockFile $lock6 -OwnerPid $PID -OwnerToken "wrong-token" -PidFile $pid6 -StopFile $stop6 -StagingPidsFile $staging6
        Assert-True (-not $nonOwnerReleased) "Non-owner Release-SupervisorOwnershipFiles must return false"
        Assert-True ((Test-Path $lock6) -and (Test-Path $pid6) -and (Test-Path $stop6) -and (Test-Path $staging6)) "Non-owner cleanup must preserve active owner files"

        $ownerReleased = Release-SupervisorOwnershipFiles -LockFile $lock6 -OwnerPid $holderProc.Id -OwnerToken "holder-token" -PidFile $pid6 -StopFile $stop6 -StagingPidsFile $staging6
        Assert-True $ownerReleased "Owner Release-SupervisorOwnershipFiles must succeed"
        Assert-True ((-not (Test-Path $lock6)) -and (-not (Test-Path $pid6)) -and (-not (Test-Path $stop6)) -and (-not (Test-Path $staging6))) "Owner cleanup must remove lock, pid, stop, and staging-pids files"

        # 8. Live supervisor.pid without lock also blocks duplicate Acquire-SupervisorLock.
        "$($holderProc.Id)" | Set-Content $pid6
        $refusedLivePid = $false
        try {
            Acquire-SupervisorLock -LockFile $lock6 -PidFile $pid6 -OwnerPid $PID -OwnerToken "rival-token-2" | Out-Null
        } catch {
            $refusedLivePid = ($_.Exception.Message -match "already running with PID $($holderProc.Id)")
        }
        Assert-True $refusedLivePid "Acquire-SupervisorLock must refuse start when supervisor.pid points to live process"
    } finally {
        # 9. Stop-ProcessTreeAndVerify terminates live child and verifies exit.
        if ($holderProc -and (-not $holderProc.HasExited)) {
            $killed = Stop-ProcessTreeAndVerify -ProcessId $holderProc.Id -TimeoutSeconds 5
            Assert-True $killed "Stop-ProcessTreeAndVerify should terminate and verify exit of live process"
            Assert-True (-not (Test-LiveProcessId -ProcessId $holderProc.Id)) "Process should no longer be live after Stop-ProcessTreeAndVerify"
        }
    }

    # 10. Stale dead-PID lock is atomically replaced rather than permanently deadlocking startup.
    $lock10 = Join-Path $tempDir "stale.lock"
    $pid10 = Join-Path $tempDir "stale.pid"
    '{"pid":999999,"token":"dead-token","createdAt":"2026-01-01T00:00:00Z"}' | Set-Content $lock10
    $acquiredToken = Acquire-SupervisorLock -LockFile $lock10 -PidFile $pid10 -OwnerPid $PID -OwnerToken "fresh-token"
    Assert-True ($acquiredToken -eq "fresh-token") "Stale lock with dead PID must be replaced safely"
    Release-SupervisorOwnershipFiles -LockFile $lock10 -OwnerPid $PID -OwnerToken "fresh-token" -PidFile $pid10 | Out-Null

    Write-Host "start-local-staging lock, ownership, and acknowledgement regression tests passed (10/10)."
} finally {
    Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
