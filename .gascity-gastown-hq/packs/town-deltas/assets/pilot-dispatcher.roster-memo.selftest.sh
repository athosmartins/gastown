#!/usr/bin/env bash
# pilot-dispatcher.roster-memo.selftest.sh — ga-p41xpzt
#
# The memoized roster read behind the Pilot's count gates (_pilot_session_roster, _pilot_session_roster_drop,
# _pilot_live_session_count, _pilot_note_spawn_timing). The whole-sweep claim ("one sweep that spawns nothing reads
# `gc session list` at most twice") is pilot-dispatcher.roster-reads.selftest.sh; this file pins the SEMANTICS the
# memo must keep, case by case, because a memo is exactly where a stale answer can become a wrong spawn decision:
#   M1  two gates in a row cost ONE read and see the same count
#   M2  a spawn (_pilot_note_spawn_timing, even with an unreadable t0) drops the memo: the next gate sees the new session
#   M3  the memo expires after PILOT_SESSION_ROSTER_TTL_SECS
#   M4  TTL 0, and a TTL that is not a whole number (a typo), both mean "no memory": one read per gate, as before;
#       and a TTL switched to 0 while a memo is live stops it being served
#   M5  an UNREADABLE roster fails closed (rc 1, sticky flag) and is never memoized, and it leaves no older memo
#       behind; a later good read works
#   M6  an answer with no .sessions array is unreadable, not "zero sessions", and is never memoized
#   M7  a harness that extracts only _pilot_live_session_count (no helper defined) still reads fresh per call
#   M8  the count is the same whether it comes from the memo or from a fresh read (templates, states)
#   M9  _pilot_note_spawn_timing keeps its own job: a 124 or a slow spawn still spends the sweep's spawn budget
#   M10 `_pilot_local_builder_gate fresh` (the dog lend) always reads again; `cached` may use the memo
#
# Functions are extracted verbatim from the dispatcher (awk) and run under the dispatcher's own `set -euo pipefail`
# against a fake `gc` that is a REAL executable on a PATH holding no real gc/bd (`timeout` exec()s its argument, so a
# shell function named gc would be invisible to it). Each case is a fresh bash: no state leaks between cases.
# PILOT_DISPATCHER_PATH points the run at another copy of the dispatcher.
#
# Exit 0 iff every scenario behaves as expected.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

# fn_src <name> — the function's source verbatim, or nothing if the file does not define it.
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }

FUNCS_ALL=""
for _f in gc_json_or_unknown _pilot_session_roster _pilot_session_roster_drop _pilot_live_session_count _pilot_note_spawn_timing \
          _pilot_local_builder_max _pilot_local_builder_gate; do
  [ -n "$(fn_src "$_f")" ] || { echo "FATAL: $_f() not found in $DISPATCHER" >&2; exit 2; }
  FUNCS_ALL="$FUNCS_ALL
$(fn_src "$_f")"
done
# the state variables the dispatcher declares next to those functions (a harness has to start them the same way)
VARS='_PSR_JSON=""; _PSR_AT=""; _PSR_OUT=""; _PLSC_N=""; _PLSC_UNREADABLE=""; _PILOT_SLOW_SPAWN_SEEN=0; _PLB_N=""; _PLB_MAX=""; _PLB_LIVE=""'
FUNCS_NO_HELPER="$(fn_src gc_json_or_unknown)
$(fn_src _pilot_live_session_count)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-roster-memo.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
case "$*" in
  *"session list"*)
    echo x >> "$W/gc.reads"
    [ -e "$W/fail" ] && exit 1
    [ -e "$W/shape" ] && { printf '{"ok":true}'; exit 0; }
    cat "$W/roster.json" ;;
esac
exit 0
GCEOF
chmod +x "$WORK/bin/gc"
sandbox_path_init "$WORK" jq timeout || exit 2

roster() { # <wa-worker active count> [<asleep count>] — what the fake gc prints
  local n="$1" a="${2:-0}" i rows=""
  for i in $(seq 1 "$n"); do rows="$rows{\"id\":\"a$i\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false},"; done
  for i in $(seq 1 "$a"); do rows="$rows{\"id\":\"z$i\",\"template\":\"wa-worker\",\"state\":\"asleep\",\"closed\":false},"; done
  printf '{"sessions":[%s{"id":"d1","template":"dog-remote","state":"active","closed":false}]}' "$rows" > "$WORK/roster.json"
}
reset() { rm -f "$WORK/gc.reads" "$WORK/fail" "$WORK/shape"; roster 2; }
reads() { [ -f "$WORK/gc.reads" ] && wc -l < "$WORK/gc.reads" | tr -d ' ' || echo 0; }
# run <functions> <body> [KEY=VAL ...] — a fresh bash under the dispatcher's own options; prints what the body prints.
run() {
  local f="$1" b="$2"; shift 2
  env SELFTEST_WORK="$WORK" GC_CITY=/nonexistent-city PATH="$SANDBOX_PATH" "$@" \
    bash -c "set -euo pipefail; $VARS; $f
$b" 2>/dev/null
}

echo "── memoized roster ──"

# M1 — two gates, one read, the same count
reset
OUT=$(run "$FUNCS_ALL" '_pilot_live_session_count wa-worker && echo "n1=$_PLSC_N"; _pilot_live_session_count wa-worker ps-worker && echo "n2=$_PLSC_N"')
if [ "$(reads)" = 1 ] && echo "$OUT" | grep -q '^n1=2$' && echo "$OUT" | grep -q '^n2=2$'; then ok "M1 two count gates in a row cost one read and agree (n1=2 n2=2)"; else bad "M1 expected 1 read and n1=n2=2, got reads=$(reads) out=[$OUT]"; fi

# M2 — a spawn drops the memo; even an unreadable t0 does (that path returns early)
for T0 in "$SECONDS" ""; do
  reset
  OUT=$(run "$FUNCS_ALL" "_pilot_live_session_count wa-worker && echo \"before=\$_PLSC_N\"
echo '{\"sessions\":[{\"id\":\"a1\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false},{\"id\":\"a2\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false},{\"id\":\"a3\",\"template\":\"wa-worker\",\"state\":\"creating\",\"closed\":false}]}' > '$WORK/roster.json'
_pilot_live_session_count wa-worker && echo \"stale=\$_PLSC_N\"
_pilot_note_spawn_timing 0 '$T0'
_pilot_live_session_count wa-worker && echo \"after=\$_PLSC_N\"")
  if [ "$(reads)" = 2 ] && echo "$OUT" | grep -q '^before=2$' && echo "$OUT" | grep -q '^stale=2$' && echo "$OUT" | grep -q '^after=3$'; then
    ok "M2 a spawn (t0='${T0:-empty}') drops the memo: 2 reads, the count goes 2 → 2 (memo) → 3 (fresh)"
  else bad "M2 t0='${T0:-empty}': expected reads=2 and before=2 stale=2 after=3, got reads=$(reads) out=[$OUT]"; fi
done

# M3 — the memo expires (the read time is pushed back instead of sleeping)
reset
OUT=$(run "$FUNCS_ALL" '_pilot_live_session_count wa-worker; _PSR_AT=$(( SECONDS - 500 )); _pilot_live_session_count wa-worker; echo "n=$_PLSC_N"')
if [ "$(reads)" = 2 ] && echo "$OUT" | grep -q '^n=2$'; then ok "M3 a memo older than the TTL (default 120 s) is read again"; else bad "M3 expected 2 reads, got reads=$(reads) out=[$OUT]"; fi
reset
run "$FUNCS_ALL" '_pilot_live_session_count wa-worker; _PSR_AT=$(( SECONDS - 100 )); _pilot_live_session_count wa-worker' >/dev/null
if [ "$(reads)" = 1 ]; then ok "M3b a memo younger than the TTL is served (100 s old, TTL 120 s: 1 read)"; else bad "M3b expected 1 read, got $(reads)"; fi

# M4 — TTL 0 and a typo both mean no memory
for TTL in 0 12O abc -5; do
  reset
  run "$FUNCS_ALL" '_pilot_live_session_count wa-worker; _pilot_live_session_count wa-worker' PILOT_SESSION_ROSTER_TTL_SECS="$TTL" >/dev/null
  if [ "$(reads)" = 2 ]; then ok "M4 PILOT_SESSION_ROSTER_TTL_SECS='$TTL' reads once per gate (2 reads)"; else bad "M4 TTL='$TTL': expected 2 reads, got $(reads)"; fi
done

# M4b — a TTL switched to 0 while a memo is live: the memo is not served any more
reset
run "$FUNCS_ALL" '_pilot_live_session_count wa-worker; PILOT_SESSION_ROSTER_TTL_SECS=0; _pilot_live_session_count wa-worker' >/dev/null
if [ "$(reads)" = 2 ]; then ok "M4b TTL set to 0 while a memo is live: the next gate reads again (2 reads)"; else bad "M4b expected 2 reads, got $(reads)"; fi

# M5 — unreadable: fail closed, sticky, nothing memoized
reset; touch "$WORK/fail"
OUT=$(run "$FUNCS_ALL" 'rc=0; _pilot_live_session_count wa-worker || rc=$?; echo "rc=$rc flag=${_PLSC_UNREADABLE:-} memo=[${_PSR_JSON}]"; rm -f '"$WORK/fail"'; rc=0; _pilot_live_session_count wa-worker || rc=$?; echo "again_rc=$rc"; _PLSC_UNREADABLE=""; _pilot_live_session_count wa-worker && echo "fresh_n=$_PLSC_N memo_set=$([ -n "$_PSR_JSON" ] && echo 1 || echo 0)"')
if echo "$OUT" | grep -q '^rc=1 flag=1 memo=\[\]$' && echo "$OUT" | grep -q '^again_rc=1$' && echo "$OUT" | grep -q '^fresh_n=2 memo_set=1$'; then
  ok "M5 an unreadable roster fails closed (rc 1, sticky flag), keeps no memo, and a later good read works"
else bad "M5 unreadable roster handled wrong: out=[$OUT]"; fi

# M5b — a read that fails after an OLDER memo expired leaves no memo behind (no zombie answer waiting to be served)
reset
OUT=$(run "$FUNCS_ALL" '_pilot_live_session_count wa-worker; _PSR_AT=$(( SECONDS - 500 )); touch '"$WORK/fail"'; rc=0; _pilot_live_session_count wa-worker || rc=$?; echo "rc=$rc memo=[${_PSR_JSON}] at=[${_PSR_AT}]"')
if echo "$OUT" | grep -q '^rc=1 memo=\[\] at=\[\]$'; then ok "M5b a failed read after an expired memo keeps no memo (rc 1, memo and read time cleared)"; else bad "M5b expected rc=1 memo=[] at=[], got [$OUT]"; fi
rm -f "$WORK/fail"

# M6 — valid JSON without a .sessions array is unreadable, not "zero sessions"
reset; touch "$WORK/shape"
OUT=$(run "$FUNCS_ALL" 'rc=0; _pilot_live_session_count wa-worker || rc=$?; echo "rc=$rc n=[${_PLSC_N}] memo=[${_PSR_JSON}]"')
if echo "$OUT" | grep -q '^rc=1 n=\[\] memo=\[\]$'; then ok "M6 {\"ok\":true} (no .sessions) is unreadable, not zero sessions, and is not memoized"; else bad "M6 expected rc=1 n=[] memo=[], got [$OUT]"; fi

# M7 — a harness with only the count function (no helper) reads fresh per call
reset
OUT=$(run "$FUNCS_NO_HELPER" '_pilot_live_session_count wa-worker; _pilot_live_session_count wa-worker; echo "n=$_PLSC_N"')
if [ "$(reads)" = 2 ] && echo "$OUT" | grep -q '^n=2$'; then ok "M7 without the helper defined the count still reads fresh per call (2 reads)"; else bad "M7 expected 2 reads and n=2, got reads=$(reads) out=[$OUT]"; fi

# M8 — memo and fresh read give the same count; asleep is not live, other templates are not counted
reset; roster 3 2
OUT=$(run "$FUNCS_ALL" '_pilot_live_session_count wa-worker && echo "memo_first=$_PLSC_N"; _pilot_live_session_count wa-worker && echo "memo_hit=$_PLSC_N"; _pilot_live_session_count dog-remote && echo "dog=$_PLSC_N"; _pilot_live_session_count wa-worker dog-remote && echo "both=$_PLSC_N"')
if echo "$OUT" | grep -q '^memo_first=3$' && echo "$OUT" | grep -q '^memo_hit=3$' && echo "$OUT" | grep -q '^dog=1$' && echo "$OUT" | grep -q '^both=4$' && [ "$(reads)" = 1 ]; then
  ok "M8 3 active + 2 asleep wa-worker: the memo says 3 (and dog 1, both 4) on one read"
else bad "M8 expected 3/3/1/4 on 1 read, got reads=$(reads) out=[$OUT]"; fi

# M9 — the spawn-timing helper still spends the spawn budget
reset
OUT=$(run "$FUNCS_ALL" '_pilot_note_spawn_timing 0 $SECONDS; echo "fast=$_PILOT_SLOW_SPAWN_SEEN"; _pilot_note_spawn_timing 124 $SECONDS; echo "timeout=$_PILOT_SLOW_SPAWN_SEEN"')
if echo "$OUT" | grep -q '^fast=0$' && echo "$OUT" | grep -q '^timeout=1$'; then ok "M9 _pilot_note_spawn_timing: an instant spawn leaves the budget, a 124 spends it"; else bad "M9 expected fast=0 timeout=1, got [$OUT]"; fi

# M10 — `fresh` (the dog lend) re-reads even with a live memo; `cached` with no sweep number yet may use it
reset
OUT=$(run "$FUNCS_ALL" '_pilot_live_session_count wa-worker
echo "{\"sessions\":[{\"id\":\"a1\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false},{\"id\":\"a2\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false},{\"id\":\"a3\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false}]}" > '"$WORK/roster.json"'
rc=0; _pilot_local_builder_gate fresh || rc=$?; echo "fresh_n=$_PLB_N rc=$rc"' PILOT_LOCAL_BUILDER_MAX=12)
if [ "$(reads)" = 2 ] && echo "$OUT" | grep -q '^fresh_n=3 rc=0$'; then ok "M10 _pilot_local_builder_gate fresh bypasses the memo: 2 reads, sees the new session (n=3)"; else bad "M10 expected reads=2 and fresh_n=3 rc=0, got reads=$(reads) out=[$OUT]"; fi
reset
OUT=$(run "$FUNCS_ALL" '_pilot_live_session_count wa-worker
echo "{\"sessions\":[{\"id\":\"a1\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false},{\"id\":\"a2\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false},{\"id\":\"a3\",\"template\":\"wa-worker\",\"state\":\"active\",\"closed\":false}]}" > '"$WORK/roster.json"'
rc=0; _pilot_local_builder_gate cached || rc=$?; echo "cached_n=$_PLB_N rc=$rc"' PILOT_LOCAL_BUILDER_MAX=12)
if [ "$(reads)" = 1 ] && echo "$OUT" | grep -q '^cached_n=2 rc=0$'; then ok "M10b _pilot_local_builder_gate cached (no sweep number yet) uses the memo: 1 read (n=2, stale by design)"; else bad "M10b expected reads=1 and cached_n=2 rc=0, got reads=$(reads) out=[$OUT]"; fi

echo
echo "pilot-dispatcher.roster-memo: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
