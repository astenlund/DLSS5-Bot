param([Parameter(Mandatory)][string]$Tag, [string]$Package = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'), [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\release-records'), [switch]$Full)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The release procedure's full checks, on the bytes the review cleared. Their steps, in order, are the candidate suite, which runs every
# case, the interop suite against the release record's interop predecessor, the baseline package (the baseline release's package, which
# Get-ReleasePackage.ps1 obtains unless an earlier step placed it, checked against the release record's SHA-256), the host launch evidence
# (the launch function comparison, or the candidate's own probe records when the launch functions changed), the baseline suite, which runs
# every case too, the check that only the record's changed cases fail against the baseline, and at the end the checks that the candidate and
# the suite inputs are still those read before the suites ran. Both suites run through Invoke-FullSuite.ps1, which adopts what already
# passed for this release when the package and the code are unchanged: after a failure or an interruption that needs no change, a rerun of
# this script runs only the rest, and the baseline suite can adopt the passes of the run before review. -Full adopts nothing. A failure here
# that needs a fix reopens review, since the fix changes the bytes. A step that runs its tool through Invoke-Dlss5ChildScript names the
# tool's own error when the tool fails, since a tool that stops early writes no output file to point at. Every output goes to the release's
# folder under the LocalAppData release-records folder, outside the repository.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
if ([string](Get-Dlss5RecordField $record.outcomes 'review') -cne 'pass') { throw "The release record of $Tag records no passing review, so the full checks do not run." }
if ($record.baseline.source -cne 'release') { throw "The baseline of $Tag is not a release, so the full checks do not run; only v1-1 took the legacy fixture." }
$Package = [IO.Path]::GetFullPath($Package)
$hash = { [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Package))) }
if ((& $hash) -cne $record.package_sha256) { throw "The package $(& $hash) is not the reviewed candidate $($record.package_sha256)." }
$folder = Join-Path $RecordsRoot $Tag
$null = New-Item -ItemType Directory -Force -Path $folder
# A filter left in the environment would narrow every suite run below.
foreach ($name in @('PLURI_BOT_TEST_CASE_FILTER', 'PLURI_BOT_TEST_FILE_FILTER')) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
# Each suite run checks its own inputs; this comparison also covers the time between the two runs and the steps around them.
$fullSuite = Join-Path $PSScriptRoot 'Invoke-FullSuite.ps1'
$inputsBefore = (& pwsh -NoProfile -File $fullSuite -PackagePath $Package -InputsOnly | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw 'The suite inputs could not be read, so the full checks do not run.' }
$failures = [Collections.Generic.List[string]]::new()
$step = {
    param([string]$Name, [scriptblock]$Action)
    try { & $Action; "PASS $Name" }
    catch { $failures.Add($Name); "FAIL ${Name}: $($_.Exception.Message)" }
}
$candidateOutput = Join-Path $folder 'suite-candidate.txt'
& $step 'the candidate suite' {
    $arguments = @('-PackagePath', $Package, '-OutputPath', $candidateOutput, '-StatePath', (Join-Path $folder 'candidate-run.json'))
    if ($Full) { $arguments += '-Full' }
    $null = Invoke-Dlss5ChildScript -Path $fullSuite -Arguments $arguments -Fallback "see $candidateOutput"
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
& $step 'the baseline suite' {
    $arguments = @('-PackagePath', $baseline, '-OutputPath', $baselineOutput, '-StatePath', (Join-Path $folder 'baseline-run.json'), '-ExpectFailures')
    if ($Full) { $arguments += '-Full' }
    $null = Invoke-Dlss5ChildScript -Path $fullSuite -Arguments $arguments -Fallback "see $baselineOutput"
}
& $step 'only the changed cases fail against the baseline' {
    $expected = Join-Path $folder 'changed-cases.txt'
    [IO.File]::WriteAllText($expected, (@($record.changed_cases) -join "`r`n") + "`r`n", [Text.UTF8Encoding]::new($false))
    $null = Invoke-Dlss5ChildScript -Path (Join-Path $PSScriptRoot 'Compare-BaselineFailures.ps1') -Arguments @('-OutputPath', $baselineOutput, '-ExpectedPath', $expected) -Fallback 'the comparison failed without a message'
}
& $step 'the candidate is unchanged' { if ((& $hash) -cne $record.package_sha256) { throw 'the package changed during the checks' } }
& $step 'the suite inputs are unchanged' {
    $inputsAfter = (& pwsh -NoProfile -File $fullSuite -PackagePath $Package -InputsOnly | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $inputsAfter -cne $inputsBefore) { throw 'the package or the code changed during the checks' }
}
if ($failures.Count -gt 0) { "$($failures.Count) FULL CHECKS FAILED; a fix reopens review"; exit 1 }
'ALL FULL CHECKS PASSED'
