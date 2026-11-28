param([Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$Output)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Writes the recorded changes for Compare-PromptParity.ps1. For a change that names a mission file, cut the block between its two anchors
# from the baseline tag and from the working tree. A change without a file supplies the exact before and after text from the rendered
# prompts. A release that uses the legacy fixture skips prompt parity and has no prompt changes file.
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
    foreach ($field in @('start', 'end')) { if ([string]::IsNullOrEmpty([string](Get-Dlss5RecordField $change $field))) { throw "A prompt change of the release record has no $field." } }
    if ([string]$change.file -cnotmatch '\A[A-Za-z0-9._-]+\z') { throw "The prompt change file $($change.file) is not a mission file name." }
    $previous = (& git -C $repository show ($record.baseline.tag + ':mission-dlss5/' + $change.file) | Out-String)
    if ($LASTEXITCODE -ne 0) { throw "The baseline tag $($record.baseline.tag) holds no mission-dlss5/$($change.file)." }
    # git show's output arrives as lines, which Out-String joins again; the blocks are cut with LF endings, so the join changes no block.
    $current = [IO.File]::ReadAllText((Join-Path $repository ('mission-dlss5\' + $change.file)), $utf8)
    [ordered]@{ where = $change.where; file = $change.file; before =(Get-Dlss5Block $previous $change.start $change.end ($record.baseline.tag + ':' + $change.file)); after = (Get-Dlss5Block $current $change.start $change.end $change.file) }
}
$document = [ordered]@{
    description = "Exact before and after text for the recorded $Tag prompt changes. Prompt parity reverses file changes in the mission source and reverses changes without a file in the rendered candidate prompt. It compares the result with $($record.baseline.tag) after normalizing the per-release identity."
    pairs = @($pairs)
}
$json = (ConvertTo-Json -InputObject $document -Depth 4).Replace($newline, [string][char]10).Replace([string][char]10, $newline) + $newline
$null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent ([IO.Path]::GetFullPath($Output)))
[IO.File]::WriteAllText($Output, $json, $utf8)
"wrote $(@($pairs).Count) prompt changes to $Output"
