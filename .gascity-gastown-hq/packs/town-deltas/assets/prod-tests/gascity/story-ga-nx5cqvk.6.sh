#!/usr/bin/env bash
# prod-tests/gascity/story-ga-nx5cqvk.6.sh — prod test for ga-nx5cqvk.6 (Tokens P0.6: contexto do Mayor enxuto).
# What must be true in production after this story is deployed:
#   1. the deployed manifest, fragment and city.toml agree (pool-preamble-build.py check): the Mayor is a role with its own TD_ROLE and no generated overlay;
#   2. the deployed city.toml wires TD_ROLE=mayor on the gastown.mayor patch, exactly once, and no crew-like agent got a TD_ROLE by accident;
#   3. the manifest says the Mayor gets LESS doctrine than an agent without TD_ROLE and does not get the witness / engine-window sections;
#   4. the LIVE engine render of the Mayor prompt (gc prime). Merged is not live: the Mayor only renders the lean doctrine after the city reloads its config and the Mayor
#      restarts, so this step has THREE answers — live (new section there, worker/witness text gone), not-yet-live (full doctrine still there: printed, exit 0, not a PASS of the
#      feature), and could-not-tell (gc prime failed or timed out: FAIL, never read as not-yet-live).
# Called by run.sh after deploy (STORY_ID=ga-nx5cqvk.6). Exits 0 on pass. Read-only: gc prime only writes to stdout.
set -uo pipefail
CITY="${CITY:-/Users/athos/gt/.gascity-gastown-hq}"
GC="${GC:-gc}"
log()  { echo "[prod-test:gascity ga-nx5cqvk.6] $*"; }
fail() { echo "[prod-test:gascity ga-nx5cqvk.6] FAIL: $*" >&2; exit 1; }
TMP="$(mktemp -d)" || fail "mktemp failed"
[ -n "$TMP" ] && [ -d "$TMP" ] || fail "no temp dir"
trap 'rm -rf "$TMP"' EXIT
BUILD="$CITY/packs/town-deltas/assets/pool-preamble-build.py"
[ -f "$BUILD" ] || fail "not deployed: $BUILD"

# 1. manifest == fragment == overlays
python3 -I "$BUILD" check >"$TMP/check.out" 2>&1 || { cat "$TMP/check.out" >&2; fail "pool-preamble-build check failed"; }
log "manifest, fragment and overlays agree (check) ✓"

# 2. city.toml: TD_ROLE=mayor on the gastown.mayor patch, once
# vazio → nenhum patch com TD_ROLE = não está ligado (FAIL); falhou/ilegível → city.toml que não abre é FAIL, nunca "sem TD_ROLE"
python3 -I - "$CITY/city.toml" <<'PYEOF' || fail "city.toml does not wire TD_ROLE=mayor on exactly the gastown.mayor patch"
import sys, tomllib
with open(sys.argv[1], "rb") as fh:
    city = tomllib.load(fh)
roles = [(p.get("name"), (p.get("env") or {}).get("TD_ROLE")) for p in city.get("patches", {}).get("agent", []) if (p.get("env") or {}).get("TD_ROLE")]
mayor = [r for r in roles if r[0] == "gastown.mayor"]
assert mayor == [("gastown.mayor", "mayor")], roles
assert sorted(n for n, _ in roles if n != "gastown.mayor") == ["gastown.dog", "ps-worker", "wa-worker"], roles
PYEOF
log "city.toml wires TD_ROLE=mayor on gastown.mayor (and only dog / wa-worker / ps-worker besides) ✓"

# 3. what the manifest promises for the Mayor
python3 -I "$BUILD" sections >"$TMP/sections.out" 2>&1 || { cat "$TMP/sections.out" >&2; fail "pool-preamble-build sections failed"; }
python3 -I - "$TMP/sections.out" <<'PYEOF' || fail "the manifest does not promise a lean doctrine for the Mayor"
import re, sys
txt = open(sys.argv[1], encoding="utf-8").read()
def block(head):
    m = re.search(r"^== " + re.escape(head) + r":.*\n(?:   .*\n)+", txt, re.M)
    assert m, f"sem bloco '{head}'"
    return m.group(0)
def chars(b):
    return int(re.search(r"([\d,]+) chars", b.splitlines()[0]).group(1).replace(",", ""))
unset, mayor = block("(sem TD_ROLE: Mayor/crews/witness/...)"), block("mayor")
assert chars(mayor) < chars(unset) - 30000, (chars(mayor), chars(unset))
nao = re.search(r"NÃO recebe: (.*)", mayor).group(1)
for sid in ("witness-startup", "engine-window-patch", "mockup-s3", "patrol-bootstrap"):
    assert sid in nao, f"{sid} deveria estar escondida do Mayor"
assert "mayor-contexto-enxuto" in re.search(r"entrega : (.*)", mayor).group(1)
PYEOF
log "manifest: the Mayor gets 30k+ fewer chars, no witness/engine-window/mockup/patrol text, and the lean-context section ✓"

# 4. live render (three answers)
if ! out="$(timeout 90 "$GC" prime gastown.mayor 2>"$TMP/prime.err")" || [ -z "$out" ]; then
    fail "gc prime gastown.mayor did not answer (rc/empty; stderr: $(head -c 300 "$TMP/prime.err")): could not tell whether the Mayor is lean"
fi
n=${#out}
has_new=0; has_witness=0; verdict="PASS"
case "$out" in *"Contexto enxuto do Mayor"*) has_new=1 ;; esac
case "$out" in *"WITNESS: o Startup Protocol Step 1/3"*) has_witness=1 ;; esac
if [ "$has_new" -eq 1 ] && [ "$has_witness" -eq 0 ]; then
    log "LIVE: the Mayor prompt renders lean ($n chars, lean-context section present, witness text gone) ✓"
elif [ "$has_new" -eq 0 ] && [ "$has_witness" -eq 1 ]; then
    log "NOT YET LIVE: the Mayor prompt still renders the full doctrine ($n chars) — expected until the city reloads config and the Mayor restarts; this is NOT a pass of the live effect"
    verdict="PASS (static checks only; the live effect is still pending)"
else
    fail "gc prime gastown.mayor renders a MIXED state (lean section present=$has_new, witness text present=$has_witness): neither lean nor full"
fi
log "$verdict"
exit 0
