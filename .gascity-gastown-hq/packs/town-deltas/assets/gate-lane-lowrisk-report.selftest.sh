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
  dec 2026-12-15T15:00:00Z sampled sampled ga-7 s3 9 0;   comp 2026-12-15T15:20:00Z ga-7 FAIL "Reviewer 1 FAIL: VERDICT: FAIL - the panel sort drops a row" s3 normal 2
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

# ── the third state (gate attempt 1, root-class:error-vs-empty): a run that ended FAIL is NOT always "the reviewer rejected the code" ──
# The dispatcher writes a FAIL for ~15 different reasons, and the event carries only the first line of them. Only a line that opens with "Reviewer N FAIL:" (the city's own mark of a
# JUDGED rejection, the one gate-root-class.py audits) is a reviewer's verdict on the code. A timeout, a reviewer that never judged, and every refusal on the MERGE side say nothing about
# whether the reviewer would have caught what the lane let through, so they stay out of the denominator, in a bucket of their own whose size is printed. The texts below are the
# dispatcher's own first lines (quality-gate-dispatcher.sh FAIL_REASONS, gate-rea-check.lib.sh), cut at 200 characters as the event cuts them.
echo "── a FAIL that is not the reviewer's verdict stays out of the denominator (one case per text the dispatcher writes) ──"
MAINJ="$J"
NVLOG="$T/noverdict.jsonl"; : > "$NVLOG"
nv_n=10
nv() { # <result> <reason> — one SAMPLED marker whose run ended with this result and reason (no double quote and no backslash: it goes into JSON as it is)
  dec "2026-12-15T10:${nv_n}:00Z" sampled sampled "ga-n${nv_n}" "n${nv_n}" 9 0 >> "$NVLOG"
  comp "2026-12-15T10:${nv_n}:30Z" "ga-n${nv_n}" "$1" "$(printf '%s' "$2" | cut -c1-200)" "n${nv_n}" normal 2 >> "$NVLOG"
  nv_n=$((nv_n + 1))
}
nv PASS "quorum_2_of_2_independent_sessions"
nv FAIL "Reviewer 1 FAIL: VERDICT: FAIL"
nv FAIL "Reviewer 2 FAIL: Blocking issue 1: the sort drops a row root-class:error-vs-empty"
nv FAIL "Merge failed after all-PASS verdict. Merge result: failed_push_race. Check git state of rig whatsapp_automation."
while IFS= read -r nv_reason; do
  [ -n "$nv_reason" ] && nv FAIL "$nv_reason"
done <<'NVTEXTS'
TIMEOUT: reviewers did not submit verdicts within 30 minutes.
Reviewer 1 verdict:pending: verdict bead closed without explicit PASS (no verdict:PASS label and no explicit PASS comment). No reviewer judgment was recorded — the reviewer died or drained before delivering a verdict, so this is an infrastructure failure, not a code rejection: re-submit the SAME commit with gate-done, no code change needed (ga-w7pm55).
Reviewer 1 no-verdict-label: verdict bead closed without explicit PASS (no verdict:PASS label and no explicit PASS comment); its comments could not be read this sweep, so a reviewer FAIL cannot be ruled out (ga-w7pm55 fail-safe).
Branch fix/ga-x-y's own commits (2 unique vs main) do not reference source bead ga-x anywhere (ga-y9a1d: branch-content-coherence). This is the exact signature of a branch ref silently reused by unrelated work.
Branch fix/ga-x-y's own commits do not reference source bead ga-x, caught at the actual FF-push point (ga-pfgnv: do_merge_ff's direct-FF/post-rebase-fallthrough path).
The push of fix/ga-x-y to main was REFUSED BY A HOOK on two consecutive attempts, with the same words, after an all-PASS verdict (merge result: failed_push_hook_rejected, ga-x4rbnt) — so it is not a lost race.
Source bead ga-x now carries a park-worthy label (gate:needs-human) applied after this gate-run began — re-checked live immediately before merge (ga-lxz5w). Not merging fix/ga-x-y; clear the hold, then re-submit.
Live re-check immediately before push blocked fix/ga-x-y for source bead ga-x (ga-360a7l).
Another branch (fix/other, gate-status:queued) is concurrently active in the gate for the same source bead ga-x (ga-lxz5w: 2 branches, same bead). Not merging fix/ga-x-y.
Post-merge integrity check failed: merge silently dropped branch changes.
Commit 3d3cd74f9dee68ca03afda5171f98a9ffee27a2f already carries a recorded FAIL verdict from an earlier, independent gate-run (fail-closed by SHA, ga-nooaw).
ga-3wgx8: full test suite is RED on this branch (exit 1) but GREEN on main — this branch introduces a regression outside its own diff. Suite output (tail):
REA check (ga-jdzri9): branch fix/x changes 2 file(s) on the REA path list (first: a.py) but the source bead ga-x has no comment with a line starting with REA: .
NVTEXTS
nv FAIL ""                                      # a FAIL with an EMPTY reason: nothing says a reviewer judged it
# a FAIL whose event has NO reason key at all (an older or damaged line): the same third state as an empty one
dec "2026-12-15T10:${nv_n}:00Z" sampled sampled "ga-n${nv_n}" "n${nv_n}" 9 0 >> "$NVLOG"
printf '{"ts":"2026-12-15T10:%s:30Z","event":"dispatcher_complete","branch":"b","bead":"ga-n%s","rig":"whatsapp_automation","tier":"T","result":"FAIL","marker":"n%s","lane":"normal","reviewers":2,"dry_run":"0"}\n' "$nv_n" "$nv_n" "$nv_n" >> "$NVLOG"
nv_n=$((nv_n + 1))
dec "2026-12-15T10:${nv_n}:00Z" sampled sampled "ga-n${nv_n}" "n${nv_n}" 9 0 >> "$NVLOG"; nv_n=$((nv_n + 1))   # sampled, no outcome yet
NVJ="$(run "$NVLOG" --days 7 --json 2>/dev/null)"; J="$NVJ"
chk "sampled markers in the fixture: 1 PASS + 2 reviewer FAIL + 1 merge failure + 13 other texts + 1 empty reason + 1 reason absent + 1 pending" 20 '.sampled'
chk "  …PASS"                                                                  1 '.sample_pass'
chk "  …FAIL by a reviewer: only the two that open with Reviewer N FAIL:"      2 '.sample_fail'
chk "  …the merge failed after an all-PASS verdict keeps its own bucket"       1 '.sample_merge_failed'
chk "  …every other FAIL (timeout, no judgment, coherence, hook, late bead, sibling, integrity, prior SHA, suite, REA, empty, absent) is its own bucket" 15 '.sample_no_verdict'
chk "  …no outcome yet"                                                        1 '.sample_pending'
chk "the denominator is PASS + reviewer FAIL only (the 15 are not verdicts on the code)" 3 '.sample_verdicts'
chkn "the FAIL share = 2 of 3, not 17 of 18" 66.7 '.sample_fail_pct'
NVTXT="$(run "$NVLOG" --days 7 2>/dev/null)"
case "$NVTXT" in *"sem veredito do revisor 15"*) ok "the text says how many FAILs had no reviewer verdict (15)" ;; *) bad "the text does not count the FAILs without a reviewer verdict: $NVTXT" ;; esac
case "$NVTXT" in *"fora do denominador"*) ok "  …and says they are outside the denominator" ;; *) bad "  …the text does not say they are outside the denominator: $NVTXT" ;; esac
case "$NVTXT" in *"2 de 3"*) ok "  …and the share names its denominator (2 de 3)" ;; *) bad "  …denominator missing: $NVTXT" ;; esac

# the exact scenario the gate reviewer reproduced: a timeout, a refusal at the push by the coherence check, one PASS — the true reviewer rate is 0 of 1, with two unknowns
RVLOG="$T/reviewer-repro.jsonl"
{
  dec 2026-12-15T10:00:00Z sampled sampled ga-r1 r1 9 0;  comp 2026-12-15T10:20:00Z ga-r1 FAIL "TIMEOUT: reviewers did not submit verdicts within 30 minutes." r1 normal 2
  dec 2026-12-15T11:00:00Z sampled sampled ga-r2 r2 9 0;  comp 2026-12-15T11:20:00Z ga-r2 FAIL "Branch fix/x's own commits (1 unique vs main) do not reference source bead ga-r2 anywhere (ga-y9a1d: branch-content-coherence)." r2 normal 2
  dec 2026-12-15T12:00:00Z sampled sampled ga-r3 r3 9 0;  comp 2026-12-15T12:20:00Z ga-r3 PASS quorum_2_of_2_independent_sessions r3 normal 2
  dec 2026-12-15T13:00:00Z granted granted ga-r4 r4 9 1; comp 2026-12-15T13:05:00Z ga-r4 PASS lowrisk_mechanical_checks_no_llm_review r4 lowrisk
} > "$RVLOG"
J="$(run "$RVLOG" --days 7 --json 2>/dev/null)"
chk "reviewer's repro: a timeout and a coherence refusal are NOT reviewer FAILs"  0 '.sample_fail'
chk "  …they are two samples with no verdict"                                     2 '.sample_no_verdict'
chkn "  …the FAIL share is 0 of 1 (it was 66.7% = 2 of 3)"                         0 '.sample_fail_pct'
chkn "  …and the estimate of escapes is 0 (it was ~0.7)"                           0 '.estimated_escapes'
case "$(run "$RVLOG" --days 7 2>/dev/null)" in *"0 de 1"*) ok "  …and the text says 0 de 1" ;; *) bad "  …the text does not say 0 de 1: $(run "$RVLOG" --days 7 2>/dev/null)" ;; esac

# the order of the two tests matters: a reviewer's verdict that merely QUOTES the merge words is still the reviewer's (it opens as a judged FAIL), and a merge failure is not made a
# reviewer's by what follows its first words
QLOG="$T/quote.jsonl"
{
  dec 2026-12-15T10:00:00Z sampled sampled ga-q1 q1 9 0;  comp 2026-12-15T10:20:00Z ga-q1 FAIL "Reviewer 1 FAIL: the merge note says Merge failed after all-PASS verdict, but the sort is wrong" q1 normal 2
  dec 2026-12-15T11:00:00Z sampled sampled ga-q2 q2 9 0;  comp 2026-12-15T11:20:00Z ga-q2 FAIL "Merge failed after all-PASS verdict. Merge result: failed_push_race. Reviewer 1 FAIL: is quoted later in the line" q2 normal 2
} > "$QLOG"
J="$(run "$QLOG" --days 7 --json 2>/dev/null)"
chk "a reviewer verdict that quotes the merge words is the reviewer's (1)"      1 '.sample_fail'
chk "  …and a merge failure whose line mentions a reviewer later is still the merge's (1)" 1 '.sample_merge_failed'
chk "  …nothing is left over"                                                     0 '.sample_no_verdict'

# a sample in which EVERY outcome is a FAIL without a verdict has no verdict at all: unknown, never 0%
NVO="$T/only-noverdict.jsonl"
{
  dec 2026-12-15T10:00:00Z sampled sampled ga-o1 o1 9 0;  comp 2026-12-15T10:20:00Z ga-o1 FAIL "TIMEOUT: reviewers did not submit verdicts within 30 minutes." o1 normal 2
  dec 2026-12-15T11:00:00Z sampled sampled ga-o2 o2 9 0;  comp 2026-12-15T11:20:00Z ga-o2 FAIL "Post-merge integrity check failed: merge silently dropped branch changes." o2 normal 2
  dec 2026-12-15T12:00:00Z granted granted ga-o3 o3 9 1; comp 2026-12-15T12:05:00Z ga-o3 PASS lowrisk_mechanical_checks_no_llm_review o3 lowrisk
} > "$NVO"
J="$(run "$NVO" --days 7 --json 2>/dev/null)"
[ "$(j '.sample_fail_pct')" = "null" ] && ok "only FAILs without a verdict: the FAIL share is null (unknown), never 0%" || bad "no verdict at all but a number: $J"
[ "$(j '.estimated_escapes')" = "null" ] && ok "  …and so is the estimate of escapes" || bad "  …estimate without a verdict: $J"
chk "  …and the two are counted as FAILs without a reviewer verdict" 2 '.sample_no_verdict'
case "$(run "$NVO" --days 7 2>/dev/null)" in *"NÃO é 0%"*) ok "  …and the text says it is NOT 0%" ;; *) bad "  …the text must say it is not 0%" ;; esac
# the sample rate is the one the EVENTS recorded (GATE_LOWRISK_SAMPLE_EVERY can change), and it is 1 in N BEADS: the draw is on the bead id, so every round of a drawn bead is reviewed
decE() { printf '{"ts":"%s","event":"gate_lowrisk","decision":"%s","code":"x","bead":"%s","rig":"whatsapp_automation","marker":"%s","lines":5,"draw":%s,"every":%s,"dry_run":"0"}\n' "$1" "$2" "$3" "$4" "$5" "$6"; }
J="$MAINJ"
chk "the default fixture was drawn 1 in 5: the rate the events carry"        '[5]' '.sample_every | tostring | gsub(" ";"")'
case "$(run "$LOG" --days 7 2>/dev/null)" in *"1 em 5 beads"*"id da bead"*) ok "  …the text says 1 em 5 BEADS and that the draw is on the bead id" ;; *) bad "  …the text must say '1 em 5 beads' and that the draw is on the bead id: $(run "$LOG" --days 7 2>/dev/null)" ;; esac
EV2="$T/every2.jsonl"; { decE 2026-12-15T10:00:00Z sampled ga-e1 e1 0 2; decE 2026-12-15T11:00:00Z granted ga-e2 e2 1 2; } > "$EV2"
case "$(run "$EV2" --days 7 2>/dev/null)" in *"1 em 2 beads"*) ok "SAMPLE_EVERY=2: the text says 1 em 2 beads (it is not the literal 5)" ;; *) bad "rate 2 not in the text: $(run "$EV2" --days 7 2>/dev/null)" ;; esac
case "$(run "$EV2" --days 7 2>/dev/null)" in *"1 em 5"*) bad "the text still says 1 em 5 for a log drawn 1 in 2" ;; *) ok "  …and nowhere says 1 em 5" ;; esac
EVM="$T/everymixed.jsonl"; { decE 2026-12-14T10:00:00Z sampled ga-m1 m1 0 5; decE 2026-12-15T11:00:00Z sampled ga-m2 m2 0 2; } > "$EVM"
case "$(run "$EVM" --days 7 2>/dev/null)" in *"variou"*"1 em 2"*"1 em 5"*) ok "the rate changed inside the window: the text says so, with both rates" ;; *) bad "mixed rates not shown: $(run "$EVM" --days 7 2>/dev/null)" ;; esac
EVN="$T/everynone.jsonl"; printf '{"ts":"2026-12-15T10:00:00Z","event":"gate_lowrisk","decision":"sampled","code":"sampled","bead":"ga-n1","marker":"n1","dry_run":"0"}\n' > "$EVN"
case "$(run "$EVN" --days 7 2>/dev/null)" in *"não registrada"*) ok "no rate on the events: the text says it was not recorded (it does not invent a 5)" ;; *) bad "absent rate: $(run "$EVN" --days 7 2>/dev/null)" ;; esac
# the granted side has no reviewer: whatever its FAIL says, it is the merge side refusing (unchanged)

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

# ── mutants of the report that no case killed (ga-9tpaw1i, lastro hq-mutants): one block per line of the report that a swap used to leave green ──
# Declared equivalent (the key of a marker-less decision is never read; see the reason):
# EQUIVALENT 147f0f7d4c: `n = 0` -> `n = 1` in tally: n only builds the fallback dict key "?N" of a decision that has neither marker nor branch, and every such decision still gets a key of its own; the start shifts which literal marker name "?N" could collide with it, and no producer writes a marker that starts with "?"
echo "── the window edge is inclusive, and a line cut inside its ts is a lost record (never a quiet one) ──"
# a decision written EXACTLY at the start of the window (NOW - 7 days = 2026-12-09T12:00:00Z) is inside it; one second earlier is not
WE="$T/edge.jsonl"
{
  dec 2026-12-09T11:59:59Z granted granted ga-w0 w0 5 1
  dec 2026-12-09T12:00:00Z granted granted ga-w1 w1 5 1
  dec 2026-12-09T12:00:01Z granted granted ga-w2 w2 5 1
} > "$WE"
J="$(run "$WE" --days 7 --json 2>/dev/null)"
chk "a decision one second before the window is out, the one AT its start and the one after are in (2)" 2 '.evaluated'
# a line cut inside its ts, and a line that names one of our events without opening as one, both sit in the window by position: lost records, counted. A line that is not ours is not.
UNR="$T/unreadable.jsonl"
{
  dec 2026-12-15T10:00:00Z granted granted ga-1 u1 12 3
  printf '{"ts":"2026-12-15T10:0\n'
  printf 'junk before {"event":"dispatcher_complete","result":"PASS"}\n'
  printf 'not json at all\n'
} > "$UNR"
J="$(run "$UNR" --days 7 --json 2>/dev/null)"
chk "a line cut inside its ts and a line that names our event: both counted as unreadable (2)" 2 '.unreadable_lines'
chk "  …and a line that is not ours is only undatable (1), never damage"                    1 '.undatable_lines'
chk "  …and the readable decision is still counted"                                         1 '.granted'
echo "── the estimate of escapes is printed with one decimal ──"
# 2 of 3 verdicts are the reviewer's FAIL (66.7%) and 2 changes landed without a reviewer: 0.667 x 2 = 1.334, so 1.3 (rounded to ONE decimal; to none it would read 1.0)
RND="$T/round.jsonl"
{
  dec 2026-12-15T10:00:00Z sampled sampled ga-p1 p1 9 0;  comp 2026-12-15T10:20:00Z ga-p1 PASS quorum_2_of_2_independent_sessions p1 normal 2
  dec 2026-12-15T11:00:00Z sampled sampled ga-p2 p2 9 0;  comp 2026-12-15T11:20:00Z ga-p2 FAIL "Reviewer 1 FAIL: the first defect" p2 normal 2
  dec 2026-12-15T12:00:00Z sampled sampled ga-p3 p3 9 0;  comp 2026-12-15T12:20:00Z ga-p3 FAIL "Reviewer 2 FAIL: the second defect" p3 normal 2
  dec 2026-12-15T13:00:00Z granted granted ga-p4 p4 9 1;  comp 2026-12-15T13:05:00Z ga-p4 PASS lowrisk_mechanical_checks_no_llm_review p4 lowrisk
  dec 2026-12-15T14:00:00Z granted granted ga-p5 p5 9 1;  comp 2026-12-15T14:05:00Z ga-p5 PASS lowrisk_mechanical_checks_no_llm_review p5 lowrisk
} > "$RND"
J="$(run "$RND" --days 7 --json 2>/dev/null)"
chk "the estimate of escapes is 66.7% x 2 = 1.3 (one decimal, not 1.0)" 1.3 '.estimated_escapes'
case "$(run "$RND" --days 7 2>/dev/null)" in *"~1.3 "*) ok "  …and the text prints the same ~1.3" ;; *) bad "  …the text does not print ~1.3: $(run "$RND" --days 7 2>/dev/null)" ;; esac
echo "── a small sample says so, and stops saying so at 20 verdicts ──"
# n sampled changes that all PASSED: n verdicts, FAIL share 0 (a number, not unknown)
bigsample() { # <file> <n>
  local f="$1" n="$2" i mm
  : > "$f"
  for i in $(seq 1 "$n"); do
    mm="$(printf '%02d' "$i")"
    dec "2026-12-15T10:${mm}:00Z" sampled sampled "ga-s${i}" "s${i}" 9 0 >> "$f"
    comp "2026-12-15T10:${mm}:30Z" "ga-s${i}" PASS quorum_2_of_2_independent_sessions "s${i}" normal 2 >> "$f"
  done
}
case "$(run "$LOG" --days 7 2>/dev/null)" in *"amostra pequena, leia com cautela"*) ok "3 verdicts: the text says the sample is small" ;; *) bad "3 verdicts but the text does not say the sample is small" ;; esac
BS19="$T/sample19.jsonl"; bigsample "$BS19" 19
case "$(run "$BS19" --days 7 2>/dev/null)" in *"0 de 19"*"amostra pequena"*) ok "19 verdicts (one short of 20): still a small sample" ;; *) bad "19 verdicts must still read as a small sample: $(run "$BS19" --days 7 2>/dev/null)" ;; esac
BS20="$T/sample20.jsonl"; bigsample "$BS20" 20
T20="$(run "$BS20" --days 7 2>/dev/null)"
case "$T20" in *"0 de 20"*) ok "20 verdicts: the share names its denominator (0 de 20)" ;; *) bad "20 verdicts but no '0 de 20': $T20" ;; esac
case "$T20" in *"amostra pequena"*) bad "20 verdicts must not read as a small sample: $T20" ;; *) ok "  …and 20 verdicts is no longer called a small sample" ;; esac
echo "── the window has a ceiling of 3650 days and a floor of 1 ──"
run "$LOG" --days 3650 >/dev/null 2>&1; [ "$?" = "0" ] && ok "--days 3650 (the ceiling itself): exit 0" || bad "--days 3650 must be accepted"
run "$LOG" --days 3651 >/dev/null 2>&1; [ "$?" = "2" ] && ok "--days 3651 (one over the ceiling): exit 2" || bad "--days 3651 must be refused with exit 2"
run "$LOG" --days 1 >/dev/null 2>&1; [ "$?" = "0" ] && ok "--days 1 (the floor itself): exit 0" || bad "--days 1 must be accepted"
echo "── --json is stable text: keys sorted, accents written as they are ──"
J="$MAINJ"
[ "$(printf '%s' "$J" | jq -r '(keys_unsorted == keys) and (.refused_by_code | keys_unsorted == keys)' 2>/dev/null)" = "true" ] && ok "--json: the keys come out sorted (the top level and refused_by_code), so two runs on the same log are the same text" || bad "--json keys are not sorted: $J"
UNI="$T/unicode.jsonl"; dec 2026-12-15T10:00:00Z refused "recusa-ação" ga-u1 u1 80 > "$UNI"
RAWU="$(run "$UNI" --days 7 --json 2>/dev/null)"
case "$RAWU" in *'"recusa-ação"'*) ok "--json writes an accented code as it is (ensure_ascii off), not as a \\u escape" ;; *) bad "--json escaped the accent: $RAWU" ;; esac
echo "── the log the report reads when --log is not given: GC_CITY_PATH, then GC_CITY ──"
mkcity() { mkdir -p "$1/.gc" && cat > "$1/.gc/quality-gate.jsonl"; }
dec 2026-12-15T10:00:00Z granted granted ga-c1 c1 5 1 | mkcity "$T/cityA"
{ dec 2026-12-15T10:00:00Z granted granted ga-c2 c2 5 1; dec 2026-12-15T11:00:00Z granted granted ga-c3 c3 5 1; } | mkcity "$T/cityB"
envrun() { env -u GC_CITY_PATH -u GC_CITY "$@" python3 -I "$REPORT" --now "$NOW" --days 7 --json 2>/dev/null | jq -r '.evaluated' 2>/dev/null; }
[ "$(envrun GC_CITY_PATH="$T/cityA")" = "1" ] && ok "only GC_CITY_PATH set: the report reads that city's log (1)" || bad "GC_CITY_PATH alone not read"
[ "$(envrun GC_CITY_PATH="$T/cityA" GC_CITY="$T/cityB")" = "1" ] && ok "  …both set: GC_CITY_PATH wins (1, not cityB's 2)" || bad "GC_CITY_PATH must win over GC_CITY"
[ "$(envrun GC_CITY="$T/cityB")" = "2" ] && ok "  …only GC_CITY set: that city's log (2)" || bad "GC_CITY alone not read"

# ── mutants of the report that no case killed (ga-2me3qfh, lastro hq-mutants): one block per line of the report that a swap left green ──
echo "── a line without a ts is placed by the line BEFORE it: before the window it is out, at the window's start it is in, before any dated line it cannot be placed ──"
# after a dated line that is OLD, a line with no ts of its own sits in the stretch before the window: out, and not damage (the position is the old line's own ts, not its text)
OLDT="$T/oldtail.jsonl"
{
  dec 2026-11-20T10:00:00Z granted granted ga-ot1 ot1 5 1
  printf 'not json at all\n'
  printf '{"ts":"2026-11-20T10:0\n'
  printf 'junk before {"event":"dispatcher_complete","result":"PASS"}\n'
  dec 2026-12-15T10:00:00Z granted granted ga-ot2 ot2 5 1
} > "$OLDT"
J="$(run "$OLDT" --days 7 --json 2>/dev/null)"
chk "lines with no ts after an OLD dated line are out of the window: none is unreadable"   0 '.unreadable_lines'
chk "  …and none is undatable either"                                                       0 '.undatable_lines'
chk "  …and the one decision in the window is still counted"                                1 '.evaluated'
# a line with no ts BEFORE any dated line cannot be placed at all: counted as undatable (information), never dropped and never damage (these two do not name an event of ours)
HEADL="$T/headless.jsonl"
{
  printf 'not json at all\n'
  printf '{"ts":"2026-12-15T10:0\n'
  dec 2026-12-15T10:00:00Z granted granted ga-hl1 hl1 5 1
} > "$HEADL"
J="$(run "$HEADL" --days 7 --json 2>/dev/null)"
chk "two lines before any dated line: both counted as undatable (2), one each"              2 '.undatable_lines'
chk "  …and neither is damage (they cannot be placed in the window)"                        0 '.unreadable_lines'
# a line with no ts after a dated line EXACTLY at the window start is inside the window (the edge is inclusive, as it is for a dated line)
EDGEU="$T/edge-undated.jsonl"
{
  dec 2026-12-09T12:00:00Z granted granted ga-eu1 eu1 5 1
  printf 'junk before {"event":"dispatcher_complete","result":"PASS"}\n'
  printf 'not json at all\n'
} > "$EDGEU"
J="$(run "$EDGEU" --days 7 --json 2>/dev/null)"
chk "after a line AT the window start: the line that names our event is a lost record (1)"  1 '.unreadable_lines'
chk "  …and the line that is not ours is undatable (1)"                                     1 '.undatable_lines'

echo "── a decision with no marker has a key of its own; with only a branch, the branch is its key ──"
# neither a marker nor a branch: each decision is its own change ("?1", "?2"), never one change that swallows the others
NOM="$T/nomarker.jsonl"
{
  printf '{"ts":"2026-12-15T10:00:00Z","event":"gate_lowrisk","decision":"granted","code":"granted","bead":"ga-k1","every":5,"dry_run":"0"}\n'
  printf '{"ts":"2026-12-15T11:00:00Z","event":"gate_lowrisk","decision":"granted","code":"granted","bead":"ga-k2","every":5,"dry_run":"0"}\n'
} > "$NOM"
J="$(run "$NOM" --days 7 --json 2>/dev/null)"
chk "two decisions with no marker and no branch are TWO changes"                            2 '.evaluated'
chk "  …both granted"                                                                       2 '.granted'
# no marker but the same branch: the branch is the key, so it is ONE change and the LAST decision counts (refused, then granted = granted)
NOMB="$T/nomarker-branch.jsonl"
{
  printf '{"ts":"2026-12-15T10:00:00Z","event":"gate_lowrisk","decision":"refused","code":"over-limit","bead":"ga-k3","branch":"fix/k3","dry_run":"0"}\n'
  printf '{"ts":"2026-12-15T11:00:00Z","event":"gate_lowrisk","decision":"granted","code":"granted","bead":"ga-k3","branch":"fix/k3","every":5,"dry_run":"0"}\n'
} > "$NOMB"
J="$(run "$NOMB" --days 7 --json 2>/dev/null)"
chk "two decisions with no marker and the same branch are ONE change"                       1 '.evaluated'
chk "  …the last one counts: granted"                                                       1 '.granted'
chk "  …and the earlier refusal is not counted"                                             0 '.refused'

echo "── an outcome written in the SAME second as the decision is the decision's own ──"
SAMES="$T/samesecond.jsonl"
{
  dec 2026-12-15T10:00:00Z granted granted ga-t1 t1 5 1
  comp 2026-12-15T10:00:00Z ga-t1 PASS lowrisk_mechanical_checks_no_llm_review t1 lowrisk
} > "$SAMES"
J="$(run "$SAMES" --days 7 --json 2>/dev/null)"
chk "decision and PASS in the same second: merged (1)"                                      1 '.granted_merged'
chk "  …and not left without an outcome"                                                    0 '.granted_pending'

echo "── the sample rate is a whole number above zero: 1 is a rate, 0 is not ──"
EV1="$T/every1.jsonl"; decE 2026-12-15T10:00:00Z sampled ga-f1 f1 0 1 > "$EV1"
J="$(run "$EV1" --days 7 --json 2>/dev/null)"
chk "a draw of 1 in 1 is recorded as the rate"                                              '[1]' '.sample_every | tostring | gsub(" ";"")'
case "$(run "$EV1" --days 7 2>/dev/null)" in *"1 em 1 beads"*) ok "  …and the text says 1 em 1 beads" ;; *) bad "  …rate 1 not in the text: $(run "$EV1" --days 7 2>/dev/null)" ;; esac
EV0="$T/every0.jsonl"; decE 2026-12-15T10:00:00Z sampled ga-f2 f2 0 0 > "$EV0"
J="$(run "$EV0" --days 7 --json 2>/dev/null)"
chk "a rate of 0 is not a rate: nothing is recorded"                                        '[]' '.sample_every | tostring | gsub(" ";"")'
case "$(run "$EV0" --days 7 2>/dev/null)" in *"não registrada"*) ok "  …and the text says the rate was not recorded" ;; *) bad "  …rate 0 read as a rate: $(run "$EV0" --days 7 2>/dev/null)" ;; esac
# ONE rate in the window reads as a plain rate: the "it varied" wording is for two or more
case "$(run "$LOG" --days 7 2>/dev/null)" in *variou*) bad "one rate in the window must not read as 'variou': $(run "$LOG" --days 7 2>/dev/null)" ;; *) ok "one rate in the window: the text does not say the rate varied" ;; esac

echo "── the sample's share of the eligible is in the text when there are eligible changes, and only then ──"
case "$(run "$LOG" --days 7 2>/dev/null)" in *"a amostra é 50.0% dos elegíveis"*) ok "5 of 10 eligible are in the sample: the text says 50.0%" ;; *) bad "the share of the sample is missing from the text: $(run "$LOG" --days 7 2>/dev/null)" ;; esac
REFO="$T/refused-only.jsonl"; dec 2026-12-15T10:00:00Z refused over-limit ga-z1 z1 80 > "$REFO"
case "$(run "$REFO" --days 7 2>/dev/null)" in *"a amostra é"*) bad "no eligible change: the text must not give a share of the sample: $(run "$REFO" --days 7 2>/dev/null)" ;; *) ok "no eligible change: the text gives no share of the sample (it would be a share of nothing)" ;; esac

echo "── the command line: --help says what the report is, and a --now that is not a date is exit 2 ──"
# argparse wraps the description at $COLUMNS and textwrap also breaks a line after a hyphen: with COLUMNS exported between 64 and 67 the first line ends in "low-" and the fold below
# reads "low- risk" (ga-mq4fd21; gate-lane-lowrisk-report.raro-2me3qfh.selftest.sh runs this file at those widths). So the width is part of this case: pinned, wider than the
# description, whatever the caller exported. The line breaks are still folded to single spaces, for a break at a space.
HELP="$(COLUMNS=200 run "$LOG" --help 2>&1)"; RCH=$?
{ [ "$RCH" = "0" ] && printf '%s' "$HELP" | tr '\n' ' ' | tr -s ' ' | grep -qF "low-risk lane let defects escape"; } && ok "--help: exit 0 and it carries the report's own first line" || bad "--help: rc=$RCH, text: $HELP"
run "$LOG" --now not-a-date >"$T/now.out" 2>"$T/now.err"; RCN=$?
{ [ "$RCN" = "2" ] && grep -qF -- "--now must be" "$T/now.err"; } && ok "--now that is not a date: exit 2, and the message names --now" || bad "bad --now: rc=$RCN, stderr: $(cat "$T/now.err")"

echo
echo "gate-lane-lowrisk-report.selftest: $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
