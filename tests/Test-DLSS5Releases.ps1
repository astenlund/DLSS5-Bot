# Loaded by the release suite after the package cases: the release reader, the update worker, including the fresh-copy and unmarked-draft
# cases that establish a copy's own release, the release order, the stage writes, the update channel and the live check. The cases of the
# reader, the worker, the live check and the stage writes that fetch run against recorded API responses rather than the live API; the
# startup case of the stage writes, the staging decision and the update channel need no response.
$script:ReleaseApi = 'https://api.github.com/repos/astenlund/DLSS5-Bot'
$script:ReleaseAssetHost = 'https://release-assets.githubusercontent.com/github-production-release-asset/1/'

function Write-Dlss5RecordedRelease {
    param(
        [Parameter(Mandatory=$true)][string]$Folder,
        [Parameter(Mandatory=$true)][byte[]]$Package,
        [string]$Tag = '',
        [string]$Digest = 'auto',
        [string]$Checksum = '',
        [string]$PackageName = 'DLSS5-Bot.cmd',
        [string]$PackageLocation = '',
        [string]$PackageState = 'uploaded',
        [long]$PackageSize = -1,
        [string]$ChecksumState = 'uploaded',
        [long]$ChecksumSize = -1,
        [bool]$Draft = $false,
        [bool]$Prerelease = $false,
        [switch]$NoChecksumAsset,
        [object[]]$ExtraAssets = @(),
        [hashtable]$Index = @{}
    )

    # The repository's latest release as recorded responses: its metadata, its two assets behind GitHub's asset redirect, an unrelated
    # asset and any extra asset entries as given. Digest 'auto' reports the package's SHA-256, 'none' reports none, anything else is
    # reported as given. Index entries replace or add recorded responses by URL.
    New-Item -ItemType Directory -Force $Folder | Out-Null
    if ($Tag.Length -eq 0) {
        $identity = Get-PluriBotBootstrapIdentity -Bytes $Package
        $Tag = 'v' + [string]$identity.Version + '-' + [string]$identity.MissionVersion
    }
    $hash = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Package))
    $sum = [Text.Encoding]::ASCII.GetBytes($(if ($Checksum.Length -gt 0) { $Checksum } else { $hash + '  DLSS5-Bot.cmd' + "`n" }))
    [IO.File]::WriteAllBytes((Join-Path $Folder 'package.bin'), $Package)
    [IO.File]::WriteAllBytes((Join-Path $Folder 'sum.bin'), $sum)
    $digestValue = switch -CaseSensitive ($Digest) { 'auto' { 'sha256:' + $hash } 'none' { $null } default { $Digest } }
    $assets = [Collections.Generic.List[object]]::new()
    $assets.Add([ordered]@{ id = 11; name = $PackageName; size = $(if ($PackageSize -ge 0) { $PackageSize } else { $Package.Length }); state = $PackageState; digest = $digestValue })
    if (-not $NoChecksumAsset) { $assets.Add([ordered]@{ id = 12; name = 'DLSS5-Bot.cmd.sha256'; size = $(if ($ChecksumSize -ge 0) { $ChecksumSize } else { $sum.Length }); state = $ChecksumState; digest = $null }) }
    $assets.Add([ordered]@{ id = 13; name = 'notes.txt'; size = 1; state = 'uploaded'; digest = $null })
    foreach ($extra in $ExtraAssets) { $assets.Add($extra) }
    $latest = [ordered]@{ tag_name = $Tag; draft = $Draft; prerelease = $Prerelease; assets = $assets.ToArray() }
    [IO.File]::WriteAllText((Join-Path $Folder 'latest.json'), ($latest | ConvertTo-Json -Depth 5 -Compress), [Text.UTF8Encoding]::new($false))
    $target = if ($PackageLocation.Length -gt 0) { $PackageLocation } else { $script:ReleaseAssetHost + 'package' }
    $responses = [ordered]@{}
    $responses[$script:ReleaseApi + '/releases/latest'] = @{ status = 200; body = 'latest.json' }
    $responses[$script:ReleaseApi + '/releases/assets/11'] = @{ status = 302; location = $target }
    $responses[$script:ReleaseApi + '/releases/assets/12'] = @{ status = 302; location = ($script:ReleaseAssetHost + 'sum') }
    $responses[$target] = @{ status = 200; body = 'package.bin' }
    $responses[$script:ReleaseAssetHost + 'sum'] = @{ status = 200; body = 'sum.bin' }
    foreach ($url in $Index.Keys) { $responses[$url] = $Index[$url] }
    [IO.File]::WriteAllText((Join-Path $Folder 'index.json'), ($responses | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
}

function Invoke-Dlss5WithRecordedResponses {
    # The action runs in this function's scope, so the parameter has a name no caller's variable is likely to share.
    param([Parameter(Mandatory=$true)][string]$RecordedResponsesFolder, [Parameter(Mandatory=$true)][scriptblock]$Action)

    $prior = [Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_RECORDED_RESPONSES', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('PLURI_BOT_TEST_RECORDED_RESPONSES', $RecordedResponsesFolder, 'Process')

        return & $Action
    }
    finally { [Environment]::SetEnvironmentVariable('PLURI_BOT_TEST_RECORDED_RESPONSES', $prior, 'Process') }
}

function Get-Dlss5ReaderOutcome {
    # The reader's verdict on the recorded latest release: the accepted tag, or the refusal's category and message.
    try {
        $remote = Get-PluriBotRemoteCandidate

        return [pscustomobject]@{ Accepted = $true; Tag = $remote.ReleaseTag; Category = ''; Message = '' }
    }
    catch { return [pscustomobject]@{ Accepted = $false; Tag = ''; Category = (Get-PluriBotWorkerFailureCategory $_.Exception); Message = $_.Exception.Message } }
}

$script:ReleaseBytes = ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes
$script:ReleaseIdentity = Get-PluriBotBootstrapIdentity -Bytes $script:ReleaseBytes
$script:ReleasePair = [string]$script:ReleaseIdentity.Version + '-' + [string]$script:ReleaseIdentity.MissionVersion

Invoke-Dlss5Case 'releases reader accepts the latest release and refuses each broken rule with its own reason' {
    $folder = Join-Path $script:ScratchRoot 'releases-reader'
    $other = 'https://evil.example.com/asset'
    $twice = $script:ReleaseAssetHost + 'twice'
    $tag = 'v' + $script:ReleasePair
    $cases = [ordered]@{
        'valid' = @{ Arguments = @{}; Category = ''; Message = '' }
        'no digest' = @{ Arguments = @{ Digest = 'none' }; Category = ''; Message = '' }
        'other digest algorithm' = @{ Arguments = @{ Digest = ('sha512:' + ('0' * 128)) }; Category = ''; Message = '' }
        'digest mismatch' = @{ Arguments = @{ Digest = ('sha256:' + ('0' * 64)) }; Category = 'parse'; Message = 'does not match the digest GitHub reports' }
        'malformed digest' = @{ Arguments = @{ Digest = 'sha256:zz' }; Category = 'parse'; Message = 'reports a malformed SHA-256 digest' }
        'checksum mismatch' = @{ Arguments = @{ Checksum = (('f' * 64) + "`n") }; Category = 'parse'; Message = 'does not match its checksum asset' }
        'checksum not a line' = @{ Arguments = @{ Checksum = 'not a hash' }; Category = 'parse'; Message = 'is not one SHA-256 line' }
        'no checksum asset' = @{ Arguments = @{ NoChecksumAsset = $true }; Category = 'parse'; Message = 'asset named DLSS5-Bot.cmd.sha256: it has 0' }
        'package name in other case' = @{ Arguments = @{ PackageName = 'dlss5-bot.cmd' }; Category = 'parse'; Message = 'asset named DLSS5-Bot.cmd: it has 0 with that name and 1 differing only in case' }
        'package not uploaded' = @{ Arguments = @{ PackageState = 'open' }; Category = 'parse'; Message = 'is not fully uploaded' }
        'package beyond the size bound' = @{ Arguments = @{ PackageSize = (4MB + 1) }; Category = 'parse'; Message = 'exceeds its size bound' }
        'package size disagrees' = @{ Arguments = @{ PackageSize = ($script:ReleaseBytes.Length + 1) }; Category = 'parse'; Message = 'where GitHub reports' }
        'draft' = @{ Arguments = @{ Draft = $true }; Category = 'parse'; Message = "The latest release $tag is a draft." }
        'prerelease' = @{ Arguments = @{ Prerelease = $true }; Category = 'parse'; Message = "The latest release $tag is a prerelease." }
        'tag without a pair' = @{ Arguments = @{ Tag = 'v1' }; Category = 'parse'; Message = 'The latest release tag v1 does not name a pair.' }
        'tag of another pair' = @{ Arguments = @{ Tag = 'v9-9' }; Category = 'parse'; Message = ('Release v9-9 holds a package that embeds v' + $script:ReleasePair + '.') }
        'redirect to another host' = @{ Arguments = @{ PackageLocation = $other }; Category = 'http'; Message = 'redirected to https://evil.example.com, which is not a GitHub release asset host' }
        'redirect over plain HTTP' = @{ Arguments = @{ PackageLocation = 'http://release-assets.githubusercontent.com/asset' }; Category = 'http'; Message = 'redirected to http://release-assets.githubusercontent.com' }
        'redirect twice' = @{ Arguments = @{ PackageLocation = $twice; Index = @{ $twice = @{ status = 302; location = ($script:ReleaseAssetHost + 'package') } } }; Category = 'http'; Message = 'redirected again' }
        'latest release redirects' = @{
            Arguments = @{ Index = @{
                ($script:ReleaseApi + '/releases/latest') = @{ status = 302; location = ($script:ReleaseAssetHost + 'latest') }
                ($script:ReleaseAssetHost + 'latest') = @{ status = 200; body = 'latest.json' }
            } }
            Category = 'http'
            Message = ('GitHub answered HTTP 302 for ' + $script:ReleaseApi + '/releases/latest.')
        }
        'latest release absent' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 404 } } }; Category = 'http'; Message = 'GitHub answered HTTP 404' }
        'rate limited' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 403; rate_limited = $true } } }; Category = 'rate-limit'; Message = 'GitHub answered HTTP 403' }
        'duplicate package asset' = @{ Arguments = @{ ExtraAssets = @([ordered]@{ id = 14; name = 'DLSS5-Bot.cmd'; size = 1; state = 'uploaded'; digest = $null }) }; Category = 'parse'; Message = 'asset named DLSS5-Bot.cmd: it has 2 with that name and 0 differing only in case' }
        'malformed unrelated assets' = @{ Arguments = @{ ExtraAssets = @('not an object', [ordered]@{ id = 'x'; size = -1 }, [ordered]@{ id = 'x'; name = 'extra.bin'; size = -1; state = 7 }) }; Category = ''; Message = '' }
        'checksum not uploaded' = @{ Arguments = @{ ChecksumState = 'starter' }; Category = 'parse'; Message = ('The asset DLSS5-Bot.cmd.sha256 of release ' + $tag + ' is not fully uploaded.') }
        'checksum beyond its size bound' = @{ Arguments = @{ ChecksumSize = 4097 }; Category = 'parse'; Message = ('The asset DLSS5-Bot.cmd.sha256 of release ' + $tag + ' exceeds its size bound of 4096 bytes.') }
        'redirect without an absolute target' = @{ Arguments = @{ PackageLocation = 'assets/package' }; Category = 'http'; Message = 'redirected without an absolute target' }
        'redirect with user information' = @{ Arguments = @{ PackageLocation = 'https://user@release-assets.githubusercontent.com/asset' }; Category = 'http'; Message = 'with user information in its target' }
        'redirect to another port' = @{ Arguments = @{ PackageLocation = 'https://release-assets.githubusercontent.com:8443/asset' }; Category = 'http'; Message = 'on port 8443, which is not the default HTTPS port' }
        'redirect to the other asset host' = @{ Arguments = @{ PackageLocation = 'https://objects.githubusercontent.com/github-production-release-asset/1/package' }; Category = ''; Message = '' }
        'assets served without a redirect' = @{
            Arguments = @{ Index = @{
                ($script:ReleaseApi + '/releases/assets/11') = @{ status = 200; body = 'package.bin' }
                ($script:ReleaseApi + '/releases/assets/12') = @{ status = 200; body = 'sum.bin' }
            } }
            Category = ''
            Message = ''
        }
        'latest release not JSON' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 200; body = 'not-json.json' } } }; Category = 'parse'; Message = 'The latest release response is not valid JSON.' }
        'latest release not UTF-8' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 200; body = 'not-utf8.json' } } }; Category = 'parse'; Message = 'The latest release response is not valid UTF-8.' }
        'latest release without assets' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 200; body = 'no-assets.json' } } }; Category = 'parse'; Message = 'The latest release response is malformed: Missing JSON array: assets' }
        'latest release beyond its size bound' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 200; body = 'oversized.json' } } }; Category = 'parse'; Message = ('The response from ' + $script:ReleaseApi + '/releases/latest exceeds its size bound.') }
        'network failure' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/assets/12') = @{ status = 302; location = ($script:ReleaseAssetHost + 'unreachable') } } }; Category = 'network'; Message = ('No recorded response for ' + $script:ReleaseAssetHost + 'unreachable.') }
    }
    $packages = [ordered]@{
        'engine mark' = @{ Bytes = $script:CandidateDevBytes; Message = 'carries the dev build mark' }
        'local mark' = @{ Bytes = (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes 'local'); Message = 'carries the local build mark' }
        'another declared file name' = @{ Bytes = (New-Dlss5ProjectVariantBytes @{ package_file = 'Other.cmd' }); Message = 'declares the file name Other.cmd, not DLSS5-Bot.cmd' }
        'not in published form' = @{ Bytes = (ConvertTo-Dlss5UnmarkedBytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true))); Message = 'is not a DLSS package in published form' }
        'another mission' = @{ Bytes = (ConvertTo-Dlss5UnmarkedBytes (New-Dlss5PlainPackageBytes)); Message = 'is not a DLSS package in published form' }
        'not a package' = @{ Bytes = $script:PackageUtf8.GetBytes("@echo off`r`n"); Message = 'is not a package this engine reads' }
        'no mission version' = @{ Bytes = (New-Dlss5ProjectVariantBytes @{ mission_version = $null }); Message = ('Release ' + $tag + ' holds a package that embeds no mission version.') }
    }
    # The bodies the malformed latest-release rows answer with.
    $bodies = Join-Path $folder 'responses'
    New-Item -ItemType Directory -Force $bodies | Out-Null
    [IO.File]::WriteAllText((Join-Path $bodies 'not-json.json'), 'not json', [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllBytes((Join-Path $bodies 'not-utf8.json'), [byte[]](0x22, 0xFF, 0x22))
    [IO.File]::WriteAllText((Join-Path $bodies 'no-assets.json'), ('{"tag_name":"' + $tag + '","draft":false,"prerelease":false}'), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllBytes((Join-Path $bodies 'oversized.json'), [byte[]]::new(4MB + 1))
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $folder 'localappdata') -Action {
        Invoke-Dlss5WithRecordedResponses -RecordedResponsesFolder (Join-Path $folder 'responses') -Action {
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($name in $cases.Keys) {
                $arguments = $cases[$name].Arguments
                Write-Dlss5RecordedRelease -Folder (Join-Path $folder 'responses') -Package $script:ReleaseBytes @arguments
                $outcome = Get-Dlss5ReaderOutcome
                if ($cases[$name].Category.Length -eq 0) {
                    Assert-Dlss5True ($outcome.Accepted -and $outcome.Tag -ceq $tag) "The reader refused a valid release ($name): $($outcome.Message)"
                    continue
                }
                Assert-Dlss5True (-not $outcome.Accepted -and $outcome.Category -ceq $cases[$name].Category -and $outcome.Message.Contains($cases[$name].Message)) "The reader did not refuse $name with its reason: [$($outcome.Category)] $($outcome.Message)"
                Assert-Dlss5True $seen.Add($outcome.Message) "The refusal for $name repeats another refusal's message: $($outcome.Message)"
            }
            foreach ($name in $packages.Keys) {
                Write-Dlss5RecordedRelease -Folder (Join-Path $folder 'responses') -Package $packages[$name].Bytes -Tag $tag
                $outcome = Get-Dlss5ReaderOutcome
                Assert-Dlss5True (-not $outcome.Accepted -and $outcome.Category -ceq 'parse' -and $outcome.Message.Contains($packages[$name].Message)) "The reader did not refuse a package with $name with its reason: [$($outcome.Category)] $($outcome.Message)"
            }
        }
        # The recorded responses stand in for the network only in a store holding the test-store marker.
        Remove-Item -LiteralPath (Get-PluriBotStorePath 'test-store.marker')
        Invoke-Dlss5WithRecordedResponses -RecordedResponsesFolder (Join-Path $folder 'responses') -Action { Assert-Dlss5Equal (Get-PluriBotRecordedResponses) $null 'Recorded responses were honored in a store without the test-store marker.' }
    }
}

Invoke-Dlss5Case 'releases worker saves a refused release''s reason in the failure record' {
    $folder = Join-Path $script:ScratchRoot 'releases-worker'
    $saved = $script:PluriBotSelfPath
    try {
        Invoke-Dlss5WithLocalAppData -Path (Join-Path $folder 'localappdata') -Action {
            $game = Join-Path $folder 'game'
            New-Item -ItemType Directory -Force $game | Out-Null
            $script:PluriBotSelfPath = Join-Path $game 'DLSS5-Bot.cmd'
            [IO.File]::WriteAllBytes($script:PluriBotSelfPath, $script:CandidateBytes)
            Invoke-Dlss5WithRecordedResponses -RecordedResponsesFolder (Join-Path $folder 'responses') -Action {
                $latest = $script:ReleaseApi + '/releases/latest'
                $rows = @(
                    , @(@{ Tag = 'v9-9' }, 'parse', 'Release v9-9 holds a package that embeds')
                    , @(@{ Draft = $true }, 'parse', 'is a draft')
                    , @(@{ Index = @{ $latest = @{ status = 404 } } }, 'http', 'GitHub answered HTTP 404')
                    , @(@{ Index = @{ $latest = @{ status = 403; rate_limited = $true } } }, 'rate-limit', 'GitHub answered HTTP 403')
                    , @(@{ Index = @{ ($script:ReleaseApi + '/releases/assets/12') = @{ status = 302; location = ($script:ReleaseAssetHost + 'unreachable') } } }, 'network', 'No recorded response for')
                )
                $messages = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                foreach ($row in $rows) {
                    if ($row -isnot [array] -or $row.Count -ne 3) { throw 'A worker row is not a triple.' }
                    $arguments = $row[0]
                    Write-Dlss5RecordedRelease -Folder (Join-Path $folder 'responses') -Package $script:ReleaseBytes @arguments
                    $channel = New-PluriBotLaunchChannel -CurrentEngine $script:PluriBotEngineVersion -CurrentRelease 'none'
                    try {
                        Assert-Dlss5Equal (Invoke-PluriBotBackgroundFetch -LaunchId $channel.LaunchId -CompletionToken $channel.CompletionToken) 0 'The worker did not complete its channel.'
                        $status = Read-PluriBotChannelStatus $channel
                    }
                    finally { $channel.Lease.Dispose() }
                    Assert-Dlss5True ($status['state'] -ceq 'failed' -and $status['failure_category'] -ceq $row[1]) "The refused release did not end the channel as a $($row[1]) failure: $($status | ConvertTo-Json -Compress)"
                    $record = ConvertFrom-PluriBotFailureRecord ([IO.File]::ReadAllBytes((Get-PluriBotStorePath 'updates/last-failure.json')))
                    $message = $record['message'].GetString()
                    Assert-Dlss5True ($record['category'].GetString() -ceq $row[1] -and $message.Contains($row[2])) "The failure record does not hold the $($row[1]) refusal's reason: $message"
                    Assert-Dlss5True $messages.Add($message) "Two different refusals left the same diagnostic: $message"
                    # A refusal leaves the copy and the stage as they were.
                    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($script:PluriBotSelfPath)) -Right $script:CandidateBytes) 'A refused release changed the copy.'
                    Assert-Dlss5Equal (Read-PluriBotStageState (Read-PluriBotTrustState).Trust).Kind 'absent' 'A refused release left a stage.'
                }
            }
        }
    }
    finally { $script:PluriBotSelfPath = $saved }
}

Invoke-Dlss5Case 'releases worker verifies a fresh copy by the latest release, then stages a mission-only release the copy takes whole-file' {
    $folder = Join-Path $script:ScratchRoot 'releases-fresh-copy'
    $saved = @{
        Self = $script:PluriBotSelfPath
        FileName = $script:PluriBotSelfFileName
        Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
        Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
        Console = $script:PluriBotConsole
        Startup = $script:PluriBotStartup
        Agent = $script:PluriBotSelectedAgent
        Channel = $script:PluriBotChannel
        Worker = (Get-Variable -Name PluriBotWorker -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
    }
    $missionOnly = New-Dlss5ProjectVariantBytes @{ mission_version = ([int]$script:ReleaseIdentity.MissionVersion + 1) }
    $missionOnlyIdentity = Get-PluriBotBootstrapIdentity -Bytes $missionOnly
    $missionOnlyPair = Get-PluriBotPairKey $missionOnlyIdentity
    $toasts = [Collections.Generic.List[string]]::new()
    try {
        Invoke-Dlss5WithLocalAppData -Path (Join-Path $folder 'localappdata') -Action {
            $game = Join-Path $folder 'game'
            New-Item -ItemType Directory -Force $game | Out-Null
            $script:PluriBotSelfPath = Join-Path $game 'DLSS5-Bot.cmd'
            $script:PluriBotSelfFileName = 'DLSS5-Bot.cmd'
            [IO.File]::WriteAllBytes($script:PluriBotSelfPath, $script:ReleaseBytes)
            $script:PluriBotExecutingIdentity = $script:ReleaseIdentity
            $script:PluriBotExecutingEngineSha256 = $script:ReleaseIdentity.EngineSha256
            $console = New-Dlss5SubstitutedConsole @('y', 'Enter')
            try {
                $script:PluriBotConsole = $console
                $startup = Invoke-PluriBotStartupReconciliation -Path $script:PluriBotSelfPath -Executing $script:ReleaseIdentity -CanAsk
            }
            finally { $script:PluriBotConsole = $saved.Console }
            Assert-Dlss5True (-not $startup.Reexecute -and ($console.Output -join [Environment]::NewLine).Contains('Trust the engine of game-local')) 'Startup did not reach and accept the first-use engine question.'
            $trust = (Read-PluriBotTrustState).Trust
            Assert-Dlss5True ($trust.EngineEntries[[int]$script:ReleaseIdentity.Version] -ceq $script:ReleaseIdentity.EngineSha256 -and $trust.Releases.Count -eq 0) 'First use did not record the engine before the worker verified the release.'
            $script:PluriBotStartup = $startup
            $script:PluriBotExecutingIdentity = $startup.Executing
            $script:PluriBotSelectedAgent = [pscustomobject]@{ Kind = 'claude' }
            $responses = Join-Path $folder 'responses'
            Invoke-Dlss5WithRecordedResponses -RecordedResponsesFolder $responses -Action {
                & {
                    # Notification setup creates the channel. The test runs its worker synchronously and captures the toast.
                    function Invoke-PluriBotWindowsToast {
                        param($Message)
                        $toasts.Add($Message)

                        return $true
                    }
                    function Start-PluriBotUpdateWorker {
                        param($Channel, $BootstrapPath)
                        Assert-Dlss5Equal $BootstrapPath $script:PluriBotSelfPath 'Setup dispatched the worker for another copy.'
                        Assert-Dlss5Equal (Invoke-PluriBotBackgroundFetch -LaunchId $Channel.LaunchId -CompletionToken $Channel.CompletionToken) 0 'The worker did not complete its channel.'

                        return [pscustomobject]@{ State = 'started'; Process = $null }
                    }
                    $fetch = {
                        $script:PluriBotChannel = $null
                        try {
                            $notification = Prepare-PluriBotAgentNotification -BootstrapPath $script:PluriBotSelfPath
                            Assert-Dlss5True ($null -ne $script:PluriBotChannel) "The fresh copy did not create a channel: $notification"

                            return Read-PluriBotChannelStatus $script:PluriBotChannel
                        }
                        finally {
                            if ($null -ne $script:PluriBotChannel) {
                                Complete-PluriBotLaunchChannel -Channel $script:PluriBotChannel
                                $script:PluriBotChannel = $null
                            }
                        }
                    }
                    # A freshly downloaded copy that is the latest release's verified bytes becomes verified by recording that release.
                    Write-Dlss5RecordedRelease -Folder $responses -Package $script:ReleaseBytes
                    $status = & $fetch
                    Assert-Dlss5Equal $status['state'] 'no-update' 'The worker did not report the fresh copy current.'
                    $trust = (Read-PluriBotTrustState).Trust
                    Assert-Dlss5True (Test-PluriBotIdentityTrusted $script:ReleaseIdentity $trust) 'The worker did not record the release the fresh copy matches.'
                    $self = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($script:PluriBotSelfPath))
                    Assert-Dlss5Equal (Get-PluriBotStateOwnRelease $self.State) $null 'The verified copy already carries its own release in STATE.'
                    Assert-Dlss5Equal (Get-PluriBotOwnRelease $self $trust) $script:ReleasePair 'The fresh copy did not take the recorded release as its own.'
                    # The next mission-only release is staged, and the channel and its notice name the current and the staged pairs.
                    Write-Dlss5RecordedRelease -Folder $responses -Package $missionOnly
                    $status = & $fetch
                    Assert-Dlss5True ($status['state'] -ceq 'staged' -and $status['staged_release'] -ceq $missionOnlyPair -and $status['current_release'] -ceq $script:ReleasePair) "The worker did not stage the mission-only release: $($status | ConvertTo-Json -Compress)"
                    Assert-Dlss5Equal $toasts.Count 1 'The staged release was not announced once.'
                    $notice = Get-PluriBotUpdateNotice $status
                    Assert-Dlss5True $notice.Contains('current release v' + $script:ReleasePair + ', staged release v' + $missionOnlyPair) "The staged notice does not name both pairs: $notice"
                    $stage = Read-PluriBotStageState (Read-PluriBotTrustState).Trust
                    Assert-Dlss5True ($stage.Kind -ceq 'trusted' -and $stage.Identity.Sha256 -ceq $missionOnlyIdentity.Sha256) "The mission-only release was not staged: $($stage.Kind)"
                }
            }
            # The next launch takes the staged release whole-file, since the copy's mission is its own release's.
            $priorOut = [Console]::Out
            $output = [IO.StringWriter]::new()
            try {
                [Console]::SetOut($output)
                $result = Invoke-PluriBotStartupReconciliation -Path $script:PluriBotSelfPath -Executing (Read-PluriBotInstalledBootstrap -Path $script:PluriBotSelfPath -GamePath)
            }
            finally { [Console]::SetOut($priorOut) }
            $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($script:PluriBotSelfPath)) -Strict
            Assert-Dlss5True ($after.MissionSha256 -ceq $missionOnlyIdentity.MissionSha256 -and $after.PublishedSha256 -ceq $missionOnlyIdentity.Sha256 -and -not $after.State.MissionEdited) "The copy did not take the mission-only release whole-file: $output"
            Assert-Dlss5True ($null -ne $after.State.Update -and -not $after.State.Update.KeptMission -and $after.State.Update.FromPair -ceq $script:ReleasePair) 'The whole-file update did not record the pair it came from.'
            Assert-Dlss5True (-not $result.Reexecute) 'A mission-only release on the running engine asked to re-execute.'
        }
    }
    finally {
        $script:PluriBotSelfPath = $saved.Self
        $script:PluriBotSelfFileName = $saved.FileName
        $script:PluriBotExecutingEngineSha256 = $saved.Engine
        $script:PluriBotExecutingIdentity = $saved.Identity
        $script:PluriBotStartup = $saved.Startup
        $script:PluriBotSelectedAgent = $saved.Agent
        $script:PluriBotChannel = $saved.Channel
        $script:PluriBotWorker = $saved.Worker
    }
}

Invoke-Dlss5Case 'releases an unmarked draft keeps its mission when its worker discovers the genuine release at its pair' {
    $fixture = New-Dlss5IsolatedLaunchFixture -Name 'releases-draft-own-pair' -NoReleaseRecord
    $draftBytes = New-Dlss5ProjectVariantBytes -Bytes $script:ReleaseBytes @{ release_notes = @('Draft notes for this test.') }
    $draft = Get-PluriBotBootstrapIdentity -Bytes $draftBytes -Strict
    Assert-Dlss5True ($null -eq $draft.Mark -and $draft.State.Empty -and (Get-PluriBotPairKey $draft) -ceq $script:ReleasePair -and $draft.MissionSha256 -cne $script:ReleaseIdentity.MissionSha256) 'The fixture is not an unmarked, unedited draft at the genuine release pair.'
    [IO.File]::WriteAllBytes($fixture.Updater, $draftBytes)
    $slot = Join-Path $fixture.MachineDirectory 'DLSS5-Bot.cmd'
    $saved = @{
        Self = $script:PluriBotSelfPath
        FileName = $script:PluriBotSelfFileName
        Console = $script:PluriBotConsole
        Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
        Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
        Startup = $script:PluriBotStartup
        Agent = $script:PluriBotSelectedAgent
        Channel = $script:PluriBotChannel
        Worker = (Get-Variable -Name PluriBotWorker -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
    }
    try {
        # The isolated launcher redirects input, so give the first-use answer through the substituted console.
        $script:PluriBotSelfPath = $fixture.Updater
        $script:PluriBotSelfFileName = 'DLSS5-Bot.cmd'
        $script:PluriBotConsole = New-Dlss5SubstitutedConsole @('y', 'Enter')
        $script:PluriBotExecutingIdentity = $draft
        $script:PluriBotExecutingEngineSha256 = $draft.EngineSha256
        $script:PluriBotSelectedAgent = [pscustomobject]@{ Kind = 'claude' }
        $script:PluriBotChannel = $null
        Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action {
            $script:PluriBotStartup = Invoke-PluriBotStartupReconciliation -Path $fixture.Updater -Executing $draft -CanAsk
            $script:PluriBotExecutingIdentity = $script:PluriBotStartup.Executing
            $trust = (Read-PluriBotTrustState).Trust
            Assert-Dlss5True ($trust.EngineEntries[[int]$draft.Version] -ceq $draft.EngineSha256 -and $trust.Releases.Count -eq 0) 'First use did not record the draft engine alone.'
            Assert-Dlss5True (-not (Test-Path -LiteralPath $slot)) 'First use seeded the canonical slot with the draft.'

            $responses = Join-Path $fixture.Root 'responses'
            Invoke-Dlss5WithRecordedResponses -RecordedResponsesFolder $responses -Action {
                Write-Dlss5RecordedRelease -Folder $responses -Package $script:ReleaseBytes
                & {
                    # Production setup creates the channel. Run its worker synchronously and suppress the Windows toast.
                    function Invoke-PluriBotWindowsToast { param($Message) return $true }
                    function Start-PluriBotUpdateWorker {
                        param($Channel, $BootstrapPath)
                        Assert-Dlss5Equal $BootstrapPath $fixture.Updater 'Setup dispatched the worker for another copy.'
                        Assert-Dlss5Equal (Invoke-PluriBotBackgroundFetch -LaunchId $Channel.LaunchId -CompletionToken $Channel.CompletionToken) 0 'The worker did not complete its channel.'

                        return [pscustomobject]@{ State = 'started'; Process = $null }
                    }
                    try {
                        $notification = Prepare-PluriBotAgentNotification -BootstrapPath $fixture.Updater
                        Assert-Dlss5True ($null -ne $script:PluriBotChannel) "The draft did not create a channel: $notification"
                        $result = Read-PluriBotChannelStatus $script:PluriBotChannel
                        Assert-Dlss5True ($result['state'] -ceq 'staged' -and $result['staged_release'] -ceq $script:ReleasePair -and -not $result.Contains('current_release')) "The draft's worker did not stage the genuine release at its embedded pair: $($result | ConvertTo-Json -Compress)"
                    }
                    finally {
                        if ($null -ne $script:PluriBotChannel) { Complete-PluriBotLaunchChannel -Channel $script:PluriBotChannel }
                    }
                }
            }
        }
    }
    finally {
        $script:PluriBotSelfPath = $saved.Self
        $script:PluriBotSelfFileName = $saved.FileName
        $script:PluriBotConsole = $saved.Console
        $script:PluriBotExecutingIdentity = $saved.Identity
        $script:PluriBotExecutingEngineSha256 = $saved.Engine
        $script:PluriBotStartup = $saved.Startup
        $script:PluriBotSelectedAgent = $saved.Agent
        $script:PluriBotChannel = $saved.Channel
        $script:PluriBotWorker = $saved.Worker
    }

    Assert-Dlss5True (-not (Test-Path -LiteralPath $slot)) 'The worker filled the canonical slot before startup applied the stage.'
    $status = Get-Dlss5LaunchStatus $fixture
    $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Updater)) -Strict
    Assert-Dlss5Equal (Get-PluriBotStateOwnRelease $after.State) $script:ReleasePair 'The draft did not take the genuine release as its own.'
    Assert-Dlss5Equal $after.MissionSha256 $draft.MissionSha256 'Taking the genuine release replaced the draft mission.'
    Assert-Dlss5True ($status.update_pending -and $null -ne $after.State.Update -and $after.State.Update.KeptMission -and $after.State.Update.OfferedMissionHash -ceq $script:ReleaseIdentity.MissionSha256) 'Taking the genuine release did not offer its mission for replacement.'
}

Invoke-Dlss5Case 'releases staging orders the latest release by the pair' {
    $release = { param([int]$Engine, [int]$Mission, [string]$Sha = ('a' * 64)) [pscustomobject]@{ MissionId = 'dlss5'; Version = $Engine; MissionVersion = $Mission; Sha256 = $Sha; PublishedSha256 = $Sha; EngineSha256 = ('e' * 64) } }
    $state = { param($Trust, $Canonical = $null, $Stage = $null) [pscustomobject]@{ Machine = [pscustomobject]@{ Trust = $Trust }; Canonical = $Canonical; Stage = $(if ($null -ne $Stage) { $Stage } else { [pscustomobject]@{ Kind = 'absent'; Reason = $null; Identity = $null } }) } }
    $current = { param($Release, [int]$Engine = 1, [string]$Sha = ('0' * 64), [bool]$Unedited = $false) [pscustomobject]@{ Engine = $Engine; Release = $Release; PublishedSha256 = $Sha; Unedited = $Unedited } }
    $recorded = (New-Dlss5TrustFixture -Whole @{ '1-1' = ('a' * 64) }).Trust
    $higher = (New-Dlss5TrustFixture -Whole @{ '1-1' = ('a' * 64); '1-2' = ('b' * 64) }).Trust
    $engineTwo = (New-Dlss5TrustFixture -Engine @{ 2 = ('e' * 64) }).Trust
    $fresh = (New-Dlss5TrustFixture).Trust
    # First use of an unmarked draft at engine version 1 recorded its own engine for that version.
    $otherEngine = (New-Dlss5TrustFixture -Whole @{ '1-1' = ('a' * 64) } -Engine @{ 1 = ('d' * 64) }).Trust
    $rows = @(
        , @('a mission-only release over its own release', (& $release 1 2 ('b' * 64)), (& $state $recorded), (& $current '1-1'), 'staged', $true)
        , @('an engine-only release over its own release', (& $release 2 1 ('c' * 64)), (& $state $recorded), (& $current '1-1'), 'staged', $true)
        , @('its own release', (& $release 1 1), (& $state $recorded), (& $current '1-1'), 'no-update', $false)
        , @('a release lower in one half than the copy', (& $release 2 1 ('c' * 64)), (& $state $higher), (& $current '1-2'), 'refused', $false)
        , @('a release below the DLSS engine maximum', (& $release 1 3 ('d' * 64)), (& $state $engineTwo), (& $current '1-1'), 'refused', $false)
        , @('a release at the engine of a copy without a verified release', (& $release 1 1), (& $state $fresh), (& $current 'none'), 'staged', $true)
        , @('a release below the engine of a copy without a verified release', (& $release 1 1), (& $state $fresh), (& $current 'none' 2), 'no-update', $false)
        , @('a release whose bytes are the unedited copy''s own', (& $release 1 1), (& $state $fresh), (& $current 'none' 1 ('a' * 64) $true), 'own-release', $true)
        , @('a release the slot already holds', (& $release 1 2 ('b' * 64)), (& $state $higher (& $release 1 2 ('b' * 64))), (& $current '1-1'), 'no-update', $false)
        , @('a recorded release with other bytes', (& $release 1 1 ('f' * 64)), (& $state $recorded), (& $current 'none'), 'integrity-collision', $false)
        , @('a release whose engine version this machine records with another engine', (& $release 1 2 ('b' * 64)), (& $state $otherEngine), (& $current '1-1'), 'integrity-collision', $false)
        , @('a release beside a blocked stage', (& $release 1 2 ('b' * 64)), (& $state $recorded $null ([pscustomobject]@{ Kind = 'blocked'; Reason = 'The stage has a staged file but no metadata.'; Identity = $null })), (& $current '1-1'), 'stage-blocked', $false)
        , @('a release beside an unverified slot at its pair, for a copy without a verified release', (& $release 1 1), (& $state $fresh (& $release 1 1 ('f' * 64))), (& $current 'none'), 'no-update', $true)
        , @('a release behind a trusted stage', (& $release 1 2 ('b' * 64)), (& $state $recorded $null ([pscustomobject]@{ Kind = 'trusted'; Reason = $null; Identity = (& $release 1 3 ('d' * 64)) })), (& $current '1-1'), 'no-update', $false)
    )
    foreach ($row in $rows) {
        if ($row -isnot [array] -or $row.Count -ne 6) { throw 'A decision row is not a sextuple.' }
        $decision = Get-PluriBotStageDecision -Remote $row[1] -State $row[2] -Current $row[3]
        Assert-Dlss5True ($decision.Action -ceq $row[4] -and [bool]$decision.RecordTrust -eq $row[5]) "$($row[0]): the decision was $($decision.Action) with RecordTrust $($decision.RecordTrust), not $($row[4]) with $($row[5])."
    }
    $engineCollision = Get-PluriBotStageDecision -Remote (& $release 1 2 ('b' * 64)) -State (& $state $otherEngine) -Current (& $current '1-1')
    Assert-Dlss5True ($engineCollision.TrustedSha256 -ceq ('d' * 64) -and $engineCollision.RemoteSha256 -ceq ('e' * 64) -and $engineCollision.Reason.Contains('the engine SHA-256 this machine records for engine version 1')) "An engine collision did not name the recorded and fetched engines: $($engineCollision.Reason)"
    $notice = Get-PluriBotUpdateNotice -Status ([ordered]@{ state = 'failed'; failure_category = 'integrity-collision'; remote_release = '1-2'; trusted_sha256 = ('d' * 64); remote_sha256 = ('e' * 64) })
    Assert-Dlss5True ($notice.Contains('for that release or for its engine version') -and $notice.Contains('Recorded SHA-256: ' + ('d' * 64)) -and $notice.Contains('Fetched SHA-256: ' + ('e' * 64))) "The integrity notice does not cover an engine collision: $notice"
    $refused = Get-PluriBotStageDecision -Remote (& $release 2 1 ('c' * 64)) -State (& $state $higher) -Current (& $current '1-2')
    Assert-Dlss5True $refused.Reason.Contains('Release v2-1 is lower than mission version 2 of a release this machine has recorded.') "A release lower than a recorded one did not say so: $($refused.Reason)"
    $belowMaximum = Get-PluriBotStageDecision -Remote (& $release 1 3 ('d' * 64)) -State (& $state $engineTwo) -Current (& $current '1-1')
    Assert-Dlss5True $belowMaximum.Reason.Contains('Release v1-3 is lower than engine version 2, which this machine has admitted for the DLSS mission.') "A release below the DLSS engine maximum did not say so: $($belowMaximum.Reason)"
    # A copy applies a release only when it is at least as high in both halves and higher in one; without a verified own release only the
    # engine half counts.
    $ahead = @(
        , @('1-2', '1-1', 1, $true)
        , @('2-1', '1-1', 1, $true)
        , @('2-2', '1-1', 1, $true)
        , @('1-1', '1-1', 1, $false)
        , @('2-1', '1-2', 1, $false)
        , @('1-2', '2-1', 2, $false)
        , @('1-1', 'none', 1, $true)
        , @('2-1', 'none', 1, $true)
        , @('1-9', 'none', 2, $false)
    )
    foreach ($row in $ahead) {
        if ($row -isnot [array] -or $row.Count -ne 4) { throw 'An order row is not a quadruple.' }
        Assert-Dlss5Equal (Test-PluriBotReleaseAhead -Release $row[0] -Own $row[1] -OwnEngine $row[2]) $row[3] "Release $($row[0]) over own release $($row[1]) at engine $($row[2]) was not judged $($row[3])."
    }
    $blocked = Get-PluriBotStageDecision -Remote (& $release 1 2 ('b' * 64)) -State (& $state $recorded $null ([pscustomobject]@{ Kind = 'blocked'; Reason = 'The stage has a staged file but no metadata.'; Identity = $null })) -Current (& $current '1-1')
    Assert-Dlss5True $blocked.Reason.Contains('The stage has a staged file but no metadata.') "A blocked stage did not give its reason: $($blocked.Reason)"
}

Invoke-Dlss5Case 'releases an interrupted stage write resumes only from a command this machine trusts' {
    $folder = Join-Path $script:ScratchRoot 'releases-stage'
    $later = ConvertTo-Dlss5UnmarkedBytes (New-Dlss5VersionBytes $script:LaterVersion)
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $folder 'localappdata') -Action {
        $responses = Join-Path $folder 'responses'
        Invoke-Dlss5WithRecordedResponses -RecordedResponsesFolder $responses -Action {
            $current = [pscustomobject]@{ Engine = $script:CandidateVersion; Release = 'none'; PublishedSha256 = ('0' * 64); Unedited = $true }
            $kind = { (Read-PluriBotStageState (Read-PluriBotTrustState).Trust) }
            $command = Get-PluriBotStorePath 'updates\DLSS5-Bot.staged.cmd'
            $record = Get-PluriBotStorePath 'updates\stage.json'
            Write-Dlss5RecordedRelease -Folder $responses -Package $script:ReleaseBytes
            $remote = Get-PluriBotRemoteCandidate
            Assert-Dlss5Equal (Invoke-PluriBotRemoteStaging -Remote $remote -Current $current).State 'staged' 'The first fetch did not stage the release.'
            # A stop after the command and before its record leaves a command the release record proves.
            Remove-Item -LiteralPath $record
            Assert-Dlss5Equal (& $kind).Kind 'interrupted' 'A proven command without its record did not read as an interrupted stage write.'
            $resumed = Invoke-PluriBotRemoteStaging -Remote $remote -Current $current
            Assert-Dlss5True ($resumed.State -ceq 'staged' -and (& $kind).Kind -ceq 'trusted') 'The interrupted stage write was not resumed and staged again.'
            # A stop after a new command replaced the previous one, beside the previous record.
            Write-Dlss5RecordedRelease -Folder $responses -Package $later
            $next = Get-PluriBotRemoteCandidate
            Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:LaterVersion = $next.Sha256 } -History @{}
            [IO.File]::WriteAllBytes($command, $later)
            Assert-Dlss5Equal (& $kind).Kind 'interrupted' 'A proven new command beside the previous record did not read as an interrupted stage write.'
            $resumed = Invoke-PluriBotRemoteStaging -Remote $next -Current $current
            $stage = & $kind
            Assert-Dlss5True ($resumed.State -ceq 'staged' -and $stage.Kind -ceq 'trusted' -and $stage.Metadata.Release -ceq (Get-PluriBotPairKey $next)) 'The interrupted replacement was not resumed with the new release staged.'
            # A new command this machine cannot prove, beside the previous record, is kept, and the stage stays blocked.
            $unproven = New-Dlss5ProjectVariantBytes -Bytes $later @{ mission_version = ([int]$next.MissionVersion + 5) }
            [IO.File]::WriteAllBytes($command, $unproven)
            $mismatch = & $kind
            Assert-Dlss5True ($mismatch.Kind -ceq 'blocked' -and $mismatch.Reason -ceq 'The staged file does not match its metadata.') "An unproven new command beside the previous record did not block: $($mismatch.Kind) $($mismatch.Reason)"
            Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($command)) -Right $unproven) 'The unproven new command was not kept.'
            # A leftover the machine cannot prove is kept, and the stage stays blocked with today's reason.
            Remove-Item -LiteralPath $record
            [IO.File]::WriteAllText($command, "not a release`r`n")
            $blocked = & $kind
            Assert-Dlss5True ($blocked.Kind -ceq 'blocked' -and $blocked.Reason -ceq 'The stage has a staged file but no metadata.') "An unproven leftover did not block: $($blocked.Kind) $($blocked.Reason)"
            $failed = Invoke-PluriBotRemoteStaging -Remote $next -Current $current
            Assert-Dlss5True ($failed.State -ceq 'failed' -and $failed.Category -ceq 'stage-blocked' -and $failed.Reason.Contains('no metadata')) "A blocked stage did not fail the fetch with its reason: $($failed | ConvertTo-Json -Compress)"
            Assert-Dlss5Equal ([IO.File]::ReadAllText($command)) "not a release`r`n" 'The unproven leftover was not kept.'
            # A stage record a legacy engine wrote is blocked with that reason.
            Remove-Item -LiteralPath $command
            [IO.File]::WriteAllText($record, '{"schema_version":1,"state":"staged","version":67}' + "`r`n")
            $legacy = & $kind
            Assert-Dlss5True ($legacy.Kind -ceq 'blocked' -and $legacy.Reason.Contains('written by a legacy version')) "A legacy stage record did not block with its reason: $($legacy.Kind) $($legacy.Reason)"
            # The writer records the release before it replaces the command, so a stop before the stage record leaves a command it proves.
            Remove-Item -LiteralPath $record
            $third = New-Dlss5ProjectVariantBytes -Bytes $later @{ mission_version = ([int]$next.MissionVersion + 1) }
            Write-Dlss5RecordedRelease -Folder $responses -Package $third
            $thirdRemote = Get-PluriBotRemoteCandidate
            Assert-Dlss5True (-not (Test-PluriBotIdentityTrusted $thirdRemote (Read-PluriBotTrustState).Trust)) 'The third release already has a trust record.'
            $realReplace = ${function:Invoke-PluriBotAtomicReplacement}
            $stopped = & {
                function Invoke-PluriBotAtomicReplacement {
                    param([string]$Path, [byte[]]$Bytes)
                    if ([string]::Equals([IO.Path]::GetFullPath($Path), [IO.Path]::GetFullPath($command), [StringComparison]::OrdinalIgnoreCase)) {
                        Assert-Dlss5True (Test-PluriBotIdentityTrusted $thirdRemote (Read-PluriBotTrustState).Trust) 'The writer attempted to replace the command before recording the release.'
                    }
                    if ([string]::Equals([IO.Path]::GetFullPath($Path), [IO.Path]::GetFullPath($record), [StringComparison]::OrdinalIgnoreCase)) { throw [IO.IOException]::new('Injected stop before the stage record.') }
                    & $realReplace -Path $Path -Bytes $Bytes
                }
                try { $null = Invoke-PluriBotRemoteStaging -Remote $thirdRemote -Current $current; return '' }
                catch { return $_.Exception.Message }
            }
            Assert-Dlss5Equal $stopped 'Injected stop before the stage record.' 'The injected stop did not end the stage write.'
            Assert-Dlss5True (Test-PluriBotIdentityTrusted $thirdRemote (Read-PluriBotTrustState).Trust) 'The writer did not record the release before the stage record.'
            Assert-Dlss5Equal (& $kind).Kind 'interrupted' 'A stop before the stage record did not leave an interrupted stage write.'
            $resumed = Invoke-PluriBotRemoteStaging -Remote $thirdRemote -Current $current
            Assert-Dlss5True ($resumed.State -ceq 'staged' -and (& $kind).Kind -ceq 'trusted') 'The stage write stopped before its record was not resumed.'
        }
    }
}

Invoke-Dlss5Case 'releases a startup resumes an interrupted stage write without recovery commands and reports a blocked stage' {
    $root = Join-Path $script:ScratchRoot 'releases-startup-stage'
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $packagePath = Join-Path $game 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($packagePath, $script:CandidateBytes)
    $localAppData = Join-Path $root 'localappdata'
    $store = Join-Path $localAppData 'Pluri-Bot'
    New-Item -ItemType Directory -Force (Join-Path $store 'updates') | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $store 'DLSS5-Bot.cmd'), $script:CandidateBytes)
    $next = New-Dlss5ProjectVariantBytes @{ mission_version = ([int]$script:CandidateIdentity.MissionVersion + 1) }
    $nextIdentity = Get-PluriBotBootstrapIdentity -Bytes $next
    Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole @{ (Get-PluriBotPairKey $script:CandidateIdentity) = $script:CandidateIdentity.Sha256; (Get-PluriBotPairKey $nextIdentity) = $nextIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $command = Join-Path $store 'updates\DLSS5-Bot.staged.cmd'
    $startup = {
        $priorOut = [Console]::Out
        $output = [IO.StringWriter]::new()
        $savedEngine = Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        try {
            [Console]::SetOut($output)
            $script:PluriBotExecutingEngineSha256 = $script:CandidateIdentity.EngineSha256
            $null = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action { Invoke-PluriBotStartupReconciliation -Path $packagePath -Executing (Read-PluriBotInstalledBootstrap -Path $packagePath -GamePath) }
        }
        finally { [Console]::SetOut($priorOut); $script:PluriBotExecutingEngineSha256 = $savedEngine }

        return $output.ToString()
    }
    # A command a stopped stage write left without its record, proven by its release record, is discarded without recovery commands.
    [IO.File]::WriteAllBytes($command, $next)
    $text = & $startup
    Assert-Dlss5True (-not (Test-Path -LiteralPath $command) -and -not $text.Contains('Move-Item -LiteralPath')) "The startup did not resume the interrupted stage write quietly: $text"
    # A file it cannot prove is kept, and the startup reports the stage's reason and its recovery commands.
    [IO.File]::WriteAllText($command, "not a release`r`n")
    $text = & $startup
    Assert-Dlss5True ($text.Contains('The staged update cannot be used: The stage has a staged file but no metadata.') -and $text.Contains('Move-Item -LiteralPath')) "The startup did not report the blocked stage: $text"
    Assert-Dlss5Equal ([IO.File]::ReadAllText($command)) "not a release`r`n" 'The startup did not keep the unproven stage file.'
}

Invoke-Dlss5Case 'releases the update channel names pairs and a legacy channel is stale' {
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $script:ScratchRoot 'releases-channel\localappdata') -Action {
        $sessions = Get-PluriBotStorePath 'sessions'
        $legacyId = 'a' * 32
        $legacy = Join-Path $sessions $legacyId
        New-Item -ItemType Directory -Force $legacy | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $legacy 'lease.lock'), [byte[]]::new(0))
        $legacyStatus = '{"schema_version":1,"launch_id":"' + $legacyId + '","state":"pending","created_at":"' + (Get-PluriBotUtcStamp) + '","current_version":67}' + "`r`n"
        [IO.File]::WriteAllText((Join-Path $legacy 'status.json'), $legacyStatus)
        $bytes = [IO.File]::ReadAllBytes((Join-Path $legacy 'status.json'))
        Assert-Dlss5Throws { $null = ConvertFrom-PluriBotChannelStatus -Bytes $bytes -LaunchId $legacyId } ([FormatException]) 'A legacy channel was read as a current one.'
        Assert-Dlss5Equal (ConvertFrom-PluriBotChannelStatus -Bytes $bytes -LaunchId $legacyId -AllowLegacy)['state'] 'stale' 'A legacy channel was not read as stale.'
        # A new launch's channel names its own release, and its session cleanup removes the stale channel at once, whatever its age.
        $channel = New-PluriBotLaunchChannel -CurrentEngine $script:PluriBotEngineVersion -CurrentRelease $script:ReleasePair
        try { $status = Read-PluriBotChannelStatus $channel }
        finally { $channel.Lease.Dispose() }
        Assert-Dlss5True ($status['schema_version'] -eq 2 -and $status['current_release'] -ceq $script:ReleasePair -and $status['current_engine'] -eq $script:PluriBotEngineVersion) "The channel does not name the launch's own release: $($status | ConvertTo-Json -Compress)"
        Assert-Dlss5True (-not (Test-Path -LiteralPath $legacy)) 'The stale legacy channel was not removed.'
    }
    $staged = [ordered]@{ schema_version = 2; launch_id = ('b' * 32); state = 'staged'; created_at = (Get-PluriBotUtcStamp); current_engine = 1; current_release = '1-1'; completed_at = (Get-PluriBotUtcStamp); staged_release = '1-2'; staged_sha256 = ('c' * 64) }
    $notice = Get-PluriBotUpdateNotice $staged
    Assert-Dlss5True $notice.Contains('current release v1-1, staged release v1-2, staged SHA-256 ' + ('c' * 64)) "The staged notice does not name both pairs: $notice"
    $staged.Remove('current_release')
    $notice = Get-PluriBotUpdateNotice $staged
    Assert-Dlss5True $notice.Contains('current release engine version 1 (no verified release), staged release v1-2') "The staged notice for a copy without a verified release does not name its engine version: $notice"
}

Invoke-Dlss5Case 'releases live check reports the latest release current only for the canonical copy''s own bytes, writing nothing' {
    # The canonical copy in an isolated store runs the live check as its own process against recorded responses: its own release, another
    # release and a refused one, then a game copy and an extra argument, which are refused before anything is read.
    $folder = Join-Path $script:ScratchRoot 'releases-live-check'
    $localAppData = Join-Path $folder 'localappdata'
    $responses = Join-Path $folder 'responses'
    $null = New-Dlss5TestStore $localAppData
    $store = Join-Path $localAppData 'Pluri-Bot'
    $canonical = Join-Path $store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($canonical, $script:ReleaseBytes)
    $game = Join-Path $folder 'game'
    $null = New-Item -ItemType Directory -Force $game
    [IO.File]::WriteAllBytes((Join-Path $game 'DLSS5-Bot.cmd'), $script:ReleaseBytes)
    $environment = @{ LOCALAPPDATA = $localAppData; PLURI_BOT_TEST_RECORDED_RESPONSES = $responses }
    $run = { param($Path, [string[]]$Arguments) Invoke-Dlss5ProcessWithInput -FilePath 'cmd.exe' -Arguments (@('/d', '/c', $Path) + $Arguments) -InputLines @() -WorkingDirectory $folder -Environment $environment }
    $listing = { @(Get-ChildItem -LiteralPath $store -Recurse -Force -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($store.Length) + ' ' + [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($_.FullName))) }) -join "`n" }
    $before = & $listing
    $other = New-Dlss5ProjectVariantBytes @{ mission_version = ($script:ReleaseIdentity.MissionVersion + 1) }
    $rows = @(
        , @(@{ Package = $script:ReleaseBytes }, 0, 'current', ('v' + $script:ReleasePair))
        , @(@{ Package = $other }, 1, 'other-release', ('v' + $script:ReleaseIdentity.Version + '-' + ($script:ReleaseIdentity.MissionVersion + 1)))
        , @(@{ Package = $script:ReleaseBytes; Draft = $true }, 1, 'refused', $null)
    )
    foreach ($row in $rows) {
        if ($row -isnot [array] -or $row.Count -ne 4) { throw 'A live check row is not a quadruple.' }
        $arguments = $row[0]
        Write-Dlss5RecordedRelease -Folder $responses @arguments
        $result = & $run $canonical @('--internal-live-check')
        $line = @($result.StandardOutput -split "`r?`n" | Where-Object { $_.StartsWith('{', [StringComparison]::Ordinal) })
        Assert-Dlss5True ($result.ExitCode -eq $row[1] -and $line.Count -eq 1) "The live check of a $($row[2]) release exited $($result.ExitCode) without one JSON line: $($result.StandardOutput) $($result.StandardError)"
        $report = $line[0] | ConvertFrom-Json
        Assert-Dlss5True ($report.outcome -ceq $row[2] -and $report.tag -ceq $row[3] -and $report.copy_sha256 -ceq $script:ReleaseIdentity.Sha256) "The live check did not report the $($row[2]) release: $($line[0])"
        if ($row[2] -ceq 'refused') { Assert-Dlss5True ($report.category -ceq 'parse' -and $report.reason.Contains('is a draft')) "The live check did not give the refusal's reason: $($line[0])" }
        else { Assert-Dlss5Equal $report.release_sha256 ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([byte[]]$arguments.Package))) "The live check did not name the release's SHA-256: $($line[0])" }
    }
    foreach ($refused in @(@{ Path = (Join-Path $game 'DLSS5-Bot.cmd'); Arguments = @('--internal-live-check') }, @{ Path = $canonical; Arguments = @('--internal-live-check', 'extra') })) {
        $result = & $run $refused.Path $refused.Arguments
        Assert-Dlss5True ($result.ExitCode -eq 2 -and $result.StandardError.Contains('with --internal-live-check and no other argument. Nothing was checked.')) "The live check was not refused for $($refused.Path) $($refused.Arguments -join ' '): $($result.StandardError)"
    }
    Assert-Dlss5Equal (& $listing) $before 'The live check wrote to the store.'
}
