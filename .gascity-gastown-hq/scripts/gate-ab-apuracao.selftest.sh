#!/usr/bin/env bash
# gate-ab-apuracao.selftest.sh — ga-xz8lshy: a seção «recusas FALSAS conhecidas» da apuração do A/B (ga-rstae). O experimento mede o que o check faz, não o que ele errou:
# uma recusa do braço B conferida como falsa (wa-23u09n, só-teste que endurece pytest sem saída honesta) é contada à parte, e o que não se consegue ler NÃO vira «nenhuma».
# ga-i8q58l7 (mutantes sobreviventes do lastro): o resto da apuração também é medido — a tabela por braço (1ª tentativa, não o último veredito), o lift, o piso de 286 branches, a janela por data,
# a seção de verdicts do log do guard, as saídas FATAL (2 e 3) e o diretório de trabalho próprio em $TMPDIR (a jaula do hq-mutate só deixa escrever no slot).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/gate-ab-apuracao.sh"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { [ "$2" = "$3" ] && ok "$1" || bad "$1 — got '$2', want '$3'"; }
[ -f "$SCRIPT" ] || { echo "FATAL: missing $SCRIPT"; exit 1; }
grep -c 'recusas FALSAS conhecidas' "$SCRIPT" >/dev/null || { echo "FATAL: the tally has no false-refusal section"; exit 1; }   # na base falha rápido
T="$(mktemp -d "${TMPDIR:-/tmp}/gate-ab-apuracao-selftest.XXXXXX")"; trap 'rm -rf "$T"' EXIT
HQ="$T/hq"; mkdir -p "$HQ/packs/town-deltas/assets" "$HQ/.gc/logs"
# a apuração extrai a função de braço do guard VIVO: aqui um guard de mentira que só a tem, copiada do real
sed -n '/^gate_ab_arm_for_bead()/,/^}/p' "$HERE/../packs/town-deltas/assets/quality-gate-guard.sh" > "$HQ/packs/town-deltas/assets/quality-gate-guard.sh"
: > "$HQ/.gc/logs/quality-gate-dispatcher.log"
GL="$HQ/.gc/logs/quality-gate-guard.log"
printf '%s\n' \
  '[2026-11-02T01:28:00Z] AB-BASE-TEST bead=wa-23u09n arm=B verdict=passou-na-base branch=crew/digo/wa-23u09n base=x detected=2 outside-subtree=0' \
  '[2026-11-02T01:29:00Z] AB-BASE-TEST bead=wa-23u09n2 arm=B verdict=passou-na-base branch=b base=x detected=1 outside-subtree=0' \
  '[2026-11-02T01:30:00Z] AB-BASE-TEST bead=ga-zzzzz arm=B verdict=passou-na-base branch=b base=x detected=1 outside-subtree=0' \
  '[2026-11-02T01:31:00Z] AB-BASE-TEST bead=wa-23u09n arm=B verdict=reprovou-na-base branch=b base=x detected=1 outside-subtree=0' > "$GL"
REG="$T/reg.tsv"
printf '# comentario\nwa-23u09n\tga-sd76o8l\t2026-11-02\tso-teste que endurece pytest\tga-xz8lshy\n' > "$REG"
mkdir "$T/tmp"
run() { GC_CITY="$HQ" TMPDIR="$T/tmp" GATE_AB_FALSE_REG="$1" bash "$SCRIPT" 2>&1; }
OUT=$(run "$REG")
eq "o registro cruza com o log: a recusa de wa-23u09n é a única conhecida como falsa (wa-23u09n2 e o reprovou-na-base não contam)" \
  "$(printf '%s\n' "$OUT" | grep -c 'wa-23u09n  marcador ga-sd76o8l  2026-11-02  recusas no log: 1  conserto: ga-xz8lshy')" "1"
eq "o total: 3 passou-na-base do braço B, 1 falsa conhecida, 2 sem registro de falsa" \
  "$(printf '%s\n' "$OUT" | grep -c 'passou-na-base do braco B no log: 3; falsas conhecidas entre elas: 1; sem registro de falsa: 2')" "1"
eq "um registro basta: não diz «nenhuma registrada» e o diretório de trabalho da apuração não sobra em \$TMPDIR" \
  "$(printf '%s\n' "$OUT" | grep -c 'nenhuma registrada')|$(ls -A "$T/tmp" | wc -l | tr -d ' ')" "0|0"
printf '# so comentario\n' > "$T/empty.tsv"
OUT=$(run "$T/empty.tsv")
eq "registro só com comentários: diz «nenhuma registrada» e 0 falsas (o log foi lido)" \
  "$(printf '%s\n' "$OUT" | grep -c 'nenhuma registrada')|$(printf '%s\n' "$OUT" | grep -c 'falsas conhecidas entre elas: 0; sem registro de falsa: 3')" "1|1"
OUT=$(run "$T/nao-existe.tsv")
eq "registro ilegível: FALHA, e NÃO «nenhuma registrada» nem totais" \
  "$(printf '%s\n' "$OUT" | grep -c 'FALHA: nao consigo ler .*nao-existe.tsv')|$(printf '%s\n' "$OUT" | grep -c 'nenhuma registrada')|$(printf '%s\n' "$OUT" | grep -c 'falsas conhecidas entre elas')" "1|0|0"
rm -f "$GL"; mkdir "$GL"   # um diretório no lugar do log: o grep dá rc 2, que é erro e não zero
OUT=$(run "$REG")
eq "log do guard ilegível: FALHA no cruzamento, sem totais inventados" \
  "$(printf '%s\n' "$OUT" | grep -c 'FALHA: nao consigo ler .*quality-gate-guard.log — o registro NAO foi cruzado')|$(printf '%s\n' "$OUT" | grep -c 'falsas conhecidas entre elas')" "1|0"
# ── ga-i8q58l7: a apuração por braço, o lift, o piso, a janela, os verdicts e as saídas FATAL ──
cnt() { printf '%s\n' "$OUT" | grep -c -E -- "$1"; }          # linhas da saída que casam (0 = nenhuma; o grep sem casamento sai 1, mas o $(…) só lê o número)
mkhq() { mkdir -p "$1/packs/town-deltas/assets" "$1/.gc/logs"; cp "$HQ/packs/town-deltas/assets/quality-gate-guard.sh" "$1/packs/town-deltas/assets/"; : > "$1/.gc/logs/quality-gate-dispatcher.log"; : > "$1/.gc/logs/quality-gate-guard.log"; }
dl() { printf '[%sT01:00:00Z] gate branch=crew/%s verdict=%s\n' "$2" "$3" "$4" >> "$1/.gc/logs/quality-gate-dispatcher.log"; }   # dl <hq> <data> <bead> <PASS|FAIL>
runh() { local h="$1"; shift; OUT=$(GC_CITY="$h" TMPDIR="$T/tmp" GATE_AB_FALSE_REG="$REG" bash "$SCRIPT" "$@" 2>&1); RC=$?; }
# beads de cada braço: a função de braço do guard (a MESMA que a apuração usa), não uma lista escrita à mão que o guard poderia contrariar
eval "$(sed -n '/^gate_ab_arm_for_bead()/,/^}/p' "$HERE/../packs/town-deltas/assets/quality-gate-guard.sh")"
AIDS=(); BIDS=(); n=0
while [ "${#AIDS[@]}" -lt 290 ] || [ "${#BIDS[@]}" -lt 290 ]; do
  n=$((n+1)); [ "$n" -lt 20000 ] || { echo "FATAL: a função de braço do guard não separa as beads em dois braços"; exit 1; }
  id=$(printf 'ga-t%04d' "$n")
  if [ "$(gate_ab_arm_for_bead "$id")" = "A" ]; then AIDS+=("$id"); else BIDS+=("$id"); fi
done
A1=${AIDS[0]}; A2=${AIDS[1]}; A3=${AIDS[2]}; B1=${BIDS[0]}; B2=${BIDS[1]}

# (1) a taxa é da PRIMEIRA tentativa de cada branch: A1 reprova e depois passa (conta 1 FAIL), nunca «passou no fim»
H1="$T/h1"; mkhq "$H1"
dl "$H1" 2026-11-02 "$A1" FAIL; dl "$H1" 2026-11-02 "$A1" PASS; dl "$H1" 2026-11-02 "$A2" PASS; dl "$H1" 2026-11-02 "$A3" PASS
dl "$H1" 2026-11-02 "$B1" PASS; dl "$H1" 2026-11-02 "$B2" FAIL
runh "$H1"
eq "tabela do braço A: 3 branches, 2 passaram de primeira (a que reprovou e depois passou conta como FAIL), 66%" "$(cnt '^  A \(ctrl\) +3 +2 +66%$')" "1"
eq "tabela do braço B: 2 branches, 1 passou de primeira, 50%" "$(cnt '^  B \(exp\) +2 +1 +50%$')" "1"
eq "lift = B - A em pontos percentuais (50 - 66)" "$(cnt '^  lift \(B - A\): -16pp$')" "1"
eq "sem data de corte: «log inteiro»; e a apuração sai 0" "$(cnt 'janela: log inteiro')|$(cnt 'janela: a partir de')|$RC" "1|0|0"
eq "menor braço = 2: abaixo de 286 avisa «NAO CONCLUSIVO» e diz quantas branches faltam (286 - 2)" "$(cnt 'menor braco hoje: 2 branches$')|$(cnt 'AINDA NAO CONCLUSIVO')|$(cnt 'precisa de 284 branches a mais')" "1|1|1"

# (2) o piso: com 286 branches no menor braço a apuração é conclusiva — o aviso só vale ABAIXO de 286
H2="$T/h2"; mkhq "$H2"; i=0
while [ "$i" -lt 286 ]; do dl "$H2" 2026-11-02 "${AIDS[$i]}" PASS; dl "$H2" 2026-11-02 "${BIDS[$i]}" PASS; i=$((i+1)); done
dl "$H2" 2026-11-02 "${AIDS[286]}" FAIL   # A tem 287: o menor braço continua sendo B, com 286
runh "$H2"
eq "286 no menor braço: nada de aviso, e o menor braço é lido certo" "$(cnt 'menor braco hoje: 286 branches$')|$(cnt 'AINDA NAO CONCLUSIVO')" "1|0"
eq "tabela com 287 / 286 branches: o 100% é calculado, não «n/a»" "$(cnt '^  A \(ctrl\) +287 +286 +99%$')|$(cnt '^  B \(exp\) +286 +286 +100%$')" "1|1"

# (3) um braço com 1 branch só: 100% e lift 0 (não «n/a», e a linha do lift existe)
H3="$T/h3"; mkhq "$H3"; dl "$H3" 2026-11-02 "$A1" PASS; dl "$H3" 2026-11-02 "$B1" PASS
runh "$H3"
eq "1 branch em cada braço: 100% nos dois e a linha do lift existe (0pp)" "$(cnt '^  A \(ctrl\) +1 +1 +100%$')|$(cnt '^  B \(exp\) +1 +1 +100%$')|$(cnt '^  lift \(B - A\): 0pp$')" "1|1|1"

# (4) braço sem nenhuma branch: «n/a» e SEM lift (nunca divisão por zero)
H4="$T/h4"; mkhq "$H4"; dl "$H4" 2026-11-02 "$A1" PASS
runh "$H4"
eq "só o braço A tem branches: B diz «n/a», não há lift e nada de «division by 0»" "$(cnt '^  B \(exp\) +0 +0 +n/a$')|$(cnt 'lift \(B - A\)')|$(cnt '[Dd]ivision')|$(cnt '^  A \(ctrl\) +1 +1 +100%$')" "1|0|0|1"
H5="$T/h5"; mkhq "$H5"; dl "$H5" 2026-11-02 "$B1" FAIL
runh "$H5"
eq "só o braço B tem branches: A diz «n/a», não há lift e nada de «division by 0»" "$(cnt '^  A \(ctrl\) +0 +0 +n/a$')|$(cnt 'lift \(B - A\)')|$(cnt '[Dd]ivision')|$(cnt '^  B \(exp\) +1 +0 +0%$')" "1|0|0|1"
H6="$T/h6"; mkhq "$H6"
runh "$H6"
eq "log sem nenhuma linha de veredito: os dois braços «n/a», menor braço 0" "$(cnt '^  A \(ctrl\) +0 +0 +n/a$')|$(cnt '^  B \(exp\) +0 +0 +n/a$')|$(cnt 'menor braco hoje: 0 branches$')|$(cnt 'precisa de 286 branches a mais')" "1|1|1|1"

# (5) a janela por data: a data de corte entra (>=), o que é anterior sai
H7="$T/h7"; mkhq "$H7"
dl "$H7" 2026-10-01 "$A1" PASS; dl "$H7" 2026-10-01 "$B1" PASS; dl "$H7" 2026-11-02 "$A2" PASS; dl "$H7" 2026-11-03 "$A3" FAIL
runh "$H7"
eq "sem corte: as 3 do braço A e a 1 do B entram" "$(cnt '^  A \(ctrl\) +3 +2 +66%$')|$(cnt '^  B \(exp\) +1 +1 +100%$')" "1|1"
runh "$H7" 2026-11-02
eq "com corte 2026-11-02: a janela é dita, a de 11-02 entra (>=) e as de outubro saem" "$(cnt 'janela: a partir de 2026-11-02$')|$(cnt 'janela: log inteiro')|$(cnt '^  A \(ctrl\) +2 +1 +50%$')|$(cnt '^  B \(exp\) +0 +0 +n/a$')" "1|0|1|1"

# (6) os verdicts do check por braço vêm do log do GUARD (não do do dispatcher), contados e ordenados
H8="$T/h8"; mkhq "$H8"
printf '%s\n' \
  '[2026-11-02T01:28:00Z] AB-BASE-TEST bead=wa-aaaaa arm=B verdict=passou-na-base branch=b base=x detected=2 outside-subtree=0' \
  '[2026-11-02T01:29:00Z] AB-BASE-TEST bead=wa-bbbbb arm=B verdict=passou-na-base branch=b base=x detected=1 outside-subtree=0' \
  '[2026-11-02T01:30:00Z] AB-BASE-TEST bead=wa-ccccc arm=A verdict=reprovou-na-base branch=b base=x detected=1 outside-subtree=0' > "$H8/.gc/logs/quality-gate-guard.log"
runh "$H8"
eq "verdicts por braço, contados (2 passou-na-base no B, 1 reprovou-na-base no A) e sem «FALHA» da seção" \
  "$(cnt ' 2 +B passou-na-base$')|$(cnt ' 1 +A reprovou-na-base$')|$(cnt 'esta secao NAO foi apurada')|$(cnt 'nenhuma submissao em braco B apurada')" "1|1|0|1"
printf '%s\n' '[2026-11-02T01:30:00Z] AB-BASE-TEST bead=wa-ccccc arm=A verdict=reprovou-na-base branch=b base=x detected=1 outside-subtree=0' > "$H8/.gc/logs/quality-gate-guard.log"
runh "$H8"
eq "log do guard legível mas sem nenhum passou-na-base do B: 0 é 0 (não «ilegível»), com o total e as recusas do registro em 0" \
  "$(cnt 'recusas no log: 0')|$(cnt 'passou-na-base do braco B no log: 0; falsas conhecidas entre elas: 0; sem registro de falsa: 0')|$(cnt 'NAO foi cruzado')" "1|1|0"
rm -f "$H8/.gc/logs/quality-gate-guard.log"
runh "$H8"
eq "log do guard AUSENTE: a seção de verdicts diz «NAO foi apurada» (isto não é «vazio») e o cruzamento do registro também falha" \
  "$(cnt 'FALHA: nao consigo ler .*quality-gate-guard.log — esta secao NAO foi apurada')|$(cnt 'nenhuma submissao em braco B apurada')|$(cnt 'FALHA: nao consigo ler .*quality-gate-guard.log — o registro NAO foi cruzado')" "1|0|1"

# (7) as saídas FATAL: rc 2 sem guard ou sem log, rc 3 quando o guard perdeu a função de braço — e nada é apurado
H9="$T/h9"; mkhq "$H9"; rm -f "$H9/.gc/logs/quality-gate-dispatcher.log"
runh "$H9"
eq "sem o log do dispatcher: rc 2, FATAL e nenhuma tabela" "$RC|$(cnt 'FATAL: nao consigo ler .*quality-gate-dispatcher.log')|$(cnt 'APURACAO DO A/B')" "2|1|0"
H10="$T/h10"; mkhq "$H10"; rm -f "$H10/packs/town-deltas/assets/quality-gate-guard.sh"
runh "$H10"
eq "sem o guard: rc 2, FATAL e nenhuma tabela" "$RC|$(cnt 'FATAL: nao consigo ler .*quality-gate-guard.sh')|$(cnt 'APURACAO DO A/B')" "2|1|0"
H11="$T/h11"; mkhq "$H11"; printf '# o guard andou: sem a funcao de braco\n' > "$H11/packs/town-deltas/assets/quality-gate-guard.sh"
runh "$H11"
eq "guard sem gate_ab_arm_for_bead: rc 3, FATAL e nenhuma tabela (nunca uma regra de braço adivinhada)" "$RC|$(cnt 'FATAL: gate_ab_arm_for_bead\(\) nao encontrada')|$(cnt 'APURACAO DO A/B')" "3|1|0"
OUT=$(GC_CITY="$H1" TMPDIR="$T/nao-existe" GATE_AB_FALSE_REG="$REG" bash "$SCRIPT" 2>&1); RC=$?
eq "sem como criar o diretório de trabalho: rc 2, FATAL e nenhuma tabela (nunca apura sobre arquivo de outra rodada)" "$RC|$(cnt 'FATAL: nao consigo criar o diretorio de trabalho')|$(cnt 'APURACAO DO A/B')" "2|1|0"
echo "  PASS=$PASS  FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
