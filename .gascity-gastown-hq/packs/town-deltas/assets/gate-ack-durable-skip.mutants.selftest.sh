#!/usr/bin/env bash
# gate-ack-durable-skip.mutants.selftest.sh — ga-j63lcqf: the mutant battery for gate-ack-durable-skip.selftest.sh (that file is repro-locked, so the
# mutants live here). Each mutant is a one-edit copy of the live dispatcher; the locked selftest is run against it (GATE_ACK_DURABLE_SELFTEST_DISPATCHER)
# and MUST go red. The unmutated dispatcher must go green first (otherwise "red" would prove nothing).
# Heavy (~30 s per run, 8 runs): run it through heavy-guard.sh, e.g.  heavy-guard.sh --what ga-j63lcqf-mutants -- bash gate-ack-durable-skip.mutants.selftest.sh
# Also pins the wording the operator reads (the initial-delivery warning and the skip log) with plain greps on the live file.
# ga-ga16cn9: the same dispatcher mutated in gate_slot_is_remote / its call in gate_ack_loop_needed is run against gate-ack-remote-slot.selftest.sh (also
# repro-locked, so these mutants live here too): none of the 30 assertions or 7 mutants of the durable-skip selftest sets REVIEWER_TEMPLATE, which is how
# the remote-slot hole got through. The baseline of that selftest must be green as well.
# Exit 0 iff the baseline is green, every mutant is caught and the wiring greps hold.

set -Eeuo pipefail
trap 'echo "FATAL: mutants selftest aborted at line $LINENO (rc=$?) — a command failed outside an assertion"; exit 1' ERR

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_ACK_DURABLE_MUTANTS_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
TEST="$SELF_DIR/gate-ack-durable-skip.selftest.sh"
TEST_REMOTE="$SELF_DIR/gate-ack-remote-slot.selftest.sh"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
[ -r "$DISPATCHER" ] && [ -r "$TEST" ] && [ -r "$TEST_REMOTE" ] || { echo "FATAL: missing $DISPATCHER, $TEST or $TEST_REMOTE"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 missing"; exit 2; }

SB="$(mktemp -d "${TMPDIR:-/tmp}/gate-ack-durable-mutants.XXXXXX")"
cleanup() { rm -rf "$SB" 2>/dev/null || true; }
trap cleanup EXIT

mutate() {   # mutate <dst> <old> <new> → rc 0 iff <old> was found exactly once in the live dispatcher and replaced (a vacuous mutant is a test bug)
  OLD="$2" NEW="$3" SRC="$DISPATCHER" DST="$1" python3 -I - <<'PYEOF'
import os, sys
s = open(os.environ['SRC']).read(); o = os.environ['OLD']
if s.count(o) != 1:
    sys.stderr.write("mutant pattern found %d times: %r\n" % (s.count(o), o)); sys.exit(3)
open(os.environ['DST'], 'w').write(s.replace(o, os.environ['NEW']))
PYEOF
}
run_test() {   # run_test <dispatcher> [<selftest, default the durable-skip one>] → rc of that locked selftest against the dispatcher (bounded)
  local rc=0
  GATE_ACK_DURABLE_SELFTEST_DISPATCHER="$1" GATE_ACK_REMOTE_SELFTEST_DISPATCHER="$1" timeout 240 bash "${2:-$TEST}" >"$SB/last.out" 2>&1 || rc=$?
  echo "$rc"
}
catch() {   # catch <label> <old> <new> [<selftest that must go red, default the durable-skip one>]
  local f="$SB/mut-$RANDOM.sh" rc
  if ! mutate "$f" "$2" "$3"; then bad "mutant is vacuous: $1"; return 0; fi
  rc="$(run_test "$f" "${4:-$TEST}")"
  if [ "$rc" != "0" ]; then ok "mutant caught (rc $rc): $1"; else bad "mutant SURVIVED: $1"; fi
}

echo "== gate-ack-durable-skip.mutants.selftest (ga-j63lcqf, ga-ga16cn9) =="
echo "-- baseline"
base_rc="$(run_test "$DISPATCHER")"
if [ "$base_rc" = "0" ]; then ok "the unmutated dispatcher passes the locked selftest"; else bad "the unmutated dispatcher FAILS the locked selftest (rc $base_rc) — mutants prove nothing"; tail -15 "$SB/last.out"; fi
base_rc="$(run_test "$DISPATCHER" "$TEST_REMOTE")"
if [ "$base_rc" = "0" ]; then ok "the unmutated dispatcher passes the locked remote-slot selftest"; else bad "the unmutated dispatcher FAILS the locked remote-slot selftest (rc $base_rc) — its mutants prove nothing"; tail -15 "$SB/last.out"; fi

echo "-- mutants of gate_ack_loop_needed / Step 7b"
POK='    if [ "${REVIEWER_POINTER_OK[$_k]:-0}" = "1" ] && ! gate_slot_is_remote "$_k"; then continue; fi'   # ga-ga16cn9: the flag AND a local slot
catch "durable-channel rule removed (the 4-minute wait is back)"                 "$POK" '    :'
catch "any non-zero pointer flag counts as proven (junk / 2 skip the loop)"     "$POK" '    if [ "${REVIEWER_POINTER_OK[$_k]:-0}" != "0" ] && ! gate_slot_is_remote "$_k"; then continue; fi'
catch "an unset pointer flag counts as proven (the inert state is lost)"        "$POK" '    if [ "${REVIEWER_POINTER_OK[$_k]:-1}" = "1" ] && ! gate_slot_is_remote "$_k"; then continue; fi'
catch "pointer flag read from the wrong slot"                                   "$POK" '    if [ "${REVIEWER_POINTER_OK[0]:-0}" = "1" ] && ! gate_slot_is_remote "$_k"; then continue; fi'
catch "env kill switch ignored"  '  case "${GATE_ACK_SKIP:-1}" in 0) return 0 ;; esac' '  :'
catch "off-file kill switch ignored" '  if [ -e "${GC_CITY:-/nonexistent}/.gc/gate-ack-skip.off" ]; then return 0; fi' '  :'
catch "skip log never says the durable reason" '  if [ "$_ack_dur" -gt 0 ]; then' '  if false; then'

echo "-- mutants of the remote-slot rule (ga-ga16cn9, run against gate-ack-remote-slot.selftest.sh)"
catch "remote check dropped from gate_ack_loop_needed (the flag alone proves the channel again)" ' && ! gate_slot_is_remote "$_k"; then continue; fi' '; then continue; fi' "$TEST_REMOTE"
catch "remote check asked about the wrong slot (slot 0 always)"                  ' && ! gate_slot_is_remote "$_k"; then continue; fi' ' && ! gate_slot_is_remote 0; then continue; fi' "$TEST_REMOTE"
catch "remote check inverted (a local slot counts as remote)"                    ' && ! gate_slot_is_remote "$_k"; then continue; fi' ' && gate_slot_is_remote "$_k"; then continue; fi' "$TEST_REMOTE"
catch "helper reads the template of slot 0 whatever the slot"                    'local _t="${REVIEWER_TEMPLATE[${1:-0}]:-}"' 'local _t="${REVIEWER_TEMPLATE[0]:-}"' "$TEST_REMOTE"
catch "helper never says remote (empty-template guard returns before the match)" '  [ -n "$_t" ] || return 1' '  return 1' "$TEST_REMOTE"
catch "helper forgets the Hetzner template"                                      '[ "$_t" = "${GATE_REMOTE_TEMPLATE:-gate-reviewer-remote}" ] || ' '' "$TEST_REMOTE"
catch "helper forgets the mini 16 template"                                      '[ "$_t" = "${GATE_REMOTE_MINI16_TEMPLATE:-gate-reviewer-remote-mini16}" ] || ' '' "$TEST_REMOTE"
catch "helper forgets the MBP template"                                          ' || [ "$_t" = "${GATE_REMOTE_MBP_TEMPLATE:-gate-reviewer-remote-mbp}" ]' '' "$TEST_REMOTE"
catch "helper ignores the GATE_REMOTE_TEMPLATE override"                         '"${GATE_REMOTE_TEMPLATE:-gate-reviewer-remote}" ] || [ "$_t" = "${GATE_REMOTE_MINI16' '"gate-reviewer-remote" ] || [ "$_t" = "${GATE_REMOTE_MINI16' "$TEST_REMOTE"

echo "-- wording the operator reads (live file)"
D="$DISPATCHER"
[ "$(grep -c 'Step 7b does not wait on this slot alone (ga-j63lcqf)' "$D" || true)" = "1" ] && ok "initial-delivery warning names the durable channel for a proven slot" || bad "initial-delivery warning for a proven slot is missing or duplicated"
[ "$(grep -c 'Initial queue/submit to session $SESSION_ID failed — Step 7b will retry (reviewer $i)' "$D" || true)" = "1" ] && ok "unproven slot keeps the 'Step 7b will retry' warning" || bad "the 'Step 7b will retry' warning for an unproven slot is missing or duplicated"
[ "$(grep -c '"Step 7b (ga-j63lcqf):' "$D" || true)" = "1" ] && ok "one 'Step 7b (ga-j63lcqf)' skip log line" || bad "the 'Step 7b (ga-j63lcqf)' skip log line is missing or duplicated"
[ "$(grep -c '"Step 7b (ga-86aie91):' "$D" || true)" = "1" ] && ok "the ga-86aie91 skip log line is intact" || bad "the 'Step 7b (ga-86aie91)' skip log line is missing or duplicated"
# ga-ga16cn9: the warning has no extractable unit (it sits in the main flow), so its use of the shared test is pinned here, and so is the absence of a second copy of the test.
[ "$(grep -c '&& ! gate_slot_is_remote "$((i-1))"; then' "$D" || true)" = "1" ] && ok "the initial-delivery warning asks gate_slot_is_remote before it says 'pulls its task'" || bad "the initial-delivery warning does not use gate_slot_is_remote (or it is duplicated)"
[ "$(grep -c 'gate_slot_is_remote "$_slot"' "$D" || true)" = "1" ] && ok "gate_deliver_review_task forces the pointer off through gate_slot_is_remote" || bad "gate_deliver_review_task does not use gate_slot_is_remote"
[ "$(grep -c 'if gate_slot_is_remote "$_idx"; then' "$D" || true)" = "1" ] && ok "respawn_reviewer_slot asks gate_slot_is_remote" || bad "respawn_reviewer_slot does not use gate_slot_is_remote"
[ "$(grep -c 'REVIEWER_TEMPLATE\[[^]]*\]:-}" = "${GATE_REMOTE' "$D" || true)" = "0" ] && ok "no second inline copy of the remote-template test" || bad "an inline remote-template test is back (it must go through gate_slot_is_remote)"
if bash -n "$D" 2>/dev/null && /bin/bash -n "$D" 2>/dev/null; then ok "bash -n (bash 5 and /bin/bash 3.2)"; else bad "bash -n failed"; fi

trap - ERR
echo "RESULT: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi
