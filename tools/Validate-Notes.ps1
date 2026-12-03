param([string]$Candidate = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$text = [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes($Candidate))
$begin = '### === POWERSHELL_PAYLOAD_BEGIN ==='
$start = $text.IndexOf($begin, [StringComparison]::Ordinal) + $begin.Length
$stop = $text.IndexOf('# Load and normalize persistent state', [StringComparison]::Ordinal)
. ([scriptblock]::Create($text.Substring($start, $stop - $start))) -SelfPath $Candidate

if ((Get-Variable -Name PluriBotStoreFolderName -Scope Script -ValueOnly -ErrorAction SilentlyContinue) -cne 'Pluri-Bot') {
    throw 'Notes validation requires a candidate whose engine uses the Pluri-Bot store.'
}

$knowledge = Read-PluriBotNotesFile -Path (Get-PluriBotProjectKnowledgePath) -BeginMarker $ProjectKnowledgeBeginMarker -EndMarker $ProjectKnowledgeEndMarker
"project knowledge parsed: $($knowledge.Count) records; dlssnr_patcher present: $($knowledge.Contains('dlssnr_patcher'))"
$machine = Read-PluriBotNotesFile -Path (Get-PluriBotMachineNotesPath) -BeginMarker $MachineNotesBeginMarker -EndMarker $MachineNotesEndMarker
"machine notes parsed: $($machine.Count) records"
