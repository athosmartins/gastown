#!/usr/bin/env bash
# pilot-dispatcher.node-owner-bare-template.selftest.sh (ga-0jai1mb — the RARO the gate left on ga-a6t645j, gate_run ga-lkdc5ome)
#
# THE FINDING. The own-owner guard of _neverstarted_recover_db (ga-a6t645j) holds the bead of an owner that _session_is_live_builder calls live, unless _session_owner_all_dead proves
# every session of the alias dead. _session_is_live_builder answers through bead_state._match_live_session, whose reverse-prefix rule (assignee.startswith(s + '-')) lets a session that
# carries only a BARE template name vouch for any alias under it: the gate reviewer read 19 open asleep pool sessions with agent_name='ps-worker' off the live roster (gate_run ga-lkdc5ome; its measurement, not
# re-read by the builder: the mini 16 has no view of the city's roster, and the number moves with the roster), so ps-worker-remote-1 and
# ps-worker-awispdeadxyz (no session at all, or only a closed one) read as LIVE. _session_owner_all_dead only looks at sessions that carry the alias itself, finds none, and says
# "not proven": the bead is KEPT, sweep after sweep, though nothing builds it. (wa-worker-* and gastown.dog-* are unaffected today only because no row carries a bare 'wa-worker' /
# 'gastown.dog' identifier; the mechanism is the same.) The older fixtures (pilot-dispatcher.node-owner-liveness.selftest.sh) give every row agent_name = alias, so this shape was never run.
#
# THE RULE THIS PINS. A session that does not carry the alias is not that owner's builder: a sibling of the template that is up does not vouch for it (NL-C4 / NL-H1 already say so for
# another alias; this file says it for the bare template name). On a roster the sweep trusts (_DEADWORKER_OK=1, a list, not cached-blind for this claim) with no open session that carries
# the alias, the owner is proven dead and the bead goes on to the guards below and to the release — the same outcome NL-D1 gives when no bare identifier is in the way. The inert side
# stays: a session that carries the alias in any state but a dead one holds the bead; an untrusted, unreadable, non-list or cached-blind roster proves nothing.
#
# Runs the REAL _neverstarted_recover_db, _ns_label_blocks_release, _session_is_live_builder (with its python bridge, bead_state.py), _session_is_live, _session_is_asleep,
# _pilot_roster_claim_unseen and _session_owner_all_dead, cut out of pilot-dispatcher.sh, plus the roster assignments that build _LIVE_SESSION_IDS, _DEADWORKER_OK and
# _ASLEEP_SESSION_IDS, over a roster shaped like `gc session list --json`. Stubs: bd, the release helpers and the branch/worktree/crew probes, which only record what was called.
# No live bd/gc/Dolt/git.
#
# PILOT_DISPATCHER_UNDER_TEST=<file> runs it against another copy of the dispatcher (how it is run against the base one, and against mutants of the fix).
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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-bare-template.XXXXXX")" || { echo "FATAL: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
export PYTHONDONTWRITEBYTECODE=1   # the bridge imports bead_state.py: do not leave a __pycache__ in the worktree

# ── cut the real code out of the dispatcher ─────────────────────────────────────────────────────────────────────────────────
# vazio (the function is not in the file) → FATAL below, the extraction pattern drifted; falhou/ilegível (sed cannot read the file) → the same FATAL, an empty extraction is never a pass
extract_fn() { sed -n "/^$1() {/,/^}\$/p" "$DISPATCHER"; }
# the three assignments that turn the roster into _LIVE_SESSION_IDS, _DEADWORKER_OK and _ASLEEP_SESSION_IDS: from the first line of the first to the last of the third
extract_roster_vars() { awk '/^_LIVE_SESSION_IDS=\$\(/{f=1} f{print} /^_ASLEEP_SESSION_IDS=\$\(/{a=1} a&&/\|\| echo ""\)$/{exit}' "$DISPATCHER"; }

for fn in _pilot_roster_claim_unseen _session_is_live _session_is_asleep _session_is_live_builder _session_owner_all_dead _ns_label_blocks_release _neverstarted_recover_db; do
  [ -n "$(extract_fn "$fn")" ] || { echo "FATAL: $fn not found in $DISPATCHER (extraction pattern drifted)" >&2; exit 2; }
  extract_fn "$fn"
done > "$WORK/fns.sh"
extract_roster_vars > "$WORK/roster.sh"
grep -q '_ASLEEP_SESSION_IDS=' "$WORK/roster.sh" && grep -q '_DEADWORKER_OK=' "$WORK/roster.sh" || { echo "FATAL: roster assignments not found in $DISPATCHER (extraction pattern drifted)" >&2; exit 2; }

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
BORN=$((NOW - 1190))           # a session born 10 s after that claim (an alias-twin needs > 60 s, ga-d63o9n1)
FILLER='{"session_name":"mila-wa","name":"mila-wa","state":"active","closed":false}'   # a healthy town always has a live session: without one _DEADWORKER_OK is 0
CASEN=0

# row <alias> <state|__none__> [closed true|false] — a session that CARRIES the alias, as `gc session list --json` returns it (template = the alias without its slot number)
row() {
  local a="$1" s="$2" c="${3:-false}" tpl
  tpl="${a%-*}"
  jq -nc --arg a "$a" --arg s "$s" --argjson c "$c" --arg iso "$(iso "$BORN")" --arg tpl "$tpl" --arg sn "${tpl}-aw${RANDOM}${RANDOM}" --arg id "ga-r${RANDOM}${RANDOM}" \
    '{id:$id, name:$a, alias:$a, session_name:$sn, agent_name:$a, template:$tpl, state:$s, closed:$c, created_at:$iso} | if $s == "__none__" then del(.state) else . end'
}
# bare <template> <state|__none__> [closed true|false] — a pool row that carries NO alias: agent_name is the bare template name ('ps-worker'), the names are a pool wisp name. This is the
# shape the gate reviewer read 19 of off the live roster for ps-worker (gate_run ga-lkdc5ome), and the one every fixture of node-owner-liveness lacks.
bare() {
  local t="$1" s="$2" c="${3:-false}"
  jq -nc --arg t "$t" --arg s "$s" --argjson c "$c" --arg iso "$(iso "$BORN")" --arg sn "${t}-awisp${RANDOM}${RANDOM}" --arg id "ga-b${RANDOM}${RANDOM}" \
    '{id:$id, name:$sn, alias:"", session_name:$sn, agent_name:$t, template:$t, state:$s, closed:$c, created_at:$iso} | if $s == "__none__" then del(.state) else . end'
}
# pool <session_name> <state> — the pool worker that IS the owner when the assignee is its session name ('ps-worker-awispdeadxyz'): it carries the owner through session_name only
pool() {
  local sn="$1" s="$2" t="${1%%-awisp*}"
  jq -nc --arg t "$t" --arg s "$s" --arg iso "$(iso "$BORN")" --arg sn "$sn" --arg id "ga-p${RANDOM}${RANDOM}" \
    '{id:$id, name:$sn, session_name:$sn, agent_name:$t, template:$t, state:$s, closed:false, created_at:$iso}'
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

# live_rc <alias> <roster json> → rc of the REAL _session_is_live_builder on that roster (0 = a live builder, 1 = none), the premise of the finding
# vazio (the roster has no open session) → the bridge answers None and the bash check says 1; falhou/ilegível (no python3, no bead_state) → the bash check, which only reads exact identifiers
live_rc() {
  PILOT_BEAD_STATE_PY_OVERRIDE="$BSP" bash -c 'log() { :; }; warn() { :; }; _SESSIONS_JSON="$1"; . "$2"; . "$3"; _session_is_live_builder "$4" "$5"' _ "$2" "$WORK/roster.sh" "$WORK/fns.sh" "$1" "$CLAIM_ISO" >/dev/null 2>&1
  echo $?
}

# helper_rc <alias> <roster json> [<bead updated_at> [<blind-since epoch>]] → rc of _session_owner_all_dead on that roster (0 = proven dead, 1 = not proven, 127 = no such function).
# _DEADWORKER_OK is what the sweep computed from the roster (1 = a readable list with at least one open session); a call sets H_OK=<value> to change it, H_OK unset = 1, H_OK=NONE = not defined at all.
helper_rc() {
  local ok_env=("_DEADWORKER_OK=${H_OK-1}")
  [ "${H_OK-1}" = NONE ] && ok_env=()
  # vazio (H_OK=NONE: ok_env is empty) → env gets no assignment and the child has no _DEADWORKER_OK at all (BT-H8d); "${ok_env[@]}" of an EMPTY array aborts bash 3.2.57 (/bin/bash, the shell of the mini's daemons) under set -u
  # ("ok_env[@]: unbound variable", before it could print the rc), so the expansion is guarded: ${ok_env[@]+…} gives the same words on bash 3.2 and 5.x and nothing for an empty array. falhou/ilegível → n/a: nothing is read here
  env ${ok_env[@]+"${ok_env[@]}"} _SESSIONS_JSON="$2" _PILOT_ROSTER_BLIND_SINCE="${4:-}" bash -c '. "$1"; _session_owner_all_dead "$2" "${3:-}"' _ "$WORK/fns.sh" "$1" "${3:-}" >/dev/null 2>&1
  echo $?
}
want_rc() { # want_rc <label> <want rc> <got rc>
  if [ "$3" = "$2" ]; then ok "$1 → $3"; else bad "$1 → rc $3, want $2"; fi
}

PSN=ps-worker-remote-1            # the Hetzner ps node alias (the route the finding reaches today)
PSP=ps-worker-awispdeadxyz        # a pool owner named by its session name, the session gone
echo "pilot-dispatcher.node-owner-bare-template.selftest (ga-0jai1mb)"
echo "dispatcher under test: $DISPATCHER"

echo "Scenario: the premise — the liveness bridge calls the owner LIVE because a bare template name is a prefix of it, though no session carries the alias"
BARE3="$(roster "$(bare ps-worker asleep)" "$(bare ps-worker asleep)" "$(bare ps-worker asleep)")"
want_rc "BT-0a bare asleep ps-worker rows make $PSN read LIVE (the reverse-prefix rule)" 0 "$(live_rc $PSN "$BARE3")"
want_rc "BT-0b … and $PSP" 0 "$(live_rc $PSP "$BARE3")"
want_rc "BT-0c without the bare rows nothing vouches for $PSN (the NL-D1 shape)" 1 "$(live_rc $PSN "$(roster "$(row ps-worker-remote-3 active)")")"

echo "Scenario: the finding — no session carries the owner's alias, only bare-template rows → no builder → released (was kept forever)"
case_run "BT-A1 ps node alias, 3 asleep bare ps-worker rows" release $PSN "$BARE3"
case_run "BT-A2 pool owner named by its session name, same rows" release $PSP "$BARE3"
case_run "BT-A3 the owner's own session is closed, only bare rows are open" release $PSN "$(roster "$(row $PSN asleep true)" "$(bare ps-worker asleep)")"
for st in $DEAD_STATES stopped idle-timeout; do
  case_run "BT-A4 bare ps-worker row in dead state '$st'" release $PSN "$(roster "$(bare ps-worker $st)")"
done
for st in active creating start-pending draining; do
  case_run "BT-A5 a bare ps-worker sibling that is $st does not vouch for the owner" release $PSN "$(roster "$(bare ps-worker $st)" "$(bare ps-worker asleep)")"
done
case_run "BT-A6 another alias of the same template that is up does not vouch either" release $PSN "$(roster "$(row ps-worker-remote-3 active)" "$(bare ps-worker asleep)")"
echo "Scenario: the same mechanism for every alias the own-owner guard covers (the class, not the instance the gate cited)"
case_run "BT-A7 wa node alias, bare wa-worker-remote row" release wa-worker-remote-2 "$(roster "$(bare wa-worker-remote asleep)")"
case_run "BT-A8 wa node alias, bare wa-worker row" release wa-worker-remote-mini16-1 "$(roster "$(bare wa-worker asleep)")"
case_run "BT-A9 pool slot alias, bare gastown.dog row" release gastown.dog-2 "$(roster "$(bare gastown.dog asleep)")"
case_run "BT-A10 mbp alias with no session that carries it (the roster has none: inflight-reclaim-guard's \"gone\"), bare row" release wa-worker-remote-mbp-1 "$(roster "$(bare wa-worker-remote asleep)")"

echo "Scenario: a session that carries the alias still holds the bead in any state a dead list does not name (the inert side does not move)"
case_run "BT-B1 owner active + bare asleep rows" hold $PSN "$(roster "$(row $PSN active)" "$BARE3")"
for st in creating start-pending draining awake unknown __none__; do
  case_run "BT-B2 owner state '$st' + bare asleep rows" hold $PSN "$(roster "$(row $PSN $st)" "$(bare ps-worker asleep)")"
done
case_run "BT-B3 owner is a pool worker found through its session_name only (alias empty), active, among bare rows" hold $PSP "$(roster "$(pool $PSP active)" "$(bare ps-worker asleep)")"
case_run "BT-B4 owner's pool session asleep, bare rows around it → proven dead as always" release $PSP "$(roster "$(pool $PSP asleep)" "$(bare ps-worker asleep)")"
case_run "BT-B5 owner asleep + a newer incarnation active (the alias-twin known limit), bare rows" hold $PSN "$(roster "$(row $PSN asleep)" "$(row $PSN active)" "$(bare ps-worker asleep)")"
case_run "BT-B6 mbp alias asleep + bare rows: a notebook with its lid closed reads asleep, the hold stays" hold wa-worker-remote-mbp-1 "$(roster "$(row wa-worker-remote-mbp-1 asleep)" "$(bare wa-worker-remote asleep)")"

echo "Scenario: the roster came from the cache (ga-h3027mt) — a session opened in the last ~2 min can be missing from it, so \"no session carries the alias\" proves nothing for a claim touched since"
BLIND=$((NOW - 120))
CASE_BLIND_SINCE=$BLIND CASE_UPD_ISO="$(iso $((NOW - 60)))" case_run "BT-C1 claim touched 60 s ago, owner absent from the cached roster" hold $PSN "$BARE3"
CASE_BLIND_SINCE=$BLIND case_run "BT-C2 claim last touched 1200 s ago: a session opened before then would be listed" release $PSN "$BARE3"
CASE_BLIND_SINCE=$BLIND CASE_UPD_ISO="" case_run "BT-C3 the row carries no updated_at: not provable" hold $PSN "$BARE3"
CASE_UPD_ISO="$(iso $((NOW - 60)))" case_run "BT-C4 live roster, claim touched 60 s ago: nothing can be missing" release $PSN "$BARE3"

echo "Scenario: the helper on its own (0 = proven dead, 1 = not proven)"
RB="$BARE3"
want_rc "BT-H1 trusted roster, no open session carries the alias (bare rows only)" 0 "$(helper_rc $PSN "$RB")"
want_rc "BT-H2 trusted roster, nothing but the filler session" 0 "$(helper_rc $PSN "$(roster "$(row ps-worker-remote-3 active)")")"
want_rc "BT-H3 trusted roster, the only session of the alias is closed" 0 "$(helper_rc $PSN "$(roster "$(row $PSN asleep true)")")"
want_rc "BT-H4 trusted roster, the alias is carried by one asleep session" 0 "$(helper_rc $PSN "$(roster "$(row $PSN asleep)")")"
want_rc "BT-H5 trusted roster, the alias is carried by one active session" 1 "$(helper_rc $PSN "$(roster "$(row $PSN active)")")"
want_rc "BT-H6 trusted roster, mbp alias carried asleep" 1 "$(helper_rc wa-worker-remote-mbp-1 "$(roster "$(row wa-worker-remote-mbp-1 asleep)")")"
want_rc "BT-H7 trusted roster, mbp alias carried by nobody" 0 "$(helper_rc wa-worker-remote-mbp-1 "$RB")"
echo "  — absence proves death only on a roster the sweep trusted (_DEADWORKER_OK must be exactly 1):"
want_rc "BT-H8a _DEADWORKER_OK=0 (an unreadable or empty roster read)" 1 "$(H_OK=0 helper_rc $PSN "$RB")"
want_rc "BT-H8b _DEADWORKER_OK empty" 1 "$(H_OK= helper_rc $PSN "$RB")"
want_rc "BT-H8c _DEADWORKER_OK not the literal 1" 1 "$(H_OK=yes helper_rc $PSN "$RB")"
want_rc "BT-H8d _DEADWORKER_OK not defined (a harness that cut out only this function)" 1 "$(H_OK=NONE helper_rc $PSN "$RB")"
echo "  — and only on a roster that is a list:"
want_rc "BT-H9a empty roster" 1 "$(helper_rc $PSN '')"
want_rc "BT-H9b roster that does not parse" 1 "$(helper_rc $PSN 'not json')"
want_rc "BT-H9c sessions is a string" 1 "$(helper_rc $PSN '{"sessions":"x"}')"
want_rc "BT-H9d sessions key missing" 1 "$(helper_rc $PSN '{"other":[]}')"
want_rc "BT-H9e sessions is null" 1 "$(helper_rc $PSN '{"sessions":null}')"
want_rc "BT-H9f sessions is an object" 1 "$(helper_rc $PSN '{"sessions":{"a":{"state":"active","closed":false}}}')"
want_rc "BT-H9g top level is a list" 1 "$(helper_rc $PSN '[]')"
echo "  — the cached-roster rule still comes first:"
want_rc "BT-H10a cached roster, claim touched after the blind spot, alias absent" 1 "$(helper_rc $PSN "$RB" "$(iso $((NOW - 60)))" $((NOW - 120)))"
want_rc "BT-H10b cached roster, claim older than the blind spot, alias absent" 0 "$(helper_rc $PSN "$RB" "$(iso $((NOW - 1200)))" $((NOW - 120)))"
want_rc "BT-H10c cached roster, no updated_at, alias absent" 1 "$(helper_rc $PSN "$RB" "" $((NOW - 120)))"
want_rc "BT-H11 no alias given" 1 "$(helper_rc '' "$RB")"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
