#!/usr/bin/env bash
# pool-preamble-wiring-remote.selftest.sh — ga-6mw4yhj: dois buracos raros da fiação (seção C) do pool-preamble-build.selftest.sh.
#   1. o glob só olhava agents/gate-reviewer-remote*/: um revisor remoto de OUTRA família (refino-gate-reviewer-remote*) sem TD_ROLE passava.
#   2. `td_role_only_agents` como texto solto era percorrido letra a letra.
# Roda a função `wiring_check` REAL, extraída do selftest (não uma cópia). HERMÉTICO: só lê a árvore e escreve num diretório temporário.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HQ="${PP_HQ:-$(cd "$SELF_DIR/../../.." && pwd)}"
SRC="${PP_SELFTEST:-$SELF_DIR/pool-preamble-build.selftest.sh}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

# vazio → a função não foi achada no selftest: FATAL (nada foi testado); falhou/ilegível → idem
FN="$(sed -n '/^wiring_check() {/,/^}/p' "$SRC")" || FN=""
[ -n "$FN" ] || { echo "FATAL: wiring_check não encontrada em $SRC"; exit 1; }
eval "$FN"

W="$(mktemp -d "${TMPDIR:-/tmp}/pool-wiring-remote.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
H="$W/hq"
reset_hq() {
  rm -rf "$H"; mkdir -p "$H/packs/town-deltas/assets" "$H/agents"
  ln -s "$SELF_DIR/claude-overlays" "$H/packs/town-deltas/assets/claude-overlays"
  cp "$HQ/city.toml" "$H/city.toml" || exit 1; cp "$SELF_DIR/claude-overlays/pool-roles.json" "$H/man.json" || exit 1
  local d n
  for d in "$HQ"/agents/*/; do n="$(basename "$d")"; mkdir -p "$H/agents/$n"; [ ! -f "$d/agent.toml" ] || cp "$d/agent.toml" "$H/agents/$n/agent.toml" || exit 1; done
}
run() { o="$(wiring_check "$H" "$H/man.json" 2>&1)"; rc=$?; }

reset_hq; run
[ "$rc" = 0 ] && ok "controle positivo: a cópia do estado real passa" || { bad "cópia do estado real deveria passar (rc=$rc)"; echo "$o" | head -5; }

reset_hq; mkdir -p "$H/agents/refino-gate-reviewer-remote"
# o agent.toml vem do remoto do 16, sem a linha do TD_ROLE e com o work_dir do nome novo
sed -e 's#agents/gate-reviewer-remote-mini16"#agents/refino-gate-reviewer-remote"#' -e '/TD_ROLE/d' "$H/agents/gate-reviewer-remote-mini16/agent.toml" > "$H/agents/refino-gate-reviewer-remote/agent.toml" || exit 1
run
if [ "$rc" != 0 ] && grep -qF "agents/refino-gate-reviewer-remote: revisor remoto FORA do manifesto" <<<"$o"; then ok "revisor remoto de outra família (refino-*) sem TD_ROLE é reprovado"; else bad "refino-gate-reviewer-remote sem TD_ROLE passou calado (rc=$rc)"; fi

for role in reviewer dog; do
  reset_hq
  python3 -I -c 'import json,sys; p,r=sys.argv[1:3]; m=json.load(open(p)); m["roles"][r]["td_role_only_agents"]="gate-reviewer-remote"; json.dump(m,open(p,"w"))' "$H/man.json" "$role" || exit 1
  run
  if [ "$rc" != 0 ] && grep -qF "papel $role: td_role_only_agents não é uma lista" <<<"$o" && ! grep -qF "agents/g/agent.toml" <<<"$o"; then ok "texto solto no papel $role: erro dito, sem percorrer letra a letra"; else bad "texto solto no papel $role não foi dito como erro de forma (rc=$rc)"; echo "$o" | head -3; fi
done
echo "PASS=$PASS FAIL=$FAIL"; [ "$FAIL" = 0 ]
