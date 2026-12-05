param([Parameter(Mandatory)][string]$Baseline, [string]$Candidate = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Compares the host launch functions of the baseline and the candidate by their exact text, the evidence that a release changes no host
# launch behavior and may carry the account check and approval mode probe records forward. Exit code 0 means the functions are unchanged,
# and 3 means that some changed, so fresh probe records of the candidate must stand in for the comparison. Any other exit code means that
# the comparison could not decide, as when the candidate calls a helper this file does not classify, and no probe record stands in for it.
# The compared functions decide what the host is started with (its command, arguments, working directory and environment), start it, or
# run and read claude auth status for the account check.
$names = @('Resolve-PluriBotAgentCommand', 'Get-PluriBotModelConfiguration', 'Resolve-PluriBotLaunchConfiguration', 'Assert-PluriBotApprovalModeSupported', 'Assert-PluriBotClaudeAccount', 'Select-PluriBotAgent', 'Get-PluriBotApprovalArguments', 'Get-PluriBotAgentPrefixArguments', 'Start-PluriBotAgentProcess', 'Get-PluriBotAgentInstruction', 'Invoke-PluriBotInteractiveAgent', 'ConvertTo-PluriBotBatchArgument', 'Invoke-PluriBotBoundedCapture', 'New-PluriBotHiddenProcessStartInfo', 'Stop-PluriBotProcessDescendants', 'ConvertFrom-PluriBotJsonObject')
# Every payload function that a compared function calls directly, or that the account check and approval mode probes call, is either
# compared or exempt here with the reason that its text cannot change what those probes observe. A helper in neither list stops the
# comparison until this file classifies it, so the comparison cannot silently lose part of the behavior the carried records describe.
$exempt = [ordered]@{
    'Get-PluriBotDisplayName' = 'names the package in messages'
    'Get-PluriBotPackageWriteRemedy' = 'words the remedy of a refusal'
    'Get-PluriBotMachineConfigRefusal' = 'words the refusal of an unusable machine config'
    'Get-PluriBotInnermostMessage' = 'reads the message of a launch failure'
    'Read-PluriBotMachineConfig' = 'reads the machine config from the store; the compared callers decide what its fields do to the launch'
    'Test-PluriBotModelName' = 'validates a model name from the environment before Get-PluriBotModelConfiguration passes it on'
    'Get-PluriBotNotificationBlock' = 'writes the update notice into the instruction text, which the probes do not send'
    'New-PluriBotGuardedDirectory' = 'creates the prompt folder'
    'New-PluriBotPromptSectionDirectory' = 'creates the prompt section folder'
    'Write-PluriBotGuardedNewFile' = 'writes the prompt files'
    'Remove-PluriBotAgentPromptFiles' = 'removes the prompt files after the launch'
    'Remove-PluriBotGuardedFile' = 'removes a partly written prompt file'
    'ConvertFrom-PluriBotProjectConfig' = 'reads the mission configuration; the approval mode probe calls it only to build each cell''s approval mode'
}
$probes = @('Probe-AccountCheck.ps1', 'Probe-ApprovalModes.ps1')
# From v62 Invoke-PluriBotInteractiveAgent holds these whole status lines, which record for its caller whether the prompt files were written
# and the failure message; none feeds the host's arguments, environment, working directory or start. Each must occur exactly once in the
# candidate, between lines starting with its Above and Below prefixes, and the same in the baseline wherever the baseline has it (v61 has
# none, v62 and later all). They are removed from both sides, and what remains must be equal, so any other difference fails.
$statusLines = [ordered]@{
    'Invoke-PluriBotInteractiveAgent' = @(
        [pscustomobject]@{ Line = '    $script:PluriBotAgentPromptWritten = $false'; Above = '    $script:PluriBotAgentStarted = $false'; Below = '    $script:PluriBotAgentFailure = $null' },
        [pscustomobject]@{ Line = '    $script:PluriBotAgentFailure = $null'; Above = '    $script:PluriBotAgentPromptWritten = $false'; Below = '    if ($PromptId -cnotmatch ' },
        [pscustomobject]@{ Line = '        $script:PluriBotAgentPromptWritten = $true'; Above = '        $written.Add([pscustomobject]@{ Snapshot = (Write-PluriBotGuardedNewFile -Path $promptPath '; Below = '        $batchAgent = ' },
        [pscustomobject]@{ Line = '        $script:PluriBotAgentFailure = Get-PluriBotInnermostMessage $_.Exception'; Above = '    catch {'; Below = '        # Only a failed create-new write carries an owned snapshot' }
    )
}

function Get-FunctionAsts([string]$Path) {
    $text = [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
    $begin = '### === POWERSHELL_PAYLOAD_' + 'BEGIN ==='
    $end = '### === POWERSHELL_PAYLOAD_' + 'END ==='
    $payload = $text.Substring($text.IndexOf($begin) + $begin.Length, $text.LastIndexOf($end) - $text.IndexOf($begin) - $begin.Length)
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($payload, [ref]$tokens, [ref]$errors)
    $map = @{}
    foreach ($function in $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $map[$function.Name] = $function }

    return $map
}

function Get-CalledNames([Management.Automation.Language.Ast]$Ast) {
    return @($Ast.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $null -ne $_ } | Sort-Object -Unique)
}

function Remove-StatusLines([string]$Name, [string]$Text, [string]$Side, [switch]$Required) {
    # Checks every listed status line in place on the original text, then removes those present; returns the remaining text.
    $lines = [string[]]($Text -split "`r`n")
    $drop = [Collections.Generic.HashSet[int]]::new()
    foreach ($entry in $statusLines[$Name]) {
        $at = @(for ($index = 0; $index -lt $lines.Length; $index++) { if ($lines[$index] -ceq $entry.Line) { $index } })
        if ($at.Count -eq 0 -and -not $Required) { continue }
        if ($at.Count -ne 1) { throw "Status line occurs $($at.Count) times in $Name ($Side): $($entry.Line)" }
        $index = $at[0]
        if ($index -eq 0 -or -not $lines[$index - 1].StartsWith($entry.Above, [StringComparison]::Ordinal)) { throw "Status line is not below its anchor in $Name ($Side): $($entry.Line)" }
        if ($index + 1 -ge $lines.Length -or -not $lines[$index + 1].StartsWith($entry.Below, [StringComparison]::Ordinal)) { throw "Status line is not above its anchor in $Name ($Side): $($entry.Line)" }
        $null = $drop.Add($index)
    }

    return [string]::Join("`r`n", @(for ($index = 0; $index -lt $lines.Length; $index++) { if (-not $drop.Contains($index)) { $lines[$index] } }))
}

$left = Get-FunctionAsts $Baseline
$right = Get-FunctionAsts $Candidate
$absent = @($names | Where-Object { -not $right.ContainsKey($_) })
if ($absent.Count -gt 0) { throw ('The candidate does not define these compared host launch functions, so the list in this file is out of date: ' + ($absent -join ', ')) }
# Classifies the candidate's helpers by the functions that call them, compared ones and probes alike.
$callers = [ordered]@{}
foreach ($name in $names) { $callers[$name] = Get-CalledNames $right[$name].Body }
foreach ($probe in $probes) {
    $tokens = $null
    $errors = $null
    $callers[$probe] = Get-CalledNames ([Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $probe), [ref]$tokens, [ref]$errors))
}
$unclassified = [Collections.Generic.List[string]]::new()
foreach ($caller in $callers.Keys) {
    foreach ($called in $callers[$caller]) {
        if ($right.ContainsKey($called) -and $called -cnotin $names -and -not $exempt.Contains($called)) { $unclassified.Add("$called (called by $caller)") }
    }
}
if ($unclassified.Count -gt 0) { throw ('These payload functions are neither compared nor exempt in tools/Compare-LaunchFunctions.ps1; classify each: ' + ($unclassified -join ', ')) }
$changed = @($names | Where-Object {
        if (-not $left.ContainsKey($_)) { return $true }
        if (-not $statusLines.Contains($_)) { return $left[$_].Extent.Text -cne $right[$_].Extent.Text }
        (Remove-StatusLines $_ $left[$_].Extent.Text 'baseline') -cne (Remove-StatusLines $_ $right[$_].Extent.Text 'candidate' -Required)
    })
if ($changed.Count -gt 0) {
    'host launch functions changed from the baseline: ' + ($changed -join ', ')
    exit 3
}
$listed = 0
foreach ($name in $statusLines.Keys) { $listed += $statusLines[$name].Count }
'host launch functions unchanged from the baseline: ' + $names.Count + ', apart from ' + $listed + ' status lines in Invoke-PluriBotInteractiveAgent'
