param([Parameter(Mandatory)][string]$Tag, [string]$Package = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'), [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\release-records'), [switch]$Full)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The release procedure's full checks run once, on the bytes the review cleared. Their steps, in order, are the candidate suite (the
# targeted set that Invoke-CandidateSuite.ps1 runs, merged with the results it carries from the baseline release's candidate-results.json,
# or every case with -Full or without a usable start) and its coverage, the interop suite against the release record's interop predecessor,
# the baseline package (the baseline release's package, which Get-ReleasePackage.ps1 obtains unless an earlier step placed it, checked
# against the release record's SHA-256), the host launch evidence (the launch function comparison, or the candidate's own probe records
# when the launch functions changed), the baseline refresh, the check that only the record's changed cases fail against the baseline, and at
# the end the checks that the candidate is unchanged and that the suite inputs are still those read before the suite ran. A failure here
# reopens review, since its fix changes the bytes. When every check passes and the suite inputs still match those read before the suite
# ran, the merged results are saved as candidate-results.json for the next release to start from; a save that fails is reported, and the
# checks still pass. A step that runs its tool through Invoke-Dlss5ChildScript names the tool's own error when the tool fails, since a tool
# that stops early writes no output file to point at. Every output goes to the release's folder under the LocalAppData release-records
# folder, outside the repository.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
if ([string](Get-Dlss5RecordField $record.outcomes 'review') -cne 'pass') { throw "The release record of $Tag records no passing review, so the full checks do not run." }
if ($record.baseline.source -cne 'release') { throw "The baseline of $Tag is not a release, so the full checks do not run; only v1-1 took the legacy fixture." }
# An empty selection is a statement the reviewer saw, so a record without the field is refused rather than read as one.
if (-not $Full -and $null -eq $record.PSObject.Properties['suite_selection']) { throw "The release record of $Tag has no suite_selection, so the targeted candidate suite cannot run; record the selection, or give -Full." }
$Package = [IO.Path]::GetFullPath($Package)
$hash = { [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Package))) }
if ((& $hash) -cne $record.package_sha256) { throw "The package $(& $hash) is not the reviewed candidate $($record.package_sha256)." }
$folder = Join-Path $RecordsRoot $Tag
$null = New-Item -ItemType Directory -Force -Path $folder
# A filter left in the environment would narrow every suite run below.
foreach ($name in @('PLURI_BOT_TEST_CASE_FILTER', 'PLURI_BOT_TEST_FILE_FILTER')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
# The saved candidate results name the suite inputs as they are when saved, so those inputs must be the ones the suite ran against.
$inputsBefore = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1') -BaselinePath $Package -InputsOnly | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw 'The suite inputs could not be read, so the full checks do not run.' }
$failures = [Collections.Generic.List[string]]::new()
$step = {
    param([string]$Name, [scriptblock]$Action)
    try { & $Action; "PASS $Name" }
    catch { $failures.Add($Name); "FAIL ${Name}: $($_.Exception.Message)" }
}
$candidateOutput = Join-Path $folder 'suite-candidate.txt'
$candidateRun = Join-Path $folder 'candidate-run.json'
& $step 'the candidate suite and its coverage' {
    $arguments = @('-CandidatePath', $Package, '-OutputPath', $candidateOutput, '-StatePath', $candidateRun)
    if ($Full) { $arguments += '-Full' }
    else {
        $selection = Join-Path $folder 'suite-selection.json'
        [IO.File]::WriteAllText($selection, ([ordered]@{ changed_cases = @($record.changed_cases); suite_selection = @($record.suite_selection) } | ConvertTo-Json -Depth 10), [Text.UTF8Encoding]::new($false))
        $arguments += @('-SelectionPath', $selection, '-StartFrom', (Join-Path $RecordsRoot ($record.baseline.tag + '\candidate-results.json')), '-StartSha256', $record.baseline.sha256)
    }
    $null = Invoke-Dlss5ChildScript -Path (Join-Path $PSScriptRoot 'Invoke-CandidateSuite.ps1') -Arguments $arguments -Fallback "see $candidateOutput"
}
& $step 'the interop suite' {
    $interopOutput = Join-Path $folder 'suite-interop.txt'
    $arguments = @('-Tag', $Tag, '-Package', $Package, '-OutputPath', $interopOutput, '-RecordsRoot', $RecordsRoot)
    $null = Invoke-Dlss5ChildScript -Path (Join-Path $PSScriptRoot 'Invoke-InteropSuite.ps1') -Arguments $arguments -Fallback "see $interopOutput"
}
$baseline = Join-Path $folder 'baseline.cmd'
& $step 'the baseline package' {
    if (-not (Test-Path -LiteralPath $baseline -PathType Leaf)) {
        $arguments = @('-Tag', $record.baseline.tag, '-Sha256', $record.baseline.sha256, '-Output', $baseline)
        $null = Invoke-Dlss5ChildScript -Path (Join-Path $PSScriptRoot 'Get-ReleasePackage.ps1') -Arguments $arguments -Fallback "the baseline $($record.baseline.tag) could not be obtained"
    }
    elseif ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($baseline))) -cne $record.baseline.sha256) { throw "$baseline is not the published $($record.baseline.tag)" }
}
& $step 'the host launch evidence' {
    $evidence = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $Package -ProbeDirectory (Join-Path $RecordsRoot 'probes')
    $path = Join-Path $folder 'launch-evidence.txt'
    [IO.File]::WriteAllText($path, (($evidence.Lines -join "`r`n") + "`r`n"), [Text.UTF8Encoding]::new($false))
    if (-not $evidence.Passed) { throw "see $path" }
}
$baselineOutput = Join-Path $folder 'suite-baseline.txt'
& $step 'the baseline refresh' {
    $start = Join-Path $RecordsRoot ($record.baseline.tag + '\candidate-results.json')
    $arguments = @('-BaselinePath', $baseline, '-StatePath', (Join-Path $folder 'baseline-results.json'), '-OutputPath', $baselineOutput, '-StartFrom', $start)
    $null = Invoke-Dlss5ChildScript -Path (Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1') -Arguments $arguments -Fallback "see $baselineOutput"
}
& $step 'only the changed cases fail against the baseline' {
    $expected = Join-Path $folder 'changed-cases.txt'
    [IO.File]::WriteAllText($expected, (@($record.changed_cases) -join "`r`n") + "`r`n", [Text.UTF8Encoding]::new($false))
    $null = Invoke-Dlss5ChildScript -Path (Join-Path $PSScriptRoot 'Compare-BaselineFailures.ps1') -Arguments @('-OutputPath', $baselineOutput, '-ExpectedPath', $expected) -Fallback 'the comparison failed without a message'
}
& $step 'the candidate is unchanged' { if ((& $hash) -cne $record.package_sha256) { throw 'the package changed during the checks' } }
& $step 'the suite inputs are unchanged' {
    $inputsAfter = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1') -BaselinePath $Package -InputsOnly | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $inputsAfter -cne $inputsBefore) { throw 'a test file, helper, fixture or suite runner changed during the checks' }
}
if ($failures.Count -gt 0) { "$($failures.Count) FULL CHECKS FAILED; the fix reopens review"; exit 1 }
$inputsSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($inputsBefore)))
& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-CandidateSuite.ps1') -CandidatePath $Package -SaveFrom $candidateRun -RecordPath (Join-Path $folder 'candidate-results.json') -ExpectedInputsSha256 $inputsSha256
if ($LASTEXITCODE -ne 0) { 'NOTE the candidate results could not be saved, so the next release''s candidate and baseline suites are full runs' }
'ALL FULL CHECKS PASSED'
