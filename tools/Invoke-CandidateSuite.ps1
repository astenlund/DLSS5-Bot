# Runs the release suite's targeted set against a release candidate and merges the results it carries from the previous candidate's run, or
# with -SaveFrom saves such merged results as the candidate-results.json the next release starts from. The results have the format that
# Suite-Results.ps1 describes; tools/Invoke-PostReviewChecks.ps1 calls both modes.
#
# The targeted set is the union of the cases the release changed, the cases the carry rules rerun from the previous candidate's results when
# the package hash is ignored (since it changes with every release), the cases and test files the release record selects, and a rotating
# sample of a tenth of the declared cases, rounded up, taken from the cases nothing else selects whose last run on candidate bytes is oldest.
# A missing or unusable start, a carry rule that calls for a full run, or -Full runs every case instead. The candidate must pass every case
# it runs, so unlike the baseline runner this exits nonzero on any failure.
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    # The release candidate under test.
    [Parameter(Mandatory)][string]$CandidatePath,
    # The suite output of the candidate, with the carried and run results merged.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$OutputPath,
    # Where the merged results go; -SaveFrom later saves them as the release's candidate-results.json.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$StatePath,
    # The previous release's candidate-results.json and the SHA-256 of that release's package, which the record must name as its own.
    [Parameter(ParameterSetName = 'Run')][string]$StartFrom = '',
    [Parameter(ParameterSetName = 'Run')][string]$StartSha256 = '',
    # A JSON file holding the release record's changed_cases and suite_selection; required unless -Full.
    [Parameter(ParameterSetName = 'Run')][string]$SelectionPath = '',
    [Parameter(ParameterSetName = 'Run')][switch]$Full,
    # With -SaveFrom, nothing runs: the merged results named here are checked against this candidate and the current inputs and saved as -RecordPath.
    [Parameter(Mandatory, ParameterSetName = 'Save')][string]$SaveFrom,
    [Parameter(Mandatory, ParameterSetName = 'Save')][string]$RecordPath,
    # The SHA-256 of the compact JSON that Invoke-BaselineSuite.ps1 -InputsOnly printed for the candidate before the suite ran.
    [Parameter(Mandatory, ParameterSetName = 'Save')][string]$ExpectedInputsSha256,
    [string]$TestsPath = (Join-Path $PSScriptRoot '..\tests'),
    [string]$RunnerPath = (Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1'),
    # The runner removes this only after confirming the console host is restored, so its presence after a run means the restoration failed. Only read here, never deleted.
    [string]$ConsoleRecordPath = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\test-runs\console-delegation-restore.json')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Suite-Results.ps1')
$sampleShare = 0.1
$CandidatePath = [IO.Path]::GetFullPath($CandidatePath)
$TestsPath = [IO.Path]::GetFullPath($TestsPath)
$RunnerPath = [IO.Path]::GetFullPath($RunnerPath)
$ConsoleRecordPath = [IO.Path]::GetFullPath($ConsoleRecordPath)
$inputs = Get-SuiteInputs -PackagePath $CandidatePath

if ($PSCmdlet.ParameterSetName -ceq 'Save') {
    $inputJson = $inputs | ConvertTo-Json -Depth 10 -Compress
    if ((Get-Sha256 ($script:Utf8.GetBytes($inputJson))) -cne $ExpectedInputsSha256) { throw 'The suite inputs changed before the results could be saved.' }
    $record = Read-Record ([IO.Path]::GetFullPath($SaveFrom))
    if ($null -eq $record) { throw "Refused to save results that are missing or not a readable record: $SaveFrom" }
    if (($record['inputs'] | ConvertTo-Json -Depth 10 -Compress) -cne $inputJson) { throw "Refused to save results recorded against other inputs or another package: $SaveFrom" }
    $failed = @($record['cases'] | Where-Object { $_['outcome'] -cne 'PASS' }).Count + @($record['guards']).Count
    if ($failed -gt 0) { throw "Refused to save results with $failed failures: $SaveFrom" }
    Assert-DeclaredCoverage -ReportedNames @($record['cases'] | ForEach-Object { $_['name'] }) -RecordedGuards @() -Source $SaveFrom
    Write-AtomicText -Path ([IO.Path]::GetFullPath($RecordPath)) -Text (ConvertTo-RecordText -Inputs $record['inputs'] -Cases $record['cases'] -Guards @())
    "saved $($record['cases'].Count) passing cases, $(Get-CarriedCount $record) of them carried, in $RecordPath"
    exit 0
}

$OutputPath = [IO.Path]::GetFullPath($OutputPath)
$StatePath = [IO.Path]::GetFullPath($StatePath)
foreach ($folder in @((Split-Path -Parent $OutputPath), (Split-Path -Parent $StatePath))) { $null = New-Item -ItemType Directory -Force -Path $folder }
# Results an earlier run left must not outlive a run that fails, or -SaveFrom could save them.
if ([IO.File]::Exists($StatePath)) { [IO.File]::Delete($StatePath) }
$ranAt = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
$notes = [Collections.Generic.List[string]]::new()

# The release's own choice of cases: refused when it names a case the loaded files do not declare or a file the suite does not load, since a
# misspelt selection would otherwise run nothing while the reviewer believed it covered the change.
$selected = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
$declared = @(Get-DeclaredCases)
if (-not $Full) {
    if ($SelectionPath.Length -eq 0) { throw 'Give -SelectionPath with the release record''s changed_cases and suite_selection, or -Full.' }
    $selection = [IO.File]::ReadAllText([IO.Path]::GetFullPath($SelectionPath)) | ConvertFrom-Json -AsHashtable -Depth 10
    if ($selection -isnot [Collections.IDictionary] -or $selection['changed_cases'] -isnot [array] -or $selection['suite_selection'] -isnot [array]) { throw "The selection file does not hold changed_cases and suite_selection lists: $SelectionPath" }
    $loaded = @(Get-LoadedTestNames)
    foreach ($entry in $selection['suite_selection']) {
        if ($entry -isnot [Collections.IDictionary] -or $entry['reason'] -isnot [string] -or $entry['reason'].Length -eq 0) { throw 'A suite_selection entry gives no reason.' }
        if ($entry['case'] -is [string] -and -not $entry.Contains('file')) {
            if ($entry['case'] -cnotin $declared) { throw "The suite_selection names a case the loaded test files do not declare: $($entry['case'])" }
            if (-not $selected.Contains($entry['case'])) { $selected[$entry['case']] = "selected: $($entry['reason'])" }
        }
        elseif ($entry['file'] -is [string] -and -not $entry.Contains('case')) {
            if ($entry['file'] -cnotin $loaded) { throw "The suite_selection names a test file the suite does not load: $($entry['file'])" }
            foreach ($name in @(Get-CaseNames $entry['file'])) { if (-not $selected.Contains($name)) { $selected[$name] = "selected with $($entry['file']): $($entry['reason'])" } }
        }
        else { throw 'A suite_selection entry names neither one case nor one file.' }
    }
    # A changed case can name a guard failure, which no case filter selects; Compare-BaselineFailures.ps1 still reads it.
    foreach ($name in $selection['changed_cases']) {
        if ($name -cin $declared) { if (-not $selected.Contains($name)) { $selected[$name] = 'the release changed it' } }
        else { $notes.Add("NOTE not run as a changed case: no loaded test file declares $name") }
    }
}

$start = $null
$reason = $null
if ($Full) { $reason = 'requested' }
elseif ($StartFrom.Length -eq 0) { $reason = 'no earlier candidate results were named' }
else {
    $found = Read-StartRecord -Path ([IO.Path]::GetFullPath($StartFrom)) -Sha256 $StartSha256
    if ($null -eq $found.Record) { $reason = "the earlier candidate results at $StartFrom are not a start: $($found.Why)" }
    else {
        $start = $found.Record
        $plan = Get-CarryPlan -State $start -Inputs $inputs -IgnorePackage
        $reason = $plan.Reason
    }
}

$cases = [Collections.Generic.List[hashtable]]::new()
if ($null -ne $reason) {
    $run = Invoke-SuiteRun -PackagePath $CandidatePath -OutputPath $OutputPath -CaseFilter '' -FileFilter '' -RanAt $ranAt
    foreach ($case in $run.cases) { $cases.Add($case) }
    $guards = @($run.guards)
    $notes.Add("NOTE full run at ${ranAt}: $reason; nothing carried")
}
else {
    foreach ($file in $plan.ChangedFiles) { foreach ($name in @(Get-CaseNames $file)) { if (-not $selected.Contains($name)) { $selected[$name] = "$file changed inside its cases" } } }
    foreach ($name in @(Get-LiveCases)) { if (-not $selected.Contains($name)) { $selected[$name] = 'it reads live machine state' } }
    # The rotation: the cases nothing else selects, stalest first, a case the start lacks counting as stalest, ties broken by ordinal name.
    $lastRun = [Collections.Hashtable]::new([StringComparer]::Ordinal)
    foreach ($case in $start['cases']) { $lastRun[$case['name']] = $case['ranAt'] }
    $pool = [Collections.Generic.List[string]]::new()
    foreach ($name in $declared) { if (-not $selected.Contains($name)) { $pool.Add($name) } }
    $pool.Sort([Comparison[string]] {
            param($left, $right)
            $byTime = [string]::CompareOrdinal([string]$lastRun[$left], [string]$lastRun[$right])
            if ($byTime -ne 0) { return $byTime }
            return [string]::CompareOrdinal($left, $right)
        })
    $sampleSize = [Math]::Min([int][Math]::Ceiling($declared.Count * $sampleShare), $pool.Count)
    foreach ($name in @($pool | Select-Object -First $sampleSize)) {
        $selected[$name] = $(if ($lastRun.ContainsKey($name)) { "rotation: last ran on candidate bytes at $($lastRun[$name])" } else { 'rotation: no recorded run' })
    }

    $names = @($selected.Keys)
    $run = Invoke-SuiteRun -PackagePath $CandidatePath -OutputPath $OutputPath -CaseFilter (Get-CaseFilter $names) -FileFilter '' -RanAt $ranAt
    foreach ($name in $names) { if (@($run.cases | Where-Object { $_.name -ceq $name }).Count -ne 1) { throw "A selected case did not run exactly once: $name" } }
    # As in the baseline runner, a changed file's earlier results are all dropped, so a case it no longer declares is not carried.
    foreach ($case in $start['cases']) { if (-not $selected.Contains($case['name']) -and $case['file'] -cnotin $plan.ChangedFiles) { $cases.Add($case) } }
    foreach ($case in $run.cases) { $cases.Add($case) }
    $guards = @($run.guards)
    $notes.Add("NOTE started from ${StartFrom}: $($names.Count) cases ran at $ranAt, $($cases.Count - $run.cases.Count) carried")
    foreach ($name in $names) { $notes.Add("NOTE ran: $($selected[$name]): $name") }
    $carried = @($cases | Where-Object { -not $selected.Contains($_['name']) })
    foreach ($group in @($carried | Group-Object { $_['file'] } -CaseSensitive | Sort-Object Name)) {
        $times = @($group.Group | ForEach-Object { $_['ranAt'] } | Sort-Object -Unique)
        $notes.Add("NOTE carried: $($group.Count) cases of $($group.Name), last run at $($times -join ', ')")
    }
}

Assert-DeclaredCoverage -ReportedNames @($cases | ForEach-Object { $_['name'] }) -RecordedGuards @($guards) -Source "$StatePath; rerun with -Full"
$duplicates = @(Get-DuplicateCaseNames $cases.ToArray())
if ($duplicates.Count -gt 0) { throw "A case name is reported twice: $($duplicates -join ', '). Rename one; nothing was written." }

$output = Format-SuiteOutput -Notes $notes.ToArray() -Cases $cases.ToArray() -Guards @($guards)
Write-AtomicText -Path $OutputPath -Text $output.Text
if ($output.Failed -gt 0) {
    "$($output.Failed) failed, $($output.Passed) passed; see $OutputPath"
    exit 1
}
Write-AtomicText -Path $StatePath -Text (ConvertTo-RecordText -Inputs $inputs -Cases $cases.ToArray() -Guards @($guards))
"ALL TESTS PASSED ($($output.Passed)); see $OutputPath"
exit 0
