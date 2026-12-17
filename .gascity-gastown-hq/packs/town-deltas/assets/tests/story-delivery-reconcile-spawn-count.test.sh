#!/usr/bin/env bash
# story-delivery-reconcile-spawn-count.test.sh — ga-j9y2mt6 (P0 bug): the pre-deploy
# reconcile (Step 3.5, reconcile_untracked_for_ffpull) spawned ONE `git cat-file`
# process per untracked file of the runtime checkout. whatsapp_automation has ~36.9k
# untracked files and the mini runs at load 60-160, so the step took ~10 min per
# delivered story ("Runbook loaded" -> "Pre-deploy merge verification OK" gaps of
# 569 s / 596 s / 643 s in story-delivery.log on 17/12), and a sweep of 10 stories
# could not fit in the 10 min the acceptance asks for.
#
# What this proves, against the REAL function extracted from story-delivery.sh and a
# REAL git fixture (bare origin + clone), with a counting `git` shim on PATH:
#   S1 SPAWNS   — with 400 unrelated untracked files, the number of git processes the
#                 function starts stays under a small constant (it does not grow with
#                 the number of untracked files). Before the fix: >= 400.
#   S2 CONFLICT — an untracked file that DIFFERS from the incoming tracked version is
#                 still reported (rc 2, listed in RECONCILE_DIFF_LIST) and NOT removed.
#   S3 IDENTICAL— identical untracked duplicates (also one with a space in its path)
#                 are still backed up + removed and counted.
#   S4 LOCAL    — local-only untracked files (the 400 unrelated ones) are untouched.
#   S5 TREE     — an untracked FILE whose path is a DIRECTORY upstream still counts as a
#                 collision candidate (the old `cat-file -e` said yes for a tree too).
#   S6 FALLBACK — when the one-shot tree listing cannot be read (stubbed to fail), the
#                 function falls back to the old per-file check and still reports the
#                 same conflict (failed to read != nothing to reconcile).
#
# Runs with -e like story-delivery.sh itself; no `pipefail` at file level (ga-uel7sb).
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

REAL_GIT="$(command -v git)"
FUNC="$(sed -n '/^reconcile_untracked_for_ffpull() {/,/^}/p' "$DELIVERY")"
[ -n "$FUNC" ] || { echo "FAIL: could not extract reconcile_untracked_for_ffpull"; exit 1; }

T="$(mktemp -d)"
cleanup() { rm -f /tmp/*.backup.*."$$" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup EXIT

# --- fixture: origin (bare) + a runtime clone one commit behind ----------------------
g() { "$REAL_GIT" -c user.email=t@example.invalid -c user.name=t "$@"; }
g init -q --bare "$T/origin.git"
g clone -q "$T/origin.git" "$T/seed" 2>/dev/null
( cd "$T/seed"
  git checkout -q -b main 2>/dev/null || true
  echo base > base.txt; g add base.txt; g commit -q -m base
  g push -q origin HEAD:main )
g clone -q -b main "$T/origin.git" "$T/rt"

# incoming commit B: adds files the runtime already holds as UNTRACKED copies
( cd "$T/seed"
  echo same > same.txt
  mkdir -p "dir with space" subdir
  echo spaced > "dir with space/in side.txt"
  echo upstream-version > diff.txt
  echo nested > subdir/inner.txt          # upstream tracks the DIRECTORY subdir/
  g add -A; g commit -q -m incoming
  g push -q origin HEAD:main )

# runtime side: untracked copies + 400 unrelated local-only files
( cd "$T/rt"
  echo same > same.txt                                   # identical
  mkdir -p "dir with space"; echo spaced > "dir with space/in side.txt"   # identical, spaced
  echo LOCAL-EDIT > diff.txt                             # differs -> conflict
  mkdir -p junk
  i=0; while [ "$i" -lt 400 ]; do echo "$i" > "junk/f$i.txt"; i=$((i+1)); done )

# counting shim: every `git` the function starts leaves one line, then runs the real one
SHIM="$T/shim"; mkdir -p "$SHIM"
COUNT="$T/git.count"; : > "$COUNT"
cat > "$SHIM/git" <<EOF
#!/bin/sh
echo x >> "$COUNT"
if [ -n "\${SHIM_FAIL_LSTREE:-}" ]; then
  for a in "\$@"; do [ "\$a" = "ls-tree" ] && exit 128; done
fi
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$SHIM/git"

log()  { :; }
warn() { :; }
DRY_RUN=0
eval "$FUNC"

# fresh copy of the runtime for each scenario so the removals of S3 do not leak
snapshot_rt() { rm -rf "$T/rt.orig" 2>/dev/null || true; cp -R "$T/rt" "$T/rt.orig"; }
restore_rt()  { rm -rf "$T/rt"; cp -R "$T/rt.orig" "$T/rt"; }
snapshot_rt

# ---- S1..S5: normal path ---------------------------------------------------------
restore_rt
: > "$COUNT"; rc=0
PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
SPAWNS="$(wc -l < "$COUNT" | tr -d ' ')"

[ "$rc" = "2" ] && ok "S2 conflict: rc=2 for the untracked file that differs" || nok "S2 conflict rc" "got rc=$rc"
case " $RECONCILE_DIFF_LIST " in *" diff.txt "*) ok "S2 conflict: diff.txt listed in RECONCILE_DIFF_LIST" ;; *) nok "S2 diff list" "list='$RECONCILE_DIFF_LIST'" ;; esac
case " $RECONCILE_DIFF_LIST " in *" subdir/inner.txt "*|*" subdir "*) nok "S2 diff list has a path that is not a collision" "list='$RECONCILE_DIFF_LIST'" ;; *) ok "S2 conflict: only real collisions are listed" ;; esac
[ -f "$T/rt/diff.txt" ] && grep -q LOCAL-EDIT "$T/rt/diff.txt" && ok "S2 conflict: the differing file was NOT removed" || nok "S2 differing file was clobbered"
[ ! -e "$T/rt/same.txt" ] && ok "S3 identical: same.txt backed up + removed" || nok "S3 same.txt still there"
[ ! -e "$T/rt/dir with space/in side.txt" ] && ok "S3 identical: path with spaces backed up + removed" || nok "S3 spaced path still there"
[ "$RECONCILE_COUNT" = "2" ] && ok "S3 identical: RECONCILE_COUNT=2" || nok "S3 count" "RECONCILE_COUNT=$RECONCILE_COUNT"
[ "$(ls "$T/rt/junk" | wc -l | tr -d ' ')" = "400" ] && ok "S4 local-only files untouched (400/400)" || nok "S4 local-only files were touched"
if [ "$SPAWNS" -le 40 ]; then ok "S1 spawns: $SPAWNS git processes for 400+ untracked files (<= 40)"; else nok "S1 spawns: one git process per untracked file" "git started $SPAWNS times for ~405 untracked files (limit 40)"; fi

# ---- S5: untracked FILE where upstream has a DIRECTORY ---------------------------
restore_rt
rm -f "$T/rt/same.txt" "$T/rt/diff.txt"; rm -rf "$T/rt/dir with space"
echo "a file where upstream has a directory" > "$T/rt/subdir"
rc=0; PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
{ [ "$rc" = "2" ] && case " $RECONCILE_DIFF_LIST " in *" subdir "*) true ;; *) false ;; esac; } \
  && ok "S5 tree: untracked file over an upstream directory is still a collision (rc=2)" \
  || nok "S5 tree collision lost" "rc=$rc list='$RECONCILE_DIFF_LIST'"

# ---- S6: ls-tree unreadable -> fall back, same answer -----------------------------
restore_rt
rc=0; SHIM_FAIL_LSTREE=1 PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
{ [ "$rc" = "2" ] && case " $RECONCILE_DIFF_LIST " in *" diff.txt "*) true ;; *) false ;; esac && [ "$RECONCILE_COUNT" = "2" ]; } \
  && ok "S6 fallback: tree listing failed -> per-file check, same conflict + same count" \
  || nok "S6 fallback changed the answer" "rc=$rc count=$RECONCILE_COUNT list='$RECONCILE_DIFF_LIST'"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ]
