#!/usr/bin/env bash
# pilot-dispatcher.resume-branch-cases.selftest.sh — ga-ngcvtac: the cases behind pilot-dispatcher.resume-branch.selftest.sh (that file is the
# repro of the bug and stays untouched). Class `resume` of _beadid_branch_signal: unmerged work, no owner, idle past PILOT_BRANCH_RESUME_AFTER_HOURS.
#   S1 the class: thresholds, orphan untouched, work shipped under rewritten shas stays vetoed, owner/salvage first, kill switch, git failure
#   S2 _filter_built keeps it and says so; gate label / needs-fix carve-out; `merged` stays vetoed but now says why (the EXCLUÍDO text is unchanged)
#   S3 the dispatch-time guard does not refuse it; S4 the note, the prompt block and the REAL dispatch-comment lines of dispatch_one
# Real git repos, the REAL functions cut out of the dispatcher, no bd/gc/network. PD_UNDER_TEST=<other pilot-dispatcher.sh> runs the same
# assertions against another tree ("fails before"). Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PD="${PD_UNDER_TEST:-$SELF_DIR/pilot-dispatcher.sh}"
LIB="${LIB_UNDER_TEST:-$SELF_DIR/delivery-branch-patterns.sh}"
PASS=0; FAIL=0; TAB=$'\t'; NL=$'\n'; EJ='{}'
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
[ -r "$PD" ] && [ -r "$LIB" ] || { echo "FATAL: $PD or $LIB missing" >&2; exit 2; }
command -v jq >/dev/null 2>&1 && command -v git >/dev/null 2>&1 || { echo "FATAL: jq and git are required" >&2; exit 2; }
REAL_GIT="$(command -v git)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/pilot-resume-cases-selftest.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
echo "── pilot-dispatcher resume-branch cases (ga-ngcvtac)${PD_UNDER_TEST:+ — UNDER TEST: $PD_UNDER_TEST} ──"

FNS="$TMP/fns.sh"; : > "$FNS"
for _fn in _delivery_branch_patterns_ready _delivery_branch_local_ref _delivery_branch_listed_ref _delivery_branch_remote_hit \
           _beadid_matched_crew_branch_ref _beadid_branch_signal _filter_built _ownership_guard_should_refuse \
           _beadid_has_live_worktree _beadid_dirty_worktrees resume_directive_for _resume_branch_line; do
  awk -v n="$_fn" '$0 ~ "^"n"\\(\\) *\\{" {f=1} f {print} f && /^}$/ {exit}' "$PD" >> "$FNS"
done
cat >> "$FNS" <<'STUBS'
_ownership_guard_repos() { return 0; }
_beadid_has_active_gate_artifact() { return 1; }
_beadid_has_open_gate_marker() { return 1; }
_ownership_guard_flag_orphan_branch() { :; }
_beadid_mentioned_in_attached_session() { return 1; }
_session_is_active_owner() { return 1; }
log() { printf '[pilot-dispatcher] %s\n' "$*"; }
warn() { printf '[pilot-dispatcher] WARN: %s\n' "$*"; }
timeout() { shift; "$@"; }
bd() { case " $* " in *" show "*) printf '[{"status":"open"}]' ;; esac; return 0; }
STUBS
bash -n "$FNS" 2>/dev/null || { echo "FATAL: extracted functions do not parse" >&2; exit 2; }

# fixture: rig clone R + bare origin. Every branch hangs off the same main commit; its commits are dated AGE seconds ago.
R="$TMP/rig"; N=0; NOW="$(date +%s)"
git init -q --bare "$TMP/origin.git"; git init -q "$R"
git -C "$R" config user.email t@t.invalid; git -C "$R" config user.name selftest
mkc() { # <message> <commit epoch> [file] — a new file each time, or the NAMED one with fixed content (a change that can be re-applied on main)
  N=$((N+1)); local f="${3:-f$N.txt}"; echo "${3:+same}${3:-$N}" > "$R/$f"; git -C "$R" add "$f"
  GIT_AUTHOR_DATE="@$2" GIT_COMMITTER_DATE="@$2" git -C "$R" commit -q -m "$1"
}
mkbr() { # <branch> <age seconds> [<age seconds> ...] — one commit per age, oldest first; the OLDEST is the file SAMEFILE names, when it is set
  local b="$1" a sf; local first=1; shift
  git -C "$R" checkout -q -b "$b" "$TIP"
  for a in $(printf '%s\n' "$@" | sort -rn); do
    sf=""; [ "$first" = 1 ] && sf="${SAMEFILE:-}"; first=0
    mkc "wip: $b" $((NOW - a)) $sf
  done
  git -C "$R" checkout -q "$MAINBR"
}
mkc "init" $((NOW - 9*86400)); MAINBR="$(git -C "$R" symbolic-ref --short HEAD)"
mkc "fix(wa-rsm04): delivered work" $((NOW - 8*86400)); DELIV="$(git -C "$R" rev-parse HEAD)"
mkc "chore: main moves on" $((NOW - 7*86400)); TIP="$(git -C "$R" rev-parse HEAD)"
git -C "$R" remote add origin "$TMP/origin.git"
mkbr crew/wa-worker/wa-c01 10800                 # 3 h idle, 1 commit not in main
mkbr crew/wa-worker/wa-c02 6900                  # 1 h 55 min: under the 2 h mark
mkbr crew/wa-worker/wa-c03 7500                  # 2 h 05 min: over it
mkbr crew/wa-worker/wa-c04 $((49*3600))          # past the 48 h orphan verdict
mkbr crew/wa-worker/wa-c05 10800 18000           # 2 commits (5 h and 3 h old)
mkbr crew/wa-worker/wa-c09 10800                 # salvage: the tip is the commit the reclaim guard saved
SAMEFILE=c06.txt mkbr crew/wa-worker/wa-c06 10800             # everything it holds will ship under other shas
SAMEFILE=c07.txt mkbr crew/wa-worker/wa-c07 10800 21600       # …and only its older commit will
git -C "$R" cherry-pick crew/wa-worker/wa-c06 >/dev/null 2>&1               # the gate's rebase+merge: same patch, new sha
git -C "$R" cherry-pick "crew/wa-worker/wa-c07~1" >/dev/null 2>&1
git -C "$R" push -q origin "HEAD:refs/heads/main" 2>/dev/null
mkbr crew/wa-worker/wa-c08 10800; git -C "$R" push -q origin crew/wa-worker/wa-c08 2>/dev/null; git -C "$R" branch -D crew/wa-worker/wa-c08 >/dev/null 2>&1
git -C "$R" fetch -q origin 2>/dev/null           # origin/main and origin/crew/wa-worker/wa-c08 (a branch that exists only as a fetched origin ref)
# a fixture that cannot show what it claims must stop the run, not pass it: c06 is shipped by patch (all of it), c07 half of it
[ "$(git -C "$R" cherry origin/main crew/wa-worker/wa-c06 | grep -c '^-')" = 1 ] && [ "$(git -C "$R" cherry origin/main crew/wa-worker/wa-c07 | grep -c '^+')" = 1 ] \
  || { echo "FATAL: the patch-equivalence fixture is not what it claims" >&2; exit 2; }
git -C "$R" branch fix/wa-rsm04-slug "$DELIV"     # delivered: its tip is in origin/main and a commit there names the bead
C09TIP="$(git -C "$R" rev-parse crew/wa-worker/wa-c09)"
mkdir -p "$TMP/shim"   # a git that fails when asked the subcommand $SHIM_FAIL, the real one otherwise
printf '#!/bin/sh\nfor a in "$@"; do [ -n "${SHIM_FAIL:-}" ] && [ "$a" = "$SHIM_FAIL" ] && { echo "fatal: shim says no" >&2; exit 128; }; done\nexec "%s" "$@"\n' "$REAL_GIT" > "$TMP/shim/git"
chmod +x "$TMP/shim/git"

RC=0; OUT=""; ERR=""
run() { # <env assignments> <snippet> → RC, OUT, ERR (RH = the resume hours; unset in the env = 2, empty = empty)
  RC=0
  OUT="$(env FNS="$FNS" LIB="$LIB" R="$R" $1 bash -c '
    set -euo pipefail
    . "$FNS"; . "$LIB"
    _OWNERSHIP_GUARD_REPOS="$R"; _NS_BRANCH_REPOS="$R"; _NS_RIG_LIST_OK=1; GC_CITY=/nonexistent; _DEADWORKER_OK=0
    PILOT_ORPHAN_BRANCH_STALE_HOURS=48; PILOT_BRANCH_RESUME_AFTER_HOURS="${RH-2}"; PILOT_TEST_GATE_OPEN_BEADS=""
    '"$2" 2>"$TMP/err")" || RC=$?
  ERR="$(cat "$TMP/err" 2>/dev/null)"
}
fld() { printf '%s' "$OUT" | cut -f"$1"; }                       # 1 class, 2 repo, 3 ref, 4 hours idle, 5 commits not in main
sig() { run "${2:-}" "_beadid_branch_signal $1 '${3:-$EJ}'"; }
eq()  { [ "$2" = "$3" ] && ok "$1" || bad "$1 — want '$2' got '$3'"; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 — '$2' not in: $(printf '%s' "$3" | head -c 240)" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 — '$2' unexpectedly in: $(printf '%s' "$3" | head -c 240)" ;; *) ok "$1" ;; esac; }
has "the shipped default is 2 hours" 'PILOT_BRANCH_RESUME_AFTER_HOURS="${PILOT_BRANCH_RESUME_AFTER_HOURS:-2}"' "$(cat "$PD")"

echo "── S1. _beadid_branch_signal ──"
sig wa-c01; eq "3 h idle, 1 commit not in main → resume, 3 h, 1 commit" "resume:3:1" "$(fld 1):$(fld 4):$(fld 5)"
eq "…the repo and the ref are in the answer" "$R${TAB}crew/wa-worker/wa-c01" "$(fld 2)${TAB}$(fld 3)"
sig wa-c02; eq "1 h 55 min (under the 2 h mark) → block: may still be in flight" "block" "$(fld 1)"
sig wa-c03; eq "2 h 05 min (over the mark) → resume" "resume" "$(fld 1)"
sig wa-c04; eq "49 h idle → orphan, and ONLY that (the 48 h verdict is untouched)" "orphan${TAB}$R${TAB}crew/wa-worker/wa-c04${TAB}2" "$OUT"
sig wa-c05; eq "two commits not in main → resume, 2 commits (the commits, not just 1)" "resume:2" "$(fld 1):$(fld 5)"
sig wa-c06; eq "every commit shipped under rewritten shas (the gate rebases): NOT resumed, stays block" "block" "$(fld 1)"
sig wa-c07; eq "one of its two commits shipped → resume, 1 commit" "resume:1" "$(fld 1):$(fld 5)"
sig wa-c08; eq "only a fetched origin ref, unmerged → resume, on the origin ref" "resume" "$(fld 1)"; has "…(origin/<name>)" "origin/crew/wa-worker/wa-c08" "$(fld 3)"
sig wa-c01 "" '{"id":"wa-c01","assignee":"batista-wa"}'; eq "an owner in the bead JSON → block, whatever the age" "block" "$(fld 1)"
sig wa-c09 "" "{\"id\":\"wa-c09\",\"metadata\":{\"pilot.salvage_sha\":\"$C09TIP\"}}"; eq "tip == the commit the reclaim guard saved → salvage still comes first" "salvage" "$(fld 1)"
sig wa-nobr; eq "no branch at all → rc 1, no class" "1:" "$RC:$OUT"
sig wa-c01 "RH=0";   eq "kill switch: PILOT_BRANCH_RESUME_AFTER_HOURS=0 → block, the veto of before" "block" "$(fld 1)"
sig wa-c01 "RH=abc"; eq "not a number → off (block), no abort" "0:block" "$RC:$(fld 1)"
sig wa-c01 "RH=";    eq "empty → off (block)" "block" "$(fld 1)"
run "" "unset PILOT_BRANCH_RESUME_AFTER_HOURS; _beadid_branch_signal wa-c01 '$EJ'"; eq "variable unset (a harness that never sets it) → off: the other selftests keep their meaning" "block" "$(fld 1)"
sig wa-c01 "RH=08";  eq "a zero-padded 08 is eight hours (no octal error): 3 h idle → block" "0:block" "$RC:$(fld 1)"
sig wa-c01 "SHIM_FAIL=cherry PATH=$TMP/shim:$PATH"; eq "git cherry fails → block: a failed answer is not 'has unshipped work'" "block" "$(fld 1)"

echo "── S2. _filter_built ──"
fb() { run "${2:-}" "printf '%s' '$1' | _filter_built | jq -c '[.[].id] | sort'"; }
fb '[{"id":"wa-c01","labels":[]},{"id":"wa-c02","labels":[]},{"id":"wa-c04","labels":[]},{"id":"wa-c06","labels":[]},{"id":"wa-nobr","labels":[]}]'
eq "kept: resume, orphan (as before), no branch; dropped: the 1 h 55 min branch and the all-shipped one" '["wa-c01","wa-c04","wa-nobr"]' "$OUT"
has   "the kept branch is said out loud: commits not in main, idle hours" "wa-c01 has branch refs/heads/crew/wa-worker/wa-c01 with 1 commit(s) not in origin/main, idle ~3h" "$ERR"
hasnt "…and it is NOT reported as EXCLUÍDO" "EXCLUÍDO wa-c01" "$ERR"
has   "control: the 1 h 55 min branch IS reported EXCLUÍDO" "EXCLUÍDO wa-c02 por _filter_built: branch refs/heads/crew/wa-worker/wa-c02 exists" "$ERR"
fb '[{"id":"wa-c01","labels":["gate:passed"]}]';     eq "a gate:* label still drops it" '[]' "$OUT"
fb '[{"id":"wa-c01","labels":["gate:needs-fix"]}]';  eq "gate:needs-fix keeps its own carve-out (candidate)" '["wa-c01"]' "$OUT"
fb '[{"id":"wa-c01","labels":[]}]' "RH=0";           eq "kill switch: dropped again" '[]' "$OUT"
has "…with the EXCLUÍDO line of before" "EXCLUÍDO wa-c01 por _filter_built: branch refs/heads/crew/wa-worker/wa-c01 exists" "$ERR"
fb '[{"id":"wa-rsm04","labels":[]}]'
eq "a MERGED branch (delivered) still vetoes its open bead — freeing it would build it twice" '[]' "$OUT"
has "…the EXCLUÍDO reason is byte for byte the old one (other tools parse it)" "EXCLUÍDO wa-rsm04 por _filter_built: branch refs/heads/fix/wa-rsm04-slug exists" "$ERR"
has "…and a line of its own says it is merged, so the bead needs closing" "wa-rsm04 has branch refs/heads/fix/wa-rsm04-slug merged into origin/main" "$ERR"
fb '[{"id":"wa-c01","labels":[]}]'; hasnt "no merged line for a resumed bead" "merged into origin/main" "$ERR"

echo "── S3. the dispatch-time guard ──"
guard() { run "" "_ownership_guard_should_refuse $1 '{\"id\":\"$1\",\"assignee\":\"\",\"labels\":[]}' /fake"; }
guard wa-c01; eq "resume → not refused (rc 1, silent)" "1:" "$RC:$OUT"
guard wa-c02; has "1 h 55 min → still refused" "branch:crew/wa-worker/wa-c02" "$OUT"

echo "── S4. the note, the prompt block and the dispatch comment ──"
note() { run "${2:-}" "_resume_branch_line $1 '$EJ'"; }
note wa-c01; has "the note says resume, not restart" "Resume, do not restart (ga-ngcvtac)" "$OUT"
has "…names the branch, the commits and the idle hours" "branch crew/wa-worker/wa-c01 (repo rig) already holds 1 commit(s) not in origin/main from an earlier builder; its last commit is ~3h old" "$OUT"
has "…says how to take it over (no -b)" "git worktree add <path> <branch>, no -b" "$OUT"; has "…and where it ends" "run gate-done from it" "$OUT"
for _b in wa-c02 wa-c04 wa-c06 wa-rsm04 wa-nobr; do note "$_b"; eq "no note for $_b (not class resume)" "0:" "$RC:$OUT"; done
note wa-c01 "SHIM_FAIL=cherry PATH=$TMP/shim:$PATH"; eq "…nor when git cannot answer" "0:" "$RC:$OUT"
run "" "resume_directive_for wa-c01"; has "prompt block for a resume bead" "## ⚠️ Resume the branch an earlier builder left (ga-ngcvtac)" "$OUT"
run "" "resume_directive_for wa-c02"; eq "prompt block: nothing for any other bead (byte for byte what it was)" "0:" "$RC:$OUT"
BODY="$(awk '/^dispatch_one\(\) *\{/ {f=1} f {print} f && /^}$/ {exit}' "$PD")"
WIRE="$(printf '%s\n' "$BODY" | awk '/^    local _rb_note$/ {f=1} f {print} f && /^    fi$/ {exit}')"
L_NOTE="$(printf '%s\n' "$BODY" | grep -n -F 'local _rb_note' | head -1 | cut -d: -f1)"
L_POST="$(printf '%s\n' "$BODY" | grep -n -F 'comment "$STORY_ID" "$DISPATCH_COMMENT"' | head -1 | cut -d: -f1)"
if [ -n "$WIRE" ] && [ -n "$L_NOTE" ] && [ -n "$L_POST" ] && [ "$L_NOTE" -lt "$L_POST" ]; then
  ok "dispatch_one adds the note before it posts the dispatch comment"
  wire() { run "${3:-}" "w() { $WIRE; printf '%s' \"\$DISPATCH_COMMENT\"; }; ${4:-}STORY_ID=$1; STORY='${2:-$EJ}'; DISPATCH_COMMENT=BASE; w"; }
  wire wa-c01; has "wiring: the note is appended to the comment, after what was there" "BASE${NL}Resume, do not restart (ga-ngcvtac): branch crew/wa-worker/wa-c01" "$OUT"
  wire wa-c02; eq "wiring: nothing to say → the comment is byte for byte what it was" "BASE" "$OUT"
  wire wa-c01 "$EJ" "" "_resume_branch_line() { return 7; }; ";  eq "wiring: the note function failing (rc 7) neither aborts dispatch nor changes the comment" "0:BASE" "$RC:$OUT"
  wire wa-c01 "$EJ" "" "unset -f _resume_branch_line; ";           eq "wiring: the note function not defined at all → the same" "0:BASE" "$RC:$OUT"
else bad "the dispatch-comment lines (local _rb_note … fi, before the comment post) were not found in dispatch_one (note at '${L_NOTE:-none}', post at '${L_POST:-none}')"; fi

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FAIL"; exit 1; }
