# Runs every case of the release suite against one package, for the release's candidate or, with -ExpectFailures, for its baseline.
#
# A rerun for the same release adopts each case that already passed and runs the rest, but only when the package has the same bytes and the
# code that Get-SuiteInputs covers is unchanged; after any difference every case runs. A case that failed or did not finish always reruns,
# and so does a case marked live-input, because the inputs do not cover what it reads. The state file holds the results in the format that
# Suite-Results.ps1 describes. It is written before the suite starts too, so that a rerun can adopt the passes an interrupted run reported.
[CmdletBinding(DefaultParameterSetName = 'Run')]
param(
    [Parameter(Mandatory)][string]$PackagePath,
    # The suite output, with the adopted results and those of this run merged.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$OutputPath,
    # This release's results for the package, which a rerun reads and replaces.
    [Parameter(Mandatory, ParameterSetName = 'Run')][string]$StatePath,
    # Adopts nothing, for a change that the inputs do not show, such as an update of Git or PowerShell.
    [Parameter(ParameterSetName = 'Run')][switch]$Full,
    # A baseline fails the cases that the release changed, so its failures do not fail this script; Compare-BaselineFailures.ps1 judges them.
    [Parameter(ParameterSetName = 'Run')][switch]$ExpectFailures,
    # Prints the current inputs and runs nothing, so that a caller can tell whether they changed between two steps.
    [Parameter(Mandatory, ParameterSetName = 'Inputs')][switch]$InputsOnly,
    [string]$RepositoryPath = (Join-Path $PSScriptRoot '..'),
    [string]$RunnerPath = (Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1'),
    # The runner removes this only after confirming the console host is restored, so its presence after a run means the restoration failed. Only read here, never deleted.
    [string]$ConsoleRecordPath = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\test-runs\console-delegation-restore.json')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Suite-Results.ps1')
# The runner starts the suite in the runner's own folder, so every path is made absolute before anything reads or passes it on.
$PackagePath = [IO.Path]::GetFullPath($PackagePath)
$RepositoryPath = [IO.Path]::GetFullPath($RepositoryPath)
$TestsPath = Join-Path $RepositoryPath 'tests'
$RunnerPath = [IO.Path]::GetFullPath($RunnerPath)
$ConsoleRecordPath = [IO.Path]::GetFullPath($ConsoleRecordPath)
$inputs = Get-SuiteInputs
if ($InputsOnly) {
    $inputs | ConvertTo-Json -Compress
    exit 0
}

$OutputPath = [IO.Path]::GetFullPath($OutputPath)
$StatePath = [IO.Path]::GetFullPath($StatePath)
foreach ($folder in @((Split-Path -Parent $OutputPath), (Split-Path -Parent $StatePath))) { $null = New-Item -ItemType Directory -Force -Path $folder }
$partialPath = "$OutputPath.partial"
Assert-NoLiveRun -PartialPath $partialPath
$ranAt = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
$declared = @(Get-DeclaredCases)

$state = Read-SuiteState -Path $StatePath
$adopted = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
$reason = 'no earlier passes to adopt'
if ($Full) { $reason = 'requested' }
elseif ($null -ne $state -and -not (Test-SameInputs $state['inputs'] $inputs)) { $reason = 'the package or the code changed' }
elseif ($null -ne $state) {
    $earlier = @($state['cases']) + @(Read-InterruptedCases -Running $state['running'] -PartialPath $partialPath)
    foreach ($case in $declared | Where-Object { -not $_.live }) {
        $passes = @($earlier | Where-Object { $_['name'] -ceq $case.name -and $_['file'] -ceq $case.file -and $_['outcome'] -ceq 'PASS' })
        if ($passes.Count -gt 0) { $adopted[$case.name] = $passes[0] }
    }
}

$toRun = @($declared | Where-Object { -not $adopted.Contains($_.name) } | ForEach-Object { $_.name })
# Without a filter when nothing is adopted, so that the harness itself reports a run of the whole suite.
$filter = $(if ($adopted.Count -gt 0) { Get-CaseFilter $toRun } else { '' })
$results = [Collections.Generic.List[hashtable]]::new()
if ($toRun.Count -gt 0) {
    # The earlier outputs go first: a crash before the state is written then loses passes, and never ties them to other inputs. A suite
    # output that exists therefore always belongs to the latest run, which finished.
    foreach ($path in @($partialPath, $OutputPath)) { [IO.File]::Delete($path) }
    Write-SuiteState -Path $StatePath -Inputs $inputs -Cases @($adopted.Values) -Running @{ ranAt = $ranAt; filtered = $filter.Length -gt 0 }
    $failure = $null
    try { foreach ($case in Invoke-SuiteRun -PartialPath $partialPath -CaseFilter $filter -RanAt $ranAt) { $results.Add($case) } }
    catch { $failure = $_ }
    # Checked after a failed run too, because a rerun could otherwise adopt what ran against the changed inputs once the change is undone.
    if (-not (Test-SameInputs $inputs (Get-SuiteInputs))) {
        foreach ($path in @($StatePath, $partialPath)) { [IO.File]::Delete($path) }
        throw 'The package or the code changed while the suite ran, so its results are discarded.'
    }
    if ($null -ne $failure) { throw $failure }
}

$reported = @($results | ForEach-Object { $_.name })
$missing = @($toRun | Where-Object { $_ -cnotin $reported })
$unknown = @($reported | Where-Object { $_ -cnotin $toRun })
if ($missing.Count -gt 0 -or $unknown.Count -gt 0) { throw "The run does not cover the cases it had to run ($($missing.Count) missing, $($unknown.Count) unknown): $(($missing + $unknown) -join '; ')" }
$merged = @(foreach ($case in $declared) {
        if ($adopted.Contains($case.name)) { $adopted[$case.name] }
        else { $results | Where-Object { $_.name -ceq $case.name } }
    })

$notes = @(
    if ($adopted.Count -eq 0) { "NOTE full run at ${ranAt}: $reason" }
    else {
        "NOTE rerun at ${ranAt}: $($toRun.Count) cases ran and $($adopted.Count) earlier passes were adopted, because the package and the code are unchanged"
        foreach ($case in $adopted.Values) { "NOTE adopted from the run at $($case['ranAt']): $($case['name'])" }
    }
)
$output = Format-SuiteOutput -Notes $notes -Cases $merged
# The output goes first: a crash before the state is written leaves the state of an unfinished run, whose passes the next run adopts.
Write-AtomicText -Path $OutputPath -Text $output.Text
Write-SuiteState -Path $StatePath -Inputs $inputs -Cases $merged -Running $null
[IO.File]::Delete($partialPath)
$notes[0]
"$($output.Summary); see $OutputPath"
exit $(if ($output.Failed -gt 0 -and -not $ExpectFailures) { 1 } else { 0 })
