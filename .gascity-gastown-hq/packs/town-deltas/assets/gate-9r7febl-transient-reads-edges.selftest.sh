#!/usr/bin/env bash
# gate-9r7febl-transient-reads-edges.selftest.sh (ga-9r7febl)
#
# Edge cases of _gate_variable_count_wait_retry that gate-9r7febl-transient-reads.selftest.sh does not pin (that file is locked by the repro-lock of the bug
# bead, so the cases found after the lock live here). Found by the gate review of 15/12 (low): with GATE_VARIABLE_COUNT_WAIT_SECS < GATE_VARIABLE_COUNT_POLL_SECS
# (WAIT=5, POLL=10) the number of polls was WAIT/POLL = 0: the log announced "waiting up to 5s (asking again every 10s)" and the function returned 1 at once —
# inert (the caller fails CLOSED) but a log line that describes a wait that never happens.
#
# CONTRACT pinned here: a poll is never longer than the whole wait. When POLL > WAIT the poll becomes WAIT, so the wait is ONE honest poll of WAIT seconds
# and the log says the interval it really uses. A poll that fits (POLL <= WAIT) is untouched, and so are WAIT=0 (the old immediate fail-closed) and a wait
# whose count is read on the first poll. Still unreadable when the budget is spent = rc 1 = fail CLOSED, never a number.
# Also pinned: every poll that does not answer logs one `still unreadable after Ns (poll i/n)` line. log() re-stamps the dispatcher heartbeat, and the
# daemon-presence-watchdog calls the dispatcher wedged after 600 s without it: a WAIT near the top of its 0-300 s range with slow reads would otherwise be silent that long.
#
# Usage: bash gate-9r7febl-transient-reads-edges.selftest.sh        GATE_9R7_DISPATCHER=<other copy> bash ...   (A/B)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_9R7_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0; FAIL=0; FAILED_IDS=""
ok()   { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  ✗ $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()   { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }
has()  { case "$3" in *"$4"*) ok "$1 $2" ;; *) bad "$1 $2: [$4] is not in the output" ;; esac; }
nhas() { case "$3" in *"$4"*) bad "$1 $2: [$4] is in the output" ;; *) ok "$1 $2" ;; esac; }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found"; exit 1; }
command -v timeout >/dev/null 2>&1 || { echo "FATAL: no 'timeout' on PATH — the gate itself needs it"; exit 1; }
echo "== gate-9r7febl-transient-reads-edges.selftest (ga-9r7febl) =="

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/9r7febl-edges.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin"

# ── live extraction from the dispatcher under test (the same five functions the locked selftest extracts) ──
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
COUNT_FUNCS=""
for _f in gc_json_or_unknown _gate_tmux_variable_names _gate_variable_session_count_tmux _gate_variable_count_wait_retry _gate_variable_session_count; do
  COUNT_FUNCS="$COUNT_FUNCS
$(fn_src "$_f")"
done
[ -n "$(fn_src _gate_variable_session_count)" ] || { echo "FATAL: _gate_variable_session_count() not found"; exit 1; }
printf '%s\n' "$COUNT_FUNCS" > "$ROOT/count-funcs.sh"

# fake tmux: always answers, with the names in $W/tm.names
cat > "$ROOT/bin/tmux" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
[ -f "$W/tm.names" ] && cat "$W/tm.names"
exit 0
EOF
chmod +x "$ROOT/bin/tmux"
# fake shim: UNKNOWN (rc 1, like the real one with a stale cache) for the first $W/shim.failn calls, then an empty session list
cat > "$ROOT/shim.sh" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
n=$(( $(cat "$W/shim.n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$W/shim.n"
if [ "$n" -le "$(cat "$W/shim.failn" 2>/dev/null || echo 0)" ]; then
  echo "gc-session-list-cached: unknown — another process is refreshing and nothing usable was published within 2s; no list served" >&2
  exit 1
fi
printf '{"sessions":[]}'
EOF
chmod +x "$ROOT/shim.sh"

# run <shim-failn> <WAIT> <POLL> — one session count with those knobs; sleep is a stub that only records its argument and advances $SECONDS
run() {
  rm -rf "$ROOT/w"; mkdir -p "$ROOT/w"; printf 'wa-worker-adhoc-a\n' > "$ROOT/w/tm.names"; echo "$1" > "$ROOT/w/shim.failn"
  (
    PATH="$ROOT/bin:$PATH"
    SELFTEST_WORK="$ROOT/w"; export SELFTEST_WORK
    GC_CITY="test-city"; GATE_SESSION_LIST_SHIM="$ROOT/shim.sh"; export GATE_SESSION_LIST_SHIM
    unset GC_VARIABLE_SESSION_COUNT_OVERRIDE GATE_VARIABLE_COUNT_VIA_TMUX 2>/dev/null || true
    GATE_VARIABLE_COUNT_WAIT_SECS="$2"; export GATE_VARIABLE_COUNT_WAIT_SECS
    GATE_VARIABLE_COUNT_POLL_SECS="$3"; export GATE_VARIABLE_COUNT_POLL_SECS
    log()  { printf 'log\t%s\n'  "$*" >> "$ROOT/w/log.txt"; }
    warn() { printf 'warn\t%s\n' "$*" >> "$ROOT/w/log.txt"; }
    sleep() { printf '%s\n' "$1" >> "$ROOT/w/sleeps"; SECONDS=$((SECONDS + ${1%%.*})); }
    . "$ROOT/count-funcs.sh"
    if _gate_variable_session_count; then echo 0 > "$ROOT/w/rc"; else echo 1 > "$ROOT/w/rc"; fi
    printf '%s' "${_GVSC_N:-}" > "$ROOT/w/n"
  )
}
rc_()     { cat "$ROOT/w/rc" 2>/dev/null || echo "?"; }
n_()      { cat "$ROOT/w/n" 2>/dev/null; }
shim_()   { cat "$ROOT/w/shim.n" 2>/dev/null || echo 0; }
sleeps_() { [ -f "$ROOT/w/sleeps" ] && wc -l < "$ROOT/w/sleeps" | tr -d ' ' || echo 0; }
slept_()  { [ -f "$ROOT/w/sleeps" ] && awk '{s+=$1} END{print s+0}' "$ROOT/w/sleeps" || echo 0; }
log_()    { cat "$ROOT/w/log.txt" 2>/dev/null; }

# The stubbed sleep() only ADDS its argument to $SECONDS; the real time of the forks around it (fake tmux, shim, jq) counts too, so a log line says the nominal
# elapsed time PLUS what the machine really spent: with the mini at load 90+ a run drifted by 1-2 s and 9 of 12 runs failed an exact "after 10s" (ga-49fevsm).
# near <id> <what> <log> <before> <after> <nominal>: the log has a line "<before><N><after>" with <nominal> <= N <= <nominal>+SLACK. The number must exist
# (no such line = FAIL, never a pass) and a figure BELOW the nominal is always a FAIL: that is the wrong clock, not a slow machine.
SLACK=8
near() {
  local _n
  # vazio → no line has the text: FAIL; falhou/ilegível → a non-numeric capture is also FAIL (never read as 0)
  _n=$(printf '%s\n' "$3" | sed -n "s|.*$4\([0-9][0-9]*\)$5.*|\1|p" | head -n1)
  case "$_n" in
    ""|*[!0-9]*) bad "$1 $2: no line like [$4<N>$5] in the output" ;;
    *) if [ "$_n" -ge "$6" ] && [ "$_n" -le $(( $6 + SLACK )) ]; then ok "$1 $2"; else bad "$1 $2: got ${_n}s, want ${6}s..$(( $6 + SLACK ))s"; fi ;;
  esac
}

echo "── a poll is never longer than the whole wait ──"

run 999 5 10
eq E1 "WAIT=5, POLL=10, the count never answers: rc 1 (fail CLOSED)" "$(rc_)" "1"
eq E1 "…the count is NOT a number" "$(n_)" ""
eq E1 "…one poll of 5 s, not zero polls" "$(sleeps_)/$(slept_)" "1/5"
eq E1 "…asked twice in all (the first read + the poll)" "$(shim_)" "2"
has E1 "…and the log names the interval it really uses" "$(log_)" "waiting up to 5s (asking again every 5s)"
nhas E1 "…and never the 10 s it did not use" "$(log_)" "every 10s"

run 1 5 10
eq E2 "WAIT=5, POLL=10, the poll answers: rc 0" "$(rc_)" "0"
eq E2 "…the count is the 1 live tmux session" "$(n_)" "1"
eq E2 "…after one poll of 5 s" "$(sleeps_)/$(slept_)/$(shim_)" "1/5/2"
near E2 "…and the log says it read the count after waiting (5 s)" "$(log_)" "read after " "s" 5

echo "── a poll that fits is untouched ──"

run 999 10 10
eq E3 "WAIT=10, POLL=10 (the boundary): one poll of 10 s" "$(sleeps_)/$(slept_)" "1/10"
has E3 "…every 10s in the log" "$(log_)" "asking again every 10s"

run 999 1 60
eq E4 "WAIT=1, POLL=60: one poll of 1 s" "$(sleeps_)/$(slept_)" "1/1"
eq E4 "…rc 1, fail CLOSED" "$(rc_)" "1"

run 999 30 7
eq E5 "WAIT=30, POLL=7: 4 polls of 7 s (the division still rounds down)" "$(sleeps_)/$(slept_)" "4/28"
has E5 "…every 7s in the log" "$(log_)" "asking again every 7s"

run 999 90 10
eq E6 "the defaults (90/10): 9 polls of 10 s, as before" "$(sleeps_)/$(slept_)" "9/90"

run 999 0 10
eq E7 "WAIT=0 is still the old immediate fail-closed: rc 1, no poll" "$(rc_)/$(sleeps_)/$(shim_)" "1/0/1"
nhas E7 "…and the log stays quiet" "$(log_)" "waiting"

echo "── every poll that does not answer leaves a log line (log() re-stamps the heartbeat the watchdog reads) ──"

run 999 30 10
eq E8 "WAIT=30, POLL=10, never answers: 3 polls and 3 'still unreadable' lines" "$(sleeps_)/$(grep -c 'still unreadable' "$ROOT/w/log.txt")" "3/3"
near E8 "…the first line says poll 1/3 after 10 s" "$(log_)" "still unreadable after " "s (poll 1/3)" 10
near E8 "…and the last says poll 3/3 after 30 s" "$(log_)" "still unreadable after " "s (poll 3/3)" 30

run 2 30 10
eq E9 "the count answers on the 2nd poll: rc 0 and ONE 'still unreadable' line" "$(rc_)/$(grep -c 'still unreadable' "$ROOT/w/log.txt")" "0/1"
near E9 "…then the read, after 20 s" "$(log_)" "read after " "s" 20

run 999 5 10
eq E10 "the clamped single poll leaves ONE 'still unreadable' line" "$(grep -c 'still unreadable' "$ROOT/w/log.txt")" "1"
near E10 "…and it says poll 1/1 after 5 s" "$(log_)" "still unreadable after " "s (poll 1/1)" 5

echo
echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):${FAILED_IDS:- nenhum}"
[ "$FAIL" -eq 0 ]
