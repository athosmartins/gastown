#!/usr/bin/env bash
# auto-refino-dispatcher.gate-congested-queue.selftest.sh — ga-4knwn5z (uma revisão em andamento não é fila no gate; o irmão do ga-sxvljqw no auto-refino)
#
# Contents
#   O que prova · Como roda
#
# O DEFEITO: _ar_gate_congested devolvia "1" com QUALQUER marcador gate-status:queued OU qualquer gate-run gate-status:running — o predicado que o ga-sxvljqw tirou do Pilot (05/12). Com
# 6 revisores, 1 revisão rodando é capacidade em uso, não fila; o auto-refino cedia a vez ao gate (yield) com a fila vazia. Revisão em andamento não conta: congestionado = marcadores
# na fila >= AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED (padrão 3, o mesmo do Pilot).
#
# O QUE PROVA: (1) a decisão da função: só a fila conta, e conta a partir do limiar · (2) o limiar vem do ambiente e valor que não vale volta a 3 (nunca 0: com 0 até o gate vazio
#   cederia) · (3) leitura que falha ou vem ilegível = "0", fail-open: um gate ilegível nunca trava o auto-refino · (4) a vedação de teste (OVERRIDE) continua mandando.
# COMO RODA: a função é extraída VERBATIM do dispatcher (awk) e roda num shell filho sob `set -euo pipefail`, com um `bd` falso que só responde à consulta certa (-C da cidade,
#   --include-infra como o bd 1.1.0 exige para marcador efêmero, as etiquetas de tipo e status) e corta em 50 sem `--limit 0`, como o real.
# Variáveis: AUTO_REFINO_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${AUTO_REFINO_DISPATCHER_PATH:-$SELF_DIR/auto-refino-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FN="$(fn_src _ar_gate_congested)"
# vazio (âncora que não casa) → nada a testar: FATAL, nunca um verde vazio
case "$FN" in *gate-status:queued*) ;; *) echo "FATAL: _ar_gate_congested() (a sonda da fila) não encontrada em $DISPATCHER" >&2; exit 2 ;; esac
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ar-gatecong-selftest.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city"

# bd falso: só responde à consulta que o gate real atende; T_MODE troca a resposta por falha, lixo, objeto ou nada
cat > "$WORK/bin/bd" <<'BDEOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"; echo "$*" >> "$W/bd.calls"
case "$(cat "$W/mode")" in
  fail) echo "bd: boom" >&2; exit 1 ;;
  garbage) echo "<<não é json>>"; exit 0 ;;
  object) echo '{"error":"x","a":1,"b":2,"c":3}'; exit 0 ;;
  empty) exit 0 ;;
esac
dir=""; inf=0; lim=50; labels=""
while [ $# -gt 0 ]; do
  case "$1" in -C) shift; dir="$1" ;; --include-infra) inf=1 ;; --limit) shift; lim="$1" ;; -l) shift; labels="$labels $1" ;; esac
  shift
done
[ "$dir" = "$W/city" ] && [ "$inf" = 1 ] || { echo '[]'; exit 0; }
case "$labels" in
  *type:quality-gate-marker*gate-status:queued*) f=queued ;;
  *type:quality-gate-run*gate-status:running*) f=running ;;
  *) echo '[]'; exit 0 ;;
esac
if [ "$lim" = 0 ]; then cat "$W/$f.json"; else jq -c ".[:$lim]" "$W/$f.json"; fi
BDEOF
chmod +x "$WORK/bin/bd"
sandbox_path_init "$WORK" jq timeout || exit 2   # o bd real não existe no PATH do filho: só o falso acima

fx() { jq -nc --argjson n "$2" '[range($n) | {id: ("ga-fx\(.)"), status: "open", labels: ["x"]}]' > "$WORK/$1.json"; }
# child — o shell filho sob set -euo pipefail, como o dispatcher. O gate vem do ambiente da chamada: T_Q na fila, T_R rodando, T_MODE (ok|fail|garbage|object|empty),
# T_MIN (AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED; ausente = não definido), T_OVR (AUTO_REFINO_GATE_CONGESTED_OVERRIDE). Imprime o que a função devolve.
child() {
  fx queued "${T_Q:-0}"; fx running "${T_R:-0}"; printf '%s' "${T_MODE:-ok}" > "$WORK/mode"; : > "$WORK/bd.calls"
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    GC_CITY="$WORK/city"; AUTO_REFINO_GATE_CONGESTED_OVERRIDE="${T_OVR:-}"
    unset AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED
    [ -z "${T_MIN+x}" ] || AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED="$T_MIN"
    eval "$FN"
    out="$(_ar_gate_congested)"; printf '%s' "$out"
  ) 2>&1
}
expect_fn() { # <descrição> <0|1>
  local got; got="$(child)"
  if [ "$got" = "$2" ]; then ok "$1"; else bad "$1 — esperado '$2', veio '$got'"; fi
}

echo "auto-refino-dispatcher.gate-congested-queue.selftest — revisão em andamento não é fila (ga-4knwn5z)"
echo "── 1. a decisão da função: só a fila conta, a partir do limiar 3"
T_Q=0 T_R=1 expect_fn "1 revisão rodando + 0 na fila → não congestionado (o defeito)" 0
T_Q=0 T_R=6 expect_fn "6 revisões rodando (revisores ocupados) + 0 na fila → não congestionado" 0
T_Q=2 T_R=1 expect_fn "2 na fila (abaixo do limiar) + 1 rodando → não congestionado" 0
T_Q=3 T_R=0 expect_fn "3 na fila = o limiar → congestionado" 1
T_Q=5 T_R=0 expect_fn "5 na fila → congestionado" 1
T_Q=5 T_R=6 expect_fn "5 na fila + 6 rodando → congestionado" 1
T_Q=0 T_R=0 expect_fn "gate vazio → não congestionado" 0
echo "── 2. o limiar vem de AUTO_REFINO_GATE_CONGESTED_MIN_QUEUED; valor que não vale volta a 3, nunca a 0"
T_Q=1 T_MIN=1 expect_fn "MIN=1, 1 na fila → congestionado" 1
T_Q=4 T_MIN=5 expect_fn "MIN=5, 4 na fila → não congestionado" 0
T_Q=5 T_MIN=5 expect_fn "MIN=5, 5 na fila → congestionado" 1
T_Q=60 T_MIN=55 expect_fn "MIN=55, 60 na fila → congestionado (o bd corta em 50 sem --limit 0 e o limiar nunca seria alcançado)" 1
T_Q=0 T_MIN=0 expect_fn "MIN=0, gate vazio → não congestionado (0 não vira «tudo é fila»)" 0
for v in abc "" 0 00 -2 1.5; do
  T_Q=2 T_MIN="$v" expect_fn "MIN='$v' vale 3: 2 na fila não congestiona" 0
  T_Q=3 T_MIN="$v" expect_fn "MIN='$v' vale 3: 3 na fila congestiona" 1
done
echo "── 3. leitura que falha ou vem ilegível = fail-open: nunca congestionado"
T_MODE=fail expect_fn "bd sai 1 → não congestionado" 0
T_MODE=garbage expect_fn "bd imprime lixo → não congestionado" 0
T_MODE=empty expect_fn "bd não imprime nada → não congestionado" 0
T_MODE=object expect_fn "bd imprime um JSON que não é lista (objeto de 4 chaves) → não congestionado" 0
echo "── 4. a vedação de teste continua mandando, sem ler o bd"
T_OVR=1 T_Q=0 expect_fn "AUTO_REFINO_GATE_CONGESTED_OVERRIDE=1 → congestionado" 1
T_OVR=0 T_Q=5 expect_fn "AUTO_REFINO_GATE_CONGESTED_OVERRIDE=0 → não congestionado" 0

echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
