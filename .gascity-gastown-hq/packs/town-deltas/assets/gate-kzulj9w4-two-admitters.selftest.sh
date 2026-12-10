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
#   5. soltura (ga-crajhwb): o trinco pego é solto no claim e em toda saída antes dele (trap EXIT, via _release_gate_lock); instância vazia (modo único) = sem trinco; o `take` não
#      mata a varredura sob set -e. A reprodução travada gate-kzulj9w4-latch-release-repro roda aqui com o MESMO dispatcher (e com cada mutante).
# COMO: extrai os blocos do dispatcher (do HEAD ou de $DISPATCHER) e roda cada um num bash isolado, sob set -euo pipefail como o dispatcher, com log/warn falsos.
# MUTANTES: cada guarda trocada por uma versão quebrada tem de reprovar ao menos um caso.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/kzulj9w4.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
# o stat do nó Linux é o GNU: emula só o formato do macOS que o dispatcher usa (stat -f %m), e só onde o stat da máquina não o entende (sem isso 3 casos reprovam por plataforma)
case "$(stat -f %m / 2>/dev/null || true)" in ''|*[!0-9]*) mkdir -p "$T/bin"; printf '#!/bin/sh\nif [ "$1" = "-f" ] && [ "$2" = "%%m" ]; then shift 2; exec /usr/bin/stat -c %%Y "$@"; fi\nexec /usr/bin/stat "$@"\n' > "$T/bin/stat"; chmod +x "$T/bin/stat"; PATH="$T/bin:$PATH" ;; esac

extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }
# A varredura dos casos da seção 5: a seleção do trinco (bloco real), o claim-commit (bloco real) e o trap EXIT do lock, num processo bash sob set -euo pipefail.
# Entrada por ambiente: L (pasta dos trincos), INST (GATE_ADMIT_INSTANCE), AFTER (none|commit|commitfail), LABEL_ADD (ok|fail), FAKEJQ (length|pick|vazio) e os arquivos dos blocos.
cat > "$T/drv2.sh" <<'DRV'
set -euo pipefail
GC_CITY=/fake/city; GATE_CLAIM_LATCH_DIR="$L"; MARKER_ORDER_JSON='[{"id":"ga-p0","gate_order_class":"P0/bug"}]'
if [ -n "$INST" ]; then export GATE_ADMIT_INSTANCE="$INST"; else unset GATE_ADMIT_INSTANCE; fi
log() { :; }; warn() { echo "WARN: $*"; }; err() { :; }; stamp_marker_state_since() { :; }
bd() { case "$*" in *"label add"*) [ "$LABEL_ADD" = ok ] ;; *) return 0 ;; esac; }
GATE_LOCK_DIR="$L.lock.d"; GATE_LOCK_HB="$GATE_LOCK_DIR/heartbeat"; GATE_LOCK_TOKEN="$$:tok"
. "$FNS"; . "$REL"; trap '_release_gate_lock' EXIT
MARKER=$(printf '%s' "$MARKER_ORDER_JSON" | jq '.[0]'); MARKER_CLASS=P0/bug; MARKER_ID=ga-p0
jq() { case "$FAKEJQ:${1:-}" in length:length|pick:.\[0\]) return 1 ;; *) command jq "$@" ;; esac; }
. "$SEL"
echo "SELECTED=$MARKER_ID HELD=$GATE_CLAIM_LATCH_HELD"
case "$AFTER" in
  commit)     . "$COMMIT"; echo "COMMITTED latch=[$(ls -A "$L" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')] held=[$GATE_CLAIM_LATCH_HELD]"; mkdir "$L/ga-p0"; exit 0 ;;
  commitfail) . "$COMMIT"; echo "FELL-THROUGH" ;;
esac
DRV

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
  # sel <latchdir> <order-json> → stdout "0|MARKER_ID|CLASS|HELD"; vazio = o bloco saiu 0 antes; "N|exit" = a varredura MORREU com rc N. Roda como no dispatcher: processo próprio sob
  # set -euo pipefail e instância declarada (um `( bloco )` num teste de `||` desligaria o set -e e esconderia a morte do `take; rc=$?`, ga-crajhwb)
  sel() {
    "${BASH:-bash}" -c "set -euo pipefail; GC_CITY=/x; GATE_ADMIT_INSTANCE=2; GATE_CLAIM_LATCH_DIR='$1'; log(){ :; }; warn(){ :; }; source '$FNS'; MARKER_ORDER_JSON='$2'
      source '$SEL'; printf '0|%s|%s|%s' \"\$(printf '%s' \"\$MARKER\" | jq -r '.id // empty')\" \"\$MARKER_CLASS\" \"\$GATE_CLAIM_LATCH_HELD\"" 2>/dev/null || printf '%s|exit' $?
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

  # 5. soltura e modo único (ga-crajhwb). A reprodução travada roda com o MESMO dispatcher (o mutante, nas rodadas de mutantes); o resto exercita o texto REAL do claim.
  local REL="$T/rel.sh" COM="$T/commit.sh" rr ln o rc DL
  sed -n '/^_release_gate_lock() {$/,/^}$/p' "$D" > "$REL"; extract claim-commit "$D" > "$COM"
  [ -s "$REL" ] && [ -s "$COM" ]; chk $? "_release_gate_lock e o bloco claim-commit existem no dispatcher"
  # falhou/ilegível (o arquivo não rodou até o resumo) → conta como FALHA; nunca como «zero falhas»
  rr=$(DISPATCHER="$D" "${BASH:-bash}" "$HERE/gate-kzulj9w4-latch-release-repro.selftest.sh" 2>&1 || true)
  case "$rr" in *"selftest: PASS="*) chk 0 "a reprodução travada rodou até o resumo" ;; *) chk 1 "a reprodução travada NÃO rodou até o resumo: $(printf '%s' "$rr" | tail -1 | cut -c1-120)" ;; esac
  while IFS= read -r ln; do case "$ln" in "ok   "*) chk 0 "${ln#ok   }" ;; "FAIL "*) chk 1 "${ln#FAIL }" ;; esac; done <<< "$rr"
  dr() {  # dr <instância> <depois> <label-add ok|fail> [jq-falso] → o (stdout+stderr), rc, DL (pasta nova dos trincos)
    DL="$T/dr-$RANDOM"
    o=$(L="$DL" INST="$1" AFTER="$2" LABEL_ADD="$3" FAKEJQ="${4:-}" FNS="$FNS" SEL="$SEL" REL="$REL" COMMIT="$COM" "${BASH:-bash}" "$T/drv2.sh" 2>&1); rc=$?
  }
  dr x none ok
  chk $(has "$o" "HELD=ga-p0" && [ "$rc" = 0 ]; echo $?) "qualquer valor não vazio declara a instância (um erro de digitação pega o trinco, nunca deixa as duas soltas)"
  dr 2 commit ok
  chk $(has "$o" "COMMITTED latch=[] held=[]" && [ "$rc" = 0 ] && [ -d "$DL/ga-p0" ]; echo $?) "claim: o trinco é solto logo depois do dispatching, a posse é zerada e a saída não toca o trinco que outra admissão tomou depois (got: $(printf '%s' "$o" | tr '\n' '|' | cut -c1-150))"
  dr 2 commitfail fail
  chk $([ "$rc" = 1 ] && [ ! -d "$DL/ga-p0" ]; echo $?) "claim: a falha do label add dispatching sai 1 e o trinco é solto na saída (rc=$rc, trincos=[$(ls -A "$DL" 2>/dev/null | tr '\n' ' ')])"
  dr 2 none ok length
  chk $(has "$o" "WARN" && ! has "$o" "SELECTED=" && [ "$rc" = 0 ] && [ ! -d "$DL/ga-p0" ]; echo $?) "a ordem que o jq não leu (length) → avisa, sai 0 e não reserva nada, em vez de seguir com o marker vazio (got: $(printf '%s' "$o" | tr '\n' '|' | cut -c1-150))"
  dr 2 none ok pick
  chk $([ "$rc" != 0 ] && [ ! -d "$DL/ga-p0" ]; echo $?) "o jq que morre DEPOIS de pegar o trinco (set -e) não deixa o trinco para trás: a posse já estava registrada (rc=$rc, trincos=[$(ls -A "$DL" 2>/dev/null | tr '\n' ' ')])"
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
# ga-crajhwb: cada elemento da soltura e do modo único, tirado sozinho
m sem-soltura-na-saida '  [ -z "${GATE_CLAIM_LATCH_HELD:-}" ] || gate_claim_latch_release_held' '  :'
m modo-unico-com-trinco 'if [ -n "${GATE_ADMIT_INSTANCE:-}" ]; then' 'if true; then'
m trinco-so-para-2-a-9 'if [ -n "${GATE_ADMIT_INSTANCE:-}" ]; then' 'if case "${GATE_ADMIT_INSTANCE:-}" in [2-9]) true ;; *) false ;; esac; then'
m take-com-rc-depois '_gcl_rc=0; gate_claim_latch_take "$_gcl_id" || _gcl_rc=$?' 'gate_claim_latch_take "$_gcl_id"; _gcl_rc=$?'
m nunca-solta-no-claim 'gate_claim_latch_release_held   # ga-kzulj9w.4: o rótulo' ':   # ga-kzulj9w.4: o rótulo'
m posse-nao-zera 'gate_claim_latch_drop "$GATE_CLAIM_LATCH_HELD"; GATE_CLAIM_LATCH_HELD=""; }; }' 'gate_claim_latch_drop "$GATE_CLAIM_LATCH_HELD"; }; }'
m ordem-ilegivel-segue 'a próxima tenta de novo."; exit 0; }' 'a próxima tenta de novo."; }'
HL='      GATE_CLAIM_LATCH_HELD="$_gcl_id"   # a posse nasce junto com o trinco: um abort dos jq abaixo cai no trap EXIT, que só solta o que está registrado aqui'
J1='      MARKER=$(printf '"'"'%s\n'"'"' "$MARKER_ORDER_JSON" | jq ".[$_gcl_i]")'
J2='      MARKER_CLASS=$(printf '"'"'%s\n'"'"' "$MARKER_ORDER_JSON" | jq -r ".[$_gcl_i].gate_order_class // empty")'
NL=$'\n'
m posse-so-depois-do-jq "$HL$NL$J1$NL$J2" "$J1$NL$J2$NL$HL"

echo "gate-kzulj9w4-two-admitters selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
