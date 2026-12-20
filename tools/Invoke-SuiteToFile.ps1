param(
    [Parameter(Mandatory=$true)][string]$UpdaterPath,
    [Parameter(Mandatory=$true)][string]$OutputPath,
    [string]$Suite = (Join-Path $PSScriptRoot '..\tests\Test-DLSS5Adder.ps1')
)

# A prompt for input fails instead of waiting forever on the hidden desktop. When the output file cannot be opened,
# PowerShell does not start the suite and no program sets $LASTEXITCODE, so the wrapper exits 1 rather than 0: a suite
# that never ran must not read as a pass. Nobody sees this console, so the exit code is the only signal.
$global:LASTEXITCODE = $null
try { & pwsh -NoProfile -NonInteractive -File $Suite -UpdaterPath $UpdaterPath *> $OutputPath }
catch { exit 1 }
if ($null -eq $global:LASTEXITCODE) { exit 1 }
exit $LASTEXITCODE
