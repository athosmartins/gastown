#!/bin/bash
# gate-wvfj70r-latch-order-and-owner.selftest.sh — ga-wvfj70r: o dono do trinco de reserva e a marca da instância declarada do quality-gate-dispatcher.sh.
#
# Contents
#   O que prova · Como · Mutantes · O que NÃO prova
#
# O QUE PROVA (os blocos REAIS do dispatcher, extraídos pelos sentinelas SELFTEST-EXTRACT, cada caso num processo bash próprio sob set -euo pipefail)
#   1. dono do trinco: a tomada grava UM arquivo-dono; a soltura de OUTRO processo não leva o trinco; o dono solta o dele; a retomada do trinco velho leva o arquivo do dono morto e só os que ela
#      já via ANTES de medir a idade (o de outra retomada que apareceu depois não entra); a tomada que vê o arquivo de outra na pasta recua; o que não é arquivo-dono nunca é apagado; arquivo-dono
#      que não se grava = rc 2 e nada de pé; soltar com id que sai da pasta não toca fora dela.
#   2. marca da instância declarada: o -2 só passa com a marca fresca (sem marca, velha, de idade ilegível = recusa, com o motivo dito; o TTL padrão e o do ambiente valem; um TTL que não é número cai no
#      padrão); gravar cria a pasta que falta e a falha é dita (WARN); retirar uma marca que não existe não toca em nada; o bloco de ligação: -2 (2-9) exige a marca, o job de base (papel admit ou
#      combined) grava ao declarar e retira ao não declarar, e o finalizador e a passada só de Phase C NÃO mexem nela (um finalizador sem GATE_ADMIT_INSTANCE não pode desfazer a declaração do job 1).
#   3. a corrida de verdade: o trinco velho de um dono morto e 2 admissões o retomando ao mesmo tempo, 80 rodadas, nunca 2 vencedores (zero é recuar, e é permitido).
#   A reprodução travada gate-wvfj70r-latch-order-and-owner-repro roda aqui: a parte P (o dono, menos de 1 s) com CADA dispatcher, a parte A (o dispatcher real em cidade de rascunho, ~20 s) só com o de verdade.
# MUTANTES: cada guarda trocada por uma versão quebrada tem de reprovar ao menos um caso.
# O QUE NÃO PROVA: o launchd e o bash da Apple (o selftest roda no GNU bash 5 e, quando há, no 3.2.57); a ORDEM em que o dispatcher chama o bloco (antes do banner) é do repro A; a corrida com MAIS de 2
#   admissões e as duas instâncias reais varrendo a mesma fila foram medidas à mão, não estão aqui.
set -u
# ga-9r7febl: o despachante ganhou esperas de verdade nas leituras que falham: a contagem global de sessões ilegível (GATE_VARIABLE_COUNT_WAIT_SECS, até 90 s por varredura) e a releitura do marker no claim
# (GATE_CLAIM_READ_RETRY_SLEEP, 2 x 8 s por claim cujo `bd show` falha; medido no gate-kzulj9w5-split). Numa cidade de rascunho, como a que este teste monta, não há cache da lista de sessões: o tmux responde, mas o shim do
# cache dá `unknown — no cache within the ceiling` a toda leitura da contagem (medido nas 8 suítes que levam esta linha), e a varredura dormiria os 90 s. A espera não é o objeto daqui: 0 = o fail-closed imediato de antes
# na contagem, e as releituras do claim continuam, sem o sono (quem testa a espera são gate-9r7febl-transient-reads*.selftest.sh).
export GATE_VARIABLE_COUNT_WAIT_SECS=0 GATE_CLAIM_READ_RETRY_SLEEP=0
unset GATE_ADMIT_INSTANCE GATE_ROLE GATE_ADMIT_DECLARED_FILE GATE_ADMIT_DECLARED_TTL GATE_CLAIM_LATCH_DIR GATE_CLAIM_LATCH_TTL GATE_PHASE_C_ONLY GATE_ADMIT_INSTANCE_EFF GATE_ROLE_EFF
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/wvfj70r-bench.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }
# o stat do nó Linux é o GNU: emula só o formato do macOS que o dispatcher usa (stat -f %m), e só onde o stat da máquina não o entende
mkdir -p "$T/bin"
case "$(stat -f %m / 2>/dev/null || true)" in ''|*[!0-9]*) printf '#!/bin/sh\nif [ "$1" = "-f" ] && [ "$2" = "%%m" ]; then shift 2; exec /usr/bin/stat -c %%Y "$@"; fi\nexec /usr/bin/stat "$@"\n' > "$T/bin/stat"; chmod +x "$T/bin/stat" ;; esac
export PATH="$T/bin:$PATH"
# shims de um passo só, para forçar um cruzamento que numa corrida real depende de sorte: ls (uma rival aparece na pasta antes da conferência) e stat (outra retomada põe o arquivo dela e a pasta volta a parecer velha)
mkdir -p "$T/lsbin" "$T/statbin"
printf '#!/bin/sh\n[ "$1" = "-A" ] && : > "$2/own.7005.1700000005.15"\nexec /bin/ls "$@"\n' > "$T/lsbin/ls"
printf '#!/bin/sh\nfor a; do :; done\nif [ -d "$a" ] && [ ! -e "$a/own.7005.1700000005.15" ]; then : > "$a/own.7005.1700000005.15"; touch -t 202001010000 "$a"; fi\nif /usr/bin/stat -c %%Y / >/dev/null 2>&1; then exec /usr/bin/stat -c %%Y "$a"; else exec /usr/bin/stat -f %%m "$a"; fi\n' > "$T/statbin/stat"
chmod +x "$T/lsbin/ls" "$T/statbin/stat"

run_suite() {  # run_suite <dispatcher> → imprime ok/FAIL (sem QUIET) e devolve o nº de falhas na última linha
  local D="$1" f=0 p=0
  local FNS="$T/fns.sh" DFN="$T/dfn.sh" DGT="$T/dgt.sh" LPA="$T/lpa.sh"
  extract claim-latch-fns "$D" > "$FNS"; extract admit-declared-fns "$D" > "$DFN"; extract admit-declared-gate "$D" > "$DGT"
  sed -n '/^_gate_lock_path_age() {$/,/^}$/p' "$D" > "$LPA"
  chk() { if [ "$1" = 0 ]; then p=$((p+1)); [ -n "${QUIET:-}" ] || echo "ok   $2"; else f=$((f+1)); [ -n "${QUIET:-}" ] || echo "FAIL $2"; fi; }
  [ -s "$FNS" ] && [ -s "$DFN" ] && [ -s "$DGT" ] && [ -s "$LPA" ]; chk $? "os blocos claim-latch-fns, admit-declared-fns, admit-declared-gate e _gate_lock_path_age existem no dispatcher"
  local o rc n=0 ls1
  # uma admissão = um processo: o trinco, sob set -euo pipefail como o dispatcher (o rc que importa vai no eco, não na morte do processo)
  own() { "${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; warn() { echo \"WARN: \$*\"; }; GATE_CLAIM_LATCH_DIR='$1'; . '$FNS'; $2" 2>&1; }

  # 6. o trinco tem DONO
  local O="$T/own-$RANDOM" X R U OUT W
  own "$O" 'gate_claim_latch_take ga-o1' >/dev/null
  ls1=$(ls -A "$O/ga-o1" 2>/dev/null)
  chk $([ "$(printf '%s' "$ls1" | wc -l | tr -d ' ')" = 0 ] && printf '%s' "$ls1" | grep -Eq '^own\.[0-9]+\.[0-9]+\.[0-9]+$'; echo $?) "a tomada grava UM arquivo-dono (own.pid.época.sorteio) na pasta do trinco (got: $ls1)"
  own "$O" 'gate_claim_latch_drop ga-o1' >/dev/null
  chk $([ "$(ls -A "$O/ga-o1" 2>/dev/null)" = "$ls1" ]; echo $?) "a soltura de OUTRO processo (que nunca tomou) não leva o trinco nem o arquivo de quem o tem"
  own "$O" 'gate_claim_latch_take ga-o3; gate_claim_latch_drop ga-o3' >/dev/null
  chk $([ ! -e "$O/ga-o3" ]; echo $?) "o dono solta o próprio trinco (arquivo e pasta)"
  touch -t 202001010000 "$O/ga-o1"; own "$O" 'gate_claim_latch_take ga-o1' >/dev/null; rc=$?
  chk $([ "$rc" = 0 ] && [ "$(ls -A "$O/ga-o1" | wc -l | tr -d ' ')" = 1 ] && [ "$(ls -A "$O/ga-o1")" != "$ls1" ]; echo $?) "retomar o trinco velho tira o arquivo do dono morto: sobra um só, o novo (rc=$rc)"
  X="$T/cross-$RANDOM"
  o=$(PATH="$T/lsbin:$PATH" own "$X" 'gate_claim_latch_take ga-o5 || echo "rc=$?"')
  chk $(has "$o" "rc=1" && [ "$(ls -A "$X/ga-o5" 2>/dev/null)" = "own.7005.1700000005.15" ]; echo $?) "duas tomadas cruzadas na mesma pasta: a que vê o rival recua (rc 1), o arquivo do rival fica e o dela some (got: $o | $(ls -A "$X/ga-o5" 2>&1 | tr '\n' ' '))"
  R="$T/reclaim-$RANDOM"; own "$R" 'gate_claim_latch_take ga-o8' >/dev/null; touch -t 202001010000 "$R/ga-o8"
  o=$(PATH="$T/statbin:$PATH" own "$R" 'gate_claim_latch_take ga-o8 || echo "rc=$?"')
  chk $(has "$o" "rc=1" && [ "$(ls -A "$R/ga-o8" 2>/dev/null)" = "own.7005.1700000005.15" ]; echo $?) "a retomada tira só o que já via ANTES de medir a idade: o arquivo de outra retomada que apareceu depois fica, e ela recua (rc 1) (got: $o | $(ls -A "$R/ga-o8" 2>&1 | tr '\n' ' '))"
  W="$T/junk-$RANDOM"; own "$W" 'gate_claim_latch_take ga-o9' >/dev/null; : > "$W/ga-o9/nao-e-dono"; touch -t 202001010000 "$W/ga-o9"
  o=$(own "$W" 'gate_claim_latch_take ga-o9 || echo "rc=$?"')
  chk $(has "$o" "rc=1" && [ -e "$W/ga-o9/nao-e-dono" ]; echo $?) "o que não é arquivo-dono nunca é apagado: o trinco velho com um arquivo estranho não é retomado (rc 1) (got: $o)"
  if [ "$(id -u)" != 0 ]; then
    U="$T/umask-$RANDOM"; mkdir -p "$U"
    o=$(own "$U" 'umask 0222; gate_claim_latch_take ga-o6 || echo "rc=$?"')
    chk $(has "$o" "rc=2" && [ ! -e "$U/ga-o6" ]; echo $?) "o arquivo-dono que não se grava: rc 2 e a pasta que esta tomada criou é desfeita (got: $o)"
  fi
  OUT="$T/fora-$RANDOM"; mkdir -p "$OUT"
  own "$O" "gate_claim_latch_drop ../$(basename "$OUT")" >/dev/null
  chk $([ -d "$OUT" ]; echo $?) "a soltura com um id que sai da pasta dos trincos não toca o que está fora dela"

  # 7. a marca da instância declarada
  local M="$T/mk-$RANDOM/.gc/runtime/gate-admit-declared" NF="$T/naoepasta-$RANDOM" RO="$T/ro-$RANDOM" M3 MG
  dec() { "${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; warn() { echo \"WARN: \$*\"; }; GATE_ADMIT_DECLARED_FILE='$1'; ${3:-:}; . '$LPA'; . '$DFN'; $2" 2>&1; }
  o=$(dec "$M" 'gate_admit_declared_ok || echo "rc=$?"')
  chk $(has "$o" "rc=1" && has "$o" "não declarou"; echo $?) "sem marca: o -2 recusa e diz que o job 1 não declarou (got: $o)"
  o=$(dec "$M" 'GATE_ADMIT_INSTANCE=1; gate_admit_declared_write && gate_admit_declared_ok && echo "FRESCA=$(cat "$GATE_ADMIT_DECLARED_FILE")"')
  chk $(has "$o" "FRESCA=1"; echo $?) "gravar cria a pasta que falta e a marca fresca passa (got: $o)"
  touch -t 202001010000 "$M"; o=$(dec "$M" 'gate_admit_declared_ok || echo "rc=$?"')
  chk $(has "$o" "rc=1" && has "$o" "mais que o TTL"; echo $?) "marca mais velha que o TTL: recusa e diz a idade (got: $o)"
  touch -t 203501010000 "$M"; o=$(dec "$M" 'gate_admit_declared_ok || echo "rc=$?"')
  chk $(has "$o" "rc=1" && has "$o" "não se lê"; echo $?) "marca com data no futuro (idade negativa): recusa, nunca lida como fresca (got: $o)"
  agemark() { python3 -I -c 'import os, sys, time; t = time.time() - float(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$1" "$2"; }   # a marca com a idade que o caso quer (touch -t só sabe datas absolutas)
  agemark "$M" 600
  o=$(dec "$M" 'gate_admit_declared_ok && echo OK')
  chk $(has "$o" "OK"; echo $?) "com o TTL padrão (1800 s) a marca de 600 s é fresca (got: $o)"
  o=$(dec "$M" 'gate_admit_declared_ok && echo OK' 'GATE_ADMIT_DECLARED_TTL=abc')
  chk $(has "$o" "OK"; echo $?) "TTL que não é número cai no padrão (1800 s) em vez de recusar tudo: a marca de 600 s é fresca (got: $o)"
  o=$(dec "$M" 'gate_admit_declared_ok || echo "rc=$?"' 'GATE_ADMIT_DECLARED_TTL=300')
  chk $(has "$o" "rc=1"; echo $?) "o TTL do ambiente vale: a marca de 600 s com TTL 300 é velha (got: $o)"
  o=$(dec "$M" 'gate_admit_declared_ok && echo OK' 'GATE_ADMIT_DECLARED_TTL=900')
  chk $(has "$o" "OK"; echo $?) "o TTL do ambiente vale: a marca de 600 s com TTL 900 é fresca (got: $o)"
  : > "$NF"; o=$(dec "$NF/mark" 'GATE_ADMIT_INSTANCE=1; gate_admit_declared_write || echo "rc=$?"')
  chk $(has "$o" "WARN" && has "$o" "rc=1"; echo $?) "gravar numa pasta que não se cria: WARN e rc 1, nunca calado (got: $o)"
  M3="$T/nodir-$RANDOM/x/mark"; o=$(dec "$M3" 'gate_admit_declared_retract && echo OK')
  chk $(has "$o" "OK" && [ ! -e "$(dirname "$M3")" ]; echo $?) "retirar uma marca que não existe não toca em nada (nem cria a pasta): é o que o modo único faz a cada varredura (got: $o)"
  o=$(dec "$M" 'gate_admit_declared_retract && echo OK')
  chk $(has "$o" "OK" && [ ! -e "$M" ]; echo $?) "retirar apaga a marca"
  if [ "$(id -u)" != 0 ]; then
    mkdir -p "$RO"; : > "$RO/mark"; chmod a-w "$RO"
    o=$(dec "$RO/mark" 'gate_admit_declared_retract || echo "rc=$?"'); chmod u+w "$RO"
    chk $(has "$o" "WARN" && has "$o" "rc=1" && [ -e "$RO/mark" ]; echo $?) "a marca que não se consegue retirar: WARN e rc 1, e ela continua lá (got: $o)"
  fi
  # o bloco de ligação (gt <marca> <variáveis> → o + rc); CONTINUED = a varredura seguiu depois do bloco
  gt() { "${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; warn() { echo \"WARN: \$*\"; }; GATE_ADMIT_DECLARED_FILE='$1'; $2; . '$LPA'; . '$DFN'; . '$DGT'; echo CONTINUED" 2>&1; }
  mk() { n=$((n+1)); MG="$T/g$n/.gc/runtime/gate-admit-declared"; if [ "${1:-}" = fresh ]; then mkdir -p "$T/g$n/.gc/runtime"; echo 1 > "$MG"; fi; if [ "${1:-}" = stale ]; then mkdir -p "$T/g$n/.gc/runtime"; echo 1 > "$MG"; touch -t 202001010000 "$MG"; fi; }
  mk fresh; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=2; GATE_ADMIT_INSTANCE=2'); rc=$?
  chk $([ "$rc" = 0 ] && has "$o" CONTINUED; echo $?) "-2 com a marca fresca: a varredura segue (got: $o)"
  mk; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=2; GATE_ADMIT_INSTANCE=2'); rc=$?
  chk $([ "$rc" = 0 ] && ! has "$o" CONTINUED && has "$o" "WARN" && has "$o" "GATE_ADMIT_INSTANCE=1"; echo $?) "-2 sem marca: WARN que manda declarar GATE_ADMIT_INSTANCE=1, sai 0 e não segue (got: $o)"
  mk stale; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=2; GATE_ADMIT_INSTANCE=2'); rc=$?
  chk $([ "$rc" = 0 ] && ! has "$o" CONTINUED && has "$o" "WARN"; echo $?) "-2 com a marca velha: recusa (got: $o)"
  mk; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=3; GATE_ADMIT_INSTANCE=3'); rc=$?
  chk $([ "$rc" = 0 ] && ! has "$o" CONTINUED && has "$o" "WARN"; echo $?) "a instância 3 também exige a marca (todo 2-9, não só o 2) (got: $o)"
  mk; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=1')
  chk $(has "$o" CONTINUED && [ "$(cat "$MG" 2>/dev/null)" = 1 ]; echo $?) "o job de base (admit) que declarou grava a marca e segue, sem exigir a dele (got: $o)"
  mk; o=$(gt "$MG" 'GATE_ROLE_EFF=combined; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=1')
  chk $(has "$o" CONTINUED && [ -f "$MG" ]; echo $?) "o job de base no papel combined também grava a marca"
  mk fresh; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=')
  chk $(has "$o" CONTINUED && [ ! -e "$MG" ]; echo $?) "o job de base sem declaração retira a marca (a declaração desfeita deixa de valer na 1ª varredura dele)"
  mk; o=$(gt "$MG" 'GATE_ROLE_EFF=finalize; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=1')
  chk $(has "$o" CONTINUED && [ ! -e "$MG" ]; echo $?) "o finalizador não grava a marca (não admite com o lock de base)"
  mk fresh; o=$(gt "$MG" 'GATE_ROLE_EFF=finalize; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=')
  chk $(has "$o" CONTINUED && [ -f "$MG" ]; echo $?) "o finalizador (sem GATE_ADMIT_INSTANCE) não retira a marca do job 1"
  mk; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=1; GATE_PHASE_C_ONLY=1')
  chk $(has "$o" CONTINUED && [ ! -e "$MG" ]; echo $?) "a passada só de Phase C (lock emprestado) não grava a marca"
  mk fresh; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=; GATE_PHASE_C_ONLY=1')
  chk $(has "$o" CONTINUED && [ -f "$MG" ]; echo $?) "a passada só de Phase C não retira a marca"
  mk; o=$(gt "$MG" 'GATE_ROLE_EFF=admit; GATE_ADMIT_INSTANCE_EFF=; GATE_ADMIT_INSTANCE=')
  chk $(has "$o" CONTINUED && [ ! -e "$(dirname "$MG")" ]; echo $?) "modo único (sem marca e sem declaração): nada é criado, nem a pasta (got: $o)"

  # a reprodução travada: a parte P (o dono) com ESTE dispatcher; falhou/ilegível (não rodou até o resumo) → conta como FALHA, nunca como «zero falhas»
  local rr; rr=$(DISPATCHER="$D" WVFJ70R_ONLY=P "${BASH:-bash}" "$HERE/gate-wvfj70r-latch-order-and-owner-repro.selftest.sh" 2>&1 || true)
  case "$rr" in *"RESULTADO falhas=0 de "*) chk 0 "a reprodução travada (parte P) passa com este dispatcher" ;; *RESULTADO*) chk 1 "a reprodução travada (parte P) reprova: $(printf '%s' "$rr" | grep -E '^(FAIL|RESULTADO)' | tr '\n' '|' | cut -c1-160)" ;; *) chk 1 "a reprodução travada NÃO rodou até o resumo: $(printf '%s' "$rr" | tail -1 | cut -c1-120)" ;; esac
  echo "$f"
}

echo "== ga-wvfj70r: o dono do trinco e a marca da instância declarada =="
n=$(run_suite "$DISP" | tee "$T/main.out" | tail -1); grep -E '^(ok|FAIL)' "$T/main.out"
pass=$((pass + $(grep -c '^ok' "$T/main.out"))); fail=$((fail + $(grep -c '^FAIL' "$T/main.out")))
# a parte A da reprodução (o dispatcher REAL, em cidade de rascunho): uma vez, só com o de verdade
ra=$(WVFJ70R_ONLY=A DISPATCHER="$DISP" "${BASH:-bash}" "$HERE/gate-wvfj70r-latch-order-and-owner-repro.selftest.sh" 2>&1 || true)
case "$ra" in *"RESULTADO falhas=0 de "*) pass=$((pass+1)); echo "ok   a reprodução travada (parte A, o dispatcher real) passa" ;; *) fail=$((fail+1)); echo "FAIL a reprodução travada (parte A) reprova ou não rodou: $(printf '%s' "$ra" | grep -E '^(FAIL|RESULTADO)' | tr '\n' '|' | cut -c1-200)" ;; esac

# a corrida de verdade (uma vez, só com o dispatcher de verdade): o trinco velho de um dono morto e DUAS admissões o retomando ao mesmo tempo, 80 rodadas (metade com a pasta vazia, como o
# dispatcher de antes a deixava; metade com o arquivo-dono do morto). Prova num sentido só: o código de antes (rmdir+mkdir por caminho) deu 2 vencedores em 96 de 300 rodadas (medido em 10/12), então
# 40 rodadas de pasta vazia sem um duplo têm falso-passe de ~0,68^40 (2e-7); o código certo nunca dá 2 (0 de 300 em bash 5.2 e em 3.2.57). Zero vencedores (as duas recuam) é permitido: a próxima rodada tenta.
race() {
  local R="$T/race-$RANDOM" i w dup=0 zero=0 p
  mkdir -p "$R"; extract claim-latch-fns "$DISP" > "$R/fns.sh"
  for i in $(seq 1 80); do
    mkdir -p "$R/L$i/X"; [ $((i % 2)) = 0 ] || : > "$R/L$i/X/own.7004.1700000004.14"
    touch -t 202001010000 "$R/L$i/X"
    for p in 1 2; do ( GC_CITY=/x GATE_CLAIM_LATCH_DIR="$R/L$i" "${BASH:-bash}" -c ". '$R/fns.sh'; gate_claim_latch_take X && echo won" 2>/dev/null ) >> "$R/L$i/won" & done; wait
    w=$(grep -c won "$R/L$i/won" 2>/dev/null || true)
    case "${w:-0}" in 0) zero=$((zero+1)) ;; 1) ;; *) dup=$((dup+1)) ;; esac
  done
  if [ "$dup" = 0 ]; then pass=$((pass+1)); echo "ok   a retomada simultânea do trinco velho por 2 admissões nunca deu 2 vencedores (80 rodadas; $zero sem vencedor, que é recuar)"
  else fail=$((fail+1)); echo "FAIL a retomada simultânea do trinco velho deu 2 vencedores em $dup de 80 rodadas"; fi
}
race

echo "== mutantes =="
mutant() {  # mutant NOME 'trecho' 'troca'
  local M="$T/mut-$1.sh"
  python3 -I - "$DISP" "$M" "$2" "$3" <<'EOF' || { echo "FAIL mutante $1: trecho ausente ou repetido"; return 1; }
import sys
src, dst, a, b = sys.argv[1:]
s = open(src, encoding="utf-8").read(); assert s.count(a) == 1; open(dst, "w", encoding="utf-8").write(s.replace(a, b))
EOF
  local nf; nf=$(QUIET=1 run_suite "$M" | tail -1)
  if [ "$nf" -gt 0 ]; then echo "ok   mutante $1 morto ($nf caso(s) reprovaram)"; return 0; fi
  echo "FAIL mutante $1 SOBREVIVEU"; return 1
}
m() { if mutant "$@"; then pass=$((pass+1)); else fail=$((fail+1)); fi; }
NL=$'\n'
# o dono do trinco
m drop-por-caminho 'rm -f "$GATE_CLAIM_LATCH_DIR/$1/$GATE_CLAIM_LATCH_ME" 2>/dev/null || true' 'rm -rf "$GATE_CLAIM_LATCH_DIR/$1" 2>/dev/null || true'
m drop-sem-guarda-de-id "  case \"\${1:-}\" in ''|*[!A-Za-z0-9._-]*) return 0 ;; esac" '  :'
m retomada-nao-tira-o-dono '    ( set -f; for f in $seen; do if gate_claim_latch_owner_name "$f"; then rm -f "$d/$f" 2>/dev/null || true; fi; done ) || true' '    :'
m retomada-lista-depois-da-idade 'for f in $seen; do' 'for f in $(ls -A "$d" 2>/dev/null); do'
m retomada-tira-qualquer-arquivo 'if gate_claim_latch_owner_name "$f"; then rm -f "$d/$f"' 'if true; then rm -f "$d/$f"'
m tomada-sem-conferir-so-o-meu '    [ "$left" = "$GATE_CLAIM_LATCH_ME" ] && return 0' '    return 0'
if [ "$(id -u)" = 0 ]; then echo "ok   mutante escrita-do-dono-ignorada pulado (root: o caso do arquivo-dono sem permissão não se mede)"; pass=$((pass+1))
else m escrita-do-dono-ignorada '{ : > "$d/$GATE_CLAIM_LATCH_ME"; } 2>/dev/null || { rmdir "$d" 2>/dev/null || true; return 2; }' '{ : > "$d/$GATE_CLAIM_LATCH_ME"; } 2>/dev/null || true'; fi
# a marca da instância declarada
m marca-nao-grava '{ printf '"'"'%s\n'"'"' "${GATE_ADMIT_INSTANCE:-}" > "$GATE_ADMIT_DECLARED_FILE"; } 2>/dev/null && return 0' 'true && return 0'
m marca-sem-idade '  [ "$_age" -le "$GATE_ADMIT_DECLARED_TTL" ] || { echo "a marca do job 1 tem ${_age}s, mais que o TTL de ${GATE_ADMIT_DECLARED_TTL}s"; return 1; }' '  :'
m idade-ilegivel-passa "case \"\$_age\" in ''|*[!0-9]*) echo \"a idade da marca do job 1 não se lê ('\$_age')\"; return 1 ;; esac" "case \"\$_age\" in ''|*[!0-9]*) _age=0 ;; esac"
m sem-marca-passa '[ -f "$GATE_ADMIT_DECLARED_FILE" ] || { echo "o job 1 não declarou a instância (sem marca em $GATE_ADMIT_DECLARED_FILE)"; return 1; }' '[ -f "$GATE_ADMIT_DECLARED_FILE" ] || { echo "o job 1 não declarou a instância (sem marca em $GATE_ADMIT_DECLARED_FILE)"; return 0; }'
m ttl-invalido-sem-padrao "case \"\$GATE_ADMIT_DECLARED_TTL\" in ''|*[!0-9]*|??????????*) GATE_ADMIT_DECLARED_TTL=1800 ;; esac" ':'
m ttl-padrao-zero 'GATE_ADMIT_DECLARED_TTL="${GATE_ADMIT_DECLARED_TTL:-1800}"' 'GATE_ADMIT_DECLARED_TTL="${GATE_ADMIT_DECLARED_TTL:-0}"'
m ttl-ignora-o-ambiente 'GATE_ADMIT_DECLARED_TTL="${GATE_ADMIT_DECLARED_TTL:-1800}"' 'GATE_ADMIT_DECLARED_TTL=1800'
m retirada-nunca-acontece 'if [ -z "${GATE_ADMIT_INSTANCE:-}" ]; then gate_admit_declared_retract || true;' 'if [ -z "${GATE_ADMIT_INSTANCE:-}" ]; then :;'
m finalizador-mexe-na-marca 'elif [ "$GATE_ROLE_EFF" != "finalize" ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then' 'elif [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then'
m passada-de-fase-c-mexe-na-marca 'elif [ "$GATE_ROLE_EFF" != "finalize" ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then' 'elif [ "$GATE_ROLE_EFF" != "finalize" ]; then'
m recusa-sem-sair "nada foi reservado (inerte).\"${NL}    exit 0" "nada foi reservado (inerte).\"${NL}    :"
m secundario-e-o-declarado 'if [ -n "$GATE_ADMIT_INSTANCE_EFF" ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then' 'if [ -n "${GATE_ADMIT_INSTANCE:-}" ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then'
m so-a-instancia-2-exige 'if [ -n "$GATE_ADMIT_INSTANCE_EFF" ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then' 'if [ "$GATE_ADMIT_INSTANCE_EFF" = 2 ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then'

echo "gate-wvfj70r-latch-order-and-owner selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
