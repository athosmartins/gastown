#!/usr/bin/env bash
# gate-ack-durable-skip.selftest.sh — ga-j63lcqf: a slot whose FIRST task nudge was refused (session still `creating`) but whose DURABLE channel is
# proven does not keep the admission round waiting in the Step 7b ACK loop.
#
# THE BUG (measured 13/12 16:48-16:57 in quality-gate-dispatcher.log): one admission round took ~8.5 min for ONE review; ~4 min of it was the Step 7b ACK
# loop under the gate lock (state=creating, 4 attempts, "Re-fila NÃO entregue"), because the nudge to a `creating` session is refused
# (REVIEWER_NUDGE_SENT=0) and gate_ack_loop_needed (ga-86aie91) only skips when EVERY not-yet-ACKed slot has REVIEWER_NUDGE_SENT=1. The round admitted
# 5-6 reviews/h against a need of 8-9/h. The task was never at risk: the verdict bead is assigned to the session and carries the task as a comment
# (ga-67hae), the reviewer's startup protocol polls exactly that (primary channel), and the nudge is only the fast-path. REVIEWER_POINTER_OK[k]=1 is the
# dispatcher's own "durable channel proven" flag (assignment verified AND the task read back embedded).
#
# WHAT IT PROVES (the REAL gate_ack_loop_needed and the REAL Step 7b region, extracted by their SELFTEST-EXTRACT markers):
#   1. gate_ack_loop_needed: a not-yet-ACKed slot with NUDGE_SENT != 1 does NOT force the loop when REVIEWER_POINTER_OK is exactly "1"; with the flag 0,
#      unset, empty, junk or the array undeclared, the loop still runs (the old behaviour is the inert state); one proven + one unproven slot = loop runs;
#      the kill switches (GATE_ACK_SKIP=0, .gc/gate-ack-skip.off) bring the loop back even for a proven slot; a typo keeps the skip on.
#   2. The Step 7b region with a refused-but-proven slot: returns at once with ACK_WAIT_SECS=20, reads nothing, retries nothing, logs WHY (ga-j63lcqf),
#      prints no "never ACKed", makes ONE step-7b-skip collect.
#   3. The same region with an unproven refused slot, a mixed run, or a kill switch: the loop runs exactly as before (retry delivered, "never ACKed").
#   4. gate_peek_baseline_fill takes no peek for a refused-but-proven slot (the soft ACK that reads it does not run).
#   5. bash -n on both bash 5 and the macOS /bin/bash 3.2.
# Exit 0 iff every assertion holds.  Run it against another dispatcher with GATE_ACK_DURABLE_SELFTEST_DISPATCHER=<file>.

set -Eeuo pipefail
trap 'echo "FATAL: selftest aborted at line $LINENO (rc=$?) — a command failed outside an assertion"; exit 1' ERR

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_ACK_DURABLE_SELFTEST_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }
command -v jq >/dev/null 2>&1      || { echo "FATAL: jq missing"; exit 2; }
HB=/bin/bash   # the harness runs under the shell the dispatcher is written for (3.2 on the mini)

SB="$(mktemp -d "${TMPDIR:-/tmp}/gate-ack-durable-skip-selftest.XXXXXX")"
CITY="$SB/city"; FAKEBIN="$SB/bin"; mkdir -p "$CITY/.gc" "$CITY/scripts" "$FAKEBIN"
cleanup() { rm -rf "$SB" 2>/dev/null || true; }
trap cleanup EXIT

# fakes: gc logs every call (`session peek` answers a fixed line, `session list --json` answers []), bd-list-cached.sh answers a still-pending verdict bead
cat > "$FAKEBIN/gc" <<'EOF'
#!/bin/bash
echo "gc $*" >> "$FAKE_GC_LOG"
case "$*" in
  *"session peek"*) printf 'quiet\n' ;;
  *"session list"*) printf '[]\n' ;;
esac
exit 0
EOF
cat > "$CITY/scripts/bd-list-cached.sh" <<'EOF'
#!/bin/bash
echo "bd-list-cached $*" >> "$FAKE_BD_LOG"
printf '{"labels":["verdict:pending"]}\n'
EOF
chmod +x "$FAKEBIN/gc" "$CITY/scripts/bd-list-cached.sh"
export FAKE_GC_LOG="$SB/gc.log" FAKE_BD_LOG="$SB/bd.log"
QUIET_CKSUM="$(printf 'quiet\n' | cksum | awk '{print $1}')"

FN_REAL="$SB/fn-real.txt"; BLK_REAL="$SB/blk-real.txt"; PB_REAL="$SB/pb-real.txt"
sed -n '/# SELFTEST-EXTRACT gate-ack-loop-needed-fn: BEGIN/,/# SELFTEST-EXTRACT gate-ack-loop-needed-fn: END/p' "$DISPATCHER" > "$FN_REAL"
sed -n '/# SELFTEST-EXTRACT step-7b-ack-block: BEGIN/,/# SELFTEST-EXTRACT step-7b-ack-block: END/p' "$DISPATCHER" > "$BLK_REAL"
sed -n '/# SELFTEST-EXTRACT gate-peek-baseline: BEGIN/,/# SELFTEST-EXTRACT gate-peek-baseline: END/p' "$DISPATCHER" > "$PB_REAL"
echo "== gate-ack-durable-skip.selftest (ga-j63lcqf) =="
if [ ! -s "$FN_REAL" ] || [ ! -s "$BLK_REAL" ] || [ ! -s "$PB_REAL" ]; then
  bad "the dispatcher lacks a 'gate-ack-loop-needed-fn', 'step-7b-ack-block' or 'gate-peek-baseline' SELFTEST-EXTRACT block ($DISPATCHER)"
  trap - ERR; echo "RESULT: PASS=$PASS FAIL=$FAIL"; exit 1
fi

unit_rc() {  # unit_rc <name> <setup> <env-prefix> → the rc of gate_ack_loop_needed, or CRASH (shell: $UNIT_SH, else /bin/bash)
  local n="$1" setup="$2" envp="$3" out
  { printf '#!/bin/bash\nset -euo pipefail\nexport GC_CITY="%s"\n%s\n%s\n' "$CITY" "$envp" "$setup"
    cat "$FN_REAL"
    printf 'rc=0; gate_ack_loop_needed || rc=$?\necho "RC=$rc"\n'; } > "$SB/unit-$n.sh"
  if out=$(${UNIT_SH:-$HB} "$SB/unit-$n.sh" 2>/dev/null); then printf '%s' "${out##*RC=}"; else printf 'CRASH'; fi
}
unit_u() {   # unit_u <label> <name> <setup> <env> <expected rc>
  local got; got="$(unit_rc "$2" "$3" "${4:-}")"
  if [ "$got" = "$5" ]; then ok "$1 → rc $5"; else bad "$1 → expected rc $5, got $got"; fi
}

# harness for the Step 7b region: stubs + the arrays of <setup> + the function + the region
mk_block() {  # mk_block <name> <setup> <env-prefix> → path of the harness script
  local n="$1" setup="$2" envp="$3"
  { cat <<EOF
#!/bin/bash
set -euo pipefail
export GC_CITY="$CITY" PATH="$FAKEBIN:\$PATH" FAKE_GC_LOG="$SB/gc.log" FAKE_BD_LOG="$SB/bd.log"
OUT="$SB/out-$n.log"; : > "\$OUT"
log()  { echo "LOG \$*"  >> "\$OUT"; }
warn() { echo "WARN \$*" >> "\$OUT"; }
gc_json_or_unknown() { "\$@"; }
session_is_booting() { echo 0; }
session_peek_reports_dead() { echo 0; }
gate_midsweep_collect() { echo "MIDSWEEP \$1" >> "\$OUT"; return 0; }
# the real contract (ga-g3m45n): a retry for a slot whose nudge the queue already accepted does nothing and answers 10
gate_deliver_review_task() { echo "DELIVER slot=\$1 mode=\$6" >> "\$OUT"; if [ "\$6" = retry ] && [ "\${REVIEWER_NUDGE_SENT[\$1]:-0}" = 1 ]; then return 10; fi; REVIEWER_NUDGE_SENT[\$1]=1; return 0; }
RECONVENE_GRACE_SECS=360
$envp
$setup
EOF
    cat "$FN_REAL"; cat "$BLK_REAL"
    printf 'echo "BLOCK_DONE" >> "$OUT"\n'; } > "$SB/blk-$n.sh"
  echo "$SB/blk-$n.sh"
}
run_block() {  # run_block <name> <setup> <env-prefix> <max-secs> → "<rc>:<elapsed>" (killed after <max-secs>); the log is $SB/out-<name>.log
  local n="$1" max="${4:-30}" f t0 pid rc i=0
  f=$(mk_block "$1" "$2" "$3")
  : > "$FAKE_GC_LOG"; : > "$FAKE_BD_LOG"
  t0=$(date +%s)
  $HB "$f" >/dev/null 2>"$SB/err-$n.log" & pid=$!
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt $((max * 5)) ]; do sleep 0.2; i=$((i+1)); done
  if kill -0 "$pid" 2>/dev/null; then kill "$pid" 2>/dev/null || true; sleep 0.2; kill -9 "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; rc=124
  else wait "$pid" 2>/dev/null && rc=0 || rc=$?; fi
  echo "$rc:$(( $(date +%s) - t0 ))"
}
out_has() { grep -q -- "$2" "$SB/out-$1.log" 2>/dev/null; }
out_cnt() { grep -c -- "$2" "$SB/out-$1.log" 2>/dev/null || true; }

NOW="$(date +%s)"
# slot setups: 1 reviewer, <nudge flag setup> <pointer flag setup>
slot1() { printf 'VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(s1); REVIEWER_ACKED=(0); REVIEWER_PEEK_BASELINE=(%s); REVIEW_TASKS=(task); SLOT_SPAWN_EPOCH=(%s); %s; %s\n' "$QUIET_CKSUM" "$NOW" "$1" "$2"; }
# 2 reviewers: slot 0 = refused + proven; slot 1 = <nudge flag setup> <pointer flag setup> given as an element each
slot2() { printf 'VERDICT_BEAD_IDS=(vb1 vb2); SESSION_IDS=(s1 s2); REVIEWER_ACKED=(0 0); REVIEWER_PEEK_BASELINE=(%s %s); REVIEW_TASKS=(t1 t2); SLOT_SPAWN_EPOCH=(%s %s); REVIEWER_NUDGE_SENT=(0 %s); REVIEWER_POINTER_OK=(1 %s)\n' "$QUIET_CKSUM" "$QUIET_CKSUM" "$NOW" "$NOW" "$1" "$2"; }

S_REF_OK="$(slot1 'REVIEWER_NUDGE_SENT=(0)' 'REVIEWER_POINTER_OK=(1)')"      # first send refused, durable channel proven  ← the bug
S_REF_P0="$(slot1 'REVIEWER_NUDGE_SENT=(0)' 'REVIEWER_POINTER_OK=(0)')"      # refused, durable channel NOT proven
S_REF_PU="$(slot1 'REVIEWER_NUDGE_SENT=(0)' 'REVIEWER_POINTER_OK=()')"       # refused, nobody filled the pointer flag in
S_REF_PE="$(slot1 'REVIEWER_NUDGE_SENT=(0)' "REVIEWER_POINTER_OK=('')")"     # refused, empty pointer flag
S_REF_PJ="$(slot1 'REVIEWER_NUDGE_SENT=(0)' 'REVIEWER_POINTER_OK=(x)')"      # refused, junk pointer flag
S_REF_P2="$(slot1 'REVIEWER_NUDGE_SENT=(0)' 'REVIEWER_POINTER_OK=(2)')"      # refused, "truthy but not 1"
S_UNS_OK="$(slot1 'REVIEWER_NUDGE_SENT=()' 'REVIEWER_POINTER_OK=(1)')"       # nudge flag never filled in, durable channel proven
S_ACC_P0="$(slot1 'REVIEWER_NUDGE_SENT=(1)' 'REVIEWER_POINTER_OK=(0)')"      # accepted (ga-86aie91 case), pointer flag irrelevant
S_ACKD_P0='VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(s1); REVIEWER_ACKED=(1); REVIEWER_NUDGE_SENT=(0); REVIEWER_POINTER_OK=(0)'
S_NOPTR_ARR='VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(s1); REVIEWER_ACKED=(0); REVIEWER_NUDGE_SENT=(0)'   # REVIEWER_POINTER_OK not declared at all
S_TWO_OK="$(slot2 0 1)"       # both refused, both proven
S_TWO_ACC="$(slot2 1 0)"      # slot 0 refused+proven, slot 1 accepted
S_TWO_MIX="$(slot2 0 0)"      # slot 0 refused+proven, slot 1 refused and NOT proven

# ── 1. the decision, unit level ─────────────────────────────────────────────────────────────────────────────────────
echo "-- 1. gate_ack_loop_needed"
unit_u "refused first send + durable channel proven = skip (THE BUG)"     d1  "$S_REF_OK"  ""                       1
unit_u "refused + pointer flag 0 = the loop runs"                          d2  "$S_REF_P0"  ""                       0
unit_u "refused + pointer flag unset = the loop runs"                      d3  "$S_REF_PU"  ""                       0
unit_u "refused + pointer flag empty = the loop runs"                      d4  "$S_REF_PE"  ""                       0
unit_u "refused + pointer flag junk = the loop runs"                       d5  "$S_REF_PJ"  ""                       0
unit_u "refused + pointer flag 2 = the loop runs (only a literal 1 counts)" d6 "$S_REF_P2"  ""                       0
unit_u "nudge flag unset + proven = skip (the durable channel does not need the flag)" d7 "$S_UNS_OK" ""             1
unit_u "accepted nudge, pointer flag 0 = skip (ga-86aie91 unchanged)"       d8  "$S_ACC_P0"  ""                       1
unit_u "ACKed slot = skip whatever its flags say (unchanged)"               d9  "$S_ACKD_P0" ""                       1
unit_u "pointer array not declared (set -u, /bin/bash) = the loop runs, no crash" d10 "$S_NOPTR_ARR" ""             0
if [ "$(UNIT_SH=bash unit_rc d10b "$S_NOPTR_ARR" "")" = "0" ]; then ok "pointer array not declared ($(bash --version | head -1 | cut -c1-24)) → rc 0, no crash"; else bad "undeclared pointer array crashes or skips under $(bash --version | head -1 | cut -c1-24)"; fi
unit_u "two refused slots, both proven = skip"                              d11 "$S_TWO_OK"  ""                       1
unit_u "one refused+proven, one accepted = skip"                            d12 "$S_TWO_ACC" ""                       1
unit_u "one refused+proven, one refused and NOT proven = the loop runs"     d13 "$S_TWO_MIX" ""                       0
unit_u "GATE_ACK_SKIP=0 brings the loop back for a proven slot"             d14 "$S_REF_OK"  "export GATE_ACK_SKIP=0" 0
unit_u "GATE_ACK_SKIP typo keeps the skip ON for a proven slot"             d15 "$S_REF_OK"  "export GATE_ACK_SKIP=banana" 1
touch "$CITY/.gc/gate-ack-skip.off"
unit_u "off-file brings the loop back for a proven slot"                    d16 "$S_REF_OK"  ""                       0
rm -f "$CITY/.gc/gate-ack-skip.off"
unit_u "off-file removed = skip again"                                      d17 "$S_REF_OK"  ""                       1

# ── 2/3. the Step 7b region, behaviour ──────────────────────────────────────────────────────────────────────────────
sc_skip_proven() {   # <name> <setup>   ACK_WAIT_SECS=20 as in production: the round must not wait
  local r; r=$(run_block "$1" "$2" "export ACK_WAIT_SECS=20" 8)
  [ "${r%%:*}" = "0" ] || return 1                                    # finished (not killed, not crashed)
  [ "${r##*:}" -le 5 ] || return 2                                    # …without the 4 x (reads + 20 s) the old loop spent
  out_has "$1" 'Step 7b (ga-j63lcqf)' || return 3                     # says why
  [ "$(out_cnt "$1" 'never ACKed')" = "0" ] || return 4
  [ "$(out_cnt "$1" 'MIDSWEEP step-7b-skip')" = "1" ] || return 5
  [ "$(out_cnt "$1" 'MIDSWEEP step-7b-ack')" = "0" ] || return 6
  [ "$(out_cnt "$1" 'DELIVER')" = "0" ] || return 7                   # no retry is attempted
  [ ! -s "$FAKE_GC_LOG" ] || return 8                                 # no `gc session peek/list`
  [ ! -s "$FAKE_BD_LOG" ] || return 9                                 # no bd read
  out_has "$1" 'BLOCK_DONE' || return 10
  return 0
}
sc_loop_runs() {   # <name> <setup> <env> <expect-deliver-slot>   the loop must run as before
  local r; r=$(run_block "$1" "$2" "export ACK_MAX_RETRIES=3 ACK_WAIT_SECS=1; $3" 20)
  [ "${r%%:*}" = "0" ] || return 1
  [ "${r##*:}" -ge 2 ] || return 2                                    # it waited (3 attempts, 1 s between)
  ! out_has "$1" 'Step 7b (ga-j63lcqf)' || return 3
  ! out_has "$1" 'Step 7b (ga-86aie91)' || return 4
  [ "$(out_cnt "$1" 'MIDSWEEP step-7b-skip')" = "0" ] || return 5
  [ "$(out_cnt "$1" 'MIDSWEEP step-7b-ack')" -ge 1 ] || return 6
  out_has "$1" "DELIVER slot=$4 mode=retry" || return 7
  out_has "$1" 'never ACKed after 3 attempts' || return 8
  [ -s "$FAKE_GC_LOG" ] || return 9
  out_has "$1" 'BLOCK_DONE' || return 10
  return 0
}
echo "-- 2. refused first send + durable channel proven: the region does not wait"
if sc_skip_proven p_skip "$S_REF_OK"; then ok "returns at once (ACK_WAIT_SECS=20), no reads, no retry, one step-7b-skip collect, no 'never ACKed', says why"
else bad "skip scenario failed (code $?) — see $SB/out-p_skip.log"; sed -n 1,12p "$SB/out-p_skip.log" 2>/dev/null | cut -c1-200; fi
if sc_skip_proven p_skip2 "$S_TWO_OK"; then ok "two refused+proven slots → returns at once"; else bad "two-slot skip scenario failed (code $?)"; fi
echo "-- 3. an unproven slot, a mixed run, a kill switch: the loop runs as before"
if sc_loop_runs p_p0  "$S_REF_P0"  "" 0; then ok "refused + pointer flag 0 → retry delivered, 'never ACKed' reported"; else bad "unproven-slot scenario failed (code $?)"; fi
if sc_loop_runs p_pu  "$S_REF_PU"  "" 0; then ok "refused + pointer flag unset → the loop runs"; else bad "unset-pointer scenario failed (code $?)"; fi
if sc_loop_runs p_pj  "$S_REF_PJ"  "" 0; then ok "refused + junk pointer flag → the loop runs"; else bad "junk-pointer scenario failed (code $?)"; fi
if sc_loop_runs p_mix "$S_TWO_MIX" "" 1; then ok "one proven + one unproven → the loop runs and re-queues the unproven one (slot 1)"; else bad "mixed scenario failed (code $?)"; fi
if sc_loop_runs p_ksw "$S_REF_OK"  "export GATE_ACK_SKIP=0" 0; then ok "GATE_ACK_SKIP=0 with a proven slot → the loop runs"; else bad "kill-switch (env) scenario failed (code $?)"; fi
touch "$CITY/.gc/gate-ack-skip.off"
if sc_loop_runs p_off "$S_REF_OK"  "" 0; then ok "off-file with a proven slot → the loop runs"; else bad "kill-switch (file) scenario failed (code $?)"; fi
rm -f "$CITY/.gc/gate-ack-skip.off"

# ── 4. the peek baseline waits for a loop that will run ─────────────────────────────────────────────────────────────
echo "-- 4. gate_peek_baseline_fill"
pb_peeks() {  # pb_peeks <name> <setup-with-empty-baselines> → number of `gc session peek` calls the fill made
  local n="$1" setup="$2"
  { printf '#!/bin/bash\nset -euo pipefail\nexport GC_CITY="%s" PATH="%s:$PATH" FAKE_GC_LOG="%s"\n%s\n' "$CITY" "$FAKEBIN" "$SB/pb-$n.gc.log" "$setup"
    cat "$FN_REAL" "$PB_REAL"
    printf 'gate_peek_baseline_fill\n'; } > "$SB/pb-$n.sh"
  : > "$SB/pb-$n.gc.log"
  $HB "$SB/pb-$n.sh" >/dev/null 2>&1 || { echo CRASH; return 0; }
  grep -c 'session peek' "$SB/pb-$n.gc.log" 2>/dev/null || true
}
E_REF_OK='VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(s1); REVIEWER_ACKED=(0); REVIEWER_PEEK_BASELINE=(); REVIEWER_NUDGE_SENT=(0); REVIEWER_POINTER_OK=(1)'
E_REF_P0='VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(s1); REVIEWER_ACKED=(0); REVIEWER_PEEK_BASELINE=(); REVIEWER_NUDGE_SENT=(0); REVIEWER_POINTER_OK=(0)'
if [ "$(pb_peeks b1 "$E_REF_OK")" = "0" ]; then ok "refused + proven → no peek (the loop that reads it is not run)"; else bad "a peek is taken for a refused+proven slot: $(pb_peeks b1 "$E_REF_OK") call(s)"; fi
if [ "$(pb_peeks b2 "$E_REF_P0")" = "1" ]; then ok "refused + unproven → the peek is taken (the loop runs)"; else bad "refused+unproven slot: expected 1 peek, got $(pb_peeks b2 "$E_REF_P0")"; fi

# ── 5. syntax ───────────────────────────────────────────────────────────────────────────────────────────────────────
echo "-- 5. syntax"
if bash -n "$DISPATCHER" 2>/dev/null; then ok "bash -n (default bash)"; else bad "bash -n failed"; fi
if $HB -n "$DISPATCHER" 2>/dev/null; then ok "/bin/bash -n ($($HB --version | head -1 | cut -c1-34))"; else bad "/bin/bash -n failed"; fi

trap - ERR
echo "RESULT: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi
