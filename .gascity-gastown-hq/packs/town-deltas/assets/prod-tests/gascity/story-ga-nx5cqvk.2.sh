#!/usr/bin/env bash
# prod-tests/gascity/story-ga-nx5cqvk.2.sh — prod test for ga-nx5cqvk.2 (decisão 4 do épico ga-nx5cqvk, Athos 18/12):
# os achados raros (raro-de:*) do mesmo arquivo/módulo entram numa bead de lote só, em vez de uma bead por run.
#
# Called by run.sh after deploy (STORY_ID=ga-nx5cqvk.2). Exits 0 on pass. It tests the DEPLOYED guard in $CITY and never
# touches a live bead, marker or daemon: the functions are extracted from the deployed file and run against a fake `bd`
# that only writes a call log under mktemp.
#
# Two layers, each one a way the feature could be "merged but not alive":
#   1. structural — the deployed guard carries the four lote functions, and gate_rare_fix_bead calls the join BEFORE the create;
#   2. behavioural — through the deployed code: with no open lote the bead is created WITH the lote key (metadata raro.arquivo);
#      with an open lote of the same file the finding is joined by ONE `bd update` and NOTHING is created; with `bd list` failing
#      the bead is created alone (the finding is never lost).

set -uo pipefail

CITY="${CITY:-/Users/athos/gt/.gascity-gastown-hq}"
GUARD="$CITY/packs/town-deltas/assets/quality-gate-guard.sh"

log()  { echo "[prod-test:gascity ga-nx5cqvk.2] $*"; }
fail() { echo "[prod-test:gascity ga-nx5cqvk.2] FAIL: $*" >&2; exit 1; }

TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/story-nx5cqvk2.XXXXXX") || fail "mktemp falhou"
trap 'rm -rf "$TMPROOT"' EXIT

[[ -f "$GUARD" ]] || fail "deployed guard missing: $GUARD"

# ── 1. Structural ───────────────────────────────────────────────────────────
for fn in gate_rare_lote_max gate_rare_file_of gate_rare_find_lot gate_rare_join_lot gate_rare_fix_bead; do
  [ "$(grep -c "^${fn}()" "$GUARD")" = 1 ] || fail "${fn}() missing (or duplicated) in the deployed guard — the feature is not deployed"
done
FN="$TMPROOT/fn.sh"
sed -n '/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: BEGIN/,/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: END/p' "$GUARD" > "$FN"
[ -s "$FN" ] || fail "sentinels gate-rare-fix-bead-fn not found in the deployed guard"
jline=$(grep -n 'gate_rare_join_lot "\$store"' "$FN" | head -1 | cut -d: -f1)
cline=$(grep -n 'bd -C "\$store" create -t bug -p 3' "$FN" | head -1 | cut -d: -f1)
[ -n "$jline" ] && [ -n "$cline" ] && [ "$jline" -lt "$cline" ] || fail "the join is not wired BEFORE the create in gate_rare_fix_bead (join line=${jline:-none} create line=${cline:-none})"
log "the 5 functions are in the deployed guard and the join comes before the create ✓"

# ── 2. Behavioural, through the deployed code ───────────────────────────────
mkdir -p "$TMPROOT/bin"
cat > "$TMPROOT/bin/bd" <<'EOF'
#!/bin/bash
# bd falso: grava a chamada; list devolve o lote de $FAKE_LOT_JSON (ou falha); show devolve a fonte/lote; create devolve um id.
echo "$*" >> "$BDLOG"
[ "${1:-}" = "-C" ] && shift 2
case "$1" in
  list)   [ "${FAKE_LIST_FAIL:-}" = 1 ] && exit 1; printf '%s\n' "${FAKE_LOT_JSON:-[]}" ;;
  show)   case "$2" in
            wa-lot1) printf '[{"id":"wa-lot1","status":"open","assignee":"","description":"velha","metadata":{"raro.arquivo":"scripts/foo.py","raro.modulo":"scripts","raro.achados":"2"}}]\n' ;;
            *) printf '[{"id":"%s","labels":["story:approved"]}]\n' "$2" ;;
          esac ;;
  create) echo '{"id":"wa-new1"}' ;;
  *) : ;;
esac
EOF
chmod +x "$TMPROOT/bin/bd"
run() { : > "$TMPROOT/bd.log"; : > "$TMPROOT/log"; ( export PATH="$TMPROOT/bin:$PATH" BDLOG="$TMPROOT/bd.log"; log(){ echo "$*" >> "$TMPROOT/log"; }; source "$FN"; gate_rare_fix_bead wa-src /store ga-runX $'RARO: scripts/foo.py:9 cai quando o fs é null' ); }

# 2a. sem lote aberto → cria, com a chave do lote na bead nova
FAKE_LOT_JSON='[]' run || fail "2a: gate_rare_fix_bead saiu ≠ 0 sem lote aberto"
grep -q -- '-C /store create -t bug -p 3' "$TMPROOT/bd.log" || fail "2a: sem lote aberto a bead não foi criada (P3)"
grep -q 'raro.arquivo' "$TMPROOT/bd.log" && grep -q 'scripts/foo.py' "$TMPROOT/bd.log" || fail "2a: a bead nova saiu sem a chave do lote (metadata raro.arquivo)"
log "sem lote aberto: cria UMA bead P3 com a chave do lote ✓"

# 2b. lote aberto do mesmo arquivo → junta com UM update e não cria nada
FAKE_LOT_JSON='[{"id":"wa-lot1","status":"open","assignee":"","created_at":"2026-12-18T00:00:01","metadata":{"raro.arquivo":"scripts/foo.py","raro.achados":"2"}}]' run || fail "2b: gate_rare_fix_bead saiu ≠ 0 com lote aberto"
grep -q ' create ' "$TMPROOT/bd.log" && fail "2b: com lote aberto do mesmo arquivo uma bead NOVA foi criada"
[ "$(grep -c -- ' update wa-lot1 ' "$TMPROOT/bd.log")" = 1 ] || fail "2b: o achado não foi juntado com UM bd update no lote"
grep -q -- '--add-label raro-de:wa-src' "$TMPROOT/bd.log" && grep -q -- '--add-label raro-lote' "$TMPROOT/bd.log" && grep -q -- 'raro.achados=3' "$TMPROOT/bd.log" || fail "2b: o update não trouxe raro-de:<fonte>, raro-lote e a contagem 3"
log "lote aberto do mesmo arquivo: junta com UM update e não cria bead ✓"

# 2c. bd list falhando → bead sozinha (o achado não se perde)
FAKE_LIST_FAIL=1 run || fail "2c: gate_rare_fix_bead saiu ≠ 0 com bd list falhando"
grep -q -- '-C /store create -t bug -p 3' "$TMPROOT/bd.log" || fail "2c: com bd list falhando o achado NÃO virou bead (perdido)"
grep -q 'não consegui procurar lote' "$TMPROOT/log" || fail "2c: o log não disse que a busca do lote falhou"
log "bd list falhando: bead sozinha, o achado não se perde ✓"

log "PASS"
exit 0
