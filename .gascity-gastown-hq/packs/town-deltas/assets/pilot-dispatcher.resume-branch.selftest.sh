#!/usr/bin/env bash
# pilot-dispatcher.resume-branch.selftest.sh — ga-ngcvtac: a bead whose builder left commits on its branch and never ran
# gate-done (reclaimed: open, no owner, no gate marker, no gate:* label) stayed out of every sweep. _filter_built read "a delivery
# branch exists" as "built" until the branch tip was PILOT_ORPHAN_BRANCH_STALE_HOURS (48 h) old, and nothing resumed the work
# or said why (12 beads on 08/12). The rule now: unmerged work idle for more than PILOT_BRANCH_RESUME_AFTER_HOURS (2 h) is resumed.
#
# Real git repos, the REAL _filter_built / _beadid_branch_signal cut out of the dispatcher, no bd/gc/network.
# PD_UNDER_TEST=<path to another pilot-dispatcher.sh> runs the same assertions against a different tree: that is how
# "fails before the fix" is proven. More cases (classes, thresholds, guard, note): pilot-dispatcher.resume-branch-cases.selftest.sh.
# Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PD="${PD_UNDER_TEST:-$SELF_DIR/pilot-dispatcher.sh}"
LIB="${LIB_UNDER_TEST:-$SELF_DIR/delivery-branch-patterns.sh}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
[ -r "$PD" ] && [ -r "$LIB" ] || { echo "FATAL: $PD or $LIB missing" >&2; exit 2; }
command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || { echo "FATAL: jq and git are required" >&2; exit 2; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/pilot-resume-branch-selftest.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
echo "── pilot-dispatcher resume-branch (ga-ngcvtac)${PD_UNDER_TEST:+ — UNDER TEST: $PD_UNDER_TEST} ──"

# the REAL functions (signature line .. first top-level "}")
FNS="$TMP/fns.sh"; : > "$FNS"
for _fn in _delivery_branch_patterns_ready _delivery_branch_local_ref _delivery_branch_listed_ref _delivery_branch_remote_hit \
           _beadid_matched_crew_branch_ref _beadid_branch_signal _filter_built; do
  awk -v n="$_fn" '$0 ~ "^"n"\\(\\) *\\{" {f=1} f {print} f && /^}$/ {exit}' "$PD" >> "$FNS"
done
cat >> "$FNS" <<'STUBS'
_ownership_guard_repos() { return 0; }
_beadid_has_active_gate_artifact() { return 1; }
_beadid_has_open_gate_marker() { case " ${OPEN_MARKER_IDS:-} " in *" $1 "*) return 0 ;; esac; return 1; }
_ownership_guard_flag_orphan_branch() { :; }
log() { printf '[pilot-dispatcher] %s\n' "$*"; }
warn() { printf '[pilot-dispatcher] WARN: %s\n' "$*"; }
timeout() { shift; "$@"; }
STUBS
bash -n "$FNS" 2>/dev/null || { echo "FATAL: extracted functions do not parse" >&2; exit 2; }

# fixture: a rig clone R with a bare origin; every branch carries ONE commit of its own, dated AGE seconds ago
R="$TMP/rig"; N=0; NOW="$(date +%s)"
git init -q --bare "$TMP/origin.git"; git init -q "$R"
git -C "$R" config user.email t@t.invalid; git -C "$R" config user.name selftest
mkc() { # <message> <commit epoch>
  N=$((N+1)); echo "$N" > "$R/f$N.txt"; git -C "$R" add "f$N.txt"
  GIT_AUTHOR_DATE="@$2" GIT_COMMITTER_DATE="@$2" git -C "$R" commit -q -m "$1"
}
mkc "init" $((NOW - 9*86400))
MAINBR="$(git -C "$R" symbolic-ref --short HEAD)"
mkc "fix(wa-rsm04): delivered work" $((NOW - 8*86400))
mkc "chore: main moves on" $((NOW - 7*86400)); TIP="$(git -C "$R" rev-parse HEAD)"
git -C "$R" remote add origin "$TMP/origin.git"
git -C "$R" push -q origin "HEAD:refs/heads/main" 2>/dev/null; git -C "$R" fetch -q origin 2>/dev/null
mkbr() { # <branch> <age seconds>
  git -C "$R" checkout -q -b "$1" "$TIP"; mkc "wip: work of $1" $((NOW - $2)); git -C "$R" checkout -q "$MAINBR"
}
mkbr crew/wa-worker/wa-rsm01 10800    # 3 h idle, unmerged: the bug
mkbr crew/wa-worker/wa-rsm02 1800     # 30 min idle: may still be in flight
mkbr crew/wa-worker/wa-rsm03 10800    # 3 h idle, but an open gate marker holds it
mkbr crew/wa-worker/wa-rsm05 10800    # 3 h idle, but the bead has an owner
git -C "$R" branch fix/wa-rsm04-slug "$(git -C "$R" rev-parse "$MAINBR~1")"   # tip in origin/main, a commit there names the bead: delivered

fb() { # <env> <bead json array> → the kept ids; the log goes to ERR
  OUT="$(env FNS="$FNS" LIB="$LIB" R="$R" $1 bash -c '
    set -euo pipefail
    . "$FNS"; . "$LIB"
    _OWNERSHIP_GUARD_REPOS="$R"; _NS_BRANCH_REPOS="$R"; _NS_RIG_LIST_OK=1; GC_CITY=/nonexistent
    PILOT_ORPHAN_BRANCH_STALE_HOURS=48; PILOT_BRANCH_RESUME_AFTER_HOURS=2; PILOT_TEST_GATE_OPEN_BEADS=""
    printf "%s" "$1" | _filter_built | jq -c "[.[].id]"' _ "$2" 2>"$TMP/err")" || OUT="rc=$?"
  ERR="$(cat "$TMP/err" 2>/dev/null)"
}
eq() { [ "$2" = "$3" ] && ok "$1" || bad "$1 — want '$2' got '$3'"; }

fb "" '[{"id":"wa-rsm01","labels":[],"assignee":""}]'
eq "R1 unmerged work idle for 3 h, no owner/marker/label: kept for the next builder to resume (on the base: EXCLUÍDO … branch … exists)" '["wa-rsm01"]' "$OUT"
fb "" '[{"id":"wa-rsm02","labels":[],"assignee":""}]'
eq "R2 the same branch idle for 30 min may still be in flight: dropped" '[]' "$OUT"
fb "OPEN_MARKER_IDS=wa-rsm03" '[{"id":"wa-rsm03","labels":[],"assignee":""}]'
eq "R3 idle 3 h but an OPEN gate marker holds it (it is in the gate): dropped" '[]' "$OUT"
fb "" '[{"id":"wa-rsm05","labels":[],"assignee":"batista-wa"}]'
eq "R4 idle 3 h but the bead has an owner: dropped" '[]' "$OUT"
fb "" '[{"id":"wa-rsm04","labels":[],"assignee":""}]'
eq "R5 delivered (tip in origin/main, a commit there names the bead): dropped" '[]' "$OUT"

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FAIL"; exit 1; }
