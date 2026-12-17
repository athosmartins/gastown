#!/usr/bin/env bash
# gate-phase-c-roster-memo.selftest.sh (ga-p41xpzt)
#
# Phase C used to read `gc session list --json` once per in-flight run: gate_phase_c_all_pending_closed called it at
# its first line, with no timeout of its own, for every run it was asked about. The roster takes ~25 s on the mini
# 64 and 30-120 s when the box is saturated, so a pass over 5 runs spent 2-10 minutes re-reading one list while the
# merge lock was held. Now the pass shares one read (gate_phase_c_roster, kept GATE_PHASE_C_ROSTER_TTL_SECS, default
# 120). This file pins that, and that nothing the check DECIDES changed:
#   G1  three runs checked in a row cost ONE roster read, and each says what it said before (still waiting)
#   G2  a reviewer that is closed in the roster still confirms its run dead (returns 0), memo or not
#   G3  the memo expires after the TTL; TTL 0 or a typo = no memory (one read per run, as before)
#   G4  an unreadable roster is never kept (nor does it revive an older one): every run retries, says so, confirms
#       nothing; a later good read is kept
#   G5  a reviewer ABSENT from the roster still goes to its session bead (ga-oj7bzs) and is confirmed dead from there
#   G6  a harness that extracts only the classify block (no helper) still reads fresh per run
#
# Strategy (this repo's SELFTEST-EXTRACT convention): extract the live blocks and run them verbatim under /bin/bash
# with `set -euo pipefail`, bd/gc_json_or_unknown/log/warn stubbed. Each case is a fresh bash.
# Exit 0 iff every assertion holds. DISPATCHER=<file> runs it against another copy of the dispatcher.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
REAL_BASH="/bin/bash"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

echo "== gate-phase-c-roster-memo.selftest =="

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -x "$REAL_BASH" ] || { echo "FATAL: $REAL_BASH not found" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-roster-memo.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

extract_block() {
  sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1" | sed '1d;$d'
}

FN_ROSTER="$(extract_block "$DISPATCHER" "phase-c-roster-memo-fn")"
FN_CLOSED="$(extract_block "$DISPATCHER" "reviewer-session-confirmed-closed-fn")"
FN_CLASSIFY="$(extract_block "$DISPATCHER" "phase-c-closed-reviewer-classify-fn")"
if [ -z "$FN_ROSTER" ] || [ -z "$FN_CLOSED" ] || [ -z "$FN_CLASSIFY" ]; then
  echo "FATAL: could not extract blocks (roster=${#FN_ROSTER} closed=${#FN_CLOSED} classify=${#FN_CLASSIFY}) — sentinel missing or moved?" >&2
  exit 2
fi

# roster rows: reviewers r1..r3 alive; r4 listed closed=true. The fake gc prints $WORK/roster.json, or fails when $WORK/fail exists.
ALIVE='{"sessions":[{"session_name":"r1","id":"s1","state":"active","closed":false},{"session_name":"r2","id":"s2","state":"active","closed":false},{"session_name":"r3","id":"s3","state":"active","closed":false}]}'
CLOSED_R2='{"sessions":[{"session_name":"r1","id":"s1","state":"active","closed":false},{"session_name":"r2","id":"s2","state":"closed","closed":true},{"session_name":"r3","id":"s3","state":"active","closed":false}]}'
reset() { rm -f "$WORK/reads" "$WORK/fail" "$WORK/log"; printf '%s' "$ALIVE" > "$WORK/roster.json"; }
reads() { [ -f "$WORK/reads" ] && wc -l < "$WORK/reads" | tr -d ' ' || echo 0; }

# run <functions> <body> [KEY=VAL ...] — a fresh bash; the body checks N runs (one primary verdict bead each, reviewer rN).
run() {
  local f="$1" b="$2"; shift 2
  # ga-1zdh6co: this harness has no cache shim (GC_CITY=/fake/city) and counts the DIRECT reads through the stubbed gc_json_or_unknown, so it asks for the direct read on purpose (the rollback switch)
  env WORK="$WORK" GATE_PHASE_C_ROSTER_VIA_CACHE=0 "$@" "$REAL_BASH" -c "set -euo pipefail
GC_CITY=/fake/city; GATE_RUN_ID=ga-run; PC_ELAPSED=600; REQUIRED_REVIEWERS=1; VERDICTS_RECEIVED=0
_GPCR_JSON=''; _GPCR_AT=''; _GPCR_OUT=''
# verdict bead vbN: open, primary slot (no e5-extra label)
bd() {
  case \" \$* \" in
    *\" show \"*) local id=''; for a in \"\$@\"; do case \"\$a\" in vb*) id=\"\$a\" ;; esac; done; printf '[{\"id\":\"%s\",\"status\":\"open\",\"labels\":[\"gate-run:ga-run\"]}]' \"\$id\" ;;
    *\" query \"*) case \"\$*\" in *status=closed*) printf '%s' \"\${CLOSED_OUT:-[]}\" ;; *) printf '[]' ;; esac ;;
  esac
  return 0
}
gc_json_or_unknown() {
  echo x >> \"\$WORK/reads\"
  [ -e \"\$WORK/fail\" ] && return 1
  cat \"\$WORK/roster.json\"
}
log()  { echo \"log:\$*\" >> \"\$WORK/log\"; }
warn() { echo \"warn:\$*\" >> \"\$WORK/log\"; }
$f
check() { # <n> — verdict bead vb<n>, reviewer r<n>
  VERDICT_BEAD_IDS=(\"vb\$1\"); SESSION_IDS=(\"r\$1\")
  local rc=0; gate_phase_c_all_pending_closed || rc=\$?
  echo \"run\$1=rc\$rc\"
}
$b" 2>/dev/null
}

echo "── one roster read per Phase C pass ──"

# G1
reset
OUT=$(run "$FN_ROSTER
$FN_CLOSED
$FN_CLASSIFY" 'check 1; check 2; check 3')
if [ "$(reads)" = 1 ] && [ "$(echo "$OUT" | grep -c '=rc1$')" = 3 ]; then ok "G1 three runs in a row cost one roster read; all three keep waiting (rc 1)"; else bad "G1 expected 1 read and 3x rc1, got reads=$(reads) out=[$(echo "$OUT" | tr '\n' ' ')]"; fi

# G2 — a closed reviewer still confirms its run dead from the memoized roster
reset; printf '%s' "$CLOSED_R2" > "$WORK/roster.json"
OUT=$(run "$FN_ROSTER
$FN_CLOSED
$FN_CLASSIFY" 'check 1; check 2; check 3')
if [ "$(reads)" = 1 ] && echo "$OUT" | grep -q '^run1=rc1$' && echo "$OUT" | grep -q '^run2=rc0$' && echo "$OUT" | grep -q '^run3=rc1$'; then
  ok "G2 r2 closed in the roster: run 2 is confirmed dead (rc 0), runs 1 and 3 keep waiting, on one read"
else bad "G2 expected run1=rc1 run2=rc0 run3=rc1 on 1 read, got reads=$(reads) out=[$(echo "$OUT" | tr '\n' ' ')]"; fi

# G3 — expiry, and the off switch
reset
run "$FN_ROSTER
$FN_CLOSED
$FN_CLASSIFY" 'check 1; _GPCR_AT=$(( SECONDS - 500 )); check 2' >/dev/null
if [ "$(reads)" = 2 ]; then ok "G3 a memo older than the TTL (120 s) is read again"; else bad "G3 expected 2 reads, got $(reads)"; fi
for TTL in 0 12O abc; do
  reset
  run "$FN_ROSTER
$FN_CLOSED
$FN_CLASSIFY" 'check 1; check 2; check 3' GATE_PHASE_C_ROSTER_TTL_SECS="$TTL" >/dev/null
  if [ "$(reads)" = 3 ]; then ok "G3 GATE_PHASE_C_ROSTER_TTL_SECS='$TTL' reads once per run (3 reads)"; else bad "G3 TTL='$TTL': expected 3 reads, got $(reads)"; fi
done

# G4 — unreadable: never kept, every run retries and says so, then a good read is kept
reset; touch "$WORK/fail"
OUT=$(run "$FN_ROSTER
$FN_CLOSED
$FN_CLASSIFY" 'check 1; check 2; rm -f "$WORK/fail"; check 3; check 1')
if [ "$(reads)" = 3 ] && [ "$(echo "$OUT" | grep -c '=rc1$')" = 4 ] && [ "$(grep -c "unreadable this sweep" "$WORK/log")" = 2 ]; then
  ok "G4 an unreadable roster is retried by each run (2 reads), confirms nothing, warns twice; the next good read is kept (3 reads in all)"
else bad "G4 expected reads=3, 4x rc1 and 2 'unreadable' warns, got reads=$(reads) out=[$(echo "$OUT" | tr '\n' ' ')] warns=$(grep -c 'unreadable this sweep' "$WORK/log" 2>/dev/null)"; fi

# G4b — a read that fails after an OLDER memo expired must not hand the old roster to the caller or keep it
reset
OUT=$(run "$FN_ROSTER
$FN_CLOSED
$FN_CLASSIFY" 'check 1; _GPCR_AT=$(( SECONDS - 500 )); touch "$WORK/fail"; check 2; echo "memo=[${_GPCR_JSON}] out=[${_GPCR_OUT}]"')
if echo "$OUT" | grep -q '^memo=\[\] out=\[\]$' && [ "$(grep -c "unreadable this sweep" "$WORK/log")" = 1 ]; then
  ok "G4b a failed read after an expired memo keeps nothing and hands nothing on (memo and out empty, one 'unreadable' warn)"
else bad "G4b expected memo=[] out=[] and 1 'unreadable' warn, got out=[$(echo "$OUT" | tr '\n' ' ')] warns=$(grep -c 'unreadable this sweep' "$WORK/log" 2>/dev/null)"; fi

# G5 — absent from the roster: the session bead decides (ga-oj7bzs), memo or not
reset
CLOSED_BEAD='[{"id":"ga-wisp-9","status":"closed","metadata":{"session_name":"r9"}}]'
OUT=$(run "$FN_ROSTER
$FN_CLOSED
$FN_CLASSIFY" 'check 1; check 9' CLOSED_OUT="$CLOSED_BEAD")
if [ "$(reads)" = 1 ] && echo "$OUT" | grep -q '^run1=rc1$' && echo "$OUT" | grep -q '^run9=rc0$'; then
  ok "G5 r9 absent from the memoized roster with a closed session bead: confirmed dead (rc 0); r1 listed: waits (rc 1)"
else bad "G5 expected run1=rc1 run9=rc0 on 1 read, got reads=$(reads) out=[$(echo "$OUT" | tr '\n' ' ')]"; fi

# G6 — a harness without the helper block reads fresh per run
reset
run "$FN_CLOSED
$FN_CLASSIFY" 'check 1; check 2; check 3' >/dev/null
if [ "$(reads)" = 3 ]; then ok "G6 without the helper defined each run reads fresh (3 reads), as before"; else bad "G6 expected 3 reads, got $(reads)"; fi

echo
echo "gate-phase-c-roster-memo: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
