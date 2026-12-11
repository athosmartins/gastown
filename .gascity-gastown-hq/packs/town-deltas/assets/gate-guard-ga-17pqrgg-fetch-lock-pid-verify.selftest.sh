#!/usr/bin/env bash
# gate-guard-ga-17pqrgg-fetch-lock-pid-verify.selftest.sh — ga-17pqrgg (achado RARO do gate em ga-8tiqaqg): as DECISÕES da confirmação do
# pid do dono do trinco do gate_fetch_origin (mkdir em <git-dir>/gate-fetch.lock.d). O caso que reproduz o achado (a gravação cortada
# no meio da linha) mora no arquivo travado gate-guard-ga-17pqrgg-fetch-lock-pid-cut.selftest.sh; aqui ficam as leituras novas do conserto,
# uma a uma, porque cada «vazio → …; falhou → …» do código é uma decisão que precisa de um caso:
#   unconfirmed  o pid gravado está inteiro, mas o 2º sh que o confirma não responde (rc 1, nada impresso): sem confirmação o pid não vale
#                como o do dono, a trava é solta e o fetch segue sem ela (FETCH-LOCK-NOPID)
#   mismatch     o 2º sh responde OUTRO número que o gravado: idem
#   fallback-cut o sh de uma linha não responde (o pid cai para o $$) e a gravação do $$ é cortada no meio da linha (limite de 1 byte,
#                como no teste travado): um número que não é o $$ nem confirmado por um sh não vale: idem
#   fallback     o sh de uma linha não responde e o $$ é gravado inteiro: a trava é mantida com o $$ do shell que roda o dono (o controle
#                que impede «sem confirmação, nunca segura»)
#   healthy      o pid é gravado inteiro e o 2º sh o confirma, rodando sob set -e como a varredura (os outros grupos rodam com +e): a trava é
#                mantida com o pid do filho que roda a função e nada de FETCH-LOCK-NOPID (o controle do caminho de TODA trava)
#   unreadable   o arquivo do pid existe mas o dono não consegue lê-lo de volta (umask 0477: pasta 0300, arquivo 0200), rodando sob set -e
#                como a varredura (o guard o liga): idem unconfirmed, e sem abortar (a leitura sem o «|| _pid=""» derrubaria o shell)
# O shell do dono é o que roda o guard em produção (o launchd usa /bin/bash: o 3.2 do mini). No bash 3.2 o que um echo cortado não conseguiu
# gravar fica no buffer de saída do shell e sai no fim de um $( ) forkado logo depois (o gate reprovou a 1ª entrega por isso: o pid relido virava
# «49897» com «4» no arquivo); o bash 5 não faz isso, e com o dono nele o fallback-cut passa mesmo com o código errado. Por isso o padrão é
# /bin/bash, e GATE_PIDVERIFY_OWNER_BASH=<bash> troca.
# Cada caso tira a foto da trava com o fetch do dono ABERTO (o git de mentira o segura até soltar) e olha o log.
# Cada afirmação tem um id; a última linha é «RESULTADO falhas=N de M: <ids das que falharam>».
# GATE_GUARD_SUT=<arquivo> aponta o guard sob teste (cópia mutada, ou a de HEAD no A/B); GATE_PIDVERIFY_ONLY=<grupo> roda um grupo só.
# Escrito para o bash 3.2 do mini e o 5.x do nó. Precisa de python3 (o corte do fallback-cut). Exit 0 iff toda afirmação vale.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
ONLY="${GATE_PIDVERIFY_ONLY:-}"
PASS=0; FAIL=0; FAILED=""
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%%:*}"; }

echo "== gate-guard-ga-17pqrgg-fetch-lock-pid-verify.selftest (ga-17pqrgg) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
REAL_GIT=$(command -v git) || { echo "FATAL: git missing"; exit 1; }
REAL_SH=$(command -v sh) || { echo "FATAL: sh missing"; exit 1; }
# vazio → sem /bin/bash executável: o bash do PATH; falhou → idem (o cabeçalho diz o que isso custa: o vazamento do 3.2 não é medido)
OWNER_BASH="${GATE_PIDVERIFY_OWNER_BASH:-}"
if [ -z "$OWNER_BASH" ]; then if [ -x /bin/bash ]; then OWNER_BASH=/bin/bash; else OWNER_BASH=$(command -v bash) || OWNER_BASH=""; fi; fi
[ -n "$OWNER_BASH" ] && [ -x "$OWNER_BASH" ] || { echo "FATAL: no bash for the owner ($OWNER_BASH)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 missing"; exit 1; }
echo "owner shell: $OWNER_BASH ($("$OWNER_BASH" --version 2>/dev/null | head -1 | cut -c1-60))"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-17pqrgg-verify.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
case "$WORK" in /?*) ;; *) echo "FATAL: unusable scratch path '$WORK'"; exit 1 ;; esac
finish() {
  chmod -R u+rwx "${WORK:?}" >/dev/null 2>&1   # the unreadable case leaves 0300 dirs behind on purpose: find could not list them and its rc 1 read as "left behind"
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

# the cutter of the locked test: the soft file-size limit in BYTES, SIGXFSZ ignored, then the command
CUT="$WORK/cut.py"
cat > "$CUT" <<'PY_EOF'
import os, resource, signal, sys
soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
resource.setrlimit(resource.RLIMIT_FSIZE, (int(sys.argv[1]), hard))
signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
os.execvp(sys.argv[2], sys.argv[2:])
PY_EOF

# git shim: every fetch is "slow" — it logs itself, touches $WORK/started.<n> and stays mid-fetch until $WORK/release.<n> exists (30 s at
# most); every other git command is the real one. It lifts the byte limit of the cut case first: its bookkeeping is not part of the fault.
SHIM="$WORK/shim"; mkdir -p "$SHIM"
cat > "$SHIM/git" <<'SH'
#!/bin/bash
ulimit -S -f unlimited 2>/dev/null
is_fetch=0
for a in "$@"; do
  if [ "$a" = "fetch" ]; then is_fetch=1; fi
done
if [ "$is_fetch" = "1" ]; then
  n=1; while ! mkdir "$SHIM_COUNT.$n" 2>/dev/null; do n=$((n + 1)); [ "$n" -le 20 ] || exit 99; done
  echo "FETCH $n $$" >> "$SHIM_LOG"
  : > "$WORK/started.$n"
  i=0; while [ ! -e "$WORK/release.$n" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
  exit 0
fi
exec "$REAL_GIT" "$@"
SH
chmod +x "$SHIM/git"
# an sh that prints nothing: the one-shot sh that tells a lock's owner its own pid
SHFAIL="$WORK/shfail"; mkdir -p "$SHFAIL"
printf '#!/bin/sh\nexit 1\n' > "$SHFAIL/sh"; chmod +x "$SHFAIL/sh"
# an sh that is the real one on its FIRST call (it writes the pid) and answers per $SH_SECOND on the next ones (the confirmation):
# fail = exit 1, nothing printed; other = a number that is not its parent's pid. exec keeps the pid, so the real sh's PPID is still the owner's
SHC="$WORK/shcount"; mkdir -p "$SHC"
cat > "$SHC/sh" <<'SH'
#!/bin/bash
n=1; while ! mkdir "$SH_COUNT.$n" 2>/dev/null; do n=$((n + 1)); [ "$n" -le 20 ] || exit 99; done
if [ "$n" -le 1 ]; then exec "$REAL_SH" "$@"; fi
case "${SH_SECOND:-fail}" in
  (fail) exit 1 ;;
  (other) echo $((PPID + 1)); exit 0 ;;
esac
SH
chmod +x "$SHC/sh"

# the owner: a bash that sources the guard (lib mode) and runs gate_fetch_origin in a ( ... ) & child of ITS shell (the shape of the sweep,
# where $$ is the DRIVER's pid), leaving the child's pid in $WORK/A.pid. $OWNER_PATH_PRE (a dir and a colon) goes in front of PATH for
# the owner, $OWNER_UMASK is the child's umask while it runs the function, OWNER_ERREXIT=1 runs it under set -e (as the sweep does: the
# guard sets -e itself); the log() stand-in lifts the byte limit for its own write.
OWNER="$WORK/owner.sh"
cat > "$OWNER" <<'OWNER_EOF'
GATE_GUARD_LIB_ONLY=1 . "$GUARD_UNDER_TEST"
set +e
PATH="${OWNER_PATH_PRE:-}$SHIM:$PATH"
log() { ( ulimit -S -f unlimited 2>/dev/null; echo "$*" >> "$LOGF" ); }
( [ -z "${OWNER_UMASK:-}" ] || umask "$OWNER_UMASK"; [ -z "${OWNER_ERREXIT:-}" ] || set -e; gate_fetch_origin "$RIG" feat; rc=$?; umask 022; ulimit -S -f unlimited 2>/dev/null; echo "$rc" > "$WORK/A.rc" ) >/dev/null 2>&1 &
child=$!
ulimit -S -f unlimited 2>/dev/null
echo "$child" > "$WORK/A.pid"
wait "$child" 2>/dev/null
OWNER_EOF

# The cases run in a child bash that sources the guard (lib mode) under test, printing "PASS <id> <text>" / "FAIL <id>: why".
CASES="$WORK/cases.sh"
cat > "$CASES" <<'CASES_EOF'
GATE_GUARD_LIB_ONLY=1 . "$GUARD_UNDER_TEST"
set +e
pass() { echo "PASS $1 $2"; }
fail() { echo "FAIL $1: $2"; }
export REAL_GIT REAL_SH
clean_lock() { rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null; return 0; }
# wait_for <file> [ticks of 0.1 s]: the file shows up, or 15 s go by
wait_for() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt "${2:-150}" ]; do sleep 0.1; i=$((i + 1)); done; [ -e "$1" ]; }
reset_case() { : > "$SHIM_LOG"; : > "$LOGF"; rm -f "$WORK"/started.* "$WORK"/release.* "$WORK/A.rc" "$WORK/A.pid" "$WORK/probe.file"; rmdir "$SHIM_COUNT".* "$SH_COUNT".* 2>/dev/null; clean_lock; }
# owner_midfetch <cut 0|1>: starts the owner (under the OWNER_* / SH_* variables the case exported), waits until its fetch #1 is open,
# takes the photo (STARTED, L_EXISTS, L_PID, LOGGED; D = the owner's shell, P = the child that runs the function), then lets the fetch end
owner_midfetch() {
  reset_case
  if [ "$1" = 1 ]; then python3 -I "$CUT" 1 "$OWNER_BASH" "$OWNER" >/dev/null 2>&1 & else "$OWNER_BASH" "$OWNER" >/dev/null 2>&1 & fi
  D=$!
  wait_for "$WORK/started.1"; wait_for "$WORK/A.pid" 20
  P=$(cat "$WORK/A.pid" 2>/dev/null)
  if [ -e "$WORK/started.1" ]; then STARTED=yes; else STARTED=NO; fi
  if [ -d "$LOCK" ]; then L_EXISTS=yes; else L_EXISTS=no; fi
  L_PID=$(cat "$LOCK/pid" 2>/dev/null)
  if grep -q 'FETCH-LOCK-NOPID' "$LOGF" 2>/dev/null; then LOGGED=yes; else LOGGED=no; fi
  : > "$WORK/release.1"
  { wait "$D"; } 2>/dev/null
  rm -f "$WORK"/release.*; clean_lock
}
# expect_released <id> <why>: the photo must show NO lock (and the log the NOPID line)
expect_released() {
  if [ "$STARTED" != yes ]; then fail "$1-no-lock" "fetch #1 never started (owner child $P, driver $D)"
  elif [ "$L_EXISTS" = no ]; then pass "$1-no-lock" "mid-fetch the owner holds no lock: $2"
  else fail "$1-no-lock" "mid-fetch the lock is still there with pid [$L_PID] (owner child $P, driver $D): $2"; fi
  if [ "$LOGGED" = yes ]; then pass "$1-logged" "the guard log says the fetch ran without the lock (FETCH-LOCK-NOPID)"
  else fail "$1-logged" "no FETCH-LOCK-NOPID line; log: [$(head -c 200 "$LOGF" 2>/dev/null | tr '\n' ' ')]"; fi
}

case "$CASE" in
(unconfirmed)
  export OWNER_PATH_PRE="$SHC:" SH_SECOND=fail
  owner_midfetch 0
  expect_released unconfirmed "the pid on disk was whole, but nothing confirmed it as this process' (the second sh printed nothing)"
  ;;
(mismatch)
  export OWNER_PATH_PRE="$SHC:" SH_SECOND=other
  owner_midfetch 0
  expect_released mismatch "the second sh named another pid than the one on disk"
  ;;
(fallback-cut)
  export OWNER_PATH_PRE="$SHFAIL:"
  owner_midfetch 1
  expect_released fallback-cut "the pid fell back to the driver's \$\$, its write was cut mid-line and no sh could confirm it"
  ;;
(fallback)
  export OWNER_PATH_PRE="$SHFAIL:"
  owner_midfetch 0
  if [ "$STARTED" = yes ] && [ "$L_EXISTS" = yes ] && [ "$L_PID" = "$D" ] && [ "$LOGGED" = no ]; then pass fallback-held-with-dollar-dollar "the sh printed nothing and the lock is held with the pid of the owner's shell (\$\$ = $D), whole, with no NOPID line"
  else fail fallback-held-with-dollar-dollar "fetch #1 running: $STARTED; lock exists: $L_EXISTS, pid [$L_PID], owner shell $D, child $P; NOPID logged: $LOGGED"; fi
  ;;
(healthy)
  export OWNER_ERREXIT=1
  owner_midfetch 0
  if [ "$STARTED" = yes ] && [ "$L_EXISTS" = yes ] && [ "$L_PID" = "$P" ] && [ "$LOGGED" = no ]; then pass healthy-held-with-own-pid "under set -e, nothing shimmed: the pid is confirmed and the lock is held with the pid of the child that runs the function ($P, not the driver's $D)"
  else fail healthy-held-with-own-pid "fetch #1 running: $STARTED; lock exists: $L_EXISTS, pid [$L_PID], owner child $P, driver $D; NOPID logged: $LOGGED"; fi
  ;;
(unreadable)
  export OWNER_UMASK=0477 OWNER_ERREXIT=1
  owner_midfetch 0
  expect_released unreadable "the pid file was written but the owner could not read it back (a pid it cannot read is not one it can confirm), and it kept going under set -e"
  ;;
esac
CASES_EOF

# run_case <case> -> the PASS/FAIL lines of one case on stdout
run_case() {
  env GUARD_UNDER_TEST="$GUARD" CASE="$1" WORK="$WORK" RIG="$RIG" LOCK="$LOCK" REAL_GIT="$REAL_GIT" REAL_SH="$REAL_SH" SHIM="$SHIM" SHFAIL="$SHFAIL" SHC="$SHC" CUT="$CUT" OWNER="$OWNER" OWNER_BASH="$OWNER_BASH" \
      SHIM_LOG="$WORK/shim.log" SHIM_COUNT="$WORK/fetchcount" SH_COUNT="$WORK/shcalls" LOGF="$WORK/guard.log" \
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

echo "1. unconfirmed: the pid on disk is whole, the second sh that confirms it does not answer"
report unconfirmed 2
echo "2. mismatch: the second sh names another pid than the one on disk"
report mismatch 2
echo "3. fallback-cut: the sh does not answer and the \$\$ write is cut mid-line"
report fallback-cut 2
echo "4. fallback: the sh does not answer and the \$\$ is written whole (control)"
report fallback 1
echo "5. unreadable: the pid file exists but cannot be read back"
report unreadable 2
echo "6. healthy: the pid lands whole and is confirmed, under set -e (control)"
report healthy 1

[ "$((PASS + FAIL))" -gt 0 ] || { echo "FATAL: no case ran (GATE_PIDVERIFY_ONLY=$ONLY?)"; exit 1; }
echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):${FAILED:- nenhuma}"
[ "$FAIL" -eq 0 ]
