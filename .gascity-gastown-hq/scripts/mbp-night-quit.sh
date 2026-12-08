#!/usr/bin/env bash
# mbp-night-quit.sh — à noite, com o MBP livre, fecha (quit NORMAL) os apps abertos do Athos para liberar memória à produção (ga-niwhqu6).
#
# Contents
#   Por quê · Regras · O que NUNCA faz · Veredito e log · Ensaio · Ambiente
#
# POR QUÊ (Athos 07/12 ~17:10, verbatim, na ga-niwhqu6): «depois das 10 horas da noite, você tem autonomia para fechar tudo que tiver aberto no
#   MacBook Pro para maximizar o espaço livre pro setup produzir». Teste vivo de 07/12 16:41: o MBP livre recusou por RAM (2921 MB < 3072) com
#   Zen, Claude, WhatsApp e Raycast abertos (ga-o01cub8). Este job roda NO MINI (order cron, packs/town-deltas/orders/mbp-night-quit.toml) e
#   manda o corpo mbp-night-quit-remote.sh ao MBP por `ssh bash -s`, com mbp-presence.sh colado antes (o molde do preflight do mbp-run.sh).
#
# REGRAS (as 5 do Athos + as escolhas de quem construiu, a ga-niwhqu6 lista as razões)
#   1  só entre MBP_NQ_FROM_H (22) e MBP_NQ_TO_H (7) locais, só com .gc/mbp-offload.on (o MBP não é usado sem ela: nada a liberar), sem a pausa do
#      Athos (.gc/mbp-offload.pause aqui, ~/gt-remote/PAUSE lá) e com presença LIVRE (bloqueada, ou ociosa >= MBP_AWAY_IDLE_S = 600 s).
#      Desligar sem deploy: criar .gc/mbp-night-quit.off. Limites ilegíveis voltam ao padrão (nunca alargam a janela).
#   2  quit NORMAL por osascript; app que pede para salvar fica aberto e não é reperguntado na mesma noite.
#   3  nunca fecha: Tailscale, terminais, o Chrome de automação (o MESMO Google Chrome.app do pessoal, achado pela linha de comando: o app
#      INTEIRO fica), nem agente de barra de menu (LSUIElement). Mais nomes/ids em .gc/mbp-night-quit.keep (um por linha, # comenta; linha fora
#      de [A-Za-z0-9 ._+()-] recusa a lista INTEIRA e nada é tocado).
#   4  .gc/logs/mbp-night-quit.jsonl: o que fechou, recusou e manteve (com o porquê), avail_mb antes/depois (mbp-run.sh --check: o número do Pilot;
#      o «depois» só é lido se algo fechou OU recusou (um quit enviado pode ter liberado memória mesmo sem sair a tempo), senão é null).
#   5  o corpo remoto reavalia a presença antes de CADA app e para antes do PRÓXIMO se o Athos voltou (ou pausou); o app em curso termina em até
#      MBP_NQ_APP_TIMEOUT_S + MBP_NQ_WAIT_S. Prazo total MBP_NQ_TOTAL_S.
#
# O QUE NUNCA FAZ: kill/força, pkill, tocar em app que não conseguiu classificar (ps, Info.plist, lista de manter ilegíveis = fica aberto).
#
# VEREDITO (última linha do stdout, e `verdict` no jsonl): OK rodou até o fim ou parou por regra (campo `stop`) · PULADO nada tentado, por motivo
#   conhecido (fora da janela não grava jsonl; `inalcancavel` = o mbp-run.sh --check não trouxe preflight e saiu 98: o MBP dormindo, sem ruído) ·
#   FALHOU não deu para SABER (exit 1).
#
# ENSAIO: `mbp-night-quit.sh --dry-run` lista o que fecharia e testa a permissão de Automação do macOS (1ª vez por app o macOS pode pedir
#   consentimento) com um evento inofensivo, sem fechar nada; vale a qualquer hora e ignora janela, chaves e presença.
#
# AMBIENTE (selftest e rodada manual): MBP_CITY, MBP_HOST, MBP_NQ_{RUN,SSH,REMOTE,PRESENCE_LIB,NOW,TZOFF,FROM_H,TO_H,SETTLE_S,ROOTS,APP_TIMEOUT_S,WAIT_S,TOTAL_S}.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
CITY=${MBP_CITY:-${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}}
PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"   # no FIM: o dublê do selftest na frente vence, e o jq mora aqui quando o PATH do order é curto
RUN=${MBP_NQ_RUN:-$HERE/mbp-run.sh}; REMOTE=${MBP_NQ_REMOTE:-$HERE/mbp-night-quit-remote.sh}; PRES_LIB=${MBP_NQ_PRESENCE_LIB:-$HERE/mbp-presence.sh}
SSH_BIN=${MBP_NQ_SSH:-ssh}; SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=4"
# shellcheck source=mbp-host.sh
. "$HERE/mbp-host.sh"
GC="$CITY/.gc"; STATE="$GC/mbp-night-quit"; LOCK="$GC/mbp-night-quit.lock"; LOG="$GC/logs/mbp-night-quit.jsonl"
OFFLOAD_ON="$GC/mbp-offload.on"; PAUSEFILE="$GC/mbp-offload.pause"; OFFFILE="$GC/mbp-night-quit.off"; KEEPFILE="$GC/mbp-night-quit.keep"
num_or() { case "$1" in ''|*[!0-9]*) echo "$2" ;; *) echo "$1" ;; esac; }
jnum() { case "$1" in ''|*[!0-9]*) echo null ;; *) echo "$1" ;; esac; }
FROM_H=$((10#$(num_or "${MBP_NQ_FROM_H:-}" 22))); TO_H=$((10#$(num_or "${MBP_NQ_TO_H:-}" 7)))
[ "$FROM_H" -le 23 ] || FROM_H=22; [ "$TO_H" -le 23 ] || TO_H=7
AWAY_S=$(num_or "${MBP_AWAY_IDLE_S:-}" 600); [ "$AWAY_S" -ge 1 ] || AWAY_S=600
SETTLE_S=$(num_or "${MBP_NQ_SETTLE_S:-}" 15)
T0=$(date +%s); DRY=0; NIGHT=0; PRES=""; PWHY=""; AVAIL_B=""; AVAIL_A=""; STOP=""; OUT=""

say() { printf '%s mbp-night-quit: %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$*"; }
record() { # veredito motivo segundos -> uma linha jsonl; falha de escrita nunca muda o veredito
  mkdir -p "$(dirname "$LOG")" 2>/dev/null
  jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg v "$1" --arg reason "$2" --argjson secs "$3" --argjson night "$NIGHT" \
     --argjson dry "$([ "$DRY" = 1 ] && echo true || echo false)" --arg pres "$PRES" --arg pwhy "$PWHY" --argjson ab "$(jnum "$AVAIL_B")" \
     --argjson aa "$(jnum "$AVAIL_A")" --arg stop "$STOP" --arg out "$OUT" '
     ($out | split("\n") | map(select(startswith("nq:app|")) | split("|"))) as $a
     | {ts:$ts, verdict:$v, reason:$reason, dry:$dry, night:$night, presence:$pres, presence_why:$pwhy, avail_before:$ab, avail_after:$aa,
        stop:$stop, secs:$secs, closed:[$a[] | select(.[1]=="closed") | .[3]], freed_mb:([$a[] | select(.[1]=="closed") | (.[4] | tonumber? // 0)] | add // 0), would_close:[$a[] | select(.[1]=="would_close") | .[3]],
        refused:[$a[] | select(.[1]=="refused") | {app:.[3], why:.[5]}], kept:[$a[] | select(.[1]=="kept") | {app:.[3], why:.[5]}]}' \
     >> "$LOG" 2>/dev/null || say "WARN: não consegui gravar $LOG"
}
finish() { # veredito motivo [nolog]  — todo veredito sai por aqui (log, as duas linhas finais e o exit)
  [ "${3:-}" = nolog ] || record "$1" "${2:-}" "$(( $(date +%s) - T0 ))"
  say "$1${2:+ — $2}"; say "VEREDITO: $1"
  [ "$1" != FALHOU ] || exit 1
  exit 0
}
trap 'exit 143' TERM INT HUP
command -v jq >/dev/null 2>&1 || { say "FALHOU — jq ausente: sem ele não há log"; say "VEREDITO: FALHOU"; exit 1; }
case "${1:-}" in '') ;; --dry-run) DRY=1 ;; *) echo "uso: mbp-night-quit.sh [--dry-run]" >&2; exit 2 ;; esac

# ---- relógio: tudo por epoch + deslocamento do fuso (portável: nada de date -d/-v), injetável pelo selftest ----------------------------------
NOW=$(num_or "${MBP_NQ_NOW:-}" "$(date +%s)"); TZOFF=${MBP_NQ_TZOFF:-}
if [ -z "$TZOFF" ]; then   # `date +%z` = ±hhmm
  # vazio/ilegível → TZOFF fica vazio e a validação abaixo dá FALHOU (nunca chuta a janela); falhou → idem
  z=$(date +%z); s=${z%"${z#?}"}; hh=${z:1:2}; mm=${z:3:2}
  case "$s$hh$mm" in [+-][0-9][0-9][0-9][0-9]) TZOFF=$(( 10#$hh * 3600 + 10#$mm * 60 )); [ "$s" = - ] && TZOFF=$(( -TZOFF )) ;; esac
fi
case "$TZOFF" in ''|-|*[!0-9-]*|?*-*) finish FALHOU "fuso_ilegivel (sem o fuso não há janela)" ;; esac
HOUR=$(( ((NOW + TZOFF) % 86400) / 3600 )); NIGHT=$(( (NOW + TZOFF - TO_H * 3600) / 86400 ))   # a «noite» vira o dia às TO_H: 22:30 e 01:10 são a mesma
in_window() { if [ "$FROM_H" -le "$TO_H" ]; then [ "$HOUR" -ge "$FROM_H" ] && [ "$HOUR" -lt "$TO_H" ]; else [ "$HOUR" -ge "$FROM_H" ] || [ "$HOUR" -lt "$TO_H" ]; fi; }

# ---- a decisão de NÃO agir (o ensaio não olha nada disto) ---------------------------------------------------------------------------------
if [ "$DRY" = 0 ]; then
  in_window || finish PULADO fora_da_janela nolog
  # chave ausente é escolha, mas só se deu para olhar: sem poder entrar em .gc não se sabe se está ligada, e «não sei» não é «desligada»
  { [ -d "$GC" ] && [ -x "$GC" ]; } || finish FALHOU "chave_ilegivel ($GC sem acesso)"
  [ ! -e "$OFFFILE" ] || finish PULADO desligado_off
  [ -f "$OFFLOAD_ON" ] || finish PULADO offload_desligado
  [ ! -e "$PAUSEFILE" ] || finish PULADO pausado_local
  # instância única: mkdir atômico + pid. Dono vivo e lock de menos de 15 min = PULADO; dono morto, lock sem pid e velho, ou lock de mais de 15 min = toma
  # (o order mata a rodada em 300 s: um lock órfão cujo pid foi reaproveitado por outro processo desligaria o job a noite inteira em silêncio)
  if ! mkdir "$LOCK" 2>/dev/null; then
    [ -d "$LOCK" ] || finish FALHOU "lock_nao_criado ($LOCK)"
    # vazio/ilegível → sem pid (nunca «vivo»); falhou → idem
    o=$(cat "$LOCK/pid" 2>/dev/null); case "$o" in ''|*[!0-9]*) o="" ;; esac
    # find que falha nunca é o MOTIVO de tomar o lock (dono morto toma de qualquer jeito, e é o pid que diz isso): «velho» (+15) vazio ou falho = não é velho,
    # o dono vivo fica com ele; «novo» (-1) falho = não sei se alguém acabou de criá-lo, então PULADO. Os dois ficam do lado inerte.
    old=$(find "$LOCK" -maxdepth 0 -mmin +15 2>/dev/null)
    new=$(find "$LOCK" -maxdepth 0 -mmin -1 2>/dev/null) || finish PULADO "lock_ilegivel (find -1)"
    [ -z "$o" ] || ! kill -0 "$o" 2>/dev/null || [ -n "$old" ] || finish PULADO "outro_em_andamento (pid $o)"
    [ -n "$o" ] || [ -z "$new" ] || finish PULADO outro_comecando
    # a tomada é um RENAME (atômico), o que cobre quase tudo: de dois que julgaram o MESMO lock velho ao mesmo tempo só um consegue mover; o outro vê o lock sumido e para.
    # NÃO cobre o B que chega ao mv depois de o A já ter recriado o lock: o mv do B leva o lock NOVO do A e os dois rodam (janela estreita; o cron de 10 em 10 min não
    # dispara duas vezes, só rodada manual simultânea). A trap de saída confere o pid, então quem sai não apaga o lock do outro: o estrago é uma rodada dupla, não um lock sem dono.
    stale="$LOCK.velho.$$"
    mv "$LOCK" "$stale" 2>/dev/null || finish PULADO outro_tomando_o_lock
    rm -f "$stale/pid"; rmdir "$stale" 2>/dev/null
    mkdir "$LOCK" 2>/dev/null || finish FALHOU "lock_nao_tomado ($LOCK)"
  fi
  echo $$ > "$LOCK/pid" || { rmdir "$LOCK" 2>/dev/null; finish FALHOU "lock_sem_pid ($LOCK)"; }
  # só solta o lock se o pid gravado nele ainda é o MEU: um dono velho que acorda depois de o lock ter sido tomado não pode apagar o do novo dono
  trap '[ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ] && { rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; }' EXIT
fi

# ---- o MBP: host resolvido UMA vez (o mbp-run --check herda e não sonda de novo) e o preflight de antes ------------------------------------
[ -n "${MBP_HOST:-}" ] || MBP_HOST=$(mbp_default_host)
export MBP_HOST
pf() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1; }
if [ "$DRY" = 0 ]; then
  # vazio (rc 98: o MBP não respondeu) → PULADO inalcancavel; falhou (outro rc sem preflight) → FALHOU; presença ilegível → PULADO (nunca «livre»)
  chk=$("$RUN" --check 2>/dev/null); crc=$?
  PRES=$(pf "$chk" presence); PWHY=$(pf "$chk" presence_why); AVAIL_B=$(pf "$chk" avail_mb)
  if ! printf '%s\n' "$chk" | grep -q '^presence='; then   # nenhum preflight veio: 98 = o MBP não respondeu (dormindo); o resto não é «fora»
    case "$crc" in 98) finish PULADO inalcancavel ;; 97) finish FALHOU "check_rc97 (configuração do mbp-run.sh)" ;; *) finish FALHOU "check_sem_preflight (rc=$crc)" ;; esac
  fi
  [ "$(pf "$chk" paused)" != 1 ] || finish PULADO pausado_mbp
  case "$PRES" in livre) ;; uso) finish PULADO "presenca_uso:${PWHY:-?}" ;; *) finish PULADO presenca_ilegivel ;; esac   # ilegível NUNCA é livre
fi

# ---- a lista de manter do Athos, lida por inteiro: uma linha fora do alfabeto recusa tudo (nada é tocado) ----------------------------------
KEEP=""
if [ -e "$KEEPFILE" ]; then
  # vazio → só vale a lista embutida; falhou/ilegível → FALHOU e nada é tocado; linha fora do alfabeto → FALHOU (a lista inteira)
  KEEP=$(sed -e 's/#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$KEEPFILE" 2>/dev/null) || finish FALHOU "lista_manter_ilegivel ($KEEPFILE)"
  bad=$(printf '%s\n' "$KEEP" | grep -v '^[A-Za-z0-9 ._+()-]*$' | head -n 1)
  [ -z "$bad" ] || finish FALHOU "lista_manter_invalida (linha: $bad)"
  KEEP=$(printf '%s\n' "$KEEP" | grep -v '^$' | tr '\n' '|')
fi
SKIPF="$STATE/refused.$NIGHT"; SKIP=""   # quem recusou esta noite não é reperguntado
# vazio/ausente → ninguém recusou; ilegível → idem (só se repete um pedido que o app já recusou: nada é fechado por isso)
[ ! -r "$SKIPF" ] || SKIP=$(grep -E '^[A-Za-z0-9._-]+$' "$SKIPF" | tr '\n' '|')

# ---- o corpo remoto: cabeçalho de parâmetros + biblioteca de presença + corpo --------------------------------------------------------------
[ -r "$REMOTE" ] && [ -r "$PRES_LIB" ] || finish FALHOU "arquivos_do_job_ilegiveis ($REMOTE, $PRES_LIB)"
sq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
compose() {
  printf '# MBP:NIGHTQUIT\nPRESENCE_AWAY_S=%s\nPRESENCE_LIB_ONLY=1\nNQ_DRY=%s\nNQ_KEEP=%s\nNQ_SKIP=%s\n' "$AWAY_S" "$DRY" "$(sq "$KEEP")" "$(sq "$SKIP")"
  for v in ROOTS APP_TIMEOUT_S WAIT_S TOTAL_S; do n=MBP_NQ_$v; [ -z "${!n:-}" ] || printf 'NQ_%s=%s\n' "$v" "$(sq "${!n}")"; done
  cat "$PRES_LIB"; echo; cat "$REMOTE"
}
OUT=$(compose | "$SSH_BIN" $SSH_OPTS "$MBP_HOST" bash -s); src=$?
out_has() { printf '%s\n' "$OUT" | grep -q "^nq:$1|"; }
fail=$(printf '%s\n' "$OUT" | sed -n 's/^nq:fail|//p' | head -n 1)
[ -z "$fail" ] || finish FALHOU "remoto: $fail"
STOP=$(printf '%s\n' "$OUT" | sed -n 's/^nq:stop|\([^|]*\).*/\1/p' | head -n 1)
if ! out_has end; then if out_has start; then finish FALHOU "saida_incompleta (o MBP parou no meio, ssh rc=$src)"; else finish FALHOU "ssh_rc$src (o corpo não rodou no MBP)"; fi; fi

# ---- depois: a memória de recusas da noite, a memória de depois, o log --------------------------------------------------------------------
count() { printf '%s\n' "$OUT" | grep -c "^nq:app|$1|"; }
NCLOSED=$(count closed)
if [ "$DRY" = 0 ]; then
  ids=$(printf '%s\n' "$OUT" | awk -F'|' '$1 == "nq:app" && $2 == "refused" { print $3 }')
  if [ -n "$ids" ]; then mkdir -p "$STATE" 2>/dev/null; printf '%s\n' "$ids" >> "$SKIPF" 2>/dev/null || say "WARN: não gravei a memória de recusas $SKIPF"; fi
  find "$STATE" -type f -mtime +3 -delete 2>/dev/null
  # vazio → nada foi enviado, não se mede à toa (avail_after = null); falhou/ilegível (o --check) → null também, nunca 0
  if [ "$NCLOSED" -gt 0 ] || [ "$(count refused)" -gt 0 ]; then   # a memória demora a voltar: espera um pouco e lê pelo mesmo caminho do Pilot
    sleep "$SETTLE_S"; AVAIL_A=$("$RUN" --check 2>/dev/null | sed -n 's/^avail_mb=//p' | head -n 1)
  fi
fi
say "fechou $NCLOSED, ensaio-fecharia $(count would_close), recusou $(count refused), manteve $(count kept); memória ${AVAIL_B:-?} → ${AVAIL_A:-?} MB${STOP:+; parou por $STOP}"
finish OK ""
