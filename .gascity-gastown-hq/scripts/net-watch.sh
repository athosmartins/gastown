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

# instância única (mkdir é atômico). Lock velho (> 15 min = uma execução que morreu) é retomado.
LOCK="$STATE_DIR/lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  # vazio → lock recente: sai sem trabalhar; falhou → igual (inerte: nunca rouba lock que não deu para medir)
  if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +15 2>/dev/null)" ]; then
    rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0
  else
    NOTE="$STATE_DIR/lock-noted"
    # vazio/falhou → sem nota recente: registra (é só uma linha de log, no máx. 1x a cada 5 min)
    if [ -z "$(find "$NOTE" -maxdepth 0 -mmin -5 2>/dev/null)" ]; then
      log "lock ativo: outra execucao em andamento (ou morta ha < 15 min); esta saiu sem ler"
      : > "$NOTE" 2>/dev/null
    fi
    exit 0
  fi
fi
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
# send <titulo> <mensagem> <prioridade> → 0 se o notify saiu 0. NOTIFY_FORCE_PUSH: sem ele, texto
# livre cai no digest (entrega silenciosa, não vibra) e o Athos não vê.
send() {
  run_bounded 30 env NOTIFY_FORCE_PUSH=1 "$NOTIFY" -t "$1" -p "$3" "$2"
  if [ "$RB_RC" -eq 0 ]; then log "aviso enviado (p$3): $1 — $2"; return 0; fi
  log "aviso FALHOU (rc $RB_RC; $(oneline "$RB_ERR")): $1 — $2"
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
# st_load <maquina> → 0 lido | 1 vazio/ausente (1ª vez) | 2 existe e não deu para ler (não mexe em nada)
st_load() {
  local f="$STATE_DIR/$1.state" k v
  S_reading=""; S_key=""; S_cat=""; S_cat_since=""; S_alert_cat=""; S_alert_start=""; S_unk_since=""; S_unk_alerted=""
  [ -e "$f" ] || return 1
  { [ -r "$f" ] && [ -w "$f" ]; } || return 2
  [ -s "$f" ] || return 1
  while IFS='=' read -r k v; do
    case "$k" in
      reading|key|cat|cat_since|alert_cat|alert_start|unk_since|unk_alerted) printf -v "S_$k" '%s' "$v" ;;
    esac
  done < "$f" || return 2
  # campos numéricos tortos = estado ilegível (nunca "reinicia o relógio" por um valor estranho)
  local n
  for n in "$S_cat_since" "$S_alert_start" "$S_unk_since"; do
    if [ -n "$n" ] && ! isnum "$n"; then return 2; fi
  done
  return 0
}
st_save() { # <maquina>; falha em gravar é dita no log e não derruba nada
  local f="$STATE_DIR/$1.state"
  { printf 'reading=%s\n' "$S_reading"; printf 'key=%s\n' "$S_key"; printf 'cat=%s\n' "$S_cat"
    printf 'cat_since=%s\n' "$S_cat_since"; printf 'alert_cat=%s\n' "$S_alert_cat"
    printf 'alert_start=%s\n' "$S_alert_start"; printf 'unk_since=%s\n' "$S_unk_since"
    printf 'unk_alerted=%s\n' "$S_unk_alerted"; } > "$f.tmp" && mv -f "$f.tmp" "$f" \
    || log "$1: nao consegui gravar o estado"
}

bad_msg() { # <label> <cat> <chave> <desde-epoch>
  local label="$1" cat="$2" k="$3" since="$4" rest media rif mins hm
  rest=${k#*|}; media=${rest%%|*}; rif=${rest#*|}
  hm=$(dfmt "$since" '+%H:%M'); mins=$(( (NOW - since) / 60 ))
  case "$cat" in
    lento)   echo "Rede do $label: o cabo ($WIRED_IF) negociou só $(speed_of "$media") Mbps ($media) desde $hm (há $mins min); o normal é 1000. Conferir cabo/porta do roteador." ;;
    inativo) echo "Rede do $label: cabo sem link ($WIRED_IF inativo) desde $hm (há $mins min); rota padrão por $rif. Conferir cabo/porta do roteador." ;;
    wifi)    echo "Rede do $label: saindo pelo Wi-Fi ($rif) em vez do cabo ($WIRED_IF) desde $hm (há $mins min)." ;;
    semrota) echo "Rede do $label: sem rota padrão (sem internet) desde $hm (há $mins min)." ;;
    *)       echo "Rede do $label: estado $cat desde $hm (há $mins min)." ;;
  esac
}

# ---------------------------------------------------------------- uma máquina
check_machine() {
  local m="$1" label lrc cat age
  label=$(mlabel "$m")
  R_KIND=unk
  st_load "$m"; lrc=$?
  if [ "$lrc" -eq 2 ]; then
    log "$m: nao-sei (estado guardado ilegivel; esta leitura nao altera nada)"
    return 0
  fi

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
        if send "Rede $label" "Rede do $label: sem leitura há $(( (NOW - S_unk_since) / 60 )) min ($(oneline "$R_WHY")). Não dá para saber se a ligação está boa." 4; then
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
    send "Rede $label" "Rede do $label: a leitura voltou (agora: $cat, $(desc_of "$R_KEY"))." 3 && S_unk_alerted=""
  fi

  # relógio da categoria: reinicia só quando a categoria muda (não por não-sei, não por mudança de detalhe)
  if [ "$cat" != "$S_cat" ]; then S_cat="$cat"; S_cat_since="$NOW"; fi
  isnum "$S_cat_since" || S_cat_since="$NOW"
  age=$((NOW - S_cat_since))

  if [ "$cat" != ok ]; then
    if [ "$age" -ge "$BAD_AFTER" ] && [ "$S_alert_cat" != "$cat" ]; then
      if send "Rede $label" "$(bad_msg "$label" "$cat" "$R_KEY" "$S_cat_since")" 4; then
        [ -z "$S_alert_start" ] && S_alert_start="$S_cat_since"
        S_alert_cat="$cat"
      fi
    fi
  elif [ -n "$S_alert_cat" ] && [ "$age" -ge "$NORMAL_AFTER" ]; then
    local from=""; [ -n "$S_alert_start" ] && from=" (ruim das $(dfmt "$S_alert_start" '+%H:%M') às $(dfmt "$S_cat_since" '+%H:%M'))"
    if send "Rede $label" "Rede do $label normalizada: $(desc_of "$R_KEY")$from." 3; then
      S_alert_cat=""; S_alert_start=""
    fi
  fi
  st_save "$m"
}

# ---------------------------------------------------------------- medição diária
# Histórico por máquina: epoch<TAB>dia<TAB>dl_mbps<TAB>ul_mbps<TAB>ok|falhou<TAB>low(0|1)
quality_machine() {
  local m="$1" label hist day hhmm n_ok n_fail rc dl ul dlm ulm base mdl mul low prev_low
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
  [ "$n_ok" -ge 1 ] && return 0
  # vazio (nenhuma tentativa falha hoje) → 0 e tenta; o n_ok acima já leu o mesmo arquivo, então aqui não há "falhou" separado
  n_fail=$(awk -F'\t' -v d="$day" '$2==d && $5=="falhou"{n++} END{print n+0}' "$hist")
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
  # vazio/"sem-base" (menos de QUALITY_MIN_SAMPLES medições boas em 7 dias) → não julga e nunca avisa; falhou (awk) → saída vazia → também não julga
  base=$(awk -F'\t' -v now="$NOW" -v day="$day" -v minn="$QUALITY_MIN_SAMPLES" '
    function med(a, n,   i, j, t) {
      for (i = 1; i < n; i++) for (j = i + 1; j <= n; j++) if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
      return (n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2
    }
    $5 == "ok" && $6 == 0 && $2 != day && $1 >= now - 604800 { n++; d[n] = $3; u[n] = $4 }
    END { if (n < minn) { print "sem-base"; exit } printf "%.0f %.0f\n", med(d, n), med(u, n) }' "$hist")
  # vazio (sem medição boa anterior) → 0: a primeira medição baixa avisa; falhou → 0 também (pior caso: 1 aviso a mais, nunca silêncio)
  low=0; prev_low=$(awk -F'\t' '$5=="ok"{l=$6} END{print l+0}' "$hist")
  if [ "$base" = "sem-base" ] || [ -z "$base" ]; then
    mdl=""; mul=""
  else
    mdl=${base% *}; mul=${base#* }
    low=$(awk -v dl="$dlm" -v ul="$ulm" -v md="$mdl" -v mu="$mul" -v r="$QUALITY_RATIO_PCT" 'BEGIN{print ((dl * 100 < md * r) || (ul * 100 < mu * r)) ? 1 : 0}')
  fi
  # grava ANTES de avisar: se não deu para gravar, não avisa (a próxima passada refaria o teste e repetiria o aviso)
  if ! printf '%s\t%s\t%s\t%s\tok\t%s\n' "$NOW" "$day" "$dlm" "$ulm" "$low" >> "$hist"; then
    log "$m: qualidade nao-sei (nao consegui gravar o historico; sem aviso)"
    return 0
  fi
  if [ -z "$mdl" ]; then
    log "$m: qualidade dl=$dlm ul=$ulm Mbps (sem base: menos de $QUALITY_MIN_SAMPLES medicoes nos ultimos 7 dias)"
  else
    log "$m: qualidade dl=$dlm ul=$ulm Mbps (mediana 7d: dl $mdl ul $mul; limite ${QUALITY_RATIO_PCT}%; $( [ "$low" = 1 ] && echo BAIXA || echo normal ))"
  fi
  if [ "$low" = 1 ] && [ "$prev_low" != 1 ]; then
    send "Rede $label" "Teste diário do $label: $dlm Mbps de download e $ulm de upload, abaixo de ${QUALITY_RATIO_PCT}% da mediana dos últimos 7 dias ($mdl/$mul)." 4
  fi
}

for m in $MACHINES; do
  case "$m" in ""|*[!a-z0-9]*) log "maquina invalida em NETWATCH_MACHINES: $m"; continue;; esac
  check_machine "$m"
  quality_machine "$m"
done
exit 0
