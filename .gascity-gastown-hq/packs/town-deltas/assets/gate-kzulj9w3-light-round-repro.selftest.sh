#!/usr/bin/env bash
# gate-kzulj9w3-light-round-repro.selftest.sh (ga-kzulj9w.3) — REPRODUZ o defeito: a rodada de continuação da rajada refaz tudo.
#
# O defeito (medido no log vivo do dispatcher, 08/12 00:16-02:53, ~9 admissões/h com fila 10-20 e 3-5 revisores vivos de teto 8):
# cada rodada da rajada (`exec bash "$0"` depois de cada admissão) é um processo novo que repete, antes de admitir o próximo marker,
# a Phase C inteira (uma conferência por run em voo, ~10-20 s cada) e os zeladores do Step 0a (zumbis, `gc session list`, reconciliar
# main dos rigs, needs-rebase velhos) — ~155-185 s de ~340-390 s por rodada, quase todos para constatar "nada mudou há 3 minutos".
# O admit-first (ga-kzulj9w.1) não resolvia: ele só vale com a "última Phase C COMPLETA" a ≤ 300 s, e a rodada dura mais que isso.
#
# O que este teste prova (o dispatcher REAL como processo real, numa cidade de rascunho com bd/gc falsos; sem Dolt/gc/launchd vivos):
#   A. uma rodada de continuação (GATE_ADMIT_ROUND>0, sob o lock que o próprio processo detém) que recebe da rodada anterior a marca de
#      "rodada leve" (a pré-admissão completa foi há 30 s, nenhum veredito novo, vaga de revisor sobrando) NÃO confere nenhuma das 4 runs
#      em voo e NÃO roda o zelador de sessões do Step 0a-2 (sobra 1 `gc session list`: a leitura do teto GLOBAL de sessões do headroom,
#      que falha fechado e é mantida a cada admissão), mas chega a "Found 1 queued marker(s)" e usa o LIVE_REVIEWERS que veio.
#   B. o controle: a MESMA rodada sem a marca (a rodada cheia de hoje) confere as 4 runs e roda o zelador (2 `gc session list`) — prova
#      que a sonda enxerga o que a rodada leve pula.
# O contrato de ambiente que a rodada anterior deixa (e que este teste fixa): GATE_LIGHT_ROUND=1, GATE_LIGHT_STREAK, GATE_LIGHT_FULL_AT
# (epoch da última pré-admissão completa), GATE_LIGHT_LIVE_REVIEWERS, GATE_LIGHT_EVENTS_OFF (byte do log de eventos até onde já se olhou).
#
# Exit 0 iff tudo vale. No HEAD anterior ao conserto FALHA em A (a rodada confere as 4 runs e roda o zelador de sessões).
# Test seam: QG_KZULJ9W3_DISPATCHER aponta o teste para outro arquivo do dispatcher.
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

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-kzulj9w3.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT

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
STAGED="$A2/quality-gate-dispatcher.sh"
sed "s|^GC_CITY=.*|GC_CITY=\"$CITY2\"|" "$DISPATCHER" > "$STAGED"

CALLS="$ROOT/calls.log"
# FAKE_RUNS = quantas runs em voo o bd falso lista (4); cada uma custa um `gc rig list` e termina em "could not resolve rig context".
cat > "$ROOT/fakebin/bd" <<'FAKEBD'
#!/bin/bash
echo "bd $*" >> "${CALLS_LOG:-/dev/null}"
case "$*" in
  *gate-status:running*)
    for i in $(seq 1 "${FAKE_RUNS:-4}"); do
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
echo "gc $*" >> "${CALLS_LOG:-/dev/null}"
case "$*" in
  *"rig list"*) echo '{"rigs":[]}' ;;
  *"session list"*) echo '[]' ;;
esac
exit 0
FAKEGC
chmod +x "$ROOT/fakebin/bd" "$ROOT/fakebin/gc"
LOG2="$CITY2/.gc/logs/quality-gate-dispatcher.log"
DEFERRED2="$CITY2/.gc/gate-phase-c-deferred"
LASTFULL2="$CITY2/.gc/gate-phase-c-last-full"
LOCKDIR="$ROOT/tmp5/quality-gate-dispatcher$(printf '%s' "$CITY2" | tr '/ ' '__').lock.d"

# cont_sweep [VAR=value ...] → UMA rodada de continuação da rajada, como processo real. O processo grava o heartbeat do lock com o seu
# próprio pid e dá `exec` no dispatcher (o exec preserva o pid): é exatamente o que a rodada anterior deixa para a seguinte.
cont_sweep() {
  : > "$LOG2"; : > "$CALLS"; rm -rf "$LOCKDIR" "$DEFERRED2"
  local p n=0
  env PATH="$ROOT/fakebin:$PATH" TMPDIR="$ROOT/tmp5" GC_CITY="$CITY2" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache5" DRAIN_WINDOW_OVERRIDE="OPEN" \
      CALLS_LOG="$CALLS" GATE_PREADMIT_BUDGET_SECS=600 GATE_MAX_REVIEWERS=6 GATE_REVIEWERS_PER_RUN=1 GATE_PHASE_C_LAST_FULL_FILE="$LASTFULL2" \
      GATE_ADMIT_FIRST=0 GATE_ADMIT_ROUND=1 GATE_ADMITS_DONE=1 "$@" \
      bash -c 'mkdir -p "$1"; tok="$$:repro"; printf "%s\n" "$tok" > "$1/heartbeat"; export GATE_LOCK_TOKEN="$tok"; exec bash "$2"' _ "$LOCKDIR" "$STAGED" >/dev/null 2>&1 &
  p=$!
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 240 ]; do sleep 0.5; n=$((n+1)); done
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
  wait "$p"
}
reached()    { grep -o 'gate-run r[0-9] — could not resolve rig context' "$LOG2" | sed 's/gate-run \(r[0-9]\) .*/\1/' | sort | tr '\n' ' ' | sed 's/ $//'; }
session_list_calls() { grep -c '^gc .* session list' "$CALLS" 2>/dev/null || true; }

NOW="$(date +%s)"
echo "── A. rodada de continuação COM a marca de rodada leve: nada a refazer ──"
cont_sweep GATE_LIGHT_ROUND=1 GATE_LIGHT_STREAK=1 GATE_LIGHT_FULL_AT="$((NOW - 30))" GATE_LIGHT_LIVE_REVIEWERS=4 GATE_LIGHT_EVENTS_OFF=0; _rc=$?
eq "A: a rodada termina normalmente" "$_rc" "0"
eq "A: NENHUMA das 4 runs em voo foi conferida (a pré-admissão completa foi há 30 s, nenhum veredito novo)" "$(reached)" ""
eq "A: o zelador de sessões não rodou: sobra só a leitura do teto global do headroom (1 gc session list; a cheia faz 2)" "$(session_list_calls)" "1"
case "$(cat "$LOG2")" in *"Found 1 queued marker(s)"*) ok "A: chega a 'Found 1 queued marker(s)' (a admissão acontece)" ;; *) bad "A: nunca chegou a 'Found 1 queued marker(s)': $(tail -n 5 "$LOG2" | cut -c1-160 | tr '\n' '|')" ;; esac
case "$(cat "$LOG2")" in *"LIVE_REVIEWERS=4"*"(ga-kzulj9w.3)"*) ok "A: o log diz que a rodada é leve e qual LIVE_REVIEWERS veio da rodada anterior" ;; *) bad "A: nenhuma linha 'LIVE_REVIEWERS=4 … (ga-kzulj9w.3)' no log: $(grep -ci 'light\|leve' "$LOG2") linha(s) com light/leve" ;; esac

echo "── B. controle: a MESMA rodada sem a marca (a rodada cheia de hoje) confere tudo ──"
cont_sweep; _rc=$?
eq "B: a rodada termina normalmente" "$_rc" "0"
eq "B: as 4 runs em voo são conferidas" "$(reached)" "r1 r2 r3 r4"
eq "B: o zelador roda (2 gc session list: zelador + teto global do headroom — a sonda enxerga o que a rodada leve pula)" "$(session_list_calls)" "2"

echo
echo "gate-kzulj9w3-light-round-repro: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
