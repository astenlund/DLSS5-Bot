param(
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$UpdaterPath = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'),
    [string]$Filter = '',
    [string]$TestFile = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Runs the release suite against a package on the off-screen runner: every case, or only those -Filter (a regular expression over case names)
# and -TestFile (semicolon-separated test file names) select, a case matching both when both are given. Only a finished run that selected
# something replaces the output; an interrupted run stays in the .partial file beside it. The summary of a passing run with a filter says that
# the run was partial.
. (Join-Path $PSScriptRoot 'Suite-Results.ps1')
$TestsPath = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\tests'))
if ($TestFile.Length -gt 0) {
    # A name the suite does not load would select nothing from that file while the other names still ran and passed.
    $loaded = @(Get-LoadedTestNames)
    foreach ($name in @($TestFile.Split(';', [StringSplitOptions]::RemoveEmptyEntries))) {
        if ($name -cnotin $loaded) { throw "The suite does not load a test file named $name." }
    }
}
$OutputPath = [IO.Path]::GetFullPath($OutputPath)
$null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputPath)
$partial = "$OutputPath.partial"
if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
$env:PLURI_BOT_TEST_CASE_FILTER = $Filter
$env:PLURI_BOT_TEST_FILE_FILTER = $TestFile
& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Invoke-SuiteOffscreen.ps1') -UpdaterPath ([IO.Path]::GetFullPath($UpdaterPath)) -OutputPath $partial
$code = $LASTEXITCODE
$summaries = @(if ([IO.File]::Exists($partial)) { [IO.File]::ReadAllLines($partial) | Where-Object { $_ -cmatch $script:SummaryPattern } })
if ($summaries.Count -ne 1) {
    "The run did not finish or selected nothing; see $partial"
    exit $(if ($code -ne 0) { $code } else { 1 })
}
[IO.File]::Move($partial, $OutputPath, $true)
$summaries[0]
exit $code
