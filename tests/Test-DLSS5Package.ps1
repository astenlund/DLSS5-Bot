# Loaded by the release suite: the cases about the DLSS package's own files, the build tool and the engine and harness pins.
Invoke-PluriBotCase 'package release file is a sectioned dlss5 package in published form' {
    $identity = $script:CandidateIdentity
    Assert-PluriBotEqual $identity.MissionId 'dlss5' 'The candidate mission is not dlss5.'
    Assert-PluriBotTrue $identity.State.Empty 'The candidate does not ship with an empty state section.'
    Assert-PluriBotEqual $identity.PublishedSha256 $identity.Sha256 'The candidate is not its own published form.'
    Assert-PluriBotTrue $identity.Project.Rerun 'The DLSS mission is not rerunnable.'
    foreach ($name in @('MISSION.md', 'PROJECT.json', 'INSTRUCTIONS.cleanup-boundary.md', 'INSTRUCTIONS.settings-optimization.md', 'INSTRUCTIONS.local-runtime-build.md', 'INSTRUCTIONS.bootstrap-changes.md')) {
        Assert-PluriBotTrue $identity.MissionFiles.Contains($name) "The DLSS mission lacks $name."
    }
}

Invoke-PluriBotCase 'package build refuses a release candidate its engine source does not hold, before writing a package' {
    # live-input: the build reads this repository's pin, mission and Git state, which the baseline's inputs do not track.
    # A throwaway Pluri-Bot tree with an engine folder; every refusal comes before the engine is joined, so it needs no engine source.
    $tree = Join-Path $script:ScratchRoot 'package-release-candidate-tree'
    $null = New-Item -ItemType Directory -Force (Join-Path $tree 'engine'), (Join-Path $tree 'tools'), (Join-Path $tree 'docs')
    [IO.File]::WriteAllText((Join-Path $tree '.gitignore'), "*.ignored`r`n")
    foreach ($name in @('engine\source.txt', 'tools\tool.txt', 'docs\notes.txt')) { [IO.File]::WriteAllText((Join-Path $tree $name), "one`r`n") }
    $git = { param([string[]]$Arguments) $text = (& git -C $tree -c user.name=suite -c user.email=suite@example.invalid -c commit.gpgsign=false @Arguments 2>&1 | Out-String); if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $text" }; $text.Trim() }
    $null = & $git @('init', '--quiet')
    $null = & $git @('add', '-A')
    $null = & $git @('commit', '--quiet', '-m', 'first')
    $first = & $git @('rev-parse', 'HEAD')
    [IO.File]::WriteAllText((Join-Path $tree 'engine\source.txt'), "two`r`n")
    $null = & $git @('commit', '--quiet', '-am', 'second')
    $output = Join-Path $script:ScratchRoot 'package-release-candidate-output'
    $build = {
        param([string[]]$Arguments)
        $text = ConvertTo-PluriBotUnwrappedText (& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tools\Build-Package.ps1') -OutputDirectory $output @Arguments 2>&1 | Out-String)

        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = $text }
    }
    $cases = [ordered]@{
        'a candidate without a tree' = @({ }, @('-ReleaseCandidate', 'HEAD'), 'applies only with -PluriBotTree')
        'a candidate that names no commit' = @({ }, @('-PluriBotTree', $tree, '-ReleaseCandidate', 'no-such-commit'), 'does not name a commit')
        'a candidate other than HEAD' = @({ }, @('-PluriBotTree', $tree, '-ReleaseCandidate', $first), 'the tree is clean.')
        'a changed engine file' = @({ [IO.File]::WriteAllText((Join-Path $tree 'engine\source.txt'), "changed`r`n") }, @('-PluriBotTree', $tree, '-ReleaseCandidate', 'HEAD'), 'the tree is dirty')
        'an ignored file in the tools folder' = @({ & $git @('checkout', '--quiet', '--', 'engine'); [IO.File]::WriteAllText((Join-Path $tree 'tools\scratch.ignored'), "x`r`n") }, @('-PluriBotTree', $tree, '-ReleaseCandidate', 'HEAD'), 'the tree is dirty')
    }
    # A previous build's outputs stand in the output folder, and every refusal must leave them as they were.
    $null = New-Item -ItemType Directory -Force $output
    $previous = [ordered]@{ 'DLSS5-Bot.cmd' = "previous package`r`n"; 'DLSS5-Bot.cmd.sha256' = "previous hash`r`n"; 'build-record.json' = "{}`r`n" }
    foreach ($file in $previous.Keys) { [IO.File]::WriteAllText((Join-Path $output $file), $previous[$file]) }
    foreach ($name in $cases.Keys) {
        $null = & $cases[$name][0]
        $result = & $build ([string[]]$cases[$name][1])
        Assert-PluriBotTrue ($result.ExitCode -ne 0 -and $result.Text.Contains($cases[$name][2])) "The build did not refuse $name for its reason: $($result.Text)"
        foreach ($file in $previous.Keys) { Assert-PluriBotEqual ([IO.File]::ReadAllText((Join-Path $output $file))) $previous[$file] "The build refused $name but changed the previous $file." }
    }
    # A change outside what joining reads leaves the tree clean, so the build gets past the candidate check and fails only at the join,
    # which this throwaway tree cannot run.
    Remove-Item -LiteralPath (Join-Path $tree 'tools\scratch.ignored')
    [IO.File]::WriteAllText((Join-Path $tree 'docs\notes.txt'), "changed`r`n")
    $outside = & $build @('-PluriBotTree', $tree, '-ReleaseCandidate', 'HEAD')
    Assert-PluriBotTrue ($outside.ExitCode -ne 0 -and -not $outside.Text.Contains('the tree is dirty') -and $outside.Text.Contains('Join-Engine.ps1')) "A change outside engine/ and tools/ counted as dirty, or the build failed elsewhere: $($outside.Text)"
}

Invoke-PluriBotCase 'package build from a tree is the dev kind, a clean candidate the unmarked release kind, each recording its sources' {
    # live-input: the build reads this repository's mission, tools and Git state, which the baseline's inputs do not track.
    # A throwaway Pluri-Bot tree whose join script writes the candidate's engine form, so the build runs the real assembly of this repository's
    # mission. The output folder's name holds a space and %PATH%, which cmd would expand if a path reached its command line as text.
    $tree = Join-Path $script:ScratchRoot 'package-build-kind-tree'
    $null = New-Item -ItemType Directory -Force (Join-Path $tree 'engine'), (Join-Path $tree 'tools')
    [IO.File]::WriteAllBytes((Join-Path $tree 'engine\engine.cmd'), (ConvertTo-PluriBotEngineFormBytes $script:CandidateBytes))
    [IO.File]::WriteAllText((Join-Path $tree 'tools\Join-Engine.ps1'), "param([string]`$Output)`r`n[IO.File]::WriteAllBytes(`$Output, [IO.File]::ReadAllBytes((Join-Path `$PSScriptRoot '..\engine\engine.cmd')))`r`n")
    $git = { param([string[]]$Arguments) $text = (& git -C $tree -c user.name=suite -c user.email=suite@example.invalid -c commit.gpgsign=false @Arguments 2>&1 | Out-String); if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed: $text" }; $text.Trim() }
    $null = & $git @('init', '--quiet')
    $null = & $git @('add', '-A')
    $null = & $git @('commit', '--quiet', '-m', 'engine')
    $treeCommit = & $git @('rev-parse', 'HEAD')
    $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $repositoryCommit = (& git -C $repository rev-parse HEAD | Out-String).Trim()
    $repositoryClean = @(& git -C $repository status --porcelain --untracked-files=all --ignored -- mission-dlss5 engine tools).Count -eq 0
    $output = Join-Path $script:ScratchRoot 'package build %PATH% output'
    foreach ($kind in @('dev', 'release')) {
        $arguments = @('-PluriBotTree', $tree) + $(if ($kind -ceq 'release') { @('-ReleaseCandidate', $treeCommit) } else { @() })
        $text = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tools\Build-Package.ps1') -OutputDirectory $output @arguments 2>&1 | Out-String)
        Assert-PluriBotEqual $LASTEXITCODE 0 "The $kind build failed: $text"
        $identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes((Join-Path $output 'DLSS5-Bot.cmd'))) -Strict
        Assert-PluriBotEqual $identity.Mark $(if ($kind -ceq 'release') { $null } else { 'dev' }) "The $kind build carries the wrong build mark."
        Assert-PluriBotTrue ($identity.EngineSha256 -ceq $script:CandidateIdentity.EngineSha256 -and $identity.Sha256 -ceq $identity.PublishedSha256) "The $kind build is not a published package of the tree's engine."
        $record = Get-Content -LiteralPath (Join-Path $output 'build-record.json') -Raw | ConvertFrom-Json
        Assert-PluriBotTrue ($record.package_kind -ceq $kind -and $record.package_sha256 -ceq $identity.Sha256 -and $record.commit -ceq $repositoryCommit -and $record.source_clean -eq $repositoryClean) "The $kind build record does not name its kind, package and this repository's sources: $($record | ConvertTo-Json -Compress)"
        $expectedCandidate = if ($kind -ceq 'release') { $treeCommit } else { $null }
        Assert-PluriBotTrue ($record.engine_source.kind -ceq 'tree' -and $record.engine_source.commit -ceq $treeCommit -and $record.engine_source.clean -eq $true -and $record.engine_source.release_candidate -ceq $expectedCandidate) "The $kind build record does not name the tree: $($record.engine_source | ConvertTo-Json -Compress)"
        Assert-PluriBotEqual ([IO.File]::ReadAllText((Join-Path $output 'DLSS5-Bot.cmd.sha256'))) ($identity.Sha256 + "  DLSS5-Bot.cmd`n") "The $kind build's checksum file does not name its package."
    }
}

Invoke-PluriBotCase 'package pin update refuses a release whose tag names another engine version, before writing the pin' {
    # live-input: the pin update reads this repository's mission and vendored engine, which the baseline's inputs do not track.
    # The release's files as a download writes them: the candidate's engine form and the SHA-256 the release publishes for it, under a tag
    # one version above the engine's own.
    $download = Join-Path $script:ScratchRoot 'package-pin-tag'
    $null = New-Item -ItemType Directory -Force $download
    $form = ConvertTo-PluriBotEngineFormBytes $script:CandidateBytes
    [IO.File]::WriteAllBytes((Join-Path $download 'engine.cmd'), $form)
    [IO.File]::WriteAllText((Join-Path $download 'engine.cmd.sha256'), [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($form)) + "  engine.cmd`n")
    # The tool runs against a scratch copy of this repository's mission and engine files, so a regression that wrote the pin cannot reach the
    # working checkout.
    $repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $root = Join-Path $script:ScratchRoot 'package-pin-root'
    $null = New-Item -ItemType Directory -Force (Join-Path $root 'engine')
    Copy-Item -LiteralPath (Join-Path $repository 'mission-dlss5') -Destination (Join-Path $root 'mission-dlss5') -Recurse
    foreach ($name in @('engine.cmd', 'pin.json')) { Copy-Item -LiteralPath (Join-Path $repository "engine\$name") -Destination (Join-Path $root "engine\$name") }
    $hashes = { param([string]$Base) @('engine\engine.cmd', 'engine\pin.json') | ForEach-Object { [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $Base $_)))) } }
    $checkoutBefore = & $hashes $repository
    $scratchBefore = & $hashes $root
    $tag = 'v' + ($script:CandidateVersion + 1)
    $text = ConvertTo-PluriBotUnwrappedText (& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tools\Update-EnginePin.ps1') -Tag $tag -FromDirectory $download -Commit ('0' * 40) -Root $root 2>&1 | Out-String)
    Assert-PluriBotTrue ($LASTEXITCODE -ne 0 -and $text.Contains("Release $tag carries engine version $($script:CandidateVersion), not the version its tag names.")) "The pin update did not refuse the tag for its version: $text"
    Assert-PluriBotEqual ((& $hashes $root) -join ',') ($scratchBefore -join ',') 'The refused pin update changed the vendored engine or its pin.'
    # The tool pins the engine only from Pluri-Bot. The tag matches the engine here, so only the missing parameter refuses the other repository.
    $foreign = ConvertTo-PluriBotUnwrappedText (& pwsh -NoProfile -File (Join-Path $PSScriptRoot '..\tools\Update-EnginePin.ps1') -Tag "v$($script:CandidateVersion)" -Repository 'other/Pluri-Bot' -FromDirectory $download -Commit ('0' * 40) -Root $root 2>&1 | Out-String)
    Assert-PluriBotTrue ($LASTEXITCODE -ne 0 -and $foreign.Contains("A parameter cannot be found that matches parameter name 'Repository'.")) "The pin update did not refuse another repository: $foreign"
    Assert-PluriBotEqual ((& $hashes $root) -join ',') ($scratchBefore -join ',') 'The pin update for another repository changed the vendored engine or its pin.'
    Assert-PluriBotEqual ((& $hashes $repository) -join ',') ($checkoutBefore -join ',') 'The pin update touched the working checkout instead of the root it was given.'
}

Invoke-PluriBotCase 'package vendored test harness is the file its pin names' {
    # live-input: the case reads the harness pin, which the suite inputs do not track.
    $pin = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'harness-pin.json')) | ConvertFrom-Json
    Assert-PluriBotTrue ($pin.pluri_bot_commit -cmatch '\A[0-9a-f]{40}\z') "The harness pin names no full Pluri-Bot commit: $($pin.pluri_bot_commit)"
    $actual = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'PluriBotHarness.ps1'))))
    Assert-PluriBotEqual $actual $pin.harness_sha256 'tests/PluriBotHarness.ps1 differs from its pin. Change the harness in Pluri-Bot, then run tools/Update-HarnessPin.ps1.'
}
