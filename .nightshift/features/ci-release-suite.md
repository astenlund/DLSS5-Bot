# Release suite in CI

Run the release suite's full checks in a GitHub Actions workflow, and let the same workflow tag, publish and check the release. The full checks are the steps of `tools/Invoke-PostReviewChecks.ps1`, which step 5 of the release procedure in `AGENTS.md` lists. A release then no longer waits for a local run on the author's machine, and the publication depends on a passing run for the exact reviewed bytes. User idea, 2026-11-20. The user widened it on 2026-12-26 from the full checks to the whole release, after Pluri-Bot had built a workflow of this kind. The [Release workflow record](https://github.com/astenlund/Pluri-Bot/blob/main/.nightshift/features/release-workflow.md) in Pluri-Bot gives the reasons for that design.

The spec is `.claude/specs/2026-12-26-release-workflow-design.md`. Its section "Added choices" lists what the spec adds to the points below, which the user accepted on 2026-12-26.

## Agreed direction

The user agreed to these points on 2026-12-26.

- **A pushed candidate branch starts the workflow.** The branch is named `r/v<engine>-<mission>`, for example `r/v4-1`, so removing `r/` gives the release tag. The mission version alone would not identify a release, because a release that changes only the engine keeps the mission version. The workflow refuses a branch whose name does not match the versions in `engine/pin.json` and `mission-dlss5/PROJECT.json`.
- **The author's machine no longer installs the release as a step of the procedure.** The engine already updates the machine. When a game copy is launched, it fetches the latest release in the background, verifies it and stages it. A later launch installs the staged release into the canonical slot and into that game copy. The author's machine then updates in the same way as every other machine.
- **The live check runs on a hosted runner.** After the publication, a job installs the release as the canonical copy in the runner's own empty store and runs the live check there. The live check can only run from the canonical copy, and it passes only when that copy is the latest release. A live check on the author's machine would therefore have to wait until game launches had installed the release. A later release can use this one as its baseline only after the live check has passed.
- **The release follows Pluri-Bot's approval design, except for when the user approves.** The user gives one approval on GitHub, and it covers the tag and the publication. The user can give it right after the push, but the workflow tags and publishes nothing until the tests have passed. In Pluri-Bot, GitHub asks for the approval only after the tests. A deploy key that only the approved job can read makes the pushes. Tag rules stop anyone from creating, moving or deleting a release tag by hand, so a bad release can only be superseded. The workflow commits the release's outcomes to `main`.
- **The design comes first, and the build waits for Pluri-Bot.** The spec can be written now. The build starts once Pluri-Bot has published engine v4 through its own workflow, because that release shows for the first time whether GitHub accepts the approval, the deploy key, the tag push and the publication.
- **A probe that cannot run does not block a release.** When a release changes the functions that start a host, the user runs the account check probe and the approval mode probe if possible, and the release record holds the result. When a probe cannot run, for example because the host's account has no tokens left, the release record says that the probe was not run. A probe that ran and failed still blocks the release. Today the full checks refuse such a release until both probes have passed.
- **The check of the real project knowledge file leaves the suite.** The case "current project knowledge parses" reads the file in the real store, which a clean runner does not have. Its checks move into `tools/Validate-Notes.ps1`, which already reads that file, and the release procedure runs the tool before the push.

## What the change affects

- `tools/Install-Canonical.ps1` refuses a slot that does not hold what `canonical_before` in the release record names, but the slot on a runner is empty. When no release is installed locally any more, the field has no use. `tools/Install-Canonical.ps1`, `tools/Verify-Candidate.ps1`, `tools/Release-Common.ps1`, the suite's publication cases, `records/releases/README.md` and `AGENTS.md` all use or describe it.
- `tools/Install-Canonical.ps1` also requires the passing readback that `tools/Publish-Release.ps1` recorded on the same machine, so the job that runs the live check needs that evidence.
- The live check reads GitHub without credentials, and hosted runners may share GitHub's limit on such reads. The job has to retry a check that could not complete, but it has to fail at once when `tools/Invoke-LiveCheck.ps1` reports a failed check.
- The review and the privacy sweep stay on the author's machine, because the sweep's literal terms exist only there.

## Open questions

- How long the candidate suite, the baseline suite and the interop suite take on a hosted runner, and whether one job can run all three. The suite is much smaller since the engine cases moved to Pluri-Bot, so one job may be enough, but nobody has measured it. Pluri-Bot's whole suite passed on a GitHub-hosted Windows runner on 2026-12-25, including its cases that need an active display.
- Whether another case needs something that a clean runner lacks. A search of `tests/` on 2026-12-26 found no other case that reads the real store. The remaining cases marked `# live-input` read only this repository. Only a run on a hosted runner can show whether a case depends on the machine in some other way.
