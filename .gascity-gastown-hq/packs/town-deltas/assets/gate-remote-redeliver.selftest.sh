#!/usr/bin/env bash
# gate-remote-redeliver.selftest.sh — ga-ns4nq8a: um revisor remoto (mini 16 / Hetzner) que REINICIA depois de a tarefa ter sido consumida fica sem tarefa para sempre.
#
# O BUG (medido na rodada ga-203s76l, 07/12, marker ga-n8ah8mz): a tarefa de revisão chega ao revisor remoto UMA vez, como nudge `queue` que o hook UserPromptSubmit
# (`gc nudge drain --inject`) esvazia no 1º prompt da sessão. O atalho do nó não devolve corpo de comentário, então a cópia durável na verdict bead é ilegível para ele
# (o prompt manda «termine o turno, o nudge acorda a sessão»). A sessão que consumiu o nudge morreu no meio (limite semanal da conta) e o engine a reabriu FRESCA
# (wake_mode=fresh, pinned): as 2 reaberturas seguintes (+ a que o hook falhou com rc 75) acharam a fila VAZIA, acharam a bead de veredito, terminaram o turno e ficaram
# ociosas. O dispatcher viu «pane com saída nos últimos 900 s» (a saída do boot), estendeu a graça E13 e fechou a rodada por TIMEOUT 70 min depois, sem veredito.
#
# O CONSERTO que este teste exige: a Fase C re-entrega a tarefa — gate_phase_c_redeliver_task, o texto REAL extraído do dispatcher pelo marcador
# `SELFTEST-EXTRACT gate-remote-redeliver-fn` — quando a ENCARNAÇÃO viva do revisor remoto acordou DEPOIS do último nudge entregue (last_woke_at > last_nudge_delivered_at),
# a fila de nudges não tem tarefa nenhuma pendente nem em voo, e a sessão está ociosa. A tarefa vem do comentário embutido na verdict bead (o dispatcher, no mini 64, lê).
#
# Contrato (o que a função lê e faz):
#   lê   GC_CITY, GATE_RUN_ID, VERDICT_BEAD_IDS[], SESSION_IDS[], o roster (gate_phase_c_roster → _GPCR_OUT, ou `gc session list --json`),
#        `bd show <vb>` (status, labels), `bd show <id da sessão>` (.metadata.last_woke_at / last_nudge_delivered_at), `gc nudge status <sessão> --json`,
#        `bd comments <vb> --json` (a tarefa: o 1º comentário que abre com «QUALITY GATE REVIEW — You are reviewer »).
#   faz  `bd label add <vb> task-redelivered:<epoch do last_woke_at>` ANTES de enviar (no máximo uma re-entrega por encarnação; sem como gravar = não envia),
#        `gc session submit <sessão> <tarefa inteira>` (o runtime acorda a sessão ociosa; um `queue` não acordaria), e desfaz o rótulo se o envio falhar (a próxima varredura tenta).
#   nunca age: sessão que não é gate-reviewer-remote*; verdict bead fechada (veredito entregue); e5-extra; sessão fora do roster / closed / não-`active`; ociosa há menos de
#        GATE_REDELIVER_IDLE_SECS (90); metadado ilegível/ausente (falhou ≠ vazio: não adivinha); a encarnação JÁ recebeu (delivered ≥ woke); fila com tarefa pendente ou em voo;
#        fila ilegível; já há rótulo desta encarnação; já há GATE_REDELIVER_MAX (3) rótulos; tarefa ausente/truncada na bead; chave desligada
#        (GATE_REMOTE_REDELIVER=0 ou o arquivo $GC_CITY/.gc/gate-remote-redeliver.off).
#   rc   sempre 0 (a Fase C chama com `|| true`); o que fez e por que não fez vai no log.
#
# ga-zg3mcvv: este teste roda com GATE_REMOTE_POKE=0 (o resgate do 16/MBP desligado = a função como era): ele continua a prova da re-entrega de ga-ns4nq8a, e os casos «já recebeu» e «pendente»
# valem ali para o Hetzner e para a chave desligada. O resgate novo (cutucada da tarefa pendente; carimbo que não prova leitura) é o de gate-remote-redeliver-idle.selftest.sh, com mutantes em gate-remote-redeliver-idle-mutants.selftest.sh.
# Rode contra outro dispatcher com GATE_REMOTE_REDELIVER_SELFTEST_DISPATCHER=<arquivo> (o de antes do conserto TEM que dar vermelho). Exit 0 sse tudo passar.

set -Eeuo pipefail
trap 'echo "FATAL: selftest aborted at line $LINENO (rc=$?) — a command failed outside an assertion"; exit 1' ERR

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_REMOTE_REDELIVER_SELFTEST_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq missing"; exit 2; }
HB=/bin/bash   # o shell para o qual o dispatcher é escrito (3.2 no mini)

SB="$(mktemp -d "${TMPDIR:-/tmp}/gate-remote-redeliver-selftest.XXXXXX")"
trap 'rm -rf "$SB" 2>/dev/null || true' EXIT
CITY="$SB/city"; mkdir -p "$CITY/.gc"

TASK_TAIL="Run those commands and then exit your session. Do not start other work."
echo "== gate-remote-redeliver.selftest (ga-ns4nq8a) =="
FN="$SB/fn.txt"
sed -n '/# SELFTEST-EXTRACT gate-remote-redeliver-fn: BEGIN/,/# SELFTEST-EXTRACT gate-remote-redeliver-fn: END/p' "$DISPATCHER" > "$FN"
if [ ! -s "$FN" ] || ! grep -q '^gate_phase_c_redeliver_task()' "$FN"; then
  bad "o dispatcher não tem o bloco 'gate-remote-redeliver-fn' com gate_phase_c_redeliver_task — a Fase C nunca re-entrega a tarefa a um revisor remoto que reiniciou (ga-ns4nq8a)"
  trap - ERR; echo "RESULT: PASS=$PASS FAIL=$FAIL"; exit 1
fi

# a sonda de «tarefa completa» é a última linha da tarefa que o builder gera: se alguém mudar a frase lá, este teste obriga a mudar a função aqui
grep -q "^$TASK_TAIL\$" "$SELF_DIR/gate-review-task.lib.sh" 2>/dev/null && ok "a última linha da tarefa real (gate-review-task.lib.sh) é a que a sonda de completude espera" || bad "gate-review-task.lib.sh não termina a tarefa com «$TASK_TAIL» — a sonda de completude da re-entrega ficou desatualizada"
# a leitura de JSON do dispatcher (rc≠0, vazio, não-JSON, ok:false → falha): o bloco usa a REAL
GJ="$SB/gj.txt"; sed -n '/^gc_json_or_unknown() {/,/^}/p' "$DISPATCHER" > "$GJ"
[ -s "$GJ" ] || { bad "gc_json_or_unknown não achada no dispatcher"; trap - ERR; echo "RESULT: PASS=$PASS FAIL=$FAIL"; exit 1; }

# ── tempo: tudo em epoch fixo; NOW = 2026-12-07T21:40:00Z ──
NOW=1796679600
iso() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
WOKE=$((NOW - 600)); DELIV=$((NOW - 2700)); ACTIVE_IDLE=$((NOW - 300)); ACTIVE_BUSY=$((NOW - 20))

TASK_HEAD="QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: crew/wa-worker/wa-gvjao6"
TASK_TEXT="$TASK_HEAD
LENS: CORRECTNESS
diff --git a/x b/x
+linha nova
When done run:
bd -C \"/city\" label remove \"ga-vb1\" \"verdict:pending\"
bd -C \"/city\" close \"ga-vb1\"
# If FAIL:
# bd -C \"/city\" close \"ga-vb1\"

$TASK_TAIL"

# ── fakes (um diretório de scripts por cenário, comandados por variáveis FAKE_*) ──
FAKEBIN="$SB/bin"; mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/gc" <<'EOF'
#!/bin/bash
echo "gc $(printf '%s' "$*" | tr '\n' '|')" >> "$FAKE_LOG"
case "$*" in
  *"nudge status"*)
    [ "${FAKE_NUDGE_RC:-0}" = "0" ] || { echo "gc nudge status: boom" >&2; exit 1; }
    printf '%s\n' "$FAKE_NUDGE_JSON" ;;
  *"session submit"*) [ "${FAKE_SUBMIT_RC:-0}" = "0" ] || exit "$FAKE_SUBMIT_RC"; echo "submitted" ;;
  *"session nudge"*)  echo "queued" ;;
  *"session list"*)   printf '%s\n' "$FAKE_ROSTER" ;;
esac
exit 0
EOF
cat > "$FAKEBIN/bd" <<'EOF'
#!/bin/bash
echo "bd $(printf '%s' "$*" | tr '\n' '|')" >> "$FAKE_LOG"
# o 1º argumento pode ser `-C <city>`
[ "${1:-}" = "-C" ] && shift 2
case "$1" in
  show)
    case "$2" in
      ga-vb1) printf '%s\n' "$FAKE_VB_JSON" ;;
      ga-sess1) [ "${FAKE_SESS_RC:-0}" = "0" ] || exit 1; printf '%s\n' "$FAKE_SESS_JSON" ;;
      *) exit 1 ;;
    esac ;;
  comments) [ "${FAKE_COMMENTS_RC:-0}" = "0" ] || exit 1; printf '%s\n' "$FAKE_COMMENTS_JSON" ;;
  label)
    case "$2" in
      add) [ "${FAKE_LABEL_ADD_RC:-0}" = "0" ] || exit 1 ;;
      remove) : ;;
    esac ;;
esac
exit 0
EOF
chmod +x "$FAKEBIN/gc" "$FAKEBIN/bd"
export FAKE_LOG="$SB/calls.log"

# roster/metadata/comments padrão de um revisor remoto REINICIADO e ocioso, sem tarefa na fila: o cenário do bug
mk_roster() { # <state> <last_active_epoch> [closed]
  printf '{"ok":true,"sessions":[{"id":"ga-sess1","state":"%s","template":"gate-reviewer-remote-mini16","session_name":"gate-reviewer-remote-mini16-gawisp2cm48z","closed":%s,"last_active":"%s"}]}' \
    "$1" "${3:-false}" "$(iso "$2")"
}
mk_sess() { # <woke_epoch|""> <delivered_epoch|"">
  printf '[{"id":"ga-sess1","metadata":{"last_woke_at":"%s","last_nudge_delivered_at":"%s"}}]' \
    "$([ -n "$1" ] && iso "$1" || true)" "$([ -n "$2" ] && iso "$2" || true)"
}
mk_comments() { jq -n --arg t "$1" '[{"text":"unrelated first comment"},{"text":$t},{"text":"VERDICT: PASS"}]'; }

VB_OPEN='[{"id":"ga-vb1","status":"open","labels":["type:quality-gate-verdict","gate-run:ga-run1"]}]'
NQ_EMPTY='{"ok":true,"counts":{"pending":0,"in_flight":0,"dead":0},"pending":[],"in_flight":[]}'

# run_case <nome> [VAR=valor ...] → roda a função REAL num bash 3.2 com os fakes; deixa o log em $SB/calls.log e o stdout/stderr em $SB/out.log
run_case() {
  local name="$1"; shift
  : > "$FAKE_LOG"
  ( export PATH="$FAKEBIN:$PATH" GC_CITY="$CITY" GATE_RUN_ID="ga-run1" GATE_REDELIVER_NOW="$NOW" GATE_REMOTE_POKE=0 \
      FAKE_ROSTER="$(mk_roster active "$ACTIVE_IDLE")" FAKE_SESS_JSON="$(mk_sess "$WOKE" "$DELIV")" \
      FAKE_COMMENTS_JSON="$(mk_comments "$TASK_TEXT")" FAKE_VB_JSON="$VB_OPEN" FAKE_NUDGE_JSON="$NQ_EMPTY"
    for kv in "$@"; do export "$kv"; done
    $HB -c '
      set -uo pipefail
      log() { echo "LOG: $*"; }; warn() { echo "WARN: $*"; }
      gate_nudge() { gc --city "$GC_CITY" session nudge "$@"; }
      GATE_NUDGE_TIMEOUT=""
      VERDICT_BEAD_IDS=(ga-vb1); SESSION_IDS=(${SLOT_SID:-gate-reviewer-remote-mini16-gawisp2cm48z})
      declare -F gate_phase_c_roster >/dev/null 2>&1 || true
      . "$2"; . "$1"
      gate_phase_c_redeliver_task; echo "RC=$?"
    ' _ "${FNX:-$FN}" "$GJ" ) > "$SB/out.log" 2>&1 || true
}
submits()  { grep -c '^gc .*session submit' "$FAKE_LOG" || true; }
labeladds(){ grep -c '^bd .*label add' "$FAKE_LOG" || true; }
expect_noop() { # <nome> <regex do motivo no log (opcional)>
  local n="$1" why="${2:-}"
  if [ "$(submits)" = "0" ] && [ "$(labeladds)" = "0" ] && grep -q '^RC=0' "$SB/out.log"; then ok "$n: não envia nada, não grava rótulo, rc 0"; else bad "$n: devia ser inerte — envios=$(submits) rótulos=$(labeladds) — $(tr '\n' '|' < "$SB/out.log" | cut -c1-300)"; fi
  if [ -n "$why" ]; then grep -Eq "$why" "$SB/out.log" && ok "$n: o log diz por quê" || bad "$n: o log não diz por quê ($why): $(tr '\n' '|' < "$SB/out.log" | cut -c1-300)"; fi
}

# ── 1. O BUG: encarnação acordou depois do último nudge entregue, fila vazia, ociosa → re-entrega a tarefa INTEIRA, uma vez ──
echo "-- 1. o cenário do bug"
run_case bug
if [ "$(submits)" = "1" ]; then ok "re-entrega: UM 'gc session submit' para a sessão do revisor"; else bad "re-entrega: esperava 1 submit, houve $(submits): $(tr '\n' '|' < "$FAKE_LOG" | cut -c1-300)"; fi
grep -q "^gc .*session submit gate-reviewer-remote-mini16-gawisp2cm48z " "$FAKE_LOG" && ok "o submit é para o nome da sessão do slot" || bad "o submit não nomeia a sessão do slot"
grep -q "linha nova" "$FAKE_LOG" && grep -q 'close \\"ga-vb1\\"\|close "ga-vb1"' "$FAKE_LOG" && ok "o texto enviado é a tarefa INTEIRA (o diff e o comando de veredito vão juntos)" || bad "o texto enviado não é a tarefa inteira"
grep -q "^bd .*label add ga-vb1 task-redelivered:$WOKE" "$FAKE_LOG" && ok "grava o rótulo task-redelivered:<epoch do last_woke_at> na verdict bead" || bad "não gravou task-redelivered:$WOKE: $(grep '^bd' "$FAKE_LOG" | tr '\n' '|' | cut -c1-300)"
L1=$(grep -n '^bd .*label add' "$FAKE_LOG" | head -1 | cut -d: -f1 || true); S1=$(grep -n '^gc .*session submit' "$FAKE_LOG" | head -1 | cut -d: -f1 || true)
[ -n "$L1" ] && [ -n "$S1" ] && [ "$L1" -lt "$S1" ] && ok "o rótulo é gravado ANTES do envio (no máximo uma re-entrega por encarnação)" || bad "o rótulo não vem antes do envio (rótulo=$L1 envio=$S1)"
grep -q "LOG:.*ga-vb1\|LOG:.*gate-reviewer-remote-mini16-gawisp2cm48z" "$SB/out.log" && ok "o log nomeia a verdict bead ou a sessão" || bad "o log não diz o que fez"

# Hetzner também (o mesmo atalho, o mesmo limite)
run_case hetzner "SLOT_SID=gate-reviewer-remote-gawisp2cm48z" "FAKE_ROSTER=$(mk_roster active "$ACTIVE_IDLE" | sed 's/gate-reviewer-remote-mini16-gawisp2cm48z/gate-reviewer-remote-gawisp2cm48z/;s/gate-reviewer-remote-mini16/gate-reviewer-remote/')"
[ "$(submits)" = "1" ] && ok "o revisor do Hetzner (gate-reviewer-remote-…) também recebe" || bad "o revisor do Hetzner não recebeu (envios=$(submits))"

# ── 2. quando NÃO age ──
echo "-- 2. quando não age"
run_case local "SLOT_SID=gate-reviewer-gawisp1" "FAKE_ROSTER=$(mk_roster active "$ACTIVE_IDLE" | sed 's/gate-reviewer-remote-mini16-gawisp2cm48z/gate-reviewer-gawisp1/')"
expect_noop "revisor LOCAL (lê a tarefa da bead sozinho)"
run_case closed-vb "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"closed\",\"labels\":[\"verdict:PASS\"]}]"
expect_noop "verdict bead já fechada (veredito entregue)"
run_case extra "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"open\",\"labels\":[\"e5-extra\"]}]"
expect_noop "slot e5-extra"
run_case busy "FAKE_ROSTER=$(mk_roster active "$ACTIVE_BUSY")"
expect_noop "revisor com atividade há 20 s (no meio do turno)" "idle|ocios|busy|ativ"
run_case creating "FAKE_ROSTER=$(mk_roster creating "$ACTIVE_IDLE")"
expect_noop "sessão ainda subindo (state=creating): o 1º prompt dela ainda vai esvaziar a fila"
run_case sess-closed "FAKE_ROSTER=$(mk_roster active "$ACTIVE_IDLE" true)"
expect_noop "sessão closed"
run_case absent "FAKE_ROSTER={\"ok\":true,\"sessions\":[]}"
expect_noop "sessão fora do roster"
run_case already "FAKE_SESS_JSON=$(mk_sess "$WOKE" "$((WOKE + 40))")"
expect_noop "a encarnação JÁ recebeu o nudge (delivered > woke)" "já recebeu|already|delivered"
run_case pending "FAKE_NUDGE_JSON={\"ok\":true,\"counts\":{\"pending\":1,\"in_flight\":0,\"dead\":0},\"pending\":[{\"message\":\"QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: x\"}],\"in_flight\":[]}"
expect_noop "a tarefa ainda está PENDENTE na fila (o próximo prompt a esvazia; enviar empilharia uma cópia)" "pend"
run_case inflight "FAKE_NUDGE_JSON={\"ok\":true,\"counts\":{\"pending\":0,\"in_flight\":1,\"dead\":0},\"pending\":[],\"in_flight\":[{\"message\":\"QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: x\"}]}"
expect_noop "a tarefa está EM VOO (reivindicada, ainda não confirmada)" "voo|in.flight"
run_case unrelated-pending "FAKE_NUDGE_JSON={\"ok\":true,\"counts\":{\"pending\":1,\"in_flight\":0,\"dead\":0},\"pending\":[{\"message\":\"ping qualquer\"}],\"in_flight\":[]}"
if [ "$(submits)" = "1" ]; then ok "um nudge PENDENTE que não é a tarefa não segura a re-entrega"; else bad "um nudge qualquer pendente segurou a re-entrega (envios=$(submits))"; fi
run_case nudge-unreadable "FAKE_NUDGE_RC=1"
expect_noop "fila de nudges ilegível (falhou ≠ vazio: não adivinha)" "ileg|unread|could not|não foi poss"
run_case nudge-garbage "FAKE_NUDGE_JSON=not-json"
expect_noop "resposta da fila que não é JSON"
run_case meta-unreadable "FAKE_SESS_RC=1"
expect_noop "bead da sessão ilegível" "ileg|unread|could not|não foi poss"
run_case meta-nowoke "FAKE_SESS_JSON=[{\"id\":\"ga-sess1\",\"metadata\":{\"last_nudge_delivered_at\":\"$(iso "$DELIV")\"}}]"
expect_noop "sem last_woke_at (sem como saber se a encarnação é nova)"
run_case meta-nodeliv "FAKE_SESS_JSON=$(mk_sess "$WOKE" "")"
[ "$(submits)" = "1" ] && ok "sem last_nudge_delivered_at (nunca entregou) + acordou: re-entrega" || bad "sem last_nudge_delivered_at devia re-entregar (envios=$(submits))"
run_case label-present "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"open\",\"labels\":[\"type:quality-gate-verdict\",\"task-redelivered:$WOKE\"]}]"
expect_noop "esta encarnação já foi atendida (rótulo task-redelivered:<woke>)" "já|already|redelivered"
run_case label-other "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"open\",\"labels\":[\"type:quality-gate-verdict\",\"task-redelivered:$((WOKE - 1300))\"]}]"
[ "$(submits)" = "1" ] && ok "rótulo de OUTRA encarnação não impede esta" || bad "rótulo de outra encarnação impediu (envios=$(submits))"
run_case cap "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"open\",\"labels\":[\"task-redelivered:1\",\"task-redelivered:2\",\"task-redelivered:3\"]}]"
expect_noop "teto de 3 re-entregas por verdict bead" "teto|max|cap"
run_case no-task "FAKE_COMMENTS_JSON=[{\"text\":\"outra coisa\"}]"
expect_noop "a bead não tem a tarefa embutida (nada a re-entregar)" "tarefa|task"
run_case task-trunc "FAKE_COMMENTS_JSON=$(mk_comments "$TASK_HEAD
LENS: CORRECTNESS
diff --git a/x b/x
+meio da linha")"
expect_noop "tarefa TRUNCADA na bead (sem o comando de veredito): enviar daria ao revisor uma tarefa que não consegue entregar" "trunc|incompl|veredito|verdict"
run_case task-no-tail "FAKE_COMMENTS_JSON=$(mk_comments "${TASK_TEXT%$TASK_TAIL}")"
expect_noop "tarefa sem a última linha (cortada depois do comando de veredito)" "trunc|incompl|veredito|verdict"
run_case comments-unreadable "FAKE_COMMENTS_RC=1"
expect_noop "comentários da bead ilegíveis"
run_case off-env "GATE_REMOTE_REDELIVER=0"
expect_noop "GATE_REMOTE_REDELIVER=0 desliga"
touch "$CITY/.gc/gate-remote-redeliver.off"; run_case off-file
expect_noop "o arquivo .gc/gate-remote-redeliver.off desliga"
rm -f "$CITY/.gc/gate-remote-redeliver.off"
run_case idle-knob "GATE_REDELIVER_IDLE_SECS=1000"
expect_noop "GATE_REDELIVER_IDLE_SECS=1000: ocioso há 300 s ainda não basta"

# ── 3. falha do envio: desfaz o rótulo para a próxima varredura tentar; falha do rótulo: não envia ──
echo "-- 3. falhas"
run_case submit-fails "FAKE_SUBMIT_RC=1"
if [ "$(submits)" = "1" ] && grep -q '^bd .*label remove ga-vb1 task-redelivered:' "$FAKE_LOG" && grep -q '^RC=0' "$SB/out.log"; then ok "envio recusado: desfaz o rótulo (a próxima varredura tenta de novo) e sai 0"; else bad "envio recusado: não desfez o rótulo — $(grep '^bd\|^gc' "$FAKE_LOG" | tr '\n' '|' | cut -c1-300)"; fi
run_case label-fails "FAKE_LABEL_ADD_RC=1"
if [ "$(submits)" = "0" ] && [ "$(labeladds)" = "1" ] && grep -q '^RC=0' "$SB/out.log" && grep -q 'não consegui gravar task-redelivered' "$SB/out.log"; then ok "sem como gravar o rótulo: NÃO envia (sem a trava a próxima varredura mandaria outra cópia), avisa e sai 0"; else bad "rótulo que falha: devia tentar 1 vez, não enviar e avisar — envios=$(submits) tentativas=$(labeladds) — $(tr '\n' '|' < "$SB/out.log" | cut -c1-300)"; fi

# ── 4. fiação: a Fase C chama a função, depois de coletar os vereditos e antes da decisão, só com veredito faltando ──
echo "-- 4. fiação na Fase C"
CALLS=$(grep -n '^ *if \[ "\$VERDICTS_RECEIVED" -lt "\$REQUIRED_REVIEWERS" \].*gate_phase_c_redeliver_task\|gate_phase_c_redeliver_task || true' "$DISPATCHER" | grep -v '^[0-9]*: *#' | wc -l | tr -d ' ')
[ "$CALLS" = "1" ] && ok "UMA chamada de gate_phase_c_redeliver_task, neutralizada com '|| true' (o dispatcher roda sob set -e)" || bad "esperava 1 chamada neutralizada, achei $CALLS"
DEF=$(grep -n '^gate_phase_c_redeliver_task()' "$DISPATCHER" | head -1 | cut -d: -f1)
CALL=$(grep -n 'gate_phase_c_redeliver_task || true' "$DISPATCHER" | grep -v ': *#' | head -1 | cut -d: -f1)
DECISION=$(grep -n '# SELFTEST-EXTRACT phase-c-verdict-decision: BEGIN' "$DISPATCHER" | head -1 | cut -d: -f1)
if [ -n "$DEF" ] && [ -n "$CALL" ] && [ -n "$DECISION" ] && [ "$DEF" -lt "$CALL" ] && [ "$CALL" -lt "$DECISION" ]; then ok "definida antes da chamada, chamada antes do bloco de decisão do veredito"; else bad "ordem errada: def=$DEF chamada=$CALL decisão=$DECISION"; fi
$HB -n "$DISPATCHER" 2>/dev/null && ok "bash -n (/bin/bash) no dispatcher" || bad "bash -n no dispatcher"

# ── 5. mutantes: cada guarda tem que ser o que segura o seu cenário (apagou a guarda → o cenário passa a ENVIAR e o teste acima o denuncia) ──
echo "-- 5. mutantes"
if ! command -v python3 >/dev/null 2>&1; then
  echo "  (python3 ausente: bateria de mutantes pulada)"
else
  # mutant <nome> <trecho exato do bloco> <troca> <cenário: run_case args...> — esperado: o cenário, que sem o mutante é inerte, ENVIA com ele
  mutant() {
    local name="$1" old="$2" new="$3"; shift 3
    FNX="$SB/fn.$name.txt"
    if ! python3 -I - "$FN" "$FNX" "$old" "$new" <<'PY'
import sys
src, out, old, new = sys.argv[1:5]
t = open(src, encoding='utf-8').read()
if t.count(old) != 1:
    sys.exit(3)
open(out, 'w', encoding='utf-8').write(t.replace(old, new, 1))
PY
    then bad "mutante $name: o trecho a trocar não aparece exatamente uma vez na função (o teste ficou desatualizado)"; FNX=""; return 0; fi
    run_case "mut-$name" "$@"
    if [ "$(submits)" = "1" ]; then ok "mutante $name morto: sem a guarda o cenário envia"; else bad "mutante $name SOBREVIVEU: sem a guarda o cenário continua inerte (envios=$(submits))"; fi
    FNX=""
  }
  mutant ja-recebeu     'if [ "$_rd_deliv_e" -ge "$_rd_woke_e" ]; then' 'if false; then' "FAKE_SESS_JSON=$(mk_sess "$WOKE" "$((WOKE + 40))")"
  mutant fila-pendente  'if [ "${_rd_pc%% *}" != "0" ]; then' 'if false; then' "FAKE_NUDGE_JSON={\"ok\":true,\"counts\":{\"pending\":1},\"pending\":[{\"message\":\"QUALITY GATE REVIEW — x\"}],\"in_flight\":[]}"
  mutant fila-em-voo    'if [ "${_rd_pc##* }" != "0" ]; then' 'if false; then' "FAKE_NUDGE_JSON={\"ok\":true,\"counts\":{\"in_flight\":1},\"pending\":[],\"in_flight\":[{\"message\":\"QUALITY GATE REVIEW — x\"}]}"
  mutant ociosa-90s     'if [ "$_rd_idle_for" -lt "$_rd_idle" ]; then' 'if false; then' "FAKE_ROSTER=$(mk_roster active "$ACTIVE_BUSY")"
  mutant rotulo-da-encarnacao '*$'"'"'\n'"'"'"task-redelivered:$_rd_woke_e"$'"'"'\n'"'"'*)' '*$'"'"'\n'"'"'"NUNCA"$'"'"'\n'"'"'*)' "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"open\",\"labels\":[\"task-redelivered:$WOKE\"]}]"
  mutant teto           'if [ "$_rd_nlab" -ge "$_rd_max" ]; then' 'if false; then' "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"open\",\"labels\":[\"task-redelivered:1\",\"task-redelivered:2\",\"task-redelivered:3\"]}]"
  mutant so-active      'if [ "$_rd_state" != "active" ]; then' 'if false; then' "FAKE_ROSTER=$(mk_roster creating "$ACTIVE_IDLE")"
  mutant bead-fechada   '[ "$_rd_st" = "closed" ] && continue' ':' "FAKE_VB_JSON=[{\"id\":\"ga-vb1\",\"status\":\"closed\",\"labels\":[]}]"
  mutant tarefa-completa '"Run those commands and then exit your session."*) ;;' '*) ;;' "FAKE_COMMENTS_JSON=$(mk_comments "${TASK_TEXT%$TASK_TAIL}")"
  mutant so-remoto      'case "$_rd_sid" in gate-reviewer-remote-*) ;; *) continue ;; esac' 'case "$_rd_sid" in *) ;; esac' "SLOT_SID=gate-reviewer-gawisp1" "FAKE_ROSTER=$(mk_roster active "$ACTIVE_IDLE" | sed 's/gate-reviewer-remote-mini16-gawisp2cm48z/gate-reviewer-gawisp1/')"
  mutant chave-desliga  'case "${GATE_REMOTE_REDELIVER:-}" in 0) return 0 ;; esac' ':' "GATE_REMOTE_REDELIVER=0"
  # o rótulo que falha NÃO pode ser ignorado: o mutante troca o teste do rc por «sempre ok»
  mutant rotulo-falha   'if ! bd -C "$GC_CITY" label add "$_rd_vb" "task-redelivered:$_rd_woke_e" -q >/dev/null 2>&1; then' 'bd -C "$GC_CITY" label add "$_rd_vb" "task-redelivered:$_rd_woke_e" -q >/dev/null 2>&1 || true; if false; then' "FAKE_LABEL_ADD_RC=1"
  # desfazer o rótulo quando o envio falha: sem isso a encarnação nunca mais é atendida
  FNX="$SB/fn.sem-desfazer.txt"
  python3 -I - "$FN" "$FNX" <<'PY'
import sys
t = open(sys.argv[1], encoding='utf-8').read()
old = 'bd -C "$GC_CITY" label remove "$_rd_vb" "task-redelivered:$_rd_woke_e" -q >/dev/null 2>&1 || true'
assert t.count(old) == 1
open(sys.argv[2], 'w', encoding='utf-8').write(t.replace(old, ':', 1))
PY
  run_case mut-sem-desfazer "FAKE_SUBMIT_RC=1"
  if ! grep -q '^bd .*label remove ga-vb1 task-redelivered:' "$FAKE_LOG"; then ok "mutante sem-desfazer morto: sem o rollback o rótulo fica (o teste 3 o denuncia)"; else bad "mutante sem-desfazer SOBREVIVEU"; fi
  FNX=""
  # ga-zg3mcvv: guardas do resgate do 16/MBP. O run_case acima roda com GATE_REMOTE_POKE=0 (`GATE_REMOTE_POKE=` o religa por caso); os cenários estão em gate-remote-redeliver-idle.selftest.sh e aqui cada guarda
  # tem que ser a que segura o seu cenário (apagou a guarda → o cenário passa a ENVIAR).
  HZ=gate-reviewer-remote-gawisp2cm48z; POKE_ON="GATE_REMOTE_POKE="
  HZR() { mk_roster "$@" | sed 's/gate-reviewer-remote-mini16-gawisp2cm48z/gate-reviewer-remote-gawisp2cm48z/;s/gate-reviewer-remote-mini16/gate-reviewer-remote/'; }
  NQP='{"ok":true,"counts":{"pending":1},"pending":[{"message":"QUALITY GATE REVIEW — x"}],"in_flight":[]}'
  NQPF='{"ok":true,"counts":{"pending":1,"in_flight":1},"pending":[{"message":"QUALITY GATE REVIEW — x"}],"in_flight":[{"message":"QUALITY GATE REVIEW — x"}]}'
  STAMPED="FAKE_SESS_JSON=$(mk_sess "$WOKE" "$((WOKE + 40))")"; RECENT="FAKE_ROSTER=$(mk_roster active "$((NOW - 120))")"
  vbl() { printf '[{"id":"ga-vb1","status":"open","labels":[%s]}]' "$1"; }
  run_case pend-in-flight "$POKE_ON" "FAKE_NUDGE_JSON=$NQPF"
  expect_noop "tarefa pendente E em voo (16): não cutuca, espera a confirmação"
  mutant poke-so-16-mbp '"${GATE_REMOTE_MINI16_TEMPLATE:-gate-reviewer-remote-mini16}"-*|"${GATE_REMOTE_MBP_TEMPLATE:-gate-reviewer-remote-mbp}"-*) _rd_spool=1 ;;' '*) _rd_spool=1 ;;' "$POKE_ON" "SLOT_SID=$HZ" "FAKE_ROSTER=$(HZR active "$ACTIVE_IDLE")" "FAKE_NUDGE_JSON=$NQP"
  mutant poke-chave-env 'case "${GATE_REMOTE_POKE:-}" in 0) _rd_poke_on=0 ;; esac' ':' "FAKE_NUDGE_JSON=$NQP"
  touch "$CITY/.gc/gate-remote-poke.off"
  mutant poke-chave-arquivo '[ -e "${GC_CITY:-}/.gc/gate-remote-poke.off" ] && _rd_poke_on=0' ':' "$POKE_ON" "FAKE_NUDGE_JSON=$NQP"
  rm -f "$CITY/.gc/gate-remote-poke.off"
  mutant carimbo-ocioso-150s 'if [ "$_rd_spool" != "1" ] || [ "$_rd_idle_for" -lt "$_rd_served" ]; then' 'if [ "$_rd_spool" != "1" ]; then' "$POKE_ON" "$STAMPED" "$RECENT"
  mutant carimbo-so-16-mbp 'if [ "$_rd_spool" != "1" ] || [ "$_rd_idle_for" -lt "$_rd_served" ]; then' 'if [ "$_rd_idle_for" -lt "$_rd_served" ]; then' "$POKE_ON" "$STAMPED" "SLOT_SID=$HZ" "FAKE_ROSTER=$(HZR active "$ACTIVE_IDLE")"
  mutant pendente-so-16-mbp 'if [ "$_rd_spool" = "1" ] && [ "${_rd_pc##* }" = "0" ]; then' 'if [ "${_rd_pc##* }" = "0" ]; then' "$POKE_ON" "SLOT_SID=$HZ" "FAKE_ROSTER=$(HZR active "$ACTIVE_IDLE")" "FAKE_NUDGE_JSON=$NQP"
  mutant pendente-nao-em-voo 'if [ "$_rd_spool" = "1" ] && [ "${_rd_pc##* }" = "0" ]; then' 'if [ "$_rd_spool" = "1" ]; then' "$POKE_ON" "FAKE_NUDGE_JSON=$NQPF"
  mutant poke-rotulo-da-encarnacao '*$'"'"'\n'"'"'"task-poked:$_pk_woke"$'"'"'\n'"'"'*)' '*$'"'"'\n'"'"'"NUNCA"$'"'"'\n'"'"'*)' "$POKE_ON" "FAKE_NUDGE_JSON=$NQP" "FAKE_VB_JSON=$(vbl "\"task-poked:$WOKE\"")"
  mutant poke-teto 'if [ "$_pk_n" -ge "$_pk_max" ]; then' 'if false; then' "$POKE_ON" "FAKE_NUDGE_JSON=$NQP" "FAKE_VB_JSON=$(vbl '"task-poked:1","task-poked:2","task-poked:3"')"
  mutant poke-rotulo-falha 'if ! bd -C "$GC_CITY" label add "$_pk_vb" "task-poked:$_pk_woke" -q >/dev/null 2>&1; then' 'bd -C "$GC_CITY" label add "$_pk_vb" "task-poked:$_pk_woke" -q >/dev/null 2>&1 || true; if false; then' "$POKE_ON" "FAKE_NUDGE_JSON=$NQP" FAKE_LABEL_ADD_RC=1
  # desfazer o rótulo quando o envio é recusado, e MANTÊ-LO quando estoura o tempo: dois mutantes que se denunciam pela presença/ausência do `label remove`
  rm_mutant() { # <nome> <trecho> <troca> <rc do envio> <1 = o remove tem que SUMIR, 0 = tem que APARECER>
    local name="$1" old="$2" new="$3" src="$4" want="$5"; FNX="$SB/fn.$name.txt"
    if ! python3 -I - "$FN" "$FNX" "$old" "$new" <<'PY'
import sys
src, out, old, new = sys.argv[1:5]
t = open(src, encoding='utf-8').read()
sys.exit(3) if t.count(old) != 1 else open(out, 'w', encoding='utf-8').write(t.replace(old, new, 1))
PY
    then bad "mutante $name: o trecho a trocar não aparece exatamente uma vez (o teste ficou desatualizado)"; FNX=""; return 0; fi
    run_case "mut-$name" "$POKE_ON" "FAKE_NUDGE_JSON=$NQP" "FAKE_SUBMIT_RC=$src"
    local n; n=$(grep -c '^bd .*label remove ga-vb1 task-poked:' "$FAKE_LOG" || true)
    if { [ "$want" = "1" ] && [ "$n" = "0" ]; } || { [ "$want" = "0" ] && [ "$n" != "0" ]; }; then ok "mutante $name morto"; else bad "mutante $name SOBREVIVEU (label remove=$n)"; fi
    FNX=""
  }
  rm_mutant poke-sem-desfazer 'bd -C "$GC_CITY" label remove "$_pk_vb" "task-poked:$_pk_woke" -q >/dev/null 2>&1 || true' ':' 1 1
  rm_mutant poke-timeout-mantem 'elif [ "$_pk_rc" = "124" ] || [ "$_pk_rc" = "137" ]; then' 'elif false; then' 137 0
fi

trap - ERR
echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ] || exit 1
exit 0
