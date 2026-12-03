# Release records

Each DLSS5-Bot release of the new line has one record here, `<tag>.json`, named by its tag (`v<engine>-<mission>`). The release tools read their per-release values from it, so a release changes data rather than script copies. The record is public, so it holds only the release's tag, commit, pair, hashes and the pass or fail outcome of each check; the machine-generated outputs (suite outputs, baseline and candidate results, readback files, live check output) stay on the author's machine in the LocalAppData `release-records\<tag>\` folder. `tools/Release-Common.ps1` reads and checks a record and refuses one that does not have the shape below.

The author writes the record before verifying the candidate, and records `review` as `pass` after a clean review, because `tools/Invoke-PostReviewChecks.ps1` refuses to run without it. The author commits the record before tagging, in the commit the tag will mark, with every field but `commit` and `outcomes` final: the release workflow refuses unless the package it builds from that commit has the SHA-256 the record names. After the release, a later commit fills in `commit` and the outcomes that the record does not yet hold, and the next release's record is derived from this one.

| Field | Content |
| --- | --- |
| `schema` | `1` |
| `tag` | The release tag, `v<engine>-<mission>`. |
| `engine_version`, `mission_version` | The pair the tag names, which the package embeds. |
| `pluri_bot_tag` | The tag of the Pluri-Bot release whose engine the package carries, `v<engine>`, which `engine/pin.json` names. |
| `package_sha256`, `engine_sha256`, `mission_sha256` | The reviewed candidate: the package's SHA-256, its engine hash and its mission hash. |
| `baseline` | The previous release's bytes the baseline suite runs against: `{"source": "fixture", "path": "tests/fixtures/DLSS5-ADDER.v67.cmd", "sha256": ...}` for the first release of the new line and for a successor to releases that all failed their readback or live check, otherwise `{"source": "release", "tag": ..., "sha256": ...}`, the latest release that passed both, whose bytes come from its release asset or the reassembly of its tagged commit and must match that SHA-256. |
| `interop_predecessor` | The release whose updater the interop suite runs against the candidate: `null` when the baseline is the fixture, since no legacy copy updates to the new line, otherwise the same release as the baseline. |
| `failed_predecessors` | Each earlier release that failed its readback or its live check, `{"tag": ..., "sha256": ..., "failed": "readback" or "live-check"}`, so the record names a failed predecessor as such. |
| `last_published` | The latest published release before this one, `{"tag": ..., "sha256": ...}`, or `null` before the first: the guard of the publication, which reads the release listing. |
| `canonical_before` | The bytes this machine's canonical slot (`%LOCALAPPDATA%\Pluri-Bot\DLSS5-Bot.cmd`) last held verified, `{"tag": ..., "sha256": ...}`, or `null` while the slot is empty: the guard of the install. After a release superseded for its readback, it differs from `last_published`. |
| `changed_cases` | The names of the suite cases this release added or changed, the only cases that may fail against the baseline. |
| `prompt_changes` | A change to a mission file uses `{"where": ..., "file": ..., "start": ..., "end": ...}`. The writer cuts the text between the anchors from both versions of the file. A change to text the engine generates uses `{"where": ..., "before": ..., "after": ...}` with the exact text from both rendered prompts. Include enough surrounding text for `after` to occur only once in each candidate prompt that contains it. |
| `commit` | The commit the tag marks, filled in after the release, or `null`. |
| `outcomes` | Each check's outcome, `pass` or `fail`, as the release reaches it: `verify`, `review`, `post_review_checks`, `workflow` (the workflow built the recorded SHA-256 from the tagged commit, which also shows the assembly deterministic), `publication`, `readback`, `install` and `live_check`. Leave `live_check` unset while the live check asks for a rerun. |
