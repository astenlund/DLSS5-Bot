param([Parameter(Mandatory)][string]$Tag, [Parameter(Mandatory)][string]$Output)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Writes the prompt changes file tools/Compare-PromptParity.ps1 reads, from the release record's prompt_changes: each changed block cut
# between the same two anchors from the baseline release's mission, as its tagged commit holds it, and from this repository's mission, so
# every pair is exact text rather than retyped. Each start anchor must occur once in its file, and each end anchor after it. A release whose
# baseline is the legacy fixture has no mission source in this repository, so it has no prompt changes file.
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
    foreach ($field in @('where', 'file', 'start', 'end')) { if ([string]::IsNullOrEmpty([string](Get-Dlss5RecordField $change $field))) { throw "A prompt change of the release record has no $field." } }
    if ($change.file -cnotmatch '\A[A-Za-z0-9._-]+\z') { throw "The prompt change file $($change.file) is not a mission file name." }
    $previous = (& git -C $repository show ($record.baseline.tag + ':mission-dlss5/' + $change.file) | Out-String)
    if ($LASTEXITCODE -ne 0) { throw "The baseline tag $($record.baseline.tag) holds no mission-dlss5/$($change.file)." }
    # git show's output arrives as lines, which Out-String joins again; the blocks are cut with LF endings, so the join changes no block.
    $current = [IO.File]::ReadAllText((Join-Path $repository ('mission-dlss5\' + $change.file)), $utf8)
    [ordered]@{ where = $change.where; before = (Get-Dlss5Block $previous $change.start $change.end ($record.baseline.tag + ':' + $change.file)); after = (Get-Dlss5Block $current $change.start $change.end $change.file) }
}
$document = [ordered]@{
    description = "Every $Tag wording change to the DLSS prompt and instruction files, as exact before and after text. Compare-PromptParity.ps1 maps each after back to its before and requires everything else to match the baseline $($record.baseline.tag) after normalizing the per-release identity."
    pairs = @($pairs)
}
$json = (ConvertTo-Json -InputObject $document -Depth 4).Replace($newline, [string][char]10).Replace([string][char]10, $newline) + $newline
$null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent ([IO.Path]::GetFullPath($Output)))
[IO.File]::WriteAllText($Output, $json, $utf8)
"wrote $(@($pairs).Count) prompt changes to $Output"
