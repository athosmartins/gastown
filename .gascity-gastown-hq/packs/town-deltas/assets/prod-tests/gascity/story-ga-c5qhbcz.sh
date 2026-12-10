#!/usr/bin/env bash
# prod-tests/gascity/story-ga-c5qhbcz.sh — prod test for ga-c5qhbcz: the nightly WA suite (hetzner-nightly-tests order)
# runs its batches on the mini16, not on the mini64 that carries production.
#
# ## Contents
#   Why · What it proves · What it does NOT prove
#
# WHY. The 12/10 report: node "mini64", 8 workers, MemoryMax 16G, mini64 load 110-130 overnight, 11 of 13 batches
# over their deadline or budget. The mini16 is idle at night. Fix: scripts/mini64/testes-noturnos.sh sends every batch
# to testes-noturnos-run-m16.py (rsync of the tree + ssh to the mini16, the REAL runner there, fail-closed) by default;
# the key $CITY/.gc/testes-noturnos-local.on is the way back to the mini64.
#
# WHAT IT PROVES (against the DEPLOYED city, not this worktree):
#   1. the deployed driver defaults to the mini16 wrapper and the wrapper + runner bundle are deployed;
#   2. the order still execs that driver and the way back (local key) is NOT set: the mini64 carries no batch;
#   3. a real mini-batch (2 tests: 1 pass, 1 fail by design) runs on the mini16 THROUGH the wrapper and comes back with
#      the runner's own proof lines (GTN-ISO isolado, GTN-CAP MemoryMax=... MemorySwapMax=0) and rc 1 (the failing test
#      ran there). ssh/rsync/disk/venv trouble = rc 98 = FAIL here. A mini16 already running a lot (rc 95) = the night is
#      in flight on it: structural checks only, PASS with a note.
# WHAT IT DOES NOT PROVE: that all 13 batches fit the 02:00-05:45 window. That is a property of the mini16's free memory
# at night (the runner sizes workers from memory_pressure at each batch) and only the first real night shows it; the
# report lists the batches that did not run and the next night starts with them (revezamento).
#
# Called by run.sh after deploy (STORY_ID=ga-c5qhbcz). Exits 0 on pass.

set -uo pipefail

CITY="${CITY:-/Users/athos/gt/.gascity-gastown-hq}"
M64="$CITY/scripts/mini64"
DRV="$M64/testes-noturnos.sh"
WRAP="$M64/testes-noturnos-run-m16.py"
ORDER="$CITY/packs/town-deltas/orders/hetzner-nightly-tests.toml"
LOCALKEY="$CITY/.gc/testes-noturnos-local.on"

log()  { echo "[prod-test:gascity ga-c5qhbcz] $*"; }
fail() { echo "[prod-test:gascity ga-c5qhbcz] FAIL: $*" >&2; exit 1; }

# ── 1. deployed code ─────────────────────────────────────────────────────────
[[ -f "$DRV" ]]  || fail "deployed driver missing: $DRV"
[[ -x "$WRAP" ]] || fail "deployed wrapper missing or not executable: $WRAP"
for f in scripts/mini64/testes-noturnos-run.py scripts/mini64/gtn_fastcollect.py scripts/gtn_stable_ids.py packs/town-deltas/assets/quality-gate-guard.sh; do
  [[ -f "$CITY/$f" ]] || fail "runner bundle file missing in the deployed city: $f"
done
# the default branch (no local key) must pick the mini16 wrapper
grep -q 'else NODE=mini16; RUNNER="\$HERE/testes-noturnos-run-m16.py"; fi' "$DRV" \
  || fail "deployed driver does not default to the mini16 wrapper"
grep -q 'LOCALKEY="\$CITY/.gc/testes-noturnos-local.on"' "$DRV" \
  || fail "deployed driver lost the way back (testes-noturnos-local.on)"
log "driver defaults to the mini16 wrapper; wrapper and runner bundle deployed ✓"

# ── 2. the order execs the driver; the mini64 does not carry the batches ─────
[[ -f "$ORDER" ]] || fail "order file missing: $ORDER"
grep -q 'testes-noturnos.sh' "$ORDER" || fail "order hetzner-nightly-tests no longer execs the mini64-noturnos driver"
if [[ -e "$LOCALKEY" || -L "$LOCALKEY" ]]; then
  fail "$LOCALKEY exists: the batches are pinned back to the mini64 (remove it for the story's AC)"
fi
log "order execs the driver; no local key: the batches go to the mini16 ✓"

# ── 3. a real mini-batch through the wrapper, on the real mini16 ─────────────
S=$(mktemp -d "${TMPDIR:-/tmp}/ga-c5qhbcz-prodtest.XXXXXX") || fail "mktemp failed"
trap 'find "$S" -mindepth 1 -delete 2>/dev/null; rmdir "$S" 2>/dev/null' EXIT
mkdir -p "$S/tree/tests"
printf 'def test_ok():\n    assert 1\n\n\ndef test_falha_de_proposito():\n    assert 1 == 2\n' > "$S/tree/tests/test_prova.py"
# T64M16_RESERVE_MB=1024: a 2-test path check, not a capacity check; the production reserve (2560M) can make a daytime mini16 INERTE here (38-45% free)
rc=95; tries=0
while [[ "$rc" = 95 && "$tries" -lt 3 ]]; do
  tries=$((tries+1))
  HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=240 T64M16_RESERVE_MB=1024 "$WRAP" --host linux --repo wa --dir "$S/tree" -- tests/test_prova.py -n auto -p gtn_stable_ids -q -rfE --tb=line > "$S/out" 2>&1
  rc=$?
  [[ "$rc" != 95 ]] || { log "mini16 busy (attempt $tries/3); waiting 20s"; sleep 20; }
done
if [[ "$rc" = 95 ]]; then
  log "mini16 still busy after 3 attempts (a lot is running there): structural checks passed, behavioral check skipped"
  log "PASS (with note)"; exit 0
fi
[[ "$rc" = 1 ]] || { tail -n 8 "$S/out" >&2; fail "mini-batch on the mini16 returned rc=$rc (want 1: the failing test ran there)"; }
grep -q '^GTN-ISO: isolado' "$S/out" || fail "no 'GTN-ISO: isolado' proof line from the runner on the mini16"
grep -q -E '^GTN-CAP: MemoryMax=[0-9]+M MemorySwapMax=0' "$S/out" || fail "no 'GTN-CAP: MemoryMax=... MemorySwapMax=0' proof line from the runner on the mini16"
grep -q -E '^1 failed, 1 passed' "$S/out" || fail "pytest summary of the mini-batch is not '1 failed, 1 passed'"
grep -q '^GTN-FAIL: "tests/test_prova.py::test_falha_de_proposito"' "$S/out" || fail "failed id did not come back from the mini16 (GTN-FAIL)"
log "mini-batch ran on the mini16 through the wrapper: rc=1, GTN-ISO isolado, GTN-CAP with MemorySwapMax=0, 1 failed 1 passed ✓"

log "PASS"
exit 0
