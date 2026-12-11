#!/bin/bash
# Selftest for claude-quota-check.sh (ga-wjlv9).
# Builds synthetic transcript fixtures and asserts the verdict on the paths
# that live data cannot exercise (we are usually NOT limited): active session
# limit, active weekly limit, already-reset (expired) limit, and the real
# token-window sum + budget %.
#
# Deterministic: pins "now" and the transcript dir via env, and scans all
# fixture files (CLAUDE_QUOTA_SCAN_ALL=1) so mtimes don't matter.

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${QUOTA_SUT:-/tmp/claude-quota-check-v2.sh}"
TZ_RESET="America/Sao_Paulo"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf '  ✓ %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  ✗ %s\n     %s\n' "$1" "$2"; }

# Pinned "now" = 2026-06-11 12:00:00 in America/Sao_Paulo (UTC-3, no DST).
NOW=$(TZ="$TZ_RESET" date -j -f "%Y-%m-%d %H:%M:%S" "2026-06-11 12:00:00" +%s 2>/dev/null)
if [ -z "$NOW" ]; then echo "FATAL: cannot compute pinned NOW (date semantics?)"; exit 1; fi

# UTC ISO timestamp for (NOW + offset_seconds).
iso() { date -u -r "$((NOW + $1))" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null; }

FIX="$(mktemp -d /tmp/quota-selftest.XXXXXX)"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/proj-a" "$FIX/proj-b"

usage_line() { # ts_offset input output cache_create cache_read
  printf '{"type":"assistant","timestamp":"%s","message":{"model":"claude-opus-4-8","usage":{"input_tokens":%s,"output_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s}}}\n' \
    "$(iso "$1")" "$2" "$3" "$4" "$5"
}
exhaust_line() { # ts_offset  full_text
  printf '{"type":"assistant","isApiErrorMessage":true,"timestamp":"%s","message":{"role":"assistant","content":[{"type":"text","text":"%s"}]}}\n' \
    "$(iso "$1")" "$2"
}

run() { # extra-env... -- args : sets global OUT, RC
  OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
            CLAUDE_QUOTA_SCAN_ALL=1 "$@" 2>/dev/null)
  RC=$?
}

echo "claude-quota-check selftest (pinned now=$NOW / 2026-06-11 12:00 $TZ_RESET)"

# ---------------------------------------------------------------------------
# CASE 1: clean transcripts, no exhaustion → NOT limited (exit 0)
# ---------------------------------------------------------------------------
: > "$FIX/proj-a/clean.jsonl"
usage_line -3600 10 100 5 1000 >> "$FIX/proj-a/clean.jsonl"   # in 5h window
usage_line -600  20 200 0  500  >> "$FIX/proj-a/clean.jsonl"   # in window
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ]; then
  ok "clean transcripts → not limited (exit 0)"
else
  bad "clean transcripts → not limited" "rc=$RC limited=$(printf '%s' "$OUT" | jq -r '.limited' 2>/dev/null)"
fi

# token-window sum: billable = input+output+cache_creation = (10+100+5)+(20+200+0)=335
BILL=$(printf '%s' "$OUT" | jq -r '.window_5h.billable_tokens')
if [ "$BILL" = "335" ]; then ok "billable token sum = 335"; else bad "billable token sum" "got $BILL want 335"; fi
CR=$(printf '%s' "$OUT" | jq -r '.window_5h.cache_read_tokens')
if [ "$CR" = "1500" ]; then ok "cache_read summed separately = 1500 (excluded from billable)"; else bad "cache_read sum" "got $CR want 1500"; fi

# ---------------------------------------------------------------------------
# CASE 2: token outside the 5h window is excluded
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/old.jsonl"
usage_line -21600 9999 9999 9999 9999 >> "$FIX/proj-b/old.jsonl"  # 6h ago, outside window
run bash "$SUT" --json
BILL2=$(printf '%s' "$OUT" | jq -r '.window_5h.billable_tokens')
if [ "$BILL2" = "335" ]; then ok "out-of-window tokens excluded (still 335)"; else bad "out-of-window exclusion" "got $BILL2 want 335"; fi
rm -f "$FIX/proj-b/old.jsonl"

# ---------------------------------------------------------------------------
# CASE 3 (ga-burst): SINGLE recent session-limit event → NOT limited (sporadic).
#   A borderline account fires occasional 429s (~6/hour) but the account is NOT
#   hard-exhausted. One event must NOT latch LIMITED for 20 minutes.
#   Expected: exit 0, limited=false, session_burst.sporadic=true.
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/session-active.jsonl"
exhaust_line -600 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-active.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.sporadic')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.count')" = "0" ]; then
  ok "single recent 429 → NOT limited (sporadic, exit 0, burst.count=0 < threshold 2) (ga-burst)"
else
  bad "single recent 429 should be sporadic" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope,session_burst}' 2>/dev/null)"
fi
# CASE 3b (ga-burst): BURST of ≥2 session-limit events in 5-min window → LIMITED (exit 2)
#   Two 429 events BOTH within 300s = real sustained exhaustion.
#   (The existing -600 event is outside the 300s window; add two fresh ones.)
exhaust_line -240 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-active.jsonl"
exhaust_line -60  "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-active.jsonl"
run bash "$SUT" --json
if [ "$RC" = "2" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.scope')" = "session" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.count')" = "2" ]; then
  ok "burst of 2 recent 429s (both in 300s window) → LIMITED (exit 2, scope=session, burst.count=2) (ga-burst)"
else
  bad "burst of 2 events should be limited" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope,session_burst}' 2>/dev/null)"
fi
# CASE 3c (ga-burst): BURST_MIN_COUNT=1 restores old single-event latch (escape hatch)
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
          CLAUDE_QUOTA_SCAN_ALL=1 CLAUDE_QUOTA_BURST_MIN_COUNT=1 \
          bash "$SUT" --json 2>/dev/null); RC=$?
if [ "$RC" = "2" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.scope')" = "session" ]; then
  ok "CLAUDE_QUOTA_BURST_MIN_COUNT=1 → single-event latch restored (exit 2) (ga-burst)"
else
  bad "BURST_MIN_COUNT=1 should restore single-event latch" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/session-active.jsonl"

# ---------------------------------------------------------------------------
# CASE 4: EXPIRED session limit (reset 11:30am < now 12:00) → NOT limited
#         (the window already reset — the broken time-fiction would still
#          report "limited"; ground truth correctly clears it.)
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/session-expired.jsonl"
exhaust_line -3600 "You've hit your session limit · resets 11:30am (America/Sao_Paulo)" >> "$FIX/proj-b/session-expired.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ]; then
  ok "expired session limit (past reset) → not limited (exit 0)"
else
  bad "expired session limit" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope,reset_time_text}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/session-expired.jsonl"

# ---------------------------------------------------------------------------
# CASE 5 (ga-ot735, REVISED): ACTIVE weekly limit, NO active session →
#   ADVISORY by default: NOT hard-limited (exit 0) but weekly.active=true.
#   This is the exact false-pause the fix kills: the old contract was exit 2.
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/weekly-active.jsonl"
# ga-sdkqs: recent offset (5min, not the old -3600) — a genuinely-active weekly
# limit re-logs on every dispatcher spawn attempt (~2min cadence, same
# assumption CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS relies on), so "active" fixtures
# should look fresh. An old, non-re-logged event is CASE 9e below, not this one.
exhaust_line -300 "You've hit your weekly limit · resets Jun 12 at 8pm (America/Sao_Paulo)" >> "$FIX/proj-b/weekly-active.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.active')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.advisory')" = "true" ]; then
  ok "weekly-only limit → ADVISORY: not hard-limited (exit 0), weekly.active+advisory=true (ga-ot735)"
else
  bad "weekly-only advisory" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope,weekly}' 2>/dev/null)"
fi

# CASE 5b: same fixture, CLAUDE_QUOTA_WEEKLY_HARD=1 → LEGACY hard pause (exit 2)
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
          CLAUDE_QUOTA_SCAN_ALL=1 CLAUDE_QUOTA_WEEKLY_HARD=1 \
          bash "$SUT" --json 2>/dev/null); RC=$?
if [ "$RC" = "2" ] && [ "$(printf '%s' "$OUT" | jq -r '.scope')" = "weekly" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.hard')" = "true" ]; then
  ok "weekly + CLAUDE_QUOTA_WEEKLY_HARD=1 → legacy hard pause (exit 2, scope=weekly)"
else
  bad "weekly hard-mode opt-in" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope,weekly}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/weekly-active.jsonl"

# ---------------------------------------------------------------------------
# CASE 5c (ga-ot735 + ga-burst): SESSION burst AND weekly active → SESSION WINS.
#   Burst (≥2 events in 5-min window) + weekly → hard pause on session scope.
#   SESSION reset is the headline (not the days-out weekly one); weekly.active
#   still reported.
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/both-active.jsonl"
exhaust_line -240  "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)"        >> "$FIX/proj-b/both-active.jsonl"
exhaust_line -60   "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)"        >> "$FIX/proj-b/both-active.jsonl"
exhaust_line -300  "You've hit your weekly limit · resets Jun 12 at 8pm (America/Sao_Paulo)"  >> "$FIX/proj-b/both-active.jsonl"   # ga-sdkqs: recent, see weekly-active.jsonl comment above
run bash "$SUT" --json
if [ "$RC" = "2" ] && [ "$(printf '%s' "$OUT" | jq -r '.scope')" = "session" ] \
   && printf '%s' "$OUT" | jq -e '.reset_time_text | test("1:00pm")' >/dev/null 2>&1 \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.active')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.count')" = "2" ]; then
  ok "session-burst(2)+weekly both active → session wins (exit 2, scope=session, session reset headline, burst.count=2) (ga-burst+ga-ot735)"
else
  bad "session burst beats weekly" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope,reset_time_text,weekly,session_burst}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/both-active.jsonl"

# ---------------------------------------------------------------------------
# CASE 9 (ga-z0n9f): STALE session latch — freshness guard clears it (exit 0)
#   Session limit event 25 min ago, stated reset still 60 min out (future), but
#   no fresh re-log in 25 min > 20 min threshold → defer-without-spawn scenario.
#   Expected: exit 0, limited=false, session_stale=true.
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/session-stale.jsonl"
exhaust_line -1500 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-stale.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_stale')" = "true" ]; then
  ok "stale session latch (25 min old > 20 min threshold) → freshness guard clears latch (exit 0, session_stale=true) (ga-z0n9f)"
else
  bad "stale session latch freshness guard" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,session_stale,session_last_event_secs_ago}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/session-stale.jsonl"

# CASE 9b (ga-z0n9f + ga-burst): FRESH session latch (5 min old < 20 min threshold).
#   With ga-burst: a single fresh event is SPORADIC → NOT limited (burst.count=0 < 2).
#   A sustained burst (2 events in 5min) IS limited even when fresh.
: > "$FIX/proj-b/session-fresh.jsonl"
exhaust_line -300 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-fresh.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_stale')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.sporadic')" = "true" ]; then
  ok "single fresh event (5 min, < burst threshold 2) → sporadic, NOT limited (exit 0) (ga-burst supersedes ga-z0n9f single-event)"
else
  bad "single fresh event should be sporadic not limited" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,session_stale,session_burst}' 2>/dev/null)"
fi
# 9b-burst: two fresh events within 300s → LIMITED despite freshness
exhaust_line -60 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-fresh.jsonl"
run bash "$SUT" --json
if [ "$RC" = "2" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.count')" = "2" ]; then
  ok "2 fresh events in burst window → LIMITED (exit 2, burst.count=2) (ga-burst)"
else
  bad "2 fresh events should be limited" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,session_burst}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/session-fresh.jsonl"

# CASE 9c (ga-z0n9f + ga-burst): FRESHNESS_SECS=0 disables freshness guard.
#   With ga-burst: a SINGLE stale event + freshness disabled → still sporadic (NOT limited).
#   To be limited, must cross burst threshold regardless of freshness setting.
: > "$FIX/proj-b/session-stale2.jsonl"
exhaust_line -1500 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-stale2.jsonl"
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
          CLAUDE_QUOTA_SCAN_ALL=1 CLAUDE_QUOTA_FRESHNESS_SECS=0 \
          bash "$SUT" --json 2>/dev/null); RC=$?
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_stale')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.sporadic')" = "true" ]; then
  ok "single stale event + FRESHNESS_SECS=0: burst gate still applies → sporadic (exit 0) (ga-burst+ga-z0n9f)"
else
  bad "single stale event freshness-disabled should be sporadic" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,session_stale,session_burst}' 2>/dev/null)"
fi
# 9c-burst: burst (2 events stale) + freshness disabled → LIMITED (burst wins)
exhaust_line -1400 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-stale2.jsonl"
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
          CLAUDE_QUOTA_SCAN_ALL=1 CLAUDE_QUOTA_FRESHNESS_SECS=0 \
          bash "$SUT" --json 2>/dev/null); RC=$?
# Note: both events are outside the 300s burst window (1500s and 1400s ago), so
# SESSION_BURST_COUNT=0 → sporadic. Freshness check: last event=1400s ago < 1200s threshold
# BUT freshness is disabled. Burst gate applies: burst_count=0 < 2 → sporadic.
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.sporadic')" = "true" ]; then
  ok "2 stale events outside burst window + freshness disabled → sporadic (exit 0, burst.count=0) (ga-burst)"
else
  bad "2 stale-old events should be sporadic (outside burst window)" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,session_burst}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/session-stale2.jsonl"

# CASE 9d (ga-z0n9f + ga-burst): mixed stale+fresh events.
#   One stale event (25 min, outside 300s burst window) + one fresh event (5 min, inside window).
#   Burst window count = 1 (only the fresh one is within 300s) < threshold 2 → sporadic.
#   Freshness guard: last event = 300s ago < 1200s threshold → guard does not fire.
#   Combined result: sporadic (NOT limited).
: > "$FIX/proj-b/session-mixed-age.jsonl"
exhaust_line -1500 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-mixed-age.jsonl"
exhaust_line -300  "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-mixed-age.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_stale')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.sporadic')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.count')" = "1" ]; then
  ok "stale+single-fresh events: burst.count=1 < 2 → sporadic (exit 0, not stale, not limited) (ga-burst+ga-z0n9f)"
else
  bad "stale+single-fresh: should be sporadic (burst.count=1)" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,session_stale,session_burst}' 2>/dev/null)"
fi
# 9d-burst: add a SECOND fresh event → burst.count=2 → LIMITED
exhaust_line -60   "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-mixed-age.jsonl"
run bash "$SUT" --json
if [ "$RC" = "2" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.session_burst.count')" = "2" ]; then
  ok "stale+2-fresh events: burst.count=2 → LIMITED (exit 2) — genuine sustained exhaustion (ga-burst)"
else
  bad "stale+2-fresh should be limited (burst.count=2)" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,session_burst}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/session-mixed-age.jsonl"

# ---------------------------------------------------------------------------
# CASE 9e (ga-sdkqs): FRESH weekly latch (5 min old) → weekly.active=true, weekly.stale=false.
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/weekly-fresh.jsonl"
exhaust_line -300 "You've hit your weekly limit · resets Jun 12 at 8pm (America/Sao_Paulo)" >> "$FIX/proj-b/weekly-fresh.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.weekly.active')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.stale')" = "false" ]; then
  ok "fresh weekly latch (5 min old < 30 min threshold) → weekly.active=true, weekly.stale=false (ga-sdkqs)"
else
  bad "fresh weekly latch should not be stale" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '.weekly' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/weekly-fresh.jsonl"

# ---------------------------------------------------------------------------
# CASE 9f (ga-sdkqs): STALE weekly latch — freshness guard clears it (exit 0).
#   Weekly limit event 60 min ago (> 30 min WEEKLY_FRESHNESS default), stated
#   reset still days out (future), but no fresh re-log despite the gate/pilot
#   continuing to try → the "banner is a historical snapshot, not live state"
#   trap the bug report warns about. Expected: weekly.active=false,
#   weekly.stale=true — mirrors CASE 9's session_stale exactly.
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/weekly-stale.jsonl"
exhaust_line -3600 "You've hit your weekly limit · resets Jun 12 at 8pm (America/Sao_Paulo)" >> "$FIX/proj-b/weekly-stale.jsonl"
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.active')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.stale')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.advisory')" = "false" ]; then
  ok "stale weekly latch (60 min old > 30 min threshold) → freshness guard clears it (weekly.active=false, weekly.stale=true) (ga-sdkqs)"
else
  bad "stale weekly latch freshness guard" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,weekly}' 2>/dev/null)"
fi

# CASE 9g (ga-sdkqs): CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS=0 disables the weekly guard
#   (legacy: an active weekly event never self-clears, same escape hatch as
#   CLAUDE_QUOTA_FRESHNESS_SECS=0 for session in CASE 9c). Reuses the SAME
#   stale (-3600) fixture from 9f — with the guard off, it must read active again.
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
          CLAUDE_QUOTA_SCAN_ALL=1 CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS=0 \
          bash "$SUT" --json 2>/dev/null); RC=$?
if [ "$(printf '%s' "$OUT" | jq -r '.weekly.active')" = "true" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.stale')" = "false" ]; then
  ok "CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS=0 → weekly guard disabled, stale event stays active (ga-sdkqs)"
else
  bad "WEEKLY_FRESHNESS_SECS=0 should disable the guard" "out=$(printf '%s' "$OUT" | jq -c '.weekly' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/weekly-stale.jsonl"

# CASE 9h (ga-sdkqs): CLAUDE_QUOTA_SKIP_WINDOW=1 zeroes window_5h without touching
#   the exhaustion verdict — proves the fast-path a --json caller can opt into
#   (e.g. an alerting daemon sweep) doesn't change .limited/.weekly at all.
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
          CLAUDE_QUOTA_SCAN_ALL=1 CLAUDE_QUOTA_SKIP_WINDOW=1 \
          bash "$SUT" --json 2>/dev/null); RC=$?
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.window_5h.billable_tokens')" = "0" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.window_5h.messages')" = "0" ]; then
  ok "CLAUDE_QUOTA_SKIP_WINDOW=1 → window_5h zeroed, exhaustion verdict unaffected (ga-sdkqs)"
else
  bad "CLAUDE_QUOTA_SKIP_WINDOW=1 should zero window_5h only" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,window_5h}' 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# CASE 6: budget % computed when CLAUDE_QUOTA_BUDGET_BILLABLE set
#         billable=335, budget=1000 → 33.5%
# ---------------------------------------------------------------------------
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" \
          CLAUDE_QUOTA_SCAN_ALL=1 CLAUDE_QUOTA_BUDGET_BILLABLE=1000 \
          bash "$SUT" --json 2>/dev/null)
PCT=$(printf '%s' "$OUT" | jq -r '.window_5h.pct_of_budget')
if [ "$PCT" = "33.5" ]; then ok "budget % computed (335/1000 = 33.5%)"; else bad "budget %" "got $PCT want 33.5"; fi

# ---------------------------------------------------------------------------
# CASE 7: --line mode emits a single QUOTA: line and is exit-coded.
#   ga-burst: single event is sporadic → exit 0, line says "sporadic".
#   burst of 2 events → LIMITED (exit 2), line says "LIMITED (session)".
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/session-active2.jsonl"
exhaust_line -600 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-active2.jsonl"
run bash "$SUT" --line
if [ "$RC" = "0" ] && printf '%s' "$OUT" | grep '^QUOTA: not limited — sporadic' >/dev/null; then
  ok "--line single sporadic → 'QUOTA: not limited — sporadic…' (exit 0) (ga-burst)"
else
  bad "--line single sporadic" "rc=$RC out=$OUT"
fi
# add TWO events within burst window to cross threshold (the existing -600 is outside 300s)
exhaust_line -240 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-active2.jsonl"
exhaust_line -60  "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$FIX/proj-b/session-active2.jsonl"
run bash "$SUT" --line
if [ "$RC" = "2" ] && printf '%s' "$OUT" | grep '^QUOTA: LIMITED (session)' >/dev/null; then
  ok "--line burst(2) → 'QUOTA: LIMITED (session)…' (exit 2) (ga-burst)"
else
  bad "--line burst limited" "rc=$RC out=$OUT"
fi
rm -f "$FIX/proj-b/session-active2.jsonl"

# ---------------------------------------------------------------------------
# CASE 8 (ga-ot735, REVISED): EXPIRED session + ACTIVE weekly → ADVISORY.
#   The session limit already reset; only the multi-day weekly remains → with
#   the default soft policy this is NOT a hard pause (exit 0), weekly advisory.
#   (Old contract: limited via weekly, exit 2 — the exact days-long false pause.)
# ---------------------------------------------------------------------------
: > "$FIX/proj-b/mixed.jsonl"
exhaust_line -3600 "You've hit your session limit · resets 11:30am (America/Sao_Paulo)" >> "$FIX/proj-b/mixed.jsonl"
exhaust_line -300  "You've hit your weekly limit · resets Jun 12 at 8pm (America/Sao_Paulo)" >> "$FIX/proj-b/mixed.jsonl"   # ga-sdkqs: recent, see weekly-active.jsonl comment above
run bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited')" = "false" ] \
   && [ "$(printf '%s' "$OUT" | jq -r '.weekly.advisory')" = "true" ]; then
  ok "expired-session + active-weekly → advisory (exit 0, not paused) (ga-ot735)"
else
  bad "mixed expired-session/active-weekly" "rc=$RC out=$(printf '%s' "$OUT" | jq -c '{limited,scope,weekly}' 2>/dev/null)"
fi
rm -f "$FIX/proj-b/mixed.jsonl"

# ---------------------------------------------------------------------------
# CASES 10* (ga-u8mwppv): the DEFAULT scan (no CLAUDE_QUOTA_SCAN_ALL) must stay
#   cheap. Measured 10/12 at load 110+: ~140 s (find -mmin -360 + grep -l over
#   ~410 files / 826 MB) → rc=124 under the gate's `timeout 15`, 482/482 reads
#   unreadable. The default now (a) only opens files touched within the
#   freshness horizon (an active limit is re-logged continuously, so its file
#   is always fresh) and (b) reads only the last CLAUDE_QUOTA_TAIL_BYTES of each.
#   Real file mtimes decide the horizon, so these cases use `touch -t`; the
#   event timestamps stay pinned to NOW as above.
# ---------------------------------------------------------------------------
FIX2="$(mktemp -d /tmp/quota-selftest-scan.XXXXXX)"
trap 'rm -rf "$FIX" "$FIX2"' EXIT
mkdir -p "$FIX2/p"
OLD_TS=$(date -v-3H +%Y%m%d%H%M)          # real mtime 3 h ago: outside the default horizon
run2() { # extra-env... -- args : like run(), but WITHOUT CLAUDE_QUOTA_SCAN_ALL
  OUT=$(env CLAUDE_PROJECTS_DIR="$FIX2" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" "$@" 2>/dev/null)
  RC=$?
}
burst_events() { # file : two session-limit events inside the 300 s burst window
  exhaust_line -240 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$1"
  exhaust_line -60  "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)" >> "$1"
}

# 10a: burst in a RECENT file, default scan → LIMITED (the live path still works).
: > "$FIX2/p/recent.jsonl"; burst_events "$FIX2/p/recent.jsonl"
run2 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "default scan: burst in a recent file → LIMITED (exit 2) (ga-u8mwppv)"
else bad "default scan must still find a recent burst" "rc=$RC (want 2)"; fi

# 10b: the same burst in a file untouched for 3 h → outside the horizon, NOT read.
rm -f "$FIX2/p/recent.jsonl"
: > "$FIX2/p/old.jsonl"; burst_events "$FIX2/p/old.jsonl"; touch -t "$OLD_TS" "$FIX2/p/old.jsonl"
run2 bash "$SUT" --quiet
if [ "$RC" = "0" ]; then ok "default scan: file untouched for 3 h is not opened (exit 0) (ga-u8mwppv)"
else bad "default scan must skip files older than the freshness horizon" "rc=$RC (want 0; it read the 3 h old file)"; fi
# 10b2: CLAUDE_QUOTA_SCAN_MINUTES widens the horizon on demand.
run2 CLAUDE_QUOTA_SCAN_MINUTES=360 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "CLAUDE_QUOTA_SCAN_MINUTES=360 → the 3 h old file is read again (exit 2) (ga-u8mwppv)"
else bad "CLAUDE_QUOTA_SCAN_MINUTES must widen the horizon" "rc=$RC (want 2)"; fi
# 10b3: a disabled freshness guard has no horizon to lean on → legacy 360 min.
run2 CLAUDE_QUOTA_FRESHNESS_SECS=0 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "FRESHNESS_SECS=0 → horizon falls back to 360 min (exit 2) (ga-u8mwppv)"
else bad "freshness disabled must keep the 360 min horizon" "rc=$RC (want 2)"; fi
rm -f "$FIX2/p/old.jsonl"

# 10c: the event sits BEFORE the last TAIL_BYTES of a recent file → not read;
#      TAIL_BYTES=0 reads the whole file and finds it.
: > "$FIX2/p/big.jsonl"; burst_events "$FIX2/p/big.jsonl"
for i in $(seq 1 120); do usage_line -30 1 1 1 1 >> "$FIX2/p/big.jsonl"; done   # ~19 KB of later lines
run2 CLAUDE_QUOTA_TAIL_BYTES=4096 bash "$SUT" --quiet
if [ "$RC" = "0" ]; then ok "TAIL_BYTES=4096: event before the tail is not read (exit 0) (ga-u8mwppv)"
else bad "tail cap must bound the bytes read per file" "rc=$RC (want 0; it read the whole file)"; fi
run2 CLAUDE_QUOTA_TAIL_BYTES=0 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "TAIL_BYTES=0 → whole file read, event found (exit 2) (ga-u8mwppv)"
else bad "TAIL_BYTES=0 must read the whole file" "rc=$RC (want 2)"; fi
rm -f "$FIX2/p/big.jsonl"

# 10d: the tail cut lands INSIDE a line that mentions "hit your" and
#      isApiErrorMessage → that fragment is not JSON; it must be skipped, not
#      abort the parse of the real events after it. 2000 x's on each side keeps
#      "hit your" in the part that survives a 4096-byte cut.
X2000=$(printf 'x%.0s' $(seq 1 2000))
printf '{"type":"user","note":"%s isApiErrorMessage hit your session limit %s"}\n' "$X2000" "$X2000" > "$FIX2/p/cut.jsonl"
burst_events "$FIX2/p/cut.jsonl"
run2 CLAUDE_QUOTA_TAIL_BYTES=4096 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "tail cut mid-line (fragment mentions 'hit your') → fragment skipped, events after it still found (exit 2) (ga-u8mwppv)"
else bad "a cut fragment must not break the scan" "rc=$RC (want 2)"; fi
rm -f "$FIX2/p/cut.jsonl"

# 10f: two files that each hold ONE event and end WITHOUT a trailing newline (a
#      session killed mid-write). Whichever of them is read first, its last line
#      must stay apart from the other's first line — tail's "==> file <==" header
#      does that. Both are burst events and a glued pair is one invalid JSON line,
#      so BOTH are lost (count 0) when the seam is broken, and the case does not
#      depend on the order `find` lists the two files in (gate review of
#      ga-u8mwppv: a version with one unterminated file passed with the header
#      removed, because find happened to list the terminated file first).
mk_unterminated_pair() {
  printf '%s' "$(exhaust_line -60  "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)")" > "$FIX2/p/a-unterminated.jsonl"   # $(...) drops the trailing newline
  printf '%s' "$(exhaust_line -100 "You've hit your session limit · resets 1:00pm (America/Sao_Paulo)")" > "$FIX2/p/b-unterminated.jsonl"
}
mk_unterminated_pair
run2 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "file without trailing newline does not swallow the next file's first line (exit 2) (ga-u8mwppv)"
else bad "unterminated last line must not glue to the next file" "rc=$RC (want 2)"; fi
# 10g: the same pair when xargs puts each file in its OWN tail call (what happens
#      past ARG_MAX). A call with one file prints no header, so the seam is the
#      start of the next call: it must open with a newline of its own.
run2 CLAUDE_QUOTA_XARGS_FILES=1 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "unterminated last line does not glue across two tail calls (XARGS_FILES=1, exit 2) (ga-u8mwppv)"
else bad "unterminated last line must not glue across xargs batches" "rc=$RC (want 2)"; fi
# 10g2: and the whole-file reader (TAIL_BYTES=0) finds it too.
run2 CLAUDE_QUOTA_TAIL_BYTES=0 CLAUDE_QUOTA_XARGS_FILES=1 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "TAIL_BYTES=0 with one file per call → event still found (exit 2) (ga-u8mwppv)"
else bad "TAIL_BYTES=0 path must find the unterminated event" "rc=$RC (want 2)"; fi
rm -f "$FIX2/p/a-unterminated.jsonl" "$FIX2/p/b-unterminated.jsonl"

# 10h: --deep (and CLAUDE_QUOTA_SCAN_ALL) are the forensic modes: they must read
#      whole files, not inherit the 128 KB default cap — the event sits ~300 KB
#      before the end of a recent file. Default scan: not seen (documented limit);
#      --deep: seen; the explicit cap still wins over --deep.
: > "$FIX2/p/deepbig.jsonl"; burst_events "$FIX2/p/deepbig.jsonl"
BIGLINE=$(usage_line -30 1 1 1 1)
yes "$BIGLINE" | head -n 2000 >> "$FIX2/p/deepbig.jsonl"        # ~330 KB of later lines
run2 bash "$SUT" --quiet
if [ "$RC" = "0" ]; then ok "default scan: event > 128 KB before the end of the file is not read (exit 0) (ga-u8mwppv)"
else bad "default scan must cap the bytes read per file" "rc=$RC (want 0)"; fi
run2 bash "$SUT" --quiet --deep
if [ "$RC" = "2" ]; then ok "--deep reads whole files: finds the event the default cap skips (exit 2) (ga-u8mwppv)"
else bad "--deep must not inherit the 128 KB tail cap" "rc=$RC (want 2)"; fi
run2 CLAUDE_QUOTA_SCAN_ALL=1 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "CLAUDE_QUOTA_SCAN_ALL=1 reads whole files too (exit 2) (ga-u8mwppv)"
else bad "SCAN_ALL must not inherit the 128 KB tail cap" "rc=$RC (want 2)"; fi
run2 CLAUDE_QUOTA_TAIL_BYTES=131072 bash "$SUT" --quiet --deep
if [ "$RC" = "0" ]; then ok "--deep with an explicit TAIL_BYTES keeps the cap (exit 0) (ga-u8mwppv)"
else bad "explicit CLAUDE_QUOTA_TAIL_BYTES must win over --deep" "rc=$RC (want 0)"; fi
rm -f "$FIX2/p/deepbig.jsonl"

# 10i: a SCAN_MINUTES typo with 20+ digits passes a digits-only test, then
#      `find -mmin -<huge>` fails with stderr discarded → empty list → "not
#      limited". It must fall back to the widest horizon (360 min) instead, so a
#      burst in a 3 h old file is still found. (FRESHNESS_SECS=0 would also
#      give 360; the point is the value is NOT used as given.)
: > "$FIX2/p/old2.jsonl"; burst_events "$FIX2/p/old2.jsonl"; touch -t "$OLD_TS" "$FIX2/p/old2.jsonl"
run2 CLAUDE_QUOTA_SCAN_MINUTES=99999999999999999999999 CLAUDE_QUOTA_FRESHNESS_SECS=0 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "SCAN_MINUTES with 23 digits is ignored → falls back to 360 min, 3 h old burst found (exit 2) (ga-u8mwppv)"
else bad "an over-long SCAN_MINUTES must fall back, not hide the limit" "rc=$RC (want 2)"; fi
run2 CLAUDE_QUOTA_SCAN_MINUTES=99999999999999999999999 bash "$SUT" --quiet
if [ "$RC" = "0" ]; then ok "SCAN_MINUTES with 23 digits and live guards → default 60 min horizon, 3 h old file skipped (exit 0) (ga-u8mwppv)"
else bad "an over-long SCAN_MINUTES must fall back to the default horizon" "rc=$RC (want 0)"; fi
rm -f "$FIX2/p/old2.jsonl"

# 10j: a transcript that cannot be read (here: mode 000) stays "no event" for the
#      verdict (fail-open, as before) but is NOT silent: a WARN goes to stderr.
#      A clean run prints nothing on stderr. stdout and exit code are unchanged.
ERRF="$FIX2/stderr.txt"
: > "$FIX2/p/okfile.jsonl"; usage_line -30 1 1 1 1 >> "$FIX2/p/okfile.jsonl"
env CLAUDE_PROJECTS_DIR="$FIX2" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" bash "$SUT" --quiet >/dev/null 2>"$ERRF"; RC=$?
if [ "$RC" = "0" ] && [ ! -s "$ERRF" ]; then ok "clean scan: exit 0 and nothing on stderr (ga-u8mwppv)"
else bad "a clean scan must be silent" "rc=$RC stderr=$(head -c 200 "$ERRF")"; fi
: > "$FIX2/p/locked.jsonl"; burst_events "$FIX2/p/locked.jsonl"; chmod 000 "$FIX2/p/locked.jsonl"
if [ -r "$FIX2/p/locked.jsonl" ]; then
  echo "  - 10j locked-file case skipped (running as a user that can read mode 000 files)"
else
  OUT=$(env CLAUDE_PROJECTS_DIR="$FIX2" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" bash "$SUT" --json 2>"$ERRF"); RC=$?
  if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited' 2>/dev/null)" = "false" ] && grep -q 'WARN: reading some transcripts failed' "$ERRF"; then
    ok "unreadable transcript: verdict unchanged (not limited, exit 0) AND a WARN on stderr (ga-u8mwppv)"
  else bad "an unreadable transcript must warn on stderr and keep the fail-open verdict" "rc=$RC limited=$(printf '%s' "$OUT" | jq -r '.limited' 2>/dev/null) stderr=$(head -c 200 "$ERRF")"; fi
fi
chmod 600 "$FIX2/p/locked.jsonl"; rm -f "$FIX2/p/locked.jsonl" "$FIX2/p/okfile.jsonl" "$ERRF"

# 10k: the transcripts directory itself cannot be listed (missing) → the verdict is
#      still "not limited" (fail-open, unchanged) but says so on stderr, instead of
#      the same silent answer as an empty directory.
OUT=$(env CLAUDE_PROJECTS_DIR="$FIX2/does-not-exist" CLAUDE_QUOTA_NOW="$NOW" CLAUDE_QUOTA_TZ="$TZ_RESET" bash "$SUT" --json 2>"$FIX2/stderr.txt"); RC=$?
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited' 2>/dev/null)" = "false" ] && grep -q 'WARN: listing transcripts' "$FIX2/stderr.txt"; then
  ok "missing transcripts dir: verdict unchanged (not limited, exit 0) AND a WARN on stderr (ga-u8mwppv)"
else bad "a transcripts dir that cannot be listed must warn on stderr" "rc=$RC out=$(printf '%s' "$OUT" | head -c 100) stderr=$(head -c 200 "$FIX2/stderr.txt")"; fi
rm -f "$FIX2/stderr.txt"

# 10l (ga-bumj85c): a raw NUL byte in ONE transcript must not hide the burst of the others. Without grep -a the default
#      scan feeds every file's tail to one grep stream and a NUL anywhere in it turns the whole stream binary: the
#      burst vanishes, stderr stays empty and the verdict flips to "not limited" (exit 0). Portable cases of the same
#      class (burst.count, the token window, the corrupt event line) live in claude-quota-check.raro-u8mwppv.selftest.sh.
: > "$FIX2/p/recent.jsonl"; burst_events "$FIX2/p/recent.jsonl"
printf 'junk\0junk\n' > "$FIX2/p/z-nul.jsonl"
run2 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "default scan: a NUL byte in another transcript does not hide the burst (exit 2) (ga-bumj85c)"
else bad "a NUL byte in one transcript must not hide the burst of the others" "rc=$RC (want 2)"; fi
rm -f "$FIX2/p/recent.jsonl" "$FIX2/p/z-nul.jsonl"
# 10m: whole-file branch (a grep per batch): the burst sits in the transcript that also holds the NUL byte.
{ printf 'junk\0junk\n'; } > "$FIX2/p/z-nul.jsonl"; burst_events "$FIX2/p/z-nul.jsonl"
run2 CLAUDE_QUOTA_SCAN_ALL=1 bash "$SUT" --quiet
if [ "$RC" = "2" ]; then ok "SCAN_ALL=1: the burst of a transcript that also holds a NUL byte is still found (exit 2) (ga-bumj85c)"
else bad "grep -a must read the clean event lines of a transcript with a NUL byte" "rc=$RC (want 2)"; fi
rm -f "$FIX2/p/z-nul.jsonl"

# 10e: no file in the horizon at all → clean answer (exit 0), not an error.
run2 bash "$SUT" --json
if [ "$RC" = "0" ] && [ "$(printf '%s' "$OUT" | jq -r '.limited' 2>/dev/null)" = "false" ]; then
  ok "empty projects dir → not limited, valid JSON (exit 0) (ga-u8mwppv)"
else bad "empty projects dir" "rc=$RC out=$OUT"; fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
