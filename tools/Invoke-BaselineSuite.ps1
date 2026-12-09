# Runs the release suite against a frozen baseline package and keeps each case's result, so that a rerun runs only what an input changed.
# The result file, which -StatePath names and which -RecordFrom writes to -RecordPath, has the format that Suite-Results.ps1 describes.
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    # The package under test: the previous release's package bytes.
    [Parameter(Mandatory)][string]$BaselinePath,
    # The results of earlier baseline runs of this release, in the format above.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$StatePath,
    # The suite output of the baseline, with the carried and rerun results merged.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$OutputPath,
    # A predecessor's candidate-results.json. It is read only when -StatePath holds no usable results for these baseline bytes, and it is a
    # start only when it records the same baseline hash, no guard failure and a pass for every case, a case it carried from an earlier
    # candidate's run counting as a pass.
    [Parameter(ParameterSetName = 'Run')][string]$StartFrom = '',
    [Parameter(ParameterSetName = 'Run')][switch]$Full,
    [string]$TestsPath = (Join-Path $PSScriptRoot '..\tests'),
    [string]$RunnerPath = (Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1'),
    # The runner removes this only after confirming the console host is restored, so its presence after a run means the restoration failed. Only read here, never deleted.
    [string]$ConsoleRecordPath = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\test-runs\console-delegation-restore.json'),
    # With -RecordFrom, nothing runs: the finished full suite output named here, of the copy named by -BaselinePath, is saved as -RecordPath.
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
. (Join-Path $PSScriptRoot 'Suite-Results.ps1')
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

$inputs = Get-SuiteInputs -PackagePath $BaselinePath
$ranAt = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')

if ($PSCmdlet.ParameterSetName -ceq 'Inputs') {
    $inputs | ConvertTo-Json -Depth 10 -Compress
    exit 0
}

if ($PSCmdlet.ParameterSetName -ceq 'Record') {
    if ($ExpectedInputsSha256.Length -gt 0) {
        $inputJson = $inputs | ConvertTo-Json -Depth 10 -Compress
        if ((Get-Sha256 ($script:Utf8.GetBytes($inputJson))) -cne $ExpectedInputsSha256) { throw 'The suite inputs changed before the results could be saved.' }
    }
    # The legacy default wrote the record beside the script, which here is the repository's tools folder.
    if (-not $ValidateOnly -and $RecordPath.Length -eq 0) { throw 'Give -RecordPath, or -ValidateOnly to write nothing.' }
    $lines = @([IO.File]::ReadAllLines($RecordFrom))
    # The suite names each case as it starts only when a filter is set.
    if (@($lines | Where-Object { $_.StartsWith('RUN ', [StringComparison]::Ordinal) }).Count -gt 0) { throw "Refused to record a filtered run: $RecordFrom" }
    $run = ConvertFrom-SuiteOutput -Lines $lines -RanAt $ranAt -RanOn $inputs.baseline -Source $RecordFrom
    $failed = @($run.cases | Where-Object { $_.outcome -cne 'PASS' }).Count + @($run.guards).Count
    if ($failed -gt 0) { throw "Refused to record a run with $failed failures: $RecordFrom" }
    Assert-DeclaredCoverage -ReportedNames @($run.cases | ForEach-Object { $_.name }) -RecordedGuards @() -Source $RecordFrom
    if ($ValidateOnly) {
        "validated $($run.cases.Count) passing cases in $RecordFrom"
        exit 0
    }
    Write-AtomicText -Path $RecordPath -Text (ConvertTo-RecordText -Inputs $inputs -Cases $run.cases.ToArray() -Guards @())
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

$plan = $null
$reason = $null
if ($Full) { $reason = 'requested' }
elseif ($null -eq $state) { $reason = 'no usable earlier results' }
else {
    $plan = Get-CarryPlan -State $state -Inputs $inputs
    $reason = $plan.Reason
}

$notes = [Collections.Generic.List[string]]::new()
if ($null -ne $startRefused) { $notes.Add($startRefused) }
$cases = [Collections.Generic.List[hashtable]]::new()
$guards = @()
if ($null -ne $reason) {
    $run = Invoke-SuiteRun -PackagePath $BaselinePath -OutputPath $OutputPath -CaseFilter '' -FileFilter '' -RanAt $ranAt
    foreach ($case in $run.cases) { $cases.Add($case) }
    $guards = @($run.guards)
    $notes.Add("NOTE full run at ${ranAt}: $reason; nothing carried")
}
else {
    if ($null -ne $startedFrom) {
        $carriedThere = Get-CarriedCount $state
        $notes.Add("NOTE started from ${startedFrom}: the recorded post-review run of these same bytes, which carried $carriedThere of its cases from earlier candidates' runs")
    }
    foreach ($case in @($state['cases'])) { $cases.Add($case) }
    $guards = @($state['guards'])
    foreach ($file in $plan.GuardedFiles) { $notes.Add("NOTE carried: $file changed inside its cases, but its guard stops it before any case runs against this baseline") }
    $rerunNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

    if ($plan.ChangedFiles.Count -gt 0) {
        $run = Invoke-SuiteRun -PackagePath $BaselinePath -OutputPath $OutputPath -CaseFilter '' -FileFilter ($plan.ChangedFiles -join ';') -RanAt $ranAt
        foreach ($file in $plan.ChangedFiles) {
            if (@($run.cases | Where-Object { $_.file -ceq $file }).Count -eq 0) { throw "The rerun of $file ran none of its cases." }
            $notes.Add("NOTE rerun at ${ranAt}: $file changed inside its cases")
        }
        foreach ($case in @($cases | Where-Object { $_.file -cin $plan.ChangedFiles })) { [void]$cases.Remove($case) }
        foreach ($case in $run.cases) { $cases.Add($case); [void]$rerunNames.Add($case.name) }
    }

    # Ordinal like every other name comparison here, so two names differing only in case stay two entries.
    $singleCases = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in @(Get-LiveCases | Where-Object { $name = $_; @($cases | Where-Object { $_['name'] -ceq $name }).Count -gt 0 })) { $singleCases[$name] = 'it reads live machine state' }
    # A failure can come from a timeout or another transient condition of this machine, and carrying it would hold the comparison on it until a full run.
    foreach ($case in @($cases | Where-Object { $_['outcome'] -ceq 'FAIL' })) { if (-not $singleCases.Contains($case['name'])) { $singleCases[$case['name']] = 'it failed when last run' } }
    $names = @($singleCases.Keys | Where-Object { -not $rerunNames.Contains($_) })
    if ($names.Count -gt 0) {
        $run = Invoke-SuiteRun -PackagePath $BaselinePath -OutputPath $OutputPath -CaseFilter (Get-CaseFilter $names) -FileFilter '' -RanAt $ranAt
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
    if ($rerunNames.Count -eq 0 -and $plan.GuardedFiles.Count -eq 0) { $notes.Add("NOTE checked at ${ranAt}: no input changed; every result carried") }
}

# Checked on the merged results, before anything is written, so that a run or record missing a case cannot pass for a complete one.
Assert-DeclaredCoverage -ReportedNames @($cases | ForEach-Object { $_['name'] }) -RecordedGuards @($guards) -Source "$StatePath; rerun with -Full"
# A record naming a case twice would be refused when next read, and a candidate record could then repeat the same merge.
$duplicates = @(Get-DuplicateCaseNames $cases.ToArray())
if ($duplicates.Count -gt 0) { throw "A case name is reported twice: $($duplicates -join ', '). Rename one; nothing was written." }

$output = Format-SuiteOutput -Notes $notes.ToArray() -Cases $cases.ToArray() -Guards @($guards)
# The output goes first: a crash before the state is written leaves the earlier state, and the next run redoes this one.
Write-AtomicText -Path $OutputPath -Text $output.Text
Write-AtomicText -Path $StatePath -Text (ConvertTo-RecordText -Inputs $inputs -Cases $cases.ToArray() -Guards @($guards))
$notes
"$($output.Failed) failed, $($output.Passed) passed (expected failures are judged by Compare-BaselineFailures.ps1)"
exit 0
