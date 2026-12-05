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
• Step 1: Push your branch (fail-closed verification) · Step 2: Gather context
• Step 2b: Pre-gate self-review (CLOSED — nothing to run)
• Step 3: Create the ready-for-gate marker · Step 4: Report · Common Issues

Signal that your work is complete and ready to pass through the quality gate.
This command writes a DURABLE ready-for-gate marker that the launchd guard will
pick up within ~2 minutes.

Arguments: $ARGUMENTS

## What This Does

1. Runs a mandatory self-audit of your OWN diff for the "third state" defect
   class (see below) — the single class reviewers reject most often.
2. Validates your working tree is clean and pushed.
3. (Step 2b, the pre-gate self-review experiment ga-gnr3tw, is CLOSED since
   2026-10-03 — there is nothing to run for it.)
4. Creates a durable bead marker in the CITY database (so the guard can find
   it), then re-reads it to confirm the ready-for-gate label landed —
   self-healing if not (ga-ehbw5).
5. You are DONE — the launchd guard sweeps every ~2 min, claims the marker and
   runs the gate's hard checks (below), then the dispatcher spawns the reviewer
   sessions. You will be mailed when the gate passes or fails.

You do NOT spawn reviewers yourself. You do NOT merge your own work.

## Pre-flight Checks

```bash
git status                              # Must be clean
git log --oneline origin/main..HEAD     # Must have at least 1 commit
```

If uncommitted changes exist, commit them first.

**Your commit range must cite YOUR OWN bead id (ga-pj5va).** At least one
commit unique to your branch (vs origin/main) must mention your bead's id —
`git log --oneline origin/main..HEAD` should show it somewhere. This is
checked again, automatically, by the guard right after you submit (~2 min);
missing it there gets your marker refused with `gate-status:error` instead of
reviewed — see "branch-content-coherence" below for the fix. If your work is
a slice of a parent epic, citing the parent is fine and encouraged — just
ADD a commit citing your own bead too, don't cite only the parent's id.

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

**Run the tests that already existed and mention what you changed (ga-l0gc8p9).** A diff that leaves an EXISTING test red was 39% of the `wrong-scope` refusals measured on 05/12 (11 of 28), found by a reviewer running the test by hand. So for HALF of submissions (a second A/B arm, from the hash of your bead id with its own salt, independent of the one above) the guard now does that run for the reviewer: it picks up to 8 tests that existed on the base, that your diff does not touch and whose text names a file you changed (the same sandbox, base against your tip) and refuses the marker with `gate-status:error` only for a test that PASSES on the base and FAILS on your tip, each confirmed by a second run. Red on both sides is the environment, recorded and never refused; anything it could not run is "could not measure". Before you push, run what mentions your files: `grep -rlw '<file-name>' --include='*.selftest.sh' --include='test_*.py' .` and run those. If the behavior change is intended, update the test in the SAME branch. Switch-off for the Mayor: `AFFECTED_TESTS_GATE=off` or `.gc/affected-tests-gate.off`. Details: `docs/runbooks/gate-affected-tests.md`.

**Keep the minimum test that proves the behavior (ga-mzyghi).** The size cap
counts tests and docs too: a submission over 1000 changed lines in total
(generated files, vendor, lockfiles and changelog fragments excluded) is
refused, as is one over 800 lines of production code. Guide: test lines <=
code lines. If you are over, slice the bead (never drop the test that proves
the behavior); a feature slice is born `-t feature`. Reviewers pass 81% of
submissions up to 200 lines and 36% of those over 800.

**If your diff touches an agent prompt, a template fragment, `city.toml`, or adds or renames a skill or command (ga-gqtg1fs), run the skill-token detector first:** `bash .gascity-gastown-hq/packs/town-deltas/assets/pool-prompt-skill-mention.selftest.sh` (under a second). A slash glued to the name of a real skill or command in a boot prompt makes Claude Code attach a skill_mention at boot, and a pool worker then runs that skill with no bead and idles on a pool slot (ga-7nxfa1). The guard re-runs it about 2 minutes after you submit whenever the diff touches one of those files, and refuses the marker with `gate-status:error` only when YOUR diff turned it red (its comment names the prompt and the line). Red on main already is recorded, not refused. A diff that edits the detector itself is not judged by it (the reviewers read that diff), so run it by hand then.

**The guard also runs the gate's six hard checks on every submission (ga-vywjzsp, 2f is ga-89ix4m4, 2g is ga-iw73t88), about 2 minutes after you submit, and refuses the marker with `gate-status:error` when one finds something in YOUR diff** (it shows the tool's own lines and the command to rerun). They used to live only in `formulas/mol-quality-gate-runner.toml`, which nothing runs, so a reviewer ran them by hand or nobody did. Run 2c and 2d yourself first, they take seconds: **2b** template parse (`gc lint`, when a prompt template, fragment or `pack.toml` changed); **2c** doc rules, every `.md` you touch (the suffix in any case, as the lint reads it) is linted in FULL, and a CLAUDE.md / CLAUDE.local.md / AGENTS.md also counts the files its `@imports` reach inside the repo, whatever their suffix (a tracked link such as `.claude/commands/gate-done.md` that no import reaches is not looked at, and does not block a clean verdict; an `@import` of an absolute path, of `~` or that climbs above the repo root is never looked up on the guard's host, found or not: it counts as one line of text and a clean verdict that carries one is recorded as unmeasured, ga-ymc1052) (`python3 .gascity-gastown-hq/scripts/doc-rules-lint.py --check --diff "$(git merge-base HEAD origin/main)...HEAD"`, and `--fix-contents <file>` writes the Contents section); **2d** E12 coverage, when the diff touches a prompt, the town-deltas fragment or `city.toml` (`bash .gascity-gastown-hq/packs/town-deltas/assets/e12-crew-doctrine.sh check`, then `coverage`; stale text is fixed with `write`); **2e** new reads need a failure test (the next section); **2f** the test lock of a bug bead (the paragraph right below); **2g** a new python test that cannot fail on a defect (`python3 .gascity-gastown-hq/packs/town-deltas/assets/test-misses-bug-check.py --repo . --base origin/main --head HEAD --bead <bead> --no-record`): no assertion, an assert true by construction or swallowed by a try/except, a test pytest never runs, or one that only greps the text of code (a text pin or a smoke run that IS the point carries `test-misses-waiver: <reason>`); it is in trial, so it checks nothing until the ratchet switches it on. For 2b and 2d, a finding that is red on the base too is recorded, not refused, but only that one: a second one your diff adds (for 2b, another pack that fails or one more error line in a pack that was already red; for 2d, another prompt's red line) is refused, and its comment lists just the new lines (2c and 2e judge only what your diff adds or touches); a diff that edits one of those tools is not judged by it. Only a finding refuses: **2e** refuses in its enforce arm only (warn mode and the holdout arm record an aviso and let the marker through), **2f** refuses a locked test that changed after its lock commit (a release with a recorded reason is an aviso, never a refusal), and a check that could not run (a template with no `pack.toml` above it, no `gc`, no python with `tomllib`) is recorded as unmeasured, never as a pass. The Mayor can switch the whole step off or to observe-only (`.gc/gate-hardchecks.off` / `.gc/gate-hardchecks.observe`).

**BUG beads: lock the test that reproduces the bug BEFORE you fix it (ga-89ix4m4, `docs/runbooks/repro-lock.md`).** Write the test, run it and watch it fail for the right reason, then `python3 "$GC_CITY_PATH/scripts/repro-lock.py" lock <bead> --cmd '<the test command>' <test files>` (on the node: `python3 .gascity-gastown-hq/scripts/repro-lock.py`). It checks the bead is a bug, the branch has no commit ahead of `origin/main` and the tree has no change outside the test files, runs your command (it must FAIL on today's code) and commits just those test files with `Repro-Lock` trailers as the FIRST commit of the branch. From then on the pool hook (dog and wa-worker on the mini) refuses Edit/Write on those files, and step 2f of the guard refuses a submission in which a locked file changed after that commit (even if a later commit restores it). Fix the CODE; extra cases go in ANOTHER test file. A real defect in the test: `bd comment <bead> "<what is wrong>"` and `git commit --allow-empty -m "release the test lock" -m $'Repro-Lock-Release: <bead>\nRepro-Lock-Release-Reason: <what is wrong, 20+ chars>'` BEFORE editing it: the gate answers an aviso that keeps the reason on the marker (a label and a note), not in the reviewer agent's task. Crews and beads that never lock are untouched (no lock declared = not applicable).

## Pre-flight Self-Audit: THE THIRD STATE (mandatory — before you push)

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

## Pre-flight Check: NEW READS NEED A FAILURE TEST (mechanical — before you push)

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

## Step 1: Push your branch (fail-closed verification)

```bash
BRANCH=$(git rev-parse --abbrev-ref HEAD)

# ga-mxhf6: block submission from protected branches — builders must NEVER commit
# directly to main/master. branch=main is always an ancestor of itself, so the
# dispatcher would supersede the marker without running any reviewers, silently
# bypassing the gate (the exact incident that created this bug).
if [ "$BRANCH" = "main" ] || [ "$BRANCH" = "master" ]; then
  echo "ERROR: You are on branch '$BRANCH' — this is a protected branch."
  echo "  Builders must NEVER commit directly to $BRANCH."
  echo "  Create a feature branch first, then re-run /gate-done:"
  echo "    git checkout -b fix/<bead-id>-<description>"
  echo "  Marker NOT created."
  exit 1
fi

git push origin HEAD
_PUSH_RC=$?

# ga-ljbx: fail-closed push verification. The gate guard/dispatcher operate
# entirely off origin — if the branch is NOT actually on the push remote, the
# marker would be created for a branch the gate can never find, and the work
# strands. `git push` can also report success while the ref does not land
# (proxy/auth edge cases), so we ASSERT the ref exists on origin before writing
# the marker. Abort loudly otherwise.
#
# ga-d3n094: the exit code of `git push` above was never checked, and the
# assertion only tested branch EXISTENCE (`git ls-remote --heads` non-empty) —
# not identity. On a RE-anchor/resubmit, the branch already exists on origin
# from a PRIOR push; if this push is then rejected (e.g. a pre-push hook
# guard), origin's ref stays at the OLD sha and the existence check still
# passes, so "Push verified" printed and the marker got created pointing at
# stale code. Fail closed on the exit code first, then compare shas — existence
# is not identity.
if [ "$_PUSH_RC" -ne 0 ]; then
  echo "ERROR: 'git push origin HEAD' failed (exit $_PUSH_RC)."
  echo "  Fix the push (auth, network, pre-push hook rejection — check output above)"
  echo "  and re-run /gate-done. Marker NOT created."
  exit 1
fi
_REMOTE_LS=$(git ls-remote --heads origin "$BRANCH" 2>/dev/null)
if [ -z "$_REMOTE_LS" ]; then
  echo "ERROR: branch '$BRANCH' is NOT present on origin after push."
  echo "  The quality gate operates off origin and cannot see unpushed work."
  echo "  Fix the push (auth, network, remote) and re-run /gate-done. Marker NOT created."
  exit 1
fi
_REMOTE_SHA=$(printf '%s' "$_REMOTE_LS" | awk '{print $1}')
_LOCAL_SHA=$(git rev-parse HEAD)
if [ "$_REMOTE_SHA" != "$_LOCAL_SHA" ]; then
  echo "ERROR: origin's $BRANCH is at $_REMOTE_SHA but local HEAD is $_LOCAL_SHA."
  echo "  The push did not actually update origin to your latest commit — origin"
  echo "  still has an OLDER version of this branch (existence is not identity;"
  echo "  likely a rejected push, e.g. a pre-push hook, on a branch that already"
  echo "  existed on origin from a prior submission)."
  echo "  Fix the push (check for hook rejection output above) and re-run"
  echo "  /gate-done. Marker NOT created."
  exit 1
fi
echo "Push verified: $BRANCH present on origin at $_LOCAL_SHA."
```

If push fails, fix the issue (auth, network, conflict) and retry.

**Mini's disk low (ga-pwd2h6).** A push with 5000-6144 MB free needs NO exception from the Mayor: `git push` has its own floor
(5000 MB), lower than the 6144 MB that other heavy steps need. When the disk is the reason a push is held back (or a pre-push
hook is heavy), run it through the guard, which waits for the disk, watches it while the push runs and lets one push at a time
through: `bash "$GC_CITY_PATH/scripts/heavy-guard.sh" --what pre-push --wait-secs 600 -- git push origin HEAD` (then the
verification above as usual). Below 5000 MB it waits up to 600 s, then refuses with rc 75: wait and retry, never `--no-verify`.
rc 78 = the disk fell under 4000 MB while the push ran and the guard stopped it: do NOT repeat it, tell the Mayor. rc 79 = another
push holds the lock: retry in a minute. Details: `docs/runbooks/disk-trabalho-pesado.md`, "Push (ga-pwd2h6)".

## Step 2: Gather context

```bash
BRANCH=$(git rev-parse --abbrev-ref HEAD)

# IMPORTANT: GC_CITY_PATH is set by the session environment.
# If not set, derive it from the session's city directory.
if [ -z "$GC_CITY_PATH" ]; then
  GC_CITY_PATH=$(gc --city . config show 2>/dev/null | grep 'city_path\|city =' | head -1 \
    | sed 's/.*=[ ]*//' | tr -d '"' || echo "")
fi
if [ -z "$GC_CITY_PATH" ]; then
  echo "ERROR: GC_CITY_PATH is not set. Run 'gc prime' and try again."
  exit 1
fi

echo "City DB path: $GC_CITY_PATH"

# ga-dx5/ga-owfll: PRIMARY resolution — extract bead_id from branch name convention.
# Branch name is the canonical pointer to the owning STORY bead. Session-assigned
# in_progress beads may include sling/task beads from the gate-dispatcher that are
# NOT the story bead. If we pick the sling bead, the dispatcher strips story:in-flight
# from the wrong bead → lane slot never frees. Branch name is always authoritative.
# Two conventions:
#   crew/<name>/<STORY_ID>[-desc]  — crew clone branches (e.g. crew/batista/wa-27jn).
#                                    The bead id is the 3rd path segment's leading
#                                    token. The generic regex below CANNOT match this
#                                    form (it requires a trailing '-'), so crew
#                                    submissions used to fall through to the session
#                                    lookup and pick the wrong bead — ga-owfll.
#   <prefix>/<STORY_ID>-<desc>     — builder convention (e.g. fix/ga-dx5-my-fix → ga-dx5)
_BRANCH_SEG=""
case "$BRANCH" in
  crew/*/*)
    _CREW_SEG=${BRANCH#crew/*/}
    _BRANCH_SEG="$_CREW_SEG"
    # ga-pkvfc: capture an optional dotted sub-bead suffix (ps-8iuu.4) — the
    # char class alone has no '.', so a dotted sub-bead id used to truncate at
    # the dot (ps-8iuu.4 -> ps-8iuu, the PARENT epic).
    # ga-ovz0up: the id shape here MUST equal the guard's validate_bead_id
    # (quality-gate-guard.sh) — suffix up to 16 chars, up to 8 dotted levels of
    # 1-4 digits (wa-d3ys32.2.1 is a child of a child; E11 slicing makes them).
    # With one level only, a two-level id matched its PARENT and the identity
    # pre-filter below discarded it; a looser digit count here would hand the
    # marker an id the guard then rejects (gate-status:error). Same bounds both
    # sides — gate-done-dotted-bead-id.selftest.sh checks the contract.
    # vazio → BEAD_ID empty: SECONDARY lookup runs, and FAIL CLOSED (exit 1) if it
    # finds nothing either; falhou → a grep error is the same empty, so no marker
    # is ever built from a failed read.
    BEAD_ID=$(printf '%s\n' "$_CREW_SEG" \
      | grep -oE '^[a-z]{2,8}-[a-z0-9]{2,16}(\.[0-9]{1,4}){0,8}' | head -1 2>/dev/null || echo "")
    # ga-pkvfc: existence-check below is not identity-check — a truncated
    # match can coincidentally BE a real bead (a dotted sub-bead's truncated
    # prefix is its parent epic, which really exists), so existence alone
    # would accept the wrong id silently. Verify the match consumed the FULL
    # leading token: the crew segment must equal BEAD_ID exactly, or BEAD_ID
    # followed by a '-desc' separator — any other continuation (e.g. a '.'
    # the regex didn't capture) proves truncation; discard here so the
    # existence check below never gets a chance to accept it anyway.
    # ga-3xuanq: this guard alone cannot tell truncation apart from a real
    # '-desc' suffix when the custom bead id ITSELF embeds a '-' beyond what
    # the {2,8} char class captures (wa-campanha-diaria -> wa-campanha) — the
    # crew segment legitimately starts with "$BEAD_ID-" either way. It stays
    # as a cheap syntactic pre-filter; the exact-identity upgrade below (also
    # ga-3xuanq) resolves the ambiguity against the real store content.
    if [ -n "$BEAD_ID" ]; then
      case "$_CREW_SEG" in
        "$BEAD_ID"|"$BEAD_ID"-*) : ;;
        *) BEAD_ID="" ;;
      esac
    fi
    ;;
  */*)
    _BRANCH_SEG=${BRANCH#*/}
    # ga-ghnff9: the trailing '-' after the bead id is OPTIONAL — a bare
    # <prefix>/<bead-id> branch with no '-desc' suffix (e.g. fix/ga-okcgb) has
    # nothing after the id at all, and requiring a literal '-' made the whole
    # match fail, leaving BEAD_ID empty even though the id is right there.
    # Accept either a '-' (desc follows) or end-of-string (bare id) right
    # after the id token — mirrors how the crew/*/* case above already
    # accepts a bare id via its "$BEAD_ID"|"$BEAD_ID"-* guard.
    # ga-stmh8: optional dotted sub-bead suffix (ga-sfj3i.4), mirroring the
    # crew/*/* arm's ga-pkvfc fix above — the char class alone has no '.',
    # so on a dotted sub-bead branch the char right after the id run is '.',
    # which is neither '-' nor end-of-string: the WHOLE match used to fail
    # here (unlike the crew arm, which truncated at the dot instead), and
    # BEAD_ID came back empty.
    # ga-ovz0up: same id shape as the crew/*/* arm above and the guard's
    # validate_bead_id (suffix up to 16, up to 8 dotted levels of 1-4 digits) —
    # see the note there. A shape past that ceiling (9 levels, 5-digit sub-id)
    # matches nothing here, so BEAD_ID stays empty and goes to the SECONDARY
    # lookup / FAIL CLOSED block instead of shipping a truncated parent id.
    # vazio → BEAD_ID empty (same SECONDARY-then-FAIL-CLOSED path as above);
    # falhou → same.
    BEAD_ID=$(echo "$BRANCH" | grep -oE '^[^/]+/[a-z]{2,8}-[a-z0-9]{2,16}(\.[0-9]{1,4}){0,8}(-|$)' \
      | grep -oE '[a-z]{2,8}-[a-z0-9]{2,16}(\.[0-9]{1,4}){0,8}' 2>/dev/null || echo "")
    ;;
  *)
    BEAD_ID=""
    ;;
esac

# ga-u4yi: VALIDATE the regex match before trusting it. The patterns above are
# syntactic, not semantic — on a descriptively-named crew branch
# (crew/thies/demand-mobile-phase2) the crew/*/* case happily matches
# "demand-mobile", a token that is NOT a bead id. Because that value is
# non-empty, both the SECONDARY fallback and the FAIL-CLOSED guard below (which
# gate on `-z "$BEAD_ID"`) would be skipped, and a marker would ship with a
# phantom source-bead no reviewer can ever find. Probe HQ, then every
# registered rig's store (a bead can legitimately live in either); discard the
# match if it resolves nowhere so the real checks below get a chance to run.
RIG_LIST_JSON=$(gc --city "$GC_CITY_PATH" rig list --json 2>/dev/null || echo '{}')
if [ -n "$BEAD_ID" ]; then
  _BEAD_ID_RESOLVED=""
  # ga-kpu1g: remember WHICH store resolved the bead, not just that one did.
  # This loop already probes every registered rig, so it is the only place
  # in the script that can positively identify a bead's home rig when that
  # rig is neither HQ nor the code-rig derived below (e.g. a fix/* self-fix
  # branch authored from HQ that closes a bead living in a third rig). The
  # BEAD_RIG derivation further down reuses this instead of re-probing with
  # just 2 candidates.
  _BEAD_HOME_RIG=""
  _BEAD_HOME_RIG_PATH=""
  if bd -C "$GC_CITY_PATH" show "$BEAD_ID" >/dev/null 2>&1; then
    _BEAD_ID_RESOLVED=1
    _BEAD_HOME_RIG="gascity"
    _BEAD_HOME_RIG_PATH="$GC_CITY_PATH"
  else
    for _RIG_PATH in $(printf '%s' "$RIG_LIST_JSON" | jq -r '.rigs[].path // empty' 2>/dev/null); do
      if bd -C "$_RIG_PATH" show "$BEAD_ID" >/dev/null 2>&1; then
        _BEAD_ID_RESOLVED=1
        _BEAD_HOME_RIG=$(printf '%s' "$RIG_LIST_JSON" | jq -r --arg p "$_RIG_PATH" \
          '.rigs[] | select(.path == $p) | .name' 2>/dev/null | head -1 || echo "")
        _BEAD_HOME_RIG_PATH="$_RIG_PATH"
        break
      fi
    done
  fi
  if [ -z "$_BEAD_ID_RESOLVED" ]; then
    echo "Note: '$BEAD_ID' parsed from branch '$BRANCH' does not resolve to a real bead — discarding, will try fallback."
    BEAD_ID=""
    _BEAD_HOME_RIG=""
    _BEAD_HOME_RIG_PATH=""
  else
    # ga-3xuanq: existence via $BEAD_ID is a PREFIX match, not an identity
    # match — bd resolves e.g. "wa-campanha" onto the real bead
    # "wa-campanha-diaria" without error, so a candidate the {2,8} char class
    # above truncated "exists" and silently ships wrong (the marker's
    # source-bead: label and bead_id: field carry the truncated id). Ask the
    # resolving store what the bead's OWN id actually is; if it's longer than
    # what we asked for, only trust the upgrade when the extra length is
    # consistent with the real branch text (the branch segment IS that longer
    # id, or that longer id followed by a '-desc' separator) — otherwise this
    # was a coincidental, unrelated prefix hit and the short candidate is left
    # as-is (same fuzzy edge case that already existed before this fix, not a
    # new regression).
    #
    # gate-feedback ga-3xuanq attempt 1: the original one-line pipeline
    # (`... || echo ""`) could not tell "resolved and already correct" apart
    # from "the bd or jq call itself failed" — a transient RPC hiccup and a
    # genuine no-upgrade-needed result both surfaced as the same empty
    # _RESOLVED_FULL_ID, so on failure the code silently kept the UNVERIFIED
    # (possibly truncated) candidate instead of failing closed like the
    # existence check above does. Capture bd's exit status and raw output
    # separately from jq's parse so a failed/inconclusive probe is its own
    # state, never folded into "nothing to upgrade".
    _BEAD_ID_JSON=$(bd -C "$_BEAD_HOME_RIG_PATH" show "$BEAD_ID" --json 2>/dev/null)
    _BEAD_ID_JSON_RC=$?
    _RESOLVED_FULL_ID=""
    _RESOLVED_FULL_ID_KNOWN=""
    if [ $_BEAD_ID_JSON_RC -eq 0 ] && [ -n "$_BEAD_ID_JSON" ]; then
      _RESOLVED_FULL_ID=$(printf '%s' "$_BEAD_ID_JSON" \
        | jq -r 'if type=="array" then .[0] else . end | .id // empty' 2>/dev/null)
      [ $? -eq 0 ] && [ -n "$_RESOLVED_FULL_ID" ] && _RESOLVED_FULL_ID_KNOWN=1
    fi
    if [ -n "$_RESOLVED_FULL_ID_KNOWN" ]; then
      if [ "$_RESOLVED_FULL_ID" != "$BEAD_ID" ]; then
        case "$_BRANCH_SEG" in
          "$_RESOLVED_FULL_ID"|"$_RESOLVED_FULL_ID"-*)
            echo "Note: '$BEAD_ID' parsed from branch '$BRANCH' was a truncated prefix of the real bead '$_RESOLVED_FULL_ID' — using the full id."
            BEAD_ID="$_RESOLVED_FULL_ID"
            ;;
        esac
      fi
    else
      echo "Note: could not verify '$BEAD_ID' parsed from branch '$BRANCH' is the real bead's full id (identity probe failed) — discarding, will try fallback."
      BEAD_ID=""
      _BEAD_HOME_RIG=""
      _BEAD_HOME_RIG_PATH=""
    fi
  fi
fi

# SECONDARY: if branch doesn't embed a bead ID (uncommon), fall back to the
# session's in_progress bead that carries story:in-flight — that label is ONLY on
# story/bug beads, not on sling/task beads from the gate-dispatcher.
if [ -z "$BEAD_ID" ]; then
  for _BEAD_ASSIGNEE in "${GC_SESSION_NAME:-}" "${GC_SESSION_ID:-}" "${BEADS_ACTOR:-}" "${GC_ALIAS:-}"; do
    [ -z "$_BEAD_ASSIGNEE" ] && continue
    _BEAD_RESULT=$(bd -C "$GC_CITY_PATH" list \
      --assignee="$_BEAD_ASSIGNEE" --status=in_progress \
      --label story:in-flight --json 2>/dev/null \
      | jq -r '.[0].id // empty' 2>/dev/null || echo "")
    if [ -n "$_BEAD_RESULT" ]; then
      BEAD_ID="$_BEAD_RESULT"
      break
    fi
  done
fi

# FAIL CLOSED: a marker with bead_id=unknown causes gate-status:error (the guard
# rejects delivery). If we cannot positively identify the story bead, it is safer
# to abort than to create a marker the gate will reject — the builder can fix the
# branch name or bead assignment and re-run.
if [ -z "$BEAD_ID" ]; then
  echo "ERROR: Cannot resolve owning story bead from branch '$BRANCH' or session assignments."
  echo "  Expected branch convention: <prefix>/<bead-id>-<desc> (e.g. fix/ga-dx5-my-fix)"
  echo "  Or ensure you have an in_progress bead with label 'story:in-flight' assigned to you."
  echo "  Marker NOT created. Fix the branch name or bead assignment and re-run /gate-done."
  exit 1
fi
AUTHOR="${GC_ALIAS:-${BEADS_ACTOR:-$(git config user.name)}}"

# ga-iwcu23 FAIL CLOSED: base_commit must come from a FRESH fetch of
# origin/main — a stale/absent local cache can silently record a base_commit
# that origin doesn't actually have, and every downstream consumer (reviewers
# cloning from origin, the rebase-distance circuit-breaker) then measures
# against a base it can't resolve. Measured live in ga-jvzpb: a hand-created
# marker skipped this fetch entirely and recorded a base_commit that existed
# only in the author's local worktree — origin refused it ("not our ref"),
# which fed a wrong "117 commits behind" into the gate's circuit-breaker (the
# real, freshly-fetched distance was 36) and permanently parked the marker.
if ! git fetch origin main --quiet 2>/dev/null; then
  echo "ERROR: 'git fetch origin main' failed — cannot establish a trustworthy base_commit."
  echo "  Marker NOT created. Check network/auth to origin, then re-run /gate-done."
  exit 1
fi
BASE_COMMIT=$(git rev-parse origin/main 2>/dev/null || echo "")
if [ -z "$BASE_COMMIT" ]; then
  echo "ERROR: origin/main did not resolve to a commit after a successful fetch — cannot record base_commit."
  echo "  Marker NOT created. Re-run /gate-done."
  exit 1
fi

# ga-us6fc FAIL CLOSED: refuse to create a marker when HEAD is ALREADY an
# ancestor of this freshly-fetched origin/main — i.e. the diff about to be
# submitted for review is EMPTY. Live incident: a resumed session's local
# origin/main ref was stale (last fetched before its own prior incarnation's
# fix had merged), so its worktree diff check looked non-empty even though
# the branch had already fully merged. BASE_COMMIT above IS fresh, but
# nothing before this point compared it against the branch's own HEAD — so
# a marker got created, and a reviewer would have been spun up to review
# zero lines of diff.
if git merge-base --is-ancestor HEAD origin/main 2>/dev/null; then
  echo "ERROR: branch '$BRANCH' is already fully merged into origin/main"
  echo "  (HEAD is an ancestor of origin/main after a fresh fetch)."
  echo "  There is nothing to review — marker NOT created."
  echo "  If you expected new work here, check you're on the right"
  echo "  branch/worktree, or that a prior gate cycle for this same"
  echo "  bead didn't already pass (check the bead's own comments)."
  exit 1
fi
# Rig list (RIG_LIST_JSON) was already fetched above during bead_id validation.
CWD_TOP=$(git rev-parse --show-toplevel 2>/dev/null || pwd)

# ga-owfll PRIMARY: the rig whose registered path == cwd OR is an ANCESTOR of cwd.
# Crew members work in <rig>/crew/<name> — a SUBDIR of the registered rig path — so
# the old EXACT match (.path == $cwd) never matched for them. Match by ancestry and
# take the LONGEST (deepest) path to disambiguate any nested layout.
# ga-8a9n: bind .path to $p BEFORE the pipe — `$cwd | startswith(.path + "/")`
# rebinds `.` to the STRING $cwd for everything after the pipe, so the bare
# `.path` inside startswith() tried to index a string and crashed. Since
# `[.rigs[] | select(...)]` collects every output into one array, a SINGLE
# crashing element (any rig that isn't an exact cwd match) poisoned the whole
# result — so this crashed on nearly every invocation, silently falling
# through to the bead-prefix/agent-suffix fallbacks below.
RIG=$(printf '%s' "$RIG_LIST_JSON" | jq -r --arg cwd "$CWD_TOP" '
    [ .rigs[] | select(.path as $p | ($cwd == $p) or ($cwd | startswith($p + "/"))) ]
    | sort_by(.path | length) | last | .name // empty' 2>/dev/null || echo "")

# ga-6mir5 PRIMARY-continued: PRIMARY above can NEVER match the HQ/self rig
# ("gascity"), for ANYONE, from ANY subdirectory. gascity's registered path
# ($GC_CITY_PATH, e.g. .gascity-gastown-hq) is a tracked SUBDIR of the git
# toplevel with no .git of its own — `git -C "$GC_CITY_PATH" rev-parse
# --show-toplevel` resolves to the outer repo root, same as CWD_TOP itself
# (confirmed live 2026-08-13). So PRIMARY's containment test (cwd == rig.path,
# or cwd is a SUBDIR of rig.path) only ever sees this one relationship
# backwards and silently falls through to the bead-prefix/agent-suffix
# fallbacks below — every time, for every worker, regardless of branch name.
# That is how wa-sowus (a doctrine fix pushed from the repo root, not from
# inside .gascity-gastown-hq) got mis-resolved to rig=whatsapp_automation from
# its `wa-` bead prefix even though the branch was live on origin the whole
# time (root-caused live, see ga-6mir5). The ga-ljbx pin further below patches
# the SAME gap but only for fix/* branches whose author happened to be
# standing physically inside $GC_CITY_PATH itself — it does not cover a
# worker standing at the repo root (or any other root-level path) editing a
# framework file that lives outside that one subdir (packs/town-deltas/
# assets/*, internal/*, docs/*, ...), which is the common case.
#
# Catch the missing direction directly: if the HQ rig's own registered path
# is $CWD_TOP itself or a tracked subdir of it, we ARE in that repo, full
# stop — regardless of branch name or exact subdirectory. This can only be
# true for the one rig that shares its parent's .git; a genuinely separate
# rig repo (whatsapp_automation, property_scrapers, ...) has its OWN .git, so
# ITS toplevel is itself, never $CWD_TOP, and this never misfires for those.
# Runs only when PRIMARY found nothing, so a real nested-rig match (crew
# clones etc.) still takes priority untouched.
if { [ -z "$RIG" ] || [ "$RIG" = "null" ]; } && [ -n "$GC_CITY_PATH" ] && [ -n "$CWD_TOP" ]; then
  case "$GC_CITY_PATH" in
    "$CWD_TOP"|"$CWD_TOP"/*)
      echo "Note: cwd ($CWD_TOP) is the git toplevel containing the HQ rig path ($GC_CITY_PATH) — resolving rig=gascity."
      RIG="gascity"
      ;;
  esac
fi

# ga-mxwg89: ga-6mir5 above catches "cwd is AT or ABOVE GC_CITY_PATH" (running
# gate-done from ~/gt itself, or from inside .gascity-gastown-hq). It does
# NOT catch a SEPARATE worktree of the outer repo parked as a SIBLING of
# .gascity-gastown-hq — e.g. ~/gt/.gc-worktrees/<name>, exactly what this
# city's own documented worktree-parking convention (packs/town-deltas
# CLAUDE.md's "Idioma WORKTREE" recipe) creates when run from ~/gt as
# instructed. That worktree's CWD_TOP is neither equal to, nor an ancestor
# or descendant of, GC_CITY_PATH as a raw path — even though it IS the same
# repository and genuinely contains gascity's own tracked subtree nested
# inside it (a worktree checks out the WHOLE tree, .gascity-gastown-hq
# included). Confirmed live 2026-09-21 (ga-mxwg89): a fix/* worktree at
# ~/gt/.gc-worktrees/<name> whose only changed file was under
# .gascity-gastown-hq/packs/town-deltas/assets/ resolved rig=unknown through
# every check above.
#
# Matching origin ALONE is not enough to resolve this: gascity and gastown
# are both tracked subdirs of this SAME outer monorepo (no .git of their
# own — see ga-6mir5/ga-5nshv above) and therefore share ONE origin URL, so
# an origin match by itself can't tell "this worktree's work is gascity's"
# from "this worktree's work is gastown's" — it would misfire on the gastown
# case exactly like ga-ljbx's original branch-prefix pin misfired before
# ga-3dhdg gated it on physical location. Require EVERY file this branch has
# actually changed since BASE_COMMIT to fall under GC_CITY_PATH's own
# subtree — the same unambiguous signal the live incident used by hand ("the
# edited file is unambiguously gascity's own code"), made mechanical. If any
# changed file falls outside that subtree (or the diff can't be read, or
# origin doesn't match at all — a genuinely unrelated repo), this block
# stays silent and RIG falls through to the fallbacks below unchanged — no
# guess when the diff spans more than one rig's code.
#
# This runs in every agent's shell, which in this city is zsh, not bash: the
# changed-file loop below is written to behave identically in both. The block
# between the SELFTEST-EXTRACT sentinels is executed VERBATIM under bash AND zsh
# by gate-done-sibling-worktree-rig.selftest.sh — keep the sentinels in place.
# SELFTEST-EXTRACT sibling-worktree-rig: BEGIN
if { [ -z "$RIG" ] || [ "$RIG" = "null" ]; } && [ -n "$GC_CITY_PATH" ] && [ -n "$CWD_TOP" ]; then
  _GC_CITY_ORIGIN=$(git -C "$GC_CITY_PATH" remote get-url origin 2>/dev/null || echo "")
  _CWD_ORIGIN_SIB=$(git -C "$CWD_TOP" remote get-url origin 2>/dev/null || echo "")
  if [ -n "$_GC_CITY_ORIGIN" ] && [ "$_GC_CITY_ORIGIN" = "$_CWD_ORIGIN_SIB" ]; then
    _GC_CITY_BASENAME=$(basename "$GC_CITY_PATH")
    # --no-renames: with rename detection on (git's default) --name-only lists
    # only a renamed file's NEW path, so a move OUT of another rig's tree INTO
    # this subtree would look wholly inside it. Both paths must be seen.
    _SIB_CHANGED=$(git -C "$CWD_TOP" diff --name-only --no-renames "$BASE_COMMIT"...HEAD 2>/dev/null || echo "")
    # One path per line via a heredoc-fed `while read` — NOT `for f in $list`.
    # zsh (SH_WORD_SPLIT off) does not split an unquoted parameter, so that loop
    # runs ONCE over the whole multi-line string and the trailing * of
    # "$_GC_CITY_BASENAME"/* swallows every newline after the first path:
    # "EVERY changed file is under the subtree" silently degrades to "the
    # alphabetically-first one is" (.gascity-gastown-hq/ sorts ahead of docs/,
    # gastown/, internal/, packs/). The heredoc keeps the loop in the CURRENT
    # shell (a pipe into `while` would run it in a subshell under bash and lose
    # _SIB_OUTSIDE) and reads the same in bash and zsh.
    _SIB_OUTSIDE=0; _SIB_SEEN=0
    while IFS= read -r _SIB_FILE; do
      [ -z "$_SIB_FILE" ] && continue
      _SIB_SEEN=1
      case "$_SIB_FILE" in
        "$_GC_CITY_BASENAME"/*) : ;;
        *) _SIB_OUTSIDE=1 ;;
      esac
    done <<EOF_SIB
$_SIB_CHANGED
EOF_SIB
    # An empty or unreadable diff saw no path at all: abstain, never let "no
    # file was outside the subtree" pass vacuously.
    [ "$_SIB_SEEN" -eq 1 ] || _SIB_OUTSIDE=1
    if [ "$_SIB_OUTSIDE" -eq 0 ]; then
      echo "Note: cwd ($CWD_TOP) is a separate worktree sharing HQ's origin ($_GC_CITY_ORIGIN), and every changed file since origin/main falls under $_GC_CITY_BASENAME/ — resolving rig=gascity (ga-mxwg89)."
      RIG="gascity"
    fi
  fi
fi
# SELFTEST-EXTRACT sibling-worktree-rig: END

# ga-owfll FALLBACK 1: map the source bead's PREFIX to a rig (wa-27jn → wa →
# whatsapp_automation). The bead id already encodes its owning rig.
#
# ga-x7asi: prefer _BEAD_HOME_RIG (computed above during BEAD_ID validation by
# ACTUALLY QUERYING each registered rig's own store for this exact bead id —
# see ga-kpu1g) over the blind prefix string-match below. The two normally
# agree, but a bead-id prefix can coincidentally collide with an UNRELATED
# rig's registered .prefix with no real ownership relationship: dc-4v71 (a
# whatsapp_automation-domain story bead that resolves in the gascity/HQ store,
# confirmed via `bd -C "$GC_CITY_PATH" show dc-4v71`) shares its "dc" prefix
# with the unrelated "deacon" rig, which also registers prefix=dc — so the
# string match below resolved rig=deacon, wrong. The string match can't tell
# a real prefix->rig mapping from this kind of coincidence; _BEAD_HOME_RIG can,
# because it was derived from a positive existence check against the actual
# store, not a guess. Only reachable here when BEAD_ID came from the branch
# name (validated above); the session-assignee SECONDARY fallback further
# down never sets _BEAD_HOME_RIG, so this falls through to the prefix match
# unchanged for that path.
if [ -z "$RIG" ] || [ "$RIG" = "null" ]; then
  _BPFX="${BEAD_ID%%-*}"
  _RIG_PFX_MATCH=""
  if [ -n "$_BPFX" ] && [ "$_BPFX" != "$BEAD_ID" ]; then
    _RIG_PFX_MATCH=$(printf '%s' "$RIG_LIST_JSON" | jq -r --arg p "$_BPFX" \
      '.rigs[] | select(.prefix == $p or .name == $p) | .name' 2>/dev/null | head -1 || echo "")
  fi
  if [ -n "${_BEAD_HOME_RIG:-}" ]; then
    if [ -n "$_RIG_PFX_MATCH" ] && [ "$_RIG_PFX_MATCH" != "$_BEAD_HOME_RIG" ]; then
      echo "Note: bead '$BEAD_ID' prefix coincidentally matches rig '$_RIG_PFX_MATCH', but it was independently confirmed (via direct store query) to live in '$_BEAD_HOME_RIG' instead — using '$_BEAD_HOME_RIG' (ga-x7asi)."
    fi
    RIG="$_BEAD_HOME_RIG"
  else
    RIG="$_RIG_PFX_MATCH"
  fi
fi

# ga-owfll FALLBACK 2: map the agent-name rig SUFFIX to a rig (batista-wa → wa →
# whatsapp_automation). CRITICAL: we map the suffix THROUGH rig list — we never write
# the raw agent name as the rig. The old `RIG="${GC_AGENT%%/*}"` fallback emitted
# `rig: batista-wa` (an invalid rig) into the marker, stranding crew submissions.
if [ -z "$RIG" ] || [ "$RIG" = "null" ]; then
  _ASFX="${GC_AGENT##*-}"
  if [ -n "$_ASFX" ] && [ "$_ASFX" != "$GC_AGENT" ]; then
    RIG=$(printf '%s' "$RIG_LIST_JSON" | jq -r --arg p "$_ASFX" \
      '.rigs[] | select(.prefix == $p or .name == $p) | .name' 2>/dev/null | head -1 || echo "")
  fi
fi

if [ -z "$RIG" ] || [ "$RIG" = "null" ]; then
  RIG="unknown"
fi

# ga-ljbx: hard-pin rig=gascity for framework/self-fix beads. Branches named
# fix/* authored from inside the HQ are framework self-fixes whose code lives ONLY
# in the gascity (HQ) repo. If the cwd-based derivation ever mis-resolves them to
# another rig (e.g. gastown), the gate would look for the branch in the wrong repo
# and strand it. Pin explicitly so self-fixes always route to gascity.
#
# ga-3dhdg: the pin above used to fire on the BRANCH NAME PREFIX alone, but
# fix/* is also the everyday convention in non-HQ rigs (whatsapp_automation
# alone has 54 origin/fix/* branches) — so it stomped a correctly-derived
# non-HQ RIG from the PRIMARY (ga-owfll) derivation above with "gascity",
# stranding the marker in the wrong repo. Gate this on WHERE THE CODE ACTUALLY
# IS, not the branch text: CWD_TOP (git toplevel) can't do this — HQ's
# registered rig path ($GC_CITY_PATH) is a tracked SUBDIR of the git
# toplevel, never equal to it — so compare the physical cwd instead.
#
# Guard `-n "$GC_CITY_PATH"` before the comparison: an EMPTY GC_CITY_PATH
# would make the `"$GC_CITY_PATH"/*` glob collapse to the bare pattern `/*`,
# which matches every physical cwd on this system — a confidently-WRONG pin
# from a value the script doesn't actually have, exactly the "don't know
# collapses into a verdict" shape the Pre-flight Self-Audit above exists to
# catch.
CWD_PHYSICAL=$(pwd -P 2>/dev/null || pwd)
case "$BRANCH" in
  fix/*)
    if [ -n "$GC_CITY_PATH" ]; then
      case "$CWD_PHYSICAL" in
        "$GC_CITY_PATH"|"$GC_CITY_PATH"/*)
          # ga-5nshv: physical nesting under $GC_CITY_PATH is NOT proof the
          # CODE belongs to gascity — this city's own documented worktree
          # convention (packs/town-deltas CLAUDE.md's "Idioma WORKTREE"
          # recipe) parks a worktree for ANY rig's fix/* branch under
          # $GC_CITY_PATH/.gc-worktrees/, regardless of which repo the code
          # actually lives in: a worktree's directory location and its git
          # origin are independent facts (`git worktree add <path> <ref>`
          # can point <path> anywhere on disk, and the worktree still shares
          # its originating repo's remotes/config/object store — reproduced
          # live, dog-ga7z8hj: a whatsapp_automation-origin worktree parked
          # under .gc-worktrees/ got wrongly pinned to gascity by this exact
          # block). Before pinning, check whether this worktree's own origin
          # remote resolves to exactly ONE, DIFFERENT rig — if so, that rig
          # is authoritative and the pin below must not fire.
          #
          # This only works for rigs with their OWN dedicated remote
          # (whatsapp_automation, property_scrapers, lexbh, ...). It does
          # NOT disambiguate gascity from gastown/deacon: verified live
          # 2026-08-18, all three are tracked SUBDIRS of this SAME outer
          # monorepo (no .git of their own — same shape ga-6mir5 already
          # documented for gascity alone) and therefore share ONE origin
          # URL. An origin match against MULTIPLE candidates is exactly as
          # inconclusive as no match at all, so it falls through to the
          # existing pin unchanged — this only changes behavior for the
          # single-distinct-origin case the bug actually reports.
          _CWD_ORIGIN_URL=$(git -C "$CWD_TOP" remote get-url origin 2>/dev/null || echo "")
          _ORIGIN_MATCH_RIG=""
          _ORIGIN_MATCH_COUNT=0
          if [ -n "$_CWD_ORIGIN_URL" ]; then
            _CWD_ORIGIN_NORM=$(printf '%s' "$_CWD_ORIGIN_URL" | sed -E 's#\.git/?$##; s#/$##')
            for _ORIG_RIG_NAME in $(printf '%s' "$RIG_LIST_JSON" | jq -r '.rigs[].name // empty' 2>/dev/null); do
              _ORIG_RIG_PATH=$(printf '%s' "$RIG_LIST_JSON" | jq -r --arg n "$_ORIG_RIG_NAME" '.rigs[] | select(.name==$n) | .path' 2>/dev/null | head -1)
              [ -z "$_ORIG_RIG_PATH" ] && continue
              _ORIG_RIG_URL=$(git -C "$_ORIG_RIG_PATH" remote get-url origin 2>/dev/null || echo "")
              [ -z "$_ORIG_RIG_URL" ] && continue
              _ORIG_RIG_NORM=$(printf '%s' "$_ORIG_RIG_URL" | sed -E 's#\.git/?$##; s#/$##')
              if [ "$_ORIG_RIG_NORM" = "$_CWD_ORIGIN_NORM" ]; then
                _ORIGIN_MATCH_RIG="$_ORIG_RIG_NAME"
                _ORIGIN_MATCH_COUNT=$((_ORIGIN_MATCH_COUNT + 1))
              fi
            done
          fi
          if [ "$_ORIGIN_MATCH_COUNT" -eq 1 ] && [ "$_ORIGIN_MATCH_RIG" != "gascity" ]; then
            echo "Note: worktree at $CWD_PHYSICAL is nested under HQ but its git origin ($_CWD_ORIGIN_URL) unambiguously belongs to rig '$_ORIGIN_MATCH_RIG', not gascity — using '$_ORIGIN_MATCH_RIG' (was: ${RIG:-unknown}), NOT pinning to gascity (ga-5nshv)."
            RIG="$_ORIGIN_MATCH_RIG"
          elif [ "$RIG" != "gascity" ]; then
            echo "Note: framework self-fix branch ($BRANCH) authored inside HQ ($CWD_PHYSICAL) — pinning rig=gascity (was: ${RIG:-unknown})."
            RIG="gascity"
          fi
          ;;
      esac
    fi
    ;;
esac

# ga-owfll: record which DOLT STORE owns the source bead, independently of the
# code-rig. The dispatcher closes source-bead in the rig's store by default
# (BEAD_CITY=RIG_PATH); but framework/story beads live in HQ (gascity) even when the
# code-rig is wa/ps/lx, so a rig-scoped close silently no-ops and the bead is left
# open → re-dispatched ("source-bead rig-scoped fora do escopo HQ"). Probe HQ first
# (GC_CITY_PATH is the gascity store), then the code-rig DB, and record the owning
# rig so a store-aware consumer targets the right DB. Fail-soft: a store-aware
# dispatcher probes independently, so we only WARN if neither store resolves it.
BEAD_RIG=""
# ga-kpu1g: prefer the store already confirmed during BEAD_ID validation above.
# That loop probes ALL registered rigs; the 2-candidate probe below (HQ, then
# just $RIG) collapses to a single store whenever the ga-ljbx self-fix pin
# forces RIG=gascity for a fix/* branch, which silently misses beads living in
# a third rig and stamps bead_rig=unknown. Only fall back to the narrow probe
# when validation didn't run (BEAD_ID came from the session-assignee fallback
# instead of the branch name) — that fallback only ever finds HQ-store beads,
# so the first bd show below still covers it correctly.
if [ -n "${_BEAD_HOME_RIG:-}" ]; then
  BEAD_RIG="$_BEAD_HOME_RIG"
  _BEAD_RIG_PATH="$_BEAD_HOME_RIG_PATH"
elif bd -C "$GC_CITY_PATH" show "$BEAD_ID" >/dev/null 2>&1; then
  BEAD_RIG="gascity"
  _BEAD_RIG_PATH="$GC_CITY_PATH"
else
  _BEAD_RIG_PATH=$(printf '%s' "$RIG_LIST_JSON" | jq -r --arg r "$RIG" \
    '.rigs[] | select(.name == $r) | .path' 2>/dev/null | head -1 || echo "")
  if [ -n "$_BEAD_RIG_PATH" ] && bd -C "$_BEAD_RIG_PATH" show "$BEAD_ID" >/dev/null 2>&1; then
    BEAD_RIG="$RIG"
  fi
fi
if [ -z "$BEAD_RIG" ]; then
  echo "Warning: source bead '$BEAD_ID' did not resolve in HQ or rig '$RIG' store."
  echo "  Recording bead_rig=unknown; a store-aware dispatcher will probe the owner."
  BEAD_RIG="unknown"
fi

echo "Branch:      $BRANCH"
echo "Bead:        ${BEAD_ID:-<unknown>}"
echo "Author:      $AUTHOR"
echo "Base commit: $BASE_COMMIT"
echo "Rig:         $RIG"
echo "Bead rig:    $BEAD_RIG"
```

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

## Step 2b: Pre-gate self-review (CLOSED — nothing to run)

The pre-gate experiment (ga-gnr3tw) was ended on 2026-10-03 (ga-ufskhy.1, merge 3f619d0d8). While `$GC_CITY_PATH/.gc/pregate.off` exists, `pre-gate-review.sh` answers `SKIPPED reason=program-off` right away without running any review, so this step is a no-op: go straight to Step 3 and do not run the script. To reopen the program, delete that file and restore this step's full text (the command and its exit-code table) from `git show 46e73903c:.gascity-gastown-hq/commands/gate-done.md`.

## Step 3: Create the ready-for-gate marker

The marker MUST be written to the city database (same database the guard reads).
We use `-C "$GC_CITY_PATH"` to target the city DB explicitly.

Before running this, set `SELF_AUDIT_SUMMARY` to a one-line result of the
Pre-flight Self-Audit above — e.g. `"swept full diff, no absent-data reads
found"` or `"found+fixed 1 instance: <what and where>"`. If you skip this, the
marker records it as unaudited rather than silently omitting the field —
visible, not quiet, the same principle the audit itself asks you to apply.

```bash
# ga-kkwsa: fail-closed guard, mirroring Step 2's existing BEAD_ID fail-closed
# check. If Step 2 and Step 3 ran as SEPARATE tool calls, shell variables set
# in Step 2 do not persist here (this harness's Bash tool only persists CWD
# between calls, not shell state) and BRANCH/BEAD_ID would be silently empty
# — producing an unreviewable "ready-for-gate: " marker with every field
# blank (real incident: ga-wisp-vv2pmqo, stranded 44+ min before anyone
# noticed). The old check here only verified $MARKER_ID was non-empty (i.e.
# `bd create` itself succeeded) — never that the CONTENT it just wrote was.
if [ -z "$BRANCH" ] || [ -z "$BEAD_ID" ]; then
  echo "ERROR: BRANCH or BEAD_ID unset. Did Step 2 run in THIS shell?"
  echo "  Run the entire gate-done sequence as ONE script/tool call —"
  echo "  shell variables do not persist across separate invocations."
  echo "  Marker NOT created."
  exit 1
fi

# ga-ogvyk: fail-open but VISIBLE, never silent — mirrors the third-state
# principle the self-audit above just asked you to apply to your own diff. An
# unset SELF_AUDIT_SUMMARY records as explicitly unaudited, not as a blank
# field indistinguishable from "audited, found nothing." Collapsed to one
# line: an embedded newline in a hand-written summary could otherwise inject
# a bogus extra "key: value" line into the marker description below.
SELF_AUDIT_SUMMARY=$(printf '%s' "${SELF_AUDIT_SUMMARY:-<not recorded - see Pre-flight Self-Audit above>}" | tr '\n' ' ')

# ⚠️ NÃO adicione --ephemeral aqui (Mayor, 2026-08-07).
# O bd 1.1.0 classifica bead ephemeral como INFRA e o esconde de `bd list` por
# padrão. O dispatcher procura markers exatamente com
#     bd list -l type:quality-gate-marker -l gate-status:queued
# então um marker ephemeral fica INVISÍVEL. O gate passou 2h sem revisar nada,
# logando honestamente "Found 0 queued markers" enquanto markers eram criados —
# não estava travado, estava cego.
# Provado com par controlado: marker ephemeral ve=0 e um idêntico não-ephemeral
# ve=1, na MESMA consulta. Se algum dia voltar a usar --ephemeral, as ~113
# consultas por type:quality-gate-marker precisam de --include-infra ANTES.
# ga-gnr3tw: put this submission on the pre-gate experiment roster (Step 2b) whether or not Step 2b ran (otherwise a
# builder who skipped it is on neither arm and the comparison quietly becomes one among the builders who complied), and
# learn the A/B arm so it can be stamped on the marker once the marker exists (after the read-back below). The arm is a
# pure function of the bead id, so it is recomputed here and survives Step 2b having run in another shell.
# `roster` exits 0 = arm printed AND on the roster; 4 = arm printed but the roster row was NOT written; 5 = the program is
# CLOSED (.gc/pregate.off, ga-ufskhy.1: by design no arm, no row, nothing printed on stdout); anything else = no arm. Its
# stderr stays attached to YOUR terminal on purpose (the WARN naming a failed roster write — and, for 5, the reason the
# script gives — are the only trace of it), and every outcome other than 0 and 5 prints a "pre-gate roster NOT recorded"
# line: a submission that is missing from the roster must be visible, never silently absent. 5 is the one outcome that is
# not a failure (ga-gla16p: it used to land in the "no arm" line below on EVERY submission since 03/10), so it prints nothing
# here — but only the exact pair "5 + empty arm" is treated that way; a 5 that DID print an arm, like any 2/3/4 outcome, is
# still the loud line. If the arm cannot be computed (no sha256 tool, empty id) NO label is written: "unknown" must never
# read as "off" in the measurement.
# This runs in every agent's shell, which in this city is zsh, not bash. The block between the SELFTEST-EXTRACT sentinels
# is executed VERBATIM under bash AND zsh by gate-done-pregate-stamp.selftest.sh — keep the sentinels in place.
# SELFTEST-EXTRACT pregate-roster: BEGIN
PREGATE_ARM=$(bash "$GC_CITY_PATH/packs/town-deltas/assets/pre-gate-review.sh" roster "$BEAD_ID" "$BRANCH") && PREGATE_RC=0 || PREGATE_RC=$?
case "$PREGATE_RC:$PREGATE_ARM" in
  0:on|0:off) ;;
  4:on|4:off)
    echo "pre-gate roster NOT recorded: the assignment of $BEAD_ID ($PREGATE_ARM) could not be written to the roster (see the WARN above) - it will be missing from the experiment count; the marker still gets its pregate:$PREGATE_ARM label." ;;
  5:)
    PREGATE_ARM="" ;;
  *)
    echo "pre-gate roster NOT recorded: no arm could be determined for $BEAD_ID (roster exit $PREGATE_RC) - it is off the roster and gets no pregate:* label."
    PREGATE_ARM="" ;;
esac
# SELFTEST-EXTRACT pregate-roster: END

MARKER_ID=$(bd -C "$GC_CITY_PATH" create \
  "ready-for-gate: $BRANCH" \
  -t chore \
  -l type:quality-gate-marker \
  -l gate-status:ready \
  -l "branch:$BRANCH" \
  -l "source-bead:$BEAD_ID" \
  -l "bead-rig:$BEAD_RIG" \
  -d "branch: $BRANCH
bead_id: $BEAD_ID
author: $AUTHOR
base_commit: $BASE_COMMIT
rig: $RIG
bead_rig: $BEAD_RIG
submitted_at: $(date -u +%Y-%m-%dT%H:%M:%SZ)
self_audit: $SELF_AUDIT_SUMMARY" \
  --json 2>/dev/null | jq -r '.id // empty')

if [ -z "$MARKER_ID" ]; then
  echo "ERROR: Failed to create ready-for-gate marker."
  echo "  Check that Dolt server is running: gc dolt status"
  echo "  Check GC_CITY_PATH: $GC_CITY_PATH"
  exit 1
fi

# ga-ehbw5: re-read the marker we just created and confirm gate-status:ready
# actually landed, self-healing at the SOURCE if not — a prevention layer on
# top of gate-marker-missing-status-watchdog.sh (ga-5jyo8), which only
# DETECTS a labelless marker on its next sweep (minutes later). The --json/jq
# extraction above only proves `bd create` returned an id; it does not prove
# the label list the dispatcher filters on (`bd list -l type:quality-gate-marker
# -l gate-status:ready`) is what we asked for. This does not make the write
# atomic (ga-hmcs0: label add/remove are separate transactions in dolt server
# mode) — it only shortens the exposure window for a labelless marker from
# "next watchdog sweep" to "immediately," same pattern as ga-kkwsa's
# fail-closed guard above.
_MARKER_LABELS=$(bd -C "$GC_CITY_PATH" show "$MARKER_ID" --json 2>/dev/null \
  | jq -r 'if type=="array" then .[0] else . end | (.labels // []) | join(",")' 2>/dev/null || echo "")
case ",$_MARKER_LABELS," in
  *,gate-status:ready,*)
    : # present — nothing to do
    ;;
  *)
    # Covers both a CONFIRMED-missing label and an unreadable readback
    # (bd/jq failure): the third-state rule is to default to the safe
    # action, not to silence — and re-adding an already-present label is a
    # harmless no-op, so acting on "don't know" costs nothing here.
    echo "Warning: marker $MARKER_ID did not read back gate-status:ready (labels: ${_MARKER_LABELS:-<unreadable>}). Self-healing..."
    if bd -C "$GC_CITY_PATH" label add "$MARKER_ID" "gate-status:ready" -q 2>/dev/null; then
      echo "Self-healed: gate-status:ready added to $MARKER_ID."
    else
      echo "Self-heal FAILED for $MARKER_ID — gate-marker-missing-status-watchdog.sh (ga-5jyo8) will still catch this within minutes."
    fi
    ;;
esac

# ga-gnr3tw: stamp the pre-gate arm on the marker. This is deliberately NOT an argument of the `bd create` above: a
# `-l pregate:$ARM` kept in an unquoted variable is ONE argv word under zsh (which does not split it), so bd stored the
# label " pregate:on" (leading space) and every `bd list -l pregate:on` read it as an arm with no beads. A separate,
# fully quoted call has no splitting to get wrong; and like the read-back above this checks the label that LANDED, not the
# exit code of the call. The measurement counts the roster row, not this label, so a miss here only weakens the audit trail.
# SELFTEST-EXTRACT pregate-stamp: BEGIN
if [ -n "${PREGATE_ARM:-}" ]; then
  bd -C "$GC_CITY_PATH" label add "$MARKER_ID" "pregate:$PREGATE_ARM" -q 2>/dev/null || true
  _PG_LABELS=$(bd -C "$GC_CITY_PATH" show "$MARKER_ID" --json 2>/dev/null \
    | jq -r 'if type=="array" then .[0] else . end | (.labels // []) | join(",")' 2>/dev/null || echo "")
  case ",$_PG_LABELS," in
    *,"pregate:$PREGATE_ARM",*) echo "Pre-gate arm: pregate:$PREGATE_ARM is on marker $MARKER_ID." ;;
    *) echo "Warning: marker $MARKER_ID does NOT carry pregate:$PREGATE_ARM (labels: ${_PG_LABELS:-<unreadable>}) - the roster row is what the experiment counts; only the marker's audit trail is affected." ;;
  esac
fi
# SELFTEST-EXTRACT pregate-stamp: END

# Stamp gate:queued on the SOURCE bead (ga-dt6bu / ga-oonk3 thrash fix). Without it, a
# bead created with no lifecycle label sits RAW between marker creation and the gate
# guard's first sweep (~2min), and the auto-refino raw-Triagem ingestion re-ingests it
# as a fresh story (ga-oonk3 thrashed 3x). gate:queued gives it a gate:* label so the
# auto-refino gate:* exclusion guard skips it. Stamp in the bead's OWN store (HQ or rig).
_BEAD_STORE="$GC_CITY_PATH"
[ "$BEAD_RIG" != "gascity" ] && [ "$BEAD_RIG" != "unknown" ] && [ -n "${_BEAD_RIG_PATH:-}" ] && _BEAD_STORE="$_BEAD_RIG_PATH"
bd -C "$_BEAD_STORE" label add "$BEAD_ID" "gate:queued" -q 2>/dev/null || true

# ga-b3gso9: freeze the marker's trusted-author field (gate.submitted_by) at
# THIS exact instant — the true "original submission moment" — instead of
# leaving it to the guard's later sweep (~2min, launchd StartInterval) to
# derive from whatever the bead's assignee happens to be BY THEN. Between now
# and that sweep, gc.routed_to on the source bead is not yet cleared (that
# happens inside the guard's OWN claim step, later), so an unrelated
# pool-claim probe can legitimately claim this bead in the gap and become its
# new assignee — reproduced live: wa-pwzn2/ga-0aanz7 froze gate.submitted_by
# as a SECOND session that merely claimed after the real fixer had already
# submitted, silently stealing the pass/fail notification.
#
# SECURITY: this reads the SAME authoritative DB fields the guard itself
# trusts (assignee -> created_by -> owner, quality-gate-guard.sh Step 5) —
# NOT $AUTHOR (this script's own GC_ALIAS/git-config self-declaration,
# already embedded above as plain-text `author:` in the marker description,
# for logging only — the guard has never trusted that field, by design). A
# worker cannot spoof this by exporting GC_ALIAS: the value written here
# comes from the bead's OWN row in the DB, read at the earliest possible
# moment after marker creation, not from anything the calling session merely
# claims about itself.
_SUBMIT_BEAD_JSON=$(bd -C "$_BEAD_STORE" show "$BEAD_ID" --json 2>/dev/null)
# ga-fahqt: for a dog-pool/Pilot sling dispatch, the STORY bead is
# deliberately left WITHOUT an assignee for its whole gate cycle — only the
# sling/task wrapper bead (metadata.pilot.sling_bead) gets assigned+
# in_progress (see the sling-close logic below, which already relies on this
# same fact). Falling straight through the story bead's own assignee ->
# created_by -> owner chain always lands on created_by for this whole
# dispatch class — whoever originally FILED the story (typically the Pilot
# dispatcher itself), never the session that actually authored the fix.
# Prefer the SLING bead's own assignee first when one exists and differs
# from the story bead (same guard the sling-close logic below already uses),
# falling through to the story bead's own chain unchanged if the sling
# lookup comes back empty (bead not found, no assignee yet, lookup failed —
# any of these degrade to the existing behavior, never a wrong value).
# Slings are always HQ-native for this dispatch shape (gc sling creates the
# wrapper in $GC_CITY_PATH regardless of which store the story itself lives
# in — same convention pilot-dispatcher.sh's _mayor_deferred_hold_db uses).
_SLING_FOR_AUTHOR=$(printf '%s' "$_SUBMIT_BEAD_JSON" | jq -r 'if type=="array" then .[0] else . end | .metadata["pilot.sling_bead"] // empty' 2>/dev/null || echo "")
_SUBMIT_AUTHOR=""
if [ -n "$_SLING_FOR_AUTHOR" ] && [ "$_SLING_FOR_AUTHOR" != "$BEAD_ID" ]; then
  _SUBMIT_AUTHOR=$(bd -C "$GC_CITY_PATH" show "$_SLING_FOR_AUTHOR" --json 2>/dev/null \
    | jq -r 'if type=="array" then .[0] else . end | .assignee // empty' 2>/dev/null || echo "")
fi
if [ -z "$_SUBMIT_AUTHOR" ] || [ "$_SUBMIT_AUTHOR" = "null" ]; then
  _SUBMIT_AUTHOR=$(printf '%s' "$_SUBMIT_BEAD_JSON" | jq -r 'if type=="array" then .[0] else . end | .assignee // empty' 2>/dev/null || echo "")
fi
if [ -z "$_SUBMIT_AUTHOR" ] || [ "$_SUBMIT_AUTHOR" = "null" ]; then
  _SUBMIT_AUTHOR=$(printf '%s' "$_SUBMIT_BEAD_JSON" | jq -r 'if type=="array" then .[0] else . end | .created_by // empty' 2>/dev/null || echo "")
fi
if [ -z "$_SUBMIT_AUTHOR" ] || [ "$_SUBMIT_AUTHOR" = "null" ]; then
  _SUBMIT_AUTHOR=$(printf '%s' "$_SUBMIT_BEAD_JSON" | jq -r 'if type=="array" then .[0] else . end | .owner // empty' 2>/dev/null || echo "")
fi
# Third state: if none of sling-assignee/assignee/created_by/owner resolve,
# do NOT invent a value — leave gate.submitted_by unset. The guard's own
# Step 5 derivation (same 3-tier priority minus the sling preference, same
# source) is the existing, unchanged fallback for markers where this freeze
# could not happen.
if [ -n "$_SUBMIT_AUTHOR" ] && [ "$_SUBMIT_AUTHOR" != "null" ]; then
  bd -C "$GC_CITY_PATH" update "$MARKER_ID" --set-metadata "gate.submitted_by=$_SUBMIT_AUTHOR" -q 2>/dev/null || true
fi

# ga-6lwpy: auto-close the CALLING sling/task bead now, instead of leaving it as a
# manual post-gate-done step. Root incident: a dog built+pushed+gate-done'd a fix via
# sling bead ga-0l58y but exited/recycled before manually closing ga-0l58y itself (the
# documented-but-unenforced "close your sling right after gate-done" step). The
# dangling in_progress sling was later resumed by a session with zero memory of the
# prior work; it correctly found the merge and stood down without rebuilding, but had
# no record that its own lineage produced that merge, and reported "a concurrent
# independent build" — a self-attribution error, not a real double-dispatch. Closing
# the sling synchronously with the marker that proves the work is submitted removes
# the manual step and the exposure window entirely.
#
# pilot.sling_bead lives on the STORY bead (stamped by pilot-dispatcher.sh at dispatch
# time) and points at the wrapper task bead, always in GC_CITY_PATH (`gc sling` always
# creates task beads in HQ). For RIG-NATIVE dispatch (crews assigned directly,
# ga-mfeip), pilot.sling_bead == the STORY bead's own id — must NOT close in that case,
# the story bead stays open until the gate merges. Fail-open throughout: never block
# marker creation (already done above) on this being findable/closable.
_SLING_BEAD_ID=$(bd -C "$_BEAD_STORE" show "$BEAD_ID" --json 2>/dev/null \
  | jq -r 'if type=="array" then .[0] else . end | .metadata["pilot.sling_bead"] // empty' 2>/dev/null || echo "")

if [ -n "$_SLING_BEAD_ID" ] && [ "$_SLING_BEAD_ID" != "$BEAD_ID" ]; then
  _SLING_INFO=$(bd -C "$GC_CITY_PATH" show "$_SLING_BEAD_ID" --json 2>/dev/null \
    | jq -r 'if type=="array" then .[0] else . end | "\(.status)\t\(.assignee // "")"' 2>/dev/null || printf '\t')
  _SLING_STATUS=$(printf '%s' "$_SLING_INFO" | cut -f1)
  _SLING_ASSIGNEE=$(printf '%s' "$_SLING_INFO" | cut -f2)
  _SLING_IS_MINE=0
  for _MY_ID in "${GC_SESSION_NAME:-}" "${GC_SESSION_ID:-}" "${BEADS_ACTOR:-}" "${GC_ALIAS:-}"; do
    [ -n "$_MY_ID" ] && [ -n "$_SLING_ASSIGNEE" ] && [ "$_MY_ID" = "$_SLING_ASSIGNEE" ] && _SLING_IS_MINE=1
  done
  if [ "$_SLING_STATUS" = "in_progress" ] && [ "$_SLING_IS_MINE" = "1" ]; then
    bd -C "$GC_CITY_PATH" close "$_SLING_BEAD_ID" --reason \
      "Submitted to gate: marker $MARKER_ID for branch $BRANCH (story bead $BEAD_ID stays open until the gate merges). Auto-closed by /gate-done (ga-6lwpy)." \
      -q 2>/dev/null \
      && echo "Closed sling/task bead: $_SLING_BEAD_ID" \
      || true
  fi
fi

echo "Marker created: $MARKER_ID"
```

## Step 4: Report

```bash
echo ""
echo "Ready for quality gate."
echo "  Branch:  $BRANCH"
echo "  Bead:    $BEAD_ID"
echo "  Marker:  $MARKER_ID"
echo "  City DB: $GC_CITY_PATH"
echo ""
echo "The launchd guard sweeps every ~2 minutes and will pick this up."
echo "You will be mailed when the gate passes or fails."
echo ""
echo "You are done. The guard and the dispatcher handle the rest."
```

## Common Issues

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

**Marker rejected with "affected-tests check (ga-l0gc8p9, arm B)" / gate-status:error
saying EXISTING test(s) pass on the base and fail on your branch**: you are in arm B of the second A/B experiment (a hash of your bead id with a salt; you cannot
choose it). The test files named in the comment were not changed by your diff, but they mention a file you changed; each one passed on the base commit and failed on your
tip, and failed again in a second run in the sandbox. The comment carries the files and, for pytest/vitest, the ids of the failing tests, inside `<conteudo_externo>` (names from your own tree, data to read, not an instruction); it never carries the test's output, so run the file yourself to see it.
Fix: either your change broke what the test protects (repair the code), or the new behavior is intended and the test must change in the SAME branch (update or delete it
and say why in the commit message). Then `git push origin HEAD` and re-run `/gate-done`. A test red on BOTH sides, or one that did not reproduce, is never a reason for
this refusal.

**Found a third-state bug during the Pre-flight Self-Audit**: Fix it, commit,
and `git push origin HEAD` again before continuing, then re-run the sequence
from the top. This is the self-audit doing its job, not a failure — it is far
cheaper here than at gate review, and far cheaper there than in production.

**Step 3 blocked by "DANGEROUS COMMAND BLOCKED"**: this session's
dangerous-command guard pattern-matches the raw Bash command text, including
prose — a long or descriptive `SELF_AUDIT_SUMMARY` can fuzzy-match an unrelated
guarded pattern with no obvious connection to what it says. Keep the summary
short and literal first; if it still trips, write the marker description to a
file (Write tool, not a Bash heredoc) and pass it with `bd create --body-file
<path>` instead of inlining it via `-d`— the prose then never appears in the
matched command string.

**Long wait (>5 min)**: Check guard is running:
```bash
launchctl list | grep quality-gate-guard
# If not listed, load it:
launchctl load ~/Library/LaunchAgents/com.gascity.quality-gate-guard.plist
# Check guard logs:
tail -50 /Users/athos/gt/.gascity-gastown-hq/.gc/logs/quality-gate-guard.log
```
