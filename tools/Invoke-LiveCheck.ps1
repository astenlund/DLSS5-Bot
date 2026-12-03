param(
    [Parameter(Mandatory)][string]$Tag,
    [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\release-records'),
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
    if (-not $process.WaitForExit(300000)) { $process.Kill($true); throw "The live check of $Tag did not finish within five minutes: run it again later. Leave live_check unset while the check is pending." }
    $process.WaitForExit()
    $exitCode = $process.ExitCode
}
finally { $process.Dispose() }
$lines = @($stdout.Result -split "`r?`n" | Where-Object { $_.StartsWith('{', [StringComparison]::Ordinal) })
$folder = Join-Path $RecordsRoot $Tag
$null = New-Item -ItemType Directory -Force -Path $folder
[IO.File]::WriteAllText((Join-Path $folder 'live-check.txt'), $stdout.Result + $stderr.Result, [Text.UTF8Encoding]::new($false))
if ($lines.Count -ne 1) { throw "The live check of $Tag exited $exitCode and printed $($lines.Count) report lines: run it again later. Leave live_check unset while the check is pending. $($stderr.Result.Trim())" }
try { $report = $lines[0] | ConvertFrom-Json -AsHashtable -DateKind String }
catch { throw "The live check of $Tag printed an unreadable report: run it again later. Leave live_check unset while the check is pending. $($_.Exception.Message)" }
$outcome = $report['outcome']
$category = $report['category']
$current = $exitCode -eq 0 -and $outcome -ceq 'current'
$passed = $current -and $report['tag'] -ceq $Tag -and $report['release_sha256'] -ceq $record.package_sha256
# The reader reports invalid package content or release metadata as parse. It can report an interrupted download as disk,
# so the script keeps refusals outside parse pending.
# The launcher can fail after the engine prints its report, so require the exit code to agree with the report.
$failed = ($current -and -not $passed) -or ($exitCode -eq 1 -and ($outcome -ceq 'other-release' -or ($outcome -ceq 'refused' -and $category -ceq 'parse')))
"live check $(if ($passed) { 'pass' } elseif ($failed) { 'fail' } else { 'retry' }): $($lines[0])"
if ($failed) { throw "The live check of $Tag failed: stop the release; the installed copy stays, and a later release supersedes this one." }
if (-not $passed) {
    $reason = if ($exitCode -eq 1 -and $outcome -ceq 'refused' -and $category) { $category } else { "exit $exitCode" }
    throw "The live check of $Tag could not complete ($reason): run it again later. Leave live_check unset while the check is pending."
}
