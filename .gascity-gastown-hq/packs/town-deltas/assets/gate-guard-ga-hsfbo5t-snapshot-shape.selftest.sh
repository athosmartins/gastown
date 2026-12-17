#!/usr/bin/env bash
# gate-guard-ga-hsfbo5t-snapshot-shape.selftest.sh — repro-lock test for ga-hsfbo5t.
#
# The three RARO findings the gate left on ga-kpnklx0 (run ga-bk5x6cyh). All three are the same
# mistake as ga-kpnklx0 itself, one layer in: gate_session_snapshot / session_snapshot_valid take an
# answer that is NOT a trustworthy read of the session list and hand it to the liveness predicates,
# which read it as an observation ("nobody is alive"):
#   1. the shim serves its last-good cache of ANY age with rc 0 when the live refresh fails, so a long
#      gc outage reads as a successful read (measured 17/12 on the shim's refresh log, 12 days: 117
#      timeouts of 3471 refreshes, in runs of 1 (47 times), 2 (13), 3 (5), 4 (3) and 5-7 (3); the cache
#      file is 1-195 s old at an arbitrary instant, p50 56 s over 90 samples, so a ceiling of 300 s
#      stays clear of normal operation and is crossed by two or more failed refreshes in a row),
#   2. a valid but EMPTY list ({"sessions":[]}) is "data", so a degraded gc that answers empty reads as
#      "nobody alive" (bead_owner_session_state already answers unknown for it: a running city always has
#      sessions — 66 rows when measured),
#   3. {"sessions":[1,2]} passes session_snapshot_valid; session_matches_author then errors in jq and
#      answers 0 ("nobody alive").
# Every one of them has to land in UNKNOWN (no output + rc != 0 from gate_session_snapshot; "unknown"
# from assignee_live_flag): inert and counted, never "nobody alive".
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

echo "── gate-guard session snapshot shape / emptiness / age (ga-hsfbo5t) ──"

if [ ! -f "$GUARD" ]; then
  bad "quality-gate-guard.sh not found next to selftest at $GUARD"
  echo; echo "── results: $PASS passed, $FAIL failed ──"; exit 1
fi

# shellcheck disable=SC1090
GATE_GUARD_LIB_ONLY=1 . "$GUARD"
set +e  # the guard sources with set -euo pipefail; this harness counts its own pass/fail

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gc-ga-hsfbo5t-selftest-XXXXXX")" || { echo "FATAL: no scratch dir"; exit 2; }
cleanup() { rm -rf "$WORK" 2>/dev/null || true; }
trap cleanup EXIT

# 0 = valid, 1 = anything else (jq answers 5 for text it cannot index; the contract here is only zero / non-zero)
valid_rc() { if session_snapshot_valid "$1" >/dev/null 2>&1; then echo 0; else echo 1; fi; }

echo "── 1. session_snapshot_valid: a list is non-empty and every row is an object ──"
eq "rows that are numbers {\"sessions\":[1,2]} → invalid"      "$(valid_rc '{"sessions":[1,2]}')"                        "1"
eq "bare array of numbers [1,2] → invalid"                      "$(valid_rc '[1,2]')"                                     "1"
eq "rows that are strings → invalid"                            "$(valid_rc '{"sessions":["a","b"]}')"                    "1"
eq "one object and one number → invalid (every row, not the first)" "$(valid_rc '{"sessions":[{"session_name":"x"},1]}')"  "1"
eq "one object and one null → invalid"                          "$(valid_rc '{"sessions":[{"session_name":"x"},null]}')"  "1"
eq "a nested array row → invalid"                               "$(valid_rc '{"sessions":[[]]}')"                         "1"
eq "EMPTY {\"sessions\":[]} → invalid (unknown, like bead_owner_session_state)" "$(valid_rc '{"sessions":[]}')"              "1"
eq "EMPTY bare [] → invalid"                                    "$(valid_rc '[]')"                                        "1"
eq "control: object rows in a sessions object → valid"         "$(valid_rc '{"sessions":[{"session_name":"x","closed":false}]}')" "0"
eq "control: object rows in a bare array → valid"              "$(valid_rc '[{"session_name":"x"}]')"                    "0"
eq "control: '{}' still invalid"                                "$(valid_rc '{}')"                                        "1"
eq "control: garbage still invalid"                             "$(valid_rc 'error: gc down')"                            "1"

echo "── 2. assignee_live_flag: unusable list → unknown, never 0 ──"
eq "rows that are numbers → unknown"    "$(assignee_live_flag builder-1 '{"sessions":[1,2]}')"  "unknown"
eq "EMPTY list → unknown"               "$(assignee_live_flag builder-1 '{"sessions":[]}')"     "unknown"
eq "control: assignee in a real list → 1" "$(assignee_live_flag builder-1 '{"sessions":[{"session_name":"builder-1","closed":false}]}')" "1"
eq "control: assignee absent from a real list → 0" "$(assignee_live_flag builder-9 '{"sessions":[{"session_name":"builder-1","closed":false}]}')" "0"

if ! type gate_session_snapshot >/dev/null 2>&1; then
  bad "gate_session_snapshot is not defined by the guard"
  echo; echo "── results: $PASS passed, $FAIL failed ──"; exit 1
fi

CITY="$WORK/city"; mkdir -p "$CITY/scripts" "$CITY/.gc/cache"
SAVE_CITY="${GC_CITY:-}"
GC_CITY="$CITY"
CACHE="$CITY/.gc/cache/session-list.json"
LIST='{"sessions":[{"session_name":"x","closed":false}]}'
mkshim() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$CITY/scripts/gc-session-list-cached.sh"; }
# set the cache file's mtime to <secs> ago, portable (macOS and the Linux node)
age_cache() { python3 -I -c 'import os,sys,time; t=time.time()-int(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$CACHE" "$1"; }
snap_case() {  # name expect(ok|fail) [env assignments run through `env`]
  local name="$1" expect="$2"; shift 2
  local out rc
  # The guard hard-codes GC_CITY when sourced, so the fake city is set AFTER the source, inside the child.
  out=$(env "$@" bash -c ". '$GUARD' >/dev/null 2>&1; set +e; GC_CITY='$CITY'; gate_session_snapshot" 2>/dev/null); rc=$?
  if [ "$expect" = "fail" ]; then
    if [ "$rc" -ne 0 ] && [ -z "$out" ]; then ok "$name → rc=$rc, no output (unknown)"; else bad "$name: expected rc!=0 and no output, got rc=$rc out=[$out]"; fi
  else
    if [ "$rc" -eq 0 ] && [ -n "$out" ]; then ok "$name → rc=0 with the list"; else bad "$name: expected rc=0 with output, got rc=$rc out=[$out]"; fi
  fi
}
# every snap_case sources the guard in a child shell, in lib-only mode
export GATE_GUARD_LIB_ONLY=1

echo "── 3. gate_session_snapshot: an answer that is not a usable list → unknown ──"
rm -f "$CACHE"
mkshim 'echo "{\"sessions\":[1,2]}"; exit 0';           snap_case "shim exits 0, rows are numbers"          fail X=1
mkshim 'echo "[1,2]"; exit 0';                           snap_case "shim exits 0, bare array of numbers"     fail X=1
mkshim 'echo "{\"sessions\":[{\"session_name\":\"x\"},1]}"; exit 0'; snap_case "shim exits 0, one row is a number" fail X=1
mkshim 'echo "{\"sessions\":[]}"; exit 0';               snap_case "shim exits 0, EMPTY list"                fail X=1
mkshim 'echo "{\"sessions\":[{\"session_name\":\"x\",\"closed\":false}]}"; exit 0'; snap_case "control: shim exits 0, a real list" ok X=1

echo "── 4. gate_session_snapshot: a cache older than the ceiling → unknown ──"
mkshim "echo '$LIST'; exit 0"   # rc 0 with a valid list — what the shim does when the live refresh failed and the old cache is served
printf '%s' "$LIST" > "$CACHE"
age_cache 5;   snap_case "cache 5 s old (default ceiling 300 s)"                      ok   X=1
age_cache 290; snap_case "cache 290 s old (still under the ceiling)"                  ok   X=1
age_cache 400; snap_case "cache 400 s old (shim answered rc 0 from a stale cache)"    fail X=1
age_cache 7200; snap_case "cache 2 h old (a long gc outage)"                          fail X=1
age_cache 60;  snap_case "knob GATE_SESSION_SNAPSHOT_MAX_AGE_SECS=30, cache 60 s old" fail GATE_SESSION_SNAPSHOT_MAX_AGE_SECS=30
age_cache 400; snap_case "knob GATE_SESSION_SNAPSHOT_MAX_AGE_SECS=900, cache 400 s old" ok GATE_SESSION_SNAPSHOT_MAX_AGE_SECS=900
age_cache 400; snap_case "knob not a number → default 300, cache 400 s old"           fail GATE_SESSION_SNAPSHOT_MAX_AGE_SECS=abc
age_cache 100; snap_case "knob not a number → default 300, cache 100 s old"           ok   GATE_SESSION_SNAPSHOT_MAX_AGE_SECS=abc
age_cache 400; snap_case "knob 0 → default 300, never 'no ceiling'"                    fail GATE_SESSION_SNAPSHOT_MAX_AGE_SECS=0
age_cache 7200; snap_case "kill switch GC_SESSION_CACHE_OFF=1: the answer was live, the old file is not what was served" ok GC_SESSION_CACHE_OFF=1
rm -f "$CACHE"
snap_case "no cache file at all (the shim answered live: nothing stale to serve)"    ok   X=1
# the cache dir knob moves where the age is read, as it does for the shim
mkdir -p "$WORK/other"; printf '%s' "$LIST" > "$WORK/other/session-list.json"
python3 -I -c 'import os,sys,time; t=time.time()-4000; os.utime(sys.argv[1],(t,t))' "$WORK/other/session-list.json"
snap_case "GC_SESSION_CACHE_DIR points at an old cache"                                fail GC_SESSION_CACHE_DIR="$WORK/other"

GC_CITY="$SAVE_CITY"

echo
echo "── results: $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ]
