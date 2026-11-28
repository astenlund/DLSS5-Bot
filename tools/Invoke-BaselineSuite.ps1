# Runs the release suite against a frozen baseline package and keeps each case's result, so that a rerun runs only what an input changed.
#
# The result file, which -StatePath names and which -RecordFrom writes to -RecordPath, is UTF-8 JSON without a byte-order mark:
#   schema   1
#   inputs   what the results depend on:
#            baseline  the SHA-256 of the package under test (-BaselinePath)
#            shared    the SHA-256 of the text that every case may depend on: the text of each loaded test file without its cases, the
#                      helper scripts and the historical fixture packages that the test text names, and the two suite runner scripts
#            files     an object that maps the name of each loaded test file to the file's SHA-256
#   digest   the SHA-256 of the lines "<name><TAB><file><TAB><outcome>" for each case, then "guard<TAB><text>" for each guard failure, in
#            order and joined with LF, so that a record that lost, reordered or changed a result while its inputs stayed is refused
#   cases    an array of objects with the fields name, file, outcome (PASS or FAIL), ms (the elapsed milliseconds), message (the first line
#            of a failure, otherwise empty) and ranAt (the UTC time of the run, as yyyyMMddTHHmmssZ)
#   guards   an array that holds the first line of each failure that a test file's guard reported, each beginning with "FAIL "
# Every hash is lowercase hexadecimal. In the legacy release folders, inputs also held a "base" key with the hashes of the release folder's
# hello-world base and mission. This repository's tests read no base, because the cases that read it moved to Pluri-Bot, so the key and the
# rules that reran the cases reading the base are gone. A record that still holds the key is read as before, and the key is ignored.
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    # The package under test: the previous release's package bytes.
    [Parameter(Mandatory)][string]$BaselinePath,
    # The results of earlier baseline runs of this release, in the format above.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$StatePath,
    # The suite output of the baseline, with the carried and rerun results merged.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$OutputPath,
    # A predecessor's candidate-results.json. It is read only when -StatePath holds no usable results for these baseline bytes, and it is a
    # start only when it records the same baseline hash, no guard failure and a pass for every case.
    [Parameter(ParameterSetName = 'Run')][string]$StartFrom = '',
    [Parameter(ParameterSetName = 'Run')][switch]$Full,
    [string]$TestsPath = (Join-Path $PSScriptRoot '..\tests'),
    [string]$RunnerPath = (Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1'),
    # The runner removes this only after confirming the console host is restored, so its presence after a run means the restoration failed. Only read here, never deleted.
    [string]$ConsoleRecordPath = (Join-Path $env:LOCALAPPDATA 'DLSS5-ADDER\test-runs\console-delegation-restore.json'),
    # With -RecordFrom, nothing runs: the finished full suite output named here, of the copy named by -BaselinePath, is saved as -RecordPath for the next release to start from.
    [Parameter(Mandatory, ParameterSetName = 'Record')][string]$RecordFrom,
    [Parameter(ParameterSetName = 'Record')][string]$RecordPath = '',
    # The SHA-256 of the compact JSON that -InputsOnly printed before the suite ran.
    [Parameter(ParameterSetName = 'Record')][string]$ExpectedInputsSha256 = '',
    # With -RecordFrom, applies every check a record must pass and writes nothing.
    [Parameter(ParameterSetName = 'Record')][switch]$ValidateOnly,
    # Prints the current inputs and runs nothing, so a caller can tell whether they changed during a run.
    [Parameter(Mandatory, ParameterSetName = 'Inputs')][switch]$InputsOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Keeps the baseline's suite results current at the lowest cost that is still safe. The baseline is frozen, so a result can change only when an input does:
# a change inside a test file's cases reruns that file, and any change to code that the cases share reruns everything.
# A changed file with no recorded results is carried when its recorded guard stopped it and otherwise forces a full run, as does a file whose cases were all removed.
# A case marked live-input, or one that failed when last run, reruns on every run; a guard failure, which stops its whole file, is carried. Every other result is carried forward, and the output's NOTE lines record what was. Baseline failures are expected, so success here means a complete, recorded run;
# Compare-BaselineFailures.ps1 judges the failures. A new release's baseline is the previous release's candidate, so when -StartFrom names that release's recorded post-review run, the same rules start from it.
$schema = 1
# The runner starts the suite in the runner's own folder, so every path is made absolute before anything reads or passes it on.
$BaselinePath = [IO.Path]::GetFullPath($BaselinePath)
$TestsPath = [IO.Path]::GetFullPath($TestsPath)
$RunnerPath = [IO.Path]::GetFullPath($RunnerPath)
$ConsoleRecordPath = [IO.Path]::GetFullPath($ConsoleRecordPath)
if ($PSCmdlet.ParameterSetName -ceq 'Run') {
    $StatePath = [IO.Path]::GetFullPath($StatePath)
    $OutputPath = [IO.Path]::GetFullPath($OutputPath)
    if ($StartFrom.Length -gt 0) { $StartFrom = [IO.Path]::GetFullPath($StartFrom) }
}
$utf8 = [Text.UTF8Encoding]::new($false)

function Get-Sha256 {
    param([byte[]]$Bytes)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-FileSha256 {
    param([string]$Path)
    return Get-Sha256 ([IO.File]::ReadAllBytes($Path))
}

function Assert-DeclaredCoverage {
    param([string[]]$ReportedNames, [object[]]$RecordedGuards, [string]$Source)
    $declaredNames = @(Get-DeclaredCases -RecordedGuards $RecordedGuards)
    $missing = @($declaredNames | Where-Object { $_ -cnotin $ReportedNames })
    $unknown = @($ReportedNames | Where-Object { $_ -cnotin $declaredNames })
    if ($missing.Count -gt 0 -or $unknown.Count -gt 0) { throw "The results do not cover the declared cases ($($missing.Count) missing, $($unknown.Count) unknown): $Source" }
}

function Get-OptionalSha256 {
    param([string]$Path)
    if ([IO.File]::Exists($Path)) { return Get-FileSha256 $Path }
    return 'absent'
}

# A test file's cases, and its text without them: what every case may depend on.
function Read-TestFile {
    param([string]$Path)
    $errors = $null
    $tokens = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors.Count -gt 0) { throw "$Path does not parse: $($errors[0].Message)" }
    $cases = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq 'Invoke-Dlss5Case' }, $true))
    $outermost = @($cases | Where-Object {
            for ($parent = $_.Parent; $null -ne $parent; $parent = $parent.Parent) {
                if ($parent -is [Management.Automation.Language.CommandAst] -and $parent.GetCommandName() -ceq 'Invoke-Dlss5Case') { return $false }
            }
            return $true
        } | Sort-Object { $_.Extent.StartOffset } -Descending)
    $text = $ast.Extent.Text
    foreach ($case in $outermost) { $text = $text.Remove($case.Extent.StartOffset, $case.Extent.EndOffset - $case.Extent.StartOffset) }
    return @{ Cases = $outermost; Rest = $text }
}

# Blank lines are dropped so that adding or removing a whole case leaves no trace, and each multi-line string is added whole so that a blank line inside one still counts. Any other whitespace or comment change counts too, which at worst costs a full run.
function Get-SharedText {
    param([string]$Path)
    $rest = (Read-TestFile $Path).Rest
    $errors = $null
    $tokens = $null
    [void][Management.Automation.Language.Parser]::ParseInput($rest, [ref]$tokens, [ref]$errors)
    $lines = @($rest -split '\r?\n' | Where-Object { $_.Trim().Length -gt 0 })
    $strings = @($tokens | Where-Object { $_ -is [Management.Automation.Language.StringToken] -and $_.Extent.StartLineNumber -ne $_.Extent.EndLineNumber } | ForEach-Object { $_.Text })
    return (($lines + $strings) -join "`n")
}

function Get-LoadedTestNames {
    $mainName = 'Test-DLSS5Adder.ps1'
    $names = [Collections.Generic.List[string]]::new()
    $names.Add($mainName)
    foreach ($match in [regex]::Matches([IO.File]::ReadAllText((Join-Path $TestsPath $mainName)), "(?m)^\s*\. \(Join-Path \`$PSScriptRoot '([^']+)'\)")) { $names.Add($match.Groups[1].Value) }
    return $names.ToArray()
}

# Every case the loaded test files declare, apart from files one of the given guard failures stopped, so that results cannot claim to be complete without them.
function Get-DeclaredCases {
    param([object[]]$RecordedGuards = @())
    $declared = [Collections.Generic.List[string]]::new()
    foreach ($name in Get-LoadedTestNames) {
        if (Test-GuardFired $name $RecordedGuards) { continue }
        foreach ($case in (Read-TestFile (Join-Path $TestsPath $name)).Cases) {
            if ($case.CommandElements.Count -lt 2 -or $case.CommandElements[1] -isnot [Management.Automation.Language.StringConstantExpressionAst]) { throw "A case in $name has no constant name, so a record's coverage cannot be checked." }
            $declared.Add($case.CommandElements[1].Value)
        }
    }
    return $declared.ToArray()
}

# The cases marked as reading this machine's live state, whose results no recorded input can vouch for, so they run every time.
function Get-LiveCases {
    $live = [Collections.Generic.List[string]]::new()
    foreach ($name in Get-LoadedTestNames) {
        foreach ($case in @((Read-TestFile (Join-Path $TestsPath $name)).Cases | Where-Object { $_.Extent.Text -cmatch '#\s*live-input\b' })) {
            if ($case.CommandElements.Count -lt 2 -or $case.CommandElements[1] -isnot [Management.Automation.Language.StringConstantExpressionAst]) { throw "A case marked live-input in $name has no constant name." }
            $live.Add($case.CommandElements[1].Value)
        }
    }
    return $live.ToArray()
}

# A file's top-level guard stops it before any of its cases run, so edits inside those cases cannot change a result while the guard and the baseline stay the same.
function Test-GuardFired {
    param([string]$File, [object[]]$RecordedGuards)
    $added = [regex]::Matches((Read-TestFile (Join-Path $TestsPath $File)).Rest, "\`$script:Failures\.Add\('(FAIL [^']+)'\)")
    foreach ($match in $added) { if ($match.Groups[1].Value -cin $RecordedGuards) { return $true } }
    return $false
}

$fixturePattern = '(?<quote>[''"])(?<path>fixtures[\\/][^''"]+)\k<quote>'

function Get-SuiteInputs {
    $names = @(Get-LoadedTestNames)
    $files = [ordered]@{}
    $shared = [Text.StringBuilder]::new()
    $historical = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    $helpers = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $names) {
        $path = Join-Path $TestsPath $name
        $files[$name] = Get-FileSha256 $path
        [void]$shared.Append("=== $name`n").Append((Get-SharedText $path))
        $text = [IO.File]::ReadAllText($path)
        # The historical packages, which the tests name as fixtures\ paths relative to the tests folder, in single or double quotes and with either separator.
        foreach ($match in [regex]::Matches($text, $fixturePattern)) { [void]$historical.Add($match.Groups['path'].Value) }
        foreach ($match in [regex]::Matches($text, "Join-Path \`$PSScriptRoot '([^']+\.ps1)'")) { if ($match.Groups[1].Value -cnotin $names) { [void]$helpers.Add($match.Groups[1].Value) } }
    }
    # The other files the cases read or start, found by their paths in the test text so that a newly referenced one is covered too.
    foreach ($helper in $helpers) { [void]$shared.Append("=== $helper`n").Append((Get-OptionalSha256 (Join-Path $TestsPath $helper))) }
    # The scripts that start the suite set the conditions every case runs under.
    foreach ($runner in @($RunnerPath, (Join-Path (Split-Path -Parent $RunnerPath) 'Invoke-SuiteToFile.ps1'))) { [void]$shared.Append("=== $([IO.Path]::GetFileName($runner))`n").Append((Get-OptionalSha256 $runner)) }
    foreach ($relative in $historical) { [void]$shared.Append("=== $relative`n").Append((Get-OptionalSha256 (Join-Path $TestsPath $relative))) }

    return [ordered]@{
        baseline = Get-FileSha256 $BaselinePath
        shared   = Get-Sha256 ($utf8.GetBytes($shared.ToString()))
        files    = $files
    }
}

# Detects a record that lost or reordered results, or changed a case's name, file or outcome or a guard failure's text, while its inputs stayed.
function Get-ResultsDigest {
    param([object[]]$Cases, [object[]]$Guards)
    $lines = @($Cases | ForEach-Object { "$($_['name'])`t$($_['file'])`t$($_['outcome'])" }) + @($Guards | ForEach-Object { "guard`t$_" })
    return Get-Sha256 ($utf8.GetBytes($lines -join "`n"))
}

function Get-DuplicateCaseNames {
    param([object[]]$Cases)
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    return @($Cases | ForEach-Object { $_['name'] } | Where-Object { -not $names.Add($_) } | Select-Object -Unique)
}

function Test-RecordCases {
    param([object[]]$Cases)
    foreach ($case in $Cases) {
        if ($case -isnot [Collections.IDictionary]) { return $false }
        foreach ($key in @('name', 'file', 'message', 'ranAt')) { if ($case[$key] -isnot [string]) { return $false } }
        if ($case['name'].Length -eq 0 -or $case['outcome'] -cnotin @('PASS', 'FAIL') -or -not ($case['ms'] -is [int] -or $case['ms'] -is [long])) { return $false }
    }
    return @(Get-DuplicateCaseNames $Cases).Count -eq 0
}

function Read-Record {
    param([string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $null }
    try { $record = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable -Depth 10 }
    catch { return $null }
    if ($record -isnot [Collections.IDictionary] -or $record['schema'] -ne $schema) { return $null }
    $recorded = $record['inputs']
    if ($recorded -isnot [Collections.IDictionary] -or $recorded['files'] -isnot [Collections.IDictionary]) { return $null }
    foreach ($key in @('baseline', 'shared')) { if ($recorded[$key] -isnot [string]) { return $null } }
    if ($record['cases'] -isnot [array] -or $record['cases'].Count -eq 0 -or $record['guards'] -isnot [array]) { return $null }
    foreach ($guard in $record['guards']) { if ($guard -isnot [string]) { return $null } }
    if (-not (Test-RecordCases $record['cases']) -or $record['digest'] -cne (Get-ResultsDigest $record['cases'] $record['guards'])) { return $null }
    return $record
}

# Only a run that passed entirely is a usable start: any failure would mean these bytes were not the bytes that cleared the full checks.
# Returns the record, or the reason why it cannot be a start.
function Read-StartRecord {
    param([string]$Path, [string]$Sha256)
    $record = Read-Record $Path
    if ($null -eq $record) { return @{ Record = $null; Why = 'it is missing or is not a readable record' } }
    if ($record['inputs']['baseline'] -cne $Sha256) { return @{ Record = $null; Why = 'it records other baseline bytes' } }
    if ($record['guards'].Count -gt 0) { return @{ Record = $null; Why = 'it records a guard failure' } }
    if (@($record['cases'] | Where-Object { $_['outcome'] -cne 'PASS' }).Count -gt 0) { return @{ Record = $null; Why = 'it records a failing case' } }

    return @{ Record = $record; Why = '' }
}

function ConvertFrom-SuiteOutput {
    param([string[]]$Lines, [string]$RanAt, [string]$Source)

    # Exactly one summary anywhere, because lines from the output and error streams can arrive in either order and leave it short of the end.
    $summaries = @($Lines | Where-Object { $_ -match '^(ALL TESTS PASSED \(\d+\)|\d+ FAILED, \d+ PASSED)$' })
    if ($summaries.Count -ne 1) { throw "The suite run did not finish; its output is at $Source." }

    $cases = [Collections.Generic.List[hashtable]]::new()
    foreach ($line in $Lines) {
        if ($line -cmatch '^TIME (\d+) (PASS|FAIL) (\S+) (.+)$') { $cases.Add(@{ name = $Matches[4]; file = $Matches[3]; outcome = $Matches[2]; ms = [long]$Matches[1]; message = ''; ranAt = $RanAt }) }
    }
    # Only a failure's first line is kept: nothing downstream reads further, and a message's later lines cannot be told apart from other output.
    $guards = [Collections.Generic.List[string]]::new()
    foreach ($line in $Lines | Where-Object { $_.StartsWith('FAIL ', [StringComparison]::Ordinal) }) {
        $owner = @($cases | Where-Object { $_.outcome -ceq 'FAIL' -and $line.StartsWith("FAIL $($_.name): ", [StringComparison]::Ordinal) } | Select-Object -First 1)
        if ($owner.Count -gt 0) { $owner[0].message = $line.Substring(("FAIL $($owner[0].name): ").Length) }
        else { $guards.Add($line) }
    }
    foreach ($case in $cases | Where-Object { $_.outcome -ceq 'FAIL' -and $_.message.Length -eq 0 }) { $case.message = '(no message recorded)' }
    if ($cases.Count -eq 0) { throw "The suite run ran no cases; its output is at $Source." }
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($case in $cases) { if (-not $names.Add($case.name)) { throw "The suite run reported a case twice: $($case.name); its output is at $Source." } }
    # A summary that disagrees with the lines around it means lines were lost, so the run is not a record of anything.
    $passing = @($cases | Where-Object { $_.outcome -ceq 'PASS' }).Count
    $failing = $cases.Count - $passing + $guards.Count
    $counts = [regex]::Match($summaries[0], '^(?:ALL TESTS PASSED \((?<passed>\d+)\)|(?<failed>\d+) FAILED, (?<passed>\d+) PASSED)$')
    $summaryFailed = if ($counts.Groups['failed'].Success) { [int]$counts.Groups['failed'].Value } else { 0 }
    if ([int]$counts.Groups['passed'].Value -ne $passing -or $summaryFailed -ne $failing) { throw "The summary '$($summaries[0])' does not match the $passing passing and $failing failing results in $Source." }
    return @{ cases = $cases; guards = $guards; summary = $summaries[0] }
}

function Invoke-Run {
    param([string]$CaseFilter, [string]$FileFilter, [string]$RanAt)

    $partial = "$OutputPath.partial"
    if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
    $env:DLSS5_TEST_CASE_FILTER = $CaseFilter
    $env:DLSS5_TEST_FILE_FILTER = $FileFilter
    # The call shape of Invoke-Suite.ps1, with both paths absolute.
    try { & pwsh -NoProfile -File $RunnerPath -UpdaterPath $BaselinePath -OutputPath $partial | Out-Null }
    finally {
        $env:DLSS5_TEST_CASE_FILTER = ''
        $env:DLSS5_TEST_FILE_FILTER = ''
    }
    # A suite exit code cannot show this, because baseline failures are expected and exit nonzero.
    if ([IO.File]::Exists($ConsoleRecordPath)) { throw "The runner did not restore the console host; run Invoke-SuiteOffscreen.ps1 -RestoreOnly. The run's output is at $partial." }
    if (-not [IO.File]::Exists($partial)) { throw "The baseline run wrote no output (runner exit $LASTEXITCODE)." }

    $parsed = ConvertFrom-SuiteOutput -Lines @([IO.File]::ReadAllLines($partial)) -RanAt $RanAt -Source $partial
    [IO.File]::Delete($partial)
    return $parsed
}

function Write-AtomicText {
    param([string]$Path, [string]$Text)
    $temporary = "$Path.tmp"
    [IO.File]::WriteAllText($temporary, $Text, $utf8)
    [IO.File]::Move($temporary, $Path, $true)
}

$inputs = Get-SuiteInputs
$ranAt = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')

if ($PSCmdlet.ParameterSetName -ceq 'Inputs') {
    $inputs | ConvertTo-Json -Depth 10 -Compress
    exit 0
}

if ($PSCmdlet.ParameterSetName -ceq 'Record') {
    if ($ExpectedInputsSha256.Length -gt 0) {
        $inputJson = $inputs | ConvertTo-Json -Depth 10 -Compress
        if ((Get-Sha256 ($utf8.GetBytes($inputJson))) -cne $ExpectedInputsSha256) { throw 'The suite inputs changed before the results could be saved.' }
    }
    # The legacy default wrote the record beside the script, which here is the repository's tools folder.
    if (-not $ValidateOnly -and $RecordPath.Length -eq 0) { throw 'Give -RecordPath, or -ValidateOnly to write nothing.' }
    $lines = @([IO.File]::ReadAllLines($RecordFrom))
    # The suite names each case as it starts only when a filter is set.
    if (@($lines | Where-Object { $_.StartsWith('RUN ', [StringComparison]::Ordinal) }).Count -gt 0) { throw "Refused to record a filtered run: $RecordFrom" }
    $run = ConvertFrom-SuiteOutput -Lines $lines -RanAt $ranAt -Source $RecordFrom
    $failed = @($run.cases | Where-Object { $_.outcome -cne 'PASS' }).Count + @($run.guards).Count
    if ($failed -gt 0) { throw "Refused to record a run with $failed failures: $RecordFrom" }
    Assert-DeclaredCoverage -ReportedNames @($run.cases | ForEach-Object { $_.name }) -RecordedGuards @() -Source $RecordFrom
    if ($ValidateOnly) {
        "validated $($run.cases.Count) passing cases in $RecordFrom"
        exit 0
    }
    Write-AtomicText -Path $RecordPath -Text ([ordered]@{ schema = $schema; inputs = $inputs; digest = Get-ResultsDigest $run.cases.ToArray() @(); cases = $run.cases.ToArray(); guards = @() } | ConvertTo-Json -Depth 10)
    "recorded $($run.cases.Count) passing cases in $RecordPath"
    exit 0
}

foreach ($folder in @((Split-Path -Parent $OutputPath), (Split-Path -Parent $StatePath))) { $null = New-Item -ItemType Directory -Force -Path $folder }
$state = Read-Record $StatePath
$startedFrom = $null
$startRefused = $null
if (-not $Full -and $StartFrom.Length -gt 0 -and ($null -eq $state -or $state['inputs']['baseline'] -cne $inputs.baseline)) {
    $found = Read-StartRecord -Path $StartFrom -Sha256 $inputs.baseline
    if ($null -ne $found.Record) { $state = $found.Record; $startedFrom = $StartFrom }
    else { $startRefused = "NOTE not started from ${StartFrom}: $($found.Why)" }
}

$reason = $null
if ($Full) { $reason = 'requested' }
elseif ($null -eq $state) { $reason = 'no usable earlier results' }
elseif ($state['inputs']['baseline'] -cne $inputs.baseline) { $reason = 'the baseline changed' }
elseif ($state['inputs']['shared'] -cne $inputs.shared) { $reason = 'code the cases share changed' }

$changedFiles = [Collections.Generic.List[string]]::new()
$guardedFiles = [Collections.Generic.List[string]]::new()
if ($null -eq $reason) {
    foreach ($file in @($inputs.files.Keys | Where-Object { -not $state['inputs']['files'].ContainsKey($_) -or $state['inputs']['files'][$_] -cne $inputs.files[$_] })) {
        if (@($state['cases'] | Where-Object { $_['file'] -ceq $file }).Count -gt 0) {
            if (@((Read-TestFile (Join-Path $TestsPath $file)).Cases).Count -eq 0) { $reason = "$file no longer declares any cases" }
            else { $changedFiles.Add($file) }
        }
        elseif (Test-GuardFired $file $state['guards']) { $guardedFiles.Add($file) }
        else { $reason = "$file changed and has no earlier results" }
    }
}

$notes = [Collections.Generic.List[string]]::new()
if ($null -ne $startRefused) { $notes.Add($startRefused) }
$cases = [Collections.Generic.List[hashtable]]::new()
$guards = @()
if ($null -ne $reason) {
    $run = Invoke-Run -CaseFilter '' -FileFilter '' -RanAt $ranAt
    foreach ($case in $run.cases) { $cases.Add($case) }
    $guards = @($run.guards)
    $notes.Add("NOTE full run at ${ranAt}: $reason; nothing carried")
}
else {
    if ($null -ne $startedFrom) { $notes.Add("NOTE started from ${startedFrom}: the recorded post-review run of these same bytes") }
    foreach ($case in @($state['cases'])) { $cases.Add($case) }
    $guards = @($state['guards'])
    foreach ($file in $guardedFiles) { $notes.Add("NOTE carried: $file changed inside its cases, but its guard stops it before any case runs against this baseline") }
    $rerunNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

    if ($changedFiles.Count -gt 0) {
        $run = Invoke-Run -CaseFilter '' -FileFilter ($changedFiles -join ';') -RanAt $ranAt
        foreach ($file in $changedFiles) {
            if (@($run.cases | Where-Object { $_.file -ceq $file }).Count -eq 0) { throw "The rerun of $file ran none of its cases." }
            $notes.Add("NOTE rerun at ${ranAt}: $file changed inside its cases")
        }
        foreach ($case in @($cases | Where-Object { $_.file -cin $changedFiles })) { [void]$cases.Remove($case) }
        foreach ($case in $run.cases) { $cases.Add($case); [void]$rerunNames.Add($case.name) }
    }

    # Ordinal like every other name comparison here, so two names differing only in case stay two entries.
    $singleCases = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in @(Get-LiveCases | Where-Object { $name = $_; @($cases | Where-Object { $_['name'] -ceq $name }).Count -gt 0 })) { $singleCases[$name] = 'it reads live machine state' }
    # A failure can come from a timeout or another transient condition of this machine, and carrying it would hold the comparison on it until a full run.
    foreach ($case in @($cases | Where-Object { $_['outcome'] -ceq 'FAIL' })) { if (-not $singleCases.Contains($case['name'])) { $singleCases[$case['name']] = 'it failed when last run' } }
    $names = @($singleCases.Keys | Where-Object { -not $rerunNames.Contains($_) })
    if ($names.Count -gt 0) {
        # The suite matches case names case-insensitively, and names here are ordinal, so the pattern turns that off: otherwise a carried case differing only in case would rerun too, and the merge would refuse the duplicate.
        $filter = '(?-i)^(' + (@($names | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')$'
        $run = Invoke-Run -CaseFilter $filter -FileFilter '' -RanAt $ranAt
        foreach ($name in $names) {
            if (@($run.cases | Where-Object { $_.name -ceq $name }).Count -ne 1) { throw "A case that had to rerun did not run exactly once: $name" }
            foreach ($case in @($cases | Where-Object { $_.name -ceq $name })) { [void]$cases.Remove($case) }
            $notes.Add("NOTE rerun at ${ranAt}: $($singleCases[$name]): $name")
        }
        foreach ($case in $run.cases) { $cases.Add($case); [void]$rerunNames.Add($case.name) }
    }

    $carried = @($cases | Where-Object { -not $rerunNames.Contains($_.name) })
    foreach ($group in @($carried | Group-Object { $_.file } -CaseSensitive | Sort-Object Name)) {
        $times = @($group.Group | ForEach-Object { $_.ranAt } | Sort-Object -Unique)
        $notes.Add("NOTE carried: $($group.Count) cases of $($group.Name), last run at $($times -join ', ')")
    }
    if ($rerunNames.Count -eq 0 -and $guardedFiles.Count -eq 0) { $notes.Add("NOTE checked at ${ranAt}: no input changed; every result carried") }
}

# Checked on the merged results, before anything is written, so that a run or record missing a case cannot pass for a complete one.
Assert-DeclaredCoverage -ReportedNames @($cases | ForEach-Object { $_['name'] }) -RecordedGuards @($guards) -Source "$StatePath; rerun with -Full"
# A record naming a case twice would be refused when next read, and a candidate record could then repeat the same merge.
$duplicates = @(Get-DuplicateCaseNames $cases.ToArray())
if ($duplicates.Count -gt 0) { throw "A case name is reported twice: $($duplicates -join ', '). Rename one; nothing was written." }

$text = [Text.StringBuilder]::new()
foreach ($note in $notes) { [void]$text.Append($note).Append("`r`n") }
$failed = @($guards).Count
foreach ($case in $cases) {
    if ($case.outcome -ceq 'FAIL') { $failed++; [void]$text.Append("FAIL $($case.name): $($case.message)`r`n") }
    else { [void]$text.Append("PASS $($case.name)`r`n") }
    [void]$text.Append("TIME $($case.ms) $($case.outcome) $($case.file) $($case.name)`r`n")
}
foreach ($guard in $guards) { [void]$text.Append($guard).Append("`r`n") }
foreach ($case in @($cases | Sort-Object { $_['ms'] } -Descending | Select-Object -First 15)) { [void]$text.Append("SLOW $($case['ms']) ms $($case['name'])`r`n") }
$passed = @($cases | Where-Object { $_.outcome -ceq 'PASS' }).Count
[void]$text.Append($(if ($failed -gt 0) { "$failed FAILED, $passed PASSED" } else { "ALL TESTS PASSED ($passed)" })).Append("`r`n")

# The output goes first: a crash before the state is written leaves the earlier state, and the next run redoes this one.
Write-AtomicText -Path $OutputPath -Text $text.ToString()
Write-AtomicText -Path $StatePath -Text ([ordered]@{ schema = $schema; inputs = $inputs; digest = Get-ResultsDigest $cases.ToArray() @($guards); cases = $cases.ToArray(); guards = @($guards) } | ConvertTo-Json -Depth 10)
$notes
"$failed failed, $passed passed (expected failures are judged by Compare-BaselineFailures.ps1)"
exit 0
