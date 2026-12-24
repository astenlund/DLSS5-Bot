param(
    # The full hash of the Pluri-Bot commit whose test harness to vendor.
    [Parameter(Mandatory)][string]$Commit,
    # The repository whose tests/ holds the harness and its pin.
    [string]$Root = (Join-Path $PSScriptRoot '..')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repository = 'astenlund/Pluri-Bot'

# Vendors Pluri-Bot's test harness: reads tests/PluriBotHarness.ps1 at a commit that Pluri-Bot's main holds, and writes the file and its pin,
# which names the commit and the file's SHA-256, together. The harness has a pin of its own because Pluri-Bot changes it apart from its
# engine releases. The suite fails when the vendored file differs from the pin, so a change to the harness is made in Pluri-Bot and arrives
# here through this tool. Nothing is written until every check has passed.
if ($Commit -cnotmatch '\A[0-9a-f]{40}\z') { throw "Not a full lowercase commit hash: $Commit" }
$tests = Join-Path ([IO.Path]::GetFullPath($Root)) 'tests'
# The status says where main stands relative to the commit: a commit that main holds has main ahead of it or identical to it.
$status = (& gh api "repos/$repository/compare/$Commit...main" --jq '.status' | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { throw "Commit $Commit could not be compared with main of $repository." }
if ($status -cnotin @('ahead', 'identical')) { throw "Commit $Commit is not on main of $repository ($status)." }
# The base64 form keeps the file's bytes, which PowerShell would decode and split into lines if gh wrote the file itself.
$content = (& gh api "repos/$repository/contents/tests/PluriBotHarness.ps1?ref=$Commit" --jq '.content' | Out-String).Trim()
if ($LASTEXITCODE -ne 0 -or $content.Length -eq 0) { throw "tests/PluriBotHarness.ps1 could not be read at commit $Commit." }
$bytes = [Convert]::FromBase64String($content)
$sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($bytes))
$newline = [string][char]13 + [char]10
$pin = '{' + $newline + '  "pluri_bot_commit": "' + $Commit + '",' + $newline + '  "harness_sha256": "' + $sha256 + '"' + $newline + '}' + $newline
[IO.File]::WriteAllBytes((Join-Path $tests 'PluriBotHarness.ps1'), $bytes)
[IO.File]::WriteAllBytes((Join-Path $tests 'harness-pin.json'), [Text.UTF8Encoding]::new($false).GetBytes($pin))
"pinned the test harness from $repository $Commit, sha256 $sha256"
