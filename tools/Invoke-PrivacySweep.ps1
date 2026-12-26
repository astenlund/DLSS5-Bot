param(
    [string]$TermsPath = (Join-Path $env:LOCALAPPDATA 'Pluri-Bot\release-records\sweep-terms.txt'),
    [string]$Root = (Join-Path $PSScriptRoot '..'),
    [string]$Revision = '',
    [string]$Range = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Sweeps for machine-specific and personal data before a push: the literal terms of the author's machine and account, kept outside the
# repository in -TermsPath, one per line and matched case-insensitively as whole words, and generic patterns for home paths, email addresses,
# tokens and keys. By default it sweeps the working tree's tracked and untracked unignored files; with -Revision, the files as that revision
# holds them; with -Range (such as origin/main..HEAD, or HEAD for a first push), every commit in the range: its message and each file it adds
# or changes, as that commit holds it, so text added in one unpushed commit and removed in a later one is still found. Lines naming a file in
# -Root's .privacy-exempt (path, then a tab and the reason) are reported as exempt, for content already public in published form. Any other
# hit fails the sweep, and so does any read that fails.
$Root = [IO.Path]::GetFullPath($Root)
if ($Revision.Length -gt 0 -and $Range.Length -gt 0) { throw 'Give -Revision or -Range, not both.' }
if (-not (Test-Path -LiteralPath $TermsPath -PathType Leaf)) { throw "The sweep terms are missing: $TermsPath. The sweep cannot run without them." }
$lines = @([IO.File]::ReadAllLines($TermsPath) | ForEach-Object { $_.Trim() } | Where-Object { $_.Length -gt 0 -and -not $_.StartsWith('#', [StringComparison]::Ordinal) })
# An "allow: <text>" line names a value that is public by the author's decision, such as the commit address; it is removed before matching.
$allowed = @($lines | Where-Object { $_.StartsWith('allow:', [StringComparison]::Ordinal) } | ForEach-Object { $_.Substring(6).Trim() } | Where-Object { $_.Length -gt 0 })
$terms = @($lines | Where-Object { -not $_.StartsWith('allow:', [StringComparison]::Ordinal) })
if ($terms.Count -eq 0) { throw 'The sweep terms file holds no terms.' }
$patterns = [ordered]@{
    # A home folder other than the generic names tests use as fixture values.
    'home path' = '(?i)[a-z]:[\\/]+users[\\/]+(?!(<user>|public|default|s)[\\/])[^\\/\s''"`]+'
    'email address' = '(?i)\b[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}\b'
    'token or key' = '(gh[po]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,}|sk-ant-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----)'
}
# Whole words only, so a term does not match inside a longer public name such as the GitHub owner's. Terms are reported by their position
# in the terms file, never by their text.
for ($index = 0; $index -lt $terms.Count; $index++) { $patterns['term ' + ($index + 1)] = '(?i)(?<![A-Za-z0-9])' + [regex]::Escape($terms[$index]) + '(?![A-Za-z0-9])' }
$exempt = @{}
$exemptPath = Join-Path $Root '.privacy-exempt'
if (Test-Path -LiteralPath $exemptPath) {
    foreach ($line in [IO.File]::ReadAllLines($exemptPath)) { if ($line.Contains("`t")) { $exempt[$line.Split("`t")[0]] = $line.Split("`t", 2)[1] } }
}

function Read-GitText([string[]]$Arguments) {
    $output = @(& git -C $Root @Arguments)
    if ($LASTEXITCODE -ne 0) { throw "git $($Arguments -join ' ') failed, so the sweep did not cover it." }

    return $output -join "`n"
}

# The sweep passes addresses at the names reserved for testing and documentation (RFC 2606 and RFC 6761), because they are fixture values.
# This also passes a password in a URL whose host is such a name, as in http://user:secret@dev.localhost/. The sweep also passes a match
# that starts directly after ://, which is the user name of a URL such as https://user@host/. A token in that position therefore passes
# unless a token pattern above catches it. A password after the user name still fails the sweep at a host that is not a reserved name,
# because its match starts after the colon, not after ://.
function Test-FixtureAddress([Text.RegularExpressions.Match]$Match, [string]$Text) {
    $domain = $Match.Value.Substring($Match.Value.IndexOf('@') + 1).ToLowerInvariant()
    foreach ($reserved in @('example.com', 'example.net', 'example.org', 'example', 'invalid', 'test', 'localhost')) {
        if ($domain -ceq $reserved -or $domain.EndsWith('.' + $reserved, [StringComparison]::Ordinal)) { return $true }
    }

    return $Match.Index -ge 3 -and $Text.Substring($Match.Index - 3, 3) -ceq '://'
}

# Each item is a label, the file path that .privacy-exempt keys on (empty for a commit message), and the arguments with which Git prints its
# text, or none for a file of the working tree.
$items = [Collections.Generic.List[object]]::new()
if ($Range.Length -gt 0) {
    foreach ($commit in @((Read-GitText @('rev-list', '--reverse', $Range)).Split("`n", [StringSplitOptions]::RemoveEmptyEntries))) {
        $short = $commit.Substring(0, 12)
        $items.Add([pscustomobject]@{ Label = "$short message"; Path = ''; GitArguments = @('log', '-1', '--format=%B', $commit) })
        # A merge commit lists the files it changes against its first parent, so content only a merge introduces is still swept.
        foreach ($file in @((Read-GitText @('diff-tree', '--no-commit-id', '--root', '-r', '-m', '--first-parent', '--name-only', '--diff-filter=d', $commit)).Split("`n", [StringSplitOptions]::RemoveEmptyEntries) | Select-Object -Unique)) {
            $items.Add([pscustomobject]@{ Label = "$short $file"; Path = $file; GitArguments = @('show', ($commit + ':' + $file)) })
        }
    }
}
elseif ($Revision.Length -gt 0) {
    foreach ($file in @((Read-GitText @('ls-tree', '-r', '--name-only', $Revision)).Split("`n", [StringSplitOptions]::RemoveEmptyEntries))) {
        $items.Add([pscustomobject]@{ Label = $file; Path = $file; GitArguments = @('show', ($Revision + ':' + $file)) })
    }
}
else {
    foreach ($file in @((Read-GitText @('ls-files', '--cached', '--others', '--exclude-standard')).Split("`n", [StringSplitOptions]::RemoveEmptyEntries))) {
        $items.Add([pscustomobject]@{ Label = $file; Path = $file; GitArguments = $null })
    }
}
$hits = 0
$exemptHits = 0
foreach ($item in $items) {
    $text = if ($null -eq $item.GitArguments) { [IO.File]::ReadAllText((Join-Path $Root $item.Path)) } else { Read-GitText $item.GitArguments }
    foreach ($value in $allowed) { $text = [regex]::Replace($text, [regex]::Escape($value), ' ', [Text.RegularExpressions.RegexOptions]::IgnoreCase) }
    foreach ($name in $patterns.Keys) {
        $matched = @([regex]::Matches($text, $patterns[$name]))
        if ($name -ceq 'email address') { $matched = @($matched | Where-Object { -not (Test-FixtureAddress $_ $text) }) }
        if ($matched.Count -eq 0) { continue }
        if ($item.Path.Length -gt 0 -and $exempt.ContainsKey($item.Path)) { $exemptHits += $matched.Count; "EXEMPT $($item.Label) ($name, $($matched.Count)): $($exempt[$item.Path])"; continue }
        $hits += $matched.Count
        "HIT $($item.Label) ($name, $($matched.Count))"
    }
}
"swept $($items.Count) items: $hits hits, $exemptHits exempt"
if ($hits -gt 0) { exit 1 }
