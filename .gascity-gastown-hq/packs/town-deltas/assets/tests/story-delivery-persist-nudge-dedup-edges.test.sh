#!/usr/bin/env bash
# story-delivery-persist-nudge-dedup-edges.test.sh — edge cases of the ga-e883p2c
# "persists for rig" Mayor-nudge dedup (persist_nudge_gate in story-delivery.sh
# Step 5b). The main sequence (same list twice → 1 alert, new OWN / SYMBOL-
# CONFIRMED / NÃO CALCULADO re-alert, reminder, cosmetic-only silence) is pinned
# by story-delivery-persist-nudge-dedup.test.sh, which is repro-locked; this file
# holds the cases that must keep failing SAFE:
#   X1  an older helper (no classification lines) → nothing is excused: the first
#       release nudges, the identical list is then deduped, a new label nudges.
#   X2  a truncated helper (the line that follows NÃO CALCULADO is missing) →
#       same fail-closed behaviour even though the other lines name the labels
#       cosmetic.
#   X3  a verdict other than NEEDS_GUARDED_RESTART is never deduped.
#   X4  the dedup state cannot be created → the nudge still goes out, with a warn.
#   X5  the rig is clean again (VERDICT=OK) → the record is dropped, so the same
#       actionable set recurring afterwards is announced.
#   X6  a suppressed nudge does not touch the rest of the release: the rig-wide
#       baseline marker still advances (ga-49fwiw invariant c).
#   X7  the key is per rig: another rig with the same list is announced.
#   X8  the announced nudge says what is actionable; a non-numeric interval falls
#       back to the default instead of breaking the comparison.
#   X9  `gc session nudge` exits non-zero → the Mayor was NOT told, so nothing is
#       recorded and the next release announces again (gate FAIL 14:07: the record
#       used to be written before the send, so a lost nudge silenced the set).
#   X10 a failed announcement of a NEW set also drops the record of the previous
#       set: that set coming back is announced, not matched against stale state.
#   X11 the default unchanged-set window is 2h (enqueue is not delivery, so the
#       reminder doubles as the retry): 1h old → deduped, 3h old → announced.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"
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
BASE_DIR="$GC_CITY/.gc/runtime/daemon-refresh-baseline"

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

# What the stub prints for the wide window. S_FORM picks the shape:
#   full      every classification line (a current helper)
#   legacy    none of them (an older helper)
#   truncated all but GUARDED_LOCKED_COSMETIC (cut off mid-print)
S_FORM="full"; S_VERDICT="NEEDS_GUARDED_RESTART"
S_OWN=""; S_CLOS=""; S_CONF=""; S_NOEV=""; S_NOTC=""; S_LOCK=""; S_GUARDED=""
write_stub() {
  local lines=""
  case "$S_FORM" in
    full|truncated)
      lines="echo \"GUARDED_OWN=$S_OWN\"
echo \"GUARDED_CLOSURE_ONLY=$S_CLOS\"
echo \"GUARDED_SYMBOL_CONFIRMED=$S_CONF\"
echo \"GUARDED_SYMBOL_NO_EVIDENCE=$S_NOEV\"
echo \"GUARDED_SYMBOL_NOT_COMPUTED=$S_NOTC\""
      [ "$S_FORM" = "full" ] && lines="$lines
echo \"GUARDED_LOCKED_COSMETIC=$S_LOCK\"" ;;
  esac
  local rc=1
  [ "$S_VERDICT" = "OK" ] && rc=0
  cat > "$GC_CITY/packs/town-deltas/assets/daemon-refresh.sh" <<EOF
if [ "\$DRY_RUN" = "1" ]; then
  echo "VERDICT=OK"; echo "AFFECTED=com.test.new-daemon"; echo "AFFECTED_NOT_RUNNING="
  echo "RESTARTED="; echo "FRESH_FAIL="; echo "GUARDED="; echo "REASON=dry-run per-bead probe"
  echo "ALL_LABELS="
  exit 0
fi
echo "VERDICT=$S_VERDICT"
echo "AFFECTED=$S_GUARDED"
echo "AFFECTED_NOT_RUNNING="
echo "RESTARTED="
echo "FRESH_FAIL="
echo "GUARDED=$S_GUARDED"
$lines
echo "REASON=sensitive hot-path daemon(s) need a guarded restart"
echo "ALL_LABELS=$S_GUARDED"
exit $rc
EOF
}

# set_list <own> <closure-only> <confirmed> <notcomputed> <locked-cosmetic>
set_list() {
  S_OWN="$1"; S_CLOS="$2"; S_CONF="$3"; S_NOTC="$4"; S_LOCK="$5"
  S_NOEV="$(echo "$S_CLOS $S_LOCK" | tr -s ' ' | sed 's/^ //; s/ $//')"
  S_GUARDED="$(echo "$S_OWN $S_CLOS $S_CONF $S_NOTC $S_LOCK" | tr -s ' ' | sed 's/^ //; s/ $//')"
  write_stub
}

# run_block <story_id> <mode> [rig] — see the main test for the modes.
# Sets RUN_RC, GC_CALLS, LOG_OUT, NUDGES, MARKER_AFTER.
run_block() {
  local story_id="$1" mode="$2" rig="${3:-whatsapp_automation}"
  local tag="${story_id}.$$.${RANDOM}"
  LOG_FILE="$T/log.$tag.log"; BD_LOG="$T/bd.$tag.log"; GC_LOG="$T/gc.$tag.log"
  : > "$LOG_FILE"; : > "$BD_LOG"; : > "$GC_LOG"
  bd()   { echo "bd $*" >> "$BD_LOG"; }
  gc()   { echo "gc $*" >> "$GC_LOG"; return "${GC_STUB_RC:-0}"; }
  log()  { echo "$*" >> "$LOG_FILE"; }
  warn() { echo "WARN: $*" >> "$LOG_FILE"; }
  err()  { echo "ERR: $*" >> "$LOG_FILE"; }
  export -f bd gc log warn err 2>/dev/null || true

  local RIG="$rig"
  local RUNTIME_DIR="$REPO"
  local DEPLOY_EPOCH=1 DRY_RUN=0
  local STORY_ID="$story_id"
  local STORY='{"assignee":"crew/tester","created_by":"tester"}'
  local STORY_STORE="$GC_CITY"
  local PRE_DEPLOY_SHA POST_DEPLOY_SHA MERGE_SHA MERGE_PRE_MAIN
  case "$mode" in
    unattrib) PRE_DEPLOY_SHA="$SHA_C0"; POST_DEPLOY_SHA="$SHA_C1"; MERGE_SHA="$SHA_C1"; MERGE_PRE_MAIN="$SHA_C0" ;;
    inert)    PRE_DEPLOY_SHA="$SHA_C1"; POST_DEPLOY_SHA="$SHA_C2"; MERGE_SHA="$SHA_C2"; MERGE_PRE_MAIN="$SHA_C1" ;;
    *) echo "run_block: unknown mode '$mode'" >&2; exit 1 ;;
  esac
  MARKER_ABS="$BASE_DIR/$rig.sha"
  mkdir -p "$BASE_DIR"
  printf '%s\n' "$SHA_C0" > "$MARKER_ABS"
  get_runbook_field() { echo ""; }

  ( set -o pipefail; for _t in _once; do eval "$BLOCK"; done ) >/dev/null 2>&1
  RUN_RC=$?
  LOG_OUT="$(cat "$LOG_FILE" 2>/dev/null || true)"
  GC_CALLS="$(cat "$GC_LOG" 2>/dev/null || true)"
  NUDGES="$(echo "$GC_CALLS" | grep -c 'session nudge mayor.*persists for rig' || true)"
  MARKER_AFTER="$(cat "$MARKER_ABS" 2>/dev/null || true)"
}

expect() {
  [ "$RUN_RC" -eq 0 ] || { nok "$1 block ran clean" "rc=$RUN_RC log=[$LOG_OUT]"; return; }
  if [ "$NUDGES" = "$2" ]; then ok "$1 → $2 Mayor nudge(s)"; else nok "$1 → want $2 Mayor nudge(s), got $NUDGES" "$GC_CALLS"; fi
}

reset_state() { rm -rf "$BASE_DIR/nudge-fingerprint"; }

CLOS="com.test.c1 com.test.c2"
LOCK="com.test.l1"

# ── X1: older helper — no classification lines ───────────────────────────────
S_FORM="legacy"
set_list "" "$CLOS" "" "" "$LOCK"
run_block ga-x1a unattrib; expect "X1a legacy helper, labels that would be cosmetic are NOT excused" 1
run_block ga-x1b unattrib; expect "X1b legacy helper, identical list is still deduped" 0
set_list "" "$CLOS com.test.c9" "" "" "$LOCK"
run_block ga-x1c unattrib; expect "X1c legacy helper, a new label re-announces" 1

# ── X2: truncated helper — GUARDED_LOCKED_COSMETIC (the line after the last) missing
reset_state
S_FORM="truncated"
set_list "" "$CLOS" "" "" "$LOCK"
run_block ga-x2a unattrib; expect "X2a truncated helper output is not read as 'all cosmetic'" 1
S_FORM="full"

# ── X3: a verdict other than NEEDS_GUARDED_RESTART (or no list) is never deduped.
# Those verdicts do not reach the "persists" sites through the block (a
# JOB_NOT_INSTALLED halts instead, with its own dedup), so the guard is exercised
# on the function itself, cut out of the script by its own markers.
GATE_SRC="$(sed -n '/^      persist_nudge_gate() {/,/^      }$/p' "$DELIVERY")"
if [ -z "$GATE_SRC" ]; then
  nok "X3 could not extract persist_nudge_gate"
else
  X3_OUT="$( (
    GC_CITY="$T/city3"; RIG="whatsapp_automation"; STORY_ID="ga-x3"; REFRESH_OUT=""
    log() { :; }; warn() { :; }
    eval "$GATE_SRC"
    REFRESH_VERDICT="JOB_NOT_INSTALLED"; REFRESH_GUARDED="com.test.a"
    persist_nudge_gate; a=$?; persist_nudge_gate; b=$?
    REFRESH_VERDICT="NEEDS_GUARDED_RESTART"; REFRESH_GUARDED=""
    persist_nudge_gate; c=$?; persist_nudge_gate; d=$?
    echo "$a$b$c$d"
    [ ! -e "$GC_CITY/.gc/runtime/daemon-refresh-baseline/nudge-fingerprint" ] && echo nostate
  ) 2>&1 )"
  [ "$X3_OUT" = "0000
nostate" ] && ok "X3 other verdict / empty GUARDED → always send, and no state is written" \
    || nok "X3 gate guard" "got [$X3_OUT]"
fi

# ── X4: state dir cannot be created → fail open, with a warn ─────────────────
reset_state
mkdir -p "$BASE_DIR"; : > "$BASE_DIR/nudge-fingerprint"   # a FILE where the dir must go
set_list "com.test.own-a" "$CLOS" "" "" "$LOCK"
run_block ga-x4a unattrib; expect "X4a state dir not creatable: nudge still sent" 1
echo "$LOG_OUT" | grep -q "WARN: could not create nudge-fingerprint dir" \
  && ok "X4a the failure is warned about" || nok "X4a missing warn" "$LOG_OUT"
run_block ga-x4b unattrib; expect "X4b still not creatable: nudge sent again (never silent on failure)" 1
rm -f "$BASE_DIR/nudge-fingerprint"

# ── X5: rig clean (VERDICT=OK) drops the record ──────────────────────────────
reset_state
set_list "com.test.own-a" "$CLOS" "" "" "$LOCK"
run_block ga-x5a unattrib; expect "X5a actionable set announced" 1
run_block ga-x5b unattrib; expect "X5b same set deduped" 0
S_VERDICT="OK"; write_stub
run_block ga-x5c unattrib
[ ! -e "$BASE_DIR/nudge-fingerprint/whatsapp_automation.txt" ] \
  && ok "X5c VERDICT=OK removed the nudge record" || nok "X5c record still there" "$(cat "$BASE_DIR/nudge-fingerprint/whatsapp_automation.txt" 2>/dev/null)"
S_VERDICT="NEEDS_GUARDED_RESTART"; write_stub
run_block ga-x5d unattrib; expect "X5d the same set after a clean stretch is announced again" 1

# ── X6: a suppressed nudge leaves the marker advance alone ───────────────────
run_block ga-x6a unattrib; expect "X6a (precondition) same set, suppressed" 0
[ "$MARKER_AFTER" = "$SHA_C1" ] \
  && ok "X6a baseline marker still advanced to POST_DEPLOY_SHA although the Mayor was not nudged" \
  || nok "X6a marker not advanced" "got '$MARKER_AFTER' want '$SHA_C1'"

# ── X7: the key is per rig ───────────────────────────────────────────────────
run_block ga-x7a unattrib other_rig; expect "X7a another rig, same list: announced (key is per rig)" 1
run_block ga-x7b unattrib other_rig; expect "X7b that rig, again: deduped" 0
run_block ga-x7c unattrib;           expect "X7c the first rig is still deduped on its own record" 0

# ── X8: the nudge says what is actionable; a bad interval does not break it ──
reset_state
set_list "com.test.own-a" "$CLOS" "" "" "$LOCK"
run_block ga-x8a unattrib
echo "$GC_CALLS" | grep -q 'Actionable now (OWN-FILE-CHANGED / SYMBOL-CONFIRMED / NÃO CALCULADO / unclassified): \[com.test.own-a\]' \
  && ok "X8a the announced nudge names the actionable set" || nok "X8a no actionable suffix" "$GC_CALLS"
NUDGE_FP_REMINDER_INTERVAL_S=abc
run_block ga-x8b unattrib; expect "X8b non-numeric interval falls back to the default: still deduped" 0
export NUDGE_FP_REMINDER_INTERVAL_S=3600

FP_FILE="$BASE_DIR/nudge-fingerprint/whatsapp_automation.txt"
# age_fp <seconds> — rewrite the record's timestamp (line 2) to <seconds> ago.
age_fp() {
  [ -f "$FP_FILE" ] || { nok "age_fp: no record at $FP_FILE"; return 1; }
  printf '%s\n%s\n' "$(sed -n '1p' "$FP_FILE")" "$(( $(date +%s) - $1 ))" > "$FP_FILE"
}

# ── X9: a nudge that fails (non-zero) is not recorded as announced ───────────
reset_state
set_list "com.test.own-a" "$CLOS" "" "" "$LOCK"
GC_STUB_RC=1
run_block ga-x9a unattrib; expect "X9a nudge attempted (and it fails)" 1
[ ! -e "$FP_FILE" ] && ok "X9a failed nudge left no record" || nok "X9a record written for a nudge that failed" "$(cat "$FP_FILE")"
echo "$LOG_OUT" | grep -q "WARN: gc session nudge mayor failed" \
  && ok "X9a the failure is warned about" || nok "X9a missing warn" "$LOG_OUT"
[ "$RUN_RC" -eq 0 ] && ok "X9a a failed nudge does not fail the release" || nok "X9a block rc=$RUN_RC"
GC_STUB_RC=0
run_block ga-x9b unattrib; expect "X9b same set, previous nudge failed: announced again" 1
run_block ga-x9c unattrib; expect "X9c that one was accepted: now deduped" 0

# ── X10: a failed announcement of a new set drops the old set's record ───────
reset_state
set_list "com.test.own-a" "$CLOS" "" "" "$LOCK"
run_block ga-x10a unattrib; expect "X10a set A announced" 1
set_list "com.test.own-a com.test.own-b" "$CLOS" "" "" "$LOCK"
GC_STUB_RC=1
run_block ga-x10b unattrib; expect "X10b set A+B: nudge attempted, fails" 1
GC_STUB_RC=0
set_list "com.test.own-a" "$CLOS" "" "" "$LOCK"
run_block ga-x10c unattrib; expect "X10c set A again: announced (the failed A+B nudge must not leave A looking announced)" 1

# ── X11: default window is 2h ────────────────────────────────────────────────
reset_state
unset NUDGE_FP_REMINDER_INTERVAL_S
set_list "com.test.own-a" "$CLOS" "" "" "$LOCK"
run_block ga-x11a unattrib; expect "X11a first announcement" 1
age_fp 3600
run_block ga-x11b unattrib; expect "X11b record 1h old, default window: deduped" 0
age_fp 10800
run_block ga-x11c unattrib; expect "X11c record 3h old, default window: reminder sent" 1
export NUDGE_FP_REMINDER_INTERVAL_S=3600

echo ""
echo "story-delivery persist-nudge dedup edge tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
