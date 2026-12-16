#!/usr/bin/env bash
# gate-lane-lowrisk-report.selftest.sh (ga-8i21njd)
#
# Proves the report of the low-risk lane (gate-lane-lowrisk-report.py): from .gc/quality-gate.jsonl it says how many changes were ELIGIBLE, how many of
# them skipped the reviewer, how many were drawn for the 1-in-5 sample, what the reviewer said about the sample, and the share of FAIL in it — the number
# that says whether defects escape. A fixture log with known counts; every number is checked, and so is every way the log can be wrong
# (a log that cannot be read is exit 2, never "zero"; a DRY_RUN sweep is left out; a marker decided twice is ONE change).
# Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT="$SELF_DIR/gate-lane-lowrisk-report.py"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

echo "== gate-lane-lowrisk-report.selftest =="
if [ -r "$REPORT" ]; then ok "present: gate-lane-lowrisk-report.py"; else bad "missing: $REPORT"; fi

T="$(mktemp -d "${TMPDIR:-/tmp}/gate-lr-report.XXXXXX")" || { echo "mktemp failed"; exit 2; }
trap 'rm -rf "$T"' EXIT
NOW="2026-12-16T12:00:00Z"        # the report's clock is pinned (--now), so the window is a fact of the fixture and not of the day it runs

dec()  { printf '{"ts":"%s","event":"gate_lowrisk","decision":"%s","code":"%s","bead":"%s","rig":"whatsapp_automation","marker":"%s","branch":"b","lines":%s,"draw":%s,"every":5,"would_have_reviewers":2,"dry_run":"%s"}\n' "$1" "$2" "$3" "$4" "$5" "${6:-10}" "${7:-null}" "${8:-0}"; }
comp() { printf '{"ts":"%s","event":"dispatcher_complete","branch":"b","bead":"%s","rig":"whatsapp_automation","tier":"T","result":"%s","reason":"%s","marker":"%s","lane":"%s","reviewers":%s,"dry_run":"0"}\n' "$1" "$2" "$3" "$4" "$5" "$6" "${7:-0}"; }

LOG="$T/ok.jsonl"
{
  # 4 granted: m1 merged, m2 merged, m3 did not merge (the merge side refused), m4 no outcome yet
  dec 2026-12-15T10:00:00Z granted granted ga-1 m1 12 3;  comp 2026-12-15T10:05:00Z ga-1 PASS lowrisk_mechanical_checks_no_llm_review m1 lowrisk
  dec 2026-12-15T11:00:00Z granted granted ga-2 m2 8 1;   comp 2026-12-15T11:04:00Z ga-2 PASS lowrisk_mechanical_checks_no_llm_review m2 lowrisk
  dec 2026-12-15T12:00:00Z granted granted ga-3 m3 20 2;  comp 2026-12-15T12:09:00Z ga-3 FAIL "full-suite regression" m3 lowrisk
  dec 2026-12-16T09:00:00Z granted granted ga-4 m4 5 4
  # 5 sampled: s1 PASS, s2 PASS, s3 FAIL (the reviewer found a defect), s4 FAIL because the MERGE failed after an all-PASS verdict (not a defect verdict), s5 no verdict yet
  dec 2026-12-15T13:00:00Z sampled sampled ga-5 s1 9 0;   comp 2026-12-15T13:20:00Z ga-5 PASS quorum_2_of_2_independent_sessions s1 normal 2
  dec 2026-12-15T14:00:00Z sampled sampled ga-6 s2 9 0;   comp 2026-12-15T14:20:00Z ga-6 PASS quorum_1_of_1_independent_sessions s2 task-rapida 1
  dec 2026-12-15T15:00:00Z sampled sampled ga-7 s3 9 0;   comp 2026-12-15T15:20:00Z ga-7 FAIL "reviewer found a real defect in the panel sort" s3 normal 2
  dec 2026-12-15T16:00:00Z sampled sampled ga-8 s4 9 0;   comp 2026-12-15T16:20:00Z ga-8 FAIL "Merge failed after all-PASS verdict. Merge result: failed_push_race" s4 normal 2
  dec 2026-12-16T10:00:00Z sampled sampled ga-9 s5 9 0
  # refused: 3 over-limit, 2 never-file, 1 not-allowed-file; one marker (r1) refused twice (ONE change), another (m5) refused and then granted (the LAST decision counts)
  dec 2026-12-15T17:00:00Z refused over-limit ga-10 r1 80;  dec 2026-12-15T17:30:00Z refused over-limit ga-10 r1 80
  dec 2026-12-15T18:00:00Z refused over-limit ga-11 r2 90;  dec 2026-12-15T18:10:00Z refused over-limit ga-12 r3 70
  dec 2026-12-15T18:20:00Z refused never-file ga-13 r4 5;   dec 2026-12-15T18:30:00Z refused never-file ga-14 r5 5
  dec 2026-12-15T18:40:00Z refused not-allowed-file ga-15 r6 5
  dec 2026-12-15T19:00:00Z refused over-limit ga-16 m5 80;  dec 2026-12-15T19:30:00Z granted granted ga-16 m5 30 2;  comp 2026-12-15T19:35:00Z ga-16 PASS lowrisk_mechanical_checks_no_llm_review m5 lowrisk
  # a DRY_RUN sweep decides and merges nothing: it must not move any number
  dec 2026-12-15T20:00:00Z granted granted ga-17 d1 5 1 1
  # out of the window (the report looks 7 days back from NOW): never counted
  dec 2026-11-20T10:00:00Z granted granted ga-18 old1 5 1;  comp 2026-11-20T10:05:00Z ga-18 PASS lowrisk_mechanical_checks_no_llm_review old1 lowrisk
  # a fast-lane completion for a marker the low-risk lane never saw, and a completion BEFORE the final decision (an earlier round of the same marker)
  comp 2026-12-15T09:00:00Z ga-19 PASS fast_lane_mechanical_checks_no_llm_review z1 fast
  comp 2026-12-15T08:00:00Z ga-16 FAIL "an earlier round of m5 that did not merge" m5 normal 2
} > "$LOG"

# rc 127 when the script is not there: python3 itself exits 2 for a file it cannot open, which is the very code the "could not read the log" cases expect
run() { [ -r "$REPORT" ] || return 127; python3 -I "$REPORT" --log "$1" --now "$NOW" "${@:2}"; }
J="$(run "$LOG" --days 7 --json 2>/dev/null)"; RC=$?
[ "$RC" = "0" ] && ok "a readable log: exit 0" || bad "exit $RC on a readable log"
j() { printf '%s' "$J" | jq -r "$1" 2>/dev/null; }
chk() { local label="$1" want="$2" got; got="$(j "$3")"; if [ "$got" = "$want" ]; then ok "$label"; else bad "$label: want '$want', got '$got'"; fi; }
# a decimal is compared as a number (jq may print 1.0 or 1), with a tolerance of a tenth: the report rounds to one decimal
chkn() { local label="$1" want="$2" expr="$3"; if printf '%s' "$J" | jq -e "($expr) != null and ((($expr) - $want) | fabs) < 0.06" >/dev/null 2>&1; then ok "$label"; else bad "$label: want ~$want, got '$(j "$expr")'"; fi; }

echo "── the counts (the LAST decision per marker; DRY_RUN and out-of-window left out) ──"
chk "changes evaluated: 5 granted (m5 was refused, then granted) + 5 sampled + 6 refused (r1 twice = one change)" 16 '.evaluated'
chk "eligible = granted + sampled"                                          10 '.eligible'
chk "granted (merged WITHOUT a reviewer, or tried to)"                       5 '.granted'
chk "  …merged (the run ended PASS)"                                         3 '.granted_merged'
chk "  …not merged (the merge side refused: it ended FAIL)"                  1 '.granted_failed'
chk "  …no outcome yet"                                                      1 '.granted_pending'
chk "sampled (reviewed as today)"                                            5 '.sampled'
chk "  …PASS"                                                                2 '.sample_pass'
chk "  …FAIL by the reviewer (a defect the lane would have let through)"    1 '.sample_fail'
chk "  …FAIL at the merge after an all-PASS verdict (not a verdict on the code)" 1 '.sample_merge_failed'
chk "  …no verdict yet"                                                      1 '.sample_pending'
chk "refused (not eligible)"                                                 6 '.refused'
chk "refusals by code: over-limit (r1, r2, r3)"                              3 '.refused_by_code["over-limit"]'
chk "refusals by code: never-file (r4, r5)"                                  2 '.refused_by_code["never-file"]'
chk "refusals by code: not-allowed-file (r6)"                                1 '.refused_by_code["not-allowed-file"]'
chkn "the sample's share of the eligible: 5 of 10"                          50 '.sample_share_pct'
echo "── the number that says whether defects escape ──"
chkn "FAIL share of the sample = reviewer FAILs / (PASS + reviewer FAIL) = 1 of 3" 33.3 '.sample_fail_pct'
chk "…the merge failure is NOT in it (the denominator is verdicts on the code)" 3 '.sample_verdicts'
chkn "estimated escapes = that share x the changes that LANDED without a reviewer (1/3 of 3 merged, an estimate: the one that did not merge landed nothing)" 1.0 '.estimated_escapes'
chk "dry-run events seen and left out"                                       1 '.dry_run_left_out'
chk "unreadable lines"                                                       0 '.unreadable_lines'

echo "── the text ──"
TXT="$(run "$LOG" --days 7 2>/dev/null)"
case "$TXT" in *"% de FAIL na amostra"*"33.3"*) ok "the text says the % de FAIL na amostra (33.3)" ;; *) bad "the text lacks the % de FAIL na amostra: $TXT" ;; esac
case "$TXT" in *"1 de 3"*) ok "  …with its denominator (1 de 3)" ;; *) bad "  …no denominator: $TXT" ;; esac
case "$TXT" in *"estimativa"*) ok "  …and says the escapes figure is an ESTIMATE" ;; *) bad "  …the estimate is not labelled: $TXT" ;; esac
case "$TXT" in *over-limit*) ok "  …and the refusals by code" ;; *) bad "  …no refusal by code: $TXT" ;; esac

echo "── a small or empty sample is not a number ──"
E1="$T/e1.jsonl"; { dec 2026-12-15T10:00:00Z granted granted ga-1 m1 12 3; comp 2026-12-15T10:05:00Z ga-1 PASS lowrisk_mechanical_checks_no_llm_review m1 lowrisk; } > "$E1"
J1="$(run "$E1" --days 7 --json 2>/dev/null)"
[ "$(printf '%s' "$J1" | jq -r '.sample_fail_pct' 2>/dev/null)" = "null" ] && ok "no sampled change: the FAIL share is null (unknown), never 0%" || bad "no sample but a number: $J1"
[ "$(printf '%s' "$J1" | jq -r '.estimated_escapes' 2>/dev/null)" = "null" ] && ok "  …and so is the estimate of escapes" || bad "  …estimate without a sample: $J1"
case "$(run "$E1" --days 7 2>/dev/null)" in *"sem amostra"*|*"sem veredito"*) ok "  …and the text says there is no sample to judge by" ;; *) bad "  …the text must say there is no sample" ;; esac

echo "── the log can be wrong ──"
run "$T/does-not-exist.jsonl" --days 7 >/dev/null 2>&1; [ "$?" = "2" ] && ok "log absent: exit 2 (could not read), never a quiet zero" || bad "absent log did not exit 2"
mkdir -p "$T/adir.jsonl"; run "$T/adir.jsonl" --days 7 >/dev/null 2>&1; [ "$?" = "2" ] && ok "log is a directory: exit 2" || bad "directory log did not exit 2"
: > "$T/empty.jsonl"; JE="$(run "$T/empty.jsonl" --days 7 --json 2>/dev/null)"; RE=$?
{ [ "$RE" = "0" ] && [ "$(printf '%s' "$JE" | jq -r '.evaluated' 2>/dev/null)" = "0" ]; } && ok "an empty log is a valid, quiet report: exit 0, evaluated 0" || bad "empty log: rc=$RE json=$JE"
BADL="$T/bad.jsonl"; { cat "$E1"; printf '{"ts":"2026-12-15T10:00:00Z","event":"gate_lowrisk","decision":"gran\n'; printf 'not json at all\n'; } > "$BADL"
JB="$(run "$BADL" --days 7 --json 2>/dev/null)"
[ "$(printf '%s' "$JB" | jq -r '.unreadable_lines' 2>/dev/null)" = "1" ] && ok "a line that claims to be ours and cannot be read is counted (1), and a line that is not ours is not" || bad "unreadable count: $JB"
[ "$(printf '%s' "$JB" | jq -r '.granted' 2>/dev/null)" = "1" ] && ok "  …and the readable lines are still counted" || bad "  …readable lines lost: $JB"
case "$(run "$BADL" --days 7 2>/dev/null)" in *"ATENÇÃO"*|*"ilegível"*) ok "  …and the text WARNS that the report may be under-counting" ;; *) bad "  …the damage is not shown in the text" ;; esac
printf '%s\n' '{"ts":"2026-12-15T10:00:00Z","event":"gate_lowrisk","decision":"banana","code":"x","bead":"b","marker":"mx","dry_run":"0"}' > "$T/odd.jsonl"
JO="$(run "$T/odd.jsonl" --days 7 --json 2>/dev/null)"
[ "$(printf '%s' "$JO" | jq -r '[.eligible,.refused,.other_decisions]|map(tostring)|join("|")' 2>/dev/null)" = "0|0|1" ] && ok "a decision word nobody knows is counted apart (other), not as refused and not as eligible" || bad "unknown decision: $JO"
run "$LOG" --days abc >/dev/null 2>&1; [ "$?" = "2" ] && ok "--days that is not a number: exit 2 (a bad window must not read as a quiet one)" || bad "bad --days did not exit 2"
run "$LOG" --days 0 >/dev/null 2>&1; [ "$?" = "2" ] && ok "--days 0: exit 2" || bad "--days 0 did not exit 2"

echo
echo "gate-lane-lowrisk-report.selftest: $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
