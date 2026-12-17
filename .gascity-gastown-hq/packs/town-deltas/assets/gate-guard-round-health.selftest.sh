#!/usr/bin/env bash
# gate-guard-round-health.selftest.sh (ga-gn8qv3eg, item 1)
#
# BUG (live, 15/12 21:35 to 16/12 21:17): the gate guard exited rc=1 in EVERY round (every 2 min) at step 0b.1 and nobody was told: 12
# ready markers were never admitted and the dispatcher only said "Found 0 queued marker(s)", the same line as an empty queue.
#
# What is pinned, on the guard's OWN functions (the file is sourced in GATE_GUARD_LIB_ONLY=1 mode) and on REAL deaths: each round below is
# a separate bash process under `set -euo pipefail` that dies for real (`false`, `kill -9`, an exit code), so the EXIT trap, the state file
# and the alarm are the production ones, not a model of them:
#   R1. pure decisions: a round is BAD iff it ended non-zero WITHOUT having reached the end of the sweep; a sweep that ran to its end is
#       GOOD whatever the worst child said (a marker parked as queued exits 1 on purpose: 47 of 470 live sweeps ended "worst child exit
#       code 1"), so that routine code never feeds the alarm.
#   R2. three BAD rounds in a row → exactly ONE mail to the mayor + ONE notify, and the mail carries the last step the log shows;
#       rounds 4 and 5 do not repeat it.
#   R3. a good round resets; three more bad ones alarm again (a new episode).
#   R4. five routine "worst child 1" sweeps never alarm.
#   R5. a round killed without a trace (kill -9: no trap runs) is found at the next start and counted as bad.
#   R6. bookkeeping never changes the round: an unreadable state file, an unwritable state dir and a failing mail / notify leave the exit code
#       of the guard exactly what it was; mail down + notify up counts as told (no re-send), both down is retried next round.
#   R7. wiring in the real guard (ga-8e6mgg1 adds: the TERM/INT handler at the top and after the driver): begin before the start line, ONE exit trap function used at both trap sites, the end flag set where the
#       sweep ends, and the old bare `trap 'gate_sweep_cleanup' EXIT` that would have replaced the alarm is gone.
#
# Usage: bash gate-guard-round-health.selftest.sh       GATE_RH_GUARD=<other copy> bash ...   (A/B and mutants)
# Exit 0 iff every assertion holds. The last line is `RESULTADO falhas=N de M: <ids of the scenarios that failed>`.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_RH_GUARD:-$SELF_DIR/quality-gate-guard.sh}"
PASS=0; FAIL=0; FAILED_IDS=""
ok()  { PASS=$((PASS+1)); echo "  ok: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; case " $FAILED_IDS " in *" ${1%% *} "*) ;; *) FAILED_IDS="$FAILED_IDS ${1%% *}" ;; esac; }
eq()  { if [ "$3" = "$4" ]; then ok "$1 $2"; else bad "$1 $2: got [$3] want [$4]"; fi; }

[ -f "$GUARD" ] || { echo "FATAL: guard not found at $GUARD"; exit 1; }
echo "== gate-guard-round-health.selftest (ga-gn8qv3eg item 1) =="

T="$(mktemp -d "${TMPDIR:-/tmp}/gate-rh.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"

# stubs: `gc` records the mail (arguments and body), the notify binary records its message; both can be made to fail.
cat > "$T/bin/gc" <<'STUB'
#!/usr/bin/env bash
if [ "${STUB_MAIL_FAIL:-0}" = "1" ]; then exit 1; fi
printf '%s\n' "$*" >> "$STUB_DIR/mail.log"
STUB
cat > "$T/notify-stub" <<'STUB'
#!/usr/bin/env bash
if [ "${STUB_NOTIFY_FAIL:-0}" = "1" ]; then exit 1; fi
printf '%s\n' "$*" >> "$STUB_DIR/notify.log"
STUB
chmod +x "$T/bin/gc" "$T/notify-stub"

STATE="$T/rounds.state"
LOGF="$T/guard.log"
export STUB_DIR="$T" GATE_GUARD_ROUNDS_STATE="$STATE" GATE_GUARD_NOTIFY_BIN="$T/notify-stub"

# one mini guard round. It loads the real guard's functions and then does what the guard's main body does, in the same order:
# begin (before the start line), the exit trap, a few step lines, and then the way the round ends (MODE).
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
log "Step 0a: stale-claim reaper — nothing to do"
log "Step 0b.1 (ga-u07fn): dead-reviewer verdict reap — grace=15m..."
case "$MODE" in
  die)      false ;;
  exit7)    exit 7 ;;
  end0)     GATE_GUARD_REACHED_END=1; log "Sweep: 0 marker(s) taken in 1s (worst child exit code 0)."; exit 0 ;;
  end1)     GATE_GUARD_REACHED_END=1; log "Sweep: 2 marker(s) taken in 90s (worst child exit code 1)."; exit 1 ;;
  kill)     kill -9 $$ ;;
esac
ROUND

# round <MODE>  → RC (the exit code of the round process)
round() {
  PATH="$T/bin:$PATH" GUARD="$GUARD" LOGF="$LOGF" MODE="$1" bash "$T/round.sh" >/dev/null 2>"$T/round.err"
  RC=$?
}
nmail()   { [ -f "$T/mail.log" ] && wc -l < "$T/mail.log" | tr -d ' ' || echo 0; }
nnotify() { [ -f "$T/notify.log" ] && wc -l < "$T/notify.log" | tr -d ' ' || echo 0; }
sv()      { sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -1; }
reset()   { rm -f "$STATE" "$T/mail.log" "$T/notify.log" "$LOGF"; unset STUB_MAIL_FAIL STUB_NOTIFY_FAIL; }

# ── R1: pure decisions, sourced from the real guard ─────────────────────────────────────────────────────────────────────────────────
echo "R1. pure decisions"
GATE_GUARD_LIB_ONLY=1 . "$GUARD" 2>/dev/null
set +e
if ! declare -F ggr_verdict >/dev/null 2>&1; then
  bad "R1 ggr_verdict is not defined in the guard"
else
  eq R1 "died before the end, rc 1 → bad"                 "$(ggr_verdict 1 0)" "bad"
  eq R1 "died before the end, rc 143 (TERM) → bad"        "$(ggr_verdict 143 0)" "bad"
  eq R1 "ran to the end, worst child 1 → good"            "$(ggr_verdict 1 1)" "good"
  eq R1 "ran to the end, rc 0 → good"                     "$(ggr_verdict 0 1)" "good"
  eq R1 "left early with rc 0 (no work) → good"           "$(ggr_verdict 0 0)" "good"
  eq R1 "rc unreadable, no end → bad (cannot show it was fine)" "$(ggr_verdict '' 0)" "bad"
  eq R1 "streak: bad after 2 → 3"                         "$(ggr_next_streak 2 bad)" "3"
  eq R1 "streak: good resets"                             "$(ggr_next_streak 2 good)" "0"
  eq R1 "streak: unreadable previous value counts as 0"   "$(ggr_next_streak xyz bad)" "1"
  eq R1 "alarm at 3, not yet alerted"                     "$(ggr_should_alarm 3 0)" "yes"
  eq R1 "no alarm at 2"                                   "$(ggr_should_alarm 2 0)" "no"
  eq R1 "no repeat once alerted"                          "$(ggr_should_alarm 7 1)" "no"
  eq R1 "garbage streak never alarms"                     "$(ggr_should_alarm abc 0)" "no"
fi

# ── R2: three real deaths → one mail + one notify ──────────────────────────────────────────────────────────────────────────────────
echo "R2. three bad rounds in a row"
reset
round die; eq R2 "round 1 dies with the code it had" "$RC" "1"
round die
eq R2 "no mail after 2 bad rounds" "$(nmail)" "0"
round die
eq R2 "ONE mail after the 3rd" "$(nmail)" "1"
eq R2 "ONE notify after the 3rd" "$(nnotify)" "1"
M="$(cat "$T/mail.log" 2>/dev/null)"
case "$M" in *"mail send mayor"*) ok "R2 the mail goes to the mayor" ;; *) bad "R2 the mail is not 'mail send mayor': [$M]" ;; esac
case "$M" in *"Step 0b.1"*) ok "R2 the mail carries the last step the log shows" ;; *) bad "R2 the last step (Step 0b.1) is not in the mail: [$M]" ;; esac
round die; round die
eq R2 "rounds 4 and 5 send nothing more (mail)" "$(nmail)" "1"
eq R2 "rounds 4 and 5 send nothing more (notify)" "$(nnotify)" "1"
eq R2 "the streak keeps counting" "$(sv bad_streak)" "5"

# ── R3: a good round resets; a new episode alarms again ────────────────────────────────────────────────────────────────────────────
echo "R3. recovery and a new episode"
round end0
eq R3 "a good round: rc 0" "$RC" "0"
eq R3 "streak is back to 0" "$(sv bad_streak)" "0"
eq R3 "alerted is cleared" "$(sv alerted)" "0"
round die; round die; round die
eq R3 "the second episode sends its own mail" "$(nmail)" "2"

# ── R4: routine "worst child 1" sweeps are not failures ────────────────────────────────────────────────────────────────────────────
echo "R4. five sweeps that ended with worst child exit code 1"
reset
for _ in 1 2 3 4 5; do round end1; done
eq R4 "the code of the round is untouched (1)" "$RC" "1"
eq R4 "no mail" "$(nmail)" "0"
eq R4 "streak 0" "$(sv bad_streak)" "0"

# ── R5: a round that left no trace is counted at the next start ───────────────────────────────────────────────────────────────────
echo "R5. kill -9 (no trap can run)"
reset
round die; round die; round kill
eq R5 "killed round: the shell died of SIGKILL (137)" "$RC" "137"
eq R5 "nothing sent yet (the killed round has not been counted)" "$(nmail)" "0"
round end0
eq R5 "the next start counts the unfinished round: the mail goes out" "$(nmail)" "1"
case "$(cat "$T/mail.log" 2>/dev/null)" in *"Step 0b.1"*) ok "R5 …with the last step of the killed round" ;; *) bad "R5 mail has no last step: [$(cat "$T/mail.log" 2>/dev/null)]" ;; esac

# ── R6: bookkeeping never changes the round ───────────────────────────────────────────────────────────────────────────────────────
echo "R6. a broken state file, an unwritable state dir, mail / notify down"
reset
printf 'garbage\n\0\n=\nbad_streak=abc\nopen=zz\n' > "$STATE"
round exit7
eq R6 "garbage state: the round still exits 7" "$RC" "7"
GATE_GUARD_ROUNDS_STATE="/proc/none/nope/rounds.state" round exit7
eq R6 "unwritable state dir: still exits 7" "$RC" "7"
GATE_GUARD_ROUNDS_STATE="/proc/none/nope/rounds.state" round die
eq R6 "unwritable state dir: a real death keeps its code (1)" "$RC" "1"
reset
export STUB_MAIL_FAIL=1
round die; round die; round die
eq R6 "mail down, notify up: the guard's code is untouched" "$RC" "1"
eq R6 "mail down, notify up: told once (notify)" "$(nnotify)" "1"
round die
eq R6 "mail down, notify up: counts as told, no resend" "$(nnotify)" "1"
reset
export STUB_MAIL_FAIL=1 STUB_NOTIFY_FAIL=1
round die; round die; round die
eq R6 "both down: alerted stays 0 (nobody was told)" "$(sv alerted)" "0"
unset STUB_MAIL_FAIL STUB_NOTIFY_FAIL
round die
eq R6 "both back: the next bad round sends it" "$(nmail)" "1"

# ── R7: wiring in the real guard ───────────────────────────────────────────────────────────────────────────────────────────────────
echo "R7. wiring"
START_LINE=$(grep -n '^log "=== Guard sweep start ==="' "$GUARD" | head -1 | cut -d: -f1 || true)
BEGIN_LINE=$(grep -n '^guard_round_begin$' "$GUARD" | head -1 | cut -d: -f1 || true)
TRAP_LINE=$(grep -n "^trap 'gate_guard_on_exit' EXIT" "$GUARD" | head -1 | cut -d: -f1 || true)
if [ -n "$BEGIN_LINE" ] && [ -n "$START_LINE" ] && [ "$BEGIN_LINE" -lt "$START_LINE" ]; then ok "R7 guard_round_begin runs before the start line"; else bad "R7 guard_round_begin is not called before '=== Guard sweep start ===' (begin=$BEGIN_LINE start=$START_LINE)"; fi
if [ -n "$TRAP_LINE" ] && [ -n "$START_LINE" ] && [ "$TRAP_LINE" -lt $((START_LINE + 6)) ]; then ok "R7 the exit trap is installed right after the start"; else bad "R7 no top-level exit trap near the start line (trap=$TRAP_LINE start=$START_LINE)"; fi
eq R7 "the trap is re-armed inside gate_run_sweep (it used to be replaced there)" "$(grep -c "^  trap 'gate_guard_on_exit' EXIT" "$GUARD")" "1"
eq R7 "no bare gate_sweep_cleanup EXIT trap is left" "$(grep -c "trap 'gate_sweep_cleanup' EXIT" "$GUARD")" "0"
NEND=$(awk '/^gate_run_sweep\(\) \{/{f=1} f && /GATE_GUARD_REACHED_END=1/{n++} END{print n+0}' "$GUARD")
if [ "$NEND" -ge 3 ]; then ok "R7 the end flag is set at the sweep's end and on both legacy paths ($NEND places)"; else bad "R7 GATE_GUARD_REACHED_END=1 appears $NEND time(s) in gate_run_sweep, want >= 3 (driver end + two single-marker paths)"; fi
# ga-8e6mgg1: a kill must read as a BAD round on every path (behaviour: gate-guard-sigterm-round.selftest.sh). Wiring here: the top-level handler sits right after the
# EXIT trap, the driver puts it BACK when it ends (it used to reset TERM/INT to the default with `trap - TERM INT`), and the handler drops the end flag.
TERM_LINE=$(grep -n "^trap 'gate_guard_on_term' TERM INT" "$GUARD" | head -1 | cut -d: -f1 || true)
if [ -n "$TERM_LINE" ] && [ -n "$TRAP_LINE" ] && [ "$TERM_LINE" -gt "$TRAP_LINE" ] && [ "$TERM_LINE" -le $((TRAP_LINE + 3)) ]; then ok "R7 the top-level TERM/INT trap follows the exit trap"; else bad "R7 no top-level 'trap gate_guard_on_term TERM INT' right after the exit trap (term=$TERM_LINE exit=$TRAP_LINE)"; fi
eq R7 "the driver re-arms the top-level handler when it ends" "$(grep -c "^  trap 'gate_guard_on_term' TERM INT" "$GUARD")" "1"
eq R7 "no 'trap - TERM INT' is left (it reset the handler to the default)" "$(grep -c "^[[:space:]]*trap - TERM INT" "$GUARD")" "0"
eq R7 "the handler drops the end flag before it exits 143" "$(awk '/^gate_guard_on_term\(\) \{/{f=1} f && /GATE_GUARD_REACHED_END=0/{a=1} f && /exit 143/{print a+0; exit}' "$GUARD")" "1"

echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)):$FAILED_IDS"
[ "$FAIL" -eq 0 ]
