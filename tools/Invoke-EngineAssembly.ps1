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
# cmd /s /c strips only the outer pair of quotes, so each path keeps its own quotes and may hold spaces; a Windows path holds no quote.
$quoted = { param($Path) '"' + [IO.Path]::GetFullPath($Path) + '"' }
$info = [Diagnostics.ProcessStartInfo]::new('cmd.exe', ('/d /s /c "' + (& $quoted $Engine) + ' --internal-assemble ' + (& $quoted $Mission) + ' ' + $Kind + ' ' + (& $quoted $Output) + '"'))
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
