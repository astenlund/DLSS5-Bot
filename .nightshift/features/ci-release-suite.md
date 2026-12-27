# Release suite in CI

Release DLSS5-Bot through a GitHub Actions workflow that tests, tags, publishes and checks the package, so that a release no longer waits for a local run on the author's machine. Pluri-Bot holds the workflow and its tools, and this repository only calls them. User idea, 2026-11-20. The user widened it on 2026-12-26 from the full checks to the whole release.

The spec is `.claude/specs/2026-12-27-shared-release-design.md`. It is a draft, and its section "Choices to accept" lists what the user has not decided yet.

## Agreed direction

- **Pluri-Bot holds the shared release machinery.** The user decided on 2026-12-27 to keep the machinery in each mission repository to a minimum, so that a new mission becomes relatively simple to create. The new design replaces the one of 2026-12-26, under which this repository would have held the whole workflow. The replaced design and the choices that the user accepted for it are in the Git history as `.claude/specs/2026-12-26-release-workflow-design.md`.
- **A pushed candidate branch starts the workflow.** The branch is named `r/v<engine>-<mission>`, for example `r/v4-1`, so removing `r/` gives the release tag. The user agreed to this on 2026-12-26.
- **The user can approve a release while its tests run.** Nothing is tagged or published before the tests have passed. The user agreed to this on 2026-12-26.
- **The author's machine no longer installs the release as a step of the procedure.** The engine updates that machine like every other machine. The user agreed to this on 2026-12-26.
- **The first release through the workflow adopts engine v4.** The user decided this on 2026-12-27. The author pins the engine with `tools/Update-EnginePin.ps1 -Tag v4`, or with the shared tool that replaces it. If the tool refuses v4 because Pluri-Bot has superseded it, the author asks the user which engine to use.

## What engine v4 needs

`tools/Compare-LaunchFunctions.ps1` stops on engine v4, because it does not know the new functions `Set-PluriBotProcessArguments` and `Test-PluriBotBatchCommand`. Engine v4 also changes three functions that the tool compares: `ConvertTo-PluriBotBatchArgument`, `Invoke-PluriBotInteractiveAgent` and `New-PluriBotHiddenProcessStartInfo`. The account check and approval mode probes are therefore due on v4 before a release uses it. A probe that fails blocks the release, but one that cannot run does not. This was found on 2026-12-27.

## Settled by trials

- A trial on a hosted runner on 2026-12-26 ran the candidate suite, the baseline suite, the interop suite, `tools/Verify-Candidate.ps1` and `tools/Test-BaselineSuite.ps1` in one job in 17 minutes. The only suite case that failed was "current project knowledge parses", because it reads a file that exists only in a real store. `tools/Verify-Candidate.ps1` failed its check of the canonical slot, which is empty on a runner. One case of `tools/Test-BaselineSuite.ps1` also failed, because of a fault that has since been fixed. The user could approve while the tests ran, and a rerun of only the approved job found the earlier test result.
- A trial with two temporary repositories on 2026-12-27 showed that a workflow that another repository holds can wait for the approval, read the deploy key and push `main` with a protected tag. It did not publish a GitHub release. The spec's section "What the trial showed" gives the results.
