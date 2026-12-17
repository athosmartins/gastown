#!/usr/bin/env bash
# gate-run-create-cap.selftest.sh (ga-8e6mgg1, finding 2 of 2; parent ga-gn8qv3eg)
#
# BUG: Step 6 of the dispatcher, when the gate-run bead cannot be created, puts the marker back to gate-status:ready and ends the journey. The comment
# there said it out loud: "There is NO attempt cap here". A create that fails DETERMINISTICALLY for ONE marker (while other markers are admitted fine)
# then bounces ready → queued → dispatching → ready every sweep, re-running the guard's hard checks each time, and each pass re-writes guard_queued,
# so [READY-STALL] stays silent and gate-health-monitor's [GATE-NOMERGE] does not see it either (the others advance).
#
# The cap must not turn a Dolt BROWN-OUT into a mass parking (gate-status:error is not re-admitted by any sweep: a human flips each marker back).
# So the cap counts a failure only when there is positive proof that creates work for OTHERS right now (a stamp the successful creates leave,
# fresh within GATE_RUN_CREATE_OTHERS_OK_MINUTES); anything it cannot tell (no stamp, stale stamp, count unreadable, count write lost, garbage
# cap) is the old behaviour: requeue to ready, count nothing. A create that works clears the marker's streak, so only CONSECUTIVE failures count.
#
# Pinned on the LIVE Step 6 block extracted from the dispatcher, and on the helpers between the SELFTEST-EXTRACT gate-run-create-cap markers:
#   A. one marker's create keeps failing, others are admitted (fresh stamp) → failures 1-4 requeue to ready and write gate:run-create-fail-count:N;
#      the 5th parks the marker at gate-status:error with a comment, the journey ends non-zero. A 4-minute-old stamp still counts.
#   B. no proof that others are admitted (no stamp, or a stamp 6+ minutes old) → 8 failures never park and never write a counter (brown-out safe).
#   C. a create that works clears the marker's streak, leaves the stamp, and the streak restarts from 1 (4 more failures do not park).
#   D. cap off (GATE_RUN_CREATE_MAX_ATTEMPTS=0) and a garbage cap → never parks (the destructive side is the one that needs a valid knob).
#   E. count unreadable, or the counter write lost → requeue, never park (three states: counted / not counted / cannot know).
#
# Usage: bash gate-run-create-cap.selftest.sh        GATE_CAP_DISPATCHER=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_CAP_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()  { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }
has() { case "$3" in *"$4"*) ok "$1 $2" ;; *) bad "$1 $2: [$4] is not in [$3]" ;; esac; }
hasnt() { case "$3" in *"$4"*) bad "$1 $2: [$4] is in [$3]" ;; *) ok "$1 $2" ;; esac; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
echo "== gate-run-create-cap.selftest (ga-8e6mgg1 finding 2) =="

S6_BLOCK="$(sed -n '/^# ── Step 6: Create gate-run tracking bead/,/^log "Gate-run bead: \$GATE_RUN_ID"$/p' "$DISPATCHER")"
[ -n "$S6_BLOCK" ] || { echo "FATAL: could not locate Step 6 (gate-run bead) in the dispatcher"; exit 1; }
# vazio (the dispatcher has no such block: the code before the fix) → an empty helpers file; the scenarios then fail on what they measure, not on a missing file
HELPERS="$(sed -n '/^# SELFTEST-EXTRACT gate-run-create-cap: BEGIN/,/^# SELFTEST-EXTRACT gate-run-create-cap: END/p' "$DISPATCHER")"

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-runcap.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$ROOT"' EXIT
printf '%s\n' "$S6_BLOCK" > "$ROOT/s6.sh"
printf '%s\n' "$HELPERS" > "$ROOT/helpers.sh"

# The harness: the dispatcher's own shell options; every collaborator is a stub. `bd` keeps a label store per bead ($T/labels.<id>, one label a line).
cat > "$ROOT/harness.sh" <<'HARNESS'
set -euo pipefail
GC_CITY="$T/city"; mkdir -p "$GC_CITY/.gc/runtime"
EV="$T/events.log"
log()  { echo "LOG: $*"; }
warn() { echo "WARN: $*"; }
err()  { echo "ERR: $*"; }
gate_bd_create_id() { GATE_BD_CREATED_ID="${STUB_CREATED_ID:-}"; echo "create:$1" >> "$EV"; [ -n "$GATE_BD_CREATED_ID" ]; }
gate_status_transition() { echo "transition:$1:$2" >> "$EV"; }
set_gate_status() { echo "set_gate_status:$1:$2" >> "$EV"; }
# bd -C <dir> show <id> --json | label add|remove <id> <label> [-q] | comment <id> <text>
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  case "${1:-}" in
    show)
      [ "${STUB_SHOW_FAIL:-0}" = "1" ] && return 1
      touch "$T/labels.$2"
      jq -n --arg id "$2" --rawfile l "$T/labels.$2" '[{id: $id, labels: ($l | split("\n") | map(select(length > 0)))}]' ;;
    label)
      touch "$T/labels.$3"
      case "$2" in
        add)    [ "${STUB_LABEL_ADD_LOST:-0}" = "1" ] && return 0
                grep -qxF -- "$4" "$T/labels.$3" || echo "$4" >> "$T/labels.$3" ;;
        remove) grep -vxF -- "$4" "$T/labels.$3" > "$T/labels.$3.new" || true; mv "$T/labels.$3.new" "$T/labels.$3" ;;
      esac
      echo "bd-label:$2:$3:$4" >> "$EV" ;;
    comment) echo "comment:$2:$3" >> "$EV" ;;
    *) echo "bd:$*" >> "$EV" ;;
  esac
  return 0
}
# ga-gn8qv3eg.1: Step 6 hands the sweep to gate_continue_or_exit (gate-run-create-continue.selftest.sh pins that with the real function). Here the process just ends, non-zero, as the
# old `exit 1` did; without this stub the call would be "command not found" (rc 127) and the "ends non-zero" checks below would pass for the wrong reason.
gate_continue_or_exit() { echo "continue:$1:${2:-}" >> "$EV"; exit 1; }
BRANCH="fix/x"; BEAD_ID="ga-src1"; AUTHOR="a"; RIG="gascity"; BEAD_RIG="gascity"; TIER="code"; GATE_LANE="full"
REQUIRED_REVIEWERS=3; BRANCH_SHA="deadbeef"; MARKER_ID="ga-mark1"; VERDICT_TIMEOUT_MINUTES=22
touch "$T/labels.$MARKER_ID"
MARKER=$(jq -nc --arg id "$MARKER_ID" --rawfile l "$T/labels.$MARKER_ID" '{id: $id, labels: ($l | split("\n") | map(select(length > 0)))}')
. "$BLK/helpers.sh"
. "$BLK/s6.sh"
echo "@@STEP7_REACHED GATE_RUN_ID=$GATE_RUN_ID"
HARNESS

# new_scenario — a clean city: no label store, no stamp, no events.
new_scenario() { rm -rf "$ROOT/t"; mkdir -p "$ROOT/t/city/.gc/runtime"; : > "$ROOT/t/events.log"; unset STUB_SHOW_FAIL STUB_LABEL_ADD_LOST GATE_RUN_CREATE_MAX_ATTEMPTS; }
STAMP() { printf '%s' "$ROOT/t/city/.gc/runtime/gate-run-create-last-ok"; }
# stamp_age <seconds> — the stamp the successful creates leave, with that age. stamp_none removes it.
stamp_age() { : > "$(STAMP)"; python3 -I -c 'import os, sys, time; t = time.time() - float(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$(STAMP)" "$1"; }
stamp_none() { rm -f "$(STAMP)"; }
labels_of() { cat "$ROOT/t/labels.ga-mark1" 2>/dev/null || true; }
# run_case <created id the stub hands back ("" = the create fails>  → OUT, RC, EVT (this run's events only)
run_case() {
  : > "$ROOT/t/events.log"
  OUT=$(T="$ROOT/t" BLK="$ROOT" STUB_CREATED_ID="$1" bash "$ROOT/harness.sh" 2>&1); RC=$?
  EVT=$(cat "$ROOT/t/events.log" 2>/dev/null || true)
}

echo "A. one marker's create keeps failing while others are admitted"
new_scenario; stamp_age 60
for i in 1 2 3 4; do
  run_case ""
  has A "failure $i: the marker is requeued to ready" "$EVT" "transition:ga-mark1:ready"
  hasnt A "failure $i: not parked" "$EVT" "transition:ga-mark1:error"
  [ "$RC" -ne 0 ] && ok "A failure $i: the journey ends non-zero" || bad "A failure $i: the journey went on with rc=0"
  has A "failure $i: the sweep is handed to gate_continue_or_exit" "$EVT" "continue:gate-run-create-failed"
  has A "failure $i: the streak label says $i" "$(labels_of)" "gate:run-create-fail-count:$i"
done
run_case ""
has A "failure 5: the marker is parked at gate-status:error" "$EVT" "transition:ga-mark1:error"
hasnt A "failure 5: not put back to ready" "$EVT" "transition:ga-mark1:ready"
has A "failure 5: a comment says why" "$EVT" "comment:ga-mark1:"
[ "$RC" -ne 0 ] && ok "A failure 5: the journey ends non-zero" || bad "A failure 5: rc=0"
has A "failure 5: the sweep is handed to gate_continue_or_exit" "$EVT" "continue:gate-run-create-failed"
hasnt A "failure 5: Step 7 is never reached" "$OUT" "@@STEP7_REACHED"
new_scenario; stamp_age 240
run_case ""
has A "a 4-minute-old stamp still counts: the streak label is written" "$(labels_of)" "gate:run-create-fail-count:1"

echo "B. no proof that others are admitted: a brown-out never parks"
new_scenario; stamp_none
for i in 1 2 3 4 5 6 7 8; do run_case ""; done
hasnt B "8 failures, no stamp: never parked" "$EVT" "transition:ga-mark1:error"
has B "8 failures, no stamp: still requeued" "$EVT" "transition:ga-mark1:ready"
hasnt B "8 failures, no stamp: nothing counted" "$(labels_of)" "gate:run-create-fail-count"
new_scenario; stamp_age 360
for i in 1 2 3 4 5 6 7 8; do run_case ""; done
hasnt B "8 failures, 6-minute-old stamp: never parked" "$EVT" "transition:ga-mark1:error"
hasnt B "8 failures, 6-minute-old stamp: nothing counted" "$(labels_of)" "gate:run-create-fail-count"

echo "C. a create that works clears the streak and leaves the stamp"
new_scenario; stamp_none
printf 'gate:run-create-fail-count:3\nother-label\n' > "$ROOT/t/labels.ga-mark1"
run_case "ga-run1"
has C "falls through to Step 7 with the id" "$OUT" "@@STEP7_REACHED GATE_RUN_ID=ga-run1"
hasnt C "the streak label is gone" "$(labels_of)" "gate:run-create-fail-count"
has C "the other labels are untouched" "$(labels_of)" "other-label"
if [ -f "$(STAMP)" ] && [ -n "$(find "$(STAMP)" -mmin -1 -print 2>/dev/null)" ]; then ok "C the stamp is fresh"; else bad "C no fresh stamp left by the successful create"; fi
for i in 1 2 3 4; do run_case ""; done
hasnt C "4 failures after the success: not parked (the streak restarted)" "$EVT" "transition:ga-mark1:error"
has C "the streak is back at 4" "$(labels_of)" "gate:run-create-fail-count:4"

echo "D. cap off or garbage: never parks"
new_scenario; stamp_age 60; export GATE_RUN_CREATE_MAX_ATTEMPTS=0
for i in 1 2 3 4 5 6 7; do run_case ""; done
hasnt D "cap 0: never parked" "$EVT" "transition:ga-mark1:error"
hasnt D "cap 0: nothing counted" "$(labels_of)" "gate:run-create-fail-count"
new_scenario; stamp_age 60; export GATE_RUN_CREATE_MAX_ATTEMPTS=abc
for i in 1 2 3 4 5 6 7; do run_case ""; done
hasnt D "cap 'abc': never parked" "$EVT" "transition:ga-mark1:error"

echo "E. cannot tell → requeue, never park"
new_scenario; stamp_age 60
printf 'gate:run-create-fail-count:4\n' > "$ROOT/t/labels.ga-mark1"
export STUB_SHOW_FAIL=1
run_case ""
has E "count unreadable: requeued to ready" "$EVT" "transition:ga-mark1:ready"
hasnt E "count unreadable: not parked" "$EVT" "transition:ga-mark1:error"
hasnt E "count unreadable: no counter is written (it cannot be told from the live count)" "$EVT" "bd-label:add"
eq E "count unreadable: the streak label is left as it was" "$(cat "$ROOT/t/labels.ga-mark1")" "gate:run-create-fail-count:4"
new_scenario; stamp_age 60
printf 'gate:run-create-fail-count:2\n' > "$ROOT/t/labels.ga-mark1"
export STUB_LABEL_ADD_LOST=1
for i in 1 2 3 4 5 6; do run_case ""; done
hasnt E "counter write lost 6 times: never parked" "$EVT" "transition:ga-mark1:error"
has E "counter write lost: still requeued" "$EVT" "transition:ga-mark1:ready"

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
