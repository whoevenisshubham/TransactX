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
        [int]$PollMilliseconds = 250,
        [string]$LockFile = "",
        [string]$ExpectedToken = ""
    )

    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)

    while ($true) {
        if ($LockFile -and $ExpectedToken) {
            $lockNow = Read-SupervisorLockInfo -LockFile $LockFile
            if ($lockNow -and $lockNow.Token -eq $ExpectedToken -and $lockNow.Cancelled) {
                throw "Supervisor startup cancelled by stop-local-staging while awaiting acknowledgement."
            }
        }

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

function Get-ProcessCreationTicks {
    param([int]$ProcessId)

    if ($ProcessId -le 0) {
        return [long]0
    }
    try {
        $proc = Get-Process -Id $ProcessId -ErrorAction Stop
        if ($proc.HasExited) {
            return [long]0
        }
        return [long]$proc.StartTime.ToUniversalTime().Ticks
    } catch {
        return [long]0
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

function Test-LiveProcessIdentity {
    param(
        [int]$ProcessId,
        [long]$ExpectedCreatedTicks = 0
    )

    if ($ProcessId -le 0) {
        return $false
    }
    try {
        $proc = Get-Process -Id $ProcessId -ErrorAction Stop
        if ($proc.HasExited) {
            return $false
        }
        if ($ExpectedCreatedTicks -gt 0) {
            $actualTicks = [long]$proc.StartTime.ToUniversalTime().Ticks
            return ([math]::Abs($actualTicks - $ExpectedCreatedTicks) -le 10000000) # 1s tolerance across WMI/.NET conversion
        }
        return $true
    } catch {
        return $false
    }
}

function Get-SupervisorMutexName {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [switch]$LocalFallback = $false
    )

    $normalized = ([System.IO.Path]::GetFullPath($LockFile)).ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($normalized)
        $hashBytes = $sha.ComputeHash($bytes)
        $hex = ([System.BitConverter]::ToString($hashBytes) -replace "-", "").Substring(0, 24)
        $prefix = if ($LocalFallback) { "Local" } else { "Global" }
        return "${prefix}\TransactXSupervisor_$hex"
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
    $mutex = $null
    try {
        $mutex = New-Object System.Threading.Mutex($false, $mutexName)
    } catch [System.UnauthorizedAccessException] {
        $mutexName = Get-SupervisorMutexName -LockFile $LockFile -LocalFallback
        $mutex = New-Object System.Threading.Mutex($false, $mutexName)
    }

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

function ConvertTo-ProcessMetaEntry {
    param($Item)

    if ($null -eq $Item) {
        return $null
    }
    if ($Item -is [int] -or $Item -is [long]) {
        [int]$procId = [int]$Item
        if ($procId -le 0) { return $null }
        return [pscustomobject]@{
            Pid          = $procId
            CreatedTicks = (Get-ProcessCreationTicks -ProcessId $procId)
        }
    }
    if ($Item.PSObject.Properties.Name -contains "Pid") {
        [int]$procId = [int]$Item.Pid
        [long]$ticks = if ($Item.PSObject.Properties.Name -contains "CreatedTicks") { [long]$Item.CreatedTicks } else { 0 }
        if ($procId -le 0) { return $null }
        return [pscustomobject]@{ Pid = $procId; CreatedTicks = $ticks }
    }
    if ($Item.PSObject.Properties.Name -contains "pid") {
        [int]$procId = [int]$Item.pid
        [long]$ticks = if ($Item.PSObject.Properties.Name -contains "createdTicks") { [long]$Item.createdTicks } else { 0 }
        if ($procId -le 0) { return $null }
        return [pscustomobject]@{ Pid = $procId; CreatedTicks = $ticks }
    }
    return $null
}

function Get-DescendantProcessIds {
    param(
        [int]$RootPid = 0,
        [long]$RootCreatedTicks = 0,
        [object[]]$SeedEntries = @()
    )

    $allProcs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Select-Object ProcessId, ParentProcessId, CreationDate)
    $procById = @{}
    $childrenByParent = @{}
    foreach ($proc in $allProcs) {
        [int]$cid = [int]$proc.ProcessId
        [int]$pidParent = [int]$proc.ParentProcessId
        $cTicks = if ($null -ne $proc.CreationDate) { [long]$proc.CreationDate.ToUniversalTime().Ticks } else { [long]0 }
        $procById[$cid] = $cTicks
        if (-not $childrenByParent.ContainsKey($pidParent)) {
            $childrenByParent[$pidParent] = New-Object System.Collections.Generic.List[int]
        }
        $childrenByParent[$pidParent].Add($cid)
    }

    $observed = @{} # int pid -> long CreatedTicks
    $seedTicksMap = @{} # int pid -> long CreatedTicks for exited seeds whose live children may still run
    $queue = New-Object "System.Collections.Generic.Queue[int]"

    # Validate RootPid identity before expanding from live/exited RootPid.
    $rootIdentityValid = $true
    if ($RootPid -gt 0 -and $procById.ContainsKey($RootPid)) {
        $liveRootTicks = [long]$procById[$RootPid]
        if ($RootCreatedTicks -gt 0 -and $liveRootTicks -gt 0 -and ([math]::Abs($liveRootTicks - $RootCreatedTicks) -gt 10000000)) {
            # Root PID was recycled by the OS; never traverse unrelated process tree.
            $rootIdentityValid = $false
        } elseif ($RootCreatedTicks -le 0) {
            $RootCreatedTicks = $liveRootTicks
        }
    }

    if ($RootPid -gt 0 -and $rootIdentityValid) {
        $queue.Enqueue($RootPid)
    }

    foreach ($rawSeed in $SeedEntries) {
        $seed = ConvertTo-ProcessMetaEntry -Item $rawSeed
        if ($null -eq $seed) { continue }
        if ($seed.Pid -eq $RootPid) { continue }
        if ($procById.ContainsKey($seed.Pid)) {
            $liveSeedTicks = [long]$procById[$seed.Pid]
            if ($seed.CreatedTicks -gt 0 -and $liveSeedTicks -gt 0 -and ([math]::Abs($liveSeedTicks - $seed.CreatedTicks) -gt 10000000)) {
                # Seed PID was recycled by the OS; skip unrelated process.
                continue
            }
            if (-not $observed.ContainsKey($seed.Pid)) {
                $observed[$seed.Pid] = $liveSeedTicks
                $queue.Enqueue($seed.Pid)
            }
        } else {
            # Exited intermediate seed: still traverse any live children spawned by it when timestamps are consistent.
            if (-not $seedTicksMap.ContainsKey($seed.Pid)) {
                $seedTicksMap[$seed.Pid] = [long]$seed.CreatedTicks
                $queue.Enqueue($seed.Pid)
            }
        }
    }

    while ($queue.Count -gt 0) {
        $curr = $queue.Dequeue()
        $currTicks = if ($curr -eq $RootPid) { $RootCreatedTicks } elseif ($observed.ContainsKey($curr)) { [long]$observed[$curr] } elseif ($seedTicksMap.ContainsKey($curr)) { [long]$seedTicksMap[$curr] } else { [long]0 }
        if ($childrenByParent.ContainsKey($curr)) {
            foreach ($child in $childrenByParent[$curr]) {
                if ($child -ne $RootPid -and $procById.ContainsKey($child)) {
                    $childTicks = [long]$procById[$child]
                    if ($currTicks -gt 0 -and $childTicks -gt 0 -and ($childTicks + 10000000 -lt $currTicks)) {
                        # Ignore unrelated processes created strictly before the tracked parent existed.
                        continue
                    }
                    if (-not $observed.ContainsKey($child)) {
                        $observed[$child] = $childTicks
                        $queue.Enqueue($child)
                    }
                }
            }
        }
    }

    $result = @()
    foreach ($k in $observed.Keys) {
        $result += [pscustomobject]@{
            Pid          = [int]$k
            CreatedTicks = [long]$observed[$k]
        }
    }
    return @($result)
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
            $ownerCreatedTicks = if ($parsed.PSObject.Properties.Name -contains "createdTicks") { [long]$parsed.createdTicks } else { [long]0 }
            $cancelled = if ($parsed.PSObject.Properties.Name -contains "cancelled") { [bool]$parsed.cancelled } else { $false }
            return [pscustomobject]@{
                Pid           = [int]$parsed.pid
                CreatedTicks  = $ownerCreatedTicks
                Role          = $role
                LauncherPid   = $launcherPid
                SupervisorPid = $supervisorPid
                Token         = [string]$parsed.token
                Cancelled     = $cancelled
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
        CreatedTicks  = [long]0
        Role          = "unknown"
        LauncherPid   = 0
        SupervisorPid = 0
        Token         = ""
        Cancelled     = $false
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
        [int]$SupervisorPid = 0,
        [long]$CreatedTicks = 0,
        [bool]$Cancelled = $false
    )

    if ($SupervisorPid -eq 0 -and $Role -eq "supervisor") {
        $SupervisorPid = $OwnerPid
    }
    if ($LauncherPid -eq 0 -and $Role -eq "launcher") {
        $LauncherPid = $OwnerPid
    }
    if ($CreatedTicks -le 0) {
        $CreatedTicks = Get-ProcessCreationTicks -ProcessId $OwnerPid
    }

    $payload = @{
        pid           = $OwnerPid
        createdTicks  = $CreatedTicks
        role          = $Role
        launcherPid   = $LauncherPid
        supervisorPid = $SupervisorPid
        token         = $OwnerToken
        cancelled     = $Cancelled
        createdAt     = [datetime]::UtcNow.ToString("o")
    } | ConvertTo-Json -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $Stream.Write($bytes, 0, $bytes.Length)
    $Stream.Flush()
}

function Stop-ProcessTreeAndVerify {
    param(
        [int]$ProcessId = 0,
        [long]$RootCreatedTicks = 0,
        [object[]]$KnownDescendants = @(),
        [int[]]$KnownDescendantPids = @(),
        [double]$TimeoutSeconds = 5,
        [int]$PollMilliseconds = 100,
        [scriptblock]$TerminateHook = $null
    )

    $seedEntries = @()
    foreach ($d in $KnownDescendants) {
        $entry = ConvertTo-ProcessMetaEntry -Item $d
        if ($null -ne $entry) { $seedEntries += $entry }
    }
    foreach ($dp in $KnownDescendantPids) {
        $entry = ConvertTo-ProcessMetaEntry -Item $dp
        if ($null -ne $entry) { $seedEntries += $entry }
    }

    if ($ProcessId -gt 0 -and $RootCreatedTicks -le 0) {
        $RootCreatedTicks = Get-ProcessCreationTicks -ProcessId $ProcessId
    }

    # Maintain cumulative watched PID -> CreatedTicks across all poll rounds so newly spotted grandchildren
    # stay tracked even if their intermediate parent exits mid-poll.
    $watched = @{}
    if ($ProcessId -gt 0 -and (Test-LiveProcessIdentity -ProcessId $ProcessId -ExpectedCreatedTicks $RootCreatedTicks)) {
        $watched[$ProcessId] = $RootCreatedTicks
    }
    foreach ($s in $seedEntries) {
        if (Test-LiveProcessIdentity -ProcessId $s.Pid -ExpectedCreatedTicks $s.CreatedTicks) {
            if (-not $watched.ContainsKey($s.Pid)) {
                $watched[$s.Pid] = $s.CreatedTicks
            }
        }
    }

    $initialDescendants = @(Get-DescendantProcessIds -RootPid $ProcessId -RootCreatedTicks $RootCreatedTicks -SeedEntries $seedEntries)
    foreach ($d in $initialDescendants) {
        if (-not $watched.ContainsKey($d.Pid)) {
            $watched[$d.Pid] = $d.CreatedTicks
        }
    }

    $liveBefore = @($watched.Keys | Where-Object { Test-LiveProcessIdentity -ProcessId $_ -ExpectedCreatedTicks $watched[$_] })
    if ($liveBefore.Count -eq 0) {
        return $true
    }

    if ($null -ne $TerminateHook) {
        & $TerminateHook $ProcessId @($liveBefore) | Out-Null
    } else {
        foreach ($targetPid in $liveBefore) {
            if (Test-LiveProcessIdentity -ProcessId $targetPid -ExpectedCreatedTicks $watched[$targetPid]) {
                & taskkill.exe /PID $targetPid /T /F 2>$null | Out-Null
            }
        }
    }

    $deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
    while ([datetime]::UtcNow -lt $deadline) {
        $currentSeeds = @()
        foreach ($k in $watched.Keys) {
            $currentSeeds += [pscustomobject]@{ Pid = [int]$k; CreatedTicks = [long]$watched[$k] }
        }
        $expanded = @(Get-DescendantProcessIds -RootPid $ProcessId -RootCreatedTicks $RootCreatedTicks -SeedEntries $currentSeeds)
        foreach ($d in $expanded) {
            if (-not $watched.ContainsKey($d.Pid)) {
                $watched[$d.Pid] = $d.CreatedTicks
            }
        }

        $stillAlive = @($watched.Keys | Where-Object { Test-LiveProcessIdentity -ProcessId $_ -ExpectedCreatedTicks $watched[$_] })
        if ($stillAlive.Count -eq 0) {
            return $true
        }
        if ($null -eq $TerminateHook) {
            foreach ($alivePid in $stillAlive) {
                if (Test-LiveProcessIdentity -ProcessId $alivePid -ExpectedCreatedTicks $watched[$alivePid]) {
                    Stop-Process -Id $alivePid -Force -ErrorAction SilentlyContinue
                }
            }
        }
        Start-Sleep -Milliseconds $PollMilliseconds
    }

    $finalSeeds = @()
    foreach ($k in $watched.Keys) {
        $finalSeeds += [pscustomobject]@{ Pid = [int]$k; CreatedTicks = [long]$watched[$k] }
    }
    $finalExpanded = @(Get-DescendantProcessIds -RootPid $ProcessId -RootCreatedTicks $RootCreatedTicks -SeedEntries $finalSeeds)
    foreach ($d in $finalExpanded) {
        if (-not $watched.ContainsKey($d.Pid)) {
            $watched[$d.Pid] = $d.CreatedTicks
        }
    }
    $remaining = @($watched.Keys | Where-Object { Test-LiveProcessIdentity -ProcessId $_ -ExpectedCreatedTicks $watched[$_] })
    if ($remaining.Count -eq 0) {
        return $true
    }

    $survivors = @($remaining | ForEach-Object { [pscustomobject]@{ Pid = [int]$_; CreatedTicks = [long]$watched[$_] } })
    $ex = New-Object System.Exception "Process tree rooted at PID $ProcessId failed to terminate within $TimeoutSeconds seconds (remaining PID(s): $($remaining -join ', '))."
    $ex.Data["Survivors"] = $survivors
    throw $ex
}

function Write-StagingManifestAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$StagingPidsFile,
        [string]$GenerationToken = "",
        [hashtable]$Services = @{}
    )

    if ([string]::IsNullOrWhiteSpace($StagingPidsFile)) {
        return
    }

    if ($Services.Count -eq 0) {
        if (Test-Path $StagingPidsFile) {
            Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
        }
        return
    }

    $dir = Split-Path -Parent $StagingPidsFile
    if ($dir) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }

    $serializedServices = [ordered]@{}
    foreach ($key in $Services.Keys) {
        $svc = $Services[$key]
        $descArr = @()
        if ($svc.Descendants) {
            foreach ($d in @($svc.Descendants)) {
                $descArr += @{
                    pid          = [int]$d.Pid
                    createdTicks = [long]$d.CreatedTicks
                }
            }
        }
        $serializedServices[$key] = @{
            pid          = [int]$svc.Pid
            createdTicks = [long]$svc.CreatedTicks
            descendants  = $descArr
        }
    }

    $doc = @{
        schemaVersion = 2
        generation    = $GenerationToken
        updatedAt     = [datetime]::UtcNow.ToString("o")
        services      = $serializedServices
    }

    $json = $doc | ConvertTo-Json -Depth 6
    $tmpFile = "$StagingPidsFile.tmp.$([System.Guid]::NewGuid().ToString('N'))"
    try {
        [System.IO.File]::WriteAllText($tmpFile, $json, [System.Text.Encoding]::UTF8)
        if (Test-Path $StagingPidsFile) {
            [System.IO.File]::Replace($tmpFile, $StagingPidsFile, [NullString]::Value)
        } else {
            [System.IO.File]::Move($tmpFile, $StagingPidsFile)
        }
    } finally {
        if (Test-Path $tmpFile) {
            Remove-Item $tmpFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-TerminationExceptionSurvivors {
    param($Exception)

    $cur = $Exception
    while ($null -ne $cur) {
        if ($cur.Data -and $cur.Data.Contains("Survivors") -and $cur.Data["Survivors"]) {
            return @($cur.Data["Survivors"])
        }
        $cur = $cur.InnerException
    }
    return @()
}

function Read-StagingManifest {
    param([string]$StagingPidsFile)

    $absent = [pscustomobject]@{
        Generation  = ""
        Services    = @{}
        ParseFailed = $false
        Error       = ""
    }
    if ([string]::IsNullOrWhiteSpace($StagingPidsFile) -or (-not (Test-Path $StagingPidsFile))) {
        return $absent
    }

    try {
        $raw = Get-Content $StagingPidsFile -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return [pscustomobject]@{ Generation = ""; Services = @{}; ParseFailed = $true; Error = "manifest file is empty" }
        }
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        if (-not $parsed) {
            return [pscustomobject]@{ Generation = ""; Services = @{}; ParseFailed = $true; Error = "manifest parsed to null" }
        }

        $services = @{}
        if ($parsed.PSObject.Properties.Name -contains "services") {
            $gen = if ($parsed.PSObject.Properties.Name -contains "generation") { [string]$parsed.generation } else { "" }
            if ($parsed.services) {
                foreach ($prop in $parsed.services.PSObject.Properties) {
                    $val = $prop.Value
                    if (-not $val) { continue }
                    [int]$pNum = if ($val.PSObject.Properties.Name -contains "pid") { [int]$val.pid } else { 0 }
                    [long]$pTicks = if ($val.PSObject.Properties.Name -contains "createdTicks") { [long]$val.createdTicks } else { [long]0 }
                    $descList = @()
                    if ($val.PSObject.Properties.Name -contains "descendants" -and $val.descendants) {
                        foreach ($d in @($val.descendants)) {
                            $m = ConvertTo-ProcessMetaEntry -Item $d
                            if ($null -ne $m) { $descList += $m }
                        }
                    }
                    $services[$prop.Name] = [pscustomobject]@{
                        Pid          = $pNum
                        CreatedTicks = $pTicks
                        Descendants  = @($descList)
                    }
                }
            }
            return [pscustomobject]@{ Generation = $gen; Services = $services; ParseFailed = $false; Error = "" }
        }

        # Backward-compatible parse for flat legacy { "api": 1234 } manifests
        foreach ($prop in $parsed.PSObject.Properties) {
            [int]$pNum = 0
            if ([int]::TryParse([string]$prop.Value, [ref]$pNum) -and $pNum -gt 0) {
                $services[$prop.Name] = [pscustomobject]@{
                    Pid          = $pNum
                    CreatedTicks = [long]0
                    Descendants  = @()
                }
            }
        }
        return [pscustomobject]@{ Generation = ""; Services = $services; ParseFailed = $false; Error = "" }
    } catch {
        return [pscustomobject]@{ Generation = ""; Services = @{}; ParseFailed = $true; Error = $_.Exception.Message }
    }
}

function Get-UnresolvedStagingChildren {
    param(
        [string]$StagingPidsFile,
        [string]$GenerationFilter = ""
    )

    $manifest = Read-StagingManifest -StagingPidsFile $StagingPidsFile
    if ($manifest.ParseFailed) {
        throw "Staging manifest '$StagingPidsFile' is unreadable or malformed ($($manifest.Error))."
    }
    if ($GenerationFilter -and $manifest.Generation -and $manifest.Generation -ne $GenerationFilter) {
        return @{}
    }

    $unresolved = @{}
    foreach ($key in $manifest.Services.Keys) {
        $entry = $manifest.Services[$key]
        $rootAlive = ($entry.Pid -gt 0 -and (Test-LiveProcessIdentity -ProcessId $entry.Pid -ExpectedCreatedTicks $entry.CreatedTicks))
        $liveDescendants = @(
            Get-DescendantProcessIds -RootPid $entry.Pid -RootCreatedTicks $entry.CreatedTicks -SeedEntries $entry.Descendants |
            Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }
        )

        # Also check any seeded descendant directly when RootPid == 0
        if ($entry.Pid -le 0) {
            $directSeeds = @()
            foreach ($seed in $entry.Descendants) {
                if (Test-LiveProcessIdentity -ProcessId $seed.Pid -ExpectedCreatedTicks $seed.CreatedTicks) {
                    $directSeeds += $seed
                }
            }
            if ($directSeeds.Count -gt 0) {
                $liveDescendants = @($directSeeds + $liveDescendants | Sort-Object Pid -Unique)
            }
        }

        if ($rootAlive -or $liveDescendants.Count -gt 0) {
            $unresolved[$key] = [pscustomobject]@{
                Key              = $key
                RootPid          = $entry.Pid
                RootCreatedTicks = $entry.CreatedTicks
                RootAlive        = $rootAlive
                Descendants      = @($liveDescendants)
            }
        }
    }
    return $unresolved
}

function Resolve-UnresolvedStagingChildren {
    param(
        [string]$StagingPidsFile,
        [switch]$AllowRecovery = $true,
        [double]$TimeoutSeconds = 5,
        [scriptblock]$TerminateHook = $null
    )

    if ([string]::IsNullOrWhiteSpace($StagingPidsFile)) {
        return $true
    }

    $manifest = Read-StagingManifest -StagingPidsFile $StagingPidsFile
    if ($manifest.ParseFailed) {
        throw "Refusing to start: unresolved staging manifest '$StagingPidsFile' is unreadable or malformed ($($manifest.Error)). Resolve or remove it after verifying no staging services remain running."
    }
    $unresolved = Get-UnresolvedStagingChildren -StagingPidsFile $StagingPidsFile
    if ($unresolved.Count -eq 0) {
        Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
        return $true
    }

    if (-not $AllowRecovery) {
        $descSummary = ($unresolved.Keys | ForEach-Object { $e = $unresolved[$_]; "$_(root=$($e.RootPid),desc=$(@($e.Descendants | ForEach-Object { $_.Pid }) -join ','))" }) -join "; "
        throw "Refusing to start: unresolved staging child processes from an earlier run are still alive: $descSummary"
    }

    $stillServices = @{}
    $failures = @()
    foreach ($key in $unresolved.Keys) {
        $entry = $unresolved[$key]
        $rootTarget = if ($entry.RootAlive) { $entry.RootPid } elseif ($entry.RootPid -gt 0) { $entry.RootPid } else { 0 }
        $hookSurvivors = @()
        try {
            Stop-ProcessTreeAndVerify -ProcessId $rootTarget -RootCreatedTicks $entry.RootCreatedTicks -KnownDescendants $entry.Descendants -TimeoutSeconds $TimeoutSeconds -TerminateHook $TerminateHook | Out-Null
        } catch {
            $failures += "$($key): $($_.Exception.Message)"
            $hookSurvivors = @(Get-TerminationExceptionSurvivors -Exception $_.Exception)
        }

        $rootAliveNow = ($entry.RootPid -gt 0 -and (Test-LiveProcessIdentity -ProcessId $entry.RootPid -ExpectedCreatedTicks $entry.RootCreatedTicks))
        $mergedSeeds = @($entry.Descendants) + @($hookSurvivors | Where-Object { $_.Pid -ne $entry.RootPid })
        $liveDescAfter = @()
        if ($entry.RootPid -gt 0) {
            $liveDescAfter = @(
                Get-DescendantProcessIds -RootPid $entry.RootPid -RootCreatedTicks $entry.RootCreatedTicks -SeedEntries $mergedSeeds |
                Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }
            )
        } else {
            # Recheck recorded descendant-only entries directly without losing survivors when RootPid == 0
            $liveDescAfter = @(
                $mergedSeeds |
                Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }
            )
            foreach ($surv in @($liveDescAfter)) {
                $sub = @(
                    Get-DescendantProcessIds -RootPid $surv.Pid -RootCreatedTicks $surv.CreatedTicks |
                    Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }
                )
                if ($sub.Count -gt 0) {
                    $liveDescAfter = @($liveDescAfter + $sub)
                }
            }
        }
        $uniqueDesc = @{}
        foreach ($d in $liveDescAfter) {
            if (-not $uniqueDesc.ContainsKey($d.Pid)) { $uniqueDesc[$d.Pid] = $d }
        }
        $liveDescAfter = @($uniqueDesc.Values)

        if ($rootAliveNow -or $liveDescAfter.Count -gt 0) {
            $stillServices[$key] = [pscustomobject]@{
                Pid          = if ($rootAliveNow) { $entry.RootPid } else { 0 }
                CreatedTicks = if ($rootAliveNow) { $entry.RootCreatedTicks } else { [long]0 }
                Descendants  = @($liveDescAfter)
            }
        }
    }

    if ($stillServices.Count -gt 0 -or $failures.Count -gt 0) {
        if ($stillServices.Count -gt 0) {
            Write-StagingManifestAtomic -StagingPidsFile $StagingPidsFile -GenerationToken $manifest.Generation -Services $stillServices
        }
        $summary = ($stillServices.Keys | ForEach-Object { $s = $stillServices[$_]; "$_(pid=$($s.Pid),desc=$(@($s.Descendants | ForEach-Object { $_.Pid }) -join ','))" }) -join ", "
        throw "Refusing to start: failed to recover unresolved staging children ($summary). Details: $($failures -join '; ')"
    }

    Remove-Item $StagingPidsFile -Force -ErrorAction SilentlyContinue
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
            $ownerAlive = Test-LiveProcessIdentity -ProcessId $existing.Pid -ExpectedCreatedTicks $existing.CreatedTicks
            if ((-not $sameCaller) -and $ownerAlive) {
                throw "Refusing to start: supervisor startup/run lock '$LockFile' is already held by active PID $($existing.Pid) (role=$($existing.Role))."
            }
            if ($sameCaller) {
                if ($existing.Cancelled) {
                    throw "Refusing to start: startup lock was cancelled by stop-local-staging."
                }
                return $OwnerToken
            }
        }

        # 3. Before removing stale lock or granting ownership, verify/recover any unresolved old child processes.
        Resolve-UnresolvedStagingChildren -StagingPidsFile $StagingPidsFile -AllowRecovery:$RecoverUnresolvedChildren -TerminateHook $TerminateHook | Out-Null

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
        [bool]$RecoverUnresolvedChildren = $true,
        [scriptblock]$TerminateHook = $null
    )

    $lockDir = Split-Path -Parent $LockFile
    if (-not $StagingPidsFile -and $lockDir) {
        $StagingPidsFile = Join-Path $lockDir "staging-pids.json"
    }

    return (Invoke-WithSupervisorMutex -LockFile $LockFile -ScriptBlock {
        $existing = Read-SupervisorLockInfo -LockFile $LockFile
        if ($null -eq $existing) {
            return (Acquire-SupervisorLock -LockFile $LockFile -PidFile $PidFile -OwnerPid $OwnerPid -OwnerToken $ExpectedToken -Role "supervisor" -StagingPidsFile $StagingPidsFile -RecoverUnresolvedChildren $RecoverUnresolvedChildren -TerminateHook $TerminateHook)
        }

        if ($existing.Token -ne $ExpectedToken) {
            if (Test-LiveProcessIdentity -ProcessId $existing.Pid -ExpectedCreatedTicks $existing.CreatedTicks) {
                throw "Refusing to start: supervisor lock '$LockFile' belongs to active PID $($existing.Pid) with a different ownership token."
            }
            return (Acquire-SupervisorLock -LockFile $LockFile -PidFile $PidFile -OwnerPid $OwnerPid -OwnerToken $ExpectedToken -Role "supervisor" -StagingPidsFile $StagingPidsFile -RecoverUnresolvedChildren $RecoverUnresolvedChildren -TerminateHook $TerminateHook)
        }

        if ($existing.Cancelled) {
            throw "Supervisor startup cancelled by stop-local-staging before supervisor took ownership."
        }

        Resolve-UnresolvedStagingChildren -StagingPidsFile $StagingPidsFile -AllowRecovery:$RecoverUnresolvedChildren -TerminateHook $TerminateHook | Out-Null

        $launcherPid = if ($existing.LauncherPid -gt 0) { $existing.LauncherPid } elseif ($existing.Role -eq "launcher") { $existing.Pid } else { 0 }
        $payload = @{
            pid           = $OwnerPid
            createdTicks  = (Get-ProcessCreationTicks -ProcessId $OwnerPid)
            role          = "supervisor"
            launcherPid   = $launcherPid
            supervisorPid = $OwnerPid
            token         = $ExpectedToken
            cancelled     = $false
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
        [Parameter(Mandatory = $true)][hashtable]$DescendantMeta,
        [hashtable]$RootMeta = @{},
        [Parameter(Mandatory = $true)][bool]$StopRequested,
        [Parameter(Mandatory = $true)][scriptblock]$StartServiceCallback,
        [double]$StopTimeoutSeconds = 5,
        [scriptblock]$TerminateHook = $null
    )

    $proc = $RunningProcs[$Key]
    $lastRoot = if ($RootMeta.ContainsKey($Key)) { $RootMeta[$Key] } else { $null }
    [int]$rootPid = if ($null -ne $proc) { [int]$proc.Id } elseif ($null -ne $lastRoot) { [int]$lastRoot.Pid } else { 0 }
    [long]$rootTicks = if ($null -ne $lastRoot -and $lastRoot.CreatedTicks -gt 0) { [long]$lastRoot.CreatedTicks } elseif ($rootPid -gt 0) { Get-ProcessCreationTicks -ProcessId $rootPid } else { [long]0 }

    $trackedDesc = if ($DescendantMeta.ContainsKey($Key)) { @($DescendantMeta[$Key]) } else { @() }
    $procAlive = ($null -ne $proc) -and (-not $proc.HasExited)

    # Always scan descendant ancestry even if wrapper process exited unexpectedly between loop ticks
    # so native service processes orphaned by a quick wrapper exit are never dropped or duplicated.
    if ($rootPid -gt 0 -or $trackedDesc.Count -gt 0) {
        $freshDesc = @(
            Get-DescendantProcessIds -RootPid $rootPid -RootCreatedTicks $rootTicks -SeedEntries $trackedDesc |
            Where-Object { Test-LiveProcessIdentity -ProcessId $_.Pid -ExpectedCreatedTicks $_.CreatedTicks }
        )
        $DescendantMeta[$Key] = @($freshDesc)
    } else {
        $DescendantMeta[$Key] = @()
    }

    $descAlive = (@($DescendantMeta[$Key]).Count -gt 0)
    $anyAlive = $procAlive -or $descAlive

    if ($StopRequested) {
        if ($anyAlive) {
            try {
                Stop-ProcessTreeAndVerify -ProcessId $rootPid -RootCreatedTicks $rootTicks -KnownDescendants $DescendantMeta[$Key] -TimeoutSeconds $StopTimeoutSeconds -TerminateHook $TerminateHook | Out-Null
                $RunningProcs[$Key] = $null
                $RootMeta[$Key] = $null
                $DescendantMeta[$Key] = @()
                return "stopped"
            } catch {
                [Console]::Error.WriteLine("[SUPERVISOR] Warning stopping $($Key): $_")
                $hookSurvivors = @(Get-TerminationExceptionSurvivors -Exception $_.Exception)
                $merged = @($DescendantMeta[$Key]) + @($hookSurvivors | Where-Object { $_.Pid -ne $rootPid })
                $uniqueSurv = @{}
                foreach ($s in $merged) {
                    if ($s -and $s.Pid -gt 0 -and (-not $uniqueSurv.ContainsKey($s.Pid)) -and (Test-LiveProcessIdentity -ProcessId $s.Pid -ExpectedCreatedTicks $s.CreatedTicks)) {
                        $uniqueSurv[$s.Pid] = $s
                    }
                }
                $rootDeadNow = ($null -eq $proc -or $proc.HasExited)
                $liveDescNow = @($uniqueSurv.Values)
                if ($rootDeadNow -and $liveDescNow.Count -eq 0) {
                    $RunningProcs[$Key] = $null
                    $RootMeta[$Key] = $null
                    $DescendantMeta[$Key] = @()
                    return "stopped"
                }
                $DescendantMeta[$Key] = @($liveDescNow)
                return "stop_failed_retained"
            }
        }
        $RunningProcs[$Key] = $null
        $RootMeta[$Key] = $null
        $DescendantMeta[$Key] = @()
        return "already_stopped"
    }

    if (-not $anyAlive) {
        $started = & $StartServiceCallback $Key
        $RunningProcs[$Key] = $started
        if ($null -ne $started) {
            $sTicks = Get-ProcessCreationTicks -ProcessId $started.Id
            $RootMeta[$Key] = [pscustomobject]@{ Pid = [int]$started.Id; CreatedTicks = $sTicks }
            $DescendantMeta[$Key] = @(Get-DescendantProcessIds -RootPid $started.Id -RootCreatedTicks $sTicks)
        } else {
            $RootMeta[$Key] = $null
            $DescendantMeta[$Key] = @()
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
        }
        if (Test-Path $LockFile) {
            Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
        }

        return $true
    })
}

function Request-SupervisorGenerationCancellation {
    param(
        [Parameter(Mandatory = $true)][string]$LockFile,
        [Parameter(Mandatory = $true)][string]$StopFile
    )

    return (Invoke-WithSupervisorMutex -LockFile $LockFile -ScriptBlock {
        $existing = Read-SupervisorLockInfo -LockFile $LockFile
        $token = if ($existing) { $existing.Token } else { "" }

        @{
            token       = $token
            cancelledAt = [datetime]::UtcNow.ToString("o")
        } | ConvertTo-Json -Compress | Set-Content -Path $StopFile -Encoding UTF8

        if ($null -ne $existing -and (Test-LiveProcessIdentity -ProcessId $existing.Pid -ExpectedCreatedTicks $existing.CreatedTicks)) {
            $payload = @{
                pid           = $existing.Pid
                createdTicks  = $existing.CreatedTicks
                role          = $existing.Role
                launcherPid   = $existing.LauncherPid
                supervisorPid = $existing.SupervisorPid
                token         = $existing.Token
                cancelled     = $true
                createdAt     = $existing.CreatedAt
            } | ConvertTo-Json -Compress
            $payload | Set-Content -Path $LockFile -Encoding UTF8
        }

        return $existing
    })
}

function Get-LockTrackedSupervisorPids {
    param(
        [string]$PidFile = "",
        [string]$LockFile = "",
        [string]$ExpectedToken = ""
    )

    $pids = @()
    $lockInfo = if ($LockFile) { Read-SupervisorLockInfo -LockFile $LockFile } else { $null }

    # Never read/trust supervisor.pid for a newer unrelated generation when lock shows a different active token.
    $allowPidFile = $true
    if ($lockInfo -and $ExpectedToken -and $lockInfo.Token -and $lockInfo.Token -ne $ExpectedToken) {
        $allowPidFile = $false
    }
    if ($lockInfo -and $lockInfo.Role -eq "launcher" -and $lockInfo.SupervisorPid -eq 0) {
        # Pending launcher has not written a supervisor PID for this token yet.
        $allowPidFile = $false
    }

    if ($allowPidFile -and $PidFile -and (Test-Path $PidFile)) {
        $supPidStr = ((Get-Content $PidFile -Raw -ErrorAction SilentlyContinue) -as [string])
        [int]$parsedPid = 0
        if ($supPidStr -and [int]::TryParse($supPidStr.Trim(), [ref]$parsedPid) -and $parsedPid -gt 0) {
            if ((-not $lockInfo) -or ($parsedPid -ne $lockInfo.LauncherPid)) {
                $pids += $parsedPid
            }
        }
    }

    if ($lockInfo) {
        $tokenMatches = ([string]::IsNullOrEmpty($ExpectedToken)) -or ($lockInfo.Token -eq $ExpectedToken)
        if ($tokenMatches) {
            if ($lockInfo.SupervisorPid -gt 0 -and ($pids -notcontains $lockInfo.SupervisorPid)) {
                $pids += $lockInfo.SupervisorPid
            } elseif ($lockInfo.Role -eq "supervisor" -and $lockInfo.Pid -gt 0 -and ($pids -notcontains $lockInfo.Pid)) {
                $pids += $lockInfo.Pid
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
        [string]$LogsDir = ""
    )

    return (Invoke-WithSupervisorMutex -LockFile $LockFile -ScriptBlock {
        $currentLock = Read-SupervisorLockInfo -LockFile $LockFile
        if ($null -ne $currentLock) {
            $ownerStillLive = Test-LiveProcessIdentity -ProcessId $currentLock.Pid -ExpectedCreatedTicks $currentLock.CreatedTicks
            if ($currentLock.Token -ne $StoppedToken -and $ownerStillLive) {
                # A newer supervisor/launcher generation owns this directory; do not clobber its files.
                return $false
            }
            if ($currentLock.Token -eq $StoppedToken -and $currentLock.Role -eq "launcher" -and $ownerStillLive) {
                # Pending same-generation launcher has not exited cancellation yet; do not erase its lock.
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
        if (Test-Path $LockFile) {
            Remove-Item $LockFile -Force -ErrorAction SilentlyContinue
        }
        if ($LogsDir -and (Test-Path $LogsDir)) {
            Get-ChildItem -Path $LogsDir -Filter "*.stop" | Remove-Item -Force -ErrorAction SilentlyContinue
        }
        return $true
    })
}
