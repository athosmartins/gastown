#!/usr/bin/env bash
# gate-remote-redeliver-idle.selftest.sh — ga-zg3mcvv: revisor remoto do mini 16 / MBP OCIOSO, sem veredito e sem a tarefa na mão: a Fase C tem que resgatá-lo.
#
# O BUG (08/12, mini 16): o dispatcher acorda o revisor ANTES de atribuir a bead de veredito, gravar a tarefa e enfileirá-la; o revisor acha `[]`, o `gc nudge drain --inject`
# morre (137) e ele termina o turno. A tarefa fica na fila da sessão ociosa (4 TIMEOUTs seguidos, ga-691y4hb) ou o carimbo `last_nudge_delivered_at` sai mais novo que o
# `last_woke_at` sem que o revisor tenha lido nada. gate_phase_c_redeliver_task (ga-ns4nq8a) recusava os dois casos: «o próximo prompt a esvazia» e «a tarefa chegou».
#
# O CONSERTO que este teste exige, só para o 16 e o MBP (atalho por puxada; o Hetzner segue como era):
#   P  tarefa PENDENTE na fila de sessão ociosa há ≥ 90 s → UMA cutucada curta (`gc session submit` com um lembrete que cita a bead; o hook do 1º prompt esvazia a fila), rótulo
#      task-poked:<epoch do last_woke_at> gravado ANTES, no máximo 3 por bead; sem como gravar = não envia; envio recusado desfaz o rótulo; rc 124/137 mantém.
#   D  carimbo ≥ last_woke_at mas a sessão está ociosa há ≥ GATE_REDELIVER_SERVED_IDLE_SECS (150) sem veredito → o carimbo não prova leitura: re-entrega a tarefa INTEIRA (a mesma
#      rota de antes: task-redelivered:<woke>, no máximo uma por encarnação).
#   Desliga com GATE_REMOTE_POKE=0 ou $GC_CITY/.gc/gate-remote-poke.off (a re-entrega antiga segue valendo). Exit 0 sse tudo passar.
set -Eeuo pipefail
trap 'echo "FATAL: selftest aborted at line $LINENO (rc=$?)"; exit 1' ERR
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_REMOTE_REDELIVER_SELFTEST_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
HB="${GATE_SELFTEST_BASH:-/bin/bash}"
PASS=0; FAIL=0; FAILED=""
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%% *}"; }
[ -r "$DISPATCHER" ] && command -v jq >/dev/null 2>&1 || { echo "FATAL: sem dispatcher ou jq"; exit 2; }
SB="$(mktemp -d "${TMPDIR:-/tmp}/gate-remote-redeliver-idle.XXXXXX")"; trap 'rm -rf "$SB" 2>/dev/null || true' EXIT
CITY="$SB/city"; mkdir -p "$CITY/.gc"
FN="$SB/fn.txt"; GJ="$SB/gj.txt"
sed -n '/# SELFTEST-EXTRACT gate-remote-redeliver-fn: BEGIN/,/# SELFTEST-EXTRACT gate-remote-redeliver-fn: END/p' "$DISPATCHER" > "$FN"
sed -n '/^gc_json_or_unknown() {/,/^}/p' "$DISPATCHER" > "$GJ"
grep -q '^gate_phase_c_redeliver_task()' "$FN" && [ -s "$GJ" ] || { echo "FATAL: o dispatcher não tem o bloco gate-remote-redeliver-fn"; exit 2; }

NOW=1796679600
iso() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
WOKE=$((NOW - 600)); IDLE300=$((NOW - 300)); IDLE120=$((NOW - 120)); IDLE60=$((NOW - 60))
TASK_TAIL="Run those commands and then exit your session. Do not start other work."
TASK_TEXT="QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: crew/wa-worker/wa-gvjao6
LENS: CORRECTNESS
+linha nova
bd -C \"/city\" close \"ga-vb1\"

$TASK_TAIL"
S16=gate-reviewer-remote-mini16-gawisp2cm48z; SMBP=gate-reviewer-remote-mbp-adhoc-ab12cd34ef; SHZ=gate-reviewer-remote-gawisp2cm48z

FAKEBIN="$SB/bin"; mkdir -p "$FAKEBIN"; export FAKE_LOG="$SB/calls.log"
cat > "$FAKEBIN/gc" <<'EOF'
#!/bin/bash
echo "gc $(printf '%s' "$*" | tr '\n' '|')" >> "$FAKE_LOG"
case "$*" in
  *"nudge status"*) printf '%s\n' "$FAKE_NUDGE_JSON" ;;
  *"session submit"*) [ "${FAKE_SUBMIT_RC:-0}" = "0" ] || exit "$FAKE_SUBMIT_RC"; echo submitted ;;
  *"session list"*) printf '%s\n' "$FAKE_ROSTER" ;;
esac
exit 0
EOF
cat > "$FAKEBIN/bd" <<'EOF'
#!/bin/bash
echo "bd $(printf '%s' "$*" | tr '\n' '|')" >> "$FAKE_LOG"
[ "${1:-}" = "-C" ] && shift 2
case "$1" in
  show) case "$2" in ga-vb1) printf '%s\n' "$FAKE_VB_JSON" ;; ga-sess1) printf '%s\n' "$FAKE_SESS_JSON" ;; *) exit 1 ;; esac ;;
  comments) printf '%s\n' "$FAKE_COMMENTS_JSON" ;;
  label) [ "$2" != "add" ] || [ "${FAKE_LABEL_ADD_RC:-0}" = "0" ] || exit 1 ;;
esac
exit 0
EOF
chmod +x "$FAKEBIN/gc" "$FAKEBIN/bd"

mk_roster() { printf '{"ok":true,"sessions":[{"id":"ga-sess1","state":"active","session_name":"%s","closed":false,"last_active":"%s"}]}' "$1" "$(iso "$2")"; }
mk_sess() { printf '[{"id":"ga-sess1","metadata":{"last_woke_at":"%s","last_nudge_delivered_at":"%s"}}]' "$(iso "$1")" "$([ -n "$2" ] && iso "$2" || true)"; }
vb() { printf '[{"id":"ga-vb1","status":"%s","labels":[%s]}]' "$1" "$2"; }
L_BASE='"type:quality-gate-verdict"'
VB_OPEN="$(vb open "$L_BASE")"; VB_CLOSED="$(vb closed '"verdict:PASS"')"
VB_POKED="$(vb open "$L_BASE,\"task-poked:$WOKE\"")"; VB_CAP="$(vb open "$L_BASE,\"task-poked:1\",\"task-poked:2\",\"task-poked:3\"")"
VB_REDEL="$(vb open "$L_BASE,\"task-redelivered:$WOKE\"")"
NQ_EMPTY='{"ok":true,"pending":[],"in_flight":[]}'
NQ_PEND='{"ok":true,"pending":[{"message":"QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: x"}],"in_flight":[]}'
NQ_FLY='{"ok":true,"pending":[],"in_flight":[{"message":"QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: x"}]}'

run_case() { # <sessão> <last_active_epoch> <nudge json> <stamp epoch|""> [VAR=valor ...]
  local sid="$1" la="$2" nq="$3" stamp="$4"; shift 4
  : > "$FAKE_LOG"
  ( export PATH="$FAKEBIN:$PATH" GC_CITY="$CITY" GATE_RUN_ID="ga-run1" GATE_REDELIVER_NOW="$NOW" FAKE_ROSTER="$(mk_roster "$sid" "$la")" FAKE_SESS_JSON="$(mk_sess "$WOKE" "$stamp")" \
      FAKE_COMMENTS_JSON="$(jq -n --arg t "$TASK_TEXT" '[{"text":"x"},{"text":$t}]')" FAKE_VB_JSON="$VB_OPEN" FAKE_NUDGE_JSON="$nq" SLOT_SID="$sid"
    for kv in "$@"; do export "$kv"; done
    "$HB" -c '
      set -uo pipefail; log() { echo "LOG: $*"; }; warn() { echo "WARN: $*"; }; GATE_NUDGE_TIMEOUT=""
      VERDICT_BEAD_IDS=(ga-vb1); SESSION_IDS=("$SLOT_SID"); . "$2"; . "$1"; gate_phase_c_redeliver_task; echo "RC=$?"
    ' _ "$FN" "$GJ" ) > "$SB/out.log" 2>&1 || true
}
submits()   { grep -c '^gc .*session submit' "$FAKE_LOG" || true; }
sublines()  { grep '^gc .*session submit' "$FAKE_LOG" || true; }
labeladds() { grep -c '^bd .*label add' "$FAKE_LOG" || true; }
noop() { # <nome>
  if [ "$(submits)" = "0" ] && [ "$(labeladds)" = "0" ]; then ok "$1: inerte"; else bad "$1: devia ser inerte — envios=$(submits) rótulos=$(labeladds): $(sublines | cut -c1-120)"; fi
}
label_before_submit() { # <nome> <prefixo do rótulo>
  local l s; l=$(grep -n "^bd .*label add ga-vb1 $2$WOKE" "$FAKE_LOG" | head -1 | cut -d: -f1 || true); s=$(grep -n '^gc .*session submit' "$FAKE_LOG" | head -1 | cut -d: -f1 || true)
  if [ -n "$l" ] && [ -n "$s" ] && [ "$l" -lt "$s" ]; then ok "$1: rótulo $2<woke> gravado ANTES do envio"; else bad "$1: rótulo $2$WOKE não vem antes do envio (rótulo=${l:-nenhum} envio=${s:-nenhum})"; fi
}
is_poke() { # <nome>
  local n; n=$(submits)
  if [ "$n" != "1" ]; then bad "$1: esperava UMA cutucada, houve $n"; return 0; fi
  local m; m=$(sublines)
  case "$m" in *"GATE:"*"ga-vb1"*) ok "$1: UM submit curto que cita GATE: e a bead ga-vb1" ;; *) bad "$1: a cutucada não cita GATE: e ga-vb1: $(printf '%s' "$m" | cut -c1-160)" ;; esac
  case "$m" in *"linha nova"*|*"LENS:"*) bad "$1: a cutucada carrega a TAREFA inteira (empilharia uma cópia de centenas de KB)" ;; *) [ "${#m}" -lt 900 ] && ok "$1: a cutucada é curta (${#m} chars), sem o diff" || bad "$1: cutucada longa demais (${#m})" ;; esac
}

echo "== gate-remote-redeliver-idle.selftest (ga-zg3mcvv) =="
echo "-- P. tarefa pendente na fila de sessão ociosa"
run_case "$S16" "$IDLE300" "$NQ_PEND" ""
is_poke "P1 16 ocioso 300 s, tarefa pendente"; label_before_submit "P1" "task-poked:"
run_case "$SMBP" "$IDLE300" "$NQ_PEND" ""; is_poke "P2 MBP (atalho por puxada também)"
run_case "$S16" "$IDLE300" "$NQ_PEND" "" "FAKE_VB_JSON=$VB_POKED"; noop "P3 esta encarnação já foi cutucada"
run_case "$S16" "$IDLE300" "$NQ_PEND" "" "FAKE_VB_JSON=$VB_CAP"; noop "P4 teto de 3 cutucadas"
run_case "$S16" "$IDLE60" "$NQ_PEND" ""; noop "P5 ocioso há 60 s (< 90): ainda no turno"
run_case "$SHZ" "$IDLE300" "$NQ_PEND" ""; noop "P6 Hetzner (a fila lá entrega sozinha): comportamento de antes"
run_case "$S16" "$IDLE300" "$NQ_PEND" "" "FAKE_VB_JSON=$VB_CLOSED"; noop "P7 veredito já entregue"
run_case "$S16" "$IDLE300" "$NQ_FLY" ""; noop "P8 tarefa EM VOO: não cutuca"
run_case "$S16" "$IDLE300" "$NQ_PEND" "" FAKE_LABEL_ADD_RC=1
[ "$(submits)" = "0" ] && grep -q 'não consegui gravar task-poked' "$SB/out.log" && ok "P9 rótulo que não grava: não envia e avisa" || bad "P9 rótulo que falha: devia avisar e não enviar (envios=$(submits))"
run_case "$S16" "$IDLE300" "$NQ_PEND" "" FAKE_SUBMIT_RC=1
[ "$(submits)" = "1" ] && grep -q '^bd .*label remove ga-vb1 task-poked:' "$FAKE_LOG" && ok "P10 envio recusado: desfaz o rótulo (a próxima varredura tenta)" || bad "P10 envio recusado não desfez o rótulo"
run_case "$S16" "$IDLE300" "$NQ_PEND" "" FAKE_SUBMIT_RC=137
[ "$(submits)" = "1" ] && ! grep -q '^bd .*label remove' "$FAKE_LOG" && ok "P11 envio estourou o tempo (137): PODE ter entrado, o rótulo fica" || bad "P11 137 devia manter o rótulo"
run_case "$S16" "$IDLE300" "$NQ_PEND" "" GATE_REMOTE_POKE=0; noop "P12 GATE_REMOTE_POKE=0 desliga"
touch "$CITY/.gc/gate-remote-poke.off"; run_case "$S16" "$IDLE300" "$NQ_PEND" ""; noop "P13 arquivo .gc/gate-remote-poke.off desliga"; rm -f "$CITY/.gc/gate-remote-poke.off"

echo "-- D. o carimbo de entrega não prova leitura"
run_case "$S16" "$IDLE300" "$NQ_EMPTY" "$((WOKE + 40))"
if [ "$(submits)" = "1" ] && sublines | grep -q 'linha nova' && sublines | grep -q 'close \\"ga-vb1\\"\|close "ga-vb1"'; then ok "D1 carimbo > woke, ocioso 300 s, fila vazia: re-entrega a tarefa INTEIRA"; else bad "D1 devia re-entregar a tarefa inteira (envios=$(submits))"; fi
label_before_submit "D1" "task-redelivered:"
run_case "$S16" "$IDLE120" "$NQ_EMPTY" "$((WOKE + 40))"; noop "D2 ocioso há 120 s (< 150): o carimbo ainda vale"
run_case "$SHZ" "$IDLE300" "$NQ_EMPTY" "$((WOKE + 40))"; noop "D3 Hetzner: o carimbo vale como antes"
run_case "$S16" "$IDLE300" "$NQ_EMPTY" "$((WOKE + 40))" "FAKE_VB_JSON=$VB_REDEL"; noop "D4 esta encarnação já recebeu a re-entrega"
run_case "$S16" "$IDLE300" "$NQ_EMPTY" "$((WOKE + 40))" GATE_REDELIVER_SERVED_IDLE_SECS=1000; noop "D5 GATE_REDELIVER_SERVED_IDLE_SECS=1000: 300 s ainda não basta"
run_case "$S16" "$IDLE300" "$NQ_EMPTY" "$((WOKE + 40))" GATE_REMOTE_POKE=0; noop "D6 GATE_REMOTE_POKE=0 devolve o comportamento de antes"
run_case "$S16" "$IDLE300" "$NQ_PEND" "$((WOKE + 40))"; is_poke "D7 carimbo > woke mas a tarefa está PENDENTE: cutuca, não empilha a tarefa"
run_case "$S16" "$IDLE300" "$NQ_EMPTY" ""
[ "$(submits)" = "1" ] && sublines | grep -q 'linha nova' && ok "D8 controle: nunca entregou + acordou: re-entrega como antes" || bad "D8 a re-entrega de antes quebrou (envios=$(submits))"

trap - ERR
echo "RESULT: PASS=$PASS FAIL=$FAIL${FAILED:+ ($FAILED )}"
[ "$FAIL" = "0" ] || exit 1
