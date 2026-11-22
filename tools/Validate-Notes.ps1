param([string]$Candidate = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$text = [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes($Candidate))
$begin = '### === POWERSHELL_PAYLOAD_BEGIN ==='
$start = $text.IndexOf($begin, [StringComparison]::Ordinal) + $begin.Length
$stop = $text.IndexOf('# Load and normalize persistent state', [StringComparison]::Ordinal)
. ([scriptblock]::Create($text.Substring($start, $stop - $start))) -SelfPath $Candidate
# This machine's real notes stay in the old store folder until the switchover moves them, so an engine that names the new folder is
# pointed back at the old one here until then.
if ($null -ne (Get-Variable -Name PluriBotStoreFolderName -Scope Script -ErrorAction SilentlyContinue)) { $script:PluriBotStoreFolderName = 'DLSS5-ADDER' }

# The legacy-v67 engine names its functions Dlss5, a later one PluriBot.
$prefix = if ($null -ne (Get-Command Get-PluriBotBootstrapIdentity -ErrorAction SilentlyContinue)) { 'PluriBot' } else { 'Dlss5' }
$knowledge = & ('Read-' + $prefix + 'NotesFile') -Path (& ('Get-' + $prefix + 'ProjectKnowledgePath')) -BeginMarker $ProjectKnowledgeBeginMarker -EndMarker $ProjectKnowledgeEndMarker
"project knowledge parsed: $($knowledge.Count) records; dlssnr_patcher present: $($knowledge.Contains('dlssnr_patcher'))"
$machine = & ('Read-' + $prefix + 'NotesFile') -Path (& ('Get-' + $prefix + 'MachineNotesPath')) -BeginMarker $MachineNotesBeginMarker -EndMarker $MachineNotesEndMarker
"machine notes parsed: $($machine.Count) records"
