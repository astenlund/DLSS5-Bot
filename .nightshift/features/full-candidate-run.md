# Full candidate suite in every release

Weigh replacing the targeted candidate suite of the full checks with a run of every case (user decision, 2026-12-24).

## Why

`tools/Invoke-PostReviewChecks.ps1` runs the targeted candidate suite (`tools/Invoke-CandidateSuite.ps1`), which [Lighter post-review gate](lighter-post-review-gate.md) introduced because the suite took over an hour. The suite became much shorter when [Remove the engine cases that Pluri-Bot runs](engine-cases-removal.md) shipped, so the saving may no longer justify the machinery. The targeted suite also accepts a risk that a full run does not have: a regression in a case that the release does not select stays hidden until the rotating sample or a later selection runs that case.

## What a full run could remove

- The planning in `tools/Invoke-CandidateSuite.ps1`: the selected cases, the cases that the carry rules rerun, the rotating sample and the merge with the carried results. The `-Full` switch already runs every case.
- The field `suite_selection` of the release record, together with its validation in `tools/Release-Common.ps1`, its cases in `tests/Test-DLSS5Publication.ps1` and its row in `records/releases/README.md`.
- The parts of the release procedure in `AGENTS.md` that have the author record the selection and the reviewer assess it.
- The cases in `tools/Test-BaselineSuite.ps1` that cover only this machinery.

## Open questions

- Whether the baseline suite should also run every case. `tools/Invoke-BaselineSuite.ps1` starts from the baseline release's `candidate-results.json` and uses the same carry rules in `tools/Suite-Results.ps1`. If the baseline suite keeps them, only the code that serves the candidate suite alone can go. If the baseline suite also runs in full, the carry rules can go too, and each release then waits for two full runs in the full checks unless they can reuse the baseline run that the procedure asks for before review.
- What the release tools do with a record that already holds `suite_selection`, as the record of v3-1 does. They have to accept such a record or ignore the field.
- Whether [Release suite in CI](ci-release-suite.md) should wait for this feature. A CI job that runs every case against the candidate and the baseline would not need the baseline release's `candidate-results.json`, which is one of that feature's open questions.
