param([Parameter(Mandatory)][string]$Baseline, [string]$Candidate = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'), [Parameter(Mandatory)][string]$PairsFile)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Renders the baseline's and the candidate's DLSS mission prompts from identical inputs in every mode, with and without a task, each in its own process,
# and requires them to match after normalizing exactly the per-release identity (bootstrap_version, the bootstrap_engine_sha256 and
# mission_sha256 lines, and the per-launch prompt id in the section folder name). The renderer reverses recorded changes to mission files
# before rendering, including an added or removed instruction file, so both releases render the same set of instruction files. This script reverses the other recorded changes in the rendered candidate prompts and checks that each one applied.
# It also compares the instruction files.
# Each run renders into a folder of its own, so two concurrent runs cannot read each other's renders.
$work = Join-Path $PSScriptRoot ('..\.tmp\parity-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Force -Path $work
$renders = @{}
try {
    foreach ($side in @(@('baseline', $Baseline), @('candidate', $Candidate))) {
        $output = Join-Path $work ($side[0] + '.json')
        $mapping = @()
        if ($side[0] -ceq 'candidate' -and (Test-Path -LiteralPath $PairsFile)) {
            $mapping = @('-PairsFile', [IO.Path]::GetFullPath($PairsFile))
        }
        & pwsh -NoProfile -File (Join-Path $PSScriptRoot 'Render-MissionPrompts.ps1') -Package $side[1] -OutputPath $output @mapping
        if ($LASTEXITCODE -ne 0) { throw "Rendering failed for $($side[1])." }
        $renders[$side[0]] = Get-Content -Raw -LiteralPath $output | ConvertFrom-Json -AsHashtable
    }
}
finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }

function Get-Normalized([string]$Text) {
    $result = [regex]::Replace($Text, 'bootstrap_engine_sha256: [0-9a-f]{64}\r\nmission_sha256: [0-9a-f]{64}', 'BOOTSTRAP-IDENTITY')
    $result = [regex]::Replace($result, 'bootstrap_version: [0-9]+', 'bootstrap_version: VERSION')

    return [regex]::Replace($result, '(?:dlss5|pluri-bot)-agent-sections-[0-9a-f]{32}', 'agent-sections-ID')
}

$newline = [string][char]13 + [char]10
$renderedChanges = @(if (Test-Path -LiteralPath $PairsFile) {
    foreach ($pair in (Get-Content -Raw -LiteralPath $PairsFile | ConvertFrom-Json).pairs) {
        if ($null -ne $pair.PSObject.Properties['file']) { continue }
        $before = Get-Normalized ($pair.before.Replace($newline, "`n").Replace("`n", $newline))
        $after = Get-Normalized ($pair.after.Replace($newline, "`n").Replace("`n", $newline))
        if ($after.Length -eq 0 -or $before -ceq $after) { throw "The rendered prompt change '$($pair.where)' has no distinct after text to match." }
        [pscustomobject]@{ Where = $pair.where; Before = $before; After = $after }
    }
})
$applied = [Collections.Generic.HashSet[int]]::new()
$failures = 0
$keys = @($renders['baseline'].Keys) + @($renders['candidate'].Keys) | Sort-Object -Unique
foreach ($key in $keys) {
    if (-not $renders['baseline'].ContainsKey($key) -or -not $renders['candidate'].ContainsKey($key)) { $failures++; "FAIL $key is rendered by only one release"; continue }
    $left = Get-Normalized $renders['baseline'][$key]
    $right = Get-Normalized $renders['candidate'][$key]
    if (-not $key.StartsWith('file|', [StringComparison]::Ordinal)) {
        for ($change = 0; $change -lt $renderedChanges.Count; $change++) {
            $pair = $renderedChanges[$change]
            $start = $right.IndexOf($pair.After, [StringComparison]::Ordinal)
            if ($start -lt 0) { continue }
            if ($right.IndexOf($pair.After, $start + 1, [StringComparison]::Ordinal) -ge 0) {
                throw "The recorded change '$($pair.Where)' is ambiguous in the candidate prompt $key."
            }
            $right = $right.Remove($start, $pair.After.Length).Insert($start, $pair.Before)
            [void]$applied.Add($change)
        }
    }
    if ($left -cne $right) {
        $failures++
        $index = 0
        while ($index -lt [Math]::Min($left.Length, $right.Length) -and $left[$index] -ceq $right[$index]) { $index++ }
        "FAIL $key first difference at $index"
        '  baseline: ' + $left.Substring([Math]::Max(0, $index - 80), [Math]::Min(240, $left.Length - [Math]::Max(0, $index - 80)))
        '  candidate: ' + $right.Substring([Math]::Max(0, $index - 80), [Math]::Min(240, $right.Length - [Math]::Max(0, $index - 80)))
    }
    else { "PASS $key" }
}
for ($change = 0; $change -lt $renderedChanges.Count; $change++) {
    if (-not $applied.Contains($change)) {
        $failures++
        "FAIL recorded change not found in any candidate prompt: $($renderedChanges[$change].Where)"
    }
}
if ($failures -gt 0) { throw "$failures parity checks failed." }
'ALL PARITY CHECKS PASSED'
