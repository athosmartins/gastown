#!/usr/bin/env bash
# gate-guard-ga-17pqrgg-fetch-lock-pid-cut.selftest.sh — ga-17pqrgg (achado RARO do gate em ga-8tiqaqg, run ga-fg82faj): o trinco do
# gate_fetch_origin (um fetch por vez por clone: mkdir em <git-dir>/gate-fetch.lock.d) quando o pid do dono é gravado PELA METADE. O
# ga-8tiqaqg fechou o caso do pid VAZIO (o dono solta a trava e busca sem ela), mas a releitura que decide isso só confere que o
# conteúdo é um número. Uma gravação cortada no meio da linha (disco quase cheio: '9' de '97023') é um número também: o dono segue
# segurando a trava com um pid que não é o dele. Um irmão lê um pid que sumiu ou não é do mesmo usuário como o de um dono morto (o
# kill -0 falha nele; para um usuário comum falha em todo pid de 1 a 9, medido no nó), retoma a trava em pleno fetch do dono, e o fim do
# fetch do dono apaga a trava que o irmão tomou: o desfecho do ga-8tiqaqg, agora com o gatilho de um pid cortado em vez de vazio.
#   cut   o dono roda sob um limite de tamanho de arquivo de 1 BYTE (RLIMIT_FSIZE, SIGXFSZ ignorado; o ulimit do bash conta em blocos, por
#         isso é o python quem o põe). O kernel corta a gravação do pid no meio da linha: o arquivo fica com o 1º dígito e o rc é 1, tanto
#         na do sh de uma linha (PPID) quanto na do $$ (medido no nó: dash, bash 5.2 e GNU bash 3.2.57 como bash e como sh). O dono é um
#         filho ( ... ) & de outro bash, a forma da varredura, onde o $$ é o do DRIVER. Nenhum pid gravado confere com o do processo:
#         o dono não pode segurar uma trava com esse pid; solta-a e busca sem ela (FETCH-LOCK-NOPID), e a trava do irmão que chega
#         depois vai até o FIM DO PRÓPRIO fetch, mesmo que o dono acabe antes.
#   ctl   controle: o mesmo dono SEM limite grava o pid inteiro e segura a trava com ele (o pid do filho que roda a função), sem
#         FETCH-LOCK-NOPID. Sem este caso, um conserto que rejeita toda trava passaria o grupo cut.
# cut-fault-injected confere que o corte DE FATO acontece nesta máquina (sem ele os outros números não provam nada).
# Medido só no Linux: num kernel que não corta a gravação no meio, o primeiro número diz isso em vez de passar calado.
# Cada afirmação tem um id; a última linha é «RESULTADO falhas=N de M: <ids das que falharam>».
# GATE_GUARD_SUT=<arquivo> aponta o guard sob teste (cópia mutada, ou a de HEAD no A/B); GATE_PIDCUT_ONLY=<grupo> roda um grupo só.
# Escrito para o bash 3.2 do mini e o 5.x do nó. Precisa de python3. Exit 0 iff toda afirmação vale.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
ONLY="${GATE_PIDCUT_ONLY:-}"
PASS=0; FAIL=0; FAILED=""
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%%:*}"; }

echo "== gate-guard-ga-17pqrgg-fetch-lock-pid-cut.selftest (ga-17pqrgg) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
REAL_GIT=$(command -v git) || { echo "FATAL: git missing"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 missing"; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-17pqrgg-lock.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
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

# the cutter: sets the soft file-size limit in BYTES, ignores SIGXFSZ, then runs the command (the hard limit is left alone, so the
# shims below can lift the soft one for their own bookkeeping)
CUT="$WORK/cut.py"
cat > "$CUT" <<'PY_EOF'
import os, resource, signal, sys
soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
resource.setrlimit(resource.RLIMIT_FSIZE, (int(sys.argv[1]), hard))
signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
os.execvp(sys.argv[2], sys.argv[2:])
PY_EOF

# git shim: every fetch is "slow" — it logs itself ($SHIM_LOG: FETCH <n> <pid>), touches $WORK/started.<n> and stays mid-fetch until
# $WORK/release.<n> exists (30 s at most); every other git command is the real one. The caller may be under the byte limit of the
# fault: the shim lifts it first, its own bookkeeping is not part of the fault.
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

# the owner: a bash that sources the guard (lib mode) and runs gate_fetch_origin in a ( ... ) & child of ITS shell, the shape of the
# sweep, where $$ is the DRIVER's pid. The cut group starts it under the byte limit (the child inherits it); the parent lifts its own
# limit right after the fork, to leave the child's pid in $WORK/A.pid. The guard's own log() lives below its lib-only cutoff: a
# stand-in (gate_fetch_origin writes its lines only when a log() exists) that lifts the limit for its own write.
OWNER="$WORK/owner.sh"
cat > "$OWNER" <<'OWNER_EOF'
GATE_GUARD_LIB_ONLY=1 . "$GUARD_UNDER_TEST"
set +e
PATH="$SHIM:$PATH"
log() { ( ulimit -S -f unlimited 2>/dev/null; echo "$*" >> "$LOGF" ); }
( gate_fetch_origin "$RIG" feat; rc=$?; ulimit -S -f unlimited 2>/dev/null; echo "$rc" > "$WORK/A.rc" ) >/dev/null 2>&1 &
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
export REAL_GIT
fetches() { wc -l < "$SHIM_LOG" | tr -d ' '; }
clean_lock() { rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null; return 0; }
# wait_for <file> [ticks of 0.1 s]: the file shows up, or 15 s go by
wait_for() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt "${2:-150}" ]; do sleep 0.1; i=$((i + 1)); done; [ -e "$1" ]; }
lock_state() { if [ -d "$LOCK" ]; then echo "kept (pid [$(cat "$LOCK/pid" 2>/dev/null)])"; else echo gone; fi; }
alive() { if kill -0 "$1" 2>/dev/null; then echo yes; else echo NO; fi; }
reset_case() { : > "$SHIM_LOG"; : > "$LOGF"; rm -f "$WORK"/started.* "$WORK"/release.* "$WORK/A.rc" "$WORK/A.pid" "$WORK/B.rc" "$WORK/probe.file"; rmdir "$SHIM_COUNT".* 2>/dev/null; clean_lock; }

case "$CASE" in
(cut)
  reset_case
  PATH="$SHIM:$PATH"
  # the cut must really happen here: under the 1-byte limit a write of 7 bytes leaves exactly its first byte
  python3 -I "$CUT" 1 sh -c 'echo 123456 > "$1"' sh "$WORK/probe.file" >/dev/null 2>&1
  got=$(cat "$WORK/probe.file" 2>/dev/null); size=$(wc -c < "$WORK/probe.file" 2>/dev/null | tr -d ' ')
  if [ "$got" = "1" ] && [ "$size" = "1" ]; then pass cut-fault-injected "a write of 7 bytes under the 1-byte limit leaves its first byte ('1'): a pid write cut mid-line"
  else fail cut-fault-injected "the write left [$got] ($size bytes): this machine cannot cut a write mid-line, nothing below proves anything"; fi
  # A = the owner whose pid writes are cut; it is alive and "mid-fetch" (fetch #1 stays open until released)
  python3 -I "$CUT" 1 bash "$OWNER" >/dev/null 2>&1 &
  D=$!
  wait_for "$WORK/started.1"; wait_for "$WORK/A.pid" 20
  P=$(cat "$WORK/A.pid" 2>/dev/null)
  held=$(cat "$LOCK/pid" 2>/dev/null)
  if [ ! -e "$WORK/started.1" ]; then fail cut-no-wrong-pid-lock "fetch #1 never started (owner pid [$P], driver $D)"
  elif [ ! -d "$LOCK" ]; then pass cut-no-wrong-pid-lock "the owner whose pid write was cut is mid-fetch (#1) and holds no lock: nothing for a sibling to mistake for a dead owner's"
  elif [ "$held" = "$P" ] || [ "$held" = "$D" ]; then pass cut-no-wrong-pid-lock "the lock carries a pid of the owner's ([$held]; the child is $P, the driver $D)"
  else fail cut-no-wrong-pid-lock "mid-fetch the lock carries pid [$held]: neither the owner child's ($P) nor the driver's ($D): a sibling can read it as a dead owner's"; fi
  if grep -q 'FETCH-LOCK-NOPID' "$LOGF" 2>/dev/null; then pass cut-logged "the guard log says the fetch ran without the lock because no intact owner pid could be recorded (FETCH-LOCK-NOPID)"
  else fail cut-logged "no FETCH-LOCK-NOPID line; log: [$(head -c 200 "$LOGF" 2>/dev/null | tr '\n' ' ')]"; fi
  # B arrives while A is still mid-fetch: it fetches next, and keeps ITS lock
  ( GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=20 gate_fetch_origin "$RIG" feat; echo $? > "$WORK/B.rc" ) >/dev/null 2>&1 &
  B=$!
  wait_for "$WORK/started.2"
  # the owner's fetch ends first: its end must not take the sibling's lock down with it
  : > "$WORK/release.1"
  wait_for "$WORK/A.rc" 100
  if [ -e "$WORK/started.2" ] && [ -e "$WORK/A.rc" ] && [ -d "$LOCK" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$B" ] && [ "$(alive "$B")" = yes ]; then pass cut-sibling-survives "the owner's fetch ended and the live sibling's lock is still there, with its pid ($B)"
  else fail cut-sibling-survives "sibling fetching (#2): $([ -e "$WORK/started.2" ] && echo yes || echo NO); owner ended: $([ -e "$WORK/A.rc" ] && echo yes || echo NO); lock $(lock_state), sibling $B alive: $(alive "$B") (a live sibling whose lock is gone lost it to the owner's release)"; fi
  : > "$WORK/release.2"
  { wait "$D"; } 2>/dev/null; { wait "$B"; } 2>/dev/null
  if [ "$(cat "$WORK/A.rc" 2>/dev/null)" = "0" ] && [ "$(cat "$WORK/B.rc" 2>/dev/null)" = "0" ] && [ "$(fetches)" = "2" ] && [ ! -d "$LOCK" ]; then pass cut-both-fetched "both fetches ran once and ended well (rc 0 and 0), and nothing is left behind"
  else fail cut-both-fetched "rc owner [$(cat "$WORK/A.rc" 2>/dev/null)] sibling [$(cat "$WORK/B.rc" 2>/dev/null)], fetches $(fetches), lock $(lock_state)"; fi
  rm -f "$WORK"/release.*; clean_lock
  ;;
(ctl)
  reset_case
  PATH="$SHIM:$PATH"
  # the same owner with NO limit: the pid is written whole
  bash "$OWNER" >/dev/null 2>&1 &
  D=$!
  wait_for "$WORK/started.1"; wait_for "$WORK/A.pid" 20
  P=$(cat "$WORK/A.pid" 2>/dev/null)
  held=$(cat "$LOCK/pid" 2>/dev/null)
  if [ -e "$WORK/started.1" ] && [ -d "$LOCK" ] && [ "$held" = "$P" ]; then pass ctl-own-pid-held "mid-fetch the lock is held with the pid of the child that runs the function ($P, not the driver's $D)"
  else fail ctl-own-pid-held "fetch #1 running: $([ -e "$WORK/started.1" ] && echo yes || echo NO); lock $(lock_state), owner child $P, driver $D"; fi
  if grep -q 'FETCH-LOCK-NOPID' "$LOGF" 2>/dev/null; then fail ctl-not-logged "an owner that wrote its pid whole logged FETCH-LOCK-NOPID: [$(head -c 200 "$LOGF" 2>/dev/null | tr '\n' ' ')]"
  else pass ctl-not-logged "no FETCH-LOCK-NOPID line for an owner whose pid landed whole"; fi
  : > "$WORK/release.1"
  { wait "$D"; } 2>/dev/null
  rm -f "$WORK"/release.*; clean_lock
  ;;
esac
CASES_EOF

# run_case <case> -> the PASS/FAIL lines of one case on stdout
run_case() {
  env GUARD_UNDER_TEST="$GUARD" CASE="$1" WORK="$WORK" RIG="$RIG" LOCK="$LOCK" REAL_GIT="$REAL_GIT" SHIM="$SHIM" CUT="$CUT" OWNER="$OWNER" \
      SHIM_LOG="$WORK/shim.log" SHIM_COUNT="$WORK/fetchcount" LOGF="$WORK/guard.log" \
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

echo "1. cut: the owner's pid write is cut mid-line (mkdir ok, 1 byte of the pid lands)"
report cut 5
echo "2. ctl: the same owner without the limit holds the lock with its whole pid"
report ctl 2

[ "$((PASS + FAIL))" -gt 0 ] || { echo "FATAL: no case ran (GATE_PIDCUT_ONLY=$ONLY?)"; exit 1; }
echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):${FAILED:- nenhuma}"
[ "$FAIL" -eq 0 ]
