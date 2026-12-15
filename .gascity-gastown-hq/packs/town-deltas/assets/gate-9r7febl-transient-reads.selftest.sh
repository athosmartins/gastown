#!/usr/bin/env bash
# gate-9r7febl-transient-reads.selftest.sh (ga-9r7febl)
#
# BUG (Mayor 15/12, P0): the gate admits ~8 runs/h with a queue of 20 and room for 8. Census of 24 h of quality-gate-dispatcher.log
# (542 rounds, 14/12 09:00 -> 15/12 08:58, dog-3): 37% of the dispatcher's clock is rounds that END WITHOUT ADMITTING, and the biggest
# classes are one family — a READ that failed once, at once, ends the whole round, and the next sweep pays the full pre-admission again:
#   - the global variable-session count could not be read: 28 rounds / 98 min. The cached session list is older than its 120 s ceiling
#     (a refresh takes 50-79 s on the mini), the shim answers UNKNOWN in ~2 s and starts the detached refresh — the very refresh that
#     would have answered 60 s later;
#   - the claim's `bd show` of the marker failed: 24 rounds / 60 min ("claim read FAILED ... claiming nothing this sweep");
#   - a create (gate-run / verdict bead) failed in a Dolt brown-out, the READ-BACK that tells whether it landed failed in the same
#     brown-out, and gate_bd_create_id gave up after ONE attempt: 13 aborted admissions ("bd-create GAVE UP ... after 1 attempt(s)").
#
# CONTRACT pinned here (three states everywhere — has / has none / cannot tell; "cannot tell" is never "has none"):
#   1. an unreadable session count is read AGAIN, every GATE_VARIABLE_COUNT_POLL_SECS (default 10), for at most
#      GATE_VARIABLE_COUNT_WAIT_SECS (default 90; 0 = the old immediate fail-closed; anything outside 0-300 = 90). Still unreadable
#      after that = return 1 = the caller fails CLOSED exactly as before. A readable count is never delayed.
#   2. a claim read that FAILED is retried (GATE_CLAIM_READ_TRIES 1-5, default 3; GATE_CLAIM_READ_RETRY_SLEEP 0-60 s, default 8). A read
#      that ANSWERED ("raced away", "already dispatching") is never retried. All tries failed = the old WARN "claim read FAILED", exit 0,
#      nothing claimed.
#   3. a create whose READ-BACK could not answer re-asks (GATE_BD_READBACK_TRIES 1-5, default 3, GATE_BD_CREATE_RETRY_SLEEP between).
#      Only an ANSWERED "not there" lets a second create happen; every try unreadable = the old "bd-create UNKNOWN" and no second create.
#
# Usage: bash gate-9r7febl-transient-reads.selftest.sh        GATE_9R7_DISPATCHER=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_9R7_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
BASH_UT="${GATE_9R7_BASH:-bash}"

PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()  { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }
has() { case "$3" in *"$4"*) ok "$1 $2" ;; *) bad "$1 $2: [$4] is not in the output" ;; esac; }
nhas() { case "$3" in *"$4"*) bad "$1 $2: [$4] is in the output" ;; *) ok "$1 $2" ;; esac; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found"; exit 1; }
command -v timeout >/dev/null 2>&1 || { echo "FATAL: no 'timeout' on PATH — the gate itself needs it"; exit 1; }
echo "== gate-9r7febl-transient-reads.selftest (ga-9r7febl) =="

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/9r7febl.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin"

# ── live extraction from the dispatcher under test ──
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
extract_block() { sed -n "/# SELFTEST-EXTRACT ${1}: BEGIN/,/# SELFTEST-EXTRACT ${1}: END/p" "$DISPATCHER" | sed '1d;$d'; }

COUNT_FUNCS=""
for _f in gc_json_or_unknown _gate_tmux_variable_names _gate_variable_session_count_tmux _gate_variable_count_wait_retry _gate_variable_session_count; do
  COUNT_FUNCS="$COUNT_FUNCS
$(fn_src "$_f")"
done
[ -n "$(fn_src _gate_variable_session_count)" ] || { echo "FATAL: _gate_variable_session_count() not found"; exit 1; }
printf '%s\n' "$COUNT_FUNCS" > "$ROOT/count-funcs.sh"

CLAIM_BLOCK="$(extract_block claim-verify)"
[ -n "$CLAIM_BLOCK" ] || { echo "FATAL: could not extract the claim-verify block"; exit 1; }
printf '%s\n' "$CLAIM_BLOCK" > "$ROOT/claim-block.sh"

HELPER="$(extract_block gate-bd-create)"
[ -n "$HELPER" ] || { echo "FATAL: could not extract the gate-bd-create helper"; exit 1; }
printf '%s\n' "$HELPER" > "$ROOT/helper.sh"

# ════════════════════════════════════════════════════════════════════════════
# 1. the global variable-session count
# ════════════════════════════════════════════════════════════════════════════
cat > "$ROOT/bin/tmux" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
if [ -f "$W/tm.fail" ]; then echo "no server running on /tmp/tmux-501/gascity" >&2; exit 1; fi
[ -f "$W/tm.names" ] && cat "$W/tm.names"
exit 0
EOF
chmod +x "$ROOT/bin/tmux"
# fake shim: fails (UNKNOWN, rc 1, like the real one with a stale cache) for the first $W/shim.failn calls, then serves $W/shim.sessions
cat > "$ROOT/shim.sh" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
n=$(( $(cat "$W/shim.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$W/shim.n"
if [ "$n" -le "$(cat "$W/shim.failn" 2>/dev/null || echo 0)" ]; then
  echo "gc-session-list-cached: unknown — another process is refreshing and nothing usable was published within 2s (max-age 120s); no list served" >&2
  exit 1
fi
printf '{"sessions":[%s]}' "$(cat "$W/shim.sessions" 2>/dev/null)"
EOF
chmod +x "$ROOT/shim.sh"

cnt_reset() { rm -rf "$ROOT/w"; mkdir -p "$ROOT/w"; : > "$ROOT/w/tm.names"; }
# cnt_run — env knobs come from the caller's environment (T_WAIT, T_POLL); sleep is a stub that only advances $SECONDS
cnt_run() {
  (
    PATH="$ROOT/bin:$PATH"
    SELFTEST_WORK="$ROOT/w"; export SELFTEST_WORK
    GC_CITY="test-city"; GATE_SESSION_LIST_SHIM="$ROOT/shim.sh"; export GATE_SESSION_LIST_SHIM
    unset GATE_VARIABLE_COUNT_WAIT_SECS GATE_VARIABLE_COUNT_POLL_SECS GC_VARIABLE_SESSION_COUNT_OVERRIDE GATE_VARIABLE_COUNT_VIA_TMUX 2>/dev/null || true
    [ -z "${T_WAIT+x}" ] || { GATE_VARIABLE_COUNT_WAIT_SECS="$T_WAIT"; export GATE_VARIABLE_COUNT_WAIT_SECS; }
    [ -z "${T_POLL+x}" ] || { GATE_VARIABLE_COUNT_POLL_SECS="$T_POLL"; export GATE_VARIABLE_COUNT_POLL_SECS; }
    [ -z "${T_OVERRIDE:-}" ] || GC_VARIABLE_SESSION_COUNT_OVERRIDE="$T_OVERRIDE"
    [ -z "${T_VIA_TMUX:-}" ] || { GATE_VARIABLE_COUNT_VIA_TMUX="$T_VIA_TMUX"; export GATE_VARIABLE_COUNT_VIA_TMUX; }
    log()  { printf 'log\t%s\n'  "$*" >> "$ROOT/w/log.txt"; }
    warn() { printf 'warn\t%s\n' "$*" >> "$ROOT/w/log.txt"; }
    sleep() { printf '%s\n' "$1" >> "$ROOT/w/sleeps"; SECONDS=$((SECONDS + ${1%%.*})); }
    . "$ROOT/count-funcs.sh"
    if _gate_variable_session_count; then echo 0 > "$ROOT/w/rc"; else echo 1 > "$ROOT/w/rc"; fi
    printf '%s' "${_GVSC_N:-}" > "$ROOT/w/n"
  )
}
c_rc()     { cat "$ROOT/w/rc" 2>/dev/null || echo "?"; }
c_n()      { cat "$ROOT/w/n" 2>/dev/null; }
c_shim()   { cat "$ROOT/w/shim.n" 2>/dev/null || echo 0; }
c_sleeps() { [ -f "$ROOT/w/sleeps" ] && wc -l < "$ROOT/w/sleeps" | tr -d ' ' || echo 0; }
c_slept()  { [ -f "$ROOT/w/sleeps" ] && awk '{s+=$1} END{print s+0}' "$ROOT/w/sleeps" || echo 0; }
c_log()    { cat "$ROOT/w/log.txt" 2>/dev/null; }
tm_names() { : > "$ROOT/w/tm.names"; local n; for n in "$@"; do printf '%s\n' "$n" >> "$ROOT/w/tm.names"; done; }

echo "── 1. the global variable-session count: an unreadable answer is awaited, not final ──"
unset T_WAIT T_POLL T_OVERRIDE T_VIA_TMUX

cnt_reset; tm_names wa-worker-adhoc-a gate-reviewer-adhoc-b gate-reviewer-adhoc-c; echo 2 > "$ROOT/w/shim.failn"; cnt_run
eq C1 "the shim is UNKNOWN twice, then serves: the count is read (rc 0)" "$(c_rc)" "0"
eq C1 "…the count is the 3 live tmux sessions" "$(c_n)" "3"
eq C1 "…asked 3 times, with the default 10 s poll between" "$(c_shim)/$(c_sleeps)/$(c_slept)" "3/2/20"
has C1 "…and the log says it is waiting" "$(c_log)" "waiting up to 90s"
has C1 "…and says it read the count after waiting" "$(c_log)" "read after"

cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; cnt_run
eq C2 "the shim never answers: rc 1 — the caller fails CLOSED, as before" "$(c_rc)" "1"
eq C2 "…the count is NOT a number (never 0 live)" "$(c_n)" ""
eq C2 "…it waited the whole default budget: 9 polls of 10 s" "$(c_sleeps)/$(c_slept)" "9/90"
eq C2 "…and asked 10 times in all (1 + 9)" "$(c_shim)" "10"

cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; T_WAIT=0 cnt_run
eq C3 "GATE_VARIABLE_COUNT_WAIT_SECS=0 is the old behaviour: rc 1 at once" "$(c_rc)" "1"
eq C3 "…one read, no wait" "$(c_shim)/$(c_sleeps)" "1/0"

for _v in abc -5 "" 1e3 301 99999; do
  cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; T_WAIT="$_v" cnt_run
  eq C4 "WAIT_SECS=[$_v] is not 0-300 s: the default 90 applies" "$(c_sleeps)/$(c_slept)" "9/90"
done
cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; T_WAIT=300 cnt_run
eq C4 "WAIT_SECS=300 is the top of the range: 30 polls" "$(c_sleeps)/$(c_slept)" "30/300"
cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; T_WAIT=30 T_POLL=5 cnt_run
eq C5 "WAIT_SECS=30, POLL_SECS=5: 6 polls of 5 s" "$(c_sleeps)/$(c_slept)" "6/30"
for _v in 0 -1 x 61 ""; do
  cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; T_POLL="$_v" cnt_run
  eq C5 "POLL_SECS=[$_v] is not 1-60 s: the default 10 applies" "$(c_sleeps)/$(c_slept)" "9/90"
done

cnt_reset; : > "$ROOT/w/tm.names"; touch "$ROOT/w/tm.fail"; echo 0 > "$ROOT/w/shim.failn"; cnt_run
eq C6 "tmux cannot be read (shim fine): still unreadable after the wait, rc 1" "$(c_rc)" "1"
eq C6 "…a dead tmux is never read as 0 live" "$(c_n)" ""
eq C6 "…the whole budget was spent" "$(c_sleeps)" "9"

cnt_reset; tm_names wa-worker-adhoc-a; echo 0 > "$ROOT/w/shim.failn"; cnt_run
eq C7 "a readable count is not delayed: rc 0, no sleep" "$(c_rc)/$(c_sleeps)/$(c_shim)" "0/0/1"
nhas C7 "…and the log stays quiet" "$(c_log)" "waiting"

cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; T_OVERRIDE=4 cnt_run
eq C8 "GC_VARIABLE_SESSION_COUNT_OVERRIDE still short-circuits everything" "$(c_rc)/$(c_n)/$(c_shim)/$(c_sleeps)" "0/4/0/0"
cnt_reset; tm_names wa-worker-adhoc-a; echo 999 > "$ROOT/w/shim.failn"; T_OVERRIDE=abc cnt_run
eq C8 "a non-numeric override is unreadable: rc 1, and no wait (nothing to wait for)" "$(c_rc)/$(c_sleeps)" "1/0"

# ════════════════════════════════════════════════════════════════════════════
# 2. the claim's read of the marker
# ════════════════════════════════════════════════════════════════════════════
# fake bd: `show` answers per call index from $CLAIM_PLAN (comma list, the last entry repeats): fail | queued | raced | dispatching
cat > "$ROOT/claim-harness.sh" <<'EOF'
set -euo pipefail
GC_CITY=/fake/city; MARKER_ID=m-9r7febl
W="$T"; : > "$W/sleeps"; : > "$W/shows"
log()  { echo "LOG: $*"; }
warn() { echo "WARN: $*"; }
sleep() { echo "$1" >> "$W/sleeps"; }
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  local n o
  n=$(( $(wc -l < "$W/shows" | tr -d ' ') + 1 )); echo "$n" >> "$W/shows"
  o=$(printf '%s' "$CLAIM_PLAN" | cut -d, -f"$n"); [ -n "$o" ] || o=$(printf '%s' "$CLAIM_PLAN" | awk -F, '{print $NF}')
  case "$o" in
    fail)        echo "[mysql] packets.go:58 read tcp: i/o timeout" >&2; return 1 ;;
    queued)      printf '%s' '[{"id":"m-9r7febl","labels":["type:quality-gate-marker","gate-status:queued"]}]' ;;
    raced)       printf '%s' '[{"id":"m-9r7febl","labels":["type:quality-gate-marker","gate-status:running"]}]' ;;
    dispatching) printf '%s' '[{"id":"m-9r7febl","labels":["type:quality-gate-marker","gate-status:dispatching"]}]' ;;
  esac
}
. "$BLK/claim-block.sh"
echo FELL-THROUGH
EOF
claim_run() {  # $1 = plan   env: T_TRIES T_NAP (optional)
  local T="$ROOT/claim.$RANDOM$RANDOM"; mkdir -p "$T"
  # `env`, not a bare prefix: an assignment that comes out of an expansion is a command word, not an assignment
  OUT=$(env T="$T" BLK="$ROOT" CLAIM_PLAN="$1" \
        ${T_TRIES+GATE_CLAIM_READ_TRIES="$T_TRIES"} ${T_NAP+GATE_CLAIM_READ_RETRY_SLEEP="$T_NAP"} \
        "$BASH_UT" "$ROOT/claim-harness.sh" 2>&1); RC=$?
  NSHOW=$(wc -l < "$T/shows" | tr -d ' '); NSLEEP=$(wc -l < "$T/sleeps" | tr -d ' '); SLEPT=$(awk '{s+=$1} END{print s+0}' "$T/sleeps")
}
echo "── 2. the claim read: a read that FAILED is asked again, a read that ANSWERED is final ──"
unset T_TRIES T_NAP

claim_run "fail,queued"
has K1 "one failed read, then the marker queued: the claim goes on" "$OUT" "FELL-THROUGH"
eq K1 "…two reads, one 8 s nap" "$NSHOW/$NSLEEP/$SLEPT" "2/1/8"
nhas K1 "…and no 'raced away' (it was never a race)" "$OUT" "raced away"

claim_run "fail,fail,queued"
has K2 "two failed reads, then queued: still goes on (3 tries)" "$OUT" "FELL-THROUGH"
eq K2 "…three reads, two naps" "$NSHOW/$NSLEEP" "3/2"

claim_run "fail"
eq K3 "every read fails: exit 0, nothing claimed" "$RC" "0"
nhas K3 "…never reaches the claim" "$OUT" "FELL-THROUGH"
has K3 "…says 'claim read FAILED' (the old line, same words)" "$OUT" "claim read FAILED"
eq K3 "…after exactly 3 reads and 2 naps" "$NSHOW/$NSLEEP" "3/2"

claim_run "raced"
eq K4 "a read that answered 'not queued' is a race: 1 read, no nap, exit 0" "$RC/$NSHOW/$NSLEEP" "0/1/0"
has K4 "…and says raced away" "$OUT" "raced away"
claim_run "dispatching"
eq K5 "a read that answered 'dispatching' is final too: 1 read, no nap" "$RC/$NSHOW/$NSLEEP" "0/1/0"
claim_run "queued"
has K6 "a healthy read goes straight on" "$OUT" "FELL-THROUGH"
eq K6 "…1 read, no nap" "$NSHOW/$NSLEEP" "1/0"

T_TRIES=1 claim_run "fail,queued"
eq K7 "GATE_CLAIM_READ_TRIES=1 is the old behaviour: one read, FAILED" "$NSHOW/$NSLEEP/$RC" "1/0/0"
has K7 "…says claim read FAILED" "$OUT" "claim read FAILED"
for _v in x 0 6 -1 ""; do
  T_TRIES="$_v" claim_run "fail"
  eq K8 "TRIES=[$_v] is not 1-5: the default 3 applies" "$NSHOW" "3"
done
T_TRIES=5 claim_run "fail"
eq K8 "TRIES=5 is the top of the range" "$NSHOW/$NSLEEP" "5/4"
T_NAP=0 claim_run "fail,queued"
eq K9 "RETRY_SLEEP=0: the retry happens without a nap" "$NSHOW/$NSLEEP" "2/0"
T_NAP=60 claim_run "fail,queued"
eq K9 "RETRY_SLEEP=60 is the top of the range" "$SLEPT" "60"
for _v in soon -3 61 ""; do
  T_NAP="$_v" claim_run "fail,queued"
  eq K9 "RETRY_SLEEP=[$_v] is not 0-60 s: the default 8 applies" "$SLEPT" "8"
done

# ════════════════════════════════════════════════════════════════════════════
# 3. gate_bd_create_id: the read-back that cannot answer is asked again
# ════════════════════════════════════════════════════════════════════════════
cat > "$ROOT/create-harness.sh" <<'EOF'
set -euo pipefail
W="$T"; : > "$W/events"; : > "$W/store.jsonl"; : > "$W/nlist"; : > "$W/ncreate"
GC_CITY="$W/city"; mkdir -p "$GC_CITY" "$W/tmp"; export TMPDIR="$W/tmp"
log()  { echo "LOG: $*"; }
warn() { echo "WARN: $*"; }
sleep() { echo "sleep:$1" >> "$W/events"; }
pick() {  # <plan> <n> — the n-th entry of a comma list, the last one repeats
  local o; o=$(printf '%s' "$1" | cut -d, -f"$2"); [ -n "$o" ] || o=$(printf '%s' "$1" | awk -F, '{print $NF}'); printf '%s' "$o"
}
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  local verb="${1:-}"; shift || true
  case "$verb" in
    create)
      local title="$1" desc="" js=0 n o; shift; local labels=()
      while [ $# -gt 0 ]; do case "$1" in -l) labels+=("$2"); shift 2 ;; -d) desc="$2"; shift 2 ;; --json) js=1; shift ;; *) shift ;; esac; done
      echo x >> "$W/ncreate"; n=$(wc -l < "$W/ncreate" | tr -d ' '); echo "create#$n" >> "$W/events"
      o=$(pick "$CREATE_PLAN" "$n")
      case "$o" in
        ok|landed)
          local id="ga-fake$(printf '%03d' "$n")" lj
          lj=$(printf '%s\n' ${labels[@]+"${labels[@]}"} | jq -R . | jq -sc .)
          jq -nc --arg id "$id" --arg d "$desc" --argjson l "$lj" '{id:$id,description:$d,labels:$l}' >> "$W/store.jsonl"
          if [ "$o" = landed ]; then echo "Error 1105: invalid connection (simulated $n)" >&2; return 1; fi
          printf '{"id":"%s"}\n' "$id" ;;
        *) echo "Error 1105: invalid connection (simulated $n)" >&2; return 1 ;;
      esac ;;
    list)
      local want=() n o wj; echo x >> "$W/nlist"; n=$(wc -l < "$W/nlist" | tr -d ' '); echo "list#$n" >> "$W/events"
      while [ $# -gt 0 ]; do case "$1" in -l) want+=("$2"); shift 2 ;; *) shift ;; esac; done
      o=$(pick "$LIST_PLAN" "$n")
      case "$o" in
        fail) echo "[mysql] packets.go:58 read tcp: i/o timeout" >&2; return 1 ;;
        ok)   wj=$(printf '%s\n' ${want[@]+"${want[@]}"} | jq -R . | jq -sc .)
              jq -s --argjson w "$wj" 'map(select(($w - .labels) | length == 0))' "$W/store.jsonl" ;;
      esac ;;
  esac
}
. "$BLK/helper.sh"
rc=0; gate_bd_create_id "verdict bead 1/1" "reviewer-verdict: fix/x" "desc" -t chore -l type:quality-gate-verdict -l verdict:pending || rc=$?
echo "@@RC=$rc ID=${GATE_BD_CREATED_ID:-}"
EOF
create_run() {  # $1 create plan, $2 list plan   env: T_RB T_NAP
  local T="$ROOT/create.$RANDOM$RANDOM"; mkdir -p "$T"
  OUT=$(env T="$T" BLK="$ROOT" CREATE_PLAN="$1" LIST_PLAN="$2" \
        ${T_RB+GATE_BD_READBACK_TRIES="$T_RB"} ${T_NAP+GATE_BD_CREATE_RETRY_SLEEP="$T_NAP"} \
        "$BASH_UT" "$ROOT/create-harness.sh" 2>&1); RC=$?
  EVT=$(tr '\n' ' ' < "$T/events" | sed 's/ $//'); GOT=$(printf '%s\n' "$OUT" | sed -n 's/^@@//p' | head -1)
  NCREATE=$(grep -c '^create#' "$T/events" || true)
}
echo "── 3. gate_bd_create_id: only an ANSWERED 'not there' lets a second create happen ──"
unset T_RB T_NAP

create_run "fail,ok" "fail,ok"
eq B1 "the read-back fails once, then answers 'not there': the second create happens and works" "$GOT" "RC=0 ID=ga-fake002"
eq B1 "…create, nap, read-back (fails), nap, read-back (answers), create" "$EVT" "create#1 sleep:5 list#1 sleep:5 list#2 create#2"

create_run "fail,ok" "fail"
eq B2 "the read-back never answers: no second create, the old UNKNOWN outcome (rc 1, no id)" "$GOT" "RC=1 ID="
eq B2 "…three read-backs with a nap before each of them, ONE create" "$EVT" "create#1 sleep:5 list#1 sleep:5 list#2 sleep:5 list#3"
has B2 "…and the log says UNKNOWN" "$OUT" "bd-create UNKNOWN"
has B2 "…and GAVE UP after 1 attempt, as before" "$OUT" "bd-create GAVE UP: verdict bead 1/1 after 1 attempt(s)"

create_run "landed" "fail,ok"
eq B3 "the create lands with its answer lost, the first read-back fails, the second finds it: adopted" "$GOT" "RC=0 ID=ga-fake001"
eq B3 "…with ONE create (no duplicate)" "$NCREATE" "1"

create_run "ok" "ok"
eq B4 "a healthy create: one create, no read-back, no nap" "$EVT/$GOT" "create#1/RC=0 ID=ga-fake001"

create_run "fail,fail" "ok,ok"
eq B5 "both creates fail and each read-back ANSWERS: the old two-attempt shape, unchanged" "$EVT" "create#1 sleep:5 list#1 create#2 list#2"

T_RB=1 create_run "fail,ok" "fail"
eq B6 "GATE_BD_READBACK_TRIES=1 is the old behaviour: one read-back, then UNKNOWN" "$EVT" "create#1 sleep:5 list#1"
for _v in x 0 6 -1 ""; do
  T_RB="$_v" create_run "fail,ok" "fail"
  eq B7 "READBACK_TRIES=[$_v] is not 1-5: the default 3 applies" "$(grep -c '^list#' <<<"$(tr ' ' '\n' <<<"$EVT")")" "3"
done
T_RB=5 create_run "fail,ok" "fail"
eq B7 "READBACK_TRIES=5 is the top of the range" "$(grep -c '^list#' <<<"$(tr ' ' '\n' <<<"$EVT")")" "5"
T_NAP=0 create_run "fail,ok" "fail,ok"
eq B8 "RETRY_SLEEP=0: the read-back is asked again without a nap" "$EVT" "create#1 list#1 list#2 create#2"

echo
echo "gate-9r7febl-transient-reads.selftest: $PASS passed, $FAIL failed"
echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):${FAILED_IDS:- nenhum}"
[ "$FAIL" -eq 0 ]
