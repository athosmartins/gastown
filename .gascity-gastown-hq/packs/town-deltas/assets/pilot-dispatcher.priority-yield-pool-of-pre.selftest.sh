#!/usr/bin/env bash
# pilot-dispatcher.priority-yield-pool-of-pre.selftest.sh — ga-8lvpx7l (bug, RARO of ga-09sqcl2): "could not read the bead" must not come back as a pool.
#
# THE BUG (the gate's finding on ga-09sqcl2, run ga-lb8gvms): _pilot_priority_pool_of_pre says which pool a bead goes to, for the pre-claim yield skip.
# For a bead it could not READ (empty or blank input, not JSON, not an object, a metadata that is not an object) it printed 'gastown.dog' — the
# default that belongs to a bead that WAS read and carries no pool route. "I could not read it" came back as a VALUE, and the value is not neutral:
# a P2+ bead "bound for gastown.dog" cedes to a P0/P1 that waits behind the dog pool, so a bead nobody could read was ceded on a guess and the
# sweep was not counted blind. Unreachable at its only call site today (_pilot_priority_pool_bound_pre parses the same JSON first), hence RARO;
# the trigger is a future caller without that guard.
#
# THE RULE UNDER TEST — three states, never two:
#   read + a pool route -> that pool · read + no route -> the dog pool (the rig-resolved case) · NOT readable -> nothing on stdout and a non-zero rc
#   ("cannot tell"). The call site hands the empty name on to _pilot_priority_yield_for, which does not cede on it and counts the sweep blind
#   (_pilot_priority_shares_or_blind).
#
# Written BEFORE the fix, and it must FAIL on a dispatcher without it: every U check and E2/E3 fail today. The C checks and E1/E4 are the controls
# that keep an "always print nothing" or a "never cede" mutant honest (they pass today and must keep passing).
#
# Only the dispatcher's own extract block is loaded (verbatim), with the real work-order library for the priority class; jq is the only tool on
# the sandbox PATH, so nothing here can reach the town. Exit 0 iff every check behaves as expected.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
WO_LIB="${PILOT_WORK_ORDER_LIB:-$SELF_DIR/scripts/work-order.sh}"

PASS=0
FAIL=0
FAILED=""        # ids of the checks that failed
FAILED_LINES=""  # their lines, printed again at the very end of the output (repro-lock's --expect reads only the last lines of it)
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%% *}"; FAILED_LINES="$FAILED_LINES  ✗ $*"$'\n'; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$WO_LIB" ]     || { echo "FATAL: work-order library not found at $WO_LIB" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }
# shellcheck disable=SC1090
. "$WO_LIB" || { echo "FATAL: cannot source $WO_LIB" >&2; exit 2; }
[ -n "${WORK_ORDER_JQ_DEFS:-}" ] || { echo "FATAL: $WO_LIB did not define WORK_ORDER_JQ_DEFS" >&2; exit 2; }

# vazio → FATAL (the rule is not in the dispatcher, there is nothing to test); falhou/ilegível (awk missing, file unreadable) → the same empty answer, the same FATAL
BLOCK="$(awk '/SELFTEST-EXTRACT pilot-priority-yield: BEGIN/{f=1;next} /SELFTEST-EXTRACT pilot-priority-yield: END/{f=0} f' "$DISPATCHER")"
[ -n "$BLOCK" ] || { echo "FATAL: no 'SELFTEST-EXTRACT pilot-priority-yield' block in $DISPATCHER (the rule is not there)" >&2; exit 2; }
case "$BLOCK" in
  *"_pilot_priority_pool_of_pre()"*) ;;
  *) echo "FATAL: _pilot_priority_pool_of_pre() is not in that block of $DISPATCHER" >&2; exit 2 ;;
esac

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-priority-yield-pool-of-pre-selftest.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city/.gc"
sandbox_path_init "$WORK" jq || exit 2

reset()  { rm -f "$WORK/log.txt"; }
warned() { grep -F -- $'warn\t' "$WORK/log.txt" 2>/dev/null | grep -qF -- "$1"; }

# run_py <script> [arg...] — the dispatcher block loaded verbatim in a subshell whose PATH holds only jq; the script reads its own arguments as $1...
run_py() {
  local _script="$1"
  shift
  (
    PATH="$SANDBOX_PATH"
    GC_CITY="$WORK/city"; DRY_RUN=0
    unset PILOT_PRIORITY_YIELD PILOT_PRIORITY_YIELD_OFF_FILE
    log()  { printf 'log\t%s\n'  "$*" >> "$WORK/log.txt"; }
    warn() { printf 'warn\t%s\n' "$*" >> "$WORK/log.txt"; }
    eval "$BLOCK"
    eval "$_script"
  )
}

ASK_POOL='_o=$(_pilot_priority_pool_of_pre "$1"); _rc=$?; printf "[%s] rc=%s" "$_o" "$_rc"'

echo "pilot-dispatcher.priority-yield-pool-of-pre.selftest — a bead the pre-claim skip could not READ is not 'bound for gastown.dog' (ga-8lvpx7l)"

# ── U: a bead that cannot be read gets NO pool ───────────────────────────────────────────────────────────────────────────────
echo "U. a bead that cannot be read gets no pool: nothing on stdout and a non-zero rc (cannot tell)"
UN=0
u() { # <label> <json>
  local _out
  UN=$((UN + 1))
  # vazio (the subshell printed nothing: the helper never ran) → bad, never ok; falhou/ilegível (the non-zero rc IS the answer asserted here) → taken from the rc the script prints, and 126/127 (not runnable / not found) are no answer
  _out="$(run_py "$ASK_POOL" "$2")"
  case "$_out" in
    "[] rc=126"|"[] rc=127") bad "U$UN ($1): the helper did not run: $_out" ;;
    "[] rc=0")               bad "U$UN ($1): printed no pool but still answered rc 0 (success): $_out" ;;
    "[] rc="[1-9]*)          ok  "U$UN ($1) → no pool, rc != 0 (cannot tell)" ;;
    "["*)                    bad "U$UN ($1) was given a pool: got $_out" ;;
    *)                       bad "U$UN ($1): the helper printed nothing at all (it never ran?): '$_out'" ;;
  esac
}
u "empty input"                                  ''
u "blank input"                                  '   '
u "not JSON"                                     'not json {'
u "truncated JSON"                               '{"id":"x","metadata":{"gc.routed_to":"wa-wor'
u "JSON null"                                    'null'
u "JSON array"                                   '[]'
u "JSON string"                                  '"wa-worker"'
u "JSON number"                                  '42'
u "an array wrapping a routed bead"              '[{"id":"x","metadata":{"gc.routed_to":"wa-worker"}}]'
u "metadata is a string"                         '{"id":"x","metadata":"wa-worker"}'
u "metadata is an array"                         '{"id":"x","metadata":["gc.routed_to","wa-worker"]}'

# ── C: controls — a bead that WAS read keeps the answer it always had ───────────────────────────────────────────────────────────
echo "C. controls: a bead that was read keeps its answer (rc 0)"
CN=0
c() { # <label> <json> <want>
  local _out
  CN=$((CN + 1))
  _out="$(run_py "$ASK_POOL" "$2")"
  [ "$_out" = "[$3] rc=0" ] && ok "C$CN ($1) → '$3', rc 0" || bad "C$CN ($1): wanted '[$3] rc=0', got '$_out'"
}
c "routed to wa-worker"                          '{"id":"x","metadata":{"gc.routed_to":"wa-worker"}}'                         wa-worker
c "routed to ps-worker"                          '{"id":"x","metadata":{"gc.routed_to":"ps-worker"}}'                         ps-worker
c "routed to gastown.dog"                        '{"id":"x","metadata":{"gc.routed_to":"gastown.dog"}}'                       gastown.dog
c "no route, explicit story.rig (rig-resolved)"  '{"id":"x","metadata":{"story.rig":"hq"}}'                                   gastown.dog

# ── E: the consequence at the yield — an unreadable bead is not ceded on a guess, and the sweep says it was blind ─────────────────
echo "E. end to end: _pilot_priority_yield_for with the pool the call site hands it"
mk() { jq -cn --arg id "$1" --argjson m "$2" '{id: $id, issue_type: "task", status: "open", priority: 2, created_at: "2026-10-01T00:00:00Z", metadata: $m}'; }
W_DOG='_PY_WAIT_ID=w1; _PY_WAIT_PRIO=1; _PY_WAIT_RIG=hq; _PY_WAIT_KIND=pool; _PY_WAIT_POOL=gastown.dog; _PY_WAIT_LIVE=1; _PY_WAIT_MAX=1'
W_GLOBAL='_PY_WAIT_ID=w1; _PY_WAIT_PRIO=1; _PY_WAIT_RIG=wa; _PY_WAIT_KIND=global; _PY_WAIT_POOL=global; _PY_WAIT_LIVE=19; _PY_WAIT_MAX=19'
# the pre-claim skip's own expression (dispatch_lane), one P2 candidate against one recorded head waiter
ASK_YIELD='_pilot_priority_yield_for "$1" "$(_pilot_priority_pool_of_pre "$1")" && echo CEDES || echo DISPATCHES; echo "BLIND=$_PY_BLIND"'
CEDES_CLEAN="$(printf 'CEDES\nBLIND=0')"
DISPATCH_CLEAN="$(printf 'DISPATCHES\nBLIND=0')"
DISPATCH_BLIND="$(printf 'DISPATCHES\nBLIND=1')"

reset; out="$(run_py "$W_DOG; $ASK_YIELD" "$(mk d1 '{"gc.routed_to":"gastown.dog"}')")"
[ "$out" = "$CEDES_CLEAN" ] \
  && ok "E1 (control) a readable P2 routed to gastown.dog CEDES to a P1 waiting behind the dog pool, and the sweep is not blind" \
  || bad "E1 (control) a readable dog P2 against a dog-pool waiter: wanted CEDES / BLIND=0, got: $out"

reset; out="$(run_py "$W_DOG; $ASK_YIELD" "$(mk g1 '"oops"')")"
if [ "$out" = "$DISPATCH_BLIND" ] && warned "CANNOT TELL whether a session of '?' (for g1)"; then
  ok "E2 a P2 whose metadata cannot be read is NOT ceded to a dog-pool waiter, the sweep is counted blind and the log says so"
else
  bad "E2 a P2 whose metadata cannot be read was ceded on a guess (or not counted blind): wanted DISPATCHES / BLIND=1 + the CANNOT TELL warning, got: $(printf '%s' "$out" | tr '\n' ' ') log: $(cat "$WORK/log.txt" 2>/dev/null | tr '\n' ' ' | cut -c1-120)"
fi

reset; out="$(run_py "$W_GLOBAL; $ASK_YIELD" "$(mk g2 '["oops"]')")"
if [ "$out" = "$DISPATCH_BLIND" ] && warned "CANNOT TELL whether a session of '?' (for g2)"; then
  ok "E3 against a GLOBAL-cap waiter an unreadable P2 is still 'cannot tell' (blind, logged), not a quiet 'gastown.dog is outside the cap'"
else
  bad "E3 an unreadable P2 against a global-cap waiter was answered with a pool instead of 'cannot tell': wanted DISPATCHES / BLIND=1 + the warning, got: $(printf '%s' "$out" | tr '\n' ' ')"
fi

reset; out="$(run_py "$W_DOG; $ASK_YIELD" "$(mk r1 '{"gc.routed_to":"wa-worker"}')")"
[ "$out" = "$DISPATCH_CLEAN" ] \
  && ok "E4 (control) a readable P2 routed to wa-worker does not compete with a dog-pool waiter: DISPATCHES, and the sweep is not blind" \
  || bad "E4 (control) a readable wa-worker P2 against a dog-pool waiter: wanted DISPATCHES / BLIND=0, got: $out"

# ── the run itself must be whole ────────────────────────────────────────────────────────────────────────────────────────────────
EXPECTED=19
[ $((PASS + FAIL)) -eq "$EXPECTED" ] || { echo "FATAL: ran $((PASS + FAIL)) checks, expected $EXPECTED — this selftest is broken" >&2; exit 2; }

echo
echo "PASS=$PASS FAIL=$FAIL"
if [ -n "$FAILED" ]; then
  echo "FAILED-CHECKS:$FAILED"
  printf '%s' "$FAILED_LINES" | tail -8
fi
[ "$FAIL" -eq 0 ]
