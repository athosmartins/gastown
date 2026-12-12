#!/usr/bin/env bash
# gate-start-pending-booting.selftest.sh (ga-hmagfdk, 2026-12-12)
#
# CLASS: the gate dispatcher read "the reviewer has not started yet" as "the
# reviewer is gone / is slow", in two places, because it only knew the state
# `creating`. Measured 12/12 (docs/research/ga-iup6ppx-boot-delay-2026-12-12.md):
# the session sits in state=start-pending until the supervisor's reconciler cycle
# reaches it, and that cycle went from ~150 s to 400-650 s, so spawn -> real
# process took 500-790 s against RECONVENE_GRACE_SECS=360.
#
#  (1) session_is_booting() answered 1 only for `creating`. A start-pending
#      reviewer older than the grace therefore matched "peek says session-gone"
#      (the SAME stderr a drained session gives), was logged "Drained ... state=
#      start-pending age=6m-9m", left the headroom count, and the dispatcher opened
#      a replacement while the first one was still going to come up: more starts
#      in a queue that was already slow, and an orphan afterwards.
#  (2) The verdict budget (3000 s) is anchored on task-sent-at, written when the
#      task is QUEUED, not when the reviewer process exists: a 790 s boot spent
#      26% of the budget before the reviewer could read a line.
#
# What this test pins (every case below failed on the HEAD before the fix):
#   A. session_is_booting <state> [<age>]: start-pending is booting for a bounded
#      wait (GATE_START_PENDING_WAIT_SECS, default 1200, 0 = off); past it, or with
#      no age to judge by, it is NOT booting (the old answer = the inert default).
#   B. the REAL Step 0a-2 janitor block, against fake gc/bd executables: a
#      start-pending reviewer inside the wait stays COUNTED; past the wait it is
#      excluded as before; an `asleep` one is untouched.
#   C. gate_phase_c_anchor takes the reviewer's real start as an optional 4th
#      argument; it only ever moves the anchor LATER than task-sent, is capped
#      (GATE_REVIEWER_UP_ANCHOR_MAX_SECS, default 1200, 0 = off), and with no
#      signal answers exactly what it answered before.
#   D. the signal itself: the `POOL-ACCT SET` line of the reviewer in
#      claude-pool-account.log. Three states, never collapsed: found / not found /
#      log unreadable; the last two both leave the anchor on task-sent.
#   E. the REAL Phase C anchor block: all reviewers up -> the latest start; any
#      reviewer unknown -> task-sent; a run with NO named reviewer (sid-empty,
#      ga-dj7wyv1 14:33) is named apart ("created-no-reviewer"), not "created".
#   F. the ACK path (Step 7b) judges "booting" with the age too.
#
# Strategy: this repo's SELFTEST-EXTRACT convention, as in
# gate-rze6ge-finished-reviewer-not-live.selftest.sh and gate-e13-grace.selftest.sh.
# Exit 0 iff every assertion holds.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
GUARD="${GUARD:-$SELF_DIR/quality-gate-guard.sh}"

PASS=0
FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
has() { if grep -qF -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1 — '$3' not found"; fi; }

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/sp-booting.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT   # a mktemp dir of our own, nothing else is touched

extract_block() {
  sed -n "/# SELFTEST-EXTRACT ${2}: BEGIN/,/# SELFTEST-EXTRACT ${2}: END/p" "$1" | sed '1d;$d'
}

echo "── 0. compile-guard + the real code is present ──"
if bash -n "$DISPATCHER" 2>/dev/null; then ok "dispatcher: bash -n clean"; else bad "dispatcher: bash -n FAILED"; fi
if bash -n "$GUARD" 2>/dev/null; then ok "guard: bash -n clean"; else bad "guard: bash -n FAILED"; fi

GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" \
  || { echo "FATAL: could not source dispatcher in lib-only mode"; exit 1; }
for _fn in session_is_booting session_peek_reports_dead headroom_live_reviewers reviewer_verdict_artifact_state \
           reviewer_session_finished_by_artifact reviewer_verdict_beads_recent gc_json_or_unknown; do
  type "$_fn" >/dev/null 2>&1 || { echo "FATAL: $_fn not defined"; exit 1; }
done
# reviewer_session_should_reap sits AFTER the lib-only early return, next to the janitor.
REAP_FN_SRC="$(sed -n '/^reviewer_session_should_reap() {/,/^}/p' "$DISPATCHER")"
[ -n "$REAP_FN_SRC" ] && eval "$REAP_FN_SRC"
type reviewer_session_should_reap >/dev/null 2>&1 || { echo "FATAL: reviewer_session_should_reap not defined"; exit 1; }

LOGF="$SCRATCH/log.txt"
log()  { echo "LOG: $*"  >> "$LOGF"; }
warn() { echo "WARN: $*" >> "$LOGF"; }
err()  { echo "ERR: $*"  >> "$LOGF"; }

# ── A. session_is_booting <state> [<age>] ────────────────────────────────────
echo "── A. session_is_booting: start-pending is booting for a bounded wait ──"
unset GATE_START_PENDING_WAIT_SECS
b() { session_is_booting "$@"; }
eq "A1 creating, no age → 1 (unchanged: ga-flfo)"                       "$(b creating)" 1
eq "A2 creating, any age → 1 (a wedged creating is still booting)"      "$(b creating 99999)" 1
eq "A3 start-pending age=0 → 1"                                         "$(b start-pending 0)" 1
eq "A4 start-pending age=500 → 1 (the measured boot, > grace 360)"      "$(b start-pending 500)" 1
eq "A5 start-pending age=790 → 1 (the slowest boot of 12/12)"           "$(b start-pending 790)" 1
eq "A6 start-pending age=1199 → 1 (last second inside the wait)"        "$(b start-pending 1199)" 1
eq "A7 start-pending age=1200 → 0 (the wait is exclusive: stuck, not booting)" "$(b start-pending 1200)" 0
eq "A8 start-pending age=5000 → 0 (a session stuck in start-pending is NOT booting forever)" "$(b start-pending 5000)" 0
eq "A9 start-pending, NO age → 0 (nothing to judge by = the old, inert answer)" "$(b start-pending)" 0
eq "A10 start-pending, junk age → 0"                                    "$(b start-pending ontem)" 0
eq "A11 start-pending, empty age → 0"                                   "$(b start-pending '')" 0
eq "A12 active → 0"                                                     "$(b active 100)" 0
eq "A13 asleep → 0"                                                     "$(b asleep 100)" 0
eq "A14 empty state (list read failed) → 0 (never 'booting' by silence)" "$(b '' 100)" 0
eq "A15 junk state → 0"                                                 "$(b banana 100)" 0
GATE_START_PENDING_WAIT_SECS=0
eq "A16 wait=0 switches it off: start-pending age=500 → 0"              "$(b start-pending 500)" 0
eq "A17 wait=0: creating is still 1"                                    "$(b creating 500)" 1
GATE_START_PENDING_WAIT_SECS=600
eq "A18 wait=600: age=599 → 1"                                          "$(b start-pending 599)" 1
eq "A19 wait=600: age=600 → 0"                                          "$(b start-pending 600)" 0
GATE_START_PENDING_WAIT_SECS=abc
eq "A20 junk wait → default 1200: age=500 → 1"                          "$(b start-pending 500)" 1
eq "A21 junk wait → default 1200: age=1200 → 0"                         "$(b start-pending 1200)" 0
unset GATE_START_PENDING_WAIT_SECS

# ── B. the REAL Step 0a-2 janitor block against fake gc/bd ───────────────────
echo "── B. the real Step 0a-2 block: a start-pending reviewer inside the wait stays counted ──"
JANITOR_SRC="$(extract_block "$DISPATCHER" reviewer-janitor-0a2)"
[ -n "$JANITOR_SRC" ] && ok "B0 Step 0a-2 janitor block extracted" || { bad "B0 janitor block not found (SELFTEST-EXTRACT reviewer-janitor-0a2)"; echo "FAIL"; exit 1; }

FAKE="$SCRATCH/bin"; mkdir -p "$FAKE"
cat > "$FAKE/gc" <<'EOF'
#!/usr/bin/env bash
args=" $* "
case "$args" in
  *" session list "*) cat "$FAKE_SESSIONS_FILE" ;;
  *" session close "*) echo "$*" >> "$FAKE_CLOSE_LOG" ;;
  *" session peek "*)
      sid=""; prev=""
      for a in "$@"; do [ "$prev" = peek ] && sid="$a"; prev="$a"; done
      kind=$(sed -n "s/^$sid=//p" "$FAKE_PEEK_FILE" | head -1)
      case "$kind" in
        gone)  echo "gc session peek: session not found: $sid" >&2; exit 1 ;;
        *)     echo "scrollback of $sid" ;;
      esac ;;
esac
EOF
cat > "$FAKE/bd" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" list "*) cat "$FAKE_VB_FILE" ;;
esac
EOF
chmod +x "$FAKE/gc" "$FAKE/bd"
export FAKE_SESSIONS_FILE="$SCRATCH/sessions.json" FAKE_PEEK_FILE="$SCRATCH/peek.txt" \
       FAKE_VB_FILE="$SCRATCH/vb.json" FAKE_CLOSE_LOG="$SCRATCH/closed.txt"

ago() { date -u -v-"$1"S +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }
# sess <id> <name> <state> <secs_ago>
sess() { printf '{"id":"%s","name":"%s","session_name":"%s","template":"gate-reviewer","state":"%s","attached":false,"closed":false,"created_at":"%s"}' \
         "$1" "$2" "$2" "$3" "$(ago "$4")"; }

run_janitor() {
  : > "$FAKE_CLOSE_LOG"; : > "$LOGF"
  (
    export PATH="$FAKE:$PATH" REVIEWER_GC_CALL_TIMEOUT_SECS=5
    GC_CITY="$SCRATCH"; REVIEWER_SESSION_TTL_MINUTES=70; RECONVENE_GRACE_SECS=360
    REVIEWER_SESSION_COUNT=0; REAPED_REVIEWERS=0; DRAINED_REVIEWERS=0; FINISHED_REVIEWERS=0
    set -e
    eval "$JANITOR_SRC"
    live=$(headroom_live_reviewers "${REVIEWER_SESSION_COUNT:-0}" "${REAPED_REVIEWERS:-0}" "${DRAINED_REVIEWERS:-0}" "${FINISHED_REVIEWERS:-0}")
    echo "LIVE=$live DRAINED=${DRAINED_REVIEWERS:-0}"
  ) 2>>"$LOGF" | tail -1
}
field() { printf '%s' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p"; }

R=gate-reviewer-adhoc-aaaaaaaaaa
printf '[{"id":"ga-vb1","status":"in_progress","assignee":"%s","metadata":{},"labels":["type:quality-gate-verdict"]}]' "$R" > "$FAKE_VB_FILE"
printf 'ga-sp1=gone\n' > "$FAKE_PEEK_FILE"
unset GATE_START_PENDING_WAIT_SECS

# B1 — the 12/12 shape: start-pending, 8m20s old, peek says "session not found"
printf '{"sessions":[%s]}' "$(sess ga-sp1 $R start-pending 500)" > "$FAKE_SESSIONS_FILE"
OUT=$(run_janitor)
eq "B1 start-pending age=500s (> grace 360), peek=gone → NOT drained"  "$(field "$OUT" DRAINED)" 0
eq "B1 …and it stays in the live count (no replacement is opened)"     "$(field "$OUT" LIVE)" 1
if grep -q "Drained gate-reviewer session ga-sp1" "$LOGF"; then bad "B1 the log still says 'Drained … state=start-pending' (the 12/12 line)"; else ok "B1 no 'Drained' line for a reviewer that is still coming up"; fi
if grep -q "ga-sp1.*NOT excluded from headroom" "$LOGF"; then ok "B1 the log says it was NOT excluded (ga-wcd86 line)"; else bad "B1 no 'NOT excluded from headroom' line for ga-sp1"; fi

# B2 — past the wait, a start-pending session that still answers "not found" is stuck: excluded as before
printf '{"sessions":[%s]}' "$(sess ga-sp1 $R start-pending 1500)" > "$FAKE_SESSIONS_FILE"
OUT=$(run_janitor)
eq "B2 start-pending age=1500s (> wait 1200), peek=gone → drained"     "$(field "$OUT" DRAINED)" 1
eq "B2 …and it leaves the live count"                                  "$(field "$OUT" LIVE)" 0

# B3 — an asleep session is not booting at any age: unchanged
printf '{"sessions":[%s]}' "$(sess ga-sp1 $R asleep 500)" > "$FAKE_SESSIONS_FILE"
OUT=$(run_janitor)
eq "B3 asleep age=500s, peek=gone → drained (non-regression)"          "$(field "$OUT" DRAINED)" 1

# B4 — creating inside the grace: unchanged
printf '{"sessions":[%s]}' "$(sess ga-sp1 $R creating 100)" > "$FAKE_SESSIONS_FILE"
OUT=$(run_janitor)
eq "B4 creating age=100s, peek=gone → NOT drained (non-regression)"    "$(field "$OUT" DRAINED)" 0

# B5 — the wait is the operator's: wait=0 gives the old behavior back
printf '{"sessions":[%s]}' "$(sess ga-sp1 $R start-pending 500)" > "$FAKE_SESSIONS_FILE"
OUT=$(GATE_START_PENDING_WAIT_SECS=0 run_janitor)
eq "B5 wait=0, start-pending age=500s → drained (the pre-fix answer, on request)" "$(field "$OUT" DRAINED)" 1

# B6 — a live peek never excludes, whatever the state
printf 'ga-sp1=alive\n' > "$FAKE_PEEK_FILE"
printf '{"sessions":[%s]}' "$(sess ga-sp1 $R start-pending 1500)" > "$FAKE_SESSIONS_FILE"
OUT=$(run_janitor)
eq "B6 start-pending age=1500s but peek answers → NOT drained"         "$(field "$OUT" DRAINED)" 0

# ── C/D. the budget anchor and the signal behind it ──────────────────────────
echo "── C. gate_phase_c_anchor: the reviewer's real start is an optional 4th argument ──"
eval "$(extract_block "$GUARD" gate-iso-to-epoch-fn)"
FN_ANCHOR="$(extract_block "$GUARD" gate-phase-c-anchor-fn)"
[ -n "$FN_ANCHOR" ] && eval "$FN_ANCHOR" || { echo "FATAL: gate-phase-c-anchor-fn not extractable"; exit 2; }
unset GATE_REVIEWER_UP_ANCHOR_MAX_SECS
an() { gate_phase_c_anchor "$@"; }
eq "C0 three args, task-sent (unchanged)"          "$(an 1000 1100 3000)" "1100 100 task-sent"
eq "C0b three args, no task-sent (unchanged)"      "$(an 1000 '' 3000)" "1000 0 created"
eq "C1 reviewer up 790 s after task-sent → anchored there"  "$(an 1000 1100 3000 1890)" "1890 890 reviewer-up"
eq "C2 no signal ('') → task-sent, as today"       "$(an 1000 1100 3000 '')" "1100 100 task-sent"
eq "C3 junk signal → task-sent"                    "$(an 1000 1100 3000 ontem)" "1100 100 task-sent"
eq "C4 reviewer up BEFORE task-sent → task-sent (it never makes the clock stricter)" "$(an 1000 1100 3000 1050)" "1100 100 task-sent"
eq "C5 reviewer up in the future → task-sent"      "$(an 1000 1100 3000 3500)" "1100 100 task-sent"
eq "C6 boot of exactly the cap (1200) → not capped" "$(an 1000 1100 3000 2300)" "2300 1300 reviewer-up"
eq "C7 boot past the cap → anchor stops at task-sent + cap (a wedged boot is not forgiven)" "$(an 1000 1100 3000 2500)" "2300 1300 reviewer-up-capped"
eq "C8 no task-sent, reviewer up → anchored on the reviewer" "$(an 1000 '' 3000 1500)" "1500 500 reviewer-up"
GATE_REVIEWER_UP_ANCHOR_MAX_SECS=0
eq "C9 cap=0 switches the signal off"             "$(an 1000 1100 3000 1890)" "1100 100 task-sent"
GATE_REVIEWER_UP_ANCHOR_MAX_SECS=600
eq "C10 cap=600, boot 790 → capped at 600"        "$(an 1000 1100 3000 1890)" "1700 700 reviewer-up-capped"
GATE_REVIEWER_UP_ANCHOR_MAX_SECS=abc
eq "C11 junk cap → default 1200"                  "$(an 1000 1100 3000 2300)" "2300 1300 reviewer-up"
unset GATE_REVIEWER_UP_ANCHOR_MAX_SECS

echo "── D. the signal: the reviewer's POOL-ACCT SET line ──"
FN_UP="$(extract_block "$GUARD" gate-reviewer-up-epoch-fn)"
[ -n "$FN_UP" ] && eval "$FN_UP" || bad "D0 gate_reviewer_up_epoch not found in the guard (SELFTEST-EXTRACT gate-reviewer-up-epoch-fn)"
type gate_reviewer_up_epoch >/dev/null 2>&1 || gate_reviewer_up_epoch() { echo UNDEFINED; return 99; }
FN_UPS="$(extract_block "$GUARD" gate-reviewers-up-epoch-fn)"
[ -n "$FN_UPS" ] && eval "$FN_UPS" || bad "D0b gate_reviewers_up_epoch not found in the guard (SELFTEST-EXTRACT gate-reviewers-up-epoch-fn)"
type gate_reviewers_up_epoch >/dev/null 2>&1 || gate_reviewers_up_epoch() { echo UNDEFINED; return 99; }

iso_utc() { date -u -r "$1" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d "@$1" '+%Y-%m-%dT%H:%M:%SZ'; }
POOL="$SCRATCH/pool.log"
A=gate-reviewer-adhoc-aaaaaaaaaa; B=gate-reviewer-adhoc-bbbbbbbbbb
{
  printf '%s pid=11 agent=%s wrapper POOL-ACCT SET item=Claude Code-credentials-x\n' "$(iso_utc 1890)" "$A"
  printf '%s pid=12 agent=%sZZ wrapper POOL-ACCT SET item=Claude Code-credentials-x\n' "$(iso_utc 1200)" "$A"
  printf '%s pid=13 agent=%s wrapper POOL-ACCT SET item=Claude Code-credentials-x\n' "$(iso_utc 1700)" "$B"
  printf '%s pid=14 agent=%s wrapper POOL-ACCT RELEASE item=x\n' "$(iso_utc 1300)" "gate-reviewer-adhoc-cccccccccc"
  printf '%s pid=15 agent=%s wrapper POOL-ACCT SET item=Claude Code-credentials-x\n' "$(iso_utc 2400)" "$A"
} > "$POOL"
up() { gate_reviewer_up_epoch "$@"; }
eq "D1 the reviewer's first SET line → its epoch"             "$(up "$A" "$POOL")" 1890
eq "D2 a longer name that starts with it is NOT a match"      "$(up gate-reviewer-adhoc-aaaaaaaaa "$POOL")" ""
eq "D3 only a SET line counts (a RELEASE line is not a start)" "$(up gate-reviewer-adhoc-cccccccccc "$POOL")" ""
eq "D4 a reviewer with no line → nothing, rc 1"               "$(up gate-reviewer-adhoc-dddddddddd "$POOL"; echo "rc=$?")" "rc=1"
eq "D5 missing log → nothing, rc 2 (unreadable is not 'not found')" "$(up "$A" "$SCRATCH/nope.log"; echo "rc=$?")" "rc=2"
eq "D6 empty name → nothing"                                  "$(up '' "$POOL")" ""
ups() { gate_reviewers_up_epoch "$POOL" "$@"; }
eq "D7 two reviewers, both up → the LATEST start"             "$(ups "$A" "$B")" 1890
eq "D8 two reviewers, one with no line → nothing (inert)"     "$(ups "$A" gate-reviewer-adhoc-dddddddddd)" ""
eq "D9 an empty name among them → nothing (inert)"            "$(ups "$A" '')" ""
eq "D10 the unknown-read sentinel among them → nothing"       "$(ups "$A" __UNKNOWN__)" ""
eq "D11 no names at all → nothing"                            "$(ups)" ""

# ── E. the REAL Phase C anchor block ─────────────────────────────────────────
echo "── E. the real Phase C anchor block: all reviewers up → the latest; any unknown → task-sent ──"
ANCHOR_BLK="$(extract_block "$DISPATCHER" phase-c-anchor)"
if [ -n "$ANCHOR_BLK" ]; then ok "E0 the Phase C anchor block is extractable"; else bad "E0 no SELFTEST-EXTRACT phase-c-anchor block in the dispatcher"; fi
run_anchor() {  # run_anchor <task_sent> <name...>  → "<epoch> <offset> <src>"
  local sent="$1"; shift
  (
    GC_CITY="$SCRATCH"; GATE_POOL_ACCT_LOG="${ANCHOR_POOL:-$POOL}"
    PC_START_EPOCH=1000; PC_NOW_EPOCH=3000; PC_TASK_SENT_AT="$sent"
    SESSION_IDS=("$@")
    unset GATE_REVIEWER_UP_ANCHOR_MAX_SECS
    eval "$FN_ANCHOR"; eval "$FN_UP"; eval "$FN_UPS"
    eval "$ANCHOR_BLK"
    echo "$PC_ANCHOR_EPOCH $PC_ANCHOR_OFFSET $PC_ANCHOR_SRC"
  ) 2>/dev/null
}
eq "E1 one reviewer up at 1890, task-sent 1100 → anchored on the reviewer" "$(run_anchor 1100 "$A")" "1890 890 reviewer-up"
eq "E2 two reviewers up (1890, 1700) → the later one"          "$(run_anchor 1100 "$A" "$B")" "1890 890 reviewer-up"
eq "E3 one of two has no start yet → task-sent (as today)"     "$(run_anchor 1100 "$A" gate-reviewer-adhoc-dddddddddd)" "1100 100 task-sent"
eq "E4 run with NO named reviewer, no task-sent → named apart" "$(run_anchor '' '')" "1000 0 created-no-reviewer"
eq "E5 reviewer unreadable (__UNKNOWN__), task-sent present → task-sent" "$(run_anchor 1100 __UNKNOWN__)" "1100 100 task-sent"
eq "E6 reviewer named but never started, no task-sent → created (unchanged)" "$(run_anchor '' gate-reviewer-adhoc-dddddddddd)" "1000 0 created"
eq "E7 pool log unreadable → task-sent (inert, never an error)" "$(ANCHOR_POOL="$SCRATCH/nope.log" run_anchor 1100 "$A")" "1100 100 task-sent"

# ── F. the ACK path judges booting with the age too ──────────────────────────
echo "── F. Step 7b ACK path passes the age to session_is_booting ──"
has "F1 the ACK skip asks session_is_booting <state> <spawn age>" "$DISPATCHER" 'session_is_booting "$_ack_state_flag" "$_ack_spawn_age"'
has "F2 the janitor asks session_is_booting <state> <age seconds>" "$DISPATCHER" 'session_is_booting "$R_STATE" "$R_AGE_SECONDS"'

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] && { echo "OK"; exit 0; } || { echo "FAIL"; exit 1; }
