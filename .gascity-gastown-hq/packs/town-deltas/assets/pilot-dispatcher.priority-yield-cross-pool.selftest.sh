#!/usr/bin/env bash
# pilot-dispatcher.priority-yield-cross-pool.selftest.sh — ga-09sqcl2 (P0 bug): the priority yield (ga-5fn5p3) held P2/P3 of an
# idle pool behind a P1 that was stuck at the cap of ANOTHER pool.
#
# MEDIDO 14/12: "cedida a P0/P1" 10-23x/h; 13:34 wa-tbn894.1, wa-5nl4cb, wa-2fl7wc, wa-w2ixi3.1 (P2 of WA) were ceded to the P1 ps-q66h.13, which
# waited for the ps-worker pool (1 active >= 1 max) while wa-worker had live=3 < 10 and the global count was 13/19. That P1 can NEVER use a
# wa-worker slot, so holding WA back bought it nothing and idled the whole WA pool.
#
# THE RULE UNDER TEST: a P2+ candidate cedes only when the head waiter waits for the SAME capacity the candidate would take:
#   * the waiter is stuck at the cap of pool X  -> only candidates of pool X cede (another pool, with room, dispatches);
#   * the waiter is queued behind the GLOBAL session cap (ga-jezvn: wa-worker + ps-worker + gate-reviewer) -> candidates of wa-worker and
#     ps-worker cede (they take the same global slot); gastown.dog is outside that cap (ga-jezvn header) and dispatches;
#   * "I cannot tell which capacity the waiter waits for" -> nothing cedes on a guess and the sweep says it was blind.
# Written BEFORE the fix, and it must FAIL on a dispatcher without it (R1, R3b, R4, R5, R6, R7 fail today; R2 and R3a are the controls that keep a
# "never cede" mutant honest).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
WO_LIB="${PILOT_WORK_ORDER_LIB:-$SELF_DIR/scripts/work-order.sh}"
PPV_LIB="${PILOT_POOL_VETOES_LIB:-$SELF_DIR/scripts/pool-probe-vetoes.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
FAILED=""
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%% *}"; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$WO_LIB" ]     || { echo "FATAL: work-order library not found at $WO_LIB" >&2; exit 2; }
[ -f "$PPV_LIB" ]    || { echo "FATAL: pool-probe-vetoes library not found at $PPV_LIB" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }
# shellcheck disable=SC1090
. "$WO_LIB" || { echo "FATAL: cannot source $WO_LIB" >&2; exit 2; }
[ -n "${WORK_ORDER_JQ_DEFS:-}" ] || { echo "FATAL: $WO_LIB did not define WORK_ORDER_JQ_DEFS" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
BLOCK="$(awk '/SELFTEST-EXTRACT pilot-priority-yield: BEGIN/{f=1;next} /SELFTEST-EXTRACT pilot-priority-yield: END/{f=0} f' "$DISPATCHER")"
[ -n "$BLOCK" ] || { echo "FATAL: no 'SELFTEST-EXTRACT pilot-priority-yield' block in $DISPATCHER (the rule is not there)" >&2; exit 2; }
PROJECT_SRC="$(fn_src _pilot_priority_project_emit)"
[ -n "$PROJECT_SRC" ] || { echo "FATAL: _pilot_priority_project_emit() not found in $DISPATCHER" >&2; exit 2; }
FUNCS="$BLOCK
$PROJECT_SRC"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-priority-yield-selftest.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city/.gc" "$WORK/store"

# Fake bd (a real executable: `timeout` exec()s it). `show` answers from $W/show.<id>.json; every WRITE is recorded.
cat > "$WORK/bin/bd" <<'BDEOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
args="$*"
case "$args" in
  *" show "*)
    id=""; prev=""
    for a in "$@"; do [ "$prev" = "show" ] && id="$a"; prev="$a"; done
    [ -f "$W/show.$id.json" ] && { cat "$W/show.$id.json"; exit 0; }
    exit 1 ;;
  *" list "*)
    [ -e "$W/bd.list.fail" ] && exit 1
    asg=""; prev=""
    for a in "$@"; do [ "$prev" = "--assignee" ] && asg="$a"; case "$a" in --assignee=*) asg="${a#--assignee=}" ;; esac; prev="$a"; done
    [ -f "$W/inprog.$asg.json" ] && { cat "$W/inprog.$asg.json"; exit 0; }
    echo '[]'; exit 0 ;;
  *" label "*|*" update "*) echo "$args" >> "$W/bd.writes"; [ -e "$W/bd.update.fail" ] && exit 1; exit 0 ;;
esac
exit 0
BDEOF
# Fake gc (ga-qmfm8r): records every call on ONE line in $W/gc.calls (newlines of the mail body flattened) and fails iff $W/gc.fail exists.
cat > "$WORK/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
printf 'CALL %s\n' "$(printf '%s ' "$@" | tr '\n' ' ')" >> "$W/gc.calls"
case "$*" in
  *"session list"*)
    [ -e "$W/sessions.fail" ] && exit 1
    if [ -f "$W/sessions.json" ]; then cat "$W/sessions.json"; else echo '{"ok":true,"schema_version":"1","sessions":[],"summary":{}}'; fi
    exit 0 ;;
esac
[ -e "$W/gc.fail" ] && exit 1
exit 0
GCEOF
cat > "$WORK/bin/timeout" <<'TOEOF'
#!/usr/bin/env bash
shift
exec "$@"
TOEOF
chmod +x "$WORK/bin/bd" "$WORK/bin/gc" "$WORK/bin/timeout"
sandbox_path_init "$WORK" jq || exit 2

reset() { rm -f "$WORK"/cap.* "$WORK"/bd.writes "$WORK"/log.txt "$WORK"/unmark.log "$WORK"/show.*.json "$WORK"/crew.* "$WORK"/builders.* "$WORK/city/.gc/priority-yield.off" "$WORK"/gc.calls "$WORK"/gc.fail "$WORK"/unservable.state "$WORK"/sessions.json "$WORK"/sessions.fail "$WORK"/inprog.*.json "$WORK"/bd.list.fail "$WORK"/bd.update.fail "$WORK"/owner.inactive.* "$WORK"/stall.state "$WORK"/stall.state.tmp.*; }
logged()   { grep -qF -- "$1" "$WORK/log.txt" 2>/dev/null; }
warned()   { grep -qF -- "warn	"  "$WORK/log.txt" 2>/dev/null && grep -F -- "warn	" "$WORK/log.txt" | grep -qF -- "$1"; }
writes()   { [ -f "$WORK/bd.writes" ] && wc -l < "$WORK/bd.writes" | tr -d ' ' || echo 0; }
mails()     { local n; n=$(grep -c 'mail send mayor' "$WORK/gc.calls" 2>/dev/null) || true; echo "${n:-0}"; }
gc_calls()  { [ -f "$WORK/gc.calls" ] && wc -l < "$WORK/gc.calls" | tr -d ' ' || echo 0; }
cap_calls() { [ -f "$WORK/cap.calls" ] && wc -l < "$WORK/cap.calls" | tr -d ' ' || echo 0; }

# bead <id> <priority|-> <routed_to|-> <store> [type] [label,label...] — one bead as the emit's ordered population carries it.
bead() {
  local _p="$2" _r="$3"
  jq -cn --arg id "$1" --arg p "$_p" --arg r "$_r" --arg s "$4" --arg t "${5:-task}" --arg l "${6:-}" '
    {id: $id, issue_type: $t, status: "open", created_at: "2026-10-01T00:00:00Z", _emit_store: $s,
     metadata: (if $r == "-" then {} else {"gc.routed_to": $r} end)}
    + (if $l == "" then {} else {labels: ($l | split(","))} end)
    + (if $p == "-" then {} elif $p == "str" then {priority: "2"} else {priority: ($p | tonumber)} end)'
}
arr() { local _o="" _b; for _b in "$@"; do _o="${_o:+$_o,}$_b"; done; printf '[%s]' "$_o"; }

# cap <pool> <live> <max> — the stubbed pool-cap probe answers "full" iff live >= max. cap <pool> unreadable — the count cannot be read.
cap() { if [ "$2" = "unreadable" ]; then : > "$WORK/cap.$1.unreadable"; else printf '%s %s' "$2" "$3" > "$WORK/cap.$1"; fi; }

# run_py <script> — ONE sweep's worth of calls in one shell, the dispatcher block loaded verbatim, the lookups stubbed.
# stdout = whatever the script prints; the log lines land in $WORK/log.txt.
run_py() {
  local _script="$1"
  (
    PATH="$SANDBOX_PATH"
    SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    GC_CITY="$WORK/city"; DRY_RUN=0
    unset PILOT_PRIORITY_YIELD PILOT_PRIORITY_YIELD_OFF_FILE
    PILOT_PRIORITY_UNSERVABLE_FILE="$WORK/unservable.state"
    # shellcheck disable=SC1090
    . "$PPV_LIB" || exit 97
    log()  { printf 'log\t%s\n'  "$*" >> "$WORK/log.txt"; }
    warn() { printf 'warn\t%s\n' "$*" >> "$WORK/log.txt"; }
    # The pool-cap probe, stubbed: same contract as the real one (rc 0 = positively full, sets _PCAP_*; rc 1 = not full or cannot tell,
    # with _PCAP_COUNT_UNREADABLE=1 for "cannot tell"). Counts its calls.
    _pilot_pool_cap_full_for() {
      local _routed _live _max
      _PCAP_COUNT_UNREADABLE=""
      _routed=$(printf '%s' "$1" | jq -r '.metadata["gc.routed_to"] // ""' 2>/dev/null)
      echo "$_routed" >> "$WORK/cap.calls"
      [ -e "$WORK/cap.$_routed.unreadable" ] && { _PCAP_COUNT_UNREADABLE=1; return 1; }
      [ -f "$WORK/cap.$_routed" ] || return 1
      read -r _live _max < "$WORK/cap.$_routed"
      [ "$_live" -lt "$_max" ] && return 1
      _PCAP_POOL="$_routed"; _PCAP_LIVE="$_live"; _PCAP_MAX="$_max"
      return 0
    }
    rig_to_builders() { cat "$WORK/builders.$1" 2>/dev/null || true; }
    rig_has_persistent_crew_capability() { [ -e "$WORK/crew.$1" ]; }
    unmark_pool_builder() { echo "$1" >> "$WORK/unmark.log"; }
    _topup_pending_store() { [ -d "$WORK/store" ] && [ -e "$WORK/store.ok" ] && { printf '%s' "$WORK/store"; return 0; }; return 1; }
    # ga-2lca0l: the sweep's active-owner roster, stubbed (live + not asleep + not idle past the threshold); a name is inactive iff its marker exists.
    _session_is_active_owner() { [ -n "${1:-}" ] && [ ! -e "$WORK/owner.inactive.$1" ]; }
    _DEADWORKER_OK=1   # the sweep's roster is trustworthy (the dispatcher sets 0 when it is not); the L3e case overrides it
    PILOT_YIELD_STALL_FILE="$WORK/stall.state"
    eval "$FUNCS"
    eval "$_script"
  )
}

# scan_with <emit-array-json> — project the emit's population, then scan it (the order the dispatcher does it in).
scan_with() { printf '_pilot_priority_project_emit %q; _pilot_priority_waiting_scan; echo "WAIT=${_PY_WAIT_ID:-} BLIND=${_PY_BLIND}"' "$1"; }

echo "pilot-dispatcher.priority-yield-cross-pool.selftest — a P1 stuck at ITS pool's cap does not hold another pool back (ga-09sqcl2)"

P2WA="$(bead wa-p2 2 wa-worker wa)"
P2PS="$(bead ps-p2 2 ps-worker ps)"
P2DOG="$(bead dog-p2 2 gastown.dog hq)"
P1PS="$(bead ps-p1 1 ps-worker ps)"
POP="$(arr "$P1PS" "$P2WA" "$P2PS")"

# R1 — the measured case: P1 of PS at the ps-worker cap (1/1), wa-worker has room (3/10) -> the WA P2 DISPATCHES.
echo "R. the head waiter is stuck at the cap of ps-worker"
reset; cap ps-worker 1 1; cap wa-worker 3 10
out="$(run_py "$(scan_with "$POP"); _pilot_priority_yield_for '$P2WA' && echo CEDES || echo DISPATCHES")"
echo "$out" | grep -qx "WAIT=ps-p1 BLIND=0" && [ "$(echo "$out" | tail -1)" = "DISPATCHES" ] \
  && ok "R1 P1 of PS at ps-worker 1/1, wa-worker 3/10 → the P2 of WA DISPATCHES (the P1 can never use a wa-worker slot)" \
  || bad "R1 the WA P2 was held behind a PS P1 stuck at ps-worker's own cap: $out"

# R2 — control: the SAME pool still cedes (a "never cede" mutant would pass R1 and fail here).
reset; cap ps-worker 1 1; cap wa-worker 3 10
out="$(run_py "$(scan_with "$POP"); _pilot_priority_yield_for '$P2PS' && echo CEDES || echo DISPATCHES")"
[ "$(echo "$out" | tail -1)" = "CEDES" ] && ok "R2 (control) P2 of the SAME pool as the waiter (ps-worker) still CEDES" || bad "R2: $out"

# R3 — a waiter queued behind the GLOBAL cap (first-sight P1: it reaches the note after its own dispatch ended queued, not through the scan).
echo "R. the head waiter is queued behind the GLOBAL session cap (ga-jezvn)"
P1NEW="$(bead new-p1 1 - wa)"
reset
out="$(run_py "_pilot_priority_waiter_note '$P1NEW' wa-worker '' '' global; echo \"WAIT=\${_PY_WAIT_ID:-}\"; _pilot_priority_yield_for '$P2PS' && echo CEDES || echo DISPATCHES")"
echo "$out" | grep -qx "WAIT=new-p1" && [ "$(echo "$out" | tail -1)" = "CEDES" ] \
  && ok "R3a (control) global-cap waiter → a P2 of ps-worker CEDES (it takes the same global slot)" || bad "R3a: $out"
reset
out="$(run_py "_pilot_priority_waiter_note '$P1NEW' wa-worker '' '' global; _pilot_priority_yield_for '$P2WA' && echo CEDES || echo DISPATCHES")"
[ "$(echo "$out" | tail -1)" = "CEDES" ] && ok "R3a2 (control) global-cap waiter → a P2 of wa-worker CEDES" || bad "R3a2: $out"
reset
out="$(run_py "_pilot_priority_waiter_note '$P1NEW' wa-worker '' '' global; _pilot_priority_yield_for '$P2DOG' && echo CEDES || echo DISPATCHES")"
[ "$(echo "$out" | tail -1)" = "DISPATCHES" ] \
  && ok "R3b global-cap waiter → a P2 of gastown.dog DISPATCHES (the dog pool is outside the global cap, it takes none of that capacity)" \
  || bad "R3b a dog P2 was held for a waiter on the global cap it does not count in: $out"

# R4 — a dog P2 against a waiter stuck at a wa/ps pool cap.
reset; cap ps-worker 1 1
out="$(run_py "$(scan_with "$POP"); _pilot_priority_yield_for '$P2DOG' && echo CEDES || echo DISPATCHES")"
[ "$(echo "$out" | tail -1)" = "DISPATCHES" ] && ok "R4 P1 stuck at ps-worker's cap → a P2 of gastown.dog DISPATCHES" || bad "R4 dog P2 held behind a pool it does not share: $out"

# R5 — a waiter that was queued but whose capacity cannot be told: nothing cedes on a guess, the sweep says blind.
echo "R. cannot tell which capacity the waiter waits for"
reset
out="$(run_py "_pilot_priority_waiter_note '$P1NEW' '' '' '' ''; _pilot_priority_yield_for '$P2WA' && echo CEDES || echo DISPATCHES; echo \"BLIND=\$_PY_BLIND\"")"
echo "$out" | grep -qx "DISPATCHES" && echo "$out" | grep -qx "BLIND=1" \
  && ok "R5 waiter queued behind an UNKNOWN capacity → nothing cedes on a guess, and the sweep is counted blind" \
  || bad "R5 an unknown-capacity waiter still held work back (or was not counted blind): $out"

# R6 — the pool TOP-UP asks the same question by id.
echo "R. the pool top-up"
reset; cap ps-worker 1 1; : > "$WORK/store.ok"
printf '%s' "$P2WA" | jq -c '.' > "$WORK/show.wa-p2.json"
out="$(run_py "$(scan_with "$POP"); _pilot_priority_yield_for_id wa-worker wa-p2 && echo CEDES || echo DISPATCHES")"
[ "$(echo "$out" | tail -1)" = "DISPATCHES" ] && ok "R6 top-up of wa-worker for a P2 while the P1 is stuck at ps-worker's cap → NOT held" || bad "R6: $out"
reset; cap ps-worker 1 1; : > "$WORK/store.ok"
printf '%s' "$P2PS" | jq -c '.' > "$WORK/show.ps-p2.json"
out="$(run_py "$(scan_with "$POP"); _pilot_priority_yield_for_id ps-worker ps-p2 && echo CEDES || echo DISPATCHES")"
[ "$(echo "$out" | tail -1)" = "CEDES" ] && ok "R6b (control) top-up of ps-worker (the waiter's own pool) is still held" || bad "R6b: $out"

# R7 — the log line names the capacity the waiter waits for (13/12: it printed 'de ? ... waits behind ? ?/?', nobody could read who held whom).
echo "R. the log"
reset
out="$(run_py "_pilot_priority_waiter_note '$P1NEW' wa-worker '' '' global; _pilot_priority_yield_for '$P2PS' && _pilot_priority_yield_say ps-p2 'x'")"
logged "global" && ok "R7 a global-cap waiter is logged as waiting behind the GLOBAL cap" || bad "R7 the log never says the waiter is on the global cap: $(cat "$WORK/log.txt")"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ -z "$FAILED" ] || echo "FAILED-CHECKS:$FAILED"
[ "$FAIL" -eq 0 ]
