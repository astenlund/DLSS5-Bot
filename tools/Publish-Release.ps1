param(
    [Parameter(Mandatory)][string]$Tag,
    [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\release-records'),
    # Where, and how long, the readback's anonymous read of the latest release asks, as the engine's reader asks GitHub's API.
    [string]$AnonymousApiRoot = 'https://api.github.com',
    [ValidateRange(1, 60)][int]$AnonymousTimeoutSeconds = 15
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# After approval, start the publish workflow for this tag and watch the run GitHub returns. Then check the published release and its
# assets. A retry reads back a release that GitHub already published. It keeps any matching local readback files, the run and workflow
# outcome recorded for the tag when it starts no run of its own, and a passing readback recorded for the reviewed package when GitHub does
# not answer. A GitHub answer that contradicts the release still records a failed readback. Each readback also appends what an anonymous
# reader of the latest release saw to anonymous-latest.jsonl beside the record, as evidence of how GitHub's answer settles.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$folder = Join-Path $RecordsRoot $Tag
$readback = Join-Path $folder 'readback'
$publication = Join-Path $folder 'publication.json'
$anonymousLog = Join-Path $folder 'anonymous-latest.jsonl'

function Read-Dlss5AnonymousLatest {
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][int]$TimeoutSeconds, [Parameter(Mandatory)][int]$EngineVersion)

    # One read of the latest release without credentials, with the headers and redirect rule of the engine's reader, which the live check
    # and every installed copy use. It names only the release the answer names: {tag}, {http_status} or {failure} of timeout, no-response
    # or unparsable.
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSeconds)
    try {
        $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::Get, $Url)
        $request.Headers.Add('Accept', 'application/vnd.github+json')
        $request.Headers.Add('X-GitHub-Api-Version', '2022-11-28')
        $request.Headers.Add('User-Agent', 'Pluri-Bot/' + $EngineVersion)
        try {
            $response = $client.Send($request)
            $status = [int]$response.StatusCode
            $body = if ($status -eq 200) { $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() } else { $null }
        }
        catch {
            $timedOut = $false
            for ($exception = $_.Exception; $null -ne $exception; $exception = $exception.InnerException) {
                if ($exception -is [TimeoutException] -or $exception -is [OperationCanceledException]) { $timedOut = $true }
            }

            return [ordered]@{ failure = $(if ($timedOut) { 'timeout' } else { 'no-response' }) }
        }
        if ($status -ne 200) { return [ordered]@{ http_status = $status } }
        try { $answer = $body | ConvertFrom-Json -AsHashtable -DateKind String }
        catch {
            # A body that is not JSON names no release.
            $answer = $null
        }
        if ($answer -isnot [hashtable] -or $answer['tag_name'] -isnot [string]) { return [ordered]@{ failure = 'unparsable' } }

        return [ordered]@{ tag = $answer['tag_name'] }
    }
    finally { $client.Dispose() }
}

function Add-Dlss5AnonymousLatestSample {
    param([Parameter(Mandatory)][string]$Log, [Parameter(Mandatory)][string]$ApiRoot, [Parameter(Mandatory)][int]$TimeoutSeconds, [Parameter(Mandatory)][int]$EngineVersion)

    # Appends one anonymous read to the release's log, so every readback, a retry included, adds its sample and none replaces an earlier one.
    # The sample is evidence only: neither the read nor its record changes the readback's outcome.
    try {
        $sample = [ordered]@{ time = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture) }
        $url = $ApiRoot.TrimEnd('/') + '/repos/' + $script:Dlss5ReleaseRepository + '/releases/latest'
        $result = Read-Dlss5AnonymousLatest -Url $url -TimeoutSeconds $TimeoutSeconds -EngineVersion $EngineVersion
        foreach ($name in $result.Keys) { $sample[$name] = $result[$name] }
        [IO.File]::AppendAllText($Log, (ConvertTo-Json -InputObject $sample -Compress) + "`r`n", [Text.UTF8Encoding]::new($false))
        "anonymous latest read: $(@($result.Values)[0])"
    }
    catch { "anonymous latest read not recorded: $($_.Exception.Message)" }
}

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
# Before the authenticated check, so a readback that check fails still records what an anonymous reader saw.
Add-Dlss5AnonymousLatestSample -Log $anonymousLog -ApiRoot $AnonymousApiRoot -TimeoutSeconds $AnonymousTimeoutSeconds -EngineVersion $record.engine_version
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
