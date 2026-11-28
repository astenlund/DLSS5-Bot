param([Parameter(Mandatory)][string]$Tag)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Run by the publish workflow, which the author starts through tools/Publish-Release.ps1 and which runs in one concurrency group, so no two
# DLSS publication runs overlap: reruns the publication checks on the draft's own asset, then publishes the draft as the latest release
# and confirms that GitHub now reports it as the latest. Of two candidates for the same successor, the second one's checks then find the
# first one's pair published and refuse.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$view = (& gh release view $Tag --repo $script:Dlss5ReleaseRepository --json isDraft | Out-String)
if ($LASTEXITCODE -ne 0) { throw "Release $Tag could not be read." }
if (-not ($view | ConvertFrom-Json).isDraft) { throw "Release $Tag is not a draft." }
$download = Join-Path ([IO.Path]::GetTempPath()) ('dlss5-publish-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Force -Path $download
try {
    & gh release download $Tag --repo $script:Dlss5ReleaseRepository --dir $download --pattern $script:Dlss5PackageName --pattern ($script:Dlss5PackageName + '.sha256')
    if ($LASTEXITCODE -ne 0) { throw "The assets of the draft $Tag could not be read." }
    $package = Join-Path $download $script:Dlss5PackageName
    $sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($package)))
    $published = (([IO.File]::ReadAllText($package + '.sha256')).Trim() -split '\s+')[0]
    if ($sha256 -cne $record.package_sha256 -or $published -cne $sha256) { throw "The draft's package $sha256 or its checksum asset $published is not the reviewed candidate $($record.package_sha256)." }
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Test-Publication.ps1') -Tag $Tag -Package $package
    if ($LASTEXITCODE -ne 0) { throw "The publication checks refused $Tag." }
}
finally { Remove-Item -LiteralPath $download -Recurse -Force -ErrorAction SilentlyContinue }
& gh release edit $Tag --repo $script:Dlss5ReleaseRepository --draft=false --latest
if ($LASTEXITCODE -ne 0) { throw "Publishing $Tag failed." }
$latest = (& gh api ('repos/' + $script:Dlss5ReleaseRepository + '/releases/latest') --jq '.tag_name' | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $latest -cne $Tag) { throw "GitHub reports $latest as the latest release, not $Tag." }
"published $Tag as the latest release, sha256 $($record.package_sha256)"
