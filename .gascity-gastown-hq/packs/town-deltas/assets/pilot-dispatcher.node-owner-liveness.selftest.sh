#!/usr/bin/env bash
# pilot-dispatcher.node-owner-liveness.selftest.sh (ga-a6t645j, gate-fix 1)
#
# WHY A SECOND FILE. pilot-dispatcher.node-owner-release.selftest.sh is repro-locked (the gate compares its commit) and its NO-2 stubs
# _session_is_live_builder, so there "dead" only means "the stub said no". The gate (gate_run ga-tq6ot28w) found what that hides: the REAL
# _session_is_live_builder counts every non-closed session as live (only an -adhoc- name is judged by its state, and only asleep), so a node/pool alias whose
# sessions are all asleep, drained or idle-timeout was a "live builder" and the own-owner guard of _neverstarted_recover_db held its bead for as long as
# that session stayed open in the roster, where before the guard it was released.
#
# Runs the REAL _neverstarted_recover_db, _ns_label_blocks_release, _session_is_live_builder (with its python bridge, bead_state.py), _session_is_live,
# _session_is_asleep, _pilot_roster_claim_unseen and _session_owner_all_dead, cut out of pilot-dispatcher.sh, plus the roster assignments that build
# _LIVE_SESSION_IDS, _DEADWORKER_OK and _ASLEEP_SESSION_IDS, over a roster shaped like `gc session list --json`. Stubs: bd, the release helpers and the
# branch/worktree/crew probes, which only record what was called. The bridge's own proof (alias twin, broken bridge) is session-liveness.selftest.sh.
# No live bd/gc/Dolt/git.
#
# PILOT_DISPATCHER_UNDER_TEST=<file> runs it against another copy of the dispatcher (how it was run against the base one, before the own-owner guard existed).
#
# Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_UNDER_TEST:-$SELF_DIR/pilot-dispatcher.sh}"
BSP="$SELF_DIR/../../../scripts/bead_state.py"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$BSP" ] || { echo "FATAL: bead_state.py not found at $BSP" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 not found (the liveness bridge needs it)" >&2; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-node-liveness.XXXXXX")" || { echo "FATAL: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
export PYTHONDONTWRITEBYTECODE=1   # the bridge imports bead_state.py: do not leave a __pycache__ in the worktree

# ── cut the real code out of the dispatcher ─────────────────────────────────────────────────────────────────────────────────
extract_fn() { sed -n "/^$1() {/,/^}\$/p" "$DISPATCHER"; }
# the three assignments that turn the roster into _LIVE_SESSION_IDS, _DEADWORKER_OK and _ASLEEP_SESSION_IDS: from the first line of the first to the last of the third
extract_roster_vars() { awk '/^_LIVE_SESSION_IDS=\$\(/{f=1} f{print} /^_ASLEEP_SESSION_IDS=\$\(/{a=1} a&&/\|\| echo ""\)$/{exit}' "$DISPATCHER"; }

for fn in _pilot_roster_claim_unseen _session_is_live _session_is_asleep _session_is_live_builder _ns_label_blocks_release _neverstarted_recover_db; do
  [ -n "$(extract_fn "$fn")" ] || { echo "FATAL: $fn not found in $DISPATCHER (extraction pattern drifted)" >&2; exit 2; }
done
extract_roster_vars > "$WORK/roster.sh"
grep -q '_ASLEEP_SESSION_IDS=' "$WORK/roster.sh" && grep -q '_DEADWORKER_OK=' "$WORK/roster.sh" || { echo "FATAL: roster assignments not found in $DISPATCHER (extraction pattern drifted)" >&2; exit 2; }
# the helper under test is NOT a FATAL: its absence is an assertion below (and the cases then show what its absence does)
for fn in _pilot_roster_claim_unseen _session_is_live _session_is_asleep _session_is_live_builder _session_owner_all_dead _ns_label_blocks_release _neverstarted_recover_db; do extract_fn "$fn"; done > "$WORK/fns.sh"

# Every state bead_state.py names as dead, read from the module so a state added there without the dispatcher knowing it fails here.
# vazio (no state printed) → FATAL; falhou/ilegível (import error, no module) → FATAL: a parity check that reads nothing proves nothing.
DEAD_STATES="$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import bead_state; print(" ".join(sorted(bead_state.DEAD_SESSION_STATES)))' "$(dirname "$BSP")" 2>/dev/null)" \
  || { echo "FATAL: could not read bead_state.DEAD_SESSION_STATES" >&2; exit 2; }
[ -n "$DEAD_STATES" ] || { echo "FATAL: bead_state.DEAD_SESSION_STATES is empty" >&2; exit 2; }

# ── the sweep, with the real functions and stubbed side effects ─────────────────────────────────────────────────────────────
cat > "$WORK/main.sh" <<'EOF'
set -euo pipefail
warn() { echo "WARN: $*" >> "$CASE_DIR/trace"; }
log()  { echo "LOG: $*" >> "$CASE_DIR/trace"; }
GC_CITY=/fake/city
PILOT_NEVERSTARTED_MINUTES=15
PILOT_NEVERSTARTED_OWNER_GRACE_HOURS=24
STALE_SLING_SECONDS=1800
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  case "${1:-}" in
    list|show) cat "$CASE_DIR/list.json" ;;
    *) echo "$*" >> "$CASE_DIR/writes" ;;
  esac
}
_beadid_live_crew_owner() { return 1; }
_beadid_has_branch() { return 1; }
_beadid_has_live_worktree() { return 1; }
_crew_progressed_since() { return 1; }
_sling_is_live() { return 1; }
_pilot_restore_approved() { return 0; }
_pilot_release_owner() { echo "release-owner $2 $3" >> "$CASE_DIR/writes"; }
_SESSIONS_JSON=$(cat "$CASE_DIR/roster.json")
. "$WORK/roster.sh"
. "$WORK/fns.sh"
_PILOT_ROSTER_BLIND_SINCE="${BLIND_SINCE:-}"   # empty = a live roster; an epoch = the roster came from the cache (ga-h3027mt)
_neverstarted_recover_db /fake/db "$NOW"
echo DONE
EOF

iso() { python3 -c 'import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), tz=datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$1"; }
NOW=$(date +%s)
STAMP=$((NOW - 1199))          # pilot.dispatched_at: past PILOT_NEVERSTARTED_MINUTES (15 min)
CLAIM_ISO=$(iso $((NOW - 1200)))   # the bead's last update: the node-first claim
BORN=$((NOW - 1190))           # the alias's session, born 10 s after that claim: its builder, not the twin of a dead claimer (ga-d63o9n1 needs > 60 s)
FILLER='{"session_name":"mila-wa","name":"mila-wa","state":"active","closed":false}'   # a healthy town always has a live session: without one _DEADWORKER_OK is 0
CASEN=0

# row <alias> <state|__none__> [closed true|false] [born epoch] — one session as `gc session list --json` returns it (template = the alias without its slot number)
row() {
  local a="$1" s="$2" c="${3:-false}" b="${4:-$BORN}" tpl
  tpl="${a%-*}"
  jq -nc --arg a "$a" --arg s "$s" --argjson c "$c" --arg iso "$(iso "$b")" --arg tpl "$tpl" --arg sn "${tpl}-aw${RANDOM}${RANDOM}" --arg id "ga-r${RANDOM}${RANDOM}" \
    '{id:$id, name:$a, alias:$a, session_name:$sn, agent_name:$a, template:$tpl, state:$s, closed:$c, created_at:$iso} | if $s == "__none__" then del(.state) else . end'
}
roster() { local IFS=,; printf '{"sessions":[%s,%s]}' "$FILLER" "$*"; }

# case_run <label> <hold|release> <assignee> <roster json> — a never-started in-flight bead (no sling, no branch, 1199 s old) owned by <assignee>
# Optional, set for ONE call as `VAR=x case_run …`: CASE_UPD_ISO = the bead's updated_at (default: the claim, 1200 s ago; set but empty = an empty updated_at),
# CASE_BLIND_SINCE = the roster came from the cache and a session opened after this epoch can be missing from it (default: a live roster).
case_run() {
  local label="$1" want="$2" asg="$3" ros="$4" d got=hold
  CASEN=$((CASEN + 1)); d="$WORK/c.$CASEN"; mkdir -p "$d"; : > "$d/writes"; : > "$d/trace"
  printf '%s' "$ros" > "$d/roster.json"
  jq -nc --arg a "$asg" --arg stamp "$STAMP" --arg upd "${CASE_UPD_ISO-$CLAIM_ISO}" '[{id:"wa-node1", status:"in_progress", assignee:$a, updated_at:$upd, labels:["story:in-flight","pilot:dispatched"],
      metadata:{"pilot.dispatched_at":$stamp, "pilot.wa_node_alias":$a}}]' > "$d/list.json"
  CASE_DIR="$d" WORK="$WORK" NOW="$NOW" BLIND_SINCE="${CASE_BLIND_SINCE:-}" PILOT_BEAD_STATE_PY_OVERRIDE="$BSP" bash "$WORK/main.sh" > "$d/out" 2> "$d/err"
  grep -q '^DONE$' "$d/out" || { bad "$label: the sweep died: $(head -c 300 "$d/err")"; return; }
  grep -qE 'release-owner|label +remove' "$d/writes" && got=release
  if [ "$got" = "$want" ]; then ok "$label → $got"; else bad "$label → $got, want $want"; fi
}

# twin_trace <alias> <roster json> <bead updated_at> → what the REAL _session_is_live_builder writes to stderr on that roster (the bridge logs every alias-twin it drops)
twin_trace() {
  PILOT_BEAD_STATE_PY_OVERRIDE="$BSP" bash -c 'log() { echo "$*"; }; warn() { echo "$*"; }; _SESSIONS_JSON="$1"; . "$2"; . "$3"; _session_is_live_builder "$4" "$5" 2>&1 >/dev/null' _ "$2" "$WORK/roster.sh" "$WORK/fns.sh" "$1" "$3"
}

# helper_rc <alias> <roster json> [<bead updated_at> [<blind-since epoch>]] → rc of _session_owner_all_dead on that roster (127 when the helper does not exist)
# _DEADWORKER_OK is what the sweep computed from the roster (1 = a readable list with an open session in it): H_OK=<value> in front of ONE call changes it (default 1, a sweep that trusted the roster).
# ga-0jai1mb: with no open session carrying the alias, that trust is what lets the helper prove the owner dead (the cases are in pilot-dispatcher.node-owner-bare-template.selftest.sh).
helper_rc() {
  _DEADWORKER_OK="${H_OK-1}" _SESSIONS_JSON="$2" _PILOT_ROSTER_BLIND_SINCE="${4:-}" bash -c '. "$1"; _session_owner_all_dead "$2" "${3:-}"' _ "$WORK/fns.sh" "$1" "${3:-}" >/dev/null 2>&1
  echo $?
}

echo "pilot-dispatcher.node-owner-liveness.selftest (ga-a6t645j gate-fix 1)"
echo "dispatcher under test: $DISPATCHER"

echo "Scenario: the helper exists in the dispatcher the guard calls"
[ -n "$(extract_fn _session_owner_all_dead)" ] && ok "NL-0 _session_owner_all_dead is defined" || bad "NL-0 _session_owner_all_dead is not defined: the own-owner guard cannot tell a dead node session from a live one"

M16=wa-worker-remote-mini16-1
echo "Scenario: a builder that is up holds the bead (the incident, through the real liveness path)"
case_run "NL-A1 mini16 node builder active (wa-aodasv8)" hold "$M16" "$(roster "$(row $M16 active)")"
case_run "NL-A2 ps node builder active" hold ps-worker-remote-2 "$(roster "$(row ps-worker-remote-2 active)")"
case_run "NL-A3 pool slot alias active" hold gastown.dog-2 "$(roster "$(row gastown.dog-2 active)")"
echo "Scenario: a state the dead list does not name is not proof of death"
for st in creating start-pending draining awake unknown __none__; do
  case_run "NL-A4 state '$st'" hold "$M16" "$(roster "$(row $M16 $st)")"
done

echo "Scenario: only dead-state sessions carry the alias → no builder → the bead is released (the gate's finding; was held)"
case_run "NL-B1 mini16 alias asleep" release "$M16" "$(roster "$(row $M16 asleep)")"
case_run "NL-B2 mini16 alias drained" release "$M16" "$(roster "$(row $M16 drained)")"
case_run "NL-B3 mini16 alias idle-timeout" release "$M16" "$(roster "$(row $M16 idle-timeout)")"
case_run "NL-B4 mini16 alias stopped" release "$M16" "$(roster "$(row $M16 stopped)")"
for st in $DEAD_STATES; do
  case_run "NL-B5 every bead_state dead state: '$st'" release "$M16" "$(roster "$(row $M16 $st)")"
done
case_run "NL-B6 hetzner wa node alias asleep (wa-worker-remote-2, the alias the gate read on the live roster)" release wa-worker-remote-2 "$(roster "$(row wa-worker-remote-2 asleep)")"
case_run "NL-B7 hetzner ps node alias drained" release ps-worker-remote-3 "$(roster "$(row ps-worker-remote-3 drained)")"
case_run "NL-B8 pool slot alias asleep" release gastown.dog-2 "$(roster "$(row gastown.dog-2 asleep)")"
case_run "NL-B9 state in capitals (ASLEEP) reads like asleep" release "$M16" "$(roster "$(row $M16 ASLEEP)")"
case_run "NL-B10 adhoc worker asleep (the older rule, still released)" release wa-worker-adhoc-8ba5da233e "$(roster "$(row wa-worker-adhoc-8ba5da233e asleep)")"
case_run "NL-B11 adhoc worker drained (not asleep, so the older rule held it)" release wa-worker-adhoc-8ba5da233e "$(roster "$(row wa-worker-adhoc-8ba5da233e drained)")"

echo "Scenario: several sessions under one alias — one that is up is a builder"
case_run "NL-C1 asleep + active" hold "$M16" "$(roster "$(row $M16 asleep)" "$(row $M16 active)")"
case_run "NL-C2 asleep + drained" release "$M16" "$(roster "$(row $M16 asleep)" "$(row $M16 drained)")"
case_run "NL-C3 a closed active one does not count: only the asleep one is open" release "$M16" "$(roster "$(row $M16 active true)" "$(row $M16 asleep)")"
case_run "NL-C4 another alias of the same template that is up does not vouch" release "$M16" "$(roster "$(row $M16 asleep)" "$(row wa-worker-remote-mini16-2 active)")"
# the pool slot's alias is reused by every new incarnation: the newer session (born 900 s after the bead was last touched) is the alias-twin that the bridge drops
# (ga-d63o9n1), but the helper only reads states, so the twin counts as an open session and the bead is held: the inert side, a known limit
TWIN_ROSTER="$(roster "$(row gastown.dog-2 asleep false $((NOW - 7200)))" "$(row gastown.dog-2 active false $((NOW - 300)))")"
case_run "NL-C5 pool alias: old one asleep + a newer twin active → held (known limit)" hold gastown.dog-2 "$TWIN_ROSTER"
TWIN_TRACE="$(twin_trace gastown.dog-2 "$TWIN_ROSTER" "$CLAIM_ISO")"
case "$TWIN_TRACE" in
  *alias-twin*) ok "NL-C5b the bridge does drop the newer session as the alias-twin on that roster (so C5 holds because of the helper, not because the twin vouched for the bridge)" ;;
  *) bad "NL-C5b the bridge did not drop the newer session as the alias-twin: the C5 comment is wrong (stderr: '$(printf '%s' "$TWIN_TRACE" | head -c 300)')" ;;
esac

echo "Scenario: nothing proves the owner dead"
case_run "NL-D1 no session carries the alias" release "$M16" "$(roster "$(row wa-worker-remote-mini16-3 active)")"
case_run "NL-D2 the only session is closed" release "$M16" "$(roster "$(row $M16 asleep true)")"
case_run "NL-D3 roster empty (untrustworthy)" hold "$M16" ''
case_run "NL-D4 roster that does not parse" hold "$M16" 'not json'

echo "Scenario: the roster came from the cache (ga-h3027mt) — a session opened in the last ~2 min can be missing from it, so a claim touched since then has no proven death"
BLIND=$((NOW - 120))
CASE_BLIND_SINCE=$BLIND CASE_UPD_ISO="$(iso $((NOW - 60)))" case_run "NL-F1 claim touched 60 s ago, the only session listed is an old asleep one" hold "$M16" "$(roster "$(row $M16 asleep)")"
CASE_BLIND_SINCE=$BLIND case_run "NL-F2 claim last touched 1200 s ago: a session opened before then is in the list" release "$M16" "$(roster "$(row $M16 asleep)")"
CASE_UPD_ISO="$(iso $((NOW - 60)))" case_run "NL-F3 live roster, claim touched 60 s ago: nothing can be missing" release "$M16" "$(roster "$(row $M16 asleep)")"
CASE_BLIND_SINCE=$BLIND CASE_UPD_ISO="" case_run "NL-F4 the row carries no updated_at: not provable" hold "$M16" "$(roster "$(row $M16 asleep)")"

echo "Scenario: the MBP alias keeps the hold-while-any-session-exists rule (mbp_owner_state, inflight-reclaim-guard: with the lid closed the notebook's session can read as asleep)"
case_run "NL-E1 mbp alias asleep" hold wa-worker-remote-mbp-1 "$(roster "$(row wa-worker-remote-mbp-1 asleep)")"
case_run "NL-E2 mbp alias drained" hold wa-worker-remote-mbp-1 "$(roster "$(row wa-worker-remote-mbp-1 drained)")"
case_run "NL-E3 mbp alias idle-timeout" hold wa-worker-remote-mbp-1 "$(roster "$(row wa-worker-remote-mbp-1 idle-timeout)")"
case_run "NL-E4 mbp alias with no session at all: released as always" release wa-worker-remote-mbp-1 "$(roster "$(row wa-worker-remote-mbp-2 active)")"

echo "Scenario: the helper on its own (0 = proven dead, 1 = not proven)"
R1="$(roster "$(row wa-worker-remote-1 asleep)" "$(row wa-worker-remote-10 active)")"
[ "$(helper_rc wa-worker-remote-1 "$R1")" = 0 ] && ok "NL-H1 wa-worker-remote-10 up does not vouch for wa-worker-remote-1" || bad "NL-H1 got $(helper_rc wa-worker-remote-1 "$R1")"
# ga-0jai1mb: no open session that carries the alias is itself the proof on a roster the sweep trusts (it answered 1, "not proven", before: the bead of a dead owner stayed held when a bare template name made it read as live)
[ "$(helper_rc wa-worker-remote-1 "$(roster "$(row wa-worker-remote-1 asleep true)")")" = 0 ] && ok "NL-H2 only a closed session: no open session carries the alias, roster trusted → 0" || bad "NL-H2"
[ "$(H_OK=0 helper_rc wa-worker-remote-1 "$(roster "$(row wa-worker-remote-1 asleep true)")")" = 1 ] && ok "NL-H2b … the same roster when the sweep did not trust it (_DEADWORKER_OK=0) → 1" || bad "NL-H2b"
[ "$(helper_rc wa-worker-remote-1 '')" = 1 ] && ok "NL-H3a empty roster → 1" || bad "NL-H3a"
[ "$(helper_rc wa-worker-remote-1 'not json')" = 1 ] && ok "NL-H3b roster that does not parse → 1" || bad "NL-H3b"
[ "$(helper_rc wa-worker-remote-1 '{"sessions":"x"}')" = 1 ] && ok "NL-H3c roster whose sessions is not a list → 1" || bad "NL-H3c"
[ "$(helper_rc wa-worker-remote-1 '{"other":[]}')" = 1 ] && ok "NL-H3d roster without a sessions key → 1" || bad "NL-H3d"
[ "$(helper_rc wa-worker-remote-1 "$(roster "$(row wa-worker-remote-1 __none__)")")" = 1 ] && ok "NL-H4 session without a state → 1" || bad "NL-H4"
[ "$(helper_rc wa-worker-remote-mbp-1 "$(roster "$(row wa-worker-remote-mbp-1 asleep)")")" = 1 ] && ok "NL-H5 mbp alias that a session carries is never proven dead (any state) → 1" || bad "NL-H5"
[ "$(helper_rc '' "$R1")" = 1 ] && ok "NL-H6 no alias → 1" || bad "NL-H6"
RA="$(roster "$(row wa-worker-remote-1 asleep)")"
[ "$(helper_rc wa-worker-remote-1 "$RA" "$(iso $((NOW - 60)))" $((NOW - 120)))" = 1 ] && ok "NL-H7 cached roster, claim touched after the blind spot → 1" || bad "NL-H7"
[ "$(helper_rc wa-worker-remote-1 "$RA" "$(iso $((NOW - 1200)))" $((NOW - 120)))" = 0 ] && ok "NL-H8 cached roster, claim older than the blind spot → 0" || bad "NL-H8"
[ "$(helper_rc wa-worker-remote-1 "$RA" "" $((NOW - 120)))" = 1 ] && ok "NL-H9 cached roster, no updated_at → 1" || bad "NL-H9"
[ "$(helper_rc wa-worker-remote-1 "$RA" "not a date" $((NOW - 120)))" = 1 ] && ok "NL-H9b cached roster, updated_at that does not read → 1" || bad "NL-H9b"
extract_fn _session_owner_all_dead > "$WORK/helper-only.sh"
_SESSIONS_JSON="$RA" _PILOT_ROSTER_BLIND_SINCE=1 bash -c '. "$1"; _session_owner_all_dead "$2" "$3"' _ "$WORK/helper-only.sh" wa-worker-remote-1 "$(iso $((NOW - 1200)))" >/dev/null 2>&1
[ "$?" = 1 ] && ok "NL-H10 cached roster and no way to ask whether the claim can be older than it (function not loaded) → 1" || bad "NL-H10"
_SESSIONS_JSON="$RA" _PILOT_ROSTER_BLIND_SINCE= bash -c '. "$1"; _session_owner_all_dead "$2" "$3"' _ "$WORK/helper-only.sh" wa-worker-remote-1 "$(iso $((NOW - 1200)))" >/dev/null 2>&1
[ "$?" = 0 ] && ok "NL-H11 live roster: the helper stands on its own (no other function needed) → 0" || bad "NL-H11"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
