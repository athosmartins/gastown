#!/usr/bin/env bash
# pilot-dispatcher.node-owner-release.selftest.sh (ga-a6t645j)
#
# ORIGIN: wa-aodasv8, 17/12. The node-first top-up gave the bead to wa-worker-remote-mini16-1 and stamped story:in-flight,
# pilot:dispatched and pilot.dispatched_at, but NO pilot.sling_bead. _neverstarted_recover_db only tests the liveness of a pool
# worker through the sling, and the crew check excludes pool identities, so at 1199s (no branch pushed yet) the bead was
# released with its builder alive; the next sweep dispatched a second builder on top of it.
#
# Runs the REAL _neverstarted_recover_db cut out of pilot-dispatcher.sh; the release helpers, the session roster and bd are
# stubs that only record what was called. No live bd/gc/Dolt/git.
#
# Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/pilot-dispatcher.sh"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found" >&2; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-node-owner.XXXXXX")" || { echo "FATAL: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT

extract_fn() { sed -n "/^$1() {/,/^}\$/p" "$DISPATCHER"; }
NS_FN="$(extract_fn _neverstarted_recover_db)"
LBL_FN="$(extract_fn _ns_label_blocks_release)"
[ -n "$NS_FN" ] && [ -n "$LBL_FN" ] || { echo "FATAL: extraction pattern drifted" >&2; exit 2; }

NOW=1794542500
STAMP=$((NOW - 1199))

# run_case <assignee> <live alias or ""> <roster trusted 0|1> <crew owner or ""> [sling]
# Leaves $RELEASED = yes|no (did the sweep try to take the flight labels off / clear the owner) and $ASKED (liveness calls).
run_case() {
  local asg="$1" live="$2" trusted="$3" crew="$4" sling="${5:-}" d="$WORK/c.$RANDOM$RANDOM"
  mkdir -p "$d"; : > "$d/writes"; : > "$d/asked"
  jq -nc --arg a "$asg" --arg stamp "$STAMP" --arg s "$sling" '[{id:"wa-node1", status:"in_progress", assignee:$a,
      updated_at:"2026-12-17T20:22:40Z", labels:["story:in-flight","pilot:dispatched"],
      metadata:({"pilot.dispatched_at":$stamp, "pilot.wa_node_alias":$a} + (if $s != "" then {"pilot.sling_bead":$s} else {} end))}]' > "$d/list.json"
  cat > "$d/run.sh" <<EOF
set -euo pipefail
warn() { :; }
log() { :; }
GC_CITY=/fake/city
PILOT_NEVERSTARTED_MINUTES=15
PILOT_NEVERSTARTED_OWNER_GRACE_HOURS=24
STALE_SLING_SECONDS=1800
_DEADWORKER_OK=$trusted
bd() {
  [ "\${1:-}" = "-C" ] && shift 2
  case "\${1:-}" in
    list) cat "$d/list.json" ;;
    show) if [ "\${2:-}" = ga-deadsling ]; then echo '[{"id":"ga-deadsling","status":"in_progress","assignee":"gastown.dog-9","labels":[]}]'; else cat "$d/list.json"; fi ;;
    *) echo "\$*" >> "$d/writes" ;;
  esac
}
_session_is_live_builder() { echo "\$1|\${2:-}" >> "$d/asked"; [ -n "$live" ] && [ "\$1" = "$live" ]; }
_beadid_live_crew_owner() { [ -n "$crew" ] && printf '%s' "$crew"; }
_beadid_has_branch() { return 1; }
_beadid_has_live_worktree() { return 1; }
_crew_progressed_since() { return 1; }
_sling_is_live() { return 1; }
_pilot_restore_approved() { return 0; }
_pilot_release_owner() { echo "release-owner \$2 \$3" >> "$d/writes"; }
$LBL_FN
$NS_FN
_neverstarted_recover_db /fake/db $NOW
echo DONE
EOF
  "${BASH:-bash}" "$d/run.sh" > "$d/out" 2> "$d/err"
  grep -q '^DONE$' "$d/out" || { bad "the sweep died: $(head -c 400 "$d/err")"; RELEASED=died; ASKED=""; return; }
  if grep -qE 'release-owner|label +remove' "$d/writes"; then RELEASED=yes; else RELEASED=no; fi
  ASKED="$(cat "$d/asked")"
}

echo "pilot-dispatcher.node-owner-release.selftest (ga-a6t645j)"

A=wa-worker-remote-mini16-1
run_case "$A" "$A" 1 ""
[ "$RELEASED" = no ] && ok "NO-1 (the incident) live mini16 builder, no sling, no branch yet: NOT released" || bad "NO-1 a live node builder's bead was released ($RELEASED)"
case "$ASKED" in *"$A|2026-12-17T20:22:40Z"*) ok "NO-1 the liveness check got the bead's updated_at (alias-twin rule stays on)";; *) bad "NO-1 liveness not asked with (alias, updated_at): '$ASKED'";; esac

run_case "$A" "" 1 ""
[ "$RELEASED" = yes ] && ok "NO-2 dead node session: still released" || bad "NO-2 a dead node session's bead was held ($RELEASED)"

run_case "$A" "" 0 ""
[ "$RELEASED" = no ] && ok "NO-3 roster untrustworthy: cannot prove the builder dead, KEPT" || bad "NO-3 released on an unreadable roster ($RELEASED)"

run_case "ps-worker-remote-2" "ps-worker-remote-2" 1 ""
[ "$RELEASED" = no ] && ok "NO-4 live ps node builder: NOT released" || bad "NO-4 released ($RELEASED)"

run_case "$A" "$A" 1 "" "ga-deadsling"
[ "$RELEASED" = no ] && ok "NO-5 live node builder with a stale pilot.sling_bead from an earlier dispatch: NOT released" || bad "NO-5 released ($RELEASED)"

run_case "" "" 1 ""
[ "$RELEASED" = yes ] && ok "NO-6 ownerless never-started bead: still released" || bad "NO-6 held ($RELEASED)"

# a bare template name is nobody's claim: it must not be held by whichever session of the template happens to live
run_case "wa-worker" "wa-worker" 1 ""
[ "$RELEASED" = yes ] && ok "NO-7 bare template as owner: still released" || bad "NO-7 held ($RELEASED)"

# a crew owner is judged by the crew check alone (phantom/owner-grace releases must keep firing)
run_case "batista-wa" "batista-wa" 1 ""
[ "$RELEASED" = yes ] && ok "NO-8 crew owner the crew check declined to keep: still released" || bad "NO-8 held by the pool-builder guard ($RELEASED)"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
