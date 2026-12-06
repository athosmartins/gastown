#!/usr/bin/env bash
# gate-guard-ga-ulch8ei-ttl-backstop.selftest.sh — o teto de TTL continua valendo para um
# gate-run cujos vereditos estão entregues mas que o Phase C nunca recolhe (ga-ulch8ei).
#
# reconcile_gaterun_action devolve supersede:dead-reviewers ANTES de chegar em abort:age; se a
# checagem de entrega só trocasse isso por "skip", um dispatcher morto deixaria a rodada
# "running" para sempre. Com <age> e <ttl> a checagem devolve abort:age depois do TTL.
# O mesmo teto vale quando a leitura dos vereditos NÃO funciona (unknown), no gate-fix 1. (O arquivo
# gate-guard-ga-ulch8ei-delivered-verdicts.selftest.sh cobre o resto; estes casos nasceram aqui porque ele
# estava travado por repro-lock, trava liberada no gate-fix 1.)
set -euo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
GATE_GUARD_LIB_ONLY=1 source "$GUARD" || { echo "FATAL: could not source guard in lib-only mode"; exit 1; }
type gaterun_action_after_delivery_check >/dev/null 2>&1 || { echo "FATAL: gaterun_action_after_delivery_check not defined"; exit 1; }

F=gaterun_action_after_delivery_check
echo "== entregue: antes do TTL é skip, depois do TTL é abort:age =="
eq "idade 100 <= ttl 120 → skip:verdicts-delivered"  "$($F supersede:dead-reviewers yes 100 120)" "skip:verdicts-delivered"
eq "idade 120 == ttl 120 → ainda skip (reconcile usa -le)" "$($F supersede:dead-reviewers yes 120 120)" "skip:verdicts-delivered"
eq "idade 121 > ttl 120 → abort:age (o teto)"         "$($F supersede:dead-reviewers yes 121 120)" "abort:age"
echo "== idade/ttl ilegíveis → o lado inerte, nunca abort =="
eq "idade vazia"        "$($F supersede:dead-reviewers yes '' 120)"   "skip:verdicts-delivered"
eq "ttl vazio"          "$($F supersede:dead-reviewers yes 500 '')"   "skip:verdicts-delivered"
eq "idade não numérica" "$($F supersede:dead-reviewers yes abc 120)"  "skip:verdicts-delivered"
eq "ttl não numérico"   "$($F supersede:dead-reviewers yes 500 x1)"   "skip:verdicts-delivered"
echo "== leitura que não funciona: inerte DENTRO do teto, abort:age depois (gate-fix 1) =="
# Uma leitura que falha em toda varredura (corpo que o jq recusa) deixaria a rodada running para sempre: o reconcile devolve
# supersede:dead-reviewers antes de chegar em abort:age. O teto é o que toda rodada já tem; a espera inerte só vale dentro dele.
eq "unknown + idade 100 <= ttl 120 → inerte"                "$($F supersede:dead-reviewers unknown 100 120)" "skip:verdicts-unreadable"
eq "unknown + idade 120 == ttl 120 → ainda inerte"          "$($F supersede:dead-reviewers unknown 120 120)" "skip:verdicts-unreadable"
eq "unknown + idade 121 > ttl 120 → abort:age (o teto)"     "$($F supersede:dead-reviewers unknown 121 120)" "abort:age"
eq "token inesperado + idade > ttl → abort:age também"      "$($F supersede:dead-reviewers '' 500 120)"      "abort:age"
eq "unknown com idade ilegível → inerte, nunca abort"       "$($F supersede:dead-reviewers unknown abc 120)" "skip:verdicts-unreadable"
eq "unknown com ttl ilegível → inerte, nunca abort"         "$($F supersede:dead-reviewers unknown 500 '')"  "skip:verdicts-unreadable"
echo "== o TTL não toca o que não é 'entregue/desconhecido': o resto não muda =="
eq "no + idade > ttl → continua zumbi (a decisão original)" "$($F supersede:dead-reviewers no 500 120)"      "supersede:dead-reviewers"
eq "outra ação passa intacta"                               "$($F supersede:marker yes 500 120)"             "supersede:marker"
echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
