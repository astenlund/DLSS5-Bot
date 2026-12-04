---
status: exploring
---

# Lag of the latest release after publication

Nobody has confirmed whether GitHub's latest-release answer can still name the previous release for a while right after a publication. If it can, step 9 of the release procedure in `AGENTS.md` could stop a good release: `tools/Invoke-LiveCheck.ps1` treats an exit code of 1 with an `other-release` outcome as a stop, and the successor's release record would then name the good release in `failed_predecessors`. The retired bug "A publication retry can overwrite a passing readback record or lose the record of the publish run" (see `BUGS_HISTORY.md`) raised the question and proposed a conditional rerun of the live check, which was not built because the lag is unconfirmed. Since that fix, `tools/Publish-Draft.ps1` reads the latest release again for a short time after publishing (6 reads 10 seconds apart by default), and `tools/Publish-Release.ps1` checks the latest release in its readback before the install and the live check run, so a short lag would show there first. Open questions: whether a lag happens at all, and how long it lasts, which the next releases' publish runs and readbacks can show; and, if it happens, whether the live check should ask for a rerun on an `other-release` report that names the release the record gives in `last_published`, rather than stop. Tracked by the triage of 2026-12-04.
