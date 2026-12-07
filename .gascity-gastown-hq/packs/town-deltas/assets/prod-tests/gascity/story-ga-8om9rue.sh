#!/usr/bin/env bash
# prod-tests/gascity/story-ga-8om9rue.sh — prod test da ga-8om9rue: a rodada noturna dos selftests do hq pode ir ao mini 16 (bandeira <cidade>/.gc/hq-selftests-mini16.on), e o `git fetch` do motor
# tenta até 3 vezes e diz o motivo no resumo.
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar · O que é aviso e não falha
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS no 64, que é macOS de verdade): o motor, o orquestrador, o wrapper e o selftest existem e parseiam (bash 3.2 do macOS, python3); e as seções S9 (o wrapper e a bandeira),
#   S11 (o motor: host, nice, fetch) e S12 (o orquestrador contra um ssh de mentira) do selftest do motor passam AQUI. O S12 roda os trechos de shell que o orquestrador manda ao 16 (shasum, ps, find, nohup, kill,
#   sleep 0.1) no userland do macOS: é o que o nó Linux, onde a bead foi construída, não pôde provar.
# O QUE NÃO VERIFICA — e não diz que verifica: o 16 de verdade (o ssh pelo tailnet, o espelho completo vindo do GitHub com a credencial do 16, o sandbox-exec e o nice lá, a duração e o `completo` da rodada) e o
#   selftest do motor INTEIRO (as outras seções levam ~9 min no mini sob carga). A aceitação da bead é 1 rodada `completo` numa noite, lida no .out e no results.jsonl do 64, depois de ligar a bandeira.
# POR QUE É SEGURO RODAR: os selftests usam pastas e estados temporários e um ssh de mentira; nada é escrito na cidade nem no 16. A única conversa com o 16 é um `true` por ssh, só para dizer no log se o 64 o alcança.
# O QUE É AVISO E NÃO FALHA: a bandeira ligada ou desligada (é decisão do Mayor), e o 16 que não responde ao `true` (a rodada noturna diria 16-ssh-falhou; aqui é só o aviso).
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-8om9rue). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
M64="$CITY/scripts/mini64"
BASH32=/bin/bash
log()  { echo "[prod-test:gascity ga-8om9rue] $*"; }
warn() { echo "[prod-test:gascity ga-8om9rue] AVISO: $*"; }
fail() { echo "[prod-test:gascity ga-8om9rue] FAIL: $*" >&2; exit 1; }
[[ -x "$BASH32" ]] || fail "$BASH32 não executa: não dá para checar a sintaxe no interpretador de verdade"

ENGINE="$M64/hq-selftests-64.py"; ORQ="$M64/hq-selftests-16.py"; WRAP="$M64/hq-selftests-64.sh"; TESTE="$M64/hq-selftests-64.selftest.sh"
for f in "$ENGINE" "$ORQ" "$WRAP" "$TESTE"; do [[ -f "$f" ]] || fail "arquivo implantado ausente: $f"; done
for f in "$ENGINE" "$ORQ"; do python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$f" || fail "$f não parseia no python3"; done
for f in "$WRAP" "$TESTE"; do "$BASH32" -n "$f" || fail "$f não parseia sob $BASH32"; done
grep -q 'def puxar' "$ENGINE" && grep -q 'HQ64_PRIORIDADE' "$ENGINE" || fail "o motor implantado não tem o fetch com tentativas nem a prioridade nice"
grep -q 'hq-selftests-mini16.on' "$WRAP" || fail "o wrapper implantado não tem a bandeira do 16"
log "motor, orquestrador, wrapper e selftest implantados: parseiam; o motor tem o fetch com tentativas e a prioridade; o wrapper tem a bandeira ✓"

TMO="$(command -v timeout || command -v gtimeout || true)"
OUTF="$(mktemp "${TMPDIR:-/tmp}/ga-8om9rue-prod.XXXXXX")" || fail "mktemp falhou"
trap 'rm -f "$OUTF"' EXIT
HQ64_SECOES="S9 S11 S12" ${TMO:+"$TMO" 900} "$BASH32" "$TESTE" > "$OUTF" 2>&1; rc=$?
line="$(grep -E '^== [0-9]+ ok, [0-9]+ BAD$' "$OUTF" | tail -1)"
if [[ "$rc" != 0 || -z "$line" ]]; then tail -30 "$OUTF" >&2; fail "seções S9, S11 e S12 do selftest: rc=$rc, linha final [$line]"; fi
okn="${line#== }"; okn="${okn%% ok,*}"; badn="${line##*, }"; badn="${badn%% *}"
[[ "$badn" == 0 && "$okn" -ge 80 ]] || { tail -30 "$OUTF" >&2; fail "seções S9, S11 e S12: '$line' (esperado 0 BAD e pelo menos 80 verificações)"; }
log "seções S9, S11 e S12 do selftest do motor, no macOS de verdade: $line ✓"

if [[ -e "$CITY/.gc/hq-selftests-mini16.on" ]]; then warn "a bandeira do 16 está LIGADA: a rodada das 00:30 vai ao mini 16"; else warn "a bandeira do 16 está DESLIGADA (touch $CITY/.gc/hq-selftests-mini16.on liga): a rodada das 00:30 segue no 64"; fi
if ssh -o BatchMode=yes -o ConnectTimeout=10 "${MINI16_SSH:-athos@mini-16.tail707232.ts.net}" true 2> /dev/null; then log "o 64 alcança o 16 por ssh ✓"; else warn "o 64 NÃO alcançou o 16 por ssh (a rodada noturna diria 16-ssh-falhou)"; fi

log "PASS"
exit 0
