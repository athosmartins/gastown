#!/usr/bin/env bash
# gate-guard-ga-ma34d8x-fetch-lock.selftest.sh — ga-ma34d8x (E1, audit ga-xegimg2): gate_fetch_origin, the guard's
# `git fetch origin main <branch>` for the children of a multi-marker sweep that share ONE rig clone.
# (The locked repro, gate-guard-ga-ma34d8x-fetch-collision.selftest.sh, proves the headline: one collision does not cost
# the measurement. This one locks the helper itself, and proves the test can fail.)
# (ga-91qjup8: this file writes the lock owner's pid BY HAND; the pid a real ( ... ) & child records, the 08/09 knob and the lock
# with no pid are in gate-guard-ga-91qjup8-fetch-lock-owner.selftest.sh, with its mutants in the -mutants file beside it.)
#   1 real concurrency: 8 helpers at once on one clone, three rounds with new commits on the origin: every one succeeds
#   2 a lock held by a LIVE owner is respected: no fetch while it is held, the fetch runs once it is released
#   3 a lock whose owner is dead is taken over (and left clean)
#   4 a wait that times out fetches anyway, and never breaks a live owner's lock
#   5 not a clone / empty arguments: rc 1, nothing hangs, nothing is left behind
#   6 the lock is released after a fetch that failed
#   7 one retry: a first failure is logged FETCH-RETRY and the second try decides; two failures log FETCH-FAILED and rc 1
#   8 MUTANTS — each reverts one rule in a copy of the guard; the matching case must then FAIL:
#        no lock (a fetch ran while a live owner held it) / no retry / no takeover of a dead owner's lock
# Runs under /bin/bash 3.2 (the interpreter launchd uses). Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

echo "== gate-guard-ga-ma34d8x-fetch-lock.selftest (ga-ma34d8x) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
REAL_GIT=$(command -v git) || { echo "FATAL: git missing"; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-ma34d8x-lock.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$WORK" in /?*) ;; *) echo "FATAL: unusable scratch path '$WORK'"; exit 1 ;; esac
finish() {
  if command -v safe-clean >/dev/null 2>&1 && safe-clean --check "$WORK" >/dev/null 2>&1; then safe-clean "$WORK" >/dev/null 2>&1
  else
    find "${WORK:?}" -type f -exec rm -f {} + >/dev/null 2>&1
    find "${WORK:?}" -depth -type d -exec rmdir {} + >/dev/null 2>&1 || echo "(scratch dir left behind: $WORK)"
  fi
}
trap finish EXIT

# a real bare origin, a build clone that pushes to it, and the rig clone the helper fetches into
ORIGIN="$WORK/origin.git"; BUILD="$WORK/build"; RIG="$WORK/rigclone"
git init -q --bare "$ORIGIN" && git -C "$ORIGIN" symbolic-ref HEAD refs/heads/main
mkdir -p "$BUILD" && git -C "$BUILD" init -q && git -C "$BUILD" symbolic-ref HEAD refs/heads/main
git -C "$BUILD" config user.email t@example.invalid; git -C "$BUILD" config user.name t; git -C "$BUILD" config commit.gpgsign false
echo base > "$BUILD/a.txt"; git -C "$BUILD" add -A && git -C "$BUILD" commit -q -m base
git -C "$BUILD" remote add origin "$ORIGIN" && git -C "$BUILD" push -q origin main
git -C "$BUILD" checkout -q -b feat && echo f >> "$BUILD/a.txt" && git -C "$BUILD" commit -q -am feat && git -C "$BUILD" push -q origin feat
git clone -q "$ORIGIN" "$RIG" 2>/dev/null
GD=$(git -C "$RIG" rev-parse --absolute-git-dir); LOCK="$GD/gate-fetch.lock.d"
push_news() { # new commits on main and feat, so the next fetch has refs to move
  git -C "$BUILD" checkout -q main && echo "$1" >> "$BUILD/a.txt" && git -C "$BUILD" commit -q -am "m$1" && git -C "$BUILD" push -q origin main
  git -C "$BUILD" checkout -q feat && echo "$1" >> "$BUILD/b.txt" && git -C "$BUILD" add -A && git -C "$BUILD" commit -q -m "f$1" && git -C "$BUILD" push -q origin feat
}

# git shim: logs every fetch ($SHIM_LOG), fails the first $SHIM_FAIL_FIRST of them (git's own ref-lock error), the rest are real
SHIM="$WORK/shim"; mkdir -p "$SHIM"
cat > "$SHIM/git" <<'SH'
#!/bin/bash
is_fetch=0
for a in "$@"; do [ "$a" = "fetch" ] && is_fetch=1; done
if [ "$is_fetch" = "1" ]; then
  echo "FETCH" >> "${SHIM_LOG:-/dev/null}"
  n=$(cat "$SHIM_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$SHIM_COUNT"
  if [ "$n" -le "${SHIM_FAIL_FIRST:-0}" ]; then
    echo "error: cannot lock ref 'refs/remotes/origin/main': is at aaaa but expected bbbb" >&2
    exit 1
  fi
fi
exec "$REAL_GIT" "$@"
SH
chmod +x "$SHIM/git"

# The cases run in a child bash that sources the guard (lib mode) under test: one file, run once per guard (the real one and
# the mutants), printing "PASS <name>" / "FAIL <name>: why". The helper's log() is a stub that records to $CASE_LOG.
CASES="$WORK/cases.sh"
cat > "$CASES" <<'CASES_EOF'
GATE_GUARD_LIB_ONLY=1 . "$GUARD_UNDER_TEST"
set +e
log() { echo "$*" >> "$CASE_LOG"; }
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1: $2"; }
export REAL_GIT
reset_shim() { : > "$SHIM_LOG"; echo 0 > "$SHIM_COUNT"; : > "$CASE_LOG"; export SHIM_FAIL_FIRST=0; }
live_lock() { mkdir "$LOCK" && echo "$$" > "$LOCK/pid"; }          # held by THIS shell: alive
drop_lock() { rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; }

case "$CASE" in
(concurrent)
  bad_n=0; r=0
  while [ "$r" -lt 3 ]; do
    r=$((r + 1)); push_news "$r$$"
    i=0; rm -f "$WORK"/p.*
    while [ "$i" -lt 8 ]; do i=$((i + 1)); ( gate_fetch_origin "$RIG" feat; echo $? > "$WORK/p.$i" ) & done
    wait
    for f in "$WORK"/p.*; do [ "$(cat "$f")" = "0" ] || bad_n=$((bad_n + 1)); done
  done
  [ "$bad_n" -eq 0 ] && pass "8 parallel fetches x3 rounds: all rc 0" || fail "8 parallel fetches x3 rounds" "$bad_n of 24 failed"
  [ -d "$LOCK" ] && fail "no lock left behind" "$LOCK still exists" || pass "no lock left behind"
  ;;
(lock-blocks)
  reset_shim; PATH="$SHIM:$PATH"; live_lock
  ( gate_fetch_origin "$RIG" feat; echo $? > "$WORK/lb.rc" ) &
  bg=$!; sleep 1
  [ ! -s "$SHIM_LOG" ] && pass "a live owner holds the lock: no fetch yet" || fail "a live owner holds the lock" "a fetch ran while it was held ($(wc -l < "$SHIM_LOG" | tr -d ' '))"
  drop_lock; wait "$bg"
  [ "$(cat "$WORK/lb.rc" 2>/dev/null)" = "0" ] && [ "$(wc -l < "$SHIM_LOG" | tr -d ' ')" = "1" ] && pass "released: the fetch ran once, rc 0" || fail "released lock" "rc=$(cat "$WORK/lb.rc" 2>/dev/null) fetches=$(wc -l < "$SHIM_LOG" | tr -d ' ')"
  [ -d "$LOCK" ] && drop_lock
  ;;
(stale-takeover)
  reset_shim; PATH="$SHIM:$PATH"
  sh -c 'echo $$' > "$WORK/deadpid"; mkdir "$LOCK"; cp "$WORK/deadpid" "$LOCK/pid"
  GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=2 gate_fetch_origin "$RIG" feat; rc=$?
  [ "$rc" = "0" ] && pass "a dead owner's lock: the fetch ran, rc 0" || fail "dead owner's lock" "rc=$rc"
  [ ! -d "$LOCK" ] && pass "the dead owner's lock was taken over and released (nothing left)" || fail "dead owner's lock" "the stale lock dir is still there"
  [ -d "$LOCK" ] && { rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; }
  ;;
(wait-times-out)
  reset_shim; PATH="$SHIM:$PATH"; live_lock
  s=$(date +%s); GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=1 gate_fetch_origin "$RIG" feat; rc=$?; e=$(date +%s)
  [ "$rc" = "0" ] && [ "$(wc -l < "$SHIM_LOG" | tr -d ' ')" = "1" ] && pass "a wait that times out fetches anyway (rc 0, one fetch, ~$((e - s))s)" || fail "wait times out" "rc=$rc fetches=$(wc -l < "$SHIM_LOG" | tr -d ' ')"
  [ -d "$LOCK" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ] && pass "a live owner's lock is never broken" || fail "live owner's lock" "it was removed or rewritten"
  drop_lock
  ;;
(not-a-clone)
  reset_shim; PATH="$SHIM:$PATH"; mkdir -p "$WORK/plain"
  GATE_GUARD_FETCH_RETRY_WAIT_SECONDS=0 gate_fetch_origin "$WORK/plain" feat; rc=$?
  [ "$rc" = "1" ] && pass "not a clone: rc 1" || fail "not a clone" "rc=$rc"
  : > "$SHIM_LOG"   # the not-a-clone call above fetched (and failed) twice: count from here
  gate_fetch_origin "" feat; r1=$?; gate_fetch_origin "$RIG" ""; r2=$?
  [ "$r1" = "1" ] && [ "$r2" = "1" ] && [ ! -s "$SHIM_LOG" ] || fail "empty arguments" "rc=$r1/$r2 fetches=$(wc -l < "$SHIM_LOG" | tr -d ' ')"
  [ "$r1" = "1" ] && [ "$r2" = "1" ] && [ ! -s "$SHIM_LOG" ] && pass "empty rig or empty branch: rc 1, nothing fetched"
  ;;
(releases-on-failure)
  reset_shim; PATH="$SHIM:$PATH"; export SHIM_FAIL_FIRST=99
  GATE_GUARD_FETCH_RETRY_WAIT_SECONDS=0 gate_fetch_origin "$RIG" feat; rc=$?
  [ "$rc" = "1" ] && pass "every try fails: rc 1" || fail "every try fails" "rc=$rc"
  [ ! -d "$LOCK" ] && pass "the lock is released after a failed fetch" || fail "lock after a failed fetch" "still held"
  [ -d "$LOCK" ] && drop_lock
  ;;
(one-retry)
  reset_shim; PATH="$SHIM:$PATH"; export SHIM_FAIL_FIRST=1
  GATE_GUARD_FETCH_RETRY_WAIT_SECONDS=0 gate_fetch_origin "$RIG" feat; rc=$?
  [ "$rc" = "0" ] && [ "$(wc -l < "$SHIM_LOG" | tr -d ' ')" = "2" ] && pass "first fetch collides, the retry works: rc 0 after 2 fetches" || fail "retry" "rc=$rc fetches=$(wc -l < "$SHIM_LOG" | tr -d ' ')"
  grep -q '^FETCH-RETRY .*cannot lock ref' "$CASE_LOG" && ! grep -q '^FETCH-FAILED' "$CASE_LOG" && pass "logged FETCH-RETRY with git's own message, no FETCH-FAILED" || fail "retry log" "[$(tr '\n' '|' < "$CASE_LOG" | cut -c1-200)]"
  reset_shim; export SHIM_FAIL_FIRST=99
  GATE_GUARD_FETCH_RETRY_WAIT_SECONDS=0 gate_fetch_origin "$RIG" feat; rc=$?
  [ "$rc" = "1" ] && [ "$(wc -l < "$SHIM_LOG" | tr -d ' ')" = "2" ] && pass "two failures: rc 1 after exactly 2 fetches (ONE retry, not a loop)" || fail "two failures" "rc=$rc fetches=$(wc -l < "$SHIM_LOG" | tr -d ' ')"
  grep -q '^FETCH-RETRY ' "$CASE_LOG" && grep -q '^FETCH-FAILED ' "$CASE_LOG" && pass "logged FETCH-RETRY then FETCH-FAILED" || fail "failure log" "[$(tr '\n' '|' < "$CASE_LOG" | cut -c1-200)]"
  ;;
esac
CASES_EOF

# run_case <guard file> <case> -> the PASS/FAIL lines on stdout
run_case() {
  env GUARD_UNDER_TEST="$1" CASE="$2" WORK="$WORK" RIG="$RIG" LOCK="$LOCK" REAL_GIT="$REAL_GIT" SHIM="$SHIM" \
      SHIM_LOG="$WORK/shim.log" SHIM_COUNT="$WORK/shim.count" CASE_LOG="$WORK/case.log" BUILD="$BUILD" \
      bash -c 'push_news() { git -C "$BUILD" checkout -q main && echo "$1" >> "$BUILD/a.txt" && git -C "$BUILD" commit -q -am "m$1" && git -C "$BUILD" push -q origin main; git -C "$BUILD" checkout -q feat && echo "$1" >> "$BUILD/b.txt" && git -C "$BUILD" add -A && git -C "$BUILD" commit -q -m "f$1" && git -C "$BUILD" push -q origin feat; }; . "$0"' "$CASES" 2>&1
}
report() { # report <guard> <case...>: prints each PASS/FAIL line as ok/bad
  local g="$1" c line; shift
  for c in "$@"; do
    while IFS= read -r line; do
      case "$line" in
        "PASS "*) ok "${line#PASS }" ;;
        "FAIL "*) bad "${line#FAIL }" ;;
        *) [ -z "$line" ] || echo "    | $line" ;;
      esac
    done < <(run_case "$g" "$c")
  done
}

echo "1. real concurrency on one clone"
report "$GUARD" concurrent
echo "2. a live owner's lock is respected"
report "$GUARD" lock-blocks
echo "3. a dead owner's lock is taken over"
report "$GUARD" stale-takeover
echo "4. a wait that times out"
report "$GUARD" wait-times-out
echo "5. not a clone / empty arguments"
report "$GUARD" not-a-clone
echo "6. the lock is released after a failed fetch"
report "$GUARD" releases-on-failure
echo "7. one retry"
report "$GUARD" one-retry

echo "8. mutants: the same cases must FAIL when a rule is reverted"
# mutant <name> <sed expression> <case> <fixed text the sed must hit exactly once> — the case must print a FAIL line
mutant() {
  local name="$1" expr="$2" case_="$3" anchor="$4" f="$WORK/mutant-$1.sh" out
  if [ "$(grep -cF -- "$anchor" "$GUARD")" != "1" ]; then bad "mutant '$name': anchor not found exactly once in the guard (the mutation would not apply)"; return; fi
  sed "$expr" "$GUARD" > "$f"
  if cmp -s "$GUARD" "$f"; then bad "mutant '$name' is identical to the guard (mutation did not apply)"; return; fi
  out=$(run_case "$f" "$case_")
  if printf '%s\n' "$out" | grep -q '^FAIL '; then ok "mutant '$name' is caught by case $case_"; else bad "mutant '$name' survived case $case_: [$(printf '%s' "$out" | tr '\n' '|' | cut -c1-160)]"; fi
}
mutant no-lock 's|^  \[ -n "\$_gd" \] \&\& _lock="\$_gd/gate-fetch.lock.d"$|  true|' lock-blocks '[ -n "$_gd" ] && _lock="$_gd/gate-fetch.lock.d"'
mutant no-retry 's|^  while \[ "\$_try" -le 2 \]; do$|  while [ "$_try" -le 1 ]; do|' one-retry 'while [ "$_try" -le 2 ]; do'
mutant no-takeover 's|\[ -n "\$_pid" \] \&\& ! kill -0 "\$_pid" 2>/dev/null|false|' stale-takeover '[ -n "$_pid" ] && ! kill -0 "$_pid" 2>/dev/null'

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
