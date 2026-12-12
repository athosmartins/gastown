#!/usr/bin/env bash
# gate-rpegl5m-spawn-abort-retire-run.selftest.sh (ga-rpegl5m)
#
# BUG: when the dispatcher aborts Step 7 (reviewer spawn failed after the in-process retries, or the verdict bead
# could not be created), it put the MARKER back (gate-status:ready / error) and exit 1 — but the gate-run bead and
# its verdict bead(s) stayed OPEN, gate-status:running, with no assignee. Phase C then swept that orphan every pass
# until the run timeout (~35 min), closed it as a no-eval re-queue and spent one of the marker's 2 no-eval requeues
# on a run that never had a reviewer (12/12: 6 aborts, 6 orphan runs, marker ga-x87ic24 at "2 of 2").
#
# This file pins the ABORT PATH only: after the abort, the run is closed as superseded, its verdict beads are
# closed, and the run is retired BEFORE the marker goes back to ready (so a re-admission never meets the old run).
#
# Strategy (same as the other gate selftests): extract the LIVE abort blocks from the dispatcher by their anchor
# lines and run them under the dispatcher's own `set -euo pipefail`, against a fake `bd` that keeps state in files.
# Nothing here touches the real city, Dolt or any session.
#
# Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
GUARD="$SELF_DIR/quality-gate-guard.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
[ -f "$GUARD" ]      || { echo "FATAL: guard not found at $GUARD"; exit 1; }

echo "== gate-rpegl5m-spawn-abort-retire-run.selftest (ga-rpegl5m) =="

# ── live extraction ────────────────────────────────────────────────────────────
# The spawn-abort block: from its err line to the `exit 1` that closes it (4-space indent; the inner transient-requeue
# `exit 1` is indented deeper). The verdict-bead-create abort block ends the same way.
SPAWN_ABORT_BLOCK="$(sed -n '/err "Failed to spawn reviewer session \$i (ga-mzc3h)/,/^    exit 1$/p' "$DISPATCHER")"
VERDICT_ABORT_BLOCK="$(sed -n '/err "Failed to create verdict bead for reviewer \$i/,/^    exit 1$/p' "$DISPATCHER")"
# The guard's own verdict-closing net, which every dispatcher path that closes a gate-run already uses.
CLOSE_FNS="$(sed -n '/# SELFTEST-EXTRACT close-gate-verdict-fns: BEGIN/,/# SELFTEST-EXTRACT close-gate-verdict-fns: END/p' "$GUARD")"
# The retire helper this fix adds (absent in the buggy dispatcher: the cases below must then fail on the BEHAVIOUR).
RETIRE_FN="$(sed -n '/# SELFTEST-EXTRACT spawn-abort-retire-run: BEGIN/,/# SELFTEST-EXTRACT spawn-abort-retire-run: END/p' "$DISPATCHER")"

[ -n "$SPAWN_ABORT_BLOCK" ]   || { echo "FATAL: could not locate the reviewer-spawn abort block in the dispatcher"; exit 1; }
[ -n "$VERDICT_ABORT_BLOCK" ] || { echo "FATAL: could not locate the verdict-bead abort block in the dispatcher"; exit 1; }
[ -n "$CLOSE_FNS" ]           || { echo "FATAL: could not locate close-gate-verdict-fns in the guard"; exit 1; }
ok "located the live abort blocks and the guard's verdict-close net"

# ── one scenario = one fresh fake store ───────────────────────────────────────
# run_abort <spawn|verdict> <transient|permanent> <close-run-fails:0|1>
# Seeds: marker M1 (gate-status:dispatching, a no-eval counter label), gate-run R1 (gate-status:running),
# verdict bead V1 (open, gate-run:R1, no assignee). Prints the store state after the block ran.
run_abort() {
  local which="$1" kind="$2" closefail="$3" T block
  T="$(mktemp -d "${TMPDIR:-/tmp}/rpegl5m.XXXXXX")" || { echo "FATAL: mktemp"; return 1; }
  mkdir -p "$T/bd"
  seed() { printf '%s\n' "$2" > "$T/bd/$1.labels"; printf '%s\n' "$3" > "$T/bd/$1.status"; }
  seed M1 $'type:quality-gate-marker\ngate-status:dispatching\ngate:noeval-requeue:1' open
  seed R1 $'type:quality-gate-run\ngate-status:running\nsource-bead:ga-src1' open
  seed V1 $'type:quality-gate-verdict\ngate-run:R1\nverdict:pending' open
  case "$which" in spawn) block="$SPAWN_ABORT_BLOCK" ;; *) block="$VERDICT_ABORT_BLOCK" ;; esac

  T="$T" KIND="$kind" CLOSEFAIL="$closefail" \
  bash -c '
    set -euo pipefail
    GC_CITY="$T/city"; mkdir -p "$GC_CITY/.gc"
    log()  { echo "LOG: $*" >&2; }
    warn() { echo "WARN: $*" >&2; }
    err()  { echo "ERR: $*" >&2; }
    notify() { :; }
    gc() { :; }
    spawn_abort_should_page() { echo hold; }
    QG_LOG="$T/qg.jsonl"; SPAWN_ABORT_COUNT_FILE="$T/abort-count"; SPAWN_ABORT_ALERT_FILE="$T/abort-alert"
    SPAWN_ABORT_THRESHOLD=3; SPAWN_ABORT_REALERT_SEC=1800
    MARKER_ID=M1; GATE_RUN_ID=R1; BRANCH=fix/x; BEAD_ID=ga-src1; i=1; SESSION_ID=""
    _spawn_err="Dolt i/o timeout"; [ "$KIND" = permanent ] && _spawn_err="template broken"
    SESSION_IDS=(); VERDICT_BEAD_IDS=(V1)
    ORDER="$T/order.log"; : > "$ORDER"

    # fake bd over the file store: close / show / list / label / comment / create are the only verbs the blocks use.
    bd() {
      [ "${1:-}" = "-C" ] && shift 2
      local cmd="${1:-}"; shift || true
      case "$cmd" in
        close)
          local id="$1"
          if [ "$CLOSEFAIL" = 1 ] && [ "$id" = R1 ]; then echo "simulated Dolt i/o timeout" >&2; return 1; fi
          echo closed > "$T/bd/$id.status"; echo "close $id" >> "$ORDER" ;;
        show)
          local id="$1" st; st=$(cat "$T/bd/$id.status")
          printf "[{\"id\":\"%s\",\"status\":\"%s\"}]\n" "$id" "$st" ;;
        list)
          local want=() a; for a in "$@"; do case "$a" in *:*) want+=("$a") ;; esac; done
          local f id ok l first=1; printf "["
          for f in "$T"/bd/*.labels; do
            id=$(basename "$f" .labels); ok=1
            for l in "${want[@]}"; do grep -qxF "$l" "$f" || ok=0; done
            [ "$ok" = 1 ] || continue
            [ "$first" = 1 ] || printf ","; first=0
            printf "{\"id\":\"%s\",\"status\":\"%s\"}" "$id" "$(cat "$T/bd/$id.status")"
          done; printf "]\n" ;;
        label)
          local op="$1" id="$2" lab="$3"
          if [ "$op" = add ]; then echo "$lab" >> "$T/bd/$id.labels"; echo "label-add $id $lab" >> "$ORDER"
          else grep -vxF "$lab" "$T/bd/$id.labels" > "$T/bd/$id.labels.n" || true; mv "$T/bd/$id.labels.n" "$T/bd/$id.labels"; fi ;;
        comment) echo "comment $1" >> "$ORDER" ;;
        *) : ;;
      esac
    }
    # set_gate_status (guard lib): replace the gate-status:* label, the way the real one does.
    set_gate_status() {
      local id="$1" st="$2"
      grep -v "^gate-status:" "$T/bd/$id.labels" > "$T/bd/$id.labels.n" || true
      mv "$T/bd/$id.labels.n" "$T/bd/$id.labels"; echo "gate-status:$st" >> "$T/bd/$id.labels"
      echo "status $id $st" >> "$ORDER"
    }
    gate_status_transition() { set_gate_status "$1" "$2"; }
    gate_spawn_failure_requeue_or_error() {
      if [ "$KIND" = transient ]; then gate_status_transition "$1" ready; printf ready; else printf error; fi
    }
    '"$CLOSE_FNS"'
    '"$RETIRE_FN"'
    # the blocks exit 1 on purpose: that is the abort; the store is read afterwards
    ( '"$block"' ) >/dev/null 2>"$T/stderr.log" || true
  ' >/dev/null 2>"$T/harness.err"
  local rc=$?
  RUN_T="$T"; RUN_RC=$rc
}

st()      { cat "$RUN_T/bd/$1.status" 2>/dev/null || echo "?"; }
has_lab() { grep -qxF "$2" "$RUN_T/bd/$1.labels" 2>/dev/null; }
pos()     { grep -nF "$1" "$RUN_T/order.log" 2>/dev/null | head -1 | cut -d: -f1; }

echo "── (1) reviewer spawn aborts on a transient Dolt error (the 12/12 shape): marker -> ready ──"
run_abort spawn transient 0
[ "$RUN_RC" -eq 0 ] && ok "harness ran" || bad "harness itself failed (rc=$RUN_RC): $(head -3 "$RUN_T/harness.err")"
if has_lab M1 gate-status:ready; then ok "marker is back at gate-status:ready (existing behaviour kept)"; else bad "marker not at gate-status:ready"; fi
if [ "$(st R1)" = closed ]; then ok "the gate-run bead is CLOSED after the abort"; else bad "gate-run R1 is still '$(st R1)' after the abort — Phase C will sweep this orphan until the run timeout and burn a no-eval requeue"; fi
if has_lab R1 gate-status:superseded && ! has_lab R1 gate-status:running; then ok "the gate-run reads gate-status:superseded, no longer :running (Phase C will not pick it)"; else bad "gate-run R1 still reads gate-status:running (or lacks :superseded) — Phase C's running-run query re-picks it"; fi
if [ "$(st V1)" = closed ]; then ok "its verdict bead is CLOSED too"; else bad "verdict bead V1 is still '$(st V1)' with no reviewer to ever close it"; fi
if has_lab M1 gate:noeval-requeue:1 && ! has_lab M1 gate:noeval-requeue:2; then ok "the marker's no-eval requeue counter is untouched"; else bad "the no-eval requeue counter on the marker changed"; fi
p_close="$(pos 'close R1')"; p_ready="$(pos 'status M1 ready')"
if [ -n "$p_close" ] && [ -n "$p_ready" ] && [ "$p_close" -lt "$p_ready" ]; then ok "the run is retired BEFORE the marker goes back to ready (re-admission never meets the old run)"; else bad "order wrong or run never closed (close R1 at '${p_close:-never}', marker->ready at '${p_ready:-never}')"; fi

echo "── (2) reviewer spawn aborts on a non-transient error: marker -> error ──"
run_abort spawn permanent 0
if has_lab M1 gate-status:error; then ok "marker is at gate-status:error (existing behaviour kept)"; else bad "marker not at gate-status:error"; fi
if [ "$(st R1)" = closed ]; then ok "the gate-run bead is closed on the error branch too"; else bad "gate-run R1 is still '$(st R1)' on the error branch"; fi
if [ "$(st V1)" = closed ]; then ok "its verdict bead is closed on the error branch too"; else bad "verdict bead V1 is still '$(st V1)' on the error branch"; fi

echo "── (3) the verdict bead could not even be created: same class, same retire ──"
run_abort verdict permanent 0
if has_lab M1 gate-status:error; then ok "marker is at gate-status:error (existing behaviour kept)"; else bad "marker not at gate-status:error"; fi
if [ "$(st R1)" = closed ]; then ok "the gate-run bead is closed"; else bad "gate-run R1 is still '$(st R1)' after the verdict-bead abort"; fi

echo "── (4) the close itself fails (Dolt is the reason we aborted): marker still requeued, run tagged for Phase C ──"
run_abort spawn transient 1
if has_lab M1 gate-status:ready; then ok "the abort still requeues the marker when the run close fails"; else bad "marker not requeued when the run close failed"; fi
if has_lab R1 gate:spawn-abort; then ok "the run carries gate:spawn-abort so Phase C can retire it on a later sweep"; else bad "run R1 is still open AND untagged: nothing will ever say it is dead, it times out as a no-eval requeue"; fi

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
