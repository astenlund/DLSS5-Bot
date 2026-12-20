param([Parameter(Mandatory=$true)][string]$UpdaterPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The interop suite: cross-version cases that run the previous release's updater, named by DLSS5_INTEROP_PREVIOUS, against the candidate
# named by -UpdaterPath, run through tools/Invoke-InteropSuite.ps1 on the off-screen runner. Each release after v1-1 adds the cases for its
# predecessor here, ported from the previous release's cases where they still apply. A run with no cases fails, so a release cannot pass
# with its cases forgotten.
$script:PreviousPath = [Environment]::GetEnvironmentVariable('DLSS5_INTEROP_PREVIOUS', 'Process')
if ([string]::IsNullOrEmpty($script:PreviousPath) -or -not (Test-Path -LiteralPath $script:PreviousPath -PathType Leaf)) { throw 'DLSS5_INTEROP_PREVIOUS names no previous release package.' }
$script:InteropFailures = [Collections.Generic.List[string]]::new()
$script:InteropPassed = 0

function Invoke-Dlss5InteropCase {
    param([Parameter(Mandatory=$true)][string]$Name, [Parameter(Mandatory=$true)][scriptblock]$Body)

    $timer = [Diagnostics.Stopwatch]::StartNew()
    try { & $Body; $script:InteropPassed++; "PASS $Name" }
    catch { $script:InteropFailures.Add($Name); "FAIL ${Name}: $($_.Exception.Message)" }
    "TIME $($timer.ElapsedMilliseconds) $Name"
}

function Invoke-Dlss5InteropUpdate {
    param([Parameter(Mandatory=$true)][string]$Scenario)

    # Runs the predecessor's updater on one copy in a child process with no console input, so a question it asks fails instead of waiting,
    # and returns its description of the copy after the update.
    $scratch = Join-Path ([IO.Path]::GetTempPath()) ('dlss5-interop-' + $Scenario + '-' + [Guid]::NewGuid().ToString('N'))
    try {
        $output = @($null | & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Update-DLSS5InteropCopy.ps1') -Previous $script:PreviousPath -Candidate $UpdaterPath -Scratch $scratch -Scenario $Scenario 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "The $Scenario update exited with code ${LASTEXITCODE}: $($output -join ' ')" }

        return ($output | Select-Object -Last 1 | Out-String) | ConvertFrom-Json
    }
    finally { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

function Assert-Dlss5InteropTrue {
    param([bool]$Condition, [string]$Message)

    if (-not $Condition) { throw $Message }
}

# The cases for the current predecessor follow this line. The predecessor is v1-1, whose engine version 1 decides how a copy takes the
# candidate: whole when this machine has recorded the copy's release, and otherwise engine-only, keeping the copy's mission, even when that
# mission equals the candidate's.

Invoke-Dlss5InteropCase 'interop the predecessor takes the candidate whole into a copy whose release this machine recorded' {
    $result = Invoke-Dlss5InteropUpdate -Scenario recorded
    Assert-Dlss5InteropTrue ($result.staging -ceq 'staged' -and $result.reexecute) "The update was not staged and applied: $($result | ConvertTo-Json -Compress)"
    Assert-Dlss5InteropTrue ($result.publishedSha256 -ceq $result.candidatePublishedSha256 -and -not $result.missionEdited) "The copy is not the candidate's published form: $($result | ConvertTo-Json -Compress)"
}

Invoke-Dlss5InteropCase 'interop the predecessor gives a copy without a recorded release only the candidate''s engine' {
    $result = Invoke-Dlss5InteropUpdate -Scenario stock
    Assert-Dlss5InteropTrue ($result.staging -ceq 'staged' -and $result.reexecute) "The update was not staged and applied: $($result | ConvertTo-Json -Compress)"
    Assert-Dlss5InteropTrue ($result.engineSha256 -ceq $result.candidateEngineSha256) "The copy did not take the candidate's engine: $($result | ConvertTo-Json -Compress)"
    # The kept mission equals the candidate's, so the published forms match too; the engine-only update shows in the state, which marks
    # the kept mission as edited where a whole-file take would not.
    Assert-Dlss5InteropTrue ($result.missionSha256 -ceq $result.previousMissionSha256 -and $result.missionEdited) "The update was not engine-only: $($result | ConvertTo-Json -Compress)"
}

Invoke-Dlss5InteropCase 'interop the predecessor keeps an edited mission and gives the copy the candidate''s engine' {
    $result = Invoke-Dlss5InteropUpdate -Scenario edited
    Assert-Dlss5InteropTrue ($result.staging -ceq 'staged' -and $result.reexecute) "The update was not staged and applied: $($result | ConvertTo-Json -Compress)"
    Assert-Dlss5InteropTrue ($result.engineSha256 -ceq $result.candidateEngineSha256) "The copy did not take the candidate's engine: $($result | ConvertTo-Json -Compress)"
    Assert-Dlss5InteropTrue ($result.keepsEdit -and $result.missionEdited -and $result.missionSha256 -cne $result.candidateMissionSha256) "The update did not keep the edited mission: $($result | ConvertTo-Json -Compress)"
}

$total = $script:InteropPassed + $script:InteropFailures.Count
if ($total -eq 0) { 'FAIL the interop suite holds no case for its predecessor'; '1 FAILED, 0 PASSED'; exit 1 }
if ($script:InteropFailures.Count -gt 0) { "$($script:InteropFailures.Count) FAILED, $($script:InteropPassed) PASSED"; exit 1 }
"ALL TESTS PASSED ($($script:InteropPassed))"
