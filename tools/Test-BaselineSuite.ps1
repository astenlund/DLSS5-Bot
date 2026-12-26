Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Exercises Invoke-FullSuite.ps1 with Suite-Results.ps1, Compare-BaselineFailures.ps1, the exit code of Invoke-SuiteToFile.ps1, the console host functions of Invoke-SuiteOffscreen.ps1 and, from its source, its path resolution, and the case selection and the summary of the vendored test harness against fixtures and stubbed runners, so it needs no console window and no real suite run.
$script = Join-Path $PSScriptRoot 'Invoke-FullSuite.ps1'
$compareScript = Join-Path $PSScriptRoot 'Compare-BaselineFailures.ps1'
$harnessPath = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', 'tests', 'PluriBotHarness.ps1'))
$root = Join-Path ([IO.Path]::GetTempPath()) ('dlss5-suite-test-' + [Guid]::NewGuid().ToString('N'))
$repository = Join-Path $root 'repository'
$tests = Join-Path $repository 'tests'
$outputPath = Join-Path $root 'out.txt'
$statePath = Join-Path $root 'state.json'
$partialPath = "$outputPath.partial"
$failures = [Collections.Generic.List[string]]::new()
$passed = 0

# Reports the cases that the fixture's test files declare, as the real suite does, failing those that FAKE_FAILING names. FAKE_MODE makes the
# run go wrong in one way.
$fakeRunner = @'
param([string]$UpdaterPath, [string]$OutputPath)
$caseFilter = [Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_CASE_FILTER')
Add-Content -LiteralPath $env:FAKE_CALLS -Value "[$caseFilter]"
[IO.File]::WriteAllText($env:FAKE_PACKAGE, [IO.Path]::GetFileName($UpdaterPath) + '|' + [IO.File]::ReadAllText($UpdaterPath))
if ($env:FAKE_MODE -eq 'silent') { exit 1 }
$lines = [Collections.Generic.List[string]]::new()
$passed = 0
$failed = 0
foreach ($path in @([IO.Directory]::GetFiles($env:FAKE_TESTS, 'Test-DLSS5*.ps1') | Sort-Object)) {
    foreach ($match in [regex]::Matches([IO.File]::ReadAllText($path), "Invoke-PluriBotCase '([^']+)'")) {
        $name = $match.Groups[1].Value
        $file = [IO.Path]::GetFileName($path)
        if ($caseFilter -and $name -notmatch $caseFilter) { continue }
        if ($env:FAKE_MODE -eq 'omit' -and $file -eq 'Test-DLSS5Two.ps1') { continue }
        $fails = $name -cin @(([string]$env:FAKE_FAILING).Split(';'))
        if ($fails) { $failed++ } else { $passed++; $lines.Add("PASS $name") }
        $lines.Add("TIME $env:FAKE_MS $(if ($fails) { 'FAIL' } else { 'PASS' }) $file $name")
        if ($env:FAKE_MODE -eq 'twice') { $passed++; $lines.Add("TIME $env:FAKE_MS PASS $file $name") }
        if ($fails) { $lines.Add("FAIL ${name}: boom"); $lines.Add('FAIL is also how a later line of a message can start') }
    }
}
# The summary the harness prints. In the mode othersummary, a pass takes the summary of the other kind of run.
$partial = [bool]$caseFilter -ne ($env:FAKE_MODE -eq 'othersummary')
$summary = $(if ($failed -gt 0) { "$failed FAILED, $passed PASSED" } elseif ($partial) { "PARTIAL RUN PASSED ($passed): a filter selected the cases." } else { "ALL TESTS PASSED ($passed)" })
if ($env:FAKE_MODE -eq 'miscount') { $summary = '9 FAILED, 9 PASSED' }
if ($env:FAKE_MODE -in @('edit', 'editinterrupted')) { [IO.File]::AppendAllText((Join-Path $env:FAKE_TESTS 'PluriBotHarness.ps1'), "# edited while the suite ran`n") }
if ($env:FAKE_MODE -in @('interrupted', 'editinterrupted')) {
    # A killed run: nothing shows whether its last line was written whole.
    [IO.File]::WriteAllText($OutputPath, ($lines -join "`r`n"))
    exit 1
}
$lines.Add($summary)
if ($env:FAKE_MODE -eq 'late') { $lines.Add('a line of the error stream') }
[IO.File]::WriteAllLines($OutputPath, $lines)
if ($env:FAKE_MODE -eq 'unrestored') { Set-Content -LiteralPath (Join-Path (Split-Path -Parent $PSCommandPath) 'console-record.json') -Value '{}' }
exit $(if ($failed -gt 0) { 1 } else { 0 })
'@

$mainText = @'
. (Join-Path $PSScriptRoot 'PluriBotHarness.ps1') -UpdaterPath $UpdaterPath
Invoke-PluriBotCase 'main case' { 1 }
. (Join-Path $PSScriptRoot 'Test-DLSS5One.ps1')
. (Join-Path $PSScriptRoot 'Test-DLSS5Two.ps1')
'@

# A file in every folder whose files count as code.
$codeFiles = @('tests/fixtures/old.cmd', 'tools/tool.ps1', 'engine/engine.cmd', 'mission-dlss5/MISSION.md', '.github/workflows/release.yml')

function Initialize-Fixture {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
    foreach ($file in $codeFiles + 'README.md') {
        $path = Join-Path $repository $file
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        [IO.File]::WriteAllText($path, $file)
    }
    [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Adder.ps1'), $mainText)
    [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5One.ps1'), "Invoke-PluriBotCase 'one case' { 1 }`nInvoke-PluriBotCase 'other case' { 2 }`n")
    [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "Invoke-PluriBotCase 'two case' { 3 }`n")
    [IO.File]::WriteAllText((Join-Path $tests 'PluriBotHarness.ps1'), "'harness'`n")
    [IO.File]::WriteAllText((Join-Path $root 'baseline.cmd'), 'baseline')
    [IO.File]::WriteAllText((Join-Path $root 'runner.ps1'), $fakeRunner)
}

# Runs the full suite with the fixture's paths. The list of the runner's calls starts empty, so Get-Calls names those of this run only.
function Invoke-Full {
    param([string]$Ms = '100', [string]$Mode = '', [string]$Failing = '', [switch]$Full, [switch]$ExpectFailures)
    $env:FAKE_MS = $Ms
    $env:FAKE_FAILING = $Failing
    $env:FAKE_MODE = $Mode
    $env:FAKE_CALLS = Join-Path $root 'calls.txt'
    $env:FAKE_TESTS = $tests
    $env:FAKE_PACKAGE = Join-Path $root 'package.txt'
    [IO.File]::WriteAllText($env:FAKE_CALLS, '')
    $arguments = @('-NoProfile', '-NonInteractive', '-File', $script, '-PackagePath', (Join-Path $root 'baseline.cmd'), '-OutputPath', $outputPath, '-StatePath', $statePath, '-RepositoryPath', $repository, '-RunnerPath', (Join-Path $root 'runner.ps1'), '-ConsoleRecordPath', (Join-Path $root 'console-record.json'))
    if ($Full) { $arguments += '-Full' }
    if ($ExpectFailures) { $arguments += '-ExpectFailures' }
    $output = & pwsh @arguments 2>&1
    return @{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
}

function Get-Time {
    param([string]$Name)
    foreach ($line in [IO.File]::ReadAllLines($outputPath)) {
        if ($line -cmatch "^TIME (\d+) \S+ \S+ $([regex]::Escape($Name))$") { return $Matches[1] }
    }
    return 'missing'
}

# The case filter of each run the runner was asked for, in brackets and separated by a space.
function Get-Calls { return @([IO.File]::ReadAllLines((Join-Path $root 'calls.txt'))) -join ' ' }

function Get-Output { return [IO.File]::ReadAllText($outputPath) }

function Add-ToFile {
    param([string]$Name, [string]$Text)
    [IO.File]::AppendAllText((Join-Path $tests $Name), $Text)
}

function Assert-Succeeded {
    param([hashtable]$Result)
    Assert-That ($Result.Code -eq 0) "exit $($Result.Code): $($Result.Text)"
}

function Assert-RefusedFor {
    param([hashtable]$Result, [string]$Reason)
    # The error view colors and wraps a long message, so both texts are compared without color codes, spacing and gutters.
    $flat = { param($text) $text -replace ([string][char]27 + '[[][0-9;]*[A-Za-z]'), '' -replace '[\s|]', '' }
    Assert-That ($Result.Code -ne 0 -and (& $flat $Result.Text).Contains((& $flat $Reason))) "not refused for [$Reason]: exit $($Result.Code): $($Result.Text)"
}

# Runs the baseline failure check over the given output lines and expected-change list.
function Invoke-Compare {
    param([string[]]$Lines, [string[]]$Expected)
    $output = Join-Path $root 'compare-output.txt'
    $expectedPath = Join-Path $root 'expected-changes.txt'
    [IO.File]::WriteAllLines($output, $Lines)
    [IO.File]::WriteAllLines($expectedPath, $Expected)
    $text = & pwsh -NoProfile -NonInteractive -File $compareScript -OutputPath $output -ExpectedPath $expectedPath 2>&1
    return @{ Code = $LASTEXITCODE; Text = ($text -join "`n") }
}

function Get-ScriptFunctionText {
    param([string]$Name, [string]$Path = (Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1'))
    $errors = $null
    $tokens = $null
    $parsed = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    return $parsed.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $Name }, $true).Extent.Text
}

# Runs the harness's real case selection, in a process of its own, over two cases in a driver file, and returns the names that ran and the summary.
function Invoke-RealCaseSelection {
    param([string]$CaseFilter = '', [string]$FileFilter = '')
    $functions = @(foreach ($name in @('Invoke-PluriBotCase', 'Test-PluriBotSuiteFiltered', 'Complete-PluriBotSuite')) { Get-ScriptFunctionText $name $harnessPath })
    $calls = "`$script:CasesSelected = 0`n`$script:PartNumber = 1`n`$script:PartCount = 1`n`$script:CasesRun = 0`n`$script:Passed = 0`n`$script:Failures = [Collections.Generic.List[string]]::new()`n`$script:CaseTimes = [Collections.Generic.List[object]]::new()`nInvoke-PluriBotCase 'alpha' { 1 }`nInvoke-PluriBotCase 'beta' { 2 }`nexit (Complete-PluriBotSuite)`n"
    $driver = Join-Path $root 'Test-DLSS5Driver.ps1'
    [IO.File]::WriteAllText($driver, (($functions + $calls) -join "`n"))
    $env:PLURI_BOT_TEST_CASE_FILTER = $CaseFilter
    $env:PLURI_BOT_TEST_FILE_FILTER = $FileFilter
    try { $output = @(& pwsh -NoProfile -File $driver 2>&1 | ForEach-Object { "$_" }) }
    finally {
        $env:PLURI_BOT_TEST_CASE_FILTER = ''
        $env:PLURI_BOT_TEST_FILE_FILTER = ''
    }
    return @{ Ran = (@($output | Where-Object { $_ -cmatch '^PASS ' } | ForEach-Object { $_.Substring(5) }) -join ','); Announced = (@($output | Where-Object { $_ -cmatch '^RUN ' }).Count); Summary = $(if ($output.Count -gt 0) { $output[-1] } else { '' }) }
}

function Assert-That {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Invoke-Case {
    param([string]$Name, [scriptblock]$Body)
    Initialize-Fixture
    try {
        & $Body
        $script:passed++
        "PASS $Name"
    }
    catch { $failures.Add("FAIL ${Name}: $($_.Exception.Message)") }
}

try {
    Invoke-Case 'a first run runs every case and any failure fails it' {
        $result = Invoke-Full -Failing 'one case'
        Assert-That ($result.Code -eq 1) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls) -ceq '[]') "calls: $(Get-Calls)"
        $text = Get-Output
        foreach ($expected in @('FAIL one case: boom', '1 FAILED, 3 PASSED', 'NOTE full run at', 'SLOW 100 ms main case')) { Assert-That $text.Contains($expected) "missing from the output: $expected" }
        Assert-That (-not [IO.File]::Exists($partialPath)) 'the partial output was left behind'
    }
    Invoke-Case 'with -ExpectFailures a failing case is reported and does not fail the run' {
        $result = Invoke-Full -Failing 'one case' -ExpectFailures
        Assert-Succeeded $result
        Assert-That ((Get-Output).Contains('FAIL one case: boom') -and $result.Text.Contains('1 FAILED, 3 PASSED')) "text: $($result.Text)"
    }
    Invoke-Case 'a package stored under another name runs as the name its mission declares' {
        # The cases expect a package's messages to name DLSS5-Bot.cmd, so the release folder's baseline.cmd runs from a copy under that name.
        Assert-Succeeded (Invoke-Full)
        $seen = [IO.File]::ReadAllText((Join-Path $root 'package.txt'))
        Assert-That ($seen -ceq 'DLSS5-Bot.cmd|baseline') "the runner was given $seen"
        Assert-That (-not [IO.Directory]::Exists("$partialPath.package")) 'the copy under the declared name was left behind'
    }
    Invoke-Case 'a rerun with nothing changed adopts every pass and says when each ran' {
        Assert-Succeeded (Invoke-Full)
        $state = [IO.File]::ReadAllText($statePath) | ConvertFrom-Json
        $state.cases[0].ranAt = '20200101T000000Z'
        [IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 10))
        Assert-Succeeded (Invoke-Full -Ms 200)
        Assert-That ((Get-Calls) -ceq '') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '100') 'the pass was not adopted'
        $text = Get-Output
        Assert-That ($text.Contains('0 cases ran and 4 earlier passes were adopted') -and $text.Contains('ALL TESTS PASSED (4)')) "output: $text"
        Assert-That $text.Contains('NOTE adopted from the run at 20200101T000000Z: main case') "output: $text"
        Assert-That ([regex]::Matches($text, 'NOTE adopted from the run at ').Count -eq 4) "output: $text"
    }
    Invoke-Case 'a case that failed reruns alone, and its pass replaces the failure' {
        [void](Invoke-Full -Failing 'one case;two case')
        Assert-Succeeded (Invoke-Full -Ms 200)
        Assert-That ((Get-Calls) -ceq '[(?-i)^(one\ case|two\ case)$]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'one case') -ceq '200' -and (Get-Time 'other case') -ceq '100') 'the wrong cases ran'
        Assert-That ((Get-Output).Contains('ALL TESTS PASSED (4)')) 'the failure stayed'
    }
    Invoke-Case 'a case marked live-input reruns every time' {
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "Invoke-PluriBotCase 'two case' {`n    # live-input: this machine`n    3`n}`n")
        Assert-Succeeded (Invoke-Full)
        foreach ($ms in @('200', '300')) {
            Assert-Succeeded (Invoke-Full -Ms $ms)
            Assert-That ((Get-Calls) -ceq '[(?-i)^(two\ case)$]') "calls: $(Get-Calls)"
            Assert-That ((Get-Time 'two case') -ceq $ms -and (Get-Time 'main case') -ceq '100') 'the wrong cases ran'
        }
    }
    Invoke-Case 'a change of the package or of any code folder reruns everything' {
        Assert-Succeeded (Invoke-Full)
        $changes = [ordered]@{ 'the package' = { [IO.File]::WriteAllText((Join-Path $root 'baseline.cmd'), 'other bytes') } }
        foreach ($file in $codeFiles) {
            # A closure keeps the variables of this block only, so the path is made here. The script's own variables are out of its reach when another script or command calls this one.
            $path = Join-Path $repository $file
            $changes["a change of $file"] = { [IO.File]::AppendAllText($path, 'x') }.GetNewClosure()
        }
        $changes['an added file'] = { [IO.File]::WriteAllText((Join-Path $repository 'tools/added.ps1'), '1') }
        $changes['a renamed file'] = { [IO.File]::Move((Join-Path $repository 'tools/added.ps1'), (Join-Path $repository 'tools/renamed.ps1')) }
        $changes['a removed file'] = { [IO.File]::Delete((Join-Path $repository 'tools/renamed.ps1')) }
        foreach ($name in $changes.Keys) {
            & $changes[$name]
            Assert-Succeeded (Invoke-Full)
            Assert-That ((Get-Calls) -ceq '[]') "${name}: calls: $(Get-Calls)"
            Assert-That ((Get-Output).Contains('the package or the code changed')) "$name is not named as the reason"
        }
    }
    Invoke-Case 'a change outside the code folders reruns nothing' {
        Assert-Succeeded (Invoke-Full)
        [IO.File]::AppendAllText((Join-Path $repository 'README.md'), 'x')
        Assert-Succeeded (Invoke-Full)
        Assert-That ((Get-Calls) -ceq '') "calls: $(Get-Calls)"
    }
    Invoke-Case 'the Full switch runs every case' {
        Assert-Succeeded (Invoke-Full)
        Assert-Succeeded (Invoke-Full -Ms 200 -Full)
        Assert-That ((Get-Calls) -ceq '[]' -and (Get-Time 'main case') -ceq '200') "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains(': requested')) 'the reason is missing'
    }
    Invoke-Case 'a rerun adopts the passes of an interrupted run, but not a line that may have been cut short' {
        Assert-RefusedFor (Invoke-Full -Mode 'interrupted' -Failing 'one case') 'The suite run did not finish'
        Assert-That (-not [IO.File]::Exists($outputPath)) 'the interrupted run wrote an output'
        Assert-Succeeded (Invoke-Full -Ms 200)
        Assert-That ((Get-Calls) -ceq '[(?-i)^(one\ case|two\ case)$]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '100' -and (Get-Time 'two case') -ceq '200') 'the wrong passes were adopted'
    }
    Invoke-Case 'passes survive a second interruption' {
        [void](Invoke-Full -Failing 'one case;two case')
        [void](Invoke-Full -Ms 200 -Mode 'interrupted')
        Assert-That (-not [IO.File]::Exists($outputPath)) 'the output of the earlier run still stands for the unfinished one'
        Assert-Succeeded (Invoke-Full -Ms 300)
        Assert-That ((Get-Calls) -ceq '[(?-i)^(two\ case)$]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '100' -and (Get-Time 'one case') -ceq '200' -and (Get-Time 'two case') -ceq '300') 'the wrong passes were adopted'
    }
    Invoke-Case 'a rerun adopts nothing from an interrupted run once the code changed' {
        [void](Invoke-Full -Mode 'interrupted')
        Add-ToFile 'Test-DLSS5One.ps1' "# changed`n"
        Assert-Succeeded (Invoke-Full)
        Assert-That ((Get-Calls) -ceq '[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a change while the suite runs discards the results, also of an interrupted run' {
        $harness = Join-Path $tests 'PluriBotHarness.ps1'
        $before = [IO.File]::ReadAllText($harness)
        foreach ($mode in @('edit', 'editinterrupted')) {
            Assert-RefusedFor (Invoke-Full -Mode $mode) 'changed while the suite ran'
            Assert-That (-not [IO.File]::Exists($outputPath)) "${mode}: an output was written"
            # With the change undone the inputs match again, although the run did not see them.
            [IO.File]::WriteAllText($harness, $before)
            Assert-Succeeded (Invoke-Full)
            Assert-That ((Get-Calls) -ceq '[]') "${mode}: calls: $(Get-Calls)"
            [IO.File]::Delete($statePath)
        }
    }
    Invoke-Case 'an output that contradicts itself is refused and nothing is adopted from it' {
        $reasons = [ordered]@{ 'miscount' = 'does not match'; 'othersummary' = 'is not the summary of a whole run'; 'twice' = 'reported a case twice' }
        foreach ($mode in $reasons.Keys) {
            Assert-RefusedFor (Invoke-Full -Mode $mode) $reasons[$mode]
            Assert-That (-not [IO.File]::Exists($outputPath)) "${mode}: an output was written"
            Assert-Succeeded (Invoke-Full)
            Assert-That ((Get-Calls) -ceq '[]') "${mode}: calls: $(Get-Calls)"
            [IO.File]::Delete($statePath)
        }
    }
    Invoke-Case 'a filtered rerun refuses the summary of a whole run' {
        [void](Invoke-Full -Failing 'one case')
        Assert-RefusedFor (Invoke-Full -Mode 'othersummary') 'is not the summary of a filtered run'
    }
    Invoke-Case 'a run that misses a declared case fails and writes no output' {
        Assert-RefusedFor (Invoke-Full -Mode 'omit') '1 missing, 0 unknown): two case'
        Assert-That (-not [IO.File]::Exists($outputPath)) 'an output was written'
        Assert-Succeeded (Invoke-Full)
        Assert-That ((Get-Calls) -ceq '[(?-i)^(two\ case)$]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a runner that writes no output fails the run' {
        Assert-RefusedFor (Invoke-Full -Mode 'silent') 'The suite run wrote no output'
    }
    Invoke-Case 'a summary that is not the last line still counts as finished' {
        Assert-Succeeded (Invoke-Full -Mode 'late')
    }
    Invoke-Case 'a run whose output is still being written is left alone' {
        [void](Invoke-Full -Mode 'interrupted')
        $before = [IO.File]::ReadAllText($partialPath)
        $writer = [IO.File]::Open($partialPath, [IO.FileMode]::Open, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
        try { $result = Invoke-Full }
        finally { $writer.Dispose() }
        Assert-RefusedFor $result 'Another run is still writing'
        Assert-That ((Get-Calls) -ceq '' -and [IO.File]::ReadAllText($partialPath) -ceq $before) 'the live run was disturbed'
    }
    Invoke-Case 'a console host left unrestored fails the run' {
        Assert-RefusedFor (Invoke-Full -Mode 'unrestored') 'did not restore the console host'
        Assert-That ([IO.File]::Exists((Join-Path $root 'console-record.json'))) 'the console record was removed'
        Assert-That (-not [IO.File]::Exists($outputPath)) 'an output was written'
    }
    Invoke-Case 'a rerun tells apart names that differ only in letter case' {
        Add-ToFile 'Test-DLSS5Two.ps1' "Invoke-PluriBotCase 'TWO CASE' { 5 }`n"
        [void](Invoke-Full -Failing 'TWO CASE')
        Assert-Succeeded (Invoke-Full -Ms 200)
        Assert-That ((Get-Calls) -ceq '[(?-i)^(TWO\ CASE)$]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'two case') -ceq '100' -and (Get-Time 'TWO CASE') -ceq '200') 'the wrong case ran'
    }
    Invoke-Case 'cases whose coverage cannot be checked are refused before anything runs' {
        Add-ToFile 'Test-DLSS5Two.ps1' "Invoke-PluriBotCase 'one case' { 4 }`n"
        Assert-RefusedFor (Invoke-Full) 'Two cases are named: one case'
        Assert-That ((Get-Calls) -ceq '') "calls: $(Get-Calls)"
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "Invoke-PluriBotCase `$name { 4 }`n")
        Assert-RefusedFor (Invoke-Full) 'has no constant name'
        Assert-That ((Get-Calls) -ceq '') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a state that cannot be read, or that another version wrote, costs a run of every case' {
        foreach ($text in @('not json', '{ "schema": 1, "cases": [] }')) {
            [IO.File]::WriteAllText($statePath, $text)
            Assert-Succeeded (Invoke-Full)
            Assert-That ((Get-Calls) -ceq '[]') "${text}: calls: $(Get-Calls)"
        }
    }
    Invoke-Case 'the inputs mode prints the inputs and runs nothing' {
        $output = & pwsh -NoProfile -NonInteractive -File $script -PackagePath (Join-Path $root 'baseline.cmd') -RepositoryPath $repository -InputsOnly 2>&1
        Assert-That ($LASTEXITCODE -eq 0 -and ($output -join '') -cmatch '\A\{"package":"[0-9a-f]{64}","code":"[0-9a-f]{64}"\}\z') "exit ${LASTEXITCODE}: $output"
        Assert-That (-not [IO.File]::Exists((Join-Path $root 'calls.txt')) -and -not [IO.File]::Exists($statePath)) 'something ran'
    }
    Invoke-Case 'the console host restoration keeps its record unless every value is back' {
        . ([scriptblock]::Create((Get-ScriptFunctionText 'Get-Dlss5ConsoleDelegation')))
        . ([scriptblock]::Create((Get-ScriptFunctionText 'Restore-Dlss5ConsoleDelegation')))
        # A scratch key of the fixture's own, so the user's console host setting is never touched.
        $delegationKey = "HKCU:\Software\DLSS5-ADDER-Test-$([Guid]::NewGuid().ToString('N'))"
        $delegationNames = @('First', 'Second')
        $recordPath = Join-Path $root 'delegation.json'
        New-Item -Path $delegationKey -Force | Out-Null
        try {
            Set-ItemProperty -LiteralPath $delegationKey -Name 'First' -Value 'during'
            Set-ItemProperty -LiteralPath $delegationKey -Name 'Second' -Value 'during'
            [IO.File]::WriteAllText($recordPath, '{ "First": "before", "Second": null }')
            Restore-Dlss5ConsoleDelegation
            $values = Get-ItemProperty -LiteralPath $delegationKey
            Assert-That ($values.First -ceq 'before') 'a saved value was not restored'
            Assert-That ($null -eq $values.PSObject.Properties['Second']) 'an originally absent value was not removed'
            Assert-That (-not [IO.File]::Exists($recordPath)) 'the record stayed after a full restoration'

            foreach ($damaged in @('{}', '{ "First": "before" }', '{ "First": 5, "Second": null }', '[]')) {
                Set-ItemProperty -LiteralPath $delegationKey -Name 'First' -Value 'during'
                Set-ItemProperty -LiteralPath $delegationKey -Name 'Second' -Value 'during'
                [IO.File]::WriteAllText($recordPath, $damaged)
                $threw = $false
                try { Restore-Dlss5ConsoleDelegation } catch { $threw = $_.Exception.Message.Contains('left alone') }
                Assert-That $threw "a damaged record was acted on: $damaged"
                Assert-That ([IO.File]::ReadAllText($recordPath) -ceq $damaged) "a damaged record was changed: $damaged"
                $values = Get-ItemProperty -LiteralPath $delegationKey
                Assert-That ($values.First -ceq 'during' -and $values.Second -ceq 'during') "the settings changed for a damaged record: $damaged"
            }

            Remove-Item -LiteralPath $delegationKey -Recurse -Force
            [IO.File]::WriteAllText($recordPath, '{ "First": null, "Second": null }')
            Restore-Dlss5ConsoleDelegation
            Assert-That (-not [IO.File]::Exists($recordPath)) 'a missing key did not confirm the values are absent'
            New-Item -Path $delegationKey -Force | Out-Null

            Set-ItemProperty -LiteralPath $delegationKey -Name 'Second' -Value 'during'
            [IO.File]::WriteAllText($recordPath, '{ "First": null, "Second": null }')
            # Stands in for a removal whose error is suppressed.
            function Remove-ItemProperty { }
            $threw = $false
            try { Restore-Dlss5ConsoleDelegation } catch { $threw = $_.Exception.Message.Contains('was not restored') }
            Assert-That $threw 'a value left in place was reported as restored'
            Assert-That ([IO.File]::Exists($recordPath)) 'the record was removed although a value was not restored'

            # With both recorded values absent, a read that fails must not look like confirmed absence.
            function Get-ItemProperty { [CmdletBinding()] param([string]$LiteralPath) Write-Error 'the read failed' }
            $threw = $false
            try { Restore-Dlss5ConsoleDelegation } catch { $threw = $_.Exception.Message.Contains('the read failed') }
            Assert-That $threw 'a failed read was reported as restored'
            Assert-That ([IO.File]::Exists($recordPath)) 'the record was removed although the values could not be read'
        }
        finally { Remove-Item -LiteralPath $delegationKey -Recurse -Force }
    }
    Invoke-Case 'the console host capture stops on a failed read and reads a missing key as absent' {
        . ([scriptblock]::Create((Get-ScriptFunctionText 'Get-Dlss5ConsoleDelegation')))
        # A scratch key that is never created, so the user's console host setting is never read.
        $delegationKey = "HKCU:\Software\DLSS5-ADDER-Test-$([Guid]::NewGuid().ToString('N'))"
        $delegationNames = @('First', 'Second')
        $values = Get-Dlss5ConsoleDelegation
        Assert-That ($values.ContainsKey('First') -and $null -eq $values['First'] -and $values.ContainsKey('Second') -and $null -eq $values['Second']) 'a missing key was not read as absent values'
        function Get-ItemProperty { [CmdletBinding()] param([string]$LiteralPath) Write-Error 'the read failed' }
        $threw = $false
        try { [void](Get-Dlss5ConsoleDelegation) } catch { $threw = $_.Exception.Message.Contains('the read failed') }
        Assert-That $threw 'a failed read was reported as absent values'
        Assert-That ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1')) -cmatch '(?m)^\$current = Get-Dlss5ConsoleDelegation\s*$') 'the capture before a run does not use the checked read'
    }
    Invoke-Case 'the console host record is replaced whole and a stray temporary file does no harm' {
        . ([scriptblock]::Create((Get-ScriptFunctionText 'Write-Dlss5ConsoleDelegationRecord')))
        $recordPath = Join-Path $root 'delegation.json'
        [IO.File]::WriteAllText("$recordPath.tmp", 'left by a run that died')
        Write-Dlss5ConsoleDelegationRecord @{ First = 'before'; Second = $null }
        $written = [IO.File]::ReadAllText($recordPath) | ConvertFrom-Json -AsHashtable
        Assert-That ($written['First'] -ceq 'before' -and $written.ContainsKey('Second') -and $null -eq $written['Second']) 'the record does not state both values'
        Assert-That (-not [IO.File]::Exists("$recordPath.tmp")) 'the temporary file stayed'
        # A temporary path that cannot be written leaves the record alone, so the record is never written in place.
        [IO.File]::WriteAllText($recordPath, 'earlier')
        [void][IO.Directory]::CreateDirectory("$recordPath.tmp")
        $threw = $false
        try { Write-Dlss5ConsoleDelegationRecord @{ First = 'later'; Second = $null } } catch { $threw = $true }
        Assert-That $threw 'a failed write was not reported'
        Assert-That ([IO.File]::ReadAllText($recordPath) -ceq 'earlier') 'the record was written in place'
        Assert-That ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1')) -cmatch '(?m)^Write-Dlss5ConsoleDelegationRecord \$current\s*$') 'the run does not write its record through the atomic function'
    }
    Invoke-Case 'the suite runs only the cases both filters select' {
        $self = 'Test-DLSS5Driver.ps1'
        $unfiltered = Invoke-RealCaseSelection
        Assert-That ($unfiltered.Ran -ceq 'alpha,beta' -and $unfiltered.Announced -eq 0) "none: $($unfiltered.Ran), $($unfiltered.Announced) announced"
        Assert-That ($unfiltered.Summary -ceq 'ALL TESTS PASSED (2)') "none: $($unfiltered.Summary)"
        $byFile = Invoke-RealCaseSelection -FileFilter $self
        Assert-That ($byFile.Ran -ceq 'alpha,beta' -and $byFile.Announced -eq 2) "file: $($byFile.Ran), $($byFile.Announced) announced"
        Assert-That ($byFile.Summary.StartsWith('PARTIAL RUN PASSED (2): ', [StringComparison]::Ordinal)) "file: $($byFile.Summary)"
        Assert-That ((Invoke-RealCaseSelection -CaseFilter '^alpha$' -FileFilter $self).Ran -ceq 'alpha') 'both matching'
        Assert-That ((Invoke-RealCaseSelection -CaseFilter '^alpha$' -FileFilter 'Test-DLSS5Other.ps1').Ran -ceq '') 'the case matched but the file did not'
        Assert-That ((Invoke-RealCaseSelection -CaseFilter '^gamma$' -FileFilter $self).Ran -ceq '') 'the file matched but the case did not'
    }
    Invoke-Case 'the suite wrapper fails when it cannot open its output file and otherwise exits with the suite''s code' {
        # The off-screen runner reports only the wrapper's exit code, so a suite that never ran must not exit 0.
        $stub = Join-Path $root 'Stub-Suite.ps1'
        [IO.File]::WriteAllText($stub, "param([string]`$UpdaterPath)`r`n""stub ran with `$UpdaterPath""`r`nexit 3`r`n")
        $wrapper = Join-Path $PSScriptRoot 'Invoke-SuiteToFile.ps1'
        $missing = Join-Path $root 'missing/output.txt'
        $null = & pwsh -NoProfile -NonInteractive -File $wrapper -UpdaterPath 'candidate.cmd' -OutputPath $missing -Suite $stub 2>&1
        Assert-That ($LASTEXITCODE -ne 0) "the wrapper exited $LASTEXITCODE although it could not open $missing"
        Assert-That (-not [IO.File]::Exists($missing)) 'the wrapper wrote an output file into a folder that does not exist'
        $output = Join-Path $root 'output.txt'
        $null = & pwsh -NoProfile -NonInteractive -File $wrapper -UpdaterPath 'candidate.cmd' -OutputPath $output -Suite $stub 2>&1
        Assert-That ($LASTEXITCODE -eq 3) "the wrapper exited $LASTEXITCODE, not the suite's 3"
        Assert-That ([IO.File]::ReadAllText($output).Contains('stub ran with candidate.cmd')) 'the wrapper did not write the suite''s output to its output file'
        # The runner itself needs a hidden desktop, so its source shows that it resolves relative paths before it builds the wrapper's command line.
        $runner = @([IO.File]::ReadAllLines((Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1')) | ForEach-Object { $_.Trim() })
        $commandLineAt = [Array]::FindIndex($runner, [Predicate[string]] { param($line) $line.StartsWith('$commandLine = ', [StringComparison]::Ordinal) })
        foreach ($expected in @(
            '$UpdaterPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($UpdaterPath)',
            '$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)',
            'if ($Suite.Length -gt 0) { $Suite = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Suite) }'
        )) {
            $at = [Array]::IndexOf($runner, $expected)
            Assert-That ($at -ge 0 -and $commandLineAt -gt $at) "the runner does not resolve a path before it builds the command line: $expected"
        }
    }
    Invoke-Case 'the baseline failure check passes when every failure is listed, comments and blank lines included' {
        $lines = @('NOTE full run at 20260101T000000Z: requested', 'FAIL one case: boom', 'TIME 7 FAIL Test-DLSS5One.ps1 one case', 'PASS two case', 'TIME 7 PASS Test-DLSS5Two.ps1 two case', '1 FAILED, 1 PASSED')
        $result = Invoke-Compare -Lines $lines -Expected @('# the cases this release changes', '', 'one case', 'a listed case that passes')
        Assert-That ($result.Code -eq 0 -and $result.Text.Contains('every baseline failure is a listed case')) "exit $($result.Code): $($result.Text)"
    }
    Invoke-Case 'the baseline failure check names each unlisted failure and fails' {
        $lines = @('FAIL one case: boom', 'TIME 7 FAIL Test-DLSS5One.ps1 one case', 'FAIL two case: bang', 'TIME 7 FAIL Test-DLSS5Two.ps1 two case', '2 FAILED, 0 PASSED')
        $result = Invoke-Compare -Lines $lines -Expected @('one case', 'Two Case')
        Assert-That ($result.Code -eq 1) "exit $($result.Code): $($result.Text)"
        Assert-That ($result.Text -ceq 'UNLISTED two case') "text: $($result.Text)"
    }
    Invoke-Case 'the baseline failure check matches a listed name that holds a colon and space' {
        $lines = @('FAIL notes: a session ends: boom', 'TIME 7 FAIL Test-DLSS5One.ps1 notes: a session ends', '1 FAILED, 0 PASSED')
        $listed = Invoke-Compare -Lines $lines -Expected @('notes: a session ends')
        Assert-That ($listed.Code -eq 0) "listed: exit $($listed.Code): $($listed.Text)"
        $prefix = Invoke-Compare -Lines $lines -Expected @('notes: a session')
        Assert-That ($prefix.Code -eq 1 -and $prefix.Text -ceq 'UNLISTED notes') "a shorter name matched: exit $($prefix.Code): $($prefix.Text)"
    }
    Invoke-Case 'the baseline failure check refuses an output that did not finish' {
        $result = Invoke-Compare -Lines @('FAIL one case: boom', 'TIME 7 FAIL Test-DLSS5One.ps1 one case') -Expected @('one case')
        Assert-RefusedFor $result 'so the run did not finish'
    }
}
finally {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
}

if ($failures.Count -gt 0) {
    $failures
    "$($failures.Count) FAILED, $passed PASSED"
    exit 1
}
"ALL TESTS PASSED ($passed)"
exit 0
