param(
    [Parameter(Mandatory)][string]$Tag,
    # The published package as the readback downloaded it.
    [Parameter(Mandatory)][string]$Package,
    [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'DLSS5-ADDER\release-records'),
    # The release record to read instead of this repository's records/releases/<tag>.json, as the suite passes a fixture.
    [string]$RecordPath = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installs a published release as this machine's canonical copy, after its readback passed, through the release's own engine: under the
# bootstrap lock it writes the engine-version and release records the release is entitled to, then replaces the canonical slot atomically,
# and reads both back. The slot's guard is the release record's canonical_before, the bytes it last held verified (an empty slot when that is
# null): a slot holding anything else stops the install, while a slot already holding the release is a retry, which keeps it and completes
# any trust the earlier attempt left unwritten. It writes nothing for a package that is not the record's reviewed candidate.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = if ($RecordPath.Length -gt 0) { ConvertFrom-Dlss5ReleaseRecord -Text ([IO.File]::ReadAllText($RecordPath, [Text.UTF8Encoding]::new($false, $true))) -Tag $Tag } else { Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag }
# The readback tools/Publish-Release.ps1 recorded on this machine must have passed for exactly this release.
$publication = Join-Path $RecordsRoot ($Tag + '\publication.json')
$readback = if (Test-Path -LiteralPath $publication -PathType Leaf) { Get-Content -LiteralPath $publication -Raw | ConvertFrom-Json -DateKind String } else { $null }
if ($null -eq $readback -or $readback.tag -cne $Tag -or $readback.readback -cne 'pass' -or $readback.package_sha256 -cne $record.package_sha256) { throw "No passing readback of $Tag is recorded at $publication, so the release is not installed." }
$Package = [IO.Path]::GetFullPath($Package)
$bytes = [IO.File]::ReadAllBytes($Package)
$sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes))
if ($sha256 -cne $record.package_sha256) { throw "The package $sha256 is not the published release $($record.package_sha256)." }
. ([scriptblock]::Create((& (Join-Path $PSScriptRoot 'Get-PayloadDefinitions.ps1') -Path $Package))) -SelfPath $Package
$identity = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
if (-not (Test-PluriBotCleanPublishedPackage $identity) -or $null -ne $identity.Mark -or (Get-PluriBotPairKey $identity) -cne ([string]$record.engine_version + '-' + [string]$record.mission_version)) { throw "The package is not the published DLSS release $Tag." }
# The release's own engine writes its own trust, so this process runs as that engine.
$script:PluriBotExecutingEngineSha256 = $identity.EngineSha256
$slot = Get-PluriBotStorePath $script:PluriBotCanonicalFileName
$lock = Enter-PluriBotBootstrapLock
try {
    $snapshot = Get-PluriBotPathSnapshot -Path $slot -AllowMissing
    $current = if ($snapshot.Exists) { [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($slot))) } else { $null }
    $retry = $current -ceq $sha256
    $expected = if ($null -eq $record.canonical_before) { $null } else { [string]$record.canonical_before.sha256 }
    if (-not $retry -and $current -cne $expected) { throw "The canonical slot holds $(if ($null -eq $current) { 'nothing' } else { $current }), not $(if ($null -eq $expected) { 'nothing' } else { $expected }) as the release record expects; the install stops." }
    # Check the engine before either trust write. The release record then makes this copy eligible for its engine history entry.
    $trust = (Read-PluriBotTrustState).Trust
    Assert-PluriBotNewEngineTrust -Identity $identity -Trust $trust
    if (-not (Test-PluriBotIdentityTrusted $identity $trust)) { Write-PluriBotReleaseTrust -Identity $identity }
    Write-PluriBotEngineTrust -Identity $identity
    if (-not $retry) { $null = Invoke-PluriBotAtomicReplacement -Path $slot -Bytes $bytes -ExpectedSnapshot $snapshot }
    $trust = (Read-PluriBotTrustState).Trust
    $installed = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($slot)))
    if ($installed -cne $sha256 -or $trust.EngineEntries[[int]$identity.Version] -cne $identity.EngineSha256 -or -not (Test-PluriBotIdentityTrusted $identity $trust) -or (Test-PluriBotEngineTrustOwed $identity $trust)) { throw 'The installed copy or its trust did not read back.' }
}
finally { Exit-PluriBotBootstrapLock -Lock $lock }
"installed $Tag in $slot, sha256 $sha256$(if ($retry) { ' (already in place; trust completed)' })"
