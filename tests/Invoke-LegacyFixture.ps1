# Runs a legacy package's own code in this process, against the store LOCALAPPDATA names, for the switchover cases: -Mode trust records
# the package's whole-file and engine trust as a user's acceptance of its prompts would, -Mode arm writes it armed in place, as Arm would,
# and -Mode hold holds its folder's single-instance guard, as a running session would, until the release file appears.
# The package's functions are loaded in a process of their own, so their names never meet the suite's.
param(
    [Parameter(Mandatory)][string]$Package,
    [Parameter(Mandatory)][ValidateSet('trust', 'arm', 'hold')][string]$Mode,
    [string]$ReadyPath = '',
    [string]$ReleasePath = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Package = [IO.Path]::GetFullPath($Package)
. ([scriptblock]::Create((& (Join-Path $PSScriptRoot '..\tools\Get-PayloadDefinitions.ps1') -Path $Package))) -SelfPath $Package
$bytes = [IO.File]::ReadAllBytes($Package)
$identity = Get-Dlss5BootstrapIdentity -Bytes $bytes -Strict
switch -CaseSensitive ($Mode) {
    'trust' {
        $script:Dlss5ExecutingEngineSha256 = $identity.EngineSha256
        $lock = Enter-Dlss5BootstrapLock
        try {
            Write-Dlss5ImmutableTrust -Identity $identity
            Write-Dlss5EngineTrust -Identity $identity
        }
        finally { Exit-Dlss5BootstrapLock $lock }
    }
    'arm' {
        $state = Copy-Dlss5State $identity.State
        $state.Armed = $true
        [IO.File]::WriteAllBytes($Package, (Set-Dlss5PackageSections -Bytes $bytes -Bodies ([ordered]@{ STATE = (ConvertTo-Dlss5StateBody $state) })))
    }
    'hold' {
        $token = Enter-Dlss5FolderGuard -Path $Package -Operation 'execute'
        try {
            [IO.File]::WriteAllText($ReadyPath, [string]$PID, [Text.UTF8Encoding]::new($false))
            $timer = [Diagnostics.Stopwatch]::StartNew()
            while (-not [IO.File]::Exists($ReleasePath)) {
                if ($timer.Elapsed.TotalMinutes -ge 5) { throw 'The release file did not appear within five minutes.' }
                Start-Sleep -Milliseconds 100
            }
        }
        finally { Exit-Dlss5FolderGuard $token }
    }
}
