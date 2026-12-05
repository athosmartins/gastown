#!/usr/bin/env bash
# prod-tests/gascity/story-ga-4knwn5z.sh — prod test da ga-4knwn5z: o auto-refino não cede a vez ao gate por causa de UMA revisão em andamento (o irmão do ga-sxvljqw).
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar
#
# O QUE VERIFICA (no arquivo IMPLANTADO): o dispatcher parseia; _ar_gate_congested lê só a fila (nenhuma consulta de gate-run gate-status:running na função) com --limit 0 e o limiar
#   AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED; e o selftest que reproduz o defeito (30 verificações: 1 revisão rodando + 0 na fila = não congestionado; limiar; fail-open) passa contra a árvore viva.
# O QUE NÃO VERIFICA: o yield do auto-refino de ponta a ponta com o Dolt quente (a função é a única mudança de comportamento; a região que a chama não mudou).
# POR QUE É SEGURO RODAR: o selftest usa um bd falso e um diretório temporário; nada é lido nem escrito no Dolt.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-4knwn5z). Sai 0 se passar.
set -uo pipefail
CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
A="$CITY/packs/town-deltas/assets"
log()  { echo "[prod-test:gascity ga-4knwn5z] $*"; }
fail() { echo "[prod-test:gascity ga-4knwn5z] FAIL: $*" >&2; exit 1; }
for f in auto-refino-dispatcher.sh auto-refino-dispatcher.gate-congested-queue.selftest.sh selftest-sandbox-path.lib.sh; do [[ -f "$A/$f" ]] || fail "arquivo implantado ausente: $A/$f"; done
/bin/bash -n "$A/auto-refino-dispatcher.sh" || fail "o dispatcher não parseia"
fn="$(awk '/^_ar_gate_congested\(\) *\{/{f=1} f{print} f&&/^}$/{exit}' "$A/auto-refino-dispatcher.sh")"
[[ -n "$fn" ]] || fail "_ar_gate_congested() não encontrada no dispatcher implantado"
body="$(printf '%s\n' "$fn" | grep -vE '^[[:space:]]*#')"            # só código: comentário que cita a regra antiga não conta
printf '%s\n' "$body" | grep -q 'gate-status:queued' || fail "a função não lê a fila de marcadores"
printf '%s\n' "$body" | grep -q 'gate-status:running' && fail "a função ainda consulta gate-run gate-status:running: uma revisão em andamento voltaria a contar como fila"
printf '%s\n' "$body" | grep -q -- '--limit 0' || fail "a consulta da fila sem --limit 0: o bd corta em 50 sem aviso"
printf '%s\n' "$body" | grep -q 'AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED' || fail "a função não usa o limiar AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED"
log "a função implantada lê só a fila, com --limit 0 e o limiar ✓"
out="$(timeout 300 /bin/bash "$A/auto-refino-dispatcher.gate-congested-queue.selftest.sh" 2>&1)" || { printf '%s\n' "$out" | tail -15 >&2; fail "o selftest da fila saiu ≠ 0 contra a árvore viva"; }
line="$(printf '%s\n' "$out" | grep -E '^RESULT: [0-9]+ passed, 0 failed$' | tail -1)"
[[ -n "$line" ]] || { printf '%s\n' "$out" | tail -8 >&2; fail "sem a linha final 'RESULT: N passed, 0 failed'"; }
n="${line#RESULT: }"; n="${n%% *}"
[[ "$n" -ge 28 ]] || fail "só $n verificações rodaram (esperado >= 28)"
log "selftest da fila: $line ✓"
log "PASS"
exit 0
