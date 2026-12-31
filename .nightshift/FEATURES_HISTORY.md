# Features history

Implemented features, archived from `FEATURES.md` so the active backlog stays scannable, together with retired features, each marked retired. **Archaeological**: read only when consulted. When a feature (or a slice of a sliced feature) ships, or a feature is retired, append its entry here rather than to the active file.

The feature breakout file at `features/<slug>.md` stays in place as the historical design record; the entry here is a brief one-line note on what shipped, that the feature was retired and why, or, for a feature retired after some of its slices shipped, both, and in which feature scope or commit. If follow-up work on the same feature changes the design meaningfully, prefer editing the original breakout file (and adding a second entry here for the follow-up) over creating a new file.

## Cross-reference resolution

`/nightshift:ready` does **not** parse this file for work; it reads it only for the line-discipline check and the link checks, which verify links into it and count its links as keeping the records they name reachable. When a feature ships, every other `**Requires:**` line in `FEATURES.md` / `BUGS.md` that referenced it is edited at the same time to drop the now-satisfied reference, while each reference to a retired feature is re-decided instead (see the convention in `FEATURES.md`'s `## Requires lines` and `## Slicing` sections). The active `Requires:` lines therefore describe what is *currently* blocking and the dependency graph settles as work ships. This file is purely archaeological; read it when you want to know what already shipped, not to resolve dependencies.

## Entries

Entries shipped before this repository existed are in [Pluri-Bot's FEATURES_HISTORY.md](https://github.com/astenlund/Pluri-Bot/blob/main/.nightshift/FEATURES_HISTORY.md). Append entries shipped here below.

### [Lighter post-review gate](features/lighter-post-review-gate.md)

Shipped on 2026-12-09 in commits 7a9d6497da60a0eace5df7ed355292618528cc3e (the settled spec), 98f9b4a43c44636844d720b7c76aa9a73bd40c08 and 0af0d7263c9a7b24acd2d4663c6bd0bb4197f1cf. `tools/Invoke-PostReviewChecks.ps1` no longer runs the full candidate suite: `tools/Invoke-CandidateSuite.ps1` runs the release record's changed cases and its new `suite_selection`, the cases the carry rules rerun from the baseline release's `candidate-results.json`, and a rotating sample, a tenth of the declared cases rounded up, drawn from the cases nothing else selects that last ran longest ago, and carries every other result, which each case's new `ranOn` field marks as carried. `-Full`, a missing or unusable start, or a carry rule that calls for a full run runs every case, and a record without `suite_selection` is refused unless `-Full` is given. The next baseline may start from the merged record. `tools/Suite-Results.ps1` now holds what the baseline and candidate runners share. The first release to use the gate shows it on real bytes; until then, `tools/Test-BaselineSuite.ps1` covers it with fixtures.

### [Remove the engine cases that Pluri-Bot runs](features/engine-cases-removal.md)

Shipped on 2026-12-24 in commits 95fa7dbd24b9e40eb602d3fed2746f70dad73cf8 (the vendored harness, its pin and `tools/Update-HarnessPin.ps1`), 812586db3f7890436086aa7d7cbf662ea5eb63c7 (the suite and the release tools) and 44ab18a9f0c41dac48be4a04d56f0650438f5bba (`AGENTS.md`). The suite here no longer holds the 389 cases that moved whole to Pluri-Bot, and the 10 cases that moved in part keep only what they assert about the DLSS mission. The remaining 48 cases run on Pluri-Bot's test harness, which `tests/harness-pin.json` pins, and two new cases check the pin and the tool that updates it. The release tools read the harness's case command, its filters and its verdict for a partial run. This repository now relies on Pluri-Bot's release procedure for the engine's behavior. No release was needed, because the package does not contain the suite.

### [Full candidate suite in every release](features/full-candidate-run.md)

Shipped on 2026-12-25 in commits 293a09abfc3ef0d818a1ee58d0fdc4b0f84574c0 (the suite and the release tools) and ee1da4a944595834ff4eb4ed570e9d5687cc2ff5 (`AGENTS.md` and `records/releases/README.md`). In every release, `tools/Invoke-FullSuite.ps1` runs every case against the candidate and against the baseline. It replaces `tools/Invoke-BaselineSuite.ps1` and `tools/Invoke-CandidateSuite.ps1`, and with them the targeted selection, the rotating sample and the results that one release carried to the next. A rerun for the same release adopts the cases that already passed when the package and the code are unchanged. New release records have no `suite_selection`, and the tools ignore the field in the record of v3-1. This feature replaces the targeted candidate suite of [Lighter post-review gate](features/lighter-post-review-gate.md).

### [Lag of the latest release after publication](features/latest-release-lag.md)

Retired on 2026-12-30, not shipped. Nobody confirmed that GitHub's latest-release answer can lag after a publication, and the question no longer needs an answer: the live check of Pluri-Bot's shared release workflow tries again for a limited time when it still sees the previous release. The change that moved this repository to the shared tools retired the entry, as the shared release design planned.

### [Release suite in CI](features/ci-release-suite.md)

Shipped on 2026-12-31 with the release `v5-1`, package SHA-256 `0328dffe9dac4dee5aa8c907eedd2d0471f7b734a46bde763150535274a88d96`. Pushing a candidate branch `r/v<engine>-<mission>` starts a workflow that tests the package on a hosted runner, publishes the release after the user's approval and runs the live check. Pluri-Bot holds the workflow and its tools, and this repository only calls them. The first release through the workflow passed its live check, and a game copy on the author's machine then updated itself to v5-1. That update needed an agent session, because a game copy looks for an update on GitHub only when the engine prepares a session. The user wants to update without a session first, and Pluri-Bot's inbox report `2026-12-31-update-needs-an-agent-session-first.md` passes that on.
