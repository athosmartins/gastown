#!/usr/bin/env bash
# gate-l23lwma-bd-create-retry.selftest.sh (ga-l23lwma)
#
# BUG (14/12 17h, Mayor): the dispatcher admitted 9 runs and concluded 0. `bd -C HQ create --json` took 9-10 s when it worked and 26-56 s
# when it FAILED; the two creates of an admission (the gate-run bead, Step 6, and each verdict bead, Step 7) sent stderr to /dev/null and never
# tried again. One lost create left no trace of WHY, and at Step 7 it aborted the admission (marker to error, run retired, a round without
# reviewers).
#
# Pinned here, on the LIVE call sites extracted from the dispatcher and run against a fake `bd` that keeps its beads in a file:
#   - a create that returns no id is tried once more (GATE_BD_CREATE_TRIES, default 2) after GATE_BD_CREATE_RETRY_SLEEP seconds (default 5);
#   - before every second create, and after the last attempt, the bead is READ BACK (its labels + a token line in its description): a create whose
#     answer was lost may exist already, and a second one would leave an orphan pending verdict / a second running run; a bead that landed is adopted;
#   - a read-back that FAILS is "unknown", never "nothing there": no second create (the old abort / "unknown" run id stays the outcome);
#   - the log keeps bd's stderr, the exit code and the seconds of every failed create, and the seconds of every good one (secs=N);
#   - what did not fail does not change: one create, the same title / type / labels and description lines (plus the token line), an id printed with a
#     non-zero exit is taken.
#
# Usage: bash gate-l23lwma-bd-create-retry.selftest.sh        GATE_L23_DISPATCHER=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_L23_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
BASH_UT="${GATE_L23_BASH:-bash}"

PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()  { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }
has() { case "$3" in *"$4"*) ok "$1 $2" ;; *) bad "$1 $2: [$4] is not in the log" ;; esac; }
# ga-9r7febl: here-string, não `printf | grep -q`. Sob pipefail o grep -q sai no 1º acerto, o printf pode levar SIGPIPE (rc 141) e o pipeline inteiro falha: rx lia um acerto como "não casou" (vermelho falso, visto sob carga ~100) e
# nrx lia um acerto como "não casou" também (verde FALSO, escondendo o defeito). A here-string não tem pipe, então não há 141.
nrx() { if grep -Eq -- "$4" <<<"$3"; then bad "$1 $2: /$4/ matches the log"; else ok "$1 $2"; fi; }
rx()  { if grep -Eq -- "$4" <<<"$3"; then ok "$1 $2"; else bad "$1 $2: /$4/ does not match the log"; fi; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found"; exit 1; }
echo "== gate-l23lwma-bd-create-retry.selftest (ga-l23lwma) =="

# ── live extraction: the helper and the two call sites. In the buggy dispatcher the helper is absent: the Step 6 / Step 7 cases then fail on the
# BEHAVIOUR (no second create, no stderr) and the helper cases H1-H4 on the missing function ──
HELPER="$(sed -n '/^# SELFTEST-EXTRACT gate-bd-create: BEGIN$/,/^# SELFTEST-EXTRACT gate-bd-create: END$/p' "$DISPATCHER")"
S6_BLOCK="$(sed -n '/^# ── Step 6: Create gate-run tracking bead/,/^log "Gate-run bead: \$GATE_RUN_ID"$/p' "$DISPATCHER")"
V_BLOCK="$(sed -n '/^  # Create a verdict bead for this reviewer\.$/,/^  VERDICT_BEAD_IDS+=("\$VERDICT_BEAD_ID")$/p' "$DISPATCHER")"
[ -n "$S6_BLOCK" ] || { echo "FATAL: could not locate Step 6 (gate-run bead) in the dispatcher"; exit 1; }
[ -n "$V_BLOCK" ]  || { echo "FATAL: could not locate the verdict-bead create in the dispatcher"; exit 1; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/l23lwma.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$ROOT"' EXIT
printf '%s\n' "$HELPER" > "$ROOT/helper.sh"
printf '%s\n' "$S6_BLOCK" > "$ROOT/s6.sh"
printf '%s\n' "$V_BLOCK" > "$ROOT/v.sh"

# ── the harness: the dispatcher's own shell options, a fake `bd` over a file store, `sleep` that only notes the nap ──
cat > "$ROOT/harness.sh" <<'HARNESS'
set -euo pipefail
GC_CITY="$T/city"; mkdir -p "$GC_CITY" "$T/tmp"; export TMPDIR="${TMPDIR_OVERRIDE:-$T/tmp}"
EV="$T/events.log"; : > "$EV"; : > "$T/creates.log"; : > "$T/lists.log"; : > "$T/abort.log"; : > "$T/store.jsonl"
log()  { echo "LOG: $*"; }
warn() { echo "WARN: $*"; }
err()  { echo "ERR: $*"; }
sleep() { echo "sleep:$1" >> "$EV"; }
seq_next() { local n=0; [ ! -f "$T/seq" ] || n=$(cat "$T/seq"); n=$((n+1)); echo "$n" > "$T/seq"; printf 'ga-fake%03d' "$n"; }
store_add() {  # id title desc label...
  local id="$1" title="$2" desc="$3" lj; shift 3
  lj=$(printf '%s\n' "$@" | jq -R . | jq -sc .)
  jq -nc --arg id "$id" --arg t "$title" --arg d "$desc" --argjson l "$lj" '{id:$id,title:$t,description:$d,labels:$l,status:"open"}' >> "$T/store.jsonl"
}
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  local verb="${1:-}"; shift || true
  case "$verb" in
    create)
      local title="$1" desc="" typ="" js=0 n outcome id; shift
      local labels=()
      while [ $# -gt 0 ]; do
        case "$1" in -l) labels+=("$2"); shift 2 ;; -d) desc="$2"; shift 2 ;; -t) typ="$2"; shift 2 ;; --json) js=1; shift ;; *) shift ;; esac
      done
      n=$(( $(cat "$T/ncreate" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/ncreate"
      echo "create#$n" >> "$EV"
      printf '%s\t%s\t%s\t%s\n' "$title" "$typ" "$(printf '%s\n' ${labels[@]+"${labels[@]}"} | LC_ALL=C sort | paste -sd, -)" "$js" >> "$T/creates.log"
      printf '%s' "$desc" > "$T/desc.$n"
      outcome=$(printf '%s' "$PLAN" | cut -d, -f"$n"); [ -n "$outcome" ] || outcome=$(printf '%s' "$PLAN" | awk -F, '{print $NF}')
      case "$outcome" in
        ok|rc1id|landed)
          id=$(seq_next); store_add "$id" "$title" "$desc" ${labels[@]+"${labels[@]}"}
          if [ "$outcome" = landed ]; then echo "Error 1105: invalid connection (simulated $n)" >&2; return 1; fi
          if [ "$js" = 1 ]; then printf '{"id":"%s","title":"%s"}\n' "$id" "$title"; else echo "Created issue: $id"; fi
          [ "$outcome" = ok ] || return 1 ;;
        slowfail) command sleep 2; echo "Error 1105: invalid connection (simulated $n)" >&2; return 1 ;;
        jsonerr) echo '{"error":"lock wait timeout exceeded"}'; return 1 ;;
        multiline) printf 'line1\nline2\tafter-tab\001ctl-char\n' >&2; return 1 ;;
        longerr) head -c 1000 /dev/zero | tr '\000' x >&2; return 1 ;;
        *) echo "Error 1105: invalid connection (simulated $n)" >&2; return 1 ;;
      esac ;;
    list)
      echo "list" >> "$EV"; printf '%s\n' "$*" >> "$T/lists.log"
      local want=() lim=50 wj
      while [ $# -gt 0 ]; do case "$1" in -l) want+=("$2"); shift 2 ;; --limit) lim="$2"; shift 2 ;; *) shift ;; esac; done
      case "${LISTMODE:-ok}" in
        fail) echo "Error: dolt unreachable (simulated)" >&2; return 1 ;;
        garbage) echo '{"error":"boom"}'; return 0 ;;
        html) echo '<html>not json</html>'; return 0 ;;
      esac
      wj=$(printf '%s\n' ${want[@]+"${want[@]}"} | jq -R . | jq -sc .)
      jq -s --argjson w "$wj" --argjson lim "$lim" 'map(select(($w - .labels) | length == 0)) | if $lim > 0 then .[0:$lim] else . end' "$T/store.jsonl" ;;
    *) echo "bd-unexpected: $verb" >> "$T/abort.log" ;;
  esac
}
gate_abort_retire_run() { echo "gate_abort_retire_run $*" >> "$T/abort.log"; return 0; }
set_gate_status() { echo "set_gate_status $*" >> "$T/abort.log"; return 0; }
gate_status_transition() { echo "gate_status_transition $*" >> "$T/abort.log"; return 0; }   # ga-gn8qv3eg: Step 6 hands the marker back through it
if [ -n "${PRESEED:-}" ]; then   # N|label,label,... : N older beads that look like the one about to be created, but carry no token
  for _k in $(seq 1 "${PRESEED%%|*}"); do
    _labs="${PRESEED#*|}"; IFS=, read -r -a _la <<< "$_labs"
    store_add "$(seq_next)" "older" "an older bead of another run" "${_la[@]}"
  done
fi
BRANCH=fix/x; BEAD_ID=ga-src1; AUTHOR=alice; RIG=gascity; BEAD_RIG=gascity; TIER=CODE; GATE_LANE=normal; REQUIRED_REVIEWERS=2
BRANCH_SHA=abc123; MARKER_ID=M1; VERDICT_TIMEOUT_MINUTES=35; i=1; REVIEWER_LENS="LENS-1"; GATE_RUN_ID="${GRI:-R1}"
SESSION_IDS=(); VERDICT_BEAD_IDS=()
. "$BLK/helper.sh"
case "$SCN" in
  s6) . "$BLK/s6.sh"; echo "@@GATE_RUN_ID=$GATE_RUN_ID" ;;
  v)  . "$BLK/v.sh"; echo "@@VERDICT_BEAD_ID=$VERDICT_BEAD_ID"; echo "@@VERDICT_IDS=${VERDICT_BEAD_IDS[*]}" ;;
  h)  rc1=0; rc2=0
      gate_bd_create_id "first" "t1" "d1" -t chore -l a:b || rc1=$?; id1="$GATE_BD_CREATED_ID"
      gate_bd_create_id "second" "t2" "d2" -t chore -l a:b || rc2=$?; id2="$GATE_BD_CREATED_ID"
      echo "@@H=$rc1/$id1/$rc2/$id2" ;;
esac
HARNESS

# run_scn <s6|v|h>   env in: PLAN LISTMODE PRESEED GRI TMPDIR_OVERRIDE GATE_BD_CREATE_TRIES GATE_BD_CREATE_RETRY_SLEEP   out: OUT RC EVT NCREATE GOT NTMP and the file names
run_scn() {
  local T="$ROOT/run.$RANDOM$RANDOM"; mkdir -p "$T"
  local TO=""; command -v timeout >/dev/null 2>&1 && TO="timeout 90"   # where `timeout` exists, a runaway retry loop is a red scenario, not a hung test; 90 s because at load 70+ (the mini) a 55-bead scenario took >30 s and was killed (gate review, 15/12)
  OUT=$(T="$T" BLK="$ROOT" TMPDIR_OVERRIDE="${TMPDIR_OVERRIDE:-}" SCN="$1" PLAN="${PLAN:-ok}" LISTMODE="${LISTMODE:-ok}" PRESEED="${PRESEED:-}" GRI="${GRI:-R1}" $TO "$BASH_UT" "$ROOT/harness.sh" 2>&1); RC=$?
  EVT=$(tr '\n' ' ' < "$T/events.log" | sed 's/ $//')
  NCREATE=$(grep -c '^create#' "$T/events.log" || true)
  GOT=$(printf '%s\n' "$OUT" | sed -n 's/^@@[A-Z_]*=//p' | head -1)
  NTMP=$(ls "$T/tmp" 2>/dev/null | wc -l | tr -d ' '); CREATES="$T/creates.log"; LISTS="$T/lists.log"; ABORT="$T/abort.log"; DESC1="$T/desc.1"
}
reset_env() { TMPDIR_OVERRIDE=""; PLAN=ok; LISTMODE=ok; PRESEED=""; GRI=R1; unset GATE_BD_CREATE_TRIES GATE_BD_CREATE_RETRY_SLEEP; }

RUNSEED='type:quality-gate-run,gate-status:running,source-bead:ga-src1'

echo "── Step 6: the gate-run bead ──"
reset_env; PLAN=ok; run_scn s6
eq R5 "first create ok: the run id" "$GOT" "ga-fake001"
eq R5 "first create ok: one create, no read-back, no nap" "$EVT" "create#1"
eq R5 "title, type and labels are the ones the gate always sent" "$(cat "$CREATES")" "$(printf 'gate-run: fix/x (ga-src1)\tchore\tgate-status:running,source-bead:ga-src1,type:quality-gate-run\t1')"
for f in 'source_bead: ga-src1' 'marker_id: M1' 'branch: fix/x' 'required_reviewers: 2' 'verdict_timeout_minutes: 35'; do
  case "$(cat "$DESC1")" in *"$f"*) ok "R5 description keeps [$f]" ;; *) bad "R5 description lost [$f]" ;; esac
done
rx R5 "the log carries the seconds the create took (secs=N)" "$OUT" 'bd-create ok.*secs=[0-9]+'

reset_env; PLAN=fail,ok; run_scn s6
eq R1 "first create fails, second works: the run id is the second's" "$GOT" "ga-fake001"
eq R1 "order: create, the default 5 s nap, read-back, create" "$EVT" "create#1 sleep:5 list create#2"
has R1 "bd's stderr of the failed create is in the log" "$OUT" "invalid connection (simulated 1)"
rx  R1 "…on a bd-create FAILED line" "$OUT" 'bd-create FAILED'
rx  R1 "…with the exit code and the seconds" "$OUT" 'rc=1.*secs=[0-9]+|secs=[0-9]+.*rc=1'
eq R1 "the read-back asked for every label of the create and for no truncation (--limit 0)" "$(grep -c -- '--limit 0' "$LISTS")/$(grep -c -- '-l type:quality-gate-run -l gate-status:running -l source-bead:ga-src1' "$LISTS")" "1/1"

reset_env; PLAN=landed; run_scn s6
eq R2 "the create lost its answer but the bead exists: it is adopted" "$GOT" "ga-fake001"
eq R2 "…with ONE create (no duplicate)" "$EVT" "create#1 sleep:5 list"
rx R2 "…and says it adopted it" "$OUT" 'bd-create LANDED.*ga-fake001'
eq R2 "no temp file is left behind" "$NTMP" "0"

reset_env; PLAN=fail,fail; run_scn s6
# ga-gn8qv3eg: the old fallback (carry on with run id "unknown") is the bug that killed the guard for 24 h; the journey now ends and the marker goes back to ready
eq R3 "both creates fail: no run id is carried on (the journey ends before Step 7)" "$GOT" ""
rx R3 "…the marker goes back to ready" "$(cat "$ABORT")" 'gate_status_transition M1 ready'
eq R3 "two creates, each read back, a nap only between them" "$EVT" "create#1 sleep:5 list create#2 list"
has R3 "stderr of the first attempt is in the log" "$OUT" "(simulated 1)"
has R3 "stderr of the last attempt is in the log" "$OUT" "(simulated 2)"
rx R3 "the give-up is logged" "$OUT" 'bd-create GAVE UP'
has R3 "the abort says why, and that no run starts without an id" "$OUT" "NOT starting a run without an id"
eq R3 "no temp file is left behind" "$NTMP" "0"

reset_env; PLAN=fail,ok; LISTMODE=fail; run_scn s6
# ga-9r7febl: a read-back that cannot answer is asked GATE_BD_READBACK_TRIES (3) times, a nap before each, before it counts as unknown; still no second create
eq R4 "the read-back fails: unknown is not empty, no second create" "$EVT" "create#1 sleep:5 list sleep:5 list sleep:5 list"
eq R4 "…and the outcome is the abort, not a run called unknown" "$GOT" ""
rx R4 "…the marker goes back to ready" "$(cat "$ABORT")" 'gate_status_transition M1 ready'
has R4 "the read-back's own stderr is in the log" "$OUT" "dolt unreachable"
rx R4 "…on a bd-create UNKNOWN line" "$OUT" 'bd-create UNKNOWN'
has R4 "the first create's stderr is in the log" "$OUT" "(simulated 1)"
eq R4 "no temp file is left behind (the read-back opens one too)" "$NTMP" "0"

reset_env; PLAN=fail,ok; LISTMODE=garbage; run_scn s6
eq R10 "the read-back answers a JSON that is not a list: unknown, no second create" "$EVT" "create#1 sleep:5 list sleep:5 list sleep:5 list"
eq R10 "…no run id is carried on" "$GOT" ""
has R10 "…and the log shows what the read-back answered" "$OUT" "boom"
reset_env; PLAN=fail,ok; LISTMODE=html; run_scn s6
eq R11 "the read-back answers text that is not JSON: unknown, no second create" "$EVT" "create#1 sleep:5 list sleep:5 list sleep:5 list"
has R11 "…and the log shows what the read-back answered" "$OUT" "not json"

reset_env; PLAN=fail,ok; PRESEED="1|$RUNSEED"; run_scn s6
eq R6 "a look-alike run (same labels, no token) is NOT adopted: the retry creates its own" "$GOT" "ga-fake002"
eq R6 "…two creates" "$NCREATE" "2"

reset_env; PLAN=landed; PRESEED="55|$RUNSEED"; run_scn s6
eq R7 "55 look-alikes first: the landed bead is the 56th, past the default 50 of bd list — still found" "$GOT" "ga-fake056"

reset_env; PLAN=slowfail,ok; run_scn s6
rx R8 "a create that took 2 s says so in the failure line" "$OUT" 'secs=([2-9]|[1-9][0-9]+)([^0-9]|$)'

reset_env; PLAN=rc1id; run_scn s6
eq R9 "an id printed with a non-zero exit is taken, as before" "$GOT" "ga-fake001"
eq R9 "…one create, no read-back" "$EVT" "create#1"
rx R9 "…and the odd exit code is said out loud" "$OUT" 'rc=1.*ga-fake001'

reset_env; PLAN=fail,fail,ok; export GATE_BD_CREATE_TRIES=3; run_scn s6
eq R13 "GATE_BD_CREATE_TRIES=3: three creates, the third works" "$EVT" "create#1 sleep:5 list create#2 sleep:5 list create#3"
eq R13 "…the run id is the third's" "$GOT" "ga-fake001"
reset_env; PLAN=landed; export GATE_BD_CREATE_TRIES=1; run_scn s6
eq R12 "GATE_BD_CREATE_TRIES=1: one create, and it is read back (a bead that landed is never left untracked)" "$EVT" "create#1 list"
eq R12 "…adopted" "$GOT" "ga-fake001"
for bad_knob in x 0 00 -2 "" 6 9 12345678901; do
  reset_env; PLAN=fail; export GATE_BD_CREATE_TRIES="$bad_knob"; run_scn s6
  eq R14 "GATE_BD_CREATE_TRIES=[$bad_knob] is not 1-5 attempts: the default 2 applies" "$EVT" "create#1 sleep:5 list create#2 list"
done
reset_env; PLAN=fail; export GATE_BD_CREATE_TRIES=5; run_scn s6
eq R14 "GATE_BD_CREATE_TRIES=5 is the top of the range: five attempts, four naps" "$EVT" "create#1 sleep:5 list create#2 sleep:5 list create#3 sleep:5 list create#4 sleep:5 list create#5 list"

reset_env; PLAN=fail,landed; run_scn s6
eq R17 "the second create fails but lands: the last attempt is read back too, adopted" "$GOT" "ga-fake001"
eq R17 "…create, nap, read-back, create, read-back" "$EVT" "create#1 sleep:5 list create#2 list"

reset_env; PLAN=fail,ok; export GATE_BD_CREATE_RETRY_SLEEP=2; run_scn s6
eq R15 "GATE_BD_CREATE_RETRY_SLEEP=2 is the nap" "$EVT" "create#1 sleep:2 list create#2"
reset_env; PLAN=fail,ok; export GATE_BD_CREATE_RETRY_SLEEP=99; run_scn s6
eq R15 "GATE_BD_CREATE_RETRY_SLEEP=99 is the top of the range" "$EVT" "create#1 sleep:99 list create#2"
reset_env; PLAN=fail,ok; export GATE_BD_CREATE_RETRY_SLEEP=0; run_scn s6
eq R15 "GATE_BD_CREATE_RETRY_SLEEP=0 means no nap, the read-back and the retry still happen" "$EVT" "create#1 list create#2"
for bad_nap in soon -3 100 99999999999; do
  reset_env; PLAN=fail,ok; export GATE_BD_CREATE_RETRY_SLEEP="$bad_nap"; run_scn s6
  eq R15 "a nap of [$bad_nap] is not a number of seconds: the default 5" "$EVT" "create#1 sleep:5 list create#2"
done

reset_env; PLAN=jsonerr,ok; run_scn s6
has R18 "an error that bd printed on stdout (--json) is kept too" "$OUT" "lock wait timeout exceeded"
reset_env; PLAN=multiline,ok; run_scn s6
eq R19 "a stderr of several lines is ONE log line" "$(printf '%s\n' "$OUT" | grep -c 'line1.*line2.*after-tab')" "1"
nrx R19 "…without control characters" "$OUT" "$(printf '[\001]')"
reset_env; PLAN=longerr,ok; run_scn s6
# The stderr is 1000 x's. The longest run of x's in the log is measured with awk length(), not with grep -E 'x{300}':
# the BSD grep of macOS refuses a repetition above 255 (rc 2), which turned the positive check red and the negative one
# vacuously green. A measurement that did not happen is NOT 300 (empty/0 -> red), so a failed read cannot pass as "cut right".
XRUN=$(printf '%s\n' "$OUT" | grep -oE 'x+' | awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')
eq R20 "a long stderr is cut at exactly 300 characters (longest run of x in the log)" "$XRUN" "300"

echo "── the helper itself ──"
reset_env; PLAN=ok; run_scn h
eq H1 "two good creates: rc 0 and the id each time" "$GOT" "0/ga-fake001/0/ga-fake002"
reset_env; PLAN=ok,fail,fail; run_scn h
eq H2 "a second call that fails: rc 1 and NO id (the first call's id must not be left behind)" "$GOT" "0/ga-fake001/1/"
reset_env; PLAN=landed; run_scn h
eq H3 "a landed create adopted: rc 0 and its id, on both calls" "$GOT" "0/ga-fake001/0/ga-fake002"
reset_env; PLAN=fail,ok; TMPDIR_OVERRIDE="$ROOT/no/such/dir"; run_scn h
eq H4 "mktemp fails (TMPDIR is not a directory): the retry still works, only the stderr is lost" "$GOT" "0/ga-fake001/0/ga-fake002"

echo "── Step 7: the verdict bead ──"
reset_env; PLAN=ok; run_scn v
eq V5 "first create ok: block completes, id recorded" "$RC/$GOT" "0/ga-fake001"
eq V5 "one create, no read-back" "$EVT" "create#1"
eq V5 "title, type and labels are the ones the gate always sent" "$(cat "$CREATES")" "$(printf 'reviewer-verdict: fix/x (reviewer 1/2)\tchore\tgate-run:R1,reviewer-index:1,type:quality-gate-verdict,verdict:pending\t1')"
for f in 'gate_run: R1' 'branch: fix/x' 'author: alice' 'lens: LENS-1' 'This bead ID will be delivered to the reviewer session via nudge'; do
  case "$(cat "$DESC1")" in *"$f"*) ok "V5 description keeps [$f]" ;; *) bad "V5 description lost [$f]" ;; esac
done
rx V5 "the log carries the seconds the create took (secs=N)" "$OUT" 'secs=[0-9]+'

reset_env; PLAN=fail,ok; run_scn v
eq V1 "first create fails, second works: no abort, id recorded" "$RC/$GOT" "0/ga-fake001"
eq V1 "order: create, nap, read-back, create" "$EVT" "create#1 sleep:5 list create#2"
eq V1 "the abort path did not run" "$(wc -c < "$ABORT" | tr -d ' ')" "0"
has V1 "bd's stderr of the failed create is in the log" "$OUT" "invalid connection (simulated 1)"

reset_env; PLAN=fail,fail; run_scn v
eq V2 "both creates fail: the abort block still ends the admission" "$RC" "1"
has V2 "…with the same error line" "$OUT" "Failed to create verdict bead for reviewer 1. Aborting gate."
eq V2 "…the run is retired, THEN the marker goes to error" "$(tr '\n' '|' < "$ABORT")" "gate_abort_retire_run R1 M1 verdict bead for reviewer 1 could not be created|set_gate_status M1 error|"
eq V2 "two creates, each read back" "$EVT" "create#1 sleep:5 list create#2 list"
has V2 "stderr of the first attempt is in the log" "$OUT" "(simulated 1)"
has V2 "stderr of the last attempt is in the log" "$OUT" "(simulated 2)"
eq V2 "no temp file is left behind" "$NTMP" "0"

reset_env; PLAN=landed; run_scn v
eq V3 "the create lost its answer but the verdict bead exists: adopted, no abort" "$RC/$GOT" "0/ga-fake001"
eq V3 "…with ONE create (no orphan pending verdict)" "$EVT" "create#1 sleep:5 list"

reset_env; PLAN=fail,ok; LISTMODE=fail; run_scn v
eq V4 "the read-back fails: no second create, the abort runs" "$RC/$EVT" "1/create#1 sleep:5 list sleep:5 list sleep:5 list"
has V4 "the read-back's own stderr is in the log" "$OUT" "dolt unreachable"
eq V4 "…and the abort ran (run retired, then marker to error), it was not a set -e death" "$(tr '\n' '|' < "$ABORT")" "gate_abort_retire_run R1 M1 verdict bead for reviewer 1 could not be created|set_gate_status M1 error|"

reset_env; PLAN=landed; GRI=unknown; PRESEED="3|type:quality-gate-verdict,gate-run:unknown,reviewer-index:1,verdict:pending"; run_scn v
eq V6 "run id unknown (every failed run shares gate-run:unknown): only the bead with OUR token is adopted" "$RC/$GOT" "0/ga-fake004"

echo
echo "gate-l23lwma-bd-create-retry.selftest: $PASS passed, $FAIL failed"
echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):${FAILED_IDS:- nenhum}"
[ "$FAIL" -eq 0 ]
