# Bugs

Known bugs awaiting attention. Short entries live here; bugs that need more than a few lines of description graduate to a dedicated file under `.nightshift/bugs/<slug>.md`.

This file is **one of four repo-local indexes** agents consult on demand when relevant (alongside `QUICK_WINS.md`, `FEATURES.md`, `PATTERNS.md`). When a bug is fixed, append its entry to [`BUGS_HISTORY.md`](BUGS_HISTORY.md); do not keep a `## Fixed` section inline.

Readiness and graduation are not approval. Agree meaningful commitments through an investigated understanding readback or concise spec; preserve valid agreement through compatible corrections and compaction.

Backlog prose is one paragraph or one bullet per physical line, never hard-wrapped at a column: a search hit then shows the whole entry, the parsers anchor on whole lines, and an edit shows as one changed line instead of a reflowed block. `/nightshift:ready` reports a hard-wrapped file as a notice so it can receive a scoped repair before handover.

**Before adding an entry, look for a feature to fold it into.** If an active feature in `FEATURES.md` would remove or rewrite the lines the fix touches, so that the fix would not survive the feature in its current form, add the fix as one line under that feature record's `## Carried fixes` heading, beginning with the name of the slice whose work removes those lines when the feature is sliced, giving the observed failure, its location, what the replacement must do and a link to the evidence, and create no entry here. When the feature would remove only part of what the fix changes, and that part fails and can be verified on its own, carry that part the same way and add an entry here for the rest that names the part carried and links the feature's `## Carried fixes` heading, while the carried line links its evidence rather than that entry, so either can ship first; a fix whose parts cannot be separated stays whole. A feature that merely touches the same module does not qualify, and neither does an Exploring draft, which has not settled what it replaces. A repeat adds a date to that line, never a paragraph. A tenuous match, or a feature invented so there is somewhere to fold into, means an entry here as before. A defect that blocks runs now gets the smallest stopgap, noted on its carried line, without an entry of its own. `FEATURES.md` describes how carried fixes ship and what happens to them when a feature is retired.

## Requires lines

**Every open bug entry carries a `**Requires:**` line** declaring what must be in place before the fix can land. Comma-separated on one physical line, same shape as `FEATURES.md` (the parser joins a wrapped line, but the line discipline above forbids wrapping):

- A markdown link to a feature, quick win, or bug. The reference is a current blocker; under the walk-and-remove convention below, a satisfied dependency is edited out of the line at the moment it ships or is fixed.
- The literal word `none.` if the fix is unblocked. An empty label is a structural error; `none.` is the only empty form.

Bare text in `**Requires:**` is a structural error. An external primitive (driver release, vendor support, user decision) goes on a separate, optional `**External:**` line directly below it, same grammar; `none.`, an empty label, or a link in it is a structural error. Every structural error names its remedy.

A missing `Requires:` line is a structural error. `/nightshift:ready` parses these lines. History entries carry neither line.

**After adding a new entry (or a bug breakout file), run `/nightshift:ready`** from the repo root to confirm the new entry parses and its `**Requires:**` line resolves against the real grammar in `skills/ready/ready.js`. A malformed line (wrapped without the parser's join rule, a misplaced `none.`, a broken or ambiguous link target, or a missing line entirely) otherwise sits in the backlog until the next readiness pass surfaces it.

**When a bug is fixed**, move its entry to [`BUGS_HISTORY.md`](BUGS_HISTORY.md) with a brief note on the fix and the commit it landed in; drop its `Requires:` and `External:` lines in the move. If the bug had its own file, keep the file in place as a historical record of the diagnosis.

**Then walk every other `**Requires:**` line in `FEATURES.md` and `BUGS.md`** and remove references to the just-fixed bug: if it was the only item on the line, set the line to `**Requires:** none.`. Mirror of the `FEATURES.md` walk-and-remove convention; `/nightshift:ready` never has to consult `BUGS_HISTORY.md` to resolve dependencies.

## Open

### The full checks fail every release that changes host launch code, and the launch function comparison misses the account check's helpers

Priority: fix this before a release that changes how a host is launched is planned, because no such release can pass the full checks today. When the baseline is a release, `tools/Invoke-PostReviewChecks.ps1` always runs `tools/Compare-LaunchFunctions.ps1` and counts any difference in the listed functions as a failed full check, and no tool reads the records of fresh live host probes. A release that changes a host launch on purpose therefore fails the full checks even after the author reruns the probes and they pass. The Test before review step of the release procedure in `AGENTS.md` states this restriction but gives no path past it, and Pluri-Bot's backlog holds features that change launch code, such as the Mistral Vibe host, the AI host install offer and non-interactive mode. The comparison is also narrower than the carry rule that depends on it. The same step carries the account check and approval mode probe records forward when the comparison passes, but the comparison's list does not name `Invoke-PluriBotBoundedCapture`, which `Assert-PluriBotClaudeAccount` and `tools/Probe-AccountCheck.ps1` both use to run `claude auth status`, or `ConvertFrom-PluriBotJsonObject`, which the account check uses to read that output. An engine release that changes only those helpers therefore passes the comparison and carries forward a probe record of the old behavior; the list of twelve functions came unchanged from the legacy line. The fix gives a release that changes launch code a designed path, for example fresh probe records accepted in place of the comparison, and decides which helpers the comparison must cover for the carry rule to hold. Found by the code and documentation reviews of the Tooling and workflows phase of step 2, where the user settled the restriction as documented; the adjudication of 2026-12-03 tracked both findings as one entry with priority.

**Requires:** none.

### Prompt parity refuses a release that adds or removes a situational instruction file

Priority: fix this before a release that adds or removes an `INSTRUCTIONS.<name>.md` file is planned, because no such release can pass verification today. `tools/Write-PromptChanges.ps1` cuts each recorded file change from the baseline tag and from the working tree, so it throws when the baseline tag lacks the file, as for an added file, and when the working tree lacks it, as for a removed file. If the author leaves the file out of the recorded prompt changes instead, `tools/Compare-PromptParity.ps1` fails because the file "is rendered by only one release". `tools/Verify-Candidate.ps1` runs both tools, so it refuses such a candidate before review, and the author would have to change a tool to release it. The fix lets the release record describe an added or removed instruction file and lets the cutter and the parity comparison accept it. Found by the code review of the Tooling and workflows phase of step 2; the adjudication of 2026-12-03 tracked it with priority.

**Requires:** none.

## History

Fixed bugs are archived in [`BUGS_HISTORY.md`](BUGS_HISTORY.md), loaded on demand so the active list above stays scannable. When a bug is fixed, append its entry there rather than to this file, AND walk every other `**Requires:**` line in `FEATURES.md` / `BUGS.md`: remove the now-satisfied reference (if it was the only one, set the line to `**Requires:** none.`). The active `Requires:` lines describe what is *currently* blocking, so `/nightshift:ready` never has to consult the history file; the dependency graph settles as bugs are fixed.
