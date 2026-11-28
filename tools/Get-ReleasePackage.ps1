param([Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$Sha256, [Parameter(Mandatory)][string]$Output)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Obtains a published DLSS5-Bot release's package for the baseline and interop runs: its release asset, or, when the download fails, the
# reassembly of its tagged commit with that commit's own build tool and pinned engine. Either way the bytes must have the SHA-256 the release
# published, which its release record names, or nothing is written.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
if ($null -eq (ConvertFrom-Dlss5PairTag $Tag) -or -not (Test-Dlss5Sha256 $Sha256)) { throw 'Give a release tag and its published SHA-256.' }
if (Test-Path -LiteralPath $Output) { throw "$Output already exists." }
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$work = Join-Path $repository ('.tmp\release-package-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Force -Path $work
try {
    $bytes = $null
    & gh release download $Tag --repo $script:Dlss5ReleaseRepository --dir $work --pattern $script:Dlss5PackageName 2>$null
    if ($LASTEXITCODE -eq 0) { $bytes = [IO.File]::ReadAllBytes((Join-Path $work $script:Dlss5PackageName)); $source = 'release asset' }
    else {
        # The tagged commit's files, byte for byte, as .gitattributes stores them, built offline from its own pin.
        $tree = Join-Path $work 'tree'
        $null = New-Item -ItemType Directory -Force -Path $tree
        $archive = Join-Path $work 'tree.zip'
        & git -C $repository archive --format=zip --output=$archive $Tag
        if ($LASTEXITCODE -ne 0) { throw "Neither the release asset nor the tagged commit of $Tag could be read." }
        Expand-Archive -LiteralPath $archive -DestinationPath $tree
        & pwsh -NoProfile -File (Join-Path $tree 'tools\Build-Package.ps1') -OutputDirectory (Join-Path $work 'build') | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "The tagged commit of $Tag did not build." }
        $bytes = [IO.File]::ReadAllBytes((Join-Path $work ('build\' + $script:Dlss5PackageName)))
        $source = 'reassembly of the tagged commit'
    }
    $actual = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes))
    if ($actual -cne $Sha256) { throw "The $source of $Tag has SHA-256 $actual, not the published $Sha256." }
    $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent ([IO.Path]::GetFullPath($Output)))
    [IO.File]::WriteAllBytes($Output, $bytes)
    "wrote $Tag from its $source to $Output, sha256 $actual"
}
finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
