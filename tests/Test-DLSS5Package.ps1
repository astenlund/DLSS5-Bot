# Loaded by the release suite after importing the candidate library: the package cases, which cover the package format and its identity,
# engine admission and trust, the what's-changed box and the displayed pair, updates and their plans, launches, headless items and stages,
# and the build and pin tools.
if ($null -eq (Get-Command Get-PluriBotMissionTemplate -ErrorAction SilentlyContinue)) {
    $script:Failures.Add('FAIL package cases: the updater under test has no package support')
    return
}
$script:PackageNewline = [string][char]13 + [char]10
$script:PackageUtf8 = [Text.UTF8Encoding]::new($false, $true)

function Get-Dlss5PackageLines {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes)

    return ,[Collections.Generic.List[string]]::new([string[]]$script:PackageUtf8.GetString($Bytes).Split($script:PackageNewline, [StringSplitOptions]::None))
}

function ConvertTo-Dlss5PackageBytes {
    param([Parameter(Mandatory=$true)][AllowEmptyString()][Collections.Generic.List[string]]$Lines)

    return ,$script:PackageUtf8.GetBytes([string]::Join($script:PackageNewline, $Lines))
}

function New-Dlss5StateLines {
    param([bool]$Armed = $false, [bool]$MissionEdited = $false, $ReplacedMissionHash = $null, $Update = $null, $OwnRelease = $null, $ReleaseMissionHash = $null, $KeptRelease = $null)

    return ConvertTo-PluriBotStateBody ([pscustomobject]@{ Empty = $false; Armed = $Armed; MissionEdited = $MissionEdited; ReplacedMissionHash = $ReplacedMissionHash; OwnRelease = $OwnRelease; ReleaseMissionHash = $ReleaseMissionHash; KeptRelease = $KeptRelease; Update = $Update })
}

function New-Dlss5PackageVariant {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes, [Collections.IDictionary]$Files = $null, [AllowNull()][string[]]$State = $null)

    $bodies = [ordered]@{}
    if ($null -ne $Files) {
        $current = (Get-PluriBotBootstrapIdentity -Bytes $Bytes).MissionFiles
        $merged = [ordered]@{}
        foreach ($name in $current.Keys) { $merged[$name] = $current[$name] }
        foreach ($name in $Files.Keys) { if ($null -eq $Files[$name]) { $merged.Remove($name) } else { $merged[$name] = [byte[]]$Files[$name] } }
        $bodies['MISSION'] = ConvertTo-PluriBotMissionBody $merged
    }
    if ($null -ne $State) { $bodies['STATE'] = $State }

    return ,(Set-PluriBotPackageSections -Bytes $Bytes -Bodies $bodies)
}

function New-Dlss5TrustFixture {
    param([hashtable]$Whole = @{}, [hashtable]$Engine = @{}, [hashtable]$History = $null, $Notes = $null, [hashtable]$Local = @{})

    # Engine-file trust records. A release record's key is a pair, or an engine version that stands for that version with the candidate's
    # mission version. Without -History, each engine record joins the DLSS mission's history, as a verified DLSS copy's admission adds it.
    # -Local maps a local engine's hash to its engine version, as its adoption records it.
    if ($null -eq $Notes) {
        $Notes = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $Notes['schema_version'] = '1'
    }
    foreach ($key in $Whole.Keys) {
        $pair = if ([string]$key -match '-') { [string]$key } else { [string]$key + '-' + [string]$script:CandidateIdentity.MissionVersion }
        $Notes["release_trust.$pair"] = $Whole[$key]
    }
    foreach ($version in $Engine.Keys) { $Notes["engine_trust.$version"] = $Engine[$version] }
    foreach ($hash in $Local.Keys) { $Notes["local_engine.$hash"] = [string]$Local[$hash] }
    if ($null -eq $History) { $History = $(if ($Engine.Count -gt 0) { @{ 'dlss5' = @($Engine.Keys) } } else { @{} }) }
    foreach ($mission in $History.Keys) {
        $versions = @($History[$mission])
        if ($Notes.Contains("mission_engines.$mission")) { $versions += @(([string]$Notes["mission_engines.$mission"]).Split(',')) }
        $Notes["mission_engines.$mission"] = [string]::Join(',', @($versions | ForEach-Object { [int]$_ } | Sort-Object -Unique))
    }

    return [pscustomobject]@{ Notes = $Notes; Trust = Get-PluriBotTrustMap $Notes }
}

function New-Dlss5LegacyMachineNotes {
    # Machine notes as a legacy engine left them, holding a legacy trust record a v1 engine neither reads nor changes.
    $notes = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $notes['schema_version'] = '1'
    $notes['bootstrap_highest_version_seen'] = '52'
    $notes['bootstrap_checksum.52'] = 'a' * 64

    return $notes
}

function Write-Dlss5MachineTrustFixture {
    param([Parameter(Mandatory=$true)][string]$MachineDirectory, [hashtable]$Whole = @{}, [hashtable]$Engine = @{}, [hashtable]$History = $null, [hashtable]$Local = @{})

    # Adds the records to the store's engine file, keeping what it already holds, in a store that carries the test-store marker.
    New-Item -ItemType Directory -Force (Join-Path $MachineDirectory 'engine') | Out-Null
    [IO.File]::WriteAllText((Join-Path $MachineDirectory 'test-store.marker'), "isolated test store`r`n", [Text.ASCIIEncoding]::new())
    $path = Join-Path $MachineDirectory 'engine\ENGINE.md'
    $existing = if (Test-Path -LiteralPath $path) { Read-PluriBotNotesFile -Path $path -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker } else { $null }
    $fixture = New-Dlss5TrustFixture -Whole $Whole -Engine $Engine -History $History -Notes $existing -Local $Local
    $text = ConvertTo-PluriBotNotesDocument -Notes $fixture.Notes -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker -KnownOrder $EngineFileOrder
    [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
}

function Get-Dlss5LaunchStatus {
    param([Parameter(Mandatory=$true)]$Fixture, [hashtable]$Environment = @{})

    $process = Invoke-Dlss5IsolatedLaunch -Fixture $Fixture -Arguments @('--internal-status') -Environment $Environment
    Assert-Dlss5Equal $process.ExitCode 0 "Status launch failed: $($process.StandardError) $($process.StandardOutput)"
    $line = @($process.StandardOutput.Split([char[]]@([char]13, [char]10), [StringSplitOptions]::RemoveEmptyEntries) | Where-Object { $_.StartsWith('{', [StringComparison]::Ordinal) })[-1]

    return $line | ConvertFrom-Json
}

function New-Dlss5SubstitutedConsole {
    param([object[]]$Keys)

    # Each entry is a key name or a single character, optionally with the milliseconds that pass before it arrives.
    $queue = [Collections.Generic.List[object]]::new()
    foreach ($entry in $Keys) {
        if ($entry -is [hashtable]) { $queue.Add([pscustomobject]@{ Key = $entry.Key; Char = [char]$entry.Char; Delay = $entry.Delay }); continue }
        $text = [string]$entry
        if ($text.Length -eq 1) { $queue.Add([pscustomobject]@{ Key = [string][char]::ToUpperInvariant($text[0]); Char = $text[0]; Delay = 1000 }) }
        else { $queue.Add([pscustomobject]@{ Key = $text; Char = [char]0; Delay = 1000 }) }
    }

    return [pscustomobject]@{ Queue = $queue; Output = [Collections.Generic.List[string]]::new() }
}

function Add-Dlss5PastedText {
    param([Parameter(Mandatory=$true)][AllowEmptyCollection()][object[]]$Keys, [Parameter(Mandatory=$true)][string]$Text, [int]$Gap = 0, [int]$ChunkSize = 0)

    $list = [Collections.Generic.List[object]]::new()
    foreach ($key in $Keys) { $list.Add($key) }
    for ($index = 0; $index -lt $Text.Length; $index++) {
        $delay = if ($index -eq 0) { 1000 } elseif ($ChunkSize -gt 0 -and $index % $ChunkSize -eq 0) { $Gap } else { 0 }
        $list.Add(@{ Key = 'Paste'; Char = $Text[$index]; Delay = $delay })
    }

    return ,$list.ToArray()
}

$script:CandidateBytes = [IO.File]::ReadAllBytes($UpdaterPath)
$script:CandidateIdentity = Get-PluriBotBootstrapIdentity -Bytes $script:CandidateBytes -Strict
# Versions are relative to the package under test: a later version is the next one.
$script:CandidateVersion = $script:CandidateIdentity.Version
$script:LaterVersion = $script:CandidateVersion + 1
# The legacy packages the suite keeps as fixtures, which the engine refuses rather than reads.
$script:LegacyFixtures = [ordered]@{ '22' = 'fixtures\DLSS5-ADDER.v22.cmd'; '49' = 'fixtures\DLSS5-ADDER.v49.cmd'; '67' = 'fixtures\DLSS5-ADDER.v67.cmd' }

Invoke-Dlss5Case 'package release file is a sectioned dlss5 package in published form' {
    $identity = $script:CandidateIdentity
    Assert-Dlss5Equal $identity.MissionId 'dlss5' 'The candidate mission is not dlss5.'
    Assert-Dlss5True $identity.State.Empty 'The candidate does not ship with an empty state section.'
    Assert-Dlss5Equal $identity.PublishedSha256 $identity.Sha256 'The candidate is not its own published form.'
    Assert-Dlss5True $identity.Project.Rerun 'The DLSS mission is not rerunnable.'
    foreach ($name in @('MISSION.md', 'PROJECT.json', 'INSTRUCTIONS.cleanup-boundary.md', 'INSTRUCTIONS.settings-optimization.md', 'INSTRUCTIONS.local-runtime-build.md', 'INSTRUCTIONS.bootstrap-changes.md')) {
        Assert-Dlss5True $identity.MissionFiles.Contains($name) "The DLSS mission lacks $name."
    }
}

function Set-Dlss5PackageLinesVersion {
    param([Parameter(Mandatory=$true)][AllowEmptyString()][Collections.Generic.List[string]]$Lines, [Parameter(Mandatory=$true)][int]$Version)

    for ($index = 0; $index -lt $Lines.Count; $index++) {
        if ($Lines[$index] -ceq ('rem PLURI_BOT_' + 'ENGINE_VERSION=' + $script:CandidateVersion)) { $Lines[$index] = 'rem PLURI_BOT_' + 'ENGINE_VERSION=' + $Version }
        if ($Lines[$index] -ceq ('$script:PluriBotEngineVersion = ' + $script:CandidateVersion)) { $Lines[$index] = '$script:PluriBotEngineVersion = ' + $Version }
    }
}

# The package with its build mark removed, as a release build has none, or replaced by the given mark.
function ConvertTo-Dlss5UnmarkedBytes {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes, [AllowNull()][string]$Mark = $null)

    $lines = Get-Dlss5PackageLines $Bytes
    $prefix = 'rem PLURI_BOT_' + 'BUILD='
    $present = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith($prefix, [StringComparison]::Ordinal) })
    if ($present -ge 0) { $lines.RemoveAt($present) }
    if (-not [string]::IsNullOrEmpty($Mark)) {
        $declaration = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith('rem PLURI_BOT_' + 'ENGINE_VERSION=', [StringComparison]::Ordinal) })
        $lines.Insert($declaration + 1, $prefix + $Mark)
    }

    return ConvertTo-Dlss5PackageBytes $lines
}

# The suite runs against a dev build while a release is prepared and against the release-kind candidate in the full checks, so a case
# that needs a marked build takes this copy of the candidate with the dev mark, and a displayed pair primes the engine only when the
# candidate itself carries a mark.
$script:CandidateDevBytes = ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes 'dev'
$script:CandidateEngineShown = [string]$script:CandidateVersion + $(if ([string]::IsNullOrEmpty($script:CandidateIdentity.Mark)) { '' } else { "'" })

function New-Dlss5ProjectVariantBytes {
    param([Parameter(Mandatory=$true)][hashtable]$Fields, [byte[]]$Bytes = $script:CandidateBytes)

    # The package, the candidate by default, with fields of its PROJECT.json set, or removed where the value is null, unmarked, as a
    # release would carry it.
    $source = Get-PluriBotBootstrapIdentity -Bytes $Bytes
    $project = $script:PackageUtf8.GetString($source.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    foreach ($name in $Fields.Keys) { if ($null -eq $Fields[$name]) { $project.Remove($name) } else { $project[$name] = $Fields[$name] } }
    $bytes = New-Dlss5PackageVariant -Bytes $Bytes -Files ([ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline) })

    return ConvertTo-Dlss5UnmarkedBytes $bytes
}

# The candidate with the given build mark, or with none for $null.
function New-Dlss5MarkedBytes {
    param([AllowNull()]$Mark)

    return ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes $Mark
}

# A local build of the package with a changed engine, in published form: its STATE emptied, the given mark set (the local mark unless
# stated, none for $null), and a comment line added to the payload, which changes the engine hash and nothing the engine runs.
function New-Dlss5LocalEngineBytes {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes, [AllowNull()][string]$Mark = 'local', [string]$Change = 'a local engine change')

    $lines = Get-Dlss5PackageLines (ConvertTo-Dlss5UnmarkedBytes (Set-PluriBotPackageSections -Bytes $Bytes -Bodies ([ordered]@{ STATE = [string[]]@() })) $Mark)
    $lines.Insert($lines.IndexOf('### === POWERSHELL_PAYLOAD_' + 'END ==='), '# ' + $Change)

    return ConvertTo-Dlss5PackageBytes $lines
}

# The candidate declared as another version, with nothing else changed.
function New-Dlss5VersionBytes {
    param([Parameter(Mandatory=$true)][int]$Version)

    $lines = Get-Dlss5PackageLines $script:CandidateBytes
    Set-Dlss5PackageLinesVersion $lines $Version

    return ConvertTo-Dlss5PackageBytes $lines
}

# The candidate declared as the next version, with an extra unknown section as a later version might carry.
function New-Dlss5LaterVersionBytes {
    $lines = Get-Dlss5PackageLines $script:CandidateBytes
    Set-Dlss5PackageLinesVersion $lines $script:LaterVersion
    $payloadBegin = $lines.IndexOf('### === POWERSHELL_PAYLOAD_' + 'BEGIN ===')
    $lines.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), ('### === DLSS5_SECTION_' + 'CARGO_END ===')))

    return ConvertTo-Dlss5PackageBytes $lines
}

# The candidate's engine carrying a small plain mission that is not rerunnable, without the DLSS instruction files.
function New-Dlss5PlainPackageBytes {
    $files = [ordered]@{
        'MISSION.md' = $script:PackageUtf8.GetBytes(('@@template', 'Hello from {{package_dir}}.', '{{part:task_instructions}}', '{{part:startup_instructions}}{{part:request}}', '@@mode default', '@@part task_instructions', 'Greet.', '@@part startup_instructions', 'Start.', '@@mode task', '@@part task_instructions', 'Do the task.', '@@part startup_instructions', 'Start.', '@@part request', '', 'USER REQUEST', '{{task_text}}', '') -join $script:PackageNewline)
        'PROJECT.json' = $script:PackageUtf8.GetBytes('{"mission_id":"hello-world","rerun":false}' + $script:PackageNewline)
    }
    foreach ($name in @($script:CandidateIdentity.MissionFiles.Keys | Where-Object { $_ -like 'INSTRUCTIONS.*' })) { $files[$name] = $null }

    return ,(New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $files)
}

# A trusted stage under the machine directory: the staged file, its metadata, and its whole-file release record in the engine file.
function Write-Dlss5StageFixture {
    param([Parameter(Mandatory=$true)][string]$MachineDirectory, [Parameter(Mandatory=$true)][byte[]]$Bytes, [switch]$Untrusted, [int]$LegacyVersion = 0)

    # A legacy file does not parse, so its version comes from the caller and its hash from its bytes.
    $identity = if ($LegacyVersion -gt 0) { [pscustomobject]@{ Version = $LegacyVersion; Sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Bytes)) } } else { Get-PluriBotBootstrapIdentity -Bytes $Bytes }
    $updates = Join-Path $MachineDirectory 'updates'
    New-Item -ItemType Directory -Force $updates | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $updates 'DLSS5-Bot.staged.cmd'), $Bytes)
    # A file without a pair is recorded under the pair its version would have with the first mission version, as nothing stages it.
    $pair = if ($LegacyVersion -gt 0 -or $null -eq (Get-PluriBotPairKey $identity)) { [string]$identity.Version + '-1' } else { Get-PluriBotPairKey $identity }
    $metadata = [ordered]@{ schema_version = 2; state = 'staged'; release = $pair; tag = 'v' + $pair; sha256 = $identity.Sha256; repository = $script:PluriBotReleaseRepository; file_name = 'DLSS5-Bot.cmd'; fetched_at = (Get-PluriBotUtcStamp) }
    [IO.File]::WriteAllText((Join-Path $updates 'stage.json'), ($metadata | ConvertTo-Json -Compress) + "`r`n", [Text.UTF8Encoding]::new($false))
    if ($Untrusted) { return $identity }
    # A legacy file, another mission's package or one without a mission version has no pair, so it gets no release record.
    if ($LegacyVersion -gt 0 -or $null -eq (Get-PluriBotPairKey $identity)) { return $identity }
    Write-Dlss5MachineTrustFixture -MachineDirectory $MachineDirectory -Whole @{ ([string]$identity.Version + '-' + [string]$identity.MissionVersion) = $identity.Sha256 } -History @{}

    return $identity
}

Invoke-Dlss5Case 'package legacy packages are refused as legacy in both readings' {
    foreach ($version in $script:LegacyFixtures.Keys) {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot $script:LegacyFixtures[$version]))
        foreach ($strict in @($false, $true)) {
            $message = $null
            try { $null = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict:$strict }
            catch [FormatException] { $message = $_.Exception.Message }
            Assert-Dlss5Equal $message $script:PluriBotLegacyPackageMessage "Legacy v$version was not refused as a legacy package (strict: $strict)."
        }
        # A legacy copy an editor or a checkout converted is still named as a legacy package, not as a damaged file.
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        $crlf = [string][char]13 + [char]10
        $converted = [ordered]@{
            'LF line endings' = [Text.Encoding]::UTF8.GetBytes($text.Replace($crlf, [string][char]10))
            'bare CR line endings' = [Text.Encoding]::UTF8.GetBytes($text.Replace($crlf, [string][char]13))
            'a byte-order mark' = [byte[]](@([byte]239, [byte]187, [byte]191) + $bytes)
        }
        foreach ($form in $converted.Keys) {
            $message = $null
            try { $null = Get-PluriBotBootstrapIdentity -Bytes ([byte[]]$converted[$form]) }
            catch [FormatException] { $message = $_.Exception.Message }
            Assert-Dlss5Equal $message $script:PluriBotLegacyPackageMessage "Legacy v$version with $form was not refused as a legacy package."
        }
    }
}

Invoke-Dlss5Case 'package declarations and the build mark follow their grammar' {
    $lines = Get-Dlss5PackageLines $script:CandidateBytes
    $declaration = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith('rem PLURI_BOT_' + 'ENGINE_VERSION=', [StringComparison]::Ordinal) })
    $mark = 'rem PLURI_BOT_' + 'BUILD='
    $present = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith($mark, [StringComparison]::Ordinal) })
    if ($present -ge 0) { $lines.RemoveAt($present) }
    $unmarked = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5PackageBytes $lines) -Strict
    Assert-Dlss5True ($null -eq $unmarked.Mark) 'An unmarked package reports a mark.'
    foreach ($kind in @('dev', 'local')) {
        $copy = [Collections.Generic.List[string]]::new([string[]]$lines)
        $copy.Insert($declaration + 1, $mark + $kind)
        $marked = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5PackageBytes $copy) -Strict
        Assert-Dlss5Equal $marked.Mark $kind "The $kind mark was not read."
        Assert-Dlss5Equal $marked.EngineSha256 $unmarked.EngineSha256 "The $kind mark changed the engine hash."
        Assert-Dlss5True ($marked.PublishedSha256 -cne $unmarked.PublishedSha256 -and $marked.Sha256 -ceq $marked.PublishedSha256) "The $kind mark is not part of the published form."
    }
    # Each case is (edit, the refusal it must give).
    $cases = [ordered]@{
        'a mark with an unknown value' = @({ param($l) $l.Insert($declaration + 1, $mark + 'release') }, 'The build mark is invalid or misplaced.')
        'a mark away from the declaration' = @({ param($l) $l.Insert($declaration + 2, $mark + 'dev') }, 'The build mark is invalid or misplaced.')
        'two marks' = @({ param($l) $l.InsertRange($declaration + 1, [string[]]@(($mark + 'dev'), ($mark + 'local'))) }, 'A package carries at most one build mark.')
        'a second batch declaration' = @({ param($l) $l.Insert($declaration + 1, $l[$declaration]) }, 'Invalid batch version declaration.')
        'disagreeing declarations' = @({ param($l) $l[$declaration] = 'rem PLURI_BOT_' + 'ENGINE_VERSION=' + ($script:CandidateVersion + 1) }, 'Invalid payload version declaration.')
        'a version with a leading zero' = @({ param($l) $l[$declaration] = 'rem PLURI_BOT_' + 'ENGINE_VERSION=0' + $script:CandidateVersion }, 'Invalid batch version declaration.')
        'an added legacy declaration' = @({ param($l) $l.Insert($declaration + 1, 'rem DLSS5_' + 'BOOTSTRAP_VERSION=67') }, $script:PluriBotLegacyPackageMessage)
    }
    foreach ($name in $cases.Keys) {
        $copy = [Collections.Generic.List[string]]::new([string[]]$lines)
        & $cases[$name][0] $copy
        $message = $null
        try { $null = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5PackageBytes $copy) }
        catch [FormatException] { $message = $_.Exception.Message }
        Assert-Dlss5Equal $message $cases[$name][1] "The framing reading did not refuse $name for its reason."
    }
}

Invoke-Dlss5Case 'package engine form runs only assembly and matches the engine hash' {
    $form = ConvertTo-PluriBotEngineFormBytes $script:CandidateBytes
    $identity = Get-PluriBotBootstrapIdentity -Bytes $form -EngineForm
    Assert-Dlss5Equal $identity.Sha256 $script:CandidateIdentity.EngineSha256 'The engine form does not hash to the package''s engine hash.'
    Assert-Dlss5True ($identity.EngineForm -and $null -eq $identity.Mark) 'The engine form did not read as an unmarked engine form.'
    $message = $null
    try { $null = Get-PluriBotBootstrapIdentity -Bytes $form }
    catch [FormatException] { $message = $_.Exception.Message }
    Assert-Dlss5Equal $message $script:PluriBotEngineFormMessage 'The engine form was not refused as a package.'
    Assert-Dlss5Throws { $null = Get-PluriBotBootstrapIdentity -Bytes $script:CandidateBytes -EngineForm } ([FormatException]) 'A package read as an engine form.'
}

Invoke-Dlss5Case 'package engine form written by a package assembles each kind and refuses every other mode' {
    $root = Join-Path $script:ScratchRoot 'package-engine-assembly'
    $mission = Join-Path $root 'mission'
    New-Item -ItemType Directory -Force $mission, (Join-Path $root 'localappdata') | Out-Null
    foreach ($name in $script:CandidateIdentity.MissionFiles.Keys) { [IO.File]::WriteAllBytes((Join-Path $mission $name), [byte[]]$script:CandidateIdentity.MissionFiles[$name]) }
    $environment = @{ LOCALAPPDATA = (Join-Path $root 'localappdata') }
    $run = { param($Path, [string[]]$Arguments) Invoke-Dlss5ProcessWithInput -FilePath 'cmd.exe' -Arguments (@('/d', '/c', $Path) + $Arguments) -InputLines @() -WorkingDirectory $root -Environment $environment }
    # A release package and a local-marked one each write the same engine form, whose SHA-256 is their engine hash.
    $forms = @{}
    foreach ($source in @('release', 'local')) {
        $package = Join-Path $root "$source-source.cmd"
        [IO.File]::WriteAllBytes($package, (New-Dlss5MarkedBytes $(if ($source -ceq 'local') { 'local' } else { $null })))
        $forms[$source] = Join-Path $root "engine-from-$source.cmd"
        $result = & $run $package @('--internal-write-engine', $forms[$source])
        Assert-Dlss5Equal $result.ExitCode 0 "The $source package did not write its engine form: $($result.StandardError)"
        Assert-Dlss5Equal ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($forms[$source])))) $script:CandidateIdentity.EngineSha256 "The engine form the $source package wrote does not hash to its engine hash."
    }
    foreach ($kind in @('release', 'dev', 'local')) {
        $output = Join-Path $root "$kind.cmd"
        $result = & $run $forms['local'] @('--internal-assemble', $mission, $kind, $output)
        Assert-Dlss5Equal $result.ExitCode 0 "The engine form did not assemble the $kind kind: $($result.StandardError)"
        $bytes = [IO.File]::ReadAllBytes($output)
        $expected = New-Dlss5MarkedBytes $(if ($kind -ceq 'release') { $null } else { $kind })
        Assert-Dlss5True (Test-PluriBotByteEquality -Left $bytes -Right $expected) "The $kind assembly is not the candidate with that kind's mark."
        $identity = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
        Assert-Dlss5True ($identity.EngineSha256 -ceq $script:CandidateIdentity.EngineSha256 -and $identity.Sha256 -ceq $identity.PublishedSha256 -and $identity.State.Empty) "The $kind assembly is not a published package of this engine."
    }
    $before = [IO.File]::ReadAllBytes((Join-Path $root 'release.cmd'))
    $existing = & $run $forms['release'] @('--internal-assemble', $mission, 'release', (Join-Path $root 'release.cmd'))
    Assert-Dlss5True ($existing.ExitCode -ne 0 -and $existing.StandardError.Contains('already exists') -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $root 'release.cmd'))) -Right $before)) "Assembly over an existing output was not refused, or changed it: $($existing.StandardError)"
    $otherModes = [ordered]@{
        'a package check' = @('--internal-check-package', (Join-Path $root 'release.cmd'))
        'a payload dump' = @('--dump-payload', (Join-Path $root 'dump'))
        'an engine form write' = @('--internal-write-engine', (Join-Path $root 'engine-again.cmd'))
        'a launch without arguments' = @()
    }
    foreach ($name in $otherModes.Keys) {
        $other = & $run $forms['release'] ([string[]]$otherModes[$name])
        Assert-Dlss5True ($other.ExitCode -eq 2 -and $other.StandardError.Contains($script:PluriBotEngineFormMessage)) "The engine form ran $($name): $($other.StandardError)"
    }
    Assert-Dlss5True (-not (Test-Path -LiteralPath (Join-Path $root 'dump')) -and -not (Test-Path -LiteralPath (Join-Path $root 'engine-again.cmd'))) 'A refused mode on the engine form wrote its output.'
    $fromPackage = & $run (Join-Path $root 'release.cmd') @('--internal-assemble', $mission, 'release', (Join-Path $root 'from-package.cmd'))
    Assert-Dlss5True ($fromPackage.ExitCode -eq 2 -and $fromPackage.StandardError.Contains('Only the engine file assembles packages') -and -not (Test-Path -LiteralPath (Join-Path $root 'from-package.cmd'))) "A package assembled: $($fromPackage.StandardError)"
    # An engine form whose line endings were converted to LF is named as such before any mode runs, so no guard or lock is taken.
    $lineFeedForm = Join-Path $root 'engine-lf.cmd'
    [IO.File]::WriteAllBytes($lineFeedForm, [Text.Encoding]::UTF8.GetBytes([Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($forms['release'])).Replace([string][char]13 + [char]10, [string][char]10)))
    foreach ($arguments in @(, @()) + @(, @('--internal-assemble', $mission, 'release', (Join-Path $root 'from-lf.cmd')))) {
        $converted = & $run $lineFeedForm ([string[]]$arguments)
        Assert-Dlss5True ($converted.ExitCode -eq 2 -and $converted.StandardError.Contains('CRLF line endings converted to LF')) "An LF engine form was not named as one ($($arguments.Count) arguments): $($converted.StandardError)"
    }
    Assert-Dlss5True (-not (Test-Path -LiteralPath (Join-Path $root 'from-lf.cmd'))) 'An LF engine form assembled.'
    # Writing the engine form and assembling read no trust, take no guard and write nothing outside their output.
    $written = @(Get-ChildItem -LiteralPath (Join-Path $root 'localappdata') -Recurse -Force | ForEach-Object { $_.FullName })
    Assert-Dlss5Equal ($written -join '|') '' 'Writing the engine form or assembling wrote under LocalAppData.'
}

Invoke-Dlss5Case 'package malformed sections are refused in both readings' {
    $lines = Get-Dlss5PackageLines $script:CandidateBytes
    $missionBegin = $lines.IndexOf('### === DLSS5_SECTION_' + 'MISSION_BEGIN ===')
    $stateBegin = $lines.IndexOf('### === DLSS5_SECTION_' + 'STATE_BEGIN ===')
    $payloadBegin = $lines.IndexOf('### === POWERSHELL_PAYLOAD_' + 'BEGIN ===')
    $cases = [ordered]@{
        'a section marker after the payload begin marker' = { param($l) $l.Insert($payloadBegin + 1, '### === DLSS5_SECTION_' + 'EXTRA_BEGIN ===') }
        'a section marker before the batch block closes' = { param($l) $l.Insert(2, '### === DLSS5_SECTION_' + 'EXTRA_BEGIN ===') }
        'a repeated STATE section' = { param($l) $l.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'STATE_BEGIN ==='), ('### === DLSS5_SECTION_' + 'STATE_END ==='))) }
        'a line outside any section in the region' = { param($l) $l.Insert($stateBegin, 'stray') }
        # The line rules are the only guard for an unknown section's body, which the framing reading otherwise accepts.
        'a body line starting with a colon' = { param($l) $l.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), ' ;:label', ('### === DLSS5_SECTION_' + 'CARGO_END ==='))) }
        'a body line holding the payload marker text' = { param($l) $l.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), 'x ### === POWERSHELL_PAYLOAD_ y', ('### === DLSS5_SECTION_' + 'CARGO_END ==='))) }
        'a body line starting with the version declaration prefix' = { param($l) $l.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), ('rem PLURI_BOT_' + 'ENGINE_VERSION and more'), ('### === DLSS5_SECTION_' + 'CARGO_END ==='))) }
        'a body line starting with the build mark prefix' = { param($l) $l.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), ('rem PLURI_BOT_' + 'BUILD and more'), ('### === DLSS5_SECTION_' + 'CARGO_END ==='))) }
        'a body line starting with the payload version prefix' = { param($l) $l.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), '$script:PluriBotEngineVersion and more', ('### === DLSS5_SECTION_' + 'CARGO_END ==='))) }
        'a mission base64 line shorter than 76 characters before the last' = { param($l) $l[$missionBegin + 2] = $l[$missionBegin + 2].Substring(0, 75) }
        'state with an unknown key' = { param($l) $l.InsertRange($stateBegin + 1, [string[]]@('state_schema: 1', 'armed: false', 'mission_edited: false', 'colour: blue')) }
        'state with keys out of order' = { param($l) $l.InsertRange($stateBegin + 1, [string[]]@('state_schema: 1', 'mission_edited: false', 'armed: false')) }
        'state with a repeated key' = { param($l) $l.InsertRange($stateBegin + 1, [string[]]@('state_schema: 1', 'armed: false', 'armed: false', 'mission_edited: false')) }
        'state with an empty value' = { param($l) $l.InsertRange($stateBegin + 1, [string[]]@('state_schema: 1', 'armed: ', 'mission_edited: false')) }
        'state not starting with its schema' = { param($l) $l.InsertRange($stateBegin + 1, [string[]]@('armed: false', 'state_schema: 1', 'mission_edited: false')) }
    }
    foreach ($name in $cases.Keys) {
        $copy = [Collections.Generic.List[string]]::new([string[]]$lines)
        & $cases[$name] $copy
        $bytes = ConvertTo-Dlss5PackageBytes $copy
        Assert-Dlss5Throws { $null = Get-PluriBotBootstrapIdentity -Bytes $bytes } ([FormatException]) "The framing reading accepted $name."
        Assert-Dlss5Throws { $null = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict } ([FormatException]) "The strict reading accepted $name."
    }
    # The declaration and mark prefixes are also refused by the file readings' own counts, so each line rule is checked directly as well.
    foreach ($line in @(' ;:label', 'x ### === POWERSHELL_PAYLOAD_ y', ('rem PLURI_BOT_' + 'ENGINE_VERSION and more'), ('rem PLURI_BOT_' + 'BUILD and more'), ('rem DLSS5_' + 'BOOTSTRAP_VERSION and more'), '$script:PluriBotEngineVersion and more', ('### === DLSS5_SECTION_' + 'X'))) {
        Assert-Dlss5True (-not (Test-PluriBotSectionLine $line)) "The section line rule accepted [$line]."
    }
    Assert-Dlss5True (Test-PluriBotSectionLine 'plain text: with a colon later') 'The section line rule refused an ordinary line.'
}

Invoke-Dlss5Case 'package mission file grammar refuses unsafe names and noncanonical layout' {
    foreach ($name in @('.hidden', 'CON.md', 'nul', 'COM0.md', 'lpt0', 'trailing.', 'Mission.md ', 'a/b.md')) { Assert-Dlss5True (-not (Test-PluriBotMissionFileName $name)) "An unsafe mission file name was accepted: [$name]" }
    foreach ($name in @('MISSION.md', 'INSTRUCTIONS.a-b.md', 'x_1.json')) { Assert-Dlss5True (Test-PluriBotMissionFileName $name) "A safe mission file name was refused: $name" }
    $caseVariants = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $caseVariants.Add('MISSION.md', [byte[]](1))
    $caseVariants.Add('mission.md', [byte[]](2))
    Assert-Dlss5Throws { ConvertTo-PluriBotMissionBody $caseVariants } ([FormatException]) 'Case-variant mission names were accepted.'
    $body = ConvertTo-PluriBotMissionBody ([ordered]@{ 'b.md' = [byte[]](1); 'a.md' = [byte[]]::new(0) })
    Assert-Dlss5Equal ($body -join '|') '@file a.md|@file b.md|AQ==' 'Mission files were not ordered ordinally, or an empty file got base64 lines.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotMissionBody @('@file b.md', 'AQ==', '@file a.md') } ([FormatException]) 'Unordered mission files were accepted.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotMissionBody @('@file a.md', 'AR==') } ([FormatException]) 'Noncanonical base64 was accepted.'
    $long = [byte[]]::new(57)
    $encoded = ConvertTo-PluriBotMissionBody ([ordered]@{ 'a.md' = $long })
    Assert-Dlss5Equal $encoded[1].Length 76 'A last base64 line of exactly 76 characters was not produced.'
    Assert-Dlss5Equal ([byte[]](ConvertFrom-PluriBotMissionBody $encoded)['a.md']).Length 57 'A 76-character last line did not round trip.'
}

Invoke-Dlss5Case 'package framing reading accepts later sections keys and files that the strict reading refuses' {
    $lines = Get-Dlss5PackageLines $script:CandidateBytes
    $payloadBegin = $lines.IndexOf('### === POWERSHELL_PAYLOAD_' + 'BEGIN ===')
    $lines.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), 'cargo-line', ('### === DLSS5_SECTION_' + 'CARGO_END ===')))
    $later = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5PackageBytes $lines)
    $withCargoEmpty = [Collections.Generic.List[string]]::new([string[]]$lines)
    $withCargoEmpty.RemoveAt($payloadBegin + 1)
    Assert-Dlss5Equal $later.EngineSha256 (Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5PackageBytes $withCargoEmpty)).EngineSha256 'An unknown section body changed the engine hash.'
    Assert-Dlss5True ($later.PublishedSha256 -cne $later.Sha256) 'An unknown section body stayed in the published form.'
    $project = [Text.Encoding]::UTF8.GetBytes('{"mission_id":"dlss5","rerun":true,"approval_mode":"manual"}' + $script:PackageNewline)
    $variant = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'PROJECT.json' = $project; 'TESTS.json' = [byte[]](123, 125) })
    $framing = Get-PluriBotBootstrapIdentity -Bytes $variant
    Assert-Dlss5Equal $framing.MissionId 'dlss5' 'The framing reading lost the mission id of a later project config.'
    Assert-Dlss5Throws { $null = Get-PluriBotBootstrapIdentity -Bytes $variant -Strict } ([FormatException]) 'The strict reading accepted an unknown project key and mission file.'
}

Invoke-Dlss5Case 'package engine and mission hashes are stable across state and change with the mission' {
    $base = $script:CandidateIdentity
    $armed = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true)) -Strict
    Assert-Dlss5Equal $armed.EngineSha256 $base.EngineSha256 'Arming changed the engine hash.'
    Assert-Dlss5Equal $armed.MissionSha256 $base.MissionSha256 'Arming changed the mission hash.'
    Assert-Dlss5Equal $armed.PublishedSha256 $base.Sha256 'The armed copy''s published form is not the release file.'
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65, 13, 10) })) -Strict
    Assert-Dlss5Equal $edited.EngineSha256 $base.EngineSha256 'A mission edit changed the engine hash.'
    Assert-Dlss5True ($edited.MissionSha256 -cne $base.MissionSha256) 'A mission edit kept the mission hash.'
    Assert-Dlss5True (-not (Test-PluriBotSameVersionConflict $base $armed)) 'Copies differing only in state conflict.'
    Assert-Dlss5True (-not (Test-PluriBotSameVersionConflict $base $edited)) 'Copies differing only in mission conflict.'
}

Invoke-Dlss5Case 'package mission hash follows its fixed serialization' {
    $files = [ordered]@{ 'b.md' = [byte[]](1, 2); 'a.md' = [byte[]](3) }
    $stream = [IO.MemoryStream]::new()
    foreach ($entry in @(@('a.md', [byte[]](3)), @('b.md', [byte[]](1, 2)))) {
        $name = [Text.Encoding]::UTF8.GetBytes($entry[0])
        $stream.Write([byte[]](0, 0, 0, $name.Length), 0, 4)
        $stream.Write($name, 0, $name.Length)
        $stream.Write([byte[]](0, 0, 0, 0, 0, 0, 0, $entry[1].Length), 0, 8)
        $stream.Write($entry[1], 0, $entry[1].Length)
    }
    Assert-Dlss5Equal (Get-PluriBotMissionHash $files) ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($stream.ToArray()))) 'The mission hash serialization changed.'
}

Invoke-Dlss5Case 'package state schema round trips and an empty body reads as never written' {
    $empty = ConvertFrom-PluriBotStateBody @()
    Assert-Dlss5True ($empty.Empty -and -not $empty.Armed -and -not $empty.MissionEdited -and $null -eq $empty.Update) 'An empty state body did not read as never written.'
    $update = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('a' * 64); ReplacedEdit = $true; BackupSha256 = ('c' * 64) }
    $lines = New-Dlss5StateLines -Armed $false -MissionEdited $true -ReplacedMissionHash ('b' * 64) -Update $update
    Assert-Dlss5Equal ($lines -join '|') ('state_schema: 1|armed: false|mission_edited: true|replaced_mission_hash: ' + ('b' * 64) + '|update_from_version: ' + $script:CandidateVersion + '|update_from_sha256: ' + ('a' * 64) + '|update_replaced_edit: true|update_backup_sha256: ' + ('c' * 64)) 'State lines changed shape.'
    $read = ConvertFrom-PluriBotStateBody $lines
    Assert-Dlss5True ((-not $read.Empty) -and $read.MissionEdited -and $read.Update.FromVersion -eq $script:CandidateVersion -and $null -eq $read.Update.FromMissionHash -and $read.Update.ReplacedEdit -and $read.Update.BackupSha256 -ceq ('c' * 64)) 'State did not round trip.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotStateBody @($lines | Where-Object { -not $_.StartsWith('update_backup_sha256') }) } ([FormatException]) 'A replaced edit without its backup hash was accepted.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotStateBody @(($lines | Select-Object -SkipLast 2) + 'update_replaced_edit: false' + $lines[-1]) } ([FormatException]) 'A backup hash without a replaced edit was accepted.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotStateBody @('state_schema: 3', 'armed: false') } ([NotSupportedException]) 'A later state schema was not reported as unknown.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotStateBody @('state_schema: 2', 'armed: false', 'mission_edited: false') } ([FormatException]) 'State schema 2 without test records was accepted.'
    Assert-Dlss5Equal ((New-Dlss5StateLines) -join '|') 'state_schema: 1|armed: false|mission_edited: false' 'A disarmed acknowledgement did not write an explicit body.'
    # The previous pair takes any mission version the project reading accepts, ten digits included, and the engine backup's hash travels
    # with the record.
    $record = New-PluriBotUpdateRecord -FromVersion $script:CandidateVersion -FromPair ([string]$script:CandidateVersion + "'-2026112701'") -FromMissionHash $null -FromSha256 ('a' * 64)
    $record.EngineBackupSha256 = 'e' * 64
    $read = ConvertFrom-PluriBotStateBody (New-Dlss5StateLines -MissionEdited $true -Update $record)
    Assert-Dlss5True ($read.Update.FromPair -ceq $record.FromPair -and $read.Update.EngineBackupSha256 -ceq ('e' * 64)) 'A ten-digit previous pair or the engine backup hash did not round trip.'
}

Invoke-Dlss5Case 'package template validation refuses broken missions' {
    $files = $script:CandidateIdentity.MissionFiles
    $text = $script:PackageUtf8.GetString([byte[]]$files['MISSION.md'])
    $cases = [ordered]@{
        'an unknown placeholder' = $text.Replace('{{package_dir}}', '{{no_such_value}}')
        'a missing diagnosis mode' = $text.Substring(0, $text.IndexOf('@@mode diagnosis:git-unavailable', [StringComparison]::Ordinal))
        'task_text outside a request part' = $text.Replace('{{package_dir}}', '{{task_text}}')
        'a request part without task_text' = $text.Replace('USER REQUEST' + $script:PackageNewline + '{{task_text}}', 'USER REQUEST')
        'a missing notification slot' = $text.Replace('### PLURI_BOT_NOTIFICATION_SLOT ###', '')
        'a notification slot in a mode part' = $text.Replace('USER REQUEST' + $script:PackageNewline + '{{task_text}}', 'USER REQUEST' + $script:PackageNewline + '{{task_text}}' + $script:PackageNewline + '### PLURI_BOT_NOTIFICATION_SLOT ###')
        'a content line starting with @@' = $text.Replace('{{part:task_instructions}}', '@@ note' + $script:PackageNewline + '{{part:task_instructions}}')
        'stray placeholder braces' = $text.Replace('{{package_dir}}', '{{Package Dir}}')
        'a missing instruction file' = $text.Replace('{{instruction:cleanup-boundary}}', '{{instruction:absent}}')
    }
    foreach ($name in $cases.Keys) {
        $copy = [ordered]@{}
        foreach ($key in $files.Keys) { $copy[$key] = $files[$key] }
        $copy['MISSION.md'] = $script:PackageUtf8.GetBytes($cases[$name])
        Assert-Dlss5Throws { $null = Get-PluriBotMissionTemplate -Files $copy -MissionId 'dlss5' } ([FormatException]) "The template validation accepted $name."
    }
    Assert-Dlss5Throws { $null = Get-PluriBotMissionTemplate -Files $files -MissionId 'hello-world' } ([FormatException]) 'A plain mission accepted the DLSS placeholders and notification slot.'
}

Invoke-Dlss5Case 'package prompt rendering is single pass and keeps task text intact' {
    $files = [ordered]@{
        'MISSION.md' = $script:PackageUtf8.GetBytes(('@@template', 'host={{host}} dir={{package_dir}}', '{{part:task_instructions}}|{{part:startup_instructions}}{{part:request}}', '@@mode default', '@@part task_instructions', 'D', '@@part startup_instructions', 'S', '@@mode task', '@@part task_instructions', 'T', '@@part startup_instructions', 'U', '@@part request', '', 'REQ:{{task_text}}:END', '') -join $script:PackageNewline)
        'PROJECT.json' = $script:PackageUtf8.GetBytes('{"mission_id":"hello-world","rerun":false}')
    }
    $template = Get-PluriBotMissionTemplate -Files $files -MissionId 'hello-world'
    $values = [ordered]@{ host = '{{package_dir}}'; model = ''; effort = ''; package_path = 'p'; package_dir = 'd' }
    Assert-Dlss5Equal (Format-PluriBotMissionPrompt -Template $template -Mode 'default' -Values $values) ('host={{package_dir}} dir=d' + $script:PackageNewline + 'D|S') 'A substituted value was scanned again.'
    Assert-Dlss5Equal (Format-PluriBotMissionPrompt -Template $template -Mode 'task' -Values $values -Task 'do {{host}} now') ('host={{package_dir}} dir=d' + $script:PackageNewline + 'T|U' + $script:PackageNewline + 'REQ:do {{host}} now:END') 'Task text was not placed verbatim.'
    $game = Get-PluriBotMissionTemplate -Files $script:CandidateIdentity.MissionFiles -MissionId 'dlss5'
    Assert-Dlss5True $game.Modes['diagnosis:git-unavailable']['request'].Contains('{{task_text}}') 'The diagnosis mode cannot carry a task.'
}

Invoke-Dlss5Case 'package engine admission follows its order' {
    $identity = $script:CandidateIdentity
    $version = [int]$identity.Version
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true)) -Strict
    $check = {
        param($Identity, $Trust, $Scope = 'full', $Canonical = $null, $Stage = $null)
        return (Get-PluriBotEngineAdmission -Identity $Identity -Trust $Trust.Trust -Canonical $Canonical -Stage $Stage -Scope $Scope).Action
    }
    Assert-Dlss5Equal (& $check $identity (New-Dlss5TrustFixture -Engine @{ $version = $identity.EngineSha256 })) 'trusted' 'An existing engine entry was not used.'
    Assert-Dlss5Throws { & $check $identity (New-Dlss5TrustFixture -Engine @{ $version = ('f' * 64) }) } ([IO.InvalidDataException]) 'An engine collision was not refused.'
    Assert-Dlss5Equal (& $check $identity (New-Dlss5TrustFixture -Engine @{ ($version + 1) = ('f' * 64) })) 'refuse' 'A version below the engine maximum was admitted.'
    Assert-Dlss5Equal (& $check $identity (New-Dlss5TrustFixture -Whole @{ $version = $identity.PublishedSha256 })) 'derive' 'An unedited published copy did not derive its entry.'
    Assert-Dlss5Equal (& $check $edited (New-Dlss5TrustFixture -Whole @{ $version = $identity.PublishedSha256 }) 'executing-only') 'refuse' 'An edited copy derived its entry from itself.'
    Assert-Dlss5Equal (& $check $edited (New-Dlss5TrustFixture -Whole @{ $version = $identity.PublishedSha256 }) 'derive' $identity) 'derive' 'The slot did not supply the entry.'
    Assert-Dlss5Equal (& $check $edited (New-Dlss5TrustFixture -Whole @{ $version = $identity.PublishedSha256 }) 'derive' $null $identity) 'derive' 'The stage did not supply the entry.'
    Assert-Dlss5Equal (& $check $edited (New-Dlss5TrustFixture)) 'first-use' 'A fresh machine did not trust on first use.'
    Assert-Dlss5Equal (& $check $edited (New-Dlss5TrustFixture) 'derive') 'refuse' 'The derive scope trusted on first use.'
    # A release recorded at a higher engine does not refuse an engine its mission's history does not hold.
    Assert-Dlss5Equal (& $check $edited (New-Dlss5TrustFixture -Whole @{ ($version + 1) = ('c' * 64) })) 'first-use' 'A higher release refused an engine its mission''s history does not hold.'
    Assert-Dlss5Equal (& $check $edited (New-Dlss5TrustFixture -Whole @{ $version = ('c' * 64) })) 'refuse' 'A version with a mismatched whole-file entry was trusted on first use.'
    # Below its mission's engine maximum and outside its history, every scope gives the remedy that can work: replace the package.
    foreach ($scope in @('full', 'derive', 'executing-only')) {
        $reason = (Get-PluriBotEngineAdmission -Identity $identity -Trust (New-Dlss5TrustFixture -Engine @{ ($version + 1) = ('c' * 64) }).Trust -Scope $scope).Reason
        Assert-Dlss5True $reason.Contains('older than this machine''s trust records') "An older package was given another remedy in the $scope scope: $reason"
    }
}

Invoke-Dlss5Case 'package trust-holding writes keep every trust record' {
    $root = Join-Path $script:ScratchRoot 'package-notes-engine'
    Invoke-Dlss5WithLocalAppData -Path $root -Action {
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:CandidateVersion = ('a' * 64) } -Engine @{ $script:CandidateVersion = ('b' * 64) }
        $lock = Enter-PluriBotBootstrapLock
        try {
            # An engine file write that would drop or change a record, or shrink a mission's history, is refused.
            foreach ($change in @(
                { param($notes) $notes.Remove('engine_trust.' + $script:CandidateVersion) },
                { param($notes) $notes['release_trust.' + $script:CandidateVersion + '-' + $script:CandidateIdentity.MissionVersion] = ('c' * 64) },
                { param($notes) $notes.Remove('mission_engines.dlss5') }
            )) {
                $current = Read-PluriBotEngineFile
                & $change $current.Notes
                Assert-Dlss5Throws { Write-PluriBotEngineFileNotes -Notes $current.Notes -Current (Read-PluriBotEngineFile) } ([IO.InvalidDataException]) 'An engine file rewrite lost a trust record.'
            }
            # The machine notes hold no v1 trust, and a rewrite of them keeps a legacy record as it is.
            $path = Get-PluriBotStorePath 'DLSS5_MACHINE_NOTES.md'
            [IO.File]::WriteAllText($path, "$MachineNotesBeginMarker`r`n### schema_version: 1`r`n### bootstrap_highest_version_seen: 67`r`n### bootstrap_checksum.67: $('a' * 64)`r`n$MachineNotesEndMarker`r`n", [Text.UTF8Encoding]::new($false))
            $notes = Read-PluriBotNotesFile -Path $path -BeginMarker $MachineNotesBeginMarker -EndMarker $MachineNotesEndMarker
            $notes.Remove('bootstrap_checksum.67')
            Assert-Dlss5Throws { Write-PluriBotNotesFileAtomically -Path $path -Notes $notes -BeginMarker $MachineNotesBeginMarker -EndMarker $MachineNotesEndMarker -KnownOrder $MachineNotesOrder } ([IO.InvalidDataException]) 'A machine-notes rewrite dropped a legacy trust record.'
        }
        finally { Exit-PluriBotBootstrapLock $lock }
    }
}

Invoke-Dlss5Case 'package update sources must be clean published dlss5 packages' {
    $armed = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true))
    $plain = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes('{"mission_id":"hello-world","rerun":false}') }))
    Assert-Dlss5True (Test-PluriBotCleanPublishedPackage $script:CandidateIdentity) 'The release file was not a clean update source.'
    Assert-Dlss5True (-not (Test-PluriBotCleanPublishedPackage $armed)) 'An armed copy was accepted as an update source.'
    Assert-Dlss5True (-not (Test-PluriBotCleanPublishedPackage $plain)) 'Another mission was accepted as an update source.'
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
    Assert-Dlss5True (Test-PluriBotPublishable $armed $trust) 'An armed unedited copy could not fill the slot through its published form.'
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -MissionEdited $true))
    Assert-Dlss5True (-not (Test-PluriBotPublishable $edited $trust)) 'A copy marked mission_edited could fill the slot.'
    # A locally assembled, unmarked and unedited package this machine records no release for neither fills the slot nor is promoted into it.
    $draft = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = ([int]$script:CandidateIdentity.MissionVersion + 1) })
    Assert-Dlss5True ((Test-PluriBotCleanPublishedPackage $draft) -and -not (Test-PluriBotPublishable $draft $trust) -and -not (Test-PluriBotPublishable $draft (New-Dlss5TrustFixture).Trust)) 'An unrecorded draft could fill the slot.'
}

Invoke-Dlss5Case 'package a mission-only release updates an unedited copy whole-file and keeps an edited mission on the same engine' {
    $release = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes)
    # The release declares known mission notes, so the case does not depend on the notes of the candidate's mission.
    $missionOnly = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = ([int]$release.MissionVersion + 1); release_notes = @('A mission note for the update.') })
    $from = Get-PluriBotPairKey $release
    $to = Get-PluriBotPairKey $missionOnly
    $trust = (New-Dlss5TrustFixture -Whole @{ $from = $release.Sha256; $to = $missionOnly.Sha256 }).Trust
    $box = {
        param($Identity)
        $saved = $script:PluriBotConsole
        try {
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
            Write-PluriBotChangesBox -Identity $Identity -Path 'C:\Games\X\DLSS5-Bot.cmd'

            return $script:PluriBotConsole.Output -join "`n"
        }
        finally { $script:PluriBotConsole = $saved }
    }
    # An unedited copy takes the release whole-file, and only the mission's notes apply.
    $whole = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $release -Chosen $missionOnly -Trust $trust)
    Assert-Dlss5True ($whole.MissionSha256 -ceq $missionOnly.MissionSha256 -and $whole.EngineSha256 -ceq $release.EngineSha256 -and -not $whole.State.MissionEdited -and -not $whole.State.Update.KeptMission -and $whole.State.Update.FromPair -ceq $from) 'An unedited copy did not take the mission-only release whole-file.'
    # A launch reads its own copy strictly, and only a strict reading holds the mission's release notes.
    $text = & $box (Get-PluriBotBootstrapIdentity -Bytes $whole.Bytes -Strict)
    Assert-Dlss5True ($text.Contains('Updated from v' + $from + ' to v' + $to + '.') -and -not $text.Contains('Release notes for engine version')) "The box of a whole-file mission-only update is wrong: $text"
    Assert-Dlss5True ($text.Contains('Release notes for the dlss5 mission, mission version ' + $missionOnly.MissionVersion + ':') -and $text.Contains('    - A mission note for the update.')) "The box of a whole-file mission-only update did not show the mission's notes: $text"
    # Absorb marks the copy as edited even when its published form stays the same. The next release still replaces the copy whole-file,
    # because the engine decides that by the published hash, which still matches the release this machine records.
    $identical = New-Dlss5IsolatedLaunchFixture -Name 'package-absorb-identical' -NoReleaseRecord
    [IO.File]::WriteAllBytes($identical.Updater, $release.Bytes)
    Add-Dlss5StoreReleaseRecord -MachineDirectory $identical.MachineDirectory -PackagePath $identical.Updater
    $status = Get-Dlss5LaunchStatus $identical
    $accept = Invoke-Dlss5IsolatedLaunch -Fixture $identical -Arguments @('--internal-accept', $status.expect)
    Assert-Dlss5Equal $accept.ExitCode 0 "The release's first-use box could not be accepted: $($accept.StandardOutput) $($accept.StandardError)"
    $folder = Join-Path $identical.Root 'edits'
    New-Item -ItemType Directory -Force $folder | Out-Null
    $name = 'INSTRUCTIONS.cleanup-boundary.md'
    [IO.File]::WriteAllBytes((Join-Path $folder $name), $release.MissionFiles[$name])
    $absorb = Invoke-Dlss5IsolatedLaunch -Fixture $identical -Arguments @('--internal-absorb', $status.expect, $folder)
    Assert-Dlss5Equal $absorb.ExitCode 0 "Absorb of the copy's own mission bytes failed: $($absorb.StandardOutput) $($absorb.StandardError)"
    $absorbed = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($identical.Updater)) -Strict
    Assert-Dlss5Equal $absorbed.PublishedSha256 $release.Sha256 'A byte-identical absorb changed the published form.'
    Assert-Dlss5True ($absorbed.State.MissionEdited -and $absorbed.State.ReplacedMissionHash -ceq $release.MissionSha256 -and $absorbed.State.OwnRelease -ceq $from) 'A byte-identical absorb did not record the edit against the verified release.'
    Assert-Dlss5Equal (Get-PluriBotDisplayedPair $absorbed) ($from + "'") 'A byte-identical absorb was not shown with a primed mission.'
    $null = Write-Dlss5StageFixture -MachineDirectory $identical.MachineDirectory -Bytes $missionOnly.Bytes
    $status = Get-Dlss5LaunchStatus $identical
    $taken = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($identical.Updater)) -Strict
    Assert-Dlss5True ($status.update_pending -and $taken.PublishedSha256 -ceq $missionOnly.Sha256 -and -not $taken.State.MissionEdited -and -not $taken.State.Update.KeptMission) 'The next launch did not take the mission-only release whole-file after a byte-identical absorb.'
    # An edited copy keeps its mission on the unchanged engine, is offered the release's mission, and is shown no notes.
    $editedFiles = [ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes) -Files $editedFiles -State (New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash $release.MissionSha256 -OwnRelease $from))
    $kept = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $edited -Chosen $missionOnly -Trust $trust)
    Assert-Dlss5True ($kept.MissionSha256 -ceq $edited.MissionSha256 -and $kept.EngineSha256 -ceq $release.EngineSha256 -and $kept.State.MissionEdited -and $kept.State.Update.KeptMission -and $kept.State.Update.OfferedMissionHash -ceq $missionOnly.MissionSha256 -and (Get-PluriBotStateOwnRelease $kept.State) -ceq $to) 'An edited copy did not keep its mission over a mission-only release with the release''s mission offered.'
    $text = & $box $kept
    Assert-Dlss5True ($text.Contains('Applied release v' + $to + ' without changing the engine. Your mission was kept. Before the update: v' + $from + "'. Current copy: v" + $from + "'.") -and -not $text.Contains('Release notes for')) "The box of a kept-mission update on an unchanged engine is wrong: $text"
}

Invoke-Dlss5Case 'package update record reports against the acknowledged state' {
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
    $local = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true))
    $state = (Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $local -Chosen $script:CandidateIdentity -Trust $trust)).State
    Assert-Dlss5True (-not $state.Armed -and $state.Update.FromVersion -eq $script:CandidateVersion -and $state.Update.FromMissionHash -ceq $local.MissionSha256 -and -not $state.Update.ReplacedEdit) 'An unedited update record is wrong.'
    # From v59 an edited DLSS copy keeps its mission, its edit marker and its records, and is offered the release's mission unless it is the
    # one the edit replaced.
    $editedFiles = [ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }
    $editedMission = (Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $editedFiles)).MissionSha256
    $record = [pscustomobject]@{ Name = 'unit'; Verdict = 'pass'; Role = 'dev'; Mission = $editedMission; Time = '20261111T000000Z'; Machine = '00000000-0000-0000-0000-000000000001'; Location = ('1' * 16); Label = 'BOX|C:\Games\Here' }
    $recordState = ConvertTo-PluriBotStateBody ([pscustomobject]@{ Empty = $false; Armed = $true; MissionEdited = $true; ReplacedMissionHash = $local.MissionSha256; Update = $null; Records = [object[]]@($record) })
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $editedFiles -State $recordState)
    $updated = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $edited -Chosen $script:CandidateIdentity -Trust $trust)
    $state = $updated.State
    Assert-Dlss5True ($updated.MissionSha256 -ceq $edited.MissionSha256 -and $state.MissionEdited -and $state.ReplacedMissionHash -ceq $local.MissionSha256 -and -not $state.Armed) 'An edited copy did not keep its mission and edit marker, disarmed.'
    $kept = Get-PluriBotStateRecords $state
    Assert-Dlss5True ($kept.Count -eq 1 -and $kept[0].Name -ceq 'unit' -and $kept[0].Mission -ceq $editedMission) 'An engine-only update did not keep the test records of the kept mission.'
    Assert-Dlss5True ($state.Update.KeptMission -and -not $state.Update.ReplacedEdit -and $null -eq $state.Update.BackupSha256 -and $state.Update.FromMissionHash -ceq $local.MissionSha256 -and $null -eq $state.Update.OfferedMissionHash) 'An edited copy whose replaced mission is the release''s was offered it, or its record is wrong.'
    $handEdited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](66) }))
    $updated = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $handEdited -Chosen $script:CandidateIdentity -Trust $trust)
    $state = $updated.State
    Assert-Dlss5True ($updated.MissionSha256 -ceq $handEdited.MissionSha256 -and $state.MissionEdited -and $null -eq $state.ReplacedMissionHash -and $state.Update.KeptMission -and $null -eq $state.Update.FromMissionHash -and $state.Update.OfferedMissionHash -ceq $script:CandidateIdentity.MissionSha256) 'A hand-edited copy did not keep its mission and get the release''s offered.'
    $pending = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Update ([pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $true; BackupSha256 = ('f' * 64) })))
    $state = (Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $pending -Chosen $script:CandidateIdentity -Trust $trust)).State
    Assert-Dlss5True ($state.Update.FromVersion -eq $script:CandidateVersion -and $state.Update.FromSha256 -ceq ('d' * 64) -and $state.Update.ReplacedEdit -and $state.Update.BackupSha256 -ceq ('f' * 64)) 'A second update did not merge into the pending record or dropped the backup hash of its kept .bkp.'
    $pendingUnedited = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Update ([pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $false }))
    $editedSince = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes ([byte[]]$pendingUnedited) -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](68) }))
    $state = (Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $editedSince -Chosen $script:CandidateIdentity -Trust $trust)).State
    Assert-Dlss5True ($state.Update.FromSha256 -ceq ('d' * 64) -and $state.Update.KeptMission -and -not $state.Update.ReplacedEdit -and $state.Update.OfferedMissionHash -ceq $script:CandidateIdentity.MissionSha256) 'An edit made since an unedited pending update did not keep its mission against the pending record.'
    # A second engine-only update keeps the pending record's from-fields and takes the newest offer.
    $pendingKept = New-Dlss5StateLines -MissionEdited $true -Update ([pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('e' * 64); ReplacedEdit = $false; BackupSha256 = $null; KeptMission = $true; OfferedMissionHash = ('a' * 64) })
    $keptAgain = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](69) }) -State $pendingKept)
    $state = (Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $keptAgain -Chosen $script:CandidateIdentity -Trust $trust)).State
    Assert-Dlss5True ($state.Update.FromVersion -eq $script:CandidateVersion -and $state.Update.FromSha256 -ceq ('e' * 64) -and $state.Update.KeptMission -and $state.Update.OfferedMissionHash -ceq $script:CandidateIdentity.MissionSha256) 'A second engine-only update did not keep the pending from-fields with the newest offer.'
}

Invoke-Dlss5Case 'package engine-only update state keys round trip and refuse other combinations' {
    $update = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = ('b' * 64); FromSha256 = ('a' * 64); ReplacedEdit = $false; BackupSha256 = $null; KeptMission = $true; OfferedMissionHash = ('c' * 64) }
    $lines = New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash ('b' * 64) -Update $update
    Assert-Dlss5Equal ($lines -join '|') ('state_schema: 1|armed: false|mission_edited: true|replaced_mission_hash: ' + ('b' * 64) + '|update_from_version: ' + $script:CandidateVersion + '|update_from_mission_hash: ' + ('b' * 64) + '|update_from_sha256: ' + ('a' * 64) + '|update_replaced_edit: false|update_kept_mission: true|update_offered_mission_hash: ' + ('c' * 64)) 'Engine-only state lines changed shape.'
    $read = ConvertFrom-PluriBotStateBody $lines
    Assert-Dlss5True ($read.Update.KeptMission -and $read.Update.OfferedMissionHash -ceq ('c' * 64) -and -not $read.Update.ReplacedEdit) 'An engine-only record did not round trip.'
    $noOffer = @($lines | Where-Object { -not $_.StartsWith('update_offered_mission_hash') })
    Assert-Dlss5True ((ConvertFrom-PluriBotStateBody $noOffer).Update.KeptMission -and $null -eq (ConvertFrom-PluriBotStateBody $noOffer).Update.OfferedMissionHash) 'An engine-only record without an offer did not read.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotStateBody @($lines | Where-Object { -not $_.StartsWith('update_kept_mission') }) } ([FormatException]) 'An offer without a kept mission was accepted.'
    $replaced = @($noOffer | ForEach-Object { if ($_ -ceq 'update_replaced_edit: false') { 'update_replaced_edit: true'; 'update_backup_sha256: ' + ('d' * 64) } else { $_ } })
    Assert-Dlss5Throws { ConvertFrom-PluriBotStateBody $replaced } ([FormatException]) 'A kept mission beside a replaced edit was accepted.'
    Assert-Dlss5Throws { ConvertFrom-PluriBotStateBody @($noOffer | ForEach-Object { if ($_ -ceq 'update_kept_mission: true') { 'update_kept_mission: false' } else { $_ } }) } ([FormatException]) 'A false kept-mission key was accepted.'
}

Invoke-Dlss5Case 'package engine-only plan checks the kept mission with the release engine and ignores a tracked .bkp' {
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true))
    # An undeclared test file passes the framing reading but not the strict one, so the release's engine refuses the kept mission.
    $refused = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'TEST.stray.ps1' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true))
    $trackedBackup = [pscustomobject]@{ Tracked = $true; Backup = $false; BackupTracked = $true; State = 'x' }
    $untracked = [pscustomobject]@{ Tracked = $false; Backup = $true; BackupTracked = $false; State = 'x' }
    $savedEngine = Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    try {
        # The candidate is the release here, so its own engine reads the kept mission in-process, as an adoption does.
        $script:PluriBotExecutingEngineSha256 = $script:CandidateIdentity.EngineSha256
        $plan = Get-PluriBotCopyUpdatePlan -Local $edited -Gate $trackedBackup -Trust $trust -Chosen $script:CandidateIdentity
        Assert-Dlss5True ($plan.EngineOnly -and -not $plan.Skip -and -not $plan.Backup -and $null -ne $plan.Bytes) 'A tracked .bkp blocked an engine-only update, or it planned a .bkp the gate did not ask for.'
        Assert-Dlss5True (Get-PluriBotCopyUpdatePlan -Local $edited -Gate $untracked -Trust $trust -Chosen $script:CandidateIdentity).Backup 'An untracked copy got no .bkp of its previous file.'
        $plan = Get-PluriBotCopyUpdatePlan -Local $refused -Gate $untracked -Trust $trust -Chosen $script:CandidateIdentity
        Assert-Dlss5True ($plan.Skip -and $plan.Reason.Contains('engine did not accept this copy''s edited mission') -and $plan.Reason.Contains('next launch tries again')) "A kept mission the release refuses was not skipped with its reason: $($plan.Reason)"
        $published = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true))
        Assert-Dlss5True (-not (Get-PluriBotCopyUpdatePlan -Local $published -Gate $untracked -Trust $trust -Chosen $script:CandidateIdentity).EngineOnly) 'An unedited copy was planned engine-only.'
        # A kept mission that fits the copy but makes the updated copy larger than a package may be skips the update instead of failing it.
        $limit = 4MB
        # Base64 and its line breaks grow a file by about 1.37, so the size starts below the limit and approaches it from below.
        $size = [int](($limit - $script:CandidateBytes.Length) * 0.7)
        for ($attempt = 0; $attempt -lt 12; $attempt++) {
            $bigBytes = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.extra.md' = [byte[]]::new($size) }) -State (New-Dlss5StateLines -MissionEdited $true)
            $gap = ($limit - 100) - $bigBytes.Length
            if ($gap -ge 0 -and $gap -lt 60) { break }
            $size += [int]($gap * 0.72)
        }
        Assert-Dlss5True ($bigBytes.Length -le $limit - 100 -and $bigBytes.Length -gt $limit - 160) "The near-limit fixture is $($bigBytes.Length) bytes."
        $big = Get-PluriBotBootstrapIdentity -Bytes $bigBytes
        $plan = Get-PluriBotCopyUpdatePlan -Local $big -Gate $untracked -Trust $trust -Chosen $script:CandidateIdentity
        Assert-Dlss5True ($plan.Skip -and $plan.Reason.Contains('cannot be carried into version')) "An updated copy over the size limit did not skip the update: $($plan.Reason)"
    }
    finally { $script:PluriBotExecutingEngineSha256 = $savedEngine }
}

Invoke-Dlss5Case 'package release check runs a newer engine on a scratch copy, and its command refuses what it should' {
    $root = Join-Path $script:ScratchRoot 'package-release-check'
    $later = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5LaterVersionBytes)
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true))
    $refused = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'TEST.stray.ps1' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true))
    $savedEngine = Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    try {
        $script:PluriBotExecutingEngineSha256 = $script:CandidateIdentity.EngineSha256
        Invoke-Dlss5WithLocalAppData -Path (Join-Path $root 'localappdata') -Action {
            New-Item -ItemType Directory -Force (Get-PluriBotStorePath) | Out-Null
            $accepted = Invoke-PluriBotReleaseCheck -Bytes (New-PluriBotUpdatedCopyBytes -Local $edited -Chosen $later -Trust $trust) -Chosen $later
            Assert-Dlss5Equal $accepted '' 'The newer engine did not accept a copy carrying its engine and an edited mission.'
            $reason = Invoke-PluriBotReleaseCheck -Bytes (New-PluriBotUpdatedCopyBytes -Local $refused -Chosen $later -Trust $trust) -Chosen $later
            Assert-Dlss5True ($reason.Contains('engine did not accept this copy''s edited mission') -and $reason.Contains('tests are inconsistent')) "The newer engine's refusal did not come back with its reason: $reason"
            # A check that cannot finish is not a pass: with no time allowed, the process is stopped and the check reports it could not check.
            $savedTimeout = $script:PluriBotPackageCheckTimeout
            try {
                $script:PluriBotPackageCheckTimeout = [TimeSpan]::Zero
                $reason = Invoke-PluriBotReleaseCheck -Bytes (New-PluriBotUpdatedCopyBytes -Local $edited -Chosen $later -Trust $trust) -Chosen $later
            }
            finally { $script:PluriBotPackageCheckTimeout = $savedTimeout }
            Assert-Dlss5True ($reason.Contains('could not check this copy''s edited mission') -and $reason.Contains('did not finish')) "A check that could not finish did not say so: $reason"
            Assert-Dlss5Equal @(Get-ChildItem -LiteralPath (Get-PluriBotStorePath 'updates') -Force).Count 0 'The check left scratch files in the updates folder.'
            # The command itself, run by this engine: only a copy.cmd in a package-check folder, carrying this engine, is accepted.
            $folder = Join-Path (Get-PluriBotStorePath 'updates') ('package-check-' + ('0' * 32))
            New-Item -ItemType Directory -Force $folder | Out-Null
            $copy = Join-Path $folder 'copy.cmd'
            $priorOut = [Console]::Out
            $output = [IO.StringWriter]::new()
            try {
                [Console]::SetOut($output)
                [IO.File]::WriteAllBytes($copy, [byte[]]$edited.Bytes)
                Assert-Dlss5Equal (Invoke-PluriBotPackageCheck -Path $copy) 0 'The check refused a copy carrying its engine.'
                $outside = Join-Path (Get-PluriBotStorePath) 'copy.cmd'
                [IO.File]::WriteAllBytes($outside, [byte[]]$edited.Bytes)
                Assert-Dlss5Equal (Invoke-PluriBotPackageCheck -Path $outside) 6 'The check read a file outside a package-check folder.'
                Assert-Dlss5Equal (Invoke-PluriBotPackageCheck -Path 'copy.cmd') 6 'The check read a relative path.'
                $other = Join-Path $folder 'other.cmd'
                [IO.File]::WriteAllBytes($other, [byte[]]$edited.Bytes)
                Assert-Dlss5Equal (Invoke-PluriBotPackageCheck -Path $other) 6 'The check read a file of another name in a package-check folder.'
                [IO.File]::WriteAllBytes($copy, [byte[]]$later.Bytes)
                Assert-Dlss5Equal (Invoke-PluriBotPackageCheck -Path $copy) 6 'The check accepted another engine.'
                [IO.File]::WriteAllBytes($copy, [Text.Encoding]::ASCII.GetBytes("not a package`r`n"))
                Assert-Dlss5Equal (Invoke-PluriBotPackageCheck -Path $copy) 6 'The check accepted a malformed file.'
            }
            finally { [Console]::SetOut($priorOut) }
            $lines = @($output.ToString().Split([string[]]@("`r`n", "`n"), [StringSplitOptions]::RemoveEmptyEntries))
            Assert-Dlss5True ($lines[0] -ceq 'package check: accepted' -and @($lines | Select-Object -Skip 1 | Where-Object { -not $_.StartsWith('package check: refused: ', [StringComparison]::Ordinal) }).Count -eq 0) "The check did not print one verdict line each: $output"
        }
    }
    finally { $script:PluriBotExecutingEngineSha256 = $savedEngine }
}

Invoke-Dlss5Case 'package startup updates an edited copy engine-only once the release engine accepts it, and skips it otherwise' {
    foreach ($kind in @('accepted', 'refused')) {
        $root = Join-Path $script:ScratchRoot ('package-engine-only-' + $kind)
        $game = Join-Path $root 'game'
        New-Item -ItemType Directory -Force $game | Out-Null
        $packagePath = Join-Path $game 'DLSS5-Bot.cmd'
        $file = if ($kind -ceq 'accepted') { 'INSTRUCTIONS.cleanup-boundary.md' } else { 'TEST.stray.ps1' }
        $editedBytes = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ $file = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash ('e' * 64))
        [IO.File]::WriteAllBytes($packagePath, $editedBytes)
        $edited = Get-PluriBotBootstrapIdentity -Bytes $editedBytes
        $localAppData = Join-Path $root 'localappdata'
        $store = Join-Path $localAppData 'Pluri-Bot'
        New-Item -ItemType Directory -Force $store | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $store 'DLSS5-Bot.cmd'), $script:CandidateBytes)
        Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
        $laterBytes = New-Dlss5LaterVersionBytes
        $later = Get-PluriBotBootstrapIdentity -Bytes $laterBytes
        $null = Write-Dlss5StageFixture -MachineDirectory $store -Bytes $laterBytes
        $priorOut = [Console]::Out
        $output = [IO.StringWriter]::new()
        $savedEngine = Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        try {
            [Console]::SetOut($output)
            $script:PluriBotExecutingEngineSha256 = $script:CandidateIdentity.EngineSha256
            $result = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action {
                $local = Read-PluriBotInstalledBootstrap -Path $packagePath -GamePath

                return Invoke-PluriBotStartupReconciliation -Path $packagePath -Executing $local
            }
        }
        finally { [Console]::SetOut($priorOut); $script:PluriBotExecutingEngineSha256 = $savedEngine }
        if ($kind -ceq 'refused') {
            Assert-Dlss5True ($output.ToString().Contains('engine did not accept this copy''s edited mission') -and -not $result.Reexecute) "The refused update was not skipped with its reason: $output"
            Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($packagePath)) -Right $editedBytes) 'The skipped copy was changed.'
            continue
        }
        Assert-Dlss5True $result.Reexecute "The accepted update did not ask to re-execute: $output"
        $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($packagePath)) -Strict
        Assert-Dlss5True ($after.Version -eq $script:LaterVersion -and $after.EngineSha256 -ceq $later.EngineSha256 -and $after.MissionSha256 -ceq $edited.MissionSha256) 'The copy did not take the release engine with its own mission.'
        Assert-Dlss5True ($after.State.MissionEdited -and $after.State.ReplacedMissionHash -ceq ('e' * 64) -and -not $after.State.Armed -and $after.State.Update.KeptMission -and $after.State.Update.OfferedMissionHash -ceq $later.MissionSha256 -and $after.State.Update.FromSha256 -ceq $edited.Sha256) 'The engine-only record is wrong.'
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($packagePath + '.bkp')) -Right $editedBytes) 'An untracked copy got no .bkp of its previous file.'
        Assert-Dlss5Equal @(Get-ChildItem -LiteralPath (Join-Path $store 'updates') -Directory -Filter 'package-check-*').Count 0 'The release check left its scratch folder.'
    }
}

Invoke-Dlss5Case 'package update plan keeps edits recoverable' {
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
    $clean = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true))
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true))
    $tracked = [pscustomobject]@{ Tracked = $true; Backup = $false; BackupTracked = $false; State = 'x' }
    $trackedBackup = [pscustomobject]@{ Tracked = $true; Backup = $false; BackupTracked = $true; State = 'x' }
    Assert-Dlss5True (-not (Get-PluriBotCopyUpdatePlan -Local $clean -Gate $tracked -Trust $trust).Backup) 'A tracked unedited copy got a backup.'
    Assert-Dlss5True (Get-PluriBotCopyUpdatePlan -Local $edited -Gate $tracked -Trust $trust).Backup 'A tracked edited copy got no backup.'
    Assert-Dlss5True (Get-PluriBotCopyUpdatePlan -Local $edited -Gate $trackedBackup -Trust $trust).Skip 'An update needing a tracked backup was not skipped.'
    $pending = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Update ([pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $true; BackupSha256 = ('f' * 64) })))
    $untracked = [pscustomobject]@{ Tracked = $false; Backup = $true; BackupTracked = $false; State = 'x' }
    Assert-Dlss5True (Get-PluriBotCopyUpdatePlan -Local $pending -Gate $untracked -Trust $trust).KeepBackup 'A pending replaced edit did not keep its backup.'
    $editedAgain = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes ([byte[]](New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Update $pending.State.Update))) -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](67) }))
    $plan = Get-PluriBotCopyUpdatePlan -Local $editedAgain -Gate $untracked -Trust $trust
    Assert-Dlss5True ($plan.Skip -and $plan.Reason.Contains('acknowledge')) 'An edit made while a replaced edit was pending could be overwritten without a backup.'
}

Invoke-Dlss5Case 'package what''s-changed box shows its record and the release notes of each half that changed' {
    $saved = $script:PluriBotConsole
    $savedNotes = $script:PluriBotReleaseNotesByVersion
    $game = Join-Path $script:ScratchRoot 'package-box-notes'
    New-Item -ItemType Directory -Force $game | Out-Null
    $path = Join-Path $game 'DLSS5-Bot.cmd'
    $localPackage = New-Dlss5LocalEngineBytes -Bytes $script:CandidateBytes
    [IO.File]::WriteAllBytes((Get-PluriBotEngineBackupPath $path), $localPackage)
    # Known notes for each half, so the case does not depend on the notes a release declares.
    $project = $script:PackageUtf8.GetString($script:CandidateIdentity.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    $project['release_notes'] = @('A mission note for the box.')
    # The mission is one version above the candidate's, so the box's two pairs differ whatever the candidate's mission version is.
    $project['mission_version'] = [int]$script:CandidateIdentity.MissionVersion + 1
    $raisedMission = [ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline) }
    try {
        # The notes table is keyed by engine version, and an integer in square brackets would select an entry by position, so the case
        # replaces the whole table with one entry under the key of the engine version under test.
        $script:PluriBotReleaseNotesByVersion = [ordered]@{ ([int]$script:PluriBotEngineVersion) = [string[]]@('An engine note for the box.') }
        # The update was a whole-file Take over a local engine, as its record of the engine backup says, so it replaced no mission edit, and
        # the previous published mission differs. FromPair primes only the engine half: the copy before the update ran a local engine on an
        # unedited mission.
        $update = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromPair = ([string]$script:CandidateVersion + "'-" + [string]$script:CandidateIdentity.MissionVersion); FromMissionHash = ('e' * 64); FromSha256 = ('d' * 64); ReplacedEdit = $false; BackupSha256 = $null; EngineBackupSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($localPackage)) }
        $identity = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateDevBytes -Files $raisedMission -State (New-Dlss5StateLines -Update $update)) -Strict
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Write-PluriBotChangesBox -Identity $identity -Path $path
        $text = $script:PluriBotConsole.Output -join "`n"
        Assert-Dlss5True $text.Contains('Updated from v' + $update.FromPair + ' to v' + [string]$script:CandidateVersion + "'-" + [string]$identity.MissionVersion + '.') "The box did not name both pairs: $text"
        Assert-Dlss5True $text.Contains('The local package this update replaced is kept as ' + (Get-PluriBotEngineBackupPath $path) + '.') "The box did not name the engine backup that holds the local package: $text"
        Assert-Dlss5True $text.Contains('THE MISSION CHANGED') 'A changed mission was not called out.'
        Assert-Dlss5True (-not $text.Contains('A local mission edit was replaced') -and -not $text.Contains($path + '.bkp')) "The box reported a replaced mission edit that the update did not make: $text"
        Assert-Dlss5True ($text.Contains('Release notes for engine version ' + $script:PluriBotEngineVersion + ':') -and $text.Contains('    - An engine note for the box.')) "The engine's notes were not shown: $text"
        Assert-Dlss5True ($text.Contains('Release notes for the dlss5 mission, mission version ' + $identity.MissionVersion + ':') -and $text.Contains('    - A mission note for the box.')) "The mission's notes were not shown: $text"
        # The whole box, so a line that a real Take does not produce fails the case even when the checks above hold.
        $expected = @(
            '',
            "What's changed",
            ('  Updated from v' + $update.FromPair + ' to v' + [string]$script:CandidateVersion + "'-" + [string]$identity.MissionVersion + '.'),
            ('  The local package this update replaced is kept as ' + (Get-PluriBotEngineBackupPath $path) + '.'),
            '  THE MISSION CHANGED. Review it before arming.',
            ('  Release notes for engine version ' + $script:PluriBotEngineVersion + ':'),
            '    - An engine note for the box.',
            ('  Release notes for the dlss5 mission, mission version ' + $identity.MissionVersion + ':'),
            '    - A mission note for the box.')
        Assert-Dlss5Equal $text ($expected -join "`n") 'The box of a whole-file Take over a local engine printed other lines.'
        # An engine backup that no longer holds the local package is not named.
        [IO.File]::WriteAllBytes((Get-PluriBotEngineBackupPath $path), $script:CandidateBytes)
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Write-PluriBotChangesBox -Identity $identity -Path $path
        $text = $script:PluriBotConsole.Output -join "`n"
        Assert-Dlss5True (-not $text.Contains('The local package this update replaced')) "The box named an engine backup that no longer holds the local package: $text"
        # The box suppresses both sets of notes when the previous engine is unmarked and the engine version and mission hash match.
        $same = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromPair = ([string]$script:CandidateVersion + '-' + [string]$identity.MissionVersion); FromMissionHash = $identity.MissionSha256; FromSha256 = ('d' * 64); ReplacedEdit = $false; BackupSha256 = $null }
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Write-PluriBotChangesBox -Identity (Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateDevBytes -Files $raisedMission -State (New-Dlss5StateLines -Update $same)) -Strict) -Path $path
        $text = $script:PluriBotConsole.Output -join "`n"
        Assert-Dlss5True ($text.Contains('The mission did not change.') -and -not $text.Contains('Release notes for')) "Notes of an unchanged half were shown: $text"
    }
    finally { $script:PluriBotConsole = $saved; $script:PluriBotReleaseNotesByVersion = $savedNotes }
}

Invoke-Dlss5Case 'package the displayed pair primes a marked engine and an edited mission, and shows ? for a mission without a version' {
    $engine = [string]$script:CandidateVersion
    $mission = [string]$script:CandidateIdentity.MissionVersion
    $edited = New-Dlss5StateLines -MissionEdited $true
    $plain = ConvertTo-Dlss5UnmarkedBytes (New-Dlss5PlainPackageBytes)
    $rows = @(
        , @('a release', (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes), ($engine + '-' + $mission))
        , @('a dev build', $script:CandidateDevBytes, ($engine + "'-" + $mission))
        , @('a local build', (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes 'local'), ($engine + "'-" + $mission))
        , @('an edited release', (New-Dlss5PackageVariant -Bytes (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes) -State $edited), ($engine + '-' + $mission + "'"))
        , @('an edited dev build', (New-Dlss5PackageVariant -Bytes $script:CandidateDevBytes -State $edited), ($engine + "'-" + $mission + "'"))
        , @('a mission without a version', $plain, ($engine + '-?'))
        , @('an edited mission without a version on a local build', (New-Dlss5PackageVariant -Bytes (ConvertTo-Dlss5UnmarkedBytes $plain 'local') -State $edited), ($engine + "'-?'"))
    )
    foreach ($row in $rows) {
        if ($row -isnot [array] -or $row.Count -ne 3) { throw 'A display row is not a triple.' }
        Assert-Dlss5Equal (Get-PluriBotDisplayedPair (Get-PluriBotBootstrapIdentity -Bytes $row[1])) $row[2] "$($row[0]) was not shown as v$($row[2])."
    }
    # The menu header shows the pair.
    $game = Join-Path $script:ScratchRoot 'package-display-header'
    New-Item -ItemType Directory -Force $game | Out-Null
    $saved = $script:PluriBotConsole
    try {
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Write-PluriBotHeader -Identity (Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateDevBytes -State $edited)) -Path (Join-Path $game 'DLSS5-Bot.cmd')
        $text = $script:PluriBotConsole.Output -join "`n"
        Assert-Dlss5True $text.Contains(' package v' + $engine + "'-" + $mission + "', mission dlss5") "The header did not show the pair: $text"
    }
    finally { $script:PluriBotConsole = $saved }
}

Invoke-Dlss5Case 'package re-execution handoff is one-use and strict' {
    $saved = @{ ARGS = $env:PLURI_BOT_REEXEC_ARGS; PROMPT = $env:PLURI_BOT_REEXEC_PROMPT }
    try {
        $env:PLURI_BOT_REEXEC_ARGS = ConvertTo-PluriBotReexecArguments @('--internal-status', 'a b & c')
        $tokens = Read-PluriBotReexecHandoff -Tokens @() -Child $true
        Assert-Dlss5Equal ($tokens -join '|') '--internal-status|a b & c' 'Carried arguments changed.'
        Assert-Dlss5Equal ([string]$env:PLURI_BOT_REEXEC_ARGS) '' 'The handoff was not cleared on read.'
        $env:PLURI_BOT_REEXEC_PROMPT = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('a task'))
        Assert-Dlss5Equal ((Read-PluriBotReexecHandoff -Tokens @() -Child $true) -join '|') 'a task' 'A task handoff was not accepted.'
        $env:PLURI_BOT_REEXEC_PROMPT = ''
        $tokens = Read-PluriBotReexecHandoff -Tokens @() -Child $true
        Assert-Dlss5Equal $tokens.Count 0 'An empty task handoff did not read as no arguments.'
        # A legacy parent's handoff names are no longer read, so outside the re-execution guard they are neither refused nor carried.
        $env:DLSS5_REEXEC_ARGS = ConvertTo-PluriBotReexecArguments @('legacy')
        $env:DLSS5_REEXEC_PROMPT = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('legacy task'))
        try {
            $tokens = Read-PluriBotReexecHandoff -Tokens @() -Child $false
            Assert-Dlss5Equal $tokens.Count 0 'A legacy parent''s handoff was read.'
        }
        finally { $env:DLSS5_REEXEC_ARGS = $null; $env:DLSS5_REEXEC_PROMPT = $null }
        $env:PLURI_BOT_REEXEC_ARGS = ConvertTo-PluriBotReexecArguments @('x')
        $env:PLURI_BOT_REEXEC_PROMPT = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('task'))
        Assert-Dlss5Throws { Read-PluriBotReexecHandoff -Tokens @() -Child $true } ([ArgumentException]) 'Both handoffs together were accepted.'
        $env:PLURI_BOT_REEXEC_ARGS = ConvertTo-PluriBotReexecArguments @('x')
        Assert-Dlss5Throws { Read-PluriBotReexecHandoff -Tokens @('real') -Child $true } ([ArgumentException]) 'A handoff beside real arguments was accepted.'
        $env:PLURI_BOT_REEXEC_ARGS = ConvertTo-PluriBotReexecArguments @('x')
        Assert-Dlss5Throws { Read-PluriBotReexecHandoff -Tokens @() -Child $false } ([ArgumentException]) 'A handoff outside the re-execution guard was accepted.'
    }
    finally { $env:PLURI_BOT_REEXEC_ARGS = $saved.ARGS; $env:PLURI_BOT_REEXEC_PROMPT = $saved.PROMPT }
}

Invoke-Dlss5Case 'package launch requests classify drops tasks and items' {
    $drop = Resolve-PluriBotLaunchRequest -Launch (Resolve-PluriBotLaunchArguments @('C:\a\MISSION.md', 'C:\a\b.md')) -Tokens @('C:\a\MISSION.md', 'C:\a\b.md')
    Assert-Dlss5Equal $drop.Kind 'drop' 'Dropped paths were not a drop.'
    $task = Resolve-PluriBotLaunchRequest -Launch (Resolve-PluriBotLaunchArguments @('notes.txt')) -Tokens @('notes.txt')
    Assert-Dlss5Equal $task.Kind 'task' 'A relative name became a drop.'
    $promptFile = Join-Path $script:ScratchRoot 'package-task.txt'
    [IO.File]::WriteAllText($promptFile, 'a task')
    $option = Resolve-PluriBotLaunchRequest -Launch (Resolve-PluriBotLaunchArguments @('--prompt-file', $promptFile)) -Tokens @('--prompt-file', $promptFile)
    Assert-Dlss5Equal $option.Kind 'task' 'An absolute --prompt-file became a drop.'
    $drive = Resolve-PluriBotLaunchRequest -Launch (Resolve-PluriBotLaunchArguments @('C:\Games\X crashes, fix it')) -Tokens @('C:\Games\X crashes, fix it')
    Assert-Dlss5Equal $drive.Kind 'drop' 'A task starting with a drive path did not become a drop attempt.'
    Assert-Dlss5Throws { Resolve-PluriBotLaunchRequest -Launch (Resolve-PluriBotLaunchArguments @('--internal-arm', 'bad')) -Tokens @('--internal-arm', 'bad') } ([ArgumentException]) 'A state-changing item without its expectation token was accepted.'
}

Invoke-Dlss5Case 'package console input treats bursts as pasted text and acts only on enter' {
    $saved = $script:PluriBotConsole
    try {
        $choices = @([pscustomobject]@{ Shortcut = 'e'; Label = 'Execute'; Value = 'execute' }, [pscustomobject]@{ Shortcut = 's'; Label = 'Disarm'; Value = 'disarm' })
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole (Add-Dlss5PastedText -Keys @() -Text 'C:\Users\s\MISSION.md')
        $script:PluriBotConsole.Queue.Add([pscustomobject]@{ Key = 'Enter'; Char = [char]13; Delay = 1000 })
        Assert-Dlss5Equal (Read-PluriBotChoice -Prompt 'p' -Choices $choices -Initial 0).Value 'execute' 'A pasted path moved the highlight or acted.'
        Assert-Dlss5True ($script:PluriBotConsole.Output -contains 'Pasted or dropped text was ignored.') 'A pasted path was not reported as ignored.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole (Add-Dlss5PastedText -Keys @() -Text 'C:\s\x.md' -Gap 60 -ChunkSize 3)
        $script:PluriBotConsole.Queue.Add([pscustomobject]@{ Key = 'Escape'; Char = [char]27; Delay = 1000 })
        Assert-Dlss5Equal (Read-PluriBotChoice -Prompt 'p' -Choices $choices -Initial -1).Value 'quit' 'A chunked paste acted.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('s', 'Enter')
        Assert-Dlss5Equal (Read-PluriBotChoice -Prompt 'p' -Choices $choices -Initial 0).Value 'disarm' 'A shortcut did not move the highlight.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('Enter', 'Escape')
        Assert-Dlss5Equal (Read-PluriBotChoice -Prompt 'p' -Choices $choices -Initial -1).Value 'quit' 'Enter with nothing highlighted acted.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('Enter')
        Assert-Dlss5Equal (Read-PluriBotConfirmation -Question 'q') $false 'A confirmation did not default to cancel.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('y', 'Enter')
        Assert-Dlss5Equal (Read-PluriBotConfirmation -Question 'q') $true 'A confirmed choice was not accepted.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('y', 'Escape')
        Assert-Dlss5Equal (Read-PluriBotConfirmation -Question 'q') $false 'Esc did not cancel a confirmation.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @(@{ Key = 'Y'; Char = 'y'; Delay = 0 }, 'Enter')
        Assert-Dlss5Equal (Read-PluriBotConfirmation -Question 'q') $false 'Input buffered before a confirmation answered it.'
    }
    finally { $script:PluriBotConsole = $saved }
}

Invoke-Dlss5Case 'package fresh machine seeds trust and the slot then arms through the box' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-fresh' -StubBody @('exit /b 0')
    $status = Get-Dlss5LaunchStatus $fixture
    Assert-Dlss5True ($status.state_empty -and -not $status.armed) 'A fresh copy was not an unarmed new package.'
    $engine = Read-PluriBotNotesFile -Path (Join-Path $fixture.MachineDirectory 'engine\ENGINE.md') -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker
    Assert-Dlss5Equal $engine['release_trust.' + $script:CandidateVersion + '-' + $script:CandidateIdentity.MissionVersion] $script:CandidateIdentity.PublishedSha256 'The release record is not the published form.'
    Assert-Dlss5Equal $engine['engine_trust.' + $script:CandidateVersion] $script:CandidateIdentity.EngineSha256 'The engine entry was not recorded.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $fixture.MachineDirectory 'DLSS5-Bot.cmd'))) -Right $script:CandidateIdentity.PublishedBytes) 'The slot was not seeded with the published form.'
    $refused = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('describe it')
    Assert-Dlss5Equal $refused.ExitCode 8 'A command-line task ran on a disarmed copy.'
    Assert-Dlss5True ($refused.StandardOutput + $refused.StandardError).Contains('arm it from the menu') 'The disarmed refusal did not say how to arm.'
    $accept = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-accept', $status.expect)
    Assert-Dlss5Equal $accept.ExitCode 0 "Accepting the new-package box failed: $($accept.StandardOutput) $($accept.StandardError)"
    $armed = Get-Dlss5LaunchStatus $fixture
    Assert-Dlss5True ($armed.armed -and -not $armed.state_empty -and -not $armed.update_pending) 'Accepting did not arm with an explicit state.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $fixture.MachineDirectory 'DLSS5-Bot.cmd'))) -Right $script:CandidateIdentity.PublishedBytes) 'Arming changed the slot.'
    $task = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('describe it')
    Assert-Dlss5Equal $task.ExitCode 0 "A command-line task did not run on an armed copy: $($task.StandardError)"
    Assert-Dlss5True (Get-Dlss5LaunchStatus $fixture).armed 'A successful run disarmed the rerunnable DLSS mission.'
    $menu = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @()
    Assert-Dlss5Equal $menu.ExitCode 2 'A no-argument launch without a console did not refuse.'
}

Invoke-Dlss5Case 'package expectation tokens and pending records gate headless items' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-headless' -StubBody @('exit /b 0')
    $status = Get-Dlss5LaunchStatus $fixture
    $stale = [string]$script:CandidateVersion + ':' + ('0' * 64) + ':' + ('0' * 64)
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-arm', $stale)).ExitCode 8 'A stale expectation token was accepted.'
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-keep-disarmed', $status.expect)).ExitCode 0 'Keeping a fresh copy disarmed failed.'
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-accept', $status.expect)).ExitCode 8 'A box choice was accepted with no box due.'
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-execute', $status.expect)).ExitCode 8 'Execute ran on a disarmed copy.'
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-arm', $status.expect)).ExitCode 0 'Headless Arm failed.'
    $armed = Get-Dlss5LaunchStatus $fixture
    Assert-Dlss5True ($armed.armed -and $armed.expect -ceq $status.expect) 'Headless Arm did not arm, or changed the engine or mission.'
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-disarm', $status.expect)).ExitCode 0 'Headless Disarm failed.'
    Assert-Dlss5True (-not (Get-Dlss5LaunchStatus $fixture).armed) 'Headless Disarm did not disarm.'
    $record = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $false }
    $folder = Join-Path $fixture.Root 'edits'
    New-Item -ItemType Directory -Force $folder | Out-Null
    [IO.File]::WriteAllText((Join-Path $folder 'INSTRUCTIONS.cleanup-boundary.md'), 'edited')
    # Each item is refused from the arm state where only the pending record can be the reason.
    foreach ($case in @(@('--internal-execute', $true), @('--internal-disarm', $true), @('--internal-arm', $false), @('--internal-absorb', $false))) {
        [IO.File]::WriteAllBytes($fixture.Updater, (New-Dlss5PackageVariant -Bytes ([IO.File]::ReadAllBytes($fixture.Updater)) -State (New-Dlss5StateLines -Armed $case[1] -Update $record)))
        $arguments = if ($case[0] -ceq '--internal-absorb') { @($case[0], $status.expect, $folder) } else { @($case[0], $status.expect) }
        $process = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments $arguments
        Assert-Dlss5Equal $process.ExitCode 8 "$($case[0]) ran while an update record was pending."
        Assert-Dlss5True $process.StandardOutput.Contains('an update is waiting for acknowledgement') "$($case[0]) was refused for another reason: $($process.StandardOutput)"
    }
    [IO.File]::WriteAllBytes($fixture.Updater, (New-Dlss5PackageVariant -Bytes ([IO.File]::ReadAllBytes($fixture.Updater)) -State (New-Dlss5StateLines -Armed $true -Update $record)))
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('describe it')).ExitCode 8 'A command-line task ran while an update record was pending.'
}

Invoke-Dlss5Case 'package headless absorb edits the mission and keeps the folder' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-absorb'
    $status = Get-Dlss5LaunchStatus $fixture
    $accept = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-accept', $status.expect)
    Assert-Dlss5Equal $accept.ExitCode 0 "The copy's first-use box could not be accepted: $($accept.StandardOutput) $($accept.StandardError)"
    $status = Get-Dlss5LaunchStatus $fixture
    $folder = Join-Path $fixture.Root 'edits'
    New-Item -ItemType Directory -Force $folder | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $folder 'INSTRUCTIONS.cleanup-boundary.md'), $script:PackageUtf8.GetBytes("## Edited`r`npassword = hunter2`r`n"))
    # A hidden mission file in the folder is absorbed like any other.
    [IO.File]::SetAttributes((Join-Path $folder 'INSTRUCTIONS.cleanup-boundary.md'), [IO.FileAttributes]::Hidden)
    [IO.File]::WriteAllText((Join-Path $folder 'notes.txt'), 'not a mission file')
    $absorb = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-absorb', $status.expect, $folder)
    Assert-Dlss5Equal $absorb.ExitCode 0 "Headless absorb failed: $($absorb.StandardOutput) $($absorb.StandardError)"
    Assert-Dlss5True $absorb.StandardOutput.Contains('Skipped, not a mission file') 'An unrecognized file was not reported as skipped.'
    Assert-Dlss5True $absorb.StandardOutput.Contains('may contain a password, secret, token or API key assignment') 'A secret-like assignment was not warned about.'
    Assert-Dlss5True (Test-Path -LiteralPath (Join-Path $folder 'INSTRUCTIONS.cleanup-boundary.md')) 'Headless absorb deleted a source file.'
    $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Updater)) -Strict
    Assert-Dlss5True ($after.State.MissionEdited -and -not $after.State.Armed -and $after.State.ReplacedMissionHash -ceq $script:CandidateIdentity.MissionSha256) 'Absorb did not disarm and mark the copy as edited against the published mission.'
    Assert-Dlss5Equal (Get-PluriBotStateOwnRelease $after.State) (Get-PluriBotPairKey $script:CandidateIdentity) 'The first absorb did not record the verified pair it replaced as the copy''s own release.'
    Assert-Dlss5Equal $after.EngineSha256 $script:CandidateIdentity.EngineSha256 'Absorb changed the engine.'
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-absorb', $status.expect, $folder)).ExitCode 8 'Absorb ran against a mission it did not expect.'
    # A first absorb of a PROJECT.json without a mission version records the verified pair it replaced too, and the copy shows ? primed.
    $versionless = New-Dlss5IsolatedLaunchFixture -Name 'package-absorb-versionless'
    $versionlessStatus = Get-Dlss5LaunchStatus $versionless
    $versionlessAccept = Invoke-Dlss5IsolatedLaunch -Fixture $versionless -Arguments @('--internal-accept', $versionlessStatus.expect)
    Assert-Dlss5Equal $versionlessAccept.ExitCode 0 "The versionless copy's first-use box could not be accepted: $($versionlessAccept.StandardOutput) $($versionlessAccept.StandardError)"
    $projectFolder = Join-Path $versionless.Root 'edits'
    New-Item -ItemType Directory -Force $projectFolder | Out-Null
    $project = $script:PackageUtf8.GetString($script:CandidateIdentity.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    $project.Remove('mission_version')
    [IO.File]::WriteAllBytes((Join-Path $projectFolder 'PROJECT.json'), $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline))
    $absorb = Invoke-Dlss5IsolatedLaunch -Fixture $versionless -Arguments @('--internal-absorb', (Get-Dlss5LaunchStatus $versionless).expect, $projectFolder)
    Assert-Dlss5Equal $absorb.ExitCode 0 "Absorb of a versionless PROJECT.json failed: $($absorb.StandardOutput) $($absorb.StandardError)"
    $unversioned = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($versionless.Updater)) -Strict
    Assert-Dlss5True ($null -eq $unversioned.MissionVersion -and (Get-PluriBotStateOwnRelease $unversioned.State) -ceq (Get-PluriBotPairKey $script:CandidateIdentity)) 'A first absorb of a versionless PROJECT.json did not record the verified pair it replaced.'
    Assert-Dlss5Equal (Get-PluriBotDisplayedPair $unversioned) ($script:CandidateEngineShown + "-?'") 'A versionless edited copy was not shown as ? primed.'
    $explode = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-explode')
    Assert-Dlss5Equal $explode.ExitCode 0 "Explode failed: $($explode.StandardError)"
    Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $fixture.Game 'INSTRUCTIONS.cleanup-boundary.md'))) "## Edited`r`npassword = hunter2`r`n" 'Explode did not write the absorbed file.'
    [IO.File]::WriteAllText((Join-Path $fixture.Game 'INSTRUCTIONS.cleanup-boundary.md'), 'my own edit')
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-explode')).ExitCode 8 'Headless Explode overwrote existing files.'
    Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $fixture.Game 'INSTRUCTIONS.cleanup-boundary.md'))) 'my own edit' 'A refused Explode changed an existing file.'
}

Invoke-Dlss5Case 'package drop attempts refuse missing files and need a console' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-drop'
    $missing = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @((Join-Path $fixture.Root 'absent\MISSION.md'))
    Assert-Dlss5Equal $missing.ExitCode 8 'A drop with a missing file was not refused.'
    Assert-Dlss5True $missing.StandardOutput.Contains('--prompt-file') 'The drop refusal did not point to --prompt-file.'
    $folder = Join-Path $fixture.Root 'a-folder'
    New-Item -ItemType Directory -Force $folder | Out-Null
    $dropped = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @($folder)
    Assert-Dlss5True ($dropped.ExitCode -eq 8 -and $dropped.StandardOutput.Contains('are not existing files')) 'A dropped folder was not refused as a drop.'
    $file = Join-Path $fixture.Root 'MISSION.md'
    [IO.File]::WriteAllText($file, 'x')
    $noConsole = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @($file)
    Assert-Dlss5Equal $noConsole.ExitCode 8 'A drop without a console was not refused.'
    Assert-Dlss5True (Test-Path -LiteralPath $file) 'A refused drop touched its file.'
}

Invoke-Dlss5Case 'package shared AppData copy refuses arm and absorb and stays published' {
    $root = Join-Path $script:ScratchRoot 'package-slot'
    $localAppData = Join-Path $root 'localappdata'
    $store = Join-Path $localAppData 'Pluri-Bot'
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-slot' -GameDirectory $store
    $status = Get-Dlss5LaunchStatus $fixture -Environment @{ LOCALAPPDATA = $localAppData }
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-arm', $status.expect) -Environment @{ LOCALAPPDATA = $localAppData }).ExitCode 8 'The shared copy was armed.'
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-accept', $status.expect) -Environment @{ LOCALAPPDATA = $localAppData }).ExitCode 8 'The shared copy acknowledged a box.'
    $folder = Join-Path $root 'edits'
    New-Item -ItemType Directory -Force $folder | Out-Null
    [IO.File]::WriteAllText((Join-Path $folder 'INSTRUCTIONS.cleanup-boundary.md'), 'edited')
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-absorb', $status.expect, $folder) -Environment @{ LOCALAPPDATA = $localAppData }).ExitCode 8 'The shared copy absorbed files.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Updater)) -Right $script:CandidateIdentity.PublishedBytes) 'The shared copy gained state.'
}

Invoke-Dlss5Case 'package a blocked stage says why before its recovery commands' {
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $script:ScratchRoot 'package-stage-reason\localappdata') -Action {
        $updates = Get-PluriBotStorePath 'updates'
        New-Item -ItemType Directory -Force $updates | Out-Null
        $staged = Join-Path $updates 'DLSS5-Bot.staged.cmd'
        # A published DLSS package this machine records no release for is no more proven than a file that is not a package.
        [IO.File]::WriteAllBytes($staged, (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes))
        $unrecorded = Read-PluriBotStageState (Read-PluriBotTrustState).Trust
        Assert-Dlss5True ($unrecorded.Kind -ceq 'blocked' -and $unrecorded.Reason -ceq 'The stage has a staged file but no metadata.') "An unrecorded release staged without metadata did not read as blocked: $($unrecorded.Kind) $($unrecorded.Reason)"
        [IO.File]::WriteAllText($staged, "staged`r`n")
        $stage = Read-PluriBotStageState (Read-PluriBotTrustState).Trust
        Assert-Dlss5Equal $stage.Kind 'blocked' 'A staged file without metadata did not read as blocked.'
        foreach ($reason in @($stage.Reason, $null)) {
            $writer = [IO.StringWriter]::new()
            $prior = [Console]::Out
            try {
                [Console]::SetOut($writer)
                Show-PluriBotStageRecovery -Reason $reason
            }
            finally { [Console]::SetOut($prior) }
            $output = $writer.ToString()
            Assert-Dlss5True $output.Contains('Move-Item -LiteralPath') "The recovery commands were not printed: $output"
            $expected = $null -ne $reason
            Assert-Dlss5Equal $output.StartsWith('The staged update cannot be used: The stage has a staged file but no metadata.' + [Environment]::NewLine, [StringComparison]::Ordinal) $expected "The stage reason was not printed exactly when there is one: $output"
        }
    }
}

Invoke-Dlss5Case 'package runs only under the file name its mission declares' {
    # A copy under another name is told to rename itself, with its .bkp, before anything is written, and the game-local commands do not
    # accept it as the game-local copy.
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-declared-name' -NoReleaseRecord
    $misnamed = Join-Path $fixture.Game 'DLSS5-ADDER.cmd'
    Move-Item -LiteralPath $fixture.Updater -Destination $misnamed
    $fixture.Updater = $misnamed
    $refused = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-status')
    Assert-Dlss5Equal $refused.ExitCode 4 'A copy under another name ran.'
    Assert-Dlss5True $refused.StandardError.Contains('This copy''s mission declares the file name DLSS5-Bot.cmd, so it runs only under that name. Rename DLSS5-ADDER.cmd to DLSS5-Bot.cmd, and DLSS5-ADDER.cmd.bkp to DLSS5-Bot.cmd.bkp and DLSS5-ADDER.cmd.engine.bkp to DLSS5-Bot.cmd.engine.bkp where they exist, then run it again. Nothing was written.') "The misnamed copy was not told to rename itself: $($refused.StandardError)"
    Assert-Dlss5Equal (Test-Path -LiteralPath (Join-Path $fixture.MachineDirectory 'engine')) $false 'The misnamed copy wrote engine state.'
    $changes = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-session-changes', $misnamed)
    Assert-Dlss5Equal $changes.ExitCode 2 'A game-local command accepted a copy under another name.'
    # Under its declared name the same command gets past that check, so the refusal above is the name's.
    Move-Item -LiteralPath $misnamed -Destination (Join-Path $fixture.Game 'DLSS5-Bot.cmd')
    $fixture.Updater = Join-Path $fixture.Game 'DLSS5-Bot.cmd'
    Assert-Dlss5True ((Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-session-changes', $fixture.Updater)).ExitCode -ne 2) 'The game-local command refused the copy under its declared name.'
    # A plain mission declares Pluri-Bot.cmd by default, so under the DLSS name it is refused the same way.
    $plain = New-Dlss5IsolatedLaunchFixture -Name 'package-declared-name-plain'
    [IO.File]::WriteAllBytes($plain.Updater, (New-Dlss5PlainPackageBytes))
    $refused = Invoke-Dlss5IsolatedLaunch -Fixture $plain -Arguments @('--internal-status')
    Assert-Dlss5Equal $refused.ExitCode 4 'A plain mission ran under the DLSS file name.'
    Assert-Dlss5True $refused.StandardError.Contains('declares the file name Pluri-Bot.cmd, so it runs only under that name. Rename DLSS5-Bot.cmd to Pluri-Bot.cmd') "The plain mission under the DLSS name was not told to rename itself: $($refused.StandardError)"
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $plain -Arguments @('--internal-session-changes', $plain.Updater)).ExitCode 2 'A game-local command accepted a plain mission under the DLSS name.'
    # Its display name is the stem of that default name.
    $saved = $script:PluriBotExecutingIdentity
    try {
        $script:PluriBotExecutingIdentity = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PlainPackageBytes)
        Assert-Dlss5Equal (Get-PluriBotDisplayName) 'Pluri-Bot' 'A plain mission does not show the stem of its default file name.'
    }
    finally { $script:PluriBotExecutingIdentity = $saved }
}

Invoke-Dlss5Case 'package plain mission asks before trust and launches with only its own folder' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-plain' -NoReleaseRecord -StubBody @('echo %*> "%DLSS5_TEST_ARGS_PATH%"', 'cd> "%DLSS5_TEST_CWD_PATH%"', ('if defined DLSS5_TEST_SECTIONS_CAPTURE_PATH ' + $script:SectionCaptureStubLine), 'if defined DLSS5_TEST_READONLY_PATH attrib +r "%DLSS5_TEST_READONLY_PATH%"', 'exit /b 0')
    Set-Dlss5FixturePackage $fixture (New-Dlss5PlainPackageBytes)
    $refused = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-status')
    Assert-Dlss5Equal $refused.ExitCode 4 'A plain mission was trusted on first use without asking.'
    $token = Get-PluriBotExpectationToken (Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Updater)))
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-arm', $token)).ExitCode 4 'A state-changing item passed engine admission without trust.'
    Assert-Dlss5True (-not (Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Updater))).State.Armed -and (Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Updater))).State.Empty) 'A refused state-changing item changed the package.'
    Write-Dlss5MachineTrustFixture -MachineDirectory $fixture.MachineDirectory -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $status = Get-Dlss5LaunchStatus $fixture
    # Admitted on an engine record another mission's copy wrote, the plain mission still records its own history entry.
    $history = (Get-PluriBotTrustMap (Read-PluriBotNotesFile -Path (Join-Path $fixture.MachineDirectory 'engine\ENGINE.md') -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker)).MissionEngines
    Assert-Dlss5True ($history.ContainsKey('hello-world') -and $history['hello-world'].Contains([int]$script:CandidateVersion)) 'A trusted plain launch did not record its mission''s engine history.'
    Assert-Dlss5Equal $status.mission_id 'hello-world' 'The plain mission id was not reported.'
    [void](Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-accept', $status.expect))
    $argsPath = Join-Path $fixture.Root 'args.txt'
    $cwdPath = Join-Path $fixture.Root 'cwd.txt'
    # Launched from another folder, as an absolute-path launch would be.
    $run = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-execute', (Get-Dlss5LaunchStatus $fixture).expect) -Environment @{ DLSS5_TEST_ARGS_PATH = $argsPath; DLSS5_TEST_CWD_PATH = $cwdPath } -WorkingDirectory $fixture.Root
    Assert-Dlss5Equal $run.ExitCode 0 "The plain session failed: $($run.StandardOutput) $($run.StandardError)"
    Assert-Dlss5Equal ([IO.File]::ReadAllText($cwdPath).Trim()) ([IO.Path]::GetFullPath($fixture.Game)) 'The plain session did not start its agent in the package directory.'
    $arguments = [IO.File]::ReadAllText($argsPath)
    Assert-Dlss5True ($arguments -match '--add-dir "?([^"]*pluri-bot-agent-sections-[0-9a-f]{32})') 'The plain session was not granted its own launch folder.'
    Assert-Dlss5True (-not $arguments.Contains('--add-dir "' + $fixture.MachineDirectory + '"') -and -not $arguments.Contains('--add-dir ' + $fixture.MachineDirectory + ' ')) 'The plain session was granted the machine directory.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath $fixture.GameNotesPath)) 'A plain session wrote game notes.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath (Join-Path $fixture.MachineDirectory 'DLSS5-Bot.cmd'))) 'A plain session wrote the shared slot.'
    Assert-Dlss5True (-not (Get-Dlss5LaunchStatus $fixture).armed) 'A successful plain run did not disarm a mission that is not rerunnable.'
    Assert-Dlss5Equal (Get-PluriBotTrustMap (Read-PluriBotNotesFile -Path (Join-Path $fixture.MachineDirectory 'engine\ENGINE.md') -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker)).Releases.Count 0 'A plain mission recorded a release.'
    # A command-line task reaches the plain prompt verbatim.
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-arm', (Get-Dlss5LaunchStatus $fixture).expect)).ExitCode 0 'Headless Arm failed on a disarmed plain copy.'
    $capture = New-Dlss5SectionCapture $fixture
    $task = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('say hello {{host}} now') -Environment @{ DLSS5_TEST_ARGS_PATH = $argsPath; DLSS5_TEST_CWD_PATH = $cwdPath; DLSS5_TEST_SECTIONS_CAPTURE_PATH = $capture }
    Assert-Dlss5Equal $task.ExitCode 0 "The plain task session failed: $($task.StandardOutput) $($task.StandardError)"
    $prompts = @(Get-ChildItem -LiteralPath $capture -Filter '*.md' | ForEach-Object { [IO.File]::ReadAllText($_.FullName) } | Where-Object { $_.Contains('USER REQUEST') })
    Assert-Dlss5True ($prompts.Count -eq 1 -and $prompts[0].Contains('USER REQUEST' + $script:PackageNewline + 'say hello {{host}} now')) 'The task text did not reach the plain prompt verbatim.'
    # A run whose post-run disarm fails reports the actual arm state and does not claim success.
    Assert-Dlss5Equal (Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-arm', (Get-Dlss5LaunchStatus $fixture).expect)).ExitCode 0 'Headless Arm failed before the disarm-failure run.'
    try {
        $failed = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-execute', (Get-Dlss5LaunchStatus $fixture).expect) -Environment @{ DLSS5_TEST_ARGS_PATH = $argsPath; DLSS5_TEST_CWD_PATH = $cwdPath; DLSS5_TEST_READONLY_PATH = $fixture.Updater }
        Assert-Dlss5Equal $failed.ExitCode 4 'A failed post-run disarm did not exit with a failure.'
        Assert-Dlss5True ($failed.StandardOutput.Contains('disarming failed') -and $failed.StandardOutput.Contains('The package is still armed.')) "A failed post-run disarm was not reported with the arm state: $($failed.StandardOutput)"
    }
    finally { [IO.File]::SetAttributes($fixture.Updater, [IO.FileAttributes]::Normal) }
}

Invoke-Dlss5Case 'package stages and adopts a later version that reads the state this version wrote' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-later-version'
    $status = Get-Dlss5LaunchStatus $fixture
    [void](Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-accept', $status.expect))
    $later = New-Dlss5LaterVersionBytes
    $laterIdentity = Write-Dlss5StageFixture -MachineDirectory $fixture.MachineDirectory -Bytes $later
    $child = Get-Dlss5LaunchStatus $fixture
    Assert-Dlss5Equal ([int]$child.version) $script:LaterVersion 'The later version was not adopted, or the re-executed child did not carry --internal-status.'
    Assert-Dlss5True ($child.update_pending -and -not $child.armed) 'The later version did not read the update record this version wrote.'
    $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Updater))
    Assert-Dlss5True ($after.State.Update.FromVersion -eq $script:CandidateVersion -and $after.State.Update.FromMissionHash -ceq $script:CandidateIdentity.MissionSha256 -and -not $after.State.Update.ReplacedEdit) 'The update record is wrong.'
    $engine = Get-PluriBotTrustMap (Read-PluriBotNotesFile -Path (Join-Path $fixture.MachineDirectory 'engine\ENGINE.md') -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker)
    Assert-Dlss5Equal $engine.EngineEntries[[int]$script:LaterVersion] $laterIdentity.EngineSha256 'The later version did not derive its own engine entry.'
    Assert-Dlss5True $engine.MissionEngines['dlss5'].Contains([int]$script:LaterVersion) 'The later version did not join the DLSS engine history.'
}

Invoke-Dlss5Case 'package concurrent writes keep each other' {
    $root = Join-Path $script:ScratchRoot 'package-concurrent'
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $packagePath = Join-Path $game 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($packagePath, (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true)))
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $root 'localappdata') -Action {
        # The library import does not run the entry point, so these may not exist yet.
        $saved = @{ Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Startup = (Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue) }
        try {
            $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = $null }
            $script:PluriBotExecutingIdentity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($packagePath)) -Strict
            $stale = $script:PluriBotExecutingIdentity
            # Another window absorbs an edit meanwhile.
            [IO.File]::WriteAllBytes($packagePath, (New-Dlss5PackageVariant -Bytes ([IO.File]::ReadAllBytes($packagePath)) -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true)))
            $script:PluriBotExecutingIdentity = $stale
            $written = Set-PluriBotDisarmed -Path $packagePath
            Assert-Dlss5True ($written.State.MissionEdited -and $written.MissionSha256 -cne $stale.MissionSha256) 'A state write overwrote another window''s mission edit.'
            $script:PluriBotExecutingIdentity = $stale
            Assert-Dlss5Throws { $null = Set-PluriBotGatedArm -Path $packagePath -ExpectMission $stale.MissionSha256 } ([InvalidOperationException]) 'Arm applied to a mission the user was not shown.'
        }
        finally { $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotStartup = $saved.Startup }
    }
}

Invoke-Dlss5Case 'package tracked copy with a trusted engine passes the session preflight when armed' {
    $fixture = New-Dlss5GitFixture 'package-tracked-armed'
    [IO.File]::WriteAllBytes($fixture.Updater, $script:CandidateBytes)
    [void](Invoke-Dlss5Git -Repository $fixture.Root add -- 'Game/DLSS5-Bot.cmd')
    [void](Invoke-Dlss5Git -Repository $fixture.Root commit -m 'test: track package')
    [IO.File]::WriteAllBytes($fixture.Updater, (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true)))
    $localAppData = Join-Path $fixture.Root 'LocalAppData'
    Write-Dlss5MachineTrustFixture -MachineDirectory (Join-Path $localAppData 'Pluri-Bot') -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $result = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action { Get-PluriBotGitProtection -GameDirectory $fixture.Game -UpdaterPath $fixture.Updater -GameNotesPath $fixture.Notes -BackupPath $fixture.Backup }
    Assert-Dlss5Equal $result.ShouldAbort $false 'An armed tracked copy with a trusted engine blocked the preflight.'
    Write-Dlss5MachineTrustFixture -MachineDirectory (Join-Path $localAppData 'Pluri-Bot') -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }
    $gate = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action {
        $local = Read-PluriBotInstalledBootstrap -Path $fixture.Updater -GamePath
        Get-PluriBotUpdaterGitGate -Local $local -Trust (Read-PluriBotTrustState).Trust
    }
    Assert-Dlss5True ($gate.Tracked -and -not $gate.Backup) 'A copy whose published form matches its whole-file entry did not pass the updater gate.'
}

Invoke-Dlss5Case 'package real Git gate refuses an update that needs a tracked .bkp and notices the .bkp becoming tracked' {
    $fixture = New-Dlss5GitFixture 'package-tracked-backup'
    [IO.File]::WriteAllBytes($fixture.Updater, $script:CandidateBytes)
    [void](Invoke-Dlss5Git -Repository $fixture.Root add -- 'Game/DLSS5-Bot.cmd')
    [void](Invoke-Dlss5Git -Repository $fixture.Root commit -m 'test: track package')
    [IO.File]::WriteAllBytes($fixture.Updater, (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true)))
    $untrusted = Join-Path $fixture.Root 'LocalAppDataUntrusted'
    Write-Dlss5MachineTrustFixture -MachineDirectory (Join-Path $untrusted 'Pluri-Bot') -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }
    Invoke-Dlss5WithLocalAppData -Path $untrusted -Action {
        $local = Read-PluriBotInstalledBootstrap -Path $fixture.Updater -GamePath
        Assert-Dlss5Throws { $null = Get-PluriBotUpdaterGitGate -Local $local -Trust (Read-PluriBotTrustState).Trust } ([IO.InvalidDataException]) 'A modified tracked copy without engine trust passed the gate.'
    }
    $trusted = Join-Path $fixture.Root 'LocalAppData'
    Write-Dlss5MachineTrustFixture -MachineDirectory (Join-Path $trusted 'Pluri-Bot') -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $result = Invoke-Dlss5WithLocalAppData -Path $trusted -Action {
        $trust = (Read-PluriBotTrustState).Trust
        $local = Read-PluriBotInstalledBootstrap -Path $fixture.Updater -GamePath
        $before = Get-PluriBotUpdaterGitGate -Local $local -Trust $trust
        [IO.File]::WriteAllText($fixture.Backup, "an older copy`r`n")
        [void](Invoke-Dlss5Git -Repository $fixture.Root add -- 'Game/DLSS5-Bot.cmd.bkp')
        [void](Invoke-Dlss5Git -Repository $fixture.Root commit -m 'test: track backup')
        $after = Get-PluriBotUpdaterGitGate -Local $local -Trust $trust

        return [pscustomobject]@{ Before = $before; After = $after; Plan = Get-PluriBotCopyUpdatePlan -Local $local -Gate $after -Trust $trust }
    }
    Assert-Dlss5True ($result.Before.Tracked -and -not $result.Before.BackupTracked -and $result.After.BackupTracked) 'The gate did not report the .bkp tracking.'
    Assert-Dlss5True ($result.Before.State -cne $result.After.State) 'A .bkp becoming tracked left the gate state unchanged.'
    Assert-Dlss5True $result.Plan.Skip 'An edited tracked copy whose .bkp is tracked was not skipped.'
}

Invoke-Dlss5Case 'package update never rewrites the .bkp that a pending replaced edit owns' {
    $kept = [Text.Encoding]::ASCII.GetBytes("the replaced edit`r`n")
    $update = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $true; BackupSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($kept)) }
    foreach ($backupState in @('kept', 'changed', 'missing')) {
        $root = Join-Path $script:ScratchRoot ('package-keep-backup-' + $backupState)
        $game = Join-Path $root 'game'
        New-Item -ItemType Directory -Force $game | Out-Null
        $packagePath = Join-Path $game 'DLSS5-Bot.cmd'
        $backupPath = $packagePath + '.bkp'
        [IO.File]::WriteAllBytes($packagePath, (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Update $update)))
        $backupBytes = switch ($backupState) { 'kept' { $kept } 'changed' { [Text.Encoding]::ASCII.GetBytes("something else`r`n") } default { $null } }
        if ($null -ne $backupBytes) { [IO.File]::WriteAllBytes($backupPath, $backupBytes) }
        Invoke-Dlss5WithLocalAppData -Path (Join-Path $root 'localappdata') -Action {
            $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
            $local = Read-PluriBotInstalledBootstrap -Path $packagePath -GamePath
            $plan = Get-PluriBotCopyUpdatePlan -Local $local -Gate ([pscustomobject]@{ Tracked = $false; Backup = $true; BackupTracked = $false; State = 'x' }) -Trust $trust
            Assert-Dlss5True ($plan.Backup -and $plan.KeepBackup) 'A pending replaced edit did not plan to keep its backup.'
            # From v52 a game copy is written only under its folder's single-instance guard, as reconciliation and adoption take it.
            $guard = if ($null -ne (Get-Command Enter-PluriBotFolderGuard -ErrorAction SilentlyContinue)) { Enter-PluriBotFolderGuard -Path $packagePath -Operation 'update' } else { $null }
            $lock = Enter-PluriBotBootstrapLock
            try { $null = Invoke-PluriBotGameCopyUpdate -Path $packagePath -Local $local -Chosen $script:CandidateIdentity -Plan $plan -Trust $trust }
            finally {
                Exit-PluriBotBootstrapLock $lock
                if ($null -ne $guard) { Exit-PluriBotFolderGuard $guard }
            }
        }
        if ($null -ne $backupBytes) { Assert-Dlss5True ([Linq.Enumerable]::SequenceEqual[byte]([IO.File]::ReadAllBytes($backupPath), [byte[]]$backupBytes)) 'The .bkp a pending replaced edit owns was rewritten.' }
        else { Assert-Dlss5True (-not (Test-Path -LiteralPath $backupPath)) 'A missing .bkp was recreated from a copy that does not hold the replaced edit.' }
        $saved = $script:PluriBotConsole
        try {
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
            Write-PluriBotChangesBox -Identity (Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($packagePath))) -Path $packagePath
            $text = $script:PluriBotConsole.Output -join "`n"
        }
        finally { $script:PluriBotConsole = $saved }
        $claim = switch ($backupState) {
            'kept' { 'is kept as ' + $backupPath + '.' }
            'changed' { $backupPath + ' has changed since the update and no longer holds the previous file, so the edit survives only where you saved or committed it yourself' }
            default { 'is no longer there, so the edit survives only where you saved or committed it yourself' }
        }
        if ($backupState -cne 'kept') { Assert-Dlss5True (-not $text.Contains('is kept as')) 'The box named a .bkp that does not hold the replaced edit.' }
        Assert-Dlss5True (-not $text.Contains('Git history')) 'The box pointed to Git history, which need not hold the replaced edit.'
        Assert-Dlss5True $text.Contains($claim) "The box did not say where the replaced edit is: $text"
    }
}

Invoke-Dlss5Case 'package file roles are case-sensitive in both readings' {
    $packageText = $script:PackageUtf8.GetString($script:CandidateBytes)
    Assert-Dlss5True ($packageText.Split('@file PROJECT.json').Length -eq 2) 'The project file header is not unique.'
    $lowercase = $script:PackageUtf8.GetBytes($packageText.Replace('@file PROJECT.json', '@file project.json'))
    foreach ($strict in @($false, $true)) {
        Assert-Dlss5Throws { $null = Get-PluriBotBootstrapIdentity -Bytes $lowercase -Strict:$strict } ([FormatException]) "A lowercase project.json was taken as the project file (strict: $strict)."
    }
}

Invoke-Dlss5Case 'package adoption refuses the shared slot as its target' {
    $localAppData = Join-Path (Join-Path $script:ScratchRoot 'package-adopt-slot') 'localappdata'
    $store = Join-Path $localAppData 'Pluri-Bot'
    New-Item -ItemType Directory -Force $store | Out-Null
    $slot = Join-Path $store 'DLSS5-Bot.cmd'
    # A local engine is adopted into a game copy only, so the slot stays the published release whatever the candidate.
    [IO.File]::WriteAllBytes($slot, $script:CandidateBytes)
    Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $candidatePath = Join-Path $store 'DLSS5-Bot.candidate.cmd'
    [IO.File]::WriteAllBytes($candidatePath, $localBytes)
    $hash = (Get-PluriBotBootstrapIdentity -Bytes $localBytes).Sha256
    $priorOut = [Console]::Out
    $priorError = [Console]::Error
    $output = [IO.StringWriter]::new()
    $errors = [IO.StringWriter]::new()
    try {
        [Console]::SetOut($output)
        [Console]::SetError($errors)
        $code = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action { Invoke-PluriBotBootstrapAdoption -CandidatePath $candidatePath -TargetPath $slot -ExpectedHash $hash }
        $trust = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action { (Read-PluriBotTrustState).Trust }
    }
    finally {
        [Console]::SetOut($priorOut)
        [Console]::SetError($priorError)
    }
    Assert-Dlss5True ($code -eq 6 -and $errors.ToString().Contains('A local engine is adopted into a game copy only')) "Adoption into the slot was not refused with its reason: $code $output $errors"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $script:CandidateBytes) 'A refused slot adoption changed the slot.'
    Assert-Dlss5Equal $trust.LocalEngines.Count 0 'A refused slot adoption wrote a local engine record.'
}

Invoke-Dlss5Case 'package a skipped game-copy update still promotes the slot from a newer stage' {
    $kept = [Text.Encoding]::ASCII.GetBytes("the replaced edit`r`n")
    $update = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $true; BackupSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($kept)) }
    $root = Join-Path $script:ScratchRoot 'package-skip-promotes-slot'
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $packagePath = Join-Path $game 'DLSS5-Bot.cmd'
    $editedBytes = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -Update $update)
    [IO.File]::WriteAllBytes($packagePath, $editedBytes)
    [IO.File]::WriteAllBytes($packagePath + '.bkp', $kept)
    $localAppData = Join-Path $root 'localappdata'
    $store = Join-Path $localAppData 'Pluri-Bot'
    New-Item -ItemType Directory -Force $store | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $store 'DLSS5-Bot.cmd'), $script:CandidateBytes)
    Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $laterBytes = New-Dlss5LaterVersionBytes
    $null = Write-Dlss5StageFixture -MachineDirectory $store -Bytes $laterBytes
    $priorOut = [Console]::Out
    $output = [IO.StringWriter]::new()
    try {
        [Console]::SetOut($output)
        $result = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action {
            $local = Read-PluriBotInstalledBootstrap -Path $packagePath -GamePath

            return Invoke-PluriBotStartupReconciliation -Path $packagePath -Executing $local
        }
    }
    finally { [Console]::SetOut($priorOut) }
    Assert-Dlss5True ($output.ToString().Contains('This copy was edited after an update that replaced an earlier edit') -and -not $result.Reexecute) "The game-copy update was not skipped: $output"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($packagePath)) -Right $editedBytes) 'The skipped game copy was changed.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $store 'DLSS5-Bot.cmd'))) -Right $laterBytes) 'The slot was not promoted from the newer trusted stage.'
}

Invoke-Dlss5Case 'package a skipped update refuses with the full admission remedy' {
    $kept = [Text.Encoding]::ASCII.GetBytes("the replaced edit`r`n")
    $update = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $true; BackupSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($kept)) }
    $root = Join-Path $script:ScratchRoot 'package-skip-admission'
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $packagePath = Join-Path $game 'DLSS5-Bot.cmd'
    # A copy edited again under a pending replaced-edit record, on a machine whose trust records already reach a newer version.
    [IO.File]::WriteAllBytes($packagePath, (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -Update $update)))
    [IO.File]::WriteAllBytes($packagePath + '.bkp', $kept)
    $laterBytes = New-Dlss5LaterVersionBytes
    $localAppData = Join-Path $root 'localappdata'
    $store = Join-Path $localAppData 'Pluri-Bot'
    New-Item -ItemType Directory -Force $store | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $store 'DLSS5-Bot.cmd'), $laterBytes)
    $laterIdentity = Get-PluriBotBootstrapIdentity -Bytes $laterBytes
    Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole @{ $script:LaterVersion = $laterIdentity.Sha256 } -Engine @{ $script:LaterVersion = $laterIdentity.EngineSha256 }
    $message = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action {
        $local = Read-PluriBotInstalledBootstrap -Path $packagePath -GamePath
        try { $null = Invoke-PluriBotStartupReconciliation -Path $packagePath -Executing $local; return '' }
        catch [IO.InvalidDataException] { return $_.Exception.Message }
    }
    Assert-Dlss5True $message.Contains('This copy was edited after an update that replaced an earlier edit') "The skipped update did not refuse with its reason: $message"
    Assert-Dlss5True $message.Contains('older than this machine''s trust records') "The skipped update did not give the full admission remedy: $message"
}

Invoke-Dlss5Case 'package shared AppData copy never runs a diagnosis session' {
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $script:ScratchRoot 'package-slot-diagnosis') -Action {
        $slot = Get-PluriBotStorePath 'DLSS5-Bot.cmd'
        New-Item -ItemType Directory -Force (Split-Path -Parent $slot) | Out-Null
        [IO.File]::WriteAllBytes($slot, $script:CandidateBytes)
        $saved = @{ Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Startup = (Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Console = $script:PluriBotConsole }
        try {
            $script:PluriBotExecutingIdentity = $script:CandidateIdentity
            $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = [pscustomobject]@{ Reason = 'git-unavailable'; Evidence = 'fixture' } }
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('d', 'Enter', 'Escape')
            Assert-Dlss5Equal (Invoke-PluriBotMenu -Path $slot) 0 'The shared copy''s menu did not close on Esc.'
            Assert-Dlss5True (-not ($script:PluriBotConsole.Output -join "`n").Contains('Diagnose')) 'The shared copy offered Diagnose.'
            Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('Copy DLSS5-Bot.cmd elsewhere to use it.') 'The shared copy''s menu did not say to copy the file elsewhere.'
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
            $code = Invoke-PluriBotPackageItem -Path $slot -Request ([pscustomobject]@{ Item = '--internal-diagnose'; Expect = $null; Folder = $null })
            Assert-Dlss5Equal $code 8 'The shared copy ran a headless diagnosis session.'
        }
        finally { $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotStartup = $saved.Startup; $script:PluriBotConsole = $saved.Console }
    }
}

# Runs an in-process package interaction against a game-local copy under an isolated store, with the given keys on a substituted console.
function Invoke-Dlss5PackageInteraction {
    param([Parameter(Mandatory=$true)][string]$Name, [Parameter(Mandatory=$true)][byte[]]$Bytes, [Parameter(Mandatory=$true)][scriptblock]$Action, $Diagnosis = $null)

    $root = Join-Path $script:ScratchRoot $Name
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $packagePath = Join-Path $game 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($packagePath, $Bytes)
    $saved = @{ Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Startup = (Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Console = $script:PluriBotConsole; Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue) }
    # Invoke-Dlss5WithLocalAppData has its own Action parameter, which would shadow this one inside the block below.
    $interaction = $Action
    try {
        return Invoke-Dlss5WithLocalAppData -Path (Join-Path $root 'localappdata') -Action {
            New-Item -ItemType Directory -Force (Get-PluriBotStorePath) | Out-Null
            $script:PluriBotExecutingEngineSha256 = $script:CandidateIdentity.EngineSha256
            $script:PluriBotExecutingIdentity = Get-PluriBotBootstrapIdentity -Bytes $Bytes -Strict
            $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = $Diagnosis }

            return & $interaction $packagePath $game
        }
    }
    finally { $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotStartup = $saved.Startup; $script:PluriBotConsole = $saved.Console; $script:PluriBotExecutingEngineSha256 = $saved.Engine }
}

Invoke-Dlss5Case 'package box offers the release''s mission after an engine-only update, and Take keeps the edit as the .bkp' {
    $edit = [ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }
    $offered = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $false; BackupSha256 = $null; KeptMission = $true; OfferedMissionHash = $script:CandidateIdentity.MissionSha256 }
    # The update left a local engine, so the engine changed at the same engine version, and its record names the engine backup.
    $game = Join-Path $script:ScratchRoot 'package-box-engine-only'
    New-Item -ItemType Directory -Force $game | Out-Null
    $path = Join-Path $game 'DLSS5-Bot.cmd'
    $localPackage = New-Dlss5LocalEngineBytes -Bytes $script:CandidateBytes
    [IO.File]::WriteAllBytes((Get-PluriBotEngineBackupPath $path), $localPackage)
    # FromPair primes both halves: the copy before the update ran a local engine and held the edited mission the update kept. The
    # what's-changed case primes only the engine half, because its copy's mission was unedited.
    $quiet = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromPair = ([string]$script:CandidateVersion + "'-1'"); FromMissionHash = ('e' * 64); FromSha256 = ('d' * 64); ReplacedEdit = $false; BackupSha256 = $null; KeptMission = $true; OfferedMissionHash = $null; EngineBackupSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($localPackage)) }
    # Known notes for each half: the engine changed, so the box shows the engine's notes, and the kept mission is the user's own, so the
    # box never shows its notes.
    $project = $script:PackageUtf8.GetString($script:CandidateIdentity.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    $project['release_notes'] = @('A kept mission note the box must not show.')
    $editWithNotes = [ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65); 'PROJECT.json' = $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline) }
    $saved = @{ Console = $script:PluriBotConsole; Notes = $script:PluriBotReleaseNotesByVersion }
    try {
        $script:PluriBotReleaseNotesByVersion = [ordered]@{ ([int]$script:PluriBotEngineVersion) = [string[]]@('An engine note for the box.') }
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Write-PluriBotChangesBox -Identity (Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $editWithNotes -State (New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash ('e' * 64) -Update $quiet))) -Path $path
        $text = $script:PluriBotConsole.Output -join "`n"
        Assert-Dlss5True ($text.Contains('Updated the engine from v' + $quiet.FromPair + ' to ') -and $text.Contains('Your edited mission was kept.') -and $text.Contains('The release did not change the mission your edit replaced.') -and -not $text.Contains('THE MISSION CHANGED')) "The box did not describe an engine-only update without an offer: $text"
        Assert-Dlss5True $text.Contains('The local package this update replaced is kept as ' + (Get-PluriBotEngineBackupPath $path) + '.') "The box did not name the engine backup that holds the local package: $text"
        Assert-Dlss5True ($text.Contains('  Release notes for engine version ' + $script:PluriBotEngineVersion + ':') -and $text.Contains('    - An engine note for the box.')) "The box did not show the changed engine's notes: $text"
        Assert-Dlss5True (-not $text.Contains('Release notes for the dlss5 mission') -and -not $text.Contains('A kept mission note the box must not show.')) "The box showed the notes of the kept mission: $text"
    }
    finally { $script:PluriBotConsole = $saved.Console; $script:PluriBotReleaseNotesByVersion = $saved.Notes }
    $bytes = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $edit -State (New-Dlss5StateLines -MissionEdited $true -Update $offered)
    $result = Invoke-Dlss5PackageInteraction -Name 'package-take-mission' -Bytes $bytes -Action {
        param($PackagePath, $Game)
        $slot = Get-PluriBotStorePath 'DLSS5-Bot.cmd'
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
        # With no shared copy holding the offered mission, Take refuses and changes nothing.
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('m', 'Enter', 'q', 'Enter')
        $null = Invoke-PluriBotMenu -Path $PackagePath
        $refusal = $script:PluriBotConsole.Output -join "`n"
        $unchanged = Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($PackagePath)) -Right $bytes
        [IO.File]::WriteAllBytes($slot, $script:CandidateBytes)
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('m', 'Enter', 'q', 'Enter')
        $null = Invoke-PluriBotMenu -Path $PackagePath

        return [pscustomobject]@{ Refusal = $refusal; Unchanged = $unchanged; Text = ($script:PluriBotConsole.Output -join "`n"); After = [IO.File]::ReadAllBytes($PackagePath); Backup = [IO.File]::ReadAllBytes($PackagePath + '.bkp'); Path = $PackagePath }
    }
    Assert-Dlss5True ($result.Refusal.Contains('Take the release''s mission') -and $result.Refusal.Contains('the mission your edit replaced is not known')) "The box did not offer the release's mission with an unknown replaced mission: $($result.Refusal)"
    Assert-Dlss5True ($result.Refusal.Contains('not available from the shared AppData copy any more') -and $result.Unchanged) "Take without the offered mission in the shared copy did not refuse, or changed the copy: $($result.Refusal)"
    $after = Get-PluriBotBootstrapIdentity -Bytes $result.After -Strict
    Assert-Dlss5True ($after.PublishedSha256 -ceq $script:CandidateIdentity.Sha256 -and -not $after.State.MissionEdited -and $null -eq $after.State.Update -and -not $after.State.Armed -and (Get-PluriBotStateRecords $after.State).Count -eq 0) 'Take did not leave the published form, disarmed, without a record.'
    Assert-Dlss5True ((Test-PluriBotByteEquality -Left $result.Backup -Right $bytes) -and $result.Text.Contains('Took the release''s mission')) "Take did not keep the edited file as the .bkp: $($result.Text)"
}

Invoke-Dlss5Case 'package Take refuses when Git tracks the .bkp of an untracked copy' {
    $fixture = New-Dlss5GitFixture 'package-take-tracked-backup'
    $offered = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $false; BackupSha256 = $null; KeptMission = $true; OfferedMissionHash = $script:CandidateIdentity.MissionSha256 }
    $bytes = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true -Update $offered)
    $backup = [Text.Encoding]::ASCII.GetBytes("a committed backup`r`n")
    [IO.File]::WriteAllBytes($fixture.Backup, $backup)
    [void](Invoke-Dlss5Git -Repository $fixture.Root add -- 'Game/DLSS5-Bot.cmd.bkp')
    [void](Invoke-Dlss5Git -Repository $fixture.Root commit -m 'test: track only the backup')
    [IO.File]::WriteAllBytes($fixture.Updater, $bytes)
    $localAppData = Join-Path $fixture.Root 'LocalAppData'
    $store = Join-Path $localAppData 'Pluri-Bot'
    Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    [IO.File]::WriteAllBytes((Join-Path $store 'DLSS5-Bot.cmd'), $script:CandidateBytes)
    $saved = @{ Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Startup = (Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue) }
    try {
        $message = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action {
            $script:PluriBotExecutingEngineSha256 = $script:CandidateIdentity.EngineSha256
            $script:PluriBotExecutingIdentity = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
            $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = $null }
            try { Invoke-PluriBotTakeReleaseMission -Path $fixture.Updater -ExpectMission $script:PluriBotExecutingIdentity.MissionSha256 -Offered $script:CandidateIdentity.MissionSha256; return '' }
            catch [InvalidOperationException] { return $_.Exception.Message }
        }
    }
    finally { $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotStartup = $saved.Startup; $script:PluriBotExecutingEngineSha256 = $saved.Engine }
    Assert-Dlss5True $message.Contains('Git tracks that .bkp file') "Take beside a tracked .bkp did not refuse: $message"
    Assert-Dlss5True ((Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Updater)) -Right $bytes) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Backup)) -Right $backup)) 'A refused Take changed the copy or the tracked .bkp.'
}

Invoke-Dlss5Case 'package reconciliation decisions cover continue, coexistence, the malformed slot and promotion answers' {
    $published = $script:CandidateIdentity
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $published.Sha256 }).Trust
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true)) -Strict
    $armed = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true)) -Strict
    $decide = { param($Local, $Canonical = $null, [switch]$Malformed, $Approval = $null) Get-PluriBotReconciliationDecision -Executing $Local -Local $Local -Canonical $Canonical -Stage $null -Trust $trust -CanonicalMalformed:$Malformed -Approval $Approval }
    $decision = & $decide $edited
    Assert-Dlss5Equal $decision.Action 'continue' 'An edited copy with no slot did not continue.'
    $decision = & $decide $published
    Assert-Dlss5Equal $decision.Action 'seed' 'An unedited recorded release with no slot did not seed it.'
    # A copy without a release record never fills the slot; it is only asked about its engine.
    Assert-Dlss5Equal (Get-PluriBotReconciliationDecision -Executing $published -Local $published -Canonical $null -Stage $null -Trust (New-Dlss5TrustFixture).Trust -Approval $null).Action 'prompt-engine' 'A copy without a release record was offered the slot.'
    $fresh = (New-Dlss5TrustFixture).Trust
    $decideFresh = { param($Approval) Get-PluriBotReconciliationDecision -Executing $edited -Local $edited -Canonical $null -Stage $null -Trust $fresh -Approval $Approval }
    Assert-Dlss5Equal (& $decideFresh $null).Action 'prompt-engine' 'An edited copy on a fresh machine was trusted on first use without being asked.'
    Assert-Dlss5Throws { $null = & $decideFresh $false } ([IO.InvalidDataException]) 'A declined engine question on a fresh machine did not refuse.'
    $decision = & $decideFresh $true
    Assert-Dlss5True ($decision.Action -ceq 'continue' -and $decision.Scope -ceq 'full') 'An approved engine question on a fresh machine did not continue to first-use admission.'
    # A slot of the same version whose trust records were lost asks the same question.
    $sameVersion = Get-PluriBotReconciliationDecision -Executing $edited -Local $edited -Canonical $published -Stage $null -Trust $fresh -Approval $null
    Assert-Dlss5Equal $sameVersion.Action 'prompt-engine' 'An edited copy beside a same-version slot without trust records was trusted on first use without being asked.'
    Assert-Dlss5Throws { $null = Get-PluriBotReconciliationDecision -Executing $edited -Local $edited -Canonical $published -Stage $null -Trust $fresh -Approval $false } ([IO.InvalidDataException]) 'A declined engine question beside a same-version slot did not refuse.'
    # A copy whose own release is the slot's coexists with it whatever its state or mission; an edited copy without a verified own release
    # compares only the engine half, so it takes the slot's release at its own engine version.
    $pair = [string]$script:CandidateVersion + '-' + [string]$published.MissionVersion
    $editedOwn = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease $pair)) -Strict
    foreach ($local in @($armed, $editedOwn)) {
        $decision = & $decide $local $published
        Assert-Dlss5Equal $decision.Action 'continue' 'An equal-release copy differing in state or mission did not coexist with the slot.'
    }
    Assert-Dlss5Equal (& $decide $edited $published).Action 'adopt' 'An edited copy without a verified own release did not take the slot''s release at its engine version.'
    $decision = & $decide $published -Malformed
    Assert-Dlss5True ($decision.Action -ceq 'disabled' -and $decision.Scope -ceq 'executing-only') 'A malformed slot did not limit admission to the executing copy.'
    Assert-Dlss5Throws { $null = & $decide $edited -Malformed } ([IO.InvalidDataException]) 'A malformed slot authorized an edited copy without an engine entry.'
    $later = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5LaterVersionBytes)
    # A newer copy without a release record is asked only about its engine; with one, about filling the slot.
    Assert-Dlss5Equal (& $decide $later $published).Action 'prompt-engine' 'A newer copy without a release record was offered the slot.'
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $published.Sha256; $script:LaterVersion = $later.Sha256 }).Trust
    Assert-Dlss5Equal (& $decide $later $published).Action 'prompt' 'A newer recorded release over the slot was not asked about.'
    $declined = & $decide $later $published -Approval $false
    Assert-Dlss5True ($declined.Action -ceq 'continue' -and $declined.Scope -ceq 'derive') 'A declined promotion of a recorded release did not continue on its derived engine.'
    $decision = & $decide $later $published -Approval $true
    Assert-Dlss5Equal $decision.Action 'promote-local' 'An approved promotion did not promote the local copy.'
}

Invoke-Dlss5Case 'package concurrent adoption accepts a game-local file with a state section' {
    $laterBytes = New-Dlss5LaterVersionBytes
    $laterPublished = Get-PluriBotBootstrapIdentity -Bytes $laterBytes
    $laterArmed = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $laterBytes -State (New-Dlss5StateLines -Armed $true))
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; $script:LaterVersion = $laterPublished.Sha256 }).Trust
    Assert-Dlss5Equal (Assert-PluriBotExecutingLocalIdentity -Executing $script:CandidateIdentity -Local $laterArmed -Canonical $laterPublished -Trust $trust) 'adopted' 'A newer game-local copy with a state section was not accepted as concurrently adopted.'
    $armed = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true))
    Assert-Dlss5Equal (Assert-PluriBotExecutingLocalIdentity -Executing $script:CandidateIdentity -Local $armed -Canonical $null -Trust $trust) 'sections' 'A section-only change by another window was not re-captured.'
    $untrusted = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
    Assert-Dlss5Throws { $null = Assert-PluriBotExecutingLocalIdentity -Executing $script:CandidateIdentity -Local $laterArmed -Canonical $laterPublished -Trust $untrusted } ([IO.InvalidDataException]) 'An untrusted newer game-local copy was accepted.'
}

Invoke-Dlss5Case 'package first-use admission records the engine and the history it is entitled to, never a release' {
    # A DLSS copy adds to the DLSS history only with a verified own release; a copy of another mission always adds to its own.
    $pair = [string]$script:CandidateVersion + '-' + [string]$script:CandidateIdentity.MissionVersion
    $cases = [ordered]@{
        'published' = [pscustomobject]@{ Bytes = $script:CandidateBytes; Mission = 'dlss5'; History = $false }
        'edited' = [pscustomobject]@{ Bytes = (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true)); Mission = 'dlss5'; History = $false }
        'edited-own-release' = [pscustomobject]@{ Bytes = (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease $pair)); Mission = 'dlss5'; History = $true }
        'plain' = [pscustomobject]@{ Bytes = (New-Dlss5PlainPackageBytes); Mission = 'hello-world'; History = $true }
    }
    # A store holding neither record admits on first use. The engine writes the engine record and the history entry it is entitled to in one
    # write, but other writers leave one without the other: an edited DLSS copy's first use records only the engine, and a local engine's
    # copy records only the history entry. Such a store gets the missing record from the admission that finds it owed.
    foreach ($seed in @('empty', 'engine-only', 'history-only')) {
        foreach ($kind in $cases.Keys) {
            $case = $cases[$kind]
            $result = Invoke-Dlss5PackageInteraction -Name ('package-record-' + $kind + '-' + $seed) -Bytes $case.Bytes -Action {
                param($PackagePath)
                if ($seed -ceq 'engine-only') { Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 } -History @{} }
                if ($seed -ceq 'history-only') { Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -History @{ ($case.Mission) = @([int]$script:CandidateVersion) } }
                $before = (Read-PluriBotTrustState).Trust
                $identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath))
                $lock = Enter-PluriBotBootstrapLock
                try { $admission = Invoke-PluriBotEngineAdmission -Identity $identity -State (Read-PluriBotSharedBootstrapState) }
                finally { Exit-PluriBotBootstrapLock $lock }

                return [pscustomobject]@{ Before = $before; Admission = $admission; Trust = (Read-PluriBotTrustState).Trust }
            }
            $label = "the $kind copy over a store with $seed records"
            $heldBefore = $result.Before.MissionEngines.ContainsKey($case.Mission) -and $result.Before.MissionEngines[$case.Mission].Contains([int]$script:CandidateVersion)
            Assert-Dlss5True (($result.Before.EngineEntries.ContainsKey([int]$script:CandidateVersion) -eq ($seed -ceq 'engine-only')) -and ($heldBefore -eq ($seed -ceq 'history-only'))) "The store for $label did not hold what the case seeded."
            $expected = if ($seed -ceq 'engine-only') { 'trusted' } else { 'first-use' }
            Assert-Dlss5Equal $result.Admission $expected "The admission of $label was $($result.Admission)."
            $trust = $result.Trust
            Assert-Dlss5Equal $trust.EngineEntries[$script:CandidateVersion] $script:CandidateIdentity.EngineSha256 "The engine entry is missing after $label."
            Assert-Dlss5Equal $trust.Releases.Count 0 "The admission of $label recorded a release."
            $held = $trust.MissionEngines.ContainsKey($case.Mission) -and $trust.MissionEngines[$case.Mission].Contains([int]$script:CandidateVersion)
            Assert-Dlss5Equal $held ($case.History -or $seed -ceq 'history-only') "The admission of $label got its mission history wrong."
        }
    }
}

Invoke-Dlss5Case 'package a marked build writes trust only in a store with the test-store marker' {
    Invoke-Dlss5PackageInteraction -Name 'package-marker-gate' -Bytes $script:CandidateDevBytes -Action {
        param($PackagePath)
        $identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath))
        Assert-Dlss5Equal $identity.Mark 'dev' 'The package is not the marked build this case needs.'
        Remove-Item -LiteralPath (Get-PluriBotStorePath 'test-store.marker') -Force
        $saved = @{ Identity = $script:PluriBotExecutingIdentity; Engine = $script:PluriBotExecutingEngineSha256 }
        $lock = Enter-PluriBotBootstrapLock
        try {
            $script:PluriBotExecutingEngineSha256 = $identity.EngineSha256
            $script:PluriBotExecutingIdentity = $identity
            $message = ''
            try { Write-PluriBotEngineTrust $identity } catch [IO.InvalidDataException] { $message = $_.Exception.Message }
            Assert-Dlss5True $message.Contains('writes trust only in an isolated test store') "A marked build wrote trust in a store without the marker: $message"
            Assert-Dlss5Equal (Read-PluriBotTrustState).Trust.EngineEntries.Count 0 'The refused trust write wrote a record.'
            # A marked build records no release either, not even for unmarked release bytes it fetched.
            $message = ''
            $release = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes)
            try { Write-PluriBotReleaseTrust $release } catch [IO.InvalidDataException] { $message = $_.Exception.Message }
            Assert-Dlss5True $message.Contains('writes trust only in an isolated test store') "A marked build recorded a release in a store without the marker: $message"
            Assert-Dlss5Equal (Read-PluriBotTrustState).Trust.Releases.Count 0 'The refused release write wrote a record.'
            # A local build's own record is the trust it gets in the real store, so it is written without the marker.
            $localBuild = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5LocalEngineBytes $script:CandidateBytes)
            $script:PluriBotExecutingIdentity = $localBuild
            $script:PluriBotExecutingEngineSha256 = $localBuild.EngineSha256
            Write-PluriBotLocalEngineTrust $localBuild
            Assert-Dlss5Equal (Read-PluriBotTrustState).Trust.LocalEngines[$localBuild.EngineSha256] ([int]$localBuild.Version) 'A local build did not write its local-engine record in a store without the marker.'
            # A local build also records a release without the marker, as its update worker does for a release it fetched and verified, while
            # the dev build above was refused. The case writes the record directly from local bytes.
            Write-PluriBotReleaseTrust $release
            Assert-Dlss5Equal (Read-PluriBotTrustState).Trust.Releases[(Get-PluriBotPairKey $release)] $release.PublishedSha256 'A local build did not record a fetched release in a store without the marker.'
            $script:PluriBotExecutingIdentity = $identity
            $script:PluriBotExecutingEngineSha256 = $identity.EngineSha256
            # The same bytes without the mark, as a release carries them, write their trust anywhere.
            $released = $identity.PSObject.Copy()
            $released.Mark = $null
            $script:PluriBotExecutingIdentity = $released
            Write-PluriBotEngineTrust $released
            Assert-Dlss5Equal (Read-PluriBotTrustState).Trust.EngineEntries[[int]$identity.Version] $identity.EngineSha256 'An unmarked build did not write its trust.'
        }
        finally { Exit-PluriBotBootstrapLock $lock; $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotExecutingEngineSha256 = $saved.Engine }
    }
}

Invoke-Dlss5Case 'package own release is set at the first content write and carried by later writes and updates' {
    $pair = [string]$script:CandidateVersion + '-' + [string]$script:CandidateIdentity.MissionVersion
    # The STATE record holds a pair or none, and nothing else.
    foreach ($value in @($pair, 'none')) {
        $state = ConvertFrom-PluriBotStateBody (New-Dlss5StateLines -MissionEdited $true -OwnRelease $value)
        Assert-Dlss5Equal $state.OwnRelease $value "The own release $value did not round trip."
    }
    foreach ($bad in @('1', '0-1', '1-0', 'None', '1-2147483648')) {
        Assert-Dlss5Throws { $null = ConvertFrom-PluriBotStateBody @('state_schema: 1', 'armed: false', 'mission_edited: true', ('own_release: ' + $bad)) } ([FormatException]) "A malformed own release was accepted: $bad"
    }
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $script:ScratchRoot 'package-own-release\localappdata') -Action {
        # Without a release record the copy has no verified own DLSS release; with one, its first write records the pair it embeds.
        Assert-Dlss5Equal (Get-PluriBotMissionEditState $script:CandidateIdentity).OwnRelease 'none' 'An unverified copy recorded a pair as its own release.'
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -History @{}
        Assert-Dlss5Equal (Get-PluriBotMissionEditState $script:CandidateIdentity).OwnRelease $pair 'A verified copy''s first write did not record its own release.'
        # A later write keeps the record, and a write that turns another mission into a DLSS one records none.
        $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease '1-7'))
        Assert-Dlss5Equal (Get-PluriBotMissionEditState $edited).OwnRelease '1-7' 'A later write did not keep the own release.'
        $plain = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes (New-Dlss5PlainPackageBytes) -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease 'none'))
        Assert-Dlss5Equal (Get-PluriBotMissionEditState $plain -NewMissionId 'dlss5').OwnRelease 'none' 'A write that made another mission a DLSS one kept another value.'
        Assert-Dlss5Equal (Get-PluriBotMissionEditState $plain).OwnRelease 'none' 'A write that kept another mission changed its record.'
        # An update that keeps an edited mission makes a recorded release it applied the copy's own; an applied candidate without a release
        # record, as adoption applies, leaves the copy's own release as it was; a whole-file update drops the record.
        $edit = [ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }
        $local = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $edit -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease 'none'))
        $later = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5LaterVersionBytes)
        foreach ($own in @('none', $pair)) {
            $copy = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $edit -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease $own))
            $unrecorded = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $copy -Chosen $later -Trust (Read-PluriBotTrustState).Trust)
            Assert-Dlss5Equal $unrecorded.State.OwnRelease $own "An applied candidate without a release record replaced the own release $own."
        }
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:LaterVersion = $later.Sha256 } -History @{}
        $trust = (Read-PluriBotTrustState).Trust
        $kept = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $local -Chosen $later -Trust $trust)
        Assert-Dlss5Equal $kept.State.OwnRelease ([string]$script:LaterVersion + '-' + [string]$later.MissionVersion) 'An engine-only update did not record the release it applied.'
        $whole = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $script:CandidateIdentity -Chosen $later -Trust $trust)
        Assert-Dlss5Equal $whole.State.OwnRelease $null 'A whole-file update kept an own-release record.'
        # A local draft edited before any release reached it, so recorded without a verified own release, is offered the mission of a recorded
        # release one mission version above its own pair.
        $draft = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files $edit -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease 'none'))
        $genuine = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = ([int]$script:CandidateIdentity.MissionVersion + 1) })
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ (Get-PluriBotPairKey $genuine) = $genuine.Sha256 } -History @{}
        $offered = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $draft -Chosen $genuine -Trust (Read-PluriBotTrustState).Trust)
        Assert-Dlss5True ($offered.State.Update.KeptMission -and $offered.State.Update.OfferedMissionHash -ceq $genuine.MissionSha256 -and $offered.MissionSha256 -ceq $draft.MissionSha256) 'A local draft edited before its genuine release was not offered that release''s mission.'
    }
}

Invoke-Dlss5Case 'package an open promotion question survives another window''s state write' {
    Invoke-Dlss5PackageInteraction -Name 'package-approval-stamp' -Bytes $script:CandidateBytes -Action {
        $state = Read-PluriBotSharedBootstrapState
        $laterBytes = New-Dlss5LaterVersionBytes
        $later = Get-PluriBotBootstrapIdentity -Bytes $laterBytes
        $stamp = Get-PluriBotApprovalStamp -Local $later -State $state
        $armed = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $laterBytes -State (New-Dlss5StateLines -Armed $true))
        Assert-Dlss5Equal (Get-PluriBotApprovalStamp -Local $armed -State $state) $stamp 'A state-only write reset an open promotion question.'
        $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $laterBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }))
        Assert-Dlss5True ((Get-PluriBotApprovalStamp -Local $edited -State $state) -cne $stamp) 'A mission edit kept an open promotion question.'
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }
        Assert-Dlss5True ((Get-PluriBotApprovalStamp -Local $later -State (Read-PluriBotSharedBootstrapState)) -cne $stamp) 'A shared trust change kept an open promotion question.'
    }
}

Invoke-Dlss5Case 'package update box for an unknown published mission' {
    $unknown = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Update ([pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $false })))
    $saved = $script:PluriBotConsole
    try {
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Write-PluriBotChangesBox -Identity $unknown -Path 'C:\Games\X\DLSS5-Bot.cmd'
        Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('Whether the mission changed is unknown') 'The box did not say that the previous mission is unknown.'
    }
    finally { $script:PluriBotConsole = $saved }
}

Invoke-Dlss5Case 'package a legacy adoption target is refused as a legacy package' {
    $root = Join-Path $script:ScratchRoot 'package-legacy-target'
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $targetPath = Join-Path $game 'DLSS5-Bot.cmd'
    foreach ($version in $script:LegacyFixtures.Keys) {
        [IO.File]::WriteAllBytes($targetPath, [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot $script:LegacyFixtures[$version])))
        $message = Invoke-Dlss5WithLocalAppData -Path (Join-Path $root 'localappdata') -Action {
            try { $null = Read-PluriBotInstalledBootstrap -Path $targetPath -GamePath; $null }
            catch [FormatException] { $_.Exception.Message }
        }
        Assert-Dlss5Equal $message $script:PluriBotLegacyPackageMessage "A legacy v$version adoption target was not refused as a legacy package."
    }
}

Invoke-Dlss5Case 'package blocks a legacy stage and a stage that is not a clean DLSS package' {
    $legacyBytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot $script:LegacyFixtures['67']))
    $laterBytes = New-Dlss5LaterVersionBytes
    $cases = [ordered]@{
        'legacy' = [pscustomobject]@{ Bytes = $legacyBytes; Kind = 'blocked'; Reason = $script:PluriBotLegacyPackageMessage; LegacyVersion = 67 }
        'armed' = [pscustomobject]@{ Bytes = (New-Dlss5PackageVariant -Bytes $laterBytes -State (New-Dlss5StateLines -Armed $true)); Kind = 'blocked'; Reason = 'The staged file is not a DLSS package in published form.'; LegacyVersion = 0 }
        'plain' = [pscustomobject]@{ Bytes = (New-Dlss5PackageVariant -Bytes $laterBytes -Files ([ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes('{"mission_id":"hello-world","rerun":false}') })); Kind = 'blocked'; Reason = 'The staged file is not a DLSS package in published form.'; LegacyVersion = 0 }
        'unknown project key' = [pscustomobject]@{ Bytes = (New-Dlss5PackageVariant -Bytes $laterBytes -Files ([ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes('{"mission_id":"dlss5","mission_version":1,"rerun":true,"approval_mode":"manual"}' + $script:PackageNewline) })); Kind = 'trusted'; Reason = $null; LegacyVersion = 0 }
    }
    foreach ($name in $cases.Keys) {
        $case = $cases[$name]
        $stage = Invoke-Dlss5PackageInteraction -Name ('package-stage-' + $name.Replace(' ', '-')) -Bytes $script:CandidateBytes -Action {
            # A legacy stage is written without legacy trust, which this engine never reads.
            $null = Write-Dlss5StageFixture -MachineDirectory (Get-PluriBotStorePath) -Bytes $case.Bytes -LegacyVersion $case.LegacyVersion -Untrusted:($case.LegacyVersion -gt 0)

            return (Read-PluriBotSharedBootstrapState).Stage
        }
        Assert-Dlss5Equal $stage.Kind $case.Kind "The $name stage was classified wrongly."
        Assert-Dlss5Equal $stage.Reason $case.Reason "The $name stage gave the wrong reason."
    }
}

Invoke-Dlss5Case 'package build refuses a release candidate its engine source does not hold, before writing a package' {
    # live-input: the build reads this repository's pin, mission and Git state, which the baseline's inputs do not track.
    # A throwaway Pluri-Bot tree with an engine folder; every refusal comes before the engine is joined, so it needs no engine source.
    $tree = Join-Path $script:ScratchRoot 'package-release-candidate-tree'
    $null = New-Item -ItemType Directory -Force (Join-Path $tree 'engine'), (Join-Path $tree 'tools'), (Join-Path $tree 'docs')
    [IO.File]::WriteAllText((Join-Path $tree '.gitignore'), "*.ignored`r`n")
    foreach ($name in @('engine\source.txt', 'tools\tool.txt', 'docs\notes.txt')) { [IO.File]::WriteAllText((Join-Path $tree $name), "one`r`n") }
    $git = { param([string[]]$Arguments) $text = (& git -C $tree -c user.name=suite -c user.email=suite@example.invalid -c commit.gpgsign=false @Arguments 2>&1 | Out-String); if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $text" }; $text.Trim() }
    $null = & $git @('init', '--quiet')
    $null = & $git @('add', '-A')
    $null = & $git @('commit', '--quiet', '-m', 'first')
    $first = & $git @('rev-parse', 'HEAD')
    [IO.File]::WriteAllText((Join-Path $tree 'engine\source.txt'), "two`r`n")
    $null = & $git @('commit', '--quiet', '-am', 'second')
    $output = Join-Path $script:ScratchRoot 'package-release-candidate-output'
    $build = {
        param([string[]]$Arguments)
        $text = ConvertTo-Dlss5UnwrappedText (& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tools\Build-Package.ps1') -OutputDirectory $output @Arguments 2>&1 | Out-String)

        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = $text }
    }
    $cases = [ordered]@{
        'a candidate without a tree' = @({ }, @('-ReleaseCandidate', 'HEAD'), 'applies only with -PluriBotTree')
        'a candidate that names no commit' = @({ }, @('-PluriBotTree', $tree, '-ReleaseCandidate', 'no-such-commit'), 'does not name a commit')
        'a candidate other than HEAD' = @({ }, @('-PluriBotTree', $tree, '-ReleaseCandidate', $first), 'the tree is clean.')
        'a changed engine file' = @({ [IO.File]::WriteAllText((Join-Path $tree 'engine\source.txt'), "changed`r`n") }, @('-PluriBotTree', $tree, '-ReleaseCandidate', 'HEAD'), 'the tree is dirty')
        'an ignored file in the tools folder' = @({ & $git @('checkout', '--quiet', '--', 'engine'); [IO.File]::WriteAllText((Join-Path $tree 'tools\scratch.ignored'), "x`r`n") }, @('-PluriBotTree', $tree, '-ReleaseCandidate', 'HEAD'), 'the tree is dirty')
    }
    # A previous build's outputs stand in the output folder, and every refusal must leave them as they were.
    $null = New-Item -ItemType Directory -Force $output
    $previous = [ordered]@{ 'DLSS5-Bot.cmd' = "previous package`r`n"; 'DLSS5-Bot.cmd.sha256' = "previous hash`r`n"; 'build-record.json' = "{}`r`n" }
    foreach ($file in $previous.Keys) { [IO.File]::WriteAllText((Join-Path $output $file), $previous[$file]) }
    foreach ($name in $cases.Keys) {
        $null = & $cases[$name][0]
        $result = & $build ([string[]]$cases[$name][1])
        Assert-Dlss5True ($result.ExitCode -ne 0 -and $result.Text.Contains($cases[$name][2])) "The build did not refuse $name for its reason: $($result.Text)"
        foreach ($file in $previous.Keys) { Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $output $file))) $previous[$file] "The build refused $name but changed the previous $file." }
    }
    # A change outside what joining reads leaves the tree clean, so the build gets past the candidate check and fails only at the join,
    # which this throwaway tree cannot run.
    Remove-Item -LiteralPath (Join-Path $tree 'tools\scratch.ignored')
    [IO.File]::WriteAllText((Join-Path $tree 'docs\notes.txt'), "changed`r`n")
    $outside = & $build @('-PluriBotTree', $tree, '-ReleaseCandidate', 'HEAD')
    Assert-Dlss5True ($outside.ExitCode -ne 0 -and -not $outside.Text.Contains('the tree is dirty') -and $outside.Text.Contains('Join-Engine.ps1')) "A change outside engine/ and tools/ counted as dirty, or the build failed elsewhere: $($outside.Text)"
}

Invoke-Dlss5Case 'package build from a tree is the dev kind, a clean candidate the unmarked release kind, each recording its sources' {
    # live-input: the build reads this repository's mission, tools and Git state, which the baseline's inputs do not track.
    # A throwaway Pluri-Bot tree whose join script writes the candidate's engine form, so the build runs the real assembly of this repository's
    # mission. The output folder's name holds a space and %PATH%, which cmd would expand if a path reached its command line as text.
    $tree = Join-Path $script:ScratchRoot 'package-build-kind-tree'
    $null = New-Item -ItemType Directory -Force (Join-Path $tree 'engine'), (Join-Path $tree 'tools')
    [IO.File]::WriteAllBytes((Join-Path $tree 'engine\engine.cmd'), (ConvertTo-PluriBotEngineFormBytes $script:CandidateBytes))
    [IO.File]::WriteAllText((Join-Path $tree 'tools\Join-Engine.ps1'), "param([string]`$Output)`r`n[IO.File]::WriteAllBytes(`$Output, [IO.File]::ReadAllBytes((Join-Path `$PSScriptRoot '..\engine\engine.cmd')))`r`n")
    $git = { param([string[]]$Arguments) $text = (& git -C $tree -c user.name=suite -c user.email=suite@example.invalid -c commit.gpgsign=false @Arguments 2>&1 | Out-String); if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $text" }; $text.Trim() }
    $null = & $git @('init', '--quiet')
    $null = & $git @('add', '-A')
    $null = & $git @('commit', '--quiet', '-m', 'engine')
    $treeCommit = & $git @('rev-parse', 'HEAD')
    $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $repositoryCommit = (& git -C $repository rev-parse HEAD | Out-String).Trim()
    $repositoryClean = @(& git -C $repository status --porcelain --untracked-files=all --ignored -- mission-dlss5 engine tools).Count -eq 0
    $output = Join-Path $script:ScratchRoot 'package build %PATH% output'
    foreach ($kind in @('dev', 'release')) {
        $arguments = @('-PluriBotTree', $tree) + $(if ($kind -ceq 'release') { @('-ReleaseCandidate', $treeCommit) } else { @() })
        $text = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tools\Build-Package.ps1') -OutputDirectory $output @arguments 2>&1 | Out-String)
        Assert-Dlss5Equal $LASTEXITCODE 0 "The $kind build failed: $text"
        $identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes((Join-Path $output 'DLSS5-Bot.cmd'))) -Strict
        Assert-Dlss5Equal $identity.Mark $(if ($kind -ceq 'release') { $null } else { 'dev' }) "The $kind build carries the wrong build mark."
        Assert-Dlss5True ($identity.EngineSha256 -ceq $script:CandidateIdentity.EngineSha256 -and $identity.Sha256 -ceq $identity.PublishedSha256) "The $kind build is not a published package of the tree's engine."
        $record = Get-Content -LiteralPath (Join-Path $output 'build-record.json') -Raw | ConvertFrom-Json
        Assert-Dlss5True ($record.package_kind -ceq $kind -and $record.package_sha256 -ceq $identity.Sha256 -and $record.commit -ceq $repositoryCommit -and $record.source_clean -eq $repositoryClean) "The $kind build record does not name its kind, package and this repository's sources: $($record | ConvertTo-Json -Compress)"
        $expectedCandidate = if ($kind -ceq 'release') { $treeCommit } else { $null }
        Assert-Dlss5True ($record.engine_source.kind -ceq 'tree' -and $record.engine_source.commit -ceq $treeCommit -and $record.engine_source.clean -eq $true -and $record.engine_source.release_candidate -ceq $expectedCandidate) "The $kind build record does not name the tree: $($record.engine_source | ConvertTo-Json -Compress)"
        Assert-Dlss5Equal ([IO.File]::ReadAllText((Join-Path $output 'DLSS5-Bot.cmd.sha256'))) ($identity.Sha256 + "  DLSS5-Bot.cmd`n") "The $kind build's checksum file does not name its package."
    }
}

Invoke-Dlss5Case 'package pin update refuses a release whose tag names another engine version, before writing the pin' {
    # live-input: the pin update reads this repository's mission and vendored engine, which the baseline's inputs do not track.
    # The release's files as a download writes them: the candidate's engine form and the SHA-256 the release publishes for it, under a tag
    # one version above the engine's own.
    $download = Join-Path $script:ScratchRoot 'package-pin-tag'
    $null = New-Item -ItemType Directory -Force $download
    $form = ConvertTo-PluriBotEngineFormBytes $script:CandidateBytes
    [IO.File]::WriteAllBytes((Join-Path $download 'engine.cmd'), $form)
    [IO.File]::WriteAllText((Join-Path $download 'engine.cmd.sha256'), [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($form)) + "  engine.cmd`n")
    # The tool runs against a scratch copy of this repository's mission and engine files, so a regression that wrote the pin cannot reach the
    # working checkout.
    $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $root = Join-Path $script:ScratchRoot 'package-pin-root'
    $null = New-Item -ItemType Directory -Force (Join-Path $root 'engine')
    Copy-Item -LiteralPath (Join-Path $repository 'mission-dlss5') -Destination (Join-Path $root 'mission-dlss5') -Recurse
    foreach ($name in @('engine.cmd', 'pin.json')) { Copy-Item -LiteralPath (Join-Path $repository "engine\$name") -Destination (Join-Path $root "engine\$name") }
    $hashes = { param([string]$Base) @('engine\engine.cmd', 'engine\pin.json') | ForEach-Object { [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $Base $_)))) } }
    $checkoutBefore = & $hashes $repository
    $scratchBefore = & $hashes $root
    $tag = 'v' + ($script:CandidateVersion + 1)
    $text = ConvertTo-Dlss5UnwrappedText (& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tools\Update-EnginePin.ps1') -Tag $tag -FromDirectory $download -Commit ('0' * 40) -Root $root 2>&1 | Out-String)
    Assert-Dlss5True ($LASTEXITCODE -ne 0 -and $text.Contains("Release $tag carries engine version $($script:CandidateVersion), not the version its tag names.")) "The pin update did not refuse the tag for its version: $text"
    Assert-Dlss5Equal ((& $hashes $root) -join ',') ($scratchBefore -join ',') 'The refused pin update changed the vendored engine or its pin.'
    Assert-Dlss5Equal ((& $hashes $repository) -join ',') ($checkoutBefore -join ',') 'The pin update touched the working checkout instead of the root it was given.'
}

Invoke-Dlss5Case 'package diagnosis startup with unavailable shared paths accepts the engine entry it derives' {
    Invoke-Dlss5PackageInteraction -Name 'package-diagnosis-unavailable' -Bytes $script:CandidateBytes -Action {
        param($PackagePath)
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }
        # A file where the updates folder belongs makes the shared paths unavailable.
        [IO.File]::WriteAllText((Get-PluriBotStorePath 'updates'), "not a directory`r`n")
        $local = Read-PluriBotInstalledBootstrap -Path $PackagePath -GamePath
        $diagnosis = [pscustomobject]@{ Reason = 'git-unavailable'; Evidence = 'fixture' }
        $priorOut = [Console]::Out
        try {
            [Console]::SetOut([IO.StringWriter]::new())
            $started = Invoke-PluriBotDiagnosisStartup -Path $PackagePath -Executing $local -Diagnosis $diagnosis -Reexecuted $false
        }
        finally { [Console]::SetOut($priorOut) }
        Assert-Dlss5Equal $started.Diagnosis.Reason 'git-unavailable' 'A diagnosis launch refused after deriving its engine entry.'
        Assert-Dlss5Equal (Read-PluriBotTrustState).Trust.EngineEntries[$script:CandidateVersion] $script:CandidateIdentity.EngineSha256 'The diagnosis launch did not derive its engine entry.'
    }
}

Invoke-Dlss5Case 'package Execute refuses a mission id other than the one startup ran for' {
    $armed = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true)
    Invoke-Dlss5PackageInteraction -Name 'package-execute-mission-id' -Bytes $armed -Action {
        param($PackagePath)
        $saved = Get-Variable -Name PluriBotStartupMissionId -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        try {
            # As after a plain mission's startup whose window then absorbed a DLSS mission.
            $script:PluriBotStartupMissionId = 'hello-world'
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
            Assert-Dlss5Equal (Invoke-PluriBotExecute -Path $PackagePath) $script:PluriBotRefusedExitCode 'Execute ran a mission of another kind than startup ran for.'
            Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('a different kind of mission than this window started with') 'Execute did not say why it refused.'
        }
        finally { $script:PluriBotStartupMissionId = $saved }
    }
}

Invoke-Dlss5Case 'package absorb refuses a dropped file it cannot read safely' {
    Invoke-Dlss5PackageInteraction -Name 'package-absorb-unreadable' -Bytes $script:CandidateBytes -Action {
        param($PackagePath, $Game)
        $folder = Join-Path $Game 'edited'
        New-Item -ItemType Directory -Force $folder | Out-Null
        $oversized = Join-Path $folder 'MISSION.md'
        [IO.File]::WriteAllBytes($oversized, [byte[]]::new(2MB + 1))
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Assert-Dlss5Equal (Invoke-PluriBotAbsorb -Path $PackagePath -Files @($oversized) -Headless) $script:PluriBotRefusedExitCode 'Absorb did not refuse an oversized dropped file.'
        Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('Absorb refused: ' + $oversized + ' cannot be read safely') 'Absorb did not say which file it could not read.'
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($PackagePath)) -Right $script:CandidateBytes) 'A refused absorb changed the package.'
        Assert-Dlss5True (Test-Path -LiteralPath $oversized) 'A refused absorb removed the dropped file.'
    }
}

Invoke-Dlss5Case 'package explode never overwrites a file created after its check' {
    foreach ($kind in @('file', 'directory')) {
        Invoke-Dlss5PackageInteraction -Name ('package-explode-race-' + $kind) -Bytes $script:CandidateBytes -Action {
            param($PackagePath, $Game)
            $late = Join-Path $Game @($script:PluriBotExecutingIdentity.MissionFiles.Keys)[-1]
            # The console output creates the last mission file, or a folder of that name, as soon as the first file is reported written, as an editor could.
            $output = [pscustomobject]@{ Lines = [Collections.Generic.List[string]]::new(); Late = $late; Kind = $kind }
            $output | Add-Member -MemberType ScriptMethod -Name Add -Value {
                param($Text)
                $this.Lines.Add($Text)
                if (-not $Text.StartsWith('Wrote ', [StringComparison]::Ordinal) -or (Test-Path -LiteralPath $this.Late)) { return }
                if ($this.Kind -ceq 'file') { [IO.File]::WriteAllText($this.Late, 'user content') } else { $null = [IO.Directory]::CreateDirectory($this.Late) }
            }
            $script:PluriBotConsole = [pscustomobject]@{ Queue = [Collections.Generic.List[object]]::new(); Output = $output }
            Assert-Dlss5Equal (Invoke-PluriBotExplode -Path $PackagePath -Headless) $script:PluriBotRefusedExitCode "Explode did not refuse a $kind created after its check."
            if ($kind -ceq 'file') { Assert-Dlss5Equal ([IO.File]::ReadAllText($late)) 'user content' 'Explode overwrote a file created after its check.' }
            else { Assert-Dlss5True ([IO.Directory]::Exists($late)) 'Explode replaced a folder created after its check.' }
            Assert-Dlss5True ($output.Lines -join "`n").Contains('Explode stopped at ' + $late) "Explode did not report where it stopped for a $kind."
        }
    }
}

Invoke-Dlss5Case 'package menu and new-package box act only on Enter, and the box is modal' {
    $keys = { param($List) $script:PluriBotConsole = New-Dlss5SubstitutedConsole $List }
    $read = { param($PackagePath) Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath)) -Strict }
    Invoke-Dlss5PackageInteraction -Name 'package-menu' -Bytes $script:CandidateBytes -Action {
        param($PackagePath)
        # Enter with nothing highlighted does nothing, and a menu shortcut cannot leave the box.
        & $keys @('Enter', 'x', 'Enter', 'Escape')
        Assert-Dlss5Equal (Invoke-PluriBotMenu -Path $PackagePath) 0 'Esc did not close the box.'
        Assert-Dlss5True (& $read $PackagePath).State.Empty 'The box acted without a highlighted choice, or let a menu choice through.'
        Assert-Dlss5True (-not ($script:PluriBotConsole.Output -join "`n").Contains('Wrote ')) 'Explode ran from inside the box.'
        & $keys @('k', 'Enter', 'Escape')
        Assert-Dlss5Equal (Invoke-PluriBotMenu -Path $PackagePath) 0 'Keep disarmed did not return to the menu.'
        $identity = & $read $PackagePath
        Assert-Dlss5True (-not $identity.State.Empty -and -not $identity.State.Armed) 'Keep disarmed did not write an explicit disarmed state.'
        Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('[a] Arm') 'The menu after the box did not offer Arm.'
        # Arm asks for confirmation, which defaults to cancel.
        & $keys @('a', 'Enter', 'Enter', 'Escape')
        $null = Invoke-PluriBotMenu -Path $PackagePath
        Assert-Dlss5True (-not (& $read $PackagePath).State.Armed) 'Arm acted without confirmation.'
        & $keys @('a', 'Enter', 'y', 'Enter', 'Escape')
        $null = Invoke-PluriBotMenu -Path $PackagePath
        $armed = & $read $PackagePath
        Assert-Dlss5True $armed.State.Armed 'A confirmed Arm did not arm.'
        Assert-Dlss5True ($armed.EngineSha256 -ceq $script:CandidateIdentity.EngineSha256 -and $armed.MissionSha256 -ceq $script:CandidateIdentity.MissionSha256) 'Arming changed the engine or mission hash.'
        & $keys @('s', 'Enter', 'Escape')
        $null = Invoke-PluriBotMenu -Path $PackagePath
        $disarmed = & $read $PackagePath
        Assert-Dlss5True (-not $disarmed.State.Armed -and $disarmed.MissionSha256 -ceq $script:CandidateIdentity.MissionSha256) 'Disarm did not disarm, or changed the mission hash.'
    }
}

Invoke-Dlss5Case 'package box is informational and section writes refuse under the diagnosis condition' {
    $diagnosis = [pscustomobject]@{ Reason = 'git-unavailable'; Evidence = 'fixture' }
    Invoke-Dlss5PackageInteraction -Name 'package-box-diagnosis' -Bytes $script:CandidateBytes -Diagnosis $diagnosis -Action {
        param($PackagePath)
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('Escape')
        Assert-Dlss5Equal (Invoke-PluriBotMenu -Path $PackagePath) 0 'Esc did not close the menu.'
        $text = $script:PluriBotConsole.Output -join "`n"
        Assert-Dlss5True ($text.Contains("What's changed") -and $text.Contains('These choices return once this is resolved') -and $text.Contains('[d] Diagnose') -and -not $text.Contains('Accept and re-arm')) "The box was not informational under the diagnosis condition: $text"
        Assert-Dlss5Throws { $null = Set-PluriBotGatedArm -Path $PackagePath } ([InvalidOperationException]) 'A section write was accepted under the diagnosis condition.'
    }
    # Headless Execute is refused in favor of Diagnose even on an armed copy.
    $armed = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true)
    Invoke-Dlss5PackageInteraction -Name 'package-execute-diagnosis' -Bytes $armed -Diagnosis $diagnosis -Action {
        param($PackagePath)
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        $code = Invoke-PluriBotPackageItem -Path $PackagePath -Request ([pscustomobject]@{ Item = '--internal-execute'; Expect = $null; Folder = $null })
        Assert-Dlss5Equal $code $script:PluriBotRefusedExitCode 'Headless Execute ran under the diagnosis condition.'
        Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('only --internal-diagnose runs') 'Headless Execute did not point to Diagnose.'
    }
}

Invoke-Dlss5Case 'package section writes refuse while the Git gate refuses' {
    $fixture = New-Dlss5GitFixture 'package-gate-block'
    [IO.File]::WriteAllBytes($fixture.Updater, $script:CandidateBytes)
    [void](Invoke-Dlss5Git -Repository $fixture.Root add -- 'Game/DLSS5-Bot.cmd')
    [void](Invoke-Dlss5Git -Repository $fixture.Root commit -m 'test: track package')
    [IO.File]::WriteAllBytes($fixture.Updater, (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true)))
    $block = Invoke-Dlss5WithLocalAppData -Path (Join-Path $fixture.Root 'LocalAppData') -Action {
        $saved = Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        try {
            $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = $null }
            Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }
            Get-PluriBotSectionWriteBlock $fixture.Updater
        }
        finally { $script:PluriBotStartup = $saved }
    }
    Assert-Dlss5True $block.StartsWith('The Git check refuses changes to this package', [StringComparison]::Ordinal) "A refusing Git gate did not block section writes: [$block]"
    # Unreadable trust records also block section writes, without blaming Git.
    $block = Invoke-Dlss5PackageInteraction -Name 'package-block-notes' -Bytes $script:CandidateBytes -Action {
        param($PackagePath)
        # The engine file holds the trust records, so its damage is what blocks.
        New-Item -ItemType Directory -Force (Split-Path -Parent (Get-PluriBotEngineFilePath)) | Out-Null
        [IO.File]::WriteAllBytes((Get-PluriBotEngineFilePath), [byte[]](0xFF, 0x0D, 0x0A))

        return Get-PluriBotSectionWriteBlock $PackagePath
    }
    Assert-Dlss5True $block.StartsWith('The package or this machine''s trust records cannot be read', [StringComparison]::Ordinal) "Unreadable trust records did not block section writes with their own message: [$block]"
}

Invoke-Dlss5Case 'package drop confirmation, cancellation, duplicate names, verification failure and deletion of originals' {
    Invoke-Dlss5PackageInteraction -Name 'package-drop-flow' -Bytes $script:CandidateBytes -Action {
        param($PackagePath, $Game)
        $edits = Join-Path (Split-Path -Parent $Game) 'edits'
        $other = Join-Path (Split-Path -Parent $Game) 'other'
        New-Item -ItemType Directory -Force $edits, $other | Out-Null
        $source = Join-Path $edits 'INSTRUCTIONS.cleanup-boundary.md'
        $content = $script:PackageUtf8.GetBytes("## Edited by drop`r`n")
        [IO.File]::WriteAllBytes($source, $content)
        $before = [IO.File]::ReadAllBytes($PackagePath)
        $unchanged = { Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($PackagePath)) -Right $before) $args[0]; Assert-Dlss5True (Test-Path -LiteralPath $source) 'A dropped file was removed.' }
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('Enter')
        Assert-Dlss5Equal (Invoke-PluriBotAbsorb -Path $PackagePath -Files @($source)) 0 'A cancelled drop failed.'
        Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('Absorb cancelled') 'Enter did not cancel the drop confirmation.'
        & $unchanged 'A cancelled drop changed the package.'
        $twin = Join-Path $other 'INSTRUCTIONS.cleanup-boundary.md'
        [IO.File]::WriteAllBytes($twin, $content)
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        Assert-Dlss5Equal (Invoke-PluriBotAbsorb -Path $PackagePath -Files @($source, $twin)) 8 'Two dropped files with one name were accepted.'
        & $unchanged 'A refused duplicate drop changed the package.'
        # A verification that reads back different bytes refuses the write. Only the read-back of the new body is corrupted, so the
        # package's own identity reads stay intact.
        $script:PackageMissionReader = ${function:ConvertFrom-PluriBotMissionBody}
        $script:PackageDroppedContent = $content
        Set-Item -Path 'function:script:ConvertFrom-PluriBotMissionBody' -Value {
            param($Body)
            $files = & $script:PackageMissionReader $Body
            if ($files.Contains('INSTRUCTIONS.cleanup-boundary.md') -and (Test-PluriBotByteEquality -Left ([byte[]]$files['INSTRUCTIONS.cleanup-boundary.md']) -Right $script:PackageDroppedContent)) { $files['INSTRUCTIONS.cleanup-boundary.md'] = [byte[]](0) }

            return $files
        }
        try {
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('y', 'Enter')
            Assert-Dlss5Equal (Invoke-PluriBotAbsorb -Path $PackagePath -Files @($source)) 8 'A drop whose verification failed was accepted.'
            Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('Absorb verification failed for INSTRUCTIONS.cleanup-boundary.md') "The drop was refused for another reason: $($script:PluriBotConsole.Output -join ' | ')"
        }
        finally { Set-Item -Path 'function:script:ConvertFrom-PluriBotMissionBody' -Value $script:PackageMissionReader }
        & $unchanged 'A drop whose verification failed changed the package.'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('y', 'Enter')
        $code = Invoke-PluriBotAbsorb -Path $PackagePath -Files @($source)
        Assert-Dlss5Equal $code 0 "A confirmed drop failed: $($script:PluriBotConsole.Output -join ' | ')"
        Assert-Dlss5True (-not (Test-Path -LiteralPath $source)) 'A confirmed drop kept its original.'
        $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath)) -Strict
        Assert-Dlss5True ((Test-PluriBotByteEquality -Left ([byte[]]$after.MissionFiles['INSTRUCTIONS.cleanup-boundary.md']) -Right $content) -and $after.State.MissionEdited -and -not $after.State.Armed) 'The confirmed drop was not absorbed.'
        # An original changed after it was read is kept.
        $changed = Join-Path $edits 'MISSION.md'
        [IO.File]::WriteAllText($changed, 'read')
        $snapshot = Get-PluriBotPathSnapshot -Path $changed -GamePath
        $bytes = [IO.File]::ReadAllBytes($changed)
        [IO.File]::WriteAllText($changed, 'changed after reading')
        Assert-Dlss5Throws { Remove-PluriBotGuardedFile -Snapshot $snapshot -ExpectedBytes $bytes } ([Exception]) 'An original changed after reading was deleted.'
        Assert-Dlss5True (Test-Path -LiteralPath $changed) 'An original changed after reading is gone.'
    }
}

Invoke-Dlss5Case 'package first-use trust of a plain mission is asked and a decline refuses' {
    foreach ($answer in @('decline', 'accept')) {
        $result = Invoke-Dlss5PackageInteraction -Name ('package-first-use-' + $answer) -Bytes (New-Dlss5PlainPackageBytes) -Action {
            param($PackagePath)
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole $(if ($answer -ceq 'accept') { @('y', 'Enter') } else { @('Enter') })
            $executing = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath)) -Strict
            try { $startup = Invoke-PluriBotPlainStartup -Path $PackagePath -Executing $executing; $outcome = 'trusted' }
            catch [IO.InvalidDataException] { $outcome = 'refused' }

            return [pscustomobject]@{ Outcome = $outcome; Asked = ($script:PluriBotConsole.Output -join "`n").Contains('Trust the engine of this hello-world package'); Trust = (Read-PluriBotTrustState).Trust }
        }
        Assert-Dlss5True $result.Asked "The $answer case was not asked about first-use trust."
        if ($answer -ceq 'accept') { Assert-Dlss5True ($result.Outcome -ceq 'trusted' -and $result.Trust.EngineEntries[$script:CandidateVersion] -ceq $script:CandidateIdentity.EngineSha256) 'An accepted first-use question did not record the engine entry.' }
        else { Assert-Dlss5True ($result.Outcome -ceq 'refused' -and -not $result.Trust.EngineEntries.ContainsKey($script:CandidateVersion)) 'A declined first-use question did not refuse, or recorded trust.' }
    }
}

Invoke-Dlss5Case 'package Execute refuses a mission changed since it was shown' {
    $edited = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -Armed $true)
    Invoke-Dlss5PackageInteraction -Name 'package-execute-stale' -Bytes $edited -Action {
        param($PackagePath)
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
        $expect = [pscustomobject]@{ Version = $script:CandidateVersion; EngineSha256 = $script:CandidateIdentity.EngineSha256; MissionSha256 = $script:CandidateIdentity.MissionSha256 }
        Assert-Dlss5Equal (Invoke-PluriBotExecute -Path $PackagePath -Expect $expect) 8 'Execute ran a mission other than the one shown.'
        Assert-Dlss5True ($script:PluriBotConsole.Output -join "`n").Contains('The mission changed in another window') 'The stale-mission refusal was not reported.'
    }
}

Invoke-Dlss5Case 'package a command-line task under the diagnosis condition starts the diagnosis session on a disarmed copy and carries the task' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-diagnosis-task' -StubBody @('if not defined DLSS5_TEST_PROMPT_CAPTURE_PATH exit /b 0', 'copy /b "%LOCALAPPDATA%\Pluri-Bot\prompts\pluri-bot-agent-prompt-*.md" "%DLSS5_TEST_PROMPT_CAPTURE_PATH%" >nul', 'exit /b 0')
    # A first normal launch records trust for the executing copy, which a diagnosis-only launch requires; the copy is then disarmed.
    [void](Invoke-Dlss5IsolatedLaunch -Fixture $fixture)
    [IO.File]::WriteAllBytes($fixture.Updater, (New-Dlss5PackageVariant -Bytes ([IO.File]::ReadAllBytes($fixture.Updater)) -State (New-Dlss5StateLines)))
    New-Item -ItemType Directory -Force (Join-Path $fixture.Game '.git') | Out-Null
    $capture = Join-Path $fixture.StubRoot 'prompt.txt'
    $process = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('check {{host}} please') -Environment @{ PATH = (Get-Dlss5PathWithoutGit); DLSS5_TEST_PROMPT_CAPTURE_PATH = $capture }
    Assert-Dlss5Equal $process.ExitCode 0 "A diagnosis task on a disarmed copy did not run: $($process.StandardOutput) $($process.StandardError)"
    Assert-Dlss5True $process.StandardOutput.Contains('DLSS5-Bot diagnosis-only session:', [StringComparison]::Ordinal) 'The task did not start the diagnosis-only session.'
    $prompt = [IO.File]::ReadAllText($capture, [Text.UTF8Encoding]::new($false, $true))
    Assert-Dlss5True ($prompt.Contains('session_mode: diagnosis-only') -and $prompt.Contains('check {{host}} please')) 'The diagnosis prompt did not carry the task text verbatim.'
}

Invoke-Dlss5Case 'package a malformed executing copy refuses with recovery guidance and still dumps its mission' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-malformed'
    $project = $script:PackageUtf8.GetBytes('{"mission_id":"dlss5","rerun":true,"unknown_later_field":"manual"}' + $script:PackageNewline)
    [IO.File]::WriteAllBytes($fixture.Updater, (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'PROJECT.json' = $project })))
    $process = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-status')
    Assert-Dlss5Equal $process.ExitCode 4 'A malformed executing copy ran.'
    Assert-Dlss5True ($process.StandardError.Contains('This DLSS5-Bot.cmd is damaged') -and $process.StandardError.Contains('.bkp or download the published file again')) "The malformed copy did not give recovery guidance: $($process.StandardError)"
    $dump = Join-Path $fixture.Root 'dump'
    $dumped = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--dump-payload', $dump)
    Assert-Dlss5Equal $dumped.ExitCode 0 "The malformed copy's mission was not dumped: $($dumped.StandardError)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((Join-Path $dump 'PROJECT.json'))) -Right $project) 'The dumped project file differs from the embedded one.'
    # A project file that is not valid JSON is damage too, both in the executing copy and in the shared slot.
    # The package writers refuse such a file, so its base64 line is swapped in the bytes, as a hand edit would, starting from a project
    # short enough to be one base64 line.
    $shortProject = $script:PackageUtf8.GetBytes('{"mission_id":"dlss5","rerun":true}' + $script:PackageNewline)
    $packageText = $script:PackageUtf8.GetString((New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'PROJECT.json' = $shortProject })))
    $projectLine = [Convert]::ToBase64String($shortProject)
    Assert-Dlss5True ($projectLine.Length -le 76 -and $packageText.Split($projectLine).Length -eq 2) 'The project file is not one unique base64 line.'
    $broken = $script:PackageUtf8.GetBytes($packageText.Replace($projectLine, [Convert]::ToBase64String($script:PackageUtf8.GetBytes('{"mission_id":'))))
    [IO.File]::WriteAllBytes($fixture.Updater, $broken)
    $process = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-status')
    Assert-Dlss5Equal $process.ExitCode 4 'A copy with a broken project file ran.'
    Assert-Dlss5True ($process.StandardError.Contains('This DLSS5-Bot.cmd is damaged') -and $process.StandardError.Contains('.bkp or download the published file again')) "The copy with a broken project file did not give recovery guidance: $($process.StandardError)"
    $state = Invoke-Dlss5PackageInteraction -Name 'package-malformed-slot' -Bytes $script:CandidateBytes -Action {
        [IO.File]::WriteAllBytes((Get-PluriBotStorePath 'DLSS5-Bot.cmd'), $broken)

        return Read-PluriBotSharedBootstrapState -AllowMalformedCanonical -AllowUnavailable
    }
    Assert-Dlss5True ($state.CanonicalMalformed -and -not $state.RemoteUnavailable) 'A slot with a broken project file was not classified as malformed.'
}

Invoke-Dlss5Case 'package the shared copy updated from a newer stage stays in published form with no .bkp' {
    $localAppData = Join-Path (Join-Path $script:ScratchRoot 'package-slot-stage') 'localappdata'
    $store = Join-Path $localAppData 'Pluri-Bot'
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-slot-stage' -GameDirectory $store
    $environment = @{ LOCALAPPDATA = $localAppData }
    $null = Get-Dlss5LaunchStatus $fixture -Environment $environment
    $laterBytes = New-Dlss5LaterVersionBytes
    $null = Write-Dlss5StageFixture -MachineDirectory $store -Bytes $laterBytes
    $status = Get-Dlss5LaunchStatus $fixture -Environment $environment
    Assert-Dlss5Equal ([int]$status.version) $script:LaterVersion 'The shared copy did not take the newer stage.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Updater)) -Right $laterBytes) 'The updated shared copy is not the published form.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath ($fixture.Updater + '.bkp'))) 'The shared copy got a .bkp.'
}

Invoke-Dlss5Case 'package a carried state-changing argument refuses after an update' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'package-carried-arm'
    $status = Get-Dlss5LaunchStatus $fixture
    $null = Write-Dlss5StageFixture -MachineDirectory $fixture.MachineDirectory -Bytes (New-Dlss5LaterVersionBytes)
    $process = Invoke-Dlss5IsolatedLaunch -Fixture $fixture -Arguments @('--internal-arm', $status.expect)
    Assert-Dlss5Equal $process.ExitCode 8 "A carried Arm was not refused after the update: $($process.StandardOutput) $($process.StandardError)"
    $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Updater))
    Assert-Dlss5True ($after.Version -eq $script:LaterVersion -and -not $after.State.Armed -and $null -ne $after.State.Update) 'The update did not leave a disarmed copy with a pending record.'
}
