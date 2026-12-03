param(
    [Parameter(Mandatory)][string]$Tag,
    # The published package as the readback downloaded it.
    [Parameter(Mandatory)][string]$Package,
    # The release record to read instead of this repository's records/releases/<tag>.json, as the suite passes a fixture.
    [string]$RecordPath = '',
    # A rehearsal runs against an isolated test store, whose new folder must carry the test-store marker; the real run refuses one.
    [switch]$Rehearsal,
    # Stops after the named step, so the suite can resume a stopped switchover: blocking-copy, legacy-trust, move-item (after the first moved
    # item), move, context or install.
    [string]$StopAfter = '',
    [int]$LockTimeoutSeconds = 10
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Moves this machine from the legacy line in %LOCALAPPDATA%\DLSS5-ADDER to the new line in %LOCALAPPDATA%\Pluri-Bot with the release's
# verified bytes, in the order the spec's Switchover on this machine sets: the blocking copy in the old canonical slot, the legacy trust
# records moved aside, the runtime state moved into the new folder, the shared agent context rewritten and the old folder's pointer left,
# then the release procedure's install and live check. Each step is guarded by the content it expects, so a stopped switchover continues
# from the first step not yet done when it is run again with the same release.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$script:SwitchoverName = [IO.Path]::GetFileNameWithoutExtension($PSCommandPath)
# A refusal is one line on stderr and exit 1, so its reason reads whole rather than wrapped by the console's error view.
trap {
    [Console]::Error.WriteLine($script:SwitchoverName + ': ' + $_.Exception.Message)
    exit 1
}
$stops = @('', 'blocking-copy', 'legacy-trust', 'move-item', 'move', 'context', 'install')
if ($StopAfter -cnotin $stops) { throw "Unknown step for -StopAfter: $StopAfter" }
$record = if ($RecordPath.Length -gt 0) { ConvertFrom-Dlss5ReleaseRecord -Text ([IO.File]::ReadAllText($RecordPath, [Text.UTF8Encoding]::new($false, $true))) -Tag $Tag } else { Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag }
$old = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'DLSS5-ADDER'))
$journalPath = Join-Path $old 'switchover.json'
$oldRecords = Join-Path $old 'release-records'
$readbackRelative = Join-Path $Tag ('readback\' + $script:Dlss5PackageName)
$Package = [IO.Path]::GetFullPath($Package)
$fromLegacyReadback = [string]::Equals($Package, (Join-Path $oldRecords $readbackRelative), [StringComparison]::OrdinalIgnoreCase)
if ($fromLegacyReadback -and [IO.File]::Exists($journalPath) -and -not [IO.Directory]::Exists($oldRecords)) {
    $Package = Join-Path $env:LOCALAPPDATA ('Pluri-Bot\release-records\' + $readbackRelative)
}
$bytes = [IO.File]::ReadAllBytes($Package)
$sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes))
if ($sha256 -cne $record.package_sha256) { throw "The package $sha256 is not the published release $($record.package_sha256)." }
. ([scriptblock]::Create((& (Join-Path $PSScriptRoot 'Get-PayloadDefinitions.ps1') -Path $Package))) -SelfPath $Package
$identity = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
if (-not (Test-PluriBotCleanPublishedPackage $identity) -or $null -ne $identity.Mark -or (Get-PluriBotPairKey $identity) -cne ([string]$record.engine_version + '-' + [string]$record.mission_version)) { throw "The package is not the published DLSS release $Tag." }
Initialize-PluriBotFileNative

$utf8 = [Text.UTF8Encoding]::new($false, $true)
$new = Get-PluriBotStorePath
$asideRoot = Join-Path $old 'legacy-trust'
$stageAside = Join-Path $old 'legacy-stage'
$markerPath = Join-Path $new $script:PluriBotTestStoreMarkerName
$trustFiles = @('engine\ENGINE.md', 'DLSS5_MACHINE_NOTES.md')
# The old folder keeps the frozen archive, its project files, the scratch and lock files at its root, the blocking copy and what this script
# leaves there; the runtime state and release-records\ move. Anything else in it stops the move, so nothing is left behind unnoticed.
$kept = @('DLSS5-ADDER.cmd', 'development', 'CLAUDE.md', 'AGENTS.md', '.gitignore', '.claude', '.nightshift', '.tmp', '.idea-ledger.lock', '.bootstrap.lock', 'switchover.json', 'legacy-trust', 'legacy-stage', 'review-data')
$moved = @('machine-config.json', 'machine-config.json.bkp', 'guards', 'engine', 'DLSS5_MACHINE_NOTES.md', 'DLSS5_PROJECT_KNOWLEDGE.md', 'dlssnr-patcher', 'prompts', 'sessions', 'snapshots', 'updates', 'missions', 'mission-tests', 'test-runs', 'release-records', 'MISSION.md', 'PROJECT.json', 'SEED.json')
$contextSource = Join-Path $repository 'switchover\AGENTS.md'
$pointerSource = Join-Path $repository 'switchover\AGENTS.old-folder.md'

function Write-SwitchoverLine {
    param([Parameter(Mandatory)][string]$Text)

    [Console]::WriteLine($script:SwitchoverName + ': ' + $Text)
}

function Stop-SwitchoverIfRequested {
    param([Parameter(Mandatory)][string]$Step)

    if ($StopAfter -ceq $Step) {
        Write-SwitchoverLine "stopped after $Step as requested; run it again to continue."
        exit 0
    }
}

function Get-SwitchoverSha256 {
    param([Parameter(Mandatory)][string]$Path)

    return [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Path)))
}

function Write-SwitchoverFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][byte[]]$Bytes)

    # Writes a candidate beside the destination and moves it into place, so the destination holds either its old bytes or the new ones.
    $candidate = Join-Path (Split-Path -Parent $Path) ('.' + [IO.Path]::GetFileName($Path) + '.switchover-' + [Guid]::NewGuid().ToString('N'))
    [IO.File]::WriteAllBytes($candidate, $Bytes)
    [IO.File]::Move($candidate, $Path, $true)
    if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($Path), $Bytes)) { throw "The write of $Path did not read back." }
}

function Enter-SwitchoverOldLock {
    # The legacy engine holds the old folder's bootstrap lock, an empty file opened without sharing, while it reads or changes the
    # canonical slot and the trust records, so holding it keeps every legacy launch out of the step.
    $path = Join-Path $old '.bootstrap.lock'
    if (-not [IO.File]::Exists($path)) {
        try { ([IO.FileStream]::new($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)).Dispose() }
        catch [IO.IOException] {
            # Another process created it first; it is opened below like any existing lock file.
        }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return [IO.FileStream]::new($path, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch [IO.IOException] {
            if ($timer.Elapsed.TotalSeconds -ge $LockTimeoutSeconds) { throw "The old folder's bootstrap lock $path is held, so a legacy launch may be running. Close every DLSS 5 ADDER window, then run the switchover again." }
            Start-Sleep -Milliseconds 200
        }
    }
}

function Enter-SwitchoverMutex {
    param([Parameter(Mandatory)][string]$Name, [int]$Milliseconds = 0)

    # Returns the held mutex, or null when another process holds it. An abandoned mutex belonged to a holder that ended.
    $mutex = [Threading.Mutex]::new($false, $Name)
    try {
        $acquired = $false
        try { $acquired = $mutex.WaitOne($Milliseconds) }
        catch [Threading.AbandonedMutexException] { $acquired = $true }
        if ($acquired) { return $mutex }
    }
    catch { $mutex.Dispose(); throw }
    $mutex.Dispose()

    return $null
}

function Exit-SwitchoverMutexes {
    param([AllowEmptyCollection()][Collections.Generic.List[Threading.Mutex]]$Mutexes)

    foreach ($mutex in $Mutexes) { $mutex.ReleaseMutex(); $mutex.Dispose() }
    $Mutexes.Clear()
}

function Read-SwitchoverJournal {
    # The journal names the release that began the move and the items the move takes, written before the first item moves, so a stopped
    # move resumes with the same list and the new folder's content can be told apart from content the move did not put there. A successor
    # that supersedes that release continues from the same journal.
    if (-not [IO.File]::Exists($journalPath)) { return $null }
    $journal = [IO.File]::ReadAllText($journalPath, $utf8) | ConvertFrom-Json -DateKind String
    if ($journal.schema_version -ne 1 -or $null -eq $journal.items) { throw "The switchover journal $journalPath is not one this script wrote; the switchover stops." }
    if ('guards' -cin $journal.items -and ($null -eq $journal.PSObject.Properties['guards_identity'] -or $journal.guards_identity -cnotmatch '\A[0-9A-F]{48}\z')) {
        throw "The switchover journal $journalPath does not identify the original guard directory; the switchover stops."
    }

    return $journal
}

function Test-SwitchoverInOld {
    param([Parameter(Mandatory)][string]$Item)

    if ($Item -ceq 'guards') {
        $destination = Join-Path $new $Item
        if ([IO.Directory]::Exists($destination)) {
            if ([PluriBotFileNative]::InspectPath($destination, $true) -cne $journal.guards_identity) {
                throw "The guard directory $destination is not the one the move took."
            }

            # The original directory arrived, so a legacy launch can leave fresh guard scratch in the old folder.
            return $false
        }
    }

    # The old folder holds the shared agent context until the move takes it. The pointer does not count as shared agent context.
    $path = Join-Path $old $Item
    if ([IO.Directory]::Exists($path)) { return $true }
    if (-not [IO.File]::Exists($path)) { return $false }

    return -not ($Item -ceq 'AGENTS.md' -and [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($path), [IO.File]::ReadAllBytes($pointerSource)))
}

function Get-SwitchoverTrustFile {
    param([Parameter(Mandatory)][string]$Relative, $Journal)

    # A trust file is in the old folder until the move takes it, and in the new one after.
    $path = Join-Path $old $Relative
    if ([IO.File]::Exists($path)) { return $path }
    $path = Join-Path $new $Relative
    if ($null -ne $Journal -and [IO.File]::Exists($path)) { return $path }

    return $null
}

function Get-SwitchoverLegacyTrustLines {
    param([Parameter(Mandatory)][string]$Text)

    return @([regex]::Matches($Text, '(?m)^### bootstrap_[^\r\n]*') | ForEach-Object { $_.Value })
}

function Assert-SwitchoverNewStore {
    param($Journal)

    # The new folder holds nothing the move did not put there, apart from the marker of a rehearsal's test store.
    if (-not [IO.Directory]::Exists($new)) { return }
    $allowed = @(if ($Rehearsal) { $script:PluriBotTestStoreMarkerName }) + @(if ($null -ne $Journal) { @($Journal.items) })
    foreach ($entry in [IO.Directory]::GetFileSystemEntries($new)) {
        $name = [IO.Path]::GetFileName($entry)
        if ($name -cnotin $allowed) { throw "The new folder $new already holds $name, which the switchover did not move there; the move stops so it overwrites nothing. Move it out, then run the switchover again." }
    }
}

function Get-SwitchoverGuardTokens {
    param($Journal)

    # Each game folder a location record names: its recorded guard token and, while the folder exists, the token the guard would use now.
    $locations = Join-Path $old 'engine\locations'
    if (-not [IO.Directory]::Exists($locations) -and $null -ne $Journal) { $locations = Join-Path $new 'engine\locations' }
    $tokens = [Collections.Generic.List[pscustomobject]]::new()
    if (-not [IO.Directory]::Exists($locations)) { return ,$tokens }
    foreach ($folder in [IO.Directory]::GetDirectories($locations)) {
        $path = Join-Path $folder 'LOCATION.md'
        if (-not [IO.File]::Exists($path)) { throw "The location record folder $folder holds no LOCATION.md, so the switchover cannot tell whether a session there is open; the move stops." }
        $text = [IO.File]::ReadAllText($path, $utf8)
        $game = [regex]::Match($text, '(?m)^### location_path: ([^\r\n]+)\r?$')
        $recorded = [regex]::Match($text, '(?m)^### folder_token: ([0-9a-f]{48}|P[0-9a-f]{64})\r?$')
        if (-not $game.Success) { throw "The location record $path names no game folder, so the switchover cannot tell whether a session there is open; the move stops." }
        $gamePath = $game.Groups[1].Value.TrimEnd("`r")
        $current = $null
        if ([IO.Directory]::Exists($gamePath)) {
            try { $current = [PluriBotFileNative]::FolderToken($gamePath, $false) }
            catch { throw "The guard of $gamePath could not be identified ($($_.Exception.Message)), so the switchover cannot tell whether a session there is open; the move stops." }
        }
        elseif (-not $recorded.Success) { throw "The location record $path names neither an existing game folder nor a guard token, so the switchover cannot tell whether a session there is open; the move stops." }
        foreach ($token in @($(if ($recorded.Success) { $recorded.Groups[1].Value }), $current) | Where-Object { $null -ne $_ } | Select-Object -Unique) {
            $tokens.Add([pscustomobject]@{ Token = $token; Game = $gamePath })
        }
    }

    return ,$tokens
}

$journal = Read-SwitchoverJournal
if (-not $Rehearsal -and [IO.File]::Exists($markerPath)) { throw "The new folder holds the test-store marker $markerPath, which would let builds that carry the engine mark of an unreleased engine write trust in this machine's real store; the switchover stops. Remove the marker and anything a test put there, then run it again." }
if ($Rehearsal -and -not [IO.File]::Exists($markerPath)) { throw "A rehearsal runs only against an isolated test store, and $new carries no test-store marker." }
# The readback that tools/Publish-Release.ps1 recorded on this machine must have passed for exactly this release, wherever release-records\
# is at this step.
$recordsRoot = if ([IO.Directory]::Exists((Join-Path $old 'release-records'))) { Join-Path $old 'release-records' } else { Join-Path $new 'release-records' }
$publication = Join-Path $recordsRoot ($Tag + '\publication.json')
$readback = if ([IO.File]::Exists($publication)) { Get-Content -LiteralPath $publication -Raw | ConvertFrom-Json -DateKind String } else { $null }
if ($null -eq $readback -or $readback.tag -cne $Tag -or $readback.readback -cne 'pass' -or $readback.package_sha256 -cne $sha256) { throw "No passing readback of $Tag is recorded at $publication, so the switchover does not start." }
if (-not [IO.Directory]::Exists($old)) { throw "The old folder $old does not exist; this machine has no legacy line to switch over." }

# The blocking copy keeps a new legacy DLSS launch from seeding the slot or writing first-use trust. An earlier blocking copy still works.
$lock = Enter-SwitchoverOldLock
try {
    if (-not $Rehearsal) {
        $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
        $processes = Get-CimInstance -ClassName Win32_Process -Filter "Name = 'pwsh.exe'" -Property ProcessId, SessionId, CommandLine
        foreach ($process in $processes) {
            if ($process.SessionId -eq $sessionId -and [string]::IsNullOrWhiteSpace($process.CommandLine)) {
                throw "The switchover could not identify PowerShell process $($process.ProcessId). Close every legacy DLSS 5 ADDER window and check that process before retrying."
            }
            if ($process.CommandLine -match '(?:^|\s)-File\s+"?[^"\r\n]*[\\/]dlss5-updater-[0-9a-f]{32}\.ps1"?\s+-SelfPath(?:\s|$)') {
                throw "Legacy DLSS 5 ADDER process $($process.ProcessId) is still open. Close every legacy package window, including menus, before retrying."
            }
        }
    }
    $slot = Join-Path $old 'DLSS5-ADDER.cmd'
    $placed = 'placed'
    if ([IO.File]::Exists($slot)) {
        $current = [IO.File]::ReadAllBytes($slot)
        $head = [Text.Encoding]::ASCII.GetString($current, 0, [Math]::Min($current.Length, 4096))
        $newLine = $false
        try { $newLine = (Get-PluriBotBootstrapIdentity -Bytes $current -Strict).MissionId -ceq 'dlss5' }
        catch {
            # Bytes the new engine refuses, a legacy copy among them, are not new-line bytes; the legacy marker decides below.
        }
        if ($newLine) { $placed = 'kept' }
        elseif ($head -cnotmatch '(?m)^rem DLSS5_BOOTSTRAP_VERSION=[1-9][0-9]*\r?$') { throw "The old canonical slot $slot holds neither a legacy copy nor a new-line DLSS package; the switchover stops." }
    }
    if ($placed -ceq 'placed') { Write-SwitchoverFile -Path $slot -Bytes $bytes }
    Write-SwitchoverLine "blocking copy $placed in $slot."
}
finally { $lock.Dispose() }
Stop-SwitchoverIfRequested 'blocking-copy'

# The legacy trust records: every bootstrap_* line of the engine file and of its mirror in the machine notes, set aside in legacy-trust\ as
# the files held them and then removed, under the old bootstrap lock and the legacy notes mutex the legacy engine writes them under.
$lock = Enter-SwitchoverOldLock
$mutexes = [Collections.Generic.List[Threading.Mutex]]::new()
try {
    $notesMutex = Enter-SwitchoverMutex -Name 'Local\DLSS5-ADDER-MACHINE-NOTES' -Milliseconds ($LockTimeoutSeconds * 1000)
    if ($null -eq $notesMutex) { throw 'The legacy machine-notes lock is held, so a legacy session may be writing notes. Close every DLSS 5 ADDER window, then run the switchover again.' }
    $mutexes.Add($notesMutex)
    foreach ($relative in $trustFiles) {
        $path = Get-SwitchoverTrustFile -Relative $relative -Journal $journal
        if ($null -eq $path) { continue }
        $text = [IO.File]::ReadAllText($path, $utf8)
        $lines = @(Get-SwitchoverLegacyTrustLines $text)
        if ($lines.Count -eq 0) { continue }
        $aside = Join-Path $asideRoot $relative
        if ([IO.File]::Exists($aside)) {
            # A stop between the aside copy and the removal leaves both; legacy trust the aside does not hold was written after it.
            $held = [IO.File]::ReadAllText($aside, $utf8)
            foreach ($line in $lines) { if (-not $held.Contains($line + "`r`n") -and -not $held.Contains($line + "`n")) { throw "$path holds legacy trust that $aside does not, so legacy trust was written after it was set aside; the switchover stops." } }
        }
        else {
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $aside))
            Write-SwitchoverFile -Path $aside -Bytes ([IO.File]::ReadAllBytes($path))
        }
        Write-SwitchoverFile -Path $path -Bytes ([Text.UTF8Encoding]::new($false).GetBytes([regex]::Replace($text, '(?m)^### bootstrap_[^\r\n]*(\r?\n|\z)', '')))
    }
    foreach ($relative in $trustFiles) {
        $path = Get-SwitchoverTrustFile -Relative $relative -Journal $journal
        if ($null -ne $path -and @(Get-SwitchoverLegacyTrustLines ([IO.File]::ReadAllText($path, $utf8))).Count -ne 0) { throw "Legacy trust remains in $path; the switchover stops." }
    }
    Write-SwitchoverLine "legacy trust set aside in $asideRoot; none remains in the engine file or the machine notes."
}
finally {
    Exit-SwitchoverMutexes $mutexes
    $lock.Dispose()
}
Stop-SwitchoverIfRequested 'legacy-trust'

# The runtime state moves with release-records\ into the new folder, refused while the old bootstrap lock or the guard of any game folder a
# location record names is held, or when either cannot be told. The guards stay held until the move ends, so no legacy session starts
# writing notes or location records in the old folder meanwhile.
$lock = Enter-SwitchoverOldLock
$mutexes = [Collections.Generic.List[Threading.Mutex]]::new()
try {
    $done = $null -ne $journal -and @($journal.items | Where-Object { Test-SwitchoverInOld $_ }).Count -eq 0
    if (-not $done) {
        foreach ($guard in (Get-SwitchoverGuardTokens -Journal $journal)) {
            $mutex = Enter-SwitchoverMutex -Name ('Local\DLSS5-ADDER-GUARD-' + $guard.Token)
            if ($null -eq $mutex) { throw "A legacy DLSS 5 ADDER operation is running for $($guard.Game). Let it finish and close its window, then run the switchover again." }
            $mutexes.Add($mutex)
        }
        $unknown = @([IO.Directory]::GetFileSystemEntries($old) | ForEach-Object { [IO.Path]::GetFileName($_) } | Where-Object { $_ -cnotin $kept -and $_ -cnotin $moved -and $_ -cnotmatch '\A(?:INSTRUCTIONS\.[^\\/]+\.md|TEST\.[^\\/]+\.ps1)\z' })
        if ($unknown.Count -gt 0) { throw "The old folder holds $($unknown -join ', '), which the switchover neither moves nor keeps; the move stops. Move each out or decide where it belongs, then run the switchover again." }
        $present = @([IO.Directory]::GetFileSystemEntries($old) | ForEach-Object { [IO.Path]::GetFileName($_) } | Where-Object { $_ -cnotin $kept })
        Assert-SwitchoverNewStore -Journal $journal
        if ($null -ne $journal) {
            $late = @($present | Where-Object { $_ -cnotin @($journal.items) })
            if ($late.Count -gt 0) { throw "The old folder gained $($late -join ', ') after the move began; the move stops. Decide where each belongs, then run the switchover again." }
        }
        # The legacy stage, which the new engine would read as a blocked stage, is set aside in the old folder before updates\ moves.
        foreach ($name in @('DLSS5-ADDER.staged.cmd', 'stage.json')) {
            $source = Join-Path $old ('updates\' + $name)
            if (-not [IO.File]::Exists($source)) { continue }
            $destination = Join-Path $stageAside $name
            if ([IO.File]::Exists($destination)) { throw "$destination already exists, so the legacy stage $source cannot be set aside; the switchover stops." }
            $null = [IO.Directory]::CreateDirectory($stageAside)
            [IO.File]::Move($source, $destination)
        }
        if ($null -eq $journal) {
            $context = Join-Path $old 'AGENTS.md'
            $contextSha256 = if ([IO.File]::Exists($context)) { Get-SwitchoverSha256 $context } else { $null }
            $guardsIdentity = if ('guards' -cin $present) { [PluriBotFileNative]::InspectPath((Join-Path $old 'guards'), $true) } else { $null }
            $entry = [ordered]@{ schema_version = 1; tag = $Tag; package_sha256 = $sha256; items = @($present + @(if ($null -ne $contextSha256) { 'AGENTS.md' })); shared_context_sha256 = $contextSha256; guards_identity = $guardsIdentity }
            Write-SwitchoverFile -Path $journalPath -Bytes ([Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $entry -Depth 3) + "`r`n"))
            $journal = Read-SwitchoverJournal
        }
        $null = [IO.Directory]::CreateDirectory($new)
        $count = 0
        foreach ($item in @($journal.items)) {
            $source = Join-Path $old $item
            $destination = Join-Path $new $item
            $inOld = Test-SwitchoverInOld $item
            $inNew = [IO.File]::Exists($destination) -or [IO.Directory]::Exists($destination)
            if ($inOld -and $inNew) { throw "$item is in both the old folder and the new one; the move stops. Keep the one that belongs, then run the switchover again." }
            if (-not $inOld -and -not $inNew) { throw "$item, which the move takes, is in neither the old folder nor the new one; the switchover stops." }
            if (-not $inOld) { continue }
            if ([IO.Directory]::Exists($source)) { [IO.Directory]::Move($source, $destination) } else { [IO.File]::Move($source, $destination) }
            $count++
            if ($count -eq 1) { Stop-SwitchoverIfRequested 'move-item' }
        }
    }
    Write-SwitchoverLine "runtime state moved into $new."
}
finally {
    Exit-SwitchoverMutexes $mutexes
    $lock.Dispose()
}
Stop-SwitchoverIfRequested 'move'

# The shared agent context game sessions read is rewritten for the new line where the move left the old one, and the old folder keeps a
# short pointer at the repositories in its place.
$contextBytes = [IO.File]::ReadAllBytes($contextSource)
$context = Join-Path $new 'AGENTS.md'
if (-not [IO.File]::Exists($context) -or -not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($context), $contextBytes)) {
    $expected = $journal.shared_context_sha256
    $present = [IO.File]::Exists($context)
    if (($present -and (Get-SwitchoverSha256 $context) -cne $expected) -or (-not $present -and $null -ne $expected)) { throw "The shared agent context $context is not the one the move carried; the switchover stops." }
    Write-SwitchoverFile -Path $context -Bytes $contextBytes
}
$pointerBytes = [IO.File]::ReadAllBytes($pointerSource)
$pointer = Join-Path $old 'AGENTS.md'
if ([IO.File]::Exists($pointer)) {
    if (-not [Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($pointer), $pointerBytes)) { throw "The old folder's $pointer is neither the shared agent context the move carried nor the pointer; the switchover stops." }
}
else { Write-SwitchoverFile -Path $pointer -Bytes $pointerBytes }
Write-SwitchoverLine "shared agent context rewritten in $context and the pointer left in $pointer."
Stop-SwitchoverIfRequested 'context'

# The release procedure's install and live check, against release-records\ in its new place.
$records = Join-Path $new 'release-records'
if ($fromLegacyReadback) {
    $Package = Join-Path $records $readbackRelative
}
$fixture = @(if ($RecordPath.Length -gt 0) { '-RecordPath', $RecordPath })
& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Install-Canonical.ps1') -Tag $Tag -Package $Package -RecordsRoot $records @fixture
if ($LASTEXITCODE -ne 0) { throw 'The install failed; the switchover stops. Run it again once the cause is fixed.' }
Stop-SwitchoverIfRequested 'install'
& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-LiveCheck.ps1') -Tag $Tag -RecordsRoot $records @fixture
if ($LASTEXITCODE -ne 0) { throw "The switchover is paused at the live check of $Tag. The legacy trust stays set aside and $Tag stays installed. Follow the live check message above." }
Write-SwitchoverLine "switchover to $Tag complete. Replace each game copy with the published package, rename its game notes to DLSS5-Bot.md, and commit that where Git tracks the game folder."
