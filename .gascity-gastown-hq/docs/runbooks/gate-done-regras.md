# /gate-done — the full rules behind each pre-flight check

## Contents

• Cite your own bead id (ga-pj5va) · A test you add must fail on the base (ga-rstae, arm B)
• A test-only slice that hardens a pytest test (ga-xz8lshy) · Size cap (ga-mzyghi)
• Skill-token detector (ga-gqtg1fs) · The six hard checks of the guard (2b-2g)
• BUG beads: lock the repro test before the fix (ga-89ix4m4) · Third-state self-audit (full text)
• New reads need a failure test (full text) · Push with the mini's disk low (ga-pwd2h6)
• Notes on step 2 (context) and step 3 (marker) · Step 2b: pre-gate self-review (CLOSED)
• Common Issues (full text)

The short version lives in `commands/gate-done.md`, which every agent reads on each submission. This runbook holds the text that used to sit in it: why each check exists, how its refusal reads and how to fix it. The bash that /gate-done runs is `scripts/gate-done.sh` (steps 1-4, with its incident comments). Moved here unchanged by ga-h92i9z3.2; nothing was deleted, the earlier wording is also in `git log -p -- .gascity-gastown-hq/commands/gate-done.md`.

## Cite your own bead id (ga-pj5va)

**Your commit range must cite YOUR OWN bead id (ga-pj5va).** At least one
commit unique to your branch (vs origin/main) must mention your bead's id —
`git log --oneline origin/main..HEAD` should show it somewhere. This is
checked again, automatically, by the guard right after you submit (~2 min);
missing it there gets your marker refused with `gate-status:error` instead of
reviewed — see "branch-content-coherence" below for the fix. If your work is
a slice of a parent epic, citing the parent is fine and encouraged — just
ADD a commit citing your own bead too, don't cite only the parent's id.

## A test you add must fail on the base (ga-rstae, arm B)

**If you added or changed a test — a `*.selftest.sh`, a pytest file
(`test_*.py`, `*_test.py`) or a JS test (`*.test.*`, `*.spec.*`) — make sure it
actually FAILS against the code that existed before your fix (ga-rstae; pytest
and JS since ga-kisvqp).** This is just test-driven-development's own Iron Law
— a test that passes with or without your fix proves nothing — but it is now
also mechanically checked, for HALF of submissions, right after you push: an
A/B experiment (arm assignment is a deterministic hash of your bead id, not
something you control or predict) re-runs every new/changed test file against
the commit your branch is based on, with none of your own fix applied. If EVERY
one of them still passes there, the "arm B" half of the experiment refuses the
marker with `gate-status:error`; the comment the guard leaves on the marker
names the files and what to do. Arm A never sees this check; if you're in it,
this paragraph is inert for you. You cannot tell which arm you're in ahead of
time, and shouldn't try — writing a test that fails on base is simply correct
practice either way.

For pytest and JS the check is stricter about not blaming you for the
environment, because those tests import the code under test. They run inside a
sandbox (no network, writes only to a scratch dir) since they are being run
against pre-fix code. Your test files, their `conftest.py` and anything under
`tests/`, `tests-js/`, `test/`, `__tests__/` or `fixtures/` come along onto the
base; every OTHER file you
changed stays pre-fix, because that is the fix. Your branch is the control: a
test counts as "failing on base" only if it passes ALONE on your branch and
fails ALONE on base. A file is refused only when it is clean on your branch (no
failing test and no collection error there: a sibling that is red on your
branch but green on base is "could not measure", never left to the other tests
to decide) and every test that PASSES on your branch has also been run ALONE on
base and passed there too (a file with too many tests to do that is "could not
measure"). A test that is skipped on both sides is neither evidence nor counted,
so an env-gated `skipif` in the sandbox lets the remaining tests decide. A test
that only passes (or only fails) because of state another test left behind
never decides the outcome. Anything the check cannot measure (the rig has no
venv/node_modules, a timeout, a test that needs the network or the clock, a
symlink in the checkout that would send a write outside the scratch directory)
is recorded as "could not measure" and never refused. Write tests that do not
depend on order, wall-clock time or the network and you will never notice the
check exists.

## A test-only slice that hardens a pytest test (ga-xz8lshy)

**A test-only slice that HARDENS a pytest test (ga-xz8lshy).** Turning a vacuous
pytest test into a real one changes no production code, so the new test passes
on base by construction and arm B would refuse it. The honest exit is a mutant
you bring, in a commit-message line of your branch:
`Gate-Mutant: {"test":"<test path>","file":"<production .py>","old":"<exact text, once in that file>","new":"<broken text>"}`
(`jq -nc --arg test … --arg file … --arg old … --arg new … '$ARGS.named'` writes
it; one line, 400 characters per text, at most 3 per test). The guard applies it
to a copy of base and counts the file as `matou-mutantes` (never refused) when
your test is GREEN without it, RED with it (twice, and GREEN again with the file
put back) and base's own copy of the test stays GREEN with it. It exists only
for a pytest file you MODIFIED (a new file has no old form to compare) in a
branch whose every changed file is test-side (test files, `conftest.py`, anything
under `tests/`, `test/`, `tests-js/`, `__tests__/` or `fixtures/`): a diff that also
changes production code is what the check is for.
A mutant your test does not catch, that the old test catches too, that does not
apply (`old` not there exactly once) or that only breaks the import leaves the
file refused, and the refusal comment says, per file, what the guard made of its
declared mutants (`survived`, with the first defect found, if any); what the
guard could not measure is `nao-consegui-medir`, never a refusal.
`teste:endurece-mutantes` stays what it was: the lastro's list for `*.selftest.sh`.

## Size cap (ga-mzyghi)

**Keep the minimum test that proves the behavior (ga-mzyghi).** The size cap
counts tests and docs too: a submission over 1000 changed lines in total
(generated files, vendor, lockfiles and changelog fragments excluded) is
refused, as is one over 800 lines of production code. Guide: test lines <=
code lines. If you are over, slice the bead (never drop the test that proves
the behavior); a feature slice is born `-t feature`. Reviewers pass 81% of
submissions up to 200 lines and 36% of those over 800.

## Skill-token detector (ga-gqtg1fs)

**If your diff touches an agent prompt, a template fragment, `city.toml`, or adds or renames a skill or command (ga-gqtg1fs), run the skill-token detector first:** `bash .gascity-gastown-hq/packs/town-deltas/assets/pool-prompt-skill-mention.selftest.sh` (under a second). A slash glued to the name of a real skill or command in a boot prompt makes Claude Code attach a skill_mention at boot, and a pool worker then runs that skill with no bead and idles on a pool slot (ga-7nxfa1). The guard re-runs it about 2 minutes after you submit whenever the diff touches one of those files, and refuses the marker with `gate-status:error` only when YOUR diff turned it red (its comment names the prompt and the line). Red on main already is recorded, not refused. A diff that edits the detector itself is not judged by it (the reviewers read that diff), so run it by hand then.

## The six hard checks of the guard (2b-2g)

**The guard also runs the gate's six hard checks on every submission (ga-vywjzsp, 2f is ga-89ix4m4, 2g is ga-iw73t88), about 2 minutes after you submit, and refuses the marker with `gate-status:error` when one finds something in YOUR diff** (it shows the tool's own lines and the command to rerun). They used to live only in `formulas/mol-quality-gate-runner.toml`, which nothing runs, so a reviewer ran them by hand or nobody did. Run 2c and 2d yourself first, they take seconds: **2b** template parse (`gc lint`, when a prompt template, fragment or `pack.toml` changed); **2c** doc rules, every `.md` you touch (the suffix in any case, as the lint reads it) is linted in FULL, and a CLAUDE.md / CLAUDE.local.md / AGENTS.md also counts the files its `@imports` reach inside the repo, whatever their suffix (a tracked link such as `.claude/commands/gate-done.md` that no import reaches is not looked at, and does not block a clean verdict; an `@import` of an absolute path, of `~` or that climbs above the repo root is never looked up on the guard's host, found or not: it counts as one line of text and a clean verdict that carries one is recorded as unmeasured, ga-ymc1052) (`python3 .gascity-gastown-hq/scripts/doc-rules-lint.py --check --diff "$(git merge-base HEAD origin/main)...HEAD"`, and `--fix-contents <file>` writes the Contents section); **2d** E12 coverage, when the diff touches a prompt, the town-deltas fragment or `city.toml` (`bash .gascity-gastown-hq/packs/town-deltas/assets/e12-crew-doctrine.sh check`, then `coverage`; stale text is fixed with `write`); **2e** new reads need a failure test (the next section); **2f** the test lock of a bug bead (the paragraph right below); **2g** a new python test that cannot fail on a defect (`python3 .gascity-gastown-hq/packs/town-deltas/assets/test-misses-bug-check.py --repo . --base origin/main --head HEAD --bead <bead> --no-record`): no assertion, an assert true by construction or swallowed by a try/except, a test pytest never runs, or one that only greps the text of code (a text pin or a smoke run that IS the point carries `test-misses-waiver: <reason>`); it is in trial, so it checks nothing until the ratchet switches it on. For 2b and 2d, a finding that is red on the base too is recorded, not refused, but only that one: a second one your diff adds (for 2b, another pack that fails or one more error line in a pack that was already red; for 2d, another prompt's red line) is refused, and its comment lists just the new lines (2c and 2e judge only what your diff adds or touches); a diff that edits one of those tools is not judged by it. Only a finding refuses: **2e** refuses in its enforce arm only (warn mode and the holdout arm record an aviso and let the marker through), **2f** refuses a locked test that changed after its lock commit (a release with a recorded reason is an aviso, never a refusal), and a check that could not run (a template with no `pack.toml` above it, no `gc`, no python with `tomllib`) is recorded as unmeasured, never as a pass. The Mayor can switch the whole step off or to observe-only (`.gc/gate-hardchecks.off` / `.gc/gate-hardchecks.observe`).

## BUG beads: lock the repro test before the fix (ga-89ix4m4)

**BUG beads: lock the test that reproduces the bug BEFORE you fix it (ga-89ix4m4, `docs/runbooks/repro-lock.md`).** Write the test, run it and watch it fail for the right reason, then `python3 "$GC_CITY_PATH/scripts/repro-lock.py" lock <bead> --cmd '<the test command>' <test files>` (on the node: `python3 .gascity-gastown-hq/scripts/repro-lock.py`). It checks the bead is a bug, the branch has no commit ahead of `origin/main` and the tree has no change outside the test files, runs your command (it must FAIL on today's code) and commits just those test files with `Repro-Lock` trailers as the FIRST commit of the branch. From then on the pool hook (dog and wa-worker on the mini) refuses Edit/Write on those files, and step 2f of the guard refuses a submission in which a locked file changed after that commit (even if a later commit restores it). Fix the CODE; extra cases go in ANOTHER test file. A real defect in the test: `bd comment <bead> "<what is wrong>"` and `git commit --allow-empty -m "release the test lock" -m $'Repro-Lock-Release: <bead>\nRepro-Lock-Release-Reason: <what is wrong, 20+ chars>'` BEFORE editing it: the gate answers an aviso that keeps the reason on the marker (a label and a note), not in the reviewer agent's task. Crews and beads that never lock are untouched (no lock declared = not applicable).

## Third-state self-audit (full text)

Six gate rejections in one day were the same defect class wearing different
clothes, not six unrelated bugs — a missing/empty/unknown read collapsed into
the same value as a present one. Reviewers catch this reliably (label
`root-class:error-vs-empty`; it's a mandatory dimension in every reviewer's
prompt) — but only AFTER a full review cycle burns. You learn the specific
example a reviewer cited, not the class, and the same shape resurfaces
elsewhere in the SAME diff — one bead was rejected on this 3 times running.
Do this sweep yourself, now: it's the same check, just earlier and cheaper.

**Scope: your ENTIRE diff since origin/main — not just your latest commit.**
If this is a resubmission after a gate FAIL, re-sweep everything, not only the
point a reviewer cited. The same defect shape hides in code you haven't
touched on this pass.

```bash
# ga-ogvyk: read the FULL diff — not `--stat`, not a mental summary of what
# you remember changing. The bug this section exists to catch is exactly the
# kind that hides outside the lines you were already looking at.
git diff origin/main...HEAD
```

**The ruler — ask it of every data read in that diff:** *"If this code
COULDN'T know, what would it do?"* If the answer is **"the same thing it does
when it knows,"** that's the bug. Reality has three answers — yes / no / I
DON'T KNOW — and code with only two collapses "don't know" into a verdict,
silently, and the direction it collapses to is arbitrary.

Hunt every `.get()`, possibly-sparse dict/array/column, JSON key that might be
absent, query that might return empty, or command whose stdout might be an
error envelope instead of data. For each one you find:

1. Does "not found" produce the SAME value as "found, and it's worth X"? If
   yes, that's the defect — fix it now.
2. What's the default when the read fails? It MUST be the INERT state — don't
   act, don't write, don't contact. Mandatory if the path is destructive
   (deletes, sends, spends, mutates state). Fail-open is often the right call;
   SILENT fail-open is not — the correct shape is visible and counted ("N
   unverified"), never quiet.
3. Does every comment or log line in this diff describe what the code beside
   it ACTUALLY does? Since 2026-10-07 a comment that misdescribes CORRECT code
   is a non-blocking finding, not a rejection — fix it anyway. A LOG that
   reports success, a count or "nothing to do" when the operation failed is
   still a rejection: that is behavior, not wording.

This is a judgment sweep, not a lint — nothing here can grade it for you but
you. You'll record a one-line result of it in Step 3 below, so the sweep
leaves a trail instead of disappearing into the same silence it exists to
catch.

## New reads need a failure test (full text)

The sweep above is judgment, and prose did not move first-attempt approval
(59% with the E12 doctrine, 62% without), so this one is mechanical.
`third-state-reads-check.py` reads the ADDED lines of your diff, finds the new
reads it recognises (open/read, json, subprocess, sqlite SELECTs, http; a dict
`.get()` is not one) and asks, per read, whether a test in the same diff
INJECTS that kind of failure: file unreadable or missing, JSON corrupt, command
exits non-zero, db locked or missing, URL down (an exception raised or caught, a
non-zero literal, a stub that fails; a word like `timeout` or `500` in a name or
comment is not an injection). A read with no such test is listed as `file:line`.
Files it has no rules for are named in a `NOT analysed` note: read it, it is not a pass.

```bash
# <bead-id> = the bead you are building (the id in your branch name). --no-record: the guard records the arm
# (its step 2e runs this check again about 2 minutes after you submit); this is the early look, before a review cycle burns.
python3 "$GC_CITY_PATH/packs/town-deltas/assets/third-state-reads-check.py" --repo . --base origin/main --head HEAD --bead "<bead-id>" --no-record
echo "third-state-reads-check exit: $?"
```

- **exit 0** — carry on. "not switched on", `warn` and the holdout arm also exit 0
  but print the list: read it anyway.
- **exit 1** — STOP, do not push. For each listed `file:line`, add to a test that
  names that file a case where the read FAILS, and assert the code lands in the
  INERT state (rule 2 above). Commit, re-run. A read that cannot fail (a packaged
  constant) is waived on its line with `third-state-waiver: <why, 10+ chars>`; the
  waiver is listed and reviewers see it, and when every new read in the diff is only
  waived the guard's line says `ok-leituras-dispensadas`, not "has a test".
- **exit 2** — it could not tell (bad diff or base, an invalid
  `.gc/third-state-reads.conf`, a missing bead id for the arm). Not ok, not skippable:
  fix what the reason names, re-run. If the script is not in the city snapshot yet,
  say so in Step 3's summary.

Only the Mayor switches the check off (`THIRD_STATE_READS_CHECK=off` or the flag
file `$GC_CITY_PATH/.gc/third-state-reads-check.off`).

## Push with the mini's disk low (ga-pwd2h6)

**Mini's disk low (ga-pwd2h6).** A push with 5000-6144 MB free needs NO exception from the Mayor: `git push` has its own floor
(5000 MB), lower than the 6144 MB that other heavy steps need. When the disk is the reason a push is held back (or a pre-push
hook is heavy), check the disk before the script: `bash "$GC_CITY_PATH/scripts/heavy-guard.sh" --check --what pre-push --wait-secs 600 || exit $?`,
then run `scripts/gate-done.sh` as usual. Below 5000 MB the check waits up to 600 s, then refuses with rc 75: wait and retry, never
`--no-verify`. The push inside the script is a fixed `git push origin HEAD` and runs OUTSIDE the guard: no stop-watch and no push
lock, so rc 78 (disk under 4000 MB mid-push) and rc 79 (another push holds the lock) do not come from this path; `--check` is the
floor alone. Do not wrap the whole script instead: a command that is not itself a `git push` gets the 6144 MB heavy floor, which
refuses a disk the push floor would let through (measured: 5500 MB free, rc 75). Running the push by hand under the guard first does not
help either: the script's own push runs the pre-push hook again. Details: `docs/runbooks/disk-trabalho-pesado.md`, "Push (ga-pwd2h6)".

## Notes on step 2 (context) and step 3 (marker)

Verify these values look correct before continuing.
If this step aborts with "Cannot resolve owning story bead", name your branch
`<prefix>/<bead-id>-<desc>` (e.g. `fix/ga-dx5-my-fix`), or — if you are crew working
in a clone — `crew/<name>/<bead-id>[-desc]` (e.g. `crew/batista/wa-27jn`); or ensure
you have an in_progress bead with label `story:in-flight` assigned to you. `Rig` is
derived from the rig whose registered path contains your working directory, so crew
clones at `<rig>/crew/<name>` resolve to their owning rig. If `Rig` shows `unknown`,
the guard may not be able to find the source repository — verify you are running from
inside a registered rig directory. `Bead rig` shows which Dolt store owns the source
bead (HQ `gascity` vs the code-rig); it is recorded so the gate closes the bead in
the correct store.

The marker MUST be written to the city database (same database the guard reads).
We use `-C "$GC_CITY_PATH"` to target the city DB explicitly.

Before running this, set `SELF_AUDIT_SUMMARY` to a one-line result of the
Pre-flight Self-Audit above — e.g. `"swept full diff, no absent-data reads
found"` or `"found+fixed 1 instance: <what and where>"`. If you skip this, the
marker records it as unaudited rather than silently omitting the field —
visible, not quiet, the same principle the audit itself asks you to apply.

## Step 2b: pre-gate self-review (CLOSED)

The pre-gate experiment (ga-gnr3tw) was ended on 2026-10-03 (ga-ufskhy.1, merge 3f619d0d8). While `$GC_CITY_PATH/.gc/pregate.off` exists, `pre-gate-review.sh` answers `SKIPPED reason=program-off` right away without running any review, so this step is a no-op: go straight to Step 3 and do not run the script. To reopen the program, delete that file and restore this step's full text (the command and its exit-code table) from `git show 46e73903c:.gascity-gastown-hq/commands/gate-done.md`.

## Common Issues (full text)

**"bd create failed"**: Check that Dolt server is running (`gc dolt status`).

**"GC_CITY_PATH not set"**: Run `gc prime` first, or check your session environment.

**"No commits ahead of main"**: You need at least one commit on your branch.

**"working tree not clean"**: Commit or stash your changes first.

**"Cannot resolve owning story bead"**: Name your branch `<prefix>/<bead-id>-<desc>`
(e.g. `fix/ga-dx5-my-fix`) so /gate-done can extract the story bead from the branch
name. Alternatively, ensure you have an in_progress bead with label `story:in-flight`
assigned to your session. /gate-done aborts rather than writing a marker with
`bead_id=unknown` (which the guard would reject with `gate-status:error`).

**Marker rejected with "branch-content-coherence (ga-pj5va)" / gate-status:error
saying no commit mentions your bead**: your branch's commit range (vs
origin/main) never cites your own bead's id — this used to slip through and
only break hours later at merge time (escalating to `gate:needs-human`,
waiting on a person); the guard now catches it right after submission
instead, while you're still here. Common cause: your bead is a slice of a
parent epic and every commit cites only the PARENT's id. Fix (30 seconds):
add a commit that cites your OWN bead too — citing the parent in addition is
fine, citing only the parent is not:
```bash
git commit --allow-empty -m "chore(<your-bead-id>): registra o vinculo"
git push origin HEAD
```
Then re-run `/gate-done`. The marker is fixable + re-submittable, nothing is
lost.

**Marker refused with "diff-size cap (E11)" — your bead got `gate:needs-fix`
and a `VERDICT: FAIL` comment** (ga-lzidpo, ga-2xdj1x): the diff has more
production lines than the cap (800), so no reviewer was spawned. Slice the work,
one branch and one `/gate-done` per slice, and **create each slice as a child
bead of the same type as its parent** — a slice of a feature is a feature:
```bash
PARENT_TYPE=$(bd show <your-bead-id> --json | jq -r 'if type=="array" then .[0] else . end | .issue_type')
bd create "<slice title>" --parent <your-bead-id> -t "$PARENT_TYPE"
```
Without `-t`, `bd create` makes a **task**, and a task slice of a feature loses
its turn in the gate order (priority > type > age) and inflates "tasks" on the
painel. (An epic's slices are features.) A sweep in the approved-state reconciler
retypes the ones that slip through, but it is a net, not the plan.

**Slice VERTICALLY, not by layer** (ga-x8mmt7): each slice delivers one visible,
testable behavior end to end, with the minimum test that proves that behavior.
Cutting by layer (schema first, then API, then screen) is what an AI does by
default, and its feedback only arrives once every layer is done; a vertical slice
gets feedback at once. No slice that is only schema, only API or only infra.

If the diff is
large by nature (mechanical rename or migration), the exemption is the label
`gate:size-exempt` plus a comment that STARTS with `gate:size-exempt:` and gives
the reason, then resubmit.

**Marker rejected with "base-commit-test-check (ga-rstae, arm B)" / gate-status:error
saying your test file(s) pass unmodified against base**: you're in arm B of a
running A/B experiment (arm is a deterministic hash of your bead id — you
don't choose it and can't avoid it by resubmitting). Every `*.selftest.sh`,
pytest and JS test file you added or changed was put, unmodified, into a
throwaway worktree checked out at the commit your branch is based on (none of
your fix applied there; pytest and JS inside a sandbox), and run — and ALL of
them still passed. That means the
test doesn't actually depend on your fix, so it proves nothing (the same
thing test-driven-development's Iron Law already asks you to avoid). Fix:
strengthen the assertion so it genuinely fails without your fix — e.g. call
the new/changed behavior directly rather than asserting on something the
base code already satisfies — then push again:
```bash
git push origin HEAD
```
Then re-run `/gate-done`. The marker is fixable + re-submittable, nothing is
lost. If your submission touches no `*.selftest.sh`, pytest (`test_*.py`,
`*_test.py`) or JS (`*.test.*`, `*.spec.*`, run with vitest) files, or uses a
different test convention (go test, jest, ...), this check does not apply to
you — those are not measured. The Files: line of the comment names exactly the
files that passed on base.

**Found a third-state bug during the Pre-flight Self-Audit**: Fix it, commit,
and `git push origin HEAD` again before continuing, then re-run the sequence
from the top. This is the self-audit doing its job, not a failure — it is far
cheaper here than at gate review, and far cheaper there than in production.

**Step 3 blocked by "DANGEROUS COMMAND BLOCKED"**: this session's
dangerous-command guard pattern-matches the raw Bash command text, including
prose — a long or descriptive `SELF_AUDIT_SUMMARY` can fuzzy-match an unrelated
guarded pattern with no obvious connection to what it says. Keep the summary
short and literal (one line): since the `bd create` moved into `scripts/gate-done.sh`, the
tool call carries only `SELF_AUDIT_SUMMARY=... bash scripts/gate-done.sh`, so the summary is
the only prose left in the matched command string. The script builds the marker description
itself and takes no body file; there is no `--body-file` route.

**Long wait (>5 min)**: Check guard is running:
```bash
launchctl list | grep quality-gate-guard
# If not listed, load it:
launchctl load ~/Library/LaunchAgents/com.gascity.quality-gate-guard.plist
# Check guard logs:
tail -50 /Users/athos/gt/.gascity-gastown-hq/.gc/logs/quality-gate-guard.log
```
