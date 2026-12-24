Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Exercises Invoke-BaselineSuite.ps1, Invoke-CandidateSuite.ps1, Compare-BaselineFailures.ps1, the exit code of Invoke-SuiteToFile.ps1, the console host functions of Invoke-SuiteOffscreen.ps1 and, from its source, its path resolution, and the case selection and the summary of the vendored test harness against fixtures and stubbed runners, so it needs no console window and no real suite run.
$script = Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1'
$candidateScript = Join-Path $PSScriptRoot 'Invoke-CandidateSuite.ps1'
$compareScript = Join-Path $PSScriptRoot 'Compare-BaselineFailures.ps1'
$harnessPath = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', 'tests', 'PluriBotHarness.ps1'))
$root = Join-Path ([IO.Path]::GetTempPath()) ('dlss5-baseline-test-' + [Guid]::NewGuid().ToString('N'))
$tests = Join-Path $root 'tests'
$failures = [Collections.Generic.List[string]]::new()
$passed = 0

$fakeRunner = @'
param([string]$UpdaterPath, [string]$OutputPath)
$caseFilter = [Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_CASE_FILTER')
$fileFilter = [Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_FILE_FILTER')
Add-Content -LiteralPath $env:FAKE_CALLS -Value "case=[$caseFilter] file=[$fileFilter]"
if ($env:FAKE_PACKAGE) { [IO.File]::WriteAllText($env:FAKE_PACKAGE, [IO.Path]::GetFileName($UpdaterPath) + '|' + [IO.File]::ReadAllText($UpdaterPath)) }
$lines = [Collections.Generic.List[string]]::new()
$passed = 0
# A guard failure of a missing feature is reported unless FAKE_GUARD is 0, as for a candidate that has every feature.
$guard = $env:FAKE_GUARD -ne '0'
$failed = $(if ($guard) { 1 } else { 0 })
# Reports the cases the fixture files declare, as the real suite does, failing those FAKE_FAILING names; a file with a guard stops before its cases.
$table = @(foreach ($path in @([IO.Directory]::GetFiles($env:FAKE_TESTS, 'Test-DLSS5*.ps1') | Sort-Object)) {
    $text = [IO.File]::ReadAllText($path)
    if ($text.Contains('$script:Failures.Add')) { continue }
    foreach ($match in [regex]::Matches($text, "Invoke-PluriBotCase '([^']+)'")) {
        @{ n = $match.Groups[1].Value; f = [IO.Path]::GetFileName($path); o = $(if ($match.Groups[1].Value -cin @(([string]$env:FAKE_FAILING).Split(';'))) { 'FAIL' } else { 'PASS' }) }
    }
})
foreach ($row in $table) {
    if ($caseFilter -and $row.n -notmatch $caseFilter) { continue }
    if ($fileFilter -and $row.f -notin $fileFilter.Split(';')) { continue }
    if ($env:FAKE_MODE -eq 'empty') { continue }
    if ($env:FAKE_MODE -eq 'omit' -and $row.f -eq 'Test-DLSS5Two.ps1') { continue }
    if ($row.o -eq 'PASS') { $passed++; $lines.Add("PASS $($row.n)") } else { $failed++ }
    $lines.Add("TIME $env:FAKE_MS $($row.o) $($row.f) $($row.n)")
    if ($row.o -eq 'FAIL') { $lines.Add("FAIL $($row.n): boom") }
}
# The summary the harness prints. In the mode othersummary, a pass takes the summary of the other kind of run.
$partial = [bool]($caseFilter -or $fileFilter) -ne ($env:FAKE_MODE -eq 'othersummary')
$summary = $(if ($failed -gt 0) { "$failed FAILED, $passed PASSED" } elseif ($partial) { "PARTIAL RUN PASSED ($passed): a filter selected the cases." } else { "ALL TESTS PASSED ($passed)" })
if ($env:FAKE_MODE -eq 'late') { $lines.Add($summary) }
if ($guard) { $lines.Add('FAIL guard for a missing feature: no such function') }
if ($env:FAKE_MODE -eq 'miscount') { $lines.Add('9 FAILED, 9 PASSED') }
elseif ($env:FAKE_MODE -notin @('incomplete', 'late')) { $lines.Add($summary) }
[IO.File]::WriteAllLines($OutputPath, $lines)
if ($env:FAKE_MODE -eq 'unrestored') { Set-Content -LiteralPath (Join-Path (Split-Path -Parent $PSCommandPath) 'console-record.json') -Value '{}' }
exit 1
'@

# The main test file names two historical packages as fixtures paths, one in each quoting and separator form, and a legacy development path that is no longer tracked.
$mainText = @'
function Get-Helper { 'fixtures\old.cmd'; "fixtures/quoted.cmd"; 'development\legacy.cmd' }
. (Join-Path $PSScriptRoot 'PluriBotHarness.ps1') -UpdaterPath $UpdaterPath
Invoke-PluriBotCase 'main case' { 1 }
. (Join-Path $PSScriptRoot 'Test-DLSS5One.ps1')
. (Join-Path $PSScriptRoot 'Test-DLSS5Two.ps1')
'@

$script:PassingOutput = @(
    'PASS main case', 'TIME 7 PASS Test-DLSS5Adder.ps1 main case',
    'PASS one case', 'TIME 7 PASS Test-DLSS5One.ps1 one case',
    'PASS reads folder', 'TIME 7 PASS Test-DLSS5One.ps1 reads folder',
    'PASS two case', 'TIME 7 PASS Test-DLSS5Two.ps1 two case',
    'SLOW 7 ms main case',
    'ALL TESTS PASSED (4)'
)

function Initialize-Fixture {
    if ([IO.Directory]::Exists($root)) { [IO.Directory]::Delete($root, $true) }
    [void][IO.Directory]::CreateDirectory((Join-Path $tests 'fixtures'))
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'record'))
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'development'))
    [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Adder.ps1'), $mainText)
    # The second case reads the folder of the package under test, which the legacy rules treated as reading the hello-world base.
    [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5One.ps1'), "Invoke-PluriBotCase 'one case' { 1 }`nInvoke-PluriBotCase 'reads folder' { Split-Path -Parent `$UpdaterPath }`n")
    [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "function Get-Two { 2 }`nInvoke-PluriBotCase 'two case' { 3 }`n")
    [IO.File]::WriteAllText((Join-Path $tests 'PluriBotHarness.ps1'), "'harness'`n")
    [IO.File]::WriteAllText((Join-Path $tests 'fixtures/old.cmd'), 'old one')
    [IO.File]::WriteAllText((Join-Path $tests 'fixtures/quoted.cmd'), 'quoted one')
    [IO.File]::WriteAllText((Join-Path $root 'development/legacy.cmd'), 'legacy one')
    [IO.File]::WriteAllText((Join-Path $root 'baseline.cmd'), 'baseline')
    [IO.File]::WriteAllText((Join-Path $root 'runner.ps1'), $fakeRunner)
    [IO.File]::WriteAllText((Join-Path $root 'calls.txt'), '')
}

function Get-RecordPath { return Join-Path $root 'record/candidate-results.json' }

# Runs the baseline with the fixture's paths. It names the fixture's candidate record as the start unless -NoStart is given or -StartFrom names another path.
function Invoke-Baseline {
    param([string]$Ms, [string]$Mode = '', [string]$Failing = '', [switch]$Full, [switch]$NoStart, [string]$StartFrom = (Get-RecordPath))
    $env:FAKE_MS = $Ms
    $env:FAKE_FAILING = $Failing
    $env:FAKE_MODE = $Mode
    $env:FAKE_GUARD = '1'
    $env:FAKE_CALLS = Join-Path $root 'calls.txt'
    $env:FAKE_TESTS = $tests
    $env:FAKE_PACKAGE = Join-Path $root 'package.txt'
    [IO.File]::WriteAllText($env:FAKE_CALLS, '')
    $arguments = @('-NoProfile', '-NonInteractive', '-File', $script, '-BaselinePath', (Join-Path $root 'baseline.cmd'), '-OutputPath', (Join-Path $root 'out.txt'), '-StatePath', (Join-Path $root 'state.json'), '-TestsPath', $tests, '-RunnerPath', (Join-Path $root 'runner.ps1'), '-ConsoleRecordPath', (Join-Path $root 'console-record.json'))
    if (-not $NoStart) { $arguments += @('-StartFrom', $StartFrom) }
    if ($Full) { $arguments += '-Full' }
    $output = & pwsh @arguments 2>&1
    return @{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
}

# Records a finished suite output for the bytes currently in baseline.cmd, as the post-review checks do for a candidate.
function Invoke-Record {
    param([string[]]$Lines = $script:PassingOutput, [switch]$NoRecordPath, [string]$ExpectedInputsSha256 = '')
    $source = Join-Path $root 'candidate-output.txt'
    [IO.File]::WriteAllLines($source, $Lines)
    $arguments = @('-NoProfile', '-NonInteractive', '-File', $script, '-BaselinePath', (Join-Path $root 'baseline.cmd'), '-TestsPath', $tests, '-RunnerPath', (Join-Path $root 'runner.ps1'), '-RecordFrom', $source)
    if (-not $NoRecordPath) { $arguments += @('-RecordPath', (Get-RecordPath)) }
    if ($ExpectedInputsSha256.Length -gt 0) { $arguments += @('-ExpectedInputsSha256', $ExpectedInputsSha256) }
    $output = & pwsh @arguments 2>&1
    return @{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
}

# Alters a stored record and by default recomputes its digest over the new names, files, outcomes and guard failures, so that only the check under test can reject it.
function Update-Record {
    param([string]$Path, [scriptblock]$Change, [switch]$KeepDigest)
    $record = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable -Depth 10
    & $Change $record
    if (-not $KeepDigest) {
        $lines = @($record['cases'] | ForEach-Object { "$($_['name'])`t$($_['file'])`t$($_['outcome'])" }) + @($record['guards'] | ForEach-Object { "guard`t$_" })
        $record['digest'] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.UTF8Encoding]::new($false).GetBytes($lines -join "`n"))).ToLowerInvariant()
    }
    [IO.File]::WriteAllText($Path, ($record | ConvertTo-Json -Depth 10))
}

function Get-Time {
    param([string]$Name)
    foreach ($line in [IO.File]::ReadAllLines((Join-Path $root 'out.txt'))) {
        if ($line -cmatch "^TIME (\d+) \S+ \S+ $([regex]::Escape($Name))$") { return $Matches[1] }
    }
    return 'missing'
}

function Get-Calls { return , @([IO.File]::ReadAllLines((Join-Path $root 'calls.txt'))) }

function Get-Output { return [IO.File]::ReadAllText((Join-Path $root 'out.txt')) }

function Add-ToFile {
    param([string]$Name, [string]$Text)
    [IO.File]::AppendAllText((Join-Path $tests $Name), $Text)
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

function Set-Package {
    param([string]$Name, [string]$Content)
    [IO.File]::WriteAllText((Join-Path $root $Name), $Content)
}

function Get-PackageSha256 {
    param([string]$Name)
    return [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $root $Name))))
}

function Get-CandidateState { return Join-Path $root 'candidate-run.json' }

function Get-CandidateOutput { return [IO.File]::ReadAllText((Join-Path $root 'candidate-out.txt')) }

function Get-SavedPath { return Join-Path $root 'record/saved-results.json' }

function Read-Json {
    param([string]$Path)
    return [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable -Depth 10
}

# Runs the candidate suite against candidate.cmd with the fixture's paths, starting from the fixture's candidate record of -StartPackage's bytes,
# with the given changed cases and selection unless -NoSelection is given. The fake runner reports no guard failure unless -Guard is given.
function Invoke-Candidate {
    param([string[]]$Changed = @(), [object[]]$Selection = @(), [string]$StartPackage = 'previous.cmd', [string]$Failing = '', [switch]$Full, [switch]$NoSelection, [switch]$Guard, [string]$Mode = '')
    $env:FAKE_MS = '50'
    $env:FAKE_FAILING = $Failing
    $env:FAKE_MODE = $Mode
    $env:FAKE_GUARD = $(if ($Guard) { '1' } else { '0' })
    $env:FAKE_CALLS = Join-Path $root 'calls.txt'
    $env:FAKE_TESTS = $tests
    [IO.File]::WriteAllText($env:FAKE_CALLS, '')
    foreach ($path in @((Get-CandidateState), (Join-Path $root 'candidate-out.txt'))) { if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) } }
    $arguments = @('-NoProfile', '-NonInteractive', '-File', $candidateScript, '-CandidatePath', (Join-Path $root 'candidate.cmd'), '-OutputPath', (Join-Path $root 'candidate-out.txt'), '-StatePath', (Get-CandidateState), '-TestsPath', $tests, '-RunnerPath', (Join-Path $root 'runner.ps1'), '-ConsoleRecordPath', (Join-Path $root 'console-record.json'))
    if ($Full) { $arguments += '-Full' }
    else {
        $arguments += @('-StartFrom', (Get-RecordPath), '-StartSha256', (Get-PackageSha256 $StartPackage))
        if (-not $NoSelection) {
            $selectionPath = Join-Path $root 'selection.json'
            [IO.File]::WriteAllText($selectionPath, ([ordered]@{ changed_cases = @($Changed); suite_selection = @($Selection) } | ConvertTo-Json -Depth 10))
            $arguments += @('-SelectionPath', $selectionPath)
        }
    }
    $output = & pwsh @arguments 2>&1
    return @{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
}

# Records a full candidate run of previous.cmd as the fixture's candidate record, the start of the next candidate, candidate.cmd.
function New-StartRecord {
    Set-Package 'previous.cmd' 'previous'
    Copy-Item -LiteralPath (Join-Path $root 'previous.cmd') -Destination (Join-Path $root 'candidate.cmd') -Force
    $result = Invoke-Candidate -Full
    if ($result.Code -ne 0) { throw "the start record could not be made: $($result.Text)" }
    Copy-Item -LiteralPath (Get-CandidateState) -Destination (Get-RecordPath) -Force
    Set-Package 'candidate.cmd' 'candidate'
}

function Get-CandidateInputsSha256 {
    $inputs = (& pwsh -NoProfile -NonInteractive -File $script -BaselinePath (Join-Path $root 'candidate.cmd') -TestsPath $tests -RunnerPath (Join-Path $root 'runner.ps1') -InputsOnly | Out-String).Trim()
    return [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($inputs)))
}

function Invoke-Save {
    param([string]$ExpectedInputsSha256)
    $output = & pwsh -NoProfile -NonInteractive -File $candidateScript -CandidatePath (Join-Path $root 'candidate.cmd') -TestsPath $tests -RunnerPath (Join-Path $root 'runner.ps1') -SaveFrom (Get-CandidateState) -RecordPath (Get-SavedPath) -ExpectedInputsSha256 $ExpectedInputsSha256 2>&1
    return @{ Code = $LASTEXITCODE; Text = ($output -join "`n") }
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
    Invoke-Case 'a first run is full and records guard failures' {
        $result = Invoke-Baseline -Ms 100 -Failing 'one case'
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        $text = Get-Output
        Assert-That $text.Contains('FAIL one case: boom') 'case failure missing'
        Assert-That $text.Contains('FAIL guard for a missing feature: no such function') 'guard failure missing'
        Assert-That $text.Contains('2 FAILED, 3 PASSED') 'summary wrong'
        Assert-That $text.Contains('NOTE full run') 'note missing'
        Assert-That $text.Contains('SLOW 100 ms main case') 'the slowest cases are not listed'
    }
    Invoke-Case 'a package stored under another name runs as the name its mission declares' {
        # The cases expect a package's messages to name DLSS5-Bot.cmd, so the release folder's baseline.cmd runs from a copy under that name.
        $result = Invoke-Baseline -Ms 100
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        $seen = [IO.File]::ReadAllText((Join-Path $root 'package.txt'))
        Assert-That ($seen -ceq 'DLSS5-Bot.cmd|baseline') "the runner was given $seen"
        Assert-That (-not [IO.Directory]::Exists((Join-Path $root 'out.txt.package'))) 'the copy under the declared name was left behind'
    }
    Invoke-Case 'with no change nothing runs and every result is carried' {
        [void](Invoke-Baseline -Ms 100)
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '100') 'result was not carried'
        Assert-That ((Get-Output).Contains('every result carried')) 'carry note missing'
        Assert-That ((Get-Output).Contains('1 FAILED, 4 PASSED')) 'carried summary wrong'
    }
    Invoke-Case 'a case reading the folder of the package under test is carried like any other' {
        [void](Invoke-Baseline -Ms 100)
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'reads folder') -ceq '100') 'the case was not carried'
    }
    Invoke-Case 'the inputs hold no base and a record that still holds one is read as before' {
        [void](Invoke-Baseline -Ms 100)
        $state = [IO.File]::ReadAllText((Join-Path $root 'state.json')) | ConvertFrom-Json -AsHashtable -Depth 10
        Assert-That ((@($state['inputs'].Keys | Sort-Object) -join ',') -ceq 'baseline,files,shared') "inputs: $(@($state['inputs'].Keys) -join ',')"
        Update-Record (Join-Path $root 'state.json') { param($record) $record['inputs']['base'] = 'legacy base hashes' }
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '100') 'the record holding a base was not carried'
    }
    Invoke-Case 'a case that failed when last run reruns alone, and its pass replaces the failure' {
        [void](Invoke-Baseline -Ms 100 -Failing 'one case')
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(one\ case)$] file=[]') "calls: $(Get-Calls)"
        $text = Get-Output
        Assert-That ($text.Contains('PASS one case') -and -not $text.Contains('FAIL one case')) 'the pass did not replace the failure'
        Assert-That ($text -cmatch 'NOTE rerun at \S+: it failed when last run: one case') 'the rerun note is missing'
        Assert-That ((Get-Time 'one case') -ceq '200' -and (Get-Time 'two case') -ceq '100') 'the failed case was not the only rerun'
        Assert-That $text.Contains('FAIL guard for a missing feature: no such function') 'the guard failure was not carried'
        [void](Invoke-Baseline -Ms 300)
        Assert-That ((Get-Calls).Count -eq 0) "a passing case reran: $(Get-Calls)"
    }
    Invoke-Case 'a case that keeps failing reruns every time, once, alone or with its changed file' {
        [void](Invoke-Baseline -Ms 100 -Failing 'one case')
        [void](Invoke-Baseline -Ms 200 -Failing 'one case')
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(one\ case)$] file=[]') "unchanged: $(Get-Calls)"
        Assert-That ((Get-Time 'one case') -ceq '200') 'the failure was carried'
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        [void](Invoke-Baseline -Ms 400 -Failing 'one case')
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[Test-DLSS5One.ps1]') "file: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('FAIL one case: boom')) 'the failure is not reported'
    }
    Invoke-Case 'a single-case rerun selects names ordinally, leaving a carried case that differs only in case' {
        Add-ToFile 'Test-DLSS5Two.ps1' "Invoke-PluriBotCase 'ONE CASE' { 5 }`n"
        [void](Invoke-Baseline -Ms 100 -Failing 'one case')
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(one\ case)$] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'one case') -ceq '200' -and (Get-Time 'ONE CASE') -ceq '100') 'the case differing only in case reran'
    }
    Invoke-Case 'two failed cases differing only in case both rerun' {
        Add-ToFile 'Test-DLSS5Two.ps1' "Invoke-PluriBotCase 'ONE CASE' { 5 }`n"
        [void](Invoke-Baseline -Ms 100 -Failing 'one case;ONE CASE')
        $result = Invoke-Baseline -Ms 200 -Failing 'one case;ONE CASE'
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(one\ case|ONE\ CASE)$] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'one case') -ceq '200' -and (Get-Time 'ONE CASE') -ceq '200') 'a case differing only in case was carried'
    }
    Invoke-Case 'a change inside one file''s cases reruns only that file' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[Test-DLSS5One.ps1]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'one case') -ceq '200') 'the changed file was not rerun'
        Assert-That ((Get-Time 'two case') -ceq '100') 'another file was not carried'
        Assert-That ((Get-Output).Contains('NOTE carried: 1 cases of Test-DLSS5Two.ps1')) 'carry record missing'
    }
    Invoke-Case 'a change to a shared function reruns everything' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5Two.ps1' "function Get-Other { 5 }`n"
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '200') 'not rerun'
    }
    Invoke-Case 'a change to the test harness reruns everything' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'PluriBotHarness.ps1' "'more'`n"
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a changed baseline reruns everything' {
        [void](Invoke-Baseline -Ms 100)
        [IO.File]::WriteAllText((Join-Path $root 'baseline.cmd'), 'other baseline')
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'an interrupted run fails and keeps the earlier records' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        $before = [IO.File]::ReadAllText((Join-Path $root 'state.json'))
        $result = Invoke-Baseline -Ms 200 -Mode 'incomplete'
        Assert-That ($result.Code -ne 0) 'an incomplete run succeeded'
        Assert-That ([IO.File]::ReadAllText((Join-Path $root 'state.json')) -ceq $before) 'the state changed'
        Assert-That ((Get-Time 'one case') -ceq '100') 'the output changed'
    }
    Invoke-Case 'a rerun selecting none of a changed file''s cases fails' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        $result = Invoke-Baseline -Ms 200 -Mode 'empty'
        Assert-That ($result.Code -ne 0) 'an empty rerun succeeded'
    }
    Invoke-Case 'an unreadable record falls back to a full run' {
        [void](Invoke-Baseline -Ms 100)
        [IO.File]::WriteAllText((Join-Path $root 'state.json'), '{ not json')
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'the Full switch reruns everything' {
        [void](Invoke-Baseline -Ms 100)
        [void](Invoke-Baseline -Ms 200 -Full)
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a parsable record without its inputs falls back to a full run' {
        [IO.File]::WriteAllText((Join-Path $root 'state.json'), '{ "schema": 1 }')
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a recorded candidate run of these bytes starts the baseline and nothing runs' {
        $recorded = Invoke-Record
        Assert-That ($recorded.Code -eq 0) "record exit $($recorded.Code): $($recorded.Text)"
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '7') 'the record was not used'
        $text = Get-Output
        Assert-That $text.Contains("NOTE started from $(Get-RecordPath)") 'start note missing'
        Assert-That $text.Contains('ALL TESTS PASSED (4)') 'summary wrong'
        $state = [IO.File]::ReadAllText((Join-Path $root 'state.json')) | ConvertFrom-Json -AsHashtable
        Assert-That ($state['cases'].Count -eq 4) 'the state was not written from the record'
    }
    Invoke-Case 'without -StartFrom a recorded candidate run is not read' {
        [void](Invoke-Record)
        $result = Invoke-Baseline -Ms 200 -NoStart
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('NOTE full run at') -and -not (Get-Output).Contains('started from')) 'the record was used'
    }
    Invoke-Case 'a -StartFrom path that holds no file falls back to a full run and says why' {
        $result = Invoke-Baseline -Ms 200 -StartFrom (Join-Path $root 'record/no-such-results.json')
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('no-such-results.json: it is missing or is not a readable record')) "output: $(Get-Output)"
    }
    Invoke-Case 'a record of other bytes is ignored' {
        [void](Invoke-Record)
        [IO.File]::WriteAllText((Join-Path $root 'baseline.cmd'), 'other baseline')
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That (-not (Get-Output).Contains('NOTE started from')) 'the record was used'
        Assert-That ((Get-Output).Contains('it records other baseline bytes')) 'the reason is missing'
    }
    Invoke-Case 'a change inside one file''s cases after the record reruns only that file' {
        [void](Invoke-Record)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[Test-DLSS5One.ps1]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'one case') -ceq '200') 'the changed file was not rerun'
        Assert-That ((Get-Time 'two case') -ceq '7') 'another file was not carried'
    }
    Invoke-Case 'a shared change after the record reruns everything' {
        [void](Invoke-Record)
        Add-ToFile 'Test-DLSS5Two.ps1' "function Get-Other { 5 }`n"
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That (-not (Get-Output).Contains('NOTE started from')) 'a full run claimed the record'
    }
    Invoke-Case 'this release''s own results win over a record' {
        [void](Invoke-Baseline -Ms 100)
        [void](Invoke-Record)
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '100') 'the record replaced the results'
    }
    Invoke-Case 'the Full switch ignores a record' {
        [void](Invoke-Record)
        [void](Invoke-Baseline -Ms 200 -Full)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a damaged record is ignored' {
        [IO.File]::WriteAllText((Get-RecordPath), '{ not json')
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a stored record holding a failure is ignored' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) { param($record) $record['cases'][0]['outcome'] = 'FAIL' }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('it records a failing case')) 'the reason is missing'
    }
    Invoke-Case 'a record that lost cases but kept its digest is ignored' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) -KeepDigest { param($record) $record['cases'] = @($record['cases'][0]) }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'results that lost a guard failure but kept their digest fall back to a full run' {
        [void](Invoke-Baseline -Ms 100)
        Update-Record (Join-Path $root 'state.json') -KeepDigest { param($record) $record['guards'] = @() }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('FAIL guard for a missing feature')) 'the guard failure was lost'
    }
    Invoke-Case 'a guard failure that is not text is ignored' {
        [void](Invoke-Baseline -Ms 100)
        Update-Record (Join-Path $root 'state.json') { param($record) $record['guards'] = @(5) }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a console host left unrestored fails the run and keeps the earlier records' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        $before = [IO.File]::ReadAllText((Join-Path $root 'state.json'))
        $result = Invoke-Baseline -Ms 200 -Mode 'unrestored'
        Assert-That ($result.Code -ne 0) 'an unrestored run succeeded'
        Assert-That ($result.Text.Contains('did not restore the console host')) "text: $($result.Text)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $root 'state.json')) -ceq $before) 'the state changed'
        Assert-That ([IO.File]::Exists((Join-Path $root 'console-record.json'))) 'the console record was removed'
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
    Invoke-Case 'a rerun adding a name another file carries fails and keeps the earlier records' {
        [void](Invoke-Baseline -Ms 100)
        $state = [IO.File]::ReadAllText((Join-Path $root 'state.json'))
        $out = Get-Output
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'two case' { 4 }`n"
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -ne 0 -and $result.Text.Contains('reported twice: two case')) "exit $($result.Code): $($result.Text)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $root 'state.json')) -ceq $state) 'the earlier state changed'
        Assert-That ((Get-Output) -ceq $out) 'the earlier output changed'
    }
    Invoke-Case 'a rerun from a candidate record adding a name another file carries fails and writes nothing' {
        [void](Invoke-Record)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'two case' { 4 }`n"
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -ne 0 -and $result.Text.Contains('reported twice: two case')) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls)[0] -ceq 'case=[] file=[Test-DLSS5One.ps1]') "calls: $(Get-Calls)"
        Assert-That (-not [IO.File]::Exists((Join-Path $root 'state.json'))) 'a state was written'
        Assert-That (-not [IO.File]::Exists((Join-Path $root 'out.txt'))) 'an output was written'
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
    Invoke-Case 'a blank line added inside a shared multi-line string reruns everything' {
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "function Get-Two { @'`nfirst`nsecond`n'@ }`nInvoke-PluriBotCase 'two case' { 3 }`n")
        [void](Invoke-Baseline -Ms 100)
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "function Get-Two { @'`nfirst`n`nsecond`n'@ }`nInvoke-PluriBotCase 'two case' { 3 }`n")
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a blank line added outside any case or string still reruns only that file' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5Two.ps1' "`n`n"
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[Test-DLSS5Two.ps1]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a file whose cases were all removed reruns everything and says why' {
        [void](Invoke-Baseline -Ms 100)
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "function Get-Two { 2 }`n")
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('Test-DLSS5Two.ps1 no longer declares any cases')) 'the reason is missing'
    }
    Invoke-Case 'a record of a run stopped by a guard is not a start' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) { param($record) $record['guards'] = @('FAIL guard for a missing feature: no such function') }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That (-not (Get-Output).Contains('NOTE started from')) 'the record was used'
        Assert-That ((Get-Output).Contains('it records a guard failure')) 'the reason is missing'
    }
    Invoke-Case 'recording refuses a run with a guard failure and writes nothing' {
        $result = Invoke-Record -Lines @('PASS main case', 'TIME 7 PASS Test-DLSS5Adder.ps1 main case', 'FAIL guard for a missing feature: no such function', '1 FAILED, 1 PASSED')
        Assert-That ($result.Code -ne 0) 'a guard failure was recorded'
        Assert-That ($result.Text.Contains('Refused to record a run with 1 failures')) "text: $($result.Text)"
        Assert-That (-not [IO.File]::Exists((Get-RecordPath))) 'wrote a record'
    }
    Invoke-Case 'recording without a record path is refused unless it only validates' {
        $result = Invoke-Record -NoRecordPath
        Assert-That ($result.Code -ne 0 -and $result.Text.Contains('Give -RecordPath')) "exit $($result.Code): $($result.Text)"
        Assert-That (@([IO.Directory]::GetFiles((Join-Path $root 'record'))).Count -eq 0) 'wrote a record'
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
    Invoke-Case 'a changed or added suite runner script reruns everything' {
        [void](Invoke-Baseline -Ms 100)
        [IO.File]::AppendAllText((Join-Path $root 'runner.ps1'), "# changed`n")
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "changed: $(Get-Calls)"
        [IO.File]::WriteAllText((Join-Path $root 'Invoke-SuiteToFile.ps1'), "'wrapper'`n")
        [void](Invoke-Baseline -Ms 300)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "added: $(Get-Calls)"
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
    Invoke-Case 'a summary that is not the last line still counts as finished' {
        $result = Invoke-Baseline -Ms 100 -Mode 'late'
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Output).Contains('FAIL guard for a missing feature')) 'the later guard failure was lost'
    }
    Invoke-Case 'recording refuses output with two summaries' {
        $result = Invoke-Record -Lines ($script:PassingOutput + @('ALL TESTS PASSED (4)'))
        Assert-That ($result.Code -ne 0) 'two summaries were accepted'
        Assert-That (-not [IO.File]::Exists((Get-RecordPath))) 'wrote a record'
    }
    Invoke-Case 'a rerun missing one changed file''s cases fails and keeps the earlier records' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        Add-ToFile 'Test-DLSS5Two.ps1' "Invoke-PluriBotCase 'added two' { 4 }`n"
        $before = [IO.File]::ReadAllText((Join-Path $root 'state.json'))
        $result = Invoke-Baseline -Ms 200 -Mode 'omit'
        Assert-That ($result.Code -ne 0) 'the rerun succeeded'
        Assert-That ($result.Text.Contains('Test-DLSS5Two.ps1 ran none')) "text: $($result.Text)"
        Assert-That ([IO.File]::ReadAllText((Join-Path $root 'state.json')) -ceq $before) 'the state changed'
    }
    Invoke-Case 'a change inside the cases of a file its guard stopped runs nothing' {
        [IO.File]::AppendAllText((Join-Path $tests 'Test-DLSS5Adder.ps1'), "`n. (Join-Path `$PSScriptRoot 'Test-DLSS5Guarded.ps1')`n")
        Add-ToFile 'Test-DLSS5Guarded.ps1' "if (`$true) { `$script:Failures.Add('FAIL guard for a missing feature: no such function'); return }`nInvoke-PluriBotCase 'guarded case' { 1 }`n"
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5Guarded.ps1' "Invoke-PluriBotCase 'another guarded case' { 2 }`n"
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('its guard stops it')) 'note missing'
        Assert-That (-not (Get-Output).Contains('no input changed')) 'a changed input was reported as unchanged'
        Assert-That ((Get-Time 'main case') -ceq '100') 'not carried'
    }
    Invoke-Case 'a changed file with no results and no fired guard reruns everything' {
        [IO.File]::AppendAllText((Join-Path $tests 'Test-DLSS5Adder.ps1'), "`n. (Join-Path `$PSScriptRoot 'Test-DLSS5Silent.ps1')`n")
        Add-ToFile 'Test-DLSS5Silent.ps1' "# no cases yet`n"
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5Silent.ps1' "Invoke-PluriBotCase 'first case of a file' { 2 }`n"
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('Test-DLSS5Silent.ps1 changed and has no earlier results')) 'the wrong rule reran it'
    }
    Invoke-Case 'a full run missing a declared case fails and writes nothing' {
        $result = Invoke-Baseline -Ms 100 -Mode 'omit'
        Assert-That ($result.Code -ne 0) 'an incomplete run succeeded'
        Assert-That ($result.Text.Contains('1 missing')) "text: $($result.Text)"
        Assert-That (-not [IO.File]::Exists((Join-Path $root 'state.json'))) 'wrote a state'
        Assert-That (-not [IO.File]::Exists((Join-Path $root 'out.txt'))) 'wrote an output'
    }
    Invoke-Case 'a stored record missing a declared case fails instead of carrying' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) { param($record) $record['cases'] = @($record['cases'][0..2]) }
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -ne 0) 'an incomplete record was carried'
        Assert-That ($result.Text.Contains('1 missing')) "text: $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
    }
    Invoke-Case 'a full run whose summary disagrees with its results fails and writes nothing' {
        $result = Invoke-Baseline -Ms 100 -Mode 'miscount'
        Assert-That ($result.Code -ne 0) 'a contradictory run succeeded'
        Assert-That ($result.Text.Contains('does not match')) "text: $($result.Text)"
        Assert-That (-not [IO.File]::Exists((Join-Path $root 'state.json'))) 'wrote a state'
        Assert-That (-not [IO.File]::Exists((Join-Path $root 'out.txt'))) 'wrote an output'
    }
    Invoke-Case 'a partial run whose summary disagrees with its results keeps the earlier records' {
        [void](Invoke-Baseline -Ms 100)
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        $before = [IO.File]::ReadAllText((Join-Path $root 'state.json'))
        $result = Invoke-Baseline -Ms 200 -Mode 'miscount'
        Assert-That ($result.Code -ne 0) 'a contradictory run succeeded'
        Assert-That ([IO.File]::ReadAllText((Join-Path $root 'state.json')) -ceq $before) 'the state changed'
        Assert-That ((Get-Time 'one case') -ceq '100') 'the output changed'
    }
    Invoke-Case 'recording refuses a passing run that does not cover the declared cases' {
        $partial = @('PASS main case', 'TIME 7 PASS Test-DLSS5Adder.ps1 main case', 'ALL TESTS PASSED (1)')
        $result = Invoke-Record -Lines $partial
        Assert-That ($result.Code -ne 0) 'a partial run was recorded'
        Assert-That ($result.Text.Contains('3 missing')) "text: $($result.Text)"
        Assert-That (-not [IO.File]::Exists((Get-RecordPath))) 'wrote a record'
        $extra = $script:PassingOutput[0..7] + @('TIME 7 PASS Test-DLSS5Two.ps1 ghost case', 'ALL TESTS PASSED (5)')
        $result = Invoke-Record -Lines $extra
        Assert-That ($result.Code -ne 0) 'an unknown case was recorded'
        Assert-That ($result.Text.Contains('1 unknown')) "text: $($result.Text)"
    }
    Invoke-Case 'validation applies the record checks and writes nothing' {
        $source = Join-Path $root 'candidate-output.txt'
        [IO.File]::WriteAllLines($source, $script:PassingOutput)
        $arguments = @('-NoProfile', '-NonInteractive', '-File', $script, '-BaselinePath', (Join-Path $root 'baseline.cmd'), '-TestsPath', $tests, '-RecordFrom', $source, '-RecordPath', (Get-RecordPath), '-ValidateOnly')
        $output = & pwsh @arguments 2>&1
        Assert-That ($LASTEXITCODE -eq 0) "exit ${LASTEXITCODE}: $output"
        Assert-That (-not [IO.File]::Exists((Get-RecordPath))) 'validation wrote a record'
        [IO.File]::WriteAllLines($source, @('PASS main case', 'TIME 7 PASS Test-DLSS5Adder.ps1 main case', 'ALL TESTS PASSED (1)'))
        $output = & pwsh @arguments 2>&1
        Assert-That ($LASTEXITCODE -ne 0) 'validation accepted an incomplete run'
    }
    Invoke-Case 'recording refuses output reporting a case twice' {
        $result = Invoke-Record -Lines @('TIME 7 PASS Test-DLSS5Adder.ps1 main case', 'TIME 7 PASS Test-DLSS5Adder.ps1 main case', 'ALL TESTS PASSED (2)')
        Assert-That ($result.Code -ne 0) 'a repeated case was accepted'
        Assert-That ($result.Text.Contains('twice')) "text: $($result.Text)"
    }
    Invoke-Case 'a case marked live-input reruns every time, also from a record' {
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "function Get-Two { 2 }`nInvoke-PluriBotCase 'two case' {`n    # live-input: this machine`n    3`n}`n")
        [void](Invoke-Record)
        $result = Invoke-Baseline -Ms 100
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(two\ case)$] file=[]') "first: $(Get-Calls)"
        Assert-That ((Get-Time 'two case') -ceq '100') 'not rerun from the record'
        Assert-That ((Get-Time 'main case') -ceq '7') 'not carried from the record'
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(two\ case)$] file=[]') "second: $(Get-Calls)"
        Assert-That ((Get-Time 'two case') -ceq '200') 'not rerun'
        Assert-That ((Get-Output).Contains('it reads live machine state')) 'note missing'
        Assert-That (-not (Get-Output).Contains('no input changed')) 'a rerun was reported as nothing changed'
    }
    Invoke-Case 'a record with an unknown outcome is ignored' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) { param($record) $record['cases'][0]['outcome'] = 'SKIP' }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a record naming a case twice is ignored' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) { param($record) $record['cases'][1]['name'] = $record['cases'][0]['name'] }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'a record with a case missing a field is ignored' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) { param($record) $record['cases'][0].Remove('ranAt') }
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
    }
    Invoke-Case 'damaged results of this release fall back to a full run' {
        [void](Invoke-Baseline -Ms 100)
        Update-Record (Join-Path $root 'state.json') { param($record) $record['cases'][0]['outcome'] = 'SKIP' }
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "calls: $(Get-Calls)"
        Assert-That ((Get-Time 'main case') -ceq '200') 'not rerun'
    }
    Invoke-Case 'a changed or removed fixture package that the tests name reruns everything, in either quoting form' {
        [void](Invoke-Baseline -Ms 100)
        [IO.File]::WriteAllText((Join-Path $tests 'fixtures/old.cmd'), 'old two')
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "changed: $(Get-Calls)"
        [IO.File]::Delete((Join-Path $tests 'fixtures/old.cmd'))
        [void](Invoke-Baseline -Ms 300)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "removed: $(Get-Calls)"
        [IO.File]::WriteAllText((Join-Path $tests 'fixtures/quoted.cmd'), 'quoted two')
        [void](Invoke-Baseline -Ms 400)
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "double-quoted: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('code the cases share changed')) 'the wrong rule reran it'
    }
    Invoke-Case 'a fixture package that the tests do not name, or a legacy development path, is not an input' {
        [void](Invoke-Baseline -Ms 100)
        [IO.File]::WriteAllText((Join-Path $tests 'fixtures/unnamed.cmd'), 'unnamed')
        # The legacy rules resolved a development path against the parent of the tests folder.
        [IO.File]::WriteAllText((Join-Path $root 'development/legacy.cmd'), 'legacy two')
        [void](Invoke-Baseline -Ms 200)
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
    }
    Invoke-Case 'the inputs mode prints the inputs and runs nothing' {
        $output = & pwsh -NoProfile -NonInteractive -File $script -BaselinePath (Join-Path $root 'baseline.cmd') -TestsPath $tests -RunnerPath (Join-Path $root 'runner.ps1') -InputsOnly 2>&1
        Assert-That ($LASTEXITCODE -eq 0) "exit ${LASTEXITCODE}: $output"
        Assert-That (($output -join '') -match '"shared"') "output: $output"
        Assert-That (($output -join '') -cnotmatch '"base"') "the inputs hold a base: $output"
        Assert-That ([IO.File]::ReadAllText((Join-Path $root 'calls.txt')).Length -eq 0) 'something ran'
    }
    Invoke-Case 'saving candidate results refuses a suite input that changed after the checks' {
        $inputs = (& pwsh -NoProfile -NonInteractive -File $script -BaselinePath (Join-Path $root 'baseline.cmd') -TestsPath $tests -RunnerPath (Join-Path $root 'runner.ps1') -InputsOnly | Out-String).Trim()
        Assert-That ($LASTEXITCODE -eq 0 -and $inputs.Length -gt 0) "could not read suite inputs: $inputs"
        $sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($inputs)))
        Add-ToFile 'PluriBotHarness.ps1' ("`n" + "'changed harness'")
        $result = Invoke-Record -ExpectedInputsSha256 $sha256
        Assert-That ($result.Code -ne 0 -and $result.Text.Contains('The suite inputs changed before the results could be saved.')) "wrong result: $($result.Text)"
        Assert-That (-not [IO.File]::Exists((Get-RecordPath))) 'wrote a record for changed suite inputs'
    }
    Invoke-Case 'recording refuses a filtered run and writes nothing' {
        $filtered = @('RUN main case') + $script:PassingOutput
        $result = Invoke-Record -Lines $filtered
        Assert-That ($result.Code -ne 0) 'a filtered run was recorded'
        Assert-That ($result.Text.Contains('filtered')) "text: $($result.Text)"
        Assert-That (-not [IO.File]::Exists((Get-RecordPath))) 'wrote a record'
    }
    Invoke-Case 'recording refuses the partial summary of a filtered run' {
        $result = Invoke-Record -Lines (@($script:PassingOutput | Select-Object -SkipLast 1) + 'PARTIAL RUN PASSED (4): a filter selected the cases.')
        Assert-That ($result.Code -ne 0 -and $result.Text.Contains('is not the summary of a whole run')) "text: $($result.Text)"
        Assert-That (-not [IO.File]::Exists((Get-RecordPath))) 'wrote a record'
    }
    Invoke-Case 'recording refuses a failing, unfinished or miscounted run and writes nothing' {
        $failing = @('TIME 7 FAIL Test-DLSS5One.ps1 one case', 'FAIL one case: boom', '1 FAILED, 0 PASSED')
        $unfinished = @('PASS main case', 'TIME 7 PASS Test-DLSS5Adder.ps1 main case')
        $miscounted = @('PASS main case', 'TIME 7 PASS Test-DLSS5Adder.ps1 main case', 'ALL TESTS PASSED (2)')
        foreach ($lines in @(, $failing) + @(, $unfinished) + @(, $miscounted)) {
            $result = Invoke-Record -Lines $lines
            Assert-That ($result.Code -ne 0) "accepted: $($lines -join ' | ')"
            Assert-That (-not [IO.File]::Exists((Get-RecordPath))) "wrote a record: $($lines -join ' | ')"
        }
    }
    Invoke-Case 'the baseline failure check passes when every failure is listed, guard failures and comments included' {
        $lines = @('NOTE full run at 20260101T000000Z: requested; nothing carried', 'FAIL one case: boom', 'TIME 7 FAIL Test-DLSS5One.ps1 one case', 'PASS two case', 'TIME 7 PASS Test-DLSS5Two.ps1 two case', 'FAIL guard cases: the updater under test has no single-instance guard', '2 FAILED, 1 PASSED')
        $result = Invoke-Compare -Lines $lines -Expected @('# the cases this release changes', '', 'one case', 'guard cases', 'a listed case that passes')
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
        Assert-That ($result.Code -ne 0 -and $result.Text.Contains('did not finish')) "exit $($result.Code): $($result.Text)"
    }
    Invoke-Case 'a candidate starts from a record without ranOn and runs only the stalest case as its sample' {
        [void](Invoke-Record)
        Update-Record (Get-RecordPath) { param($record) foreach ($case in $record['cases']) { $case.Remove('ranOn') } }
        Set-Package 'candidate.cmd' 'candidate'
        $result = Invoke-Candidate -StartPackage 'baseline.cmd'
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(main\ case)$] file=[]') "calls: $(Get-Calls)"
        $text = Get-CandidateOutput
        Assert-That ($text.Contains("NOTE started from $(Get-RecordPath): 1 cases ran at") -and $text.Contains(', 3 carried')) "output: $text"
        Assert-That ($text.Contains('NOTE ran: rotation: last ran on candidate bytes at')) 'the sample note is missing'
        $state = Read-Json (Get-CandidateState)
        Assert-That ($state['inputs']['baseline'] -ceq (Get-PackageSha256 'candidate.cmd')) 'the record does not name the candidate'
        $byName = @{}
        foreach ($case in $state['cases']) { $byName[$case['name']] = $case['ranOn'] }
        Assert-That ($byName['main case'] -ceq (Get-PackageSha256 'candidate.cmd')) 'the sampled case does not record the candidate'
        Assert-That ($byName['two case'] -ceq (Get-PackageSha256 'baseline.cmd')) 'a carried case without ranOn does not read as run on its record''s package'
    }
    Invoke-Case 'the targeted set unites the selected cases and files, the changed cases and the sample' {
        New-StartRecord
        $selection = @([ordered]@{ case = 'reads folder'; reason = 'the engine change reads the folder' }, [ordered]@{ file = 'Test-DLSS5Two.ps1'; reason = 'the mission change' })
        $result = Invoke-Candidate -Changed @('one case', 'guard cases') -Selection $selection
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(reads\ folder|two\ case|one\ case|main\ case)$] file=[]') "calls: $(Get-Calls)"
        $text = Get-CandidateOutput
        Assert-That $text.Contains('NOTE ran: selected: the engine change reads the folder: reads folder') 'the case selection note is missing'
        Assert-That $text.Contains('NOTE ran: selected with Test-DLSS5Two.ps1: the mission change: two case') 'the file selection note is missing'
        Assert-That $text.Contains('NOTE ran: the release changed it: one case') 'the changed case note is missing'
        Assert-That $text.Contains('NOTE not run as a changed case: no loaded test file declares guard cases') 'the undeclared changed case is not named'
    }
    Invoke-Case 'the carry rules rerun a changed file and a live-input case, and a shared change runs everything' {
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5Two.ps1'), "function Get-Two { 2 }`nInvoke-PluriBotCase 'two case' { 3 }`nInvoke-PluriBotCase 'live case' {`n    # live-input: this machine`n    4`n}`n")
        New-StartRecord
        Add-ToFile 'Test-DLSS5One.ps1' "Invoke-PluriBotCase 'added' { 4 }`n"
        $result = Invoke-Candidate
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(one\ case|reads\ folder|added|live\ case|main\ case)$] file=[]') "file and live: $(Get-Calls)"
        Assert-That ((Get-CandidateOutput).Contains('NOTE ran: Test-DLSS5One.ps1 changed inside its cases: added')) 'the file rerun note is missing'
        Assert-That ((Get-CandidateOutput).Contains('NOTE carried: 1 cases of Test-DLSS5Two.ps1')) 'the carried case is not named'
        Add-ToFile 'Test-DLSS5Two.ps1' "function Get-Other { 5 }`n"
        $result = Invoke-Candidate
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "shared: $(Get-Calls)"
        Assert-That ((Get-CandidateOutput).Contains('code the cases share changed; nothing carried')) 'the full run does not say why'
    }
    Invoke-Case 'the rotation takes the stalest unselected cases, rounds its share up and runs what is left when fewer remain' {
        Add-ToFile 'Test-DLSS5Two.ps1' ((1..7 | ForEach-Object { "Invoke-PluriBotCase 'extra $_' { $_ }`n" }) -join '')
        New-StartRecord
        $result = Invoke-Candidate
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(extra\ 1|extra\ 2)$] file=[]') "eleven cases sample two, by name on a tie: $(Get-Calls)"
        Update-Record (Get-RecordPath) { param($record) foreach ($case in $record['cases']) { $case['ranAt'] = $(if ($case['name'] -ceq 'two case') { '20200101T000000Z' } elseif ($case['name'] -ceq 'reads folder') { '20210101T000000Z' } else { '20220101T000000Z' }) } }
        $result = Invoke-Candidate
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(two\ case|reads\ folder)$] file=[]') "stalest first: $(Get-Calls)"
        $selection = @([ordered]@{ file = 'Test-DLSS5Two.ps1'; reason = 'r' }, [ordered]@{ case = 'main case'; reason = 'r' }, [ordered]@{ case = 'one case'; reason = 'r' })
        $result = Invoke-Candidate -Selection $selection
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls)[0].Contains('|reads\ folder)$]') -and (Get-CandidateOutput).Contains(', 0 carried')) "fewer left than the sample: $(Get-Calls)"
    }
    Invoke-Case 'the candidate suite runs every case when asked, or when its start is missing, of other bytes, failing or stopped by a guard' {
        $fallbacks = [ordered]@{
            'requested' = { Invoke-Candidate -Full }
            'it is missing or is not a readable record' = { [IO.File]::Delete((Get-RecordPath)); Invoke-Candidate }
            'it records other baseline bytes' = { Invoke-Candidate -StartPackage 'candidate.cmd' }
            'it records a failing case' = { Update-Record (Get-RecordPath) { param($record) $record['cases'][0]['outcome'] = 'FAIL' }; Invoke-Candidate }
            'it records a guard failure' = { Update-Record (Get-RecordPath) { param($record) $record['guards'] = @('FAIL guard for a missing feature: no such function') }; Invoke-Candidate }
        }
        foreach ($why in $fallbacks.Keys) {
            New-StartRecord
            $result = & $fallbacks[$why]
            Assert-That ($result.Code -eq 0) "${why}: exit $($result.Code): $($result.Text)"
            Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[] file=[]') "${why}: calls: $(Get-Calls)"
            Assert-That ((Get-CandidateOutput) -cmatch "NOTE full run at \S+: .*$([regex]::Escape($why)); nothing carried") "${why}: output: $(Get-CandidateOutput)"
        }
    }
    Invoke-Case 'the candidate suite refuses a pass whose summary is of the other kind of run' {
        New-StartRecord
        $filtered = Invoke-Candidate -Mode 'othersummary'
        Assert-That ($filtered.Code -ne 0 -and $filtered.Text.Contains('is not the summary of a filtered run')) "filtered: $($filtered.Text)"
        $whole = Invoke-Candidate -Full -Mode 'othersummary'
        Assert-That ($whole.Code -ne 0 -and $whole.Text.Contains('is not the summary of a whole run')) "whole: $($whole.Text)"
        Assert-That (-not [IO.File]::Exists((Get-CandidateState))) 'wrote results'
    }
    Invoke-Case 'the candidate suite refuses a missing or unknown selection and runs nothing' {
        New-StartRecord
        $refusals = [ordered]@{
            'Give -SelectionPath' = { Invoke-Candidate -NoSelection }
            'do not declare: no such case' = { Invoke-Candidate -Selection @([ordered]@{ case = 'no such case'; reason = 'r' }) }
            'does not load: Test-DLSS5None.ps1' = { Invoke-Candidate -Selection @([ordered]@{ file = 'Test-DLSS5None.ps1'; reason = 'r' }) }
            'names neither one case nor one file' = { Invoke-Candidate -Selection @([ordered]@{ case = 'main case'; file = 'Test-DLSS5Two.ps1'; reason = 'r' }) }
            'gives no reason' = { Invoke-Candidate -Selection @([ordered]@{ case = 'main case'; reason = '' }) }
        }
        foreach ($message in $refusals.Keys) {
            $result = & $refusals[$message]
            Assert-That ($result.Code -ne 0 -and $result.Text.Contains($message)) "${message}: exit $($result.Code): $($result.Text)"
            Assert-That ((Get-Calls).Count -eq 0) "${message}: calls: $(Get-Calls)"
            Assert-That (-not [IO.File]::Exists((Get-CandidateState))) "${message}: wrote results"
        }
    }
    Invoke-Case 'a failing candidate case or guard fails the candidate suite and writes no results' {
        New-StartRecord
        $result = Invoke-Candidate -Failing 'main case'
        Assert-That ($result.Code -ne 0) 'a failing candidate passed'
        Assert-That ((Get-CandidateOutput).Contains('FAIL main case: boom')) 'the failure is not in the output'
        Assert-That (-not [IO.File]::Exists((Get-CandidateState))) 'wrote results for a failing candidate'
        $result = Invoke-Candidate -Full -Guard
        Assert-That ($result.Code -ne 0 -and (Get-CandidateOutput).Contains('FAIL guard for a missing feature')) 'a guard failure passed'
        Assert-That (-not [IO.File]::Exists((Get-CandidateState))) 'wrote results for a guarded candidate'
    }
    Invoke-Case 'saving candidate results refuses other inputs and saves a merged record the next baseline starts from' {
        New-StartRecord
        [void](Invoke-Candidate)
        $inputs = Get-CandidateInputsSha256
        Add-ToFile 'PluriBotHarness.ps1' "`n'changed harness'"
        $refused = Invoke-Save -ExpectedInputsSha256 $inputs
        Assert-That ($refused.Code -ne 0 -and $refused.Text.Contains('The suite inputs changed before the results could be saved.')) "changed inputs: $($refused.Text)"
        $refused = Invoke-Save -ExpectedInputsSha256 (Get-CandidateInputsSha256)
        Assert-That ($refused.Code -ne 0 -and $refused.Text.Contains('recorded against other inputs')) "results of other inputs: $($refused.Text)"
        Assert-That (-not [IO.File]::Exists((Get-SavedPath))) 'saved refused results'
        Initialize-Fixture
        New-StartRecord
        [void](Invoke-Candidate)
        $saved = Invoke-Save -ExpectedInputsSha256 (Get-CandidateInputsSha256)
        Assert-That ($saved.Code -eq 0 -and $saved.Text.Contains('4 passing cases, 3 of them carried')) "save: $($saved.Text)"
        # The candidate becomes the next release's baseline, which starts from the saved mixed record and carries its carried cases as passing.
        Copy-Item -LiteralPath (Get-SavedPath) -Destination (Get-RecordPath) -Force
        Copy-Item -LiteralPath (Join-Path $root 'candidate.cmd') -Destination (Join-Path $root 'baseline.cmd') -Force
        $result = Invoke-Baseline -Ms 200
        Assert-That ($result.Code -eq 0) "baseline exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 0) "calls: $(Get-Calls)"
        Assert-That ((Get-Output).Contains('which carried 3 of its cases from earlier candidates'' runs') -and (Get-Output).Contains('ALL TESTS PASSED (4)')) "output: $(Get-Output)"
    }
    Invoke-Case 'a case removed from a file that keeps other cases is dropped, not carried' {
        New-StartRecord
        [IO.File]::WriteAllText((Join-Path $tests 'Test-DLSS5One.ps1'), "Invoke-PluriBotCase 'one case' { 1 }`n")
        $result = Invoke-Candidate
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(one\ case|main\ case)$] file=[]') "calls: $(Get-Calls)"
        $names = @((Read-Json (Get-CandidateState))['cases'] | ForEach-Object { $_['name'] })
        Assert-That ('reads folder' -cnotin $names -and $names.Count -eq 3) "the removed case was carried: $($names -join ', ')"
    }
    Invoke-Case 'the rotation tells apart case names that differ only in letter case' {
        Add-ToFile 'Test-DLSS5Two.ps1' "Invoke-PluriBotCase 'TWO CASE' { 5 }`n"
        New-StartRecord
        Update-Record (Get-RecordPath) { param($record) foreach ($case in $record['cases']) { $case['ranAt'] = $(if ($case['name'] -ceq 'two case') { '20200101T000000Z' } elseif ($case['name'] -ceq 'TWO CASE') { '20240101T000000Z' } else { '20220101T000000Z' }) } }
        $order = @((Read-Json (Get-RecordPath))['cases'] | ForEach-Object { $_['name'] }) -join ','
        Assert-That ($order.IndexOf('two case', [StringComparison]::Ordinal) -lt $order.IndexOf('TWO CASE', [StringComparison]::Ordinal)) "the fixture does not list the older name first: $order"
        $result = Invoke-Candidate
        Assert-That ($result.Code -eq 0) "exit $($result.Code): $($result.Text)"
        Assert-That ((Get-Calls).Count -eq 1 -and (Get-Calls)[0] -ceq 'case=[(?-i)^(two\ case)$] file=[]') "calls: $(Get-Calls)"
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
