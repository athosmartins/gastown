#!/usr/bin/env bash
# gate-guard-ab-base-test-pytest-mutant-cases.selftest.sh — ga-xz8lshy: os casos em volta da reprodução travada (gate-guard-ab-base-test-pytest-mutant.selftest.sh).
# Arm B do ga-rstae recusa um teste pytest que só ENDURECE um teste vácuo (passa na base por construção). A saída honesta é um mutante que o CONSTRUTOR traz numa linha de
# commit  Gate-Mutant: {"test","file","old","new"}: aplicado numa cópia da base, o teste novo fica VERMELHO duas vezes (e VERDE de novo com o arquivo de volta) enquanto a
# cópia velha do teste segue VERDE. O que o guard não consegue fechar é `unknown` (nunca recusa); declaração errada é `survived` (continua recusada).
## Contents
##   1. declarações   gate_base_test_pymut_decls e _gate_base_test_totals_killed: o que é e o que não é uma declaração
##   2. um mutante    _gate_base_test_pymut_one com execuções roteirizadas: o que está no disco em cada run, cada jeito de não ser morte, arquivos sempre de volta
##   3. estado        _gate_base_test_pymut_state: saídas que nunca são recusa, regra de só-teste, contadores
##   4. runs reais    o scan com pytest de verdade (stand-in de sandbox fora do macOS)
##   5. ponto de chamada  o bloco do braço B, verbatim, de ponta a ponta
# Exit 0 iff every assertion holds.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"
PASS=0; FAIL=0; SKIP=0
ok()   { echo "  ok $*"; PASS=$((PASS+1)); }
bad()  { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
skip() { echo "  SKIP $*"; SKIP=$((SKIP+1)); }
eq()   { [ "$2" = "$3" ] && ok "$1" || bad "$1 — got '$2', want '$3'"; }
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
bash -n "$GUARD" && ok "guard passes bash -n" || bad "guard has syntax errors"
# shellcheck disable=SC1090
GATE_GUARD_LIB_ONLY=1 . "$GUARD"
set +e  # o guard liga -euo pipefail e isso vaza para este shell
# na base (sem o conserto) estas funções não existem: falha rápido, sem gastar o prazo de 30 s do braço B
for _fn in gate_base_test_pymut_decls _gate_base_test_pymut_one _gate_base_test_pymut_state _gate_base_test_pymut_run _gate_base_test_totals_killed; do
  type "$_fn" >/dev/null 2>&1 || { echo "FATAL: $_fn is not defined: the guard has no pytest mutant path"; exit 1; }
done
T="$(mktemp -d "${TMPDIR:-/tmp}/gate-xz8lshy-cases.XXXXXX")"; T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
# GATE_SELFTEST_ONLY="1 2 3" roda só as seções puras (segundos); vazio = tudo (as seções 4 e 5 rodam pytest de verdade, ~2 min)
want() { [ -z "${GATE_SELFTEST_ONLY:-}" ] && return 0; case " $GATE_SELFTEST_ONLY " in (*" $1 "*) return 0 ;; (*) return 1 ;; esac; }
gitq() { git -C "$1" init -q . && git -C "$1" config user.email t@t && git -C "$1" config user.name t; }
j() { jq -nc --arg test "$1" --arg file "$2" --arg old "$3" --arg new "$4" '$ARGS.named'; }
TAB=$(printf '\t')

echo "── 1. declarações ──"
D="$T/decl"; mkdir -p "$D"; gitq "$D"; git -C "$D" commit -q --allow-empty -m base; D0=$(git -C "$D" rev-parse HEAD)
cm()  { git -C "$D" commit -q --allow-empty -m c -m "$1"; }
dec() { gate_base_test_pymut_decls "$D" "$D0" "$(git -C "$D" rev-parse HEAD)" "$1"; }
eq "nenhum commit além da base -> nada declarado (#ok 0), não é erro" "$(gate_base_test_pymut_decls "$D" "$D0" "$D0" tests/t.py)" "#ok 0"
cm "Gate-Mutant: $(j tests/t.py lib/m.py 'a + b' 'a - b')"; cm "Gate-Mutant: $(j tests/other.py lib/o.py x y)"
eq "a declaração deste teste vem como arquivo TAB old TAB new" "$(dec tests/t.py)" "$(printf '#ok 0\nlib/m.py\ta + b\ta - b')"
eq "a de outro teste é dele, e não conta como ilegível" "$(dec tests/other.py)" "$(printf '#ok 0\nlib/o.py\tx\ty')"
cm "Gate-Mutant: not json"; cm "Gate-Mutant: [1,2]"
cm "Gate-Mutant: $(jq -nc '{test:"tests/t.py",file:"lib/m.py",old:"a"}')"
cm "Gate-Mutant: $(jq -nc '{test:"tests/t.py",file:"lib/m.py",old:1,new:"b"}')"
cm "Gate-Mutant: $(j tests/t.py lib/m.py '' b)"; cm "Gate-Mutant: $(j tests/t.py lib/m.py a $'b\nc')"
cm "Gate-Mutant: $(j tests/t.py lib/m.py "$(printf 'x%.0s' $(seq 401))" b)"
cm "Gate-Mutant: $(j $'tests/t\n.py' lib/m.py a b)"; cm "ver Gate-Mutant: $(j tests/t.py lib/m.py p q)"
eq "8 linhas ilegíveis (não JSON, não objeto, sem campo, tipo errado, old vazio, duas linhas em new, em test, 401 caracteres) são contadas e nenhuma vira mutante; a menção no meio da linha nem conta" \
  "$(dec tests/t.py)" "$(printf '#ok 8\nlib/m.py\ta + b\ta - b')"
for n in 1 2 3 4; do cm "Gate-Mutant: $(j tests/cap.py lib/c.py "o$n" "n$n")"; done
eq "no máximo 3 por teste, do commit mais antigo ao mais novo; o 4º conta como não lido" \
  "$(dec tests/cap.py | tr '\n' '|')" "#ok 9|lib/c.py${TAB}o1${TAB}n1|lib/c.py${TAB}o2${TAB}n2|lib/c.py${TAB}o3${TAB}n3|"
cm "Gate-Mutant: $(j tests/rt.py lib/r.py $'a\tb\\c' z)"
ROW=$(dec tests/rt.py | sed -n 2p); ROW=${ROW#*$'\t'}
eq "TAB e barra no texto viajam em forma @tsv e voltam idênticos" "$(_gate_base_test_untsv "${ROW%%$'\t'*}")" $'a\tb\\c'
OUT=$(gate_base_test_pymut_decls "$D" deadbeefdeadbeefdeadbeefdeadbeefdeadbeef "$(git -C "$D" rev-parse HEAD)" tests/t.py 2>/dev/null); RC=$?
eq "histórico que o git não responde -> status 1" "$RC" "1"; eq "...e nada impresso (não é «ninguém declarou»)" "$OUT" ""
gate_base_test_pymut_decls "$D" "$D0" "" tests/t.py >/dev/null 2>&1; eq "argumento vazio -> status 1" "$?" "1"
eq "killed= presente -> o número" "$(_gate_base_test_totals_killed 'TOTALS files=1 py=1 js=0 killed=2')" "2"
eq "sem o campo (produtor mais velho) -> 0" "$(_gate_base_test_totals_killed 'TOTALS files=1 py=1 js=0')" "0"
_gate_base_test_totals_killed 'TOTALS files=1 killed=x' >/dev/null; eq "campo presente e ilegível -> status 1 (ausente não é torto)" "$?" "1"
_gate_base_test_totals_killed 'TOTALS files=1 killed=' >/dev/null; eq "campo vazio -> status 1" "$?" "1"
eq "um kill vira matou-mutantes no veredito" "$(gate_base_test_verdict 1 1 1 0 0 0 0 1)" "matou-mutantes"
eq "sem kill continua passou-na-base" "$(gate_base_test_verdict 1 1 1 0 0 0 0 0)" "passou-na-base"

echo "── 2. um mutante (execuções roteirizadas, arquivos de verdade) ──"
H="$T/h"; mkdir -p "$H/lib" "$H/tests"; gitq "$H"
printf 'def dedupe(xs):\n    return sorted(set(xs))\n' > "$H/lib/mod.py"; : > "$H/lib/__init__.py"; ln -s mod.py "$H/lib/link.py"
printf 'def test_dedupe():\n    assert True  # old\n' > "$H/tests/test_mod.py"
git -C "$H" add -A; git -C "$H" commit -q -m base; HB=$(git -C "$H" rev-parse HEAD)
printf 'def test_dedupe():\n    assert True  # new\n' > "$H/tests/test_mod.py"; cp "$H/tests/test_mod.py" "$H/tests/test_added.py"   # test_added.py só existe na ponta
git -C "$H" add -A; git -C "$H" commit -q -m tip; HT=$(git -C "$H" rev-parse HEAD)
rig="$H"; base="$HB"; tip="$HT"; basewt="$T/hb"; basedir="$basewt"; scratch="$T/hs"; failfast=3; t0=$SECONDS; budget=9999; interp=$(command -v python3)
WD="$T/wd"; mkdir -p "$scratch" "$WD"; PID="tests/test_mod.py::test_dedupe"; TM=tests/test_mod.py
git -C "$H" worktree add --detach -q "$basewt" "$HB"; git -C "$H" show "$HT:$TM" > "$basewt/$TM"; git -C "$H" show "$HT:tests/test_added.py" > "$basewt/tests/test_added.py"   # a sobreposição do teste novo, como a medição faz
# as execuções vêm de uma fila (STUB=1): o log diz o que estava no disco em cada uma (prod=1 mutado, test= qual forma do teste)
eval "$(declare -f _gate_base_test_pymut_run | sed '1s/^_gate_base_test_pymut_run/_orig_pymut_run/')"
eval "$(declare -f gate_base_test_run_table | sed '1s/^gate_base_test_run_table/_orig_run_table/')"
eval "$(declare -f _gate_base_test_pymut_put | sed '1s/^_gate_base_test_pymut_put/_orig_pymut_put/')"
Q="$T/q"; RL="$T/runs.log"; : > "$RL"
snap() { printf 'run prod=%s %s\n' "$(grep -c MUT "$basewt/lib/mod.py")" "$(grep -o '# [a-z]*' "$basewt/$TM")" >> "$RL"; }
_gate_base_test_pymut_run() { [ "${STUB:-0}" = 1 ] || { _orig_pymut_run "$@"; return 0; }; local a; a=$(head -n1 "$Q"); sed -i.bak 1d "$Q"; rm -f "$Q.bak"; snap
  case "$a" in (*'!swaplib') a="${a%!swaplib}"; rm -rf "$basewt/lib"; ln -s "$T/outside" "$basewt/lib" ;; esac   # um teste no sandbox trocando a pasta por um link
  case "$a" in (red:*) printf 'red\n%s' "${a#red:}" ;; (*) printf '%s' "$a" ;; esac; }
gate_base_test_run_table() { [ "${STUB:-0}" = 1 ] || { _orig_run_table "$@"; return $?; }; snap; cat "$T/old.table"; [ -s "$T/old.table" ]; }
_gate_base_test_pymut_put() { [ "${STUB_PUT_FAIL:-0}" = 1 ] && return 1; _orig_pymut_put "$@"; }
eval "$(declare -f _gate_base_test_over_budget | sed '1s/^_gate_base_test_over_budget/_orig_over_budget/')"   # STUB_OVER_AT=N: a N-ésima pergunta de orçamento diz «estourou»
_gate_base_test_over_budget() { [ -n "${STUB_OVER_AT:-}" ] || { _orig_over_budget; return $?; }; local n; n=$(cat "$T/ob.n" 2>/dev/null || echo 0); echo $((n + 1)) > "$T/ob.n"; [ $((n + 1)) = "$STUB_OVER_AT" ]; }
STUB=1
q() { : > "$RL"; printf '%s' "$1" | tr ',' '\n' > "$Q"; printf '\n' >> "$Q"; }
OLDG=$(printf '#ok\n%s\tpass' "$PID"); OLDR=$(printf '#ok\n%s\tfail' "$PID")
one() { _gate_base_test_pymut_one "$TM" "$TM" "$PID" "$WD" "${3:-lib/mod.py}" "$1" "$2"; }
back() { local a=ok b=ok; git -C "$basewt" diff --quiet HEAD -- lib/mod.py || a=prod-differs; [ "$(cat "$basewt/$TM")" = "$(git -C "$H" show "$HT:$TM")" ] || b=test-differs; [ "$a$b" = okok ] && echo back || echo "NOT-BACK($a,$b)"; }
SO='sorted(set(xs))'
printf '%s\n' "$OLDG" > "$T/old.table"; q "red:$PID,red:$PID,green"
eq "VERMELHO duas vezes, VERDE com o arquivo de volta, cópia velha VERDE -> killed" "$(one "$SO" 'MUT(xs)')" "killed"
eq "o mutante estava no disco nos runs 1, 2 e no da cópia velha (teste velho), e fora no run depois da restauração" \
  "$(paste -sd ' ' "$RL")" "run prod=1 # new run prod=1 # new run prod=0 # new run prod=1 # old"
eq "produção e teste voltaram como estavam" "$(back)" "back"
printf '%s\n' "$OLDR" > "$T/old.table"; q "red:$PID,red:$PID,green"
eq "a cópia velha do teste também fica VERMELHA com o mutante -> basecaught (não é novidade)" "$(one "$SO" 'MUT(xs)')" "basecaught"; eq "...e tudo de volta" "$(back)" "back"
printf '%s\n' "$OLDG" > "$T/old.table"
q "green";            eq "o teste novo segue verde com o mutante -> green (1 run só)" "$(one "$SO" 'MUT(xs)')" "green"; eq "...1 run" "$(wc -l < "$RL" | tr -d ' ')" "1"
q "broken";           eq "o mutante só quebra a coleta -> defective (um crash não é teste pegando)" "$(one "$SO" 'MUT(xs)')" "defective:mutant-breaks-collection"
q "red:$PID,green";   eq "vermelho que não repete -> unknown" "$(one "$SO" 'MUT(xs)')" "unknown:red-did-not-repeat"
q "red:$PID,red:x::y"; eq "vermelho em outro teste na 2ª vez -> unknown" "$(one "$SO" 'MUT(xs)')" "unknown:red-did-not-repeat"
q "red:$PID,red:$PID,red:$PID"; eq "ainda vermelho com o arquivo de volta (sobra de estado) -> unknown, nunca killed" "$(one "$SO" 'MUT(xs)')" "unknown:not-green-after-restore"
q "unfit";            eq "vermelho só em teste que não passava sem o mutante -> unknown" "$(one "$SO" 'MUT(xs)')" "unknown:run-unfit"
q "unreadable";       eq "run sem tabela legível -> unknown, nunca green" "$(one "$SO" 'MUT(xs)')" "unknown:run-unreadable"
q "red:$PID,red:$PID,green"; : > "$T/old.table"
eq "cópia velha sem tabela legível -> unknown" "$(one "$SO" 'MUT(xs)')" "unknown:old-copy-run"; eq "...e tudo de volta" "$(back)" "back"
printf '%s\n' "$OLDG" > "$T/old.table"; q "green"
for c in "NOPE|X|lib/mod.py|defective:old-found-0-times" "xs|X|lib/mod.py|defective:old-found-2-times" "$SO|$SO|lib/mod.py|defective:mutant-changes-nothing" \
         "$SO|sorted(set(xs)|lib/mod.py|defective:mutant-is-not-valid-python" "$SO|X|tests/helper.py|defective:not-a-production-py-path" "$SO|X|../x.py|defective:not-a-production-py-path" \
         "$SO|X|lib/mod.txt|defective:not-a-production-py-path" "$SO|X|lib/./mod.py|defective:not-a-production-py-path" "$SO|X|lib/none.py|defective:not-a-regular-file-at-base" "$SO|X|lib/link.py|defective:not-a-regular-file-at-base"; do
  IFS='|' read -r o n p want <<< "$c"
  eq "declaração errada -> $want" "$(one "$o" "$n" "$p")" "$want"
done
eq "...e nenhuma delas rodou nada" "$(wc -l < "$RL" | tr -d ' ')" "0"
echo "x" >> "$basewt/lib/mod.py"; eq "alvo que já não é a base (sobra de mutante) -> unknown, não se muta em cima" "$(one "$SO" 'MUT(xs)')" "unknown:target-not-pristine"
git -C "$basewt" checkout -q -- lib/mod.py
q "red:$PID,red:$PID,green"; ANS=$(_gate_base_test_pymut_one tests/test_added.py tests/test_added.py "$PID" "$WD" lib/mod.py "$SO" 'MUT(xs)')
eq "a cópia velha não sai da base (o teste só existe na ponta) -> unknown:old-copy" "$ANS" "unknown:old-copy"
eq "...e mesmo assim produção e a forma NOVA do teste voltaram (a redireção do git show tinha truncado o arquivo)" \
  "$(git -C "$basewt" diff --quiet HEAD -- lib/mod.py && [ "$(cat "$basewt/tests/test_added.py")" = "$(git -C "$H" show "$HT:tests/test_added.py")" ] && echo back)" "back"
rig=/nonexistent-rig; eq "git que não responde sobre a base -> unknown, não defeito" "$(one "$SO" 'MUT(xs)')" "unknown:ls-tree"; rig="$H"
q "green"; STUB_PUT_FAIL=1; ANS=$(one "$SO" 'MUT(xs)'); STUB_PUT_FAIL=0
eq "produção que não volta -> unknown:not-restored" "$ANS" "unknown:not-restored"; eq "...e a medição fica envenenada para o resto da árvore" "$([ -e "$scratch/.mut-poisoned" ] && echo poisoned)" "poisoned"
rm -f "$scratch/.mut-poisoned"; git -C "$basewt" checkout -q -- lib/mod.py
# TOCTOU: o teste do 3º run (sandbox escreve em todo o scratch, e a árvore base mora nele) troca lib/ por um link para FORA; a escrita do mutante na fase da cópia velha tem de ser recusada
mkdir -p "$T/outside"; q "red:$PID,red:$PID,green!swaplib"; ANS=$(one "$SO" 'MUT(xs)')
eq "pasta trocada por link durante um run -> nada é escrito através dele: unknown:not-restored" "$ANS" "unknown:not-restored"
eq "...nada apareceu FORA da árvore" "$(ls -A "$T/outside" | wc -l | tr -d ' ')" "0"
eq "...e a medição ficou envenenada" "$([ -e "$scratch/.mut-poisoned" ] && echo poisoned)" "poisoned"
git -C "$H" show "$HB:lib/mod.py" > "$T/base.py"
_orig_pymut_put "$basewt" lib/mod.py "$T/base.py"; eq "put com um link no caminho -> status 1 e nada escrito fora" "$?|$(ls -A "$T/outside" | wc -l | tr -d ' ')" "1|0"
rm -f "$basewt/lib" "$scratch/.mut-poisoned"; git -C "$basewt" checkout -q -- lib
# pasta que já é um link quando o mutante é pedido, para uma cópia IDÊNTICA do arquivo: o git a vê mudada mesmo assim, então nem se tenta
mkdir -p "$T/lookalike"; cp "$T/base.py" "$T/lookalike/mod.py"; rm -rf "$basewt/lib"; ln -s "$T/lookalike" "$basewt/lib"; q "green"
eq "pasta que já é um link para uma cópia idêntica -> unknown:target-not-pristine, a cópia intacta e nenhum run" \
  "$(one "$SO" 'MUT(xs)')|$(cmp -s "$T/base.py" "$T/lookalike/mod.py" && echo intact)|$(wc -l < "$RL" | tr -d ' ')" "unknown:target-not-pristine|intact|0"
rm -f "$basewt/lib"; git -C "$basewt" checkout -q -- lib
# TOCTOU na 1ª escrita: o interpretador do AST é o único comando entre a pergunta e a escrita; um que troca lib/ por um link prova que a escrita pergunta DE NOVO
SW="$T/swap-interp"; printf '#!/bin/sh\nrm -rf "%s/lib" && ln -s "%s/outside" "%s/lib"\nexec "%s" "$@"\n' "$basewt" "$T" "$basewt" "$(command -v python3)" > "$SW"; chmod +x "$SW"
q "green"; interp="$SW"; ANS=$(one "$SO" 'MUT(xs)'); interp=$(command -v python3)
eq "pasta trocada por link entre a pergunta e a 1ª escrita -> nada é escrito através dele: unknown:not-restored" "$ANS|$(ls -A "$T/outside" | wc -l | tr -d ' ')" "unknown:not-restored|0"
rm -f "$basewt/lib" "$scratch/.mut-poisoned"; git -C "$basewt" checkout -q -- lib
printf 'x = 1\n' > "$T/notbase.py"; _orig_pymut_put "$basewt" lib/mod.py "$T/notbase.py"
eq "put com uma cópia que não é a da base -> status 1 (a prova de que voltou é o git diff, não o cat)" "$?" "1"; git -C "$basewt" checkout -q -- lib/mod.py
_orig_pymut_put "$basewt" lib/mod.py "$T/base.py"; eq "put com a cópia pristina -> status 0" "$?" "0"
mkdir -p "$T/victim-dir"; printf 'keep\n' > "$T/victim-dir/f"; ln -s "$T/victim-dir/f" "$scratch/.mut-poisoned"; _gate_base_test_pymut_poison
eq "o envenenamento não segue um link plantado sob o nome da marca: o alvo fica intacto e a marca vira arquivo comum" "$(cat "$T/victim-dir/f")|$([ -f "$scratch/.mut-poisoned" ] && [ ! -L "$scratch/.mut-poisoned" ] && echo plain)" "keep|plain"
rm -f "$scratch/.mut-poisoned"
printf '%s\n' "$OLDG" > "$T/old.table"
for N in 1 2 3; do
  echo 0 > "$T/ob.n"; q "red:$PID,red:$PID,green"; STUB_OVER_AT=$N; ANS=$(one "$SO" 'MUT(xs)'); STUB_OVER_AT=""
  eq "orçamento estourado na pergunta $N dentro de um mutante -> unknown:budget, com produção e teste de volta" "$ANS|$(back)" "unknown:budget|back"
done
# a classificação REAL de um run (a tabela vem da fila de tabelas fixas)
rt() { printf '%s\n' "$1" > "$T/old.table"; _orig_pymut_run "$TM" "$PID" | paste -sd ' ' -; }
eq "run com erro de coleta -> broken" "$(rt "$(printf '#ok\n%s\tcollect-error' "$TM")")" "broken"
eq "falha só em teste que não passava sem o mutante -> unfit" "$(rt "$(printf '#ok\nother::t\tfail\n%s\tpass' "$PID")")" "unfit"
eq "falha num teste que passava -> red + o id" "$(rt "$(printf '#ok\n%s\tfail' "$PID")")" "red $PID"
eq "nada falhou e algo passou -> green" "$(rt "$(printf '#ok\n%s\tpass' "$PID")")" "green"
eq "nada falhou mas nada passou (tudo skip) -> unreadable, nunca green" "$(rt "$(printf '#ok\n%s\tskip' "$PID")")" "unreadable"
eq "run sem tabela -> unreadable" "$(rt "")" "unreadable"

echo "── 3. estado ──"
mkdir -p "$H/venv/bin"; printf '#!/bin/sh\ncase "$*" in *"import pytest"*) exit 0 ;; esac\nexec python3 "$@"\n' > "$H/venv/bin/python"; chmod +x "$H/venv/bin/python"
CTL=$(printf '#ok\n%s\tpass' "$PID")
mt() { git -C "$H" commit -q --allow-empty -m c -m "Gate-Mutant: $(j $TM lib/mod.py "$1" "$2")"; }
st() { : > "$RL"; _gate_base_test_pymut_state "$TM" "$TM" "$CTL" 2>"$T/err"; }
eq "nada declarado -> - (continua refusável)" "$(st)" "-"
mt NOPE X; mt "$SO" 'MUT(xs)'; mt "$SO" 'MUT2(xs)'; HT2=$(git -C "$H" rev-parse HEAD); tip="$HT2"
printf '%s\n' "$OLDG" > "$T/old.table"; q "unreadable,red:$PID,red:$PID,green"
eq "um defeituoso, um que não se sabe medir e um que mata -> killed (nem o defeito nem o unknown travam o kill, e o motivo some)" "$(st)" "killed"
eq "...o contador diz o que houve" "$(grep -c 'answer=killed declared=3 tried=3 green=0 basecaught=0 defective=1 unknown=1 why=-' "$T/err")" "1"
q "green,green"; eq "só verdes e defeito -> survived, com o motivo do defeito (a declaração é que está errada)" "$(st)" "survived:old-found-0-times"
q "unreadable,green"; eq "um run ilegível e nenhum kill -> unknown, com o motivo do run (não o do defeito)" "$(st)" "unknown:run-unreadable"
base=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef; eq "histórico ilegível -> unknown, nunca -" "$(st)" "unknown:history-unreadable"; base="$HB"
q "green,green"; STUB_PUT_FAIL=1; ANS=$(st); STUB_PUT_FAIL=0
eq "um arquivo que não voltou -> unknown:not-restored e NENHUM outro mutante é aplicado nesta árvore (1 run só)" "$ANS|$(wc -l < "$RL" | tr -d ' ')|$(grep -c 'tried=2 green=0 basecaught=0 defective=1 unknown=1' "$T/err")" "unknown:not-restored|1|1"
rm -f "$scratch/.mut-poisoned"; git -C "$basewt" checkout -q -- lib/mod.py
mv "$H/venv" "$H/venv.off"; eq "rig sem interpretador -> unknown, nunca refusável" "$(st)" "unknown:no-interpreter"; mv "$H/venv.off" "$H/venv"
eq "controle em que nada passou (tudo skip) -> unknown, não há contra o que medir" "$(_gate_base_test_pymut_state "$TM" "$TM" "$(printf '#ok\n%s\tskip' "$PID")" 2>/dev/null)" "unknown:control-has-no-passing-test"
eq "sem diretório temporário -> unknown" "$(TMPDIR=/nonexistent-tmp st)" "unknown:no-temp-dir"
eq "o porquê vira UM token (o que não é [A-Za-z0-9._:/=-] vira _), na resposta e na linha AB-BASE-TEST-MUTANTS" \
  "$(_gate_base_test_pymut_say f.py survived 'n=1' 'not test only: a "b"' 2>"$T/say.err")|$(cat "$T/say.err")" \
  "survived:not_test_only:_a__b_|AB-BASE-TEST-MUTANTS file=f.py answer=survived n=1 why=not_test_only:_a__b_"
eq "...cortado em 80 caracteres" "$(_gate_base_test_pymut_say f.py survived 'n=1' "$(printf 'x%.0s' $(seq 200))" 2>/dev/null | wc -c | tr -d ' ')" "89"
eq "sem porquê, a resposta é só a palavra" "$(_gate_base_test_pymut_say f.py unknown 'n=1' 2>/dev/null)" "unknown"
t0=$((SECONDS - 100)); budget=1; eq "orçamento gasto -> unknown" "$(st)" "unknown:budget"; t0=$SECONDS; budget=9999
printf 'def dedupe(xs):\n    return sorted(set(xs))  # tocado\n' > "$H/lib/mod.py"; git -C "$H" commit -q -am "producao tambem muda"; tip=$(git -C "$H" rev-parse HEAD)
eq "o diff mexe em código de produção -> survived:not-test-only (a saída é para fatia só de teste) e nada rodou" "$(st)" "survived:not-test-only:lib/mod.py"; eq "...0 runs" "$(wc -l < "$RL" | tr -d ' ')" "0"
# git log responde (só lê commits) mas git diff não (falta a árvore do commit de ponta): unknown, nunca «só teste»
printf 'def test_dedupe():\n    assert True  # unico\n' > "$H/$TM"; git -C "$H" commit -q -am unico -m "Gate-Mutant: $(j $TM lib/mod.py "$SO" 'MUT(xs)')"; tip=$(git -C "$H" rev-parse HEAD)
TR=$(git -C "$H" rev-parse "$tip^{tree}"); rm -f "$H/.git/objects/${TR:0:2}/${TR:2}"
eq "o git diff dos arquivos mudados falha -> unknown:changed-files-unreadable" "$(st)" "unknown:changed-files-unreadable"
# git responde (rc 0) mas a lista vem VAZIA (só commits sem arquivo, o repo da seção 1): um teste mudado nunca tem diff vazio, então não é «todo arquivo é de teste»
ANS=$(rig="$D"; base="$D0"; tip=$(git -C "$D" rev-parse HEAD); _gate_base_test_pymut_state tests/t.py tests/t.py "$CTL" 2>/dev/null)
eq "a lista de arquivos mudados vem VAZIA (o git respondeu) -> unknown:changed-files-unreadable, nunca «só teste»" "$ANS" "unknown:changed-files-unreadable"
STUB=0
git -C "$H" worktree remove --force "$basewt" 2>/dev/null

echo "── 4. runs reais (scan com pytest) ──"
VENV=""
for c in "${GATE_TEST_PYTEST_VENV:-}" /Users/athos/gt/whatsapp_automation/venv /home/runner/gt-remote/venv-wa /home/runner/gt-remote/venv-ps; do
  if [ -n "$c" ] && [ -x "$c/bin/python" ] && "$c/bin/python" -c 'import pytest' >/dev/null 2>&1; then VENV="$c"; break; fi
done
SBX=/usr/bin/sandbox-exec
if [ ! -x "$SBX" ]; then   # nó Linux: stand-in que só honra o que a sonda do guard confere (escrita fora do scratch é recusada)
  SBX="$T/sandbox-exec"; printf '%s\n' '#!/bin/bash' '[ "${1-}" = "-p" ] || exit 64' 'prof=$2; shift 2' \
    'scratch=$(printf "%s\n" "$prof" | sed -n "s/.*(allow file-write\* (subpath \"\([^\"]*\)\").*/\1/p")' \
    'if [ "${1-}" = /usr/bin/touch ]; then case "${2-}" in "$scratch"/*) ;; *) exit 1 ;; esac; fi' 'exec "$@"' > "$SBX"; chmod +x "$SBX"
fi
export GATE_ABT_SANDBOX_EXEC="$SBX"
# mk_rig <dir>: base com um teste vácuo; tests/test_b.py só existe quando pedido
mk_rig() { local d="$1"; mkdir -p "$d/lib" "$d/tests"; gitq "$d"
  printf '[pytest]\npythonpath = . lib\ntestpaths = tests\n' > "$d/pytest.ini"; : > "$d/lib/__init__.py"
  printf 'def dedupe(xs):\n    return sorted(set(xs))\n' > "$d/lib/mod.py"; ln -s "$VENV" "$d/venv"; printf '/venv\n' > "$d/.gitignore"
  printf 'from mod import dedupe\n\n\ndef test_dedupe():\n    assert dedupe([]) == []\n' > "$d/tests/test_mod.py"
  git -C "$d" add -A; git -C "$d" commit -q -m base; }
harden() { printf 'from mod import dedupe\n\n\ndef test_dedupe():\n    assert dedupe([3, 1, 3]) == [1, 3]\n' > "$1/tests/test_mod.py"; }
scan() { gate_base_test_pyjs_scan "$1" "$2" "$(git -C "$1" rev-parse HEAD)" 2>"$T/scan.err"; }
verdict() { local o="$1" f; f() { gate_base_test_totals_field "$o" "$1" || echo 0; }
  gate_base_test_verdict "$(f counted)" "$(f copy_ok)" "$(f ran)" "$(f failed)" "$(f repaired)" "$(f unclassified)" 0 "$(f killed)"; }
if ! want 4; then :
elif [ -z "$VENV" ]; then skip "no pytest-capable venv on this host: sections 4 and 5 measured nothing"; else
  R1="$T/r1"; mk_rig "$R1"; B1=$(git -C "$R1" rev-parse HEAD); harden "$R1"
  git -C "$R1" commit -q -am "harden" -m "Gate-Mutant: $(j tests/test_mod.py lib/nothere.py a b)" -m "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'sorted(set(xs)')" -m "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'list(xs)')"
  O1=$(scan "$R1" "$B1")
  eq "dois mutantes errados e um que mata: o teste novo o pega e o velho não -> mut=killed" "$(printf '%s\n' "$O1" | grep -c 'FILE tests/test_mod.py kind=py state=passes-on-base why=- old=old-passes mut=killed$')" "1"
  eq "...TOTALS killed=1 e veredito matou-mutantes (não recusa)" "$(verdict "$O1")|$(printf '%s\n' "$O1" | grep -c 'TOTALS .* killed=1$')" "matou-mutantes|1"
  eq "...o log diz o que foi medido" "$(grep -c 'answer=killed declared=3 tried=3 green=0 basecaught=0 defective=2 unknown=0' "$T/scan.err")" "1"
  R2="$T/r2"; mk_rig "$R2"; B2=$(git -C "$R2" rev-parse HEAD); harden "$R2"; git -C "$R2" commit -q -am harden
  O2=$(scan "$R2" "$B2")
  eq "sem mutante declarado: a linha FILE não ganha mut= e continua passou-na-base (controle: a saída exige o mutante)" "$(printf '%s\n' "$O2" | grep -c '^FILE .* old=old-passes$')|$(verdict "$O2")" "1|passou-na-base"
  R3="$T/r3"; mk_rig "$R3"; B3=$(git -C "$R3" rev-parse HEAD); harden "$R3"
  git -C "$R3" commit -q -am harden -m "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'sorted(set(xs), key=None)')"
  O3=$(scan "$R3" "$B3")
  eq "mutante equivalente que o teste novo não pega -> mut=survived, continua recusado" "$(printf '%s\n' "$O3" | grep -c 'mut=survived$')|$(verdict "$O3")" "1|passou-na-base"
  R4="$T/r4"; mk_rig "$R4"; B4=$(git -C "$R4" rev-parse HEAD); harden "$R4"
  git -C "$R4" commit -q -am harden -m "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'None')"
  O4=$(scan "$R4" "$B4")
  eq "mutante que o teste VELHO também pega (nada foi endurecido) -> survived, recusado" "$(printf '%s\n' "$O4" | grep -c 'mut=survived$')|$(verdict "$O4")|$(grep -c 'basecaught=1' "$T/scan.err")" "1|passou-na-base|1"
  R5="$T/r5"; mk_rig "$R5"; B5=$(git -C "$R5" rev-parse HEAD); harden "$R5"; printf 'def dedupe(xs):\n    return sorted(set(xs))  # tocado\n' > "$R5/lib/mod.py"
  git -C "$R5" commit -q -am harden -m "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'list(xs)')"
  O5=$(scan "$R5" "$B5")
  eq "a mesma morte, mas o diff também mexe em produção -> survived:not-test-only, recusado (fix+teste que passa sem o fix é o caso que o check existe para pegar)" \
    "$(printf '%s\n' "$O5" | grep -c 'mut=survived:not-test-only:lib/mod.py$')|$(verdict "$O5")" "1|passou-na-base"
  R6="$T/r6"; mk_rig "$R6"; B6=$(git -C "$R6" rev-parse HEAD); printf 'from mod import dedupe\n\n\ndef test_new():\n    assert dedupe([2, 2]) == [2]\n' > "$R6/tests/test_new.py"
  git -C "$R6" add -A; git -C "$R6" commit -q -m "novo teste" -m "Gate-Mutant: $(j tests/test_new.py lib/mod.py "$SO" 'list(xs)')"
  O6=$(scan "$R6" "$B6")
  eq "teste NOVO (sem forma velha para comparar) não ganha a saída, mesmo com mutante que ele pega" "$(printf '%s\n' "$O6" | grep -c 'old=added$')|$(verdict "$O6")" "1|passou-na-base"
  R7="$T/r7"; mk_rig "$R7"; printf 'from mod import dedupe\n\n\ndef test_b():\n    assert dedupe([]) == []\n' > "$R7/tests/test_z.py"; git -C "$R7" add -A; git -C "$R7" commit -q -m z; B7=$(git -C "$R7" rev-parse HEAD)
  harden "$R7"; printf 'from mod import dedupe\n\n\ndef test_b():\n    assert dedupe([]) == []  # só comentário\n' > "$R7/tests/test_z.py"
  git -C "$R7" commit -q -am harden -m "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'list(xs)')"
  O7=$(scan "$R7" "$B7")
  eq "dois testes: o 1º mata o mutante, o 2º (sem declaração) roda DEPOIS e não vê o mutante (falhou=0) -> matou-mutantes" \
    "$(printf '%s\n' "$O7" | grep -c 'TOTALS files=2 counted=2 copy_ok=2 ran=2 failed=0 .* killed=1$')|$(verdict "$O7")" "1|matou-mutantes"
  # o 1º arquivo deixa a medição envenenada: o 2º não é medido (a árvore não é mais a base)
  eval "$(declare -f _gate_base_test_measure_one | sed '1s/^_gate_base_test_measure_one/_orig_measure_one/')"
  _gate_base_test_measure_one() { case "$2" in (tests/test_mod.py) : > "$scratch/.mut-poisoned"; echo "passes-on-base - old-passes killed" ;; (*) _orig_measure_one "$@" ;; esac; }
  O8=$(scan "$R7" "$B7")
  eq "envenenada pelo 1º, o 2º vira unmeasured mutant-not-restored (nunca recusa)" "$(printf '%s\n' "$O8" | grep -c 'tests/test_z.py kind=py state=unmeasured why=mutant-not-restored')|$(verdict "$O8")" "1|nao-consegui-medir"
  eval "$(declare -f _orig_measure_one | sed '1s/^_orig_measure_one/_gate_base_test_measure_one/')"
  # um mutante que o guard não consegue fechar (unknown) conta como não classificado, nunca como recusável
  eval "$(declare -f _gate_base_test_pymut_state | sed '1s/^_gate_base_test_pymut_state/_orig_pymut_state/')"
  _gate_base_test_pymut_state() { echo "unknown:budget"; }
  O9=$(scan "$R2" "$B2")
  eq "mut=unknown -> unclassified=1, sem recusa (nao-consegui-medir)" "$(printf '%s\n' "$O9" | grep -c 'old=old-passes mut=unknown:budget$')|$(printf '%s\n' "$O9" | grep -c 'unclassified=1 py=1 js=0 killed=0$')|$(verdict "$O9")" "1|1|nao-consegui-medir"
  eval "$(declare -f _orig_pymut_state | sed '1s/^_orig_pymut_state/_gate_base_test_pymut_state/')"

  echo "── 5. ponto de chamada (bloco verbatim) ──"
  BLOCK=$(awk '/Step 5b-pre2 \(ga-rstae\)/,/^fi$/' "$GUARD")
  if [ -z "$BLOCK" ]; then bad "could not extract the arm-B block from the guard"; else
    run_block() {   # run_block <rig> <bead> <branch>: imprime o exit do bloco; os efeitos caem em $LOGF
      ( GATE_GUARD_LIB_ONLY=1 . "$GUARD"; set -euo pipefail
        RIG_PATH="$1"; BEAD_ID="$2"; BRANCH="$3"; MARKER_ID="mk-e2e"; GC_CITY="/nonexistent-city"
        log() { echo "LOG $*" >> "$LOGF"; }; err() { echo "ERR $*" >> "$LOGF"; }; set_gate_status() { echo "STATUS $*" >> "$LOGF"; }
        bd() { printf 'BD %s\n' "$(printf '%s ' "$@" | tr '\n' ' ')" >> "$LOGF"; return 0; }
        eval "$BLOCK" ) >/dev/null 2>&1; echo $?; }
    mk_remote() { local d="$1" br="$2"; mkdir -p "$d"; git init -q --bare "$d/origin.git"; mk_rig "$d/rig"; git -C "$d/rig" branch -M main
      git -C "$d/rig" remote add origin "$d/origin.git"; git -C "$d/rig" push -q origin main; git -C "$d/rig" checkout -q -b "$br"; }
    pushit() { git -C "$1/rig" commit -q -am harden ${2:+-m "$2"}; git -C "$1/rig" push -q origin "$3"; }
    logged() { grep -c -E -- "$1" "$LOGF" 2>/dev/null || true; }
    BEAD=ga-pj5va; eq "o bead de fixture está no braço B" "$(gate_ab_arm_for_bead $BEAD)" "B"
    E1="$T/e1"; mk_remote "$E1" feat/e1; harden "$E1/rig"; pushit "$E1" "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'list(xs)')" feat/e1
    LOGF="$T/e1.log"; : > "$LOGF"; RC=$(run_block "$E1/rig" $BEAD feat/e1)
    eq "com o mutante que mata: o bloco termina (exit 0), sem recusa" "$RC|$(logged '^STATUS')" "0|0"
    eq "veredito matou-mutantes com killed=1 na linha AB-BASE-TEST" "$(logged 'AB-BASE-TEST bead=ga-pj5va arm=B verdict=matou-mutantes .* killed=1 ')" "1"
    eq "o marcador ganha gate-ab-basetest:matou-mutantes" "$(logged 'BD .*label add mk-e2e gate-ab-basetest:matou-mutantes')" "1"
    E2="$T/e2"; mk_remote "$E2" feat/e2; harden "$E2/rig"; pushit "$E2" "" feat/e2
    LOGF="$T/e2.log"; : > "$LOGF"; RC=$(run_block "$E2/rig" $BEAD feat/e2)
    eq "sem mutante: recusa (exit 1), marcador em error, veredito passou-na-base" "$RC|$(logged '^STATUS mk-e2e error')|$(logged 'verdict=passou-na-base ')" "1|1|1"
    eq "o comentário da recusa ensina a saída do pytest: a linha Gate-Mutant e como o guard a mede" "$(logged 'BD .*comment mk-e2e .*PYTEST file above.*Gate-Mutant: .*accepts the change if your test is GREEN without it and RED with it')" "1"
    E3="$T/e3"; mk_remote "$E3" feat/e3; harden "$E3/rig"; printf 'def dedupe(xs):\n    return sorted(set(xs))  # tocado\n' > "$E3/rig/lib/mod.py"
    pushit "$E3" "Gate-Mutant: $(j tests/test_mod.py lib/mod.py "$SO" 'list(xs)')" feat/e3
    LOGF="$T/e3.log"; : > "$LOGF"; RC=$(run_block "$E3/rig" $BEAD feat/e3)
    eq "mutante que mata mas o diff mexe em produção: recusa, e o comentário diz por quê" "$RC|$(logged 'declared mutants, as the guard measured them: tests/test_mod.py -> survived:not-test-only:lib/mod.py')" "1|1"
  fi
fi
echo "  PASS=$PASS  FAIL=$FAIL  SKIP=$SKIP"
[ "$FAIL" -eq 0 ]
