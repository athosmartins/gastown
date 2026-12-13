#!/usr/bin/env bash
# quality-gate-rebase-liveness.selftest.sh — ga-6dp9 mutation test.
#
# Proves the fix for 3 composed bugs in the gate's rebase auto-retry path that
# together produced an INFINITE "attempt 1/3" loop whenever a worker died
# before /gate-done with main still advancing (root-caused from peter-wa
# ga-wisp-c4gx2y, manually unstuck 2026-07-16; observed recurring on ga-p2rb):
#
#   (1) The rebase-liveness check keyed "author alive?" off the source BEAD's
#       CURRENT assignee/owner, which can be reassigned to an unrelated
#       PM/babysitter long after the branch was pushed (a Mayor-crafted rescue
#       marker's bead owner, peter-wa, never touched the branch — the real,
#       already-dead author was an ephemeral wa-worker build). A live
#       NON-author session must never count as "the author is alive, wait."
#   (2) main only ever moves FORWARD, so branch-base-too-far-behind-main
#       (delta > GATE_REBASE_BEHIND_MAX) is a PERMANENT condition — it was
#       being treated as transient and re-queued, which can never self-heal.
#   (3) The gate:rebase-attempt:N label swap is fire-and-forget; an unverified
#       write and a silently-failed write produce the SAME observable state
#       (attempt stuck at its old value) — the exact
#       [[error-and-empty-must-not-produce-the-same-value]] conflation. The
#       3/3 escape hatch that exists specifically to escalate never fired.
#
# This harness SOURCES the dispatcher in lib-only mode (GATE_DISPATCHER_LIB_ONLY)
# to unit-test the REAL pure decision functions — resolve_rebase_author(),
# gate_behind_envelope_action(), and gate_rebase_attempt_advanced() — with NO
# live Dolt/gc/launchd. author_is_alive("") is also exercised directly: it
# short-circuits on an empty author before any live IO (verified below), so it
# is safe to call from this harness.
#
# Exit 0 iff every assertion holds.

set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"

PASS=0
FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

# ── Load the REAL helpers from the dispatcher (lib-only = no live run) ────────
GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" \
  || { echo "FATAL: could not source dispatcher in lib-only mode"; exit 1; }

for _fn in resolve_rebase_author gate_behind_envelope_action gate_rebase_attempt_advanced author_is_alive; do
  type "$_fn" >/dev/null 2>&1 \
    || { echo "FATAL: $_fn not defined by dispatcher (ga-6dp9 fix missing?)"; exit 1; }
done

# Quiet logging noise from sourced helpers.
log()  { :; }
warn() { :; }
err()  { :; }

# ── 1. resolve_rebase_author: branch/marker signals win over a stale bead-owner ─
# (bug 1) A bead-owner value (e.g. peter-wa) can NEVER even reach this
# function — its signature has no bead-owner parameter — which is the
# structural proof that it cannot leak through. These cases prove it picks
# the CORRECT branch-tied signal in priority order instead.
echo "── 1. resolve_rebase_author: branch-tied signals, never a bead-owner value ──"
eq "trusted gate.submitted_by present → wins outright (normal /gate-done flow)" \
  "$(resolve_rebase_author "oracle-wa" "crew/wa-worker/wa-aed6l" "")" \
  "oracle-wa"
eq "trusted absent, crew branch → branch crew segment (the REAL author of a rescued branch)" \
  "$(resolve_rebase_author "" "crew/wa-worker/wa-aed6l" "")" \
  "wa-worker"
eq "reproduces the live incident: crew segment is NEVER the unrelated bead owner peter-wa" \
  "$([ "$(resolve_rebase_author "" "crew/wa-worker/wa-aed6l" "")" != "peter-wa" ] && echo "excluded" || echo "leaked")" \
  "excluded"
eq "trusted absent, non-crew branch (dog fix/* convention), marker self-declared author → falls to marker author" \
  "$(resolve_rebase_author "" "fix/ga-6dp9-desc" "some-dog")" \
  "some-dog"
eq "trusted absent, crew branch takes priority over a marker author when both present" \
  "$(resolve_rebase_author "" "crew/oracle-wa/some-bead" "some-dog")" \
  "oracle-wa"
eq "nothing resolvable → empty (never guesses; conservative fail-safe)" \
  "$(resolve_rebase_author "" "fix/ga-6dp9-desc" "")" \
  ""
eq "trusted literal 'null' (jq empty-metadata artifact) treated as absent → branch fallback" \
  "$(resolve_rebase_author "null" "crew/thies-wa/some-bead" "")" \
  "thies-wa"
eq "marker author literal 'null' treated as absent → empty" \
  "$(resolve_rebase_author "" "fix/ga-6dp9-desc" "null")" \
  ""

# ── 2. author_is_alive(""): the unresolvable case is DEAD, never a phantom alive ─
# (bug 1, closing the loop) Short-circuits on empty input before any live
# gc/Dolt IO — safe to call directly from this no-live-services harness.
echo "── 2. author_is_alive(\"\") → 0 (fail-safe: unresolvable is dead, not alive) ──"
eq "empty author → dead (0), never misread as a phantom live session" \
  "$(author_is_alive "")" \
  "0"

# ── 3. gate_behind_envelope_action: permanent condition, never a silent retry ──
# (bug 2) main only moves forward — behind-envelope-exceeded must resolve to
# circuit_break (dead author) or bounce (live author), and NEVER leave the
# generic transient-retry path free to re-queue it.
echo "── 3. gate_behind_envelope_action: behind-exceeded is ALWAYS non-retry ──"
eq "not exceeded, live author → not_applicable (existing transient-retry path is untouched)" \
  "$(gate_behind_envelope_action "0" "1")" \
  "not_applicable"
eq "not exceeded, dead author → not_applicable" \
  "$(gate_behind_envelope_action "0" "0")" \
  "not_applicable"
eq "exceeded, dead author → circuit_break (immediate escalation, no retry loop)" \
  "$(gate_behind_envelope_action "1" "0")" \
  "circuit_break"
eq "exceeded, LIVE author → bounce (assisted rebase — a live author CAN fix a permanent condition)" \
  "$(gate_behind_envelope_action "1" "1")" \
  "bounce"
eq "garbage exceeded flag sanitizes to 0 → not_applicable (fail-open, no spurious break)" \
  "$(gate_behind_envelope_action "xx" "1")" \
  "not_applicable"
eq "garbage author_alive sanitizes to 0, exceeded=1 → circuit_break" \
  "$(gate_behind_envelope_action "1" "xx")" \
  "circuit_break"

# ── 4. gate_rebase_attempt_advanced: falsify the write, don't assume it ────────
# (bug 3) An unverified label write and a silently-failed one must NOT collapse
# to the same accepted state — that collapse is exactly what produced the
# infinite "attempt 1/3" loop in production.
echo "── 4. gate_rebase_attempt_advanced: counter must be VERIFIED, not assumed ──"
eq "write took effect (actual matches intended) → advanced" \
  "$(gate_rebase_attempt_advanced "1" "1")" \
  "advanced"
eq "write took effect and then some (actual > intended, e.g. a concurrent bump) → advanced" \
  "$(gate_rebase_attempt_advanced "2" "3")" \
  "advanced"
eq "write silently failed (actual still at the OLD value) → stuck" \
  "$(gate_rebase_attempt_advanced "1" "0")" \
  "stuck"
eq "write silently failed on a later attempt (intended 3, marker still shows 2) → stuck" \
  "$(gate_rebase_attempt_advanced "3" "2")" \
  "stuck"
eq "intended=0 (defensive default), actual=0 → advanced (vacuous, never falsely stuck)" \
  "$(gate_rebase_attempt_advanced "0" "0")" \
  "advanced"
eq "garbage intended sanitizes to 0, any actual → advanced (fail-open toward progress, not toward a false stall)" \
  "$(gate_rebase_attempt_advanced "xx" "0")" \
  "advanced"

# ── 5. End-to-end: the exact reported incident shape now escalates, never loops ─
# Reproduces ga-p2rb: a Mayor-rescued marker for branch crew/wa-worker/wa-aed6l,
# no gate.submitted_by (created outside the normal guard flow), main 55 commits
# ahead of the branch base (> default GATE_REBASE_BEHIND_MAX=50), attempt
# counter write silently failing every sweep. Old code: AUTHOR resolved to the
# bead's current owner (peter-wa, live) → AUTHOR_ALIVE=1 → generic transient
# retry branch → counter never verified → "attempt 1/3" forever. New code:
echo "── 5. End-to-end: the reported incident now escalates instead of looping ──"
_INCIDENT_AUTHOR=$(resolve_rebase_author "" "crew/wa-worker/wa-aed6l" "")
_INCIDENT_ALIVE=$(author_is_alive "$_INCIDENT_AUTHOR")
eq "incident: resolved author is the branch's crew segment, not peter-wa" \
  "$_INCIDENT_AUTHOR" \
  "wa-worker"
eq "incident: an ephemeral wa-worker build with no live session named exactly 'wa-worker' reads as dead" \
  "$_INCIDENT_ALIVE" \
  "0"
_INCIDENT_ACTION=$(gate_behind_envelope_action "1" "$_INCIDENT_ALIVE")
eq "incident: 55 > 50 behind-envelope + dead author → circuit_break (not a silent re-queue)" \
  "$_INCIDENT_ACTION" \
  "circuit_break"
_INCIDENT_WRITE_STATUS=$(gate_rebase_attempt_advanced "1" "0")
eq "incident: a silently-failed counter write is caught as stuck (would have forced escalation even if behind-envelope hadn't already caught it)" \
  "$_INCIDENT_WRITE_STATUS" \
  "stuck"

# ga-tz0op NOTE: the 4 assertions above remain factually true in isolation —
# gate_behind_envelope_action("1","0") really does return circuit_break, and
# that pure function is untouched by ga-tz0op. But this composition no longer
# describes what the REAL dispatcher does end-to-end for THIS input. A bare
# pool-template REBASE_AUTHOR ("wa-worker", exactly this section's own probe)
# is now intercepted BEFORE gate_behind_envelope_action is ever called (see
# rebase_author_is_pool() and its call site) — the dispatcher returns the
# source bead to the pool instead of reaching this circuit-break at all.
# Section 12 below covers the corrected end-to-end behavior for this exact
# scenario; this section still documents the pure function's own contract in
# isolation and both remain true simultaneously.

# ── 6. Drift guard: all four functions must still be exported by the dispatcher ─
echo "── 6. drift guard: ga-6dp9 functions present in lib-only mode ──"
for _fn in resolve_rebase_author gate_behind_envelope_action gate_rebase_attempt_advanced; do
  type "$_fn" >/dev/null 2>&1 \
    && ok "$_fn present in lib-only mode" \
    || bad "$_fn MISSING from dispatcher lib-only export (drift!)"
done

# ── 7. gate-fix-1: AUTHOR (notify target) and REBASE_AUTHOR (liveness decision)
#    each get their OWN independent resolve_recycled_author() redirect ────────
# Gate review on the first ga-6dp9 submission (gate_run=ga-wisp-wejpxu) found
# that an earlier revision reassigned ONLY REBASE_AUTHOR, leaving $AUTHOR — the
# notify target used by every nudge/mail call in this block — pointed at a
# confirmed-dead recycled session even when the liveness decision correctly
# read "alive" via the redirect. Concretely: a worker submits under an
# ephemeral adhoc session (gate.submitted_by="digo-wa-adhoc-abc123"); by
# dispatch time that session exited but the durable role "digo-wa" has a fresh
# live session. resolve_recycled_author redirected the DECISION correctly, but
# the "author is live — bounce for manual rebase" nudge/mail was silently sent
# to the dead adhoc id, defeating the live-author escape hatch this whole
# block exists to provide. gate-recycled-session-author-fallback.selftest.sh
# (ga-pyzo) already proves resolve_recycled_author()'s pure behavior
# exhaustively (B1-B6) and its B7/B8 drift-guards independently caught this
# exact regression by literal wiring pattern — this section closes the gap
# the reviewer named specifically: this selftest never exercised the
# AUTHOR-vs-REBASE_AUTHOR split at all.
echo "── 7. gate-fix-1: AUTHOR notify-target redirect, independent of the REBASE_AUTHOR liveness decision ──"
if grep -qF 'REBASE_AUTHOR_ALIVE=$(author_is_alive "$REBASE_AUTHOR")' "$DISPATCHER"; then
  ok "rebase-path liveness DECISION keyed on REBASE_AUTHOR_ALIVE (bug 1 fix intact)"
else
  bad "REBASE_AUTHOR_ALIVE computation missing/renamed — bug 1 regressed?"
fi
if grep -qF '_RESOLVED_REBASE_AUTHOR=$(resolve_recycled_author "$REBASE_AUTHOR" "$AUTHOR_AGENT" "$REBASE_AUTHOR_ALIVE")' "$DISPATCHER"; then
  ok "REBASE_AUTHOR gets its own recycled-session redirect for the liveness decision"
else
  bad "REBASE_AUTHOR recycled-session redirect missing/renamed"
fi
# grep -F substring match would false-positive here: 'AUTHOR_ALIVE=$(author_is_alive
# "$AUTHOR")' is also a literal substring of the unrelated FAIL-path line
# 'FAIL_AUTHOR_ALIVE=$(author_is_alive "$AUTHOR")' (drop the "FAIL_" prefix) — the
# same collision that makes B8 in gate-recycled-session-author-fallback.selftest.sh
# vacuous for this exact pattern. Anchor on the line's own leading whitespace so
# only the bare (unprefixed) AUTHOR_ALIVE assignment counts.
if grep -qE '^[[:space:]]+AUTHOR_ALIVE=\$\(author_is_alive "\$AUTHOR"\)$' "$DISPATCHER"; then
  ok "AUTHOR's OWN liveness restored (ga-pyzo/ga-ipf6 original wiring, gate-fix-1)"
else
  bad 'AUTHOR_ALIVE=$(author_is_alive "$AUTHOR") missing — ga-pyzo/ga-ipf6 wiring not restored'
fi
if grep -qF '_RESOLVED_AUTHOR=$(resolve_recycled_author "$AUTHOR" "$AUTHOR_AGENT" "$AUTHOR_ALIVE")' "$DISPATCHER"; then
  ok "AUTHOR notify-target gets its own independent recycled-session redirect (the reviewer's blocking issue)"
else
  bad "AUTHOR notify-target redirect missing — gate review blocking issue regressed"
fi
echo "── 7b. rebase-path decision call sites keyed on REBASE_AUTHOR_ALIVE, not bare AUTHOR_ALIVE ──"
grep -qF 'gate_circuit_break_check "ahead_dead" "${REBASE_AHEAD:-}" "$REBASE_AUTHOR_ALIVE"' "$DISPATCHER" \
  && ok "ga-acb ahead_dead circuit-break keyed on REBASE_AUTHOR_ALIVE" \
  || bad "ga-acb ahead_dead circuit-break NOT keyed on REBASE_AUTHOR_ALIVE — regressed to notify-identity liveness?"
grep -qF 'gate_behind_envelope_action "$REBASE_BEHIND_EXCEEDED" "$REBASE_AUTHOR_ALIVE"' "$DISPATCHER" \
  && ok "ga-6dp9 behind-envelope action keyed on REBASE_AUTHOR_ALIVE" \
  || bad "ga-6dp9 behind-envelope action NOT keyed on REBASE_AUTHOR_ALIVE — bug 1/bug 2 regressed?"
grep -qF 'if [ "$REBASE_AUTHOR_ALIVE" = "1" ] && [ "$CONFLICT_KIND" = "merge" ]' "$DISPATCHER" \
  && ok "genuine-merge-conflict bounce keyed on REBASE_AUTHOR_ALIVE" \
  || bad "genuine-merge-conflict bounce NOT keyed on REBASE_AUTHOR_ALIVE — regressed to notify-identity liveness?"
grep -qF 'elif [ "$REBASE_AUTHOR_ALIVE" = "1" ] && [ "$CONFLICT_KIND" = "transient" ]' "$DISPATCHER" \
  && ok "transient-retry live-author branch keyed on REBASE_AUTHOR_ALIVE" \
  || bad "transient-retry live-author branch NOT keyed on REBASE_AUTHOR_ALIVE — regressed to notify-identity liveness?"
grep -qF 'gate_circuit_break_check "retry_dead" "" "$REBASE_AUTHOR_ALIVE"' "$DISPATCHER" \
  && ok "retry_dead circuit-break keyed on REBASE_AUTHOR_ALIVE" \
  || bad "retry_dead circuit-break NOT keyed on REBASE_AUTHOR_ALIVE — regressed to notify-identity liveness?"

# ── 8. gate-fix-2: bounce/retry-live branches notify REBASE_AUTHOR, not the
#    possibly-dead $AUTHOR ──────────────────────────────────────────────────
# Gate review on gate-fix-1 (gate_run=ga-wisp-bkb9q6) found that the 4 branches
# gated on REBASE_AUTHOR_ALIVE=1 (behind-envelope bounce, genuine-merge-conflict
# bounce, transient-retry-live-author, and its exhausted-retries escalation)
# decide "someone can fix this" via REBASE_AUTHOR_ALIVE but nudged the SEPARATE,
# possibly-dead $AUTHOR — which, unlike REBASE_AUTHOR, CAN fall through to a
# stale bead-assignee/owner (see resolve_rebase_author()'s docstring above).
# Concrete repro from the review: a Mayor-rescue marker with no
# gate.submitted_by; bead assignee 'peter-wa' has exited (AUTHOR='peter-wa',
# dead) but the branch's own crew segment 'oracle-wa' is live
# (REBASE_AUTHOR='oracle-wa', REBASE_AUTHOR_ALIVE=1) — a genuine conflict then
# correctly decides to bounce, but the old code nudged dead peter-wa, never
# telling live oracle-wa who could actually act.
#
# Extracts the rebase-handling block by its (verified unique) start/end anchor
# strings and asserts, WITHIN just that block: every session-nudge call
# targets $REBASE_AUTHOR, none target the bare $AUTHOR. A whole-file grep would
# false-positive on 2 unrelated $AUTHOR nudge call sites elsewhere in this
# dispatcher (Step 3 FAIL-path notify) that are out of scope for ga-6dp9.
echo "── 8. gate-fix-2: REBASE_AUTHOR_ALIVE-gated branches nudge REBASE_AUTHOR, not \$AUTHOR ──"
_REBASE_BLOCK=$(sed -n '/ga-ljbx: never-strand bounce/,/stale-base check passed/p' "$DISPATCHER")
if [ -z "$_REBASE_BLOCK" ]; then
  bad "could not extract the rebase-handling block — start/end anchor comments missing/renamed?"
else
  _NUDGE_AUTHOR_COUNT=$(printf '%s\n' "$_REBASE_BLOCK" | { grep -c 'session nudge "\$AUTHOR"' || true; })
  _NUDGE_REBASE_AUTHOR_COUNT=$(printf '%s\n' "$_REBASE_BLOCK" | { grep -c 'session nudge "\$REBASE_AUTHOR"' || true; })
  eq "no session-nudge call inside the rebase block targets the bare \$AUTHOR" \
    "$_NUDGE_AUTHOR_COUNT" \
    "0"
  # ga-kyxih: was 4 (bounce x2, transient-retry-live x2) until the transient-
  # retry-live "queued" call site was split in two (still/only $REBASE_AUTHOR
  # in both halves) so a merge-commit-tip branch gets an action-oriented
  # nudge instead of the generic "no action needed" — see section 10d below.
  # The count moved from 4 to 5; the invariant this test actually protects
  # (never the bare, possibly-dead $AUTHOR — asserted just above, count=0)
  # is unchanged.
  eq "all REBASE_AUTHOR_ALIVE-gated branches (bounce x2, transient-retry-live x2 now split into 2 sub-variants = 3) nudge \$REBASE_AUTHOR" \
    "$_NUDGE_REBASE_AUTHOR_COUNT" \
    "5"
fi

# ── 9. ga-g0v96: exile-after-N-attempts decouples the retry counter from the
#    tier-sinking label, captured push diagnostics replace fabricated causes,
#    and the retry state is mirrored onto the source bead ───────────────────
# BUG (ga-g0v96): stamping gate:exiled-tier5 on the VERY FIRST transient
# rebase failure sank the marker behind the ENTIRE healthy queue before its
# own "retry 1/3" had a chance to run — a busy gate could starve attempt 2
# for hours (observed: 4h44m, wa-b6uy3). Separately, "Auto-rebase push
# failed" discarded stderr+exit code entirely, and the retry-queue comment
# asserted a specific guessed mechanism ("likely a rebase-while-queued race,
# author may have force-pushed") as fact — proven chronologically IMPOSSIBLE
# in the real incident (push failed 2h before the cited force-push).
echo "── 9. ga-g0v96: exile-after-N-attempts, captured push diagnostics, bead-visible retry state ──"

echo "── 9a. gate_should_exile_tier5: pure decision, forgives ONE blip ──"
eq "attempt 1 < default threshold 2 → do not exile yet (forgive the first blip)" \
  "$(gate_should_exile_tier5 "1" "2")" \
  "0"
eq "attempt 2 == default threshold 2 → exile (repeated failure)" \
  "$(gate_should_exile_tier5 "2" "2")" \
  "1"
eq "attempt 3 > default threshold 2 → exile" \
  "$(gate_should_exile_tier5 "3" "2")" \
  "1"
eq "threshold=1 (GATE_EXILE_AFTER_ATTEMPTS=1) restores the OLD always-exile-on-attempt-1 behavior" \
  "$(gate_should_exile_tier5 "1" "1")" \
  "1"
eq "garbage attempt/threshold sanitize to defaults (1 < 2) → do not exile (fail toward the forgiving default, not a false exile)" \
  "$(gate_should_exile_tier5 "xx" "yy")" \
  "0"

echo "── 9b. read_rebase_attempt: widened regex recognizes the new counter label end-to-end (mocked bd) ──"
bd() {
  case " $* " in
    *" show "*) printf '%s' "$_RA_MOCK_JSON" ;;
    *) : ;;
  esac
  return 0
}
_RA_MOCK_JSON='[{"id":"ga-wisp-mock","labels":["gate-status:queued","gate:rebase-fail-count:1"]}]'
eq "attempt-1 failure (no tier5 label yet) still reads back as 1 via gate:rebase-fail-count" \
  "$(read_rebase_attempt "ga-wisp-mock")" \
  "1"
_RA_MOCK_JSON='[{"id":"ga-wisp-mock","labels":["gate-status:queued","gate:rebase-fail-count:2","gate:exiled-tier5:2"]}]'
eq "attempt-2 (exiled) reads back as 2 (both labels present, MAX taken, no double-count)" \
  "$(read_rebase_attempt "ga-wisp-mock")" \
  "2"
_RA_MOCK_JSON='[{"id":"ga-wisp-mock","labels":["gate-status:queued","gate:rebase-attempt:3"]}]'
eq "pre-ga-gpcx legacy label name (gate:rebase-attempt:N) still recognized" \
  "$(read_rebase_attempt "ga-wisp-mock")" \
  "3"
_RA_MOCK_JSON='[{"id":"ga-wisp-mock","labels":["gate-status:queued"]}]'
eq "no counter label present → 0" \
  "$(read_rebase_attempt "ga-wisp-mock")" \
  "0"
unset -f bd

echo "── 9c. drift-guard: AC3 — push stderr/exit-code captured, fabricated-cause phrase gone ──"
grep -qF 'AUTO_REBASE_PUSH_RC=$?' "$DISPATCHER" \
  && ok "push exit code is captured into AUTO_REBASE_PUSH_RC" \
  || bad "AUTO_REBASE_PUSH_RC capture missing — AC3 regressed?"
grep -qF '_PUSH_ERR_FILE' "$DISPATCHER" \
  && ok "push stderr is captured to a file instead of being discarded to /dev/null" \
  || bad "_PUSH_ERR_FILE capture missing — AC3 regressed?"
if grep -qE 'likely a rebase-while-queued race \(author \$REBASE_AUTHOR may have force-pushed' "$DISPATCHER"; then
  bad "the fabricated-mechanism phrase ('likely a rebase-while-queued race...') is STILL present — mila-wa proved this exact phrase chronologically impossible in the real incident (ga-g0v96)"
else
  ok "fabricated-mechanism phrase ('likely a rebase-while-queued race...') is gone"
fi
grep -qF 'cause not captured' "$DISPATCHER" \
  && ok "an uncaptured push failure is now labeled 'cause not captured' (hypothesis, not asserted fact)" \
  || bad "'cause not captured' fallback text missing"

echo "── 9d. drift-guard: AC4 — gate_should_exile_tier5 actually gates the write sites (not just defined) ──"
_EXILE_CALL_COUNT=$(grep -c 'gate_should_exile_tier5 "\$NEXT_ATTEMPT" "\$GATE_EXILE_AFTER_ATTEMPTS"' "$DISPATCHER" || true)
if [ "${_EXILE_CALL_COUNT:-0}" -ge 2 ]; then
  ok "gate_should_exile_tier5 is called at both retry sites (live-author + dead-author), count=$_EXILE_CALL_COUNT"
else
  bad "gate_should_exile_tier5 called fewer than 2 times (count=${_EXILE_CALL_COUNT:-0}) — a write site may still unconditionally exile"
fi
grep -qF 'GATE_EXILE_AFTER_ATTEMPTS="${GATE_EXILE_AFTER_ATTEMPTS:-2}"' "$DISPATCHER" \
  && ok "GATE_EXILE_AFTER_ATTEMPTS knob present, env-overridable, defaults to 2" \
  || bad "GATE_EXILE_AFTER_ATTEMPTS knob missing/renamed"

echo "── 9e. drift-guard: AC5 — retry state mirrored onto the SOURCE bead, not just the marker ──"
_BEAD_RETRY_LABEL_COUNT=$(grep -c 'gate:rebase-retry:' "$DISPATCHER" || true)
if [ "${_BEAD_RETRY_LABEL_COUNT:-0}" -ge 4 ]; then
  ok "gate:rebase-retry label referenced at add/remove sites for both retry paths (count=$_BEAD_RETRY_LABEL_COUNT)"
else
  bad "gate:rebase-retry label references fewer than expected (count=${_BEAD_RETRY_LABEL_COUNT:-0}) — AC5 bead-visibility may have regressed"
fi
grep -qF 'bd -C "$BEAD_CITY" label add    "$BEAD_ID" "gate:rebase-retry:$NEXT_ATTEMPT"' "$DISPATCHER" \
  && ok "retry state is written to \$BEAD_CITY/\$BEAD_ID (visible on the source bead), not only \$GC_CITY/\$MARKER_ID" \
  || bad "gate:rebase-retry is not written to the source bead — AC5 (visibility outside the marker) regressed"

# ── 10. ga-kyxih: merge-commit-tip branches route to `git merge`, not `git
#    rebase` — and the messaging tells the author what to do ─────────────────
# BUG (ga-kyxih): `git rebase` (used unconditionally, no --rebase-merges)
# linearizes/mishandles a branch whose OWN tip is itself a merge commit (e.g.
# the author already did a manual "merge origin/main" once). Two real
# incidents (ga-ffop9, ga-mmdm2, measured by the Mayor 2026-08-05) confirmed
# `git merge-tree` correctly predicts a clean 3-way merge while a literal
# `git rebase` still fails or misbehaves on such a branch — and the failure
# was mislabeled "transient" identically to a genuinely random push race, so a
# deterministic, retry-proof condition burned attempts before the author was
# ever told to act.
echo "── 10. ga-kyxih: merge-commit-tip branches route to git merge, not git rebase ──"

echo "── 10a. branch_has_merge_in_range: real git fixtures, not string matching ──"
_FIXTURE_REPO="$(mktemp -d "${TMPDIR:-/tmp}/gc-gate-mergetip-fixture.XXXXXX")"
git -C "$_FIXTURE_REPO" init -q -b main
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" commit -q --allow-empty -m "root"
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" branch linear-branch
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" checkout -q linear-branch
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" commit -q --allow-empty -m "linear commit 1"
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" commit -q --allow-empty -m "linear commit 2"
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" checkout -q main
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" commit -q --allow-empty -m "main-only commit"
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" checkout -q linear-branch
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" merge -q -m "merge main into linear-branch" main
# linear-branch's tip is NOW itself a merge commit — pin it under its own
# name for clarity, and keep a SEPARATE, genuinely-linear branch (off main,
# never merged into) as the negative case.
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" branch merge-tip-branch
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" checkout -q main
git -C "$_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" branch still-linear-branch main

# git_rig, as sourced from the dispatcher in lib-only mode, is UNDEFINED here
# (it's defined AFTER the GATE_DISPATCHER_LIB_ONLY early-return by design —
# see that guard's own comment above). Shim it to the fixture repo, mirroring
# the real wrapper's self-repo-rig branch (`git -C "$GIT_DIR_PATH" "$@"`) —
# same technique as the `bd()` mock in 9b above, but against a REAL git repo
# so parent-count detection is exercised for real, not string-matched.
git_rig() { git -C "$_FIXTURE_REPO" "$@"; }

eq "still-linear-branch (plain commits, no merge anywhere in range) → 0 (not a merge commit)" \
  "$(branch_has_merge_in_range "still-linear-branch" "main")" \
  "0"
eq "merge-tip-branch (the merge commit just created, AT the tip) → 1 (IS a merge commit)" \
  "$(branch_has_merge_in_range "merge-tip-branch" "main")" \
  "1"
eq "empty branch_ref → 0 (fail toward the existing, well-tested rebase path)" \
  "$(branch_has_merge_in_range "" "main")" \
  "0"
eq "empty upstream_ref → 0 (same fail-safe direction)" \
  "$(branch_has_merge_in_range "still-linear-branch" "")" \
  "0"
eq "unresolvable branch_ref → 0 (fail toward the existing rebase path, never toward the newer merge path on an ambiguous read)" \
  "$(branch_has_merge_in_range "refs/heads/does-not-exist-xyz" "main")" \
  "0"
# ga-sg1axd: the class of bug this rename fixes — a merge commit further BACK
# in the branch's own history, not at the tip (wa-q0crq's exact shape) — is
# covered in full by the dedicated gate-sg1axd-merge-in-range.selftest.sh;
# not duplicated here.

unset -f git_rig
rm -rf "$_FIXTURE_REPO"

echo "── 10b. drift-guard: both rebase-attempt sites route on BRANCH_HAS_MERGE_IN_RANGE before falling to git rebase ──"
# ga-hzhn6k: the routing condition at these two call sites now also ORs in
# FORCE_MERGE_REANCHOR (a branch too far ahead for the rebase envelope, but
# already merge-tree-proven clean, re-anchors via the SAME merge path) — so
# the literal condition text this drift-guard pins on gained a clause. Match
# the new text with -F (fixed string) rather than count a bare
# BRANCH_HAS_MERGE_IN_RANGE substring, which would also match unrelated
# occurrences elsewhere in the file (a different rebase-retry sweep) and
# could pass without ever actually exercising these two sites.
# ga-sg1axd: variable renamed from BRANCH_TIP_IS_MERGE_COMMIT — the old name
# asserted "tip", which stopped being true once the predicate started
# checking the whole upstream..branch interval.
_MERGE_ROUTE_COUNT=$(grep -cF 'if [ "$BRANCH_HAS_MERGE_IN_RANGE" = "1" ] || [ "$FORCE_MERGE_REANCHOR" = "1" ]; then' "$DISPATCHER" || true)
if [ "${_MERGE_ROUTE_COUNT:-0}" -ge 2 ]; then
  ok "BRANCH_HAS_MERGE_IN_RANGE||FORCE_MERGE_REANCHOR routing present at both rig-type call sites (count=$_MERGE_ROUTE_COUNT)"
else
  bad "BRANCH_HAS_MERGE_IN_RANGE||FORCE_MERGE_REANCHOR routing found fewer than 2 times (count=${_MERGE_ROUTE_COUNT:-0}) — one rig-type call site may be missing the fix"
fi
# ga-byfbd: the stderr redirect changed from 2>/dev/null to a captured temp
# file (DEFEITO 1 — the rebase's own stderr was the one call in this block
# still being discarded while push already captured its own) — the pin
# below tracks that new form. The underlying invariant this check protects
# (AC3: the plain-rebase elif branch, gated on the SAME condition, still
# exists and still fires for a linear branch) is unaffected by that change.
grep -qF 'elif git -C "$TMP_REBASE_WT" -c user.email="gate-dispatcher@gascity.local" -c user.name="Gate Dispatcher" rebase "origin/$DEFAULT_BRANCH" 2>"$_REBASE_ERR_FILE"; then' "$DISPATCHER" \
  && ok "the ORIGINAL rebase invocation is preserved as the elif fallback, now with captured stderr (AC3 non-regression: linear branches still rebase; ga-byfbd)" \
  || bad "original rebase invocation (as an elif fallback) not found — AC3 non-regression may be broken"
grep -qF 'BRANCH_HAS_MERGE_IN_RANGE=$(branch_has_merge_in_range "origin/$BRANCH" "origin/$DEFAULT_BRANCH")' "$DISPATCHER" \
  && ok "BRANCH_HAS_MERGE_IN_RANGE is computed once per sweep, over the whole upstream..branch interval (ga-sg1axd)" \
  || bad "BRANCH_HAS_MERGE_IN_RANGE computation call site missing/renamed"

echo "── 10c. drift-guard: AC2 — merge-commit-tip auto-fix path is logged distinctly from a real git-rebase failure ──"
# ga-hzhn6k: the two per-rig-type log lines now interpolate a shared
# _MERGE_NOT_REBASE_WHY reason string (computed once, so the log line and
# the marker comment always agree) instead of hardcoding the ga-kyxih
# wording inline at each call site. The distinctive wording itself is
# unchanged and still lives in the source, verbatim, in that assignment —
# check there instead of at the (now-parameterized) log call sites.
grep -qF '_MERGE_NOT_REBASE_WHY="ga-kyxih/ga-sg1axd: branch contains a merge commit not yet on $DEFAULT_BRANCH — rebase is not applicable"' "$DISPATCHER" \
  && ok "the ga-kyxih/ga-sg1axd has-merge-in-range reason text is still present verbatim (now shared via _MERGE_NOT_REBASE_WHY)" \
  || bad "ga-kyxih/ga-sg1axd has-merge-in-range reason text missing/reworded"
grep -qF 'log "  Auto-merge (${_MERGE_NOT_REBASE_WHY}): merging $DEFAULT_BRANCH into $BRANCH instead of rebasing ..."' "$DISPATCHER" \
  && ok "auto-merge path (container-rig) logs the shared reason string distinctly from a real git-rebase failure" \
  || bad "container-rig auto-merge log message missing/reworded"
grep -qF 'log "  Auto-merge (self-repo, ${_MERGE_NOT_REBASE_WHY}): merging $DEFAULT_BRANCH into $BRANCH instead of rebasing ..."' "$DISPATCHER" \
  && ok "auto-merge path (self-repo-rig) logs the shared reason string distinctly from a real git-rebase failure" \
  || bad "self-repo-rig auto-merge log message missing/reworded"
# ga-byfbd: this message's wording changed — the branch it lives in no
# longer just gives up on a real rebase failure, it now falls back to a
# merge attempt (DEFEITO 2, ported from do_merge_ff's ga-qukyp fallback), so
# "unexpected ... reported no conflicts" (implying nothing more will be
# tried) would now be an inaccurate comment. The AC2 property this check
# protects — distinguishable from the auto-merge-instead-of-rebase messages
# at 10c above — still holds: this wording is unique to the rebase-failed
# path and shares no text with 'Auto-merge (${_MERGE_NOT_REBASE_WHY})'.
grep -qF 'warn "  Auto-rebase git rebase command failed (merge-tree reported no conflicts) — trying merge fallback (ga-byfbd/ga-qukyp): ${AUTO_REBASE_SETUP_ERR:-<no stderr captured>}"' "$DISPATCHER" \
  && ok "the rebase-failed warning is still distinguishable from the auto-merge messages, now naming the merge fallback it leads into (ga-byfbd)" \
  || bad "rebase-failure warning text missing/unexpectedly reworded — AC2 distinction may have regressed"

echo "── 10d. drift-guard: AC4 — merge-commit-tip transient retries tell the author what to do, others keep 'no action needed' ──"
grep -qF "don't wait: run 'git merge origin/\$DEFAULT_BRANCH' into \$BRANCH yourself and push" "$DISPATCHER" \
  && ok "merge-commit-tip transient-retry nudge tells the author the deterministic fallback action" \
  || bad "merge-commit-tip transient-retry action-oriented nudge missing/reworded"
grep -qF 'No action needed unless this keeps retrying.' "$DISPATCHER" \
  && ok "the original 'no action needed' wording is PRESERVED for the non-merge-commit-tip (genuinely transient) case" \
  || bad "original 'no action needed' wording missing — non-merge-commit-tip transient retries may have lost their correct framing"

echo "── 10e. drift-guard: AC1/AC4 — genuine-conflict bounce (live + dead author) names the merge-not-rebase fix ──"
grep -qF "run 'git merge origin/\$DEFAULT_BRANCH' into \$BRANCH, resolve the conflict, and push" "$DISPATCHER" \
  && ok "live-author genuine-conflict bounce advises merge (not rebase) for a merge-commit-tip branch" \
  || bad "live-author genuine-conflict merge-not-rebase advice missing/reworded"
grep -qF "re-anchoring means 'git merge origin/\$DEFAULT_BRANCH' into \$BRANCH, not a rebase" "$DISPATCHER" \
  && ok "dead-author genuine-conflict marker comment advises merge (not rebase) for a merge-commit-tip branch" \
  || bad "dead-author genuine-conflict merge-not-rebase advice missing/reworded"

# ── 11. ga-gxbxu: rebase-liveness keyed on the branch's OWN commit author,
#     never the /gate-done SUBMITTER ───────────────────────────────────────
# BUG (ga-gxbxu): gate.submitted_by names who ran /gate-done — reliable for
# AUTHORIZATION/AUDIT (untouched by this fix: AUTHOR/AUTHOR_TRUSTED_SUBMIT
# still derive from it exactly as before) but WRONG for "is someone live who
# could be pushing this branch right now" whenever a THIRD party submits on
# someone else's already-pushed branch (a rescue/resubmission marker).
# Measured live: marker ga-ikk0i, gate.submitted_by=gastown__mayor (67-day
# uptime, functionally immortal), but all 5 of the branch's own commits were
# authored by gastown.dog-1 (already exited per normal dog doctrine: close
# bead, exit, pool recycles the slot). "Author alive" read permanently true
# off the wrong identity, so the branch waited forever for a push race that
# was never going to happen — Mayor was never going to push it. Fix: resolve
# the rebase-liveness identity from the branch's own git history FIRST
# (branch_tip_commit_author, new — mirrors branch_has_merge_in_range's git_rig
# usage above), falling back to the pre-existing trusted/crew/marker-author
# chain unchanged when git history is unavailable.
echo "── 11. ga-gxbxu: rebase-liveness keyed on the branch's OWN commit author, never the /gate-done SUBMITTER ──"

echo "── 11a. resolve_rebase_author: branch commit author (new 4th arg) OUTRANKS trusted submitter ──"
eq "commit author present → wins outright, even with a trusted submitter also present" \
  "$(resolve_rebase_author "gastown__mayor" "fix/ga-gxbxu" "" "gastown.dog-1")" \
  "gastown.dog-1"
eq "reproduces the live incident: resolved author is the actual committer, never the eternal-uptime submitter" \
  "$([ "$(resolve_rebase_author "gastown__mayor" "fix/ga-gxbxu" "" "gastown.dog-1")" != "gastown__mayor" ] && echo "excluded" || echo "leaked")" \
  "excluded"
eq "REGRESSION (acceptance criterion): commit author omitted (3-arg call) → unchanged pre-ga-gxbxu behavior, trusted submitter still wins — nothing was deleted, only reordered" \
  "$(resolve_rebase_author "gastown__mayor" "fix/ga-gxbxu" "")" \
  "gastown__mayor"
eq "commit author literal 'null' (unresolvable-ref artifact) treated as absent → falls to trusted submitter" \
  "$(resolve_rebase_author "gastown__mayor" "fix/ga-gxbxu" "" "null")" \
  "gastown__mayor"
eq "commit author empty, trusted also absent → falls through to crew branch segment exactly as ga-6dp9 established" \
  "$(resolve_rebase_author "" "crew/wa-worker/wa-aed6l" "" "")" \
  "wa-worker"
eq "commit author empty, no trusted, no crew → falls to marker author exactly as ga-6dp9 established" \
  "$(resolve_rebase_author "" "fix/ga-6dp9-desc" "some-dog" "")" \
  "some-dog"

echo "── 11b. branch_tip_commit_author: real git fixture, not string matching ──"
_AUTHOR_FIXTURE_REPO="$(mktemp -d "${TMPDIR:-/tmp}/gc-gate-commitauthor-fixture.XXXXXX")"
git -C "$_AUTHOR_FIXTURE_REPO" init -q -b main
git -C "$_AUTHOR_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" commit -q --allow-empty -m "root"
git -C "$_AUTHOR_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" branch dog-branch
git -C "$_AUTHOR_FIXTURE_REPO" -c user.email="t@t" -c user.name="t" checkout -q dog-branch
git -C "$_AUTHOR_FIXTURE_REPO" -c user.email="gastown.dog-1@gascity.local" -c user.name="gastown.dog-1" \
  commit -q --allow-empty -m "dog's own fix commit"

# git_rig, as sourced from the dispatcher in lib-only mode, is UNDEFINED here
# (same reasoning as section 10a above) — shim it to the fixture repo.
git_rig() { git -C "$_AUTHOR_FIXTURE_REPO" "$@"; }

eq "branch tip authored by gastown.dog-1 → echoes 'gastown.dog-1' (the real, git-verified committer)" \
  "$(branch_tip_commit_author "dog-branch")" \
  "gastown.dog-1"
eq "empty ref → '' (fail toward resolve_rebase_author's existing fallback chain, never a guess)" \
  "$(branch_tip_commit_author "")" \
  ""
eq "unresolvable ref → '' (same fail-safe direction)" \
  "$(branch_tip_commit_author "refs/heads/does-not-exist-xyz")" \
  ""

unset -f git_rig
rm -rf "$_AUTHOR_FIXTURE_REPO"

echo "── 11c. End-to-end: the exact reported incident (marker ga-ikk0i shape) now resolves off the real committer ──"
# "gastown.dog" (bare pool TEMPLATE, mirroring section 1's "wa-worker" probe)
# can never be any real session's exact alias — real dog slots are always
# numbered instances (gastown.dog-1, gastown.dog-2, ...) — so this
# reproduces "the specific dog that wrote these commits is no longer
# running" without depending on whatever dog-pool state happens to be live
# when this selftest runs (same technique, same reasoning as section 5's
# "wa-worker" probe above).
_GXBXU_AUTHOR=$(resolve_rebase_author "gastown__mayor" "fix/ga-gxbxu" "" "gastown.dog")
eq "incident: resolved rebase-liveness author is the real committer, not the immortal submitter" \
  "$_GXBXU_AUTHOR" \
  "gastown.dog"
eq "incident: reproduces that resolution never leaks the submitter's identity into the liveness decision" \
  "$([ "$_GXBXU_AUTHOR" != "gastown__mayor" ] && echo "excluded" || echo "leaked")" \
  "excluded"
_GXBXU_ALIVE=$(author_is_alive "$_GXBXU_AUTHOR")
eq "incident: the exited dog's bare pool-template alias reads as dead — no more infinite wait on the eternal Mayor session" \
  "$_GXBXU_ALIVE" \
  "0"

echo "── 11d. drift-guard: gate.submitted_by/AUTHOR_TRUSTED_SUBMIT untouched (still the audit/authorization identity), and the call site actually wires the new signal in ──"
# REGRESSION GUARD (acceptance criterion: "quando o DONO da branch está vivo,
# a supressão continua"): this fix does NOT touch REBASE_AUTHOR_ALIVE's own
# definition, nor any of the branches that key off it (sections 3, 7, and 7b
# above exercise those, unmodified by this change, and must still pass) — it
# only changes WHICH identity string can win the priority chain that feeds
# REBASE_AUTHOR. A live real author, however resolved, is still checked by
# the same author_is_alive() and still drives the same bounce/retry
# branches. A test that only proved "now it pushes" would pass equally if
# the safeguard were deleted outright; sections 3/7/7b continuing to pass
# unmodified, plus the "commit author omitted" non-regression case in 11a,
# together prove the safeguard is retargeted, not disabled.
grep -qF 'AUTHOR=$(printf '"'"'%s\n'"'"' "$VERIFY_JSON" | jq -r '"'"'if type=="array" then .[0] else . end | .metadata["gate.submitted_by"] // empty'"'"' 2>/dev/null || true)' "$DISPATCHER" \
  && ok "AUTHOR is still derived from gate.submitted_by metadata (audit/authorization identity, unchanged by ga-gxbxu)" \
  || bad "AUTHOR's gate.submitted_by derivation missing/reworded — this fix must NOT touch it"
grep -qF 'AUTHOR_TRUSTED_SUBMIT="$AUTHOR"' "$DISPATCHER" \
  && ok "AUTHOR_TRUSTED_SUBMIT snapshot still present, unchanged" \
  || bad "AUTHOR_TRUSTED_SUBMIT snapshot missing — ga-6dp9 wiring regressed"
grep -qF 'REBASE_BRANCH_COMMIT_AUTHOR=$(branch_tip_commit_author "$BRANCH_SHA")' "$DISPATCHER" \
  && ok "REBASE_BRANCH_COMMIT_AUTHOR computed from BRANCH_SHA (the already-hardened, already-resolved branch tip) before the call" \
  || bad "REBASE_BRANCH_COMMIT_AUTHOR computation missing/renamed"
grep -qF 'REBASE_AUTHOR=$(resolve_rebase_author "$AUTHOR_TRUSTED_SUBMIT" "$BRANCH" "$MARKER_AUTHOR" "$REBASE_BRANCH_COMMIT_AUTHOR")' "$DISPATCHER" \
  && ok "REBASE_AUTHOR call site passes the branch's own commit author as the new 4th argument — the fix is actually wired in, not just defined" \
  || bad "REBASE_AUTHOR call site not updated — the fix is defined but never wired in"

# ── 12. ga-it1of: REBASE_AUTHOR_ALIVE tries a rig-qualified crew-segment
#     candidate before giving up, closing a gap AUTHOR_AGENT cannot ─────────
# BUG (ga-it1of): two real incidents in one day (wa-qtwh3/marker ga-jvzpb:
# "CIRCUIT-BREAK (behind=117 > max=50, dead author)"; wa-si1vj/marker
# ga-c89o7: "Author session is gone — gate cannot self-heal") both declared
# the author dead while `gc session list` showed the real session (oracle-wa,
# digo-wa respectively) alive and responsive. Root cause, measured directly
# (NOT the bug report's own initial suspicion of a bare crew-segment lookup —
# that theory was wrong): both markers were created BY HAND by the Mayor
# (self_audit text on both confirms this, bypassing /gate-done — so
# AUTHOR_AGENT/gate.submitted_by_agent was never recorded, and the ga-pyzo
# recycled-session fallback above had nothing to try), AND on both branches
# `git log -1 --format=%an` on the tip commit — resolve_rebase_author()'s
# HIGHEST-priority candidate — was the STATIC git identity "athosmartins" on
# every single commit (verified directly against origin for both branches),
# not any agent's alias at all. That identity can never match a live session
# no matter how it is spelled, and resolve_rebase_author() never even reaches
# its own crew-segment fallback when commit_author is non-empty — so the old
# code had no further candidate to try and concluded dead. The fix adds ONE
# more fallback, independent of whatever resolve_rebase_author already
# committed to: the branch's own crew segment, qualified with the bead's rig
# suffix (oracle -> oracle-wa) — the same convention ga-z3i2p already shipped
# for Step 5a's park-notify cascade in quality-gate-guard.sh.
echo "── 12. ga-it1of: crew-segment liveness fallback closes the hand-made-marker gap ──"

for _fn in branch_crew_segment rig_qualify_candidate; do
  type "$_fn" >/dev/null 2>&1 \
    || { echo "FATAL: $_fn not defined by dispatcher (ga-it1of fix missing?)"; exit 1; }
done

echo "── 12a. branch_crew_segment: pure extraction, no live IO ──"
eq "crew/oracle/wa-qtwh3 (the real wa-qtwh3 incident branch) → oracle" \
  "$(branch_crew_segment "crew/oracle/wa-qtwh3")" \
  "oracle"
eq "crew/digo/wa-si1vj (the real wa-si1vj incident branch) → digo" \
  "$(branch_crew_segment "crew/digo/wa-si1vj")" \
  "digo"
eq "non-crew branch (dog fix/* convention) → empty, no segment to extract" \
  "$(branch_crew_segment "fix/ga-it1of-gate-author-liveness")" \
  ""
eq "empty branch → empty" \
  "$(branch_crew_segment "")" \
  ""

echo "── 12b. rig_qualify_candidate: bead-id-prefix-derived suffix, mirrors ga-z3i2p's shipped convention ──"
eq "oracle + wa-qtwh3 (real incident bead) → oracle-wa" \
  "$(rig_qualify_candidate "oracle" "wa-qtwh3")" \
  "oracle-wa"
eq "digo + wa-si1vj (real incident bead) → digo-wa" \
  "$(rig_qualify_candidate "digo" "wa-si1vj")" \
  "digo-wa"
eq "already-qualified bare identity → empty (never double-qualify to oracle-wa-wa)" \
  "$(rig_qualify_candidate "oracle-wa" "wa-qtwh3")" \
  ""
eq "HQ/gascity bead prefix (ga-) → empty, no verified rig-suffix convention to guess" \
  "$(rig_qualify_candidate "gastown.dog-1" "ga-it1of")" \
  ""
eq "empty bare identity → empty (nothing to qualify)" \
  "$(rig_qualify_candidate "" "wa-qtwh3")" \
  ""
eq "bead id with no '-' at all → empty (no real prefix to read, not a false qualify)" \
  "$(rig_qualify_candidate "oracle" "nodash")" \
  ""
eq "ps-rig bead → batista-ps (the convention generalizes beyond wa)" \
  "$(rig_qualify_candidate "batista" "ps-abc12")" \
  "batista-ps"

echo "── 12c. End-to-end: the exact wa-qtwh3 incident shape now finds a live candidate the old code never tried ──"
# Reproduces the real incident's resolve_rebase_author() inputs: no trusted
# submitter (hand-made marker, no gate.submitted_by), branch crew/oracle/...,
# no marker self-declared author consulted (commit_author wins outright), and
# commit_author = "athosmartins" (the measured real value on both incident
# branches — see the section-12 header comment).
_IT1OF_AUTHOR=$(resolve_rebase_author "" "crew/oracle/wa-qtwh3" "" "athosmartins")
eq "resolve_rebase_author picks the branch's own (mis-attributed) commit author, exactly as production did" \
  "$_IT1OF_AUTHOR" \
  "athosmartins"
_IT1OF_ALIVE=$(author_is_alive "$_IT1OF_AUTHOR")
eq "the static git identity 'athosmartins' is not any agent's alias → reads as dead (the OLD code stopped here and circuit-broke)" \
  "$_IT1OF_ALIVE" \
  "0"
# THE FIX: derive the crew-qualified candidate independently of REBASE_AUTHOR
# and check IT too, before giving up.
_IT1OF_CREW_CANDIDATE=$(rig_qualify_candidate "$(branch_crew_segment "crew/oracle/wa-qtwh3")" "wa-qtwh3")
eq "the fix's independently-derived candidate is oracle-wa — the SAME alias 'gc session list' showed alive in the real incident" \
  "$_IT1OF_CREW_CANDIDATE" \
  "oracle-wa"
# Live author_is_alive call against a real, persistent named-crew alias — same
# established technique as gate-recycled-session-author-fallback.selftest.sh's
# PART B (line ~194, "batista-wa" asserted alive directly against the live
# session roster). oracle-wa is itself one of this city's persistent named
# crew members (same class as batista-wa), so this is the same bet that
# selftest already makes, not a new one.
_IT1OF_CREW_ALIVE=$(author_is_alive "$_IT1OF_CREW_CANDIDATE")
eq "oracle-wa (a persistent named crew member) reads alive — the fix's candidate succeeds where the old code's only candidate failed" \
  "$_IT1OF_CREW_ALIVE" \
  "1"

echo "── 12d. drift guard: the crew-segment fallback is actually WIRED into the REBASE_AUTHOR_ALIVE cascade, not just defined ──"
grep -qF '_REBASE_CREW_CANDIDATE=$(rig_qualify_candidate "$(branch_crew_segment "$BRANCH")" "$BEAD_ID")' "$DISPATCHER" \
  && ok "the call site derives the crew-qualified candidate from \$BRANCH/\$BEAD_ID" \
  || bad "crew-qualified candidate derivation missing/renamed at the call site — fix defined but not wired in"
grep -qF 'if [ "$REBASE_AUTHOR_ALIVE" != "1" ]; then' "$DISPATCHER" \
  && ok "the fallback only fires when REBASE_AUTHOR is still dead after the ga-pyzo recycled-session check" \
  || bad "REBASE_AUTHOR_ALIVE guard missing/renamed — fallback may fire unconditionally or not at all"
grep -qF 'REBASE_AUTHOR="$_REBASE_CREW_CANDIDATE"' "$DISPATCHER" \
  && ok "a live crew-qualified candidate actually redirects REBASE_AUTHOR (not just logged)" \
  || bad "REBASE_AUTHOR redirect assignment missing — candidate found but never used"
grep -qF 'REBASE_AUTHOR_ALIVE=1' "$DISPATCHER" \
  && ok "a live crew-qualified candidate actually flips REBASE_AUTHOR_ALIVE (the circuit-break/escalation gate variable itself)" \
  || bad "REBASE_AUTHOR_ALIVE=1 redirect missing — candidate found but the decision variable never updated"

echo "── 12e. drift guard: AC3 — escalation messages state which candidates were checked ──"
grep -qF 'REBASE_LIVENESS_TRACE="$REBASE_AUTHOR:$([ "$REBASE_AUTHOR_ALIVE" = "1" ] && printf alive || printf dead)"' "$DISPATCHER" \
  && ok "REBASE_LIVENESS_TRACE is initialized from the first (commit-author-derived) candidate" \
  || bad "REBASE_LIVENESS_TRACE initialization missing/renamed"
_TRACE_MSG_COUNT=$(grep -c 'ga-it1of liveness check: ${REBASE_LIVENESS_TRACE:-none}\|Liveness candidates checked (ga-it1of): ${REBASE_LIVENESS_TRACE:-none}' "$DISPATCHER" || true)
if [ "${_TRACE_MSG_COUNT:-0}" -ge 6 ]; then
  ok "the candidate trace is interpolated into the escalation messages (ahead_dead, behind_dead, genuine-conflict, retry_dead — comment+mail pairs), count=$_TRACE_MSG_COUNT"
else
  bad "candidate trace interpolated into fewer than expected escalation messages (count=${_TRACE_MSG_COUNT:-0}) — AC3 may be incomplete"
fi

# ── 13. ga-tz0op: pool/ephemeral REBASE_AUTHOR is never asked "is this EXACT
#     instance alive" — routed back to the pool instead of circuit-broken ────
# BUG (ga-tz0op): a virtual Pilot slot label (wa-worker-1, pure concurrency
# accounting, never a real session identity), a bare pool template
# (wa-worker, no live session's session_name/name/alias/id/agent_name is ever
# just the template — real instances are always suffixed) or an
# already-recycled pool instance (wa-worker-<hash>, exited normally on
# delivery) can NEVER match a live session by design. author_is_alive() on
# any of these always answers 0 — not because the pool lacks capacity, but
# because "is this exact string alive" is the wrong question for an
# ephemeral identity class. Measured live: wa-nxwqw/marker ga-wu1f0,
# REBASE_AUTHOR="wa-worker-1", 2 real wa-worker sessions active, still
# circuit-broke as "no live author". Distinct root cause from ga-it1of (the
# CREW case: a real, persistent, named session resolved via the wrong short
# alias) — there IS no "right alias" to find for a pool identity; the
# question itself is the wrong category. Fix: rebase_author_is_pool() reuses
# gate_fail_assignee_action()'s existing pool/ephemeral case pattern (minus
# the empty-string arm — see that function's own header for why '' stays
# out) to short-circuit the ahead_dead/behind_dead/conflict decisions and
# return the source bead to its rig's generic pool instead.
echo "── 13. ga-tz0op: pool/ephemeral rebase-liveness authors routed to the pool, never circuit-broken as dead ──"

echo "── 13a. rebase_author_is_pool: pure truth table ──"
for _author in mayor gastown.mayor gastown__mayor gastown.dog gastown.dog-1 gastown.dog-gao05od dog-gaohnim wa-worker wa-worker-1 wa-worker-adhoc-e346188199 ps-worker ps-worker-3; do
  eq "'$_author' classifies as pool/ephemeral (1)" \
    "$(rebase_author_is_pool "$_author")" \
    "1"
done
eq "a real named crew alias ('oracle-wa') is NOT pool (0) — this fix must never swallow a genuine crew author" \
  "$(rebase_author_is_pool "oracle-wa")" \
  "0"
eq "another real named crew alias ('digo-wa') is NOT pool (0)" \
  "$(rebase_author_is_pool "digo-wa")" \
  "0"
eq "empty author is deliberately NOT pool (0) — resolve_rebase_author()'s own unresolvable-author fail-safe (circuit-break toward needs-human) is untouched by this fix, a different bug class" \
  "$(rebase_author_is_pool "")" \
  "0"

echo "── 13b. AC4: the exact reported incident shape (virtual slot, bare template, recycled instance) ──"
eq "AC4 shape 1: virtual Pilot slot label 'wa-worker-1' (the literal ga-wu1f0 incident value) classifies as pool" \
  "$(rebase_author_is_pool "wa-worker-1")" \
  "1"
eq "AC4 shape 2: bare pool template 'wa-worker' (no session ever matches just the template) classifies as pool" \
  "$(rebase_author_is_pool "wa-worker")" \
  "1"
eq "AC4 shape 3: a recycled pool instance 'wa-worker-gadnuds' (already exited normally) classifies as pool" \
  "$(rebase_author_is_pool "wa-worker-gadnuds")" \
  "1"
# AC1: none of these shapes are asked "is this exact instance alive" via the
# individually-keyed liveness question — author_is_alive() itself is
# untouched (still correctly answers 0 for all three, confirming the
# dispatcher's early pool-intercept is what changes, not the liveness
# predicate itself).
#
# ga-yvb2kh: author_is_alive() is not pure — it calls the REAL, live
# `gc session list --json` (see its definition above) — so this assertion is
# only deterministic when stubbed. Unstubbed, it depends on whatever
# sessions happen to be running in the live city at test time: a genuinely
# live pool slot's name/alias/agent_name CAN legitimately be the literal
# string 'wa-worker-1' (Pilot's own numbered-slot convention), which flips
# the result to 1 and fails this assertion — not a code regression, a
# non-hermetic test tripping on real environment state. Stub `gc` the same
# way 14b does below, scoped to this one call only.
gc() {
  if [ "$1" = "--city" ] && [ "$3" = "session" ] && [ "$4" = "list" ]; then
    printf '{"sessions":[]}'
    return 0
  fi
  return 1
}
# ga-7vhjr3m: author_is_alive reads through the cache shim (a separate bash process): scope a stub shim answering "no sessions" to this one call too
_GSL_SHIM_SAVED="${GATE_SESSION_LIST_SHIM-__unset__}"
GATE_SESSION_LIST_SHIM="$(mktemp "${TMPDIR:-/tmp}/gsl-shim.XXXXXX")"
printf '%s\n' '#!/bin/bash' "printf '{\"sessions\":[]}'" > "$GATE_SESSION_LIST_SHIM"
eq "AC1: author_is_alive() itself is unchanged — still 0 for the virtual slot label when no live session matches it (proves the FIX is the early intercept, not a liveness-predicate change)" \
  "$(author_is_alive "wa-worker-1")" \
  "0"
unset -f gc
rm -f "$GATE_SESSION_LIST_SHIM"; if [ "$_GSL_SHIM_SAVED" = "__unset__" ]; then unset GATE_SESSION_LIST_SHIM; else GATE_SESSION_LIST_SHIM="$_GSL_SHIM_SAVED"; fi

echo "── 13c. drift-guard: the pool intercept is wired in AND positioned before every circuit-break/bounce decision ──"
grep -qF 'REBASE_AUTHOR_IS_POOL=$(rebase_author_is_pool "$REBASE_AUTHOR")' "$DISPATCHER" \
  && ok "REBASE_AUTHOR_IS_POOL is actually computed at the call site (fix wired in, not just defined)" \
  || bad "REBASE_AUTHOR_IS_POOL computation missing — rebase_author_is_pool() defined but never called"
grep -qF 'if [ "$REBASE_AUTHOR_IS_POOL" = "1" ] && [ "$CONFLICT_KIND" != "transient" ]; then' "$DISPATCHER" \
  && ok "dispatcher branches on REBASE_AUTHOR_IS_POOL (narrowed by ga-pgxs78 to exclude CONFLICT_KIND=transient — see 13f below)" \
  || bad "REBASE_AUTHOR_IS_POOL branch missing or narrowed differently than expected"

_POOL_INTERCEPT_LN=$(grep -n 'REBASE_AUTHOR_IS_POOL=\$(rebase_author_is_pool "\$REBASE_AUTHOR")' "$DISPATCHER" | head -1 | cut -d: -f1)
_AHEAD_DEAD_LN=$(grep -n '_ACB_AHEAD=\$(gate_circuit_break_check "ahead_dead"' "$DISPATCHER" | head -1 | cut -d: -f1)
_BEHIND_ACTION_LN=$(grep -n '_BEHIND_ACTION=\$(gate_behind_envelope_action' "$DISPATCHER" | head -1 | cut -d: -f1)
if [ -n "$_POOL_INTERCEPT_LN" ] && [ -n "$_AHEAD_DEAD_LN" ] && [ "$_POOL_INTERCEPT_LN" -lt "$_AHEAD_DEAD_LN" ]; then
  ok "AC1: pool intercept (line $_POOL_INTERCEPT_LN) runs BEFORE the ahead_dead circuit-break (line $_AHEAD_DEAD_LN) — never reaches that decision for a pool author"
else
  bad "pool intercept is not positioned before the ahead_dead circuit-break (intercept=$_POOL_INTERCEPT_LN ahead_dead=$_AHEAD_DEAD_LN)"
fi
if [ -n "$_POOL_INTERCEPT_LN" ] && [ -n "$_BEHIND_ACTION_LN" ] && [ "$_POOL_INTERCEPT_LN" -lt "$_BEHIND_ACTION_LN" ]; then
  ok "AC1: pool intercept (line $_POOL_INTERCEPT_LN) runs BEFORE gate_behind_envelope_action (line $_BEHIND_ACTION_LN) — never reaches that decision for a pool author"
else
  bad "pool intercept is not positioned before gate_behind_envelope_action (intercept=$_POOL_INTERCEPT_LN behind=$_BEHIND_ACTION_LN)"
fi

echo "── 13d. AC2/AC3: the pool branch routes via default_pool_route_for_rig and never reuses the collapsing 'dead author'/'no live author' phrasing ──"
_POOL_BLOCK=$(sed -n '/ga-tz0op: REBASE_AUTHOR resolved to a pool\/ephemeral identity/,/Read current rebase-attempt counter from the marker labels/p' "$DISPATCHER")
if [ -z "$_POOL_BLOCK" ]; then
  bad "could not extract the ga-tz0op pool-intercept block — start/end anchor comments missing/renamed?"
else
  if printf '%s\n' "$_POOL_BLOCK" | grep -F 'gate_fail_restore_route "$BEAD_CITY" "$RIG_LIST_JSON"' >/dev/null; then
    ok "AC2: pool branch routes the source bead via gate_fail_restore_route, from the bead's own home store (same mechanism as the FAIL-path pool-return, ga-f54ui/ga-u679x2)"
  else
    bad "AC2: pool branch does not call gate_fail_restore_route with \$BEAD_CITY — bead may not become self-serve-visible, or regressed back to \$RIG (ga-u679x2)"
  fi
  if printf '%s\n' "$_POOL_BLOCK" | grep -F 'default_pool_route_for_rig "${RIG:-}"' >/dev/null; then
    bad "AC2: pool branch still computes the restore route from \$RIG (the CODE rig) directly — ga-u679x2 regression"
  else
    ok "AC2: pool branch no longer derives the restore route from \$RIG directly (ga-u679x2)"
  fi
  if printf '%s\n' "$_POOL_BLOCK" | grep -F 'bd -C "$BEAD_CITY" assign       "$BEAD_ID" ""' >/dev/null; then
    ok "AC2: pool branch clears the source bead's assignee so a fresh worker can claim it"
  else
    bad "AC2: pool branch does not clear the source bead assignee"
  fi
  _DEAD_AUTHOR_HITS=$(printf '%s\n' "$_POOL_BLOCK" | { grep -c 'dead author' || true; })
  eq "AC3: the pool-intercept block never uses the literal phrase 'dead author' (would collapse pool-origin into the same wording as a genuinely dead named author)" \
    "$_DEAD_AUTHOR_HITS" \
    "0"
  _NO_LIVE_AUTHOR_HITS=$(printf '%s\n' "$_POOL_BLOCK" | { grep -c 'no live author' || true; })
  eq "AC3: the pool-intercept block never uses the literal phrase 'no live author' (same collapsing wording used by the ahead_dead/behind_dead circuit-breaks)" \
    "$_NO_LIVE_AUTHOR_HITS" \
    "0"
  _POOL_PHRASE_HITS=$(printf '%s\n' "$_POOL_BLOCK" | { grep -c 'pool/ephemeral identity' || true; })
  if [ "${_POOL_PHRASE_HITS:-0}" -ge 1 ]; then
    ok "AC3: the pool-intercept block names its own distinct category ('pool/ephemeral identity') instead"
  else
    bad "AC3: the pool-intercept block does not name a distinct category for this identity class"
  fi
fi

echo "── 13e. non-regression: named crew authors still take the EXISTING ahead_dead/behind_dead/bounce paths, untouched ──"
eq "a real crew author ('oracle-wa') is not pool — REBASE_AUTHOR_ALIVE still drives the pre-existing circuit-break/bounce decisions exactly as before ga-tz0op" \
  "$(rebase_author_is_pool "oracle-wa")" \
  "0"
eq "gate_behind_envelope_action is UNCHANGED for a genuinely dead named author (rebase_author_is_pool only adds an earlier intercept, never edits this pure function)" \
  "$(gate_behind_envelope_action "1" "0")" \
  "circuit_break"

echo "── 13f. ga-pgxs78: the pool intercept must NOT swallow a TRANSIENT failure — that population already has a faster, tested retry/circuit-break path a few hundred lines below (queued retry -> retry_dead circuit-break) ──"
# ga-pgxs78 (2026-09-12): two real markers (ga-is6hxl, ga-3y7rxw) hit
# rebase_content_verdict()="unknown" (an explicit could-not-verify third
# state, NEVER a confirmed "no") on branches later proven perfectly healthy.
# Because this check used to fire on authorship ALONE, and every
# whatsapp_automation branch author is pool/ephemeral, the failure being
# TRANSIENT (not a genuine conflict) made no difference — both got bounced
# straight to gate-status:needs-rebase (TERMINAL, Step 0b never re-selects
# it, per test 13c above). Both real incidents needed a HUMAN (Mayor) to
# manually re-anchor. Fix: exclude CONFLICT_KIND="transient" from this
# intercept so that population falls through to the existing dead-author
# transient-retry machinery instead — which already exists precisely BECAUSE
# rebase_author_is_pool()'s own population can never satisfy
# author_is_alive() (13b/AC1 above).
#
# Extract the REAL if-line from the dispatcher (never hand-copy it — a
# hand-copied string could silently drift from the actual guarded code) and
# eval it under controlled env vars, same discipline as 13c/13d above.
_TZ0OP_IF_LINE=$(grep -oE 'if \[ "\$REBASE_AUTHOR_IS_POOL" = "1" \].*then' "$DISPATCHER" | head -1)
if [ -z "$_TZ0OP_IF_LINE" ]; then
  bad "ga-pgxs78: could not extract the pool-intercept if-line for dynamic verification (pattern renamed?)"
else
  _CK_MERGE=$(REBASE_AUTHOR_IS_POOL=1 CONFLICT_KIND=merge sh -c "$_TZ0OP_IF_LINE echo intercepted; else echo fell_through; fi")
  eq "ga-pgxs78: pool author + GENUINE conflict (CONFLICT_KIND=merge) still takes the pool-return path — the narrowing is one-sided, not a blanket disable" \
    "$_CK_MERGE" \
    "intercepted"
  _CK_TRANSIENT=$(REBASE_AUTHOR_IS_POOL=1 CONFLICT_KIND=transient sh -c "$_TZ0OP_IF_LINE echo intercepted; else echo fell_through; fi")
  eq "ga-pgxs78: pool author + TRANSIENT failure (CONFLICT_KIND=transient) now falls through instead of bouncing to needs-rebase" \
    "$_CK_TRANSIENT" \
    "fell_through"
  _CK_LEGACY=$(REBASE_AUTHOR_IS_POOL=1 CONFLICT_KIND= sh -c "$_TZ0OP_IF_LINE echo intercepted; else echo fell_through; fi")
  eq "ga-pgxs78: pool author + legacy/unset CONFLICT_KIND (empty string) is UNAFFECTED by the narrowing — only the transient case was ever misrouted" \
    "$_CK_LEGACY" \
    "intercepted"
  _CK_NOTPOOL=$(REBASE_AUTHOR_IS_POOL=0 CONFLICT_KIND=transient sh -c "$_TZ0OP_IF_LINE echo intercepted; else echo fell_through; fi")
  eq "ga-pgxs78: a non-pool author + transient was ALREADY falling through before this fix (never reached this intercept) — unaffected" \
    "$_CK_NOTPOOL" \
    "fell_through"
fi

# The fallthrough destination must actually exist, be BELOW this intercept,
# and be the specific dead-author transient-retry branch (not some other
# unrelated path) — a drift-guard against the fix's real payoff silently
# disappearing in a future refactor.
_TZ0OP_LN=$(grep -n 'if \[ "\$REBASE_AUTHOR_IS_POOL" = "1" \] && \[ "\$CONFLICT_KIND" != "transient" \]; then' "$DISPATCHER" | head -1 | cut -d: -f1)
_DEAD_TRANSIENT_LN=$(grep -n 'Dead/empty author + TRANSIENT auto-rebase failure' "$DISPATCHER" | head -1 | cut -d: -f1)
if [ -n "$_TZ0OP_LN" ] && [ -n "$_DEAD_TRANSIENT_LN" ] && [ "$_TZ0OP_LN" -lt "$_DEAD_TRANSIENT_LN" ]; then
  ok "ga-pgxs78: the narrowed pool intercept (line $_TZ0OP_LN) sits BEFORE the dead-author transient-retry branch (line $_DEAD_TRANSIENT_LN) it falls through to"
else
  bad "ga-pgxs78: fallthrough destination missing or out of order (intercept=$_TZ0OP_LN dead-transient-retry=$_DEAD_TRANSIENT_LN) — excluding transient here would strand it instead of routing it somewhere better"
fi
if [ -n "$_DEAD_TRANSIENT_LN" ]; then
  # ga-a6etc2 (gate round 1): the excerpt used to be a fixed 40 lines below the marker.
  # That window was already 1 line from being too small (the requeue sat 39 lines down),
  # so ANY comment or guard added inside the branch — the stuck-counter flag, the rc
  # capture — pushed the call out of it and this guard failed for a reason unrelated to
  # what it protects. Bound the excerpt by the branch itself instead: it ends where the
  # NEXT branch (the ga-acb retry_dead circuit-break) begins. Independent of comment
  # length, and stricter in the other direction (it can never match a `queued` write
  # that belongs to an unrelated later branch). If that anchor is ever renamed the
  # excerpt falls back to a generous fixed window rather than silently going empty.
  _ACB_LN=$(awk -v m="$_DEAD_TRANSIENT_LN" 'NR > m && /ga-acb: retry_dead circuit-break/ { print NR; exit }' "$DISPATCHER")
  [ -n "$_ACB_LN" ] || _ACB_LN=$((_DEAD_TRANSIENT_LN + 120))
  _FALLTHROUGH_EXCERPT=$(sed -n "${_DEAD_TRANSIENT_LN},${_ACB_LN}p" "$DISPATCHER")
  # ga-a6etc2: the requeue is now written as gate_requeue_respecting_external
  # (compare-before-write; it calls set_gate_status ... queued itself unless an
  # external transition landed mid-sweep). Same wiring, same payoff — accept the
  # raw call OR the wrapper, but ONLY with "queued" as the target: a wrapper call
  # to any other status would still be a different (slower) retry path.
  if printf '%s\n' "$_FALLTHROUGH_EXCERPT" | grep -E 'set_gate_status "\$MARKER_ID" "queued"|gate_requeue_respecting_external "\$MARKER_ID" "queued"' >/dev/null; then
    ok "ga-pgxs78: the fallthrough destination retries via gate-status:queued (the dispatcher's OWN fast Step 0b selection), not a slower cross-daemon path"
  else
    bad "ga-pgxs78: expected gate-status:queued retry wiring not found inside the dead-author transient-retry branch (marker line $_DEAD_TRANSIENT_LN .. $_ACB_LN) — the payoff (faster retry) may have moved or disappeared"
  fi
fi

echo "── 13g. ga-i19942/ga-3bp42c: a bead returned to the pool by the ga-tz0op block must NOT keep gate:queued OR gate:reviewing (executes the REAL shipped block against a stateful bd stub) ──"
# BUG (ga-i19942): the pool probe (`bd ready ... --exclude-label gate:queued`)
# and the Pilot's ingate filter hide any bead wearing gate:queued. The ga-tz0op
# pool-return cleared assignee + story:in-flight and wrote gc.routed_to but
# never removed gate:queued, so the bead came back to the pool invisible
# (measured 25/09: wa-gqkpz 71min, wa-wqn2v 43min). The ga-39l9z2 and FAIL
# pool-returns already dropped it; this sibling did not.
#
# BUG (ga-3bp42c): the same probe/Pilot exact-match veto list (see
# scripts/pool-probe-vetoes.sh POOL_VETO_EXACT_DOG/WA) ALSO includes
# gate:reviewing — the ga-i19942 fix above dropped only gate:queued, so a
# bead that entered this block still wearing gate:reviewing stayed invisible
# even after gate:queued was cleared (measured on wa-13be2, 2h20 invisible).
#
# The block is extracted from the dispatcher by its own anchor comments (never
# hand-copied, same discipline as 13d/13f) and EXECUTED, so this asserts on what
# the bead ends up looking like, not on what the source text says. All bd
# state lives in FILES: a stub that logged from inside $(...) would lose its
# log with the subshell and every "nothing happened" assertion would pass empty.
_TZ0OP_EXEC_BLOCK=$(sed -n '/ga-tz0op: REBASE_AUTHOR resolved to a pool\/ephemeral identity/,/Read current rebase-attempt counter from the marker labels/p' "$DISPATCHER")
_T13G="$(mktemp -d "${TMPDIR:-/tmp}/gc-gate-tz0op-queued.XXXXXX")"
[ -n "$_T13G" ] && [ -d "$_T13G" ] || { echo "FATAL: could not create 13g scratch dir"; exit 1; }

# _tz0op_run <scenario-flags...> — resets the bead to the incident shape, runs
# the real block in a subshell, leaves the resulting state under $_T13G.
#   ASSIGN_REFUSED=1    bd assign "" is a no-op (a different actor holds the bead)
#   STICKY_QUEUED=1     bd label remove gate:queued is a silent no-op (write lost)
#   STICKY_REVIEWING=1  bd label remove gate:reviewing is a silent no-op (write lost)
#   SHOW_FAIL=1         bd show --json fails outright (read-back impossible)
#   NO_QUEUED=1         the bead did not carry gate:queued OR gate:reviewing to begin with
_tz0op_run() {
  rm -f "$_T13G"/calls.log "$_T13G"/comments.log "$_T13G"/labels "$_T13G"/assignee "$_T13G"/routed_to "$_T13G"/qg.log
  if [ "${NO_QUEUED:-0}" = "1" ]; then
    printf '%s\n' "story:in-flight" "ctx:ready" > "$_T13G/labels"
  else
    printf '%s\n' "story:in-flight" "gate:queued" "gate:reviewing" "ctx:ready" > "$_T13G/labels"
  fi
  printf '%s' "wa-worker-adhoc-dead1" > "$_T13G/assignee"
  : > "$_T13G/routed_to"; : > "$_T13G/calls.log"; : > "$_T13G/comments.log"
  (
    export ASSIGN_REFUSED="${ASSIGN_REFUSED:-0}" STICKY_QUEUED="${STICKY_QUEUED:-0}" STICKY_REVIEWING="${STICKY_REVIEWING:-0}" SHOW_FAIL="${SHOW_FAIL:-0}"
    set_gate_status() { :; }
    gate_marker_status_ensure() { echo ok; }
    gate_fail_restore_route() { echo "wa-worker"; }
    bd() {
      shift 2   # drop: -C <city>
      printf '%s\n' "$*" >> "$_T13G/calls.log"
      case "$1" in
        label)
          if [ "$2" = "add" ]; then printf '%s\n' "$4" >> "$_T13G/labels"
          elif [ "$2" = "remove" ]; then
            if { [ "${STICKY_QUEUED:-0}" = "1" ] && [ "$4" = "gate:queued" ]; } || { [ "${STICKY_REVIEWING:-0}" = "1" ] && [ "$4" = "gate:reviewing" ]; }; then
              : # sticky: the write is silently lost, same as a real backend dropping it
            else
              grep -vxF -- "$4" "$_T13G/labels" > "$_T13G/labels.new" || true
              mv "$_T13G/labels.new" "$_T13G/labels"
            fi
          fi ;;
        assign) [ "${ASSIGN_REFUSED:-0}" = "1" ] || : > "$_T13G/assignee" ;;
        update) [ "$3" = "--set-metadata" ] && printf '%s' "${4#gc.routed_to=}" > "$_T13G/routed_to" ;;
        comment) printf '%s :: %s\n' "$2" "$3" >> "$_T13G/comments.log" ;;
        show)
          [ "${SHOW_FAIL:-0}" = "1" ] && return 1
          jq -n --rawfile a "$_T13G/assignee" --rawfile r "$_T13G/routed_to" --rawfile c "$_T13G/comments.log" \
            --arg l "$(cat "$_T13G/labels")" \
            '[{id:"wa-gqkpz", status:"in_progress", assignee:$a, labels:($l|split("\n")|map(select(length>0))), comments:($c|split("\n")|map(select(startswith("wa-gqkpz :: "))|{text:.[12:]})), metadata:{"gc.routed_to":$r}}]' ;;
      esac
      return 0
    }
    REBASE_AUTHOR="wa-worker-adhoc-dead1" CONFLICT_KIND="merge"
    BEAD_ID="wa-gqkpz"; BEAD_CITY="$_T13G/city"; GC_CITY="$_T13G/hq"; MARKER_ID="ga-sv1gi9"
    BRANCH="crew/wa-worker/wa-gqkpz"; RIG="whatsapp_automation"; RIG_LIST_JSON="{}"; QG_LOG="$_T13G/qg.log"
    eval "$_TZ0OP_EXEC_BLOCK"
  ) >/dev/null 2>&1 || true
}
# The pool probe as the incident measured it: unassigned + routed to the pool
# + NOT gate:queued + NOT gate:reviewing (both are exact-match probe vetoes).
# Reads the resulting state files, never the source text.
_probe_sees_bead() {
  [ ! -s "$_T13G/assignee" ] && [ "$(cat "$_T13G/routed_to")" = "wa-worker" ] && ! grep -qxF "gate:queued" "$_T13G/labels" && ! grep -qxF "gate:reviewing" "$_T13G/labels"
}
_bead_comment() { grep '^wa-gqkpz :: ' "$_T13G/comments.log" | tail -1; }

if [ -z "$_TZ0OP_EXEC_BLOCK" ]; then
  bad "13g: could not extract the ga-tz0op block for execution — anchor comments missing/renamed?"
else
  # Positive control: the harness itself must be able to see the defect. Seed
  # the state by hand and ask the probe emulation — if this answered "visible"
  # the assertions below would be measuring nothing.
  printf '%s\n' "gate:queued" > "$_T13G/labels"; : > "$_T13G/assignee"; printf 'wa-worker' > "$_T13G/routed_to"
  if _probe_sees_bead; then
    bad "13g positive control: the probe emulation reports a bead WITH gate:queued as visible — the harness cannot detect the defect"
  else
    ok "13g positive control: the probe emulation hides an unassigned, routed bead that still wears gate:queued (the ga-i19942 incident's exact symptom)"
  fi
  printf '%s\n' "gate:reviewing" > "$_T13G/labels"; : > "$_T13G/assignee"; printf 'wa-worker' > "$_T13G/routed_to"
  if _probe_sees_bead; then
    bad "13g positive control (reviewing): the probe emulation reports a bead WITH gate:reviewing as visible — the harness cannot detect the defect"
  else
    ok "13g positive control (reviewing): the probe emulation hides an unassigned, routed bead that still wears gate:reviewing (ga-3bp42c's exact symptom, wa-13be2)"
  fi

  echo "── 13g-1. the incident shape: dead pool author, assignee clears, gate:queued + gate:reviewing present ──"
  _tz0op_run
  # ga-iqd7k1: the pool-return no longer ENDS on gate:needs-rebase — the Pilot's
  # _filter_built drops a bead wearing it as "already built" — it hands the bead to
  # the fix-loop (gate:needs-fix, gate:needs-rebase swapped out). Still a rebase,
  # never a fix attempt: no gate:fix-attempt:* label may appear.
  if grep -qxF "gate:needs-fix" "$_T13G/labels" && ! grep -qxF "gate:needs-rebase" "$_T13G/labels" && ! grep -qxF "story:in-flight" "$_T13G/labels" && ! grep -q '^gate:fix-attempt' "$_T13G/labels"; then
    ok "13g-1: the block still does what it always did (story:in-flight removed, bead returned to the pool) and now ends on the Pilot's fix-loop state (gate:needs-fix, gate:needs-rebase swapped out, no gate:fix-attempt:*, ga-iqd7k1) — the harness ran the real block"
  else
    bad "13g-1: the extracted block did not run to its normal effect (labels: $(tr '\n' ' ' < "$_T13G/labels")) — harness is not exercising the real block"
  fi
  if grep -qxF "gate:queued" "$_T13G/labels"; then
    bad "13g-1 AC1: the bead left the pool-return still wearing gate:queued (labels: $(tr '\n' ' ' < "$_T13G/labels")) — the pool probe cannot see it"
  else
    ok "13g-1 AC1: gate:queued is gone from the source bead after the pool-return"
  fi
  if grep -qxF "gate:reviewing" "$_T13G/labels"; then
    bad "13g-1 AC1b: the bead left the pool-return still wearing gate:reviewing (labels: $(tr '\n' ' ' < "$_T13G/labels")) — the pool probe cannot see it"
  else
    ok "13g-1 AC1b: gate:reviewing is gone from the source bead after the pool-return"
  fi
  if _probe_sees_bead; then ok "13g-1: the pool probe emulation now SEES the bead (unassigned + routed to wa-worker + no gate:queued/gate:reviewing)"; else bad "13g-1: the pool probe emulation still cannot see the returned bead"; fi
  case "$(_bead_comment)" in
    *"gate:queued=removed"*) ok "13g-1: the bead comment reports the OBSERVED outcome 'gate:queued=removed'" ;;
    *) bad "13g-1: the bead comment does not report 'gate:queued=removed' (got: $(_bead_comment | cut -c1-220))" ;;
  esac
  case "$(_bead_comment)" in
    *"gate:reviewing=removed"*) ok "13g-1: the bead comment reports the OBSERVED outcome 'gate:reviewing=removed'" ;;
    *) bad "13g-1: the bead comment does not report 'gate:reviewing=removed' (got: $(_bead_comment | cut -c1-220))" ;;
  esac
  case "$(_bead_comment)" in
    *"assignee=cleared"*) ok "13g-1: the comment reports the OBSERVED assignee state, not an asserted '(assignee cleared)'" ;;
    *) bad "13g-1: the comment does not report an observed assignee state" ;;
  esac
  if grep -qF "gate-status" "$_T13G/calls.log"; then bad "13g-1 AC4: the block touched gate-status through bd directly"; else ok "13g-1 AC4: no direct gate-status write via bd (the marker is left to set_gate_status, exactly as before)"; fi
  if awk '$1=="label" && $3=="ga-sv1gi9"' "$_T13G/calls.log" | grep -q .; then bad "13g-1 AC4: the block issued a label write against the MARKER id (ga-sv1gi9)"; else ok "13g-1 AC4: the marker id is never given a label write from the source-bead path (marker stays needs-rebase)"; fi

  echo "── 13g-2. gate:queued removal is verified, not narrated: a silently-lost write must be reported as such ──"
  STICKY_QUEUED=1 _tz0op_run
  if grep -qxF "gate:queued" "$_T13G/labels"; then ok "13g-2 setup: the stub really dropped the removal (gate:queued survives)"; else bad "13g-2 setup: sticky stub did not keep gate:queued — the scenario is not exercising a lost write"; fi
  case "$(_bead_comment)" in
    *"gate:queued=STILL PRESENT"*) ok "13g-2: a gate:queued removal that did not stick is reported 'STILL PRESENT' (needs investigation), not 'removed'" ;;
    *) bad "13g-2: a lost gate:queued removal was not reported as STILL PRESENT (got: $(_bead_comment | cut -c1-220))" ;;
  esac
  case "$(_bead_comment)" in
    *"gate:queued=removed"*) bad "13g-2: the comment claims 'gate:queued=removed' although the label is still on the bead — narrated, not observed" ;;
    *) ok "13g-2: the comment never claims 'gate:queued=removed' when the label is still there" ;;
  esac
  if grep -qxF "gate:reviewing" "$_T13G/labels"; then bad "13g-2: gate:reviewing did not get removed even though only gate:queued was sticky — the two removals are not independent"; else ok "13g-2: gate:reviewing removal is unaffected by the sticky gate:queued write (independent removals)"; fi
  case "$(_bead_comment)" in
    *"gate:reviewing=removed"*) ok "13g-2: the comment still reports gate:reviewing=removed despite the stuck gate:queued write" ;;
    *) bad "13g-2: the comment does not report gate:reviewing=removed (got: $(_bead_comment | cut -c1-220))" ;;
  esac

  echo "── 13g-2b. gate:reviewing removal is verified, not narrated: a silently-lost write must be reported as such (independent of gate:queued) ──"
  STICKY_REVIEWING=1 _tz0op_run
  if grep -qxF "gate:reviewing" "$_T13G/labels"; then ok "13g-2b setup: the stub really dropped the removal (gate:reviewing survives)"; else bad "13g-2b setup: sticky stub did not keep gate:reviewing — the scenario is not exercising a lost write"; fi
  case "$(_bead_comment)" in
    *"gate:reviewing=STILL PRESENT"*) ok "13g-2b: a gate:reviewing removal that did not stick is reported 'STILL PRESENT' (needs investigation), not 'removed'" ;;
    *) bad "13g-2b: a lost gate:reviewing removal was not reported as STILL PRESENT (got: $(_bead_comment | cut -c1-220))" ;;
  esac
  case "$(_bead_comment)" in
    *"gate:reviewing=removed"*) bad "13g-2b: the comment claims 'gate:reviewing=removed' although the label is still on the bead — narrated, not observed" ;;
    *) ok "13g-2b: the comment never claims 'gate:reviewing=removed' when the label is still there" ;;
  esac
  if grep -qxF "gate:queued" "$_T13G/labels"; then bad "13g-2b: gate:queued did not get removed even though only gate:reviewing was sticky — the two removals are not independent"; else ok "13g-2b: gate:queued removal is unaffected by the sticky gate:reviewing write (independent removals)"; fi

  echo "── 13g-3. assignee still held (clear refused): gate:queued + gate:reviewing left alone, and the comment says so ──"
  ASSIGN_REFUSED=1 _tz0op_run
  if grep -q '^label remove wa-gqkpz gate:queued' "$_T13G/calls.log"; then bad "13g-3: gate:queued removal was attempted on a bead a different actor still holds"; else ok "13g-3: no gate:queued removal attempted while the assignee is still set (ga-39l9z2 conservative rule)"; fi
  if grep -qxF "gate:queued" "$_T13G/labels"; then ok "13g-3: gate:queued left in place"; else bad "13g-3: gate:queued was removed although the assignee clear did not apply"; fi
  if grep -q '^label remove wa-gqkpz gate:reviewing' "$_T13G/calls.log"; then bad "13g-3: gate:reviewing removal was attempted on a bead a different actor still holds"; else ok "13g-3: no gate:reviewing removal attempted while the assignee is still set (same conservative rule)"; fi
  if grep -qxF "gate:reviewing" "$_T13G/labels"; then ok "13g-3: gate:reviewing left in place"; else bad "13g-3: gate:reviewing was removed although the assignee clear did not apply"; fi
  case "$(_bead_comment)" in
    *"NOT cleared"*) ok "13g-3: the comment reports the assignee was NOT cleared (instead of the old unconditional '(assignee cleared)')" ;;
    *) bad "13g-3: the comment does not report the failed assignee clear (got: $(_bead_comment | cut -c1-220))" ;;
  esac
  case "$(_bead_comment)" in
    *"gate:reviewing=left untouched"*) ok "13g-3: the comment reports gate:reviewing left untouched (assignee still held)" ;;
    *) bad "13g-3: the comment does not report gate:reviewing left untouched (got: $(_bead_comment | cut -c1-220))" ;;
  esac

  echo "── 13g-4. read-back impossible: third state, never collapsed into 'removed' or 'failed', for both labels ──"
  SHOW_FAIL=1 _tz0op_run
  if grep -q '^label remove wa-gqkpz gate:queued' "$_T13G/calls.log"; then bad "13g-4: gate:queued removal attempted without any read-back proving the assignee is empty"; else ok "13g-4: no gate:queued removal attempted when the bead cannot be read (inert under doubt)"; fi
  case "$(_bead_comment)" in
    *"gate:queued=UNVERIFIED"*) ok "13g-4: the comment reports gate:queued=UNVERIFIED" ;;
    *) bad "13g-4: the comment does not report the UNVERIFIED third state for gate:queued (got: $(_bead_comment | cut -c1-220))" ;;
  esac
  if grep -q '^label remove wa-gqkpz gate:reviewing' "$_T13G/calls.log"; then bad "13g-4: gate:reviewing removal attempted without any read-back proving the assignee is empty"; else ok "13g-4: no gate:reviewing removal attempted when the bead cannot be read (inert under doubt)"; fi
  case "$(_bead_comment)" in
    *"gate:reviewing=UNVERIFIED"*) ok "13g-4: the comment reports gate:reviewing=UNVERIFIED" ;;
    *) bad "13g-4: the comment does not report the UNVERIFIED third state for gate:reviewing (got: $(_bead_comment | cut -c1-220))" ;;
  esac

  echo "── 13g-5. the bead never carried gate:queued or gate:reviewing: nothing to remove, and no needless write ──"
  NO_QUEUED=1 _tz0op_run
  if grep -q '^label remove wa-gqkpz gate:queued' "$_T13G/calls.log"; then bad "13g-5: a gate:queued removal was issued for a bead that does not have the label"; else ok "13g-5: no removal issued when gate:queued is absent"; fi
  case "$(_bead_comment)" in
    *"gate:queued=absent"*) ok "13g-5: the comment reports gate:queued=absent" ;;
    *) bad "13g-5: the comment does not report gate:queued=absent (got: $(_bead_comment | cut -c1-220))" ;;
  esac
  if grep -q '^label remove wa-gqkpz gate:reviewing' "$_T13G/calls.log"; then bad "13g-5: a gate:reviewing removal was issued for a bead that does not have the label"; else ok "13g-5: no removal issued when gate:reviewing is absent"; fi
  case "$(_bead_comment)" in
    *"gate:reviewing=absent"*) ok "13g-5: the comment reports gate:reviewing=absent" ;;
    *) bad "13g-5: the comment does not report gate:reviewing=absent (got: $(_bead_comment | cut -c1-220))" ;;
  esac
fi
[ -n "$_T13G" ] && [ -d "$_T13G" ] && rm -rf "$_T13G"

echo "── 13h. ga-i19942/ga-3bp42c AC2: EVERY pool-return that restores gc.routed_to also drops gate:queued AND gate:reviewing (sweep guard — a 4th sibling cannot repeat the miss) ──"
# A pool-return is any code site that writes gc.routed_to from a computed route
# variable (--set-metadata "gc.routed_to=$_X_ROUTE"): it hands the source bead
# back to a pool whose probe excludes both gate:queued and gate:reviewing
# (scripts/pool-probe-vetoes.sh POOL_VETO_EXACT_DOG/WA). Each such site must
# strip both labels within its own block.
_PR_SITES=$(grep -n -- '--set-metadata "gc\.routed_to=\$' "$DISPATCHER" | grep -v '^[0-9]*:[[:space:]]*#' | cut -d: -f1)
_PR_COUNT=0; _PR_MISSING=""
for _ln in $_PR_SITES; do
  _PR_COUNT=$((_PR_COUNT + 1))
  # gate:queued is always removed right at (or just before) the route write
  # itself, gated on the same confirmed-empty-assignee check — a tight
  # forward-only window catches all known sites and is far below the
  # distance to the next site (the three known ones are >4000 lines apart),
  # so a neighbour cannot satisfy it by accident.
  # ga-3bp42c gate-fix: capture the window into a variable FIRST and grep it
  # via a here-string, never `producer | grep -qF ...` directly. Under
  # set -o pipefail, grep -q exits the instant it finds a match — if the
  # producer (sed) still has buffered output left to write, it can catch
  # SIGPIPE and exit non-zero, and pipefail then reports THAT failure for
  # the whole pipeline even though grep found what it was looking for.
  # Measured directly: a `producer | grep -q` loop under pipefail returned
  # false "not found" in 18/20 runs against a match earlier in the stream.
  # A here-string has no live pipe (bash fully buffers it first), so grep's
  # own exit status is the only one that can flow through `if !`.
  _PR_FWD=$(sed -n "${_ln},$((_ln + 90))p" "$DISPATCHER")
  if ! grep -qF 'label remove "$BEAD_ID" "gate:queued"' <<<"$_PR_FWD"; then
    _PR_MISSING="$_PR_MISSING ${_ln}(gate:queued)"
  fi
  # gate:reviewing is ALSO an exact-match pool-probe veto, but unlike
  # gate:queued the known sites clear it EARLY — at the point the
  # FAIL/rebase classification is decided, up to 146 lines BEFORE the
  # gc.routed_to write (ga-f54ui's FAIL/needs-fix arm) — not gated on the
  # assignee check, since ending the "in review" state is safe regardless of
  # which downstream branch (keep-with-live-author vs. pool-return) is
  # eventually taken. A forward-only window would false-positive on every
  # known-good site, so this one looks backward far enough to cover the
  # known max with margin; 250 lines backward is still nowhere near the
  # >4000-line gap to the next site.
  _PR_START=$((_ln - 250)); [ "$_PR_START" -lt 1 ] && _PR_START=1
  _PR_WIDE=$(sed -n "${_PR_START},$((_ln + 90))p" "$DISPATCHER")
  if ! grep -qF 'label remove "$BEAD_ID" "gate:reviewing"' <<<"$_PR_WIDE"; then
    _PR_MISSING="$_PR_MISSING ${_ln}(gate:reviewing)"
  fi
done
if [ "$_PR_COUNT" -ge 3 ]; then
  ok "13h: the sweep found $_PR_COUNT pool-return sites (ga-39l9z2 needs-rebase, FAIL, ga-tz0op) — the guard is not vacuous"
else
  bad "13h: the sweep found only $_PR_COUNT pool-return sites (expected >= 3) — the grep pattern drifted and the guard would pass empty"
fi
if [ -z "$_PR_MISSING" ]; then
  ok "13h AC2: every pool-return site drops both gate:queued and gate:reviewing within its block"
else
  bad "13h AC2: pool-return site(s)${_PR_MISSING} write gc.routed_to but are missing the listed gate:* removal — the bead returns to the pool still wearing a probe-veto label"
fi

# ── 14. ga-ivzbuz: behind-envelope circuit-break has an unreachable ceiling on
#    a high-velocity rig, and treats a normally-exited ad-hoc worker's dead
#    session as "abandoned" with no owner-liveness fallback ─────────────────
# Composed bug: (1) GATE_REBASE_BEHIND_MAX=50 is under 10 hours of branch life
# on a rig doing 90-122 commits/day on main — any branch surviving one gate
# review round-trip trips the circuit-break regardless of code quality; (2) an
# ad-hoc pool worker (wa-worker-adhoc-<hash>) ALWAYS reads as a dead author by
# the time this sweep runs (build, commit, submit /gate-done, exit — the same
# doctrine dogs themselves follow), which the old code could not distinguish
# from a worker that crashed mid-task; (3) the dispatcher had no fallback to
# the bead's OWNER before circuit-breaking, even though the Mayor manually
# rescued the two real cases below by nudging the owner directly. Real
# incident, 2026-08-16: wa-nxwqw (84 behind, owner oracle-wa), wa-983jj (61
# behind, owner thies-wa), wa-zg6xf (89 behind) — 3 branches auto-circuit-
# broken to gate:needs-human in ~40min, all normal ad-hoc submissions.
echo "── 14. ga-ivzbuz: owner-liveness fallback before circuit-break, per-rig behind-ceiling ──"

echo "── 14a. gate_behind_envelope_action: 3rd arg (owner_alive) truth table ──"
eq "not exceeded, dead author, dead owner → not_applicable (unchanged)" \
  "$(gate_behind_envelope_action "0" "0" "0")" \
  "not_applicable"
eq "exceeded, dead author, dead owner → circuit_break (safety net intact — AC3)" \
  "$(gate_behind_envelope_action "1" "0" "0")" \
  "circuit_break"
eq "exceeded, dead author, LIVE owner → bounce_owner (NEW — AC1/AC2, never a bare 'bounce' with the wrong nudge target)" \
  "$(gate_behind_envelope_action "1" "0" "1")" \
  "bounce_owner"
eq "exceeded, LIVE author, dead owner → bounce (author still wins outright — unchanged priority, owner_alive irrelevant when author is alive)" \
  "$(gate_behind_envelope_action "1" "1" "0")" \
  "bounce"
eq "exceeded, LIVE author, LIVE owner → bounce (author priority preserved even when both are alive — never bounce_owner)" \
  "$(gate_behind_envelope_action "1" "1" "1")" \
  "bounce"
eq "2-arg legacy call (owner_alive omitted) → circuit_break, UNCHANGED behavior for any caller not yet passing the 3rd arg" \
  "$(gate_behind_envelope_action "1" "0")" \
  "circuit_break"
eq "garbage owner_alive sanitizes to 0, exceeded=1, dead author → circuit_break (fail-safe, never a phantom rescue)" \
  "$(gate_behind_envelope_action "1" "0" "xx")" \
  "circuit_break"

echo "── 14b. resolve_bead_owner: extracts bd's 'owner' field via the cross-rig-then-HQ-fallback lookup (hermetic, gc stubbed) ──"
# Stub `gc` so this test is hermetic — same spirit as this file's own
# log/warn/err no-op stubs above — scoped to this subsection only.
gc() {
  if [ "$1" = "--city" ] && [ "$3" = "bd" ] && [ "$4" = "show" ] && [ "$5" = "wa-nxwqw-fake" ]; then
    printf '{"owner":"oracle-wa","assignee":"","created_by":""}'
    return 0
  fi
  return 1
}
eq "resolve_bead_owner extracts the 'owner' field from a live gc bd show lookup" \
  "$(resolve_bead_owner "wa-nxwqw-fake")" \
  "oracle-wa"
eq "resolve_bead_owner falls back to \"\" when neither the cross-rig nor HQ lookup resolves the bead (fail-safe, matches resolve_rebase_author's empty-string contract)" \
  "$(resolve_bead_owner "totally-unknown-bead")" \
  ""
eq "resolve_bead_owner(\"\") short-circuits to \"\" without attempting any lookup" \
  "$(resolve_bead_owner "")" \
  ""
unset -f gc

echo "── 14c. drift-guard: OWNER/OWNER_ALIVE actually computed and wired into the 3-arg call ──"
grep -qF 'OWNER=$(resolve_bead_owner "$BEAD_ID")' "$DISPATCHER" \
  && ok "OWNER is actually resolved at the call site (fix wired in, not just defined)" \
  || bad "OWNER resolution missing at call site — resolve_bead_owner() defined but never called"
grep -qF 'OWNER_ALIVE=$(author_is_alive "$OWNER")' "$DISPATCHER" \
  && ok "OWNER_ALIVE computed via the canonical author_is_alive() — same liveness predicate as every other identity in this file" \
  || bad "OWNER_ALIVE computation missing"
grep -qF 'gate_behind_envelope_action "$REBASE_BEHIND_EXCEEDED" "$REBASE_AUTHOR_ALIVE" "$OWNER_ALIVE"' "$DISPATCHER" \
  && ok "call site passes OWNER_ALIVE as the 3rd arg (behavior actually reachable, not just defined)" \
  || bad "call site NOT passing OWNER_ALIVE — gate_behind_envelope_action's 3rd arg is dead code"

echo "── 14d. drift-guard: AC2/gate-fix-2 discipline — bounce_owner nudges OWNER, never REBASE_AUTHOR (which is confirmed dead in this branch) ──"
_BOUNCE_OWNER_BLOCK=$(sed -n '/elif \[ "\$_BEHIND_ACTION" = "bounce_owner" \]; then/,/^    fi$/p' "$DISPATCHER")
if [ -z "$_BOUNCE_OWNER_BLOCK" ]; then
  bad "could not extract the bounce_owner block — anchor text missing/renamed?"
else
  if printf '%s\n' "$_BOUNCE_OWNER_BLOCK" | grep -F 'gc --city "$GC_CITY" session nudge "$OWNER"' >/dev/null; then
    ok "bounce_owner nudges \$OWNER — the identity actually verified alive for this decision"
  else
    bad "bounce_owner does not nudge \$OWNER — repeats the exact gate-fix-2 signal/target divergence bug"
  fi
  if printf '%s\n' "$_BOUNCE_OWNER_BLOCK" | grep -F 'session nudge "$REBASE_AUTHOR"' >/dev/null; then
    bad "bounce_owner nudges \$REBASE_AUTHOR — that identity is confirmed DEAD in this branch by construction"
  else
    ok "bounce_owner never nudges the confirmed-dead \$REBASE_AUTHOR"
  fi
  # Matches the actual label-add call shape (e.g. `label add "$BEAD_ID"
  # "gate:needs-human"`), not a bare substring — the block's OWN explanatory
  # prose legitimately mentions the phrase "gate:needs-human" to say what did
  # NOT happen ("nudged instead of parking this on gate:needs-human"), which
  # a plain -F substring match would misfire on.
  if printf '%s\n' "$_BOUNCE_OWNER_BLOCK" | grep -E 'label +add.*"gate:needs-human' >/dev/null; then
    bad "bounce_owner applies gate:needs-human — defeats AC1 (must NOT circuit-break when owner is live)"
  else
    ok "bounce_owner never applies gate:needs-human (AC1: does not park on the human path when owner is live)"
  fi
fi

echo "── 14e. End-to-end: the two real 2026-08-16 incidents now bounce to their owner instead of circuit-breaking (AC1, AC2 'provado com os dois casos') ──"
_WA_NXWQW_ACTION=$(gate_behind_envelope_action "1" "0" "1")
eq "wa-nxwqw shape (84 behind, dead ad-hoc author, live owner oracle-wa) → bounce_owner, not circuit_break" \
  "$_WA_NXWQW_ACTION" \
  "bounce_owner"
_WA_983JJ_ACTION=$(gate_behind_envelope_action "1" "0" "1")
eq "wa-983jj shape (61 behind, dead ad-hoc author, live owner thies-wa) → bounce_owner, not circuit_break — SAME code path proves both cases (AC2)" \
  "$_WA_983JJ_ACTION" \
  "bounce_owner"
_WA_ZG6XF_NO_OWNER_ACTION=$(gate_behind_envelope_action "1" "0" "0")
eq "wa-zg6xf shape, IF no live owner either (worst case) → circuit_break still fires — AC3 safety net is not weakened by this fix" \
  "$_WA_ZG6XF_NO_OWNER_ACTION" \
  "circuit_break"

echo "── 14f. GATE_REBASE_BEHIND_MAX per-rig ceiling: behavioral test executing the REAL shipped case-statement (not a re-typed copy) ──"
_CEILING_BLOCK=$(sed -n '/^  case "\${RIG:-}" in$/,/^  esac$/p' "$DISPATCHER")
if [ -z "$_CEILING_BLOCK" ]; then
  bad "could not extract the ga-ivzbuz per-rig ceiling case-statement — anchor text missing/renamed?"
else
  _CEILING_SCRIPT="$_CEILING_BLOCK"$'\nprintf "%s" "$GATE_REBASE_BEHIND_MAX"'
  _WA_MAX=$(RIG=whatsapp_automation bash -c "$_CEILING_SCRIPT" 2>&1)
  _GASCITY_MAX=$(RIG=gascity bash -c "$_CEILING_SCRIPT" 2>&1)
  _UNMEASURED_MAX=$(RIG=some_future_rig bash -c "$_CEILING_SCRIPT" 2>&1)
  _UNSET_MAX=$(bash -c "$_CEILING_SCRIPT" 2>&1)
  eq "whatsapp_automation ceiling = 400 (3x measured peak 122/day, rounded up to nearest 50)" \
    "$_WA_MAX" "400"
  eq "gascity ceiling = 200 (3x measured peak 56/day, rounded up to nearest 50)" \
    "$_GASCITY_MAX" "200"
  eq "an unmeasured/future rig keeps the ORIGINAL global default (50) — fail-safe, no silent over-permissive default" \
    "$_UNMEASURED_MAX" "50"
  eq "RIG completely unset keeps the original global default (50) — fail-safe" \
    "$_UNSET_MAX" "50"
fi
_ENV_OVERRIDE_MAX=$(RIG=whatsapp_automation GATE_REBASE_BEHIND_MAX=999 bash -c "${_CEILING_BLOCK}"$'\nprintf "%s" "$GATE_REBASE_BEHIND_MAX"' 2>&1)
eq "an explicit GATE_REBASE_BEHIND_MAX env var still overrides the per-rig default (operator escape hatch preserved)" \
  "$_ENV_OVERRIDE_MAX" \
  "999"

# ── Result ────────────────────────────────────────────────────────────────────
echo ""
if [ "$FAIL" = "0" ]; then
  echo "PASS $PASS/$((PASS+FAIL)) — quality-gate-rebase-liveness selftest"
  exit 0
else
  echo "FAIL $FAIL/$((PASS+FAIL)) — quality-gate-rebase-liveness selftest"
  exit 1
fi
