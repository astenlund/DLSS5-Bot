param([Parameter(Mandatory)][string]$Tag, [string]$Package = (Join-Path $PSScriptRoot '..\build\DLSS5-Bot.cmd'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The publication checks of a DLSS5-Bot release, run by the release workflow on the package it built from the tagged commit and again by the
# publish workflow on the draft's asset, under its exclusive concurrency group: the package is the reviewed candidate the tagged commit's
# release record names, its mission declares DLSS5-Bot.cmd, it carries no mark, its engine is the pinned engine of a published Pluri-Bot
# release, its pair is higher than every published pair (or, for the first release of the new line, mission version 1 on the first eligible
# Pluri-Bot engine), and it reuses no mission version with another mission. Release listings are read through gh, and a listing that cannot
# be read refuses. Prints each refusal and exits 1 when there is any, 0 when the release may go on.
$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
. (Join-Path $PSScriptRoot 'Release-Common.ps1')
$record = Read-Dlss5ReleaseRecord -Repository $repository -Tag $Tag
$pin = Get-Content -LiteralPath (Join-Path $repository 'engine\pin.json') -Raw | ConvertFrom-Json -DateKind String
$Package = [IO.Path]::GetFullPath($Package)
. ([scriptblock]::Create((& (Join-Path $PSScriptRoot 'Get-PayloadDefinitions.ps1') -Path $Package))) -SelfPath $Package
$candidate = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($Package)) -Strict
# The records of the published releases come from this commit, which holds every record up to the candidate's.
$records = Read-Dlss5OtherReleaseRecords -Repository $repository -Tag $Tag
$refusals = @(Get-Dlss5PublicationRefusals -Tag $Tag -Candidate $candidate -Record $record -Pin $pin -Releases (Read-Dlss5ReleaseListing -Repository $script:Dlss5ReleaseRepository) -Records $records -EngineReleases (Read-Dlss5EngineReleases))
foreach ($refusal in $refusals) { "REFUSED $refusal" }
if ($refusals.Count -gt 0) { exit 1 }
"PUBLICATION CHECKS PASSED for $Tag, package sha256 $($candidate.Sha256)"
