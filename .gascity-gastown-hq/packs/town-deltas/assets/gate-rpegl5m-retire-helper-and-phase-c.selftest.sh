#!/usr/bin/env bash
# gate-rpegl5m-retire-helper-and-phase-c.selftest.sh (ga-rpegl5m)
#
# Companion of gate-rpegl5m-spawn-abort-retire-run.selftest.sh (which pins the ABORT PATH and is repro-locked).
# This one pins the two pieces that file only exercises through the abort blocks:
#   (A) gate_abort_retire_run on its own — no-op for a run that was never created, closes the sessions it is given, tags the run
#       FIRST, closes run + verdict beads (verdicts with --force: a verdict with an assignee refuses a plain close), is idempotent,
#       and reports 1 (not 0) when the run did not read closed;
#   (B) the Phase C short-circuit — a run tagged gate:spawn-abort is retired and SKIPPED (no timeout, no no-eval requeue, marker
#       untouched); an untagged run, a run with no labels key and a run whose labels cannot be read as a list are all judged as
#       before (never retired on a read that could not be made).
#
# Strategy: extract the LIVE helper and the LIVE Phase C block from the dispatcher by sentinel and run them against a fake `bd`
# that keeps state in files. Nothing here touches the real city, Dolt or any session.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
GUARD="$SELF_DIR/quality-gate-guard.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
[ -f "$GUARD" ]      || { echo "FATAL: guard not found at $GUARD"; exit 1; }

echo "== gate-rpegl5m-retire-helper-and-phase-c.selftest (ga-rpegl5m) =="

RETIRE_FN="$(sed -n '/# SELFTEST-EXTRACT spawn-abort-retire-run: BEGIN/,/# SELFTEST-EXTRACT spawn-abort-retire-run: END/p' "$DISPATCHER")"
PHASEC_BLOCK="$(sed -n '/# SELFTEST-EXTRACT phase-c-spawn-abort: BEGIN/,/# SELFTEST-EXTRACT phase-c-spawn-abort: END/p' "$DISPATCHER")"
CLOSE_FNS="$(sed -n '/# SELFTEST-EXTRACT close-gate-verdict-fns: BEGIN/,/# SELFTEST-EXTRACT close-gate-verdict-fns: END/p' "$GUARD")"
[ -n "$RETIRE_FN" ]    || { echo "FATAL: spawn-abort-retire-run sentinel block not found in the dispatcher"; exit 1; }
[ -n "$PHASEC_BLOCK" ] || { echo "FATAL: phase-c-spawn-abort sentinel block not found in the dispatcher"; exit 1; }
[ -n "$CLOSE_FNS" ]    || { echo "FATAL: close-gate-verdict-fns not found in the guard"; exit 1; }
ok "located the live helper, the Phase C block and the guard's verdict-close net"

# run_scenario <helper|phasec> <run-labels-json> <close-run-fails:0|1> <run-id> [extra args for the helper...]
# Seeds marker M1 (gate-status:dispatching + a no-eval counter), run R1 (gate-status:running) and verdict V1 (open, with an
# assignee, as a verdict bead looks once it was handed to a reviewer). Leaves the store in $RUN_T.
run_scenario() {
  local mode="$1" labels_json="$2" closefail="$3" runid="$4" T; shift 4
  T="$(mktemp -d "${TMPDIR:-/tmp}/rpegl5m2.XXXXXX")" || { echo "FATAL: mktemp"; return 1; }
  mkdir -p "$T/bd"
  seed() { printf '%s\n' "$2" > "$T/bd/$1.labels"; printf '%s\n' "$3" > "$T/bd/$1.status"; }
  seed M1 $'type:quality-gate-marker\ngate-status:dispatching\ngate:noeval-requeue:1' open
  seed R1 $'type:quality-gate-run\ngate-status:running\nsource-bead:ga-src1' open
  seed V1 $'type:quality-gate-verdict\ngate-run:R1\nverdict:pending' open
  printf '%s\n' "$mode" > "$T/mode"

  T="$T" MODE="$mode" LABELS_JSON="$labels_json" CLOSEFAIL="$closefail" RUNID="$runid" \
  bash -c '
    set -euo pipefail
    GC_CITY="$T/city"; mkdir -p "$GC_CITY/.gc"
    log()  { echo "LOG: $*" >> "$T/log.txt"; }
    warn() { echo "WARN: $*" >> "$T/log.txt"; }
    ORDER="$T/order.log"; : > "$ORDER"; : > "$T/log.txt"; : > "$T/reached"; : > "$T/sessions.log"
    gc() { if [ "${3:-}" = session ] && [ "${4:-}" = close ]; then echo "${5:-}" >> "$T/sessions.log"; fi; return 0; }   # gc --city X session close <id>
    bd() {
      [ "${1:-}" = "-C" ] && shift 2
      local cmd="${1:-}"; shift || true
      case "$cmd" in
        close)
          local id="$1"; shift
          if [ "$CLOSEFAIL" = 1 ] && [ "$id" = R1 ]; then echo "simulated Dolt i/o timeout" >&2; return 1; fi
          echo closed > "$T/bd/$id.status"; echo "close $id $*" >> "$ORDER" ;;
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
          if [ "$op" = add ]; then echo "$lab" >> "$T/bd/$id.labels"; echo "label-add $id $lab" >> "$ORDER"; fi ;;
        comment) echo "comment $1" >> "$ORDER" ;;
        *) : ;;
      esac
    }
    set_gate_status() {
      local id="$1" st="$2"
      grep -v "^gate-status:" "$T/bd/$id.labels" > "$T/bd/$id.labels.n" || true
      mv "$T/bd/$id.labels.n" "$T/bd/$id.labels"; echo "gate-status:$st" >> "$T/bd/$id.labels"
      echo "status $id $st" >> "$ORDER"
    }
    '"$CLOSE_FNS"'
    '"$RETIRE_FN"'
    if [ "$MODE" = helper ]; then
      set +e; gate_abort_retire_run "$RUNID" M1 "unit test" "$@"; echo "$?" > "$T/helper.rc"; set -e
    else
      GATE_RUN_ID=R1; MARKER_ID=M1; PC_RUN="$LABELS_JSON"
      for _once in 1; do
        '"$PHASEC_BLOCK"'
        echo reached >> "$T/reached"
      done
    fi
  ' _ "$@" >/dev/null 2>"$T/harness.err"
  RUN_RC=$?; RUN_T="$T"
}

st()      { cat "$RUN_T/bd/$1.status" 2>/dev/null || echo "?"; }
has_lab() { grep -qxF "$2" "$RUN_T/bd/$1.labels" 2>/dev/null; }
reached() { [ -s "$RUN_T/reached" ]; }
wrote()   { grep -qF "$1" "$RUN_T/order.log" 2>/dev/null; }

echo "── (A1) helper: a run that was never created ('unknown' / empty) is nothing to retire ──"
run_scenario helper '[]' 0 unknown
[ "$RUN_RC" -eq 0 ] && [ "$(cat "$RUN_T/helper.rc" 2>/dev/null)" = 0 ] && ok "rc 0 for run id 'unknown'" || bad "run id 'unknown' did not return 0 (harness rc=$RUN_RC, helper rc=$(cat "$RUN_T/helper.rc" 2>/dev/null))"
[ ! -s "$RUN_T/order.log" ] && ok "no bd write was made" || bad "bd was written for a run that does not exist: $(head -3 "$RUN_T/order.log")"

echo "── (A2) helper: tags FIRST, closes the sessions it is given, run and verdict; verdict closed with --force ──"
run_scenario helper '[]' 0 R1 sess-a sess-b
[ "$(cat "$RUN_T/helper.rc" 2>/dev/null)" = 0 ] && ok "rc 0 when the run and its verdict beads are closed" || bad "helper rc=$(cat "$RUN_T/helper.rc" 2>/dev/null), harness: $(head -3 "$RUN_T/harness.err")"
[ "$(st R1)" = closed ] && [ "$(st V1)" = closed ] && ok "run and verdict bead closed" || bad "run is '$(st R1)', verdict is '$(st V1)'"
has_lab R1 gate:spawn-abort && ok "run carries gate:spawn-abort" || bad "run was not tagged"
first_write="$(grep -m1 . "$RUN_T/order.log" 2>/dev/null)"
[ "$first_write" = "label-add R1 gate:spawn-abort" ] && ok "the tag is the FIRST write (the one Phase C needs if every later write is lost)" || bad "first write was '${first_write:-none}', not the tag"
[ "$(tr '\n' ' ' < "$RUN_T/sessions.log")" = "sess-a sess-b " ] && ok "both sessions it was given were closed" || bad "sessions closed: '$(tr '\n' ' ' < "$RUN_T/sessions.log")'"
wrote "close V1 --force" && ok "the verdict bead is closed with --force (an assigned verdict refuses a plain close)" || bad "verdict V1 was not closed with --force: $(grep 'close V1' "$RUN_T/order.log")"
has_lab M1 gate-status:dispatching && has_lab M1 gate:noeval-requeue:1 && ! wrote "status M1" && ok "the marker is not touched" || bad "the helper wrote to the marker"

echo "── (A3) helper: the run close is lost -> rc 1 and the tag stays; verdict is NOT force-closed under a run that may be live ──"
run_scenario helper '[]' 1 R1
[ "$(cat "$RUN_T/helper.rc" 2>/dev/null)" = 1 ] && ok "rc 1 when the run does not read closed" || bad "rc was '$(cat "$RUN_T/helper.rc" 2>/dev/null)', wanted 1"
has_lab R1 gate:spawn-abort && ok "the tag stays so Phase C can finish the job" || bad "tag lost"
[ "$(st V1)" = open ] && ok "the verdict bead stays open (close_open_run_verdicts only acts under a run that reads closed)" || bad "verdict was closed under an open run"

echo "── (B1) Phase C: a run tagged gate:spawn-abort is retired and SKIPPED ──"
run_scenario phasec '{"id":"R1","labels":["type:quality-gate-run","gate-status:running","gate:spawn-abort"]}' 0 R1
reached && bad "Phase C went on to judge a tagged run (the continue was not taken)" || ok "the loop iteration is skipped (continue taken)"
[ "$(st R1)" = closed ] && [ "$(st V1)" = closed ] && ok "run and verdict bead retired" || bad "run is '$(st R1)', verdict is '$(st V1)'"
has_lab R1 gate-status:superseded && ok "run reads gate-status:superseded" || bad "run not superseded"
has_lab M1 gate-status:dispatching && has_lab M1 gate:noeval-requeue:1 && ! wrote "status M1" && ok "marker untouched and no no-eval requeue spent" || bad "the marker was written"

echo "── (B2) Phase C: the retire is lost again -> still skipped, said, tag kept for the next sweep ──"
run_scenario phasec '{"id":"R1","labels":["gate-status:running","gate:spawn-abort"]}' 1 R1
reached && bad "iteration was not skipped when the retire failed" || ok "still skipped (never falls through to the timeout path)"
grep -q "could not be fully retired" "$RUN_T/log.txt" && ok "the failure is said" || bad "no warning when the retire failed"
has_lab R1 gate:spawn-abort && ok "tag kept" || bad "tag lost"

echo "── (B3) Phase C: an untagged run is judged as before ──"
run_scenario phasec '{"id":"R1","labels":["type:quality-gate-run","gate-status:running"]}' 0 R1
reached && ok "untagged run falls through to the normal checks" || bad "an untagged run was skipped"
[ "$(st R1)" = open ] && [ "$(st V1)" = open ] && ok "nothing was closed" || bad "an untagged run/verdict was closed (run '$(st R1)', verdict '$(st V1)')"

echo "── (B4) Phase C: no labels key at all (bd omits it) is 'no tag', not an error ──"
run_scenario phasec '{"id":"R1"}' 0 R1
reached && ok "falls through" || bad "a run with no labels key was skipped"
grep -q "could not be read as a list" "$RUN_T/log.txt" && bad "warned about a labels key that is simply absent" || ok "no spurious warning"

echo "── (B5) Phase C: labels that cannot be read as a list -> judged as before, and said ──"
run_scenario phasec '{"id":"R1","labels":"gate:spawn-abort"}' 0 R1
reached && ok "falls through (never retired on a read that could not be made)" || bad "an unreadable labels value retired/skipped the run"
grep -q "could not be read as a list" "$RUN_T/log.txt" && ok "the unreadable read is said" || bad "unreadable labels were silent"
[ "$(st R1)" = open ] && ok "run left open" || bad "run was closed on an unreadable read"

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
