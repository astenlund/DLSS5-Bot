# Full candidate suite in every release

This feature replaced the targeted candidate suite of the full checks with a run of every case. The user asked on 2026-12-24 to weigh the change and agreed to it on 2026-12-25. The section "What shipped" describes the result, and the sections after it keep the reasoning from before the work.

## What shipped

- `tools/Invoke-FullSuite.ps1` runs every case against one package. The full checks use it for the candidate and for the baseline, and the procedure uses it for the baseline run before review. No result carries over from an earlier release.
- A rerun for the same release adopts each case that already passed, but only when the package has the same bytes and no file in `tests/`, `tools/`, `engine/`, `mission-dlss5/` or `.github/workflows/` changed. After any such change, every case runs. This one comparison replaced the rules that decided for each file whether its results could be carried.
- A case that failed or did not finish always reruns, and so does a case marked `# live-input`. A rerun can also adopt the passes that an interrupted run reported. `-Full` adopts nothing, for a change that the comparison does not see, such as an update of Git or PowerShell.
- New release records have no `suite_selection`. The tools ignore the field in older records.

## Why the change was considered

`tools/Invoke-PostReviewChecks.ps1` runs the targeted candidate suite (`tools/Invoke-CandidateSuite.ps1`), which [Lighter post-review gate](lighter-post-review-gate.md) introduced because the suite took over an hour. The suite became much shorter when [Remove the engine cases that Pluri-Bot runs](engine-cases-removal.md) shipped, so the saving may no longer justify the machinery. The targeted suite also accepts a risk that a full run does not have: a regression in a case that the release does not select stays hidden until the rotating sample or a later selection runs that case.

## What a full run could remove, as considered before the work

- The planning in `tools/Invoke-CandidateSuite.ps1`: the selected cases, the cases that the carry rules rerun, the rotating sample and the merge with the carried results. The `-Full` switch already runs every case.
- The field `suite_selection` of the release record, together with its validation in `tools/Release-Common.ps1`, its cases in `tests/Test-DLSS5Publication.ps1` and its row in `records/releases/README.md`.
- The parts of the release procedure in `AGENTS.md` that have the author record the selection and the reviewer assess it.
- The cases in `tools/Test-BaselineSuite.ps1` that cover only this machinery.

## How the open questions were settled

- The baseline suite also runs every case, so the carry rules are gone. The user asked that a rerun may still adopt cases that already passed when the code has not changed. The full checks can therefore reuse the baseline run from before review.
- The release tools ignore `suite_selection` in a record that holds it, so the record of v3-1 stays as it was written.
- [Release suite in CI](ci-release-suite.md) no longer has to find out how a CI run would obtain the baseline release's `candidate-results.json`, because that file no longer exists.
