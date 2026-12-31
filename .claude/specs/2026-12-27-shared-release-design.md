# Shared release design

The user agreed to the direction and accepted the choices in the section "Accepted choices" on 2026-12-27. On 2026-12-30, the user changed two points: only the account probe remains of the three probes and the launch comparison, and engine v5 instead of v4 is the first release through the workflow.

Pluri-Bot holds the tools and the workflow that release a mission. A mission repository, such as DLSS5-Bot, holds its mission and calls them. The purpose is to make a new mission simple to create and to maintain.

This design replaces the release workflow design of 2026-12-26, which would have built the whole workflow in this repository. That design is in the Git history as `.claude/specs/2026-12-26-release-workflow-design.md`.

## Goals

- A mission repository holds only what is specific to its mission, two pins and two short files that call Pluri-Bot.
- A release needs two decisions from the user: one to push the candidate, and one to approve the release on GitHub.
- The workflow publishes exactly the bytes that it tested.
- A check stays only if it can find a fault that matters to a user and that no other check finds.

## What a mission repository holds

| Path | Content |
| --- | --- |
| `mission-<id>/` | The mission files, as today |
| `engine/engine.cmd`, `engine/pin.json` | The vendored engine and its pin, as today |
| `tests/` | Test cases about this mission only |
| `.github/workflows/release.yml` | The trigger and one call to Pluri-Bot's workflow at a full commit hash |
| `tools/Invoke-PluriBot.ps1` | A short script that runs one of Pluri-Bot's tools |
| `AGENTS.md` and the backlog | The project's own instructions and plans |

There is no settings file. The mission ID, the mission version and the package name are already in `PROJECT.json`, the engine version is in `engine/pin.json`, and Git knows the repository.

`tools/Invoke-PluriBot.ps1` reads the commit hash from the workflow file and fetches Pluri-Bot at that commit into `.tmp/`. It then runs the named tool from there. The author's machine and GitHub therefore use the same version of every tool, and the hash exists in one place. The first use of a new hash needs the network, and later uses do not.

Pluri-Bot provides everything else: the build, the update of the engine pin, the test harness and its off-screen runner, the privacy sweep, the checks of the package, the workflow and the tool that creates the GitHub settings. The harness is no longer vendored, so its pin is no longer needed.

## A release

1. **Prepare.** The author changes the mission or the engine pin, builds the package and runs the affected cases.
2. **Review.** The author gets a clean review of the outgoing change and runs the privacy sweep.
3. **Push.** With the user's go-ahead, the author pushes the commit as the branch `r/v<engine>-<mission>`. The push states that the review passed. The commit must contain all of `main`.
4. **Approve.** The user approves the environment `release` on GitHub, before or after the tests end. Nothing is tagged or published until the tests have passed.

The workflow then runs these jobs in the mission repository:

- **Settings.** It checks that the approval and the tag rules are in force. The other jobs start only after this check, because GitHub gives a job the deploy key when the job starts.
- **Test.** It builds the package, runs the checks in the next section and keeps the tested package as an artifact. It has no access to the deploy key.
- **Release.** It starts after the approval and waits for the test job of the current run attempt. A result that GitHub carries over into that attempt counts. It checks the settings again and takes the tested package from the artifact. It pushes the candidate commit to `main` and as the tag in one atomic push, publishes the package, runs the live check and deletes the candidate branch if it still names the tested commit.

Things can change between the tests and the later steps, so the release job checks three facts again:

- **The candidate is still wanted.** Right before it pushes the tag, the job checks that the candidate branch still names the tested commit. If the author has pushed a fix to the branch in the meantime, the job stops before the tag. Once the tag exists, a fix needs a higher version.
- **The tests still apply.** The version check and the interop cases of the next section compare the candidate with the latest release. Right before it pushes the tag and again right before it publishes, the job checks that the latest release is still the one that the tests used. If it is not, the job stops, and the user reruns all jobs. When a newer version has been published, the tests of the older one then fail.
- **Pluri-Bot has not given up the engine.** The job checks this right before it pushes the tag and again right before it publishes. If Pluri-Bot has given up the engine, the job stops, and a rerun does not help, because the release then needs another engine.

**One run at a time.** The workflow uses a GitHub concurrency group, so a run waits until an earlier run in the same repository has ended. Two releases can therefore not publish at the same moment. When the author replaces a candidate whose approval is still open, the user rejects that approval, so that the new run can start. GitHub's documentation does not say whether a run that waits for an approval holds back the next one, but Pluri-Bot's trials on 2026-12-29 and 2026-12-30 showed that it does. The workflow file sets `queue: max`, because GitHub otherwise keeps only one waiting run and cancels the others.

The tag marks the tested commit itself. The workflow adds no commit, so there is no difference between the tested commit and the tagged one to explain or check.

## The checks

| Check | Decision | Reason |
| --- | --- | --- |
| The package's form, versions, mark and declared file name | Keep, shared | A wrong package can stop every copy from updating. |
| The engine is the pinned engine of a published Pluri-Bot release that Pluri-Bot has not given up | Keep, shared | It ties the release to an engine that Pluri-Bot has tested. |
| The version is higher than the latest release, and an unchanged mission version has an unchanged mission | Keep, shared | Copies update only when neither half of the version goes down and at least one goes up. The check reads the latest published package, so it needs no record. |
| The mission's own cases | Keep, in the mission | Only the mission knows its rules. |
| The interop cases, in which the latest release updates itself to the candidate | Keep, shared | A copy that cannot update cannot receive the fix either. The cases do not depend on the mission's content. |
| The live check | Keep, shared | It reads the published release through the reader that every copy uses. |
| The separate readback | Drop | The live check passes only when the latest release holds the candidate's bytes. |
| The baseline suite and the list of changed cases | Drop | It shows that a changed case fails against the previous release. The author can show that once, when writing the case. |
| Prompt parity and the recorded prompt changes | Drop | The reviewer sees a mission change in the diff. |
| The account probe | Move to Pluri-Bot's engine release | It tests engine code, so one result per engine serves every mission. |
| The launch comparison, and the approval and merge probes | Drop | Both probes need the user at a console, and no recorded run before a release found a problem. The comparison served mainly to avoid repeating them. |
| The installation on the author's machine | Drop | The engine updates that machine like any other. |
| The check of the author's own knowledge file | Drop | One machine's file says nothing about a release. |

Two of the checks need an earlier release:

- **The first release of a mission** has none. As long as GitHub reports no published release in the repository, the workflow skips the comparison with the latest release and the interop cases. A tag without a published release does not change this, so an interrupted first release can be rerun. When the workflow cannot read the list of releases, it stops.
- **A published release whose own updater is broken** would fail the interop cases of every later release, its own fix included. The mission's workflow file can therefore name another published release for the interop cases. That line is part of the reviewed change, and the author removes it after the fix is released.

Dropping prompt parity has a cost: when a new engine changes the text that it generates around a mission, no check in the mission repository reports it. Pluri-Bot's review of the engine has to find it.

Dropping the approval and merge probes has a cost too: no release step shows any longer that the real hosts accept the engine's launch arguments and can complete a merge. Pluri-Bot's release procedure therefore asks whoever changes a launch argument to start the real program with the changed arguments.

## No release record

A mission repository writes no more release records. The tag names the commit, the GitHub release holds the package and its SHA-256, and the run shows the checks and the approval. GitHub deletes the logs of a run after a limited time, but the tag and the release remain.

Without records, the workflow also needs no rules for baselines, failed predecessors, recorded outcomes or `superseded`. It needs no rule about unfinished releases either, because runs do not overlap and each run checks right before the publication that its tests still apply. The records of v1-1 and v3-1 stay in the repository as history, and no tool reads them. Pluri-Bot keeps its own records, which `engine/pin.json` updates depend on.

## When something goes wrong

The section "When a run fails" of Pluri-Bot's `docs/mission-repositories.md` holds the recovery steps, such as which jobs to rerun. They follow these rules:

- **Before the tag exists**, nothing has been released, and the version is still free. The user can rerun jobs, or the author can fix the candidate, get the fix reviewed and push the branch again.
- **After the tag exists and before the release is published**, a rerun can still finish the release. The workflow accepts a tag that marks the same commit and a draft that holds the tested bytes, and it goes on from there. It stops over a tag that marks another commit and over a file with other bytes. When no rerun can finish the release, the author gives the version up and releases the change under a higher one. The unused tag stays.
- **After the release is published**, it stays published, and nobody replaces its files. When the release is bad, the author releases a fix under a higher version.
- **When the live check gets no usable answer or still sees the previous release**, it tries again for a limited time, and then the job fails. The published release stays valid. The check can be made again as long as the release is still the latest one.

## What the trial showed

A trial on 2026-12-27 used two temporary public repositories, one that held a workflow and one that called it. [The documentation](https://docs.github.com/en/actions/how-tos/reuse-automations/reuse-workflows) describes the first two results.

- The approval of the calling repository held back the job of the shared workflow, and only the approved job could read the deploy key. The caller has to pass the secret by name.
- The shared workflow fetched its own scripts at its own commit, through `job.workflow_repository` and `job.workflow_sha`.
- The job pushed a commit to `main` and a protected tag in one atomic push.
- GitHub refused a release tag from the owner's account and from the job's own token, and it refused to move the finished tag even with the deploy key.

The trial did not publish a GitHub release, and it did not cover a rerun or a Windows runner. On GitHub's Free, Pro and Team plans, the approval works only in public repositories, so a mission repository has to be public.

## What limits a second mission today

The engine names `astenlund/DLSS5-Bot` as its only release repository, and it updates only packages with the mission ID `dlss5`. A second mission could therefore build and test with this design, but its copies could not update themselves, and the live check and the interop cases could not pass. Pluri-Bot has to let a mission name its own release repository before a second mission can use the release workflow. That is a change to the engine and not part of this design.

## Order of work

1. Pluri-Bot adds the shared tools, the shared workflow and their tests, and moves the account probe into its engine release. This step is done. The commit to call is `4cad86dac0664e0bc34818bcd30fa20f896a1384`.
2. DLSS5-Bot replaces its tools with the two short files, removes the cases that test those tools and shortens the release procedure in `AGENTS.md`. It also pins engine v5 and leaves the mission files unchanged. The same change retires the backlog entry "Lag of the latest release after publication", because the live check then tries again when it still sees the previous release. This step is done.
3. The user applies the GitHub settings. The tag rules also cover `v1-1` and `v3-1`, and on 2026-12-31 the user decided to leave the Git history and both tags as they are. This step is done.
4. DLSS5-Bot releases engine v5 as the first release through the workflow. Engine v4 gets no DLSS5-Bot release of its own, and v5 contains its changes. All three probes passed on v5 on 2026-12-29. This step is done: v5-1 was released on 2026-12-31, its live check passed, and a game copy on the author's machine updated itself to it.

## Accepted choices

The user accepted these choices on 2026-12-27. Some of them replace a decision that the user made for the earlier design.

1. The baseline suite and prompt parity are dropped.
2. Mission repositories write no release records. This drops the rules for `superseded` and the rule that every earlier release must be finished before the next one gets its tag, which the user accepted on 2026-12-26 and 2026-12-27. Release runs still go one at a time, as the section "A release" says.
3. The account probe moves to Pluri-Bot. The user's decisions about it move along: a failed probe blocks, and a probe that could not run does not block but is due again at the next engine release. The approval and merge probes and the launch comparison were part of this choice until the user dropped them, in Pluri-Bot on 2026-12-29 and in DLSS5-Bot on 2026-12-30.
4. The check of the author's knowledge file is dropped instead of moving into `tools/Validate-Notes.ps1`.
5. The test harness is fetched from Pluri-Bot instead of vendored.

## Acceptance

- The `tools/` folder of DLSS5-Bot holds only `Invoke-PluriBot.ps1`, and its workflow file only calls Pluri-Bot's workflow.
- Pluri-Bot's suite covers the shared tools with a mission other than `dlss5` wherever the engine allows it.
- The switch of DLSS5-Bot to the shared tools is accepted before any release. For that, the mission's cases pass on the author's machine through the shared suite, on a package with engine v5 and the unchanged mission. The interop cases, in which v3-1 updates itself to that package, pass in the same run.
- The first DLSS5-Bot release through the workflow passes its live check. On the author's machine, one game launch then stages it and a later launch installs it.
