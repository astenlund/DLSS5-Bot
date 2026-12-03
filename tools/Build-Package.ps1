param(
    [string]$PluriBotTree,
    [string]$ReleaseCandidate = '',
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\build')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Builds the DLSS package from the mission through the engine's own assembly. By default the engine is the vendored engine file, which must
# match its pin, and the build is the release kind. With -PluriBotTree the engine is joined from that Pluri-Bot working tree instead, for
# building and testing an unreleased engine, and the build record names the tree's commit and whether it was clean; such a build is the
# release kind when -ReleaseCandidate names its commit, and is refused unless the tree's HEAD is that commit and its engine/ and tools/ are clean;
# without -ReleaseCandidate it is the dev kind, which carries the engine mark. From v1-1, publication accepts only a build from the pinned engine.
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$pin = Get-Content -LiteralPath (Join-Path $repository 'engine\pin.json') -Raw | ConvertFrom-Json
$engine = Join-Path $OutputDirectory 'engine.cmd'
$package = Join-Path $OutputDirectory 'DLSS5-Bot.cmd'
# The output folder is prepared only after every refusal this script makes of its inputs, so such a refused build leaves the previous
# build's files as they were. A refusal by the tree's join script or by the engine's assembly, which refuses a stray subfolder in
# mission-dlss5/ for example, comes after it, as do the checks of the assembled package below, and each leaves no complete build.
$prepareOutput = {
    $null = New-Item -ItemType Directory -Force -Path $OutputDirectory
    foreach ($stale in @($package, ($package + '.sha256'), (Join-Path $OutputDirectory 'build-record.json'))) { Remove-Item -LiteralPath $stale -Force -ErrorAction SilentlyContinue }
}
if ([string]::IsNullOrEmpty($PluriBotTree)) {
    if ($ReleaseCandidate.Length -gt 0) { throw 'A build from the pinned engine is already the release kind; -ReleaseCandidate applies only with -PluriBotTree.' }
    $source = [ordered]@{ kind = 'pin'; tag = $pin.pluri_bot_tag; commit = $pin.pluri_bot_commit }
    $vendored = Join-Path $repository 'engine\engine.cmd'
    $engineSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($vendored)))
    if ($engineSha256 -cne $pin.engine_sha256) { throw "The vendored engine $engineSha256 does not match its pin $($pin.engine_sha256)." }
    # Only a new-line engine assembles; the legacy one would refuse the assembly arguments without saying why.
    $declaration = Select-String -LiteralPath $vendored -Pattern '^rem PLURI_BOT_ENGINE_VERSION=([1-9][0-9]{0,8})$' -CaseSensitive | Select-Object -First 1
    if ($null -eq $declaration) { throw "The pinned engine $($pin.pluri_bot_tag) is not a new-line engine and cannot assemble; build with -PluriBotTree until the pin moves to one." }
    # The pin's version is checked here too, before the previous build's files are removed; the assembled package confirms it below.
    if ([int]$declaration.Matches[0].Groups[1].Value -ne [int]$pin.engine_version) { throw "The vendored engine is version $($declaration.Matches[0].Groups[1].Value), but its pin names $($pin.engine_version)." }
    & $prepareOutput
    [IO.File]::WriteAllBytes($engine, [IO.File]::ReadAllBytes($vendored))
    $kind = 'release'
}
else {
    $PluriBotTree = [IO.Path]::GetFullPath($PluriBotTree)
    $commit = (& git -C $PluriBotTree rev-parse HEAD | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $commit -cnotmatch '^[0-9a-f]{40}$') { throw "Not a Git working tree: $PluriBotTree" }
    # Clean means what joining reads, the engine source and the join script, matches HEAD, ignored files included, as Pluri-Bot's own build
    # counts its sources.
    $status = @(& git -C $PluriBotTree status --porcelain --untracked-files=all --ignored -- engine tools)
    if ($LASTEXITCODE -ne 0) { throw "Git cannot read the status of $PluriBotTree" }
    $clean = $status.Count -eq 0
    $kind = 'dev'
    if ($ReleaseCandidate.Length -gt 0) {
        $candidate = (& git -C $PluriBotTree rev-parse --verify --quiet ($ReleaseCandidate + '^{commit}') | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or $candidate -cnotmatch '^[0-9a-f]{40}$') { throw "The release-candidate commit $ReleaseCandidate does not name a commit in $PluriBotTree." }
        if ($candidate -cne $commit -or -not $clean) { throw "A release build needs a clean tree at the release-candidate commit $candidate; HEAD is $commit and the tree is $(if ($clean) { 'clean' } else { 'dirty' })." }
        $kind = 'release'
    }
    $source = [ordered]@{ kind = 'tree'; path = $PluriBotTree; commit = $commit; clean = $clean; release_candidate = $(if ($kind -ceq 'release') { $commit } else { $null }) }
    & $prepareOutput
    & (Join-Path $PluriBotTree 'tools\Join-Engine.ps1') -Output $engine
    $engineSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($engine)))
}
$null = & (Join-Path $PSScriptRoot 'Invoke-EngineAssembly.ps1') -Engine $engine -Mission (Join-Path $repository 'mission-dlss5') -Kind $kind -Output $package
. ([scriptblock]::Create((& (Join-Path $PSScriptRoot 'Get-PayloadDefinitions.ps1') -Path $engine))) -SelfPath $engine
$identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($package)) -Strict
$expectedMark = if ($kind -ceq 'release') { $null } else { $kind }
if ($identity.EngineSha256 -cne $engineSha256) { throw "The package engine $($identity.EngineSha256) differs from the engine file $engineSha256." }
if ($identity.Sha256 -cne $identity.PublishedSha256 -or $identity.MissionId -cne 'dlss5' -or $identity.Mark -cne $expectedMark) { throw "The package is not a published DLSS package of the $kind kind." }
if ($source.kind -ceq 'pin' -and $identity.Version -ne [int]$pin.engine_version) { throw "The vendored engine is version $($identity.Version), but its pin names $($pin.engine_version)." }
# The record names this repository's HEAD and says whether what the build reads matched it: the mission folder, whose files assembly embeds
# apart from the Explorer metadata it skips (such metadata counts as a difference here), the vendored engine and its pin, and the build
# scripts, ignored files included, as Pluri-Bot's own build counts its sources.
$repositoryCommit = (& git -C $repository rev-parse HEAD | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $repositoryCommit -cnotmatch '^[0-9a-f]{40}$') { throw "Git cannot read the HEAD of $repository" }
$sourceStatus = @(& git -C $repository status --porcelain --untracked-files=all --ignored -- mission-dlss5 engine tools)
if ($LASTEXITCODE -ne 0) { throw "Git cannot read the status of $repository" }
$utf8 = [Text.UTF8Encoding]::new($false)
[IO.File]::WriteAllText($package + '.sha256', $identity.Sha256 + '  DLSS5-Bot.cmd' + "`n", $utf8)
$record = [ordered]@{ engine_version = $identity.Version; engine_sha256 = $engineSha256; mission_version = $identity.MissionVersion; mission_sha256 = $identity.MissionSha256; package_sha256 = $identity.Sha256; package_kind = $kind; commit = $repositoryCommit; source_clean = ($sourceStatus.Count -eq 0); engine_source = $source }
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'build-record.json'), ($record | ConvertTo-Json) + "`n", $utf8)
"engine version $($identity.Version) sha256 $engineSha256 from $($source.kind)"
"package ($kind) sha256 $($identity.Sha256)"
