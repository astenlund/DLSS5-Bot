param(
    [Parameter(Mandatory)][string]$Tag,
    [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'DLSS5-ADDER\release-records'),
    # The release record to read instead of this repository's records/releases/<tag>.json, as the suite passes a fixture.
    [string]$RecordPath = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The release procedure's live check, after the install: runs the canonical copy's own --internal-live-check, which reads and verifies the
# latest DLSS5-Bot release through the reader every copy uses and writes nothing, and requires it to report the release current and to be
# the release this tag names. Its JSON line goes to the release's folder under the LocalAppData release-records folder.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = if ($RecordPath.Length -gt 0) { ConvertFrom-Dlss5ReleaseRecord -Text ([IO.File]::ReadAllText($RecordPath, [Text.UTF8Encoding]::new($false, $true))) -Tag $Tag } else { Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag }
$slot = Join-Path $env:LOCALAPPDATA ('Pluri-Bot\' + $script:Dlss5PackageName)
if (-not (Test-Path -LiteralPath $slot -PathType Leaf)) { throw "No canonical copy is installed at $slot." }
$info = [Diagnostics.ProcessStartInfo]::new('cmd.exe', '/d /s /c ""%PLURI_BOT_LIVE_CHECK_COPY%" --internal-live-check"')
$info.Environment['PLURI_BOT_LIVE_CHECK_COPY'] = $slot
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardInput = $true
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$process = [Diagnostics.Process]::Start($info)
try {
    $process.StandardInput.Close()
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit(300000)) { $process.Kill($true); throw 'The live check did not finish within five minutes.' }
    $process.WaitForExit()
    $exitCode = $process.ExitCode
}
finally { $process.Dispose() }
$lines = @($stdout.Result -split "`r?`n" | Where-Object { $_.StartsWith('{', [StringComparison]::Ordinal) })
$folder = Join-Path $RecordsRoot $Tag
$null = New-Item -ItemType Directory -Force -Path $folder
[IO.File]::WriteAllText((Join-Path $folder 'live-check.txt'), $stdout.Result + $stderr.Result, [Text.UTF8Encoding]::new($false))
if ($lines.Count -ne 1) { throw "The live check exited $exitCode without one report line: $($stderr.Result.Trim())" }
$report = $lines[0] | ConvertFrom-Json -DateKind String
$passed = $exitCode -eq 0 -and $report.outcome -ceq 'current' -and $report.tag -ceq $Tag -and $report.release_sha256 -ceq $record.package_sha256
"live check $(if ($passed) { 'pass' } else { 'fail' }): $($lines[0])"
if (-not $passed) { throw "The live check of $Tag failed: stop the release; the installed copy stays, and a later release supersedes this one." }
