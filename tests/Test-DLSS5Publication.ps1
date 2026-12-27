# Loaded by the release suite: the release record, the publication checks the release and publish workflows run, the draft step, the publish
# step and the readback as the tools run them, the install of a published release as this machine's canonical copy, the prompt parity tools
# that verification runs, and the updates of the engine and harness pins. No case reads GitHub, because the publication checks run on
# fixtures of the release listings and the tool cases run against tests/Stub-DLSS5Gh.ps1, a stub gh that answers from a plan, with the
# readback's anonymous read sent to a local endpoint.
. (Join-Path $PSScriptRoot '..\tools\Release-Common.ps1')

function New-Dlss5PublicationCandidate {
    param([int]$Engine = 1, [int]$Mission = 1, [string]$EngineSha256 = ('e' * 64), [string]$MissionSha256 = ('a' * 64), [string]$Sha256 = ('c' * 64), [AllowNull()][string]$Mark = $null, [string]$PackageFile = 'DLSS5-Bot.cmd')

    # A candidate's identity as the checks read it; only these fields matter to them.
    return [pscustomobject]@{ MissionId = 'dlss5'; Sha256 = $Sha256; PublishedSha256 = $Sha256; PackageFile = $PackageFile; Mark = $(if ([string]::IsNullOrEmpty($Mark)) { $null } else { $Mark }); Version = $Engine; MissionVersion = $Mission; EngineSha256 = $EngineSha256; MissionSha256 = $MissionSha256 }
}

function New-Dlss5ReleaseRecordText {
    param([Parameter(Mandatory)]$Candidate, [hashtable]$Fields = @{})

    # The release record a tagged commit holds for the candidate, with the baseline that v1-1's record holds unless fields replace it.
    $record = [ordered]@{
        schema = 1
        tag = 'v' + $Candidate.Version + '-' + $Candidate.MissionVersion
        engine_version = $Candidate.Version
        mission_version = $Candidate.MissionVersion
        pluri_bot_tag = 'v' + $Candidate.Version
        package_sha256 = $Candidate.Sha256
        engine_sha256 = $Candidate.EngineSha256
        mission_sha256 = $Candidate.MissionSha256
        baseline = [ordered]@{ source = 'fixture'; path = 'tests/fixtures/DLSS5-ADDER.v67.cmd'; sha256 = ('b' * 64) }
        interop_predecessor = $null
        failed_predecessors = @()
        last_published = $null
        canonical_before = $null
        changed_cases = @()
        prompt_changes = @()
        commit = $null
        outcomes = [ordered]@{}
    }
    foreach ($name in $Fields.Keys) { $record[$name] = $Fields[$name] }

    return ConvertTo-Json -InputObject $record -Depth 5
}

function Get-Dlss5PublicationOutcome {
    param([Parameter(Mandatory)]$Candidate, [AllowNull()][object[]]$Releases, [hashtable]$Records = @{}, [AllowNull()][object[]]$EngineReleases, $Pin = $null, [string]$Tag = '', [hashtable]$Fields = @{})

    if ($Tag.Length -eq 0) { $Tag = 'v' + $Candidate.Version + '-' + $Candidate.MissionVersion }
    $record = ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $Candidate -Fields $Fields) -Tag ('v' + $Candidate.Version + '-' + $Candidate.MissionVersion)
    if ($null -eq $Pin) { $Pin = [pscustomobject]@{ engine_version = $Candidate.Version; pluri_bot_tag = ('v' + $Candidate.Version); engine_sha256 = $Candidate.EngineSha256 } }

    return @(Get-Dlss5PublicationRefusals -Tag $Tag -Candidate $Candidate -Record $record -Pin $Pin -Releases $Releases -Records $Records -EngineReleases $EngineReleases)
}

function New-Dlss5ReleaseToolsFixture {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][byte[]]$Package, [int]$Engine = 1, [int]$Mission = 1, [string]$EngineSha256 = ('e' * 64), [string]$MissionSha256 = ('a' * 64))

    # A copy of the release tools in a folder laid out as this repository, with the engine pin, a release record that names the package as
    # the reviewed candidate, the package and its checksum file in build\, and tests\Stub-DLSS5Gh.ps1 as gh first on the child's PATH, so a
    # case runs a tool as a workflow does without reaching GitHub through Invoke-Dlss5ReleaseTool.
    $root = Join-Path $script:ScratchRoot $Name
    $stub = Join-Path $root 'stub'
    $build = Join-Path $root 'build'
    $null = New-Item -ItemType Directory -Force (Join-Path $root 'records\releases'), (Join-Path $root 'engine'), $build, $stub
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\tools') -Destination $root -Recurse -Force
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\engine\pin.json') -Destination (Join-Path $root 'engine\pin.json')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Stub-DLSS5Gh.ps1') -Destination (Join-Path $stub 'gh.ps1')
    $sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Package))
    $candidate = New-Dlss5PublicationCandidate -Engine $Engine -Mission $Mission -Sha256 $sha256 -EngineSha256 $EngineSha256 -MissionSha256 $MissionSha256
    $tag = 'v' + $Engine + '-' + $Mission
    [IO.File]::WriteAllText((Join-Path $root ('records\releases\' + $tag + '.json')), (New-Dlss5ReleaseRecordText -Candidate $candidate), [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllBytes((Join-Path $build 'DLSS5-Bot.cmd'), $Package)
    [IO.File]::WriteAllText((Join-Path $build 'DLSS5-Bot.cmd.sha256'), $sha256 + '  DLSS5-Bot.cmd' + "`r`n", [Text.ASCIIEncoding]::new())

    return [pscustomobject]@{ Root = $root; Stub = $stub; Build = $build; Tag = $tag; Sha256 = $sha256 }
}

function Invoke-Dlss5ReleaseTool {
    param([Parameter(Mandatory)]$Fixture, [Parameter(Mandatory)][string]$Tool, [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rules)

    # Runs the fixture's copy of a tool against a plan of the stub's answers and returns its exit code, its unwrapped output and the gh calls
    # it made, each as its arguments joined with single spaces.
    $plan = Join-Path $Fixture.Root ('plan-' + [Guid]::NewGuid().ToString('N') + '.json')
    $log = $plan + '.log'
    [IO.File]::WriteAllText($plan, (ConvertTo-Json -InputObject ([ordered]@{ log = $log; rules = @($Rules) }) -Depth 6), [Text.UTF8Encoding]::new($false))
    $environment = @{ PATH = ($Fixture.Stub + ';' + $env:PATH); DLSS5_TEST_GH_PLAN = $plan }
    $process = Invoke-PluriBotProcessWithInput -FilePath 'pwsh' -Arguments (@('-NoProfile', '-File', (Join-Path $Fixture.Root ('tools\' + $Tool))) + $Arguments) -InputLines @() -WorkingDirectory $Fixture.Root -Environment $environment
    $calls = if (Test-Path -LiteralPath $log) { @([IO.File]::ReadAllLines($log) | ForEach-Object { @($_ | ConvertFrom-Json) -join ' ' }) } else { @() }

    return [pscustomobject]@{ ExitCode = $process.ExitCode; Text = (ConvertTo-PluriBotUnwrappedText ($process.StandardError + $process.StandardOutput)); Calls = $calls }
}

function Start-Dlss5LatestEndpoint {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Answers)

    # A local HTTP endpoint that stands in for GitHub's API in the readback's anonymous read, so no case reads GitHub. Each connection takes
    # the next answer: @{status; body} is sent as the response, and @{hang = $true} reads the request and never answers. The job's output is
    # the head of each request it read, its lines joined with LF, so a case can check what the read sent.
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $job = Start-ThreadJob -ArgumentList $listener, $Answers -ScriptBlock {
        param($Listener, $Answers)
        $held = [Collections.Generic.List[object]]::new()
        try {
            foreach ($answer in $Answers) {
                $client = $Listener.AcceptTcpClient()
                $stream = $client.GetStream()
                $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::ASCII, $false, 1024, $true)
                $head = [Collections.Generic.List[string]]::new()
                for ($line = $reader.ReadLine(); -not [string]::IsNullOrEmpty($line); $line = $reader.ReadLine()) { $head.Add($line) }
                $head -join "`n"
                if ($answer['hang']) {
                    $held.Add($client)
                    continue
                }
                $body = [Text.Encoding]::UTF8.GetBytes([string]$answer['body'])
                $response = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $($answer['status']) Answer`r`nContent-Type: application/json`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
                $stream.Write($response, 0, $response.Length)
                $stream.Write($body, 0, $body.Length)
                $client.Close()
            }
        }
        catch {
            # Stopping the listener ends a wait for a connection that never came.
        }
        finally { foreach ($client in $held) { $client.Close() } }
    }

    return [pscustomobject]@{ Root = ('http://127.0.0.1:' + $listener.LocalEndpoint.Port); Listener = $listener; Job = $job }
}

function Stop-Dlss5LatestEndpoint {
    param([Parameter(Mandatory)]$Endpoint)

    # Stops the endpoint and returns the head of each request it read.
    $Endpoint.Listener.Stop()
    $null = Wait-Job -Job $Endpoint.Job -Timeout 30
    $requests = @(Receive-Job -Job $Endpoint.Job)
    Remove-Job -Job $Endpoint.Job -Force

    return , $requests
}

function Get-Dlss5ClosedLoopbackRoot {
    # A loopback address that nothing listens on: a port the system handed out and that its listener gave back.
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()

    return 'http://127.0.0.1:' + $port
}

function Read-Dlss5AnonymousSamples {
    param([Parameter(Mandatory)][string]$Path)

    # The lines the readback appended to anonymous-latest.jsonl, each as a hashtable with its time kept as text, or none when it is absent.
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return , @() }

    return , @([IO.File]::ReadAllLines($Path) | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable -DateKind String })
}

function New-Dlss5ReleaseListingAnswer {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Releases)

    # The stub's answer to `gh api --paginate --slurp` over the release listing: one page holding the releases, each {tag, draft, assets}.
    # With an array as its input object, -AsArray wraps the page in the outer array of pages.
    $page = @($Releases | ForEach-Object { [ordered]@{ tag_name = $_.tag; draft = $_.draft; assets = @($_.assets | ForEach-Object { [ordered]@{ name = $_ } }) } })

    return ConvertTo-Json -InputObject $page -Depth 5 -Compress -AsArray
}

Invoke-PluriBotCase 'publication checks accept later pairs and refuse each broken rule with its own reason' {
    $engines = @([pscustomobject]@{ tag = 'legacy-v67'; draft = $false; engine_sha256 = $null }, [pscustomobject]@{ tag = 'v1'; draft = $false; engine_sha256 = ('e' * 64) })
    $published = { param([string[]]$Tags) ,@($Tags | ForEach-Object { [pscustomobject]@{ tag = $_; draft = $false } }) }
    $recordOf = { param($Candidate, [hashtable]$Outcomes = @{ readback = 'fail' }) ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $Candidate -Fields @{ outcomes = $Outcomes }) -Tag ('v' + $Candidate.Version + '-' + $Candidate.MissionVersion) }
    $passed = @{ readback = 'pass'; live_check = 'pass' }
    # A successor's record names the release it was prepared after as the last published one, and the latest release that passed both
    # checks as its baseline and interop predecessor.
    $after = { param([string]$Last, [string]$LastSha256, [string]$Base = $Last, [string]$BaseSha256 = $LastSha256) @{ last_published = [ordered]@{ tag = $Last; sha256 = $LastSha256 }; baseline = [ordered]@{ source = 'release'; tag = $Base; sha256 = $BaseSha256 }; interop_predecessor = [ordered]@{ tag = $Base; sha256 = $BaseSha256 } } }
    $one = New-Dlss5PublicationCandidate -Sha256 ('1' * 64)
    $oneRecord = @{ 'v1-1' = (& $recordOf $one) }
    $onePassed = @{ 'v1-1' = (& $recordOf $one $passed) }
    $oneUnrecorded = @{ 'v1-1' = (& $recordOf $one @{ readback = 'pass' }) }
    $two = New-Dlss5PublicationCandidate -Mission 2 -MissionSha256 ('d' * 64) -Sha256 ('2' * 64)
    $successor = { param([hashtable]$Overrides = @{}) $arguments = @{ Mission = 2; MissionSha256 = ('d' * 64); Sha256 = ('2' * 64) }; foreach ($key in $Overrides.Keys) { $arguments[$key] = $Overrides[$key] }; New-Dlss5PublicationCandidate @arguments }
    $twoFailedLive = & $recordOf $two @{ readback = 'pass'; live_check = 'fail' }
    $afterOne = @{ last_published = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) } }
    $fromOne = & $after 'v1-1' ('1' * 64)
    $afterTwo = @{ last_published = [ordered]@{ tag = 'v1-2'; sha256 = ('2' * 64) } }
    $fromOneAfterTwo = & $after 'v1-2' ('2' * 64) 'v1-1' ('1' * 64)
    $afterOneOnly = @{ Releases = (& $published @('v1-1')); Records = $onePassed; Fields = $fromOne }
    $engineTwo = New-Dlss5PublicationCandidate -Engine 2 -EngineSha256 ('f' * 64)
    $enginesTwo = @($engines[0], $engines[1], [pscustomobject]@{ tag = 'v2'; draft = $false; engine_sha256 = ('f' * 64) })
    $rows = [ordered]@{
        'a mission-only successor' = @{ Candidate = $two; Releases = (& $published @('v1-1')); Records = $onePassed; Engines = $engines; Refusal = ''; Fields = $fromOne }
        'a successor keeping the fixture after a release that passed both checks' = @{ Candidate = $two; Releases = (& $published @('v1-1')); Records = $onePassed; Engines = $engines; Refusal = 'The baseline and interop predecessor must name v1-1'; Fields = $afterOne }
        'a successor taking a release whose readback failed as its baseline' = @{ Candidate = $two; Releases = (& $published @('v1-1')); Records = $oneRecord; Engines = $engines; Refusal = 'No published release passed both its readback and its live check, so no baseline can be chosen.'; Fields = $fromOne }
        'a successor taking the last passing release after a failed live check' = @{ Candidate = (New-Dlss5PublicationCandidate -Mission 3); Releases = (& $published @('v1-1', 'v1-2')); Records = @{ 'v1-1' = $onePassed['v1-1']; 'v1-2' = $twoFailedLive }; Engines = $engines; Refusal = ''; Fields = $fromOneAfterTwo }
        'a successor with an unresolved release behind a failed live check' = @{ Candidate = (New-Dlss5PublicationCandidate -Mission 3); Releases = (& $published @('v1-1', 'v1-2')); Records = @{ 'v1-1' = $oneUnrecorded['v1-1']; 'v1-2' = $twoFailedLive }; Engines = $engines; Refusal = 'The published release v1-1 has an incomplete readback or live check outcome'; Fields = $afterTwo }
        'an engine-only successor keeping the mission' = @{ Candidate = $engineTwo; Releases = (& $published @('v1-1')); Records = $onePassed; Engines = $enginesTwo; Refusal = ''; Fields = $fromOne }
        'a release equal in both halves' = @{ Candidate = (New-Dlss5PublicationCandidate -Sha256 ('2' * 64)); Releases = (& $published @('v1-1')); Records = $oneRecord; Engines = $engines; Refusal = 'Release v1-1 is already published; a published pair is never reused.' }
        'a release lower in the mission half' = @{ Candidate = $engineTwo; Releases = (& $published @('v1-2')); Records = @{ 'v1-2' = (& $recordOf (New-Dlss5PublicationCandidate -Mission 2) $passed) }; Engines = $enginesTwo; Refusal = 'Release v2-1 is not higher than v1-2, the highest pair published'; Fields = (& $after 'v1-2' ('c' * 64)) }
        'a release lower in the engine half' = @{ Candidate = (New-Dlss5PublicationCandidate -Mission 3); Releases = (& $published @('v2-2')); Records = @{ 'v2-2' = (& $recordOf (New-Dlss5PublicationCandidate -Engine 2 -Mission 2 -EngineSha256 ('f' * 64)) $passed) }; Engines = $engines; Refusal = 'Release v1-3 is not higher than v2-2, the highest pair published'; Fields = (& $after 'v2-2' ('c' * 64)) }
        'a reused mission version' = @{ Candidate = (New-Dlss5PublicationCandidate -Engine 2 -EngineSha256 ('f' * 64) -MissionSha256 ('d' * 64)); Releases = (& $published @('v1-1')); Records = $onePassed; Engines = $enginesTwo; Refusal = 'Mission version 1 was published by v1-1 with another mission.'; Fields = $fromOne }
        'a published release without a record' = @{ Candidate = (New-Dlss5PublicationCandidate -Mission 2); Releases = (& $published @('v1-1')); Engines = $engines; Refusal = 'The published release v1-1 has no release record'; Fields = $fromOne }
        'a stale last published release' = @{ Candidate = (New-Dlss5PublicationCandidate -Mission 3); Releases = (& $published @('v1-1', 'v1-2')); Records = @{ 'v1-1' = $onePassed['v1-1']; 'v1-2' = (& $recordOf (New-Dlss5PublicationCandidate -Mission 2) $passed) }; Engines = $engines; Fields = (& $after 'v1-1' ('1' * 64) 'v1-2' ('c' * 64)); Refusal = 'last published release, v1-1, is not v1-2 with the SHA-256 its record names' }
        'the last published tag with another hash' = @{ Candidate = (New-Dlss5PublicationCandidate -Mission 2); Releases = (& $published @('v1-1')); Records = $onePassed; Engines = $engines; Fields = (& $after 'v1-1' ('2' * 64) 'v1-1' ('1' * 64)); Refusal = 'last published release, v1-1, is not v1-1 with the SHA-256 its record names' }
        'a listing that holds only a draft' = @{ Candidate = $two; Releases = @([pscustomobject]@{ tag = 'v1-1'; draft = $true }); Engines = $engines; Fields = $fromOne; Refusal = "DLSS5-Bot's release listing holds no published release" }
        'an unreadable release listing' = @{ Candidate = $two; Releases = $null; Engines = $engines; Fields = $fromOne; Refusal = "DLSS5-Bot's release listing could not be read." }
        'an unreadable engine listing' = (@{ Candidate = $two; Engines = $null; Refusal = "Pluri-Bot's release listing could not be read" } + $afterOneOnly)
        'an engine that is not the pinned release''s' = (@{ Candidate = (& $successor @{ EngineSha256 = ('9' * 64) }); Engines = $engines; Refusal = "The candidate's engine is not the pinned engine of the published Pluri-Bot release v1." } + $afterOneOnly)
        'the engine mark' = (@{ Candidate = (& $successor @{ Mark = 'dev' }); Engines = $engines; Refusal = 'carries the dev build mark' } + $afterOneOnly)
        'the local mark' = (@{ Candidate = (& $successor @{ Mark = 'local' }); Engines = $engines; Refusal = 'carries the local build mark' } + $afterOneOnly)
        'another declared file name' = (@{ Candidate = (& $successor @{ PackageFile = 'Other.cmd' }); Engines = $engines; Refusal = "The candidate's mission declares the file name Other.cmd, not DLSS5-Bot.cmd." } + $afterOneOnly)
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $rows.Keys) {
        $row = $rows[$name]
        $records = if ($row.ContainsKey('Records')) { $row.Records } else { @{} }
        $fields = if ($row.ContainsKey('Fields')) { $row.Fields } else { @{} }
        $refusals = @(Get-Dlss5PublicationOutcome -Candidate $row.Candidate -Releases $row.Releases -Records $records -EngineReleases $row.Engines -Fields $fields)
        if ($row.Refusal.Length -eq 0) { Assert-PluriBotEqual ($refusals -join ' | ') '' "The checks refused $name."; continue }
        Assert-PluriBotTrue ($refusals.Count -eq 1 -and $refusals[0].Contains($row.Refusal)) "The checks did not refuse $name with its reason alone: $($refusals -join ' | ')"
        Assert-PluriBotTrue $seen.Add($refusals[0]) "The refusal for $name repeats another refusal: $($refusals[0])"
    }
    # A candidate that is not the reviewed one, or whose tag names another pair, is refused whatever the listing holds.
    $record = ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $two -Fields $fromOne) -Tag 'v1-2'
    $pin = [pscustomobject]@{ engine_version = 1; pluri_bot_tag = 'v1'; engine_sha256 = ('e' * 64) }
    $listing = & $published @('v1-1')
    # The refusal names each hash that differs, with the candidate's and the record's value, and no hash that matches. A wrong engine or
    # mission hash in the record leaves the candidate's engine on the pin, so the pinned-engine refusal stays silent.
    $mismatches = [ordered]@{
        package = @{ Candidate = (& $successor @{ Sha256 = ('3' * 64) }); Record = $record; Candidate256 = ('3' * 64); Record256 = ('2' * 64) }
        engine = @{ Candidate = $two; Record = (ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $two -Fields ($fromOne + @{ engine_sha256 = ('7' * 64) })) -Tag 'v1-2'); Candidate256 = ('e' * 64); Record256 = ('7' * 64) }
        mission = @{ Candidate = $two; Record = (ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $two -Fields ($fromOne + @{ mission_sha256 = ('8' * 64) })) -Tag 'v1-2'); Candidate256 = ('d' * 64); Record256 = ('8' * 64) }
    }
    foreach ($name in $mismatches.Keys) {
        $row = $mismatches[$name]
        $other = @(Get-Dlss5PublicationRefusals -Tag 'v1-2' -Candidate $row.Candidate -Record $row.Record -Pin $pin -Releases $listing -Records $onePassed -EngineReleases $engines)
        Assert-PluriBotTrue ($other.Count -eq 1 -and $other[0].Contains('is not the reviewed candidate the release record names')) "A candidate whose $name hash differs from the record was not refused for it alone: $($other -join ' | ')"
        Assert-PluriBotTrue $other[0].Contains("its $name SHA-256 is $($row.Candidate256), but the record's $($name)_sha256 is $($row.Record256)") "The refusal did not name the differing $name hash with both values: $($other[0])"
        foreach ($matching in @($mismatches.Keys | Where-Object { $_ -cne $name })) {
            Assert-PluriBotTrue (-not $other[0].Contains("its $matching SHA-256")) "The refusal for a differing $name hash also named the matching $matching hash: $($other[0])"
        }
    }
    $mismatch = @(Get-Dlss5PublicationRefusals -Tag 'v1-3' -Candidate $two -Record $record -Pin $pin -Releases $listing -Records $onePassed -EngineReleases $engines)
    Assert-PluriBotTrue (@($mismatch | Where-Object { $_.Contains('not the pair its tag v1-3 names') }).Count -eq 1) "A tag of another pair was not refused for it: $($mismatch -join ' | ')"
    # The checks read the real candidate's identity as the build writes it, unmarked, on its own pinned engine. Its pair may be a published
    # one, so the listing is left unread, and the only refusal left is the unread listing's.
    $real = Get-PluriBotBootstrapIdentity -Bytes $script:ReleaseBytes -Strict
    $realEngines = @([pscustomobject]@{ tag = ('v' + $real.Version); draft = $false; engine_sha256 = $real.EngineSha256 })
    Assert-PluriBotEqual ((Get-Dlss5PublicationOutcome -Candidate $real -Releases $null -EngineReleases $realEngines) -join ' | ') "DLSS5-Bot's release listing could not be read." 'The checks refused the real candidate''s identity.'
}

Invoke-PluriBotCase 'publication of two candidates for the same successor publishes at most one' {
    # The publish workflow reruns the checks of each candidate in turn, in one concurrency group; once the first is published, the second,
    # a candidate for the same pair or for the other half's successor, finds it in the listing and is refused.
    $engines = @([pscustomobject]@{ tag = 'v1'; draft = $false; engine_sha256 = ('e' * 64) }, [pscustomobject]@{ tag = 'v2'; draft = $false; engine_sha256 = ('f' * 64) })
    $one = New-Dlss5PublicationCandidate -Sha256 ('1' * 64)
    $records = @{ 'v1-1' = (ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $one -Fields @{ outcomes = @{ readback = 'pass'; live_check = 'pass' } }) -Tag 'v1-1') }
    $last = @{ last_published = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) }; baseline = [ordered]@{ source = 'release'; tag = 'v1-1'; sha256 = ('1' * 64) }; interop_predecessor = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) } }
    # Each row holds the first candidate, the second, and the reason that refuses the second: the pair is published, the pair is no longer
    # higher than the highest published, or the record was prepared before the latest publication.
    $missionTwo = @{ Mission = 2; MissionSha256 = ('d' * 64); Sha256 = ('4' * 64) }
    $rows = @(
        , @($missionTwo, @{ Mission = 2; MissionSha256 = ('d' * 64); Sha256 = ('5' * 64) }, 'Release v1-2 is already published; a published pair is never reused.')
        , @($missionTwo, @{ Engine = 2; EngineSha256 = ('f' * 64); Sha256 = ('6' * 64) }, 'Release v2-1 is not higher than v1-2, the highest pair published')
        , @($missionTwo, @{ Engine = 2; Mission = 2; EngineSha256 = ('f' * 64); MissionSha256 = ('d' * 64); Sha256 = ('7' * 64) }, "The release record's last published release, v1-1, is not v1-2 with the SHA-256 its record names")
    )
    foreach ($pair in $rows) {
        if ($pair.Count -ne 3) { throw 'A candidate row does not hold two candidates and a reason.' }
        $first = $pair[0]
        $second = $pair[1]
        $firstCandidate = New-Dlss5PublicationCandidate @first
        $secondCandidate = New-Dlss5PublicationCandidate @second
        $listing = @([pscustomobject]@{ tag = 'v1-1'; draft = $false }, [pscustomobject]@{ tag = ('v' + $firstCandidate.Version + '-' + $firstCandidate.MissionVersion); draft = $true }, [pscustomobject]@{ tag = ('v' + $secondCandidate.Version + '-' + $secondCandidate.MissionVersion); draft = $true })
        Assert-PluriBotEqual ((Get-Dlss5PublicationOutcome -Candidate $firstCandidate -Releases $listing -Records $records -EngineReleases $engines -Fields $last) -join ' | ') '' 'The first candidate was refused before anything was published.'
        Assert-PluriBotEqual ((Get-Dlss5PublicationOutcome -Candidate $secondCandidate -Releases $listing -Records $records -EngineReleases $engines -Fields $last) -join ' | ') '' 'The second candidate was refused before the first was published.'
        $after = @($listing | ForEach-Object { if ($_.tag -ceq ('v' + $firstCandidate.Version + '-' + $firstCandidate.MissionVersion)) { [pscustomobject]@{ tag = $_.tag; draft = $false } } else { $_ } })
        $afterRecords = $records.Clone()
        $afterRecords[('v' + $firstCandidate.Version + '-' + $firstCandidate.MissionVersion)] = ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $firstCandidate) -Tag ('v' + $firstCandidate.Version + '-' + $firstCandidate.MissionVersion)
        $refusals = @(Get-Dlss5PublicationOutcome -Candidate $secondCandidate -Releases $after -Records $afterRecords -EngineReleases $engines -Fields $last)
        Assert-PluriBotTrue (@($refusals | Where-Object { $_.Contains($pair[2]) }).Count -eq 1) "The second candidate $('v' + $secondCandidate.Version + '-' + $secondCandidate.MissionVersion) was not refused for its reason once the first was published: $($refusals -join ' | ')"
    }
}

Invoke-PluriBotCase 'publication release record refuses each malformed field' {
    $candidate = New-Dlss5PublicationCandidate
    Assert-PluriBotEqual (ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $candidate) -Tag 'v1-1').tag 'v1-1' 'A valid release record was refused.'
    $release = [ordered]@{ source = 'release'; tag = 'v1-1'; sha256 = ('1' * 64) }
    $valid = ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate (New-Dlss5PublicationCandidate -Mission 2) -Fields @{ baseline = $release; interop_predecessor = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) }; last_published = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) }; canonical_before = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) }; failed_predecessors = @([ordered]@{ tag = 'v1-1'; sha256 = ('2' * 64); failed = 'live-check' }) }) -Tag 'v1-2'
    Assert-PluriBotEqual $valid.baseline.source 'release' 'A successor''s release record was refused.'
    # The record of v3-1 holds this field, which the tools no longer know.
    Assert-PluriBotEqual (ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $candidate -Fields @{ suite_selection = 'anything' }) -Tag 'v1-1').tag 'v1-1' 'A release record with the retired suite_selection was refused.'
    $rows = [ordered]@{
        'another tag' = @(@{ tag = 'v1-2' }, 'names the tag v1-2, not v1-1')
        'another schema' = @(@{ schema = 2 }, 'is not of schema 1')
        'versions that differ from the tag' = @(@{ mission_version = 2 }, 'versions do not match its tag')
        'a Pluri-Bot tag of another engine' = @(@{ pluri_bot_tag = 'v2' }, 'Pluri-Bot tag does not name its engine version')
        'a package hash that is not a SHA-256' = @(@{ package_sha256 = 'C' * 64 }, 'package_sha256 is not a SHA-256')
        'a fixture outside tests/fixtures' = @(@{ baseline = [ordered]@{ source = 'fixture'; path = 'build/DLSS5-Bot.cmd'; sha256 = ('b' * 64) } }, 'does not name a file in tests/fixtures')
        'an interop predecessor beside the fixture' = @(@{ interop_predecessor = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) } }, 'has no interop predecessor')
        'a release baseline without its interop predecessor' = @(@{ baseline = $release }, 'takes that release as its interop predecessor')
        'a failed predecessor without its failure' = @(@{ failed_predecessors = @([ordered]@{ tag = 'v1-1'; sha256 = ('2' * 64) }) }, 'does not say whether its readback or its live check failed')
        'a changed case without a name' = @(@{ changed_cases = @('') }, 'lists a changed case without a name')
        'an unknown outcome' = @(@{ outcomes = [ordered]@{ deploy = 'pass' } }, 'outcome deploy is not a known check')
        'an outcome other than pass or fail' = @(@{ outcomes = [ordered]@{ readback = 'skipped' } }, 'outcome readback is not a known check')
        'a short commit' = @(@{ commit = 'abc123' }, 'commit is not a full commit hash')
        'a list that is not a list' = @(@{ changed_cases = 'none' }, 'changed_cases is not a list')
    }
    foreach ($name in $rows.Keys) {
        $row = $rows[$name]
        if ($row.Count -ne 2) { throw "The record row $name is not a pair." }
        $message = $null
        try { $null = ConvertFrom-Dlss5ReleaseRecord -Text (New-Dlss5ReleaseRecordText -Candidate $candidate -Fields $row[0]) -Tag 'v1-1' }
        catch [FormatException] { $message = $_.Exception.Message }
        Assert-PluriBotTrue ($null -ne $message -and $message.Contains($row[1])) "The release record with $name was not refused for it: $message"
    }
}

function New-Dlss5LongToolReason {
    param([Parameter(Mandatory)][string]$Start)

    # A refusal long enough that a 120-column console wraps it across several lines of the error view's gutter.
    return $Start + ': ' + ('a long case name ' * 12).Trim()
}

Invoke-PluriBotCase 'publication child tool helper names a failing tool''s own error' {
    # A full-checks step that runs its tool through Invoke-Dlss5ChildScript must still name the tool's reason when the tool throws before it
    # writes its output file. The child colors its error view, as a console that takes color codes makes it do, and the view wraps the long message.
    $folder = Join-Path $script:ScratchRoot 'release-child-script'
    $null = New-Item -ItemType Directory -Force $folder
    $reason = New-Dlss5LongToolReason 'Two cases of the loaded test files have the same name'
    $children = [ordered]@{
        'throws' = "`$PSStyle.OutputRendering = 'Ansi'`r`n'ordinary output'`r`nthrow '$reason'`r`n"
        'throws a long word' = "`$PSStyle.OutputRendering = 'Ansi'`r`nthrow ('X' * 300)`r`n"
        'reports' = "'2 failed, 5 passed; see the output file'`r`nexit 1`r`n"
        'is silent' = "exit 1`r`n"
        'passes' = "'first line'`r`n'second line'`r`n"
    }
    $paths = @{}
    foreach ($name in $children.Keys) {
        $paths[$name] = Join-Path $folder ($name.Replace(' ', '-') + '.ps1')
        [IO.File]::WriteAllText($paths[$name], $children[$name], [Text.UTF8Encoding]::new($false))
    }
    $failure = { param([string]$Name) try { $null = Invoke-Dlss5ChildScript -Path $paths[$Name] -Arguments @() -Fallback 'the fallback'; $null } catch { $_.Exception.Message } }

    # Without a wrapped view, the rejoin would go untested while the case still passed.
    $view = @(& pwsh -NoProfile -File $paths['throws'] 2>&1 | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { ([string]$_ -replace ([string][char]27 + '[[][0-9;]*[A-Za-z]'), '').Trim() })
    $underline = @(for ($index = 0; $index -lt $view.Count; $index++) { if ($view[$index] -cmatch '\A[|][ ]*~+\z') { $index } })
    Assert-PluriBotTrue ($underline.Count -eq 1 -and ($view.Count - $underline[0] - 1) -gt 1) "The child's error view did not wrap its message across several lines: $($view -join ' / ')"
    Assert-PluriBotEqual (& $failure 'throws') $reason 'A child''s thrown error did not reach the failure whole and on one line.'
    # The view moves a word too long for one line below an empty gutter line, which must not add a space.
    Assert-PluriBotEqual (& $failure 'throws a long word') ('X' * 300) 'A child''s error that is one long word did not reach the failure unchanged.'
    Assert-PluriBotEqual (& $failure 'reports') '2 failed, 5 passed; see the output file' 'A child that wrote no error did not fail with its output.'
    Assert-PluriBotEqual (& $failure 'is silent') 'the fallback' 'A child that wrote nothing did not fail with the fallback.'
    Assert-PluriBotEqual (@(Invoke-Dlss5ChildScript -Path $paths['passes'] -Arguments @() -Fallback 'unused') -join '|') 'first line|second line' 'A passing child did not return its output.'
}

Invoke-PluriBotCase 'publication full checks name a failing suite tool''s own error' {
    # A suite tool that refuses before it writes its output file, as on a coverage refusal, leaves no file for the FAIL line to point at, so
    # the line must carry the tool's own refusal. The full checks run from a scratch copy of the release tools, where stand-ins for the
    # full suite, interop suite and baseline package tools refuse with long reasons, and the record and package make the checks start; every
    # other step fails for want of its tool. The full suite's stand-in names the package it was given, so that the case tells its two steps apart.
    $root = Join-Path $script:ScratchRoot 'publication-full-checks-errors'
    $tools = Join-Path $root 'tools'
    $null = New-Item -ItemType Directory -Force $tools, (Join-Path $root 'records\releases'), (Join-Path $root 'release-records')
    foreach ($name in @('Invoke-PostReviewChecks.ps1', 'Release-Common.ps1')) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot "..\tools\$name") -Destination (Join-Path $tools $name) }
    $reasons = [ordered]@{
        'Invoke-FullSuite.ps1' = New-Dlss5LongToolReason 'The run does not cover the cases it had to run'
        'Invoke-InteropSuite.ps1' = New-Dlss5LongToolReason 'The release record of v1-2 names no interop predecessor'
        'Get-ReleasePackage.ps1' = New-Dlss5LongToolReason 'Neither the release asset nor the tagged commit of v1-1 could be read'
    }
    $stub = "`$PSStyle.OutputRendering = 'Ansi'`r`nif (`$args -contains '-InputsOnly') { '{""inputs"":""fixed""}'; exit 0 }`r`n`$package = `$(if (`$args -contains '-PackagePath') { ' for ' + [IO.Path]::GetFileName(`$args[[Array]::IndexOf(`$args, '-PackagePath') + 1]) + `$(if (`$args -contains '-ExpectFailures') { ', which may fail' }) })`r`nthrow ('{0}' + `$package)`r`n"
    foreach ($name in $reasons.Keys) { [IO.File]::WriteAllText((Join-Path $tools $name), $stub.Replace('{0}', $reasons[$name]), [Text.UTF8Encoding]::new($false)) }
    $package = Join-Path $root 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllText($package, "full checks package`r`n", [Text.UTF8Encoding]::new($false))
    $candidate = New-Dlss5PublicationCandidate -Mission 2 -Sha256 ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($package))))
    $previous = [ordered]@{ tag = 'v1-1'; sha256 = ('1' * 64) }
    $fields = @{ baseline = [ordered]@{ source = 'release'; tag = 'v1-1'; sha256 = ('1' * 64) }; interop_predecessor = $previous; outcomes = [ordered]@{ review = 'pass' } }
    [IO.File]::WriteAllText((Join-Path $root 'records\releases\v1-2.json'), (New-Dlss5ReleaseRecordText -Candidate $candidate -Fields $fields), [Text.UTF8Encoding]::new($false))

    $lines = @(& pwsh -NoProfile -File (Join-Path $tools 'Invoke-PostReviewChecks.ps1') -Tag 'v1-2' -Package $package -RecordsRoot (Join-Path $root 'release-records') 2>&1 | ForEach-Object { [string]$_ })
    $code = $LASTEXITCODE

    Assert-PluriBotEqual $code 1 "The full checks did not fail: $($lines -join ' / ')"
    $steps = [ordered]@{
        'the candidate suite' = $reasons['Invoke-FullSuite.ps1'] + ' for DLSS5-Bot.cmd'
        'the interop suite' = $reasons['Invoke-InteropSuite.ps1']
        'the baseline package' = $reasons['Get-ReleasePackage.ps1']
        'the baseline suite' = $reasons['Invoke-FullSuite.ps1'] + ' for baseline.cmd, which may fail'
    }
    foreach ($step in $steps.Keys) { Assert-PluriBotTrue ($lines -ccontains "FAIL ${step}: $($steps[$step])") "The step $step did not name its tool's refusal: $($lines -join ' / ')" }
}

Invoke-PluriBotCase 'publication verification scans the release record before the author commits it' {
    # The author writes the release record before the verification and commits it only before tagging, so the verifier finds it untracked
    # beside the tracked files.
    $repository = Join-Path $script:ScratchRoot 'publication-text-files'
    $null = New-Item -ItemType Directory -Force (Join-Path $repository 'records/releases')
    [void](Invoke-PluriBotGit -Repository $repository init)
    $utf8 = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText((Join-Path $repository 'tracked.txt'), "tracked`r`n", $utf8)
    [void](Invoke-PluriBotGit -Repository $repository add -- 'tracked.txt')
    $record = Join-Path $repository 'records/releases/v1-1.json'
    [IO.File]::WriteAllText($record, "{ `"where`": `"cafe`" }`r`n", $utf8)
    Assert-PluriBotEqual ((Get-Dlss5UnfitTextFiles -Repository $repository -Tag 'v1-1') -join ', ') '' 'The text check refused an ASCII release record.'
    # The author writes a prompt change's where label by hand, and the record reader accepts any UTF-8, so a literal non-ASCII character can
    # reach the record.
    [IO.File]::WriteAllText($record, "{ `"where`": `"caf$([char]0xE9)`" }`r`n", $utf8)
    Assert-PluriBotEqual ((Get-Dlss5UnfitTextFiles -Repository $repository -Tag 'v1-1') -join ', ') 'records/releases/v1-1.json' 'The text check did not refuse an untracked release record that is not ASCII.'
}

Invoke-PluriBotCase 'publication reads a Pluri-Bot release record that is unreadable, incomplete or complete' {
    # The contents API response for a record on Pluri-Bot's main branch, as Read-Dlss5EngineReleases receives it; a record is filled in as its
    # release goes on, so an incomplete one is ordinary.
    $content = { param($Record) [pscustomobject]@{ content = [Convert]::ToBase64String([Text.UTF8Encoding]::new($false).GetBytes(($Record | ConvertTo-Json -Depth 5))) } }
    $rows = [ordered]@{
        'no response' = @($null, $null)
        'content that is not a record' = @([pscustomobject]@{ content = 'not base64' }, $null)
        'a record without its engine hash' = @((& $content ([ordered]@{ schema = 1; tag = 'v1'; engine_version = 1; outcomes = [ordered]@{ review = 'pass' } })), $null)
        'a complete record' = @((& $content ([ordered]@{ schema = 1; tag = 'v1'; engine_version = 1; engine_sha256 = ('e' * 64); outcomes = [ordered]@{ readback = 'pass' } })), ('e' * 64))
        'a superseded record' = @((& $content ([ordered]@{ schema = 1; tag = 'v1'; engine_version = 1; engine_sha256 = ('e' * 64); outcomes = [ordered]@{ readback = 'pass' }; superseded = 'v2 fixes a defect' })), ('e' * 64))
    }
    foreach ($name in $rows.Keys) {
        $row = $rows[$name]
        if ($row.Count -ne 2) { throw "The engine record row $name is not a pair." }
        $release = ConvertFrom-Dlss5EngineRecord -Tag 'v1' -Content $row[0]
        Assert-PluriBotTrue ($release.tag -ceq 'v1' -and -not $release.draft -and $release.engine_sha256 -ceq $row[1]) "The engine record with $name was read wrongly: $($release | ConvertTo-Json -Compress)"
    }
}

Invoke-PluriBotCase 'publication install writes the release''s trust and history before the slot, completes a retry, installs over a failed live check''s release and stops over unexpected bytes' {
    # The install runs as its own process against an isolated store, with a fixture release record and readback record, the way the
    # release procedure runs it after a passing readback.
    $folder = Join-Path $script:ScratchRoot 'publication-install'
    $release = Join-Path $folder 'DLSS5-Bot.cmd'
    $null = New-Item -ItemType Directory -Force $folder
    [IO.File]::WriteAllBytes($release, $script:ReleaseBytes)
    $tag = 'v' + $script:ReleasePair
    # The successor a failed live check of the release leads to: the same engine and the next mission version.
    $successorBytes = New-PluriBotProjectVariantBytes @{ mission_version = ($script:ReleaseIdentity.MissionVersion + 1) }
    $successorIdentity = Get-PluriBotBootstrapIdentity -Bytes $successorBytes -Strict
    $successorPair = [string]$successorIdentity.Version + '-' + [string]$successorIdentity.MissionVersion
    $successor = Join-Path $folder 'successor.cmd'
    [IO.File]::WriteAllBytes($successor, $successorBytes)
    $previous = $script:PackageUtf8.GetBytes("previous release`r`n")
    $previousSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($previous))
    $writeRecord = {
        param([string]$Name, $Candidate, [hashtable]$Fields = @{})
        $path = Join-Path $folder ($Name + '.json')
        [IO.File]::WriteAllText($path, (New-Dlss5ReleaseRecordText -Candidate $Candidate -Fields $Fields), [Text.UTF8Encoding]::new($false))
        $path
    }
    $emptyBefore = & $writeRecord 'record-empty' $script:ReleaseIdentity
    $predecessor = [ordered]@{ tag = $tag; sha256 = $script:ReleaseIdentity.Sha256 }
    $overFailed = & $writeRecord 'record-over' $successorIdentity @{
        canonical_before = $predecessor
        last_published = $predecessor
        failed_predecessors = @([ordered]@{ tag = $tag; sha256 = $script:ReleaseIdentity.Sha256; failed = 'live-check' })
    }
    $records = Join-Path $folder 'release-records'
    $passReadback = {
        param([string]$ReleaseTag, [string]$Sha256)
        $null = New-Item -ItemType Directory -Force (Join-Path $records $ReleaseTag)
        [IO.File]::WriteAllText((Join-Path $records ($ReleaseTag + '\publication.json')), ([ordered]@{ tag = $ReleaseTag; readback = 'pass'; package_sha256 = $Sha256 } | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    }
    $install = {
        param([string]$LocalAppData, [string]$Record, [string]$ReleaseTag, [string]$PackagePath)
        $environment = @{ LOCALAPPDATA = $LocalAppData }
        Invoke-PluriBotProcessWithInput -FilePath 'pwsh' -Arguments @('-NoProfile', '-File', (Join-Path $PSScriptRoot '..\tools\Install-Canonical.ps1'), '-Tag', $ReleaseTag, '-Package', $PackagePath, '-RecordsRoot', $records, '-RecordPath', $Record) -InputLines @() -WorkingDirectory $folder -Environment $environment
    }
    $stores = @{}
    foreach ($name in @('fresh', 'partial', 'unexpected', 'superseded')) { $stores[$name] = Join-Path $folder ($name + '-localappdata'); $null = New-PluriBotTestStore $stores[$name] }
    $slotOf = { param($Name) Join-Path $stores[$Name] 'Pluri-Bot\DLSS5-Bot.cmd' }
    $trustOf = { param($Name) Invoke-PluriBotWithLocalAppData -Path $stores[$Name] -Action { (Read-PluriBotTrustState).Trust } }
    # The release's engine record and the DLSS history entry it is entitled to, beside its release record.
    $releaseTrusted = { param($Trust) $Trust.EngineEntries[[int]$script:ReleaseIdentity.Version] -ceq $script:ReleaseIdentity.EngineSha256 -and $Trust.Releases[$script:ReleasePair] -ceq $script:ReleaseIdentity.PublishedSha256 -and $Trust.MissionEngines.ContainsKey('dlss5') -and $Trust.MissionEngines['dlss5'].Contains([int]$script:ReleaseIdentity.Version) }
    # The store's files and hashes, without the bootstrap lock, an empty file the install creates to take the lock its guard check runs under.
    $listing = { param($Name) $root = Join-Path $stores[$Name] 'Pluri-Bot'; @(Get-ChildItem -LiteralPath $root -Recurse -Force -File | Where-Object { $_.Name -cne '.bootstrap.lock' } | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($root.Length) + ' ' + [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($_.FullName))) }) -join "`n" }
    # Without a passing readback recorded on this machine, nothing is installed or trusted.
    $before = & $listing 'fresh'
    $refused = & $install $stores['fresh'] $emptyBefore $tag $release
    $refusedText = ConvertTo-PluriBotUnwrappedText ($refused.StandardError + $refused.StandardOutput)
    Assert-PluriBotTrue ($refused.ExitCode -ne 0 -and $refusedText.Contains("No passing readback of $tag is recorded")) "The install did not refuse a release without a passing readback: $refusedText"
    Assert-PluriBotEqual (& $listing 'fresh') $before 'The refused install changed the store.'
    & $passReadback $tag $script:ReleaseIdentity.Sha256
    # An empty slot takes the release with its engine record, its DLSS history entry and its release record; running it again keeps it.
    $first = & $install $stores['fresh'] $emptyBefore $tag $release
    Assert-PluriBotEqual $first.ExitCode 0 "The install into the empty slot failed: $($first.StandardError)"
    Assert-PluriBotTrue (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((& $slotOf 'fresh'))) -Right $script:ReleaseBytes) 'The install did not place the release in the slot.'
    Assert-PluriBotTrue (& $releaseTrusted (& $trustOf 'fresh')) 'The install did not record the release''s engine, its DLSS history entry and the release.'
    $again = & $install $stores['fresh'] $emptyBefore $tag $release
    Assert-PluriBotTrue ($again.ExitCode -eq 0 -and $again.StandardOutput.Contains('already in place')) "A retry over the installed release did not keep it: $($again.StandardOutput) $($again.StandardError)"
    # A stop after the release record and before the engine record and the slot, the order the install writes them in, made by the engine's
    # own writer: the retry writes the engine record with its history entry, and the slot.
    Invoke-PluriBotWithLocalAppData -Path $stores['partial'] -Action {
        $lock = Enter-PluriBotBootstrapLock
        try { Write-PluriBotReleaseTrust -Identity $script:ReleaseIdentity }
        finally { Exit-PluriBotBootstrapLock -Lock $lock }
    }
    $resumed = & $install $stores['partial'] $emptyBefore $tag $release
    Assert-PluriBotEqual $resumed.ExitCode 0 "The resumed install failed: $($resumed.StandardError)"
    Assert-PluriBotTrue (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((& $slotOf 'partial'))) -Right $script:ReleaseBytes) 'The resumed install did not place the release in the slot.'
    Assert-PluriBotTrue (& $releaseTrusted (& $trustOf 'partial')) 'The resumed install did not complete the engine record and its DLSS history entry.'
    # Bytes the record does not expect stop the install with the store as it was.
    [IO.File]::WriteAllBytes((& $slotOf 'unexpected'), $previous)
    $before = & $listing 'unexpected'
    $stopped = & $install $stores['unexpected'] $emptyBefore $tag $release
    $stoppedText = ConvertTo-PluriBotUnwrappedText ($stopped.StandardError + $stopped.StandardOutput)
    Assert-PluriBotTrue ($stopped.ExitCode -ne 0 -and $stoppedText.Contains("holds $previousSha256, not nothing")) "The install did not stop over unexpected bytes: $stoppedText"
    Assert-PluriBotEqual (& $listing 'unexpected') $before 'The stopped install changed the store.'
    # A release whose live check failed stays installed with the trust its install wrote, and its successor's record names it in
    # canonical_before, so the successor installs over it and records itself beside it.
    $earlier = & $install $stores['superseded'] $emptyBefore $tag $release
    Assert-PluriBotEqual $earlier.ExitCode 0 "Could not install the release that precedes the failed live check: $($earlier.StandardError)"
    $responses = Join-Path $folder 'failed-live-check-responses'
    Write-PluriBotRecordedRelease -Folder $responses -Package $script:ReleaseBytes -Index @{ ($script:ReleaseApi + '/releases/latest') = @{ status = 404 } }
    $liveEnvironment = @{ LOCALAPPDATA = $stores['superseded']; PLURI_BOT_TEST_RECORDED_RESPONSES = $responses }
    $canonical = & $slotOf 'superseded'
    $failedLive = Invoke-PluriBotProcessWithInput -FilePath 'cmd.exe' -Arguments @('/d', '/c', $canonical, '--internal-live-check') -InputLines @() -WorkingDirectory $folder -Environment $liveEnvironment
    Assert-PluriBotEqual $failedLive.ExitCode 1 "The live check did not report a refusal: $($failedLive.StandardError)"
    $report = $failedLive.StandardOutput.Trim() | ConvertFrom-Json
    Assert-PluriBotTrue ($report.outcome -ceq 'refused' -and $report.category -ceq 'http' -and $report.reason.Contains('GitHub answered HTTP 404')) "The live check failed for another reason: $($failedLive.StandardOutput)"
    # The wrapper reports an HTTP refusal as a request to rerun the live check.
    $liveCheck = {
        param([string]$ReleaseTag, [string]$Record, [string]$Responses)
        $environment = @{ LOCALAPPDATA = $stores['superseded']; PLURI_BOT_TEST_RECORDED_RESPONSES = $Responses }
        Invoke-PluriBotProcessWithInput -FilePath 'pwsh' -Arguments @('-NoProfile', '-File', (Join-Path $PSScriptRoot '..\tools\Invoke-LiveCheck.ps1'), '-Tag', $ReleaseTag, '-RecordsRoot', $records, '-RecordPath', $Record) -InputLines @() -WorkingDirectory $folder -Environment $environment
    }
    $rerun = & $liveCheck $tag $emptyBefore $responses
    $rerunText = ConvertTo-PluriBotUnwrappedText ($rerun.StandardError + $rerun.StandardOutput)
    Assert-PluriBotTrue ($rerun.ExitCode -ne 0 -and $rerun.StandardOutput.Contains('live check retry:') -and $rerunText.Contains("The live check of $tag could not complete (http): run it again later")) "The wrapper did not send an HTTP refusal to a rerun: $rerunText"
    # The engine reports a body read that ends early as disk. A missing body in the recorded responses produces the same category.
    $missingBody = Join-Path $folder 'missing-body-responses'
    Write-PluriBotRecordedRelease -Folder $missingBody -Package $script:ReleaseBytes
    [IO.File]::Delete((Join-Path $missingBody 'package.bin'))
    $incomplete = & $liveCheck $tag $emptyBefore $missingBody
    $message = ConvertTo-PluriBotUnwrappedText ($incomplete.StandardError + $incomplete.StandardOutput)
    Assert-PluriBotTrue ($incomplete.ExitCode -ne 0 -and $incomplete.StandardOutput.Contains('"category":"disk"') -and $incomplete.StandardOutput.Contains('live check retry:') -and $message.Contains("The live check of $tag could not complete (disk): run it again later. Leave live_check unset while the check is pending.")) "The wrapper did not send a disk refusal to a rerun: $message"
    $badChecksum = Join-Path $folder 'bad-checksum-responses'
    Write-PluriBotRecordedRelease -Folder $badChecksum -Package $script:ReleaseBytes -Checksum ('0' * 64)
    $failed = & $liveCheck $tag $emptyBefore $badChecksum
    Assert-PluriBotTrue ($failed.ExitCode -ne 0 -and $failed.StandardOutput.Contains('does not match its checksum asset') -and (ConvertTo-PluriBotUnwrappedText ($failed.StandardError + $failed.StandardOutput)).Contains("The live check of $tag failed: stop the release")) "The wrapper did not stop the release over a checksum mismatch: $($failed.StandardOutput) $($failed.StandardError)"
    & $passReadback ('v' + $successorPair) $successorIdentity.Sha256
    $over = & $install $stores['superseded'] $overFailed ('v' + $successorPair) $successor
    Assert-PluriBotEqual $over.ExitCode 0 "The install over the failed live check's release failed: $($over.StandardError)"
    Assert-PluriBotTrue (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes((& $slotOf 'superseded'))) -Right $successorBytes) 'The successor did not replace the release whose live check failed.'
    $trust = & $trustOf 'superseded'
    Assert-PluriBotTrue ((& $releaseTrusted $trust) -and $trust.Releases[$successorPair] -ceq $successorIdentity.PublishedSha256) 'The successor''s install did not record it beside the earlier release.'
    # A latest release other than the installed one is no reason to rerun, so the wrapper stops the release.
    $otherLatest = Join-Path $folder 'other-latest-responses'
    Write-PluriBotRecordedRelease -Folder $otherLatest -Package $script:ReleaseBytes
    $stopped = & $liveCheck ('v' + $successorPair) $overFailed $otherLatest
    $stoppedText = ConvertTo-PluriBotUnwrappedText ($stopped.StandardError + $stopped.StandardOutput)
    Assert-PluriBotTrue ($stopped.ExitCode -ne 0 -and $stopped.StandardOutput.Contains('live check fail:') -and $stopped.StandardOutput.Contains('"outcome":"other-release"') -and $stoppedText.Contains("The live check of v$successorPair failed: stop the release")) "The wrapper did not stop the release over another latest release: $stoppedText"
    # A live check that reports the installed copy current but names another release than the tag being checked also stops the release,
    # because the release record does not describe what is installed.
    $successorLatest = Join-Path $folder 'successor-latest-responses'
    Write-PluriBotRecordedRelease -Folder $successorLatest -Package $successorBytes
    $mismatched = & $liveCheck $tag $emptyBefore $successorLatest
    $mismatchedText = ConvertTo-PluriBotUnwrappedText ($mismatched.StandardError + $mismatched.StandardOutput)
    Assert-PluriBotTrue ($mismatched.ExitCode -ne 0 -and $mismatched.StandardOutput.Contains('live check fail:') -and $mismatched.StandardOutput.Contains('"outcome":"current"') -and $mismatched.StandardOutput.Contains("`"tag`":`"v$successorPair`"") -and $mismatchedText.Contains("The live check of $tag failed: stop the release")) "The wrapper did not stop the release over a current report of another release: $mismatchedText"
}

Invoke-PluriBotCase 'publication a tag''s workflow leaves its release a draft, and only the approved publish workflow publishes it' {
    # The workflows run on GitHub, so the case reads what they run: the tag's workflow creates a draft and never publishes, and the one
    # command that publishes a draft runs only in the publish workflow, which only a dispatch starts and whose runs share one concurrency group.
    $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $read = { param($Name) [IO.File]::ReadAllText((Join-Path $repository $Name)) }
    $release = & $read '.github\workflows\release.yml'
    $publish = & $read '.github\workflows\publish.yml'
    Assert-PluriBotTrue ($release.Contains("push:`r`n    tags:") -and -not $release.Contains('workflow_dispatch') -and $release.Contains('./tools/Test-Publication.ps1') -and $release.Contains('./tools/New-DraftRelease.ps1') -and -not $release.Contains('Publish-Draft')) 'The tag''s workflow does not build, check and draft only.'
    Assert-PluriBotTrue ($publish.Contains("workflow_dispatch:") -and -not $publish.Contains('push:') -and $publish.Contains("concurrency:`r`n  group: dlss5-bot-publication`r`n  cancel-in-progress: false") -and $publish.Contains('./tools/Publish-Draft.ps1')) 'The publish workflow is not dispatched alone in its concurrency group.'
    Assert-PluriBotTrue ((& $read 'tools\New-DraftRelease.ps1').Contains(' --draft --verify-tag ')) 'The draft step does not create a draft.'
    $publishing = @(Get-ChildItem -LiteralPath (Join-Path $repository 'tools') -Filter '*.ps1' -File | Where-Object { [IO.File]::ReadAllText($_.FullName).Contains('--draft=false') } | ForEach-Object { $_.Name })
    Assert-PluriBotEqual ($publishing -join ',') 'Publish-Draft.ps1' 'A tool other than the publish workflow''s publishes a draft.'
    # The publish step reruns the checks on the draft's own asset before it publishes.
    $draft = & $read 'tools\Publish-Draft.ps1'
    Assert-PluriBotTrue ($draft.IndexOf('Test-Publication.ps1', [StringComparison]::Ordinal) -ge 0 -and $draft.IndexOf('Test-Publication.ps1', [StringComparison]::Ordinal) -lt $draft.IndexOf('--draft=false', [StringComparison]::Ordinal)) 'The publish step does not rerun the checks before it publishes.'
}

Invoke-PluriBotCase 'publication draft step creates a draft only when the listing shows none, completes an incomplete draft and stops over an unknown or conflicting release' {
    # Each run is the release workflow's draft step, first or rerun, with the stub answering the release listing in the state the row names.
    $fixture = New-Dlss5ReleaseToolsFixture -Name 'publication-draft-step' -Package $script:PackageUtf8.GetBytes("draft step package`r`n")
    $tag = $fixture.Tag
    $other = Join-Path $fixture.Root 'other.cmd'
    [IO.File]::WriteAllBytes($other, $script:PackageUtf8.GetBytes("another build`r`n"))
    $names = @('DLSS5-Bot.cmd', 'DLSS5-Bot.cmd.sha256')
    $listing = '^api --paginate --slurp repos/astenlund/DLSS5-Bot/releases'
    $listed = { param([object[]]$Releases) @{ match = $listing; stdout = (New-Dlss5ReleaseListingAnswer -Releases $Releases) } }
    $built = @{ 'DLSS5-Bot.cmd' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd'); 'DLSS5-Bot.cmd.sha256' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd.sha256') }
    $succeed = @(@{ match = '^release (create|upload) ' }, @{ match = '^release download '; files = $built })
    $run = { param([object[]]$Rules) Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'New-DraftRelease.ps1' -Arguments @('-Tag', $tag, '-BuildDirectory', $fixture.Build) -Rules $Rules }
    $writes = { param($Result) @($Result.Calls | Where-Object { $_ -match '^release (create|upload) ' }) }
    # A listing that cannot be read is no evidence that the tag has no release, so the step creates nothing.
    $unknown = & $run (@(@{ match = $listing; exit = 1 }) + $succeed)
    Assert-PluriBotTrue ($unknown.ExitCode -ne 0 -and $unknown.Text.Contains("so whether $tag already has a draft is unknown; nothing was created")) "The draft step did not stop over an unreadable listing: $($unknown.Text)"
    Assert-PluriBotEqual ((& $writes $unknown) -join ' | ') '' 'The draft step wrote to GitHub after an unreadable listing.'
    # No release with the tag: the first run creates the draft with both files.
    $first = & $run (@(& $listed @([pscustomobject]@{ tag = 'v0-9'; draft = $false; assets = $names })) + $succeed)
    $created = @(& $writes $first)
    Assert-PluriBotTrue ($first.ExitCode -eq 0 -and $first.Text.Contains("created the draft $tag")) "The draft step did not create the draft: $($first.Text)"
    Assert-PluriBotTrue ($created.Count -eq 1 -and $created[0].StartsWith("release create $tag ", [StringComparison]::Ordinal) -and $created[0].Contains(' --draft --verify-tag ')) "The draft step did not create one draft: $($created -join ' | ')"
    # A draft that holds both built files is kept as it is.
    $kept = & $run (@(& $listed @([pscustomobject]@{ tag = $tag; draft = $true; assets = $names })) + $succeed)
    Assert-PluriBotTrue ($kept.ExitCode -eq 0 -and $kept.Text.Contains("the draft $tag holds this build")) "The rerun did not keep the complete draft: $($kept.Text)"
    Assert-PluriBotEqual ((& $writes $kept) -join ' | ') '' 'The rerun wrote to a complete draft.'
    # A draft whose checksum upload failed gets that file, and only that file, before the comparison.
    $completed = & $run (@(& $listed @([pscustomobject]@{ tag = $tag; draft = $true; assets = @('DLSS5-Bot.cmd') })) + $succeed)
    $uploads = @(& $writes $completed)
    Assert-PluriBotTrue ($completed.ExitCode -eq 0 -and $completed.Text.Contains("uploaded DLSS5-Bot.cmd.sha256 to the draft $tag") -and $completed.Text.Contains("the draft $tag holds this build")) "The rerun did not complete the draft: $($completed.Text)"
    Assert-PluriBotTrue ($uploads.Count -eq 1 -and $uploads[0].StartsWith("release upload $tag ", [StringComparison]::Ordinal) -and $uploads[0].Contains('DLSS5-Bot.cmd.sha256 --repo ') -and -not $uploads[0].Contains('--clobber')) "The rerun did not upload the missing checksum alone: $($uploads -join ' | ')"
    # A failed upload of the missing file stops the run before the draft's assets are read.
    $unuploaded = & $run (@((& $listed @([pscustomobject]@{ tag = $tag; draft = $true; assets = @('DLSS5-Bot.cmd') })), @{ match = '^release upload '; exit = 1 }) + $succeed)
    Assert-PluriBotTrue ($unuploaded.ExitCode -ne 0 -and $unuploaded.Text.Contains("Uploading DLSS5-Bot.cmd.sha256 to the draft $tag failed.")) "The rerun did not stop over a failed upload: $($unuploaded.Text)"
    Assert-PluriBotEqual (@($unuploaded.Calls | Where-Object { $_ -match '^release (create|download) ' }) -join ' | ') '' 'The rerun went on after a failed upload.'
    # A draft holding another package stops with the advice to remove it.
    $foreign = & $run @((& $listed @([pscustomobject]@{ tag = $tag; draft = $true; assets = $names })), @{ match = '^release download '; files = @{ 'DLSS5-Bot.cmd' = $other; 'DLSS5-Bot.cmd.sha256' = $built['DLSS5-Bot.cmd.sha256'] } })
    Assert-PluriBotTrue ($foreign.ExitCode -ne 0 -and $foreign.Text.Contains("The draft $tag holds another DLSS5-Bot.cmd than this build; remove the draft")) "The rerun did not stop over another package: $($foreign.Text)"
    # Two releases with the tag, or a published one, stop before anything is read or written.
    $twice = & $run (@(& $listed @([pscustomobject]@{ tag = $tag; draft = $true; assets = $names }, [pscustomobject]@{ tag = $tag; draft = $true; assets = @() })) + $succeed)
    Assert-PluriBotTrue ($twice.ExitCode -ne 0 -and $twice.Text.Contains("2 releases carry the tag $tag")) "The rerun did not stop over two drafts: $($twice.Text)"
    $published = & $run (@(& $listed @([pscustomobject]@{ tag = $tag; draft = $false; assets = $names })) + $succeed)
    Assert-PluriBotTrue ($published.ExitCode -ne 0 -and $published.Text.Contains("Release $tag is already published.")) "The rerun did not stop over a published release: $($published.Text)"
    foreach ($result in @($twice, $published)) { Assert-PluriBotEqual (@($result.Calls | Where-Object { $_.StartsWith('release ', [StringComparison]::Ordinal) }) -join ' | ') '' 'The draft step touched a release it stopped over.' }
}

Invoke-PluriBotCase 'publication publish step never publishes a draft whose publication checks refuse' {
    # The publish workflow's step on a draft holding the reviewed package, with the real publication checks, which refuse because the stub
    # cannot list the releases; then with the checks replaced by a passing stand-in, to show that the same fixture otherwise publishes.
    $fixture = New-Dlss5ReleaseToolsFixture -Name 'publication-publish-step' -Package $script:ReleaseBytes -Engine ([int]$script:ReleaseIdentity.Version) -Mission ([int]$script:ReleaseIdentity.MissionVersion) -EngineSha256 $script:ReleaseIdentity.EngineSha256 -MissionSha256 $script:ReleaseIdentity.MissionSha256
    $tag = $fixture.Tag
    $draft = @(
        @{ match = "^release view $tag "; stdout = '{"isDraft":true}' }
        @{ match = "^release download $tag "; files = @{ 'DLSS5-Bot.cmd' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd'); 'DLSS5-Bot.cmd.sha256' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd.sha256') } }
        @{ match = '^api --paginate --slurp '; exit = 1 }
        @{ match = "^release edit $tag " }
        @{ match = '^api repos/astenlund/DLSS5-Bot/releases/latest '; stdout = $tag }
    )
    $edits = { param($Result) @($Result.Calls | Where-Object { $_.StartsWith('release edit ', [StringComparison]::Ordinal) }) }
    $refused = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Publish-Draft.ps1' -Arguments @('-Tag', $tag) -Rules $draft
    Assert-PluriBotTrue ($refused.ExitCode -ne 0 -and $refused.Text.Contains("REFUSED DLSS5-Bot's release listing could not be read.") -and $refused.Text.Contains("The publication checks refused $tag.")) "The publish step did not stop when the checks refused for the unreadable listing: $($refused.Text)"
    Assert-PluriBotEqual ((& $edits $refused) -join ' | ') '' 'The publish step published a draft whose checks refused.'
    [IO.File]::WriteAllText((Join-Path $fixture.Root 'tools\Test-Publication.ps1'), "'PUBLICATION CHECKS PASSED (stand-in)'`r`nexit 0`r`n", [Text.ASCIIEncoding]::new())
    $published = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Publish-Draft.ps1' -Arguments @('-Tag', $tag) -Rules $draft
    $edited = @(& $edits $published)
    Assert-PluriBotTrue ($published.ExitCode -eq 0 -and $published.Text.Contains("published $tag as the latest release")) "The publish step did not publish after passing checks: $($published.Text)"
    Assert-PluriBotTrue ($edited.Count -eq 1 -and $edited[0].Contains('--draft=false --latest')) "The publish step did not publish the draft once: $($edited -join ' | ')"
}

Invoke-PluriBotCase 'publication readback retry keeps a passing record unless GitHub contradicts it, and keeps the run a retry did not start' {
    # Tools/Publish-Release.ps1 as the author runs it after approval, first on a draft and then as retries on the published release, with
    # its records in a fixture folder.
    $fixture = New-Dlss5ReleaseToolsFixture -Name 'publication-readback-retry' -Package $script:PackageUtf8.GetBytes("readback package`r`n")
    $tag = $fixture.Tag
    $records = Join-Path $fixture.Root 'release-records'
    $publication = Join-Path $records ($tag + '\publication.json')
    $runUrl = 'https://github.com/astenlund/DLSS5-Bot/actions/runs/4242'
    $published = @{ match = "^release view $tag "; stdout = '{"isDraft":false,"isPrerelease":false}' }
    $latest = { param([string]$Answer) @{ match = '^api repos/astenlund/DLSS5-Bot/releases/latest '; stdout = $Answer } }
    $assets = @{ match = "^release download $tag "; files = @{ 'DLSS5-Bot.cmd' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd'); 'DLSS5-Bot.cmd.sha256' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd.sha256') } }
    # Every run of the case makes one anonymous read, which the local endpoint answers with this release.
    $endpoint = Start-Dlss5LatestEndpoint -Answers @(1..7 | ForEach-Object { @{ status = 200; body = ('{"tag_name":"' + $tag + '"}') } })
    $samples = { (Read-Dlss5AnonymousSamples -Path (Join-Path $records ($tag + '\anonymous-latest.jsonl'))).Count }
    $run = { param([object[]]$Rules) Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Publish-Release.ps1' -Arguments @('-Tag', $tag, '-RecordsRoot', $records, '-AnonymousApiRoot', $endpoint.Root) -Rules $Rules }
    $recorded = { [IO.File]::ReadAllText($publication) | ConvertFrom-Json -AsHashtable -DateKind String }
    try {
        # The first run dispatches the publish workflow on the draft, watches it and reads the published release back.
        $first = & $run @(
            @{ match = "^release view $tag "; times = 1; stdout = '{"isDraft":true,"isPrerelease":false}' }
            $published
            @{ match = '^api repos/astenlund/DLSS5-Bot/actions/workflows/publish.yml/dispatches -X POST '; stdout = ('{"workflow_run_id":4242,"html_url":"' + $runUrl + '"}') }
            @{ match = '^run watch 4242 ' }
            (& $latest $tag)
            $assets
        )
        $passed = & $recorded
        Assert-PluriBotTrue ($first.ExitCode -eq 0 -and $passed['readback'] -ceq 'pass' -and $passed['run'] -ceq $runUrl -and $passed['workflow'] -ceq 'pass') "The first run did not record a passing readback of its run: $($first.Text)"
        $passedBytes = [IO.File]::ReadAllBytes($publication)
        # A retry that GitHub does not answer, at the latest-release read or at the download, leaves the passing record as it was.
        $rows = @(
            , @('latest', @($published, @{ match = '^api repos/astenlund/DLSS5-Bot/releases/latest '; exit = 1 }, $assets))
            , @('download', @($published, (& $latest $tag), @{ match = "^release download $tag "; exit = 1 }))
        )
        foreach ($row in $rows) {
            if ($row.Count -ne 2) { throw 'A retry row does not hold a name and its rules.' }
            $before = & $samples
            $retry = & $run $row[1]
            Assert-PluriBotTrue ($retry.ExitCode -ne 0 -and $retry.Text.Contains("readback inconclusive: kept the passing readback recorded for $tag")) "The retry with an unanswered $($row[0]) did not keep the passing record: $($retry.Text)"
            Assert-PluriBotTrue (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($publication)) -Right $passedBytes) "The retry with an unanswered $($row[0]) changed the passing record."
            # The kept record does not keep the retry's anonymous read from its own log.
            Assert-PluriBotEqual (& $samples) ($before + 1) "The retry with an unanswered $($row[0]) did not append its anonymous read."
        }
        # Bytes that differ from the reviewed package, published or already read back, contradict the passing record, so each retry starts
        # from that record and turns it into a failed readback that keeps the run.
        $other = Join-Path $fixture.Root 'other.cmd'
        [IO.File]::WriteAllBytes($other, $script:PackageUtf8.GetBytes("another build`r`n"))
        $localPackage = Join-Path $records ($tag + '\readback\DLSS5-Bot.cmd')
        $readBack = [IO.File]::ReadAllBytes($localPackage)
        $rows = @(
            , @('published package', @($published, (& $latest $tag), @{ match = "^release download $tag "; files = @{ 'DLSS5-Bot.cmd' = $other; 'DLSS5-Bot.cmd.sha256' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd.sha256') } }), 'differs from the reviewed candidate', $null)
            , @('local readback', @($published, (& $latest $tag), $assets), 'holds different bytes', $other)
        )
        foreach ($row in $rows) {
            if ($row.Count -ne 4) { throw 'A contradiction row does not hold a name, its rules, its reason and its local readback.' }
            [IO.File]::WriteAllBytes($publication, $passedBytes)
            if ($null -ne $row[3]) { [IO.File]::Copy($row[3], $localPackage, $true) }
            $stopped = & $run $row[1]
            $record = & $recorded
            [IO.File]::WriteAllBytes($localPackage, $readBack)
            Assert-PluriBotTrue ($stopped.ExitCode -ne 0 -and $stopped.Text.Contains($row[2])) "The retry did not stop over the differing $($row[0]): $($stopped.Text)"
            Assert-PluriBotTrue ($record['readback'] -ceq 'fail' -and $record['run'] -ceq $runUrl -and $record['workflow'] -ceq 'pass') "The retry over the differing $($row[0]) did not record a failed readback beside the earlier run: $(ConvertTo-Json $record -Compress)"
        }
        [IO.File]::WriteAllBytes($publication, $passedBytes)
        # An answer that names another latest release contradicts the readback, so the record fails, and it keeps the run it did not start.
        $contradicted = & $run @($published, (& $latest 'v9-9'), $assets)
        $failed = & $recorded
        Assert-PluriBotTrue ($contradicted.ExitCode -ne 0 -and $contradicted.Text.Contains("GitHub did not confirm $tag as the latest release.")) "The retry did not stop over another latest release: $($contradicted.Text)"
        Assert-PluriBotTrue ($failed['readback'] -ceq 'fail' -and $failed['latest'] -ceq 'v9-9' -and $failed['run'] -ceq $runUrl -and $failed['workflow'] -ceq 'pass') "The contradicted retry did not record a failed readback beside the earlier run: $(ConvertTo-Json $failed -Compress)"
        # A later retry that passes still names the run that published the release.
        $recovered = & $run @($published, (& $latest $tag), $assets)
        $again = & $recorded
        Assert-PluriBotTrue ($recovered.ExitCode -eq 0 -and $again['readback'] -ceq 'pass' -and $again['run'] -ceq $runUrl -and $again['workflow'] -ceq 'pass') "The passing retry lost the run that published the release: $(ConvertTo-Json $again -Compress)"
        Assert-PluriBotEqual (@($recovered.Calls | Where-Object { $_ -match '/dispatches |^run watch ' }) -join ' | ') '' 'A retry on the published release started a run.'
    }
    finally { $null = Stop-Dlss5LatestEndpoint -Endpoint $endpoint }
}

Invoke-PluriBotCase 'publication readback appends what an anonymous reader of the latest release saw, and the read never changes the readback' {
    # Tools/Publish-Release.ps1 on a published release, rerun once for each answer the anonymous read can get, with the authenticated reads
    # confirming the release, so each run is a retry after a passing readback; then one run whose authenticated read names another release.
    $fixture = New-Dlss5ReleaseToolsFixture -Name 'publication-anonymous-latest' -Package $script:PackageUtf8.GetBytes("anonymous latest package`r`n")
    $tag = $fixture.Tag
    $records = Join-Path $fixture.Root 'release-records'
    $publication = Join-Path $records ($tag + '\publication.json')
    $log = Join-Path $records ($tag + '\anonymous-latest.jsonl')
    $published = @{ match = "^release view $tag "; stdout = '{"isDraft":false,"isPrerelease":false}' }
    $latest = { param([string]$Answer) @{ match = '^api repos/astenlund/DLSS5-Bot/releases/latest '; stdout = $Answer } }
    $assets = @{ match = "^release download $tag "; files = @{ 'DLSS5-Bot.cmd' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd'); 'DLSS5-Bot.cmd.sha256' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd.sha256') } }
    # Windows takes about two seconds to refuse a connection to a closed port, so only the row that waits for a timeout gets one second.
    $run = { param([string]$Root, [object[]]$Rules, [string]$Timeout = '5') Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Publish-Release.ps1' -Arguments @('-Tag', $tag, '-RecordsRoot', $records, '-AnonymousApiRoot', $Root, '-AnonymousTimeoutSeconds', $Timeout) -Rules $Rules }
    # Each row: its name, the endpoint's answer or $null for an address nothing listens on, and the sample the read must append.
    $rows = @(
        , @('matching answer', @{ status = 200; body = ('{"tag_name":"' + $tag + '"}') }, @{ tag = $tag })
        , @('previous-release answer', @{ status = 200; body = '{"tag_name":"v0-9"}' }, @{ tag = 'v0-9' })
        , @('HTTP error', @{ status = 503; body = '' }, @{ http_status = 503 })
        , @('body without a tag name', @{ status = 200; body = '{"name":"v0-9"}' }, @{ failure = 'unparsable' })
        , @('timeout', @{ hang = $true }, @{ failure = 'timeout' })
        , @('failure without a response', $null, @{ failure = 'no-response' })
    )
    $endpoint = Start-Dlss5LatestEndpoint -Answers @($rows | Where-Object { $null -ne $_[1] } | ForEach-Object { $_[1] })
    $closed = Get-Dlss5ClosedLoopbackRoot
    try {
        foreach ($row in $rows) {
            if ($row.Count -ne 3) { throw 'An anonymous read row does not hold a name, its answer and its sample.' }
            $readback = & $run $(if ($null -eq $row[1]) { $closed } else { $endpoint.Root }) @($published, (& $latest $tag), $assets) $(if ($row[2]['failure'] -ceq 'timeout') { '1' } else { '5' })
            $record = [IO.File]::ReadAllText($publication) | ConvertFrom-Json -AsHashtable -DateKind String
            $sample = (Read-Dlss5AnonymousSamples -Path $log)[-1]
            $expected = $row[2]
            Assert-PluriBotTrue ($readback.ExitCode -eq 0 -and $record['readback'] -ceq 'pass' -and $readback.Text.Contains("readback pass: latest $tag")) "The readback with an anonymous $($row[0]) did not pass: $($readback.Text)"
            Assert-PluriBotEqual (($record.Keys | Sort-Object -CaseSensitive) -join ',') 'checksum,latest,package_sha256,readback,run,tag,workflow' "The readback with an anonymous $($row[0]) changed the fields of its record."
            Assert-PluriBotTrue ($sample['time'] -cmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[.][0-9]{3}Z$') "The anonymous $($row[0]) was appended without its UTC time: $(ConvertTo-Json $sample -Compress)"
            $name = @($expected.Keys)[0]
            Assert-PluriBotTrue ($sample.Count -eq 2 -and $sample[$name] -ceq $expected[$name]) "The anonymous $($row[0]) was appended as $(ConvertTo-Json $sample -Compress), not $(ConvertTo-Json $expected -Compress)."
            Assert-PluriBotTrue ($readback.Text.Contains("anonymous latest read: $($expected[$name])")) "The readback did not report its anonymous $($row[0]): $($readback.Text)"
        }
        # Every rerun after a passing readback appended its own sample, and none replaced an earlier one.
        $kept = Read-Dlss5AnonymousSamples -Path $log
        Assert-PluriBotEqual (@($kept | ForEach-Object { $s = $_; @($s.Keys | Where-Object { $_ -cne 'time' } | ForEach-Object { $s[$_] }) -join '' }) -join ' | ') ("$tag | v0-9 | 503 | unparsable | timeout | no-response") 'The samples of the reruns are not all kept in their order.'
    }
    finally { $requests = Stop-Dlss5LatestEndpoint -Endpoint $endpoint }
    # Each read the endpoint answered asked as the engine's reader asks, without credentials.
    Assert-PluriBotEqual $requests.Count 5 'The endpoint did not receive one anonymous read for each answer.'
    foreach ($request in $requests) {
        $lines = @($request -split "`n")
        Assert-PluriBotTrue ($lines[0] -ceq 'GET /repos/astenlund/DLSS5-Bot/releases/latest HTTP/1.1') "The anonymous read did not ask for the latest release: $($lines[0])"
        foreach ($header in @('Accept: application/vnd.github+json', 'X-GitHub-Api-Version: 2022-11-28', 'User-Agent: Pluri-Bot/1')) { Assert-PluriBotTrue ($lines -ccontains $header) "The anonymous read did not send '$header': $request" }
        Assert-PluriBotTrue (-not ($lines | Where-Object { $_ -match '^Authorization:' })) "The anonymous read sent credentials: $request"
    }
    # A readback whose authenticated read names another release fails, and its anonymous read is still appended.
    $failing = Start-Dlss5LatestEndpoint -Answers @(@{ status = 200; body = ('{"tag_name":"' + $tag + '"}') })
    try { $stopped = & $run $failing.Root @($published, (& $latest 'v0-9'), $assets) }
    finally { $null = Stop-Dlss5LatestEndpoint -Endpoint $failing }
    $record = [IO.File]::ReadAllText($publication) | ConvertFrom-Json -AsHashtable -DateKind String
    $samples = Read-Dlss5AnonymousSamples -Path $log
    Assert-PluriBotTrue ($stopped.ExitCode -ne 0 -and $stopped.Text.Contains("GitHub did not confirm $tag as the latest release.") -and $record['readback'] -ceq 'fail' -and $record['latest'] -ceq 'v0-9') "The readback did not fail over another latest release: $($stopped.Text)"
    Assert-PluriBotTrue ($samples.Count -eq 7 -and $samples[-1]['tag'] -ceq $tag) "The failed readback did not append its anonymous read: $(ConvertTo-Json $samples[-1] -Compress)"
}

Invoke-PluriBotCase 'publication publish step rereads the latest release for a while before it fails the run' {
    # Tools/Publish-Draft.ps1 with a passing stand-in for the publication checks, so the case reaches the read after the release is published.
    $fixture = New-Dlss5ReleaseToolsFixture -Name 'publication-latest-retry' -Package $script:PackageUtf8.GetBytes("latest retry package`r`n")
    $tag = $fixture.Tag
    [IO.File]::WriteAllText((Join-Path $fixture.Root 'tools\Test-Publication.ps1'), "'PUBLICATION CHECKS PASSED (stand-in)'`r`nexit 0`r`n", [Text.ASCIIEncoding]::new())
    $draft = @(
        @{ match = "^release view $tag "; stdout = '{"isDraft":true}' }
        @{ match = "^release download $tag "; files = @{ 'DLSS5-Bot.cmd' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd'); 'DLSS5-Bot.cmd.sha256' = (Join-Path $fixture.Build 'DLSS5-Bot.cmd.sha256') } }
        @{ match = "^release edit $tag " }
    )
    $latest = '^api repos/astenlund/DLSS5-Bot/releases/latest '
    $reads = { param($Result) @($Result.Calls | Where-Object { $_ -match $latest }).Count }
    $arguments = @('-Tag', $tag, '-LatestAttempts', '3', '-LatestDelaySeconds', '0')
    # A failed read and an answer that still names the previous release are followed by the answer that names this one.
    $settled = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Publish-Draft.ps1' -Arguments $arguments -Rules ($draft + @(@{ match = $latest; times = 1; exit = 1 }, @{ match = $latest; times = 1; stdout = 'v0-9' }, @{ match = $latest; stdout = $tag }))
    Assert-PluriBotTrue ($settled.ExitCode -eq 0 -and $settled.Text.Contains("published $tag as the latest release") -and (& $reads $settled) -eq 3) "The publish step did not reread the latest release until it named $($tag): $($settled.Text)"
    # The log names each read that did not confirm the release, and the success line the read that did, each with its time after the edit.
    $logged = @(
        "read 1 at [0-9]+[.][0-9] s: GitHub's latest release could not be read"
        'read 2 at [0-9]+[.][0-9] s: GitHub named v0-9 as the latest release'
        ("published $tag as the latest release, sha256 $($fixture.Sha256), confirmed by read 3 at [0-9]+[.][0-9] s after publishing")
    )
    foreach ($pattern in $logged) { Assert-PluriBotTrue ($settled.Text -match $pattern) "The publish step's log does not hold the line '$pattern': $($settled.Text)" }
    # An answer that never names this release fails the run after the attempts, saying that the release itself is published.
    $stuck = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Publish-Draft.ps1' -Arguments $arguments -Rules ($draft + @(@{ match = $latest; stdout = 'v0-9' }))
    Assert-PluriBotTrue ($stuck.ExitCode -ne 0 -and $stuck.Text.Contains("GitHub's last answer named v0-9 as the latest release, not $tag, after 3 reads. $tag itself is published.") -and (& $reads $stuck) -eq 3) "The publish step did not fail after its attempts: $($stuck.Text)"
    # Reads that all fail end the same way, saying that no read answered.
    $unanswered = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Publish-Draft.ps1' -Arguments $arguments -Rules ($draft + @(@{ match = $latest; exit = 1 }))
    Assert-PluriBotTrue ($unanswered.ExitCode -ne 0 -and $unanswered.Text.Contains("GitHub's latest release could not be read in any of 3 reads. $tag itself is published.") -and (& $reads $unanswered) -eq 3) "The publish step did not fail after its unanswered reads: $($unanswered.Text)"
}

Invoke-PluriBotCase 'publication the privacy sweep passes fixture addresses and URL user information and fails real addresses' {
    $repository = Join-Path $script:ScratchRoot 'privacy-sweep'
    $null = New-Item -ItemType Directory -Force $repository
    $null = & git -C $repository init --quiet
    Assert-PluriBotEqual $LASTEXITCODE 0 'Could not create the swept repository.'
    $terms = Join-Path $script:ScratchRoot 'privacy-sweep-terms.txt'
    [IO.File]::WriteAllText($terms, "unused-sweep-term`r`n", [Text.ASCIIEncoding]::new())
    $sweep = { Invoke-PluriBotProcessWithInput -FilePath 'pwsh' -Arguments @('-NoProfile', '-File', (Join-Path $PSScriptRoot '..\tools\Invoke-PrivacySweep.ps1'), '-TermsPath', $terms, '-Root', $repository) -InputLines @() -WorkingDirectory $repository }
    # Fixture values that the sweep passes: addresses at reserved names, and the user name of a URL.
    $fixtures = @('suite@example.invalid', 'someone@mail.example.com', 'tester@host.test', 'https://user@release-assets.githubusercontent.com/asset')
    [IO.File]::WriteAllText((Join-Path $repository 'fixtures.txt'), ($fixtures -join "`r`n"), [Text.ASCIIEncoding]::new())
    $passed = & $sweep
    Assert-PluriBotTrue ($passed.ExitCode -eq 0 -and $passed.StandardOutput.Contains('swept 1 items: 0 hits, 0 exempt')) "The sweep did not pass the fixture addresses: $($passed.StandardOutput) $($passed.StandardError)"
    # The source joins these addresses from parts, so the repository's own sweep does not find them here.
    $real = @(('name' + '@' + 'mail.se'), ('someone' + '@' + 'notexample.com'), ('https://user:secret' + '@' + 'github.com/x'))
    [IO.File]::WriteAllText((Join-Path $repository 'leak.txt'), ($real -join "`r`n"), [Text.ASCIIEncoding]::new())
    $failed = & $sweep
    Assert-PluriBotTrue ($failed.ExitCode -eq 1 -and $failed.StandardOutput.Contains('HIT leak.txt (email address, 3)') -and -not $failed.StandardOutput.Contains('HIT fixtures.txt')) "The sweep did not fail the real addresses alone: $($failed.StandardOutput) $($failed.StandardError)"
}

Invoke-PluriBotCase 'publication the privacy sweep reads commits, revisions and files when another command calls it' {
    $repository = Join-Path $script:ScratchRoot 'privacy-sweep-called'
    $null = New-Item -ItemType Directory -Force $repository
    [void](Invoke-PluriBotGit -Repository $repository init --quiet)
    [void](Invoke-PluriBotGit -Repository $repository config user.name 'Suite')
    [void](Invoke-PluriBotGit -Repository $repository config user.email 'test@example.invalid')
    $terms = Join-Path $script:ScratchRoot 'privacy-sweep-called-terms.txt'
    [IO.File]::WriteAllText($terms, "unused-sweep-term`r`n", [Text.ASCIIEncoding]::new())
    # The first commit adds an address and the second removes it, so only a sweep of the range finds it.
    $leak = Join-Path $repository 'leak.txt'
    [IO.File]::WriteAllText($leak, 'name' + '@' + 'mail.se', [Text.ASCIIEncoding]::new())
    [void](Invoke-PluriBotGit -Repository $repository add --all)
    [void](Invoke-PluriBotGit -Repository $repository commit --quiet --message 'add')
    [IO.File]::WriteAllText($leak, 'clean', [Text.ASCIIEncoding]::new())
    [void](Invoke-PluriBotGit -Repository $repository commit --quiet --all --message 'remove')
    $sweep = Join-Path $PSScriptRoot '..\tools\Invoke-PrivacySweep.ps1'
    $call = {
        param([string]$Selection)
        $command = "& '$($sweep.Replace("'", "''"))' -TermsPath '$($terms.Replace("'", "''"))' -Root '$($repository.Replace("'", "''"))' $Selection; exit `$LASTEXITCODE"
        Invoke-PluriBotProcessWithInput -FilePath 'pwsh' -Arguments @('-NoProfile', '-Command', $command) -InputLines @() -WorkingDirectory $repository
    }
    $range = & $call '-Range HEAD'
    Assert-PluriBotTrue ($range.ExitCode -eq 1 -and $range.StandardOutput -cmatch 'HIT [0-9a-f]{12} leak[.]txt \(email address, 1\)' -and $range.StandardOutput.Contains('swept 4 items: 1 hits, 0 exempt')) "The sweep of the range did not find the removed address: $($range.StandardOutput) $($range.StandardError)"
    foreach ($selection in @('-Revision HEAD', '')) {
        $clean = & $call $selection
        Assert-PluriBotTrue ($clean.ExitCode -eq 0 -and $clean.StandardOutput.Contains('swept 1 items: 0 hits, 0 exempt')) "The sweep with '$selection' did not pass: $($clean.StandardOutput) $($clean.StandardError)"
    }
}

Invoke-PluriBotCase 'publication launch evidence takes the comparison or the candidate''s own passing probe records, and an unclassified helper of a compared function or a probe, or a missing compared function, stops the comparison' {
    $folder = Join-Path $script:ScratchRoot 'launch-evidence'
    $null = New-Item -ItemType Directory -Force $folder
    $utf8 = [Text.UTF8Encoding]::new($false)
    $text = $utf8.GetString($script:CandidateBytes)
    $start = 'return [Diagnostics.Process]::Start($Info)'
    Assert-PluriBotEqual ([regex]::Matches($text, [regex]::Escape($start)).Count) 1 'The package does not hold the start of Start-PluriBotAgentProcess exactly once.'
    $write = {
        param([string]$Name, [string]$Content)
        $path = Join-Path $folder $Name
        [IO.File]::WriteAllText($path, $Content, $utf8)

        return $path
    }
    $baseline = & $write 'baseline.cmd' $text
    $changed = & $write 'changed.cmd' $text.Replace($start, $start + ' # changed launch')
    $definition = 'function Start-PluriBotAgentProcess {'
    $drift = & $write 'drift.cmd' $text.Replace($definition, "function Get-PluriBotSuiteDriftHelper { }`r`n`r`n$definition").Replace($start, "`$null = Get-PluriBotSuiteDriftHelper`r`n    $start")
    $sha256 = { param([string]$Path) [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Path))) }
    $probes = Join-Path $folder 'probes'
    $null = New-Item -ItemType Directory -Force $probes
    $record = {
        param([string]$Name, [hashtable]$Fields)
        [IO.File]::WriteAllText((Join-Path $probes $Name), (ConvertTo-Json -InputObject $Fields -Depth 4), $utf8)
    }
    $passingAccount = { param([string]$Sha) @{ candidate_sha256 = $Sha; routes = @(@{ route = 'direct' }, @{ route = 'cmd shim' }); contract_matches_engine = $true } }
    $cell = { param([string]$Answer) @{ host = 'claude'; mode = 'auto'; exit_code = 0; answer = $Answer } }

    # Unchanged launch functions carry the earlier probe records forward without reading any.
    $same = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $baseline -ProbeDirectory $probes
    Assert-PluriBotTrue ($same.Passed -and ($same.Lines -join ' ').Contains('carry forward')) "Unchanged launch functions did not pass: $($same.Lines -join ' | ')"
    # A changed launch function without probe records of the candidate fails, naming both probes.
    $bare = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $changed -ProbeDirectory $probes
    $bareText = $bare.Lines -join ' | '
    Assert-PluriBotTrue (-not $bare.Passed -and $bareText.Contains('changed from the baseline: Start-PluriBotAgentProcess') -and $bareText.Contains('tools/Probe-AccountCheck.ps1 has no record') -and $bareText.Contains('tools/Probe-ApprovalModes.ps1 has no record')) "A launch change without probe records did not fail naming both probes: $bareText"
    # Passing records of another package do not count.
    & $record 'probe-account-20990101T000000Z.json' (& $passingAccount ('0' * 64))
    & $record 'probe-approval-20990101T000000Z.json' @{ candidate_sha256 = ('0' * 64); cells = @((& $cell 'y')) }
    $other = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $changed -ProbeDirectory $probes
    Assert-PluriBotTrue (-not $other.Passed -and ($other.Lines -join ' ').Contains('tools/Probe-AccountCheck.ps1 has no record')) "Probe records of another package stood in for the candidate's: $($other.Lines -join ' | ')"
    # Passing records of the candidate stand in for the comparison, and the evidence names them.
    $candidateSha = & $sha256 $changed
    & $record 'probe-account-20990102T000000Z.json' (& $passingAccount $candidateSha)
    & $record 'probe-approval-20990102T000000Z.json' @{ candidate_sha256 = $candidateSha; cells = @((& $cell 'y'), (& $cell ' Y ')) }
    $probed = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $changed -ProbeDirectory $probes
    $probedText = $probed.Lines -join ' | '
    Assert-PluriBotTrue ($probed.Passed -and $probedText.Contains('probe-account-20990102T000000Z.json') -and $probedText.Contains('probe-approval-20990102T000000Z.json')) "Passing probe records of the candidate did not stand in for the comparison: $probedText"
    # A later failed rerun decides over the earlier pass: a cell answered otherwise, and an account check whose output the parser refused.
    & $record 'probe-approval-20990103T000000Z.json' @{ candidate_sha256 = $candidateSha; cells = @((& $cell 'y'), (& $cell 'n: no auto mode shown')) }
    & $record 'probe-account-20990103T000000Z.json' @{ candidate_sha256 = $candidateSha; routes = @(@{ route = 'direct' }); contract_matches_engine = $false }
    $failed = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $changed -ProbeDirectory $probes
    $failedText = $failed.Lines -join ' | '
    Assert-PluriBotTrue (-not $failed.Passed -and $failedText.Contains('tools/Probe-AccountCheck.ps1 does not pass on the candidate') -and $failedText.Contains('tools/Probe-ApprovalModes.ps1 does not pass on the candidate') -and $failedText.Contains('answered y')) "A failed probe rerun did not fail the evidence: $failedText"
    # A host that is not installed leaves a cell without an exit code, which fails the approval record.
    & $record 'probe-account-20990104T000000Z.json' (& $passingAccount $candidateSha)
    & $record 'probe-approval-20990104T000000Z.json' @{ candidate_sha256 = $candidateSha; cells = @((& $cell 'y'), @{ host = 'codex'; mode = 'auto'; result = 'host not installed' }) }
    $absentHost = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $changed -ProbeDirectory $probes
    Assert-PluriBotTrue (-not $absentHost.Passed -and ($absentHost.Lines -join ' ').Contains('tools/Probe-ApprovalModes.ps1 does not pass on the candidate')) "An approval record with a host not installed passed: $($absentHost.Lines -join ' | ')"
    # A newer record that cannot be read, as an interrupted probe write leaves a truncated or empty file, decides over an earlier pass, because
    # the outcome of its run is unknown.
    & $record 'probe-approval-20990104T000001Z.json' @{ candidate_sha256 = $candidateSha; cells = @((& $cell 'y')) }
    $recovered = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $changed -ProbeDirectory $probes
    Assert-PluriBotTrue $recovered.Passed "A passing rerun did not settle the evidence: $($recovered.Lines -join ' | ')"
    [IO.File]::WriteAllText((Join-Path $probes 'probe-approval-20990104T000002Z.json'), '{"candidate_sha256":', $utf8)
    [IO.File]::WriteAllText((Join-Path $probes 'probe-account-20990104T000002Z.json'), '', $utf8)
    $unreadable = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $changed -ProbeDirectory $probes
    $unreadableText = $unreadable.Lines -join ' | '
    Assert-PluriBotTrue (-not $unreadable.Passed -and $unreadableText.Contains('probe-approval-20990104T000002Z.json') -and $unreadableText.Contains('probe-account-20990104T000002Z.json') -and $unreadableText.Contains('could not be read')) "An unreadable newer probe record let an earlier pass decide: $unreadableText"
    # A compared function that calls an unclassified payload function stops the comparison, and passing records of that package do not help.
    $driftSha = & $sha256 $drift
    & $record 'probe-account-20990105T000000Z.json' (& $passingAccount $driftSha)
    & $record 'probe-approval-20990105T000000Z.json' @{ candidate_sha256 = $driftSha; cells = @((& $cell 'y')) }
    $unclassified = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $drift -ProbeDirectory $probes
    $unclassifiedText = ConvertTo-PluriBotUnwrappedText ($unclassified.Lines -join "`n")
    Assert-PluriBotTrue (-not $unclassified.Passed -and $unclassifiedText.Contains('Get-PluriBotSuiteDriftHelper (called by Start-PluriBotAgentProcess)') -and $unclassifiedText.Contains('could not decide')) "An unclassified helper did not stop the comparison: $unclassifiedText"
    # A candidate that no longer defines a compared function stops the comparison, as a release that renames or removes a launch function
    # would, and passing records of that package do not help.
    $renamed = & $write 'renamed.cmd' $text.Replace($definition, 'function Start-PluriBotSuiteRenamedProcess {')
    $renamedSha = & $sha256 $renamed
    & $record 'probe-account-20990106T000000Z.json' (& $passingAccount $renamedSha)
    & $record 'probe-approval-20990106T000000Z.json' @{ candidate_sha256 = $renamedSha; cells = @((& $cell 'y')) }
    $absent = Test-Dlss5LaunchEvidence -Baseline $baseline -Candidate $renamed -ProbeDirectory $probes
    $absentText = ConvertTo-PluriBotUnwrappedText ($absent.Lines -join "`n")
    Assert-PluriBotTrue (-not $absent.Passed -and $absentText.Contains('does not define these compared host launch functions') -and $absentText.Contains('Start-PluriBotAgentProcess') -and $absentText.Contains('could not decide')) "A missing compared function did not stop the comparison: $absentText"
    # A payload function that a probe calls stops the comparison until the tool classifies it. The comparison reads the probes beside
    # itself, so a copy of it runs beside probe copies, one of which calls a helper the fixture payload defines.
    $tools = Join-Path $folder 'tools'
    $null = New-Item -ItemType Directory -Force $tools
    foreach ($name in @('Compare-LaunchFunctions.ps1', 'Probe-AccountCheck.ps1', 'Probe-ApprovalModes.ps1')) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot "..\tools\$name") -Destination (Join-Path $tools $name) }
    $probeCopy = Join-Path $tools 'Probe-AccountCheck.ps1'
    [IO.File]::WriteAllText($probeCopy, [IO.File]::ReadAllText($probeCopy) + "`$null = Get-PluriBotSuiteProbeHelper`r`n", $utf8)
    $probeDrift = & $write 'probe-drift.cmd' $text.Replace($definition, "function Get-PluriBotSuiteProbeHelper { }`r`n`r`n$definition")
    $compared = Invoke-PluriBotProcessWithInput -FilePath 'pwsh' -Arguments @('-NoProfile', '-File', (Join-Path $tools 'Compare-LaunchFunctions.ps1'), '-Baseline', $baseline, '-Candidate', $probeDrift) -InputLines @()
    $comparedText = ConvertTo-PluriBotUnwrappedText ($compared.StandardOutput + $compared.StandardError)
    Assert-PluriBotTrue ($compared.ExitCode -notin @(0, 3) -and $comparedText.Contains('neither compared nor exempt') -and $comparedText.Contains('Get-PluriBotSuiteProbeHelper (called by Probe-AccountCheck.ps1)')) "A payload function that a probe calls did not stop the comparison: exit $($compared.ExitCode), $comparedText"
}

function Invoke-Dlss5PromptTool {
    param([Parameter(Mandatory)][string]$Script, [Parameter(Mandatory)][string[]]$Arguments)

    # Runs a prompt parity tool in a process of its own and returns its exit code and its unwrapped output, errors included.
    $result = Invoke-PluriBotProcessWithInput -FilePath 'pwsh' -Arguments (@('-NoProfile', '-File', $Script) + $Arguments) -InputLines @()

    return [pscustomobject]@{ ExitCode = $result.ExitCode; Text = (ConvertTo-PluriBotUnwrappedText ($result.StandardOutput + $result.StandardError)) }
}

Invoke-PluriBotCase 'publication prompt parity reverses an added or a removed instruction file by its whole-file change, and refuses one the candidate contradicts' {
    $folder = Join-Path $script:ScratchRoot 'prompt-parity-files'
    $null = New-Item -ItemType Directory -Force $folder
    $utf8 = [Text.UTF8Encoding]::new($false)
    $newline = [string][char]13 + [char]10
    $mission = $utf8.GetString([byte[]](Get-PluriBotBootstrapIdentity -Bytes $script:CandidateBytes).MissionFiles['MISSION.md'])
    $listed = '  - {{instruction:bootstrap-changes}}' + $newline + '    Trigger: before proposing, building, or adopting a bootstrap change.' + $newline
    Assert-PluriBotEqual ([regex]::Matches($mission, [regex]::Escape($listed)).Count) 1 'The candidate''s MISSION.md does not list bootstrap-changes exactly once.'
    # A release that adds an instruction file also lists it in MISSION.md, so each case records that edit beside the whole-file change.
    $extended = $listed + '  - {{instruction:suite-extra}}' + $newline + '    Trigger: when the suite asks for it.' + $newline
    $extra = 'Suite instruction text.' + $newline + 'Its second line.' + $newline
    $plain = Join-Path $folder 'plain.cmd'
    $added = Join-Path $folder 'added.cmd'
    [IO.File]::WriteAllBytes($plain, $script:CandidateBytes)
    [IO.File]::WriteAllBytes($added, (New-PluriBotPackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'MISSION.md' = $utf8.GetBytes($mission.Replace($listed, $extended)); 'INSTRUCTIONS.suite-extra.md' = $utf8.GetBytes($extra) })))
    $lf = [string][char]10
    $listing = [ordered]@{ where = 'MISSION.md lists suite-extra'; file = 'MISSION.md'; before = $listed.Replace($newline, $lf); after = $extended.Replace($newline, $lf) }
    $unlisting = [ordered]@{ where = 'MISSION.md no longer lists suite-extra'; file = 'MISSION.md'; before = $extended.Replace($newline, $lf); after = $listed.Replace($newline, $lf) }
    $parity = Join-Path $PSScriptRoot '..\tools\Compare-PromptParity.ps1'
    $compare = {
        param([string]$Name, [string]$Baseline, [string]$Candidate, [object[]]$Pairs)
        $path = Join-Path $folder ($Name + '.json')
        [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject ([ordered]@{ pairs = $Pairs }) -Depth 4), $utf8)

        return Invoke-Dlss5PromptTool -Script $parity -Arguments @('-Baseline', $Baseline, '-Candidate', $Candidate, '-PairsFile', $path)
    }

    # Without its whole-file change, an added file is rendered by the candidate alone, and a removed file leaves the restored listing naming a
    # file the candidate lacks.
    $addedBare = & $compare 'added-bare' $plain $added @($listing)
    Assert-PluriBotTrue ($addedBare.ExitCode -ne 0 -and $addedBare.Text.Contains('FAIL file|INSTRUCTIONS.suite-extra.md is rendered by only one release')) "An added file without its whole-file change did not fail as rendered by one release: $($addedBare.Text)"
    $removedBare = & $compare 'removed-bare' $added $plain @($unlisting)
    Assert-PluriBotTrue ($removedBare.ExitCode -ne 0 -and $removedBare.Text.Contains('names a missing instruction file: instruction:suite-extra')) "A removed file without its whole-file change did not fail on the missing instruction file: $($removedBare.Text)"
    # With it, the candidate renders with the baseline's files and both releases match.
    $addedWhole = & $compare 'added-whole' $plain $added @($listing, [ordered]@{ where = 'adds suite-extra'; file = 'INSTRUCTIONS.suite-extra.md'; change = 'added'; after = $extra })
    Assert-PluriBotTrue ($addedWhole.ExitCode -eq 0 -and $addedWhole.Text.Contains('ALL PARITY CHECKS PASSED') -and $addedWhole.Text.Contains('PASS file|INSTRUCTIONS.bootstrap-changes.md')) "An added file with its whole-file change did not pass: $($addedWhole.Text)"
    $removedWhole = & $compare 'removed-whole' $added $plain @($unlisting, [ordered]@{ where = 'removes suite-extra'; file = 'INSTRUCTIONS.suite-extra.md'; change = 'removed'; before = $extra })
    Assert-PluriBotTrue ($removedWhole.ExitCode -eq 0 -and $removedWhole.Text.Contains('ALL PARITY CHECKS PASSED') -and $removedWhole.Text.Contains('PASS file|INSTRUCTIONS.suite-extra.md')) "A removed file with its whole-file change did not pass: $($removedWhole.Text)"
    # A whole-file change that the candidate contradicts refuses the render instead of passing parity.
    $otherText = & $compare 'added-other' $plain $added @($listing, [ordered]@{ where = 'adds suite-extra'; file = 'INSTRUCTIONS.suite-extra.md'; change = 'added'; after = ('Other text.' + $newline) })
    Assert-PluriBotTrue ($otherText.ExitCode -ne 0 -and $otherText.Text.Contains('adds INSTRUCTIONS.suite-extra.md with other text than the candidate holds')) "An added file with other text than the record's passed: $($otherText.Text)"
    $stillHeld = & $compare 'removed-held' $added $added @([ordered]@{ where = 'removes suite-extra'; file = 'INSTRUCTIONS.suite-extra.md'; change = 'removed'; before = $extra })
    Assert-PluriBotTrue ($stillHeld.ExitCode -ne 0 -and $stillHeld.Text.Contains('removes INSTRUCTIONS.suite-extra.md, but the candidate still holds it')) "A removed file that the candidate still holds passed: $($stillHeld.Text)"
}

Invoke-PluriBotCase 'publication prompt changes carry an added or a removed instruction file whole from the side that holds it, and refuse a change the baseline or the working tree contradicts' {
    # The writer takes its repository from its own location, so the case runs a copy of the tools in a scratch repository with a baseline tag.
    $root = Join-Path $script:ScratchRoot 'prompt-changes-writer'
    $mission = Join-Path $root 'mission-dlss5'
    $null = New-Item -ItemType Directory -Force (Join-Path $root 'records\releases'), $mission
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\tools') -Destination $root -Recurse -Force
    $utf8 = [Text.UTF8Encoding]::new($false)
    $newline = [string][char]13 + [char]10
    $lf = [string][char]10
    $write = { param([string]$Name, [string]$Text) [IO.File]::WriteAllText((Join-Path $mission $Name), $Text, $utf8) }
    $gone = 'Gone instruction.' + $newline + 'Its second line.' + $newline
    $fresh = 'Fresh instruction.' + $newline
    & $write 'MISSION.md' ('@@template' + $newline + 'start' + $newline + '  - {{instruction:gone}}' + $newline + 'end' + $newline)
    & $write 'INSTRUCTIONS.kept.md' ('Kept instruction.' + $newline)
    & $write 'INSTRUCTIONS.gone.md' $gone
    [void](Invoke-PluriBotGit -Repository $root init)
    [void](Invoke-PluriBotGit -Repository $root config user.name 'DLSS5 Tests')
    [void](Invoke-PluriBotGit -Repository $root config user.email 'test@example.invalid')
    [void](Invoke-PluriBotGit -Repository $root config core.autocrlf false)
    [void](Invoke-PluriBotGit -Repository $root add -- 'mission-dlss5')
    [void](Invoke-PluriBotGit -Repository $root commit -m 'test: baseline mission')
    [void](Invoke-PluriBotGit -Repository $root tag 'v1-1')
    Remove-Item -LiteralPath (Join-Path $mission 'INSTRUCTIONS.gone.md')
    & $write 'INSTRUCTIONS.fresh.md' $fresh
    & $write 'MISSION.md' ('@@template' + $newline + 'start' + $newline + '  - {{instruction:fresh}}' + $newline + 'end' + $newline)
    $candidate = New-Dlss5PublicationCandidate -Engine 1 -Mission 2
    $baseline = [ordered]@{ source = 'release'; tag = 'v1-1'; sha256 = ('b' * 64) }
    $predecessor = [ordered]@{ tag = 'v1-1'; sha256 = ('b' * 64) }
    $output = Join-Path $root 'prompt-changes.json'
    $run = {
        param([object[]]$Changes)
        $text = New-Dlss5ReleaseRecordText -Candidate $candidate -Fields @{ baseline = $baseline; interop_predecessor = $predecessor; prompt_changes = $Changes }
        [IO.File]::WriteAllText((Join-Path $root 'records\releases\v1-2.json'), $text, $utf8)

        return Invoke-Dlss5PromptTool -Script (Join-Path $root 'tools\Write-PromptChanges.ps1') -Arguments @('-Tag', 'v1-2', '-Output', $output)
    }

    $written = & $run @(
        [ordered]@{ where = 'the listing names fresh'; file = 'MISSION.md'; start = 'start'; end = 'end' },
        [ordered]@{ where = 'adds fresh'; file = 'INSTRUCTIONS.fresh.md'; change = 'added' },
        [ordered]@{ where = 'removes gone'; file = 'INSTRUCTIONS.gone.md'; change = 'removed' })
    Assert-PluriBotTrue ($written.ExitCode -eq 0 -and $written.Text.Contains('wrote 3 prompt changes')) "The writer did not write the three changes: $($written.Text)"
    $pairs = @((Get-Content -Raw -LiteralPath $output | ConvertFrom-Json -DateKind String).pairs)
    Assert-PluriBotEqual $pairs[0].before ('start' + $lf + '  - {{instruction:gone}}' + $lf + 'end') 'The anchored change did not cut the baseline block.'
    Assert-PluriBotEqual $pairs[0].after ('start' + $lf + '  - {{instruction:fresh}}' + $lf + 'end') 'The anchored change did not cut the working tree block.'
    Assert-PluriBotTrue ($pairs[1].change -ceq 'added' -and $pairs[1].after -ceq $fresh -and $null -eq $pairs[1].PSObject.Properties['before']) 'The added file did not carry the working tree''s whole text alone.'
    Assert-PluriBotTrue ($pairs[2].change -ceq 'removed' -and $pairs[2].before -ceq $gone -and $null -eq $pairs[2].PSObject.Properties['after']) 'The removed file did not carry the baseline''s whole text, endings included, alone.'
    foreach ($refusal in @(
        @{ Change = [ordered]@{ where = 'adds kept'; file = 'INSTRUCTIONS.kept.md'; change = 'added' }; Reason = 'adds INSTRUCTIONS.kept.md, but the baseline tag v1-1 already holds it' },
        @{ Change = [ordered]@{ where = 'removes kept'; file = 'INSTRUCTIONS.kept.md'; change = 'removed' }; Reason = 'removes INSTRUCTIONS.kept.md, but the working tree still holds it' },
        @{ Change = [ordered]@{ where = 'renames kept'; file = 'INSTRUCTIONS.kept.md'; change = 'renamed' }; Reason = 'has the change kind renamed, which is neither added nor removed' },
        @{ Change = [ordered]@{ where = 'adds the mission'; file = 'MISSION.md'; change = 'added' }; Reason = 'names MISSION.md, which is not an instruction file' },
        @{ Change = [ordered]@{ where = 'adds fresh'; file = 'INSTRUCTIONS.fresh.md'; change = 'added'; start = 'Fresh' }; Reason = 'The whole-file prompt change ''adds fresh'' takes no start' },
        @{ Change = [ordered]@{ where = 'cuts gone'; file = 'INSTRUCTIONS.gone.md'; start = 'Gone'; end = 'line.' }; Reason = 'names INSTRUCTIONS.gone.md, which the working tree does not hold' })) {
        $refused = & $run @($refusal.Change)
        Assert-PluriBotTrue ($refused.ExitCode -ne 0 -and $refused.Text.Contains($refusal.Reason)) "The writer did not refuse with '$($refusal.Reason)': $($refused.Text)"
    }
}

Invoke-PluriBotCase 'publication harness pin update takes only a commit on Pluri-Bot''s main, and writes the harness and its pin together' {
    $fixture = New-Dlss5ReleaseToolsFixture -Name 'publication-harness-pin' -Package $script:PackageUtf8.GetBytes("harness pin package`r`n")
    $tests = Join-Path $fixture.Root 'tests'
    $null = New-Item -ItemType Directory -Force $tests
    $harnessPath = Join-Path $tests 'PluriBotHarness.ps1'
    $pinPath = Join-Path $tests 'harness-pin.json'
    [IO.File]::WriteAllText($harnessPath, "'old harness'`r`n")
    [IO.File]::WriteAllText($pinPath, "{}`r`n")
    $commit = 'a' * 40
    $harness = $script:PackageUtf8.GetBytes("'new harness'`r`n")
    $compare = "^api repos/astenlund/Pluri-Bot/compare/$commit[.][.][.]main "
    $contents = "^api repos/astenlund/Pluri-Bot/contents/tests/PluriBotHarness[.]ps1[?]ref=$commit "
    $file = @{ match = $contents; stdout = [Convert]::ToBase64String($harness, [Base64FormattingOptions]::InsertLineBreaks) }
    $run = { param([string]$Name, [object[]]$Rules) Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Update-HarnessPin.ps1' -Arguments @('-Commit', $Name) -Rules $Rules }
    # Each row: its name, the commit, the stub's rules and the reason the tool gives.
    $rows = @(
        , @('an abbreviated commit', $commit.Substring(0, 7), @(), 'Not a full lowercase commit hash: aaaaaaa')
        , @('a commit GitHub does not know', $commit, @(@{ match = $compare; exit = 1 }), "Commit $commit could not be compared with main of astenlund/Pluri-Bot.")
        , @('a commit on another branch', $commit, @(@{ match = $compare; stdout = 'diverged' }, $file), "Commit $commit is not on main of astenlund/Pluri-Bot (diverged).")
        , @('a commit that main does not hold yet', $commit, @(@{ match = $compare; stdout = 'behind' }, $file), "Commit $commit is not on main of astenlund/Pluri-Bot (behind).")
        , @('a commit without the harness', $commit, @(@{ match = $compare; stdout = 'ahead' }, @{ match = $contents; exit = 1 }), "tests/PluriBotHarness.ps1 could not be read at commit $commit.")
    )
    foreach ($row in $rows) {
        $refused = & $run $row[1] $row[2]
        Assert-PluriBotTrue ($refused.ExitCode -ne 0 -and $refused.Text.Contains($row[3])) "The pin update did not refuse $($row[0]) for its reason: $($refused.Text)"
        Assert-PluriBotTrue ([IO.File]::ReadAllText($harnessPath) -ceq "'old harness'`r`n" -and [IO.File]::ReadAllText($pinPath) -ceq "{}`r`n") "The pin update refused $($row[0]) but changed the harness or its pin."
    }
    # The tool takes the harness only from Pluri-Bot. The stub would serve another repository's harness, so only the missing parameter refuses it.
    $foreignRules = @(@{ match = '^api repos/other/Pluri-Bot/compare/'; stdout = 'identical' }, @{ match = '^api repos/other/Pluri-Bot/contents/'; stdout = $file.stdout })
    $foreign = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Update-HarnessPin.ps1' -Arguments @('-Commit', $commit, '-Repository', 'other/Pluri-Bot') -Rules $foreignRules
    Assert-PluriBotTrue ($foreign.ExitCode -ne 0 -and $foreign.Text.Contains("A parameter cannot be found that matches parameter name 'Repository'.")) "The pin update did not refuse another repository: $($foreign.Text)"
    Assert-PluriBotTrue ([IO.File]::ReadAllText($harnessPath) -ceq "'old harness'`r`n" -and [IO.File]::ReadAllText($pinPath) -ceq "{}`r`n") 'The pin update took another repository''s harness or changed the pin.'
    # GitHub compares main with the commit, so a commit that main has moved past reads as ahead, and the newest one as identical.
    foreach ($status in @('ahead', 'identical')) {
        [IO.File]::WriteAllText($harnessPath, "'old harness'`r`n")
        $updated = & $run $commit @(@{ match = $compare; stdout = $status }, $file)
        Assert-PluriBotEqual $updated.ExitCode 0 "The pin update refused a commit on main ($status): $($updated.Text)"
        Assert-PluriBotTrue (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($harnessPath)) -Right $harness) "The pin update did not write the commit's harness byte for byte ($status)."
        $sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($harness))
        Assert-PluriBotEqual ([IO.File]::ReadAllText($pinPath)) "{`r`n  `"pluri_bot_commit`": `"$commit`",`r`n  `"harness_sha256`": `"$sha256`"`r`n}`r`n" 'The pin does not name the commit and the harness it wrote.'
    }
}

Invoke-PluriBotCase 'publication engine pin update refuses a superseded or unreadable release record on Pluri-Bot''s main, and pins any other engine' {
    # The stub serves the candidate's own engine form as the release, so every check but the one of the release record passes.
    $form = ConvertTo-PluriBotEngineFormBytes $script:CandidateBytes
    $sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($form))
    $fixture = New-Dlss5ReleaseToolsFixture -Name 'publication-engine-pin' -Package $script:PackageUtf8.GetBytes("engine pin package`r`n")
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\mission-dlss5') -Destination $fixture.Root -Recurse
    $download = Join-Path $fixture.Root 'download'
    $null = New-Item -ItemType Directory -Force $download
    $files = [ordered]@{ 'engine.cmd' = (Join-Path $download 'engine.cmd'); 'engine.cmd.sha256' = (Join-Path $download 'engine.cmd.sha256') }
    [IO.File]::WriteAllBytes($files['engine.cmd'], $form)
    [IO.File]::WriteAllText($files['engine.cmd.sha256'], $sha256 + "  engine.cmd`n")
    $tag = 'v' + $script:CandidateVersion
    $commit = 'a' * 40
    $release = @(@{ match = "^release download $tag "; files = $files }, @{ match = "^api repos/astenlund/Pluri-Bot/commits/$tag "; stdout = $commit })
    $record = "^api repos/astenlund/Pluri-Bot/contents/records/releases/$tag[.]json[?]ref=main$"
    $answer = {
        param([hashtable]$Fields)
        $text = ConvertTo-Json -InputObject (@{ schema = 1; tag = $tag; engine_sha256 = $sha256 } + $Fields)

        return @{ match = $record; stdout = (ConvertTo-Json -InputObject @{ content = [Convert]::ToBase64String($script:PackageUtf8.GetBytes($text), [Base64FormattingOptions]::InsertLineBreaks) }) }
    }
    $enginePath = Join-Path $fixture.Root 'engine\engine.cmd'
    $pinPath = Join-Path $fixture.Root 'engine\pin.json'
    $reset = { [IO.File]::WriteAllText($enginePath, "old engine`r`n"); [IO.File]::WriteAllText($pinPath, "{}`r`n") }
    $assertPinned = {
        param([string]$Name, $Result)
        Assert-PluriBotEqual $Result.ExitCode 0 "The pin update refused $Name`: $($Result.Text)"
        Assert-PluriBotTrue (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($enginePath)) -Right $form) "The pin update did not write the engine of $Name."
        $pin = [IO.File]::ReadAllText($pinPath) | ConvertFrom-Json
        Assert-PluriBotTrue ($pin.pluri_bot_tag -ceq $tag -and $pin.pluri_bot_commit -ceq $commit -and $pin.engine_sha256 -ceq $sha256) "The pin does not name the engine of $Name`: $($pin | ConvertTo-Json -Compress)"
    }
    $unreadable = "The release record of $tag on main of astenlund/Pluri-Bot could not be read, so whether the engine is superseded is unknown."
    # Each row: its name, the stub's answer for the record and the reason the tool gives.
    $rows = @(
        , @('a superseded engine', (& $answer @{ superseded = 'v9 fixes a defect' }), "Engine release $tag is superseded and cannot be pinned: v9 fixes a defect")
        , @('a record that cannot be fetched', @{ match = $record; exit = 1 }, $unreadable)
        , @('a record that cannot be decoded', @{ match = $record; stdout = '{"content":"not base64"}' }, $unreadable)
    )
    foreach ($row in $rows) {
        $null = & $reset
        $refused = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Update-EnginePin.ps1' -Arguments @('-Tag', $tag) -Rules ($release + $row[1])
        Assert-PluriBotTrue ($refused.ExitCode -ne 0 -and $refused.Text.Contains($row[2])) "The pin update did not refuse $($row[0]) for its reason: $($refused.Text)"
        Assert-PluriBotTrue ([IO.File]::ReadAllText($enginePath) -ceq "old engine`r`n" -and [IO.File]::ReadAllText($pinPath) -ceq "{}`r`n") "The pin update refused $($row[0]) but changed the engine or its pin."
    }
    $accepted = [ordered]@{ 'a record whose superseded is null' = @{ superseded = $null }; 'a record without superseded' = @{} }
    foreach ($name in $accepted.Keys) {
        $null = & $reset
        & $assertPinned $name (Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Update-EnginePin.ps1' -Arguments @('-Tag', $tag) -Rules ($release + (& $answer $accepted[$name])))
    }
    # Files from a folder are pinned without the network, so without the check. The stub logs every call, also one it has no rule for.
    $null = & $reset
    $local = Invoke-Dlss5ReleaseTool -Fixture $fixture -Tool 'Update-EnginePin.ps1' -Arguments @('-Tag', $tag, '-FromDirectory', $download, '-Commit', $commit) -Rules @()
    & $assertPinned 'files from a folder' $local
    Assert-PluriBotEqual @($local.Calls).Count 0 "The pin update of files from a folder called gh: $($local.Calls -join '; ')"
}
