#!/bin/bash
# net-watch.sh — ga-25k6vro: vigia da rede dos dois minis (64 = local, 16 = por ssh).
# Roda no mini 64, a cada 2 min (launchd). Só detecta e avisa: não corrige nada.
#
# O que faz, por máquina, a cada execução:
#   1. lê `ifconfig <en0>` (status + media) e a interface da rota padrão (`route -n get default`);
#   2. classifica: ok | lento (cabo ligado a < 1000 Mbps) | inativo (en0 sem link) | wifi (rota
#      padrão fora do en0) | semrota (sem rota padrão = sem internet) | nao-sei (leitura falhou);
#   3. grava em LOG toda MUDANÇA (nunca toda leitura);
#   4. avisa o Athos (notify, push forçado) UMA vez quando um estado ruim dura >= 10 min, e UMA vez
#      quando volta ao normal (estável >= 4 min); "nao-sei" só vira aviso se durar >= 30 min;
#   5. 1x por dia (a partir de 06:30, fora da janela 00-06 de manutenção pesada) roda
#      `networkQuality -s -c` na máquina e guarda uma linha; abaixo de 50% da mediana dos
#      últimos 7 dias (em download OU upload) vira 1 aviso.
#   6. AVISO QUE NÃO SAIU CONTINUA DEVIDO. O notify só diz a verdade com NOTIFY_STRICT_EXIT=1 (sem ele sai 0 em todo caminho que
#      NÃO empurrou: dedup, digest, teto de pushes/h, autodispatch); com ele, entregue = 0 (empurrou), 10 (segurado até as 7h,
#      o flush empurra) ou 11 com "Deduped (identical" (o mesmo texto já saiu). 11 de outro texto, 12, 13, 14, 124 e o resto =
#      NÃO entregue: o log diz o rc e o aviso continua devido (ver send()). Um TÍTULO por condição e máquina (ttl()): o notify
#      descarta pelo título por 30 min, mesmo com texto diferente. Qualidade:
#      o histórico guarda uma linha "avisado" só depois da entrega, e a passada seguinte reentrega.
#      Queda de rede: o devido fica no estado guardado (owed_*); se a internet fora derrubou o canal
#      junto, sai UMA mensagem depois da volta dizendo a janela ("o aviso não saiu na hora").
#
# Saída: 0 = passada feita (ou outra execução segura o lock: nada a fazer) · 1 = configuração torta (nada rodou) · 3 = NÃO-SEI: não deu para
# assumir o lock (EACCES/ENOSPC/EROFS/ENOTDIR no diretório de estado, lock velho que não sai); a passada não leu nada, o log e o stderr do
# launchd dizem isso (nunca o 0 de "alguém segura", que deixava o vigia cego e mudo para sempre).
#
# TRÊS ESTADOS: tem / não-tem / não-sei. Uma leitura que falha (ssh caiu, ifconfig ilegível) grava
# "nao-sei" e NUNCA vira "ok" nem "caiu": o estado bom guardado fica intacto e o relógio dos 10 min
# não é reiniciado por causa dela. Estado guardado ilegível: só registra "nao-sei" no log e não mexe em nada.
#
# Variáveis (para o selftest): NETWATCH_STATE_DIR, NETWATCH_LOG, NETWATCH_NOW_EPOCH,
# NETWATCH_MACHINES, NETWATCH_WIRED_IF, NETWATCH_NOTIFY_CMD, NETWATCH_RUNNER_<MAQUINA>
# (comando chamado como `<runner> probe|quality`; troca o ifconfig/ssh/networkQuality reais),
# NETWATCH_BAD_AFTER / _NORMAL_AFTER / _UNK_AFTER (s), NETWATCH_QUALITY_AFTER (HHMM),
# NETWATCH_QUALITY_RATIO_PCT, NETWATCH_QUALITY_MIN_SAMPLES.
set -u

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
STATE_DIR="${NETWATCH_STATE_DIR:-$CITY/.gc/net-watch}"
LOG="${NETWATCH_LOG:-$CITY/.gc/logs/net-watch.log}"
WIRED_IF="${NETWATCH_WIRED_IF:-en0}"
MACHINES="${NETWATCH_MACHINES:-mini64 mini16}"
SSH_TARGET_MINI16="${NETWATCH_SSH_MINI16:-athos@athoss-mac-mini-16.local}"
NOTIFY="${NETWATCH_NOTIFY_CMD:-/Users/athos/.local/bin/notify}"
BAD_AFTER="${NETWATCH_BAD_AFTER:-600}"
NORMAL_AFTER="${NETWATCH_NORMAL_AFTER:-240}"
UNK_AFTER="${NETWATCH_UNK_AFTER:-1800}"
QUALITY_AFTER="${NETWATCH_QUALITY_AFTER:-0630}"
QUALITY_RATIO_PCT="${NETWATCH_QUALITY_RATIO_PCT:-50}"
QUALITY_MIN_SAMPLES="${NETWATCH_QUALITY_MIN_SAMPLES:-3}"
QUALITY_TRIES=3
PROBE_SECS="${NETWATCH_PROBE_SECS:-20}"
QUALITY_SECS="${NETWATCH_QUALITY_SECS:-120}"
NOW="${NETWATCH_NOW_EPOCH:-$(date +%s)}"

# valores que viram comando ou conta: se vierem tortos, não rodamos nada (inerte)
case "$WIRED_IF" in ""|*[!A-Za-z0-9]*) echo "net-watch: NETWATCH_WIRED_IF invalido: $WIRED_IF" >&2; exit 1;; esac
for _v in "$NOW" "$BAD_AFTER" "$NORMAL_AFTER" "$UNK_AFTER" "$QUALITY_RATIO_PCT" "$QUALITY_MIN_SAMPLES" "$PROBE_SECS" "$QUALITY_SECS"; do
  case "$_v" in ""|*[!0-9]*) echo "net-watch: valor numerico invalido: '$_v'" >&2; exit 1;; esac
done
case "$QUALITY_AFTER" in [0-9][0-9][0-9][0-9]) ;; *) echo "net-watch: NETWATCH_QUALITY_AFTER deve ser HHMM: $QUALITY_AFTER" >&2; exit 1;; esac

mkdir -p "$STATE_DIR" "$(dirname "$LOG")" || exit 1

# relógio: BSD (`date -r`) no mini, GNU (`date -d @`) no nó Linux
dfmt() { date -r "$1" "$2" 2>/dev/null || date -d "@$1" "$2" 2>/dev/null || printf 'epoch=%s' "$1"; }
log() { printf '[%s] %s\n' "$(dfmt "$NOW" '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"; }
mlabel() { case "$1" in mini64) echo "mini 64";; mini16) echo "mini 16";; *) echo "$1";; esac; }
isnum() { case "$1" in ""|*[!0-9]*) return 1;; esac; return 0; }
oneline() { printf '%s' "$1" | tr '\n\r\t' '   ' | tr -cd '[:print:]' | cut -c1-120; }

# instância única (mkdir é atômico). TRÊS estados, e cada um diz a verdade (gate-fix 3, ga-25k6vro):
#   mkdir ok → somos o dono · mkdir falhou e o lock EXISTE (diretório) → outro segura: recente = sai 0 sem ler; > 15 min = morreu e é retomado ·
#   mkdir falhou e NÃO há diretório de lock (EACCES/ENOSPC/EROFS/ENOTDIR: nem deu para tentar), ou lock velho que não sai → NÃO-SEI: sai 3,
#   dito no log e no stderr. O 0 de "tem alguém segurando" só vale quando o diretório do lock existe e é recente.
# A volta é a mesma até 3 vezes: cada volta relê a verdade (o lock pode ter sido solto ou retomado por outro entre uma chamada e outra).
# A retomada do lock velho (rmdir + mkdir) não é atômica entre DOIS tomadores simultâneos (os dois podem ganhar): sob launchd não há sobreposição.
LOCK="$STATE_DIR/lock"
lock_blind() { # <motivo>
  log "nao-sei: $1; esta passada nao leu nada e o vigia fica cego ate isto ser consertado"
  echo "net-watch: nao-sei: $1" >&2
  exit 3
}
# lock_age → 0 velho (> 15 min) | 1 recente | 2 não deu para medir (motivo em LOCK_AGE_ERR)
lock_age() {
  local o rc
  o=$(find "$LOCK" -maxdepth 0 -mmin +15 2>&1); rc=$?
  if [ "$rc" -ne 0 ]; then LOCK_AGE_ERR="$o"; return 2; fi
  [ -n "$o" ]
}
LOCK_TRY=0; LOCK_WHY=""; LOCK_TOOK=0; LOCK_AGE_ERR=""
while :; do
  LOCK_TRY=$((LOCK_TRY + 1))
  if LOCK_ERR=$(mkdir "$LOCK" 2>&1); then break; fi
  LOCK_WHY="mkdir: $(oneline "$LOCK_ERR")"
  if [ -d "$LOCK" ]; then
    lock_age; LOCK_AGE_RC=$?
    if [ "$LOCK_AGE_RC" -eq 1 ]; then
      # recente → alguém segura: sai sem trabalhar. A nota limita o log a 1 linha a cada 5 min (find vazio ou falho → registra: é só uma linha)
      NOTE="$STATE_DIR/lock-noted"
      if [ -z "$(find "$NOTE" -maxdepth 0 -mmin -5 2>/dev/null)" ]; then
        log "lock ativo: outra execucao em andamento (ou morta ha < 15 min); esta saiu sem ler"
        { : > "$NOTE"; } 2>/dev/null
      fi
      exit 0
    elif [ "$LOCK_AGE_RC" -eq 0 ]; then
      # morto há > 15 min: remove; quem decide se somos o dono é o mkdir da volta seguinte
      if LOCK_ERR=$(rmdir "$LOCK" 2>&1); then LOCK_TOOK=1; else LOCK_WHY="rmdir do lock velho: $(oneline "$LOCK_ERR")"; fi
    else
      LOCK_WHY="idade do lock: $(oneline "$LOCK_AGE_ERR")"
    fi
  fi
  [ "$LOCK_TRY" -lt 3 ] || lock_blind "nao consegui assumir o lock $LOCK ($LOCK_WHY)"
done
[ "$LOCK_TOOK" = 1 ] && log "lock velho (> 15 min: execucao que morreu) retomado"
trap 'rmdir "$LOCK" 2>/dev/null' EXIT

# ---------------------------------------------------------------- execução com prazo
# run_bounded <segundos> <comando...>: stdout em RB_OUT, 1ª linha do stderr em RB_ERR, rc em RB_RC
# (124 = estourou o prazo). Sem `timeout` do coreutils: o PATH do launchd não o tem.
RB_OUT=""; RB_ERR=""; RB_RC=0
run_bounded() {
  local secs="$1"; shift
  local of="$STATE_DIR/rb.$$" pid w
  RB_OUT=""; RB_ERR=""; RB_RC=125
  rm -f "$of.out" "$of.err" "$of.to"
  # se nem o arquivo de captura existe, não há leitura: falha (rc 125), nunca "vazio"
  : > "$of.out" 2>/dev/null || return 0
  "$@" </dev/null >"$of.out" 2>"$of.err" &
  pid=$!
  # o vigia só marca "estourou" se o comando AINDA estiver vivo ao fim do prazo; matar o sleep do vigia
  # (limpeza abaixo) faz ele acordar cedo, e sem esse kill -0 isso virava um 124 falso sob carga
  ( sleep "$secs"; kill -0 "$pid" 2>/dev/null || exit 0
    : > "$of.to"; kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  w=$!
  wait "$pid" 2>/dev/null; RB_RC=$?
  pkill -P "$w" 2>/dev/null; kill "$w" 2>/dev/null; wait "$w" 2>/dev/null
  [ -e "$of.to" ] && RB_RC=124
  RB_OUT=$(cat "$of.out" 2>/dev/null)
  RB_ERR=$(head -n1 "$of.err" 2>/dev/null)
  rm -f "$of.out" "$of.err" "$of.to"
  return 0
}

# ifconfig + rota padrão numa chamada só; `exit 0` no fim: rc != 0 só quer dizer "o ssh/sh falhou"
PROBE_SCRIPT="echo '##ifconfig'; ifconfig $WIRED_IF 2>&1; echo '##route'; route -n get default 2>&1; exit 0"
# roda no processo em segundo plano; `exec` faz o kill do prazo atingir o ssh de verdade
runner_default() {
  local m="$1" op="$2" cmd
  case "$op" in
    probe)   cmd="$PROBE_SCRIPT" ;;
    quality) cmd="networkQuality -s -c" ;;
    *) return 2 ;;
  esac
  case "$m" in
    mini64) exec sh -c "$cmd" ;;
    mini16) exec ssh -n -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 "$SSH_TARGET_MINI16" "$cmd" ;;
    *) echo "maquina sem runner: $m" >&2; return 2 ;;
  esac
}
run_op() { # <maquina> <probe|quality> <segundos>
  local ov
  eval "ov=\${NETWATCH_RUNNER_$(printf '%s' "$1" | tr 'a-z' 'A-Z'):-}"
  if [ -n "$ov" ]; then run_bounded "$3" $ov "$2"; else run_bounded "$3" runner_default "$1" "$2"; fi
}

# ---------------------------------------------------------------- aviso
# ttl <rotulo> <condicao> → título do aviso. UM título por condição e máquina: o notify descarta o push cujo TÍTULO já saiu
# há < 30 min, mesmo com texto diferente (queda e "normalizada" 7 min depois, com o mesmo título, a "normalizada" sumia).
ttl() { echo "Rede $1: $2"; }
cat_title() { # <cat> → condição, para o título do aviso de queda
  case "$1" in lento) echo "cabo lento" ;; inativo) echo "cabo sem link" ;; wifi) echo "saindo pelo Wi-Fi" ;; semrota) echo "sem internet" ;; *) echo "estado $1" ;; esac
}
# send <titulo> <mensagem> <prioridade> → 0 = ENTREGUE | 1 = NÃO entregue (o chamador só baixa o "devido" com 0).
# NOTIFY_FORCE_PUSH: sem ele, texto livre cai no digest (silencioso, não vibra). NOTIFY_STRICT_EXIT=1: sem ele o notify sai 0 em todo
# caminho que não empurrou, e 0 viraria "entregue" sem prova (mesma classe dos irmãos: disk-recovery-ladder, hetzner-audit-daily...).
# Com o strict (scripts/notify, policy_exit): 0 = push entregue · 10 = segurado até as 7h (silêncio 22h-7h; fica no history.db e o
# flush das 7h empurra: não se perde) · 11 = dedup: só vale como entregue se for o MESMO texto ("Deduped (identical"), pois "mesmo
# assunto, texto outro" NÃO empurrou · 12 digest/teto de pushes/h · 13 autodispatch · 14 dropado · 1 transporte · 124 prazo = NÃO.
send() {
  run_bounded 30 env NOTIFY_STRICT_EXIT=1 NOTIFY_FORCE_PUSH=1 "$NOTIFY" -t "$1" -p "$3" "$2"
  local rc="$RB_RC" why=""
  case "$rc" in
    0)  log "aviso enviado (p$3): $1 — $2"; return 0 ;;
    10) log "aviso segurado ate as 7h (silencio 22h-7h; o flush das 7h empurra; conta como entregue) (p$3): $1 — $2"; return 0 ;;
    11) case "$RB_OUT" in
          *"Deduped (identical push"*) log "aviso ja tinha saido (mesmo titulo e texto ha < 30 min; conta como entregue) (p$3): $1 — $2"; return 0 ;;
        esac
        why="mesmo titulo saiu ha < 30 min e o texto e outro: nao empurrou" ;;
    12) why="digest ou teto de pushes por hora: nao empurrou" ;;
    13) why="virou bead (autodispatch): nao empurrou" ;;
    14) why="dropado: nao empurrou" ;;
    124) why="prazo estourado: nao da para saber se saiu" ;;
  esac
  log "aviso FALHOU (rc $rc${why:+; $why}; $(oneline "$RB_ERR")): $1 — $2"
  return 1
}

# ---------------------------------------------------------------- leitura
# speed_of <media> → Mbps inteiro; vazio se ilegível. 1000baseT, 100baseTX, 2500Base-T, 10Gbase-T
speed_of() {
  local m n
  m=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
  case "$m" in
    [0-9]*gbase*) n=${m%%g*}; isnum "$n" && echo $((n * 1000)) ;;
    [0-9]*base*)  n=${m%%base*}; isnum "$n" && echo "$n" ;;
  esac
  return 0
}

# parse_probe <saida>: define R_KIND (good|unk), R_KEY ("status|media|interface-da-rota") e R_WHY
R_KIND=unk; R_KEY=""; R_WHY=""
parse_probe() {
  local out="$1" ifc rt st media rif speed
  R_KIND=unk; R_KEY=""; R_WHY=""
  case "$out" in *"##ifconfig"*"##route"*) ;; *) R_WHY="saida incompleta"; return 0;; esac
  ifc=$(printf '%s\n' "$out" | sed -n '/^##ifconfig$/,/^##route$/p')
  rt=$(printf '%s\n' "$out" | sed -n '/^##route$/,$p')
  st=$(printf '%s\n' "$ifc" | sed -n 's/^[[:space:]]*status:[[:space:]]*//p' | head -n1)
  case "$st" in
    active|inactive) ;;
    *) R_WHY="status de $WIRED_IF ilegivel ($(oneline "$(printf '%s\n' "$ifc" | sed -n '2p')"))"; return 0 ;;
  esac
  media=$(printf '%s\n' "$ifc" | sed -n 's/^[[:space:]]*media:.*(\([^ )]*\).*/\1/p' | head -n1)
  if [ "$st" = active ]; then
    # vazio/ilegível com link ativo → não-sei (nunca "100 Mbps" nem "1000 Mbps" por chute)
    speed=$(speed_of "$media")
    if [ -z "$speed" ]; then R_WHY="media de $WIRED_IF ilegivel ($(oneline "$media"))"; return 0; fi
  fi
  rif=$(printf '%s\n' "$rt" | sed -n 's/^[[:space:]]*interface:[[:space:]]*//p' | head -n1)
  if [ -z "$rif" ]; then
    # o route respondeu "not in table" = não há rota padrão (estado real); qualquer outra coisa = não-sei
    case "$rt" in *"not in table"*) rif="nenhuma" ;; *) R_WHY="rota padrao ilegivel"; return 0 ;; esac
  fi
  case "$rif" in *[!A-Za-z0-9]*) R_WHY="interface da rota ilegivel ($(oneline "$rif"))"; return 0;; esac
  R_KIND=good; R_KEY="$st|${media:-none}|$rif"
}

# cat_of <chave> → ok | lento | inativo | wifi | semrota (precedência: inativo > semrota > wifi > lento)
cat_of() {
  local k="$1" st rest media rif speed
  st=${k%%|*}; rest=${k#*|}; media=${rest%%|*}; rif=${rest#*|}
  if [ "$st" = inactive ]; then echo inativo; return; fi
  if [ "$rif" = nenhuma ]; then echo semrota; return; fi
  if [ "$rif" != "$WIRED_IF" ]; then echo wifi; return; fi
  speed=$(speed_of "$media")
  # sem velocidade legível só chega aqui por chave antiga/torta: não acusa "lento" por chute
  if [ -n "$speed" ] && [ "$speed" -lt 1000 ]; then echo lento; else echo ok; fi
}
desc_of() { # <chave> → "en0 active 1000baseT, rota por en0"
  local k="$1" st rest media rif
  st=${k%%|*}; rest=${k#*|}; media=${rest%%|*}; rif=${rest#*|}
  echo "$WIRED_IF $st $media, rota por $rif"
}

# ---------------------------------------------------------------- estado guardado (por máquina)
S_reading=""; S_key=""; S_cat=""; S_cat_since=""; S_alert_cat=""; S_alert_start=""; S_unk_since=""; S_unk_alerted=""
# owed_*: o aviso de queda JÁ era devido (o estado ruim passou de BAD_AFTER) e o notify não conseguiu entregar. Fica até
# alguém avisar o Athos (o aviso de queda, ou o de "normalizada", ou o de recuperação): falha em avisar não é "não era para avisar".
S_owed_cat=""; S_owed_start=""
# st_load <maquina> → 0 lido | 1 ausente (1ª vez) | 2 existe e não deu para ler, ou está vazio/truncado (não mexe em nada)
st_load() {
  local f="$STATE_DIR/$1.state" k v
  S_reading=""; S_key=""; S_cat=""; S_cat_since=""; S_alert_cat=""; S_alert_start=""; S_unk_since=""; S_unk_alerted=""
  S_owed_cat=""; S_owed_start=""
  [ -e "$f" ] || return 1
  { [ -r "$f" ] && [ -w "$f" ]; } || return 2
  # existe e está vazio: o st_save nunca grava arquivo vazio (tmp + mv), então isto é estado corrompido/truncado, não "1ª vez": não-sei
  [ -s "$f" ] || return 2
  while IFS='=' read -r k v; do
    case "$k" in
      reading|key|cat|cat_since|alert_cat|alert_start|unk_since|unk_alerted|owed_cat|owed_start) printf -v "S_$k" '%s' "$v" ;;
    esac
  done < "$f" || return 2
  # campos numéricos tortos = estado ilegível (nunca "reinicia o relógio" por um valor estranho)
  local n
  for n in "$S_cat_since" "$S_alert_start" "$S_unk_since" "$S_owed_start"; do
    if [ -n "$n" ] && ! isnum "$n"; then return 2; fi
  done
  return 0
}
st_save() { # <maquina>; falha em gravar é dita no log e não derruba nada
  local f="$STATE_DIR/$1.state"
  { printf 'reading=%s\n' "$S_reading"; printf 'key=%s\n' "$S_key"; printf 'cat=%s\n' "$S_cat"
    printf 'cat_since=%s\n' "$S_cat_since"; printf 'alert_cat=%s\n' "$S_alert_cat"
    printf 'alert_start=%s\n' "$S_alert_start"; printf 'unk_since=%s\n' "$S_unk_since"
    printf 'unk_alerted=%s\n' "$S_unk_alerted"; printf 'owed_cat=%s\n' "$S_owed_cat"; printf 'owed_start=%s\n' "$S_owed_start"; } > "$f.tmp" && mv -f "$f.tmp" "$f" \
    || log "$1: nao consegui gravar o estado"
}

bad_msg() { # <label> <cat> <chave> <desde-epoch>
  local label="$1" cat="$2" k="$3" since="$4" rest media rif mins hm
  rest=${k#*|}; media=${rest%%|*}; rif=${rest#*|}
  hm=$(dfmt "$since" '+%H:%M'); mins=$(( (NOW - since) / 60 ))
  case "$cat" in
    lento)   echo "Rede do $label: o cabo ($WIRED_IF) negociou só $(speed_of "$media") Mbps ($media) desde $hm (há $mins min); o normal é 1000. Conferir cabo/porta do roteador." ;;
    inativo) if [ "$rif" = nenhuma ]; then echo "Rede do $label: cabo sem link ($WIRED_IF inativo) e sem rota padrão desde $hm (há $mins min). Conferir cabo/porta do roteador."
             else echo "Rede do $label: cabo sem link ($WIRED_IF inativo) desde $hm (há $mins min); rota padrão por $rif. Conferir cabo/porta do roteador."; fi ;;
    wifi)    echo "Rede do $label: saindo pelo Wi-Fi ($rif) em vez do cabo ($WIRED_IF) desde $hm (há $mins min)." ;;
    semrota) echo "Rede do $label: sem rota padrão (sem internet) desde $hm (há $mins min)." ;;
    *)       echo "Rede do $label: estado $cat desde $hm (há $mins min)." ;;
  esac
}

cat_phrase() { # <cat> → o que ficou, em uma frase (aviso depois da volta)
  case "$1" in
    lento)   echo "com o cabo em velocidade baixa" ;;
    inativo) echo "com o cabo sem link" ;;
    wifi)    echo "saindo pelo Wi-Fi em vez do cabo" ;;
    semrota) echo "sem internet" ;;
    *)       echo "em estado $1" ;;
  esac
}

# Estado guardado ilegível (st_load rc 2) deixa a máquina SEM leitura e SEM aviso, e nada o conserta sozinho. O relógio dessa cegueira mora num
# arquivo À PARTE ($m.blind: since + alerted), porque o estado está ilegível. Há UNK_AFTER (30 min) → UM aviso; leitura de volta → UM aviso de
# "voltou". Se o relógio não puder ser lido ou gravado, o log diz a cada passada e o aviso pode atrasar (o relógio recomeça); só a ENTREGA marca alerted=1.
blind_tick() { # <maquina> <rotulo>
  local m="$1" label="$2" f="$STATE_DIR/$1.blind" since="" alerted="" k v
  if [ -e "$f" ]; then
    # vazio → relógio começa agora; falhou (sem leitura) → dito no log e o relógio recomeça (o aviso atrasa; a falha fica visível a cada passada)
    while IFS='=' read -r k v; do case "$k" in since) since="$v";; alerted) alerted="$v";; esac; done < "$f" || log "$m: nao consegui ler o relogio do estado ilegivel ($f)"
  fi
  isnum "$since" || since="$NOW"
  if [ "$alerted" != 1 ] && [ $((NOW - since)) -ge "$UNK_AFTER" ]; then
    if send "$(ttl "$label" "estado ilegivel")" "Rede do $label: o arquivo de estado do vigia está ilegível há $(( (NOW - since) / 60 )) min; sem ele o vigia não lê nem avisa essa máquina. Apagar $STATE_DIR/$m.state (é refeito sozinho) ou chamar o Mayor." 4; then
      alerted=1
    fi
  fi
  { printf 'since=%s\nalerted=%s\n' "$since" "${alerted:-0}"; } > "$f.tmp" && mv -f "$f.tmp" "$f" || log "$m: nao consegui gravar o relogio do estado ilegivel ($f)"
}
blind_clear() { # <maquina> <rotulo>: o estado voltou a ser legível (ou nunca esteve ilegível)
  local m="$1" label="$2" f="$STATE_DIR/$1.blind" alerted=""
  [ -e "$f" ] || return 0
  # vazio (sem a linha alerted=) → nada foi avisado: só apaga o relógio; falhou (sed sem leitura) → dito no log e o relógio fica para a próxima passada
  alerted=$(sed -n 's/^alerted=//p' "$f") || { log "$m: nao consegui ler o relogio do estado ilegivel ($f)"; return 0; }
  alerted=${alerted%%$'\n'*}
  if [ "$alerted" = 1 ]; then
    # o "voltou" é devido: só some o relógio quando ele sai (senão a próxima passada tenta de novo)
    send "$(ttl "$label" "estado voltou")" "Rede do $label: o estado do vigia voltou a ser legível; a leitura desta máquina foi retomada." 3 || return 0
  fi
  rm -f "$f" && log "$m: estado guardado legivel de novo" || log "$m: nao consegui apagar o relogio do estado ilegivel ($f)"
}

# ---------------------------------------------------------------- uma máquina
check_machine() {
  local m="$1" label lrc cat age
  label=$(mlabel "$m")
  R_KIND=unk
  st_load "$m"; lrc=$?
  if [ "$lrc" -eq 2 ]; then
    log "$m: nao-sei (estado guardado ilegivel; esta leitura nao altera nada)"
    blind_tick "$m" "$label"
    return 0
  fi
  blind_clear "$m" "$label"

  run_op "$m" probe "$PROBE_SECS"
  if [ "$RB_RC" -ne 0 ]; then
    R_KIND=unk; R_WHY="leitura falhou (rc $RB_RC; $(oneline "$RB_ERR"))"
  else
    parse_probe "$RB_OUT"
  fi

  if [ "$R_KIND" = unk ]; then
    local reading="nao-sei:$(oneline "$R_WHY")"
    # muda o MOTIVO ou entra em não-sei → 1 linha; o mesmo motivo de novo não repete
    [ "$reading" != "$S_reading" ] && log "$m: nao-sei — $R_WHY (estado bom anterior mantido: ${S_key:-nenhum})"
    S_reading="$reading"
    [ -z "$S_unk_since" ] && S_unk_since="$NOW"
    if [ -z "$S_unk_alerted" ] || [ "$S_unk_alerted" != 1 ]; then
      if [ $((NOW - S_unk_since)) -ge "$UNK_AFTER" ]; then
        if send "$(ttl "$label" "sem leitura")" "Rede do $label: sem leitura há $(( (NOW - S_unk_since) / 60 )) min ($(oneline "$R_WHY")). Não dá para saber se a ligação está boa." 4; then
          S_unk_alerted=1
        fi
      fi
    fi
    st_save "$m"
    return 0
  fi

  # ---- leitura boa
  cat=$(cat_of "$R_KEY")
  if [ -z "$S_key" ]; then
    log "$m: inicio [$cat] $(desc_of "$R_KEY")"
  elif [ "$S_key" != "$R_KEY" ]; then
    log "$m: MUDOU [$(cat_of "$S_key") -> $cat] $(desc_of "$S_key") -> $(desc_of "$R_KEY")"
  elif [ "${S_reading#nao-sei:}" != "$S_reading" ]; then
    log "$m: leitura voltou [$cat] igual a antes ($(desc_of "$R_KEY"))"
  fi
  S_key="$R_KEY"; S_reading="$R_KEY"
  S_unk_since=""
  if [ "$S_unk_alerted" = 1 ]; then
    send "$(ttl "$label" "leitura voltou")" "Rede do $label: a leitura voltou (agora: $cat, $(desc_of "$R_KEY"))." 3 && S_unk_alerted=""
  fi

  # relógio da categoria: reinicia só quando a categoria muda (não por não-sei, não por mudança de detalhe)
  if [ "$cat" != "$S_cat" ]; then S_cat="$cat"; S_cat_since="$NOW"; fi
  isnum "$S_cat_since" || S_cat_since="$NOW"
  age=$((NOW - S_cat_since))

  if [ "$cat" != ok ]; then
    if [ "$age" -ge "$BAD_AFTER" ] && [ "$S_alert_cat" != "$cat" ]; then
      # a partir daqui o aviso é DEVIDO; só a entrega (send() devolve 0: push, segurado até as 7h ou texto idêntico já enviado) o baixa. Com a internet fora o notify costuma falhar
      # junto: o devido sobrevive até depois da volta (ramo abaixo), em vez de virar "nada aconteceu".
      # A janela guardada é a da fase ruim em curso: se a categoria mudou (lento → sem rota), recomeça nela, para a frase e a hora do aviso casarem.
      if [ "$S_owed_cat" != "$cat" ] || ! isnum "$S_owed_start"; then S_owed_start="$S_cat_since"; fi
      S_owed_cat="$cat"
      if send "$(ttl "$label" "$(cat_title "$cat")")" "$(bad_msg "$label" "$cat" "$R_KEY" "$S_cat_since")" 4; then
        [ -z "$S_alert_start" ] && S_alert_start="$S_cat_since"
        S_alert_cat="$cat"; S_owed_cat=""; S_owed_start=""
      fi
    fi
  elif [ -n "$S_alert_cat" ] && [ "$age" -ge "$NORMAL_AFTER" ]; then
    local from=""; [ -n "$S_alert_start" ] && from=" (ruim das $(dfmt "$S_alert_start" '+%H:%M') às $(dfmt "$S_cat_since" '+%H:%M'))"
    if send "$(ttl "$label" "normalizada")" "Rede do $label normalizada: $(desc_of "$R_KEY")$from." 3; then
      S_alert_cat=""; S_alert_start=""; S_owed_cat=""; S_owed_start=""     # a janela ruim já foi dita nesta mensagem
    fi
  elif [ -n "$S_owed_cat" ] && [ "$age" -ge "$NORMAL_AFTER" ]; then
    # o aviso de queda nunca chegou ao Athos (canal fora junto com a rede): UMA mensagem depois da volta, com a janela
    if send "$(ttl "$label" "queda sem aviso")" "Rede do $label: ficou $(cat_phrase "$S_owed_cat") das $(dfmt "${S_owed_start:-$S_cat_since}" '+%H:%M') às $(dfmt "$S_cat_since" '+%H:%M') e o aviso não saiu na hora (o notify não entregou: canal fora, teto ou título repetido); já voltou ao normal ($(desc_of "$R_KEY"))." 4; then
      S_owed_cat=""; S_owed_start=""
    fi
  fi
  st_save "$m"
}

# ---------------------------------------------------------------- medição diária
# Histórico por máquina (só se acrescenta), uma linha por fato:
#   epoch<TAB>dia<TAB>dl_mbps<TAB>ul_mbps<TAB>ok<TAB>low(0|1)<TAB>mediana_dl<TAB>mediana_ul   uma medição boa (medianas "-" = sem base)
#   epoch<TAB>dia<TAB>-<TAB>-<TAB>falhou<TAB>0                                                uma tentativa sem resultado
#   epoch<TAB>dia<TAB>-<TAB>-<TAB>avisado<TAB>1                                               o aviso foi ENTREGUE (send() = 0) para o período baixo em curso
# Aviso DEVIDO = a última medição boa é baixa e não há "avisado" depois do início desse período baixo (dias baixos seguidos = 1 período).
# Só a entrega baixa o devido: "tentei avisar e o notify falhou" nunca vira "já avisei".
quality_notify_pending() { # <maquina> <rotulo> <historico>
  local m="$1" label="$2" hist="$3" st l t dl ul md mu tail
  # vazio (nenhuma medição boa) → l=0, nada devido; falhou (awk/histórico ilegível) → não avisa e diz no log (inerte, nunca "avisado")
  st=$(awk -F'\t' '
    $5 == "ok"      { if ($6 != 1) t = 0; l = $6; dl = $3; ul = $4; md = $7; mu = $8 }
    $5 == "avisado" { t = 1 }
    END { printf "%d %d %s %s %s %s\n", l + 0, t + 0, (dl == "" ? "-" : dl), (ul == "" ? "-" : ul), (md == "" ? "-" : md), (mu == "" ? "-" : mu) }' "$hist") \
    && [ -n "$st" ] || { log "$m: qualidade nao-sei (nao consegui ler o historico para avisar)"; return 0; }
  read -r l t dl ul md mu <<< "$st"
  [ "$l" = 1 ] && [ "$t" = 0 ] || return 0
  # medição "baixa" sem números legíveis não vira texto com número inventado
  if ! isnum "$dl" || ! isnum "$ul"; then log "$m: qualidade nao-sei (linha baixa sem numeros legiveis; sem aviso)"; return 0; fi
  tail=""; if isnum "$md" && isnum "$mu"; then tail=" ($md/$mu)"; fi
  if send "$(ttl "$label" "teste diário")" "Teste diário do $label: $dl Mbps de download e $ul de upload, abaixo de ${QUALITY_RATIO_PCT}% da mediana dos últimos 7 dias${tail}." 4; then
    # marcador DEPOIS da entrega; se não gravar (disco cheio), o aviso se repete a cada passada até gravar: barulho, nunca silêncio
    printf '%s\t%s\t-\t-\tavisado\t1\n' "$NOW" "$(dfmt "$NOW" '+%Y-%m-%d')" >> "$hist" \
      || log "$m: qualidade: aviso entregue mas nao consegui gravar o marcador (pode se repetir)"
  fi
  return 0
}

quality_machine() {
  local m="$1" label hist day hhmm n_ok n_fail rc dl ul dlm ulm base mdl mul low
  [ "$R_KIND" = good ] || return 0        # sem leitura boa agora o teste só gastaria tentativa
  label=$(mlabel "$m")
  day=$(dfmt "$NOW" '+%Y-%m-%d'); hhmm=$(dfmt "$NOW" '+%H%M')
  [ $((10#$hhmm)) -ge $((10#$QUALITY_AFTER)) ] || return 0
  hist="$STATE_DIR/quality-$m.tsv"
  # ausente → cria vazio (1ª vez); existe e ilegível → não-sei: não roda e não regrava
  if [ ! -e "$hist" ]; then : > "$hist" 2>/dev/null || { log "$m: qualidade nao-sei (nao consegui criar o historico)"; return 0; }; fi
  if [ ! -r "$hist" ] || [ ! -w "$hist" ]; then log "$m: qualidade nao-sei (historico ilegivel)"; return 0; fi
  # vazio (nenhuma medição boa hoje) → 0 e o teste roda; falhou (awk/histórico ilegível) → não-sei: não roda e não grava
  n_ok=$(awk -F'\t' -v d="$day" '$2==d && $5=="ok"{n++} END{print n+0}' "$hist") || { log "$m: qualidade nao-sei (historico ilegivel)"; return 0; }
  if [ "$n_ok" -ge 1 ]; then quality_notify_pending "$m" "$label" "$hist"; return 0; fi   # já mediu hoje; entrega o aviso que ficou devido
  # vazio (nenhuma tentativa falha hoje) → 0 e tenta; falhou (awk) ou saída não numérica → não-sei: não roda e não grava
  n_fail=$(awk -F'\t' -v d="$day" '$2==d && $5=="falhou"{n++} END{print n+0}' "$hist") && isnum "$n_fail" \
    || { log "$m: qualidade nao-sei (nao consegui contar as tentativas de hoje)"; return 0; }
  [ "$n_fail" -ge "$QUALITY_TRIES" ] && return 0

  run_op "$m" quality "$QUALITY_SECS"
  rc=$RB_RC
  # dl/ul: vazio (JSON sem a chave ou saída de erro) → cai em "falhou" logo abaixo, nunca em "0 Mbps"; falhou (sed) → vazio, idem
  dl=$(printf '%s\n' "$RB_OUT" | sed -n 's/.*"dl_throughput"[[:space:]]*:[[:space:]]*\([0-9.]*\).*/\1/p' | head -n1)
  ul=$(printf '%s\n' "$RB_OUT" | sed -n 's/.*"ul_throughput"[[:space:]]*:[[:space:]]*\([0-9.]*\).*/\1/p' | head -n1)
  dlm=""; ulm=""
  [ -n "$dl" ] && dlm=$(awk -v v="$dl" 'BEGIN{printf "%.0f", v/1000000}')
  [ -n "$ul" ] && ulm=$(awk -v v="$ul" 'BEGIN{printf "%.0f", v/1000000}')
  if [ "$rc" -ne 0 ] || ! isnum "$dlm" || ! isnum "$ulm" || [ "$dlm" -le 0 ] || [ "$ulm" -le 0 ]; then
    printf '%s\t%s\t-\t-\tfalhou\t0\n' "$NOW" "$day" >> "$hist" || log "$m: qualidade nao-sei (nao consegui gravar o historico)"
    log "$m: qualidade FALHOU (tentativa $((n_fail + 1))/$QUALITY_TRIES; rc $rc; $(oneline "$RB_ERR"))"
    return 0
  fi

  # mediana dos últimos 7 dias (só medições boas, não marcadas como baixas, e não a de hoje)
  # vazio/"sem-base" (menos de QUALITY_MIN_SAMPLES medições boas em 7 dias) → grava low=0 sem base e nunca avisa; falhou (awk) → não-sei: descarta a medição (abaixo)
  base=$(awk -F'\t' -v now="$NOW" -v day="$day" -v minn="$QUALITY_MIN_SAMPLES" '
    function med(a, n,   i, j, t) {
      for (i = 1; i < n; i++) for (j = i + 1; j <= n; j++) if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
      return (n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2
    }
    $5 == "ok" && $6 == 0 && $2 != day && $1 >= now - 604800 { n++; d[n] = $3; u[n] = $4 }
    END { if (n < minn) { print "sem-base"; exit } printf "%.0f %.0f\n", med(d, n), med(u, n) }' "$hist") && [ -n "$base" ] || base="nao-sei"
  # falhou/saída vazia (o awk SEMPRE imprime "sem-base" ou "<dl> <ul>") → NÃO-SEI: não vira "sem base" (que grava low=0 e zera o marcador "avisado" do
  # período baixo). Conta como tentativa sem resultado (no máx. QUALITY_TRIES por dia) e diz no log; nada é julgado nem avisado.
  if [ "$base" = "nao-sei" ]; then
    printf '%s\t%s\t-\t-\tfalhou\t0\n' "$NOW" "$day" >> "$hist" || log "$m: qualidade nao-sei (nao consegui gravar o historico)"
    log "$m: qualidade nao-sei (nao consegui calcular a mediana de 7 dias; medicao dl=$dlm ul=$ulm descartada, tentativa $((n_fail + 1))/$QUALITY_TRIES)"
    return 0
  fi
  low=0
  if [ "$base" = "sem-base" ]; then
    mdl=""; mul=""
  else
    mdl=${base% *}; mul=${base#* }
    low=$(awk -v dl="$dlm" -v ul="$ulm" -v md="$mdl" -v mu="$mul" -v r="$QUALITY_RATIO_PCT" 'BEGIN{print ((dl * 100 < md * r) || (ul * 100 < mu * r)) ? 1 : 0}') || low=""
    # falhou ou saída que não é 0/1 → NÃO-SEI: não vira "normal" (que gravaria uma linha ok não-baixa e zeraria o marcador "avisado").
    # Conta como tentativa sem resultado, sem linha ok, e diz no log.
    case "$low" in 0|1) ;; *)
      printf '%s\t%s\t-\t-\tfalhou\t0\n' "$NOW" "$day" >> "$hist" || log "$m: qualidade nao-sei (nao consegui gravar o historico)"
      log "$m: qualidade nao-sei (nao consegui julgar a medicao dl=$dlm ul=$ulm contra a mediana; descartada, tentativa $((n_fail + 1))/$QUALITY_TRIES)"
      return 0;;
    esac
  fi
  # grava a medição ANTES de avisar: se não deu para gravar, não avisa (a próxima passada refaria o teste e repetiria o aviso).
  # O aviso é decidido a partir do histórico (quality_notify_pending), com as medianas na linha para uma reentrega citar os mesmos números.
  if ! printf '%s\t%s\t%s\t%s\tok\t%s\t%s\t%s\n' "$NOW" "$day" "$dlm" "$ulm" "$low" "${mdl:--}" "${mul:--}" >> "$hist"; then
    log "$m: qualidade nao-sei (nao consegui gravar o historico; sem aviso)"
    return 0
  fi
  if [ -z "$mdl" ]; then
    log "$m: qualidade dl=$dlm ul=$ulm Mbps (sem base: menos de $QUALITY_MIN_SAMPLES medicoes nos ultimos 7 dias)"
  else
    log "$m: qualidade dl=$dlm ul=$ulm Mbps (mediana 7d: dl $mdl ul $mul; limite ${QUALITY_RATIO_PCT}%; $( [ "$low" = 1 ] && echo BAIXA || echo normal ))"
  fi
  quality_notify_pending "$m" "$label" "$hist"
}

for m in $MACHINES; do
  case "$m" in ""|*[!a-z0-9]*) log "maquina invalida em NETWATCH_MACHINES: $m"; continue;; esac
  check_machine "$m"
  quality_machine "$m"
done
exit 0
