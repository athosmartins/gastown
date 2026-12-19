#!/usr/bin/env bash
# pilot-dispatcher.token-pace-off.repro.selftest.sh (ga-8zcw617, raro do gate em ga-nx5cqvk.8) — REPRODUZ o defeito:
# PILOT_TOKEN_PACE=off (botão do operador) faz o Pilot NÃO chamar o `tick`, então .gc/token-pace.state mantém level=1/2 com `at` fresco por até STALE_S (2 h).
# O reconciler (approved-state-reconciler.py) só LÊ esse estado (`token-pace-mode.py level`), não o ambiente do Pilot: continua lendo nível 1/2 e suprime o
# alarme «starving — dispatch failing» de P2/P3 que o Pilot, com o botão off, despacha normalmente.
# O teste roda o bloco REAL do freio extraído do Pilot (de `^PILOT_TOKEN_PACE_LEVEL=0` até `^export PILOT_TOKEN_PACE_LEVEL`) com o token-pace-mode.py real ao lado dele,
# contra um estado temporário em nível 1/2 fresco, e pergunta ao leitor que o reconciler usa (`level`) o que ele passa a ver.
# Hermético: estado, log, arquivo off e notify são temporários; nada toca o .gc vivo. DISPATCHER=<pilot> troca o Pilot sob teste.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${DISPATCHER:-$SELF_DIR/pilot-dispatcher.sh}"
TPM="${TOKEN_PACE_PY:-$(cd "$(dirname "$DISPATCHER")" && pwd)/token-pace-mode.py}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-token-pace-off-repro.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

[ -r "$DISPATCHER" ] && [ -r "$TPM" ] || { echo "FATAL: Pilot ($DISPATCHER) ou token-pace-mode.py ($TPM) ilegível" >&2; exit 2; }

# o bloco do freio, como está no Pilot hoje
sed -n '/^PILOT_TOKEN_PACE_LEVEL=0$/,/^export PILOT_TOKEN_PACE_LEVEL$/p' "$DISPATCHER" > "$WORK/block.sh"
[ "$(wc -l < "$WORK/block.sh")" -ge 5 ] && grep -q '^export PILOT_TOKEN_PACE_LEVEL$' "$WORK/block.sh" || { echo "FATAL: bloco do freio não encontrado em $DISPATCHER" >&2; exit 2; }

# notify falso: só registra, nunca sai da máquina
cat > "$WORK/notify" <<'SH'
#!/bin/sh
echo "$*" >> "${NOTIFY_SINK:?}"
SH
chmod +x "$WORK/notify"

run_case() { # tag pilot_env(off|on) estado_level dry
  local tag="$1" pace="$2" level="$3" dry="${4:-0}" now
  now=$(date +%s)
  printf 'level=%s\nsince=%s\np3_since=%s\npace=120.0\nmeasured=3\naccounts=4\nat=%s\n' "$level" "$((now-600))" "$((now-600))" "$((now-60))" > "$WORK/$tag.state"
  : > "$WORK/$tag.notify"
  {
    echo 'log() { echo "[x] [pilot-dispatcher] $*"; }'
    echo "DRY_RUN=$dry"
    echo "PILOT_TOKEN_PACE=$pace"
    echo "TOKEN_PACE_PY=\"$TPM\""
    cat "$WORK/block.sh"
    echo 'echo "LEVEL_AFTER_BLOCK=$PILOT_TOKEN_PACE_LEVEL"'
  } > "$WORK/$tag.run.sh"
  env TOKEN_PACE_STATE_FILE="$WORK/$tag.state" TOKEN_PACE_LOG="$WORK/$tag.log" TOKEN_PACE_OFF_FILE="$WORK/$tag.nope.off" \
      TOKEN_PACE_NOTIFY_CMD="$WORK/notify" NOTIFY_SINK="$WORK/$tag.notify" MTM_USAGE_STORE="$WORK/nao-existe.json" \
      bash "$WORK/$tag.run.sh" > "$WORK/$tag.out" 2> "$WORK/$tag.err"
  # o que o RECONCILER enxerga: o mesmo comando que ele roda (`token-pace-mode.py level`), sobre o mesmo estado
  env TOKEN_PACE_STATE_FILE="$WORK/$tag.state" TOKEN_PACE_LOG="$WORK/$tag.log" python3 -I "$TPM" level > "$WORK/$tag.reader" 2>/dev/null
}
reader() { tr -d '[:space:]' < "$WORK/$1.reader"; }

echo "Scenario 1: botão off com o estado em nível 1 fresco — o leitor do reconciler tem que ver 0"
run_case off1 off 1
grep -q '^LEVEL_AFTER_BLOCK=0$' "$WORK/off1.out" && ok "o Pilot segue com nível 0 na varredura (o botão desliga a regra)" || bad "o Pilot não ficou em 0: $(cat "$WORK/off1.out")"
[ "$(reader off1)" = "0" ] && ok "o leitor (reconciler) vê 0 depois do botão" || bad "o leitor do reconciler ainda vê «$(reader off1)» com o botão off — alarme de P2/P3 segue suprimido até STALE_S"

echo "Scenario 2: botão off com o estado em nível 2 fresco"
run_case off2 0 2
grep -q '^LEVEL_AFTER_BLOCK=0$' "$WORK/off2.out" && ok "PILOT_TOKEN_PACE=0: o Pilot segue com nível 0" || bad "o Pilot não ficou em 0: $(cat "$WORK/off2.out")"
[ "$(reader off2)" = "0" ] && ok "PILOT_TOKEN_PACE=0: o leitor vê 0" || bad "PILOT_TOKEN_PACE=0: o leitor ainda vê «$(reader off2)»"

echo "Scenario 3: freio LIGADO continua decidindo pelo tick (controle: nada muda para quem não apertou o botão)"
run_case on1 1 1
grep -q '^LEVEL_AFTER_BLOCK=' "$WORK/on1.out" && ok "o bloco roda com o botão ligado" || bad "o bloco não terminou: $(cat "$WORK/on1.err")"
[ "$(reader on1)" = "1" ] && ok "sem o botão, o estado em nível 1 continua nível 1 (ritmo não medido não muda o nível)" || bad "controle quebrado: o leitor vê «$(reader on1)» com o freio ligado"

echo "Scenario 4: DRY_RUN=1 com o botão off não grava o estado"
run_case dry off 1 1
[ "$(reader dry)" = "1" ] && ok "dry-run deixa o estado como estava" || bad "dry-run alterou o estado: o leitor vê «$(reader dry)»"

echo "── RESULTS: $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ]
