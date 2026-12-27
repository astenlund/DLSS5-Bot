param(
    [Parameter(Mandatory)][string]$Tag,
    # A folder already holding the release's engine.cmd and engine.cmd.sha256, as a download writes them, with -Commit naming the tag's commit:
    # checks and pins those files without calling the network, so it cannot tell whether Pluri-Bot has superseded the engine.
    [string]$FromDirectory = '',
    [string]$Commit = '',
    # The repository whose mission the check assembles and whose engine/ the pin is written to; the suite points it at a scratch copy.
    [string]$Root = (Join-Path $PSScriptRoot '..')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = $script:Dlss5EngineRepository

# Pins the engine of a published Pluri-Bot release: downloads its engine file and the SHA-256 the release publishes for it, requires them
# to match, the file to be an engine form and a package the engine assembles from it to carry the file's SHA-256 as its engine hash, reads
# the engine version from it and the commit from the tag, and rewrites the vendored engine and its pin together, so an engine update is
# one reviewable commit. It also refuses a downloaded engine that Pluri-Bot has superseded, as the release's record on Pluri-Bot's main
# shows, or whose record cannot be read. Nothing is written until every check has passed.
$root = [IO.Path]::GetFullPath($Root)
# Pluri-Bot tags its engine releases v<engine>. The imported legacy-v67 engine has no assembly of its own, so it cannot be pinned again.
if ($Tag -cnotmatch '^v[1-9][0-9]*$') { throw "Not a Pluri-Bot engine release tag: $Tag" }
$work = Join-Path $root ('.tmp\pin-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Force -Path $work
try {
    if ($FromDirectory.Length -gt 0) {
        if ($Commit -cnotmatch '^[0-9a-f]{40}$') { throw '-FromDirectory needs -Commit, the full lowercase commit hash the tag marks.' }
        foreach ($name in @('engine.cmd', 'engine.cmd.sha256')) { Copy-Item -LiteralPath (Join-Path $FromDirectory $name) -Destination (Join-Path $work $name) }
    }
    else {
        & gh release download $Tag --repo $repository --pattern 'engine.cmd' --pattern 'engine.cmd.sha256' --dir $work
        if ($LASTEXITCODE -ne 0) { throw "Downloading release $Tag of $repository failed." }
        $Commit = (& gh api "repos/$repository/commits/$Tag" --jq '.sha' | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $Commit -cnotmatch '^[0-9a-f]{40}$') { throw "The commit of tag $Tag could not be read." }
        # The record at the tag never changes, so only the one on main can show that the engine was superseded later.
        $record = ConvertFrom-Dlss5RecordContent (Get-Dlss5EngineRecordContent $Tag)
        if ($null -eq $record) { throw "The release record of $Tag on main of $repository could not be read, so whether the engine is superseded is unknown." }
        $superseded = Get-Dlss5RecordField $record 'superseded'
        if ($null -ne $superseded) { throw "Engine release $Tag is superseded and cannot be pinned: $superseded" }
    }
    $engine = Join-Path $work 'engine.cmd'
    $published = (([IO.File]::ReadAllText((Join-Path $work 'engine.cmd.sha256'))).Trim() -split '\s+')[0].ToLowerInvariant()
    $actual = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($engine)))
    if ($actual -cne $published) { throw "The engine file $actual does not match the SHA-256 release $Tag publishes, $published." }
    # Only a new-line engine defines the functions below; a legacy one would fail on a missing command instead of saying why.
    if (-not (Select-String -LiteralPath $engine -Pattern '^rem PLURI_BOT_ENGINE_VERSION=' -CaseSensitive -Quiet)) { throw "The engine file of release $Tag is not a new-line engine and cannot be pinned." }
    . ([scriptblock]::Create((& (Join-Path $PSScriptRoot 'Get-PayloadDefinitions.ps1') -Path $engine))) -SelfPath $engine
    $form = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($engine)) -EngineForm
    $probe = Join-Path $work 'probe.cmd'
    $null = & (Join-Path $PSScriptRoot 'Invoke-EngineAssembly.ps1') -Engine $engine -Mission (Join-Path $root 'mission-dlss5') -Kind release -Output $probe
    $identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($probe)) -Strict
    if ($form.EngineSha256 -cne $actual -or $identity.EngineSha256 -cne $actual) { throw "The release's engine file is not an engine form: a package assembled from it has engine $($identity.EngineSha256)." }
    # The build checks the vendored engine against the pin's version, but both come from this file, so only the tag can show a mismatch.
    if ($identity.Version -ne [long]$Tag.Substring(1)) { throw "Release $Tag carries engine version $($identity.Version), not the version its tag names." }
    $newline = [string][char]13 + [char]10
    $pin = '{' + $newline + '  "engine_version": ' + $identity.Version + ',' + $newline + '  "pluri_bot_tag": "' + $Tag + '",' + $newline + '  "pluri_bot_commit": "' + $Commit + '",' + $newline + '  "engine_sha256": "' + $actual + '"' + $newline + '}' + $newline
    [IO.File]::WriteAllBytes((Join-Path $root 'engine\engine.cmd'), [IO.File]::ReadAllBytes($engine))
    [IO.File]::WriteAllBytes((Join-Path $root 'engine\pin.json'), [Text.UTF8Encoding]::new($false).GetBytes($pin))
    "pinned engine version $($identity.Version) from $repository $Tag ($Commit), sha256 $actual"
}
finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
