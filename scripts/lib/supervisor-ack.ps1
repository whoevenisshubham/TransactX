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
