#!/usr/bin/env bash
# pilot-dispatcher.nudge-late.selftest.sh — ga-f69xz88 (P0): aviso que estoura (rc=124) numa sessão ABERTA/ACORDADA nesta passada não desfaz o despacho
#
# Contents
#   O que prova · Como roda · Por que o contrato é este
#
# O QUE PROVA: nos três pontos que abrem ou acordam uma sessão do nó e logo a avisam — _pilot_node_first_dispatch (dog do Hetzner/16), _pilot_node_remote_open (WA/PS/MBP/16) e _pilot_kimi_dispatch
#   (faixa Kimi) — um `gc session nudge` cortado pelo prazo (rc=124) com a sessão recém-aberta (`new`) ou recém-acordada (`asleep`) NÃO desfaz nada: a bead fica atribuída ao alias e em andamento, a sessão
#   NÃO é fechada, o disjuntor do nó NÃO recebe falha, e o resultado é «foi ao nó» (aviso atrasado, dito no log). Controles que continuam desfazendo: aviso que FALHA de verdade (rc≠124) numa sessão nova;
#   e o ramo `idle` do gancho WA (sessão que já existia: o aviso é a única entrega, e nunca se fecha uma sessão ociosa).
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num filho sob `set -euo pipefail`, com `gc` e `bd` FALSOS num PATH sem os reais (selftest-sandbox-path.lib.sh). O aviso falso dorme 4 s e o
#   prazo é 1 s: o `timeout` o corta. Os controles de falha REAL (rc=1, o gc falso sai na hora) levam prazo de 30 s (arquivo nudge.timeout da rodada): com o mini a load ~100 um sh falso não sai em 1 s e o corte viraria «aviso atrasado». Variáveis: PILOT_DISPATCHER_PATH
# POR QUE O CONTRATO É ESTE: 69 dos 87 «o aviso falhou (rc=124)» com desfazer do pilot-dispatcher.log (24 h até 15/12) eram do dog do nó primeiro; o aviso padrão (wait-idle) espera a sessão nova ficar ociosa (minutos, com o motor
#   atual) e estoura os 60 s em quase toda sessão recém-aberta. Cada estouro desfazia o despacho, fechava a sessão remota e contava no disjuntor (que abre por 1800 s e vale para todos os nós): os nós
#   ficavam vazios com 80 beads na fila. A bead JÁ está atribuída ao alias antes de a sessão abrir, e o protocolo de início do worker a acha por `bd list --assignee $GC_ALIAS`; o aviso é reforço.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FUNCS=""
for f in gc_json_or_unknown _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing _pilot_session_roster_drop _pilot_node_pick_alias _pilot_node_first_rollback _pilot_node_host_state \
         _pilot_node_first_dispatch _pilot_node_remote_rollback _pilot_node_remote_open _pilot_kimi_pick_alias _pilot_kimi_dispatch; do
  src="$(fn_src "$f")"
  [ -n "$src" ] || { echo "FATAL: $f() not found in $DISPATCHER" >&2; exit 2; }
  FUNCS="$FUNCS
$src"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-nudgelate-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
# gc FALSO: `gc --city C session <sub> ...`. Cada rodada tem a sua pasta ($NL_RUN). list → sessions.json; new|wake|close → ok; nudge dorme nudge.sleep s e sai com nudge.rc (padrão 0). Com --json imprime o
# desfecho `delivered` (o ramo idle do gancho WA só aceita isso).
cat > "$WORK/bin/gc" <<'EOF'
#!/bin/sh
D="${NL_RUN:?}"
echo "gc $*" >> "$D/calls.log"
[ "$1" = "--city" ] && [ "$3" = "session" ] || exit 99
rc() { if [ -f "$D/gc.$1.rc" ]; then cat "$D/gc.$1.rc"; else echo 0; fi; }
case "$4" in
  list) if [ -f "$D/sessions.json" ]; then cat "$D/sessions.json"; else echo '{"sessions":[]}'; fi; exit 0 ;;
  new) r=$(rc new); [ "$r" = 0 ] || exit "$r"; case " $* " in *" --json "*) echo '{"session_id":"s-fake1"}' ;; esac; exit 0 ;;
  wake|close) exit "$(rc "$4")" ;;
  nudge) sleep "$(cat "$D/nudge.sleep" 2>/dev/null || echo 0)"; r=$(rc nudge)
         if [ "$r" = 0 ]; then case " $* " in *" --json "*) echo '{"ok":true,"outcome":"delivered"}' ;; esac; fi
         exit "$r" ;;
esac
exit 98
EOF
cat > "$WORK/bin/bd" <<'EOF'
#!/bin/sh
D="${NL_RUN:?}"
echo "bd $*" >> "$D/calls.log"
[ "$1" = "-C" ] || exit 99
cur() { if [ -f "$D/bead.assignee" ]; then cat "$D/bead.assignee"; fi; }
case "$3" in
  update)
    shift 4; have_a=0; a_new=""; st=""; have_ifa=0; ifa=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --assignee) have_a=1; a_new="$2"; shift 2 ;;
        --status) st="$2"; shift 2 ;;
        --if-assignee) have_ifa=1; ifa="$2"; shift 2 ;;
        --set-metadata|--unset-metadata) shift 2 ;;
        *) shift ;;
      esac
    done
    if [ "$have_ifa" = 1 ] && [ "$(cur)" != "$ifa" ]; then exit 13; fi
    if [ "$have_a" = 1 ]; then printf '%s' "$a_new" > "$D/bead.assignee"; if [ -n "$st" ]; then printf '%s' "$st" > "$D/bead.status"; fi; fi
    exit 0 ;;
  show) s=open; [ ! -f "$D/bead.status" ] || s=$(cat "$D/bead.status")
        printf '[{"id":"%s","assignee":"%s","status":"%s"}]\n' "$4" "$(cur)" "$s"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/gc" "$WORK/bin/bd"
sandbox_path_init "$WORK" jq date timeout mkdir dirname cat sleep mv rm grep head tail wc tr cut || exit 2

NEW='{"sessions":[]}'
ASLEEP_DOG='{"sessions":[{"alias":"dog-remote-1","template":"dog-remote","state":"asleep","closed":false}]}'
ASLEEP_WA='{"sessions":[{"alias":"wa-worker-remote-1","template":"wa-worker-remote","state":"asleep","closed":false}]}'
ASLEEP_KIMI='{"sessions":[{"alias":"kimi-worker-remote-1","template":"kimi-worker-remote","state":"asleep","closed":false}]}'
IDLE_WA='{"sessions":[{"alias":"wa-worker-remote-1","template":"wa-worker-remote","state":"active","closed":false,"last_active":"2020-01-01T00:00:00Z"}]}'

# prep <tag> <sessions.json> <nudge.sleep> <nudge.rc> <alias da bead> — pasta da rodada, com o host do nó DE PÉ (ga-l5rikzn) e a bead já atribuída (o apply do gancho WA escreve antes)
prep() {
  local run="$WORK/run.$1"; rm -rf "$run"; mkdir -p "$run/city/.gc" "$run/ssh-state/hetzner/lr"; printf '%s' "${NL_TO:-1}" > "$run/nudge.timeout"
  printf '%s' "$2" > "$run/sessions.json"; printf '%s' "$3" > "$run/nudge.sleep"; printf '%s' "$4" > "$run/gc.nudge.rc"; : > "$run/calls.log"; : > "$run/lines.txt"
  printf 'g' > "$run/ssh-state/hetzner/lr/gen"; jq -n --argjson t "$(jq -n 'now - 1')" '{gen:"g", ts:$t, live:[]}' > "$run/ssh-state/hetzner/lr/cache.json"
  if [ -n "${5:-}" ]; then printf '%s' "$5" > "$run/bead.assignee"; echo in_progress > "$run/bead.status"; else echo open > "$run/bead.status"; fi
}
# base <run> — o ambiente comum do filho: PATH falso, prazo do aviso 1 s, disjuntor ESPIÃO (conta falhas e acertos; nunca fechado)
base='
  PATH="$SANDBOX_PATH"; NL_RUN="$run"; export NL_RUN
  log()  { echo "LOG $*" >> "$run/lines.txt"; }
  warn() { echo "WARN $*" >> "$run/lines.txt"; }
  GC_CITY="$run/city"; PILOT_SPAWN_TIMEOUT_SECS=20; PILOT_NODE_NUDGE_TIMEOUT="$(cat "$run/nudge.timeout" 2>/dev/null || echo 1)"; _PILOT_SLOW_SPAWN_SEEN=0; _PSR_JSON=""; _PSR_AT=""; _PSR_FRESH=0
  PILOT_NODE_SSH_STATE_DIR="$run/ssh-state"; export PILOT_NODE_SSH_STATE_DIR
  PILOT_KIMI_TEMPLATE="kimi-worker-remote"; PILOT_KIMI_WA_TEMPLATE="kimi-worker-wa-remote"
  eval "$FUNCS"
  _pilot_node_breaker_open() { return 1; }
  _pilot_node_breaker_fail() { echo "$*" >> "$run/breaker.fail"; }
  _pilot_node_breaker_ok() { echo ok >> "$run/breaker.ok"; }
'
run_dog()  { local run="$WORK/run.$1"; ( set -euo pipefail; eval "$base"; _pilot_node_first_dispatch "story-1" "$run/city" "Título" 3; echo "res=${_PNF_RESULT-?} alias=${_PNF_ALIAS-?}" ) > "$run/out" 2>&1; tail -1 "$run/out"; }
run_wa()   { local run="$WORK/run.$1" idle="${2:-}"; ( set -euo pipefail; eval "$base"; rc=0; _pilot_node_remote_open wa-worker-remote wa-worker-remote-1 wa-1 "$run/city" "Título" pilot.wa_node_alias "$idle" whatsapp_automation || rc=$?; echo "rc=$rc" ) > "$run/out" 2>&1; tail -1 "$run/out"; }
run_kimi() { local run="$WORK/run.$1"; ( set -euo pipefail; eval "$base"; _pilot_kimi_dispatch "ga-k1" "$run/city" "Título"; echo "res=${_PNF_RESULT-?} alias=${_PNF_ALIAS-?}" ) > "$run/out" 2>&1; tail -1 "$run/out"; }
ncalls()     { grep -c -- "$2" "$WORK/run.$1/calls.log" 2>/dev/null || true; }
bead()       { printf '%s|%s' "$(cat "$WORK/run.$1/bead.assignee" 2>/dev/null)" "$(cat "$WORK/run.$1/bead.status" 2>/dev/null)"; }
nbreakfail() { [ -f "$WORK/run.$1/breaker.fail" ] && grep -c . "$WORK/run.$1/breaker.fail" || echo 0; }
logged()     { grep -q -- "$2" "$WORK/run.$1/lines.txt" 2>/dev/null; }

# ── cada ponto, sessão NOVA e sessão ACORDADA: o aviso estoura e o despacho FICA ───────────────────────────────────────────────────────────────────────
check_late() { # <rótulo> <tag> <res> <alias esperado> <bead esperada> <sessão: new|wake> <chamadas new/wake>
  local lbl="$1" t="$2" res="$3" want_alias="$4" want_bead="$5" how="$6"
  [ "$res" = "$want_alias" ] && ok "$lbl: o aviso estourado (rc=124) deixa o despacho de pé ('$res')" || bad "$lbl: com o aviso estourado deu '$res' (esperava '$want_alias') — $(tail -3 "$WORK/run.$t/out" | tr '\n' ' ' | cut -c1-240)"
  [ "$(bead "$t")" = "$want_bead" ] && ok "$lbl: a bead continua atribuída ao alias e em andamento ('$(bead "$t")')" || bad "$lbl: a bead ficou '$(bead "$t")' (esperava '$want_bead')"
  [ "$(ncalls "$t" 'session close')" = 0 ] && ok "$lbl: a sessão remota NÃO é fechada" || bad "$lbl: fechou a sessão remota ($(ncalls "$t" 'session close')x)"
  [ "$(nbreakfail "$t")" = 0 ] && ok "$lbl: o disjuntor do nó não recebe falha" || bad "$lbl: contou $(nbreakfail "$t") falha(s) no disjuntor: $(head -c 160 "$WORK/run.$t/breaker.fail")"
  [ "$(ncalls "$t" "session $how")" -ge 1 ] && ok "$lbl: a sessão foi mesmo aberta/acordada (\`session $how\`) e avisada" || bad "$lbl: nenhum \`session $how\` — o cenário não é o que diz ser"
  logged "$t" 'aviso atrasado' && ok "$lbl: o log diz «aviso atrasado» (medível, distinto de «o aviso falhou»)" || bad "$lbl: o log não diz «aviso atrasado»: $(tr '\n' '|' < "$WORK/run.$t/lines.txt" | cut -c1-240)"
}
echo "── dog do nó primeiro (_pilot_node_first_dispatch)"
prep dog_new "$NEW" 4 0;       r=$(run_dog dog_new);   check_late "dog/nova"     dog_new   "$r" "res=node alias=dog-remote-1" "dog-remote-1|in_progress" new
prep dog_wake "$ASLEEP_DOG" 4 0; r=$(run_dog dog_wake); check_late "dog/acordada" dog_wake  "$r" "res=node alias=dog-remote-1" "dog-remote-1|in_progress" wake
echo "── gancho do nó WA/PS/MBP/16 (_pilot_node_remote_open)"
prep wa_new "$NEW" 4 0 wa-worker-remote-1;        r=$(run_wa wa_new);   check_late "wa/nova"     wa_new   "$r" "rc=0" "wa-worker-remote-1|in_progress" new
prep wa_wake "$ASLEEP_WA" 4 0 wa-worker-remote-1; r=$(run_wa wa_wake);  check_late "wa/acordada" wa_wake  "$r" "rc=0" "wa-worker-remote-1|in_progress" wake
echo "── faixa Kimi (_pilot_kimi_dispatch)"
prep kimi_new "$NEW" 4 0;          r=$(run_kimi kimi_new);   check_late "kimi/nova"     kimi_new  "$r" "res=node alias=kimi-worker-remote-1" "kimi-worker-remote-1|in_progress" new
prep kimi_wake "$ASLEEP_KIMI" 4 0; r=$(run_kimi kimi_wake); check_late "kimi/acordada" kimi_wake "$r" "res=node alias=kimi-worker-remote-1" "kimi-worker-remote-1|in_progress" wake

# ── controles: o que continua desfazendo ──────────────────────────────────────────────────────────────────────────────────────────────────────────
check_undone() { # <rótulo> <tag> <res> <res esperado> <bead esperada> <fechar sessão: 1|0>
  local lbl="$1" t="$2" res="$3" want="$4" wbead="$5" wclose="$6"
  [ "$res" = "$want" ] && ok "$lbl: desfaz como sempre ('$res')" || bad "$lbl: deu '$res' (esperava '$want')"
  [ "$(bead "$t")" = "$wbead" ] && ok "$lbl: a bead volta ao estado de antes ('$(bead "$t")')" || bad "$lbl: a bead ficou '$(bead "$t")' (esperava '$wbead')"
  if [ "$wclose" = 1 ]; then [ "$(ncalls "$t" 'session close')" -ge 1 ] && ok "$lbl: a sessão aberta nesta passada é fechada" || bad "$lbl: não fechou a sessão"
  else [ "$(ncalls "$t" 'session close')" = 0 ] && ok "$lbl: a sessão ociosa que já existia NUNCA é fechada" || bad "$lbl: fechou uma sessão que já existia"; fi
}
echo "── controles: aviso que FALHA de verdade (rc=1, rápido) numa sessão nova continua desfazendo"
NL_TO=30
prep dogF_new "$NEW" 0 1;      r=$(run_dog dogF_new);  check_undone "dog/rc=1" dogF_new "$r" "res=mini alias=" "|open" 1
[ "$(nbreakfail dogF_new)" = 1 ] && ok "dog/rc=1: a falha real conta UMA vez no disjuntor" || bad "dog/rc=1: falhas no disjuntor = $(nbreakfail dogF_new) (esperava 1)"
logged dogF_new 'o aviso falhou (rc=1)' && ok "dog/rc=1: o log mantém «o aviso falhou (rc=1)»" || bad "dog/rc=1: o log perdeu «o aviso falhou»"
prep waF_new "$NEW" 0 1 wa-worker-remote-1; r=$(run_wa waF_new); check_undone "wa/rc=1" waF_new "$r" "rc=1" "|open" 1
[ "$(nbreakfail waF_new)" = 1 ] && ok "wa/rc=1: a falha real conta UMA vez no disjuntor" || bad "wa/rc=1: falhas no disjuntor = $(nbreakfail waF_new) (esperava 1)"
prep kimiF_new "$NEW" 0 1;     r=$(run_kimi kimiF_new); check_undone "kimi/rc=1" kimiF_new "$r" "res=mini alias=" "|open" 1
NL_TO=1
echo "── controle: sessão ociosa que JÁ existia (ramo idle do WA): o aviso é a única entrega — estourar desfaz, e a sessão nunca é fechada"
prep waI "$IDLE_WA" 4 0 wa-worker-remote-1; r=$(run_wa waI 60); check_undone "wa/idle estourado" waI "$r" "rc=1" "|open" 0
[ "$(ncalls waI 'session new')" = 0 ] && [ "$(ncalls waI 'session wake')" = 0 ] && ok "wa/idle: nada foi aberto nem acordado (o cenário é o idle de verdade)" || bad "wa/idle: abriu ou acordou sessão"

echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
