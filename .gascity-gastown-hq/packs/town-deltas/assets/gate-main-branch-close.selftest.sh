#!/usr/bin/env bash
# gate-main-branch-close.selftest.sh — Prove the gate-main-close fix (ga-mxhf6 update).
#
# PROBLEM: gastown.dog pool commits HQ infra directly to main and runs /gate-done,
# creating a `ready-for-gate: main` marker (branch=main). The old ga-mxhf6 guard
# set gate-status:error and LEFT the marker open forever — accumulating 7 error
# markers per ~2 hours, rendering as "erro no gate" / "gate parado" in the painel
# even when the gate was healthy.
#
# FIX (gate-main-close): branch=main/master markers are UN-FIXABLE by re-submit
# (you cannot make main not-main). The guard now CLOSES them cleanly (exit 0)
# instead of setting gate-status:error. Closed markers don't render as gate-error.
# Other validation failures (bad bead_id, bad rig) ARE re-submittable and still
# → gate-status:error (open, visible for human action).
#
# This harness is a DRIFT-GUARD: it verifies the live source carries the fix and
# distinguishes the two code paths via grep assertions.
#
# Exit 0 iff every assertion holds.

set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"

PASS=0
FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

if [ ! -f "$GUARD" ]; then
  echo "FATAL: guard not found at $GUARD"
  exit 1
fi

# Syntax check before any assertion.
bash -n "$GUARD" \
  && ok "guard passes bash -n syntax check" \
  || { bad "guard has syntax errors — cannot proceed"; exit 1; }

echo "── 1. branch=main/master path: CLOSES cleanly (not error) ──"

# The fix: branch=main exits with exit 0 (not 1) and calls bd close.
# Verified by checking structural markers in the source:
#   (a) guard detects main/master with the correct condition
#   (b) guard calls bd close on the marker for this case
#   (c) guard exits 0 (clean, not error) — distinct from VALIDATION_OK=false path (exit 1)
#   (d) guard does NOT set gate-status:error for branch=main
grep -qE '"main"\s*\]\s*\|\|\s*\[\s*"\$BRANCH"\s*=\s*"master"' "$GUARD" \
  && ok "guard checks branch=main/master with correct condition" \
  || bad "guard missing branch=main/master condition (gate-main-close reverted?)"

grep -q 'close "\$MARKER_ID"' "$GUARD" \
  && ok "guard closes the marker for main/master (bd close called)" \
  || bad "guard does NOT call bd close for branch=main — painel noise not fixed"

grep -q 'gate-main-close' "$GUARD" \
  && ok "guard carries 'gate-main-close' tag in log/comment (traceability)" \
  || bad "guard missing 'gate-main-close' tag"

grep -q 'not gate-reviewable' "$GUARD" \
  && ok "guard comment explains marker is not gate-reviewable" \
  || bad "guard missing 'not gate-reviewable' explanation"

# The branch=main exit must be exit 0 (success/clean), NOT exit 1 (error).
# We verify by checking that `exit 0` appears INSIDE the main/master branch block,
# which is between the `ga-mxhf6 / gate-main-close` comment and the next validation check.
MAINCLOSE_LINE=$(grep -n 'gate-main-close: marker' "$GUARD" | head -1 | cut -d: -f1)
EXIT0_NEAR=$(awk "NR>=$((MAINCLOSE_LINE-2)) && NR<=$((MAINCLOSE_LINE+3))" "$GUARD" | grep -c 'exit 0' || true)
if [ "${EXIT0_NEAR:-0}" -ge 1 ]; then
  ok "guard exits 0 after gate-main-close log (clean exit, not error)"
else
  bad "guard exit after gate-main-close is NOT exit 0 — check the fix"
fi

echo "── 2. other validation failures: gate-status:error STAYS (re-submittable) ──"

# The VALIDATION_OK=false path (bad bead_id / bad rig) must still call set_gate_status error.
grep -q 'set_gate_status "\$MARKER_ID" "error"' "$GUARD" \
  && ok "guard still calls set_gate_status error for other validation failures" \
  || bad "guard LOST set_gate_status error call — other validation failures not handled"

# The generic validation error block must NOT close the marker.
# We check that 'close "$MARKER_ID"' does NOT appear in the VALIDATION_OK=false block.
# Probe: the VALIDATION_OK=false block ends with `exit 1`. Count bd-close calls that
# are NOT in the gate-main-close section (i.e., appear near `exit 1`, not `exit 0`).
# Simpler: verify that the VALIDATION_OK block comment (ga-jhyu) is still present and
# still says "do NOT close" — confirming the non-close invariant is documented.
grep -q 'do NOT close' "$GUARD" \
  && ok "guard VALIDATION_OK=false block preserves 'do NOT close' invariant comment" \
  || bad "guard missing 'do NOT close' comment — ga-jhyu invariant may be broken"

grep -q 'gate-status:error. Fix the marker fields and re-submit' "$GUARD" \
  && ok "guard error-block comment still says 'Fix the marker fields and re-submit'" \
  || bad "guard error-block comment changed — re-submit guidance may be missing"

echo "── 3. ordering: gate-main-close fires BEFORE VALIDATION_OK=false block ──"

MAINCLOSE_BLOCK=$(grep -n 'gate-main-close: marker' "$GUARD" | head -1 | cut -d: -f1)
VALIDFAIL_BLOCK=$(grep -n 'VALIDATION_OK.*=.*false.*]; then' "$GUARD" | grep -v "VALIDATION_OK=false$" | head -1 | cut -d: -f1)
if [ -n "$MAINCLOSE_BLOCK" ] && [ -n "$VALIDFAIL_BLOCK" ] && [ "$MAINCLOSE_BLOCK" -lt "$VALIDFAIL_BLOCK" ]; then
  ok "gate-main-close (L$MAINCLOSE_BLOCK) fires BEFORE VALIDATION_OK=false block (L$VALIDFAIL_BLOCK)"
else
  bad "ordering wrong: gate-main-close=${MAINCLOSE_BLOCK:-missing} VALIDATION_OK_block=${VALIDFAIL_BLOCK:-missing} — gate-main-close must come first"
fi

echo "── 4. dog-side guard: gate-done refuses to build a marker on main/master (ga-mxhf6) ──"

# The dog-side guard now EXISTS: Step 1 of scripts/gate-done.sh (the bash moved out of the command
# text there, ga-h92i9z3.2) refuses BRANCH=main/master before anything is pushed or created, so the
# guard in quality-gate-guard.sh above is the second line, not the only one. Asserted on the code
# (comments stripped), and only if the file is found: a missing script is a FAIL, not a skip — it
# used to say "skip" and pass, which let this check go vacuous.
GATE_DONE_SCRIPT="${GATE_DONE_SCRIPT:-$SELF_DIR/../../../scripts/gate-done.sh}"
if [ -f "$GATE_DONE_SCRIPT" ]; then
  # (set -e/pipefail: a grep that matches nothing must not abort the whole test silently — `|| true`, the asserts judge)
  GD_CODE=$(grep -vE '^[[:space:]]*#' "$GATE_DONE_SCRIPT" || true)
  # the refusal block: from the main/master test to its `fi`; must exit non-zero and say no marker.
  GD_REFUSE=$(printf '%s\n' "$GD_CODE" | awk '/\$BRANCH" = "main" \] \|\| \[ "\$BRANCH" = "master"/ { on=1 } on { print } on && /^fi$/ { exit }' || true)
  if [ -n "$GD_REFUSE" ] && printf '%s' "$GD_REFUSE" | grep -qE '^[[:space:]]*exit 1$' \
     && printf '%s' "$GD_REFUSE" | grep -q 'Marker NOT created'; then
    ok "gate-done.sh Step 1 refuses BRANCH=main/master (exit 1, 'Marker NOT created')"
  else
    bad "gate-done.sh has no main/master refusal with exit 1 — dog-side guard (ga-mxhf6) missing or reverted"
  fi
  # ordering: the refusal must come BEFORE the push (otherwise main would already be pushed).
  L_REFUSE=$(printf '%s\n' "$GD_CODE" | grep -n '"\$BRANCH" = "main"' | head -1 | cut -d: -f1 || true)
  L_PUSH=$(printf '%s\n' "$GD_CODE" | grep -n '^git push origin HEAD' | head -1 | cut -d: -f1 || true)
  if [ -n "$L_REFUSE" ] && [ -n "$L_PUSH" ] && [ "$L_REFUSE" -lt "$L_PUSH" ]; then
    ok "the main/master refusal (code line $L_REFUSE) comes before the push (code line $L_PUSH)"
  else
    bad "ordering wrong: refusal=${L_REFUSE:-missing} push=${L_PUSH:-missing} — the refusal must precede git push"
  fi
else
  bad "scripts/gate-done.sh not found at $GATE_DONE_SCRIPT — cannot verify the dog-side guard"
fi

echo ""
echo "──────────────────────────────────────────"
echo "  PASS=$PASS  FAIL=$FAIL"
if [ "$FAIL" -gt 0 ]; then echo "  RESULT: FAIL"; exit 1; fi
echo "  RESULT: PASS"; exit 0
