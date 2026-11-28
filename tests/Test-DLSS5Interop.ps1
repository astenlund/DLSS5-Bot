param([Parameter(Mandatory=$true)][string]$UpdaterPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The interop suite: cross-version cases that run the previous release's updater, named by DLSS5_INTEROP_PREVIOUS, against the candidate
# named by -UpdaterPath, run through tools/Invoke-InteropSuite.ps1 on the off-screen runner. Each release from the second of the new line on
# adds the cases for its predecessor here, ported from the previous release's cases where they still apply. The first release of the new line
# has no predecessor, since no legacy copy updates to it, so its interop suite is empty and this file is not run for it. A run with a
# predecessor and no cases fails, so a release cannot pass with its cases forgotten.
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

# The cases for the current predecessor follow this line.

$total = $script:InteropPassed + $script:InteropFailures.Count
if ($total -eq 0) { 'FAIL the interop suite holds no case for its predecessor'; '1 FAILED, 0 PASSED'; exit 1 }
if ($script:InteropFailures.Count -gt 0) { "$($script:InteropFailures.Count) FAILED, $($script:InteropPassed) PASSED"; exit 1 }
"ALL TESTS PASSED ($($script:InteropPassed))"
