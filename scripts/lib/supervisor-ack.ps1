function Clear-StaleSupervisorPidFile {
    param([Parameter(Mandatory = $true)][string]$PidFile)

    if (-not (Test-Path $PidFile)) {
        return
    }

    $rawPid = ""
    try {
        $rawPid = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
        if ($null -eq $rawPid) { $rawPid = "" }
        $rawPid = $rawPid.Trim()
    } catch {
        $rawPid = ""
    }

    [int]$existingPid = 0
    if (-not [int]::TryParse($rawPid, [ref]$existingPid) -or $existingPid -le 0) {
        Remove-Item $PidFile -Force -ErrorAction SilentlyContinue
        return
    }

    $existingProc = Get-Process -Id $existingPid -ErrorAction SilentlyContinue
    if (-not $existingProc -or $existingProc.HasExited) {
        Remove-Item $PidFile -Force -ErrorAction SilentlyContinue
    }
}

function Wait-SupervisorPidAcknowledgement {
    param(
        [Parameter(Mandatory = $true)][System.Diagnostics.Process]$Process,
        [Parameter(Mandatory = $true)][string]$PidFile,
        [double]$TimeoutSeconds = 10,
        [int]$PollMilliseconds = 250
    )

    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)

    while ($true) {
        $observedPid = $null
        if (Test-Path $PidFile) {
            try {
                $rawContent = Get-Content $PidFile -Raw -ErrorAction Stop
                if ($null -ne $rawContent) {
                    $trimmed = $rawContent.Trim()
                    if ($trimmed -ne "") {
                        $observedPid = $trimmed
                    }
                }
            } catch {
                # Transient sharing violation while the child writes the PID file; retry until deadline.
                $observedPid = $null
            }
        }

        [int]$parsedPid = 0
        if ($null -ne $observedPid -and [int]::TryParse($observedPid, [ref]$parsedPid) -and $parsedPid -eq $Process.Id) {
            if ($Process.HasExited) {
                throw "Supervisor process (PID $($Process.Id)) exited prematurely with exit code $($Process.ExitCode)."
            }
            return $parsedPid
        }

        if ($Process.HasExited) {
            throw "Supervisor process (PID $($Process.Id)) exited prematurely with exit code $($Process.ExitCode)."
        }

        if ([datetime]::UtcNow -ge $deadline) {
            $detail = if ($null -eq $observedPid) {
                "PID file was not written"
            } else {
                "found stale or mismatched PID '$observedPid'"
            }
            throw "Timed out after $TimeoutSeconds seconds waiting for supervisor process (PID $($Process.Id)) to acknowledge startup in '$PidFile' ($detail)."
        }

        Start-Sleep -Milliseconds $PollMilliseconds
    }
}

function Test-LiveProcessId {
    param([int]$ProcessId)

    if ($ProcessId -le 0) {
        return $false
    }
    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    return ($null -ne $proc -and (-not $proc.HasExited))
}

function Read-SupervisorLockInfo {
    param([Parameter(Mandatory = $true)][string]$LockFile)

    if (-not (Test-Path $LockFile)) {
        return $null
    }

    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            $raw = Get-Content $LockFile -Raw -ErrorAction Stop
            if ([string]::IsNullOrWhiteSpace($raw)) {
                Start-Sleep -Milliseconds 40
                continue
            }
            $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
            return [pscustomobject]@{
                Pid       = [int]$parsed.pid
                Token     = [string]$parsed.token
                CreatedAt = [string]$parsed.createdAt
            }
        } catch {
            if (-not (Test-Path $LockFile)) {
                return $null
            }
            Start-Sleep -Milliseconds 40
        }
    }

    return [pscustomobject]@{
        Pid       = 0
        Token     = ""
        CreatedAt = ""
    }
}

function Write-SupervisorLockContent {
    param(
        [Parameter(Mandatory = $true)][System.IO.FileStream]$Stream,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [Parameter(Mandatory = $true)][string]$OwnerToken
    )

    $payload = @{
        pid       = $OwnerPid
        token     = $OwnerToken
        createdAt = [datetime]::UtcNow.ToString("o")
    } | ConvertTo-Json -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.Flush()
}

function Acquire-SupervisorLock {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][string]$PidFile,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [Parameter(Mandatory = $true)][string]$OwnerToken,
        [int]$MaxAttempts = 5
    )

    $lockDir = Split-Path -Parent $LockFile
    if ($lockDir) {
        New-Item -ItemType Directory -Force -Path $lockDir | Out-Null
    }

    # Refuse immediately if supervisor.pid already points to a live process.
    if (Test-Path $PidFile) {
        $rawPid = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
        [int]$activePid = 0
        if ($rawPid -and [int]::TryParse($rawPid.Trim(), [ref]$activePid) -and (Test-LiveProcessId -ProcessId $activePid)) {
            throw "Refusing to start: TransactX local staging supervisor is already running with PID $activePid. Stop it first with scripts/stop-local-staging.ps1."
        }
    }

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            $fs = [System.IO.File]::Open($LockFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try {
                Write-SupervisorLockContent -Stream $fs -OwnerPid $OwnerPid -OwnerToken $OwnerToken
            } finally {
                $fs.Dispose()
            }
            return $OwnerToken
        } catch [System.IO.IOException] {
            $existing = Read-SupervisorLockInfo -LockFile $LockFile
            if ($null -ne $existing) {
                $sameCaller = ($existing.Pid -eq $OwnerPid -and $existing.Token -eq $OwnerToken)
                if ((-not $sameCaller) -and (Test-LiveProcessId -ProcessId $existing.Pid)) {
                    throw "Refusing to start: supervisor startup/run lock '$LockFile' is already held by active PID $($existing.Pid)."
                }
                # Only remove stale lock if owning process is gone or content was corrupt after wait retries.
                if (-not $sameCaller) {
                    Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
                } else {
                    return $OwnerToken
                }
            }
            Start-Sleep -Milliseconds 50
        }
    }

    throw "Failed to acquire supervisor lock '$LockFile' after $MaxAttempts attempts due to concurrent contention."
}

function Claim-SupervisorLockOwnership {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][string]$PidFile,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [Parameter(Mandatory = $true)][string]$ExpectedToken
    )

    $existing = Read-SupervisorLockInfo -LockFile $LockFile
    if ($null -eq $existing) {
        # Direct/standalone claim if no launcher lock exists yet.
        return Acquire-SupervisorLock -LockFile $LockFile -PidFile $PidFile -OwnerPid $OwnerPid -OwnerToken $ExpectedToken
    }

    if ($existing.Token -ne $ExpectedToken) {
        if (Test-LiveProcessId -ProcessId $existing.Pid) {
            throw "Refusing to start: supervisor lock '$LockFile' belongs to active PID $($existing.Pid) with a different ownership token."
        }
        return Acquire-SupervisorLock -LockFile $LockFile -PidFile $PidFile -OwnerPid $OwnerPid -OwnerToken $ExpectedToken
    }

    $payload = @{
        pid       = $OwnerPid
        token     = $ExpectedToken
        createdAt = [datetime]::UtcNow.ToString("o")
    } | ConvertTo-Json -Compress
    $payload | Set-Content -Path $LockFile -Encoding UTF8
    return $ExpectedToken
}

function Stop-ProcessTreeAndVerify {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [double]$TimeoutSeconds = 5,
        [int]$PollMilliseconds = 100
    )

    if (-not (Test-LiveProcessId -ProcessId $ProcessId)) {
        return $true
    }

    & taskkill.exe /PID $ProcessId /T /F 2>$null | Out-Null

    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([datetime]::UtcNow -lt $deadline) {
        if (-not (Test-LiveProcessId -ProcessId $ProcessId)) {
            return $true
        }
        Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds $PollMilliseconds
    }

    if (-not (Test-LiveProcessId -ProcessId $ProcessId)) {
        return $true
    }

    throw "Process PID $ProcessId failed to terminate within $TimeoutSeconds seconds."
}

function Release-SupervisorOwnershipFiles {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [string]$OwnerToken = "",
        [string]$PidFile = "",
        [string]$StopFile = "",
        [string]$StagingPidsFile = "",
        [int]$LauncherPid = 0
    )

    $existing = Read-SupervisorLockInfo -LockFile $LockFile
    $ownsLock = $false
    if ($null -ne $existing) {
        $pidMatches = ($existing.Pid -eq $OwnerPid) -or ($LauncherPid -gt 0 -and $existing.Pid -eq $LauncherPid)
        $tokenMatches = ([string]::IsNullOrEmpty($OwnerToken)) -or ($existing.Token -eq $OwnerToken)
        if ($pidMatches -and $tokenMatches) {
            $ownsLock = $true
        }
    } elseif ($PidFile -and (Test-Path $PidFile)) {
        $rawPid = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
        [int]$filePid = 0
        if ($rawPid -and [int]::TryParse($rawPid.Trim(), [ref]$filePid) -and $filePid -eq $OwnerPid) {
            $ownsLock = $true
        }
    }

    if (-not $ownsLock) {
        return $false
    }

    if ($PidFile -and (Test-Path $PidFile)) {
        $rawPid = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
        [int]$filePid = 0
        if (-not ($rawPid -and [int]::TryParse($rawPid.Trim(), [ref]$filePid)) -or $filePid -eq $OwnerPid) {
            Remove-Item $PidFile -Force -ErrorAction SilentlyContinue
        }
    }
    if ($StopFile -and (Test-Path $StopFile)) {
        Remove-Item $StopFile -Force -ErrorAction SilentlyContinue
    }
    if ($StagingPidsFile -and (Test-Path $StagingPidsFile)) {
        Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $LockFile) {
        Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
    }

    return $true
}
