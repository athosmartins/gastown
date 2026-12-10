#!/usr/bin/env bash
# gate-guard-ga-91qjup8-fetch-lock-owner.selftest.sh — ga-91qjup8 (achados RARO do gate em ga-ma34d8x, run ga-fydfn4s): o trinco do
# gate_fetch_origin (um fetch por vez por clone: mkdir em <git-dir>/gate-fetch.lock.d) com os três defeitos que o selftest irmão
# (gate-guard-ga-ma34d8x-fetch-lock.selftest.sh) não via: ele grava o pid do dono À MÃO (um pid morto escrito no arquivo) e nunca
# deixa a FUNÇÃO tomar a trava num filho ( ... ) & da varredura, que é onde os irmãos disputam a trava.
#   owner    o dono morto de verdade: um filho ( ... ) & toma a trava pela função, é morto com kill -9 no meio do fetch e o irmão
#            tem de retomá-la sem esperar o teto. Num subshell o $$ é o pid do DRIVER (vivo): o pid gravado nunca morria.
#   shfail   o sh de uma linha que dá o pid não responde: o pid gravado cai para o $$ (o driver, vivo) em vez de ficar vazio
#   zero     GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=08 / 09 é decimal; como octal inválido derrubava o subshell (o filho do marcador)
#   pidless  trava SEM pid usável (o dono morreu entre o mkdir e a gravação) é retomada quando tem mais de poucos segundos de vida,
#            em vez de valer «dono vivo» para sempre; e NUNCA antes disso, NUNCA com um pid vivo gravado, NUNCA com a idade ilegível;
#            a idade vem do stat do GNU (-c %Y) ou do stat do BSD do mini (-f %m, sem -c)
# Cada afirmação tem um id; a última linha é «RESULTADO falhas=N de M: <ids das que falharam>».
# GATE_GUARD_SUT=<arquivo> aponta o guard sob teste (cópia mutada, ou a de HEAD no A/B); GATE_LOCKOWNER_ONLY=<grupo> roda um grupo só.
# Escrito para o bash 3.2 do mini e o 5.x do nó (medido: bash 5.2.21 e um GNU bash 3.2.57 como bash e sh). Exit 0 iff toda afirmação vale.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
ONLY="${GATE_LOCKOWNER_ONLY:-}"
PASS=0; FAIL=0; FAILED=""
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%%:*}"; }

echo "== gate-guard-ga-91qjup8-fetch-lock-owner.selftest (ga-91qjup8) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
REAL_GIT=$(command -v git) || { echo "FATAL: git missing"; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-91qjup8-lock.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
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

# git shim: logs every fetch ($SHIM_LOG); the first $SHIM_HANG_FIRST of them never end (the owner is "mid-fetch" until it is killed;
# the shim records its own pid in $SHIM_HANG_PID and touches $SHIM_HANG_STARTED), the rest are real
SHIM="$WORK/shim"; mkdir -p "$SHIM"
cat > "$SHIM/git" <<'SH'
#!/bin/bash
is_fetch=0
for a in "$@"; do
  if [ "$a" = "fetch" ]; then is_fetch=1; fi
done
if [ "$is_fetch" = "1" ]; then
  echo "FETCH" >> "${SHIM_LOG:-/dev/null}"
  n=$(cat "$SHIM_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$SHIM_COUNT"
  if [ "$n" -le "${SHIM_HANG_FIRST:-0}" ]; then
    echo "$$" > "$SHIM_HANG_PID"; : > "$SHIM_HANG_STARTED"
    exec sleep 60
  fi
fi
exec "$REAL_GIT" "$@"
SH
chmod +x "$SHIM/git"
# a stat that cannot read anything: the lock's age is then unknown
STATFAIL="$WORK/statfail"; mkdir -p "$STATFAIL"
printf '#!/bin/sh\nexit 1\n' > "$STATFAIL/stat"; chmod +x "$STATFAIL/stat"
# the mini's stat (BSD): -c is an illegal option and `-f %m <path>` is the mtime; built on whatever stat this machine has
REAL_STAT=$(command -v stat) || { echo "FATAL: stat missing"; exit 1; }
BSDSTAT="$WORK/bsdstat"; mkdir -p "$BSDSTAT"
cat > "$BSDSTAT/stat" <<'SH'
#!/bin/sh
if [ "$1" = "-f" ] && [ "$2" = "%m" ]; then
  "$REAL_STAT" -c %Y "$3" 2>/dev/null || "$REAL_STAT" -f %m "$3"
else
  echo "stat: illegal option -- c" >&2; exit 1
fi
SH
chmod +x "$BSDSTAT/stat"
# an sh that prints nothing: the one-shot sh that tells a lock's owner its own pid
SHFAIL="$WORK/shfail"; mkdir -p "$SHFAIL"
printf '#!/bin/sh\nexit 1\n' > "$SHFAIL/sh"; chmod +x "$SHFAIL/sh"

# The cases run in a child bash that sources the guard (lib mode) under test, printing "PASS <id> <text>" / "FAIL <id>: why".
CASES="$WORK/cases.sh"
cat > "$CASES" <<'CASES_EOF'
GATE_GUARD_LIB_ONLY=1 . "$GUARD_UNDER_TEST"
set +e
pass() { echo "PASS $1 $2"; }
fail() { echo "FAIL $1: $2"; }
export REAL_GIT
reset_shim() { : > "$SHIM_LOG"; echo 0 > "$SHIM_COUNT"; rm -f "$SHIM_HANG_STARTED" "$SHIM_HANG_PID"; export SHIM_HANG_FIRST=0; }
fetches() { wc -l < "$SHIM_LOG" | tr -d ' '; }
clean_lock() { rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null; return 0; }
aged() { touch -t 200001010000 "$1"; }   # an old mtime, the same on GNU and BSD touch
# fetch_cap <seconds>: one gate_fetch_origin call against whatever lock is set up; leaves rc and secs behind
fetch_cap() { local s; s=$(date +%s); GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=$1 gate_fetch_origin "$RIG" feat; rc=$?; secs=$(( $(date +%s) - s )); }
lock_state() { if [ -d "$LOCK" ]; then echo "kept (pid [$(cat "$LOCK/pid" 2>/dev/null)])"; else echo gone; fi; }

case "$CASE" in
(owner)
  reset_shim; PATH="$SHIM:$PATH"; clean_lock
  export SHIM_HANG_FIRST=1
  ( gate_fetch_origin "$RIG" feat; echo $? > "$WORK/owner.rc" ) >/dev/null 2>&1 &
  child=$!
  i=0; while [ ! -e "$SHIM_HANG_STARTED" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  held=$(cat "$LOCK/pid" 2>/dev/null)
  if [ -e "$SHIM_HANG_STARTED" ] && [ "$held" = "$child" ]; then pass owner-pid "the pid in the lock is the child's own ($child), not the driver's ($$)"
  else fail owner-pid "lock pid [$held], child $child, driver $$, child reached its fetch: $([ -e "$SHIM_HANG_STARTED" ] && echo yes || echo NO)"; fi
  # a LIVE child's lock is respected: the sibling waits its short cap, fetches unlocked and leaves the lock exactly as it found it
  fetch_cap 1
  if [ "$rc" = "0" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$held" ] && kill -0 "$child" 2>/dev/null; then pass owner-live-respected "a live child's lock was not broken (the sibling fetched unlocked after ${secs}s, rc 0)"
  else fail owner-live-respected "rc=$rc lock $(lock_state), was [$held], child alive: $(kill -0 "$child" 2>/dev/null && echo yes || echo NO)"; fi
  # the child dies mid-fetch (OOM / SIGKILL) while the driver lives: its lock must not outlive it
  kill -9 "$child" 2>/dev/null
  if [ -s "$SHIM_HANG_PID" ]; then kill "$(cat "$SHIM_HANG_PID")" 2>/dev/null; fi
  { wait "$child"; } 2>/dev/null
  fetch_cap 4
  if [ "$rc" = "0" ] && [ ! -d "$LOCK" ]; then pass owner-takeover "the killed child's lock was taken over and released (rc 0, nothing left behind)"
  else fail owner-takeover "rc=$rc lock $(lock_state) (the driver is $$)"; fi
  if [ "$secs" -lt 3 ]; then pass owner-no-wait "taken over at once (${secs}s of a 4s cap)"
  else fail owner-no-wait "waited ${secs}s of a 4s cap before it fetched"; fi
  clean_lock
  ;;
(shfail)
  # the sh that tells the owner its own pid answers nothing: the lock must still carry a pid (the driver's, alive), never an empty file
  reset_shim; PATH="$SHIM:$PATH"; clean_lock
  export SHIM_HANG_FIRST=1
  P0=$PATH; PATH="$SHFAIL:$PATH"
  ( gate_fetch_origin "$RIG" feat; echo $? > "$WORK/shfail.rc" ) >/dev/null 2>&1 &
  child=$!
  i=0; while [ ! -e "$SHIM_HANG_STARTED" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  held=$(cat "$LOCK/pid" 2>/dev/null)
  PATH=$P0
  if [ "$held" = "$$" ]; then pass owner-sh-fails "the one-shot sh printed nothing: the lock's pid fell back to the driver's ($$), not an empty file"
  else fail owner-sh-fails "lock pid [$held], driver $$, child reached its fetch: $([ -e "$SHIM_HANG_STARTED" ] && echo yes || echo NO)"; fi
  kill -9 "$child" 2>/dev/null
  if [ -s "$SHIM_HANG_PID" ]; then kill "$(cat "$SHIM_HANG_PID")" 2>/dev/null; fi
  { wait "$child"; } 2>/dev/null
  clean_lock
  ;;
(zero)
  reset_shim; PATH="$SHIM:$PATH"; clean_lock
  for v in 08 09; do
    : > "$SHIM_LOG"; : > "$WORK/zero.rc"
    ( GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=$v gate_fetch_origin "$RIG" feat; echo "rc=$?" > "$WORK/zero.rc" ) 2> "$WORK/zero.err"
    if [ "$(cat "$WORK/zero.rc")" = "rc=0" ] && [ "$(fetches)" = "1" ]; then pass "zero-$v" "GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=$v is decimal: the fetch ran, rc 0"
    else fail "zero-$v" "=$v ended [$(cat "$WORK/zero.rc")] with $(fetches) fetches; stderr: $(head -n 1 "$WORK/zero.err" | sed 's|^.*/||' | cut -c1-140)"; fi
  done
  clean_lock
  ;;
(pidless)
  reset_shim; PATH="$SHIM:$PATH"; clean_lock
  # an OLD lock with no usable pid is its dead owner's: reclaimed at once
  mkdir "$LOCK"; aged "$LOCK"; fetch_cap 3
  if [ "$rc" = "0" ] && [ ! -d "$LOCK" ] && [ "$secs" -lt 3 ]; then pass pidless-old "an old lock with no pid file was reclaimed at once (rc 0, ${secs}s of a 3s cap, nothing left)"
  else fail pidless-old "rc=$rc after ${secs}s of a 3s cap, lock $(lock_state)"; fi
  clean_lock
  mkdir "$LOCK"; : > "$LOCK/pid"; aged "$LOCK"; fetch_cap 3
  if [ "$rc" = "0" ] && [ ! -d "$LOCK" ] && [ "$secs" -lt 3 ]; then pass pidless-empty-file "an old lock with an empty pid file was reclaimed at once (rc 0, ${secs}s of a 3s cap, nothing left)"
  else fail pidless-empty-file "rc=$rc after ${secs}s of a 3s cap, lock $(lock_state)"; fi
  clean_lock
  mkdir "$LOCK"; echo "not-a-pid" > "$LOCK/pid"; aged "$LOCK"; fetch_cap 3
  if [ "$rc" = "0" ] && [ ! -d "$LOCK" ] && [ "$secs" -lt 3 ]; then pass pidless-old-garbage "an old lock whose pid file is not a number was reclaimed at once (rc 0, ${secs}s of a 3s cap, nothing left)"
  else fail pidless-old-garbage "rc=$rc after ${secs}s of a 3s cap, lock $(lock_state)"; fi
  clean_lock
  # a FRESH lock is not broken: its owner may be between the mkdir and the pid write; the waiter fetches unlocked after its cap
  : > "$SHIM_LOG"; mkdir "$LOCK"; fetch_cap 1
  if [ "$rc" = "0" ] && [ -d "$LOCK" ] && [ ! -e "$LOCK/pid" ] && [ "$(fetches)" = "1" ]; then pass pidless-fresh "a fresh lock with no pid was respected (waited ${secs}s, fetched unlocked once, lock untouched)"
  else fail pidless-fresh "rc=$rc fetches=$(fetches) lock $(lock_state)"; fi
  clean_lock
  # a pid that is not a number is unreadable, not "dead": a fresh one is respected too
  mkdir "$LOCK"; echo "not-a-pid" > "$LOCK/pid"; fetch_cap 1
  if [ "$rc" = "0" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "not-a-pid" ]; then pass pidless-fresh-garbage "a fresh lock whose pid is not a number was respected, not taken as a dead owner's"
  else fail pidless-fresh-garbage "rc=$rc lock $(lock_state): it was taken over as if its owner were dead"; fi
  clean_lock
  # an old lock whose age cannot be read is as good as a fresh one: respected
  mkdir "$LOCK"; aged "$LOCK"; P0=$PATH; PATH="$STATFAIL:$PATH"; fetch_cap 1; PATH=$P0
  if [ "$rc" = "0" ] && [ -d "$LOCK" ]; then pass pidless-age-unreadable "with no readable mtime the lock was respected (waited ${secs}s, lock untouched)"
  else fail pidless-age-unreadable "rc=$rc lock $(lock_state): an unknown age was read as old"; fi
  clean_lock
  # the mini's stat (BSD: no -c, `-f %m` is the mtime) is the branch production runs: an old lock with no pid is reclaimed through it too
  mkdir "$LOCK"; aged "$LOCK"; P0=$PATH; PATH="$BSDSTAT:$PATH"; fetch_cap 3; PATH=$P0
  if [ "$rc" = "0" ] && [ ! -d "$LOCK" ] && [ "$secs" -lt 3 ]; then pass pidless-old-bsd-stat "with a BSD stat an old lock with no pid was reclaimed at once (rc 0, ${secs}s of a 3s cap, nothing left)"
  else fail pidless-old-bsd-stat "rc=$rc after ${secs}s of a 3s cap, lock $(lock_state)"; fi
  clean_lock
  # an old directory with a LIVE pid inside is a live owner's (a slow fetch): the pid decides, never the age
  mkdir "$LOCK"; echo "$$" > "$LOCK/pid"; aged "$LOCK"; fetch_cap 1
  if [ "$rc" = "0" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ]; then pass pidless-live-pid-old-dir "an old lock with a live owner's pid was respected (waited ${secs}s)"
  else fail pidless-live-pid-old-dir "rc=$rc lock $(lock_state): a live owner's lock was broken because it was old"; fi
  clean_lock
  ;;
esac
CASES_EOF

# run_case <case> -> the PASS/FAIL lines of one case on stdout
run_case() {
  env GUARD_UNDER_TEST="$GUARD" CASE="$1" WORK="$WORK" RIG="$RIG" LOCK="$LOCK" REAL_GIT="$REAL_GIT" SHIM="$SHIM" STATFAIL="$STATFAIL" \
      REAL_STAT="$REAL_STAT" BSDSTAT="$BSDSTAT" SHFAIL="$SHFAIL" \
      SHIM_LOG="$WORK/shim.log" SHIM_COUNT="$WORK/shim.count" SHIM_HANG_STARTED="$WORK/hang.started" SHIM_HANG_PID="$WORK/hang.pid" \
      bash -c '. "$0"' "$CASES" 2>&1
}
# report <case> <how many assertions it must print>: each PASS/FAIL line as ok / FAIL; a case that printed fewer (it aborted) is a failure too
report() {
  local line before=$((PASS + FAIL))
  [ -z "$ONLY" ] || [ "$ONLY" = "$1" ] || return 0
  while IFS= read -r line; do
    case "$line" in
      "PASS "*) ok "${line#PASS }" ;;
      "FAIL "*) bad "${line#FAIL }" ;;
      *) [ -z "$line" ] || echo "    | $line" ;;
    esac
  done < <(run_case "$1")
  [ "$((PASS + FAIL - before))" -eq "$2" ] || bad "$1-ran: the case printed $((PASS + FAIL - before)) of $2 assertions (it aborted?)"
}

echo "1. owner: the pid in the lock is the process that runs the function (a ( ... ) & child, killed mid-fetch)"
report owner 4
echo "2. shfail: the sh that gives the owner its pid answers nothing"
report shfail 1
echo "3. zero: a leading zero in GATE_GUARD_FETCH_LOCK_WAIT_SECONDS"
report zero 2
echo "4. pidless: a lock with no usable pid"
report pidless 8

[ "$((PASS + FAIL))" -gt 0 ] || { echo "FATAL: no case ran (GATE_LOCKOWNER_ONLY=$ONLY?)"; exit 1; }
echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):${FAILED:- nenhuma}"
[ "$FAIL" -eq 0 ]
