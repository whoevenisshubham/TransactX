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

function Get-SupervisorMutexName {
    param([Parameter(Mandatory = $true)][string]$LockFile)

    $normalized = ([System.IO.Path]::GetFullPath($LockFile)).ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($normalized)
        $hashBytes = $sha.ComputeHash($bytes)
        $hex = ([System.BitConverter]::ToString($hashBytes) -replace "-", "").Substring(0, 24)
        return "Local\TransactXSupervisor_$hex"
    } finally {
        $sha.Dispose()
    }
}

function Invoke-WithSupervisorMutex {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [int]$TimeoutMilliseconds = 15000
    )

    $mutexName = Get-SupervisorMutexName -LockFile $LockFile
    $mutex = New-Object System.Threading.Mutex($false, $mutexName)
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne($TimeoutMilliseconds)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "Timed out waiting for supervisor mutex '$mutexName'."
        }
        return (& $ScriptBlock)
    } finally {
        if ($acquired) {
            try { $mutex.ReleaseMutex() } catch { }
        }
        $mutex.Dispose()
    }
}

function Get-DescendantProcessIds {
    param(
        [Parameter(Mandatory = $true)][int]$RootPid,
        [int[]]$SeedPids = @()
    )

    if ($RootPid -le 0) {
        return @()
    }

    $allProcs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Select-Object ProcessId, ParentProcessId, CreationDate)
    if ($allProcs.Count -eq 0) {
        return @($SeedPids | Where-Object { $_ -gt 0 -and $_ -ne $RootPid -and (Test-LiveProcessId -ProcessId $_) } | Select-Object -Unique)
    }

    $procById = @{}
    $childrenByParent = @{}
    foreach ($proc in $allProcs) {
        [int]$cid = [int]$proc.ProcessId
        [int]$pidParent = [int]$proc.ParentProcessId
        $procById[$cid] = $proc
        if (-not $childrenByParent.ContainsKey($pidParent)) {
            $childrenByParent[$pidParent] = New-Object System.Collections.Generic.List[int]
        }
        $childrenByParent[$pidParent].Add($cid)
    }

    $rootCreation = $null
    if ($procById.ContainsKey($RootPid)) {
        $rootCreation = $procById[$RootPid].CreationDate
    }

    $visited = New-Object "System.Collections.Generic.HashSet[int]"
    $queue = New-Object "System.Collections.Generic.Queue[int]"
    $queue.Enqueue($RootPid)

    foreach ($seed in $SeedPids) {
        if ($seed -gt 0 -and $seed -ne $RootPid -and $procById.ContainsKey($seed) -and $visited.Add($seed)) {
            $queue.Enqueue($seed)
        }
    }

    $descendants = New-Object "System.Collections.Generic.List[int]"
    foreach ($seed in $visited) {
        $descendants.Add($seed)
    }

    while ($queue.Count -gt 0) {
        $curr = $queue.Dequeue()
        if ($childrenByParent.ContainsKey($curr)) {
            foreach ($child in $childrenByParent[$curr]) {
                if ($child -ne $RootPid) {
                    if ($curr -eq $RootPid -and $null -ne $rootCreation -and $procById.ContainsKey($child)) {
                        $childCreation = $procById[$child].CreationDate
                        if ($null -ne $childCreation -and $childCreation -lt $rootCreation) {
                            continue
                        }
                    }
                    if ($visited.Add($child)) {
                        $descendants.Add($child)
                        $queue.Enqueue($child)
                    }
                }
            }
        }
    }

    return @($descendants)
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
            $role = if ($parsed.PSObject.Properties.Name -contains "role" -and $parsed.role) { [string]$parsed.role } else { "supervisor" }
            $launcherPid = if ($parsed.PSObject.Properties.Name -contains "launcherPid") { [int]$parsed.launcherPid } else { 0 }
            $supervisorPid = if ($parsed.PSObject.Properties.Name -contains "supervisorPid") { [int]$parsed.supervisorPid } else { if ($role -eq "supervisor") { [int]$parsed.pid } else { 0 } }
            return [pscustomobject]@{
                Pid           = [int]$parsed.pid
                Role          = $role
                LauncherPid   = $launcherPid
                SupervisorPid = $supervisorPid
                Token         = [string]$parsed.token
                CreatedAt     = [string]$parsed.createdAt
            }
        } catch {
            if (-not (Test-Path $LockFile)) {
                return $null
            }
            Start-Sleep -Milliseconds 40
        }
    }

    return [pscustomobject]@{
        Pid           = 0
        Role          = "unknown"
        LauncherPid   = 0
        SupervisorPid = 0
        Token         = ""
        CreatedAt     = ""
    }
}

function Write-SupervisorLockContent {
    param(
        [Parameter(Mandatory = $true)][System.IO.FileStream]$Stream,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [Parameter(Mandatory = $true)][string]$OwnerToken,
        [string]$Role = "supervisor",
        [int]$LauncherPid = 0,
        [int]$SupervisorPid = 0
    )

    if ($SupervisorPid -eq 0 -and $Role -eq "supervisor") {
        $SupervisorPid = $OwnerPid
    }
    if ($LauncherPid -eq 0 -and $Role -eq "launcher") {
        $LauncherPid = $OwnerPid
    }

    $payload = @{
        pid           = $OwnerPid
        role          = $Role
        launcherPid   = $LauncherPid
        supervisorPid = $SupervisorPid
        token         = $OwnerToken
        createdAt     = [datetime]::UtcNow.ToString("o")
    } | ConvertTo-Json -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.Flush()
}

function Stop-ProcessTreeAndVerify {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [int[]]$KnownDescendantPids = @(),
        [double]$TimeoutSeconds = 5,
        [int]$PollMilliseconds = 100,
        [scriptblock]$TerminateHook = $null
    )

    $descendants = @(Get-DescendantProcessIds -RootPid $ProcessId -SeedPids $KnownDescendantPids)
    $targetPids = @($descendants + @($ProcessId) | Where-Object { $_ -gt 0 } | Select-Object -Unique)
    $liveBefore = @($targetPids | Where-Object { Test-LiveProcessId -ProcessId $_ })

    if ($liveBefore.Count -eq 0) {
        return $true
    }

    if ($null -ne $TerminateHook) {
        & $TerminateHook $ProcessId $descendants | Out-Null
    } else {
        foreach ($targetPid in $targetPids) {
            if (Test-LiveProcessId -ProcessId $targetPid) {
                & taskkill.exe /PID $targetPid /T /F 2>$null | Out-Null
            }
        }
    }

    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([datetime]::UtcNow -lt $deadline) {
        $expanded = @(Get-DescendantProcessIds -RootPid $ProcessId -SeedPids ($descendants + $KnownDescendantPids))
        $allWatch = @($expanded + $targetPids | Where-Object { $_ -gt 0 } | Select-Object -Unique)
        $stillAlive = @($allWatch | Where-Object { Test-LiveProcessId -ProcessId $_ })
        if ($stillAlive.Count -eq 0) {
            return $true
        }
        if ($null -eq $TerminateHook) {
            foreach ($alivePid in $stillAlive) {
                Stop-Process -Id $alivePid -Force -ErrorAction SilentlyContinue
            }
        }
        Start-Sleep -Milliseconds $PollMilliseconds
    }

    $finalWatch = @((Get-DescendantProcessIds -RootPid $ProcessId -SeedPids ($descendants + $KnownDescendantPids)) + $targetPids | Where-Object { $_ -gt 0 } | Select-Object -Unique)
    $remaining = @($finalWatch | Where-Object { Test-LiveProcessId -ProcessId $_ })
    if ($remaining.Count -eq 0) {
        return $true
    }

    throw "Process tree rooted at PID $ProcessId failed to terminate within $TimeoutSeconds seconds (remaining PID(s): $($remaining -join ', '))."
}

function Read-StagingPidsManifest {
    param([string]$StagingPidsFile)

    $result = @{}
    if ([string]::IsNullOrWhiteSpace($StagingPidsFile) -or (-not (Test-Path $StagingPidsFile))) {
        return $result
    }
    try {
        $raw = Get-Content $StagingPidsFile -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $result
        }
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($parsed) {
            foreach ($prop in $parsed.PSObject.Properties) {
                [int]$parsedPid = 0
                if ([int]::TryParse([string]$prop.Value, [ref]$parsedPid) -and $parsedPid -gt 0) {
                    $result[$prop.Name] = $parsedPid
                }
            }
        }
    } catch {
        return @{}
    }
    return $result
}

function Read-StagingDescendantsManifest {
    param([string]$DescendantsFile)

    $result = @{}
    if ([string]::IsNullOrWhiteSpace($DescendantsFile) -or (-not (Test-Path $DescendantsFile))) {
        return $result
    }
    try {
        $raw = Get-Content $DescendantsFile -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return $result
        }
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($parsed) {
            foreach ($prop in $parsed.PSObject.Properties) {
                $pidList = @()
                foreach ($v in @($prop.Value)) {
                    [int]$pNum = 0
                    if ([int]::TryParse([string]$v, [ref]$pNum) -and $pNum -gt 0) {
                        $pidList += $pNum
                    }
                }
                if ($pidList.Count -gt 0) {
                    $result[$prop.Name] = @($pidList | Select-Object -Unique)
                }
            }
        }
    } catch {
        return @{}
    }
    return $result
}

function Get-UnresolvedStagingChildren {
    param(
        [string]$StagingPidsFile,
        [string]$DescendantsFile = ""
    )

    if (-not $DescendantsFile -and $StagingPidsFile) {
        $DescendantsFile = Join-Path (Split-Path -Parent $StagingPidsFile) "staging-descendants.json"
    }

    $pidMap = Read-StagingPidsManifest -StagingPidsFile $StagingPidsFile
    $descMap = Read-StagingDescendantsManifest -DescendantsFile $DescendantsFile
    $unresolved = @{}

    $allKeys = @($pidMap.Keys + $descMap.Keys | Select-Object -Unique)
    foreach ($key in $allKeys) {
        [int]$rootPid = if ($pidMap.ContainsKey($key)) { [int]$pidMap[$key] } else { 0 }
        $seedPids = if ($descMap.ContainsKey($key)) { @($descMap[$key]) } else { @() }
        $liveDescendants = @()
        if ($rootPid -gt 0) {
            $liveDescendants = @(Get-DescendantProcessIds -RootPid $rootPid -SeedPids $seedPids | Where-Object { Test-LiveProcessId -ProcessId $_ })
        } else {
            $liveDescendants = @($seedPids | Where-Object { Test-LiveProcessId -ProcessId $_ })
        }
        $rootAlive = ($rootPid -gt 0 -and (Test-LiveProcessId -ProcessId $rootPid))
        if ($rootAlive -or $liveDescendants.Count -gt 0) {
            $unresolved[$key] = [pscustomobject]@{
                Key            = $key
                RootPid        = $rootPid
                RootAlive      = $rootAlive
                DescendantPids = @($liveDescendants | Select-Object -Unique)
            }
        }
    }
    return $unresolved
}

function Resolve-UnresolvedStagingChildren {
    param(
        [string]$StagingPidsFile,
        [string]$DescendantsFile = "",
        [switch]$AllowRecovery = $true,
        [double]$TimeoutSeconds = 5,
        [scriptblock]$TerminateHook = $null
    )

    if ([string]::IsNullOrWhiteSpace($StagingPidsFile)) {
        return $true
    }
    if (-not $DescendantsFile) {
        $DescendantsFile = Join-Path (Split-Path -Parent $StagingPidsFile) "staging-descendants.json"
    }

    $unresolved = Get-UnresolvedStagingChildren -StagingPidsFile $StagingPidsFile -DescendantsFile $DescendantsFile
    if ($unresolved.Count -eq 0) {
        Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
        if (Test-Path $DescendantsFile) {
            Remove-Item $DescendantsFile -Force -ErrorAction SilentlyContinue
        }
        return $true
    }

    if (-not $AllowRecovery) {
        $descSummary = ($unresolved.Keys | ForEach-Object { $e = $unresolved[$_]; "$_(root=$($e.RootPid),desc=$($e.DescendantPids -join ','))" }) -join "; "
        throw "Refusing to start: unresolved staging child processes from an earlier run are still alive: $descSummary"
    }

    $stillAlive = @{}
    $stillDesc = @{}
    $failures = @()
    foreach ($key in $unresolved.Keys) {
        $entry = $unresolved[$key]
        try {
            $stopTarget = if ($entry.RootPid -gt 0) { $entry.RootPid } else { $entry.DescendantPids[0] }
            Stop-ProcessTreeAndVerify -ProcessId $stopTarget -KnownDescendantPids $entry.DescendantPids -TimeoutSeconds $TimeoutSeconds -TerminateHook $TerminateHook | Out-Null
        } catch {
            $failures += "$($key): $($_.Exception.Message)"
        }

        $rootAliveNow = ($entry.RootPid -gt 0 -and (Test-LiveProcessId -ProcessId $entry.RootPid))
        $liveDescNow = @((Get-DescendantProcessIds -RootPid $entry.RootPid -SeedPids $entry.DescendantPids) | Where-Object { Test-LiveProcessId -ProcessId $_ })
        if ($rootAliveNow) {
            $stillAlive[$key] = $entry.RootPid
        } elseif ($liveDescNow.Count -gt 0) {
            $stillAlive[$key] = $liveDescNow[0]
        }
        if ($liveDescNow.Count -gt 0) {
            $stillDesc[$key] = @($liveDescNow)
        }
    }

    if ($stillAlive.Count -gt 0 -or $stillDesc.Count -gt 0 -or $failures.Count -gt 0) {
        if ($stillAlive.Count -gt 0) {
            $stillAlive | ConvertTo-Json | Set-Content -Path $StagingPidsFile -Encoding UTF8
        }
        if ($stillDesc.Count -gt 0) {
            $stillDesc | ConvertTo-Json | Set-Content -Path $DescendantsFile -Encoding UTF8
        }
        $summary = ($stillAlive.Keys | ForEach-Object { "$_=$($stillAlive[$_])" }) -join ", "
        throw "Refusing to start: failed to recover unresolved staging children ($summary). Details: $($failures -join '; ')"
    }

    Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
    if (Test-Path $DescendantsFile) {
        Remove-Item $DescendantsFile -Force -ErrorAction SilentlyContinue
    }
    return $true
}

function Acquire-SupervisorLock {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][string]$PidFile,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [Parameter(Mandatory = $true)][string]$OwnerToken,
        [string]$Role = "supervisor",
        [string]$StagingPidsFile = "",
        [string]$DescendantsFile = "",
        [bool]$RecoverUnresolvedChildren = $true,
        [scriptblock]$TerminateHook = $null,
        [int]$MaxAttempts = 5
    )

    $lockDir = Split-Path -Parent $LockFile
    if ($lockDir) {
        New-Item -ItemType Directory -Force -Path $lockDir | Out-Null
    }
    if (-not $StagingPidsFile -and $lockDir) {
        $StagingPidsFile = Join-Path $lockDir "staging-pids.json"
    }
    if (-not $DescendantsFile -and $StagingPidsFile) {
        $DescendantsFile = Join-Path (Split-Path -Parent $StagingPidsFile) "staging-descendants.json"
    }

    return (Invoke-WithSupervisorMutex -LockFile $LockFile -ScriptBlock {
        # 1. Refuse immediately if supervisor.pid already points to a live process.
        if (Test-Path $PidFile) {
            $rawPid = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
            [int]$activePid = 0
            if ($rawPid -and [int]::TryParse($rawPid.Trim(), [ref]$activePid) -and $activePid -ne $OwnerPid -and (Test-LiveProcessId -ProcessId $activePid)) {
                throw "Refusing to start: TransactX local staging supervisor is already running with PID $activePid. Stop it first with scripts/stop-local-staging.ps1."
            }
        }

        # 2. Check existing lock atomically inside mutex.
        $existing = Read-SupervisorLockInfo -LockFile $LockFile
        if ($null -ne $existing) {
            $sameCaller = ($existing.Pid -eq $OwnerPid -and $existing.Token -eq $OwnerToken)
            if ((-not $sameCaller) -and (Test-LiveProcessId -ProcessId $existing.Pid)) {
                throw "Refusing to start: supervisor startup/run lock '$LockFile' is already held by active PID $($existing.Pid) (role=$($existing.Role))."
            }
            if ($sameCaller) {
                return $OwnerToken
            }
        }

        # 3. Before removing stale lock or granting ownership, verify/recover any unresolved old child processes.
        Resolve-UnresolvedStagingChildren -StagingPidsFile $StagingPidsFile -DescendantsFile $DescendantsFile -AllowRecovery:$RecoverUnresolvedChildren -TerminateHook $TerminateHook | Out-Null

        if (Test-Path $LockFile) {
            Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
        }

        $fs = [System.IO.File]::Open($LockFile, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            Write-SupervisorLockContent -Stream $fs -OwnerPid $OwnerPid -OwnerToken $OwnerToken -Role $Role
        } finally {
            $fs.Dispose()
        }
        return $OwnerToken
    })
}

function Claim-SupervisorLockOwnership {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][string]$PidFile,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [Parameter(Mandatory = $true)][string]$ExpectedToken,
        [string]$StagingPidsFile = "",
        [string]$DescendantsFile = "",
        [bool]$RecoverUnresolvedChildren = $true,
        [scriptblock]$TerminateHook = $null
    )

    $lockDir = Split-Path -Parent $LockFile
    if (-not $StagingPidsFile -and $lockDir) {
        $StagingPidsFile = Join-Path $lockDir "staging-pids.json"
    }
    if (-not $DescendantsFile -and $StagingPidsFile) {
        $DescendantsFile = Join-Path (Split-Path -Parent $StagingPidsFile) "staging-descendants.json"
    }

    return (Invoke-WithSupervisorMutex -LockFile $LockFile -ScriptBlock {
        $existing = Read-SupervisorLockInfo -LockFile $LockFile
        if ($null -eq $existing) {
            return (Acquire-SupervisorLock -LockFile $LockFile -PidFile $PidFile -OwnerPid $OwnerPid -OwnerToken $ExpectedToken -Role "supervisor" -StagingPidsFile $StagingPidsFile -DescendantsFile $DescendantsFile -RecoverUnresolvedChildren $RecoverUnresolvedChildren -TerminateHook $TerminateHook)
        }

        if ($existing.Token -ne $ExpectedToken) {
            if (Test-LiveProcessId -ProcessId $existing.Pid) {
                throw "Refusing to start: supervisor lock '$LockFile' belongs to active PID $($existing.Pid) with a different ownership token."
            }
            return (Acquire-SupervisorLock -LockFile $LockFile -PidFile $PidFile -OwnerPid $OwnerPid -OwnerToken $ExpectedToken -Role "supervisor" -StagingPidsFile $StagingPidsFile -DescendantsFile $DescendantsFile -RecoverUnresolvedChildren $RecoverUnresolvedChildren -TerminateHook $TerminateHook)
        }

        # Verify unresolved children are also cleared before finalizing supervisor claim.
        Resolve-UnresolvedStagingChildren -StagingPidsFile $StagingPidsFile -DescendantsFile $DescendantsFile -AllowRecovery:$RecoverUnresolvedChildren -TerminateHook $TerminateHook | Out-Null

        $launcherPid = if ($existing.LauncherPid -gt 0) { $existing.LauncherPid } elseif ($existing.Role -eq "launcher") { $existing.Pid } else { 0 }
        $payload = @{
            pid           = $OwnerPid
            role          = "supervisor"
            launcherPid   = $launcherPid
            supervisorPid = $OwnerPid
            token         = $ExpectedToken
            createdAt     = [datetime]::UtcNow.ToString("o")
        } | ConvertTo-Json -Compress
        $payload | Set-Content -Path $LockFile -Encoding UTF8
        return $ExpectedToken
    })
}

function Invoke-SupervisedServiceStep {
    param(
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)][hashtable]$RunningProcs,
        [Parameter(Mandatory = $true)][hashtable]$DescendantPids,
        [Parameter(Mandatory = $true)][bool]$StopRequested,
        [Parameter(Mandatory = $true)][scriptblock]$StartServiceCallback,
        [double]$StopTimeoutSeconds = 5,
        [scriptblock]$TerminateHook = $null
    )

    $proc = $RunningProcs[$Key]
    $trackedDesc = if ($DescendantPids.ContainsKey($Key)) { @($DescendantPids[$Key]) } else { @() }
    $procAlive = ($null -ne $proc) -and (-not $proc.HasExited)

    if ($procAlive) {
        $freshDesc = @(Get-DescendantProcessIds -RootPid $proc.Id -SeedPids $trackedDesc)
        $DescendantPids[$Key] = @($freshDesc | Where-Object { Test-LiveProcessId -ProcessId $_ })
    } else {
        $DescendantPids[$Key] = @($trackedDesc | Where-Object { Test-LiveProcessId -ProcessId $_ })
    }
    $descAlive = (@($DescendantPids[$Key]).Count -gt 0)
    $anyAlive = $procAlive -or $descAlive

    if ($StopRequested) {
        if ($anyAlive) {
            $rootId = if ($null -ne $proc) { [int]$proc.Id } else { [int]$DescendantPids[$Key][0] }
            try {
                Stop-ProcessTreeAndVerify -ProcessId $rootId -KnownDescendantPids $DescendantPids[$Key] -TimeoutSeconds $StopTimeoutSeconds -TerminateHook $TerminateHook | Out-Null
                $RunningProcs[$Key] = $null
                $DescendantPids[$Key] = @()
                return "stopped"
            } catch {
                [Console]::Error.WriteLine("[SUPERVISOR] Warning stopping $($Key): $_")
                if ($null -ne $proc -and $proc.HasExited -and (@($DescendantPids[$Key] | Where-Object { Test-LiveProcessId -ProcessId $_ }).Count -eq 0)) {
                    $RunningProcs[$Key] = $null
                    $DescendantPids[$Key] = @()
                    return "stopped"
                }
                # Retain process reference and live descendant PIDs so staging-pids.json stays populated and future stop retries can succeed.
                return "stop_failed_retained"
            }
        }
        $RunningProcs[$Key] = $null
        $DescendantPids[$Key] = @()
        return "already_stopped"
    }

    if (-not $anyAlive) {
        $started = & $StartServiceCallback $Key
        $RunningProcs[$Key] = $started
        if ($null -ne $started) {
            $DescendantPids[$Key] = @(Get-DescendantProcessIds -RootPid $started.Id)
        } else {
            $DescendantPids[$Key] = @()
        }
        return "started"
    }

    return "running"
}

function Release-SupervisorOwnershipFiles {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][int]$OwnerPid,
        [string]$OwnerToken = "",
        [string]$PidFile = "",
        [string]$StopFile = "",
        [string]$StagingPidsFile = "",
        [string]$DescendantsFile = "",
        [int]$LauncherPid = 0,
        [switch]$PreserveChildTracking = $false
    )

    return (Invoke-WithSupervisorMutex -LockFile $LockFile -ScriptBlock {
        $existing = Read-SupervisorLockInfo -LockFile $LockFile
        $ownsLock = $false
        if ($null -ne $existing) {
            $pidMatches = ($existing.Pid -eq $OwnerPid) -or ($LauncherPid -gt 0 -and $existing.Pid -eq $LauncherPid) -or ($existing.SupervisorPid -eq $OwnerPid)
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
        if (-not $PreserveChildTracking) {
            if ($StagingPidsFile -and (Test-Path $StagingPidsFile)) {
                Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
            }
            if ($DescendantsFile -and (Test-Path $DescendantsFile)) {
                Remove-Item $DescendantsFile -Force -ErrorAction SilentlyContinue
            }
        }
        if (Test-Path $LockFile) {
            Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
        }

        return $true
    })
}

function Get-LockTrackedSupervisorPids {
    param(
        [string]$PidFile = "",
        [string]$LockFile = "",
        [string]$ExpectedToken = ""
    )

    $pids = @()
    if ($PidFile -and (Test-Path $PidFile)) {
        $supPidStr = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
        [int]$parsedPid = 0
        if ($supPidStr -and [int]::TryParse($supPidStr.Trim(), [ref]$parsedPid) -and $parsedPid -gt 0) {
            $pids += $parsedPid
        }
    }

    if ($LockFile) {
        $lockInfo = Read-SupervisorLockInfo -LockFile $LockFile
        if ($lockInfo) {
            $tokenMatches = ([string]::IsNullOrEmpty($ExpectedToken)) -or ($lockInfo.Token -eq $ExpectedToken)
            # Only treat lock PID as a supervisor when role is explicitly 'supervisor' or SupervisorPid is populated.
            # Never return a 'launcher' PID so an operator's interactive shell is never terminated.
            if ($tokenMatches) {
                if ($lockInfo.SupervisorPid -gt 0 -and ($pids -notcontains $lockInfo.SupervisorPid)) {
                    $pids += $lockInfo.SupervisorPid
                } elseif ($lockInfo.Role -eq "supervisor" -and $lockInfo.Pid -gt 0 -and ($pids -notcontains $lockInfo.Pid)) {
                    $pids += $lockInfo.Pid
                }
            }
        }
    }

    return @($pids)
}

function Complete-StopScriptOwnershipCleanup {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [string]$StoppedToken = "",
        [string]$PidFile = "",
        [string]$StopFile = "",
        [string]$StagingPidsFile = "",
        [string]$DescendantsFile = "",
        [string]$LogsDir = ""
    )

    return (Invoke-WithSupervisorMutex -LockFile $LockFile -ScriptBlock {
        $currentLock = Read-SupervisorLockInfo -LockFile $LockFile
        if ($null -ne $currentLock) {
            $belongsToNewLiveGeneration = ($currentLock.Token -ne $StoppedToken) -and (Test-LiveProcessId -ProcessId $currentLock.Pid)
            if ($belongsToNewLiveGeneration) {
                # A newer supervisor/launcher generation owns this directory; do not clobber its files.
                return $false
            }
        }

        if ($PidFile -and (Test-Path $PidFile)) {
            $rawPid = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
            [int]$filePid = 0
            if (-not ($rawPid -and [int]::TryParse($rawPid.Trim(), [ref]$filePid)) -or (-not (Test-LiveProcessId -ProcessId $filePid))) {
                Remove-Item $PidFile -Force -ErrorAction SilentlyContinue
            } else {
                return $false
            }
        }

        if ($StopFile -and (Test-Path $StopFile)) {
            Remove-Item $StopFile -Force -ErrorAction SilentlyContinue
        }
        if ($StagingPidsFile -and (Test-Path $StagingPidsFile)) {
            Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
        }
        if ($DescendantsFile -and (Test-Path $DescendantsFile)) {
            Remove-Item $DescendantsFile -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path $LockFile) {
            Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
        }
        if ($LogsDir -and (Test-Path $LogsDir)) {
            Get-ChildItem -Path $LogsDir -Filter "*.stop" | Remove-Item -Force -ErrorAction SilentlyContinue
        }
        return $true
    })
}
