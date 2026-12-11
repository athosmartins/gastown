#!/bin/bash
# gate-9jcejbv-latch-reminder-octal-owner-stuck-prune-repro.selftest.sh — ga-9jcejbv: os 5 achados RARO do gate em ga-h2zlh7x (trinco de reserva do quality-gate-dispatcher.sh) e os irmãos de classe que a sonda achou.
#
# Contents
#   O que reproduz · Controles · Como roda · Plataforma
#
# O QUE REPRODUZ (o dispatcher REAL: os blocos extraídos pelos sentinelas SELFTEST-EXTRACT, cada varredura num processo bash PRÓPRIO sob set -euo pipefail, como em produção)
#   R  o aviso de quem chega ao limite DENTRO da janela de outro nunca mais saía (só o «novo» era listado, e ninguém é «novo» duas vezes)
#        R1 passada a janela de 6 h o lembrete sai e lista TODOS os pulados (ga-p0 e ga-p1) · R4 selo no futuro (relógio atrasado) não cala o aviso de quem chega ao limite agora
#   T  zero à esquerda num número só-dígitos que entra em $(( )) (octal): TTL 08/09/0180/000000008 matava a varredura (T1) · TTL 010 valia 8 no guarda e 10 na idade (T2)
#        placar 010 contava 9 em vez de 11, calado (T4) · placar 08 ficava preso em inerte (T5) · selo 0000000008 engolia o aviso (T6)
#   O  date sem número no carregamento deixava o arquivo-dono com nome que a retomada recusa: rc 1 + WARN em toda rodada, para sempre (O1, O3)
#   S  trinco velho que guarda arquivo estranho (rc 1) pulava o marker só com WARN: não entrava no placar nem avisava (S1, S2, e S8 com o selo que não se grava)
#   G  o placar de um marker que saiu da fila ficava no disco, e o marker voltava já no limite: pulado de uma vez, sem a graça e sem aviso (G1, G2)
#   N  notify que falha ficava calado (N1)
# CONTROLES (passam antes e depois do conserto; o conserto errado os quebra)
#   R2 depois do lembrete a janela recomeça · R3 selo que não se lê não vira um aviso por varredura · R5 relógio ilegível no aviso não vira lembrete por varredura · T3 as grafias que já eram decimais seguem iguais · T7 PAGE_EVERY=0 não liga um aviso por varredura
#   O4 com date normal o nome leva a época real · S3 o marker preso segue pulado e a fila segue · S4 o trinco VIVO de outra admissão nunca conta · S5 o placar do preso zera quando a pasta volta a ler
#   S6 a admissão viva ao lado de um preso não herda o «preso» · S7 o preso que vira «viva» zera o placar · G3 o placar de quem segue na ordem, o selo e os temporários («@…») ficam · G4 ordem que não se lê ou sem id não apaga placar nenhum
#   G5 ordem com elemento que não é objeto não derruba a varredura nem apaga placar · R6 selo que não é época legível não engole o aviso · T8 placar com lixo recomeça de 0 (o filtro de dígitos vem antes do 10#)
# COMO: cada caso roda os blocos claim-latch-fns / claim-latch-select extraídos do dispatcher; `notify` e `gc` são funções do processo que gravam no log do caso (qualquer um dos dois conta como «avisou»).
# PLATAFORMA: o stat do nó Linux é o GNU; o teste emula só o formato do macOS que o dispatcher usa (stat -f %m), e só onde o stat da máquina não o entende.
# Última linha: RESULTADO falhas=N de M: <ids vermelhos> (o repro-lock casa o conjunto exato).
set -u
unset GATE_ADMIT_INSTANCE GATE_ROLE GATE_ADMIT_DECLARED_FILE GATE_ADMIT_DECLARED_TTL GATE_CLAIM_LATCH_DIR GATE_CLAIM_LATCH_TTL GATE_PHASE_C_ONLY GATE_ADMIT_INSTANCE_EFF GATE_ROLE_EFF GATE_LOCK_DIR GATE_CLAIM_LATCH_RC2_DIR GATE_CLAIM_LATCH_RC2_SKIP_AFTER GATE_CLAIM_LATCH_RC2_PAGE_EVERY
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/9jcejbv.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0; red=""
ok()  { pass=$((pass+1)); echo "ok   $1 $2"; }
bad() { fail=$((fail+1)); red="$red $1"; echo "FAIL $1 $2"; }
# chk <id> <rótulo> <condição: 0 = vale> [detalhe do vermelho]
chk() { if [ "$3" = 0 ]; then ok "$1" "$2"; else bad "$1" "$2 — ${4:-}"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }
flat() { printf '%s' "$1" | tr '\n' '|' | cut -c1-"${2:-160}"; }
# ONLY=<letras dos grupos> roda só esses grupos (a bancada de mutantes mira o grupo do caso que o mutante deve derrubar); vazio = todos
g() { case "${ONLY:-}" in '') return 0 ;; *"$1"*) return 0 ;; esac; return 1; }
mkdir -p "$T/bin" "$T/cwd"
case "$(stat -f %m / 2>/dev/null || true)" in ''|*[!0-9]*) printf '#!/bin/sh\nif [ "$1" = "-f" ] && [ "$2" = "%%m" ]; then shift 2; exec /usr/bin/stat -c %%Y "$@"; fi\nexec /usr/bin/stat "$@"\n' > "$T/bin/stat"; chmod +x "$T/bin/stat" ;; esac
export PATH="$T/bin:$PATH"

FNS="$T/fns.sh"; SEL="$T/sel.sh"
extract claim-latch-fns "$DISP" > "$FNS"; extract claim-latch-select "$DISP" > "$SEL"
if [ ! -s "$FNS" ] || [ ! -s "$SEL" ]; then
  bad P0 "blocos do dispatcher ausentes (claim-latch-fns=$(wc -c < "$FNS") claim-latch-select=$(wc -c < "$SEL") bytes em $DISP)"
  echo "RESULTADO falhas=$fail de $((pass+fail)):$red"; exit 1
fi

# A varredura: um processo bash por rodada, com a cidade num diretório do teste. ENVX é um trecho de shell que roda ANTES do bloco (os padrões do bloco leem o ambiente ao carregar)
cat > "$T/sweep.sh" <<'DRV'
cd "$CWD"
set -euo pipefail
GC_CITY="$CITY"; GATE_CLAIM_LATCH_DIR="$L"; MARKER_ORDER_JSON="$ORDER"
log() { echo "LOG: $*"; }; warn() { echo "WARN: $*"; }; err() { echo "ERR: $*"; }
notify() { printf 'SWEEP=%s notify %s\n' "$SWEEP" "$*" >> "$NLOG"; return "${NOTIFYRC:-0}"; }
gc() { printf 'SWEEP=%s gc %s\n' "$SWEEP" "$*" >> "$NLOG"; }
export GATE_ADMIT_INSTANCE=2
[ -z "${ENVX:-}" ] || eval "$ENVX"
. "$FNS"
MARKER=$(printf '%s' "$MARKER_ORDER_JSON" | jq '.[0]' 2>/dev/null) || MARKER=""; MARKER_CLASS=""
MARKER_ID=$(printf '%s' "$MARKER" | jq -r '.id // empty' 2>/dev/null) || MARKER_ID=""
. "$SEL"
printf 'PICKED=%s\n' "$MARKER_ID"
DRV
ORDER_ALL='[{"id":"ga-p0","gate_order_class":"P0/bug"},{"id":"ga-p1","gate_order_class":"P1/bug"},{"id":"ga-p2","gate_order_class":"P2/task"}]'
ORDER_P12='[{"id":"ga-p1","gate_order_class":"P1/bug"},{"id":"ga-p2","gate_order_class":"P2/task"}]'
n=0; L=""; CITY=""; RC2=""; NLOG=""; OUT=""; RC=0; ORDER="$ORDER_ALL"
fresh() { n=$((n+1)); CITY="$T/c$n/city"; L="$CITY/.gc/runtime/gate-claim-latch"; RC2="$CITY/.gc/runtime/gate-claim-latch-rc2"; NLOG="$T/c$n/notify.log"; mkdir -p "$L"; : > "$NLOG"; ORDER="$ORDER_ALL"; }
# sweep <varredura nº> → OUT (stdout+stderr da varredura) e RC; ENVX=… sweep N injeta shell antes do bloco
sweep() { OUT=$(CWD="$T/cwd" CITY="$CITY" L="$L" ORDER="$ORDER" NLOG="$NLOG" SWEEP="$1" FNS="$FNS" SEL="$SEL" ENVX="${ENVX:-}" "${BASH:-bash}" "$T/sweep.sh" 2>&1); RC=$?; }
sweeps() { local i; for i in "$@"; do sweep "$i"; done; }
picked() { printf '%s\n' "$OUT" | sed -n 's/^PICKED=//p' | head -n 1; }
# quantas varreduras DIFERENTES avisaram (notify ou gc): «avisa uma vez» = 1, e conta a varredura, não a chamada
paged_sweeps() { sed -n 's/^SWEEP=\([0-9]*\) .*/\1/p' "$NLOG" | sort -u | wc -l | tr -d ' '; }
listing() { local e; [ -d "$1" ] || return 0; if e=$(ls -A "$1" 2>/dev/null); then printf '%s' "$e" | tr '\n' ' ' | sed 's/ *$//'; else printf 'LS-FAILED'; fi; }
age() { python3 -I -c 'import os, sys, time; t = time.time() - float(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$1" "$2"; }   # a pasta com a idade que o caso quer; idade negativa = no futuro
stamp_at() { mkdir -p "$RC2"; echo $(( $(date +%s) + $1 )) > "$RC2/@paged-at"; }   # o selo de «último aviso» deslocado de N segundos (negativo = no passado)
# take <pasta dos trincos> <prelúdio, termina em ;> → OUT e TAKE_RC (o rc que gate_claim_latch_take devolveu; vazio = o processo morreu antes de dizer)
TAKE_RC=""
take() {
  OUT=$(cd "$T/cwd" && "${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; warn() { echo \"WARN: \$*\"; }; GATE_CLAIM_LATCH_DIR='$1'; $2 . '$FNS'; if gate_claim_latch_take ga-x; then echo rc=0; else echo rc=\$?; fi" 2>&1) || true
  TAKE_RC=$(printf '%s\n' "$OUT" | sed -n 's/^rc=\([0-9]*\)$/\1/p' | tail -n 1)
}
# me <prelúdio> → OUT com ME=<nome do arquivo-dono deste processo> e owner-name=ok|NAO (o leitor da retomada o aceita?)
me() { OUT=$(cd "$T/cwd" && "${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$L'; $1 . '$FNS'; echo \"ME=\$GATE_CLAIM_LATCH_ME\"; if gate_claim_latch_owner_name \"\$GATE_CLAIM_LATCH_ME\"; then echo owner-name=ok; else echo owner-name=NAO; fi" 2>&1) || true; }
REALOWN="own.4242.1700000000.123"   # o formato que gate_claim_latch_take grava: own.<pid>.<época>.<sorteio>
poisoned() { fresh; : > "$L/ga-p0"; }   # um arquivo no lugar da pasta do marker: o take dá rc 2 (nunca «tomou»)

if g R; then echo "== R: o aviso de quem chega ao limite dentro da janela de outro =="
fresh; : > "$L/ga-p0"; : > "$L/ga-p1"
sweeps 1 2 3 4 5 6; before=$(paged_sweeps); stamp_at -25200; sweep 7; lastn=$(tail -n 1 "$NLOG"); after7=$(paged_sweeps)
chk R1 "passada a janela de 6 h o lembrete sai e lista TODOS os markers pulados (ga-p0 e ga-p1), não só o 1º" "$([ "$before" = 1 ] && [ "$after7" = 2 ] && has "$lastn" ga-p0 && has "$lastn" ga-p1; echo $?)" "varreduras que avisaram antes=$before depois=$after7 (esperado 1 e 2) último aviso=[$(flat "$lastn" 150)]"
sweeps 8 9 10
chk R2 "e não repete: depois do lembrete a janela recomeça (nenhuma das 3 varreduras seguintes avisa, nem fala «já avisei» à toa no log)" "$([ "$(paged_sweeps)" = "$after7" ] && ! has "$OUT" 'já avisei há'; echo $?)" "varreduras que avisaram: $after7 → $(paged_sweeps) 10ª=[$(flat "$OUT" 100)]"
poisoned; mkdir -p "$RC2/@paged-at"   # um diretório no lugar do selo: não se lê nem se grava
sweeps 1 2 3 4 5 6 7 8 9 10
chk R3 "selo que não se lê nem se grava: o aviso de quem chega ao limite sai (1), e o lembrete NÃO vira um aviso por varredura" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1)"
poisoned; stamp_at 86400; sweeps 1 2 3
chk R4 "selo 1 dia NO FUTURO (relógio atrasado depois de um aviso): o marker que chega ao limite agora é avisado" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1; 0 = o selo do futuro calou o aviso até o relógio alcançá-lo)"
poisoned; ENVX='RDT=$(type -P date); date() { case "${FUNCNAME[1]:-}" in gate_claim_latch_page) return 0 ;; esac; "$RDT" "$@" || return $?; }' sweeps 1 2 3 4 5 6 7 8 9 10
chk R5 "relógio ilegível só no aviso (date sem número ali): o aviso de quem chega ao limite sai (1) e o lembrete NÃO repete a cada varredura" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1)"
bads=""; for sv in abc 99999999999999999999 -5; do poisoned; mkdir -p "$RC2"; echo "$sv" > "$RC2/@paged-at"; sweeps 1 2 3; [ "$(paged_sweeps)" = 1 ] || bads="$bads $sv(avisos=$(paged_sweeps))"; done
chk R6 "selo que não é uma época legível (texto, 20 dígitos, negativo) não engole o aviso de quem chega ao limite" "$([ -z "$bads" ]; echo $?)" "sem o aviso esperado com o selo:$bads"

fi
if g T; then echo "== T: zero à esquerda num número só-dígitos que entra em \$(( )) =="
# tk <TTL> <idade da pasta em s, negativa = no futuro> → take de ga-x com um arquivo-dono de formato real dentro. O relógio do processo é CONGELADO (date +%s fixo) e a pasta leva segundos inteiros: a idade
# exata não depende de o segundo virar no meio do caso (o octal e o decimal só se separam por 1 s: TTL 010 contra 8)
tk() {
  local fz; fz=$(date +%s); fresh; mkdir -p "$L/ga-x"; : > "$L/ga-x/$REALOWN"
  python3 -I -c 'import os, sys; t = int(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$L/ga-x" $((fz - $2))
  take "$L" "GATE_CLAIM_LATCH_TTL='$1'; RDT=\$(type -P date); date() { case \"\${1:-}\" in +%s) echo $fz ;; *) \"\$RDT\" \"\$@\" || return \$? ;; esac; };"
}
bads=""; for v in 08 09 0180 000000008; do tk "$v" 1000; [ "$TAKE_RC" = 0 ] || bads="$bads $v(rc=${TAKE_RC:-morreu})"; done
chk T1 "TTL com zero à esquerda (08, 09, 0180, 000000008) vale decimal: o trinco velho de dono morto é retomado (rc 0) e a varredura não morre" "$([ -z "$bads" ]; echo $?)" "falharam:$bads"
tk 010 -9
chk T2 "TTL 010 vale 10 também no guarda de data no futuro: trinco 9 s à frente (dentro de 10 s) segue «vivo», rc 1, sem WARN" "$([ "$TAKE_RC" = 1 ] && ! has "$OUT" WARN; echo $?)" "rc=${TAKE_RC:-?} (esperado 1; 2 = o guarda usou 8) saída=[$(flat "$OUT" 120)]"
bads=""; for vr in 007:2 0100:1 8:2 180:1; do tk "${vr%:*}" -9; [ "$TAKE_RC" = "${vr#*:}" ] || bads="$bads ${vr%:*}(rc=${TAKE_RC:-morreu} esperado ${vr#*:})"; done
chk T3 "as grafias que já eram decimais seguem iguais com o trinco 9 s à frente: 007 e 8 → rc 2 (7 e 8 s), 0100 e 180 → rc 1" "$([ -z "$bads" ]; echo $?)" "falharam:$bads"
poisoned; mkdir -p "$RC2"; echo 010 > "$RC2/ga-p0"; ENVX='GATE_CLAIM_LATCH_RC2_SKIP_AFTER=20' sweep 1
chk T4 "placar «010» (decimal 10) com o limite em 20: a varredura o leva a 11" "$([ "$(cat "$RC2/ga-p0" 2>/dev/null)" = 11 ]; echo $?)" "placar depois=[$(cat "$RC2/ga-p0" 2>/dev/null)] (esperado 11; 9 = leu octal, calado)"
poisoned; mkdir -p "$RC2"; echo 08 > "$RC2/ga-p0"; ENVX='GATE_CLAIM_LATCH_RC2_SKIP_AFTER=20' sweep 1
chk T5 "placar «08» com o limite em 20: a varredura o leva a 9 (não fica preso em inerte)" "$([ "$(cat "$RC2/ga-p0" 2>/dev/null)" = 9 ]; echo $?)" "placar depois=[$(cat "$RC2/ga-p0" 2>/dev/null)] (esperado 9)"
poisoned; mkdir -p "$RC2"; echo abc > "$RC2/ga-p0"; ENVX='GATE_CLAIM_LATCH_RC2_SKIP_AFTER=20' sweep 1
chk T8 "placar com lixo («abc») recomeça de 0: a varredura grava 1 (o filtro de dígitos vale ANTES do 10#)" "$([ "$(cat "$RC2/ga-p0" 2>/dev/null)" = 1 ]; echo $?)" "placar depois=[$(cat "$RC2/ga-p0" 2>/dev/null)] (esperado 1)"
poisoned; mkdir -p "$RC2"; echo 0000000008 > "$RC2/@paged-at"; sweeps 1 2 3
chk T6 "selo «0000000008» (10 dígitos, decimal 8 = muito antigo) não engole o aviso de quem chega ao limite" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1) saída da 3ª=[$(flat "$OUT" 130)]"
poisoned; ENVX='GATE_CLAIM_LATCH_RC2_PAGE_EVERY=0' sweeps 1 2 3 4 5 6 7 8 9 10 11 12
chk T7 "PAGE_EVERY=0 não vale (cai no padrão de 6 h): com o lembrete ele ligaria um aviso por varredura" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1)"

fi
if g O; then echo "== O: o nome do arquivo-dono nasce válido =="
cat > "$T/shim-date-empty.sh" <<'SHIM'
RDT=$(type -P date); date() { if [ ! -e "$DATEFLAG" ]; then : > "$DATEFLAG"; return 0; fi; "$RDT" "$@" || return $?; }
SHIM
cat > "$T/shim-date-junk.sh" <<'SHIM'
RDT=$(type -P date); date() { if [ ! -e "$DATEFLAG" ]; then : > "$DATEFLAG"; echo '%s'; return 0; fi; "$RDT" "$@" || return $?; }
SHIM
bads=""; for s in empty junk; do fresh; me "DATEFLAG='$T/dflag.$n'; . '$T/shim-date-$s.sh';"; has "$OUT" owner-name=ok || bads="$bads $s($(flat "$OUT" 60))"; done
chk O1 "date sem número (vazio, ou «%s») só no carregamento: o nome do arquivo-dono é aceito por quem retoma (gate_claim_latch_owner_name)" "$([ -z "$bads" ]; echo $?)" "recusado:$bads"
fresh; take "$L" "DATEFLAG='$T/dflag.$n'; . '$T/shim-date-empty.sh';"; r1="$TAKE_RC"; age "$L/ga-x" 1000; take "$L" ':;'
chk O3 "o processo que morre segurando o trinco com date vazio: depois do TTL a retomada apaga o arquivo dele (rc 0, sem WARN, sobra só o do novo)" "$([ "$r1" = 0 ] && [ "$TAKE_RC" = 0 ] && ! has "$OUT" WARN && [ "$(listing "$L/ga-x" | wc -w | tr -d ' ')" = 1 ]; echo $?)" "1º rc=${r1:-?} 2º rc=${TAKE_RC:-?} (esperado 0 e 0; 1 + WARN = o arquivo-dono dele não se apaga) pasta=[$(listing "$L/ga-x")]"
fresh; me ''
nm=$(printf '%s\n' "$OUT" | sed -n 's/^ME=//p' | head -n 1); ep="${nm#own.*.}"; ep="${ep%%.*}"
case "$ep" in [1-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]*) e=0 ;; *) e=1 ;; esac
chk O4 "com date normal o nome leva a época REAL (9+ dígitos, não zero): o conserto não troca todo nome pelo de reserva" "$(has "$OUT" owner-name=ok && [ "$e" = 0 ]; echo $?)" "nome=[$nm] época=[$ep]"

fi
if g S; then echo "== S: trinco velho que guarda arquivo estranho =="
stuck() { fresh; mkdir -p "$L/ga-p0"; : > "$L/ga-p0/own.estranho"; age "$L/ga-p0" 1000; }
stuck; sweep 1; p1=$(picked); sweeps 2 3 4 5 6 7 8 9 10; lastn=$(tail -n 1 "$NLOG")
chk S1 "depois de 3 varreduras seguidas com o trinco velho que não sai, a cidade é avisada e o aviso nomeia ga-p0" "$([ "$(paged_sweeps)" -ge 1 ] && has "$lastn" ga-p0; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1) último=[$(flat "$lastn" 120)] placar=[$(cat "$RC2/ga-p0" 2>/dev/null)]"
chk S2 "e avisa UMA vez (uma varredura), não uma por varredura" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1)"
chk S3 "controle: o marker preso segue pulado (a 1ª varredura reserva ga-p1) e o arquivo estranho segue lá, intocado" "$([ "$p1" = ga-p1 ] && [ "$(listing "$L/ga-p0")" = own.estranho ]; echo $?)" "1ª pegou=[$p1] pasta=[$(listing "$L/ga-p0")]"
fresh; mkdir -p "$L/ga-p0"; : > "$L/ga-p0/$REALOWN"; age "$L/ga-p0" 5; sweeps 1 2 3 4 5 6 7 8 9 10
chk S4 "controle: o trinco VIVO de outra admissão (arquivo-dono recente, rc 1 sem WARN) nunca conta: sem aviso e sem placar" "$([ "$(paged_sweeps)" = 0 ] && [ ! -e "$RC2/ga-p0" ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) placar=[$(cat "$RC2/ga-p0" 2>/dev/null)] (esperado 0 e nenhum)"
stuck; sweeps 1 2 3; rm -f "$L/ga-p0/own.estranho"; age "$L/ga-p0" 1000; sweep 4
chk S5 "controle: sem o arquivo estranho a pasta volta a ler (ga-p0 é reservado) e o placar dele zera" "$([ "$(picked)" = ga-p0 ] && [ ! -e "$RC2/ga-p0" ]; echo $?)" "pegou=[$(picked)] placar=[$(cat "$RC2/ga-p0" 2>/dev/null)] (esperado ga-p0 e nenhum)"
fresh; mkdir -p "$L/ga-p0" "$L/ga-p1"; : > "$L/ga-p0/own.estranho"; age "$L/ga-p0" 1000; : > "$L/ga-p1/$REALOWN"; age "$L/ga-p1" 5; sweeps 1 2 3 4 5 6 7 8 9 10
chk S6 "controle: o preso (ga-p0) e uma admissão VIVA (ga-p1) na mesma ordem: a viva não é contada nem nomeada (o rc 1 dela não herda o «preso» do take anterior)" "$([ ! -e "$RC2/ga-p1" ] && ! has "$(cat "$NLOG")" ga-p1; echo $?)" "placar de ga-p1=[$(cat "$RC2/ga-p1" 2>/dev/null)] avisos=[$(flat "$(cat "$NLOG")" 120)]"
stuck; sweeps 1 2; rm -f "$L/ga-p0/own.estranho"; : > "$L/ga-p0/$REALOWN"; age "$L/ga-p0" 5; sweep 3
chk S7 "controle: o preso vira «admissão viva» (o estranho sai, entra um arquivo-dono recente: rc 1 sem estranho): o placar dele zera" "$([ ! -e "$RC2/ga-p0" ]; echo $?)" "placar de ga-p0=[$(cat "$RC2/ga-p0" 2>/dev/null)] (esperado nenhum)"
stuck; mkdir -p "$RC2/@paged-at"; sweeps 1 2 3 4 5 6
chk S8 "trinco velho que não sai + selo que não se grava: o aviso de quem chega ao limite sai mesmo assim (1), e o lembrete não repete a cada varredura" "$([ "$(paged_sweeps)" = 1 ]; echo $?)" "varreduras que avisaram=$(paged_sweeps) (esperado 1)"

fi
if g G; then echo "== G: o placar de um marker que saiu da fila =="
fresh; mkdir -p "$RC2"; echo 3 > "$RC2/ga-p0"; echo 2 > "$RC2/ga-p"; ORDER="$ORDER_P12"; sweep 1; gone=$([ ! -e "$RC2/ga-p0" ] && [ ! -e "$RC2/ga-p" ] && echo sim || echo não)
chk G1 "o placar de ga-p0 (que saiu da fila) e o de «ga-p» (só um pedaço do nome de ga-p1, que segue na ordem) são apagados na varredura seguinte" "$([ "$gone" = sim ]; echo $?)" "segue lá: $(ls -A "$RC2" 2>/dev/null | tr '\n' ' ')"
: > "$L/ga-p0"; ORDER="$ORDER_ALL"; sweep 2
chk G2 "ga-p0 volta com a pasta ilegível: o rc 2 é inerte de novo (NÃO reservo nada), não «pulei» de uma vez" "$(has "$OUT" 'NÃO reservo nada' && ! has "$OUT" 'pulei marker(s) cuja pasta de trinco não se lê'; echo $?)" "saída=[$(flat "$OUT" 140)]"
fresh; mkdir -p "$RC2"; echo 2 > "$RC2/ga-p2"; : > "$RC2/@paged-at"; : > "$RC2/@tmp.ga-p9.123"; sweep 1
chk G3 "controle: o placar de quem segue na ordem (ga-p2, atrás de um marker reservado), o selo e o temporário («@…») ficam" "$([ "$(picked)" = ga-p0 ] && [ -e "$RC2/ga-p2" ] && [ -e "$RC2/@paged-at" ] && [ -e "$RC2/@tmp.ga-p9.123" ]; echo $?)" "pegou=[$(picked)] resta: $(ls -A "$RC2" 2>/dev/null | tr '\n' ' ')"
bads=""; for o in 'isto-nao-e-json' '[{"x":1}]'; do fresh; mkdir -p "$RC2"; echo 3 > "$RC2/ga-p0"; ORDER="$o"; sweep 1; [ -e "$RC2/ga-p0" ] || bads="$bads [$o]"; done
chk G4 "controle: ordem que não se lê, ou sem nenhum id, não apaga placar nenhum (nunca «a fila está vazia, apague tudo»)" "$([ -z "$bads" ]; echo $?)" "apagou o placar com a ordem:$bads"
fresh; mkdir -p "$RC2"; echo 3 > "$RC2/ga-p0"; ORDER='[{"id":"ga-p1","gate_order_class":"P1/bug"},5]'; sweep 1
chk G5 "controle: ordem com um elemento que não é objeto: o 1º marker é reservado como sempre e o placar fica (um prune que falha não derruba a varredura nem apaga)" "$([ "$(picked)" = ga-p1 ] && [ -e "$RC2/ga-p0" ]; echo $?)" "pegou=[$(picked)] rc=$RC placar=[$(cat "$RC2/ga-p0" 2>/dev/null)] saída=[$(flat "$OUT" 100)]"

fi
if g N; then echo "== N: notify que falha =="
poisoned; ENVX='NOTIFYRC=1' sweeps 1 2 3
chk N1 "notify que devolve erro não fica calado: o log da varredura diz que o aviso não saiu e nomeia o marker" "$(has "$OUT" 'notify falhou' && has "$OUT" ga-p0; echo $?)" "saída da 3ª=[$(flat "$OUT" 150)]"

fi
echo "RESULTADO falhas=$fail de $((pass+fail)):$red"
[ "$fail" = 0 ]
