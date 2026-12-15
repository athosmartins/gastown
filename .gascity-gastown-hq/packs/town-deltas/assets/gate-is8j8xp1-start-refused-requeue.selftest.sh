#!/usr/bin/env bash
# gate-is8j8xp1-start-refused-requeue.selftest.sh (ga-is8j8xp.1, fatia A da ga-is8j8xp)
#
# Prova: um revisor REMOTO (gate-reviewer-remote*) que continua 'start-pending'/'creating' além de um
# prazo curto (GATE_START_REFUSED_AFTER_SECS, padrão 120 s) E cujo start o supervisor já registrou como
# recusado (op=start com outcome=provider_error ou deferred_by_wake_budget em ~/.gc/supervisor.log) é
# fechado pelo gate e a rodada é re-enfileirada NA HORA (REQUEUE_REASON=start-refused), em vez de esperar
# o lease vencer (mediana medida 14,2 min, máx 25,1 — 20 admissões entre 14/12 09:00 e 15/12 09:00).
#
# BUG (medido por gastown.dog-3, conferido por gastown.dog-2 em .gc/logs/quality-gate-dispatcher.log):
# gate_phase_c_all_pending_closed trata a sessão LISTADA como «não confirmada morta» ("run keeps waiting")
# e só o reconciler, ao vencer o lease, a fecha; só então a Fase C diz «confirmed closed» e re-enfileira.
#
# SEGURANÇA (3 estados; sob dúvida, INERTE = esperar como hoje, NUNCA fechar nem re-entregar): só age
# com «nunca foi active» PROVADO — roster lido OK + linha da sessão em start-pending/creating + recusa
# registrada como o ÚLTIMO op=start da sessão e NENHum op=start com outcome=success dela. Roster
# ilegível, relógio/idade ilegível, log do supervisor ausente/ilegível, sessão 'active', sessão local,
# retentativa em voo (último op=start = start_enqueued), close que falha e fechamento não confirmado
# por NOVA leitura do roster → nada é re-enfileirado.
#
# Estratégia (convenção SELFTEST-EXTRACT deste repo): extrai os blocos vivos do dispatcher e os roda
# verbatim no /bin/bash do host (3.2), com bd/warn/log/gate_finalize_run/gc_json_or_unknown trocados por
# stubs; `gc` é um binário de mentira no PATH (o dispatcher chama `timeout ... gc session close`).
#
# Sai 0 sse toda asserção vale.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
REAL_BASH="/bin/bash"

PASS=0; FAIL=0; FAILED_MSGS=""
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; FAILED_MSGS="${FAILED_MSGS}  ✗ ${1%% — log:*}"$'\n'; }

echo "== gate-is8j8xp1-start-refused-requeue.selftest =="

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -x "$REAL_BASH" ] || { echo "FATAL: $REAL_BASH not found" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found" >&2; exit 2; }
command -v timeout >/dev/null 2>&1 || { echo "FATAL: timeout not found" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/is8j8xp1-selftest.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

extract_block() {
  sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1" | sed '1d;$d'
}

FN_CLOSED="$(extract_block "$DISPATCHER" "reviewer-session-confirmed-closed-fn")"
FN_CLASSIFY="$(extract_block "$DISPATCHER" "phase-c-closed-reviewer-classify-fn")"
DECISION="$(extract_block "$DISPATCHER" "phase-c-verdict-decision")"
if [ -z "$FN_CLOSED" ] || [ -z "$FN_CLASSIFY" ] || [ -z "$DECISION" ]; then
  echo "FATAL: could not extract blocks (closed=${#FN_CLOSED} classify=${#FN_CLASSIFY} decision=${#DECISION}) — sentinel moved?" >&2
  exit 2
fi

# Relógio fixo: a sessão nasce em T0 = 2026-12-15T10:00:00Z (epoch 1797328800); "agora" = T0 + idade.
T0=1797328800
CREATED="2026-12-15T10:00:00Z"
SID="gate-reviewer-remote-mbp-adhoc-aaa1111111"

# gc de mentira (o dispatcher chama `timeout -k 5 N gc --city X session close <sid>`)
FAKEBIN="$WORK/bin"; mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/gc" <<'FAKEGC'
#!/bin/sh
echo "gc:$*" >> "${LOG:?}"
case "$*" in
  *"session close"*) exit "${GC_CLOSE_RC:-0}" ;;
esac
exit 0
FAKEGC
chmod +x "$FAKEBIN/gc"

row() {  # row <nome> <template> <state> <closed> <created_at>
  printf '{"id":"ga-wisp-x","name":"%s","session_name":"%s","template":"%s","agent_name":"%s","state":"%s","closed":%s,"created_at":"%s"}' \
    "$1" "$1" "$2" "$1" "$3" "$4" "$5"
}
roster() { printf '[%s]' "$1"; }

# run_case <rotulo> <idade-s> <log-supervisor|NONE> <roster-1> <roster-2> <roster-3>
#   roster-N = JSON da N-ésima `session list` (vazio = ilegível); a 1ª é a da varredura, a 2ª a releitura
#   ANTES do close, a 3ª a releitura DEPOIS do close. Repete a última se faltar.
# Env opcional: SLOT_SID, GC_CLOSE_RC, EXTRA_ENV (atribuições para o bloco).
# Saída: $WORK/case.log (linhas do stub) e $WORK/case.out.
run_case() {
  local label="$1" age="$2" suplog="$3" r1="$4" r2="${5-__same__}" r3="${6-__same__}" f="$WORK/case.sh"
  [ "$r2" = "__same__" ] && r2="$r1"
  [ "$r3" = "__same__" ] && r3="$r2"
  printf '%s' "$r1" > "$WORK/roster.1"; printf '%s' "$r2" > "$WORK/roster.2"; printf '%s' "$r3" > "$WORK/roster.3"
  : > "$WORK/roster.n"; : > "$WORK/case.log"
  if [ "$suplog" = "NONE" ]; then rm -f "$WORK/supervisor.log"; else printf '%s' "$suplog" > "$WORK/supervisor.log"; fi
  cat > "$f" <<COMMON
set -euo pipefail
GC_CITY="$WORK/city"; mkdir -p "\$GC_CITY/.gc"; GATE_RUN_ID="test-run-1"; BRANCH="fake-branch"
PC_TIMEOUT_MIN=50
GATE_SUPERVISOR_LOG="$WORK/supervisor.log"
GATE_START_REFUSED_NOW=$((T0 + age))
${EXTRA_ENV:-:}
export PATH="$FAKEBIN:\$PATH"
: "\${LOG:?}"
bd() {
  case " \$* " in
    *" query "*) printf '[]'; return 0 ;;
    *" show vb-1 "*) echo '{"status":"open"}'; return 0 ;;
  esac
  echo "bd:\$*" >> "\$LOG"; return 0
}
gc_json_or_unknown() {
  local n; n=\$(( \$(wc -l < "$WORK/roster.n") + 1 )); echo x >> "$WORK/roster.n"
  [ "\$n" -gt 3 ] && n=3
  local out; out=\$(cat "$WORK/roster.\$n")
  [ -n "\$out" ] || return 1
  printf '%s' "\$out"; return 0
}
warn() { echo "warn:\$*" >> "\$LOG"; }
log()  { echo "log:\$*" >> "\$LOG"; }
gate_finalize_run() {
  echo "finalize_called:QUOTA_REQUEUE=\${QUOTA_REQUEUE}:REQUEUE_REASON=\${REQUEUE_REASON}:OVERALL_VERDICT=\${OVERALL_VERDICT:-unset}" >> "\$LOG"
}
QUOTA_REQUEUE=0; REQUEUE_REASON="quota"
REQUIRED_REVIEWERS=1; PC_TIMEOUT_SECS=3000; VERDICTS_RECEIVED=0; ANY_FAIL=0
PC_ELAPSED=$age
VERDICT_BEAD_IDS=(vb-1); SESSION_IDS=(${SLOT_SID:-$SID})
COMMON
  {
    printf '%s\n' "$FN_CLOSED" "$FN_CLASSIFY"
    echo 'for _dummy in 1; do'
    printf '%s\n' "$DECISION"
    echo 'done'
    echo 'echo REACHED_END >> "$LOG"'
  } >> "$f"
  LOG="$WORK/case.log" "$REAL_BASH" "$f" > "$WORK/case.out" 2>&1
  CASE_RC=$?
  echo "── $label ──"
}

finalized()   { grep -q "^finalize_called:QUOTA_REQUEUE=1:REQUEUE_REASON=start-refused" "$WORK/case.log"; }
any_finalize(){ grep -q "^finalize_called:" "$WORK/case.log"; }
closed_n()    { grep -c "^gc:.*session close $1\$" "$WORK/case.log" || true; }
sup_line()    { printf 'session lifecycle: op=start wave=0 session=%s template=gate-reviewer-remote-mbp outcome=%s duration=29s\n' "$1" "$2"; }
# sup_log <sessão> <outcome> [<sessão> <outcome>]... — várias linhas COM o newline entre elas ($(sup_line)$(sup_line) apaga o \n final de cada uma e cola o log numa linha só)
sup_log()     { local o="" nl=$'\n'; while [ "$#" -ge 2 ]; do o="${o}$(sup_line "$1" "$2")${nl}"; shift 2; done; printf '%s' "$o"; }

PENDING="$(roster "$(row "$SID" gate-reviewer-remote-mbp start-pending false "$CREATED")")"
CREATING="$(roster "$(row "$SID" gate-reviewer-remote-mbp creating false "$CREATED")")"
ACTIVE="$(roster "$(row "$SID" gate-reviewer-remote-mbp active false "$CREATED")")"
GONE="$(roster "")"      # roster legível e vazio: a sessão sumiu depois do close
REFUSED_LOG="$(sup_log "$SID" start_enqueued "$SID" provider_error)"

# ── 1. O BUG: start recusado (provider_error), sessão presa em start-pending há 300 s → fecha e re-enfileira JÁ ──
run_case "1. provider_error + start-pending há 300 s → fecha a sessão e re-enfileira (start-refused)" 300 "$REFUSED_LOG" "$PENDING" "$PENDING" "$GONE"
if [ "$CASE_RC" -eq 0 ]; then ok "bloco sai 0"; else bad "bloco saiu $CASE_RC — $(tr '\n' ';' < "$WORK/case.log"; cat "$WORK/case.out")"; fi
if finalized; then ok "re-enfileirou com REQUEUE_REASON=start-refused SEM esperar o lease (elapsed=300 s) — ESTE É O CONSERTO"
else bad "NÃO re-enfileirou o start recusado — log: $(tr '\n' ';' < "$WORK/case.log")"; fi
if [ "$(closed_n "$SID")" = "1" ]; then ok "fechou a sessão exatamente uma vez (gc session close $SID)"
else bad "esperava 1 'gc session close $SID', houve $(closed_n "$SID") — log: $(tr '\n' ';' < "$WORK/case.log")"; fi

# ── 2. deferred_by_wake_budget também é recusa registrada; e 'creating' também conta ──
run_case "2. deferred_by_wake_budget + creating → fecha e re-enfileira" 300 "$(sup_line "$SID" deferred_by_wake_budget)" "$CREATING" "$CREATING" "$GONE"
if finalized && [ "$(closed_n "$SID")" = "1" ]; then ok "re-enfileirou e fechou (deferred_by_wake_budget, state=creating)"
else bad "esperava start-refused + 1 close — log: $(tr '\n' ';' < "$WORK/case.log")"; fi

# ── 3. INERTE: jovem demais (60 s < 120 s) ──
run_case "3. start-pending há só 60 s → continua esperando" 60 "$REFUSED_LOG" "$PENDING"
if any_finalize; then bad "re-enfileirou uma sessão com 60 s de idade"; else ok "não re-enfileirou (abaixo do prazo)"; fi
if [ "$(closed_n "$SID")" = "0" ]; then ok "não fechou a sessão"; else bad "fechou a sessão cedo demais"; fi
if grep -q "still in flight" "$WORK/case.log"; then ok "segue a espera de sempre ('still in flight')"; else bad "faltou a linha 'still in flight' — $(tr '\n' ';' < "$WORK/case.log")"; fi

# ── 4. INERTE: sessão 'active' nunca é fechada nem re-entregue, mesmo com recusa antiga no log ──
run_case "4. sessão active (recusa antiga no log) → não mexe" 300 "$REFUSED_LOG" "$ACTIVE"
if any_finalize; then bad "re-enfileirou uma sessão ACTIVE"; else ok "sessão active não re-enfileirada"; fi
if [ "$(closed_n "$SID")" = "0" ]; then ok "sessão active não fechada"; else bad "FECHOU uma sessão active"; fi

# ── 5. INERTE: roster ilegível ──
run_case "5. roster ilegível → espera, sem fechar" 300 "$REFUSED_LOG" ""
if any_finalize; then bad "re-enfileirou com o roster ilegível"; else ok "roster ilegível não re-enfileira"; fi
if [ "$(closed_n "$SID")" = "0" ]; then ok "nada fechado"; else bad "fechou com o roster ilegível"; fi

# ── 6. INERTE: log do supervisor ausente ──
run_case "6. log do supervisor ausente → espera, sem fechar, e DIZ por quê" 300 NONE "$PENDING"
if any_finalize; then bad "re-enfileirou sem poder ler o log do supervisor"; else ok "log ausente não re-enfileira"; fi
if [ "$(closed_n "$SID")" = "0" ]; then ok "nada fechado"; else bad "fechou sem poder ler o log do supervisor"; fi
if grep -qi "supervisor" "$WORK/case.log"; then ok "o log do dispatcher menciona o log do supervisor ilegível"; else bad "silêncio: nenhuma linha diz que o log do supervisor não foi lido — $(tr '\n' ';' < "$WORK/case.log")"; fi

# ── 7. INERTE: nenhuma linha do supervisor para esta sessão ──
run_case "7. log sem linha desta sessão → espera" 300 "$(sup_line gate-reviewer-remote-mbp-adhoc-zzz9999999 provider_error)" "$PENDING"
if any_finalize || [ "$(closed_n "$SID")" != "0" ]; then bad "agiu sem recusa registrada para a sessão"; else ok "sem recusa registrada, não age"; fi

# ── 8. INERTE: já esteve active (op=start success antes) → não é «nunca foi active» ──
run_case "8. já teve start success → não fecha" 300 "$(sup_log "$SID" start_enqueued "$SID" success "$SID" start_enqueued "$SID" provider_error)" "$PENDING"
if any_finalize || [ "$(closed_n "$SID")" != "0" ]; then bad "fechou uma sessão que já esteve active"; else ok "sessão que já subiu uma vez não é tratada como start recusado"; fi

# ── 9. INERTE: retentativa em voo (último op=start = start_enqueued) ──
run_case "9. último op=start é start_enqueued (retentativa em voo) → espera" 300 "$(sup_log "$SID" provider_error "$SID" start_enqueued)" "$PENDING"
if any_finalize || [ "$(closed_n "$SID")" != "0" ]; then bad "fechou uma sessão com retentativa de start em voo"; else ok "retentativa em voo não é recusa"; fi

# ── 10. INERTE: sessão LOCAL (a fatia é do revisor remoto) ──
LSID="gate-reviewer-adhoc-bbb2222222"
LOCAL="$(roster "$(row "$LSID" gate-reviewer start-pending false "$CREATED")")"
SLOT_SID="$LSID" run_case "10. revisor LOCAL start-pending há 300 s com recusa → não é desta fatia" 300 "$(sup_line "$LSID" provider_error)" "$LOCAL"
if any_finalize || [ "$(closed_n "$LSID")" != "0" ]; then bad "tratou revisor local como start recusado"; else ok "revisor local fica como estava (espera o boot de até 20 min, ga-hmagfdk)"; fi

# ── 11. INERTE: a releitura ANTES do close mostra a sessão active (subiu entre as duas leituras) ──
run_case "11. a releitura antes do close já mostra active → não fecha" 300 "$REFUSED_LOG" "$PENDING" "$ACTIVE"
if any_finalize || [ "$(closed_n "$SID")" != "0" ]; then bad "fechou/re-enfileirou uma sessão que subiu entre a varredura e o close"; else ok "sessão que subiu entre as leituras não é fechada"; fi

# ── 12. INERTE: o close falha ──
GC_CLOSE_RC=1 run_case "12. gc session close falha → não re-enfileira" 300 "$REFUSED_LOG" "$PENDING" "$PENDING" "$GONE"
if any_finalize; then bad "re-enfileirou sem ter fechado a sessão"; else ok "close falhou → espera (a próxima varredura tenta de novo)"; fi

# ── 13. INERTE: fechamento NÃO confirmado — releitura depois do close ilegível ──
run_case "13. releitura depois do close ilegível → não re-enfileira" 300 "$REFUSED_LOG" "$PENDING" "$PENDING" ""
if any_finalize; then bad "re-enfileirou sem confirmar o fechamento"; else ok "fechamento não confirmado não re-enfileira"; fi

# ── 14. INERTE: depois do close a sessão segue start-pending e não closed ──
run_case "14. depois do close a sessão continua start-pending → não re-enfileira" 300 "$REFUSED_LOG" "$PENDING" "$PENDING" "$PENDING"
if any_finalize; then bad "re-enfileirou com a sessão ainda viva no roster"; else ok "sessão ainda no roster não é confirmada fechada"; fi

# ── 15. INERTE: created_at ilegível → idade desconhecida ──
BADTS="$(roster "$(row "$SID" gate-reviewer-remote-mbp start-pending false "ontem à tarde")")"
run_case "15. created_at ilegível → espera" 300 "$REFUSED_LOG" "$BADTS"
if any_finalize || [ "$(closed_n "$SID")" != "0" ]; then bad "agiu com a idade da sessão ilegível"; else ok "idade ilegível não age"; fi

# ── 16. prefixo de nome: recusa de OUTRA sessão cujo nome começa igual não vale ──
run_case "16. linha do supervisor de 'aaa11111110' não vale para 'aaa1111111'" 300 "$(sup_line "${SID}0" provider_error)" "$PENDING"
if any_finalize || [ "$(closed_n "$SID")" != "0" ]; then bad "casou o nome por prefixo"; else ok "o nome é casado inteiro"; fi

# ── 17. o interruptor GATE_START_REFUSED=0 devolve o comportamento de antes ──
EXTRA_ENV='GATE_START_REFUSED=0' run_case "17. GATE_START_REFUSED=0 → comportamento de antes (espera)" 300 "$REFUSED_LOG" "$PENDING"
if any_finalize || [ "$(closed_n "$SID")" != "0" ]; then bad "agiu com o interruptor desligado"; else ok "desligado: nada muda"; fi

echo ""
# o resumo das falhas vai no FIM (a saída longa dos casos é cortada por quem lê só o rabo — repro-lock --expect)
if [ "$FAIL" -ne 0 ]; then echo "FALHAS:"; printf '%s' "$FAILED_MSGS"; fi
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
