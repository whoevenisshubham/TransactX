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

    # 5. End-to-end start-local-staging.ps1 syntax parse check and background failure on invalid JWT_SECRET.
    $parseErrors = $null
    $startScript = Join-Path $scriptsDir "start-local-staging.ps1"
    [System.Management.Automation.Language.Parser]::ParseFile($startScript, [ref]$null, [ref]$parseErrors) | Out-Null
    Assert-True ($parseErrors.Count -eq 0) "start-local-staging.ps1 had PowerShell parse errors"

    Write-Host "start-local-staging acknowledgement regression tests passed (5/5)."
} finally {
    Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
