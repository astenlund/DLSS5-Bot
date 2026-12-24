# Dot-sourced by Invoke-BaselineSuite.ps1, Invoke-CandidateSuite.ps1 and Invoke-Suite.ps1: the suite inputs, the results record, the
# carry rules, the suite's verdict and the off-screen run they share. The caller sets $TestsPath, $RunnerPath and $ConsoleRecordPath as
# absolute paths before calling a function that reads them.
#
# The results record is UTF-8 JSON without a byte-order mark:
#   schema   1
#   inputs   what the results depend on:
#            baseline  the SHA-256 of the package under test (for a candidate record, the candidate package)
#            shared    the SHA-256 of the text that every case may depend on: the text of each loaded test file without its cases, the
#                      helper scripts, the test harness among them, the historical fixture packages that the test text names, and
#                      the two suite runner scripts
#            files     an object that maps the name of each loaded test file to the file's SHA-256
#   digest   the SHA-256 of the lines "<name><TAB><file><TAB><outcome>" for each case, then "guard<TAB><text>" for each guard failure, in
#            order and joined with LF, so that a record that lost, reordered or changed a result while its inputs stayed is refused
#   cases    an array of objects with the fields name, file, outcome (PASS or FAIL), ms (the elapsed milliseconds), message (the first line
#            of a failure, otherwise empty), ranAt (the UTC time of the run, as yyyyMMddTHHmmssZ) and ranOn (the SHA-256 of the package the
#            case last ran against). A case whose ranOn differs from inputs.baseline was carried from an earlier package's run. A case
#            without ranOn ran on inputs.baseline: records written before the field existed held only complete runs of their own package.
#   guards   an array that holds the first line of each failure that a test file's guard reported, each beginning with "FAIL "
# Every hash is lowercase hexadecimal. In the legacy release folders, inputs also held a "base" key with the hashes of the release folder's
# hello-world base and mission. This repository's tests read no base, because the cases that read it moved to Pluri-Bot, so the key and the
# rules that reran the cases reading the base are gone. A record that still holds the key is read as before, and the key is ignored.
Set-StrictMode -Version Latest

$script:ResultsSchema = 1
$script:Utf8 = [Text.UTF8Encoding]::new($false)
# The file name that the mission declares, which a package must run under for the cases' expected messages; Release-Common.ps1 holds the same name.
$script:SuitePackageName = 'DLSS5-Bot.cmd'
# The command that declares a case, and the summary that ends a run, both as Pluri-Bot's test harness has them. A run whose filter selected the
# cases passes with the partial summary, so its result cannot be taken for the whole suite's.
$script:CaseCommand = 'Invoke-PluriBotCase'
$script:SummaryPattern = '^(?:(?<whole>ALL TESTS PASSED) \((?<passed>\d+)\)|(?<partial>PARTIAL RUN PASSED) \((?<passed>\d+)\): .+|(?<failed>\d+) FAILED, (?<passed>\d+) PASSED)$'
$script:FixturePattern = '(?<quote>[''"])(?<path>fixtures[\\/][^''"]+)\k<quote>'

function Get-Sha256 {
    param([byte[]]$Bytes)
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function Get-FileSha256 {
    param([string]$Path)
    return Get-Sha256 ([IO.File]::ReadAllBytes($Path))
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
    $cases = @($ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq $script:CaseCommand }, $true))
    $outermost = @($cases | Where-Object {
            for ($parent = $_.Parent; $null -ne $parent; $parent = $parent.Parent) {
                if ($parent -is [Management.Automation.Language.CommandAst] -and $parent.GetCommandName() -ceq $script:CaseCommand) { return $false }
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

# The main test file and the test files it loads. The harness that it loads too declares no cases and counts as a helper script.
function Get-LoadedTestNames {
    $mainName = 'Test-DLSS5Adder.ps1'
    $names = [Collections.Generic.List[string]]::new()
    $names.Add($mainName)
    foreach ($match in [regex]::Matches([IO.File]::ReadAllText((Join-Path $TestsPath $mainName)), "(?m)^\s*\. \(Join-Path \`$PSScriptRoot '(Test-[^']+)'\)")) { $names.Add($match.Groups[1].Value) }
    return $names.ToArray()
}

# The constant name of each case a test file declares; a case without one makes the file's coverage uncheckable.
function Get-CaseNames {
    param([string]$File)
    foreach ($case in @((Read-TestFile (Join-Path $TestsPath $File)).Cases | Sort-Object { $_.Extent.StartOffset })) {
        if ($case.CommandElements.Count -lt 2 -or $case.CommandElements[1] -isnot [Management.Automation.Language.StringConstantExpressionAst]) { throw "A case in $File has no constant name, so a record's coverage cannot be checked." }
        $case.CommandElements[1].Value
    }
}

# Every case the loaded test files declare, apart from files one of the given guard failures stopped, so that results cannot claim to be complete without them.
function Get-DeclaredCases {
    param([object[]]$RecordedGuards = @())
    $declared = [Collections.Generic.List[string]]::new()
    foreach ($name in Get-LoadedTestNames) {
        if (Test-GuardFired $name $RecordedGuards) { continue }
        foreach ($case in @(Get-CaseNames $name)) { $declared.Add($case) }
    }
    return $declared.ToArray()
}

function Assert-DeclaredCoverage {
    param([string[]]$ReportedNames, [object[]]$RecordedGuards, [string]$Source)
    $declaredNames = @(Get-DeclaredCases -RecordedGuards $RecordedGuards)
    $missing = @($declaredNames | Where-Object { $_ -cnotin $ReportedNames })
    $unknown = @($ReportedNames | Where-Object { $_ -cnotin $declaredNames })
    if ($missing.Count -gt 0 -or $unknown.Count -gt 0) { throw "The results do not cover the declared cases ($($missing.Count) missing, $($unknown.Count) unknown): $Source" }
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

# A file's top-level guard stops it before any of its cases run, so edits inside those cases cannot change a result while the guard and the package stay the same.
function Test-GuardFired {
    param([string]$File, [object[]]$RecordedGuards)
    $added = [regex]::Matches((Read-TestFile (Join-Path $TestsPath $File)).Rest, "\`$script:Failures\.Add\('(FAIL [^']+)'\)")
    foreach ($match in $added) { if ($match.Groups[1].Value -cin $RecordedGuards) { return $true } }
    return $false
}

function Get-SuiteInputs {
    param([string]$PackagePath)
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
        foreach ($match in [regex]::Matches($text, $script:FixturePattern)) { [void]$historical.Add($match.Groups['path'].Value) }
        foreach ($match in [regex]::Matches($text, "Join-Path \`$PSScriptRoot '([^']+\.ps1)'")) { if ($match.Groups[1].Value -cnotin $names) { [void]$helpers.Add($match.Groups[1].Value) } }
    }
    # The other files the cases read or start, found by their paths in the test text so that a newly referenced one is covered too.
    foreach ($helper in $helpers) { [void]$shared.Append("=== $helper`n").Append((Get-OptionalSha256 (Join-Path $TestsPath $helper))) }
    # The scripts that start the suite set the conditions every case runs under.
    foreach ($runner in @($RunnerPath, (Join-Path (Split-Path -Parent $RunnerPath) 'Invoke-SuiteToFile.ps1'))) { [void]$shared.Append("=== $([IO.Path]::GetFileName($runner))`n").Append((Get-OptionalSha256 $runner)) }
    foreach ($relative in $historical) { [void]$shared.Append("=== $relative`n").Append((Get-OptionalSha256 (Join-Path $TestsPath $relative))) }

    return [ordered]@{
        baseline = Get-FileSha256 $PackagePath
        shared   = Get-Sha256 ($script:Utf8.GetBytes($shared.ToString()))
        files    = $files
    }
}

# Detects a record that lost or reordered results, or changed a case's name, file or outcome or a guard failure's text, while its inputs stayed.
function Get-ResultsDigest {
    param([object[]]$Cases, [object[]]$Guards)
    $lines = @($Cases | ForEach-Object { "$($_['name'])`t$($_['file'])`t$($_['outcome'])" }) + @($Guards | ForEach-Object { "guard`t$_" })
    return Get-Sha256 ($script:Utf8.GetBytes($lines -join "`n"))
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
        if ($case.Contains('ranOn') -and -not ($case['ranOn'] -is [string] -and $case['ranOn'] -cmatch '\A[0-9a-f]{64}\z')) { return $false }
    }
    return @(Get-DuplicateCaseNames $Cases).Count -eq 0
}

# Gives every case of a record read from disk its ranOn, so later code never has to tell an absent field from a present one.
function Complete-RanOn {
    param([Collections.IDictionary]$Record)
    foreach ($case in $Record['cases']) { if (-not $case.Contains('ranOn')) { $case['ranOn'] = $Record['inputs']['baseline'] } }
}

function Read-Record {
    param([string]$Path)
    if (-not [IO.File]::Exists($Path)) { return $null }
    try { $record = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable -Depth 10 -DateKind String }
    catch { return $null }
    if ($record -isnot [Collections.IDictionary] -or $record['schema'] -ne $script:ResultsSchema) { return $null }
    $recorded = $record['inputs']
    if ($recorded -isnot [Collections.IDictionary] -or $recorded['files'] -isnot [Collections.IDictionary]) { return $null }
    foreach ($key in @('baseline', 'shared')) { if ($recorded[$key] -isnot [string]) { return $null } }
    if ($record['cases'] -isnot [array] -or $record['cases'].Count -eq 0 -or $record['guards'] -isnot [array]) { return $null }
    foreach ($guard in $record['guards']) { if ($guard -isnot [string]) { return $null } }
    if (-not (Test-RecordCases $record['cases']) -or $record['digest'] -cne (Get-ResultsDigest $record['cases'] $record['guards'])) { return $null }
    Complete-RanOn $record
    return $record
}

# Only a run that passed entirely is a usable start: any failure would mean these bytes were not the bytes that cleared the full checks.
# A case the record carried from an earlier package counts as passing, as the release procedure decided. Returns the record, or the reason why it cannot be a start.
function Read-StartRecord {
    param([string]$Path, [string]$Sha256)
    $record = Read-Record $Path
    if ($null -eq $record) { return @{ Record = $null; Why = 'it is missing or is not a readable record' } }
    if ($record['inputs']['baseline'] -cne $Sha256) { return @{ Record = $null; Why = 'it records other baseline bytes' } }
    if ($record['guards'].Count -gt 0) { return @{ Record = $null; Why = 'it records a guard failure' } }
    if (@($record['cases'] | Where-Object { $_['outcome'] -cne 'PASS' }).Count -gt 0) { return @{ Record = $null; Why = 'it records a failing case' } }

    return @{ Record = $record; Why = '' }
}

# The number of a record's cases that it carried from an earlier package's run.
function Get-CarriedCount {
    param([Collections.IDictionary]$Record)
    return @($Record['cases'] | Where-Object { $_['ranOn'] -cne $Record['inputs']['baseline'] }).Count
}

# What the carry rules rerun from earlier results: Reason names why everything must run, or is null; otherwise ChangedFiles rerun whole and
# GuardedFiles are carried because a recorded guard stops them. With -IgnorePackage the package hash is not compared, as for a candidate that
# starts from the previous candidate's results.
function Get-CarryPlan {
    param([Collections.IDictionary]$State, [Collections.IDictionary]$Inputs, [switch]$IgnorePackage)
    $plan = @{ Reason = $null; ChangedFiles = [Collections.Generic.List[string]]::new(); GuardedFiles = [Collections.Generic.List[string]]::new() }
    if (-not $IgnorePackage -and $State['inputs']['baseline'] -cne $Inputs.baseline) { $plan.Reason = 'the baseline changed'; return $plan }
    if ($State['inputs']['shared'] -cne $Inputs.shared) { $plan.Reason = 'code the cases share changed'; return $plan }
    foreach ($file in @($Inputs.files.Keys | Where-Object { -not $State['inputs']['files'].Contains($_) -or $State['inputs']['files'][$_] -cne $Inputs.files[$_] })) {
        if (@($State['cases'] | Where-Object { $_['file'] -ceq $file }).Count -gt 0) {
            if (@((Read-TestFile (Join-Path $TestsPath $file)).Cases).Count -eq 0) { $plan.Reason = "$file no longer declares any cases"; return $plan }
            $plan.ChangedFiles.Add($file)
        }
        elseif (Test-GuardFired $file $State['guards']) { $plan.GuardedFiles.Add($file) }
        else { $plan.Reason = "$file changed and has no earlier results"; return $plan }
    }

    return $plan
}

function ConvertFrom-SuiteOutput {
    param([string[]]$Lines, [string]$RanAt, [string]$RanOn, [string]$Source, [switch]$Filtered)

    # Exactly one summary anywhere, because lines from the output and error streams can arrive in either order and leave it short of the end.
    $summaries = @($Lines | Where-Object { $_ -cmatch $script:SummaryPattern })
    if ($summaries.Count -ne 1) { throw "The suite run did not finish; its output is at $Source." }
    $counts = [regex]::Match($summaries[0], $script:SummaryPattern)
    # A pass for the other kind of run means that the suite did not see the filters this run was given, or saw filters it was not given.
    if ($counts.Groups[$(if ($Filtered) { 'whole' } else { 'partial' })].Success) { throw "The summary '$($summaries[0])' is not the summary of a $(if ($Filtered) { 'filtered' } else { 'whole' }) run; its output is at $Source." }

    $cases = [Collections.Generic.List[hashtable]]::new()
    foreach ($line in $Lines) {
        if ($line -cmatch '^TIME (\d+) (PASS|FAIL) (\S+) (.+)$') { $cases.Add(@{ name = $Matches[4]; file = $Matches[3]; outcome = $Matches[2]; ms = [long]$Matches[1]; message = ''; ranAt = $RanAt; ranOn = $RanOn }) }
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
    $summaryFailed = if ($counts.Groups['failed'].Success) { [int]$counts.Groups['failed'].Value } else { 0 }
    if ([int]$counts.Groups['passed'].Value -ne $passing -or $summaryFailed -ne $failing) { throw "The summary '$($summaries[0])' does not match the $passing passing and $failing failing results in $Source." }
    return @{ cases = $cases; guards = $guards; summary = $summaries[0] }
}

# Runs the suite against a package through the off-screen runner and parses its output; the filters select cases as Invoke-Suite.ps1 does.
# A package names itself in its messages by the name it runs under, and the cases expect the name its mission declares, so a package
# stored under another name, such as a release folder's baseline.cmd, runs from a copy under that name beside the output.
function Invoke-SuiteRun {
    param([string]$PackagePath, [string]$OutputPath, [string]$CaseFilter, [string]$FileFilter, [string]$RanAt)

    $partial = "$OutputPath.partial"
    if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
    $staging = "$OutputPath.package"
    $runPath = $PackagePath
    if ([IO.Path]::GetFileName($PackagePath) -cne $script:SuitePackageName) {
        if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
        [void][IO.Directory]::CreateDirectory($staging)
        $runPath = Join-Path $staging $script:SuitePackageName
        [IO.File]::Copy($PackagePath, $runPath)
    }
    $env:PLURI_BOT_TEST_CASE_FILTER = $CaseFilter
    $env:PLURI_BOT_TEST_FILE_FILTER = $FileFilter
    # The call shape of Invoke-Suite.ps1, with both paths absolute.
    try { & pwsh -NoProfile -File $RunnerPath -UpdaterPath $runPath -OutputPath $partial | Out-Null }
    finally {
        $env:PLURI_BOT_TEST_CASE_FILTER = ''
        $env:PLURI_BOT_TEST_FILE_FILTER = ''
        if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
    }
    # A suite exit code cannot show this, because failures exit nonzero whether or not the host was restored.
    if ([IO.File]::Exists($ConsoleRecordPath)) { throw "The runner did not restore the console host; run Invoke-SuiteOffscreen.ps1 -RestoreOnly. The run's output is at $partial." }
    if (-not [IO.File]::Exists($partial)) { throw "The suite run wrote no output (runner exit $LASTEXITCODE)." }

    $parsed = ConvertFrom-SuiteOutput -Lines @([IO.File]::ReadAllLines($partial)) -RanAt $RanAt -RanOn (Get-FileSha256 $PackagePath) -Source $partial -Filtered:($CaseFilter.Length -gt 0 -or $FileFilter.Length -gt 0)
    [IO.File]::Delete($partial)
    return $parsed
}

# A regular expression that selects exactly the given case names. The suite matches case names case-insensitively, and names here are
# ordinal, so the pattern turns that off: otherwise a case differing only in case would run too, and the merge would refuse the duplicate.
function Get-CaseFilter {
    param([string[]]$Names)
    return '(?-i)^(' + (@($Names | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')$'
}

# The suite output of merged results: the notes, each case's result and time, the guard failures, the slowest cases and the summary.
function Format-SuiteOutput {
    param([string[]]$Notes, [object[]]$Cases, [object[]]$Guards)
    $text = [Text.StringBuilder]::new()
    foreach ($note in $Notes) { [void]$text.Append($note).Append("`r`n") }
    $failed = @($Guards).Count
    foreach ($case in $Cases) {
        if ($case['outcome'] -ceq 'FAIL') { $failed++; [void]$text.Append("FAIL $($case['name']): $($case['message'])`r`n") }
        else { [void]$text.Append("PASS $($case['name'])`r`n") }
        [void]$text.Append("TIME $($case['ms']) $($case['outcome']) $($case['file']) $($case['name'])`r`n")
    }
    foreach ($guard in $Guards) { [void]$text.Append($guard).Append("`r`n") }
    foreach ($case in @($Cases | Sort-Object { $_['ms'] } -Descending | Select-Object -First 15)) { [void]$text.Append("SLOW $($case['ms']) ms $($case['name'])`r`n") }
    $passed = @($Cases | Where-Object { $_['outcome'] -ceq 'PASS' }).Count
    [void]$text.Append($(if ($failed -gt 0) { "$failed FAILED, $passed PASSED" } else { "ALL TESTS PASSED ($passed)" })).Append("`r`n")
    return @{ Text = $text.ToString(); Failed = $failed; Passed = $passed }
}

function ConvertTo-RecordText {
    param([Collections.IDictionary]$Inputs, [object[]]$Cases, [object[]]$Guards)
    return [ordered]@{ schema = $script:ResultsSchema; inputs = $Inputs; digest = Get-ResultsDigest $Cases @($Guards); cases = $Cases; guards = @($Guards) } | ConvertTo-Json -Depth 10
}

function Write-AtomicText {
    param([string]$Path, [string]$Text)
    $temporary = "$Path.tmp"
    [IO.File]::WriteAllText($temporary, $Text, $script:Utf8)
    [IO.File]::Move($temporary, $Path, $true)
}
