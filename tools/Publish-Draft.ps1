param(
    [Parameter(Mandatory)][string]$Tag,
    # How often, and how far apart, the step reads GitHub's latest release after publishing before it fails the run.
    [ValidateRange(1, 60)][int]$LatestAttempts = 6,
    [ValidateRange(0, 60)][int]$LatestDelaySeconds = 10
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Run by the publish workflow, which the author starts through tools/Publish-Release.ps1 and which runs in one concurrency group, so no two
# DLSS publication runs overlap: reruns the publication checks on the draft's own asset, then publishes the draft as the latest release
# and confirms that GitHub now reports it as the latest, reading again for a short time when a read fails or still names the previous
# release. Of two candidates for the same successor, the second one's checks then find the first one's pair published and refuse.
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
# GitHub can fail a read, or may still name the previous release right after the edit, so the step reads again for a while before it fails.
# The log names each read that did not confirm the release, and the success line says how many reads it took and how long after the edit,
# so the publish run records how long the answer took to settle.
$sincePublished = [Diagnostics.Stopwatch]::StartNew()
$lastAnswer = $null
for ($read = 1; ; $read++) {
    $latest = (& gh api ('repos/' + $script:Dlss5ReleaseRepository + '/releases/latest') --jq '.tag_name' | Out-String).Trim()
    $seconds = $sincePublished.Elapsed.TotalSeconds.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
    if ($LASTEXITCODE -eq 0) {
        if ($latest -ceq $Tag) { break }
        $lastAnswer = $latest
        "read ${read} at $seconds s: GitHub named $latest as the latest release"
    }
    else { "read ${read} at $seconds s: GitHub's latest release could not be read" }
    if ($read -ge $LatestAttempts) {
        if ($null -ne $lastAnswer) { throw "GitHub's last answer named $lastAnswer as the latest release, not $Tag, after $read reads. $Tag itself is published." }
        throw "GitHub's latest release could not be read in any of $read reads. $Tag itself is published."
    }
    Start-Sleep -Seconds $LatestDelaySeconds
}
"published $Tag as the latest release, sha256 $($record.package_sha256), confirmed by read $read at $seconds s after publishing"
