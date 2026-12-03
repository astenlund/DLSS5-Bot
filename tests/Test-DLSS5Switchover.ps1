# Loaded by the release suite after the publication cases: the switchover from the legacy line, rehearsed on isolated stores that hold a
# legacy store, %LOCALAPPDATA%\DLSS5-ADDER, beside the new one. The legacy store is written by the legacy v67 fixture's own code: its trust
# as an accepted prompt writes it, and the rest by a task session it runs with a stub agent. The release is the unmarked candidate, with a
# fixture release record, a passing readback recorded as tools/Publish-Release.ps1 records one, and recorded responses for the live check.
$script:SwitchoverTool = Join-Path $PSScriptRoot '..\tools\Invoke-Switchover.ps1'
$script:LegacyHelper = Join-Path $PSScriptRoot 'Invoke-LegacyFixture.ps1'
$script:LegacyV67 = Join-Path $PSScriptRoot 'fixtures\DLSS5-ADDER.v67.cmd'
$script:LegacyHelloWorld = Join-Path $PSScriptRoot 'fixtures\DLSS5-ADDER.hello-world.v67.cmd'
$script:DeadProxy = 'http://127.0.0.1:9'

function Invoke-Dlss5LegacyFixture {
    param([Parameter(Mandatory)][string]$LocalAppData, [Parameter(Mandatory)][string]$Package, [Parameter(Mandatory)][string]$Mode)

    $result = Invoke-Dlss5ProcessWithInput -FilePath 'pwsh' -Arguments @('-NoProfile', '-File', $script:LegacyHelper, '-Package', $Package, '-Mode', $Mode) -InputLines @() -Environment @{ LOCALAPPDATA = $LocalAppData }
    if ($result.ExitCode -ne 0) { throw "The legacy fixture's $Mode failed: $($result.StandardError)" }
}

function Invoke-Dlss5LegacyLaunch {
    param([Parameter(Mandatory)]$Store, [Parameter(Mandatory)][string]$Copy, [AllowEmptyCollection()][string[]]$Arguments = @())

    # A legacy copy launched from its game folder, with the stub agent and a dead proxy, so its update check fails fast offline.
    $variables = @{ LOCALAPPDATA = $Store.LocalAppData; DLSS5_AGENT_HOST = $Store.Stub; DLSS5_CLAUDE_MODEL = 'opus'; HTTPS_PROXY = $script:DeadProxy; HTTP_PROXY = $script:DeadProxy; NO_PROXY = '' }

    return Invoke-Dlss5ProcessWithInput -FilePath 'cmd.exe' -Arguments (@('/d', '/c', $Copy) + $Arguments) -InputLines @() -WorkingDirectory (Split-Path -Parent $Copy) -Environment $variables
}

function New-Dlss5SwitchoverRelease {
    param([Parameter(Mandatory)]$Store, [Parameter(Mandatory)][byte[]]$Bytes, [hashtable]$Fields = @{}, [string]$Name = 'release', [hashtable]$Index = @{})

    # A release for the store's switchover: its package, its fixture release record, its passing readback where release-records\ is now,
    # and the recorded responses its live check reads.
    $identity = Get-PluriBotBootstrapIdentity -Bytes $Bytes -Strict
    $tag = 'v' + [string]$identity.Version + '-' + [string]$identity.MissionVersion
    $folder = Join-Path $Store.Root $Name
    $null = New-Item -ItemType Directory -Force $folder
    $record = Join-Path $folder 'record.json'
    [IO.File]::WriteAllText($record, (New-Dlss5ReleaseRecordText -Candidate $identity -Fields $Fields), [Text.UTF8Encoding]::new($false))
    $records = if (Test-Path -LiteralPath (Join-Path $Store.Old 'release-records')) { Join-Path $Store.Old 'release-records' } else { Join-Path $Store.New 'release-records' }
    $readback = Join-Path $records ($tag + '\readback')
    $null = New-Item -ItemType Directory -Force $readback
    $package = Join-Path $readback 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($package, $Bytes)
    [IO.File]::WriteAllText((Join-Path $records ($tag + '\publication.json')), ([ordered]@{ tag = $tag; readback = 'pass'; package_sha256 = $identity.Sha256 } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    $responses = Join-Path $folder 'responses'
    Write-Dlss5RecordedRelease -Folder $responses -Package $Bytes -Index $Index

    return [pscustomobject]@{ Tag = $tag; Package = $package; Record = $record; Responses = $responses; Bytes = $Bytes; Identity = $identity }
}

function New-Dlss5SwitchoverStore {
    param([Parameter(Mandatory)][string]$Name, [switch]$NoSession)

    # The legacy store as this machine holds it: v67's trust, the v67 copy in the old canonical slot, and the state a v67 task session
    # leaves (the engine file with its probes, a location record, the machine notes, the knowledge file and session records), with the
    # rest of the runtime state the old folder carries beside it. The new folder holds only the test-store marker.
    $root = Join-Path $script:ScratchRoot ('switchover-' + $Name)
    $localAppData = Join-Path $root 'localappdata'
    $old = Join-Path $localAppData 'DLSS5-ADDER'
    $game = Join-Path $root 'game'
    $agent = Join-Path $root 'agent'
    $null = New-Item -ItemType Directory -Force $old, $game, $agent
    $null = New-Dlss5TestStore $localAppData
    New-Dlss5TargetExecutable $game
    $stub = Join-Path $agent 'claude.cmd'
    [IO.File]::WriteAllText($stub, "@echo off`r`nexit /b 0`r`n", [Text.ASCIIEncoding]::new())
    $copy = Join-Path $game 'DLSS5-ADDER.cmd'
    [IO.File]::WriteAllBytes($copy, [IO.File]::ReadAllBytes($script:LegacyV67))
    Invoke-Dlss5LegacyFixture -LocalAppData $localAppData -Package $copy -Mode trust
    $store = [pscustomobject]@{ Root = $root; LocalAppData = $localAppData; Old = $old; New = (Join-Path $localAppData 'Pluri-Bot'); Game = $game; Copy = $copy; Stub = $stub }
    if ($NoSession) { [IO.File]::WriteAllBytes((Join-Path $old 'DLSS5-ADDER.cmd'), [IO.File]::ReadAllBytes($script:LegacyV67)) }
    else {
        $armed = Join-Path $root 'armed.cmd'
        [IO.File]::WriteAllBytes($armed, [IO.File]::ReadAllBytes($script:LegacyV67))
        Invoke-Dlss5LegacyFixture -LocalAppData $localAppData -Package $armed -Mode arm
        [IO.File]::WriteAllBytes($copy, [IO.File]::ReadAllBytes($armed))
        $session = Invoke-Dlss5LegacyLaunch -Store $store -Copy $copy -Arguments @('switchover rehearsal')
        if ($session.ExitCode -ne 0) { throw "The legacy task session failed: $($session.StandardOutput) $($session.StandardError)" }
        if (-not (Test-Path -LiteralPath (Join-Path $old 'engine\locations'))) { throw 'The legacy task session wrote no location record.' }
    }
    $files = [ordered]@{
        'AGENTS.md' = "# Legacy shared agent context`r`n"
        'CLAUDE.md' = "@AGENTS.md`r`n"
        'updates\stage.json' = '{"schema_version":1,"state":"staged","version":68,"sha256":"' + ('0' * 64) + '","file_name":"DLSS5-ADDER.cmd"}' + "`r`n"
        'test-runs\console-delegation-restore.json' = "{}`r`n"
        'development\archive.txt' = "frozen`r`n"
        'dlssnr-patcher\builds\build.json' = '{"python":"' + (Join-Path $old 'dlssnr-patcher\python').Replace('\', '\\') + '"}' + "`r`n"
    }
    foreach ($relative in $files.Keys) {
        $path = Join-Path $old $relative
        $null = New-Item -ItemType Directory -Force (Split-Path -Parent $path)
        [IO.File]::WriteAllText($path, $files[$relative], [Text.UTF8Encoding]::new($false))
    }
    [IO.File]::WriteAllBytes((Join-Path $old 'updates\DLSS5-ADDER.staged.cmd'), [IO.File]::ReadAllBytes($script:LegacyV67))
    $null = New-Item -ItemType Directory -Force (Join-Path $old 'release-records')

    return $store
}

function Invoke-Dlss5Switchover {
    param([Parameter(Mandatory)]$Store, [Parameter(Mandatory)]$Release, [string]$StopAfter = '', [switch]$Real)

    $arguments = @('-NoProfile', '-File', $script:SwitchoverTool, '-Tag', $Release.Tag, '-Package', $Release.Package, '-RecordPath', $Release.Record, '-LockTimeoutSeconds', '1')
    if (-not $Real) { $arguments += '-Rehearsal' }
    if ($StopAfter.Length -gt 0) { $arguments += @('-StopAfter', $StopAfter) }
    $variables = @{ LOCALAPPDATA = $Store.LocalAppData; PLURI_BOT_TEST_RECORDED_RESPONSES = $Release.Responses; HTTPS_PROXY = $script:DeadProxy; HTTP_PROXY = $script:DeadProxy; NO_PROXY = '' }

    return Invoke-Dlss5ProcessWithInput -FilePath 'pwsh' -Arguments $arguments -InputLines @() -WorkingDirectory $Store.Root -Environment $variables
}

function Get-Dlss5SwitchoverListing {
    param([Parameter(Mandatory)][string]$Path)

    # A folder's files and their hashes, without the bootstrap lock, an empty file every launch and the switchover create to take the lock.
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $full = [IO.Path]::GetFullPath($Path)

    return @(Get-ChildItem -LiteralPath $full -Recurse -Force -File | Where-Object { $_.Name -cne '.bootstrap.lock' } | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($full.Length) + ' ' + [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($_.FullName))) }) -join "`n"
}

function Get-Dlss5LegacyTrustLines {
    param([Parameter(Mandatory)][string]$Path)

    # The legacy trust lines in a store's engine file and machine notes, wherever they are, apart from the copies set aside in legacy-trust\.
    $lines = foreach ($relative in @('engine\ENGINE.md', 'DLSS5_MACHINE_NOTES.md')) {
        $file = Join-Path $Path $relative
        if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllLines($file) | Where-Object { $_.StartsWith('### bootstrap_', [StringComparison]::Ordinal) } }
    }

    return @($lines)
}

function Get-Dlss5SwitchoverText {
    param([Parameter(Mandatory)]$Result)

    return $Result.StandardOutput + $Result.StandardError
}

Invoke-Dlss5Case 'switchover places the blocking copy, sets legacy trust aside, moves the state and installs, and the new engine reads the carried state unchanged' {
    $store = New-Dlss5SwitchoverStore 'order'
    $release = New-Dlss5SwitchoverRelease -Store $store -Bytes $script:ReleaseBytes
    $oldSlot = Join-Path $store.Old 'DLSS5-ADDER.cmd'
    $engineBefore = [IO.File]::ReadAllText((Join-Path $store.Old 'engine\ENGINE.md'))
    $notesBefore = [IO.File]::ReadAllText((Join-Path $store.Old 'DLSS5_MACHINE_NOTES.md'))
    $legacyTrust = @(Get-Dlss5LegacyTrustLines $store.Old)
    Assert-Dlss5True ($legacyTrust.Count -ge 8) 'The legacy store holds no legacy trust in both files.'
    $carried = [ordered]@{}
    foreach ($relative in @('DLSS5_PROJECT_KNOWLEDGE.md', 'test-runs\console-delegation-restore.json', 'dlssnr-patcher\builds\build.json')) { $carried[$relative] = [IO.File]::ReadAllBytes((Join-Path $store.Old $relative)) }
    $locationFolder = @(Get-ChildItem -LiteralPath (Join-Path $store.Old 'engine\locations') -Directory)
    Assert-Dlss5Equal $locationFolder.Count 1 'The legacy session did not leave one location record.'
    $locationRelative = 'engine\locations\' + $locationFolder[0].Name + '\LOCATION.md'
    $carried[$locationRelative] = [IO.File]::ReadAllBytes((Join-Path $store.Old $locationRelative))
    $sessions = Get-Dlss5SwitchoverListing (Join-Path $store.Old 'sessions')

    # The blocking copy replaces the v67 copy the legacy session seeded in the old slot, and nothing else changes.
    $first = Invoke-Dlss5Switchover -Store $store -Release $release -StopAfter 'blocking-copy'
    Assert-Dlss5Equal $first.ExitCode 0 "The blocking copy step failed: $(Get-Dlss5SwitchoverText $first)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($oldSlot)) -Right $script:ReleaseBytes) 'The old slot does not hold the release.'
    Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $store.Old 'engine\ENGINE.md'))) $engineBefore 'The blocking copy step changed the engine file.'
    # A legacy launch between the two steps prints its canonical recovery message and records no legacy trust.
    $between = Invoke-Dlss5LegacyLaunch -Store $store -Copy $store.Copy
    Assert-Dlss5True ($between.StandardOutput.Contains("Move $oldSlot to $oldSlot.untrusted-")) "A legacy launch between the steps did not print its canonical recovery message: $(Get-Dlss5SwitchoverText $between)"
    Assert-Dlss5Equal ((Get-Dlss5LegacyTrustLines $store.Old) -join "`n") ($legacyTrust -join "`n") 'A legacy launch between the steps changed the legacy trust.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($oldSlot)) -Right $script:ReleaseBytes) 'A legacy launch between the steps changed the old slot.'

    # The legacy trust is set aside as the files held it and is then absent from both.
    $second = Invoke-Dlss5Switchover -Store $store -Release $release -StopAfter 'legacy-trust'
    Assert-Dlss5Equal $second.ExitCode 0 "The legacy trust step failed: $(Get-Dlss5SwitchoverText $second)"
    Assert-Dlss5Equal @(Get-Dlss5LegacyTrustLines -Path $store.Old).Count 0 'Legacy trust remains in the old folder.'
    Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $store.Old 'legacy-trust\engine\ENGINE.md'))) $engineBefore 'The engine file was not set aside as it was.'
    Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $store.Old 'legacy-trust\DLSS5_MACHINE_NOTES.md'))) $notesBefore 'The machine notes were not set aside as they were.'
    Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $store.Old 'engine\ENGINE.md'))) ([regex]::Replace($engineBefore, '(?m)^### bootstrap_[^\r\n]*\r\n', '')) 'The engine file lost more than its legacy trust.'

    # The rest moves, the context is rewritten, the release is installed and its live check passes.
    $rest = Invoke-Dlss5Switchover -Store $store -Release $release
    Assert-Dlss5Equal $rest.ExitCode 0 "The switchover did not complete: $(Get-Dlss5SwitchoverText $rest)"
    Assert-Dlss5True $rest.StandardOutput.Contains('live check pass') "The live check did not pass: $($rest.StandardOutput)"
    $remaining = @(Get-ChildItem -LiteralPath $store.Old -Force | ForEach-Object { $_.Name } | Sort-Object -CaseSensitive)
    $expected = @('.bootstrap.lock', 'AGENTS.md', 'CLAUDE.md', 'DLSS5-ADDER.cmd', 'development', 'legacy-stage', 'legacy-trust', 'switchover.json') | Sort-Object -CaseSensitive
    Assert-Dlss5Equal ($remaining -join ',') ($expected -join ',') 'The old folder keeps more or less than it should.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($oldSlot)) -Right $script:ReleaseBytes) 'The old slot no longer holds the blocking copy.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.Old 'legacy-stage\DLSS5-ADDER.staged.cmd'))) -Right ([IO.File]::ReadAllBytes($script:LegacyV67))) 'The legacy stage was not set aside.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath (Join-Path $store.New 'updates\stage.json'))) 'The legacy stage record moved into the new folder.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.Old 'AGENTS.md'))) -Right ([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '..\switchover\AGENTS.old-folder.md')))) 'The old folder does not hold the pointer.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.New 'AGENTS.md'))) -Right ([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '..\switchover\AGENTS.md')))) 'The new folder does not hold the rewritten shared agent context.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.New 'DLSS5-Bot.cmd'))) -Right $script:ReleaseBytes) 'The release is not installed in the new slot.'
    Assert-Dlss5True (Test-Path -LiteralPath (Join-Path $store.New ('release-records\' + $release.Tag + '\live-check.txt'))) 'The live check did not write its record beside the moved release records.'
    foreach ($relative in $carried.Keys) { Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.New $relative))) -Right $carried[$relative]) "$relative did not move unchanged." }
    Assert-Dlss5Equal (Get-Dlss5SwitchoverListing (Join-Path $store.New 'sessions')) $sessions 'The session records did not move unchanged.'
    Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $store.New 'DLSS5_MACHINE_NOTES.md'))) ([regex]::Replace($notesBefore, '(?m)^### bootstrap_[^\r\n]*\r\n', '')) 'The machine notes did not move with only their legacy trust removed.'
    Assert-Dlss5Equal @(Get-Dlss5LegacyTrustLines -Path $store.New).Count 0 'Legacy trust reached the new folder.'
    # The new engine reads the carried location record unchanged and trusts the release the install recorded.
    $read = Invoke-Dlss5WithLocalAppData -Path $store.LocalAppData -Action {
        $state = Get-PluriBotLocationState -Location (Get-PluriBotLocationIdentity -PackagePath (Join-Path $store.Game 'DLSS5-Bot.cmd'))
        [pscustomobject]@{ Relation = $state.Relation; Bytes = $state.Record.Bytes; Trust = (Read-PluriBotTrustState).Trust }
    }
    Assert-Dlss5Equal $read.Relation 'same' 'The new engine does not find the carried location record as this game folder''s.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left $read.Bytes -Right $carried[$locationRelative]) 'The new engine read another location record than the one carried.'
    Assert-Dlss5Equal $read.Trust.Releases[$script:ReleasePair] $script:ReleaseIdentity.PublishedSha256 'The install did not record the release in the moved engine file.'
    # Run again, the switchover finds every step done.
    $before = Get-Dlss5SwitchoverListing $store.LocalAppData
    $again = Invoke-Dlss5Switchover -Store $store -Release $release
    Assert-Dlss5True ($again.ExitCode -eq 0 -and $again.StandardOutput.Contains('blocking copy kept') -and $again.StandardOutput.Contains('already in place')) "A second run did not find the switchover done: $(Get-Dlss5SwitchoverText $again)"
    Assert-Dlss5Equal ((Get-Dlss5SwitchoverListing $store.LocalAppData) -replace '(?m)^.*live-check\.txt [0-9a-f]+$', '') ($before -replace '(?m)^.*live-check\.txt [0-9a-f]+$', '') 'A second run changed the stores.'
}

Invoke-Dlss5Case 'switchover leaves legacy launches refused without legacy trust, and the blocking copy refused without trust' {
    $store = New-Dlss5SwitchoverStore 'legacy-launches'
    $release = New-Dlss5SwitchoverRelease -Store $store -Bytes $script:ReleaseBytes
    $done = Invoke-Dlss5Switchover -Store $store -Release $release
    Assert-Dlss5Equal $done.ExitCode 0 "The switchover did not complete: $(Get-Dlss5SwitchoverText $done)"
    $oldSlot = Join-Path $store.Old 'DLSS5-ADDER.cmd'
    # A legacy launch can recreate guard scratch in the old folder before it refuses, which nothing reads, so the comparison leaves it out.
    $oldOutsideGuards = { (Get-Dlss5SwitchoverListing $store.Old) -replace '(?m)^\\guards\\[^\n]*(\n|\z)', '' }
    $oldListing = & $oldOutsideGuards
    $newListing = Get-Dlss5SwitchoverListing $store.New
    $unchanged = {
        param([string]$Label)
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($oldSlot)) -Right $script:ReleaseBytes) "$Label changed the old slot."
        Assert-Dlss5Equal @(Get-Dlss5LegacyTrustLines -Path $store.Old).Count 0 "$Label wrote legacy trust in the old folder."
        Assert-Dlss5Equal (& $oldOutsideGuards) $oldListing "$Label changed the old folder."
        Assert-Dlss5Equal (Get-Dlss5SwitchoverListing $store.New) $newListing "$Label changed the new folder, its slot or its trust."
    }
    # A clean CRLF copy prints the canonical recovery message and refuses for want of trust in its own engine.
    $clean = Join-Path $store.Root 'clean\DLSS5-ADDER.cmd'
    $null = New-Item -ItemType Directory -Force (Split-Path -Parent $clean)
    [IO.File]::WriteAllBytes($clean, [IO.File]::ReadAllBytes($script:LegacyV67))
    $result = Invoke-Dlss5LegacyLaunch -Store $store -Copy $clean
    Assert-Dlss5True ($result.ExitCode -ne 0 -and $result.StandardOutput.Contains("Move $oldSlot to $oldSlot.untrusted-") -and $result.StandardError.Contains('Malformed canonical cannot authorize an untrusted local launch.')) "A clean legacy copy did not refuse through the untrusted-engine branch: $(Get-Dlss5SwitchoverText $result)"
    & $unchanged 'A clean legacy copy'
    # A Git-tracked LF copy rewrites itself to CRLF and stops at the Git gate, and so does an armed Git-tracked CRLF copy.
    foreach ($variant in @('lf', 'armed')) {
        $fixture = New-Dlss5GitFixture ('switchover-git-' + $variant)
        $copy = Join-Path $fixture.Game 'DLSS5-ADDER.cmd'
        $bytes = [IO.File]::ReadAllBytes($script:LegacyV67)
        if ($variant -ceq 'lf') { $bytes = [Text.UTF8Encoding]::new($false).GetBytes([Text.UTF8Encoding]::new($false).GetString($bytes).Replace("`r`n", "`n")) }
        [IO.File]::WriteAllBytes($copy, $bytes)
        [void](Invoke-Dlss5Git -Repository $fixture.Root add -- ($fixture.RelativeGame + '/DLSS5-ADDER.cmd'))
        [void](Invoke-Dlss5Git -Repository $fixture.Root commit -m 'test: track the legacy copy')
        if ($variant -ceq 'armed') { Invoke-Dlss5LegacyFixture -LocalAppData $store.LocalAppData -Package $copy -Mode arm }
        $result = Invoke-Dlss5LegacyLaunch -Store $store -Copy $copy
        Assert-Dlss5True ($result.ExitCode -ne 0 -and (Get-Dlss5SwitchoverText $result).Contains('Updater Git state blocks replacement')) "A Git-tracked legacy copy ($variant) did not stop at the Git gate: $(Get-Dlss5SwitchoverText $result)"
        & $unchanged "A Git-tracked legacy copy ($variant)"
    }
    # A legacy hello-world base whose trust prompt goes unanswered writes no legacy trust.
    $base = Join-Path $store.Root 'hello-world\DLSS5-ADDER.cmd'
    $null = New-Item -ItemType Directory -Force (Split-Path -Parent $base)
    [IO.File]::WriteAllBytes($base, [IO.File]::ReadAllBytes($script:LegacyHelloWorld))
    $result = Invoke-Dlss5LegacyLaunch -Store $store -Copy $base
    Assert-Dlss5True ($result.ExitCode -ne 0 -and $result.StandardError.Contains("Trusting this package's engine was declined, or could not be asked.")) "The legacy hello-world base did not refuse at its trust prompt: $(Get-Dlss5SwitchoverText $result)"
    & $unchanged 'The legacy hello-world base'
    # The blocking copy, launched where it lies, refuses under its legacy name and writes nothing.
    $result = Invoke-Dlss5ProcessWithInput -FilePath 'cmd.exe' -Arguments @('/d', '/c', $oldSlot) -InputLines @() -WorkingDirectory $store.Old -Environment @{ LOCALAPPDATA = $store.LocalAppData; HTTPS_PROXY = $script:DeadProxy; HTTP_PROXY = $script:DeadProxy }
    Assert-Dlss5True ($result.ExitCode -ne 0 -and $result.StandardError.Contains('so it runs only under that name') -and $result.StandardError.Contains('Nothing was written.')) "The blocking copy did not refuse under its legacy name: $(Get-Dlss5SwitchoverText $result)"
    & $unchanged 'A launch of the blocking copy'

    Assert-Dlss5True ([IO.Directory]::Exists((Join-Path $store.Old 'guards'))) 'The legacy launch did not recreate the old guard directory.'
    Assert-Dlss5True ([IO.Directory]::Exists((Join-Path $store.New 'guards'))) 'The move did not take the original guard directory.'
    $again = Invoke-Dlss5Switchover -Store $store -Release $release
    Assert-Dlss5True ($again.ExitCode -eq 0 -and $again.StandardOutput.Contains('already in place') -and $again.StandardOutput.Contains('live check pass')) "The switchover did not resume after the refused legacy launches: $(Get-Dlss5SwitchoverText $again)"
}

Invoke-Dlss5Case 'switchover replaced game copy refuses old notes names, then runs on the carried state' {
    $store = New-Dlss5SwitchoverStore 'replaced-copy'
    $release = New-Dlss5SwitchoverRelease -Store $store -Bytes $script:ReleaseBytes
    $done = Invoke-Dlss5Switchover -Store $store -Release $release
    Assert-Dlss5Equal $done.ExitCode 0 "The switchover did not complete: $(Get-Dlss5SwitchoverText $done)"
    $location = @(Get-ChildItem -LiteralPath (Join-Path $store.New 'engine\locations') -Directory)[0].FullName
    $carried = Read-PluriBotNotesFile -Path (Join-Path $location 'LOCATION.md') -BeginMarker $LocationBeginMarker -EndMarker $LocationEndMarker
    # The user replaces the legacy copy with the published package; the game notes keep their legacy name until renamed.
    Remove-Item -LiteralPath $store.Copy -Force
    $fixture = [pscustomobject]@{ Game = $store.Game; Updater = (Join-Path $store.Game 'DLSS5-Bot.cmd'); GameNotesPath = (Join-Path $store.Game 'DLSS5-Bot.md'); LocalAppData = $store.LocalAppData; MachineDirectory = $store.New; Stub = $store.Stub }
    [IO.File]::WriteAllBytes($fixture.Updater, $script:ReleaseBytes)
    # The game notes a non-task legacy session would have kept for this game, under their legacy name.
    $legacyNotes = Join-Path $store.Game 'DLSS5-ADDER.md'
    $notes = New-Dlss5GameNotesFixture
    $identity = Get-GameIdentity -Dir $store.Game
    $notes['game_fingerprint'] = $identity.Fingerprint
    $notes['game_name'] = $identity.FolderName
    $notes['status'] = 'ready'
    Add-Dlss5TargetDisplayFixture -Notes $notes -Key 'primary' -Role 'primary'
    Write-PluriBotNotesFileAtomically -Path $legacyNotes -Notes $notes -BeginMarker $script:GameBeginMarker -EndMarker $script:GameEndMarker -KnownOrder $GameNotesOrder
    $result = Invoke-Dlss5IsolatedLaunch -Fixture $fixture
    Assert-Dlss5True ($result.ExitCode -eq 4 -and $result.StandardError.Contains('Rename DLSS5-ADDER.md to DLSS5-Bot.md in this game folder, then run DLSS5-Bot.cmd again.')) "An untracked legacy notes file did not stop the first session with the rename instruction: $(Get-Dlss5SwitchoverText $result)"
    Copy-Item -LiteralPath $legacyNotes -Destination $fixture.GameNotesPath
    $result = Invoke-Dlss5IsolatedLaunch -Fixture $fixture
    Assert-Dlss5True ($result.ExitCode -eq 4 -and $result.StandardError.Contains('Both DLSS5-ADDER.md and DLSS5-Bot.md exist in this game folder.')) "A legacy notes file beside DLSS5-Bot.md did not stop the session: $(Get-Dlss5SwitchoverText $result)"
    # Where Git tracks the notes, the instruction is a git mv.
    [void](Invoke-Dlss5Git -Repository $store.Game init)
    [void](Invoke-Dlss5Git -Repository $store.Game config user.name 'DLSS5 Tests')
    [void](Invoke-Dlss5Git -Repository $store.Game config user.email 'a.stenlund@gmail.com')
    [void](Invoke-Dlss5Git -Repository $store.Game add -- 'DLSS5-ADDER.md')
    [void](Invoke-Dlss5Git -Repository $store.Game commit -m 'test: track the notes under the legacy name')
    Remove-Item -LiteralPath $fixture.GameNotesPath -Force
    $result = Invoke-Dlss5IsolatedLaunch -Fixture $fixture
    Assert-Dlss5True ($result.ExitCode -eq 4 -and $result.StandardError.Contains('Run git mv -- DLSS5-ADDER.md DLSS5-Bot.md, commit that rename, then run DLSS5-Bot.cmd again.')) "A tracked legacy notes file did not stop the session with a git mv: $(Get-Dlss5SwitchoverText $result)"
    Remove-Item -LiteralPath (Join-Path $store.Game '.git') -Recurse -Force
    # Renamed, the notes let the session run, which finds the carried location record as this game folder's and keeps its identity.
    Move-Item -LiteralPath $legacyNotes -Destination $fixture.GameNotesPath
    $result = Invoke-Dlss5IsolatedLaunch -Fixture $fixture
    Assert-Dlss5Equal $result.ExitCode 0 "The renamed copy's session did not run: $(Get-Dlss5SwitchoverText $result)"
    $after = Read-PluriBotNotesFile -Path (Join-Path $location 'LOCATION.md') -BeginMarker $LocationBeginMarker -EndMarker $LocationEndMarker
    foreach ($key in @('location_path', 'folder_token', 'game_fingerprint', 'game_name', 'steam_appid')) { Assert-Dlss5Equal ([string]$after[$key]) ([string]$carried[$key]) "The session changed the carried location record's $key." }
    Assert-Dlss5Equal ([string]$after['session_status']) 'agent_session_ended' 'The session did not record its end in the carried location record.'
}

Invoke-Dlss5Case 'switchover refuses while a legacy lock or guard is held or cannot be told, over content it did not move and over a marker in a real run, and resumes a stopped move' {
    $store = New-Dlss5SwitchoverStore 'refusals'
    $release = New-Dlss5SwitchoverRelease -Store $store -Bytes $script:ReleaseBytes
    $refused = {
        param([string]$Label, [string]$Text, [switch]$Real)
        $before = Get-Dlss5SwitchoverListing $store.LocalAppData
        $result = Invoke-Dlss5Switchover -Store $store -Release $release -Real:$Real
        Assert-Dlss5True ($result.ExitCode -ne 0 -and (Get-Dlss5SwitchoverText $result).Contains($Text)) "$Label did not stop the switchover with its reason: $(Get-Dlss5SwitchoverText $result)"
        Assert-Dlss5Equal (Get-Dlss5SwitchoverListing $store.LocalAppData) $before "$Label let the switchover change the stores."
    }
    # A real run refuses the test-store marker before it writes anything; a rehearsal refuses a store without it.
    & $refused 'The test-store marker in a real run' 'holds the test-store marker' -Real
    $marker = Join-Path $store.New 'test-store.marker'
    Move-Item -LiteralPath $marker -Destination (Join-Path $store.Root 'marker.aside')
    & $refused 'A rehearsal without the marker' 'carries no test-store marker'
    Move-Item -LiteralPath (Join-Path $store.Root 'marker.aside') -Destination $marker
    # The old folder's bootstrap lock, held as a legacy launch holds it, stops the first step.
    $lockPath = Join-Path $store.Old '.bootstrap.lock'
    $lock = [IO.FileStream]::new($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try { & $refused 'The held old bootstrap lock' "The old folder's bootstrap lock" }
    finally { $lock.Dispose() }
    $trust = Invoke-Dlss5Switchover -Store $store -Release $release -StopAfter 'legacy-trust'
    Assert-Dlss5Equal $trust.ExitCode 0 "The first two steps failed: $(Get-Dlss5SwitchoverText $trust)"
    # The guard of the game folder the location record names, held by the legacy engine's own guard code, stops the move.
    $ready = Join-Path $store.Root 'hold.ready'
    $releaseFile = Join-Path $store.Root 'hold.release'
    $info = [Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($argument in @('-NoProfile', '-File', $script:LegacyHelper, '-Package', $store.Copy, '-Mode', 'hold', '-ReadyPath', $ready, '-ReleasePath', $releaseFile)) { $info.ArgumentList.Add($argument) }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.Environment['LOCALAPPDATA'] = $store.LocalAppData
    $holder = [Diagnostics.Process]::Start($info)
    try {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $ready) -and -not $holder.HasExited -and $timer.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 100 }
        Assert-Dlss5True (Test-Path -LiteralPath $ready) 'The legacy guard holder did not take the guard.'
        & $refused 'A held legacy guard' "A legacy DLSS 5 ADDER operation is running for $($store.Game)"
    }
    finally {
        [IO.File]::WriteAllText($releaseFile, '')
        if (-not $holder.WaitForExit(60000)) { $holder.Kill($true) }
        $holder.Dispose()
    }
    # A location record that names neither an existing folder nor a guard token cannot be told free.
    $ghost = Join-Path $store.Old 'engine\locations\ghost-0000000000000000'
    $null = New-Item -ItemType Directory -Force $ghost
    [IO.File]::WriteAllText((Join-Path $ghost 'LOCATION.md'), "### === DLSS5_LOCATION_BEGIN ===`r`n### schema_version: 1`r`n### location_path: $(Join-Path $store.Root 'gone')`r`n### folder_token: `r`n### === DLSS5_LOCATION_END ===`r`n", [Text.UTF8Encoding]::new($false))
    & $refused 'A location record that cannot be told' 'names neither an existing game folder nor a guard token'
    Remove-Item -LiteralPath $ghost -Recurse -Force
    # Content in the new folder that the move did not put there, as a dev build run against the real store leaves, stops the move, and so
    # does an entry in the old folder the switchover neither moves nor keeps.
    $null = New-Item -ItemType Directory -Force (Join-Path $store.New 'guards')
    & $refused 'Foreign content in the new folder' 'already holds guards'
    Remove-Item -LiteralPath (Join-Path $store.New 'guards') -Recurse -Force
    $null = New-Item -ItemType Directory -Force (Join-Path $store.Old 'unclassified')
    & $refused 'An unknown entry in the old folder' 'holds unclassified, which the switchover neither moves nor keeps'
    Remove-Item -LiteralPath (Join-Path $store.Old 'unclassified') -Recurse -Force
    # A move stopped after its first item resumes from the journal and completes.
    $partial = Invoke-Dlss5Switchover -Store $store -Release $release -StopAfter 'move-item'
    Assert-Dlss5Equal $partial.ExitCode 0 "The move did not stop after its first item: $(Get-Dlss5SwitchoverText $partial)"
    $journal = Get-Content -LiteralPath (Join-Path $store.Old 'switchover.json') -Raw | ConvertFrom-Json
    $movedSoFar = @($journal.items | Where-Object { Test-Path -LiteralPath (Join-Path $store.New $_) })
    Assert-Dlss5Equal $movedSoFar.Count 1 'The stopped move did not move exactly one item.'
    $resumed = Invoke-Dlss5Switchover -Store $store -Release $release
    Assert-Dlss5Equal $resumed.ExitCode 0 "The resumed switchover did not complete: $(Get-Dlss5SwitchoverText $resumed)"
    foreach ($item in @($journal.items)) { Assert-Dlss5True (Test-Path -LiteralPath (Join-Path $store.New $item)) "The resumed move left $item behind." }
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.New 'DLSS5-Bot.cmd'))) -Right $script:ReleaseBytes) 'The resumed switchover did not install the release.'
}

Invoke-Dlss5Case 'switchover with a successor places it over legacy v67 after a failed readback, and over a failed live check keeps the blocking copy' {
    $failedRelease = [ordered]@{ tag = ('v' + $script:ReleasePair); sha256 = $script:ReleaseIdentity.Sha256 }
    $successorBytes = New-Dlss5ProjectVariantBytes @{ mission_version = ($script:ReleaseIdentity.MissionVersion + 1) }
    # After a failed readback the switchover never began: the old slot holds legacy v67 and the new slot is empty.
    $store = New-Dlss5SwitchoverStore 'successor-readback' -NoSession
    $successor = New-Dlss5SwitchoverRelease -Store $store -Bytes $successorBytes -Name 'successor' -Fields @{ last_published = $failedRelease; failed_predecessors = @([ordered]@{ tag = $failedRelease.tag; sha256 = $failedRelease.sha256; failed = 'readback' }) }
    $result = Invoke-Dlss5Switchover -Store $store -Release $successor
    Assert-Dlss5True ($result.ExitCode -eq 0 -and $result.StandardOutput.Contains('blocking copy placed')) "The successor's switchover over legacy v67 failed: $(Get-Dlss5SwitchoverText $result)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.Old 'DLSS5-ADDER.cmd'))) -Right $successorBytes) 'The successor did not replace legacy v67 in the old slot.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.New 'DLSS5-Bot.cmd'))) -Right $successorBytes) 'The successor is not installed in the empty new slot.'
    # After a failed live check the switchover ran to its end with the failed release, which stays installed and keeps legacy trust aside;
    # the successor keeps its blocking copy and installs over it.
    $store = New-Dlss5SwitchoverStore 'successor-live-check' -NoSession
    $first = New-Dlss5SwitchoverRelease -Store $store -Bytes $script:ReleaseBytes
    Write-Dlss5RecordedRelease -Folder $first.Responses -Package $script:ReleaseBytes -Checksum ('0' * 64)
    $result = Invoke-Dlss5Switchover -Store $store -Release $first
    $text = ConvertTo-Dlss5UnwrappedText (Get-Dlss5SwitchoverText $result)
    Assert-Dlss5True ($result.ExitCode -ne 0 -and $text.Contains('does not match its checksum asset') -and $text.Contains("The live check of $($first.Tag) failed: stop the release")) "The checksum mismatch did not stop the switchover: $text"
    Assert-Dlss5Equal @(Get-Dlss5LegacyTrustLines -Path $store.Old).Count 0 'Legacy trust returned after the failed live check.'
    $successor = New-Dlss5SwitchoverRelease -Store $store -Bytes $successorBytes -Name 'successor' -Fields @{ last_published = $failedRelease; canonical_before = $failedRelease; failed_predecessors = @([ordered]@{ tag = $failedRelease.tag; sha256 = $failedRelease.sha256; failed = 'live-check' }) }
    $result = Invoke-Dlss5Switchover -Store $store -Release $successor
    Assert-Dlss5True ($result.ExitCode -eq 0 -and $result.StandardOutput.Contains('blocking copy kept') -and $result.StandardOutput.Contains('live check pass')) "The successor's switchover after the failed live check failed: $(Get-Dlss5SwitchoverText $result)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.Old 'DLSS5-ADDER.cmd'))) -Right $script:ReleaseBytes) 'The successor replaced the earlier blocking copy.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store.New 'DLSS5-Bot.cmd'))) -Right $successorBytes) 'The successor did not install over the release whose live check failed.'
}
