#!/usr/bin/env bash
# pilot-dispatcher.branch-lookup-cost.selftest.sh — ga-uqjepsu: the Pilot sweep took 25-35 min because every candidate that HAS a branch paid
# for the branch lookup again and again, and most of that bill was the NETWORK.
#
# Measured live (13/12, load ~107, 7 repos): _beadid_matched_crew_branch_ref asked origin (`git ls-remote`, 1-2 s a repo) for EVERY repo
# listed before the one holding the branch, then walked ~16 `for-each-ref` — 11-14 s a call. _filter_built had already matched the ref off
# the listing it holds, and then called the signal, which looked it up all over again: 78-234 s a candidate once the chain's repeats are
# added. The same sweep rewrote the pilot:orphan-branch label + comment on wa-y1t4ia.6.12/.13 every time `bd show` timed out, because an
# unanswered read looked like "no labels".
#
# The verdicts must not change (a wrong "not built" is a second builder on work that exists). Proved here, on the REAL function text cut out
# of the dispatcher, in a child bash under `set -euo pipefail`, with counting git/bd shims first on PATH and throw-away repos (no Dolt):
#   (1) _beadid_matched_crew_branch_ref: a ref held locally by a LATER repo is found with ZERO ls-remote; origin is asked only when no repo has the
#       ref locally (remote-only branch still found); none anywhere = rc 1; a repo that cannot be read = rc 2 (never "none");
#   (1b) _delivery_branch_local_ref names the same ref as before (fix/ over crew/*/, origin-only refs, the slash decoy = none) in <= 2 for-each-ref;
#   (2) _beadid_branch_signal with the ref handed in as $3: same class as without it (block / orphan), ZERO for-each-ref / ls-remote; an empty or
#       absent $3 still resolves by itself;
#   (3) _filter_built end to end, real signal: candidates with branches cost one ref listing per repo and no ls-remote at all;
#   (4) _ownership_guard_flag_orphan_branch: a `bd show` that does not answer writes NOTHING (the label + comment loop); an answer without the
#       label writes it once; an answer with it writes nothing;
#   (5) mutants: the per-repo ls-remote back, the signal ignoring $3, _filter_built not handing the ref in, the unreadable read treated as "no
#       labels" must each make THIS file fail.
# Env: BLC_DISPATCHER_UNDER_TEST points at a mutant; BLC_SKIP_MUTATION=1 skips (5). Exit 0 iff every check holds.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${BLC_DISPATCHER_UNDER_TEST:-$HERE/pilot-dispatcher.sh}"
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -r "$HERE/delivery-branch-patterns.sh" ] || { echo "FATAL: delivery-branch-patterns.sh missing next to the test" >&2; exit 2; }
REALGIT="$(command -v git)"; REALJQ="$(command -v jq)"
[ -n "$REALGIT" ] && [ -n "$REALJQ" ] || { echo "FATAL: git and jq are required" >&2; exit 2; }

P=0; F=0
ok()  { echo "  ok: $*"; P=$((P+1)); }
bad() { echo "  BAD: $*"; F=$((F+1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/ga-uqjepsu-blc.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fn() { sed -n "/^$1() {/,/^}\$/p" "$DISPATCHER"; }
DBR="$(fn _delivery_branch_patterns_ready)"; DBL="$(fn _delivery_branch_local_ref)"; DBH="$(fn _delivery_branch_remote_hit)"
DLR="$(fn _delivery_branch_listed_ref)"; MCR="$(fn _beadid_matched_crew_branch_ref)"; BS="$(fn _beadid_branch_signal)"
FB="$(fn _filter_built)"; HOM="$(fn _beadid_has_open_gate_marker)"; HAA="$(fn _beadid_has_active_gate_artifact)"
FLAG="$(fn _ownership_guard_flag_orphan_branch)"
for pair in "DBR:_delivery_branch_patterns_ready" "DBL:_delivery_branch_local_ref" "DBH:_delivery_branch_remote_hit" "DLR:_delivery_branch_listed_ref" \
            "MCR:_beadid_matched_crew_branch_ref" "BS:_beadid_branch_signal" "FB:_filter_built" "HOM:_beadid_has_open_gate_marker" \
            "HAA:_beadid_has_active_gate_artifact" "FLAG:_ownership_guard_flag_orphan_branch"; do
  v="${pair%%:*}"; [ -n "${!v}" ] || { echo "FATAL: ${pair#*:} not found in $DISPATCHER" >&2; exit 2; }
done

# ── throw-away repos ──────────────────────────────────────────────────────────────────────
gitq() { "$REALGIT" -c user.name=t -c user.email=t@t "$@"; }
mkrepo() { mkdir -p "$1"; gitq -C "$1" init -q -b main; gitq -C "$1" commit -q --allow-empty -m base; }
# R1: has an origin (so a lookup COULD go to the network) but no ref for the beads below. R2: holds the branches locally. R3: its origin
# holds a branch the clone never fetched (remote-only). R4: not a repo (cannot be listed).
R1="$TMP/r1"; R2="$TMP/r2"; R3="$TMP/r3"; R4="$TMP/r4-not-a-repo"; O1="$TMP/o1.git"; O3="$TMP/o3.git"
mkrepo "$R1"; mkrepo "$R2"; mkrepo "$R3"; mkdir -p "$R4"
"$REALGIT" init -q --bare "$O1"; "$REALGIT" init -q --bare "$O3"
gitq -C "$R1" remote add origin "$O1"; gitq -C "$R3" remote add origin "$O3"
gitq -C "$R1" push -q origin main 2>/dev/null
# a fresh, unmerged branch (own commit, just now) → class block
gitq -C "$R2" checkout -q -b "crew/w/b-two"; gitq -C "$R2" commit -q --allow-empty -m two
gitq -C "$R2" checkout -q main
# an old, unmerged, unassigned branch: tip committed in 2020 → class orphan
gitq -C "$R2" checkout -q -b "fix/b-old-x"; GIT_COMMITTER_DATE="2020-01-01T00:00:00Z" GIT_AUTHOR_DATE="2020-01-01T00:00:00Z" gitq -C "$R2" commit -q --allow-empty -m old
gitq -C "$R2" checkout -q main
# priority / origin-only / decoy shapes for the local ref lookup (§1b)
gitq -C "$R2" branch "fix/b-pri-x"; gitq -C "$R2" branch "crew/w/b-pri"; gitq -C "$R2" branch "fix/b-dec-x/y"
gitq -C "$R2" update-ref "refs/remotes/origin/feat/b-orig" main
# a branch that exists ONLY on R3's origin
gitq -C "$R3" checkout -q -b "fix/b-remote-only"; gitq -C "$R3" commit -q --allow-empty -m r; gitq -C "$R3" push -q origin "fix/b-remote-only" 2>/dev/null
gitq -C "$R3" checkout -q main; gitq -C "$R3" branch -q -D "fix/b-remote-only"; gitq -C "$R3" update-ref -d "refs/remotes/origin/fix/b-remote-only" 2>/dev/null
# origin/main for the signal's merge-base probes
for r in "$R2" "$R3"; do gitq -C "$r" update-ref refs/remotes/origin/main main; done
gitq -C "$R2" update-ref refs/remotes/origin/main main

BIN="$TMP/bin"; mkdir -p "$BIN"; GITLOG="$TMP/git.log"; BDLOG="$TMP/bd.log"
cat > "$BIN/git" <<EOF
#!/bin/bash
echo "\$*" >> "$GITLOG"
exec "$REALGIT" "\$@"
EOF
# bd shim: BDMODE = fail (no answer) | empty ([]) | nolabel (row without the label) | flagged (row WITH the label); `list` answers [] (no gate marker)
cat > "$BIN/bd" <<EOF
#!/bin/bash
echo "\$*" >> "$BDLOG"
case " \$* " in
  *" list "*) echo '[]'; exit 0 ;;
  *" show "*)
    case "\${BDMODE:-nolabel}" in
      fail)    exit 1 ;;
      empty)   echo '[]'; exit 0 ;;
      nolabel) echo '[{"id":"b-old","labels":["ctx:ready"]}]'; exit 0 ;;
      flagged) echo '[{"id":"b-old","labels":["ctx:ready","pilot:orphan-branch"]}]'; exit 0 ;;
    esac ;;
esac
exit 0
EOF
chmod +x "$BIN/git" "$BIN/bd"
count() { if [ -f "$1" ]; then grep -c -- "$2" "$1" 2>/dev/null || true; else echo 0; fi; }

# run <repos newline list> <script body> → stdout in $OUT, rc in $RC; git/bd logs reset first
run() {
  : > "$GITLOG"; : > "$BDLOG"
  PATH="$BIN:$PATH" PILOT_ORPHAN_BRANCH_STALE_HOURS=72 /bin/bash -c "
set -euo pipefail
log()  { echo \"[pilot-dispatcher] \$*\"; }
warn() { echo \"[pilot-dispatcher] WARN: \$*\"; }
GC_CITY='$TMP/city'
source '$HERE/delivery-branch-patterns.sh'
$DBR
$DBL
$DBH
$DLR
$MCR
$BS
$HOM
$HAA
$FB
$FLAG
_ownership_guard_repos() { :; }
_OWNERSHIP_GUARD_REPOS='$1'
$2" > "$TMP/out" 2> "$TMP/err"
  RC=$?; OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"
}
TAB=$'\t'

echo "== pilot-dispatcher.branch-lookup-cost.selftest (ga-uqjepsu) =="

echo "-- 1. the branch lookup asks the network only when no repo has the ref locally --"
REPOS_12="$R1
$R2"
run "$REPOS_12" 'rc=0; _beadid_matched_crew_branch_ref b-two || rc=$?; printf "|rc=%s" "$rc"'
if [ "$OUT" = "$R2${TAB}crew/w/b-two|rc=0" ]; then ok "b-two found in the LATER repo: $OUT"; else bad "b-two: got [$OUT] want [$R2${TAB}crew/w/b-two|rc=0] err=$ERR"; fi
LR="$(count "$GITLOG" 'ls-remote')"
[ "$LR" = 0 ] && ok "no ls-remote for a ref a repo holds locally (R1 has an origin and was NOT asked)" || bad "ls-remote ran $LR time(s) although R2 holds the ref locally"
run "$REPOS_12
$R3" 'rc=0; _beadid_matched_crew_branch_ref b-remote-only || rc=$?; printf "|rc=%s" "$rc"'
if [ "$OUT" = "$R3${TAB}|rc=0" ]; then ok "a branch only origin knows is still found (repo, no ref): $OUT"; else bad "b-remote-only: got [$OUT] want [$R3${TAB}|rc=0] err=$ERR"; fi
[ "$(count "$GITLOG" 'ls-remote')" -ge 1 ] && ok "…and that one DID go to origin" || bad "the remote-only branch was found without asking origin?"
run "$REPOS_12" 'rc=0; _beadid_matched_crew_branch_ref b-nowhere || rc=$?; printf "|rc=%s" "$rc"'
[ "$OUT" = "|rc=1" ] && ok "no repo, no origin has it: rc 1 (looked, none)" || bad "b-nowhere: got [$OUT] want [|rc=1]"
run "$REPOS_12
$R4" 'rc=0; _beadid_matched_crew_branch_ref b-nowhere || rc=$?; printf "|rc=%s" "$rc"'
[ "$OUT" = "|rc=2" ] && ok "a repo that cannot be read, nothing found elsewhere: rc 2 (could not tell, never 'none')" || bad "unreadable repo: got [$OUT] want [|rc=2]"
run "$R4
$R2" 'rc=0; _beadid_matched_crew_branch_ref b-two || rc=$?; printf "|rc=%s" "$rc"'
[ "$OUT" = "$R2${TAB}crew/w/b-two|rc=0" ] && ok "an unreadable repo ahead of the holder does not hide the branch" || bad "unreadable-first: got [$OUT]"

echo "-- 1b. _delivery_branch_local_ref: one listing and an in-memory pick, same answers as the glob walk --"
lref() { # <bead> <want stdout|rcN>
  run "$R2" 'rc=0; out=$(_delivery_branch_local_ref "'"$R2"'" "'"$1"'") || rc=$?; printf "%s|rc=%s" "$out" "$rc"'
}
lref b-pri;  [ "$OUT" = "refs/heads/fix/b-pri-x|rc=0" ] && ok "fix/ outranks crew/*/: $OUT" || bad "b-pri: got [$OUT] err=$ERR"
FER="$(count "$GITLOG" 'for-each-ref')"; [ "$FER" -le 2 ] && ok "…in $FER for-each-ref (the glob walk took 1 + up to 14)" || bad "b-pri took $FER for-each-ref calls (want <= 2)"
lref b-orig; [ "$OUT" = "refs/remotes/origin/feat/b-orig|rc=0" ] && ok "an origin-only ref keeps its refs/remotes/origin/ name: $OUT" || bad "b-orig: got [$OUT]"
lref b-dec;  [ "$OUT" = "|rc=1" ] && ok "fix/<id>-x/y is no delivery (git's glob does not cross a '/'): rc 1" || bad "b-dec: got [$OUT]"
lref b-none; [ "$OUT" = "|rc=1" ] && ok "no ref: rc 1" || bad "b-none: got [$OUT]"

echo "-- 2. the signal takes the ref it is handed: same verdict, no lookup --"
run "$REPOS_12" 'rc=0; _beadid_branch_signal b-two "{\"assignee\":\"\"}" || rc=$?; printf "|rc=%s" "$rc"'
WANT_BLOCK="block${TAB}crew/w/b-two|rc=0"
[ "$OUT" = "$WANT_BLOCK" ] && ok "without \$3 (resolves itself): $OUT" || bad "no \$3: got [$OUT] want [$WANT_BLOCK] err=$ERR"
FER_SELF="$(count "$GITLOG" 'for-each-ref')"
run "$REPOS_12" 'rc=0; _beadid_branch_signal b-two "{\"assignee\":\"\"}" "'"$R2$TAB"'crew/w/b-two" || rc=$?; printf "|rc=%s" "$rc"'
[ "$OUT" = "$WANT_BLOCK" ] && ok "with \$3: the same verdict ($OUT)" || bad "with \$3: got [$OUT] want [$WANT_BLOCK] err=$ERR"
FER_GIVEN="$(count "$GITLOG" 'for-each-ref')"; LR_GIVEN="$(count "$GITLOG" 'ls-remote')"
if [ "$FER_GIVEN" = 0 ] && [ "$LR_GIVEN" = 0 ] && [ "$FER_SELF" -ge 1 ]; then ok "with \$3: 0 for-each-ref, 0 ls-remote (resolving alone costs $FER_SELF for-each-ref)"; else bad "with \$3: for-each-ref=$FER_GIVEN ls-remote=$LR_GIVEN (alone: $FER_SELF) — the lookup is repeated"; fi
run "$REPOS_12" 'rc=0; _beadid_branch_signal b-old "{\"assignee\":\"\"}" "'"$R2$TAB"'fix/b-old-x" || rc=$?; printf "|rc=%s" "$rc"'
case "$OUT" in "orphan${TAB}$R2${TAB}fix/b-old-x${TAB}"[0-9]*"|rc=0") ok "an old unmerged unowned branch handed in is still an orphan: $OUT" ;; *) bad "orphan with \$3: got [$OUT] err=$ERR" ;; esac
run "$REPOS_12" 'rc=0; _beadid_branch_signal b-two "{\"assignee\":\"\"}" "'"$R2$TAB"'" || rc=$?; printf "|rc=%s" "$rc"'
if [ "$OUT" = "$WANT_BLOCK" ] && [ "$(count "$GITLOG" 'for-each-ref')" -ge 1 ]; then ok "a \$3 with no ref in it resolves by itself ($OUT)"; else bad "empty-ref \$3: got [$OUT] for-each-ref=$(count "$GITLOG" 'for-each-ref')"; fi
run "$REPOS_12" 'rc=0; _beadid_branch_signal b-two "{\"assignee\":\"\"}" "" || rc=$?; printf "|rc=%s" "$rc"'
[ "$OUT" = "$WANT_BLOCK" ] && ok "an empty \$3 resolves by itself ($OUT)" || bad "empty \$3: got [$OUT]"

echo "-- 3. _filter_built, real signal: a candidate with a branch costs no repo-wide lookup and no network --"
CANDS='[{"id":"b-two","labels":["ctx:ready"]},{"id":"b-fresh","labels":["ctx:ready"]},{"id":"b-nope","labels":["ctx:ready"]}]'
printf '%s' "$CANDS" > "$TMP/in.json"
run "$REPOS_12" '_out=$(cat "'"$TMP"'/in.json" | _filter_built); printf "%s" "$_out" | jq -c "[.[].id] | sort"'
if [ "$RC" = 0 ] && [ "$OUT" = '["b-fresh","b-nope"]' ]; then ok "verdict: b-two (branch, unmerged, fresh → block) dropped; b-fresh, b-nope kept"; else bad "filter verdict: rc=$RC out=[$OUT] err=$ERR"; fi
LR="$(count "$GITLOG" 'ls-remote')"; FER="$(count "$GITLOG" 'for-each-ref')"
[ "$LR" = 0 ] && ok "no ls-remote in the whole filter" || bad "_filter_built ran ls-remote $LR time(s)"
# one listing per repo (2 repos) — the lookup of b-two must not add a for-each-ref of its own
[ "$FER" = 2 ] && ok "for-each-ref: $FER = one listing per repo, nothing per candidate" || bad "for-each-ref ran $FER times (want 2: one listing per repo)"

echo "-- 4. flagging an orphan branch writes only on an ANSWERED read that lacks the label --"
flag() { # <BDMODE>
  : > "$BDLOG"
  BDMODE="$1" PATH="$BIN:$PATH" /bin/bash -c "
set -euo pipefail
GC_CITY='$TMP/city'
$FLAG
_ownership_guard_flag_orphan_branch b-old '$TMP/city' '$R2${TAB}fix/b-old-x${TAB}5'" >/dev/null 2>&1
  LBL="$(count "$BDLOG" 'label add')"; CMT="$(count "$BDLOG" ' comment ')"
}
flag fail;    [ "$LBL$CMT" = "00" ] && ok "bd show gave no answer: nothing written (no label, no comment)" || bad "unanswered read wrote: label=$LBL comment=$CMT"
flag empty;   [ "$LBL$CMT" = "00" ] && ok "bd show answered [] (no row): nothing written" || bad "empty answer wrote: label=$LBL comment=$CMT"
flag nolabel; [ "$LBL$CMT" = "11" ] && ok "answered, label absent: the label and ONE comment are written" || bad "answered without label: label=$LBL comment=$CMT (want 1/1)"
flag flagged; [ "$LBL$CMT" = "00" ] && ok "answered, label already there: nothing written (idempotent)" || bad "already flagged wrote: label=$LBL comment=$CMT"

if [ "${BLC_SKIP_MUTATION:-0}" != "1" ] && [ -z "${BLC_DISPATCHER_UNDER_TEST:-}" ]; then
  echo "-- 5. mutation controls: each reverts one property and THIS file must fail --"
  mutate() { # <name> <old> <new>
    python3 -I - "$DISPATCHER" "$TMP/mut-$1.sh" "$2" "$3" <<'PY'
import sys
t = open(sys.argv[1], encoding="utf-8").read()
t2 = t.replace(sys.argv[3], sys.argv[4], 1)
if t2 == t:
    print("ANCHOR NOT FOUND: " + sys.argv[3]); sys.exit(3)
open(sys.argv[2], "w", encoding="utf-8").write(t2)
PY
  }
  expect_reject() { # <name> <what the mutant breaks>
    if [ ! -s "$TMP/mut-$1.sh" ]; then bad "mutant $1 could not be built (anchor drifted)"; return; fi
    BLC_DISPATCHER_UNDER_TEST="$TMP/mut-$1.sh" BLC_SKIP_MUTATION=1 bash "$HERE/$(basename "${BASH_SOURCE[0]}")" >"$TMP/mut-$1.out" 2>&1 \
      && bad "mutant $1 ($2) was NOT rejected" || ok "mutant $1 ($2) is rejected"
  }
  # M1: origin is asked repo by repo again, before the next repo's local refs are read
  mutate perrepo '  done <<< "$_repos"
  while IFS= read -r _repo; do
    [ -n "$_repo" ] && [ -d "$_repo" ] || continue
    _rc=0
    _delivery_branch_remote_hit' '    _rc=0
    _delivery_branch_remote_hit'
  expect_reject perrepo "ls-remote asked for every repo ahead of the one holding the branch"
  # M2: the signal ignores the ref it is handed
  mutate ignore3 'if [ -n "${3:-}" ] && [ -n "${3#*$'"'"'\t'"'"'}" ] && [ -z "${PILOT_TEST_CREW_BRANCH_BEADS+x}" ]; then' 'if false; then'
  expect_reject ignore3 "the signal looks the branch up again although it was handed"
  # M3: _filter_built matches the ref and then does not hand it to the signal
  mutate nohand '_bf_signal="$(_beadid_branch_signal "$id" "$_bf_json" "$_bf_rt")"' '_bf_signal="$(_beadid_branch_signal "$id" "$_bf_json")"'
  expect_reject nohand "_filter_built does not pass the matched ref on"
  # M5: the local ref lookup goes back to the glob walk (1 + up to 14 for-each-ref)
  mutate walk '  if type _delivery_branch_listed_ref >/dev/null 2>&1; then
    _rc=0
    _refs=$(git -C "$_repo" for-each-ref --format='"'"'%(refname)'"'"' "${_pats[@]}"' '  if false; then
    _rc=0
    _refs=$(git -C "$_repo" for-each-ref --format='"'"'%(refname)'"'"' "${_pats[@]}"'
  expect_reject walk "the local ref lookup walks every glob with its own for-each-ref"
  # M4: an unanswered bd show is read as "no labels" → label + comment rewritten every sweep
  mutate unreadable 'case "$_cur_labels" in L:*) ;; *) return 0 ;; esac' ':'
  expect_reject unreadable "an unanswered read is taken for 'label absent'"
fi

echo
echo "== branch-lookup-cost: $P passed, $F failed =="
[ "$F" -eq 0 ]
