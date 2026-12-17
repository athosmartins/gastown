#!/usr/bin/env bash
# gate-run-id-required.selftest.sh (ga-gn8qv3eg, item 3)
#
# BUG (live, 15/12 20:22:42): Step 6 of the dispatcher could not create the gate-run bead, logged "Continuing without it" and went on with
# GATE_RUN_ID="unknown". Step 7 then created the verdict beads labelled `gate-run:unknown`. Those labels point at a bead that does not
# exist: the guard's Step 0b.1 asked `bd show unknown`, which exits 1, and under `set -e` that killed the guard in EVERY round for 24 h
# (12 ready markers never admitted). The guard side was fixed in aeee3c80f; this is the ORIGIN: a run without an id must not start.
#
# Pinned on the LIVE Step 6 block extracted from the dispatcher (same extraction anchors as gate-l23lwma-bd-create-retry.selftest.sh):
#   A. gate_bd_create_id gives no id        → the block ENDS the sweep's journey (exit != 0) before anything of Step 7 runs, the marker goes
#                                              back to gate-status:ready, and no line says "Gate-run bead: unknown".
#   B. the "id" is the literal word unknown → the same (an old bead or a stub can hand that word back; it is never a run id).
#   C. a real id                            → the block falls through with GATE_RUN_ID=<id>, the marker is left alone.
#   D. the block never assigns GATE_RUN_ID="unknown" any more (static).
#
# Usage: bash gate-run-id-required.selftest.sh        GATE_RUNID_DISPATCHER=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_RUNID_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()  { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }
has() { case "$3" in *"$4"*) ok "$1 $2" ;; *) bad "$1 $2: [$4] is not in [$3]" ;; esac; }
hasnt() { case "$3" in *"$4"*) bad "$1 $2: [$4] is in [$3]" ;; *) ok "$1 $2" ;; esac; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
echo "== gate-run-id-required.selftest (ga-gn8qv3eg item 3) =="

S6_BLOCK="$(sed -n '/^# ── Step 6: Create gate-run tracking bead/,/^log "Gate-run bead: \$GATE_RUN_ID"$/p' "$DISPATCHER")"
[ -n "$S6_BLOCK" ] || { echo "FATAL: could not locate Step 6 (gate-run bead) in the dispatcher"; exit 1; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-runid.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$ROOT"' EXIT
printf '%s\n' "$S6_BLOCK" > "$ROOT/s6.sh"

# The harness: the dispatcher's own shell options; every collaborator of the block is a stub that records what it was asked.
cat > "$ROOT/harness.sh" <<'HARNESS'
set -euo pipefail
GC_CITY="$T/city"; mkdir -p "$GC_CITY"
EV="$T/events.log"; : > "$EV"
log()  { echo "LOG: $*"; }
warn() { echo "WARN: $*"; }
err()  { echo "ERR: $*"; }
# gate_bd_create_id keeps its real contract: sets GATE_BD_CREATED_ID ("" = none), returns 0 with an id, 1 without.
gate_bd_create_id() { GATE_BD_CREATED_ID="${STUB_CREATED_ID:-}"; echo "create:$1" >> "$EV"; [ -n "$GATE_BD_CREATED_ID" ]; }
gate_status_transition() { echo "transition:$1:$2" >> "$EV"; }
set_gate_status() { echo "set_gate_status:$1:$2" >> "$EV"; }
bd() { echo "bd:$*" >> "$EV"; return 0; }
# ga-gn8qv3eg.1: Step 6 hands the sweep to gate_continue_or_exit (the next queued marker is tried: gate-run-create-continue.selftest.sh pins that with the real function).
# Here the process just ends, non-zero, as the old `exit 1` did; without this stub the call would be "command not found" (rc 127) and the rc checks below would pass for the wrong reason.
gate_continue_or_exit() { echo "continue:$1:${2:-}" >> "$EV"; exit 1; }
BRANCH="fix/x"; BEAD_ID="ga-src1"; AUTHOR="a"; RIG="gascity"; BEAD_RIG="gascity"; TIER="code"; GATE_LANE="full"
REQUIRED_REVIEWERS=3; BRANCH_SHA="deadbeef"; MARKER_ID="ga-mark1"; VERDICT_TIMEOUT_MINUTES=22
. "$BLK/s6.sh"
echo "@@STEP7_REACHED GATE_RUN_ID=$GATE_RUN_ID"
HARNESS

# run_case <created id the stub hands back>  → OUT (stdout+stderr), RC, EVT (the stub event log)
run_case() {
  local d="$ROOT/case.$RANDOM"; mkdir -p "$d"
  OUT=$(T="$d" BLK="$ROOT" STUB_CREATED_ID="$1" bash "$ROOT/harness.sh" 2>&1); RC=$?
  EVT=$(cat "$d/events.log" 2>/dev/null || true)
}

echo "A. the create gives no id"
run_case ""
hasnt A "Step 7 is NOT reached (no run id, no verdict beads)" "$OUT" "@@STEP7_REACHED"
[ "$RC" -ne 0 ] && ok "A the journey ends non-zero (rc=$RC)" || bad "A the journey went on with rc=0"
has A "the marker goes back to ready" "$EVT" "transition:ga-mark1:ready"
has A "the sweep is handed to gate_continue_or_exit, not left to die" "$EVT" "continue:gate-run-create-failed"
hasnt A "no run id 'unknown' is ever announced" "$OUT" "Gate-run bead: unknown"
case "$OUT" in *ga-mark1*) ok "A the log names the marker" ;; *) bad "A the log does not name the marker ga-mark1: [$OUT]" ;; esac

echo "B. the 'id' is the word unknown"
run_case "unknown"
hasnt B "Step 7 is NOT reached" "$OUT" "@@STEP7_REACHED"
has B "the marker goes back to ready" "$EVT" "transition:ga-mark1:ready"

echo "C. a real id"
run_case "ga-run42"
has C "falls through to Step 7 with the id" "$OUT" "@@STEP7_REACHED GATE_RUN_ID=ga-run42"
hasnt C "the marker is left alone" "$EVT" "transition:"
eq C "rc" "$RC" "0"

echo "D. static: Step 6 never assigns the sentinel any more"
case "$S6_BLOCK" in *'GATE_RUN_ID="unknown"'*) bad "D Step 6 still assigns GATE_RUN_ID=\"unknown\"" ;; *) ok "D no GATE_RUN_ID=\"unknown\" in Step 6" ;; esac

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
