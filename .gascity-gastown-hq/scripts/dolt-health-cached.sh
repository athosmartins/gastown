#!/bin/bash
# dolt-health-cached.sh — ga-2pqvaep: UM `gc dolt health --json` por minuto para a cidade inteira, lido por todos.
#
# Contents
#   Por quê · Contrato · Estados
#
# POR QUÊ (medido 09/12 22:4x): ~20 `gc dolt health` por minuto (gate a cada rodada de admissão, Pilot e refino a cada varredura,
#   vigias). Cada um testa os 8 bancos com uma GRAVAÇÃO (REPLACE INTO <db>.__gc_read_only_probe) e leva ~25 s no mini 64; quem
#   chama corta em 12-15 s (`timeout`), e o Dolt fica executando a gravação abandonada ("client connection went away": 377-652/h).
#   O próprio teste de saúde era uma das cargas que ele mede.
# CONTRATO: imprime o JSON do último `gc dolt health --json` e sai 0, ou não imprime nada e sai 1 ("não sei"). NUNCA espera o teste:
#   resultado com menos de DOLT_HEALTH_CACHE_FRESH_S (60) → devolve; mais velho → dispara UMA atualização em segundo plano (trava por
#   mkdir; prazo DOLT_HEALTH_CACHE_PROBE_S, 90, folgado para não abandonar) e devolve o antigo se tiver menos de
#   DOLT_HEALTH_CACHE_MAX_S (600). Mais velho que isso, ausente ou ilegível → sai 1 sem imprimir: quem chama já trata falha como "não sei".
# ESTADOS: fresco = devolve · velho-utilizável = devolve + atualiza · velho-demais/ausente/ilegível = 1 + atualiza · atualização
#   que falha = o arquivo NÃO é trocado (o JSON antigo segue valendo até MAX_S; nunca vira "saudável" por falta de leitura).
set -u
CITY="${GC_CITY:-${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}}"
DIR="${DOLT_HEALTH_CACHE_DIR:-$CITY/.gc/runtime/dolt-health-cache}"
FRESH="${DOLT_HEALTH_CACHE_FRESH_S:-60}"; MAX="${DOLT_HEALTH_CACHE_MAX_S:-600}"; PROBE="${DOLT_HEALTH_CACHE_PROBE_S:-90}"
GC_BIN="${DOLT_HEALTH_CACHE_GC:-gc}"
F="$DIR/health.json"; LOCK="$DIR/refresh.lock.d"
mkdir -p "$DIR" 2>/dev/null || exit 1
now=$(date +%s)
age=""
if [ -s "$F" ]; then
  mt=$(stat -f %m "$F" 2>/dev/null || stat -c %Y "$F" 2>/dev/null)
  case "$mt" in ''|*[!0-9]*) age="" ;; *) age=$((now - mt)) ;; esac
fi

refresh() {  # uma atualização por vez; trava velha (> PROBE+30 s) é de um processo morto
  if ! mkdir "$LOCK" 2>/dev/null; then
    lm=$(stat -f %m "$LOCK" 2>/dev/null || stat -c %Y "$LOCK" 2>/dev/null)
    case "$lm" in ''|*[!0-9]*) return ;; esac
    [ $((now - lm)) -gt $((PROBE + 30)) ] || return
    rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || return
  fi
  (
    tmp="$DIR/health.json.tmp.$$"
    if (cd "$CITY" && GC_CITY="$CITY" timeout "$PROBE" "$GC_BIN" dolt health --json) > "$tmp" 2>/dev/null \
       && jq -e 'type == "object"' "$tmp" >/dev/null 2>&1; then
      mv -f "$tmp" "$F"
    else
      rm -f "$tmp"
    fi
    rmdir "$LOCK" 2>/dev/null
  ) </dev/null >/dev/null 2>&1 &
}

if [ -n "$age" ] && [ "$age" -lt "$FRESH" ] && jq -e 'type == "object"' "$F" >/dev/null 2>&1; then
  cat "$F"; exit 0
fi
refresh
if [ -n "$age" ] && [ "$age" -lt "$MAX" ] && jq -e 'type == "object"' "$F" >/dev/null 2>&1; then
  cat "$F"; exit 0
fi
exit 1
