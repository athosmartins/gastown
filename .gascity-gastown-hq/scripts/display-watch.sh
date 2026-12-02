#!/bin/bash
# display-watch.sh — ga-8esv8zx.1: registra, com hora, quando o mini 64 perde/ganha monitor
# e quando o WindowServer trava (relatório *WindowServer*.spin/.ips ou panic de watchdog).
# Só detecta: não corrige nada. Serve para cruzar a próxima trava de tela com as trocas do KVM.
#
# Uma execução: lê os monitores (ioreg, ~0,3 s), compara com a leitura anterior e lista
# relatórios novos em DIAG_DIR. Três estados por leitura: tem / não tem / não sei.
# Uma leitura que falha grava "nao-sei" e NÃO atualiza o estado guardado (a próxima compara
# com a última leitura boa, então uma falha nunca vira "perdeu o monitor").
#
# Variáveis (para o selftest): DISPLAY_WATCH_STATE_DIR, DISPLAY_WATCH_LOG, DIAG_DIR,
# IOREG_CMD (comando que imprime a saída do ioreg), DISPLAY_WATCH_NOW.
set -u

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
STATE_DIR="${DISPLAY_WATCH_STATE_DIR:-$CITY/.gc/display-watch}"
LOG="${DISPLAY_WATCH_LOG:-$CITY/.gc/logs/display-watch.log}"
DIAG="${DIAG_DIR:-/Library/Logs/DiagnosticReports}"
IOREG_CMD="${IOREG_CMD:-ioreg -lw0 -r -c IOMobileFramebuffer}"
NOW="${DISPLAY_WATCH_NOW:-$(date '+%Y-%m-%d %H:%M:%S')}"

mkdir -p "$STATE_DIR" "$(dirname "$LOG")" || exit 1
log() { printf '[%s] %s\n' "$NOW" "$*" >> "$LOG"; }

# instância única: se outra execução segura o lock, sai sem fazer nada
LOCK="$STATE_DIR/lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  # lock velho (> 10 min) de uma execução que morreu: retoma
  # vazio → lock recente: sai sem trabalhar; falhou → igual (inerte: nunca rouba lock que não deu para medir)
  if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then
    rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0
  else
    exit 0
  fi
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

# --- monitores ---
# vazio → "nenhum" (o ioreg respondeu e não há monitor: é o estado "perdeu"); falhou → nao-sei, estado guardado intacto
OUT=$(eval "$IOREG_CMD" 2>/dev/null); RC=$?
if [ "$RC" -ne 0 ]; then
  log "monitores: nao-sei (ioreg saiu $RC)"
else
  CUR=$(printf '%s' "$OUT" | grep -oE '"ProductName"="[^"]+"' | sed 's/"ProductName"="//; s/"$//' | sort | paste -sd',' -)
  [ -n "$CUR" ] || CUR="nenhum"
  PREV_F="$STATE_DIR/displays"
  if [ -f "$PREV_F" ]; then
    # vazio → arquivo existe sem conteúdo: compara com ""; falhou (ilegível) → nao-sei, não compara nem sobrescreve
    if ! PREV=$(cat "$PREV_F" 2>/dev/null); then
      log "monitores: nao-sei (estado anterior ilegivel; agora: $CUR)"
      exit 0
    fi
    if [ "$PREV" != "$CUR" ]; then
      if [ "$CUR" = "nenhum" ]; then log "monitores: PERDEU (antes: $PREV)"
      elif [ "$PREV" = "nenhum" ]; then log "monitores: VOLTOU ($CUR)"
      else log "monitores: MUDOU ($PREV -> $CUR)"; fi
    fi
  else
    log "monitores: inicio ($CUR)"
  fi
  printf '%s' "$CUR" > "$PREV_F"
fi

# --- travamento do WindowServer / panic ---
# vazio → nada novo; falhou (pasta ilegível) → nao-sei, a lista vista fica intacta
SEEN_F="$STATE_DIR/seen-reports"
if [ ! -d "$DIAG" ] || [ ! -r "$DIAG" ]; then
  # falhou: não cria nem mexe na lista vista (senão a 1ª leitura boa acharia "tudo novo")
  log "relatorios: nao-sei ($DIAG ilegivel)"
else
  FIRST=0; [ -f "$SEEN_F" ] || { FIRST=1; : > "$SEEN_F"; }
  # vazio → nenhum relatório; falhou só na Retired (ausente) → o ls ainda lista a pasta principal
  LIST=$(ls -1 "$DIAG" "$DIAG/Retired" 2>/dev/null | grep -E 'WindowServer.*\.(spin|ips)$|^panic-full-.*\.panic$')
  N=0
  for f in $LIST; do
    if ! grep -qxF "$f" "$SEEN_F"; then
      printf '%s\n' "$f" >> "$SEEN_F"
      # 1ª execução: só guarda o que já existia (não é trava nova)
      [ "$FIRST" = 1 ] && { N=$((N+1)); continue; }
      log "TRAVA: relatorio novo $f"
    fi
  done
  [ "$FIRST" = 1 ] && log "relatorios: inicio ($N ja existentes)"
fi
exit 0
