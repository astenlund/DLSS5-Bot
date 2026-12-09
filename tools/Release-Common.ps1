# Dot-sourced by the release tools: reading and checking release records, the pair rules of publication, the text rules of the repository's
# files, and reading GitHub's release listings. records/releases/README.md describes the release record. Nothing here writes; the functions
# take what they check as arguments, so the suite runs them against fixtures instead of the live API.
Set-StrictMode -Version Latest

$script:Dlss5ReleaseRepository = 'astenlund/DLSS5-Bot'
$script:Dlss5EngineRepository = 'astenlund/Pluri-Bot'
$script:Dlss5PackageName = 'DLSS5-Bot.cmd'
$script:Dlss5OutcomeNames = @('verify', 'review', 'post_review_checks', 'workflow', 'publication', 'readback', 'install', 'live_check')

function ConvertFrom-Dlss5PairTag {
    param([AllowEmptyString()][string]$Tag)

    # A DLSS5-Bot release tag names its pair, v<engine>-<mission>; any other tag names none.
    $match = [regex]::Match($Tag, '\Av([1-9][0-9]{0,8})-([1-9][0-9]{0,8})\z')
    if (-not $match.Success) { return $null }

    return [pscustomobject]@{ Engine = [int]$match.Groups[1].Value; Mission = [int]$match.Groups[2].Value }
}

function ConvertFrom-Dlss5EngineTag {
    param([AllowEmptyString()][string]$Tag)

    # A new-line Pluri-Bot release tag names its engine version, v<engine>; legacy-v67 and any other tag name none.
    $match = [regex]::Match($Tag, '\Av([1-9][0-9]{0,8})\z')
    if (-not $match.Success) { return $null }

    return [int]$match.Groups[1].Value
}

function Test-Dlss5Sha256 {
    param($Value)

    return $Value -is [string] -and $Value -cmatch '\A[0-9a-f]{64}\z'
}

function Get-Dlss5RecordField {
    param([Parameter(Mandatory)]$Object, [Parameter(Mandatory)][string]$Name)

    # A field of a record object read from JSON, or null when the object lacks it, which strict mode would otherwise refuse to read.
    $property = $Object.PSObject.Properties[$Name]

    return $(if ($null -eq $property) { $null } else { $property.Value })
}

function Assert-Dlss5ReleaseReference {
    param($Value, [Parameter(Mandatory)][string]$Field, [switch]$AllowNull, [switch]$WithFailure)

    # A reference names a published release by its tag and package SHA-256.
    if ($null -eq $Value) {
        if ($AllowNull) { return }
        throw [FormatException]::new("The release record's $Field is missing.")
    }
    if ($Value -isnot [pscustomobject] -or $null -eq (ConvertFrom-Dlss5PairTag ([string](Get-Dlss5RecordField $Value 'tag'))) -or -not (Test-Dlss5Sha256 (Get-Dlss5RecordField $Value 'sha256'))) { throw [FormatException]::new("The release record's $Field does not name a release tag and its SHA-256.") }
    if ($WithFailure -and [string](Get-Dlss5RecordField $Value 'failed') -cnotin @('readback', 'live-check')) { throw [FormatException]::new("The release record's $Field does not say whether its readback or its live check failed.") }
}

function ConvertFrom-Dlss5ReleaseRecord {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Tag)

    # The release record a tagged commit holds for its release; refused unless every field has its documented shape.
    $record = $Text | ConvertFrom-Json -DateKind String
    if ($record.schema -isnot [long] -or $record.schema -ne 1) { throw [FormatException]::new('The release record is not of schema 1.') }
    $pair = ConvertFrom-Dlss5PairTag ([string]$record.tag)
    if ($record.tag -cne $Tag -or $null -eq $pair) { throw [FormatException]::new("The release record names the tag $($record.tag), not $Tag.") }
    if ($record.engine_version -ne $pair.Engine -or $record.mission_version -ne $pair.Mission) { throw [FormatException]::new('The release record''s versions do not match its tag.') }
    if ($pair.Engine -ne (ConvertFrom-Dlss5EngineTag ([string]$record.pluri_bot_tag))) { throw [FormatException]::new('The release record''s Pluri-Bot tag does not name its engine version.') }
    foreach ($field in @('package_sha256', 'engine_sha256', 'mission_sha256')) { if (-not (Test-Dlss5Sha256 $record.$field)) { throw [FormatException]::new("The release record's $field is not a SHA-256.") } }
    $baseline = $record.baseline
    if ($null -eq $baseline -or -not (Test-Dlss5Sha256 $baseline.sha256)) { throw [FormatException]::new('The release record''s baseline names no SHA-256.') }
    if ($baseline.source -ceq 'fixture') { if ([string]$baseline.path -cnotmatch '\Atests/fixtures/[A-Za-z0-9._-]+\.cmd\z') { throw [FormatException]::new('The release record''s fixture baseline does not name a file in tests/fixtures.') } }
    elseif ($baseline.source -ceq 'release') { Assert-Dlss5ReleaseReference -Value $baseline -Field 'baseline' }
    else { throw [FormatException]::new('The release record''s baseline is neither a fixture nor a release.') }
    Assert-Dlss5ReleaseReference -Value $record.interop_predecessor -Field 'interop_predecessor' -AllowNull
    Assert-Dlss5ReleaseReference -Value $record.last_published -Field 'last_published' -AllowNull
    Assert-Dlss5ReleaseReference -Value $record.canonical_before -Field 'canonical_before' -AllowNull
    foreach ($field in @('failed_predecessors', 'changed_cases', 'prompt_changes')) { if ($null -eq $record.$field -or $record.$field -isnot [array]) { throw [FormatException]::new("The release record's $field is not a list.") } }
    foreach ($failed in $record.failed_predecessors) { Assert-Dlss5ReleaseReference -Value $failed -Field 'failed_predecessors' -WithFailure }
    # Only v1-1, the first release of the new line, took the legacy v67 fixture as its baseline, with an empty interop suite, and its record
    # keeps that shape. Every later release takes the latest release that passed its readback and live check, which the baseline check enforces.
    if ($baseline.source -ceq 'fixture' -and $null -ne $record.interop_predecessor) { throw [FormatException]::new('A release whose baseline is the fixture has no interop predecessor.') }
    if ($baseline.source -ceq 'release' -and ($null -eq $record.interop_predecessor -or $record.interop_predecessor.tag -cne $baseline.tag -or $record.interop_predecessor.sha256 -cne $baseline.sha256)) { throw [FormatException]::new('A release whose baseline is a release takes that release as its interop predecessor.') }
    foreach ($name in $record.changed_cases) { if ($name -isnot [string] -or $name.Length -eq 0) { throw [FormatException]::new('The release record lists a changed case without a name.') } }
    # The agent's choice of cases for the targeted candidate suite. Records written before the field existed, v1-1's among them, lack it; the
    # full checks refuse such a record unless they run every case.
    if ($null -ne $record.PSObject.Properties['suite_selection']) {
        if ($null -eq $record.suite_selection -or $record.suite_selection -isnot [array]) { throw [FormatException]::new("The release record's suite_selection is not a list.") }
        foreach ($entry in $record.suite_selection) {
            $names = @(if ($entry -is [pscustomobject]) { $entry.PSObject.Properties.Name })
            $target = @($names | Where-Object { $_ -cin @('case', 'file') })
            $valid = $entry -is [pscustomobject] -and $target.Count -eq 1 -and $names.Count -eq 2 -and $names -ccontains 'reason'
            if ($valid) { foreach ($key in @($target[0], 'reason')) { if ($entry.$key -isnot [string] -or $entry.$key.Length -eq 0) { $valid = $false } } }
            if (-not $valid) { throw [FormatException]::new('The release record''s suite_selection holds an entry that does not name one case or one test file with a reason.') }
            # The targeted candidate suite matches a file entry against the bare names under which the suite loads its test files.
            if ($target[0] -ceq 'file' -and $entry.file.IndexOfAny([char[]]@('/', [char]92)) -ge 0) {
                throw [FormatException]::new("The release record's suite_selection names the test file $($entry.file) by a path; a file entry gives the bare file name, such as Test-DLSS5Publication.ps1.")
            }
        }
    }
    if ($null -ne $record.commit -and ([string]$record.commit) -cnotmatch '\A[0-9a-f]{40}\z') { throw [FormatException]::new('The release record''s commit is not a full commit hash.') }
    if ($null -eq $record.outcomes -or $record.outcomes -isnot [pscustomobject]) { throw [FormatException]::new('The release record''s outcomes are not an object.') }
    foreach ($property in @($record.outcomes.PSObject.Properties)) {
        if ($property.Name -cnotin $script:Dlss5OutcomeNames -or [string]$property.Value -cnotin @('pass', 'fail')) { throw [FormatException]::new("The release record's outcome $($property.Name) is not a known check with pass or fail.") }
    }

    return $record
}

function Read-Dlss5ReleaseRecord {
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][string]$Tag)

    $path = Join-Path $Repository ('records\releases\' + $Tag + '.json')
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw [IO.FileNotFoundException]::new("No release record for $Tag at $path.") }

    return ConvertFrom-Dlss5ReleaseRecord -Text ([IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false, $true))) -Tag $Tag
}

function Read-Dlss5OtherReleaseRecords {
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][string]$Tag)

    $records = @{}
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $Repository 'records\releases') -Filter 'v*.json' -File) {
        $name = [IO.Path]::GetFileNameWithoutExtension($file.Name)
        if ($name -ceq $Tag) { continue }
        $records[$name] = Read-Dlss5ReleaseRecord -Repository $Repository -Tag $name
    }

    return $records
}

function Get-Dlss5TextForm {
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    # The facts the text rules judge: a byte-order mark, bare CR or LF, a terminal newline and non-ASCII bytes.
    $bare = 0
    $nonAscii = 0
    for ($index = 0; $index -lt $Bytes.Length; $index++) {
        $byte = $Bytes[$index]
        if ($byte -gt 127) { $nonAscii++ }
        if ($byte -eq 13 -and ($index + 1 -ge $Bytes.Length -or $Bytes[$index + 1] -ne 10)) { $bare++ }
        if ($byte -eq 10 -and ($index -eq 0 -or $Bytes[$index - 1] -ne 13)) { $bare++ }
    }
    $bom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $terminal = $Bytes.Length -ge 2 -and $Bytes[$Bytes.Length - 2] -eq 13 -and $Bytes[$Bytes.Length - 1] -eq 10

    return [pscustomobject]@{ Bom = $bom; Bare = $bare; Terminal = $terminal; NonAscii = $nonAscii }
}

function Get-Dlss5UnfitTextFiles {
    param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][string]$Tag)

    # The repository's text files must be ASCII with uniform CRLF and a terminal newline, since a release builds from them. The rules cover
    # the tracked files, apart from the historical package fixtures, and the release record of the tag. The author commits that record only
    # before tagging, so the verifier would otherwise never scan it. Returns the names of the files that break the rules.
    $names = @(& git -C $Repository ls-files -- . ':!tests/fixtures/*.cmd')
    if ($LASTEXITCODE -ne 0) { throw "Git cannot list the files of $Repository" }
    $record = 'records/releases/' + $Tag + '.json'
    if ($names -cnotcontains $record) { $names += $record }

    return @(foreach ($name in $names) {
        $file = Join-Path $Repository $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        $text = Get-Dlss5TextForm ([IO.File]::ReadAllBytes($file))
        if ($text.Bom -or $text.Bare -gt 0 -or -not $text.Terminal -or $text.NonAscii -gt 0) { $name }
    })
}

function Get-Dlss5BaselineRefusals {
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)][hashtable]$Records, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Published)

    # A published pair never decreases in either half. Inspect releases in descending pair order until one qualifies or an outcome is missing.
    $releases = @($Published | ForEach-Object { [pscustomobject]@{ Tag = $_; Pair = (ConvertFrom-Dlss5PairTag $_) } } | Sort-Object { $_.Pair.Engine }, { $_.Pair.Mission } -Descending)
    foreach ($release in $releases) {
        $tag = $release.Tag
        if (-not $Records.ContainsKey($tag)) {
            "The published release $tag has no release record, so the baseline cannot be chosen."

            return
        }
        $previous = $Records[$tag]
        $readback = Get-Dlss5RecordField $previous.outcomes 'readback'
        $liveCheck = Get-Dlss5RecordField $previous.outcomes 'live_check'
        if ($readback -ceq 'fail' -or ($readback -ceq 'pass' -and $liveCheck -ceq 'fail')) { continue }
        if ($readback -cne 'pass' -or $liveCheck -cne 'pass') {
            "The published release $tag has an incomplete readback or live check outcome, so the baseline cannot be chosen."

            return
        }
        if ($Record.baseline.source -cne 'release' -or $Record.baseline.tag -cne $tag -or $Record.baseline.sha256 -cne $previous.package_sha256) {
            "The baseline and interop predecessor must name $tag and its package SHA-256, because it is the latest published release that passed both checks."
        }

        return
    }
    'No published release passed both its readback and its live check, so no baseline can be chosen.'
}

function Get-Dlss5ProbeVerdict {
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][ValidateSet('account', 'approval')][string]$Kind, [Parameter(Mandatory)][string]$Sha256)

    # The verdict of the latest probe record of the kind that names the package, by the UTC time in its file name, or null when none names it.
    # A later record decides over an earlier one, so an earlier pass never hides a failed rerun. A later file that cannot be read as a record,
    # as an interrupted probe write leaves one, decides as a failure, because its run may have been of this package and its outcome is unknown.
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return $null }
    $files = @(Get-ChildItem -LiteralPath $Directory -File -Filter "probe-$Kind-*.json" | Sort-Object { $_.Name } -Descending -CaseSensitive)
    foreach ($file in $files) {
        $record = $null
        try { $record = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($file.FullName, [Text.UTF8Encoding]::new($false, $true))) }
        catch {
            # Left null: the file is judged below as a record that could not be read.
        }
        if ($record -isnot [pscustomobject]) { return [pscustomobject]@{ Path = $file.FullName; Passed = $false; Reason = 'it could not be read as a probe record, so the outcome of that run is unknown' } }
        if ([string](Get-Dlss5RecordField $record 'candidate_sha256') -cne $Sha256) { continue }
        if ($Kind -ceq 'account') {
            $routes = @(Get-Dlss5RecordField $record 'routes')
            $contract = Get-Dlss5RecordField $record 'contract_matches_engine'
            $passed = $routes.Count -gt 0 -and $contract -is [bool] -and $contract
            $reason = if ($passed) { '' } else { "the account check's output did not match the engine's parser on every route" }
        }
        else {
            $cells = @(Get-Dlss5RecordField $record 'cells' | Where-Object { $null -ne $_ })
            $failed = @($cells | Where-Object { $_ -isnot [pscustomobject] -or (Get-Dlss5RecordField $_ 'exit_code') -ne 0 -or ([string](Get-Dlss5RecordField $_ 'answer')).Trim() -ine 'y' })
            $passed = $cells.Count -gt 0 -and $failed.Count -eq 0
            $reason = if ($passed) { '' } elseif ($cells.Count -eq 0) { 'it holds no cell' } else { 'not every cell exited with code 0 and was answered y' }
        }

        return [pscustomobject]@{ Path = $file.FullName; Passed = $passed; Reason = $reason }
    }

    return $null
}

function ConvertFrom-Dlss5ErrorView {
    param([AllowEmptyCollection()][string[]]$Lines)

    # The message in the view that PowerShell writes for an uncaught error: the gutter lines after the underline of the source excerpt,
    # joined into one line, or every line of a view that has no excerpt. The color codes, which the view carries when its console takes
    # them, go first, since a code in front of the gutter would keep the gutter in place. A gutter line left empty, as the view writes before
    # a word too long to fit, joins nothing.
    $plain = @($Lines | ForEach-Object { ($_ -replace ([string][char]27 + '[[][0-9;]*[A-Za-z]'), '').Trim() } | Where-Object { $_.Length -gt 0 })
    $underline = -1
    for ($index = 0; $index -lt $plain.Count; $index++) { if ($plain[$index] -cmatch '\A[|][ ]*~+\z') { $underline = $index } }

    return (@($plain | Select-Object -Skip ($underline + 1) | ForEach-Object { $_.TrimStart('|').Trim() } | Where-Object { $_.Length -gt 0 }) -join ' ')
}

function Invoke-Dlss5ChildScript {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments, [Parameter(Mandatory)][string]$Fallback)

    # Runs a release tool as a child PowerShell and returns its ordinary output lines. When the child exits nonzero, this throws its own
    # error message; when it wrote no error, its ordinary output; and when it wrote neither, the fallback.
    $written = @(& pwsh -NoProfile -File $Path @Arguments 2>&1)
    $code = $LASTEXITCODE
    $output = @($written | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
    if ($code -eq 0) { return $output }
    $message = ConvertFrom-Dlss5ErrorView @($written | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
    if ($message.Length -eq 0) { $message = ($output -join "`n").Trim() }
    if ($message.Length -eq 0) { $message = $Fallback }

    throw $message
}

function Test-Dlss5LaunchEvidence {
    param([Parameter(Mandatory)][string]$Baseline, [Parameter(Mandatory)][string]$Candidate, [Parameter(Mandatory)][string]$ProbeDirectory)

    # The full checks' evidence for the host launch: the launch functions match the baseline's, so the earlier account check and approval mode
    # probe records carry forward, or they changed and the latest records of both probes on this candidate pass. A comparison that cannot
    # decide fails whatever the records say. Returns whether the evidence holds and the lines that record it.
    $lines = [Collections.Generic.List[string]]::new()
    $output = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Compare-LaunchFunctions.ps1') -Baseline $Baseline -Candidate $Candidate 2>&1 | Out-String).Trim()
    $code = $LASTEXITCODE
    $lines.Add($output)
    if ($code -eq 0) {
        $lines.Add('PASS the host launch functions match the baseline''s, so the earlier account check and approval mode probe records carry forward')

        return [pscustomobject]@{ Passed = $true; Lines = $lines.ToArray() }
    }
    if ($code -ne 3) {
        $lines.Add("FAIL the launch function comparison could not decide (exit code $code), and no probe record stands in for it")

        return [pscustomobject]@{ Passed = $false; Lines = $lines.ToArray() }
    }
    $sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Candidate)))
    $missing = [Collections.Generic.List[string]]::new()
    $used = [Collections.Generic.List[string]]::new()
    foreach ($probe in @(@('account', 'tools/Probe-AccountCheck.ps1'), @('approval', 'tools/Probe-ApprovalModes.ps1'))) {
        $verdict = Get-Dlss5ProbeVerdict -Directory $ProbeDirectory -Kind $probe[0] -Sha256 $sha256
        if ($null -eq $verdict) { $missing.Add("$($probe[1]) has no record in $ProbeDirectory for the candidate $sha256") }
        elseif (-not $verdict.Passed) { $missing.Add("$($probe[1]) does not pass on the candidate, because its latest record $($verdict.Path) decides: $($verdict.Reason)") }
        else { $used.Add($verdict.Path) }
    }
    if ($missing.Count -gt 0) {
        $lines.Add('FAIL the host launch functions changed, so the account check and approval mode probes must pass on the candidate: ' + ($missing -join '; ') + '. Run each probe with -Candidate naming the reviewed package, then run the full checks again.')

        return [pscustomobject]@{ Passed = $false; Lines = $lines.ToArray() }
    }
    $lines.Add('PASS the host launch functions changed, and the probe records of the candidate pass: ' + ($used -join ', '))

    return [pscustomobject]@{ Passed = $true; Lines = $lines.ToArray() }
}

function Get-Dlss5PublicationRefusals {
    param(
        [Parameter(Mandatory)][string]$Tag,
        # The candidate package's identity, as Get-PluriBotBootstrapIdentity reads it.
        [Parameter(Mandatory)]$Candidate,
        # The release record the tagged commit holds for the candidate.
        [Parameter(Mandatory)]$Record,
        # The engine pin the tagged commit holds.
        [Parameter(Mandatory)]$Pin,
        # DLSS5-Bot's releases as GitHub lists them ({tag, draft}), or null when the listing could not be read.
        [AllowNull()][object[]]$Releases,
        # The release records of the published DLSS5-Bot releases, by tag.
        [Parameter(Mandatory)][hashtable]$Records,
        # Pluri-Bot's releases ({tag, draft, engine_sha256}), or null when they could not be read.
        [AllowNull()][object[]]$EngineReleases
    )

    # Every refusal of the publication checks, in the order the release automation section of the repository-home design sets them, each with
    # its own reason; an empty list lets the release go on. The release workflow and the publish step run the same checks.
    $refusals = [Collections.Generic.List[string]]::new()
    $pair = ConvertFrom-Dlss5PairTag $Tag
    if ($null -eq $pair) { $refusals.Add("The tag $Tag does not name a pair."); return $refusals.ToArray() }
    if ($Candidate.MissionId -cne 'dlss5' -or $Candidate.Sha256 -cne $Candidate.PublishedSha256) { $refusals.Add('The candidate is not a DLSS package in published form.') }
    if ($Candidate.PackageFile -cne $script:Dlss5PackageName) { $refusals.Add("The candidate's mission declares the file name $($Candidate.PackageFile), not $script:Dlss5PackageName.") }
    if ($null -ne $Candidate.Mark) { $refusals.Add("The candidate carries the $($Candidate.Mark) build mark, which no release carries.") }
    if ($Candidate.Version -ne $pair.Engine -or $Candidate.MissionVersion -ne $pair.Mission) { $refusals.Add("The candidate embeds v$($Candidate.Version)-$($Candidate.MissionVersion), not the pair its tag $Tag names.") }
    # Name each hash that differs, so the author can tell which field of the record, if any, to correct.
    $differing = @(
        foreach ($field in @(@('package', $Candidate.Sha256, $Record.package_sha256), @('engine', $Candidate.EngineSha256, $Record.engine_sha256), @('mission', $Candidate.MissionSha256, $Record.mission_sha256))) {
            if ($field[1] -cne $field[2]) { "its $($field[0]) SHA-256 is $($field[1]), but the record's $($field[0])_sha256 is $($field[2])" }
        }
    )
    if ($differing.Count -gt 0) { $refusals.Add("The candidate is not the reviewed candidate the release record names: $($differing -join '; ').") }
    # The engine must be the pinned engine of a tagged Pluri-Bot release whose published engine file has that hash.
    if ($null -eq $EngineReleases) { $refusals.Add("Pluri-Bot's release listing could not be read, so the candidate's engine cannot be checked.") }
    else {
        $pinned = @($EngineReleases | Where-Object { $_.tag -ceq $Pin.pluri_bot_tag -and -not $_.draft })
        if ($Candidate.EngineSha256 -cne $Pin.engine_sha256 -or $Pin.pluri_bot_tag -cne $Record.pluri_bot_tag -or $pinned.Count -ne 1 -or $pinned[0].engine_sha256 -cne $Pin.engine_sha256) { $refusals.Add("The candidate's engine is not the pinned engine of the published Pluri-Bot release $($Record.pluri_bot_tag).") }
    }
    if ($null -eq $Releases) { $refusals.Add("DLSS5-Bot's release listing could not be read."); return $refusals.ToArray() }
    $published = @($Releases | Where-Object { -not $_.draft })
    if (@($published | Where-Object { $_.tag -ceq $Tag }).Count -gt 0) { $refusals.Add("Release $Tag is already published; a published pair is never reused."); return $refusals.ToArray() }
    $pairs = @($published | ForEach-Object { $parsed = ConvertFrom-Dlss5PairTag ([string]$_.tag); if ($null -eq $parsed) { $refusals.Add("The published release $($_.tag) does not name a pair.") } else { [pscustomobject]@{ Tag = [string]$_.tag; Pair = $parsed } } })
    # The first release of the new line, v1-1, is published and a published release is never deleted, so a listing without a published
    # release is a wrong listing, not a first release.
    if ($published.Count -eq 0) { $refusals.Add("DLSS5-Bot's release listing holds no published release, so the candidate has no release to follow.") }
    else {
        $engine = 0
        $mission = 0
        foreach ($release in $pairs) { $engine = [Math]::Max($engine, $release.Pair.Engine); $mission = [Math]::Max($mission, $release.Pair.Mission) }
        if ($pair.Engine -lt $engine -or $pair.Mission -lt $mission -or ($pair.Engine -eq $engine -and $pair.Mission -eq $mission)) { $refusals.Add("Release $Tag is not higher than v$engine-$mission, the highest pair published, in one half and at least as high in the other.") }
        # The publication's guard: each published pair is at least as high as every earlier one in both halves, so the latest published release
        # holds the highest pair in both, and the record must have been prepared after exactly that release.
        $highest = 'v' + $engine + '-' + $mission
        $last = $Record.last_published
        if ($null -eq $last -or $last.tag -cne $highest -or ($Records.ContainsKey($highest) -and $Records[$highest].package_sha256 -cne $last.sha256)) { $refusals.Add("The release record's last published release, $(if ($null -eq $last) { 'none' } else { $last.tag }), is not $highest with the SHA-256 its record names, the latest published release.") }
        foreach ($release in $pairs) {
            if (-not $Records.ContainsKey($release.Tag)) { $refusals.Add("The published release $($release.Tag) has no release record, so its mission cannot be compared."); continue }
            if ($release.Pair.Mission -eq $pair.Mission -and $Records[$release.Tag].mission_sha256 -cne $Candidate.MissionSha256) { $refusals.Add("Mission version $($pair.Mission) was published by $($release.Tag) with another mission.") }
        }
        # The checks above already refuse an invalid published tag or a missing record.
        if ($published.Count -eq $pairs.Count -and @($pairs | Where-Object { -not $Records.ContainsKey($_.Tag) }).Count -eq 0) {
            foreach ($refusal in Get-Dlss5BaselineRefusals -Record $Record -Records $Records -Published @($pairs | ForEach-Object { $_.Tag })) {
                $refusals.Add($refusal)
            }
        }
    }

    return $refusals.ToArray()
}

function Invoke-Dlss5GitHubJson {
    param([Parameter(Mandatory)][string]$Endpoint, [switch]$List)

    # One GitHub API read through gh; a list is read across every page, which --slurp wraps in one array of pages. Null when the read fails,
    # which every caller treats as a listing that could not be read.
    $arguments = if ($List) { @('api', '--paginate', '--slurp', $Endpoint) } else { @('api', $Endpoint) }
    $text = (& gh @arguments 2>$null | Out-String)
    if ($LASTEXITCODE -ne 0 -or $text.Trim().Length -eq 0) { return $null }
    try { $value = $text | ConvertFrom-Json -DateKind String -NoEnumerate }
    catch { return $null }
    if (-not $List) { return $value }

    return ,@(foreach ($page in $value) { foreach ($item in $page) { $item } })
}

function ConvertFrom-Dlss5EngineRecord {
    param([Parameter(Mandatory)][string]$Tag, [AllowNull()]$Content)

    # One published new-line Pluri-Bot release as the publication checks read it, from the contents API response for its record on main. A
    # record that cannot be read has no known engine hash, so no check can rely on it. A record is filled in as its release goes on, so a
    # field it does not hold yet reads as unknown rather than failing strict mode.
    $unknown = [pscustomobject]@{ tag = $Tag; draft = $false; engine_sha256 = $null }
    if ($null -eq $Content) { return $unknown }
    try { $record = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(([string](Get-Dlss5RecordField $Content 'content')).Replace("`n", ''))) | ConvertFrom-Json -DateKind String }
    catch {
        # A response that is not base64 or holds no JSON is a record that cannot be read.
        return $unknown
    }
    if ($record -isnot [pscustomobject]) { return $unknown }
    $sha256 = Get-Dlss5RecordField $record 'engine_sha256'

    return [pscustomobject]@{ tag = $Tag; draft = $false; engine_sha256 = $(if ($null -eq $sha256) { $null } else { [string]$sha256 }) }
}

function Read-Dlss5ReleaseListing {
    param([Parameter(Mandatory)][string]$Repository)

    $listing = Invoke-Dlss5GitHubJson ('repos/' + $Repository + '/releases?per_page=100') -List
    if ($null -eq $listing) { return $null }

    return ,@($listing | ForEach-Object { [pscustomobject]@{ tag = [string]$_.tag_name; draft = [bool]$_.draft; assets = @($_.assets | ForEach-Object { [string]$_.name }) } })
}

function Read-Dlss5EngineReleases {
    # Pluri-Bot's releases with the engine hash their release records on its main branch give; null when the listing cannot be read, so the
    # checks refuse rather than pass.
    $listing = Read-Dlss5ReleaseListing -Repository $script:Dlss5EngineRepository
    if ($null -eq $listing) { return $null }
    $result = [Collections.Generic.List[object]]::new()
    foreach ($release in $listing) {
        if ($release.draft -or $null -eq (ConvertFrom-Dlss5EngineTag $release.tag)) { $result.Add([pscustomobject]@{ tag = $release.tag; draft = $release.draft; engine_sha256 = $null }); continue }
        $result.Add((ConvertFrom-Dlss5EngineRecord -Tag $release.tag -Content (Invoke-Dlss5GitHubJson ('repos/' + $script:Dlss5EngineRepository + '/contents/records/releases/' + $release.tag + '.json?ref=main'))))
    }

    return ,$result.ToArray()
}
