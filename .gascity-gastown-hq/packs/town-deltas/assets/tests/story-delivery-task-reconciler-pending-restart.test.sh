#!/usr/bin/env bash
# story-delivery-task-reconciler-pending-restart.test.sh — ga-kqdrpdz.
#
## Contents
#   O bug · O que o teste prova · Como o teste monta o mundo
#
# O BUG. Uma bead gate:passed com delivery:pending-restart foi retida pelo gate
# (quality-gate-dispatcher.sh, ga-l7n3v) porque um daemon de vida longa podia estar
# servindo código ANTERIOR ao merge. O Task reconciler do story-delivery.sh (Step 1b)
# só registrava "has delivery:pending-restart ... NOT closing" a cada sweep e NUNCA
# reconferia: em 10/12 23 das 24 beads WA assim presas tinham todos os daemons já
# reiniciados depois do merge (0 desatualizados), parados há dias, e a meta do Athos
# ("≥95% das mergeadas no ar em ≤2h") saía falsamente vermelha.
#
# O QUE O TESTE PROVA (o reconciler tem de reler os daemons do comentário de retenção):
#   R1  daemon reiniciado DEPOIS do merge (início > entrada do reflog que contém o merge)
#       → o rótulo sai, a prova é comentada e a bead fecha no mesmo sweep.
#   R2  daemon que iniciou ANTES de o merge chegar ao checkout → continua retida.
#   R3  início ilegível (o helper não responde por aquele rótulo) → continua retida.
#   R4  clone fora do checkout (extra_runtime_roots; helper diz UNPINNED) → continua retida.
#   R5  job agendado / rótulo não carregado → nada roda código velho → libera.
#   R6  dois daemons, um novo e um velho → continua retida (todos têm de passar).
#   R7  só OWN-FILE-CHANGED / SYMBOL-CONFIRMED são reconferidos quando existem; sem eles,
#       a lista completa (GUARDED).
#   R8  sem comentário de retenção legível / veredito que não é NEEDS_GUARDED_RESTART /
#       helper mudo / commit do merge desconhecido do checkout → continua retida (3º estado).
#   R9  DRY_RUN não escreve nada.
#   R10 o rótulo que NÃO sai de fato (escrita que não pegou) → não fecha.
#
# COMO O TESTE MONTA O MUNDO. Extrai o bloco REAL do Step 1b de story-delivery.sh (sem
# duplicar código) e o roda com bd/gc/log stubados, um checkout de runtime git de verdade
# cujo reflog de HEAD tem datas controladas (GIT_COMMITTER_DATE), e um helper de sonda
# falso no lugar do daemon-refresh.sh (REFRESH_HELPER) que responde o que o teste manda.
# Protocolo da sonda (o contrato com o daemon-refresh.sh): o reconciler chama
#   PROBE_LSTART_LABELS="<rótulos>" RUNTIME_DIR=<checkout> EXTRA_RUNTIME_ROOTS=<raízes> \
#     bash "$REFRESH_HELPER"
# e lê UMA linha "PROBE_LSTART=<rótulo>=<estado> ..." onde estado é uma época unix (início
# do processo vivo, preso ao checkout), UNPINNED, NOTLOADED ou SCHEDULED. Rótulo ausente =
# "não sei".

# Sem `pipefail` no nível do arquivo (ga-uel7sb): as asserções abaixo são pipes
# `X | grep ...`; o bloco sob teste roda COM pipefail (run_case), como em produção.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"

STORY_DELIVERY_LIB_ONLY=1 source "$DELIVERY" \
  || { echo "FATAL: could not source story-delivery.sh in lib-only mode"; exit 1; }
# o source acima liga set -e/pipefail do script; o teste conduz as próprias asserções.
set +e +o pipefail

export GIT_AUTHOR_NAME=selftest GIT_AUTHOR_EMAIL=selftest@local
export GIT_COMMITTER_NAME=selftest GIT_COMMITTER_EMAIL=selftest@local

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

BLOCK="$(sed -n '/# ── Step 1b: Task\/bug reconciler/,/# ── End Step 1b/p' "$DELIVERY")"
[ -n "$BLOCK" ] || { echo "FAIL: could not extract Step 1b block"; exit 1; }

# Linha do tempo do checkout de runtime (epochs fixos): BASE entra em 1796000000, o merge em
# 1796000100. Um daemon que iniciou em E roda o HEAD da última entrada do reflog ESTRITAMENTE
# anterior a E.
T_BASE=1796000000
T_MERGE=1796000100
E_AFTER=1796000500     # depois do merge  → HEAD era o merge → atualizado
E_BETWEEN=1796000050   # entre BASE e merge → HEAD era BASE → desatualizado
E_ANCIENT=1795999000   # antes de tudo que o reflog lembra → não dá pra provar nada

BEAD_ID="ga-test-task"
RIG_NAME="whatsapp_automation"

# CASE_GUARDED / CASE_OWN usam ${VAR-default} (sem dois-pontos): UNSET → default, vazio → lista vazia
# (liberação da trava, ga-kqdrpdz: com ":-" um CASE_OWN='' caía no default e R7b/R7c/R8f não testavam o vazio).
# hold_comment <merge_sha> <verdict> <guarded> <own> <confirmed> <not_computed>
# O texto que quality-gate-dispatcher.sh grava (linha 12144+) com o "Refresh detail" que o
# daemon-refresh.sh imprime (campos KEY=VALUE em coluna 0, no meio de linhas de log).
hold_comment() {
  local sha="$1" verdict="$2" guarded="$3" own="$4" confirmed="$5" notcomp="$6"
  cat <<EOF
Quality gate PASSED and branch crew/wa-worker/$BEAD_ID merged to $RIG_NAME/main (sha=$sha) (pre_merge_main=0000000000000000000000000000000000000000) — but NOT closing (ga-l7n3v): daemon verification $verdict — hot-path daemon(s) need a guarded restart

A long-lived daemon serving rig '$RIG_NAME' may still be running code older than this merge. Closure is WITHHELD until this is resolved — a dormant merge must never be marked done (ga-l7n3v). Labeled delivery:pending-restart; gate:passed (already set) keeps the Pilot from re-dispatching this bead.
ACTION: perform a guarded/graceful restart of the flagged hot-path daemon(s).

Refresh detail:
[daemon-refresh] changed python files:
[daemon-refresh]   lib/example.py
[daemon-refresh] note: a log line that merely mentions GUARDED=bogus-label must not be read as the field
VERDICT=$verdict
ALL_LABELS=com.test.a com.test.b com.test.c
AFFECTED=$guarded
GUARDED=$guarded
GUARDED_OWN=$own
GUARDED_CLOSURE_ONLY=
GUARDED_SYMBOL_CONFIRMED=$confirmed
GUARDED_SYMBOL_NO_EVIDENCE=
GUARDED_SYMBOL_NOT_COMPUTED=$notcomp
GUARDED_LOCKED_COSMETIC=
LSTART_EPOCHS=
LSTART_UNPINNED=
REASON=hot-path daemon(s) need a guarded restart
PROOF=not_verified
EOF
}

# run_case <name> — lê as variáveis CASE_* (com defaults abaixo), monta o mundo e roda o bloco.
# Saídas: LAST_BD (todas as chamadas bd/gc), PROBE_CALLS (o que o reconciler perguntou ao
# helper), RUN_OUT (o log do bloco).
run_case() {
  local T; T="$(mktemp -d)"
  local BD_LOG="$T/bd.log"; : > "$BD_LOG"
  local RT="$T/runtime"

  # checkout de runtime com reflog de datas controladas
  git init -q -b main "$RT" >/dev/null 2>&1
  ( cd "$RT" && echo a > f.txt && git add f.txt \
      && GIT_AUTHOR_DATE="$T_BASE +0000" GIT_COMMITTER_DATE="$T_BASE +0000" git commit -q -m "base" \
      && echo b >> f.txt && git add f.txt \
      && GIT_AUTHOR_DATE="$T_MERGE +0000" GIT_COMMITTER_DATE="$T_MERGE +0000" git commit -q -m "fix($BEAD_ID): the merge" ) >/dev/null 2>&1
  local MERGE_SHA; MERGE_SHA="$(git -C "$RT" rev-parse HEAD 2>/dev/null)"
  # o repo do STORE (onde a bead mora) — o scan de merge do reconciler lê o assunto dos commits
  git init -q -b main "$T/store" >/dev/null 2>&1
  ( cd "$T/store" && echo x > f.txt && git add f.txt \
      && git commit -q -m "fix($BEAD_ID): synthetic commit for the reconciler" ) >/dev/null 2>&1
  git -C "$T/store" update-ref refs/remotes/origin/main refs/heads/main >/dev/null 2>&1

  local sha_in_comment="${CASE_COMMENT_SHA:-$MERGE_SHA}"
  local COMMENTS_JSON
  if [ -n "${CASE_NO_COMMENT:-}" ]; then
    COMMENTS_JSON='[{"author":"someone","created_at":"2026-12-08T10:00:00Z","text":"unrelated note"}]'
  else
    COMMENTS_JSON="$(jq -n --arg t "$(hold_comment "$sha_in_comment" "${CASE_VERDICT:-NEEDS_GUARDED_RESTART}" \
        "${CASE_GUARDED-com.test.a}" "${CASE_OWN-com.test.a}" "${CASE_CONFIRMED-}" "${CASE_NOTCOMP-}")" \
        '[{"author":"gate","created_at":"2026-12-08T10:00:00Z","text":$t}]')"
  fi

  # helper de sonda falso (substitui o daemon-refresh.sh)
  export PROBE_OUT="$T/probe.out" PROBE_CALLS_FILE="$T/probe.calls" PROBE_RC="${CASE_PROBE_RC:-0}"
  : > "$PROBE_CALLS_FILE"
  if [ "${CASE_PROBE_SILENT:-0}" = "1" ]; then : > "$PROBE_OUT"
  else printf 'PROBE_LSTART=%s\n' "${CASE_PROBE_LINE:-}" > "$PROBE_OUT"; fi
  cat > "$T/helper.sh" <<'HELPER'
#!/usr/bin/env bash
echo "labels=[${PROBE_LSTART_LABELS:-}] runtime=[${RUNTIME_DIR:-}] extra=[${EXTRA_RUNTIME_ROOTS:-}]" >> "$PROBE_CALLS_FILE"
cat "$PROBE_OUT"
exit "${PROBE_RC:-0}"
HELPER
  local REFRESH_HELPER="$T/helper.sh"

  local LABELS_AFTER_JSON='{"id":"'"$BEAD_ID"'","labels":["gate:passed","lane:small"]}'
  local LABELS_BEFORE_JSON='{"id":"'"$BEAD_ID"'","labels":["gate:passed","lane:small","delivery:pending-restart"]}'
  local BD_LIST_JSON='[{"id":"'"$BEAD_ID"'","title":"fix a held thing","status":"open","issue_type":"bug","updated_at":"2020-01-01T00:00:00Z","labels":["gate:passed","lane:small","delivery:pending-restart"]}]'
  local STICKS="${CASE_LABEL_STICKS:-1}"

  bd() {
    echo "bd $*" >> "$BD_LOG"
    case "$*" in
      *" list "*--json*)     printf '%s' "$BD_LIST_JSON" ;;
      *" comments "*--json*) printf '%s' "$COMMENTS_JSON" ;;
      *" show "*--json*)
        if [ "$STICKS" = "1" ] && grep -q "label remove $BEAD_ID delivery:pending-restart" "$BD_LOG"; then
          printf '[%s]' "$LABELS_AFTER_JSON"
        else
          printf '[%s]' "$LABELS_BEFORE_JSON"
        fi ;;
    esac
    return 0
  }
  gc()   { echo "gc $*" >> "$BD_LOG"; }
  log()  { echo "LOG $*" >> "$T/run.log"; }
  warn() { echo "WARN $*" >> "$T/run.log"; }
  err()  { echo "ERR $*" >> "$T/run.log"; }
  # o runbook do rig (story-delivery.sh o define depois do ponto lib-only)
  get_runbook_field() {
    case "$2" in
      runtime_dir)         printf '%s\n' "$RT" ;;
      extra_runtime_roots) printf '%s\n' "${CASE_EXTRA_ROOTS:-}" ;;
      *) : ;;
    esac
  }

  local GC_CITY="$T/city"
  local DELIVERY_LOG="$T/delivery.jsonl"
  local FORCE_STORY_ID=""
  local DRY_RUN="${CASE_DRY_RUN:-0}"
  local ALL_STORES="$T/store"
  local RIG_LIST_JSON="{\"rigs\":[{\"name\":\"$RIG_NAME\",\"path\":\"$T/store\",\"default_branch\":\"main\"}]}"

  local TASK_COUNT=0
  ( set -o pipefail; eval "$BLOCK"; echo "TASK_COUNT=$TASK_COUNT" ) > "$T/out.txt" 2>&1
  LAST_BD="$(cat "$BD_LOG" 2>/dev/null)"
  PROBE_CALLS="$(cat "$PROBE_CALLS_FILE" 2>/dev/null)"
  RUN_OUT="$(cat "$T/run.log" 2>/dev/null; cat "$T/out.txt" 2>/dev/null)"

  unset -f bd gc log warn err get_runbook_field
  rm -rf "$T"
}

reset_case() {
  unset CASE_COMMENT_SHA CASE_NO_COMMENT CASE_VERDICT CASE_GUARDED CASE_OWN CASE_CONFIRMED \
        CASE_NOTCOMP CASE_PROBE_LINE CASE_PROBE_SILENT CASE_PROBE_RC CASE_EXTRA_ROOTS \
        CASE_DRY_RUN CASE_LABEL_STICKS
}

RELEASED()   { echo "$LAST_BD" | grep -q "label remove $BEAD_ID delivery:pending-restart"; }
CLOSED()     { echo "$LAST_BD" | grep -q " close $BEAD_ID"; }
MUTATED()    { echo "$LAST_BD" | grep -Eq " (label (add|remove)|close|comment) $BEAD_ID"; }

# ── R1: daemon reiniciado DEPOIS do merge → libera e fecha ─────────────────────────────
reset_case; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if RELEASED; then ok "R1 daemon restarted after the merge → delivery:pending-restart removed"; else nok "R1 label not removed (the reconciler never re-checks the daemons)" "$LAST_BD"; fi
echo "$LAST_BD" | grep -E " comment $BEAD_ID" | grep -q "com.test.a" \
  && ok "R1 the proof is commented, naming the daemon" || nok "R1 no comment naming the daemon" "$LAST_BD"
if CLOSED; then ok "R1 bead closed in the same sweep"; else nok "R1 bead not closed" "$LAST_BD"; fi
echo "$PROBE_CALLS" | grep -q "labels=\[com.test.a\]" \
  && ok "R1 the probe was asked about exactly the held daemon" || nok "R1 probe call wrong" "$PROBE_CALLS"

# ── R2: daemon iniciou ANTES de o merge chegar ao checkout → continua retida ─────────────
reset_case; CASE_PROBE_LINE="com.test.a=$E_BETWEEN"
run_case
if MUTATED; then nok "R2 stale daemon: the bead was touched" "$LAST_BD"; else ok "R2 daemon started before the merge → stays held, untouched"; fi
echo "$PROBE_CALLS" | grep -q "labels=" && ok "R2 the daemon WAS re-checked (not skipped blind)" || nok "R2 the probe never ran" "$PROBE_CALLS"

# ── R3: início ilegível (helper não lista o rótulo) → continua retida ────────────────────
reset_case; CASE_PROBE_LINE=""
run_case
if MUTATED; then nok "R3 unreadable start time: the bead was touched" "$LAST_BD"; else ok "R3 unreadable start time → stays held (não sei ≠ fresh)"; fi
reset_case; CASE_PROBE_LINE="com.test.a=$E_ANCIENT"
run_case
if MUTATED; then nok "R3b daemon older than the reflog remembers: the bead was touched" "$LAST_BD"; else ok "R3b start older than what the reflog remembers → stays held"; fi

# ── R4: clone fora do checkout (extra_runtime_roots) → continua retida ───────────────────
reset_case; CASE_EXTRA_ROOTS="/Users/athos/painel-prod"; CASE_PROBE_LINE="com.test.a=UNPINNED"
run_case
if MUTATED; then nok "R4 unpinned clone: the bead was touched" "$LAST_BD"; else ok "R4 daemon in an extra_runtime_roots clone → stays held"; fi
echo "$PROBE_CALLS" | grep -q "extra=\[/Users/athos/painel-prod\]" \
  && ok "R4 extra_runtime_roots reached the probe" || nok "R4 extra roots not passed to the probe" "$PROBE_CALLS"
# um helper que imprima época E UNPINNED para o mesmo rótulo: o UNPINNED vence
reset_case; CASE_PROBE_LINE="com.test.a=UNPINNED com.test.a=$E_AFTER"
run_case
if MUTATED; then nok "R4b epoch beside UNPINNED was believed" "$LAST_BD"; else ok "R4b UNPINNED beats an epoch printed beside it"; fi

# ── R5: job agendado / não carregado → libera ───────────────────────────────────────────
reset_case; CASE_PROBE_LINE="com.test.a=SCHEDULED"
run_case
if RELEASED && CLOSED; then ok "R5 scheduled job (no live process) → released and closed"; else nok "R5 scheduled job not released" "$LAST_BD"; fi
reset_case; CASE_PROBE_LINE="com.test.a=NOTLOADED"
run_case
if RELEASED && CLOSED; then ok "R5b label not loaded in launchd → released and closed"; else nok "R5b not-loaded label not released" "$LAST_BD"; fi

# ── R6: dois daemons, um novo e um velho → continua retida ──────────────────────────────
reset_case; CASE_GUARDED="com.test.a com.test.b"; CASE_OWN="com.test.a com.test.b"
CASE_PROBE_LINE="com.test.a=$E_AFTER com.test.b=$E_BETWEEN"
run_case
if MUTATED; then nok "R6 one stale daemon of two: the bead was touched" "$LAST_BD"; else ok "R6 one fresh + one stale daemon → stays held (all must pass)"; fi
reset_case; CASE_GUARDED="com.test.a com.test.b"; CASE_OWN="com.test.a com.test.b"
CASE_PROBE_LINE="com.test.a=$E_AFTER com.test.b=$E_AFTER"
run_case
if RELEASED && CLOSED; then ok "R6b both restarted after the merge → released and closed"; else nok "R6b both fresh but not released" "$LAST_BD"; fi

# ── R7: só OWN/CONFIRMED quando existem; senão a lista completa ─────────────────────────
reset_case; CASE_GUARDED="com.test.a com.test.b"; CASE_OWN="com.test.a"; CASE_CONFIRMED=""
CASE_PROBE_LINE="com.test.a=$E_AFTER com.test.b=$E_BETWEEN"
run_case
if RELEASED && CLOSED; then ok "R7 OWN-FILE-CHANGED daemon fresh, closure-only daemon stale → released (the subset is what matters)"; else nok "R7 subset rule not applied" "$LAST_BD"; fi
echo "$PROBE_CALLS" | grep -q "labels=\[com.test.a\]" \
  && ok "R7 only the OWN/CONFIRMED daemon was asked about" || nok "R7 probe asked about the wrong set" "$PROBE_CALLS"
reset_case; CASE_GUARDED="com.test.a com.test.b"; CASE_OWN=""; CASE_CONFIRMED=""
CASE_PROBE_LINE="com.test.a=$E_AFTER com.test.b=$E_BETWEEN"
run_case
if MUTATED; then nok "R7b no OWN/CONFIRMED and one stale daemon: the bead was touched" "$LAST_BD"; else ok "R7b without OWN/CONFIRMED the full GUARDED list is checked → stays held"; fi
echo "$PROBE_CALLS" | grep -q "labels=\[com.test.a com.test.b\]" \
  && ok "R7b the probe was asked about the full list" || nok "R7b probe did not get the full list" "$PROBE_CALLS"
reset_case; CASE_GUARDED="com.test.a com.test.b"; CASE_OWN=""; CASE_CONFIRMED="com.test.b"
CASE_PROBE_LINE="com.test.a=$E_BETWEEN com.test.b=$E_AFTER"
run_case
if RELEASED && CLOSED; then ok "R7c SYMBOL-CONFIRMED daemon fresh, the other stale → released"; else nok "R7c SYMBOL-CONFIRMED subset not applied" "$LAST_BD"; fi

# ── R8: terceiro estado — não dá pra saber → continua retida ────────────────────────────
reset_case; CASE_NO_COMMENT=1; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if MUTATED; then nok "R8 no hold comment: the bead was touched" "$LAST_BD"; else ok "R8 no readable hold comment → stays held"; fi
reset_case; CASE_VERDICT="DEPLOY_FAILED"; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if MUTATED; then nok "R8b DEPLOY_FAILED hold was auto-released" "$LAST_BD"; else ok "R8b a hold that is not NEEDS_GUARDED_RESTART is never auto-released"; fi
reset_case; CASE_PROBE_SILENT=1
run_case
if MUTATED; then nok "R8c helper printed nothing: the bead was touched" "$LAST_BD"; else ok "R8c helper gave no answer → stays held"; fi
reset_case; CASE_PROBE_RC=3; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if MUTATED; then nok "R8d helper exited non-zero: its answer was believed" "$LAST_BD"; else ok "R8d helper exited non-zero → stays held"; fi
reset_case; CASE_COMMENT_SHA="1111111111111111111111111111111111111111"; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if MUTATED; then nok "R8e merge sha unknown to the checkout: the bead was touched" "$LAST_BD"; else ok "R8e merge commit not in the runtime checkout → stays held"; fi
reset_case; CASE_GUARDED=""; CASE_OWN=""; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if MUTATED; then nok "R8f NEEDS_GUARDED_RESTART naming no daemon was auto-released" "$LAST_BD"; else ok "R8f a hold that names no daemon cannot be proven → stays held"; fi

# ── R9: DRY_RUN não escreve nada ────────────────────────────────────────────────────────
reset_case; CASE_DRY_RUN=1; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if MUTATED; then nok "R9 DRY_RUN wrote to the bead" "$LAST_BD"; else ok "R9 DRY_RUN=1 → nothing is written"; fi
echo "$RUN_OUT" | grep -q "DRY_RUN=1 — WOULD" && ok "R9 DRY_RUN says what it WOULD do" || nok "R9 DRY_RUN is silent about the release" "$RUN_OUT"

# ── R10: a escrita do rótulo não pegou → não fecha ───────────────────────────────────────
reset_case; CASE_LABEL_STICKS=0; CASE_PROBE_LINE="com.test.a=$E_AFTER"
run_case
if CLOSED; then nok "R10 closed although delivery:pending-restart is still on the bead" "$LAST_BD"; else ok "R10 label still there after the remove → NOT closed (verify the effect, not the return)"; fi

echo ""
echo "story-delivery-task-reconciler-pending-restart.test.sh: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
