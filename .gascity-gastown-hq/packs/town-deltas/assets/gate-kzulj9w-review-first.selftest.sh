#!/usr/bin/env bash
# gate-kzulj9w-review-first.selftest.sh (ga-kzulj9w) — "Revisar antes de construir": a queued marker never waits behind a free reviewer slot.
#
# Athos' decision (07/12): with a bead ready for the gate, the resource goes to REVIEWING it before another one is built. Measured on the live
# dispatcher log (07/12, 16 rounds, GATE_MAX_ADMITS_PER_SWEEP=3, GATE_CODE_REVIEWERS=1, ceiling 6): the burst stopped at 3 admits with 7-9 markers
# queued and 2-4 of the 6 reviewer slots free, and a round reached "Found N queued marker(s)" 120-542 s after its banner (Phase C first).
#
# What this proves (no live Dolt / gc / launchd; the real functions of the real dispatcher, and the real script as a real process in a scratch city):
#   1. gate_burst_extend_decision (the burst's continuation): under the fixed cap the old answer; past it the burst goes on only on a free reviewer
#      slot AND a queued marker, bounded by the round cap; every reading that is empty or not a number stops it (the fixed cap IS the old behaviour).
#      THE REQUIRED CASE: queue 5 + 2 live reviewers + ceiling 6 + GATE_REVIEWERS_PER_RUN=1 admits 4 (a simulated round loop; the old cap gave 3).
#   2. gate_admit_first_decision (Phase C goes AFTER admission): yes only with a queued marker, a PROVEN free slot (in-flight runs x per-run + this
#      one <= ceiling) and a fresh "last full Phase C"; every doubt is "no" (the old order).
#   3. the last-full-Phase-C file: absent / unreadable / not a number read as "none" (the last two SAY so, on stderr); an atomic write; a write that
#      fails is said and not fatal.
#   4. the REAL dispatcher as a real process, four in-flight runs, one queued marker, a 600 s budget (the budget alone never cuts here): with a fresh last-full time the round starts NO run and writes all four for the next round (admit-first); with a stale one,
#      none on record, GATE_ADMIT_FIRST=0 or too many runs in flight it checks all four as before, and a full Phase C writes the time.
#   5. wiring: the continuation block asks gate_burst_extend_decision and the old fixed-cap-only condition is gone.
#   6. the checks have teeth: a mutant per guard goes red.
#
# Exit 0 iff every assertion holds.
# Test seam: QG_KZULJ9W_DISPATCHER points the checks at another dispatcher file. On the previous HEAD this FAILS (the functions do not exist).
set -uo pipefail
# ga-9r7febl: o despachante ganhou esperas de verdade nas leituras que falham: a contagem global de sessões ilegível (GATE_VARIABLE_COUNT_WAIT_SECS, até 90 s por varredura) e a releitura do marker no claim
# (GATE_CLAIM_READ_RETRY_SLEEP, 2 x 8 s por claim cujo `bd show` falha; medido no gate-kzulj9w5-split). Numa cidade de rascunho, como a que este teste monta, não há cache da lista de sessões: o tmux responde, mas o shim do
# cache dá `unknown — no cache within the ceiling` a toda leitura da contagem (medido nas 8 suítes que levam esta linha), e a varredura dormiria os 90 s. A espera não é o objeto daqui: 0 = o fail-closed imediato de antes
# na contagem, e as releituras do claim continuam, sem o sono (quem testa a espera são gate-9r7febl-transient-reads*.selftest.sh).
export GATE_VARIABLE_COUNT_WAIT_SECS=0 GATE_CLAIM_READ_RETRY_SLEEP=0

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_KZULJ9W_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
REPO_ROOT="$(cd "$SELF_DIR/../../.." && pwd)"

PASS=0
FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-kzulj9w.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
export TMPDIR="$ROOT/tmp"
mkdir -p "$TMPDIR"

GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" >/dev/null 2>&1 \
  || { echo "FATAL: could not source dispatcher in lib-only mode"; exit 1; }
set +e

for _fn in gate_burst_extend_decision gate_admit_first_decision gate_phase_c_last_full_read gate_phase_c_last_full_write; do
  type "$_fn" >/dev/null 2>&1 || { echo "FATAL: $_fn not defined by the dispatcher (ga-kzulj9w missing?)"; exit 1; }
done

# warn is the dispatcher's own (an echo to STDOUT): a warning that is not sent to stderr by its caller is seen here as it is seen in production.
warn() { printf 'WARN %s\n' "$*"; }
log()  { :; }

# ── 1. gate_burst_extend_decision ──────────────────────────────────────────────
echo "── 1. the burst goes on while a reviewer slot is free and a marker waits ──"
ext() { gate_burst_extend_decision "$@" | awk '{print $1}'; }
#   admits_after fixed_cap rounds_after rounds_cap live ceiling per_run queued_left
eq "under the fixed cap: the old answer (continue)" "$(ext 1 3 1 6 2 6 1 4)" "continue"
eq "under the fixed cap it does not even read the slots (live/ceiling empty)" "$(ext 2 3 2 6 '' '' '' '')" "continue"
eq "fixed cap reached, 1 slot free, a marker waits → continue" "$(ext 3 3 3 6 4 6 1 2)" "continue"
eq "fixed cap reached, live 5 + this run 1 = ceiling 6 → stop (no slot for another run)" "$(ext 4 3 4 6 5 6 1 1)" "stop"
eq "fixed cap reached, slots free but NO marker left → stop" "$(ext 3 3 3 6 2 6 1 0)" "stop"
eq "round budget spent → stop even under the fixed cap" "$(ext 2 3 6 6 2 6 1 4)" "stop"
eq "round budget spent → stop past the fixed cap" "$(ext 3 3 6 6 2 6 1 4)" "stop"
eq "per-run 2: live 2 + this 2 = 4, ceiling 6 → 2 free ≥ 2 → continue" "$(ext 3 3 3 6 2 6 2 3)" "continue"
eq "per-run 2: live 3 + this 2 = 5, ceiling 6 → 1 free < 2 → stop" "$(ext 3 3 3 6 3 6 2 3)" "stop"
eq "ceiling 0 (the operator's pause) → stop" "$(ext 3 3 3 6 0 0 1 3)" "stop"
echo "  (an empty or unreadable reading past the fixed cap is inert: the old behaviour)"
eq "live empty → stop" "$(ext 3 3 3 6 '' 6 1 3)" "stop"
eq "ceiling empty (headroom off: HR_CEILING never set) → stop" "$(ext 3 3 3 6 2 '' 1 3)" "stop"
eq "per-run empty → stop" "$(ext 3 3 3 6 2 6 '' 3)" "stop"
eq "queued-left empty → stop" "$(ext 3 3 3 6 2 6 1 '')" "stop"
eq "live not a number → stop" "$(ext 3 3 3 6 'x4' 6 1 3)" "stop"
eq "per-run 0 → stop" "$(ext 3 3 3 6 2 6 0 3)" "stop"
eq "a burst counter that is not a number → stop" "$(ext '' 3 1 6 2 6 1 4)" "stop"
eq "rounds cap not a number → stop" "$(ext 1 3 1 '' 2 6 1 4)" "stop"
eq "leading zeros are decimal (08/09 are not invalid octal)" "$(ext 3 3 3 6 08 12 1 09)" "continue"
eq "rc is always 0" "$(gate_burst_extend_decision a b c d >/dev/null; echo $?)" "0"

# THE REQUIRED CASE: queue 5, 2 live reviewers, ceiling 6, GATE_REVIEWERS_PER_RUN=1. Round r starts with LIVE_REVIEWERS=2+r (each admitted run's
# reviewer is counted from the next round on, ga-wcd86) and COUNT=5-r queued markers; the round admits one run and asks whether to go on.
burst_admits() {   # burst_admits <queue> <live0> <ceiling> <per_run> <fixed_cap> <rounds_cap> → how many runs the burst admits
  local queue="$1" live0="$2" ceil="$3" per="$4" cap="$5" rcap="$6" r=0 admits=0 live count d
  while :; do
    live=$(( live0 + r * per )); count=$(( queue - r ))
    [ "$count" -ge 1 ] || break
    [ $(( live + per )) -le "$ceil" ] || break          # the round's own headroom probe: this run does not fit → nothing admitted
    admits=$((admits + 1))
    d=$(gate_burst_extend_decision "$admits" "$cap" "$((r + 1))" "$rcap" "$live" "$ceil" "$per" "$((count - 1))")
    [ "${d%% *}" = "continue" ] || break
    r=$((r + 1))
  done
  echo "$admits"
}
eq "REQUIRED: queue 5 + 2 live reviewers + ceiling 6 + 1 reviewer per run → the burst admits 4" "$(burst_admits 5 2 6 1 3 6)" "4"
eq "…that is, up to the ceiling (2 live + 4 = 6), and no more" "$(( 2 + $(burst_admits 5 2 6 1 3 6) ))" "6"
eq "the same queue with the OLD cap and no extension (fixed cap only) admits 3" "$(burst_admits 5 2 6 1 3 3)" "3"
eq "queue 2 → 2 (the burst never admits more than there are markers)" "$(burst_admits 2 2 6 1 3 6)" "2"
eq "queue 9, nothing live, ceiling 6 → 6 (the ceiling bounds it; rounds cap 6)" "$(burst_admits 9 0 6 1 3 6)" "6"
eq "queue 9, nothing live, ceiling 6, rounds cap 4 → 4 (the round budget bounds it)" "$(burst_admits 9 0 6 1 3 4)" "4"
eq "queue 5 with 6 live (ceiling full) → 0 (it admits nothing, as before)" "$(burst_admits 5 6 6 1 3 6)" "0"
eq "per-run 2: queue 5, 2 live, ceiling 6 → 2 (2+2+2)" "$(burst_admits 5 2 6 2 3 6)" "2"

# ── 2. gate_admit_first_decision ───────────────────────────────────────────────
echo "── 2. Phase C goes after admission only when a slot is proven free ──"
af() { gate_admit_first_decision "$@" | awk '{print $1}'; }
NOW=1800000000
#   queued inflight per ceiling last now max enabled
eq "queued marker + 4 runs x1 + this one ≤ ceiling 6 + a full Phase C 60 s ago → yes" "$(af 3 4 1 6 $((NOW-60)) $NOW 900 1)" "yes"
eq "no marker queued → no" "$(af 0 4 1 6 $((NOW-60)) $NOW 900 1)" "no"
eq "the queue could not be read (empty) → no" "$(af '' 4 1 6 $((NOW-60)) $NOW 900 1)" "no"
eq "5 runs in flight: 5 + this one = 6 ≤ 6 → yes (the last free slot is still free)" "$(af 3 5 1 6 $((NOW-60)) $NOW 900 1)" "yes"
eq "6 runs in flight: 6 + this one = 7 > 6 → no (no slot provably free)" "$(af 3 6 1 6 $((NOW-60)) $NOW 900 1)" "no"
eq "2 per run, 3 runs in flight: (3+1)×2 = 8 > 6 → no" "$(af 3 3 2 6 $((NOW-60)) $NOW 900 1)" "no"
eq "2 per run, 2 runs in flight: (2+1)×2 = 6 ≤ 6 → yes" "$(af 3 2 2 6 $((NOW-60)) $NOW 900 1)" "yes"
eq "last full Phase C exactly at the limit → no (the finalize side goes first)" "$(af 3 4 1 6 $((NOW-900)) $NOW 900 1)" "no"
eq "last full Phase C 1 s inside the limit → yes" "$(af 3 4 1 6 $((NOW-899)) $NOW 900 1)" "yes"
eq "no last full Phase C on record (empty) → no" "$(af 3 4 1 6 '' $NOW 900 1)" "no"
eq "last full Phase C in the future (clock went back) → no" "$(af 3 4 1 6 $((NOW+5)) $NOW 900 1)" "no"
eq "last full Phase C not a number → no" "$(af 3 4 1 6 'abc' $NOW 900 1)" "no"
eq "the clock not a number → no" "$(af 3 4 1 6 $((NOW-60)) '' 900 1)" "no"
eq "GATE_ADMIT_FIRST=0 → no" "$(af 3 4 1 6 $((NOW-60)) $NOW 900 0)" "no"
eq "GATE_ADMIT_FIRST empty → no" "$(af 3 4 1 6 $((NOW-60)) $NOW 900 '')" "no"
eq "ceiling empty → no" "$(af 3 4 1 '' $((NOW-60)) $NOW 900 1)" "no"
eq "per-run empty → no" "$(af 3 4 '' 6 $((NOW-60)) $NOW 900 1)" "no"
eq "per-run 0 → no" "$(af 3 4 0 6 $((NOW-60)) $NOW 900 1)" "no"
eq "max age 0 → no" "$(af 3 4 1 6 $((NOW-60)) $NOW 0 1)" "no"
eq "in-flight count not a number → no" "$(af 3 'x' 1 6 $((NOW-60)) $NOW 900 1)" "no"
eq "leading zeros are decimal" "$(af 03 04 01 06 $((NOW-60)) $NOW 0900 1)" "yes"
eq "rc is always 0" "$(gate_admit_first_decision >/dev/null; echo $?)" "0"

# ── 3. the last-full-Phase-C file ──────────────────────────────────────────────
echo "── 3. the last full Phase C: read, write, failure ──"
F="$ROOT/lastfull"
export GATE_PHASE_C_LAST_FULL_FILE="$F"
rm -rf "$F"
eq "absent → empty" "$(gate_phase_c_last_full_read 2>/dev/null)" ""
eq "absent → nothing said" "$(gate_phase_c_last_full_read 2>&1 >/dev/null | wc -l | tr -d ' ')" "0"
gate_phase_c_last_full_write 1799999000 2>/dev/null
eq "write → read round trip" "$(gate_phase_c_last_full_read 2>/dev/null)" "1799999000"
eq "…the temp file is gone (atomic mv)" "$(ls "$ROOT" | grep -c '^lastfull\.tmp')" "0"
printf 'junk\n' > "$F"
eq "not a number → empty" "$(gate_phase_c_last_full_read 2>/dev/null)" ""
eq "…and said, on STDERR (the caller is \$( ), so stdout IS the value)" "$(gate_phase_c_last_full_read 2>&1 >/dev/null | grep -c 'does not hold an epoch')" "1"
eq "…and NOTHING on stdout" "$(gate_phase_c_last_full_read 2>/dev/null | wc -c | tr -d ' ')" "0"
rm -f "$F"; mkdir "$F"
eq "a directory where the file belongs → empty" "$(gate_phase_c_last_full_read 2>/dev/null)" ""
eq "…and said on stderr" "$(gate_phase_c_last_full_read 2>&1 >/dev/null | grep -c 'cannot be read\|does not hold')" "1"
eq "a write onto a directory fails: said on stderr…" "$(gate_phase_c_last_full_write 1799999999 2>&1 >/dev/null | grep -c 'could not record')" "1"
eq "…rc 0 (not fatal)" "$(gate_phase_c_last_full_write 1799999999 >/dev/null 2>&1; echo $?)" "0"
eq "…and the directory is untouched" "$([ -d "$F" ] && echo dir)" "dir"
rmdir "$F"
export GATE_PHASE_C_LAST_FULL_FILE=""
eq "no path configured: read is empty" "$(gate_phase_c_last_full_read 2>/dev/null)" ""
eq "…write is a no-op (rc 0)" "$(gate_phase_c_last_full_write 5 >/dev/null 2>&1; echo $?)" "0"

# ── 4. the REAL dispatcher as a real process ───────────────────────────────────
echo "── 4. Phase C, as a real process: four in-flight runs, one queued marker, a 600 s budget ──"
CITY2="$ROOT/city2"; A2="$CITY2/packs/town-deltas/assets"
mkdir -p "$A2" "$CITY2/.gc/logs" "$ROOT/fakebin" "$ROOT/tmp5"
ln -s "$REPO_ROOT/scripts" "$CITY2/scripts"
ln -s "$REPO_ROOT/agents" "$CITY2/agents"
for _f in "$SELF_DIR"/*; do
  _b="$(basename "$_f")"
  case "$_b" in quality-gate-dispatcher.sh) continue ;; esac
  if [ -f "$_f" ] && grep -q '^GC_CITY="/Users/athos/gt/.gascity-gastown-hq"' "$_f" 2>/dev/null; then
    sed "s|^GC_CITY=\"/Users/athos/gt/.gascity-gastown-hq\"|GC_CITY=\"$CITY2\"|" "$_f" > "$A2/$_b"
  else
    ln -s "$_f" "$A2/$_b"
  fi
done
stage_dispatcher() { sed "s|^GC_CITY=.*|GC_CITY=\"$CITY2\"|" "$1" > "$A2/$2"; echo "$A2/$2"; }
STAGED="$(stage_dispatcher "$DISPATCHER" quality-gate-dispatcher.sh)"
# FAKE_RUNS = how many in-flight runs the fake bd lists (default 4); each costs one `gc rig list` and ends in "could not resolve rig context".
cat > "$ROOT/fakebin/bd" <<'FAKEBD'
#!/bin/bash
case "$*" in
  *gate-status:running*)
    for i in $(seq 1 "${FAKE_RUNS:-4}"); do
      d="source_bead: b$i\nauthor: x\nrig: norig\nbranch: br$i\ntier: code\nrequired_reviewers: 1\nbranch_sha: abc\nmarker_id: m$i\nstarted_at: 2026-10-29T00:00:00Z\nverdict_timeout_minutes: 22"
      s="${s:+$s,}{\"id\":\"r$i\",\"title\":\"gate-run: br$i (b$i)\",\"description\":\"$d\"}"
    done
    echo "[$s]" ;;
  *gate-status:queued*)
    if [ "${FAKE_QUEUED:-1}" = "0" ]; then echo '[]'; else
    echo '[{"id":"m9","title":"gate-marker: br9 (b9)","labels":["type:quality-gate-marker","gate-status:queued"],"description":"source_bead: b9\nbranch: br9\nauthor: x\nrig: norig","created_at":"2026-10-29T00:00:00Z","priority":2,"metadata":{}}]'; fi ;;
  *"--json"*) echo "[]" ;;
esac
exit 0
FAKEBD
cat > "$ROOT/fakebin/gc" <<'FAKEGC'
#!/bin/bash
case "$*" in *"rig list"*) echo '{"rigs":[]}' ;; esac
exit 0
FAKEGC
chmod +x "$ROOT/fakebin/bd" "$ROOT/fakebin/gc"
LOG2="$CITY2/.gc/logs/quality-gate-dispatcher.log"
DEFERRED2="$CITY2/.gc/gate-phase-c-deferred"
LASTFULL2="$CITY2/.gc/gate-phase-c-last-full"
sweep() {   # sweep <script> [VAR=value ...] → one sweep as a real process; leaves the log in $LOG2
  : > "$LOG2"
  local _script="$1"; shift
  local p n=0
  env PATH="$ROOT/fakebin:$PATH" TMPDIR="$ROOT/tmp5" GC_CITY="$CITY2" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache5" DRAIN_WINDOW_OVERRIDE="OPEN" \
      GATE_PREADMIT_BUDGET_SECS=600 GATE_MAX_REVIEWERS=6 GATE_REVIEWERS_PER_RUN=1 GATE_PHASE_C_LAST_FULL_FILE="$LASTFULL2" "$@" \
      bash "$_script" >/dev/null 2>&1 &
  p=$!
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 240 ]; do sleep 0.5; n=$((n+1)); done
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
  wait "$p"
}
reached() { grep -o 'gate-run r[0-9] — could not resolve rig context' "$LOG2" | sed 's/gate-run \(r[0-9]\) .*/\1/' | sort | tr '\n' ' ' | sed 's/ $//'; }
deferred_set() { tr ' ' '\n' < "$DEFERRED2" 2>/dev/null | grep '^r' | sort | tr '\n' ' ' | sed 's/ $//'; }

# A) a full Phase C 60 s ago, a queued marker, 4 runs x 1 + this one ≤ ceiling 6 → admit-first: no run is started, all four go to the next round
rm -f "$DEFERRED2"; printf '%s\n' "$(( $(date +%s) - 60 ))" > "$LASTFULL2"
sweep "$STAGED"; _rc=$?
eq "A: the round ends normally" "$_rc" "0"
eq "A: admit-first → NO in-flight run was started before admission" "$(reached)" ""
eq "A: …all four were written for the next round, each once" "$(deferred_set)" "r1 r2 r3 r4"
case "$(cat "$LOG2")" in *"Phase C: admit-first — 1 marker(s) queued, 4 in-flight run(s)"*"(ga-kzulj9w)"*) ok "A: the log says admit-first and why" ;; *) bad "A: no 'Phase C: admit-first — 1 marker(s) queued, 4 in-flight run(s)…' line: $(grep -E 'admit-first' "$LOG2" | cut -c1-200 | tr '\n' '|')" ;; esac
case "$(cat "$LOG2")" in *"admit-first — 4 of 4 in-flight run(s) left for the next round, which checks them first:"*) ok "A: …and that all 4 are left for the next round, which checks them first" ;; *) bad "A: no 'admit-first — 4 of 4 … left for the next round' line" ;; esac
case "$(cat "$LOG2")" in *"Found 1 queued marker(s)"*) ok "A: the round reaches the admission step ('Found 1 queued marker(s)')" ;; *) bad "A: the round never reached 'Found 1 queued marker(s)'" ;; esac
eq "A: the last-full time was NOT rewritten by a cut Phase C (it only ages)" "$(( $(date +%s) - $(cat "$LASTFULL2") >= 60 ))" "1"

# B) the next round: the deferred runs go first and, with the last-full time now stale, Phase C checks them all BEFORE admission (no starvation)
printf '%s\n' "$(( $(date +%s) - 2000 ))" > "$LASTFULL2"
sweep "$STAGED"; _rc=$?
eq "B: a stale last-full time (2000 s > 900 s): all four runs are checked this round" "$(reached)" "r1 r2 r3 r4"
case "$(cat "$LOG2")" in *"admit-first not applied — the last full Phase C is "*"old (limit 900s)"*) ok "B: the log says why admit-first was not applied" ;; *) bad "B: no 'admit-first not applied — the last full Phase C is …s old (limit 900s)': $(grep -E 'admit-first' "$LOG2" | cut -c1-200 | tr '\n' '|')" ;; esac
eq "B: nothing is deferred after a full Phase C" "$(deferred_set)" ""
eq "B: …and the full Phase C wrote the time (fresh again: age < 120 s)" "$(( $(date +%s) - $(cat "$LASTFULL2" 2>/dev/null || echo 0) < 120 ))" "1"

# C) the round right after B: a fresh time → admit-first again (the cycle: one full Phase C, then admissions first)
sweep "$STAGED"
eq "C: with the fresh time B left, the round admits first again (no run started)" "$(reached)" ""

# D) GATE_ADMIT_FIRST=0 → the budget alone, as before (all four checked)
rm -f "$DEFERRED2"; printf '%s\n' "$(( $(date +%s) - 60 ))" > "$LASTFULL2"
sweep "$STAGED" GATE_ADMIT_FIRST=0
eq "D: GATE_ADMIT_FIRST=0 → all four runs are checked (the old behaviour; the 600 s budget does not cut)" "$(reached)" "r1 r2 r3 r4"
eq "D: …no admit-first line" "$(grep -c 'admit-first' "$LOG2")" "0"

# E) no last-full time on record → the old order
rm -f "$DEFERRED2" "$LASTFULL2"
sweep "$STAGED"
eq "E: no last full Phase C on record → all four checked first" "$(reached)" "r1 r2 r3 r4"
eq "E: …and the full Phase C wrote it" "$([ -s "$LASTFULL2" ] && echo yes)" "yes"

# F) a last-full file that cannot be read → the old order, said on the real log's stream
rm -f "$DEFERRED2" "$LASTFULL2"; mkdir "$LASTFULL2"
sweep "$STAGED"
eq "F: a DIRECTORY where the last-full file belongs → all four checked (admit-first stays off)" "$(reached)" "r1 r2 r3 r4"
rm -rf "$LASTFULL2"

# G) no marker queued → no admit-first line, the old order
rm -f "$DEFERRED2"; printf '%s\n' "$(( $(date +%s) - 60 ))" > "$LASTFULL2"
sweep "$STAGED" FAKE_QUEUED=0
eq "G: nothing queued → all four runs are checked" "$(reached)" "r1 r2 r3 r4"
eq "G: …and it says nothing about admit-first" "$(grep -c 'admit-first' "$LOG2")" "0"

# H) six runs in flight: 6 + this one > ceiling 6 → no slot provably free → the old order
rm -f "$DEFERRED2"; printf '%s\n' "$(( $(date +%s) - 60 ))" > "$LASTFULL2"
sweep "$STAGED" FAKE_RUNS=6
eq "H: 6 runs in flight under ceiling 6 → admit-first not applied, all six checked" "$(reached)" "r1 r2 r3 r4 r5 r6"
case "$(cat "$LOG2")" in *"admit-first not applied — no reviewer slot is provably free (6 in-flight run(s) x 1 + this one > ceiling 6)"*) ok "H: the log says why" ;; *) bad "H: no 'no reviewer slot is provably free' line: $(grep -E 'admit-first' "$LOG2" | cut -c1-200 | tr '\n' '|')" ;; esac

# ── 5. wiring (drift guards) ───────────────────────────────────────────────────
echo "── 5. wiring ──"
grep -q 'BURST_DECISION=$(gate_burst_extend_decision' "$DISPATCHER" && ok "the continuation block asks gate_burst_extend_decision" || bad "the continuation block does not call gate_burst_extend_decision"
if grep -q 'if \[ "\$((GATE_ADMITS_DONE + 1))" -lt "\$GATE_MAX_ADMITS_PER_SWEEP" \] && \[ "\$((GATE_ADMIT_ROUND + 1))" -lt "\$GATE_MAX_ROUNDS_PER_SWEEP" \]' "$DISPATCHER"; then
  bad "the old fixed-cap-only continuation condition is still there"
else ok "the old fixed-cap-only continuation condition is gone"; fi
grep -q 'PC_ADMIT_FIRST:-0}" = "1" \]' "$DISPATCHER" && ok "the Phase C cut honours admit-first" || bad "the Phase C cut does not read PC_ADMIT_FIRST"
grep -q 'gate_phase_c_last_full_write "$(date +%s)"' "$DISPATCHER" && ok "a full Phase C records its time" || bad "no full-Phase-C time is recorded"

# ── 6. mutants ─────────────────────────────────────────────────────────────────
echo "── 6. mutants ──"
mutant_sub() {   # mutant_sub <name> <from> <to> → path of the dispatcher with exactly one occurrence of <from> replaced ("" if not exactly one)
  local out="$ROOT/mutant-$1.sh"
  MS_FROM="$2" MS_TO="$3" awk '{ i = index($0, ENVIRON["MS_FROM"]); if (i > 0) { $0 = substr($0, 1, i - 1) ENVIRON["MS_TO"] substr($0, i + length(ENVIRON["MS_FROM"])); n++ } print } END { exit (n == 1 ? 0 : 3) }' "$DISPATCHER" > "$out" \
    && echo "$out" || echo ""
}
probe() {   # probe <dispatcher> <expr...> → runs the command in a fresh shell that sourced <dispatcher>
  local d="$1"; shift
  ( export TMPDIR="$ROOT/tmp-probe"; mkdir -p "$TMPDIR"; GATE_DISPATCHER_LIB_ONLY=1 source "$d" >/dev/null 2>&1 || { echo SOURCE_FAIL; exit 0; }; set +e; warn() { printf 'WARN %s\n' "$*"; }; "$@" )
}
# no slot check past the fixed cap
M="$(mutant_sub nofree 'if [ "$_free" -ge "$_per" ]; then' 'if true; then')"
if [ -n "$M" ]; then eq "mutant: the burst ignores the free-slot test → it continues with live 5 + this run 1 = ceiling 6 (so the section-1 check goes red)" "$(probe "$M" gate_burst_extend_decision 4 3 4 6 5 6 1 1 | awk '{print $1}')" "continue"
else bad "mutant nofree: the anchor line is not there exactly once"; fi
# no round budget
M="$(mutant_sub norounds 'if [ "$_rnd" -ge "$_rcap" ]; then' 'if false; then')"
if [ -n "$M" ]; then eq "mutant: the round budget no longer stops the burst → it continues at round 6/6 (the check goes red)" "$(probe "$M" gate_burst_extend_decision 3 3 6 6 2 6 1 4 | awk '{print $1}')" "continue"
else bad "mutant norounds: the anchor line is not there exactly once"; fi
# no queued-marker test
M="$(mutant_sub noleft 'if [ "$_left" -lt 1 ]; then echo "stop no marker left in the queue"' 'if false; then echo "stop no marker left in the queue"')"
if [ -n "$M" ]; then eq "mutant: no queued-marker test → the burst goes on with an empty queue (the check goes red)" "$(probe "$M" gate_burst_extend_decision 3 3 3 6 2 6 1 0 | awk '{print $1}')" "continue"
else bad "mutant noleft: the anchor line is not there exactly once"; fi
# the in-flight proxy
M="$(mutant_sub noproxy 'if [ $(( (_n + 1) * _per )) -gt "$_ceil" ]; then' 'if false; then')"
if [ -n "$M" ]; then eq "mutant: no proven-free-slot test → admit-first says yes with 6 runs under ceiling 6 (the check goes red)" "$(probe "$M" gate_admit_first_decision 3 6 1 6 $((NOW-60)) $NOW 900 1 | awk '{print $1}')" "yes"
else bad "mutant noproxy: the anchor line is not there exactly once"; fi
# the staleness guard
M="$(mutant_sub nostale 'if [ "$_now" -lt "$_last" ] || [ $(( _now - _last )) -ge "$_max" ]; then' 'if false; then')"
if [ -n "$M" ]; then eq "mutant: no staleness guard → admit-first says yes on a 2000 s old Phase C (the check goes red)" "$(probe "$M" gate_admit_first_decision 3 4 1 6 $((NOW-2000)) $NOW 900 1 | awk '{print $1}')" "yes"
else bad "mutant nostale: the anchor line is not there exactly once"; fi
# the real process: admit-first not wired into the cut
M="$(mutant_sub nocut '&& { [ "${PC_ADMIT_FIRST:-0}" = "1" ] \' '&& { false \')"
if [ -n "$M" ]; then
  MS="$(stage_dispatcher "$M" mutant-nocut.sh)"
  rm -f "$DEFERRED2"; printf '%s\n' "$(( $(date +%s) - 60 ))" > "$LASTFULL2"
  sweep "$MS"
  eq "mutant: admit-first decided but never applied → all four runs are started (the check goes red)" "$(reached)" "r1 r2 r3 r4"
else bad "mutant nocut: the anchor line is not there exactly once"; fi
# the real process: the full Phase C no longer records its time
M="$(mutant_sub nowrite 'if [ "$PC_BUDGET_ON" = "1" ] && [ -z "$PC_DEFERRED_IDS" ]; then gate_phase_c_last_full_write' 'if false; then gate_phase_c_last_full_write')"
if [ -n "$M" ]; then
  MS="$(stage_dispatcher "$M" mutant-nowrite.sh)"
  rm -f "$DEFERRED2" "$LASTFULL2"
  sweep "$MS"
  eq "mutant: a full Phase C does not record its time → the file stays absent (the check goes red)" "$([ -s "$LASTFULL2" ] && echo yes)" ""
else bad "mutant nowrite: the anchor line is not there exactly once"; fi
# the reader's warning on stdout
M="$(mutant_sub stdoutwarn 'admit-first stays off until a full Phase C rewrites it (ga-kzulj9w)." >&2; return 0 ;; esac' 'admit-first stays off until a full Phase C rewrites it (ga-kzulj9w)."; return 0 ;; esac')"
if [ -n "$M" ]; then
  printf 'junk\n' > "$ROOT/lf-junk"
  eq "mutant: the reader's warning on stdout → nothing on stderr (the check goes red)" "$(GATE_PHASE_C_LAST_FULL_FILE="$ROOT/lf-junk" probe "$M" gate_phase_c_last_full_read 2>&1 >/dev/null | wc -l | tr -d ' ')" "0"
else bad "mutant stdoutwarn: the anchor line is not there exactly once"; fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
