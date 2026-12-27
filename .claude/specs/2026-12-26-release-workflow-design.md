# Release workflow design

This spec describes a GitHub Actions workflow that tests, tags, publishes and checks a DLSS5-Bot release. It is the design for the feature "Release suite in CI" in `.nightshift/FEATURES.md`. The workflow replaces most of the release procedure in `AGENTS.md` that the author runs by hand today.

The user agreed to the direction and to most of the choices that this spec adds on 2026-12-26. The section "Added choices" lists those choices and dates the later ones. This design is modeled on Pluri-Bot's release workflow. The build was to wait until Pluri-Bot had published engine v4 through that workflow, which happened on 2026-12-26 with a passing readback.

## Goals

- The author no longer waits for a local run of the full checks.
- The workflow publishes exactly the bytes that were reviewed and tested.
- A normal release needs two decisions from the user: one to push the candidate, and one to approve the release on GitHub.
- The author's machine gets a release in the same way as every other machine.

## Outside the scope

- The review, the privacy sweep and the live host probes stay on the author's machine. The sweep's literal terms exist only there, and the probes need a signed-in host or a person at the screen.
- The engine and the mission do not change.
- `tools/Invoke-FullSuite.ps1` keeps its rules for adopting earlier passes, although a fresh runner never has any to adopt. Whether those rules are still worth keeping is a question for later.

## What the author does

1. **Prepare the candidate.** The author makes the change, pins a new engine if there is one, builds the package and writes the release record with the package's hashes, as today. The author runs the affected cases and `tools/Verify-Candidate.ps1` locally. A local run of the baseline suite is no longer required.
2. **Check the machine's own files.** The author runs `tools/Validate-Notes.ps1`, which takes over the checks of the case "current project knowledge parses". That case leaves the suite, because it reads a file that exists only in a real store.
3. **Run the probes if they are needed.** The section "Probe results" describes when they are needed and what the record says about them.
4. **Get a review.** After a clean verdict, the author records `review` as `pass` and commits the record.
5. **Push the candidate.** The author runs the privacy sweep over the outgoing range. With the user's go-ahead, the author pushes the reviewed commit as the branch `r/v<engine>-<mission>`. The commit must contain every commit of `main` on GitHub. The push does not move `main`.
6. **Approve the release.** The user approves the environment `release` on GitHub, either right after the push or later. This one approval covers the tag and the publication, but nothing is tagged or published until the tests have passed. An approval covers only its own run, so a fix that is pushed later needs a new one.
7. **Follow up.** The author fetches `main`, checks the outcomes in the release record and updates the backlog.

## The workflow

A push to a branch named `r/v<engine>-<mission>` starts the workflow. It has a settings job, a test job and a release job, and all three run on GitHub-hosted Windows runners. The test job and the release job both need the settings job, but neither needs the other. The release job runs on a machine of its own, so its Pluri-Bot store is empty.

### Settings job

The settings job checks that the approval and the tag rules are in force on GitHub. It has no access to the deploy key. If the check fails, neither of the other jobs starts.

This check has a job of its own because GitHub gives a job the secrets of its environment when the job starts. If the approval rule were missing, a release job that made the only check would start without an approval and would already hold the deploy key.

### Test job

The test job has no access to the deploy key and cannot write to the repository. It stops at the first step that fails, and it takes the cheap checks first so that a candidate that cannot be released fails early.

1. Check the candidate. The branch name must match the versions in `engine/pin.json` and `mission-dlss5/PROJECT.json`. The branch must still name the commit under test, and that commit must contain all of `main`. The tag must not exist yet. The release record for the tag must exist, and it must hold a passing review.
2. Build the package from the pinned engine. Its hashes must equal those in the release record.
3. Run the publication checks of `tools/Test-Publication.ps1`.
4. Run `tools/Verify-Candidate.ps1` and `tools/Test-BaselineSuite.ps1`.
5. Run the full checks of `tools/Invoke-PostReviewChecks.ps1` with `-Full`: the candidate suite, the interop suite, the launch evidence and the baseline suite with its comparison.

The job keeps the output of the checks as an artifact, also when a check fails.

### Release job

The release job starts only after the user's approval, because it uses the environment `release`. Only this job can read the deploy key. The job does not depend on the test job in the workflow file, because GitHub would then ask for the approval only after the tests. It waits for the test job itself.

1. Wait for the test job of the same run. Go on only when GitHub reports that it succeeded. If GitHub cannot be read, or if its answer does not list the test job, ask again until the time limit of the wait. If the test job failed or was cancelled, or if the wait runs out of time, the job stops before its tag step.
2. Check the approval and the tag rules again. When the user reruns only the failed jobs, GitHub does not repeat a settings job that passed, so only this check can then find a rule that was removed in the meantime.
3. Build the package again. Its hashes must equal those in the release record. Then run the publication checks again, because another release may have been published since the test job ran them. Also check that every earlier tagged release is finished or superseded, as described below. A tag can never be moved, so these checks come before the tag, and a problem that they find does not use up the version.
4. Commit the outcomes `verify` and `post_review_checks` to the release record, on top of the tested commit. Push that commit to `main`, as the tag and to the candidate branch in one atomic push. GitHub refuses the whole push if `main` or the branch has moved since the test job checked it. This push must not start the workflow again. A push with a deploy key starts workflows, and this one updates a branch whose name matches the trigger, so the workflow has to suppress that run. Pluri-Bot does this with `[skip ci]` in the subject of the commit.
5. Check that this version is not superseded. The job reads the release record on `main` for this, and it stops if `superseded` is filled in or if it cannot read the record. Then build the package from the tagged commit, run the publication checks again and create the draft release.
6. Check the draft's own files, run the publication checks once more, and check again in the same way that this version is not superseded. Then publish the draft and read the published files back. When the release is already published, a rerun skips both checks of `superseded`, so that it can still finish the readback and the live check. In this step, the workflow judges only whether the published files are the reviewed ones, and it records its verdict as `readback`. Whether GitHub names the release as the latest one is a question for the live check, which can wait for a late answer.
7. Install the published package as the canonical copy in the runner's empty store, and run the live check.
8. Commit the outcomes to the release record on `main`. This step runs whenever the tag exists, also when an earlier step failed.
9. Delete the candidate branch, if every step passed and the branch still names the tagged commit.

**One release at a time.** A release gets its tag only when every earlier tagged release is finished or superseded. A release is finished when its record holds a result for `readback` and for `live_check`, or a `readback` of `fail`. It does not matter whether the results are `pass` or `fail`. A release is superseded when the field `superseded` in its record is filled in. The release job reads this from the records in the tested commit, which contains all of `main`. The result still holds when the tag is created, because GitHub refuses the push of the tag if `main` has moved.

Two releases can therefore never be published at the same time, and an older release can never be published after a newer one has its tag. For this reason, the workflow does not need the concurrency group with which `.github/workflows/publish.yml` keeps two publications apart today.

When the job stops early, its message says that it stopped before its tag step. It does not say that nothing was tagged, because an earlier attempt of the same run may already have created the tag.

The live check is a step of this job and not a job of its own, because GitHub asks for an approval for each job that uses the environment.

The tagged commit differs from the tested commit only in the release record. The record is not part of the package, and step 5 shows that the package built from the tag is still the reviewed one.

## The live check

The live check now runs seconds after the publication, while today it runs minutes later. Nobody has confirmed whether GitHub can still name the previous release for a while after a publication. The check also reads GitHub without credentials, and GitHub limits such reads by IP address, which hosted runners may share. A single unsuccessful read therefore must not condemn a good release.

| What the live check reports | What the workflow does |
| --- | --- |
| The new release with the recorded SHA-256 | Records `live_check` as `pass`. |
| The release that the record names in `last_published` | Tries again for a limited time, and then leaves the check pending. |
| A refusal outside the category `parse`, a timeout or an unusable report | Tries again for a limited time, and then leaves the check pending. |
| Any other release, other bytes under the same tag, or a refusal in the category `parse` | Records `live_check` as `fail` at once. |

A pending check fails the job and records nothing. The user can then rerun the failed job.

A failed live check also fails the job, and the release stays published. What happens next depends on the cause:

- **The cause lies outside the package**, as when GitHub once sends an answer that the engine cannot read. The user reruns the failed job. If the live check then passes, the workflow replaces the recorded `fail` with `pass`. This cannot hide a real fault, because the check passes only when GitHub names this release with the recorded SHA-256.
- **The package has to change.** The author releases the change under a new version and fills in `superseded` in the record of this release.

## When a result is recorded and when it is final

These rules hold for both `readback` and `live_check`, because the two together decide whether a release is finished and whether a later release can use it as its baseline.

- **The workflow records only a verdict.** When GitHub does not answer, the workflow records nothing and the job fails. A result that is missing stays missing, and an earlier result stays as it is. The workflow records `readback` as `fail` only when the published files are not the reviewed ones.
- **The author never records a result by hand.** When no rerun can supply a missing result, the author fills in `superseded` instead, as the section "When a run fails" describes. A `fail` in a record therefore always means that a check failed.
- **A `pass` is final.** No rerun replaces it.
- **A `fail` can become a `pass`** through a rerun, until a newer release has its tag. If that happens while the next candidate is being prepared, `main` moves, so GitHub refuses the tag of that candidate. The author then corrects the candidate's record and gets the change reviewed.
- **Every result is final once a newer release has its tag.** Before the workflow writes a result to `main`, it checks whether `main` already holds the record of a newer tagged release. If it does, the workflow writes nothing.

## Installation on real machines

No step installs a release on the author's machine any more. The engine already does this: a launch of a game copy fetches, verifies and stages the latest release, and a later launch installs it into the canonical slot and into that game copy. A game copy that runs a local engine is an exception. It keeps that engine when the user chooses Keep or when the launch cannot ask.

`tools/Install-Canonical.ps1` remains for the runner. It installs only into an empty slot or a slot that already holds the same release, and it refuses every other slot. It can therefore never replace the canonical copy on a machine that is in use.

## Probe results

A probe is needed when a release changes what the probe tests, and also when a `not-run` result carries over from the baseline, as described below. The changes that make a probe necessary are these:

- **The account check probe and the approval mode probe** are needed when a release changes the functions that start a host.
- **The merge probe** is needed when a release changes the merge prompt or the merge flow, which are the engine's functions that prepare a merge, run it and read its result.

The full checks find both kinds of change by comparing the candidate with the baseline. Today, `tools/Compare-LaunchFunctions.ps1` compares only the functions that start a host, so the change that builds the workflow adds a comparison of the merge functions. That comparison also stops when it meets a function that it does not know, as today's comparison does.

When a probe is needed, the release record holds an entry for that probe and each host that the probe covers. An entry names the SHA-256 of the package and one of these results:

- **`pass`**: the probe ran and passed.
- **`fail`**: the probe ran and failed. A failure blocks the release, because it shows that the package may not start that host or merge a mission with it correctly (user decision, 2026-12-26).
- **`not-run`**: the probe could not run, for example because the host's account had no usage left. The entry gives a reason from a fixed list, so that the public record never describes the author's machine. This result does not block the release (user decision, 2026-12-26).

Each host is judged separately. If Codex has no usage left, the Claude results still count, and only Codex is recorded as `not-run`.

The full checks refuse a record that lacks a needed entry or names another package. A forgotten probe therefore cannot pass as one that could not run. A tool writes the entries from the local probe records, so nobody copies a verdict by hand. The probe records themselves stay on the author's machine.

**A `not-run` result carries over to the next release.** The comparisons only look at what changed since the baseline. Without this rule, the next release would show no change and the host would never be probed. When the baseline's record holds a `not-run` entry, the next release therefore needs an entry for the same probe and host, even if the functions that the probe tests did not change. That entry may again be `not-run`.

## The release record

New records use schema 2. It differs from schema 1 in four ways:

- `canonical_before` is gone, because nothing installs over an existing canonical copy.
- The outcome `install` is gone, because the installation is now a part of the live check.
- The probe entries are new.
- The field `superseded` is new. It is empty until the author fills it in, and then it says why this tagged version should no longer be used, whether or not it was published. The reason can be a failed check, a defect found later, or a version that can no longer be finished. The field has the same meaning in Pluri-Bot's release records. A later release never takes a superseded release as its baseline or its interop predecessor, even if that release passed its readback and its live check. The baseline check of `tools/Verify-Candidate.ps1` therefore skips a superseded release before it looks at that release's results, because a missing result stops the check today.

The tools keep reading the records of v1-1 and v3-1 as schema 1, and nobody rewrites those records, with one exception. If one of these two releases should no longer be used, the author adds `superseded` to its record. The tools accept that field in a schema 1 record, and they read a record without it as not superseded. In a new record, the author writes every field except `commit` and the outcomes other than `review`, which the workflow fills in. The change that builds the workflow also updates `records/releases/README.md`, which describes the record to its author.

## GitHub settings

A setup tool creates these settings. It changes nothing unless the user runs it with `-Apply`.

- **The environment `release`** names the user as its only required reviewer, accepts only branches named `r/v*` and lets no administrator bypass the approval. It holds the private half of the deploy key.
- **A deploy key** that may push. No other deploy key with write access may exist, because GitHub cannot tell deploy keys apart in a tag rule.
- **Two tag rules** for tags named `v*`. The first lets only a deploy key create such a tag. The second lets nobody move or delete one.

The settings job checks these settings before the other jobs start, and the release job checks them again before the tag, because GitHub creates a missing environment without any approval. GitHub does not show the workflow which deploy keys exist or which accounts a tag rule exempts, so the setup tool checks those two.

The tag rules also cover `v1-1` and `v3-1`. The quick win "Expunge machine-local material from the Git history" may need to move those tags. If it does, the user either finishes that work before applying the settings or turns off the second rule while doing it.

## When a run fails

- **Before the tag exists**, nothing has been released. The user reruns the failed jobs when the cause lies outside the candidate. Otherwise, the author fixes the candidate, gets the fix reviewed and pushes the same branch again. The fixed candidate keeps its version if the version still describes it. A fix that changes the mission needs a new `mission_version` when an earlier release has published the current one, as with a candidate that changed only the engine. The branch then gets a new name too. If the tests fail before the user has approved, the run stays open, and GitHub only reruns jobs of a run that has ended. The user therefore rejects the approval before rerunning the failed jobs. Neither DLSS5-Bot nor Pluri-Bot has tried this yet.
- **When GitHub refuses the push of the tag because `main` has moved since the test job checked it**, the tag does not exist yet. A rerun of only the failed jobs refuses again, because it keeps the result of the earlier check. If the candidate already contains the new `main`, the user reruns all jobs. If it does not, the author brings the candidate up to date with `main`, gets the change reviewed and pushes the branch again.
- **After the tag exists**, the user reruns the failed jobs, and GitHub asks for the approval again. Each step recognizes what an earlier attempt finished and goes on from there. A rerun never publishes other bytes than those in the record.
- **Before the author fills in `superseded` for any version**, published or not, the user cancels a run of that version that has not ended and waits until it has ended. Otherwise, the run could still publish the version. It could also record a result and move `main`, and GitHub would then refuse the tag of the next candidate.
- **When a tagged release was never published and cannot or should not be finished**, the author gives its version up, because nobody can move or delete the tag. Once no run of that version is active, the author checks on GitHub whether the release is published, because a run can publish while GitHub is cancelling it. In either case, the author fills in `superseded` in the release record and pushes the record to `main`. No newer release can get its tag until this release is finished or superseded. If the release is not published, the author also deletes the draft if there is one. A published release stays in place. If someone reruns a job of a superseded version that was never published, the job stops before it creates a draft or publishes. The change is released under a new version. If neither the engine nor the mission changed, the author raises `mission_version`.
- **When the package of a published release has to change**, the change needs a new version, and the author fills in `superseded` in the record of the published release and pushes the record to `main`. This also applies when the release passed every check and a defect is found later. A game copy may already have installed the release, and the engine updates a copy only to a higher version. The engine also refuses a version that it has already recorded with another SHA-256.
- **When a published release is not finished and a rerun cannot supply the missing result of its readback or its live check**, the author fills in `superseded` in its record and pushes the record to `main`. The missing outcome stays missing. This applies when GitHub no longer allows a rerun, and also when every rerun must fail in the same way because the fault lies in the tagged commit. The author does not have to wait until GitHub stops allowing reruns. The next release then takes an earlier release as its baseline. It does not name this release in `failed_predecessors`, because that field lists only releases with a failed readback or live check. A release with such a failure is still listed there when it is superseded. If `superseded` of the release that lacks a result stayed empty, no newer release could get its tag, because this release would be neither finished nor superseded.

## What is removed

- `.github/workflows/publish.yml`, and the trigger of `.github/workflows/release.yml` on a pushed tag. The deploy key's push of the tag must not start a second run. Step 4 of the release job says what this requires for the candidate branch, which the same push updates.
- The local dispatch and readback of `tools/Publish-Release.ps1`. The readback moves into the workflow.
- The check of the author's canonical slot in `tools/Verify-Candidate.ps1`.
- The steps of the release procedure in `AGENTS.md` that the workflow takes over. The new procedure also describes recovery and the GitHub settings.

The readback's anonymous read of the latest release goes to the run's log and its artifact, and no longer to a file on the author's machine. The backlog entry "Lag of the latest release after publication" names that file as its evidence, so the change that builds the workflow also updates the entry. The live check table above answers the question about a rerun in that entry, so only the question whether a lag happens is left.

## Added choices

This spec added these points to the agreed direction. The user accepted them on 2026-12-26, except where a point gives another date:

1. The live check tries again when GitHub still names the previous release. This settles a question that the backlog had left waiting for evidence.
2. A `not-run` result carries over to the next release until the probe has run.
3. The merge probe, `tools/Probe-MissionMerge.ps1`, follows the same rule as the other two. Today a release that changes the merge prompt or the merge flow requires a passing merge probe, which also needs an agent with usage left. No tool checks this requirement today. The user decided on 2026-12-26 that the full checks must find out themselves when the merge probe is needed, and must refuse a record that lacks its result.
4. The baseline suite no longer runs locally before the review. An unexpected baseline failure then shows only in the workflow, and fixing it means another review.
5. The user can approve the release before the tests have passed. Pluri-Bot has since made the same change to its own workflow. The user then does not see the test results before approving, but can still cancel the run until it publishes.
6. The settings check has a job of its own that runs first, as in Pluri-Bot. Pluri-Bot found the gap that this job closes in a review of its own workflow and told DLSS5-Bot about it.
7. A rerun may replace a failed readback or live check with a passing one, until a newer release has its tag.
8. The publication checks also run right before the tag, so that a problem that they find does not use up the version.
9. A release gets its tag only when every earlier tagged release is finished or superseded.
10. The field `superseded` has the same meaning as in Pluri-Bot, so it also covers a published release. The author fills it in instead of recording a missing result as `fail`, and may add it to the records of v1-1 and v3-1. The user decided this on 2026-12-27, after Pluri-Bot had described its rules in the note `2026-12-26-pluri-bot-given-up-versions.md`.

## What the trial showed

A temporary branch ran the checks for v3-1 on a hosted runner on 2026-12-26, beside a job that used an environment with an approval but without any key. The branch and the environment were deleted afterwards. [The run](https://github.com/astenlund/DLSS5-Bot/actions/runs/51939465700) stays on GitHub.

| Step on the hosted runner | Time | Result |
| --- | --- | --- |
| Build of the package | 14 s | The same bytes as the published v3-1 |
| `tools/Verify-Candidate.ps1` | 12 s | Failed only the check of the canonical slot, which this design removes |
| `tools/Test-BaselineSuite.ps1` | 64 s | 32 of 33 cases passed |
| Candidate suite, on v3-1 | 7 min 8 s | 49 of 50 cases passed |
| Baseline suite, also on v3-1 | 7 min 10 s | 49 of 50 cases passed |
| Interop suite, which updates v1-1 to v3-1 | 48 s | All 3 cases passed |

The trial used v3-1 both as the candidate and as the baseline. The baseline suite therefore shows how long that suite takes, but it did not compare v3-1 with its real baseline, v1-1.

- **One job has enough time.** The whole test job took 17 minutes, so nothing needs to be split.
- **Only one suite case depends on the author's machine.** It is "current project knowledge parses", which this design removes from the suite. The failure in `tools/Test-BaselineSuite.ps1` had another cause. One of its cases failed whenever another script or command called the file, on any machine, and that is now fixed.
- **The user can approve while the tests run.** The approved job started during the candidate suite, waited, and went on ten seconds after the test job had ended.
- **A rerun of only the approved job finds the earlier test result.** GitHub asked for the approval again and listed the test job in the new attempt with its earlier result and times. GitHub's documentation does not promise this, so the release job must stop if the result is missing.
- **An approval does not need a deployment record.** The job set `deployment: false` on its environment. GitHub still asked for the approval, and it created no deployment record. The environment held no key, so the trial does not show how this setting affects one.

## Acceptance

- The suite covers every new or changed tool against a stub `gh` and a local Git remote. The cases include a branch name that does not match the versions, a test job that failed, was cancelled or cannot be read, a `main` or a branch that moves before the push, a rebuild with other hashes, an earlier tagged release that is unfinished, finished or superseded, a rerun after each step that follows the tag, a rerun of a superseded version before and after its publication, a record on `main` that cannot be read before the publication, a superseded release that is named as the baseline or the interop predecessor, each row of the live check table, a readback that GitHub does not answer, a rerun after each recorded result of the readback and the live check before and after a newer release has its tag, each probe result, and a changed merge function without an entry for the merge probe.
- `tools/Install-Canonical.ps1` refuses a slot that holds another release.
- The records of v1-1 and v3-1 still read correctly, both as they are and with `superseded` added.
- The first real release goes through the workflow and ends with a passing `live_check` on `main`. Only that release can show that GitHub accepts the approval, the deploy key and the tag rules, so the author follows it closely.
- After that release, game launches on the author's machine install it into the canonical slot without any other step.
