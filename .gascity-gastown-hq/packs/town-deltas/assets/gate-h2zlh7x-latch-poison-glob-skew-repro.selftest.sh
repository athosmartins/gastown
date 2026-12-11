#!/bin/bash
# gate-h2zlh7x-latch-poison-glob-skew-repro.selftest.sh — ga-h2zlh7x: os 3 achados RARO do gate em ga-mum7z0a sobre o trinco de reserva do quality-gate-dispatcher.sh.
#
# Contents
#   O que reproduz · Controles · Como roda · Plataforma
#
# O QUE REPRODUZ (o dispatcher REAL: os blocos extraídos pelos sentinelas SELFTEST-EXTRACT, cada varredura num processo bash PRÓPRIO sob set -euo pipefail, como em produção)
#   A  uma pasta de trinco envenenada (rc 2 do take) parava a admissão da fila INTEIRA a cada varredura: o 1º marker da ordem dava rc 2 e a varredura saía 0 sem olhar os outros
#        A1 depois de N=3 varreduras seguidas com rc 2 no MESMO marker (o padrão do runbook: a 2ª ainda é inerte e a 3ª é a que pula), a varredura o pula (como o trinco velho que não sai) e reserva o próximo da ordem
#        A2 e avisa UMA vez (um aviso, não um por varredura)
#        A3 a pasta volta a ler: o marker é reservável de novo, e o placar de rc 2 recomeça do zero (K5: um novo envenenamento sai pelo aviso de inércia da 1ª varredura, NÃO pela linha de marker pulado)
#        A4 o diretório de trincos inteiro quebrado (todo marker dá rc 2): nenhum marker é reservado em varredura nenhuma e o aviso é UM só, não um por marker
#   B  a retomada do trinco velho apagava mais do que os arquivos-dono
#        B1 um arquivo estranho chamado «*» virava glob dos arquivos do diretório de trabalho do processo na laçada de remoção: apagava um arquivo-dono que NÃO estava na leitura
#        B2 qualquer arquivo chamado own.* era apagado, não só own.<pid>.<época>.<sorteio>
#   C  trinco com a data de modificação no FUTURO (relógio atrasado, pasta restaurada) dava idade negativa e valia «vivo» até o relógio alcançar
#        C1 mais de um TTL à frente do relógio → rc 2 (idade ilegível) com WARN que nomeia o marker, e a pasta fica como estava · C2 idem com o futuro de 1 ano
# CONTROLES (passam antes e depois do conserto; o conserto errado os quebra)
#   K1 o trinco velho de um dono morto, com o nome no formato real, é retomado (rc 0) · K2 o trinco de 5 s de outra admissão dá rc 1 SEM aviso
#   K3 trinco 5 s no futuro (dentro do TTL) segue «vivo»: rc 1 SEM aviso · K4 as primeiras varreduras com rc 2 seguem inertes (nada reservado, rc 0, aviso)
# COMO: cada caso roda os blocos claim-latch-fns / claim-latch-select extraídos do dispatcher; `notify` e `gc` são funções do processo que gravam no log do caso (qualquer um dos dois conta como «avisou»).
# PLATAFORMA: o stat do nó Linux é o GNU; o teste emula só o formato do macOS que o dispatcher usa (stat -f %m), e só onde o stat da máquina não o entende.
# Última linha: RESULTADO falhas=N de M: <ids vermelhos> (o repro-lock casa o conjunto exato).
set -u
unset GATE_ADMIT_INSTANCE GATE_ROLE GATE_ADMIT_DECLARED_FILE GATE_ADMIT_DECLARED_TTL GATE_CLAIM_LATCH_DIR GATE_CLAIM_LATCH_TTL GATE_PHASE_C_ONLY GATE_ADMIT_INSTANCE_EFF GATE_ROLE_EFF GATE_LOCK_DIR GATE_CLAIM_LATCH_RC2_DIR GATE_CLAIM_LATCH_RC2_SKIP_AFTER GATE_CLAIM_LATCH_RC2_PAGE_EVERY
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/h2zlh7x.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0; red=""
ok()  { pass=$((pass+1)); echo "ok   $1 $2"; }
bad() { fail=$((fail+1)); red="$red $1"; echo "FAIL $1 $2"; }
# chk <id> <rótulo> <condição: 0 = vale> [detalhe do vermelho]
chk() { if [ "$3" = 0 ]; then ok "$1" "$2"; else bad "$1" "$2 — ${4:-}"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }
flat() { printf '%s' "$1" | tr '\n' '|' | cut -c1-"${2:-160}"; }
mkdir -p "$T/bin"
case "$(stat -f %m / 2>/dev/null || true)" in ''|*[!0-9]*) printf '#!/bin/sh\nif [ "$1" = "-f" ] && [ "$2" = "%%m" ]; then shift 2; exec /usr/bin/stat -c %%Y "$@"; fi\nexec /usr/bin/stat "$@"\n' > "$T/bin/stat"; chmod +x "$T/bin/stat" ;; esac
export PATH="$T/bin:$PATH"

FNS="$T/fns.sh"; SEL="$T/sel.sh"
extract claim-latch-fns "$DISP" > "$FNS"; extract claim-latch-select "$DISP" > "$SEL"
if [ ! -s "$FNS" ] || [ ! -s "$SEL" ]; then
  bad P0 "blocos do dispatcher ausentes (claim-latch-fns=$(wc -c < "$FNS") claim-latch-select=$(wc -c < "$SEL") bytes em $DISP)"
  echo "RESULTADO falhas=$fail de $((pass+fail)):$red"; exit 1
fi

# o diretório de trabalho do processo tem nomes conhecidos: o glob de um arquivo «*» no trinco não pode depender de onde o teste roda
mkdir -p "$T/cwd"; : > "$T/cwd/arquivo-um"; : > "$T/cwd/arquivo-dois"; : > "$T/cwd/own.9.9.9"

# A varredura: um processo bash por rodada, com a cidade num diretório do teste (o placar de rc 2, onde o conserto o guardar, tem de poder gravar)
cat > "$T/sweep.sh" <<'DRV'
cd "$CWD"
set -euo pipefail
GC_CITY="$CITY"; GATE_CLAIM_LATCH_DIR="$L"; MARKER_ORDER_JSON="$ORDER"
log() { echo "LOG: $*"; }; warn() { echo "WARN: $*"; }; err() { echo "ERR: $*"; }
notify() { printf 'SWEEP=%s notify %s\n' "$SWEEP" "$*" >> "$NLOG"; }
gc() { printf 'SWEEP=%s gc %s\n' "$SWEEP" "$*" >> "$NLOG"; }
export GATE_ADMIT_INSTANCE=2
. "$FNS"
MARKER=$(printf '%s' "$MARKER_ORDER_JSON" | jq '.[0]'); MARKER_CLASS=$(printf '%s' "$MARKER_ORDER_JSON" | jq -r '.[0].gate_order_class // empty')
MARKER_ID=$(printf '%s' "$MARKER" | jq -r '.id // empty')
. "$SEL"
printf 'PICKED=%s\n' "$MARKER_ID"
DRV
ORDER='[{"id":"ga-p0","gate_order_class":"P0/bug"},{"id":"ga-p1","gate_order_class":"P1/bug"},{"id":"ga-p2","gate_order_class":"P2/task"}]'
n=0; L=""; CITY=""; NLOG=""; OUT=""; RC=0
fresh() { n=$((n+1)); CITY="$T/c$n/city"; L="$CITY/.gc/runtime/gate-claim-latch"; NLOG="$T/c$n/notify.log"; mkdir -p "$L"; : > "$NLOG"; }
# sweep <varredura nº> → OUT (stdout+stderr da varredura) e RC
sweep() { OUT=$(CWD="$T/cwd" CITY="$CITY" L="$L" ORDER="$ORDER" NLOG="$NLOG" SWEEP="$1" FNS="$FNS" SEL="$SEL" "${BASH:-bash}" "$T/sweep.sh" 2>&1); RC=$?; }
picked() { printf '%s\n' "$OUT" | sed -n 's/^PICKED=//p' | head -n 1; }
# quantas varreduras DIFERENTES avisaram (notify ou gc): «avisa uma vez» = 1, e conta a varredura, não a chamada
paged_sweeps() { sed -n 's/^SWEEP=\([0-9]*\) .*/\1/p' "$NLOG" | sort -u | wc -l | tr -d ' '; }
listing() { local e; [ -d "$1" ] || return 0; if e=$(ls -A "$1" 2>/dev/null); then printf '%s' "$e" | tr '\n' ' ' | sed 's/ *$//'; else printf 'LS-FAILED'; fi; }
age() { python3 -I -c 'import os, sys, time; t = time.time() - float(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$1" "$2"; }   # a pasta com a idade que o caso quer; idade negativa = no futuro
# take <pasta dos trincos> <prelúdio, termina em ;> → OUT e TAKE_RC (o rc que gate_claim_latch_take devolveu; vazio = o processo morreu antes de dizer)
TAKE_RC=""
take() {
  OUT=$(cd "$T/cwd" && "${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; warn() { echo \"WARN: \$*\"; }; GATE_CLAIM_LATCH_DIR='$1'; $2 . '$FNS'; if gate_claim_latch_take ga-x; then echo rc=0; else echo rc=\$?; fi" 2>&1) || true
  TAKE_RC=$(printf '%s\n' "$OUT" | sed -n 's/^rc=\([0-9]*\)$/\1/p' | tail -n 1)
}
REALOWN="own.4242.1700000000.123"   # o formato que gate_claim_latch_take grava: own.<pid>.<época>.<sorteio>

echo "== A: pasta de trinco envenenada de UM marker não para a fila inteira =="
fresh; : > "$L/ga-p0"   # um arquivo no lugar da pasta do marker: o take dá rc 2 (nunca «tomou»)
sweep 1; r1="$RC"; p1=$(picked); w1=$(has "$OUT" WARN && echo sim || echo não)
chk K4 "as primeiras varreduras com rc 2 seguem inertes: a 1ª não reserva nada, sai 0 e avisa (WARN)" "$([ "$r1" = 0 ] && [ -z "$p1" ] && [ "$w1" = sim ]; echo $?)" "rc=$r1 pegou=[$p1] WARN=$w1"
# o driver não solta o trinco entre varreduras (cada uma é um processo que sai sem o trap do dispatcher real): depois do 1º pego, o trinco dele fica e a varredura seguinte pega o marker seguinte. Por isso o que se confere é ONDE o 1º pego cai: a varredura 2 ainda é inerte (nada pego) e a 3 pega ga-p1 (N=3, o padrão do runbook; N=2 pegaria na 2, N=5 só na 5).
all=""; at2=""; at3=""
for i in 2 3 4 5 6; do sweep "$i"; all="$all $(picked)"; case "$i" in 2) at2="$(picked)" ;; 3) at3="$(picked)" ;; esac; done
chk A1 "o rc 2 do mesmo marker (ga-p0) é inerte na varredura 2 (nada pego) e, na 3ª seguida (N=3), ele é pulado e a varredura reserva o próximo da ordem (ga-p1), rc 0" "$([ -z "$at2" ] && [ "$at3" = ga-p1 ]; echo $?)" "varredura 2 pegou=[${at2:-nada}] (esperado nada) varredura 3 pegou=[${at3:-nada}] (esperado ga-p1) (todas as varreduras 2-6:[$all]; hoje a varredura sai 0 sem reservar nada, para sempre)"
chk A2 "avisa UMA vez (notify/gc em uma só varredura), não um por varredura nem nenhum" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1) log=[$(flat "$(cat "$NLOG")" 200)]"
rm -f "$L/ga-p0"; sweep 7; back=$(picked)
chk A3a "a pasta volta a ler (o arquivo some): ga-p0 é reservável de novo" "$([ "$back" = ga-p0 ]; echo $?)" "pegou=[$back] (esperado ga-p0)"
# na varredura 8 os outros dois markers ainda estão com o trinco do driver (ele não solta), então «pulado» e «inerte» dão o mesmo pego (nada) e o mesmo rc (0): o que os separa é o caminho de saída. Inerte = o aviso «NÃO reservo nada»; pulado = a linha «pulei marker(s) cuja pasta de trinco não se lê». Sem o clear do placar (varredura 7) ela sairia pelo pulo.
rm -rf "$L/ga-p0"; : > "$L/ga-p0"; sweep 8; again=$(picked); rcA=$RC
inert8=$(has "$OUT" "NÃO reservo nada" && echo sim || echo não); skip8=$(has "$OUT" "pulei marker(s) cuja pasta de trinco não se lê" && echo sim || echo não)
chk K5 "e o placar recomeça: um novo envenenamento volta a ser inerte na 1ª varredura (nada reservado, rc 0, saída pelo aviso de inércia e NÃO pela linha de marker pulado)" "$([ -z "$again" ] && [ "$rcA" = 0 ] && [ "$inert8" = sim ] && [ "$skip8" = não ]; echo $?)" "pegou=[$again] rc=$rcA aviso de inércia=$inert8 linha de pulo=$skip8 (esperado vazio, 0, sim, não; pulo=sim = o placar não zerou)"
# A4: o diretório de trincos inteiro quebrado (um arquivo no lugar dele): todo marker dá rc 2
fresh; rm -rf "$L"; mkdir -p "${L%/*}"; : > "$L"
picks=""; rcs=""
for i in 1 2 3 4 5 6 7 8; do sweep "$i"; picks="$picks$(picked)"; rcs="$rcs$RC"; done
chk A4 "diretório de trincos inteiro quebrado: nenhum marker é reservado em varredura nenhuma (rc 0 sempre) e o aviso é de UMA varredura só" "$([ -z "$picks" ] && [ "$rcs" = 00000000 ] && [ "$(paged_sweeps)" = 1 ]; echo $?)" "reservou=[$picks] rcs=$rcs varreduras que avisaram=$(paged_sweeps) (esperado: nada reservado, rcs=00000000, 1 aviso)"

echo "== B: a retomada do trinco velho apaga SÓ os arquivos-dono do formato real =="
# B1: o «*» estranho não vira glob. O arquivo-dono que aparece depois da leitura (some do ls, entra na pasta) não pode ser apagado pela expansão do «*» sobre o diretório de trabalho (que tem own.9.9.9)
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/*"; touch -t 202001010000 "$L/ga-x"
cat > "$T/shim-ls-late-owner.sh" <<SHIM
RLS=\$(type -P ls); ls() { "\$RLS" "\$@" || return \$?; case "\$*" in *"\$GATE_CLAIM_LATCH_DIR/ga-x") if [ ! -e "\$GATE_CLAIM_LATCH_DIR/late-done" ]; then : > "\$GATE_CLAIM_LATCH_DIR/late-done"; : > "\$GATE_CLAIM_LATCH_DIR/ga-x/own.9.9.9"; touch -t 202001010000 "\$GATE_CLAIM_LATCH_DIR/ga-x"; fi ;; esac; }
SHIM
take "$L" ". '$T/shim-ls-late-owner.sh';"
chk B1 "arquivo estranho «*» no trinco velho: o arquivo-dono que NÃO estava na leitura (own.9.9.9, que existe no diretório de trabalho) fica, e o rc é 1" "$([ "$TAKE_RC" = 1 ] && [ -e "$L/ga-x/own.9.9.9" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")] (esperado rc=1 e own.9.9.9 ainda lá: o «*» virava glob e o apagava)"
# B2: own.<qualquer coisa> que não é o formato real é estranho: não se apaga, e o aviso o nomeia
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/own.estranho"; : > "$L/ga-x/$REALOWN"; touch -t 202001010000 "$L/ga-x"; take "$L" ':;'
chk B2 "arquivo estranho chamado own.estranho no trinco velho: NÃO é apagado, o arquivo-dono de verdade sai, rc 1 e o WARN o nomeia" "$([ "$TAKE_RC" = 1 ] && has "$OUT" WARN && has "$OUT" own.estranho && [ "$(listing "$L/ga-x")" = "own.estranho" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")] saída=[$(flat "$OUT" 160)]"

echo "== C: trinco com a data de modificação no futuro =="
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/$REALOWN"; age "$L/ga-x" -600; take "$L" ':;'
chk C1 "trinco 10 min no futuro (mais que o TTL de 180 s): rc 2, WARN que nomeia ga-x, e a pasta fica como estava" "$([ "$TAKE_RC" = 2 ] && has "$OUT" WARN && has "$OUT" ga-x && [ "$(listing "$L/ga-x")" = "$REALOWN" ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2; rc 1 = lido como vivo até o relógio alcançar) saída=[$(flat "$OUT" 160)] trinco=[$(listing "$L/ga-x")]"
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/$REALOWN"; age "$L/ga-x" -31536000; take "$L" ':;'
chk C2 "trinco 1 ano no futuro: rc 2 e a pasta fica como estava (nada é apagado nem retomado)" "$([ "$TAKE_RC" = 2 ] && [ "$(listing "$L/ga-x")" = "$REALOWN" ]; echo $?)" "rc=${TAKE_RC:-?} (esperado 2) trinco=[$(listing "$L/ga-x")]"

echo "== K: controles =="
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/$REALOWN"; touch -t 202001010000 "$L/ga-x"; take "$L" ':;'
chk K1 "o trinco velho de um dono morto, com o nome no formato real, é retomado (rc 0) sem aviso: sobra um só arquivo, o novo" "$([ "$TAKE_RC" = 0 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x" | wc -w | tr -d ' ')" = 1 ] && [ "$(listing "$L/ga-x")" != "$REALOWN" ]; echo $?)" "rc=${TAKE_RC:-?} trinco=[$(listing "$L/ga-x")] saída=[$(flat "$OUT" 140)]"
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/$REALOWN"; age "$L/ga-x" 5; take "$L" ':;'
chk K2 "o trinco de 5 s de outra admissão: rc 1, sem aviso, e o arquivo dela fica" "$([ "$TAKE_RC" = 1 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x")" = "$REALOWN" ]; echo $?)" "rc=${TAKE_RC:-?} saída=[$(flat "$OUT" 140)]"
fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/$REALOWN"; age "$L/ga-x" -5; take "$L" ':;'
chk K3 "trinco 5 s no futuro (dentro do TTL: relógios que diferem por segundos): segue «vivo», rc 1, sem aviso" "$([ "$TAKE_RC" = 1 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x")" = "$REALOWN" ]; echo $?)" "rc=${TAKE_RC:-?} saída=[$(flat "$OUT" 140)]"

echo "RESULTADO falhas=$fail de $((pass+fail)):$red"
[ "$fail" = 0 ]
