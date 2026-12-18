#!/usr/bin/env bash
# prod-tests/gascity/story-ga-nx5cqvk.5.sh — prod test da ga-nx5cqvk.5 (Tokens P0.5): acima do ritmo semanal o Pilot pausa P3, depois P2; P0/P1 nunca param.
#
# Contents
#   O que verifica · O que não verifica
#
# VERIFICA (nos arquivos IMPLANTADOS): (1) token-pace-mode.py e o Pilot compilam; (2) o Pilot lê o nível UMA vez, depois do bloco do modo foco, e o exporta; (3) os selftests do decisor (sem a bateria
#   de mutantes) e do filtro do Pilot passam; (4) o decisor roda no store de uso REAL em --dry-run e devolve 0|1|2|unknown sem gravar estado nem avisar.
# NÃO VERIFICA: que o freio LIGUE de verdade (depende do ritmo real das contas; o 1º caso fica em .gc/logs/token-pace-mode.log e .gc/token-pace.state), o chip do painel (wa-h990vfs) nem o
#   reconciler. É seguro rodar: só lê; o log do teste vai para pasta temporária.
set -uo pipefail
CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
A="$CITY/packs/town-deltas/assets"
log()  { echo "[prod-test:gascity ga-nx5cqvk.5] $*"; }
fail() { echo "[prod-test:gascity ga-nx5cqvk.5] FAIL: $*" >&2; exit 1; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/prod-ga-nx5cqvk5.XXXXXX")" || fail "sem pasta temporária"
trap 'rm -rf "$TMP"' EXIT

# (1) compila — vazio (arquivo ausente) → FAIL; falhou (compilação com erro) → FAIL
for f in token-pace-mode.py merged-token-meter.py; do
  [[ -s "$A/$f" ]] || fail "$A/$f ausente ou vazio"
  python3 -I -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "$A/$f" || fail "$f não compila"
done
[[ -s "$A/pilot-dispatcher.sh" ]] && bash -n "$A/pilot-dispatcher.sh" || fail "pilot-dispatcher.sh ausente, vazio ou com erro de sintaxe"
log "token-pace-mode.py, merged-token-meter.py e pilot-dispatcher.sh compilam ✓"

# (2) o Pilot implantado lê o nível uma vez, depois do modo foco, e o exporta
[[ "$(grep -c '"\$_tp_py" tick' "$A/pilot-dispatcher.sh")" -eq 1 ]] || fail "esperava 1 chamada do tick no Pilot implantado"
l_gf=$(grep -n '^PILOT_GATE_FOCUS=0' "$A/pilot-dispatcher.sh" | head -1 | cut -d: -f1)
l_tp=$(grep -n '^PILOT_TOKEN_PACE_LEVEL=' "$A/pilot-dispatcher.sh" | head -1 | cut -d: -f1)
[[ -n "$l_gf" && -n "$l_tp" && "$l_tp" -gt "$l_gf" ]] || fail "o bloco do freio não vem depois do modo foco (freio=$l_tp, modo foco=$l_gf)"
grep -q '^export PILOT_TOKEN_PACE_LEVEL' "$A/pilot-dispatcher.sh" || fail "o Pilot não exporta PILOT_TOKEN_PACE_LEVEL"
log "Pilot: tick uma vez (linha $l_tp, depois do modo foco em $l_gf), nível exportado ✓"

# (3) os selftests
OUT="$(TPM_NO_MUTANTS=1 timeout 240 python3 -I "$A/token-pace-mode.selftest.py" 2>&1)" || fail "token-pace-mode.selftest.py falhou: $(printf '%s\n' "$OUT" | tail -15)"
printf '%s\n' "$OUT" | tail -3 | grep -q ' 0 falhas' || fail "o selftest do decisor não terminou com «0 falhas»"
log "selftest do decisor: $(printf '%s\n' "$OUT" | grep ' falhas$' | tail -1) ✓"
OUT="$(timeout 240 bash "$A/pilot-dispatcher.token-pace.selftest.sh" 2>&1)" || fail "pilot-dispatcher.token-pace.selftest.sh falhou: $(printf '%s\n' "$OUT" | grep -E '✗|RESULTS' | tail -10)"
printf '%s\n' "$OUT" | tail -1 | grep -q ' 0 failed' || fail "o selftest do Pilot não terminou com «0 failed»"
log "selftest do filtro do Pilot: $(printf '%s\n' "$OUT" | tail -1) ✓"

# (4) o decisor no store de uso REAL, em --dry-run — vazio (store ausente) → AVISO (o decisor devolve unknown; não é falha do código); falhou (levantou, saída fora dos 4 valores, gravou estado) → FAIL
STATE_BEFORE="$(ls -l "$CITY/.gc/token-pace.state" 2>/dev/null || echo ausente)"
LVL="$(TOKEN_PACE_LOG="$TMP/dry.log" TOKEN_PACE_LOCK="$TMP/dry.lock" GC_CITY_PATH="$CITY" timeout 60 python3 -I "$A/token-pace-mode.py" tick --dry-run 2>"$TMP/dry.err")" || fail "tick --dry-run falhou: $(cat "$TMP/dry.err")"
case "$LVL" in 0|1|2|unknown) ;; *) fail "tick --dry-run imprimiu «$LVL» (esperava 0|1|2|unknown)";; esac
[[ "$(ls -l "$CITY/.gc/token-pace.state" 2>/dev/null || echo ausente)" == "$STATE_BEFORE" ]] || fail "tick --dry-run mexeu em .gc/token-pace.state"
if [[ "$LVL" == "unknown" ]]; then log "AVISO: unknown no store REAL ($(tail -1 "$TMP/dry.log" 2>/dev/null | cut -c1-160)) — código ok, o freio não mediu agora"
else log "decisor no store real (--dry-run): nível $LVL ($(grep -h 'ritmo' "$TMP/dry.log" 2>/dev/null | tail -1 | cut -c1-160)) ✓"; fi

log "PASS"
exit 0
