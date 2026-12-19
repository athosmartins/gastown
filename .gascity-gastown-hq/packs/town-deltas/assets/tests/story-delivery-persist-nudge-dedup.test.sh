#!/usr/bin/env bash
# story-delivery-persist-nudge-dedup.test.sh — regression test for ga-e883p2c
# (extracts the real Step 5b block from story-delivery.sh, no duplication —
# same technique as story-delivery-halt-fingerprint-dedup.test.sh and the
# other story-delivery-*.test.sh files).
#
# THE BUG: while the rig-wide daemon-refresh verdict stays
# NEEDS_GUARDED_RESTART, EVERY story released past it (the three "persists for
# rig" branches of Step 5b: own merge structurally inert, released on the
# bead-scoped re-probe, released on the re-probe with a wide-window overlap)
# sent the Mayor the same session nudge — "Daemon refresh
# NEEDS_GUARDED_RESTART persists for rig whatsapp_automation — NOT attributed
# to <bead>" — carrying the SAME list. Measured 19/12 00:30–09:30: 9 alerts
# with ~30 daemons CLOSURE-ONLY/SEM EVIDÊNCIA + 2 TRAVA HUMANA SEM EVIDÊNCIA
# and no new OWN-FILE-CHANGED in between; each one cost the Mayor a manual
# read for nothing. The HALT path already dedups by fingerprint
# (wa-xokje, story-delivery-halt-fingerprint-dedup.test.sh) but those nudges
# are a different path and were never covered.
#
# THE FIX (what this file pins): alert only when the ACTIONABLE set changes.
# Actionable = the guarded daemons that are NOT cosmetic, where cosmetic means
# CLOSURE-ONLY (or locked-cosmetic) AND SEM EVIDÊNCIA DE SÍMBOLO AND in none of
# OWN-FILE-CHANGED / SYMBOL-CONFIRMED / NÃO CALCULADO (deploy doctrine already
# classes that as cosmetic). The dedup key is per RIG (the verdict is rig-wide;
# which story happened to close the window is irrelevant) and lives at
# .gc/runtime/daemon-refresh-baseline/nudge-fingerprint/<rig>.txt (line 1 =
# key, line 2 = epoch of the last announcement), mirroring halt-fingerprint/.
#
# Phases (ONE shared city, because the fingerprint file persists across calls
# exactly as it does across real 5-minute sweeps). "nudges" = Mayor nudges
# whose text says "persists for rig".
#   A  pure cosmetic list (closure-only + locked-cosmetic), twice → 0 nudges.
#   B  the same list plus ONE OWN-FILE-CHANGED label → 1 nudge; the SAME list
#      again (another story) → 0.   ("the same list twice produces 1 alert")
#   C  same list reached by the other two branches (inert / wide overlap) → 0.
#   D  cosmetic churn only (another closure-only label appears) → 0.
#   E  a new OWN label → 1.   F  a label becomes SYMBOL-CONFIRMED → 1.
#   G  a new NÃO CALCULADO → 1.   H  unchanged again → 0.
#   I  interval elapsed (stored epoch backdated) → 1 reminder, then 0 again.
#   J  the actionable set empties (everything cosmetic) → 0 AND the record is
#      cleared, so the same set coming back later is announced again → 1.

# No `pipefail` at file level (ga-uel7sb): assertions below are `X | grep ...`
# -style pipes, and under pipefail an early-exiting reader can SIGPIPE the
# writer mid-write, turning a PASSING assertion into a false FAIL under load.
# The block under test still runs WITH pipefail (see run_block), as in
# production.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"
# Deliberately HUGE relative to any run (ga-q29hsf): "suppressed" must hold
# however slow the machine is. Phase I reaches the "interval elapsed" side by
# backdating the stored epoch, never by waiting.
export NUDGE_FP_REMINDER_INTERVAL_S=3600

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

BLOCK="$(sed -n '/Step 5b: Daemon freshness refresh/,/# ── Step 6: Run prod test/p' "$DELIVERY" | sed '$d')"
[ -n "$BLOCK" ] || { echo "FAIL: could not extract Step 5b block"; exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
GC_CITY="$T/city"
mkdir -p "$GC_CITY/packs/town-deltas/assets"

RIG_NAME="whatsapp_automation"
MARKER_ABS="$GC_CITY/.gc/runtime/daemon-refresh-baseline/$RIG_NAME.sha"
FP_ABS="$GC_CITY/.gc/runtime/daemon-refresh-baseline/nudge-fingerprint/$RIG_NAME.txt"

# C0 → C1 (production file lib/foo.py) → C2 (tests-only file).
REPO="$T/runtime"
git init -q "$REPO"
git -C "$REPO" config user.email t@t.local
git -C "$REPO" config user.name t
mkdir -p "$REPO/lib" "$REPO/tests"
echo base > "$REPO/base.txt"; git -C "$REPO" add -A; git -C "$REPO" commit -q -m C0
SHA_C0="$(git -C "$REPO" rev-parse HEAD)"
echo prod > "$REPO/lib/foo.py"; git -C "$REPO" add -A; git -C "$REPO" commit -q -m C1
SHA_C1="$(git -C "$REPO" rev-parse HEAD)"
echo test > "$REPO/tests/test_bar.py"; git -C "$REPO" add -A; git -C "$REPO" commit -q -m C2
SHA_C2="$(git -C "$REPO" rev-parse HEAD)"

# The wide-window answer the stub gives (set per phase). Every classification
# line is printed, even empty — what a current helper does. GUARDED is the
# union of the classes.
S_OWN=""; S_CLOS=""; S_CONF=""; S_NOEV=""; S_NOTC=""; S_LOCK=""; S_GUARDED=""; S_NARROW=""
write_stub() {
  cat > "$GC_CITY/packs/town-deltas/assets/daemon-refresh.sh" <<EOF
if [ "\$DRY_RUN" = "1" ]; then
  echo "VERDICT=OK"
  echo "AFFECTED=$S_NARROW"
  echo "AFFECTED_NOT_RUNNING="
  echo "RESTARTED="
  echo "FRESH_FAIL="
  echo "GUARDED="
  echo "REASON=dry-run per-bead probe"
  echo "ALL_LABELS="
  exit 0
fi
echo "VERDICT=NEEDS_GUARDED_RESTART"
echo "AFFECTED=$S_GUARDED"
echo "AFFECTED_NOT_RUNNING="
echo "RESTARTED="
echo "FRESH_FAIL="
echo "GUARDED=$S_GUARDED"
echo "GUARDED_OWN=$S_OWN"
echo "GUARDED_CLOSURE_ONLY=$S_CLOS"
echo "GUARDED_SYMBOL_CONFIRMED=$S_CONF"
echo "GUARDED_SYMBOL_NO_EVIDENCE=$S_NOEV"
echo "GUARDED_SYMBOL_NOT_COMPUTED=$S_NOTC"
echo "GUARDED_LOCKED_COSMETIC=$S_LOCK"
echo "REASON=sensitive hot-path daemon(s) need a guarded restart"
echo "ALL_LABELS=$S_GUARDED"
exit 1
EOF
}

# set_list <own> <closure-only> <confirmed> <notcomputed> <locked-cosmetic>
# Builds the stub's lists the way the helper does: every closure-only and
# locked-cosmetic label is also SEM EVIDÊNCIA; GUARDED is the union.
set_list() {
  S_OWN="$1"; S_CLOS="$2"; S_CONF="$3"; S_NOTC="$4"; S_LOCK="$5"
  S_NOEV="$S_CLOS $S_LOCK"
  S_GUARDED="$(echo "$S_OWN $S_CLOS $S_CONF $S_NOTC $S_LOCK" | tr -s ' ' | sed 's/^ //; s/ $//')"
  S_NOEV="$(echo "$S_NOEV" | tr -s ' ' | sed 's/^ //; s/ $//')"
  write_stub
}

# run_block <story_id> <mode> — mode:
#   unattrib : own merge C0..C1 reaches new-daemon, not in the wide list; the
#              bead-scoped re-probe is clean → "NOT attributed to" branch.
#   overlap  : same, but the merge reaches own-a, which the wide list ALSO
#              flags → "released on its own evidence … wide window flags" branch.
#   inert    : own delta C1..C2 is tests-only → "NOT caused by … " branch.
# Sets RUN_RC, GC_CALLS, LOG_OUT, NUDGES (Mayor "persists for rig" nudges).
run_block() {
  local story_id="$1" mode="$2"
  local tag="${story_id}.$$.${RANDOM}"
  LOG_FILE="$T/log.$tag.log"; BD_LOG="$T/bd.$tag.log"; GC_LOG="$T/gc.$tag.log"
  : > "$LOG_FILE"; : > "$BD_LOG"; : > "$GC_LOG"
  bd()   { echo "bd $*" >> "$BD_LOG"; }
  gc()   { echo "gc $*" >> "$GC_LOG"; }
  log()  { echo "$*" >> "$LOG_FILE"; }
  warn() { echo "WARN: $*" >> "$LOG_FILE"; }
  err()  { echo "ERR: $*" >> "$LOG_FILE"; }
  export -f bd gc log warn err 2>/dev/null || true

  local RIG="$RIG_NAME"
  local RUNTIME_DIR="$REPO"
  local DEPLOY_EPOCH=1 DRY_RUN=0
  local STORY_ID="$story_id"
  local STORY='{"assignee":"crew/tester","created_by":"tester"}'
  local STORY_STORE="$GC_CITY"
  local PRE_DEPLOY_SHA POST_DEPLOY_SHA MERGE_SHA MERGE_PRE_MAIN
  case "$mode" in
    unattrib) PRE_DEPLOY_SHA="$SHA_C0"; POST_DEPLOY_SHA="$SHA_C1"; MERGE_SHA="$SHA_C1"; MERGE_PRE_MAIN="$SHA_C0"
              S_NARROW="com.test.new-daemon" ;;
    overlap)  PRE_DEPLOY_SHA="$SHA_C0"; POST_DEPLOY_SHA="$SHA_C1"; MERGE_SHA="$SHA_C1"; MERGE_PRE_MAIN="$SHA_C0"
              S_NARROW="com.test.own-a" ;;
    inert)    PRE_DEPLOY_SHA="$SHA_C1"; POST_DEPLOY_SHA="$SHA_C2"; MERGE_SHA="$SHA_C2"; MERGE_PRE_MAIN="$SHA_C1"
              S_NARROW="com.test.new-daemon" ;;
    *) echo "run_block: unknown mode '$mode'" >&2; exit 1 ;;
  esac
  write_stub
  # Same widened baseline every call (the unattributed branch advances it).
  mkdir -p "$(dirname "$MARKER_ABS")"
  printf '%s\n' "$SHA_C0" > "$MARKER_ABS"
  get_runbook_field() { echo ""; }

  ( set -o pipefail; for _t in _once; do eval "$BLOCK"; done ) >/dev/null 2>&1
  RUN_RC=$?
  LOG_OUT="$(cat "$LOG_FILE" 2>/dev/null || true)"
  GC_CALLS="$(cat "$GC_LOG" 2>/dev/null || true)"
  NUDGES="$(echo "$GC_CALLS" | grep -c 'session nudge mayor.*persists for rig' || true)"
}

# expect <label> <want-nudges> — asserts the last run's Mayor "persists" nudge count.
expect() {
  [ "$RUN_RC" -eq 0 ] || { nok "$1 block ran clean" "rc=$RUN_RC log=[$LOG_OUT]"; return; }
  if [ "$NUDGES" = "$2" ]; then
    ok "$1 → $2 Mayor nudge(s)"
  else
    nok "$1 → want $2 Mayor nudge(s), got $NUDGES" "$GC_CALLS"
  fi
}

# backdate_fp — rewinds the stored "last announced" epoch (line 2) to twice the
# reminder interval ago, leaving the key (line 1) alone: stands in for "that
# much real time passed" without a sleep. Records a FAIL and returns 1 when
# there is nothing to rewind, so a vacuous setup cannot pass silently.
backdate_fp() {
  local key ts
  key="$(sed -n '1p' "$FP_ABS" 2>/dev/null || true)"
  if [ -z "$key" ]; then
    nok "backdate_fp: no nudge fingerprint recorded" "$FP_ABS"
    return 1
  fi
  ts=$(( $(date +%s) - 2 * NUDGE_FP_REMINDER_INTERVAL_S ))
  printf '%s\n%s\n' "$key" "$ts" > "$FP_ABS"
}

COSMETIC_CLOS="com.test.c1 com.test.c2 com.test.c3"
COSMETIC_LOCK="com.test.l1 com.test.l2"

# ── A: pure cosmetic list (the bead's 19/12 shape minus the OWN label) ────────
set_list "" "$COSMETIC_CLOS" "" "" "$COSMETIC_LOCK"
run_block ga-a1 unattrib; expect "A1 pure closure-only/locked-cosmetic list, first time" 0
run_block ga-a2 unattrib; expect "A2 same pure-cosmetic list again" 0

# ── B: one OWN-FILE-CHANGED label → the first one announces, the repeat is silent
set_list "com.test.own-a" "$COSMETIC_CLOS" "" "" "$COSMETIC_LOCK"
run_block ga-b1 unattrib; expect "B1 actionable list (one OWN label), first time" 1
run_block ga-b2 unattrib; expect "B2 the SAME list again, another story (same list twice = 1 alert)" 0

# ── C: the same list through the other two "persists" branches ────────────────
run_block ga-c1 overlap;  expect "C1 same list via the wide-overlap branch" 0
run_block ga-c2 inert;    expect "C2 same list via the structurally-inert branch" 0

# ── D: cosmetic churn only → still nothing new for the Mayor ──────────────────
set_list "com.test.own-a" "$COSMETIC_CLOS com.test.c4 com.test.c5" "" "" "$COSMETIC_LOCK com.test.l3"
run_block ga-d1 unattrib; expect "D1 more closure-only/locked-cosmetic labels, actionable set unchanged" 0

# ── E: a new OWN-FILE-CHANGED label ───────────────────────────────────────────
set_list "com.test.own-a com.test.own-b" "$COSMETIC_CLOS" "" "" "$COSMETIC_LOCK"
run_block ga-e1 unattrib; expect "E1 a new OWN-FILE-CHANGED label appears" 1
run_block ga-e2 unattrib; expect "E2 unchanged afterwards" 0

# ── F: a closure-only label becomes SYMBOL-CONFIRMED ──────────────────────────
set_list "com.test.own-a com.test.own-b" "com.test.c1 com.test.c2" "com.test.c3" "" "$COSMETIC_LOCK"
run_block ga-f1 unattrib; expect "F1 a daemon becomes SYMBOL-CONFIRMED" 1

# ── G: a NÃO CALCULADO appears ────────────────────────────────────────────────
set_list "com.test.own-a com.test.own-b" "com.test.c1 com.test.c2" "com.test.c3" "com.test.nc1" "$COSMETIC_LOCK"
run_block ga-g1 unattrib; expect "G1 a new NÃO CALCULADO appears" 1

# ── H: unchanged ──────────────────────────────────────────────────────────────
run_block ga-h1 unattrib; expect "H1 unchanged since G1" 0
run_block ga-h2 inert;    expect "H2 unchanged since G1, other branch" 0

# ── I: spaced reminder, then silent again (dedup is not a permanent mute) ─────
if backdate_fp; then
  run_block ga-i1 unattrib; expect "I1 interval elapsed, same list → one reminder" 1
fi
run_block ga-i2 unattrib; expect "I2 right after the reminder, unchanged" 0

# ── J: actionable set empties → silent, record cleared, recurrence announced ──
set_list "" "$COSMETIC_CLOS" "" "" "$COSMETIC_LOCK"
run_block ga-j1 unattrib; expect "J1 everything left is cosmetic" 0
set_list "com.test.own-a com.test.own-b" "com.test.c1 com.test.c2" "com.test.c3" "com.test.nc1" "$COSMETIC_LOCK"
run_block ga-j2 unattrib; expect "J2 the earlier actionable set comes back after a cosmetic-only stretch" 1

echo ""
echo "story-delivery persist-nudge dedup tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
