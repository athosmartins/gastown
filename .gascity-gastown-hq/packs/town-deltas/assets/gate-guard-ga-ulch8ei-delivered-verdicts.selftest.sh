#!/usr/bin/env bash
# gate-guard-ga-ulch8ei-delivered-verdicts.selftest.sh — o guard não fecha como ZUMBI
# um gate-run cujos vereditos já estão entregues (ga-ulch8ei, P0 dano-ao-vivo).
#
# O caso medido (06/12): gate-run ga-qmyeuiw (wa-66odj7). Veredito ga-pdfat7i fechado
# PASS às 17:13; o Phase C não o recolheu em 4 varreduras; às 17:41 o guard leu
# "nenhum revisor vivo" — verdade justamente PORQUE o revisor terminou — fechou a
# rodada como zumbi e reenfileirou: revisão nova do zero, paga duas vezes.
# Causa: reviewers_alive_for_run só olha beads de veredito ABERTOS; com todos
# fechados a lista de responsáveis é vazia e o resultado é 0 ("morto"), o mesmo
# valor de "o revisor sumiu sem entregar". Vazio e entregue colapsavam num estado.
#
# O que prova este teste (decisão pura, sem Dolt/gc/launchd):
#   verdicts_delivered_from_query  — yes | no | unknown sobre a lista de beads de veredito
#   gaterun_action_after_delivery_check — supersede:dead-reviewers + yes → skip, nunca fecha
# e um drift-guard no guard real: a checagem fica entre a decisão e a confirmação.
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

GATE_GUARD_LIB_ONLY=1 source "$GUARD" \
  || { echo "FATAL: could not source guard in lib-only mode"; exit 1; }

for fn in reconcile_gaterun_action verdicts_delivered_from_query gaterun_action_after_delivery_check; do
  type "$fn" >/dev/null 2>&1 || { echo "FATAL: $fn not defined by guard (ga-ulch8ei)"; exit 1; }
done

# ── Fixtures: o formato de `bd list --json --all -l type:quality-gate-verdict -l gate-run:<id>` ──
CLOSED_PASS='[{"id":"ga-pdfat7i","status":"closed","labels":["type:quality-gate-verdict","gate-run:ga-qmyeuiw","verdict:PASS"]}]'
CLOSED_PASS_FAIL='[{"id":"v1","status":"closed","labels":["verdict:PASS"]},{"id":"v2","status":"closed","labels":["verdict:FAIL"]}]'
ONE_OPEN='[{"id":"v1","status":"closed","labels":["verdict:PASS"]},{"id":"v2","status":"in_progress","labels":["type:quality-gate-verdict"]}]'
CLOSED_NO_LABEL='[{"id":"v1","status":"closed","labels":["type:quality-gate-verdict"]}]'
NO_STATUS='[{"id":"v1","labels":["verdict:PASS"]}]'
NO_LABELS_KEY='[{"id":"v1","status":"closed"}]'

echo "== 1. verdicts_delivered_from_query: yes / no / unknown =="
eq "o caso medido (um veredito fechado PASS)"             "$(verdicts_delivered_from_query 0 "$CLOSED_PASS")"      "yes"
eq "dois vereditos fechados, PASS e FAIL"                 "$(verdicts_delivered_from_query 0 "$CLOSED_PASS_FAIL")" "yes"
eq "um veredito ainda aberto → não está entregue"         "$(verdicts_delivered_from_query 0 "$ONE_OPEN")"         "no"
# Gate-fix 1 (trava liberada, motivo no commit e na bead): estas duas fixtures afirmavam "no" ("o revisor morreu"). Fechada
# SEM rótulo é AMBÍGUO — o revisor remoto entrega só por comentário, com verdict:pending —, e sem ler os comentários não se
# sabe: "unknown". O "no" de verdade (comentários lidos e sem veredito) está em ...-remote-verdict-comments.selftest.sh.
eq "fechado SEM rótulo, comentários não lidos → unknown"  "$(verdicts_delivered_from_query 0 "$CLOSED_NO_LABEL")"  "unknown"
eq "status ausente nunca conta como fechado"              "$(verdicts_delivered_from_query 0 "$NO_STATUS")"        "no"
eq "chave labels ausente (fechada), sem ler comentários → unknown" "$(verdicts_delivered_from_query 0 "$NO_LABELS_KEY")" "unknown"
eq "lista vazia (confirmada) → no, não yes"               "$(verdicts_delivered_from_query 0 '[]')"                "no"
eq "bd falhou (rc≠0) → unknown, nunca no"                 "$(verdicts_delivered_from_query 1 "$CLOSED_PASS")"      "unknown"
eq "corpo ilegível → unknown"                             "$(verdicts_delivered_from_query 0 'not json')"          "unknown"
eq "corpo vazio → unknown"                                "$(verdicts_delivered_from_query 0 '')"                  "unknown"
eq "objeto em vez de lista → unknown"                     "$(verdicts_delivered_from_query 0 '{"id":"x"}')"        "unknown"

echo "== 2. gaterun_action_after_delivery_check =="
eq "zumbi + entregue → skip:verdicts-delivered"           "$(gaterun_action_after_delivery_check supersede:dead-reviewers yes)"     "skip:verdicts-delivered"
eq "zumbi + leitura falhou → skip:verdicts-unreadable"    "$(gaterun_action_after_delivery_check supersede:dead-reviewers unknown)" "skip:verdicts-unreadable"
eq "zumbi + token inesperado → inerte, não fecha"         "$(gaterun_action_after_delivery_check supersede:dead-reviewers '')"      "skip:verdicts-unreadable"
eq "zumbi + vazio de verdade (no) → segue como zumbi"     "$(gaterun_action_after_delivery_check supersede:dead-reviewers no)"      "supersede:dead-reviewers"
eq "abort:age NÃO muda (é o teto de segurança)"           "$(gaterun_action_after_delivery_check abort:age yes)"                    "abort:age"
eq "supersede:marker NÃO muda"                            "$(gaterun_action_after_delivery_check supersede:marker yes)"             "supersede:marker"
eq "skip continua skip"                                   "$(gaterun_action_after_delivery_check skip yes)"                         "skip"

echo "== 3. o gancho: reviewers_alive=0 com tudo fechado É o bug; a decisão sozinha ainda manda fechar =="
eq "reconcile_gaterun_action com 0 revisores vivos e idade > limite" \
   "$(reconcile_gaterun_action 120 90 1 80 0)" "supersede:dead-reviewers"
eq "…mas, com a entrega medida, a ação final é inerte" \
   "$(gaterun_action_after_delivery_check "$(reconcile_gaterun_action 120 90 1 80 0)" "$(verdicts_delivered_from_query 0 "$CLOSED_PASS")")" \
   "skip:verdicts-delivered"

echo "== 4. drift-guard no guard real: a checagem fica entre a decisão e a confirmação =="
L_RECON=$(grep -n 'ACTION=\$(reconcile_gaterun_action ' "$GUARD" | head -1 | cut -d: -f1 || true)
L_CHECK=$(grep -n 'gaterun_action_after_delivery_check "\$ACTION"' "$GUARD" | head -1 | cut -d: -f1 || true)
L_CONF=$(grep -n 'ACTION=\$(confirm_gaterun_action ' "$GUARD" | head -1 | cut -d: -f1 || true)
if [ -n "$L_RECON" ] && [ -n "$L_CHECK" ] && [ -n "$L_CONF" ] && [ "$L_RECON" -lt "$L_CHECK" ] && [ "$L_CHECK" -lt "$L_CONF" ]; then
  ok "ordem no loop: reconcile ($L_RECON) < checagem de entrega ($L_CHECK) < confirm ($L_CONF)"
else
  bad "a checagem de entrega não está entre reconcile_gaterun_action e confirm_gaterun_action (reconcile=$L_RECON check=$L_CHECK confirm=$L_CONF)"
fi
grep -q 'skip:verdicts-delivered' <(sed -n "${L_CONF:-1},\$p" "$GUARD") \
  && ok "o case do loop trata skip:verdicts-delivered" \
  || bad "o case do loop não trata skip:verdicts-delivered (cairia no vazio, sem log)"
grep -q 'skip:verdicts-unreadable' <(sed -n "${L_CONF:-1},\$p" "$GUARD") \
  && ok "o case do loop trata skip:verdicts-unreadable" \
  || bad "o case do loop não trata skip:verdicts-unreadable"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
