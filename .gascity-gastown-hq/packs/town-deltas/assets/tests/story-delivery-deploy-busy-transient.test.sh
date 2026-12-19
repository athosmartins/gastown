#!/usr/bin/env bash
# story-delivery-deploy-busy-transient.test.sh — regression test for ga-tzqm79m.
#
# THE BUG: git-deploy-pull.sh exits 75 (EX_TEMPFAIL — "another deploy holds the
# per-repo mutex, try again next cycle") when it cannot take the lock inside its
# 5 s wait. Step 4 of story-delivery.sh treated EVERY nonzero deploy rc alike:
# delivery:failed + a "Delivery FAILED at deploy step ... HALT — investigate"
# comment. A routine lock contention (a second delivery landing at the same
# time) therefore parked the story as a hard failure until a human removed the
# label by hand (seen twice on 19/12: ps-q66h.4.2, wa-4suozwb.2).
#
# This test extracts the REAL Step 4 block from story-delivery.sh (no copy of
# the logic) and drives it with a REAL git-deploy-pull.sh while ANOTHER live
# process holds the real per-repo mutex — the contention the bead describes.
#
#   B1 BUSY_LOCK   — the lock is held by another live process, so the deploy
#                    exits 75. The story must NOT get delivery:failed and must
#                    NOT get the "Delivery FAILED" comment, and delivery:running
#                    must be released so the next sweep can pick it up again.
#   B2 REAL_FAIL   — a genuine deploy failure (rc 1) still lands as
#                    delivery:failed + the FAILED comment. Guards against a fix
#                    that silences every nonzero rc.
#
# No `pipefail` at file level (ga-uel7sb): assertions below are `X | grep` pipes
# and an early-exiting reader can SIGPIPE the writer under load. The block under
# test still runs as in production (it sets its own shell options upstream).
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"
CITY_ROOT="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
DEPLOY_PULL="$CITY_ROOT/packs/town-deltas/assets/scripts/git-deploy-pull.sh"
GLH="$CITY_ROOT/scripts/git-lock-hygiene.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; if [ -n "${2:-}" ]; then echo "         $2"; fi; return 0; }

[ -r "$DEPLOY_PULL" ] || { echo "FAIL: git-deploy-pull.sh not found at $DEPLOY_PULL"; exit 1; }
[ -r "$GLH" ]         || { echo "FAIL: git-lock-hygiene.sh not found at $GLH"; exit 1; }

# ── Extract the REAL Step 4 block ────────────────────────────────────────────
STEP4_BLOCK="$(sed -n '/^# ── Step 4: Deploy/,/^# ── Step 4.5:/p' "$DELIVERY" | sed '$d')"
[ -n "$STEP4_BLOCK" ] || { echo "FAIL: could not extract Step 4 block"; exit 1; }

TMP="$(mktemp -d)"
HOLDER_PID=""
cleanup() {
  [ -n "$HOLDER_PID" ] && kill "$HOLDER_PID" 2>/dev/null || true
  # $TMP is this test's own mktemp dir; remove with plain rmdir-style cleanup of
  # known files only (no rm -rf: it would stall a pool agent on an approval).
  if [ -d "$TMP" ]; then command -v safe-clean >/dev/null 2>&1 && safe-clean "$TMP" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT

# A repo for the deploy to target. It never reaches fetch/merge in B1 (the lock
# is busy), and B2 uses its own failing command, so an empty repo is enough.
REPO="$TMP/repo"; mkdir -p "$REPO"; git -C "$REPO" init -q

export GC_CITY_PATH="$CITY_ROOT"
export GIT_REPO_MUTEX_BASE="$TMP/mutex"
export GIT_DEPLOY_PULL_MUTEX_WAIT_SEC=1
export GIT_DEPLOY_PULL_MUTEX_POLL_SEC=0.1

# run_step4 <deploy_cmd> — runs the real block once; sets BD_LOG, REACHED_AFTER.
run_step4() {
  DEPLOY_CMD="$1"
  BD_LOG="$TMP/bd.$RANDOM.log"; : > "$BD_LOG"
  RIG="whatsapp_automation"; STORY_ID="ga-test1"; STORY_STORE="$TMP/store"
  RUNTIME_DIR=""; DRY_RUN=0
  REACHED_AFTER=0
  log()  { :; }
  warn() { :; }
  err()  { :; }
  bd()   { echo "bd $*" >> "$BD_LOG"; return 0; }
  # `continue` inside the block needs a loop to leave: one iteration.
  for _once in 1; do
    eval "$STEP4_BLOCK"
    REACHED_AFTER=1
  done
}

# ── B1: the mutex is held by ANOTHER live process → deploy rc 75 ─────────────
# GIT_LOCK_HYGIENE_LIB/GIT_LOCK_RIG_ROOTS: source it as a lib (mutex functions
# only), exactly as git-deploy-pull.sh does — without them it runs its janitor.
GIT_LOCK_HYGIENE_LIB=1 GIT_LOCK_RIG_ROOTS="$REPO" \
  bash -c '. "$1"; git_mutex_acquire "$2" && sleep 30' _ "$GLH" "$REPO" &
HOLDER_PID=$!
# Wait until the holder really owns the lock (heartbeat written), max ~5 s.
for _i in $(seq 1 50); do
  ls "$GIT_REPO_MUTEX_BASE"/*/heartbeat >/dev/null 2>&1 && break
  sleep 0.1
done
ls "$GIT_REPO_MUTEX_BASE"/*/heartbeat >/dev/null 2>&1 \
  || { echo "FAIL: setup — the holder process never took the mutex"; exit 1; }

# Sanity: the deploy script really answers 75 under this contention, so B1
# measures the CALLER's reaction and not an accident of the setup.
set +e; "$DEPLOY_PULL" "$REPO" main >/dev/null 2>&1; _rc=$?; set -e
if [ "$_rc" -eq 75 ]; then ok "B0: git-deploy-pull.sh answers 75 while another process holds the mutex"
else nok "B0: git-deploy-pull.sh answers 75 under contention" "got rc=$_rc"; fi

run_step4 "\"$DEPLOY_PULL\" \"$REPO\" main"
if grep -q 'label add .*delivery:failed' "$BD_LOG"; then
  nok "B1: busy lock (rc 75) must NOT mark the story delivery:failed" "$(grep 'delivery:failed' "$BD_LOG" | head -1)"
else ok "B1a: busy lock does not add delivery:failed"; fi
if grep -q 'Delivery FAILED' "$BD_LOG"; then
  nok "B1: busy lock (rc 75) must NOT post the 'Delivery FAILED ... HALT' comment"
else ok "B1b: busy lock does not post the FAILED/HALT comment"; fi
if grep -q 'label remove .*delivery:running' "$BD_LOG"; then ok "B1c: delivery:running released so the next sweep re-picks the story"
else nok "B1c: delivery:running must be released on a busy lock" "bd calls: $(tr '\n' '|' < "$BD_LOG")"; fi

kill "$HOLDER_PID" 2>/dev/null || true; wait "$HOLDER_PID" 2>/dev/null || true; HOLDER_PID=""

# ── B2: a genuine failure still fails ────────────────────────────────────────
run_step4 "echo 'fatal: diverged' >&2; exit 1"
if grep -q 'label add .*delivery:failed' "$BD_LOG"; then ok "B2a: a real deploy failure still adds delivery:failed"
else nok "B2a: a real deploy failure must still add delivery:failed" "bd calls: $(tr '\n' '|' < "$BD_LOG")"; fi
if grep -q 'Delivery FAILED' "$BD_LOG"; then ok "B2b: a real deploy failure still posts the FAILED comment"
else nok "B2b: a real deploy failure must still post the FAILED comment"; fi

echo "story-delivery-deploy-busy-transient: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
