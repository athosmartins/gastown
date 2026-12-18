#!/usr/bin/env bash
# gate-pytest-tp-valor.selftest.sh — hermético: mbp-run.sh, o python3 e o taskpolicy são stubs; nada toca o MBP, o live nem o city real.
#
# Contents
#   Achados · O que fica · Casos · Como ler a saída · Equivalentes declarados
#
# ACHADOS (raros do gate de wa-nqckvvp, run ga-h3nxn9tt; bead wa-6b0on06): o VALOR de GATE_PYTEST_TASKPOLICY decide se o pytest que roda AQUI
#   sai sob `taskpolicy -c utility`, e dois jeitos de errar o valor falhavam em silêncio ou quebravam o teste:
#   (1) valor que não aponta para um taskpolicy executável (caminho com typo, `1`, `true`, `taskpolicy` pelo PATH, `OFF`): lido como «desligado», sem
#       uma palavra, e a linha do log não dizia se o prefixo tinha sido aplicado — quem ligou achava o pytest baixo e ele não estava;
#   (2) caminho RELATIVO: o `[ -x ]` e a sonda rodam no cwd de quem chamou, o `exec` roda depois do `cd "$dir"` e não o acha: rc 127, que o revisor lê
#       como pytest que reprovou. Pior ainda um nome nu que existe no cwd (`true`): o exec o acharia pelo PATH e o pytest NEM RODARIA, rc 0 (verde falso).
# O QUE FICA: `off` (ou sem a variável, ou vazia) = desligado; `on` = o taskpolicy do PATH, senão /usr/sbin/taskpolicy; qualquer outra coisa tem de ser um
#   caminho ABSOLUTO executável. Valor que não é nada disso: o pytest roda como hoje (o rc é o dele), com AVISO no stderr que nomeia o valor, e a linha do
#   log ganha "tp": off | on | missing | refused | invalid (campo ausente = nada rodou aqui, o pytest foi só ao MBP).
#   `on` sem taskpolicy executável (nó Linux) continua SEM ruído na tela (é o desenho), mas o log diz tp=missing.
# CASOS: 1 caminho absoluto que não existe / sem permissão de execução · 2 nome nu e `OFF` (inclui o `true` que existe no cwd) · 3 caminho relativo ·
#   4 o que continua valendo (absoluto executável, on, off, sem variável, vazia, taskpolicy que recusa) · 5 verde no MBP: sem campo tp · 6 `on` sem taskpolicy ·
#   7 tp_resolve chamada direto (extraída do script): decide o estado (já resolvida: não decide de novo) e sai 0 em TODOS (off, vazia, inválido, ausente, sem permissão, executável, que recusa, on pelo PATH, já resolvida).
# COMO LER A SAÍDA: só as linhas FAIL e o resumo (SELFTEST_VERBOSE=1 mostra as ok); o repro-lock lê as últimas 12 linhas.
# EQUIVALENTES DECLARADOS (lastro hq-mutants, rodízio de 18/12, ga-rsyjrv1): os sobreviventes de gate-pytest.sh que não são de tp_resolve, e o irmão do laço de opções que o motor ainda não listou (sobrevive, medido), ficam declarados AQUI (o registro lê os dois selftests da
#   família; este é o curto). Os `return 0` -> `return 1` de tp_resolve não se declaram: morrem no caso 7.
# EQUIVALENT 4b1861e769 6b32323263: `-lt` por `-le` no `while [ $i -lt ${#f} ]` de user_r (L146 hoje) e de user_qq (L163 hoje): com i = ${#f} o `c=${f:$i:1}` le vazio e nenhum braço do case (user_r: r, k|m|p|c|o|n|W; user_qq: q, v, k|m|p|c|o|n|W|r) casa com vazio, e o i+1 seguinte encerra o laco do mesmo jeito. MEDIDO em 18/12: user_r e user_qq extraidas do script real, original x `-le`, sobre 54256 casos (toda flag "-" + ate 4 caracteres de um alfabeto com as letras dos dois case, e grupos de varias flags), bash 3.2.57 e 5.3.15: 0 divergencias; um controle que muda o comportamento (o laco para um caractere antes do fim) diverge em 511. Ids novos das mesmas trocas que 0d2104d20e ec78bd7950 2302077770 e 91cf3c7014 declararam em gate-pytest.selftest.sh quando a linha andou
# EQUIVALENT 30fcae7ecf: `-gt 0` por `-ge 0` em `elif [ "$nids" -gt 0 ] && [ $ids_fora -eq 1 ]` (L479 hoje): so difere com nids = 0, e ai ids_fora e 0 (ele so vira 1 dentro do laco, para um id NAO vazio, e nids = `grep -c .` conta a mesma linha nao vazia; em locale UTF-8 o sed que tira os ids ja rejeita o byte invalido, `illegal byte sequence`, e a linha nem existe; em C o `.` do grep o conta). MEDIDO em 18/12 com o pipeline real (sed | sed | sort, printf | grep -c ., o laco) sobre 22 entradas (vazia, so espaco, tab, CR, bytes invalidos, UTF-8, NUL, ESC) em 5 valores de LC_ALL no macOS (BSD grep e sed): 110 casos, 0 divergencias; um controle (`-gt 1`) diverge em 84. GNU sed e grep nao foram medidos: o argumento por escrito vale (sed e grep leem `.` na mesma locale). Id novo da troca que 2754dbb251 e b9a1933e3a declararam em gate-pytest.selftest.sh quando a linha andou
# EQUIVALENT e510f429b4: `-gt 0` por `-ge 0` em `while [ $# -gt 0 ]` do laco das opcoes (L105 hoje): com $# = 0 o case le $1 vazio (o script nao tem `set -u`) e sai pelo `*) break`, o mesmo que sair do laco. MEDIDO em 18/12: original x mutante sobre 10 formas de uso (sem argumento, --dir e --repo que consomem tudo e deixam $# = 0 dentro do laco, um deles sem valor, -h, com e sem --): rc, stdout e stderr identicos nas 10; um controle (`-gt 1`) diverge em 3. Id novo da troca que 13d386aabe e 6af9d6514a declararam em gate-pytest.selftest.sh quando a linha andou
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GP="$HERE/gate-pytest.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/gate-pytest-tp-valor.XXXXXX")
trap 'find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
mkdir -p "$T/bin" "$T/city/.gc/logs" "$T/wt/tests" "$T/semtp" "$T/cwd-true"
: > "$T/wt/tests/test_a.py"; : > "$T/force-local.txt"

# stub do mbp-run: registra a chamada e devolve o que o caso mandou.
cat > "$T/bin/mbp-run" <<'EOF'
#!/usr/bin/env bash
{ echo "MBP_CALL"; for a in "$@"; do echo "  arg:$a"; done; } >> "$STUB_LOG"
[ -n "${STUB_MBP_OUT:-}" ] && cat "$STUB_MBP_OUT"
exit "${STUB_MBP_RC:-0}"
EOF
# stub do python3: `python3 -m pytest <args>`; devolve STUB_LOCAL_RC.
cat > "$T/bin/py" <<'EOF'
#!/usr/bin/env bash
{ echo "LOCAL_CALL cwd=$(pwd -P)"; for a in "$@"; do echo "  arg:$a"; done; } >> "$STUB_LOG"
echo "stub-local-run rc=${STUB_LOCAL_RC:-0}"
exit "${STUB_LOCAL_RC:-0}"
EOF
# stub do taskpolicy, como o de verdade: registra a chamada e faz exec do resto (`-c utility <cmd...>`); STUB_TP_RC recusa o clamp sem rodar nada.
cat > "$T/bin/taskpolicy" <<'EOF'
#!/usr/bin/env bash
{ printf 'TP_CALL'; for a in "$@"; do printf ' [%s]' "$a"; done; echo; } >> "$TP_LOG"
[ -n "${STUB_TP_RC:-}" ] && exit "$STUB_TP_RC"
[ "${1:-}" = "-c" ] || exit 64
shift 2
exec "$@"
EOF
# um `true` executável no cwd (o que o `[ -x true ]` do código antigo achava) e um arquivo sem permissão de execução
printf '#!/bin/sh\nexit 0\n' > "$T/cwd-true/true"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/tp-sem-x"
chmod +x "$T/bin/mbp-run" "$T/bin/py" "$T/bin/taskpolicy" "$T/cwd-true/true"; chmod 644 "$T/bin/tp-sem-x"
export GATE_PYTEST_CITY="$T/city" GATE_PYTEST_MBP_RUN="$T/bin/mbp-run" GATE_PYTEST_PY="$T/bin/py"
export GATE_PYTEST_FORCE_LOCAL_LIST="$T/force-local.txt" STUB_LOG="$T/stub.log" TP_LOG="$T/tp.log"
unset GC_SESSION_NAME

V=${SELFTEST_VERBOSE:-0}; fails=0; n=0
okmsg() { [ "$V" = 1 ] && echo "ok   $1"; return 0; }
expect() { n=$((n+1)); if [ "$2" = "$3" ]; then okmsg "$1 (rc=$3)"; else echo "FAIL $1: esperado rc=$2, veio $3"; fails=$((fails+1)); fi; }
has()    { n=$((n+1)); if grep -q -E -e "$3" "$2"; then okmsg "$1"; else echo "FAIL $1: '$3' ausente em $2"; fails=$((fails+1)); fi; }
hasnt()  { n=$((n+1)); if grep -q -E -e "$3" "$2"; then echo "FAIL $1: '$3' presente em $2"; fails=$((fails+1)); else okmsg "$1"; fi; }
count()  { n=$((n+1)); c=$(grep -c -E -e "$3" "$2"); if [ "$c" = "$4" ]; then okmsg "$1 ($c)"; else echo "FAIL $1: esperado $4 de '$3', vieram $c"; fails=$((fails+1)); fi; }
LOG="$T/city/.gc/logs/gate-pytest.jsonl"
run() { "$GP" --repo wa --dir "$T/wt" "$@" >"$T/out" 2>"$T/err"; echo $?; }
# chave off: o pytest roda aqui, sem passar pelo MBP
reset() { : > "$STUB_LOG"; : > "$TP_LOG"; rm -f "$LOG" "$T/mbp.out"; unset STUB_TP_RC STUB_MBP_RC STUB_MBP_OUT STUB_LOCAL_RC; touch "$T/city/.gc/gate-pytest.off"; }
# o pytest rodou aqui (o rc é o dele) e ninguém chamou o taskpolicy: nem a sonda, nem a execução
sem_prefixo() { has "$1: o pytest rodou mesmo assim" "$STUB_LOG" 'LOCAL_CALL'; hasnt "$1: ninguém chamou o taskpolicy" "$TP_LOG" 'TP_CALL'; }
# AVISO no stderr (nunca no stdout do pytest), uma vez só por invocação
aviso() { has "$1: AVISO dito no stderr" "$T/err" "$2"; hasnt "$1: o AVISO não vai pro stdout" "$T/out" 'AVISO'; count "$1: o AVISO sai uma vez só" "$T/err" 'AVISO' 1; }
sem_aviso() { hasnt "$1: sem AVISO no stderr" "$T/err" 'AVISO'; hasnt "$1: sem AVISO no stdout" "$T/out" 'AVISO'; }
log_tp() { has "$1: o log diz tp=$2" "$LOG" "\"tp\":\"$2\""; }
jvalid() { n=$((n+1)); if python3 -c 'import json,sys; [json.loads(l) for l in open(sys.argv[1]) if l.strip()]' "$2" 2>/dev/null; then okmsg "$1"; else echo "FAIL $1: a linha do log não é JSON válido"; fails=$((fails+1)); fi; }
EXE_AVISO="não é executável.*SEM baixar a prioridade"
INV_AVISO="não é off, on nem um caminho absoluto.*SEM baixar a prioridade"

# 1 caminho ABSOLUTO que não é executável: typo / arquivo que não existe, e arquivo sem permissão de execução
reset; export GATE_PYTEST_TASKPOLICY="$T/nao-existe"; rc=$(STUB_LOCAL_RC=3 run -- tests/test_a.py -q); expect "1a caminho que não existe: o rc é o do pytest" 3 "$rc"
sem_prefixo "1a caminho que não existe"; aviso "1a caminho que não existe" "AVISO: GATE_PYTEST_TASKPOLICY='[^']*nao-existe' $EXE_AVISO"
log_tp "1a caminho que não existe" missing; jvalid "1a caminho que não existe" "$LOG"; has "1a: a linha segue terminando em ntargets" "$LOG" '"ntargets":1\}$'
reset; export GATE_PYTEST_TASKPOLICY="$T/bin/tp-sem-x"; rc=$(STUB_LOCAL_RC=0 run -- tests/test_a.py -q); expect "1b sem permissão de execução: o rc é o do pytest" 0 "$rc"
sem_prefixo "1b sem permissão de execução"; aviso "1b sem permissão de execução" "AVISO: GATE_PYTEST_TASKPOLICY='[^']*tp-sem-x' $EXE_AVISO"; log_tp "1b sem permissão de execução" missing

# 2 valor que não é off, on nem caminho absoluto: nome nu (typo, `1`, `true`, `taskpolicy` que só existe no PATH) e `OFF` — o stub taskpolicy está no PATH de propósito
for v in 1 true taskpolicy yes OFF; do
  reset; export GATE_PYTEST_TASKPOLICY="$v"; rc=$(PATH="$T/bin:$PATH" STUB_LOCAL_RC=3 run -- tests/test_a.py -q); expect "2 valor '$v': o rc é o do pytest" 3 "$rc"
  sem_prefixo "2 valor '$v'"; aviso "2 valor '$v'" "AVISO: GATE_PYTEST_TASKPOLICY='$v' $INV_AVISO"; log_tp "2 valor '$v'" invalid
done
# 2b `true` EXISTE no cwd de quem chamou: o `[ -x true ]` o achava, o exec o resolvia pelo PATH (/usr/bin/true) e o pytest nem rodava — rc 0, verde falso
reset; export GATE_PYTEST_TASKPOLICY=true; rc=$(cd "$T/cwd-true" && STUB_LOCAL_RC=3 run -- tests/test_a.py -q)
expect "2b true no cwd: o rc é o do pytest, nunca o verde falso do true" 3 "$rc"; sem_prefixo "2b true no cwd"; aviso "2b true no cwd" "AVISO: GATE_PYTEST_TASKPOLICY='true' $INV_AVISO"; log_tp "2b true no cwd" invalid

# 3 caminho RELATIVO que existe no cwd de quem chamou: o exec roda depois do `cd "$dir"` e não o acha (rc 127 lido como teste reprovado)
reset; export GATE_PYTEST_TASKPOLICY=./bin/taskpolicy; rc=$(cd "$T" && STUB_LOCAL_RC=3 run -- tests/test_a.py -q)
expect "3a relativo ./: o rc é o do pytest, nunca o 127 do exec que não achou o taskpolicy" 3 "$rc"; sem_prefixo "3a relativo ./"
aviso "3a relativo ./" "AVISO: GATE_PYTEST_TASKPOLICY='\./bin/taskpolicy' $INV_AVISO"; log_tp "3a relativo ./" invalid
reset; export GATE_PYTEST_TASKPOLICY=bin/taskpolicy; rc=$(cd "$T" && STUB_LOCAL_RC=0 run -- tests/test_a.py -q)
expect "3b relativo sem ./: o rc é o do pytest" 0 "$rc"; sem_prefixo "3b relativo sem ./"; aviso "3b relativo sem ./" "AVISO: GATE_PYTEST_TASKPOLICY='bin/taskpolicy' $INV_AVISO"; log_tp "3b relativo sem ./" invalid

# 4 o que continua valendo (controles): absoluto executável, on, off, sem a variável, vazia, taskpolicy que recusa o clamp
reset; export GATE_PYTEST_TASKPOLICY="$T/bin/taskpolicy"; rc=$(STUB_LOCAL_RC=3 run -- tests/test_a.py -q); expect "4a absoluto executável: o rc é o do pytest" 3 "$rc"
has "4a: o pytest saiu sob taskpolicy -c utility" "$TP_LOG" "TP_CALL \[-c\] \[utility\] \[$T/bin/py\] \[-m\] \[pytest\] \[tests/test_a.py\] \[-q\]"; sem_aviso "4a absoluto executável"; log_tp "4a absoluto executável" on
reset; export GATE_PYTEST_TASKPOLICY=on; rc=$(PATH="$T/bin:$PATH" STUB_LOCAL_RC=0 run -- tests/test_a.py -q); expect "4b on pelo PATH" 0 "$rc"
has "4b: usou o taskpolicy do PATH" "$TP_LOG" "TP_CALL \[-c\] \[utility\] \[$T/bin/py\]"; sem_aviso "4b on pelo PATH"; log_tp "4b on pelo PATH" on
reset; export GATE_PYTEST_TASKPOLICY=off; rc=$(PATH="$T/bin:$PATH" STUB_LOCAL_RC=3 run -- tests/test_a.py -q); expect "4c off: o rc é o do pytest" 3 "$rc"; sem_prefixo "4c off"; sem_aviso "4c off"; log_tp "4c off" off
reset; unset GATE_PYTEST_TASKPOLICY; rc=$(PATH="$T/bin:$PATH" STUB_LOCAL_RC=3 run -- tests/test_a.py -q); expect "4d sem a variável: o rc é o do pytest" 3 "$rc"; sem_prefixo "4d sem a variável"; sem_aviso "4d sem a variável"; log_tp "4d sem a variável" off
reset; export GATE_PYTEST_TASKPOLICY=""; rc=$(PATH="$T/bin:$PATH" STUB_LOCAL_RC=0 run -- tests/test_a.py -q); expect "4e variável vazia" 0 "$rc"; sem_prefixo "4e variável vazia"; sem_aviso "4e variável vazia"; log_tp "4e variável vazia" off
reset; export GATE_PYTEST_TASKPOLICY="$T/bin/taskpolicy"; rc=$(STUB_TP_RC=64 STUB_LOCAL_RC=1 run -- tests/test_a.py -q); expect "4f taskpolicy recusa o clamp: o rc é o do pytest, nunca o 64" 1 "$rc"
has "4f: o pytest rodou mesmo assim" "$STUB_LOG" 'LOCAL_CALL'; hasnt "4f: não mandou o pytest pelo taskpolicy" "$TP_LOG" '\[pytest\]'; aviso "4f taskpolicy recusa" "AVISO: .*recusou «-c utility»"; log_tp "4f taskpolicy recusa" refused

# 5 verde no MBP: nada rodou aqui, então a linha NÃO leva tp (campo ausente = não se aplica; «off» seria dizer o que não foi medido)
reset; rm -f "$T/city/.gc/gate-pytest.off"; export GATE_PYTEST_TASKPOLICY="$T/bin/taskpolicy"; printf '%s\n' "." "1 passed in 0.10s" > "$T/mbp.out"; export STUB_MBP_OUT="$T/mbp.out"
rc=$(run -- tests/test_a.py -q); unset STUB_MBP_OUT; expect "5 verde no MBP" 0 "$rc"; hasnt "5: o pytest não rodou aqui" "$STUB_LOG" 'LOCAL_CALL'; has "5: ran=mbp no log" "$LOG" '"ran":"mbp"'
hasnt "5: sem o campo tp (nada rodou aqui)" "$LOG" '"tp"'; hasnt "5: o taskpolicy não foi chamado" "$TP_LOG" 'TP_CALL'

# 6 `on` sem taskpolicy executável (nó Linux): sem ruído na tela, mas o log diz tp=missing. O fallback /usr/sbin/taskpolicy existe no macOS, então o caso roda uma CÓPIA do
#   script com o fallback apontando para um arquivo que não existe, e um PATH sem taskpolicy (o mesmo vale num nó onde ele de fato não está)
n=$((n+1))
if ! grep -q '/usr/sbin/taskpolicy' "$GP"; then
  echo "FAIL 6 fixture: o fallback /usr/sbin/taskpolicy não está mais em gate-pytest.sh — o caso 6 precisa ser reescrito"; fails=$((fails+1))
else
  okmsg "6 fixture: o fallback /usr/sbin/taskpolicy está em gate-pytest.sh"
  sed "s#/usr/sbin/taskpolicy#$T/semtp/taskpolicy#g" "$GP" > "$T/gp-sem-tp.sh"; chmod +x "$T/gp-sem-tp.sh"
  reset; export GATE_PYTEST_TASKPOLICY=on
  ( PATH="$T/semtp:/usr/bin:/bin" STUB_LOCAL_RC=3 "$T/gp-sem-tp.sh" --repo wa --dir "$T/wt" -- tests/test_a.py -q >"$T/out" 2>"$T/err" ); rc=$?
  expect "6 on sem taskpolicy: o rc é o do pytest" 3 "$rc"; sem_prefixo "6 on sem taskpolicy"; sem_aviso "6 on sem taskpolicy (o desenho: nó Linux sem ruído)"; log_tp "6 on sem taskpolicy" missing
fi

# 7 tp_resolve chamada DIRETO (extraída do script, como o json_list do gate-pytest.selftest.sh): o desenho é fail-open — valor que não vale, taskpolicy ausente ou que recusa NUNCA impedem o pytest de rodar — e este caso
#   fixa que o rc 0 da função faz parte disso. Hoje ninguém lê esse rc (a chamada em run_local é uma linha solta, o script não usa `set -e` e nenhum chamador do repo liga errexit), então um `return 1` no lugar de qualquer um dos quatro `return 0`
#   passava por todos os casos acima. Sob errexit (`bash -e`, SHELLOPTS=errexit, um `set -e` futuro) a linha solta ABORTA o wrapper antes do pytest e o revisor lê o rc 1 como teste que reprovou: medido em 18/12 com os
#   mutantes de `want = off` e de valor inválido, sem errexit são idênticos ao original e com `bash -e` saem rc 1 sem rodar o pytest (o original sai 0 e roda nos dois modos). on e refused não têm `return`: saem 0 pelo último comando.
# vazio → FAIL do fixture (a função sumiu do script: renomeada ou movida), nunca "0 casos ok"; falhou/ilegível (sed com rc ≠ 0, ou texto cortado a que falta algum dos 5 estados) → o mesmo FAIL
tpsrc=$(sed -n '/^tp_resolve()/,/^}/p' "$GP"); sed_rc=$?
miss=""; for s in off on missing refused invalid; do case "$tpsrc" in *"TP_STATE=$s"*) ;; *) miss="$miss $s" ;; esac; done
n=$((n+1))
if [ "$sed_rc" -ne 0 ] || [ -z "$tpsrc" ] || [ -n "$miss" ]; then
  echo "FAIL 7 fixture: não extraí tp_resolve inteira de gate-pytest.sh (sed rc=$sed_rc, estados que faltam:${miss:- nenhum}) — o caso 7 precisa ser reescrito"; fails=$((fails+1))
else
  okmsg "7 fixture: tp_resolve extraída de gate-pytest.sh, com os 5 estados"
  eval "$tpsrc"
  say() { printf 'gate-pytest: %s\n' "$*"; }   # o `say` do script: o corpo de tp_resolve o chama para os AVISOs
  # <valor> [TP_PRONTO inicial] → "rc=<rc de tp_resolve> tp=<TP_STATE> bin=<TP_BIN>"; subshell: nada vaza para o caso seguinte. vazio / rc 127 (função não definida) → o `igual` abaixo reprova: nunca passa por omissão
  tp_direto() { ( TP_PRONTO=${2:-0}; TP_BIN=""; TP_STATE=""; GATE_PYTEST_TASKPOLICY=$1; tp_resolve >/dev/null 2>&1; echo "rc=$? tp=$TP_STATE bin=$TP_BIN" ); }
  igual() { n=$((n+1)); if [ "$2" = "$3" ]; then okmsg "$1"; else echo "FAIL $1: esperado [$2], veio [$3]"; fails=$((fails+1)); fi; }
  igual "7a off: decide off e sai 0" "rc=0 tp=off bin=" "$(tp_direto off)"
  igual "7b variável vazia = off: sai 0" "rc=0 tp=off bin=" "$(tp_direto "")"
  for v in 1 true taskpolicy OFF ./bin/taskpolicy bin/taskpolicy; do igual "7c valor inválido '$v': decide invalid e sai 0" "rc=0 tp=invalid bin=" "$(tp_direto "$v")"; done
  igual "7d absoluto que não existe: decide missing e sai 0" "rc=0 tp=missing bin=" "$(tp_direto "$T/nao-existe")"
  igual "7e absoluto sem permissão de execução: decide missing e sai 0" "rc=0 tp=missing bin=" "$(tp_direto "$T/bin/tp-sem-x")"
  igual "7f absoluto executável: decide on e sai 0" "rc=0 tp=on bin=$T/bin/taskpolicy" "$(tp_direto "$T/bin/taskpolicy")"
  igual "7g taskpolicy que recusa o clamp: decide refused e sai 0" "rc=0 tp=refused bin=" "$(export STUB_TP_RC=64; tp_direto "$T/bin/taskpolicy")"
  igual "7h on pelo PATH: decide on e sai 0" "rc=0 tp=on bin=$T/bin/taskpolicy" "$(PATH="$T/bin:$PATH"; tp_direto on)"
  igual "7i já resolvida (a decisão é UMA vez): não decide de novo e sai 0" "rc=0 tp= bin=" "$(tp_direto true 1)"
fi
unset GATE_PYTEST_TASKPOLICY TP_LOG

echo "---"; echo "$((n-fails))/$n ok"
[ $fails -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FALHOU ($fails)"; exit 1; }
