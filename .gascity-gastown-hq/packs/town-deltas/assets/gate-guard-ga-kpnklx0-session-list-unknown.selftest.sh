#!/usr/bin/env bash
# gate-guard-ga-kpnklx0-session-list-unknown.selftest.sh — repro-lock test for ga-kpnklx0.
#
# Bug: quality-gate-guard.sh read the session list at five places with
#   SNAP=$(bash "$GC_CITY/scripts/gc-session-list-cached.sh" 2>/dev/null || echo '{}')
# so a missing or failing shim became an EMPTY session list, which every liveness
# predicate (session_matches_author, reviewer_session_alive,
# session_alive_for_assignee) reads as "nobody is alive". A failed read has to be
# UNKNOWN — inert and counted — never the same observation as an empty list.
#   - Vector B (L7332):  reviewers "not alive" → supersede:dead-reviewers → gate-run closed
#   - dead-verdict reap (L7698): assignee "not alive" → verdict released / closed
#   - GAP-1 rig + HQ sweeps: HAS_LIVE_ASSIGNEE=0 reused with a real BRANCH_MERGED → strip:merged
#   - GAP-2: classify_parent_gap2 has no unknown arm → free:* strips story:in-flight/pilot:dispatched
#
# This file covers:
#   1. drift-guard: no read of the shim keeps an `|| echo '{}'` fallback,
#   2. gate_session_snapshot: a shim that fails / is missing / prints non-JSON / prints
#      JSON with no sessions array yields NOTHING on stdout and a non-zero rc,
#   3. assignee_live_flag: unreadable snapshot (incl. the old '{}' fallback) → unknown,
#   4. classify_parent_gap2: has_live_assignee=unknown never reaches a free:* arm,
#   5. drift-guards that the Vector B and dead-verdict sites really test the snapshot.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

echo "── gate-guard session-list unknown ≠ empty (ga-kpnklx0) ──"

if [ ! -f "$GUARD" ]; then
  bad "quality-gate-guard.sh not found next to selftest at $GUARD"
  echo; echo "── results: $PASS passed, $FAIL failed ──"; exit 1
fi

# shellcheck disable=SC1090
GATE_GUARD_LIB_ONLY=1 . "$GUARD"
set +e  # the guard sources with set -euo pipefail; this harness counts its own pass/fail

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gc-ga-kpnklx0-selftest-XXXXXX")" || { echo "FATAL: no scratch dir"; exit 2; }
cleanup() { rm -rf "$WORK" 2>/dev/null || true; }
trap cleanup EXIT

echo "── 1. no read of the shim falls back to an empty list ──"
# Any line that calls the shim and then turns its failure into '{}' / "{}" / '[]'.
# A bracket class for the quote, not \x27: GNU grep -E reads \x27 as the text "x27", the check never
# matched on the Linux node and passed empty.
QC="[\"']"
N_FALLBACK=$(grep -E 'gc-session-list-cached\.sh.*\|\|[[:space:]]*echo[[:space:]]+('"$QC"'\{\}'"$QC"'|'"$QC"'\[\]'"$QC"')' "$GUARD" | grep -vc '^[[:space:]]*#')
if [ "$N_FALLBACK" = "0" ]; then
  ok "no session-list read keeps an '|| echo {}' fallback"
else
  bad "$N_FALLBACK session-list read(s) still turn a failed shim into an EMPTY list ('|| echo {}') — a failed read reads as 'nobody alive'"
fi

echo "── 2. gate_session_snapshot: failed read yields nothing, rc != 0 ──"
if type gate_session_snapshot >/dev/null 2>&1; then
  CITY="$WORK/city"; mkdir -p "$CITY/scripts"
  SAVE_CITY="$GC_CITY"
  GC_CITY="$CITY"
  mkshim() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$CITY/scripts/gc-session-list-cached.sh"; }
  snap_case() {  # name expect(ok|fail) shim-body
    local name="$1" expect="$2" body="$3" out rc
    mkshim "$body"
    out=$(gate_session_snapshot 2>/dev/null); rc=$?
    if [ "$expect" = "fail" ]; then
      if [ "$rc" -ne 0 ] && [ -z "$out" ]; then ok "$name → rc=$rc, no output (unknown)"; else bad "$name: expected rc!=0 and no output, got rc=$rc out=[$out]"; fi
    else
      if [ "$rc" -eq 0 ] && [ -n "$out" ]; then ok "$name → rc=0 with the list"; else bad "$name: expected rc=0 with output, got rc=$rc out=[$out]"; fi
    fi
  }
  snap_case "shim exits 1, no output"               fail 'exit 1'
  snap_case "shim exits 1 but printed a session list" fail 'echo "{\"sessions\":[{\"session_name\":\"x\"}]}"; exit 1'
  snap_case "shim exits 0, no output"               fail 'exit 0'
  snap_case "shim exits 0, not JSON"                fail 'echo "error: gc down"; exit 0'
  snap_case "shim exits 0, JSON without a sessions array" fail 'echo "{}"; exit 0'
  snap_case "shim exits 0, sessions is not an array" fail 'echo "{\"sessions\":\"x\"}"; exit 0'
  snap_case "shim exits 0, valid list"              ok   'echo "{\"sessions\":[{\"session_name\":\"x\",\"closed\":false}]}"; exit 0'
  snap_case "shim exits 0, EMPTY list is unknown, not data (ga-hsfbo5t)" fail 'echo "{\"sessions\":[]}"; exit 0'
  rm -f "$CITY/scripts/gc-session-list-cached.sh"
  out=$(gate_session_snapshot 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ] && [ -z "$out" ]; then ok "shim file missing → rc=$rc, no output (unknown)"; else bad "shim missing: expected rc!=0 and no output, got rc=$rc out=[$out]"; fi
  GC_CITY="$SAVE_CITY"
else
  bad "gate_session_snapshot is not defined by the guard — there is no read that tells a failed shim from an empty list"
fi

echo "── 3. assignee_live_flag: three states ──"
LIVE_SNAP='{"sessions":[{"session_name":"builder-1","closed":false,"state":"active"},{"session_name":"gastown__mayor","closed":false,"state":"active"}]}'
if type assignee_live_flag >/dev/null 2>&1; then
  eq "assignee with a live session → 1"                "$(assignee_live_flag builder-1 "$LIVE_SNAP")"            "1"
  eq "assignee absent from a readable list → 0"        "$(assignee_live_flag builder-9 "$LIVE_SNAP")"            "0"
  eq "EMPTY list → unknown, NOT 0 (ga-hsfbo5t)"        "$(assignee_live_flag builder-1 '{"sessions":[]}')"       "unknown"
  eq "no assignee → 0 (nothing to read)"               "$(assignee_live_flag '' "$LIVE_SNAP")"                   "0"
  eq "unreadable snapshot (empty string) → unknown"    "$(assignee_live_flag builder-1 '')"                      "unknown"
  eq "the old '{}' fallback → unknown, NOT 0"          "$(assignee_live_flag builder-1 '{}')"                    "unknown"
  eq "not JSON → unknown"                              "$(assignee_live_flag builder-1 'error: gc down')"        "unknown"
  eq "sessions is not an array → unknown"              "$(assignee_live_flag builder-1 '{"sessions":null}')"     "unknown"
else
  bad "assignee_live_flag is not defined by the guard — the three call sites cannot tell unknown from 0"
fi

echo "── 4. classify_parent_gap2: unknown assignee never frees ──"
# (dispatched, sling_found, sling_needs_fix, sling_closed, sling_refused, no_changes, janitor, self)
check_gap2() {
  local label="$1" got; shift
  got=$(classify_parent_gap2 1 unknown "$@")
  case "$got" in
    skip:*) ok "$label → $got (inert)" ;;
    *)      bad "$label: unreadable assignee reached '$got' — a failed session read must be a skip:*, never free:*" ;;
  esac
}
check_gap2 "sling gate-failed"        1 1 1 0 0 0 0
check_gap2 "sling closed (passed)"    1 0 1 0 0 0 0
check_gap2 "sling refused"            1 0 1 1 0 0 0
check_gap2 "sling still active"       1 0 0 0 0 0 0
check_gap2 "no sling comment"         0 0 0 0 0 0 0
eq "control: a live assignee still wins → skip:live-assignee" "$(classify_parent_gap2 1 1 1 1 1 0 0 0 0)" "skip:live-assignee"
eq "control: confirmed-gone assignee, failed sling → free:fail-stranded (recovery unchanged)" "$(classify_parent_gap2 1 0 1 1 1 0 0 0 0)" "free:fail-stranded"
eq "control: confirmed-gone assignee, passed sling → free:pass-stranded (recovery unchanged)" "$(classify_parent_gap2 1 0 1 0 1 0 0 0 0)" "free:pass-stranded"

echo "── 5. Vector B and the dead-verdict reap test the snapshot before acting ──"
N_VALID=$(grep -c 'session_snapshot_valid "\$SESS_SNAP_JSON"' "$GUARD")
if [ "$N_VALID" -ge 2 ]; then
  ok "both SESS_SNAP_JSON consumers check the snapshot first (found $N_VALID)"
else
  bad "expected >=2 'session_snapshot_valid \"\$SESS_SNAP_JSON\"' checks (Vector B reviewers_alive, dead-verdict reap), found $N_VALID"
fi
N_USES=$(grep -c 'gate_session_snapshot' "$GUARD")
if [ "$N_USES" -ge 5 ]; then
  ok "gate_session_snapshot is used at the read sites (found $N_USES references)"
else
  bad "expected >=5 references to gate_session_snapshot (definition + the 5 read sites), found $N_USES"
fi

# The three call sites of assignee_live_flag, pinned by text: a site that goes back to a plain
# session_matches_author / 0-or-1 read, or loses its snapshot argument, no longer asks the 3-state question.
for V in RIGSCAN_HAS_LIVE_ASSIGNEE HAS_LIVE_ASSIGNEE HAS_SC_ASSIGNEE; do
  if grep -E "^[[:space:]]*${V}=\\\$\(assignee_live_flag \"\\\$[A-Z_]+\" \"\\\$[A-Z_]*SESSION_JSON\"\)" "$GUARD" >/dev/null; then
    ok "$V is read through assignee_live_flag with the session snapshot"
  else
    bad "$V is not assigned from assignee_live_flag <assignee> <session snapshot> — that site cannot tell unknown from 0"
  fi
done

echo
echo "── results: $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ]
