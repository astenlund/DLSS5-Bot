# Release suite in CI

Release DLSS5-Bot through a GitHub Actions workflow that tests, tags, publishes and checks the package, so that a release no longer waits for the full suite to run on the author's machine. Pluri-Bot holds the workflow and its tools, and this repository only calls them. User idea, 2026-11-20. The user widened it on 2026-12-26 from the full checks to the whole release.

The spec is `.claude/specs/2026-12-27-shared-release-design.md`. Its section "Accepted choices" lists what the user accepted on 2026-12-27.

## Agreed direction

- **Pluri-Bot holds the shared release machinery.** The user decided on 2026-12-27 to keep the machinery in each mission repository to a minimum, so that a new mission becomes relatively simple to create. The new design replaces the one of 2026-12-26, under which this repository would have held the whole workflow. The replaced design and the choices that the user accepted for it are in the Git history as `.claude/specs/2026-12-26-release-workflow-design.md`.
- **A pushed candidate branch starts the workflow.** The branch is named `r/v<engine>-<mission>`, for example `r/v5-1`, so removing `r/` gives the release tag. The user agreed to this on 2026-12-26.
- **The user can approve a release while its tests run.** Nothing is tagged or published before the tests have passed. The user agreed to this on 2026-12-26.
- **The author's machine no longer installs the release as a step of the procedure.** The engine updates that machine like every other machine. The user agreed to this on 2026-12-26.
- **The first release through the workflow adopts engine v5.** The user decided this on 2026-12-30, after Pluri-Bot had released v5, and it replaces the decision of 2026-12-27 to adopt v4. The author pins the engine with the shared tool `Update-EnginePin -Tag v5`. If the tool refuses v5 because Pluri-Bot has superseded it, the author asks the user which engine to use. The inbox report `2026-12-29-pluri-bot-released-engine-v5.md` announced the engine.
- **The manual probes are dropped.** The user decided on 2026-12-30 that DLSS5-Bot drops the approval probe, the merge probe and the launch function comparison, as Pluri-Bot did on 2026-12-29. Pluri-Bot runs the account probe before each engine release. The spec's section "The checks" gives the reasons. The inbox report `2026-12-29-pluri-bot-dropped-manual-host-probes.md` raised the question.

## State

DLSS5-Bot has used the shared tools since the change of 2026-12-30, which also pinned engine v5. `AGENTS.md` describes the new release procedure. On 2026-12-31 the GitHub settings were applied with the user's go-ahead, and `Test-ReleaseSettings` found them in force. On the same day, [the first run of the workflow](https://github.com/astenlund/DLSS5-Bot/actions/runs/52965689361) released v5-1, package SHA-256 `0328dffe9dac4dee5aa8c907eedd2d0471f7b734a46bde763150535274a88d96`. All 29 cases passed on the hosted runner, the user approved the release while the test job ran, and the live check passed. One step remains, and it waits for the user:

- On the author's machine, one game launch has to stage the release, and a later launch has to install it, as the spec's section "Acceptance" asks. The feature ships when both have happened.

## What Pluri-Bot delivered

The shared tools and the workflow are on Pluri-Bot's `main`, and the commit to call them at is `4cad86dac0664e0bc34818bcd30fa20f896a1384`. Pluri-Bot's `docs/mission-repositories.md` describes what a mission repository holds and how its release runs. On 2026-12-30, a trial release of a small mission called the workflow at the earlier commit `cfd976c867e6e810639611f81f4e11a4ebd2cc06`. Its first candidate was published and failed only the live check. Its second candidate stopped at the interop cases, before the tag. Both can pass only for the mission `dlss5`, so the first DLSS5-Bot release is the first run of the shared versions on a GitHub-hosted runner that can pass. The user decided on 2026-12-30 to switch DLSS5-Bot to the shared tools. The inbox report `2026-12-30-pluri-bot-shared-release-tools-ready.md` announced the tools, and Pluri-Bot's `.nightshift/features/shared-release-tools.md` records the trial in full.

## Settled by trials

- A trial on a hosted runner on 2026-12-26 ran the candidate suite, the baseline suite, the interop suite, `tools/Verify-Candidate.ps1` and `tools/Test-BaselineSuite.ps1` in one job in 17 minutes. The only suite case that failed was "current project knowledge parses", because it reads a file that exists only in a real store. `tools/Verify-Candidate.ps1` failed its check of the canonical slot, which is empty on a runner. One case of `tools/Test-BaselineSuite.ps1` also failed, because of a fault that has since been fixed. The user could approve while the tests ran, and a rerun of only the approved job found the earlier test result.
- A trial with two temporary repositories on 2026-12-27 showed that a workflow that another repository holds can wait for the approval, read the deploy key and push `main` with a protected tag. It did not publish a GitHub release. The spec's section "What the trial showed" gives the results.
