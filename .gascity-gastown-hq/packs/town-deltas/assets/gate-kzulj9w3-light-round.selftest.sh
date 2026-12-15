#!/usr/bin/env bash
# gate-kzulj9w3-light-round.selftest.sh (ga-kzulj9w.3) — a rodada leve da rajada: o que a decide, o que a recusa, e que cada guarda tem dentes.
#
# Complementa gate-kzulj9w3-light-round-repro.selftest.sh (o teste TRAVADO que reproduz o defeito). Aqui, sem Dolt/gc/launchd vivos:
#   1. gate_light_round_decision (pura): só "yes" com o recurso ligado, uma pré-admissão cheia recente e COMPLETA, nenhum veredito fechado
#      sem coleta, sequência abaixo do teto e leituras numéricas; toda dúvida ("" / não-número / futuro / velho / dica ≠ none) é "no".
#   1b. gate_light_full_complete (pura): a rodada cheia só carimba com PROVA de que olhou todas as runs em voo (lista lida como array, cada run da
#      lista com as suas leituras respondidas, nenhuma deixada para a próxima); lista ilegível NÃO é «nada em voo».
#   2. gate_light_round_hint: lê o log de eventos de verdade (arquivo de rascunho) — none / pending / blind, sem confundir "não li" com "nada fechou".
#   3. gate_light_events_off_carried e gate_light_round_prepare: o que a rodada que termina deixa no ambiente (e que um "no" limpa tudo).
#   3b. GATE_LIGHT_ROUNDS: só o valor exato 1 liga (sem definir = ligado); 0 / off / false / vazio desligam.
#   4. o dispatcher REAL como processo real (cidade de rascunho, bd/gc falsos), uma rodada de continuação: a marca é recusada com a marca
#      velha, a sequência no teto, o recurso desligado, número ruim, o offset do log de eventos que não serve mais (log rotacionado) e fora de uma
#      continuação (rodada 0 / lock que não é do processo). 4b: a rodada cheia diz se carimbou a pré-admissão e por quê: lista ilegível (bd rc 1,
#      objeto de erro), run pulada antes das suas leituras e run deixada para a próxima NÃO carimbam; lista lida e vazia, ou toda run lida, carimbam.
#      Cada rodada começa com o cache de leitura vazio (o shim serve a última lista boa quando o bd falha).
#   5. fiação: a rajada decide antes do `exec`; o re-exec do "skip" apaga a marca; a Phase C e o Step 0a só rodam fora da rodada leve.
#   6. dentes: um mutante por guarda fica vermelho; a RAZÃO é comparada, não só o veredito (no bash 3.2 um $((10#)) vazio vale 0 e outra guarda
#      também diz "no": o mutante só morria no 5.2).
#
# Exit 0 iff tudo vale. Test seam: QG_KZULJ9W3_DISPATCHER aponta o teste para outro arquivo do dispatcher.
set -uo pipefail
# ga-9r7febl: o despachante ganhou esperas de verdade nas leituras que falham: a contagem global de sessões ilegível (GATE_VARIABLE_COUNT_WAIT_SECS, até 90 s por varredura) e a releitura do marker no claim
# (GATE_CLAIM_READ_RETRY_SLEEP, 2 x 8 s por claim cujo `bd show` falha; medido no gate-kzulj9w5-split). Numa cidade de rascunho, como a que este teste monta, não há cache da lista de sessões: o tmux responde, mas o shim do
# cache dá `unknown — no cache within the ceiling` a toda leitura da contagem (medido nas 8 suítes que levam esta linha), e a varredura dormiria os 90 s. A espera não é o objeto daqui: 0 = o fail-closed imediato de antes
# na contagem, e as releituras do claim continuam, sem o sono (quem testa a espera são gate-9r7febl-transient-reads*.selftest.sh).
export GATE_VARIABLE_COUNT_WAIT_SECS=0 GATE_CLAIM_READ_RETRY_SLEEP=0

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_KZULJ9W3_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
REPO_ROOT="$(cd "$SELF_DIR/../../.." && pwd)"

PASS=0
FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-kzulj9w3b.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
export TMPDIR="$ROOT/tmp"
mkdir -p "$TMPDIR"

GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" >/dev/null 2>&1 || { echo "FATAL: could not source dispatcher in lib-only mode"; exit 1; }
set +e
for _fn in gate_light_round_decision gate_light_full_complete gate_light_round_hint gate_light_round_prepare gate_light_events_off_carried; do
  type "$_fn" >/dev/null 2>&1 || { echo "FATAL: $_fn not defined by the dispatcher (ga-kzulj9w.3 missing?)"; exit 1; }
done
warn() { printf 'WARN %s\n' "$*"; }
log()  { printf 'LOG %s\n' "$*"; }

# ── 1. the decision ───────────────────────────────────────────────────────────
echo "── 1. gate_light_round_decision ──"
NOW=1800000000
dec() { gate_light_round_decision "$@" | awk '{print $1}'; }
#   on streak max full_at now max_age hint live per
eq "everything in order → yes" "$(dec 1 0 3 $((NOW-60)) $NOW 600 none 4 1)" "yes"
eq "the 3rd light round in a row is still allowed (streak 2 of max 3)" "$(dec 1 2 3 $((NOW-60)) $NOW 600 none 4 1)" "yes"
eq "streak at the cap (3 of 3) → no (a full round is due)" "$(dec 1 3 3 $((NOW-60)) $NOW 600 none 4 1)" "no"
eq "GATE_LIGHT_ROUNDS=0 → no" "$(dec 0 0 3 $((NOW-60)) $NOW 600 none 4 1)" "no"
eq "the full pre-admission is as old as the limit (600 s) → no" "$(dec 1 0 3 $((NOW-600)) $NOW 600 none 4 1)" "no"
eq "…one second younger → yes" "$(dec 1 0 3 $((NOW-599)) $NOW 600 none 4 1)" "yes"
eq "the stamp is in the FUTURE → no (a clock that cannot be trusted)" "$(dec 1 0 3 $((NOW+5)) $NOW 600 none 4 1)" "no"
eq "no stamp (\"\": the last full round left runs unchecked, or Phase C is off) → no" "$(dec 1 0 3 '' $NOW 600 none 4 1)" "no"
case "$(gate_light_round_decision 1 0 3 '' $NOW 600 none 4 1)" in "no no full pre-admission is on record"*) ok "…and for THAT reason (an empty stamp is refused before it is read as a number: bash 3.2 reads \$((10#)) as 0 and the age guard would say no for the wrong one; bash 5 aborts)" ;; *) bad "empty stamp refused for the wrong reason: $(gate_light_round_decision 1 0 3 '' $NOW 600 none 4 1)" ;; esac
eq "stamp is not a number → no" "$(dec 1 0 3 abc $NOW 600 none 4 1)" "no"
eq "hint pending (a verdict closed that nobody collected) → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 pending 4 1)" "no"
eq "hint blind (the event log could not be read) → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 blind 4 1)" "no"
eq "hint empty → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 '' 4 1)" "no"
eq "hint is something else → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 whatever 4 1)" "no"
eq "live reviewers empty → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 none '' 1)" "no"
eq "live reviewers not a number → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 none x 1)" "no"
eq "per-run empty → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 none 4 '')" "no"
eq "per-run 0 → no" "$(dec 1 0 3 $((NOW-60)) $NOW 600 none 4 0)" "no"
eq "streak not a number → no" "$(dec 1 '' 3 $((NOW-60)) $NOW 600 none 4 1)" "no"
eq "now empty → no" "$(dec 1 0 3 $((NOW-60)) '' 600 none 4 1)" "no"
eq "leading zeros are numbers, not octal (08 live, 09 stamp offset)" "$(dec 1 0 3 $((NOW-60)) $NOW 600 none 08 01)" "yes"
case "$(gate_light_round_decision 1 0 3 $((NOW-60)) $NOW 600 none 4 1)" in "yes light round 1/3: the last full pre-admission began 60s ago (limit 600s), no verdict closed since, live reviewers carried 4 + 1") ok "the yes names its reasons" ;; *) bad "the yes line: $(gate_light_round_decision 1 0 3 $((NOW-60)) $NOW 600 none 4 1)" ;; esac

# ── 1b. what a full round may stamp ───────────────────────────────────────────
echo "── 1b. gate_light_full_complete ──"
fcr() { gate_light_full_complete "$@"; }
#   phase_c_enabled list_read listed read left
eq "list read, 2 listed, 2 read, none left → yes" "$(fcr 1 1 2 2 '')" "yes"
eq "list read and EMPTY (nothing in flight, 0 of 0) → yes" "$(fcr 1 1 0 0 '')" "yes"
eq "leading zeros are numbers (02 listed, 02 read) → yes" "$(fcr 1 1 02 02 '')" "yes"
eq "Phase C off → no" "$(fcr 0 1 2 2 '')" "no Phase C is off"
eq "the list could not be read (a failed read falls back to [], count 0) → no" "$(fcr 1 0 0 0 '')" "no the list of in-flight runs could not be read, so none was looked at"
eq "…an empty flag is not 'read' either" "$(fcr 1 '' 0 0 '')" "no the list of in-flight runs could not be read, so none was looked at"
eq "1 of 2 runs read (one skipped on its own failed read) → no, counted" "$(fcr 1 1 2 1 '')" "no 1 of 2 in-flight run(s) read — a run skipped on a failed read has its own warn line"
eq "runs left for the next round → no, named" "$(fcr 1 1 2 2 'r2 r3')" "no run(s) left for the next round: r2 r3"
eq "the number listed is not a number → no" "$(fcr 1 1 x 0 '')" "no the number of in-flight runs is not a number"
eq "the number listed is empty → no" "$(fcr 1 1 '' 0 '')" "no the number of in-flight runs is not a number"
eq "the number read is empty → no" "$(fcr 1 1 2 '' '')" "no the number of runs read is not a number"
eq "more read than listed (a counter that cannot be right) → no" "$(fcr 1 1 2 3 '')" "no 3 of 2 in-flight run(s) read — a run skipped on a failed read has its own warn line"

# ── 2. the hint, from a real events file ──────────────────────────────────────
echo "── 2. gate_light_round_hint ──"
EV="$ROOT/events.jsonl"
GATE_EVENTS_FILE="$EV"; GATE_MIDSWEEP_ENABLED=1
vclose() { printf '{"type":"bead.closed","payload":{"labels":["type:quality-gate-verdict","gate-run:%s"]}}\n' "$1"; }
arm()  { GATE_MIDSWEEP_OFF=$(wc -c < "$EV" | tr -d ' '); GATE_MIDSWEEP_PENDING=""; GATE_MIDSWEEP_NEW=""; GATE_MIDSWEEP_DONE=""; GATE_ADMITTING_RUN=""; GATE_MIDSWEEP_BLIND_LOGGED=0; }
hint() { gate_light_round_hint >/dev/null 2>&1; printf '%s' "$GATE_LIGHT_HINT"; }
: > "$EV"; arm
eq "nothing appended → none" "$(hint)" "none"
printf '{"type":"bead.created","payload":{"labels":["type:task"]}}\n' >> "$EV"; arm; printf '{"type":"bead.created","payload":{"labels":["x"]}}\n' >> "$EV"
eq "an unrelated event → none" "$(hint)" "none"
arm; vclose ga-run1 >> "$EV"
gate_light_round_hint >/dev/null 2>&1
eq "a verdict closed since the offset → pending" "$GATE_LIGHT_HINT" "pending"
arm; vclose ga-run1 >> "$EV"; GATE_ADMITTING_RUN="ga-run1"
eq "…but it is the run being admitted → none" "$(hint)" "none"
arm; vclose ga-run1 >> "$EV"; GATE_MIDSWEEP_DONE=" ga-run1"
eq "…or one a mid-sweep child already finalized → none" "$(hint)" "none"
arm; GATE_MIDSWEEP_PENDING="ga-run2"
eq "a candidate an earlier safe point left pending → pending" "$(hint)" "pending"
arm; vclose ga-run3 >> "$EV"; GATE_ADMITTING_RUN="ga-run3"; GATE_MIDSWEEP_PENDING="ga-run4"
eq "one run skipped but another pending → pending" "$(hint)" "pending"
arm; GATE_MIDSWEEP_OFF=""
eq "no offset (the log could not be sized at arming) → blind" "$(hint)" "blind"
arm; GATE_EVENTS_FILE="$ROOT/no-such-events.jsonl"
eq "the event log is gone → blind (not 'nothing closed')" "$(hint)" "blind"
GATE_EVENTS_FILE="$EV"; arm; GATE_MIDSWEEP_ENABLED=0
eq "mid-sweep collection off → blind" "$(hint)" "blind"
GATE_MIDSWEEP_ENABLED=1; arm; GATE_MIDSWEEP_BLIND_LOGGED=1
eq "already blind this sweep → blind" "$(hint)" "blind"

# ── 3. the carry, and what prepare leaves in the environment ─────────────────
echo "── 3. gate_light_events_off_carried / gate_light_round_prepare ──"
GATE_LIGHT_EVENTS_OFF=120
eq "carried offset inside the log → the carried one" "$(gate_light_events_off_carried 500)" "120"
eq "…equal to the size → the carried one" "$(gate_light_events_off_carried 120)" "120"
eq "…beyond the size (the log was rotated) → none" "$(gate_light_events_off_carried 100)" ""
GATE_LIGHT_EVENTS_OFF=""; eq "no carried offset → none" "$(gate_light_events_off_carried 500)" ""
GATE_LIGHT_EVENTS_OFF="x1"; eq "carried offset not a number → none" "$(gate_light_events_off_carried 500)" ""
eq "size not a number → none" "$(GATE_LIGHT_EVENTS_OFF=5 gate_light_events_off_carried '')" ""

prep() {   # prep <env assignments…> → the GATE_LIGHT_* the next process would inherit, plus the log line
  ( : > "$EV"; arm
    GATE_LIGHT_ROUNDS=1; GATE_LIGHT_MAX_STREAK=3; GATE_LIGHT_MAX_AGE_SECS=600; GATE_LIGHT_OK=0; GATE_LIGHT_STREAK=0
    GATE_LIGHT_FULL_AT=$(( $(date +%s) - 60 )); LIVE_REVIEWERS=4; GATE_REVIEWERS_PER_RUN=1
    export GATE_LIGHT_LIVE_REVIEWERS=stale GATE_LIGHT_EVENTS_OFF=stale
    eval "$@"
    gate_light_round_prepare
    echo "ROUND=${GATE_LIGHT_ROUND:-unset} STREAK=${GATE_LIGHT_STREAK:-unset} LIVE=${GATE_LIGHT_LIVE_REVIEWERS:-unset} OFF=${GATE_LIGHT_EVENTS_OFF:-unset} FULLAT=$([ -n "${GATE_LIGHT_FULL_AT:-}" ] && echo set || echo empty)" )
}
OUT="$(prep ':')"
case "$OUT" in *"ROUND=1 STREAK=1 LIVE=5 OFF="[0-9]*) ok "a full round that qualifies leaves ROUND=1, STREAK=1, LIVE = live 4 + this run's 1, an event offset" ;; *) bad "prepare (yes): $OUT" ;; esac
case "$OUT" in *"the next round is LIGHT"*"(ga-kzulj9w.3)"*) ok "…and says it in the log" ;; *) bad "no 'next round is LIGHT' line: $OUT" ;; esac
OUT="$(prep 'GATE_LIGHT_OK=1; GATE_LIGHT_STREAK=2')"
case "$OUT" in *"ROUND=1 STREAK=3 LIVE=5"*) ok "a light round that qualifies counts one more (2 → 3)" ;; *) bad "prepare (light after 2): $OUT" ;; esac
OUT="$(prep 'GATE_LIGHT_OK=1; GATE_LIGHT_STREAK=3')"
case "$OUT" in *"the next round is FULL"*"ROUND=0 STREAK=0 LIVE=unset OFF=unset"*) ok "a light round at the cap → ROUND=0, the carried marks are CLEARED, the log says FULL" ;; *) bad "prepare (cap): $OUT" ;; esac
OUT="$(prep 'GATE_LIGHT_STREAK=2')"
case "$OUT" in *"ROUND=1 STREAK=1"*) ok "a FULL round starts the count again whatever the env said (stale STREAK=2 → 1)" ;; *) bad "prepare (full resets streak): $OUT" ;; esac
OUT="$(prep 'GATE_LIGHT_FULL_AT=""')"
case "$OUT" in *"the next round is FULL"*"ROUND=0"*"FULLAT=empty"*) ok "no stamp → FULL" ;; *) bad "prepare (no stamp): $OUT" ;; esac
OUT="$(prep 'vclose ga-late >> "$EV"')"
case "$OUT" in *"a verdict closed"*"ROUND=0"*) ok "a verdict that closed since → FULL (its finalize goes first)" ;; *) bad "prepare (pending): $OUT" ;; esac
OUT="$(prep 'LIVE_REVIEWERS=')"
case "$OUT" in *"ROUND=0"*) ok "an unreadable LIVE_REVIEWERS → FULL" ;; *) bad "prepare (no live): $OUT" ;; esac
OUT="$(prep 'GATE_LIGHT_ROUNDS=0')"
case "$OUT" in *"GATE_LIGHT_ROUNDS is off"*"ROUND=0"*) ok "GATE_LIGHT_ROUNDS=0 → FULL, said" ;; *) bad "prepare (off): $OUT" ;; esac

# ── 3b. the kill switch: only an exact 1 is on (unset = the default, on) ──────
echo "── 3b. GATE_LIGHT_ROUNDS ──"
sw() { ( if [ "$1" = UNSET ]; then unset GATE_LIGHT_ROUNDS; else GATE_LIGHT_ROUNDS="$1"; fi; GATE_DISPATCHER_LIB_ONLY=1 source "${2:-$DISPATCHER}" >/dev/null 2>&1; printf '%s' "${GATE_LIGHT_ROUNDS-UNSET}" ); }
eq "unset → on (the default)" "$(sw UNSET)" "1"
eq "1 → on" "$(sw 1)" "1"
for _v in 0 off false yes 2 ''; do eq "GATE_LIGHT_ROUNDS='$_v' → off (a misspelt switch falls toward the old behaviour, empty included)" "$(sw "$_v")" "0"; done

# ── 4. the REAL dispatcher as a real process: the marks are refused ──────────
echo "── 4. a continuation round, as a real process ──"
CITY2="$ROOT/city2"; A2="$CITY2/packs/town-deltas/assets"
mkdir -p "$A2" "$CITY2/.gc/logs" "$ROOT/fakebin" "$ROOT/tmp5"
: > "$CITY2/.gc/events.jsonl"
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
stage() { sed "s|^GC_CITY=.*|GC_CITY=\"$CITY2\"|" "$1" > "$A2/$2"; echo "$A2/$2"; }
STAGED="$(stage "$DISPATCHER" quality-gate-dispatcher.sh)"
cat > "$ROOT/fakebin/bd" <<'FAKEBD'
#!/bin/bash
case "$*" in
  *gate-status:running*)
    case "${FAKE_RUNNING:-}" in
      fail)   exit 1 ;;                                              # bd/Dolt down: nothing printed, rc 1
      object) echo '{"error":"database unavailable"}'; exit 0 ;;     # an error envelope with rc 0
      none)   echo '[]'; exit 0 ;;                                   # read fine: nothing is in flight
    esac
    for i in $(seq 1 "${FAKE_RUNS:-2}"); do
      d="source_bead: b$i\nauthor: x\nrig: norig\nbranch: br$i\ntier: code\nrequired_reviewers: 1\nbranch_sha: abc\nmarker_id: m$i\nstarted_at: 2026-10-29T00:00:00Z\nverdict_timeout_minutes: 22"
      s="${s:+$s,}{\"id\":\"r$i\",\"title\":\"gate-run: br$i (b$i)\",\"description\":\"$d\"}"
    done
    echo "[$s]" ;;
  *gate-status:queued*)
    echo '[{"id":"m9","title":"gate-marker: br9 (b9)","labels":["type:quality-gate-marker","gate-status:queued"],"description":"source_bead: b9\nbranch: br9\nauthor: x\nrig: norig","created_at":"2026-10-29T00:00:00Z","priority":2,"metadata":{}}]' ;;
  *"--json"*) echo "[]" ;;
esac
exit 0
FAKEBD
cat > "$ROOT/fakebin/gc" <<'FAKEGC'
#!/bin/bash
case "$*" in
  *"rig list"*) if [ -n "${FAKE_RIGDIR:-}" ]; then echo '{"rigs":[{"name":"norig","prefix":"nr","path":"'"$FAKE_RIGDIR"'"}]}'; else echo '{"rigs":[]}'; fi ;;
  *"session list"*) echo '[]' ;;
esac
exit 0
FAKEGC
chmod +x "$ROOT/fakebin/bd" "$ROOT/fakebin/gc"
LOG2="$CITY2/.gc/logs/quality-gate-dispatcher.log"
LASTFULL2="$CITY2/.gc/gate-phase-c-last-full"
DEFERRED2="$CITY2/.gc/gate-phase-c-deferred"
LOCKDIR="$ROOT/tmp5/quality-gate-dispatcher$(printf '%s' "$CITY2" | tr '/ ' '__').lock.d"
# rounds [--token-mismatch] <script> VAR=value … → one round as a real process. By default it is a continuation under a lock it owns.
rounds() {
  : > "$LOG2"; rm -rf "$LOCKDIR" "$DEFERRED2" "$ROOT/cache5"   # an EMPTY read cache per round: bd-list-cached serves the last good list when bd fails, so a round must not be answered by the one before it
  local _mode=own _script p n=0
  [ "${1:-}" = "--token-mismatch" ] && { _mode=other; shift; }
  [ "${1:-}" = "--no-lock" ] && { _mode=none; shift; }
  _script="$1"; shift
  env PATH="$ROOT/fakebin:$PATH" TMPDIR="$ROOT/tmp5" GC_CITY="$CITY2" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache5" DRAIN_WINDOW_OVERRIDE="OPEN" \
      GATE_PREADMIT_BUDGET_SECS=600 GATE_MAX_REVIEWERS=6 GATE_REVIEWERS_PER_RUN=1 GATE_PHASE_C_LAST_FULL_FILE="$LASTFULL2" GATE_ADMIT_FIRST=0 "$@" \
      bash -c 'if [ "$3" != none ]; then mkdir -p "$1"; tok="$$:selftest"; [ "$3" = other ] && tok="1:someone-else"; printf "%s\n" "$tok" > "$1/heartbeat"; export GATE_LOCK_TOKEN="$tok"; fi; exec bash "$2"' _ "$LOCKDIR" "$_script" "$_mode" >/dev/null 2>&1 &
  p=$!
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 240 ]; do sleep 0.5; n=$((n+1)); done
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
  wait "$p"
}
reached() { grep -o 'gate-run r[0-9] — could not resolve rig context' "$LOG2" | sed 's/gate-run \(r[0-9]\) .*/\1/' | sort | tr '\n' ' ' | sed 's/ $//'; }
is_light() { case "$(cat "$LOG2")" in *"Light round "*": Phase C and the Step 0a janitors are skipped"*) echo light ;; *) echo full ;; esac; }
GOOD=( GATE_ADMIT_ROUND=1 GATE_ADMITS_DONE=1 GATE_LIGHT_ROUND=1 GATE_LIGHT_STREAK=1 GATE_LIGHT_LIVE_REVIEWERS=4 GATE_LIGHT_EVENTS_OFF=0 )
NOWP="$(date +%s)"
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30))
eq "the control: good marks → light, no run checked" "$(is_light)/$(reached)" "light/"
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-700))
eq "a stamp older than the limit (700 s > 600 s) → FULL, both runs checked" "$(is_light)/$(reached)" "full/r1 r2"
case "$(cat "$LOG2")" in *"Light round refused — the last full pre-admission is "*"s old (limit 600s)"*) ok "…and the log says why" ;; *) bad "no 'Light round refused — … old (limit 600s)': $(grep -i 'refused' "$LOG2" | cut -c1-200)" ;; esac
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30)) GATE_LIGHT_STREAK=4
eq "a streak past the cap (4 > 3) → FULL" "$(is_light)/$(reached)" "full/r1 r2"
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30)) GATE_LIGHT_ROUNDS=0
eq "GATE_LIGHT_ROUNDS=0 → FULL" "$(is_light)/$(reached)" "full/r1 r2"
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30)) GATE_LIGHT_EVENTS_OFF=999999
eq "the event-log offset the round before left is BEYOND the log (rotated) → FULL, both runs checked" "$(is_light)/$(reached)" "full/r1 r2"
case "$(cat "$LOG2")" in *"Light round refused — the event-log offset the round before left is not usable"*) ok "…and the log says why" ;; *) bad "no 'Light round refused — the event-log offset…': $(grep -i 'refused' "$LOG2" | cut -c1-200)" ;; esac
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30)) GATE_LIGHT_LIVE_REVIEWERS=x
eq "a carried LIVE_REVIEWERS that is not a number → FULL" "$(is_light)/$(reached)" "full/r1 r2"
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=
eq "no stamp → FULL" "$(is_light)/$(reached)" "full/r1 r2"
rounds --no-lock "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30)) GATE_ADMIT_ROUND=0 GATE_ADMITS_DONE=0
eq "round 0 (not a continuation: marks inherited by a fresh sweep) → FULL" "$(is_light)/$(reached)" "full/r1 r2"
rounds --token-mismatch "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30))
eq "a lock that is not this process's → never light" "$(is_light)" "full"
rounds "$STAGED" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-700)) GATE_LIGHT_OK=1
eq "GATE_LIGHT_OK=1 in the environment is NOT trusted (stale marks + OK=1 → still FULL)" "$(is_light)/$(reached)" "full/r1 r2"

echo "── 4b. a full round stamps the pre-admission only with PROOF that it looked at every in-flight run ──"
mkdir -p "$ROOT/rigdir"
FULL1=( GATE_ADMIT_ROUND=1 GATE_ADMITS_DONE=1 )
stamp() { case "$(cat "$LOG2")" in *"Full pre-admission done: every in-flight run was "*"(ga-kzulj9w.3)"*) echo stamped ;; *"Full pre-admission NOT stamped — "*"the next round is full too (ga-kzulj9w.3)"*) echo withheld ;; *) echo silent ;; esac; }
why()   { grep -o 'Full pre-admission NOT stamped — .* — the next round is full too' "$LOG2" | head -1 | cut -c1-200; }
rounds "$STAGED" "${FULL1[@]}" FAKE_RIGDIR="$ROOT/rigdir"
eq "control: 2 runs in flight, the rig resolves, every read answers → stamped" "$(stamp)" "stamped"
rounds "$STAGED" "${FULL1[@]}" FAKE_RUNNING=none
eq "the list was READ and is empty (nothing in flight) → stamped" "$(stamp)" "stamped"
for _m in fail object; do
  rounds "$STAGED" "${FULL1[@]}" FAKE_RUNNING=$_m
  eq "the list could NOT be read (bd said: $_m) → withheld, never 'every run was reached'" "$(stamp)" "withheld"
  case "$(why)" in *"the list of in-flight runs could not be read"*) ok "…and the reason names the unreadable list" ;; *) bad "bd said $_m: wrong/missing reason: [$(why)]" ;; esac
done
rounds "$STAGED" "${FULL1[@]}"
eq "2 runs listed but the rig does not resolve (each skipped before its own reads) → withheld" "$(stamp)" "withheld"
case "$(why)" in *"0 of 2 in-flight run(s) read"*) ok "…and the reason counts them (0 of 2)" ;; *) bad "wrong/missing reason: [$(why)]" ;; esac
rm -f "$LASTFULL2"; printf '%s\n' "$((NOWP-60))" > "$LASTFULL2"
rounds "$STAGED" "${FULL1[@]}" GATE_ADMIT_FIRST=1 FAKE_QUEUED=1
eq "a round that LEFT runs for the next one (admit-first) → withheld, the rotation is never starved" "$(stamp)" "withheld"
case "$(why)" in *"run(s) left for the next round"*) ok "…and the reason names the runs left" ;; *) bad "wrong/missing reason: [$(why)]" ;; esac
rounds "$STAGED" "${FULL1[@]}" GATE_LIGHT_ROUNDS=0
eq "GATE_LIGHT_ROUNDS=0 → the full round stays silent about it" "$(grep -c 'Full pre-admission' "$LOG2")" "0"

# ── 5. wiring ─────────────────────────────────────────────────────────────────
echo "── 5. wiring ──"
n() { grep -c -- "$1" "$DISPATCHER"; }
eq "the burst decides about the next round BEFORE its exec" "$(awk '/gate_light_round_prepare \|\| true/{p=NR} /^    exec bash "\$0"$/{if(p&&NR>p){print "before"; exit}}' "$DISPATCHER")" "before"
eq "the skip-ineligible re-exec clears the mark" "$(awk '/export GATE_LIGHT_ROUND=0$/{p=NR} /^    exec bash "\$0"$/{if(p&&NR>p&&NR-p<4){print "yes"; exit}}' "$DISPATCHER")" "yes"
eq "Phase C runs only outside a light round" "$(n 'if \[ "${GATE_PHASE_C_ENABLED:-1}" = "1" \] && \[ "${GATE_LIGHT_OK:-0}" != "1" \]; then')" "1"
eq "GATE_LIGHT_OK is plain-assigned (never read from the environment)" "$(n '^GATE_LIGHT_OK=0 ')" "1"
eq "GATE_LIGHT_OK=1 is set in exactly one place" "$(n '^        GATE_LIGHT_OK=1$')" "1"
eq "the janitors + LIVE_REVIEWERS reading sit in the else of the light branch" "$(awk '/^if \[ "\$\{GATE_LIGHT_OK:-0\}" = "1" \]; then$/{a=NR} /^else$/{if(a&&!e)e=NR} /^LIVE_REVIEWERS=\$\(headroom_live_reviewers/{l=NR} /^fi   # ga-kzulj9w.3: end of the full-round-only block/{f=NR} END{print (a&&e&&l&&f&&a<e&&e<l&&l<f)?"yes":"no"}' "$DISPATCHER")" "yes"

# ── 6. teeth: a mutant per guard goes red ─────────────────────────────────────
echo "── 6. mutants ──"
mut() {   # mut <name> <python-replace-old> <python-replace-new> → a mutated dispatcher file
  python3 -I - "$DISPATCHER" "$ROOT/mut-$1.sh" "$2" "$3" <<'PYEOF'
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src).read()
assert s.count(old) >= 1, "mutation anchor not found: " + old[:70]
open(dst, "w").write(s.replace(old, new, 1))
PYEOF
}
fn_green() {   # fn_green <mutant file> → "green" iff the pure-function table (section 1 + the 3 hint cases) still passes on it
  ( GATE_DISPATCHER_LIB_ONLY=1 source "$1" >/dev/null 2>&1 || exit 2
    set +e; N=1800000000; f=0
    [ "$(gate_light_round_decision 1 0 3 $((N-60)) $N 600 none 4 1 | awk '{print $1}')" = yes ]     || f=1
    [ "$(gate_light_round_decision 1 3 3 $((N-60)) $N 600 none 4 1 | awk '{print $1}')" = no ]      || f=1
    [ "$(gate_light_round_decision 1 0 3 $((N-600)) $N 600 none 4 1 | awk '{print $1}')" = no ]     || f=1
    [ "$(gate_light_round_decision 1 0 3 $((N-60)) $N 600 pending 4 1 | awk '{print $1}')" = no ]   || f=1
    [ "$(gate_light_round_decision 1 0 3 $((N-60)) $N 600 blind 4 1 | awk '{print $1}')" = no ]     || f=1
    case "$(gate_light_round_decision 1 0 3 '' $N 600 none 4 1)" in "no no full pre-admission is on record"*) ;; *) f=1 ;; esac   # the REASON, not only "no": bash 3.2 reads an empty $((10#)) as 0 and the age guard says no too
    [ "$(gate_light_round_decision 1 0 3 $((N+9)) $N 600 none 4 1 | awk '{print $1}')" = no ]       || f=1
    [ "$(gate_light_round_decision 0 0 3 $((N-60)) $N 600 none 4 1 | awk '{print $1}')" = no ]      || f=1
    [ "$(gate_light_round_decision 1 0 3 $((N-60)) $N 600 none '' 1 | awk '{print $1}')" = no ]     || f=1
    exit $f ) >/dev/null 2>&1 && echo green || echo red
}
mut m_age   '[ "$_now" -lt "$_full" ] || [ $(( _now - _full )) -ge "$_age" ]'   '[ "$_now" -lt "$_full" ]'
eq "mutant: the age limit removed → the decision table goes red" "$(fn_green "$ROOT/mut-m_age.sh")" "red"
mut m_streak 'if [ "$_streak" -ge "$_max" ]; then echo "no ${_streak}'  'if false; then echo "no ${_streak}'
eq "mutant: the streak cap removed → red" "$(fn_green "$ROOT/mut-m_streak.sh")" "red"
mut m_pend  '    pending) echo "no a verdict closed since the last full Phase C'  '    pending) : ; ;; zz) echo "no a verdict closed since the last full Phase C'
eq "mutant: a pending verdict ignored → red" "$(fn_green "$ROOT/mut-m_pend.sh")" "red"
mut m_blind '    *) echo "no the event log could not be read, so a closed verdict cannot be ruled out"; return 0 ;;'  '    *) : ;;'
eq "mutant: an unreadable hint taken as 'none' → red" "$(fn_green "$ROOT/mut-m_blind.sh")" "red"
mut m_stamp 'case "$_full" in '"''"'|*[!0-9]*) echo "no no full pre-admission is on record'  'case "$_full" in zz) echo "no no full pre-admission is on record'
eq "mutant: a missing stamp accepted → red" "$(fn_green "$ROOT/mut-m_stamp.sh")" "red"
fc_green() {   # fc_green <mutant file> → "green" iff the stamp table still passes on it (each row names its reason)
  ( GATE_DISPATCHER_LIB_ONLY=1 source "$1" >/dev/null 2>&1 || exit 2
    set +e; f=0
    chk() { local want="$1"; shift; case "$(gate_light_full_complete "$@")" in "$want"*) ;; *) f=1 ;; esac; }
    chk "yes" 1 1 2 2 ''
    chk "yes" 1 1 0 0 ''
    chk "no Phase C is off" 0 1 2 2 ''
    chk "no the list of in-flight runs could not be read" 1 0 0 0 ''
    chk "no 1 of 2 in-flight run(s) read" 1 1 2 1 ''
    chk "no run(s) left for the next round" 1 1 2 2 'r2'
    chk "no the number of in-flight runs is not a number" 1 1 x 0 ''
    exit $f ) >/dev/null 2>&1 && echo green || echo red
}
mut m_fc_en   '[ "$_en" = "1" ] ||'    'true ||'
eq "mutant: the stamp ignores Phase C being off → red" "$(fc_green "$ROOT/mut-m_fc_en.sh")" "red"
mut m_fc_read '[ "$_read" = "1" ] ||'  'true ||'
eq "mutant: the stamp ignores an unread list → red" "$(fc_green "$ROOT/mut-m_fc_read.sh")" "red"
mut m_fc_cnt  '[ "$_rd" -eq "$_n" ] ||' 'true ||'
eq "mutant: the stamp ignores runs that were not read → red" "$(fc_green "$ROOT/mut-m_fc_cnt.sh")" "red"
mut m_fc_def  '[ -z "$_def" ] ||'      'true ||'
eq "mutant: the stamp ignores runs left for the next round → red" "$(fc_green "$ROOT/mut-m_fc_def.sh")" "red"
mut m_fc_num  'case "$_n" in '"''"'|*[!0-9]*) echo "no the number of in-flight runs'  'case "$_n" in zz) echo "no the number of in-flight runs'
eq "mutant: a count that is not a number accepted → red" "$(fc_green "$ROOT/mut-m_fc_num.sh")" "red"
mut m_p1 'if [ "${GATE_PHASE_C_ENABLED:-1}" = "1" ] && [ "${GATE_LIGHT_OK:-0}" != "1" ]; then'  'if [ "${GATE_PHASE_C_ENABLED:-1}" = "1" ]; then'
STAGED_M="$(stage "$ROOT/mut-m_p1.sh" quality-gate-dispatcher.mut1.sh)"
rounds "$STAGED_M" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30))
eq "mutant: Phase C not gated on the light round → the light round checks the runs (red)" "$(reached)" "r1 r2"
mut m_trust $'        GATE_LIGHT_OK=1\n      else'  $'        GATE_LIGHT_OK=0\n      else'
STAGED_M2="$(stage "$ROOT/mut-m_trust.sh" quality-gate-dispatcher.mut2.sh)"
rounds "$STAGED_M2" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30))
eq "mutant: the marks never trusted → no light round (red)" "$(is_light)" "full"
mut m_wread 'PC_LIST_READ=0; PC_RUNS_READ_N=0;'  'PC_LIST_READ=1; PC_RUNS_READ_N=0;'
rounds "$(stage "$ROOT/mut-m_wread.sh" quality-gate-dispatcher.mut3.sh)" "${FULL1[@]}" FAKE_RUNNING=fail
eq "mutant: the list-read flag starts as 1 → a list that could not be read is stamped again (red)" "$(stamp)" "stamped"
mut m_wcnt 'PC_RUNS_READ_N=$(( ${PC_RUNS_READ_N:-0} + 1 ))'  ': no run is counted'
rounds "$(stage "$ROOT/mut-m_wcnt.sh" quality-gate-dispatcher.mut4.sh)" "${FULL1[@]}" FAKE_RIGDIR="$ROOT/rigdir"
eq "mutant: no run is ever counted as read → nothing is ever stamped, the feature is dead (red)" "$(stamp)" "withheld"
mut m_wsw 'case "$GATE_LIGHT_ROUNDS" in 1) ;; *) GATE_LIGHT_ROUNDS=0 ;; esac'  'case "$GATE_LIGHT_ROUNDS" in 0|1) ;; *) GATE_LIGHT_ROUNDS=1 ;; esac'
eq "mutant: a misspelt kill switch read as on again (off → 1) → the table is red" "$(sw off "$ROOT/mut-m_wsw.sh")" "1"
mut m_wsw2 'GATE_LIGHT_ROUNDS="${GATE_LIGHT_ROUNDS-1}"'  'GATE_LIGHT_ROUNDS="${GATE_LIGHT_ROUNDS:-1}"'
eq "mutant: set-but-empty read as the default (:- instead of -) → the table is red" "$(sw '' "$ROOT/mut-m_wsw2.sh")" "1"
mut m_wrot $'    GATE_LIGHT_OK=0\n    log "Light round refused'  $'    :\n    log "Light round refused'
rounds "$(stage "$ROOT/mut-m_wrot.sh" quality-gate-dispatcher.mut6.sh)" "${GOOD[@]}" GATE_LIGHT_FULL_AT=$((NOWP-30)) GATE_LIGHT_EVENTS_OFF=999999
eq "mutant: a rotated event log no longer revokes the light round (red)" "$(is_light)" "light"

echo
echo "gate-kzulj9w3-light-round: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
