param(
    [Parameter(Mandatory)][string]$Engine,
    [Parameter(Mandatory)][string]$Mission,
    [Parameter(Mandatory)][string]$Kind,
    [Parameter(Mandatory)][string]$Output
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The engine matches the kind ordinally, so it is checked the same way here, before anything runs.
if ($Kind -cnotin @('release', 'dev', 'local')) { throw "The build kind must be release, dev or local, in lowercase: $Kind" }

# Runs the engine file's own assembly: engine.cmd --internal-assemble "mission folder" kind "output file". The engine writes the package
# in published form and confirms it with its strict identity check; this script only runs it, without a console window, and fails
# when it fails.
# cmd expands %NAME% in its command line, and a Windows path may hold a percent sign, so each path reaches cmd in an environment variable,
# whose value cmd expands once and does not expand again. cmd /s /c strips only the outer pair of quotes, so each reference keeps its own
# quotes, which protect spaces and the characters cmd treats as operators; a Windows path holds no quote.
$info = [Diagnostics.ProcessStartInfo]::new('cmd.exe', ('/d /s /c ""%PLURI_BOT_ASSEMBLE_ENGINE%" --internal-assemble "%PLURI_BOT_ASSEMBLE_MISSION%" ' + $Kind + ' "%PLURI_BOT_ASSEMBLE_OUTPUT%""'))
$info.Environment['PLURI_BOT_ASSEMBLE_ENGINE'] = [IO.Path]::GetFullPath($Engine)
$info.Environment['PLURI_BOT_ASSEMBLE_MISSION'] = [IO.Path]::GetFullPath($Mission)
$info.Environment['PLURI_BOT_ASSEMBLE_OUTPUT'] = [IO.Path]::GetFullPath($Output)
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
    if (-not $process.WaitForExit(300000)) { $process.Kill($true); throw 'The engine''s assembly did not finish within five minutes.' }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "The engine's assembly failed with exit code $($process.ExitCode): $($stderr.Result.Trim())" }
    $stdout.Result.Trim()
}
finally { $process.Dispose() }
