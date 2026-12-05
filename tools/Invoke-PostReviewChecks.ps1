param([Parameter(Mandatory)][string]$Tag, [string]$Package = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'), [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\release-records'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The release procedure's full checks, run once on the bytes the review cleared: the full candidate suite and its coverage, the interop suite
# against the release record's interop predecessor, the host launch evidence (the launch function comparison, or the candidate's own probe
# records when the launch functions changed) and the baseline refresh with its comparison when the baseline is a release, and the
# candidate unchanged at the end. A failure here reopens review, since its fix changes the bytes. When every
# check passes, the candidate suite's per-case results are saved as candidate-results.json for the next release's baseline to start from.
# Every output goes to the release's folder under the LocalAppData release-records folder, outside the repository.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
if ([string](Get-Dlss5RecordField $record.outcomes 'review') -cne 'pass') { throw "The release record of $Tag records no passing review, so the full checks do not run." }
$Package = [IO.Path]::GetFullPath($Package)
$hash = { [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Package))) }
if ((& $hash) -cne $record.package_sha256) { throw "The package $(& $hash) is not the reviewed candidate $($record.package_sha256)." }
$folder = Join-Path $RecordsRoot $Tag
$null = New-Item -ItemType Directory -Force -Path $folder
# A filter left in the environment would turn the full run into a partial one.
foreach ($name in @('DLSS5_TEST_CASE_FILTER', 'DLSS5_TEST_FILE_FILTER')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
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
& $step 'the full candidate suite' {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-Suite.ps1') -UpdaterPath $Package -OutputPath $candidateOutput | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "see $candidateOutput" }
}
& $step 'the candidate suite covers every declared case' {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1') -BaselinePath $Package -RecordFrom $candidateOutput -ValidateOnly | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'the candidate output is not a complete, passing full run' }
}
& $step 'the interop suite' {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-InteropSuite.ps1') -Tag $Tag -Package $Package -OutputPath (Join-Path $folder 'suite-interop.txt') -RecordsRoot $RecordsRoot | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "see $(Join-Path $folder 'suite-interop.txt')" }
}
if ($record.baseline.source -ceq 'release') {
    $baseline = Join-Path $folder 'baseline.cmd'
    & $step 'the baseline package' {
        if (-not (Test-Path -LiteralPath $baseline -PathType Leaf)) {
            & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Get-ReleasePackage.ps1') -Tag $record.baseline.tag -Sha256 $record.baseline.sha256 -Output $baseline | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "the baseline $($record.baseline.tag) could not be obtained" }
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
        & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1') -BaselinePath $baseline -StatePath (Join-Path $folder 'baseline-results.json') -OutputPath $baselineOutput -StartFrom $start | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "see $baselineOutput" }
    }
    & $step 'only the changed cases fail against the baseline' {
        $expected = Join-Path $folder 'changed-cases.txt'
        [IO.File]::WriteAllText($expected, (@($record.changed_cases) -join "`r`n") + "`r`n", [Text.UTF8Encoding]::new($false))
        $text = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Compare-BaselineFailures.ps1') -OutputPath $baselineOutput -ExpectedPath $expected 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0) { throw $text.Trim() }
    }
}
else {
    # The first release of the new line, and a successor to releases that all failed, take the legacy fixture as their baseline. Every case of
    # the new line's suite reads the new package format, which the legacy fixture lacks, so a baseline run would fail every case and tell
    # nothing; the launch functions changed with the renamed variables, so the live host probes run again before review instead of being
    # carried forward. The author judges those runs, as no comparison exists here for the probe records to stand in for.
    'NOTE the baseline is the legacy fixture: no baseline run, baseline comparison or launch function comparison; the live host probes must run again before review'
}
& $step 'the candidate is unchanged' { if ((& $hash) -cne $record.package_sha256) { throw 'the package changed during the checks' } }
& $step 'the suite inputs are unchanged' {
    $inputsAfter = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1') -BaselinePath $Package -InputsOnly | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $inputsAfter -cne $inputsBefore) { throw 'a test file, helper, fixture or suite runner changed during the checks' }
}
if ($failures.Count -gt 0) { "$($failures.Count) FULL CHECKS FAILED; the fix reopens review"; exit 1 }
$inputsSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($inputsBefore)))
& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-BaselineSuite.ps1') -BaselinePath $Package -RecordFrom $candidateOutput -RecordPath (Join-Path $folder 'candidate-results.json') -ExpectedInputsSha256 $inputsSha256
if ($LASTEXITCODE -ne 0) { 'NOTE the candidate results could not be saved, so the next release''s baseline is a full run' }
'ALL FULL CHECKS PASSED'
