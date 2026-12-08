#!/usr/bin/env bash
# gate-kzulj9w5-split.selftest.sh (ga-kzulj9w.5) — admissão e finalização em dois processos: as guardas entre eles e os dentes de cada uma.
#
# Complementa gate-kzulj9w5-split-repro.selftest.sh (o teste TRAVADO que reproduz o defeito). Sem Dolt/gc/launchd vivos:
#   1. as funções puras: gate_role_resolve, gate_finalize_may_run, gate_fin_young_run, gate_lock_live, gate_role_mark_read, gate_light_round_hint (admit);
#   2. gate_fin_reconcile_mains: reconcilia só rig de contêiner; gc rig list ilegível não derruba a passada;
#   3. o dispatcher REAL como processo real (cidade de rascunho, bd/gc falsos): o papel que a admissão grava no lock; o finalizador cede a um lock
#      `combined` vivo e roda com o `admit`; para no meio da passada se um `combined` aparece; deixa a run jovem em paz; recusa-se sem lock; um
#      segundo finalizador cede; heartbeat próprio; a varredura `combined` pula a Phase C com o finalizador vivo; papel desconhecido = combined;
#   4. dentes: cada guarda tem um mutante que fica vermelho.
# Exit 0 iff tudo vale. Test seam: QG_KZULJ9W5_DISPATCHER aponta o teste para outro arquivo do dispatcher.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_KZULJ9W5_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
REPO_ROOT="$(cd "$SELF_DIR/../../.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-kzulj9w5b.XXXXXX")"
HOLDERS=""
trap 'for _p in $HOLDERS; do kill "$_p" 2>/dev/null; done; [ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
export TMPDIR="$ROOT/tmp"; mkdir -p "$TMPDIR"
live_pid() { sleep 300 & HOLDERS="$HOLDERS $!"; LIVE=$!; }
mt() { stat -f %m "$1" 2>/dev/null || stat -c %Y "$1"; }
old_mtime() { python3 -c 'import os,sys,time; t=time.time()-7200; os.utime(sys.argv[1],(t,t))' "$1"; }

GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" >/dev/null 2>&1 || { echo "FATAL: could not source dispatcher in lib-only mode"; exit 1; }
set +e
for _fn in gate_role_resolve gate_finalize_may_run gate_fin_young_run gate_lock_live gate_role_mark_read gate_fin_reconcile_mains; do
  type "$_fn" >/dev/null 2>&1 || { echo "FATAL: $_fn not defined by the dispatcher (ga-kzulj9w.5 missing?)"; exit 1; }
done
warn() { printf 'WARN %s\n' "$*"; }
log()  { printf 'LOG %s\n' "$*"; }
# The lock-age read of the dispatcher uses the macOS `stat -f %m` (the gate runs on the mini): where `stat` is GNU's (the Linux node) it prints the filesystem
# instead of a number, every lock then looks stale, and the cases below would not be testing the guards. Said out loud, rc 97 = "not verified", never a green.
case "$(_gate_lock_path_age "$ROOT" 2>/dev/null)" in ''|*[!0-9]*) echo "AMBIENTE: stat -f %m não dá um número aqui (stat do GNU): a idade do lock não se lê — não verifiquei nada; rode no mini"; exit 97 ;; esac

echo "── 1. pure functions ──"
for r in '' combined; do eq "role '$r' → combined" "$(gate_role_resolve "$r")" "combined"; done
eq "role admit → admit" "$(gate_role_resolve admit)" "admit"
eq "role finalize → finalize" "$(gate_role_resolve finalize)" "finalize"
for r in Admit finalise bogus ' admit'; do eq "role '$r' (a typo) → combined, never a role that stops a half of the gate" "$(gate_role_resolve "$r")" "combined"; done
may() { gate_finalize_may_run "$@" | awk '{print $1}'; }
eq "admission lock free → yes" "$(may free '')" "yes"
eq "admission lock live, role admit → yes" "$(may live admit)" "yes"
eq "live, no role file (a sweep from before the change) → yes (the switch-over order covers it)" "$(may live '')" "yes"
eq "live, role combined → no" "$(may live combined)" "no"
eq "live, role unreadable ('?') → no" "$(may live '?')" "no"
eq "live, a role nobody knows → no" "$(may live whatever)" "no"
eq "lock state not live/free → no" "$(may '' admit)" "no"
case "$(gate_finalize_may_run live combined)" in "no the admission lock is held by a sweep whose role is 'combined'"*) ok "the refusal names the role" ;; *) bad "refusal text: $(gate_finalize_may_run live combined)" ;; esac
yng() { gate_fin_young_run "$@" | awk '{print $1}'; }
eq "run 100 s old, grace 300 → young" "$(yng 1000 1100 300)" "young"
eq "run exactly as old as the grace → ok" "$(yng 1000 1300 300)" "ok"
eq "run 1 s younger than the grace → young" "$(yng 1000 1299 300)" "young"
eq "start unreadable ('') → ok (looked at, as always)" "$(yng '' 1100 300)" "ok"
eq "start not a number → ok" "$(yng abc 1100 300)" "ok"
eq "start in the future → ok" "$(yng 2000 1100 300)" "ok"
eq "grace 0 → ok (guard off)" "$(yng 1000 1100 0)" "ok"
eq "grace empty → ok" "$(yng 1000 1100 '')" "ok"
eq "leading zeros are decimal, not octal (08 s of age)" "$(yng 0992 1000 0300)" "young"
LK="$ROOT/lk"; GATE_LOCK_MAX_AGE=1800; live_pid
eq "lock_live: no directory → free" "$(gate_lock_live "$LK/none" && echo live || echo free)" "free"
mkdir -p "$LK/a"; eq "lock_live: directory without a heartbeat yet → live (the owner is between mkdir and its write)" "$(gate_lock_live "$LK/a" && echo live || echo free)" "live"
echo "$LIVE:t" > "$LK/a/heartbeat"; eq "lock_live: fresh heartbeat, live pid → live" "$(gate_lock_live "$LK/a" && echo live || echo free)" "live"
( : ) & DEAD=$!; wait $DEAD 2>/dev/null; echo "$DEAD:t" > "$LK/a/heartbeat"; eq "lock_live: fresh heartbeat, DEAD pid → free" "$(gate_lock_live "$LK/a" && echo live || echo free)" "free"
echo "x:t" > "$LK/a/heartbeat"; eq "lock_live: the pid is not a number → live (when in doubt the asker backs off)" "$(gate_lock_live "$LK/a" && echo live || echo free)" "live"
echo "$LIVE:t" > "$LK/a/heartbeat"; old_mtime "$LK/a/heartbeat"; eq "lock_live: live pid but a heartbeat 2 h old → free (the same rule _acquire_gate_lock uses)" "$(gate_lock_live "$LK/a" && echo live || echo free)" "free"
eq "mark_read: no file → empty" "$(gate_role_mark_read "$LK/a")" ""
echo admit > "$LK/a/role"; eq "mark_read: admit" "$(gate_role_mark_read "$LK/a")" "admit"
: > "$LK/a/role"; eq "mark_read: an empty file (a write in progress) → '?', not 'no file'" "$(gate_role_mark_read "$LK/a")" "?"
GATE_ROLE_EFF=admit; GATE_MIDSWEEP_ENABLED=0; GATE_MIDSWEEP_OFF=""; gate_light_round_hint; eq "light hint, admit role → none (a closed verdict is the finalizer's, it never makes the round full)" "$GATE_LIGHT_HINT" "none"
GATE_ROLE_EFF=combined; gate_light_round_hint; eq "light hint, combined role with the mid-sweep off → blind (as before)" "$GATE_LIGHT_HINT" "blind"

echo "── 2. gate_fin_reconcile_mains ──"
CITY="$ROOT/rcity"; mkdir -p "$CITY/packs/town-deltas/assets" "$ROOT/rig1/.repo.git" "$ROOT/rig2"
printf '#!/bin/bash\necho "in sync $2"\nexit 0\n' > "$CITY/packs/town-deltas/assets/main-checkout-sync.sh"
GC_CITY="$CITY"; CALLS="$ROOT/rc.calls"; : > "$CALLS"
reconcile_bare_main_to_origin() { echo "$1 $2" >> "$CALLS"; echo "ff:a->b"; }
RIGS='{"rigs":[{"name":"r1","path":"'"$ROOT"'/rig1","default_branch":"trunk"},{"name":"r2","path":"'"$ROOT"'/rig2"}]}'
gc_json_or_unknown() { printf '%s' "$RIGS"; }
OUT="$(gate_fin_reconcile_mains)"
eq "only the container rig is reconciled, with its own default branch" "$(cat "$CALLS")" "$ROOT/rig1/.repo.git trunk"
case "$OUT" in *"Main-checkout sync: rig r1: in sync trunk"*) ok "the checkout sync runs for it" ;; *) bad "no checkout sync line: $OUT" ;; esac
: > "$CALLS"; RIGS='{"rigs":[]}'; gate_fin_reconcile_mains >/dev/null; eq "no rig → nothing reconciled" "$(wc -c < "$CALLS" | tr -d ' ')" "0"
gc_json_or_unknown() { return 1; }
OUT="$(gate_fin_reconcile_mains)"; _rc=$?
eq "gc rig list unreadable → rc 0, nothing reconciled" "$_rc:$(wc -c < "$CALLS" | tr -d ' ')" "0:0"
case "$OUT" in *"NOT reconciled this pass"*) ok "…and it is said, not silent" ;; *) bad "unreadable rig list was not announced: $OUT" ;; esac

echo "── 3. the dispatcher as a real process ──"
CITY2="$ROOT/city2"; A2="$CITY2/packs/town-deltas/assets"; mkdir -p "$A2" "$CITY2/.gc/logs" "$ROOT/fakebin" "$ROOT/tmp5"
: > "$CITY2/.gc/events.jsonl"; ln -s "$REPO_ROOT/scripts" "$CITY2/scripts"; ln -s "$REPO_ROOT/agents" "$CITY2/agents"
for _f in "$SELF_DIR"/*; do
  _b="$(basename "$_f")"; case "$_b" in quality-gate-dispatcher.sh) continue ;; esac
  if [ -f "$_f" ] && grep -q '^GC_CITY="/Users/athos/gt/.gascity-gastown-hq"' "$_f" 2>/dev/null; then sed "s|^GC_CITY=\"/Users/athos/gt/.gascity-gastown-hq\"|GC_CITY=\"$CITY2\"|" "$_f" > "$A2/$_b"
  else ln -s "$_f" "$A2/$_b"; fi
done
STAGED="$A2/quality-gate-dispatcher.sh"; sed "s|^GC_CITY=.*|GC_CITY=\"$CITY2\"|" "$DISPATCHER" > "$STAGED"; cp "$STAGED" "$ROOT/orig.sh"
# 4 runs em voo (started_at = FAKE_STARTED) e 1 marker na fila. O 1º `gc rig list` pode armar o lock da admissão como um `combined` vivo (FLIP_DIR).
cat > "$ROOT/fakebin/bd" <<'FAKEBD'
#!/bin/bash
case "$*" in
  *gate-status:running*)
    [ -z "${FAKE_BD_FAIL_RUNNING:-}" ] || exit 1          # gate-fix 1: the read of the in-flight runs FAILS (rc 1, nothing printed)
    [ -z "${FAKE_BD_RUNNING_JUNK:-}" ] || { echo '{"error":"boom"}'; exit 0; }   # …or answers with something that is not a JSON array
    [ -z "${FAKE_BD_RUNNING_EMPTY:-}" ] || { echo "[]"; exit 0; }                # …or answers, and nothing is in flight
    for i in 1 2 3 4; do
      d="source_bead: b$i\nauthor: x\nrig: norig\nbranch: br$i\ntier: code\nrequired_reviewers: 1\nbranch_sha: abc\nmarker_id: m$i\nstarted_at: ${FAKE_STARTED:-2026-10-29T00:00:00Z}\nverdict_timeout_minutes: 22"
      s="${s:+$s,}{\"id\":\"r$i\",\"title\":\"gate-run: br$i (b$i)\",\"description\":\"$d\"}"
    done
    echo "[$s]" ;;
  *gate-status:dispatching*) [ -z "${FAKE_BD_FAIL_DISPATCHING:-}" ] || exit 1; echo "[]" ;;
  *gate-status:queued*) echo '[{"id":"m9","title":"gate-marker: br9 (b9)","labels":["type:quality-gate-marker","gate-status:queued"],"description":"source_bead: b9\nbranch: br9\nauthor: x\nrig: norig","created_at":"2026-10-29T00:00:00Z","priority":2,"metadata":{}}]' ;;
  *"--json"*) echo "[]" ;;
esac
exit 0
FAKEBD
cat > "$ROOT/fakebin/gc" <<'FAKEGC'
#!/bin/bash
case "$*" in
  *"rig list"*)
    if [ -n "${FLIP_DIR:-}" ] && [ ! -e "$FLIP_DIR.done" ]; then mkdir -p "$FLIP_DIR"; echo "$FLIP_PID:flip" > "$FLIP_DIR/heartbeat"; echo combined > "$FLIP_DIR/role"; : > "$FLIP_DIR.done"; fi
    echo '{"rigs":[]}' ;;
  *"session list"*) [ -z "${FAKE_GC_SESSION_FAIL:-}" ] || exit 1; [ -z "${ROLE_SNAP:-}" ] || cp "$ADM_LOCK/role" "$ROLE_SNAP" 2>/dev/null; echo '[]' ;;
esac
exit 0
FAKEGC
chmod +x "$ROOT/fakebin/bd" "$ROOT/fakebin/gc"
LOG2="$CITY2/.gc/logs/quality-gate-dispatcher.log"; slug="$(printf '%s' "$CITY2" | tr '/ ' '__')"
ADM_LOCK="$ROOT/tmp5/quality-gate-dispatcher${slug}.lock.d"; FIN_LOCK="$ROOT/tmp5/quality-gate-finalizer${slug}.lock.d"
HB_ADM="$CITY2/.gc/logs/quality-gate-dispatcher.heartbeat"; HB_FIN="$CITY2/.gc/logs/quality-gate-finalizer.heartbeat"
sweep() {
  : > "$LOG2"; local p n=0
  env PATH="$ROOT/fakebin:$PATH" TMPDIR="$ROOT/tmp5" GC_CITY="$CITY2" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache5$RANDOM" DRAIN_WINDOW_OVERRIDE="OPEN" ADM_LOCK="$ADM_LOCK" \
      GATE_MAX_REVIEWERS=6 GATE_REVIEWERS_PER_RUN=1 GATE_ADMIT_FIRST=0 GATE_PREADMIT_BUDGET_SECS=0 "$@" bash "$STAGED" >/dev/null 2>&1 &
  p=$!; while kill -0 "$p" 2>/dev/null && [ "$n" -lt 240 ]; do sleep 0.5; n=$((n+1)); done
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
  wait "$p"
}
reached() { grep -o 'gate-run r[0-9] — could not resolve rig context' "$LOG2" | sed 's/gate-run \(r[0-9]\) .*/\1/' | sort | tr '\n' ' ' | sed 's/ $//'; }
saw() { grep -c -- "$1" "$LOG2" 2>/dev/null || true; }
held() { rm -rf "$1"; mkdir -p "$1"; live_pid; echo "$LIVE:held" > "$1/heartbeat"; [ -z "${2:-}" ] || echo "$2" > "$1/role"; }
clean() { rm -rf "$ADM_LOCK" "$FIN_LOCK" "$ADM_LOCK.reaping" "$FIN_LOCK.reaping" "$FLIP_DIR_V" "$FLIP_DIR_V.done"; }
FLIP_DIR_V="$ADM_LOCK"   # o `gc rig list` falso arma ESTE diretório como um lock `combined` vivo

clean; SNAP="$ROOT/snap"; rm -f "$SNAP"; sweep GATE_ROLE=admit ROLE_SNAP="$SNAP"
eq "admit sweep: the admission lock carries role=admit while it runs" "$(cat "$SNAP" 2>/dev/null)" "admit"
eq "admit sweep: says it is the admit role, and that the stamp is the janitors'" "$(saw 'Role: admit')/$(saw 'Full pre-admission done (admit role')" "1/1"
clean; rm -f "$SNAP"; sweep ROLE_SNAP="$SNAP"
eq "combined sweep (no GATE_ROLE): the admission lock carries role=combined" "$(cat "$SNAP" 2>/dev/null)" "combined"
eq "…and it finalizes (4 runs) and admits, as always" "$(reached)/$(saw 'Found 1 queued marker(s)')" "r1 r2 r3 r4/1"
clean; sweep GATE_ROLE=bogus
eq "GATE_ROLE=bogus behaves as combined (finalizes and admits)" "$(reached)/$(saw 'Found 1 queued marker(s)')" "r1 r2 r3 r4/1"

clean; held "$ADM_LOCK" combined; sweep GATE_ROLE=finalize; rc=$?
eq "finalizer, admission lock live with role=combined: no run touched, rc 0, says why" "$(reached)/$rc/$(saw 'not finalizing now')" "/0/1"
eq "…and its own lock is released" "$([ -d "$FIN_LOCK" ] && echo existe || echo ausente)" "ausente"
clean; held "$ADM_LOCK" admit; sweep GATE_ROLE=finalize
eq "finalizer, admission lock live with role=admit: finalizes the 4 runs" "$(reached)" "r1 r2 r3 r4"
clean; live_pid; FP=$LIVE; sweep GATE_ROLE=finalize FLIP_DIR="$FLIP_DIR_V" FLIP_PID="$FP"
eq "finalizer, a combined sweep takes the admission lock DURING the pass: stops before the next run (r1 only)" "$(reached)/$(saw 'stopping before gate-run #1 of 4')" "r1/1"
clean; sweep GATE_ROLE=finalize FAKE_STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
eq "finalizer, runs created just now: left to the admission (none touched, 4 said)" "$(reached)/$(saw 'the admission may still be spawning')" "/4"
clean; held "$FIN_LOCK"; sweep GATE_ROLE=finalize
eq "a second finalizer while one holds its lock: yields, touches nothing" "$(reached)/$(saw 'Live gate sweep already running')" "/1"
clean; sweep GATE_ROLE=finalize GATE_LOCK_ENABLED=0
eq "finalizer with the lock switched off: refuses (two finalizers would finalize a run twice)" "$(reached)/$(saw 'never runs without its lock')" "/1"
clean; held "$FIN_LOCK"; sweep
eq "combined sweep while a finalizer holds its lock: skips Phase C, still admits" "$(reached)/$(saw 'Phase C skipped: a finalizer pass holds its lock')/$(saw 'Found 1 queued marker(s)')" "/1/1"
clean; : > "$HB_ADM"; old_mtime "$HB_ADM"; M0="$(mt "$HB_ADM")"; rm -f "$HB_FIN"
sweep GATE_ROLE=finalize; M1="$(mt "$HB_ADM")"
eq "finalizer logs touch ITS heartbeat, never the admission's (the watchdog would read a wedged admission as alive)" "$([ -e "$HB_FIN" ] && echo fin)/$([ "$M0" = "$M1" ] && echo intacto)" "fin/intacto"

# gate-fix 1 (ga-zhde6w2): a finalizer that could not READ the in-flight runs must not look like one that found none (the same "0 run(s)" line and a fresh heartbeat).
clean; sweep GATE_ROLE=finalize FAKE_BD_FAIL_RUNNING=1; rc=$?
eq "finalizer, the in-flight read FAILS: rc 0, no run touched" "$rc/$(reached)" "0/"
eq "…and it WARNs that the list is unreadable" "$(saw 'WARN.*in-flight run list unreadable')" "1"
eq "…and the done line does NOT claim '0 run(s) were in flight'" "$(saw 'Finalizer pass done: 0 run(s)')/$(saw 'Finalizer pass done: in-flight run list unreadable')" "0/1"
clean; sweep GATE_ROLE=finalize FAKE_BD_RUNNING_JUNK=1
eq "finalizer, the read answers with something that is not an array: the same WARN, the same done line" "$(saw 'WARN.*in-flight run list unreadable')/$(saw 'Finalizer pass done: in-flight run list unreadable')" "1/1"
clean; sweep GATE_ROLE=finalize FAKE_BD_RUNNING_EMPTY=1
eq "finalizer, the read answers [] (nothing in flight): says '0 run(s) were in flight', and does NOT warn about the list" "$(saw 'Finalizer pass done: 0 run(s) were in flight')/$(saw 'in-flight run list unreadable')" "1/0"
clean; sweep GATE_ROLE=finalize GATE_PHASE_C_ENABLED=0
eq "finalizer with Phase C switched off: WARNs that, claims neither '0 run(s)' nor 'unreadable'" "$(saw 'Phase C is off for this job')/$(saw 'Finalizer pass done: 0 run(s)')/$(saw 'in-flight run list unreadable')" "1/0/0"
# gate-fix 1, non-blocking 1: the admit role's stamp is proof of the janitors only if every janitor read answered.
clean; sweep GATE_ROLE=admit FAKE_GC_SESSION_FAIL=1
eq "admit sweep, gc session list unreadable: the light-round stamp is withheld, said in the log" "$(saw 'Full pre-admission done (admit role')/$(saw 'Full pre-admission NOT stamped')" "0/1"
clean; sweep GATE_ROLE=admit FAKE_BD_FAIL_DISPATCHING=1
eq "admit sweep, TTL janitor's dispatching-marker read fails: the stamp is withheld" "$(saw 'Full pre-admission done (admit role')/$(saw 'Full pre-admission NOT stamped')" "0/1"
clean; sweep GATE_ROLE=admit FAKE_BD_FAIL_RUNNING=1
eq "admit sweep, TTL janitor's live-run read fails: the stamp is withheld" "$(saw 'Full pre-admission done (admit role')/$(saw 'Full pre-admission NOT stamped')" "0/1"

echo "── 4. mutants: each guard has teeth ──"
# mut <old> <new>: stages a copy of the dispatcher where the ONE occurrence of <old> is replaced by <new> (a mutant that changes nothing is a test bug, said as FAIL).
mut() {
  python3 - "$ROOT/orig.sh" "$STAGED" "$1" "$2" <<'PY' || { bad "mutant did not apply: $1"; return 1; }
import sys
s = open(sys.argv[1], encoding="utf-8").read()
if s.count(sys.argv[3]) != 1: sys.exit(1)
open(sys.argv[2], "w", encoding="utf-8").write(s.replace(sys.argv[3], sys.argv[4]))
PY
}
NOWZ="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
mut '[ "${_gf_young%% *}" = "young" ]' 'false' && { clean; sweep GATE_ROLE=finalize FAKE_STARTED="$NOWZ"; eq "mutant: the young-run guard removed → the finalizer touches runs under admission (red)" "$(reached)" "r1 r2 r3 r4"; }
mut '        if [ "${_gf_dec%% *}" != "yes" ]; then
          log "Finalizer pass: stopping' '        if false; then
          log "Finalizer pass: stopping' && { clean; live_pid; sweep GATE_ROLE=finalize FLIP_DIR="$FLIP_DIR_V" FLIP_PID="$LIVE"; eq "mutant: no re-check between runs → the pass goes on under a combined sweep (red)" "$(reached)" "r1 r2 r3 r4"; }
mut '&& gate_lock_live "$GATE_FIN_LOCK_DIR"; then' '&& false; then' && { clean; held "$FIN_LOCK"; sweep; eq "mutant: the combined sweep ignores a live finalizer → both finalize the same runs (red)" "$(reached)" "r1 r2 r3 r4"; }
mut '[ "$GATE_ROLE_EFF" != "finalize" ] || _GATE_HB_FILE=' '[ 1 = 1 ] || _GATE_HB_FILE=' && { clean; : > "$HB_ADM"; old_mtime "$HB_ADM"; M0="$(mt "$HB_ADM")"; sweep GATE_ROLE=finalize; eq "mutant: the finalizer shares the admission heartbeat → red" "$([ "$M0" = "$(mt "$HB_ADM")" ] && echo intacto || echo tocado)" "tocado"; }
mut '  admit)    GATE_PHASE_C_ENABLED=0 ;;' '  admit)    GATE_PHASE_C_ENABLED=1 ;;' && { clean; sweep GATE_ROLE=admit; eq "mutant: the admit role still runs Phase C → red" "$(reached)" "r1 r2 r3 r4"; }
mut '[ "$GATE_ROLE_EFF" != "finalize" ] || GATE_LOCK_DIR="$GATE_FIN_LOCK_DIR"' ':' && { clean; held "$ADM_LOCK" admit; sweep GATE_ROLE=finalize; eq "mutant: the finalizer shares the admission lock → it yields to a live admission (red)" "$(reached)" ""; }
mut 'elif [ "${PC_LIST_READ:-0}" != "1" ]; then' 'elif false; then' && { clean; sweep GATE_ROLE=finalize FAKE_BD_FAIL_RUNNING=1; eq "mutant: the finalizer does not tell an unreadable list from an empty one → it claims '0 run(s)' (red)" "$(saw 'Finalizer pass done: 0 run(s)')" "1"; }
mut 'if [ "${GATE_JANITORS_READ_OK:-0}" = "1" ]; then _gl_full="yes"' 'if true; then _gl_full="yes"' && { clean; sweep GATE_ROLE=admit FAKE_GC_SESSION_FAIL=1; eq "mutant: the admit stamp ignores the janitors' reads → it stamps over a skipped janitor (red)" "$(saw 'Full pre-admission done (admit role')" "1"; }
cp "$ROOT/orig.sh" "$STAGED"
# pure-function mutants: the same table against a copy of the function with one guard removed
fnmut() { # fnmut <marker> <old> <new> <the answer of the REAL guard> <label> <function and arguments...>: the mutant must answer something else
  local _m="$1" _o="$2" _n="$3" _e="$4" _l="$5"; shift 5
  sed -n "/SELFTEST-EXTRACT $_m: BEGIN/,/SELFTEST-EXTRACT $_m: END/p" "$DISPATCHER" | python3 -c 'import sys; s=sys.stdin.read(); assert s.count(sys.argv[1])==1; print(s.replace(sys.argv[1],sys.argv[2]))' "$_o" "$_n" > "$ROOT/m.sh" \
    || { bad "$_l: mutant did not apply"; return; }
  _g="$( (source "$ROOT/m.sh"; "$@") 2>/dev/null | awk '{print $1}')"
  if [ "$_g" != "$_e" ]; then ok "$_l (the mutant answers [$_g], the guard answers [$_e])"; else bad "$_l: the mutant SURVIVED (still answers [$_e])"; fi
}
fnmut gate-finalize-may-run-fn '*)     echo "no the admission lock is held' '*)     echo "yes the admission lock is held' no "mutant: a combined lock no longer refuses the finalizer (red)" gate_finalize_may_run live combined
fnmut gate-fin-young-run-fn '-lt "$_g" ]' '-le 0 ]' young "mutant: a run is never young (red)" gate_fin_young_run 1000 1100 300

echo
echo "gate-kzulj9w5-split: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
