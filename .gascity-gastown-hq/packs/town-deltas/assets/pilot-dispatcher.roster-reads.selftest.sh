#!/usr/bin/env bash
# pilot-dispatcher.roster-reads.selftest.sh — ga-p41xpzt
#
# What it pins: ONE Pilot sweep that spawns nothing reads the live session roster ONCE, not once per gate.
#
# Why it matters: `gc session list --json` is the slowest read the Pilot makes (25 s on the mini 64 per the
# gc-session-list-cached.sh notes, 30-120 s when the box is saturated per ga-p41xpzt; its own budget is
# PILOT_SESSION_LIST_TIMEOUT_SECS=30). A sweep read it once at the start (_SESSIONS_JSON) and then once more for
# EVERY count gate the top-up step walks before it even looks at demand: per pool the pool count, the global
# wa-worker+ps-worker+gate-reviewer count and, the first time, the local builder count. Two pools = five more
# reads of the same answer, taken a fraction of a second apart (measured with strace on a DRY sweep: 6 reads
# in 22 s, five of them inside 0.7 s). At 25-120 s each that is 2-10 minutes of waiting per sweep for data
# that cannot have changed, and every extra read is one more chance to hit the 30 s timeout, which fails
# CLOSED and halts the whole dispatch phase of the sweep (ga-5je3zv).
#
# Fix under test (pilot-dispatcher.sh): the count gates share one memoized read of the roster. The memo is dropped
# the moment the Pilot itself spawns a session (so "a session spawned for an earlier candidate in THIS sweep must
# be visible to the next candidate's check" still holds), expires after PILOT_SESSION_ROSTER_TTL_SECS (default
# 120; 0 = off, the old read-per-gate), and an unreadable read is never memoized.
#
# Real full-script run: the real pilot-dispatcher.sh, DRY_RUN=1, against a throwaway fixture city, with a `gc`
# that is a REAL executable on a PATH that holds no real gc/bd (selftest-sandbox-path.lib.sh) and logs every call.
# PILOT_DISPATCHER_PATH points the run at another copy of the dispatcher (a pre-fix one, to see it RED).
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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-roster-reads.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# run_sweep <name> [KEY=VAL ...] — one DRY sweep of the real dispatcher in a fresh fixture. Sets READS (how many
# times `gc ... session list` ran), COMPLETED (1 iff the sweep reached one of its two closing lines: the banner, or "No dispatchable candidates" when the fixture has none) and LOG (the log path).
run_sweep() {
  local name="$1" T; shift
  T="$WORK/$name"
  mkdir -p "$T/bin" "$T/city/.gc/logs" "$T/state" "$T/home"
  # Every gc call is logged. The roster has one live session of each template the count gates look at, so the
  # counts are small but real numbers (an unreadable roster would halt the sweep and hide the very reads we count).
  cat > "$T/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${GC_CALL_LOG:?}"
case "$*" in
  *"session list"*)
    printf '{"sessions":[{"id":"s1","session_name":"s1","alias":"dog-remote-1","template":"dog-remote","state":"active","closed":false},{"id":"s2","session_name":"s2","alias":"wa-worker-1","template":"wa-worker","state":"active","closed":false}]}' ;;
  *"rig list"*)
    printf '{"rigs":[{"name":"gascity","path":"%s","hq":true}]}' "${FIXCITY:?}" ;;
esac
exit 0
GCEOF
  cat > "$T/bin/bd" <<'BDEOF'
#!/usr/bin/env bash
case "$*" in
  *" show "*) printf '{"id":"x","status":"open","labels":[]}' ;;
  *" update "*|*" label "*|*" comment "*|*" close "*) : ;;
  *) printf '[]' ;;
esac
exit 0
BDEOF
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/notify"
  chmod +x "$T/bin/gc" "$T/bin/bd" "$T/bin/notify"
  sandbox_path_init "$T" jq timeout git python3 || { echo "FATAL: no sandbox PATH for $name" >&2; exit 2; }
  : > "$T/gc.calls"
  env -i \
    DRAIN_WINDOW_OVERRIDE=OPEN \
    PATH="$SANDBOX_PATH" \
    HOME="$T/home" \
    PILOT_RAM_LEVEL_FILE=/nonexistent-hermetic-ram-level \
    DISK_FREE_OVERRIDE_MB=100000 \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$T/city" \
    PILOT_TEST_STATE="$T/state" \
    PILOT_DISPATCHABLE_FILE="$T/city/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 PILOT_DOLT_CPU_OVERRIDE=10 \
    PILOT_WA_WORKER_MAX=8 PILOT_PS_WORKER_MAX=1 PILOT_SPAWN_WA_WORKER=1 PILOT_SPAWN_PS_WORKER=1 \
    GC_VARIABLE_SESSION_MAX=15 PILOT_LOCAL_BUILDER_MAX=12 \
    GC_CALL_LOG="$T/gc.calls" FIXCITY="$T/city" \
    "$@" \
    bash "$DISPATCHER" > "$T/out.txt" 2> "$T/err.txt" || true
  LOG="$T/city/.gc/logs/pilot-dispatcher.log"
  READS=$(grep -c 'session list' "$T/gc.calls" 2>/dev/null || true)
  READS=${READS:-0}
  COMPLETED=0
  grep -qE 'Pilot sweep complete|No dispatchable candidates' "$LOG" 2>/dev/null && COMPLETED=1
  return 0
}

echo "── roster reads in one sweep that spawns nothing ──"

# R1 — the sweep must reach its end and must read the roster at all; otherwise a count of 0 would look like a pass.
run_sweep default
READS_DEFAULT=$READS
if [ "$COMPLETED" = 1 ] && [ "$READS_DEFAULT" -ge 1 ]; then
  ok "R1 the fixture sweep completes and reads the roster (reads=$READS_DEFAULT)"
else
  bad "R1 the fixture sweep did not complete or never read the roster (completed=$COMPLETED reads=$READS_DEFAULT) — the counts below mean nothing"
fi

# R2 — the bug: one read for the sweep start, and every count gate after it served from that read.
if [ "$READS_DEFAULT" -le 2 ]; then
  ok "R2 one sweep reads 'gc session list' at most twice (reads=$READS_DEFAULT)"
else
  bad "R2 one sweep read 'gc session list' $READS_DEFAULT times (expected <= 2: one read feeds every count gate until the Pilot itself spawns)"
fi

# R3 — the off switch: PILOT_SESSION_ROSTER_TTL_SECS=0 is the old read-per-gate. It proves the fixture really walks
# the gates (so R2 is not green only because a gate stopped running) and that the switch restores the old behaviour.
run_sweep memo-off PILOT_SESSION_ROSTER_TTL_SECS=0
if [ "$COMPLETED" = 1 ] && [ "$READS" -ge 3 ]; then
  ok "R3 PILOT_SESSION_ROSTER_TTL_SECS=0 reads once per gate again (reads=$READS)"
else
  bad "R3 PILOT_SESSION_ROSTER_TTL_SECS=0 did not restore the read-per-gate behaviour (completed=$COMPLETED reads=$READS, default=$READS_DEFAULT)"
fi

echo
echo "pilot-dispatcher.roster-reads: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
