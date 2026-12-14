#!/usr/bin/env bash
# mbp-keepawake.sh — segura o MBP acordado enquanto o offload está ligado e o Athos está fora, MESMO sem sessão da cidade nele (ga-z7wcapj).
#
# Contents
#   Por quê · Regra · Comandos · Arquivos e variáveis · Evidência no log · Segurança
#
# POR QUÊ: a trava da ga-sb2oyz0 (`caffeinate -i -s -w $$` no lançador do host que dorme) só vive enquanto há sessão da cidade no MBP. Entre sessões nada o segurava: em 13/12 ele saiu do
#   Tailscale às ~03:20 e ficou fora o dia inteiro, com o Athos longe e o offload ligado; o Pilot não manda nada a um host que não responde. Ciclo morto. Este script roda NO MBP, num LaunchAgent
#   (`run`, em laço), e segura o sistema acordado independentemente de haver sessão.
#
# REGRA — segura (`hold=on`) só com as QUATRO coisas juntas; qualquer uma que falhe ou não se leia solta (o sono volta a ser do macOS):
#   1. o mini autorizou: ~/gt-remote/OFFLOAD_LEASE existe e foi renovado há <= KEEPAWAKE_LEASE_TTL_S (1800 s). É a bandeira de offload do mini replicada COM PRAZO (quem renova é
#      `mbp-offload.sh keepawake lease`, a cada 4 min, entregue na fatia ga-z7wcapj.3: sem ele ninguém concede e a trava fica solta): mini fora do ar, ou offload desligado com o MBP fora do alcance, e a autorização vence sozinha em vez de segurar o notebook para sempre;
#   2. o Athos não pausou (~/gt-remote/PAUSE, o `gascity-mbp pausar`);
#   3. o Athos está fora: a MESMA regra do offload (mbp-presence.sh: tela bloqueada, ou 10 min sem teclado/mouse e nenhum app segurando a tela). Quando ele volta, solta em até KEEPAWAKE_TICK_S;
#   4. o MBP está na tomada: o `caffeinate -s` só vale nela, e segurar o sono na bateria esgotaria o notebook dele.
#   Três estados em cada leitura (sei que sim / sei que não / não consegui saber): o terceiro cai em «não segura», nunca em «segura». O mesmo vale para o caffeinate DO PRÓPRIO laço: o `ps` que não
#   responde sobre ele é «não consegui ler», NÃO «morreu» — o laço então não sobe um 2º (perderia o pid do 1º, que seguiria segurando o sono com o Athos de volta) e, se a regra manda soltar, solta pelo pid que tem.
#   O que NÃO promete: tampa fechada na bateria o macOS dorme igual; tampa fechada na tomada depende de o macOS honrar o `caffeinate -s` (NÃO medido: o log registra tomada e tampa a cada
#   batida para a primeira noite mostrar); e se o Athos fecha a tampa ANTES de a tela bloquear ou de 10 min ociosos, o MBP dorme como sempre dormiu (a trava não existia ainda).
#
# COMANDOS
#   mbp-keepawake.sh check    só DECIDE e imprime k=v (hold=on|off why=<motivo> lease_age_s= lease_ttl_s= power= presence= presence_why= paused=); sai 0. Não sobe nem solta nada.
#   mbp-keepawake.sh run      o laço do LaunchAgent: decide a cada KEEPAWAKE_TICK_S (30 s) e sobe/solta `caffeinate -i -s -w <pid do laço>`. Um laço por vez: o segundo fica de RESERVA
#                             (não sai 0, que o launchd não relançaria) e assume quando o primeiro sair. Sai 75 (o launchd o relança) quando este arquivo ou a biblioteca de presença
#                             mudam no disco, para a cópia nova valer sem reinício à mão.
#   mbp-keepawake.sh status   `check` em texto, o que o laço está fazendo e as últimas linhas do log.
#
# ARQUIVOS E VARIÁVEIS (o que não está aqui não existe)
#   ~/gt-remote/OFFLOAD_LEASE        a autorização do mini (mtime = última renovação)         ~/gt-remote/PAUSE   a pausa do Athos (lida pela biblioteca de presença)
#   ~/gt-remote/logs/keepawake.log   uma linha por mudança de estado + batida a cada KEEPAWAKE_HEARTBEAT_S (300 s); gira em KEEPAWAKE_LOG_MAX_BYTES (262144), guarda um .1
#   ~/gt-remote/run/keepawake.lock   a instância única (pasta com o pid)
#   KEEPAWAKE_HOME (padrão ~/gt-remote) · KEEPAWAKE_LEASE_TTL_S (>= 60) · KEEPAWAKE_TICK_S (decimal > 0; teste) · KEEPAWAKE_HEARTBEAT_S · KEEPAWAKE_MAX_ROUNDS (teste: o laço sai depois de N)
#   KEEPAWAKE_LOCK_GRACE_S (decimal >= 0, padrão 1: quanto esperar um lock sem pid antes de chamá-lo de órfão)
#
# EVIDÊNCIA NO LOG (a causa de 13/12 NÃO está provada: sono, tampa ou Tailscale fora com o notebook acordado): cada batida traz `power=` (tomada/bateria), `lid=` (open|closed), `ts=` (a 1ª linha de
#   `tailscale status`) e o hold. Lacuna no log = o laço não rodou (o sistema dormiu, ou o laço caiu: confira `launchctl print gui/<uid>/com.gascity.mbp-keepawake` e ~/gt-remote/logs/keepawake.err);
#   linhas contínuas com `ts=Logged out`/`stopped` = ficou acordado e fora do Tailscale (outra causa, e esta trava não a cura).
#
# SEGURANÇA: só lê ioreg/pmset/plutil (pela biblioteca de presença), a data de dois arquivos, `ps`, `kill -0` (só sobre o caffeinate do próprio laço e o dono do lock) e a 1ª linha de `tailscale status`
#   (esta só para o log); escreve só o log, o lock e, na batida do `run`, um temporário do `tailscale status`, tudo em ~/gt-remote (`check` não escreve nada). O `caffeinate` filho morre junto com o laço (`-w`), mesmo que o laço seja morto à força. Nunca toca em tela, teclado, app ou dado do usuário. Compatível com o bash 3.2 do macOS.
set -o pipefail

SELF="${BASH_SOURCE[0]:-$0}"
HERE="$(cd "$(dirname "$SELF")" && pwd)"
LIB="$HERE/mbp-presence.sh"
GT="${KEEPAWAKE_HOME:-$HOME/gt-remote}"
LEASE="$GT/OFFLOAD_LEASE"
LOGDIR="$GT/logs"; LOG="$LOGDIR/keepawake.log"
RUN_DIR="$GT/run"; LOCK="$RUN_DIR/keepawake.lock"
CAFFEINATE=${KEEPAWAKE_CAFFEINATE_BIN:-caffeinate}   # só o teste troca (para simular o host sem caffeinate); o holder_state reconhece o processo pelo nome «caffeinate»

num_or() { case "$1" in ''|*[!0-9]*) echo "$2" ;; *) echo "$((10#$1))" ;; esac; }   # inteiro sem sinal, ou o padrão
LEASE_TTL_S=$(num_or "${KEEPAWAKE_LEASE_TTL_S:-}" 1800); [ "$LEASE_TTL_S" -ge 60 ] || LEASE_TTL_S=1800
HEARTBEAT_S=$(num_or "${KEEPAWAKE_HEARTBEAT_S:-}" 300); [ "$HEARTBEAT_S" -ge 1 ] || HEARTBEAT_S=300
LOG_MAX_BYTES=$(num_or "${KEEPAWAKE_LOG_MAX_BYTES:-}" 262144); [ "$LOG_MAX_BYTES" -ge 1024 ] || LOG_MAX_BYTES=262144
MAX_ROUNDS=$(num_or "${KEEPAWAKE_MAX_ROUNDS:-}" 0)
LOCK_GRACE_S=${KEEPAWAKE_LOCK_GRACE_S:-1}   # decimal >= 0; inválido volta a 1
case "$LOCK_GRACE_S" in ''|.|*[!0-9.]*|*.*.*) LOCK_GRACE_S=1 ;; esac
# o intervalo do laço: decimal > 0 (decimal só para o teste correr rápido); inválido ou zero volta a 30
TICK_S=${KEEPAWAKE_TICK_S:-30}
case "$TICK_S" in ''|.|*[!0-9.]*|*.*.*) TICK_S=30 ;; esac
case "$TICK_S" in *[1-9]*) ;; *) TICK_S=30 ;; esac

# a biblioteca de presença: vazio/ausente/ilegível (não abre, não carrega) → LIB_OK=0 e a decisão é «solta» com motivo próprio (sem_biblioteca_de_presenca), nunca «segura»
LIB_OK=0
# shellcheck disable=SC2034  # PRESENCE_LIB_ONLY é variável DA biblioteca de presença: com ela, a biblioteca só define funções quando incluída (e não imprime o veredito)
PRESENCE_LIB_ONLY=1; PRESENCE_PAUSE_FILE=${PRESENCE_PAUSE_FILE:-$GT/PAUSE}   # a pausa mora em KEEPAWAKE_HOME junto com a autorização (a biblioteca, sozinha, a procuraria em $HOME/gt-remote)
# shellcheck disable=SC1090  # a biblioteca é lida em tempo de execução (fica ao lado deste arquivo)
if [ -r "$LIB" ]; then . "$LIB" && LIB_OK=1; fi

now() { date +%s; }
isnum() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
# vazio → arquivo sem hora legível: imprime NADA (nunca 0, nunca a hora de agora); falhou/ilegível (stat ausente, saída que não é número) → também NADA: quem chama lê «não sei a idade» e solta
# GNU primeiro (no macOS `stat -c` falha e cai no BSD; no Linux `stat -f` é outra coisa)
mtime_of() {
  local m
  m=$(stat -c %Y "$1" 2>/dev/null); isnum "$m" || m=$(stat -f %m "$1" 2>/dev/null)
  isnum "$m" && echo "$m"
  return 0
}
iso() { date +%Y-%m-%dT%H:%M:%S%z; }

# ---- log --------------------------------------------------------------------------------------------------------------------------------------
log() {
  local sz
  mkdir -p "$LOGDIR" 2>/dev/null || return 0   # o log NUNCA derruba o laço: sem pasta, segue sem registrar
  # vazio → sem log ainda (sz vazio): não gira; falhou/ilegível (wc falhou, saída que não é número) → também não gira e segue escrevendo
  sz=$(wc -c < "$LOG" 2>/dev/null | tr -d ' ')
  if isnum "$sz" && [ "$sz" -gt "$LOG_MAX_BYTES" ]; then mv -f "$LOG" "$LOG.1" 2>/dev/null; fi
  { printf '%s %s\n' "$(iso)" "$*" >> "$LOG"; } 2>/dev/null   # as chaves: o erro de um `>>` que falha sai ANTES de um `2>/dev/null` posto depois dele
  return 0
}

# ---- leituras (cada uma vazia = não consegui ler) ------------------------------------------------------------------------------------------------
# vazio/falhou/ilegível (pmset ausente, saída vazia, formato que não tem «AC Power» nem «Battery Power») → VAZIO, nunca «battery» nem «ac» por palpite: a decisão lê vazio como tomada_ilegivel e solta
power_source() {
  local b
  b=$(pmset -g batt 2>/dev/null) || { echo; return 0; }
  if printf '%s\n' "$b" | grep -q 'AC Power'; then echo ac; elif printf '%s\n' "$b" | grep -q 'Battery Power'; then echo battery; else echo; fi
}
# vazio → «?» (Mac sem tampa, ou sem a chave); falhou/ilegível (ioreg ausente, valor que não é Yes nem No) → «?» também. Só evidência para o log: a tampa NÃO decide nada
lid_state() {
  local v
  v=$(ioreg -r -k AppleClamshellState -d 4 2>/dev/null | awk -F= '/AppleClamshellState/ { gsub(/[ "]/, "", $2); print $2; exit }')
  case "$v" in Yes) echo closed ;; No) echo open ;; *) echo "?" ;; esac
}
# vazio (o status não imprimiu nada) → «vazio»; falhou/ilegível (sem CLI → «sem-cli», não consegui gravar o temporário → «sem-temporario», estourou os 5 s → o que tiver saído até lá) → o texto que veio, numa linha.
# Só evidência para o log: nunca decide
# relógio de parede de 5 s (o macOS não tem `timeout`), uma linha, sem espaços nas pontas
tailscale_line() {
  local bin f pid wd out
  bin=${KEEPAWAKE_TAILSCALE_BIN:-$(command -v tailscale 2>/dev/null)}; [ -n "$bin" ] || bin=/Applications/Tailscale.app/Contents/MacOS/Tailscale   # KEEPAWAKE_TAILSCALE_BIN: o teste aponta para um falso (ou para um caminho que não existe)
  [ -x "$bin" ] || { echo "sem-cli"; return 0; }
  f="$RUN_DIR/ts.$$"
  { mkdir -p "$RUN_DIR" && : > "$f"; } 2>/dev/null || { echo "sem-temporario"; return 0; }   # sem onde gravar não é «o status não imprimiu nada»: o log diz qual dos dois foi
  "$bin" status > "$f" 2>&1 < /dev/null & pid=$!
  ( sleep 5; kill "$pid" 2>/dev/null ) > /dev/null 2>&1 & wd=$!
  wait "$pid" 2>/dev/null
  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  out=$(head -n 1 "$f" 2>/dev/null | tr -d '\r|' | tr -s ' ' | cut -c1-70)
  rm -f "$f"
  echo "${out:-vazio}"
}

# ---- a decisão ---------------------------------------------------------------------------------------------------------------------------------
# Preenche HOLD (on|off), WHY, LEASE_AGE, POWER e PR_* (da biblioteca de presença). Não escreve nada. A 1ª condição que falha dá o motivo.
decide() {
  local m age
  HOLD=off; WHY=""; LEASE_AGE=""; POWER=$(power_source)
  if [ "$LIB_OK" = 1 ]; then presence_eval; else PR_MODE=uso; PR_WHY=sem_biblioteca; PR_PAUSED=""; fi
  # vazio → sem arquivo da autorização (LEASE_AGE vazio e WHY=sem_lease); falhou/ilegível (sem hora legível, ou hora NO FUTURO) → LEASE_AGE vazio e WHY=lease_ilegivel: não sei a idade, não segura
  if [ -e "$LEASE" ]; then
    m=$(mtime_of "$LEASE")
    if isnum "$m"; then
      age=$(( $(now) - m ))
      if [ "$age" -ge 0 ]; then LEASE_AGE=$age; fi
    fi
  fi
  if [ "$LIB_OK" != 1 ]; then WHY=sem_biblioteca_de_presenca
  elif [ "$PR_PAUSED" = 1 ]; then WHY=pausado
  elif [ ! -e "$LEASE" ]; then WHY=sem_lease
  elif [ -z "$LEASE_AGE" ]; then WHY=lease_ilegivel
  elif [ "$LEASE_AGE" -gt "$LEASE_TTL_S" ]; then WHY=lease_vencido
  elif [ "$PR_MODE" != livre ]; then WHY="em_uso:$PR_WHY"
  elif [ "$POWER" = battery ]; then WHY=sem_tomada
  elif [ "$POWER" != ac ]; then WHY=tomada_ilegivel
  else HOLD=on; WHY="livre:$PR_WHY"; fi
}
print_decision() {
  echo "hold=$HOLD"; echo "why=$WHY"; echo "lease_age_s=$LEASE_AGE"; echo "lease_ttl_s=$LEASE_TTL_S"; echo "power=$POWER"
  echo "presence=$PR_MODE"; echo "presence_why=$PR_WHY"; echo "paused=$PR_PAUSED"
}

# ---- o laço ------------------------------------------------------------------------------------------------------------------------------------
HOLDER_PID=""
# O caffeinate do laço, em TRÊS estados (return): 0 = vivo · 1 = morto (sem pid, pid que não existe, zumbi, ou pid reaproveitado por outro programa) · 2 = NÃO CONSEGUI SABER.
# vazio → o pid não existe (o `kill -0` do próprio bash diz, sem `ps`): MORTO. Com o pid existindo, `ps` vazio ou que falha (ausente, quebrado, sem permissão) → NÃO CONSEGUI SABER (2), nunca «morto»:
# quem chama não sobe outro caffeinate (o 1º perderia a alça e seguiria segurando o sono) e, se a regra manda soltar, solta mesmo assim. Zumbi ou comando que não é o caffeinate (pid reaproveitado) → MORTO.
holder_state() {
  local st
  [ -n "$HOLDER_PID" ] || return 1
  kill -0 "$HOLDER_PID" 2>/dev/null || return 1
  st=$(ps -o stat=,command= -p "$HOLDER_PID" 2>/dev/null) || return 2
  st=${st#"${st%%[![:space:]]*}"}   # tira o espaço da frente (o `ps` de alguns sistemas alinha a coluna)
  case "$st" in "") return 2 ;; Z*) return 1 ;; esac
  case "$st" in *caffeinate*) return 0 ;; *) return 1 ;; esac
}
# o que a batida mostra: o pid (vivo), «?» (não consegui saber) ou «-» (morto/nenhum)
holder_label() {
  local s
  holder_state; s=$?
  case "$s" in 0) echo "$HOLDER_PID" ;; 2) echo "?" ;; *) echo - ;; esac
}
start_holder() {
  if ! command -v "$CAFFEINATE" > /dev/null 2>&1; then
    [ "$NOCAF_LOGGED" = 1 ] || log "ERRO caffeinate ausente neste host: não consigo segurar o sono"
    NOCAF_LOGGED=1; return 0
  fi
  # -i: sem sono por ociosidade · -s: sem sono do sistema (só na tomada, é o que a regra 4 garante) · -w: morre junto com este laço, mesmo que ele seja morto à força
  "$CAFFEINATE" -i -s -w $$ < /dev/null > /dev/null 2>&1 &
  HOLDER_PID=$!
  log "hold=on why=$WHY caffeinate_pid=$HOLDER_PID power=$POWER lease_age_s=$LEASE_AGE"
}
# soltar é a direção inerte: só NÃO mata quando sabe que o pid não é mais o caffeinate (morto, ou reaproveitado por outro programa); não consegui saber → mata (o pid foi filho deste laço agora há pouco)
stop_holder() {
  local s
  [ -n "$HOLDER_PID" ] || return 0
  holder_state; s=$?
  [ "$s" = 1 ] || kill "$HOLDER_PID" 2>/dev/null
  wait "$HOLDER_PID" 2>/dev/null
  HOLDER_PID=""
}
apply() {
  local s pid
  holder_state; s=$?
  pid=$HOLDER_PID
  if [ "$HOLD" = on ]; then
    case "$s" in
      0) UNSURE_LOGGED=0 ;;
      2) # não consegui ler: o caffeinate pode estar vivo. Subir outro perderia o pid dele; fica como está e a próxima rodada tenta ler de novo. Uma linha por sequência, não uma por rodada
         if [ "$UNSURE_LOGGED" != 1 ]; then UNSURE_LOGGED=1; log "não consegui ler o estado do caffeinate pid=$pid (ps): mantenho como está, sem subir outro"; fi ;;
      *) UNSURE_LOGGED=0
         if [ -n "$pid" ]; then log "caffeinate pid=$pid morreu sozinho: subindo outro"; HOLDER_PID=""; fi
         start_holder ;;
    esac
  else
    UNSURE_LOGGED=0
    case "$s" in
      0) stop_holder; log "hold=off why=$WHY power=$POWER presence=$PR_MODE/$PR_WHY" ;;
      2) stop_holder; log "hold=off why=$WHY power=$POWER presence=$PR_MODE/$PR_WHY (não consegui ler o caffeinate pid=$pid no ps: soltei por precaução)" ;;
      *) HOLDER_PID="" ;;   # morto ou pid reaproveitado: larga a alça (um caffeinate ALHEIO que ganhasse esse número seria lido como o nosso)
    esac
  fi
}
heartbeat() {
  log "batida hold=$HOLD why=$WHY holder=$(holder_label) power=${POWER:-?} lid=$(lid_state) presence=$PR_MODE/$PR_WHY lease_age_s=${LEASE_AGE:--} ts=$(tailscale_line)"
}

# a instância única: pasta + pid. 0 = este laço é o dono · 1 = outro laço VIVO (ou que não consegui conferir) é o dono · 2 = não consegui criar a pasta (erro de verdade). Dono morto (lock órfão) → toma o lugar.
acquire_lock() {
  local p c
  mkdir -p "$RUN_DIR" 2>/dev/null || return 2
  if mkdir "$LOCK" 2>/dev/null; then { echo $$ > "$LOCK/pid"; } 2>/dev/null; return 0; fi
  # vazio → lock sem pid: o dono pode estar ENTRE o mkdir e a gravação do pid (vivo, só não gravou ainda): espera LOCK_GRACE_S e relê antes de chamá-lo de órfão; falhou/ilegível (pid que não é número) → idem
  p=$(cat "$LOCK/pid" 2>/dev/null)
  if ! isnum "$p"; then sleep "$LOCK_GRACE_S"; p=$(cat "$LOCK/pid" 2>/dev/null); fi
  # pid que é o DESTE laço (lock órfão que guarda o número que este laço recebeu: `ps -p $$` mostraria este mesmo script) → dono morto. pid que não existe (`kill -0`, sem `ps`) → dono morto
  if isnum "$p" && [ "$p" != "$$" ] && kill -0 "$p" 2>/dev/null; then
    # o pid existe: vazio → não consegui conferir o comando (`ps` que falha ou sem saída): NÃO é «dono morto» — não rouba o lock de um laço que pode estar vivo (sem laço nenhum o hold fica off, o lado inerte);
    # outro comando (pid reaproveitado por outro programa) → dono morto
    c=$(ps -o command= -p "$p" 2>/dev/null)
    case "$c" in ""|*mbp-keepawake*) return 1 ;; esac
  fi
  rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null
  mkdir "$LOCK" 2>/dev/null || return 1   # outro laço tomou o lock entre a conferência e aqui: ele é o dono
  { echo $$ > "$LOCK/pid"; } 2>/dev/null
}
on_exit() {
  stop_holder
  [ "$STARTED" = 1 ] || return 0   # esta instância ficou só de reserva e nunca largou: nada a soltar nem a registrar
  if [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ]; then rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; fi
  log "parou pid=$$"
}
# este arquivo ou a biblioteca de presença mudaram desde a largada
# vazio → hora vazia dos dois lados (arquivo ilegível desde o começo): IGUAL, não reinicia; falhou/ilegível DEPOIS (a hora some ou muda) → diferente: sai 75 e o launchd relança, o lado seguro (laço novo lê tudo de novo)
changed_on_disk() {
  [ "$(mtime_of "$SELF")" = "$SELF_M" ] && [ "$(mtime_of "$LIB")" = "$LIB_M" ] && return 1
  return 0
}

run_loop() {
  local rounds=0 last_hb=0 prev_hold="" prev_why="" t rc standby=0
  NOCAF_LOGGED=0; STARTED=0; UNSURE_LOGGED=0
  trap on_exit EXIT
  trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
  # Só um laço roda por vez. Quem acha outro laço vivo fica de RESERVA e assume quando ele sair (não sai 0: com KeepAlive/SuccessfulExit=false o launchd não relançaria um exit 0, e o
  # laço velho que está morrendo — bootout, cópia nova no disco — deixaria o MBP sem nenhum laço). Lock que não dá para criar é erro de verdade: sai 1 e o launchd tenta de novo.
  while :; do
    acquire_lock; rc=$?
    [ "$rc" = 0 ] && break
    [ "$rc" = 2 ] && { echo "mbp-keepawake: não consegui criar $RUN_DIR" >&2; exit 1; }
    if [ "$standby" = 0 ]; then standby=1; echo "mbp-keepawake: já há um laço rodando ($(cat "$LOCK/pid" 2>/dev/null)): fico de reserva e assumo quando ele sair" >&2; fi
    sleep "$TICK_S" & wait $!
  done
  STARTED=1
  SELF_M=$(mtime_of "$SELF"); LIB_M=$(mtime_of "$LIB")
  log "largou pid=$$ ttl=${LEASE_TTL_S}s tick=${TICK_S}s biblioteca=$([ "$LIB_OK" = 1 ] && echo ok || echo AUSENTE)"
  while :; do
    decide; apply
    t=$(now)
    # batida: a cada HEARTBEAT_S, e na hora que o motivo muda (é o que explica um sumiço depois)
    if [ "$prev_hold/$prev_why" != "$HOLD/$WHY" ] || [ $((t - last_hb)) -ge "$HEARTBEAT_S" ]; then heartbeat; last_hb=$t; fi
    prev_hold=$HOLD; prev_why=$WHY
    rounds=$((rounds + 1))
    if [ "$MAX_ROUNDS" -ge 1 ] && [ "$rounds" -ge "$MAX_ROUNDS" ]; then exit 0; fi
    if changed_on_disk; then log "o script ou a biblioteca de presença mudaram no disco: saindo 75 para o launchd relançar a cópia nova"; exit 75; fi
    sleep "$TICK_S" & wait $!
  done
}

cmd=${1:-check}
case "$cmd" in
  check) decide; print_decision ;;
  run) run_loop ;;
  status)
    decide
    echo "Trava de sono do MBP: hold=$HOLD ($WHY)"
    echo "  autorização do mini: $([ -e "$LEASE" ] && echo "renovada há ${LEASE_AGE:-?} s (vale até $LEASE_TTL_S s)" || echo "ausente")"
    echo "  Athos: $PR_MODE ($PR_WHY)$([ "$PR_PAUSED" = 1 ] && echo ", PAUSADO")   tomada: ${POWER:-ilegível}   tampa: $(lid_state)"
    if [ -d "$LOCK" ]; then echo "  laço: rodando (pid $(cat "$LOCK/pid" 2>/dev/null))"; else echo "  laço: NÃO está rodando (LaunchAgent não carregado?)"; fi
    echo "  últimas linhas de $LOG:"
    tail -n 5 "$LOG" 2>/dev/null | sed 's/^/    /' ;;
  -h|--help|help) sed -n '2,/^[^#]/{/^#/p;}' "$0" | sed 's/^# \{0,1\}//' ;;
  *) echo "uso: mbp-keepawake.sh check|run|status" >&2; exit 2 ;;
esac
