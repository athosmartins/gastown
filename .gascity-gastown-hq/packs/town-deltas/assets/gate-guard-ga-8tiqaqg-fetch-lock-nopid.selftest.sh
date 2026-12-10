#!/usr/bin/env bash
# gate-guard-ga-8tiqaqg-fetch-lock-nopid.selftest.sh — ga-8tiqaqg (achado RARO do gate em ga-91qjup8, run ga-zs69e3a): o trinco do
# gate_fetch_origin (um fetch por vez por clone: mkdir em <git-dir>/gate-fetch.lock.d) quando o dono está VIVO e NÃO consegue gravar o
# próprio pid (disco cheio, quota, diretório do trinco sem escrita). Hoje ele segue segurando a trava sem pid; a regra de ga-91qjup8
# («trava sem pid com 5 s ou mais é de um dono morto entre o mkdir e a gravação») o trata como morto: um irmão retoma a trava enquanto o
# dono ainda busca, e o fim do fetch do dono apaga a trava que o irmão tomou (o caminho é o mesmo), deixando um terceiro entrar por cima.
#   nopid   o dono vivo cujo pid não grava NÃO fica segurando uma trava sem pid: solta-a na hora e busca sem ela, dizendo isso no log
#           (FETCH-LOCK-NOPID); o irmão que toma a trava depois a mantém até o FIM DO PRÓPRIO fetch, mesmo que o dono acabe antes.
# Como a falha é provocada (sem root, sem disco cheio): o dono roda com o limite de tamanho de arquivo em 0 (ulimit -S -f 0) e o SIGXFSZ
# ignorado. O mkdir segue funcionando, as duas gravações do pid falham (EFBIG, como o ENOSPC de um disco cheio) e o arquivo fica VAZIO: o
# estado exato do achado. O limite vale para o dono e só para ele; o shim de git e o log do teste o levantam para escrever os próprios
# arquivos. nopid-fault-injected confere que a falha DE FATO acontece nesta máquina (sem ela os outros números não provam nada).
# Cada afirmação tem um id; a última linha é «RESULTADO falhas=N de M: <ids das que falharam>».
# GATE_GUARD_SUT=<arquivo> aponta o guard sob teste (cópia mutada, ou a de HEAD no A/B); GATE_NOPID_ONLY=<grupo> roda um grupo só.
# Escrito para o bash 3.2 do mini e o 5.x do nó. Exit 0 iff toda afirmação vale.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_SUT:-$SELF_DIR/quality-gate-guard.sh}"
ONLY="${GATE_NOPID_ONLY:-}"
PASS=0; FAIL=0; FAILED=""
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%%:*}"; }

echo "== gate-guard-ga-8tiqaqg-fetch-lock-nopid.selftest (ga-8tiqaqg) =="
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }
REAL_GIT=$(command -v git) || { echo "FATAL: git missing"; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/gate-8tiqaqg-lock.XXXXXX") || { echo "FATAL: no scratch dir"; exit 1; }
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

# git shim: every fetch is "slow" — it logs itself ($SHIM_LOG: FETCH <n> <pid>), touches $WORK/started.<n> and stays mid-fetch until
# $WORK/release.<n> exists (30 s at most); every other git command is the real one. The caller may be under the 0-byte file limit of
# the fault: the shim lifts it first, its own bookkeeping is not part of the fault.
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

# The cases run in a child bash that sources the guard (lib mode) under test, printing "PASS <id> <text>" / "FAIL <id>: why".
CASES="$WORK/cases.sh"
cat > "$CASES" <<'CASES_EOF'
GATE_GUARD_LIB_ONLY=1 . "$GUARD_UNDER_TEST"
set +e
pass() { echo "PASS $1 $2"; }
fail() { echo "FAIL $1: $2"; }
export REAL_GIT
# the guard's own log() lives below its lib-only cutoff: a stand-in (gate_fetch_origin writes its lines only when a log() exists) that
# lifts the fault's file limit for its own write
log() { ( ulimit -S -f unlimited 2>/dev/null; echo "$*" >> "$LOGF" ); }
fetches() { wc -l < "$SHIM_LOG" | tr -d ' '; }
clean_lock() { rm -f "$LOCK/pid" 2>/dev/null; rmdir "$LOCK" 2>/dev/null; return 0; }
aged() { [ -d "$1" ] && touch -t 200001010000 "$1" 2>/dev/null; return 0; }   # an old mtime, the same on GNU and BSD touch: "the owner has been fetching for 5 s or more". Only an EXISTING dir: touch would CREATE a plain file where there is no lock (the fixed code) and block the sibling's mkdir
# wait_for <file> [ticks of 0.1 s]: the file shows up, or 15 s go by
wait_for() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt "${2:-150}" ]; do sleep 0.1; i=$((i + 1)); done; [ -e "$1" ]; }
lock_state() { if [ -d "$LOCK" ]; then echo "kept (pid [$(cat "$LOCK/pid" 2>/dev/null)])"; else echo gone; fi; }
alive() { if kill -0 "$1" 2>/dev/null; then echo yes; else echo NO; fi; }

case "$CASE" in
(nopid)
  : > "$SHIM_LOG"; : > "$LOGF"; rm -f "$WORK"/started.* "$WORK"/release.* "$WORK/A.rc" "$WORK/B.rc" "$WORK/probe.file"; rmdir "$SHIM_COUNT".* 2>/dev/null
  PATH="$SHIM:$PATH"; clean_lock
  # the fault must really happen here: under this limit a write to a regular file fails and leaves it empty
  ( ulimit -S -f 0; trap '' XFSZ; echo probe > "$WORK/probe.file" ) >/dev/null 2>&1
  if [ -e "$WORK/probe.file" ] && [ ! -s "$WORK/probe.file" ]; then pass nopid-fault-injected "a write under the file-size limit fails and leaves an empty file (a disk-full pid write)"
  elif [ ! -e "$WORK/probe.file" ]; then pass nopid-fault-injected "a write under the file-size limit fails (no file created)"
  else fail nopid-fault-injected "the write went through ($(wc -c < "$WORK/probe.file" | tr -d ' ') bytes): this machine cannot inject the fault, nothing below proves anything"; fi
  # A = the owner that cannot write its pid; it is alive and "mid-fetch" (fetch #1 stays open until released)
  ( ulimit -S -f 0; trap '' XFSZ
    gate_fetch_origin "$RIG" feat; rc=$?
    ulimit -S -f unlimited; echo "$rc" > "$WORK/A.rc" ) >/dev/null 2>&1 &
  A=$!
  wait_for "$WORK/started.1"
  if [ -e "$WORK/started.1" ] && [ ! -d "$LOCK" ]; then pass nopid-no-pidless-lock "the owner whose pid cannot be written is mid-fetch (#1) and holds no lock: nothing for a sibling to mistake for a dead owner's"
  else fail nopid-no-pidless-lock "fetch #1 running: $([ -e "$WORK/started.1" ] && echo yes || echo NO); lock $(lock_state): a live owner sits on a lock with no pid"; fi
  if grep -q 'FETCH-LOCK-NOPID' "$LOGF" 2>/dev/null; then pass nopid-logged "the guard log says the fetch ran without the lock because the owner pid could not be written (FETCH-LOCK-NOPID)"
  else fail nopid-logged "no FETCH-LOCK-NOPID line; log: [$(head -c 200 "$LOGF" 2>/dev/null | tr '\n' ' ')]"; fi
  # 5 s or more later (the age a sibling's reclaim waits for): B arrives, fetches next, and keeps ITS lock
  aged "$LOCK"
  ( GATE_GUARD_FETCH_LOCK_WAIT_SECONDS=20 gate_fetch_origin "$RIG" feat; echo $? > "$WORK/B.rc" ) >/dev/null 2>&1 &
  B=$!
  wait_for "$WORK/started.2"
  if [ -e "$WORK/started.2" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$B" ]; then pass nopid-sibling-locks "the sibling fetching next (#2) holds the lock with its own pid ($B)"
  else fail nopid-sibling-locks "fetch #2 running: $([ -e "$WORK/started.2" ] && echo yes || echo NO); lock $(lock_state), sibling $B"; fi
  # the owner's fetch ends first: its end must not take the sibling's lock down with it
  : > "$WORK/release.1"
  wait_for "$WORK/A.rc" 100
  if [ -e "$WORK/A.rc" ] && [ -d "$LOCK" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$B" ] && [ "$(alive "$B")" = yes ]; then pass nopid-live-lock-survives "the owner's fetch ended and the live sibling's lock is still there, with its pid"
  else fail nopid-live-lock-survives "owner ended: $([ -e "$WORK/A.rc" ] && echo yes || echo NO); lock $(lock_state), sibling $B alive: $(alive "$B"): the owner's release took a live sibling's lock down"; fi
  : > "$WORK/release.2"
  { wait "$A"; } 2>/dev/null; { wait "$B"; } 2>/dev/null
  if [ "$(cat "$WORK/A.rc" 2>/dev/null)" = "0" ] && [ "$(cat "$WORK/B.rc" 2>/dev/null)" = "0" ] && [ "$(fetches)" = "2" ] && [ ! -d "$LOCK" ]; then pass nopid-both-fetched "both fetches ran once and ended well (rc 0 and 0), and nothing is left behind"
  else fail nopid-both-fetched "rc owner [$(cat "$WORK/A.rc" 2>/dev/null)] sibling [$(cat "$WORK/B.rc" 2>/dev/null)], fetches $(fetches), lock $(lock_state)"; fi
  rm -f "$WORK"/release.*; clean_lock
  ;;
esac
CASES_EOF

# run_case <case> -> the PASS/FAIL lines of one case on stdout
run_case() {
  env GUARD_UNDER_TEST="$GUARD" CASE="$1" WORK="$WORK" RIG="$RIG" LOCK="$LOCK" REAL_GIT="$REAL_GIT" SHIM="$SHIM" \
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

echo "1. nopid: a live owner that cannot write its pid (mkdir ok, both pid writes fail)"
report nopid 6

[ "$((PASS + FAIL))" -gt 0 ] || { echo "FATAL: no case ran (GATE_NOPID_ONLY=$ONLY?)"; exit 1; }
echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):${FAILED:- nenhuma}"
[ "$FAIL" -eq 0 ]
