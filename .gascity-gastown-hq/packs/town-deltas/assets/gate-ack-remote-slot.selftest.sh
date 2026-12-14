#!/usr/bin/env bash
# gate-ack-remote-slot.selftest.sh — ga-ga16cn9: gate_ack_loop_needed must not treat REVIEWER_POINTER_OK=1 as "durable channel proven" for a REMOTE slot.
#
# THE BUG (RARO the gate filed on ga-j63lcqf, run ga-cxs0o60): gate_deliver_review_task forces pointer_ok to 0 for a slot whose REVIEWER_TEMPLATE is
# gate-reviewer-remote / -mini16 / -mbp (the node shortcut returns no comment body, so a pointer would leave a node reviewer without a task: its FIRST
# nudge is the only carrier of the task body). But REVIEWER_POINTER_OK[k] itself stays 1 for such a slot (the dispatcher sets it template-independently),
# and gate_ack_loop_needed (ga-j63lcqf) reads only that flag: a remote slot whose first nudge was refused (REVIEWER_NUDGE_SENT=0) counted as "done", so the
# in-sweep re-send of the task was skipped. The decision (is the slot done?) read a variable the action (what the nudge carries) does not use.
# It does not fire while remote reviewers are off (no gate-remote*.on file); it arms the moment they are re-enabled.
#
# WHAT IT PROVES (the REAL gate_ack_loop_needed, extracted by its SELFTEST-EXTRACT markers; rc 0 = the loop runs, rc 1 = skipped):
#   1. refused first nudge + REVIEWER_POINTER_OK=1 + a remote template (each of the three) → the loop RUNS (the re-send is the only road for the task).
#   2. the same with a LOCAL template, or an empty/unset template (a slot nobody filled in is local, as in gate_deliver_review_task) → still skipped.
#   3. mixed runs: remote refused + local proven → the loop runs; two local proven → skipped.
#   4. an accepted nudge (NUDGE_SENT=1) on a remote slot → skipped (ga-86aie91: the nudge was the carrier and it arrived); an ACKed remote slot → skipped.
#   5. the template names follow GATE_REMOTE_*_TEMPLATE when the dispatcher's env overrides them (same variables gate_deliver_review_task reads).
#   6. the kill switches still bring the loop back (GATE_ACK_SKIP=0, .gc/gate-ack-skip.off): nothing here changes them.
#   7. bash -n on bash 5 and the macOS /bin/bash 3.2, and the extracted function runs under /bin/bash 3.2 (no crash with the arrays undeclared).
# Exit 0 iff every assertion holds.  Run it against another dispatcher with GATE_ACK_REMOTE_SELFTEST_DISPATCHER=<file>.

set -Eeuo pipefail
trap 'echo "FATAL: selftest aborted at line $LINENO (rc=$?) — a command failed outside an assertion"; exit 1' ERR

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_ACK_REMOTE_SELFTEST_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }
HB=/bin/bash   # the harness runs under the shell the dispatcher is written for (3.2 on the mini)

SB="$(mktemp -d "${TMPDIR:-/tmp}/gate-ack-remote-slot-selftest.XXXXXX")"
CITY="$SB/city"; mkdir -p "$CITY/.gc"
cleanup() { rm -rf "$SB" 2>/dev/null || true; }
trap cleanup EXIT

FN_REAL="$SB/fn-real.txt"
sed -n '/# SELFTEST-EXTRACT gate-ack-loop-needed-fn: BEGIN/,/# SELFTEST-EXTRACT gate-ack-loop-needed-fn: END/p' "$DISPATCHER" > "$FN_REAL"
echo "== gate-ack-remote-slot.selftest (ga-ga16cn9) =="
if [ ! -s "$FN_REAL" ]; then
  bad "the dispatcher lacks a 'gate-ack-loop-needed-fn' SELFTEST-EXTRACT block ($DISPATCHER)"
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

# 1 slot: first nudge refused (0), durable flag 1 (the dispatcher's own value), <template setup>
one() { printf 'VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(s1); REVIEWER_ACKED=(0); REVIEWER_NUDGE_SENT=(%s); REVIEWER_POINTER_OK=(1); %s\n' "$1" "$2"; }
# 2 slots, both refused + flag 1; <template of slot 0> <template of slot 1>
two() { printf "VERDICT_BEAD_IDS=(vb1 vb2); SESSION_IDS=(s1 s2); REVIEWER_ACKED=(0 0); REVIEWER_NUDGE_SENT=(0 0); REVIEWER_POINTER_OK=(1 1); REVIEWER_TEMPLATE=('%s' '%s')\n" "$1" "$2"; }

echo "-- 1. a remote slot with a refused first nudge: the loop runs (the re-send is the only carrier of its task)"
unit_u "gate-reviewer-remote, refused, flag 1 = the loop runs (THE BUG)"          r1 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer-remote)")"        "" 0
unit_u "gate-reviewer-remote-mini16, refused, flag 1 = the loop runs"             r2 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer-remote-mini16)")" "" 0
unit_u "gate-reviewer-remote-mbp, refused, flag 1 = the loop runs"                r3 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer-remote-mbp)")"    "" 0
unit_u "remote, nudge flag never filled in, flag 1 = the loop runs"               r4 "$(one '' "REVIEWER_TEMPLATE=(gate-reviewer-remote)")"       "" 0

echo "-- 2. a local slot is unchanged (ga-j63lcqf): skipped on the durable channel"
unit_u "gate-reviewer (local), refused, flag 1 = skip"                            l1 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer)")"               "" 1
unit_u "template slot empty, refused, flag 1 = skip (nobody filled it in = local)" l2 "$(one 0 "REVIEWER_TEMPLATE=('')")"                          "" 1
unit_u "template array not declared, refused, flag 1 = skip, no crash"             l3 "$(one 0 ":")"                                              "" 1
unit_u "a name that merely starts like a remote template is local"                 l4 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer-remote-other)")" "" 1

echo "-- 3. mixed runs"
unit_u "remote refused + local proven = the loop runs"                            m1 "$(two gate-reviewer-remote gate-reviewer)"                  "" 0
unit_u "local proven + remote refused = the loop runs (order does not matter)"    m2 "$(two gate-reviewer gate-reviewer-remote-mbp)"              "" 0
unit_u "two local proven = skip"                                                  m3 "$(two gate-reviewer gate-reviewer)"                         "" 1

echo "-- 4. what already needs nothing stays skipped"
unit_u "remote slot, nudge ACCEPTED (1) = skip (ga-86aie91)"                      a1 "$(one 1 "REVIEWER_TEMPLATE=(gate-reviewer-remote)")"        "" 1
unit_u "remote slot already ACKed = skip"                                         a2 'VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(s1); REVIEWER_ACKED=(1); REVIEWER_NUDGE_SENT=(0); REVIEWER_POINTER_OK=(1); REVIEWER_TEMPLATE=(gate-reviewer-remote)' "" 1

echo "-- 5. the template names are the ones the delivery reads (GATE_REMOTE_*_TEMPLATE)"
unit_u "GATE_REMOTE_TEMPLATE overridden: the new name is remote"                  o1 "$(one 0 "REVIEWER_TEMPLATE=(my-node-reviewer)")"            "export GATE_REMOTE_TEMPLATE=my-node-reviewer" 0
unit_u "GATE_REMOTE_TEMPLATE overridden: the default name is now local"           o2 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer-remote)")"        "export GATE_REMOTE_TEMPLATE=my-node-reviewer" 1
unit_u "GATE_REMOTE_MINI16_TEMPLATE overridden"                                   o3 "$(one 0 "REVIEWER_TEMPLATE=(m16-reviewer)")"                "export GATE_REMOTE_MINI16_TEMPLATE=m16-reviewer" 0
unit_u "GATE_REMOTE_MBP_TEMPLATE overridden"                                      o4 "$(one 0 "REVIEWER_TEMPLATE=(mbp-reviewer)")"                "export GATE_REMOTE_MBP_TEMPLATE=mbp-reviewer" 0

echo "-- 6. kill switches unchanged"
unit_u "GATE_ACK_SKIP=0 = the loop runs (local proven slot)"                      k1 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer)")"               "export GATE_ACK_SKIP=0" 0
touch "$CITY/.gc/gate-ack-skip.off"
unit_u "off-file = the loop runs (local proven slot)"                             k2 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer)")"               "" 0
rm -f "$CITY/.gc/gate-ack-skip.off"

echo "-- 7. syntax and bash 3.2"
if [ "$(UNIT_SH=bash unit_rc s1 "$(one 0 "REVIEWER_TEMPLATE=(gate-reviewer-remote)")" "")" = "0" ]; then ok "remote refused slot → rc 0 under $(bash --version | head -1 | cut -c1-24)"; else bad "remote refused slot does not run the loop under $(bash --version | head -1 | cut -c1-24)"; fi
if bash -n "$DISPATCHER" 2>/dev/null; then ok "bash -n (default bash)"; else bad "bash -n failed"; fi
if $HB -n "$DISPATCHER" 2>/dev/null; then ok "/bin/bash -n ($($HB --version | head -1 | cut -c1-34))"; else bad "/bin/bash -n failed"; fi

trap - ERR
echo "RESULT: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -eq 0 ]; then exit 0; else exit 1; fi
