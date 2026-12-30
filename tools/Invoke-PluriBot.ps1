#requires -Version 7.5
param([string]$Tool)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Runs one of Pluri-Bot's shared tools on this repository, for example:
#   pwsh -NoProfile -File tools/Invoke-PluriBot.ps1 Build-MissionPackage
#   pwsh -NoProfile -File tools/Invoke-PluriBot.ps1 Invoke-PrivacySweep -Range origin/main..HEAD
# The tools come from the Pluri-Bot commit that .github/workflows/release.yml names, so this computer and GitHub use the same version. The
# first use of a commit fetches it into .tmp/, which Git must ignore, and later uses need no network. The arguments after the tool's name
# go to the tool, together with this repository as -Root. This file is a copy of tools/mission-template/Invoke-PluriBot.ps1 in Pluri-Bot.
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$workflow = Join-Path $root '.github\workflows\release.yml'
$call = [regex]::Matches([IO.File]::ReadAllText($workflow), '(?m)^\s*uses:\s*(?<quote>[''"]?)(?<repository>[A-Za-z0-9-]+/[A-Za-z0-9._-]+)/[.]github/workflows/mission-release[.]yml@(?<commit>[0-9a-f]{40})\k<quote>\s*(?:#.*)?$')
if ($call.Count -ne 1) { throw "$workflow does not call Pluri-Bot's workflow mission-release.yml once, at a full commit hash." }
$commit = $call[0].Groups['commit'].Value
# Short names, because Git for Windows refuses long paths by default.
$pluriBot = Join-Path $root ('.tmp\pluri-bot-' + $commit.Substring(0, 12))
if (-not (Test-Path -LiteralPath $pluriBot)) {
    # The folder gets its name only when the checkout is complete, so an interrupted fetch leaves nothing that a later run would use.
    $partial = Join-Path $root ('.tmp\fetch-' + [Guid]::NewGuid().ToString('N').Substring(0, 12))
    try {
        foreach ($arguments in @(@('init', '--quiet', $partial), @('-C', $partial, 'fetch', '--quiet', '--depth', '1', ('https://github.com/' + $call[0].Groups['repository'].Value + '.git'), $commit), @('-C', $partial, 'checkout', '--quiet', '--detach', $commit))) {
            & git @arguments
            if ($LASTEXITCODE -ne 0) { throw "Pluri-Bot could not be fetched at ${commit}: git $($arguments -join ' ') failed." }
        }
        [IO.Directory]::Move($partial, $pluriBot)
    }
    finally { Remove-Item -LiteralPath $partial -Recurse -Force -ErrorAction Ignore }
}
$shared = @(Get-ChildItem -LiteralPath (Join-Path $pluriBot 'tools') -Filter '*.ps1' -File | Where-Object { (Get-Command $_.FullName).Parameters.ContainsKey('Root') })
$path = @($shared | Where-Object { $_.BaseName -eq $Tool } | ForEach-Object { $_.FullName })
if ($path.Count -eq 0) { throw "Name one of Pluri-Bot's shared tools: $(@($shared | ForEach-Object { $_.BaseName }) -join ', ')." }
& pwsh -NoProfile -File $path[0] -Root $root @args
exit $LASTEXITCODE
