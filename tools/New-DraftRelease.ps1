param([Parameter(Mandatory)][string]$Tag, [string]$BuildDirectory = (Join-Path $PSScriptRoot '..\build'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Run by the release workflow after the publication checks pass: creates the tag's release as a draft holding the built package and its
# SHA-256, its title and text showing the pair. Nothing here publishes; the draft stays one until the publish workflow, which the author
# approves, publishes it. The script finds the tag's release in the repository's release listing, so a listing that cannot be read stops the
# run rather than counting as no release. A rerun of the workflow on the same tag finds the draft it created, uploads any built file the
# draft lacks, as after an upload that failed, and keeps the draft when its assets are the built bytes. It stops when they are not, when
# the release is no longer a draft, or when more than one release carries the tag.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$package = Join-Path $BuildDirectory $script:Dlss5PackageName
$checksum = $package + '.sha256'
$sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($package)))
if ($sha256 -cne $record.package_sha256) { throw "The built package $sha256 is not the reviewed candidate $($record.package_sha256)." }
$listing = Read-Dlss5ReleaseListing -Repository $script:Dlss5ReleaseRepository
if ($null -eq $listing) { throw "The releases of $script:Dlss5ReleaseRepository could not be listed, so whether $Tag already has a draft is unknown; nothing was created. Run the workflow again." }
$existing = @($listing | Where-Object { $_.tag -ceq $Tag })
if ($existing.Count -gt 1) { throw "$($existing.Count) releases carry the tag $Tag; remove the extra drafts and run the release again." }
if ($existing.Count -eq 0) {
    $title = 'DLSS5-Bot ' + $Tag
    $notes = 'DLSS5-Bot ' + $Tag + ': engine version ' + $record.engine_version + ' (Pluri-Bot ' + $record.pluri_bot_tag + '), mission version ' + $record.mission_version + '. Package SHA-256 ' + $sha256 + '.'
    & gh release create $Tag $package $checksum --repo $script:Dlss5ReleaseRepository --draft --verify-tag --title $title --notes $notes
    if ($LASTEXITCODE -ne 0) { throw "Creating the draft $Tag failed." }
    "created the draft $Tag, sha256 $sha256"
    exit 0
}
if (-not $existing[0].draft) { throw "Release $Tag is already published." }
$names = @($script:Dlss5PackageName, ($script:Dlss5PackageName + '.sha256'))
foreach ($name in $names) {
    if ($name -cin $existing[0].assets) { continue }
    # Without --clobber, gh never replaces an asset of the same name; if one appeared since the listing, the upload fails and the run stops.
    & gh release upload $Tag (Join-Path $BuildDirectory $name) --repo $script:Dlss5ReleaseRepository
    if ($LASTEXITCODE -ne 0) { throw "Uploading $name to the draft $Tag failed." }
    "uploaded $name to the draft $Tag"
}
$download = Join-Path ([IO.Path]::GetTempPath()) ('dlss5-draft-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Force -Path $download
try {
    & gh release download $Tag --repo $script:Dlss5ReleaseRepository --dir $download --pattern $names[0] --pattern $names[1]
    if ($LASTEXITCODE -ne 0) { throw "The assets of the draft $Tag could not be read." }
    foreach ($name in $names) {
        $local = Join-Path $BuildDirectory $name
        if (-not [Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes((Join-Path $download $name)), [IO.File]::ReadAllBytes($local))) { throw "The draft $Tag holds another $name than this build; remove the draft and run the release again." }
    }
}
finally { Remove-Item -LiteralPath $download -Recurse -Force -ErrorAction SilentlyContinue }
"the draft $Tag holds this build, sha256 $sha256"
