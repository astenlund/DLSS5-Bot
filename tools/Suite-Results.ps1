# Dot-sourced by Invoke-FullSuite.ps1 and Invoke-Suite.ps1: the suite inputs, the state file, the suite's verdict and the off-screen run.
# The caller sets the paths that a function reads, as absolute paths, before calling it: $TestsPath for the test files, and for
# Invoke-FullSuite.ps1's functions also $PackagePath, $RepositoryPath, $RunnerPath and $ConsoleRecordPath.
#
# The state file holds one release's results for one package, as UTF-8 JSON without a byte-order mark:
#   schema   2
#   inputs   what the results depend on:
#            package   the SHA-256 of the package under test
#            code      the SHA-256 of the lines "<path><TAB><SHA-256>" of every file in the folders that $script:CodeFolders names
#   cases    an array of objects with the fields name, file, outcome (PASS or FAIL), ms (the elapsed milliseconds), message (the first line
#            of a failure, otherwise empty) and ranAt (the UTC time of the run, as yyyyMMddTHHmmssZ)
#   running  null, or for a run that started and has not been merged, an object with its ranAt and whether it was filtered. The output of
#            such a run is in the .partial file beside the suite output, and cases holds only the passes that the run adopted.
# Every hash is lowercase hexadecimal.
Set-StrictMode -Version Latest

$script:StateSchema = 2
$script:Utf8 = [Text.UTF8Encoding]::new($false)
# Every folder whose files a case, the suite's runners or the package build read.
$script:CodeFolders = @('tests', 'tools', 'engine', 'mission-dlss5', '.github/workflows')
# The file name that the mission declares, which a package must run under for the cases' expected messages; Release-Common.ps1 holds the same name.
$script:SuitePackageName = 'DLSS5-Bot.cmd'
# The command that declares a case, and the summary that ends a run, both as Pluri-Bot's test harness has them. A run whose filter selected the
# cases passes with the partial summary, so its result cannot be taken for the whole suite's.
$script:CaseCommand = 'Invoke-PluriBotCase'
$script:SummaryPattern = '^(?:(?<whole>ALL TESTS PASSED) \((?<passed>\d+)\)|(?<partial>PARTIAL RUN PASSED) \((?<passed>\d+)\): .+|(?<failed>\d+) FAILED, (?<passed>\d+) PASSED)$'

function Get-Sha256 {
    param([byte[]]$Bytes)

    return [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Bytes))
}

# The main test file and the test files it loads. The harness that it loads too declares no cases.
function Get-LoadedTestNames {
    $mainName = 'Test-DLSS5Adder.ps1'
    $names = [Collections.Generic.List[string]]::new()
    $names.Add($mainName)
    foreach ($match in [regex]::Matches([IO.File]::ReadAllText((Join-Path $TestsPath $mainName)), "(?m)^\s*\. \(Join-Path \`$PSScriptRoot '(Test-[^']+)'\)")) { $names.Add($match.Groups[1].Value) }

    return $names.ToArray()
}

# Every case that the loaded test files declare, with its file and whether it is marked live-input, so that results cannot claim to be
# complete without it. A case without a constant name, or a name declared twice, would make that coverage uncheckable.
function Get-DeclaredCases {
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($file in Get-LoadedTestNames) {
        $errors = $null
        $tokens = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $TestsPath $file), [ref]$tokens, [ref]$errors)
        if ($errors.Count -gt 0) { throw "$file does not parse: $($errors[0].Message)" }
        $commands = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq $script:CaseCommand }, $true)
        foreach ($command in $commands | Sort-Object { $_.Extent.StartOffset }) {
            if ($command.CommandElements.Count -lt 2 -or $command.CommandElements[1] -isnot [Management.Automation.Language.StringConstantExpressionAst]) { throw "A case in $file has no constant name, so the coverage of a run cannot be checked." }
            $name = $command.CommandElements[1].Value
            if (-not $seen.Add($name)) { throw "Two cases are named: $name. Rename one; nothing ran." }
            @{ name = $name; file = $file; live = $command.Extent.Text -cmatch '#\s*live-input\b' }
        }
    }
}

function Get-SuiteInputs {
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($folder in $script:CodeFolders) {
        foreach ($path in [IO.Directory]::GetFiles((Join-Path $RepositoryPath $folder), '*', [IO.SearchOption]::AllDirectories)) {
            $lines.Add([IO.Path]::GetRelativePath($RepositoryPath, $path).Replace([char]92, [char]47) + "`t" + (Get-Sha256 ([IO.File]::ReadAllBytes($path))))
        }
    }
    $lines.Sort([StringComparer]::Ordinal)

    return [ordered]@{ package = Get-Sha256 ([IO.File]::ReadAllBytes($PackagePath)); code = Get-Sha256 ($script:Utf8.GetBytes($lines -join "`n")) }
}

function Test-SameInputs {
    param([Collections.IDictionary]$Left, [Collections.IDictionary]$Right)

    return $Left['package'] -ceq $Right['package'] -and $Left['code'] -ceq $Right['code']
}

# The state of an earlier run, or null when there is none or it cannot be read, which costs a run of every case.
function Read-SuiteState {
    param([string]$Path)

    if (-not [IO.File]::Exists($Path)) { return $null }
    try { $state = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable -Depth 10 }
    catch { return $null }
    if ($state -isnot [Collections.IDictionary] -or $state['schema'] -ne $script:StateSchema) { return $null }

    return $state
}

function Write-SuiteState {
    param([string]$Path, [Collections.IDictionary]$Inputs, [object[]]$Cases, [Collections.IDictionary]$Running)

    Write-AtomicText -Path $Path -Text ([ordered]@{ schema = $script:StateSchema; inputs = $Inputs; cases = @($Cases); running = $Running } | ConvertTo-Json -Depth 10)
}

# A suite that a killed caller left behind can still be writing its output, which must then be neither read nor deleted.
function Assert-NoLiveRun {
    param([string]$PartialPath)

    if (-not [IO.File]::Exists($PartialPath)) { return }
    try { [IO.File]::Open($PartialPath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None).Dispose() }
    catch [IO.IOException] { throw "Another run is still writing ${PartialPath}; wait for it to finish." }
}

# The cases that the output's TIME lines report.
function Read-CaseLines {
    param([string[]]$Lines, [string]$RanAt)

    foreach ($line in $Lines) {
        if ($line -cmatch '^TIME (\d+) (PASS|FAIL) (\S+) (.+)$') { @{ name = $Matches[4]; file = $Matches[3]; outcome = $Matches[2]; ms = [long]$Matches[1]; message = ''; ranAt = $RanAt } }
    }
}

# The cases that a run which was never merged reported before it stopped. A run that did reach its summary counts only when its output is valid.
function Read-InterruptedCases {
    param([Collections.IDictionary]$Running, [string]$PartialPath)

    if ($null -eq $Running -or -not [IO.File]::Exists($PartialPath)) { return }
    $lines = @([IO.File]::ReadAllText($PartialPath) -split '\r?\n')
    # The text after the last line break is a line that the interruption may have cut short.
    $lines = @($lines | Select-Object -SkipLast 1)
    if (@($lines | Where-Object { $_ -cmatch $script:SummaryPattern }).Count -eq 0) { return Read-CaseLines -Lines $lines -RanAt $Running['ranAt'] }
    try { return ConvertFrom-SuiteOutput -Lines $lines -RanAt $Running['ranAt'] -Source $PartialPath -Filtered:$Running['filtered'] }
    catch { return }
}

function ConvertFrom-SuiteOutput {
    param([string[]]$Lines, [string]$RanAt, [string]$Source, [switch]$Filtered)

    # Exactly one summary anywhere, because lines from the output and error streams can arrive in either order and leave it short of the end.
    $summaries = @($Lines | Where-Object { $_ -cmatch $script:SummaryPattern })
    if ($summaries.Count -ne 1) { throw "The suite run did not finish; its output is at $Source." }
    $counts = [regex]::Match($summaries[0], $script:SummaryPattern)
    # A pass for the other kind of run means that the suite did not see the filters this run was given, or saw filters it was not given.
    if ($counts.Groups[$(if ($Filtered) { 'whole' } else { 'partial' })].Success) { throw "The summary '$($summaries[0])' is not the summary of a $(if ($Filtered) { 'filtered' } else { 'whole' }) run; its output is at $Source." }

    $cases = @(Read-CaseLines -Lines $Lines -RanAt $RanAt)
    if ($cases.Count -eq 0) { throw "The suite run ran no cases; its output is at $Source." }
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($case in $cases) { if (-not $names.Add($case.name)) { throw "The suite run reported a case twice: $($case.name); its output is at $Source." } }
    # Only a failure's first line is kept, because a message's later lines cannot be told apart from other output, even when one starts with
    # FAIL. A failure without a TIME line is not lost by that: the summary counts it, so the comparison below refuses the output.
    foreach ($line in $Lines | Where-Object { $_.StartsWith('FAIL ', [StringComparison]::Ordinal) }) {
        $owner = @($cases | Where-Object { $_.outcome -ceq 'FAIL' -and $line.StartsWith("FAIL $($_.name): ", [StringComparison]::Ordinal) } | Select-Object -First 1)
        if ($owner.Count -gt 0) { $owner[0].message = $line.Substring(("FAIL $($owner[0].name): ").Length) }
    }
    foreach ($case in $cases | Where-Object { $_.outcome -ceq 'FAIL' -and $_.message.Length -eq 0 }) { $case.message = '(no message recorded)' }
    # A summary that disagrees with the lines around it means lines were lost, so the run is not a record of anything.
    $passing = @($cases | Where-Object { $_.outcome -ceq 'PASS' }).Count
    $failing = $cases.Count - $passing
    $summaryFailed = if ($counts.Groups['failed'].Success) { [int]$counts.Groups['failed'].Value } else { 0 }
    if ([int]$counts.Groups['passed'].Value -ne $passing -or $summaryFailed -ne $failing) { throw "The summary '$($summaries[0])' does not match the $passing passing and $failing failing results in $Source." }

    return $cases
}

# Runs the suite against $PackagePath through the off-screen runner and returns the cases it reports; the filter selects cases as in Invoke-Suite.ps1.
# A package names itself in its messages by the name it runs under, and the cases expect the name its mission declares, so a package
# stored under another name, such as a release folder's baseline.cmd, runs from a copy under that name beside the output.
function Invoke-SuiteRun {
    param([string]$PartialPath, [string]$CaseFilter, [string]$RanAt)

    $staging = "$PartialPath.package"
    $runPath = $PackagePath
    if ([IO.Path]::GetFileName($PackagePath) -cne $script:SuitePackageName) {
        if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
        [void][IO.Directory]::CreateDirectory($staging)
        $runPath = Join-Path $staging $script:SuitePackageName
        [IO.File]::Copy($PackagePath, $runPath)
    }
    $env:PLURI_BOT_TEST_CASE_FILTER = $CaseFilter
    $env:PLURI_BOT_TEST_FILE_FILTER = ''
    # The call shape of Invoke-Suite.ps1, with both paths absolute.
    try { & pwsh -NoProfile -File $RunnerPath -UpdaterPath $runPath -OutputPath $PartialPath | Out-Null }
    finally {
        $env:PLURI_BOT_TEST_CASE_FILTER = ''
        if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging, $true) }
    }
    # A suite exit code cannot show this, because failures exit nonzero whether or not the host was restored.
    if ([IO.File]::Exists($ConsoleRecordPath)) { throw "The runner did not restore the console host; run Invoke-SuiteOffscreen.ps1 -RestoreOnly. The run's output is at $PartialPath." }
    if (-not [IO.File]::Exists($PartialPath)) { throw "The suite run wrote no output (runner exit $LASTEXITCODE)." }

    return ConvertFrom-SuiteOutput -Lines @([IO.File]::ReadAllLines($PartialPath)) -RanAt $RanAt -Source $PartialPath -Filtered:($CaseFilter.Length -gt 0)
}

# A regular expression that selects exactly the given case names. The suite matches case names case-insensitively, and names here are
# ordinal, so the pattern turns that off: otherwise a case differing only in case would run too, although its pass was adopted.
function Get-CaseFilter {
    param([string[]]$Names)

    return '(?-i)^(' + (@($Names | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')$'
}

# The suite output of merged results: the notes, each case's result and time, the slowest cases and the summary.
function Format-SuiteOutput {
    param([string[]]$Notes, [object[]]$Cases)

    $lines = [Collections.Generic.List[string]]::new()
    foreach ($note in $Notes) { $lines.Add($note) }
    foreach ($case in $Cases) {
        $lines.Add($(if ($case['outcome'] -ceq 'FAIL') { "FAIL $($case['name']): $($case['message'])" } else { "PASS $($case['name'])" }))
        $lines.Add("TIME $($case['ms']) $($case['outcome']) $($case['file']) $($case['name'])")
    }
    foreach ($case in @($Cases | Sort-Object { $_['ms'] } -Descending | Select-Object -First 15)) { $lines.Add("SLOW $($case['ms']) ms $($case['name'])") }
    $failed = @($Cases | Where-Object { $_['outcome'] -ceq 'FAIL' }).Count
    $passed = $Cases.Count - $failed
    $summary = $(if ($failed -gt 0) { "$failed FAILED, $passed PASSED" } else { "ALL TESTS PASSED ($passed)" })
    $lines.Add($summary)

    return @{ Text = ($lines -join "`r`n") + "`r`n"; Failed = $failed; Summary = $summary }
}

function Write-AtomicText {
    param([string]$Path, [string]$Text)

    $temporary = "$Path.tmp"
    [IO.File]::WriteAllText($temporary, $Text, $script:Utf8)
    [IO.File]::Move($temporary, $Path, $true)
}
