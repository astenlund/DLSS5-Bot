param(
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][string]$ExpectedPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Checks that every failure in a baseline suite output, which Invoke-BaselineSuite.ps1 writes, names a case on the expected-change list:
# the cases that the release adds or changes, and so the cases that may fail against the previous release's package. The list holds one
# case name per line, or a guard failure's text as it follows "FAIL " up to its ": ", exactly as the suite names it. Blank lines and lines
# that start with # are skipped. A listed case that does not fail is not reported, because a changed case can still pass against the baseline.
$lines = @([IO.File]::ReadAllLines($OutputPath))
$summary = @($lines | Where-Object { $_ -match '^(ALL TESTS PASSED \(\d+\)|\d+ FAILED, \d+ PASSED)$' })
if ($summary.Count -ne 1) { throw "The baseline output has no single final summary, so the run did not finish: $OutputPath" }
$listed = [Collections.Generic.List[string]]::new()
foreach ($line in [IO.File]::ReadAllLines($ExpectedPath)) {
    if ($line.Trim().Length -eq 0 -or $line.StartsWith('#', [StringComparison]::Ordinal)) { continue }
    $listed.Add($line)
}
$unlisted = [Collections.Generic.List[string]]::new()
foreach ($line in $lines) {
    if (-not $line.StartsWith('FAIL ', [StringComparison]::Ordinal)) { continue }
    # A listed name is matched against the whole prefix, so a case name that itself holds ": " still matches.
    if (@($listed | Where-Object { $line.StartsWith("FAIL ${_}: ", [StringComparison]::Ordinal) -or $line -ceq "FAIL $_" }).Count -gt 0) { continue }
    $cut = $line.IndexOf(': ', [StringComparison]::Ordinal)
    $unlisted.Add($(if ($cut -ge 0) { $line.Substring(5, $cut - 5) } else { $line.Substring(5) }))
}
if ($unlisted.Count -gt 0) {
    $unlisted | ForEach-Object { "UNLISTED $_" }
    exit 1
}
'every baseline failure is a listed case'
