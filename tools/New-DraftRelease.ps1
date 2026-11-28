param([Parameter(Mandatory)][string]$Tag, [string]$BuildDirectory = (Join-Path $PSScriptRoot '..\build'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Run by the release workflow after the publication checks pass: creates the tag's release as a draft holding the built package and its
# SHA-256, its title and text showing the pair. Nothing here publishes; the draft stays one until the publish workflow, which the author
# approves, publishes it. A rerun of the workflow on the same tag finds the draft it created and keeps it when its assets are the built
# bytes, and stops when they are not or the release is no longer a draft.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$package = Join-Path $BuildDirectory $script:Dlss5PackageName
$checksum = $package + '.sha256'
$sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($package)))
if ($sha256 -cne $record.package_sha256) { throw "The built package $sha256 is not the reviewed candidate $($record.package_sha256)." }
$existing = (& gh release view $Tag --repo $script:Dlss5ReleaseRepository --json isDraft 2>$null | Out-String)
if ($LASTEXITCODE -eq 0) {
    if (-not ($existing | ConvertFrom-Json).isDraft) { throw "Release $Tag is already published." }
    $download = Join-Path ([IO.Path]::GetTempPath()) ('dlss5-draft-' + [Guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Force -Path $download
    try {
        & gh release download $Tag --repo $script:Dlss5ReleaseRepository --dir $download --pattern $script:Dlss5PackageName --pattern ($script:Dlss5PackageName + '.sha256')
        if ($LASTEXITCODE -ne 0) { throw "The assets of the draft $Tag could not be read." }
        foreach ($name in @($script:Dlss5PackageName, ($script:Dlss5PackageName + '.sha256'))) {
            $local = Join-Path $BuildDirectory $name
            if (-not [Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes((Join-Path $download $name)), [IO.File]::ReadAllBytes($local))) { throw "The draft $Tag holds another $name than this build; remove the draft and run the release again." }
        }
    }
    finally { Remove-Item -LiteralPath $download -Recurse -Force -ErrorAction SilentlyContinue }
    "the draft $Tag already holds this build, sha256 $sha256"
    exit 0
}
$title = 'DLSS5-Bot ' + $Tag
$notes = 'DLSS5-Bot ' + $Tag + ': engine version ' + $record.engine_version + ' (Pluri-Bot ' + $record.pluri_bot_tag + '), mission version ' + $record.mission_version + '. Package SHA-256 ' + $sha256 + '.'
& gh release create $Tag $package $checksum --repo $script:Dlss5ReleaseRepository --draft --verify-tag --title $title --notes $notes
if ($LASTEXITCODE -ne 0) { throw "Creating the draft $Tag failed." }
"created the draft $Tag, sha256 $sha256"
