param(
    [Parameter(Mandatory=$true)][string]$UpdaterPath,
    # The share of the selected cases that this process runs, as number/count: 2/5 runs the second of every five.
    [ValidatePattern('^[1-9][0-9]*/[1-9][0-9]*$')][string]$Part = '1/1'
)

# The test harness of every suite built on this engine: the isolated store, the case runner and its filters, and the helper functions that
# more than one case file uses. A suite dot-sources it with the package under test, the candidate, runs its cases in a try block, calls
# Remove-PluriBotSuiteScratch in the finally block, and exits with Complete-PluriBotSuite. The harness reads no other file beside
# it, so a downstream project can vendor this one file from a pinned commit of Pluri-Bot. The helpers take the name a package runs under
# from the candidate, so the same helpers serve a hello-world base and a DLSS package.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$UpdaterPath = [IO.Path]::GetFullPath($UpdaterPath)
$script:Passed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()
$script:CasesSelected = 0
$script:CasesRun = 0
$script:PartNumber, $script:PartCount = [int[]]$Part.Split('/')
if ($script:PartNumber -gt $script:PartCount) { throw "The part number exceeds the count of parts: $Part" }
$script:CaseTimes = [System.Collections.Generic.List[object]]::new()
$script:ScratchBase = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Pluri-Bot/test-runs'))
[IO.Directory]::CreateDirectory($script:ScratchBase) | Out-Null
# This machine's store, which a suite's live cases may read and nothing writes.
$script:RealStore = [IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Pluri-Bot'))
# In-process cases run against an isolated store whose root holds this run's scratch, so the engine's store-relative guards accept the
# scratch paths and nothing in-process reaches this machine's store. A launched child gets the same store unless its case names another.
$script:ScratchRun = Join-Path $script:ScratchBase ('suite-' + [Guid]::NewGuid().ToString('N'))
$env:LOCALAPPDATA = $script:ScratchRun
# The launch settings of the shell that runs the suite would reach the cases and the packages they launch, so a case sets what it needs. The engine refuses a host variable
# that is present and empty, so each one is removed.
foreach ($name in @('PLURI_BOT_AGENT_HOST', 'PLURI_BOT_CODEX_MODEL', 'PLURI_BOT_CODEX_EFFORT', 'PLURI_BOT_CLAUDE_MODEL', 'PLURI_BOT_CLAUDE_EFFORT')) { Set-Item -LiteralPath "Env:$name" -Value $null }
$script:ScratchRoot = Join-Path $script:ScratchRun 'Pluri-Bot'
[IO.Directory]::CreateDirectory($script:ScratchRoot) | Out-Null
[IO.File]::WriteAllText((Join-Path $script:ScratchRoot 'test-store.marker'), "isolated test store`r`n", [Text.ASCIIEncoding]::new())
$script:GameBeginMarker = '### === DLSS5_GAME_NOTES_BEGIN ==='
$script:GameEndMarker = '### === DLSS5_GAME_NOTES_END ==='
$script:KnownOrder = @('schema_version', 'status')
$script:PackageNewline = [string][char]13 + [char]10
$script:PackageUtf8 = [Text.UTF8Encoding]::new($false, $true)
$script:ReleaseApi = 'https://api.github.com/repos/astenlund/DLSS5-Bot'
$script:ReleaseAssetHost = 'https://release-assets.githubusercontent.com/github-production-release-asset/1/'
$script:StorePromptStubLine = 'copy /b "%LOCALAPPDATA%\Pluri-Bot\prompts\pluri-bot-agent-prompt-*.md" "%PLURI_BOT_TEST_PROMPT_CAPTURE_PATH%" >nul'
$script:GateTarget = '{"all":[{"present":"game.exe","except":[],"depth":0}]}'
# An agent stub line that copies the launch's situational instruction files into the folder named by PLURI_BOT_TEST_SECTIONS_CAPTURE_PATH.
$script:SectionCaptureStubLine = 'for /d %%d in ("%LOCALAPPDATA%\Pluri-Bot\prompts\pluri-bot-agent-sections-*") do copy /b "%%d\*.md" "%PLURI_BOT_TEST_SECTIONS_CAPTURE_PATH%\" >nul'

function Assert-PluriBotEqual {
    param(
        [object]$Actual,
        [object]$Expected,
        [string]$Message
    )

    if (-not [object]::Equals($Actual, $Expected)) {
        throw "$Message Expected=[$Expected] Actual=[$Actual]"
    }
}

function Assert-PluriBotTrue {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

# Asserts that an action is refused with the exception type and for the reason the case names. The reason is a part of the refusal's message
# that does not vary, so a case leaves out a scratch path or a process id. A type alone would also accept a refusal the fixture meets earlier.
function Assert-PluriBotThrows {
    param(
        [scriptblock]$Action,
        [type]$ExceptionType,
        [string]$Message,
        [string]$Reason
    )

    if ([string]::IsNullOrWhiteSpace($Reason)) { throw "$Message The case names no reason for the refusal." }
    try {
        & $Action
    }
    catch {
        if ($_.Exception -isnot $ExceptionType) { throw "$Message Wrong exception: $($_.Exception.GetType().FullName): $($_.Exception.Message)" }
        if (-not $_.Exception.Message.Contains($Reason, [StringComparison]::Ordinal)) { throw "$Message Refused for another reason than [$Reason]: $($_.Exception.Message)" }

        return
    }

    throw "$Message No exception was thrown."
}

# Asserts that a launched package ended with the exit code and for the reason the case names, because one exit code serves many refusals.
function Assert-PluriBotProcessRefused {
    param(
        [Parameter(Mandatory=$true)]$Process,
        [int]$ExitCode,
        [string]$Message,
        [string]$Reason
    )

    if ([string]::IsNullOrWhiteSpace($Reason)) { throw "$Message The case names no reason for the refusal." }
    $output = ConvertTo-PluriBotUnwrappedText ($Process.StandardOutput + "`n" + $Process.StandardError)
    if ($Process.ExitCode -ne $ExitCode) { throw "$Message Exit code $($Process.ExitCode), not $($ExitCode): $output" }
    if (-not $output.Contains($Reason, [StringComparison]::Ordinal)) { throw "$Message Exit code $ExitCode for another reason than [$Reason]: $output" }
}

# A process that refused its arguments before any command read them: it ended with exit code 2 and, unlike a usage error, printed nothing.
function Assert-PluriBotProcessRefusedSilently {
    param([Parameter(Mandatory=$true)]$Process, [Parameter(Mandatory=$true)][string]$Message)

    $output = ($Process.StandardOutput + $Process.StandardError).Trim()
    if ($Process.ExitCode -ne 2 -or $output.Length -gt 0) { throw "$Message Exit code $($Process.ExitCode), not 2 without text: $output" }
}

# The message an action is refused with, or an empty string when it is accepted.
function Get-PluriBotTestRefusal {
    param([Parameter(Mandatory=$true)][scriptblock]$Action)

    try { $null = & $Action; return '' }
    catch { return $_.Exception.Message }
}

function ConvertTo-PluriBotUnwrappedText {
    # A child PowerShell's error view colors a refusal and wraps it at the console width, so a case that matches the refusal's reason passes
    # the output through this helper first. It removes the color codes, trims each line and a leading | from it, and joins every line of
    # the input with a space, the lines of ordinary output included.
    param([AllowEmptyString()][string]$Text)

    $plain = $Text -replace ([string][char]27 + '[[][0-9;]*[A-Za-z]'), ''

    return (($plain -split "`n" | ForEach-Object { $_.Trim().TrimStart('|').Trim() }) -join ' ')
}

function Invoke-PluriBotCase {
    param(
        [string]$Name,
        [scriptblock]$Action
    )

    # PLURI_BOT_TEST_CASE_FILTER, a regular expression over case names, and PLURI_BOT_TEST_FILE_FILTER, semicolon-separated test file names, run only the cases both select.
    # In a filtered run, a selected case is named as it starts, for finding a hang.
    $caseFilter = [Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_CASE_FILTER')
    $fileFilter = [Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_FILE_FILTER')
    $file = [IO.Path]::GetFileName($Action.File)
    if (-not [string]::IsNullOrEmpty($caseFilter) -and $Name -notmatch $caseFilter) { return }
    if (-not [string]::IsNullOrEmpty($fileFilter) -and $file -notin $fileFilter.Split(';')) { return }
    # Every process of a run counts the same cases in the same order, so its parts together run each selected case once.
    $script:CasesSelected++
    if ($script:CasesSelected % $script:PartCount -ne $script:PartNumber % $script:PartCount) { return }
    if (Test-PluriBotSuiteFiltered) { Write-Host "RUN $Name" }
    $script:CasesRun++
    $outcome = 'PASS'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        & $Action
        $script:Passed++
        Write-Host "PASS $Name"
    }
    catch {
        $outcome = 'FAIL'
        $script:Failures.Add("FAIL ${Name}: $($_.Exception.Message)")
    }
    $script:CaseTimes.Add([pscustomobject]@{ Milliseconds = $clock.ElapsedMilliseconds; Name = $Name })
    Write-Host "TIME $($clock.ElapsedMilliseconds) $outcome $file $Name"
}

function Test-PluriBotSuiteFiltered {
    return -not ([string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_CASE_FILTER')) -and [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('PLURI_BOT_TEST_FILE_FILTER')))
}

function New-PluriBotCandidateLibrary {
    param([string]$Path)

    $resolvedPath = (Resolve-Path -LiteralPath $Path).Path
    $text = Get-Content -LiteralPath $resolvedPath -Raw
    $begin = '### === POWERSHELL_PAYLOAD_BEGIN ==='
    $main = '# Load and normalize persistent state'
    $start = $text.IndexOf($begin, [StringComparison]::Ordinal)
    $stop = $text.IndexOf($main, [StringComparison]::Ordinal)
    if ($start -lt 0 -or $stop -le $start) {
        throw 'Candidate library anchors are missing or reversed.'
    }

    $library = $text.Substring($start + $begin.Length, $stop - ($start + $begin.Length))
    $scratch = Join-Path $script:ScratchRoot ('library-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    [IO.File]::WriteAllText($scratch, $library, [Text.UTF8Encoding]::new($false))

    return [pscustomobject]@{ Path = $scratch; SelfPath = $resolvedPath }
}

function New-PluriBotGameNotesFixture {
    # The game notes keys a session seeds, listed here so the fixture is the same whichever updater is under test.
    $notes = [System.Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($key in @('schema_version', 'game_fingerprint', 'status', 'installed_components', 'game_quirks', 'recommended_game_settings', 'settings_optimization', 'visual_verification', 'review_status', 'failed_routes', 'verified_evidence', 'sources_checked', 'last_result')) {
        $notes[$key] = ''
    }
    $notes['schema_version'] = '1'
    $notes['game_fingerprint'] = 'fingerprint'
    $notes['game_name'] = 'Fixture Game'
    $notes['status'] = 'working'

    return $notes
}

function New-PluriBotTestStore {
    param([Parameter(Mandatory=$true)][string]$LocalAppData)

    # An isolated store carries the test-store marker at its root, the only kind of store where a marked candidate writes trust.
    $store = Join-Path $LocalAppData 'Pluri-Bot'
    New-Item -ItemType Directory -Force $store | Out-Null
    [IO.File]::WriteAllText((Join-Path $store 'test-store.marker'), "isolated test store`r`n", [Text.ASCIIEncoding]::new())

    return $store
}

function Assert-PluriBotTestStoreUntouched {
    param([Parameter(Mandatory=$true)][string]$Store, [Parameter(Mandatory=$true)][string]$Message)

    # A store that New-PluriBotTestStore made holds only its marker until a launch writes something.
    $held = @(Get-ChildItem -LiteralPath $Store -Recurse -Force | ForEach-Object { [IO.Path]::GetRelativePath($Store, $_.FullName) })
    Assert-PluriBotEqual ($held -join ', ') 'test-store.marker' $Message
}

function Invoke-PluriBotWithLocalAppData {
    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [Parameter(Mandatory=$true)][scriptblock]$Action
    )

    $null = New-PluriBotTestStore $Path
    $prior = $env:LOCALAPPDATA
    try {
        $env:LOCALAPPDATA = $Path

        return & $Action
    }
    finally {
        $env:LOCALAPPDATA = $prior
    }
}

function Get-PluriBotPathWithoutGit {
    # Drops every PATH directory holding a git executable, so neither this process nor a child finds a git command.
    $names = @($env:PATHEXT -split ';' | Where-Object { $_.Length -gt 0 } | ForEach-Object { 'git' + $_ })

    return (@($env:PATH -split ';') | Where-Object { $directory = $_; $directory.Length -gt 0 -and -not ($names | Where-Object { Test-Path -LiteralPath (Join-Path $directory $_) -PathType Leaf }) }) -join ';'
}

function Invoke-PluriBotWithoutGit {
    param([Parameter(Mandatory=$true)][scriptblock]$Action)

    $prior = $env:PATH
    try {
        $env:PATH = Get-PluriBotPathWithoutGit

        return & $Action
    }
    finally {
        $env:PATH = $prior
    }
}

function New-PluriBotTargetExecutable {
    param([Parameter(Mandatory=$true)][string]$GameDirectory)

    $bin = Join-Path $GameDirectory 'bin'
    New-Item -ItemType Directory -Force $bin | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $bin 'game.exe'), [byte[]](1))
}

function New-PluriBotIsolatedLaunchFixture {
    param(
        [Parameter(Mandatory=$true)][string]$Name,
        [string]$GameDirectory = '',
        [string[]]$StubBody = @(),
        # Without a release record the store has verified no release, as on a machine that never installed one.
        [switch]$NoReleaseRecord
    )

    # Agent selection accepts only a claude or codex command name; an explicit Claude model pins the launch arguments independent of the updater default.
    $root = Join-Path $script:ScratchRoot $Name
    $game = if ($GameDirectory.Length -gt 0) { $GameDirectory } else { Join-Path $root 'game' }
    $localAppData = Join-Path $root 'localappdata'
    $stubRoot = Join-Path $root 'agent'
    New-Item -ItemType Directory -Force $game, $localAppData, $stubRoot | Out-Null
    $null = New-PluriBotTestStore $localAppData
    # The DLSS mission's target asks for a game executable within two folder levels; one in a subfolder leaves the top-level fingerprint unchanged.
    if ($GameDirectory.Length -eq 0) { New-PluriBotTargetExecutable $game }
    $updater = Join-Path $game $script:PackageFileName
    Copy-Item -LiteralPath $UpdaterPath -Destination $updater
    if (-not $NoReleaseRecord) { Add-PluriBotStoreReleaseRecord -MachineDirectory (Join-Path $localAppData 'Pluri-Bot') -PackagePath $UpdaterPath }
    $stub = Join-Path $stubRoot 'claude.cmd'
    $body = @('@echo off') + $StubBody + @('exit /b %ERRORLEVEL%')
    [IO.File]::WriteAllText($stub, ($body -join "`r`n") + "`r`n", [Text.ASCIIEncoding]::new())

    return [pscustomobject]@{
        Root = $root
        Game = $game
        Updater = $updater
        GameNotesPath = Join-Path $game 'DLSS5-Bot.md'
        LocalAppData = $localAppData
        MachineDirectory = Join-Path $localAppData 'Pluri-Bot'
        StubRoot = $stubRoot
        Stub = $stub
    }
}

function Add-PluriBotStoreReleaseRecord {
    param([Parameter(Mandatory=$true)][string]$MachineDirectory, [Parameter(Mandatory=$true)][string]$PackagePath)

    # Records a DLSS package as a release this machine verified, as the release procedure's install does, keeping the rest of the engine file.
    # Another mission's package has no release pair, so it gets no record.
    $identity = Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath))
    if ($null -eq (Get-PluriBotPairKey $identity)) { return }
    $path = Join-Path $MachineDirectory 'engine\ENGINE.md'
    New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
    $notes = if (Test-Path -LiteralPath $path) { Read-PluriBotNotesFile -Path $path -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker } else { [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
    $notes['schema_version'] = '1'
    $notes["release_trust.$($identity.Version)-$($identity.MissionVersion)"] = $identity.PublishedSha256
    $text = ConvertTo-PluriBotNotesDocument -Notes $notes -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker -KnownOrder $EngineFileOrder
    [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
}

function Get-PluriBotFixtureLocationRecord {
    param([Parameter(Mandatory=$true)]$Fixture)

    # The fixture copy's location record in its isolated store, where the session status and the display finding live.
    return Invoke-PluriBotWithLocalAppData -Path $Fixture.LocalAppData -Action {
        $state = Get-PluriBotLocationState -Location (Get-PluriBotLocationIdentity -PackagePath $Fixture.Updater)
        if ($null -eq $state.Record) { throw "The fixture has no location record: $($state.RecordPath)" }

        return $state.Record.Notes
    }
}

function Read-PluriBotFixtureEngineFile {
    param([Parameter(Mandatory=$true)]$Fixture)

    return Read-PluriBotNotesFile -Path (Join-Path $Fixture.MachineDirectory 'engine\ENGINE.md') -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker
}

function Set-PluriBotFixturePackage {
    param([Parameter(Mandatory=$true)]$Fixture, [Parameter(Mandatory=$true)][byte[]]$Bytes)

    # Writes a package into the fixture's game folder under the file name its mission declares, the only name it runs normally under, and
    # points the fixture at it.
    $path = Join-Path $Fixture.Game (Get-PluriBotBootstrapIdentity -Bytes $Bytes).PackageFile
    if (-not [string]::Equals($path, $Fixture.Updater, [StringComparison]::OrdinalIgnoreCase)) {
        Remove-Item -LiteralPath $Fixture.Updater -Force -ErrorAction SilentlyContinue
        $Fixture.Updater = $path
    }
    [IO.File]::WriteAllBytes($path, $Bytes)
}

function Set-PluriBotFixtureArmed {
    param([Parameter(Mandatory=$true)]$Fixture)

    # Writes an armed state into the fixture copy, as Arm would, and returns its identity.
    $bytes = [IO.File]::ReadAllBytes($Fixture.Updater)
    $identity = Get-PluriBotBootstrapIdentity -Bytes $bytes
    if (-not $identity.State.Armed) {
        $state = [pscustomobject]@{ Empty = $false; Armed = $true; MissionEdited = $identity.State.MissionEdited; ReplacedMissionHash = $identity.State.ReplacedMissionHash; OwnRelease = (Get-PluriBotStateOwnRelease $identity.State); Update = $null }
        $bytes = Set-PluriBotPackageSections -Bytes $bytes -Bodies ([ordered]@{ STATE = (ConvertTo-PluriBotStateBody $state) })
        [IO.File]::WriteAllBytes($Fixture.Updater, $bytes)
        $identity = Get-PluriBotBootstrapIdentity -Bytes $bytes
    }

    return $identity
}

function Get-PluriBotDiagnoseArguments {
    param([Parameter(Mandatory=$true)]$Fixture)

    # A package runs a diagnosis-only session through --internal-diagnose.
    return ,([string[]]@('--internal-diagnose'))
}

function Invoke-PluriBotIsolatedLaunch {
    param(
        [Parameter(Mandatory=$true)]$Fixture,
        [hashtable]$Environment = @{},
        [AllowEmptyCollection()][string[]]$Arguments,
        [string]$WorkingDirectory = ''
    )

    if ($WorkingDirectory.Length -eq 0) { $WorkingDirectory = $Fixture.Game }
    # A package opens a menu on a plain launch, so without explicit arguments the fixture copy is armed and Execute runs headless.
    if (-not $PSBoundParameters.ContainsKey('Arguments')) {
        $identity = Set-PluriBotFixtureArmed $Fixture
        # An if-expression yielding @() collapses to $null, which a [string[]] variable turns into one empty argument.
        $Arguments = [string[]]@()
        if ($null -ne $identity) { $Arguments = [string[]]@('--internal-execute', (Get-PluriBotExpectationToken $identity)) }
    }

    # The dead proxy makes the background update check fail fast offline instead of querying or staging the published release.
    $variables = @{
        PLURI_BOT_AGENT_HOST = $Fixture.Stub
        PLURI_BOT_CLAUDE_MODEL = 'opus'
        LOCALAPPDATA = $Fixture.LocalAppData
        HTTPS_PROXY = 'http://127.0.0.1:9'
        HTTP_PROXY = 'http://127.0.0.1:9'
        NO_PROXY = ''
    }
    foreach ($key in $Environment.Keys) { $variables[$key] = $Environment[$key] }

    return Invoke-PluriBotPackageProcess -Package $Fixture.Updater -Arguments $Arguments -WorkingDirectory $WorkingDirectory -Environment $variables
}

function New-PluriBotSectionCapture {
    param([Parameter(Mandatory=$true)]$Fixture)

    $path = Join-Path $Fixture.StubRoot 'sections'
    New-Item -ItemType Directory -Force $path | Out-Null

    return $path
}

# The mission files of the package under test.
function Get-PluriBotTestMissionFiles {
    return (Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($UpdaterPath))).MissionFiles
}

# The updater's raw text plus every decoded mission file, so prompt checks and checks for absent wording also cover the encoded text.
function Get-PluriBotUpdaterInstructionText {
    $text = [IO.File]::ReadAllText($UpdaterPath, [Text.UTF8Encoding]::new($false, $true))
    $files = Get-PluriBotTestMissionFiles
    Assert-PluriBotTrue ($files.Count -gt 0) 'No mission files were found in the updater.'

    return (@($text) + @($files.Keys | ForEach-Object { [Text.UTF8Encoding]::new($false, $true).GetString([byte[]]$files[$_]) })) -join "`r`n"
}

function Invoke-PluriBotGit {
    param(
        [string]$Repository,
        [Parameter(ValueFromRemainingArguments = $true)]
        [string[]]$Arguments
    )

    # The author's own setting may sign every commit, for which the fixture's identity has no key.
    $output = @(& git -C $Repository -c commit.gpgsign=false @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "Git failed in ${Repository}: $($output -join [Environment]::NewLine)"
    }

    return $output
}

function Invoke-PluriBotProcessWithInput {
    param(
        [Parameter(Mandatory=$true)][string]$FilePath,
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments = @(),
        # The whole argument text as it stands, in place of Arguments, for a program that parses its command line in its own way.
        [string]$CommandLine = '',
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][string[]]$InputLines,
        [string]$WorkingDirectory = '',
        [hashtable]$Environment = @{}
    )

    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $FilePath
    if ($WorkingDirectory.Length -gt 0) { $startInfo.WorkingDirectory = $WorkingDirectory }
    # A null value removes the variable from the child's environment, as an unset variable rather than an empty one.
    foreach ($key in $Environment.Keys) {
        if ($null -eq $Environment[$key]) { [void]$startInfo.Environment.Remove($key) }
        else { $startInfo.Environment[$key] = [string]$Environment[$key] }
    }
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    if ($CommandLine.Length -gt 0) { $startInfo.Arguments = $CommandLine }
    foreach ($argument in $Arguments) {
        $startInfo.ArgumentList.Add($argument)
    }
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw "Process did not start: $FilePath"
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        foreach ($line in $InputLines) {
            $process.StandardInput.WriteLine($line)
        }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(300000)) {
            $process.Kill($true)
            throw [TimeoutException]::new("Process did not exit within five minutes: $FilePath $CommandLine$($Arguments -join ' ')")
        }
        # A grandchild such as the update worker inherits the output pipes and can hold them open after the process exits.
        if (-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdoutTask, $stderrTask), 60000)) {
            throw [TimeoutException]::new("Process output stayed open for a minute after exit: $FilePath $CommandLine$($Arguments -join ' ')")
        }

        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            StandardOutput = $stdoutTask.GetAwaiter().GetResult()
            StandardError = $stderrTask.GetAwaiter().GetResult()
        }
    }
    finally {
        $process.Dispose()
    }
}

# Runs a package through cmd.exe. cmd /s /c strips only the outer pair of quotes, so the package path and each argument keep their own, which
# protect spaces and the characters that cmd treats as operators. The wrapper takes the quotes off each argument.
function Invoke-PluriBotPackageProcess {
    param(
        [Parameter(Mandatory=$true)][string]$Package,
        [AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments = @(),
        [Parameter(Mandatory=$true)][string]$WorkingDirectory,
        [hashtable]$Environment = @{}
    )

    $words = foreach ($word in @($Package) + $Arguments) {
        '"' + $word.Replace('"', '\"') + '"'
    }

    return Invoke-PluriBotProcessWithInput -FilePath 'cmd.exe' -CommandLine ('/d /s /c "' + ($words -join ' ') + '"') -InputLines @() -WorkingDirectory $WorkingDirectory -Environment $Environment
}

function New-PluriBotGitFixture {
    param(
        [string]$Name,
        [string]$GameName = 'Game'
    )

    $root = Join-Path $script:ScratchRoot $Name
    $game = Join-Path $root $GameName
    New-Item -ItemType Directory -Force $game | Out-Null
    [void](Invoke-PluriBotGit -Repository $root init)
    [void](Invoke-PluriBotGit -Repository $root config user.name 'DLSS5 Tests')
    [void](Invoke-PluriBotGit -Repository $root config user.email 'test@example.invalid')
    # The cases compare the bytes Git stores and checks out, so the runner's own line-ending conversion must not apply.
    [void](Invoke-PluriBotGit -Repository $root config core.autocrlf false)
    [IO.File]::WriteAllText((Join-Path $game 'base.txt'), "base`r`n", [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $root 'outside.txt'), "outside`r`n", [Text.UTF8Encoding]::new($false))
    New-PluriBotTargetExecutable $game
    [void](Invoke-PluriBotGit -Repository $root add -- "$GameName/base.txt" "$GameName/bin/game.exe" 'outside.txt')
    [void](Invoke-PluriBotGit -Repository $root commit -m 'test: baseline')

    return [pscustomobject]@{
        Root = $root
        Game = $game
        Updater = Join-Path $game $script:PackageFileName
        Notes = Join-Path $game 'DLSS5-Bot.md'
        Backup = Join-Path $game ($script:PackageFileName + '.bkp')
        RelativeGame = $GameName
    }
}

function Get-PluriBotPackageLines {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes)

    return ,[Collections.Generic.List[string]]::new([string[]]$script:PackageUtf8.GetString($Bytes).Split($script:PackageNewline, [StringSplitOptions]::None))
}

function ConvertTo-PluriBotPackageBytes {
    param([Parameter(Mandatory=$true)][AllowEmptyString()][Collections.Generic.List[string]]$Lines)

    return ,$script:PackageUtf8.GetBytes([string]::Join($script:PackageNewline, $Lines))
}

function New-PluriBotStateLines {
    param([bool]$Armed = $false, [bool]$MissionEdited = $false, $ReplacedMissionHash = $null, $Update = $null, $OwnRelease = $null, $ReleaseMissionHash = $null, $KeptRelease = $null)

    return ConvertTo-PluriBotStateBody ([pscustomobject]@{ Empty = $false; Armed = $Armed; MissionEdited = $MissionEdited; ReplacedMissionHash = $ReplacedMissionHash; OwnRelease = $OwnRelease; ReleaseMissionHash = $ReleaseMissionHash; KeptRelease = $KeptRelease; Update = $Update })
}

function New-PluriBotPackageVariant {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes, [Collections.IDictionary]$Files = $null, [AllowNull()][string[]]$State = $null)

    $bodies = [ordered]@{}
    if ($null -ne $Files) {
        $current = (Get-PluriBotBootstrapIdentity -Bytes $Bytes).MissionFiles
        $merged = [ordered]@{}
        foreach ($name in $current.Keys) { $merged[$name] = $current[$name] }
        foreach ($name in $Files.Keys) { if ($null -eq $Files[$name]) { $merged.Remove($name) } else { $merged[$name] = [byte[]]$Files[$name] } }
        $bodies['MISSION'] = ConvertTo-PluriBotMissionBody $merged
    }
    if ($null -ne $State) { $bodies['STATE'] = $State }

    return ,(Set-PluriBotPackageSections -Bytes $Bytes -Bodies $bodies)
}

function New-PluriBotTrustFixture {
    param([hashtable]$Whole = @{}, [hashtable]$Engine = @{}, [hashtable]$History = $null, $Notes = $null, [hashtable]$Local = @{})

    # Engine-file trust records. A release record's key is a pair, or an engine version that stands for that version with the candidate's
    # mission version. Without -History, each engine record joins the DLSS mission's history, as a verified DLSS copy's admission adds it.
    # -Local maps a local engine's hash to its engine version, as its adoption records it.
    if ($null -eq $Notes) {
        $Notes = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $Notes['schema_version'] = '1'
    }
    foreach ($key in $Whole.Keys) {
        $pair = if ([string]$key -match '-') { [string]$key } else { [string]$key + '-' + [string]$script:CandidateIdentity.MissionVersion }
        $Notes["release_trust.$pair"] = $Whole[$key]
    }
    foreach ($version in $Engine.Keys) { $Notes["engine_trust.$version"] = $Engine[$version] }
    foreach ($hash in $Local.Keys) { $Notes["local_engine.$hash"] = [string]$Local[$hash] }
    if ($null -eq $History) { $History = $(if ($Engine.Count -gt 0) { @{ 'dlss5' = @($Engine.Keys) } } else { @{} }) }
    foreach ($mission in $History.Keys) {
        $versions = @($History[$mission])
        if ($Notes.Contains("mission_engines.$mission")) { $versions += @(([string]$Notes["mission_engines.$mission"]).Split(',')) }
        $Notes["mission_engines.$mission"] = [string]::Join(',', @($versions | ForEach-Object { [int]$_ } | Sort-Object -Unique))
    }

    return [pscustomobject]@{ Notes = $Notes; Trust = Get-PluriBotTrustMap $Notes }
}

function Write-PluriBotMachineTrustFixture {
    param([Parameter(Mandatory=$true)][string]$MachineDirectory, [hashtable]$Whole = @{}, [hashtable]$Engine = @{}, [hashtable]$History = $null, [hashtable]$Local = @{})

    # Adds the records to the store's engine file, keeping what it already holds, in a store that carries the test-store marker.
    New-Item -ItemType Directory -Force (Join-Path $MachineDirectory 'engine') | Out-Null
    [IO.File]::WriteAllText((Join-Path $MachineDirectory 'test-store.marker'), "isolated test store`r`n", [Text.ASCIIEncoding]::new())
    $path = Join-Path $MachineDirectory 'engine\ENGINE.md'
    $existing = if (Test-Path -LiteralPath $path) { Read-PluriBotNotesFile -Path $path -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker } else { $null }
    $fixture = New-PluriBotTrustFixture -Whole $Whole -Engine $Engine -History $History -Notes $existing -Local $Local
    $text = ConvertTo-PluriBotNotesDocument -Notes $fixture.Notes -BeginMarker $EngineBeginMarker -EndMarker $EngineEndMarker -KnownOrder $EngineFileOrder
    [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
}

function Get-PluriBotLaunchStatus {
    param([Parameter(Mandatory=$true)]$Fixture, [hashtable]$Environment = @{})

    $process = Invoke-PluriBotIsolatedLaunch -Fixture $Fixture -Arguments @('--internal-status') -Environment $Environment
    Assert-PluriBotEqual $process.ExitCode 0 "Status launch failed: $($process.StandardError) $($process.StandardOutput)"
    $line = @($process.StandardOutput.Split([char[]]@([char]13, [char]10), [StringSplitOptions]::RemoveEmptyEntries) | Where-Object { $_.StartsWith('{', [StringComparison]::Ordinal) })[-1]

    return $line | ConvertFrom-Json
}

function New-PluriBotSubstitutedConsole {
    param([object[]]$Keys)

    # Each entry is a key name or a single character, optionally with the milliseconds that pass before it arrives.
    $queue = [Collections.Generic.List[object]]::new()
    foreach ($entry in $Keys) {
        if ($entry -is [hashtable]) { $queue.Add([pscustomobject]@{ Key = $entry.Key; Char = [char]$entry.Char; Delay = $entry.Delay }); continue }
        $text = [string]$entry
        if ($text.Length -eq 1) { $queue.Add([pscustomobject]@{ Key = [string][char]::ToUpperInvariant($text[0]); Char = $text[0]; Delay = 1000 }) }
        else { $queue.Add([pscustomobject]@{ Key = $text; Char = [char]0; Delay = 1000 }) }
    }

    return [pscustomobject]@{ Queue = $queue; Output = [Collections.Generic.List[string]]::new() }
}

function Add-PluriBotPastedText {
    param([Parameter(Mandatory=$true)][AllowEmptyCollection()][object[]]$Keys, [Parameter(Mandatory=$true)][string]$Text, [int]$Gap = 0, [int]$ChunkSize = 0)

    $list = [Collections.Generic.List[object]]::new()
    foreach ($key in $Keys) { $list.Add($key) }
    for ($index = 0; $index -lt $Text.Length; $index++) {
        $delay = if ($index -eq 0) { 1000 } elseif ($ChunkSize -gt 0 -and $index % $ChunkSize -eq 0) { $Gap } else { 0 }
        $list.Add(@{ Key = 'Paste'; Char = $Text[$index]; Delay = $delay })
    }

    return ,$list.ToArray()
}

function Set-PluriBotPackageLinesVersion {
    param([Parameter(Mandatory=$true)][AllowEmptyString()][Collections.Generic.List[string]]$Lines, [Parameter(Mandatory=$true)][int]$Version)

    for ($index = 0; $index -lt $Lines.Count; $index++) {
        if ($Lines[$index] -ceq ('rem PLURI_BOT_' + 'ENGINE_VERSION=' + $script:CandidateVersion)) { $Lines[$index] = 'rem PLURI_BOT_' + 'ENGINE_VERSION=' + $Version }
        if ($Lines[$index] -ceq ('$script:PluriBotEngineVersion = ' + $script:CandidateVersion)) { $Lines[$index] = '$script:PluriBotEngineVersion = ' + $Version }
    }
}

# The package with its build mark removed, as a release build has none, or replaced by the given mark.
function ConvertTo-PluriBotUnmarkedBytes {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes, [AllowNull()][string]$Mark = $null)

    $lines = Get-PluriBotPackageLines $Bytes
    $prefix = 'rem PLURI_BOT_' + 'BUILD='
    $present = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith($prefix, [StringComparison]::Ordinal) })
    if ($present -ge 0) { $lines.RemoveAt($present) }
    if (-not [string]::IsNullOrEmpty($Mark)) {
        $declaration = $lines.FindIndex([Predicate[string]]{ param($line) $line.StartsWith('rem PLURI_BOT_' + 'ENGINE_VERSION=', [StringComparison]::Ordinal) })
        $lines.Insert($declaration + 1, $prefix + $Mark)
    }

    return ConvertTo-PluriBotPackageBytes $lines
}

function New-PluriBotProjectVariantBytes {
    param([Parameter(Mandatory=$true)][hashtable]$Fields, [byte[]]$Bytes = $script:CandidateBytes)

    # The package, the candidate by default, with fields of its PROJECT.json set, or removed where the value is null, unmarked, as a
    # release would carry it.
    $source = Get-PluriBotBootstrapIdentity -Bytes $Bytes
    $project = $script:PackageUtf8.GetString($source.MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    foreach ($name in $Fields.Keys) { if ($null -eq $Fields[$name]) { $project.Remove($name) } else { $project[$name] = $Fields[$name] } }
    $bytes = New-PluriBotPackageVariant -Bytes $Bytes -Files ([ordered]@{ 'PROJECT.json' = $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline) })

    return ConvertTo-PluriBotUnmarkedBytes $bytes
}

# A local build of the package with a changed engine, in published form: its STATE emptied, the given mark set (the local mark unless
# stated, none for $null), and a comment line added to the payload, which changes the engine hash and nothing the engine runs.
function New-PluriBotLocalEngineBytes {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes, [AllowNull()][string]$Mark = 'local', [string]$Change = 'a local engine change')

    $lines = Get-PluriBotPackageLines (ConvertTo-PluriBotUnmarkedBytes (Set-PluriBotPackageSections -Bytes $Bytes -Bodies ([ordered]@{ STATE = [string[]]@() })) $Mark)
    $lines.Insert($lines.IndexOf('### === POWERSHELL_PAYLOAD_' + 'END ==='), '# ' + $Change)

    return ConvertTo-PluriBotPackageBytes $lines
}

# The candidate declared as another version, with nothing else changed.
function New-PluriBotVersionBytes {
    param([Parameter(Mandatory=$true)][int]$Version)

    $lines = Get-PluriBotPackageLines $script:CandidateBytes
    Set-PluriBotPackageLinesVersion $lines $Version

    return ConvertTo-PluriBotPackageBytes $lines
}

# The candidate declared as the next version, with an extra unknown section as a later version might carry. With -RefuseAutoApproval that
# version no longer knows the approval mode auto, so it refuses a mission that the candidate launches.
function New-PluriBotLaterVersionBytes {
    param([switch]$RefuseAutoApproval)

    $lines = Get-PluriBotPackageLines $script:CandidateBytes
    if ($RefuseAutoApproval) {
        $rule = $lines.FindIndex([Predicate[string]] { param($Line) $Line.Contains('$project.ApprovalMode = Get-PluriBotJsonString') -and $Line.Contains('|auto)') })
        if ($rule -lt 0) { throw 'The engine''s rule for the approval mode was not found.' }
        $lines[$rule] = $lines[$rule].Replace('|auto)', ')')
    }
    Set-PluriBotPackageLinesVersion $lines $script:LaterVersion
    $payloadBegin = $lines.IndexOf('### === POWERSHELL_PAYLOAD_' + 'BEGIN ===')
    $lines.InsertRange($payloadBegin, [string[]]@(('### === DLSS5_SECTION_' + 'CARGO_BEGIN ==='), ('### === DLSS5_SECTION_' + 'CARGO_END ===')))

    # Without a build mark, as a release is: the engine refuses to stage a marked package.
    return ConvertTo-PluriBotUnmarkedBytes (ConvertTo-PluriBotPackageBytes $lines)
}

# The candidate's engine carrying a small plain mission that is not rerunnable, without the DLSS instruction files.
function New-PluriBotPlainPackageBytes {
    $files = [ordered]@{
        'MISSION.md' = $script:PackageUtf8.GetBytes(('@@template', 'Hello from {{package_dir}}.', '{{part:task_instructions}}', '{{part:startup_instructions}}{{part:request}}', '@@mode default', '@@part task_instructions', 'Greet.', '@@part startup_instructions', 'Start.', '@@mode task', '@@part task_instructions', 'Do the task.', '@@part startup_instructions', 'Start.', '@@part request', '', 'USER REQUEST', '{{task_text}}', '') -join $script:PackageNewline)
        'PROJECT.json' = $script:PackageUtf8.GetBytes('{"mission_id":"hello-world","rerun":false}' + $script:PackageNewline)
    }
    foreach ($name in @($script:CandidateIdentity.MissionFiles.Keys | Where-Object { $_ -like 'INSTRUCTIONS.*' })) { $files[$name] = $null }

    return ,(New-PluriBotPackageVariant -Bytes $script:CandidateBytes -Files $files)
}

# A trusted stage under the machine directory: the staged file, its metadata, and its whole-file release record in the engine file.
function Write-PluriBotStageFixture {
    param([Parameter(Mandatory=$true)][string]$MachineDirectory, [Parameter(Mandatory=$true)][byte[]]$Bytes, [switch]$Untrusted, [int]$LegacyVersion = 0)

    # A legacy file does not parse, so its version comes from the caller and its hash from its bytes.
    $identity = if ($LegacyVersion -gt 0) { [pscustomobject]@{ Version = $LegacyVersion; Sha256 = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Bytes)) } } else { Get-PluriBotBootstrapIdentity -Bytes $Bytes }
    $updates = Join-Path $MachineDirectory 'updates'
    New-Item -ItemType Directory -Force $updates | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $updates 'DLSS5-Bot.staged.cmd'), $Bytes)
    # A file without a pair is recorded under the pair its version would have with the first mission version, as nothing stages it.
    $pair = if ($LegacyVersion -gt 0 -or $null -eq (Get-PluriBotPairKey $identity)) { [string]$identity.Version + '-1' } else { Get-PluriBotPairKey $identity }
    $metadata = [ordered]@{ schema_version = 2; state = 'staged'; release = $pair; tag = 'v' + $pair; sha256 = $identity.Sha256; repository = $script:PluriBotReleaseRepository; file_name = 'DLSS5-Bot.cmd'; fetched_at = (Get-PluriBotUtcStamp) }
    [IO.File]::WriteAllText((Join-Path $updates 'stage.json'), ($metadata | ConvertTo-Json -Compress) + "`r`n", [Text.UTF8Encoding]::new($false))
    if ($Untrusted) { return $identity }
    # A legacy file, another mission's package or one without a mission version has no pair, so it gets no release record.
    if ($LegacyVersion -gt 0 -or $null -eq (Get-PluriBotPairKey $identity)) { return $identity }
    Write-PluriBotMachineTrustFixture -MachineDirectory $MachineDirectory -Whole @{ ([string]$identity.Version + '-' + [string]$identity.MissionVersion) = $identity.Sha256 } -History @{}

    return $identity
}

# Runs an in-process package interaction against a game-local copy under an isolated store, with the given keys on a substituted console.
function Invoke-PluriBotPackageInteraction {
    param([Parameter(Mandatory=$true)][string]$Name, [Parameter(Mandatory=$true)][byte[]]$Bytes, [Parameter(Mandatory=$true)][scriptblock]$Action, $Diagnosis = $null)

    $root = Join-Path $script:ScratchRoot $Name
    $game = Join-Path $root 'game'
    New-Item -ItemType Directory -Force $game | Out-Null
    $identity = Get-PluriBotBootstrapIdentity -Bytes $Bytes -Strict
    $packagePath = Join-Path $game $identity.PackageFile
    [IO.File]::WriteAllBytes($packagePath, $Bytes)
    $saved = @{ Identity = (Get-Variable -Name PluriBotExecutingIdentity -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Startup = (Get-Variable -Name PluriBotStartup -Scope Script -ValueOnly -ErrorAction SilentlyContinue); Console = $script:PluriBotConsole; Engine = (Get-Variable -Name PluriBotExecutingEngineSha256 -Scope Script -ValueOnly -ErrorAction SilentlyContinue); FileName = $script:PluriBotSelfFileName }
    # Invoke-PluriBotWithLocalAppData has its own Action parameter, which would shadow this one inside the block below.
    $interaction = $Action
    try {
        return Invoke-PluriBotWithLocalAppData -Path (Join-Path $root 'localappdata') -Action {
            New-Item -ItemType Directory -Force (Get-PluriBotStorePath) | Out-Null
            $script:PluriBotExecutingEngineSha256 = $script:CandidateIdentity.EngineSha256
            $script:PluriBotExecutingIdentity = $identity
            $script:PluriBotSelfFileName = $identity.PackageFile
            $script:PluriBotStartup = [pscustomobject]@{ Diagnosis = $Diagnosis }

            return & $interaction $packagePath $game
        }
    }
    finally { $script:PluriBotExecutingIdentity = $saved.Identity; $script:PluriBotStartup = $saved.Startup; $script:PluriBotConsole = $saved.Console; $script:PluriBotExecutingEngineSha256 = $saved.Engine; $script:PluriBotSelfFileName = $saved.FileName }
}

function Write-PluriBotRecordedRelease {
    param(
        [Parameter(Mandatory=$true)][string]$Folder,
        [Parameter(Mandatory=$true)][byte[]]$Package,
        [string]$Tag = '',
        [string]$Digest = 'auto',
        [string]$Checksum = '',
        [string]$PackageName = 'DLSS5-Bot.cmd',
        [string]$PackageLocation = '',
        [string]$PackageState = 'uploaded',
        [long]$PackageSize = -1,
        [string]$ChecksumState = 'uploaded',
        [long]$ChecksumSize = -1,
        [bool]$Draft = $false,
        [bool]$Prerelease = $false,
        [switch]$NoChecksumAsset,
        [object[]]$ExtraAssets = @(),
        [hashtable]$Index = @{}
    )

    # The repository's latest release as recorded responses: its metadata, its two assets behind GitHub's asset redirect, an unrelated
    # asset and any extra asset entries as given. Digest 'auto' reports the package's SHA-256, 'none' reports none, anything else is
    # reported as given. Index entries replace or add recorded responses by URL.
    New-Item -ItemType Directory -Force $Folder | Out-Null
    if ($Tag.Length -eq 0) {
        $identity = Get-PluriBotBootstrapIdentity -Bytes $Package
        $Tag = 'v' + [string]$identity.Version + '-' + [string]$identity.MissionVersion
    }
    $hash = [Convert]::ToHexStringLower([Security.Cryptography.SHA256]::HashData($Package))
    $sum = [Text.Encoding]::ASCII.GetBytes($(if ($Checksum.Length -gt 0) { $Checksum } else { $hash + '  DLSS5-Bot.cmd' + "`n" }))
    [IO.File]::WriteAllBytes((Join-Path $Folder 'package.bin'), $Package)
    [IO.File]::WriteAllBytes((Join-Path $Folder 'sum.bin'), $sum)
    $digestValue = switch -CaseSensitive ($Digest) { 'auto' { 'sha256:' + $hash } 'none' { $null } default { $Digest } }
    $assets = [Collections.Generic.List[object]]::new()
    $assets.Add([ordered]@{ id = 11; name = $PackageName; size = $(if ($PackageSize -ge 0) { $PackageSize } else { $Package.Length }); state = $PackageState; digest = $digestValue })
    if (-not $NoChecksumAsset) { $assets.Add([ordered]@{ id = 12; name = 'DLSS5-Bot.cmd.sha256'; size = $(if ($ChecksumSize -ge 0) { $ChecksumSize } else { $sum.Length }); state = $ChecksumState; digest = $null }) }
    $assets.Add([ordered]@{ id = 13; name = 'notes.txt'; size = 1; state = 'uploaded'; digest = $null })
    foreach ($extra in $ExtraAssets) { $assets.Add($extra) }
    $latest = [ordered]@{ tag_name = $Tag; draft = $Draft; prerelease = $Prerelease; assets = $assets.ToArray() }
    [IO.File]::WriteAllText((Join-Path $Folder 'latest.json'), ($latest | ConvertTo-Json -Depth 5 -Compress), [Text.UTF8Encoding]::new($false))
    $target = if ($PackageLocation.Length -gt 0) { $PackageLocation } else { $script:ReleaseAssetHost + 'package' }
    $responses = [ordered]@{}
    $responses[$script:ReleaseApi + '/releases/latest'] = @{ status = 200; body = 'latest.json' }
    $responses[$script:ReleaseApi + '/releases/assets/11'] = @{ status = 302; location = $target }
    $responses[$script:ReleaseApi + '/releases/assets/12'] = @{ status = 302; location = ($script:ReleaseAssetHost + 'sum') }
    $responses[$target] = @{ status = 200; body = 'package.bin' }
    $responses[$script:ReleaseAssetHost + 'sum'] = @{ status = 200; body = 'sum.bin' }
    foreach ($url in $Index.Keys) { $responses[$url] = $Index[$url] }
    [IO.File]::WriteAllText((Join-Path $Folder 'index.json'), ($responses | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
}

function Invoke-PluriBotWithRecordedResponses {
    # The action runs in this function's scope, so the parameter has a name no caller's variable is likely to share.
    param([Parameter(Mandatory=$true)][string]$RecordedResponsesFolder, [Parameter(Mandatory=$true)][scriptblock]$Action)

    $prior = $env:PLURI_BOT_TEST_RECORDED_RESPONSES
    try {
        $env:PLURI_BOT_TEST_RECORDED_RESPONSES = $RecordedResponsesFolder

        return & $Action
    }
    finally { $env:PLURI_BOT_TEST_RECORDED_RESPONSES = $prior }
}

function ConvertTo-PluriBotTestJsonBytes {
    param([Parameter(Mandatory=$true)][string]$Text)

    return ,$script:PackageUtf8.GetBytes($Text + [char]13 + [char]10)
}

function New-PluriBotProjectJsonBytes {
    param([Parameter(Mandatory=$true)][string]$ProjectJson, [Collections.IDictionary]$Extra = $null)

    $files = [ordered]@{ 'PROJECT.json' = (ConvertTo-PluriBotTestJsonBytes $ProjectJson) }
    if ($null -ne $Extra) { foreach ($name in $Extra.Keys) { $files[$name] = $Extra[$name] } }

    return ,(New-PluriBotPackageVariant -Bytes $script:CandidateBytes -Files $files -State (New-PluriBotStateLines))
}

# The script that a guard holder's process runs: it holds a package folder's single-instance guard, as a running session would, until
# the release file appears. With -ChildArguments it runs one cmd.exe child of itself under the hold and records its exit code and
# output, which is how an adoption approved inside the holding session runs. Start-PluriBotGuardHolder writes it to a file for each
# holder, so the harness stays one file that a downstream project can vendor.
$script:GuardHolderScript = {
    param(
        [Parameter(Mandatory = $true)][string]$Library,
        [Parameter(Mandatory = $true)][string]$SelfPath,
        [Parameter(Mandatory = $true)][string]$Package,
        [Parameter(Mandatory = $true)][string]$LocalAppData,
        [Parameter(Mandatory = $true)][string]$ReadyPath,
        [Parameter(Mandatory = $true)][string]$ReleasePath,
        [string]$Operation = 'execute',
        [string]$HostKind = '',
        [switch]$NoRecord,
        [string]$ChildArguments = '',
        [string]$ChildResultPath = ''
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $env:LOCALAPPDATA = $LocalAppData
    . $Library -SelfPath $SelfPath
    $token = Enter-PluriBotFolderGuard -Path $Package -Operation $Operation
    if ($HostKind.Length -gt 0) { Update-PluriBotFolderGuardHost $HostKind }
    if ($NoRecord) { Remove-PluriBotGuardRecord $script:PluriBotGuardHolds[$token] }
    if ($ChildArguments.Length -gt 0) {
        $info = [Diagnostics.ProcessStartInfo]::new('cmd.exe', $ChildArguments)
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.WorkingDirectory = Split-Path -Parent $Package
        $child = [Diagnostics.Process]::Start($info)
        $stdout = $child.StandardOutput.ReadToEndAsync()
        $stderr = $child.StandardError.ReadToEndAsync()
        if (-not $child.WaitForExit(120000)) { $child.Kill($true); throw 'The child did not exit within two minutes.' }
        $result = [ordered]@{ code = $child.ExitCode; out = $stdout.GetAwaiter().GetResult(); err = $stderr.GetAwaiter().GetResult() }
        [IO.File]::WriteAllText($ChildResultPath, (ConvertTo-Json -InputObject $result -Compress), [Text.UTF8Encoding]::new($false))
    }
    [IO.File]::WriteAllText($ReadyPath, [string]$PID, [Text.UTF8Encoding]::new($false))
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $ReleasePath) -and $timer.Elapsed.TotalMinutes -lt 10) { Start-Sleep -Milliseconds 50 }
    Exit-PluriBotFolderGuard $token
}

function Start-PluriBotGuardHolder {
    param(
        [Parameter(Mandatory=$true)][string]$Package,
        [Parameter(Mandatory=$true)][string]$LocalAppData,
        [string]$Operation = 'execute',
        [string]$HostKind = 'claude',
        [switch]$NoRecord,
        [string]$ChildArguments = ''
    )

    # Holds the package folder's guard from a separate process until Stop-PluriBotGuardHolder, as a running session would.
    $id = [Guid]::NewGuid().ToString('N').Substring(0, 12)
    $base = Join-Path (Split-Path -Parent $Package) ('..\holder-' + $id)
    $holder = [pscustomobject]@{ Ready = [IO.Path]::GetFullPath($base + '.ready'); Release = [IO.Path]::GetFullPath($base + '.release'); Result = [IO.Path]::GetFullPath($base + '.json'); Process = $null; ProcessId = 0 }
    $holderPath = [IO.Path]::GetFullPath($base + '.ps1')
    [IO.File]::WriteAllText($holderPath, $script:GuardHolderScript.ToString(), [Text.UTF8Encoding]::new($false))
    $info = [Diagnostics.ProcessStartInfo]::new('pwsh')
    foreach ($argument in @('-NoProfile', '-File', $holderPath, '-Library', $script:Library.Path, '-SelfPath', $script:Library.SelfPath, '-Package', $Package, '-LocalAppData', $LocalAppData, '-ReadyPath', $holder.Ready, '-ReleasePath', $holder.Release, '-Operation', $Operation)) { $info.ArgumentList.Add($argument) }
    if ($HostKind.Length -gt 0) { $info.ArgumentList.Add('-HostKind'); $info.ArgumentList.Add($HostKind) }
    if ($NoRecord) { $info.ArgumentList.Add('-NoRecord') }
    if ($ChildArguments.Length -gt 0) { foreach ($argument in @('-ChildArguments', $ChildArguments, '-ChildResultPath', $holder.Result)) { $info.ArgumentList.Add($argument) } }
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $holder.Process = [Diagnostics.Process]::Start($info)
    $holder.ProcessId = $holder.Process.Id
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $holder.Ready)) {
        if ($holder.Process.HasExited) { throw "The guard holder exited with code $($holder.Process.ExitCode) before it was ready." }
        if ($timer.Elapsed.TotalSeconds -gt 120) { $holder.Process.Kill($true); throw 'The guard holder did not become ready within two minutes.' }
        Start-Sleep -Milliseconds 50
    }

    return $holder
}

function Stop-PluriBotGuardHolder {
    param([Parameter(Mandatory=$true)]$Holder, [switch]$Kill)

    if ($Kill) { $Holder.Process.Kill($true) }
    else { [IO.File]::WriteAllText($Holder.Release, 'release') }
    if (-not $Holder.Process.WaitForExit(60000)) { $Holder.Process.Kill($true); throw 'The guard holder did not exit.' }
    $Holder.Process.Dispose()
}

function Get-PluriBotHolderText {
    param([Parameter(Mandatory=$true)]$Holder, [string]$Label = 'session', [string]$HostKind = 'claude')

    # The refusal names the holder's process and, for a session whose agent was selected, its host.
    $start = [Diagnostics.Process]::GetProcessById($Holder.ProcessId).StartTime.ToUniversalTime()
    $local = [datetime]::new($start.Ticks - ($start.Ticks % [TimeSpan]::TicksPerSecond), [DateTimeKind]::Utc).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    $hostPart = if ($HostKind.Length -gt 0) { ', host ' + $HostKind } else { '' }

    # The refusal names the package by the display name of the mission running here, as the engine does.
    return "another $(Get-PluriBotDisplayName) $Label is running for this folder (process $($Holder.ProcessId), started $local$hostPart)."
}

function Get-PluriBotTestLocationFolderName {
    param([Parameter(Mandatory=$true)][string]$Path)

    # The record folder name the design gives a location path: every run of characters outside [A-Za-z0-9] as one hyphen, at most 80
    # characters, then a hyphen and the first 16 hex characters of the SHA-256 of the upper-cased path.
    $hash = (Get-Sha256Text -Text $Path.ToUpperInvariant()).Substring(0, 16)
    $encoded = [regex]::Replace($Path, '[^A-Za-z0-9]+', '-')
    if ($encoded.Length -gt 80) { $encoded = $encoded.Substring(0, 80) }

    return $encoded + '-' + $hash
}

function Write-PluriBotTestLocationRecord {
    param([Parameter(Mandatory=$true)][string]$LocationPath, [hashtable]$Fields = @{}, [string]$FolderName = '')

    # Writes a record straight into the current store, as an earlier session at that location would have, and returns its folder.
    if ($FolderName.Length -eq 0) { $FolderName = Get-PluriBotTestLocationFolderName $LocationPath }
    $folder = Join-Path (Get-PluriBotLocationsDirectory) $FolderName
    New-Item -ItemType Directory -Force $folder | Out-Null
    $notes = New-PluriBotLocationNotes
    $notes['location_path'] = $LocationPath
    foreach ($key in $Fields.Keys) { $notes[$key] = [string]$Fields[$key] }
    Write-PluriBotLocationNotes -Path (Join-Path $folder 'LOCATION.md') -Notes $notes

    return $folder
}

function Invoke-PluriBotStoreCase {
    param([Parameter(Mandatory=$true)][string]$Name, [Parameter(Mandatory=$true)][scriptblock]$Body, [string]$GameRoot = '')

    # An isolated store and a game folder holding the candidate, for cases that call the store functions in this process.
    $root = Join-Path $script:ScratchRoot $Name
    $gameParent = if ($GameRoot.Length -gt 0) { $GameRoot } else { $root }
    $game = Join-Path $gameParent 'Store Game'
    New-Item -ItemType Directory -Force (Join-Path $game 'bin') | Out-Null
    [IO.File]::WriteAllBytes((Join-Path (Join-Path $game 'bin') 'game.exe'), [byte[]](1))
    $package = Join-Path $game $script:PackageFileName
    [IO.File]::WriteAllBytes($package, $script:CandidateBytes)
    $storeBody = $Body

    return Invoke-PluriBotWithLocalAppData -Path (Join-Path $root 'localappdata') -Action {
        New-Item -ItemType Directory -Force (Get-PluriBotStorePath) | Out-Null
        & $storeBody ([pscustomobject]@{ Root = $root; Game = $game; Package = $package })
    }
}

function Invoke-PluriBotTestLocationStep {
    param([Parameter(Mandatory=$true)][string]$Package, [AllowNull()][Collections.IDictionary]$GameNotes = $null)

    # The session's read-only location checks and its migration step for the record, as a DLSS session runs them.
    $location = Get-PluriBotLocationIdentity -PackagePath $Package
    $identity = Get-GameIdentity -Dir (Split-Path -Parent $Package)
    $plan = Get-PluriBotSessionLocationPlan -Location $location -GameIdentity $identity -GameNotes $GameNotes -GameNotesPath (Join-Path (Split-Path -Parent $Package) 'DLSS5-Bot.md')
    $result = Update-PluriBotSessionLocationRecord -Location $location -GameIdentity $identity -Plan $plan -Timestamp ((Get-Date).ToString('o'))

    return [pscustomobject]@{ Location = $location; Identity = $identity; Plan = $plan; Result = $result }
}

function Get-PluriBotFixtureLocation {
    param([Parameter(Mandatory=$true)]$Fixture)

    return Invoke-PluriBotWithLocalAppData -Path $Fixture.LocalAppData -Action { Get-PluriBotLocationIdentity -PackagePath $Fixture.Updater }
}

function Get-PluriBotFixtureStoreState {
    param([Parameter(Mandatory=$true)]$Fixture)

    # Every store file outside the per-launch folders, and the game notes, by hash, so a refused session can be shown to have written nothing.
    $lines = [Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $Fixture.MachineDirectory) {
        foreach ($file in @(Get-ChildItem -LiteralPath $Fixture.MachineDirectory -Recurse -File -Force | Where-Object { $_.FullName -notmatch 'guards|sessions|updates|prompts|snapshots' } | Sort-Object FullName)) {
            $lines.Add($file.FullName + '=' + (Get-FileHash -LiteralPath $file.FullName).Hash)
        }
    }
    if (Test-Path -LiteralPath $Fixture.GameNotesPath) { $lines.Add('game notes=' + (Get-FileHash -LiteralPath $Fixture.GameNotesPath).Hash) }

    return $lines -join '|'
}

function Read-PluriBotPromptCapture {
    param([Parameter(Mandatory=$true)][string]$Path)

    Assert-PluriBotTrue (Test-Path -LiteralPath $Path -PathType Leaf) 'The agent stub did not capture the generated prompt.'

    return [IO.File]::ReadAllText($Path, [Text.UTF8Encoding]::new($false, $true))
}

function Invoke-PluriBotLocationChannel {
    param([Parameter(Mandatory=$true)]$Fixture, [Parameter(Mandatory=$true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Arguments)

    return Invoke-PluriBotPackageProcess -Package $Fixture.Updater -Arguments (@('--internal-location-set') + $Arguments) -WorkingDirectory $Fixture.Game -Environment @{ LOCALAPPDATA = $Fixture.LocalAppData }
}

function New-PluriBotTestedPackageBytes {
    param([Parameter(Mandatory=$true)][object[]]$Tests, [hashtable]$Scripts = @{}, [switch]$Target, [AllowNull()][string[]]$State = $null, [switch]$Updatable)

    # A plain package declaring the given tests, each with its script (exit 0 unless given); with -Target, its target asks for game.exe in the package folder.
    # With -Updatable the tests are added to the candidate's own dlss5 mission instead, because no other mission takes updates.
    $fields = @{ tests = @($Tests | ForEach-Object { [ordered]@{ name = $_.Name; required = $_.Required; role = $_.Role; here_only = $_.HereOnly } }) }
    if ($Target) { $fields['target'] = $script:GateTarget | ConvertFrom-Json -AsHashtable }
    $files = [ordered]@{}
    foreach ($test in $Tests) { $files['TEST.' + $test.Name + '.ps1'] = $script:PackageUtf8.GetBytes($(if ($Scripts.ContainsKey($test.Name)) { $Scripts[$test.Name] } else { 'exit 0' }) + $script:PackageNewline) }
    $base = if ($Updatable) { $script:CandidateBytes } else { New-PluriBotPlainPackageBytes }
    $project = $script:PackageUtf8.GetString([byte[]](Get-PluriBotBootstrapIdentity -Bytes $base).MissionFiles['PROJECT.json']) | ConvertFrom-Json -AsHashtable
    foreach ($name in $fields.Keys) { $project[$name] = $fields[$name] }
    $files['PROJECT.json'] = $script:PackageUtf8.GetBytes(($project | ConvertTo-Json -Compress -Depth 32) + $script:PackageNewline)

    return ,(New-PluriBotPackageVariant -Bytes $base -Files $files -State $State)
}

# The copy as an update to the candidate leaves it: the engine keeps an edited mission and writes a record that waits for the user.
function New-PluriBotPendingUpdateBytes {
    param([Parameter(Mandatory=$true)][byte[]]$Bytes)

    $trust = (New-PluriBotTrustFixture -Whole @{ $script:CandidateVersion = $script:CandidateIdentity.Sha256 }).Trust

    return ,(New-PluriBotUpdatedCopyBytes -Local (Get-PluriBotBootstrapIdentity -Bytes $Bytes) -Chosen $script:CandidateIdentity -Trust $trust)
}

function New-PluriBotTestDeclaration {
    param([Parameter(Mandatory=$true)][string]$Name, [bool]$Required = $true, [string]$Role = 'dev', [bool]$HereOnly = $false)

    return [pscustomobject]@{ Name = $Name; Required = $Required; Role = $Role; HereOnly = $HereOnly }
}

function New-PluriBotTestRecordFixture {
    param([Parameter(Mandatory=$true)][string]$Name, [string]$Verdict = 'pass', [string]$Role = 'dev', [Parameter(Mandatory=$true)][string]$Mission, [string]$Time = '20261107T100000Z', [string]$Machine = '00000000-0000-0000-0000-000000000001', [string]$Location = '0123456789abcdef', [string]$Label = 'HOST|C:\Somewhere')

    return [pscustomobject]@{ Name = $Name; Verdict = $Verdict; Role = $Role; Mission = $Mission; Time = $Time; Machine = $Machine; Location = $Location; Label = $Label }
}

function New-PluriBotRecordStateLines {
    param([Parameter(Mandatory=$true)][AllowEmptyCollection()][object[]]$Records, [bool]$Armed = $false, $Update = $null)

    return ConvertTo-PluriBotStateBody ([pscustomobject]@{ Empty = $false; Armed = $Armed; MissionEdited = $false; ReplacedMissionHash = $null; Update = $Update; Records = $Records })
}

function Get-PluriBotPackageIdentityAt {
    param([Parameter(Mandatory=$true)][string]$PackagePath)

    return Get-PluriBotBootstrapIdentity -Bytes ([IO.File]::ReadAllBytes($PackagePath)) -Strict
}

function Get-PluriBotConsoleText {
    return ($script:PluriBotConsole.Output -join "`n")
}

function Remove-PluriBotSuiteScratch {
    Remove-Item -LiteralPath $script:ScratchRun -Recurse -Force -ErrorAction SilentlyContinue
}

# Prints the suite's summary and returns the exit code it ends with.
function Complete-PluriBotSuite {
    foreach ($slow in @($script:CaseTimes | Sort-Object Milliseconds -Descending | Select-Object -First 15)) { Write-Host "SLOW $($slow.Milliseconds) ms $($slow.Name)" }
    # With more parts than selected cases, some parts have nothing to run, which is no failure of the run.
    if ($script:CasesRun -eq 0 -and $script:CasesSelected -gt 0) {
        Write-Host "NO CASES IN THIS PART: other parts run the $script:CasesSelected selected cases."

        return 0
    }
    # A run that selected nothing has checked nothing, so it must not read as a pass.
    if ($script:CasesRun -eq 0) {
        Write-Host 'NO CASES RAN: the run selected nothing.'

        return 1
    }
    if ($script:Failures.Count -gt 0) {
        # Written on the summary's own stream, so that captured output keeps the failures ahead of it. Write-Error under ErrorActionPreference Stop would end the script after the first failure and hide the rest.
        foreach ($failure in $script:Failures) { Write-Host $failure }
        Write-Host "$($script:Failures.Count) FAILED, $script:Passed PASSED"

        return 1
    }
    if (Test-PluriBotSuiteFiltered) { Write-Host "PARTIAL RUN PASSED ($script:Passed): a filter selected the cases, so this run does not show that the whole suite passes." }
    else { Write-Host "ALL TESTS PASSED ($script:Passed)" }

    return 0
}

try {
    $script:Library = New-PluriBotCandidateLibrary -Path $UpdaterPath
    . $script:Library.Path -SelfPath $script:Library.SelfPath
    # Normal launcher mode initializes this before any agent launch; strict mode rejects reading it unset.
    $script:PluriBotChannel = $null
    $script:CandidateBytes = [IO.File]::ReadAllBytes($UpdaterPath)
    $script:CandidateIdentity = Get-PluriBotBootstrapIdentity -Bytes $script:CandidateBytes -Strict
    # The file name the candidate's mission declares, the only name it runs normally under.
    $script:PackageFileName = $script:CandidateIdentity.PackageFile
    # Versions are relative to the package under test: a later version is the next one.
    $script:CandidateVersion = $script:CandidateIdentity.Version
    $script:LaterVersion = $script:CandidateVersion + 1
    # A suite runs against a dev build while a release is prepared and against the release-kind candidate in the release checks, so a case
    # that needs a marked build takes this copy of the candidate with the dev mark, and a displayed pair primes the engine only when the
    # candidate itself carries a mark.
    $script:CandidateDevBytes = ConvertTo-PluriBotUnmarkedBytes $script:CandidateBytes 'dev'
    $script:CandidateEngineShown = [string]$script:CandidateVersion + $(if ([string]::IsNullOrEmpty($script:CandidateIdentity.Mark)) { '' } else { "'" })
    $script:ReleaseBytes = ConvertTo-PluriBotUnmarkedBytes $script:CandidateBytes
    $script:ReleaseIdentity = Get-PluriBotBootstrapIdentity -Bytes $script:ReleaseBytes
    $script:ReleasePair = [string]$script:ReleaseIdentity.Version + '-' + [string]$script:ReleaseIdentity.MissionVersion
}
catch {
    Remove-PluriBotSuiteScratch
    throw
}
