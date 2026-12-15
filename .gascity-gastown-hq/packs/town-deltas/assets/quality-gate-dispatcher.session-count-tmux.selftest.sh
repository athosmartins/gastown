#!/usr/bin/env bash
# quality-gate-dispatcher.session-count-tmux.selftest.sh — ga-byzxcno.1
#
# BUG (measured 15/12 01:50, load 77-90): the gate's global variable-session cap (ga-jezvn: wa-worker + ps-worker +
# gate-reviewer, GC_VARIABLE_SESSION_MAX) counted LIVE sessions with a direct `gc session list --json`. With a hot Dolt that
# read costs 13-75 s (CPU ~1.2 s — about 90% of it is waiting on Dolt) whatever the session count, so it blew its budget and
# the gate failed CLOSED ("cannot read the global variable-session count … fail CLOSED"): no reviewer opened, the queue grew
# 12 → 15 markers, 3 times in one hour. The same list is read, again with no budget, by Phase C's roster
# (gate_phase_c_roster) — "unreadable this sweep" 7 times in that hour.
#
# CONTRACT asserted here (three states everywhere — has N / has none / cannot tell; "cannot tell" is never 0):
#   - the count comes from the sessions that are ALIVE in the local tmux server (no Dolt: 8 ms) PLUS the sessions the
#     controller accepted but has not started (state creating / start-pending: they have no tmux yet) taken from the shared
#     single-flight cache of `gc session list` (scripts/gc-session-list-cached.sh, watcher mode: the gate never waits on a Dolt read; at most the
#     shim starts the one detached refresh every watcher shares);
#   - a pending session that already has its tmux session is counted ONCE; a pending session with no name is counted (over-count
#     only delays an admission);
#   - the remote templates (gate-reviewer-remote-*, wa-worker-remote*) and everything that is not wa-worker / ps-worker /
#     gate-reviewer are NOT in the cap;
#   - tmux that cannot be read, or no cache inside the accepted age (absent / too old / not a session list), fails CLOSED and
#     says so — exactly as before; an EMPTY answer (0 sessions) is a real 0;
#   - GC_VARIABLE_SESSION_COUNT_OVERRIDE still short-circuits everything; GATE_VARIABLE_COUNT_VIA_TMUX=0 is the rollback to the
#     old direct read (its contract stays pinned by quality-gate-dispatcher.global-cap-fail-closed.selftest.sh);
#   - Phase C's roster read goes through the same cache and never makes an uncoordinated live call (it only ever CONFIRMS a
#     reviewer dead from a closed session, and a stale roster can only make it say "keep waiting").
#
# How it runs (same method as quality-gate-dispatcher.global-cap-fail-closed.selftest.sh): the cap block is extracted VERBATIM
# from the script under test and evaluated in a `set -euo pipefail` subshell against REAL executables on a sandbox PATH (fake
# `gc`, fake `tmux`; the real shim script under scripts/). Scenarios marked RED-on-base fail on the unmodified gate.
#
# All scenario state lives in FILES under $WORK ($(…) swallows variable assignments). Bash 3.2 compatible.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="${GATE_DISPATCHER_PATH:-$SELF_DIR/quality-gate-dispatcher.sh}"
SHIM="${GATE_SHIM_PATH:-$SELF_DIR/../../../scripts/gc-session-list-cached.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

[ -f "$GATE" ] || { echo "FATAL: gate dispatcher not found at $GATE" >&2; exit 2; }
[ -f "$SHIM" ] || { echo "FATAL: session-list cache shim not found at $SHIM" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$GATE"; }

# every function the cap block / the roster may call; a name the file does not define (the base) just comes back empty
FUNCS=""
for _f in gc_json_or_unknown gc_variable_session_count _gate_variable_session_count _gate_tmux_variable_names _gate_variable_session_count_tmux; do
  FUNCS="$FUNCS
$(fn_src "$_f")"
done
[ -n "$(fn_src gc_json_or_unknown)" ] || { echo "FATAL: gc_json_or_unknown() not found in $GATE" >&2; exit 2; }
ROSTER_FUNCS="$(fn_src gc_json_or_unknown)
$(fn_src gate_phase_c_roster)"
[ -n "$(fn_src gate_phase_c_roster)" ] || { echo "FATAL: gate_phase_c_roster() not found in $GATE" >&2; exit 2; }

BLOCK="$(awk '/^# ── ga-jezvn: GLOBAL variable-session cap, shared with pilot-dispatcher\.sh/{f=1} /^# ── Step 0b-1 \(ga-cw4pm\)/{f=0} f' "$GATE")"
[ -n "$BLOCK" ] || { echo "FATAL: could not extract the ga-jezvn cap block from $GATE (header moved?)" >&2; exit 2; }

command -v timeout >/dev/null 2>&1 || { echo "FATAL: no 'timeout' on PATH — the gate itself needs it" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-sesscount-tmux-selftest.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/cache"
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }
sandbox_path_init "$WORK" jq timeout bash python3 || exit 2

# Fake gc: counts `session list` calls; behaviour steered by files in $SELFTEST_WORK. `exec sleep` so `timeout` can kill it.
cat > "$WORK/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
case "$*" in
  *"session list"*)
    echo x >> "$W/list.calls"
    [ -f "$W/sl.sleep" ] && exec sleep "$(cat "$W/sl.sleep")"
    if [ -f "$W/sl.fail" ]; then echo "boom" >&2; exit 1; fi
    cat "$W/sl.json"; exit 0 ;;
  *) echo "$*" >> "$W/other.calls"; exit 0 ;;
esac
GCEOF
chmod +x "$WORK/bin/gc"

# Fake tmux: `tmux -L <sock> list-sessions -F '#{session_name}'` prints $W/tm.names, or fails like a missing server.
cat > "$WORK/bin/tmux" <<'TMEOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
echo "$*" >> "$W/tm.calls"
if [ -f "$W/tm.fail" ]; then echo "no server running on /tmp/tmux-501/gascity" >&2; exit 1; fi
[ -f "$W/tm.names" ] && cat "$W/tm.names"
exit 0
TMEOF
chmod +x "$WORK/bin/tmux"

CACHE="$WORK/cache/session-list.json"
reset() {
  # the shim starts a DETACHED refresh when it finds no usable cache (watcher mode); it calls the fake gc and publishes AFTER the scenario that
  # triggered it has ended. Wait for it (its lock dir goes away) before wiping the state, or its call lands in the next scenario's counters.
  local _w=0
  while [ -d "$WORK/cache/session-list.refresh.lock.d" ] && [ "$_w" -lt 100 ]; do sleep 0.1; _w=$((_w+1)); done
  rm -f "$WORK"/list.calls "$WORK"/other.calls "$WORK"/tm.calls "$WORK"/tm.names "$WORK"/tm.fail "$WORK"/sl.* \
        "$WORK"/log.txt "$WORK"/reached "$WORK"/block.rc "$WORK"/roster.out "$WORK"/roster.rc "$CACHE"
  rm -rf "$WORK/cache"; mkdir -p "$WORK/cache"
}
# tm_names <name>... -> tmux server's session names
tm_names() { : > "$WORK/tm.names"; local _n; for _n in "$@"; do printf '%s\n' "$_n" >> "$WORK/tm.names"; done; }
# cache_json <template:state[:name]>... -> a session-list.json cache of that age 0
cache_json() {
  local _first=1 _s _i=0 _t _st _nm _rest
  { printf '{"sessions":['
    for _s in "$@"; do
      [ "$_first" = 1 ] || printf ','
      _first=0; _i=$((_i+1))
      _t="${_s%%:*}"; _rest="${_s#*:}"; _st="${_rest%%:*}"; _nm=""
      case "$_rest" in *:*) _nm="${_rest#*:}" ;; esac
      if [ -n "$_nm" ]; then printf '{"id":"s%d","template":"%s","state":"%s","session_name":"%s"}' "$_i" "$_t" "$_st" "$_nm"
      else printf '{"id":"s%d","template":"%s","state":"%s"}' "$_i" "$_t" "$_st"; fi
    done
    printf ']}'; } > "$CACHE"
}
cache_age() { python3 -I -c 'import os,sys,time; t=time.time()-float(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$CACHE" "$1"; }
list_calls() { [ -f "$WORK/list.calls" ] && wc -l < "$WORK/list.calls" | tr -d ' ' || echo 0; }
tm_calls() { [ -f "$WORK/tm.calls" ] && wc -l < "$WORK/tm.calls" | tr -d ' ' || echo 0; }
logged() { grep -qF -- "$1" "$WORK/log.txt" 2>/dev/null; }
reached() { [ -f "$WORK/reached" ]; }
block_rc() { cat "$WORK/block.rc" 2>/dev/null || echo "?"; }

# run_block — the gate's cap block exactly as the gate runs it (set -euo pipefail), then a sentinel.
run_block() {
  (
    PATH="$SANDBOX_PATH"
    SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    GC_CITY="test-city"; COUNT=3; GC_VARIABLE_SESSION_MAX=6
    export GC_SESSION_CACHE_DIR="$WORK/cache" GC_SESSION_GC_BIN="$WORK/bin/gc" GC_SESSION_LIVE_TIMEOUT_SEC=2
    GATE_SESSION_LIST_SHIM="${T_SHIM:-$SHIM}"; export GATE_SESSION_LIST_SHIM
    unset GC_VARIABLE_SESSION_COUNT_OVERRIDE GATE_VARIABLE_COUNT_VIA_TMUX 2>/dev/null || true
    # ga-9r7febl: an unreadable count is now awaited (GATE_VARIABLE_COUNT_WAIT_SECS, default 90 s). THIS file pins what "unreadable" means, not how long the
    # gate waits (gate-9r7febl-transient-reads.selftest.sh does that), so its scenarios run with the wait off = the immediate fail-closed they were written for.
    GATE_VARIABLE_COUNT_WAIT_SECS="${T_WAIT:-0}"; export GATE_VARIABLE_COUNT_WAIT_SECS
    [ -n "${T_TIMEOUT_SECS:-}" ] && GATE_SESSION_LIST_TIMEOUT_SECS="$T_TIMEOUT_SECS" && export GATE_SESSION_LIST_TIMEOUT_SECS
    [ -n "${T_OVERRIDE:-}" ] && GC_VARIABLE_SESSION_COUNT_OVERRIDE="$T_OVERRIDE"
    [ -n "${T_VIA_TMUX:-}" ] && GATE_VARIABLE_COUNT_VIA_TMUX="$T_VIA_TMUX" && export GATE_VARIABLE_COUNT_VIA_TMUX
    set -euo pipefail
    log()  { printf 'log\t%s\n'  "$*" >> "$WORK/log.txt"; }
    warn() { printf 'warn\t%s\n' "$*" >> "$WORK/log.txt"; }
    gate_midsweep_collect() { return 0; }   # the line right after the cap block in the gate; not what is under test
    eval "$FUNCS"
    eval "$BLOCK"
    : > "$WORK/reached"
  )
  echo "$?" > "$WORK/block.rc"
}
# run_roster — gate_phase_c_roster in the caller's shell, as Phase C calls it (sets _GPCR_OUT, rc 0/1).
run_roster() {
  (
    PATH="$SANDBOX_PATH"
    SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    GC_CITY="test-city"
    export GC_SESSION_CACHE_DIR="$WORK/cache" GC_SESSION_GC_BIN="$WORK/bin/gc" GC_SESSION_LIVE_TIMEOUT_SEC=2
    GATE_SESSION_LIST_SHIM="${T_SHIM:-$SHIM}"; export GATE_SESSION_LIST_SHIM
    unset GATE_PHASE_C_ROSTER_VIA_CACHE 2>/dev/null || true
    [ -n "${T_ROSTER_VIA_CACHE:-}" ] && GATE_PHASE_C_ROSTER_VIA_CACHE="$T_ROSTER_VIA_CACHE" && export GATE_PHASE_C_ROSTER_VIA_CACHE
    set -euo pipefail
    _GPCR_JSON=""; _GPCR_AT=""; _GPCR_OUT=""   # the memo globals the gate defines right above gate_phase_c_roster
    eval "$ROSTER_FUNCS"
    if gate_phase_c_roster; then echo 0 > "$WORK/roster.rc"; else echo 1 > "$WORK/roster.rc"; fi
    printf '%s' "$_GPCR_OUT" > "$WORK/roster.out"
  )
}

echo "quality-gate-dispatcher.session-count-tmux.selftest — the global cap counts from tmux + the shared cache, not from a direct 'gc session list' (ga-byzxcno.1)"

# ── S0: harness sanity ────────────────────────────────────────────────────────
echo "S0: harness — fake tmux/gc are real executables on the sandbox PATH; the shim serves a fresh cache without calling gc"
reset; tm_names wa-worker-adhoc-aaa; cache_json wa-worker:active:wa-worker-adhoc-aaa
_o="$(PATH="$SANDBOX_PATH" SELFTEST_WORK="$WORK" tmux -L gascity list-sessions -F x 2>&1)"
[ "$_o" = "wa-worker-adhoc-aaa" ] && ok "S0: fake tmux serves the names" || bad "S0: fake tmux did not serve (got: $_o)"
_o="$(PATH="$SANDBOX_PATH" SELFTEST_WORK="$WORK" GC_CITY=x GC_SESSION_CACHE_DIR="$WORK/cache" GC_SESSION_GC_BIN="$WORK/bin/gc" GC_SESSION_CACHE_TTL=30 GC_SESSION_CACHE_MAX_AGE=120 bash "$SHIM" 2>&1)"
case "$_o" in *wa-worker-adhoc-aaa*) ok "S0: the real shim serves the seeded cache" ;; *) bad "S0: the shim did not serve the cache (got: $_o)" ;; esac
[ "$(list_calls)" = "0" ] && ok "S0: …without touching gc" || bad "S0: the shim called gc ($(list_calls)x) although the cache was fresh"

# ── N1 (RED): the headline — gc session list hangs, the gate still decides ────
echo "N1: 'gc session list' hangs (fake gc sleeps 40 s, budget 15 s); tmux shows 3 variable sessions, cache is fresh — must PROCEED, fast"
reset; echo 40 > "$WORK/sl.sleep"; tm_names wa-worker-adhoc-a gate-reviewer-adhoc-b gate-reviewer-adhoc-c; cache_json wa-worker:active:wa-worker-adhoc-a
_t0=$(date +%s); T_TIMEOUT_SECS=15 run_block; _t1=$(date +%s)
if reached && [ "$(block_rc)" = "0" ]; then ok "N1: 3 live < cap 6 → fell through to Step 0b-1 although the session list hangs"; else bad "N1: the gate did not decide (reached=$(reached && echo yes || echo no), rc=$(block_rc)) — it still depends on the slow 'gc session list'"; fi
[ "$(list_calls)" = "0" ] && ok "N1: the cap never called 'gc session list' (no new Dolt read)" || bad "N1: 'gc session list' was called $(list_calls)x by the cap path"
logged "cannot read" && bad "N1: announced 'cannot read' although tmux + cache answered" || ok "N1: no 'cannot read' line"
[ $(( _t1 - _t0 )) -lt 12 ] && ok "N1: decided in $(( _t1 - _t0 ))s, not after the hung read" || bad "N1: took $(( _t1 - _t0 ))s — it waited on the hung list"

# ── N2 (RED): cap hit by tmux alone ───────────────────────────────────────────
echo "N2: 6 live variable sessions in tmux (2 wa-worker, 1 ps-worker, 3 gate-reviewer), gc hangs — must report the cap hit"
reset; echo 40 > "$WORK/sl.sleep"; tm_names wa-worker-adhoc-a wa-worker-adhoc-b ps-worker-gawispc gate-reviewer-adhoc-d gate-reviewer-adhoc-e gate-reviewer-adhoc-f; cache_json
T_TIMEOUT_SECS=15 run_block
if ! reached && [ "$(block_rc)" = "0" ]; then ok "N2: at cap → exit 0 before Step 0b-1"; else bad "N2: expected exit 0 without reaching Step 0b-1 (rc=$(block_rc), reached=$(reached && echo yes || echo no))"; fi
logged "GLOBAL variable-session cap hit (6/6" && ok "N2: logs the cap-hit line with 6/6" || bad "N2: cap-hit 6/6 line missing"

# ── N3 (RED): start-pending from the cache adds to tmux ───────────────────────
echo "N3: 4 in tmux + 2 start-pending (no tmux yet) in the cache == 6 == cap"
reset; echo 40 > "$WORK/sl.sleep"; tm_names wa-worker-adhoc-a wa-worker-adhoc-b ps-worker-gawispc gate-reviewer-adhoc-d
cache_json gate-reviewer:start-pending:gate-reviewer-adhoc-p1 wa-worker:creating:wa-worker-adhoc-p2 wa-worker:active:wa-worker-adhoc-a
T_TIMEOUT_SECS=15 run_block
if ! reached && logged "GLOBAL variable-session cap hit (6/6"; then ok "N3: pending counted → cap hit 6/6"; else bad "N3: pending sessions were not counted (the cap read 4 and admitted)"; fi

# ── N4 (RED): a pending session that already has its tmux is counted once ────
echo "N4: 5 in tmux, one of them also still listed start-pending in the cache — counted ONCE (5 < 6)"
reset; echo 40 > "$WORK/sl.sleep"; tm_names wa-worker-adhoc-a wa-worker-adhoc-b ps-worker-gawispc gate-reviewer-adhoc-d gate-reviewer-adhoc-e
cache_json gate-reviewer:start-pending:gate-reviewer-adhoc-e
T_TIMEOUT_SECS=15 run_block
if reached; then ok "N4: no double count → 5 < 6 → fell through"; else bad "N4: the session with a tmux was counted twice (tmux + pending) — blocked at 5"; fi

# ── N5 (RED): remote templates are not in the cap ────────────────────────────
echo "N5: 5 remote-template sessions + 2 local variable ones in tmux — only the 2 local count"
reset; echo 40 > "$WORK/sl.sleep"
tm_names gate-reviewer-remote-mbp gate-reviewer-remote-x1 gate-reviewer-remote-x2 wa-worker-remote wa-worker-remote-gawisp1 wa-worker-adhoc-a gate-reviewer-adhoc-b
cache_json
T_TIMEOUT_SECS=15 run_block
if reached; then ok "N5: remote sessions excluded → 2 < 6"; else bad "N5: remote-template sessions leaked into the cap (7 prefix matches ≥ 6)"; fi

# ── N6 (RED): only the three templates ───────────────────────────────────────
echo "N6: 10 non-variable sessions (dogs, crew, mayor, witnesses, refiner) + 1 gate-reviewer — only 1 counts"
reset; echo 40 > "$WORK/sl.sleep"
tm_names dog-ga1 dog-ga2 gastown__mayor batista-wa-gawisp1 digo-wa-gawisp2 oracle-wa-gawisp3 thies-wa-gawisp4 control-dispatcher auto-refiner-adhoc-5 gastown--gastown__witness gate-reviewer-adhoc-b
cache_json
T_TIMEOUT_SECS=15 run_block
if reached; then ok "N6: non-variable sessions are not counted"; else bad "N6: non-variable sessions leaked into the cap"; fi

# ── N7 (RED): tmux cannot be read → fail CLOSED, announced ───────────────────
echo "N7: tmux does not answer (no server) while the cache is fine — cannot tell; must NOT read it as 0"
reset; : > "$WORK/tm.fail"; cache_json
printf '{"sessions":[]}' > "$WORK/sl.json"
T_TIMEOUT_SECS=15 run_block
if ! reached && [ "$(block_rc)" = "0" ]; then ok "N7: tmux unreadable → exit 0, Step 0b-1 NOT reached"; else bad "N7: the gate fell through on an UNREADABLE tmux (reached=$(reached && echo yes || echo no), rc=$(block_rc)) — the cap would fail OPEN"; fi
logged "cannot read the global variable-session count" && ok "N7: the blind spot is announced" || bad "N7: no 'cannot read the global variable-session count' line"
[ "$(list_calls)" = "0" ] && ok "N7: and it did not fall back to a direct 'gc session list'" || bad "N7: fell back to a direct 'gc session list' ($(list_calls)x)"

# ── N8: no cache at all → pendings unknown → fail CLOSED ─────────────────────
echo "N8: tmux fine but NO cache exists and gc fails — the pending count cannot be known; fail CLOSED, announced (as today)"
reset; : > "$WORK/sl.fail"; tm_names wa-worker-adhoc-a
T_TIMEOUT_SECS=15 run_block
if ! reached && [ "$(block_rc)" = "0" ]; then ok "N8: no cache → queued"; else bad "N8: no cache and the gate fell through (pending sessions invisible)"; fi
logged "cannot read the global variable-session count" && ok "N8: announced" || bad "N8: not announced"

# ── N9: cache older than the accepted age → fail CLOSED ──────────────────────
echo "N9: the cache is 10 min old (accepted: 120 s) and gc fails — stale pendings are not a stand-in; fail CLOSED"
reset; : > "$WORK/sl.fail"; tm_names wa-worker-adhoc-a; cache_json; cache_age 600
T_TIMEOUT_SECS=15 run_block
if ! reached && [ "$(block_rc)" = "0" ]; then ok "N9: too-old cache → queued"; else bad "N9: a 10-min-old cache was accepted"; fi
logged "cannot read the global variable-session count" && ok "N9: announced" || bad "N9: not announced"

# ── N10 (RED): empty is a real 0, not an error ───────────────────────────────
echo "N10: tmux answers with no variable session at all, cache is a valid empty list — 0 live is a real answer"
reset; echo 40 > "$WORK/sl.sleep"; tm_names gastown__mayor dog-ga1; cache_json
T_TIMEOUT_SECS=15 run_block
if reached; then ok "N10: empty-but-valid → 0 → fell through"; else bad "N10: an EMPTY answer blocked the gate — fail-closed over-reached into the legitimate-empty state"; fi
logged "cannot read" && bad "N10: empty answer announced as unreadable" || ok "N10: not announced as unreadable"

# ── N11: the cache stand-in returns something that is not a session list ─────
echo "N11: the shim answers exit 0 with JSON that has no .sessions array — unreadable, not 0"
reset; tm_names wa-worker-adhoc-a
cat > "$WORK/bad-shim.sh" <<'BADSHIM'
#!/bin/bash
printf '%s' '{"error":"store unavailable"}'
BADSHIM
T_SHIM="$WORK/bad-shim.sh" T_TIMEOUT_SECS=15 run_block
if ! reached && [ "$(block_rc)" = "0" ]; then ok "N11: no .sessions array → queued"; else bad "N11: a payload without .sessions read as an empty pool"; fi
logged "cannot read the global variable-session count" && ok "N11: announced" || bad "N11: not announced"

# ── N12 (control): the test seam short-circuits tmux and the cache ───────────
echo "N12 (control): GC_VARIABLE_SESSION_COUNT_OVERRIDE bypasses tmux and the cache entirely"
reset; : > "$WORK/tm.fail"; : > "$WORK/sl.fail"; T_OVERRIDE=3 run_block
if reached && [ "$(tm_calls)" = "0" ] && [ "$(list_calls)" = "0" ]; then ok "N12: override=3 → proceeds with 0 tmux calls and 0 gc calls"; else bad "N12: override not honoured (tmux=$(tm_calls), gc=$(list_calls), reached=$(reached && echo yes || echo no))"; fi
reset; T_OVERRIDE=6 run_block
if ! reached && logged "GLOBAL variable-session cap hit (6/6"; then ok "N12: override=6 → cap hit"; else bad "N12: override=6 did not trip the cap"; fi

# ── N13 (RED): a pending session with no name is counted ─────────────────────
echo "N13: 5 in tmux + 1 pending the cache lists WITHOUT a name — it cannot be matched to a tmux session, so it counts (5+1 == 6)"
reset; echo 40 > "$WORK/sl.sleep"; tm_names wa-worker-adhoc-a wa-worker-adhoc-b ps-worker-gawispc gate-reviewer-adhoc-d gate-reviewer-adhoc-e
cache_json gate-reviewer:start-pending
T_TIMEOUT_SECS=15 run_block
if ! reached && logged "GLOBAL variable-session cap hit (6/6"; then ok "N13: nameless pending counted → cap hit"; else bad "N13: a nameless pending session was dropped (read 5, admitted)"; fi

# ── N14 (RED): only pending states of the three templates add ────────────────
echo "N14: cache lists a dog 'creating', a wa-worker 'active' and one 'asleep' with NO tmux session — none is a live variable process"
reset; echo 40 > "$WORK/sl.sleep"; tm_names wa-worker-adhoc-a wa-worker-adhoc-b ps-worker-gawispc gate-reviewer-adhoc-d gate-reviewer-adhoc-e
cache_json gastown.dog:creating:dog-x wa-worker:active:wa-worker-adhoc-ghost wa-worker:asleep:wa-worker-adhoc-zzz
T_TIMEOUT_SECS=15 run_block
if reached; then ok "N14: 5 < 6 → fell through (dog pending / listed-but-no-tmux sessions do not count)"; else bad "N14: a non-variable or process-less listing leaked into the count"; fi

# ── N15 (control): rollback switch — the old direct read ─────────────────────
echo "N15 (control): GATE_VARIABLE_COUNT_VIA_TMUX=0 reads 'gc session list' directly again (rollback)"
reset; cache_json; printf '{"sessions":[{"id":"s1","template":"wa-worker","state":"active"}]}' > "$WORK/sl.json"; : > "$WORK/tm.fail"
T_VIA_TMUX=0 T_TIMEOUT_SECS=5 run_block
if reached && [ "$(list_calls)" = "1" ] && [ "$(tm_calls)" = "0" ]; then ok "N15: switch off → one direct 'gc session list', no tmux call"; else bad "N15: switch did not restore the old path (gc=$(list_calls), tmux=$(tm_calls), reached=$(reached && echo yes || echo no))"; fi

# ── D1 (RED): drift guard — the new path really has no direct session list ───
echo "D1: drift guard — the tmux path must not read 'gc … session list' itself"
_tmux_fn="$(fn_src _gate_variable_session_count_tmux)"
if [ -z "$_tmux_fn" ]; then bad "D1: _gate_variable_session_count_tmux() is not defined";
elif printf '%s\n' "$_tmux_fn" | grep -v '^[[:space:]]*#' | grep -qE 'gc( |_json_or_unknown )[^|]*session list'; then bad "D1: the tmux path still calls 'gc … session list' directly"
else ok "D1: the tmux path reads tmux + the shared cache only"; fi

# ═════ Phase C roster (gate_phase_c_roster) goes through the same cache ═════
# ── R1 (RED): fresh cache, gc hangs → served from the cache ──────────────────
echo "R1: Phase C roster with a fresh cache while 'gc session list' hangs — served from the cache, no gc call"
reset; echo 25 > "$WORK/sl.sleep"; cache_json reviewer:closed:gate-reviewer-adhoc-r1
_t0=$(date +%s); run_roster; _t1=$(date +%s)
[ "$(cat "$WORK/roster.rc" 2>/dev/null)" = "0" ] && grep -q 'gate-reviewer-adhoc-r1' "$WORK/roster.out" 2>/dev/null && ok "R1: roster read from the cache (rc 0)" || bad "R1: roster not served from the cache (rc=$(cat "$WORK/roster.rc" 2>/dev/null || echo none))"
[ "$(list_calls)" = "0" ] && ok "R1: no direct 'gc session list'" || bad "R1: 'gc session list' called $(list_calls)x"
[ $(( _t1 - _t0 )) -lt 15 ] && ok "R1: returned in $(( _t1 - _t0 ))s" || bad "R1: took $(( _t1 - _t0 ))s — it waited on the hung list"

# ── R2 (RED): no cache → unknown (inert), never an uncoordinated live call ───
echo "R2: Phase C roster with NO cache while gc would answer — unknown (rc 1); the pass is inert, no storm-making live call"
reset; printf '{"sessions":[{"id":"s1","template":"gate-reviewer","state":"active"}]}' > "$WORK/sl.json"
run_roster
if [ "$(cat "$WORK/roster.rc" 2>/dev/null)" = "1" ] && [ ! -s "$WORK/roster.out" ]; then ok "R2: no cache → rc 1, empty roster (Phase C confirms nobody dead)"; else bad "R2: roster read without a cache (rc=$(cat "$WORK/roster.rc" 2>/dev/null || echo none)) — an uncoordinated live read"; fi

# ── R3 (control): rollback switch — the old live read ────────────────────────
echo "R3 (control): GATE_PHASE_C_ROSTER_VIA_CACHE=0 reads 'gc session list' directly again"
reset; printf '{"sessions":[{"id":"s1","template":"gate-reviewer","state":"active"}]}' > "$WORK/sl.json"
T_ROSTER_VIA_CACHE=0 run_roster
if [ "$(cat "$WORK/roster.rc" 2>/dev/null)" = "0" ] && [ "$(list_calls)" = "1" ]; then ok "R3: switch off → one direct read"; else bad "R3: switch did not restore the old read (rc=$(cat "$WORK/roster.rc" 2>/dev/null || echo none), gc=$(list_calls))"; fi

echo ""
echo "── RESULTS: $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ] || exit 1
