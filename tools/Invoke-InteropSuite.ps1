param([Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$OutputPath, [string]$Package = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'), [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'DLSS5-ADDER\release-records'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The interop runner: runs tests/Test-DLSS5Interop.ps1 on the off-screen runner, with the release record's interop predecessor as the
# previous release's updater and the candidate as the package under test. The predecessor's bytes come from its release asset or the
# reassembly of its tagged commit and must match its published SHA-256 (tools/Get-ReleasePackage.ps1). A release with no interop predecessor,
# the first of the new line or a successor to releases that all failed, has an empty interop suite: the output says so and nothing runs.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$OutputPath = [IO.Path]::GetFullPath($OutputPath)
$null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputPath)
$predecessor = $record.interop_predecessor
if ($null -eq $predecessor) {
    [IO.File]::WriteAllText($OutputPath, "NOTE $Tag has no interop predecessor, so its interop suite is empty`r`nALL TESTS PASSED (0)`r`n", [Text.UTF8Encoding]::new($false))
    "$Tag has no interop predecessor; its interop suite is empty"
    exit 0
}
$previous = Join-Path $RecordsRoot ($Tag + '\interop-' + $predecessor.tag + '.cmd')
if (-not (Test-Path -LiteralPath $previous -PathType Leaf)) {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Get-ReleasePackage.ps1') -Tag $predecessor.tag -Sha256 $predecessor.sha256 -Output $previous
    if ($LASTEXITCODE -ne 0) { throw "The interop predecessor $($predecessor.tag) could not be obtained." }
}
elseif ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($previous))) -cne $predecessor.sha256) { throw "$previous is not the published $($predecessor.tag)." }
$prior = [Environment]::GetEnvironmentVariable('DLSS5_INTEROP_PREVIOUS', 'Process')
try {
    [Environment]::SetEnvironmentVariable('DLSS5_INTEROP_PREVIOUS', $previous, 'Process')
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1') -UpdaterPath ([IO.Path]::GetFullPath($Package)) -OutputPath $OutputPath -Suite (Join-Path $repository 'tests\Test-DLSS5Interop.ps1')
    $exitCode = $LASTEXITCODE
}
finally { [Environment]::SetEnvironmentVariable('DLSS5_INTEROP_PREVIOUS', $prior, 'Process') }
$summary = @(Get-Content -LiteralPath $OutputPath | Where-Object { $_ -cmatch '^(ALL TESTS PASSED \(\d+\)|\d+ FAILED, \d+ PASSED)$' })
if ($exitCode -ne 0 -or $summary.Count -ne 1 -or -not $summary[0].StartsWith('ALL TESTS PASSED', [StringComparison]::Ordinal)) { throw "The interop suite against $($predecessor.tag) did not pass; see $OutputPath." }
"interop suite against $($predecessor.tag): $($summary[0])"
