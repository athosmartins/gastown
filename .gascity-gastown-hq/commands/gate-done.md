---
description: Signal work ready for quality gate (writes durable marker; launchd guard picks it up within ~2 min)
argument-hint: ""
allowed-tools: Bash(git status:*), Bash(git push:*), Bash(git rev-parse:*), Bash(git fetch:*), Bash(git log:*), Bash(git diff:*), Bash(git config:*), Bash(bd create:*), Bash(bd label:*), Bash(bd list:*), Bash(bd show:*), Bash(gc rig list:*), Bash(bash:*), Bash(python3:*)
---

# Gate Done — Signal Work Ready for Quality Gate

## Contents

• What This Does · Pre-flight Checks
• Pre-flight Self-Audit: THE THIRD STATE (mandatory — before you push)
• Pre-flight Check: NEW READS NEED A FAILURE TEST (mechanical — before you push)
• Submit: steps 1-4 in one script · Common Issues

Signal that your work is complete and ready to pass through the quality gate.
This command writes a DURABLE ready-for-gate marker that the launchd guard will
pick up within ~2 minutes.

Arguments: $ARGUMENTS

Why each rule exists, how its refusal reads and the longer fixes:
`$GC_CITY_PATH/docs/runbooks/gate-done-regras.md`. Read it when a marker is refused.

## What This Does

1. A mandatory self-audit of your OWN diff for the "third state" defect class
   (below), the class reviewers reject most often.
2. Pushes your branch and checks that origin holds exactly your HEAD.
3. Resolves the story bead and the rig, then writes a durable marker bead in the
   CITY database and re-reads it, self-healing a missing `gate-status:ready` (ga-ehbw5).
4. You are DONE: the guard sweeps every ~2 min, claims the marker and runs the
   hard checks, then the dispatcher spawns the reviewers. You are mailed when the
   gate passes or fails.

You do NOT spawn reviewers. You do NOT merge your own work. (The pre-gate
self-review, step 2b, is CLOSED since 2026-10-03: nothing to run.)

## Pre-flight Checks

```bash
git status                              # Must be clean
git log --oneline origin/main..HEAD     # Must have at least 1 commit
```

If uncommitted changes exist, commit them first. Then:

- **Cite YOUR OWN bead id** in at least one commit unique to your branch
  (ga-pj5va). For a slice of an epic, citing the parent is fine, citing only the
  parent gets the marker refused (`branch-content-coherence`). Fix:
  `git commit --allow-empty -m "chore(<your-bead-id>): registra o vinculo"`, push, resubmit.
- **A test you add or change must FAIL on the code before your fix** (a
  `*.selftest.sh`, `test_*.py`, `*_test.py`, `*.test.*` or `*.spec.*`; ga-rstae,
  ga-kisvqp). For half the submissions (arm B, a hash of the bead id) every such
  file is re-run on the base commit, and the marker is refused when ALL of them
  still pass there. Write tests that do not depend on order, the clock or the
  network and you will never notice. A test-only slice that hardens a pytest test
  passes on base by construction: bring a `Gate-Mutant:` line in a commit
  message (ga-xz8lshy; format in the runbook).
- **Size caps (ga-mzyghi, E11):** over 1000 changed lines in total (generated
  files, vendor, lockfiles and changelog fragments excluded) or over 800 lines of
  production code is refused, with no reviewer spawned. Slice the bead VERTICALLY
  (one visible, testable behavior end to end, with its minimum test; never a
  slice that is only schema, only API or only infra) and create each slice as a
  child of the SAME type as its parent: `bd create "<slice>" --parent <bead> -t "$PARENT_TYPE"`
  (a feature's slice is a feature; without `-t` it is born a task and loses its
  turn in the gate order). A large mechanical diff (rename, migration) gets the
  label `gate:size-exempt` plus a comment that STARTS with `gate:size-exempt:` and
  the reason.
- **Prompt, template fragment, `city.toml`, or a new/renamed skill or command
  (ga-gqtg1fs):** run `bash .gascity-gastown-hq/packs/town-deltas/assets/pool-prompt-skill-mention.selftest.sh`
  first (under a second). A slash glued to a real skill or command name in a boot
  prompt makes a pool worker run that skill with no bead (ga-7nxfa1).
- **The guard runs six hard checks about 2 minutes after you submit** (ga-vywjzsp)
  and refuses the marker (`gate-status:error`) when one finds something in YOUR
  diff. Run 2c and 2d yourself first, they take seconds:

  | check | when | command |
  |---|---|---|
  | 2b template parse | prompt, fragment or `pack.toml` changed | `gc lint` |
  | 2c doc rules | any `.md` touched (linted in FULL) | `python3 .gascity-gastown-hq/scripts/doc-rules-lint.py --check --diff "$(git merge-base HEAD origin/main)...HEAD"`; `--fix-contents <file>` writes the Contents |
  | 2d E12 coverage | prompt, town-deltas fragment or `city.toml` touched | `bash .gascity-gastown-hq/packs/town-deltas/assets/e12-crew-doctrine.sh check`, then `coverage`; `write` fixes stale text |
  | 2e new reads need a failure test | always | next section |
  | 2f test lock of a bug bead | bug beads | below |
  | 2g python test that cannot fail on a defect (in trial) | new python test | `python3 .gascity-gastown-hq/packs/town-deltas/assets/test-misses-bug-check.py --repo . --base origin/main --head HEAD --bead <bead> --no-record` |

  A finding that is red on the base too is recorded, not refused (only that one;
  a second one your diff adds is refused). A check that could not run is recorded
  as unmeasured, never as a pass. The Mayor can switch the step off or to
  observe-only (`.gc/gate-hardchecks.off` / `.gc/gate-hardchecks.observe`).
- **BUG beads: lock the test that reproduces the bug BEFORE you fix it**
  (ga-89ix4m4, `docs/runbooks/repro-lock.md`). Write the test, watch it fail for
  the right reason, then `python3 "$GC_CITY_PATH/scripts/repro-lock.py" lock <bead> --cmd '<the test command>' <test files>`.
  That makes the lock the FIRST commit of the branch; from then on the pool hook
  refuses edits to those files and 2f refuses a submission where one changed.
  Fix the CODE; extra cases go in ANOTHER test file. A real defect in the test:
  `bd comment` the reason, then an empty commit with the `Repro-Lock-Release:` and
  `Repro-Lock-Release-Reason:` trailers (runbook), BEFORE editing it.

## Pre-flight Self-Audit: THE THIRD STATE (mandatory — before you push)

Six gate rejections in one day were the same defect class: a missing, empty or
unknown read collapsed into the same value as a present one (label
`root-class:error-vs-empty`, a mandatory dimension in every reviewer's prompt).
Reviewers catch it only AFTER a review cycle burns, and you learn the example
they cited, not the class. Sweep it yourself, now.

**Scope: your ENTIRE diff since origin/main**, not just the latest commit. On a
resubmission after a FAIL, re-sweep everything.

```bash
# read the FULL diff, not `--stat` and not a mental summary (ga-ogvyk)
git diff origin/main...HEAD
```

**The ruler, for every data read in that diff:** *"If this code COULDN'T know,
what would it do?"* If the answer is **"the same thing it does when it knows,"**
that is the bug. Reality has three answers (yes / no / I DON'T KNOW) and code with
two collapses "don't know" into a verdict, silently.

Hunt every `.get()`, possibly-sparse dict/array/column, JSON key that might be
absent, query that might return empty, and command whose stdout might be an error
envelope. For each one:

1. Does "not found" produce the SAME value as "found, and it's worth X"? If yes,
   fix it now.
2. What is the default when the read fails? It MUST be the INERT state (don't
   act, write or contact), mandatory on a destructive path. Fail-open is often
   right; SILENT fail-open is not: make it visible and counted ("N unverified").
3. Does every comment and log line describe what the code beside it ACTUALLY
   does? A comment that misdescribes correct code is a non-blocking finding since
   2026-10-07; a LOG that reports success or "nothing to do" when the operation
   failed is still a rejection.

This is a judgment sweep, not a lint. You record a one-line result of it in the
submit step, so the sweep leaves a trail.

## Pre-flight Check: NEW READS NEED A FAILURE TEST (mechanical — before you push)

Prose did not move first-attempt approval (59% with the E12 doctrine, 62%
without), so this one is mechanical. `third-state-reads-check.py` reads the ADDED
lines of your diff, finds the new reads it recognises (open/read, json,
subprocess, sqlite SELECTs, http; a dict `.get()` is not one) and asks whether a
test in the same diff INJECTS that failure: file unreadable or missing, JSON
corrupt, command exits non-zero, db locked or missing, URL down. A read with no
such test is listed as `file:line`. Files it has no rules for are named in a
`NOT analysed` note: read it, it is not a pass.

```bash
# <bead-id> = the bead you are building (the id in your branch name). --no-record: the guard records the arm.
python3 "$GC_CITY_PATH/packs/town-deltas/assets/third-state-reads-check.py" --repo . --base origin/main --head HEAD --bead "<bead-id>" --no-record
echo "third-state-reads-check exit: $?"
```

- **exit 0**: carry on. "not switched on", `warn` and the holdout arm also exit 0
  but print the list: read it anyway.
- **exit 1**: STOP, do not push. For each listed `file:line`, add to a test that
  names that file a case where the read FAILS, and assert the code lands in the
  INERT state (rule 2 above). A read that cannot fail (a packaged constant) is
  waived on its line with `third-state-waiver: <why, 10+ chars>`; waivers are listed
  and reviewers see them.
- **exit 2**: it could not tell (bad diff or base, invalid
  `.gc/third-state-reads.conf`, no bead id). Not ok, not skippable: fix what the
  reason names and re-run. If the script is not in the city snapshot yet, say so
  in the submit summary.

Only the Mayor switches the check off (`THIRD_STATE_READS_CHECK=off` or the flag
file `$GC_CITY_PATH/.gc/third-state-reads-check.off`).

## Submit: steps 1-4 in one script

Set `SELF_AUDIT_SUMMARY` to a one-line result of the self-audit, for example
`"swept full diff, no absent-data reads found"` or `"found+fixed 1 instance: <what and where>"`.
Unset, the marker records it as unaudited: visible, not quiet. Keep it short and
literal (a long, descriptive summary can trip the dangerous-command guard).

Run the script as ONE call from inside your worktree (shell variables do not
persist across tool calls; `GC_CITY_PATH` comes from the session, run `gc prime` if unset):

```bash
SELF_AUDIT_SUMMARY="<one line>" bash "$GC_CITY_PATH/scripts/gate-done.sh"
```

What it does, in order (the code and its incident notes are in the script):

1. **Push**, fail-closed: refuses `main`/`master`, checks the push exit code, then
   that origin holds exactly your HEAD (`Push verified: <branch> present on origin at <sha>`).
   With the mini's disk low, first run `bash "$GC_CITY_PATH/scripts/heavy-guard.sh" --check --what pre-push --wait-secs 600 || exit $?`,
   then the script. The push inside it is a fixed `git push origin HEAD`, outside the guard's stop-watch and lock (no rc 78/79),
   and wrapping the whole script is refused below 6144 MB (ga-pwd2h6, runbook).
2. **Gather context:** the story bead from the branch name (`<prefix>/<bead-id>-<desc>`,
   or `crew/<name>/<bead-id>[-desc]`; else your `story:in-flight` bead), validated
   against the stores; base commit from a fresh fetch of origin/main (refuses an
   empty diff); the rig; and `Bead rig`, the store that owns the bead.
   Check the printed Branch / Bead / Rig lines. `Cannot resolve owning story bead`:
   rename the branch to `<prefix>/<bead-id>-<desc>`.
3. **Marker:** `ready-for-gate: <branch>` in the city DB (NEVER `--ephemeral`: the
   dispatcher cannot see ephemeral beads), `gate:queued` on the source bead,
   `gate.submitted_by` frozen at submission, and the sling bead you were assigned auto-closed.
4. **Report:** prints `Marker created: <id>` and the branch, bead and city DB.

You are done. The guard and the dispatcher handle the rest.

## Common Issues

| Message | Fix |
|---|---|
| `bd create failed` | `gc dolt status`: is the Dolt server up? |
| `GC_CITY_PATH not set` | `gc prime`, or check the session environment |
| `No commits ahead of main` / `working tree not clean` | commit your work first |
| `Cannot resolve owning story bead` | name the branch `<prefix>/<bead-id>-<desc>` (e.g. `fix/ga-dx5-my-fix`) or assign yourself a `story:in-flight` bead; the script aborts rather than write `bead_id=unknown` |
| marker refused: `branch-content-coherence (ga-pj5va)` | no commit cites your own bead: see "Cite YOUR OWN bead id" above |
| marker refused: `diff-size cap (E11)` | `gate:needs-fix` + `VERDICT: FAIL`: slice as above, one branch and one `/gate-done` per slice |
| marker refused: `base-commit-test-check (ga-rstae, arm B)` | your tests pass on base, so they prove nothing: make them fail without your fix, `git push origin HEAD`, rerun |
| found a third-state bug in the self-audit | fix, commit, push, rerun the whole sequence: the audit doing its job |
| Step blocked by `DANGEROUS COMMAND BLOCKED` | shorten `SELF_AUDIT_SUMMARY` to one short literal line (the `bd create` is inside the script and takes no body file) |
| waiting more than 5 min | `launchctl list \| grep quality-gate-guard`; if absent `launchctl load ~/Library/LaunchAgents/com.gascity.quality-gate-guard.plist`; log: `tail -50 $GC_CITY_PATH/.gc/logs/quality-gate-guard.log` |

The marker is fixable and re-submittable: nothing is lost on a refusal. Full
refusal texts: `$GC_CITY_PATH/docs/runbooks/gate-done-regras.md`.
