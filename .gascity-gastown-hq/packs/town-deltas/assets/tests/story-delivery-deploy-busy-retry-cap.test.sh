#!/usr/bin/env bash
# story-delivery-deploy-busy-retry-cap.test.sh — companion to
# story-delivery-deploy-busy-transient.test.sh (ga-tzqm79m): the counter and the
# cap that keep a busy deploy lock from being either a hard failure (the bug) or
# an endless silent retry (a lock that is really stuck).
#
# Extracts the REAL Step 4 block from story-delivery.sh and drives it with a
# stubbed deploy command and a stubbed `bd` (logs every call):
#
#   C1 FIRST_DEFER  — rc 75 from git-deploy-pull.sh, no counter yet: adds
#                     delivery:deploy-busy-retry:1, releases delivery:running,
#                     posts ONE "Deploy deferred" comment, no delivery:failed.
#   C2 MID_DEFER    — already at retry:2: swaps the counter to 3, releases
#                     delivery:running, NO new comment (no sweep-by-sweep spam).
#   C3 CAP_TRIP     — already at the cap: falls to the loud failure
#                     (delivery:failed + FAILED comment naming the stuck lock),
#                     and clears the counter so a human retry starts at 0.
#   C4 OTHER_CMD    — rc 75 from a deploy_cmd that does NOT call
#                     git-deploy-pull.sh: 75 means nothing there → real failure.
#   C5 DEPLOY_OK    — deploy succeeds with a counter present: counter cleared.
#   C6 COUNTER_FAIL — the counter label cannot be written: do NOT defer (an
#                     unrecorded deferral could loop forever) → loud failure.
#   C7 BAD_LABEL    — non-numeric counter label: unreadable ≠ empty → loud
#                     failure, never an endless deferral.
#   C8 MULTI_LABEL  — more than one counter label: the largest wins.
#
# No `pipefail` at file level (ga-uel7sb) — see the sibling test.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; if [ -n "${2:-}" ]; then echo "         $2"; fi; return 0; }

STEP4_BLOCK="$(sed -n '/^# ── Step 4: Deploy/,/^# ── Step 4.5:/p' "$DELIVERY" | sed '$d')"
[ -n "$STEP4_BLOCK" ] || { echo "FAIL: could not extract Step 4 block"; exit 1; }

TMP="$(mktemp -d)"
trap 'command -v safe-clean >/dev/null 2>&1 && safe-clean "$TMP" >/dev/null 2>&1 || true' EXIT

# run_step4 <deploy_cmd> <story_labels_csv> [fail_counter_add=0]
run_step4() {
  DEPLOY_CMD="$1"; STORY_LABELS="${2:-}"; BD_FAIL_COUNTER_ADD="${3:-0}"
  BD_LOG="$TMP/bd.$RANDOM.log"; : > "$BD_LOG"
  RIG="whatsapp_automation"; STORY_ID="ga-test2"; STORY_STORE="$TMP/store"
  RUNTIME_DIR=""; DRY_RUN=0
  REACHED_AFTER=0
  log()  { :; }
  warn() { :; }
  err()  { :; }
  bd() {
    echo "bd $*" >> "$BD_LOG"
    if [ "$BD_FAIL_COUNTER_ADD" = "1" ]; then
      case "$*" in *"label add"*"delivery:deploy-busy-retry:"*) return 1 ;; esac
    fi
    return 0
  }
  for _once in 1; do
    eval "$STEP4_BLOCK"
    REACHED_AFTER=1
  done
}

has()  { grep -q -- "$1" "$BD_LOG"; }
calls() { tr '\n' '|' < "$BD_LOG"; }

BUSY_CMD=': git-deploy-pull.sh /repo main; echo "could not acquire deploy mutex" >&2; exit 75'

# C1
run_step4 "$BUSY_CMD" "gate:passed,delivery:running"
{ has 'label add .*delivery:deploy-busy-retry:1 ' && ! has 'delivery:failed' \
    && has 'label remove .*delivery:running' && has 'Deploy deferred' && [ "$REACHED_AFTER" = 0 ]; } \
  && ok "C1: first busy lock → retry:1, running released, one comment, no failed" \
  || nok "C1: first busy lock deferral" "bd calls: $(calls)"

# C2
run_step4 "$BUSY_CMD" "gate:passed,delivery:running,delivery:deploy-busy-retry:2"
{ has 'label add .*delivery:deploy-busy-retry:3 ' && has 'label remove .*delivery:deploy-busy-retry:2 ' \
    && has 'label remove .*delivery:running' && ! has 'delivery:failed' && ! has 'Deploy deferred' \
    && [ "$REACHED_AFTER" = 0 ]; } \
  && ok "C2: mid streak → counter 2→3, running released, no new comment" \
  || nok "C2: mid-streak deferral" "bd calls: $(calls)"

# C3 (default cap is 6)
run_step4 "$BUSY_CMD" "gate:passed,delivery:running,delivery:deploy-busy-retry:6"
{ has 'label add .*delivery:failed' && has 'Delivery FAILED' && has 'looks stuck' \
    && has 'label remove .*delivery:deploy-busy-retry:6 ' && ! has 'label add .*delivery:deploy-busy-retry:'; } \
  && ok "C3: cap reached → loud failure naming the stuck lock, counter cleared" \
  || nok "C3: cap trip" "bd calls: $(calls)"

# C3b: the cap is configurable and an invalid value falls back to 6
DELIVERY_DEPLOY_BUSY_MAX_RETRIES=2 run_step4 "$BUSY_CMD" "gate:passed,delivery:running,delivery:deploy-busy-retry:2"
{ has 'label add .*delivery:failed' && has 'looks stuck'; } \
  && ok "C3b: DELIVERY_DEPLOY_BUSY_MAX_RETRIES=2 trips at 2" \
  || nok "C3b: configurable cap" "bd calls: $(calls)"
DELIVERY_DEPLOY_BUSY_MAX_RETRIES=abc run_step4 "$BUSY_CMD" "gate:passed,delivery:running,delivery:deploy-busy-retry:2"
{ has 'label add .*delivery:deploy-busy-retry:3 ' && ! has 'delivery:failed'; } \
  && ok "C3c: invalid cap value falls back to 6 (still deferring at 2)" \
  || nok "C3c: invalid cap fallback" "bd calls: $(calls)"

# C4
run_step4 'exit 75' "gate:passed,delivery:running"
{ has 'label add .*delivery:failed' && has 'Delivery FAILED' && ! has 'deploy-busy-retry'; } \
  && ok "C4: rc 75 from a deploy_cmd without git-deploy-pull.sh is a real failure" \
  || nok "C4: rc 75 outside git-deploy-pull.sh" "bd calls: $(calls)"

# C5
run_step4 'true' "gate:passed,delivery:running,delivery:deploy-busy-retry:3"
{ has 'label remove .*delivery:deploy-busy-retry:3 ' && ! has 'delivery:failed' && [ "$REACHED_AFTER" = 1 ]; } \
  && ok "C5: deploy OK clears the busy counter and proceeds" \
  || nok "C5: counter cleanup on success" "bd calls: $(calls)"

# C6
run_step4 "$BUSY_CMD" "gate:passed,delivery:running" 1
{ has 'label add .*delivery:failed' && has 'Delivery FAILED'; } \
  && ok "C6: counter not writable → no silent deferral, loud failure instead" \
  || nok "C6: unrecorded deferral must not happen" "bd calls: $(calls)"

# C7
run_step4 "$BUSY_CMD" "gate:passed,delivery:running,delivery:deploy-busy-retry:abc"
{ has 'label add .*delivery:failed' && has 'Delivery FAILED' && ! has 'label add .*delivery:deploy-busy-retry:'; } \
  && ok "C7: unreadable counter label → loud failure, not an endless deferral" \
  || nok "C7: garbled counter label" "bd calls: $(calls)"

# C8
run_step4 "$BUSY_CMD" "gate:passed,delivery:running,delivery:deploy-busy-retry:1,delivery:deploy-busy-retry:4"
{ has 'label add .*delivery:deploy-busy-retry:5 ' && has 'label remove .*delivery:deploy-busy-retry:4 ' && ! has 'delivery:failed'; } \
  && ok "C8: two counter labels → the larger one drives the count (4→5)" \
  || nok "C8: multiple counter labels" "bd calls: $(calls)"

echo "story-delivery-deploy-busy-retry-cap: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
