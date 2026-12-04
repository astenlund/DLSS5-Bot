param([Parameter(Mandatory)][string]$Tag, [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\release-records'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# After approval, start the publish workflow for this tag and watch the run GitHub returns. Then check the published release and its
# assets. A retry reads back a release that GitHub already published. It keeps any matching local readback files, the run and workflow
# outcome recorded for the tag when it starts no run of its own, and a passing readback recorded for the reviewed package when GitHub does
# not answer. A GitHub answer that contradicts the release still records a failed readback.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$folder = Join-Path $RecordsRoot $Tag
$readback = Join-Path $folder 'readback'
$publication = Join-Path $folder 'publication.json'

$earlier = $null
if (Test-Path -LiteralPath $publication -PathType Leaf) {
    try { $earlier = [IO.File]::ReadAllText($publication) | ConvertFrom-Json -DateKind String -AsHashtable }
    catch {
        # A record that cannot be read holds nothing a retry can keep.
        $earlier = $null
    }
    if ($earlier -isnot [hashtable] -or $earlier['tag'] -cne $Tag) { $earlier = $null }
}
$earlierPassed = $null -ne $earlier -and $earlier['readback'] -ceq 'pass' -and $earlier['package_sha256'] -ceq $record.package_sha256

$viewRelease = {
    $text = & gh release view $Tag --repo $script:Dlss5ReleaseRepository --json isDraft,isPrerelease | Out-String
    if ($LASTEXITCODE -ne 0) { throw "Release $Tag could not be read." }
    $view = $text | ConvertFrom-Json -DateKind String
    if ($view.isDraft -isnot [bool] -or $view.isPrerelease -isnot [bool]) { throw "GitHub did not report the release state of $Tag." }

    return $view
}
$runUrl = if ($null -eq $earlier) { $null } else { $earlier['run'] }
$workflow = if ($null -eq $earlier -or $null -eq $earlier['workflow']) { 'not-started' } else { $earlier['workflow'] }
$view = & $viewRelease
if ($view.isPrerelease) { throw "Release $Tag is a prerelease." }
if ($view.isDraft) {
    $dispatchEndpoint = 'repos/' + $script:Dlss5ReleaseRepository + '/actions/workflows/publish.yml/dispatches'
    $dispatchText = & gh api $dispatchEndpoint -X POST -H 'X-GitHub-Api-Version: 2026-03-10' -f 'ref=main' -f ('inputs[tag]=' + $Tag) | Out-String
    if ($LASTEXITCODE -ne 0) { throw "The dispatch of $Tag could not be confirmed. Check the release and its workflow run before retrying." }
    $dispatch = $dispatchText | ConvertFrom-Json -DateKind String -AsHashtable
    $runId = $dispatch['workflow_run_id']
    if ($runId -isnot [long] -or $runId -le 0) { throw "GitHub returned no run ID for $Tag. Check the release before retrying." }
    $runUrl = $dispatch['html_url']
    "publish workflow run $runUrl"
    & gh run watch $runId --repo $script:Dlss5ReleaseRepository --exit-status
    if ($LASTEXITCODE -eq 0) { $workflow = 'pass' }
    else { $workflow = 'watch-failed' }
    $view = & $viewRelease
}
if ($view.isDraft -or $view.isPrerelease) { throw "Release $Tag is still a draft or a prerelease. Readback requires a published release." }

$null = New-Item -ItemType Directory -Force -Path $folder
$download = Join-Path $folder ('.readback-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $download
$outcome = [ordered]@{ tag = $Tag; run = $runUrl; workflow = $workflow; readback = 'fail'; latest = $null; package_sha256 = $null; checksum = $null }
$checksumName = $script:Dlss5PackageName + '.sha256'
# Set when a gh call fails, so GitHub gave no answer that could contradict an earlier passing readback.
$unanswered = $false
try {
    $outcome.latest = (& gh api ('repos/' + $script:Dlss5ReleaseRepository + '/releases/latest') --jq '.tag_name' | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) { $unanswered = $true; throw "GitHub's latest release could not be read." }
    if ($outcome.latest -cne $Tag) { throw "GitHub did not confirm $Tag as the latest release." }
    & gh release download $Tag --repo $script:Dlss5ReleaseRepository --dir $download --pattern $script:Dlss5PackageName --pattern $checksumName
    if ($LASTEXITCODE -ne 0) { $unanswered = $true; throw "The assets of $Tag could not be downloaded." }
    $package = Join-Path $download $script:Dlss5PackageName
    $outcome.package_sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($package)))
    $outcome.checksum = (([IO.File]::ReadAllText((Join-Path $download $checksumName))).Trim() -split '\s+')[0]
    if ($outcome.package_sha256 -cne $record.package_sha256 -or $outcome.checksum -cne $record.package_sha256) { throw "The published package or checksum for $Tag differs from the reviewed candidate." }
    foreach ($name in @($script:Dlss5PackageName, $checksumName)) {
        $destination = Join-Path $readback $name
        if (Test-Path -LiteralPath $destination) {
            $existing = [IO.File]::ReadAllBytes($destination)
            $verified = [IO.File]::ReadAllBytes((Join-Path $download $name))
            if (-not [Linq.Enumerable]::SequenceEqual[byte]($existing, $verified)) { throw "The local readback at $destination holds different bytes." }
        }
    }
    $null = New-Item -ItemType Directory -Force -Path $readback
    foreach ($name in @($script:Dlss5PackageName, $checksumName)) {
        $destination = Join-Path $readback $name
        if (-not (Test-Path -LiteralPath $destination)) { [IO.File]::Move((Join-Path $download $name), $destination) }
    }
    $outcome.readback = 'pass'
}
catch {
    if ($unanswered -and $earlierPassed) { "readback inconclusive: kept the passing readback recorded for $Tag; retry once GitHub answers" }
    throw
}
finally {
    try {
        if (-not ($unanswered -and $earlierPassed)) {
            # Written beside the record and moved into place, so an interrupted write leaves the earlier record whole.
            $temporary = $publication + '.tmp'
            [IO.File]::WriteAllText($temporary, ($outcome | ConvertTo-Json) + "`r`n", [Text.UTF8Encoding]::new($false))
            [IO.File]::Move($temporary, $publication, $true)
        }
    }
    finally { Remove-Item -LiteralPath $download -Recurse -Force -ErrorAction SilentlyContinue }
}
"readback $($outcome.readback): latest $($outcome.latest), package $($outcome.package_sha256), checksum $($outcome.checksum)"
