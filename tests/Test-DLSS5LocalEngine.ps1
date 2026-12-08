# Loaded by the release suite after the release cases: a local engine's adoption into a game copy, its trust, the published mission its
# adoption records, the worker of a copy running one that stages a successor, and the Take or Keep a newer release meets on such a copy.

function Invoke-Dlss5CapturedConsole {
    param([Parameter(Mandatory=$true)][scriptblock]$Body)

    # Runs the block with the console's output and error streams captured, and returns its result with both texts.
    $priorOut = [Console]::Out
    $priorError = [Console]::Error
    $out = [IO.StringWriter]::new()
    $err = [IO.StringWriter]::new()
    try {
        [Console]::SetOut($out)
        [Console]::SetError($err)
        $result = & $Body
    }
    finally {
        [Console]::SetOut($priorOut)
        [Console]::SetError($priorError)
    }

    return [pscustomobject]@{ Result = $result; Out = $out.ToString(); Err = $err.ToString() }
}

function New-Dlss5LocalEngineStore {
    param([Parameter(Mandatory=$true)][string]$Name, [Parameter(Mandatory=$true)][byte[]]$CopyBytes, [hashtable]$Whole = $null, [hashtable]$Local = @{}, [switch]$NoEngineRecord, [hashtable]$EngineRecord = $null, [hashtable]$History = $null)

    # A game copy beside a test store that records the candidate as a verified release, so the copy's own release is the candidate's pair,
    # and its engine, unless NoEngineRecord leaves the store as one that only a local engine's launches have used or EngineRecord names others.
    # History, when given, is the mission engine history in place of the one the engine records imply.
    $root = Join-Path $script:ScratchRoot $Name
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $copyPath = Join-Path $game 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($copyPath, $CopyBytes)
    $localAppData = Join-Path $root 'localappdata'
    $store = Join-Path $localAppData 'Pluri-Bot'
    New-Item -ItemType Directory -Force $store | Out-Null
    if ($null -eq $Whole) { $Whole = @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } }
    $engine = if ($null -ne $EngineRecord) { $EngineRecord } elseif ($NoEngineRecord) { @{} } else { @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 } }
    Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole $Whole -Engine $engine -Local $Local -History $History

    return [pscustomobject]@{ Root = $root; Game = $game; Copy = $copyPath; LocalAppData = $localAppData; Store = $store }
}

function Invoke-Dlss5LocalAdoption {
    param([Parameter(Mandatory=$true)]$Store, [Parameter(Mandatory=$true)][byte[]]$CandidateBytes, [string]$TargetPath = '')

    # Adopts the candidate from a build folder in the store into the store's game copy, or the given target, in process.
    $buildFolder = Join-Path $Store.Store ('local-builds\' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $buildFolder | Out-Null
    $candidatePath = Join-Path $buildFolder 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($candidatePath, $CandidateBytes)
    $approved = (Get-PluriBotBootstrapIdentity -Bytes $CandidateBytes).Sha256
    $target = if ($TargetPath.Length -gt 0) { $TargetPath } else { $Store.Copy }

    return Invoke-Dlss5CapturedConsole { Invoke-Dlss5WithLocalAppData -Path $Store.LocalAppData -Action { Invoke-PluriBotBootstrapAdoption -CandidatePath $candidatePath -TargetPath $target -ExpectedHash $approved } }
}

function Invoke-Dlss5LocalStartup {
    param([Parameter(Mandatory=$true)]$Store, [Parameter(Mandatory=$true)][string]$EngineSha256, [object[]]$Keys = @(), [bool]$Ask = $false, $Executing = $null, [switch]$Refused)

    # Runs startup reconciliation in process for the store's game copy as a launch of the given engine, answering any question with the keys.
    # The launch runs the copy as it finds it unless the identity it started from is given, as when the copy changed after it started.
    # Refused returns the refusal's message, with what was asked before it, in place of the refusal itself.
    $saved = @{ Console = $script:PluriBotConsole; Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue) }
    try {
        $console = if ($Ask) { New-Dlss5SubstitutedConsole $Keys } else { $null }
        $script:PluriBotConsole = $console
        $script:PluriBotExecutingEngineSha256 = $EngineSha256
        $refusal = $null
        $run = $null
        try { $run = Invoke-Dlss5CapturedConsole { Invoke-Dlss5WithLocalAppData -Path $Store.LocalAppData -Action { $running = if ($null -ne $Executing) { $Executing } else { Read-PluriBotInstalledBootstrap -Path $Store.Copy -GamePath }; Invoke-PluriBotStartupReconciliation -Path $Store.Copy -Executing $running -CanAsk:$Ask } } }
        catch [IO.InvalidDataException] {
            if (-not $Refused) { throw }
            $refusal = $_.Exception.Message
            $run = [pscustomobject]@{ Result = $null; Out = ''; Err = '' }
        }
        if ($Refused -and $null -eq $refusal) { throw [InvalidOperationException]::new('Startup was expected to refuse, but returned.') }
        $run | Add-Member -NotePropertyName Refusal -NotePropertyValue $refusal
        # A question asked through the substituted console is written to it rather than to the captured console streams.
        $run | Add-Member -NotePropertyName Asked -NotePropertyValue $(if ($null -ne $console) { $console.Output -join "`n" } else { '' })

        return $run
    }
    finally { $script:PluriBotConsole = $saved.Console; $script:PluriBotExecutingEngineSha256 = $saved.Engine }
}

function New-Dlss5LocalTakeFixture {
    param([Parameter(Mandatory=$true)][string]$Name, [switch]$Unadopted, [switch]$SameEngine, [switch]$NoEngineRecord, [hashtable]$EngineRecord = $null, [switch]$LaterEngine, [string]$KeptRelease = '', [hashtable]$ExtraWhole = @{})

    # A game copy on a local engine at the candidate's release, a changed engine or, with SameEngine, the candidate's own, beside a store
    # whose records hold a newer release, its whole-file record included, and, unless the copy is unadopted, the copy's local-engine record.
    # The newer release is the candidate's engine with the next mission version or, with LaterEngine, the next engine version, whose engine
    # record is then the store's only one, as after another game ran that release. KeptRelease records Keep for a release in the copy.
    $localBytes = if ($SameEngine) { ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes -Mark 'local' } else { New-Dlss5LocalEngineBytes $script:CandidateBytes }
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    $kept = if ($KeptRelease.Length -gt 0) { $KeptRelease } else { $null }
    $copyBytes = New-Dlss5PackageVariant -Bytes $localBytes -State (New-Dlss5StateLines -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256 -KeptRelease $kept)
    if ($LaterEngine) {
        $lines = Get-Dlss5PackageLines $script:CandidateBytes
        Set-Dlss5PackageLinesVersion $lines $script:LaterVersion
        $releaseBytes = ConvertTo-Dlss5UnmarkedBytes (ConvertTo-Dlss5PackageBytes $lines)
    }
    else { $releaseBytes = New-Dlss5ProjectVariantBytes @{ mission_version = $script:NextMissionVersion } }
    $release = Get-PluriBotBootstrapIdentity -Bytes $releaseBytes -Strict
    $releasePair = Get-PluriBotPairKey $release
    if ($LaterEngine -and $null -eq $EngineRecord) { $EngineRecord = @{ $script:LaterVersion = $release.EngineSha256 } }
    $whole = @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; $releasePair = $release.Sha256 }
    foreach ($key in $ExtraWhole.Keys) { $whole[$key] = $ExtraWhole[$key] }
    $records = if ($Unadopted) { @{} } else { @{ $local.EngineSha256 = $script:CandidateVersion } }
    $store = New-Dlss5LocalEngineStore -Name $Name -CopyBytes $copyBytes -Whole $whole -Local $records -NoEngineRecord:$NoEngineRecord -EngineRecord $EngineRecord

    return [pscustomobject]@{ Store = $store; Local = $local; CopyBytes = $copyBytes; ReleaseBytes = $releaseBytes; Release = $release; ReleasePair = $releasePair }
}

$script:CandidatePair = [string]$script:CandidateVersion + '-' + [string]$script:CandidateIdentity.MissionVersion
# Mission versions above the candidate's, so the releases the cases build stay ahead of it whatever mission version it carries.
$script:NextMissionVersion = [int]$script:CandidateIdentity.MissionVersion + 1
$script:HigherMissionVersion = [int]$script:CandidateIdentity.MissionVersion + 2

Invoke-Dlss5Case 'local engine adoption keeps the mission and writes only the local-engine record' {
    $fixture = New-Dlss5LocalEngineStore -Name 'local-adopt' -CopyBytes $script:CandidateBytes
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    # Every trust record apart from the local-engine records, so adoption can be shown to leave them as they were.
    $otherRecords = {
        param($Trust)
        $pieces = @($Trust.EngineEntries.Keys | Sort-Object | ForEach-Object { 'engine:' + $_ + ':' + $Trust.EngineEntries[$_] })
        $pieces += @($Trust.Releases.Keys | Sort-Object -CaseSensitive | ForEach-Object { 'release:' + $_ + ':' + $Trust.Releases[$_] })
        $pieces += @($Trust.MissionEngines.Keys | Sort-Object -CaseSensitive | ForEach-Object { 'mission:' + $_ + ':' + [string]::Join(',', $Trust.MissionEngines[$_]) })
        [string]::Join('|', $pieces)
    }
    $before = & $otherRecords (Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action { (Read-PluriBotTrustState).Trust })
    # A worker that stopped between the stage's command and its record left a command the release record proves, which adoption resumes.
    $staged = Join-Path $fixture.Store 'updates\DLSS5-Bot.staged.cmd'
    New-Item -ItemType Directory -Force (Split-Path -Parent $staged) | Out-Null
    [IO.File]::WriteAllBytes($staged, $script:CandidateBytes)
    $run = Invoke-Dlss5LocalAdoption -Store $fixture -CandidateBytes $localBytes
    Assert-Dlss5True ($run.Result -eq 0 -and $run.Out.Contains('adopted the local engine')) "The local engine was not adopted: $($run.Result) $($run.Out) $($run.Err)"
    Assert-Dlss5True (-not (Test-Path -LiteralPath $staged)) 'Adoption did not resume the interrupted stage write by discarding its proven command.'
    Assert-Dlss5True (-not ($run.Out + $run.Err).Contains('Move-Item -LiteralPath')) "Adoption gave recovery commands for a stage write it resumed: $($run.Out) $($run.Err)"
    $adopted = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Copy)) -Strict
    Assert-Dlss5True ($adopted.EngineSha256 -ceq $local.EngineSha256 -and $adopted.Mark -ceq 'local') 'The game copy does not run the adopted local engine.'
    Assert-Dlss5Equal (Get-PluriBotDisplayedPair $adopted) ($script:CandidatePair.Replace('-', "'-")) 'The adopted copy was not shown with a primed engine at its release''s pair.'
    Assert-Dlss5Equal $adopted.MissionSha256 $script:CandidateIdentity.MissionSha256 'Adoption replaced the game copy''s mission.'
    Assert-Dlss5Equal $adopted.State.OwnRelease $script:CandidatePair 'The first local adoption did not record the copy''s own release.'
    Assert-Dlss5Equal $adopted.State.ReleaseMissionHash $script:CandidateIdentity.MissionSha256 'The first local adoption did not record the release''s published mission.'
    Assert-Dlss5True (-not $adopted.State.Armed -and -not $adopted.State.MissionEdited) 'The adopted copy is armed or marked as edited.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Copy + '.bkp')) -Right $script:CandidateBytes) 'Adoption into a copy outside Git did not keep the previous file as the .bkp.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath (Join-Path $fixture.Store 'DLSS5-Bot.cmd'))) 'Adoption wrote the shared AppData copy.'
    $trust = Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5Equal $trust.LocalEngines[$local.EngineSha256] ([int]$script:CandidateVersion) 'Adoption did not write the local-engine record.'
    Assert-Dlss5True ($trust.LocalEngines.Count -eq 1 -and $trust.EngineEntries[[int]$script:CandidateVersion] -ceq $script:CandidateIdentity.EngineSha256) 'Adoption wrote another local-engine record or changed the engine record.'
    Assert-Dlss5Equal (& $otherRecords $trust) $before 'Adoption changed an engine-version, release or mission engine history record.'
    Assert-Dlss5Equal (Get-PluriBotEngineAdmission -Identity $adopted -Trust $trust).Action 'trusted' 'The adopted local engine is not trusted by its record.'
    # On a machine without its record the local engine is refused, never trusted on first use.
    $refusal = Get-PluriBotEngineAdmission -Identity $adopted -Trust (New-Dlss5TrustFixture).Trust
    Assert-Dlss5True ($refusal.Action -ceq 'refuse' -and $refusal.Reason -ceq $script:PluriBotLocalEngineUnadoptedMessage) "A local engine without its record was not refused as unadopted: $($refusal.Action) $($refusal.Reason)"
    # A damaged staged command without metadata blocks staging. Adoption can still proceed and keeps the file.
    $unproven = [Text.Encoding]::ASCII.GetBytes('not a release' + [char]13 + [char]10)
    [IO.File]::WriteAllBytes($staged, $unproven)
    $stage = Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action { Read-PluriBotStageState (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True ($stage.Kind -ceq 'blocked' -and $stage.Reason -ceq 'The stage has a staged file but no metadata.') "The damaged staged command did not block for the expected reason: $($stage.Reason)"
    # The second adoption also keeps the published mission the first adoption recorded.
    $second = New-Dlss5LocalEngineBytes $script:CandidateBytes -Change 'a second local engine change'
    $run = Invoke-Dlss5LocalAdoption -Store $fixture -CandidateBytes $second
    Assert-Dlss5Equal $run.Result 0 "The second local engine was not adopted beside the blocked stage: $($run.Out) $($run.Err)"
    Assert-Dlss5True ((Test-Path -LiteralPath $staged -PathType Leaf) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($staged)) -Right $unproven)) 'Adoption removed or changed the unproven staged command.'
    $readopted = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Copy)) -Strict
    Assert-Dlss5True ($readopted.EngineSha256 -ceq (Get-PluriBotBootstrapIdentity -Bytes $second).EngineSha256 -and $readopted.State.ReleaseMissionHash -ceq $script:CandidateIdentity.MissionSha256 -and $readopted.State.OwnRelease -ceq $script:CandidatePair) 'A second adoption at the same release lost the recorded published mission or own release.'
    # A candidate built with a changed dlss5 mission gives the copy only its engine; the unedited copy keeps its own mission.
    $other = New-Dlss5LocalEngineStore -Name 'local-adopt-other-mission' -CopyBytes $script:CandidateBytes
    $otherMission = New-Dlss5LocalEngineBytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](66) }))
    Assert-Dlss5True ((Get-PluriBotBootstrapIdentity -Bytes $otherMission).MissionSha256 -cne $script:CandidateIdentity.MissionSha256) 'The candidate does not carry another mission.'
    $run = Invoke-Dlss5LocalAdoption -Store $other -CandidateBytes $otherMission
    Assert-Dlss5Equal $run.Result 0 "The local engine carrying another mission was not adopted: $($run.Out) $($run.Err)"
    $kept = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($other.Copy)) -Strict
    Assert-Dlss5True ($kept.EngineSha256 -ceq (Get-PluriBotBootstrapIdentity -Bytes $otherMission).EngineSha256 -and $kept.MissionSha256 -ceq $script:CandidateIdentity.MissionSha256 -and -not $kept.State.MissionEdited) 'Adoption of a candidate carrying another mission replaced the unedited copy''s mission.'
}

Invoke-Dlss5Case 'local engine adoption records a published mission only from the copy''s own release, and adopts a moved copy Git sees modified' {
    # A copy whose own release is the newer mission release absorbed the older release's published mission, so its published form matches
    # the older release's record; that mission is an edit of this copy, not its own release's published mission.
    $release = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:NextMissionVersion }) -Strict
    $releasePair = Get-PluriBotPairKey $release
    $absorbed = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease $releasePair)
    $fixture = New-Dlss5LocalEngineStore -Name 'local-adopt-other-release' -CopyBytes $absorbed -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; $releasePair = $release.Sha256 }
    $run = Invoke-Dlss5LocalAdoption -Store $fixture -CandidateBytes (New-Dlss5LocalEngineBytes $script:CandidateBytes)
    Assert-Dlss5Equal $run.Result 0 "The local engine was not adopted: $($run.Out) $($run.Err)"
    $adopted = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Copy)) -Strict
    Assert-Dlss5True ($adopted.State.OwnRelease -ceq $releasePair -and $null -eq $adopted.State.ReleaseMissionHash) "Adoption recorded another release's mission as the copy's published one: $($adopted.State.OwnRelease) $($adopted.State.ReleaseMissionHash)"
    # A copy adopted on another machine was copied over a Git-tracked package here, which Git reports as modified; this machine has no
    # local-engine record for it, and adopting its engine is the remedy its refusal names.
    $git = New-Dlss5GitFixture 'local-adopt-moved-tracked'
    [IO.File]::WriteAllBytes($git.Updater, $script:CandidateBytes)
    [void](Invoke-Dlss5Git -Repository $git.Root add -- 'Game/DLSS5-Bot.cmd')
    [void](Invoke-Dlss5Git -Repository $git.Root commit -m 'test: track the published copy')
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    $moved = New-Dlss5PackageVariant -Bytes $localBytes -State (New-Dlss5StateLines -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256)
    [IO.File]::WriteAllBytes($git.Updater, $moved)
    $localAppData = Join-Path $git.Root 'LocalAppData'
    $store = Join-Path $localAppData 'Pluri-Bot'
    New-Item -ItemType Directory -Force $store | Out-Null
    Write-Dlss5MachineTrustFixture -MachineDirectory $store -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 } -Engine @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $movedStore = [pscustomobject]@{ Store = $store; LocalAppData = $localAppData; Copy = $git.Updater }
    # Staged in Git, the modification is no longer one the gate admits, and the refused adoption leaves an interrupted stage command alone.
    [void](Invoke-Dlss5Git -Repository $git.Root add -- 'Game/DLSS5-Bot.cmd')
    $staged = Join-Path $store 'updates\DLSS5-Bot.staged.cmd'
    New-Item -ItemType Directory -Force (Split-Path -Parent $staged) | Out-Null
    [IO.File]::WriteAllBytes($staged, $script:CandidateBytes)
    $run = Invoke-Dlss5LocalAdoption -Store $movedStore -CandidateBytes $localBytes
    Assert-Dlss5True ($run.Result -eq 6 -and $run.Err.Contains('Updater Git state blocks replacement')) "Adoption over a staged Git change was not refused by the Git gate: $($run.Result) $($run.Out) $($run.Err)"
    Assert-Dlss5True ((Test-Path -LiteralPath $staged) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($staged)) -Right $script:CandidateBytes)) 'The adoption the Git gate refused removed or changed the interrupted stage command.'
    [void](Invoke-Dlss5Git -Repository $git.Root restore --staged -- 'Game/DLSS5-Bot.cmd')
    $run = Invoke-Dlss5LocalAdoption -Store $movedStore -CandidateBytes $localBytes
    Assert-Dlss5Equal $run.Result 0 "A moved local engine Git sees modified was not adopted: $($run.Out) $($run.Err)"
    $trust = Invoke-Dlss5WithLocalAppData -Path $localAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5Equal $trust.LocalEngines[$local.EngineSha256] ([int]$script:CandidateVersion) 'Adoption of the moved copy did not write its local-engine record.'
}

Invoke-Dlss5Case 'local engine adoption refuses another engine version and a changed engine without the local mark' {
    $fixture = New-Dlss5LocalEngineStore -Name 'local-adopt-refusals' -CopyBytes $script:CandidateBytes
    $cases = [ordered]@{
        'Adoption accepts only an engine at engine version' = (New-Dlss5LocalEngineBytes (New-Dlss5VersionBytes $script:LaterVersion))
        'carries no local mark' = (New-Dlss5LocalEngineBytes $script:CandidateBytes -Mark $null)
    }
    foreach ($reason in $cases.Keys) {
        $run = Invoke-Dlss5LocalAdoption -Store $fixture -CandidateBytes $cases[$reason]
        Assert-Dlss5True ($run.Result -eq 6 -and $run.Err.Contains($reason)) "Adoption was not refused with its reason ($reason): $($run.Result) $($run.Out) $($run.Err)"
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Copy)) -Right $script:CandidateBytes) "A refused adoption changed the copy ($reason)."
    }
    $trust = Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5Equal $trust.LocalEngines.Count 0 'A refused adoption wrote a local engine record.'
    # A machine whose DLSS history starts at a later engine version no longer admits this engine version for the mission, so adoption
    # refuses it before any write, and a local engine already recorded at it is refused as older rather than as unadopted.
    $later = New-Dlss5LocalEngineStore -Name 'local-adopt-older-engine' -CopyBytes $script:CandidateBytes -EngineRecord @{ $script:LaterVersion = ('e' * 64) }
    Write-Dlss5MachineTrustFixture -MachineDirectory $later.Store -History @{ 'dlss5' = @($script:LaterVersion) }
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    # A worker that stopped between the stage's command and its record left the command, which a refused adoption must leave alone.
    $staged = Join-Path $later.Store 'updates\DLSS5-Bot.staged.cmd'
    New-Item -ItemType Directory -Force (Split-Path -Parent $staged) | Out-Null
    [IO.File]::WriteAllBytes($staged, $script:CandidateBytes)
    $run = Invoke-Dlss5LocalAdoption -Store $later -CandidateBytes $localBytes
    Assert-Dlss5True ($run.Result -eq 6 -and $run.Err.Contains('Adoption accepts only an engine version this machine still admits for this mission')) "Adoption at an engine version the mission's history no longer admits was not refused: $($run.Result) $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($later.Copy)) -Right $script:CandidateBytes) 'The refused adoption at an older engine version changed the copy.'
    Assert-Dlss5True ((Test-Path -LiteralPath $staged) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($staged)) -Right $script:CandidateBytes)) 'The refused adoption at an older engine version removed or changed the interrupted stage command.'
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    $older = (New-Dlss5TrustFixture -Engine @{ $script:LaterVersion = ('e' * 64) } -History @{ 'dlss5' = @($script:LaterVersion) } -Local @{ $local.EngineSha256 = $script:CandidateVersion }).Trust
    $refusal = Get-PluriBotEngineAdmission -Identity $local -Trust $older
    Assert-Dlss5True ($refusal.Action -ceq 'refuse' -and $refusal.Reason -ceq $script:PluriBotOlderEngineMessage) "A recorded local engine at an engine version no longer admitted was not refused as older: $($refusal.Action) $($refusal.Reason)"
    # Its record still proves that its adoption wrote a Git-tracked copy, so Git's preflight lets startup reach Take or Keep for it.
    Assert-Dlss5True (Test-PluriBotGateTrusted -Local $local -Trust $older) 'A recorded local engine at an engine version no longer admitted is not the bootstrap''s own write to the Git preflight.'
}

Invoke-Dlss5Case 'a local engine copy counts its mission as published only by the hash its adoption recorded' {
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $mission = $script:CandidateIdentity.MissionSha256
    $recorded = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $localBytes -State (New-Dlss5StateLines -OwnRelease $script:CandidatePair -ReleaseMissionHash $mission))
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust
    # A copy an earlier update left with its mission edit, adopted onto the local engine: its adoption cannot establish the published
    # mission of its own release, so it records none.
    $editedMission = [byte[]]@($script:CandidateIdentity.MissionFiles['MISSION.md']) + $script:PackageUtf8.GetBytes('Edited locally.' + $script:PackageNewline)
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'MISSION.md' = $editedMission }) -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease $script:CandidatePair))
    $unknown = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotAdoptedCopyBytes -Local $edited -Candidate (Get-PluriBotBootstrapIdentity -Bytes $localBytes) -Trust $trust)
    Assert-Dlss5True ($unknown.State.OwnRelease -ceq $script:CandidatePair -and $null -eq $unknown.State.ReleaseMissionHash) 'The adoption of an edited copy recorded a published mission.'
    Assert-Dlss5True (Test-PluriBotLocalMissionPublished $recorded $trust) 'A local engine copy with its recorded mission did not count as published.'
    Assert-Dlss5True (-not (Test-PluriBotLocalMissionPublished $unknown $trust)) 'A local engine copy with an unknown published mission counted as published.'
    # Take replaces the untouched mission whole-file and keeps the mission when its published one is unknown.
    $release = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:NextMissionVersion }) -Strict
    # The release carries its release record, as any release startup selects does, so the write records it as the copy's own release.
    $releasePair = Get-PluriBotPairKey $release
    $takeTrust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; $releasePair = $release.Sha256 }).Trust
    $whole = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $recorded -Chosen $release -Trust $takeTrust)
    Assert-Dlss5True ($whole.MissionSha256 -ceq $release.MissionSha256 -and -not (Get-PluriBotUpdateOffer $whole.State.Update).KeptMission -and $null -eq $whole.Mark) 'Take over an untouched mission did not take the release whole-file.'
    $kept = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $unknown -Chosen $release -Trust $takeTrust)
    $offer = Get-PluriBotUpdateOffer $kept.State.Update
    Assert-Dlss5True ($kept.MissionSha256 -ceq $unknown.MissionSha256 -and $offer.KeptMission -and $offer.Offered -ceq $release.MissionSha256 -and $kept.State.OwnRelease -ceq $releasePair) 'Take over an unknown published mission did not keep it, offer the release''s and record the release as its own.'
    # The two new records round trip, and a kept release must be a pair.
    $state = ConvertFrom-PluriBotStateBody (New-Dlss5StateLines -OwnRelease $script:CandidatePair -ReleaseMissionHash $mission -KeptRelease '1-9')
    Assert-Dlss5True ($state.ReleaseMissionHash -ceq $mission -and $state.KeptRelease -ceq '1-9') 'The published mission or the kept release did not round trip.'
    $refusal = $null
    try { $null = ConvertFrom-PluriBotStateBody @('state_schema: 1', 'armed: false', 'mission_edited: false', 'kept_release: 1') }
    catch [FormatException] { $refusal = $_.Exception.Message }
    Assert-Dlss5True ($null -ne $refusal -and $refusal.Contains('kept_release must be a pair')) "A kept release that is not a pair was not refused for that reason: $refusal"
    # A first mission edit records the published mission its adoption recorded as the one it replaced, and keeps it as a merge ancestor.
    Invoke-Dlss5WithLocalAppData -Path (Join-Path $script:ScratchRoot 'local-first-edit\localappdata') -Action {
        Write-Dlss5MachineTrustFixture -MachineDirectory (Get-PluriBotStorePath) -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }
        $edit = Get-PluriBotMissionEditState $recorded
        Assert-Dlss5True ($edit.MissionEdited -and $edit.ReplacedMissionHash -ceq $mission -and $edit.OwnRelease -ceq $script:CandidatePair) 'The first edit on a local engine did not record the mission it replaced and keep the own release.'
        Assert-Dlss5True ($null -ne (Read-PluriBotMissionAncestor $mission).Files) 'The first edit on a local engine did not keep the replaced mission as a merge ancestor.'
        # An unedited copy adopted where no release record matches it, as one moved here, records no published mission, and its first
        # edit then records none as the one it replaced.
        $moved = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -OwnRelease $script:CandidatePair))
        $unknownFresh = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotAdoptedCopyBytes -Local $moved -Candidate (Get-PluriBotBootstrapIdentity -Bytes $localBytes) -Trust (New-Dlss5TrustFixture).Trust)
        Assert-Dlss5True (-not $unknownFresh.State.MissionEdited -and $null -eq $unknownFresh.State.ReleaseMissionHash) 'The fixture is not an unedited copy without a recorded published mission.'
        $firstEdit = Get-PluriBotMissionEditState $unknownFresh
        Assert-Dlss5True ($firstEdit.MissionEdited -and $null -eq $firstEdit.ReplacedMissionHash) 'A first edit over an unknown published mission recorded one.'
        # A copy already marked edited that holds its published mission again, as after absorbing it, records that mission anew.
        $again = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $localBytes -State (New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash ('a' * 64) -OwnRelease $script:CandidatePair -ReleaseMissionHash $mission))
        Assert-Dlss5Equal (Get-PluriBotMissionEditState $again).ReplacedMissionHash $mission 'An edit over a published mission absorbed again kept the stale replaced mission.'
        # A write that turns the copy, after an absorbed mission of another id, into a DLSS one again drops the own release and with it the
        # published mission its adoption recorded, so the restored mission is kept and offered for replacement rather than replaced by Take.
        $other = $recorded.PSObject.Copy()
        $other.MissionId = 'hello-world'
        $restored = Get-PluriBotMissionEditState $other -NewMissionId 'dlss5'
        Assert-Dlss5True ($restored.OwnRelease -ceq 'none' -and $null -eq $restored.ReleaseMissionHash) "A write back to the DLSS mission kept the dropped release's published mission: $($restored.OwnRelease) $($restored.ReleaseMissionHash)"
        $reset = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $localBytes -State (ConvertTo-PluriBotStateBody $restored))
        $restoredTake = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $reset -Chosen $release -Trust $takeTrust)
        $restoredOffer = Get-PluriBotUpdateOffer $restoredTake.State.Update
        Assert-Dlss5True ($restoredTake.MissionSha256 -ceq $mission -and $restoredOffer.KeptMission -and $restoredOffer.Offered -ceq $release.MissionSha256 -and $restoredTake.State.OwnRelease -ceq $releasePair) 'Take replaced a mission restored without a verified own release, did not offer the release''s, or did not record the release as its own.'
    }
}

Invoke-Dlss5Case 'a pending offer of the release''s mission is taken onto a local engine adopted after the update that made it' {
    # An edited copy kept its mission through an engine-only update, which offered the release's mission, and then adopted a local engine,
    # which keeps that offer; the shared AppData copy still holds the release, on the engine the local one changed.
    $offered = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $null; FromSha256 = ('d' * 64); ReplacedEdit = $false; BackupSha256 = $null; KeptMission = $true; OfferedMissionHash = $script:CandidateIdentity.MissionSha256 }
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    $updated = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease $script:CandidatePair -Update $offered)
    $fixture = New-Dlss5LocalEngineStore -Name 'local-offer-take' -CopyBytes $updated
    $adoption = Invoke-Dlss5LocalAdoption -Store $fixture -CandidateBytes $localBytes
    Assert-Dlss5Equal $adoption.Result 0 "The local engine was not adopted into the copy with a pending offer: $($adoption.Out) $($adoption.Err)"
    $bytes = [IO.File]::ReadAllBytes($fixture.Copy)
    $adopted = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
    Assert-Dlss5True ($adopted.EngineSha256 -ceq $local.EngineSha256 -and $null -ne $adopted.State.Update -and $adopted.State.Update.OfferedMissionHash -ceq $script:CandidateIdentity.MissionSha256) 'Adoption did not keep the pending offer of the release''s mission.'
    [IO.File]::WriteAllBytes((Join-Path $fixture.Store 'DLSS5-Bot.cmd'), $script:CandidateBytes)
    $saved = @{ Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Startup = (Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue) }
    try {
        $run = Invoke-Dlss5CapturedConsole {
            Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action {
                $script:PluriBotExecutingEngineSha256 = $local.EngineSha256
                $script:PluriBotExecutingIdentity = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
                $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = $null }
                try { Invoke-PluriBotTakeReleaseMission -Path $fixture.Copy -ExpectMission $script:PluriBotExecutingIdentity.MissionSha256 -Offered $script:CandidateIdentity.MissionSha256; return '' }
                catch [InvalidOperationException] { return $_.Exception.Message }
            }
        }
    }
    finally { $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotStartup = $saved.Startup; $script:PluriBotExecutingEngineSha256 = $saved.Engine }
    Assert-Dlss5Equal $run.Result '' "Take of the offered mission on a local engine was refused: $($run.Out) $($run.Err)"
    $after = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Copy)) -Strict
    Assert-Dlss5True ($after.Mark -ceq 'local' -and $after.EngineSha256 -ceq $local.EngineSha256) 'Take of the offered mission replaced the local engine.'
    Assert-Dlss5True ($after.MissionSha256 -ceq $script:CandidateIdentity.MissionSha256 -and -not $after.State.MissionEdited -and $null -eq $after.State.Update -and -not $after.State.Armed) 'Take of the offered mission did not leave the release''s mission, unedited and disarmed, without an update record.'
    Assert-Dlss5True ($after.State.ReleaseMissionHash -ceq $script:CandidateIdentity.MissionSha256 -and $after.State.OwnRelease -ceq $script:CandidatePair) 'Take of the offered mission did not record the published mission of the release the copy now matches.'
    $trust = Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True (Test-PluriBotLocalMissionPublished $after $trust) 'The mission taken onto the local engine does not count as published.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Copy + '.bkp')) -Right $bytes) 'Take of the offered mission did not keep the edited file as the .bkp.'
}

Invoke-Dlss5Case 'acknowledging an update on a local engine keeps the copy''s own release and its published mission, whichever choice the box takes' {
    # A local engine that recorded the release it applied, with an update waiting in the what's-changed box. If acknowledgement dropped the
    # own release, the engine would offer that release again on a copy that already applied it.
    $update = [pscustomobject]@{ FromVersion = $script:CandidateVersion; FromMissionHash = $script:CandidateIdentity.MissionSha256; FromSha256 = ('d' * 64); ReplacedEdit = $false; BackupSha256 = $null }
    $bytes = New-Dlss5PackageVariant -Bytes (New-Dlss5LocalEngineBytes $script:CandidateBytes) -State (New-Dlss5StateLines -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256 -Update $update)
    $before = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
    Assert-Dlss5True ($before.Mark -ceq 'local' -and $null -ne $before.State.Update -and $before.State.OwnRelease -ceq $script:CandidatePair) 'The fixture is not a local engine with an own release and a pending update.'
    foreach ($accept in @($false, $true)) {
        $after = Invoke-Dlss5PackageInteraction -Name ('local-ack-own-release-' + $(if ($accept) { 'arm' } else { 'keep' })) -Bytes $bytes -Action {
            param($PackagePath)
            $script:PluriBotConsole = New-Dlss5SubstitutedConsole @()
            Invoke-PluriBotBoxChoice -Path $PackagePath -Accept $accept

            return Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath)) -Strict
        }
        $choice = if ($accept) { 're-arm' } else { 'keep disarmed' }
        Assert-Dlss5True ($null -eq $after.State.Update -and $after.State.Armed -eq $accept) "The box choice $choice did not acknowledge the update with the chosen arming."
        Assert-Dlss5True ($after.State.OwnRelease -ceq $script:CandidatePair -and $after.State.ReleaseMissionHash -ceq $script:CandidateIdentity.MissionSha256) "The box choice $choice dropped the copy's own release or its published mission: $($after.State.OwnRelease) $($after.State.ReleaseMissionHash)"
    }
}

Invoke-Dlss5Case 'a newer release over a local engine is kept unasked, then kept and recorded, then taken with the engine backup' {
    $take = New-Dlss5LocalTakeFixture -Name 'local-take-keep'
    $fixture = $take.Store
    $local = $take.Local
    $copyBytes = $take.CopyBytes
    $release = $take.Release
    $releasePair = $take.ReleasePair
    # Another game has advanced the shared AppData copy to the newer release.
    [IO.File]::WriteAllBytes((Join-Path $fixture.Store 'DLSS5-Bot.cmd'), $take.ReleaseBytes)
    $startup = { param([object[]]$Keys, [bool]$Ask) Invoke-Dlss5LocalStartup -Store $fixture -EngineSha256 $local.EngineSha256 -Keys $Keys -Ask $Ask }
    # Where no user can answer, the local engine is kept and nothing is recorded.
    $run = & $startup @() $false
    Assert-Dlss5True (-not $run.Result.Reexecute -and $run.Out.Contains("release v$releasePair is available, and this copy keeps its local engine")) "A launch no user can answer did not keep the local engine: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Copy)) -Right $copyBytes) 'A launch no user can answer changed the copy.'
    # Keep is recorded, and the same release is then not offered again; the console holds no answer for a second question.
    $run = & $startup @('Enter') $true
    Assert-Dlss5True $run.Asked.Contains('Take the release') "Take or Keep was not asked through the console: $($run.Asked)"
    $keptCopy = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Copy))
    Assert-Dlss5True (-not $run.Result.Reexecute -and $keptCopy.State.KeptRelease -ceq $releasePair -and $keptCopy.EngineSha256 -ceq $local.EngineSha256) "Keep was not recorded: $($run.Out) $($run.Err)"
    $run = & $startup @() $true
    Assert-Dlss5True (-not $run.Result.Reexecute -and -not $run.Asked.Contains('Take the release')) "A kept release was offered again: $($run.Out) $($run.Err) $($run.Asked)"
    # Take applies the release whole-file over the untouched mission and keeps the local package as the engine backup.
    [IO.File]::WriteAllBytes($fixture.Copy, $copyBytes)
    $run = & $startup @('y', 'Enter') $true
    $taken = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($fixture.Copy))
    Assert-Dlss5True ($run.Result.Reexecute -and $taken.EngineSha256 -ceq $release.EngineSha256 -and $taken.MissionSha256 -ceq $release.MissionSha256 -and $null -eq $taken.Mark) "Take did not apply the release: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Copy + '.engine.bkp')) -Right $copyBytes) 'Take did not keep the local package as its engine backup.'
}

Invoke-Dlss5Case 'a local engine copy is offered a release newer than the one it kept, and nothing at its own release after a first edit' {
    # Keep skipped the next mission release; a later one is offered all the same.
    $nextPair = [string]$script:CandidateVersion + '-' + [string]$script:NextMissionVersion
    $higher = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:HigherMissionVersion })
    $higherPair = Get-PluriBotPairKey $higher
    $take = New-Dlss5LocalTakeFixture -Name 'local-keep-newer' -KeptRelease $nextPair -ExtraWhole @{ $higherPair = $higher.Sha256 }
    [IO.File]::WriteAllBytes((Join-Path $take.Store.Store 'DLSS5-Bot.cmd'), $higher.Bytes)
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('Enter') -Ask $true
    Assert-Dlss5True $run.Asked.Contains("Release v$higherPair is available.") "A release newer than the kept one was not offered: $($run.Asked) $($run.Out)"
    # A first edit after the local adoption keeps the own release the adoption recorded, so with that release still the latest, a relaunch
    # offers nothing and leaves the copy as it was.
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    $edited = New-Dlss5PackageVariant -Bytes $localBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash $script:CandidateIdentity.MissionSha256 -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256)
    $store = New-Dlss5LocalEngineStore -Name 'local-edit-same-release' -CopyBytes $edited -Local @{ $local.EngineSha256 = $script:CandidateVersion }
    [IO.File]::WriteAllBytes((Join-Path $store.Store 'DLSS5-Bot.cmd'), $script:CandidateBytes)
    $run = Invoke-Dlss5LocalStartup -Store $store -EngineSha256 $local.EngineSha256 -Ask $true
    Assert-Dlss5True (-not $run.Result.Reexecute -and -not $run.Asked.Contains('is available')) "A copy at its own release was offered something after its first edit: $($run.Asked) $($run.Out)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($store.Copy)) -Right $edited) 'The relaunch changed the edited copy.'
}

Invoke-Dlss5Case 'a local adoption after a mission-only update keeps the applied release as its own on relaunch' {
    # The old release is the candidate unmarked, as a release carries it, so a mission-only release keeps its engine.
    $oldBytes = ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes
    $old = Get-PluriBotBootstrapIdentity -Bytes $oldBytes -Strict
    $oldPair = Get-PluriBotPairKey $old
    $next = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:NextMissionVersion }) -Strict
    $nextPair = Get-PluriBotPairKey $next
    $edit = [ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }
    $state = New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash $old.MissionSha256 -OwnRelease $oldPair
    $edited = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5PackageVariant -Bytes $oldBytes -Files $edit -State $state) -Strict
    $store = New-Dlss5LocalEngineStore -Name 'local-adopt-after-mission-update' -CopyBytes $edited.Bytes -Whole @{ $oldPair = $old.Sha256; $nextPair = $next.Sha256 } -EngineRecord @{ $script:CandidateVersion = $old.EngineSha256 }
    # Another game has advanced the shared copy to the mission-only release.
    [IO.File]::WriteAllBytes((Join-Path $store.Store 'DLSS5-Bot.cmd'), $next.Bytes)

    $savedIdentity = Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    try {
        $run = Invoke-Dlss5LocalStartup -Store $store -EngineSha256 $old.EngineSha256
        $updated = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($store.Copy)) -Strict
        Assert-Dlss5True (-not $run.Result.Reexecute -and $updated.State.Update.KeptMission -and $updated.MissionSha256 -ceq $edited.MissionSha256 -and $updated.State.OwnRelease -ceq $nextPair -and (Get-PluriBotPairKey $updated) -ceq $oldPair) "Startup did not apply the mission-only release while keeping the edit: $($run.Out) $($run.Err)"

        $localBytes = New-Dlss5LocalEngineBytes $updated.Bytes
        $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes -Strict
        $adoption = Invoke-Dlss5LocalAdoption -Store $store -CandidateBytes $localBytes
        Assert-Dlss5Equal $adoption.Result 0 "The local engine was not adopted: $($adoption.Out) $($adoption.Err)"
        $adopted = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($store.Copy)) -Strict
        Assert-Dlss5True ($adopted.Mark -ceq 'local' -and $adopted.EngineSha256 -ceq $local.EngineSha256 -and $adopted.State.OwnRelease -ceq $nextPair -and (Get-PluriBotPairKey $adopted) -ceq $oldPair -and $null -eq $adopted.State.KeptRelease) 'Adoption did not leave a local copy that owns the newer release and still embeds the old pair.'

        $run = Invoke-Dlss5LocalStartup -Store $store -EngineSha256 $adopted.EngineSha256 -Keys @('Enter') -Ask $true
        Assert-Dlss5True (-not $run.Result.Reexecute -and -not $run.Asked.Contains("Release v$nextPair is available.")) "Startup offered the release the local copy already owns: $($run.Asked) $($run.Out)"
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($store.Copy)) -Right $adopted.Bytes) 'Relaunch changed the adopted copy while its own release was still latest.'
    }
    finally { $script:PluriBotExecutingIdentity = $savedIdentity }
}

Invoke-Dlss5Case 'Take over a local engine replaces a mission adopted from an armed copy, and keeps an edited one with the release''s mission offered' {
    $next = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:NextMissionVersion }) -Strict
    $nextPair = Get-PluriBotPairKey $next
    $whole = @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; $nextPair = $next.Sha256 }
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    # An armed copy's untouched mission, adopted onto a local engine, is replaced by the release Take applies.
    $armed = New-Dlss5LocalEngineStore -Name 'local-take-armed' -CopyBytes (New-Dlss5PackageVariant -Bytes $script:CandidateBytes -State (New-Dlss5StateLines -Armed $true)) -Whole $whole
    $adoption = Invoke-Dlss5LocalAdoption -Store $armed -CandidateBytes $localBytes
    Assert-Dlss5Equal $adoption.Result 0 "The local engine was not adopted into the armed copy: $($adoption.Out) $($adoption.Err)"
    $adoptedBytes = [IO.File]::ReadAllBytes($armed.Copy)
    [IO.File]::WriteAllBytes((Join-Path $armed.Store 'DLSS5-Bot.cmd'), $next.Bytes)
    $run = Invoke-Dlss5LocalStartup -Store $armed -EngineSha256 $local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    $taken = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($armed.Copy))
    Assert-Dlss5True ($run.Result.Reexecute -and $taken.MissionSha256 -ceq $next.MissionSha256 -and $taken.EngineSha256 -ceq $next.EngineSha256 -and -not $taken.State.MissionEdited) "Take did not replace the mission adopted from an armed copy: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($armed.Copy + '.engine.bkp')) -Right $adoptedBytes) 'Take did not keep the local package as its engine backup.'
    # An edited mission is kept, and the release's mission is offered, since it differs from the one the edit replaced.
    $editedBytes = New-Dlss5PackageVariant -Bytes $localBytes -Files ([ordered]@{ 'INSTRUCTIONS.cleanup-boundary.md' = [byte[]](65) }) -State (New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash $script:CandidateIdentity.MissionSha256 -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256)
    $edited = New-Dlss5LocalEngineStore -Name 'local-take-edited' -CopyBytes $editedBytes -Whole $whole -Local @{ $local.EngineSha256 = $script:CandidateVersion }
    [IO.File]::WriteAllBytes((Join-Path $edited.Store 'DLSS5-Bot.cmd'), $next.Bytes)
    $run = Invoke-Dlss5LocalStartup -Store $edited -EngineSha256 $local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    $kept = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($edited.Copy))
    $editedIdentity = Get-PluriBotBootstrapIdentity -Bytes $editedBytes
    Assert-Dlss5True ($run.Result.Reexecute -and $kept.EngineSha256 -ceq $next.EngineSha256 -and $kept.MissionSha256 -ceq $editedIdentity.MissionSha256 -and $kept.State.Update.KeptMission -and $kept.State.Update.OfferedMissionHash -ceq $next.MissionSha256) "Take over an edited mission did not keep it with the release's mission offered: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($edited.Copy + '.engine.bkp')) -Right $editedBytes) 'Take over an edited mission did not keep the local package as its engine backup.'
    # Taking the offered mission afterwards keeps the engine backup holding the local package.
    $offeredBytes = [IO.File]::ReadAllBytes($edited.Copy)
    $saved = @{ Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Startup = (Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue) }
    try {
        $take = Invoke-Dlss5CapturedConsole {
            Invoke-Dlss5WithLocalAppData -Path $edited.LocalAppData -Action {
                $script:PluriBotExecutingEngineSha256 = $next.EngineSha256
                $script:PluriBotExecutingIdentity = Get-PluriBotBootstrapIdentity -Bytes $offeredBytes -Strict
                $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = $null }
                try { Invoke-PluriBotTakeReleaseMission -Path $edited.Copy -ExpectMission $script:PluriBotExecutingIdentity.MissionSha256 -Offered $next.MissionSha256; return '' }
                catch [InvalidOperationException] { return $_.Exception.Message }
            }
        }
    }
    finally { $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotStartup = $saved.Startup; $script:PluriBotExecutingEngineSha256 = $saved.Engine }
    Assert-Dlss5Equal $take.Result '' "Take of the offered mission was refused: $($take.Out) $($take.Err)"
    Assert-Dlss5Equal (Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($edited.Copy))).MissionSha256 $next.MissionSha256 'Take of the offered mission did not write the release''s mission.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($edited.Copy + '.engine.bkp')) -Right $editedBytes) 'The engine backup no longer holds the local package after the final mission choice.'
    # An engine-only successor that carries the mission the edit replaced offers nothing.
    $lines = Get-Dlss5PackageLines $script:CandidateBytes
    Set-Dlss5PackageLinesVersion $lines $script:LaterVersion
    $engineOnly = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5UnmarkedBytes (ConvertTo-Dlss5PackageBytes $lines)) -Strict
    $trust = (New-Dlss5TrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; (Get-PluriBotPairKey $engineOnly) = $engineOnly.Sha256 } -Local @{ $local.EngineSha256 = $script:CandidateVersion }).Trust
    $quiet = Get-PluriBotBootstrapIdentity -Bytes (New-PluriBotUpdatedCopyBytes -Local $editedIdentity -Chosen $engineOnly -Trust $trust)
    Assert-Dlss5True ($quiet.State.Update.KeptMission -and $null -eq $quiet.State.Update.OfferedMissionHash -and $quiet.MissionSha256 -ceq $editedIdentity.MissionSha256) 'An engine-only successor carrying the mission the edit replaced offered it.'
}

Invoke-Dlss5Case 'a local package moved to an empty store is refused there, and the genuine release is then admitted' {
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    $moved = New-Dlss5PackageVariant -Bytes $localBytes -State (New-Dlss5StateLines -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256)
    $store = New-Dlss5LocalEngineStore -Name 'local-moved-empty' -CopyBytes $moved -Whole @{} -NoEngineRecord
    $run = Invoke-Dlss5LocalStartup -Store $store -EngineSha256 $local.EngineSha256 -Refused
    Assert-Dlss5Equal $run.Refusal $script:PluriBotLocalEngineUnadoptedMessage 'A local package in an empty store was not refused as unadopted.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($store.Copy)) -Right $moved) 'The refusal changed the moved copy.'
    # The user replaces the copy with the genuine release, which this store admits on first use with its own engine record.
    [IO.File]::WriteAllBytes($store.Copy, $script:CandidateBytes)
    $run = Invoke-Dlss5LocalStartup -Store $store -EngineSha256 $script:CandidateIdentity.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    $trust = Invoke-Dlss5WithLocalAppData -Path $store.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True ($trust.EngineEntries[[int]$script:CandidateVersion] -ceq $script:CandidateIdentity.EngineSha256 -and $trust.LocalEngines.Count -eq 0) "The genuine release did not establish its engine record: $($run.Out) $($run.Err) $($run.Asked)"
}

Invoke-Dlss5Case 'a local engine copy''s own worker stages a successor while the shared copy is still at the old release' {
    $old = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes) -Strict
    $oldPair = Get-PluriBotPairKey $old
    $successor = Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:NextMissionVersion }) -Strict
    $successorPair = Get-PluriBotPairKey $successor
    $whole = @{ $oldPair = $old.Sha256 }
    $store = New-Dlss5LocalEngineStore -Name 'local-worker-successor' -CopyBytes $old.Bytes -Whole $whole
    $slot = Join-Path $store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $old.Bytes)
    $adoption = Invoke-Dlss5LocalAdoption -Store $store -CandidateBytes (New-Dlss5LocalEngineBytes $old.Bytes)
    Assert-Dlss5Equal $adoption.Result 0 "The local engine was not adopted: $($adoption.Out) $($adoption.Err)"
    $copyBytes = [IO.File]::ReadAllBytes($store.Copy)
    $local = Get-PluriBotBootstrapIdentity -Bytes $copyBytes -Strict
    $saved = @{
        Self = $script:PluriBotSelfPath
        FileName = $script:PluriBotSelfFileName
        Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
        Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
        Startup = $script:PluriBotStartup
        Agent = $script:PluriBotSelectedAgent
        Channel = $script:PluriBotChannel
        Worker = (Get-Variable -Name PluriBotWorker -Scope Script -ValueOnly -ErrorAction SilentlyContinue)
    }
    try {
        $script:PluriBotSelfPath = $store.Copy
        $script:PluriBotSelfFileName = 'DLSS5-Bot.cmd'
        $script:PluriBotExecutingIdentity = $local
        $script:PluriBotExecutingEngineSha256 = $local.EngineSha256
        $script:PluriBotSelectedAgent = [pscustomobject]@{ Kind = 'claude' }
        $script:PluriBotChannel = $null
        Invoke-Dlss5WithLocalAppData -Path $store.LocalAppData -Action {
            $script:PluriBotStartup = Invoke-PluriBotStartupReconciliation -Path $store.Copy -Executing $local
            $script:PluriBotExecutingIdentity = $script:PluriBotStartup.Executing
            Assert-Dlss5Equal (Get-PluriBotRunningMark) 'local' 'Startup did not leave the worker running as the local engine.'
            $before = (Read-PluriBotTrustState).Trust
            Assert-Dlss5True (-not $before.Releases.ContainsKey($successorPair)) 'The store already records the successor.'
            Assert-Dlss5Equal (Read-PluriBotStageState $before).Kind 'absent' 'The store already has a stage.'

            $responses = Join-Path $store.Root 'responses'
            Write-Dlss5RecordedRelease -Folder $responses -Package $successor.Bytes
            Invoke-Dlss5WithRecordedResponses -RecordedResponsesFolder $responses -Action {
                & {
                    # Let notification setup create the channel. Run the worker here and replace the toast.
                    function Invoke-PluriBotWindowsToast { param($Message) return $true }
                    function Start-PluriBotUpdateWorker {
                        param($Channel, $BootstrapPath)
                        Assert-Dlss5Equal $BootstrapPath $store.Copy 'Setup dispatched the worker for another copy.'
                        Assert-Dlss5Equal (Invoke-PluriBotBackgroundFetch -LaunchId $Channel.LaunchId -CompletionToken $Channel.CompletionToken) 0 'The worker did not complete its channel.'

                        return [pscustomobject]@{ State = 'started'; Process = $null }
                    }
                    try {
                        $notification = Prepare-PluriBotAgentNotification -BootstrapPath $store.Copy
                        Assert-Dlss5True ($null -ne $script:PluriBotChannel) "The local copy did not create a channel: $notification"
                        $status = Read-PluriBotChannelStatus $script:PluriBotChannel
                        Assert-Dlss5True ($status['state'] -ceq 'staged' -and $status['current_release'] -ceq $oldPair -and $status['staged_release'] -ceq $successorPair) "The local copy did not stage the successor with both pairs: $($status | ConvertTo-Json -Compress)"
                    }
                    finally {
                        if ($null -ne $script:PluriBotChannel) { Complete-PluriBotLaunchChannel -Channel $script:PluriBotChannel }
                    }
                }
            }

            $trust = (Read-PluriBotTrustState).Trust
            Assert-Dlss5Equal $trust.Releases[$successorPair] $successor.Sha256 'The worker did not record the successor it discovered.'
            $stage = Read-PluriBotStageState $trust
            Assert-Dlss5True ($stage.Kind -ceq 'trusted' -and $stage.Identity.Sha256 -ceq $successor.Sha256) "The successor was not staged: $($stage.Kind)"
        }
    }
    finally {
        $script:PluriBotSelfPath = $saved.Self
        $script:PluriBotSelfFileName = $saved.FileName
        $script:PluriBotExecutingIdentity = $saved.Identity
        $script:PluriBotExecutingEngineSha256 = $saved.Engine
        $script:PluriBotStartup = $saved.Startup
        $script:PluriBotSelectedAgent = $saved.Agent
        $script:PluriBotChannel = $saved.Channel
        $script:PluriBotWorker = $saved.Worker
    }
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $old.Bytes) 'Startup and the worker changed the shared copy.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($store.Copy)) -Right $copyBytes) 'Startup and the worker changed the local copy.'
}

Invoke-Dlss5Case 'Take or Keep is asked once when the launch first removes leftover stage metadata' {
    # Another launch promoted the release into the shared slot and stopped after removing the staged command, leaving only its metadata.
    # This launch removes that metadata before it asks, which is its own write rather than a change during confirmation.
    $take = New-Dlss5LocalTakeFixture -Name 'local-keep-stage-leftover'
    [IO.File]::WriteAllBytes((Join-Path $take.Store.Store 'DLSS5-Bot.cmd'), $take.ReleaseBytes)
    $null = Write-Dlss5StageFixture -MachineDirectory $take.Store.Store -Bytes $take.ReleaseBytes -Untrusted
    Remove-Item -LiteralPath (Join-Path $take.Store.Store 'updates/DLSS5-Bot.staged.cmd')
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('Enter', 'Enter') -Ask $true
    $asked = [regex]::Matches($run.Asked, 'which takes a release only when you choose to').Count
    $kept = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($take.Store.Copy))
    Assert-Dlss5True ($asked -eq 1 -and -not $run.Result.Reexecute -and $kept.State.KeptRelease -ceq $take.ReleasePair) "Keep was not asked once and recorded after the leftover stage metadata was removed (asked $asked times): $($run.Out) $($run.Err)"
    Assert-Dlss5True (-not (Test-Path -LiteralPath (Join-Path $take.Store.Store 'updates/stage.json'))) 'The leftover stage metadata was not removed.'
}

Invoke-Dlss5Case 'Take over a local engine is skipped when Git cannot tell whether it tracks the engine backup' {
    # Git metadata that Git cannot inspect leaves tracking unknown, which the tracking check refuses rather than reading as untracked.
    $broken = Join-Path $script:ScratchRoot 'local-take-git-unknown-repo'
    $null = New-Item -ItemType Directory -Force -Path $broken
    [IO.File]::WriteAllText((Join-Path $broken '.git'), 'gitdir: ' + (Join-Path $broken 'missing') + "`n")
    $refusal = $null
    try { $null = Test-PluriBotGitTracksPath (Join-Path $broken 'DLSS5-Bot.cmd.engine.bkp') }
    catch [IO.InvalidDataException] { $refusal = $_.Exception.Message }
    Assert-Dlss5True ($null -ne $refusal -and $refusal.Contains('repository inspection failed')) "Git metadata Git cannot inspect was not refused as uninspectable: $refusal"
    # A git command that can no longer be started, as one removed after it was found, leaves tracking unknown where Git metadata exists,
    # and a folder without Git metadata tracks nothing.
    $plain = Join-Path $script:ScratchRoot 'local-take-git-unstartable-plain'
    $null = New-Item -ItemType Directory -Force -Path $plain
    & {
        function Get-PluriBotGitCommand { return [pscustomobject]@{ Source = (Join-Path $broken 'missing-git.exe') } }
        $message = $null
        try { $null = Test-PluriBotGitTracksPath (Join-Path $broken 'DLSS5-Bot.cmd.engine.bkp') }
        catch [IO.InvalidDataException] { $message = $_.Exception.Message }
        Assert-Dlss5True ($null -ne $message -and $message.Contains('process could not start')) "A git command that could not start was read as an untracked engine backup: $message"
        Assert-Dlss5Equal (Test-PluriBotGitTracksPath (Join-Path $plain 'DLSS5-Bot.cmd.engine.bkp')) $false 'A git command that could not start made a folder without Git metadata track its engine backup.'
    }
    # Should Git fail between the updater gate and the backup check, Take is skipped as an update with nothing written.
    $take = New-Dlss5LocalTakeFixture -Name 'local-take-git-unknown'
    [IO.File]::WriteAllBytes((Join-Path $take.Store.Store 'DLSS5-Bot.cmd'), $take.ReleaseBytes)
    function Test-PluriBotGitTracksPath { param([string]$Path) throw [IO.InvalidDataException]::new('Git metadata exists, but repository inspection failed: probe') }
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    Assert-Dlss5True ($run.Asked.Contains('Take the release') -and -not $run.Result.Reexecute -and $run.Out.Contains('but Git could not tell whether it tracks that file')) "Take was not skipped when Git could not tell whether it tracks the engine backup: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes) 'A Take skipped for unknown tracking changed the copy.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath ($take.Store.Copy + '.engine.bkp'))) 'A Take skipped for unknown tracking wrote the engine backup.'
}

Invoke-Dlss5Case 'Keep holds only while this machine admits the local engine, so the release that replaces it stays offered' {
    # The copy's local engine is recorded here, but another game has since run the newer release on the next engine version, so the DLSS
    # history no longer admits the copy's engine; Keep then records nothing, and the launch refuses the copy as older.
    $take = New-Dlss5LocalTakeFixture -Name 'local-keep-older' -LaterEngine
    [IO.File]::WriteAllBytes((Join-Path $take.Store.Store 'DLSS5-Bot.cmd'), $take.ReleaseBytes)
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('Enter') -Ask $true -Refused
    Assert-Dlss5True ($run.Asked.Contains('which takes a release only when you choose to')) "Take or Keep was not asked before the refusal: $($run.Asked)"
    Assert-Dlss5True ($run.Refusal.Contains($script:PluriBotOlderEngineMessage)) "A kept local engine the machine no longer admits was not refused as older: $($run.Refusal)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes) 'Keep was recorded for a local engine the machine no longer admits.'
    # A Keep recorded while the engine was still admitted no longer holds: the release is offered again, and Take applies it.
    $kept = New-Dlss5LocalTakeFixture -Name 'local-kept-older' -LaterEngine -KeptRelease ([string]$script:LaterVersion + '-' + [string]$script:CandidateIdentity.MissionVersion)
    Assert-Dlss5Equal (Get-PluriBotBootstrapIdentity -Bytes $kept.CopyBytes).State.KeptRelease $kept.ReleasePair 'The fixture copy does not record Keep for the release.'
    [IO.File]::WriteAllBytes((Join-Path $kept.Store.Store 'DLSS5-Bot.cmd'), $kept.ReleaseBytes)
    $message = $null
    $run = $null
    try { $run = Invoke-Dlss5LocalStartup -Store $kept.Store -EngineSha256 $kept.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true }
    catch [IO.InvalidDataException] { $message = $_.Exception.Message }
    Assert-Dlss5Equal $message $null 'A Keep recorded before the local engine became inadmissible hid the release that replaces it.'
    $taken = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($kept.Store.Copy))
    Assert-Dlss5True ($run.Result.Reexecute -and $taken.EngineSha256 -ceq $kept.Release.EngineSha256 -and $null -eq $taken.Mark) "Take of the release that replaces an inadmissible local engine was not applied: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($kept.Store.Copy + '.engine.bkp')) -Right $kept.CopyBytes) 'Take did not keep the local package as its engine backup.'
}

Invoke-Dlss5Case 'a local engine whose copy keeps a verified own release adds its engine version to the DLSS history' {
    # The copy was first admitted without a verified own release, so the DLSS history lacks its engine version; the worker then verified the
    # release, and the copy was adopted onto a local engine before its next launch. That launch adds the version, as the stock copy would.
    $localBytes = New-Dlss5LocalEngineBytes $script:CandidateBytes
    $local = Get-PluriBotBootstrapIdentity -Bytes $localBytes
    $records = @{ $local.EngineSha256 = $script:CandidateVersion }
    $copyBytes = New-Dlss5PackageVariant -Bytes $localBytes -State (New-Dlss5StateLines -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256)
    $fixture = New-Dlss5LocalEngineStore -Name 'local-history-owed' -CopyBytes $copyBytes -Local $records -History @{}
    $run = Invoke-Dlss5LocalStartup -Store $fixture -EngineSha256 $local.EngineSha256
    $trust = Invoke-Dlss5WithLocalAppData -Path $fixture.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True ($trust.MissionEngines.ContainsKey('dlss5') -and $trust.MissionEngines['dlss5'].Contains([int]$script:CandidateVersion)) "The local engine's launch did not add its engine version to the DLSS history: $($run.Out) $($run.Err)"
    Assert-Dlss5Equal $trust.EngineEntries[[int]$script:CandidateVersion] $script:CandidateIdentity.EngineSha256 'The local engine''s launch changed the engine record.'
    # Once another game admits the next engine version, the local engine still runs, since its own version is in the history.
    Write-Dlss5MachineTrustFixture -MachineDirectory $fixture.Store -Engine @{ $script:LaterVersion = ('e' * 64) }
    $run = Invoke-Dlss5LocalStartup -Store $fixture -EngineSha256 $local.EngineSha256
    Assert-Dlss5True (-not $run.Result.Reexecute) "The local engine was not admitted after a later engine joined the history: $($run.Out) $($run.Err)"
    # A copy whose adoption recorded no verified own release is judged by the DLSS history without raising it.
    $unverifiedBytes = New-Dlss5PackageVariant -Bytes $localBytes -State (New-Dlss5StateLines -OwnRelease 'none')
    $unverified = New-Dlss5LocalEngineStore -Name 'local-history-unverified' -CopyBytes $unverifiedBytes -Local $records -History @{}
    $null = Invoke-Dlss5LocalStartup -Store $unverified -EngineSha256 $local.EngineSha256
    $trust = Invoke-Dlss5WithLocalAppData -Path $unverified.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True (-not ($trust.MissionEngines.ContainsKey('dlss5') -and $trust.MissionEngines['dlss5'].Contains([int]$script:CandidateVersion))) 'A local engine without a verified own release raised the DLSS history.'
    # A copy moved here and adopted again carries its own release in STATE alone, with no release record in this store, and adds it all the same.
    $moved = New-Dlss5LocalEngineStore -Name 'local-history-moved' -CopyBytes $copyBytes -Whole @{} -Local $records -History @{}
    $run = Invoke-Dlss5LocalStartup -Store $moved -EngineSha256 $local.EngineSha256
    $trust = Invoke-Dlss5WithLocalAppData -Path $moved.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True ($trust.Releases.Count -eq 0 -and $trust.MissionEngines.ContainsKey('dlss5') -and $trust.MissionEngines['dlss5'].Contains([int]$script:CandidateVersion)) "A moved local engine copy did not add its engine version to the DLSS history: $($run.Out) $($run.Err)"
    # A local engine copy that absorbed another mission, as Absorb leaves it marked edited and keeping its file name, is admitted by plain
    # startup, which adds the version to that mission's history.
    $plainBytes = New-Dlss5PackageVariant -Bytes $localBytes -Files ([ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes('{"mission_id":"hello-world","package_file":"DLSS5-Bot.cmd","rerun":false}') }) -State (New-Dlss5StateLines -MissionEdited $true -OwnRelease $script:CandidatePair)
    $plain = New-Dlss5LocalEngineStore -Name 'local-history-plain' -CopyBytes $plainBytes -Local $records -History @{}
    $saved = Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    try {
        $script:PluriBotExecutingEngineSha256 = $local.EngineSha256
        $null = Invoke-Dlss5WithLocalAppData -Path $plain.LocalAppData -Action { Invoke-PluriBotPlainStartup -Path $plain.Copy -Executing (Read-PluriBotInstalledBootstrap -Path $plain.Copy -GamePath) }
    }
    finally { $script:PluriBotExecutingEngineSha256 = $saved }
    $trust = Invoke-Dlss5WithLocalAppData -Path $plain.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True ($trust.MissionEngines.ContainsKey('hello-world') -and $trust.MissionEngines['hello-world'].Contains([int]$script:CandidateVersion)) 'Plain startup did not add a local engine''s version to its mission''s history.'
    Assert-Dlss5Equal $trust.EngineEntries[[int]$script:CandidateVersion] $script:CandidateIdentity.EngineSha256 'Plain startup changed the engine record for a local engine.'
}

Invoke-Dlss5Case 'a release below the recorded release order or on an engine version the machine no longer admits is not offered over a local engine' {
    # The shared copy still holds a verified release on the copy's engine version after another game ran a release on the next one, so
    # installing it would leave a copy startup refuses; it is not offered, and the copy is refused as older with nothing written.
    $take = New-Dlss5LocalTakeFixture -Name 'local-take-older-release' -EngineRecord @{ $script:LaterVersion = ('e' * 64) }
    $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $take.ReleaseBytes)
    $trust = Invoke-Dlss5WithLocalAppData -Path $take.Store.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    $copy = Get-PluriBotBootstrapIdentity -Bytes $take.CopyBytes
    Assert-Dlss5Equal (Get-PluriBotReconciliationDecision -Executing $copy -Local $copy -Canonical $take.Release -Trust $trust).Action 'continue' 'A release on an engine version the machine no longer admits was offered.'
    $message = $null
    try { $null = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true }
    catch [IO.InvalidDataException] { $message = $_.Exception.Message }
    Assert-Dlss5True ($null -ne $message -and $message.Contains($script:PluriBotOlderEngineMessage)) "A local engine the machine no longer admits was not refused as older: $message"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes) 'A release the machine no longer admits was installed over the local engine.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath ($take.Store.Copy + '.engine.bkp'))) 'A release the machine no longer admits was taken with an engine backup.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $take.ReleaseBytes) 'The refusal changed the shared AppData copy.'
    # A release below the highest mission version this machine records, as after another game verified a later release on the next engine,
    # is not offered either; the local engine, which the machine still admits, runs on unasked.
    $lower = New-Dlss5LocalTakeFixture -Name 'local-take-lower-mission' -ExtraWhole @{ ([string]$script:LaterVersion + '-' + [string]$script:HigherMissionVersion) = ('f' * 64) }
    $lowerSlot = Join-Path $lower.Store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($lowerSlot, $lower.ReleaseBytes)
    $run = Invoke-Dlss5LocalStartup -Store $lower.Store -EngineSha256 $lower.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    Assert-Dlss5True (-not $run.Result.Reexecute -and -not $run.Asked.Contains('Take the release')) "A release below the highest recorded mission version was offered: $($run.Out) $($run.Err) $($run.Asked)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($lower.Store.Copy)) -Right $lower.CopyBytes) 'A release below the highest recorded mission version was installed over the local engine.'
    # Staged, behind a slot that holds the copy's own release or with no slot at all, the same release is not offered either.
    foreach ($shape in @('behind-slot', 'no-slot')) {
        $staged = New-Dlss5LocalTakeFixture -Name ('local-take-lower-stage-' + $shape) -ExtraWhole @{ ([string]$script:LaterVersion + '-' + [string]$script:HigherMissionVersion) = ('f' * 64) }
        if ($shape -ceq 'behind-slot') { [IO.File]::WriteAllBytes((Join-Path $staged.Store.Store 'DLSS5-Bot.cmd'), $script:CandidateBytes) }
        $null = Write-Dlss5StageFixture -MachineDirectory $staged.Store.Store -Bytes $staged.ReleaseBytes -Untrusted
        $run = Invoke-Dlss5LocalStartup -Store $staged.Store -EngineSha256 $staged.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
        Assert-Dlss5True (-not $run.Result.Reexecute -and -not $run.Asked.Contains('Take the release')) "A staged release below the highest recorded mission version was offered ($shape): $($run.Out) $($run.Err) $($run.Asked)"
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($staged.Store.Copy)) -Right $staged.CopyBytes) "A staged release below the highest recorded mission version was installed over the local engine ($shape)."
    }
}

Invoke-Dlss5Case 'a local engine not adopted on this machine is refused, also on a release''s engine and before Take or Keep' {
    # A local build of a release's unchanged engine has that engine's hash, since the mark lies outside it, yet only its own record trusts it.
    $sameEngine = Get-PluriBotBootstrapIdentity -Bytes (ConvertTo-Dlss5UnmarkedBytes $script:CandidateBytes -Mark 'local')
    Assert-Dlss5True ($sameEngine.Mark -ceq 'local' -and $sameEngine.EngineSha256 -ceq $script:CandidateIdentity.EngineSha256) 'The fixture is not a local build of the candidate''s engine.'
    $engineRecord = @{ $script:CandidateVersion = $script:CandidateIdentity.EngineSha256 }
    $refusal = Get-PluriBotEngineAdmission -Identity $sameEngine -Trust (New-Dlss5TrustFixture -Engine $engineRecord).Trust
    Assert-Dlss5True ($refusal.Action -ceq 'refuse' -and $refusal.Reason -ceq $script:PluriBotLocalEngineUnadoptedMessage) "A local build of a recorded engine was admitted without its local-engine record: $($refusal.Action) $($refusal.Reason)"
    $adopted = (New-Dlss5TrustFixture -Engine $engineRecord -Local @{ $sameEngine.EngineSha256 = $script:CandidateVersion }).Trust
    Assert-Dlss5Equal (Get-PluriBotEngineAdmission -Identity $sameEngine -Trust $adopted).Action 'trusted' 'A local build of a recorded engine was not trusted by its local-engine record.'
    # A copy moved here from the machine that adopted it meets a newer release, and is refused before Take or Keep, with nothing written.
    $take = New-Dlss5LocalTakeFixture -Name 'local-moved' -Unadopted
    $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $take.ReleaseBytes)
    # A worker that stopped between the stage's command and its record left the command, which startup would otherwise resume and remove.
    $staged = Join-Path $take.Store.Store 'updates\DLSS5-Bot.staged.cmd'
    New-Item -ItemType Directory -Force (Split-Path -Parent $staged) | Out-Null
    [IO.File]::WriteAllBytes($staged, $take.ReleaseBytes)
    $message = $null
    try { $null = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true }
    catch [IO.InvalidDataException] { $message = $_.Exception.Message }
    Assert-Dlss5Equal $message $script:PluriBotLocalEngineUnadoptedMessage 'An unadopted local engine was not refused before Take or Keep.'
    Assert-Dlss5True (Test-Path -LiteralPath $staged) 'The refusal came after startup had removed the leftover stage command.'
    # The same copy in a game folder with Git metadata and no git command, which would start a diagnosis-only session, gets the same message.
    $diagnosis = New-Dlss5LocalTakeFixture -Name 'local-moved-diagnosis' -Unadopted
    New-Item -ItemType Directory -Force (Join-Path $diagnosis.Store.Game '.git') | Out-Null
    # The block runs in a scope of its own, so the refusal is carried out in a holder.
    $outcome = @{ Message = $null; Other = $null }
    Invoke-Dlss5WithoutGit {
        try { $null = Invoke-Dlss5LocalStartup -Store $diagnosis.Store -EngineSha256 $diagnosis.Local.EngineSha256 }
        catch [IO.InvalidDataException] { $outcome.Message = $_.Exception.Message }
        catch { $outcome.Other = $_.Exception.Message }
    }
    Assert-Dlss5Equal $outcome.Message $script:PluriBotLocalEngineUnadoptedMessage "An unadopted local engine in a diagnosis-only folder was not refused with the adoption message (other outcome: $($outcome.Other))."
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes) 'The refusal changed the copy.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath ($take.Store.Copy + '.engine.bkp'))) 'The refusal wrote an engine backup.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $take.ReleaseBytes) 'The refusal changed the shared AppData copy.'
}

Invoke-Dlss5Case 'a launch re-executes into a local engine adopted meanwhile when it keeps it, and admits a release that only drops the local mark' {
    # A launch of the published candidate finds a local engine adopted into its copy meanwhile; Keep records the release it skipped, and
    # the launch re-executes into the adopted engine rather than taking it for the one it runs.
    $take = New-Dlss5LocalTakeFixture -Name 'local-concurrent-keep'
    [IO.File]::WriteAllBytes((Join-Path $take.Store.Store 'DLSS5-Bot.cmd'), $take.ReleaseBytes)
    $running = Get-PluriBotBootstrapIdentity -Bytes $script:CandidateBytes
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $running.EngineSha256 -Keys @('Enter') -Ask $true -Executing $running
    $kept = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($take.Store.Copy))
    Assert-Dlss5True ($kept.State.KeptRelease -ceq $take.ReleasePair -and $kept.EngineSha256 -ceq $take.Local.EngineSha256) "Keep after a concurrent adoption was not recorded: $($run.Out) $($run.Err)"
    Assert-Dlss5True ($run.Result.Reexecute -and $run.Result.Executing.EngineSha256 -ceq $running.EngineSha256) "Keep took the adopted local engine for the one this launch runs: $($run.Out) $($run.Err)"
    # With the shared copy malformed, updates are off, and the launch still re-executes into the adopted local engine its own record trusts.
    $malformed = New-Dlss5LocalTakeFixture -Name 'local-concurrent-malformed'
    [IO.File]::WriteAllText((Join-Path $malformed.Store.Store 'DLSS5-Bot.cmd'), "not a package`r`n", [Text.ASCIIEncoding]::new())
    $run = Invoke-Dlss5LocalStartup -Store $malformed.Store -EngineSha256 $running.EngineSha256 -Executing $running
    Assert-Dlss5True ($run.Result.Reexecute -and $run.Result.EngineSha256 -ceq $malformed.Local.EngineSha256 -and $run.Result.RemoteDisabled) "The launch did not re-execute into the adopted local engine beside a malformed shared copy: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($malformed.Store.Copy)) -Right $malformed.CopyBytes) 'The launch changed the adopted copy beside a malformed shared copy.'
    # With the stage path unavailable, the launch re-executes into the adopted local engine the same way.
    $unavailable = New-Dlss5LocalTakeFixture -Name 'local-concurrent-unavailable'
    $unavailableUpdates = Join-Path $unavailable.Store.Store 'updates'
    if (Test-Path -LiteralPath $unavailableUpdates) { Remove-Item -LiteralPath $unavailableUpdates -Recurse -Force }
    [IO.File]::WriteAllText($unavailableUpdates, "not a folder`r`n", [Text.ASCIIEncoding]::new())
    $run = Invoke-Dlss5LocalStartup -Store $unavailable.Store -EngineSha256 $running.EngineSha256 -Executing $running
    Assert-Dlss5True ($run.Result.Reexecute -and $run.Result.EngineSha256 -ceq $unavailable.Local.EngineSha256 -and $run.Result.RemoteDisabled) "The launch did not re-execute into the adopted local engine with the stage path unavailable: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($unavailable.Store.Copy)) -Right $unavailable.CopyBytes) 'The launch changed the adopted copy with the stage path unavailable.'
    # While another operation holds the game folder, the parent's Keep is not recorded, and the child it re-executes into the adopted engine
    # keeps the local engine without asking again, leaving the release offered at a later launch.
    $busy = New-Dlss5LocalTakeFixture -Name 'local-concurrent-keep-busy'
    [IO.File]::WriteAllBytes((Join-Path $busy.Store.Store 'DLSS5-Bot.cmd'), $busy.ReleaseBytes)
    $outcome = @{ Parent = $null; Child = $null }
    & {
        function Enter-PluriBotFolderGuard { throw [InvalidOperationException]::new('Another operation holds this folder.') }
        $outcome.Parent = Invoke-Dlss5LocalStartup -Store $busy.Store -EngineSha256 $running.EngineSha256 -Keys @('Enter') -Ask $true -Executing $running
        $env:PLURI_BOT_REEXEC_FROM_ENGINE = $running.EngineSha256
        $env:PLURI_BOT_REEXEC_TO_ENGINE = $busy.Local.EngineSha256
        $env:PLURI_BOT_REEXEC_CHILD = '1'
        try { $outcome.Child = Invoke-Dlss5LocalStartup -Store $busy.Store -EngineSha256 $busy.Local.EngineSha256 -Keys @('Enter') -Ask $true }
        finally { foreach ($name in $script:PluriBotReexecGuardVariables) { Remove-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue } }
    }
    $parent = $outcome.Parent
    Assert-Dlss5True ($parent.Result.Reexecute -and $parent.Asked.Contains('which takes a release only when you choose to') -and $parent.Out.Contains('Keep could not be recorded')) "The parent did not keep the local engine unrecorded while the folder was held: $($parent.Out) $($parent.Err)"
    $child = $outcome.Child
    Assert-Dlss5True ($child.Result.Reexecuted -and -not $child.Result.Reexecute -and -not $child.Asked.Contains('which takes a release only when you choose to')) "The re-executed child asked Take or Keep again: $($child.Out) $($child.Err) $($child.Asked)"
    Assert-Dlss5True ($child.Out.Contains("this launch keeps its local engine; release v$($busy.ReleasePair) is offered again at a later launch")) "The re-executed child did not say the release is offered later: $($child.Out) $($child.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($busy.Store.Copy)) -Right $busy.CopyBytes) 'A Keep made while the folder was held changed the copy.'
    # Take of a release whose engine is the local engine's own drops only the mark: the same engine code runs on, so the launch does not
    # re-execute, and it admits the installed release by its own standing, recording the engine record a store without one lacks.
    $same = New-Dlss5LocalTakeFixture -Name 'local-same-engine-take' -SameEngine -NoEngineRecord
    Assert-Dlss5Equal $same.Local.EngineSha256 $same.Release.EngineSha256 'The fixture release does not share the local engine''s engine.'
    [IO.File]::WriteAllBytes((Join-Path $same.Store.Store 'DLSS5-Bot.cmd'), $same.ReleaseBytes)
    $run = Invoke-Dlss5LocalStartup -Store $same.Store -EngineSha256 $same.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    $taken = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($same.Store.Copy))
    Assert-Dlss5True ($null -eq $taken.Mark -and $taken.MissionSha256 -ceq $same.Release.MissionSha256) "Take of a same-engine release did not apply it: $($run.Out) $($run.Err)"
    Assert-Dlss5True (-not $run.Result.Reexecute -and $null -eq $run.Result.Executing.Mark -and $run.Result.Executing.MissionSha256 -ceq $same.Release.MissionSha256) "Take of a same-engine release did not run on as the release: $($run.Out) $($run.Err)"
    $trust = Invoke-Dlss5WithLocalAppData -Path $same.Store.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True (Test-PluriBotEngineTrusted $taken $trust) 'The installed release is not trusted by an engine record after a same-engine Take.'
}

Invoke-Dlss5Case 'a release whose engine version this machine records with another engine is neither offered nor installed' {
    # The shared copy holds a verified newer release, but this machine records another engine for its engine version, as when a launch
    # admitted a verified release of that version after the newer one was fetched; the release is reported and left alone before Take or
    # Keep is asked, and the local engine runs on.
    $take = New-Dlss5LocalTakeFixture -Name 'local-take-collision' -EngineRecord @{ $script:CandidateVersion = ('d' * 64) }
    $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $take.ReleaseBytes)
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    Assert-Dlss5True ($run.Out.Contains("release v$($take.ReleasePair) was not installed: its engine does not match the engine SHA-256 this machine records") -and -not $run.Out.Contains('Take the release') -and -not $run.Asked.Contains('Take the release')) "The colliding release was offered or not reported: $($run.Out) $($run.Err) $($run.Asked)"
    Assert-Dlss5True (-not $run.Result.Reexecute -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes)) 'The colliding release changed the copy.'
    Assert-Dlss5True (-not (Test-Path -LiteralPath ($take.Store.Copy + '.engine.bkp'))) 'The colliding release wrote an engine backup.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $take.ReleaseBytes) 'The colliding release changed the shared AppData copy.'
}

Invoke-Dlss5Case 'a staged or shared release at the copy''s engine version with another engine than this machine records is reported, and the copy runs on' {
    # The stage was written before this machine recorded its engine version's engine, as when a diagnosis-only launch derived that record
    # afterwards; it shares the copy's engine version with another engine, a conflict that must not stop the launch.
    $stageBytes = New-Dlss5LocalEngineBytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:NextMissionVersion }) -Mark $null
    $stage = Get-PluriBotBootstrapIdentity -Bytes $stageBytes -Strict
    $stagePair = Get-PluriBotPairKey $stage
    Assert-Dlss5True ($stage.Version -eq $script:CandidateIdentity.Version -and $stage.EngineSha256 -cne $script:CandidateIdentity.EngineSha256) 'The fixture stage does not share the copy''s engine version with another engine.'
    $fixture = New-Dlss5LocalEngineStore -Name 'stage-engine-collision' -CopyBytes $script:CandidateBytes -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; $stagePair = $stage.Sha256 }
    $slot = Join-Path $fixture.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $script:CandidateBytes)
    $null = Write-Dlss5StageFixture -MachineDirectory $fixture.Store -Bytes $stageBytes -Untrusted
    $run = Invoke-Dlss5LocalStartup -Store $fixture -EngineSha256 $script:CandidateIdentity.EngineSha256
    Assert-Dlss5True ($run.Out.Contains("release v$stagePair was not installed: its engine does not match the engine SHA-256 this machine records") -and -not $run.Result.Reexecute) "The colliding stage was not reported with the copy running on: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($fixture.Copy)) -Right $script:CandidateBytes) 'The colliding stage changed the copy.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $script:CandidateBytes) 'The colliding stage was promoted into the shared AppData copy.'
    # The same release already in the shared AppData copy, as when it was promoted there while a game copy kept its local engine and before
    # this machine recorded the engine, is no conflict of this copy's either.
    $shared = New-Dlss5LocalEngineStore -Name 'slot-engine-collision' -CopyBytes $script:CandidateBytes -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256; $stagePair = $stage.Sha256 }
    $sharedSlot = Join-Path $shared.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($sharedSlot, $stageBytes)
    $run = Invoke-Dlss5LocalStartup -Store $shared -EngineSha256 $script:CandidateIdentity.EngineSha256
    Assert-Dlss5True ($run.Out.Contains("release v$stagePair was not installed: its engine does not match the engine SHA-256 this machine records") -and -not $run.Result.Reexecute) "The colliding shared release was not reported with the copy running on: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($shared.Copy)) -Right $script:CandidateBytes) 'The colliding shared release changed the copy.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($sharedSlot)) -Right $stageBytes) 'The colliding shared release was replaced in the shared AppData copy.'
}

Invoke-Dlss5Case 'a Take after a local engine was adopted into the copy meanwhile admits a release on the engine the launch runs' {
    # A launch of the published candidate finds a local engine adopted into its copy meanwhile and takes a release on the candidate's own
    # engine: the engine it runs is installed again, so the launch runs on and admits the release, recording the engine record a store
    # without one lacks.
    $take = New-Dlss5LocalTakeFixture -Name 'local-concurrent-take' -NoEngineRecord
    [IO.File]::WriteAllBytes((Join-Path $take.Store.Store 'DLSS5-Bot.cmd'), $take.ReleaseBytes)
    $running = Get-PluriBotBootstrapIdentity -Bytes $script:CandidateBytes
    Assert-Dlss5Equal $take.Release.EngineSha256 $running.EngineSha256 'The fixture release does not carry the engine the launch runs.'
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $running.EngineSha256 -Keys @('y', 'Enter') -Ask $true -Executing $running
    $taken = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($take.Store.Copy))
    Assert-Dlss5True ($null -eq $taken.Mark -and $taken.MissionSha256 -ceq $take.Release.MissionSha256) "Take after a concurrent adoption did not apply the release: $($run.Out) $($run.Err)"
    Assert-Dlss5True (-not $run.Result.Reexecute -and $run.Result.Executing.MissionSha256 -ceq $take.Release.MissionSha256) "Take after a concurrent adoption did not run on as the release: $($run.Out) $($run.Err)"
    $trust = Invoke-Dlss5WithLocalAppData -Path $take.Store.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True (Test-PluriBotEngineTrusted $taken $trust) 'The release a Take installed after a concurrent adoption is not trusted by an engine record.'
}

Invoke-Dlss5Case 'a launch whose local engine another window replaced by Take re-executes into the release' {
    # Two launches of a local engine copy meet the same newer release; one takes it, installing the release at the local engine's own
    # engine version into the copy and the shared slot, while the other still runs the local engine, which then re-executes into the release.
    # The other window's Take is written by the update writer: whole-file over the published mission, keeping an edited mission otherwise,
    # and in a store whose only trust for the release is its pair record, as after the copy was moved here, re-adopted and the release staged.
    # A release on the next engine version that keeps the edited mission is accepted the same way, and so is a launch that, with the game
    # folder held, skips a later staged release before it re-executes into the copy the other window wrote.
    # Another game may also have moved the shared copy on to a release on the next engine version before the waiting launch looks; the
    # engine the other window installed is still one this machine trusts by its engine record.
    $advancedLines = Get-Dlss5PackageLines $script:CandidateBytes
    Set-Dlss5PackageLinesVersion $advancedLines $script:LaterVersion
    $advancedProject = $script:PackageUtf8.GetString($script:CandidateIdentity.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    $advancedProject['mission_version'] = $script:HigherMissionVersion
    $advancedFiles = [ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes(($advancedProject | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline) }
    $advancedBytes = ConvertTo-Dlss5UnmarkedBytes (New-Dlss5PackageVariant -Bytes (ConvertTo-Dlss5PackageBytes $advancedLines) -Files $advancedFiles)
    $advanced = Get-PluriBotBootstrapIdentity -Bytes $advancedBytes -Strict
    Assert-Dlss5True (Test-PluriBotReleaseAhead -Release (Get-PluriBotPairKey $advanced) -Own ([string]$script:CandidateVersion + '-' + [string]$script:NextMissionVersion)) 'The fixture''s shared release does not follow the release the other window took.'
    # Without that engine record, a whole-file Take is still established as the verified release its pair record names.
    # With the shared paths unavailable, an engine this machine records is handed off to the same way, with updates disabled.
    # With only the stage path unavailable, the still readable shared copy establishes an edited Take's engine before its record exists.
    foreach ($shape in @('whole-file', 'edited-mission', 'no-engine-record', 'higher-engine', 'skipped-update', 'higher-skipped', 'shared-advanced', 'advanced-no-record', 'paths-unavailable', 'stage-unavailable-edited')) {
        $higher = $shape -cin @('higher-engine', 'higher-skipped')
        $advancing = $shape -cin @('shared-advanced', 'advanced-no-record')
        $extra = if ($advancing) { @{ (Get-PluriBotPairKey $advanced) = $advanced.Sha256 } } else { @{} }
        $take = New-Dlss5LocalTakeFixture -Name ('local-second-window-' + $shape) -NoEngineRecord:($shape -cin @('no-engine-record', 'skipped-update', 'advanced-no-record', 'stage-unavailable-edited')) -LaterEngine:$higher -ExtraWhole $extra
        $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
        [IO.File]::WriteAllBytes($slot, $take.ReleaseBytes)
        $copyBytes = $take.CopyBytes
        if ($shape -cin @('edited-mission', 'higher-engine', 'higher-skipped', 'shared-advanced', 'stage-unavailable-edited')) {
            $editedMission = [byte[]]@($script:CandidateIdentity.MissionFiles['MISSION.md']) + $script:PackageUtf8.GetBytes('Edited locally.' + $script:PackageNewline)
            $copyBytes = New-Dlss5PackageVariant -Bytes $copyBytes -Files ([ordered]@{ 'MISSION.md' = $editedMission }) -State (New-Dlss5StateLines -MissionEdited $true -ReplacedMissionHash $script:CandidateIdentity.MissionSha256 -OwnRelease $script:CandidatePair -ReleaseMissionHash $script:CandidateIdentity.MissionSha256)
            [IO.File]::WriteAllBytes($take.Store.Copy, $copyBytes)
        }
        $waiting = Get-PluriBotBootstrapIdentity -Bytes $copyBytes
        if ($higher) { Assert-Dlss5True ($take.Release.Version -gt $waiting.Version) 'The fixture release is not on a higher engine version.' }
        else { Assert-Dlss5Equal $take.Release.Version $waiting.Version 'The fixture release is not at the local engine''s engine version.' }
        $trust = Invoke-Dlss5WithLocalAppData -Path $take.Store.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
        $takenBytes = New-PluriBotUpdatedCopyBytes -Local $waiting -Chosen $take.Release -Trust $trust
        $taken = Get-PluriBotBootstrapIdentity -Bytes $takenBytes
        Assert-Dlss5True ($taken.EngineSha256 -ceq $take.Release.EngineSha256 -and ($shape -cnotin @('edited-mission', 'higher-engine', 'higher-skipped', 'shared-advanced', 'stage-unavailable-edited') -or $taken.MissionSha256 -ceq $waiting.MissionSha256)) "The other window's Take did not install the release's engine as its shape expects ($shape)."
        [IO.File]::WriteAllBytes($take.Store.Copy, $takenBytes)
        $slotBytes = $take.ReleaseBytes
        if ($advancing) { $slotBytes = $advancedBytes; [IO.File]::WriteAllBytes($slot, $slotBytes) }
        if ($shape -cin @('paths-unavailable', 'stage-unavailable-edited')) {
            $updates = Join-Path $take.Store.Store 'updates'
            if (Test-Path -LiteralPath $updates) { Remove-Item -LiteralPath $updates -Recurse -Force }
            [IO.File]::WriteAllText($updates, "not a folder`r`n", [Text.ASCIIEncoding]::new())
        }
        $skipping = $shape -cin @('skipped-update', 'higher-skipped')
        if ($skipping) {
            # A later release staged and trusted meanwhile, on the installed release's engine, while another operation holds the game folder:
            # the waiting launch leaves it to the engine it re-executes into, so it neither skips nor promotes it.
            $project = $script:PackageUtf8.GetString($take.Release.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
            $project['mission_version'] = $script:HigherMissionVersion + 1
            $projectBytes = $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline)
            $later = New-Dlss5PackageVariant -Bytes $take.ReleaseBytes -Files ([ordered]@{ 'PROJECT.json' = $projectBytes })
            $null = Write-Dlss5StageFixture -MachineDirectory $take.Store.Store -Bytes $later
            $stageMetadata = [IO.File]::ReadAllBytes((Join-Path $take.Store.Store 'updates\stage.json'))
        }
        $run = & {
            if ($skipping) { function Enter-PluriBotFolderGuard { throw [InvalidOperationException]::new('Another operation holds this folder.') } }
            Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('Enter') -Ask $true -Executing $waiting
        }
        Assert-Dlss5True ($run.Result.Reexecute -and $run.Result.EngineSha256 -ceq $take.Release.EngineSha256 -and -not $run.Asked.Contains('which takes a release only when you choose to')) "The launch did not re-execute into the release another window took ($shape): $($run.Out) $($run.Err) $($run.Asked)"
        if ($shape -cin @('paths-unavailable', 'stage-unavailable-edited')) { Assert-Dlss5True $run.Result.RemoteDisabled "The hand-off with the shared paths unavailable did not disable updates: $($run.Out) $($run.Err)" }
        if ($shape -ceq 'stage-unavailable-edited') {
            # The re-executed engine then starts on the shared release's trust, derived while the shared copy is readable.
            $env:PLURI_BOT_REEXEC_FROM_ENGINE = $take.Local.EngineSha256
            $env:PLURI_BOT_REEXEC_TO_ENGINE = $take.Release.EngineSha256
            $env:PLURI_BOT_REEXEC_CHILD = '1'
            try { $child = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Release.EngineSha256 }
            finally { foreach ($name in $script:PluriBotReexecGuardVariables) { Remove-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue } }
            Assert-Dlss5True ($child.Result.Reexecuted -and -not $child.Result.Reexecute -and $child.Result.RemoteDisabled) "The re-executed engine did not start with the stage path unavailable: $($child.Out) $($child.Err)"
            $childTrust = Invoke-Dlss5WithLocalAppData -Path $take.Store.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
            Assert-Dlss5Equal $childTrust.EngineEntries[[int]$take.Release.Version] $take.Release.EngineSha256 'The re-executed engine did not derive its engine record from the readable shared release.'
        }
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $takenBytes) "The launch changed the copy another window's Take wrote ($shape)."
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $slotBytes) "The launch changed the shared copy ($shape)."
        if ($skipping) {
            $stagedCommand = Join-Path $take.Store.Store 'updates\DLSS5-Bot.staged.cmd'
            $stagedMetadata = Join-Path $take.Store.Store 'updates\stage.json'
            $untouched = (Test-Path -LiteralPath $stagedCommand) -and (Test-Path -LiteralPath $stagedMetadata) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($stagedCommand)) -Right $later) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($stagedMetadata)) -Right $stageMetadata)
            Assert-Dlss5True $untouched "The launch changed the later stage it leaves to the re-executed engine ($shape)."
        }
    }
}

Invoke-Dlss5Case 'a re-executed launch that meets a second update writes nothing, and a colliding release leaves a first use asking' {
    # The launch re-executed into a verified release whose engine record its first launch has not written yet finds a newer release in the
    # shared slot: it refuses the second transition with the store and both copies as they were.
    $take = New-Dlss5LocalTakeFixture -Name 'local-reexec-second-update' -NoEngineRecord -ExtraWhole @{ ([string]$script:CandidateVersion + '-' + [string]$script:HigherMissionVersion) = (Get-PluriBotBootstrapIdentity -Bytes (New-Dlss5ProjectVariantBytes @{ mission_version = $script:HigherMissionVersion })).Sha256 }
    [IO.File]::WriteAllBytes($take.Store.Copy, $take.ReleaseBytes)
    $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
    $newer = New-Dlss5ProjectVariantBytes @{ mission_version = $script:HigherMissionVersion }
    [IO.File]::WriteAllBytes($slot, $newer)
    $engineFile = Join-Path $take.Store.Store 'engine\ENGINE.md'
    $before = [IO.File]::ReadAllBytes($engineFile)
    # Leftover stage metadata whose command an earlier launch already removed is left as it is, and so is a held game folder no reason to
    # skip the refusal and run on.
    $null = Write-Dlss5StageFixture -MachineDirectory $take.Store.Store -Bytes $newer -Untrusted
    Remove-Item -LiteralPath (Join-Path $take.Store.Store 'updates\DLSS5-Bot.staged.cmd')
    $metadataPath = Join-Path $take.Store.Store 'updates\stage.json'
    $metadata = [IO.File]::ReadAllBytes($metadataPath)
    foreach ($held in @($false, $true)) {
        $env:PLURI_BOT_REEXEC_FROM_ENGINE = $take.Local.EngineSha256
        $env:PLURI_BOT_REEXEC_TO_ENGINE = $take.Release.EngineSha256
        $env:PLURI_BOT_REEXEC_CHILD = '1'
        try {
            $run = & {
                if ($held) { function Enter-PluriBotFolderGuard { throw [InvalidOperationException]::new('Another operation holds this folder.') } }
                Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Release.EngineSha256 -Refused
            }
        }
        finally { foreach ($name in $script:PluriBotReexecGuardVariables) { Remove-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue } }
        Assert-Dlss5True ($run.Refusal.Contains('A newer bootstrap appeared during re-execution')) "The re-executed launch did not refuse the second transition (folder held: $held): $($run.Refusal)"
        Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($engineFile)) -Right $before) "The re-executed launch wrote trust before refusing the second transition (folder held: $held)."
        Assert-Dlss5True ((Test-Path -LiteralPath $metadataPath) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($metadataPath)) -Right $metadata)) "The re-executed launch removed leftover stage metadata before refusing (folder held: $held)."
        Assert-Dlss5True ((Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.ReleaseBytes) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $newer)) "The refusal changed a copy (folder held: $held)."
    }
    # With no newer release, the re-executed launch runs on and leaves that metadata to the next launch without recovery commands for it.
    [IO.File]::WriteAllBytes($slot, $take.ReleaseBytes)
    $env:PLURI_BOT_REEXEC_FROM_ENGINE = $take.Local.EngineSha256
    $env:PLURI_BOT_REEXEC_TO_ENGINE = $take.Release.EngineSha256
    $env:PLURI_BOT_REEXEC_CHILD = '1'
    try { $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Release.EngineSha256 }
    finally { foreach ($name in $script:PluriBotReexecGuardVariables) { Remove-Item -LiteralPath ('Env:' + $name) -ErrorAction SilentlyContinue } }
    Assert-Dlss5True ($run.Result.Reexecuted -and -not $run.Result.Reexecute -and -not $run.Out.Contains('stage.json') -and (Test-Path -LiteralPath $metadataPath)) "The re-executed launch did not leave its leftover stage metadata quietly to the next launch: $($run.Out) $($run.Err)"
    # A draft copy whose engine this machine has not recorded asks before its first use, also when the shared slot holds a verified release
    # on an engine version another mission recorded with other engine bytes.
    $laterLines = Get-Dlss5PackageLines $script:CandidateBytes
    Set-Dlss5PackageLinesVersion $laterLines $script:LaterVersion
    $laterBytes = ConvertTo-Dlss5UnmarkedBytes (ConvertTo-Dlss5PackageBytes $laterLines)
    $later = Get-PluriBotBootstrapIdentity -Bytes $laterBytes -Strict
    $editedMission = [byte[]]@($script:CandidateIdentity.MissionFiles['MISSION.md']) + $script:PackageUtf8.GetBytes('Drafted locally.' + $script:PackageNewline)
    $draftBytes = New-Dlss5PackageVariant -Bytes $script:CandidateBytes -Files ([ordered]@{ 'MISSION.md' = $editedMission }) -State (New-Dlss5StateLines -MissionEdited $true)
    $draft = New-Dlss5LocalEngineStore -Name 'local-collision-first-use' -CopyBytes $draftBytes -Whole @{ (Get-PluriBotPairKey $later) = $later.Sha256 } -EngineRecord @{ $script:LaterVersion = ('e' * 64) } -History @{ 'hello-world' = @($script:LaterVersion) }
    [IO.File]::WriteAllBytes((Join-Path $draft.Store 'DLSS5-Bot.cmd'), $laterBytes)
    # Enter declines the question, so the launch is refused for that reason and records nothing.
    $run = Invoke-Dlss5LocalStartup -Store $draft -EngineSha256 $script:CandidateIdentity.EngineSha256 -Keys @('Enter') -Ask $true -Refused
    Assert-Dlss5True ($run.Asked.Contains('Trust the engine of game-local')) "The draft's first-use question was not asked beside the colliding release: $($run.Asked) $($run.Refusal)"
    Assert-Dlss5True ($run.Refusal.Contains('declined')) "The declined first-use question did not refuse the launch for that reason: $($run.Refusal)"
    $trust = Invoke-Dlss5WithLocalAppData -Path $draft.LocalAppData -Action { (Read-PluriBotTrustState).Trust }
    Assert-Dlss5True (-not $trust.EngineEntries.ContainsKey([int]$script:CandidateVersion)) 'The draft''s engine was trusted after its first-use question was declined.'
}

Invoke-Dlss5Case 'a local engine with a newer trusted shared release runs on while the shared paths are unavailable' {
    # The copy recorded Keep for the release the shared copy holds; with the updates folder unreadable, the launch runs the local engine
    # with updates disabled rather than refusing it for the newer release it chose not to take.
    $take = New-Dlss5LocalTakeFixture -Name 'local-keep-unavailable' -KeptRelease ([string]$script:CandidateVersion + '-' + [string]$script:NextMissionVersion)
    $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $take.ReleaseBytes)
    $updates = Join-Path $take.Store.Store 'updates'
    if (Test-Path -LiteralPath $updates) { Remove-Item -LiteralPath $updates -Recurse -Force }
    [IO.File]::WriteAllText($updates, "not a folder`r`n", [Text.ASCIIEncoding]::new())
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256
    Assert-Dlss5True (-not $run.Result.Reexecute -and $run.Result.RemoteDisabled) "The local engine did not run on with updates disabled while the shared paths were unavailable: $($run.Out) $($run.Err)"
    Assert-Dlss5True ((Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes) -and (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $take.ReleaseBytes)) 'The launch changed a copy while the shared paths were unavailable.'
}

Invoke-Dlss5Case 'a launch that keeps a local engine adopted meanwhile refuses it as older before it promotes a staged release' {
    # Another window adopted a local engine into the copy while this launch of the published candidate started, and another game has since
    # run a release on the next engine version, so the DLSS history no longer admits the local engine. A launch no user can answer keeps
    # it, and startup refuses it as older before the staged release reaches the shared slot.
    $take = New-Dlss5LocalTakeFixture -Name 'local-concurrent-keep-older' -LaterEngine
    $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $script:CandidateBytes)
    $null = Write-Dlss5StageFixture -MachineDirectory $take.Store.Store -Bytes $take.ReleaseBytes -Untrusted
    $running = Get-PluriBotBootstrapIdentity -Bytes $script:CandidateBytes
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $running.EngineSha256 -Executing $running -Refused
    Assert-Dlss5True ($run.Refusal.Contains($script:PluriBotOlderEngineMessage)) "The kept local engine was not refused as older: $($run.Refusal)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $script:CandidateBytes) 'The staged release reached the shared slot before the refusal.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes) 'The refusal changed the copy.'
}

Invoke-Dlss5Case 'Take over a local engine writes its engine backup before it promotes a staged release into the shared slot' {
    $take = New-Dlss5LocalTakeFixture -Name 'local-take-stage'
    $slot = Join-Path $take.Store.Store 'DLSS5-Bot.cmd'
    [IO.File]::WriteAllBytes($slot, $script:CandidateBytes)
    # The newer release is staged and trusted by its whole-file record, so Take promotes it into the slot as well.
    $null = Write-Dlss5StageFixture -MachineDirectory $take.Store.Store -Bytes $take.ReleaseBytes -Untrusted
    # An engine backup another process holds fails Take's backup write, which comes before the slot and copy writes and must leave both as they were.
    $backup = $take.Store.Copy + '.engine.bkp'
    [IO.File]::WriteAllBytes($backup, [byte[]]@(1))
    $caught = $null
    $hold = [IO.File]::Open($backup, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
    try {
        try { $null = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true }
        catch { $caught = $_.Exception }
    }
    finally { $hold.Dispose() }
    Assert-Dlss5True ($caught -is [IO.IOException] -and $caught -isnot [IO.InvalidDataException] -and $caught.Message.StartsWith('Atomic replacement failed: ' + $backup + '.', [StringComparison]::Ordinal)) "Take over a held engine backup did not fail on that write: $caught"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $script:CandidateBytes) 'A Take that failed on its engine backup had already promoted the stage into the slot.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($take.Store.Copy)) -Right $take.CopyBytes) 'A Take that failed on its engine backup changed the copy.'
    # Once the backup can be written, Take keeps the local package there, promotes the stage and applies the release.
    $run = Invoke-Dlss5LocalStartup -Store $take.Store -EngineSha256 $take.Local.EngineSha256 -Keys @('y', 'Enter') -Ask $true
    $taken = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($take.Store.Copy))
    Assert-Dlss5True ($run.Result.Reexecute -and $taken.EngineSha256 -ceq $take.Release.EngineSha256 -and $taken.MissionSha256 -ceq $take.Release.MissionSha256) "Take did not apply the staged release: $($run.Out) $($run.Err)"
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($slot)) -Right $take.ReleaseBytes) 'Take did not promote the staged release into the slot.'
    Assert-Dlss5True (Test-PluriBotByteEquality -Left ([IO.File]::ReadAllBytes($backup)) -Right $take.CopyBytes) 'Take did not keep the local package as its engine backup.'
}
