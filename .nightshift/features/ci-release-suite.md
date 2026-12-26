# Release suite in CI

Run the release suite's full checks in a GitHub Actions workflow, and let the same workflow tag, publish and check the release. The full checks are the steps of `tools/Invoke-PostReviewChecks.ps1`, which step 5 of the release procedure in `AGENTS.md` lists. A release then no longer waits for a local run on the author's machine, and the publication depends on a passing run for the exact reviewed bytes. User idea, 2026-11-20. The user widened it on 2026-12-26 from the full checks to the whole release, after Pluri-Bot had built a workflow of this kind. The [Release workflow record](https://github.com/astenlund/Pluri-Bot/blob/main/.nightshift/features/release-workflow.md) in Pluri-Bot gives the reasons for that design.

## Agreed direction

The user agreed to these points on 2026-12-26.

- **A pushed candidate branch starts the workflow.** The branch is named `r/v<engine>-<mission>`, for example `r/v4-1`, so removing `r/` gives the release tag. The mission version alone would not identify a release, because a release that changes only the engine keeps the mission version. The workflow refuses a branch whose name does not match the versions in `engine/pin.json` and `mission-dlss5/PROJECT.json`.
- **The author's machine no longer installs the release as a step of the procedure.** The engine already updates the machine. When a game copy is launched, it fetches the latest release in the background, verifies it and stages it. A later launch installs the staged release into the canonical slot and into that game copy. The author's machine then updates in the same way as every other machine.
- **The live check runs on a hosted runner.** After the publication, a job installs the release as the canonical copy in the runner's own empty store and runs the live check there. The live check can only run from the canonical copy, and it passes only when that copy is the latest release. A live check on the author's machine would therefore have to wait until game launches had installed the release. A later release can use this one as its baseline only after the live check has passed.

## What the change affects

- `tools/Install-Canonical.ps1` refuses a slot that does not hold what `canonical_before` in the release record names, but the slot on a runner is empty. When no release is installed locally any more, the field has no use. `tools/Install-Canonical.ps1`, `tools/Verify-Candidate.ps1`, `tools/Release-Common.ps1`, the suite's publication cases, `records/releases/README.md` and `AGENTS.md` all use or describe it.
- `tools/Install-Canonical.ps1` also requires the passing readback that `tools/Publish-Release.ps1` recorded on the same machine, so the job that runs the live check needs that evidence.
- The live check reads GitHub without credentials, and hosted runners may share GitHub's limit on such reads. The job has to retry a check that could not complete, but it has to fail at once when `tools/Invoke-LiveCheck.ps1` reports a failed check.
- The review and the privacy sweep stay on the author's machine, because the sweep's literal terms exist only there.

## Open questions

- Whether to copy Pluri-Bot's other choices: one approval that covers the tag and the publication, a deploy key that makes the pushes, rulesets that protect the tags, and a release record that the workflow commits to `main`.
- Whether to wait for Pluri-Bot's first release through its workflow before building this one. That release shows for the first time whether GitHub accepts the deploy key, the tag push and the publication.
- How to divide the candidate suite, the baseline suite and the interop suite over jobs, and how long they take on a hosted runner. Nobody has measured this repository's suites there. Pluri-Bot's whole suite passed on a GitHub-hosted Windows runner on 2026-12-25, including its cases that need an active display.
- Which cases need something that a clean runner lacks. The case that reads the shared project knowledge file from the real store fails there unless it gets a fixture or stays local. The other cases marked `# live-input` read only this repository. Nobody has checked whether other cases read state outside `test-runs\`, such as the canonical copy, the engine store or a host's command-line program.
- How the workflow gets the evidence about host launches when a release changes the functions that start a host. The full checks then read the records of the account check probe and the approval mode probe from the author's `release-records\probes` folder. No runner can produce the approval mode record, because that probe opens host windows for the user to judge.
