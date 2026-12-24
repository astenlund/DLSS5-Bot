# Remove the engine cases that Pluri-Bot runs

Remove from this repository's suite the engine cases that Pluri-Bot now runs for each engine release, and take the shared test harness from a pinned Pluri-Bot commit instead of keeping copies of its helpers here.

## Context

Pluri-Bot copied 399 of the 437 cases that this suite declares at commit `7c9999538cb69918ce3eb7e92ea824108b3d4959` into its own release suite. An engine case is a case that still holds with a small fixture mission in place of the DLSS mission. Until this feature shipped, both repositories maintained those cases, so the copies could drift apart, and a release here kept rerunning them. Pluri-Bot's feature [Engine cases in Pluri-Bot](https://github.com/astenlund/Pluri-Bot/blob/main/.nightshift/features/engine-cases-in-pluri-bot.md) stays open until this part is done.

Pluri-Bot's note `2026-12-22-engine-cases-moved-to-pluri-bot.md` reported the move. The user decided at the inbox triage of 2026-12-24 to track it as a feature.

## Agreed direction

The user agreed these points on 2026-12-22, as Pluri-Bot's note and its feature record state them.

- DLSS5-Bot does not run the moved cases again. Its release relies on Pluri-Bot's run of the pinned engine.
- Remove each case that moved whole, and the helpers that only those cases use. Those are the 389 cases that neither list below names.
- In each of the 10 cases that moved in part, keep the assertions that quote the DLSS mission's text or files. Pluri-Bot took the engine half.
- Keep the 38 cases that did not move, and a few full launches of the real package. The user accepts that a fault which only the real mission triggers can be missed outside those launches.
- Vendor `tests/PluriBotHarness.ps1` from a pinned Pluri-Bot commit. The harness reads no other file beside it. Pluri-Bot's `AGENTS.md` adds that the harness is changed only there, never in a vendored copy.

## What the triage found

These points were checked on 2026-12-24 against Pluri-Bot at commit `cb78df3aafbfcfe7c6f91db9d1e21c819dac4fa1`.

- Pluri-Bot declares a case for each moved case. Three of them have another name there: `isolated prompt carries gpu probe facts and recovery rules` is `isolated prompt carries gpu probe facts`, `package shared AppData copy refuses arm and absorb and stays published` is `package shared AppData copy refuses arm, absorb and execute and stays published`, and `package real Git gate refuses an update that needs a tracked .bkp and notices the .bkp becoming tracked` is `package real Git gate refuses a modified tracked copy without engine trust and notices the .bkp becoming tracked`. Pluri-Bot's copy of the last one leaves out one assertion that the case here made. That assertion expected an update plan without a chosen release to skip an edited copy when Git tracks its `.bkp`. The engine never plans an update without a chosen release, so removing the case here loses no coverage of what a launch does. Pluri-Bot's case `update leaves a .bkp that Git tracks beside an untracked copy, and skips an update that would replace an edit there` checks the same skip with a chosen release.
- Pluri-Bot's note says that the move changed no engine bytes and that the moved cases ran against engine v3.
- The harness came into Pluri-Bot with commit `5e6c455`, which is on its `main` on GitHub. That commit is newer than the commit that `engine/pin.json` names for engine v3, so the harness needs a pin of its own.
- The release tools cannot read a suite built on the harness yet. `tools/Suite-Results.ps1` finds cases by the command `Invoke-Dlss5Case`, while the harness declares them with `Invoke-PluriBotCase`. `tools/Suite-Results.ps1` and `tools/Invoke-Suite.ps1` set the filters in `DLSS5_TEST_CASE_FILTER` and `DLSS5_TEST_FILE_FILTER`, while the harness reads `PLURI_BOT_TEST_CASE_FILTER` and `PLURI_BOT_TEST_FILE_FILTER`. A filtered run that passes ends with `PARTIAL RUN PASSED` in the harness, and both tools accept only `ALL TESTS PASSED` or a count of failures. The targeted candidate suite of the full checks uses these filters. `tools/Invoke-PostReviewChecks.ps1` clears the two old filter variables before it runs any suite, so it must clear the new ones. `tools/Test-BaselineSuite.ps1` tests this behavior with fixtures that use the old names, and it extracts the functions `Invoke-Dlss5Case` and `Test-Dlss5SuiteFiltered` from `tests/Test-DLSS5Adder.ps1`, so it breaks when they leave that file.
- `Assert-PluriBotThrows` in the harness requires each case to name the reason for the refusal, so each remaining case that asserts a refusal must name one.
- Ten test files lose all their cases: `Test-DLSS5Fingerprint.ps1`, `Test-DLSS5Guard.ps1`, `Test-DLSS5HostModel.ps1`, `Test-DLSS5LineEndings.ps1`, `Test-DLSS5LocalEngine.ps1`, `Test-DLSS5Merge.ps1`, `Test-DLSS5Releases.ps1`, `Test-DLSS5Remove.ps1`, `Test-DLSS5Stores.ps1` and `Test-DLSS5Tests.ps1`. `tools/Suite-Results.ps1` reruns every case when code that the cases share changes, so the first baseline run and the first candidate run after this work are full runs of the smaller suite.
- `New-Dlss5ProjectVariantBytes` is defined twice with different parameters, in `Test-DLSS5Package.ps1` and in `Test-DLSS5Configure.ps1`, and the file that loads last wins. The harness names the version from `Test-DLSS5Configure.ps1` `New-PluriBotProjectJsonBytes`.

## Settled questions

The user settled these questions on 2026-12-24.

- The seven cases that moved in part and that already launched the real package still launch it. No other launch was added, and the interop suite kept its cases.
- `tests/harness-pin.json` records the Pluri-Bot commit and the SHA-256 of the vendored harness. `tools/Update-HarnessPin.ps1` updates the file and its pin together, and it accepts only a commit that Pluri-Bot's `main` holds. A suite case fails when the vendored harness differs from the pin.
- An engine pin update does not have to show that Pluri-Bot's suite passed. This repository relies on Pluri-Bot's release procedure, which requires that suite to pass, and `AGENTS.md` says so.
- `tests/fixtures/` keeps the legacy v67 package, because the release record of v1-1 names its path. The v22 and v49 packages are gone.

## New names of the trimmed cases

Each case that moved in part got a new name here, because its old name described the engine half that Pluri-Bot took.

| Old name | New name |
| --- | --- |
| isolated full startup writes external notes | isolated session prompt tells the agent to read the shared AppData context |
| isolated prompt carries gpu probe facts and recovery rules | isolated prompt carries gpu probe recovery rules |
| isolated non-git launch snapshots, reports, and removes its session snapshot | isolated non-git launch carries the session snapshot rules |
| isolated prompt names every instruction file it writes | isolated prompt points at every instruction file, and the files carry their rules |
| isolated missing git under git metadata starts a diagnosis-only session | isolated missing git under git metadata carries the diagnosis-only rules |
| isolated git inspection failure starts a diagnosis-only session | isolated git inspection failure carries the diagnosis-only rules |
| dump-payload flag writes payload and mission files | dump-payload flag writes the mission's instruction files |
| isolated clean Git game folder runs a session after a local adoption and after a Take that kept the engine backup | isolated Git session after a local adoption carries the engine trust rules |
| mission stores declarations parse, refuse every illegal form, default literally and survive the project writer | mission stores the DLSS mission declares its three stores and its display check |
| mission stores placeholders follow the declared slots, and the generated rules are placed once in the template text | mission stores the DLSS template names every declared store and places the generated rules once |

## Cases that moved in part

### Test-DLSS5Adder.ps1

- isolated full startup writes external notes
- isolated prompt carries gpu probe facts and recovery rules
- isolated non-git launch snapshots, reports, and removes its session snapshot
- isolated prompt names every instruction file it writes
- isolated missing git under git metadata starts a diagnosis-only session
- isolated git inspection failure starts a diagnosis-only session
- dump-payload flag writes payload and mission files
- isolated clean Git game folder runs a session after a local adoption and after a Take that kept the engine backup

### Test-DLSS5MissionStores.ps1

- mission stores declarations parse, refuse every illegal form, default literally and survive the project writer
- mission stores placeholders follow the declared slots, and the generated rules are placed once in the template text

## Cases that did not move

### Test-DLSS5Adder.ps1

- current project knowledge parses
- prompt does not mention HDR
- prompt delegates current research early
- prompt requires display selection and primary
- prompt defines complete target display records
- prompt requires primary visual validation
- prompt offers research backed optimization after visual pass
- prompt uses one sequential fresh reviewer
- prompt communicates for gamers
- prompt limits Git to startup preflight
- prompt leaves Git administration to user
- prompt separates shared project knowledge
- prompt omits the retired shared-context Ideas guard
- isolated prompt carries local runtime build rules
- isolated prompt carries managed python rules

### Test-DLSS5Configure.ps1

- configure release missions declare their approval mode and target

### Test-DLSS5Package.ps1

- package release file is a sectioned dlss5 package in published form
- package build refuses a release candidate its engine source does not hold, before writing a package
- package build from a tree is the dev kind, a clean candidate the unmarked release kind, each recording its sources
- package pin update refuses a release whose tag names another engine version, before writing the pin

### Test-DLSS5Publication.ps1

- publication checks accept later pairs and refuse each broken rule with its own reason
- publication of two candidates for the same successor publishes at most one
- publication release record refuses each malformed field
- publication child tool helper names a failing tool's own error
- publication full checks name a failing suite tool's own error
- publication verification scans the release record before the author commits it
- publication reads a Pluri-Bot release record that is unreadable, incomplete or complete
- publication install writes the release's trust and history before the slot, completes a retry, installs over a failed live check's release and stops over unexpected bytes
- publication a tag's workflow leaves its release a draft, and only the approved publish workflow publishes it
- publication draft step creates a draft only when the listing shows none, completes an incomplete draft and stops over an unknown or conflicting release
- publication publish step never publishes a draft whose publication checks refuse
- publication readback retry keeps a passing record unless GitHub contradicts it, and keeps the run a retry did not start
- publication readback appends what an anonymous reader of the latest release saw, and the read never changes the readback
- publication publish step rereads the latest release for a while before it fails the run
- publication the privacy sweep passes fixture addresses and URL user information and fails real addresses
- publication launch evidence takes the comparison or the candidate's own passing probe records, and an unclassified helper of a compared function or a probe, or a missing compared function, stops the comparison
- publication prompt parity reverses an added or a removed instruction file by its whole-file change, and refuses one the candidate contradicts
- publication prompt changes carry an added or a removed instruction file whole from the side that holds it, and refuse a change the baseline or the working tree contradicts
