#!/usr/bin/env bash
# story-delivery-reconcile-degrade-warn.test.sh — ga-ejj8cpt (RARO findings of the gate run
# ga-x3hdk6v1 on ga-j9y2mt6). reconcile_untracked_for_ffpull (Step 3.5) now lists the upstream
# tree ONCE and walks only the untracked paths that also exist upstream. Two holes were left:
#
#   F1 SILENT-SLOW — if mktemp, ls-files, ls-tree or python3 fails, the function silently went
#      back to the old one-`git cat-file`-per-file walk (~36.9k spawns, ~10 min per story) with
#      no log line, so the P0 latency would come back invisible. It must `warn` which stage
#      failed and that the loop is in per-file mode. The answer (conflicts, count) must stay
#      the same as on the fast path.
#   F2 LIST-AS-EMPTY — if `exec 3< <list>` fails (EMFILE, temp dir deleted after the list was
#      written), `read` hits "Bad file descriptor", the loop runs zero times and the function
#      returned 0 as if nothing collided: an unreadable list read as an empty one. It must
#      notice the failed open, warn, and fall back to the per-file walk (same answer as F1).
#
# Runs against the REAL function extracted from story-delivery.sh and a REAL git fixture
# (bare origin + clone). Stage failures are injected with shims on PATH / TMPDIR.
#   N1 NORMAL     — healthy run: same answer as always and NO warn line.
#   D1 python3    — python3 shim exits 1.
#   D2 ls-tree    — git ls-tree exits 128.
#   D3 mktemp     — TMPDIR points at a path that cannot be created.
#   D4 ls-files   — git ls-files exits 128 (the list itself is unreadable: nothing to walk).
#   D5 exec 3<    — the candidate file disappears between the python3 step and the open.
# Each of D1-D3 and D5 must give the same answer as N1 (rc 2, diff.txt listed, count 2, the
# differing file not removed) AND at least one warn line naming the stage and "per-file".
#
# Runs with -e like story-delivery.sh itself; no `pipefail` at file level (ga-uel7sb).
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DELIVERY="$SCRIPT_DIR/../story-delivery.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

REAL_GIT="$(command -v git)"
REAL_PY="$(command -v python3)"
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
( cd "$T/seed"
  echo same > same.txt
  mkdir -p "dir with space"
  echo spaced > "dir with space/in side.txt"
  echo upstream-version > diff.txt
  g add -A; g commit -q -m incoming
  g push -q origin HEAD:main )
( cd "$T/rt"
  echo same > same.txt                                                    # identical
  mkdir -p "dir with space"; echo spaced > "dir with space/in side.txt"   # identical, spaced
  echo LOCAL-EDIT > diff.txt                                              # differs -> conflict
  mkdir -p junk; i=0; while [ "$i" -lt 20 ]; do echo "$i" > "junk/f$i.txt"; i=$((i+1)); done )

# --- shims: each failure is switched on by an env var ----------------------------------
SHIM="$T/shim"; mkdir -p "$SHIM"
cat > "$SHIM/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  [ "\$a" = "ls-tree" ]  && [ -n "\${SHIM_FAIL_LSTREE:-}" ]  && exit 128
  [ "\$a" = "ls-files" ] && [ -n "\${SHIM_FAIL_LSFILES:-}" ] && exit 128
done
exec "$REAL_GIT" "\$@"
EOF
cat > "$SHIM/python3" <<EOF
#!/bin/sh
[ -n "\${SHIM_FAIL_PY:-}" ] && exit 1
"$REAL_PY" "\$@" || exit \$?
# SHIM_DROP_CANDIDATES: the temp dir loses the candidate list right after python3 wrote it
# (the 'exec 3<' that follows must then fail to open it). argv: -I -c <code> <untracked> <tree>
if [ -n "\${SHIM_DROP_CANDIDATES:-}" ]; then
  for last in "\$@"; do :; done
  rm -f "\$(dirname "\$last")/candidates"
fi
exit 0
EOF
chmod +x "$SHIM/git" "$SHIM/python3"

WARNS="$T/warns.log"
log()  { :; }
warn() { echo "$*" >> "$WARNS"; }
DRY_RUN=0
eval "$FUNC"

snapshot_rt() { rm -rf "$T/rt.orig" 2>/dev/null || true; cp -R "$T/rt" "$T/rt.orig"; }
restore_rt()  { rm -rf "$T/rt"; cp -R "$T/rt.orig" "$T/rt"; : > "$WARNS"; }
snapshot_rt

# warn lines of the run that are about the fast path degrading (the CONFLICT warn is separate)
degrade_warns() { grep -v 'CONFLICT' "$WARNS" 2>/dev/null || true; }

# same answer as the healthy run: rc 2, diff.txt listed, 2 identical removed, local edit kept
same_answer() {  # $1 label, $2 rc
  if [ "$2" = "2" ] && case " $RECONCILE_DIFF_LIST " in *" diff.txt "*) true ;; *) false ;; esac \
     && [ "$RECONCILE_COUNT" = "2" ] && [ -f "$T/rt/diff.txt" ] && grep -q LOCAL-EDIT "$T/rt/diff.txt" \
     && [ ! -e "$T/rt/same.txt" ]; then
    ok "$1: same answer as the fast path (rc 2, diff.txt listed, count 2, local edit kept)"
  else
    nok "$1: the answer changed" "rc=$2 count=$RECONCILE_COUNT list='$RECONCILE_DIFF_LIST'"
  fi
}
# a degrade warn that names the stage ($2, regex) and says per-file mode
warned() {  # $1 label, $2 stage regex
  local w; w="$(degrade_warns)"
  if printf '%s\n' "$w" | grep -Eiq "$2" && printf '%s\n' "$w" | grep -qi 'per-file'; then
    ok "$1: warn names the stage and says per-file mode"
  else
    nok "$1: no warn naming the failed stage + per-file mode" "warns='${w:-<none>}'"
  fi
}

# ---- N1: healthy run -> same answer, no degrade warn --------------------------------------
restore_rt; rc=0
PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
same_answer "N1 normal" "$rc"
[ -z "$(degrade_warns)" ] && ok "N1 normal: no degrade warn on the fast path" || nok "N1 normal: warn on a healthy run" "warns='$(degrade_warns)'"

# ---- D1: python3 broken --------------------------------------------------------------------
restore_rt; rc=0
SHIM_FAIL_PY=1 PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
same_answer "D1 python3" "$rc"; warned "D1 python3" 'python'

# ---- D2: ls-tree fails ---------------------------------------------------------------------
restore_rt; rc=0
SHIM_FAIL_LSTREE=1 PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
same_answer "D2 ls-tree" "$rc"; warned "D2 ls-tree" 'ls-tree'

# ---- D3: mktemp cannot create its directory -------------------------------------------------
restore_rt; rc=0
TMPDIR="$T/does/not/exist" PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
same_answer "D3 mktemp" "$rc"; warned "D3 mktemp" 'mktemp'

# ---- D4: the untracked listing itself fails -> nothing to walk, but SAID out loud ------------
restore_rt; rc=0
SHIM_FAIL_LSFILES=1 PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
warned "D4 ls-files" 'ls-files'
[ -f "$T/rt/diff.txt" ] && grep -q LOCAL-EDIT "$T/rt/diff.txt" && [ -e "$T/rt/same.txt" ] \
  && ok "D4 ls-files: unreadable list removed nothing (inert)" || nok "D4 ls-files: something was removed on an unreadable list"

# ---- D5: the candidate list cannot be opened after it was written ---------------------------
restore_rt; rc=0
SHIM_DROP_CANDIDATES=1 PATH="$SHIM:$PATH" reconcile_untracked_for_ffpull "$T/rt" || rc=$?
same_answer "D5 exec 3<" "$rc"; warned "D5 exec 3<" 'open|exec|candidate'

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ]
