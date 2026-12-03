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

    # 11. Major C: Invoke-SupervisedServiceStep retains live process reference when stop fails,
    # refuses duplicate launch while original is alive, clears reference on retry success, and catches exited-wrapper orphans.
    $svcProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 20" -PassThru -WindowStyle Hidden
    $relaunchCount = 0
    $runningMap = @{ "api" = $svcProc }
    $descMap = @{ "api" = @() }
    $rootMeta = @{ "api" = [pscustomobject]@{ Pid = [int]$svcProc.Id; CreatedTicks = (Get-ProcessCreationTicks -ProcessId $svcProc.Id) } }
    try {
        $failStopHook = { param($rootId, $descIds) throw "simulated termination failure" }
        $step1 = Invoke-SupervisedServiceStep -Key "api" -RunningProcs $runningMap -DescendantMeta $descMap -RootMeta $rootMeta -StopRequested $true -StopTimeoutSeconds 0.5 -TerminateHook $failStopHook -StartServiceCallback { $relaunchCount++; $null }
        Assert-True ($step1 -eq "stop_failed_retained") "Failed termination must return stop_failed_retained, got $step1"
        Assert-True ($null -ne $runningMap["api"] -and $runningMap["api"].Id -eq $svcProc.Id) "Failed termination must retain live process reference"

        # Removing stop flag while original process is still alive must NOT spawn a replacement
        $step2 = Invoke-SupervisedServiceStep -Key "api" -RunningProcs $runningMap -DescendantMeta $descMap -RootMeta $rootMeta -StopRequested $false -StartServiceCallback { $relaunchCount++; $null }
        Assert-True ($step2 -eq "running" -and $relaunchCount -eq 0) "Supervisor must not relaunch while original process is still alive"

        # Retry stop without failing hook succeeds and clears reference
        $step3 = Invoke-SupervisedServiceStep -Key "api" -RunningProcs $runningMap -DescendantMeta $descMap -RootMeta $rootMeta -StopRequested $true -StopTimeoutSeconds 5 -StartServiceCallback { $relaunchCount++; $null }
        Assert-True ($step3 -eq "stopped") "Retry stop should succeed and return stopped, got $step3"
        Assert-True ($null -eq $runningMap["api"]) "Successful stop must clear runningProcs reference"
    } finally {
        if ($svcProc -and (-not $svcProc.HasExited)) {
            Stop-Process -Id $svcProc.Id -Force -ErrorAction SilentlyContinue
        }
    }

    # Verify Invoke-SupervisedServiceStep catches orphaned descendant after wrapper exits between loop ticks
    $wrapOrphanFile = Join-Path $tempDir "step11-orphan.pid"
    $escWrapOrphanFile = $wrapOrphanFile -replace "'", "''"
    $wrap11Cmd = "`$c = Start-Process powershell.exe -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 25' -PassThru -WindowStyle Hidden; `$c.Id | Set-Content '$escWrapOrphanFile'; exit 0"
    $wrap11Proc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", $wrap11Cmd -PassThru -WindowStyle Hidden
    $wrap11Ticks = Get-ProcessCreationTicks -ProcessId $wrap11Proc.Id
    Assert-True ($wrap11Proc.WaitForExit(5000)) "Step 11 wrapper process did not exit within 5 seconds"
    $wrapDeadline = [datetime]::UtcNow.AddSeconds(5)
    while ((-not (Test-Path $wrapOrphanFile)) -and ([datetime]::UtcNow -lt $wrapDeadline)) {
        Start-Sleep -Milliseconds 50
    }
    Assert-True (Test-Path $wrapOrphanFile) "Step 11 wrapper did not record child PID"
    [int]$wrapOrphanPid = [int]((Get-Content $wrapOrphanFile -Raw).Trim())
    try {
        $wrapRunning = @{ "worker" = $wrap11Proc }
        $wrapDesc = @{ "worker" = @() }
        $wrapRoot = @{ "worker" = [pscustomobject]@{ Pid = [int]$wrap11Proc.Id; CreatedTicks = $wrap11Ticks } }
        $wrapRelaunch = 0
        $wrapStep = Invoke-SupervisedServiceStep -Key "worker" -RunningProcs $wrapRunning -DescendantMeta $wrapDesc -RootMeta $wrapRoot -StopRequested $false -StartServiceCallback { $wrapRelaunch++; $null }
        Assert-True ($wrapStep -eq "running" -and $wrapRelaunch -eq 0) "Exited wrapper with live descendant must remain running without relaunch (got $wrapStep, relaunch=$wrapRelaunch)"
        Assert-True ((@($wrapDesc["worker"] | Where-Object { $_.Pid -eq $wrapOrphanPid }).Count) -ge 1) "Orphaned descendant must be recorded in DescendantMeta"
    } finally {
        Stop-ProcessTreeAndVerify -ProcessId $wrap11Proc.Id -KnownDescendantPids @($wrapOrphanPid) -TimeoutSeconds 5 | Out-Null
    }

    # 12. Major D: Dead supervisor with live children in staging-pids.json:
    # failed recovery blocks startup & preserves manifest; successful recovery cleans up & blocks second stack.
    $recDir = Join-Path $tempDir "recovery"
    New-Item -ItemType Directory -Force -Path $recDir | Out-Null
    $recLock = Join-Path $recDir "supervisor.lock"
    $recPid = Join-Path $recDir "supervisor.pid"
    $recStaging = Join-Path $recDir "staging-pids.json"
    $orphanChild = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 20" -PassThru -WindowStyle Hidden
    try {
        "999998" | Set-Content $recPid
        @{ "api" = $orphanChild.Id } | ConvertTo-Json | Set-Content $recStaging

        # Failed recovery leaves child alive, preserves staging-pids.json, and blocks Acquire-SupervisorLock
        $failedRecoveryBlocked = $false
        try {
            Acquire-SupervisorLock -LockFile $recLock -PidFile $recPid -OwnerPid $PID -OwnerToken "new-gen" -StagingPidsFile $recStaging -TerminateHook { param($id, $d) throw "cannot kill orphan" } | Out-Null
        } catch {
            $failedRecoveryBlocked = ($_.Exception.Message -match "failed to recover unresolved staging children")
        }
        Assert-True $failedRecoveryBlocked "Acquire-SupervisorLock must block new startup when unresolved children recovery fails"
        Assert-True (Test-Path $recStaging) "Failed recovery must preserve staging-pids.json"
        Assert-True (-not (Test-Path $recLock)) "Failed recovery must not grant new supervisor lock"

        # Successful recovery stops lingering child, clears old staging-pids.json, acquires lock, and blocks second stack
        $tokRec = Acquire-SupervisorLock -LockFile $recLock -PidFile $recPid -OwnerPid $PID -OwnerToken "new-gen" -StagingPidsFile $recStaging
        Assert-True ($tokRec -eq "new-gen") "Successful recovery must grant ownership token"
        Assert-True (-not (Test-LiveProcessId -ProcessId $orphanChild.Id)) "Successful recovery must terminate orphaned child process"
        Assert-True (-not (Test-Path $recStaging)) "Successful recovery must clear resolved old staging-pids.json"

        $secondBlocked = $false
        try {
            Acquire-SupervisorLock -LockFile $recLock -PidFile $recPid -OwnerPid 999997 -OwnerToken "second-gen" -StagingPidsFile $recStaging | Out-Null
        } catch {
            $secondBlocked = ($_.Exception.Message -match "already held by active PID")
        }
        Assert-True $secondBlocked "Second concurrent stack must be blocked after recovery lock is acquired"
        Release-SupervisorOwnershipFiles -LockFile $recLock -OwnerPid $PID -OwnerToken "new-gen" -PidFile $recPid -StagingPidsFile $recStaging | Out-Null
    } finally {
        if ($orphanChild -and (-not $orphanChild.HasExited)) {
            Stop-Process -Id $orphanChild.Id -Force -ErrorAction SilentlyContinue
        }
    }

    # 13. Descendant verification when wrapper process exits early leaving orphaned grandchild alive.
    $orphanPidFile = Join-Path $tempDir "orphan-grandchild.pid"
    $escapedOrphanPidFile = $orphanPidFile -replace "'", "''"
    $wrapperCmd = "`$c = Start-Process powershell.exe -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 25' -PassThru -WindowStyle Hidden; `$c.Id | Set-Content '$escapedOrphanPidFile'; exit 0"
    $wrapperProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", $wrapperCmd -PassThru -WindowStyle Hidden
    Assert-True ($wrapperProc.WaitForExit(5000)) "Wrapper process did not exit within 5 seconds"
    $waitDeadline = [datetime]::UtcNow.AddSeconds(5)
    while ((-not (Test-Path $orphanPidFile)) -and ([datetime]::UtcNow -lt $waitDeadline)) {
        Start-Sleep -Milliseconds 50
    }
    Assert-True (Test-Path $orphanPidFile) "Test setup failed to record spawned grandchild PID"
    [int]$orphanPid = [int]((Get-Content $orphanPidFile -Raw).Trim())
    try {
        Assert-True (Test-LiveProcessId -ProcessId $orphanPid) "Orphaned grandchild should remain live after wrapper exits"
        $stoppedTree = Stop-ProcessTreeAndVerify -ProcessId $wrapperProc.Id -KnownDescendantPids @($orphanPid) -TimeoutSeconds 5
        Assert-True $stoppedTree "Stop-ProcessTreeAndVerify must stop orphaned descendant even when wrapper exited"
        Assert-True (-not (Test-LiveProcessId -ProcessId $orphanPid)) "Orphaned grandchild must be terminated after Stop-ProcessTreeAndVerify"
    } finally {
        if (Test-LiveProcessId -ProcessId $orphanPid) {
            Stop-Process -Id $orphanPid -Force -ErrorAction SilentlyContinue
        }
    }

    # 14. Launcher vs Supervisor PID role distinction and generational stop cleanup fence.
    $genDir = Join-Path $tempDir "generation"
    New-Item -ItemType Directory -Force -Path $genDir | Out-Null
    $genLock = Join-Path $genDir "supervisor.lock"
    $genPid = Join-Path $genDir "supervisor.pid"
    $genStop = Join-Path $genDir "supervisor.stop"
    $genStaging = Join-Path $genDir "staging-pids.json"
    # Lock held in 'launcher' role with $PID must NEVER return $PID in Get-LockTrackedSupervisorPids
    Acquire-SupervisorLock -LockFile $genLock -PidFile $genPid -OwnerPid $PID -OwnerToken "gen1-token" -Role "launcher" -StagingPidsFile $genStaging | Out-Null
    $supPidsWhileLaunching = @(Get-LockTrackedSupervisorPids -PidFile $genPid -LockFile $genLock -ExpectedToken "gen1-token")
    Assert-True ($supPidsWhileLaunching.Count -eq 0) "Launcher PID must NEVER be treated as supervisor PID"

    # Once claimed by supervisor role, Get-LockTrackedSupervisorPids returns supervisor PID
    $fakeSup = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 20" -PassThru -WindowStyle Hidden
    try {
        Claim-SupervisorLockOwnership -LockFile $genLock -PidFile $genPid -OwnerPid $fakeSup.Id -ExpectedToken "gen1-token" -StagingPidsFile $genStaging | Out-Null
        $supPidsAfterClaim = @(Get-LockTrackedSupervisorPids -PidFile $genPid -LockFile $genLock -ExpectedToken "gen1-token")
        Assert-True ($supPidsAfterClaim -contains $fakeSup.Id) "Supervisor PID must be tracked after claim"

        # Simulate newer live generation acquiring lock before old stop cleanup runs: old cleanup must preserve newer files
        $newGenProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 20" -PassThru -WindowStyle Hidden
        try {
            Stop-Process -Id $fakeSup.Id -Force -ErrorAction SilentlyContinue
            $fakeSup.WaitForExit(3000) | Out-Null
            Acquire-SupervisorLock -LockFile $genLock -PidFile $genPid -OwnerPid $newGenProc.Id -OwnerToken "gen2-token" -Role "supervisor" -StagingPidsFile $genStaging | Out-Null
            "stop" | Set-Content $genStop
            $cleanupOld = Complete-StopScriptOwnershipCleanup -LockFile $genLock -StoppedToken "gen1-token" -PidFile $genPid -StopFile $genStop -StagingPidsFile $genStaging -LogsDir $genDir
            Assert-True (-not $cleanupOld) "Complete-StopScriptOwnershipCleanup must return false when a newer live generation owns lock"
            Assert-True (Test-Path $genLock) "Shutdown cleanup must not delete newer live generation's lock"
            Release-SupervisorOwnershipFiles -LockFile $genLock -OwnerPid $newGenProc.Id -OwnerToken "gen2-token" -PidFile $genPid -StopFile $genStop -StagingPidsFile $genStaging | Out-Null
        } finally {
            if ($newGenProc -and (-not $newGenProc.HasExited)) {
                Stop-Process -Id $newGenProc.Id -Force -ErrorAction SilentlyContinue
            }
        }
    } finally {
        if ($fakeSup -and (-not $fakeSup.HasExited)) {
            Stop-Process -Id $fakeSup.Id -Force -ErrorAction SilentlyContinue
        }
    }

    # 15. Mutex-serialized concurrent stale-lock reclamation: two parallel processes race Acquire-SupervisorLock;
    # strictly one acquires and the second is blocked cleanly with exact active-lock error.
    $raceDir = Join-Path $tempDir "mutex-race"
    New-Item -ItemType Directory -Force -Path $raceDir | Out-Null
    $raceLock = Join-Path $raceDir "supervisor.lock"
    $racePid = Join-Path $raceDir "supervisor.pid"
    '{"pid":999996,"role":"supervisor","token":"dead-race","createdAt":"2026-01-01T00:00:00Z"}' | Set-Content $raceLock
    $ackLibEsc = (Join-Path $scriptsDir "lib\supervisor-ack.ps1") -replace "'", "''"
    $raceLockEsc = $raceLock -replace "'", "''"
    $racePidEsc = $racePid -replace "'", "''"
    $out1 = Join-Path $raceDir "racer1.txt"
    $out2 = Join-Path $raceDir "racer2.txt"
    $out1Esc = $out1 -replace "'", "''"
    $out2Esc = $out2 -replace "'", "''"
    $racerScript = {
        param($tok, $outPath)
        $body = @"
. '$ackLibEsc'
try {
    Acquire-SupervisorLock -LockFile '$raceLockEsc' -PidFile '$racePidEsc' -OwnerPid `$PID -OwnerToken '$tok' | Out-Null
    'WON' | Set-Content '$outPath'
    `$dl = [datetime]::UtcNow.AddSeconds(12)
    while ((-not ((Test-Path '$out1Esc') -and (Test-Path '$out2Esc'))) -and ([datetime]::UtcNow -lt `$dl)) {
        Start-Sleep -Milliseconds 50
    }
} catch {
    ('LOST:' + `$_.Exception.Message) | Set-Content '$outPath'
}
"@
        [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($body))
    }
    $enc1 = (& $racerScript "racer-1" $out1Esc)
    $enc2 = (& $racerScript "racer-2" $out2Esc)
    $p1 = Start-Process powershell.exe -ArgumentList "-NoProfile", "-EncodedCommand", $enc1 -PassThru -WindowStyle Hidden
    $p2 = Start-Process powershell.exe -ArgumentList "-NoProfile", "-EncodedCommand", $enc2 -PassThru -WindowStyle Hidden
    try {
        Assert-True ($p1.WaitForExit(20000)) "Racer 1 did not finish within 20 seconds"
        Assert-True ($p2.WaitForExit(20000)) "Racer 2 did not finish within 20 seconds"
        Assert-True (Test-Path $out1) "Racer 1 did not produce result file"
        Assert-True (Test-Path $out2) "Racer 2 did not produce result file"
        $res1 = (Get-Content $out1 -Raw).Trim()
        $res2 = (Get-Content $out2 -Raw).Trim()
        $winners = @($res1, $res2 | Where-Object { $_ -eq "WON" })
        $losers = @($res1, $res2 | Where-Object { $_ -match "^LOST:" })
        Assert-True ($winners.Count -eq 1 -and $losers.Count -eq 1) "Concurrent stale-lock race must produce exactly 1 winner and 1 loser (got r1=$res1, r2=$res2)"
        Assert-True ($losers[0] -match "already held by active PID") "Loser must fail specifically on active lock contention, got: $($losers[0])"
    } finally {
        foreach ($rp in @($p1, $p2)) {
            if ($rp -and (-not $rp.HasExited)) {
                Stop-Process -Id $rp.Id -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # 16. Pending launcher cancellation: stop requests mark active launcher cancelled,
    # block subsequent Claim-SupervisorLockOwnership, and respect live launcher lifetime during cleanup.
    $cancelDir = Join-Path $tempDir "pending-cancel"
    $cancelLogs = Join-Path $cancelDir "logs"
    New-Item -ItemType Directory -Force -Path $cancelLogs | Out-Null
    $cLock = Join-Path $cancelDir "supervisor.lock"
    $cPid = Join-Path $cancelDir "supervisor.pid"
    $cStop = Join-Path $cancelDir "supervisor.stop"
    $cStaging = Join-Path $cancelDir "staging-pids.json"
    $dummyLauncher = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", "Start-Sleep -Seconds 20" -PassThru -WindowStyle Hidden
    try {
        $tok16 = Acquire-SupervisorLock -LockFile $cLock -PidFile $cPid -OwnerPid $dummyLauncher.Id -OwnerToken "gen-16" -Role "launcher" -StagingPidsFile $cStaging
        Assert-True ($tok16 -eq "gen-16") "Expected pending launcher lock token gen-16"

        $cancelledInfo = Request-SupervisorGenerationCancellation -LockFile $cLock -StopFile $cStop
        Assert-True ($null -ne $cancelledInfo -and $cancelledInfo.Token -eq "gen-16") "Cancellation must return pending launcher lock info"
        $lockAfterCancel = Read-SupervisorLockInfo -LockFile $cLock
        Assert-True ($lockAfterCancel -and $lockAfterCancel.Cancelled) "Lock info must have Cancelled=true after cancellation"
        Assert-True (Test-Path $cStop) "Stop sentinel file must exist after cancellation"

        $claimRejected = $false
        try {
            Claim-SupervisorLockOwnership -LockFile $cLock -PidFile $cPid -OwnerPid $PID -ExpectedToken "gen-16" -StagingPidsFile $cStaging | Out-Null
        } catch {
            $claimRejected = ($_.Exception.Message -match "cancelled by stop-local-staging")
        }
        Assert-True $claimRejected "Claim-SupervisorLockOwnership must reject cancelled generation"

        $cleanupWhileLauncherLive = Complete-StopScriptOwnershipCleanup -LockFile $cLock -StoppedToken "gen-16" -PidFile $cPid -StopFile $cStop -StagingPidsFile $cStaging -LogsDir $cancelLogs
        Assert-True (-not $cleanupWhileLauncherLive) "Cleanup must return false while pending cancelled launcher is still live"
        Assert-True (Test-Path $cLock) "Cleanup must not delete lock while pending cancelled launcher is still live"

        Stop-Process -Id $dummyLauncher.Id -Force -ErrorAction SilentlyContinue
        $dummyLauncher.WaitForExit(3000) | Out-Null
        $cleanupAfterExit = Complete-StopScriptOwnershipCleanup -LockFile $cLock -StoppedToken "gen-16" -PidFile $cPid -StopFile $cStop -StagingPidsFile $cStaging -LogsDir $cancelLogs
        Assert-True $cleanupAfterExit "Cleanup must succeed once cancelled launcher exits"
        Assert-True (-not (Test-Path $cLock)) "Lock file must be removed once cancelled launcher exits"
    } finally {
        if ($dummyLauncher -and (-not $dummyLauncher.HasExited)) {
            Stop-Process -Id $dummyLauncher.Id -Force -ErrorAction SilentlyContinue
        }
    }

    # 17. Corrupt staging-pids.json blocks startup and preserves manifest; exited seed still discovers live child.
    $corruptDir = Join-Path $tempDir "corrupt-manifest"
    New-Item -ItemType Directory -Force -Path $corruptDir | Out-Null
    $corruptLock = Join-Path $corruptDir "supervisor.lock"
    $corruptPid = Join-Path $corruptDir "supervisor.pid"
    $corruptStaging = Join-Path $corruptDir "staging-pids.json"
    "{ not-valid-json" | Set-Content $corruptStaging
    $corruptBlocked = $false
    try {
        Acquire-SupervisorLock -LockFile $corruptLock -PidFile $corruptPid -OwnerPid $PID -OwnerToken "corrupt-gen" -StagingPidsFile $corruptStaging | Out-Null
    } catch {
        $corruptBlocked = ($_.Exception.Message -match "unreadable or malformed")
    }
    Assert-True $corruptBlocked "Corrupt staging-pids.json must block Acquire-SupervisorLock"
    Assert-True (Test-Path $corruptStaging) "Corrupt staging-pids.json must be preserved on blocked startup"

    $seedChildFile = Join-Path $tempDir "exited-seed-child.pid"
    $escSeedChildFile = $seedChildFile -replace "'", "''"
    $seedCmd = "`$c = Start-Process powershell.exe -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 25' -PassThru -WindowStyle Hidden; `$c.Id | Set-Content '$escSeedChildFile'; exit 0"
    $exitedSeedProc = Start-Process powershell.exe -ArgumentList "-NoProfile", "-Command", $seedCmd -PassThru -WindowStyle Hidden
    $exitedSeedTicks = Get-ProcessCreationTicks -ProcessId $exitedSeedProc.Id
    Assert-True ($exitedSeedProc.WaitForExit(5000)) "Exited seed setup process did not exit within 5 seconds"
    $seedWait = [datetime]::UtcNow.AddSeconds(5)
    while ((-not (Test-Path $seedChildFile)) -and ([datetime]::UtcNow -lt $seedWait)) { Start-Sleep -Milliseconds 50 }
    Assert-True (Test-Path $seedChildFile) "Exited seed process failed to record child PID"
    [int]$seedChildPid = [int]((Get-Content $seedChildFile -Raw).Trim())
    try {
        $seedObj = [pscustomobject]@{ Pid = [int]$exitedSeedProc.Id; CreatedTicks = [long]$exitedSeedTicks }
        $traversed = @(Get-DescendantProcessIds -RootPid 0 -SeedEntries @($seedObj))
        Assert-True ((@($traversed | Where-Object { $_.Pid -eq $seedChildPid }).Count) -eq 1) "Get-DescendantProcessIds must still traverse live children from an exited seed"
    } finally {
        Stop-ProcessTreeAndVerify -ProcessId $exitedSeedProc.Id -KnownDescendants @([pscustomobject]@{ Pid = $seedChildPid; CreatedTicks = 0 }) -TimeoutSeconds 5 | Out-Null
    }

    Write-Host "start-local-staging lock, ownership, child-tracking, and acknowledgement regression tests passed (17/17)."
} finally {
    Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
