# Lighter post-review gate

`Invoke-PostReviewChecks.ps1` always runs the full candidate suite, which takes over an hour, whatever the release changes. Replace it with a smaller set, so a release waits for the cases selected as reachable from its change plus a small rotating sample, and every case still runs regularly. Connected to [Release suite in CI](ci-release-suite.md), which would move the full pass off the author's machine instead.

## Settled design

- Scope: every release, engine changes included. The user accepts the risk of a regression in a case the release does not select (2026-11-20).
- The targeted set is the union of:
  - The cases in the release record's `changed_cases`.
  - Every case that `Invoke-BaselineSuite.ps1` would rerun from the previous release's `candidate-results.json` if it ignored the package hash. The candidate's package hash changes with every release, so comparing it would always select the whole suite. Apply the runner's rules for shared inputs, individual test files and cases marked `# live-input`. When those rules call for a full run, select the whole suite.
  - The cases or test files that the agent selects for changes to the engine or mission. Use the same judgment as for filtered runs during implementation, because the carry rules cannot tell which cases a particular engine or mission change affects. Record a one-line reason for each selection and have the code reviewer assess whether the selection covers the change.
  - A rotating sample of 10% of the suite's cases, rounded up, chosen from the cases nothing else selects in that release as those whose last run on candidate bytes is oldest; a case with no recorded run counts as stalest. The sample counts cases rather than minutes, so slow cases are not starved. When fewer than that many cases are left unselected, all of them run. Because the sample, counted over the whole suite, takes that many of the stalest unselected cases each release, and every record keeps each case's last run, carried cases included, a case runs at least once in every ten consecutive gated releases.
- Coverage: the candidate suite's coverage check (`Invoke-BaselineSuite.ps1 -RecordFrom ... -ValidateOnly`, which today refuses a filtered run and requires every declared case) applies to the merged result of the run and the carried cases.
- Keep the interop suite. Also keep the host launch evidence (the launch function comparison, or the candidate's own probe records when launch functions changed), the refresh through `Invoke-BaselineSuite.ps1` and the baseline comparison. The hello-world base test is not among these checks, because it moved to Pluri-Bot's release procedure, not because the lighter gate drops it.
- Full-run fallback: `-Full`, or no usable record (missing, unreadable, of other bytes than the previous candidate's, or with a failed case or a guard failure), keeps the full candidate suite.
- Record: `candidate-results.json` records, per case, whether it ran on this candidate's bytes or was carried, and when it last ran on candidate bytes, so the rotation can pick the stalest. A carried case keeps its earlier outcome and time.
- Next baseline: the next release's baseline may start from such a mixed record, carrying its carried cases as passing (user decision, 2026-11-20). `Read-StartRecord` reads the record that `-StartFrom` names and accepts a record of those exact bytes whose every case passed, ran or carried, and which has no guard failures, and `-RecordFrom`, or whatever replaces it for the targeted run, records the merged result rather than refusing a filtered run. A regression in a carried case therefore hides from the baseline as well as from the candidate suite until the rotation or a selection runs it, and the baseline's `NOTE` lines say how many of the cases it started from were carried.
- `AGENTS.md`: the Release procedure changes with it, at least in the Test before review step's description of where the baseline starts, in the Review step, which gains the assessment of the selection, and in the Full checks step.

## Open questions

- Where should the agent record its selection, and in what format? The options are a separate file or a field in the release record. Should the full checks stop if the selection is missing, or treat it as empty? How will the full checks verify that they run the selection the reviewer assessed? Today the script requires a passing `review` outcome and checks the package against `package_sha256` before it runs the suite.
- Can the first targeted release start from an earlier full-run `candidate-results.json`, or does it need a full run of its own? The earlier record has `ranAt` for every case but has no field that says whether a case ran or was carried.
- How the record identifies the bytes a carried case last ran on (a candidate hash per case, or only its time), and how the baseline comparison treats a case that was carried in the candidate record.
- How `Test-BaselineSuite.ps1` covers the mixed record, the rotation's choice and the full-run fallbacks.

Captured 2026-11-20 as a quick win. Graduated 2026-11-20 with the scope, set, record and next-baseline decisions above.
