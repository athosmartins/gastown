#!/usr/bin/env bash
# testes-noturnos.sh — o exec da order hetzner-nightly-tests no mini 64 (ga-ke5w2ie.23): a suíte cheia do WA em lotes, sem rede e com teto de memória, só no 64, e a lista de regressões confirmadas que a order hetzner-wa-suite-newfail lê.
#
# ## Contents
#   O que faz · Estado e chave de desligar · Saída
#
# O QUE FAZ: roda o hetzner-nightly-tests.sh SEM alterá-lo (o selftest dele não está no espelho do nó e dá para quebrá-lo sem ver; o script já orquestra no mini, só o lote ia ao nó por ssh). O que era do nó vira AMBIENTE:
#   HZN_RUN = testes-noturnos-run.py (o lote local, sob o perfil Seatbelt do gate) · HZN_SSH=true (o deploy ao nó vira no-op: o runner usa o plugin do repo) · HETZNER_RSYNC_FILTER vazio e HZN_PII_SCAN nulo (o 64 é a casa do dado e a
#   rede está barrada: nada a reter, os arquivos que o nó não recebia passam a rodar; mac-only continua FORA, como no nó) · HZN_LANES=1. Na noite COMPLETA chama testes-noturnos-confirma.py (falha NOVA que continua na noite seguinte).
# ESTADO: MBP_CITY aponta para a «cidade» $CITY/.gc/mini64-noturnos, então jsonl, relatórios, linha de base (last-complete.*), trava e o scratch do nightly ficam em $CITY/.gc/mini64-noturnos/.gc/ e NÃO misturam com a linha
#   de base da era do nó (outro ambiente: netns Linux). O scratch de cada LOTE nasce em ~/.cache/m64n (curto de propósito; ver testes-noturnos-run.py). As confirmadas: $CITY/.gc/mini64-noturnos/.gc/wa-suite.confirmed
#   (fora de logs/: a limpeza de 14 dias do nightly não o toca).
# DESLIGAR: crie $CITY/.gc/mini64-testes-noturnos.off (qualquer coisa que exista) e a noite sai PULADO sem rodar nada; apague para religar. Ou `skip` da order no city.toml (exige deploy).
# SAÍDA: o exit do nightly (0 COMPLETO/INERTE/PULADO, 1 FALHOU); 3 se o nightly foi bem e as confirmadas NÃO foram gravadas (a próxima noite recalcula do arquivo antigo, nunca em silêncio).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CITY="${GC_CITY_PATH:-$(cd "$HERE/../.." && pwd)}"
STATE="${T64_STATE_CITY:-$CITY/.gc/mini64-noturnos}"
OFF="$CITY/.gc/mini64-testes-noturnos.off"
say() { printf '%s mini64-noturnos: %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$*"; }
if [ -e "$OFF" ]; then say "PULADO: $OFF existe (chave de desligar)"; exit 0; fi
RUNDIR="$STATE/.gc/run"; LOGDIR="$STATE/.gc/logs/hetzner-nightly"; OUTF="$RUNDIR/ultima-noite.out"
mkdir -p "$RUNDIR" && : > "$RUNDIR/rsync-filter.vazio" && printf 'import sys\nsys.exit(0)\n' > "$RUNDIR/pii-scan.nulo.py" || { say "FALHOU: não preparei $RUNDIR"; exit 1; }
export MBP_CITY="$STATE" HZN_RUN="$HERE/testes-noturnos-run.py" HZN_SSH=true HZN_NODE_HOST=mini64 HZN_LANES=1 \
  HETZNER_RSYNC_FILTER="$RUNDIR/rsync-filter.vazio" HZN_PII_SCAN="$RUNDIR/pii-scan.nulo.py"
bash "$HERE/../hetzner-nightly-tests.sh" > "$OUTF" 2>&1; rc=$?
cat "$OUTF"
# vazio (nenhuma linha VEREDITO: o nightly nem chegou ao fim) → não confirma nada; só a noite COMPLETA anda
if [ "$(sed -n 's/^.*VEREDITO: //p' "$OUTF" | tail -n 1)" = COMPLETO ]; then
  # falhou/ilegível (last-complete.meta ausente ou sem "DIA @SHA") → DAY/SHA vazios → recusa abaixo; nunca confirma com dia ou sha inventado
  DAY=""; SHA=""; read -r DAY SHA 2>/dev/null < "$LOGDIR/last-complete.meta"; SHA="${SHA#@}"
  if [ -n "$DAY" ] && [ -n "$SHA" ] && python3 -I "$HERE/testes-noturnos-confirma.py" "$STATE/.gc/wa-suite.confirmed" --day "$DAY" --sha "$SHA" --cur "$LOGDIR/$DAY.failed" --new "$LOGDIR/$DAY.new"; then :
  else say "WARN: as regressões confirmadas NÃO foram atualizadas (dia='${DAY}' sha='${SHA}')"; [ "$rc" -ne 0 ] || rc=3; fi
fi
exit "$rc"
