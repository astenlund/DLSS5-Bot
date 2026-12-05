param([Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$Output)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Writes the recorded changes for Compare-PromptParity.ps1. For a change that names a mission file, cut the block between its two anchors
# from the baseline tag and from the working tree. A change with a change kind adds or removes a whole instruction file, and its pair carries
# the whole file from the side that holds it. A change without a file supplies the exact before and after text from the rendered prompts.
# A release that uses the legacy fixture skips prompt parity and has no prompt changes file.
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
if ($record.baseline.source -cne 'release') { throw "The baseline of $Tag is the legacy fixture, which has no mission source to cut prompt changes from." }
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$newline = [string][char]13 + [char]10

function Get-Dlss5Block {
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Start, [Parameter(Mandatory)][string]$Stop, [Parameter(Mandatory)][string]$Source)

    $text = $Text.Replace($newline, [string][char]10)
    $from = $text.IndexOf($Start, [StringComparison]::Ordinal)
    $to = $text.IndexOf($Stop, [Math]::Max($from, 0), [StringComparison]::Ordinal)
    if ($from -lt 0 -or $to -lt 0) { throw "An anchor was not found in $Source." }
    if ($text.IndexOf($Start, $from + 1, [StringComparison]::Ordinal) -ge 0) { throw "The start anchor is not unique in $Source." }

    return $text.Substring($from, $to + $Stop.Length - $from)
}

function Get-Dlss5BaselineFile {
    param([Parameter(Mandatory)][string]$Name)

    # The file's text at the baseline tag, or $null when the tag does not hold it. The bytes come from git's own output stream, because
    # PowerShell would split git's output into lines and lose the file's exact endings.
    $spec = $record.baseline.tag + ':mission-dlss5/' + $Name
    $null = & git -C $repository cat-file -e $spec 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
    $info = [Diagnostics.ProcessStartInfo]::new('git')
    foreach ($argument in @('-C', $repository, 'cat-file', 'blob', $spec)) { $info.ArgumentList.Add($argument) }
    $info.RedirectStandardOutput = $true
    $info.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($info)
    $buffer = [IO.MemoryStream]::new()
    $process.StandardOutput.BaseStream.CopyTo($buffer)
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "git could not read $spec." }

    return $utf8.GetString($buffer.ToArray())
}

$pairs = foreach ($change in $record.prompt_changes) {
    $where = Get-Dlss5RecordField $change 'where'
    if ($where -isnot [string] -or $where.Length -eq 0) { throw 'A prompt change of the release record has no where label.' }
    if ($null -eq $change.PSObject.Properties['file']) {
        $before = Get-Dlss5RecordField $change 'before'
        $after = Get-Dlss5RecordField $change 'after'
        if ($before -isnot [string] -or $before.Length -eq 0 -or $after -isnot [string] -or $after.Length -eq 0 -or $before -ceq $after) {
            throw "The rendered prompt change '$where' needs distinct, nonempty before and after text."
        }
        [ordered]@{ where = $where; before = $before; after = $after }
        continue
    }
    if ($null -ne $change.PSObject.Properties['change']) {
        $kind = Get-Dlss5RecordField $change 'change'
        if ($kind -cnotin @('added', 'removed')) { throw "The prompt change '$where' has the change kind $kind, which is neither added nor removed." }
        foreach ($field in @('start', 'end', 'before', 'after')) { if ($null -ne $change.PSObject.Properties[$field]) { throw "The whole-file prompt change '$where' takes no $field." } }
        $name = [string]$change.file
        if ($name -cnotmatch '\AINSTRUCTIONS\.[a-z0-9-]+\.md\z') { throw "The whole-file prompt change '$where' names $name, which is not an instruction file." }
        $previous = Get-Dlss5BaselineFile $name
        $path = Join-Path $repository ('mission-dlss5\' + $name)
        $present = Test-Path -LiteralPath $path -PathType Leaf
        if ($kind -ceq 'added') {
            if ($null -ne $previous) { throw "The prompt change '$where' adds $name, but the baseline tag $($record.baseline.tag) already holds it." }
            if (-not $present) { throw "The prompt change '$where' adds $name, but the working tree does not hold it." }
            [ordered]@{ where = $where; file = $name; change = $kind; after = [IO.File]::ReadAllText($path, $utf8) }
        }
        else {
            if ($null -eq $previous) { throw "The prompt change '$where' removes $name, but the baseline tag $($record.baseline.tag) does not hold it." }
            if ($present) { throw "The prompt change '$where' removes $name, but the working tree still holds it." }
            [ordered]@{ where = $where; file = $name; change = $kind; before = $previous }
        }
        continue
    }
    foreach ($field in @('start', 'end')) { if ([string]::IsNullOrEmpty([string](Get-Dlss5RecordField $change $field))) { throw "A prompt change of the release record has no $field." } }
    if ([string]$change.file -cnotmatch '\A[A-Za-z0-9._-]+\z') { throw "The prompt change file $($change.file) is not a mission file name." }
    $previous = Get-Dlss5BaselineFile ([string]$change.file)
    if ($null -eq $previous) { throw "The baseline tag $($record.baseline.tag) holds no mission-dlss5/$($change.file)." }
    $path = Join-Path $repository ('mission-dlss5\' + $change.file)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "The prompt change '$where' names $($change.file), which the working tree does not hold; record a removed instruction file with change: removed." }
    $current = [IO.File]::ReadAllText($path, $utf8)
    [ordered]@{ where = $change.where; file = $change.file; before = (Get-Dlss5Block $previous $change.start $change.end ($record.baseline.tag + ':' + $change.file)); after = (Get-Dlss5Block $current $change.start $change.end $change.file) }
}
$document = [ordered]@{
    description = "Exact before and after text for the recorded $Tag prompt changes. Prompt parity reverses file changes in the mission source, removing an added instruction file and restoring a removed one, and reverses changes without a file in the rendered candidate prompt. It compares the result with $($record.baseline.tag) after normalizing the per-release identity."
    pairs = @($pairs)
}
$json = (ConvertTo-Json -InputObject $document -Depth 4).Replace($newline, [string][char]10).Replace([string][char]10, $newline) + $newline
$null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent ([IO.Path]::GetFullPath($Output)))
[IO.File]::WriteAllText($Output, $json, $utf8)
"wrote $(@($pairs).Count) prompt changes to $Output"
