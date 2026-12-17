#!/usr/bin/env bash
# gate-run-create-continue.selftest.sh (ga-gn8qv3eg.1, item 1; parent ga-gn8qv3eg, same family as ga-8e6mgg1)
#
# BUG: Step 6 of the dispatcher, when the gate-run bead cannot be created, puts the marker back (ready, or error when the cap of ga-8e6mgg1 parks it)
# and then `exit 1`: it ends the WHOLE sweep on that one marker. Every other path that cannot use the marker it picked (the two live-sibling yields) hands
# the sweep to gate_continue_or_exit, which tries the NEXT queued marker in the same sweep (ga-991au); Step 6 did not, so one marker whose create fails
# is the head of the line in every sweep until the cap parks it, and the markers behind it wait those sweeps for nothing.
#
# Pinned on the LIVE Step 6 block and the LIVE gate_continue_or_exit, both extracted from the dispatcher (the helpers of ga-8e6mgg1 too):
#   A. rounds left, the create fails          -> the marker is put back to ready FIRST, then the sweep goes on to the next round (a fresh process, the
#                                                round counter up by one); Step 7 is never reached; the marker is never left gate-status:queued (that is
#                                                what lets the next round skip it: Step 0b selects only gate-status:queued).
#   B. rounds left, the cap parks the marker  -> the same, with the marker at gate-status:error.
#   C. the round budget is spent              -> the sweep ENDS, non-zero (it ended on a failure, which `exit 1` said and a bare `exit 0` would not),
#                                                and the log names why.
#   D. the id is the word "unknown"           -> same as A.
#   E. a create that works                    -> falls through to Step 7, nothing continues, nothing is put back.
#   F. the other callers of gate_continue_or_exit (the live-sibling yields) end an exhausted sweep with rc 0, as before.
#
# Usage: bash gate-run-create-continue.selftest.sh        GATE_CONT_DISPATCHER=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_CONT_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()  { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }
has() { case "$3" in *"$4"*) ok "$1 $2" ;; *) bad "$1 $2: [$4] is not in [$3]" ;; esac; }
hasnt() { case "$3" in *"$4"*) bad "$1 $2: [$4] is in [$3]" ;; *) ok "$1 $2" ;; esac; }
# before <text> <first> <second> -> 0 when <first> occurs and <second> occurs after it
before() { local pre="${1%%"$2"*}"; [ "$pre" != "$1" ] && case "${1#"$pre$2"}" in *"$3"*) return 0 ;; esac; return 1; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
echo "== gate-run-create-continue.selftest (ga-gn8qv3eg.1 item 1) =="

S6_BLOCK="$(sed -n '/^# ── Step 6: Create gate-run tracking bead/,/^log "Gate-run bead: \$GATE_RUN_ID"$/p' "$DISPATCHER")"
[ -n "$S6_BLOCK" ] || { echo "FATAL: could not locate Step 6 (gate-run bead) in the dispatcher"; exit 1; }
HELPERS="$(sed -n '/^# SELFTEST-EXTRACT gate-run-create-cap: BEGIN/,/^# SELFTEST-EXTRACT gate-run-create-cap: END/p' "$DISPATCHER")"
[ -n "$HELPERS" ] || { echo "FATAL: could not locate the gate-run-create-cap helpers in the dispatcher"; exit 1; }
# the real function, from its first line to the first line that is just `}`
REAL_CONT="$(awk '/^gate_continue_or_exit\(\) \{/ {p=1} p {print} p && /^\}/ {exit}' "$DISPATCHER")"
[ -n "$REAL_CONT" ] || { echo "FATAL: could not locate gate_continue_or_exit in the dispatcher"; exit 1; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-runcont.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$ROOT"' EXIT
printf '%s\n' "$S6_BLOCK" > "$ROOT/s6.sh"
printf '%s\n' "$HELPERS" > "$ROOT/helpers.sh"
printf '%s\n' "$REAL_CONT" > "$ROOT/cont.sh"

# The harness: the dispatcher's own shell options; every collaborator is a stub except gate_continue_or_exit, which is the real one.
# That function ends in `exec bash "$0"`: the harness is its own next round, and says so (@@NEXT_ROUND) instead of running Step 6 again.
cat > "$ROOT/harness.sh" <<'HARNESS'
set -euo pipefail
if [ "${GATE_ADMIT_ROUND:-0}" != "${H_START_ROUND:-0}" ]; then echo "@@NEXT_ROUND GATE_ADMIT_ROUND=$GATE_ADMIT_ROUND"; exit 0; fi
GC_CITY="$T/city"; mkdir -p "$GC_CITY/.gc/runtime"
EV="$T/events.log"
log()  { echo "LOG: $*"; }
warn() { echo "WARN: $*"; }
err()  { echo "ERR: $*"; }
gate_bd_create_id() { GATE_BD_CREATED_ID="${STUB_CREATED_ID:-}"; echo "create:$1" >> "$EV"; [ -n "$GATE_BD_CREATED_ID" ]; }
gate_status_transition() { echo "transition:$1:$2" >> "$EV"; echo "TRANSITION $1 $2"; }
set_gate_status() { echo "set_gate_status:$1:$2" >> "$EV"; }
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  case "${1:-}" in
    show)
      touch "$T/labels.$2"
      jq -n --arg id "$2" --rawfile l "$T/labels.$2" '[{id: $id, labels: ($l | split("\n") | map(select(length > 0)))}]' ;;
    label)
      touch "$T/labels.$3"
      case "$2" in
        add)    grep -qxF -- "$4" "$T/labels.$3" || echo "$4" >> "$T/labels.$3" ;;
        remove) grep -vxF -- "$4" "$T/labels.$3" > "$T/labels.$3.new" || true; mv "$T/labels.$3.new" "$T/labels.$3" ;;
      esac ;;
    comment) echo "comment:$2:$3" >> "$EV" ;;
    *) echo "bd:$*" >> "$EV" ;;
  esac
  return 0
}
BRANCH="fix/x"; BEAD_ID="ga-src1"; AUTHOR="a"; RIG="gascity"; BEAD_RIG="gascity"; TIER="code"; GATE_LANE="full"
REQUIRED_REVIEWERS=3; BRANCH_SHA="deadbeef"; MARKER_ID="ga-mark1"; VERDICT_TIMEOUT_MINUTES=22
GATE_LOCK_TOKEN="tok"; GATE_ADMITS_DONE=0; GATE_MAX_ADMITS_PER_SWEEP=3
GATE_ADMIT_ROUND="${GATE_ADMIT_ROUND:-0}"; GATE_MAX_ROUNDS_PER_SWEEP="${GATE_MAX_ROUNDS_PER_SWEEP:-6}"
touch "$T/labels.$MARKER_ID"
MARKER=$(jq -nc --arg id "$MARKER_ID" --rawfile l "$T/labels.$MARKER_ID" '{id: $id, labels: ($l | split("\n") | map(select(length > 0)))}')
. "$BLK/helpers.sh"
. "$BLK/cont.sh"
. "$BLK/s6.sh"
echo "@@STEP7_REACHED GATE_RUN_ID=$GATE_RUN_ID"
HARNESS

# the real gate_continue_or_exit on its own, the way the live-sibling yields call it
cat > "$ROOT/fn.sh" <<'FN'
set -euo pipefail
if [ "${GATE_ADMIT_ROUND:-0}" != "${H_START_ROUND:-0}" ]; then echo "@@NEXT_ROUND GATE_ADMIT_ROUND=$GATE_ADMIT_ROUND"; exit 0; fi
log() { echo "LOG: $*"; }
GATE_LOCK_TOKEN="tok"; GATE_ADMITS_DONE=0; GATE_MAX_ADMITS_PER_SWEEP=3
GATE_ADMIT_ROUND="${GATE_ADMIT_ROUND:-0}"; GATE_MAX_ROUNDS_PER_SWEEP="${GATE_MAX_ROUNDS_PER_SWEEP:-6}"
. "$BLK/cont.sh"
gate_continue_or_exit "live-sibling"
echo "@@RETURNED"
FN

new_scenario() { rm -rf "$ROOT/t"; mkdir -p "$ROOT/t/city/.gc/runtime"; : > "$ROOT/t/events.log"; unset GATE_RUN_CREATE_MAX_ATTEMPTS; }
STAMP() { printf '%s' "$ROOT/t/city/.gc/runtime/gate-run-create-last-ok"; }
stamp_fresh() { : > "$(STAMP)"; }
# run_case <created id the stub hands back ("" = the create fails)> <the round this process is in> <rounds per sweep> -> OUT, RC, EVT
run_case() {
  : > "$ROOT/t/events.log"
  OUT=$(T="$ROOT/t" BLK="$ROOT" STUB_CREATED_ID="$1" H_START_ROUND="$2" GATE_ADMIT_ROUND="$2" GATE_MAX_ROUNDS_PER_SWEEP="$3" bash "$ROOT/harness.sh" 2>&1); RC=$?
  EVT=$(cat "$ROOT/t/events.log" 2>/dev/null || true)
}

echo "A. rounds left, the create fails: the sweep goes on to the next marker"
new_scenario
run_case "" 0 6
has A "the marker is put back to ready" "$EVT" "transition:ga-mark1:ready"
hasnt A "the marker is never left queued (Step 0b would pick it again)" "$EVT" "transition:ga-mark1:queued"
has A "the sweep goes on: a next round starts" "$OUT" "@@NEXT_ROUND GATE_ADMIT_ROUND=1"
before "$OUT" "TRANSITION ga-mark1 ready" "@@NEXT_ROUND" && ok "A the marker is put back BEFORE the next round starts" || bad "A the marker is not put back before the next round starts: [$OUT]"
hasnt A "Step 7 is never reached" "$OUT" "@@STEP7_REACHED"
has A "the log names why the sweep went on" "$OUT" "gate-run-create-failed"
eq A "the whole chain ends rc" "$RC" "0"

echo "B. rounds left, the cap parks the marker: same, at gate-status:error"
new_scenario; stamp_fresh
printf 'gate:run-create-fail-count:4\n' > "$ROOT/t/labels.ga-mark1"
run_case "" 0 6
has B "the marker is parked at error" "$EVT" "transition:ga-mark1:error"
hasnt B "not put back to ready" "$EVT" "transition:ga-mark1:ready"
hasnt B "never left queued" "$EVT" "transition:ga-mark1:queued"
has B "the sweep goes on" "$OUT" "@@NEXT_ROUND GATE_ADMIT_ROUND=1"
before "$OUT" "TRANSITION ga-mark1 error" "@@NEXT_ROUND" && ok "B the marker is parked BEFORE the next round starts" || bad "B the marker is not parked before the next round starts: [$OUT]"
hasnt B "Step 7 is never reached" "$OUT" "@@STEP7_REACHED"

echo "C. the round budget is spent: the sweep ends on the failure"
new_scenario
run_case "" 5 6
has C "the marker is put back to ready" "$EVT" "transition:ga-mark1:ready"
hasnt C "no next round" "$OUT" "@@NEXT_ROUND"
hasnt C "Step 7 is never reached" "$OUT" "@@STEP7_REACHED"
[ "$RC" -ne 0 ] && ok "C the sweep ends non-zero (rc=$RC): it ended on a failure" || bad "C the sweep ended with rc=0: a sweep that gave up on a failed create reports success"
has C "the log names why" "$OUT" "gate-run-create-failed"

echo "D. the 'id' is the word unknown"
new_scenario
run_case "unknown" 0 6
has D "the marker is put back to ready" "$EVT" "transition:ga-mark1:ready"
has D "the sweep goes on" "$OUT" "@@NEXT_ROUND GATE_ADMIT_ROUND=1"
hasnt D "Step 7 is never reached" "$OUT" "@@STEP7_REACHED"

echo "E. a create that works"
new_scenario
run_case "ga-run42" 0 6
has E "falls through to Step 7 with the id" "$OUT" "@@STEP7_REACHED GATE_RUN_ID=ga-run42"
hasnt E "nothing continues" "$OUT" "@@NEXT_ROUND"
hasnt E "the marker is left alone" "$EVT" "transition:"
eq E "rc" "$RC" "0"

echo "F. the live-sibling callers of gate_continue_or_exit are unchanged"
new_scenario
OUT=$(T="$ROOT/t" BLK="$ROOT" H_START_ROUND=5 GATE_ADMIT_ROUND=5 GATE_MAX_ROUNDS_PER_SWEEP=6 bash "$ROOT/fn.sh" 2>&1); RC=$?
eq F "an exhausted sweep ends rc" "$RC" "0"
hasnt F "it never returns to its caller" "$OUT" "@@RETURNED"
new_scenario
OUT=$(T="$ROOT/t" BLK="$ROOT" H_START_ROUND=0 GATE_ADMIT_ROUND=0 GATE_MAX_ROUNDS_PER_SWEEP=6 bash "$ROOT/fn.sh" 2>&1); RC=$?
has F "rounds left: the next round starts" "$OUT" "@@NEXT_ROUND GATE_ADMIT_ROUND=1"
eq F "and the chain ends rc" "$RC" "0"

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
