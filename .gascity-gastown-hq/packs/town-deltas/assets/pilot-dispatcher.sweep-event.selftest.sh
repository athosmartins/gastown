#!/usr/bin/env bash
# pilot-dispatcher.sweep-event.selftest.sh — the Pilot's per-sweep aggregate event (ga-ov3gow).
#
# Bug ga-ov3gow: pilot-dispatcher.jsonl only ever received a `pilot_dispatch` line from the END of
# dispatch_one(). Every exit that does `DISPATCH_RESULT=...; return 1` — a pool/global session-cap
# queue, a failed spawn, a guard refusal, a failed assign/sling — left no trace, so the painel's
# "Sucesso" tile could not see saturation or failure: it measured "of the dispatches that reached
# the end, how many succeeded", not the health of the Pilot.
#
# Mayor's decision (bead comment, 2026-09-20): ONE aggregate event per sweep, as its OWN event type
# `pilot_sweep` — NEVER as new `result` values inside `pilot_dispatch`. The painel's Ritmo, sparkline,
# lane split and Sucesso all count `pilot_dispatch` lines (daemons/painel_visibilidade.py
# _load_pilot_activity filters on event == "pilot_dispatch"), so queue/failure lines written under that
# name would inflate the very tiles this is meant to make honest — a blind tile replaced by a lying one.
#
# What this file proves, fast (no full dispatcher run — that is the runtime scenario "SWEEP" in
# pilot-dispatcher.selftest.sh, which drives the real dispatch_one() through the rig-native arm):
#   Part A — the emitter: every real DISPATCH_RESULT name lands in the right bucket, the buckets add up to
#            `candidates`, a bead re-walked by the rig fallback counts once (as it ended), an unknown or
#            missing result is NEVER read as a success, the line has no ids and a size independent of the
#            queue depth, and a failing write never kills the sweep.
#   Part B — the wiring + drift guards: dispatch_lane() can actually SEE the result (DISPATCH_RESULT is not
#            local to dispatch_one), notes every exit, and a new DISPATCH_RESULT literal cannot silently
#            fall into "failed" (the classification vocabulary must be updated with it).
#
# Only a sweep that reaches the dispatch loops emits; every early exit (pauses, no candidates, both lanes
# full) writes nothing, so a missing line is not a liveness signal — see the header block above dispatch_lane()
# in pilot-dispatcher.sh and the runtime scenario SWEEP-D.
#
# Falsifiable: neither function exists before this fix, so the awk extraction below fails hard
# (FATAL, exit 2) against pre-fix HEAD — this selftest cannot pass without the fix landed, and it fails in
# milliseconds there, which keeps the gate's A/B base-commit check (it re-runs changed selftests against the
# base under a short time budget) well inside that budget.
#
# Run:  bash packs/town-deltas/assets/pilot-dispatcher.sweep-event.selftest.sh
# Exit 0 iff every assertion holds.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/pilot-dispatcher.sh"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

if [ ! -f "$DISPATCHER" ]; then
  echo "FATAL: dispatcher not found at $DISPATCHER" >&2
  exit 2
fi

# ── Extract the two functions verbatim from the live file ──────────────────────
extract_fn() {
  local _name="$1"
  awk "/^${_name}\\(\\)/{f=1} f{print} f&&/^}\$/{exit}" "$DISPATCHER"
}
NOTE_FN="$(extract_fn '_pilot_sweep_note')"
EMIT_FN="$(extract_fn '_pilot_sweep_emit')"
if [ -z "$NOTE_FN" ]; then
  echo "FATAL: _pilot_sweep_note() not found in $DISPATCHER (pre-fix HEAD, or extraction pattern drifted)" >&2
  exit 2
fi
if [ -z "$EMIT_FN" ]; then
  echo "FATAL: _pilot_sweep_emit() not found in $DISPATCHER (pre-fix HEAD, or extraction pattern drifted)" >&2
  exit 2
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-sweep-event-selftest.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
LOG="$WORK/pilot-dispatcher.jsonl"

# run_sweep <notes> — one sweep under PRODUCTION shell semantics (/bin/bash 3.2, set -euo pipefail, no
# associative arrays). <notes> = one "<bead_id> <rc> [<result>]" per line; an omitted result is the
# "dispatch_one() returned non-zero WITHOUT naming a reason" case. Extra knobs come from the environment
# of the call: DRY (DRY_RUN), SAT (_pool_saturated_sweep), SMALL / BIG (free lane slots), EMIT_LOG.
# The emitted jsonl line(s) land in $LOG; the exit status is the emitter's, so a caller can prove that a
# failing write does not abort the sweep.
run_sweep() {
  local _notes="$1" _out="${EMIT_LOG:-$LOG}"
  : > "$LOG"
  /bin/bash -c '
set -euo pipefail
PILOT_LOG="$1"; DRY_RUN="$2"; _pool_saturated_sweep="$3"; SMALL_SLOTS="$4"; BIG_SLOTS="$5"
SWEEP_OUTCOMES=""
warn() { echo "WARN: $*" >&2; }
'"$NOTE_FN"'
'"$EMIT_FN"'
while IFS=" " read -r _id _rc _res; do
  [ -z "$_id" ] && continue
  _pilot_sweep_note "$_id" "$_rc" "${_res:-}"
done <<< "$6"
_pilot_sweep_emit
echo "emit-returned-and-script-still-running"
' _ "$_out" "${DRY:-0}" "${SAT:-0}" "${SMALL:-5}" "${BIG:-2}" "$_notes"
}

# NEVER `printf|echo ... | grep -q` (or `| awk '...exit'`) under pipefail: the reader exits at the first match, the
# writer gets SIGPIPE, and pipefail turns a successful match into a failure — measured 61/400 (15%) false
# negatives on a 1.9 KB payload. Every text check below reads its input through a here-string instead.
# jq over the single emitted line
f() { jq -rc "$1" "$LOG" 2>/dev/null; }
expect() { # expect <jq-expr> <expected> <description>
  local _got; _got="$(f "$1")"
  if [ "$_got" = "$2" ]; then ok "$3"; else bad "$3 — expected '$2', got '$_got'"; fi
}

echo "pilot-dispatcher.sweep-event.selftest — ga-ov3gow"
echo ""
echo "=== Part A: the emitter ==="

# A1 — a sweep that REACHED the end but had nothing to count (e.g. candidates only for a lane with no free
# slots) still writes its line, with every bucket a present 0: the emitter never goes silent just because there
# was nothing to tally. (Sweeps that exit BEFORE the dispatch loops — pauses, "no dispatchable candidates",
# "both lanes full" — never call it at all; that is the runtime scenario SWEEP-D, and it means a missing
# line is NOT a liveness signal.)
out="$(run_sweep "" 2>&1)"
[ "$(wc -l < "$LOG" | tr -d ' ')" = "1" ] && ok "A1: a sweep with nothing to tally still writes exactly ONE line" \
                                          || bad "A1: a sweep with nothing to tally did not write exactly one line"
expect '.event' 'pilot_sweep'      "A1: event type is its own name — never pilot_dispatch (Ritmo/sparkline/Sucesso count that one)"
expect '.candidates' '0'           "A1: candidates=0"
expect '(.dispatched+.queued_pool_cap+.queued_global_cap+.spawn_failed+.failed_other+.unclassified)' '0' "A1: every bucket is a present, numeric 0 (not absent: absent vs 0 would be two states)"
expect '.refused_by_guard | type' 'object' "A1: refused_by_guard is an (empty) object, not null"
expect '.results | length' '0'     "A1: results is empty"
grep -q 'emit-returned-and-script-still-running' <<< "$out" && ok "A1: the emitter returns 0 under set -euo pipefail (the sweep goes on)" \
                                                              || bad "A1: the emitter killed the shell under set -euo pipefail: $out"
grep -q 'WARN:' <<< "$out" && bad "A1: a healthy emit announced a failure: $out" \
                          || ok "A1: a healthy emit is quiet (no WARN)"
expect '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")' 'true' "A1: ts is UTC ISO-8601 like pilot_dispatch.ts"
expect '.dry_run' '0'              "A1: dry_run is carried as the same '0'/'1' string pilot_dispatch uses"

# A2 — every REAL DISPATCH_RESULT name (the exits ga-ov3gow is about), one bead each, lands in ITS bucket.
BATCH='b01 0 rig_native_ok
b02 0 sling_ok
b03 1 rig_native_pool_session_cap_queued
b04 1 rig_native_pool_session_cap_queued
b05 1 rig_native_global_session_cap_queued
b06 1 rig_native_spawn_failed
b07 1 rig_native_pool_target_only
b08 1 pool_ownership_refuse
b09 1 rig_native_dog_store_blind
b10 1 rig_dedup_skip
b11 1 rig_assign_failed
b12 1 sling_no_bead_id
b13 1 sling_phantom_bead
b14 1 inflight_unconfirmed
b15 1
b16 1 some_future_result
b17 1 rig_native_dog_store_migrated
b18 1 rig_native_spawn_deferred_slow
b19 1 rig_native_pool_store_blind
b20 1 rig_native_pool_store_migrated
b21 1 remerge_branch_lookup_unknown
b22 1 wa_node_unknown
b23 1 disk_floor_node_only
b24 1 ps_node_unknown
b25 1 wa_node_pass_released
b26 1 local_builder_cap_queued'
run_sweep "$BATCH" >/dev/null 2>&1
echo "=== A2: one bead per real exit ==="
expect '.candidates' '26'          "A2: 26 candidates evaluated"
expect '.dispatched' '2'           "A2: rc=0 → dispatched (rig_native_ok, sling_ok)"
expect '.queued_pool_cap' '2'      "A2: pool session cap → queued_pool_cap, counted per bead"
expect '.queued_global_cap' '2'    "A2: global (ga-jezvn) cap AND the local builder cap (ga-2hd02v.17) → queued_global_cap: both are COMBINED caps, SEPARATE from the per-pool cap (different causes)"
expect '.results.local_builder_cap_queued' '1' "A2: the local builder cap (ga-2hd02v.17) shows up BY NAME in results, so it can be told apart from the ga-jezvn global cap inside the one bucket"
expect '.spawn_failed' '1'         "A2: rig_native_spawn_failed → spawn_failed"
expect '.refused_by_guard' '{"disk_floor_node_only":1,"pool_ownership_refuse":1,"rig_dedup_skip":1,"rig_native_dog_store_blind":1,"rig_native_dog_store_migrated":1,"rig_native_pool_store_blind":1,"rig_native_pool_store_migrated":1,"rig_native_pool_target_only":1,"rig_native_spawn_deferred_slow":1,"wa_node_pass_released":1}' \
                                   "A2: each guard refusal is counted UNDER THE GUARD'S NAME (incl. ga-6u64fm's migrated: the guard RESOLVED the refusal; ga-6hr8p7's spawn_deferred_slow)"
expect '.refused_by_guard.wa_node_pass_released' '1' "A2: a bead the WA node pass (ga-2hd02v.9) released because the node did not keep it is a deliberate outcome — route handed back, claim released by label, never the mini — NOT a Pilot fault: it must not land in failed_other (and it never counts as a queue or a yield)"
expect '.refused_by_guard.disk_floor_node_only' '1' "A2: a bead the NODE-ONLY pass of the disk floor skips or releases (ga-2hd02v.1.20) is a deliberate pause outcome, NOT a Pilot fault — it must not land in failed_other (and it never counts as a queue or a yield)"
expect '.refused_by_guard.rig_native_spawn_deferred_slow' '1' "A2: a spawn DEFERRED because an earlier spawn this sweep was slow (ga-6hr8p7) is a deliberate deferral, NOT a Pilot fault — it must not land in failed_other"
expect '.refused_by_guard.rig_native_dog_store_migrated' '1' "A2: a successful auto-migration (ga-6u64fm) is a guard outcome, NOT a Pilot fault (B4 caught it landing in failed_other)"
expect '.refused_by_guard.rig_native_pool_store_blind' '1' "A2: a rig-native bead refused because the target pool cannot read its store (ga-653ilw) is a guard outcome, NOT a Pilot fault"
expect '.refused_by_guard.rig_native_pool_store_migrated' '1' "A2: ...and so is its benign end: the bead auto-migrated into the store the pool reads (ga-653ilw) — must not land in failed_other"
expect '.results.remerge_branch_lookup_unknown' '1' "A2: a gate:needs-remerge branch lookup that could not READ (ga-x7m5rg) shows up BY NAME in results"
expect '.results.wa_node_unknown' '1' "A2: a node-route write whose outcome could not be read (ga-2hd02v.1.10) shows up BY NAME in results"
expect '.refused_by_guard | has("wa_node_unknown")' 'false' "A2: ...and it is NOT a guard refusal: the Pilot stood down because it could not tell whether the write landed — a fault to look at, not a policy outcome (same call as remerge_branch_lookup_unknown)"
expect '.results.ps_node_unknown' '1' "A2: the PS twin of wa_node_unknown (ga-2hd02v.4.4): a PS node-route write whose outcome could not be read shows up BY NAME in results"
expect '.refused_by_guard | has("ps_node_unknown")' 'false' "A2: ...and it is NOT a guard refusal either: same call as wa_node_unknown, the Pilot stood down because it could not tell whether the write landed — a fault to look at, stays in failed_other"
expect '.refused_by_guard | has("remerge_branch_lookup_unknown")' 'false' "A2: ...and it is NOT a guard refusal: nothing was decided, git/origin could not be read — a fault, not a policy outcome (same call as rig_native_pool_count_unreadable, ga-oa004t)"
expect '.failed_other' '8'         "A2: assign/sling/inflight failures, an unreadable remerge lookup, a node-route write whose outcome could not be read (ga-2hd02v.1.10) and an UNKNOWN name → failed_other (unknown is never a success; rig_native_dog_store_migrated is NOT in it)"
expect '.unclassified' '1'         "A2: non-zero exit with NO named result → unclassified (not dropped, not called a success)"
expect '.results.some_future_result' '1' "A2: an unknown result still shows up BY NAME in results (the next vocabulary drift explains itself)"
expect '.results.rig_native_pool_session_cap_queued' '2' "A2: results is the per-name ground truth (same vocabulary as pilot_dispatch.result)"
expect '.results | has("")' 'false' "A2: the nameless exit has no results key (it is only in unclassified)"

# A2d — ga-do1ixn.3: a lane:kimi bead the Kimi pass handed to dispatch_one() and that came back WITHOUT a dispatch. kimi_lane_released (the lane only takes an HQ bead with a dog target) and
# kimi_lane_wait (slot busy, spawn budget spent — the bead waits, never the mini) are deliberate waits, like wa_node_pass_released: refused_by_guard, BY NAME, never failed_other
# (a Pilot-fault tile that lights for every bead waiting its turn). node_rollback_unconfirmed and kimi_lane_failed (the session list could not be read, or the assignment, the session or the notice failed) from the same pass are real faults: they stay in failed_other.
run_sweep 'k1 1 kimi_lane_released
k2 1 kimi_lane_wait
k3 1 node_rollback_unconfirmed
k4 1
k5 0 node_ok
k6 1 kimi_lane_failed' >/dev/null 2>&1
expect '.refused_by_guard' '{"kimi_lane_released":1,"kimi_lane_wait":1}' "A2d: the Kimi pass's two deliberate waits are counted UNDER THEIR NAMES in refused_by_guard (a wait, not a Pilot fault)"
expect '.failed_other' '2'         "A2d: …and the Kimi pass's two FAULTS are the ONLY failed_other: node_rollback_unconfirmed (the undo could not be read back) and kimi_lane_failed (the assignment, the session or the notice failed — ga-do1ixn.3 gate round 2: the same name used to cover the node outage and the slot-busy wait)"
expect '.results.kimi_lane_failed' '1' "A2d: kimi_lane_failed shows up BY NAME in results"
expect '.refused_by_guard | has("kimi_lane_failed")' 'false' "A2d: …and it is NOT a guard refusal: a Hetzner outage must not read as a wait in the pilot_sweep event"
expect '.unclassified' '1'         "A2d: a Kimi-pass exit with no name is unclassified (never dropped, never a success)"
expect '.dispatched' '1'           "A2d: the Kimi pass's dispatch (rc 0) is dispatched"
expect '.results.kimi_lane_wait' '1' "A2d: kimi_lane_wait shows up BY NAME in results"

# A2e — ga-dnap4dj.1: a raro-de:* fix held by the 1-in-4 raro cap is a CAPACITY queue of its pool (the bead stays story:approved and is re-judged every sweep): queued_pool_cap, BY NAME in results,
# never failed_other (a Pilot-fault tile that would light for every raro bead waiting its turn) and never refused_by_guard (nothing refused it: there is just no raro slot yet).
run_sweep 'r1 1 raro_cap_queued
r2 1 raro_cap_queued
r3 0 rig_native_ok' >/dev/null 2>&1
expect '.queued_pool_cap' '2'      "A2e: the raro cap (ga-dnap4dj.1) → queued_pool_cap, counted per bead"
expect '.results.raro_cap_queued' '2' "A2e: raro_cap_queued shows up BY NAME in results, so it can be told apart from the plain pool cap inside the one bucket"
expect '.failed_other' '0'         "A2e: …and it is NOT a failure"
expect '.refused_by_guard | has("raro_cap_queued")' 'false' "A2e: …and it is NOT a guard refusal"
expect '.candidates == (.dispatched + .queued_pool_cap + .queued_global_cap + .spawn_failed + .yielded_priority + ([.refused_by_guard[]] | add // 0) + .failed_other + .unclassified)' 'true' \
       "A2d: accounting closes with the Kimi pass's outcomes"

# A3 — the buckets add up to candidates: nothing is dropped and nothing is counted twice.
expect '.candidates == (.dispatched + .queued_pool_cap + .queued_global_cap + .spawn_failed + .yielded_priority + ([.refused_by_guard[]] | add // 0) + .failed_other + .unclassified)' 'true' \
       "A3: candidates == sum of every bucket (accounting closes)"

# A3b — ga-5fn5p3: a P2..P4 bead that ceded to a waiting P0/P1 is its own bucket. It is not a fault (failed_other), not a
# guard refusal (refused_by_guard) and not a capacity queue of ITS OWN pool (queued_pool_cap): the painel must be able to tell
# "the Pilot held P2 work back on purpose" from all three. Accounting still closes with the new bucket in the sum.
run_sweep 'y1 1 priority_yield
y2 1 priority_yield
d1 0 rig_native_ok
q1 1 rig_native_pool_session_cap_queued
f1 1 rig_assign_failed' >/dev/null 2>&1
expect '.yielded_priority' '2'     "A3b: priority_yield → yielded_priority, counted per bead"
expect '.failed_other' '1'         "A3b: …and NOT in failed_other (only the real assign failure is)"
expect '.refused_by_guard | length' '0' "A3b: …and NOT a guard refusal"
expect '.queued_pool_cap' '1'      "A3b: …and not a pool-cap queue (the ceding bead's own pool may have room)"
expect '.results.priority_yield' '2' "A3b: results carries the result BY NAME, as for every other outcome"
expect '.candidates == (.dispatched + .queued_pool_cap + .queued_global_cap + .spawn_failed + .yielded_priority + ([.refused_by_guard[]] | add // 0) + .failed_other + .unclassified)' 'true' \
       "A3b: accounting closes with the new bucket"
run_sweep '' >/dev/null 2>&1
expect '.yielded_priority' '0'     "A3b: a sweep with no ceding bead has a present numeric 0 (absent vs 0 would be two states)"

# A3c — priority_yield_blind: null when the yield scan never ran this sweep (not 0: 0 would claim "I looked and could tell"),
# 1 when it ran and could not tell which P0/P1 wait, 0 when it ran and could.
run_sweep '' >/dev/null 2>&1
expect '.priority_yield_blind' 'null' "A3c: the scan never ran → priority_yield_blind is null, never a 0 that claims it looked"
_PY_SCANNED=1 _PY_BLIND=1 run_sweep '' >/dev/null 2>&1
expect '.priority_yield_blind' '1'    "A3c: the scan ran and could not tell → priority_yield_blind=1 (the painel's cannot-tell tile)"
_PY_SCANNED=1 _PY_BLIND=0 run_sweep '' >/dev/null 2>&1
expect '.priority_yield_blind' '0'    "A3c: the scan ran and could tell → 0"

# A4 — a bead the rig fallback re-walks counts ONCE, as it ended (last outcome wins).
run_sweep 'r1 1 sling_no_bead_id
r1 0 rig_native_ok' >/dev/null 2>&1
expect '.candidates' '1'           "A4: the same bead noted twice is ONE candidate"
expect '.dispatched' '1'           "A4: … and it counts as it ENDED (dispatched), not as its first failed attempt"
expect '.failed_other' '0'         "A4: the superseded failure is not also counted"

# A5 — a bead queued in two passes is one queued bead (capacity demand, not attempts).
run_sweep 'q1 1 rig_native_pool_session_cap_queued
q1 1 rig_native_pool_session_cap_queued
q2 1 rig_native_pool_session_cap_queued' >/dev/null 2>&1
expect '.queued_pool_cap' '2'      "A5: 3 notes for 2 distinct beads → queued_pool_cap=2"

# A6/A7 — the line carries NO ids and its size does not depend on the queue depth (the point of an
# aggregate: the painel reads only a 256 KiB tail, so a 3-bead and a 300-bead queue must cost the same).
SMALLQ="$(for i in 1 2 3; do echo "wa-x$i 1 rig_native_pool_session_cap_queued"; done)"
BIGQ="$(for i in $(seq 1 300); do echo "wa-x$i 1 rig_native_pool_session_cap_queued"; done)"
run_sweep "$SMALLQ" >/dev/null 2>&1; size_small="$(wc -c < "$LOG" | tr -d ' ')"
run_sweep "$BIGQ"   >/dev/null 2>&1; size_big="$(wc -c < "$LOG" | tr -d ' ')"
[ "$(wc -l < "$LOG" | tr -d ' ')" = "1" ] && ok "A6: a 300-bead queue is still ONE line (never one line per bead)" \
                                          || bad "A6: a 300-bead queue produced $(wc -l < "$LOG" | tr -d ' ') lines"
expect '.queued_pool_cap' '300'    "A6: … carrying queued_pool_cap=300"
if [ "$((size_big - size_small))" -le 8 ]; then
  # only the digit width of the three counters (candidates, queued_pool_cap, results.<name>) may grow
  ok "A6: line size is independent of queue depth ($size_small B for 3 beads vs $size_big B for 300 — only counter digits differ)"
else
  bad "A6: line size grows with the queue ($size_small B → $size_big B) — would flood the painel's 256 KiB tail"
fi
[ "$size_big" -le 512 ] && ok "A6: a saturated sweep line is small ($size_big B ≤ 512)" || bad "A6: line is $size_big B (> 512)"
grep -q 'wa-x' "$LOG" && bad "A7: a bead id leaked into the aggregate line (the goal is Pilot health, not per-bead audit)" \
                      || ok "A7: no bead id appears in the line"

# A8 — pool_saturated / lane slots / dry_run are passed through verbatim from the sweep's own state.
SAT=1 SMALL=3 BIG=0 DRY=1 run_sweep 'q1 1 rig_native_pool_session_cap_queued' >/dev/null 2>&1
expect '.pool_saturated' '1'       "A8: pool_saturated carries the sweep's ONE saturation predicate (_pool_saturated_sweep) — consumers do not re-derive it"
expect '.small_slots' '3'          "A8: small_slots (free lane capacity — needed to tell a stall from saturation from idle)"
expect '.big_slots' '0'            "A8: big_slots"
expect '.dry_run' '1'              "A8: dry_run '1' is carried (a simulation must be excludable, as for pilot_dispatch)"
SAT=0 run_sweep '' >/dev/null 2>&1
expect '.pool_saturated' '0'       "A8: pool_saturated=0 when the sweep was not saturated"
# A value that is NOT a number is UNKNOWN. It is written as null — never as a 0 the consumer would read as
# "no free slot" / "not saturated" (a third state must not collapse into a verdict).
SAT=oops SMALL=abc BIG=2 run_sweep '' >/dev/null 2>&1
expect '.small_slots' 'null'       "A8: a non-numeric small_slots is null (unknown), NOT 0 free slots"
expect '.pool_saturated' 'null'    "A8: a non-numeric saturation flag is null (unknown), NOT 'not saturated'"
expect '.big_slots' '2'            "A8: a valid sibling value is unaffected by the unknown one"

# A9 — a write that fails must NEVER abort the sweep (observability is not allowed to become an outage).
out="$(EMIT_LOG=/dev/null/no/such/dir/pilot.jsonl run_sweep 'a 0 rig_native_ok' 2>&1)"
grep -q 'emit-returned-and-script-still-running' <<< "$out" && ok "A9: an unwritable log leaves the sweep running (write is best-effort)" \
                                                              || bad "A9: an unwritable PILOT_LOG killed the shell: $out"
grep -q 'could not append the pilot_sweep line' <<< "$out" \
  && ok "A9: … and the lost line is ANNOUNCED (WARN), never silent — a missing line would otherwise read as 'no sweep evaluated candidates'" \
  || bad "A9: an unwritable PILOT_LOG failed SILENTLY (no WARN): $out"

echo ""
echo "=== Part B: wiring and drift guards ==="

# B1 — dispatch_lane() reads DISPATCH_RESULT after dispatch_one() returns; a `local` in dispatch_one would
# make it invisible there (the exact reason the exits left no trace to tally).
if grep -nE '^[[:space:]]*local[[:space:]].*DISPATCH_RESULT' "$DISPATCHER" >/dev/null; then
  bad "B1: DISPATCH_RESULT is declared local — dispatch_lane() cannot see why dispatch_one() returned 1"
else
  ok "B1: DISPATCH_RESULT is not local to dispatch_one (dispatch_lane can read it after the call)"
fi
# It must be reset on entry, or an early exit inherits the PREVIOUS candidate's result and is
# mis-tallied under a name it never had.
ONE_FN="$(extract_fn 'dispatch_one')"
grep -qE '^[[:space:]]*DISPATCH_RESULT=""' <<< "$(sed -n '1,60p' <<< "$ONE_FN")" \
  && ok "B1: dispatch_one resets DISPATCH_RESULT on entry (an early exit reads as 'unnamed', not as the previous candidate's result)" \
  || bad "B1: dispatch_one does not reset DISPATCH_RESULT on entry — an early return would inherit the previous candidate's result"

LANE_FN="$(extract_fn 'dispatch_lane')"
[ -n "$LANE_FN" ] || { echo "FATAL: dispatch_lane() not found" >&2; exit 2; }
grep -qE '_pilot_sweep_note "\$pick_id" 0 ' <<< "$LANE_FN" \
  && ok "B2: dispatch_lane notes a dispatch_one() success (rc 0)" \
  || bad "B2: dispatch_lane does not note a successful dispatch_one()"
grep -qE '_pilot_sweep_note "\$pick_id" 1 "\$\{DISPATCH_RESULT:-\}"' <<< "$LANE_FN" \
  && ok "B2: dispatch_lane notes a dispatch_one() non-zero exit WITH its DISPATCH_RESULT (every return 1 that named a reason)" \
  || bad "B2: dispatch_lane does not carry DISPATCH_RESULT into the note for a non-zero dispatch_one()"
# The pre-claim skip never calls dispatch_one at all — without its own note the most common queue path
# (ga-in9ebr AC2: a routed bead whose pool is at cap) would be invisible.
awk '/_pilot_pool_cap_full_for "\$pick"/{f=1} f&&/_pilot_sweep_note "\$pick_id" 1 "rig_native_pool_session_cap_queued"/{found=1} f&&/continue/{exit} END{exit !found}' <<< "$LANE_FN" \
  && ok "B2: the pre-claim pool-cap skip (which bypasses dispatch_one) is noted as a pool-cap queue" \
  || bad "B2: the pre-claim pool-cap skip is not noted — the commonest queue path would leave no trace"
# The behaviour of the caller's counters is unchanged: a non-queue failure still feeds NONQUEUE_FAILS.
grep -q 'NONQUEUE_FAILS=\$((NONQUEUE_FAILS + 1))' <<< "$LANE_FN" \
  && ok "B2: NONQUEUE_FAILS accounting (Step 5 stall gate) is intact" \
  || bad "B2: NONQUEUE_FAILS accounting was lost from dispatch_lane"

# The Kimi pass (ga-do1ixn.3) calls dispatch_one() itself, outside dispatch_lane(): it must note BOTH ends. Only a note on rc 0 (the WA pass's convention) leaves every wait invisible to the sweep event
# — the bead is a candidate that vanished from `candidates`, and a Kimi slot that is always busy looks like a lane with nothing to do.
KIMI_FN="$(extract_fn '_pilot_kimi_lane_pass')"
[ -n "$KIMI_FN" ] || { echo "FATAL: _pilot_kimi_lane_pass() not found" >&2; exit 2; }
grep -qE '_pilot_sweep_note "\$_kl_id" 0 ' <<< "$KIMI_FN" \
  && ok "B2: the Kimi pass notes a dispatch_one() success (rc 0)" \
  || bad "B2: the Kimi pass does not note a successful dispatch_one()"
grep -qE '_pilot_sweep_note "\$_kl_id" "\$_kl_rc" "\$\{DISPATCH_RESULT:-\}"' <<< "$KIMI_FN" \
  && ok "B2: the Kimi pass notes a dispatch_one() non-zero exit WITH its DISPATCH_RESULT (kimi_lane_released / kimi_lane_wait / node_rollback_unconfirmed)" \
  || bad "B2: the Kimi pass does not carry rc and DISPATCH_RESULT into the note for a non-zero dispatch_one() — its waits never reach the pilot_sweep event"

# B3 — emitted once per sweep: after the saturation predicate exists (the event carries it), before the
# closing 'sweep complete' line, and NOT from inside a lane loop (that would be per-candidate again).
# EVERY call site counts, indented ones included: an emit inside a lane loop would be per-candidate again.
n_calls="$(grep -E '_pilot_sweep_emit' "$DISPATCHER" | grep -vE '^[[:space:]]*#' | grep -vE '^_pilot_sweep_emit\(\)' | wc -l | tr -d ' ')"
n_top="$(grep -cE '^_pilot_sweep_emit([[:space:]]|$)' "$DISPATCHER")"
[ "$n_calls" = "1" ] && [ "$n_top" = "1" ] \
  && ok "B3: _pilot_sweep_emit has exactly ONE call site and it is at top level (per sweep, never per candidate)" \
  || bad "B3: expected exactly one call site, at top level — found $n_calls call site(s), $n_top at top level"
l_sat="$(grep -n '^_pool_saturated_sweep=0' "$DISPATCHER" | head -1 | cut -d: -f1)"
l_emit="$(grep -nE '^_pilot_sweep_emit([[:space:]]|$)' "$DISPATCHER" | head -1 | cut -d: -f1)"
l_done="$(grep -n '^log "=== Pilot sweep complete: dispatched=\$DISPATCHED' "$DISPATCHER" | tail -1 | cut -d: -f1)"
if [ -n "$l_sat" ] && [ -n "$l_emit" ] && [ -n "$l_done" ] && [ "$l_sat" -lt "$l_emit" ] && [ "$l_emit" -lt "$l_done" ]; then
  ok "B3: the event is emitted after _pool_saturated_sweep is computed (L$l_sat) and before the closing sweep-complete line (L$l_done)"
else
  bad "B3: emission order is wrong (saturation predicate L${l_sat:-?}, emit L${l_emit:-?}, sweep-complete L${l_done:-?})"
fi

# B4 — drift guard. A new DISPATCH_RESULT literal that is not classified would silently land in
# failed_other: a BENIGN new state (e.g. another kind of queue) would then read as a Pilot failure on
# the painel. Adding a result now means classifying it in _pilot_sweep_emit AND listing it here.
KNOWN_RESULTS=" sling_ok rig_native_ok dry_run raro_cap_queued raro_cap_unread rig_native_pool_session_cap_queued rig_native_global_session_cap_queued local_builder_cap_queued rig_native_spawn_failed pool_ownership_refuse rig_native_dog_store_blind rig_native_dog_store_migrated rig_native_pool_store_blind rig_native_pool_store_migrated rig_native_pool_target_only rig_dedup_skip rig_assign_failed sling_no_bead_id sling_phantom_bead inflight_unconfirmed rig_native_pool_count_unreadable rig_native_spawn_deferred_slow remerge_branch_lookup_unknown wa_node_unknown ps_node_unknown hq_pool_store_blind pool_store_unknown priority_yield node_ok node_rollback_unconfirmed disk_floor_node_only wa_node_pass_released kimi_lane_released kimi_lane_wait kimi_lane_failed "
# (rig_native_pool_count_unreadable, ga-oa004t: the session count could not be READ, so the spawn was not
#  attempted — a FAULT, deliberately left in failed_other and NOT in a *_queued bucket: a dead `session list`
#  is not a busy pool, and filing it as saturation would hide it from the Step 5 stall gate.)
# (raro_cap_unread, ga-dnap4dj.1: o teto de conserto de achado raro NAO se leu — vagas ilegiveis, ou um store, a lista de rigs ou uma sling que falhou — e a raro ficou na fila sem abrir sessao. Mesma
#  decisao do rig_native_pool_count_unreadable acima, de proposito: e FALHA DE LEITURA, nao fila de capacidade. Fica em failed_other (e em NONQUEUE_FAILS) para o Step 5 ver a varredura que nao despachou
#  por falta de leitura; em queued_pool_cap acenderia o POOL-SATURATED e suprimiria o crew-release. So o teto CHEIO (raro_cap_queued, acima) e fila de capacidade.)
# (remerge_branch_lookup_unknown, ga-x7m5rg: the gate:needs-remerge branch lookup could not READ — origin
#  unreachable, `gc rig list` failed, a repo git could not open, the prefix lib missing — so the Pilot touched
#  NOTHING and the sweep moved on. Same call as above, on purpose: it stays in failed_other, because that is
#  the ONLY place a PERMANENT unknown is visible (the bead keeps its labels and is retried every sweep, with no
#  label/comment of its own). A guard bucket would read as "a policy refused it" and hide a broken lookup.)
# (node_ok / node_rollback_unconfirmed, ga-2hd02v.1.14: PILOT_NODE_FIRST=on. node_ok is rc 0 -> "dispatched" (the bead went to a dog-remote alias and the session was nudged). node_rollback_unconfirmed
#  is rc 1: the node dispatch failed AND the undo could not be read back, so the Pilot dispatched NOTHING and left the claim for the TTL. Deliberately left in failed_other - a FAULT, not a policy:
#  a guard bucket would hide a bead that may still be assigned to the node while the Pilot cannot tell.)
# (kimi_lane_released / kimi_lane_wait, ga-do1ixn.3: the Kimi lane pass gave a lane:kimi bead back on purpose — released because the lane only takes an HQ bead with a dog target, or kept waiting
#  because the Kimi slot was busy or the spawn budget was spent. Nothing failed and nothing is a Pilot fault: refused_by_guard, like wa_node_pass_released. The same pass's two real faults stay in
#  failed_other, above: node_rollback_unconfirmed, and kimi_lane_failed (gate round 2: the session list could not be read, or the assignment, the session or the notice failed — the node did not take the bead; the undo ran).)
# (priority_yield, ga-5fn5p3: a P2..P4 bead CEDED to a P0/P1 waiting behind a full pool. Nothing failed and nothing was
#  refused by a guard — it is deferred BY POLICY and re-evaluated next sweep — so it has its OWN bucket, yielded_priority:
#  in failed_other it would read as a Pilot fault, in refused_by_guard as a guard that fired.)
unclassified_names=""
for _lit in $(grep -oE 'DISPATCH_RESULT="[a-z_0-9]+"' "$DISPATCHER" | sed 's/.*="//; s/"$//' | sort -u); do
  case "$KNOWN_RESULTS" in *" $_lit "*) : ;; *) unclassified_names="$unclassified_names $_lit" ;; esac
done
[ -z "$unclassified_names" ] && ok "B4: every DISPATCH_RESULT literal in the dispatcher is classified (no silent drift into failed_other)" \
                             || bad "B4: DISPATCH_RESULT name(s) not classified:$unclassified_names — classify in _pilot_sweep_emit, then add to KNOWN_RESULTS here"
# … and the names the emitter classifies explicitly must still be REAL names (a rename in dispatch_one
# would otherwise leave the emitter matching nothing and everything falling into failed_other).
for _nm in rig_native_pool_session_cap_queued raro_cap_queued rig_native_global_session_cap_queued local_builder_cap_queued rig_native_spawn_failed \
           pool_ownership_refuse rig_native_dog_store_blind rig_native_dog_store_migrated rig_native_pool_target_only rig_dedup_skip \
           rig_native_spawn_deferred_slow disk_floor_node_only wa_node_pass_released kimi_lane_released kimi_lane_wait; do
  if grep -q "DISPATCH_RESULT=\"$_nm\"" "$DISPATCHER" && grep -q "$_nm" <<< "$EMIT_FN"; then
    :
  else
    bad "B4: '$_nm' is not BOTH assigned in dispatch_one and classified in _pilot_sweep_emit (renamed on one side?)"
    _b4_bad=1
  fi
done
[ -z "${_b4_bad:-}" ] && ok "B4: every explicitly classified result name still exists in dispatch_one (and vice-versa)"

# B4b — ga-k5gl8hd: the Kimi pass also notes names ITSELF (_pilot_sweep_note "$_kl_id" <rc> <name>) for the lane:kimi beads that never reach dispatch_one() — they are not DISPATCH_RESULT assignments,
# so the loops above never see them. A benign one (waiting in the lane, demoted back to the dogs) must be classified in the emitter's refused_by_guard list, or it reads as a Pilot fault; the fault
# one (kimi_lane_failed: the demotion, the triage read or the stamp did not happen) must NOT be there, because failed_other is the only place a real fault stays visible. A new kimi_lane_* name
# the pass notes fails here until it is placed on one side or the other.
_kl_noted="$(grep -oE '_pilot_sweep_note "\$_kl_id" [0-9]+ kimi_lane_[a-z_0-9]+' "$DISPATCHER" | sed 's/.* //' | sort -u | tr '\n' ' ')"
_b4b_bad=""
for _nm in kimi_lane_wait kimi_lane_demoted kimi_lane_failed; do
  case " $_kl_noted " in *" $_nm "*) : ;; *) _b4b_bad="$_b4b_bad $_nm(not noted by the Kimi pass any more)" ;; esac
done
for _nm in $_kl_noted; do
  case "$_nm" in
    kimi_lane_wait|kimi_lane_demoted) grep -q "\"$_nm\"" <<< "$EMIT_FN" || _b4b_bad="$_b4b_bad $_nm(benign, but not in refused_by_guard)" ;;
    kimi_lane_failed) ! grep -q "$_nm" <<< "$EMIT_FN" || _b4b_bad="$_b4b_bad $_nm(a fault, but classified as a guard)" ;;
    *) _b4b_bad="$_b4b_bad $_nm(new name: place it in refused_by_guard if benign, leave it out if it is a fault, then list it here)" ;;
  esac
done
[ -z "$_b4b_bad" ] && ok "B4b: every name the Kimi pass notes itself is placed right (wait/demoted → refused_by_guard, failed → failed_other)" \
                   || bad "B4b: Kimi pass note name(s) misplaced:$_b4b_bad"

echo ""
echo "pilot-dispatcher.sweep-event.selftest: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && { echo "SELFTEST PASS"; exit 0; }
echo "SELFTEST FAIL"
exit 1
