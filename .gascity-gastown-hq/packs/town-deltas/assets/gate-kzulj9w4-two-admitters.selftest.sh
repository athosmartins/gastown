#!/bin/bash
# gate-kzulj9w4-two-admitters.selftest.sh — ga-kzulj9w.4: duas admissões em paralelo nunca reservam o mesmo marker.
#
# Contents
#   O que prova · Como · Mutantes
#
# O QUE PROVA (o bloco REAL do dispatcher, extraído pelos sentinelas SELFTEST-EXTRACT):
#   1. trinco: livre → 0; ocupado e novo → 1; velho (> TTL) → retomado (0); pasta ilegível → 2 (nunca "tomou").
#   2. corrida: 20 processos disputando o MESMO marker ao mesmo tempo → exatamente 1 toma.
#   3. seleção: a 1ª da ordem com trinco livre; a ocupada é pulada (a ordem de prioridade segue); todas ocupadas → sai 0 sem reservar;
#      trinco ilegível → sai 0 sem reservar (inerte).
#   4. lock por instância: GATE_ADMIT_INSTANCE=2 no papel admit → lock próprio; no papel finalize ou com valor inválido → o lock de sempre.
# COMO: extrai os 3 blocos do dispatcher (do HEAD ou de $DISPATCHER) e roda cada um num bash isolado com log/warn falsos.
# MUTANTES: cada guarda trocada por uma versão quebrada tem de reprovar ao menos um caso.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/kzulj9w4.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }

extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }

run_suite() {  # run_suite <dispatcher> → imprime ok/FAIL e devolve o nº de falhas
  local D="$1" f=0 p=0
  local FNS="$T/fns.sh" SEL="$T/sel.sh" LCK="$T/lck.sh"
  extract claim-latch-fns "$D" > "$FNS"; extract claim-latch-select "$D" > "$SEL"; extract admit-instance-lock "$D" > "$LCK"
  chk() { if [ "$1" = 0 ]; then p=$((p+1)); [ -n "${QUIET:-}" ] || echo "ok   $2"; else f=$((f+1)); [ -n "${QUIET:-}" ] || echo "FAIL $2"; fi; }
  [ -s "$FNS" ] && [ -s "$SEL" ] && [ -s "$LCK" ]; chk $? "os 3 blocos SELFTEST-EXTRACT existem no dispatcher"

  # 1. trinco
  local L="$T/latch-$RANDOM"
  bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$L'; source '$FNS'; gate_claim_latch_take ga-a1"; chk $([ $? = 0 ]; echo $?) "trinco livre → 0"
  bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$L'; source '$FNS'; gate_claim_latch_take ga-a1"; chk $([ $? = 1 ]; echo $?) "trinco ocupado e novo → 1"
  touch -t 202001010000 "$L/ga-a1"
  bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$L'; source '$FNS'; gate_claim_latch_take ga-a1"; chk $([ $? = 0 ]; echo $?) "trinco velho (> TTL) → retomado (0)"
  : > "$T/naoepasta"
  bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$T/naoepasta'; source '$FNS'; gate_claim_latch_take ga-a1"; chk $([ $? = 2 ]; echo $?) "pasta do trinco ilegível (arquivo no lugar) → 2, nunca 'tomou'"
  bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$L'; source '$FNS'; gate_claim_latch_take '../x'"; chk $([ $? = 2 ]; echo $?) "id com '../' → 2"

  # 2. corrida de 20
  local R="$T/race-$RANDOM" i
  for i in $(seq 1 20); do bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$R'; source '$FNS'; gate_claim_latch_take ga-race && echo won" >> "$R.won" 2>/dev/null & done; wait
  chk $([ "$(grep -c won "$R.won" 2>/dev/null)" = 1 ]; echo $?) "20 admissões disputando o mesmo marker → exatamente 1 toma"

  # 3. seleção
  local S="$T/sel-$RANDOM" ORDER='[{"id":"ga-p0","gate_order_class":"P0/bug"},{"id":"ga-p1","gate_order_class":"P1/bug"},{"id":"ga-p2","gate_order_class":"P2/task"}]'
  sel() {  # sel <latchdir> <order-json> → stdout "rc|MARKER_ID|CLASS|HELD"
    bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$1'; log(){ :; }; warn(){ :; }; source '$FNS'; MARKER_ORDER_JSON='$2'
      ( source '$SEL'; printf '0|%s|%s|%s' \"\$(printf '%s' \"\$MARKER\" | jq -r '.id // empty')\" \"\$MARKER_CLASS\" \"\$GATE_CLAIM_LATCH_HELD\" ); r=\$?; [ \$r = 0 ] || printf '%s|exit' \$r" 2>/dev/null
  }
  mkdir -p "$S"
  chk $([ "$(sel "$S" "$ORDER")" = "0|ga-p0|P0/bug|ga-p0" ]; echo $?) "seleção: a 1ª da ordem com trinco livre (P0) e o trinco fica com ela"
  chk $([ "$(sel "$S" "$ORDER")" = "0|ga-p1|P1/bug|ga-p1" ]; echo $?) "seleção: P0 com trinco de outra admissão → pula para a próxima (P1), classe certa"
  mkdir -p "$S/ga-p2"
  local out; out=$(sel "$S" "$ORDER")
  chk $([ -z "$(printf '%s' "$out" | cut -d'|' -f2)" ] && [ -d "$S/ga-p2" ] && [ ! -e "$S/ga-p2/x" ]; echo $?) "seleção: todas com trinco → sai sem reservar nada (got: '$out')"
  : > "$T/ruim"
  out=$(sel "$T/ruim" "$ORDER")
  chk $([ -z "$(printf '%s' "$out" | cut -d'|' -f2)" ]; echo $?) "seleção: trinco ilegível → não reserva nada (got: $out)"

  local S2="$T/sel2-$RANDOM"; mkdir -p "$S2"; : > "$S2/ga-p0"
  out=$(sel "$S2" "$ORDER")
  chk $([ -z "$(printf '%s' "$out" | cut -d'|' -f2)" ] && [ ! -d "$S2/ga-p1" ]; echo $?) "seleção: o trinco do P0 é um arquivo (ilegível) → não reserva NADA, nem a próxima (got: '$out')"
  bash -c "GC_CITY=/x; GATE_CLAIM_LATCH_DIR='$S2'; source '$FNS'; gate_claim_latch_take ga-p0"; chk $([ $? = 2 ]; echo $?) "trinco que é arquivo → 2"

  # 4. lock por instância
  lk() { bash -c "GATE_LOCK_DIR=/tmp/qgd.lock.d; GATE_ROLE_EFF='$1'; GATE_ADMIT_INSTANCE='$2'; source '$LCK'; printf '%s' \"\$GATE_LOCK_DIR\""; }
  chk $([ "$(lk admit 2)" = "/tmp/qgd-adm2.lock.d" ]; echo $?) "admit + instância 2 → lock próprio"
  chk $([ "$(lk admit '')" = "/tmp/qgd.lock.d" ]; echo $?) "admit sem instância → lock de sempre"
  chk $([ "$(lk finalize 2)" = "/tmp/qgd.lock.d" ]; echo $?) "finalize + instância 2 → lock de sempre (só a admissão se divide)"
  chk $([ "$(lk admit x)" = "/tmp/qgd.lock.d" ]; echo $?) "instância inválida → lock de sempre (nunca duas soltas)"
  echo "$f"
}

echo "== ga-kzulj9w.4: duas admissões em paralelo =="
n=$(run_suite "$DISP" | tee "$T/main.out" | tail -1); grep -E '^(ok|FAIL)' "$T/main.out"
pass=$((pass + $(grep -c '^ok' "$T/main.out"))); fail=$((fail + $(grep -c '^FAIL' "$T/main.out")))

echo "== mutantes =="
mutant() {  # mutant NOME 'trecho' 'troca'
  local M="$T/mut-$1.sh"
  python3 -I - "$DISP" "$M" "$2" "$3" <<'EOF' || { echo "FAIL mutante $1: trecho ausente"; return 1; }
import sys
src, dst, a, b = sys.argv[1:]
s = open(src).read(); assert s.count(a) == 1; open(dst, "w").write(s.replace(a, b))
EOF
  local nf; nf=$(QUIET=1 run_suite "$M" | tail -1)
  if [ "$nf" -gt 0 ]; then echo "ok   mutante $1 morto ($nf caso(s) reprovaram)"; return 0; fi
  echo "FAIL mutante $1 SOBREVIVEU"; return 1
}
m() { if mutant "$@"; then pass=$((pass+1)); else fail=$((fail+1)); fi; }
m mkdir-p-no-lugar-do-mkdir 'if mkdir "$d" 2>/dev/null; then return 0; fi' 'if mkdir -p "$d" 2>/dev/null; then return 0; fi'
m ilegivel-vira-tomou '[ -d "$d" ] || return 2' '[ -d "$d" ] || return 0'
m nunca-retoma-velho '[ $((now - mt)) -gt "$GATE_CLAIM_LATCH_TTL" ] || return 1' 'return 1'
m selecao-sempre-a-primeira 'MARKER=$(printf '"'"'%s\n'"'"' "$MARKER_ORDER_JSON" | jq ".[$_gcl_i]")' 'MARKER=$(printf '"'"'%s\n'"'"' "$MARKER_ORDER_JSON" | jq ".[0]")'
m rc2-segue-sem-trinco "$(printf '      exit 0\n    fi\n    _gcl_skipped')" "$(printf '      :\n    fi\n    _gcl_skipped')"
m instancia-tambem-no-finalize '[2-9]) [ "$GATE_ROLE_EFF" = "admit" ] && GATE_ADMIT_INSTANCE_EFF' '[2-9]) GATE_ADMIT_INSTANCE_EFF'

echo "gate-kzulj9w4-two-admitters selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
