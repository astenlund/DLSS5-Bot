param(
    [Parameter(Mandatory)][string]$Tag,
    [string]$Package = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'),
    [string]$RecordsRoot = (Join-Path $env:LOCALAPPDATA 'DLSS5-ADDER\release-records'),
    [string]$PluriBotTree = '',
    [string]$ReleaseCandidate = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The release procedure's verification of a candidate, before its tests and review: the package's bytes and identity, its engine, this
# repository's text files, the parse of the payload, the canonical slot's guard and, when the baseline is a release, prompt parity with it.
# Every check runs, and each prints PASS or FAIL; the script exits 1 when any fails. The release record must already name the candidate's
# hashes, which the review then clears and the tag later fixes.
# By default the engine check requires the pinned engine of the release record's Pluri-Bot release. Tree mode, which -PluriBotTree and
# -ReleaseCandidate select together for a package built from an unreleased engine, replaces it: the tree's HEAD must be the release-candidate
# commit with engine/ and tools/ clean, ignored files included, as tools/Build-Package.ps1 checks a tree, and the engine file that the tree's
# tools/Join-Engine.ps1 joins must have the package's engine SHA-256 and declare the release record's engine version.
if ([string]::IsNullOrEmpty($PluriBotTree) -ne [string]::IsNullOrEmpty($ReleaseCandidate)) { throw 'Tree mode needs both -PluriBotTree and -ReleaseCandidate; name both or neither.' }
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$Package = [IO.Path]::GetFullPath($Package)
$failures = [Collections.Generic.List[string]]::new()
$check = { param([string]$Name, [bool]$Passed, [string]$Detail = '') if ($Passed) { "PASS $Name" } else { $failures.Add($Name); "FAIL $Name $Detail" } }

function Get-Dlss5TextForm {
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    # The facts the text rules judge: a byte-order mark, bare CR or LF, a terminal newline and non-ASCII bytes.
    $bare = 0
    $nonAscii = 0
    for ($index = 0; $index -lt $Bytes.Length; $index++) {
        $byte = $Bytes[$index]
        if ($byte -gt 127) { $nonAscii++ }
        if ($byte -eq 13 -and ($index + 1 -ge $Bytes.Length -or $Bytes[$index + 1] -ne 10)) { $bare++ }
        if ($byte -eq 10 -and ($index -eq 0 -or $Bytes[$index - 1] -ne 13)) { $bare++ }
    }
    $bom = $Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF
    $terminal = $Bytes.Length -ge 2 -and $Bytes[$Bytes.Length - 2] -eq 13 -and $Bytes[$Bytes.Length - 1] -eq 10

    return [pscustomobject]@{ Bom = $bom; Bare = $bare; Terminal = $terminal; NonAscii = $nonAscii }
}

$bytes = [IO.File]::ReadAllBytes($Package)
$form = Get-Dlss5TextForm $bytes
& $check 'the package is ASCII with uniform CRLF and a terminal newline' (-not $form.Bom -and $form.Bare -eq 0 -and $form.Terminal -and $form.NonAscii -eq 0) "(bom $($form.Bom), bare $($form.Bare), terminal $($form.Terminal), non-ASCII $($form.NonAscii))"
# Every copy's reader refuses a package above 4 MiB, so no release may exceed it.
& $check 'the package is within the 4 MiB bound every reader holds' ($bytes.Length -le 4MB) "($($bytes.Length) bytes)"
# The repository's tracked text files, the historical package fixtures excepted, follow the same rules, since a release builds from them.
$tracked = @(& git -C $repository ls-files -- . ':!tests/fixtures/*.cmd')
if ($LASTEXITCODE -ne 0) { throw "Git cannot list the files of $repository" }
$offending = @(foreach ($name in $tracked) {
    $file = Join-Path $repository $name
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
    $text = Get-Dlss5TextForm ([IO.File]::ReadAllBytes($file))
    if ($text.Bom -or $text.Bare -gt 0 -or -not $text.Terminal -or $text.NonAscii -gt 0) { $name }
})
& $check 'every tracked text file is ASCII with uniform CRLF and a terminal newline' ($offending.Count -eq 0) ('(' + ($offending -join ', ') + ')')
$parse = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Parse-Candidate.ps1') -Path $Package 2>&1 | Out-String)
& $check 'the payload parses and calls no undefined engine command' ($LASTEXITCODE -eq 0 -and $parse.Contains('PARSE OK') -and -not $parse.Contains('UNDEFINED')) $parse.Trim()
. ([scriptblock]::Create((& (Join-Path $PSScriptRoot 'Get-PayloadDefinitions.ps1') -Path $Package))) -SelfPath $Package
$identity = Get-PluriBotBootstrapIdentity -Bytes $bytes -Strict
& $check 'the package is the candidate the release record names' ($identity.Sha256 -ceq $record.package_sha256 -and $identity.EngineSha256 -ceq $record.engine_sha256 -and $identity.MissionSha256 -ceq $record.mission_sha256) "(record $($record.package_sha256))"
& $check 'the package embeds the pair its tag names' ($identity.Version -eq $record.engine_version -and $identity.MissionVersion -eq $record.mission_version) "(v$($identity.Version)-$($identity.MissionVersion))"
& $check 'the package is a DLSS package of the release kind in published form' ($identity.MissionId -ceq 'dlss5' -and $identity.Sha256 -ceq $identity.PublishedSha256 -and $null -eq $identity.Mark -and $identity.PackageFile -ceq $script:Dlss5PackageName)
# Assembly can embed untracked files. Check their decoded bytes because the package's text scan sees only their base64 representation.
$embedded = @(foreach ($name in $identity.MissionFiles.Keys) {
    $text = Get-Dlss5TextForm ([byte[]]$identity.MissionFiles[$name])
    if ($text.Bom -or $text.Bare -gt 0 -or -not $text.Terminal -or $text.NonAscii -gt 0) { $name }
})
& $check 'every embedded mission file is ASCII with uniform CRLF and a terminal newline' ($embedded.Count -eq 0) ('(' + ($embedded -join ', ') + ')')
if ([string]::IsNullOrEmpty($PluriBotTree)) {
    $pin = Get-Content -LiteralPath (Join-Path $repository 'engine\pin.json') -Raw | ConvertFrom-Json -DateKind String
    & $check 'the package carries the pinned engine of the release record''s Pluri-Bot release' ($identity.EngineSha256 -ceq $pin.engine_sha256 -and $pin.pluri_bot_tag -ceq $record.pluri_bot_tag)
}
else {
    $PluriBotTree = [IO.Path]::GetFullPath($PluriBotTree)
    $head = (& git -C $PluriBotTree rev-parse HEAD 2>$null | Out-String).Trim()
    $headRead = $LASTEXITCODE -eq 0 -and $head -cmatch '^[0-9a-f]{40}$'
    $candidate = (& git -C $PluriBotTree rev-parse --verify --quiet ($ReleaseCandidate + '^{commit}') 2>$null | Out-String).Trim()
    $candidateRead = $LASTEXITCODE -eq 0 -and $candidate -cmatch '^[0-9a-f]{40}$'
    $treeStatus = @(& git -C $PluriBotTree status --porcelain --untracked-files=all --ignored -- engine tools 2>$null)
    $statusRead = $LASTEXITCODE -eq 0
    $treeDetail = "(HEAD $(if ($headRead) { $head } else { 'unreadable' }), release candidate $(if ($candidateRead) { $candidate } else { 'names no commit' }), engine/ and tools/ $(if (-not $statusRead) { 'unreadable' } elseif ($treeStatus.Count -eq 0) { 'clean' } else { 'dirty' }))"
    & $check 'the Pluri-Bot tree is clean at the release-candidate commit' ($headRead -and $candidateRead -and $statusRead -and $candidate -ceq $head -and $treeStatus.Count -eq 0) $treeDetail
    # The joined engine goes to a scratch folder of its own under this repository's .tmp\, which is removed whatever the join does.
    $joinFolder = Join-Path $repository ('.tmp\verify-candidate-' + [guid]::NewGuid().ToString('N'))
    $joined = Join-Path $joinFolder 'engine.cmd'
    $joinedSha256 = $null
    $joinedVersion = $null
    $joinError = ''
    try {
        & (Join-Path $PluriBotTree 'tools\Join-Engine.ps1') -Output $joined
        $joinedSha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($joined)))
        $declaration = Select-String -LiteralPath $joined -Pattern '^rem PLURI_BOT_ENGINE_VERSION=([1-9][0-9]{0,8})$' -CaseSensitive | Select-Object -First 1
        if ($null -ne $declaration) { $joinedVersion = [int]$declaration.Matches[0].Groups[1].Value }
    }
    catch { $joinError = $_.Exception.Message }
    finally { Remove-Item -LiteralPath $joinFolder -Recurse -Force -ErrorAction SilentlyContinue }
    & $check 'the package carries the engine that the Pluri-Bot release candidate joins' ($null -ne $joinedSha256 -and $joinedSha256 -ceq $identity.EngineSha256) "(joined $(if ($null -eq $joinedSha256) { "nothing: $joinError" } else { $joinedSha256 }))"
    & $check 'the joined engine declares the release record''s engine version' ($null -ne $joinedVersion -and $joinedVersion -eq $record.engine_version) "(declares $(if ($null -eq $joinedVersion) { 'no version' } else { $joinedVersion }))"
}
$project = [Text.Encoding]::UTF8.GetString([byte[]]$identity.MissionFiles['PROJECT.json']) | ConvertFrom-Json -DateKind String
& $check 'the mission keeps the default approval mode and declares its target' ($project.approval_mode -ceq 'default' -and $null -ne $project.PSObject.Properties['target'])
# The install's guard: the canonical slot still holds what the release record expects.
$slot = Join-Path $env:LOCALAPPDATA ('Pluri-Bot\' + $script:Dlss5PackageName)
$current = if (Test-Path -LiteralPath $slot -PathType Leaf) { [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($slot))) } else { $null }
$expected = if ($null -eq $record.canonical_before) { $null } else { [string]$record.canonical_before.sha256 }
& $check 'the canonical slot holds what the release record expects' ($current -ceq $expected) "(holds $(if ($null -eq $current) { 'nothing' } else { $current }))"
# A recorded readback identifies a published release locally. The candidate also names published predecessors whose outcomes might be missing.
$records = Read-Dlss5OtherReleaseRecords -Repository $repository -Tag $Tag
$published = @(foreach ($previous in $records.Values) {
    if ($null -ne (Get-Dlss5RecordField $previous.outcomes 'readback')) { $previous.tag }
})
if ($null -ne $record.last_published) { $published += $record.last_published.tag }
$published += @($record.failed_predecessors | ForEach-Object { $_.tag })
$baselineRefusals = @(Get-Dlss5BaselineRefusals -Record $record -Records $records -Published @($published | Sort-Object -Unique))
& $check 'the release record names the required baseline and interop predecessor' ($baselineRefusals.Count -eq 0) ($baselineRefusals -join ' ')
# The baseline's bytes: the fixture, or the release, which the baseline suite reads from the path its release-records folder keeps.
if ($record.baseline.source -ceq 'fixture') {
    $baseline = Join-Path $repository $record.baseline.path
    & $check 'the fixture baseline has the release record''s SHA-256' ([Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($baseline))) -ceq $record.baseline.sha256)
    # The first release of the new line renames the mission's identifiers throughout, so prompt parity with the legacy fixture would list
    # nearly every line; its review covers the prompt instead.
    'NOTE prompt parity is not checked against the legacy fixture baseline'
}
else {
    $folder = Join-Path $RecordsRoot $Tag
    $baseline = Join-Path $folder 'baseline.cmd'
    $fetch = ''
    $obtained = $true
    if (-not (Test-Path -LiteralPath $baseline -PathType Leaf)) {
        $fetch = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Get-ReleasePackage.ps1') -Tag $record.baseline.tag -Sha256 $record.baseline.sha256 -Output $baseline 2>&1 | Out-String).Trim()
        $obtained = $LASTEXITCODE -eq 0
    }
    $verified = $obtained -and (Test-Path -LiteralPath $baseline -PathType Leaf) -and [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($baseline))) -ceq $record.baseline.sha256
    & $check 'the release baseline has the release record''s SHA-256' $verified "(at $baseline) $fetch"
    if ($verified) {
        $pairsFile = Join-Path $folder 'prompt-changes.json'
        $parity = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Write-PromptChanges.ps1') -Tag $Tag -Output $pairsFile 2>&1 | Out-String)
        if ($LASTEXITCODE -eq 0) { $parity = (& pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Compare-PromptParity.ps1') -Baseline $baseline -Candidate $Package -PairsFile $pairsFile 2>&1 | Out-String) }
        & $check 'the prompts match the baseline''s apart from the recorded changes' ($LASTEXITCODE -eq 0 -and $parity.Contains('ALL PARITY CHECKS PASSED')) $parity.Trim()
    }
    else { & $check 'the prompts match the baseline''s apart from the recorded changes' $false '(the baseline could not be verified)' }
}
"candidate sha256 $($identity.Sha256), engine $($identity.EngineSha256), mission $($identity.MissionSha256)"
if ($failures.Count -gt 0) { "$($failures.Count) VERIFICATION CHECKS FAILED"; exit 1 }
'ALL VERIFICATION CHECKS PASSED'
