param(
    # A DLSS package to rehearse with: the release's read-back package, or a build of the candidate, whose build mark is removed so it
    # stands in for a release build, as the suite's candidate does.
    [Parameter(Mandatory)][string]$Package,
    # The folder whose runtime state is copied, this machine's legacy folder unless a test names another.
    [string]$Source = (Join-Path $env:LOCALAPPDATA 'DLSS5-ADDER')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Rehearses the switchover on a copy of this machine's runtime state under the legacy folder's test-runs directory. It leaves out the
# contents of the frozen archive, the root scratch directory and the review records. It copies only the console-delegation recovery
# record from test-runs if that record exists.
# The runner stops after one item moves and then resumes through installation. It checks that the carried files the switchover does
# not edit arrive unchanged, that the new folder holds no legacy trust, and that the new engine reads the carried location records.
# The switchover cases in tests/Test-DLSS5Switchover.ps1 exercise the legacy launches, game-copy replacement and release transitions
# in isolated stores. The real switchover runs the live check. The rehearsal writes only inside its own folder.
$name = [IO.Path]::GetFileNameWithoutExtension($PSCommandPath)
$Source = [IO.Path]::GetFullPath($Source)
$root = Join-Path $Source ('test-runs\switchover-rehearsal-' + [Guid]::NewGuid().ToString('N'))
$localAppData = Join-Path $root 'localappdata'
$old = Join-Path $localAppData 'DLSS5-ADDER'
$new = Join-Path $localAppData 'Pluri-Bot'
$skipped = @('development', 'test-runs', '.tmp', 'review-data')
$null = New-Item -ItemType Directory -Force $old, $new
[IO.File]::WriteAllText((Join-Path $new 'test-store.marker'), "isolated test store`r`n", [Text.ASCIIEncoding]::new())
foreach ($entry in Get-ChildItem -LiteralPath $Source -Force) {
    if ($entry.Name -ceq 'review-data' -and $entry.PSIsContainer) {
        $null = New-Item -ItemType Directory -Path (Join-Path $old $entry.Name)
        continue
    }
    if ($entry.Name -cin $skipped) { continue }
    Copy-Item -LiteralPath $entry.FullName -Destination (Join-Path $old $entry.Name) -Recurse -Force
}
# The archive and the test scratch the switchover keeps or moves are present, without their contents.
$null = New-Item -ItemType Directory -Force (Join-Path $old 'development'), (Join-Path $old 'test-runs')
$restore = Join-Path $Source 'test-runs\console-delegation-restore.json'
if (Test-Path -LiteralPath $restore) { Copy-Item -LiteralPath $restore -Destination (Join-Path $old 'test-runs') }
"$name copied $Source into $old, leaving out the contents of $($skipped -join ', ')"

# The release: the package without its build mark, a fixture release record and a passing readback.
$lines = [Collections.Generic.List[string]]::new([IO.File]::ReadAllText([IO.Path]::GetFullPath($Package), [Text.UTF8Encoding]::new($false, $true)).Split("`r`n"))
$lines.RemoveAll([Predicate[string]]{ param($line) $line.StartsWith('rem PLURI_BOT_' + 'BUILD=', [StringComparison]::Ordinal) }) | Out-Null
$release = Join-Path $root 'DLSS5-Bot.cmd'
[IO.File]::WriteAllText($release, ($lines -join "`r`n"), [Text.UTF8Encoding]::new($false))
. ([scriptblock]::Create((& (Join-Path $PSScriptRoot 'Get-PayloadDefinitions.ps1') -Path $release))) -SelfPath $release
$identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($release)) -Strict
$tag = 'v' + [string]$identity.Version + '-' + [string]$identity.MissionVersion
$record = [ordered]@{
    schema = 1; tag = $tag; engine_version = $identity.Version; mission_version = $identity.MissionVersion; pluri_bot_tag = 'v' + $identity.Version
    package_sha256 = $identity.Sha256; engine_sha256 = $identity.EngineSha256; mission_sha256 = $identity.MissionSha256
    baseline = [ordered]@{ source = 'fixture'; path = 'tests/fixtures/DLSS5-ADDER.v67.cmd'; sha256 = ('0' * 64) }
    interop_predecessor = $null; failed_predecessors = @(); last_published = $null; canonical_before = $null; changed_cases = @(); prompt_changes = @(); commit = $null; outcomes = [ordered]@{}
}
$recordPath = Join-Path $root 'record.json'
[IO.File]::WriteAllText($recordPath, (ConvertTo-Json -InputObject $record -Depth 5), [Text.UTF8Encoding]::new($false))
$records = Join-Path $old ('release-records\' + $tag)
$readback = Join-Path $records 'readback'
$null = New-Item -ItemType Directory -Force $readback
$readbackPackage = Join-Path $readback 'DLSS5-Bot.cmd'
[IO.File]::Copy($release, $readbackPackage, $true)
[IO.File]::WriteAllText((Join-Path $records 'publication.json'), (ConvertTo-Json -InputObject ([ordered]@{ tag = $tag; readback = 'pass'; package_sha256 = $identity.Sha256 })), [Text.UTF8Encoding]::new($false))

# What the switchover should carry unchanged: every file but the trust files it edits, the shared agent context it rewrites and the
# legacy stage it sets aside.
$edited = @('engine\ENGINE.md', 'DLSS5_MACHINE_NOTES.md', 'AGENTS.md', 'updates\stage.json', 'updates\DLSS5-ADDER.staged.cmd', 'DLSS5-ADDER.cmd')
$kept = @('development', 'CLAUDE.md', '.gitignore', '.claude', '.nightshift', '.idea-ledger.lock', '.bootstrap.lock')
$before = @{}
foreach ($file in Get-ChildItem -LiteralPath $old -Recurse -Force -File) {
    $relative = $file.FullName.Substring($old.Length + 1)
    if ($relative -cin $edited -or $relative.Split('\')[0] -cin $kept) { continue }
    $before[$relative] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
}

$prior = $env:LOCALAPPDATA
$switchover = Join-Path $PSScriptRoot 'Invoke-Switchover.ps1'
try {
    $env:LOCALAPPDATA = $localAppData
    & pwsh -NoProfile -File $switchover -Tag $tag -Package $readbackPackage -RecordPath $recordPath -Rehearsal -StopAfter 'move-item'
    if ($LASTEXITCODE -ne 0) { throw "$name stopped before it could resume the move (exit $LASTEXITCODE). The rehearsal store is $root." }

    $journal = Get-Content -LiteralPath (Join-Path $old 'switchover.json') -Raw | ConvertFrom-Json -DateKind String
    $items = @($journal.items)
    $left = @($items | Where-Object { Test-Path -LiteralPath (Join-Path $old $_) })
    $moved = @($items | Where-Object { Test-Path -LiteralPath (Join-Path $new $_) })
    if ($moved.Count -ne 1 -or $left.Count -eq 0 -or $left.Count -ne ($items.Count - 1) -or $moved[0] -cin $left) {
        throw "$name expected exactly one item to move and all other items to remain in the old folder. The rehearsal store is $root."
    }
    "$name stopped after moving $($moved[0]), with $($left.Count) items left to move."

    & pwsh -NoProfile -File $switchover -Tag $tag -Package $readbackPackage -RecordPath $recordPath -Rehearsal -StopAfter 'install'
    if ($LASTEXITCODE -ne 0) { throw "$name stopped while resuming through the install (exit $LASTEXITCODE). The rehearsal store is $root." }
}
finally { $env:LOCALAPPDATA = $prior }

$changed = @(foreach ($relative in $before.Keys | Sort-Object) {
    $path = Join-Path $new $relative
    if (-not (Test-Path -LiteralPath $path)) { "missing $relative" }
    elseif ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $before[$relative]) { "changed $relative" }
})
$legacy = @(foreach ($relative in @('engine\ENGINE.md', 'DLSS5_MACHINE_NOTES.md')) {
    $path = Join-Path $new $relative
    if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllLines($path) | Where-Object { $_.StartsWith('### bootstrap_', [StringComparison]::Ordinal) } }
})
"$name carried $($before.Count) files; $($changed.Count) did not arrive unchanged$(if ($changed.Count -gt 0) { ': ' + ($changed -join '; ') })"
"$name legacy trust lines left in the new folder: $($legacy.Count)"
$locationFailures = 0
$env:LOCALAPPDATA = $localAppData
try {
    foreach ($folder in @(Get-PluriBotLocationFolders)) {
        try {
            $read = Read-PluriBotLocationRecord -FolderPath $folder.Path
            $game = [string]$read.Notes['location_path']
            if ($game -cmatch '\A[A-Za-z]:\z') { $game += [char]92 }
            try { $attributes = [IO.File]::GetAttributes($game) }
            catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
                "$name read location $($folder.Name). Its game folder is absent."
                continue
            }
            if (($attributes -band [IO.FileAttributes]::Directory) -eq 0) {
                "$name read location $($folder.Name). Its recorded path points to a file."
                continue
            }
            $location = Get-PluriBotLocationIdentity -PackagePath (Join-Path $game 'DLSS5-Bot.cmd')
            $state = Get-PluriBotLocationState -Location $location
            if ($state.Relation -cnotin @('same', 'case') -or $state.Record.Path -cne $read.Path) {
                throw "The game folder did not find this record as its own. The engine reported $($state.Relation)."
            }
            "$name read location $($folder.Name). The engine reported $($state.Relation)."
        }
        catch {
            $locationFailures++
            "$name could not verify location $($folder.Name) ($($_.Exception.Message))."
        }
    }
}
finally { $env:LOCALAPPDATA = $prior }
"$name store $root"
if ($changed.Count -gt 0 -or $legacy.Count -gt 0 -or $locationFailures -gt 0) { exit 1 }
