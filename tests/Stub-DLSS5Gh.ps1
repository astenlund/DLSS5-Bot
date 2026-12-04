# Stands in for gh in the publication cases, which copy it as gh.ps1 into a folder they put first on the child's PATH, so a release tool's
# `& gh` runs it in the tool's own process. DLSS5_TEST_GH_PLAN names a JSON plan: {log, rules: [{match, times?, exit?, stdout?, files?}]}.
# Each call appends its arguments as one JSON array line to the log, then takes the first rule whose match (a regex over the arguments
# joined with single spaces) matches and whose times, when given, are not used up. The rule's stdout goes to the pipeline, as gh's output
# would, and its exit code becomes the call's. A rule with files answers `release download`: it writes each named file whose name a
# --pattern argument names into the --dir argument, from the path the plan gives. A call that no rule answers fails with exit 99.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$planPath = $env:DLSS5_TEST_GH_PLAN
$plan = [IO.File]::ReadAllText($planPath) | ConvertFrom-Json -AsHashtable -DateKind String
$arguments = @($args | ForEach-Object { [string]$_ })
[IO.File]::AppendAllText($plan['log'], (ConvertTo-Json -InputObject $arguments -Compress) + "`r`n", [Text.UTF8Encoding]::new($false))
$joined = $arguments -join ' '
$usesPath = $planPath + '.uses.json'
$uses = if (Test-Path -LiteralPath $usesPath) { [IO.File]::ReadAllText($usesPath) | ConvertFrom-Json -AsHashtable } else { @{} }
$rules = @($plan['rules'])
for ($index = 0; $index -lt $rules.Count; $index++) {
    $rule = $rules[$index]
    if ($joined -cnotmatch $rule['match']) { continue }
    $key = [string]$index
    $used = if ($uses.ContainsKey($key)) { [int]$uses[$key] } else { 0 }
    if ($rule.ContainsKey('times') -and $used -ge [int]$rule['times']) { continue }
    $uses[$key] = $used + 1
    [IO.File]::WriteAllText($usesPath, (ConvertTo-Json -InputObject $uses -Compress), [Text.UTF8Encoding]::new($false))
    if ($rule.ContainsKey('files')) {
        $directory = $arguments[[Array]::IndexOf($arguments, '--dir') + 1]
        $patterns = @(for ($at = 0; $at -lt $arguments.Count - 1; $at++) { if ($arguments[$at] -ceq '--pattern') { $arguments[$at + 1] } })
        foreach ($name in $rule['files'].Keys) {
            if ($name -cin $patterns) { [IO.File]::Copy($rule['files'][$name], (Join-Path $directory $name), $true) }
        }
    }
    if ($rule.ContainsKey('stdout')) { [string]$rule['stdout'] }
    exit $(if ($rule.ContainsKey('exit')) { [int]$rule['exit'] } else { 0 })
}
[Console]::Error.WriteLine('The gh stub has no rule for: ' + $joined)
exit 99
