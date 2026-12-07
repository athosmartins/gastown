#!/usr/bin/env bash
# gate-ab-apuracao.selftest.sh — ga-xz8lshy: a seção «recusas FALSAS conhecidas» da apuração do A/B (ga-rstae). O experimento mede o que o check faz, não o que ele errou:
# uma recusa do braço B conferida como falsa (wa-23u09n, só-teste que endurece pytest sem saída honesta) é contada à parte, e o que não se consegue ler NÃO vira «nenhuma».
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
run() { GC_CITY="$HQ" GATE_AB_FALSE_REG="$1" bash "$SCRIPT" 2>&1; }
OUT=$(run "$REG")
eq "o registro cruza com o log: a recusa de wa-23u09n é a única conhecida como falsa (wa-23u09n2 e o reprovou-na-base não contam)" \
  "$(printf '%s\n' "$OUT" | grep -c 'wa-23u09n  marcador ga-sd76o8l  2026-11-02  recusas no log: 1  conserto: ga-xz8lshy')" "1"
eq "o total: 3 passou-na-base do braço B, 1 falsa conhecida, 2 sem registro de falsa" \
  "$(printf '%s\n' "$OUT" | grep -c 'passou-na-base do braco B no log: 3; falsas conhecidas entre elas: 1; sem registro de falsa: 2')" "1"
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
echo "  PASS=$PASS  FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
