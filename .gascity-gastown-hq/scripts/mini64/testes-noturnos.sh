#!/usr/bin/env bash
# testes-noturnos.sh — o exec da order hetzner-nightly-tests, orquestrada no mini 64 (ga-ke5w2ie.23): a suíte cheia do WA em lotes, sem rede e com teto de memória; o pytest dos lotes roda no mini 16 (ga-c5qhbcz), e a lista de regressões confirmadas que a order hetzner-wa-suite-newfail lê.
#
# ## Contents
#   O que faz · Estado e chave de desligar · Saída
#
# O QUE FAZ: roda o hetzner-nightly-tests.sh SEM alterá-lo (o selftest dele não está no espelho do nó e dá para quebrá-lo sem ver; o script já orquestra no mini, só o lote ia ao nó por ssh). O que era do nó vira AMBIENTE:
#   HZN_RUN = testes-noturnos-run-m16.py (o lote no mini 16; com a chave testes-noturnos-local.on, testes-noturnos-run.py: o lote local no 64, sob o perfil Seatbelt do gate) · HZN_SSH=true (o deploy ao nó vira no-op: o runner usa o plugin do repo) · HETZNER_RSYNC_FILTER vazio e HZN_PII_SCAN nulo (o 64 é a casa do dado, o 16 também é máquina do Athos e pode ler dado (papeis-das-maquinas, regra 1): filtro e scanner guardam só o que sai para o Hetzner; e a
#   rede está barrada: nada a reter, os arquivos que o nó não recebia passam a rodar; mac-only continua FORA, como no nó) · HZN_LANES=1. Na noite COMPLETA chama testes-noturnos-confirma.py (falha NOVA que continua na noite seguinte),
#   mas só com a comparação DESTA noite «ok» e a linha de base avançada nela: o nightly deixa a lista de novas VAZIA também quando a comparação foi indisponível, e vazia aí é «não sei», não «nenhuma nova».
# ONDE: o orquestrador (este script + hetzner-nightly-tests.sh: lotes, orçamento, relatório, comparação, confirmadas) roda SEMPRE no 64; só o pytest de cada lote vai, por padrão, para o mini 16 via testes-noturnos-run-m16.py
#   (rsync da árvore + ssh; a prova GTN-ISO/GTN-CAP vem do runner que rodou lá). A chave testes-noturnos-local.on em $CITY/.gc devolve os lotes ao 64 (testes-noturnos-run.py). Sem fallback automático: 16 fora do ar = lote «não rodou».
# ESTADO: MBP_CITY aponta para a «cidade» $CITY/.gc/mini64-noturnos, então jsonl, relatórios, linha de base (last-complete.*), trava e o scratch do nightly ficam em $CITY/.gc/mini64-noturnos/.gc/ e NÃO misturam com a linha
#   de base da era do nó (outro ambiente: netns Linux). O scratch de cada LOTE nasce em ~/.cache/m64n (curto de propósito; ver testes-noturnos-run.py). As confirmadas: $CITY/.gc/mini64-noturnos/.gc/wa-suite.confirmed
#   (fora de logs/: a limpeza de 14 dias do nightly não o toca).
# DESLIGAR: crie $CITY/.gc/mini64-testes-noturnos.off (qualquer coisa que exista) e a noite sai PULADO sem rodar nada; apague para religar. Ou `skip` da order no city.toml (exige deploy).
# SAÍDA: o exit do nightly (0 COMPLETO/INERTE/PULADO, 1 FALHOU); 3 se o nightly foi bem e as confirmadas NÃO foram atualizadas (WARN com o motivo: não gravou, a comparação da noite não foi «ok» ou a linha de base não avançou nela; a próxima noite recalcula do arquivo antigo, nunca em silêncio).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CITY="${GC_CITY_PATH:-$(cd "$HERE/../.." && pwd)}"
STATE="${T64_STATE_CITY:-$CITY/.gc/mini64-noturnos}"
OFF="$CITY/.gc/mini64-testes-noturnos.off"
say() { printf '%s mini64-noturnos: %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$*"; }
if [ -e "$OFF" ] || [ -L "$OFF" ]; then say "PULADO: $OFF existe (chave de desligar)"; exit 0; fi   # -e segue o elo: um elo solto também é a chave posta (-L)
RUNDIR="$STATE/.gc/run"; LOGDIR="$STATE/.gc/logs/hetzner-nightly"; OUTF="$RUNDIR/ultima-noite.out"
mkdir -p "$RUNDIR" && : > "$RUNDIR/rsync-filter.vazio" && printf 'import sys\nsys.exit(0)\n' > "$RUNDIR/pii-scan.nulo.py" || { say "FALHOU: não preparei $RUNDIR"; exit 1; }
# ONDE o pytest dos lotes roda (ga-c5qhbcz): por padrão no mini 16 (ocioso à noite; o 64 carrega a produção e estourava 11 de 13 lotes). A chave $CITY/.gc/testes-noturnos-local.on (qualquer coisa que exista, inclusive
# elo solto) devolve os lotes ao 64. vazio (sem chave) → 16; chave existe → 64; $CITY/.gc ilegível → o [ -e ] não vê a chave e vale o padrão, 16 (não dá para separar «não existe» de «não consegui ler» num teste de existência;
# o 16 nunca roda errado em silêncio: se ele não responde, o lote sai «não rodou», nunca verde)
LOCALKEY="$CITY/.gc/testes-noturnos-local.on"
if [ -e "$LOCALKEY" ] || [ -L "$LOCALKEY" ]; then NODE=mini64; RUNNER="$HERE/testes-noturnos-run.py"; else NODE=mini16; RUNNER="$HERE/testes-noturnos-run-m16.py"; fi
say "lotes no $NODE (volta ao 64: crie $LOCALKEY)"
export MBP_CITY="$STATE" HZN_RUN="$RUNNER" HZN_SSH=true HZN_NODE_HOST="$NODE" HZN_LANES=1 \
  HETZNER_RSYNC_FILTER="$RUNDIR/rsync-filter.vazio" HZN_PII_SCAN="$RUNDIR/pii-scan.nulo.py"
TONIGHT=$(date +%Y-%m-%d); T0=$(date -u +%Y-%m-%dT%H:%M:%SZ)   # o dia e o instante DESTA noite, lidos antes do nightly (ele usa o mesmo relógio)
bash "$HERE/../hetzner-nightly-tests.sh" > "$OUTF" 2>&1; rc=$?
cat "$OUTF"
nao() { say "WARN: as regressões confirmadas NÃO foram atualizadas: $1"; [ "$rc" -ne 0 ] || rc=3; }
# vazio (nenhuma linha VEREDITO: o nightly nem chegou ao fim) → não confirma nada; só a noite COMPLETA anda
if [ "$(sed -n 's/^.*VEREDITO: //p' "$OUTF" | tail -n 1)" = COMPLETO ]; then
  # a comparação desta noite = o campo compare da última linha do jsonl SE ela for desta rodada (ts >= T0; só a noite COMPLETA grava compare=ok). ok → .new vale (vazio = nenhuma falha nova); indisponivel → o nightly deixa .new VAZIO e mesmo assim pode avançar a linha de base: vazio = «não sei»;
  # falhou/ilegível/sem linha desta rodada/T0 vazio (o date falhou: qualquer ts passaria) → CMPS vazio = também «não sei». Só «ok» passa
  CMPS=$(tail -n 1 "$STATE/.gc/logs/hetzner-nightly.jsonl" 2>/dev/null | jq -r --arg t0 "$T0" 'select($t0 != "" and .ts >= $t0) | .compare // empty' 2>/dev/null)
  # falhou/ilegível (last-complete.meta ausente ou sem "DIA @SHA") → DAY/SHA vazios → recusa abaixo; nunca confirma com dia ou sha inventado
  DAY=""; SHA=""; read -r DAY SHA 2>/dev/null < "$LOGDIR/last-complete.meta"; SHA="${SHA#@}"
  if [ "$CMPS" != ok ]; then nao "comparação desta noite = '${CMPS:-não li}' (só «ok» deixa a lista de novas valer: vazia pode ser «não sei» e as falhas novas de hoje podem já estar na linha de base)"
  elif [ "$DAY" != "$TONIGHT" ] || [ -z "$SHA" ]; then nao "last-complete.meta não é desta noite (dia='${DAY}' sha='${SHA}', noite $TONIGHT): a linha de base não avançou ou a meta não pôde ser lida"
  elif python3 -I "$HERE/testes-noturnos-confirma.py" "$STATE/.gc/wa-suite.confirmed" --day "$DAY" --sha "$SHA" --cur "$LOGDIR/$DAY.failed" --new "$LOGDIR/$DAY.new"; then :
  else nao "o confirma recusou (dia='${DAY}' sha='${SHA}')"; fi
fi
exit "$rc"
