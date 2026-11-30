#!/bin/bash
# delta-corte.sh — a cópia do delta na noite do corte (ga-ke5w2ie.6; passo 4 de docs/runbooks/mini64/06-corte.md). Roda no mini NOVO e PUXA do antigo por ssh.
#
# Contents
#   Uso · Recusas · O que copia · Saída
#
# USO: delta-corte.sh --origem <usuario@host-do-antigo> --pid-dolt <PID anotado do Dolt do antigo> [--aplicar]
#   Sem --aplicar (o padrão) é ENSAIO: as recusas valem igual e o rsync só roda com -n (diz quanto copiaria). --aplicar copia e confere.
# RECUSA (rc 1, nada copiado) quando uma leitura não responde ou não diz o esperado: "não respondeu" NUNCA vale "parado" nem "ok".
#   ssh sem `gui-ok` no antigo · o antigo responde com o MESMO hostname daqui (nomes trocados) · o Dolt do antigo não provado parado nas três leituras
#   de 06 §4 (launchctl list rc 113 «Could not find service», kill -0 <PID> «No such process», pgrep sem linhas e rc 1), duas vezes, com DELTA_ESPERA_S
#   (30) entre elas · o Dolt DESTE mini carregado no launchd ou com processo de pé.
# COPIA ~/gt ~/shared ~/.gastown (DELTA_PASTAS) com rsync -a SEM --delete: nunca apaga nada no destino, dentro ou fora de .dolt/. Exclui as pastas de
#   LaunchAgents (desfariam a espera), ~/.mini64-espera, ~/.servidor-aposentado (no novo todo backup recusaria) e as cópias do crontab.
# SAÍDA: 0 ensaio limpo ou cópia conferida · 1 recusado (nada copiado) · 2 uso errado · 3 rsync falhou, conferência do Dolt não fechou ou não respondeu.
set -uo pipefail

SSH="${DELTA_SSH:-ssh}"; RSYNC="${DELTA_RSYNC:-rsync}"; LAUNCHCTL="${DELTA_LAUNCHCTL:-launchctl}"; PGREP="${DELTA_PGREP:-pgrep}"
ESPERA_S="${DELTA_ESPERA_S:-30}"; PASTAS="${DELTA_PASTAS:-gt shared .gastown}"; LABEL=com.gastown.dolt-server
DOLT_DIR="gt/.gascity-gastown-hq/.beads/dolt"; SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=15"
EXCLUI="--exclude=Library/LaunchAgents/ --exclude=Library/LaunchAgents.mini64-espera/ --exclude=.mini64-espera --exclude=.servidor-aposentado --exclude=.mini64-crontab.salvo --exclude=.mini64-crontab.antigo"

uso() { echo "uso: delta-corte.sh --origem <usuario@host> --pid-dolt <PID> [--aplicar]" >&2; exit 2; }
recusar() { echo "delta-corte: RECUSADO (nada copiado): $*" >&2; exit 1; }
snip() { printf '%s' "$1" | tr '\n' ' ' | cut -c1-160; }
ORIGEM=""; PID=""; APLICAR=0
while [ $# -gt 0 ]; do
  case "$1" in
    (--origem) [ $# -ge 2 ] || uso; ORIGEM="$2"; shift ;;
    (--pid-dolt) [ $# -ge 2 ] || uso; PID="$2"; shift ;;
    (--aplicar) APLICAR=1 ;;
    (*) uso ;;
  esac
  shift
done
[ -n "$ORIGEM" ] && [ -n "$PID" ] || uso
case "$PID" in (*[!0-9]*|0*) echo "delta-corte: --pid-dolt '$PID' não é um PID (o anotado na bead; vazio = não sei = não copiar)" >&2; exit 2 ;; esac
case "$ORIGEM" in (-*|*[!A-Za-z0-9@._-]*) echo "delta-corte: --origem '$ORIGEM' inválida" >&2; exit 2 ;; esac
case "$ESPERA_S" in (''|*[!0-9]*) echo "delta-corte: DELTA_ESPERA_S '$ESPERA_S' não é um número" >&2; exit 2 ;; esac
case "${HOME:-}" in (""|"/") echo "delta-corte: HOME ausente ou '/'" >&2; exit 2 ;; esac
[ -n "$PASTAS" ] || { echo "delta-corte: DELTA_PASTAS vazio" >&2; exit 2; }
for p in $PASTAS; do case "$p" in (.|..|/*|*..*|Library|Library/*|*[!A-Za-z0-9._/-]*) echo "delta-corte: pasta '$p' recusada (relativa ao HOME, fora de Library)" >&2; exit 2 ;; esac; done

# remoto <comando>: roda no antigo; OUT = saída (stdout+stderr), RC = rc do ssh (255 = o ssh falhou)
remoto() { OUT="$("$SSH" $SSH_OPTS "$ORIGEM" "$1" 2>&1)"; RC=$?; }

# dolt_antigo_parado: rc 0 só se as TRÊS leituras responderam "parado"; senão imprime a que não provou
dolt_antigo_parado() {
  # vazio (ssh sem saída) → não sei = não parado; falhou (ssh rc≠0, outro rc do launchctl, outra mensagem) → não parado
  remoto "launchctl list $LABEL; echo rc=\$?"
  case "$RC:$OUT" in (0:*"Could not find service"*"rc=113") ;; (*) echo "launchctl list $LABEL não provou descarregado (ssh rc $RC: $(snip "$OUT"))"; return 1 ;; esac
  # vazio → não sei; falhou: rc 0 (vivo) ou outra mensagem (ex.: «Operation not permitted» = vivo de outro dono) → não parado
  remoto "kill -0 $PID; echo rc=\$?"
  case "$RC:$(printf '%s' "$OUT" | tr 'A-Z' 'a-z')" in (0:*"no such process"*"rc=1") ;; (*) echo "kill -0 $PID não provou morto (ssh rc $RC: $(snip "$OUT"))"; return 1 ;; esac
  # o [d] impede o pgrep de achar o próprio shell do ssh (a linha de comando dele contém o padrão). vazio (só rc=1) → parado; rc 0 ou ≥2 → não parado
  remoto "pgrep -fl '[d]olt sql-server'; echo rc=\$?"
  [ "$RC" -eq 0 ] && [ "$OUT" = "rc=1" ] || { echo "pgrep achou Dolt de pé ou não respondeu (ssh rc $RC: $(snip "$OUT"))"; return 1; }
}

# 1. o Dolt DESTE mini: o delta escreve nos arquivos dele. vazio/falhou → recusa; só rc 113 + «Could not find service» e pgrep rc 1 sem linhas valem
out="$("$LAUNCHCTL" list "$LABEL" 2>&1)"; rc=$?
case "$rc:$out" in (113:*"Could not find service"*) ;; (*) recusar "o Dolt deste mini não está provado descarregado (launchctl list $LABEL rc $rc: $(snip "$out"))" ;; esac
out="$("$PGREP" -fl '[d]olt sql-server' 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && [ -z "$out" ] || recusar "Dolt de pé neste mini, ou o pgrep não respondeu (rc $rc: $(snip "$out"))"

# 2. o antigo responde pelo domínio gráfico e é OUTRA máquina. vazio/falhou → recusa
remoto 'launchctl print gui/$(id -u) >/dev/null 2>&1 && echo gui-ok || echo SEM-GUI'
[ "$RC" -eq 0 ] && [ "$OUT" = gui-ok ] || recusar "o antigo ($ORIGEM) não disse gui-ok pelo ssh (rc $RC: $(snip "$OUT")); sem o domínio gráfico o launchctl pode dizer «não carregado» de um job carregado"
remoto 'hostname -s'; REMOTO_HOST="$OUT"
LOCAL_HOST="$(hostname -s 2>/dev/null)" || LOCAL_HOST=""
[ "$RC" -eq 0 ] && [ -n "$REMOTO_HOST" ] && [ -n "$LOCAL_HOST" ] || recusar "não consegui ler os dois hostnames (ssh rc $RC: $(snip "$REMOTO_HOST"); local: '$LOCAL_HOST')"
[ "$REMOTO_HOST" != "$LOCAL_HOST" ] || recusar "a origem responde como esta máquina ($LOCAL_HOST): nomes trocados? seria copiar de si mesmo"

# 3. o Dolt do antigo parado, duas leituras com intervalo (um Dolt subindo de novo aparece entre uma e outra)
motivo="$(dolt_antigo_parado)" || recusar "Dolt do antigo, 1ª leitura: $motivo"
sleep "$ESPERA_S"
motivo="$(dolt_antigo_parado)" || recusar "Dolt do antigo, 2ª leitura ($ESPERA_S s depois): $motivo"
echo "delta-corte: Dolt do antigo PARADO nas três leituras, duas vezes; Dolt deste mini descarregado; origem $ORIGEM ($REMOTO_HOST) → $LOCAL_HOST"

# rs <pasta> [-n]: rsync de ORIGEM:<pasta>/ para $HOME/<pasta>/; OUT = as linhas itemizadas, RC = rc do rsync (qualquer ≠ 0 é falha, inclusive o 24)
rs() { local p="$1"; shift; OUT="$("$RSYNC" -a --itemize-changes $EXCLUI -e "$SSH $SSH_OPTS" "$@" "$ORIGEM:$p/" "$HOME/$p/" 2>&1)"; RC=$?; }
falhas=0
if [ "$APLICAR" -eq 0 ]; then
  echo "delta-corte: ENSAIO (rsync -n, nada é escrito). Para copiar: --aplicar"
  for p in $PASTAS; do
    rs "$p" -n
    if [ "$RC" -eq 0 ]; then echo "  ~/$p: $(printf '%s\n' "$OUT" | awk 'NF {n++} END {print n + 0}') itens copiaria"; else echo "  FALHA ~/$p: rsync -n rc $RC: $(snip "$OUT")"; falhas=$((falhas + 1)); fi
  done
  [ "$falhas" -eq 0 ] || { echo "delta-corte: rc 3 - $falhas pasta(s) sem resposta do rsync: não sei o que o delta copiaria"; exit 3; }
  exit 0
fi

LOG="${DELTA_LOG:-${TMPDIR:-/tmp}/mini64-delta.$$.log}"
echo "delta-corte: APLICANDO (rsync -a sem --delete); lista do que foi copiado em $LOG"
for p in $PASTAS; do
  rs "$p"; printf '== ~/%s rc %s\n%s\n' "$p" "$RC" "$OUT" >> "$LOG" 2>/dev/null
  if [ "$RC" -eq 0 ]; then echo "  ~/$p: $(printf '%s\n' "$OUT" | awk 'NF {n++} END {print n + 0}') itens copiados"; else echo "  FALHA ~/$p: rsync rc $RC: $(snip "$OUT")"; falhas=$((falhas + 1)); fi
done

# 4. conferência: o Dolt seguiu parado durante a cópia, e um 2º rsync -n do banco não tem NADA a copiar. vazio/falhou → FALHA (rc 3), nunca "conferido"
motivo="$(dolt_antigo_parado)" || { echo "  FALHA: o Dolt do antigo não está provado parado DEPOIS da cópia: $motivo"; falhas=$((falhas + 1)); }
rs "$DOLT_DIR" -n
if [ "$RC" -ne 0 ]; then echo "  FALHA conferência ~/$DOLT_DIR: rsync -n rc $RC: $(snip "$OUT")"; falhas=$((falhas + 1))
elif [ -n "$(printf '%s' "$OUT" | tr -d '[:space:]')" ]; then echo "  FALHA conferência ~/$DOLT_DIR: ainda difere: $(snip "$OUT")"; falhas=$((falhas + 1))
else echo "  conferido ~/$DOLT_DIR: nada a copiar"; fi
# contagem de arquivos nos dois lados: o destino pode ter A MAIS (sem --delete), nunca a menos. vazio/não-número → FALHA
remoto "cd $DOLT_DIR && set -o pipefail && find . -type f | wc -l"; n_ant="$(printf '%s' "$OUT" | tr -d ' ')"; rc_ant=$RC
n_nov="$(cd "$HOME/$DOLT_DIR" && find . -type f | wc -l)" || n_nov=""; n_nov="$(printf '%s' "$n_nov" | tr -d ' ')"
case "$rc_ant:$n_ant:$n_nov" in
  (0:*[!0-9]*:*|0::*|*:*:*[!0-9]*|*:*:) echo "  FALHA contagem: não li as duas (antigo rc $rc_ant '$(snip "$n_ant")', novo '$n_nov')"; falhas=$((falhas + 1)) ;;
  (0:*) if [ "$n_nov" -ge "$n_ant" ]; then echo "  contagem ~/$DOLT_DIR: antigo $n_ant, novo $n_nov arquivos ($((n_nov - n_ant)) a mais no novo: o que a cópia do dia trouxe e o antigo já não tem)"
        else echo "  FALHA contagem: o novo tem MENOS arquivos ($n_nov) que o antigo ($n_ant)"; falhas=$((falhas + 1)); fi ;;
  (*) echo "  FALHA contagem: ssh rc $rc_ant: $(snip "$n_ant")"; falhas=$((falhas + 1)) ;;
esac
[ "$falhas" -eq 0 ] || { echo "delta-corte: rc 3 - $falhas falha(s) acima: o delta NÃO está conferido; não carregar a camada 0"; exit 3; }
echo "delta-corte: rc 0 - delta copiado e conferido"
