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

# instância única: se outra execução segura o lock, sai sem fazer nada (e diz isso no máx. 1x a cada 5 min)
LOCK="$STATE_DIR/lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  # lock velho (> 10 min) de uma execução que morreu: retoma
  # vazio → lock recente: sai sem trabalhar; falhou → igual (inerte: nunca rouba lock que não deu para medir)
  if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then
    rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0
  else
    NOTE="$STATE_DIR/lock-noted"
    # vazio/falhou → sem nota recente: registra (é só uma linha de log)
    if [ -z "$(find "$NOTE" -maxdepth 0 -mmin -5 2>/dev/null)" ]; then
      log "lock ativo: outra execucao em andamento (ou morta ha < 10 min); esta saiu sem ler"
      : > "$NOTE" 2>/dev/null
    fi
    exit 0
  fi
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

# grava estado de forma atômica (tmp + mv): uma queda de energia não deixa arquivo pela metade
put() { printf '%s' "$2" > "$1.tmp" && mv -f "$1.tmp" "$1"; }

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
    # vazio (arquivo sem conteúdo, ex. gravação interrompida) → trata como "inicio", sem MUDOU falso;
    # falhou (ilegível) → nao-sei, não compara nem sobrescreve (e segue para os relatórios)
    if ! PREV=$(cat "$PREV_F" 2>/dev/null); then
      log "monitores: nao-sei (estado anterior ilegivel; agora: $CUR)"
    elif [ -z "$PREV" ]; then
      log "monitores: inicio ($CUR; estado anterior vazio)"
      put "$PREV_F" "$CUR" || log "monitores: nao consegui gravar o estado"
    else
      if [ "$PREV" != "$CUR" ]; then
        if [ "$CUR" = "nenhum" ]; then log "monitores: PERDEU (antes: $PREV)"
        elif [ "$PREV" = "nenhum" ]; then log "monitores: VOLTOU ($CUR)"
        else log "monitores: MUDOU ($PREV -> $CUR)"; fi
      fi
      put "$PREV_F" "$CUR" || log "monitores: nao consegui gravar o estado"
    fi
  else
    log "monitores: inicio ($CUR)"
    put "$PREV_F" "$CUR" || log "monitores: nao consegui gravar o estado"
  fi
fi

# --- travamento do WindowServer / panic ---
# Cada pasta tem 3 estados: ausente (= vazia), lida, ou não-sei (existe e não deu para listar).
# Qualquer não-sei: registra, NÃO semeia, NÃO alarma e NÃO mexe na lista vista nesta execução.
SEEN_F="$STATE_DIR/seen-reports"
PAT='WindowServer.*\.(spin|ips)$|^panic-full-.*\.panic$'
LIST=""; UNK=""
for d in "$DIAG" "$DIAG/Retired"; do
  if [ ! -e "$d" ]; then
    [ "$d" = "$DIAG" ] && UNK="$UNK $d(ausente)"   # a pasta principal ausente é anormal: não-sei
    continue
  fi
  # vazio → pasta sem arquivos; falhou → não-sei
  if ! L=$(ls -1 "$d" 2>/dev/null); then UNK="$UNK $d"; continue; fi
  LIST="$LIST
$(printf '%s\n' "$L" | grep -E "$PAT")"
done
if [ -n "$UNK" ]; then
  log "relatorios: nao-sei (nao consegui listar:$UNK)"
elif [ -e "$SEEN_F" ] && [ ! -r "$SEEN_F" -o ! -w "$SEEN_F" ]; then
  log "relatorios: nao-sei (lista de vistos ilegivel)"
else
  FIRST=0; [ -f "$SEEN_F" ] || FIRST=1
  SEEN=""; [ "$FIRST" = 1 ] || SEEN=$(cat "$SEEN_F" 2>/dev/null) || { log "relatorios: nao-sei (lista de vistos ilegivel)"; exit 0; }
  N=0; NEW=""
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '%s\n' "$SEEN" | grep -qxF -- "$f" && continue
    N=$((N+1)); NEW="$NEW$f
"
    SEEN="$SEEN
$f"
    # 1ª execução: só guarda o que já existia (não é trava nova)
    [ "$FIRST" = 1 ] || log "TRAVA: relatorio novo $f"
  done <<EOF_LIST
$LIST
EOF_LIST
  if [ "$FIRST" = 1 ] || [ "$N" -gt 0 ]; then
    put "$SEEN_F" "$(printf '%s\n' "$SEEN" | grep -v '^$')
" || log "relatorios: nao consegui gravar a lista de vistos"
  fi
  [ "$FIRST" = 1 ] && log "relatorios: inicio ($N ja existentes)"
fi
exit 0
