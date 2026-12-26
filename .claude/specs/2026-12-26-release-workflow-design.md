# Release workflow design

This spec describes a GitHub Actions workflow that tests, tags, publishes and checks a DLSS5-Bot release. It is the design for the feature "Release suite in CI" in `.nightshift/FEATURES.md`. The workflow replaces most of the release procedure in `AGENTS.md` that the author runs by hand today.

The user agreed to the direction and to the choices that this spec adds on 2026-12-26. The section "Added choices" lists those choices. This design is modeled on Pluri-Bot's release workflow. The build was to wait until Pluri-Bot had published engine v4 through that workflow, which happened on 2026-12-26 with a passing readback.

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

A push to a branch named `r/v<engine>-<mission>` starts the workflow. It has a test job and a release job, and both run on GitHub-hosted Windows runners. The release job runs on a machine of its own, so its Pluri-Bot store is empty.

### Test job

The test job has no access to the deploy key and cannot write to the repository. It stops at the first step that fails, and it takes the cheap checks first so that a candidate that cannot be released fails early.

1. Check that the approval and the tag rules are in force on GitHub.
2. Check the candidate. The branch name must match the versions in `engine/pin.json` and `mission-dlss5/PROJECT.json`. The branch must still name the commit under test, and that commit must contain all of `main`. The tag must not exist yet. The release record for the tag must exist, and it must hold a passing review.
3. Build the package from the pinned engine. Its hashes must equal those in the release record.
4. Run the publication checks of `tools/Test-Publication.ps1`.
5. Run `tools/Verify-Candidate.ps1` and `tools/Test-BaselineSuite.ps1`.
6. Run the full checks of `tools/Invoke-PostReviewChecks.ps1` with `-Full`: the candidate suite, the interop suite, the launch evidence and the baseline suite with its comparison.

The job keeps the output of the checks as an artifact, also when a check fails.

### Release job

The release job starts only after the user's approval, because it uses the environment `release`. Only this job can read the deploy key. The job does not depend on the test job in the workflow file, because GitHub would then ask for the approval only after the tests. It waits for the test job itself.

1. Check the approval and the tag rules again.
2. Wait for the test job of the same run. Go on only when GitHub reports that it succeeded. If the test job failed or was cancelled, if GitHub gives no clear answer, or if the wait runs out of time, the job stops before anything is tagged.
3. Build the package again. Its hashes must equal those in the release record. A tag can never be moved, so this check has to come before the tag.
4. Commit the outcomes `verify` and `post_review_checks` to the release record, on top of the tested commit. Push that commit to `main`, as the tag and to the candidate branch in one atomic push. GitHub refuses the whole push if `main` or the branch has moved since the test job checked it.
5. Build the package from the tagged commit, run the publication checks again and create the draft release.
6. Check the draft's own files, publish the draft and read the published files back.
7. Install the published package as the canonical copy in the runner's empty store, and run the live check.
8. Commit the outcomes to the release record on `main`. This step runs whenever the tag exists, also when an earlier step failed.
9. Delete the candidate branch, if every step passed and the branch still names the tagged commit.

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

A pending check fails the job and leaves `live_check` unset. The user can then rerun the failed job. A failed live check stops the release as it does today: the release stays published, and a later release supersedes it.

## Installation on real machines

No step installs a release on the author's machine any more. The engine already does this: a launch of a game copy fetches, verifies and stages the latest release, and a later launch installs it into the canonical slot and into that game copy.

`tools/Install-Canonical.ps1` remains for the runner. It installs only into an empty slot or a slot that already holds the same release, and it refuses every other slot. It can therefore never replace the canonical copy on a machine that is in use.

## Probe results

The account check probe and the approval mode probe matter only when a release changes the functions that start a host. When it does, the release record holds an entry for each probe and each host that the probe covers. An entry names the SHA-256 of the package and one of these results:

- **`pass`**: the probe ran and passed.
- **`fail`**: the probe ran and failed. A failure blocks the release, because it shows that the package may not start that host correctly (user decision, 2026-12-26).
- **`not-run`**: the probe could not run, for example because the host's account had no usage left. The entry gives a reason from a fixed list, so that the public record never describes the author's machine. This result does not block the release (user decision, 2026-12-26).

Each host is judged separately. If Codex has no usage left, the Claude results still count, and only Codex is recorded as `not-run`.

The full checks refuse a record that lacks a needed entry or names another package. A forgotten probe therefore cannot pass as one that could not run. A tool writes the entries from the local probe records, so nobody copies a verdict by hand. The probe records themselves stay on the author's machine.

**A `not-run` result carries over to the next release.** The launch function comparison only looks at what changed since the baseline. Without this rule, the next release would show no change and the host would never be probed. When the baseline's record holds a `not-run` entry, the next release therefore needs an entry for the same probe and host, even if its launch functions did not change. That entry may again be `not-run`.

## The release record

New records use schema 2. It differs from schema 1 in three ways:

- `canonical_before` is gone, because nothing installs over an existing canonical copy.
- The outcome `install` is gone, because the installation is now a part of the live check.
- The probe entries are new.

The tools keep reading the records of v1-1 and v3-1 as schema 1, and nobody rewrites those records. The author writes every field except `commit` and the outcomes other than `review`, which the workflow fills in.

## GitHub settings

A setup tool creates these settings. It changes nothing unless the user runs it with `-Apply`.

- **The environment `release`** names the user as its only required reviewer, accepts only branches named `r/v*` and lets no administrator bypass the approval. It holds the private half of the deploy key.
- **A deploy key** that may push. No other deploy key with write access may exist, because GitHub cannot tell deploy keys apart in a tag rule.
- **Two tag rules** for tags named `v*`. The first lets only a deploy key create such a tag. The second lets nobody move or delete one.

Both jobs check these settings first, because GitHub creates a missing environment without any approval. GitHub does not show the workflow which deploy keys exist or which accounts a tag rule exempts, so the setup tool checks those two.

The tag rules also cover `v1-1` and `v3-1`. The quick win "Expunge machine-local material from the Git history" may need to move those tags. If it does, the user either finishes that work before applying the settings or turns off the second rule while doing it.

## When a run fails

- **Before the tag exists**, nothing has been released. The user reruns the failed jobs when the cause lies outside the candidate. Otherwise, the author fixes the candidate, gets the fix reviewed and pushes the branch again.
- **After the tag exists**, the user reruns the failed jobs, and GitHub asks for the approval again. Each step recognizes what an earlier attempt finished and goes on from there. A rerun never publishes other bytes than those in the record.
- **When a tagged release was never published and can no longer be finished**, its version is given up, because nobody can move or delete the tag. The change is released under a new version. If neither the engine nor the mission changed, the author raises `mission_version`.
- **When the live check is still pending and GitHub no longer allows a rerun**, the author records `live_check` as `fail`. The next release then names this one in `failed_predecessors` and takes an earlier release as its baseline. Without a recorded outcome, no later release could choose a baseline.

## What is removed

- `.github/workflows/publish.yml`, and the trigger of `.github/workflows/release.yml` on a pushed tag. The deploy key's push of the tag must not start a second run.
- The local dispatch and readback of `tools/Publish-Release.ps1`. The readback moves into the workflow.
- The check of the author's canonical slot in `tools/Verify-Candidate.ps1`.
- The steps of the release procedure in `AGENTS.md` that the workflow takes over. The new procedure also describes recovery and the GitHub settings.

The readback's anonymous read of the latest release goes to the run's log and its artifact, and no longer to a file on the author's machine. The backlog entry "Lag of the latest release after publication" names that file as its evidence, so the change that builds the workflow also updates the entry. The live check table above answers the question about a rerun in that entry, so only the question whether a lag happens is left.

## Added choices

This spec added these points to the agreed direction, and the user accepted them on 2026-12-26:

1. The live check tries again when GitHub still names the previous release. This settles a question that the backlog had left waiting for evidence.
2. A `not-run` result carries over to the next release until the probe has run.
3. The merge probe, `tools/Probe-MissionMerge.ps1`, follows the same rule as the other two. Today a release that changes the merge prompt or the merge flow requires a passing merge probe, which also needs an agent with usage left. No tool checks this requirement today, so under this rule the author would record the result in the same way.
4. The baseline suite no longer runs locally before the review. An unexpected baseline failure then shows only in the workflow, and fixing it means another review.
5. The user can approve the release before the tests have passed. This differs from Pluri-Bot, where GitHub asks for the approval only after the tests. The user then does not see the test results before approving, but can still cancel the run until it publishes.

## To measure before the build

A temporary test branch runs the candidate suite, the baseline suite and the interop suite on a hosted runner, beside a job that uses an environment with an approval but without any key. The user approves the push of this branch and the creation of the environment separately. The run answers three questions:

- **Does one job have enough time for all three suites?** If not, the test job is split by suite, and the release job waits for all the parts.
- **Does a case depend on the author's machine** in a way that a search of the tests does not show?
- **Does GitHub ask for the approval while the tests are still running, and can the approved job wait for them** within the time limit of a job? If not, the release job starts after the test job, as in Pluri-Bot, and the user approves after the tests.

## Acceptance

- The suite covers every new or changed tool against a stub `gh` and a local Git remote. The cases include a branch name that does not match the versions, a test job that failed, was cancelled or cannot be read, a `main` or a branch that moves before the push, a rebuild with other hashes, a rerun after each step that follows the tag, each row of the live check table and each probe result.
- `tools/Install-Canonical.ps1` refuses a slot that holds another release.
- The records of v1-1 and v3-1 still read correctly.
- The first real release goes through the workflow and ends with a passing `live_check` on `main`. Only that release can show that GitHub accepts the approval, the deploy key and the tag rules, so the author follows it closely.
- After that release, game launches on the author's machine install it into the canonical slot without any other step.
