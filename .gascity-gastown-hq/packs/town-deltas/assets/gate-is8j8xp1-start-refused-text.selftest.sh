#!/usr/bin/env bash
# gate-is8j8xp1-start-refused-text.selftest.sh (ga-is8j8xp.1, parte C da fatia A+C de ga-is8j8xp)
#
# Prova o TEXTO e o MECANISMO da re-fila de um start recusado (REQUEUE_REASON=start-refused) no
# infra-requeue-block do dispatcher:
#   · a bead de veredito, o marcador e a bead gate-run dizem que a sessão NUNCA ABRIU e citam o motivo
#     que o supervisor registrou; nenhuma delas diz «died mid-review» (nesta classe ninguém começou
#     uma revisão: 20 de 20 admissões medidas em 24 h tinham 0 chamadas no remote-shim-mbp.log);
#   · o mecanismo é o mesmo de sempre: a bead de veredito vira REQUEUED, o marcador volta a `queued`
#     (com a espera de retentativa), o bloco sai 0 sob `set -e -u`, mesmo sem PC_START_REFUSED_SID/WHY;
#   · não-regressão: dead-reviewer segue com o texto «died mid-review» de antes.
# O lado do contador (a Fase C só chega a start-refused com «nunca foi active» provado e o fechamento
# confirmado) é do gate-is8j8xp1-start-refused-requeue.selftest.sh.
#
# Estratégia: o bloco vivo `infra-requeue-block` extraído por sentinela, com as funções reais da lib
# (GATE_DISPATCHER_LIB_ONLY=1) e só bd/notify/log/warn/set_gate_status trocados, contra um marcador com
# estado. Sai 0 sse toda asserção vale. Roda no /bin/bash 3.2.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"

PASS=0; FAIL=0; FAILED_MSGS=""
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; FAILED_MSGS="${FAILED_MSGS}  ✗ ${1}"$'\n'; }
has() { printf '%s' "$1" | grep -qF -- "$2"; }   # has <haystack> <needle>

echo "== gate-is8j8xp1-start-refused-text.selftest =="
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }

if /bin/bash -n "$DISPATCHER" 2>/dev/null; then ok "dispatcher parses under /bin/bash (3.2)"; else bad "dispatcher does NOT parse under /bin/bash 3.2"; fi

GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" || { echo "FATAL: could not source dispatcher in lib-only mode" >&2; exit 2; }
set +e

extract_block() { sed -n "/# SELFTEST-EXTRACT ${2}: BEGIN/,/# SELFTEST-EXTRACT ${2}: END/p" "$1" | sed '1d;$d'; }

MARKER_ID="m-is8j8xp1"; BEAD_ID="bead-is8j8xp1"; BEAD_CITY="test-city"; GC_CITY="test-city"
GATE_RUN_ID="gr-is8j8xp1"; BRANCH="fix/ga-fixture"
GATE_RETRY_COOLDOWN_SECONDS=900

new_case() {
  WARN_LOG=""; STATUS_LOG=""; NOTIFY_LOG=""; COMMENT_LOG=""; CLOSE_LOG=""; LOG_LOG=""
  MARK_LABELS="type:quality-gate-marker gate-status:dispatching"
}
marker_json() {
  local l first=1 labs=""
  for l in $MARK_LABELS; do [ "$first" = 1 ] || labs="$labs,"; first=0; labs="$labs\"$l\""; done
  printf '[{"id":"%s","status":"open","labels":[%s]}]' "$MARKER_ID" "$labs"
}
strip_gate_status() { local out="" l; for l in $MARK_LABELS; do case "$l" in gate-status:*) ;; *) out="$out $l" ;; esac; done; MARK_LABELS="${out# }"; return 0; }
final_gs() { local out="" l; for l in $MARK_LABELS; do case "$l" in gate-status:*) out="$out $l" ;; esac; done; printf '%s' "${out# }"; }
bd() {
  case "${3:-}" in
    show)
      if [ "${4:-}" = "$MARKER_ID" ]; then marker_json; return 0; fi
      printf '[{"id":"%s","status":"open","labels":[]}]' "${4:-}"; return 0 ;;
    label)
      if [ "${5:-}" = "$MARKER_ID" ]; then
        case "${4:-}" in
          add) MARK_LABELS="$MARK_LABELS ${6:-}" ;;
          remove) local out="" l; for l in $MARK_LABELS; do [ "$l" = "${6:-}" ] || out="$out $l"; done; MARK_LABELS="${out# }" ;;
        esac
      fi
      return 0 ;;
    comment) COMMENT_LOG="$COMMENT_LOG|${4:-}: ${5:-}"; return 0 ;;
    close)   CLOSE_LOG="$CLOSE_LOG|${4:-}: ${6:-}"; return 0 ;;
  esac
  return 0
}
set_gate_status() {
  STATUS_LOG="$STATUS_LOG|$1:$2"
  if [ "$1" = "$MARKER_ID" ]; then strip_gate_status; MARK_LABELS="$MARK_LABELS gate-status:$2"; fi
  return 0
}
warn()   { WARN_LOG="$WARN_LOG|$*"; return 0; }
log()    { LOG_LOG="$LOG_LOG|$*"; return 0; }
err()    { WARN_LOG="$WARN_LOG|ERR:$*"; return 0; }
notify() { NOTIFY_LOG="$NOTIFY_LOG|$*"; return 0; }
quota_reset_eta() { printf 'reset em 2h'; }
declare -F vb_status_action >/dev/null 2>&1 || vb_status_action() { printf 'requeue'; }
dump_state() {
  echo "GS=$(final_gs)"
  echo "STATUS=$STATUS_LOG"
  echo "COMMENTS=$COMMENT_LOG"
  echo "NOTIFY=$NOTIFY_LOG"
  echo "LOG=$LOG_LOG"
  echo "WARN=$WARN_LOG"
}
getl() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p" | head -1; }

INFRA_SRC="$(extract_block "$DISPATCHER" infra-requeue-block)"
[ -n "$INFRA_SRC" ] || { echo "FATAL: infra-requeue-block sentinel block not found (moved/renamed?)" >&2; exit 2; }
eval "run_infra_block() {
$INFRA_SRC
}"

# run_infra <REQUEUE_REASON> [<PC_START_REFUSED_SID> <PC_START_REFUSED_WHY>] — sob `set -e -u`, como o dispatcher;
# sem os dois últimos argumentos as variáveis ficam NÃO DEFINIDAS (o bloco não pode quebrar por isso).
run_infra() {
  local _r="$1"; shift
  OUT=$( set -eu; QUOTA_REQUEUE=1; REQUEUE_REASON="$_r"; VERDICT_BEAD_IDS=("vb-is8j8xp1")
         if [ "$#" -ge 2 ]; then PC_START_REFUSED_SID="$1"; PC_START_REFUSED_WHY="$2"; fi
         run_infra_block; echo "RC=$?"; dump_state ) 2>&1
}

SID="gate-reviewer-remote-mbp-adhoc-aaa1111111"
WHY="host mbp está no teto: 2 de 2 sessões"

echo "── 1. start-refused: o texto diz «nunca abriu», cita o motivo e nunca «died mid-review» ──"
new_case
run_infra start-refused "$SID" "$WHY"
if has "$OUT" "RC=0"; then ok "o bloco sai 0 sob set -e -u"; else bad "o bloco não terminou limpo: [$OUT]"; fi
if [ "$(getl GS)" = "gate-status:queued" ]; then ok "o marcador voltou a gate-status:queued (mesmo mecanismo da re-fila de sempre)"; else bad "marcador não re-enfileirado: GS='$(getl GS)' out=[$OUT]"; fi
CM="$(getl COMMENTS)"
if has "$CM" "|vb-is8j8xp1: VERDICT: REQUEUED"; then ok "a bead de veredito foi estacionada como REQUEUED"; else bad "bead de veredito não estacionada: [$CM]"; fi
if has "$CM" "never started" && has "$CM" "$WHY"; then ok "os comentários dizem que a sessão nunca abriu e citam o motivo do supervisor"; else bad "comentários sem «never started» + motivo: [$CM]"; fi
if has "$CM" "$SID"; then ok "o comentário do marcador nomeia a sessão que foi fechada"; else bad "o nome da sessão não aparece nos comentários: [$CM]"; fi
if has "$CM" "NOT a code FAIL" || has "$CM" "not a code FAIL"; then ok "diz que não é FAIL de código"; else bad "falta «not a code FAIL»: [$CM]"; fi
if has "$OUT" "died mid-review"; then bad "disse «died mid-review» para uma sessão que NUNCA abriu: [$OUT]"; else ok "nenhuma linha diz «died mid-review»"; fi
if has "$(getl NOTIFY)" "reviewer morreu"; then bad "a notificação diz que o reviewer morreu"; else ok "a notificação não diz que o reviewer morreu"; fi
if has "$(getl NOTIFY)" "recusou"; then ok "a notificação diz que o host recusou o start"; else bad "notificação sem «recusou»: [$(getl NOTIFY)]"; fi

echo "── 2. start-refused SEM PC_START_REFUSED_SID/WHY definidas → não quebra e diz «no reason recorded» ──"
new_case
run_infra start-refused
if has "$OUT" "RC=0" && [ "$(getl GS)" = "gate-status:queued" ]; then ok "re-enfileira mesmo sem as variáveis (set -u não derruba o bloco)"; else bad "quebrou sem as variáveis: [$OUT]"; fi
if has "$(getl COMMENTS)" "no reason recorded"; then ok "o motivo ausente aparece como «no reason recorded», não como vazio"; else bad "motivo ausente não dito: [$(getl COMMENTS)]"; fi

echo "── 3. NÃO-REGRESSÃO: dead-reviewer segue com o texto de antes ──"
new_case
run_infra dead-reviewer "$SID" "$WHY"
if has "$OUT" "RC=0" && has "$(getl COMMENTS)" "died mid-review"; then ok "dead-reviewer continua dizendo «died mid-review»"; else bad "dead-reviewer mudou: [$(getl COMMENTS)]"; fi
if has "$(getl COMMENTS)" "never started"; then bad "dead-reviewer herdou o texto do start recusado"; else ok "o texto novo não vaza para dead-reviewer"; fi

echo ""
if [ "$FAIL" -ne 0 ]; then echo "FALHAS:"; printf '%s' "$FAILED_MSGS"; fi
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
