# Features history

Entries shipped before this repository existed are in [Pluri-Bot's FEATURES_HISTORY.md](https://github.com/astenlund/Pluri-Bot/blob/main/.nightshift/FEATURES_HISTORY.md). Append entries shipped here below.

### [Lighter post-review gate](features/lighter-post-review-gate.md)

Shipped on 2026-12-09 in commits 7a9d6497da60a0eace5df7ed355292618528cc3e (the settled spec), 98f9b4a43c44636844d720b7c76aa9a73bd40c08 and 0af0d7263c9a7b24acd2d4663c6bd0bb4197f1cf. `tools/Invoke-PostReviewChecks.ps1` no longer runs the full candidate suite: `tools/Invoke-CandidateSuite.ps1` runs the release record's changed cases and its new `suite_selection`, the cases the carry rules rerun from the baseline release's `candidate-results.json`, and a rotating sample of the stalest tenth of the cases, and carries every other result, which each case's new `ranOn` field marks as carried. `-Full`, or a missing or unusable start, runs every case, and a record without `suite_selection` is refused unless `-Full` is given. The next baseline may start from the merged record. `tools/Suite-Results.ps1` now holds what the baseline and candidate runners share. The first release to use the gate shows it on real bytes; until then, `tools/Test-BaselineSuite.ps1` covers it with fixtures.
