# Loaded by the release suite after the package cases: the release reader, the release order, the update channel and the stage writes,
# run against recorded API responses rather than the live API.
$script:ReleaseApi = 'https://api.github.com/repos/astenlund/DLSS5-Bot'
$script:ReleaseAssetHost = 'https://release-assets.githubusercontent.com/github-production-release-asset/1/'

function ConvertTo-Dlss5UnmarkedBytes {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes, [AllowNull()][string]$Mark = $null)

    # The package with its build mark removed, as a release build has none, or replaced by the given mark.
    $lines = Get-Dlss5PackageLines $Bytes
    $prefix = 'rem PLURI_BOT_' + 'BUILD='
    $present = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith($prefix, [StringComparison]::Ordinal) })
    if ($present -ge 0) { $lines.RemoveAt($present) }
    if (-not [string]::IsNullOrEmpty($Mark)) {
        $declaration = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith('rem PLURI_BOT_' + 'ENGINE_VERSION=', [StringComparison]::Ordinal) })
        $lines.Insert($declaration + 1, $prefix + $Mark)
    }

    return ConvertTo-Dlss5PackageBytes $lines
}

function New-Dlss5ProjectVariantBytes {
    param([Parameter(Mandatory=$true)][hashtable]$Fields)

    # The candidate with fields of its PROJECT.json set, unmarked, as a release would carry it.
    $project = $script:PackageUtf8.GetString($script:CandidateIdentity.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    foreach ($name in $Fields.Keys) { $project[$name] = $Fields[$name] }
    $bytes = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline) })

    return ConvertTo-Dlss5UnmarkedBytes $bytes
}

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
        [bool]$Draft = $false,
        [bool]$Prerelease = $false,
        [switch]$NoChecksumAsset,
        [hashtable]$Index = @{}
    )

    # The repository's latest release as recorded responses: its metadata, its two assets behind GitHub's asset redirect and an unrelated
    # asset. Digest 'auto' reports the package's SHA-256, 'none' reports none, anything else is reported as given. Index entries replace or
    # add recorded responses by URL.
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
    if (-not $NoChecksumAsset) { $assets.Add([ordered]@{ id = 12; name = 'DLSS5-Bot.cmd.sha256'; size = $sum.Length; state = 'uploaded'; digest = $null }) }
    $assets.Add([ordered]@{ id = 13; name = 'notes.txt'; size = 1; state = 'uploaded'; digest = $null })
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
        'latest release absent' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 404 } } }; Category = 'http'; Message = 'GitHub answered HTTP 404' }
        'rate limited' = @{ Arguments = @{ Index = @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 403; rate_limited = $true } } }; Category = 'rate-limit'; Message = 'GitHub answered HTTP 403' }
    }
    $packages = [ordered]@{
        'engine mark' = @{ Bytes = $script:CandidateBytes; Message = 'carries the dev build mark' }
        'local mark' = @{ Bytes = (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes 'local'); Message = 'carries the local build mark' }
        'another declared file name' = @{ Bytes = (New-Dlss5ProjectVariantBytes @{ package_file = 'Other.cmd' }); Message = 'declares the file name Other.cmd, not DLSS5-Bot.cmd' }
        'not in published form' = @{ Bytes = (ConvertTo-Dlss5UnmarkedBytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true))); Message = 'is not a DLSS package in published form' }
        'another mission' = @{ Bytes = (ConvertTo-Dlss5UnmarkedBytes (New-Dlss5PlainPackageBytes)); Message = 'is not a DLSS package in published form' }
        'not a package' = @{ Bytes = $script:PackageUtf8.GetBytes("@echo off`r`n"); Message = 'is not a package this engine reads' }
    }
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
                $messages = [Collections.Generic.List[string]]::new()
                foreach ($arguments in @(@{ Tag = 'v9-9' }, @{ Draft = $true })) {
                    Write-Dlss5RecordedRelease -Folder (Join-Path $folder 'responses') -Package $script:ReleaseBytes @arguments
                    $channel = New-PluriBotLaunchChannel -CurrentEngine $script:PluriBotEngineVersion -CurrentRelease 'none'
                    try {
                        Assert-Dlss5Equal (Invoke-PluriBotBackgroundFetch -LaunchId $channel.LaunchId -CompletionToken $channel.CompletionToken) 0 'The worker did not complete its channel.'
                        $status = Read-PluriBotChannelStatus $channel
                    }
                    finally { $channel.Lease.Dispose() }
                    Assert-Dlss5True ($status['state'] -ceq 'failed' -and $status['failure_category'] -ceq 'parse') "The refused release did not end the channel as a parse failure: $($status | ConvertTo-Json -Compress)"
                    $record = ConvertFrom-PluriBotFailureRecord ([IO.File]::ReadAllBytes((Get-PluriBotStorePath 'updates/last-failure.json')))
                    Assert-Dlss5Equal $record['category'].GetString() 'parse' 'The failure record has another category.'
                    $messages.Add($record['message'].GetString())
                }
                Assert-Dlss5True ($messages[0].Contains('Release v9-9 holds a package that embeds') -and $messages[1].Contains('is a draft') -and $messages[0] -cne $messages[1]) "Two different refusals did not leave two different diagnostics: $($messages -join ' | ')"
            }
        }
    }
    finally { $script:PluriBotSelfPath = $saved }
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
        }
    }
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
