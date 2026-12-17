#!/usr/bin/env bash
# gate-guard-sigterm-round.selftest.sh (ga-8e6mgg1, finding 1 of 2; parent ga-gn8qv3eg)
#
# BUG (re-measured on bash 3.2.57 and 5.x): a SIGTERM that reaches the guard OUTSIDE the multi-marker driver ends the process with 143, but the
# EXIT trap sees `$?` = 0, so gate_guard_on_exit judged the round GOOD (ggr_verdict 0 0 → good) and the bad-round streak was reset to 0.
# Trigger: `launchctl kickstart -k` or `bootout` while the guard is dying in every round (the very situation the round-health alarm exists for):
# the operator's restart wiped the count right before the third bad round that would have mailed the mayor.
# Inside the driver gate_sweep_on_signal already does `exit 143` (the round reads as bad); the single-marker path ("the way back") has a second
# way to read a kill as good: it sets GATE_GUARD_REACHED_END=1 BEFORE the journey, and ggr_verdict calls any round with that flag good.
#
# Pinned on REAL signals: each round is a separate bash process under `set -euo pipefail` that sends itself TERM / INT. The mini round loads
# the real guard's functions (GATE_GUARD_LIB_ONLY=1) and then applies the guard's OWN top-level signal trap, read from the guard file (the
# first column-0 `trap ... TERM/INT` line after the start line): a guard without that line leaves the signal at its default, which is the bug.
#   S1. a round killed by TERM before the driver, in the middle of a bad streak, counts as bad: die, die, TERM → ONE mail, streak 3.
#   S2. the same for INT.
#   S3. the exit code of a TERM round is 143 (the trap changes what the round is COUNTED as, never what the process returns).
#   S4. a TERM round that already had the end flag set (single-marker path, flag set before the journey) is still bad.
#   S5. a TERM round after a good round is bad too: streak 0 → 1 (a kill is not "no information", it is a round that did not reach the end).
#   S6. a bad streak survives an operator restart: die, die, TERM, die → the alarm went out once at the 3rd and is not repeated.
#
# Usage: bash gate-guard-sigterm-round.selftest.sh       GATE_SIG_GUARD=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_SIG_GUARD:-$SELF_DIR/quality-gate-guard.sh}"
PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()  { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }

[ -f "$GUARD" ] || { echo "FATAL: guard not found at $GUARD"; exit 1; }
echo "== gate-guard-sigterm-round.selftest (ga-8e6mgg1 finding 1) =="

T="$(mktemp -d "${TMPDIR:-/tmp}/gate-sig.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"

cat > "$T/bin/gc" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/mail.log"
STUB
cat > "$T/notify-stub" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/notify.log"
STUB
chmod +x "$T/bin/gc" "$T/notify-stub"

STATE="$T/rounds.state"
LOGF="$T/guard.log"
export STUB_DIR="$T" GATE_GUARD_ROUNDS_STATE="$STATE" GATE_GUARD_NOTIFY_BIN="$T/notify-stub"

# The guard's own top-level signal trap: the first column-0 `trap ... TERM|INT` within 15 lines after the start line. vazio (the guard has none) → "":
# the round below then leaves TERM/INT at the default, exactly the bug. A trap line is never invented here.
TOP_TRAP="$(awk '/^log "=== Guard sweep start ==="/ {f=NR} f && NR>f && NR<=f+15 && /^trap .*(TERM|INT)/ {print; exit}' "$GUARD")"

cat > "$T/round.sh" <<'ROUND'
set -euo pipefail
GATE_GUARD_LIB_ONLY=1 . "$GUARD"
set -euo pipefail
LOG="$LOGF"
exec >> "$LOG" 2>&1
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] [quality-gate-guard] $*"; }
guard_round_begin
log "=== Guard sweep start ==="
trap 'gate_guard_on_exit' EXIT
if [ -n "$TOP_TRAP" ]; then eval "$TOP_TRAP"; fi
log "Step 0a: stale-claim reaper — nothing to do"
log "Step 0b.1 (ga-u07fn): dead-reviewer verdict reap — grace=15m..."
case "$MODE" in
  die)         false ;;
  term)        kill -TERM $$; sleep 5 ;;
  int)         kill -INT $$; sleep 5 ;;
  term_flag)   GATE_GUARD_REACHED_END=1; log "Sweep: single-marker path, journey running"; kill -TERM $$; sleep 5 ;;
  end0)        GATE_GUARD_REACHED_END=1; log "Sweep: 0 marker(s) taken in 1s (worst child exit code 0)."; exit 0 ;;
esac
ROUND

# round <MODE>  → RC (the exit code of the round process)
round() {
  # the group's stderr goes to a file: bash prints "Terminated: 15" for a foreground child killed by a signal, which is noise here
  { PATH="$T/bin:$PATH" GUARD="$GUARD" LOGF="$LOGF" MODE="$1" TOP_TRAP="$TOP_TRAP" bash "$T/round.sh" >/dev/null 2>"$T/round.err"; RC=$?; } 2>>"$T/group.err"
}
nmail() { [ -f "$T/mail.log" ] && wc -l < "$T/mail.log" | tr -d ' ' || echo 0; }
sv()    { sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -1; }
reset() { rm -f "$STATE" "$T/mail.log" "$T/notify.log" "$LOGF"; }

if [ -n "$TOP_TRAP" ]; then ok "the guard installs a top-level signal trap after its start line: [$TOP_TRAP]"; else bad "S0 the guard has no top-level TERM/INT trap after '=== Guard sweep start ===' (a TERM then reads as a good round)"; fi

echo "S1. TERM in the middle of a bad streak"
reset
round die; round die
eq S1 "no mail after 2 bad rounds" "$(nmail)" "0"
round term
eq S1 "the streak is 3, not reset by the kill" "$(sv bad_streak)" "3"
eq S1 "ONE mail goes out at the 3rd bad round" "$(nmail)" "1"

echo "S2. INT in the middle of a bad streak"
reset
round die; round die; round int
eq S2 "the streak is 3" "$(sv bad_streak)" "3"
eq S2 "ONE mail" "$(nmail)" "1"

echo "S3. the process still returns 143"
reset
round term
eq S3 "TERM round rc" "$RC" "143"
round int
eq S3 "INT round rc" "$RC" "143"

echo "S4. TERM with the end flag already set (single-marker path)"
reset
round die; round die; round term_flag
eq S4 "the streak is 3" "$(sv bad_streak)" "3"
eq S4 "ONE mail" "$(nmail)" "1"

echo "S5. TERM after a good round"
reset
round end0
eq S5 "good round: streak 0" "$(sv bad_streak)" "0"
round term
eq S5 "the kill counts as ONE bad round" "$(sv bad_streak)" "1"

echo "S6. a restart in the middle of the streak does not repeat or lose the alarm"
reset
round die; round die; round term; round die
eq S6 "streak 4" "$(sv bad_streak)" "4"
eq S6 "still ONE mail" "$(nmail)" "1"

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
