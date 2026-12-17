#!/usr/bin/env bash
# ── Runtime expectation + machine-wide single-flight (ga-iuzk1, ga-rj7b1a) ────
# This is BY FAR the largest file in this directory: hundreds of scenario blocks
# driven through real `pilot-dispatcher.sh` subprocess invocations (each spawns a
# fresh bash interpreter for the ~7000-line dispatcher) — vs. a sibling median
# around 150-200 lines / well under 15s. Wall time: ~140s on 2026-07-02 (~380
# assertions, ga-iuzk1) but 17+ min on 2026-09-19, when the box was saturated
# (ga-rj7b1a: the Mayor ran it with a 3400s bound). A uniform short bound (the
# `timeout 15` sweep convention here) WILL kill it mid-run with no PASS/FAIL
# summary. That is NOT a hang. Give it no bound, or one sized for a busy host.
#
# It is a HEAVY suite (ga-rj7b1a), so it protects the machine instead of competing
# with Dolt and the supervisor: it renices itself to ni 15 (children inherit) and
# takes a machine-wide lock — at most ONE full run in flight per machine. A second
# run waits (SELFTEST_LOCK_WAIT_SECS), then exits 75 = "NOT RUN", never a test
# failure: retry later. The gate's reviewers are the exception: they never queue
# (their verdict timeout already budgets for their own A/B pair of runs). Iterating
# on a change? Run the smaller pilot-*.selftest.sh siblings and leave the full file
# for the gate. Knobs: heavy-selftest-guard.sh.
#
# No scenario may depend on how long the run took (ga-ipk1oz): a fixture that embeds the clock is stamped where it is USED,
# never held over from an earlier scenario. PILOT_SELFTEST_FAKE_AGE=<secs per assertion> (15 = the incident's ~3h between
# Scenario 18e and ga-2n7xw) runs the whole file on a simulated slow clock to prove it — see "Simulated wall time" below.
#
# pilot-dispatcher.selftest.sh — Regression harness for the Pilot dispatcher.
#
# Covers:
#   Scenarios 1-2 (ga-5ew): dependency-blocking filter — the Pilot must not
#     dispatch a story whose hard dependency is still open.
#   Scenario 3 (ga-6lum3): engine-window exclusion — a ready P0 bug labeled
#     needs:engine-window must NEVER be dispatched (engine source isn't on disk),
#     and the exclusion must appear in every dispatch query block.
#   Scenario 4 (ga-2azzj Defect A): TTL recovery measures claim age from the
#     pilot.dispatching_at STAMP, never updated_at — a fresh claim on an old
#     bead must not be released (the root of the ga-8nu8x double-dispatch).
#   Scenario 5 (ga-2azzj fix 1): a real dispatch confirms story:in-flight is
#     DURABLE before releasing pilot:dispatching; if it can't, it aborts and
#     leaves the claim on for TTL recovery rather than re-dispatching.
#
# Bug ga-5ew: the Pilot dispatched a story whose hard dependency was not yet
# merged. The fix (_filter_unblocked) drops candidates that bd reports as BLOCKED
# by unresolved (open) dependencies, BEFORE picking the top-priority dispatch.
#
# This harness drives the REAL pilot-dispatcher.sh in DRY_RUN against a THROWAWAY
# fixture city. It NEVER touches the live city: PILOT_CITY_OVERRIDE redirects the
# log/jsonl into a temp dir, and a PATH-shim replaces bd/gc/notify with fakes that
# return canned JSON. No live Dolt, no live gc, no live launchd — safe on a live host.
#
# Two candidate bugs are presented to the dispatcher every run:
#   tt-blkd  — priority P0 (HIGHEST), but BLOCKED by an unresolved dep
#   tt-unblk — priority P1 (lower),   UNBLOCKED
#
# Scenario 1 (dep enforced): blocked-set = {tt-blkd}. The fix MUST exclude the
#   higher-priority blocked bug and dispatch the lower-priority unblocked one.
#   Without the fix the dispatcher would pick tt-blkd (P0) — so this scenario
#   fails loudly if the regression returns.
# Scenario 2 (no over-filter): blocked-set = {}. Nothing is blocked, so the
#   dispatcher must pick the highest-priority bug (tt-blkd) and emit NO exclusion.
#
# Scenarios 7-8 (ga-do8jj): EXPLICIT-dep filter — the prose-style
#   `story.depends_on_beads` dependency that `bd blocked` cannot see:
#     Scenario 7 (held): tt-depblk (P0, oldest) declares an OPEN explicit dep →
#       must be held; tt-blkd dispatched instead.
#     Scenario 8 (auto-clear): the same dep is CLOSED → tt-depblk must NOT be
#       held and, being P0+oldest, is dispatched. Proves no over-blocking.
#
# Exit 0 iff every scenario behaves as expected.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/pilot-dispatcher.sh"
# ga-ck3sz7: the one scenario that puts a stub dir in front of the ambient PATH (18aa, the fake `git`) runs on a PATH with
# NO real gc/bd (selftest-sandbox-path.lib.sh). Every other scenario builds its own "$SHIMBIN:/usr/bin:/bin:/usr/local/bin",
# which already leaves gc/bd out. Sourced here, at the top, so a missing lib refuses to start instead of dying at line 4353.
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); _st_tick; }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); _st_tick; }

if [ ! -f "$DISPATCHER" ]; then
  echo "FATAL: dispatcher not found at $DISPATCHER" >&2
  exit 2
fi

# ga-3ebneo: _filter_built / _target_has_real_branch / _beadid_has_crew_branch /
# _beadid_matched_crew_branch_ref delegate their git lookup to three helpers and read the
# branch-name list from delivery-branch-patterns.sh. Scenarios ga-8jxe1-b, ga-rcees and
# ga-6jqr below awk-extract those probes and eval them in isolation against REAL git repos,
# where the dispatcher's own load-time `source` never ran — without the lib and the helpers
# loaded here they would read "could not tell" and go red for a harness reason. Plain
# definitions (no `export -f`): subshells and $(...) inherit them, but a spawned
# `pilot-dispatcher.sh` does not, so a scenario that simulates a missing lib still sees one.
. "$SELF_DIR/delivery-branch-patterns.sh" || { echo "FATAL: cannot source $SELF_DIR/delivery-branch-patterns.sh" >&2; exit 2; }
for _dbh in _delivery_branch_patterns_ready _delivery_branch_local_ref _delivery_branch_listed_ref _delivery_branch_remote_hit; do
  _dbh_src="$(awk -v n="$_dbh" '$0 ~ "^"n"\\(\\) *\\{" {f=1} f {print} f && /^}$/ {exit}' "$DISPATCHER")"
  [ -n "$_dbh_src" ] || { echo "FATAL: $_dbh not found in $DISPATCHER" >&2; exit 2; }
  eval "$_dbh_src"
done
unset _dbh _dbh_src

# ── Heavy suite: low priority + one full run per machine (ga-rj7b1a) ──────────
# Taken BEFORE any fixture exists: a second run waits here (or exits 75 = NOT RUN)
# instead of adding another ~90-process tree to a box that Dolt and the supervisor
# share. A readability check, not a bare `source`: a missing sibling (partial deploy)
# would otherwise kill this script under a caller's `set -e`; here it runs unguarded
# and SAYS so.
if [ -r "$SELF_DIR/heavy-selftest-guard.sh" ]; then
  . "$SELF_DIR/heavy-selftest-guard.sh"
  heavy_selftest_guard pilot-dispatcher
else
  echo "[heavy-selftest] WARN heavy-selftest-guard.sh not found next to this selftest — running UNGUARDED (inherited priority, no single-flight)" >&2
fi

# ── Throwaway workspace ───────────────────────────────────────────────────────
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-selftest.XXXXXX")"
cleanup() { rm -rf "$WORK"; heavy_selftest_release 2>/dev/null || true; }
trap cleanup EXIT

SHIMBIN="$WORK/bin"
FIXCITY="$WORK/city"
STATE="$WORK/state"
mkdir -p "$SHIMBIN" "$FIXCITY/.gc/logs" "$STATE"

# ── Simulated wall time (ga-ipk1oz) ───────────────────────────────────────────
# A run is ~140s on an idle box and 3h30 on a saturated one (07-08/10), and a timestamp taken ONCE and reused scenarios
# later ages by that much: the dispatcher drops an in-flight bead untouched for >2h as stale (batista-ps stops counting as
# busy, so the hold branch of ga-2n7xw never fires), a "fresh" claim stops being fresh, and so on. Such a failure reads
# as a regression in the author's diff and is not one. RULE: stamp a fixture where it is USED (a function or a fresh
# `$(date ...)` next to the run_* call); never hold a clock-derived value across scenarios.
# To PROVE that without waiting hours the clock itself is simulated: a `date` shim in every shim dir (the dispatcher runs
# with PATH="<shimdir>:/usr/bin:..." and resolves `date` there) plus a `date` function for this file's own calls shift every
# "current time" form by the seconds in $_ST_SKEW_FILE; the explicit-time forms (-r/-d/-j/-f) pass through, so
# `date -u -r $(( $(date +%s) - N ))` stays N seconds before the simulated now. Skew 0 execs the real date.
#   _st_clock_add <secs>            move the simulated clock <secs> forward (negative = back; never below 0)
#   PILOT_SELFTEST_FAKE_AGE=<secs>  every assertion moves the clock <secs> forward, so a whole run behaves as if each
#                                   assertion took that long. 15 => the 635 assertions between Scenario 18e and ga-ipk1oz
#                                   are ~2.6h apart (> the 2h stale bound). Unset/0 (default) = real time, except the one
#                                   fixed 3h jump in ga-ipk1oz-a..ga-2n7xw-b, which installs the shim for that block only.
_ST_SKEW_FILE="$WORK/clock-skew"
_st_install_date_shim() { # $1 = a shim dir
  [ -d "$1" ] || return 0
  {
    printf '#!/bin/bash\n_SKEW_FILE=%q\n' "$_ST_SKEW_FILE"
    cat <<'EOF'
_skew="$(cat "$_SKEW_FILE" 2>/dev/null)"
case "$_skew" in ''|*[!0-9]*) exec /bin/date "$@" ;; esac
[ "$_skew" -eq 0 ] && exec /bin/date "$@"
for _a in "$@"; do case "$_a" in -r|-d|-j|-f) exec /bin/date "$@" ;; esac; done
exec /bin/date -v+"${_skew}"S "$@"
EOF
  } > "$1/date"
  chmod +x "$1/date"
}
# Shim dirs created AFTER the clock is enabled need the shim too; call this right after their mkdir.
_st_shimdir_ready() { [ -n "${_ST_CLOCK_ON:-}" ] && _st_install_date_shim "$1"; return 0; }
_st_clock_enable() {
  [ -n "${_ST_CLOCK_ON:-}" ] && return 0
  [ -d "${SHIMBIN:-}" ] || return 1
  _ST_CLOCK_ON=1
  echo 0 > "$_ST_SKEW_FILE"
  local _d
  for _d in "$SHIMBIN" "${RMG_SHIMBIN:-}" "${CAPQ_SHIMBIN:-}" "${PS_SHIMBIN:-}" "${LX_SHIMBIN:-}"; do
    [ -n "$_d" ] && _st_install_date_shim "$_d"
  done
  date() { "$SHIMBIN/date" "$@"; }
}
_st_clock_add() { # $1 = seconds (may be negative)
  _st_clock_enable || return 1
  local _cur _new
  _cur="$(cat "$_ST_SKEW_FILE" 2>/dev/null)"; _cur="${_cur:-0}"
  _new=$(( _cur + $1 )); [ "$_new" -lt 0 ] && _new=0
  echo "$_new" > "$_ST_SKEW_FILE"
}
# Back to the plain `date` once a targeted jump is done, so the rest of a default run does not pay a shim spawn per call.
# A whole-run PILOT_SELFTEST_FAKE_AGE keeps the clock for the entire run.
_st_clock_disable() {
  [ -n "${_ST_CLOCK_ON:-}" ] || return 0
  [ "${PILOT_SELFTEST_FAKE_AGE:-0}" -gt 0 ] 2>/dev/null && return 0
  local _d
  for _d in "$SHIMBIN" "${RMG_SHIMBIN:-}" "${CAPQ_SHIMBIN:-}" "${PS_SHIMBIN:-}" "${LX_SHIMBIN:-}"; do
    [ -n "$_d" ] && rm -f "$_d/date"
  done
  unset -f date
  _ST_CLOCK_ON=
}
_st_tick() {
  [ "${PILOT_SELFTEST_FAKE_AGE:-0}" -gt 0 ] 2>/dev/null || return 0
  _st_clock_add "$PILOT_SELFTEST_FAKE_AGE"
  return 0
}

# ── Fake bd ───────────────────────────────────────────────────────────────────
# Stateful shim. Dispatches on argv; tracks label state under $PILOT_TEST_STATE
# so read-after-write verifies (ga-2azzj durable in-flight) can be exercised.
# Case order matters — most-specific patterns first.
#   FAKE_BLOCKED_IDS       space-list of ids bd should report as blocked
#   FAKE_STALE_JSON        JSON array for the Step-0 stale-claim query (default [])
#   FAKE_BUGS_JSON         JSON array overriding the default 2-bug -t bug fixture
#   FAKE_INCLUDE_ENGWIN    =1 → inject a P0 needs:engine-window bug (ga-6lum3),
#                          dropped only when --exclude-label is actually passed
#   FAKE_SUPPRESS_INFLIGHT =1 → `label add story:in-flight` is silently dropped
#                          (simulates Dolt swallowing the write → never confirms)
#   FAKE_SUPPRESS_LANE     =1 → `label add lane:*` is silently dropped (ga-05604.2:
#                          same failure mode as FAKE_SUPPRESS_INFLIGHT, but for the
#                          lane tag's own retry+verify loop)
#   FAKE_SLING_STATUS      status returned for `show <…sling…>` (default open)
#   FAKE_SLING_UPDATED_AT  JSON map {"<slingid>":"<iso>"} → `updated_at` of `show <…sling…>` (ga-d63o9n1; only emitted for ids the map names)
#   FAKE_STORY_COMMENTS_JSON  JSON array returned for `comments <id> --json`
#                          (ga-pd7j mayor-hold-grace seam; default [])
cat > "$SHIMBIN/bd" <<'SHIM'
#!/usr/bin/env bash
args="$*"
STATE="${PILOT_TEST_STATE:-/tmp/pilot-selftest-state}"
mkdir -p "$STATE" 2>/dev/null || true
# token immediately following <want> in argv (controlled argv: no spaces in ids)
after() { local want="$1" prev=""; for a in $args; do [ "$prev" = "$want" ] && { echo "$a"; return; }; prev="$a"; done; }

case "$args" in
  *"list --json --limit 0")
    # ga-vdac4cj: the children read (children-in-hand-lib.sh: ONE `bd [-C db] list --json --limit 0` per filter call = every
    # not-closed bead of the store, grouped by .parent by the lib; NOT `list --parent`, and NOT keyed on the candidate's
    # dependent_count, which bd list/ready rows do not set for parent-child links). Each call is logged (the whole argv) so a
    # scenario can prove HOW the Pilot looks; FAKE_STORE_JSON is the answer, FAKE_STORE_FAIL=1 makes the read fail. Default `[]` =
    # a store with no children, which keeps every other scenario byte-identical to before this seam existed.
    echo "$args" >> "$STATE/store-reads.log" 2>/dev/null || true
    [ "${FAKE_STORE_FAIL:-0}" = "1" ] && exit 1
    printf '%s' "${FAKE_STORE_JSON:-[]}" ;;
  *" blocked"*)
    # The `bd blocked` SUBCOMMAND (space-prefixed token), NOT the `--exclude-label
    # story:blocked` flag that the ctx:ready candidate queries now pass (ga-mfeip
    # gate-a). `story:blocked` is colon-prefixed, so `* blocked*` never matches it —
    # the query falls through to the `-l ctx:ready` case below as intended.
    ids="${FAKE_BLOCKED_IDS:-}"
    if [ -z "$ids" ]; then printf '[]'; exit 0; fi
    out="["; first=1
    for id in $ids; do
      [ "$first" -eq 1 ] || out="$out,"
      out="$out{\"id\":\"$id\",\"title\":\"blocked fixture\",\"description\":\"fixture body\",\"status\":\"open\"}"
      first=0
    done
    printf '%s]' "$out"
    ;;
  *update*)
    # metadata writes (stamp / unset). Record stamps for optional assertions.
    case "$args" in
      *set-metadata*pilot.dispatching_at*) echo "stamp $(after update)" >> "$STATE/stamps.log" 2>/dev/null || true ;;
    esac
    : ;;
  *"label add"*story:in-flight*)
    id="$(after add)"
    [ "${FAKE_SUPPRESS_INFLIGHT:-0}" = "1" ] || touch "$STATE/$id.inflight" 2>/dev/null || true
    : ;;
  *"label add"*"lane:"*)
    # ga-05604.2: track lane-label state the same way story:in-flight is
    # tracked above, so the lane write's own retry+verify loop can be
    # faithfully exercised. FAKE_SUPPRESS_LANE=1 simulates Dolt silently
    # swallowing the write (write returns 0 but never lands) — the failure
    # mode the retry loop exists to catch.
    id="$(after add)"
    lane_tok=$(printf '%s' "$args" | grep -oE 'lane:[A-Za-z0-9_-]+' | head -1)
    [ "${FAKE_SUPPRESS_LANE:-0}" = "1" ] || { [ -n "$lane_tok" ] && printf '%s' "$lane_tok" > "$STATE/$id.lane" 2>/dev/null; }
    : ;;
  *"label add"*pilot:dispatching*)
    touch "$STATE/$(after add).dispatching" 2>/dev/null || true ; : ;;
  *"label remove"*pilot:dispatching*)
    id="$(after remove)"
    rm -f "$STATE/$id.dispatching" 2>/dev/null || true
    echo "released $id" >> "$STATE/releases.log" 2>/dev/null || true ; : ;;
  *"label add"*|*"label remove"*)
    : ;;          # other label ops (pilot:dispatched, …) → no-op.
                  # NOTE: must match the 'label add/remove' SUBCOMMAND, not the
                  # '--exclude-label' flag that appears in the list queries below.
  *comments*)
    # gate-feedback lookup + ga-pd7j mayor-hold-grace check. Default [] keeps
    # every existing scenario byte-identical to before this seam existed.
    printf '%s' "${FAKE_STORY_COMMENTS_JSON:-[]}" ;;
  *show*)
    id="$(after show)"
    # Explicit-dep probe (ga-do8jj): _filter_explicit_deps calls `bd show <dep>
    # --json` and reads `.status`. The dep fixtures are named *base* with
    # open/closed in the name so a scenario can pick the dep's state. Route those
    # to a status-only object; everything else falls through to the label-state
    # path (ga-2azzj durable in-flight tracking) — the two must not shadow.
    case "$id" in
      *base*)
        case "$id" in
          *closed*) printf '{"id":"%s","status":"closed"}' "$id" ;;
          *)        printf '{"id":"%s","description":"fixture body — context for veto test","status":"open"}'   "$id" ;;
        esac ;;
      *)
        lbls=""
        [ -f "$STATE/$id.inflight" ]    && lbls="\"story:in-flight\""
        if [ -f "$STATE/$id.lane" ]; then
          _lane_val="$(cat "$STATE/$id.lane" 2>/dev/null || echo "")"
          [ -n "$_lane_val" ] && lbls="${lbls:+$lbls,}\"$_lane_val\""
        fi
        [ -f "$STATE/$id.dispatching" ] && lbls="${lbls:+$lbls,}\"pilot:dispatching\""
        # ga-88g2: simulate a concurrent inflight-reclaim-guard escalation landing
        # gate:needs-human MID-DISPATCH — i.e. AFTER the ga-zzrts claim-verify's
        # `bd show` has already read this id once. Counter-based (per-id, in
        # $STATE) so the race is deterministic instead of depending on real
        # wall-clock concurrency. FAKE_ESCALATE_AFTER_SHOWS=N: the Nth and
        # earlier `bd show <id>` calls return clean; the (N+1)th and later
        # calls carry gate:needs-human. Unset/empty (the default) never escalates
        # — every existing scenario is byte-identical to before this seam existed.
        if [ -n "${FAKE_ESCALATE_AFTER_SHOWS:-}" ]; then
          _scf="$STATE/$id.showcount"
          _sc=$(cat "$_scf" 2>/dev/null || echo 0)
          _sc=$((_sc + 1))
          echo "$_sc" > "$_scf"
          [ "$_sc" -gt "$FAKE_ESCALATE_AFTER_SHOWS" ] && lbls="${lbls:+$lbls,}\"gate:needs-human\""
        fi
        # ga-4iw15: same counter-based race shape as ga-88g2 above, but for the
        # label the LATE re-check did NOT cover before this fix: pilot:no-auto-
        # dispatch landing (simulating the Mayor's hold — remove gate:needs-fix,
        # add pilot:no-auto-dispatch) between the claim-verify show and the late
        # pre-dispatch re-check. Separate counter file so it can be exercised
        # independently of (or alongside) FAKE_ESCALATE_AFTER_SHOWS.
        # FAKE_NOAUTO_AFTER_SHOWS=N: Nth and earlier `bd show` calls return
        # clean; (N+1)th and later carry pilot:no-auto-dispatch. Unset/empty
        # (the default) never injects it — every existing scenario is
        # byte-identical to before this seam existed.
        if [ -n "${FAKE_NOAUTO_AFTER_SHOWS:-}" ]; then
          _scf2="$STATE/$id.showcount2"
          _sc2=$(cat "$_scf2" 2>/dev/null || echo 0)
          _sc2=$((_sc2 + 1))
          echo "$_sc2" > "$_scf2"
          # ga-rfpm9: label text is now parametrized (default unchanged) so the
          # SAME shim can inject either the prefixed or bare form — proves the
          # late re-check's bare-label alias through the real dispatch_one()
          # path, not just the isolated _filter_candidates unit test above.
          [ "$_sc2" -gt "$FAKE_NOAUTO_AFTER_SHOWS" ] && lbls="${lbls:+$lbls,}\"${FAKE_NOAUTO_LABEL:-pilot:no-auto-dispatch}\""
        fi
        # ga-l56lyax: same counter-based race shape as ga-88g2/ga-4iw15 above, for
        # gate:passed — the bead passes the quality gate AFTER candidate selection
        # (whose 19 queries already exclude gate:passed, ga-3h8l) and AFTER the
        # claim-verify show, but BEFORE the pre-dispatch re-check. Own counter file
        # ($id.showcount3) so it can run independently of the two seams above.
        # FAKE_GATEPASSED_AFTER_SHOWS=N: Nth and earlier `bd show` calls return
        # clean; (N+1)th and later carry gate:passed. Unset/empty (the default)
        # never injects it — every existing scenario is byte-identical to before.
        # FAKE_GATEPASSED_LABEL: which label gets injected (default "gate:passed"). Scenario 5d3 uses a
        # near-miss ("gate:passed-warn") to prove the re-check matches the WHOLE label, not a substring.
        if [ -n "${FAKE_GATEPASSED_AFTER_SHOWS:-}" ]; then
          _scf3="$STATE/$id.showcount3"
          _sc3=$(cat "$_scf3" 2>/dev/null || echo 0)
          _sc3=$((_sc3 + 1))
          echo "$_sc3" > "$_scf3"
          [ "$_sc3" -gt "$FAKE_GATEPASSED_AFTER_SHOWS" ] && lbls="${lbls:+$lbls,}\"${FAKE_GATEPASSED_LABEL:-gate:passed}\""
        fi
        # ga-pd7j: mark the fixture as already in the gate-fix loop (stable label,
        # present from the start — unlike the counter-based escalation above, this
        # test isn't about racing the LABEL, it's about racing a MAYOR COMMENT).
        [ "${FAKE_GATE_NEEDS_FIX:-0}" = "1" ] && lbls="${lbls:+$lbls,}\"gate:needs-fix\""
        st="open"
        desc=""
        case "$id" in
          *sling*)
            st="${FAKE_SLING_STATUS:-open}"
            # ga-e2n96 AC3: mirror whatever the gc shim actually received via
            # --stdin (captured to $STATE/sling_stdin.txt) — everything after
            # the first line is the description, matching the real gc binary's
            # --stdin contract (first line=title, rest=description). Lets a
            # scenario assert the durable sling bead never has an empty
            # description (the AC3 invariant this bug's fix introduces).
            [ -f "$STATE/sling_stdin.txt" ] && desc=$(tail -n +2 "$STATE/sling_stdin.txt" 2>/dev/null)
            ;;
        esac
        # ga-e5yw2: the dead-worker correction resolves a sling task's assignee.
        # FAKE_SLING_ASSIGNEES is a JSON map {"<slingid>":"<assignee>", …}.
        asg=""
        if [ -n "${FAKE_SLING_ASSIGNEES:-}" ]; then
          asg=$(printf '%s' "$FAKE_SLING_ASSIGNEES" | jq -r --arg id "$id" '.[$id] // ""' 2>/dev/null || echo "")
        fi
        # ga-d2jil: the sling gate-marker guard checks the sling/task bead's OWN
        # labels for gate:*. FAKE_SLING_LABELS is a JSON map {"<slingid>":"<label>", …}
        # (single extra label per id, folded into the same labels array as above).
        if [ -n "${FAKE_SLING_LABELS:-}" ]; then
          extra=$(printf '%s' "$FAKE_SLING_LABELS" | jq -r --arg id "$id" '.[$id] // ""' 2>/dev/null || echo "")
          [ -n "$extra" ] && lbls="${lbls:+$lbls,}\"$extra\""
        fi
        # ga-9s8k2fw: FAKE_STORY_SLING_BEAD_MAP is a JSON map {"<storyid>":"<slingid>"} —
        # the pilot.sling_bead the Pilot stamped on that bead at its previous dispatch.
        # Only emitted when the map names this id, so every scenario that does not set it
        # keeps the exact output it had before this seam existed (no "metadata" key at all).
        meta_kv=""
        if [ -n "${FAKE_STORY_SLING_BEAD_MAP:-}" ]; then
          _msb=$(printf '%s' "$FAKE_STORY_SLING_BEAD_MAP" | jq -r --arg id "$id" '.[$id] // ""' 2>/dev/null || echo "")
          [ -n "$_msb" ] && meta_kv=$(printf ',"metadata":{"pilot.sling_bead":"%s"}' "$_msb")
        fi
        upd_kv=""
        if [ -n "${FAKE_SLING_UPDATED_AT:-}" ]; then
          _upd=$(printf '%s' "$FAKE_SLING_UPDATED_AT" | jq -r --arg id "$id" '.[$id] // ""' 2>/dev/null || echo "")
          [ -n "$_upd" ] && upd_kv=$(printf ',"updated_at":"%s"' "$_upd")
        fi
        printf '{"id":"%s","status":"%s","assignee":"%s","labels":[%s],"description":%s%s%s}' \
          "$id" "$st" "$asg" "$lbls" "$(printf '%s' "$desc" | jq -Rs .)" "$meta_kv" "$upd_kv" ;;
    esac ;;
  *"-l ctx:ready"*)
    # ctx:ready chore/task/debt candidate query (PILOT_CTX_READY_QUERIES). MUST be
    # matched BEFORE the *pilot:dispatching* stale-claim pattern below: the
    # ctx:ready query EXCLUDES both --exclude-label story:approved AND
    # --exclude-label pilot:dispatching, so argv contains both substrings and
    # would otherwise be swallowed by the stale-claim case. Its `-l ctx:ready`
    # head token is unique to this query. Returns the injected fixture so a
    # scenario can prove ctx:ready beads ARE sourced as candidates (and that
    # assigned/thin/braked ones are NOT). Default [] keeps every OTHER scenario
    # byte-identical to before this seam existed.
    printf '%s' "${FAKE_CTXREADY_JSON:-[]}" ;;
  *" -l pilot:dispatching"*)
    # TTL recovery query — `bd list --json -l pilot:dispatching` (--all removed:
    # dolt-load opt; no closed bead ever carries pilot:dispatching in production).
    # Pattern matches the literal substring " -l pilot:dispatching" (space before
    # the flag), which differentiates the bare -l filter from --exclude-label
    # (the latter embeds "label pilot:dispatching" without a leading space-dash).
    # ctx:ready queries use --exclude-label and are caught first by *"-l ctx:ready"*.
    printf '%s' "${FAKE_STALE_JSON:-[]}" ;;   # Step-0 stale-claim query
  *"-l story:in-flight -l pilot:dispatched"*)
    # ga-v3z4z: Step-0c never-started detector query. Distinct from the slot query
    # (single -l) and from candidate queries (--exclude-label, never -l).
    printf '%s' "${FAKE_NEVERSTARTED_JSON:-[]}" ;;
  *" -l story:in-flight"*|*gate-status:queued*|*gate-status:running*)
    # in-flight count (single -l story:in-flight, --all removed: dolt-load opt)
    # and gate-congestion probes (gate-status:queued / gate-status:running, also
    # --all removed). Never-started (double -l) is caught by the case above.
    # --exclude-label story:in-flight in candidate queries embeds "label story:in-flight"
    # WITHOUT a leading space-dash, so " -l story:in-flight" won't match them.
    # ga-rk5va: FAKE_INFLIGHT_JSON injection exercises the stale-occupant slot
    # correction (overrides the [] default for slot scenarios only).
    # ga-d3ryi7k: FAKE_INFLIGHT_QUERY_FAIL=1 makes the in-flight COUNT itself fail (the gate-status probes above keep answering): a bd that
    # exits != 0 for `-l story:in-flight`, which is what the 23/11 decoy Dolt did to the rig stores.
    if [ "${FAKE_INFLIGHT_QUERY_FAIL:-0}" = "1" ]; then case "$*" in *" -l story:in-flight"*) exit 1 ;; esac; fi
    # FAKE_INFLIGHT_QUERY_FAIL=rig fails ONLY the count scoped to the rig dir FAKE_FAIL_RIG_DIR (`bd -C <dir> list ...`): the HQ answers, as on 23/11
    if [ "${FAKE_INFLIGHT_QUERY_FAIL:-0}" = "rig" ] && [ -n "${FAKE_FAIL_RIG_DIR:-}" ]; then case "$*" in *"-C $FAKE_FAIL_RIG_DIR "*" -l story:in-flight"*) exit 1 ;; esac; fi
    printf '%s' "${FAKE_INFLIGHT_JSON:-[]}" ;;
  *"-t bug"*)
    if [ -n "${FAKE_BUGS_JSON:-}" ]; then
      # ga-2azzj: explicit fixture injection (used by the non-dry in-flight test).
      printf '%s' "$FAKE_BUGS_JSON"
    elif [ "${FAKE_INCLUDE_EPIC:-0}" = "1" ]; then
      # Split-epic scenario (gt-14nya): tt-epic is a P0 type=epic / story:epic-split
      # shell that MUST NEVER be dispatched (empty diff → gate FAIL / dog refusal).
      # This fixture leaks it UNCONDITIONALLY into the candidate stream — the
      # dispatcher's _filter_candidates epic guard is what must drop it. If the
      # guard is absent, tt-epic (P0) wins the pick and the scenario fails loudly.
      cat <<'JSON'
[
  {"id":"tt-epic","title":"Split-epic shell fixture","priority":0,"issue_type":"epic","description":"fixture body — context for veto test","status":"open","labels":["story:epic-split"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-keep","title":"Normal bug fixture","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}
]
JSON
    elif [ "${FAKE_INCLUDE_PREAPPROVAL:-0}" = "1" ]; then
      # Pre-approval lifecycle scenario (ga-w7wvm): two NON-dispatchable features
      # leak UNCONDITIONALLY into the candidate stream — the dispatcher's
      # _filter_candidates lifecycle guard is what must drop them:
      #   tt-triage   — P0 feature still in triage (story:triage). Pre-approval.
      #   tt-mislabel — P0 feature carrying BOTH story:approved AND story:unrefined
      #                 (mid-transition / mislabeled). The single-source query gate
      #                 (-l story:approved) would pass it; only the blocklist guard
      #                 disqualifies it. This is the leak the guard exists to close.
      # Both are P0 so absent the guard they win the pick over the P1 keeper bug.
      cat <<'JSON'
[
  {"id":"tt-triage","title":"In-triage feature fixture","priority":0,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:triage"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-mislabel","title":"Mislabeled approved+unrefined fixture","priority":0,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:approved","story:unrefined"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-keep","title":"Normal bug fixture","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}
]
JSON
    elif [ "${FAKE_INCLUDE_ENGWIN:-0}" = "1" ]; then
      # Engine-window scenario (ga-6lum3): tt-engwin is a P0 engine-fork bug that
      # MUST NOT be dispatched. This fake bd honors the exclusion ONLY when the
      # dispatcher actually passes --exclude-label "needs:engine-window" — so the
      # bug fixture leaks in (and gets picked, being P0) if the fix is absent.
      case "$args" in
        *"needs:engine-window"*)
          cat <<'JSON'
[
  {"id":"tt-keep","title":"Normal bug fixture","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}
]
JSON
          ;;
        *)
          cat <<'JSON'
[
  {"id":"tt-engwin","title":"Engine-fork bug fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["needs:engine-window"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-keep","title":"Normal bug fixture","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}
]
JSON
          ;;
      esac
    elif [ "${FAKE_INCLUDE_ENGSIGNAL:-0}" = "1" ]; then
      # ga-vhyd: tt-engsignal carries NO needs:engine-window label — only its
      # own title+description text signals an engine rebuild. tt-frameworklabel
      # carries the manual framework:engine marker (already in live use, e.g.
      # ga-g7yt, but previously unwired into any exclusion). Unlike the
      # FAKE_INCLUDE_ENGWIN fixture above, both leak in UNCONDITIONALLY (no
      # --exclude-label branch to honor for either), so only the
      # _filter_candidates body-text veto / framework:engine label clause can
      # drop them. tt-benign is a P0 control that mentions "engine"/"rebuild"
      # in an UNRELATED sense and must NOT be caught (regression guard against
      # an over-broad regex).
      cat <<'JSON'
[
  {"id":"tt-engsignal","title":"Pilot despacha engine bug pro pool","priority":0,"issue_type":"bug","description":"requires a full gascity engine rebuild + binary swap + town bounce before this can ship","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-frameworklabel","title":"Engine fix needed","priority":0,"issue_type":"bug","description":"see comments for details","status":"open","labels":["framework:engine"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-benign","title":"Fix the search engine ranking bug","priority":0,"issue_type":"bug","description":"the recommendation engine rebuild of the index is unrelated to gc binary","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-keep","title":"Normal bug fixture","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}
]
JSON
    else
      # Two open, unassigned bug candidates. tt-blkd is HIGHER priority (P0).
      # When FAKE_DEP_BEAD is set, ALSO emit tt-depblk: P0 AND created earlier than
      # tt-blkd (so it WOULD win the priority tie-break absent the filter),
      # declaring an explicit dep on FAKE_DEP_BEAD via story.depends_on_beads.
      dep_bead="${FAKE_DEP_BEAD:-}"
      prefix=""
      if [ -n "$dep_bead" ]; then
        prefix="{\"id\":\"tt-depblk\",\"title\":\"Explicit-dep bug fixture\",\"priority\":0,\"issue_type\":\"bug\",\"description\":\"fixture body\",\"status\":\"open\",\"labels\":[],\"assignee\":null,\"created_at\":\"2026-05-15T00:00:00Z\",\"metadata\":{\"story.depends_on_beads\":\"$dep_bead\"}},"  # OLDER than tt-blkd (2026-06-01) so oldest-first (ga-9t9acg.2) still picks tt-depblk in Scenario 8 (dep-clear intent preserved; was 06-15 under the retired newest-first order)
      fi
      cat <<JSON
[
  ${prefix}
  {"id":"tt-blkd","title":"Blocked bug fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},
  {"id":"tt-unblk","title":"Unblocked bug fixture","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}
]
JSON
    fi ;;
  *"-l story:approved"*)
    # HQ story:approved TIER2 candidate query. FAKE_TIER2_JSON lets scenarios
    # inject specific approved-feature fixtures to exercise _filter_dispatch_gates
    # on the HQ TIER2 path (ga-25-hq-tier2-gates). Default [] keeps every other
    # scenario byte-identical to before this seam existed.
    # ga-3hhnyn: FAKE_TIER2_QUERY_FAIL=1 simulates the query itself failing
    # (non-zero exit, no stdout) so a scenario can prove the lanes-full
    # backoff path's WAITING_QUERY_OK guard fails closed to "unknown" rather
    # than collapsing a failed query into "[]" (root-class:error-vs-empty).
    # Default 0/unset keeps every other scenario byte-identical.
    if [ "${FAKE_TIER2_QUERY_FAIL:-0}" = "1" ]; then
      echo "simulated bd failure for story:approved query" >&2
      exit 1
    fi
    printf '%s' "${FAKE_TIER2_JSON:-[]}" ;;
  *"--created-after"*)
    # ga-6psx5: sling orphan-adoption lookup — "did gc sling already create a
    # bead matching this exact title, despite reporting an unparseable/empty
    # bead_id?" FAKE_SLING_ORPHAN_JSON lets a scenario inject that bead so the
    # retry loop's adoption path can be proven; default [] (no orphan found)
    # keeps every other scenario byte-identical to before this seam existed.
    printf '%s' "${FAKE_SLING_ORPHAN_JSON:-[]}" ;;
  *)
    printf '[]' ;;                            # tech-debt, tier-2 features, etc.
esac
exit 0
SHIM
chmod +x "$SHIMBIN/bd"

# ── Fake gc / notify ──────────────────────────────────────────────────────────
# DRY scenarios never reach sling; the non-DRY durable-in-flight scenario does.
cat > "$SHIMBIN/gc" <<'SHIM'
#!/usr/bin/env bash
case "$*" in
  *"rig list"*)      # ga-wrjvat: FAKE_RIG_LIST_JSON says which rigs — and so which stores — exist. The store guards
                     # (ga-653ilw / ga-vp2zr0) ask "which store does this pool read?" from this list; an empty one
                     # makes every answer UNKNOWN and the dispatcher dispatches nothing. Default stays empty (rig
                     # fallback → none), so every scenario that does not set it is byte-identical to before.
                     if [ -n "${FAKE_RIG_LIST_JSON:-}" ]; then printf '%s' "$FAKE_RIG_LIST_JSON"; else printf '{"rigs":[]}'; fi ;;
  *sling*)
    # ga-eu8vr: the live gc binary ALWAYS emits this benign warning on stderr —
    # on success AND failure alike. Mirror it so the test proves the dispatcher
    # never treats it as the failure cause. Failure injection seams:
    #   FAKE_SLING_FAIL_TIMES=N  → first N attempts fail (empty bead_id), then succeed
    #   FAKE_SLING_ALWAYS_FAIL=1 → every attempt fails
    # The REAL error rides on STDOUT (structured JSON) with a non-zero exit, exactly
    # like the live binary's `sling: Store is required` path.
    printf 'WARN native_store_unavailable gate=version_compat reason="bd/beads version compatibility could not be confirmed"\n' >&2
    _st="${PILOT_TEST_STATE:-/tmp/pilot-selftest-state}"
    _cnt=$(cat "$_st/sling_n" 2>/dev/null || echo 0); _cnt=$((_cnt + 1)); echo "$_cnt" > "$_st/sling_n"
    # ga-e2n96 AC3: capture the --stdin payload (title+description) so a scenario
    # can assert the durable sling bead never has an empty description — the
    # exact defect this bug reports (gc sling was called with a title argument
    # only, no --stdin, so the created bead's Description was unconditionally "").
    case "$*" in
      *--stdin*) cat > "$_st/sling_stdin.txt" 2>/dev/null || true ;;
    esac
    if [ "${FAKE_SLING_ALWAYS_FAIL:-0}" = "1" ] || [ "$_cnt" -le "${FAKE_SLING_FAIL_TIMES:-0}" ]; then
      printf '{"schema_version":"1","ok":false,"error":{"code":"native_store_unavailable","message":"sling: Store is required"}}'
      exit 1
    fi
    printf '{"bead_id":"tt-sling-1"}'
    ;;
  *"session list"*)  # ga-e5yw2 roster seam. Brace-in-default `${x:-{...}}` mis-parses
                     # (the inner } closes the expansion early) → use an explicit if.
                     if [ -n "${FAKE_SESSIONS_JSON:-}" ]; then printf '%s' "$FAKE_SESSIONS_JSON"; else printf '{"sessions":[]}'; fi ;;
  *"agent list"*)    # ga-7ti1t: crew-alias roster seam for _pilot_crew_aliases /
                     # _pilot_suspended_crews (both parse `<name> <status>` columns,
                     # same as the real `gc agent list`). Default: the real live
                     # <name>-<code> crews, all active (nobody suspended — matches the
                     # PRIOR unmatched-case behavior of "" for _pilot_suspended_crews,
                     # which no existing scenario depends on being non-empty).
                     if [ -n "${FAKE_AGENT_LIST_OUTPUT:-}" ]; then printf '%s' "$FAKE_AGENT_LIST_OUTPUT"; else printf 'batista-lx active\nbatista-ps active\nbatista-wa active\ndigo-wa active\nmila-wa active\noracle-wa active\npeter-wa active\nthies-ps active\nthies-wa active\n'; fi ;;
  *"session nudge"*) : ;;
  *) : ;;
esac
exit 0
SHIM
chmod +x "$SHIMBIN/gc"

cat > "$SHIMBIN/notify" <<'SHIM'
#!/usr/bin/env bash
exit 0
SHIM
chmod +x "$SHIMBIN/notify"

# ── Runner ────────────────────────────────────────────────────────────────────
reset_state() { rm -rf "$STATE"; mkdir -p "$STATE"; }

# ga-a2v0bz: every real-dispatcher run in this file pins DRAIN_WINDOW_OVERRIDE=OPEN, next to the RAM-level pin.
# The drain signal is AMBIENT state (~/.gastown/run/city-drain.level, rewritten by nightly-reboot.sh 23:00-23:55)
# and these runs keep the caller's real HOME. Until the pin this suite was immune only BY ACCIDENT: its PATH has no
# /usr/sbin, so `sysctl` is not found, the boot cannot be proven and the gate fails open — add /usr/sbin and every
# assertion fails at night. selftest-drain-pin-class.selftest.sh fails when a run site loses the pin.
# Runs the real dispatcher in DRY_RUN with the shims on PATH, returns the log.
run_dispatch() { # $1=FAKE_BLOCKED_IDS  $2=FAKE_INCLUDE_ENGWIN(0|1)  $3=FAKE_DEP_BEAD (optional)  $4=FAKE_INCLUDE_EPIC(0|1)  $5=FAKE_INCLUDE_PREAPPROVAL(0|1)  $6=FAKE_INCLUDE_ENGSIGNAL(0|1)
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    FAKE_BLOCKED_IDS="$1" \
    FAKE_INCLUDE_ENGWIN="${2:-0}" \
    FAKE_DEP_BEAD="${3:-}" \
    FAKE_INCLUDE_EPIC="${4:-0}" \
    FAKE_INCLUDE_PREAPPROVAL="${5:-0}" \
    FAKE_INCLUDE_ENGSIGNAL="${6:-0}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs Step-0 TTL recovery in DRY_RUN with an injected stale-claim fixture.
run_step0() { # FAKE_STALE_JSON
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    FAKE_STALE_JSON="$1" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs Step-0c never-started recovery (ga-v3z4z) with an injected in-flight set.
# Branch existence is faked via PILOT_TEST_BRANCH_BEADS (hermetic — no real git).
#   $1 = FAKE_NEVERSTARTED_JSON         (beads from the story:in-flight+pilot:dispatched query)
#   $2 = PILOT_TEST_BRANCH_BEADS        (space-list of ids that "have a branch" via _beadid_has_branch)
#   $3 = FAKE_SESSIONS_JSON             (live-session roster; empty → roster untrustworthy)
#   $4 = FAKE_SLING_ASSIGNEES           (sling→assignee map for the live-worker guard)
#   $5 = PILOT_TEST_CREW_PROGRESSED     (crews treated as "progressed" for owner-grace)
#   $6 = PILOT_TEST_CREW_BRANCH_BEADS   (space-list of ids with a crew/<crew>/<id> branch — _beadid_has_crew_branch seam)
#   $7 = PILOT_TEST_PHANTOM_STALE_BEADS (space-list of ids treated as stale >45min — phantom guard seam)
#   $8 = FAKE_SLING_LABELS              (sling→extra-label map — ga-d2jil sling gate-marker guard seam)
#   $9 = PILOT_TEST_DEAD_SLINGS         (space-list of sling ids treated as STALE by _sling_is_live — ga-l7pp)
#   $10 = FAKE_SLING_STATUS             (bd-native status the shim reports for any *sling* id; default "open" — ga-brnlfa)
#   $11 = FAKE_SLING_UPDATED_AT         (sling→updated_at map — ga-d63o9n1 alias-twin seam)
run_neverstarted() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_NEVERSTARTED_MINUTES=15 \
    FAKE_NEVERSTARTED_JSON="${1:-[]}" \
    PILOT_TEST_BRANCH_BEADS="${2:-}" \
    FAKE_SESSIONS_JSON="${3:-}" \
    FAKE_SLING_STATUS="${10:-}" \
    FAKE_SLING_UPDATED_AT="${11:-}" \
    FAKE_SLING_ASSIGNEES="${4:-}" \
    PILOT_TEST_CREW_PROGRESSED="${5:-}" \
    PILOT_TEST_CREW_BRANCH_BEADS="${6:-}" \
    PILOT_TEST_DEAD_SLINGS="${9:-}" \
    FAKE_SLING_LABELS="${8:-}" \
    PILOT_TEST_PHANTOM_STALE_BEADS="${7:-}" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a REAL (non-dry) dispatch of a single bug candidate through finalization.
# Arg 1: FAKE_SUPPRESS_INFLIGHT (0|1). Arg 2: FAKE_SUPPRESS_LANE (0|1, ga-05604.2,
# default 0). Sleep is zeroed so the retry loops are fast.
run_real_dispatch() { # FAKE_SUPPRESS_INFLIGHT FAKE_SUPPRESS_LANE
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT="$1" \
    FAKE_SUPPRESS_LANE="${2:-0}" \
    FAKE_BUGS_JSON='[{"id":"tt-flight","title":"Durable in-flight fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a REAL (non-dry) dispatch where gate:needs-human lands on the candidate
# MID-DISPATCH — after N `bd show` reads have already happened — simulating a
# concurrent inflight-reclaim-guard escalation racing the builder-target-
# resolution window (ga-88g2). Arg 1: FAKE_ESCALATE_AFTER_SHOWS (unset/empty
# = never escalates, i.e. the plain happy path).
run_real_dispatch_escalate() { # FAKE_ESCALATE_AFTER_SHOWS
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT=0 \
    FAKE_ESCALATE_AFTER_SHOWS="${1:-}" \
    FAKE_BUGS_JSON='[{"id":"tt-flight","title":"Durable in-flight fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a REAL (non-dry) dispatch where gate:passed lands on the candidate
# MID-DISPATCH — after N `bd show` reads have already happened — simulating a
# bead that PASSES the quality gate between candidate selection and dispatch
# (ga-l56lyax: ga-1p1i5jr.2/.3/.4 were re-dispatched to a dog after their PASS,
# because the pre-dispatch re-check knew needs-human/in-flight/done/dispatched
# and the human-gate set but not gate:passed). Arg 1: FAKE_GATEPASSED_AFTER_SHOWS
# (unset/empty = never injects it, i.e. the plain happy path).
run_real_dispatch_gatepassed() { # FAKE_GATEPASSED_AFTER_SHOWS [FAKE_GATEPASSED_LABEL]
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT=0 \
    FAKE_GATEPASSED_AFTER_SHOWS="${1:-}" \
    FAKE_GATEPASSED_LABEL="${2:-}" \
    FAKE_BUGS_JSON='[{"id":"tt-flight","title":"Durable in-flight fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a REAL (non-dry) dispatch where pilot:no-auto-dispatch lands on the
# candidate MID-DISPATCH — after N `bd show` reads have already happened —
# simulating the Mayor's hold (remove gate:needs-fix, add pilot:no-auto-
# dispatch) racing the SAME builder-target-resolution window as ga-88g2 above
# (ga-4iw15 / ga-9uwbw incident: the hold landed 253s before dispatch, well
# inside the window, and was silently bypassed because the late re-check only
# knew about 4 labels). Arg 1: FAKE_NOAUTO_AFTER_SHOWS (unset/empty = never
# injects it, i.e. the plain happy path). Arg 2 (ga-rfpm9): the exact label
# TEXT to inject once the threshold trips — default "pilot:no-auto-dispatch"
# keeps every pre-existing call site byte-identical; pass "no-auto-dispatch"
# to exercise the bare-label alias through the SAME real dispatch_one() path.
run_real_dispatch_noauto() { # FAKE_NOAUTO_AFTER_SHOWS [FAKE_NOAUTO_LABEL]
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT=0 \
    FAKE_NOAUTO_AFTER_SHOWS="${1:-}" \
    FAKE_NOAUTO_LABEL="${2:-pilot:no-auto-dispatch}" \
    FAKE_BUGS_JSON='[{"id":"tt-flight","title":"Durable in-flight fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a REAL (non-dry) dispatch of a gate:needs-fix candidate, with comments
# injected via FAKE_STORY_COMMENTS_JSON (ga-pd7j Mayor-hold grace window).
# Arg 1: FAKE_STORY_COMMENTS_JSON (unset/empty = no comments, plain happy path).
# Arg 2: PILOT_MAYOR_HOLD_GRACE_SECS override (default 300 if omitted).
# ga-e2n96: this scenario tests the ga-pd7j Mayor-hold-grace check in ISOLATION —
# it must not also trip the newer ga-e2n96 zero-feedback guard, a DIFFERENT check
# on the same gate:needs-fix label that skips dispatch entirely when the injected
# GATE-FEEDBACK comment is empty. Seed a baseline GATE-FEEDBACK comment so
# STORY_GATE_FEEDBACK is always non-empty here (real reprovacao shape, AC2); the
# caller's JSON (Mayor-hold comments, or "" for the plain-happy-path controls) is
# merged on top via jq rather than replacing the comment list outright.
# Arg 3 (ga-4iw15 AC2, default 1 = byte-identical to every pre-existing call
# site): FAKE_GATE_NEEDS_FIX override. Pass 0 to prove the grace window now
# fires for an ORDINARY candidate that never carried gate:needs-fix at all —
# the AC2 broadening (grace check no longer gated on gate:needs-fix being
# present) — as opposed to arg-default 1, which exercises the pre-existing
# gate:needs-fix-specific path (ga-pd7j's original scope, scenarios 5e-5g).
run_real_dispatch_mayorhold() { # FAKE_STORY_COMMENTS_JSON [PILOT_MAYOR_HOLD_GRACE_SECS] [FAKE_GATE_NEEDS_FIX]
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  local _mh_extra="${1:-}"
  [ -z "$_mh_extra" ] && _mh_extra="[]"
  local _mh_base='[{"text":"GATE-FEEDBACK (gate_run=test): fixture reviewer feedback so this scenario stays isolated from the ga-e2n96 zero-feedback path.","author":"gate-reviewer","created_at":"2026-01-01T00:00:00Z"}]'
  local _mh_comments
  _mh_comments=$(jq -c -n --argjson base "$_mh_base" --argjson extra "$_mh_extra" '$base + $extra' 2>/dev/null) \
    || _mh_comments="$_mh_base"
  local _mh_needsfix="${3:-1}"
  local _mh_labels='[]'
  [ "$_mh_needsfix" = "1" ] && _mh_labels='["gate:needs-fix"]'
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT=0 \
    FAKE_GATE_NEEDS_FIX="$_mh_needsfix" \
    FAKE_STORY_COMMENTS_JSON="$_mh_comments" \
    PILOT_MAYOR_HOLD_GRACE_SECS="${2:-300}" \
    FAKE_BUGS_JSON="[{\"id\":\"tt-flight\",\"title\":\"Durable in-flight fixture\",\"priority\":0,\"issue_type\":\"bug\",\"description\":\"fixture body — context for veto test\",\"status\":\"open\",\"labels\":$_mh_labels,\"assignee\":null,\"created_at\":\"2026-06-01T00:00:00Z\",\"metadata\":{}}]" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a DRY dispatch with a single bug candidate carrying ZERO feedback under
# gate:needs-fix and/or gate:needs-remerge (ga-e2n96) — proves the dispatcher
# does NOT blind-dispatch a builder with an empty brief, instead resubmitting an
# existing branch or escalating. FAKE_STORY_COMMENTS_JSON is left at the default
# [] (no GATE-FEEDBACK comment) so STORY_GATE_FEEDBACK is always "" here.
#   $1 = extra label(s) on the candidate, comma-joined (e.g. "gate:needs-remerge"
#        or "gate:needs-fix")
#   $2 = PILOT_TEST_REMERGE_BEADS (space-list; "tt-remerge" → branch found, "" → not found)
#   $3 = PILOT_TEST_REMERGE_UNKNOWN_BEADS (ga-x7m5rg; "tt-remerge" → lookup could not be completed, rc 2)
run_dispatch_remerge() { # $1=label  $2=PILOT_TEST_REMERGE_BEADS  $3=PILOT_TEST_REMERGE_UNKNOWN_BEADS
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    FAKE_BLOCKED_IDS="" \
    PILOT_TEST_REMERGE_BEADS="${2:-}" \
    PILOT_TEST_REMERGE_UNKNOWN_BEADS="${3:-}" \
    FAKE_BUGS_JSON='[{"id":"tt-remerge","title":"Remerge fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["'"$1"'"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Same as run_dispatch_remerge but with a real GATE-FEEDBACK comment attached —
# the AC2 control: real feedback must continue dispatching a builder, unaffected
# by the ga-e2n96 zero-feedback guard.
run_dispatch_remerge_with_feedback() { # $1=label
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    FAKE_BLOCKED_IDS="" \
    FAKE_STORY_COMMENTS_JSON='[{"text":"GATE-FEEDBACK (gate_run=test): real reviewer rejection — fix the thing.","author":"gate-reviewer","created_at":"2026-01-01T00:00:00Z"}]' \
    FAKE_BUGS_JSON='[{"id":"tt-remerge","title":"Remerge fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["'"$1"'"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a REAL (non-dry) dispatch exercising the sling RETRY path (ga-eu8vr).
# Sleeps are zeroed so the retry loop is instant. The fake gc sling fails per the
# injected seams while ALWAYS emitting the benign version_compat warning on stderr.
#   $3 = FAKE_SLING_ORPHAN_JSON (ga-6psx5) — simulates a bead gc sling already
#        created despite reporting no bead_id; default "" (no orphan) keeps
#        Scenarios 13a/13b byte-identical to before this param existed.
run_sling_retry() { # $1=FAKE_SLING_FAIL_TIMES  $2=FAKE_SLING_ALWAYS_FAIL(0|1)  $3=FAKE_SLING_ORPHAN_JSON
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_SLING_RETRIES=3 \
    PILOT_SLING_SLEEP=0 \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT=0 \
    FAKE_SLING_FAIL_TIMES="${1:-0}" \
    FAKE_SLING_ALWAYS_FAIL="${2:-0}" \
    FAKE_SLING_ORPHAN_JSON="${3:-}" \
    FAKE_BUGS_JSON='[{"id":"tt-flight","title":"Durable in-flight fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a REAL (non-dry) dispatch of tt-flight whose previous dispatch left
# pilot.sling_bead=<$1> on it (ga-9s8k2fw: the ga-cnvy1 live-wrapper dedup guard).
#   $1 = the wrapper id stamped on the story: "tt-flight" (the bead itself — node-first /
#        rig-native dispatch, where the bead IS its own target) or a distinct id (a real
#        sling/convoy wrapper)
#   $2 = PILOT_TEST_DEAD_SLINGS seam. OMIT it and the seam stays unset (the real
#        liveness check runs). Pass it — "" included — and it is set, so "" means "every
#        wrapper is LIVE" and "tt-sling-dead" means that one is DEAD.
run_dedup_wrapper() { # $1=pilot.sling_bead on the story  $2=PILOT_TEST_DEAD_SLINGS (optional)
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_SLING_RETRIES=3 \
    PILOT_SLING_SLEEP=0 \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT=0 \
    FAKE_STORY_SLING_BEAD_MAP="{\"tt-flight\":\"$1\"}" \
    ${2+"PILOT_TEST_DEAD_SLINGS=$2"} \
    FAKE_BUGS_JSON='[{"id":"tt-flight","title":"Durable in-flight fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{"pilot.sling_bead":"'"$1"'"}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# Runs a DRY dispatch with the ga-rk5va dispatch-to-capacity feature exercised:
# Dolt health is forced via the override seams so the gate is deterministic (no
# live `gc dolt health` / `ps`). Default fixture = the two small bug candidates.
#   $1 = PILOT_DOLT_CPU_OVERRIDE   (<=200 healthy, >200 saturated; since latency is now the
#        AUTHORITATIVE signal, >200 also forces latency=3000 so the fixture reads saturated)
#   $2 = FAKE_INFLIGHT_JSON        (in-flight beads for the stale-occupant test)
#   $3 = DISPATCH_TO_CAPACITY      (default 1)
#   $4 = FAKE_BUGS_JSON            (override the default 2-bug fixture)
#   $5 = FAKE_SESSIONS_JSON        (ga-e5yw2 live-session roster; default empty)
#   $6 = FAKE_SLING_ASSIGNEES      (ga-e5yw2 sling→assignee map; default empty)
#   $7 = FAKE_SLING_UPDATED_AT     (ga-d63o9n1 sling→updated_at map; default empty)
run_capacity() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_FRAMEWORK_DOG_EXEMPT="${PILOT_FRAMEWORK_DOG_EXEMPT:-}" \
    PILOT_PATH_RIG_GUARD="${PILOT_PATH_RIG_GUARD:-}" \
    PILOT_MISSING_FILE_GUARD="${PILOT_MISSING_FILE_GUARD:-}" \
    PILOT_HQ_PATH_EXISTS_GUARD="${PILOT_HQ_PATH_EXISTS_GUARD:-}" \
    PILOT_TEST_RIG_HAS_FILE="${PILOT_TEST_RIG_HAS_FILE:-}" \
    PILOT_SUSPENDED_CREWS_OVERRIDE="${PILOT_SUSPENDED_CREWS_OVERRIDE:-}" \
    FAKE_RIG_LIST_JSON="${FAKE_RIG_LIST_JSON:-}" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS="$([ "${1:-10}" -gt 200 ] 2>/dev/null && echo 3000 || echo 100)" \
    PILOT_DOLT_CPU_OVERRIDE="${1:-10}" \
    FAKE_INFLIGHT_JSON="${2:-[]}" \
    DISPATCH_TO_CAPACITY="${3:-1}" \
    FAKE_BUGS_JSON="${4:-}" \
    FAKE_SESSIONS_JSON="${5:-}" \
    FAKE_SLING_ASSIGNEES="${6:-}" \
    FAKE_SLING_UPDATED_AT="${7:-}" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# ga-3hhnyn: forces BOTH lanes full via MAX_SMALL=0/MAX_BIG=0 env overrides
# (the dispatcher honors these directly — no need to construct lane-labeled
# FAKE_INFLIGHT_JSON occupants) to exercise the lanes-full backoff log's
# eligible-vs-waiting split. FAKE_TIER2_JSON feeds the SAME `-l story:approved`
# query the backoff path's cheap WAITING_APPROVED/ELIGIBLE_APPROVED count uses.
#   $1 = FAKE_TIER2_JSON (the -l story:approved query result)
#   $2 = FAKE_TIER2_QUERY_FAIL (1 = simulate the query itself failing)
#   $3 = FAKE_INFLIGHT_QUERY_FAIL (ga-d3ryi7k: 1 = the story:in-flight COUNT fails, so the lanes are NOT MEASURED; "rig" = only the count of rig dir $5 fails)
#   $4 = FAKE_RIG_LIST_JSON (what `gc rig list` answers: the rigs the Pilot will count) · $5 = FAKE_FAIL_RIG_DIR (the rig whose count fails in "rig" mode)
run_lanefull() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    MAX_SMALL=0 \
    MAX_BIG=0 \
    FAKE_TIER2_JSON="${1:-[]}" \
    FAKE_TIER2_QUERY_FAIL="${2:-0}" \
    FAKE_INFLIGHT_QUERY_FAIL="${3:-0}" \
    FAKE_RIG_LIST_JSON="${4:-}" \
    FAKE_FAIL_RIG_DIR="${5:-}" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# ── ctx:ready candidate-source runner (PILOT_CTX_READY_QUERIES default-on) ─────
# Drives a DRY sweep with the ctx:ready candidate query fixture injected. Proves
# the new candidate source: an unassigned ctx:ready chore/task IS dispatched; an
# assigned one is NOT (owned); and (via the seams below) that ctx:ready candidates
# obey the same lane caps + cross-stage congestion yield as every other tier.
#   $1 = FAKE_CTXREADY_JSON            (the -l ctx:ready query result)
#   $2 = FAKE_BUGS_JSON                (override the default 2-bug Tier-1 fixture;
#                                       pass '[]' to make ctx:ready the ONLY source)
#   $3 = PILOT_CTX_READY_QUERIES       (default 1 — i.e. exercise the new default;
#                                       pass 0 to prove the env-gate still disables)
#   $4 = PILOT_GATE_CONGESTED_OVERRIDE ("" probe / "1" congested / "0" empty)
#   $5 = PILOT_DOLT_CPU_OVERRIDE       (default 10 healthy; >200 → Dolt SATURATED →
#                                       resource-tight, which + gate-congested arms
#                                       the ga-d0hz3 cross-stage YIELD. Using Dolt
#                                       saturation — NOT quota — keeps the sweep from
#                                       short-circuiting at the earlier quota-pause.)
#   $6 = FAKE_INFLIGHT_JSON            (occupy lane slots to exercise the cap)
#   $7 = PILOT_SWAP_USED_OVERRIDE_MB   (ga-9e446u: machine swap in use, MB; "" = no
#                                       reading — and the sandbox PATH has no sysctl,
#                                       so the real probe is blind too = fail-open)
#   $8 = PILOT_MEMORY_TIGHT_ENABLED    (default 1; 0 = the ga-9e446u kill switch)
#   $9 = PILOT_KERN_PRESSURE_OVERRIDE  (ga-9e446u: kernel memory-pressure level 1/2/4)
#  $10 = PILOT_SWAP_FREE_OVERRIDE_MB   (ga-9e446u: free swap, MB; "" = no reading. With $7
#                                       and $9 also set, NO memory reading is blind)
#  $11 = PILOT_DISK_FLOOR_ENABLED      (ga-vln2py: default 1; 0 = the disk-floor kill switch).
#  $12 = DISK_HEADROOM_ENABLED         (ga-nyug12: "" = unset; 0 = the shared disk reader's kill switch)
#  $13 = DISK_NEW_WORK_MIN_MB          (ga-nyug12: "" = unset = the 5120 default; a number = a floor from the environment)
#  The free disk is pinned for EVERY run at 100000 MB (a low-disk host must not turn these scenarios red);
#  a scenario picks its own reading with PILOT_TEST_DISK_FREE_MB=<MB|unreadable> in front of the call.
run_ctxready() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl" "$FIXCITY/.gc/pilot-sweep-pause-state.json"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS="$([ "${5:-10}" -gt 200 ] 2>/dev/null && echo 3000 || echo 100)" \
    PILOT_DOLT_CPU_OVERRIDE="${5:-10}" \
    DISPATCH_TO_CAPACITY=1 \
    PILOT_CTX_READY_QUERIES="${3:-1}" \
    FAKE_CTXREADY_JSON="${1:-[]}" \
    FAKE_BUGS_JSON="${2:-}" \
    PILOT_GATE_CONGESTED_OVERRIDE="${4:-}" \
    PILOT_SWAP_USED_OVERRIDE_MB="${7:-}" \
    PILOT_MEMORY_TIGHT_ENABLED="${8:-1}" \
    PILOT_KERN_PRESSURE_OVERRIDE="${9:-}" \
    PILOT_SWAP_FREE_OVERRIDE_MB="${10:-}" \
    PILOT_DISK_FLOOR_ENABLED="${11:-1}" \
    DISK_HEADROOM_ENABLED="${12:-}" \
    DISK_NEW_WORK_MIN_MB="${13:-}" \
    PILOT_SWEEP_PAUSE_STATE_FILE="$FIXCITY/.gc/pilot-sweep-pause-state.json" \
    FAKE_INFLIGHT_JSON="${6:-[]}" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# ── wa-u5r1: dispatchable-queue emit runner ───────────────────────────────────
# Drives a full DRY_RUN sweep and redirects the emit to a fixture file so the test
# can assert on its JSON without touching the live ~/.gc/pilot-dispatchable.json.
#   $1 = FAKE_BUGS_JSON override (the -t bug fixture; controls the candidate set)
#   $2 = PILOT_QUOTA_OVERRIDE  ("2" → force the quota-pause early-exit)
#   $3 = PILOT_EMIT_DISPATCHABLE ("0" → disable the emit; default 1)
#   $4 = FAKE_INFLIGHT_JSON (occupy slots → exercise the both-lanes-full path)
#   $5 = FAKE_STORE_JSON (ga-vdac4cj: what the children read `bd list --json --limit 0` answers - the store's not-closed beads;
#        "" = [] = no children anywhere)
#   $6 = FAKE_STORE_FAIL (ga-vdac4cj: "1" = that read fails)
# Emits the file path on stdout (caller jq's it). The file is reset each run.
EMIT_FILE="$WORK/pilot-dispatchable.json"
run_emit() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl" "$EMIT_FILE"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    PILOT_DISPATCHABLE_FILE="$EMIT_FILE" \
    FAKE_BUGS_JSON="${1:-}" \
    PILOT_QUOTA_OVERRIDE="${2:-}" \
    PILOT_EMIT_DISPATCHABLE="${3:-1}" \
    FAKE_INFLIGHT_JSON="${4:-[]}" \
    FAKE_STORE_JSON="${5:-}" \
    FAKE_STORE_FAIL="${6:-0}" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  echo "$EMIT_FILE"
}

# Five small, unblocked bug candidates — the exact AC fixture ("5 free small slots
# + 5 ready candidates dispatches all 5").
FIVE_SMALL_BUGS='[
  {"id":"tt-c1","title":"cap bug 1","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-c2","title":"cap bug 2","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}},
  {"id":"tt-c3","title":"cap bug 3","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:03Z","metadata":{}},
  {"id":"tt-c4","title":"cap bug 4","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:04Z","metadata":{}},
  {"id":"tt-c5","title":"cap bug 5","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:05Z","metadata":{}}
]'

echo "pilot-dispatcher.selftest — dependency-blocking filter (ga-5ew)"

# ── Scenario 1: blocked dep is enforced ───────────────────────────────────────
echo "Scenario 1: tt-blkd BLOCKED — must skip it and dispatch tt-unblk"
LOG1="$(run_dispatch "tt-blkd")"

if echo "$LOG1" | grep "excluded 1 blocked candidate" >/dev/null; then
  ok "logged exclusion of the blocked candidate"
else
  bad "did NOT log exclusion (expected 'excluded 1 blocked candidate')"
fi

if echo "$LOG1" | grep "Lane picks — small: tt-unblk" >/dev/null; then
  ok "dispatched the UNBLOCKED bug (tt-unblk)"
else
  bad "did not pick tt-unblk as the small-lane dispatch"
fi

if echo "$LOG1" | grep "Lane picks — small: tt-blkd" >/dev/null; then
  bad "REGRESSION: dispatched the blocked bug (tt-blkd)"
else
  ok "did NOT dispatch the blocked bug"
fi

# ── Scenario 2: nothing blocked — no over-filtering ───────────────────────────
echo "Scenario 2: nothing blocked — must pick highest priority (tt-blkd) and not exclude"
LOG2="$(run_dispatch "")"

if echo "$LOG2" | grep "excluded .* blocked candidate" >/dev/null; then
  bad "over-filtered: emitted an exclusion when nothing was blocked"
else
  ok "no spurious exclusion when blocked-set is empty"
fi

if echo "$LOG2" | grep "Lane picks — small: tt-blkd" >/dev/null; then
  ok "picked the highest-priority bug (tt-blkd) when unblocked"
else
  bad "did not pick the highest-priority bug when nothing was blocked"
fi

# ── Scenario 3: engine-fork bugs are excluded from dispatch (ga-6lum3) ─────────
# A ready P0 bug labeled needs:engine-window must NEVER be dispatched (it can't be
# built — engine source isn't on disk). The fake bd only drops it when the
# dispatcher passes --exclude-label "needs:engine-window", so this fails loudly if
# any query block loses the exclusion.
echo "Scenario 3: needs:engine-window bug (P0) must be excluded, keeper (P1) dispatched"
LOG3="$(run_dispatch "" 1)"

if echo "$LOG3" | grep "Lane picks — small: tt-engwin" >/dev/null; then
  bad "LEAK: dispatched the engine-window bug (tt-engwin)"
else
  ok "did NOT dispatch the engine-window bug"
fi

if echo "$LOG3" | grep "Lane picks — small: tt-keep" >/dev/null; then
  ok "dispatched the normal keeper bug (tt-keep) instead"
else
  bad "did not dispatch the keeper bug (tt-keep)"
fi

# ── Structural: every dispatch query block excludes needs:engine-window ────────
# Belt to the behavioral test: the exclusion must appear in EVERY block that
# already excludes gate:needs-human (Tier 1 + Tier 2, HQ + rig paths).
echo "Structural: needs:engine-window paired with gate:needs-human in all query blocks"
GNH=$(grep -c 'exclude-label "gate:needs-human"' "$DISPATCHER")
ENG=$(grep -c 'exclude-label "needs:engine-window"' "$DISPATCHER")
if [ "$GNH" -gt 0 ] && [ "$ENG" -eq "$GNH" ]; then
  ok "needs:engine-window present in all $GNH query block(s)"
else
  bad "exclusion count mismatch: gate:needs-human=$GNH needs:engine-window=$ENG"
fi

# ── Scenario 3b: unlabeled engine-signal bugs excluded via body-text veto (ga-vhyd) ──
# A freshly-filed bug has no needs:engine-window label yet (nothing auto-applies
# it at creation time), so Scenario 3's query-level --exclude-label cannot help —
# tt-engsignal here carries ZERO labels and leaks in UNCONDITIONALLY from the fake
# bd (no --exclude-label branch to honor). Only the _filter_candidates body-text
# veto can drop it. tt-benign is a same-priority (P0) control whose text mentions
# "engine"/"rebuild" in an unrelated sense (search/recommendation engine) — it
# MUST survive and win the pick, proving the regex isn't over-broad.
echo "Scenario 3b: unlabeled engine-rebuild-signal bug excluded by body-text veto; benign P0 mention still dispatched"
LOG3B="$(run_dispatch "" 0 "" 0 0 1)"

if echo "$LOG3B" | grep "Lane picks — small: tt-engsignal" >/dev/null; then
  bad "LEAK: dispatched the unlabeled engine-signal bug (tt-engsignal)"
else
  ok "did NOT dispatch the unlabeled engine-signal bug"
fi

if echo "$LOG3B" | grep "Lane picks — small: tt-frameworklabel" >/dev/null; then
  bad "LEAK: dispatched the framework:engine-labeled bug (tt-frameworklabel)"
else
  ok "did NOT dispatch the framework:engine-labeled bug"
fi

if echo "$LOG3B" | grep "Lane picks — small: tt-benign" >/dev/null; then
  ok "dispatched the benign same-priority control (tt-benign) — regex not over-broad"
else
  bad "did not dispatch the benign control (tt-benign) — regex may be over-broad, or veto broke the P0 pick"
fi

# ── Scenario 3e: split-epic shells are excluded from dispatch (gt-14nya) ───────
# A type=epic / story:epic-split shell bead is NOT buildable (empty diff → gate
# FAIL or dog refusal) yet the Pilot re-dispatched it every sweep (ga-z0icp 5×).
# The fix ports the Mayor probe's (issue_type//type)!=epic guard into the
# candidate filter. The fake bd leaks a P0 epic into the -t bug stream; if the
# guard is absent it wins the pick (P0) and shows in "Lane picks".
echo "Scenario 3e: split-epic shell (P0 epic) must be excluded, keeper (P1 bug) dispatched"
LOG3E="$(run_dispatch "" 0 "" 1)"

if echo "$LOG3E" | grep "Lane picks — small: tt-epic" >/dev/null; then
  bad "LEAK: dispatched the split-epic shell (tt-epic)"
else
  ok "did NOT dispatch the split-epic shell"
fi

if echo "$LOG3E" | grep "Lane picks — small: tt-keep" >/dev/null; then
  ok "dispatched the normal keeper bug (tt-keep) instead"
else
  bad "did not dispatch the keeper bug (tt-keep)"
fi

# Scenario 3e2 (wa-tis4, mila-wa 2026-06-22): the painel "Soltar worker" action zeroes the
# assignee AND stamps a durable pilot:held label. The Pilot must EXCLUDE pilot:held beads from
# the candidate pool — else story:approved + empty assignee re-dispatches the held worker in
# ~2min. One clause in _filter_candidates (the single chokepoint for every dispatch path).
echo "Scenario 3e2: a pilot:held bead is excluded from the candidate pool (durable worker release)"
_FC_FN="$(grep '^log()' "$DISPATCHER")
$(sed -n '/^_log_exclusions() {/,/^}$/p' "$DISPATCHER")
source \"$SELF_DIR/framework-marker-labels.sh\"
$(awk '/^_FILTER_PREAPPROVAL_LABELS=/{print} /^_FILTER_FRAMEWORK_MARKER_LABELS=/{print} /^_FILTER_RECLAIM_CAP=/{print} /^_PILOT_ENGINE_REBUILD_RE=/{print} /^_PILOT_ENGINE_REBUILD_NONREQUEST_RE=/{print} /^_filter_candidates\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
# ga-vmn7kv: the awk extraction above CANNOT capture the real dispatcher's
# `source "$_GC_FML_SIBLING"` line — that line references a variable, not a
# literal "framework-marker-labels.sh" filename, so no textual grep/awk
# pattern will ever match it. A dedicated hardcoded `source` statement above
# (mirroring pilot-dispatcher.exclusion-trace.selftest.sh's Scenario 1 FMS)
# is the only reliable way to inject this dependency into an extracted
# function body. Without it, $GC_FRAMEWORK_MARKER_LABELS stays unbound under
# this file's `set -uo pipefail`: nounset then kills the `printf | jq -R . |
# jq -s -c .` pipeline's FIRST stage before it forks, but the downstream jq
# stages still see a clean (merely empty) stdin and slurp it into a valid
# `[]` — so _FILTER_FRAMEWORK_MARKER_LABELS silently becomes "no markers
# defined" instead of erroring, and the framework-marker exclusion clause in
# _filter_candidates becomes a permanent, silent no-op for every scenario
# reusing $_FC_FN (verified: none of them exercise gt:rig/gt:agent fixtures
# today, so this was not yet a false-pass — but it was one stray "unbound
# variable" line on stderr per invocation, and a landmine for the next
# framework-marker test written against this helper).
_fc() { ( eval "$_FC_FN"; SELF_BEAD_ID=""; echo "$1" | _filter_candidates | jq -rc '[.[].id]' ); }
HELD='[{"id":"bd-held","assignee":null,"labels":["story:approved","pilot:held"],"description":"x"},{"id":"bd-free","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$HELD")" = '["bd-free"]' ] && ok "pilot:held bead excluded; free story:approved kept (durable release holds)" || bad "pilot:held not excluded (got: $(_fc "$HELD"))"
grep -qE 'index..pilot:held' "$DISPATCHER" && ok "_filter_candidates carries the pilot:held clause"                      || bad "pilot:held clause missing from _filter_candidates"

# imp19 timed-hold cases: pilot:held + pilot:held-until:<epoch> (both labels present).
# (a) FUTURE expiry → bead is still held → must be SKIPPED (not dispatchable).
# (b) PAST expiry   → hold has expired  → must be PASSED THROUGH (dispatchable).
echo "Scenario 3e2a (imp19): pilot:held + pilot:held-until:<FUTURE> → bead must be SKIPPED"
_FC_NOW="$(date +%s)"
_FC_FUTURE=$(( _FC_NOW + 3600 ))
_FC_PAST=$(( _FC_NOW - 1 ))
HELD_FUTURE='[{"id":"bd-held-future","assignee":null,"labels":["story:approved","pilot:held","pilot:held-until:'"$_FC_FUTURE"'"],"description":"x"},{"id":"bd-free2","assignee":null,"labels":["story:approved"],"description":"x"}]'
_fc_res_future="$(_fc "$HELD_FUTURE")"
case "$_fc_res_future" in
  *bd-held-future*) bad "imp19: held+future-until bead leaked into candidates (should be SKIPPED): $(_fc "$HELD_FUTURE")" ;;
  *) ok "imp19(a): pilot:held + pilot:held-until:<FUTURE> → SKIPPED (hold still active)" ;;
esac
[ "$(_fc "$HELD_FUTURE")" = '["bd-free2"]' ] && ok "imp19(a): only the free bead passes through" || bad "imp19(a): unexpected candidate set: $(_fc "$HELD_FUTURE")"

echo "Scenario 3e2b (imp19): pilot:held + pilot:held-until:<PAST> → bead must be PASSED THROUGH (dispatchable)"
HELD_PAST='[{"id":"bd-held-past","assignee":null,"labels":["story:approved","pilot:held","pilot:held-until:'"$_FC_PAST"'"],"description":"x"},{"id":"bd-free3","assignee":null,"labels":["story:approved"],"description":"x"}]'
_fc_res_past="$(_fc "$HELD_PAST")"
case "$_fc_res_past" in
  *bd-held-past*) ok "imp19(b): pilot:held + pilot:held-until:<PAST> → PASSED THROUGH (hold expired)" ;;
  *) bad "imp19(b): expired-hold bead was incorrectly skipped (should be dispatchable): $_fc_res_past" ;;
esac

# ── Scenario 3e2c/d (ga-4aree): ACCUMULATED held-until stamps ──────────────────
# The stamp adds one held-until per hold; if they accumulate, a naive .[0] check reads the
# OLDEST (expired) stamp and wrongly judges the bead dispatchable → it is re-selected every
# sweep → the recurring dog-pool-refusal clog that starved buildable work. The filter must
# use the MAX (latest) epoch: a bead whose LATEST hold is still in the future must be SKIPPED
# even when older stamps have expired.
echo "Scenario 3e2c (ga-4aree): accumulated held-until (.[0]=PAST, max=FUTURE) → must be SKIPPED"
HELD_ACCUM='[{"id":"bd-held-accum","assignee":null,"labels":["story:approved","pilot:held","pilot:held-until:'"$_FC_PAST"'","pilot:held-until:'"$_FC_FUTURE"'"],"description":"x"},{"id":"bd-free4","assignee":null,"labels":["story:approved"],"description":"x"}]'
_fc_res_accum="$(_fc "$HELD_ACCUM")"
case "$_fc_res_accum" in
  *bd-held-accum*) bad "ga-4aree: accumulated held-until with FUTURE max leaked into candidates (the clog bug): $_fc_res_accum" ;;
  *) ok "ga-4aree: accumulated held-until, max=FUTURE → SKIPPED (uses MAX epoch, not .[0])" ;;
esac
[ "$(_fc "$HELD_ACCUM")" = '["bd-free4"]' ] && ok "ga-4aree: only the free bead passes (accumulated hold honored)" || bad "ga-4aree: unexpected candidate set: $(_fc "$HELD_ACCUM")"

echo "Scenario 3e2d (ga-4aree): accumulated held-until ALL PAST (max=PAST) → PASSED THROUGH"
_FC_PAST2=$(( _FC_NOW - 100 ))
HELD_ACCUM_EXP='[{"id":"bd-accum-exp","assignee":null,"labels":["story:approved","pilot:held","pilot:held-until:'"$_FC_PAST2"'","pilot:held-until:'"$_FC_PAST"'"],"description":"x"}]'
case "$(_fc "$HELD_ACCUM_EXP")" in
  *bd-accum-exp*) ok "ga-4aree: accumulated held-until all expired (max=PAST) → PASSED THROUGH" ;;
  *) bad "ga-4aree: all-expired accumulated hold incorrectly skipped: $(_fc "$HELD_ACCUM_EXP")" ;;
esac

# ── Scenario 3e2e (ga-6pe8d): _held_until_purge_decision — write-side safety ──
# ga-4aree's fix above is the READER (max-epoch, never .[0]) — already correct.
# The purge loops that STAMP a new hold (ga-4zqwm mayor-deferred, ga-lfvs6/imp20
# domain-route-guard) shared a DIFFERENT bug: unconditionally removing every
# OTHER pilot:held-until stamp, assuming they were all this same mechanism's
# own earlier self-stamps. Real incident (wa-2lzmz, 18/08): a human/Mayor
# business hold (48h) shares the same label namespace as these short automatic
# holds — an unconditional purge would delete the business hold's actual
# value, not just lose a max() comparison. Pure function, no bd/gc calls.
echo "Scenario 3e2e (ga-6pe8d): _held_until_purge_decision — never purge a stamp >= the new one"
_PD_FN="$(sed -n '/^_held_until_purge_decision() {/,/^}$/p' "$DISPATCHER")"
[ -n "$_PD_FN" ] || bad "ga-6pe8d: could not extract _held_until_purge_decision from $DISPATCHER — function renamed/removed?"
_pd() { ( eval "$_PD_FN"; _held_until_purge_decision "$1" "$2" ); }

[ "$(_pd 100 200)" = "purge" ] \
  && ok "ga-6pe8d: stale epoch (100) < new (200) → purge (genuinely older self-stamp)" \
  || bad "ga-6pe8d: expected purge for 100 vs 200, got $(_pd 100 200)"

[ "$(_pd 300 200)" = "keep-not-older" ] \
  && ok "ga-6pe8d: stale epoch (300) > new (200) → keep-not-older (could be a longer hold from elsewhere — THE core fix)" \
  || bad "ga-6pe8d: expected keep-not-older for 300 vs 200 (the wa-2lzmz shape), got $(_pd 300 200)"

[ "$(_pd 200 200)" = "keep-not-older" ] \
  && ok "ga-6pe8d: stale epoch == new epoch → keep-not-older (the just-added stamp itself must never self-purge)" \
  || bad "ga-6pe8d: expected keep-not-older for equal epochs, got $(_pd 200 200)"

[ "$(_pd '' 200)" = "keep-unparseable" ] \
  && ok "ga-6pe8d: empty stale epoch → keep-unparseable (never touch what we can't verify)" \
  || bad "ga-6pe8d: expected keep-unparseable for empty input, got $(_pd '' 200)"

[ "$(_pd 'garbage' 200)" = "keep-unparseable" ] \
  && ok "ga-6pe8d: non-numeric stale epoch → keep-unparseable" \
  || bad "ga-6pe8d: expected keep-unparseable for non-numeric input, got $(_pd 'garbage' 200)"

# ── Scenario 3e3 (ga-iu9m/ga-enfe): graph.v2 workflow steps excluded from candidates ──
# ga-knfh ("Determine digest time range", a mol-digest-generate step) was dispatched as
# a code-build story 8x over 5.25h before being reclaimed each time — there is no repo
# to branch in, so the "implement -> /gate-done" doctrine this filter feeds into can
# never be satisfied. Such beads carry gc.root_bead_id (every step) or
# gc.formula_contract/gc.kind=workflow (the root itself, which has no root_bead_id since
# it IS the root) and are already serviced directly by whichever pool gc.routed_to names
# — Pilot must never treat them as buildable stories.
echo "Scenario 3e3 (ga-iu9m/ga-enfe): graph.v2 workflow step/root beads excluded from candidates"
STEP_BEAD='[{"id":"bd-step","assignee":null,"labels":[],"description":"x","metadata":{"gc.root_bead_id":"bd-root","gc.step_ref":"mol-x.step-y"}},{"id":"bd-normal","assignee":null,"labels":[],"description":"x","metadata":{}}]'
[ "$(_fc "$STEP_BEAD")" = '["bd-normal"]' ] && ok "ga-iu9m/ga-enfe: gc.root_bead_id step bead excluded; normal bug kept" || bad "ga-iu9m/ga-enfe: step-bead exclusion failed (got: $(_fc "$STEP_BEAD"))"

ROOT_BEAD='[{"id":"bd-root2","assignee":null,"labels":[],"description":"x","metadata":{"gc.formula_contract":"graph.v2","gc.kind":"workflow"}},{"id":"bd-normal2","assignee":null,"labels":[],"description":"x","metadata":{}}]'
[ "$(_fc "$ROOT_BEAD")" = '["bd-normal2"]' ] && ok "ga-iu9m/ga-enfe: workflow root bead (formula_contract+kind) excluded; normal bug kept" || bad "ga-iu9m/ga-enfe: root-bead exclusion failed (got: $(_fc "$ROOT_BEAD"))"

CONTROL_KIND_BEAD='[{"id":"bd-finalize","assignee":null,"labels":[],"description":"x","metadata":{"gc.kind":"workflow-finalize"}},{"id":"bd-normal3","assignee":null,"labels":[],"description":"x","metadata":{}}]'
[ "$(_fc "$CONTROL_KIND_BEAD")" = '["bd-normal3"]' ] && ok "ga-iu9m/ga-enfe: control-kind bead (workflow-finalize) excluded; normal bug kept" || bad "ga-iu9m/ga-enfe: control-kind exclusion failed (got: $(_fc "$CONTROL_KIND_BEAD"))"

UNRELATED_META='[{"id":"bd-has-meta","assignee":null,"labels":[],"description":"x","metadata":{"story.rig":"whatsapp_automation"}}]'
[ "$(_fc "$UNRELATED_META")" = '["bd-has-meta"]' ] && ok "ga-iu9m/ga-enfe: bead with unrelated metadata still dispatchable (no false-positive)" || bad "ga-iu9m/ga-enfe: false-positive — unrelated-metadata bead wrongly excluded (got: $(_fc "$UNRELATED_META"))"

echo "$_FC_FN" | grep 'gc.root_bead_id' >/dev/null && ok "_filter_candidates carries the gc.root_bead_id workflow-step exclusion clause" || bad "gc.root_bead_id exclusion clause missing from _filter_candidates"

# ── Scenario 3e3b (ga-vhzy1): _reconcile_empty_description_signal exempts graph.v2
# control beads from blocked:sem-descricao, mirroring _filter_candidates' own
# exemption above. _filter_candidates already keeps these off the dispatch queue
# (Scenario 3e3), but _reconcile_empty_description_signal runs BEFORE it in the
# pipe and lacked the same exemption — every graph.v2 root/step bead with an
# empty description (empty by design: they're direct-execution runbooks, not
# code-build specs) got flagged blocked:sem-descricao + mailed the Mayor, on
# every occurrence. Live repro: ga-5soui (mol-digest-generate's daily
# workflow-finalize step, gc.kind=workflow-finalize) fired this every run.
echo "Scenario 3e3b (ga-vhzy1): _reconcile_empty_description_signal exempts graph.v2 control beads from sem-descricao"
_RED_FN="$(grep '^log()' "$DISPATCHER")
$(sed -n '/^_reconcile_empty_description_signal() {/,/^}$/p' "$DISPATCHER")"
_red() { ( eval "$_RED_FN"; DRY_RUN=1; printf '%s' "$1" | _reconcile_empty_description_signal "dummydb" 2>&1 1>/dev/null ); }

RED_STEP='[{"id":"ga-5soui","description":"","labels":[],"created_by":"control-dispatcher","metadata":{"gc.root_bead_id":"ga-033hc","gc.kind":"workflow-finalize"}}]'
RED_OUT="$(_red "$RED_STEP")"
[ -z "$(printf '%s' "$RED_OUT" | grep 'WOULD add')" ] && ok "ga-vhzy1: graph.v2 workflow-finalize step with empty description is NOT flagged sem-descricao" || bad "ga-vhzy1: graph.v2 step wrongly flagged (got: $RED_OUT)"

RED_ROOT='[{"id":"ga-033hc","description":"","labels":[],"created_by":"mol-digest-generate","metadata":{"gc.formula_contract":"graph.v2","gc.kind":"workflow"}}]'
RED_OUT2="$(_red "$RED_ROOT")"
[ -z "$(printf '%s' "$RED_OUT2" | grep 'WOULD add')" ] && ok "ga-vhzy1: graph.v2 workflow root with empty description is NOT flagged sem-descricao" || bad "ga-vhzy1: graph.v2 root wrongly flagged (got: $RED_OUT2)"

RED_STALE='[{"id":"ga-5soui","description":"","labels":["blocked:sem-descricao"],"created_by":"control-dispatcher","metadata":{"gc.root_bead_id":"ga-033hc","gc.kind":"workflow-finalize"}}]'
RED_OUT3="$(_red "$RED_STALE")"
printf '%s' "$RED_OUT3" | grep 'WOULD remove.*ga-5soui' >/dev/null && ok "ga-vhzy1: already-mislabeled graph.v2 bead has the stale label scheduled for removal" || bad "ga-vhzy1: stale label not scheduled for removal (got: $RED_OUT3)"

RED_NORMAL='[{"id":"dc-abcde","description":"","labels":[],"created_by":"someone","metadata":{}}]'
RED_OUT4="$(_red "$RED_NORMAL")"
printf '%s' "$RED_OUT4" | grep 'WOULD add.*dc-abcde' >/dev/null && ok "ga-vhzy1: ordinary non-graph.v2 empty-description bead is STILL flagged (non-regression)" || bad "ga-vhzy1: non-regression broken -- ordinary empty-description bead not flagged (got: $RED_OUT4)"

# ── Scenario 3e4 (ga-nimyz): Pilot's own sling/dispatch-wrapper beads excluded ──
# Live reproduction: dispatching ga-4iw15 created sling bead ga-mr8ej
# (ga-4iw15.metadata.pilot.sling_bead=ga-mr8ej). ga-mr8ej inherited
# ctx:ready+exec:auto+lane:small+pilot:dispatched+story:in-flight from the
# sling-creation template — the EXACT label shape of a real dispatch
# candidate — and nothing on ga-mr8ej itself said "I am a dispatch wrapper,
# not a story". 26min later a sweep found it in the pool and dispatched a
# builder to "build" it, creating a SECOND sling bead (ga-xc3lg) with the
# same problem — a nested double-dispatch that would grow one level per
# sweep until claimed. Root cause: sling creation (dispatch_one, ~L6621-6627)
# wrote the FORWARD pointer (story.metadata.pilot.sling_bead=<sling-id>) but
# never a REVERSE one on the sling bead itself. Fix: every sling bead now
# gets pilot.sling_for=<parent-story-id> at creation, right after the
# phantom-bead verify confirms it exists in Dolt (same chokepoint timing as
# the forward pointer). This clause excludes any bead carrying that marker,
# at the SAME chokepoint as the gc.kind/gc.root_bead_id exclusion directly
# above (ga-iu9m/ga-enfe) — keep the select clause and the reason-trace
# mirror (~L2017) in sync, same lesson ga-3lsy1 already taught this function
# twice.
echo "Scenario 3e4 (ga-nimyz): Pilot's own sling/dispatch-wrapper beads excluded from candidates"
SLING_WRAPPER_BEAD='[{"id":"bd-sling","assignee":null,"labels":["ctx:ready","exec:auto","lane:small","pilot:dispatched","story:in-flight"],"description":"x","metadata":{"pilot.sling_for":"bd-parent-story"}},{"id":"bd-normal4","assignee":null,"labels":[],"description":"x","metadata":{}}]'
[ "$(_fc "$SLING_WRAPPER_BEAD")" = '["bd-normal4"]' ] && ok "ga-nimyz: sling-wrapper bead (pilot.sling_for, real ga-mr8ej label shape, open+unassigned) excluded; normal bug kept" || bad "ga-nimyz: sling-wrapper exclusion failed (got: $(_fc "$SLING_WRAPPER_BEAD"))"

# AC4 non-regression: a REAL story re-dispatched after gate:needs-fix legitimately
# keeps pilot:dispatched from a prior attempt but carries NO pilot.sling_for (it is
# not itself a sling bead) — must remain candidatable. Confirms the exclusion keys
# on the marker alone, never on pilot:dispatched — the bug report is explicit that
# pilot:dispatched cannot be the guard here (ga-mr8ej already carried it too), and
# that label is a durable, legitimately-reused marker on real re-dispatches (see
# gate-refix-sling-bead-closes-story-bead-stays-open).
REDISPATCH_STORY_BEAD='[{"id":"bd-redispatch","assignee":null,"labels":["pilot:dispatched"],"description":"x","metadata":{}}]'
[ "$(_fc "$REDISPATCH_STORY_BEAD")" = '["bd-redispatch"]' ] && ok "ga-nimyz AC4: real re-dispatched story (pilot:dispatched, no pilot.sling_for) stays candidatable" || bad "ga-nimyz AC4: false-positive — re-dispatched story wrongly excluded (got: $(_fc "$REDISPATCH_STORY_BEAD"))"

echo "$_FC_FN" | grep 'pilot.sling_for' >/dev/null && ok "_filter_candidates carries the pilot.sling_for sling-wrapper exclusion clause" || bad "pilot.sling_for exclusion clause missing from _filter_candidates"

# ── Scenario ga-nf4x5 (SECURITY): story:needs-approval is the Athos
# MERIT/legal sign-off gate — distinct from story:needs-human (an INFO-GAP:
# the bead itself is unbuildable) but must be excluded from auto-dispatch the
# same way. Near-miss: wa-6xn82 (a real LAI legal filing under Athos's CPF)
# carried story:needs-approval + an owner comment demanding human sign-off on
# legal merit, yet Pilot dispatched it (15:52) to the generic wa-worker pool
# with "No human review required" — only a worker manually reading the
# comment and refusing by hand stopped it from being filed. AC2 (ga-nf4x5):
# prove a bead with story:needs-approval + ctx:ready + exec:auto never
# appears as a dispatch candidate — neither via Pilot nor via the routed-pool
# probes that bypass Pilot entirely (ga-en2s).
echo "Scenario ga-nf4x5: story:needs-approval bead is excluded from the candidate pool (human merit/legal gate)"
NEEDS_APPROVAL='[{"id":"bd-needs-approval","assignee":null,"labels":["story:needs-approval","ctx:ready","exec:auto"],"description":"x"},{"id":"bd-approval-free","assignee":null,"labels":["ctx:ready","exec:auto"],"description":"x"}]'
[ "$(_fc "$NEEDS_APPROVAL")" = '["bd-approval-free"]' ] && ok "ga-nf4x5: story:needs-approval+ctx:ready+exec:auto bead excluded; clean sibling kept" || bad "ga-nf4x5: story:needs-approval bead leaked into candidates (SECURITY REGRESSION): $(_fc "$NEEDS_APPROVAL")"
echo "$_FC_FN" | grep '"story:needs-approval"' >/dev/null && ok "_filter_candidates carries the story:needs-approval clause" || bad "story:needs-approval clause missing from _filter_candidates"

# AC1(b)/AC2 cross-check: the routed-pool probes (wa-worker/ps-worker) must
# carry the SAME exclusion independently of _filter_candidates — they bypass
# Pilot's dispatch path entirely, so a fix in _filter_candidates alone would
# NOT have closed the wa-6xn82 near-miss (that bead was routed straight to
# the wa-worker pool, never touching _filter_candidates at all).
for _NF4X5_TMPL in wa-worker ps-worker; do
  _NF4X5_TMPL_PATH="$SELF_DIR/../../../agents/$_NF4X5_TMPL/prompt.template.md"
  if [ -f "$_NF4X5_TMPL_PATH" ]; then
    grep -q -- '--exclude-label "story:needs-approval"' "$_NF4X5_TMPL_PATH" \
      && ok "ga-nf4x5: $_NF4X5_TMPL routed-pool probe excludes story:needs-approval" \
      || bad "ga-nf4x5: $_NF4X5_TMPL routed-pool probe MISSING story:needs-approval exclusion (SECURITY REGRESSION)"
  else
    bad "ga-nf4x5: could not locate $_NF4X5_TMPL prompt.template.md to verify story:needs-approval exclusion (path: $_NF4X5_TMPL_PATH)"
  fi
done

# ── Scenario ga-3lsy1 (SAFETY): bare needs-human is the bug/tech-debt/task
# human-gate label — distinct from story:needs-human/story:needs-approval, which
# only apply to beads that went through the refino story:* lifecycle. Bugs never
# get that labeling, so their gate is the BARE `needs-human` (or its
# `needs-human-decision` sub-variant). Confirmed reproducible gap: ga-jwnye
# (issue_type=bug) carried `needs-human` from creation, with an explicit
# "Nao auto-despachar" body instruction, yet Pilot's BUGS_JSON -> _filter_candidates
# path dispatched it 4x anyway (02:40Z, 03:55Z, 05:40Z, and again at 08:45Z — the
# last dispatch AFTER a dog had already re-affirmed needs-human on the bead
# following a full investigation). _filter_candidates previously checked only
# story:needs-human/story:needs-approval, never the bare label — so every path
# that flows through it (BUGS_JSON, DEBT_JSON, TIER2_JSON, CTXREADY_JSON, and
# every per-rig RIG_BUGS/RIG_DEBT/RIG_FEATURES query) let a needs-human bug through.
echo "Scenario ga-3lsy1: bare needs-human bead is excluded from the candidate pool (bug/tech-debt human gate)"
NEEDS_HUMAN_BARE='[{"id":"bd-needs-human","assignee":null,"labels":["needs-human"],"description":"x"},{"id":"bd-human-free","assignee":null,"labels":[],"description":"x"}]'
[ "$(_fc "$NEEDS_HUMAN_BARE")" = '["bd-human-free"]' ] && ok "ga-3lsy1: bare needs-human bug excluded; clean sibling kept" || bad "ga-3lsy1: bare needs-human bead leaked into candidates (SAFETY REGRESSION): $(_fc "$NEEDS_HUMAN_BARE")"

echo "Scenario ga-3lsy1b: needs-human-decision sub-variant is also excluded (startswith, mirrors gate:needs-human treatment)"
NEEDS_HUMAN_DECISION='[{"id":"bd-needs-human-decision","assignee":null,"labels":["needs-human-decision"],"description":"x"},{"id":"bd-human-free2","assignee":null,"labels":[],"description":"x"}]'
[ "$(_fc "$NEEDS_HUMAN_DECISION")" = '["bd-human-free2"]' ] && ok "ga-3lsy1: needs-human-decision bug excluded; clean sibling kept" || bad "ga-3lsy1: needs-human-decision bead leaked into candidates (SAFETY REGRESSION): $(_fc "$NEEDS_HUMAN_DECISION")"

echo "$_FC_FN" | grep 'startswith("needs-human")' >/dev/null && ok "_filter_candidates carries the bare needs-human clause" || bad "bare needs-human clause missing from _filter_candidates"

# ── Scenario ga-1mqdz AC1: pilot:no-auto-dispatch must exclude candidacy STANDALONE ──
# Bug ga-1mqdz: pilot:no-auto-dispatch is the direct Mayor/human "stop dispatching
# this" opt-out (used to park a bead without a full story:* refino lifecycle — see
# context-check-dispatcher.sh's context_check_is_parked, its own canonical consumer)
# but _filter_candidates — the single chokepoint every candidate source funnels
# through — never checked it. Confirmed live via dolt_diff on the real incident
# beads (ga-t8274, ga-i0n83): pilot:no-auto-dispatch was added 5 DAYS before either
# was first selected as a dispatch candidate; only the ga-2n7xw hold/escalate cap's
# OWN 3rd-strike side effect (stamping gate:needs-human) finally stopped the loop —
# not the no-auto-dispatch label itself. The fixture deliberately ALSO carries
# ctx:ready+exec:auto (the previously-documented workaround) to prove the label now
# holds on its own, independent of that indirect mechanism.
echo "Scenario ga-1mqdz: pilot:no-auto-dispatch bead is excluded from the candidate pool standalone"
NO_AUTO_DISPATCH='[{"id":"bd-no-auto","assignee":null,"labels":["pilot:no-auto-dispatch","ctx:ready","exec:auto"],"description":"x"},{"id":"bd-auto-free","assignee":null,"labels":["ctx:ready","exec:auto"],"description":"x"}]'
[ "$(_fc "$NO_AUTO_DISPATCH")" = '["bd-auto-free"]' ] && ok "ga-1mqdz: pilot:no-auto-dispatch bead excluded even with ctx:ready+exec:auto present; clean sibling kept" || bad "ga-1mqdz: pilot:no-auto-dispatch bead leaked into candidates: $(_fc "$NO_AUTO_DISPATCH")"
echo "$_FC_FN" | grep '"pilot:no-auto-dispatch"' >/dev/null && ok "_filter_candidates carries the pilot:no-auto-dispatch clause" || bad "pilot:no-auto-dispatch clause missing from _filter_candidates"

# ── Scenario ga-rfpm9: bare "no-auto-dispatch" (no pilot: prefix) is a
# DIFFERENT jq string than pilot:no-auto-dispatch — silently unrecognized
# pre-fix even though it reads as an obvious synonym to whoever applies it.
# 8 live beads carried the bare form (confirmed via ga-qntfo, dispatched via
# sling ga-0ci7r 4 days after creation despite the bead's own body saying
# "para o Pilot não despachar isto"). Same fixture shape as ga-1mqdz directly
# above — ctx:ready+exec:auto deliberately present to prove the bare label
# alone now holds, same standalone-sufficiency bar.
echo "Scenario ga-rfpm9: bare no-auto-dispatch (no pilot: prefix) bead is ALSO excluded from the candidate pool standalone"
NO_AUTO_DISPATCH_BARE='[{"id":"bd-no-auto-bare","assignee":null,"labels":["no-auto-dispatch","ctx:ready","exec:auto"],"description":"x"},{"id":"bd-auto-free2","assignee":null,"labels":["ctx:ready","exec:auto"],"description":"x"}]'
[ "$(_fc "$NO_AUTO_DISPATCH_BARE")" = '["bd-auto-free2"]' ] && ok "ga-rfpm9: bare no-auto-dispatch bead excluded even with ctx:ready+exec:auto present; clean sibling kept" || bad "ga-rfpm9: bare no-auto-dispatch bead leaked into candidates: $(_fc "$NO_AUTO_DISPATCH_BARE")"
echo "$_FC_FN" | grep '"no-auto-dispatch"' >/dev/null && ok "_filter_candidates carries the bare no-auto-dispatch clause" || bad "bare no-auto-dispatch clause missing from _filter_candidates"
# Negative control: a label that merely SHARES the "no-auto-dispatch" substring
# without being an exact standalone label must NOT false-positive — the fix
# uses exact equality (. == "no-auto-dispatch"), not startswith/contains, so a
# differently-named label sharing the tail can't shadow through it.
NO_AUTO_DISPATCH_UNRELATED='[{"id":"bd-unrelated-tag","assignee":null,"labels":["team:no-auto-dispatch-followup","ctx:ready","exec:auto"],"description":"x"}]'
[ "$(_fc "$NO_AUTO_DISPATCH_UNRELATED")" = '["bd-unrelated-tag"]' ] && ok "ga-rfpm9: unrelated label merely containing the substring is NOT excluded (exact match, no over-match)" || bad "ga-rfpm9: over-matched an unrelated label sharing the no-auto-dispatch substring: $(_fc "$NO_AUTO_DISPATCH_UNRELATED")"

# AC1(b)/AC2 cross-check (mirrors ga-nf4x5): the routed-pool probes (wa-worker/
# ps-worker) must carry the SAME bare-needs-human exclusion independently of
# _filter_candidates — they bypass Pilot's dispatch path entirely, so a fix in
# _filter_candidates alone would not stop a needs-human bug from being picked up
# by an idle wa-worker/ps-worker's own routed-pool probe.
for _GA3LSY1_TMPL in wa-worker ps-worker; do
  _GA3LSY1_TMPL_PATH="$SELF_DIR/../../../agents/$_GA3LSY1_TMPL/prompt.template.md"
  if [ -f "$_GA3LSY1_TMPL_PATH" ]; then
    grep -q -- '--exclude-label "needs-human"' "$_GA3LSY1_TMPL_PATH" \
      && ok "ga-3lsy1: $_GA3LSY1_TMPL routed-pool probe excludes bare needs-human" \
      || bad "ga-3lsy1: $_GA3LSY1_TMPL routed-pool probe MISSING bare needs-human exclusion (SAFETY REGRESSION)"
    grep -q -- '--exclude-label "needs-human-decision"' "$_GA3LSY1_TMPL_PATH" \
      && ok "ga-3lsy1: $_GA3LSY1_TMPL routed-pool probe excludes needs-human-decision" \
      || bad "ga-3lsy1: $_GA3LSY1_TMPL routed-pool probe MISSING needs-human-decision exclusion (SAFETY REGRESSION)"
  else
    bad "ga-3lsy1: could not locate $_GA3LSY1_TMPL prompt.template.md to verify needs-human exclusion (path: $_GA3LSY1_TMPL_PATH)"
  fi
done

# ── Scenario 3e2e-h (ga-am6h): pilot:reclaim-count cap is STICKY, independent of
# pilot:held ─────────────────────────────────────────────────────────────────────
# ga-knfh incident: inflight-reclaim-guard exhausted the reclaim cap (3/3) at
# 18:10 but its gate:needs-human escalation did not land until 19:51 — a 1h41m
# gap during which the ONLY thing keeping the bead out of Pilot's candidate pool
# was the pilot:held 60min cooldown, which expired first and let Pilot
# re-dispatch (19:17, 19:40) a bead that had already exhausted its cap.
# _filter_candidates must exclude on pilot:reclaim-count alone, with no
# dependency on pilot:held being present or unexpired (ga-52s2 fix).
echo "Scenario 3e2e (ga-am6h): pilot:reclaim-count AT cap, no pilot:held label → must be SKIPPED (sticky, not cooldown-gated)"
RECLAIM_CAPPED='[{"id":"bd-capped","assignee":null,"labels":["story:approved","pilot:reclaim-count:3"],"description":"x"},{"id":"bd-free5","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$RECLAIM_CAPPED")" = '["bd-free5"]' ] && ok "ga-am6h: reclaim-count at cap excluded even with no pilot:held (sticky)" || bad "ga-am6h: capped bead leaked into candidates: $(_fc "$RECLAIM_CAPPED")"

echo "Scenario 3e2f (ga-am6h): pilot:reclaim-count ABOVE cap → must be SKIPPED (defensive, count can exceed cap)"
RECLAIM_ABOVE='[{"id":"bd-above-cap","assignee":null,"labels":["story:approved","pilot:reclaim-count:5"],"description":"x"}]'
case "$(_fc "$RECLAIM_ABOVE")" in
  *bd-above-cap*) bad "ga-am6h: reclaim-count above cap (5) leaked into candidates: $(_fc "$RECLAIM_ABOVE")" ;;
  *) ok "ga-am6h: reclaim-count above cap (5) excluded" ;;
esac

echo "Scenario 3e2g (ga-am6h): pilot:reclaim-count BELOW cap → still PASSED THROUGH (no regression for normal reclaim flow)"
RECLAIM_BELOW='[{"id":"bd-below-cap","assignee":null,"labels":["story:approved","pilot:reclaim-count:2"],"description":"x"}]'
case "$(_fc "$RECLAIM_BELOW")" in
  *bd-below-cap*) ok "ga-am6h: reclaim-count below cap (2 < 3) passes through" ;;
  *) bad "ga-am6h: below-cap bead incorrectly excluded: $(_fc "$RECLAIM_BELOW")" ;;
esac

echo "Scenario 3e2h (ga-am6h): no pilot:reclaim-count label at all → PASSED THROUGH (default/most-common case)"
RECLAIM_NONE='[{"id":"bd-no-reclaim","assignee":null,"labels":["story:approved"],"description":"x"}]'
case "$(_fc "$RECLAIM_NONE")" in
  *bd-no-reclaim*) ok "ga-am6h: no reclaim-count label → unaffected, passes through" ;;
  *) bad "ga-am6h: bead with no reclaim history incorrectly excluded: $(_fc "$RECLAIM_NONE")" ;;
esac

grep -qE 'pilot:reclaim-count:' "$DISPATCHER" && ok "_filter_candidates carries the pilot:reclaim-count clause"                      || bad "pilot:reclaim-count clause missing from _filter_candidates"

# ── Scenario 3e2i (ga-2lqv): engine-window:pending excluded from candidates ────
# ga-sm5p pattern: a builder finishes Phase-1 (code fix + green tests) and
# deliberately leaves the bug open with engine-window:pending because Phase-2
# (deploy) is batched with sibling bugs not yet ready. Pilot re-dispatched a
# SECOND builder onto the same bug ~3 min after the first dispatch closed — a
# pure no-op that burned a full dog-pool cycle re-verifying nothing had changed.
# _filter_candidates must exclude engine-window:pending the same way it excludes
# pilot:held, so the bead only re-enters the pool once whoever runs the batched
# deploy removes the label.
echo "Scenario 3e2i (ga-2lqv): engine-window:pending bead is excluded from the candidate pool (batched deploy hold)"
ENGWIN_PENDING='[{"id":"bd-engwin-pending","assignee":null,"labels":["story:approved","engine-window:pending"],"description":"x"},{"id":"bd-free6","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$ENGWIN_PENDING")" = '["bd-free6"]' ] && ok "ga-2lqv: engine-window:pending bead excluded; free story:approved kept (batched-deploy hold honored)" || bad "ga-2lqv: engine-window:pending not excluded (got: $(_fc "$ENGWIN_PENDING"))"
grep -qE '"engine-window:pending"' "$DISPATCHER" && ok "_filter_candidates carries the engine-window:pending clause" || bad "engine-window:pending clause missing from _filter_candidates"

# ── Scenario 3e2j (ga-spux4): story:awaiting-external-merge excluded from candidates ──
# ga-hqchm pattern: a fix already exists as an open PR against an external (non-rig)
# repo — fork -> PR -> upstream-review, no Gas Town gate watching it — but the signal
# lived only in a bead comment, invisible to this scan, so Pilot re-dispatched a fresh
# builder onto the SAME story 3x across ~4h even though the second dispatch had already
# fixed it and posted the PR upstream. _filter_candidates must exclude
# story:awaiting-external-merge the same static way it excludes engine-window:pending,
# so the bead only re-enters the pool once a human/Mayor sweep removes the label (after
# the external PR merges).
echo "Scenario 3e2j (ga-spux4): story:awaiting-external-merge bead is excluded from the candidate pool (external PR awaiting upstream merge)"
EXTPR_PENDING='[{"id":"bd-extpr-pending","assignee":null,"labels":["story:approved","story:awaiting-external-merge"],"description":"x"},{"id":"bd-free7","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$EXTPR_PENDING")" = '["bd-free7"]' ] && ok "ga-spux4: story:awaiting-external-merge bead excluded; free story:approved kept (external-PR hold honored)" || bad "ga-spux4: story:awaiting-external-merge not excluded (got: $(_fc "$EXTPR_PENDING"))"
grep -qE '"story:awaiting-external-merge"' "$DISPATCHER" && ok "_filter_candidates carries the story:awaiting-external-merge clause" || bad "story:awaiting-external-merge clause missing from _filter_candidates"

# ── Scenario 3e2l (ga-gzv7g): pinned excluded from candidates ─────────────────
# ga-sxbvj/ga-lvtqi pattern: the Mayor tags a bead `pinned` as a permanent
# preservation note (native Dog Context: "pinned... for permanent reference
# beads") but the bead also carried ctx:ready+exec:auto from creation — Pilot
# dispatched it as an ordinary Tier-2 feature story (empty AC/Estrela
# Guia/Equilíbrios, since the origin note was never that kind of bead). A dog
# caught it only by reading the full body before forcing a fake branch/
# gate-done. _filter_candidates must exclude pinned the same static way it
# excludes story:blocked/on-device, so a pinned note never re-enters the
# dispatch pool.
echo "Scenario 3e2l (ga-gzv7g): pinned bead is excluded from the candidate pool (permanent reference note, not build work)"
PINNED_NOTE='[{"id":"bd-pinned-note","assignee":null,"labels":["ctx:ready","exec:auto","pinned"],"description":"x"},{"id":"bd-free8","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$PINNED_NOTE")" = '["bd-free8"]' ] && ok "ga-gzv7g: pinned bead excluded; free story:approved kept (permanent-reference note honored)" || bad "ga-gzv7g: pinned not excluded (got: $(_fc "$PINNED_NOTE"))"
grep -qE '"pinned"' "$DISPATCHER" && ok "_filter_candidates carries the pinned clause" || bad "pinned clause missing from _filter_candidates"

# ── Scenario 3e2m (ga-4yii8z): gt:message excluded from candidates ────────────
# Same shape as ga-gzv7g's pinned fix, one label over: gt:message marks a
# self-continuity handoff/patrol note an agent leaves for itself across
# session cycling ("🤝 HANDOFF: Patrol cycling", "Context cycling. Check bd
# ready for pending work.") — not build work. Confirmed live: dc-etn4
# (gastown/refinery), dc-3okx (whatsapp_automation/refinery), dc-oq0g
# (whatsapp_automation/digo) were all dispatched via the TIER2 fallback
# ("no open bugs/tech-debt") as ordinary feature stories with empty AC/
# Estrela Guia/Equilíbrios (ga-f9j0iq/ga-bfkhmx/ga-o3y4uo slings) — one
# reached in_progress before the assigned dog read the full body and stood
# down. _filter_candidates must exclude gt:message the same static way it
# excludes pinned/story:blocked/on-device.
echo "Scenario 3e2m (ga-4yii8z): gt:message bead is excluded from the candidate pool (self-continuity handoff note, not build work)"
GT_MESSAGE_NOTE='[{"id":"bd-handoff-note","assignee":null,"labels":["gt:message","pilot:dispatched","story:in-flight"],"description":"x"},{"id":"bd-free9","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$GT_MESSAGE_NOTE")" = '["bd-free9"]' ] && ok "ga-4yii8z: gt:message bead excluded; free story:approved kept (handoff note honored)" || bad "ga-4yii8z: gt:message not excluded (got: $(_fc "$GT_MESSAGE_NOTE"))"
grep -qE '"gt:message"' "$DISPATCHER" && ok "_filter_candidates carries the gt:message clause" || bad "gt:message clause missing from _filter_candidates"

# ── Scenario 3e2n (gt-62hv3, ga-y6gjv): story:blocked must NOT veto a bead that
# ALSO carries gate:needs-fix / gate:fix-attempt:<N> ─────────────────────────
# Mayor-confirmed root cause (gt-62hv3): story:blocked is a static painel-
# display marker (Kanban-column signal only) that used to be an UNCONDITIONAL
# member of _filter_candidates' blocklist directly above (same family as
# pinned/gt:message). A bead carrying BOTH story:blocked (stamped for painel
# display) AND gate:needs-fix (stamped later when a gate review requested
# fixes) was dropped by the static story:blocked veto BEFORE it could ever
# reach _filter_built's OWN "except gate:needs-fix OR gate:fix-attempt:N"
# carve-out (this same file, ~L3987) — permanently stranding it, since that
# carve-out never got a chance to run. Real victim: ga-y6gjv, 4 reviewer-
# requested gate fixes since 2026-09-03, zero re-dispatch. Fix: story:blocked
# moved out of the blocklist into its own not-present-OR-exempted clause
# (same shape as the pilot:held clause, Scenario 3e2 above) using the EXACT
# same exemption predicate _filter_built already uses, so the two can never
# drift apart.
echo "Scenario 3e2n (gt-62hv3/ga-y6gjv): story:blocked+gate:needs-fix survives _filter_candidates; story:blocked ALONE still excluded"
BLOCKED_ONLY='[{"id":"bd-blocked-only","assignee":null,"labels":["story:approved","story:blocked"],"description":"x"},{"id":"bd-free10","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$BLOCKED_ONLY")" = '["bd-free10"]' ] && ok "gt-62hv3: story:blocked ALONE (no gate:needs-fix) still excluded — no regression" || bad "gt-62hv3: story:blocked-only exclusion regressed (got: $(_fc "$BLOCKED_ONLY"))"
BLOCKED_NEEDSFIX='[{"id":"bd-blocked-needsfix","assignee":null,"labels":["story:approved","story:blocked","gate:needs-fix"],"description":"x"},{"id":"bd-free11","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$BLOCKED_NEEDSFIX")" = '["bd-blocked-needsfix","bd-free11"]' ] && ok "gt-62hv3: story:blocked+gate:needs-fix now SURVIVES _filter_candidates (ga-y6gjv unstuck)" || bad "gt-62hv3: story:blocked+gate:needs-fix still wrongly excluded (got: $(_fc "$BLOCKED_NEEDSFIX"))"
BLOCKED_FIXATTEMPT='[{"id":"bd-blocked-fixattempt","assignee":null,"labels":["story:approved","story:blocked","gate:fix-attempt:2"],"description":"x"},{"id":"bd-free12","assignee":null,"labels":["story:approved"],"description":"x"}]'
[ "$(_fc "$BLOCKED_FIXATTEMPT")" = '["bd-blocked-fixattempt","bd-free12"]' ] && ok "gt-62hv3: story:blocked+gate:fix-attempt:N also survives (same exemption predicate as _filter_built)" || bad "gt-62hv3: story:blocked+gate:fix-attempt:N still wrongly excluded (got: $(_fc "$BLOCKED_FIXATTEMPT"))"
grep -qE 'index\("story:blocked"\)' "$DISPATCHER" && ok "_filter_candidates carries the story:blocked not-present-OR-exempted clause" || bad "story:blocked clause missing from _filter_candidates"

# ── Scenario 3e2k (ga-xdukc/ga-hd87d): DECISAO-titled / Athos-decide-phrased beads
# excluded via body-text veto, independent of labels ────────────────────────────
# wa-5ch02 ("DECISAO (Athos): classificacao deve pagar conexoes (R$0,32/CPF) ou
# basta o fetch lazy do outreach?", body: "So o Athos decide isso - e dinheiro por
# volume, nao escolha tecnica.") carried refino:policy-gap + story:refino-escalado
# but NEITHER story:needs-human NOR any gate:needs-human* label reached the bead —
# Pilot dispatched it with "No human review required" and only a workers manual
# refusal stopped an agent from deciding a real spend policy alone. The origin fix
# (auto-refino-dispatcher.sh escalate case now stamps story:needs-human
# deterministically) closes the gap at its source; this is the independent,
# label-blind safety net: a bead whose TITLE BEGINS WITH DECISAO/DECISION, or
# whose title+description says "so o Athos decide" (accent-insensitive), must
# never be dispatched, even with zero human-gate labels present.
echo "Scenario 3e2k (ga-xdukc): DECISAO-titled bead excluded even though its only label is refino:policy-gap; a sibling policy-gap bead with an ordinary title is still dispatchable"
DECISAO_TITLED='[{"id":"bd-decisao","assignee":null,"labels":["refino:policy-gap","story:refino-escalado"],"title":"DECISÃO (Athos): classificação deve pagar conexões (R$0,32/CPF) ou basta o fetch lazy do outreach?","description":"Só o Athos decide isso — é dinheiro por volume, não escolha técnica."},{"id":"bd-policygap-normal","assignee":null,"labels":["refino:policy-gap","story:refino-escalado"],"title":"Sub-decisão de escopo do split de epic","description":"fixture body — refino escalated for an unrelated scope question"}]'
[ "$(_fc "$DECISAO_TITLED")" = '["bd-policygap-normal"]' ] && ok "ga-xdukc: DECISAO-titled bead excluded by text alone; ordinary-titled refino:policy-gap sibling still dispatchable (the other 15 beads AC1 protects)" || bad "ga-xdukc: DECISAO-title veto failed (got: $(_fc "$DECISAO_TITLED"))"

echo "Scenario 3e2k-en (ga-xdukc): English DECISION-titled bead excluded, carries NO labels at all (pure text signal)"
DECISION_EN='[{"id":"bd-decision-en","assignee":null,"labels":[],"title":"DECISION: which vendor for the SMS gateway?","description":"fixture body"},{"id":"bd-keep-en","assignee":null,"labels":[],"title":"Fix pagination bug in the outreach dashboard","description":"fixture body"}]'
[ "$(_fc "$DECISION_EN")" = '["bd-keep-en"]' ] && ok "ga-xdukc: unlabeled DECISION-titled bead excluded by title text alone; unrelated bug kept" || bad "ga-xdukc: DECISION(en)-title veto failed (got: $(_fc "$DECISION_EN"))"

echo "Scenario 3e2k-body (ga-xdukc): body-only Athos-decide phrase excluded even with an unrelated title"
BODY_PHRASE='[{"id":"bd-body-phrase","assignee":null,"labels":[],"title":"Classificacao deve pagar conexoes por CPF","description":"So o Athos decide isso, nao e escolha tecnica."},{"id":"bd-keep-body","assignee":null,"labels":[],"title":"Fix pagination bug","description":"fixture body"}]'
[ "$(_fc "$BODY_PHRASE")" = '["bd-keep-body"]' ] && ok "ga-xdukc: body-only Athos-decide phrase excluded; unrelated bug kept" || bad "ga-xdukc: body-phrase veto failed (got: $(_fc "$BODY_PHRASE"))"

echo "Scenario 3e2k-benign (ga-xdukc): 'decision' as an ordinary mid-title word must NOT false-positive (regex anchored to title start, regression guard)"
BENIGN_DECISION_WORD='[{"id":"bd-benign-decision","assignee":null,"labels":[],"title":"Refactor the decision tree module in the pricing engine","description":"unrelated to any Athos approval, just an engineering refactor"}]'
[ "$(_fc "$BENIGN_DECISION_WORD")" = '["bd-benign-decision"]' ] && ok "ga-xdukc: mid-title 'decision' word NOT caught by the anchored veto (no over-broad regex)" || bad "ga-xdukc: REGRESSION — benign mid-title 'decision' word wrongly excluded (got: $(_fc "$BENIGN_DECISION_WORD"))"

echo "$_FC_FN" | grep -E 'DECIS\[' >/dev/null && ok "_filter_candidates carries the DECISAO/DECISION title-anchor clause" || bad "DECISAO/DECISION title-anchor clause missing from _filter_candidates"
echo "$_FC_FN" | grep -E 'athos decide' >/dev/null && ok "_filter_candidates carries the so-o-Athos-decide body-phrase clause" || bad "so-o-Athos-decide body-phrase clause missing from _filter_candidates"

# ── Scenario ga-fnnyy: 🚨 compliance/safety marker excluded via body-text veto,
# independent of labels ──────────────────────────────────────────────────────
# wa-qgft5: the Mayor wrote "🚨 PORTÃO DE COMPLIANCE — LGPD: expor dado de
# proprietário na ficha é exposição de dado pessoal. Checar ANTES de
# implementar, não depois." into a story description. auto-refino's own
# --description rewrite (a full replace, see auto-refino-dispatcher.sh
# REFINE_TASK) then silently deleted that paragraph, and with the dependency
# closed and the bead in story:approved, the reconciler alarmed that Pilot
# WASN'T dispatching it — i.e. the system was complaining that nobody had yet
# shipped unchecked personal-data exposure. Same belt-and-suspenders shape as
# the DECISAO veto directly above: a bead carrying a 🚨 line in title or
# description must never be dispatched, even with zero human-gate labels,
# because the ONE thing the label-based vetoes depend on (needs-human /
# pilot:no-auto-dispatch actually landing) is exactly what this daemon's own
# write-back can destroy before this filter ever runs.
echo "Scenario ga-fnnyy: 🚨-marked description excluded even with zero human-gate labels; clean sibling kept"
COMPLIANCE_MARKED='[{"id":"bd-compliance","assignee":null,"labels":["story:approved"],"title":"aplicar consulta-ao-vivo ao proprietario","description":"🚨 PORTAO DE COMPLIANCE — LGPD: expor dado de proprietario na ficha e exposicao de dado pessoal. Checar ANTES de implementar, nao depois."},{"id":"bd-clean","assignee":null,"labels":["story:approved"],"title":"fix pagination bug","description":"fixture body"}]'
[ "$(_fc "$COMPLIANCE_MARKED")" = '["bd-clean"]' ] && ok "ga-fnnyy: 🚨-marked bead excluded; clean sibling kept" || bad "ga-fnnyy: compliance-marker veto failed (got: $(_fc "$COMPLIANCE_MARKED"))"

echo "Scenario ga-fnnyy-title: 🚨 in TITLE alone (no description) also excludes, same title+description combined scan as the DECISAO/engine-rebuild vetoes"
TITLE_ONLY='[{"id":"bd-title-marker","assignee":null,"labels":[],"title":"🚨 needs legal review before shipping","description":"fixture body"},{"id":"bd-keep-title","assignee":null,"labels":[],"title":"Fix pagination bug","description":"fixture body"}]'
[ "$(_fc "$TITLE_ONLY")" = '["bd-keep-title"]' ] && ok "ga-fnnyy: 🚨-marked title excluded; unrelated bug kept" || bad "ga-fnnyy: title-only compliance-marker veto failed (got: $(_fc "$TITLE_ONLY"))"

echo "Scenario ga-fnnyy-noemoji: plain-language safety mention WITHOUT the 🚨 marker is NOT caught (marker-specific, not keyword-based — no over-broad regex)"
NO_EMOJI='[{"id":"bd-no-emoji","assignee":null,"labels":[],"title":"expose owner data on the ficha","description":"this touches personal data, compliance should look at it eventually"}]'
[ "$(_fc "$NO_EMOJI")" = '["bd-no-emoji"]' ] && ok "ga-fnnyy: no false-positive on safety-adjacent prose lacking the 🚨 marker" || bad "ga-fnnyy: REGRESSION — non-marked bead wrongly excluded (got: $(_fc "$NO_EMOJI"))"

echo "$_FC_FN" | grep -F '🚨' >/dev/null && ok "_filter_candidates carries the 🚨 compliance-marker clause" || bad "🚨 compliance-marker clause missing from _filter_candidates"

# ── Scenario OWN-GUARD (ga-htjni ext; wa-5wv49 / wa-xnuxd) ──────────────────────
# The reported systemic double-dispatch: a crew/human creates a bead intending to
# build it THEMSELVES and claims it (status=in_progress + assignee=<self>) — yet the
# Pilot still slung a PARALLEL wa-worker on the SAME bead. Root cause: the ga-htjni
# ownership guard's (b) branch blocked ONLY an assignee that resolves to a LIVE gc
# SESSION (exact grep -Fxq match) with a trustworthy roster — a self-claiming crew's
# assignee is session-suffixed (thies-wa-awispr9ofspp on both repro beads) so it never
# matched, and STATUS was never consulted at dispatch time. Signal (c) re-reads the
# bead FRESH from its OWNING store and refuses an external in_progress claim (or a
# raced terminal/blocked status), while still allowing the states that must dispatch.
# Extracted-function harness (mirrors _fc): stub bd/branch/session, assert the reason.
echo "Scenario OWN-GUARD (ga-htjni ext): guard refuses external in_progress crew self-claim, allows the legit states"
# ga-xohllv: _ownership_guard_should_refuse calls _beadid_branch_signal (signal a's
# in-flight check), which itself calls _beadid_matched_crew_branch_ref — neither was
# extracted here (Scenario ga-rcees further below has the proven-complete reference
# for this chain).
_OG_FN="$(awk '/^_ownership_guard_should_refuse\(\)/{f=1} /^_beadid_matched_crew_branch_ref\(\)/{f=1} /^_beadid_branch_signal\(\)/{f=1} f{print} f&&/^}$/{f=0}' "$DISPATCHER")"
# Also extract signal (d)'s helper so the guard's real composition is tested (not a
# stub). With PILOT_TEST_GATE_ACTIVE_BEADS UNDEFINED (the default in the (1)-(5)
# cases below) it short-circuits to the stubbed bd → empty → return 1 (no active
# gate artifact → allow), so signal (d) is inert there and (a)/(b)/(c) behave exactly
# as before. The (d1)-(d5) cases DEFINE the seam to exercise (d) hermetically.
_GATE_FN="$(awk '/^_beadid_has_active_gate_artifact\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
# ga-nqjgf0: OG_ACTIVE / OG_ROSTER_OK drive the two inputs signal (c) now reads — whether the
# assignee is a CONFIRMED-ACTIVE owner (_session_is_active_owner, the SAME predicate 46wq5's
# _filter_candidates and signal (b) use) and whether the roster can be trusted at all.
OG_ACTIVE=0; OG_ROSTER_OK=1
_og() { (
    eval "$_OG_FN"; eval "$_GATE_FN"
    SELF_BEAD_ID=""; _DEADWORKER_OK="$OG_ROSTER_OK"
    bd() { case "$*" in *" show "*) printf '%s' "${OG_BEAD_JSON:-}" ;; *) : ;; esac; }
    _beadid_has_crew_branch() { return 1; }   # no crew branch → signal (a) does not fire
    _beadid_branch_signal()   { return 1; }   # ga-8jxe1: signal (a)'s real entry point now — see below
    _session_is_live()        { return 1; }   # never a live session → isolate (c) from (b)
    _session_is_active_owner() { [ "$OG_ACTIVE" = "1" ]; }   # ga-46wq5: signal (b) now calls this, not _session_is_live — keep the isolation matched (ga-nqjgf0: signal (c) calls it too; OG_ACTIVE=1 makes the assignee a live owner)
    _beadid_mentioned_in_attached_session() { return 1; }   # isolate from (e) — has its own dedicated scenario below
    _ownership_guard_should_refuse "$1" "$2" "ignored-db"
); }

# (1) EXTERNAL CLAIM — in_progress + session-suffixed crew assignee that IS a confirmed-active
# owner, NO pilot fingerprint → REFUSE. (ga-nqjgf0: the owner must be LIVE for (c) to refuse —
# see (1b)/(1c); this is the case the clause exists for, a crew actually working the bead.)
OG_BEAD_JSON='[{"id":"wa-ext","status":"in_progress","assignee":"thies-wa-awispr9ofspp","labels":[],"metadata":{}}]'
OG_ACTIVE=1
_OG_R1="$(_og "wa-ext" '{"id":"wa-ext","assignee":"","status":"open","labels":[]}')"
OG_ACTIVE=0
case "$_OG_R1" in
  external-claim:thies-wa-awispr9ofspp@in_progress) ok "OWN-GUARD(1): external in_progress crew self-claim REFUSED (reason: $_OG_R1)" ;;
  *) bad "OWN-GUARD(1): external in_progress self-claim NOT refused (got: '$_OG_R1') — the double-dispatch bug is back" ;;
esac

# (1b) ga-nqjgf0 — the 46wq5 × htjni loop. 46wq5's _filter_candidates re-admits a bead whose
# in_progress assignee is NOT an active owner ("não é dono ativo"); signal (c) used to refuse the
# very same bead with external-claim:<that assignee>@in_progress because, for a named-crew
# assignee, it never asked whether that crew was alive (wa-3fx45f → batista-wa, a crew with NO
# session: readmitted every sweep, refused every sweep, forever). Same variable, opposite
# decisions. With a trustworthy roster that says "not an active owner", (c) must NOT refuse.
OG_BEAD_JSON='[{"id":"wa-ghost","status":"in_progress","assignee":"batista-wa","labels":[],"metadata":{}}]'
OG_ACTIVE=0; OG_ROSTER_OK=1
_OG_R1B="$(_og "wa-ghost" '{"id":"wa-ghost","assignee":"","status":"open","labels":[]}')"
[ -z "$_OG_R1B" ] && ok "OWN-GUARD(1b): in_progress claim by a crew that is NOT an active owner (trusted roster) is allowed — 46wq5 and htjni now agree (ga-nqjgf0)"                   || bad "OWN-GUARD(1b): claim by a non-active assignee still refused (got: '$_OG_R1B') — the 46wq5×htjni loop is back (readmitted by one, refused by the other)"

# (1c) the other side of the three-state: when the roster itself can't be trusted (unreadable /
# empty read), "no session found" is NOT evidence of "no owner" — keep the old, protective refusal.
OG_ACTIVE=0; OG_ROSTER_OK=0
_OG_R1C="$(_og "wa-ghost" '{"id":"wa-ghost","assignee":"","status":"open","labels":[]}')"
OG_ROSTER_OK=1
[ "$_OG_R1C" = "external-claim:batista-wa@in_progress" ] \
  && ok "OWN-GUARD(1c): untrustworthy roster → (c) keeps refusing an external in_progress claim (can't-know never releases a bead)" \
  || bad "OWN-GUARD(1c): with an unreadable roster the claim was NOT refused (got: '$_OG_R1C') — 'não consegui saber' must stay on the protective side"

# (1d) ga-nqjgf0 — same decision, REAL predicate (no stub): the guard must give the verdict
# _session_is_active_owner gives, on a real roster shape. A crew with a live active session
# (mila-wa) is refused; a crew absent from the roster (batista-wa — the wa-3fx45f case) and a
# crew that is only asleep (thies-wa) are not "active owners", so they must not be refused.
_SAO_FN="$(awk '/^_session_is_active_owner\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_og_real() { (
    eval "$_OG_FN"; eval "$_GATE_FN"; eval "$_SAO_FN"
    SELF_BEAD_ID=""; _DEADWORKER_OK=1
    PILOT_BEAD_STATE_PY_OVERRIDE="$(cd "$(dirname "$DISPATCHER")" && pwd)/../../../scripts/bead_state.py"
    _SESSION_META_JSON='{"mila-wa":{"state":"active","idle_minutes":2},"thies-wa":{"state":"asleep","idle_minutes":null}}'
    _ACTIVE_OWNER_IDS="mila-wa"
    bd() { case "$*" in *" show "*) printf '%s' "${OG_BEAD_JSON:-}" ;; *) : ;; esac; }
    _beadid_branch_signal()   { return 1; }
    _session_is_live()        { return 1; }
    _beadid_mentioned_in_attached_session() { return 1; }
    _ownership_guard_should_refuse "$1" "$2" "ignored-db"
); }
for _who in mila-wa batista-wa thies-wa; do
  OG_BEAD_JSON="[{\"id\":\"wa-real\",\"status\":\"in_progress\",\"assignee\":\"$_who\",\"labels\":[],\"metadata\":{}}]"
  _OG_R1D="$(_og_real "wa-real" '{"id":"wa-real","assignee":"","status":"open","labels":[]}')"
  case "$_who" in
    mila-wa)
      [ "$_OG_R1D" = "external-claim:mila-wa@in_progress" ] \
        && ok "OWN-GUARD(1d): real predicate — live active crew (mila-wa) refused" \
        || bad "OWN-GUARD(1d): live active crew mila-wa NOT refused (got: '$_OG_R1D')" ;;
    *)
      [ -z "$_OG_R1D" ] \
        && ok "OWN-GUARD(1d): real predicate — $_who (not an active owner) allowed, same verdict as 46wq5's filter" \
        || bad "OWN-GUARD(1d): $_who is not an active owner yet the guard refused (got: '$_OG_R1D') — 46wq5×htjni disagree" ;;
  esac
done

# (2) MAYOR ROUTING — assignee set but status=OPEN (imp20) → must NOT be refused by (c).
OG_BEAD_JSON='[{"id":"wa-may","status":"open","assignee":"batista-ps","labels":[],"metadata":{}}]'
_OG_R2="$(_og "wa-may" '{"id":"wa-may","assignee":"","status":"open","labels":[]}')"
[ -z "$_OG_R2" ] && ok "OWN-GUARD(2): Mayor-routed open+assignee bead allowed (imp20 preserved)" \
                 || bad "OWN-GUARD(2): open+assignee bead wrongly refused (got: '$_OG_R2') — would break imp20 routing"

# (3) PILOT-FINGERPRINTED ORPHAN — in_progress + pool assignee WITH pilot:dispatched → allow (reclaim owns it).
OG_BEAD_JSON='[{"id":"wa-orph","status":"in_progress","assignee":"wa-worker-adhoc-xyz","labels":["pilot:dispatched"],"metadata":{"pilot.dispatched_at":"123"}}]'
_OG_R3="$(_og "wa-orph" '{"id":"wa-orph","assignee":"","status":"open","labels":[]}')"
[ -z "$_OG_R3" ] && ok "OWN-GUARD(3): Pilot-fingerprinted orphan allowed (NEVERSTARTED/ga-e5yw2 reclaim owns it, no deadlock)" \
                 || bad "OWN-GUARD(3): fingerprinted orphan wrongly refused (got: '$_OG_R3') — would deadlock reclaim"

# (4) RACED TERMINAL STATUS — status=blocked (claimed past the snapshot), no assignee → REFUSE.
OG_BEAD_JSON='[{"id":"wa-blk","status":"blocked","assignee":"","labels":[],"metadata":{}}]'
_OG_R4="$(_og "wa-blk" '{"id":"wa-blk","assignee":"","status":"open","labels":[]}')"
[ "$_OG_R4" = "status:blocked" ] && ok "OWN-GUARD(4): raced status=blocked REFUSED (reason: $_OG_R4)" \
                                 || bad "OWN-GUARD(4): raced blocked status NOT refused (got: '$_OG_R4')"

# (5) NEVERSTARTED-RELEASED RESIDUE — in_progress but assignee cleared to "" , no fingerprint → allow (re-dispatchable).
OG_BEAD_JSON='[{"id":"wa-ns","status":"in_progress","assignee":"","labels":[],"metadata":{}}]'
_OG_R5="$(_og "wa-ns" '{"id":"wa-ns","assignee":"","status":"open","labels":[]}')"
[ -z "$_OG_R5" ] && ok "OWN-GUARD(5): in_progress+empty-assignee residue allowed (released bead re-dispatchable, no deadlock)" \
                 || bad "OWN-GUARD(5): empty-assignee residue wrongly refused (got: '$_OG_R5') — would strand NEVERSTARTED releases"

# Structural: the (c) external-claim clause is present in the live dispatcher source.
grep -qE 'external-claim:%s@in_progress' "$DISPATCHER" \
  && ok "OWN-GUARD: dispatcher carries the (c) external-claim clause" \
  || bad "OWN-GUARD: (c) external-claim clause missing from dispatcher"

# ── Scenario OWN-GUARD (d): live gate-handoff artifact refuses duplicate dispatch ──
# The recurring "open-during-gate-handoff" race (wa-0hnsi/wa-62qbd/wa-xnuxd/wa-1tb9b):
# a bead released to open+unassigned while its gate-submit is in flight gets a
# duplicate pool-worker (signals a/b/c are all blind to it). Signal (d) refuses when a
# live quality-gate marker/run is ACTIVELY processing the bead's branch. The CRITICAL
# constraint: a parked/terminal artifact (failed/error/needs-rebase/passed/superseded)
# must NOT count as active — the gate:needs-fix re-fix loop (whose only marker is
# failed/error) MUST still dispatch, else we reintroduce the deadlock the rig-scan /
# held-until fixes cured. Two layers: (d1)-(d2) test the guard composition via the seam;
# (d3)-(d8) test the function's ACTIVE-state whitelist against real artifact JSON.
echo "Scenario OWN-GUARD (d): gate-handoff refuses active gating, allows parked/terminal (re-fix stays dispatchable)"

# (d1) guard REFUSES when signal (d) reports an active artifact (seam DEFINES the bead).
OG_BEAD_JSON='[{"id":"wa-hoff","status":"open","assignee":"","labels":[],"metadata":{}}]'
_OG_D1="$(PILOT_TEST_GATE_ACTIVE_BEADS="wa-hoff" _og "wa-hoff" '{"id":"wa-hoff","assignee":"","status":"open","labels":[]}')"
[ "$_OG_D1" = "gating:active" ] && ok "OWN-GUARD(d1): active gate-handoff artifact REFUSED (reason: $_OG_D1)" \
                               || bad "OWN-GUARD(d1): active gate artifact NOT refused (got: '$_OG_D1') — dup-dispatch race open"

# (d2) guard ALLOWS when no active artifact (seam DEFINED but bead absent) → open+unassigned dispatches.
_OG_D2="$(PILOT_TEST_GATE_ACTIVE_BEADS="some-other" _og "wa-hoff" '{"id":"wa-hoff","assignee":"","status":"open","labels":[]}')"
[ -z "$_OG_D2" ] && ok "OWN-GUARD(d2): bead with no active gate artifact allowed (normal dispatch preserved)" \
                 || bad "OWN-GUARD(d2): non-gated bead wrongly refused (got: '$_OG_D2')"

# Function-level ACTIVE-state whitelist (real artifact JSON; seam unset → hits the jq path).
_GATE_FN="$(awk '/^_beadid_has_active_gate_artifact\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_gate() { (
    eval "$_GATE_FN"
    unset PILOT_TEST_GATE_ACTIVE_BEADS
    GC_CITY="ignored-city"
    bd() { case "$*" in *" list "*"source-bead:"*) printf '%s' "${GATE_ARTS_JSON:-}" ;; *) : ;; esac; }
    _beadid_has_active_gate_artifact "$1"
); }

# (d3) ACTIVE marker (reviewing) → gating (return 0).
GATE_ARTS_JSON='[{"id":"ga-w1","status":"open","labels":["type:quality-gate-marker","source-bead:wa-x","gate-status:reviewing"]}]'
_gate "wa-x" && ok "OWN-GUARD(d3): reviewing marker counts as ACTIVE gating" \
             || bad "OWN-GUARD(d3): reviewing marker missed — race would stay open"

# (d4) ACTIVE run (running) → gating (return 0).
GATE_ARTS_JSON='[{"id":"ga-w2","status":"open","labels":["type:quality-gate-run","source-bead:wa-x","gate-status:running"]}]'
_gate "wa-x" && ok "OWN-GUARD(d4): running gate-run counts as ACTIVE gating" \
             || bad "OWN-GUARD(d4): running run missed — race would stay open"

# (d5) RE-FIX loop: only a failed marker → NOT active → allow (MUST dispatch, the critical carve-out).
GATE_ARTS_JSON='[{"id":"ga-w3","status":"open","labels":["type:quality-gate-marker","source-bead:wa-x","gate-status:failed"]}]'
_gate "wa-x" && bad "OWN-GUARD(d5): failed marker wrongly ACTIVE — would DEADLOCK gate:needs-fix re-fix!" \
             || ok "OWN-GUARD(d5): failed marker NOT active → re-fix dispatch preserved (rig-scan/held-until intact)"

# (d6) errored marker → NOT active → allow (parked, re-dispatchable).
GATE_ARTS_JSON='[{"id":"ga-w4","status":"open","labels":["type:quality-gate-marker","source-bead:wa-x","gate-status:error"]}]'
_gate "wa-x" && bad "OWN-GUARD(d6): error marker wrongly ACTIVE — would strand recovery re-queue" \
             || ok "OWN-GUARD(d6): error marker NOT active → parked bead re-dispatchable"

# (d7) superseded/needs-rebase → NOT active → allow.
GATE_ARTS_JSON='[{"id":"ga-w5","status":"open","labels":["type:quality-gate-run","source-bead:wa-x","gate-status:superseded"]}]'
_gate "wa-x" && bad "OWN-GUARD(d7): superseded run wrongly ACTIVE" \
             || ok "OWN-GUARD(d7): superseded run NOT active → allowed"

# (d8) FAIL-OPEN: no artifacts at all → allow (a bad/empty gate read must never wedge dispatch).
GATE_ARTS_JSON='[]'
_gate "wa-x" && bad "OWN-GUARD(d8): empty gate read wrongly refused — would wedge dispatch" \
             || ok "OWN-GUARD(d8): empty gate artifact set → fail-open allow (dispatch never wedged)"

# Structural: signal (d) clause + its actively-processing whitelist live in the dispatcher source.
grep -qE 'gating:active' "$DISPATCHER" \
  && ok "OWN-GUARD: dispatcher carries the (d) gating:active clause" \
  || bad "OWN-GUARD: (d) gating:active clause missing from dispatcher"

# ── Scenario OWN-GUARD (e): attached-session live-mention (ga-48vb) ────────────
# Pilot's approved-story auto-dispatch and a live ATTACHED framework session
# (Mayor, or any other human-interactive session — pool workers/dogs are NEVER
# attached) deciding in-conversation to hand-implement the SAME story have no
# cross-visibility: the attached session's manual pickup never touches the bd
# bead's assignee/status at all. Concrete instance (2026-07-16, ga-n9bw): Mayor's
# attached session delegated implementation to a background subagent while Pilot
# independently dispatched a builder for the same story — zero bd footprint on
# Mayor's side, so signals (a)-(d) (all keyed off branch/assignee/status/gate-
# marker) were structurally blind to it. Signal (e) closes the gap with a
# heuristic (not authoritative) check: does a live attached session's recent
# output mention the candidate bead id?
echo "Scenario OWN-GUARD (e): guard refuses when an attached session's transcript mentions the candidate; allows otherwise"
_ATT_FN="$(awk '/^_beadid_mentioned_in_attached_session\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_og_e() { (
    eval "$_OG_FN"; eval "$_ATT_FN"
    SELF_BEAD_ID=""; _DEADWORKER_OK=1
    bd() { case "$*" in *" show "*) printf '%s' "${OG_BEAD_JSON:-}" ;; *) : ;; esac; }
    _beadid_has_crew_branch()          { return 1; }   # isolate (a), legacy name (kept for parity with _og() above)
    _beadid_branch_signal()            { return 1; }   # ga-xohllv/ga-8jxe1: signal (a)'s REAL entry point is this one
                                                         # now (_ownership_guard_should_refuse calls it directly, not
                                                         # _beadid_has_crew_branch) — without this stub the real,
                                                         # extracted _beadid_branch_signal runs and falls through to
                                                         # live git/_ownership_guard_repos, which this hermetic
                                                         # scenario never sets up (mirrors _og()'s own stub above).
    _beadid_has_active_gate_artifact() { return 1; }   # isolate (d)
    _session_is_live()                 { return 1; }   # isolate (b)/(c)
    _session_is_active_owner()         { return 1; }   # ga-46wq5: signal (b) now calls this, not _session_is_live
    _ownership_guard_should_refuse "$1" "$2" "ignored-db"
); }

# (e1) attached-session seam reports a mention → REFUSE.
OG_BEAD_JSON='[{"id":"wa-att","status":"open","assignee":"","labels":[],"metadata":{}}]'
_OG_E1="$(PILOT_TEST_ATTACHED_MENTION_BEADS="wa-att" _og_e "wa-att" '{"id":"wa-att","assignee":"","status":"open","labels":[]}')"
[ "$_OG_E1" = "attached-session:mention" ] && ok "OWN-GUARD(e1): attached-session mention REFUSED (reason: $_OG_E1)" \
                                            || bad "OWN-GUARD(e1): attached-session mention NOT refused (got: '$_OG_E1') — Mayor/Pilot double-dispatch reopened"

# (e2) seam defined but for a DIFFERENT bead → allow (normal dispatch preserved).
_OG_E2="$(PILOT_TEST_ATTACHED_MENTION_BEADS="some-other-bead" _og_e "wa-att" '{"id":"wa-att","assignee":"","status":"open","labels":[]}')"
[ -z "$_OG_E2" ] && ok "OWN-GUARD(e2): no attached-session mention allowed (normal dispatch preserved)" \
                 || bad "OWN-GUARD(e2): unmentioned bead wrongly refused (got: '$_OG_E2')"

# (e3) gate:needs-fix carve-out: same discipline as signal (a) (Scenario 22h /
# the ps-2w5d 40-min stall) — a noisy heuristic signal must not deadlock the
# autonomous gate-fix re-dispatch loop.
_OG_E3="$(PILOT_TEST_ATTACHED_MENTION_BEADS="wa-fix" _og_e "wa-fix" '{"id":"wa-fix","assignee":"","status":"open","labels":["gate:needs-fix"]}')"
[ -z "$_OG_E3" ] && ok "OWN-GUARD(e3): gate:needs-fix bead NOT refused despite attached-session mention (re-fix loop preserved)" \
                 || bad "OWN-GUARD(e3): gate:needs-fix bead wrongly refused (got: '$_OG_E3') — would reintroduce the ps-2w5d stall"

# (e4) control — same mention, WITHOUT gate:needs-fix → STILL refused (carve-out doesn't leak).
_OG_E4="$(PILOT_TEST_ATTACHED_MENTION_BEADS="wa-fix2" _og_e "wa-fix2" '{"id":"wa-fix2","assignee":"","status":"open","labels":["story:approved"]}')"
[ "$_OG_E4" = "attached-session:mention" ] && ok "OWN-GUARD(e4): non-needs-fix bead with a mention STILL refused (carve-out scoped correctly)" \
                                            || bad "OWN-GUARD(e4): carve-out over-applied to a non-needs-fix bead (got: '$_OG_E4')"

# Structural: signal (e) clause lives in the dispatcher source.
grep -qE 'attached-session:mention' "$DISPATCHER" \
  && ok "OWN-GUARD: dispatcher carries the (e) attached-session:mention clause" \
  || bad "OWN-GUARD: (e) attached-session:mention clause missing from dispatcher"

# ── Direct unit coverage: _beadid_mentioned_in_attached_session real matching ───
# The scenarios above drive (e) through its test seam only (composition test).
# These exercise the REAL cache + boundary-safe grep logic against fabricated
# session/peek data — no live gc, no live sessions, fully hermetic. Note:
# _gc_session_peek_output is stubbed directly (NOT the `gc` binary) because a
# `timeout <bin>` pipeline execs its argument directly and can't be intercepted
# by shadowing a shell function named after the binary.
echo "Scenario OWN-GUARD (e) unit: _beadid_mentioned_in_attached_session real matching logic"
_CACHE_FN="$(awk '/^_attached_session_peek_cache\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_ATT_FN2="$(awk '/^_beadid_mentioned_in_attached_session\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_attmention() { (
    eval "$_CACHE_FN"; eval "$_ATT_FN2"
    unset PILOT_TEST_ATTACHED_MENTION_BEADS
    GC_CITY="ignored-city"
    _SESSIONS_JSON="${ATT_SESSIONS_JSON:-{}}"
    _gc_session_peek_output() { printf '%s' "${ATT_PEEK_OUTPUT:-}"; }
    _beadid_mentioned_in_attached_session "$1"
); }

# NOTE: deliberately a non-Mayor alias — ga-lluq1 exempts the Mayor's own
# session from this cache (dedicated coverage in (u6)-(u8) below), so this
# generic matching-logic fixture uses a real crew/builder identity instead,
# to avoid being confounded by that exemption.
ATT_SESSIONS_JSON='{"sessions":[{"alias":"wa-worker-attached-1","closed":false,"attached":true}]}'

# (u1) real match: peek output mentions the bead id as a whole token AND
# carries work evidence (bd command) on the same line (ga-2pft1n: a bare
# mention alone no longer suffices — see (u9)-(u13) below).
ATT_PEEK_OUTPUT="🔨 ga-n9bw (engine-window) — bd claim ga-n9bw; implementando agora."
_attmention "ga-n9bw" && ok "OWN-GUARD(e-unit1): real cache/grep matches a mentioned bead id with work evidence" \
                      || bad "OWN-GUARD(e-unit1): real cache/grep missed a genuine mention with work evidence — signal (e) is inert"

# (u2) no mention → allow.
ATT_PEEK_OUTPUT="nothing relevant here"
_attmention "ga-n9bw" && bad "OWN-GUARD(e-unit2): false-positive match with no mention present" \
                      || ok "OWN-GUARD(e-unit2): no mention → allowed (fail-open preserved)"

# (u3) boundary safety: a LONGER id sharing the same prefix must not false-match.
ATT_PEEK_OUTPUT="working on ga-n9bwx today"
_attmention "ga-n9bw" && bad "OWN-GUARD(e-unit3): substring false-match on a longer id (ga-n9bwx matched query ga-n9bw)" \
                      || ok "OWN-GUARD(e-unit3): longer id sharing a prefix does NOT false-match (boundary-safe)"

# (u4) boundary safety: the id as a suffix of a longer token must not false-match.
ATT_PEEK_OUTPUT="see xga-n9bw for context"
_attmention "ga-n9bw" && bad "OWN-GUARD(e-unit4): substring false-match on a longer token (xga-n9bw matched query ga-n9bw)" \
                      || ok "OWN-GUARD(e-unit4): id as a token suffix does NOT false-match (boundary-safe)"

# (u5) no ATTACHED sessions at all (e.g. only pool workers live) → fail-open allow,
# and the peek wrapper must never even be consulted.
ATT_SESSIONS_JSON='{"sessions":[{"alias":"wa-worker-adhoc-1","closed":false,"attached":false}]}'
ATT_PEEK_OUTPUT="ga-n9bw"
_attmention "ga-n9bw" && bad "OWN-GUARD(e-unit5): fired with zero attached sessions — should never peek a non-attached worker" \
                      || ok "OWN-GUARD(e-unit5): zero attached sessions → fail-open allow, no spurious peek"

# ── ga-lluq1: Mayor session exemption from the attached-mention scan ───────────
# ROOT (found 2026-07-21, ga-t1ub9 starving ~30h + 3 reconciler alarms): the
# Mayor coordinates approved work in-conversation (triages/holds/comments) but
# by doctrine never hand-builds ('Mayor delega toda impl') — so its own
# transcript mentioning a bead must not be read as "an attached session owns
# this." Without the exemption, EVERY bead the Mayor merely discusses gets
# refused on every dispatch sweep for as long as the mention stays in its
# recent transcript window.

# (u6) a mention that appears ONLY in the MAYOR's attached session must NOT
# fire the signal.
ATT_SESSIONS_JSON='{"sessions":[{"alias":"gastown.mayor","closed":false,"attached":true}]}'
ATT_PEEK_OUTPUT="Mayor discussing ga-t1ub9 — holding for capacity, not building."
_attmention "ga-t1ub9" && bad "OWN-GUARD(e-unit6): Mayor-only mention wrongly fired signal (e) — ga-lluq1 regression, would starve approved beads the Mayor merely discusses" \
                       || ok "OWN-GUARD(e-unit6): Mayor-only mention does NOT fire signal (e) (ga-lluq1 fix)"

# (u7) control — the same bead ALSO mentioned via a live CREW/builder attached
# session present in the SAME roster as the Mayor must STILL fire the signal:
# the exemption excludes only the Mayor's own session from the peek roster,
# it is not a global cache bypass.
ATT_SESSIONS_JSON='{"sessions":[{"alias":"gastown.mayor","closed":false,"attached":true},{"alias":"wa-worker-1","closed":false,"attached":true}]}'
ATT_PEEK_OUTPUT="🔨 ga-t1ub9 — gc bd update ga-t1ub9 --claim; implementando agora."
_attmention "ga-t1ub9" && ok "OWN-GUARD(e-unit7): live crew mention with work evidence STILL fires signal (e) even when the Mayor is also attached (exemption scoped correctly, not a global cache bypass)" \
                       || bad "OWN-GUARD(e-unit7): crew mention wrongly suppressed when the Mayor is also attached — real owner protection lost"

# (u8) belt-and-suspenders: the Mayor identified ONLY by the double-underscore
# session_name form ("gastown__mayor", no alias/name populated) must ALSO be
# exempt — the exact alias-vs-session_name mismatch class already fixed once
# in quality-gate-guard.sh's session_matches_author (ga-ipf6).
ATT_SESSIONS_JSON='{"sessions":[{"session_name":"gastown__mayor","closed":false,"attached":true}]}'
ATT_PEEK_OUTPUT="ga-t1ub9 mentioned via session_name-only Mayor record"
_attmention "ga-t1ub9" && bad "OWN-GUARD(e-unit8): Mayor identified only by session_name still wrongly fired signal (e)" \
                       || ok "OWN-GUARD(e-unit8): Mayor identified only by session_name is ALSO exempt (ga-ipf6-class form covered)"

# ── ga-2pft1n: a bare mention is not ownership — require work evidence ────────
# ROOT (measured live, 2026-08-21): batista-wa's own accountability report to
# Athos named wa-1ccdz in a status table and in past-tense narration recounting
# an earlier mistake diagnosing the SAME bead. Neither line is the session
# doing anything to wa-1ccdz, but the OLD bare-token grep couldn't tell the
# difference and refused every Pilot sweep for as long as the report stayed in
# the 80-line peek window — a completely free (open, unassigned, no branch) P1
# bug starved 301 minutes behind a session merely writing ABOUT it. (u9)-(u11)
# reproduce the false-positive directly; (u12)-(u13) prove the evidence check
# still fires for genuine work and doesn't leak across lines.
ATT_SESSIONS_JSON='{"sessions":[{"alias":"batista-wa","closed":false,"attached":true}]}'

# (u9) prose-only STATUS TABLE row — half of the actual repro — must NOT fire.
ATT_PEEK_OUTPUT="| wa-1ccdz | Travadas | Mesmo erro (ja tinha corrigido ha pouco) | Aprovadas |"
_attmention "wa-1ccdz" && bad "OWN-GUARD(e-unit9): status-table row wrongly counted as ownership evidence (ga-2pft1n regression)" \
                        || ok "OWN-GUARD(e-unit9): status-table row naming the bead does NOT fire signal (e)"

# (u10) prose-only past-tense NARRATION — the other half of the actual repro —
# must NOT fire.
ATT_PEEK_OUTPUT="Cobranca justa -- e eu ja errei nisso uma vez hoje (o wa-1ccdz estava travado e eu dizia 'aguarda o pilot')."
_attmention "wa-1ccdz" && bad "OWN-GUARD(e-unit10): retrospective narration wrongly counted as ownership evidence (ga-2pft1n regression)" \
                        || ok "OWN-GUARD(e-unit10): past-tense narration naming the bead does NOT fire signal (e)"

# (u11) end-to-end: BOTH lines together, exactly as they appeared in the live
# transcript that produced the 301-minute stall — the direct regression test
# for ga-2pft1n.
ATT_PEEK_OUTPUT="Cobranca justa -- e eu ja errei nisso uma vez hoje (o wa-1ccdz estava travado e eu dizia 'aguarda o pilot').
| wa-1ccdz | Travadas | Mesmo erro (ja tinha corrigido ha pouco) | Aprovadas |"
_attmention "wa-1ccdz" && bad "OWN-GUARD(e-unit11): full live repro (narration + table row) still starves the bead (ga-2pft1n NOT fixed)" \
                        || ok "OWN-GUARD(e-unit11): full live repro (narration + table row) no longer fires signal (e) — ga-2pft1n fixed"

# (u12) positive control: the SAME session actually claiming the bead — a
# bd/gc invocation on the SAME line as the mention — must STILL fire. The fix
# narrows the signal, it must not neuter it.
ATT_PEEK_OUTPUT="bd claim wa-1ccdz"
_attmention "wa-1ccdz" && ok "OWN-GUARD(e-unit12): a real bd claim on the bead still fires signal (e)" \
                        || bad "OWN-GUARD(e-unit12): a real bd claim no longer fires signal (e) — fix over-tightened, signal (e) is now inert"

# (u13) precision guard: work evidence present ELSEWHERE in the cache (a
# different line, an unrelated bd command on an unrelated bead) must NOT leak
# into validating a bare mention of OUR bead on its own separate line — the
# evidence has to be co-located with the mention, not merely present
# somewhere in the transcript.
ATT_PEEK_OUTPUT="bd claim some-other-bead
| wa-1ccdz | Travadas | Mesmo erro (ja tinha corrigido ha pouco) | Aprovadas |"
_attmention "wa-1ccdz" && bad "OWN-GUARD(e-unit13): unrelated evidence on another line wrongly validated a bare mention (evidence check is not line-scoped)" \
                        || ok "OWN-GUARD(e-unit13): evidence on an unrelated line does NOT validate a bare mention elsewhere (line-scoped correctly)"

# ── Scenario 3f: pre-approval lifecycle stories are excluded (ga-w7wvm) ─────────
# The Pilot dispatches ONLY story:approved features; pre-approval lifecycle states
# (story:triage / story:unrefined / story:refinement-in-progress) and the terminal
# story:cancelled must NEVER be dispatched. tt-triage (P0, story:triage) and
# tt-mislabel (P0, story:approved+story:unrefined mid-transition) both leak into the
# candidate stream; the _filter_candidates blocklist guard must drop BOTH so the
# P1 keeper bug wins. If the guard is absent, a P0 pre-approval story wins the pick.
echo "Scenario 3f: pre-approval/in-triage stories must be excluded, keeper (P1 bug) dispatched"
LOG3F="$(run_dispatch "" 0 "" 0 1)"

if echo "$LOG3F" | grep "Lane picks — small: tt-triage" >/dev/null; then
  bad "LEAK: dispatched an in-triage story (tt-triage)"
else
  ok "did NOT dispatch the in-triage story (tt-triage)"
fi

if echo "$LOG3F" | grep "Lane picks — small: tt-mislabel" >/dev/null; then
  bad "LEAK: dispatched a mislabeled approved+unrefined story (tt-mislabel)"
else
  ok "did NOT dispatch the mislabeled approved+unrefined story (tt-mislabel)"
fi

if echo "$LOG3F" | grep "Lane picks — small: tt-keep" >/dev/null; then
  ok "dispatched the normal keeper bug (tt-keep) instead"
else
  bad "did not dispatch the keeper bug (tt-keep)"
fi

# ── Structural: every dispatch query block excludes type=epic natively ─────────
# Belt to the behavioral test: --exclude-type epic must appear in EVERY block
# that already excludes gate:needs-human (Tier 1 + Tier 2, HQ + rig paths) so an
# epic is never even fetched as a candidate.
echo "Structural: --exclude-type epic paired with gate:needs-human in all query blocks"
GNH_E=$(grep -c 'exclude-label "gate:needs-human"' "$DISPATCHER")
EPT=$(grep -c 'exclude-type epic' "$DISPATCHER")
if [ "$GNH_E" -gt 0 ] && [ "$EPT" -eq "$GNH_E" ]; then
  ok "--exclude-type epic present in all $GNH_E query block(s)"
else
  bad "exclusion count mismatch: gate:needs-human=$GNH_E exclude-type-epic=$EPT"
fi

# ── Scenario 4: stamp-based TTL recovery (ga-2azzj Defect A) ───────────────────
# Step-0 must measure claim age from the pilot.dispatching_at stamp, NOT
# updated_at. A FRESH claim on an OLD bead must NOT be released.
echo "Scenario 4: TTL recovery uses pilot.dispatching_at stamp, not updated_at"
NOW="$(date +%s)"
OLD_STAMP="$((NOW - 7200))"   # 2h old   → stale (TTL default 30m)
FRESH_STAMP="$((NOW - 60))"   # 1m young → fresh

# 4a: old stamp → release.
STALE_OLD='[{"id":"tt-stale","title":"x","description":"fixture body — context for veto test","status":"open","updated_at":"2020-01-01T00:00:00Z","labels":["story:approved","pilot:dispatching"],"metadata":{"pilot.dispatching_at":"'"$OLD_STAMP"'"}}]'
LOG4A="$(run_step0 "$STALE_OLD")"
if echo "$LOG4A" | grep "Releasing stale pilot:dispatching claim on tt-stale" >/dev/null; then
  ok "old stamp (age>TTL) → released the stale claim"
else
  bad "old stamp should have been released"
fi

# 4b: fresh stamp but ANCIENT updated_at → must KEEP (the actual Defect A repro).
STALE_FRESH='[{"id":"tt-fresh","title":"x","description":"fixture body — context for veto test","status":"open","updated_at":"2020-01-01T00:00:00Z","labels":["story:approved","pilot:dispatching"],"metadata":{"pilot.dispatching_at":"'"$FRESH_STAMP"'"}}]'
LOG4B="$(run_step0 "$STALE_FRESH")"
if echo "$LOG4B" | grep "claim is fresh.*tt-fresh\|tt-fresh.*claim is fresh" >/dev/null; then
  ok "fresh stamp + ancient updated_at → KEPT (Defect A fixed)"
else
  bad "fresh claim was not kept (Defect A regression)"
fi
if echo "$LOG4B" | grep "Releasing stale pilot:dispatching claim on tt-fresh" >/dev/null; then
  bad "REGRESSION: released a FRESH claim (the ga-8nu8x double-dispatch bug)"
else
  ok "did NOT release the fresh claim"
fi

# 4c: no stamp (legacy) → must stamp now, NOT release.
STALE_NOSTAMP='[{"id":"tt-legacy","title":"x","description":"fixture body — context for veto test","status":"open","updated_at":"2020-01-01T00:00:00Z","labels":["story:approved","pilot:dispatching"],"metadata":{}}]'
LOG4C="$(run_step0 "$STALE_NOSTAMP")"
if echo "$LOG4C" | grep "no pilot.dispatching_at stamp" >/dev/null; then
  ok "legacy claim with no stamp → stamped now, not released"
else
  bad "legacy claim path did not trigger stamp-now behavior"
fi
if echo "$LOG4C" | grep "Releasing stale pilot:dispatching claim on tt-legacy" >/dev/null; then
  bad "REGRESSION: released an un-stamped legacy claim (would re-dispatch fresh work)"
else
  ok "did NOT release the un-stamped legacy claim"
fi

# 4d: stale-sling liveness — a DEAD open sling (no branch, idle) must NOT block its bead's
# TTL-release / re-dispatch; a LIVE one (branch or fresh activity) must. The dead-builder
# HOL-block: ga-gbu87/ga-vp0c3 sat open 3 DAYS, no session/branch, blocking ga-wm12t/ga-a3lmo
# ("beads travadas em execução"). Both the TTL-release and the dedup guard now gate on this.
echo "Scenario 4d: _sling_is_live — dead open sling stops HOL-blocking, live one is kept"
_SIL_FN="$(awk '/^_sling_is_live\(\)/{g=1} g{print} g&&/^}$/{exit}' "$DISPATCHER")"
_sil() { ( eval "$_SIL_FN"; PILOT_TEST_DEAD_SLINGS="$1" _sling_is_live "$2" /tmp "" && echo LIVE || echo DEAD ); }
[ "$(_sil 'ga-dead' 'ga-dead')" = DEAD ] && ok "a dead sling → DEAD (releases the HOL-blocked bead)"     || bad "dead sling not detected"
[ "$(_sil 'ga-dead' 'ga-live')" = LIVE ] && ok "a sling not in the dead set → LIVE (kept, no false-release)" || bad "live sling misread as dead"
# inline grep (the `has` helper is defined later in the file, ~L1100 — not yet in scope here)
grep -qE '_sling_is_live\(\)'         "$DISPATCHER" && ok "_sling_is_live helper defined"                        || bad "_sling_is_live not defined"
grep -qE 'PILOT_STALE_SLING_SECONDS'  "$DISPATCHER" && ok "stale-sling idle window tunable (PILOT_STALE_SLING_SECONDS)" || bad "PILOT_STALE_SLING_SECONDS missing"
grep -qE 'DEAD sling .worker leaked'  "$DISPATCHER" && ok "TTL-release closes a dead sling + releases the claim"   || bad "TTL-release stale path missing"
grep -qE 'DEAD wrapper .worker leaked' "$DISPATCHER" && ok "dedup-guard closes a dead wrapper + dispatches fresh"  || bad "dedup-guard stale path missing"

# 4e: human-conversation protection — the dispatcher must NEVER pick a crew whose tmux session
# is ATTACHED (a human, ~always Athos, is conversing in it). 2026-06-22: a dispatch of wa-oxkg
# to peter-wa surfaced mid-conversation and hijacked Athos's thread. pick_pool_builder now skips
# an attached crew → the bead routes to a free peer or waits a sweep, never interrupts.
echo "Scenario 4e: a human-attached crew is never picked for dispatch (no conversation hijack)"
_CHE_FN="$(awk '/^_crew_session_human_engaged\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_che() { ( eval "$_CHE_FN"; PILOT_TEST_ATTACHED_CREWS="$1" _crew_session_human_engaged "$2" && echo ENGAGED || echo FREE ); }
[ "$(_che 'peter-wa thies-wa' 'peter-wa')" = ENGAGED ] && ok "an attached crew → ENGAGED (skipped from dispatch)"  || bad "attached crew not detected"
[ "$(_che 'peter-wa' 'mila-wa')" = FREE ]              && ok "a non-attached crew → FREE (still dispatchable)"     || bad "free crew misread as engaged"
grep -qE '_crew_session_human_engaged\(\)' "$DISPATCHER" && ok "_crew_session_human_engaged helper defined"        || bad "helper missing"
[ "$(grep -cE '_crew_session_human_engaged "\$crew" && continue' "$DISPATCHER")" -ge 2 ] && ok "engaged-skip wired in BOTH pick_pool_builder loops" || bad "engaged-skip not wired in both loops"

# ── Scenario 5: durable story:in-flight before claim release (ga-2azzj fix 1) ──
# The load-bearing fix. A real (non-dry) dispatch must confirm story:in-flight
# BEFORE removing pilot:dispatching. If in-flight can't be confirmed, it must
# abort and LEAVE pilot:dispatching on (so TTL recovery owns it) — never release.
echo "Scenario 5: durable story:in-flight gates the claim release (non-dry)"

# 5a: happy path — in-flight confirms, claim released after.
LOG5A="$(run_real_dispatch 0)"
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight was set"
else
  bad "story:in-flight was never set on the happy path"
fi
if grep -q "released tt-flight" "$STATE/releases.log" 2>/dev/null; then
  ok "pilot:dispatching released AFTER in-flight confirmed"
else
  bad "claim was not released on the happy path"
fi
if echo "$LOG5A" | grep "DURABLE-INFLIGHT FAILED" >/dev/null; then
  bad "happy path wrongly reported DURABLE-INFLIGHT FAILED"
else
  ok "no false in-flight failure on the happy path"
fi

# ga-e2n96 AC3: the durable sling/task bead must NEVER be created with an empty
# description. Before the fix, `gc sling <target> "$SLING_TITLE" --json` passed
# only a title — Description was unconditionally "" for every dispatch (bug
# reproduced live on the sling bead this very fix was dispatched through,
# ga-7ekr3). The fix pipes title+full dispatch prompt via --stdin instead.
if [ -f "$STATE/sling_stdin.txt" ]; then
  SLING_STDIN_LINES=$(wc -l < "$STATE/sling_stdin.txt" | tr -d ' ')
  SLING_STDIN_DESC=$(tail -n +2 "$STATE/sling_stdin.txt" 2>/dev/null | tr -d '[:space:]')
  if [ -n "$SLING_STDIN_DESC" ]; then
    ok "ga-e2n96 AC3: gc sling invoked with --stdin and a non-empty description ($SLING_STDIN_LINES lines total)"
  else
    bad "ga-e2n96 AC3 REGRESSION: gc sling --stdin payload has a title but an EMPTY description"
  fi
else
  bad "ga-e2n96 AC3 REGRESSION: gc sling was not invoked with --stdin at all — sling bead description is unconditionally empty (the original defect)"
fi

# 5b: failure injection — in-flight write swallowed → must NOT release the claim.
LOG5B="$(run_real_dispatch 1)"
if echo "$LOG5B" | grep "DURABLE-INFLIGHT FAILED on tt-flight" >/dev/null; then
  ok "unconfirmed in-flight → aborted hard with a loud error"
else
  bad "did not detect/announce the unconfirmed in-flight write"
fi
if grep -q "released tt-flight" "$STATE/releases.log" 2>/dev/null; then
  bad "REGRESSION: released the claim despite unconfirmed in-flight (re-dispatchable!)"
else
  ok "left pilot:dispatching ON for TTL recovery (no premature release)"
fi

# ── Scenario 5c/5d: pre-dispatch freshness re-check (ga-88g2) ──────────────────
# The ga-w5agg 9th-dispatch incident: the ga-zzrts claim-verify (Scenario 5's own
# happy path) passes clean, but gate:needs-human lands on the SAME bead later,
# during builder-target resolution — well before the actual sling/nudge. Without
# a re-check immediately before dispatch, Pilot sails through and dispatches a
# builder onto a bead the circuit breaker already parked for a human. The fix
# adds exactly that re-check; these scenarios prove it fails-before/passes-after.
echo "Scenario 5c: gate:needs-human landing mid-dispatch aborts BEFORE a builder is dispatched (ga-88g2)"

# 5c: escalation injected after the 1st `bd show` (the ga-zzrts claim-verify) —
# i.e. exactly the ga-w5agg race: clean at claim-verify time, escalated after.
LOG5C="$(run_real_dispatch_escalate 1)"
if echo "$LOG5C" | grep "ga-88g2:.*tt-flight now has gate:needs-human" >/dev/null; then
  ok "pre-dispatch re-check detected the mid-dispatch escalation and logged it"
else
  bad "REGRESSION: no ga-88g2 pre-dispatch re-check fired — the race is unguarded (would dispatch onto a circuit-broken bead, as ga-w5agg's 9th dispatch did)"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  bad "REGRESSION: story:in-flight was set despite the mid-dispatch escalation — the builder dispatch was NOT stopped"
else
  ok "story:in-flight was never set — dispatch correctly aborted before finalization"
fi
if echo "$LOG5C" | grep "Dispatch complete:" >/dev/null; then
  bad "REGRESSION: dispatch completed (builder notified) despite the mid-dispatch escalation"
else
  ok "no builder was notified — aborted before the sling/nudge step"
fi

# 5d: control — no escalation injected (FAKE_ESCALATE_AFTER_SHOWS unset) → the
# new re-check must be a pure no-op on the ordinary happy path (no false positive).
echo "Scenario 5d: control — no escalation → new re-check never false-positives (ga-88g2)"
LOG5D="$(run_real_dispatch_escalate "")"
if echo "$LOG5D" | grep "ga-88g2:" >/dev/null; then
  bad "REGRESSION: pre-dispatch re-check fired with no escalation injected (false positive)"
else
  ok "no false positive — re-check stayed silent on the plain happy path"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight still set normally when nothing escalated"
else
  bad "REGRESSION: adding the re-check broke the ordinary happy-path dispatch"
fi

# ── Scenario 5c2/5d2: gate:passed landing mid-dispatch (ga-l56lyax) ────────────
# Same TOCTOU window as 5c/5d, different label: the 19 candidate queries exclude
# gate:passed (ga-3h8l), but a bead that PASSES the gate between selection and
# dispatch (latency 4+ min, ga-88g2) was dispatched anyway — the re-check never
# looked at gate:passed. Each re-dispatch burned a dog session that found "nothing
# to build" and could not release the bead. 5c2 injects gate:passed after the 1st
# `bd show` (the claim-verify), 5d2 is the no-injection control.
echo "Scenario 5c2: gate:passed landing mid-dispatch aborts BEFORE a builder is dispatched (ga-l56lyax)"
LOG5C2="$(run_real_dispatch_gatepassed 1)"
if echo "$LOG5C2" | grep "ga-l56lyax:.*tt-flight now has gate:passed" >/dev/null; then
  ok "pre-dispatch re-check detected gate:passed landing mid-dispatch and logged it"
else
  bad "REGRESSION: no ga-l56lyax pre-dispatch re-check fired — a bead that already PASSED the gate is re-dispatched to a builder (ga-1p1i5jr.2/.3/.4, 01/11)"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  bad "REGRESSION: story:in-flight was set despite gate:passed — a builder was dispatched onto a bead that already passed the gate"
else
  ok "story:in-flight was never set — dispatch aborted before finalization"
fi
if echo "$LOG5C2" | grep "Dispatch complete:" >/dev/null; then
  bad "REGRESSION: dispatch completed (builder notified) despite gate:passed landing mid-dispatch"
else
  ok "no builder was notified — aborted before the sling/nudge step"
fi
if [ -f "$STATE/tt-flight.dispatching" ]; then
  bad "REGRESSION: pilot:dispatching claim was not released after the gate:passed abort (bead would stay held until the TTL)"
else
  ok "pilot:dispatching claim released after the gate:passed abort"
fi

echo "Scenario 5d2: control — no gate:passed → new re-check never false-positives (ga-l56lyax)"
LOG5D2="$(run_real_dispatch_gatepassed "")"
if echo "$LOG5D2" | grep "ga-l56lyax:" >/dev/null; then
  bad "REGRESSION: gate:passed re-check fired with no gate:passed injected (false positive)"
else
  ok "no false positive — gate:passed re-check stayed silent on the plain happy path"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight still set normally when nothing passed the gate"
else
  bad "REGRESSION: adding the gate:passed re-check broke the ordinary happy-path dispatch"
fi

echo "Scenario 5d3: near-miss label gate:passed-warn landing mid-dispatch is NOT gate:passed — whole-label match, no false park (ga-l56lyax)"
LOG5D3="$(run_real_dispatch_gatepassed 1 "gate:passed-warn")"
if echo "$LOG5D3" | grep "ga-l56lyax:" >/dev/null; then
  bad "REGRESSION: a gate:passed-warn label parked the bead — the re-check matches a SUBSTRING, not the whole gate:passed label (the candidate queries use --exclude-label, an exact match)"
else
  ok "gate:passed-warn did not trigger the gate:passed re-check (whole-label match)"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight set normally with a near-miss label — dispatch not aborted"
else
  bad "REGRESSION: dispatch aborted on a near-miss gate:passed-warn label"
fi

# ── Scenario 5e/5f/5g: Mayor out-of-band hold grace window (ga-pd7j) ─────────
# The ga-z6uo/ga-06um incident: Pilot auto-redispatches a gate:needs-fix bead
# once pilot:held/held-until is absent, but the Mayor's hold-disposition
# comment can land in the SAME builder-target-resolution window this suite
# already covers for label-based escalations (5c/5d above) — just via a
# comment instead of a label. These scenarios prove the new grace-window
# check defers dispatch on a fresh gastown__mayor comment, and stays silent
# otherwise (no comments; an old Mayor comment; a fresh non-Mayor comment).
echo "Scenario 5e: fresh gastown__mayor comment on a gate:needs-fix bead defers dispatch (ga-pd7j)"

# ga-8o56ie: a comment timestamp is read by the dispatcher against ITS OWN `date +%s` at dispatch time, so it has
# to be computed when the scenario runs — never once up front and reused. These used to be two variables set
# once here (_MH_RECENT/_MH_OLD, both derived from one `date +%s`) and read by 5e, 5g AND 5j; the six real
# dispatches from 5e through ga-rfpm9 take tens of seconds each on a loaded box, so by 5j the "30s-old" comment
# was past the 300s grace window and 5j failed with the exact shape of a real AC2 regression. A function, not a
# variable: there is nothing left for a later scenario to reuse stale.
_mh_ago() { date -u -r $(( $(date +%s) - $1 )) +%Y-%m-%dT%H:%M:%SZ; }   # ISO-8601 UTC, $1 seconds in the past

LOG5E="$(run_real_dispatch_mayorhold "[{\"author\":\"gastown__mayor\",\"text\":\"HOLD: engine-window disposition\",\"created_at\":\"$(_mh_ago 30)\"}]" 300)"
if echo "$LOG5E" | grep "ga-pd7j:.*tt-flight is gate:needs-fix with a gastown__mayor comment" >/dev/null; then
  ok "pre-dispatch re-check detected the fresh Mayor comment and logged it"
else
  bad "REGRESSION: no ga-pd7j Mayor-hold check fired — a fresh out-of-band hold would be raced onto a builder"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  bad "REGRESSION: story:in-flight was set despite the fresh Mayor comment — the builder dispatch was NOT stopped"
else
  ok "story:in-flight was never set — dispatch correctly deferred before finalization"
fi
if echo "$LOG5E" | grep "Dispatch complete:" >/dev/null; then
  bad "REGRESSION: dispatch completed (builder notified) despite the fresh Mayor comment"
else
  ok "no builder was notified — deferred before the sling/nudge step"
fi

echo "Scenario 5f: control — no comments at all → new re-check never false-positives (ga-pd7j)"
LOG5F="$(run_real_dispatch_mayorhold "" 300)"
if echo "$LOG5F" | grep "ga-pd7j:" >/dev/null; then
  bad "REGRESSION: Mayor-hold re-check fired with no comments injected (false positive)"
else
  ok "no false positive — re-check stayed silent with no comments present"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight still set normally when no Mayor comment is present"
else
  bad "REGRESSION: adding the Mayor-hold re-check broke the ordinary gate:needs-fix happy path"
fi

echo "Scenario 5g: control — old Mayor comment + fresh non-Mayor comment → still no false positive (ga-pd7j)"
LOG5G="$(run_real_dispatch_mayorhold "[{\"author\":\"gastown__mayor\",\"text\":\"old disposition\",\"created_at\":\"$(_mh_ago 3600)\"},{\"author\":\"dog-abc123\",\"text\":\"status update\",\"created_at\":\"$(_mh_ago 30)\"}]" 300)"
if echo "$LOG5G" | grep "ga-pd7j:" >/dev/null; then
  bad "REGRESSION: Mayor-hold re-check fired on a stale Mayor comment / fresh non-Mayor comment (false positive)"
else
  ok "no false positive — re-check correctly ignores expired Mayor comments and non-Mayor authors"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight still set normally when no IN-WINDOW Mayor comment is present"
else
  bad "REGRESSION: old-Mayor/fresh-non-Mayor comments incorrectly blocked dispatch"
fi

# ── Scenario 5h/5i: pilot:no-auto-dispatch mid-dispatch (ga-4iw15 AC1) ───────
# The ga-9uwbw incident: the Mayor posted an explicit hold — removed
# gate:needs-fix, added blocked:needs-remeasure + pilot:no-auto-dispatch — yet
# Pilot dispatched a builder 253s later anyway, because the late re-check
# (5c/5d above) only knew about 4 labels; pilot:no-auto-dispatch was never in
# that set even though _filter_candidates already excludes it at candidate-
# SELECTION time (ga-1mqdz) — the two chokepoints checked DIFFERENT lists.
# These scenarios prove the broadened re-check closes that gap and stays
# silent otherwise.
echo "Scenario 5h: pilot:no-auto-dispatch landing mid-dispatch aborts BEFORE a builder is dispatched (ga-4iw15 AC1)"

LOG5H="$(run_real_dispatch_noauto 1)"
if echo "$LOG5H" | grep "ga-4iw15:.*tt-flight.*pilot:no-auto-dispatch" >/dev/null; then
  ok "pre-dispatch re-check detected the mid-dispatch Mayor hold (pilot:no-auto-dispatch) and logged it"
else
  bad "REGRESSION: no ga-4iw15 pre-dispatch re-check fired for pilot:no-auto-dispatch — the ga-9uwbw race is still unguarded"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  bad "REGRESSION: story:in-flight was set despite the mid-dispatch pilot:no-auto-dispatch hold — the builder dispatch was NOT stopped"
else
  ok "story:in-flight was never set — dispatch correctly aborted before finalization"
fi
if echo "$LOG5H" | grep "Dispatch complete:" >/dev/null; then
  bad "REGRESSION: dispatch completed (builder notified) despite the mid-dispatch pilot:no-auto-dispatch hold"
else
  ok "no builder was notified — aborted before the sling/nudge step"
fi

echo "Scenario 5i: control — no pilot:no-auto-dispatch injected → new re-check never false-positives (ga-4iw15 AC1)"
LOG5I="$(run_real_dispatch_noauto "")"
if echo "$LOG5I" | grep "ga-4iw15:" >/dev/null; then
  bad "REGRESSION: pre-dispatch re-check fired with no pilot:no-auto-dispatch injected (false positive)"
else
  ok "no false positive — re-check stayed silent on the plain happy path"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight still set normally when nothing was held"
else
  bad "REGRESSION: adding the AC1 re-check broke the ordinary happy-path dispatch"
fi

# ── Scenario ga-rfpm9 (late re-check): bare "no-auto-dispatch" landing
# mid-dispatch is caught by the SAME _PREDISPATCH_HUMANGATE re-check as
# Scenario 5h above — same ga-9uwbw race, same chokepoint, bare-label alias
# only. Reuses run_real_dispatch_noauto's new second arg to inject the bare
# text instead of the prefixed one, through the real dispatch_one() path (not
# a reimplementation) — the same evidentiary bar as Scenario 5h/5i.
echo "Scenario ga-rfpm9 (late re-check): bare no-auto-dispatch landing mid-dispatch ALSO aborts before a builder is dispatched"
LOG5H_BARE="$(run_real_dispatch_noauto 1 "no-auto-dispatch")"
if echo "$LOG5H_BARE" | grep "ga-4iw15:.*tt-flight.*no-auto-dispatch" >/dev/null; then
  ok "pre-dispatch re-check also recognizes the bare no-auto-dispatch alias (ga-rfpm9)"
else
  bad "REGRESSION: bare no-auto-dispatch did not trip the ga-4iw15 pre-dispatch re-check (ga-rfpm9)"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  bad "REGRESSION: story:in-flight was set despite the mid-dispatch bare no-auto-dispatch hold"
else
  ok "story:in-flight was never set — dispatch correctly aborted (bare label, ga-rfpm9)"
fi
if echo "$LOG5H_BARE" | grep "Dispatch complete:" >/dev/null; then
  bad "REGRESSION: dispatch completed (builder notified) despite the mid-dispatch bare no-auto-dispatch hold"
else
  ok "no builder was notified — aborted before the sling/nudge step (bare label, ga-rfpm9)"
fi

# ── Scenario 5j/5k: Mayor grace window independent of gate:needs-fix (ga-4iw15 AC2) ──
# ga-pd7j's grace window only ever ran for gate:needs-fix beads (gated behind
# `grep -q gate:needs-fix`). AC2: the real signal is "the Mayor commented just
# now", not "the bead still carries label X" — the Mayor's correct hold action
# (removing gate:needs-fix as part of applying the hold) disarmed the guard
# built specifically to catch this race. A fresh out-of-band Mayor comment on
# ANY dispatch candidate — not just a gate-retry — must get the same one-sweep
# deferral.
echo "Scenario 5j: fresh gastown__mayor comment defers an ORDINARY (non gate:needs-fix) dispatch (ga-4iw15 AC2)"
LOG5J="$(run_real_dispatch_mayorhold "[{\"author\":\"gastown__mayor\",\"text\":\"HOLD: re-measure first\",\"created_at\":\"$(_mh_ago 30)\"}]" 300 0)"
if echo "$LOG5J" | grep "ga-pd7j:.*tt-flight has a gastown__mayor comment" >/dev/null; then
  ok "pre-dispatch re-check deferred an ordinary candidate on a fresh Mayor comment, independent of gate:needs-fix (AC2)"
else
  bad "REGRESSION: AC2 did not fire — the Mayor-grace window is still gated on gate:needs-fix, so a hold on any other kind of dispatch can still be raced"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  bad "REGRESSION: story:in-flight was set despite the fresh Mayor comment on a non-gate:needs-fix candidate"
else
  ok "story:in-flight was never set — dispatch correctly deferred before finalization"
fi

echo "Scenario 5k: control — ordinary candidate, NO Mayor comment, gate:needs-fix absent → still dispatches normally (ga-4iw15 AC2)"
LOG5K="$(run_real_dispatch_mayorhold "" 300 0)"
if echo "$LOG5K" | grep "ga-pd7j:" >/dev/null; then
  bad "REGRESSION: AC2 broadening false-positived on an ordinary candidate with no Mayor activity at all"
else
  ok "no false positive — broadened grace check stays silent with no Mayor comment present"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight still set normally for an ordinary candidate with no Mayor activity"
else
  bad "REGRESSION: AC2 broadening broke the ordinary non-gate:needs-fix happy path"
fi

# ── Scenario ga-e2n96: gate:needs-fix / gate:needs-remerge with ZERO feedback ──
# Bug: Pilot dispatched a builder with an EMPTY brief whenever gate:needs-fix
# carried no GATE-FEEDBACK comment — the shape left behind when a reconciler
# (ga-pa36 GAP-2) re-arms the label purely to trigger a re-submission, not
# because a reviewer rejected anything. The builder then either reimplements
# already-working code (a colliding second branch) or spins until TTL-reclaim.
# Fix: on zero feedback, never sling a builder — resubmit the bead's own
# existing branch straight to the gate, or escalate to gate:needs-human when no
# such branch exists. Either way the reason is logged, naming the bead (AC1).
echo "Scenario ga-e2n96(a): gate:needs-remerge + existing branch → resubmit to gate, no builder dispatched"
LOGE2N96A="$(run_dispatch_remerge "gate:needs-remerge" "tt-remerge")"
if echo "$LOGE2N96A" | grep "ga-e2n96:.*WOULD: resubmit.*tt-remerge" >/dev/null; then
  ok "ga-e2n96(a): resubmit-to-gate path chosen and logged, naming the bead"
else
  bad "ga-e2n96(a) REGRESSION: no resubmit-to-gate log line for tt-remerge with a matched branch"
fi
if echo "$LOGE2N96A" | grep "Dispatch complete:" >/dev/null; then
  bad "ga-e2n96(a) REGRESSION: a builder was dispatched despite zero feedback (empty-brief bug reproduced)"
else
  ok "ga-e2n96(a): no builder was dispatched — empty-brief dispatch correctly skipped"
fi

echo "Scenario ga-e2n96(b): gate:needs-remerge + NO existing branch → escalate to gate:needs-human, no builder dispatched"
LOGE2N96B="$(run_dispatch_remerge "gate:needs-remerge" "")"
if echo "$LOGE2N96B" | grep "ga-e2n96:.*WOULD: escalate.*tt-remerge" >/dev/null; then
  ok "ga-e2n96(b): escalate-to-human path chosen and logged, naming the bead"
else
  bad "ga-e2n96(b) REGRESSION: no escalate log line for tt-remerge with no matched branch"
fi
if echo "$LOGE2N96B" | grep "Dispatch complete:" >/dev/null; then
  bad "ga-e2n96(b) REGRESSION: a builder was dispatched despite zero feedback and no branch"
else
  ok "ga-e2n96(b): no builder was dispatched — empty-brief dispatch correctly skipped"
fi

echo "Scenario ga-e2n96(c): legacy bare gate:needs-fix (pre-fix label shape) + zero feedback + branch found → same resubmit safety net"
LOGE2N96C="$(run_dispatch_remerge "gate:needs-fix" "tt-remerge")"
if echo "$LOGE2N96C" | grep "ga-e2n96:.*WOULD: resubmit.*tt-remerge" >/dev/null; then
  ok "ga-e2n96(c): bare gate:needs-fix with zero feedback ALSO takes the safety net (covers pre-fix / already-in-flight beads)"
else
  bad "ga-e2n96(c) REGRESSION: bare gate:needs-fix + zero feedback fell through to blind builder dispatch"
fi
if echo "$LOGE2N96C" | grep "Dispatch complete:" >/dev/null; then
  bad "ga-e2n96(c) REGRESSION: a builder was dispatched for bare gate:needs-fix with zero feedback"
else
  ok "ga-e2n96(c): no builder was dispatched for the legacy bare-label shape"
fi

echo "Scenario ga-e2n96(d) CONTROL: gate:needs-fix + REAL feedback (>0 chars) still dispatches a builder normally (AC2, must not regress)"
LOGE2N96D="$(run_dispatch_remerge_with_feedback "gate:needs-fix")"
if echo "$LOGE2N96D" | grep "ga-e2n96:.*WOULD:" >/dev/null; then
  bad "ga-e2n96(d) REGRESSION: the zero-feedback guard fired despite REAL feedback being present — would break the whole gate-fix loop (AC2)"
else
  ok "ga-e2n96(d): zero-feedback guard stayed silent — real feedback takes the ordinary path"
fi
if echo "$LOGE2N96D" | grep "injecting reviewer feedback (6[0-9] chars)\|injecting reviewer feedback ([1-9][0-9]* chars)" >/dev/null; then
  ok "ga-e2n96(d): real feedback still gets injected into the builder brief, as before"
else
  bad "ga-e2n96(d) REGRESSION: real feedback was not injected (chars count wrong or missing)"
fi

# ── Scenario ga-x7m5rg: the branch lookup is THREE-state — "could not tell" must not escalate ──
# Bug (same helper, same family as ga-r7uec): _beadid_needs_remerge_branch returned
# 1 both for "every repo read, no branch" and for "could not read" (ls-remote
# failed/timed out, `gc rig list` failed, no git). The caller escalated on 1, so a
# flaky origin read stamped a good bead gate:needs-human and stopped it until the
# Mayor re-armed it. Now rc 2 = unknown → the caller touches NOTHING and skips the
# candidate (the sweep moves on). The helper's own matrix (every prefix, priority,
# decoys, ls-remote/rig-list failure) is in pilot-dispatcher.remerge-branch-match
# .selftest.sh; this proves the CALLER's reaction, including the writes it must NOT make.
echo "Scenario ga-x7m5rg(a): lookup could not be completed → no escalation, no resubmit, no builder (DRY_RUN log)"
LOGX7A="$(run_dispatch_remerge "gate:needs-remerge" "tt-remerge" "tt-remerge")"
if echo "$LOGX7A" | grep "ga-x7m5rg:.*tt-remerge.*could not be completed" >/dev/null; then
  ok "ga-x7m5rg(a): unknown lookup logged, naming the bead"
else
  bad "ga-x7m5rg(a): no 'could not be completed' warning for tt-remerge when the branch lookup was unreadable"
fi
if echo "$LOGX7A" | grep "ga-e2n96:.*WOULD:" >/dev/null; then
  bad "ga-x7m5rg(a) REGRESSION: an unreadable lookup was still turned into a resubmit/escalate decision"
else
  ok "ga-x7m5rg(a): neither 'WOULD: escalate' nor 'WOULD: resubmit' — an unreadable lookup decides nothing"
fi
if echo "$LOGX7A" | grep "Dispatch complete:" >/dev/null; then
  bad "ga-x7m5rg(a) REGRESSION: a builder was dispatched on an unreadable lookup"
else
  ok "ga-x7m5rg(a): no builder dispatched"
fi

# Real (non-dry) runs with a recording bd wrapper over the stateful shim, so the WRITES
# can be asserted (the base shim swallows label ops). The genuine-none run is the
# control: it must reach the escalation, or "no label written" below proves nothing.
RMG_SHIMBIN="$WORK/x7m5rg-bin"
mkdir -p "$RMG_SHIMBIN"; _st_shimdir_ready "$RMG_SHIMBIN"
cat > "$RMG_SHIMBIN/bd" <<RMG_BD_EOF
#!/usr/bin/env bash
echo "\$*" >> "\${PILOT_TEST_STATE:-/tmp/pilot-selftest-state}/bd-calls.log"
exec "$SHIMBIN/bd" "\$@"
RMG_BD_EOF
chmod +x "$RMG_SHIMBIN/bd"
ln -sf "$SHIMBIN/gc" "$RMG_SHIMBIN/gc"
ln -sf "$SHIMBIN/notify" "$RMG_SHIMBIN/notify"
run_remerge_real() { # $1=PILOT_TEST_REMERGE_BEADS  $2=PILOT_TEST_REMERGE_UNKNOWN_BEADS
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl" "$FIXCITY/.gc/pilot-dispatcher-stall.count"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$RMG_SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    PILOT_TEST_REMERGE_BEADS="${1:-}" \
    PILOT_TEST_REMERGE_UNKNOWN_BEADS="${2:-}" \
    FAKE_BUGS_JSON='[{"id":"tt-remerge","title":"Remerge fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["gate:needs-fix","gate:needs-remerge"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}
rmg_n() { local _c; _c=$(grep -cE "$1" "$STATE/bd-calls.log" 2>/dev/null) || _c=0; printf '%s' "${_c:-0}"; }

echo "Scenario ga-x7m5rg(b) CONTROL: lookup READ everything and found no branch → still escalates to gate:needs-human (real run)"
LOGX7B="$(run_remerge_real "" "")"
if [ "$(rmg_n 'label add tt-remerge gate:needs-human')" -ge 1 ] \
   && [ "$(rmg_n 'label remove tt-remerge gate:needs-fix')" -ge 1 ]; then
  ok "ga-x7m5rg(b): genuine none still escalates (gate:needs-human added, gate:needs-fix removed) — the harness reaches the write path"
else
  bad "ga-x7m5rg(b): genuine none did NOT escalate — harness broken or the escalation regressed; (c) below proves nothing. log tail: $(printf '%s' "$LOGX7B" | tail -3 | tr '\n' ' ' | cut -c1-300)"
fi

echo "Scenario ga-x7m5rg(c): lookup could not be completed → the bead's labels are NOT touched (real run)"
LOGX7C="$(run_remerge_real "tt-remerge" "tt-remerge")"
if echo "$LOGX7C" | grep "ga-x7m5rg:.*tt-remerge.*could not be completed" >/dev/null; then
  ok "ga-x7m5rg(c): harness reached the unknown-lookup branch in a real run (not a vacuous pass)"
else
  bad "ga-x7m5rg(c): the unknown-lookup branch was NEVER reached — the assertions below prove nothing. log tail: $(printf '%s' "$LOGX7C" | tail -3 | tr '\n' ' ' | cut -c1-300)"
fi
for _lbl in 'label add tt-remerge gate:needs-human' 'label remove tt-remerge gate:needs-fix' 'label remove tt-remerge gate:needs-remerge' 'label add tt-remerge gate:queued'; do
  if [ "$(rmg_n "$_lbl")" = "0" ]; then
    ok "ga-x7m5rg(c): no '$_lbl' written on an unreadable lookup"
  else
    bad "ga-x7m5rg(c) REGRESSION: '$_lbl' WAS written although the branch lookup could not be completed — a flaky origin read would strand or mis-route the bead"
  fi
done
if [ "$(rmg_n 'create ready-for-gate')" = "0" ]; then
  ok "ga-x7m5rg(c): no gate marker created"
else
  bad "ga-x7m5rg(c) REGRESSION: a gate marker was created on an unreadable lookup"
fi

# ── Scenario 6: source bead never carries dog routing (ga-ms1jm) ──────────────
# Double-dispatch regression: an older dispatcher slung the SOURCE bead by id,
# stamping gc.routed_to=<dog-pool> onto it. While story:in-flight (open +
# unassigned) the dog pool's engine ready-query — which does NOT exclude
# story:in-flight — re-claimed it, spawning a second builder on already-fixed
# work and pinning dog slots. ga-zzrts hardened the PILOT side (won't
# re-dispatch); this guards the DOG side: the dispatcher slings a SEPARATE task
# bead by title and defensively unsets gc.routed_to on the source bead at the
# dispatch transition. Structural assertions (grep the real dispatcher source —
# no live Dolt needed):
echo "Scenario 6: source bead never carries gc.routed_to (ga-ms1jm double-dispatch)"

if grep -q -- '--unset-metadata gc.routed_to' "$DISPATCHER"; then
  ok "transition defensively unsets gc.routed_to on the source bead"
else
  bad "REGRESSION: source bead not stripped of gc.routed_to (--unset-metadata missing)"
fi

if grep -qE 'sling[[:space:]]+"\$BUILDER_TARGET"[[:space:]]+"\$STORY_ID"' "$DISPATCHER"; then
  bad "REGRESSION: dispatcher slings the SOURCE bead by id (would stamp gc.routed_to on it)"
else
  ok "dispatcher does not sling the source bead by id"
fi

# ── Scenario 7: explicit prose-style dep is enforced (ga-do8jj) ───────────────
# tt-depblk is P0 AND oldest (would win the tie-break), but declares an OPEN
# explicit dep via story.depends_on_beads → must be HELD; tt-blkd (P0) dispatched.
# This is the exact gap behind ga-do8jj: ga-2e605 dispatched before its base
# ga-e72kf landed because the dep was prose-only, invisible to `bd blocked`.
echo "Scenario 7: tt-depblk has an OPEN explicit dep — must hold it and dispatch tt-blkd"
LOG7="$(run_dispatch "" 0 "tt-openbase")"

if echo "$LOG7" | grep "holding tt-depblk — explicit dep tt-openbase" >/dev/null; then
  ok "logged hold on the explicit-dep candidate"
else
  bad "did NOT log hold (expected 'holding tt-depblk — explicit dep tt-openbase')"
fi

if echo "$LOG7" | grep "Lane picks — small: tt-blkd" >/dev/null; then
  ok "dispatched tt-blkd (explicit-dep candidate correctly held back)"
else
  bad "did not pick tt-blkd while tt-depblk was held"
fi

if echo "$LOG7" | grep "Lane picks — small: tt-depblk" >/dev/null; then
  bad "REGRESSION: dispatched a candidate with an open explicit dep (tt-depblk)"
else
  ok "did NOT dispatch the explicit-dep candidate"
fi

# ── Scenario 8: explicit dep is CLOSED — no over-filtering (auto-clear) ────────
# Same candidate, but its explicit dep is closed → it must NOT be held, and
# being P0+oldest it now wins the dispatch. Proves the filter auto-clears once
# the dependency lands and does not over-block.
echo "Scenario 8: tt-depblk's explicit dep is CLOSED — must NOT hold, picks tt-depblk"
LOG8="$(run_dispatch "" 0 "tt-closedbase")"

if echo "$LOG8" | grep "holding tt-depblk" >/dev/null; then
  bad "over-filtered: held a candidate whose explicit dep is already closed"
else
  ok "no spurious hold when the explicit dep is closed"
fi

if echo "$LOG8" | grep "Lane picks — small: tt-depblk" >/dev/null; then
  ok "dispatched tt-depblk once its explicit dep was satisfied (auto-clear)"
else
  bad "did not pick tt-depblk after its explicit dep closed"
fi

# ── Scenario 9: dispatch-to-capacity fills ALL free slots in one sweep (ga-rk5va)
# Two small bug candidates (tt-blkd, tt-unblk), 5 free small slots, Dolt healthy →
# BOTH must dispatch in a single sweep (the user's "máxima lotação"), not one.
echo "Scenario 9: healthy Dolt + 2 candidates + free slots → dispatch BOTH in one sweep"
LOG9="$(run_capacity 10)"

if echo "$LOG9" | grep "Dolt health OK" >/dev/null; then
  ok "Dolt probed healthy via override seam (dispatch-to-capacity armed)"
else
  bad "did not arm dispatch-to-capacity on a healthy Dolt"
fi

if echo "$LOG9" | grep "Lane small: dispatched 2 this sweep" >/dev/null; then
  ok "dispatched BOTH small candidates in ONE sweep (dispatch-to-capacity)"
else
  bad "did NOT fill both slots in one sweep (expected 'Lane small: dispatched 2')"
fi

# ── Scenario 9b: the literal AC — 5 free small slots + 5 ready candidates → 5 ───
echo "Scenario 9b: 5 free slots + 5 candidates → dispatch ALL 5 in one sweep, never more"
LOG9B="$(run_capacity 10 "[]" 1 "$FIVE_SMALL_BUGS")"
if echo "$LOG9B" | grep "Lane small: dispatched 5 this sweep" >/dev/null; then
  ok "filled all 5 small slots in a single sweep (AC satisfied)"
else
  bad "did not dispatch all 5 (expected 'Lane small: dispatched 5')"
fi
if echo "$LOG9B" | grep -E "Lane small: dispatched ([6-9]|[1-9][0-9]+) this sweep" >/dev/null; then
  bad "REGRESSION: exceeded the small-lane cap of 5"
else
  ok "never exceeded the small-lane cap (MAX_SMALL=5)"
fi

# ── Scenario 10: Dolt saturation throttles to one dispatch per lane ────────────
# Same 2 candidates + free slots, but CPU override > ceiling → SATURATED at start.
# Must throttle to the legacy single dispatch (never add load to a hot data plane).
echo "Scenario 10: saturated Dolt → throttle to 1 dispatch/lane (constraint a backoff)"
LOG10="$(run_capacity 300)"

if echo "$LOG10" | grep "Dolt SATURATED at sweep start" >/dev/null; then
  ok "detected Dolt saturation at sweep start"
else
  bad "did not detect saturation (CPU override 300 > 200 ceiling)"
fi

if echo "$LOG10" | grep "Lane small: dispatched 1 this sweep" >/dev/null; then
  ok "throttled to a SINGLE dispatch under saturation (legacy-safe)"
else
  bad "did not throttle to 1 under saturation (capacity loop ignored the backoff)"
fi

if echo "$LOG10" | grep "Lane small: dispatched 2 this sweep" >/dev/null; then
  bad "REGRESSION: filled both slots while Dolt was saturated (added load to a hot server)"
else
  ok "did NOT fill multiple slots under saturation"
fi

# Scenario 10b: REGRESSION (2026-06-22 overnight pipeline stall). Latency is the AUTHORITATIVE
# health signal — high Dolt CPU with HEALTHY latency must NOT read as saturated. Chronic CPU
# 150-303% (amplified by memory pressure) was false-tripping the old cpu>200 ceiling → the
# Pilot throttled ALL dispatch to 0 for hours → nothing built/gated/delivered overnight.
echo "Scenario 10b: high CPU + healthy latency → NOT saturated (latency authoritative)"
_DS_FN="$(awk '/^_dolt_cpu\(\)/{c=1} c{print} c&&/^}$/{c=0} /^_dolt_saturated\(\)/{s=1} s{print} s&&/^}$/{exit}' "$DISPATCHER")"
_ds() { ( eval "$_DS_FN"; PILOT_DOLT_LATENCY_MAX_MS=2500; PILOT_DOLT_CPU_MAX=200; \
          DOLT_LATENCY_MS="$1" PILOT_DOLT_CPU_OVERRIDE="$2" _dolt_saturated && echo SAT || echo OK ); }
[ "$(_ds 62 303)" = OK ]   && ok "lat=62ms cpu=303% → healthy (the exact overnight bug, fixed)" || bad "lat=62 cpu=303 still SATURATED (bug)"
[ "$(_ds 3000 50)" = SAT ] && ok "lat=3000ms → saturated (real storm still caught)"             || bad "high latency not caught"
[ "$(_ds '' 303)" = SAT ]  && ok "latency blind + cpu=303% → saturated (CPU fallback)"          || bad "CPU fallback broken"
[ "$(_ds '' '')" = SAT ]   && ok "both probes blind → saturated (fail-safe)"                    || bad "fail-safe broken"

# ga-hzt7: DOLT_SAT_REASON must distinguish "measured and over threshold" from
# "probe returned nothing" — the decision above is unchanged (fail-safe stays
# fail-safe), but callers use this reason to log the two cases distinctly so an
# operator can tell "Dolt was actually hot" from "the health probe itself broke".
_dsr() { ( eval "$_DS_FN"; PILOT_DOLT_LATENCY_MAX_MS=2500; PILOT_DOLT_CPU_MAX=200; \
           DOLT_LATENCY_MS="$1" PILOT_DOLT_CPU_OVERRIDE="$2" _dolt_saturated >/dev/null 2>&1; \
           printf '%s' "$DOLT_SAT_REASON" ); }
[ "$(_dsr 62 303)" = healthy ]    && ok "reason=healthy for lat=62ms cpu=303%"        || bad "reason wrong for healthy case: $(_dsr 62 303)"
[ "$(_dsr 3000 50)" = latency ]   && ok "reason=latency for real latency storm"       || bad "reason wrong for latency case: $(_dsr 3000 50)"
[ "$(_dsr '' 303)" = cpu ]        && ok "reason=cpu for CPU-fallback saturation"      || bad "reason wrong for cpu case: $(_dsr '' 303)"
[ "$(_dsr '' '')" = unreadable ]  && ok "reason=unreadable when both probes blind (ga-hzt7)" || bad "reason wrong for blind probes: $(_dsr '' '')"

# Full-script proof: with BOTH override seams unset, _dolt_probe falls through to
# the real `gc dolt health` call — the SHIMBIN gc shim has no "dolt health" case,
# so it prints nothing and exits 0, reproducing the exact ga-hzt7 field symptom
# (probe returns no signal) end-to-end. Must still throttle (fail-safe preserved)
# but log the NEW distinct message, not the old "Dolt SATURATED ... latency=?ms"
# text that conflated probe failure with genuine saturation.
echo "Scenario 10c: blind Dolt probe (no override) → fail-safe throttle, DISTINCT log line"
: > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
reset_state
# Mirrors run_capacity's env block exactly, EXCEPT it omits
# PILOT_DOLT_LATENCY_OVERRIDE_MS / PILOT_DOLT_CPU_OVERRIDE entirely — the script's
# own top-level `"${VAR:-}"` defaults (pilot-dispatcher.sh, ga-rk5va section) make
# that safe under `set -u`, and it's the only way to reach the REAL `_dolt_probe`
# code path: with the overrides absent, `[ -n "$PILOT_DOLT_LATENCY_OVERRIDE_MS" ]`
# is false, so it shells out to `gc dolt health` — the SHIMBIN gc shim has no
# "dolt health" case (falls to its `*)` no-op), so it prints nothing and exits 0,
# reproducing the exact ga-hzt7 field symptom (probe returns no signal) end-to-end.
LOG10C="$(env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_FRAMEWORK_DOG_EXEMPT="${PILOT_FRAMEWORK_DOG_EXEMPT:-}" \
    PILOT_PATH_RIG_GUARD="${PILOT_PATH_RIG_GUARD:-}" \
    PILOT_MISSING_FILE_GUARD="${PILOT_MISSING_FILE_GUARD:-}" \
    PILOT_TEST_RIG_HAS_FILE="${PILOT_TEST_RIG_HAS_FILE:-}" \
    FAKE_INFLIGHT_JSON="[]" \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="" \
    FAKE_SESSIONS_JSON="" \
    FAKE_SLING_ASSIGNEES="" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log")"
if echo "$LOG10C" | grep "Dolt health UNREADABLE at sweep start" >/dev/null; then
  ok "blind probe logs the distinct UNREADABLE message"
else
  bad "blind probe did not log UNREADABLE (still conflating probe-failure with saturation?)"
fi
if echo "$LOG10C" | grep "Dolt SATURATED at sweep start" >/dev/null; then
  bad "REGRESSION: blind probe logged the genuine-saturation message (ambiguous with a real Dolt storm)"
else
  ok "blind probe did NOT log the genuine-saturation message (no longer ambiguous)"
fi
if echo "$LOG10C" | grep "Lane small: dispatched 1 this sweep" >/dev/null; then
  ok "blind probe still throttled to 1 dispatch/lane (fail-safe decision unchanged)"
else
  bad "blind probe did not throttle (fail-safe decision regressed — this would be dangerous)"
fi

# ── Scenario 10b: feature switch off → legacy single-pick even when healthy ────
echo "Scenario 10b: DISPATCH_TO_CAPACITY=0 → single dispatch even on a healthy Dolt"
LOG10B="$(run_capacity 10 "[]" 0)"
if echo "$LOG10B" | grep "Lane small: dispatched 1 this sweep" >/dev/null; then
  ok "feature-off honored (legacy one-per-lane)"
else
  bad "DISPATCH_TO_CAPACITY=0 did not fall back to single dispatch"
fi

# ── Scenario 11: stale in-flight bead is NOT counted as a live slot occupant ───
# One fresh + one stale (>2h untouched) in-flight bead. The stale one must be
# dropped from the slot count (16h-stuck-session bug) — freeing its slot — while
# the fresh one still occupies. It must NOT be re-dispatched (just not counted).
echo "Scenario 11: stale in-flight (>2h) freed from slot count (constraint c)"
NOW_ISO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
STALE_ISO="$(date -u -v-3H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '3 hours ago' +%Y-%m-%dT%H:%M:%SZ)"
INFLIGHT="[{\"id\":\"if-fresh\",\"labels\":[\"story:in-flight\"],\"updated_at\":\"$NOW_ISO\"},{\"id\":\"if-stale\",\"labels\":[\"story:in-flight\"],\"updated_at\":\"$STALE_ISO\"}]"
LOG11="$(run_capacity 10 "$INFLIGHT")"

if echo "$LOG11" | grep "Stale in-flight: 1 bead" >/dev/null; then
  ok "detected the stale in-flight occupant"
else
  bad "did not detect the stale in-flight occupant"
fi

if echo "$LOG11" | grep "live=1 (raw=2 stale=1 age=1 dead=0)" >/dev/null; then
  ok "slot count corrected: 1 live occupant, 1 stale freed (age)"
else
  bad "slot count not corrected (expected 'live=1 (raw=2 stale=1 age=1 dead=0)')"
fi

if echo "$LOG11" | grep "Stale ids: if-stale" >/dev/null; then
  ok "named the stale bead (if-stale)"
else
  bad "did not name the stale bead id"
fi

if echo "$LOG11" | grep "Stale ids:.*if-fresh" >/dev/null; then
  bad "REGRESSION: treated the FRESH bead as stale (would over-free slots)"
else
  ok "fresh bead correctly kept as a live occupant"
fi

# ── Scenario 12: dead-worker in-flight bead is NOT counted as a live slot ─────
# (ga-e5yw2) Three FRESH in-flight beads (none age-stale) whose builder sessions
# differ: one's sling-task assignee is a DEAD session (absent from the roster),
# one's is LIVE, one's sling-task has NO assignee. Only the dead-worker bead must
# be freed from the slot count; the live and the unresolved (no-assignee) ones
# must be kept (fail-safe: never over-free). Proves the raw=N-vs-real over-count
# that throttled dispatch with a free lane is corrected.
echo "Scenario 12: dead-worker in-flight freed from slot count (ga-e5yw2)"
NOW_ISO12="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
INFLIGHT12="[\
{\"id\":\"if-dead\",\"labels\":[\"story:in-flight\"],\"updated_at\":\"$NOW_ISO12\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-dead\"}},\
{\"id\":\"if-live\",\"labels\":[\"story:in-flight\"],\"updated_at\":\"$NOW_ISO12\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-live\"}},\
{\"id\":\"if-noassg\",\"labels\":[\"story:in-flight\"],\"updated_at\":\"$NOW_ISO12\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-none\"}}]"
SESSIONS12='{"sessions":[{"session_name":"live-sess","template":"gastown.dog","closed":false}]}'
SLINGMAP12='{"tt-sling-dead":"dead-sess","tt-sling-live":"live-sess","tt-sling-none":""}'
LOG12="$(run_capacity 10 "$INFLIGHT12" 1 "" "$SESSIONS12" "$SLINGMAP12")"

if echo "$LOG12" | grep "live=2 (raw=3 stale=1 age=0 dead=1)" >/dev/null; then
  ok "slot count corrected: 2 live occupants, 1 dead-worker freed"
else
  bad "slot count not corrected (expected 'live=2 (raw=3 stale=1 age=0 dead=1)')"
fi

if echo "$LOG12" | grep "Dead-worker in-flight: 1 bead" >/dev/null; then
  ok "detected the dead-worker in-flight occupant"
else
  bad "did not detect the dead-worker in-flight occupant"
fi

if echo "$LOG12" | grep "Dead ids: if-dead" >/dev/null; then
  ok "named the dead-worker bead (if-dead)"
else
  bad "did not name the dead-worker bead id"
fi

if echo "$LOG12" | grep -E "Dead ids:.*(if-live|if-noassg)" >/dev/null; then
  bad "REGRESSION: freed a LIVE or unresolved bead (would over-dispatch)"
else
  ok "live + no-assignee beads correctly kept as live occupants"
fi

# ── Scenario 12c (ga-d63o9n1): o gêmeo de alias do slot não segura a bead do dog morto ───────────────────────
# O dog que era gastown.dog-2 morreu com a bead A in-flight; a sessão nova do slot (nasceu há 300 s) reaproveitou o alias e pegou a bead B (tocada há 120 s, DEPOIS de nascer).
# Antes: as duas pareciam em mãos (o gêmeo casa o alias) e o slot da A ficava preso. Agora só a A (parada há 1 h, desde ANTES do nascimento) é fantasma — a B segue ocupando o dela.
iso_ago() { python3 -c 'import datetime as d,sys; print((d.datetime.now(d.timezone.utc)-d.timedelta(seconds=int(sys.argv[1]))).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$1"; }
echo "Scenario 12c: alias-twin frees the dead claimer's slot and keeps the twin's own bead (ga-d63o9n1)"
TWIN_SESS='{"sessions":[{"id":"ga-new","name":"gastown.dog-2","alias":"gastown.dog-2","session_name":"dog-galsnew","agent_name":"gastown.dog-2","template":"gastown.dog","state":"active","closed":false,"created_at":"'"$(iso_ago 300)"'"}]}'
TWIN_SLINGS='{"tt-sling-ghost":"gastown.dog-2","tt-sling-mine":"gastown.dog-2"}'
TWIN_UPDATED='{"tt-sling-ghost":"'"$(iso_ago 3600)"'","tt-sling-mine":"'"$(iso_ago 120)"'"}'
INFLIGHT12C="[\
{\"id\":\"if-ghost\",\"labels\":[\"story:in-flight\"],\"updated_at\":\"$NOW_ISO12\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-ghost\"}},\
{\"id\":\"if-mine\",\"labels\":[\"story:in-flight\"],\"updated_at\":\"$NOW_ISO12\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-mine\"}}]"
LOG12C="$(run_capacity 10 "$INFLIGHT12C" 1 "" "$TWIN_SESS" "$TWIN_SLINGS" "$TWIN_UPDATED")"
if echo "$LOG12C" | grep "Dead ids: if-ghost" >/dev/null; then ok "the ghost bead (quiet since before the twin was born) is freed from the slot count"
else bad "alias-twin: the dead claimer's bead still holds its slot (expected 'Dead ids: if-ghost')"; fi
if echo "$LOG12C" | grep -E "Dead ids:.*if-mine" >/dev/null; then bad "REGRESSION: freed the twin's OWN bead (touched after it was born) — would over-dispatch"
else ok "the bead touched AFTER the twin was born keeps its slot"; fi

# ── Scenario 12b: roster unreadable/empty → dead-worker check DISABLED ─────────
# (ga-e5yw2 fail-safe) Same in-flight set, but the session roster comes back
# EMPTY (a failed/racy `session list`). The dead-worker check must switch OFF
# entirely — every occupant kept — rather than free all three and over-dispatch.
echo "Scenario 12b: empty roster disables dead-worker check (fail-safe)"
LOG12B="$(run_capacity 10 "$INFLIGHT12" 1 "" "" "$SLINGMAP12")"

if echo "$LOG12B" | grep "live=3 (raw=3 stale=0 age=0 dead=0)" >/dev/null; then
  ok "empty roster → all 3 kept, zero freed (no over-dispatch)"
else
  bad "empty roster did not fail safe (expected 'live=3 (raw=3 stale=0 age=0 dead=0)')"
fi

if echo "$LOG12B" | grep "Dead-worker in-flight:" >/dev/null; then
  bad "REGRESSION: ran dead-worker check against an empty roster"
else
  ok "dead-worker check correctly suppressed on empty roster"
fi

# ── Scenario 13: resilient sling — version_compat warning is NOT a failure ────
# (ga-eu8vr) The live gc binary emits a CONSTANT benign "native_store_unavailable
# gate=version_compat" warning on stderr for EVERY sling (success and failure
# alike — verified 20/20). The prior dispatcher made ONE sling attempt and, on an
# empty bead_id, logged only STDERR (the benign warning) and permanently aborted —
# stalling a sole-candidate P1 backlog for ~2.5h while the SAME sling op succeeded
# moments later. The fix RETRIES the sling and attributes failures to the REAL
# stdout error, probing store reachability so the warning is non-blocking.
echo "Scenario 13a: sling retries through transient failures then succeeds (ga-eu8vr)"
LOG13A="$(run_sling_retry 2 0)"   # fail attempts 1-2, succeed on attempt 3
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "transient sling failures retried → dispatch reached story:in-flight (no false abort)"
else
  bad "sling did not recover via retry (tt-flight never reached in-flight)"
fi
if echo "$LOG13A" | grep -E "attempt 1/3|attempt 2/3" >/dev/null; then
  ok "retry path was exercised (logged attempt N/3)"
else
  bad "no retry attempt was logged"
fi

echo "Scenario 13b: persistent sling failure attributed to REAL error, not the warning (ga-eu8vr)"
LOG13B="$(run_sling_retry 0 1)"   # always fail
if echo "$LOG13B" | grep "store ACCESSIBLE, transient sling-write failure" >/dev/null; then
  ok "failure correctly degraded: store-accessible transient, claim released for retry"
else
  bad "did not emit the store-accessible transient attribution"
fi
if echo "$LOG13B" | grep "Store is required" >/dev/null; then
  ok "the REAL stdout error (Store is required) was surfaced"
else
  bad "real stdout error was not surfaced"
fi
if echo "$LOG13B" | grep -E "aborting dispatch \(err: .*version_compat" >/dev/null; then
  bad "REGRESSION: still misattributes the abort to the benign version_compat warning"
else
  ok "no longer blames the benign version_compat warning"
fi
if grep -q "released tt-flight" "$STATE/releases.log" 2>/dev/null; then
  ok "claim released after persistent failure (re-dispatchable next sweep)"
else
  bad "claim was not released after persistent sling failure"
fi
if echo "$LOG13B" | grep "ga-6psx5:.*adopting it instead of minting a duplicate" >/dev/null; then
  bad "REGRESSION (ga-6psx5): orphan-adoption fired with no orphan bead present (false positive)"
else
  ok "ga-6psx5 orphan guard stays silent when no matching bead actually exists (negative control)"
fi

# ── Scenario 13c: sling orphan-adoption — no duplicate when gc sling silently
# succeeds (ga-6psx5) ─────────────────────────────────────────────────────────
# Live incident (dc-4v71, 2026-08-31): 6 duplicate "build story dc-4v71" wisp
# beads were minted in 11 minutes — 3 per sweep, matching this retry loop's own
# attempt count. gc sling reported "no bead_id" on every attempt, yet a NEW wisp
# was present as a candidate by the next sweep: gc sling silently created the
# task bead server-side while its own stdout failed to parse a bead_id, and the
# blind retry (no idempotency check) minted ANOTHER bead each pass. Because
# SLING_BEAD_ID stayed empty, pilot.sling_bead was never stamped on the story,
# so ga-cnvy1's existing live-wrapper dedup guard (which depends on that exact
# metadata) had nothing to catch on the next sweep either.
# This scenario simulates the exact symptom: gc sling ALWAYS reports failure
# (FAKE_SLING_ALWAYS_FAIL=1, so the OLD code would exhaust all 3 retries — see
# 13b) while a bead matching this dispatch's exact title already exists
# (FAKE_SLING_ORPHAN_JSON). The fix must adopt it on the FIRST failed attempt —
# proving no duplicate is minted, not just that dispatch eventually succeeds.
echo "Scenario 13c: sling adopts an orphaned bead instead of minting a duplicate (ga-6psx5)"
LOG13C="$(run_sling_retry 0 1 '[{"id":"tt-orphan-1","title":"fix bug tt-flight: Durable in-flight fixture","status":"open","created_at":"2026-08-31T00:00:00Z"}]')"
if echo "$LOG13C" | grep "ga-6psx5:.*adopting it instead of minting a duplicate" >/dev/null; then
  ok "orphan-adoption path fired when a matching bead already existed"
else
  bad "REGRESSION (ga-6psx5): did not adopt the pre-existing orphan bead"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "dispatch reached story:in-flight via the adopted orphan (no false abort)"
else
  bad "adopting the orphan did not let dispatch proceed to story:in-flight"
fi
_sling_calls="$(cat "$STATE/sling_n" 2>/dev/null || echo "?")"
if [ "$_sling_calls" = "1" ]; then
  ok "gc sling was invoked exactly once — orphan adoption prevented a 2nd/3rd duplicate mint"
else
  bad "REGRESSION (ga-6psx5): gc sling was invoked $_sling_calls times — expected 1 (duplicate still being minted)"
fi
if echo "$LOG13C" | grep "no bead_id for tt-flight after" >/dev/null; then
  bad "REGRESSION: fell through to the legacy persistent-failure path despite an adoptable orphan"
else
  ok "did not fall through to the legacy 'failed after N attempts' path"
fi

# ── Scenario 13d: ga-cnvy1 live-wrapper dedup must not read a bead as ITS OWN wrapper (ga-9s8k2fw) ──
# Live incident (02/11): P0 ga-1p1i5jr.1 sat with nobody on it from 00:56Z to 05:46Z while P3
# beads ran. 15 sweeps logged "ga-cnvy1: SKIPPING dispatch of ga-1p1i5jr.1 — a LIVE wrapper
# (ga-1p1i5jr.1, ...)": the wrapper id was the bead's OWN id. A bead dispatched node-first (HQ)
# or rig-native is its own target, so the previous dispatch left pilot.sling_bead=<itself>; the guard then read the
# bead (status open — it is the one being dispatched) as "a wrapper that is open", asked _sling_is_live
# about it, found the fresh branch of the gate's previous run, and declared the work "already
# dispatched" — a deadlock until that branch aged out. 287 such skips in the log, 15 of them on the P0.
# The guard exists for a DIFFERENT bead carrying the dispatch (the convoy storm: ~15 sibling wrappers
# for one target), so a bead can never be its own wrapper. Driven through the REAL dispatcher
# (non-dry): PILOT_TEST_DEAD_SLINGS="" makes every wrapper LIVE, exactly what the fresh branch did.
echo "Scenario 13d: a bead whose pilot.sling_bead is ITSELF is dispatched, not skipped as 'already has a live wrapper' (ga-9s8k2fw)"
LOG13D_SELF="$(run_dedup_wrapper tt-flight "")"
# vazio → count 0 (no sling was made); falhou/ilegível → the same 0, which makes the "== 1" check below fail loudly.
_13d_self_n="$(cat "$STATE/sling_n" 2>/dev/null || echo 0)"
if echo "$LOG13D_SELF" | grep -F "ga-cnvy1: SKIPPING dispatch of tt-flight — a LIVE wrapper (tt-flight," >/dev/null; then
  bad "REGRESSION (ga-9s8k2fw): the dedup guard skipped tt-flight because its wrapper is tt-flight itself"
else
  ok "dedup guard did not treat tt-flight as its own live wrapper"
fi
if [ -f "$STATE/tt-flight.inflight" ] && [ "$_13d_self_n" = "1" ]; then
  ok "tt-flight with pilot.sling_bead=itself WAS dispatched (gc sling x1, story:in-flight landed)"
else
  bad "tt-flight with pilot.sling_bead=itself was NOT dispatched (sling calls=$_13d_self_n, inflight marker=$([ -f "$STATE/tt-flight.inflight" ] && echo yes || echo no))"
fi

# Non-regression of ga-cnvy1 itself: a DISTINCT wrapper that is open and LIVE still blocks a 2nd sling.
LOG13D_LIVE="$(run_dedup_wrapper tt-sling-live "")"
_13d_live_n="$(cat "$STATE/sling_n" 2>/dev/null || echo 0)"
if echo "$LOG13D_LIVE" | grep -F "ga-cnvy1: SKIPPING dispatch of tt-flight — a LIVE wrapper (tt-sling-live," >/dev/null; then
  ok "a DISTINCT live wrapper (tt-sling-live) still makes the guard skip (ga-cnvy1 not regressed)"
else
  bad "REGRESSION (ga-cnvy1): a distinct open+live wrapper no longer blocks the duplicate sling"
fi
if [ ! -f "$STATE/tt-flight.inflight" ] && [ "$_13d_live_n" = "0" ]; then
  ok "no 2nd sling was minted while the distinct wrapper is live (gc sling x0)"
else
  bad "REGRESSION (ga-cnvy1): a duplicate sling was minted next to a live wrapper (sling calls=$_13d_live_n)"
fi
if grep -F "released tt-flight" "$STATE/releases.log" >/dev/null 2>&1; then
  ok "the skip released the pilot:dispatching claim so the next sweep can retry"
else
  bad "the ga-cnvy1 skip left the pilot:dispatching claim on tt-flight"
fi

# And a DISTINCT wrapper that is DEAD is still closed and replaced (unchanged by this fix).
LOG13D_DEAD="$(run_dedup_wrapper tt-sling-dead "tt-sling-dead")"
_13d_dead_n="$(cat "$STATE/sling_n" 2>/dev/null || echo 0)"
if echo "$LOG13D_DEAD" | grep -F "ga-cnvy1: existing wrapper (tt-sling-dead" >/dev/null \
   && [ -f "$STATE/tt-flight.inflight" ] && [ "$_13d_dead_n" = "1" ]; then
  ok "a DISTINCT dead wrapper is declared stale and tt-flight is dispatched fresh (gc sling x1)"
else
  bad "REGRESSION (ga-cnvy1): a distinct dead wrapper no longer gets replaced (sling calls=$_13d_dead_n)"
fi

# ── Scenarios 14: ga-x3nmz Claude 5h-quota back-off ───────────────────────────
# A builder dispatched while the Claude 5h window is exhausted dies mid-build, so
# the Pilot must PAUSE the whole sweep (dispatch nothing, mutate no marker) and
# auto-resume once the window resets. Driven through the REAL dispatcher in
# DRY_RUN with the Dolt probe seamed healthy and the quota forced via the
# PILOT_QUOTA_OVERRIDE seam — a candidate bug is present, so a pause proves the
# gate actually stops dispatch (vs. there being nothing to dispatch).
run_quota() { # $1=PILOT_QUOTA_OVERRIDE  $2=PILOT_QUOTA_ETA_OVERRIDE
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    PILOT_QUOTA_OVERRIDE="$1" \
    PILOT_QUOTA_ETA_OVERRIDE="${2:-}" \
    FAKE_BLOCKED_IDS="" \
    FAKE_BUGS_JSON='[{"id":"tt-q","title":"quota fixture bug","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario 14a: quota LIMITED → PAUSE sweep, dispatch nothing, ETA in notice"
LOG14A="$(run_quota 2 'resets 5pm (in 12min)')"
if echo "$LOG14A" | grep "PAUSING all dispatch" >/dev/null; then
  ok "quota-limited sweep logs the pause"
else
  bad "quota-limited sweep did NOT pause (expected 'PAUSING all dispatch')"
fi
if echo "$LOG14A" | grep "dispatched=0 (paused: cota 5h limitada" >/dev/null; then
  ok "sweep-complete line reports dispatched=0 (paused)"
else
  bad "sweep-complete did not report the paused/dispatched=0 state"
fi
if echo "$LOG14A" | grep "resets 5pm (in 12min)" >/dev/null; then
  ok "pause notice carries the reset ETA (AC4)"
else
  bad "pause notice missing the reset ETA"
fi
if echo "$LOG14A" | grep -E "pegou uma história|gc sling|story:in-flight" >/dev/null; then
  bad "REGRESSION: dispatched/slung a builder despite exhausted quota"
else
  ok "no builder dispatched under exhausted quota (AC1)"
fi

echo "Scenario 14b: quota OK → no pause, sweep proceeds normally"
LOG14B="$(run_quota 0)"
if echo "$LOG14B" | grep "PAUSING all dispatch" >/dev/null; then
  bad "REGRESSION: paused the sweep when quota was fine"
else
  ok "quota-OK sweep does not pause (proceeds to dispatch logic)"
fi

echo "Scenario 14c: drift-guard — the quota back-off is wired into the live sweep"
has() { if grep -qE "$2" "$1"; then ok "$3"; else bad "$3 — pattern not found: $2"; fi; }
has "$DISPATCHER" '_pilot_quota_limited\(\)'        "quota probe helper is defined"
has "$DISPATCHER" '_pilot_quota_eta\(\)'            "reset-ETA helper is defined"
has "$DISPATCHER" 'PILOT_QUOTA_OVERRIDE'            "quota override seam wired"
has "$DISPATCHER" 'PAUSING all dispatch this sweep' "pause gate present in the sweep"
# FAIL-OPEN: an absent (or erroring) checker with no override must return '0' (never block dispatch).
# EXECUTED, not grepped (ga-uywvsc): this used to grep the literal `printf '0'` inside the probe body, which
# pinned HOW it was written. The probe now reads the checker as three states (_pilot_quota_state: ok | limited |
# unknown) and _pilot_quota_limited keeps the 0/1 contract on top of it — so the behaviour is what is pinned.
PQ_X="$(sed -n '/SELFTEST-EXTRACT pilot-quota-state: BEGIN/,/SELFTEST-EXTRACT pilot-quota-state: END/p' "$DISPATCHER")"
q14c() { # <checker exit code | ABSENT> -> what _pilot_quota_limited prints
  local d; d="$(mktemp -d)"; mkdir -p "$d/scripts"
  [ "$1" = ABSENT ] || { printf '#!/bin/bash\nexit %s\n' "$1" > "$d/scripts/claude-quota-check.sh"; chmod +x "$d/scripts/claude-quota-check.sh"; }
  bash -c 'set -euo pipefail; PILOT_QUOTA_OVERRIDE=""; GC_CITY="$2"; eval "$1"; _pilot_quota_limited' _ "$PQ_X" "$d" 2>&1
  rm -rf "$d"
}
if [ -n "$PQ_X" ] && [ "$(q14c ABSENT)" = "0" ] && [ "$(q14c 1)" = "0" ]; then
  ok "quota probe fail-opens when the checker is absent or errors (executed: _pilot_quota_limited -> 0)"
else
  bad "quota probe is not fail-open (absent checker must not block dispatch): absent='$(q14c ABSENT)' exit1='$(q14c 1)' extract=${#PQ_X}B"
fi
if ! command -v timeout >/dev/null 2>&1; then
  # The probe runs the checker under `timeout 15`; with no such binary it reads exit 127 -> unknown, by design (that
  # case is asserted in pool-ceiling.selftest.sh 9b). Say so instead of failing on a property of this host.
  ok "SKIPPED (no \`timeout\` binary on this host): exit 2 -> LIMITED / exit 0 -> ok is asserted by pool-ceiling.selftest.sh 9b"
elif [ -n "$PQ_X" ] && [ "$(q14c 2)" = "1" ] && [ "$(q14c 0)" = "0" ]; then
  ok "quota probe still reads exit 2 as LIMITED (1) and exit 0 as ok (0)"
else
  bad "quota probe no longer maps the checker's exit 2 -> 1 / exit 0 -> 0: exit2='$(q14c 2)' exit0='$(q14c 0)'"
fi

# ── Scenario 15: pooled-rig crew distribution (ga-mtlm6) ──────────────────────
# Bug ga-mtlm6: rig_to_builder() hardcoded whatsapp_automation → digo-wa, so EVERY
# WA bug routed to ONE pinned session. With it already live, the wa-1eos mutex
# deferred forever — 4 idle WA crew starved while 46 bugs waited. The fix treats a
# multi-crew rig as a POOL: each dispatch in a sweep picks a DISTINCT idle crew
# (rotation), a crew already holding live in-flight work is EXCLUDED (busy-set),
# and an idle crew with a live session RECEIVES the task instead of being deferred.
#
# Helper: pull the chosen builder from each "Builder target:" log line.
builders_of() { echo "$1" | grep 'Builder target:' | sed -E 's/.*Builder target: ([^ ]+).*/\1/'; }

# Five small, unblocked WA-rig bugs (story.rig overrides prefix inference).
WA_FIVE_BUGS='[
  {"id":"tt-wa1","title":"wa bug 1","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{"story.rig":"whatsapp_automation"}},
  {"id":"tt-wa2","title":"wa bug 2","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{"story.rig":"whatsapp_automation"}},
  {"id":"tt-wa3","title":"wa bug 3","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:03Z","metadata":{"story.rig":"whatsapp_automation"}},
  {"id":"tt-wa4","title":"wa bug 4","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:04Z","metadata":{"story.rig":"whatsapp_automation"}},
  {"id":"tt-wa5","title":"wa bug 5","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:05Z","metadata":{"story.rig":"whatsapp_automation"}}
]'

echo "Scenario 15a: 5 WA bugs — 4 dispatch to distinct wa-worker slots, 5th defers (4-slot pool)"
# pilot-rewire: WA pool has 4 virtual slots (wa-worker-1..4) all mapping to the wa-worker
# template. 5 bugs → 4 dispatches fill all slots → 5th correctly defers.
LOG15A="$(run_capacity 10 "[]" 1 "$WA_FIVE_BUGS")"
B15A="$(builders_of "$LOG15A")"
TOTAL15A=$(echo "$B15A" | grep -c .)
DISTINCT15A=$(echo "$B15A" | sort -u | grep -c .)
if [ "$TOTAL15A" -ge 4 ] && [ "$DISTINCT15A" -ge 4 ]; then
  ok "4 dispatches went to 4 distinct wa-worker slots (total=$TOTAL15A distinct=$DISTINCT15A)"
else
  bad "REGRESSION: WA work not distributed to 4 slots (total=$TOTAL15A distinct=$DISTINCT15A — slot exhaustion not working?)"
fi
if echo "$B15A" | grep -vE '^wa-worker-[0-9]+$' >/dev/null; then
  bad "a dispatch targeted a non-wa-worker-slot builder: $(echo "$B15A" | grep -vE '^wa-worker-[0-9]+$' | tr '\n' ' ')"
else
  ok "every dispatch targeted a wa-worker-N slot (pilot-rewire: ephemeral pool)"
fi
if [ "$TOTAL15A" -le 4 ]; then
  ok "5th WA bug deferred (all 4 slots exhausted — correct slot-based backpressure)"
else
  bad "REGRESSION: more than 4 dispatches in one sweep (total=$TOTAL15A — slot limit not enforced)"
fi

echo "Scenario 15b: non-pooled rig unchanged — gascity bugs still route to gastown.dog"
LOG15B="$(run_capacity 10 "[]" 1 "$FIVE_SMALL_BUGS")"
B15B="$(builders_of "$LOG15B")"
if [ "$(echo "$B15B" | grep -c .)" -ge 5 ] && [ -z "$(echo "$B15B" | grep -vE '^gastown\.dog$')" ]; then
  ok "all gascity dispatches still target gastown.dog (no regression)"
else
  bad "REGRESSION: gascity routing changed (got: $(echo "$B15B" | sort -u | tr '\n' ' '))"
fi

echo "Scenario 15c: WA pool (wa-worker slots) is NOT blocked by named-crew busy-set"
# pilot-rewire: PILOT_BUSY_BUILDERS tracks named crew but wa-worker-N slots are not named crew.
# Even when digo-wa has live in-flight work, wa-worker-1 is always available (the busy-set
# for named crew does not block the ephemeral pool).
NOW_ISO15="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
INFLIGHT15C="[{\"id\":\"if-digo\",\"labels\":[\"story:in-flight\",\"lane:small\"],\"updated_at\":\"$NOW_ISO15\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-digo\"}}]"
SESSIONS15C='{"sessions":[{"session_name":"digo-wa","closed":false}]}'
SLINGMAP15C='{"tt-sling-digo":"digo-wa"}'
WA_ONE_BUG='[{"id":"tt-wax","title":"wa bug x","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG15C="$(run_capacity 10 "$INFLIGHT15C" 1 "$WA_ONE_BUG" "$SESSIONS15C" "$SLINGMAP15C")"
B15C="$(builders_of "$LOG15C")"
if echo "$LOG15C" | grep "Busy builders (live in-flight): digo-wa" >/dev/null; then
  ok "busy-builder set still computed from live in-flight work (digo-wa busy)"
else
  bad "did not compute/log the busy-builder set (expected 'Busy builders (live in-flight): digo-wa')"
fi
if echo "$B15C" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "WA bug dispatched to wa-worker slot ($B15C) — named-crew busy-set does not block ephemeral pool"
elif [ -z "$B15C" ]; then
  bad "WA bug deferred (wa-worker slot available but not dispatched — pool routing broken?)"
else
  bad "WA bug dispatched to unexpected target: '$B15C' (expected wa-worker-N)"
fi

echo "Scenario 15d: slot-based backpressure — 4 slots exhausted → 5th WA bug defers"
# pilot-rewire: the wa-worker pool has 4 virtual slots. Within one sweep, each slot
# can be used ONCE (PILOT_USED_BUILDERS). After 4 dispatches, the 5th WA bug must
# defer — even though there is still lane capacity. Run with WA_FIVE_BUGS to prove this.
LOG15D="$(run_capacity 10 "[]" 1 "$WA_FIVE_BUGS")"
B15D="$(builders_of "$LOG15D")"
TOTAL15D=$(echo "$B15D" | grep -c . 2>/dev/null || echo 0)
if [ "$TOTAL15D" -le 4 ]; then
  ok "at most 4 WA dispatches in one sweep (slot-based backpressure enforced; total=$TOTAL15D)"
else
  bad "REGRESSION: $TOTAL15D WA dispatches in one sweep — 4-slot per-sweep limit not enforced"
fi
DISTINCT15D=$(echo "$B15D" | sort -u | grep -c . 2>/dev/null || echo 0)
if [ "$DISTINCT15D" -eq "$TOTAL15D" ] && [ "$TOTAL15D" -gt 0 ]; then
  ok "each dispatch used a DISTINCT slot ($DISTINCT15D unique slots — no slot reused in sweep)"
else
  bad "slot uniqueness broken (total=$TOTAL15D distinct=$DISTINCT15D — same slot reused?)"
fi

echo "Scenario 15f: WA dispatch goes to wa-worker slot regardless of named-crew session_name in busy-set"
# pilot-rewire: named crew (e.g. digo-wa) with a session_name-form assignee in the sling-map
# is still computed into PILOT_BUSY_BUILDERS — but the WA pool no longer contains named crew.
# The WA bug must dispatch to a wa-worker slot; the digo-wa busy-set is irrelevant.
INFLIGHT15F="[{\"id\":\"if-digo2\",\"labels\":[\"story:in-flight\",\"lane:small\"],\"updated_at\":\"$NOW_ISO15\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-digo2\"}}]"
SESSIONS15F='{"sessions":[{"session_name":"digo-wa-gawispcze4o4","name":"digo-wa","alias":"digo-wa","id":"ga-wisp-cze4o4","agent_name":"digo-wa","closed":false}]}'
SLINGMAP15F='{"tt-sling-digo2":"digo-wa-gawispcze4o4"}'
LOG15F="$(run_capacity 10 "$INFLIGHT15F" 1 "$WA_ONE_BUG" "$SESSIONS15F" "$SLINGMAP15F")"
B15F="$(builders_of "$LOG15F")"
if echo "$B15F" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "WA bug dispatched to wa-worker slot ($B15F) — digo-wa session_name busy-set irrelevant to ephemeral pool"
elif [ -z "$B15F" ]; then
  bad "WA bug deferred when a wa-worker slot is available — pool routing broken"
else
  bad "WA bug went to unexpected target: '$B15F' (expected wa-worker-N)"
fi

echo "Scenario 15e: drift-guard — pool routing + selection wired into the live dispatcher"
has "$DISPATCHER" 'rig_to_builders\(\)'                                     "rig_to_builders pool function is defined"
has "$DISPATCHER" 'wa-worker-1 wa-worker-2 wa-worker-3 wa-worker-4'        "WA rig maps to 4 wa-worker slots (pilot-rewire)"
has "$DISPATCHER" 'wa_worker_template\(\)'                                  "wa_worker_template slot→template mapping function is defined"
has "$DISPATCHER" 'pick_pool_builder\(\)'                                   "idle-crew selection function is defined"
has "$DISPATCHER" 'PILOT_BUSY_BUILDERS'                                     "busy-builder exclusion set is wired"

# ── Scenario 16: never-started in-flight recovery (ga-v3z4z) ──────────────────
# A bead stuck story:in-flight + pilot:dispatched whose dispatch never produced a
# worker OR a branch must be RELEASED so the next sweep re-dispatches it — while
# every "real work happened" signal (gate marker, live worker, branch, fresh age)
# must PROTECT a bead from release.
echo "Scenario 16: never-started in-flight beads are released; real ones are protected"
NS_NOW="$(date +%s)"
NS_OLD="$((NS_NOW - 3600))"     # 1h old → past the 15m threshold
NS_FRESH="$((NS_NOW - 60))"     # 1m old → fresh
NS_SESS='{"sessions":[{"session_name":"digo-wa","closed":false}]}'

# 16a: aged, no sling, no branch, no gate → RELEASE.
NS_REL='[{"id":"tt-ns-rel","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16A="$(run_neverstarted "$NS_REL" "" "" "")"
if echo "$LOG16A" | grep "releasing never-started in-flight bead tt-ns-rel" >/dev/null; then
  ok "released a never-started bead (aged, no worker/branch/gate)"
else
  bad "did NOT release the never-started bead tt-ns-rel"
fi

# 16b: fresh dispatch (age < threshold) → KEEP.
NS_FRESH_J='[{"id":"tt-ns-fresh","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_FRESH"'"}}]'
LOG16B="$(run_neverstarted "$NS_FRESH_J" "" "" "")"
if echo "$LOG16B" | grep "releasing never-started in-flight bead tt-ns-fresh" >/dev/null; then
  bad "REGRESSION: released a FRESH dispatch (age < 15m threshold)"
else
  ok "fresh dispatch kept (age < threshold — worker may still be spawning)"
fi

# 16c: a surviving crew branch → KEEP (real work landed before the worker died).
NS_BR='[{"id":"tt-ns-branch","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16C="$(run_neverstarted "$NS_BR" "tt-ns-branch" "" "")"
if echo "$LOG16C" | grep "releasing never-started in-flight bead tt-ns-branch" >/dev/null; then
  bad "REGRESSION: released a bead that HAS a crew branch"
else
  ok "bead with a surviving crew branch kept"
fi

# 16d: an ACTIVE gate-review marker (gate:reviewing) → KEEP (an attempt is under
# review RIGHT NOW). NOTE (ga-pb8z5): this fixture used to carry only
# gate:needs-fix — a STORY-LEVEL HISTORY label that Pilot deliberately leaves on
# a bead through its ENTIRE redispatch cycle (it's the marker that makes the bead
# a candidate for re-fix dispatch in the first place — see the
# PILOT_MAYOR_HOLD_GRACE_SECS doc above — and it is not cleared until the fix
# PASSES or the next FAIL bumps the attempt count). Treating that history label
# alone as "reached the gate, was built, KEEP" made a bead invisible to recovery
# FOREVER after its first gate FAIL: a brand new dispatch attempt whose builder
# died before reaching the gate again read identically to "still building," and
# no other recovery path caught it either (ga-e5yw2's dead-worker correction
# deliberately never mutates labels). Real incident: ga-tje7u sat stuck 2h+,
# invisible to the Pilot, until a human manually re-slung it (ga-pb8z5). See
# 16d2/16d3 below for the fixed behavior; gate:reviewing/gate:queued remain the
# markers that mean "an attempt is under review right now" and still block.
NS_GATE='[{"id":"tt-ns-gate","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched","gate:reviewing"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16D="$(run_neverstarted "$NS_GATE" "" "" "")"
if echo "$LOG16D" | grep "releasing never-started in-flight bead tt-ns-gate" >/dev/null; then
  bad "REGRESSION: released a bead under ACTIVE gate review (gate:reviewing)"
else
  ok "bead under active gate review (gate:reviewing) kept"
fi

# 16d2 (ga-pb8z5): gate:needs-fix ALONE — no active review marker, no sling, no
# branch — is STORY-LEVEL HISTORY from a prior failed attempt, not evidence this
# NEW dispatch attempt reached the gate. Aged past threshold with zero other
# activity signal → RELEASE, same as any other never-started bead.
NS_GATE_HIST='[{"id":"tt-ns-gate-hist","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched","gate:needs-fix","gate:fix-attempt:1"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16D2="$(run_neverstarted "$NS_GATE_HIST" "" "" "")"
if echo "$LOG16D2" | grep "releasing never-started in-flight bead tt-ns-gate-hist" >/dev/null; then
  ok "ga-pb8z5: stale gate:needs-fix/fix-attempt history alone no longer blocks release"
else
  bad "ga-pb8z5 REGRESSION: bare gate:needs-fix/fix-attempt history still blocks release forever"
fi

# 16d3 (ga-pb8z5): gate:needs-fix history label on the PARENT bead PLUS a
# DISTINCT sling whose recorded builder session is PROVABLY DEAD (roster
# trustworthy, assignee not in it) and whose OWN labels carry NO gate:*
# marker. This exercises Guard 1 ($_labels) release plus the dead-worker
# fall-through — it does NOT exercise Guard 2's sling-label predicate (the
# sling fixture here has no gate:* label for it to check). Must RELEASE:
# attempt 1 failed the gate (gate:needs-fix + gate:fix-attempt:1 persisted),
# Pilot redispatched, and attempt 2's builder died before reaching the gate
# again — this is ga-tje7u's shape for the PARENT-label path. CORRECTION
# (gate_run=ga-wisp-1c548x8): an earlier version of this comment claimed this
# scenario "reproduces the real incident" — it does not cover the
# self-referential/sling-owned-label shape that actually broke in gate review.
# See 16d8/16d9 below for the sling-side predicate (the shape that matters for
# ga-mfeip routed-pool self-referential slings and for distinct sling beads
# that carry their own gate:* history).
NS_GATE_DEAD='[{"id":"tt-ns-gate-dead","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched","gate:needs-fix","gate:fix-attempt:1"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-gate-dead"}}]'
LOG16D3="$(run_neverstarted "$NS_GATE_DEAD" "" "$NS_SESS" '{"tt-sling-gate-dead":"ghost-wa"}')"
if echo "$LOG16D3" | grep "releasing never-started in-flight bead tt-ns-gate-dead" >/dev/null; then
  ok "ga-pb8z5: bead stuck on gate:needs-fix with a confirmed-dead builder is released (real-incident shape)"
else
  bad "ga-pb8z5 REGRESSION: bead with dead builder + stale gate:needs-fix stayed invisible forever (the exact incident)"
fi

# 16d4 (ga-pb8z5 control): gate:needs-fix history PLUS an ACTIVE gate:reviewing
# marker → still KEEP. Proves the narrowed guard only ignores the STALE history
# labels, not real active-review protection — this attempt DID reach the gate
# again and is currently being reviewed.
NS_GATE_ACTIVE2='[{"id":"tt-ns-gate-active2","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched","gate:needs-fix","gate:fix-attempt:1","gate:reviewing"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16D4="$(run_neverstarted "$NS_GATE_ACTIVE2" "" "" "")"
if echo "$LOG16D4" | grep "releasing never-started in-flight bead tt-ns-gate-active2" >/dev/null; then
  bad "REGRESSION: released a bead under active gate:reviewing despite stale gate:needs-fix also present"
else
  ok "control: gate:needs-fix history + ACTIVE gate:reviewing still kept (only stale labels are ignored)"
fi

# 16d5 (ga-pb8z5 control): gate:needs-human must NEVER be auto-released — it
# requires a human, and must remain an unconditional block regardless of
# age/sling/branch state (this is a DIFFERENT label from needs-fix and must not
# be swept up by the narrower strip).
NS_GATE_HUMAN='[{"id":"tt-ns-gate-human","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched","gate:needs-human"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-gate-human"}}]'
LOG16D5="$(run_neverstarted "$NS_GATE_HUMAN" "" "$NS_SESS" '{"tt-sling-gate-human":"ghost-wa"}')"
if echo "$LOG16D5" | grep "releasing never-started in-flight bead tt-ns-gate-human" >/dev/null; then
  bad "REGRESSION: released a gate:needs-human bead — must always stay human-gated"
else
  ok "gate:needs-human always blocks release regardless of age (human-gate invariant preserved)"
fi

# 16d6: structural drift-guard — the ga-pb8z5 fix stays wired into the live dispatcher.
echo "Scenario 16d6: ga-pb8z5 drift-guard — the stale-gate-history fix is wired"
has "$DISPATCHER" 'ga-pb8z5' "ga-pb8z5 fix comment is wired"
has "$DISPATCHER" '_ns_label_blocks_release' "_ns_label_blocks_release helper is wired into the never-started detector"
has "$DISPATCHER" '_ns_label_blocks_release "\$_sling_labels" && continue' "ga-pb8z5 attempt 2: Guard 2 (sling labels) also calls _ns_label_blocks_release, not just Guard 1"

# 16d7 (ga-pb8z5 gate-review regression): TWO coexisting gate:fix-attempt:N
# labels — the attempt-bump loop's `bd label remove ... || true` occasionally
# leaves a stale counter behind a transient Dolt hiccup (documented, routine
# residue — quality-gate-dispatcher.sh takes MAX over surviving values for the
# same reason, ga-wisp-198xqe). A prior version of _ns_label_blocks_release
# stripped history labels via comma-paired sed substitution
# (`sed 's/,gate:needs-fix,/,/g; s/,gate:fix-attempt:[0-9]\{1,\},/,/g'`), which
# breaks on two adjacent fix-attempt labels: the first match's trailing comma
# is the same comma the second match needs as its leading delimiter, so
# non-overlapping `/g` semantics consume it once and leave one counter
# unstripped — falsely matching `*,gate:*)` and returning KEEP forever. This
# was caught in gate review (gate_run=ga-wisp-4jpnm6y) before merge, with zero
# test coverage for the exact shape that broke it. Must RELEASE, same as 16d2.
NS_GATE_HIST2='[{"id":"tt-ns-gate-hist2","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched","gate:needs-fix","gate:fix-attempt:1","gate:fix-attempt:2"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16D7="$(run_neverstarted "$NS_GATE_HIST2" "" "" "")"
if echo "$LOG16D7" | grep "releasing never-started in-flight bead tt-ns-gate-hist2" >/dev/null; then
  ok "ga-pb8z5: two coexisting gate:fix-attempt:N labels (residue race) no longer blocks release"
else
  bad "ga-pb8z5 REGRESSION: two coexisting gate:fix-attempt:N labels still block release forever (the gate-review-caught bug)"
fi

# 16d8 (ga-pb8z5 attempt 2 — the actual gate-review-caught regression): a
# SELF-REFERENTIAL sling (pilot.sling_bead == the bead's own id — the ga-mfeip
# routed-pool pattern, L3552-3553) means Guard 2 re-reads the SAME bead's
# labels Guard 1 just evaluated. Attempt 1's fix (gate_run=ga-wisp-1c548x8)
# only applied _ns_label_blocks_release to Guard 1 ($_labels, L3520); Guard 2
# ($_sling_labels, L3558) kept the old unconditional "any gate:* blocks
# forever" case, so it immediately re-blocked on the identical bare
# gate:needs-fix Guard 1 had just released — net effect zero, the ga-tje7u-
# class incident fully reproduced despite the "fix". Must RELEASE now that
# both guards share the same predicate.
NS_SELFREF='[{"id":"tt-ns-selfref","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched","gate:needs-fix","gate:fix-attempt:1"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-ns-selfref"}}]'
LOG16D8="$(run_neverstarted "$NS_SELFREF" "" "$NS_SESS" '{"tt-ns-selfref":"ghost-wa"}' "" "" "" '{"tt-ns-selfref":"gate:needs-fix"}')"
if echo "$LOG16D8" | grep "releasing never-started in-flight bead tt-ns-selfref" >/dev/null; then
  ok "ga-pb8z5 attempt 2: self-referential sling (routed-pool shape) with bare gate:needs-fix no longer re-blocks via Guard 2"
else
  bad "ga-pb8z5 attempt 2 REGRESSION: self-referential sling still re-blocks on Guard 2 despite Guard 1 releasing the same label (net-zero fix)"
fi

# 16d9 (ga-pb8z5 attempt 2): a DISTINCT sling/task bead (not the parent) whose
# OWN labels carry a bare gate:needs-fix, with the PARENT bead carrying no
# gate:* label at all (ga-d2jil shape: "fix bug"/"build story" dispatch writes
# gate:* progress onto the SLING bead, never mirrored back). Isolates Guard 2
# from Guard 1 entirely — Guard 1 never fires here since $_labels has no
# gate:* — proving the predicate applies correctly on its own, not only when
# piggybacking on Guard 1 already having released.
NS_SLING_GATEHIST='[{"id":"tt-ns-sling-gatehist","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-gatehist-distinct"}}]'
LOG16D9="$(run_neverstarted "$NS_SLING_GATEHIST" "" "$NS_SESS" '{"tt-sling-gatehist-distinct":"ghost-wa"}' "" "" "" '{"tt-sling-gatehist-distinct":"gate:needs-fix"}')"
if echo "$LOG16D9" | grep "releasing never-started in-flight bead tt-ns-sling-gatehist" >/dev/null; then
  ok "ga-pb8z5 attempt 2: distinct sling bead's own bare gate:needs-fix no longer blocks release (Guard 2 isolated from Guard 1)"
else
  bad "ga-pb8z5 attempt 2 REGRESSION: distinct sling bead's own stale gate:needs-fix still blocks release forever"
fi

# 16d10 (ga-pb8z5 attempt 2 control): a distinct sling bead carrying an ACTIVE
# gate:reviewing marker (not story-level history) must still KEEP — proves
# Guard 2's narrowed predicate only ignores the STALE history labels on the
# sling side too, same fail-safe-to-KEEP default as Guard 1's 16d4 control.
NS_SLING_ACTIVE='[{"id":"tt-ns-sling-active","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-active-distinct"}}]'
LOG16D10="$(run_neverstarted "$NS_SLING_ACTIVE" "" "$NS_SESS" '{"tt-sling-active-distinct":"ghost-wa"}' "" "" "" '{"tt-sling-active-distinct":"gate:reviewing"}')"
if echo "$LOG16D10" | grep "releasing never-started in-flight bead tt-ns-sling-active" >/dev/null; then
  bad "REGRESSION: released despite the sling bead carrying an ACTIVE gate:reviewing marker"
else
  ok "control: sling-side ACTIVE gate:reviewing still blocks release (Guard 2 fail-safe preserved)"
fi

# 16e: a sling whose assignee is a LIVE session → KEEP (build in flight).
NS_LIVE='[{"id":"tt-ns-live","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-live"}}]'
LOG16E="$(run_neverstarted "$NS_LIVE" "" "$NS_SESS" '{"tt-sling-live":"digo-wa"}')"
if echo "$LOG16E" | grep "releasing never-started in-flight bead tt-ns-live" >/dev/null; then
  bad "REGRESSION: released a bead whose builder session is LIVE"
else
  ok "bead with a live builder session kept"
fi

# 16f: a sling whose assignee is PROVABLY gone (roster trustworthy) → RELEASE.
NS_DEAD='[{"id":"tt-ns-dead","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-dead"}}]'
LOG16F="$(run_neverstarted "$NS_DEAD" "" "$NS_SESS" '{"tt-sling-dead":"ghost-wa"}')"
if echo "$LOG16F" | grep "releasing never-started in-flight bead tt-ns-dead" >/dev/null; then
  ok "released a bead whose builder session is provably gone"
else
  bad "did NOT release the dead-worker never-started bead tt-ns-dead"
fi

# 16AT (ga-d63o9n1): same roster/claims as Scenario 12c. A never-started bead whose only matching session is the alias-TWIN (born after the bead was last touched) is RELEASED;
# the bead the twin touched itself stays in its hands.
NS_TWIN='[{"id":"tt-ns-ghost","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-ghost"}},{"id":"tt-ns-mine","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-mine"}}]'
LOG16AT="$(run_neverstarted "$NS_TWIN" "" "$TWIN_SESS" "$TWIN_SLINGS" "" "" "" "" "" "" "$TWIN_UPDATED")"
if echo "$LOG16AT" | grep "releasing never-started in-flight bead tt-ns-ghost" >/dev/null; then ok "alias-twin: the dead claimer's never-started bead is released (the twin is not its builder)"
else bad "alias-twin: tt-ns-ghost stayed pinned by the twin — NEVERSTARTED did not release it"; fi
if echo "$LOG16AT" | grep "releasing never-started in-flight bead tt-ns-mine" >/dev/null; then bad "REGRESSION: released the bead the twin touched itself (double-dispatch)"
else ok "the bead touched after the twin was born stays kept"; fi

# 16g: legacy bead with NO pilot.dispatched_at stamp → stamp-now, NOT released
# (the ga-2azzj Defect-A discipline: never release on first sight).
NS_LEGACY='[{"id":"tt-ns-legacy","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{}}]'
LOG16G="$(run_neverstarted "$NS_LEGACY" "" "" "")"
if echo "$LOG16G" | grep "no pilot.dispatched_at stamp.*stamping now, NOT releasing" >/dev/null; then
  ok "legacy bead is stamped, not released on first sight (Defect-A guard)"
else
  bad "legacy stamp-now guard did not fire for tt-ns-legacy"
fi
if echo "$LOG16G" | grep "releasing never-started in-flight bead tt-ns-legacy" >/dev/null; then
  bad "REGRESSION: released a legacy bead on first sight (Defect-A violation)"
else
  ok "legacy bead NOT released on first sight"
fi

# 16h: sling present but roster untrustworthy (empty) → KEEP (cannot prove dead).
NS_UNTRUST='[{"id":"tt-ns-untrust","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-x"}}]'
LOG16H="$(run_neverstarted "$NS_UNTRUST" "" "" "")"
if echo "$LOG16H" | grep "releasing never-started in-flight bead tt-ns-untrust" >/dev/null; then
  bad "REGRESSION: released a sling-bearing bead while the roster was untrustworthy"
else
  ok "sling-bearing bead kept when roster is untrustworthy (cannot prove worker dead)"
fi

# 16L (ga-9yb5s): a CREW owns the story directly (story.assignee = a live named
# crew) → KEEP, even with no sling/branch/gate. A crew claims the STORY bead
# itself; dogs/polecats claim the SLING task instead. The sling-assignee
# live-worker guard (16e) is therefore BLIND to a crew builder, so an active
# crew-built story read "no live worker, no branch" and was falsely reclaimed →
# re-dispatched to the dog pool → two builders on one story (worktree collision).
# The reclaim guard must treat a live crew owner as a live builder — parity with
# the ga-htjni dispatch guard signal (b). FAKE_SLING_ASSIGNEES maps the STORY id
# to the crew, so `bd show <story>` reports that crew as the bead's assignee.
echo "Scenario 16L: ga-9yb5s — a live crew owner of the story protects it from reclaim"
NS_CREW_SESS='{"sessions":[{"session_name":"batista-ps","closed":false}]}'
NS_CREW='[{"id":"tt-ns-crew","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16L="$(run_neverstarted "$NS_CREW" "" "$NS_CREW_SESS" '{"tt-ns-crew":"batista-ps"}')"
if echo "$LOG16L" | grep "releasing never-started in-flight bead tt-ns-crew" >/dev/null; then
  bad "REGRESSION (ga-9yb5s): released a story owned by a LIVE crew (false reclaim → double-dispatch)"
else
  ok "story owned by a live crew is kept (ga-9yb5s parity with ga-htjni dispatch guard)"
fi

# 16m (ga-9yb5s): the crew owner is DEAD (roster trustworthy, owner not in it) →
# RELEASE. The new guard must not pin a genuine orphan whose crew session died;
# it asserts an owner ONLY when that owner is provably live.
echo "Scenario 16m: ga-9yb5s — a DEAD crew owner does NOT pin the bead (no deadlock)"
NS_CREWD='[{"id":"tt-ns-crewdead","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16M="$(run_neverstarted "$NS_CREWD" "" "$NS_CREW_SESS" '{"tt-ns-crewdead":"ghost-ps"}')"
if echo "$LOG16M" | grep "releasing never-started in-flight bead tt-ns-crewdead" >/dev/null; then
  ok "story whose crew owner is provably gone is released (no deadlock)"
else
  bad "REGRESSION (ga-9yb5s): a DEAD crew owner pinned a genuine orphan (deadlock risk)"
fi

# 16n (ga-9yb5s): a dog-pool assignee is NOT a crew owner — the dog path is
# tracked by the SLING task, never by story.assignee. The crew-owner guard must
# ignore a gastown.dog* assignee so dog reclaim behaviour is unchanged.
echo "Scenario 16n: ga-9yb5s — a dog-pool assignee is not treated as a crew owner"
NS_DOG='[{"id":"tt-ns-dog","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
NS_DOG_SESS='{"sessions":[{"session_name":"gastown.dog","closed":false}]}'
LOG16N="$(run_neverstarted "$NS_DOG" "" "$NS_DOG_SESS" '{"tt-ns-dog":"gastown.dog"}')"
if echo "$LOG16N" | grep "releasing never-started in-flight bead tt-ns-dog" >/dev/null; then
  ok "dog-pool assignee not mistaken for a crew owner (dog reclaim unchanged)"
else
  bad "REGRESSION (ga-9yb5s): a dog-pool assignee blocked reclaim (should be sling-tracked only)"
fi

# ── ga-mfeip owner-grace: a live crew that OWNS but NEVER STARTED a bead (no branch),
# past the owner-grace window, with proof the crew progressed ELSEWHERE, is RELEASED
# (it was declined/skipped, not slow-built). Without that proof, or within the grace
# window, it is KEPT — the conservative default that protects a genuinely slow build.
NS_VERYOLD="$((NS_NOW - 90000))"   # 25h old → past the 24h owner-grace window

# 16o: aged>24h + no branch + live crew owner + owner progressed elsewhere → RELEASE.
NS_OG='[{"id":"tt-ns-ograce","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_VERYOLD"'"}}]'
LOG16O="$(run_neverstarted "$NS_OG" "" "$NS_CREW_SESS" '{"tt-ns-ograce":"batista-ps"}' "batista-ps")"
echo "Scenario 16o: owner-grace releases a never-started owned bead whose crew progressed elsewhere"
if echo "$LOG16O" | grep "releasing never-started in-flight bead tt-ns-ograce" >/dev/null; then
  ok "owner-grace: aged>24h + no branch + owner pushed other branches → released (ga-mfeip)"
else
  bad "owner-grace did NOT release a 25h-stale never-started owned bead whose crew progressed"
fi

# 16p: same but the owner has NOT progressed elsewhere → KEEP (may be slow-building).
NS_OG2='[{"id":"tt-ns-ograce2","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_VERYOLD"'"}}]'
LOG16P="$(run_neverstarted "$NS_OG2" "" "$NS_CREW_SESS" '{"tt-ns-ograce2":"batista-ps"}' "")"
echo "Scenario 16p: owner-grace KEEPS when the crew shows no progress elsewhere (conservative)"
if echo "$LOG16P" | grep "releasing never-started in-flight bead tt-ns-ograce2" >/dev/null; then
  bad "REGRESSION: released an owned bead with NO skip-proof (crew not progressed) — false-reclaim risk"
else
  ok "owner-grace KEEPS the bead when the crew has not progressed elsewhere (slow-build safe)"
fi

# 16q: aged only 1h (< owner-grace) even with progress proof → KEEP (age gates it).
NS_OG3='[{"id":"tt-ns-ograce3","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
LOG16Q="$(run_neverstarted "$NS_OG3" "" "$NS_CREW_SESS" '{"tt-ns-ograce3":"batista-ps"}' "batista-ps")"
echo "Scenario 16q: owner-grace KEEPS a bead still within the grace window (age gates the release)"
if echo "$LOG16Q" | grep "releasing never-started in-flight bead tt-ns-ograce3" >/dev/null; then
  bad "REGRESSION: released an owned bead aged only 1h (< 24h owner-grace) — premature reclaim"
else
  ok "owner-grace KEEPS a bead within the grace window even with progress proof (age gates it)"
fi

# 16r: structural — the knob + skip-proof helper are wired.
echo "Scenario 16r: owner-grace knob + skip-proof helper are wired (ga-mfeip)"
has "$DISPATCHER" 'PILOT_NEVERSTARTED_OWNER_GRACE_HOURS' "owner-grace window knob defined"
has "$DISPATCHER" '_crew_progressed_since()' "_crew_progressed_since skip-proof helper defined"
has "$DISPATCHER" 'owner-grace' "owner-grace release path wired into the never-started detector"

# 16r1 (ga-l7pp, ga-kuuk double-dispatch): an UNCLAIMED sling (no assignee — it is
# sitting QUEUED in its target pool, e.g. a backlogged gastown.dog) that is still
# fresh/live must NOT be released. Before this fix, the only guard on a
# sling-bearing bead was the live-SESSION check, which requires a non-empty
# assignee — an unclaimed sling fell through untouched and got released, which
# unsets pilot.sling_bead and ORPHANS the still-queued sling bead. The very next
# sweep then dispatches a fresh SIBLING sling for the same story — this is
# exactly what happened to ga-k4uh (5 sling beads in ~3h; two claimed by two
# different dogs within 46s of each other).
echo "Scenario 16r1 (ga-l7pp): an unclaimed-but-fresh sling is KEPT, not released"
NS_QUEUED='[{"id":"tt-ns-queued","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-queued"}}]'
LOG16R1="$(run_neverstarted "$NS_QUEUED" "" "$NS_SESS" "" "" "" "" "" "")"
if echo "$LOG16R1" | grep "releasing never-started in-flight bead tt-ns-queued" >/dev/null; then
  bad "REGRESSION (ga-l7pp): released a story whose sling is unclaimed but still queued/fresh — orphans the sling, mints a sibling (ga-kuuk double-dispatch mechanism)"
else
  ok "unclaimed-but-fresh sling is kept (pool hasn't served it yet, not abandoned)"
fi

# 16r2 (ga-l7pp): an UNCLAIMED sling that IS genuinely stale (idle past the SAME
# STALE_SLING_SECONDS window the dispatch-time dedup guard uses, no branch) is a
# real orphan — release the story, but ALSO close the orphaned sling bead itself
# so it can never be independently claimed after the story starts over.
echo "Scenario 16r2 (ga-l7pp): an unclaimed-and-stale sling releases the story AND closes the orphan"
NS_QUEUED_STALE='[{"id":"tt-ns-queued-stale","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-queued-stale"}}]'
LOG16R2="$(run_neverstarted "$NS_QUEUED_STALE" "" "$NS_SESS" "" "" "" "" "" "tt-sling-queued-stale")"
if echo "$LOG16R2" | grep "releasing never-started in-flight bead tt-ns-queued-stale" >/dev/null; then
  ok "unclaimed-and-stale sling is released (genuine orphan, pool never served it)"
else
  bad "REGRESSION (ga-l7pp): did NOT release a genuinely stale unclaimed-sling never-started bead"
fi
if echo "$LOG16R2" | grep "tt-sling-queued-stale is unclaimed AND stale" >/dev/null; then
  ok "orphaned stale sling is closed before the story releases (no lingering claimable duplicate)"
else
  bad "REGRESSION (ga-l7pp): released the story but did NOT close the orphaned stale sling bead"
fi

# 16r3 (ga-l7pp): control — parity with pre-fix 16h. An unclaimed sling still KEEPS
# when the session roster is untrustworthy, now via the staleness check rather
# than the _DEADWORKER_OK gate (roster trust is irrelevant when there is no
# assignee whose session liveness needs checking).
echo "Scenario 16r3 (ga-l7pp): unclaimed sling still kept when roster is untrustworthy (parity with 16h)"
NS_QUEUED_UNTRUST='[{"id":"tt-ns-queued-untrust","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-queued-untrust"}}]'
LOG16R3="$(run_neverstarted "$NS_QUEUED_UNTRUST" "" "" "" "" "" "" "" "")"
if echo "$LOG16R3" | grep "releasing never-started in-flight bead tt-ns-queued-untrust" >/dev/null; then
  bad "REGRESSION (ga-l7pp): released an unclaimed-sling bead while the roster was untrustworthy"
else
  ok "unclaimed-but-fresh sling kept even when roster is untrustworthy (fail-open by default)"
fi

# 16r4 (ga-brnlfa): REPROVA ON PRE-FIX HEAD. A sling suppressed by
# _pilot_suppress_reused_sling (ga-i58em/ga-hpc1x bounded defer) sits at bd
# status="deferred", not open/in_progress — the ONE status the ga-l7pp case
# statement above never matched. Before this fix that meant neither branch
# fired: no `continue` (so it did not get the open/in_progress "still
# queued, KEEP" treatment) and no close (so it did not get the "stale,
# orphaned" treatment either) — execution fell straight through to
# releasing the PARENT bead while the deferred sling sat completely
# untouched. Live incident: ga-t8aay1's sling took the ga-hpc1x bounded
# defer at 05:15Z; the parent (ga-3xfndz) was released as never-started at
# 05:40Z while the sling was STILL deferred, giving the same story two
# independently-claimable paths at once (Mayor had to manually `bd undefer`
# + close the orphan by hand). Fresh+deferred must be treated exactly like
# fresh+open/in_progress: KEEP the parent, let R6 clear the defer on its
# own schedule (paired fix, same bead, in _pilot_suppress_reused_sling).
echo "Scenario 16r4 (ga-brnlfa): an unclaimed-but-fresh DEFERRED sling is KEPT, not released"
NS_DEFERRED='[{"id":"tt-ns-deferred","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-deferred"}}]'
LOG16R4="$(run_neverstarted "$NS_DEFERRED" "" "$NS_SESS" "" "" "" "" "" "" "deferred")"
if echo "$LOG16R4" | grep "releasing never-started in-flight bead tt-ns-deferred" >/dev/null; then
  bad "REGRESSION (ga-brnlfa): released a story whose sling is deferred but still fresh — the exact ga-t8aay1 double-path incident"
else
  ok "unclaimed-but-fresh DEFERRED sling is kept (same treatment as open/in_progress, R6 will clear the defer)"
fi

# 16r5 (ga-brnlfa): a DEFERRED sling that is ALSO genuinely stale (per the
# SAME PILOT_TEST_DEAD_SLINGS/_sling_is_live staleness check 16r2 already
# proves for status=open) must get the SAME orphan treatment as a stale
# open/in_progress sling: close it, then release the parent. Proves the
# case-statement fix is a real union (open|in_progress|deferred all share
# one code path), not just a "deferred always keeps" special-case that
# would silently reintroduce ga-kuuk-style sibling-sling growth for a
# defer that truly never resolves.
echo "Scenario 16r5 (ga-brnlfa): an unclaimed-and-stale DEFERRED sling releases the story AND closes the orphan"
NS_DEFERRED_STALE='[{"id":"tt-ns-deferred-stale","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-deferred-stale"}}]'
LOG16R5="$(run_neverstarted "$NS_DEFERRED_STALE" "" "$NS_SESS" "" "" "" "" "" "tt-sling-deferred-stale" "deferred")"
if echo "$LOG16R5" | grep "releasing never-started in-flight bead tt-ns-deferred-stale" >/dev/null; then
  ok "unclaimed-and-stale DEFERRED sling is released (genuine orphan, defer never resolved)"
else
  bad "REGRESSION (ga-brnlfa): did NOT release a genuinely stale deferred-sling never-started bead"
fi
if echo "$LOG16R5" | grep "tt-sling-deferred-stale is unclaimed AND stale" >/dev/null; then
  ok "orphaned stale DEFERRED sling is closed before the story releases (no lingering claimable duplicate)"
else
  bad "REGRESSION (ga-brnlfa): released the story but did NOT close the orphaned stale DEFERRED sling bead"
fi

# 16i: PILOT_NEVERSTARTED_MINUTES=0 fully disables the detector.
echo "Scenario 16i: PILOT_NEVERSTARTED_MINUTES=0 disables the detector"
: > "$FIXCITY/.gc/logs/pilot-dispatcher.log"; reset_state
env -i PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" HOME="$HOME" DRY_RUN=1 \
DRAIN_WINDOW_OVERRIDE="OPEN" \
PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
  PILOT_CITY_OVERRIDE="$FIXCITY" PILOT_TEST_STATE="$STATE" \
  PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
  PILOT_NEVERSTARTED_MINUTES=0 FAKE_NEVERSTARTED_JSON="$NS_REL" \
  PILOT_TEST_BRANCH_BEADS="" FAKE_BLOCKED_IDS="" \
  bash "$DISPATCHER" >/dev/null 2>&1 || true
LOG16I="$(cat "$FIXCITY/.gc/logs/pilot-dispatcher.log")"
if echo "$LOG16I" | grep "releasing never-started in-flight bead" >/dev/null; then
  bad "detector ran despite PILOT_NEVERSTARTED_MINUTES=0"
else
  ok "PILOT_NEVERSTARTED_MINUTES=0 fully disables the detector"
fi

# 16j: AC#1 (structural) — the MUTEX/pool defer paths release the claim and can
# NEVER reach the story:in-flight mark, so a deferred dispatch leaves no limbo.
echo "Scenario 16j: AC#1 — defer releases the claim BEFORE any in-flight mark"
has "$DISPATCHER" 'MUTEX\(wa-1eos\).+Releasing claim'        "mutex defer logs claim release"
has "$DISPATCHER" 'all crew busy/used this sweep.+Releasing claim' "pool defer logs claim release"
ns_inflight_ln=$(grep -nF 'label add "$STORY_ID" "story:in-flight"' "$DISPATCHER" | tail -1 | cut -d: -f1)
ns_muxdefer_ln=$(grep -nF 'MUTEX(wa-1eos): builder' "$DISPATCHER" | tail -1 | cut -d: -f1)
if [ -n "$ns_inflight_ln" ] && [ -n "$ns_muxdefer_ln" ] && [ "$ns_inflight_ln" -gt "$ns_muxdefer_ln" ]; then
  ok "story:in-flight is marked only AFTER the defer paths (defer cannot create limbo)"
else
  bad "story:in-flight mark not strictly after defer (in-flight=${ns_inflight_ln:-?} defer=${ns_muxdefer_ln:-?})"
fi

# 16k: drift-guard — the detector + its clock are wired into the live dispatcher.
echo "Scenario 16k: drift-guard — never-started recovery wired into the dispatcher"
has "$DISPATCHER" '_neverstarted_recover_db\(\)'  "never-started recovery function is defined"
has "$DISPATCHER" '_beadid_has_branch\(\)'        "cross-repo branch detector is defined"
has "$DISPATCHER" '_beadid_live_crew_owner\(\)'   "live-crew-owner guard is defined (ga-9yb5s)"
has "$DISPATCHER" '_beadid_live_crew_owner "\$_bid" "\$_db"' "live-crew-owner guard is wired into never-started recovery (ga-9yb5s)"
has "$DISPATCHER" 'pilot.dispatched_at='          "dispatch stamps pilot.dispatched_at (never-started clock)"
has "$DISPATCHER" 'PILOT_NEVERSTARTED_MINUTES'    "never-started threshold knob is wired"

# ── Scenario 16z (ga-9jrt3o7): a Traço BIM worktree with uncommitted work counts as "started" ──────────────────────────────────────────────────
# wa-lytych (13/11): the Pilot released the bead as "never started" while ~/gt/traco-bim-wt/wa-lytych-e5 held +677/-56 uncommitted lines — the "did it
# start?" test looked only at the town root and the rigs, and uncommitted work is invisible to a branch lookup anyway. REAL git here (no PILOT_TEST_BRANCH_BEADS
# seam, which would bypass the very code under test): a throwaway traco-bim repo with real worktrees, fed to the dispatcher through PILOT_NS_EXTRA_REPOS.
# `timeout` is not on this suite's PATH (/opt/homebrew/bin only; production's has it), so THESE runs get a pass-through shim in their own bin dir.
echo "Scenario 16z: ga-9jrt3o7 — a dirty Traço BIM worktree is 'started'; unreadable → kept; clean/none/child → released"
TB_ROOT="$WORK/ga9jrt3o7"
TB_REPO="$TB_ROOT/traco-bim"
TB_WT="$TB_ROOT/traco-bim-wt"
TB_BIN="$TB_ROOT/bin"
rm -rf "$TB_ROOT"; mkdir -p "$TB_REPO" "$TB_WT" "$TB_BIN"
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$TB_BIN/timeout"; chmod +x "$TB_BIN/timeout"
mkdir -p "$TB_ROOT/bin-timeout-fails"; printf '#!/usr/bin/env bash\nexit 124\n' > "$TB_ROOT/bin-timeout-fails/timeout"; chmod +x "$TB_ROOT/bin-timeout-fails/timeout"
git init -q "$TB_REPO"
git -C "$TB_REPO" config user.email "selftest@example.com"
git -C "$TB_REPO" config user.name "selftest"
echo base > "$TB_REPO/base.txt"; git -C "$TB_REPO" add base.txt; git -C "$TB_REPO" commit -q -m base
# dirty (tracked change) · untracked (new file only) · clean · child (dirty, but it is bead tt-tb-par.2, not tt-tb-par) · broken (.git points nowhere → status fails)
git -C "$TB_REPO" worktree add -q --detach "$TB_WT/tt-tb-dirty-e5";  echo wip >> "$TB_WT/tt-tb-dirty-e5/base.txt"
git -C "$TB_REPO" worktree add -q --detach "$TB_WT/tt-tb-untr-e5";   echo new > "$TB_WT/tt-tb-untr-e5/new.txt"
git -C "$TB_REPO" worktree add -q --detach "$TB_WT/tt-tb-clean-e5"
git -C "$TB_REPO" worktree add -q --detach "$TB_WT/tt-tb-par.2";     echo wip >> "$TB_WT/tt-tb-par.2/base.txt"
git -C "$TB_REPO" worktree add -q --detach "$TB_WT/tt-tb-broken-e5"; printf 'gitdir: /nonexistent-ga9jrt3o7\n' > "$TB_WT/tt-tb-broken-e5/.git"
# a dirty worktree whose DIRECTORY name says nothing, on a branch that names the bead · a branch with no worktree at all
git -C "$TB_REPO" worktree add -q -b pool/tt-tb-bybranch "$TB_WT/slot-7"; echo wip >> "$TB_WT/slot-7/base.txt"
git -C "$TB_REPO" branch pool/tt-tb-branch

# 16z-1: the predicate itself (function extracted from the dispatcher, real git, hermetic: no gc, no rig list).
_TB_FN="$(awk '/^_beadid_has_live_worktree\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
[ -n "$_TB_FN" ] || { bad "_beadid_has_live_worktree not found in $DISPATCHER"; _TB_FN=':'; }
_tbw() { # $1=bead id → rc of _beadid_has_live_worktree over the fixture repo  (extra: $2 = _NS_RIG_LIST_OK, $3 = PATH prefix)
  ( eval "$_TB_FN"; warn() { :; }
    PATH="${3:-$TB_BIN}:$PATH"; _NS_BRANCH_REPOS="$TB_REPO"; _NS_RIG_LIST_OK="${2:-1}"
    _beadid_has_live_worktree "$1" ) >/dev/null 2>&1
}
_tbw tt-tb-dirty;   [ $? -eq 0 ] && ok "dirty worktree (tracked change) → started (rc 0)"                 || bad "dirty worktree not seen as started"
_tbw tt-tb-untr;    [ $? -eq 0 ] && ok "worktree with only an untracked file → started"                    || bad "untracked-only worktree not seen as started"
_tbw tt-tb-bybranch; [ $? -eq 0 ] && ok "dirty worktree found by its BRANCH name (directory name unrelated) → started" || bad "worktree matched by branch not seen as started"
_tbw tt-tb-clean;   [ $? -eq 1 ] && ok "clean worktree → not started (rc 1)"                               || bad "clean worktree read as started (or error)"
_tbw tt-tb-none;    [ $? -eq 1 ] && ok "no worktree of the bead → not started"                             || bad "bead without worktree read as started (or error)"
_tbw tt-tb-par;     [ $? -eq 1 ] && ok "dirty worktree of CHILD tt-tb-par.2 does not make parent tt-tb-par started" || bad "child worktree leaked into its parent"
_tbw tt-tb-par.2;   [ $? -eq 0 ] && ok "the child bead itself sees its own dirty worktree"                   || bad "child bead does not see its own worktree"
_tbw tt-tb-broken;  [ $? -eq 0 ] && ok "worktree whose status cannot be read → treated as started (never 'not started')" || bad "unreadable worktree read as not started"
_tbw tt-tb-clean 0; [ $? -eq 0 ] && ok "rig list failed (_NS_RIG_LIST_OK=0) → can't tell → started"          || bad "rig-list failure not mapped to 'started'"
_tbw tt-tb-clean 1 "$TB_ROOT/bin-timeout-fails"; [ $? -eq 0 ] && ok "git call timing out (rc 124) → can't tell → started, not 'clean'" || bad "a timed-out git call read as 'not started'"
( eval "$_TB_FN"; warn() { :; }; PATH="$TB_BIN:$PATH"; _NS_BRANCH_REPOS=""; _beadid_has_live_worktree tt-tb-clean ) >/dev/null 2>&1
[ $? -eq 0 ] && ok "empty repo list → can't tell → started" || bad "empty repo list read as 'not started'"
( eval "$_TB_FN"; warn() { :; }; PATH="$TB_BIN:$PATH"; _NS_BRANCH_REPOS="$TB_ROOT/not-a-repo
$TB_REPO"; mkdir -p "$TB_ROOT/not-a-repo"; _beadid_has_live_worktree tt-tb-dirty ) >/dev/null 2>&1
[ $? -eq 0 ] && ok "a non-repo directory in the list is skipped; the next repo still decides" || bad "non-repo entry in the list masked the real repo"

# 16z-2: through the real dispatcher (git branch lookup AND worktree lookup real; repo list = town root + PILOT_NS_EXTRA_REPOS).
run_neverstarted_wt() { # $1=FAKE_NEVERSTARTED_JSON  $2=PILOT_NS_EXTRA_REPOS
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:$TB_BIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_NEVERSTARTED_MINUTES=15 \
    PILOT_NS_EXTRA_REPOS="$2" \
    FAKE_NEVERSTARTED_JSON="$1" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}
_tbj() { printf '{"id":"%s","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"%s"}}' "$1" "$NS_OLD"; }
NS_TB="[$(_tbj tt-tb-dirty),$(_tbj tt-tb-untr),$(_tbj tt-tb-clean),$(_tbj tt-tb-none),$(_tbj tt-tb-par),$(_tbj tt-tb-broken),$(_tbj tt-tb-branch)]"
LOG16Z="$(run_neverstarted_wt "$NS_TB" "$TB_REPO")"
_tb_rel() { echo "$LOG16Z" | grep -E "releasing never-started in-flight bead $1 " >/dev/null; }
for _b in tt-tb-dirty tt-tb-untr tt-tb-broken tt-tb-branch; do
  if _tb_rel "$_b"; then bad "REGRESSION (ga-9jrt3o7): released $_b although its Traço BIM work exists / cannot be ruled out"; else ok "dispatcher keeps $_b (Traço BIM work present or unreadable)"; fi
done
for _b in tt-tb-clean tt-tb-none tt-tb-par; do
  if _tb_rel "$_b"; then ok "dispatcher still releases $_b (no work to lose — the guard did not turn into a deadlock)"; else bad "dispatcher no longer releases genuine orphan $_b"; fi
done
echo "$LOG16Z" | grep -E "tt-tb-dirty .*uncommitted work" >/dev/null && ok "the keep for the dirty worktree is logged with its reason" || bad "no log line explaining the dirty-worktree keep"
echo "$LOG16Z" | grep -E "tt-tb-broken .*could not be read" >/dev/null && ok "the keep for the unreadable worktree is logged with its reason" || bad "no log line explaining the unreadable-worktree keep"
# the pre-fix world, reproduced: the same dirty beads with traco-bim NOT in the repo list are released — this is the wa-lytych incident, and why the fix is the list.
LOG16Z0="$(run_neverstarted_wt "$NS_TB" "")"
if echo "$LOG16Z0" | grep -E "releasing never-started in-flight bead tt-tb-dirty " >/dev/null; then
  ok "control: with traco-bim absent from the repo list the dirty bead IS released (the incident, reproduced)"
else
  bad "control failed: dirty bead kept even without traco-bim in the list — the scenario is not testing the repo list"
fi

# 16z-3: drift-guard — the pieces are wired, not just defined.
echo "Scenario 16z-guard: ga-9jrt3o7 — worktree guard + extra repo wired into never-started recovery"
has "$DISPATCHER" '_beadid_has_live_worktree\(\)'                                        "live-worktree predicate is defined (ga-9jrt3o7)"
has "$DISPATCHER" '_ns_extra_repos\(\)'                                                  "extra-repo list is defined (ga-9jrt3o7)"
has "$DISPATCHER" '_beadid_has_branch "\$_bid" \|\| _beadid_has_live_worktree "\$_bid"'  "live-worktree predicate guards the release next to the branch check (ga-9jrt3o7)"
has "$DISPATCHER" '! _beadid_has_live_worktree "\$_bid" \\'                              "live-worktree predicate also guards the owner-grace path (ga-9jrt3o7)"
has "$DISPATCHER" '^      _ns_extra_repos$'                                              "extra repos are appended to _NS_BRANCH_REPOS (ga-9jrt3o7)"

# ── Scenario 17: domain-aware routing (gt-s1saw / wa-ihto) ────────────────────
# Bug gt-s1saw: the Pilot dispatched by rig POOL only — blind to which crew owns
# the bead's AREA. Three UI bugs touching lib/urblink_design_system.py (wa-tnl5,
# wa-rctg, wa-2p8i) landed on digo-wa — the data/email/financeiro owner, NOT the
# frontend owner — who bounced each back to the kanban; the Pilot then re-
# dispatched the SAME bug to digo every sweep, burning cycles in a loop (the
# epic ga-spd2n C3: "Pilot nunca despacha pra domínio errado").
#
# The fix consults a DOMAIN MAP before picking from the pool, FAIL-OPEN:
#   • bead_domain        classifies a bead into frontend / data / infra / "".
#   • rig_domain_owner   PREFERS the mapped owner (data → digo-wa).
#   • rig_domain_exclude DROPS a crew KNOWN NOT to own the area (frontend ≠ digo).
# Unknown domain or unmapped rig ⇒ the pool rotates exactly as before.
#
# The discriminating fixture: a FRONTEND bug (oldest, dispatched first) and a
# DATA bug in the SAME sweep. Blind routing would sink the frontend bug onto
# digo-wa (pool head); the fix must keep frontend OFF digo and still steer the
# data bug TO digo via the prefer rule.
builder_for_domain() { echo "$1" | grep "Builder target:.*domain=$2" | sed -E 's/.*Builder target: ([^ ]+).*/\1/' | head -1; }

WA_DOMAIN_BUGS='[
  {"id":"tt-wafe","title":"painel-historias: corrigir botao no design-system (lib/urblink_design_system.py)","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{"story.rig":"whatsapp_automation"}},
  {"id":"tt-wadata","title":"enrichment: backfill financeiro do ledger por email","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{"story.rig":"whatsapp_automation"}}
]'

echo "Scenario 17a: frontend bug (design-system) is kept OFF digo-wa (exclude rule)"
LOG17="$(run_capacity 10 "[]" 1 "$WA_DOMAIN_BUGS")"
FE_BUILDER="$(builder_for_domain "$LOG17" frontend)"
if [ -n "$FE_BUILDER" ] && [ "$FE_BUILDER" != "digo-wa" ]; then
  ok "frontend bug routed to a non-digo crew ($FE_BUILDER)"
elif [ "$FE_BUILDER" = "digo-wa" ]; then
  bad "REGRESSION: frontend bug landed on digo-wa (the re-dispatch loop)"
else
  bad "frontend bug was not classified/dispatched (no domain=frontend Builder target line)"
fi

echo "Scenario 17b: data bug (email/financeiro/enrichment) dispatched to wa-worker pool (digo-wa no longer in pool)"
# pilot-rewire: domain prefer for digo-wa is now a no-op because digo-wa is not in the
# wa-worker pool. Data bugs dispatch to a wa-worker slot (not held for digo-wa).
DATA_BUILDER="$(builder_for_domain "$LOG17" data)"
if echo "$DATA_BUILDER" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "data bug dispatched to wa-worker slot ($DATA_BUILDER) — domain prefer no-op for ephemeral pool"
elif [ -z "$DATA_BUILDER" ]; then
  bad "data bug was not dispatched (no domain=data Builder target line)"
else
  bad "data bug went to unexpected target: '${DATA_BUILDER:-none}' (expected wa-worker-N)"
fi

echo "Scenario 17c: both frontend and data WA bugs go to distinct wa-worker slots (no domain pinning)"
# pilot-rewire: with ephemeral pool, both frontend and data bugs pick from the same
# wa-worker-1..4 rotation. Domain routing (prefer/exclude) is a no-op for the new pool.
if [ -n "$FE_BUILDER" ] && [ -n "$DATA_BUILDER" ] && [ "$FE_BUILDER" != "$DATA_BUILDER" ]; then
  ok "frontend and data bugs dispatched to distinct wa-worker slots (frontend→$FE_BUILDER, data→$DATA_BUILDER)"
elif [ -n "$FE_BUILDER" ] && [ -n "$DATA_BUILDER" ] && [ "$FE_BUILDER" = "$DATA_BUILDER" ]; then
  bad "frontend and data bugs dispatched to SAME slot ($FE_BUILDER) — per-sweep slot uniqueness broken"
else
  bad "domain routing incomplete (frontend='${FE_BUILDER:-none}', data='${DATA_BUILDER:-none}')"
fi

echo "Scenario 17d: unknown-domain WA bug dispatched to wa-worker slot (FAIL-OPEN, no over-steer)"
WA_UNKNOWN='[{"id":"tt-waunk","title":"wa generic bug with no area signal","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG17D="$(run_capacity 10 "[]" 1 "$WA_UNKNOWN")"
UNK_BUILDER="$(builders_of "$LOG17D")"
if echo "$UNK_BUILDER" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "unknown-domain WA bug dispatched to wa-worker slot ($UNK_BUILDER) — fail-open, pool rotation"
elif [ -z "$UNK_BUILDER" ]; then
  bad "unknown-domain WA bug not dispatched (wa-worker slot available but not taken)"
else
  bad "unknown-domain WA bug went to unexpected target: '${UNK_BUILDER:-none}'"
fi
if echo "$LOG17D" | grep "Builder target:.*domain=none" >/dev/null; then
  ok "unknown domain logged as domain=none (classifier returned empty, no spurious steer)"
else
  bad "unknown-domain dispatch did not log domain=none"
fi

echo "Scenario 17e: drift-guard — the domain map is wired into the live dispatcher"
has "$DISPATCHER" 'bead_domain\(\)'         "bead_domain classifier is defined"
has "$DISPATCHER" 'rig_domain_owner\(\)'    "rig_domain_owner (prefer) map is defined"
has "$DISPATCHER" 'rig_domain_exclude\(\)'  "rig_domain_exclude (negative) map is defined"
has "$DISPATCHER" 'urblink_design_system'   "frontend classifier keys on the design-system path"
if grep -qE 'whatsapp_automation/frontend\|wa/frontend\)[[:space:]]*echo "digo-wa"' "$DISPATCHER"; then
  ok "WA frontend area excludes digo-wa (the reported mis-route)"
else
  bad "WA frontend→exclude-digo mapping not present in the dispatcher"
fi

# Scenario 17f: real-estate routes to peter + EXCLUDES oracle (the wa-nvn9/wa-o65d loop —
# property enrichment round-robined to oracle, a warming crew; oracle released, Pilot re-grabbed).
echo "Scenario 17f: real-estate → peter + exclude oracle; warming → oracle (owner-domain routing)"
_BD_FN="$(awk '/^bead_domain\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_RO_FN="$(awk '/^rig_domain_owner\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_RE_FN="$(awk '/^rig_domain_exclude\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_dom() { ( eval "$_BD_FN"; bead_domain "$1" ); }
_own() { ( eval "$_RO_FN"; rig_domain_owner whatsapp_automation "$1" ); }
_exc() { ( eval "$_RE_FN"; rig_domain_exclude whatsapp_automation "$1" ); }
RE_BEAD='{"title":"enriquecer deals/imóveis fora de BH com geometria+zoneamento do ArcGIS","description":"funil imovel-to-campanha + quarteirao_map"}'
WARM_BEAD='{"title":"aquecimento de chip novo no grupo","description":"on-device send"}'
[ "$(_dom "$RE_BEAD")" = real-estate ]          && ok "ArcGIS/imóvel enrichment → real-estate (not data→digo)" || bad "real-estate misclassified: '$(_dom "$RE_BEAD")'"
[ "$(_own real-estate)" = peter-wa ]            && ok "real-estate prefers peter-wa"                            || bad "real-estate owner wrong: '$(_own real-estate)'"
echo "$(_exc real-estate)" | grep oracle-wa >/dev/null  && ok "real-estate EXCLUDES oracle-wa (kills the loop oracle reported)" || bad "real-estate does not exclude oracle"
# wa-nvn9 root: peter-wa human-engaged → pool rotation picked thies-wa (not excluded). thies owns
# the satmap/visual layer only; peter owns the ArcGIS/zoneamento/imóvel enrichment pipeline.
echo "$(_exc real-estate)" | grep thies-wa >/dev/null  && ok "real-estate EXCLUDES thies-wa (wa-nvn9 misroute to thies when peter human-engaged)" || bad "real-estate does not exclude thies-wa"
# Confirm the wa-nvn9 title/description keywords (geometria+zoneamento+ArcGIS+quarteirao_map) classify real-estate.
NVNBEAD='{"title":"Contagem: enriquecer deals/imóveis fora de BH com geometria+zoneamento do ArcGIS (plugar no funil imovel-to-campanha + quarteirao_map)","description":"API ArcGIS pública de Contagem sem auth, f=geojson."}'
[ "$(_dom "$NVNBEAD")" = real-estate ]          && ok "wa-nvn9 exact title (geometria+zoneamento+ArcGIS+quarteirao_map) → real-estate" || bad "wa-nvn9 bead misclassified: '$(_dom "$NVNBEAD")'"
[ "$(_dom "$WARM_BEAD")" = warming ]            && ok "chip/aquecimento → warming"                              || bad "warming misclassified: '$(_dom "$WARM_BEAD")'"
[ "$(_own warming)" = oracle-wa ]               && ok "warming prefers oracle-wa"                               || bad "warming owner wrong: '$(_own warming)'"

# ── Scenario ga-cfc6wd: bare chip/aquecimento no longer hijacks ENGINE-CODE bugs
# into the ownerless warming domain (with crews ended, warming has no pool
# fallback — see rig_domain_requires_persistent_owner). Only counts as warming
# when the word appears near an actual on-device signal (aparelho/dispositivo/
# ADB); a domain:<x> label overrides everything else, checked first. Fixtures
# below are trimmed/paraphrased from the real beads that motivated this fix,
# not verbatim copies. ─────────────────────────────────────────────────────
echo "Scenario ga-cfc6wd: warming narrowed to on-device ops + domain:<x> label override"
EEQUM_SHAPED='{"title":"Note20-normal só recebe ~4 msgs/dia (cap 10) mesmo saudável — gargalo de atribuição, não execução nem queda","description":"Candidatos vistos por grep: lib/rewarm_on_recovery.py reancora a rampa de aquecimento pra chip que voltou de BAN. lib/chip_ban_detector.py mesma familia, mesmo gatilho de ban. Achar o codigo em slot_scheduler.py::_assign_slots_for_channel."}'
[ "$(_dom "$EEQUM_SHAPED")" != warming ]        && ok "wa-eequm-shaped scheduler bug (chip/aquecimento only as file-name/investigation context) is NOT warming → pool" || bad "REGRESSION (ga-cfc6wd): engine-code bug still misclassified as warming: '$(_dom "$EEQUM_SHAPED")'"
CHIP_REFUTED='{"title":"canal que volta nao e religado","description":"NAO e o estado do chip: todos os chips que estao enviando tambem estao em STANDBY no chip_pool. Hipotese refutada."}'
[ "$(_dom "$CHIP_REFUTED")" != warming ]        && ok "bare chip mention while REFUTING the chip-state hypothesis is NOT warming → pool" || bad "REGRESSION (ga-cfc6wd): text refuting chip-state still misclassified as warming: '$(_dom "$CHIP_REFUTED")'"
BANRISK_SIDEEFFECT='{"title":"113 leads parados sem retry automatico","description":"consumir teto do dia como qualquer envio novo, concentraria volume atipico nos chips, que e risco de ban. Diluir."}'
[ "$(_dom "$BANRISK_SIDEEFFECT")" != warming ]  && ok "chip/ban mentioned only as a retry-design side-effect is NOT warming → pool" || bad "REGRESSION (ga-cfc6wd): retry-queue bug still misclassified as warming: '$(_dom "$BANRISK_SIDEEFFECT")'"
REAL_WARMING='{"title":"rodar aquecimento dos chips novos no aparelho X"}'
[ "$(_dom "$REAL_WARMING")" = warming ]         && ok "genuine on-device ramp request (aquecimento ... no aparelho) still classifies warming" || bad "REGRESSION (ga-cfc6wd): genuine on-device warming request no longer classifies as warming: '$(_dom "$REAL_WARMING")'"
[ "$(_dom "$WARM_BEAD")" = warming ]            && ok "ga-cfc6wd control: Scenario 17f's own WARM_BEAD fixture (on-device send) unaffected" || bad "ga-cfc6wd REGRESSION: WARM_BEAD fixture broke: '$(_dom "$WARM_BEAD")'"
DOMAIN_OVERRIDE_DATA='{"title":"bug no chip pool","description":"aquecimento","labels":["domain:data","ctx:ready"]}'
[ "$(_dom "$DOMAIN_OVERRIDE_DATA")" = data ]    && ok "domain:data label overrides a chip/aquecimento keyword match → data" || bad "REGRESSION (ga-cfc6wd): domain:<x> label override not honored: '$(_dom "$DOMAIN_OVERRIDE_DATA")'"
DOMAIN_OVERRIDE_INFRA='{"title":"totally unrelated infra title","description":"nothing chip-related here","labels":["domain:infra"]}'
[ "$(_dom "$DOMAIN_OVERRIDE_INFRA")" = infra ]  && ok "domain:infra label wins even with zero infra keywords present" || bad "REGRESSION (ga-cfc6wd): domain:<x> label override not honored for a non-warming target: '$(_dom "$DOMAIN_OVERRIDE_INFRA")'"

# ── Scenario 17g (ga-uvfs6): warming dispatches DIRECTLY to oracle-wa ─────────
# Bug ga-uvfs6: rig_domain_owner has ALWAYS mapped warming→oracle-wa (Scenario
# 17 above), but the pilot-rewire (2026-06-25) moved WA to virtual pool slots
# (wa-worker-1..4) that pick_pool_builder's "prefer" step matches by EXACT
# NAME — oracle-wa is not a slot name, so the preference silently became dead
# code and Athos's 2026-07-17 decision that oracle-wa is the executor for
# warming/on-device never took effect (wa-srgv/wa-ys0cy misrouted to the
# generic wa-worker pool, refused there in a loop instead). Unlike Scenario
# 17b (data→digo-wa, deliberately STILL pool-routed per pilot-rewire), warming
# is structurally pool-INCOMPATIBLE — on-device chip work needs a live,
# continuous session an ephemeral wa-worker cannot hold — so
# rig_domain_requires_persistent_owner narrowly intercepts ONLY this domain
# before pick_pool_builder ever runs, dispatching straight to oracle-wa.
echo "Scenario 17g (ga-uvfs6): warming-domain WA bug dispatches DIRECTLY to oracle-wa, bypassing the wa-worker pool"
WARM_BUG='[{"id":"tt-wawarm","title":"aquecimento de chip novo no grupo (on-device send)","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:03Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG17G="$(run_capacity 10 "[]" 1 "$WARM_BUG")"
WARM_BUILDER="$(builder_for_domain "$LOG17G" warming)"
if [ "$WARM_BUILDER" = "oracle-wa" ]; then
  ok "warming bug dispatched DIRECTLY to oracle-wa (structural owner, ga-uvfs6 fix)"
elif echo "$WARM_BUILDER" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  bad "REGRESSION (ga-uvfs6): warming bug went to generic wa-worker pool ($WARM_BUILDER) instead of oracle-wa — the 2026-07-17 owner decision is not honored"
else
  bad "warming bug routed unexpectedly (got: '${WARM_BUILDER:-none}')"
fi
if echo "$LOG17G" | grep "gc.routed_to=wa-worker" >/dev/null; then
  bad "REGRESSION (ga-uvfs6): warming bug still stamped gc.routed_to=wa-worker despite direct oracle-wa dispatch"
else
  ok "warming bug did NOT receive gc.routed_to=wa-worker stamp (named-crew path used instead)"
fi

echo "Scenario 17h (ga-uvfs6 control): rig_domain_requires_persistent_owner stays narrow — data/frontend/real-estate remain pool-routed"
has "$DISPATCHER" 'rig_domain_requires_persistent_owner()' "rig_domain_requires_persistent_owner classifier is defined"
if grep -qE 'whatsapp_automation/warming\|wa/warming\)[[:space:]]*return 0' "$DISPATCHER"; then
  ok "rig_domain_requires_persistent_owner maps ONLY warming to a required persistent owner"
else
  bad "rig_domain_requires_persistent_owner does not map warming as expected"
fi
# Re-assert 17b's own data-domain expectation still holds with the new guard wired in
# (belt-and-suspenders: 17b already covers this, but this ties the regression explicitly
# to rig_domain_requires_persistent_owner rather than relying only on the shared fixture).
if echo "$DATA_BUILDER" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "ga-uvfs6 control: data bug (digo-wa mapped but NOT structurally required) still pool-routed ($DATA_BUILDER)"
else
  bad "ga-uvfs6 control: data bug unexpectedly bypassed the pool (got: '${DATA_BUILDER:-none}') — rig_domain_requires_persistent_owner too broad"
fi

# ── Scenario ga-ppx8h: warming-domain WA bug with a BUSY oracle-wa DEFERS —
# does NOT leak into the wa-worker pool ────────────────────────────────────
# Bug ga-ppx8h (found as a side-discovery while implementing ga-pp00f, filed
# without a live reproduction — this scenario supplies one): warming's
# rig_domain_exclude entry listed only NAMED crew (digo-wa mila-wa peter-wa
# thies-wa), which — like every domain except hex — does not intersect
# rig_to_builders' actual WA pool (wa-worker-1..4, per pilot-rewire), so it
# was inert dead code against pick_pool_builder's busy-owner fallback.
# Scenario 17g/17h above only exercise the IDLE-owner path (oracle-wa free);
# this is the busy-owner path Scenario ga-pp00f-c already proved for hex —
# cloned here for warming with oracle-wa/WARM_BUG standing in for
# batista-wa/HEX_BUG. ga-ppx8h's fix appends the actual pool-slot names to
# warming's rig_domain_exclude (alongside its historical crew-name
# exclusion), so this must now defer exactly like ga-pp00f-c, never leak.
NOW_ISO_PPX8H="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
INFLIGHT_PPX8H="[{\"id\":\"if-oracle\",\"labels\":[\"story:in-flight\",\"lane:small\"],\"updated_at\":\"$NOW_ISO_PPX8H\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-oracle\"}}]"
SESSIONS_PPX8H='{"sessions":[{"session_name":"oracle-wa","closed":false}]}'
SLINGMAP_PPX8H='{"tt-sling-oracle":"oracle-wa"}'

echo "Scenario ga-ppx8h-a: warming-domain WA bug with a BUSY oracle-wa DEFERS — does NOT leak into the wa-worker pool"
LOG_PPX8H_A="$(run_capacity 10 "$INFLIGHT_PPX8H" 1 "$WARM_BUG" "$SESSIONS_PPX8H" "$SLINGMAP_PPX8H")"
if echo "$LOG_PPX8H_A" | grep "Busy builders (live in-flight): oracle-wa" >/dev/null; then
  ok "busy-builder set computed with oracle-wa busy (fixture wired correctly)"
else
  bad "did not compute oracle-wa as busy — fixture not wired as intended, the result below is not trustworthy"
fi
WARMBUILDER_PPX8H_A="$(builders_of "$LOG_PPX8H_A")"
if echo "$WARMBUILDER_PPX8H_A" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  bad "REGRESSION (ga-ppx8h): warming bug leaked into the wa-worker pool ($WARMBUILDER_PPX8H_A) when oracle-wa was busy — reproduces the on-device misroute this fix exists to close"
elif [ -z "$WARMBUILDER_PPX8H_A" ]; then
  ok "warming bug correctly DEFERRED (no dispatch) while oracle-wa is busy — never touches the wa-worker pool"
else
  bad "warming bug went to an unexpected target while oracle-wa was busy: '$WARMBUILDER_PPX8H_A'"
fi
if echo "$LOG_PPX8H_A" | grep "deferring tt-wawarm to next sweep" >/dev/null; then
  ok "defer is logged explicitly (domain-excluded from the fallback pool, not a silent drop)"
else
  bad "no explicit defer log line found for tt-wawarm — investigate before trusting the outcome above"
fi

echo "Scenario ga-ppx8h-b (control): a non-warming WA bug in the SAME sweep as a busy-owner warming bug still dispatches normally"
TWO_BUGS_PPX8H="[$(echo "$WARM_BUG" | jq -c '.[0]'),$(echo "$WA_ONE_BUG" | jq -c '.[0]')]"
LOG_PPX8H_B="$(run_capacity 10 "$INFLIGHT_PPX8H" 1 "$TWO_BUGS_PPX8H" "$SESSIONS_PPX8H" "$SLINGMAP_PPX8H")"
NONWARM_BUILDER_PPX8H_B="$(echo "$LOG_PPX8H_B" | grep 'Builder target:' | grep -v 'domain=warming' | sed -E 's/.*Builder target: ([^ ]+).*/\1/' | head -1)"
if echo "$NONWARM_BUILDER_PPX8H_B" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "non-warming WA bug still dispatched to a wa-worker slot ($NONWARM_BUILDER_PPX8H_B) in the same sweep — warming exclusion is domain-scoped, not sweep-wide"
else
  bad "non-warming WA bug did not dispatch as expected (got: '${NONWARM_BUILDER_PPX8H_B:-none}') — warming fix may be over-broad"
fi

echo "Scenario ga-ppx8h-c: drift-guard — warming's rig_domain_exclude now includes the actual wa-worker pool-slot names"
if grep -qE 'whatsapp_automation/warming\|wa/warming\)[[:space:]]*echo "[^"]*wa-worker-1 wa-worker-2 wa-worker-3 wa-worker-4' "$DISPATCHER"; then
  ok "warming's rig_domain_exclude includes the wa-worker pool slots (the busy-owner leak fix)"
else
  bad "warming's rig_domain_exclude does not include the wa-worker pool slots — ga-ppx8h regression"
fi
# Control: re-assert the idle-owner path (Scenario 17g's own fixture/result) is
# unaffected by appending the pool-slot names to the exclude list.
if [ "$WARM_BUILDER" = "oracle-wa" ]; then
  ok "ga-ppx8h control: warming (Scenario 17g fixture) still dispatches to oracle-wa when idle, unaffected by the exclude-list change"
else
  bad "ga-ppx8h REGRESSION: warming idle-owner routing changed after fixing the exclude list (got: '${WARM_BUILDER:-none}')"
fi

# ── Scenario 17: reuse existing crew session, never spawn a 2nd (gt-4st3n) ────
# Bug gt-4st3n: the Pilot routed work to a crew identity via `gc sling <identity>`
# + an immediate nudge. When that crew ALREADY had a session this spawned/resumed
# a SECOND one alongside (origin=flag resume=--resume → crew-session-dedup drains
# the dup → looks like a reset) and interrupted work the crew may be doing for
# Athos. The fix classifies the target's session and, when one exists, REUSES it:
# ACTIVE → hook + non-interrupting `session submit --intent follow_up`; ASLEEP →
# `session wake` the existing session, then reuse; NONE → legacy spawn. The dog
# pool (gastown.dog) is exempt. PILOT_REUSE_SESSION=0 restores legacy behaviour.
#
# Helper: run a DRY sweep with PILOT_REUSE_SESSION forced to a chosen value.
run_capacity_reuse() { # $1=PILOT_REUSE_SESSION  $2=FAKE_BUGS_JSON  $3=FAKE_SESSIONS_JSON
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    PILOT_REUSE_SESSION="${1:-1}" \
    FAKE_INFLIGHT_JSON="[]" \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="${2:-}" \
    FAKE_SESSIONS_JSON="${3:-}" \
    FAKE_SLING_ASSIGNEES="" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# pilot-rewire: wa-worker-* and ps-worker are ephemeral (like gastown.dog) → excluded
# from session reuse. Use a ga-* HQ bug with property_scrapers content keywords so the
# domain guard routes it to batista-ps (a persistent named crew) to test the REUSE
# mechanism, which only applies to non-ephemeral crew identities.
GT4_PS_BUG='[{"id":"ga-gt4ps","title":"Mapear proprietarios falecidos scraper RFB (semanal)","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}]'
GT4_WA_BUG='[{"id":"tt-gt4wa","title":"gt-4st3n wa bug","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{"story.rig":"whatsapp_automation"}}]'
GT4_GC_BUG='[{"id":"tt-gt4gc","title":"gt-4st3n gascity bug","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}]'
GT4_SESS_ACTIVE='{"sessions":[{"session_name":"batista-ps","alias":"batista-ps","agent_name":"batista-ps","id":"ga-wisp-batista","state":"active","closed":false}]}'
GT4_SESS_ASLEEP='{"sessions":[{"session_name":"batista-ps","alias":"batista-ps","agent_name":"batista-ps","id":"ga-wisp-batista","state":"asleep","closed":false}]}'
GT4_SESS_NONE='{"sessions":[]}'
GT4_SESS_DOG='{"sessions":[{"session_name":"dog-1","alias":"gastown.dog-1","agent_name":"gastown.dog-1","id":"ga-wisp-dog1","state":"active","closed":false}]}'

echo "Scenario 17a: ACTIVE crew session → REUSE (hook + follow_up submit), never spawn/interrupt"
# Uses a PS bug → routes to batista-ps (persistent crew, reuse applies).
# wa-worker-* are ephemeral (like gastown.dog) → excluded from reuse.
LOG17A="$(run_capacity_reuse 1 "$GT4_PS_BUG" "$GT4_SESS_ACTIVE")"
if echo "$LOG17A" | grep -E "REUSE\(gt-4st3n\): batista-ps has an existing active session" >/dev/null; then
  ok "classified the active crew session for reuse (no 2nd spawn)"
else
  bad "did not classify the active session for reuse (expected REUSE(gt-4st3n) … batista-ps … active)"
fi
if echo "$LOG17A" | grep -E "WOULD: gc session submit batista-ps .* --intent follow_up" >/dev/null; then
  ok "delivers via non-interrupting follow_up submit to the existing session"
else
  bad "did not choose non-interrupting follow_up submit for the active session"
fi
if echo "$LOG17A" | grep "WOULD: gc session wake" >/dev/null; then
  bad "must NOT wake an already-active session"
else
  ok "active session is not waked (only asleep sessions are)"
fi

echo "Scenario 17b: ASLEEP crew session → wake the EXISTING session, then reuse (no parallel)"
LOG17B="$(run_capacity_reuse 1 "$GT4_PS_BUG" "$GT4_SESS_ASLEEP")"
if echo "$LOG17B" | grep -E "REUSE\(gt-4st3n\): batista-ps has an existing asleep session" >/dev/null; then
  ok "classified the asleep crew session for reuse"
else
  bad "did not classify the asleep session for reuse (expected REUSE(gt-4st3n) … batista-ps … asleep)"
fi
if echo "$LOG17B" | grep -E "WOULD: gc session wake batista-ps" >/dev/null; then
  ok "wakes the existing asleep session (no parallel spawn)"
else
  bad "did not wake the existing asleep session"
fi
if echo "$LOG17B" | grep -E "WOULD: gc session submit batista-ps .* --intent follow_up" >/dev/null; then
  ok "asleep path also delivers via non-interrupting follow_up submit"
else
  bad "asleep path did not choose follow_up submit"
fi

echo "Scenario 17c: NO existing session → spawn is correct (legacy sling path), no REUSE"
LOG17C="$(run_capacity_reuse 1 "$GT4_PS_BUG" "$GT4_SESS_NONE")"
if echo "$LOG17C" | grep "REUSE(gt-4st3n)" >/dev/null; then
  bad "REGRESSION: claimed reuse when no session exists (would never spawn → starvation)"
else
  ok "no session → no reuse (spawn path taken)"
fi
if echo "$LOG17C" | grep "spawn: no existing session" >/dev/null; then
  ok "logs the spawn path explicitly when there is no session to reuse"
else
  bad "did not log the spawn path for the no-session case"
fi

echo "Scenario 17d: gastown.dog is a DOG POOL → always spawn, exempt from reuse"
LOG17D="$(run_capacity_reuse 1 "$GT4_GC_BUG" "$GT4_SESS_DOG")"
if echo "$LOG17D" | grep "Builder target: gastown.dog" >/dev/null; then
  ok "gascity bug routed to the gastown.dog pool"
else
  bad "gascity bug did not route to gastown.dog (fixture drift)"
fi
if echo "$LOG17D" | grep "REUSE(gt-4st3n)" >/dev/null; then
  bad "REGRESSION: dog pool must be exempt — reuse would break multi-instance design"
else
  ok "dog pool exempt from reuse even with a live gastown.dog session present"
fi

echo "Scenario 17e: PILOT_REUSE_SESSION=0 restores legacy behaviour (no reuse classification)"
# Use a PS bug (batista-ps — persistent crew, reuse applies when flag=1).
# With flag=0, reuse must not fire even for persistent crew.
LOG17E="$(run_capacity_reuse 0 "$GT4_PS_BUG" "$GT4_SESS_ACTIVE")"
if echo "$LOG17E" | grep "REUSE(gt-4st3n)" >/dev/null; then
  bad "REGRESSION: reuse fired with PILOT_REUSE_SESSION=0 (flag not honoured)"
else
  ok "PILOT_REUSE_SESSION=0 disables reuse (legacy spawn+nudge path)"
fi

echo "Scenario 17f: drift-guard — reuse machinery wired into the live dispatcher"
has "$DISPATCHER" '_target_session_state\(\)'          "session-state classifier is defined"
has "$DISPATCHER" 'PILOT_REUSE_SESSION'                "reuse knob is wired"
has "$DISPATCHER" 'session submit .* --intent follow_up' "non-interrupting follow_up submit is used"
has "$DISPATCHER" 'gc --city "\$GC_CITY" session wake'  "asleep-session wake is wired"
# The reuse gate: PILOT_REUSE_SESSION=1 AND NOT an ephemeral pool target.
# pilot-rewire: wa-worker-* and gastown.dog are ephemeral → _skip_reuse=1 → exempt.
if grep -q '_skip_reuse' "$DISPATCHER" && grep -qE 'gastown\.dog.*wa-worker' "$DISPATCHER"; then
  ok "reuse gate uses _skip_reuse flag; gastown.dog and wa-worker excluded (pilot-rewire)"
else
  bad "reuse gate structure changed — _skip_reuse or ephemeral exclusion missing"
fi

# ── Scenario 18 (ga-lfvs6/ga-wgcyk/ga-m3n1x): DOMAIN-aware no-dog routing ─────
# A property_scrapers DOMAIN build authored as an HQ ga- bead (story.rig unset →
# inferred gascity → would route to gastown.dog) must NOT land on the dog: it is
# re-routed to the owning persistent crew (batista-ps) or DEFERRED, for ANY lane.
# Generic HQ work with no domain signal must STILL route to the dog (fail-open).
#
# These fixtures use ga-* (HQ) ids with NO story.rig, mirroring the real misroutes
# (ga-wgcyk RFB death-check scraper, ga-m3n1x ITBI/CNAE lote mapping). The default
# run_capacity has NO live batista-ps session and an empty busy/used set, so the
# domain build re-routes affirmatively to batista-ps (rule 2).
#
# NOTE: the early "Builder target:" log line is emitted at the routing step BEFORE
# the domain-route guard runs, so it still reads the rig-inferred gastown.dog. The
# AUTHORITATIVE dispatched builder is the post-guard sling line ("→ builder: X" /
# "builder=X"). dispatched_builder() reads that, not the pre-guard target.
dispatched_builder() { echo "$1" | grep -oE '→ story:in-flight \(builder=[^ )]+' | sed -E 's/.*builder=//' | head -1; }
echo "Scenario 18a: property_scrapers domain build (lane:small, ga- HQ bead) → batista-ps, NOT dog"
PS_DOMAIN_SMALL='[{"id":"ga-wgtest","title":"Mapeamento automatico de falecimento de proprietarios idosos (scraper RFB semanal)","priority":3,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-06-12T00:00:01Z","metadata":{"story.o_que_e":"scraper semanal que verifica na Receita Federal o CPF dos proprietarios dos imoveis de interesse"}}]'
LOG18A="$(run_capacity 10 "[]" 1 "$PS_DOMAIN_SMALL")"
B18A="$(dispatched_builder "$LOG18A")"
if [ "$B18A" = "batista-ps" ]; then
  ok "lane:small property_scrapers domain build routed to batista-ps (not the dog)"
elif echo "$B18A" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION: domain build landed on the dog pool ($B18A) — the recurring misroute"
else
  bad "domain build routed unexpectedly (got: '${B18A:-none}')"
fi
if echo "$LOG18A" | grep "ga-lfvs6: .* domain build .* routing to the owning persistent crew batista-ps" >/dev/null; then
  ok "domain-route guard logged the re-route to batista-ps"
else
  bad "domain-route guard did not log the affirmative re-route"
fi

echo "Scenario 18b: data-build (ITBI/CNAE, lane:small, ga- HQ bead) → batista-ps, NOT dog"
PS_DOMAIN_DATA='[{"id":"ga-m3test","title":"Mapear compradores de lotes em BH — segmentacao PF/PJ por CNAE","priority":3,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-06-12T00:00:02Z","metadata":{"story.dependencias":"Acesso aos dados de ITBI de BH e a uma fonte de CNAE por CNPJ (Receita Federal)"}}]'
LOG18B="$(run_capacity 10 "[]" 1 "$PS_DOMAIN_DATA")"
B18B="$(dispatched_builder "$LOG18B")"
if [ "$B18B" = "batista-ps" ]; then
  ok "lane:small ITBI/CNAE data-build routed to batista-ps (not the dog)"
elif echo "$B18B" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION: data-build landed on the dog pool ($B18B)"
else
  bad "data-build routed unexpectedly (got: '${B18B:-none}')"
fi

echo "Scenario 18c: generic HQ work (no domain signal) STILL routes to gastown.dog (fail-open)"
LOG18C="$(run_capacity 10 "[]" 1 "$FIVE_SMALL_BUGS")"
B18C="$(builders_of "$LOG18C")"
if [ "$(echo "$B18C" | grep -c .)" -ge 5 ] && [ -z "$(echo "$B18C" | grep -vE '^gastown\.dog$')" ]; then
  ok "all generic HQ dispatches still target gastown.dog (domain guard is fail-open)"
else
  bad "REGRESSION: generic HQ routing changed (got: $(echo "$B18C" | sort -u | tr '\n' ' '))"
fi
if echo "$LOG18C" | grep "ga-lfvs6:" >/dev/null; then
  bad "domain-route guard fired on generic HQ work (false positive)"
else
  ok "domain-route guard stayed silent on generic HQ work (no false positive)"
fi

echo "Scenario 18d: lane:big property_scrapers domain build → batista-ps (guard is lane-agnostic)"
# Proves the new guard generalises the lane:big nodog guard to data-build content:
# even a lane:big domain build with no story.rig reaches the crew, not the dog.
PS_DOMAIN_BIG='[{"id":"ga-bigtest","title":"Georreferenciar imoveis Contagem — match cadastral (cadastro PBH + geocode)","priority":2,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:big","story:approved"],"assignee":null,"created_at":"2026-06-16T00:00:01Z","metadata":{"story.notebook":"Hex Compatibilizar ads - Fase 1; pesquisa_mercado.lotes_cadastro_match"}}]'
LOG18D="$(run_capacity 10 "[]" 1 "$PS_DOMAIN_BIG")"
B18D="$(dispatched_builder "$LOG18D")"
if [ "$B18D" = "batista-ps" ]; then
  ok "lane:big domain build also routed to batista-ps (lane-agnostic)"
elif echo "$B18D" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION: lane:big domain build landed on the dog pool ($B18D)"
else
  bad "lane:big domain build routed unexpectedly (got: '${B18D:-none}')"
fi

echo "Scenario 18e: domain build DEFERS (no dog) when the owning crew is BUSY this sweep"
# batista-ps already holds live in-flight work → busy set → the domain build must
# DEFER (leave queued), never fall back to a dog. Correct backpressure.
# ga-ipk1oz: a FUNCTION, not a captured value — Scenario ga-2n7xw reuses this exact fixture ~4000 lines (hours, on a
# saturated box) later, where a stamp taken here is >2h old and the dispatcher no longer counts batista-ps as busy.
# Every consumer calls it where it USES it, so the stamp is "now" at that point.
_inflight18e_json() {
  printf '[{"id":"if-ps","labels":["story:in-flight","lane:small"],"updated_at":"%s","metadata":{"pilot.sling_bead":"tt-sling-ps"}}]' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
INFLIGHT18E="$(_inflight18e_json)"
SESSIONS18E='{"sessions":[{"session_name":"batista-ps","closed":false}]}'
SLINGMAP18E='{"tt-sling-ps":"batista-ps"}'
LOG18E="$(run_capacity 10 "$INFLIGHT18E" 1 "$PS_DOMAIN_SMALL" "$SESSIONS18E" "$SLINGMAP18E")"
B18E="$(dispatched_builder "$LOG18E")"
if echo "$B18E" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION: domain build fell back to a dog while batista-ps was busy ($B18E)"
elif [ "$B18E" = "batista-ps" ]; then
  bad "domain build dispatched to batista-ps despite it being busy (mutex bypass)"
elif echo "$LOG18E" | grep "ga-lfvs6: REFUSING" >/dev/null; then
  ok "domain build DEFERRED (no dispatch, no dog) while owning crew busy — correct backpressure"
elif [ -z "$B18E" ]; then
  ok "domain build not dispatched to any builder while owning crew busy (deferred)"
else
  bad "domain build routed unexpectedly while busy (got: '${B18E:-none}')"
fi

echo "Scenario 18f: drift-guard — the domain-route guard is wired into the live dispatcher"
has "$DISPATCHER" 'PILOT_DOMAIN_ROUTE_GUARD'            "domain-route guard knob is wired"
has "$DISPATCHER" 'bead_content_rig\(\)'               "content→rig classifier is defined"
has "$DISPATCHER" 'rig_domain_default_builder\(\)'     "domain→persistent-crew map is defined"

# ── Scenario 18g/18h (ga-lt8cw/ga-nq64a): WA-integration beads that CARRY property
# vocabulary must NOT misroute to property_scrapers/batista-ps. ROOT: bead_content_rig
# checked property keywords first, so a pipedrive deal ("imóveis do proprietário") or
# the itbi_drive_bridge ("ITBI/Hex") matched property and landed on batista-ps, which
# circuit-broke it → re-dispatch loop. The WA-integration precedence (pipedrive/whapi/
# whatsapp/urblink/drive bridge) must win, so these defer (or route to a live WA owner),
# never to property_scrapers or a dog.
echo "Scenario 18g (ga-lt8cw): WA pipedrive feature with property nouns → NOT property_scrapers/dog"
WA_PIPEDRIVE='[{"id":"ga-lt8test","title":"Pipedrive: incluir demais imoveis do mesmo proprietario ao enviar deal","priority":3,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-06-12T00:00:03Z","metadata":{"story.o_que_e":"ao enviar um deal ao pipedrive o payload inclui os demais imoveis do mesmo proprietario CPF/CNPJ"}}]'
LOG18G="$(run_capacity 10 "[]" 1 "$WA_PIPEDRIVE")"
B18G="$(dispatched_builder "$LOG18G")"
if [ "$B18G" = "batista-ps" ]; then
  bad "REGRESSION (ga-lt8cw): WA pipedrive feature misrouted to property_scrapers/batista-ps"
elif echo "$B18G" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (ga-lt8cw): WA pipedrive feature landed on the dog pool ($B18G)"
elif echo "$LOG18G" | grep "whatsapp_automation domain build" >/dev/null || [ -z "$B18G" ]; then
  ok "WA pipedrive feature classified WA → deferred/owned, not the property misroute"
else
  bad "WA pipedrive feature routed unexpectedly (got: '${B18G:-none}')"
fi

echo "Scenario 18h (ga-nq64a): WA itbi_drive_bridge feature with ITBI/Hex nouns → NOT property_scrapers/dog"
WA_BRIDGE='[{"id":"ga-nqtest","title":"ITBI bridge dispara itbi_combiner via Hex API quando espelha mes novo","priority":2,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-06-18T00:00:01Z","metadata":{"story.o_que_e":"o scripts/itbi_drive_bridge.py espelha o relatorio ITBI para a pasta Drive e dispara o notebook itbi_combiner Hex via run API; scrapers PBH"}}]'
LOG18H="$(run_capacity 10 "[]" 1 "$WA_BRIDGE")"
B18H="$(dispatched_builder "$LOG18H")"
if [ "$B18H" = "batista-ps" ]; then
  bad "REGRESSION (ga-nq64a): WA itbi_drive_bridge feature misrouted to property_scrapers/batista-ps"
elif echo "$B18H" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (ga-nq64a): WA bridge feature landed on the dog pool ($B18H)"
elif echo "$LOG18H" | grep "whatsapp_automation domain build" >/dev/null || [ -z "$B18H" ]; then
  ok "WA bridge feature classified WA → deferred/owned, not the property misroute"
else
  bad "WA bridge feature routed unexpectedly (got: '${B18H:-none}')"
fi

echo "Scenario 18i: drift-guard — WA-integration precedence is wired into bead_content_rig"
has "$DISPATCHER" 'WA-INTEGRATION PRECEDENCE'          "WA-integration precedence guard is wired"

# Scenario 18j (batista-ps 2026-06-22): painel/kanban/dashboard beads carry property nouns
# (they DISPLAY property data, and "contagem"=count reads as the city Contagem) so they were
# misrouting to property_scrapers. The painel UI is mila's (WA) domain — property_scrapers
# builds the SCRAPERS, not the UI. bead_content_rig's WA precedence now includes painel/kanban.
echo "Scenario 18j: painel/kanban dashboard → whatsapp_automation, not property_scrapers (ga-wm12t)"
_BCR_FN="$(awk '/^bead_content_rig\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_bcr() { ( eval "$_BCR_FN"; bead_content_rig "$1" ); }
WM='{"title":"Dashboard: multi-rig kanban + filter pills por rig/tipo com contagem","description":"painel.urblink.com.br"}'
PROP='{"title":"Scraper de cadastro ITBI de imóveis e lotes em Contagem","description":"consolidar MotherDuck"}'
HEXD='{"title":"Hex notebook dashboard de lotes/proprietários","description":"RFB CNPJ"}'
[ "$(_bcr "$WM")" = whatsapp_automation ] && ok "ga-wm12t kanban/painel dashboard → whatsapp_automation (misroute fixed)"    || bad "painel dashboard still misroutes: '$(_bcr "$WM")'"
[ "$(_bcr "$PROP")" = property_scrapers ] && ok "genuine ITBI/lote scraper still → property_scrapers (no regression)"        || bad "property scraper broke: '$(_bcr "$PROP")'"
[ "$(_bcr "$HEXD")" = property_scrapers ] && ok "Hex-notebook dashboard (no painel/kanban) stays property_scrapers (edge safe)" || bad "Hex dashboard over-caught: '$(_bcr "$HEXD")'"

# ── Scenario 18k (ga-nlh79): OWNER-AUTHORITATIVE rig precedence ────────────────
# A ga-* bead whose created_by is a *-wa crew must route to whatsapp_automation
# even when the bead title/description contains property-vocabulary nouns (ITBI,
# Contagem, Hex) that would otherwise trigger property_scrapers in bead_content_rig.
# This is the ga-wuzeg/ga-nq64a/ga-lt8cw/wa-86jr root: the *-wa OWNER is more
# authoritative than keyword inference — the creator IS the domain signal.
# Also verifies: a genuine property bead (created_by=batista-ps) still → property.
echo "Scenario 18k (ga-nlh79): *-wa owner → whatsapp_automation BEFORE content inference"
# Fixture: ga-* bead, created_by=batista-wa, title mentions ITBI/Contagem (property nouns)
WA_OWNER_ITBI='[{"id":"ga-wuztest","title":"Contagem cadastre bulk-load via ITBI bridge — code-mode MCP servers","priority":3,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"batista-wa","created_at":"2026-06-01T00:00:01Z","metadata":{}}]'
LOG18K="$(run_capacity 10 "[]" 1 "$WA_OWNER_ITBI")"
B18K="$(dispatched_builder "$LOG18K")"
if [ "$B18K" = "batista-ps" ]; then
  bad "REGRESSION (ga-nlh79): *-wa-owned bead with ITBI/Contagem nouns misrouted to batista-ps — owner-authoritative guard not firing"
elif echo "$B18K" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (ga-nlh79): *-wa-owned bead landed on dog pool — owner guard not promoting to WA crew"
elif echo "$LOG18K" | grep "ga-nlh79.*owner-authoritative\|whatsapp_automation.*domain build\|REFUSING.*whatsapp_automation" >/dev/null || [ -z "$B18K" ]; then
  ok "ga-nlh79: *-wa-owned bead with property nouns → WA domain (not batista-ps), owner guard fired"
else
  bad "ga-nlh79: *-wa-owned bead routed unexpectedly (got: '${B18K:-none}')"
fi
# Fixture: created_by=mila-wa, no WA magic keyword in title (code-mode MCP servers)
WA_OWNER_NOMATCH='[{"id":"ga-miltest","title":"code-mode MCP servers configuration for context injection","priority":3,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"mila-wa","created_at":"2026-06-01T00:00:02Z","metadata":{}}]'
LOG18K2="$(run_capacity 10 "[]" 1 "$WA_OWNER_NOMATCH")"
B18K2="$(dispatched_builder "$LOG18K2")"
if [ "$B18K2" = "batista-ps" ]; then
  bad "REGRESSION (ga-nlh79): mila-wa-owned bead with no WA keyword misrouted to batista-ps"
elif echo "$B18K2" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (ga-nlh79): mila-wa-owned bead landed on dog pool"
elif echo "$LOG18K2" | grep "ga-nlh79.*owner-authoritative\|whatsapp_automation.*domain build\|REFUSING.*whatsapp_automation" >/dev/null || [ -z "$B18K2" ]; then
  ok "ga-nlh79: mila-wa-owned bead with no WA keyword → WA domain, owner guard fired"
else
  bad "ga-nlh79: mila-wa-owned bead routed unexpectedly (got: '${B18K2:-none}')"
fi
# Preservation: genuine property bead (no *-wa owner) still → property_scrapers
PS_OWNER_GENUINE='[{"id":"ga-pstest","title":"Scraper RFB: mapear proprietarios de imoveis em Contagem via CNAE/ITBI","priority":3,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"batista-ps","created_at":"2026-06-01T00:00:03Z","metadata":{"story.o_que_e":"scraper semanal que verifica na Receita Federal o CPF dos proprietarios"}}]'
LOG18K3="$(run_capacity 10 "[]" 1 "$PS_OWNER_GENUINE")"
B18K3="$(dispatched_builder "$LOG18K3")"
if [ "$B18K3" = "batista-ps" ]; then
  ok "ga-nlh79 preservation: genuine property bead (batista-ps owner) still routes to batista-ps"
elif echo "$B18K3" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION: genuine property bead landed on dog (owner guard over-fired on ps owner)"
else
  bad "REGRESSION: genuine property bead routed unexpectedly (got: '${B18K3:-none}')"
fi
echo "Scenario 18k: drift-guard — owner-authoritative rig guard is wired"
has "$DISPATCHER" 'ga-nlh79'                            "ga-nlh79 owner-authoritative guard is wired"
has "$DISPATCHER" 'PILOT_OWNER_RIG_GUARD'               "PILOT_OWNER_RIG_GUARD env-gate is wired"
has "$DISPATCHER" 'owner-authoritative rig'             "ga-nlh79 log message wired"

# ── Scenario 18l (ga-l5ud0): launchd bundle-ID strip — bead_content_rig must NOT
# match "whatsapp" from a plist bundle-ID token (com.whatsapp.peter-predeploy-check).
# ROOT: ga-h55xa "repointar com.whatsapp.peter-predeploy-check pra root worktree" was
# classified as whatsapp_automation because bare "whatsapp" matched the WA-integration
# precedence regex — the plist daemon name, NOT the bead's actual domain. Fix: strip
# reverse-DNS bundle-ID patterns (com.<word>.<word>) before the regex fires.
echo "Scenario 18l (ga-l5ud0): launchd bundle-ID in bead → NOT whatsapp_automation (FIX #1)"
_BCR_FN18L="$(awk '/^bead_content_rig\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_bcr_18l() { ( eval "$_BCR_FN18L"; bead_content_rig "$1" ); }
# ga-h55xa fixture: plist bundle-ID in title/description — infra/peter domain, NOT WA
PETER_PLIST='{"id":"ga-h55xa","title":"Produção canônica (peter): repointar com.whatsapp.peter-predeploy-check pra root worktree","description":"launchd com.whatsapp.peter-predeploy-check roda de crew/peter/scripts/peter/predeploy_check.sh. AÇÃO: repointar plist pra scripts/peter/predeploy_check.sh","labels":["ctx:ready","exec:manual"]}'
PLIST_RIG="$(_bcr_18l "$PETER_PLIST")"
if [ "$PLIST_RIG" = "whatsapp_automation" ]; then
  bad "REGRESSION (ga-l5ud0): com.whatsapp.peter plist bundle-ID still misroutes to whatsapp_automation — bundle-ID strip not applied"
elif [ -z "$PLIST_RIG" ]; then
  ok "ga-l5ud0: com.whatsapp.* plist bundle-ID stripped → no domain inferred (infra/HQ, correct)"
else
  ok "ga-l5ud0: plist bead classified as '$PLIST_RIG' (not WA — bundle-ID strip working)"
fi
# Preservation: a genuine WA messaging bead must still → whatsapp_automation
LEGIT_WA='{"id":"ga-watest","title":"integrar whatsapp via whapi para disparo de mensagem","description":"envio de mensagem automatica via pipedrive","labels":["lane:small"]}'
LEGIT_RIG="$(_bcr_18l "$LEGIT_WA")"
[ "$LEGIT_RIG" = "whatsapp_automation" ] \
  && ok "ga-l5ud0 preservation: genuine WA messaging bead still → whatsapp_automation" \
  || bad "REGRESSION (ga-l5ud0): genuine WA bead broken by bundle-ID strip: '$LEGIT_RIG'"
# Verify: com.gascity.* bundle-IDs also stripped (no infra plist names leak domain)
GASCITY_PLIST='{"id":"ga-infra","title":"repointar com.gascity.context-check-dispatcher para scripts/","description":"o daemon com.gascity.pilot-dispatcher.plist aponta pro diretório errado","labels":[]}'
GC_RIG="$(_bcr_18l "$GASCITY_PLIST")"
[ "$GC_RIG" = "whatsapp_automation" ] \
  && bad "REGRESSION (ga-l5ud0): com.gascity.* plist still matches WA regex — bundle-ID strip incomplete" \
  || ok "ga-l5ud0: com.gascity.* infra plist → no WA match (correct)"
echo "Scenario 18l: drift-guard — bundle-ID strip is wired into bead_content_rig"
has "$DISPATCHER" 'ga-l5ud0 FIX #1'                    "ga-l5ud0 bundle-ID strip comment wired"
has "$DISPATCHER" 'bundle-ID'                           "bundle-ID strip keyword wired"

# ── Scenario 18m/18n (ga-tgo7q/ga-evjs2, 2026-07-02): gascity-FRAMEWORK beads that
# bead_content_rig mis-infers as a PRODUCT rig on an INCIDENTAL keyword must still
# DISPATCH to the dog pool (framework work builds on the HQ checkout the dog HAS),
# NEVER be REFUSED + 1h-held. ROOT of the ~22h / 336-loop pipeline stall: an infra
# bead whose text merely NAMES "whatsapp_automation" (the rig it repros on) or says
# "Disparou" (⊃ the WA keyword "disparo") → bead_content_rig=whatsapp_automation →
# rule (3) REFUSING (WA has no rig_domain_default_builder) → pilot:held every sweep,
# dispatching NOTHING though these were the ONLY buildable beads. FIX: bead_domain
# (which checks the 4 PRODUCT domains BEFORE infra) == infra ⇒ clear the mis-inferred
# product rig ⇒ the guard fails open (dispatches to the dog). dispatched_builder reads
# the POST-guard sling line, so it is populated ONLY if the bead actually dispatched
# (a REFUSED bead returns before that line → empty).
echo "Scenario 18m (ga-tgo7q): infra bead naming 'whatsapp_automation' → dog dispatch, NOT refused/held"
INFRA_LIFO='[{"id":"ga-tgtest","title":"quality-gate-dispatcher marker selection is newest-first (LIFO), not FIFO — starves old healthy markers","priority":2,"issue_type":"bug","description":"packs/town-deltas/assets/quality-gate-dispatcher.sh marker-selection jq is LIFO; fix the dispatcher sort to FIFO. NB this repro is on whatsapp_automation, 5 active crews.","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-01T00:00:01Z","metadata":{}}]'
INFRA_LIFO_OBJ="$(echo "$INFRA_LIFO" | jq -c '.[0]')"
# Precondition: bead_content_rig STILL mis-infers WA (the classifier the guard used to refuse on)…
[ "$(_bcr "$INFRA_LIFO_OBJ")" = whatsapp_automation ] && ok "precondition: bead_content_rig still mis-infers whatsapp_automation (incidental 'whatsapp' token)" || bad "precondition changed: bead_content_rig='$(_bcr "$INFRA_LIFO_OBJ")'"
# …but bead_domain classifies it as framework (infra), which is the exemption's key.
[ "$(_dom "$INFRA_LIFO_OBJ")" = infra ] && ok "bead_domain classifies ga-tgo7q shape as infra (framework)" || bad "bead_domain not infra: '$(_dom "$INFRA_LIFO_OBJ")'"
LOG18M="$(run_capacity 10 "[]" 1 "$INFRA_LIFO")"
B18M="$(dispatched_builder "$LOG18M")"
if echo "$B18M" | grep -E '^gastown\.dog' >/dev/null; then
  ok "infra bead DISPATCHED to the dog pool ($B18M) — framework work builds on the dog (fix works)"
elif [ -z "$B18M" ] && echo "$LOG18M" | grep "REFUSING" >/dev/null; then
  bad "REGRESSION: infra bead REFUSED to the dog pool + held (the ga-tgo7q 336-loop stall)"
else
  bad "infra bead routed unexpectedly (got: '${B18M:-none}')"
fi
echo "$LOG18M" | grep "framework-dog-exempt: ga-tgtest" >/dev/null && ok "exemption logged for ga-tgo7q shape" || bad "framework-dog-exempt not logged for ga-tgo7q shape"
echo "$LOG18M" | grep "REFUSING to dispatch whatsapp_automation domain build ga-tgtest" >/dev/null && bad "ga-tgo7q shape still refused (bug present)" || ok "ga-tgo7q shape NOT refused (no pilot:held loop)"

echo "Scenario 18m2 (ga-tgo7q, guard OFF): PILOT_FRAMEWORK_DOG_EXEMPT=0 reproduces the REFUSE+hold bug"
LOG18M0="$(PILOT_FRAMEWORK_DOG_EXEMPT=0 run_capacity 10 "[]" 1 "$INFRA_LIFO")"
B18M0="$(dispatched_builder "$LOG18M0")"
if [ -z "$B18M0" ] && echo "$LOG18M0" | grep "REFUSING to dispatch whatsapp_automation domain build ga-tgtest" >/dev/null; then
  ok "with exemption OFF the bead is REFUSED+held (proves the fix is EXACTLY what flips the behaviour)"
else
  bad "toggle-off did not reproduce the refuse (knob not wired?) got builder='${B18M0:-none}'"
fi

echo "Scenario 18n (ga-evjs2): infra bead saying 'Disparou' (⊃ disparo) → dog dispatch, NOT refused"
INFRA_REVIEWER='[{"id":"ga-evtest","title":"Gate reviewer death-spiral on LARGE diffs: REVIEWER_STALE_SECS=300 fixed freeze-kill doesnt scale with diff size","priority":1,"issue_type":"bug","description":"big-diff reviewers false-reaped at 5min. Disparou throughput-stall watchdog + agent respawns; Dolt+quota burn. Scale the reviewer stale timeout with diff size.","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-01T00:00:02Z","metadata":{}}]'
INFRA_REV_OBJ="$(echo "$INFRA_REVIEWER" | jq -c '.[0]')"
# ga-r4jnu (2026-07-26): bead_content_rig now word-boundaries "disparo" (\bdisparos?\b),
# so "Disparou" no longer mis-infers whatsapp_automation AT SOURCE — one layer earlier
# than this scenario originally exercised. The framework-dog-exempt safety net below is
# consequently NOT needed for this exact fixture anymore (nothing left to exempt); the
# outcome that actually matters — dispatch to the dog, never refused — is unchanged.
[ -z "$(_bcr "$INFRA_REV_OBJ")" ] && ok "ga-r4jnu: bead_content_rig no longer mis-infers whatsapp_automation from 'Disparou' (fixed one layer earlier than the exemption)" || bad "bead_content_rig still mis-infers: '$(_bcr "$INFRA_REV_OBJ")' (ga-r4jnu word-boundary fix not wired?)"
[ "$(_dom "$INFRA_REV_OBJ")" = infra ] && ok "bead_domain classifies ga-evjs2 shape as infra (framework) — unaffected by the ga-r4jnu fix" || bad "bead_domain not infra: '$(_dom "$INFRA_REV_OBJ")'"
LOG18N="$(run_capacity 10 "[]" 1 "$INFRA_REVIEWER")"
B18N="$(dispatched_builder "$LOG18N")"
if echo "$B18N" | grep -E '^gastown\.dog' >/dev/null; then
  ok "gate-reviewer infra bead DISPATCHED to the dog pool ($B18N) — fix works"
elif [ -z "$B18N" ] && echo "$LOG18N" | grep "REFUSING" >/dev/null; then
  bad "REGRESSION: gate-reviewer infra bead REFUSED to the dog pool + held (the ga-evjs2 stall)"
else
  bad "gate-reviewer infra bead routed unexpectedly (got: '${B18N:-none}')"
fi
echo "$LOG18N" | grep "framework-dog-exempt: ga-evtest" >/dev/null && bad "exemption fired for ga-evjs2 shape but bead_content_rig should already be empty post-ga-r4jnu (redundant firing suggests the word-boundary fix regressed)" || ok "framework-dog-exempt correctly silent for ga-evjs2 shape (ga-r4jnu: nothing to exempt — bead_content_rig already returns empty)"

echo "Scenario 18o (no regression): genuine PRODUCT-domain beads are NEVER infra-exempted → still steered to crew"
# The exemption keys on bead_domain=infra; a real product build classifies as its PRODUCT
# domain (checked BEFORE infra), so it is untouched. Prove both the classifier and the e2e route.
[ "$(_dom "$WARM_BEAD")" = warming ]        && ok "warming bead stays warming (NOT infra) → owner steering intact" || bad "warming reclassified: '$(_dom "$WARM_BEAD")'"
[ "$(_dom "$RE_BEAD")" = real-estate ]      && ok "real-estate bead stays real-estate (NOT infra)"                 || bad "real-estate reclassified: '$(_dom "$RE_BEAD")'"
[ "$(_own warming)" = oracle-wa ]           && ok "warming still owned by oracle-wa (steering preserved)"          || bad "warming owner changed: '$(_own warming)'"
[ "$(_own real-estate)" = peter-wa ]        && ok "real-estate still owned by peter-wa (steering preserved)"       || bad "real-estate owner changed: '$(_own real-estate)'"
# End-to-end: the property_scrapers domain build (18a fixture) must STILL reach batista-ps,
# not the dog — proving the exemption did not swallow product-domain routing.
LOG18O="$(run_capacity 10 "[]" 1 "$PS_DOMAIN_SMALL")"
B18O="$(dispatched_builder "$LOG18O")"
[ "$B18O" = batista-ps ] && ok "property_scrapers domain build STILL → batista-ps (product routing not regressed)" || bad "REGRESSION: property build → '${B18O:-none}' (expected batista-ps)"
echo "$LOG18O" | grep "framework-dog-exempt" >/dev/null && bad "exemption wrongly fired on a property build" || ok "exemption stayed silent on the property build (bead_domain≠infra)"

echo "Scenario 18p (fail-open): a ga- HQ bead with NO domain signal → dog dispatch, exemption silent"
NODOMAIN='[{"id":"ga-nodtest","title":"bump the sweep log verbosity flag default","priority":3,"issue_type":"bug","description":"flip a logging default; no domain content whatsoever","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-01T00:00:03Z","metadata":{}}]'
NODOMAIN_OBJ="$(echo "$NODOMAIN" | jq -c '.[0]')"
[ -z "$(_bcr "$NODOMAIN_OBJ")" ] && ok "no-domain bead: bead_content_rig empty (nothing to exempt)" || bad "no-domain bead unexpectedly inferred rig: '$(_bcr "$NODOMAIN_OBJ")'"
LOG18P="$(run_capacity 10 "[]" 1 "$NODOMAIN")"
B18P="$(dispatched_builder "$LOG18P")"
echo "$B18P" | grep -E '^gastown\.dog' >/dev/null && ok "unknown-domain HQ bead dispatched to the dog (fail-open unchanged)" || bad "unknown-domain HQ bead routed unexpectedly: '${B18P:-none}'"
echo "$LOG18P" | grep "framework-dog-exempt" >/dev/null && bad "exemption fired on a no-domain bead (should only touch an inferred product rig)" || ok "exemption silent on no-domain bead (only acts on a mis-inferred product rig)"

echo "Scenario 18q: drift-guard — framework-dog-exempt is wired into the live dispatcher"
has "$DISPATCHER" 'PILOT_FRAMEWORK_DOG_EXEMPT'   "framework-dog-exempt knob is wired"
has "$DISPATCHER" 'framework-dog-exempt'         "framework-dog-exempt log/tag is wired"

# ── Scenario 18q2 (ga-1mqdz AC2): infra signal SHADOWED by an earlier-precedence
# product-domain keyword must still exempt — condition (a) alone misses this ──
# Bug ga-1mqdz: bead_domain checks frontend/real-estate/warming/data BEFORE infra
# (by design — its OTHER caller, rig_domain_owner/exclude crew-picking, wants
# "most-specific product domain wins"), so a bead that matches BOTH an infra
# keyword (dispatcher/gate/dolt/framework/…) AND an earlier-checked product
# keyword (e.g. \bkanban\b/\bpainel\b, frontend's regex) classifies as the
# EARLIER domain, never reaching "infra" — hiding a genuine infra signal from
# exemption (a). Real incident (dolt_diff-confirmed): ga-t8274/ga-i0n83, two
# Pilot/gate-dispatcher framework bugs that ALSO describe a SYMPTOM ("o painel
# mostra N beads presos", tripping kanban/painel) — REFUSED+held 3x over
# ~2h40m although unmistakably dog-appropriate. Fixture below mirrors that
# exact shape: cites "pilot-dispatcher.sh"/"dispatcher" (infra) AND
# "kanban-contract"/"do painel" (frontend, checked first by bead_domain).
echo "Scenario 18q2 (ga-1mqdz): infra bead whose ALSO-present product keyword is checked FIRST by bead_domain → still dog-dispatched, not refused/held"
INFRA_SHADOWED='[{"id":"ga-ac2test","title":"Pilot dispatch-reliability rot: approved work silently not executing","priority":1,"issue_type":"bug","description":"A query de candidatos no pilot-dispatcher.sh exclui pilot:dispatching stale, entao o bead some dos candidatos para sempre. DISPLAY-TRUTH: a coluna Aprovadas do painel MOSTRA beads presos que o kanban-contract do batista ja contava como prontos, mascarando o problema real no dispatcher.","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-18T00:00:01Z","metadata":{}}]'
INFRA_SHADOWED_OBJ="$(echo "$INFRA_SHADOWED" | jq -c '.[0]')"
# Preconditions: reproduce the EXACT shadowing — bead_content_rig still mis-infers
# WA (kanban/painel), and bead_domain returns "frontend" (NOT infra) because its
# precedence checks frontend before infra, even though an infra keyword ALSO matches.
[ "$(_bcr "$INFRA_SHADOWED_OBJ")" = whatsapp_automation ] && ok "precondition: bead_content_rig mis-infers whatsapp_automation (kanban/painel mention)" || bad "precondition changed: bead_content_rig='$(_bcr "$INFRA_SHADOWED_OBJ")'"
[ "$(_dom "$INFRA_SHADOWED_OBJ")" = frontend ] && ok "precondition: bead_domain returns frontend (NOT infra) — kanban shadows the ALSO-present infra keyword, exemption (a) alone would miss this" || bad "precondition changed: bead_domain='$(_dom "$INFRA_SHADOWED_OBJ")' (expected frontend)"
LOG18Q2="$(run_capacity 10 "[]" 1 "$INFRA_SHADOWED")"
B18Q2="$(dispatched_builder "$LOG18Q2")"
if echo "$B18Q2" | grep -E '^gastown\.dog' >/dev/null; then
  ok "shadowed-infra bead DISPATCHED to the dog pool ($B18Q2) — condition (f) catches what (a) missed"
elif [ -z "$B18Q2" ] && echo "$LOG18Q2" | grep "REFUSING" >/dev/null; then
  bad "REGRESSION: shadowed-infra bead REFUSED to the dog pool + held (ga-1mqdz AC2 reproduced)"
else
  bad "shadowed-infra bead routed unexpectedly (got: '${B18Q2:-none}')"
fi
echo "$LOG18Q2" | grep "framework-dog-exempt: ga-ac2test" >/dev/null && ok "exemption logged for the shadowed-infra shape" || bad "framework-dog-exempt not logged for the shadowed-infra shape"
echo "$LOG18Q2" | grep "infra-keyword-shadowed" >/dev/null && ok "exemption reason correctly attributes condition (f), not (a)" || bad "exemption did not log the expected condition-(f) reason (infra-keyword-shadowed)"
echo "$LOG18Q2" | grep "REFUSING to dispatch whatsapp_automation domain build ga-ac2test" >/dev/null && bad "shadowed-infra shape still refused (ga-1mqdz AC2 not fixed)" || ok "shadowed-infra shape NOT refused (no pilot:held loop)"

echo "Scenario 18q2b (ga-1mqdz, guard OFF): PILOT_FRAMEWORK_DOG_EXEMPT=0 reproduces the REFUSE+hold bug"
LOG18Q2B="$(PILOT_FRAMEWORK_DOG_EXEMPT=0 run_capacity 10 "[]" 1 "$INFRA_SHADOWED")"
B18Q2B="$(dispatched_builder "$LOG18Q2B")"
if [ -z "$B18Q2B" ] && echo "$LOG18Q2B" | grep "REFUSING to dispatch whatsapp_automation domain build ga-ac2test" >/dev/null; then
  ok "with exemption OFF the shadowed-infra bead is REFUSED+held (proves condition (f) is exactly what flips the behaviour)"
else
  bad "toggle-off did not reproduce the refuse (knob not wired to condition (f)?) got builder='${B18Q2B:-none}'"
fi

echo "Scenario 18q2c: drift-guard — condition (f) is wired into framework-dog-exempt"
has "$DISPATCHER" 'infra-keyword-shadowed' "condition (f) (infra-keyword-shadowed) is wired"

# ── Scenario ga-pmkoar-a/d: framework-dog-exempt reason (g) — gt-prefix framework store ──
# Mayor ruling (ga-pmkoar): a bead from the framework's OWN beads store (id prefix "gt-")
# is framework work by construction, unlike a bare "ga-" (HQ) prefix which stays
# deliberately unresolved (Scenario 18k2/18ak's tie-break conflict). Real shape:
# gt-4zk4b/gt-ymqjj/gt-69j2v/gt-xu3c5/gt-ar8by, all Mayor- or dog-adhoc-authored (so
# owner-authoritative/ga-nlh79 never applies), whose text only NAMES whatsapp_automation
# as the incident's LOCATION (crew/peter, crew/batista worktrees inside that rig).
echo "Scenario ga-pmkoar-a: gt-prefixed bead naming whatsapp_automation as incident location → dog pool, NOT refused/held"
GT_PREFIX_BEAD='[{"id":"gt-fwtest","title":"Config de merge driver diverge entre .git e .repo.git no whatsapp_automation","priority":2,"issue_type":"bug","description":"O rig whatsapp_automation tem dois git dirs (.git e .repo.git) com configuracoes de merge driver diferentes entre eles - um dos dois nao tem o driver semantico configurado, entao o resultado do merge diverge conforme o caminho usado.","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"gastown.mayor","created_at":"2026-09-11T00:00:01Z","metadata":{}}]'
GT_PREFIX_OBJ="$(echo "$GT_PREFIX_BEAD" | jq -c '.[0]')"
[ "$(_bcr "$GT_PREFIX_OBJ")" = whatsapp_automation ] && ok "precondition: bead_content_rig mis-infers whatsapp_automation (bare 'whatsapp_automation' mention)" || bad "precondition changed: bead_content_rig='$(_bcr "$GT_PREFIX_OBJ")'"
[ "$(_dom "$GT_PREFIX_OBJ")" != infra ] && ok "precondition: bead_domain is NOT infra (conditions a/f alone would miss this — no dolt/dispatcher/framework/etc keyword)" || bad "precondition changed: bead_domain unexpectedly infra"
LOG_GTPFX="$(run_capacity 10 "[]" 1 "$GT_PREFIX_BEAD")"
B_GTPFX="$(dispatched_builder "$LOG_GTPFX")"
if echo "$B_GTPFX" | grep -E '^gastown\.dog' >/dev/null; then
  ok "gt-prefixed bead DISPATCHED to the dog pool ($B_GTPFX) — condition (g) catches what (a)-(f) missed"
elif [ -z "$B_GTPFX" ] && echo "$LOG_GTPFX" | grep "REFUSING" >/dev/null; then
  bad "REGRESSION (ga-pmkoar): gt-prefixed bead REFUSED to the dog pool + held (the 7th framework-dog-exempt stall shape)"
else
  bad "gt-prefixed bead routed unexpectedly (got: '${B_GTPFX:-none}')"
fi
echo "$LOG_GTPFX" | grep "framework-dog-exempt: gt-fwtest" >/dev/null && ok "exemption logged for the gt-prefix shape" || bad "framework-dog-exempt not logged for the gt-prefix shape"
echo "$LOG_GTPFX" | grep "gt-prefix-framework-store" >/dev/null && ok "exemption reason correctly attributes condition (g)" || bad "exemption did not log the expected condition-(g) reason (gt-prefix-framework-store)"
echo "$LOG_GTPFX" | grep "REFUSING to dispatch whatsapp_automation domain build gt-fwtest" >/dev/null && bad "gt-prefix shape still refused (ga-pmkoar not fixed)" || ok "gt-prefix shape NOT refused (no pilot:held loop)"

echo "Scenario ga-pmkoar-b (control): the SAME content on a ga- (HQ) id does NOT gt-prefix-exempt (Scenario 18k2/18ak's tie-break stays untouched)"
GA_CONTROL_BEAD='[{"id":"ga-fwctltest","title":"Config de merge driver diverge entre .git e .repo.git no whatsapp_automation","priority":2,"issue_type":"bug","description":"O rig whatsapp_automation tem dois git dirs (.git e .repo.git) com configuracoes de merge driver diferentes entre eles - um dos dois nao tem o driver semantico configurado, entao o resultado do merge diverge conforme o caminho usado.","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"gastown.mayor","created_at":"2026-09-11T00:00:01Z","metadata":{}}]'
LOG_GACTL="$(run_capacity 10 "[]" 1 "$GA_CONTROL_BEAD")"
if echo "$LOG_GACTL" | grep "gt-prefix-framework-store" >/dev/null; then
  bad "condition (g) wrongly fired on a ga- (non-gt) id — prefix exemption must stay scoped to gt- only"
elif echo "$LOG_GACTL" | grep "REFUSING to dispatch whatsapp_automation domain build ga-fwctltest" >/dev/null; then
  ok "condition (g) correctly silent on a ga- id — bead stays refused/held exactly as before this fix (unchanged tie-break)"
else
  bad "ga- control bead routed unexpectedly (got log: '$(dispatched_builder "$LOG_GACTL")')"
fi

echo "Scenario ga-pmkoar-c (guard control): PILOT_FRAMEWORK_DOG_EXEMPT=0 reproduces the REFUSE+hold bug for the gt-prefix shape too"
LOG_GTPFX0="$(PILOT_FRAMEWORK_DOG_EXEMPT=0 run_capacity 10 "[]" 1 "$GT_PREFIX_BEAD")"
B_GTPFX0="$(dispatched_builder "$LOG_GTPFX0")"
if [ -z "$B_GTPFX0" ] && echo "$LOG_GTPFX0" | grep "REFUSING to dispatch whatsapp_automation domain build gt-fwtest" >/dev/null; then
  ok "with exemption OFF the gt-prefix bead is REFUSED+held (proves condition (g) is exactly what flips the behaviour)"
else
  bad "toggle-off did not reproduce the refuse (knob not wired to condition (g)?) got builder='${B_GTPFX0:-none}'"
fi

echo "Scenario ga-pmkoar-d: drift-guard — condition (g) is wired into framework-dog-exempt"
has "$DISPATCHER" 'gt-prefix-framework-store' "condition (g) (gt-prefix-framework-store) is wired"

# ── Scenario ga-pmkoar-e/g: framework-dog-exempt reason (h) — ga-zzqza existence test
# now ALSO applies in the plain bead_content_rig branch, not just owner-authoritative ──
# Mayor ruling (ga-pmkoar, part 2): a bead citing a path/basename that resolves to a real
# file under HQ and under NO product rig is unambiguous framework work, regardless of
# which branch inferred the mis-routed product rig. Real shape: ga-3bdttu (created_by=
# gastown.mayor, so owner-authoritative never applies) names "daemon-refresh.sh" (bare
# filename, no directory) and "painel" (WA symptom mention) in the same bead.
echo "Scenario ga-pmkoar-e: Mayor-owned bead citing an HQ-only bare filename + WA symptom mention → dog pool"
HQFILE_CONTENT_BEAD='[{"id":"ga-hqfiletest","title":"daemon-refresh.sh atribui o halt a bead errada quando varias entregas caem na mesma janela","priority":2,"issue_type":"bug","description":"Quando o painel esta rodando ha muito tempo e varias entregas caem na mesma janela de commits, o veredito do daemon-refresh.sh fica pendurado na bead que fechou a janela, nao na que realmente mudou codigo de producao - o daemon nao liga cada arquivo mudado a bead que o produziu.","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"gastown.mayor","created_at":"2026-09-12T00:00:01Z","metadata":{}}]'
HQFILE_OBJ="$(echo "$HQFILE_CONTENT_BEAD" | jq -c '.[0]')"
[ "$(_bcr "$HQFILE_OBJ")" = whatsapp_automation ] && ok "precondition: bead_content_rig mis-infers whatsapp_automation (bare 'painel' mention)" || bad "precondition changed: bead_content_rig='$(_bcr "$HQFILE_OBJ")'"
[ "$(_dom "$HQFILE_OBJ")" != infra ] && ok "precondition: bead_domain is NOT infra (no dolt/dispatcher/framework/etc keyword — conditions a/f alone would miss this)" || bad "precondition changed: bead_domain unexpectedly infra"
_BCB_FN_PMK="$(awk '/^bead_cited_basenames\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_HAY_FN_PMK="$(awk '/^_bead_path_haystack\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_bcb_pmk() { ( eval "$_HAY_FN_PMK"; eval "$_BCB_FN_PMK"; bead_cited_basenames "$1" ); }
[ "$(_bcb_pmk "$HQFILE_OBJ")" = "daemon-refresh.sh" ] && ok "precondition: fixture cites bare filename daemon-refresh.sh" || bad "precondition changed: bead_cited_basenames='$(_bcb_pmk "$HQFILE_OBJ")'"
LOG_HQFILE="$(PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$HQFILE_CONTENT_BEAD")"
B_HQFILE="$(dispatched_builder "$LOG_HQFILE")"
if echo "$B_HQFILE" | grep -E '^gastown\.dog' >/dev/null; then
  ok "HQ-only-basename bead DISPATCHED to the dog pool ($B_HQFILE) — condition (h) catches the bead_content_rig-fallback shape the owner-branch ga-zzqza check could not see"
elif [ -z "$B_HQFILE" ] && echo "$LOG_HQFILE" | grep "REFUSING" >/dev/null; then
  bad "REGRESSION (ga-pmkoar): HQ-only-basename bead (bead_content_rig-fallback shape) REFUSED to the dog pool + held"
else
  bad "HQ-only-basename bead routed unexpectedly (got: '${B_HQFILE:-none}')"
fi
echo "$LOG_HQFILE" | grep "framework-dog-exempt: ga-hqfiletest" >/dev/null && ok "exemption logged for the bead_content_rig-fallback existence-test shape" || bad "framework-dog-exempt not logged for the bead_content_rig-fallback existence-test shape"
echo "$LOG_HQFILE" | grep "hq-only-basename-exists" >/dev/null && ok "exemption reason correctly attributes condition (h)" || bad "exemption did not log the expected condition-(h) reason (hq-only-basename-exists)"

echo "Scenario ga-pmkoar-f (guard control): PILOT_HQ_PATH_EXISTS_GUARD=0 disables condition (h) too (one knob, both branches)"
LOG_HQFILE0="$(PILOT_HQ_PATH_EXISTS_GUARD=0 PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$HQFILE_CONTENT_BEAD")"
if echo "$LOG_HQFILE0" | grep "hq-only-basename-exists" >/dev/null; then
  bad "condition (h) fired despite PILOT_HQ_PATH_EXISTS_GUARD=0 (kill-switch not honored)"
else
  ok "condition (h) silent when PILOT_HQ_PATH_EXISTS_GUARD=0 (single knob disables both the owner-branch and fallback-branch existence tests)"
fi

echo "Scenario ga-pmkoar-g: drift-guard — condition (h) is wired into framework-dog-exempt"
has "$DISPATCHER" 'hq-only-basename-exists' "condition (h) (hq-only-basename-exists) is wired"

# ── Scenario 18r–18w2 (ga-xzfl): PATH-authoritative rig inference ──────────────
# ROOT: rig inference used KEYWORDS (bead_content_rig/bead_domain) not code PATHS, so a
# bead ABOUT the router (cites packs/…/pilot-dispatcher.sh + scripts/auto-rehome-janitor.py,
# says "property_scrapers"/"scraper" in prose) was keyword-classified property_scrapers and
# mis-dispatched to batista-ps, which cannot build framework files → NEVERSTART. The bead's
# FILE PATHS are authoritative. FIX 1 bead_path_rig maps product paths → their rig (wins over
# owner/keyword); FIX 2 folds bead_path_rig==gascity + a framework/pack:town-deltas/dog-pool
# LABEL into the framework-dog-exempt (bead_domain matches 'scraper'⊂'property_scrapers' BEFORE
# 'infra', so the infra-only exemption always missed the self-case); FIX 3 refuses to route to
# a rig missing every file the bead names. All fail-open + knob-gated (PILOT_PATH_RIG_GUARD /
# PILOT_MISSING_FILE_GUARD, default-on).
echo "Scenario 18r (ga-xzfl): bead_path_rig UNIT — file PATHS drive the rig, not keywords"
_HAY_FN="$(awk '/^_bead_path_haystack\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_BPR_FN="$(awk '/^bead_path_rig\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_BCR_FN_R="$(awk '/^bead_content_rig\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_bpr() { ( eval "$_HAY_FN"; eval "$_BCR_FN_R"; eval "$_BPR_FN"; bead_path_rig "$1" ); }
R="$(_bpr '{"title":"x","description":"fix packs/town-deltas/assets/pilot-dispatcher.sh + scripts/auto-rehome-janitor.py; property_scrapers scraper inference wrong"}')"
[ "$R" = gascity ] && ok "packs/ (framework) → gascity even amid property/scraper prose (the ga-xzfl self-sabotage)" || bad "packs/ path not gascity: '$R'"
R="$(_bpr '{"title":"x","description":"branch crew/mila-wa/wa-9 broke"}')"
[ "$R" = whatsapp_automation ] && ok "crew/mila-wa/ → whatsapp_automation (crew suffix)" || bad "crew/*-wa/ misrouted: '$R'"
R="$(_bpr '{"title":"x","description":"crew/batista-ps/ps-1 needs rebase"}')"
[ "$R" = property_scrapers ] && ok "crew/batista-ps/ → property_scrapers (crew suffix)" || bad "crew/*-ps/ misrouted: '$R'"
R="$(_bpr '{"title":"x","description":"outreach/sender.py sends imovel ITBI proprietario deals"}')"
[ "$R" = whatsapp_automation ] && ok "outreach/ + property nouns → whatsapp_automation (path beats keyword)" || bad "outreach/ misrouted: '$R'"
R="$(_bpr '{"title":"x","description":"scrapers/rfb_death.py weekly job"}')"
[ "$R" = property_scrapers ] && ok "scrapers/ → property_scrapers (PS product path)" || bad "scrapers/ misrouted: '$R'"
R="$(_bpr '{"title":"ITBI bridge","description":"scripts/itbi_drive_bridge.py dispara itbi_combiner Hex whapi pipedrive"}')"
[ -z "$R" ] && ok "scripts/ + WA content → empty (defers to keyword; protects Scenario 18h)" || bad "scripts/ wrongly forced a rig: '$R'"
R="$(_bpr '{"title":"x","description":"tweak scripts/sweep_tool.py — no product keyword at all"}')"
[ -z "$R" ] && ok "FINDING 1: bare scripts/ (no keyword) → empty (rule 5 dropped; owner/content decides, never forced gascity)" || bad "FINDING 1 regression: bare scripts/ still forces rig '$R' (would override the *-wa/*-ps owner)"
R="$(_bpr '{"title":"x","description":"fix shared/whatsapp_sender.py retry logic"}')"
[ -z "$R" ] && ok "FINDING 3: shared/ → empty (it exists in WA AND PS — ambiguous; defers to owner/content)" || bad "FINDING 3 regression: shared/ still force-mapped to '$R'"
R="$(_bpr '{"title":"scraper RFB","description":"imovel ITBI cadastro — no file path cited"}')"
[ -z "$R" ] && ok "no path → empty (fail-open to existing keyword/owner inference)" || bad "pathless bead inferred a rig: '$R'"
R="$(_bpr '{"title":"x","description":"see the board at https://painel.urblink.com.br/kanban"}')"
[ -z "$R" ] && ok "URL is not a path → empty (hostname never mistaken for a repo path)" || bad "URL mistaken for path: '$R'"
has "$DISPATCHER" 'bead_path_rig()'           "bead_path_rig() is defined (drift-guard)"
has "$DISPATCHER" 'PILOT_PATH_RIG_GUARD'      "path-rig guard knob is wired"
has "$DISPATCHER" 'PILOT_MISSING_FILE_GUARD'  "missing-file guard knob is wired"

echo "Scenario 18s (ga-xzfl SELF-CASE): a bead ABOUT the router (cites packs/…+scripts/…) → dog, NOT batista-ps"
XZFL_SELF='[{"id":"ga-xzfltest","title":"Pilot/janitor mis-routes work to the WRONG rig — rig inference uses KEYWORDS not code PATHS","priority":1,"issue_type":"bug","description":"packs/town-deltas/assets/pilot-dispatcher.sh + scripts/auto-rehome-janitor.py: a bug ABOUT routing sabotages its own dispatch because bead_content_rig sees property_scrapers/scraper and mis-routes to batista-ps → NEVERSTART","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-11T00:00:01Z","metadata":{}}]'
XZFL_OBJ="$(echo "$XZFL_SELF" | jq -c '.[0]')"
[ "$(_bcr "$XZFL_OBJ")" = property_scrapers ] && ok "precondition: bead_content_rig STILL mis-infers property_scrapers (keyword 'scraper')" || bad "precondition changed: bead_content_rig='$(_bcr "$XZFL_OBJ")'"
[ "$(_dom "$XZFL_OBJ")" != infra ] && ok "bead_domain is NOT infra for the self-case ('scraper'⊂data wins before infra — why the infra-only exemption missed it)" || bad "bead_domain unexpectedly infra"
LOG18S="$(run_capacity 10 "[]" 1 "$XZFL_SELF")"
B18S="$(dispatched_builder "$LOG18S")"
if echo "$B18S" | grep -E '^gastown\.dog' >/dev/null; then
  ok "self-case DISPATCHED to the dog (framework work builds on the HQ checkout the dog has)"
elif [ "$B18S" = batista-ps ]; then
  bad "REGRESSION (ga-xzfl): the router-bug bead misrouted to batista-ps → NEVERSTART (the exact bug)"
else
  bad "self-case routed unexpectedly (got: '${B18S:-none}')"
fi
echo "$LOG18S" | grep "framework-dog-exempt: ga-xzfltest is gascity-framework work (bead_path_rig=gascity)" >/dev/null && ok "self-case exempted via bead_path_rig=gascity (the new path-authoritative condition)" || bad "self-case not exempted via bead_path_rig=gascity"

echo "Scenario 18t (ga-xzfl): a framework/pack:town-deltas/dog-pool LABEL exempts a product-keyword bead → dog"
LABEL_FW='[{"id":"ga-lbltest","title":"scraper cadastro ITBI de imoveis — property words but framework-labeled","priority":2,"issue_type":"bug","description":"property_scrapers scraper imovel ITBI, but this is dog-pool framework work","status":"open","labels":["lane:small","story:approved","framework"],"assignee":null,"created_at":"2026-07-11T00:00:02Z","metadata":{}}]'
LOG18T="$(run_capacity 10 "[]" 1 "$LABEL_FW")"
B18T="$(dispatched_builder "$LOG18T")"
if echo "$B18T" | grep -E '^gastown\.dog' >/dev/null; then
  ok "framework-labeled bead → dog despite property keywords"
elif [ "$B18T" = batista-ps ]; then
  bad "framework-labeled bead misrouted to batista-ps (label exemption not honored)"
else
  bad "framework-labeled bead routed unexpectedly (got: '${B18T:-none}')"
fi
echo "$LOG18T" | grep "framework-dog-exempt: ga-lbltest is gascity-framework work (framework-label)" >/dev/null && ok "label-exemption logged (reason=framework-label)" || bad "label exemption not logged"

echo "Scenario 18u (ga-xzfl Mode-A): WA bead citing outreach/ with property nouns → WA, NOT batista-ps"
MODE_A='[{"id":"ga-modea","title":"outreach flow includes proprietario imovel ITBI data in the deal","priority":3,"issue_type":"feature","description":"outreach/deal_builder.py enriches the deal with imovel/ITBI/proprietario nouns","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-11T00:00:03Z","metadata":{}}]'
LOG18U="$(run_capacity 10 "[]" 1 "$MODE_A")"
B18U="$(dispatched_builder "$LOG18U")"
if [ "$B18U" = batista-ps ]; then
  bad "REGRESSION (Mode-A): WA outreach/shared bead misrouted to batista-ps on property nouns"
elif echo "$B18U" | grep -E '^gastown\.dog' >/dev/null; then
  bad "Mode-A WA bead landed on the dog ($B18U) — should classify as whatsapp_automation"
elif echo "$LOG18U" | grep "path-authoritative rig=whatsapp_automation" >/dev/null; then
  ok "Mode-A: outreach//shared/ path → whatsapp_automation (path beats the property nouns), NOT batista-ps"
else
  bad "Mode-A routed unexpectedly (got: '${B18U:-none}')"
fi

echo "Scenario 18v (ga-xzfl Mode-B): framework bead (packs/) with product keywords → dog, NOT a product rig"
MODE_B='[{"id":"ga-modeb","title":"packs/town-deltas/assets/quality-gate-dispatcher.sh — fix a whatsapp/painel/pipedrive wording in a log line","priority":2,"issue_type":"bug","description":"the dispatcher log line mentions whatsapp/painel/pipedrive; edit packs/town-deltas/assets/quality-gate-dispatcher.sh","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-11T00:00:04Z","metadata":{}}]'
LOG18V="$(run_capacity 10 "[]" 1 "$MODE_B")"
B18V="$(dispatched_builder "$LOG18V")"
if echo "$B18V" | grep -E '^gastown\.dog' >/dev/null; then
  ok "Mode-B: framework-path bead → dog despite whatsapp/painel keywords (NOT WA-rehomed)"
else
  bad "Mode-B framework bead routed unexpectedly (got: '${B18V:-none}') — expected dog"
fi
echo "$LOG18V" | grep "framework-dog-exempt: ga-modeb is gascity-framework work (bead_path_rig=gascity)" >/dev/null && ok "Mode-B exempted via bead_path_rig=gascity" || bad "Mode-B not exempted via path"

echo "Scenario 18w (ga-xzfl): missing-file guard — file present in HQ, absent in routed rig → REFUSE, fall open to dog"
# GENUINE MISLOCATION (FINDING 2): the cited file exists in HQ (gascity) but NOT in the routed
# product rig. Seam "gascity" = only HQ has the file. Path-rig guard OFF so content infers WA.
MISSING_FIX='[{"id":"ga-missfile","title":"whatsapp painel kanban tweak that names packs/town-deltas/assets/gate-marker-rehome-janitor.sh","priority":2,"issue_type":"bug","description":"whatsapp painel kanban work — but the only file cited is packs/town-deltas/assets/gate-marker-rehome-janitor.sh, which lives in HQ, not in whatsapp_automation","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-11T00:00:05Z","metadata":{}}]'
LOG18W="$(PILOT_PATH_RIG_GUARD=0 PILOT_MISSING_FILE_GUARD=1 PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$MISSING_FIX")"
B18W="$(dispatched_builder "$LOG18W")"
echo "$LOG18W" | grep "missing-file guard: ga-missfile" >/dev/null && ok "missing-file guard FIRED: cited file present in HQ, absent in whatsapp_automation → cleared the inference" || bad "missing-file guard did NOT fire (expected refuse+reroute)"
if echo "$B18W" | grep -E '^gastown\.dog' >/dev/null; then
  ok "after the missing-file refuse the bead fell OPEN to the dog (which builds in HQ, where the file is)"
elif [ "$B18W" = batista-ps ]; then
  bad "missing-file bead misrouted to batista-ps"
else
  bad "missing-file bead routed unexpectedly (got: '${B18W:-none}')"
fi
echo "Scenario 18w2 (control): PILOT_MISSING_FILE_GUARD=0 → NO refuse (kill-switch works)"
LOG18W0="$(PILOT_PATH_RIG_GUARD=0 PILOT_MISSING_FILE_GUARD=0 PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$MISSING_FIX")"
echo "$LOG18W0" | grep "missing-file guard: ga-missfile" >/dev/null && bad "guard fired despite PILOT_MISSING_FILE_GUARD=0" || ok "guard silent when disabled (kill-switch honored)"

# ── Scenario 18x (ga-xzfl review FINDING 2): CREATE-FILE bead — cited file exists in NO rig ──
# "create scrapers/foo_novo.py": bead_path_rig maps scrapers/ → property_scrapers, but the file
# doesn't exist yet (absent EVERYWHERE, incl HQ). The guard must NOT dog it (HQ can't build it
# either) — PS is the correct rig to CREATE it in. Seam "0" = absent in every rig.
echo "Scenario 18x (FINDING 2): create-file bead (cited file in NO rig) → property_scrapers, NOT dog"
CREATE_FILE='[{"id":"ga-createf","title":"novo scraper: create scrapers/foo_novo.py for weekly RFB","priority":2,"issue_type":"feature","description":"create a brand-new file scrapers/foo_novo.py — it does not exist yet in any rig","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-11T00:00:06Z","metadata":{}}]'
LOG18X="$(PILOT_MISSING_FILE_GUARD=1 PILOT_TEST_RIG_HAS_FILE=0 run_capacity 10 "[]" 1 "$CREATE_FILE")"
B18X="$(dispatched_builder "$LOG18X")"
if [ "$B18X" = batista-ps ]; then
  ok "create-file bead → batista-ps (correct rig to create the new file), NOT dogged"
elif echo "$B18X" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (FINDING 2): create-file bead DOGGED → HQ lacks scrapers/ too → NEVERSTART"
else
  bad "create-file bead routed unexpectedly (got: '${B18X:-none}')"
fi
echo "$LOG18X" | grep "missing-file guard: ga-createf" >/dev/null && bad "FINDING 2: guard wrongly fired on a create-file bead (HQ also lacks the file)" || ok "missing-file guard stayed SILENT on the create-file bead (HQ also lacks it → not mislocated)"

# ── Scenario 18y (ga-xzfl review FINDING 1): owner-authoritative scripts/ must beat gascity ──
# A product-crew-OWNED bead citing a bare scripts/<file> with NO product keyword must route to
# the OWNER's rig (ga-nlh79), NOT be forced to gascity→dog by the old rule-5.
echo "Scenario 18y (FINDING 1): ps-worker-owned bare scripts/ bead (no keyword) → batista-ps, NOT dog"
OWNED_PS='[{"id":"ga-ownps","title":"adjust the nightly sweep timing","priority":2,"issue_type":"bug","description":"tweak scripts/nightly_sweep.py interval — no product keyword whatsoever","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"ps-worker-1","created_at":"2026-07-11T00:00:07Z","metadata":{}}]'
LOG18Y="$(run_capacity 10 "[]" 1 "$OWNED_PS")"
B18Y="$(dispatched_builder "$LOG18Y")"
if [ "$B18Y" = batista-ps ]; then
  ok "ps-worker-owned scripts/ bead → batista-ps (owner-authoritative preserved)"
elif echo "$B18Y" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (FINDING 1): owned scripts/ bead FORCED to gascity→dog → HQ scripts/ shares no basenames → NEVERSTART"
else
  bad "owned scripts/ bead routed unexpectedly (got: '${B18Y:-none}')"
fi
echo "Scenario 18y2 (FINDING 1): *-wa-owned bare scripts/ bead (no keyword) → WA/held, NOT dog"
OWNED_WA='[{"id":"ga-ownwa","title":"adjust the nightly sweep timing","priority":2,"issue_type":"bug","description":"tweak scripts/nightly_sweep.py interval — no product keyword whatsoever","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"mila-wa","created_at":"2026-07-11T00:00:08Z","metadata":{}}]'
LOG18Y2="$(run_capacity 10 "[]" 1 "$OWNED_WA")"
B18Y2="$(dispatched_builder "$LOG18Y2")"
if echo "$B18Y2" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (FINDING 1): *-wa-owned scripts/ bead FORCED to gascity→dog → NEVERSTART"
elif [ "$B18Y2" = batista-ps ]; then
  bad "*-wa-owned scripts/ bead misrouted to batista-ps"
else
  ok "*-wa-owned scripts/ bead → whatsapp_automation (deferred/held), NOT dog (owner preserved)"
fi

# ── Scenario 18z (ga-xzfl review FINDING 3): shared/ collision — PS-content bead → PS, not WA ──
echo "Scenario 18z (FINDING 3): PS-content bead citing shared/<file> → batista-ps, NOT WA-held"
SHARED_PS='[{"id":"ga-shrps","title":"consolidar cadastro ITBI de imoveis e lotes","priority":2,"issue_type":"bug","description":"shared/rfb_scraper.py consolida o cadastro ITBI/imovel/lote no MotherDuck (scraper de propriedade)","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-11T00:00:09Z","metadata":{}}]'
LOG18Z="$(run_capacity 10 "[]" 1 "$SHARED_PS")"
B18Z="$(dispatched_builder "$LOG18Z")"
if [ "$B18Z" = batista-ps ]; then
  ok "shared/ + PS content → batista-ps (shared/ no longer force-maps to WA)"
elif echo "$LOG18Z" | grep "path-authoritative rig=whatsapp_automation" >/dev/null; then
  bad "REGRESSION (FINDING 3): shared/ force-mapped to WA → PS scraper held on the wrong rig"
else
  bad "shared/ PS-content bead routed unexpectedly (got: '${B18Z:-none}')"
fi

# ── Scenario 18aa (ga-xzfl review FINDING 4): probe-failure must FAIL-OPEN, never refuse ──────
echo "Scenario 18aa (FINDING 4): _rig_has_any_path — git-probe timeout (exit 124) → fail-open (present), NOT absent"
_RHAP_FN="$(awk '/^_rig_has_any_path\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_RRP_FN="$(awk '/^rig_root_path\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
FAKEGIT_SB="$WORK/fakegit-sb"; FAKEGIT="$FAKEGIT_SB/bin"; mkdir -p "$FAKEGIT"
printf '#!/usr/bin/env bash\nexit 124\n' > "$FAKEGIT/git"; chmod +x "$FAKEGIT/git"
sandbox_path_init "$FAKEGIT_SB" jq timeout || exit 2   # jq: rig_root_path; timeout: the ls-files bound; git is the fake above
RIGROOT="$WORK/rigroot-ps"; mkdir -p "$RIGROOT"   # a REAL dir that does NOT contain the cited file
_probe() { ( PATH="$SANDBOX_PATH"; unset PILOT_TEST_RIG_HAS_FILE; PILOT_RIG_PATHS_JSON='{"rigs":[{"name":"property_scrapers","path":"'"$RIGROOT"'"}]}'; eval "$_RRP_FN"; eval "$_RHAP_FN"; _rig_has_any_path property_scrapers "scripts/foo.py" && echo present || echo absent ); }
if [ "$(_probe)" = present ]; then
  ok "git-probe timeout (124) → fail-open (present) — probe failure NEVER conflated with file-absent"
else
  bad "REGRESSION (FINDING 4): git-probe timeout treated as file-absent → would REFUSE (destructive)"
fi

# ── Scenario 18ab (ga-7ti1t, Mayor re-scope 2026-07-29 16:06): owner-inferred
# crew fallback for a domain build with no rig-wide persistent-crew default (e.g.
# whatsapp_automation, which deliberately has none — rig_domain_default_builder
# returns "" per Scenario NEW-C above). ROOT: such a build was refused to the dog
# pool and stamped pilot:held(1h) forever with no successor (ga-h7qje, ga-50m2 —
# both hand-routed during the investigation since nothing did it automatically).
# FIX: infer the crew from the bead's creator (created_by carries the session-
# origin form <crew-alias>-<session-suffix>) and route there, falling through to
# the UNCHANGED _pilot_hold_or_escalate (ga-2n7xw) safety net on no confident match.
echo "Scenario 18ab-unit (ga-7ti1t): _pilot_infer_crew_from_owner — suffix-stripping, roster-matching, exclusions"
_INFER_FNS="$(awk '/^_PILOT_SUSPENDED_CREWS=""/{p=1} p{print} /^_pilot_infer_crew_from_owner\(\)/{c=1} c&&/^}$/{exit}' "$DISPATCHER")"
INFER_RESULT="$(
  eval "$_INFER_FNS"
  export PILOT_CREW_ALIASES_OVERRIDE="oracle-wa mila-wa batista-ps"
  export PILOT_SUSPENDED_CREWS_OVERRIDE="batista-ps"
  printf 'a=%s ' "$(_pilot_infer_crew_from_owner "oracle-wa-ganav3")"
  printf 'b=%s ' "$(_pilot_infer_crew_from_owner "mila-wa-gawisphchfmo")"
  printf 'c=%s ' "$(_pilot_infer_crew_from_owner "gastown__mayor")"
  printf 'd=%s ' "$(_pilot_infer_crew_from_owner "")"
  printf 'e=%s ' "$(_pilot_infer_crew_from_owner "batista-ps-gasomesuffix")"
  printf 'f=%s'  "$(_pilot_infer_crew_from_owner "gastown.dog-3")"
)"
EXPECT_INFER="a=oracle-wa b=mila-wa c= d= e= f="
if [ "$INFER_RESULT" = "$EXPECT_INFER" ]; then
  ok "ga-7ti1t: crew inference — real hand-routed examples match (oracle-wa-ganav3→oracle-wa, mila-wa-gawisphchfmo→mila-wa); no-match/empty/suspended/pool-identity all → '' (safety net, never a guess)"
else
  bad "ga-7ti1t: crew inference logic wrong (got: '$INFER_RESULT', expected: '$EXPECT_INFER')"
fi

echo "Scenario 18ac (ga-7ti1t): WA domain build with no rig-default crew, owner=oracle-wa-ganav3 → dispatched to oracle-wa, NOT held/dogged"
WA_OWNER_INFER='[{"id":"ga-h7test","title":"Revisar rotina de acompanhamento pos-onboarding","priority":2,"issue_type":"bug","description":"fixture body — context for veto test, deliberately no WA/PS keywords","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"oracle-wa-ganav3","created_at":"2026-07-29T00:00:01Z","metadata":{}}]'
LOG18AC="$(run_capacity 10 "[]" 1 "$WA_OWNER_INFER")"
B18AC="$(dispatched_builder "$LOG18AC")"
if [ "$B18AC" = "oracle-wa" ]; then
  ok "ga-7ti1t: WA domain build with no rig-default crew routed to inferred owner oracle-wa (not held)"
elif echo "$B18AC" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (ga-7ti1t): domain build with an inferrable owner still landed on the dog pool"
elif [ -z "$B18AC" ]; then
  bad "REGRESSION (ga-7ti1t): domain build with an inferrable owner (oracle-wa-ganav3) still held/deferred — inference did not fire"
else
  bad "ga-7ti1t: domain build routed unexpectedly (got: '${B18AC:-none}')"
fi
echo "$LOG18AC" | grep "ga-7ti1t: ga-h7test has no rig-default crew for whatsapp_automation — inferred owner oracle-wa from creator" >/dev/null \
  && ok "ga-7ti1t: inference logged with the correct reason" \
  || bad "ga-7ti1t: inference log line missing or malformed"

echo "Scenario 18ad (ga-7ti1t): inferred owner BUSY this sweep → DEFERRED, not double-dispatched"
NOW_ISO18AD="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
INFLIGHT18AD="[{\"id\":\"if-oracle\",\"labels\":[\"story:in-flight\",\"lane:small\"],\"updated_at\":\"$NOW_ISO18AD\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-oracle\"}}]"
SESSIONS18AD='{"sessions":[{"session_name":"oracle-wa","closed":false}]}'
SLINGMAP18AD='{"tt-sling-oracle":"oracle-wa"}'
LOG18AD="$(run_capacity 10 "$INFLIGHT18AD" 1 "$WA_OWNER_INFER" "$SESSIONS18AD" "$SLINGMAP18AD")"
B18AD="$(dispatched_builder "$LOG18AD")"
if [ "$B18AD" = "oracle-wa" ]; then
  bad "ga-7ti1t: inferred owner oracle-wa double-dispatched despite being busy this sweep (mutex bypass)"
elif echo "$B18AD" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (ga-7ti1t): domain build fell back to a dog while the inferred owner was busy"
else
  ok "ga-7ti1t: domain build with a BUSY inferred owner correctly DEFERRED (no double-dispatch — reuses the existing busy-check)"
fi

echo "Scenario 18ae (ga-7ti1t regression): WA domain build with NO crew-shaped owner → still DEFERRED (ga-2n7xw hold/escalate unchanged)"
LOG18AE="$(run_capacity 10 "[]" 1 "$WA_PIPEDRIVE")"
B18AE="$(dispatched_builder "$LOG18AE")"
if echo "$B18AE" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION: WA domain build with no owner-match landed on the dog pool"
elif [ "$B18AE" = "batista-ps" ]; then
  bad "REGRESSION: WA domain build with no owner-match misrouted to batista-ps"
elif [ -z "$B18AE" ]; then
  ok "ga-7ti1t: WA domain build with no crew-shaped owner still DEFERRED (inference is a shortcut only — ga-2n7xw hold/escalate untouched)"
else
  bad "WA domain build with no owner-match routed unexpectedly (got: '${B18AE:-none}')"
fi

echo "Scenario 18af: drift-guard — owner-inferred crew fallback is wired into the live dispatcher"
has "$DISPATCHER" '_pilot_infer_crew_from_owner\(\)'         "ga-7ti1t: owner-inference helper is defined"
has "$DISPATCHER" '_pilot_crew_aliases\(\)'                  "ga-7ti1t: crew-alias roster helper is defined"
has "$DISPATCHER" 'PILOT_OWNER_INFER_GUARD'                  "ga-7ti1t: owner-inference knob is wired"
has "$DISPATCHER" '_DOM_DEFAULT=\$\(_pilot_infer_crew_from_owner' "ga-7ti1t: owner-inference wired into the ga-lfvs6 guard (fills _DOM_DEFAULT, reusing the existing busy-check/hold fallback)"

# ── Scenario 18ag–18ak (ga-hn3kh): ga-zzqza defeated by the <rig>/.gc/ runtime mirror ──
# ROOT: every rig gets a runtime MIRROR of the HQ scripts/skills/agents tree at
# <rig>/.gc/ (verified: whatsapp_automation/.gc/scripts/root-class-count.sh is a
# byte-identical, UNTRACKED copy of the HQ canonical scripts/root-class-count.sh). The
# ga-zzqza HQ-only-path check's disk-fallback treated that mirror as "whatsapp_automation
# genuinely has this file", permanently defeating the override for any bead whose cited
# path collided with a mirrored relative form. SEPARATELY: bead_cited_paths requires a
# slash, so ga-shqn (which names "root-class-count.sh" by bare filename, never
# "scripts/root-class-count.sh") extracted NO candidate at all — the guard silently never
# ran. Two fixes: (1) _rig_has_any_path's disk-fallback now excludes .gc/-rooted
# candidates; (2) a new bead_cited_basenames/_rig_has_any_basename pair checks bare-
# filename citations via a git-tracked-only basename search (no disk-fallback, so it is
# immune to the mirror by construction — untracked files never appear in `git ls-files`).
echo "Scenario 18ag (ga-hn3kh): _rig_has_any_path UNIT — .gc/ mirror copy is NOT genuine rig content"
_RHAP_FN_HN3="$(awk '/^_rig_has_any_path\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_RRP_FN_HN3="$(awk '/^rig_root_path\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
MIRRORROOT="$WORK/hn3kh-mirrorroot"
rm -rf "$MIRRORROOT"; mkdir -p "$MIRRORROOT/scripts" "$MIRRORROOT/.gc/scripts"
git init -q "$MIRRORROOT"
git -C "$MIRRORROOT" config user.email "selftest@example.com"
git -C "$MIRRORROOT" config user.name "selftest"
printf '#!/bin/sh\necho real\n' > "$MIRRORROOT/scripts/foo.sh"
git -C "$MIRRORROOT" add scripts/foo.sh
git -C "$MIRRORROOT" commit -q -m "tracked script"
# the .gc/ mirror copy is intentionally left UNTRACKED (never git-added) — exactly how
# the real runtime mirror is installed (a deploy-time copy, not a commit).
printf '#!/bin/sh\necho real\n' > "$MIRRORROOT/.gc/scripts/foo.sh"
# a THIRD file, untracked but genuinely NOT under .gc/ — proves the disk-fallback still
# rescues a legitimate just-created/uncommitted file (the exclusion must stay narrow).
printf 'uncommitted' > "$MIRRORROOT/scripts/new_uncommitted.sh"
_probe_hn3_path() { ( unset PILOT_TEST_RIG_HAS_FILE; PILOT_RIG_PATHS_JSON='{"rigs":[{"name":"whatsapp_automation","path":"'"$MIRRORROOT"'"}]}'; eval "$_RRP_FN_HN3"; eval "$_RHAP_FN_HN3"; _rig_has_any_path whatsapp_automation "$1" && echo present || echo absent ); }
[ "$(_probe_hn3_path '.gc/scripts/foo.sh')" = absent ] \
  && ok "ga-hn3kh: untracked .gc/-mirrored copy is NOT counted as rig-owned content" \
  || bad "REGRESSION (ga-hn3kh): .gc/ mirror still counted as present — the ga-zzqza defeat is back"
[ "$(_probe_hn3_path 'scripts/foo.sh')" = present ] \
  && ok "ga-hn3kh preservation: a genuinely tracked non-.gc/ path is still found present" \
  || bad "REGRESSION: tracked scripts/foo.sh no longer found present"
[ "$(_probe_hn3_path 'scripts/new_uncommitted.sh')" = present ] \
  && ok "ga-hn3kh preservation: an untracked file OUTSIDE .gc/ is still rescued via disk-fallback (exclusion stayed narrow)" \
  || bad "REGRESSION: disk-fallback broken for a legitimate untracked non-.gc/ file (exclusion too broad)"

echo "Scenario 18ah (ga-hn3kh): _rig_has_any_basename UNIT — bare filename via tracked-basename search, mirror excluded"
_RHAB_FN_HN3="$(awk '/^_rig_has_any_basename\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
printf 'mirror-only' > "$MIRRORROOT/.gc/scripts/mirror_only.sh"   # exists ONLY via the untracked mirror
_probe_hn3_base() { ( unset PILOT_TEST_RIG_HAS_FILE; PILOT_RIG_PATHS_JSON='{"rigs":[{"name":"whatsapp_automation","path":"'"$MIRRORROOT"'"}]}'; eval "$_RRP_FN_HN3"; eval "$_RHAB_FN_HN3"; _rig_has_any_basename whatsapp_automation "$1" && echo present || echo absent ); }
[ "$(_probe_hn3_base 'foo.sh')" = present ] \
  && ok "ga-hn3kh: bare 'foo.sh' matches the tracked scripts/foo.sh via basename search" \
  || bad "REGRESSION: basename search failed to find a genuinely tracked file"
[ "$(_probe_hn3_base 'root-class-count.sh')" = absent ] \
  && ok "ga-hn3kh: a bare filename tracked nowhere in the rig → correctly absent" \
  || bad "REGRESSION: basename search false-positived on a name not tracked anywhere"
[ "$(_probe_hn3_base 'mirror_only.sh')" = absent ] \
  && ok "ga-hn3kh: untracked .gc/-mirror-only file NOT found via basename search (git-tracked-only, no disk walk)" \
  || bad "REGRESSION: basename search picked up an untracked .gc/ mirror file"

# ── Scenario 18ai (ga-hn3kh, gate attempt-1 blocking issue): bead_cited_basenames must
# span INTERIOR dots, not stop at the first one. The first cut of this extractor used
# '[A-Za-z0-9_-]+\.[A-Za-z0-9]+', whose second class cannot span a dot:
# "pilot-dispatcher.selftest.sh" matched only as far as "pilot-dispatcher.selftest",
# which then failed the extension whitelist ("selftest" is not py|sh|…) and was silently
# dropped — reproducing this very function's motivating bug (extracted NO candidate →
# guard silently no-ops) for every *.selftest.sh / *.spec.ts / *.test.js name, a
# convention used pervasively in this repo (including this dispatcher's own
# pilot-dispatcher.selftest.sh). Self-contained (extracts its own copies of the
# functions) so it does not depend on scenario ordering below.
echo "Scenario 18ai (ga-hn3kh): bead_cited_basenames UNIT — multi-dot filenames extracted WHOLE"
_HAY_FN_HN3U="$(awk '/^_bead_path_haystack\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_BCB_FN_HN3U="$(awk '/^bead_cited_basenames\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_bcb_hn3_probe() { ( eval "$_HAY_FN_HN3U"; eval "$_BCB_FN_HN3U"; bead_cited_basenames "$1" ); }
MULTIDOT_BEAD='[{"id":"ga-multidot","title":"gate feedback: see pilot-dispatcher.selftest.sh for the failing case","priority":2,"issue_type":"bug","description":"reproduces exactly against pilot-dispatcher.selftest.sh itself","status":"open","labels":[],"assignee":null,"created_by":"selftest","created_at":"2026-07-24T00:00:00Z","metadata":{}}]'
MULTIDOT_OUT="$(_bcb_hn3_probe "$(echo "$MULTIDOT_BEAD" | jq -c '.[0]')")"
[ "$MULTIDOT_OUT" = "pilot-dispatcher.selftest.sh" ] \
  && ok "ga-hn3kh: pilot-dispatcher.selftest.sh (double extension) extracted WHOLE, not truncated to 'pilot-dispatcher.selftest'" \
  || bad "REGRESSION (gate attempt-1 blocking issue): multi-dot filename mis-extracted — got '${MULTIDOT_OUT:-empty}'"
NOISE_BEAD='[{"id":"ga-multidotnoise","title":"version 0.5.0, see v22.17.0, e.g. this","priority":2,"issue_type":"task","description":"painel.urblink.com.br is our domain; config.yaml.example is just an example, not a real file","status":"open","labels":[],"assignee":null,"created_by":"selftest","created_at":"2026-07-24T00:00:00Z","metadata":{}}]'
NOISE_OUT="$(_bcb_hn3_probe "$(echo "$NOISE_BEAD" | jq -c '.[0]')")"
[ -z "$NOISE_OUT" ] \
  && ok "ga-hn3kh: version numbers / domains / example configs still correctly filtered (multi-dot span didn't widen false positives)" \
  || bad "REGRESSION: multi-dot extraction now false-positives on non-file text — got '$NOISE_OUT'"

# ── Scenario 18aj (ga-hn3kh, THE NAMED TEST): ga-shqn's exact shape — bare filename,
# no slash, created_by=*-wa, zero product keyword — must route to gascity/dog, not WA.
# Uses the PILOT_TEST_RIG_HAS_FILE seam (drives the full dispatch loop deterministically
# via run_capacity's env -i boundary, which does not propagate PILOT_RIG_PATHS_JSON) to
# prove the WIRING: the ga-zzqza block must consult bead_cited_basenames/
# _rig_has_any_basename, not just bead_cited_paths — this fixture cites NO slash-joined
# path at all, so before this fix _EXIST_CITED_PATHS was always empty and the guard never
# ran regardless of PILOT_TEST_RIG_HAS_FILE.
echo "Scenario 18aj (ga-hn3kh): bare-filename-only citation (root-class-count.sh, no directory) still fires the HQ-only override"
BARE_FILE_BEAD='[{"id":"ga-baretest","title":"root-class-count.sh store list is hardcoded and skips a missing store silently","priority":2,"issue_type":"bug","description":"the guard already catches a failed query but a missing store dir is skipped with a silent continue before the guard runs — fix root-class-count.sh to warn instead of skipping quietly","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"mila-wa-gawisphchfmo","created_at":"2026-07-17T00:00:00Z","metadata":{}}]'
_BCP_FN_HN3="$(awk '/^bead_cited_paths\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_BCB_FN_HN3="$(awk '/^bead_cited_basenames\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_HAY_FN_HN3="$(awk '/^_bead_path_haystack\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
BARE_FILE_OBJ="$(echo "$BARE_FILE_BEAD" | jq -c '.[0]')"
_bcp_hn3() { ( eval "$_HAY_FN_HN3"; eval "$_BCP_FN_HN3"; bead_cited_paths "$1" ); }
_bcb_hn3() { ( eval "$_HAY_FN_HN3"; eval "$_BCB_FN_HN3"; bead_cited_basenames "$1" ); }
[ -z "$(_bcp_hn3 "$BARE_FILE_OBJ")" ] \
  && ok "precondition: fixture cites NO slash-joined path (isolates the basename pathway)" \
  || bad "precondition changed: fixture unexpectedly has a slash path: '$(_bcp_hn3 "$BARE_FILE_OBJ")'"
[ "$(_bcb_hn3 "$BARE_FILE_OBJ")" = "root-class-count.sh" ] \
  && ok "precondition: fixture cites bare filename root-class-count.sh" \
  || bad "precondition changed: bead_cited_basenames='$(_bcb_hn3 "$BARE_FILE_OBJ")'"
LOG18AJ="$(PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$BARE_FILE_BEAD")"
B18AJ="$(dispatched_builder "$LOG18AJ")"
if echo "$B18AJ" | grep -E '^gastown\.dog' >/dev/null; then
  ok "ga-hn3kh: bare-filename-only citation triggers the ga-zzqza HQ-only override → dog dispatch (ga-shqn shape FIXED)"
elif [ "$B18AJ" = whatsapp_automation ] || { [ -z "$B18AJ" ] && echo "$LOG18AJ" | grep "REFUSING" >/dev/null; }; then
  bad "REGRESSION (ga-hn3kh): bare-filename citation still refused/held on whatsapp_automation — the ga-shqn misroute is back"
else
  bad "ga-hn3kh bare-filename scenario routed unexpectedly (got: '${B18AJ:-none}')"
fi
echo "$LOG18AJ" | grep "ga-zzqza: ga-baretest cites" >/dev/null && ok "ga-zzqza override fired+logged for the bare-filename citation" || bad "ga-zzqza override did not fire/log for the bare-filename citation"

echo "Scenario 18aj2 (control): PILOT_HQ_PATH_EXISTS_GUARD=0 → bare-filename signal ignored too, owner wins"
LOG18AJ0="$(PILOT_TEST_RIG_HAS_FILE=gascity PILOT_HQ_PATH_EXISTS_GUARD=0 run_capacity 10 "[]" 1 "$BARE_FILE_BEAD")"
B18AJ0="$(dispatched_builder "$LOG18AJ0")"
if echo "$LOG18AJ0" | grep "ga-nlh79.*owner-authoritative" >/dev/null || [ -z "$B18AJ0" ]; then
  ok "kill-switch: PILOT_HQ_PATH_EXISTS_GUARD=0 disables the bare-filename override too (owner-authoritative path taken)"
else
  bad "kill-switch did not disable the bare-filename override (got builder='${B18AJ0:-none}')"
fi

# ── Scenario 18ak (ga-hn3kh, KNOWN LIMITATION — needs an explicit Mayor policy call,
# NOT resolved here): a content-free ga-* WA-owner bead (the ga-9oyvj shape: zero cited
# paths, zero cited basenames, zero bead_content_rig keyword match) is structurally
# INDISTINGUISHABLE from Scenario 18k2's mila-wa-owned "code-mode MCP servers" bead,
# which MUST keep routing to WA (ga-nlh79) — a blanket "ga-* prefix beats owner" rule
# (the story's AC2 as literally worded) would fix ga-9oyvj's shape only by breaking
# 18k2's. This existence-based fix intentionally does not touch that tradeoff; this
# scenario documents and locks the current (unchanged) behavior so a future change to
# it is a deliberate, visible decision, not silent drift.
echo "Scenario 18ak (KNOWN LIMITATION): content-free ga-*/WA-owner POV bead (ga-9oyvj shape) still owner-routes to WA, unchanged"
POV_NOFILE='[{"id":"ga-povtest","title":"POV+spike: integrar modelos chineses baratos ao Gas City","priority":1,"issue_type":"feature","description":"modelos chineses sao mais baratos e hoje nao tem integracao com o Gas City; comparar custo e performance","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"mila-wa-gawisphchfmo","created_at":"2026-07-17T00:00:00Z","metadata":{}}]'
LOG18AK="$(run_capacity 10 "[]" 1 "$POV_NOFILE")"
B18AK="$(dispatched_builder "$LOG18AK")"
if echo "$B18AK" | grep -E '^gastown\.dog' >/dev/null; then
  bad "behavior changed: content-free ga-* POV bead now dogged — if intentional this needs its own story/AC, not a side effect of ga-hn3kh"
elif echo "$LOG18AK" | grep "ga-nlh79.*owner-authoritative" >/dev/null || [ -z "$B18AK" ]; then
  ok "confirmed unchanged: content-free ga-*/WA-owner bead still owner-routes to WA — same as Scenario 18k2, intentionally NOT fixed by ga-hn3kh"
else
  bad "content-free POV bead routed unexpectedly (got: '${B18AK:-none}')"
fi

echo "Scenario 18al: drift-guard — the ga-hn3kh basename functions are wired into the live dispatcher"
has "$DISPATCHER" 'bead_cited_basenames\(\)'    "bead_cited_basenames() is defined (drift-guard)"
has "$DISPATCHER" '_rig_has_any_basename\(\)'   "_rig_has_any_basename() is defined (drift-guard)"
has "$DISPATCHER" 'ga-hn3kh'                    "ga-hn3kh guard comment is wired"

# ── Scenario 18am (ga-gbzxos): suspended _DOM_DEFAULT must hold, never dispatch ──
# ROOT: ITEM 6 (explicit-assignee path) already excludes a SUSPENDED crew, but
# branch (2) of the ga-lfvs6 block — the rig-wide DEFAULT builder resolved via
# rig_domain_default_builder — was only ever checked against BUSY/USED, never
# against _crew_is_suspended. lx-dnw (a lexbh-store bug with no explicit
# story.rig) contains "terreno" in its description, so bead_content_rig
# misclassifies it as property_scrapers (a pre-existing, separate keyword-
# inference imprecision — see prior-art on ga-gbzxos for that broader
# discussion); with batista-ps SUSPENDED, the bead looped assigned-but-unbuilt
# for 8 days (490 dispatch/reclaim cycles) because nothing ever excluded the
# suspended default. Fixture mirrors the real lx-dnw shape exactly: lx- prefix
# (so STORY_RIG infers "lexbh" from the prefix, but STORY_RIG_EXPLICIT stays 0
# since no metadata["story.rig"] is set — the precise precondition that lets
# content-keyword inference override the bead's own native rig).
# ga-wrjvat: the ps-worker fallback is only reached once the store guards (ga-653ilw / ga-vp2zr0) can
# say WHERE the pool reads. They ask `gc rig list`; the base shim answers "no rigs", which is UNKNOWN →
# "cannot tell" → the dispatcher (rightly) dispatches nothing, so 18am-1/2 saw no builder at all. The
# fixture was behind the guard, not the guard behind the fixture: give the shim the rig the real town has —
# property_scrapers (the rig ps-worker builds for), registered at the fixture city, the store these beads
# live in. The guard then answers "serves" by an actual comparison. Its refusal side (a store the pool
# cannot read) stays proven by POOL-STORE-A; nothing here loosens it.
RIGS18AM='{"rigs":[{"name":"property_scrapers","path":"'"$FIXCITY"'","hq":false}]}'
echo "Scenario 18am-1 (ga-gbzxos AC1, updated by ga-wnojmm): lx- bead with 'terreno', batista-ps suspended → ps-worker pool, not batista-ps, not held forever"
LX_TERRENO='[{"id":"lx-dnwtest","title":"Recorte de data errado no chat sobre quota de terreno por UH","priority":2,"issue_type":"bug","description":"fixture body — quota de terreno por UH conforme lei de uso do solo","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-09-06T12:47:00Z","metadata":{}}]'
LOG18AM1="$(FAKE_RIG_LIST_JSON="$RIGS18AM" PILOT_SUSPENDED_CREWS_OVERRIDE="batista-ps" run_capacity 10 "[]" 1 "$LX_TERRENO")"
B18AM1="$(dispatched_builder "$LOG18AM1")"
if [ "$B18AM1" = "batista-ps" ]; then
  bad "REGRESSION (ga-gbzxos): lx- bead dispatched to SUSPENDED batista-ps — the lx-dnw infinite-loop bug"
elif echo "$B18AM1" | grep -E '^gastown\.dog' >/dev/null; then
  bad "lx- bead fell to the dog pool instead of the ps-worker pool (a dog cannot build a lexbh domain task either)"
elif [ "$B18AM1" = "ps-worker" ]; then
  ok "ga-wnojmm: lx- bead with suspended domain-default crew now falls back to the ps-worker pool instead of holding forever (all named crews suspended, 2026-09-19)"
else
  bad "lx- bead routed unexpectedly while owning crew suspended (got: '${B18AM1:-none}')"
fi
if echo "$LOG18AM1" | grep -i "SUSPENDED" >/dev/null; then
  ok "pool-fallback routing was attributed to the crew being suspended (log names the real cause, not a generic unmapped-rig fallback)"
else
  bad "routing log does not mention SUSPENDED — can't distinguish this from an unrelated fallback"
fi

echo "Scenario 18am-2 (ga-gbzxos AC2): genuine property_scrapers domain build, batista-ps suspended → HELD, not batista-ps"
# AC2 in the bead reads "bead ps- com 'terreno'" but a LITERALLY ps-prefixed bead
# never reaches this code at all: rig_to_builders(property_scrapers)="ps-worker",
# so a ps- bead's BUILDER_TARGET is ps-worker from the EARLY pool assignment,
# never gastown.dog — the `case "$BUILDER_TARGET" in gastown.dog|gastown.dog-*)`
# guard this fix lives in never fires for it (confirmed empirically: a ps-dnwtest
# fixture dispatched straight to ps-worker, an ephemeral pool identity that is
# never "suspended" — that would have been a permanently-red, meaningless test).
# The scenario AC2 actually intends — a genuine property_scrapers DOMAIN build
# with no idle persistent-crew owner — is exactly Scenario 18a's PS_DOMAIN_SMALL
# fixture (ga- HQ bead, correctly content-classified as property_scrapers, and
# already proven above to route to batista-ps when it is NOT suspended). Reusing
# it here isolates suspension as the ONLY variable between "routes to batista-ps"
# (18a) and "must NOT route to batista-ps" (here).
LOG18AM2="$(FAKE_RIG_LIST_JSON="$RIGS18AM" PILOT_SUSPENDED_CREWS_OVERRIDE="batista-ps" run_capacity 10 "[]" 1 "$PS_DOMAIN_SMALL")"
B18AM2="$(dispatched_builder "$LOG18AM2")"
if [ "$B18AM2" = "batista-ps" ]; then
  bad "REGRESSION (ga-gbzxos): genuine property_scrapers domain build dispatched to SUSPENDED batista-ps"
elif [ "$B18AM2" = "ps-worker" ]; then
  ok "ga-wnojmm: property_scrapers domain build with suspended domain-default crew now falls back to the ps-worker pool (matches the story's AC1: 'PS sem dono -> rota ps-worker, nao adia')"
else
  bad "property_scrapers domain build routed unexpectedly while owning crew suspended (got: '${B18AM2:-none}')"
fi

echo "Scenario 18am-2b (ga-wnojmm): pool ALSO exhausted (ps-worker busy this sweep) → still HELD, no double-booking"
NOW_ISO18AM2B="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
INFLIGHT18AM2B="[{\"id\":\"if-psworker\",\"labels\":[\"story:in-flight\",\"lane:small\"],\"updated_at\":\"$NOW_ISO18AM2B\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-psworker\"}}]"
SESSIONS18AM2B='{"sessions":[{"session_name":"ps-worker","closed":false}]}'
SLINGMAP18AM2B='{"tt-sling-psworker":"ps-worker"}'
LOG18AM2B="$(FAKE_RIG_LIST_JSON="$RIGS18AM" PILOT_SUSPENDED_CREWS_OVERRIDE="batista-ps" run_capacity 10 "$INFLIGHT18AM2B" 1 "$PS_DOMAIN_SMALL" "$SESSIONS18AM2B" "$SLINGMAP18AM2B")"
if echo "$LOG18AM2B" | grep "Busy builders (live in-flight): ps-worker" >/dev/null; then
  ok "precondition: ps-worker computed as busy this sweep (fixture wired correctly)"
else
  bad "precondition failed: ps-worker not computed as busy — the result below is not trustworthy"
fi
B18AM2B="$(dispatched_builder "$LOG18AM2B")"
if [ -z "$B18AM2B" ]; then
  ok "ga-wnojmm: batista-ps suspended AND ps-worker busy → correctly HELD (pool-fallback does not force a 2nd concurrent ps-worker session)"
else
  bad "REGRESSION (ga-wnojmm): dispatched to '$B18AM2B' while ps-worker was already busy this sweep — double-booking risk"
fi

echo "Scenario 18am-3 (control): SAME lx- fixture with batista-ps ACTIVE still dispatches normally (no over-correction)"
LOG18AM3="$(run_capacity 10 "[]" 1 "$LX_TERRENO")"
B18AM3="$(dispatched_builder "$LOG18AM3")"
if [ "$B18AM3" = "batista-ps" ]; then
  ok "batista-ps ACTIVE (not suspended) still receives the domain build — the suspended-check doesn't over-fire"
else
  bad "REGRESSION: active (non-suspended) batista-ps no longer receives the domain build (got: '${B18AM3:-none}')"
fi

echo "Scenario 18am-4: drift-guard — suspended-check is wired into the ga-lfvs6 _DOM_DEFAULT branch"
if awk '/_DOM_DEFAULT=\$\(rig_domain_default_builder/{f=1} f{print} f&&/_DOM_BUSY=0/{exit}' "$DISPATCHER" | grep '_crew_is_suspended "\$_DOM_DEFAULT"' >/dev/null; then
  ok "_crew_is_suspended is checked against _DOM_DEFAULT before the busy/idle decision"
else
  bad "_DOM_DEFAULT suspended-check MISSING — ITEM 6 parity not wired for the rig-wide default builder"
fi

# ── Scenario 19 (wa-u5r1): dispatchable-queue emit for the painel ─────────────
echo "Scenario 19a: emit writes valid JSON with the contract shape + count + items"
F19="$(run_emit)"
if [ ! -f "$F19" ]; then
  bad "emit did not write a file on a normal sweep"
elif ! jq -e . "$F19" >/dev/null 2>&1; then
  bad "emit wrote invalid JSON"
else
  ok "emit wrote a file with valid JSON"
  if jq -e '(.generated_at|type=="string") and (.ttl_seconds|type=="number") and (.count|type=="number") and (.items|type=="array")' "$F19" >/dev/null 2>&1; then
    ok "emit JSON has the contract keys (generated_at, ttl_seconds, count, items)"
  else
    bad "emit JSON missing one of generated_at/ttl_seconds/count/items"
  fi
  # Default -t bug fixture yields tt-blkd + tt-unblk (both clean, with descriptions).
  if jq -e '[.items[].id] | (index("tt-blkd") != null) and (index("tt-unblk") != null)' "$F19" >/dev/null 2>&1; then
    ok "emit includes the eligible candidates (tt-blkd, tt-unblk)"
  else
    bad "emit missing expected eligible candidates"
  fi
  if jq -e 'all(.items[]; has("id") and has("title") and has("type") and has("rig") and has("priority") and has("created_at") and has("assignee") and has("store"))' "$F19" >/dev/null 2>&1; then
    ok "every emit item carries the full per-item key set"
  else
    bad "an emit item is missing a contract key"
  fi
  if jq -e '.count == (.items|length)' "$F19" >/dev/null 2>&1; then
    ok "emit count matches items length"
  else
    bad "emit count != items length"
  fi
fi

echo "Scenario 19b: emit EXCLUDES assigned/braked beads (shared filter chain)"
# An ASSIGNED bug must be dropped by _filter_candidates; a clean one kept.
EMIT_BUGS_19B='[{"id":"tt-emit-clean","title":"clean","priority":0,"issue_type":"bug","description":"clean ready bug with a full description for the assigned-veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}},{"id":"tt-emit-assigned","title":"assigned","priority":0,"issue_type":"bug","description":"assigned bug with a full description for the assigned-veto test","status":"open","labels":[],"assignee":"someone-wa","created_at":"2026-06-01T00:00:00Z","metadata":{}}]'
F19B="$(run_emit "$EMIT_BUGS_19B")"
if jq -e '[.items[].id] | (index("tt-emit-clean") != null) and (index("tt-emit-assigned") == null)' "$F19B" >/dev/null 2>&1; then
  ok "emit kept the clean bead and excluded the assigned one (filter parity)"
else
  bad "emit did not apply the assigned-veto correctly (got: $(jq -c '[.items[].id]' "$F19B" 2>/dev/null))"
fi

echo "Scenario 19m (ga-vdac4cj): a MOTHER whose children are in hand is not a candidate - neither in the emit nor in the dispatch pick"
# tt-mother is the older P0, a sliced feature whose two slices hold the gate markers; tt-plain is a plain bead. BOTH rows carry
# dependent_count 0 - as `bd ready` / `bd list` print them (measured 31/10: parent-child links are not counted there; the real mother
# ga-hfx1kou is 0 in the list row and 2 in `bd show`), so the Pilot cannot tell from the row which is the mother: it asks the store.
# The incident: the mother kept coming back as a plain ready bead while its slices sat in the gate, and a builder was spent on it.
VDAC_MOTHER='{"id":"tt-mother","title":"sliced mother","priority":0,"issue_type":"bug","description":"mother of two slices, full description for the children filter test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","dependent_count":0,"dependency_count":0,"metadata":{}}'
VDAC_PLAIN='{"id":"tt-plain","title":"plain bead","priority":1,"issue_type":"bug","description":"plain ready bug, full description for the children filter test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-02T00:00:00Z","dependent_count":0,"dependency_count":0,"metadata":{}}'
VDAC_BUGS="[$VDAC_MOTHER,$VDAC_PLAIN]"
VDAC_LOG="$FIXCITY/.gc/logs/pilot-dispatcher.log"
# a store row for a child of tt-mother, the way bd prints one (.parent + the parent-child edge), in the given state
vdac_kid() { # <n> <status> <labels-json>
  printf '{"id":"tt-mother.%s","status":"%s","parent":"tt-mother","labels":%s,"dependent_count":0,"dependencies":[{"issue_id":"tt-mother.%s","depends_on_id":"tt-mother","type":"parent-child"}]}' "$1" "$2" "$3" "$1"
}
rm -f "$STATE/store-reads.log"
FV1="$(run_emit "$VDAC_BUGS" "" 1 "[]" "[$(vdac_kid 1 open '["gate:queued"]'),$(vdac_kid 2 open '["gate:queued"]')]")"
if jq -e '[.items[].id] | (index("tt-mother") == null) and (index("tt-plain") != null)' "$FV1" >/dev/null 2>&1; then
  ok "children in the gate, mother row dependent_count 0: the emit drops the mother and keeps the plain bead"
else
  bad "children in the gate: emit wrong (got: $(jq -c '[.items[].id]' "$FV1" 2>/dev/null))"
fi
if grep -q 'Lane picks — small: tt-plain' "$VDAC_LOG"; then ok "…and the dispatch pick is the plain bead, not the older P0 mother"; else bad "…dispatch pick wrong: $(grep 'Lane picks' "$VDAC_LOG" | head -2)"; fi
if grep -q 'EXCLUÍDO tt-mother por _filter_open_children: filhas em mãos' "$VDAC_LOG"; then ok "…and the log names the mother, the filter and the reason"; else bad "…no EXCLUÍDO line for tt-mother in the log"; fi
if grep -q 'EXCLUÍDO tt-plain por _filter_open_children' "$VDAC_LOG"; then bad "…the plain bead was logged as excluded"; else ok "…and the plain bead is not logged as excluded"; fi
if [ -s "$STATE/store-reads.log" ] && ! grep -qv 'list --json --limit 0$' "$STATE/store-reads.log" && ! grep -q 'list --parent' "$STATE/store-reads.log"; then
  ok "…the Pilot reads the store with the one bulk call ($(wc -l < "$STATE/store-reads.log" | tr -d ' ') read(s), all 'list --json --limit 0', never 'list --parent')"
else
  bad "…store reads wrong: $(tr '\n' '|' < "$STATE/store-reads.log" 2>/dev/null)"
fi

FV2="$(run_emit "$VDAC_BUGS" "" 1 "[]" "[$(vdac_kid 1 open '[]'),$(vdac_kid 2 closed '["gate:queued"]')]")"
if jq -e '[.items[].id] | (index("tt-mother") != null) and (index("tt-plain") != null)' "$FV2" >/dev/null 2>&1; then
  ok "control: children merely ready / closed -> the mother stays in the emit"
else
  bad "control: emit wrong (got: $(jq -c '[.items[].id]' "$FV2" 2>/dev/null))"
fi
if grep -q 'Lane picks — small: tt-mother' "$VDAC_LOG"; then ok "…and it is the dispatch pick (P0, older)"; else bad "…dispatch pick wrong: $(grep 'Lane picks' "$VDAC_LOG" | head -2)"; fi
if grep -q 'EXCLUÍDO tt-mother' "$VDAC_LOG"; then bad "control: a mother with nothing in hand was logged as excluded"; else ok "…and nothing is logged as excluded"; fi

FV2b="$(run_emit "$VDAC_BUGS" "" 1 "[]" '[{"id":"tt-other.1","status":"open","parent":"tt-other","labels":["gate:queued"],"dependencies":[{"issue_id":"tt-other.1","depends_on_id":"tt-other","type":"parent-child"}]}]')"
if jq -e '[.items[].id] | (index("tt-mother") != null) and (index("tt-plain") != null)' "$FV2b" >/dev/null 2>&1; then
  ok "control: ANOTHER bead's child in the gate holds nobody here"
else
  bad "control: a bystander's child held a bead (got: $(jq -c '[.items[].id]' "$FV2b" 2>/dev/null))"
fi

FV3="$(run_emit "$VDAC_BUGS" "" 1 "[]" "" 1)"
# gate round 1: the emit used to write a FRESH queue with count 0 here - a lie with a current timestamp ("I could not read" printed as "I read and found none")
if [ ! -e "$FV3" ]; then
  ok "children unreadable (the bulk read fails): the emit writes NOTHING - a population missing the beads held back unread is 'cannot tell', not an empty queue (no candidate leaks either)"
else
  bad "children unreadable: the emit wrote a queue anyway (got: $(jq -c '{count,ids:[.items[].id]}' "$FV3" 2>/dev/null))"
fi
if grep -q 'could not be read .* while computing the dispatchable queue - NOT writing' "$VDAC_LOG"; then
  ok "…and the log says why the queue file was left alone"
else
  bad "…no 'NOT writing' line for the emit: $(grep -c 'dispatchable queue' "$VDAC_LOG") mentions"
fi
if grep -q 'EXCLUÍDO tt-mother por _filter_open_children: filhas ilegíveis' "$VDAC_LOG" && grep -q 'WARN: holding tt-mother back .* could NOT be read' "$VDAC_LOG"; then
  ok "…and it is LOUD: EXCLUÍDO + WARN in the log"
else
  bad "…no loud log lines for the unreadable mother: $(grep -c tt-mother "$VDAC_LOG") mentions"
fi
if grep -q 'Lane picks — small: tt-' "$VDAC_LOG"; then bad "…a bead was picked although the children could not be read: $(grep 'Lane picks' "$VDAC_LOG" | head -2)"; else ok "…and nothing is picked this sweep"; fi
# gate round 1 (the blocking finding): nothing was picked because nothing could be READ, and the sweep's last word must not say "I read and found none"
# - imparavel-check.py reads that sentence as an explicit zero and turns a real "buildable bead not dispatched" finding into an info note.
if grep -q 'Candidates UNKNOWN: the children of [0-9][0-9]* candidate(s) could not be read' "$VDAC_LOG"; then
  ok "…and the sweep's last word is UNKNOWN: 'the children of N candidate(s) could not be read'"
else
  bad "…no 'Candidates UNKNOWN: the children of N candidate(s)' sentence: $(tail -3 "$VDAC_LOG" | tr '\n' '|' | cut -c1-260)"
fi
if grep -q 'No dispatchable candidates' "$VDAC_LOG"; then
  bad "…the sweep ended with the empty-queue sentence although nothing could be read (an unknown read as an empty queue)"
else
  ok "…and the empty-queue sentence is NOT written"
fi
# the control: the SAME mother, its children READ and in the gate (a legitimate hold) -> the pool IS empty and the empty-queue sentence IS the truth
FV3B="$(run_emit "[$VDAC_MOTHER]" "" 1 "[]" "[$(vdac_kid 1 open '["gate:queued"]')]")"
if grep -q 'No dispatchable candidates (Tier 1 or Tier 2). Exiting.' "$VDAC_LOG" && ! grep -q 'Candidates UNKNOWN' "$VDAC_LOG"; then
  ok "control: children READ and in the gate -> the mother is held and the sweep ends as an empty queue (the two endings differ)"
else
  bad "control: a legitimate hold did not end as 'No dispatchable candidates' (or printed UNKNOWN): $(tail -3 "$VDAC_LOG" | tr '\n' '|' | cut -c1-260)"
fi
if [ -f "$FV3B" ] && jq -e '.count == 0' "$FV3B" >/dev/null 2>&1; then
  ok "control: …and the emit DOES write its count 0 (the read was made)"
else
  bad "control: the emit did not write the zero-shape after a legitimate hold"
fi

rm -f "$STATE/store-reads.log"
FV4="$(run_emit)"
if jq -e '(.items | length) > 0' "$FV4" >/dev/null 2>&1 && ! grep -q 'EXCLUÍDO .* por _filter_open_children' "$VDAC_LOG"; then
  ok "the default fixture (the store answers []): nothing held back, the emit is not empty"
else
  bad "the default fixture changed: items=$(jq -c '[.items[].id]' "$FV4" 2>/dev/null) log=$(grep -c 'EXCLUÍDO .* por _filter_open_children' "$VDAC_LOG")"
fi

echo "Scenario 19h: emit chain = real dispatch chain (ga-aprov: no blocked/manual/waiting leak into Aprovadas)"
# The emit feeds the painel 'Aprovadas' column AND the imparavel-check. It MUST exclude
# exactly what real dispatch excludes — else blocked/manual/waiting work shows as READY.
# (a) structural drift-guard: the emit chain string carries the full filter set.
has "$DISPATCHER" '_filter_exec_manual | _filter_candidates | _filter_dispatch_gates | _filter_built | _filter_unblocked "\$_db" | _filter_explicit_deps "\$_db"' \
  "emit applies the FULL real-dispatch filter chain (exec_manual+dispatch_gates+built) — Aprovadas honest"
# (b) behavioral: _filter_dispatch_gates drops waiting-on:* always, and next-action:*
# UNLESS it names a refino crew-build-routing form (ga-f7bek: next-action:<crew>-constroi
# means "ready, <crew> builds it" — the OPPOSITE of "blocked", so it must NOT be excluded;
# see the dedicated "Scenario ga-f7bek" block below for full AC coverage).
_FDG="$(grep '^log()' "$DISPATCHER")
$(sed -n '/^_log_exclusions() {/,/^}$/p' "$DISPATCHER")
$(sed -n '/^_filter_label_vetoes() {/,/^}$/p' "$DISPATCHER")
$(awk '/^_filter_dispatch_gates\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
FDG_OUT="$(eval "$_FDG"; printf '%s' '[
  {"id":"fdg-clean","status":"open","description":"a ready bead with a full description over the floor length","labels":["lane:small"]},
  {"id":"fdg-wait","status":"open","description":"a ready bead with a full description over the floor length","labels":["waiting-on:survival-wa-flba"]},
  {"id":"fdg-next","status":"open","description":"a ready bead with a full description over the floor length","labels":["next-action:athos+oracle"]},
  {"id":"fdg-next-bare","status":"open","description":"a ready bead with a full description over the floor length","labels":["next-action:mayor"]},
  {"id":"fdg-next-constroi","status":"open","description":"a ready bead with a full description over the floor length","labels":["next-action:oracle-constroi"]},
  {"id":"fdg-next-reconstroi","status":"open","description":"a ready bead with a full description over the floor length","labels":["next-action:mayor-reconstroi"]},
  {"id":"fdg-next-corrige-gate","status":"open","description":"a ready bead with a full description over the floor length","labels":["next-action:oracle-corrige-gate"]}
]' | _filter_dispatch_gates | jq -rc '[.[].id] | sort' 2>/dev/null)"
if [ "$FDG_OUT" = '["fdg-clean","fdg-next-constroi","fdg-next-corrige-gate","fdg-next-reconstroi"]' ]; then
  ok "_filter_dispatch_gates excludes waiting-on:* and human/bare-actor next-action:* always; lets crew-build-routing next-action:<crew>-constroi/-reconstroi/-corrige-gate pass (ga-f7bek)"
else
  bad "_filter_dispatch_gates waiting-on/next-action exclusion broke (got: '$FDG_OUT')"
fi

echo "Scenario 19c: emit writes count=0 / items=[] when there are NO candidates"
EMIT_BUGS_19C='[]'
F19C="$(run_emit "$EMIT_BUGS_19C")"
# Force ALL queries empty: the default shim returns the 2-bug fixture for -t bug
# UNLESS FAKE_BUGS_JSON is set; '[]' makes it empty. tech-debt/features default [].
if jq -e '.count == 0 and (.items == [])' "$F19C" >/dev/null 2>&1; then
  ok "emit wrote the zero-shape (count=0, items=[]) — 'out of dispatchable work'"
else
  bad "emit did not write the zero-shape on an empty pool (got: $(jq -c '{count,items}' "$F19C" 2>/dev/null))"
fi

echo "Scenario 19d: emit STILL writes on the quota-pause early-exit (queue persists)"
F19D="$(run_emit "" 2)"   # PILOT_QUOTA_OVERRIDE=2 → quota PAUSE exit
if [ -f "$F19D" ] && jq -e '.items|type=="array"' "$F19D" >/dev/null 2>&1; then
  ok "emit refreshed the queue even though the sweep PAUSED for quota (file never goes stale on a paused sweep)"
else
  bad "emit did NOT write on the quota-pause path — painel would falsely show stale/empty"
fi

echo "Scenario 19e: emit is env-gated OFF (PILOT_EMIT_DISPATCHABLE=0 → no file)"
F19E="$(run_emit "" "" 0)"
if [ -f "$F19E" ]; then
  bad "emit wrote a file even though PILOT_EMIT_DISPATCHABLE=0"
else
  ok "emit produced no file when disabled (env-gate honored)"
fi

echo "Scenario 19f: a failed emit does NOT abort the dispatch sweep (fail-open)"
# Point the emit at an UNWRITABLE path; the sweep must still complete normally.
: > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
reset_state
env -i \
  DRAIN_WINDOW_OVERRIDE="OPEN" \
  PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" HOME="$HOME" DRY_RUN=1 \
  PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
  DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
  PILOT_CITY_OVERRIDE="$FIXCITY" PILOT_TEST_STATE="$STATE" \
  PILOT_DOLT_LATENCY_OVERRIDE_MS=100 PILOT_DOLT_CPU_OVERRIDE=10 \
  PILOT_DISPATCHABLE_FILE="/this/path/does/not/exist/and/cannot/be/made/x.json" \
  FAKE_BLOCKED_IDS="" \
  bash "$DISPATCHER" >/dev/null 2>&1 || true
LOG19F="$(cat "$FIXCITY/.gc/logs/pilot-dispatcher.log")"
if echo "$LOG19F" | grep "=== Pilot sweep complete\|=== Pilot sweep start" >/dev/null; then
  ok "sweep ran to completion despite an unwritable emit path (fail-open, no abort)"
else
  bad "an emit failure aborted the sweep (NOT fail-open)"
fi

echo "Scenario 19g: drift-guard — the emit is wired into the live dispatcher"
has "$DISPATCHER" '_pilot_emit_dispatchable'        "emit function is defined"
has "$DISPATCHER" 'PILOT_EMIT_DISPATCHABLE'         "emit env-gate knob is wired"
has "$DISPATCHER" 'PILOT_DISPATCHABLE_FILE'         "emit output-path seam is wired"

echo "Scenario 19i (ga-abfcdz): the SHIPPED DEFAULT PILOT_DISPATCHABLE_TTL must comfortably exceed the measured real emission-to-emission intervals, not just equal the nominal StartInterval"
# 11 real consecutive intervals measured live between pilot-dispatchable.json
# emissions (ga-abfcdz bug report): 975 673 1394 827 863 825 804 950 863 856 823.
# The OLD default (600s = StartInterval) was LESS than every single one of
# these — the file was stale by its own ttl_seconds 100% of the time,
# immediately before every refresh, so approved-state-reconciler.py's
# starve-alarm cross-check could never confirm a queue position. This exercises
# run_emit()'s REAL dispatcher run (PILOT_DISPATCHABLE_TTL deliberately left
# UNSET in run_emit's env -i, so whatever the shipped default actually is
# lands in the JSON) rather than asserting a hardcoded test literal — proven
# RED against the pre-fix 600 default (600 < 1394, the measured max) and GREEN
# against this fix's 1800.
F19I="$(run_emit)"
_TTL19I=$(jq -r '.ttl_seconds' "$F19I" 2>/dev/null)
_MAX_MEASURED=1394
if [ -n "$_TTL19I" ] && [ "$_TTL19I" -gt "$_MAX_MEASURED" ] 2>/dev/null; then
  ok "shipped PILOT_DISPATCHABLE_TTL default ($_TTL19I) exceeds the measured max real interval (${_MAX_MEASURED}s) — a fresh emission is reachable, not permanently stale"
else
  bad "ga-abfcdz REGRESSION: shipped PILOT_DISPATCHABLE_TTL default ($_TTL19I) does NOT exceed the measured max real interval (${_MAX_MEASURED}s) — consumers can never confirm a fresh read"
fi
# Upper sanity bound (ga-00qma2's own lesson, applied here too): a TTL so
# generous that staleness becomes structurally unreachable is the SAME bug in
# the other direction — 2h is a generous ceiling that still leaves room for
# the measured interval (max 1394s) with more than 5x headroom.
if [ -n "$_TTL19I" ] && [ "$_TTL19I" -lt 7200 ] 2>/dev/null; then
  ok "shipped PILOT_DISPATCHABLE_TTL default ($_TTL19I) is not so generous that staleness becomes unreachable (< 7200s ceiling, ga-00qma2 lesson)"
else
  bad "shipped PILOT_DISPATCHABLE_TTL default ($_TTL19I) is >= 7200s — staleness may be structurally unreachable again, same class as ga-00qma2"
fi

# ── Scenario 20 (ctx:ready auto-dispatch — PILOT_CTX_READY_QUERIES default-on) ─
# Athos directive: the Pilot must ALSO pull plain ctx:ready chore/task/debt beads
# (no story:* label) that fell in no tier and sat idle forever. These four
# scenarios prove: (a) an unassigned ctx:ready chore IS a candidate and dispatches;
# (b) an ASSIGNED ctx:ready task is NOT (owned-exclusion preserved); (c) the new
# candidates respect the per-lane cap; (d) they respect the ga-d0hz3 cross-stage
# congestion yield; (e) the env-gate still disables them. The fake bd returns
# FAKE_CTXREADY_JSON for the `-l ctx:ready` query ONLY.

# One unassigned, context-complete chore (small lane, no story:* label).
CTX_ONE_CHORE='[
  {"id":"tt-ctx-chore","title":"ctx:ready chore fixture","priority":0,"issue_type":"chore","description":"fixture body — context for the generic builder","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}
]'

# ── Scenario 20a: an unassigned ctx:ready chore IS dispatched (the whole point) ─
echo "Scenario 20a: unassigned ctx:ready chore is a candidate and dispatches (default-on)"
# FAKE_BUGS_JSON='[]' makes the ctx:ready chore the ONLY candidate, so the pick is
# unambiguous proof the new source fed the pool.
LOG20A="$(run_ctxready "$CTX_ONE_CHORE" "[]")"
if echo "$LOG20A" | grep "ctx:ready chore/task/debt: 1 candidate" >/dev/null; then
  ok "ctx:ready query sourced the chore as a candidate (PILOT_CTX_READY_QUERIES=1 default)"
else
  bad "ctx:ready chore was NOT sourced (expected 'ctx:ready chore/task/debt: 1 candidate')"
fi
if echo "$LOG20A" | grep "Lane picks — small: tt-ctx-chore" >/dev/null; then
  ok "dispatched the unassigned ctx:ready chore"
else
  bad "did NOT dispatch the ctx:ready chore (expected 'Lane picks — small: tt-ctx-chore')"
fi

# ── Scenario 20a2: env-gate still turns it OFF (PILOT_CTX_READY_QUERIES=0) ──────
echo "Scenario 20a2: PILOT_CTX_READY_QUERIES=0 disables the ctx:ready source (env-gate honored)"
LOG20A2="$(run_ctxready "$CTX_ONE_CHORE" "[]" 0)"
if echo "$LOG20A2" | grep "ctx:ready chore/task/debt:" >/dev/null; then
  bad "ctx:ready query ran while gated OFF (env-gate not honored)"
else
  ok "ctx:ready query SKIPPED when gated off (byte-equivalent to legacy)"
fi
if echo "$LOG20A2" | grep "Lane picks — small: tt-ctx-chore" >/dev/null; then
  bad "dispatched a ctx:ready chore while the source was gated OFF"
else
  ok "no ctx:ready dispatch when gated off"
fi

# ── Scenario 20b: an ASSIGNED ctx:ready task is NOT a candidate (owned) ─────────
# The owned-exclusion lives in _filter_candidates (assignee == null/empty). A
# ctx:ready task already claimed by a crew must NEVER be re-dispatched.
echo "Scenario 20b: an ASSIGNED ctx:ready task is excluded (owned — no double-dispatch)"
CTX_ASSIGNED='[
  {"id":"tt-ctx-owned","title":"owned ctx:ready task","priority":0,"issue_type":"task","description":"fixture body — already owned","status":"open","labels":["ctx:ready"],"assignee":"batista-ps","created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-ctx-free","title":"free ctx:ready task","priority":1,"issue_type":"task","description":"fixture body — unowned","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'
LOG20B="$(run_ctxready "$CTX_ASSIGNED" "[]")"
if echo "$LOG20B" | grep "Lane picks — small: tt-ctx-owned" >/dev/null; then
  bad "REGRESSION: dispatched an ASSIGNED ctx:ready task (owned-exclusion lost)"
else
  ok "did NOT dispatch the assigned ctx:ready task (owned-exclusion preserved)"
fi
if echo "$LOG20B" | grep "Lane picks — small: tt-ctx-free" >/dev/null; then
  ok "dispatched the UNASSIGNED ctx:ready task instead (P1, the only eligible one)"
else
  bad "did not dispatch the unassigned ctx:ready task"
fi

# ── Scenario 20c: ctx:ready candidates respect the per-lane cap (no flood) ──────
# Six small ctx:ready chores, 5 free small slots → exactly 5 dispatch, never 6.
echo "Scenario 20c: ctx:ready candidates obey the small-lane cap (MAX_SMALL=5) — cannot flood"
CTX_SIX_CHORES='[
  {"id":"tt-cx1","title":"ctx chore 1","priority":0,"issue_type":"chore","description":"fixture body — context","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-cx2","title":"ctx chore 2","priority":0,"issue_type":"chore","description":"fixture body — context","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}},
  {"id":"tt-cx3","title":"ctx chore 3","priority":0,"issue_type":"chore","description":"fixture body — context","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:03Z","metadata":{}},
  {"id":"tt-cx4","title":"ctx chore 4","priority":0,"issue_type":"chore","description":"fixture body — context","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:04Z","metadata":{}},
  {"id":"tt-cx5","title":"ctx chore 5","priority":0,"issue_type":"chore","description":"fixture body — context","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:05Z","metadata":{}},
  {"id":"tt-cx6","title":"ctx chore 6","priority":0,"issue_type":"chore","description":"fixture body — context","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:06Z","metadata":{}}
]'
LOG20C="$(run_ctxready "$CTX_SIX_CHORES" "[]")"
if echo "$LOG20C" | grep "Lane small: dispatched 5 this sweep" >/dev/null; then
  ok "filled exactly the 5 free small slots from the ctx:ready backlog (cap honored)"
else
  bad "did not dispatch all 5 ctx:ready chores (expected 'Lane small: dispatched 5')"
fi
if echo "$LOG20C" | grep -E "Lane small: dispatched ([6-9]|[1-9][0-9]+) this sweep" >/dev/null; then
  bad "REGRESSION: ctx:ready backlog flooded past the small-lane cap of 5"
else
  ok "ctx:ready backlog never exceeded MAX_SMALL — cannot flood the crews"
fi

# ── Scenario 20d: ctx:ready candidates respect the ga-d0hz3 cross-stage yield ──
# Gate congested + Dolt saturated (resource-tight) → the WHOLE sweep defers BEFORE
# sourcing candidates, so a ctx:ready backlog can never pile onto a congested Gate.
echo "Scenario 20d: ctx:ready dispatch DEFERS under the cross-stage gate-congestion yield"
#                       ctxJSON          bugs  gate gateCongested doltCPU(300=saturated)
LOG20D="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 300)"
if echo "$LOG20D" | grep "Cross-stage YIELD (ga-d0hz3)" >/dev/null; then
  ok "ctx:ready sweep yielded to the congested Gate under resource contention"
else
  bad "did not yield under gate-congested + resource-tight (ga-d0hz3 not honored for ctx:ready)"
fi
if echo "$LOG20D" | grep "Lane picks — small: tt-cx" >/dev/null; then
  bad "REGRESSION: dispatched ctx:ready work while the Gate was congested + Dolt hot"
else
  ok "dispatched NO ctx:ready work during the cross-stage yield (no Gate flood)"
fi

# ── Scenarios 20d-mem-*: ga-9e446u — the cross-stage yield also reads MACHINE memory ──
# 06/10 18:2x-21:2x (-03): the machine sat on 8.2 GB of swap with the Gate backed up (20 markers
# queued). The yield only looked at quota + Dolt, so "resources tight" was false, the Pilot
# kept opening builders, and the Gate starved for RAM. The Mayor ran PILOT_DOLT_CPU_MAX=120
# as a palliative to fake the signal. Dolt is CALM in every case
# below (cpu 10 → the Dolt arm and the quota arm cannot be what trips the yield), so a yield
# can ONLY come from the memory arm — and a dispatch can only mean the memory arm stayed quiet.
#                         ctxJSON  bugs gate gateCong cpu inflight swapUsedMB
echo "Scenario 20d-mem-a: Gate congested + Dolt CALM + swap 8.4 GB used → the Pilot YIELDS (ga-9e446u)"
LOG20DMA="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" 8400)"
if echo "$LOG20DMA" | grep "Cross-stage YIELD (ga-d0hz3)" >/dev/null; then
  ok "yielded to the congested Gate on machine memory pressure alone (Dolt calm, quota OK)"
else
  bad "did NOT yield with the Gate congested and swap at 8.4 GB — the machine-starvation bug (ga-9e446u)"
fi
if echo "$LOG20DMA" | grep "mem_tight=1" >/dev/null; then
  ok "the YIELD line says it was memory (mem_tight=1) — an operator can tell it from a Dolt/quota yield"
else
  bad "the YIELD line does not name the memory signal (mem_tight=1)"
fi
if echo "$LOG20DMA" | grep "Lane picks — small: tt-cx" >/dev/null; then
  bad "REGRESSION: dispatched ctx:ready work while the Gate was congested and the machine was swapping"
else
  ok "dispatched NO new build while the Gate was congested and the machine was swapping"
fi

echo "Scenario 20d-mem-b: swap 4.9 GB used (the measured healthy level) → NOT tight, the Pilot dispatches"
LOG20DMB="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" 4900)"
if echo "$LOG20DMB" | grep "Cross-stage YIELD" >/dev/null; then
  bad "OVER-BLOCK: yielded at 4.9 GB of swap — the ceiling must sit above the healthy level"
else
  ok "no yield at 4.9 GB of swap"
fi
if echo "$LOG20DMB" | grep "Lane picks — small: tt-cx" >/dev/null; then
  ok "dispatched normally with the Gate congested but the machine healthy and Dolt calm"
else
  bad "did not dispatch at 4.9 GB of swap with Dolt calm (anti-starvation broken)"
fi

echo "Scenario 20d-mem-c: swap 8.4 GB used but the Gate is EMPTY → the Pilot dispatches (anti-starvation)"
LOG20DMC="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" 8400)"
if echo "$LOG20DMC" | grep "Cross-stage YIELD" >/dev/null; then
  bad "yielded to an EMPTY Gate on memory pressure — nothing to yield to"
else
  ok "no yield when the Gate has nothing queued, whatever the swap says"
fi
if echo "$LOG20DMC" | grep "Lane picks — small: tt-cx" >/dev/null; then
  ok "dispatched with an empty Gate despite 8.4 GB of swap"
else
  bad "did not dispatch with an empty Gate"
fi

echo "Scenario 20d-mem-d: PILOT_MEMORY_TIGHT_ENABLED=0 → exact pre-ga-9e446u behaviour (kill switch)"
LOG20DMD="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" 8400 0)"
if echo "$LOG20DMD" | grep "Cross-stage YIELD" >/dev/null; then
  bad "kill switch ignored — still yielded on memory with PILOT_MEMORY_TIGHT_ENABLED=0"
else
  ok "kill switch off → the memory arm is out of the predicate"
fi
if echo "$LOG20DMD" | grep "Memory signal UNREADABLE" >/dev/null; then
  bad "kill switch off still logged a blind memory probe — OFF is not blind, nothing was probed"
else
  ok "kill switch off → no 'Memory signal UNREADABLE' line (off is not blind)"
fi

echo "Scenario 20d-mem-e: no memory reading at all → fail-OPEN (the Pilot dispatches) but NOT SILENT"
LOG20DME="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" "")"
if echo "$LOG20DME" | grep "Cross-stage YIELD" >/dev/null; then
  bad "yielded with NO memory reading — an unreadable probe must never wedge the Pilot"
else
  ok "unreadable memory probe → no yield (fail-open)"
fi
# Round 1 of the gate asserted the SILENCE here as the desired outcome. Fail-open is right; invisible is the
# defect: with every reading blind, "mem_tight=0" and "the machine is fine" were the same log.
if echo "$LOG20DME" | grep "Memory signal UNREADABLE (swap_used,swap_free,pressure)" >/dev/null; then
  ok "a fully blind memory probe is on the record, naming every reading it could not take"
else
  bad "a fully blind memory probe left no 'Memory signal UNREADABLE (swap_used,swap_free,pressure)' line — blind and fine look the same"
fi
if echo "$LOG20DME" | grep "Lane picks — small: tt-cx" >/dev/null; then
  ok "…and it still dispatched: the visibility line is not a block"
else
  bad "a blind memory probe stopped the dispatch — it must fail OPEN"
fi

echo "Scenario 20d-mem-e2: every memory reading taken (4.9 GB used, 3 GB free, pressure 1) → quiet, no UNREADABLE line"
LOG20DME2="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" 4900 1 1 3000)"
if echo "$LOG20DME2" | grep "Memory signal UNREADABLE" >/dev/null; then
  bad "logged a blind probe although all three memory readings were taken (log spam hides the real signal)"
else
  ok "all readings taken → no 'Memory signal UNREADABLE' line"
fi
if echo "$LOG20DME2" | grep "Lane picks — small: tt-cx" >/dev/null; then
  ok "healthy machine + fully readable probe → dispatched"
else
  bad "did not dispatch on a healthy, fully readable machine"
fi

echo "Scenario 20d-mem-e3: tight on one reading (8.4 GB used) while two are blind → YIELDS, and says what it could not see"
LOG20DME3="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" 8400)"
if echo "$LOG20DME3" | grep "Cross-stage YIELD (ga-d0hz3)" >/dev/null; then
  ok "a partly blind probe that CAN see swap pressure still yields"
else
  bad "a partly blind probe ignored the readable 8.4 GB of swap"
fi
if echo "$LOG20DME3" | grep "Memory signal UNREADABLE (swap_free,pressure)" >/dev/null; then
  ok "…and names exactly the two readings it could not take"
else
  bad "the partly blind sweep did not name (swap_free,pressure) as unreadable"
fi

echo "Scenario 20d-mem-f: kernel pressure level 4 (critical) → YIELD; level 2 (warn) alone → dispatch"
LOG20DMF4="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" "" 1 4)"
if echo "$LOG20DMF4" | grep "Cross-stage YIELD (ga-d0hz3)" >/dev/null; then
  ok "kernel pressure 4 + congested Gate → yielded"
else
  bad "kernel pressure level 4 did not arm the yield"
fi
LOG20DMF2="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 1 10 "[]" "" 1 2)"
if echo "$LOG20DMF2" | grep "Cross-stage YIELD" >/dev/null; then
  bad "OVER-BLOCK: yielded on pressure level 2 alone (it cleared on its own in ga-q4fkxa)"
else
  ok "pressure level 2 alone does not yield"
fi

# ── Scenario 20e: drift-guard — ctx:ready default flipped to 1 and stays env-gated
# ── ga-vln2py: the DISK FLOOR gate — a hard pause on NEW dispatch, whatever the swap says ───────────────
# The 17/10 shape: swap healthy (4.9 GB used, 3 GB free), Gate empty, the disk at the end. The memory arm never
# fired (it needs low FREE SWAP and a congested Gate); the Pilot kept opening builders. Every call below uses
# gate-congested=0 on purpose, so a pause can only come from the disk gate, never from the cross-stage yield.
echo "Scenario 20d-disk-a: free disk 3000 MB (< 5120 floor), swap and Gate fine → the WHOLE sweep pauses, nothing is dispatched"
LOG20DDA_OK="$(run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "")"
if echo "$LOG20DDA_OK" | grep "Lane picks — small: tt-cx" >/dev/null && ! echo "$LOG20DDA_OK" | grep "Disk floor" >/dev/null; then
  ok "baseline: the same fixture on a 100000 MB disk dispatches and never mentions the disk floor"
else
  bad "baseline broke — the same fixture with a roomy disk no longer dispatches (or mentions the disk floor): the scenarios below prove nothing"
fi
LOG20DDA="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "")"
if echo "$LOG20DDA" | grep "Disk floor (disk_free=3000MB floor=5120MB)" >/dev/null; then
  ok "a disk under the floor is on the record with the reading and the floor"
else
  bad "no 'Disk floor (disk_free=3000MB floor=5120MB)' line on a 3000 MB disk — the Pilot did not see the disk"
fi
if echo "$LOG20DDA" | grep "dispatched=0 (paused: disk floor)" >/dev/null && ! echo "$LOG20DDA" | grep "Lane picks" >/dev/null; then
  ok "sweep ends 'dispatched=0 (paused: disk floor)' and picks no lane"
else
  bad "the sweep kept going on a 3000 MB disk (no 'dispatched=0 (paused: disk floor)' / a 'Lane picks' line is present)"
fi
if [ "$(jq -r '[.active, .reason] | join("/")' "$FIXCITY/.gc/pilot-sweep-pause-state.json" 2>/dev/null)" = "true/disk-floor" ]; then
  ok "the pause state says active/disk-floor, so the painel and the reconciler can explain the wait"
else
  bad "pause state is not true/disk-floor: '$(cat "$FIXCITY/.gc/pilot-sweep-pause-state.json" 2>/dev/null)'"
fi

echo "Scenario 20d-disk-b: the floor is a MINIMUM — exactly 5120 MB dispatches, 5119 MB pauses"
LOG20DDB1="$(PILOT_TEST_DISK_FREE_MB=5120 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "")"
LOG20DDB2="$(PILOT_TEST_DISK_FREE_MB=5119 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "")"
if echo "$LOG20DDB1" | grep "Lane picks — small: tt-cx" >/dev/null; then ok "5120 MB (exactly the floor) dispatches"; else bad "5120 MB paused — the floor is a minimum, not a margin"; fi
if echo "$LOG20DDB2" | grep "dispatched=0 (paused: disk floor)" >/dev/null; then ok "5119 MB pauses"; else bad "5119 MB did not pause"; fi

echo "Scenario 20d-disk-c: the incident shape — healthy memory readings (4.9 GB swap used, 3 GB free, pressure 1) and a 3000 MB disk → STILL pauses"
LOG20DDC="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" 4900 1 1 3000)"
if echo "$LOG20DDC" | grep "dispatched=0 (paused: disk floor)" >/dev/null; then
  ok "swap fine + disk low pauses (the memory arm needs LOW free swap too; this gate does not)"
else
  bad "swap fine + disk low did not pause — the 17/10 hole is still open"
fi

echo "Scenario 20d-disk-d: PILOT_DISK_FLOOR_ENABLED=0 → the kill switch restores the old behaviour"
LOG20DDD="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 0)"
if echo "$LOG20DDD" | grep "Lane picks — small: tt-cx" >/dev/null && ! echo "$LOG20DDD" | grep -E "Disk floor|Disk free UNREADABLE" >/dev/null; then
  ok "kill switch off → dispatches on a 3000 MB disk and says nothing about it (off is not blind)"
else
  bad "kill switch off still paused or logged about the disk"
fi

echo "Scenario 20d-disk-e: the disk reading is unreadable → fail-OPEN (dispatches) but NOT SILENT"
LOG20DDE="$(PILOT_TEST_DISK_FREE_MB=unreadable run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "")"
if echo "$LOG20DDE" | grep "Lane picks — small: tt-cx" >/dev/null && ! echo "$LOG20DDE" | grep "paused: disk floor" >/dev/null; then
  ok "an unreadable disk does not stop the city"
else
  bad "an unreadable disk reading paused the Pilot (or stopped the lane picks) — it must fail open"
fi
if echo "$LOG20DDE" | grep "Disk free UNREADABLE" >/dev/null; then
  ok "…and the blind reading is on the record, apart from 'the disk is fine'"
else
  bad "an unreadable disk left no 'Disk free UNREADABLE' line — blind and fine look the same"
fi

echo "Scenario 20d-disk-f: ONE disk read feeds the verdict AND the log line (a disk hovering at the floor is not decided on one df and printed from another)"
# A wrapper library answers the FIRST read 4000 MB (under the 5120 floor) and every later read 5300 MB (above it). A gate that reads
# twice decides "low" and prints 5300; one that reads once decides "low" and prints 4000. The counter lives in a file because the
# reads happen inside $(...) subshells.
HOVER20DF="$WORK/disk20df"; mkdir -p "$HOVER20DF"; rm -f "$HOVER20DF/n"
cat > "$HOVER20DF/lib.sh" <<'HOVER_LIB_EOF'
. "$REAL_DISK_LIB"
disk_free_mb() {
  _hv_n=$(cat "$HOVER_DIR/n" 2>/dev/null || echo 0); _hv_n=$((_hv_n + 1)); echo "$_hv_n" > "$HOVER_DIR/n"
  if [ "$_hv_n" = 1 ]; then printf '4000'; else printf '5300'; fi
}
HOVER_LIB_EOF
# vazio (the function is not in the dispatcher) → bad, never ok; falhou/ilegível (awk prints nothing) → the same empty value, the same bad
FN20DF="$(awk '/^_pilot_disk_floor\(\) *\{/ {f=1} f {print} f && /^}$/ {exit}' "$DISPATCHER")"
if [ -z "$FN20DF" ]; then
  bad "_pilot_disk_floor not found in $DISPATCHER (cannot test the single read)"
else
  OUT20DF="$(
    export REAL_DISK_LIB="$SELF_DIR/scripts/disk-headroom-lib.sh" HOVER_DIR="$HOVER20DF"
    PILOT_DISK_LIB="$HOVER20DF/lib.sh" PILOT_DISK_FLOOR_ENABLED=1 DISK_NEW_WORK_MIN_MB=5120 PILOT_DISK_FREE_OVERRIDE_MB="" DISK_FREE_OVERRIDE_MB=""
    eval "$FN20DF"
    _pilot_disk_floor; _rc=$?
    echo "rc=$_rc state=$PILOT_DISK_FLOOR_STATE detail=$PILOT_DISK_FLOOR_DETAIL reads=$(cat "$HOVER_DIR/n" 2>/dev/null || echo none)"
  )"
  if [ "$OUT20DF" = "rc=0 state=low detail=disk_free=4000MB floor=5120MB reads=1" ]; then
    ok "one read: the verdict (low) and the logged number (4000 MB) come from the same reading"
  else
    bad "the verdict and the logged number do not come from one read (got: $OUT20DF)"
  fi
fi

echo "Scenario 20d-disk-g: a library that is PRESENT BUT BROKEN is 'unknown' on the log — not a silent dead Pilot"
# On /bin/bash 3.2 (what launchd runs) a syntax error in a SOURCED file ends the whole shell: exit 2, no output, no sweep. The gate
# probes the library in a subshell first. Run under /bin/bash with set -euo pipefail, like the dispatcher; "survived" is printed only
# if the shell lived through the call.
CORR20DG="$WORK/disk20dg"; mkdir -p "$CORR20DG"
printf 'disk_free_mb() { if then fi\n' > "$CORR20DG/corrupt.sh"
printf '# loads fine, defines no reader\n:\n' > "$CORR20DG/noreader.sh"
for LIB20DG in corrupt noreader; do
  # vazio (no function extracted) → bad, never ok; falhou (the shell died) → no "survived" line, so bad
  if [ -z "$FN20DF" ]; then bad "_pilot_disk_floor not found in $DISPATCHER (cannot test the $LIB20DG library)"; continue; fi
  OUT20DG="$(/bin/bash -c 'set -euo pipefail; eval "$1"; PILOT_DISK_LIB="$2"; PILOT_DISK_FLOOR_ENABLED=1; DISK_NEW_WORK_MIN_MB=5120
    _rc=0; _pilot_disk_floor || _rc=$?
    echo "survived rc=$_rc state=$PILOT_DISK_FLOOR_STATE"
    case "$PILOT_DISK_FLOOR_DETAIL" in "library unreadable or does not load: "*) echo detail-names-the-library ;; esac' _ "$FN20DF" "$CORR20DG/$LIB20DG.sh" 2>&1)"
  if [ "$OUT20DG" = "survived rc=1 state=unknown
detail-names-the-library" ]; then
    ok "a $LIB20DG library → unknown (fail-open), the Pilot lives through it and the detail names the library"
  else
    bad "a $LIB20DG library killed the shell or was not reported as unknown (got: '$OUT20DG')"
  fi
done

echo "Scenario 20d-disk-h (ga-nyug12 item 6): a floor that comes from the ENVIRONMENT (or DISK_HEADROOM_ENABLED=0) leaves a line in the log"
# A disk gate that was switched off through the shared reader's env (DISK_HEADROOM_ENABLED=0) or bent to 0/2000 MB (DISK_NEW_WORK_MIN_MB) used
# to leave no trace at all: PILOT_DISK_FLOOR_ENABLED=0 is the only switch the log never needed to mention (scenario d). The default run stays quiet.
LOG20DDH0="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "")"
if echo "$LOG20DDH0" | grep "dispatched=0 (paused: disk floor)" >/dev/null && ! echo "$LOG20DDH0" | grep "environment" >/dev/null; then
  ok "default env + 3000 MB: pauses and the log carries no 'environment' line (nothing to report in a default run)"
else
  bad "default env + 3000 MB: did not pause, or the log mentions the environment for no reason"
fi
LOG20DDH1="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 1 0)"
if echo "$LOG20DDH1" | grep "Lane picks — small: tt-cx" >/dev/null && echo "$LOG20DDH1" | grep "DISK_HEADROOM_ENABLED=0" >/dev/null; then
  ok "DISK_HEADROOM_ENABLED=0: the gate never fires (dispatches on 3000 MB) AND the log says why"
else
  bad "DISK_HEADROOM_ENABLED=0 left no 'DISK_HEADROOM_ENABLED=0' line in the log (dispatching: $(echo "$LOG20DDH1" | grep -c 'Lane picks'))"
fi
LOG20DDH2="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 1 "" 0)"
if echo "$LOG20DDH2" | grep "Lane picks — small: tt-cx" >/dev/null && echo "$LOG20DDH2" | grep "DISK_NEW_WORK_MIN_MB" >/dev/null; then
  ok "DISK_NEW_WORK_MIN_MB=0: the gate can never be low AND the log names the variable"
else
  bad "DISK_NEW_WORK_MIN_MB=0 left no 'DISK_NEW_WORK_MIN_MB' line in the log"
fi
LOG20DDH3="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 1 "" 2000)"
if echo "$LOG20DDH3" | grep "Lane picks — small: tt-cx" >/dev/null && echo "$LOG20DDH3" | grep "DISK_NEW_WORK_MIN_MB" | grep "2000" | grep "5120" >/dev/null; then
  ok "DISK_NEW_WORK_MIN_MB=2000: the line carries the floor in force (2000) and the default it replaces (5120)"
else
  bad "DISK_NEW_WORK_MIN_MB=2000 did not log the floor in force and the default"
fi
LOG20DDH4="$(PILOT_TEST_DISK_FREE_MB=1500 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 1 "" 2000)"
if echo "$LOG20DDH4" | grep "dispatched=0 (paused: disk floor)" >/dev/null && echo "$LOG20DDH4" | grep "DISK_NEW_WORK_MIN_MB" >/dev/null; then
  ok "…and a pause under that bent floor also carries the line (the operator sees why the number is not 5120)"
else
  bad "a pause under DISK_NEW_WORK_MIN_MB=2000 did not carry the 'DISK_NEW_WORK_MIN_MB' line"
fi
LOG20DDH5="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 1 "" 5120)"
if echo "$LOG20DDH5" | grep "dispatched=0 (paused: disk floor)" >/dev/null && ! echo "$LOG20DDH5" | grep "environment" >/dev/null; then
  ok "DISK_NEW_WORK_MIN_MB=5120 (the default, set explicitly): pauses and says nothing"
else
  bad "DISK_NEW_WORK_MIN_MB=5120 changed the answer or logged as if the floor were bent"
fi
LOG20DDH6="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 0 0 0)"
if echo "$LOG20DDH6" | grep "Lane picks — small: tt-cx" >/dev/null && ! echo "$LOG20DDH6" | grep -E "environment|Disk floor" >/dev/null; then
  ok "PILOT_DISK_FLOOR_ENABLED=0 stays silent even with the env overrides present (the gate is off on purpose, scenario d)"
else
  bad "PILOT_DISK_FLOOR_ENABLED=0 + env overrides logged about the disk gate"
fi

echo "Scenario 20d-disk-i (ga-nyug12 item 7): PILOT_DISK_FLOOR_ENABLED — only 0 turns the gate off; any other word keeps it ON and is named"
for VAL20DDI in true yes on 01 false; do
  LOG20DDI="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" "$VAL20DDI")"
  if echo "$LOG20DDI" | grep "dispatched=0 (paused: disk floor)" >/dev/null && ! echo "$LOG20DDI" | grep "Lane picks" >/dev/null; then
    ok "PILOT_DISK_FLOOR_ENABLED=$VAL20DDI: the gate stays ON (pauses on 3000 MB), it is not turned off by a spelling"
  else
    bad "PILOT_DISK_FLOOR_ENABLED=$VAL20DDI turned the disk gate off silently (dispatching: $(echo "$LOG20DDI" | grep -c 'Lane picks'))"
  fi
  if echo "$LOG20DDI" | grep "PILOT_DISK_FLOOR_ENABLED" | grep "neither 0 nor 1" >/dev/null; then
    ok "…and the log names the value that is neither 0 nor 1 ($VAL20DDI)"
  else
    bad "PILOT_DISK_FLOOR_ENABLED=$VAL20DDI left no 'neither 0 nor 1' line in the log"
  fi
done
LOG20DDI1="$(PILOT_TEST_DISK_FREE_MB=3000 run_ctxready "$CTX_SIX_CHORES" "[]" 1 0 10 "[]" "" "" "" "" 1)"
if echo "$LOG20DDI1" | grep "dispatched=0 (paused: disk floor)" >/dev/null && ! echo "$LOG20DDI1" | grep "neither 0 nor 1" >/dev/null; then
  ok "PILOT_DISK_FLOOR_ENABLED=1: pauses and stays quiet about the spelling"
else
  bad "PILOT_DISK_FLOOR_ENABLED=1 logged about the spelling or did not pause"
fi

echo "Scenario 20e: drift-guard — PILOT_CTX_READY_QUERIES defaults to 1 and is env-gated"
has "$DISPATCHER" 'PILOT_CTX_READY_QUERIES="\$\{PILOT_CTX_READY_QUERIES:-1\}"' \
  "ctx:ready knob defaults to 1 (ON) and remains overridable via env"
has "$DISPATCHER" '\-l "ctx:ready"' \
  "the ctx:ready candidate query is wired into the dispatcher"
# Every exclusion the other tiers enforce must also gate the ctx:ready query.
echo "Scenario 20f: structural — the ctx:ready query keeps every existing exclusion"
CTXBLOCK=$(awk '/Step 2a-ctx:/{f=1} f{print} /CTXREADY_COUNT=\$\(echo/{if(f)exit}' "$DISPATCHER")
for excl in "story:in-flight" "story:done" "gate:passed" "pilot:dispatching" \
            "gate:needs-human" "needs:engine-window" "pilot:dispatched" "ctx:thin"; do
  if echo "$CTXBLOCK" | grep "exclude-label \"$excl\"" >/dev/null; then
    ok "ctx:ready query excludes $excl"
  else
    bad "ctx:ready query is MISSING the $excl exclusion"
  fi
done

# ── Scenario 21 (ga-mfeip: exec:manual exclusion + rig-native ctx:ready dispatch)
# ga-mfeip AC3: exec:manual beads must NOT be auto-dispatched — they require
# physical-device / gov-portal / human-credential interaction that a crew cannot
# perform. exec:auto and unlabelled beads dispatch normally.
# ga-mfeip: rig-native dispatch (cross-store sling refused) goes through
# `bd update --assignee` + nudge path, gated by PILOT_CTX_READY_RIG_QUERIES.

# ── Scenario 21a: exec:manual ctx:ready beads are NOT dispatched ─────────────
echo "Scenario 21a: exec:manual ctx:ready bead is EXCLUDED from auto-dispatch (ga-mfeip AC3)"
CTX_MANUAL='[
  {"id":"tt-ctx-manual","title":"exec:manual task fixture","priority":0,"issue_type":"task","description":"fixture body — requires physical device","status":"open","labels":["ctx:ready","exec:manual"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-ctx-auto","title":"exec:auto task fixture","priority":1,"issue_type":"task","description":"fixture body — fully automatable","status":"open","labels":["ctx:ready","exec:auto"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'
LOG21A="$(run_ctxready "$CTX_MANUAL" "[]")"
if echo "$LOG21A" | grep "Lane picks — small: tt-ctx-manual" >/dev/null; then
  bad "REGRESSION: dispatched an exec:manual ctx:ready bead (ga-mfeip AC3 violation)"
else
  ok "exec:manual ctx:ready bead was NOT dispatched (ga-mfeip AC3 preserved)"
fi
if echo "$LOG21A" | grep "Lane picks — small: tt-ctx-auto" >/dev/null; then
  ok "exec:auto ctx:ready bead WAS dispatched (only manual is excluded)"
else
  bad "exec:auto bead was NOT dispatched — over-filtered or no candidate sourced"
fi

# ── Scenario 21b: unlabelled (no exec:) ctx:ready bead IS dispatched ─────────
echo "Scenario 21b: ctx:ready bead with NO exec: label dispatches normally (conservative default)"
CTX_NOLABEL='[
  {"id":"tt-ctx-nolabel","title":"no-exec-label ctx:ready task","priority":0,"issue_type":"task","description":"fixture body — no exec label","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}
]'
LOG21B="$(run_ctxready "$CTX_NOLABEL" "[]")"
if echo "$LOG21B" | grep "Lane picks — small: tt-ctx-nolabel" >/dev/null; then
  ok "ctx:ready task with no exec: label IS dispatched (conservative default: auto-OK)"
else
  bad "ctx:ready task with no exec: label was NOT dispatched — over-filter regression"
fi

# ── Scenario 21c: structural — exec:manual is excluded at query + filter level ─
echo "Scenario 21c: structural — exec:manual exclusion wired at query AND filter level"
# Query-level: the bd list command must pass --exclude-label exec:manual.
# grep -E treats leading '--' as options; anchor the search on exclude-label.
has "$DISPATCHER" 'exclude-label "exec:manual"' \
  "ctx:ready query excludes exec:manual at the bd list query level"
# Filter-level: _filter_exec_manual function is defined (defense-in-depth safety belt).
has "$DISPATCHER" '_filter_exec_manual()' \
  "_filter_exec_manual function defined (defense-in-depth exec:manual filter)"
# Applied in the HQ ctx:ready chain.
has "$DISPATCHER" '_filter_exec_manual | _filter_candidates' \
  "exec:manual filter applied in HQ ctx:ready filter chain"

# ── Scenario 21d: structural — rig-native ctx:ready dispatch path wired ────────
echo "Scenario 21d: structural — rig-native dispatch path and env gate are wired (ga-mfeip)"
has "$DISPATCHER" 'PILOT_CTX_READY_RIG_QUERIES' \
  "PILOT_CTX_READY_RIG_QUERIES env gate defined (ga-mfeip)"
has "$DISPATCHER" 'CTXREADY_RIG_JSON' \
  "CTXREADY_RIG_JSON variable wired (rig ctx:ready pool)"
has "$DISPATCHER" '_IS_RIG_NATIVE' \
  "rig-native dispatch selector _IS_RIG_NATIVE defined in dispatch_one"
has "$DISPATCHER" 'rig_assign_failed' \
  "rig-native assign-failure result code present"
has "$DISPATCHER" 'rig_native_ok' \
  "rig-native success result code present"
# Verify the sling bead self-reference for TTL compatibility.
has "$DISPATCHER" 'pilot.sling_bead=\$STORY_ID' \
  "rig-native dispatch sets pilot.sling_bead=STORY_ID for TTL compatibility"

# ── Scenario 21e: structural — TTL recovery extended to cover rig ctx:ready ────
echo "Scenario 21e: structural — TTL recovery covers rig ctx:ready beads (no story:approved filter)"
# The TTL query must NOT require story:approved so it catches chore/task rig beads.
_ttl_block=$(awk '/Helper: scan one DB for stale pilot:dispatching/{f=1} f{print} /^}$/{if(f)exit}' "$DISPATCHER")
if echo "$_ttl_block" | grep '"story:approved"' >/dev/null; then
  bad "REGRESSION: TTL recovery still requires story:approved — rig ctx:ready beads won't be cleaned up"
else
  ok "TTL recovery does NOT require story:approved — covers rig ctx:ready beads (ga-mfeip)"
fi
# TTL must handle self-referential sling_bead (rig-native: _sling == _bid).
has "$DISPATCHER" '_sling_db.*_db' \
  "TTL recovery routes sling-status lookup to rig DB for rig-native beads"

# ── Scenario 22 (ga-mfeip DISPATCH QUALITY GATES a–f) ─────────────────────────
# The six gates required before re-enabling rig ctx:ready dispatch (Mayor escalation
# 2026-06-20). A ctx:ready bead must be SKIPPED (not autonomous-built) when it is:
#   (a) blocked / needs-human;  (b) un-spec'd (empty AC + thin desc);
#   (c) carrying a blocked-on:/depends-on: precondition label;  (d) on an unmet dep;
#   (e) about to be assigned to a SUSPENDED crew (digo-wa);  (f) already owned (dedup).
# (d) is already covered by Scenarios using _filter_unblocked/_filter_explicit_deps.

# ── Scenario 22a: gate (b) — a thin, un-spec'd ctx:ready bead is NOT dispatched ─
echo "Scenario 22a: gate (b) — un-spec'd ctx:ready bead (empty AC + thin desc) is NOT dispatched"
CTX_THIN='[
  {"id":"tt-thin","title":"stub","priority":0,"issue_type":"task","description":"todo","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-spec","title":"specced task","priority":1,"issue_type":"task","description":"fixture body — a properly specified task with enough context for a crew to build it","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'
LOG22A="$(run_ctxready "$CTX_THIN" "[]")"
if echo "$LOG22A" | grep "Lane picks — small: tt-thin" >/dev/null; then
  bad "REGRESSION: dispatched a thin/un-spec'd ctx:ready bead (gate (b) violation)"
else
  ok "thin/un-spec'd ctx:ready bead was NOT dispatched (gate (b))"
fi
if echo "$LOG22A" | grep "Lane picks — small: tt-spec" >/dev/null; then
  ok "the well-specified ctx:ready bead WAS dispatched (only the stub is dropped)"
else
  bad "the well-specified bead was NOT dispatched — gate (b) over-filtered"
fi

# ── Scenario 22b: gate (c) — a blocked-on:/depends-on: labelled bead is excluded ─
echo "Scenario 22b: gate (c) — ctx:ready bead with a blocked-on: precondition label is NOT dispatched"
CTX_BLKLABEL='[
  {"id":"tt-blklabel","title":"has precondition","priority":0,"issue_type":"task","description":"fixture body — carries an unsatisfied precondition label that bd cannot see","status":"open","labels":["ctx:ready","blocked-on:ata-dedicada"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-noblk","title":"no precondition","priority":1,"issue_type":"task","description":"fixture body — a clean task with no precondition labels whatsoever here","status":"open","labels":["ctx:ready"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'
LOG22B="$(run_ctxready "$CTX_BLKLABEL" "[]")"
if echo "$LOG22B" | grep "Lane picks — small: tt-blklabel" >/dev/null; then
  bad "REGRESSION: dispatched a blocked-on:-labelled ctx:ready bead (gate (c) violation)"
else
  ok "blocked-on:-labelled ctx:ready bead was NOT dispatched (gate (c))"
fi
if echo "$LOG22B" | grep "Lane picks — small: tt-noblk" >/dev/null; then
  ok "the clean ctx:ready bead WAS dispatched (only the precondition-labelled one is dropped)"
else
  bad "the clean bead was NOT dispatched — gate (c) over-filtered"
fi

# ── Scenario 22b2: gate (a) — a status=blocked bead is NOT dispatched (status FIELD) ─
# wa-tozk/wa-1my1 regression: a crew/triage gates a design-first bead by setting its
# status FIELD to "blocked". `bd list -l ctx:ready` does NOT filter the status field, so
# it leaks past the label exclusions; _filter_dispatch_gates must drop it.
echo "Scenario 22b2: gate (a) — a status=blocked ctx:ready bead is NOT dispatched (status FIELD leak)"
CTX_BLOCKED_STATUS='[
  {"id":"tt-blocked-status","title":"design-first locked","priority":0,"issue_type":"task","description":"fixture body — design-first, locked by a crew pending Athos approval (wa-tozk class)","status":"blocked","labels":["ctx:ready","exec:auto"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-open-ok","title":"open buildable","priority":1,"issue_type":"task","description":"fixture body — a normal open task with enough context to build right here","status":"open","labels":["ctx:ready","exec:auto"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'
LOG22B2="$(run_ctxready "$CTX_BLOCKED_STATUS" "[]")"
if echo "$LOG22B2" | grep "Lane picks — small: tt-blocked-status" >/dev/null; then
  bad "REGRESSION: dispatched a status=blocked ctx:ready bead (gate (a) violation — wa-tozk/wa-1my1 class)"
else
  ok "status=blocked ctx:ready bead was NOT dispatched (gate (a) — crew/triage lock holds)"
fi
if echo "$LOG22B2" | grep "Lane picks — small: tt-open-ok" >/dev/null; then
  ok "the status=open bead WAS dispatched (only the blocked-status one is gated)"
else
  bad "the status=open bead was NOT dispatched — gate (a) status-check over-filtered"
fi
has "$DISPATCHER" '!= "blocked" and ' "gate (a) status=blocked/closed exclusion wired in _filter_dispatch_gates"

# ── Scenario 22b3: gate (a) — a "design-first" bead is NOT dispatched (needs approval) ─
echo "Scenario 22b3: gate (a) — a design-first ctx:ready bead is NOT dispatched (spec needs Athos approval)"
CTX_DESIGNFIRST='[
  {"id":"tt-designfirst","title":"F2 inbound on-device v2","priority":0,"issue_type":"task","description":"DESIGN-FIRST: spec aprovado por Athos antes de codar. Acceptance criteria a definir.","status":"open","labels":["ctx:ready","exec:auto"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-buildable","title":"normal task","priority":1,"issue_type":"task","description":"fixture body — a normal open task with enough context to build right here now","status":"open","labels":["ctx:ready","exec:auto"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'
LOG22B3="$(run_ctxready "$CTX_DESIGNFIRST" "[]")"
if echo "$LOG22B3" | grep "Lane picks — small: tt-designfirst" >/dev/null; then
  bad "REGRESSION: dispatched a design-first ctx:ready bead (gate (a) violation — wa-1my1 class)"
else
  ok "design-first ctx:ready bead was NOT dispatched (gate (a) — needs Athos design approval)"
fi
if echo "$LOG22B3" | grep "Lane picks — small: tt-buildable" >/dev/null; then
  ok "the normal buildable bead WAS dispatched (only the design-first one is gated)"
else
  bad "the normal bead was NOT dispatched — design-first gate over-filtered"
fi

# ── Scenario 22c: gate (a) — structural — query excludes blocked/needs-human/etc ─
echo "Scenario 22c: gate (a) — ctx:ready query excludes blocked / needs-human / future markers"
has "$DISPATCHER" 'exclude-label "story:blocked"'        "query excludes story:blocked (gate a)"
has "$DISPATCHER" 'exclude-label "needs-human"'          "query excludes needs-human (gate a)"
has "$DISPATCHER" 'exclude-label "needs-human-decision"' "query excludes needs-human-decision (gate a)"
has "$DISPATCHER" 'exclude-label "type:future"'          "query excludes type:future (gate c)"
has "$DISPATCHER" 'exclude-label "cost-decision"'        "query excludes cost-decision (gate c)"
has "$DISPATCHER" 'exclude-label "phone-proxy"'          "query excludes phone-proxy (gate c — digo's ban-sensitive operational domain)"

# ── Scenario 22d: gates (b)+(c) — structural — filter defined and wired both chains
echo "Scenario 22d: gates (b)+(c) — _filter_dispatch_gates defined and applied in HQ + rig chains"
has "$DISPATCHER" '_filter_dispatch_gates()' "_filter_dispatch_gates function defined"
has "$DISPATCHER" '_filter_candidates | _filter_dispatch_gates' "dispatch gates applied after _filter_candidates"
has "$DISPATCHER" 'PILOT_CTX_MIN_SPEC_CHARS' "spec-floor knob (gate b) is wired and tunable"
# ── rig-scope allowlist (ga-mfeip WA-only default — honors the bead's scope, cuts
# wasted ctx:ready queries against empty rigs → lighter Dolt footprint per sweep).
has "$DISPATCHER" 'PILOT_CTX_READY_RIGS' "rig-scan scope allowlist defined (default whatsapp_automation)"
# ga-3oxo5: default widened to include property_scrapers (measured real backlog,
# see that bug's own comment on PILOT_CTX_READY_RIGS) — whatsapp_automation is
# still the first entry, just no longer the sole one, so the exact old closing-
# brace pattern no longer matches; check the current default string instead.
has "$DISPATCHER" 'whatsapp_automation property_scrapers}"' "rig-scan scope defaults to whatsapp_automation + property_scrapers (ga-mfeip scope, widened by ga-3oxo5)"

# ── Scenario 22i: gate (a)-only — HQ Tier-1 (bug/debt/chore/task) never
# excluded a status=blocked/closed/deferred candidate the way it already
# excludes a ctx:ready one (22b2) — only TIER2_JSON/CTXREADY_JSON/rig-side
# pools got that treatment. Live incident (ga-mdpe4c): dc-4v71 (status=
# deferred, priority=3, zero labels) kept winning "Selected feature" every
# sweep for 40+ minutes, refused downstream by the ownership guard each time.
# tt-deferred below is P0 (wins the pick outright if the gap is open) with a
# null assignee, so — absent the fix — nothing stops dispatch_one() from
# actually building it, not just wastefully selecting it.
#
# The fix is the NARROW _filter_terminal_status (gate (a) only), not the full
# _filter_dispatch_gates bundle: reusing the full bundle was tried first and
# reverted — it also newly applied gate (b)'s 20-char spec floor to Tier-1,
# which broke Scenario 7/8 below (tt-depblk's fixture description is 12
# chars). tt-shortdesc proves that boundary holds: same short description
# shape, status=open, still dispatches.
echo "Scenario 22i: gate (a) — a status=deferred HQ Tier-1 bug is NOT re-selected/dispatched (ga-mdpe4c)"
FAKE_TIER1_DEFERRED='[
  {"id":"tt-deferred","title":"Deferred bug must not be reselected","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"deferred","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-open-keep","title":"Open bug should still dispatch","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'
LOG22I="$(run_capacity 10 "[]" 1 "$FAKE_TIER1_DEFERRED")"
if echo "$LOG22I" | grep "Selected .* tt-deferred" >/dev/null; then
  bad "REGRESSION (ga-mdpe4c): status=deferred HQ Tier-1 bug was re-selected/logged — gate (a) leak reopened"
else
  ok "status=deferred HQ Tier-1 bug was NOT selected (gate (a) — same treatment ctx:ready already got in 22b2)"
fi
if echo "$LOG22I" | grep "Lane picks — small: tt-deferred" >/dev/null; then
  bad "REGRESSION (ga-mdpe4c): status=deferred HQ Tier-1 bug was DISPATCHED (would have built a deferred bead)"
else
  ok "status=deferred HQ Tier-1 bug was NOT dispatched"
fi
if echo "$LOG22I" | grep "Lane picks — small: tt-open-keep" >/dev/null; then
  ok "the open P1 bug WAS dispatched instead (only the deferred P0 one is gated — no over-filtering)"
else
  bad "the open bug was NOT dispatched — gate (a) over-filtered the HQ Tier-1 pool"
fi
# ga-eirlk5: all 4 now also pipe through _filter_label_vetoes (gates (c)+(d) —
# next-action:/waiting-on:/blocked(-on)/depends-on) after _filter_terminal_status;
# gate (b)'s spec floor still deliberately excluded (see Scenario 22j below).
has "$DISPATCHER" 'BUGS_JSON=\$\(echo "\$BUGS_JSON" .* _filter_candidates \| _filter_terminal_status \| _filter_label_vetoes\)' \
  "structural: BUGS_JSON pipes through _filter_terminal_status + _filter_label_vetoes (ga-mdpe4c + ga-eirlk5)"
has "$DISPATCHER" 'DEBT_JSON=\$\(echo "\$DEBT_JSON" .* _filter_candidates \| _filter_terminal_status \| _filter_label_vetoes\)' \
  "structural: DEBT_JSON pipes through _filter_terminal_status + _filter_label_vetoes (ga-mdpe4c + ga-eirlk5)"
has "$DISPATCHER" 'CHORE_JSON=\$\(echo "\$CHORE_JSON" .* _filter_candidates \| _filter_terminal_status \| _filter_label_vetoes\)' \
  "structural: CHORE_JSON pipes through _filter_terminal_status + _filter_label_vetoes (ga-mdpe4c + ga-eirlk5)"
has "$DISPATCHER" 'TASK_JSON=\$\(echo "\$TASK_JSON" .* _filter_candidates \| _filter_terminal_status \| _filter_label_vetoes\)' \
  "structural: TASK_JSON pipes through _filter_terminal_status + _filter_label_vetoes (ga-mdpe4c + ga-eirlk5)"

echo "Scenario 22j: gate (a)-only boundary — a short-description (<20 char) HQ Tier-1 bug still dispatches (gate (b) NOT applied, ga-mdpe4c)"
FAKE_TIER1_SHORTDESC='[
  {"id":"tt-shortdesc","title":"Short-description bug fixture","priority":0,"issue_type":"bug","description":"fixture body","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}
]'
LOG22J="$(run_capacity 10 "[]" 1 "$FAKE_TIER1_SHORTDESC")"
if echo "$LOG22J" | grep "Lane picks — small: tt-shortdesc" >/dev/null; then
  ok "a short-description (12-char), status=open HQ Tier-1 bug still dispatches — gate (b)'s spec floor deliberately NOT extended to Tier-1 by this fix"
else
  bad "REGRESSION (ga-mdpe4c): a short-description status=open HQ Tier-1 bug was NOT dispatched — _filter_terminal_status is over-filtering (did it become the full _filter_dispatch_gates again?)"
fi

# ── Scenario 22g: HOL-block fix — built/gate-failed beads excluded from ctx:ready pool
# A bead that is already built (has a crew branch) or gate-failed must NOT be a ctx:ready
# candidate: it is picked first by priority, refused by the ownership guard, and head-of-
# line-blocks the lane every sweep (wa-xrdv / wa-vn5o → dispatched=0 while fresh beads wait).
echo "Scenario 22g: HOL-block fix — built + gate-failed beads are excluded from the ctx:ready pool"
# Layer 1 — query excludes the gate-failed states (both HQ and rig ctx:ready queries).
has "$DISPATCHER" 'exclude-label "gate:failed"'    "ctx:ready query excludes gate:failed (HOL-block layer 1)"
has "$DISPATCHER" 'exclude-label "gate:needs-fix"' "ctx:ready query excludes gate:needs-fix (HOL-block layer 1)"
# Layer 2 — _filter_built drops branched (built) candidates; behavioral unit + wiring.
# _filter_built now also consults the HQ gate markers (wa-8y45 leak), so extract its two
# gate helpers alongside it. Gate seams are set EMPTY (defined→hermetic, no live Dolt) in
# the branch-only cases so the gate consultation is a no-op there.
# ga-xohllv: _filter_built also calls _beadid_branch_signal (ga-8jxe1, to classify a
# matched branch as orphan/merged/etc.) — that dependency grew onto _filter_built AFTER
# this extraction was written and was never added here. Under this file's `set -uo
# pipefail` (no -e), the undefined-function call inside $(...) failed with "command not
# found" and silently expanded to an empty string rather than aborting; _filter_built's
# own fallback then treats an empty signal as "not orphan" — the same branch every
# PILOT_TEST_BRANCH_BEADS fixture below actually wants, so this was stderr noise, not a
# false pass (none of these scenarios assert on orphan-branch classification; that's
# covered separately and correctly by Scenario ga-rcees's own from-scratch extraction).
# Still a real drift-class bug: the FIRST scenario here to test orphan-branch behavior
# via $_FB_FN would have silently tested nothing. _beadid_branch_signal itself calls
# _beadid_matched_crew_branch_ref (see Scenario ga-rcees's own extraction further
# below, the proven-complete reference for this chain) — that dependency is needed
# too, or this only trades one undefined-function gap for another.
_FB_FN="$(grep '^log()' "$DISPATCHER")
$(sed -n '/^_log_exclusions() {/,/^}$/p' "$DISPATCHER")
$(awk '/^_beadid_has_active_gate_artifact\(\)/{f=1} /^_beadid_has_open_gate_marker\(\)/{f=1} /^_beadid_matched_crew_branch_ref\(\)/{f=1} /^_beadid_branch_signal\(\)/{f=1} /^_filter_built\(\)/{f=1} f{print} f&&/^}$/{f=0}' "$DISPATCHER")"
FB_OUT="$(eval "$_FB_FN"; export PILOT_TEST_BRANCH_BEADS="wa-built" PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS=""; printf '%s' '[{"id":"wa-built"},{"id":"wa-fresh"}]' | _filter_built | jq -rc '[.[].id]' 2>/dev/null)"
if [ "$FB_OUT" = '["wa-fresh"]' ]; then
  ok "_filter_built drops the built (branched) bead, keeps the fresh candidate"
else
  bad "_filter_built logic wrong (got: '$FB_OUT')"
fi
FB_OPEN="$(eval "$_FB_FN"; export PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS=""; printf '%s' '[{"id":"wa-built"},{"id":"wa-fresh"}]' | _filter_built 2>/dev/null | jq -rc '[.[].id]' 2>/dev/null)"
if [ "$FB_OPEN" = '["wa-built","wa-fresh"]' ]; then
  ok "_filter_built FAIL-OPEN keeps all candidates when branches are unprobeable (no false drop)"
else
  bad "_filter_built fail-open broke (got: '$FB_OPEN')"
fi
# gate:needs-fix EXEMPTION: a built bead in the gate-fix loop carries its fix branch but
# MUST stay a candidate for re-dispatch (parity with the ownership-guard exemption 025b0cf58).
# Dropping it would silently kill the gate-fix loop for self-repo rigs (local branch visible
# to _filter_built), now that the HQ-empty fallback applies _filter_built (f7990dcf6).
FB_NF="$(eval "$_FB_FN"; export PILOT_TEST_BRANCH_BEADS="wa-built wa-nf" PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS=""
  printf '%s' '[{"id":"wa-built","labels":["story:approved"]},{"id":"wa-nf","labels":["story:approved","gate:needs-fix"]},{"id":"wa-fresh","labels":[]}]' \
    | _filter_built | jq -rc '[.[].id]' 2>/dev/null)"
if [ "$FB_NF" = '["wa-nf","wa-fresh"]' ]; then
  ok "_filter_built EXEMPTS gate:needs-fix (built fix-loop bead kept for re-dispatch; plain built dropped)"
else
  bad "_filter_built gate:needs-fix exemption broke (got: '$FB_NF')"
fi

# ── Scenario ga-ltjdx: the SAME branch-veto exemption above, widened to gate:fix-attempt:N ──
# Bug ga-ltjdx: the combine-step OR just above (built_ids exemption) checked ONLY the
# literal "gate:needs-fix" label — narrower than the _bounced computation in the
# gate-marker consultation below (ga-d3eg2 already widened THAT one to also match
# gate:fix-attempt:N). A bead bounced via fix-attempt:N alone (gate:fix-attempt:1 +
# gate-sha-failed:<sha>, no gate:needs-fix — exactly what a gate FAIL leaves behind)
# correctly avoided ingate_ids, but still lost to THIS narrower check whenever its own
# fix branch existed — the normal, expected state of a bead mid gate-fix-loop. Measured
# live (ga-ub8yq): excluded from EVERY sweep, no fixer ever (re-)dispatched, P0 stalled
# 15h. (ga-ltjdx-1)/(ga-ltjdx-3) are the bug's own Fixture 1 + Fixture CONTROLE;
# (ga-ltjdx-2) is Fixture 2 (the ga-htjni double-dispatch boundary, enforced
# independently by ingate_ids — unchanged by this fix). Fixture 4 (orphan branch) is
# already covered below by Scenario ga-rcees, which re-extracts _filter_built fresh
# (this fix's edit) against real orphan/merged/recent branch shapes with no
# fix-attempt/needs-fix label on any fixture bead — confirming this widening cannot
# regress orphan classification, which lives entirely upstream of built_ids.
FB_FA1="$(eval "$_FB_FN"; export PILOT_TEST_BRANCH_BEADS="wa-built wa-fa1" PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS=""
  printf '%s' '[{"id":"wa-built","labels":["story:approved"]},{"id":"wa-fa1","labels":["story:approved","gate:fix-attempt:1"]},{"id":"wa-fresh","labels":[]}]' \
    | _filter_built | jq -rc '[.[].id]' 2>/dev/null)"
if [ "$FB_FA1" = '["wa-fa1","wa-fresh"]' ]; then
  ok "_filter_built(ga-ltjdx-1): gate:fix-attempt:N alone (needs-fix absent) + own branch + zero active marker → kept (ga-ub8yq shape; plain built still dropped)"
else
  bad "_filter_built(ga-ltjdx-1): fix-attempt-only branched bead wrongly dropped by branch veto — DEADLOCK regression (got: '$FB_FA1')"
fi
# (ga-ltjdx-2) boundary: SAME shape, but a marker is ACTIVELY re-gating it right now →
# MUST stay vetoed. ingate_ids (untouched by this fix) enforces this independently of
# the built_ids carve-out just widened above.
FB_FA2="$(eval "$_FB_FN"; export PILOT_TEST_BRANCH_BEADS="wa-fa2" PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS="wa-fa2"
  printf '%s' '[{"id":"wa-fa2","labels":["story:approved","gate:fix-attempt:1"]},{"id":"wa-fresh","labels":[]}]' \
    | _filter_built | jq -rc '[.[].id]' 2>/dev/null)"
if [ "$FB_FA2" = '["wa-fresh"]' ]; then
  ok "_filter_built(ga-ltjdx-2): gate:fix-attempt:N + branch + ACTIVE marker → still dropped (actively re-gating; no double-dispatch)"
else
  bad "_filter_built(ga-ltjdx-2): actively-regated fix-attempt+branch bead leaked — ga-htjni double-dispatch regression (got: '$FB_FA2')"
fi
# (ga-ltjdx-3) control: branch exists but NO gate label at all (no fix-attempt, no
# needs-fix) → MUST stay vetoed. Proves the widened carve-out stays scoped to proof of
# a prior gate FAIL, not "branch exists is never a veto" — which would reopen the
# ga-6jqr/ga-htjni double-dispatch hole this filter exists to close.
FB_FA3="$(eval "$_FB_FN"; export PILOT_TEST_BRANCH_BEADS="wa-fa3" PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS=""
  printf '%s' '[{"id":"wa-fa3","labels":["story:approved"]},{"id":"wa-fresh","labels":[]}]' \
    | _filter_built | jq -rc '[.[].id]' 2>/dev/null)"
if [ "$FB_FA3" = '["wa-fresh"]' ]; then
  ok "_filter_built(ga-ltjdx-3) control: branch exists, no gate label at all → still dropped (carve-out correctly scoped, not over-widened)"
else
  bad "_filter_built(ga-ltjdx-3) control: carve-out over-widened — bare branched bead leaked (got: '$FB_FA3')"
fi

# ── Scenario 22g-gate: _filter_built is GATE-MARKER-AWARE (wa-8y45 leak fix) ──────────
# ROOT of the wa-8y45 leak: _filter_built decided "built?" ONLY by crew-branch existence.
# When the gate parks a marker at needs-rebase/error it PRUNES the branch, so the git probe
# read "no branch → not built" and LEAKED the in-gate bead back as a FRESH candidate (churn
# + the class of confusion the downstream imparavel-check c9a8413f1 already patched). Now
# _filter_built also drops a candidate that an OPEN quality-gate-marker names (source-bead)
# OR that carries a gate:* lifecycle label — EXCEPT gate:needs-fix with no ACTIVE marker
# (the re-fix loop). Seams: PILOT_TEST_GATE_OPEN_BEADS (any open marker) +
# PILOT_TEST_GATE_ACTIVE_BEADS (actively-processing marker, reused signal-(d) helper).
# Test BOTH directions: an in-gate bead must NOT leak; a fresh/re-fix bead must NOT be dropped.
_fb() { # $1=OPEN-beads $2=ACTIVE-beads $3=input-json  → sorted id list; NO branch seam
  ( eval "$_FB_FN"
    export PILOT_TEST_GATE_OPEN_BEADS="$1" PILOT_TEST_GATE_ACTIVE_BEADS="$2"
    printf '%s' "$3" | _filter_built 2>/dev/null | jq -rc '[.[].id]' 2>/dev/null )
}
# (i) open ACTIVE gate-marker (source-bead), NO branch → filtered as built/in-gate.
FB_I="$(_fb "wa-ig" "wa-ig" '[{"id":"wa-ig","labels":["ctx:ready"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_I" = '["wa-fresh"]' ] && ok "_filter_built(i): open ACTIVE marker + pruned branch → dropped (no leak)" \
                             || bad "_filter_built(i): active-marker in-gate bead leaked (got: '$FB_I')"
# (i-b) THE wa-8y45 REGRESSION: open NON-active marker (needs-rebase), NO branch, NO gate
# label (it carried a stale ctx:ready at flag time) → still dropped via the open-marker signal.
FB_R="$(_fb "wa-8y45" "" '[{"id":"wa-8y45","labels":["ctx:ready","exec:auto"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_R" = '["wa-fresh"]' ] && ok "_filter_built(i-b): wa-8y45 open needs-rebase marker (non-active), pruned branch, stale ctx:ready → dropped (LEAK FIXED)" \
                             || bad "_filter_built(i-b): wa-8y45 in-gate bead STILL LEAKS (got: '$FB_R')"
# (ii) gate:needs-fix with ONLY a failed/error marker (non-active) → STILL dispatchable (re-fix).
FB_NF2="$(_fb "wa-rf" "" '[{"id":"wa-rf","labels":["story:approved","gate:needs-fix"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_NF2" = '["wa-rf","wa-fresh"]' ] && ok "_filter_built(ii): gate:needs-fix + only failed marker → kept (re-fix loop preserved; no deadlock)" \
                                       || bad "_filter_built(ii): re-fix bead wrongly dropped — DEADLOCK regression (got: '$FB_NF2')"
# (ii-b) carve-out BOUNDARY: gate:needs-fix WITH an active marker (re-queued) → dropped now.
FB_NF3="$(_fb "wa-rq" "wa-rq" '[{"id":"wa-rq","labels":["story:approved","gate:needs-fix"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_NF3" = '["wa-fresh"]' ] && ok "_filter_built(ii-b): gate:needs-fix + ACTIVE marker → dropped (actively re-gating, don't double-dispatch)" \
                               || bad "_filter_built(ii-b): actively-regated needs-fix bead leaked (got: '$FB_NF3')"
# (ii-fa) ga-d3eg2: gate:fix-attempt:N ALONE (needs-fix ABSENT — the measured ga-xv78c
# shape: a single mutation stripped gate:needs-fix while gate:fix-attempt:1 survived)
# with only a failed/error marker (non-active) → STILL dispatchable, same carve-out as
# (ii). Without this, _filter_built drops the bead here — UPSTREAM of dispatch_one() —
# so it never even reaches _ownership_guard_should_refuse for its own (already-fixed)
# gate:fix-attempt:N carve-out to matter (confirmed live: pilot-dispatcher.log showed
# "EXCLUÍDO ga-xv78c por _filter_built: gate:* lifecycle label present" on 2026-08-03).
FB_NF2_FA="$(_fb "wa-rf2" "" '[{"id":"wa-rf2","labels":["gate:queued","gate:fix-attempt:1"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_NF2_FA" = '["wa-rf2","wa-fresh"]' ] && ok "_filter_built(ii-fa): gate:fix-attempt:N alone (needs-fix absent) + only failed marker → kept (ga-d3eg2 fix; the exact ga-xv78c shape)" \
                                            || bad "_filter_built(ii-fa): ga-d3eg2 fix-attempt-only bead wrongly dropped — DEADLOCK regression (got: '$FB_NF2_FA')"
# (ii-fa-b) carve-out BOUNDARY: gate:fix-attempt:N WITH an active marker (re-queued) → dropped.
FB_NF3_FA="$(_fb "wa-rq2" "wa-rq2" '[{"id":"wa-rq2","labels":["gate:queued","gate:fix-attempt:1"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_NF3_FA" = '["wa-fresh"]' ] && ok "_filter_built(ii-fa-b): gate:fix-attempt:N + ACTIVE marker → dropped (actively re-gating, don't double-dispatch)" \
                                  || bad "_filter_built(ii-fa-b): actively-regated fix-attempt bead leaked (got: '$FB_NF3_FA')"
# (ii-fa-c) control: bare gate:queued, NO fix-attempt, NO needs-fix → still dropped
# (mirrors Scenario ga-d3eg2(2)'s ownership-guard control — carve-out stays scoped to
# proof-of-a-prior-FAIL, not "any gate:* label").
FB_QONLY="$(_fb "" "" '[{"id":"wa-qonly","labels":["gate:queued"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_QONLY" = '["wa-fresh"]' ] && ok "_filter_built(ii-fa-c) control: bare gate:queued (no fix-attempt/needs-fix) STILL dropped — carve-out correctly scoped (got: '$FB_QONLY')" \
                                 || bad "_filter_built(ii-fa-c) control: carve-out over-widened — bare gate:queued bead leaked (got: '$FB_QONLY')"
# (iii) normal fresh bead, no marker, no branch, no gate label → still a candidate.
FB_F="$(_fb "" "" '[{"id":"wa-fresh","labels":["story:approved"]}]')"
[ "$FB_F" = '["wa-fresh"]' ] && ok "_filter_built(iii): fresh bead (no marker/branch/gate-label) → kept as candidate" \
                             || bad "_filter_built(iii): fresh candidate wrongly dropped (got: '$FB_F')"
# (iv) live crew branch AND an in-gate bead compose: branch bead dropped, marker bead dropped, fresh kept.
FB_IV="$(eval "$_FB_FN"; export PILOT_TEST_BRANCH_BEADS="wa-br" PILOT_TEST_GATE_OPEN_BEADS="wa-mk" PILOT_TEST_GATE_ACTIVE_BEADS=""
  printf '%s' '[{"id":"wa-br","labels":[]},{"id":"wa-mk","labels":["ctx:ready"]},{"id":"wa-fresh","labels":[]}]' | _filter_built | jq -rc '[.[].id]' 2>/dev/null)"
[ "$FB_IV" = '["wa-fresh"]' ] && ok "_filter_built(iv): branch bead + marker bead both dropped, fresh kept (branch behavior unchanged, composes with gate)" \
                              || bad "_filter_built(iv): branch/gate composition wrong (got: '$FB_IV')"
# (v) FAIL-OPEN: an unreadable gate-marker query must NOT drop a candidate. bd removed from
# PATH + seams UNSET → both gate helpers fail-open (return "not in gate") → nothing dropped.
FB_V="$(eval "$_FB_FN"; unset PILOT_TEST_GATE_OPEN_BEADS PILOT_TEST_GATE_ACTIVE_BEADS PILOT_TEST_BRANCH_BEADS
  PATH="/usr/bin:/bin"; printf '%s' '[{"id":"wa-a","labels":["ctx:ready"]},{"id":"wa-b","labels":["ctx:ready"]}]' | _filter_built 2>/dev/null | jq -rc '[.[].id]' 2>/dev/null)"
[ "$FB_V" = '["wa-a","wa-b"]' ] && ok "_filter_built(v): unreadable gate query (no bd) → FAIL-OPEN, no candidate dropped (dispatch never wedged)" \
                               || bad "_filter_built(v): gate fail-open broke — would wedge dispatch (got: '$FB_V')"
# (vi) gate:* lifecycle LABEL alone (marker pruned) → dropped via the label signal (imparavel-check parity).
FB_VI="$(_fb "" "" '[{"id":"wa-rev","labels":["gate:reviewing"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
[ "$FB_VI" = '["wa-fresh"]' ] && ok "_filter_built(vi): gate:* lifecycle label (no marker) → dropped (label signal, imparavel-check parity)" \
                             || bad "_filter_built(vi): gate:* label bead leaked (got: '$FB_VI')"

# ── Scenario 4uhrp: gate-resident in-flight bead frees its LANE SLOT but stays
# vetoed from CANDIDACY (ga-4uhrp) ────────────────────────────────────────────
# `story:in-flight` conflated two meanings: "a builder is building this now"
# (occupies a slot) vs. "already built, waiting in the gate" (occupies
# nothing). Measured live 2026-08-05: 7 story:in-flight beads, only 3 actually
# building — small lane read 7/5 (over cap), 3 consecutive sweeps logged
# dispatched=0 with a P0 waiting behind beads no builder was touching. Gate
# slower → more gate-resident occupants → fewer free builder slots → less
# throughput → gate queue doesn't drain → gate slower: a deadlock attractor,
# not just a slowdown.
#
# FIXTURE mirrors the live measurement: 3 in-flight beads with NO gate:* label
# (genuinely building; one on lane:big) + 4 with a RESIDENT gate:* label
# (gate:queued / gate:reviewing / gate:rebase-retry:N, one stacked with
# gate:fix-attempt:N the way a bounced-then-requeued bead looks) → occupancy
# must read 3 (2 small + 1 big), not 7.
echo "Scenario 4uhrp: gate-resident in-flight bead frees its lane slot (occupancy), stays vetoed from candidacy (_filter_built)"
# if-build1/if-build2 carry an explicit lane:small (ga-wtqli) so this fixture
# tests gate-resident exclusion ONLY — kept decoupled from the unclassified-
# lane dimension covered by its own "Scenario ga-wtqli" below. Before ga-wtqli
# these two were bare `story:in-flight` and still read small=2 by RESIDUE —
# an accidental live example of the exact bug ga-wtqli makes observable.
INFLIGHT_4UHRP='[
  {"id":"if-build1","labels":["story:in-flight","lane:small"]},
  {"id":"if-build2","labels":["story:in-flight","lane:small"]},
  {"id":"if-build3","labels":["story:in-flight","lane:big"]},
  {"id":"if-gate1","labels":["story:in-flight","gate:queued","gate:reviewing"]},
  {"id":"if-gate2","labels":["story:in-flight","gate:fix-attempt:1","gate:queued"]},
  {"id":"if-gate3","labels":["story:in-flight","gate:fix-attempt:2","gate:queued","gate:rebase-retry:2","gate:reviewing"]},
  {"id":"if-gate4","labels":["story:in-flight","gate:reviewing"]}
]'
LOG4UHRP="$(run_capacity 10 "$INFLIGHT_4UHRP")"

if echo "$LOG4UHRP" | grep "live=7 (raw=7 stale=0 age=0 dead=0)" >/dev/null; then
  ok "raw in-flight total (live=7) untouched by the gate-resident stage — only the lane split changes"
else
  bad "in-flight total corrupted by the gate-resident stage (expected 'live=7 (raw=7 stale=0 age=0 dead=0)', got: $(echo "$LOG4UHRP" | grep 'In-flight:'))"
fi

if echo "$LOG4UHRP" | grep "Gate-resident in-flight: 4 bead" >/dev/null; then
  ok "detected the 4 gate-resident occupants"
else
  bad "did not detect gate-resident in-flight occupants (expected 'Gate-resident in-flight: 4 bead')"
fi

if echo "$LOG4UHRP" | grep "gate_resident=4  small=2/5  unclassified_lane=0  big=1/2" >/dev/null; then
  ok "AC1: occupancy corrected to 2 small + 1 big = 3 actually-building occupants (not 7); unclassified_lane=0 control (ga-wtqli)"
else
  bad "AC1 FAILED: occupancy not corrected (expected 'gate_resident=4  small=2/5  unclassified_lane=0  big=1/2', got: $(echo "$LOG4UHRP" | grep 'In-flight:'))"
fi

if echo "$LOG4UHRP" | grep -E "Gate-resident in-flight:.*if-build[123]" >/dev/null; then
  bad "AC2 REGRESSION: a genuinely-building bead (no gate:* label) was wrongly freed from the lane count"
else
  ok "AC2: beads without a gate:* label still count as occupants (control, no over-freeing)"
fi

# AC3: the SAME bead just freed from occupancy (if-gate1) must remain excluded
# from candidacy by the INDEPENDENT _filter_built filter — this is what
# prevents the freed slot from double-dispatching the bead that vacated it.
FB_4UHRP="$(_fb "" "" '[{"id":"if-gate1","labels":["story:in-flight","gate:queued","gate:reviewing"]},{"id":"wa-fresh","labels":["ctx:ready"]}]')"
if [ "$FB_4UHRP" = '["wa-fresh"]' ]; then
  ok "AC3: the SAME bead (if-gate1) freed from lane occupancy above is STILL excluded from candidacy by _filter_built — no double-dispatch"
else
  bad "AC3 FAILED: _filter_built no longer vetoes the gate-resident bead — DOUBLE-DISPATCH REGRESSION (got: '$FB_4UHRP')"
fi

# ── Scenario ga-wtqli: unclassified-lane in-flight distinguished from a real
# lane:small classification, not silently summed into it (ga-05604.1, 10th
# instance of the error-vs-empty class) ───────────────────────────────────────
# IN_FLIGHT_SMALL is a RESIDUE (total - gate_resident - big) — a bead with
# NEITHER lane:big NOR lane:small (never classified) lands in it exactly like
# a deliberately-tagged lane:small bead. AC#1 (audit): confirmed a LIVE path —
# dispatch_one()'s lane:${LANE} stamp is `bd label add ... || true` with no
# retry/read-after-write check, unlike the story:in-flight write two lines
# later (retries, durability-confirmed) — a Dolt blip in that window is a real
# way to reach this state, not just stale data (real fix filed separately,
# AC#5). Below: AC#2 (named-id observability) + AC#3 (distinguishing fixture)
# + AC#4 (control invariant) + a direct check that AC#5 held (dispatch cap
# arithmetic byte-identical to before).
echo "Scenario ga-wtqli AC2/AC3: 1 explicit lane:small + 1 unclassified distinguished, not summed"
INFLIGHT_WTQLI_AC3='[
  {"id":"wt-small1","labels":["story:in-flight","lane:small"]},
  {"id":"wt-unclass1","labels":["story:in-flight"]}
]'
LOG_WTQLI_AC3="$(run_capacity 10 "$INFLIGHT_WTQLI_AC3")"

if echo "$LOG_WTQLI_AC3" | grep "gate_resident=0  small=1/5  unclassified_lane=1  big=0/2" >/dev/null; then
  ok "AC3: small=1 unclassified_lane=1 — distinguished, not summed into small=2"
else
  bad "AC3 FAILED: expected 'small=1/5  unclassified_lane=1', got: $(echo "$LOG_WTQLI_AC3" | grep 'In-flight:')"
fi

if echo "$LOG_WTQLI_AC3" | grep -E "Unclassified-lane in-flight: 1 bead.*wt-unclass1" >/dev/null; then
  ok "AC2: unclassified occupant named by id in the warn line (Stale/Dead/Gate-resident pattern)"
else
  bad "AC2 FAILED: unclassified-lane warn line missing or doesn't name wt-unclass1 (got: $(echo "$LOG_WTQLI_AC3" | grep -i unclassified))"
fi

if echo "$LOG_WTQLI_AC3" | grep -E "Unclassified-lane in-flight:.*wt-small1" >/dev/null; then
  bad "AC3 REGRESSION: the explicitly-classified lane:small bead (wt-small1) was wrongly counted as unclassified"
else
  ok "AC3 control: the explicitly-classified lane:small bead is NOT named in the unclassified warn"
fi

# AC5 control: SMALL_SLOTS (the actual dispatch cap arithmetic) must be
# byte-identical to pre-ga-wtqli behavior — an unclassified bead STILL
# consumes a small-lane slot exactly as before; only the LOG breakdown
# changed. 5 small slots, 2 occupants (wt-small1 + wt-unclass1, both count
# against the cap) → 3 free. A behavior-changing "fix" would show 4 free.
if echo "$LOG_WTQLI_AC3" | grep "Available slots: small=3" >/dev/null; then
  ok "AC5: dispatch cap unchanged — unclassified bead still consumes a small slot (3/5 free, not 4/5)"
else
  bad "AC5 FAILED: dispatch behavior changed (expected 'Available slots: small=3', got: $(echo "$LOG_WTQLI_AC3" | grep 'Available slots'))"
fi

# AC4: control invariant — small + big + unclassified_lane must equal the
# live in-flight total minus gate_resident EXACTLY, with no bead evaporating
# or duplicating, on a fixture that exercises all four categories at once.
echo "Scenario ga-wtqli AC4: control invariant holds across gate-resident + big + small + unclassified together"
INFLIGHT_WTQLI_AC4='[
  {"id":"wt4-gate1","labels":["story:in-flight","gate:queued"]},
  {"id":"wt4-gate2","labels":["story:in-flight","gate:reviewing"]},
  {"id":"wt4-big1","labels":["story:in-flight","lane:big"]},
  {"id":"wt4-small1","labels":["story:in-flight","lane:small"]},
  {"id":"wt4-small2","labels":["story:in-flight","lane:small"]},
  {"id":"wt4-unclass1","labels":["story:in-flight"]},
  {"id":"wt4-unclass2","labels":["story:in-flight"]},
  {"id":"wt4-unclass3","labels":["story:in-flight"]}
]'
LOG_WTQLI_AC4="$(run_capacity 10 "$INFLIGHT_WTQLI_AC4")"
INFLIGHT_LINE_AC4="$(echo "$LOG_WTQLI_AC4" | grep 'In-flight:' | head -1)"
LIVE_AC4="$(echo "$INFLIGHT_LINE_AC4" | grep -oE 'live=[0-9]+' | cut -d= -f2)"
GR_AC4="$(echo "$INFLIGHT_LINE_AC4" | grep -oE 'gate_resident=[0-9]+' | cut -d= -f2)"
SMALL_AC4="$(echo "$INFLIGHT_LINE_AC4" | grep -oE 'small=[0-9]+' | cut -d= -f2)"
UNCLASS_AC4="$(echo "$INFLIGHT_LINE_AC4" | grep -oE 'unclassified_lane=[0-9]+' | cut -d= -f2)"
BIG_AC4="$(echo "$INFLIGHT_LINE_AC4" | grep -oE 'big=[0-9]+' | cut -d= -f2)"

if [ "$LIVE_AC4" = "8" ] && [ "$GR_AC4" = "2" ] && [ "$SMALL_AC4" = "2" ] && [ "$UNCLASS_AC4" = "3" ] && [ "$BIG_AC4" = "1" ]; then
  ok "AC4 precondition: fixture read live=8 gate_resident=2 small=2 unclassified_lane=3 big=1 (2 gate + 1 big + 2 small + 3 unclassified)"
else
  bad "AC4 precondition FAILED: got live=$LIVE_AC4 gate_resident=$GR_AC4 small=$SMALL_AC4 unclassified_lane=$UNCLASS_AC4 big=$BIG_AC4 (expected 8/2/2/3/1)"
fi

SUM_AC4=$((SMALL_AC4 + BIG_AC4 + UNCLASS_AC4 + GR_AC4))
if [ "$SUM_AC4" = "$LIVE_AC4" ]; then
  ok "AC4: small($SMALL_AC4) + big($BIG_AC4) + unclassified_lane($UNCLASS_AC4) + gate_resident($GR_AC4) = $SUM_AC4 == live($LIVE_AC4) — no bead evaporated or duplicated"
else
  bad "AC4 FAILED: categories don't partition the live set (small=$SMALL_AC4 big=$BIG_AC4 unclassified_lane=$UNCLASS_AC4 gate_resident=$GR_AC4 sum=$SUM_AC4 != live=$LIVE_AC4)"
fi

has "$DISPATCHER" '_filter_built()'                        "_filter_built helper defined (HOL-block layer 2)"
has "$DISPATCHER" '_beadid_has_open_gate_marker'           "_filter_built consults _beadid_has_open_gate_marker (any-open marker, wa-8y45 leak fix)"
has "$DISPATCHER" '_beadid_has_active_gate_artifact "\$id"' "_filter_built reuses signal-(d) _beadid_has_active_gate_artifact for the needs-fix carve-out"
has "$DISPATCHER" '_beadid_has_open_gate_marker()'         "_beadid_has_open_gate_marker helper defined"
has "$DISPATCHER" '_filter_dispatch_gates | _filter_built' "_filter_built applied in the ctx:ready filter chain"
# The HQ-empty rig FALLBACK scan (RIG_BUGS/RIG_DEBT/RIG_FEATURES) MUST apply the same
# filter chain as WA_RIG_TIER2 — else built beads (wa-huo0d: branch + ready-for-gate, still
# story:approved) and exec:manual bugs (ga-v3o6i) leak in, get picked first by priority, are
# REFUSED by the ownership guard, and head-of-line-block the lane so lower-priority rig work
# (ps-mrfb/ps-joc0) starves. Contiguous (escaped) match so it can't pass on a partial chain.
has "$DISPATCHER" '_filter_exec_manual \| _reconcile_empty_description_signal "\$rig_path" \| _reconcile_text_veto_labels "\$rig_path" \| _filter_candidates \| _filter_dispatch_gates \| _filter_built \| _filter_unblocked "\$rig_path"' \
  "HQ-empty rig FALLBACK applies the full filter chain (exec_manual+dispatch_gates+built) — HOL-block + exec:manual leak fix (ga-qt0mj: chain now also reconciles pilot:text-veto:* between candidates and dispatch-gates; ga-fgdmol: reconcile now sits before candidates, not after)"
# NEVERSTARTED release MUST clear the dead worker's assignee — _filter_candidates requires an
# empty assignee, so a bead released back to story:approved while still carrying its drained
# builder's assignee is INVISIBLE to every candidate query forever (ps-mrfb/ps-joc0 stuck behind
# dead ps-worker-adhoc sessions). The gate-FAIL path unassigns; NEVERSTARTED must too.
# ga-xxtwytk: the clear is no longer a bare `bd assign <id> ""` (bd 1.1.0 refuses it against another actor's in_progress
# claim, bd-98s5c, and the refusal was swallowed after the flight labels were already off): it is _pilot_release_owner, run
# FIRST, and the labels only come off when it returns 0. What it does with each outcome is proven by
# pilot-dispatcher.release-owner.selftest.sh; this line only keeps the wiring from drifting.
has "$DISPATCHER" '_pilot_release_owner "\$_db" "\$_bid" "\$_ns_owner" \|\| continue' \
  "NEVERSTARTED release clears the dead-worker assignee first, and keeps the flight labels if it cannot (ga-mrfb: else _filter_candidates hides the released bead; ga-xxtwytk: bd-98s5c refuses a bare assign)"

# ── Scenario 22h: ownership guard exempts gate:needs-fix from the branch-exists refusal
# A gate-failed bead in the gate-fix loop OWNS its branch crew/*/<bead> from the prior
# attempt; _filter_built is blind to it on CONTAINER rigs (branch is remote-only, not a
# local ref), so it reaches the ownership guard, which would refuse forever (ps-2w5d
# attempt-3 refused every sweep 40+min). The gate cleared the assignee, so there is no
# live owner — signal (a) must be skipped for gate:needs-fix; signal (b) still guards a
# live crew owner. This is HOL-block layer 2b (guard-level), complementing layer 1/2.
echo "Scenario 22h: ownership guard exempts gate:needs-fix from the branch-exists refusal"
# ga-8jxe1: signal (a) now routes through _beadid_branch_signal (which itself calls
# _beadid_matched_crew_branch_ref, and — on an orphan verdict — _ownership_guard_
# flag_orphan_branch) instead of calling _beadid_has_crew_branch directly — extract
# all of them so this eval'd subshell has the REAL functions _ownership_guard_
# should_refuse now depends on (an undefined function here would silently no-op as
# "command not found" → empty capture → indistinguishable from "signal (a) allows",
# which is exactly how this regressed the first time this fix landed).
_OG_FNS="$(awk '/^_beadid_has_crew_branch\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")
$(awk '/^_beadid_matched_crew_branch_ref\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")
$(awk '/^_beadid_branch_signal\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")
$(awk '/^_ownership_guard_flag_orphan_branch\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")
$(awk '/^_ownership_guard_should_refuse\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
[ -n "$_OG_FNS" ] || bad "Scenario 22h: failed to extract one of the 5 target functions from $DISPATCHER — awk markers drifted"
# (1) gate:needs-fix bead WITH a branch → signal (a) suppressed → NOT refused on branch.
OG_FIX="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="ps-2w5d" _DEADWORKER_OK=0
  _ownership_guard_should_refuse "ps-2w5d" '{"labels":["story:approved","gate:needs-fix"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_FIX" in
  *branch:*) bad "ownership guard STILL refuses a gate:needs-fix bead on its own branch (got: '$OG_FIX')" ;;
  *rc=1*)    ok  "ownership guard does NOT refuse a gate:needs-fix bead despite an existing branch (fix)" ;;
  *)         bad "unexpected ownership-guard result for gate:needs-fix (got: '$OG_FIX')" ;;
esac
# (2) control — a non-gate:needs-fix bead WITH a branch → signal (a) STILL refuses (ga-htjni intact).
# ga-8jxe1 AC2: the refusal reason now carries the REAL matched ref (here the test seam's
# default "fix/<bead>-test") instead of a hardcoded "crew/*/<bead>" guess — this assertion
# was updated FOR that fix, not despite it (the old literal string was the AC2 bug itself).
# PILOT_TEST_BRANCH_MERGED_BEADS/PILOT_TEST_ORPHAN_BRANCH_BEADS are defined-but-empty so
# _beadid_branch_signal's merged/orphan checks resolve via their OWN hermetic seams
# (neither lists "wa-built" → falls through to "block") instead of touching real git.
OG_CTL="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="wa-built" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS=""
  _ownership_guard_should_refuse "wa-built" '{"labels":["story:approved"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_CTL" in
  *branch:fix/wa-built-test*) ok "ownership guard STILL refuses a plain branched bead, now with the REAL matched ref (ga-htjni double-dispatch guard intact; ga-8jxe1 AC2 evidence not hardcoded) (got: '$OG_CTL')" ;;
  *) bad "ownership guard no longer refuses a plain branched bead — ga-htjni regression (got: '$OG_CTL')" ;;
esac

# ── Scenario ga-d3eg2: gate:fix-attempt:N alone also exempts signal (a) ─────────
# Bug ga-d3eg2 (measured 2026-08-03, ga-xv78c): the gate:needs-fix carve-out above
# is keyed on a LABEL, and dolt_diff_labels forensics on the live incident proved a
# single commit stripped gate:failed + gate:needs-fix together (root mechanism not
# attributable to any daemon script found in this repo) while gate:fix-attempt:1
# and gate-sha-failed:<sha> survived untouched. With needs-fix gone, signal (a) fell
# through to _beadid_branch_signal, which blocks any unmerged branch until it is
# older than PILOT_ORPHAN_BRANCH_STALE_HOURS (48h default) — refusing the bead on
# EVERY sweep for the rest of that window (measured: ~20h, until a human hand-fixed
# the label). gate:fix-attempt:N is exactly as durable a "this bead is in the
# gate-fix loop" fingerprint as gate:needs-fix (see _ns_label_blocks_release's own
# doc below: both persist "across a bead's ENTIRE redispatch cycle by design") —
# (1)-(2) prove the widened carve-out fires on it alone and stays correctly scoped;
# (3)-(4) prove it does NOT bypass the independent liveness signals (b)/(d), so a
# genuinely-live crew owner or an actively-gating marker still refuses (the bug's
# own AC2/AC3 fixtures — must not trade the deadlock for the ga-htjni double-dispatch
# it was designed to prevent); (5) proves the glob match survives the documented
# multi-fix-attempt-label residue shape (a different hazard class than the
# sed-substitution bug _ns_label_blocks_release's own doc warns about).
echo "Scenario ga-d3eg2: ownership guard exempts gate:fix-attempt:N (needs-fix ABSENT) from the branch-exists refusal"

# (1) gate:fix-attempt:1 alone (no gate:needs-fix) + branch → signal (a) suppressed → NOT refused.
OG_D3EG2_1="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="ga-d3eg2-fa" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS=""
  _ownership_guard_should_refuse "ga-d3eg2-fa" '{"labels":["story:approved","gate:fix-attempt:1"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_D3EG2_1" in
  *branch:*) bad "ga-d3eg2(1): ownership guard STILL refuses a gate:fix-attempt:N bead (needs-fix ABSENT) on its own branch (got: '$OG_D3EG2_1') — the exact ga-xv78c deadlock shape: needs-fix stripped, fix-attempt survives, guard still blocks every sweep" ;;
  *rc=1*)    ok  "ga-d3eg2(1): ownership guard does NOT refuse a gate:fix-attempt:N bead despite needs-fix being absent (fix — measured ga-xv78c shape)" ;;
  *)         bad "ga-d3eg2(1): unexpected ownership-guard result for gate:fix-attempt:N-only bead (got: '$OG_D3EG2_1')" ;;
esac

# (2) control — bare gate:queued, NO fix-attempt, NO needs-fix (never proven through a
# gate FAIL) → STILL refuses. Proves the widened carve-out did not become "any gate:*
# label" or "no live claim generically" — that would reopen the ga-6jqr/ga-htjni
# push-then-metadata-lag double-dispatch race (a branch pushed moments ago, assignee
# not yet set — see Scenario ga-8jxe1(a3) below, same protection, same shape).
OG_D3EG2_2="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="ga-d3eg2-qonly" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS=""
  _ownership_guard_should_refuse "ga-d3eg2-qonly" '{"labels":["story:approved","gate:queued"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_D3EG2_2" in
  *branch:fix/ga-d3eg2-qonly-test*) ok "ga-d3eg2(2) control: a bare gate:queued bead (no fix-attempt, no needs-fix) STILL refuses on branch — carve-out correctly scoped, push-lag protection not weakened (got: '$OG_D3EG2_2')" ;;
  *) bad "ga-d3eg2(2) control: carve-out over-widened — a bare gate:queued bead with no gate-FAIL history was wrongly allowed (got: '$OG_D3EG2_2') — this would reopen the ga-6jqr/ga-htjni push-then-metadata-lag race" ;;
esac

# (3)-(4) need signal (d) live (not stubbed away), so extract it fresh alongside the
# real guard rather than reusing _OG_FNS (which only carries the branch-signal chain).
# ga-xohllv: same missing branch-signal chain as _OG_FN above.
_OG_D3EG2_FN="$(awk '/^_ownership_guard_should_refuse\(\)/{f=1} /^_beadid_matched_crew_branch_ref\(\)/{f=1} /^_beadid_branch_signal\(\)/{f=1} f{print} f&&/^}$/{f=0}' "$DISPATCHER")"
_GATE_D3EG2_FN="$(awk '/^_beadid_has_active_gate_artifact\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
[ -n "$_OG_D3EG2_FN" ] && [ -n "$_GATE_D3EG2_FN" ] \
  || bad "ga-d3eg2: failed to extract _ownership_guard_should_refuse/_beadid_has_active_gate_artifact from $DISPATCHER — awk markers drifted"

# (3) Fixture 2 (ga-d3eg2 AC): gate:fix-attempt:1 present, but a FRESH read shows a
# LIVE named-crew owner → signal (b) still refuses. Proves the carve-out (which also
# forces _has_pilot_fp=1, skipping signal (c)'s checks) does not bypass (b), which is
# unconditional — "must continue refusing (don't trade deadlock for double-dispatch,
# the ga-htjni original bug)" per the bug's own acceptance criteria.
OG_D3EG2_3="$(
  eval "$_OG_D3EG2_FN"; eval "$_GATE_D3EG2_FN"
  SELF_BEAD_ID=""; _DEADWORKER_OK=1
  bd() { [[ "$*" == *" show "* ]] && printf '%s' '{"id":"ga-d3eg2-live","assignee":"peter-wa-live123","status":"in_progress","labels":["gate:fix-attempt:1"],"metadata":{}}' || :; }
  _beadid_has_crew_branch()               { return 1; }   # not under test here
  _beadid_branch_signal()                 { return 1; }   # not under test here (carve-out skips it anyway)
  _beadid_mentioned_in_attached_session() { return 1; }   # isolate (e)
  _beadid_has_active_gate_artifact()      { return 1; }   # isolate (d)
  _session_is_live() { [ "$1" = "peter-wa-live123" ]; }
  _session_is_active_owner() { [ "$1" = "peter-wa-live123" ]; }   # ga-46wq5: signal (b) now calls this
  _ownership_guard_should_refuse "ga-d3eg2-live" '{"labels":["gate:fix-attempt:1"],"assignee":""}' "ignored-db"
)"
case "$OG_D3EG2_3" in
  owner:peter-wa-live123) ok "ga-d3eg2(3): a gate:fix-attempt:N bead with a LIVE external crew owner is STILL refused (Fixture 2 preserved — got: '$OG_D3EG2_3')" ;;
  *) bad "ga-d3eg2(3): gate:fix-attempt:N carve-out leaked past signal (b) — a live crew owner was NOT refused (got: '$OG_D3EG2_3') — reopens ga-htjni double-dispatch" ;;
esac

# (4) Fixture 3 (ga-d3eg2 AC): gate:fix-attempt:1 present, AND an active gate
# marker/run IS gating the branch RIGHT NOW → signal (d) still refuses (it runs
# unconditionally, independent of the case-statement carve-out above it).
OG_D3EG2_4="$(
  eval "$_OG_D3EG2_FN"; eval "$_GATE_D3EG2_FN"
  SELF_BEAD_ID=""; _DEADWORKER_OK=1
  bd() { [[ "$*" == *" show "* ]] && printf '%s' '{"id":"ga-d3eg2-gating","assignee":"","status":"open","labels":["gate:fix-attempt:1"],"metadata":{}}' || :; }
  _beadid_has_crew_branch()               { return 1; }
  _beadid_branch_signal()                 { return 1; }
  _beadid_mentioned_in_attached_session() { return 1; }
  _beadid_has_active_gate_artifact()      { return 0; }   # ACTIVE marker/run — under test
  _session_is_live()                      { return 1; }
  _session_is_active_owner()              { return 1; }   # ga-46wq5: signal (b) now calls this (unreachable here — assignee is empty, (b) early-returns first — kept for symmetry)
  _ownership_guard_should_refuse "ga-d3eg2-gating" '{"labels":["gate:fix-attempt:1"],"assignee":""}' "ignored-db"
)"
[ "$OG_D3EG2_4" = "gating:active" ] \
  && ok "ga-d3eg2(4): a gate:fix-attempt:N bead with an ACTIVE gate marker/run is STILL refused (Fixture 3 preserved — got: '$OG_D3EG2_4')" \
  || bad "ga-d3eg2(4): gate:fix-attempt:N carve-out leaked past signal (d) — an active gate artifact was NOT refused (got: '$OG_D3EG2_4') — reopens the wa-0hnsi gate-handoff race"

# (5) TWO coexisting gate:fix-attempt:N labels (documented transient residue — see
# _ns_label_blocks_release's doc: "a transient Dolt hiccup ... leaves the stale label
# behind"). A case/glob presence match has none of the adjacent-delimiter-consumption
# hazard that sed-substitution removal has (a DIFFERENT operation) — confirm directly
# rather than assume.
OG_D3EG2_5="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="ga-d3eg2-multi" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS=""
  _ownership_guard_should_refuse "ga-d3eg2-multi" '{"labels":["story:approved","gate:fix-attempt:1","gate:fix-attempt:2"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_D3EG2_5" in
  *branch:*) bad "ga-d3eg2(5): TWO coexisting gate:fix-attempt:N labels (documented transient-residue shape) broke the carve-out match (got: '$OG_D3EG2_5')" ;;
  *rc=1*)    ok  "ga-d3eg2(5): carve-out match is robust to two coexisting gate:fix-attempt:N labels (glob match, not the sed-substitution hazard class)" ;;
  *)         bad "ga-d3eg2(5): unexpected result with two fix-attempt labels (got: '$OG_D3EG2_5')" ;;
esac

# Structural drift-guard: the widened pattern itself is present in source.
if grep -qF '*,gate:needs-fix,*|*,gate:fix-attempt:*,*)' "$DISPATCHER"; then
  ok "ga-d3eg2: dispatcher source carries the widened gate:fix-attempt:N carve-out pattern (drift-guard)"
else
  bad "ga-d3eg2: widened carve-out pattern not found in dispatcher source — drifted or reverted"
fi

# ── Scenario ga-8jxe1: branch-exists ≠ in-flight (AC1/AC3) ──────────────────────
# Bug ga-8jxe1: signal (a) treated ANY matched crew/fix branch as a permanent
# in-flight signal. Two real cases (fix/ga-opyus-…, fix/ga-50m2-…) were ABANDONED
# builds — unmerged, 3 and 12 days idle, bead unassigned, no live session — yet
# vetoed every sweep forever (branch exists → veto → nobody works it → branch
# still exists → veto…), because the reclaim paths the old code comment pointed
# to only examine story:in-flight beads, and a ready/unassigned candidate with a
# stray old branch is outside their domain. _beadid_branch_signal now classifies
# a matched branch as merged / orphan / block instead of an unconditional "block".
echo "Scenario ga-8jxe1-a: ownership guard classifies merged/orphan/recent branches instead of blanket-refusing (hermetic seams)"
_ownership_guard_repos() { :; }   # unused in this block — every case short-circuits via test seams before reaching it

# (a1) MERGED branch → AC1a: build already shipped, NOT an in-flight signal → allow.
OG_MERGED="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="gj8-merged" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="gj8-merged"
  _ownership_guard_should_refuse "gj8-merged" '{"labels":["story:approved"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_MERGED" in
  rc=1) ok "ga-8jxe1(a1) AC1a: an already-MERGED branch does NOT block dispatch (got: '$OG_MERGED')" ;;
  *)    bad "ga-8jxe1(a1) AC1a: merged branch wrongly still refused (got: '$OG_MERGED') — merge-base check not wired" ;;
esac

# (a2) ORPHAN branch (unmerged, stale, unassigned) → AC1b: not refused, AND AC3:
# flagged (pilot:orphan-branch label + explanatory comment) for a separate triage
# pass — never silent, never auto-resolved, never touches the branch itself.
# ga-32k0r78: both `bd show` stubs below answer with the row's id. Since ga-uqjepsu a row without one reads as
# "no answer" and nothing is written — AC3 went red, and the idempotency case passed without reading the label.
OG_ORPHAN_BD_LOG="$WORK/ga8jxe1-orphan-bd-calls.log"
: > "$OG_ORPHAN_BD_LOG"
OG_ORPHAN="$( eval "$_OG_FNS"
  bd() { printf '%s\n' "$*" >> "$OG_ORPHAN_BD_LOG"; [[ "$*" == *" show "* ]] && echo '{"id":"gj8-orphan","labels":[]}'; :; }
  export PILOT_TEST_CREW_BRANCH_BEADS="gj8-orphan" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS="gj8-orphan"
  _ownership_guard_should_refuse "gj8-orphan" '{"labels":["story:approved"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_ORPHAN" in
  rc=1) ok "ga-8jxe1(a2) AC1b: a stale+unassigned orphan branch does NOT block dispatch forever (got: '$OG_ORPHAN')" ;;
  *)    bad "ga-8jxe1(a2) AC1b: orphan branch still unconditionally refused (got: '$OG_ORPHAN') — the exact ga-opyus/ga-50m2 deadlock is back" ;;
esac
if grep -q "label add gj8-orphan pilot:orphan-branch" "$OG_ORPHAN_BD_LOG"; then
  ok "ga-8jxe1(a2) AC3: orphan branch labeled pilot:orphan-branch (queryable triage path exists)"
else
  bad "ga-8jxe1(a2) AC3: orphan branch NOT labeled — lifting the veto with no durable trace would just be a QUIETER silent deadlock"
fi
if grep -q "comment gj8-orphan" "$OG_ORPHAN_BD_LOG"; then
  ok "ga-8jxe1(a2) AC3: orphan branch got an explanatory comment (evidence + next-step for the triage pass)"
else
  bad "ga-8jxe1(a2) AC3: orphan branch flagged but no comment — no evidence trail for whoever triages it"
fi
if grep -qE "label (remove|delete)|branch -[dD]|push .*(:|--delete)" "$OG_ORPHAN_BD_LOG"; then
  bad "ga-8jxe1(a2) AC3: flagging touched/deleted something beyond the label+comment — the bug explicitly forbids ever deleting the branch"
else
  ok "ga-8jxe1(a2) AC3: flagging is purely additive — branch and other labels left untouched"
fi

# (a2-idempotent) A SECOND detection of the SAME already-flagged orphan must NOT
# re-comment (idempotent — a sweep runs every few minutes; without this a
# perpetual orphan would spam comments forever).
OG_ORPHAN_BD_LOG2="$WORK/ga8jxe1-orphan-bd-calls-2.log"
: > "$OG_ORPHAN_BD_LOG2"
OG_ORPHAN2="$( eval "$_OG_FNS"
  bd() { printf '%s\n' "$*" >> "$OG_ORPHAN_BD_LOG2"; [[ "$*" == *" show "* ]] && echo '{"id":"gj8-orphan2","labels":["pilot:orphan-branch"]}'; :; }
  export PILOT_TEST_CREW_BRANCH_BEADS="gj8-orphan2" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS="gj8-orphan2"
  _ownership_guard_should_refuse "gj8-orphan2" '{"labels":["story:approved"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
[ "$OG_ORPHAN2" = "rc=1" ] || bad "ga-8jxe1(a2-idempotent): re-detecting an already-flagged orphan changed the refuse verdict (got: '$OG_ORPHAN2')"
if grep -q "comment gj8-orphan2" "$OG_ORPHAN_BD_LOG2"; then
  bad "ga-8jxe1(a2-idempotent): AC3 flagging re-commented on an ALREADY-flagged orphan — would spam the bead every sweep"
else
  ok "ga-8jxe1(a2-idempotent): AC3 flagging is idempotent — an already-labeled orphan is not re-commented"
fi

# (a3) RECENT unmerged branch, NO assignee → preserves "branch recente… continua
# vetando": staleness (not just liveness) gates the orphan exemption, so a build
# that pushed moments ago and hasn't updated the bead's assignee YET still blocks
# a competing dispatch (the exact lag ga-6jqr/ga-htjni protect against).
OG_RECENT="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="gj8-recent" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS=""
  _ownership_guard_should_refuse "gj8-recent" '{"labels":["story:approved"]}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_RECENT" in
  *branch:fix/gj8-recent-test*) ok "ga-8jxe1(a3): a RECENT unmerged branch (not stale) STILL refuses despite no live owner yet — ga-6jqr/ga-htjni push-then-metadata-lag protection intact (got: '$OG_RECENT')" ;;
  *) bad "ga-8jxe1(a3): recent unmerged branch no longer refused (got: '$OG_RECENT') — would allow a double-dispatch race right after a legitimate push" ;;
esac

# (a4) UNMERGED branch WITH a snapshot assignee → the orphan exemption's defensive
# assignee re-check must short-circuit to "block" even if the staleness seam alone
# would have said orphan (defense in depth — the candidate query already
# guarantees empty assignee, but this proves the guard doesn't blindly trust that).
OG_ASSIGNED="$( bd() { echo ""; }; eval "$_OG_FNS"
  export PILOT_TEST_CREW_BRANCH_BEADS="gj8-assigned" _DEADWORKER_OK=0 \
         PILOT_TEST_BRANCH_MERGED_BEADS="" PILOT_TEST_ORPHAN_BRANCH_BEADS="gj8-assigned"
  _ownership_guard_should_refuse "gj8-assigned" '{"labels":["story:approved"],"assignee":"someone"}' "/nonexistent" 2>/dev/null
  printf 'rc=%s' "$?" )"
case "$OG_ASSIGNED" in
  *branch:fix/gj8-assigned-test*) ok "ga-8jxe1(a4): an unmerged branch on a bead with a snapshot assignee STILL refuses even though the orphan-staleness seam says stale (got: '$OG_ASSIGNED')" ;;
  *) bad "ga-8jxe1(a4): assigned bead's branch wrongly treated as orphan (got: '$OG_ASSIGNED') — defensive assignee check not wired" ;;
esac

unset -f _ownership_guard_repos 2>/dev/null || true

# ── Scenario ga-8jxe1-b: REAL git merge-base + staleness math (not just seams) ──
# Mirrors ga-6jqr site 3's rigor: PILOT_TEST_* seams are explicitly left UNSET so
# the ACTUAL `git merge-base --is-ancestor` / `git log --format=%ct` calls run —
# every scenario above bypasses exactly the git-plumbing code this bug's staleness
# math lives in, so a hermetic-only suite could stay green through a regression
# in the real predicate (e.g. an inverted --is-ancestor, or %ct vs %at drift).
echo "Scenario ga-8jxe1-b: REAL git merge-base + staleness math against real commits/timestamps"
GJ8_BARE="$WORK/gj8-bare.git"
GJ8_REPO="$WORK/gj8-repo"
rm -rf "$GJ8_BARE" "$GJ8_REPO"
git init -q --bare "$GJ8_BARE"
mkdir -p "$GJ8_REPO"
git init -q "$GJ8_REPO"
git -C "$GJ8_REPO" config user.email "selftest@example.com"
git -C "$GJ8_REPO" config user.name "selftest"
git -C "$GJ8_REPO" commit -q --allow-empty -m init
git -C "$GJ8_REPO" remote add origin "$GJ8_BARE"
git -C "$GJ8_REPO" push -q origin HEAD:refs/heads/main
git -C "$GJ8_REPO" fetch -q origin   # populate refs/remotes/origin/main for merge-base

# Fixture 1: MERGED — a real delivery: a commit of its own that names the bead, fast-forwarded into main. (Until ga-qcrgi9k this was
# "branched at the current main tip, never diverged" — a branch with NO commit, which is not a delivery: see fixture 1b.)
git -C "$GJ8_REPO" checkout -q -b "fix/gj8-merged-slug"
echo "delivered" > "$GJ8_REPO/delivered.txt"
git -C "$GJ8_REPO" add delivered.txt
git -C "$GJ8_REPO" commit -q -m "fix(gj8-merged): delivered work"
git -C "$GJ8_REPO" checkout -q main
git -C "$GJ8_REPO" merge -q --ff-only "fix/gj8-merged-slug"
git -C "$GJ8_REPO" push -q origin HEAD:refs/heads/main
git -C "$GJ8_REPO" fetch -q origin

# Fixture 1b: EMPTY (ga-qcrgi9k) — branched at the current main tip, never committed to (a builder died right after creating it).
git -C "$GJ8_REPO" branch "fix/gj8-empty-slug" HEAD

# Fixture 2: OLD unmerged — 1 new commit, timestamp backdated 10 days (the field
# _beadid_branch_signal actually reads, via `git log --format=%ct`, not the
# branch ref's own mtime on disk).
git -C "$GJ8_REPO" checkout -q -b "fix/gj8-old-slug"
echo "old work" > "$GJ8_REPO/old.txt"
git -C "$GJ8_REPO" add old.txt
GJ8_OLD_DATE="$(( $(date +%s) - (10*86400) ))"
GIT_AUTHOR_DATE="@$GJ8_OLD_DATE" GIT_COMMITTER_DATE="@$GJ8_OLD_DATE" \
  git -C "$GJ8_REPO" commit -q -m "old unmerged work"
git -C "$GJ8_REPO" checkout -q main

# Fixture 3: RECENT unmerged — 1 new commit, current timestamp.
git -C "$GJ8_REPO" checkout -q -b "fix/gj8-new-slug"
echo "new work" > "$GJ8_REPO/new.txt"
git -C "$GJ8_REPO" add new.txt
git -C "$GJ8_REPO" commit -q -m "recent unmerged work"
git -C "$GJ8_REPO" checkout -q main

_GJ8_MATCHED_FN="$(awk '/^_beadid_matched_crew_branch_ref\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_GJ8_SIGNAL_FN="$(awk '/^_beadid_branch_signal\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
[ -n "$_GJ8_MATCHED_FN" ] && [ -n "$_GJ8_SIGNAL_FN" ] \
  || bad "ga-8jxe1-b: failed to extract _beadid_matched_crew_branch_ref/_beadid_branch_signal from $DISPATCHER — awk markers drifted"

GJ8_R_MERGED="$(
  unset PILOT_TEST_CREW_BRANCH_BEADS PILOT_TEST_BRANCH_MERGED_BEADS PILOT_TEST_ORPHAN_BRANCH_BEADS
  _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ8_REPO"; printf '%s' "$GJ8_REPO"; }
  eval "$_GJ8_MATCHED_FN"; eval "$_GJ8_SIGNAL_FN"
  _beadid_branch_signal "gj8-merged" '{}'
)"
case "$GJ8_R_MERGED" in
  merged*) ok "ga-8jxe1-b: REAL merge-base correctly classifies an already-merged branch as 'merged' (got: '$GJ8_R_MERGED')" ;;
  *) bad "ga-8jxe1-b: REAL merge-base check failed to classify a merged branch (got: '$GJ8_R_MERGED') — AC1a git predicate broken" ;;
esac

GJ8_R_EMPTY="$(
  unset PILOT_TEST_CREW_BRANCH_BEADS PILOT_TEST_BRANCH_MERGED_BEADS PILOT_TEST_ORPHAN_BRANCH_BEADS
  _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ8_REPO"; printf '%s' "$GJ8_REPO"; }
  eval "$_GJ8_MATCHED_FN"; eval "$_GJ8_SIGNAL_FN"
  _beadid_branch_signal "gj8-empty" '{}'
)"
case "$GJ8_R_EMPTY" in
  empty*) ok "ga-qcrgi9k: a branch with no commit of its own (tip in origin/main, no commit there names the bead) is 'empty', not 'merged' (got: '$GJ8_R_EMPTY')" ;;
  *) bad "ga-qcrgi9k: a never-committed branch was not classified 'empty' (got: '$GJ8_R_EMPTY') — it would still be vetoed as 'built' forever" ;;
esac

GJ8_R_OLD="$(
  unset PILOT_TEST_CREW_BRANCH_BEADS PILOT_TEST_BRANCH_MERGED_BEADS PILOT_TEST_ORPHAN_BRANCH_BEADS
  _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ8_REPO"; printf '%s' "$GJ8_REPO"; }
  eval "$_GJ8_MATCHED_FN"; eval "$_GJ8_SIGNAL_FN"
  PILOT_ORPHAN_BRANCH_STALE_HOURS=48 _beadid_branch_signal "gj8-old" '{}'
)"
case "$GJ8_R_OLD" in
  orphan*) ok "ga-8jxe1-b: REAL staleness math (10-day-old commit vs. a 48h threshold) correctly classifies as 'orphan' (got: '$GJ8_R_OLD')" ;;
  *) bad "ga-8jxe1-b: a 10-day-old unmerged branch NOT classified as orphan (got: '$GJ8_R_OLD') — AC1b staleness math broken (this is the exact ga-opyus/ga-50m2 shape: 3 and 12 days idle)" ;;
esac

GJ8_R_NEW="$(
  unset PILOT_TEST_CREW_BRANCH_BEADS PILOT_TEST_BRANCH_MERGED_BEADS PILOT_TEST_ORPHAN_BRANCH_BEADS
  _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ8_REPO"; printf '%s' "$GJ8_REPO"; }
  eval "$_GJ8_MATCHED_FN"; eval "$_GJ8_SIGNAL_FN"
  PILOT_ORPHAN_BRANCH_STALE_HOURS=48 _beadid_branch_signal "gj8-new" '{}'
)"
case "$GJ8_R_NEW" in
  block*) ok "ga-8jxe1-b: REAL staleness math correctly PRESERVES the veto for a just-pushed unmerged branch (got: '$GJ8_R_NEW')" ;;
  *) bad "ga-8jxe1-b: a fresh unmerged branch was NOT preserved as 'block' (got: '$GJ8_R_NEW') — would regress the ga-6jqr/ga-htjni double-dispatch protection" ;;
esac

# ── Scenario ga-rcees: _filter_built consults _beadid_branch_signal, orphan survives ──
# ga-rcees: _filter_built's OWN branch-consultation used to treat "ref matched" as an
# unconditional veto, so a bead with an orphan branch never survived to reach
# _ownership_guard_should_refuse — the ONLY place ga-8jxe1's classifier was wired in.
# ga-8jxe1's classifier could never fire for its primary case (wa-juety: 6 days idle,
# never got pilot:orphan-branch). Reuses the GJ8_REPO fixture above (still live, cleanup
# is after this block): gj8-merged/gj8-old/gj8-new already have real branches with real
# merge-base/timestamp shapes; gj8-fresh has none.
echo "Scenario ga-rcees: _filter_built no longer vetoes forever on an orphan branch"
_FBO_FN="$(awk '
    /^_beadid_has_active_gate_artifact\(\)/{f=1}
    /^_beadid_has_open_gate_marker\(\)/{f=1}
    /^_beadid_matched_crew_branch_ref\(\)/{f=1}
    /^_beadid_branch_signal\(\)/{f=1}
    /^_ownership_guard_flag_orphan_branch\(\)/{f=1}
    /^_filter_built\(\)/{f=1}
    f{print}
    f&&/^}$/{f=0}
  ' "$DISPATCHER")"
[ -n "$_FBO_FN" ] || bad "ga-rcees: failed to extract _filter_built + branch-signal chain from $DISPATCHER — awk markers drifted"

FBO_OUT="$(
  unset PILOT_TEST_BRANCH_BEADS PILOT_TEST_CREW_BRANCH_BEADS PILOT_TEST_BRANCH_MERGED_BEADS PILOT_TEST_ORPHAN_BRANCH_BEADS
  export PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS="" PILOT_TEST_NOOP_ORPHAN_FLAG=1 PILOT_ORPHAN_BRANCH_STALE_HOURS=48
  _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ8_REPO"; printf '%s' "$GJ8_REPO"; }
  eval "$_FBO_FN"
  printf '%s' '[{"id":"gj8-old"},{"id":"gj8-new"},{"id":"gj8-merged"},{"id":"gj8-fresh"}]' \
    | _filter_built 2>/dev/null | jq -rc '[.[].id]' 2>/dev/null
)"
[ "$FBO_OUT" = '["gj8-old","gj8-fresh"]' ] \
  && ok "ga-rcees: orphan branch (gj8-old, real 10-day-stale unmerged commit) SURVIVES _filter_built; fresh candidate unaffected (got: '$FBO_OUT')" \
  || bad "ga-rcees: _filter_built orphan carve-out broken — expected '[\"gj8-old\",\"gj8-fresh\"]', got '$FBO_OUT'"

case ",$FBO_OUT," in
  *gj8-new*) bad "ga-rcees: _filter_built REGRESSION — a recent/non-stale unmerged branch (gj8-new) must still be vetoed (got: '$FBO_OUT')" ;;
  *) ok "ga-rcees: recent unmerged branch (gj8-new) still vetoed — ga-6jqr/ga-htjni double-dispatch protection preserved" ;;
esac
case ",$FBO_OUT," in
  *gj8-merged*) bad "ga-rcees: _filter_built out-of-scope regression — a MERGED branch (gj8-merged) must still be vetoed by this deliberately narrow fix (got: '$FBO_OUT')" ;;
  *) ok "ga-rcees: merged branch (gj8-merged) still vetoed — fix is deliberately scoped to 'orphan' only" ;;
esac

has "$DISPATCHER" '_beadid_branch_signal "\$id" "\$_bf_json"' \
  "ga-rcees: _filter_built's branch-consultation wired to _beadid_branch_signal (drift-guard)"

rm -rf "$GJ8_BARE" "$GJ8_REPO"

# ── Scenario ga-8jxe1: drift-guard — AC1-AC4 landmarks wired into live dispatcher ─
has "$DISPATCHER" 'PILOT_ORPHAN_BRANCH_STALE_HOURS'      "ga-8jxe1 AC1b: staleness threshold knob wired"
has "$DISPATCHER" '_beadid_branch_signal'                "ga-8jxe1: branch-signal classifier wired into signal (a)"
has "$DISPATCHER" 'merge-base --is-ancestor'             "ga-8jxe1 AC1a: merge-base ancestry check present"
has "$DISPATCHER" '_ownership_guard_flag_orphan_branch'  "ga-8jxe1 AC3: orphan-flagging reclaim path wired"
has "$DISPATCHER" 'pilot:orphan-branch'                  "ga-8jxe1 AC3: durable triage label wired"
has "$DISPATCHER" 'OWNERSHIP_GUARD_VETO_COUNT'           "ga-8jxe1 AC4: sweep-wide veto counter wired"

# ── Scenario 22e: gate (e) — suspended crews are excluded (unit + structural) ───
echo "Scenario 22e: gate (e) — _crew_is_suspended excludes a suspended crew, keeps an active one"
# Behavioral unit test: extract the two real helper fns and exercise them through the
# PILOT_SUSPENDED_CREWS_OVERRIDE seam (no gc dependency). Proves the membership logic.
_SUSP_FNS="$(awk '/_PILOT_SUSPENDED_CREWS=""/{p=1} p{print} /_crew_is_suspended\(\)/{c=1} c&&/^}$/{exit}' "$DISPATCHER")"
SUSP_RESULT="$(
  eval "$_SUSP_FNS"
  export PILOT_SUSPENDED_CREWS_OVERRIDE="digo-wa gastown.boot"
  if _crew_is_suspended digo-wa; then printf 'digo=excluded '; else printf 'digo=KEPT '; fi
  if _crew_is_suspended thies-wa; then printf 'thies=EXCLUDED'; else printf 'thies=active'; fi
)"
if [ "$SUSP_RESULT" = "digo=excluded thies=active" ]; then
  ok "gate (e): suspended digo-wa excluded, active thies-wa kept (real helper logic)"
else
  bad "gate (e): _crew_is_suspended logic wrong (got: '$SUSP_RESULT')"
fi
has "$DISPATCHER" '_crew_is_suspended()'                 "_crew_is_suspended gate (e) helper defined"
has "$DISPATCHER" '_crew_is_suspended "\$crew" && continue' "suspended-crew skip wired into pick_pool_builder"

# ga-3g2rjo: peter-wa must NEVER be dispatchable, independent of the suspended
# list -- Athos's explicit "Garanto que ele não pega bead nenhuma" guarantee,
# which used to ride entirely on agent.toml's suspended=true (removed by this
# same bead to allow on-demand interactive access). Prove _crew_is_suspended
# treats peter-wa as excluded even when the override list does NOT mention him
# at all -- this is the actual regression this bead exists to prevent, and it
# fails against the pre-fix function (peter-wa was dispatchable whenever he
# wasn't separately suspended).
PETER_RESULT="$(
  eval "$_SUSP_FNS"
  export PILOT_SUSPENDED_CREWS_OVERRIDE="digo-wa gastown.boot"
  if _crew_is_suspended peter-wa; then printf 'peter=excluded'; else printf 'peter=DISPATCHABLE'; fi
)"
if [ "$PETER_RESULT" = "peter=excluded" ]; then
  ok "ga-3g2rjo: peter-wa is ALWAYS excluded from dispatch, even absent from the suspended override list"
else
  bad "ga-3g2rjo (REGRESSION): peter-wa is dispatchable when not explicitly suspended -- the never-gets-a-bead guarantee is broken (got: '$PETER_RESULT')"
fi

# ── Scenario 22e2: per-crew in-flight CAP — an overloaded crew is skipped (load-balance)
echo "Scenario 22e2: per-crew in-flight cap — crew at/over the cap is capped, light crew is not"
_CAP_FNS="$(awk '/^PILOT_MAX_INFLIGHT_PER_CREW=/{p=1} p{print} /_crew_at_inflight_cap\(\)/{c=1} c&&/^}$/{exit}' "$DISPATCHER")"
CAP_RESULT="$(
  eval "$_CAP_FNS"
  export PILOT_TEST_INFLIGHT_COUNTS="mila-wa:5 oracle-wa:1"
  export PILOT_INFLIGHT_RIG_OVERRIDE="/tmp/dummy-rig"   # non-empty rig context (not fail-open)
  PILOT_MAX_INFLIGHT_PER_CREW=3
  if _crew_at_inflight_cap mila-wa;   then printf 'mila=capped ';  else printf 'mila=OK ';  fi
  if _crew_at_inflight_cap oracle-wa; then printf 'oracle=CAPPED'; else printf 'oracle=ok'; fi
)"
if [ "$CAP_RESULT" = "mila=capped oracle=ok" ]; then
  ok "per-crew cap: mila-wa (5≥3) capped, oracle-wa (1<3) not (real helper logic)"
else
  bad "per-crew cap logic wrong (got: '$CAP_RESULT')"
fi
CAP_OFF="$(
  eval "$_CAP_FNS"
  export PILOT_TEST_INFLIGHT_COUNTS="mila-wa:99"; export PILOT_INFLIGHT_RIG_OVERRIDE="/tmp/x"
  PILOT_MAX_INFLIGHT_PER_CREW=0
  _crew_at_inflight_cap mila-wa && echo "CAPPED" || echo "uncapped"
)"
[ "$CAP_OFF" = "uncapped" ] && ok "PILOT_MAX_INFLIGHT_PER_CREW=0 disables the cap" || bad "cap fired while disabled (got: $CAP_OFF)"
has "$DISPATCHER" '_crew_at_inflight_cap()'                   "_crew_at_inflight_cap helper defined"
has "$DISPATCHER" '_crew_at_inflight_cap "\$crew" && continue' "in-flight cap wired into pick_pool_builder rotation"

# ── Scenario 22f: gate (f) — rig-native dedup re-check before assign (structural) ─
echo "Scenario 22f: gate (f) — rig-native dispatch re-checks the live assignee before assigning (dedup)"
has "$DISPATCHER" 'rig_dedup_skip'  "gate (f) dedup-skip result code present"
# The dedup re-reads the CURRENT assignee from the rig DB right before assigning.
_dedup_block="$(awk '/RIG-NATIVE dispatch \(ga-mfeip\)/{f=1} f{print} /rig_native_ok/{if(f)exit}' "$DISPATCHER")"
if printf '%s' "$_dedup_block" | grep 'bd -C "\$STORY_BEAD_CITY" show "\$STORY_ID"' >/dev/null \
   && printf '%s' "$_dedup_block" | grep '_cur_asg.*!=.*_SLING_TARGET' >/dev/null; then
  ok "gate (f): fresh assignee re-read + mismatch-skip wired before the rig-native assign (_SLING_TARGET)"
else
  bad "gate (f): dedup re-check missing from the rig-native dispatch path"
fi

# ── Scenario 22g (wa-vtvcc): rig-native crew assign grants a lease via heartbeat ─
# `--assignee ... --status in_progress` alone (the rig-native assign just above)
# sets the fields but grants NO lease — lease_expires_at stays null forever
# (confirmed live against a real non-ephemeral bead). A null lease is never
# reclaimable by `bd reclaim` / pilot-manual-reclaim.sh (both only reap EXPIRED
# leases), so a crew-dispatched bead whose owner session dies is stuck exactly
# like wa-5zt7b/wa-rrkfm/wa-tvmky (oracle-wa assigned, no live session, manual
# reclaim silently no-op'd — the wa-vtvcc incident). `--claim` can't replace the
# assign above: it unconditionally refuses to reassign over a *different* live
# holder, even with --force (confirmed live), which would break gate (f)'s own
# stale-owner override immediately above. Fix: a best-effort
# `bd heartbeat --actor "$_SLING_TARGET"` right after the assign succeeds — `bd
# heartbeat` INITIALIZES a lease from null on a bead the actor already holds
# (confirmed live), matching how the dog dispatch path already self-heals its
# own lease via mol-do-work.toml (ga-z93p0) after its own lease-less `bd assign`.
echo "Scenario 22g: rig-native crew assign is followed by a lease-granting heartbeat (wa-vtvcc)"
if printf '%s' "$_dedup_block" | grep -E 'bd -C "\$STORY_BEAD_CITY" heartbeat "\$STORY_ID" --actor "\$_SLING_TARGET"' >/dev/null; then
  ok "wa-vtvcc: heartbeat --actor \"\$_SLING_TARGET\" wired after the rig-native assign (grants the lease bd reclaim needs)"
else
  bad "wa-vtvcc REGRESSION: no heartbeat call after the rig-native assign — a crew-dispatched bead's lease_expires_at stays null forever, and bd reclaim/pilot-manual-reclaim.sh can never recover it from a dead owner"
fi
# The heartbeat must be a NON-FATAL follow-up (never gate the dispatch outcome
# on it) — the assign above already succeeded and is the load-bearing half; a
# missing lease should only revert to today's behavior, not fail the dispatch.
if printf '%s' "$_dedup_block" | grep -E 'heartbeat "\$STORY_ID" --actor "\$_SLING_TARGET" -q 2>/dev/null \|\| true' >/dev/null; then
  ok "wa-vtvcc: the heartbeat follow-up is best-effort (|| true) — cannot fail the dispatch"
else
  bad "wa-vtvcc REGRESSION: the heartbeat follow-up is not best-effort — a transient heartbeat failure could now abort an otherwise-successful crew dispatch"
fi

# ── Scenario 23 (Bug A fix: WA rig story:approved features in primary pool) ───
# Before this fix, the WA-rig story:approved FEATURE scan lived ONLY in Step 2c
# (fallback — only reached when HQ returned ZERO candidates). Since HQ almost always
# returns something (bugs, debt, HQ features), Step 2c never fired and 8 approved WA
# features (wa-zybp, wa-0gs8, wa-0z8e, wa-wdot, wa-oxkg, wa-i02u, wa-oly1, wa-nvn9)
# were never dispatched. Fix: lift them into the unconditional Step 2b-rig-tier2
# merge, alongside CTXREADY_RIG_JSON. Test seam: PILOT_WA_RIG_TIER2_OVERRIDE lets us
# inject a WA rig feature array hermetically (no gc/bd loop needed for selftests).
echo "Scenario 23: Bug A fix — WA rig story:approved features ARE in primary pool (not fallback-only)"

# run_wa_rig_tier2: runner that injects WA-rig approved features via the override
# seam AND sets FAKE_BUGS_JSON so HQ is non-empty (Step 2c fallback must NOT fire).
# $1 = PILOT_WA_RIG_TIER2_OVERRIDE  (JSON array of WA rig features)
# $2 = FAKE_BUGS_JSON               (HQ bugs — non-empty so HQ returns candidates)
# $3 = PILOT_WA_RIG_APPROVED_QUERIES (default "1")
run_wa_rig_tier2() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="${2:-}" \
    FAKE_BLOCKED_IDS="" \
    PILOT_WA_RIG_TIER2_OVERRIDE="${1:-[]}" \
    PILOT_WA_RIG_APPROVED_QUERIES="${3:-1}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# ── Scenario 23a: behavioral — WA rig feature IS dispatched even when HQ has bugs ─
echo "Scenario 23a: WA rig story:approved feature IS dispatched when HQ also has bugs"
WA_RIG_FEATURE_FX='[{"id":"wa-zybp","title":"WA rig approved feature fixture","priority":0,"issue_type":"feature","description":"fixture body — WA rig story:approved feature, 80+ chars to clear spec floor","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{"story.rig":"whatsapp_automation"}}]'
HQ_BUG_FX='[{"id":"tt-hq-bug","title":"HQ bug fixture","priority":1,"issue_type":"bug","description":"fixture body","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}]'
LOG23A="$(run_wa_rig_tier2 "$WA_RIG_FEATURE_FX" "$HQ_BUG_FX")"
if echo "$LOG23A" | grep "Lane picks.*wa-zybp\|WOULD DISPATCH.*wa-zybp\|Dispatch:.*wa-zybp\|small: wa-zybp\|big: wa-zybp" >/dev/null; then
  ok "WA rig story:approved feature (wa-zybp) dispatched even though HQ bug also present"
else
  bad "WA rig story:approved feature NOT dispatched when HQ has bugs — Bug A regression"
fi
# The WA rig feature must appear in the pool log (merged into primary, not fallback).
if echo "$LOG23A" | grep "WA_RIG_TIER2\|story:approved rig\|Bug A fix" >/dev/null; then
  ok "WA_RIG_TIER2 pool was scanned and logged in primary merge (not fallback-only)"
else
  bad "WA rig tier-2 pool scan log not found — may not have run in primary merge path"
fi

# ── Scenario 23b: env-gate OFF — PILOT_WA_RIG_APPROVED_QUERIES=0 disables scan ─
echo "Scenario 23b: PILOT_WA_RIG_APPROVED_QUERIES=0 disables WA rig approved scan"
LOG23B="$(run_wa_rig_tier2 "$WA_RIG_FEATURE_FX" "$HQ_BUG_FX" "0")"
if echo "$LOG23B" | grep "Lane picks.*wa-zybp\|WOULD DISPATCH.*wa-zybp\|small: wa-zybp\|big: wa-zybp" >/dev/null; then
  bad "WA rig feature dispatched even though PILOT_WA_RIG_APPROVED_QUERIES=0 — gate not honored"
else
  ok "WA rig feature NOT dispatched when PILOT_WA_RIG_APPROVED_QUERIES=0 (env-gate honored)"
fi

# ── Scenario 23c: structural checks ─────────────────────────────────────────────
echo "Scenario 23c: structural — Bug A fix wiring verified in dispatcher source"
has "$DISPATCHER" 'WA_RIG_TIER2_JSON'              "WA_RIG_TIER2_JSON variable wired (Bug A fix)"
has "$DISPATCHER" 'PILOT_WA_RIG_APPROVED_QUERIES'  "PILOT_WA_RIG_APPROVED_QUERIES env gate defined"
has "$DISPATCHER" 'PILOT_WA_RIG_TIER2_OVERRIDE'    "PILOT_WA_RIG_TIER2_OVERRIDE test seam defined"
has "$DISPATCHER" 'Step 2b-rig-tier2'              "Step 2b-rig-tier2 block comment present (not in fallback 2c)"
# The merge line must include WA_RIG_TIER2_JSON alongside the other pools.
# Use fixed-string grep to avoid ERE interpretation of the $ variable sigil.
# ga-3oxo5: the merge line grew a new pool (RIG_TIER1_JSON) — this assertion
# now checks the CURRENT full merge line, not the pre-ga-3oxo5 shorter one.
if grep -qF '"$TIER1_JSON $TIER2_JSON $CTXREADY_JSON $CTXREADY_RIG_JSON $WA_RIG_TIER2_JSON $RIG_TIER1_JSON"' "$DISPATCHER"; then
  ok "WA_RIG_TIER2_JSON merged into primary candidate pool (Bug A fix)"
else
  bad "WA_RIG_TIER2_JSON NOT in primary merge echo — pool merge incomplete (Bug A fix regression)"
fi

# ── Scenario 23d (ga-3oxo5): RIG_TIER1_JSON — unconditional rig bug/tech-debt ──
# Sibling of Scenario 23c above, same structural-check shape, for the new
# Tier-1 (bug/tech-debt) rig pool that closes the gap Scenario 23a/23b/23c
# never covered: those all test Tier-2 (story:approved feature) rig
# candidates specifically.
echo "Scenario 23d: structural — ga-3oxo5 rig Tier-1 wiring verified in dispatcher source"
has "$DISPATCHER" 'RIG_TIER1_JSON'                 "RIG_TIER1_JSON variable wired (ga-3oxo5)"
has "$DISPATCHER" 'PILOT_RIG_TIER1_QUERIES'        "PILOT_RIG_TIER1_QUERIES env gate defined"
has "$DISPATCHER" 'PILOT_RIG_TIER1_OVERRIDE'       "PILOT_RIG_TIER1_OVERRIDE test seam defined"
has "$DISPATCHER" 'Step 2b-rig-tier1'              "Step 2b-rig-tier1 block comment present (unconditional, not fallback 2c)"
has "$DISPATCHER" 'skipped for Tier-1 bug/tech-debt scan' \
    "non-allowlisted rig skip is logged explicitly, not silent (ga-3oxo5 AC)"
if grep -qF 'PILOT_CTX_READY_RIGS:-whatsapp_automation property_scrapers' "$DISPATCHER"; then
  ok "PILOT_CTX_READY_RIGS default widened to include property_scrapers (ga-3oxo5, measured real backlog)"
else
  bad "PILOT_CTX_READY_RIGS default NOT widened — property_scrapers still silently excluded (ga-3oxo5 regression)"
fi

# ── Scenario 23e (ga-3oxo5): BEHAVIORAL — rig Tier-1 bug IS dispatched even when
# HQ also has candidates — the exact acceptance-criteria claim, not just wiring.
# Mirrors run_wa_rig_tier2/Scenario 23a's harness exactly, swapped to the new
# override seam, proving this bead's own AC1: "Um bug/tech-debt buildable
# vivendo num DB de rig não-HQ é ENCONTRADO numa sweep em que a HQ TEM
# candidatos (hoje não é)."
run_rig_tier1() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="${2:-}" \
    FAKE_BLOCKED_IDS="" \
    PILOT_RIG_TIER1_OVERRIDE="${1:-[]}" \
    PILOT_RIG_TIER1_QUERIES="${3:-1}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario 23e: rig Tier-1 bug IS dispatched when HQ also has bugs (ga-3oxo5 AC1)"
RIG_TIER1_BUG_FX='[{"id":"ps-3oxo5fx","title":"property_scrapers rig bug fixture, 80+ chars to clear the spec floor for dispatch eligibility","priority":0,"issue_type":"bug","description":"fixture body — rig-native Tier-1 bug, long enough to clear the spec floor gate","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]'
HQ_BUG_FX_23E='[{"id":"tt-hq-bug-23e","title":"HQ bug fixture","priority":1,"issue_type":"bug","description":"fixture body","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}]'
LOG23E="$(run_rig_tier1 "$RIG_TIER1_BUG_FX" "$HQ_BUG_FX_23E")"
if echo "$LOG23E" | grep "Lane picks.*ps-3oxo5fx\|WOULD DISPATCH.*ps-3oxo5fx\|Dispatch:.*ps-3oxo5fx\|small: ps-3oxo5fx\|big: ps-3oxo5fx" >/dev/null; then
  ok "rig Tier-1 bug (ps-3oxo5fx) dispatched even though HQ bug also present — this is the fix, not just wiring"
else
  bad "rig Tier-1 bug NOT dispatched when HQ has bugs — ga-3oxo5 regression (the exact starvation this bug reports)"
fi
if echo "$LOG23E" | grep "ga-3oxo5, unconditional\|Tier-1 rig bug/tech-debt total" >/dev/null; then
  ok "rig Tier-1 pool was scanned and logged in the PRIMARY merge (not fallback-only, ga-3oxo5)"
else
  bad "rig Tier-1 pool scan not logged in primary merge — ga-3oxo5 fix not actually wired into the live sweep"
fi

echo "Scenario 23f (control, ga-3oxo5 AC3 regression): PILOT_RIG_TIER1_QUERIES=0 disables the new scan cleanly"
LOG23F="$(run_rig_tier1 "$RIG_TIER1_BUG_FX" "$HQ_BUG_FX_23E" "0")"
if echo "$LOG23F" | grep "ps-3oxo5fx" >/dev/null; then
  bad "rig Tier-1 bug appeared even with PILOT_RIG_TIER1_QUERIES=0 — the off-switch does not actually disable the scan"
else
  ok "PILOT_RIG_TIER1_QUERIES=0 cleanly disables the new scan (deliberate-exclusion capability preserved, ga-3oxo5 AC3)"
fi
# HQ's own bug must still dispatch when the rig scan is off — proves the toggle
# scopes to the NEW pool only, not a wholesale sweep failure.
if echo "$LOG23F" | grep "tt-hq-bug-23e" >/dev/null; then
  ok "HQ bug still dispatches with the rig Tier-1 scan disabled (toggle is scoped, not a sweep-wide break)"
else
  bad "HQ bug did not dispatch with PILOT_RIG_TIER1_QUERIES=0 — the toggle broke more than the rig scan"
fi

# ── Scenario 24 (gap fix: WA rig step-2b-rig-tier2 must apply full filter chain) ─
# Mila flagged (mail ga-wisp-a1radr): Step 2b-rig-tier2 dispatched wa-i02u (needs
# Athos's Fala.BR/CPF identity) and wa-0z8e (R&D, no AC, needs test device) because
# the block applied only _filter_candidates | _filter_unblocked | _filter_explicit_deps
# — missing _filter_exec_manual AND _filter_dispatch_gates. The fix adds both.
echo "Scenario 24: WA rig tier-2 gap fix — exec:manual + empty-spec features are EXCLUDED"

# ── Scenario 24a: exec:manual WA story:approved feature must NOT dispatch ────
echo "Scenario 24a: exec:manual WA story:approved feature is EXCLUDED from WA rig tier-2"
WA_RIG_EXECMANUAL_FX='[{"id":"wa-i02u-fx","title":"LAI e-SIC fixture — exec:manual","priority":2,"issue_type":"feature","description":"Submit LAI request on Fala.BR using Athos CPF credentials — requires human login","status":"open","labels":["story:approved","exec:manual"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG24A="$(run_wa_rig_tier2 "$WA_RIG_EXECMANUAL_FX" "$HQ_BUG_FX")"
if echo "$LOG24A" | grep "Lane picks.*wa-i02u-fx\|WOULD DISPATCH.*wa-i02u-fx\|small: wa-i02u-fx\|big: wa-i02u-fx" >/dev/null; then
  bad "REGRESSION: exec:manual WA story:approved feature (wa-i02u-fx) dispatched — ga-wisp-a1radr gap not fixed"
else
  ok "exec:manual WA story:approved feature (wa-i02u-fx) NOT dispatched (gap fixed, mila ga-wisp-a1radr)"
fi

# ── Scenario 24b: empty-spec WA story:approved feature must NOT dispatch ─────
echo "Scenario 24b: empty-AC/empty-spec WA story:approved feature is EXCLUDED from WA rig tier-2"
# wa-0z8e-style: open, story:approved, empty description (below 20-char floor) and
# no story.criterios. The dispatch gate (b) must reject it.
WA_RIG_EMPTYSPEC_FX='[{"id":"wa-0z8e-fx","title":"Android FLAG_SECURE R&D","priority":2,"issue_type":"feature","description":"","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG24B="$(run_wa_rig_tier2 "$WA_RIG_EMPTYSPEC_FX" "$HQ_BUG_FX")"
if echo "$LOG24B" | grep "Lane picks.*wa-0z8e-fx\|WOULD DISPATCH.*wa-0z8e-fx\|small: wa-0z8e-fx\|big: wa-0z8e-fx" >/dev/null; then
  bad "REGRESSION: empty-spec WA story:approved feature (wa-0z8e-fx) dispatched — ga-wisp-a1radr gap not fixed"
else
  ok "empty-spec WA story:approved feature (wa-0z8e-fx) NOT dispatched (spec-floor gate b enforced)"
fi

# ── Scenario 24c: a well-specified, non-exec:manual feature still dispatches ─
echo "Scenario 24c: well-specified WA story:approved feature still dispatches (no regression)"
WA_RIG_GOODSPEC_FX='[{"id":"wa-good-fx","title":"Well-specified WA feature fixture","priority":2,"issue_type":"feature","description":"Implement WhatsApp group membership sync with Pipedrive contacts — at least 80 chars of genuine spec","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG24C="$(run_wa_rig_tier2 "$WA_RIG_GOODSPEC_FX" "$HQ_BUG_FX")"
# Match the log patterns the dispatcher emits for a DRY_RUN dispatch:
#   "build story wa-good-fx:" appears in the Task title line inside the WOULD DISPATCH block.
#   "→ story:in-flight.*wa-good-fx" appears in the post-dispatch summary line.
if echo "$LOG24C" | grep "wa-good-fx.*story:in-flight\|story:in-flight.*wa-good-fx\|build story wa-good-fx\|Selected.*wa-good-fx" >/dev/null; then
  ok "Well-specified WA story:approved feature (wa-good-fx) dispatched (no false-drop)"
else
  bad "Well-specified WA story:approved feature (wa-good-fx) NOT dispatched — false-drop regression"
fi

# ── Scenario 24d: structural — full filter chain wired in the override seam ──
echo "Scenario 24d: structural — _filter_exec_manual + _filter_dispatch_gates wired in WA rig tier-2"
if grep -qF '_filter_exec_manual | _reconcile_empty_description_signal "${GC_CITY}" | _reconcile_text_veto_labels "${GC_CITY}" | _filter_candidates | _filter_dispatch_gates | _filter_built' "$DISPATCHER"; then
  ok "_filter_exec_manual | _filter_candidates | _filter_dispatch_gates | _filter_built found in dispatcher (full chain; ga-qt0mj: now also reconciles pilot:text-veto:* in between; ga-fgdmol: reconcile now sits before candidates, not after)"
else
  bad "Full filter chain NOT found in dispatcher — WA rig tier-2 gap fix may be incomplete"
fi
# The override seam must also apply the full chain (test coverage would be hollow otherwise).
# Check that the override block feeds into _filter_exec_manual (not just _filter_candidates).
if awk '/PILOT_WA_RIG_TIER2_OVERRIDE\+x/,/PILOT_WA_RIG_APPROVED_QUERIES/' "$DISPATCHER" \
    | grep -F '_filter_exec_manual' >/dev/null; then
  ok "Override test seam also applies _filter_exec_manual (hermetic tests exercise the gate)"
else
  bad "Override test seam does NOT apply _filter_exec_manual — filter tests are hollow"
fi

# ── Scenario 24e (ga-0kqjl): exec:manual co-occurring with a PARK_EXACT/PARK_
# PREFIXES label must still be excluded ──────────────────────────────────────
# Reproduced live 2026-08-18: wa-2tp0p carried BOTH exec:manual AND
# needs-label-review (a bead_state.py PARK_EXACT member). derive()'s rule 4
# (park) fires BEFORE rule 10 (exec:manual → manual_assigned/manual_unrouted)
# — see bead_state.py derive(), rules ordered 1..16 — so a bead in this shape
# is classified state="parked", never reaching the exec:manual-specific
# state. _filter_exec_manual's python-bridge branch only excluded beads whose
# DERIVED STATE was exactly manual_assigned/manual_unrouted — it never
# independently checked the raw exec:manual label — so this bead survived the
# filter and got dispatched (Pilot → oracle-wa, wa-2tp0p, 2026-08-18 11:09:54
# UTC, 38min after the Mayor added exec:manual specifically to prevent this).
# The existing Scenario 24a fixture (wa-i02u-fx) does NOT reproduce this: it
# carries ONLY exec:manual + story:approved, no co-occurring park label, so
# derive() falls through straight to rule 10 and the bridge's narrow check
# happens to work by coincidence — it never exercised the rule-ordering gap.
echo "Scenario 24e: exec:manual + co-occurring park label (needs-label-review) is EXCLUDED (ga-0kqjl)"
WA_RIG_EXECMANUAL_PARKED_FX='[{"id":"wa-2tp0p-fx","title":"exec:manual + needs-label-review fixture (ga-0kqjl)","priority":1,"issue_type":"feature","description":"fixture reproducing ga-0kqjl: exec:manual co-occurring with a PARK_EXACT label (needs-label-review) must still be excluded from dispatch — derive() rule 4 (park) fires before rule 10 (exec:manual), so a derived-state-only check misses it","status":"open","labels":["story:approved","exec:manual","needs-label-review"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG24E="$(run_wa_rig_tier2 "$WA_RIG_EXECMANUAL_PARKED_FX" "$HQ_BUG_FX")"
if echo "$LOG24E" | grep "wa-2tp0p-fx.*story:in-flight\|story:in-flight.*wa-2tp0p-fx\|build story wa-2tp0p-fx\|Selected.*wa-2tp0p-fx" >/dev/null; then
  bad "REGRESSION: exec:manual+needs-label-review WA feature (wa-2tp0p-fx) dispatched — ga-0kqjl gap not fixed (derive() rule-4 park pre-empts rule-10 exec:manual; bridge-only state check misses it)"
else
  ok "exec:manual+needs-label-review WA feature (wa-2tp0p-fx) NOT dispatched (ga-0kqjl fixed — direct label check no longer depends on derive() rule ordering)"
fi

# ── Scenario 25: HQ TIER2 story:approved path now applies the full gate chain ─
# Before this fix, the HQ TIER2 path (Step 2b) used only _filter_candidates +
# _filter_unblocked + _filter_explicit_deps — no _filter_exec_manual,
# _filter_dispatch_gates, or _filter_built. An empty-spec approved feature with
# no story.criterios and a stub description would be dispatched to a crew that
# has no context to build it. The fix applies the IDENTICAL gate chain as the
# WA rig tier-2 and ctx:ready paths.
# Test seam: FAKE_TIER2_JSON — injected into the fake bd's `-l story:approved`
# branch. Companion seam FAKE_BUGS_JSON="[]" empties TIER1 so the TIER2
# candidate is the sole dispatch candidate (no bug outranks it).
echo "Scenario 25: HQ TIER2 story:approved path applies full gate chain (_filter_dispatch_gates)"

# runner: inject a TIER2 fixture and collect the dispatch log.
#   $1 = FAKE_TIER2_JSON  (JSON array of HQ approved features)
run_hq_tier2() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_TIER2_JSON="${1:-[]}" \
    FAKE_BUGS_JSON="[]" \
    FAKE_BLOCKED_IDS="" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# ── Scenario 25a: empty-spec HQ approved feature is EXCLUDED (gate b) ────────
echo "Scenario 25a: empty-spec HQ approved feature is EXCLUDED by gate (b)"
HQ_EMPTYSPEC_FX='[{"id":"tt-hq-empty","title":"Empty-spec HQ approved feature","priority":2,"issue_type":"feature","description":"stub","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]'
LOG25A="$(run_hq_tier2 "$HQ_EMPTYSPEC_FX")"
if echo "$LOG25A" | grep "Lane picks.*tt-hq-empty\|dispatched.*tt-hq-empty" >/dev/null; then
  bad "REGRESSION: empty-spec HQ approved feature (tt-hq-empty) dispatched — gate (b) not applied to HQ TIER2"
else
  ok "empty-spec HQ approved feature (tt-hq-empty) NOT dispatched (gate b enforced on HQ TIER2)"
fi

# ── Scenario 25b: exec:manual HQ approved feature is EXCLUDED ────────────────
echo "Scenario 25b: exec:manual HQ approved feature is EXCLUDED from HQ TIER2"
HQ_EXECMANUAL_FX='[{"id":"tt-hq-manual","title":"Manual HQ feature requiring gov portal login","priority":1,"issue_type":"feature","description":"Submit e-SIC request on Fala.BR using Athos credentials — requires human login to the portal","status":"open","labels":["story:approved","exec:manual"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]'
LOG25B="$(run_hq_tier2 "$HQ_EXECMANUAL_FX")"
if echo "$LOG25B" | grep "Lane picks.*tt-hq-manual\|dispatched.*tt-hq-manual" >/dev/null; then
  bad "REGRESSION: exec:manual HQ approved feature (tt-hq-manual) dispatched — _filter_exec_manual not applied to HQ TIER2"
else
  ok "exec:manual HQ approved feature (tt-hq-manual) NOT dispatched (exec:manual gate applied to HQ TIER2)"
fi

# ── Scenario 25c: well-specified HQ approved feature IS dispatched ────────────
echo "Scenario 25c: well-specified HQ approved feature IS dispatched (no false-drop regression)"
HQ_GOODSPEC_FX='[{"id":"tt-hq-good","title":"Pipedrive: incluir demais imóveis do proprietário ao enviar deal","priority":2,"issue_type":"feature","description":"Ao enviar um deal ao Pipedrive o payload inclui os demais imóveis vinculados ao mesmo CPF/CNPJ do proprietário — consulta na base consolidada e monta o campo imoveis_vinculados no corpo do request","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{"story.criterios":"CPF/CNPJ do proprietário buscado na base; lista de imóveis montada; deal criado com imoveis_vinculados preenchido"}}]'
LOG25C="$(run_hq_tier2 "$HQ_GOODSPEC_FX")"
if echo "$LOG25C" | grep "Lane picks.*tt-hq-good\|dispatched.*tt-hq-good\|small.*tt-hq-good\|big.*tt-hq-good" >/dev/null; then
  ok "Well-specified HQ approved feature (tt-hq-good) dispatched — no false-drop on HQ TIER2"
else
  bad "Well-specified HQ approved feature (tt-hq-good) NOT dispatched — false-drop regression on HQ TIER2"
fi

# ── Scenario 25d: structural — TIER2 now applies the full gate chain ──────────
echo "Scenario 25d: structural — HQ TIER2 filter chain now includes _filter_exec_manual + _filter_dispatch_gates + _filter_built"
if grep -qF 'TIER2_JSON=$(echo "$TIER2_JSON" | _filter_exec_manual | _reconcile_empty_description_signal "$GC_CITY" | _reconcile_text_veto_labels "$GC_CITY" | _filter_candidates | _filter_dispatch_gates | _filter_built)' "$DISPATCHER"; then
  ok "HQ TIER2 filter chain includes full gate set (_filter_exec_manual | _filter_candidates | _filter_dispatch_gates | _filter_built; ga-qt0mj: now also reconciles pilot:text-veto:* in between; ga-fgdmol: reconcile now sits before candidates, not after)"
else
  bad "HQ TIER2 filter chain does NOT include full gate set — gate (b) regression on HQ TIER2"
fi

# ── Scenario NEW-A through NEW-F: pilot-rewire structural checks ───────────────
# These verify the 8-item pilot-rewire-spec.md changes structurally (source patterns)
# without requiring a full dispatch run. Complement the runtime Scenario 15 tests.

echo "Scenario NEW-A: _beadid_live_crew_owner excludes wa-worker and ps-worker (ephemeral, not named crews)"
# Pattern extended (ga-mfeip mirror): wa-worker AND ps-worker both excluded alongside gastown.dog.
if grep -qE 'gastown\.dog\|gastown\.dog-\*\|wa-worker\|wa-worker-\*\|ps-worker' "$DISPATCHER"; then
  ok "wa-worker and ps-worker excluded from _beadid_live_crew_owner (ephemeral — not named crews)"
else
  bad "wa-worker/ps-worker NOT excluded from _beadid_live_crew_owner — ephemeral workers falsely pin beads"
fi

echo "Scenario NEW-B (ga-nlh79 + wa-worker): wa-worker* owner/creator → WA rig, not misroute"
# ga-nlh79: case includes *-wa|*-wa-*|wa-worker* so wa-worker-created beads signal WA domain.
if grep -qE '\*-wa\|\*-wa-\*\|wa-worker\*\)' "$DISPATCHER"; then
  ok "ga-nlh79 case extended to wa-worker* (prevents property misroute for WA builds)"
else
  bad "ga-nlh79 case NOT extended — wa-worker-built beads may misroute to property_scrapers"
fi

echo "Scenario NEW-C: rig_domain_default_builder returns '' for WA (no spurious pilot:held)"
_RDDB_FN="$(awk '/^rig_domain_default_builder\(\)/{f=1} f{print} f&&/^\}$/{exit}' "$DISPATCHER")"
_rddb() { ( eval "$_RDDB_FN"; rig_domain_default_builder "$1" ); }
_rddb_wa="$(_rddb whatsapp_automation 2>/dev/null || echo "ERROR")"
_rddb_ps="$(_rddb property_scrapers 2>/dev/null || echo "ERROR")"
_rddb_wa_alias="$(_rddb wa 2>/dev/null || echo "ERROR")"
[ "$_rddb_wa" = "" ] \
  && ok "rig_domain_default_builder('whatsapp_automation') = '' (no domain hold for WA)" \
  || bad "rig_domain_default_builder('whatsapp_automation') = '$_rddb_wa' (expected '' — WA beads may get spurious pilot:held)"
[ "$_rddb_ps" = "batista-ps" ] \
  && ok "rig_domain_default_builder('property_scrapers') = 'batista-ps' (unchanged)" \
  || bad "property_scrapers domain builder regression (got '$_rddb_ps')"
[ "$_rddb_wa_alias" = "" ] \
  && ok "rig_domain_default_builder('wa') = '' (short alias also returns empty)" \
  || bad "wa short alias regression (got '$_rddb_wa_alias')"

echo "Scenario NEW-D: suspended explicit assignee is blocked, bead falls to pool routing"
if awk '/explicit assignee.*SUSPENDED|crew is SUSPENDED.*clearing/{found=1} END{exit !found}' "$DISPATCHER"; then
  ok "suspended-crew check wired on explicit-assignee path (pilot-rewire spec item 6)"
else
  bad "suspended-crew check MISSING on explicit-assignee path — dispatches to suspended crew"
fi

echo "Scenario NEW-E: gate FAIL wa-worker nudge routes to Mayor (ephemeral, already drained)"
GATE_DISP="${PILOT_CITY_OVERRIDE:-/Users/athos/gt/.gascity-gastown-hq}/packs/town-deltas/assets/quality-gate-dispatcher.sh"
if grep -qE 'wa-worker.*ephemeral|routing FAIL nudge to Mayor' "$GATE_DISP" 2>/dev/null; then
  ok "wa-worker FAIL nudge normalized to Mayor (gate-dispatcher wired)"
else
  bad "wa-worker FAIL nudge NOT normalized — FAIL on wa-worker build goes to a dead session"
fi

echo "Scenario NEW-F: escape hatch documented — explicit assignee = crew PM-choice mechanism"
if grep -q 'CREW PM-CHOICE ESCAPE HATCH' "$DISPATCHER"; then
  ok "PM-choice escape hatch documented in dispatcher (pilot-rewire spec item 8)"
else
  bad "PM-choice escape hatch comment MISSING — mechanism exists but undocumented"
fi

# ── Scenario NEW-G through NEW-J: pilot-spawn auto-spawn checks ───────────────
# Verify the FOLLOW-UP #2 fix: ephemeral wa-worker spawns via gc session new,
# not nudge-and-wait. These are structural pattern checks on the dispatcher source.

echo "Scenario NEW-G: wa-worker dispatch uses gc session new (spawn), not nudge"
if grep -q "session new wa-worker --no-attach" "$DISPATCHER"; then
  ok "dispatcher spawns wa-worker via 'gc session new wa-worker --no-attach' (pilot-spawn fix)"
else
  bad "dispatcher does NOT spawn wa-worker — missing 'gc session new wa-worker --no-attach' (FOLLOW-UP #2 not applied)"
fi

echo "Scenario NEW-H: crew dispatch (non-wa-worker) still uses session nudge"
# The nudge must still exist for named crew in the rig-native path
if grep -qE 'session nudge.*_SLING_TARGET.*DISPATCH_TASK|session nudge.*SLING_TARGET.*DISPATCH_TASK' "$DISPATCHER"; then
  ok "named crew (non-wa-worker) rig-native dispatch still uses session nudge (spawn only for ephemeral pool)"
else
  bad "session nudge path MISSING — named crew rig-native dispatch may be broken"
fi

echo "Scenario NEW-I: gc.routed_to=wa-worker metadata set before spawn (supervisor demand visibility)"
if grep -q 'set-metadata "gc.routed_to=wa-worker"' "$DISPATCHER"; then
  ok "gc.routed_to=wa-worker stamped before spawn (supervisor scale_check + RoutedPoolQuery)"
else
  bad "gc.routed_to=wa-worker NOT stamped — supervisor demand count blind; RoutedPoolQuery misses the bead"
fi

echo "Scenario NEW-J: PILOT_SPAWN_WA_WORKER guard present (spawn path is toggleable)"
if grep -q 'PILOT_SPAWN_WA_WORKER' "$DISPATCHER"; then
  ok "PILOT_SPAWN_WA_WORKER toggle present (set to 0 to revert to nudge-only for debugging)"
else
  bad "PILOT_SPAWN_WA_WORKER toggle MISSING — no way to disable auto-spawn without patching"
fi

# ── Scenario NEW-K/NEW-L: max-cap guard (ga-v3o6i runaway fix) ───────────────
# Verify that the max-cap guard is wired (structural) and that the test seam
# (PILOT_TEST_WA_WORKER_LIVE_COUNT) allows hermetic runtime cap verification.
# NEW-K: structural — knob + seam + cap logic present in source.
# NEW-L: runtime — at-cap suppresses spawn; below-cap proceeds (via DRY_RUN log).

echo "Scenario NEW-K: max-cap guard structural — knob, test seam, and cap logic wired"
has "$DISPATCHER" 'PILOT_WA_WORKER_MAX'                                \
  "PILOT_WA_WORKER_MAX knob defined (defaults to max_active_sessions=4)"
has "$DISPATCHER" 'PILOT_TEST_WA_WORKER_LIVE_COUNT'                    \
  "PILOT_TEST_WA_WORKER_LIVE_COUNT test seam wired (hermetic cap tests)"
has "$DISPATCHER" '_live_wa_count.*PILOT_WA_WORKER_MAX'                \
  "cap check compares _live_wa_count against PILOT_WA_WORKER_MAX"
has "$DISPATCHER" 'wa-worker pool at session cap'                       \
  "at-cap log message present (skip-spawn log identifies cap path)"

# NEW-L: structural checks for cap guard logic placement, log messages, and the
# test seam. Runtime dispatch testing against the WA rig requires mocking bd -C
# calls to the WA Dolt path; the structural checks here are sufficient to prove
# the guard is wired in the right code path (between PILOT_SPAWN_WA_WORKER check
# and the gc session new call).

echo "Scenario NEW-L1: cap guard is inside the PILOT_SPAWN_WA_WORKER=1 block (correct placement)"
# The cap check must appear AFTER the PILOT_SPAWN_WA_WORKER=1 guard but BEFORE
# the gc session new call, so PILOT_SPAWN_WA_WORKER=0 still short-circuits before
# any session list probe. Verify by extracting the spawn block text.
_spawn_block=$(awk '/PILOT_SPAWN_WA_WORKER:-1.*=.*1/{f=1} f{print} /PILOT_SPAWN_WA_WORKER=0.*skipping/{if(f)exit}' "$DISPATCHER")
if echo "$_spawn_block" | grep 'wa-worker pool at session cap\|_live_wa_count' >/dev/null; then
  ok "cap guard (_live_wa_count check) is inside the PILOT_SPAWN_WA_WORKER=1 block (correct placement)"
else
  bad "cap guard NOT found inside the PILOT_SPAWN_WA_WORKER=1 block — may run even when spawn is disabled"
fi

echo "Scenario NEW-L2: cap guard reads from PILOT_TEST_WA_WORKER_LIVE_COUNT seam first"
_cap_block=$(awk '/PILOT_TEST_WA_WORKER_LIVE_COUNT/{p=1} p{print} p&&/fi/{exit}' "$DISPATCHER" | head -10)
if echo "$_cap_block" | grep 'PILOT_TEST_WA_WORKER_LIVE_COUNT' >/dev/null; then
  ok "cap guard reads PILOT_TEST_WA_WORKER_LIVE_COUNT test seam before live probe (hermetic tests possible)"
else
  bad "cap guard does NOT read PILOT_TEST_WA_WORKER_LIVE_COUNT — hermetic test seam missing or mis-ordered"
fi

echo "Scenario NEW-L3: cap guard at-cap log message identifies the bead + slot counts"
# ga-in9ebr: the old "skip spawn for $STORY_ID" text is gone (the cap branch now QUEUES the bead), and the
# `ga-v3o6i runaway` alternative matched a COMMENT elsewhere in the file, so this test could no longer fail —
# pin the real at-cap log line instead (it names the pool counts and the bead).
if grep -q 'wa-worker pool at session cap ([^)]*) — QUEUED \$STORY_ID' "$DISPATCHER"; then
  ok "cap guard at-cap log includes bead ID and cap counts (observable in pilot log)"
else
  bad "cap guard at-cap log message missing or doesn't identify the bead — hard to diagnose in production"
fi

# ── Scenario NEW-M: spawn-failure rollback (ga-d20od) ────────────────────────
# Before this fix: DISPATCH_RESULT was committed to "rig_native_ok" (~L8446)
# BEFORE the wa-worker/ps-worker spawn attempt even ran, and a spawn
# timeout/failure only logged a WARN — it never fed back into anything the
# unconditional story:in-flight + pilot:dispatched marking block (~L8760+)
# checked. So a spawn timeout left the bead durably tagged "dispatched" with
# NO live worker: invisible to Pilot's own re-dispatch (its candidate queries
# exclude pilot:dispatched) until a human manually stripped the labels
# (measured live twice same day: wa-gxz1z, wa-4kg8y, 2026-08-27). Fix mirrors
# the three sibling failure paths already in this function (rig_dedup_skip,
# pool_ownership_refuse, rig_assign_failed): strip pilot:dispatching and
# return 1 immediately at the failure site, before the marking block runs.
# gc.routed_to is deliberately left SET so the supervisor's own reconcile/
# scale_check still sees the pool demand (matches the existing "supervisor
# reconcile will pick it up" log promise).

echo "Scenario NEW-M1: spawn-failure result code present (ga-d20od, distinct from rig_native_ok)"
has "$DISPATCHER" 'rig_native_spawn_failed' \
  "rig-native spawn-failure result code present (distinct from rig_native_ok)"

echo "Scenario NEW-M2: wa-worker spawn failure rolls back pilot:dispatching and aborts BEFORE the unconditional in-flight marking"
_wa_spawnfail_block="$(awk '/Could not spawn wa-worker/{f=1} f{print} /PILOT_SPAWN_WA_WORKER=0 — skipping/{if(f)exit}' "$DISPATCHER")"
if printf '%s' "$_wa_spawnfail_block" | grep 'label remove "\$STORY_ID" "pilot:dispatching"' >/dev/null \
   && printf '%s' "$_wa_spawnfail_block" | grep 'return 1' >/dev/null; then
  ok "wa-worker: spawn-failure branch strips pilot:dispatching and returns 1 (ga-d20od fix present)"
else
  bad "wa-worker: spawn-failure branch does NOT roll back pilot:dispatching / return 1 — orphan-label regression (ga-d20od)"
fi
if printf '%s' "$_wa_spawnfail_block" | grep 'unset-metadata "gc.routed_to"' >/dev/null; then
  bad "wa-worker: spawn-failure branch unsets gc.routed_to — supervisor reconcile would lose the pool demand signal (ga-d20od intent: leave it SET)"
else
  ok "wa-worker: spawn-failure branch leaves gc.routed_to SET (supervisor reconcile can still see the pool demand)"
fi

echo "Scenario NEW-M3: ps-worker mirror — same spawn-failure rollback (ga-d20od)"
_ps_spawnfail_block="$(awk '/Could not spawn ps-worker/{f=1} f{print} /PILOT_SPAWN_PS_WORKER=0 — skipping/{if(f)exit}' "$DISPATCHER")"
if printf '%s' "$_ps_spawnfail_block" | grep 'label remove "\$STORY_ID" "pilot:dispatching"' >/dev/null \
   && printf '%s' "$_ps_spawnfail_block" | grep 'return 1' >/dev/null; then
  ok "ps-worker: spawn-failure branch strips pilot:dispatching and returns 1 (ga-d20od fix mirrored)"
else
  bad "ps-worker: spawn-failure branch does NOT roll back pilot:dispatching / return 1 — orphan-label regression (ga-d20od)"
fi

# ── Scenario CAPQ (ga-in9ebr): worker pool at session cap → bead is QUEUED, never falsely "in flight" ──
# Measured 2026-09-19 (wa-h8j8d, P1): 12 dispatch→reclaim cycles in 10.5h. With the wa-worker pool
# at its cap the Pilot logged "pool at session cap — skip spawn" and then FELL THROUGH into the
# unconditional story:in-flight + pilot:dispatched + "Pilot dispatched builder" marking — a false
# "em execução" that no worker was ever assigned to, until inflight-reclaim-guard gave the bead back
# ~30min later and the cycle repeated. The sibling release paths (global cap ga-jezvn, spawn failure
# ga-d20od) already strip pilot:dispatching and return 1; the per-pool cap must do the same.
#
# These are RUNTIME scenarios (DRY_RUN=0, real dispatch_one through the rig-native pool arm) — the
# older NEW-K/L cap tests above are structural only, because DRY_RUN=1 returns before this branch.
# A recording bd wrapper (argv → $STATE/bd-calls.log) is layered over the stateful shim so we can
# assert on WRITES (label add story:in-flight / pilot:dispatched, dispatch comment, claim stamps),
# which the base shim otherwise swallows. A `timeout` shim is REQUIRED here: the harness PATH has no
# `timeout`, so the real spawn call (`timeout <budget> gc session new …`) would 127 → be misread as a spawn
# failure and the below-cap control could never reach the in-flight marking it must prove.
CAPQ_WA_RIG_DIR="$WORK/capq-fake-wa-rig"
CAPQ_PS_RIG_DIR="$WORK/capq-fake-ps-rig"
mkdir -p "$CAPQ_WA_RIG_DIR" "$CAPQ_PS_RIG_DIR"
# ga-wrjvat: the pre-claim skip only calls a bead "queued behind the cap" once it knows WHICH STORE the bead lives in and
# that the pool reads it (ga-vp2zr0: _pilot_bead_home_store, from the id prefix via $GC_CITY/.beads/routes.jsonl). A fixture
# city with no routes file leaves every wa-*/ps-* bead's store unknown, and "unknown" is the inert state — no skip, no queue
# line — so the fixtures below need the same prefix → store map the real city has (same format as the live file). The
# guard is untouched; the refusal side (a bead in a store the pool cannot read) stays proven by POOL-STORE-A.
mkdir -p "$FIXCITY/.beads"
printf '%s\n' \
  '{"prefix":"ga","path":"."}' \
  '{"prefix":"wa","path":"'"$CAPQ_WA_RIG_DIR"'"}' \
  '{"prefix":"ps","path":"'"$CAPQ_PS_RIG_DIR"'"}' > "$FIXCITY/.beads/routes.jsonl"
CAPQ_SHIMBIN="$WORK/capq-bin"
mkdir -p "$CAPQ_SHIMBIN"; _st_shimdir_ready "$CAPQ_SHIMBIN"

# gc: both product rigs registered as NON-HQ (hq:false) so STORY_BEAD_CITY != GC_CITY → rig-native arm.
cat > "$CAPQ_SHIMBIN/gc" <<CAPQ_GC_EOF
#!/usr/bin/env bash
case "\$*" in
  *"rig list"*)      printf '{"rigs":[{"name":"whatsapp_automation","path":"$CAPQ_WA_RIG_DIR","hq":false},{"name":"property_scrapers","path":"$CAPQ_PS_RIG_DIR","hq":false}]}' ;;
  *sling*)           printf '{"bead_id":"tt-capq-sling-1"}' ;;
  *"session list"*)  echo x >> "\${PILOT_TEST_STATE:-/tmp/pilot-selftest-state}/session_list.calls"; if [ -n "\${CAPQ_SESSION_LIST_OUT:-}" ]; then printf '%s' "\$CAPQ_SESSION_LIST_OUT"; else printf '{"sessions":[]}'; fi ;;
  *"session new"*)   if [ -n "\${CAPQ_FAIL_SPAWN_FOR:-}" ] && printf '%s' "\$*" | grep -qF -- "\$CAPQ_FAIL_SPAWN_FOR"; then exit 1; fi; if [ -n "\${CAPQ_SPAWN_SLEEP:-}" ]; then sleep "\$CAPQ_SPAWN_SLEEP"; fi; echo "\$*" >> "\${PILOT_TEST_STATE:-/tmp/pilot-selftest-state}/session_new.log" ;;
  *"session nudge"*) : ;;
  *) : ;;
esac
exit 0
CAPQ_GC_EOF
chmod +x "$CAPQ_SHIMBIN/gc"

# ga-6hr8p7: for a `gc session new` this shim also (a) RECORDS the budget it was handed — one line per spawn attempt
# in $STATE/spawn_timeout_secs.log, so a scenario can count attempts and read the budget — and (b) with
# CAPQ_TIMEOUT_KILL_SPAWN=1 plays the kill: exit 124 without running the spawn (what a real `timeout` reports).
cat > "$CAPQ_SHIMBIN/timeout" <<'CAPQ_TO_EOF'
#!/usr/bin/env bash
case "$*" in
  *"session new"*)
    echo "$1" >> "${PILOT_TEST_STATE:-/tmp/pilot-selftest-state}/spawn_timeout_secs.log"
    [ -z "${CAPQ_TIMEOUT_KILL_SPAWN:-}" ] || exit 124 ;;
esac
shift            # drop the duration; run the wrapped command directly
exec "$@"
CAPQ_TO_EOF
chmod +x "$CAPQ_SHIMBIN/timeout"

cat > "$CAPQ_SHIMBIN/bd" <<CAPQ_BD_EOF
#!/usr/bin/env bash
echo "\$*" >> "\${PILOT_TEST_STATE:-/tmp/pilot-selftest-state}/bd-calls.log"
exec "$SHIMBIN/bd" "\$@"
CAPQ_BD_EOF
chmod +x "$CAPQ_SHIMBIN/bd"
ln -sf "$SHIMBIN/notify" "$CAPQ_SHIMBIN/notify"

# $1 = rig-tier2 candidate fixture JSON  $2 = wa-worker live count  $3 = ps-worker live count
#   (pass "" for $2/$3 to BYPASS the seam so the real `gc session list` probe runs — unset-only default `${2-0}`)
# $4 = raw `gc session list` output (default {"sessions":[]})   $5 = 1 → force Dolt saturation
# $6 = PILOT_POOL_CAP_PRECLAIM_SKIP (default 1; 0 disables the pre-claim skip)
# $7 = PILOT_SPAWN_WA_WORKER (default 1; 0 = nudge-only debug mode)   $8 = GC_VARIABLE_SESSION_COUNT_OVERRIDE (global cap seam)
run_capq_dispatch() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl" "$FIXCITY/.gc/pilot-dispatcher-stall.count"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$CAPQ_SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS="$([ "${5:-0}" = "1" ] && echo 3000 || echo 100)" \
    PILOT_DOLT_CPU_OVERRIDE="$([ "${5:-0}" = "1" ] && echo 250 || echo 10)" \
    CAPQ_SESSION_LIST_OUT="${4:-}" \
    CAPQ_FAIL_SPAWN_FOR="${CAPQ_FAIL_SPAWN_FOR:-}" \
    CAPQ_SPAWN_SLEEP="${CAPQ_SPAWN_SLEEP:-}" \
    CAPQ_TIMEOUT_KILL_SPAWN="${CAPQ_TIMEOUT_KILL_SPAWN:-}" \
    PILOT_SLOW_SPAWN_SECS="${PILOT_SLOW_SPAWN_SECS:-}" \
    PILOT_DISPATCH_MAX_SECS="${PILOT_DISPATCH_MAX_SECS:-}" \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="[]" \
    FAKE_BLOCKED_IDS="" \
    PILOT_WA_RIG_APPROVED_QUERIES=1 \
    PILOT_WA_RIG_TIER2_OVERRIDE="${1:-[]}" \
    PILOT_POOL_CAP_PRECLAIM_SKIP="${6:-1}" \
    PILOT_SPAWN_WA_WORKER="${7:-1}" \
    GC_VARIABLE_SESSION_COUNT_OVERRIDE="${8:-}" \
    PILOT_LOCAL_BUILDER_MAX="${PILOT_LOCAL_BUILDER_MAX:-}" \
    PILOT_TEST_LOCAL_BUILDER_COUNT="${PILOT_TEST_LOCAL_BUILDER_COUNT:-}" \
    PILOT_TEST_WA_WORKER_LIVE_COUNT="${2-0}" \
    PILOT_TEST_PS_WORKER_LIVE_COUNT="${3-0}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}
# count bd invocations (whole-argv lines, multi-line comments included) matching an ERE
capq_n() { local _c; _c=$(grep -cE "$1" "$STATE/bd-calls.log" 2>/dev/null) || _c=0; printf '%s' "${_c:-0}"; }

CAPQ_WA_FX='[{"id":"wa-capq1","title":"Fixture wa-worker: pool no teto (ga-in9ebr)","priority":2,"issue_type":"feature","description":"fixture body - pool cap queueing test","status":"open","labels":["story:approved","lane:small"],"assignee":null,"created_at":"2026-06-16T00:00:00Z","metadata":{"story.rig":"whatsapp_automation"}}]'
CAPQ_PS_FX='[{"id":"ps-capq1","title":"Fixture ps-worker: pool no teto (ga-in9ebr)","priority":2,"issue_type":"feature","description":"fixture body - pool cap queueing test","status":"open","labels":["story:approved","lane:small"],"assignee":null,"created_at":"2026-06-16T00:00:00Z","metadata":{"story.rig":"property_scrapers"}}]'
CAPQ_WA2_FX='[{"id":"wa-capq3","title":"Fixture wa-worker #2 (ga-in9ebr)","priority":2,"issue_type":"feature","description":"fixture body - pool cap queueing test","status":"open","labels":["story:approved","lane:small"],"assignee":null,"created_at":"2026-06-17T00:00:00Z","metadata":{"story.rig":"whatsapp_automation"}}]'
capq_bead() {
  local _md='"story.rig":"'"$4"'"'
  [ -n "$3" ] && _md="$_md"',"gc.routed_to":"'"$3"'"'
  printf '{"id":"%s","title":"Fixture %s (ga-in9ebr)","priority":2,"issue_type":"feature","description":"fixture body - pool cap queueing test","status":"open","labels":["story:approved","lane:small"],"assignee":null,"created_at":"2026-06-%sT00:00:00Z","metadata":{%s}}' "$1" "$1" "$2" "$_md"
}
# Same bead as it looks on the NEXT sweep: the first cap hit left gc.routed_to durably set.
CAPQ_WA_ROUTED_FX='[{"id":"wa-capq2","title":"Fixture wa-worker ja roteada (ga-in9ebr)","priority":2,"issue_type":"feature","description":"fixture body - pool cap queueing test","status":"open","labels":["story:approved","lane:small"],"assignee":null,"created_at":"2026-06-16T00:00:00Z","metadata":{"story.rig":"whatsapp_automation","gc.routed_to":"wa-worker"}}]'
CAPQ_PS_ROUTED_FX='[{"id":"ps-capq2","title":"Fixture ps-worker ja roteada (ga-in9ebr)","priority":2,"issue_type":"feature","description":"fixture body - pool cap queueing test","status":"open","labels":["story:approved","lane:small"],"assignee":null,"created_at":"2026-06-16T00:00:00Z","metadata":{"story.rig":"property_scrapers","gc.routed_to":"ps-worker"}}]'

echo "Scenario CAPQ-A (ga-in9ebr): wa-worker pool AT cap → bead is queued, NOT marked in-flight/dispatched, no dispatch comment, no spawn"
LOG_CQA="$(run_capq_dispatch "$CAPQ_WA_FX" 4 0)"
if echo "$LOG_CQA" | grep "wa-worker pool at session cap" >/dev/null; then
  ok "CAPQ-A: harness reached the real wa-worker cap branch (not a vacuous pass)"
else
  bad "CAPQ-A: the wa-worker cap branch was NEVER reached — harness broken, the assertions below prove nothing"
fi
[ "$(capq_n 'label add wa-capq1 story:in-flight')" = "0" ] \
  && ok "CAPQ-A: story:in-flight NOT written for a bead no worker was assigned" \
  || bad "CAPQ-A: story:in-flight WAS written at pool cap — false 'em execução' (ga-in9ebr)"
[ "$(capq_n 'label add wa-capq1 pilot:dispatched')" = "0" ] \
  && ok "CAPQ-A: pilot:dispatched NOT written" \
  || bad "CAPQ-A: pilot:dispatched WAS written at pool cap (ga-in9ebr)"
[ "$(capq_n 'Pilot dispatched builder')" = "0" ] \
  && ok "CAPQ-A: no 'Pilot dispatched builder' comment posted" \
  || bad "CAPQ-A: a 'Pilot dispatched builder' comment WAS posted at pool cap (ga-in9ebr)"
[ ! -f "$STATE/wa-capq1.inflight" ] \
  && ok "CAPQ-A: bead carries no in-flight state after the sweep" \
  || bad "CAPQ-A: bead ended the sweep in-flight (durable false state)"
[ ! -f "$STATE/wa-capq1.dispatching" ] && grep -q 'released wa-capq1' "$STATE/releases.log" 2>/dev/null \
  && ok "CAPQ-A: claim (pilot:dispatching) was released" \
  || bad "CAPQ-A: claim (pilot:dispatching) NOT released — bead would sit claimed until TTL recovery"
[ "$(capq_n 'set-metadata gc.routed_to=wa-worker')" -ge 1 ] \
  && ok "CAPQ-A: gc.routed_to=wa-worker stamped (bead stays visible to the pool top-up and to worker self-serve)" \
  || bad "CAPQ-A: gc.routed_to=wa-worker NOT stamped — the queued bead would be invisible to top-up (ga-93yxc regression)"
[ "$(capq_n 'unset-metadata gc.routed_to')" = "0" ] \
  && ok "CAPQ-A: gc.routed_to NOT unset" \
  || bad "CAPQ-A: gc.routed_to was unset — the queued bead lost its pool commitment"
[ "$(capq_n 'update wa-capq1 .*--assignee')" = "0" ] \
  && ok "CAPQ-A: bead left UNASSIGNED (worker self-claims)" \
  || bad "CAPQ-A: bead was assigned at pool cap — would strand on an owner that does not exist"
[ ! -s "$STATE/session_new.log" ] \
  && ok "CAPQ-A: no wa-worker session spawned above the cap" \
  || bad "CAPQ-A: a session was spawned despite the pool being at cap"
[ "$(capq_n 'unset-metadata pilot.sling_bead')" -ge 1 ] \
  && ok "CAPQ-A: stale Pilot dispatch fingerprint (pilot.sling_bead) cleared — nothing was slung" \
  || bad "CAPQ-A: pilot.sling_bead left on a bead that was never dispatched (the ownership guard would read it as a Pilot dispatch and miss an external crew claim)"
echo "$LOG_CQA" | grep "dispatched=0" >/dev/null \
  && ok "CAPQ-A: sweep summary reports dispatched=0 (no slot consumed by a phantom dispatch)" \
  || bad "CAPQ-A: sweep summary does not report dispatched=0"

echo "Scenario CAPQ-B (ga-in9ebr): ps-worker mirror — pool AT cap → queued, NOT marked in-flight"
LOG_CQB="$(run_capq_dispatch "$CAPQ_PS_FX" 0 2)"
if echo "$LOG_CQB" | grep "ps-worker pool at session cap" >/dev/null; then
  ok "CAPQ-B: harness reached the real ps-worker cap branch"
else
  bad "CAPQ-B: the ps-worker cap branch was NEVER reached — harness broken"
fi
[ "$(capq_n 'label add ps-capq1 story:in-flight')" = "0" ] && [ "$(capq_n 'label add ps-capq1 pilot:dispatched')" = "0" ] && [ "$(capq_n 'Pilot dispatched builder')" = "0" ] \
  && ok "CAPQ-B: ps-worker at cap → no in-flight / dispatched / dispatch comment" \
  || bad "CAPQ-B: ps-worker at cap still marked the bead in-flight/dispatched (ga-in9ebr)"
[ "$(capq_n 'set-metadata gc.routed_to=ps-worker')" -ge 1 ] && [ ! -f "$STATE/ps-capq1.dispatching" ] && [ ! -s "$STATE/session_new.log" ] \
  && ok "CAPQ-B: gc.routed_to=ps-worker kept, claim released, no spawn" \
  || bad "CAPQ-B: ps-worker cap branch left the bead in a bad state (routed_to missing / claim held / spawned)"

echo "Scenario CAPQ-C (ga-in9ebr): CONTROL — pool BELOW cap still dispatches and marks in-flight (no regression)"
LOG_CQC="$(run_capq_dispatch "$CAPQ_WA_FX" 3 0)"
if [ "$(capq_n 'label add wa-capq1 story:in-flight')" -ge 1 ] && [ "$(capq_n 'label add wa-capq1 pilot:dispatched')" -ge 1 ] && [ "$(capq_n 'Pilot dispatched builder')" -ge 1 ]; then
  ok "CAPQ-C: below cap (3<4) → in-flight + dispatched + dispatch comment written"
else
  bad "CAPQ-C: below cap the bead was NOT marked in-flight/dispatched — over-blocking regression"
fi
grep -q 'session new wa-worker' "$STATE/session_new.log" 2>/dev/null \
  && ok "CAPQ-C: below cap a wa-worker session IS spawned" \
  || bad "CAPQ-C: below cap no wa-worker session was spawned"
echo "$LOG_CQC" | grep "dispatched=1" >/dev/null \
  && ok "CAPQ-C: sweep summary reports dispatched=1" \
  || bad "CAPQ-C: sweep summary does not report dispatched=1"

echo "Scenario CAPQ-D (ga-in9ebr AC2): bead ALREADY routed to a full pool is skipped BEFORE the claim — zero writes per sweep"
LOG_CQD="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" 4 0)"
[ "$(capq_n 'label (add|remove) wa-capq2')" = "0" ] && [ "$(capq_n 'update wa-capq2')" = "0" ] && [ "$(capq_n 'comment wa-capq2')" = "0" ] \
  && ok "CAPQ-D: no claim/release/metadata/comment writes on the queued bead (was: claim→cap→release every sweep)" \
  || bad "CAPQ-D: the Pilot still wrote to a bead already queued for a full pool — per-sweep churn (ga-in9ebr AC2)"
echo "$LOG_CQD" | grep "ga-in9ebr: wa-capq2 QUEUED" >/dev/null \
  && ok "CAPQ-D: skip is logged once per bead with the QUEUED marker (greppable)" \
  || bad "CAPQ-D: no 'ga-in9ebr: wa-capq2 QUEUED' line — the skip is invisible in the pilot log"
[ ! -s "$STATE/session_new.log" ] \
  && ok "CAPQ-D: no spawn for the skipped bead" \
  || bad "CAPQ-D: a session was spawned for a bead whose pool is at cap"
LOG_CQD2="$(run_capq_dispatch "$CAPQ_PS_ROUTED_FX" 0 2)"
[ "$(capq_n 'label (add|remove) ps-capq2')" = "0" ] && [ "$(capq_n 'update ps-capq2')" = "0" ] \
  && echo "$LOG_CQD2" | grep "ga-in9ebr: ps-capq2 QUEUED" >/dev/null \
  && ok "CAPQ-D: ps-worker mirror — routed bead at a full ps pool is skipped pre-claim with zero writes" \
  || bad "CAPQ-D: ps-worker mirror — routed bead at a full ps pool still churned or was not logged"

echo "Scenario CAPQ-E (ga-in9ebr): a routed bead whose pool has ROOM is NOT skipped (pre-claim skip only on positive at-cap evidence)"
LOG_CQE="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" 3 0)"
[ "$(capq_n 'label add wa-capq2 story:in-flight')" -ge 1 ] && grep -q 'session new wa-worker' "$STATE/session_new.log" 2>/dev/null \
  && ! echo "$LOG_CQE" | grep "ga-in9ebr: wa-capq2 QUEUED" >/dev/null \
  && ok "CAPQ-E: routed bead at wa-worker 3/4 dispatches normally (in-flight + spawn), no QUEUED skip" \
  || bad "CAPQ-E: a routed bead with pool room was skipped or not dispatched — over-blocking"

echo "Scenario CAPQ-F (ga-in9ebr): a full wa pool must NOT starve a candidate for a pool WITH room (no head-of-line blocking)"
# ga-wrjvat: the full-pool bead must head the ordered pool for this to test head-of-line blocking — and it used to get
# there by being P0. Since ga-5fn5p3 a P0/P1 waiting behind a full pool makes every P2+ bead cede in ANY pool on purpose
# (that rule has its own selftest, pilot-dispatcher.priority-yield.selftest.sh), so the ps P2 bead could no longer
# dispatch and this scenario was asserting the opposite of the yield. Same order, no yield: the wa bead stays P2 like the
# ps one and goes first because it is OLDER (priority > type > age, oldest first — ga-9t9acg.2).
CAPQ_MIX_FX="[$(printf '%s' "$CAPQ_WA_ROUTED_FX" | sed 's/^\[//; s/\]$//' | sed 's/2026-06-16T/2026-06-01T/'),$(printf '%s' "$CAPQ_PS_FX" | sed 's/^\[//; s/\]$//')]"
LOG_CQF="$(run_capq_dispatch "$CAPQ_MIX_FX" 4 0)"
if [ "$(capq_n 'label add ps-capq1 story:in-flight')" -ge 1 ] && grep -q 'session new ps-worker' "$STATE/session_new.log" 2>/dev/null \
   && [ "$(capq_n 'label (add|remove) wa-capq2')" = "0" ] && echo "$LOG_CQF" | grep "ga-in9ebr: wa-capq2 QUEUED" >/dev/null; then
  ok "CAPQ-F: the older wa bead (pool full) is skipped; the P2 ps bead (pool has room) still dispatches in the same sweep"
else
  bad "CAPQ-F: the full wa pool blocked (or mis-handled) the ps candidate — head-of-line blocking / over-skip"
fi

echo "Scenario CAPQ-G (ga-in9ebr): a sweep whose ONLY non-dispatch reason is pool saturation is NOT a Pilot stall (no streak, no page)"
LOG_CQG="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" 4 0)"
if [ ! -f "$FIXCITY/.gc/pilot-dispatcher-stall.count" ] && ! echo "$LOG_CQG" | grep "ga-y1m40: dispatched=0 with free slots" >/dev/null; then
  ok "CAPQ-G: saturated pool → no stall streak recorded and no 'Pilot estagnado' path (busy ≠ stalled)"
else
  bad "CAPQ-G: a merely SATURATED pool was counted as a Pilot stall — would page Athos (p4 ntfy) every 15min"
fi
echo "$LOG_CQG" | grep "ga-in9ebr: pool-cap queued this sweep: 1" >/dev/null \
  && ok "CAPQ-G: sweep summary states how many candidates were queued by the pool cap" \
  || bad "CAPQ-G: no 'pool-cap queued this sweep' summary — saturation is invisible in the pilot log"
echo "$LOG_CQG" | grep "ga-in9ebr: POOL-SATURATED sweep" >/dev/null \
  && ok "CAPQ-G: the sweep logs the POOL-SATURATED marker that imparavel-check & co. read (busy pool != stall)" \
  || bad "CAPQ-G: no POOL-SATURATED marker — other detectors cannot tell a busy pool from a stall"
LOG_CQG2="$(run_capq_dispatch "$CAPQ_PS_ROUTED_FX" 0 2)"
if [ ! -f "$FIXCITY/.gc/pilot-dispatcher-stall.count" ] && echo "$LOG_CQG2" | grep "ga-in9ebr: POOL-SATURATED sweep" >/dev/null; then
  ok "CAPQ-G: ps-worker mirror — a saturated ps pool is not a stall either (marker logged, no streak)"
else
  bad "CAPQ-G: ps-worker mirror — a merely saturated ps pool was counted as a stall or left no marker"
fi

echo "Scenario CAPQ-I (ga-in9ebr): UNREADABLE live count → no pre-claim skip (only POSITIVE evidence skips) and the blind spot is ANNOUNCED, not silent"
LOG_CQI="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" "" "" "session-list-is-not-json")"
_cqi_warns=$(printf '%s\n' "$LOG_CQI" | grep -c 'ga-in9ebr: cannot read the wa-worker live session count') || _cqi_warns=0
[ "$_cqi_warns" = "1" ] \
  && ok "CAPQ-I: the unreadable probe is announced exactly once per sweep (visible fail-open, not silent)" \
  || bad "CAPQ-I: expected exactly ONE 'cannot read the wa-worker live session count' warning, saw $_cqi_warns"
echo "$LOG_CQI" | grep "ga-in9ebr: wa-capq2 QUEUED" >/dev/null \
  && bad "CAPQ-I: a bead was skipped on an UNREADABLE count — a blind probe must never suppress a dispatch" \
  || ok "CAPQ-I: no skip on an unreadable count"
# ga-5je3zv: this used to assert the bead was CLAIMED here ("fell through to dispatch_one"). That was true, and
# it was the defect: since ga-oa004t dispatch_one() fails CLOSED on the same sticky unreadable flag, so the claim
# could only ever end in claim → ~1 min of prompt assembly → release, for EVERY candidate (85 times in 79 min on
# 2026-09-30, zero spawns). The pre-claim probe still never SKIPS a bead on a guess (no "QUEUED" line above) — it
# HALTS the dispatch phase, and the bead stays exactly as it was: unclaimed, story:approved, gc.routed_to kept.
[ "$(capq_n 'label add wa-capq2 pilot:dispatching')" = "0" ] \
  && ok "CAPQ-I: the routed bead was NOT claimed on an unreadable count (ga-5je3zv) — dispatch_one() cannot spawn without the count, so the claim → assemble → release churn is what the halt removes" \
  || bad "CAPQ-I: the routed bead was claimed although the count was unreadable — the pre-claim probe must halt the dispatch phase instead (ga-5je3zv)"
echo "$LOG_CQI" | grep "ga-5je3zv: dispatch phase HALTED for the rest of this sweep (session-count-unreadable)" >/dev/null \
  && ok "CAPQ-I: the halt is announced in the log (the blind spot is not silent)" \
  || bad "CAPQ-I: no 'dispatch phase HALTED … (session-count-unreadable)' line — a halted sweep would look like an idle one"
[ ! -s "$STATE/session_new.log" ] \
  && ok "CAPQ-I: nothing was spawned" \
  || bad "CAPQ-I: a worker session was spawned on an unreadable count"

echo "Scenario CAPQ-I2 (ga-in9ebr): an UNREADABLE live count is probed ONCE per pool per sweep — each routed candidate must not pay another failing probe"
# Relational, so it does not depend on how many `gc session list` calls dispatch_one() itself makes per
# candidate: with the pre-claim skip ON the probe count may grow with the candidate count by exactly as much
# as with it OFF (0 pre-claim probes). A per-candidate retry of the failed pre-claim probe adds +1 per candidate.
capq_mkfx() { printf '%s' "$CAPQ_WA_ROUTED_FX" | sed "s/wa-capq2/$1/; s/\"created_at\":\"2026-06-16/\"created_at\":\"2026-06-$2/" | sed 's/^\[//; s/\]$//'; }
CAPQ_NC1="[$(capq_mkfx wa-nc4 16)]"
CAPQ_NC3="[$(capq_mkfx wa-nc4 16),$(capq_mkfx wa-nc5 17),$(capq_mkfx wa-nc6 18)]"
capq_sl_calls() { local _c; _c=$(wc -l < "$STATE/session_list.calls" 2>/dev/null | tr -d ' ') || _c=0; printf '%s' "${_c:-0}"; }
run_capq_dispatch "$CAPQ_NC1" "" "" "session-list-is-not-json" 0 1 >/dev/null; _nc_on1=$(capq_sl_calls)
_nc_log3="$(run_capq_dispatch "$CAPQ_NC3" "" "" "session-list-is-not-json" 0 1)"; _nc_on3=$(capq_sl_calls)
run_capq_dispatch "$CAPQ_NC1" "" "" "session-list-is-not-json" 0 0 >/dev/null; _nc_off1=$(capq_sl_calls)
run_capq_dispatch "$CAPQ_NC3" "" "" "session-list-is-not-json" 0 0 >/dev/null; _nc_off3=$(capq_sl_calls)
# ga-oa004t: the budget is now STRONGER than "once per pool". A sticky per-sweep flag (_PLSC_UNREADABLE) makes
# every gate fail FAST once ONE probe has failed, so the number of `gc session list` calls no longer grows with
# the candidate count AT ALL, with the pre-claim skip on or off. (It used to grow +1 per candidate through
# dispatch_one()'s own fail-open re-probe — the very probe that read a timeout as "0 live" and spawned.) A flat
# count could also mean the candidates never reached dispatch_one(), so "not vacuous" is proven twice: the
# counter read real calls, AND the candidates' claim counts are pinned for the last run (OFF, $STATE still holds
# its bd calls).
#
# ga-5je3zv: the claim counts changed on purpose. Before, ALL 3 candidates were claimed, refused at dispatch_one()'s
# fail-closed gate and released — the claim → assemble → release churn that held the StartInterval for 79 min on
# 2026-09-30. Now an unreadable count HALTS the dispatch phase: with the pre-claim skip ON the probe fails on the
# first routed candidate and NONE is claimed (asserted below); with it OFF the first candidate is the one that
# finds out (in dispatch_one()) and ONLY it is claimed.
if [ "$_nc_on1" -gt 0 ] 2>/dev/null && [ "$_nc_off1" -gt 0 ] 2>/dev/null; then
  ok "CAPQ-I2: harness counted real 'gc session list' calls (on: $_nc_on1→$_nc_on3, off: $_nc_off1→$_nc_off3) — the counter is live"
else
  bad "CAPQ-I2: the session-list call counter read nothing (on: $_nc_on1→$_nc_on3, off: $_nc_off1→$_nc_off3) — the comparison below proves nothing"
fi
_nc_claimed=0
for _nc_id in wa-nc4 wa-nc5 wa-nc6; do
  [ "$(capq_n "label add $_nc_id pilot:dispatching")" -ge 1 ] && _nc_claimed=$((_nc_claimed + 1))
done
# WHICH candidate is the one is not asserted: _top_candidate() ranks equal-priority beads by the city-wide work
# order (scripts/work-order.sh; ga-9t9acg.2 made it OLDEST-first — it was NEWEST-first via _PILOT_SORT_JQ, which is
# why an earlier draft that hard-coded the oldest (wa-nc4) failed once and this assertion stopped naming one).
# The tiebreak is a product policy that has already changed once; the property under test is "ONE claim, then the
# phase halts".
[ "$_nc_claimed" = "1" ] \
  && ok "CAPQ-I2: with the pre-claim skip OFF exactly ONE candidate reached dispatch_one() and found the count unreadable — the other 2 were never claimed (ga-5je3zv halt; was: all 3)" \
  || bad "CAPQ-I2: $_nc_claimed of 3 candidates were claimed with the pre-claim skip OFF — expected exactly 1; the dispatch phase should halt on the first unreadable count"
_nc_on_claimed=0
run_capq_dispatch "$CAPQ_NC3" "" "" "session-list-is-not-json" 0 1 >/dev/null
for _nc_id in wa-nc4 wa-nc5 wa-nc6; do
  [ "$(capq_n "label add $_nc_id pilot:dispatching")" -ge 1 ] && _nc_on_claimed=$((_nc_on_claimed + 1))
done
[ "$_nc_on_claimed" = "0" ] \
  && ok "CAPQ-I2: with the pre-claim skip ON none of the 3 routed candidates is claimed — the probe failing for the first halts the phase before any claim" \
  || bad "CAPQ-I2: $_nc_on_claimed of 3 routed candidates were claimed on an unreadable count with the pre-claim skip ON — the halt did not fire before the claim"
[ "$_nc_on3" = "$_nc_on1" ] && [ "$_nc_off3" = "$_nc_off1" ] \
  && ok "CAPQ-I2: extra routed candidates add NO 'session list' probe at all (on: $_nc_on1→$_nc_on3, off: $_nc_off1→$_nc_off3) — after one unreadable probe every later gate fails fast" \
  || bad "CAPQ-I2: probe count grew with the candidate count (on: $_nc_on1→$_nc_on3, off: $_nc_off1→$_nc_off3) — a failing probe is re-paid per candidate, so a hung list stalls the sweep"
_nc_warns=$(printf '%s\n' "$_nc_log3" | grep -c 'ga-in9ebr: cannot read the wa-worker live session count') || _nc_warns=0
[ "$_nc_warns" = "1" ] \
  && ok "CAPQ-I2: with 3 routed candidates the unreadable-count warning is still announced exactly ONCE per sweep (the dedupe holds)" \
  || bad "CAPQ-I2: expected exactly ONE unreadable-count warning across 3 routed candidates, saw $_nc_warns"

echo "Scenario CAPQ-J (ga-in9ebr): a lane loop CUT SHORT by the Dolt back-off is NOT 'saturation' — the stall streak must still count"
CAPQ_TWO_FX="[$(printf '%s' "$CAPQ_WA_FX" | sed 's/^\[//; s/\]$//' | sed 's/"priority":2/"priority":0/'),$(printf '%s' "$CAPQ_WA2_FX" | sed 's/^\[//; s/\]$//')]"
LOG_CQJ="$(run_capq_dispatch "$CAPQ_TWO_FX" 4 0 "" 1)"
echo "$LOG_CQJ" | grep "Dolt saturated mid-sweep" >/dev/null \
  && ok "CAPQ-J: harness cut the lane loop short with a candidate still waiting (not a vacuous pass)" \
  || bad "CAPQ-J: the mid-sweep Dolt back-off never fired — the scenario proves nothing"
echo "$LOG_CQJ" | grep "ga-in9ebr: wa-worker pool at session cap" >/dev/null \
  && ok "CAPQ-J: the first candidate WAS cap-queued before the loop was cut (so POOL_CAP_QUEUED>0)" \
  || bad "CAPQ-J: no cap-queue happened — the scenario cannot distinguish 'saturated' from 'cut short'"
if [ -f "$FIXCITY/.gc/pilot-dispatcher-stall.count" ] && echo "$LOG_CQJ" | grep "ga-y1m40: dispatched=0 with free slots" >/dev/null; then
  ok "CAPQ-J: cut-short sweep still counts toward the stall streak (a hot Dolt is a real stall, not 'busy pool')"
else
  bad "CAPQ-J: a sweep CUT SHORT by Dolt back-off was classified as pool saturation — a real stall would be hidden"
fi

echo "Scenario CAPQ-I3 (ga-in9ebr): a gc ERROR ENVELOPE ({\"ok\":false}) is UNKNOWN, never a known zero — announced, and no skip"
# A failing `gc … --json` still prints an envelope that parses as valid JSON; a naive `.sessions | length`
# reads it as "0 sessions" — indistinguishable from a genuinely empty pool (ga-07509's own lesson).
LOG_CQI3="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" "" "" '{"ok":false,"error":{"code":"native_store_unavailable","message":"sessions unavailable"}}')"
_cqi3_w=$(printf '%s\n' "$LOG_CQI3" | grep -c 'ga-in9ebr: cannot read the wa-worker live session count') || _cqi3_w=0
[ "$_cqi3_w" = "1" ] \
  && ok "CAPQ-I3: an error envelope is announced as an unreadable count (was: silently read as a KNOWN 0)" \
  || bad "CAPQ-I3: expected exactly ONE unreadable-count warning for an error envelope, saw $_cqi3_w — it was read as a known zero"

# ── Scenario CAPQ-P/Q (ga-oa004t): the dispatch_one() spawn gate is FAIL-CLOSED ─────────────────────────
# CAPQ-I/I3 above prove the PRE-claim probe announces an unreadable count and does not skip. Their comments
# lean on "dispatch_one() re-checks fresh" as the safety net — but that fresh re-check was itself
# `timeout 10 gc session list | jq … || echo "0"`: a probe that timed out (7–10s measured under load 55+)
# read as "0 live" and the bead was SPAWNED past the cap (2026-09-25: wa-worker at 5 active, cap 2 →
# swap 9 GB → disk 4.4 GB). Unreadable must mean "do not spawn", and must read as a FAULT, not as a busy pool.
# ga-5je3zv: the fixture is a FIRST-SIGHT bead (CAPQ_WA_FX, no gc.routed_to), not the routed one this scenario
# used to run on. A routed bead no longer REACHES dispatch_one() under an unreadable count — the pre-claim probe
# halts the dispatch phase first (CAPQ-I, HALT-A below) — so it would leave dispatch_one()'s own fail-closed gate
# (the defence in depth this scenario pins) untested. A first-sight bead is exactly the one the pre-claim probe
# cannot know about, so it is the one that still gets here.
echo "Scenario CAPQ-P (ga-oa004t): an UNREADABLE live count at dispatch_one() spawns NOTHING — claim released, bead NOT in-flight, and the sweep is a FAULT (failed_other), not 'pool saturation'"
LOG_CQP="$(run_capq_dispatch "$CAPQ_WA_FX" "" "" "session-list-is-not-json")"
if [ "$(capq_n 'label add wa-capq1 pilot:dispatching')" -ge 1 ]; then
  ok "CAPQ-P: harness reached dispatch_one (the bead was claimed) — not a vacuous pass"
else
  bad "CAPQ-P: the bead was never claimed — dispatch_one() was not reached, the assertions below prove nothing"
fi
[ ! -s "$STATE/session_new.log" ] \
  && ok "CAPQ-P: NO 'gc session new' was issued on an unreadable count (was: read as 0 live → spawned)" \
  || bad "CAPQ-P: a worker session was SPAWNED although the live count could not be read (fail-open) — $(tr '\n' '|' < "$STATE/session_new.log")"
echo "$LOG_CQP" | grep -E 'ga-oa004t: cannot read the (global variable-session|wa-worker live session) count' >/dev/null \
  && ok "CAPQ-P: the refusal is announced in the log (ga-oa004t), not silent" \
  || bad "CAPQ-P: no 'ga-oa004t: cannot read the … count' line — an unreadable probe would be invisible"
[ "$(capq_n 'label add wa-capq1 story:in-flight')" = "0" ] && [ "$(capq_n 'label add wa-capq1 pilot:dispatched')" = "0" ] \
  && ok "CAPQ-P: the bead is NOT marked in-flight/dispatched (no worker was assigned)" \
  || bad "CAPQ-P: the bead was marked in-flight/dispatched with no worker behind it (false 'em execução')"
[ ! -f "$STATE/wa-capq1.dispatching" ] && grep -q 'released wa-capq1' "$STATE/releases.log" 2>/dev/null \
  && ok "CAPQ-P: the claim (pilot:dispatching) was RELEASED" \
  || bad "CAPQ-P: the claim was NOT released — the bead would sit claimed until the TTL recovery"
[ "$(capq_n 'set-metadata gc.routed_to=wa-worker')" -ge 1 ] && [ "$(capq_n 'unset-metadata gc.routed_to')" = "0" ] \
  && ok "CAPQ-P: gc.routed_to=wa-worker stays SET (the pool top-up / worker self-serve still see the bead)" \
  || bad "CAPQ-P: gc.routed_to was not kept — the bead would drop out of the pool queue"
if echo "$LOG_CQP" | grep "POOL-SATURATED sweep" >/dev/null; then
  bad "CAPQ-P: a sweep that could not READ the count was reported as POOL-SATURATED ('backpressure, not a stall') — a dead session list would hide from the stall gate"
else
  ok "CAPQ-P: NOT reported as pool saturation (a dead probe is not a busy pool)"
fi
_cqp_ev=$(grep '"event":"pilot_sweep"' "$FIXCITY/.gc/pilot-dispatcher.jsonl" 2>/dev/null | tail -1)
if [ -n "$_cqp_ev" ] && [ "$(printf '%s' "$_cqp_ev" | jq -r '.failed_other')" -ge 1 ] 2>/dev/null && [ "$(printf '%s' "$_cqp_ev" | jq -r '.queued_pool_cap + .queued_global_cap')" = "0" ] 2>/dev/null; then
  ok "CAPQ-P: the pilot_sweep event files it under failed_other and NOT under a *_queued bucket"
else
  bad "CAPQ-P: the pilot_sweep event does not classify the unreadable-count outcome as failed_other (event: ${_cqp_ev:-<none>})"
fi

echo "Scenario CAPQ-P2 (control, ga-oa004t): a READABLE empty list through the SAME real probe path still spawns — the fail-closed gate does not over-block"
LOG_CQP2="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" "" "" '{"sessions":[]}')"
if grep -q 'session new wa-worker' "$STATE/session_new.log" 2>/dev/null && [ "$(capq_n 'label add wa-capq2 story:in-flight')" -ge 1 ]; then
  ok "CAPQ-P2: readable empty pool (real gc-session-list probe, no seam) → the worker IS spawned and the bead goes in-flight"
else
  bad "CAPQ-P2: a readable empty pool did NOT spawn — the fail-closed change over-blocks (log: $(echo "$LOG_CQP2" | grep -E 'ga-oa004t|ga-mfeip' | head -3 | tr '\n' '|'))"
fi
echo "$LOG_CQP2" | grep 'ga-oa004t path=dispatch_one' >/dev/null \
  && ok "CAPQ-P2: the spawn log line names the path that opened the session (path=dispatch_one)" \
  || bad "CAPQ-P2: the spawn is not attributed to a path — 'which path opened this session' stays unanswerable"

echo "Scenario CAPQ-Q (ga-oa004t): a start-pending session is LIVE — 3 active + 1 start-pending at max=4 is a FULL pool, so the candidate is QUEUED, not spawned"
CAPQ_SL_START_PENDING='{"sessions":[{"id":"s1","alias":"wa-worker-1","template":"wa-worker","state":"active","closed":false},{"id":"s2","alias":"wa-worker-2","template":"wa-worker","state":"active","closed":false},{"id":"s3","alias":"wa-worker-3","template":"wa-worker","state":"active","closed":false},{"id":"s4","alias":"wa-worker-4","template":"wa-worker","state":"start-pending","closed":false}]}'
LOG_CQQ="$(run_capq_dispatch "$CAPQ_WA_FX" "" "" "$CAPQ_SL_START_PENDING")"
if echo "$LOG_CQQ" | grep -E 'wa-worker pool at session cap \(4 active/creating >= 4 max\)' >/dev/null && [ ! -s "$STATE/session_new.log" ]; then
  ok "CAPQ-Q: 3 active + 1 start-pending counts as 4/4 → QUEUED at the cap, no 'gc session new' (was: 3 < 4 → spawned a 5th)"
else
  bad "CAPQ-Q: start-pending was not counted as live — a pool with 4 live sessions still spawned (log: $(echo "$LOG_CQQ" | grep -E 'session cap|spawning wa-worker' | head -2 | tr '\n' '|'))"
fi

echo "Scenario CAPQ-L (ga-in9ebr): PILOT_POOL_CAP_PRECLAIM_SKIP=0 disables ONLY the pre-claim skip — the bead is still QUEUED honestly (claim → cap → release), never in-flight"
LOG_CQL="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" 4 0 "" 0 0)"
if [ "$(capq_n 'label add wa-capq2 pilot:dispatching')" -ge 1 ] && ! echo "$LOG_CQL" | grep "ga-in9ebr: wa-capq2 QUEUED" >/dev/null; then
  ok "CAPQ-L: with the knob off the routed bead IS claimed (no pre-claim skip)"
else
  bad "CAPQ-L: the kill switch did not disable the pre-claim skip"
fi
echo "$LOG_CQL" | grep "wa-worker pool at session cap.*QUEUED wa-capq2" >/dev/null \
  && ok "CAPQ-L: ...and the post-claim cap branch still queued it" \
  || bad "CAPQ-L: with the pre-claim skip off the post-claim cap branch did not queue the bead"
[ "$(capq_n 'label add wa-capq2 story:in-flight')" = "0" ] && [ "$(capq_n 'label add wa-capq2 pilot:dispatched')" = "0" ] \
  && ok "CAPQ-L: ...and it is still NOT marked in-flight/dispatched (the kill switch only re-adds the churn, never the false state)" \
  || bad "CAPQ-L: the bead was marked in-flight/dispatched with the pre-claim skip off"

echo "Scenario CAPQ-M (ga-in9ebr): the per-sweep pool count is bumped after this script's own spawn — 3/4 live + TWO routed beads → ONE spawn, the other QUEUED pre-claim"
CAPQ_M2="[$(capq_bead wa-cm1 10 wa-worker whatsapp_automation),$(capq_bead wa-cm2 11 wa-worker whatsapp_automation)]"
LOG_CQM="$(run_capq_dispatch "$CAPQ_M2" 3 0)"
_cqm_spawns=$(grep -c 'session new wa-worker' "$STATE/session_new.log" 2>/dev/null) || _cqm_spawns=0
[ "$_cqm_spawns" = "1" ] \
  && ok "CAPQ-M: exactly ONE wa-worker session spawned for two routed beads with a single free slot" \
  || bad "CAPQ-M: $_cqm_spawns wa-worker sessions spawned for a single free slot — the per-sweep count was not bumped after the spawn"
echo "$LOG_CQM" | grep -E "ga-in9ebr: wa-cm[12] QUEUED" >/dev/null \
  && ok "CAPQ-M: the second routed bead was QUEUED pre-claim once the first spawn filled the pool" \
  || bad "CAPQ-M: the second routed bead was not queued after the pool filled"

echo "Scenario CAPQ-N (ga-in9ebr): FIVE first-sight WA beads meet a full pool — every one is QUEUED via the cap branch (none deferred for lack of a builder slot), and the sweep is saturation, not a stall"
# dispatch_one() reserves a virtual wa-worker-N slot BEFORE the cap check; without giving it back the 5th bead
# hits "all crew busy/used this sweep … deferring" (a plain return 1 = a real non-queue failure).
CAPQ_N5="[$(capq_bead wa-nq1 10 '' whatsapp_automation),$(capq_bead wa-nq2 11 '' whatsapp_automation),$(capq_bead wa-nq3 12 '' whatsapp_automation),$(capq_bead wa-nq4 13 '' whatsapp_automation),$(capq_bead wa-nq5 14 '' whatsapp_automation)]"
LOG_CQN="$(run_capq_dispatch "$CAPQ_N5" 4 0)"
_cqn_q=$(printf '%s\n' "$LOG_CQN" | grep -c 'wa-worker pool at session cap.*QUEUED wa-nq') || _cqn_q=0
[ "$_cqn_q" = "5" ] \
  && ok "CAPQ-N: all 5 first-sight beads were QUEUED through the cap branch" \
  || bad "CAPQ-N: only $_cqn_q of 5 first-sight beads reached the cap branch — the rest were deferred for lack of a builder slot"
echo "$LOG_CQN" | grep "all crew busy/used this sweep" >/dev/null \
  && bad "CAPQ-N: a first-sight bead was deferred with 'all crew busy/used' — a slot reserved by a bead that only QUEUED was not given back" \
  || ok "CAPQ-N: no first-sight bead was deferred for lack of a builder slot"
if echo "$LOG_CQN" | grep "ga-in9ebr: POOL-SATURATED sweep" >/dev/null && [ ! -f "$FIXCITY/.gc/pilot-dispatcher-stall.count" ]; then
  ok "CAPQ-N: the 5-bead sweep is POOL-SATURATED (marker logged, no stall streak)"
else
  bad "CAPQ-N: the 5-bead saturated sweep was counted as a stall (or left no marker) — the deferred bead read as a real failure"
fi

echo "Scenario CAPQ-O (ga-in9ebr): the combined ga-jezvn GLOBAL cap is saturation too — same accounting as the per-pool cap (no false stall)"
LOG_CQO="$(run_capq_dispatch "$CAPQ_WA_FX" 0 0 "" 0 1 1 6)"
echo "$LOG_CQO" | grep "ga-jezvn: GLOBAL variable-session cap hit" >/dev/null \
  && ok "CAPQ-O: harness reached the real global-cap branch (not a vacuous pass)" \
  || bad "CAPQ-O: the global-cap branch was NEVER reached — the assertions below prove nothing"
[ "$(capq_n 'label add wa-capq1 story:in-flight')" = "0" ] \
  && ok "CAPQ-O: the global-cap release still leaves the bead un-marked (unchanged behavior)" \
  || bad "CAPQ-O: story:in-flight was written under the global cap"
if echo "$LOG_CQO" | grep "ga-in9ebr: POOL-SATURATED sweep" >/dev/null && [ ! -f "$FIXCITY/.gc/pilot-dispatcher-stall.count" ]; then
  ok "CAPQ-O: a global-cap-saturated sweep is logged POOL-SATURATED and does not feed the stall streak"
else
  bad "CAPQ-O: a global-cap-saturated sweep was counted as a Pilot stall (would page every 3 sweeps)"
fi

echo "Scenario CAPQ-P (ga-in9ebr): PILOT_SPAWN_WA_WORKER=0 (nudge-only debug mode) — the pre-claim skip must stay out of its way"
LOG_CQP="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" 4 0 "" 0 1 0)"
echo "$LOG_CQP" | grep "PILOT_SPAWN_WA_WORKER=0 — skipping auto-spawn" >/dev/null \
  && ok "CAPQ-P: harness reached the spawn-disabled branch (not a vacuous pass)" \
  || bad "CAPQ-P: the spawn-disabled branch was never reached — the assertions below prove nothing"
if [ "$(capq_n 'label add wa-capq2 pilot:dispatching')" -ge 1 ] && ! echo "$LOG_CQP" | grep "ga-in9ebr: wa-capq2 QUEUED" >/dev/null; then
  ok "CAPQ-P: with spawning disabled the routed bead is NOT pre-claim skipped (dispatch_one never checks the cap in that mode)"
else
  bad "CAPQ-P: the pre-claim skip fired although PILOT_SPAWN_WA_WORKER=0 — it changed the nudge-only debug mode"
fi

echo "Scenario CAPQ-H (ga-in9ebr): structural — cap branches release + return, never fall through to the in-flight marking"
_capq_wa_block="$(awk '/wa-worker pool at session cap/{f=1} f{print} /spawning wa-worker for/{if(f)exit}' "$DISPATCHER")"
_capq_ps_block="$(awk '/ps-worker pool at session cap/{f=1} f{print} /spawning ps-worker for/{if(f)exit}' "$DISPATCHER")"
for _pool in wa ps; do
  eval "_capq_blk=\"\$_capq_${_pool}_block\""
  if printf '%s' "$_capq_blk" | grep '_pilot_release_pool_cap_queued' >/dev/null && printf '%s' "$_capq_blk" | grep 'return 1' >/dev/null; then
    ok "CAPQ-H: ${_pool}-worker cap branch releases the claim and returns 1 before the in-flight marking"
  else
    bad "CAPQ-H: ${_pool}-worker cap branch does NOT release+return — it still falls through to story:in-flight (ga-in9ebr)"
  fi
done
_capq_lane_block="$(awk '/^dispatch_lane\(\)/{f=1} f{print} /if dispatch_one "\$pick"/{if(f)exit}' "$DISPATCHER")"
printf '%s' "$_capq_lane_block" | grep '_pilot_pool_cap_full_for' >/dev/null \
  && ok "CAPQ-H: dispatch_lane consults the pre-claim pool-cap skip BEFORE dispatch_one" \
  || bad "CAPQ-H: dispatch_lane does not consult the pre-claim skip before dispatch_one — claim churn per sweep (ga-in9ebr AC2)"
has "$DISPATCHER" 'PILOT_POOL_CAP_PRECLAIM_SKIP' "CAPQ-H: pre-claim skip has an env kill switch (PILOT_POOL_CAP_PRECLAIM_SKIP=0 disables it)"
has "$DISPATCHER" 'cannot read the ps-worker live session count' "CAPQ-H: the ps-worker unreadable-count warning exists (mirror of wa-worker)"
has "$DISPATCHER" '^unmark_pool_builder\(\)' "CAPQ-H: unmark_pool_builder exists (a cap-queued bead gives its virtual builder slot back)"
has "$DISPATCHER" 'ga-in9ebr: POOL-SATURATED sweep' "CAPQ-H: the POOL-SATURATED marker line exists (imparavel-check reads it)"

# ── Scenario SWEEP (ga-ov3gow): the per-sweep `pilot_sweep` aggregate event ─────────────────────────────
# Bug ga-ov3gow: pilot-dispatcher.jsonl only ever got a `pilot_dispatch` line from the END of dispatch_one(), so a
# pool/global cap queue, a failed spawn, a failed sling or a guard refusal (`DISPATCH_RESULT=...; return 1`) left NO
# trace — the painel's "Sucesso" tile could not see saturation or failure. Mayor's decision: ONE aggregate event
# per sweep, as its OWN type `pilot_sweep` — never new `result` values inside pilot_dispatch, which the painel's
# Ritmo / sparkline / lane split / Sucesso all count as dispatches (daemons/painel_visibilidade.py
# _load_pilot_activity filters on event == "pilot_dispatch").
# The emitter's classification, accounting and portability are proven fast in
# pilot-dispatcher.sweep-event.selftest.sh; THESE are the RUNTIME scenarios — the real dispatch_one → dispatch_lane →
# emit chain (DRY_RUN=0, rig-native arm, on the CAPQ harness above). A wiring bug (DISPATCH_RESULT invisible to the
# caller, a path that never notes its outcome) only shows here. Every scenario carries a vacuity guard: a log line
# proving the branch it claims to exercise really ran. Text checks read the log through a here-string, never
# `echo "$LOG" | grep -q`: under this file's pipefail the reader exits at the first match and the writer's SIGPIPE
# turns a successful match into a failure (measured 15% false negatives).
SWEEP_JSONL="$FIXCITY/.gc/pilot-dispatcher.jsonl"
sweep_n() { local _c; _c=$(jq -s --arg e "$1" '[.[] | select(.event==$e)] | length' "$SWEEP_JSONL" 2>/dev/null) || _c=0; printf '%s' "${_c:-0}"; }
sweep_expect() { # <jq expr over the LAST pilot_sweep line> <expected, compact JSON> <description>
  local _g
  _g="$(jq -sc '[.[] | select(.event=="pilot_sweep")] | (.[-1] // {}) | '"$1" "$SWEEP_JSONL" 2>/dev/null)"
  if [ "$_g" = "$2" ]; then ok "$3"; else bad "$3 — expected $2, got ${_g:-<no output>}"; fi
}
SWEEP_CLOSES='(.candidates == (.dispatched + .queued_pool_cap + .queued_global_cap + .spawn_failed + ([.refused_by_guard[]] | add // 0) + .failed_other + .unclassified))'

echo "Scenario SWEEP-A (ga-ov3gow): pool at cap — a ROUTED bead (pre-claim skip) AND a first-sight bead (in-arm cap) → ONE pilot_sweep line, queued_pool_cap=2, NO pilot_dispatch line"
SWEEP_A_FX="[$(capq_bead wa-swa1 10 wa-worker whatsapp_automation),$(capq_bead wa-swa2 11 '' whatsapp_automation)]"
LOG_SWA="$(run_capq_dispatch "$SWEEP_A_FX" 4 0)"
if grep -q "ga-in9ebr: wa-swa1 QUEUED" <<< "$LOG_SWA" && grep -q "wa-worker pool at session cap.*QUEUED wa-swa2" <<< "$LOG_SWA"; then
  ok "SWEEP-A: harness reached BOTH queue paths (the pre-claim skip and the in-arm cap) — not a vacuous pass"
else
  bad "SWEEP-A: the harness did not reach both queue paths — the assertions below prove nothing"
fi
[ "$(sweep_n pilot_sweep)" = "1" ] \
  && ok "SWEEP-A: exactly ONE pilot_sweep line for the sweep (not one per queued bead)" \
  || bad "SWEEP-A: expected exactly one pilot_sweep line, got $(sweep_n pilot_sweep) — before ga-ov3gow a queued sweep left NO trace at all"
sweep_expect '.candidates' '2'          "SWEEP-A: both queued beads counted as evaluated candidates"
sweep_expect '.queued_pool_cap' '2'     "SWEEP-A: queued_pool_cap=2 — the pre-claim path AND the in-arm path land in the SAME bucket"
sweep_expect '.queued_global_cap' '0'   "SWEEP-A: … and none is attributed to the global cap"
sweep_expect '.dispatched' '0'          "SWEEP-A: dispatched=0"
sweep_expect '.pool_saturated' '1'      "SWEEP-A: pool_saturated=1 (the ga-in9ebr predicate — a busy pool, not a stall)"
sweep_expect '.results' '{"rig_native_pool_session_cap_queued":2}' "SWEEP-A: results carries the per-name truth"
sweep_expect "$SWEEP_CLOSES" 'true'     "SWEEP-A: the buckets add up to candidates"
[ "$(sweep_n pilot_dispatch)" = "0" ] \
  && ok "SWEEP-A: NO pilot_dispatch line — a queue is not a dispatch (Ritmo / sparkline / Sucesso stay honest)" \
  || bad "SWEEP-A: a pilot_dispatch line was written for beads that only QUEUED — it would inflate the painel's Ritmo"

echo "Scenario SWEEP-B (ga-ov3gow): a MIXED sweep — one dispatched, one queued, one spawn that FAILED — each in its own bucket; only the dispatched bead leaves a pilot_dispatch line"
SWEEP_B_FX="[$(capq_bead wa-swb1 10 wa-worker whatsapp_automation),$(capq_bead ps-swb1 11 '' property_scrapers),$(capq_bead ps-swb2 12 '' property_scrapers)]"
CAPQ_FAIL_SPAWN_FOR="build ps-swb2:"
LOG_SWB="$(run_capq_dispatch "$SWEEP_B_FX" 4 0)"
CAPQ_FAIL_SPAWN_FOR=""
if grep -q "ga-in9ebr: wa-swb1 QUEUED" <<< "$LOG_SWB" && grep -q "ps-worker session spawned for ps-swb1" <<< "$LOG_SWB" \
   && grep -q "Could not spawn ps-worker for ps-swb2" <<< "$LOG_SWB"; then
  ok "SWEEP-B: harness reached all three paths (queued pre-claim, spawned OK, spawn FAILED) — not a vacuous pass"
else
  bad "SWEEP-B: the harness did not reach all three paths — the assertions below prove nothing"
fi
[ "$(sweep_n pilot_sweep)" = "1" ] && ok "SWEEP-B: exactly ONE pilot_sweep line" || bad "SWEEP-B: expected one pilot_sweep line, got $(sweep_n pilot_sweep)"
sweep_expect '.candidates' '3'          "SWEEP-B: 3 candidates evaluated"
sweep_expect '.dispatched' '1'          "SWEEP-B: dispatched=1"
sweep_expect '.queued_pool_cap' '1'     "SWEEP-B: queued_pool_cap=1"
sweep_expect '.spawn_failed' '1'        "SWEEP-B: spawn_failed=1 — a spawn that failed is no longer invisible"
sweep_expect '.failed_other' '0'        "SWEEP-B: failed_other=0 (the spawn failure is not double-counted)"
sweep_expect '.unclassified' '0'        "SWEEP-B: unclassified=0 (every non-dispatch here NAMED its reason — DISPATCH_RESULT reached the caller)"
sweep_expect '.pool_saturated' '0'      "SWEEP-B: pool_saturated=0 (something dispatched — not saturation)"
sweep_expect '.results' '{"rig_native_ok":1,"rig_native_pool_session_cap_queued":1,"rig_native_spawn_failed":1}' "SWEEP-B: results carries all three names"
sweep_expect "$SWEEP_CLOSES" 'true'     "SWEEP-B: the buckets add up to candidates"
_swb_pd="$(jq -sc '[.[] | select(.event=="pilot_dispatch") | [.story_id, .result]]' "$SWEEP_JSONL" 2>/dev/null)"
[ "$_swb_pd" = '[["ps-swb1","rig_native_ok"]]' ] \
  && ok "SWEEP-B: the pilot_dispatch stream is UNCHANGED — one line, for the bead that really dispatched, result rig_native_ok" \
  || bad "SWEEP-B: pilot_dispatch stream changed — expected [[\"ps-swb1\",\"rig_native_ok\"]], got $_swb_pd"
grep -q "Pilot sweep complete: dispatched=1" <<< "$LOG_SWB" \
  && ok "SWEEP-B: the event's dispatched matches the log's canonical 'sweep complete: dispatched=1' counter" \
  || bad "SWEEP-B: the sweep-complete counter disagrees with the event"

echo "Scenario SWEEP-C (ga-ov3gow): the combined GLOBAL cap lands in queued_global_cap — apart from the pool cap (different cause, different remedy)"
SWEEP_C_FX="[$(capq_bead wa-swc1 10 '' whatsapp_automation),$(capq_bead ps-swc1 11 '' property_scrapers)]"
LOG_SWC="$(run_capq_dispatch "$SWEEP_C_FX" 0 0 "" 0 1 1 6)"
grep -q "ga-jezvn: GLOBAL variable-session cap hit" <<< "$LOG_SWC" \
  && ok "SWEEP-C: harness reached the real global-cap branch (not a vacuous pass)" \
  || bad "SWEEP-C: the global-cap branch was NEVER reached — the assertions below prove nothing"
sweep_expect '.queued_global_cap' '2'   "SWEEP-C: queued_global_cap=2 (both beads, wa and ps)"
sweep_expect '.queued_pool_cap' '0'     "SWEEP-C: queued_pool_cap=0 — the two causes are not merged"
sweep_expect '.dispatched' '0'          "SWEEP-C: dispatched=0"
sweep_expect '.pool_saturated' '1'      "SWEEP-C: a global-cap sweep is saturation too (same predicate as the per-pool cap)"
sweep_expect '.results' '{"rig_native_global_session_cap_queued":2}' "SWEEP-C: results carries the global-cap name"
sweep_expect "$SWEEP_CLOSES" 'true'     "SWEEP-C: the buckets add up to candidates"

# ── Scenario LBC (ga-2hd02v.17): o teto de construtores LOCAIS — wa-worker+ps-worker+gastown.dog no mini (PILOT_LOCAL_BUILDER_MAX) ──────────────────────────
# "Construtores todos no Hetzner" (Athos 19/11): no mini fica UMA vaga de construtor. O pool pode ter vaga e o mini não: a bead que o Pilot ia abrir no mini vira FILA de capacidade (claim liberada, story:approved,
# nada "em execução" sem worker), com o nome local_builder_cap_queued no evento da varredura. A contagem vem da semente PILOT_TEST_LOCAL_BUILDER_COUNT (a leitura de verdade do gc é provada em
# pilot-dispatcher.local-builder-cap.selftest.sh). As funções puras, o top-up, o empréstimo e os mutantes vivem lá; aqui só a cadeia real dispatch_one → dispatch_lane → evento, na harness CAPQ.
echo "Scenario LBC-A (ga-2hd02v.17): wa-worker 1ª vez, pool COM vaga mas o teto LOCAL cheio → FILA: claim liberada, nada em execução, nenhuma sessão, resultado local_builder_cap_queued"
PILOT_LOCAL_BUILDER_MAX=1; PILOT_TEST_LOCAL_BUILDER_COUNT=1
LOG_LBA="$(run_capq_dispatch "$CAPQ_WA_FX" 0 0)"
PILOT_LOCAL_BUILDER_MAX=""; PILOT_TEST_LOCAL_BUILDER_COUNT=""
grep -q "ga-2hd02v.17: local builder cap hit (1/1" <<< "$LOG_LBA" \
  && ok "LBC-A: a harness chegou ao braço do teto local de verdade (não é um passe vazio)" \
  || bad "LBC-A: o braço do teto local NUNCA foi alcançado — as asserções abaixo não provam nada"
[ "$(capq_n 'label add wa-capq1 story:in-flight')" = "0" ] && [ "$(capq_n 'label add wa-capq1 pilot:dispatched')" = "0" ] && [ "$(capq_n 'Pilot dispatched builder')" = "0" ] \
  && ok "LBC-A: nenhum story:in-flight, pilot:dispatched nem comentário de despacho para uma bead sem worker" \
  || bad "LBC-A: a bead foi marcada em execução com o teto local cheio (falso 'em execução')"
[ ! -f "$STATE/wa-capq1.dispatching" ] && grep -q 'released wa-capq1' "$STATE/releases.log" 2>/dev/null \
  && ok "LBC-A: a claim (pilot:dispatching) foi liberada" \
  || bad "LBC-A: a claim NÃO foi liberada — a bead ficaria presa até o TTL"
[ "$(capq_n 'set-metadata gc.routed_to=wa-worker')" -ge 1 ] \
  && ok "LBC-A: gc.routed_to=wa-worker carimbado (a bead fica visível ao top-up e ao pulo pré-claim da próxima varredura)" \
  || bad "LBC-A: gc.routed_to NÃO carimbado — a próxima varredura pagaria claim+soltura de novo"
[ ! -s "$STATE/session_new.log" ] && ok "LBC-A: nenhuma sessão de wa-worker aberta acima do teto local" || bad "LBC-A: uma sessão foi aberta com o teto local cheio"
sweep_expect '.results' '{"local_builder_cap_queued":1}' "LBC-A: o evento da varredura traz o nome local_builder_cap_queued"
sweep_expect '.queued_global_cap' '1'  "LBC-A: conta em queued_global_cap (teto COMBINADO, apartado do teto por pool)"
sweep_expect '.queued_pool_cap' '0'    "LBC-A: e não em queued_pool_cap — a causa é outra"
sweep_expect '.failed_other' '0'       "LBC-A: fila de capacidade não é falha do Pilot (failed_other=0)"
sweep_expect '.pool_saturated' '1'     "LBC-A: a varredura é SATURAÇÃO, não parada (não alimenta o alarme de estagnação)"
[ ! -f "$FIXCITY/.gc/pilot-dispatcher-stall.count" ] && ok "LBC-A: o contador de estagnação não andou" || bad "LBC-A: o teto local contou como estagnação do Pilot"
sweep_expect "$SWEEP_CLOSES" 'true'    "LBC-A: os baldes fecham com os candidatos"

echo "Scenario LBC-B (ga-2hd02v.17, controle): o mesmo, com VAGA no teto local (0 de 1) → abre a sessão e marca em execução (a harness chega ao spawn)"
PILOT_LOCAL_BUILDER_MAX=1; PILOT_TEST_LOCAL_BUILDER_COUNT=0
LOG_LBB="$(run_capq_dispatch "$CAPQ_WA_FX" 0 0)"
PILOT_LOCAL_BUILDER_MAX=""; PILOT_TEST_LOCAL_BUILDER_COUNT=""
[ -s "$STATE/session_new.log" ] && [ "$(capq_n 'label add wa-capq1 story:in-flight')" -ge 1 ] \
  && ok "LBC-B: com vaga local a sessão abre e a bead vai em execução" || bad "LBC-B: o controle não abriu a sessão com vaga no teto local (o teto está barrando demais)"
grep -q "local builder cap hit" <<< "$LOG_LBB" && bad "LBC-B: o teto local barrou com vaga" || ok "LBC-B: nenhuma linha de teto local cheio"

echo "Scenario LBC-C (ga-2hd02v.17, controle): SEM PILOT_LOCAL_BUILDER_MAX o Pilot é o de antes — a contagem local nem entra (semente 1, e abre)"
PILOT_TEST_LOCAL_BUILDER_COUNT=1
LOG_LBC="$(run_capq_dispatch "$CAPQ_WA_FX" 0 0)"
PILOT_TEST_LOCAL_BUILDER_COUNT=""
[ -s "$STATE/session_new.log" ] && ! grep -q "local builder cap" <<< "$LOG_LBC" \
  && ok "LBC-C: sem o botão a sessão abre e nada fala de teto local (compatibilidade byte a byte com o Pilot de antes)" || bad "LBC-C: o teto local agiu com o botão desligado"

echo "Scenario LBC-D (ga-2hd02v.17): a MESMA bead na varredura seguinte (já carimbada wa-worker) é PULADA ANTES da claim, sem escrever nada"
PILOT_LOCAL_BUILDER_MAX=1; PILOT_TEST_LOCAL_BUILDER_COUNT=1
LOG_LBD="$(run_capq_dispatch "$CAPQ_WA_ROUTED_FX" 0 0)"
PILOT_LOCAL_BUILDER_MAX=""; PILOT_TEST_LOCAL_BUILDER_COUNT=""
grep -q "ga-2hd02v.17: wa-capq2 QUEUED — local builder cap full (1/1" <<< "$LOG_LBD" \
  && ok "LBC-D: a harness chegou ao pulo pré-claim do teto local" || bad "LBC-D: o pulo pré-claim do teto local NUNCA foi alcançado"
[ "$(capq_n 'label add wa-capq2 pilot:dispatching')" = "0" ] && [ "$(capq_n 'update wa-capq2')" = "0" ] \
  && ok "LBC-D: zero escrita na bead (nem claim nem soltura): é isso que o ga-in9ebr tirou do teto por pool" || bad "LBC-D: o pulo pré-claim ESCREVEU na bead (claim→soltura a cada varredura)"
sweep_expect '.results' '{"local_builder_cap_queued":1}' "LBC-D: o pulo pré-claim vai ao evento com o mesmo nome do braço"
sweep_expect '.pool_saturated' '1'     "LBC-D: e conta como saturação"

echo "Scenario LBC-E (ga-2hd02v.17): o espelho no ps-worker — 1ª vez com o teto local cheio → FILA"
PILOT_LOCAL_BUILDER_MAX=1; PILOT_TEST_LOCAL_BUILDER_COUNT=1
LOG_LBE="$(run_capq_dispatch "$CAPQ_PS_FX" 0 0)"
PILOT_LOCAL_BUILDER_MAX=""; PILOT_TEST_LOCAL_BUILDER_COUNT=""
grep -q "ga-2hd02v.17: local builder cap hit (1/1" <<< "$LOG_LBE" && [ ! -s "$STATE/session_new.log" ] && [ "$(capq_n 'label add ps-capq1 story:in-flight')" = "0" ] \
  && ok "LBC-E: ps-worker no teto local: fila, sem sessão, sem em execução" || bad "LBC-E: o braço do ps-worker não respeitou o teto local"
sweep_expect '.results' '{"local_builder_cap_queued":1}' "LBC-E: resultado local_builder_cap_queued"

echo "Scenario LBC-F (ga-2hd02v.17): contagem que NÃO se lê → FALHA fechada (nada abre), com o nome que para a fase de despacho — nunca 'cabe'"
PILOT_LOCAL_BUILDER_MAX=1
LOG_LBF="$(run_capq_dispatch "$CAPQ_WA_FX" 0 0 "isto não é JSON" 0 1 1 0)"
PILOT_LOCAL_BUILDER_MAX=""
grep -q "ga-2hd02v.17: cannot read the local-builder session count" <<< "$LOG_LBF" \
  && ok "LBC-F: a harness chegou ao ramo da contagem ilegível do teto local" || bad "LBC-F: o ramo da contagem ilegível NUNCA foi alcançado"
[ ! -s "$STATE/session_new.log" ] && [ "$(capq_n 'label add wa-capq1 story:in-flight')" = "0" ] \
  && ok "LBC-F: nenhuma sessão aberta e nada em execução sem a contagem" || bad "LBC-F: abriu sessão sem ler a contagem (fail-open)"
sweep_expect '.results' '{"rig_native_pool_count_unreadable":1}' "LBC-F: resultado rig_native_pool_count_unreadable (FALHA, o nome que o dispatch_lane já trata)"
sweep_expect '.queued_global_cap' '0'  "LBC-F: NÃO é fila de capacidade — leitura que falha nunca vira saturação"

# O braço do sling ao dog (bead do HQ, DRY_RUN=0): a harness do run_sling_retry com as beads do HQ por parâmetro e os dois botões do teto local.
run_lbc_hq() { # $1 = FAKE_BUGS_JSON (as beads do HQ desta varredura)
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_SLING_RETRIES=3 \
    PILOT_SLING_SLEEP=0 \
    PILOT_INFLIGHT_RETRIES=3 \
    PILOT_INFLIGHT_SLEEP=0 \
    FAKE_BLOCKED_IDS="" \
    FAKE_SUPPRESS_INFLIGHT=0 \
    FAKE_SLING_FAIL_TIMES=0 \
    FAKE_SLING_ALWAYS_FAIL=0 \
    FAKE_SLING_ORPHAN_JSON="" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    PILOT_LOCAL_BUILDER_MAX="${PILOT_LOCAL_BUILDER_MAX:-}" \
    PILOT_TEST_LOCAL_BUILDER_COUNT="${PILOT_TEST_LOCAL_BUILDER_COUNT:-}" \
    FAKE_BUGS_JSON="$1" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}
lbc_hq_bead() { printf '{"id":"%s","title":"HQ generico %s","priority":0,"issue_type":"bug","description":"fixture body - ajuste de infraestrutura","status":"open","labels":[],"assignee":null,"created_at":"2026-06-%sT00:00:00Z","metadata":{}}' "$1" "$1" "$2"; }

echo "Scenario LBC-G (ga-2hd02v.17): bead do HQ no braço do sling ao dog com o teto LOCAL cheio → FILA: nenhum gc sling, claim liberada, resultado local_builder_cap_queued"
PILOT_LOCAL_BUILDER_MAX=1; PILOT_TEST_LOCAL_BUILDER_COUNT=1
LOG_LBG="$(run_lbc_hq "[$(lbc_hq_bead ga-lbc1 01)]")"
PILOT_LOCAL_BUILDER_MAX=""; PILOT_TEST_LOCAL_BUILDER_COUNT=""
grep -q "ga-2hd02v.17: local builder cap hit (1/1: wa-worker+ps-worker+gastown.dog on the mini) — QUEUED ga-lbc1 for a gastown.dog session" <<< "$LOG_LBG" \
  && ok "LBC-G: a harness chegou ao braço do sling ao dog de verdade (não é um passe vazio)" \
  || bad "LBC-G: o braço do sling ao dog NUNCA foi alcançado — as asserções abaixo não provam nada"
[ ! -s "$STATE/sling_n" ] && ok "LBC-G: nenhum gc sling — a bead não foi slingada a um pool cheio" || bad "LBC-G: houve gc sling com o teto local cheio ($(cat "$STATE/sling_n" 2>/dev/null))"
grep -q 'released ga-lbc1' "$STATE/releases.log" 2>/dev/null && [ ! -f "$STATE/ga-lbc1.dispatching" ] \
  && ok "LBC-G: a claim foi liberada" || bad "LBC-G: a claim NÃO foi liberada"
[ ! -f "$STATE/ga-lbc1.inflight" ] && ok "LBC-G: a bead não ficou em execução" || bad "LBC-G: a bead ficou em execução sem worker"
sweep_expect '.results' '{"local_builder_cap_queued":1}' "LBC-G: o evento da varredura traz local_builder_cap_queued"
sweep_expect '.queued_global_cap' '1'   "LBC-G: conta em queued_global_cap"
sweep_expect '.failed_other' '0'        "LBC-G: e não é falha do Pilot"
sweep_expect '.pool_saturated' '1'      "LBC-G: a varredura é saturação, não estagnação"

echo "Scenario LBC-H (ga-2hd02v.17, controle): o mesmo com VAGA no teto local (0 de 1) → o gc sling sai e a bead é despachada"
PILOT_LOCAL_BUILDER_MAX=1; PILOT_TEST_LOCAL_BUILDER_COUNT=0
LOG_LBH="$(run_lbc_hq "[$(lbc_hq_bead ga-lbc1 01)]")"
PILOT_LOCAL_BUILDER_MAX=""; PILOT_TEST_LOCAL_BUILDER_COUNT=""
[ "$(cat "$STATE/sling_n" 2>/dev/null || echo 0)" -ge 1 ] && ! grep -q "local builder cap" <<< "$LOG_LBH" \
  && ok "LBC-H: com vaga local o sling sai e nada fala de teto cheio (a harness chega ao sling)" || bad "LBC-H: o controle não slingou com vaga no teto local"
sweep_expect '.dispatched' '1'          "LBC-H: dispatched=1"

echo "Scenario LBC-I (ga-2hd02v.17, controle): SEM PILOT_LOCAL_BUILDER_MAX o Pilot é o de antes (a contagem local nem entra)"
PILOT_TEST_LOCAL_BUILDER_COUNT=1
LOG_LBI="$(run_lbc_hq "[$(lbc_hq_bead ga-lbc1 01)]")"
PILOT_TEST_LOCAL_BUILDER_COUNT=""
[ "$(cat "$STATE/sling_n" 2>/dev/null || echo 0)" -ge 1 ] && ! grep -q "local builder cap" <<< "$LOG_LBI" \
  && ok "LBC-I: sem o botão o sling sai e nada fala de teto local" || bad "LBC-I: o teto local agiu com o botão desligado"

echo "Scenario LBC-J (ga-2hd02v.17): DUAS genéricas do HQ, teto cheio — a 1ª paga a claim e prova a classe no braço do dog; a 2ª é PULADA antes da claim, sem escrever"
PILOT_LOCAL_BUILDER_MAX=1; PILOT_TEST_LOCAL_BUILDER_COUNT=1
LOG_LBJ="$(run_lbc_hq "[$(lbc_hq_bead ga-lbc1 01),$(lbc_hq_bead ga-lbc2 02)]")"
PILOT_LOCAL_BUILDER_MAX=""; PILOT_TEST_LOCAL_BUILDER_COUNT=""
grep -q "QUEUED ga-lbc1 for a gastown.dog session" <<< "$LOG_LBJ" && grep -q "ga-2hd02v.17: ga-lbc2 QUEUED — local builder cap full (1/1" <<< "$LOG_LBJ" \
  && ok "LBC-J: a 1ª parou no braço do dog e a 2ª no pulo pré-claim (a harness chegou aos dois)" || bad "LBC-J: não chegou aos dois caminhos — as asserções abaixo não provam nada"
grep -q 'released ga-lbc1' "$STATE/releases.log" 2>/dev/null && ! grep -q 'released ga-lbc2' "$STATE/releases.log" 2>/dev/null && [ ! -f "$STATE/ga-lbc2.dispatching" ] \
  && ok "LBC-J: só a 1ª teve claim e soltura; a 2ª não foi nem claimada (zero escrita: o que o ga-in9ebr tirou do teto por pool)" || bad "LBC-J: a 2ª genérica pagou claim+soltura — a classe não foi pulada"
[ ! -s "$STATE/sling_n" ] && ok "LBC-J: nenhum gc sling" || bad "LBC-J: houve gc sling com o teto cheio"
sweep_expect '.results' '{"local_builder_cap_queued":2}' "LBC-J: as duas contam como local_builder_cap_queued no evento"
sweep_expect '.candidates' '2'          "LBC-J: as duas foram avaliadas"
sweep_expect "$SWEEP_CLOSES" 'true'     "LBC-J: os baldes fecham com os candidatos"

echo "Scenario SWEEP-D (ga-ov3gow): a sweep with NO candidates exits before the dispatch loops and writes NO line — so a missing pilot_sweep is NOT a liveness signal (pinned: the header block above dispatch_lane() says so)"
LOG_SWD="$(run_capq_dispatch "[]" 0 0)"
grep -q "No dispatchable candidates (Tier 1 or Tier 2). Exiting." <<< "$LOG_SWD" \
  && ok "SWEEP-D: harness reached the 'no dispatchable candidates' early exit (not a vacuous pass)" \
  || bad "SWEEP-D: the no-candidates early exit was NEVER reached — the assertions below prove nothing"
[ "$(sweep_n pilot_sweep)" = "0" ] \
  && ok "SWEEP-D: NO pilot_sweep line — an early exit never evaluated a candidate (absence != dead Pilot)" \
  || bad "SWEEP-D: an early-exit sweep wrote $(sweep_n pilot_sweep) pilot_sweep line(s) — the documented contract ('only a sweep that reaches the dispatch loops emits') changed; update the header block above dispatch_lane() and this scenario together"
[ "$(sweep_n pilot_dispatch)" = "0" ] && ok "SWEEP-D: no pilot_dispatch line either" || bad "SWEEP-D: a pilot_dispatch line appeared for a sweep with no candidates"

echo "Scenario SWEEP-E (ga-ov3gow): the HQ sling arm — a sling that never returns a bead_id is a NAMED failure, counted in failed_other (neither lost nor a success)"
LOG_SWE="$(run_sling_retry 0 1)"
grep -q "gc sling returned no bead_id" <<< "$LOG_SWE" \
  && ok "SWEEP-E: harness reached the sling-failure branch (not a vacuous pass)" \
  || bad "SWEEP-E: the sling-failure branch was NEVER reached — the assertions below prove nothing"
sweep_expect '.candidates' '1'          "SWEEP-E: 1 candidate evaluated"
sweep_expect '.failed_other' '1'        "SWEEP-E: failed_other=1 (sling_no_bead_id)"
sweep_expect '.dispatched' '0'          "SWEEP-E: dispatched=0"
sweep_expect '.pool_saturated' '0'      "SWEEP-E: a failure is NOT saturation (pool_saturated=0)"
sweep_expect '.results' '{"sling_no_bead_id":1}' "SWEEP-E: results names the failure"
sweep_expect "$SWEEP_CLOSES" 'true'     "SWEEP-E: the buckets add up to candidates"
[ "$(sweep_n pilot_dispatch)" = "0" ] && ok "SWEEP-E: no pilot_dispatch line for a failed sling (unchanged)" || bad "SWEEP-E: a pilot_dispatch line was written for a failed sling"

echo "Scenario SWEEP-F (ga-ov3gow): a DRY_RUN sweep is tagged dry_run='1' so a simulation can be excluded, exactly like pilot_dispatch"
LOG_SWF="$(run_dispatch "")"
[ "$(sweep_n pilot_sweep)" = "1" ] && ok "SWEEP-F: DRY_RUN=1 also leaves exactly one pilot_sweep line" || bad "SWEEP-F: DRY_RUN=1 left $(sweep_n pilot_sweep) pilot_sweep lines (expected 1)"
sweep_expect '.dry_run' '"1"'           "SWEEP-F: dry_run is the string '1' (same encoding as pilot_dispatch.dry_run)"
sweep_expect '(.dispatched >= 1)' 'true' "SWEEP-F: the simulated dispatch is counted in dispatched"
sweep_expect "$SWEEP_CLOSES" 'true'     "SWEEP-F: the buckets add up to candidates"

# ── Scenario HALT (ga-5je3zv): an UNREADABLE session count halts the dispatch phase; the phase has a time budget ──
# Incident (30/09 18:44→20:14): ONE `gc session list` read timed out; the sticky unreadable flag then made every
# spawn gate fail (correctly — fail-CLOSED, ga-oa004t) but the lane loop kept going: for each of the 85 approved
# beads it claimed, chose a builder, assembled the prompt (~1 min), hit the count gate, failed and released the
# claim. Zero spawns in 79 min, the launchd StartInterval held the whole time. These are the RUNTIME scenarios
# (real dispatch_one → dispatch_lane → sweep event on the CAPQ harness); the loop's decisions are unit-proven,
# with stubs, in pilot-dispatcher.count-unreadable-halt.selftest.sh. An error envelope ({"ok":false,…}) is how
# the harness's `gc session list` fails: it parses as JSON and carries no .sessions, i.e. UNKNOWN, never zero.
HALT_DEAD_LIST='{"ok":false,"error":{"code":"native_store_unavailable","message":"sessions unavailable"}}'
halt_claimed() { # <id>... — how many of these beads were CLAIMED (pilot:dispatching written) this sweep
  local _n=0 _i
  for _i in "$@"; do [ "$(capq_n "label add $_i pilot:dispatching")" -ge 1 ] && _n=$((_n + 1)); done
  printf '%s' "$_n"
}
halt_spawns() { local _c; _c=$(grep -c 'session new' "$STATE/session_new.log" 2>/dev/null) || _c=0; printf '%s' "${_c:-0}"; }

echo "Scenario HALT-A (ga-5je3zv): 3 beads ROUTED to wa-worker + a dead 'session list' — the pre-claim probe halts the dispatch phase: NOTHING is claimed, nothing spawned, ONE log line"
HALT_A_FX="[$(capq_bead wa-ha1 10 wa-worker whatsapp_automation),$(capq_bead wa-ha2 11 wa-worker whatsapp_automation),$(capq_bead wa-ha3 12 wa-worker whatsapp_automation)]"
LOG_HA="$(run_capq_dispatch "$HALT_A_FX" "" "" "$HALT_DEAD_LIST")"
_ha_n=$(printf '%s\n' "$LOG_HA" | grep -c 'dispatch phase HALTED for the rest of this sweep (session-count-unreadable)') || _ha_n=0
[ "$_ha_n" = "1" ] \
  && ok "HALT-A: the halt is logged exactly ONCE (and is what this scenario reached — not a vacuous pass)" \
  || bad "HALT-A: expected exactly ONE 'dispatch phase HALTED … (session-count-unreadable)' line, saw $_ha_n"
[ "$(halt_claimed wa-ha1 wa-ha2 wa-ha3)" = "0" ] \
  && ok "HALT-A: NONE of the 3 beads was claimed — no claim → assemble → release churn on a dispatch that cannot happen (was: all 3)" \
  || bad "HALT-A: $(halt_claimed wa-ha1 wa-ha2 wa-ha3) of 3 beads were claimed under an unreadable count — the sweep still pays the per-candidate price"
[ "$(halt_spawns)" = "0" ] \
  && ok "HALT-A: nothing was spawned (fail-closed gates unchanged)" \
  || bad "HALT-A: $(halt_spawns) worker session(s) spawned on an unreadable count"
_ha_close=$(printf '%s\n' "$LOG_HA" | grep -c 'ga-5je3zv: dispatch phase was HALTED this sweep (session-count-unreadable)') || _ha_close=0
[ "$_ha_close" = "1" ] \
  && ok "HALT-A: ONE closing line says the sweep was cut short and why (grep-able, next to the sweep summary)" \
  || bad "HALT-A: expected exactly one closing 'dispatch phase was HALTED this sweep' line, saw $_ha_close"
sweep_expect '.halted' '"session-count-unreadable"' "HALT-A: the pilot_sweep event carries halted=\"session-count-unreadable\""
sweep_expect '.candidates' '1'                     "HALT-A: only the candidate that met the dead probe is counted — the other 2 were never attempted"
sweep_expect '.failed_other' '1'                   "HALT-A: … under failed_other (a FAULT)"
sweep_expect '.results' '{"rig_native_pool_count_unreadable":1}' "HALT-A: results names it (rig_native_pool_count_unreadable)"
sweep_expect '(.queued_pool_cap + .queued_global_cap)' '0' "HALT-A: … and NOT under a *_queued bucket (a dead session list is not a busy pool)"
sweep_expect '.pool_saturated' '0'                 "HALT-A: pool_saturated=0"
sweep_expect "$SWEEP_CLOSES" 'true'                "HALT-A: the buckets still add up to candidates"
if printf '%s\n' "$LOG_HA" | grep "POOL-SATURATED sweep" >/dev/null; then
  bad "HALT-A: a halted sweep was reported as POOL-SATURATED ('backpressure, not a stall') — the stall gate would never see a dead session list"
else
  ok "HALT-A: NOT reported as POOL-SATURATED"
fi
[ -f "$FIXCITY/.gc/pilot-dispatcher-stall.count" ] \
  && ok "HALT-A: the halted sweep still feeds the Step 5 stall streak (dispatched=0 with free slots is exactly what it is)" \
  || bad "HALT-A: the halted sweep left no stall-streak record — a run of halted sweeps would never page"

echo "Scenario HALT-B (ga-5je3zv): 3 FIRST-SIGHT beads + a dead 'session list' — the first one finds out in dispatch_one() (claim released), the phase halts: the other 2 are never claimed"
HALT_B_FX="[$(capq_bead wa-hb1 10 '' whatsapp_automation),$(capq_bead wa-hb2 11 '' whatsapp_automation),$(capq_bead wa-hb3 12 '' whatsapp_automation)]"
LOG_HB="$(run_capq_dispatch "$HALT_B_FX" "" "" "$HALT_DEAD_LIST")"
_hb_claimed=$(halt_claimed wa-hb1 wa-hb2 wa-hb3)
[ "$_hb_claimed" = "1" ] \
  && ok "HALT-B: exactly ONE bead was claimed (it reached dispatch_one()'s fail-closed gate) — was: all 3 (85 of 85 in the incident)" \
  || bad "HALT-B: $_hb_claimed of 3 first-sight beads were claimed — expected exactly 1; the loop keeps paying claim → assemble → release"
echo "$LOG_HB" | grep 'ga-oa004t: cannot read the .* count' >/dev/null \
  && ok "HALT-B: the harness reached dispatch_one()'s fail-closed count gate (not a vacuous pass)" \
  || bad "HALT-B: dispatch_one()'s count gate was never reached — the assertions above/below prove nothing"
echo "$LOG_HB" | grep 'dispatch_one() could not read the live session count' >/dev/null \
  && ok "HALT-B: the halt names the in-arm path that found the dead count" \
  || bad "HALT-B: no halt line for the in-arm path"
[ "$(halt_spawns)" = "0" ] && ok "HALT-B: nothing spawned" || bad "HALT-B: $(halt_spawns) worker session(s) spawned on an unreadable count"
sweep_expect '.halted' '"session-count-unreadable"' "HALT-B: the event carries halted"
sweep_expect '.candidates' '1'                      "HALT-B: candidates=1 (the 2 un-attempted are not counted)"
sweep_expect '.results' '{"rig_native_pool_count_unreadable":1}' "HALT-B: results names the failure"
sweep_expect "$SWEEP_CLOSES" 'true'                 "HALT-B: the buckets still add up to candidates"

echo "Scenario HALT-C (control, ga-5je3zv): the SAME 3 first-sight beads with a READABLE list — no halt, all 3 claimed and spawned (the halt does not over-block)"
LOG_HC="$(run_capq_dispatch "$HALT_B_FX" "" "" '{"sessions":[]}')"
if [ "$(halt_claimed wa-hb1 wa-hb2 wa-hb3)" = "3" ] && [ "$(halt_spawns)" = "3" ]; then
  ok "HALT-C: 3 claimed, 3 spawned"
else
  bad "HALT-C: claimed=$(halt_claimed wa-hb1 wa-hb2 wa-hb3) spawned=$(halt_spawns) — expected 3/3 on a readable list (the halt over-blocks, or the harness changed)"
fi
echo "$LOG_HC" | grep 'dispatch phase HALTED' >/dev/null \
  && bad "HALT-C: a halt fired on a READABLE session list" \
  || ok "HALT-C: no halt line"
sweep_expect '.halted' 'null'                        "HALT-C: the event says halted=null for a sweep that ran to the end"

echo "Scenario HALT-D (ga-5je3zv): the dispatch phase has a TIME BUDGET — PILOT_DISPATCH_MAX_SECS=15 with a 16 s spawn: the first bead spawns, the budget is spent, the other 2 are not started"
# The budget is wall-clock ($SECONDS, whole seconds that tick on clock boundaries), so the numbers must leave room for
# scheduler jitter: the first bead has to start BEFORE the budget is spent, the spawn has to outlast it. An earlier
# draft used 1 s / 2 s and was a coin flip — a ~50 ms gap between the phase clock starting and the first check reads as
# >= 1 s in ~10% of trials on an idle shell (measured 4 of 40), and on a loaded box the gap is seconds, so the budget
# expired BEFORE the first candidate (claimed=0 spawned=0) instead of after it. 15 s leaves ~12 s of margin; 16 s > 15 s
# keeps the "spent by the end of the first dispatch" half. The deterministic budget cases (T4a-e) live in
# pilot-dispatcher.count-unreadable-halt.selftest.sh, on a stubbed clock; this scenario only proves the real wiring.
LOG_HD="$(PILOT_DISPATCH_MAX_SECS=15 CAPQ_SPAWN_SLEEP=16 run_capq_dispatch "$HALT_B_FX" "" "" '{"sessions":[]}')"
[ "$(halt_spawns)" = "1" ] && [ "$(halt_claimed wa-hb1 wa-hb2 wa-hb3)" = "1" ] \
  && ok "HALT-D: 1 bead claimed and spawned, then the budget stopped the loop (was: all 3, with no bound on how long)" \
  || bad "HALT-D: claimed=$(halt_claimed wa-hb1 wa-hb2 wa-hb3) spawned=$(halt_spawns) — expected 1/1; nothing bounds the dispatch phase"
echo "$LOG_HD" | grep -F 'dispatch phase HALTED for the rest of this sweep (time-budget)' >/dev/null \
  && ok "HALT-D: the halt says time-budget and (see the line) names PILOT_DISPATCH_MAX_SECS" \
  || bad "HALT-D: no 'dispatch phase HALTED … (time-budget)' line"
sweep_expect '.halted' '"time-budget"'               "HALT-D: the event carries halted=\"time-budget\""
sweep_expect '.dispatched' '1'                       "HALT-D: the dispatch that was already in flight completed (the budget never kills one)"
sweep_expect "$SWEEP_CLOSES" 'true'                  "HALT-D: the buckets still add up to candidates"

# ── Scenario SPAWN (ga-6hr8p7): the spawn budget — 150 s by default, ONE slow spawn per sweep ─────────────
# Incident (30/09): `gc session new` took 38 s by hand at load ~40 and 60+ s at load 50-80, and every spawn was
# bounded by `timeout 60` — under load the kill landed before the CLI finished on EVERY attempt: 134 "Could not
# spawn wa-worker" in 12 h, the pool stuck at 1 of 2 while 6 approved beads starved. Two halves: a budget that
# covers the measured worst case, and a cap of ONE slow spawn per sweep so a longer budget cannot stack N x 150 s.
# The `timeout` shim above records every spawn attempt + the budget it got and can play the kill (exit 124), so
# "how many spawns did the sweep START" is counted, not inferred. A slow-but-successful spawn is a real 3 s stub
# against a 2 s threshold — not 1/2: $SECONDS ticks on wall-clock boundaries, so an instant spawn can read 1 s.
SPAWN_ROUTED2="[$(capq_bead wa-sp1 10 wa-worker whatsapp_automation),$(capq_bead wa-sp2 11 wa-worker whatsapp_automation)]"
SPAWN_FIRST2="[$(capq_bead wa-sq1 10 '' whatsapp_automation),$(capq_bead wa-sq2 11 '' whatsapp_automation)]"
spawn_attempts() { if [ -f "$STATE/spawn_timeout_secs.log" ]; then wc -l < "$STATE/spawn_timeout_secs.log" | tr -d ' '; else echo 0; fi; }
spawn_min_budget() { sort -n "$STATE/spawn_timeout_secs.log" 2>/dev/null | head -1; }

echo "Scenario SPAWN-A (ga-6hr8p7): the DEFAULT spawn budget covers the measured worst case — at BOTH dispatch_one arms"
LOG_SPA="$(run_capq_dispatch "$CAPQ_WA_FX" 0 0)"
_spa_wa=$(spawn_min_budget)
grep -q "wa-worker session spawned for wa-capq1" <<< "$LOG_SPA" \
  && ok "SPAWN-A: harness reached the real wa-worker spawn (not a vacuous pass)" \
  || bad "SPAWN-A: the wa-worker spawn was never reached — the budget assertion below proves nothing"
LOG_SPA2="$(run_capq_dispatch "$CAPQ_PS_FX" 0 0)"
_spa_ps=$(spawn_min_budget)
grep -q "ps-worker session spawned for ps-capq1" <<< "$LOG_SPA2" \
  && ok "SPAWN-A: harness reached the real ps-worker spawn (not a vacuous pass)" \
  || bad "SPAWN-A: the ps-worker spawn was never reached — the budget assertion below proves nothing"
[ "${_spa_wa:-0}" -ge 150 ] 2>/dev/null \
  && ok "SPAWN-A: the wa-worker arm spawns on a ${_spa_wa} s budget (>= 150) — a 60+ s spawn under load survives" \
  || bad "SPAWN-A: the wa-worker arm's default budget is '${_spa_wa:-none}' s — a spawn of 60+ s is killed before it finishes, every sweep (the incident)"
[ "${_spa_ps:-0}" -ge 150 ] 2>/dev/null \
  && ok "SPAWN-A: the ps-worker arm spawns on a ${_spa_ps} s budget (>= 150)" \
  || bad "SPAWN-A: the ps-worker arm's default budget is '${_spa_ps:-none}' s — same defect on the mirror arm"

echo "Scenario SPAWN-B (ga-6hr8p7): CONTROL — two routed beads, fast spawns: BOTH spawn, nothing is deferred (the cap does not over-block)"
LOG_SPB="$(run_capq_dispatch "$SPAWN_ROUTED2" 0 0)"
if [ "$(spawn_attempts)" = "2" ] && ! grep -q "ga-6hr8p7" <<< "$LOG_SPB" && grep -q "dispatched=2" <<< "$LOG_SPB"; then
  ok "SPAWN-B: 2 spawns, dispatched=2, no ga-6hr8p7 deferral line"
else
  bad "SPAWN-B: expected 2 spawn attempts / dispatched=2 / no deferral, saw $(spawn_attempts) attempt(s) (log: $(grep -E 'ga-6hr8p7|dispatched=' <<< "$LOG_SPB" | head -3 | tr '\n' '|'))"
fi

echo "Scenario SPAWN-C (ga-6hr8p7): the first spawn is KILLED at the budget (exit 124) — the next ROUTED bead is deferred BEFORE the claim (zero writes), and the sweep is a stall, not saturation"
CAPQ_TIMEOUT_KILL_SPAWN=1
LOG_SPC="$(run_capq_dispatch "$SPAWN_ROUTED2" 0 0)"
CAPQ_TIMEOUT_KILL_SPAWN=""
if grep -qE "Could not spawn wa-worker for wa-sp[12]" <<< "$LOG_SPC"; then
  ok "SPAWN-C: harness reached the failed-spawn path (not a vacuous pass)"
else
  bad "SPAWN-C: no 'Could not spawn' line — the kill never landed on a spawn, the assertions below prove nothing"
fi
[ "$(spawn_attempts)" = "1" ] \
  && ok "SPAWN-C: exactly ONE spawn was started in the sweep (was: one per candidate, each waiting out its own budget)" \
  || bad "SPAWN-C: $(spawn_attempts) spawns started after a kill — a sweep with N candidates blocks for N x the budget"
_spc_first=wa-sp1; grep -q "Could not spawn wa-worker for wa-sp2" <<< "$LOG_SPC" && _spc_first=wa-sp2
_spc_other=wa-sp2; [ "$_spc_first" = "wa-sp2" ] && _spc_other=wa-sp1
grep -q "ga-6hr8p7: pool-routed candidates DEFERRED this sweep (first: $_spc_other)" <<< "$LOG_SPC" \
  && ok "SPAWN-C: the other routed bead ($_spc_other) is DEFERRED pre-claim and the deferral is announced" \
  || bad "SPAWN-C: no pre-claim DEFERRED line for $_spc_other — it was tried (or dropped silently)"
[ "$(capq_n "label (add|remove) $_spc_other")" = "0" ] && [ "$(capq_n "update $_spc_other")" = "0" ] && [ "$(capq_n "comment $_spc_other")" = "0" ] \
  && ok "SPAWN-C: zero writes to the deferred bead (no claim → stamp → release churn on a box that is slow because of load)" \
  || bad "SPAWN-C: the deferred bead $_spc_other was written to — the pre-claim skip is not pre-claim"
[ "$(capq_n "label add $_spc_first story:in-flight")" = "0" ] && [ "$(capq_n "label add $_spc_first pilot:dispatched")" = "0" ] \
  && ok "SPAWN-C: the killed bead ($_spc_first) is NOT marked in-flight/dispatched (ga-d20od rollback intact)" \
  || bad "SPAWN-C: the bead whose spawn was killed was marked in-flight/dispatched — a false 'em execução'"
grep -q "exit=124 after .*TIMED OUT" <<< "$LOG_SPC" \
  && ok "SPAWN-C: the failure line now says exit=124, how long it ran, and that the session MAY exist (was: an opaque 'Could not spawn')" \
  || bad "SPAWN-C: the failed-spawn warning still carries no exit code / duration / timeout hint"
if grep -q "ga-y1m40: dispatched=0 with free slots" <<< "$LOG_SPC" && ! grep -q "ga-in9ebr: POOL-SATURATED sweep" <<< "$LOG_SPC"; then
  ok "SPAWN-C: the sweep counts toward the stall streak and is NOT called POOL-SATURATED (a box too loaded to spawn is not a full pool)"
else
  bad "SPAWN-C: the killed/deferred sweep was read as pool saturation (or left no stall marker) — a real spawn outage would be hidden"
fi
sweep_expect '.spawn_failed' '1' "SPAWN-C: pilot_sweep: the killed spawn is spawn_failed=1"
sweep_expect '.refused_by_guard' '{"rig_native_spawn_deferred_slow":1}' "SPAWN-C: pilot_sweep: the deferral is filed under refused_by_guard (a deliberate deferral, not a fault)"
sweep_expect "$SWEEP_CLOSES" 'true' "SPAWN-C: pilot_sweep: the buckets still add up to candidates"

echo "Scenario SPAWN-D (ga-6hr8p7): a SLOW spawn that SUCCEEDS (3 s vs a 2 s threshold) spends the sweep's one slow spawn too — the next routed bead is deferred"
CAPQ_SPAWN_SLEEP=3; PILOT_SLOW_SPAWN_SECS=2
LOG_SPD="$(run_capq_dispatch "$SPAWN_ROUTED2" 0 0)"
CAPQ_SPAWN_SLEEP=""; PILOT_SLOW_SPAWN_SECS=""
if [ "$(spawn_attempts)" = "1" ] && grep -q "dispatched=1" <<< "$LOG_SPD" && grep -q "ga-6hr8p7: pool-routed candidates DEFERRED" <<< "$LOG_SPD"; then
  ok "SPAWN-D: the slow (but successful) first spawn was dispatched; the second bead was deferred — one slow spawn per sweep"
else
  bad "SPAWN-D: expected 1 spawn + dispatched=1 + a DEFERRED line after a slow success, saw $(spawn_attempts) spawn(s) (log: $(grep -E 'ga-6hr8p7|dispatched=' <<< "$LOG_SPD" | head -3 | tr '\n' '|'))"
fi
[ "$(( $(capq_n 'label add wa-sp1 story:in-flight') + $(capq_n 'label add wa-sp2 story:in-flight') ))" = "1" ] \
  && ok "SPAWN-D: exactly ONE bead ended in-flight (the one whose spawn really happened)" \
  || bad "SPAWN-D: in-flight count is not 1 — a deferred bead was marked in-flight, or the spawned one was not"

echo "Scenario SPAWN-E (ga-6hr8p7): FIRST-SIGHT beads (no gc.routed_to yet) — the second is claimed, then DEFERRED in the pool arm and released; nothing is marked in-flight"
CAPQ_TIMEOUT_KILL_SPAWN=1
LOG_SPE="$(run_capq_dispatch "$SPAWN_FIRST2" 0 0)"
CAPQ_TIMEOUT_KILL_SPAWN=""
[ "$(spawn_attempts)" = "1" ] \
  && ok "SPAWN-E: exactly ONE spawn started for two first-sight beads" \
  || bad "SPAWN-E: $(spawn_attempts) spawns started after a kill — the in-arm gate does not stop the second one"
_spe_first=wa-sq1; grep -q "Could not spawn wa-worker for wa-sq2" <<< "$LOG_SPE" && _spe_first=wa-sq2
_spe_other=wa-sq2; [ "$_spe_first" = "wa-sq2" ] && _spe_other=wa-sq1
if grep -q "ga-6hr8p7: spawn of wa-worker for $_spe_other DEFERRED" <<< "$LOG_SPE"; then
  ok "SPAWN-E: $_spe_other reached the pool arm and was DEFERRED there (claim released), announced by name"
else
  bad "SPAWN-E: no in-arm DEFERRED line for $_spe_other (log: $(grep -E 'ga-6hr8p7|wa-sq' <<< "$LOG_SPE" | head -4 | tr '\n' '|'))"
fi
[ "$(capq_n "label add $_spe_other pilot:dispatching")" -ge 1 ] && [ "$(capq_n "label remove $_spe_other pilot:dispatching")" -ge 1 ] \
  && ok "SPAWN-E: the deferred bead was claimed and then RELEASED (pilot:dispatching removed — it does not sit claimed until TTL)" \
  || bad "SPAWN-E: the deferred bead's claim was not released (added=$(capq_n "label add $_spe_other pilot:dispatching") removed=$(capq_n "label remove $_spe_other pilot:dispatching"))"
[ "$(capq_n "set-metadata gc.routed_to=wa-worker")" -ge 1 ] && [ "$(capq_n 'unset-metadata gc.routed_to')" = "0" ] \
  && ok "SPAWN-E: gc.routed_to=wa-worker stays SET (the bead remains visible to top-up and worker self-serve)" \
  || bad "SPAWN-E: gc.routed_to was not stamped or was unset on a deferred bead"
[ "$(capq_n 'label add wa-sq[12] story:in-flight')" = "0" ] \
  && ok "SPAWN-E: neither bead is marked in-flight" \
  || bad "SPAWN-E: a bead was marked in-flight although no worker was spawned for it"
sweep_expect '.results | to_entries | sort_by(.key) | from_entries' '{"rig_native_spawn_deferred_slow":1,"rig_native_spawn_failed":1}' "SPAWN-E: pilot_sweep results name both outcomes (the kill and the deferral)"
sweep_expect '.refused_by_guard' '{"rig_native_spawn_deferred_slow":1}' "SPAWN-E: the in-arm deferral is filed under refused_by_guard too"

# ── Scenario TOPUP: pool top-up (ga-93yxc) ────────────────────────────────────
# The cap-skip above (ga-mfeip, ga-v3o6i) sets gc.routed_to=<pool> and gives up
# on THIS sweep once at cap — no mechanism used to retry once a slot freed
# (measured live: wa-0i9zj dispatched 4x, never built). Step 2d fixes this: it
# runs UNCONDITIONALLY once per sweep, independent of dispatch_one()/DRY_RUN
# branching (it lives at the top level of the script, not inside dispatch_one,
# so — unlike the cap-skip logic itself, which is unreachable in DRY_RUN=1
# tests because dispatch_one() takes an entirely different early-return branch
# when DRY_RUN=1, see the "WOULD DISPATCH" block ~L8881 — _pilot_pool_topup's
# OWN internal DRY_RUN check genuinely executes both ways here, making this a
# real functional test, not just a structural grep). It also runs BEFORE the
# ALL_CANDIDATES_COUNT==0 early exit (~L7474 originally) — first-pass placement
# right before Step 5 made it unreachable dead code on exactly the quiet-sweep
# shape this bug is about, caught by TOPUP-1/4 failing red even after the fix
# was written (see git history on this file if curious — worth knowing the
# placement itself was once wrong, not just untested).
#
# The pending-bead query (`bd ready --metadata-field gc.routed_to=...`) has
# its OWN test seam (PILOT_TEST_WA_WORKER_TOPUP_PENDING /
# PILOT_TEST_PS_WORKER_TOPUP_PENDING, set-even-to-empty bypasses the live
# probe) rather than reusing the bd PATH-shim: this harness's env -i PATH
# (mirrors every other scenario in this file) has no /opt/homebrew/bin, so
# `timeout` — wrapping nearly every live bd/gc call in this script, including
# the pending-bead query — resolves to nothing and silently 127s. Most
# existing code tolerates that (fail-open patterns, or a test seam bypassing
# the live call entirely, exactly like PILOT_TEST_WA_WORKER_LIVE_COUNT does
# for the session-list probe below). The pending-bead value is NOT tolerant
# of a silent 127 — it directly decides whether to spawn — so it gets the
# same seam treatment.
#
# run_topup_scenario: no fresh HQ candidates (FAKE_BUGS_JSON/FAKE_TIER2_JSON
# both "[]"), so Steps 1-4 are no-ops going into Step 2d — isolating the
# top-up decision as the only thing under test.
#   $1=PILOT_TEST_WA_WORKER_LIVE_COUNT  $2=PILOT_TEST_WA_WORKER_TOPUP_PENDING (bead id, or "" for none)
#   $3=DRY_RUN (default 1)              $4=GC_VARIABLE_SESSION_COUNT_OVERRIDE (default $1)
# ga-swnsg3: PILOT_DOLT_LATENCY_OVERRIDE_MS="100" below is an explicit
# healthy-Dolt override. Without it, _dolt_probe's shim call ("gc dolt
# health", unhandled by SHIMBIN's fake gc) returns no signal, and
# _dolt_saturated fail-safes to SATURATED (its own documented behavior for
# a blind probe — see _dolt_saturated's header). That was harmless before
# ga-swnsg3 (top-up never checked Dolt health at all); now that it does, an
# unset override here would make top-up skip on every call, breaking this
# scenario's actual point (pool-cap/eligibility/rig-fallback), not testing it.
run_topup_scenario() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN="${3:-1}" \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    FAKE_BLOCKED_IDS="" \
    FAKE_BUGS_JSON="[]" \
    FAKE_TIER2_JSON="[]" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS="100" \
    PILOT_TEST_WA_WORKER_LIVE_COUNT="${1:-0}" \
    GC_VARIABLE_SESSION_COUNT_OVERRIDE="${4:-${1:-0}}" \
    PILOT_TEST_WA_WORKER_TOPUP_PENDING="${2:-}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario TOPUP-1: below cap + a pending routed-unassigned bead → spawns"
# live=3 (not 0/1): the test seam returns the SAME bead id every iteration (a
# static var, unlike the real bd query which would naturally drain), so this
# pins the loop to exactly one pass (live 3→4 hits max and stops) — otherwise
# a DRY_RUN=0 run would "spawn" wa-pending1 repeatedly until cap, which is
# harmless here but not what this scenario means to prove.
# Asserts on the pre-spawn decision log line, not the post-spawn confirmation:
# the actual `timeout ... gc session new` call (unchanged prior-existing code,
# already covered structurally by Scenario NEW-G) needs a live `timeout`
# binary to even attempt the fake gc shim, which this harness's PATH (no
# /opt/homebrew/bin, matches every other scenario here) can't guarantee — no
# EXISTING scenario in this file exercises that non-DRY_RUN spawn call for the
# same reason (see NEW-L's own comment). What's NEW and under test here is the
# DECISION to spawn, which fires before that call.
LOG_TU1="$(run_topup_scenario "3" "wa-pending1" "0")"
if echo "$LOG_TU1" | grep "ga-93yxc: pool top-up — wa-worker has free capacity (live=3 < 4) and wa-pending1 is routed+unassigned with no worker from a prior sweep — spawning." >/dev/null; then
  ok "topup: decides to spawn wa-worker for a pending routed-unassigned bead when live < max (ga-93yxc fix present)"
else
  bad "topup: did NOT decide to spawn for wa-pending1 despite free capacity — ga-93yxc regression (a routed bead would starve until TTL reclaim, same as the live incident)"
fi

echo "Scenario TOPUP-2: AT cap + a pending bead → does NOT spawn (cap respected)"
LOG_TU2="$(run_topup_scenario "4" "wa-pending2" "0")"
if echo "$LOG_TU2" | grep "wa-pending2" >/dev/null; then
  bad "topup: spawned (or queried) despite live=4 >= max=4 — cap NOT respected (runaway risk, ga-v3o6i class)"
else
  ok "topup: correctly skips when the pool is already at cap"
fi

echo "Scenario TOPUP-3: below cap but NO pending bead → does NOT spawn (nothing to do)"
LOG_TU3="$(run_topup_scenario "1" "" "0")"
if echo "$LOG_TU3" | grep "ga-93yxc: pool top-up" >/dev/null; then
  bad "topup: attempted a spawn with no pending routed bead — should be a silent no-op"
else
  ok "topup: correctly no-ops when no routed-unassigned bead is pending"
fi

echo "Scenario TOPUP-4: DRY_RUN=1 logs the decision but does not claim a real spawn happened"
LOG_TU4="$(run_topup_scenario "1" "wa-pending4" "1")"
if echo "$LOG_TU4" | grep "DRY_RUN=1 — WOULD: pool top-up spawn wa-worker for wa-pending4" >/dev/null; then
  ok "topup: DRY_RUN=1 emits a WOULD-log for the pending bead (decision logic runs even in dry-run)"
else
  bad "topup: DRY_RUN=1 did NOT log the top-up decision — dry-run path broken or unreachable"
fi
if echo "$LOG_TU4" | grep "pool top-up — wa-worker session spawned for wa-pending4" >/dev/null; then
  bad "topup: DRY_RUN=1 claims a real spawn happened — DRY_RUN not respected (would make live changes in dry-run mode)"
else
  ok "topup: DRY_RUN=1 makes no real-spawn claim (mirrors every other mutation in this file)"
fi

echo "Scenario TOPUP-5: GLOBAL variable-session cap (ga-jezvn) blocks top-up even with per-pool room"
LOG_TU5="$(run_topup_scenario "1" "wa-pending5" "0" "6")"
if echo "$LOG_TU5" | grep "wa-pending5" >/dev/null; then
  bad "topup: spawned despite the GLOBAL variable-session cap being saturated (wa-worker+ps-worker+gate-reviewer combined) — ga-jezvn not respected by top-up"
else
  ok "topup: respects the GLOBAL variable-session cap, not just the per-pool one"
fi

echo "Scenario TOPUP-6: structural — top-up runs UNCONDITIONALLY and BEFORE the zero-candidates early exit"
has "$DISPATCHER" '^_pilot_pool_topup "wa-worker"' \
  "wa-worker top-up call site is top-level/unindented — runs every sweep regardless of DISPATCHED count (not gated behind an if)"
has "$DISPATCHER" '^_pilot_pool_topup "ps-worker"' \
  "ps-worker top-up call site is top-level/unindented — mirrors the wa-worker call"
has "$DISPATCHER" '_live" -lt "\$_max" \] && \[ "\$_global" -lt "\$GC_VARIABLE_SESSION_MAX"' \
  "top-up while-loop checks both the per-pool cap AND the global variable-session cap"
_topup_vs_exit_block="$(awk '/_pilot_pool_topup "wa-worker"/{f=1} f{print} /No dispatchable candidates \(Tier 1 or Tier 2\)\. Exiting\./{if(f)exit}' "$DISPATCHER")"
if printf '%s' "$_topup_vs_exit_block" | grep "No dispatchable candidates" >/dev/null; then
  ok "topup call sites appear BEFORE the zero-candidates early exit — runs even on a quiet sweep with nothing new to dispatch"
else
  bad "REGRESSION: topup call sites do NOT precede the zero-candidates early exit — a quiet sweep would skip top-up entirely (the exact bug this fix targets)"
fi
has "$DISPATCHER" 'bd -C "\$GC_CITY" ready --metadata-field "gc\.routed_to=\$_pool" --unassigned' \
  "real (non-test-seam) pending-bead query targets RoutedPoolQuery's own shape: gc.routed_to=<pool> + unassigned"

# ── Scenario TOPUP-ELIGIBILITY (ga-oc6knj) ────────────────────────────────────
# Pre-fix, top-up's pending-bead query checked ONLY gc.routed_to=<pool> +
# unassigned + not-epic at --limit=1 — none of pilot:held, the
# pilot:reclaim-count cap, gate:needs-human, or any other park/veto label the
# wa-worker/ps-worker prompt probe already enforces on the SAME gc.routed_to
# queue (invariant c: one definition of "eligible", not two). The fix widens
# the fetch to --limit=20 and pipes the result through _filter_candidates —
# the dispatcher's own canonical chokepoint gate, reused rather than
# re-typed as a third copy of the exclude-label list.
#
# run_topup_candidates_scenario injects the RAW (pre-filter) candidate array
# via PILOT_TEST_WA_WORKER_TOPUP_CANDIDATES_JSON — a seam separate from
# PILOT_TEST_WA_WORKER_TOPUP_PENDING (which injects the already-decided FINAL
# id and so cannot exercise the filter itself). Same reason this needs its
# own seam at all (see that var's own comment above): this harness's PATH has
# no `timeout`, so the real `timeout 15 bd -C ... ready ...` call would
# silently 127 rather than reach _filter_candidates either way.
#   $1=PILOT_TEST_WA_WORKER_LIVE_COUNT  $2=candidates JSON array
# ga-swnsg3: same healthy-Dolt override rationale as run_topup_scenario above.
run_topup_candidates_scenario() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN="0" \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    FAKE_BLOCKED_IDS="" \
    FAKE_BUGS_JSON="[]" \
    FAKE_TIER2_JSON="[]" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS="100" \
    PILOT_TEST_WA_WORKER_LIVE_COUNT="${1:-0}" \
    GC_VARIABLE_SESSION_COUNT_OVERRIDE="${1:-0}" \
    PILOT_TEST_WA_WORKER_TOPUP_CANDIDATES_JSON="$2" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario TOPUP-ELIGIBILITY-1: a pilot:held candidate is skipped in favor of an eligible sibling"
LOG_TUE1="$(run_topup_candidates_scenario "3" '[{"id":"wa-held-oc6knj","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":["pilot:held","pilot:held-until:9999999999"]},{"id":"wa-eligible-oc6knj","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":[]}]')"
if echo "$LOG_TUE1" | grep "pool top-up.*wa-eligible-oc6knj" >/dev/null; then
  ok "topup: spawns for the eligible sibling when the other routed candidate is pilot:held"
else
  bad "topup: did NOT spawn for wa-eligible-oc6knj — eligibility filter not wired in, or over-broad (log: $LOG_TUE1)"
fi
if echo "$LOG_TUE1" | grep "wa-held-oc6knj" >/dev/null; then
  bad "topup: spawned (or considered) the pilot:held candidate — ga-oc6knj regression, top-up ignoring the same hold the worker probe respects"
else
  ok "topup: never considers the pilot:held candidate"
fi

echo "Scenario TOPUP-ELIGIBILITY-1b (ga-onrnd6): a next-action:-parked candidate is skipped in favor of an eligible sibling"
# ga-onrnd6: _filter_candidates alone (the ga-oc6knj fix above) never covered
# next-action:/waiting-on:/blocked-on:/depends-on: — that predicate lives in
# _filter_label_vetoes, a separate chokepoint BUGS_JSON/DEBT_JSON/etc. already
# chained but the topup pipeline never did. Mirrors TOPUP-ELIGIBILITY-1's
# exact shape (a park label the worker probe already respects, top-up did
# not) with next-action:athos-decide in place of pilot:held — same live
# incident class as wa-k1sr7 (done-but-parked bead re-dispatched by topup
# spawning a session for it after the worker probe itself had already
# correctly stopped offering it).
LOG_TUE1B="$(run_topup_candidates_scenario "3" '[{"id":"wa-parked-onrnd6","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":["next-action:athos-decide"]},{"id":"wa-eligible-onrnd6","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":[]}]')"
if echo "$LOG_TUE1B" | grep "pool top-up.*wa-eligible-onrnd6" >/dev/null; then
  ok "topup: spawns for the eligible sibling when the other routed candidate carries next-action:athos-decide"
else
  bad "topup: did NOT spawn for wa-eligible-onrnd6 — next-action eligibility filter not wired in, or over-broad (log: $LOG_TUE1B)"
fi
if echo "$LOG_TUE1B" | grep "wa-parked-onrnd6" >/dev/null; then
  bad "topup: spawned (or considered) the next-action:athos-decide candidate — ga-onrnd6 regression, top-up ignoring the same park label the worker probe respects"
else
  ok "topup: never considers the next-action:athos-decide candidate"
fi

echo "Scenario TOPUP-ELIGIBILITY-2: reclaim-cap candidate with NO eligible sibling → correctly finds nothing (no spawn)"
LOG_TUE2="$(run_topup_candidates_scenario "1" '[{"id":"wa-capped-oc6knj","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":["pilot:reclaim-count:3"]}]')"
if echo "$LOG_TUE2" | grep "pool top-up" >/dev/null; then
  bad "topup: attempted a spawn for a bead at the reclaim cap — should be a silent no-op, same as the worker probe's own reclaim-cap exclusion (log: $LOG_TUE2)"
else
  ok "topup: correctly no-ops when the only routed candidate is at the reclaim cap"
fi

echo "Scenario CAPQ-K (ga-in9ebr AC5): the bead a pool-cap QUEUE leaves behind is exactly what the ga-93yxc top-up serves — a freed slot (live=3<4) opens a session for it"
# CAPQ-A proves the SHAPE left behind (story:approved + gc.routed_to, unassigned, NOT in-flight/dispatched);
# this proves that shape is top-up-visible. Measured while writing ga-in9ebr: the OLD false-state shape
# (story:in-flight + pilot:dispatched) was visible to the top-up too — the false marking never hid the
# bead from it, it only lied to everything else. Asserts on the "pool top-up … <id>" log line, like the
# TOPUP-ELIGIBILITY scenarios (this harness has no `timeout`, so the spawn call itself 127s).
LOG_CQK="$(run_topup_candidates_scenario "3" '[{"id":"wa-capq-topup","priority":2,"assignee":null,"description":"fixture body","issue_type":"feature","labels":["story:approved","lane:small"],"metadata":{"gc.routed_to":"wa-worker","story.rig":"whatsapp_automation"}}]')"
if echo "$LOG_CQK" | grep "pool top-up.*wa-capq-topup" >/dev/null; then
  ok "CAPQ-K: a pool-cap-queued bead is picked by the pool top-up once a slot is free (ga-93yxc not regressed)"
else
  bad "CAPQ-K: the top-up did NOT pick the bead a pool-cap QUEUE leaves behind — a freed slot would idle (AC5 regression)"
fi

echo "Scenario TOPUP-ELIGIBILITY-3: structural — real HQ + rig-fallback queries carry the full worker-probe --exclude-label set, chain _filter_exec_manual before _filter_candidates, and apply the EPIC-title regex (gate_run=ga-8pv70k follow-up)"
# The first pattern is query-specific (--json/--limit only exist on the
# REAL bd ready call), so it's byte-identical TEXT at exactly the 2 real
# call sites (_topup_rig_pending + _pilot_pool_topup's HQ branch) — same
# "prove both call sites, not just one" logic the original TOPUP-
# ELIGIBILITY-3 used. ga-9t9acg.4: the fetch is now the WHOLE population
# (`--limit 0`, never a window — the order rule needs to see every
# candidate to put the right one first), so the pattern says `--limit 0`;
# a positive window coming back (`--limit=20` / `--limit 20`) is caught by
# pilot-dispatcher.topup-order.selftest.sh (A1b/A4b/F[window]), which runs the real query.
# The next pattern is the FILTER CHAIN (_filter_exec_manual |
# _filter_candidates), which ALSO appears at the 2
# PILOT_TEST_*_TOPUP_CANDIDATES_JSON seam branches (deliberately — the seam
# exists specifically to exercise this chain against injected fixtures, see
# the ga-oc6knj comment above those branches), so it expects 4, not 2 — and, since ga-vp2zr0, 5: the blind-route heal
# (_pilot_heal_hq_blind_routes) touches only "the beads the top-up would have counted as demand", so it runs the SAME
# chain on its own query. The extra site is pinned to that function right after the loop, so the count cannot be met by
# a copy that wandered somewhere else (ga-wrjvat).
# ga-9t9acg.4: the pick (the EPIC-title skip + the order rule + the
# "previous pick" fallback) is ONE helper, _topup_pick_first, so the 4
# pipelines cannot drift apart: each must END in it (4), and the EPIC-title
# jq now lives exactly once, inside the helper (1) instead of being copied
# into every pipeline. The last pin follows the filter's text: a title of ANY type
# is read as text by _topup_validate_input (the FIRST stage of every chain, `.title
# |= tostring`), so the EPIC test here never meets a non-string title and one bead
# with such a title cannot make jq fail on the whole candidate array (topup-order
# selftest C7 and, through the real filters, C10).
for _tue3_pat_want in \
  '"${_TOPUP_WORKER_EXCLUDE_LABELS[@]}" --json --limit 0|2' \
  '| _filter_exec_manual 2>/dev/null | _filter_candidates 2>/dev/null|5' \
  '| _topup_pick_first |||4' \
  '--arg epic_re "$_TOPUP_EPIC_TITLE_RE"|1' \
  '"") | test($epic_re; "i")) | not)]|1'; do
  _tue3_pat="${_tue3_pat_want%|*}"
  _tue3_want="${_tue3_pat_want##*|}"
  _tue3_count="$(grep -cF -- "$_tue3_pat" "$DISPATCHER" || true)"
  if [ "${_tue3_count:-0}" -eq "$_tue3_want" ]; then
    ok "found $_tue3_want occurrence(s) as expected of: $_tue3_pat"
  else
    bad "expected exactly $_tue3_want occurrence(s) of '$_tue3_pat', found ${_tue3_count:-0} — HQ, rig-fallback, or a test seam is missing this piece of the ga-8pv70k follow-up fix"
  fi
done
# The fifth site, by place: exactly one chain inside the ga-vp2zr0 heal (the other four are the top-up's own).
_tue3_heal_n="$(sed -n '/^_pilot_heal_hq_blind_routes() {/,/^}/p' "$DISPATCHER" | grep -cF -- '| _filter_exec_manual 2>/dev/null | _filter_candidates 2>/dev/null' || true)"
if [ "${_tue3_heal_n:-0}" -eq 1 ]; then
  ok "the filter chain's fifth occurrence lives in _pilot_heal_hq_blind_routes (ga-vp2zr0: the heal re-routes only what the top-up would have counted)"
else
  bad "expected exactly 1 occurrence of the top-up filter chain inside _pilot_heal_hq_blind_routes, found ${_tue3_heal_n:-0} — the heal and the top-up would disagree on what is eligible (ga-vp2zr0)"
fi
has "$DISPATCHER" '^_TOPUP_WORKER_EXCLUDE_LABELS=\(' \
  "_TOPUP_WORKER_EXCLUDE_LABELS is a single shared array (not re-typed per call site)"
has "$DISPATCHER" "_TOPUP_EPIC_TITLE_RE='\\^\\(EPIC\\|" \
  "_TOPUP_EPIC_TITLE_RE mirrors the worker probe's EPIC/ÉPICO title-regex fallback"

echo "Scenario TOPUP-ELIGIBILITY-3b: top-up's combined --exclude-label set (array + the gate:needs-human/needs:engine-window pair inlined alongside --exclude-type epic, per the file's own established pairing convention) cannot silently drift from the live wa-worker/ps-worker probe's own --exclude-label set (this IS the invariant-(c) gap gate_run=ga-8pv70k found — made structurally unable to regress unnoticed)"
# Range covers the array definition through both call sites (ends at the
# real, top-level "_pilot_pool_topup \"wa-worker\"" invocation, same end
# marker _topup_vs_exit_block above already uses) so a label is found
# whether it lives in the shared array or is written inline at a call site
# (gate:needs-human/needs:engine-window are inline — see the ga-8pv70k
# follow-up comment above _topup_rig_pending for why: the file's own
# structural "paired with gate:needs-human" tests count RAW TEXT
# occurrences, so keeping those two in lockstep with --exclude-type epic's
# own un-deduped, twice-per-call-site count requires writing them the same
# way, not through the array).
_tue3b_topup_labels="$(awk '/^_TOPUP_WORKER_EXCLUDE_LABELS=\(/{f=1} f{print} /^_pilot_pool_topup "wa-worker"/{if(f)exit}' "$DISPATCHER" | grep -oE -- '--exclude-label "[^"]+"' | grep -oE '"[^"]+"' | tr -d '"' | sort -u)"
if [ -z "$_tue3b_topup_labels" ]; then
  bad "TOPUP-ELIGIBILITY-3b: could not extract any --exclude-label values from top-up's array+call-site block in $DISPATCHER — array/call sites missing or renamed?"
else
  for _tue3b_pool in wa-worker ps-worker; do
    _tue3b_tmpl="$SELF_DIR/../../../agents/$_tue3b_pool/prompt.template.md"
    if [ ! -f "$_tue3b_tmpl" ]; then
      bad "TOPUP-ELIGIBILITY-3b: cannot find $_tue3b_tmpl to diff against — drift check skipped, not passed"
      continue
    fi
    _tue3b_tmpl_labels="$(grep -oE -- '--exclude-label "[^"]+"' "$_tue3b_tmpl" | grep -oE '"[^"]+"' | tr -d '"' | sort -u)"
    _tue3b_missing="$(comm -23 <(printf '%s\n' "$_tue3b_tmpl_labels") <(printf '%s\n' "$_tue3b_topup_labels"))"
    if [ -z "$_tue3b_missing" ]; then
      ok "every label $_tue3b_pool's own probe excludes is also excluded by top-up (array or inline)"
    else
      bad "$_tue3b_pool's probe excludes label(s) top-up does NOT: $(echo "$_tue3b_missing" | tr '\n' ' ') — invariant (c) violated again, top-up could spawn a session for a bead $_tue3b_pool would refuse to self-serve"
    fi
  done
fi

echo "Scenario TOPUP-ELIGIBILITY-4: a routed exec:manual candidate is skipped (via the newly-chained _filter_exec_manual) in favor of an eligible sibling"
LOG_TUE4="$(run_topup_candidates_scenario "3" '[{"id":"wa-manual-oc6knj","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":["exec:manual"]},{"id":"wa-eligible4-oc6knj","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":[]}]')"
if echo "$LOG_TUE4" | grep "pool top-up.*wa-eligible4-oc6knj" >/dev/null; then
  ok "topup: spawns for the eligible sibling when the other routed candidate carries exec:manual"
else
  bad "topup: did NOT spawn for wa-eligible4-oc6knj — exec:manual filtering not wired in, or over-broad (log: $LOG_TUE4)"
fi
if echo "$LOG_TUE4" | grep "wa-manual-oc6knj" >/dev/null; then
  bad "topup: spawned (or considered) the exec:manual candidate — gate_run=ga-8pv70k regression, top-up ignoring a signal the worker probe's own --exclude-label already respects"
else
  ok "topup: never considers the exec:manual candidate"
fi

echo "Scenario TOPUP-ELIGIBILITY-5: a routed candidate with an EPIC-prefixed title (issue_type mistagged as non-epic) is skipped in favor of an eligible sibling"
LOG_TUE5="$(run_topup_candidates_scenario "3" '[{"id":"wa-epic-oc6knj","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","title":"EPIC: land assembly overhaul","labels":[]},{"id":"wa-eligible5-oc6knj","priority":1,"assignee":null,"description":"fixture body","issue_type":"task","labels":[]}]')"
if echo "$LOG_TUE5" | grep "pool top-up.*wa-eligible5-oc6knj" >/dev/null; then
  ok "topup: spawns for the eligible sibling when the other routed candidate has an EPIC-prefixed title"
else
  bad "topup: did NOT spawn for wa-eligible5-oc6knj — EPIC-title defense-in-depth not wired in, or over-broad (log: $LOG_TUE5)"
fi
if echo "$LOG_TUE5" | grep "wa-epic-oc6knj" >/dev/null; then
  bad "topup: spawned (or considered) the EPIC-titled candidate — --exclude-type=epic alone missed it (issue_type was mistagged task) and the title-regex defense-in-depth the worker probe relies on (ga-7ha7g) is missing from top-up"
else
  ok "topup: never considers the EPIC-titled candidate"
fi

# ── Scenario TOPUP-RIG: rig-scoped fallback (ga-q0ewpu) ───────────────────────
# The pending-bead query above only ever looked at $GC_CITY. A rig-native
# (wa-*/ps-*) bead routed to a pool at session cap was therefore invisible to
# top-up forever — measured live: wa-52q8u, wa-ah359, wa-c1hgd stranded
# routed+unassigned until a human ran pilot-manual-reclaim.sh by hand. Fix
# adds _topup_rig_pending(), a fallback that iterates every non-HQ rig store
# the same way _scan_rig_fallback_pool (L7643) already does for the primary
# candidate scan.
#
# run_topup_rig_scenario deliberately leaves PILOT_TEST_WA_WORKER_TOPUP_PENDING
# UNSET (unlike run_topup_scenario above, which always sets it) so the
# HQ-scoped query takes its real (shimmed) code path instead of the seam
# short-circuit. The default bd shim's catch-all (`*) printf '[]'`, no case
# arm matches `ready --metadata-field`) makes that HQ probe resolve empty
# here, isolating the ga-q0ewpu rig fallback — engaged via its OWN test seam,
# PILOT_TEST_WA_WORKER_TOPUP_RIG_PENDING — as the only thing under test.
#   $1=PILOT_TEST_WA_WORKER_LIVE_COUNT
#   $2=PILOT_TEST_WA_WORKER_TOPUP_RIG_PENDING (bead id, or "" for none)
#   $3=DRY_RUN (default 1)
# ga-swnsg3: same healthy-Dolt override rationale as run_topup_scenario above.
run_topup_rig_scenario() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN="${3:-1}" \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    FAKE_BLOCKED_IDS="" \
    FAKE_BUGS_JSON="[]" \
    FAKE_TIER2_JSON="[]" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS="100" \
    PILOT_TEST_WA_WORKER_LIVE_COUNT="${1:-0}" \
    GC_VARIABLE_SESSION_COUNT_OVERRIDE="${1:-0}" \
    PILOT_TEST_WA_WORKER_TOPUP_RIG_PENDING="${2:-}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario TOPUP-RIG-1: HQ has no routed-unassigned bead but a RIG store does → still spawns (ga-q0ewpu)"
LOG_TUR1="$(run_topup_rig_scenario "3" "wa-rig-pending1" "0")"
if echo "$LOG_TUR1" | grep "ga-93yxc: pool top-up — wa-worker has free capacity (live=3 < 4) and wa-rig-pending1 is routed+unassigned with no worker from a prior sweep — spawning." >/dev/null; then
  ok "topup: finds a rig-native routed-unassigned bead when HQ has none, and spawns for it (ga-q0ewpu fix present)"
else
  bad "topup: did NOT spawn for a rig-native pending bead despite HQ being empty — ga-q0ewpu regression (rig-native routed beads strand at pool-cap forever, same as the live wa-52q8u/wa-ah359/wa-c1hgd incident)"
fi

echo "Scenario TOPUP-RIG-2: HQ empty AND no rig has a pending bead either → correctly no-ops"
LOG_TUR2="$(run_topup_rig_scenario "1" "" "0")"
if echo "$LOG_TUR2" | grep "ga-93yxc: pool top-up" >/dev/null; then
  bad "topup: attempted a spawn with no pending bead in HQ or any rig — should be a silent no-op"
else
  ok "topup: correctly no-ops when neither HQ nor any rig has a routed-unassigned bead"
fi

echo "Scenario TOPUP-RIG-3: structural — rig fallback exists and mirrors the HQ query shape"
has "$DISPATCHER" '_topup_rig_pending\(\)' \
  "_topup_rig_pending helper is defined (rig-scoped fallback for the top-up pending-bead query)"
has "$DISPATCHER" 'bd -C "\$_rp" ready --metadata-field "gc\.routed_to=\$_pool" --unassigned' \
  "rig-scoped pending query mirrors the HQ query exactly, just -C \$_rp instead of -C \$GC_CITY"
has "$DISPATCHER" '_TOPUP_RIG_PATHS_JSON=\$\(gc_json_or_unknown gc --city "\$GC_CITY" rig list --json\)' \
  "_TOPUP_RIG_PATHS_JSON is populated from a real 'gc rig list --json' call, same as _scan_rig_fallback_pool/_pilot_emit_dispatchable"
has "$DISPATCHER" '_TOPUP_RIG_PATHS=\$\(printf' \
  "_TOPUP_RIG_PATHS is derived from _TOPUP_RIG_PATHS_JSON"
has "$DISPATCHER" 'done <<< "\$_TOPUP_RIG_PATHS"' \
  "_topup_rig_pending's loop consumes _TOPUP_RIG_PATHS, the pre-computed rig-path list"

# ── Scenario 16s–16v: phantom-claim guard (FOLLOW-UP #1, ga-9yb5s+) ──────────
# A live crew member may hold story.assignee but NEVER start the build (phantom).
# The phantom-claim guard inside _beadid_live_crew_owner must RELEASE (return 1)
# when NO crew branch exists AND the bead is stale (>45min). It must KEEP when
# a branch exists OR the bead is recent. PILOT_TEST_CREW_BRANCH_BEADS controls
# _beadid_has_crew_branch; PILOT_TEST_PHANTOM_STALE_BEADS controls staleness.

NS_ORACLE_SESS='{"sessions":[{"session_name":"oracle-wa","closed":false}]}'

# 16s: phantom — crew assignee live, no branch, stale → RELEASE (not "refusing to release").
NS_PHANTOM='[{"id":"tt-ns-phantom","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
echo "Scenario 16s: phantom-guard — stale crew-owned bead with no branch is released"
LOG16S="$(run_neverstarted "$NS_PHANTOM" "" "$NS_ORACLE_SESS" '{"tt-ns-phantom":"oracle-wa"}' "" "" "tt-ns-phantom")"
if echo "$LOG16S" | grep "releasing never-started in-flight bead tt-ns-phantom" >/dev/null; then
  ok "phantom-guard: stale crew-assigned bead with no branch is released (FOLLOW-UP #1)"
else
  bad "phantom-guard DID NOT release stale crew-assigned no-branch bead tt-ns-phantom (still blocking wa-worker pool)"
fi
if echo "$LOG16S" | grep "refusing to release" >/dev/null; then
  bad "phantom-guard still logged 'refusing to release' for phantom bead tt-ns-phantom (ga-9yb5s not phantom-aware)"
else
  ok "phantom-guard: 'refusing to release' log NOT emitted for phantom bead (correct)"
fi

# 16t: active branch — crew assignee live, branch exists, stale → KEEP (real work).
NS_PHANTOM_BR='[{"id":"tt-ns-phantom-br","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'"}}]'
echo "Scenario 16t: phantom-guard — crew-owned bead WITH a branch is kept (active build)"
LOG16T="$(run_neverstarted "$NS_PHANTOM_BR" "" "$NS_ORACLE_SESS" '{"tt-ns-phantom-br":"oracle-wa"}' "" "tt-ns-phantom-br" "tt-ns-phantom-br")"
if echo "$LOG16T" | grep "releasing never-started in-flight bead tt-ns-phantom-br" >/dev/null; then
  bad "REGRESSION (phantom-guard): released a crew-owned bead that HAS a branch (active build stolen)"
else
  ok "phantom-guard KEEPS crew-owned bead when a branch exists (active build protected)"
fi

# 16u: recent — crew assignee live, no branch, fresh (<45min dispatch) → KEEP.
NS_FRESH_DISP="$(( $(date +%s) - 600 ))"   # 10 min ago — within the 45min phantom window (ga-ipk1oz: from NOW, not from NS_NOW captured ~5000 lines earlier)
NS_PHANTOM_FR='[{"id":"tt-ns-phantom-fr","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_FRESH_DISP"'"}}]'
echo "Scenario 16u: phantom-guard — recent crew-owned bead (no branch, <45min) is kept"
# PILOT_TEST_PHANTOM_STALE_BEADS is empty → the guard uses the timestamp path;
# since the bd shim returns no updated_at the epoch parse yields 0 → fail-conservative KEEP.
LOG16U="$(run_neverstarted "$NS_PHANTOM_FR" "" "$NS_ORACLE_SESS" '{"tt-ns-phantom-fr":"oracle-wa"}' "" "" "")"
if echo "$LOG16U" | grep "releasing never-started in-flight bead tt-ns-phantom-fr" >/dev/null; then
  bad "REGRESSION (phantom-guard): released a crew-owned bead that is within the 45min window"
else
  ok "phantom-guard KEEPS crew-owned bead that is within the staleness window (recent claim safe)"
fi

# 16v: structural checks for the phantom-guard knob and seam.
echo "Scenario 16v: phantom-guard structural — knob and test seam wired"
has "$DISPATCHER" 'PILOT_PHANTOM_STALE_SECS'             "phantom staleness knob defined (default 2700 = 45min)"
has "$DISPATCHER" 'PILOT_TEST_PHANTOM_STALE_BEADS'       "phantom staleness test seam wired"
has "$DISPATCHER" 'phantom: stale.*no branch'            "phantom-guard release path has identifying log/comment"

# ── Scenario 16w–16y: sling gate-marker guard (ga-d2jil) ─────────────────────
# The "fix bug"/"build story" sling-task dispatch shape writes progress labels
# (gate:reviewing, gate:needs-fix, …) onto the SLING/TASK bead, never mirrored
# back onto the story/bug bead evaluated here. A dog builder that FINISHED and
# submitted to the gate then drain-acks — _session_is_live_builder CORRECTLY
# reports it as not-live (an adhoc worker never resumes) — so absent this guard
# the already-gated bead falls through 16f's dead-worker path and gets
# released, triggering a fully redundant second dispatch (root cause of the
# live ga-tgo7q double-dispatch incident, 2026-07-02).

# 16w: sling assignee looks dead (same shape as 16f) BUT the sling carries a
# gate:* label → KEEP. This is the exact incident shape: trustworthy roster,
# provably-not-live builder, work already at the gate.
echo "Scenario 16w: ga-d2jil — a sling carrying a gate:* label protects the bead even with a dead-looking builder session"
NS_ATGATE='[{"id":"tt-ns-atgate","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-atgate"}}]'
LOG16W="$(run_neverstarted "$NS_ATGATE" "" "$NS_SESS" '{"tt-sling-atgate":"ghost-wa"}' "" "" "" '{"tt-sling-atgate":"gate:reviewing"}')"
if echo "$LOG16W" | grep "releasing never-started in-flight bead tt-ns-atgate" >/dev/null; then
  bad "REGRESSION (ga-d2jil): released a bead whose SLING carries a gate:* label (already reached the gate — false double-dispatch)"
else
  ok "bead kept when its sling/task carries a gate:* label, even with a provably-dead builder session (ga-d2jil)"
fi

# 16x: control — identical dead-worker shape to 16f, but with NO sling label at
# all → still RELEASE. Proves 16w's protection comes from the label, not merely
# from fetching sling JSON, and that 16f's original behavior is unchanged.
echo "Scenario 16x: ga-d2jil control — dead-worker sling with NO gate label still releases (16f unchanged)"
NS_DEAD2='[{"id":"tt-ns-dead2","description":"fixture body — context for veto test","status":"open","labels":["story:in-flight","pilot:dispatched"],"metadata":{"pilot.dispatched_at":"'"$NS_OLD"'","pilot.sling_bead":"tt-sling-dead2"}}]'
LOG16X="$(run_neverstarted "$NS_DEAD2" "" "$NS_SESS" '{"tt-sling-dead2":"ghost-wa"}')"
if echo "$LOG16X" | grep "releasing never-started in-flight bead tt-ns-dead2" >/dev/null; then
  ok "control: dead-worker sling with no gate label still releases (ga-d2jil did not weaken 16f)"
else
  bad "REGRESSION (ga-d2jil control): a dead-worker sling with NO gate label was kept (over-protection introduced)"
fi

# 16y: structural — the sling gate-marker guard is wired. Pattern updated for
# ga-pb8z5 attempt 2: the guard used to be an inline unconditional
# `case ",$_sling_labels," in *,gate:*) continue` (any gate:* label blocks
# forever, including stale story-level history); it now delegates to the same
# _ns_label_blocks_release predicate Guard 1 uses, so gate:needs-fix/
# gate:fix-attempt:N history alone no longer re-blocks a self-referential
# sling (see 16d8/16d9/16d10 above for the behavioral coverage).
echo "Scenario 16y: ga-d2jil structural — sling gate-marker guard wired"
has "$DISPATCHER" '_ns_label_blocks_release "\$_sling_labels" && continue' \
  "sling gate-marker guard checks the sling/task bead's own labels for gate:* via the shared _ns_label_blocks_release predicate (ga-d2jil + ga-pb8z5 attempt 2)"

# ── Scenario PS-WORKER: ps-worker ephemeral pool routing (ga-mfeip mirror) ───
# A ps-* rig-native story:approved bead must route to ps-worker (NOT batista-ps).
# Uses a custom gc shim that returns the property_scrapers rig path so
# STORY_BEAD_CITY != GC_CITY → _IS_RIG_NATIVE=1, and the DRY_RUN log emits
# "WOULD: gc ... session new ps-worker --no-attach". Mirrors the wa-worker test seam.
PS_FAKE_RIG_DIR="$WORK/fake-ps-rig"
mkdir -p "$PS_FAKE_RIG_DIR"
PS_SHIMBIN="$WORK/ps-bin"
mkdir -p "$PS_SHIMBIN"; _st_shimdir_ready "$PS_SHIMBIN"

# Custom gc shim: returns property_scrapers rig at PS_FAKE_RIG_DIR (makes _IS_RIG_NATIVE=1).
cat > "$PS_SHIMBIN/gc" <<PS_GC_EOF
#!/usr/bin/env bash
case "\$*" in
  *"rig list"*)      printf '{"rigs":[{"name":"property_scrapers","path":"$PS_FAKE_RIG_DIR","hq":false}]}' ;;
  *sling*)           printf '{"bead_id":"tt-ps-sling-1"}' ;;
  *"session list"*)  printf '{"sessions":[]}' ;;
  *"session new"*)   : ;;
  *"session nudge"*) : ;;
  *) : ;;
esac
exit 0
PS_GC_EOF
chmod +x "$PS_SHIMBIN/gc"
# Reuse the standard bd and notify shims.
ln -sf "$SHIMBIN/bd"     "$PS_SHIMBIN/bd"
ln -sf "$SHIMBIN/notify" "$PS_SHIMBIN/notify"

# ps-* rig-native story:approved fixture — spatial join MDS bug, no external deps.
PS_WORKER_FX='[{"id":"ps-test1","title":"Corrigir spatial join MDS — area poligono sem intersecao","priority":2,"issue_type":"feature","description":"fixture body — spatial join bug, no external deps (canary bead analogue for ps-worker pool test)","status":"open","labels":["story:approved","lane:small"],"assignee":null,"created_at":"2026-06-16T00:00:00Z","metadata":{"story.rig":"property_scrapers"}}]'

# Helper: run a DRY sweep with PS_SHIMBIN and PILOT_WA_RIG_TIER2_OVERRIDE.
# $1=FAKE_BUGS_JSON (use "[]" for ps-only test)
# $2=PILOT_WA_RIG_TIER2_OVERRIDE (the ps bead fixture JSON)
# $3=PILOT_TEST_PS_WORKER_LIVE_COUNT (pool slot count to inject)
run_ps_worker_dispatch() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$PS_SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="${1:-[]}" \
    FAKE_BLOCKED_IDS="" \
    PILOT_WA_RIG_APPROVED_QUERIES=1 \
    PILOT_WA_RIG_TIER2_OVERRIDE="${2:-[]}" \
    PILOT_TEST_PS_WORKER_LIVE_COUNT="${3:-0}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario PS-WORKER-A: property_scrapers rig-native story:approved bead routes to ps-worker (NOT batista-ps)"
LOG_PSW="$(run_ps_worker_dispatch "[]" "$PS_WORKER_FX" "0")"
if echo "$LOG_PSW" | grep "Builder target: ps-worker" >/dev/null; then
  ok "ps-worker: Builder target is ps-worker (property_scrapers routing correct)"
else
  bad "ps-worker: Builder target is NOT ps-worker — routing broken (expected ps-worker, not batista-ps)"
fi
if echo "$LOG_PSW" | grep "session new ps-worker --no-attach" >/dev/null; then
  ok "ps-worker: DRY_RUN log shows rig-native spawn 'WOULD: gc ... session new ps-worker --no-attach'"
else
  bad "ps-worker: 'session new ps-worker --no-attach' NOT in log — spawn arm missing or rig-native path not triggered"
fi
if echo "$LOG_PSW" | grep "batista-ps" >/dev/null; then
  bad "ps-worker: batista-ps appeared in dispatch log — old routing NOT replaced"
else
  ok "ps-worker: batista-ps NOT in dispatch log (routing correctly migrated to ps-worker)"
fi

echo "Scenario PS-WORKER-B: structural — ps-worker pool wiring verified in dispatcher"
has "$DISPATCHER" 'PILOT_PS_WORKER_MAX'               "PILOT_PS_WORKER_MAX cap knob defined"
has "$DISPATCHER" 'PILOT_TEST_PS_WORKER_LIVE_COUNT'   "PILOT_TEST_PS_WORKER_LIVE_COUNT test seam wired"
has "$DISPATCHER" 'PILOT_SPAWN_PS_WORKER'             "PILOT_SPAWN_PS_WORKER toggle wired"
has "$DISPATCHER" 'gc\.routed_to=ps-worker'           "gc.routed_to=ps-worker stamped before spawn"
has "$DISPATCHER" 'session new ps-worker --no-attach' "spawn arm uses gc session new ps-worker --no-attach"

# ── Scenario POOL-STORE (ga-653ilw): a bead in a store the target pool cannot read must NOT be dispatched to it ──
# The lx-b5q incident, end to end through the REAL dispatcher in DRY_RUN. lx-b5q lives in the LEXBH store; its text
# ("terreno") makes bead_content_rig call it a property_scrapers domain build, and with batista-ps suspended the
# ga-wnojmm fallback reroutes it to the ps-worker pool — reassigning STORY_RIG but leaving STORY_BEAD_CITY on the
# lexbh store (the log said "assigning lx-b5q -> ps-worker ... in /Users/athos/gt/lexbh"). ps-worker's probe runs
# from property_scrapers/crew/worker, so it can never find a lexbh bead: the top-up then opened 251 workers for it.
# Pre-fix this dry run logged "WOULD: gc ... session new ps-worker --no-attach" for the lexbh bead; now it refuses.
# The gc shim registers BOTH rigs at distinct fake dirs, so STORY_BEAD_CITY (lexbh dir) != the pool's store (ps dir).
LX_FAKE_RIG_DIR="$WORK/fake-lx-rig"
mkdir -p "$LX_FAKE_RIG_DIR"
LX_SHIMBIN="$WORK/lx-bin"
mkdir -p "$LX_SHIMBIN"; _st_shimdir_ready "$LX_SHIMBIN"
cat > "$LX_SHIMBIN/gc" <<LX_GC_EOF
#!/usr/bin/env bash
case "\$*" in
  *"rig list"*)      printf '{"rigs":[{"name":"lexbh","path":"$LX_FAKE_RIG_DIR","hq":false},{"name":"property_scrapers","path":"$PS_FAKE_RIG_DIR","hq":false}]}' ;;
  *sling*)           printf '{"bead_id":"tt-lx-sling-1"}' ;;
  *"session list"*)  printf '{"sessions":[]}' ;;
  *) : ;;
esac
exit 0
LX_GC_EOF
chmod +x "$LX_SHIMBIN/gc"
ln -sf "$SHIMBIN/bd"     "$LX_SHIMBIN/bd"
ln -sf "$SHIMBIN/notify" "$LX_SHIMBIN/notify"

# $1=PILOT_WA_RIG_TIER2_OVERRIDE (candidate JSON)  $2=PILOT_TEST_PS_WORKER_LIVE_COUNT  $3=PILOT_POOL_STORE_GUARD (default on)
run_lx_pool_dispatch() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$LX_SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="[]" \
    FAKE_BLOCKED_IDS="" \
    PILOT_SUSPENDED_CREWS_OVERRIDE="batista-ps" \
    PILOT_WA_RIG_APPROVED_QUERIES=1 \
    PILOT_WA_RIG_TIER2_OVERRIDE="${1:-[]}" \
    PILOT_TEST_PS_WORKER_LIVE_COUNT="${2:-0}" \
    PILOT_POOL_STORE_GUARD="${3:-1}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario POOL-STORE-A (ga-653ilw): the lx-b5q shape — lexbh-store bead rerouted to ps-worker is REFUSED, no worker is spawned for it"
LOG_PSB_A="$(run_lx_pool_dispatch "$LX_TERRENO" "0")"
if echo "$LOG_PSB_A" | grep -F "ga-wnojmm: lx-dnwtest is a property_scrapers domain build" >/dev/null \
   && echo "$LOG_PSB_A" | grep -F "bead_city=$LX_FAKE_RIG_DIR" >/dev/null; then
  ok "precondition: the fixture is the real lx-b5q shape (rerouted to the ps-worker pool by ga-wnojmm while its bead_city is still the lexbh store)"
else
  bad "precondition failed: the fixture did not reproduce 'ga-wnojmm reroute + bead_city=lexbh' — the result below is not trustworthy (log: $(echo "$LOG_PSB_A" | tr '\n' '|' | cut -c1-600))"
fi
if echo "$LOG_PSB_A" | grep -E "session new ps-worker --no-attach" >/dev/null; then
  bad "REGRESSION (ga-653ilw): the dispatcher would spawn a ps-worker for a bead living in the LEXBH store — a worker that can never see it (the 251-session loop)"
else
  ok "ga-653ilw: NO ps-worker spawn is planned for the lexbh-store bead"
fi
if echo "$LOG_PSB_A" | grep -F "WOULD REFUSE (ga-653ilw): lx-dnwtest" >/dev/null; then
  ok "ga-653ilw: the dry run reports the refusal (and names the bead)"
else
  bad "ga-653ilw: no 'WOULD REFUSE (ga-653ilw)' line for lx-dnwtest in the log"
fi
if echo "$LOG_PSB_A" | grep -E "RIG-NATIVE path \(ga-mfeip\)|WOULD DISPATCH" >/dev/null; then
  bad "ga-653ilw: the lexbh-store bead still reached the rig-native dispatch path"
else
  ok "ga-653ilw: the lexbh-store bead never reached the rig-native dispatch path"
fi

echo "Scenario POOL-STORE-B (ga-653ilw): kill switch PILOT_POOL_STORE_GUARD=0 restores the old behaviour (proves A exercised the guard, not something else)"
LOG_PSB_B="$(run_lx_pool_dispatch "$LX_TERRENO" "0" "0")"
if echo "$LOG_PSB_B" | grep -E "session new ps-worker --no-attach" >/dev/null; then
  ok "kill switch: with the guard off the old behaviour returns (a ps-worker is planned for the lexbh bead)"
else
  bad "kill switch: PILOT_POOL_STORE_GUARD=0 did not restore the old dispatch — scenario A may be passing for the wrong reason (log: $(echo "$LOG_PSB_B" | tr '\n' '|' | cut -c1-500))"
fi

echo "Scenario POOL-STORE-C (ga-653ilw, control): a bead in the pool's OWN store still dispatches to ps-worker with the guard on"
LOG_PSB_C="$(run_lx_pool_dispatch "$PS_WORKER_FX" "0")"
if echo "$LOG_PSB_C" | grep -E "session new ps-worker --no-attach" >/dev/null && ! echo "$LOG_PSB_C" | grep -F "WOULD REFUSE (ga-653ilw)" >/dev/null; then
  ok "control: ps-test1 (property_scrapers store -> ps-worker) is untouched by the guard"
else
  bad "control: the guard interfered with a bead in the pool's own store (log: $(echo "$LOG_PSB_C" | tr '\n' '|' | cut -c1-500))"
fi

# Helper: same as run_ps_worker_dispatch but also injects the ga-htjni ownership-
# guard test seams (ga-sndpm), so a scenario can simulate the routed candidate
# already having a crew branch (signal a) or an active gate marker (signal d).
# $4=PILOT_TEST_CREW_BRANCH_BEADS  $5=PILOT_TEST_GATE_ACTIVE_BEADS
run_ps_worker_dispatch_own_guard() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$PS_SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="${1:-[]}" \
    FAKE_BLOCKED_IDS="" \
    PILOT_WA_RIG_APPROVED_QUERIES=1 \
    PILOT_WA_RIG_TIER2_OVERRIDE="${2:-[]}" \
    PILOT_TEST_PS_WORKER_LIVE_COUNT="${3:-0}" \
    PILOT_TEST_CREW_BRANCH_BEADS="${4:-}" \
    PILOT_TEST_GATE_ACTIVE_BEADS="${5:-}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario POOL-OWN-A (ga-sndpm): routed-pool dispatch REFUSED when candidate already has a crew branch (signal a)"
LOG_POA="$(run_ps_worker_dispatch_own_guard "[]" "$PS_WORKER_FX" "0" "ps-test1" "")"
# ga-6hkzy: PILOT_TEST_CREW_BRANCH_BEADS is a STATIC seam, visible for the whole
# dispatch_one() call — so the EARLY ga-htjni guard (~L3392, right after claim) sees
# the signal and refuses BEFORE the LATE ga-sndpm re-verification (~L4005, right before
# the pool write) is ever reached. Confirmed via the un-grepped dispatcher log: it shows
# "ga-htjni: REFUSING dispatch of ps-test1 ... (branch:crew/*/ps-test1)", never the
# ga-sndpm line. That's correct layering, not a regression — ga-sndpm exists to catch a
# signal that FIRST appears in the wall-clock gap between the two checks (a real race a
# static seam can't simulate, see the ga-sndpm block comment). Accept refusal from EITHER
# guard as the pass condition (both give the identical collision-safe outcome); signal-(a)
# logic itself already has isolated unit coverage under Scenario 22h (ga-htjni). The
# ga-sndpm call site's continued existence is verified structurally below (POOL-OWN-STRUCT).
if echo "$LOG_POA" | grep -E "ga-(htjni|sndpm): REFUSING (routed-pool )?dispatch of ps-test1" >/dev/null; then
  ok "pool-own(a): routed-pool dispatch refused when a crew branch already exists for the candidate"
else
  bad "pool-own(a): REGRESSION — no ownership-guard refusal logged; a bead with an existing crew branch would still get gc.routed_to stamped (collision risk)"
fi
if echo "$LOG_POA" | grep "session new ps-worker --no-attach" >/dev/null; then
  bad "pool-own(a): REGRESSION — pool worker spawn happened despite an existing crew branch for the candidate"
else
  ok "pool-own(a): pool worker spawn correctly skipped"
fi
# ga-8jxe1 AC4: this real end-to-end sweep (1 candidate, 1 ownership-guard refusal)
# is exactly the shape that made the original bug hard to diagnose — the log used
# to say only "dispatched=0" with no hint the guard was the cause.
if echo "$LOG_POA" | grep "ga-8jxe1: ownership-guard vetoed 1 candidate(s) this sweep." >/dev/null; then
  ok "ga-8jxe1 AC4: sweep summary reports the ownership-guard veto count for a real refusal (was invisible before)"
else
  bad "ga-8jxe1 AC4: REGRESSION — veto count missing from the sweep summary despite a real ownership-guard refusal"
fi

echo "Scenario POOL-OWN-D (ga-sndpm): routed-pool dispatch REFUSED when candidate has an ACTIVE gate marker (signal d)"
LOG_POD="$(run_ps_worker_dispatch_own_guard "[]" "$PS_WORKER_FX" "0" "" "ps-test1")"
# ga-6hkzy: same static-seam reasoning as POOL-OWN-A above — ga-htjni fires first with
# "(gating:active)" and the dispatch never reaches the ga-sndpm re-verification call site.
if echo "$LOG_POD" | grep -E "ga-(htjni|sndpm): REFUSING (routed-pool )?dispatch of ps-test1" >/dev/null; then
  ok "pool-own(d): routed-pool dispatch refused when an active gate marker already exists for the candidate"
else
  bad "pool-own(d): REGRESSION — no ownership-guard refusal logged; a bead being actively gated would still get gc.routed_to stamped (collision risk)"
fi
if echo "$LOG_POD" | grep "session new ps-worker --no-attach" >/dev/null; then
  bad "pool-own(d): REGRESSION — pool worker spawn happened despite an active gate marker for the candidate"
else
  ok "pool-own(d): pool worker spawn correctly skipped"
fi

echo "Scenario POOL-OWN-CTL (ga-sndpm): control — routed-pool dispatch STILL proceeds when candidate is genuinely free"
LOG_POCTL="$(run_ps_worker_dispatch_own_guard "[]" "$PS_WORKER_FX" "0" "" "")"
if echo "$LOG_POCTL" | grep "ga-sndpm: REFUSING routed-pool dispatch" >/dev/null; then
  bad "pool-own(control): REGRESSION — a genuinely free candidate was refused (over-blocking)"
else
  ok "pool-own(control): a genuinely free candidate is NOT refused (no over-blocking)"
fi
if echo "$LOG_POCTL" | grep "session new ps-worker --no-attach" >/dev/null; then
  ok "pool-own(control): pool worker spawn still proceeds for a genuinely free candidate"
else
  bad "pool-own(control): REGRESSION — pool worker spawn missing even with no competing ownership signal"
fi
# ga-8jxe1 AC4 control: zero refusals this sweep → the summary line must stay
# absent entirely, not print "vetoed 0 candidate(s)" noise every sweep.
if echo "$LOG_POCTL" | grep "ownership-guard vetoed" >/dev/null; then
  bad "ga-8jxe1 AC4: veto-count line appeared despite ZERO refusals this sweep (should stay silent when nothing was vetoed)"
else
  ok "ga-8jxe1 AC4: veto-count line correctly absent when nothing was vetoed this sweep"
fi

echo "Scenario POOL-OWN-STRUCT (ga-sndpm): structural — ownership guard still re-verified at BOTH call sites"
# POOL-OWN-A/D above can only observe whichever guard fires FIRST (ga-htjni, by code
# order) when driven through a static test seam — they cannot behaviorally reach the LATE
# ga-sndpm call site to prove it specifically still exists. Guard that gap structurally
# instead (same idiom as the engaged-skip dual-loop check ~L937): count call sites of the
# exact guard invocation. Expect >=2 (ga-htjni ~L3394 + ga-sndpm ~L4005) — if a future
# refactor deletes the late re-verification, this count drops to 1 and catches the
# regression even though POOL-OWN-A/D would stay green (masked by the early guard).
[ "$(grep -cE '_ownership_guard_should_refuse "\$STORY_ID" "\$STORY" "\$STORY_BEAD_CITY"' "$DISPATCHER")" -ge 2 ] \
  && ok "ga-sndpm: ownership guard re-verified at BOTH call sites (early ga-htjni + late pool-write re-check)" \
  || bad "ga-sndpm: ownership guard call-site count regressed — late re-verification before the pool write may have been removed (claim-to-write race window reopened)"

# ── Scenario QM7U (ga-qm7u): live-verify-first section injected when a candidate
# carries prior zero-progress reclaim history ─────────────────────────────────
# ga-qm7u incident: a bead whose reported symptom was already fixed LIVE outside
# the bd/gate flow was blind-redispatched 3x over ~2h, each builder finding
# nothing to build and idling out the full 25min reclaim-guard TTL before being
# caught. _filter_candidates already caps redispatch at pilot:reclaim-count>=3
# (ga-am6h) — but that only stops it AFTER 3 blind cycles. This adds a builder-
# facing nudge (mirrors the existing gate:fix-attempt / GATE_FIX_SECTION
# pattern ~L3330): once a candidate carries ANY reclaim history
# (pilot:reclaim-count>=1), tell the next builder to verify live BEFORE writing
# code, so an already-fixed bead resolves in minutes (via the existing
# no-changes close convention) instead of burning another full idle cycle.
QM7U_BUG_RC1='[{"id":"ga-qm7ut1","title":"qm7u reclaim-count 1 fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["pilot:reclaim-count:1"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}}]'
QM7U_BUG_RC2='[{"id":"ga-qm7ut2","title":"qm7u reclaim-count 2 fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["pilot:reclaim-count:2"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}]'
QM7U_BUG_NONE='[{"id":"ga-qm7ut0","title":"qm7u no reclaim-count fixture","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:03Z","metadata":{}}]'

echo "Scenario QM7U-a (ga-qm7u): pilot:reclaim-count:1 → live-verify-first section injected into dispatch prompt"
LOG_QM7U_A="$(run_capacity_reuse 1 "$QM7U_BUG_RC1" "$GT4_SESS_NONE")"
if echo "$LOG_QM7U_A" | grep "ga-qm7ut1 has pilot:reclaim-count:1 — injecting live-verify-first section" >/dev/null; then
  ok "ga-qm7u: reclaim-count:1 candidate gets the live-verify-first section injected"
else
  bad "ga-qm7u: reclaim-count:1 candidate did NOT get the live-verify-first section injected (log: $LOG_QM7U_A)"
fi

echo "Scenario QM7U-b (ga-qm7u): pilot:reclaim-count:2 → live-verify-first section still injected"
LOG_QM7U_B="$(run_capacity_reuse 1 "$QM7U_BUG_RC2" "$GT4_SESS_NONE")"
if echo "$LOG_QM7U_B" | grep "ga-qm7ut2 has pilot:reclaim-count:2 — injecting live-verify-first section" >/dev/null; then
  ok "ga-qm7u: reclaim-count:2 candidate gets the live-verify-first section injected"
else
  bad "ga-qm7u: reclaim-count:2 candidate did NOT get the live-verify-first section injected (log: $LOG_QM7U_B)"
fi

echo "Scenario QM7U-c (ga-qm7u): no pilot:reclaim-count label → section NOT injected (no regression on common case)"
LOG_QM7U_C="$(run_capacity_reuse 1 "$QM7U_BUG_NONE" "$GT4_SESS_NONE")"
if echo "$LOG_QM7U_C" | grep "injecting live-verify-first section" >/dev/null; then
  bad "ga-qm7u: REGRESSION — live-verify-first section injected with no reclaim-count history (log: $LOG_QM7U_C)"
else
  ok "ga-qm7u: no reclaim-count label → section correctly NOT injected"
fi

# QM7U-a/b/c above all route through the BUG-tier DISPATCH_TASK heredoc (they use
# issue_type:"bug", which _bead_tier() always maps to DISPATCH_TIER="bug"). The
# feature/story-tier heredoc has its own separate $LIVE_VERIFY_SECTION injection
# site — untested by QM7U-a/b/c — so a future edit could silently drop it there
# while every other QM7U scenario (and the whole 400+ suite) stays green. Exercise
# the HQ TIER2 (story:approved) path via run_hq_tier2 (Scenario 25's runner) so this
# site is covered too.
echo "Scenario QM7U-d (ga-qm7u): feature-tier (story:approved) candidate with pilot:reclaim-count:1 → live-verify-first section injected (covers the OTHER DISPATCH_TASK template)"
QM7U_FEATURE_RC1='[{"id":"ga-qm7utf1","title":"qm7u feature-tier reclaim-count 1 fixture","priority":2,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:approved","pilot:reclaim-count:1"],"assignee":null,"created_at":"2026-06-01T00:00:04Z","metadata":{"story.criterios":"fixture acceptance criteria for veto test"}}]'
LOG_QM7U_D="$(run_hq_tier2 "$QM7U_FEATURE_RC1")"
if echo "$LOG_QM7U_D" | grep "ga-qm7utf1 has pilot:reclaim-count:1 — injecting live-verify-first section" >/dev/null; then
  ok "ga-qm7u: feature-tier candidate with reclaim-count:1 gets the live-verify-first section injected (story/feature DISPATCH_TASK template covered)"
else
  bad "ga-qm7u: feature-tier candidate with reclaim-count:1 did NOT get the live-verify-first section injected (log: $LOG_QM7U_D)"
fi

grep -qE 'PRIOR ZERO-PROGRESS ATTEMPT' "$DISPATCHER" \
  && ok "ga-qm7u: dispatch prompt template carries the live-verify-first section marker" \
  || bad "ga-qm7u: live-verify-first section marker missing from dispatch prompt templates"

# Structural: both DISPATCH_TASK heredocs (bug-tier and feature-tier) must inject
# $LIVE_VERIFY_SECTION — a bare grep for the marker (above) is satisfied by the
# variable's definition alone and would stay green even if a future edit dropped
# one of the two injection sites. Count exact injection-line occurrences instead.
[ "$(grep -cE '^\$LIVE_VERIFY_SECTION$' "$DISPATCHER")" -eq 2 ] \
  && ok "ga-qm7u: \$LIVE_VERIFY_SECTION injected at both DISPATCH_TASK sites (bug-tier + feature-tier)" \
  || bad "ga-qm7u: \$LIVE_VERIFY_SECTION injection-site count != 2 — one of the two dispatch templates lost its injection"

# ── Scenario ga-6jqr: dedup blind to dog fix/<bead>-* branches ──────────────────
# Bug ga-6jqr: the Pilot double-dispatched a builder to a bead a DOG had already
# branched (fix/ga-oo66-gate-park-mail-author), burning a whole worker cycle,
# because the 3 branch-existence probes (_filter_built L1635, _target_has_real_branch
# L2114, _beadid_has_crew_branch's ls-remote L2417) matched ONLY crew/*/<bead> — the
# NAMED-CREW convention — never fix/<bead>-<slug>, the convention DOG builders
# actually push. This is a MUTATION test: PILOT_TEST_BRANCH_BEADS /
# PILOT_TEST_CREW_BRANCH_BEADS are explicitly left UNSET so the REAL git ref-matching
# code runs — every other scenario in this file drives those hermetic seams instead,
# which bypass exactly the code this bug lives in, so a hermetic-only test could stay
# green through a regression here.
echo "Scenario ga-6jqr: Pilot branch-dedup recognizes dog fix/<bead>-* branches, not just crew/*/<bead>"

GJ6_BARE="$WORK/ga6jqr-bare.git"
GJ6_REPO="$WORK/ga6jqr-repo"
GJ6_PUSHER="$WORK/ga6jqr-pusher"
rm -rf "$GJ6_BARE" "$GJ6_REPO" "$GJ6_PUSHER"
git init -q --bare "$GJ6_BARE"

mkdir -p "$GJ6_REPO"
git init -q "$GJ6_REPO"
git -C "$GJ6_REPO" config user.email "selftest@example.com"
git -C "$GJ6_REPO" config user.name "selftest"
git -C "$GJ6_REPO" commit -q --allow-empty -m init
git -C "$GJ6_REPO" remote add origin "$GJ6_BARE"
git -C "$GJ6_REPO" push -q origin HEAD:refs/heads/main
GJ6_SHA="$(git -C "$GJ6_REPO" rev-parse HEAD)"

# crew/-shape fixtures (regression: MUST stay detected) — one local head, one
# synthesized remote-tracking ref (no real fetch needed; for-each-ref reads local refs).
# ga-qcrgi9k: every branch below carries a commit of its OWN (a child of origin/main's tip). Until then they all pointed AT that tip — branches that
# never got a commit, which are not "built" (Scenario ga-8jxe1-b, fixture 1b); this scenario is about the NAME SHAPES being recognised, so the branches
# must be real in-flight work for the veto to apply.
GJ6_WORK_SHA="$(git -C "$GJ6_REPO" commit-tree "$(git -C "$GJ6_REPO" rev-parse "$GJ6_SHA^{tree}")" -p "$GJ6_SHA" -m "fix(gj6): work in progress")"
git -C "$GJ6_REPO" branch "crew/mila/gj6-crew-l" "$GJ6_WORK_SHA"
git -C "$GJ6_REPO" update-ref "refs/remotes/origin/crew/mila/gj6-crew-r" "$GJ6_WORK_SHA"

# fix/<bead>-<slug>-shape fixtures (ga-6jqr: the NEW case) — same local + remote-tracking split.
git -C "$GJ6_REPO" branch "fix/gj6-fix-l-some-slug" "$GJ6_WORK_SHA"
git -C "$GJ6_REPO" update-ref "refs/remotes/origin/fix/gj6-fix-r-other-slug" "$GJ6_WORK_SHA"

# gj6-none: no branch anywhere (negative control).

# gj6-remoteonly: pushed straight to the bare "origin" from a THIRD, unrelated repo —
# never fetched into $GJ6_REPO's local/remote-tracking refs — so the only way to
# discover it is a LIVE ls-remote. This is the only fixture that actually exercises
# _beadid_has_crew_branch's remote-probe fallback (site 3b, L2417); every other
# fixture above short-circuits on the LOCAL for-each-ref check (site 3a).
mkdir -p "$GJ6_PUSHER"
git init -q "$GJ6_PUSHER"
git -C "$GJ6_PUSHER" config user.email "selftest@example.com"
git -C "$GJ6_PUSHER" config user.name "selftest"
git -C "$GJ6_PUSHER" commit -q --allow-empty -m init
git -C "$GJ6_PUSHER" remote add origin "$GJ6_BARE"
git -C "$GJ6_PUSHER" push -q origin HEAD:refs/heads/fix/gj6-remoteonly-slug

# ga-xohllv: _filter_built calls _beadid_branch_signal (ga-8jxe1), which itself calls
# _beadid_matched_crew_branch_ref — both missing from the extraction below. This
# scenario sets up REAL git repos with real branches, so unlike the synthetic
# PILOT_TEST_BRANCH_BEADS fixtures elsewhere in this file, the missing dependency
# here was live-exercised, not just noise (Scenario ga-rcees's own complete extraction
# further above is the proven-correct reference for this chain).
_GJ6_FILTER_BUILT_FN="$(grep '^log()' "$DISPATCHER")
$(sed -n '/^_log_exclusions() {/,/^}$/p' "$DISPATCHER")
$(awk '/^_beadid_has_active_gate_artifact\(\)/{f=1} /^_beadid_has_open_gate_marker\(\)/{f=1} /^_beadid_matched_crew_branch_ref\(\)/{f=1} /^_beadid_branch_signal\(\)/{f=1} /^_filter_built\(\)/{f=1} f{print} f&&/^}$/{f=0}' "$DISPATCHER")"
_GJ6_TARGET_HAS_REAL_BRANCH_FN="$(awk '/^_target_has_real_branch\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_GJ6_HAS_CREW_BRANCH_FN="$(awk '/^_beadid_has_crew_branch\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"

[ -n "$_GJ6_FILTER_BUILT_FN" ] && [ -n "$_GJ6_TARGET_HAS_REAL_BRANCH_FN" ] && [ -n "$_GJ6_HAS_CREW_BRANCH_FN" ] \
  || bad "ga-6jqr: failed to extract one of the 3 target functions from $DISPATCHER — awk markers drifted"

# Site 1 — _filter_built: all 4 branched fixtures dropped, only gj6-none survives.
GJ6_S1="$(
  unset PILOT_TEST_BRANCH_BEADS
  export PILOT_TEST_GATE_OPEN_BEADS="" PILOT_TEST_GATE_ACTIVE_BEADS=""
  _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ6_REPO"; printf '%s' "$GJ6_REPO"; }
  eval "$_GJ6_FILTER_BUILT_FN"
  printf '%s' '[{"id":"gj6-crew-l"},{"id":"gj6-crew-r"},{"id":"gj6-fix-l"},{"id":"gj6-fix-r"},{"id":"gj6-none"}]' \
    | _filter_built | jq -rc '[.[].id]' 2>/dev/null
)"
[ "$GJ6_S1" = '["gj6-none"]' ] \
  && ok "ga-6jqr site 1 (_filter_built, L1635): fix/<id>-* branches now recognized as built, crew/*/<id> regression-clean, no-branch bead kept" \
  || bad "ga-6jqr site 1 (_filter_built, L1635): expected only gj6-none to survive, got '$GJ6_S1'"

# Site 2 — _target_has_real_branch: exact per-id boolean check, all 4 shapes + negative control.
GJ6_S2_RESULT=""
for _id in gj6-crew-l gj6-crew-r gj6-fix-l gj6-fix-r gj6-none; do
  if (
    _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ6_REPO"; printf '%s' "$GJ6_REPO"; }
    eval "$_GJ6_TARGET_HAS_REAL_BRANCH_FN"
    _target_has_real_branch "$_id"
  ); then GJ6_S2_RESULT="${GJ6_S2_RESULT}${_id}=1 "; else GJ6_S2_RESULT="${GJ6_S2_RESULT}${_id}=0 "; fi
done
[ "$GJ6_S2_RESULT" = "gj6-crew-l=1 gj6-crew-r=1 gj6-fix-l=1 gj6-fix-r=1 gj6-none=0 " ] \
  && ok "ga-6jqr site 2 (_target_has_real_branch, L2114): fix/<id>-* detected (local+remote-tracking), crew/*/<id> regression-clean" \
  || bad "ga-6jqr site 2 (_target_has_real_branch, L2114): wrong verdicts (got '$GJ6_S2_RESULT')"

# Site 3 — _beadid_has_crew_branch: local-ref path (crew/fix, local+remote-tracking)
# PLUS the remote-only fixture that can ONLY be found via the ls-remote fallback (L2417).
GJ6_S3_RESULT=""
for _id in gj6-crew-l gj6-crew-r gj6-fix-l gj6-fix-r gj6-remoteonly gj6-none; do
  if (
    unset PILOT_TEST_CREW_BRANCH_BEADS
    _ownership_guard_repos() { _OWNERSHIP_GUARD_REPOS="$GJ6_REPO"; printf '%s' "$GJ6_REPO"; }
    eval "$_GJ6_HAS_CREW_BRANCH_FN"
    _beadid_has_crew_branch "$_id"
  ); then GJ6_S3_RESULT="${GJ6_S3_RESULT}${_id}=1 "; else GJ6_S3_RESULT="${GJ6_S3_RESULT}${_id}=0 "; fi
done
[ "$GJ6_S3_RESULT" = "gj6-crew-l=1 gj6-crew-r=1 gj6-fix-l=1 gj6-fix-r=1 gj6-remoteonly=1 gj6-none=0 " ] \
  && ok "ga-6jqr site 3 (_beadid_has_crew_branch, L2417 ls-remote fallback): fix/<id>-* detected locally AND remote-only via live ls-remote, crew/*/<id> regression-clean" \
  || bad "ga-6jqr site 3 (_beadid_has_crew_branch, L2417 ls-remote fallback): wrong verdicts (got '$GJ6_S3_RESULT')"

rm -rf "$GJ6_BARE" "$GJ6_REPO" "$GJ6_PUSHER"

echo "Scenario ga-f7bek: _filter_dispatch_gates next-action crew-routing vs waiting-on-actor collision"
# Root cause: _filter_dispatch_gates vetoed EVERY next-action:* label as "blocked on
# someone", but refino's next-action:<crew>-constroi/-reconstroi/-corrige-gate convention
# means the OPPOSITE — "ready, <crew> builds it". This silently starved 10/15 approved
# WA stories up to 24h, with only the aggregate dispatchable count reading "0" (no
# per-bead signal to shortcut the ~2h it took to root-cause the first time).
_FDG_F7BEK="$(grep '^log()' "$DISPATCHER")
$(sed -n '/^_log_exclusions() {/,/^}$/p' "$DISPATCHER")
$(sed -n '/^_filter_label_vetoes() {/,/^}$/p' "$DISPATCHER")
$(awk '/^_filter_dispatch_gates\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"

# (a) AC2+AC3, real label shapes from ga-f7bek's own investigation (wa-pltmi/91agg/
# q4os9/ys0cy) plus real WA rig data checked directly against this fix (wa-odbh9,
# wa-4e2m8): every *-constroi/*-reconstroi/*-corrige-gate form must now survive;
# blocked-on:/waiting-on:, bare-actor (next-action:mayor), and human-decision
# (next-action:athos-decide) forms must still be vetoed exactly as before.
F7BEK_FIXTURE='[
  {"id":"wa-like-pltmi","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","gate:failed","next-action:oracle-constroi","story:approved"]},
  {"id":"wa-like-91agg","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","next-action:batista-constroi","story:approved"]},
  {"id":"wa-like-q4os9","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","next-action:mayor-reconstroi","story:approved"]},
  {"id":"wa-like-ys0cy","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","next-action:oracle-corrige-gate","story:approved"]},
  {"id":"wa-like-odbh9","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:thin","next-action:mayor"]},
  {"id":"wa-like-4e2m8","status":"open","description":"a ready bead with a full description over the floor length","labels":["blocked-on:wa-qfp58","ctx:ready","story:approved","waiting-on:wa-qfp58"]},
  {"id":"wa-like-athos-decide","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","next-action:athos-decide","story:approved"]}
]'
F7BEK_OUT="$(eval "$_FDG_F7BEK"; printf '%s' "$F7BEK_FIXTURE" | _filter_dispatch_gates | jq -rc '[.[].id] | sort' 2>/dev/null)"
F7BEK_EXPECT='["wa-like-91agg","wa-like-pltmi","wa-like-q4os9","wa-like-ys0cy"]'
if [ "$F7BEK_OUT" = "$F7BEK_EXPECT" ]; then
  ok "ga-f7bek AC2+AC3: crew-build next-action forms now dispatchable; blocked-on/waiting-on/bare-actor/decide forms still vetoed (got: $F7BEK_OUT)"
else
  bad "ga-f7bek AC2+AC3: expected $F7BEK_EXPECT, got '$F7BEK_OUT'"
fi

# (b) AC5: PILOT_DISPATCH_GATES_DEBUG=1 must log per-bead veto reasons to STDERR only —
# stdout must stay pure JSON. (An earlier draft of this fix called the shared `log()`
# helper, which writes to plain stdout by default, from inside this "pure" filter
# function and silently corrupted every caller's JSON parse; caught only by testing
# the debug path in isolation before shipping — worth guarding permanently.)
log() { echo "[pilot-dispatcher] $*"; }
eval "$_FDG_F7BEK"
F7BEK_DEBUG_STDOUT="$(export PILOT_DISPATCH_GATES_DEBUG=1; printf '%s' "$F7BEK_FIXTURE" | _filter_dispatch_gates 2>/dev/null)"
if printf '%s' "$F7BEK_DEBUG_STDOUT" | jq -e 'type == "array" and length == 4' >/dev/null 2>&1; then
  ok "ga-f7bek AC5: PILOT_DISPATCH_GATES_DEBUG=1 still yields clean, unpolluted JSON on stdout"
else
  bad "ga-f7bek AC5: debug mode stdout is not the expected clean JSON (log-line leakage?): '$F7BEK_DEBUG_STDOUT'"
fi
F7BEK_DEBUG_STDERR="$(export PILOT_DISPATCH_GATES_DEBUG=1; printf '%s' "$F7BEK_FIXTURE" | _filter_dispatch_gates 2>&1 >/dev/null)"
if printf '%s' "$F7BEK_DEBUG_STDERR" | grep "veto id=wa-like-4e2m8" >/dev/null && printf '%s' "$F7BEK_DEBUG_STDERR" | grep "veto id=wa-like-athos-decide" >/dev/null; then
  ok "ga-f7bek AC5: debug mode attributes per-bead veto reasons to stderr (wa-like-4e2m8, wa-like-athos-decide)"
else
  bad "ga-f7bek AC5: debug mode did not log the expected per-bead vetoes (stderr: '$F7BEK_DEBUG_STDERR')"
fi
unset -f log
unset PILOT_DISPATCH_GATES_DEBUG

echo "Scenario ga-yavyq: _filter_dispatch_gates recognizes bare blocked:* precondition label"
# Root cause: clause (c)'s regex only matched ^(blocked-on|depends-on): — a bare
# "blocked:<reason>" label (e.g. blocked:needs-pregao-deployed — used when there's no
# single blocking bead id to name, unlike blocked-on:<id>) fell through and the bead
# dispatched anyway. Mirrors the same AC1 fix applied to approved-state-reconciler.py's
# _EXTRA_ALARM_SUPPRESS_PREFIXES (same bug, same namespace gap, two daemons).
_FDG_YAVYQ="$(grep '^log()' "$DISPATCHER")
$(sed -n '/^_log_exclusions() {/,/^}$/p' "$DISPATCHER")
$(sed -n '/^_filter_label_vetoes() {/,/^}$/p' "$DISPATCHER")
$(awk '/^_filter_dispatch_gates\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"

YAVYQ_FIXTURE='[
  {"id":"wa-like-needspregao","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","story:approved","blocked:needs-pregao-deployed"]},
  {"id":"wa-like-blockedon","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","story:approved","blocked-on:some-other-bead"]},
  {"id":"wa-like-clean","status":"open","description":"a ready bead with a full description over the floor length","labels":["ctx:ready","story:approved"]}
]'
YAVYQ_OUT="$(eval "$_FDG_YAVYQ"; printf '%s' "$YAVYQ_FIXTURE" | _filter_dispatch_gates | jq -rc '[.[].id] | sort' 2>/dev/null)"
YAVYQ_EXPECT='["wa-like-clean"]'
if [ "$YAVYQ_OUT" = "$YAVYQ_EXPECT" ]; then
  ok "ga-yavyq AC1: bare blocked:* precondition label now vetoes dispatch same as blocked-on:; clean bead still dispatches (got: $YAVYQ_OUT)"
else
  bad "ga-yavyq AC1: expected $YAVYQ_EXPECT, got '$YAVYQ_OUT'"
fi

echo "Scenario ga-uvfs6: _filter_candidates recognizes pilot:refused-reason:* same as pool:refused:*"
# Bug ga-uvfs6: inflight-reclaim-guard.py's _promote_refusal_labels() CONSUMES the
# ephemeral pool:refused[:reason] label (the one _filter_candidates already excluded,
# ga-y8qh) and promotes it to a PERMANENT pilot:refused-reason:<slug> audit label —
# a bead that survived past its first reclaim cycle carries ONLY the permanent label,
# so without this clause it re-enters the candidate pool exactly like a never-refused
# bead (wa-ys0cy: pilot:refused-reason:oracle-named-executor, no pool:refused,
# reappeared and burned another dispatch). _filter_candidates needs its own two
# globals (_FILTER_PREAPPROVAL_LABELS, _FILTER_RECLAIM_CAP) extracted alongside it.
_FC_UVFS6="$(grep '^log()' "$DISPATCHER")
$(grep '^_FILTER_PREAPPROVAL_LABELS=' "$DISPATCHER")
source \"$SELF_DIR/framework-marker-labels.sh\"
$(grep '^_FILTER_FRAMEWORK_MARKER_LABELS=' "$DISPATCHER")
$(grep '^_FILTER_RECLAIM_CAP=' "$DISPATCHER")
$(grep '^_PILOT_ENGINE_REBUILD_RE=' "$DISPATCHER")
$(sed -n '/^_log_exclusions() {/,/^}$/p' "$DISPATCHER")
$(awk '/^_filter_candidates\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"

UVFS6_FIXTURE='[
  {"id":"wa-like-poolrefused","status":"open","description":"a ready bead with a full description over the floor length","labels":["pool:refused:some-reason"]},
  {"id":"wa-like-refusedreason","status":"open","description":"a ready bead with a full description over the floor length","labels":["pilot:refused-reason:oracle-named-executor"]},
  {"id":"wa-like-clean","status":"open","description":"a ready bead with a full description over the floor length","labels":[]}
]'
UVFS6_OUT="$(eval "$_FC_UVFS6"; SELF_BEAD_ID=""; printf '%s' "$UVFS6_FIXTURE" | _filter_candidates 2>/dev/null | jq -rc '[.[].id] | sort' 2>/dev/null)"
UVFS6_EXPECT='["wa-like-clean"]'
if [ "$UVFS6_OUT" = "$UVFS6_EXPECT" ]; then
  ok "ga-uvfs6 AC1: pilot:refused-reason:* excluded same as pool:refused:*; clean bead still dispatches (got: $UVFS6_OUT)"
else
  bad "ga-uvfs6 AC1: expected $UVFS6_EXPECT, got '$UVFS6_OUT'"
fi

# ── Scenario ga-zzqza (Mayor ruling 2026-07-24, AC4 follow-up to ga-uvfs6): ────
# HQ-EXCLUSIVE path existence outranks owner-authoritative (ga-nlh79) inference.
# A bead citing a path that resolves to a REAL file under HQ and under NO product
# rig is unambiguous framework work — dog-routed regardless of who created it.
# created_by remains the tie-breaker ONLY when the cited path is absent everywhere
# or ambiguous (present in HQ AND a product rig). Motivating example from the
# ruling: scripts/root-class-count.sh, created_by=mila-wa, zero product keyword
# (ga-shqn/ga-9oyvj, manually held by the Mayor 2026-07-19 pending this fix).
echo "Scenario ga-zzqza-a: HQ-only path (created_by=*-wa) → dog, owner-authoritative does NOT fire"
HQPATH_WA='[{"id":"ga-hqpathwa","title":"tidy up scripts/root-class-count.sh output formatting","priority":2,"issue_type":"bug","description":"cosmetic fix to scripts/root-class-count.sh — no product keyword whatsoever","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"mila-wa","created_at":"2026-07-24T00:00:01Z","metadata":{}}]'
LOG_ZZQZA_A="$(PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$HQPATH_WA")"
B_ZZQZA_A="$(dispatched_builder "$LOG_ZZQZA_A")"
if echo "$B_ZZQZA_A" | grep -E '^gastown\.dog' >/dev/null; then
  ok "HQ-only path (*-wa owner) → dog, per Mayor ruling (owner-authoritative preempted)"
elif [ -z "$B_ZZQZA_A" ]; then
  bad "REGRESSION (ga-zzqza): HQ-only path bead DEFERRED/held instead of dispatched to dog — new guard did not fire"
else
  bad "ga-zzqza-a routed unexpectedly (got: '${B_ZZQZA_A:-none}')"
fi
echo "$LOG_ZZQZA_A" | grep "ga-zzqza: ga-hqpathwa cites path(s) present in HQ" >/dev/null && ok "ga-zzqza guard logged the HQ-only verdict" || bad "ga-zzqza guard did not log (expected fire)"
echo "$LOG_ZZQZA_A" | grep "ga-nlh79.*owner-authoritative" >/dev/null && bad "REGRESSION: owner-authoritative (ga-nlh79) STILL fired despite HQ-only path — should have been preempted" || ok "owner-authoritative correctly did NOT fire (preempted by HQ-only path)"

echo "Scenario ga-zzqza-b: HQ-only path (created_by=ps-worker) → dog too (guard is owner-agnostic, not WA-only)"
HQPATH_PS='[{"id":"ga-hqpathps","title":"tidy up scripts/root-class-count.sh output formatting","priority":2,"issue_type":"bug","description":"cosmetic fix to scripts/root-class-count.sh — no product keyword whatsoever","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"ps-worker-1","created_at":"2026-07-24T00:00:02Z","metadata":{}}]'
LOG_ZZQZA_B="$(PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$HQPATH_PS")"
B_ZZQZA_B="$(dispatched_builder "$LOG_ZZQZA_B")"
if echo "$B_ZZQZA_B" | grep -E '^gastown\.dog' >/dev/null; then
  ok "HQ-only path (ps-worker owner) → dog too (guard is symmetric across WA/PS owners)"
elif [ "$B_ZZQZA_B" = batista-ps ]; then
  bad "REGRESSION (ga-zzqza): HQ-only path bead misrouted to batista-ps — owner-authoritative not preempted for PS owner"
else
  bad "ga-zzqza-b routed unexpectedly (got: '${B_ZZQZA_B:-none}')"
fi

echo "Scenario ga-zzqza-c (AMBIGUOUS control): path present in HQ AND owner's rig → owner-authoritative fallback still wins"
LOG_ZZQZA_C="$(PILOT_TEST_RIG_HAS_FILE="gascity whatsapp_automation" run_capacity 10 "[]" 1 "$HQPATH_WA")"
B_ZZQZA_C="$(dispatched_builder "$LOG_ZZQZA_C")"
if [ "$B_ZZQZA_C" = batista-ps ]; then
  bad "REGRESSION: ambiguous-path bead misrouted to batista-ps"
elif echo "$B_ZZQZA_C" | grep -E '^gastown\.dog' >/dev/null; then
  bad "REGRESSION (ga-zzqza AMBIGUOUS case): path present in BOTH HQ and WA still forced to dog — should defer to owner-authoritative tie-break per Mayor ruling"
else
  ok "ambiguous path (present in HQ AND WA) → owner-authoritative fallback wins (WA/held), NOT forced to dog"
fi
echo "$LOG_ZZQZA_C" | grep "ga-zzqza: ga-hqpathwa cites path" >/dev/null && bad "ga-zzqza guard wrongly fired on an AMBIGUOUS path (present in >1 rig)" || ok "ga-zzqza guard correctly stayed silent on the ambiguous case (tie-break defers to owner)"

echo "Scenario ga-zzqza-d (kill-switch control): PILOT_HQ_PATH_EXISTS_GUARD=0 → NO preemption (guard disabled)"
LOG_ZZQZA_D="$(PILOT_HQ_PATH_EXISTS_GUARD=0 PILOT_TEST_RIG_HAS_FILE=gascity run_capacity 10 "[]" 1 "$HQPATH_WA")"
echo "$LOG_ZZQZA_D" | grep "ga-zzqza: ga-hqpathwa cites path" >/dev/null && bad "guard fired despite PILOT_HQ_PATH_EXISTS_GUARD=0" || ok "guard silent when disabled (kill-switch honored) — falls back to owner-authoritative"

echo "Scenario ga-zzqza: drift-guard — HQ-path-existence guard is wired"
has "$DISPATCHER" 'ga-zzqza'                       "ga-zzqza HQ-path-existence guard is wired"
has "$DISPATCHER" 'PILOT_HQ_PATH_EXISTS_GUARD'     "PILOT_HQ_PATH_EXISTS_GUARD env-gate is wired"
has "$DISPATCHER" '_HQ_ONLY_PATH'                  "_HQ_ONLY_PATH signal variable is wired"

# ── Scenario ga-r4jnu/ga-zfe51 (2026-07-26): domain-route guard false-refuse on an
# infra bead whose ops prose incidentally trips a WA keyword, immediately AFTER a
# genuine domain bead in the same dispatch pass ──────────────────────────────────
# LIVE INCIDENT (pilot-dispatcher.log, 2026-07-26 14:01): ga-lt2dz (genuine WA bead,
# owner-authoritative) was claimed, classified whatsapp_automation, refused+held.
# 18s later ga-t1ub9 (P1, disk-floor-guard transcript-reaper fix — no WA content
# whatsoever) was claimed NEXT and got the IDENTICAL "REFUSING... whatsapp_automation
# domain build... Owning crew none is unmapped" verdict — starving it for days.
#
# Originally filed as a suspected stale-variable LEAK of _DOMAIN_RIG across
# dispatch_one() calls. VERIFIED FALSE: dispatch_one() is called via a fresh
# function invocation per candidate (dispatch_lane's while loop), and _DOMAIN_RIG/
# _PATH_RIG/_DOM_CREW_OWNER/_DOM_DEFAULT are all `local` and reset at their point of
# declaration — bash cannot leak them across separate calls. The dispatcher log
# itself proves it: no second "ga-nlh79: ga-t1ub9 owner-authoritative..." line ever
# fired — ga-t1ub9's verdict came from the SILENT bead_content_rig() fallback,
# computed fresh from ITS OWN text, independent of ga-lt2dz.
#
# ACTUAL root cause (confirmed by extracting bead_content_rig/bead_domain and
# running them against ga-t1ub9's live JSON in total isolation): its description
# contains "...FUNCIONA (disparou 01:27, recuperou)" — "disparou" (ordinary
# Portuguese verb, "it triggered") CONTAINS the bare substring "disparo", the
# WA-domain keyword. bead_domain (the framework-dog-exempt safety net) does NOT
# classify this bead "infra" — its allowlist (dolt/gate dispatcher/reviewer/
# dispatcher/framework/headroom/refinery) doesn't cover "disk-floor-guard/reaper/
# scratch/transcript" prose — and the label-based exemption only recognised
# framework/pack:town-deltas/dog-pool, not this bead's own (already-present)
# area:infra label. Two fixes:
#   1. bead_content_rig: \bdisparos?\b (word boundary) — audited every dispar*
#      hit across this HQ's whole bead corpus (open+closed): 100% false cognates,
#      zero genuine "disparo de mensagem" WA signals.
#   2. framework-dog-exempt: an explicit area:infra LABEL is now its own
#      exemption reason (d), independent of bead_domain's keyword coverage — the
#      general safety net for the NEXT unforeseen false-cognate collision.
echo "Scenario ga-r4jnu-a: word-boundary fix — bead_content_rig no longer mis-infers on 'disparou'"
DISKLEAK_BEAD='{"id":"ga-r4diskleak","title":"[bug] disk leak: transcripts de sessao MORTA acumulam (~/.claude/projects) sem reaper — scratch-reaper so pega scratch","priority":1,"issue_type":"bug","description":"disco caindo. O reaper (disk-floor-guard _reap_dead_scratch) limpa scratch morto e FUNCIONA (disparou 01:27, recuperou). MAS nao toca em TRANSCRIPTS — transcript de sessao morta (crews/dogs/reviewers de incarnacoes antigas) acumula, vazando o disco.","status":"open","labels":["area:infra","lane:small","story:approved"],"assignee":null,"created_at":"2026-07-20T05:14:59Z","metadata":{}}'
[ -z "$(_bcr "$DISKLEAK_BEAD")" ] && ok "ga-r4jnu: bead_content_rig no longer mis-infers whatsapp_automation from 'disparou' (was: false match on bare 'disparo')" || bad "REGRESSION (ga-r4jnu): bead_content_rig still returns '$(_bcr "$DISKLEAK_BEAD")' for 'disparou' text"

echo "Scenario ga-r4jnu-b: end-to-end — the EXACT live adjacency (domain bead, then ga-t1ub9-shaped generic bead) in ONE pass"
DOMTEST_BEAD='{"id":"ga-r4domtest","title":"code-mode MCP servers configuration for context injection","priority":1,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_by":"mila-wa","created_at":"2026-07-26T00:00:01Z","metadata":{}}'
R4JNU_SEQ="[${DOMTEST_BEAD},${DISKLEAK_BEAD}]"
LOG_R4JNU="$(run_capacity 10 "[]" 1 "$R4JNU_SEQ")"
echo "$LOG_R4JNU" | grep "ga-nlh79: ga-r4domtest owner-authoritative rig.*whatsapp_automation" >/dev/null \
  && ok "sequence setup faithful: the genuine WA domain bead (first claim) still classifies whatsapp_automation via owner-authoritative inference, exactly like ga-lt2dz" \
  || bad "sequence setup broken: the domain bead no longer classifies whatsapp_automation — test no longer reproduces the real adjacency"
# ga-7ti1t (Mayor re-scope, landed AFTER this scenario was written): created_by=mila-wa
# is now a live crew-alias-roster match, so this exact domain bead no longer falls all
# the way to REFUSING+hold — it is inferred+dispatched to mila-wa directly (a STRICTLY
# BETTER outcome: this adjacency case is itself now fixed by ga-7ti1t). The refuse+hold
# branch this scenario originally exercised is still live and still covered elsewhere
# (Scenario 18ae, WA_PIPEDRIVE — no crew-shaped owner to infer from).
if echo "$LOG_R4JNU" | grep "ga-7ti1t: ga-r4domtest has no rig-default crew for whatsapp_automation — inferred owner mila-wa" >/dev/null; then
  ok "ga-7ti1t: the domain bead (mila-wa owner) is now inferred+dispatched instead of refused+held (this adjacency case is itself fixed)"
elif echo "$LOG_R4JNU" | grep "REFUSING to dispatch whatsapp_automation domain build ga-r4domtest" >/dev/null; then
  bad "REGRESSION (ga-7ti1t): mila-wa-owned domain bead fell back to REFUSING+hold — owner inference did not fire"
else
  bad "domain bead (first claim) routed unexpectedly — neither inferred+dispatched nor refused"
fi
if echo "$LOG_R4JNU" | grep "REFUSING to dispatch whatsapp_automation domain build ga-r4diskleak" >/dev/null; then
  bad "REGRESSION (ga-r4jnu): the generic disk-leak bead (second claim, right after a domain bead) was STILL falsely refused+held"
else
  ok "ga-r4jnu FIXED: the generic disk-leak bead is NOT refused, despite following a genuine domain bead in the same pass"
fi
# ga-7ti1t: the domain bead now ALSO dispatches (to mila-wa) instead of holding, so the
# log carries TWO "→ story:in-flight" lines this sweep — extract ga-r4diskleak's OWN
# outcome by bead ID instead of the shared dispatched_builder() helper's blind head -1
# (which would now grab the FIRST dispatch, ga-r4domtest/mila-wa, not this bead's).
B_R4JNU="$(echo "$LOG_R4JNU" | grep -oE 'ga-r4diskleak → story:in-flight \(builder=[^ )]+' | sed -E 's/.*builder=//' | head -1)"
echo "$B_R4JNU" | grep -E '^gastown\.dog' >/dev/null && ok "disk-leak bead dispatched to the dog pool ($B_R4JNU) — the P1 that starved for days now flows" || bad "disk-leak bead routed unexpectedly (got: '${B_R4JNU:-none}')"

echo "Scenario ga-r4jnu-c: framework-dog-exempt reason (d) — area:infra label exempts even when bead_domain misses it AND the keyword isn't 'disparo'"
# Decoupled from fix 1: this bead trips bead_content_rig via 'painel' (a DIFFERENT,
# still-live keyword — internal ops dashboards get called 'painel' in Portuguese
# infra prose too), so this proves exemption reason (d) on its own merit, not
# riding on the word-boundary fix above.
PAINEL_INFRA_BEAD='{"id":"ga-r4painel","title":"expose disk-floor-guard reap counters on the internal ops painel","priority":2,"issue_type":"task","description":"surface bytes-freed and files-removed counters on the internal status painel so the mayor can see reap velocity over time.","status":"open","labels":["area:infra","lane:small","story:approved"],"assignee":null,"created_at":"2026-07-26T00:00:02Z","metadata":{}}'
[ "$(_bcr "$PAINEL_INFRA_BEAD")" = whatsapp_automation ] && ok "precondition: bead_content_rig still mis-infers whatsapp_automation from incidental 'painel' (untouched by the disparo fix)" || bad "precondition changed: bead_content_rig='$(_bcr "$PAINEL_INFRA_BEAD")'"
[ "$(_dom "$PAINEL_INFRA_BEAD")" != infra ] && ok "precondition: bead_domain does NOT classify this infra bead as infra (its allowlist misses disk-floor-guard/reap vocabulary)" || bad "precondition changed: bead_domain='$(_dom "$PAINEL_INFRA_BEAD")' — exemption (a) would already cover this"
LOG_R4PAINEL="$(run_capacity 10 "[]" 1 "[$PAINEL_INFRA_BEAD]")"
B_R4PAINEL="$(dispatched_builder "$LOG_R4PAINEL")"
echo "$B_R4PAINEL" | grep -E '^gastown\.dog' >/dev/null && ok "area:infra-labeled bead dispatched to the dog pool (exemption (d) fired)" || bad "REGRESSION: area:infra bead not dispatched (got: '${B_R4PAINEL:-none}')"
echo "$LOG_R4PAINEL" | grep "framework-dog-exempt: ga-r4painel is gascity-framework work (area-infra-label)" >/dev/null && ok "exemption reason 'area-infra-label' logged" || bad "area-infra-label exemption not logged"

echo "Scenario ga-r4jnu-d (control): SAME painel bead WITHOUT area:infra → still refused+held (proves the label, not something else, is what saves it)"
PAINEL_NOLABEL='{"id":"ga-r4painelctl","title":"expose disk-floor-guard reap counters on the internal ops painel","priority":2,"issue_type":"task","description":"surface bytes-freed and files-removed counters on the internal status painel so the mayor can see reap velocity over time.","status":"open","labels":["lane:small","story:approved"],"assignee":null,"created_at":"2026-07-26T00:00:03Z","metadata":{}}'
LOG_R4CTL="$(run_capacity 10 "[]" 1 "[$PAINEL_NOLABEL]")"
echo "$LOG_R4CTL" | grep "REFUSING to dispatch whatsapp_automation domain build ga-r4painelctl" >/dev/null \
  && ok "control: without area:infra the same bead IS refused+held (proves exemption (d) — not some other accident — is what flips scenario ga-r4jnu-c)" \
  || bad "control failed: bead without area:infra was NOT refused (got builder='$(dispatched_builder "$LOG_R4CTL")') — cannot attribute ga-r4jnu-c's pass to the label"

echo "Scenario ga-r4jnu: drift-guard — both fixes are wired into the live dispatcher"
has "$DISPATCHER" 'ga-r4jnu'              "ga-r4jnu fix comment is wired"
has "$DISPATCHER" 'disparos?'             "disparo keyword now requires a word boundary"
has "$DISPATCHER" 'area-infra-label'      "area-infra-label exemption reason is wired"

# ── Scenario ga-2n7xw (refusal-successor invariant): the shared hold/escalate
# counter reaches the cap and ESCALATES (never holds forever) at the two
# call sites this file already has rich end-to-end fixtures for. Unit
# coverage of the shared _pilot_hold_or_escalate mechanism itself (all 3
# sites, including ga-4zqwm which has no end-to-end harness here, plus
# mutation-content and drift-guard checks) lives in the sibling file
# pilot-hold-escalate.selftest.sh — kept separate so this already-huge file
# (~140s) doesn't grow a second, slower way to test the same function.
#
# ga-ipk1oz: these scenarios reuse the Scenario-18e busy-crew fixture ~4000 lines (hours, on a saturated box) after it was
# built. They run here on a clock moved 3h forward — the incident's elapsed time, made deterministic — so the result no
# longer depends on how long the run took. Control first: a fixture stamped BEFORE the jump must be dropped as stale, or
# the simulated clock is not reaching the dispatcher and the two scenarios below would pass for the wrong reason.
echo "Scenario ga-ipk1oz-a: control — an in-flight fixture stamped before a 3h clock jump is dropped as stale (the simulated clock reaches the dispatcher)"
INFLIGHT_IPK1OZ_OLD="$(_inflight18e_json)"
_st_clock_add 10800
LOG_IPK1OZ_A="$(run_capacity 10 "$INFLIGHT_IPK1OZ_OLD" 1 "$PS_DOMAIN_SMALL" "$SESSIONS18E" "$SLINGMAP18E")"
if echo "$LOG_IPK1OZ_A" | grep -E 'In-flight: live=0 \(raw=1 stale=1 age=1' >/dev/null \
   && echo "$LOG_IPK1OZ_A" | grep -F 'Stale ids: if-ps' >/dev/null; then
  ok "ga-ipk1oz: a fixture 3h old on the simulated clock is counted as stale (raw=1 stale=1 age=1), so a held-over fixture WOULD break ga-2n7xw"
else
  bad "ga-ipk1oz: the clock jump did not age the fixture — the simulated clock is not reaching the dispatcher (log: $LOG_IPK1OZ_A)"
fi
INFLIGHT18E="$(_inflight18e_json)"   # re-stamped on the jumped clock = fresh where it is used
echo "Scenario ga-2n7xw-a: ga-lfvs6 domain-build hold #1 (busy crew, fresh bead) → held, NOT escalated"
LOG_2N7XW_A="$(run_capacity 10 "$INFLIGHT18E" 1 "$PS_DOMAIN_SMALL" "$SESSIONS18E" "$SLINGMAP18E")"
if echo "$LOG_2N7XW_A" | grep -F "WOULD stamp pilot:held-count:ga-lfvs6:1 on ga-wgtest (hold 1/3)" >/dev/null; then
  ok "ga-lfvs6 1st hold stamps the counter at 1/3"
else
  bad "ga-lfvs6 1st hold did not stamp the counter as expected"
fi
if echo "$LOG_2N7XW_A" | grep -F "WOULD ESCALATE" >/dev/null; then
  bad "REGRESSION: ga-lfvs6 escalated on the very first hold (cap=3)"
else
  ok "ga-lfvs6 1st hold correctly did NOT escalate"
fi

echo "Scenario ga-2n7xw-b: ga-lfvs6 domain-build hold #3 (prior count=2 already on the bead) → ESCALATES, not another hold"
PS_DOMAIN_SMALL_HELD2='[{"id":"ga-wgtest","title":"Mapeamento automatico de falecimento de proprietarios idosos (scraper RFB semanal)","priority":3,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["lane:small","story:approved","pilot:held-count:ga-lfvs6:2"],"assignee":null,"created_at":"2026-06-12T00:00:01Z","metadata":{"story.o_que_e":"scraper semanal que verifica na Receita Federal o CPF dos proprietarios dos imoveis de interesse"}}]'
INFLIGHT18E="$(_inflight18e_json)"
LOG_2N7XW_B="$(run_capacity 10 "$INFLIGHT18E" 1 "$PS_DOMAIN_SMALL_HELD2" "$SESSIONS18E" "$SLINGMAP18E")"
if echo "$LOG_2N7XW_B" | grep -F "WOULD ESCALATE ga-wgtest (ga-lfvs6, hold 3/3) to Mayor" >/dev/null; then
  ok "ga-lfvs6 3rd consecutive hold ESCALATES (by the ga-lfvs6-slug counter, not a generic side effect)"
else
  bad "ga-lfvs6 3rd hold did not escalate as expected (log: $LOG_2N7XW_B)"
fi
if echo "$LOG_2N7XW_B" | grep -F "WOULD stamp pilot:held-count:ga-lfvs6:3" >/dev/null; then
  bad "REGRESSION: ga-lfvs6 3rd hold stamped ANOTHER hold instead of escalating"
else
  ok "ga-lfvs6 3rd hold did not fall back to a plain hold"
fi
_st_clock_add -10800   # ga-ipk1oz: give the 3h back; later scenarios run on the real clock again
_st_clock_disable

echo "Scenario ga-2n7xw-c: ga-jazy9 lane:big hold #1 (generic, no domain match, no live owner) → held, leaves a trace (was: NONE at all pre-fix)"
GENERIC_BIG_NOOWNER='[{"id":"ga-jazytest","title":"generic subsystem refactor","priority":2,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["lane:big"],"assignee":null,"created_at":"2026-07-01T00:00:01Z","metadata":{}}]'
LOG_2N7XW_C="$(run_capacity 10 "[]" 1 "$GENERIC_BIG_NOOWNER")"
if echo "$LOG_2N7XW_C" | grep -F "ga-jazy9: REFUSING to dispatch lane:big ga-jazytest" >/dev/null; then
  ok "precondition: generic lane:big bead with no live owner hits the ga-jazy9 refusal (unchanged by this fix)"
else
  bad "precondition failed: ga-jazy9 refusal did not fire for the generic lane:big fixture (got builder: $(dispatched_builder "$LOG_2N7XW_C"))"
fi
if echo "$LOG_2N7XW_C" | grep -F "WOULD stamp pilot:held-count:ga-jazy9:1 on ga-jazytest (hold 1/3)" >/dev/null; then
  ok "AC3: ga-jazy9 (the worst-of-3 site) now leaves a trace on the FIRST hold — previously left none at all"
else
  bad "AC3 regression: ga-jazy9 did not stamp a counter on its first hold"
fi

echo "Scenario ga-2n7xw-d: ga-jazy9 lane:big hold #3 (prior count=2) → ESCALATES"
GENERIC_BIG_HELD2='[{"id":"ga-jazytest","title":"generic subsystem refactor","priority":2,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":["lane:big","pilot:held-count:ga-jazy9:2"],"assignee":null,"created_at":"2026-07-01T00:00:01Z","metadata":{}}]'
LOG_2N7XW_D="$(run_capacity 10 "[]" 1 "$GENERIC_BIG_HELD2")"
if echo "$LOG_2N7XW_D" | grep -F "WOULD ESCALATE ga-jazytest (ga-jazy9, hold 3/3) to Mayor" >/dev/null; then
  ok "ga-jazy9 3rd consecutive hold ESCALATES via the ga-jazy9-slug counter"
else
  bad "ga-jazy9 3rd hold did not escalate as expected (log: $LOG_2N7XW_D)"
fi

# ── Scenario ga-r7h3lf: ga-jazy9 escalation message must be HONEST about
# whether a persistent crew exists for the rig, not prescribe "assign a live
# persistent crew" when none can ever exist (ga-r150x9 looped 4 holds on that
# impossible advice before anyone noticed the rig — gascity — has no
# persistent-crew build path at all, only the ephemeral dog pool). Reuses
# GENERIC_BIG_HELD2 (id prefix "ga" → STORY_RIG infers to "gascity", which has
# no capability) from scenario ga-2n7xw-d above — same fixture, new assertion
# on the escalation TEXT rather than just the fact that it escalated.
echo "Scenario ga-r7h3lf-a: ga-jazy9 escalation for a no-crew-capability rig (gascity) states the real fact and does NOT prescribe impossible advice"
if echo "$LOG_2N7XW_D" | grep -F "to Mayor: lane:big story in rig gascity, which has NO persistent-crew build path at all" >/dev/null; then
  ok "AC: escalation reason states plainly that gascity has no persistent-crew build path"
else
  bad "AC regression: escalation reason did not state the no-crew-capability fact for gascity (log: $LOG_2N7XW_D) — this is the RED state pre-fix (rig_has_persistent_crew_capability not yet implemented/wired)"
fi
if echo "$LOG_2N7XW_D" | grep -F "to Mayor: lane:big story with no live persistent-crew owner — dogs" >/dev/null; then
  bad "REGRESSION: escalation reason reverted to the old generic (impossible-advice-adjacent) text for a no-capability rig"
else
  ok "old generic reason text no longer appears for a no-capability rig"
fi

echo "Scenario ga-r7h3lf-b: rig_has_persistent_crew_capability wired into the live dispatcher (drift-guard)"
if grep -qF 'if ! rig_has_persistent_crew_capability "$STORY_RIG"; then' "$DISPATCHER"; then
  ok "drift-guard: the ga-jazy9 site still calls rig_has_persistent_crew_capability on STORY_RIG"
else
  bad "drift-guard: the ga-jazy9 site no longer calls rig_has_persistent_crew_capability — message-honesty fix silently dropped"
fi

# ── Scenario ga-mhbyc (2026-07-29): framework-dog-exempt reason (e) — digest label ─
# ROOT (found investigating ga-7ti1t AC5, same live bead ga-j54v3): a digest bead's
# OWN auto-generated "By Rig" table names EVERY rig (including property_scrapers/
# whatsapp_automation) to report its filed/closed counts — an incidental mention,
# not the bead's subject. This defeats bead_content_rig (bare "whatsapp" wins via
# the WA-INTEGRATION PRECEDENCE check, before property_scrapers is ever checked)
# AND independently defeats bead_domain's own "infra" allowlist: "scraper" ⊂
# "property_scrapers" is ALSO a data-domain keyword, checked BEFORE infra, so a
# digest naming property_scrapers classifies "data", never "infra" — reason (a)
# never fires. No cited file path (b), no framework/area:infra label (c/d) either
# (ga-j54v3's real labels were only ["daily","digest"]). Result: REFUSED to the
# dog pool + stamped pilot:held EVERY sweep — the ga-tgo7q/ga-evjs2 stall
# recurring in a 5th shape, on the digest itself (often the only queued bead).
# Unlike area:infra, "digest" is not a discretionary human label — mol-digest-
# generate's generate-and-send step stamps it on every digest bead by
# construction (`gc bd create --label=digest,{{period}}`), daily and weekly.
echo "Scenario ga-mhbyc-a: precondition — digest's own 'By Rig' table trips bead_content_rig (whatsapp) and bead_domain (data, not infra)"
DIGEST_BEAD='{"id":"ga-digesttest","title":"Digest: 2026-07-27","priority":2,"issue_type":"task","description":"# Gas Town Daily Digest: 2026-07-27\n\n## By Rig\n| Rig | Filed | Closed | Merges | Notes |\n|-----|-------|--------|--------|-------|\n| gascity (HQ) | 163 | 5172 | 2 | HQ + core |\n| property_scrapers | 0 | 0 | 0 | independent repo, quiet day |\n| whatsapp_automation | 4 | 22 | 0 | independent repo |\n","status":"open","labels":["daily","digest"],"assignee":null,"created_at":"2026-07-28T14:59:04Z","metadata":{}}'
[ "$(_bcr "$DIGEST_BEAD")" = whatsapp_automation ] && ok "precondition: bead_content_rig mis-infers whatsapp_automation from the digest's own By-Rig table (incidental 'whatsapp' mention)" || bad "precondition changed: bead_content_rig='$(_bcr "$DIGEST_BEAD")'"
[ "$(_dom "$DIGEST_BEAD")" != infra ] && ok "precondition: bead_domain does NOT classify the digest as infra (scraper⊂property_scrapers hits the EARLIER-checked data branch)" || bad "precondition changed: bead_domain='$(_dom "$DIGEST_BEAD")' — exemption (a) would already cover this"

echo "Scenario ga-mhbyc-b: framework-dog-exempt reason (e) — digest label exempts, dispatches to dog pool"
LOG_DIGEST="$(run_capacity 10 "[]" 1 "[$DIGEST_BEAD]")"
B_DIGEST="$(dispatched_builder "$LOG_DIGEST")"
echo "$B_DIGEST" | grep -E '^gastown\.dog' >/dev/null && ok "digest-labeled bead dispatched to the dog pool (exemption (e) fired)" || bad "REGRESSION (ga-mhbyc): digest bead not dispatched (got: '${B_DIGEST:-none}')"
echo "$LOG_DIGEST" | grep "framework-dog-exempt: ga-digesttest is gascity-framework work (digest-label)" >/dev/null && ok "exemption reason 'digest-label' logged" || bad "digest-label exemption not logged"

echo "Scenario ga-mhbyc-c (control): SAME digest body WITHOUT the digest label → still refused+held (proves the label, not something else, is what saves it)"
DIGEST_NOLABEL='{"id":"ga-digestctl","title":"Digest: 2026-07-27","priority":2,"issue_type":"task","description":"# Gas Town Daily Digest: 2026-07-27\n\n## By Rig\n| Rig | Filed | Closed | Merges | Notes |\n|-----|-------|--------|--------|-------|\n| gascity (HQ) | 163 | 5172 | 2 | HQ + core |\n| property_scrapers | 0 | 0 | 0 | independent repo, quiet day |\n| whatsapp_automation | 4 | 22 | 0 | independent repo |\n","status":"open","labels":["daily"],"assignee":null,"created_at":"2026-07-28T14:59:05Z","metadata":{}}'
LOG_DIGESTCTL="$(run_capacity 10 "[]" 1 "[$DIGEST_NOLABEL]")"
echo "$LOG_DIGESTCTL" | grep "REFUSING to dispatch whatsapp_automation domain build ga-digestctl" >/dev/null \
  && ok "control: without the digest label the same bead IS refused+held (proves exemption (e) — not some other accident — is what flips scenario ga-mhbyc-b)" \
  || bad "control failed: bead without digest label was NOT refused (got builder='$(dispatched_builder "$LOG_DIGESTCTL")') — cannot attribute ga-mhbyc-b's pass to the label"

echo "Scenario ga-mhbyc-d: drift-guard — digest-label exemption is wired into the live dispatcher"
has "$DISPATCHER" 'digest-label'          "digest-label exemption reason is wired"

# ── Scenario ga-y1m40 (2026-07-31): Step 2c fallback gated on POOL-EMPTY, not
# on DISPATCH-SUCCESS. An HQ pool with exactly 1 permanently-undispatchable
# candidate (e.g. every candidate vetoed by the ownership guard) left
# ALL_CANDIDATES_TIER non-empty, so the old Step 2c NEVER ran, and the entire
# rig backlog (wa-*, ps-*) was invisible for the whole sweep even with free
# slots — measured live: ~4h stall, 2026-07-31 03:50-07:50 (human-noticed, no
# alarm fired). Fix: scan rigs again, post-lane, whenever DISPATCHED==0 and
# Step 2c itself did not already run this sweep (STEP2C_RAN unset).
#
# SUPERSEDED MECHANISM (ga-9t9acg.2): that post-lane Step 4b and STEP2C_RAN are gone. The rig DBs now JOIN the HQ
# pool in Step 2c, once, before the lanes, and ONE ordered pool is walked — so the HQ-vetoed-but-rig-has-work case
# (the 4h stall) is covered by the same loop, and a rig P0 feature beats an HQ P2. The scenarios below keep the
# ga-y1m40 outcomes (a rig bead IS dispatched when every HQ candidate is vetoed and slots are free; the empty-pool log
# line is unchanged) and assert the new mechanism; U1-U3 pin the union order, U4-U10 the ways the join can be skipped or fail.

# run_y1m40: real end-to-end DRY_RUN sweep for the ga-y1m40 fix.
#   $1 = FAKE_BUGS_JSON               (HQ Tier1 bug/debt fixture; "[]" = HQ empty)
#   $2 = PILOT_TEST_CREW_BRANCH_BEADS (space-list — forces ownership-guard veto)
#   $3 = PILOT_RIG_FALLBACK_OVERRIDE  (rig Tier1/Tier2 fixture JSON — hermetic
#        seam added by this fix; bypasses the real gc/bd rig-scan loop, mirrors
#        PILOT_WA_RIG_TIER2_OVERRIDE)
#   $4 = the sweep's fault, if any (anything else → none; the count is readable and every tool answers):
#        "broken-timeout"  → a `timeout` that always fails FIRST on PATH, so the live session count is unreadable
#                            (ga-9t9acg.2-U4);
#        "jq-fail-union"   → a `jq` first on PATH that fails the ONE Step 2c union whose input carries the rig fixture
#                            (ga-9t9acg.2-U5/U6); every other jq call passes through to the real jq;
#        "rig-list-fails"  → `gc rig list` fails AND PILOT_RIG_FALLBACK_OVERRIDE is not set, so the REAL rig scan runs
#                            and cannot look (ga-9t9acg.2-U7); $3 is ignored.
#        "rig-ok" | "rig-ghost" | "rig-bd-bug" | "rig-bd-debt" | "rig-bd-feat"
#                          → the REAL rig scan again (override unset, $3 ignored) over ONE fake non-HQ rig:
#                            rig-ok      its directory exists and every `bd list` answers (the control);
#                            rig-ghost   its directory does NOT exist;
#                            rig-bd-*    its directory exists but the `bd list` of ONE tier fails (bug / tech-debt /
#                                        story:approved) — each of the scan's three handlers has its own mode
#                            (ga-9t9acg.2-U9/U10, gate round 2).
#        "rig-children-fail" → the REAL rig scan over that same rig, every `bd list` answers EXCEPT the children read of that rig
#                            (`bd -C <rig> list --json --limit 0`): its candidates are held back unread (ga-vdac4cj, gate round 1).
#   $5 = FAKE_STORE_JSON, $6 = FAKE_STORE_FAIL ("1" = the children read fails for EVERY store): what run_emit's $5/$6 do (ga-vdac4cj).
#
# ga-9t9acg.2: the rig JOIN is gated on the live session count being readable (ga-5je3zv), and the count probe runs
# `timeout N gc session list --json`. These fixtures run on PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin", and a host
# whose `timeout` lives elsewhere (macOS + Homebrew: /opt/homebrew/bin) cannot run the probe — the count would be
# "unreadable", the join (correctly) skipped, and the union scenarios would be testing the halt gate, not the union
# (found by the full run on such a host: 10 reds, none of them an order bug). So the readable case gets a pass-through
# `timeout` LAST on PATH (a real one earlier on PATH wins), and the unreadable case gets a failing one FIRST — the
# count's state no longer depends on the host.
Y1M40_TO_OK="$WORK/y1m40-timeout-ok"; Y1M40_TO_BAD="$WORK/y1m40-timeout-broken"
mkdir -p "$Y1M40_TO_OK" "$Y1M40_TO_BAD"
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$Y1M40_TO_OK/timeout"
printf '#!/usr/bin/env bash\nexit 124\n' > "$Y1M40_TO_BAD/timeout"
chmod +x "$Y1M40_TO_OK/timeout" "$Y1M40_TO_BAD/timeout"
# The jq shim reads stdin ONLY for the union call (a bare `cat` on every jq call would block the ones that have none),
# and fails it only when that input carries the rig fixture's id: the HQ-only unions earlier in the sweep, and the
# rig scan's own merges, keep working — the fault is exactly "the HQ+rig union in Step 2c cannot be built".
Y1M40_JQ_BAD="$WORK/y1m40-jq-fail-union"; Y1M40_GC_BAD="$WORK/y1m40-gc-rig-list-fails"
mkdir -p "$Y1M40_JQ_BAD" "$Y1M40_GC_BAD"
cat > "$Y1M40_JQ_BAD/jq" <<SHIM
#!/usr/bin/env bash
if [ "\$*" = "-s add // [] | unique_by(.id)" ]; then
  _in=\$(cat)
  case "\$_in" in *wa-9t9acg2-p0feat*) exit 5 ;; esac
  printf '%s' "\$_in" | "$(command -v jq)" "\$@"
  exit \$?
fi
exec "$(command -v jq)" "\$@"
SHIM
cat > "$Y1M40_GC_BAD/gc" <<SHIM
#!/usr/bin/env bash
case "\$*" in *"rig list"*) exit 1 ;; esac
exec "$SHIMBIN/gc" "\$@"
SHIM
chmod +x "$Y1M40_JQ_BAD/jq" "$Y1M40_GC_BAD/gc"
# The "rig-*" modes: a PATH-prefix dir per mode holding a `gc` that reports ONE non-HQ rig (and otherwise is the base
# shim) and, for rig-bd-*, a `bd` that fails only the `list` of the tier named by its token in that rig's directory.
Y1M40_RIG_REAL="$WORK/y1m40-rig-real-dir"; Y1M40_RIG_GHOST_DIR="$WORK/y1m40-rig-dir-never-created"
mkdir -p "$Y1M40_RIG_REAL"
# ga-wrjvat: every rig bead of this block is a wa-* one, dispatched to the wa-worker pool, and the store guards
# (ga-653ilw / ga-vp2zr0) only let a pool take a bead living in the one rig clone it reads. With an empty rig list the
# bead's store falls back to HQ (STORY_BEAD_CITY = GC_CITY) and the guard has no rig to compare it with — "cannot tell",
# which dispatches nothing. So the base `gc` shim registers whatsapp_automation at a real directory (hq:false) and the
# bead is stored THERE, like a real rig bead. The guards are untouched: the refusals stay proven by POOL-STORE-A/B/C.
Y1M40_WA_RIG_DIR="$WORK/y1m40-wa-rig"
mkdir -p "$Y1M40_WA_RIG_DIR"
Y1M40_RIGS='{"rigs":[{"name":"whatsapp_automation","path":"'"$Y1M40_WA_RIG_DIR"'","hq":false}]}'
_y1m40_mk_rig_shims() {  # $1 = mode  $2 = path the fake `gc rig list` reports  $3 = token of the `bd list` that fails ("" = none)
  local _d="$WORK/y1m40-$1"
  mkdir -p "$_d"
  cat > "$_d/gc" <<SHIM
#!/usr/bin/env bash
case "\$*" in *"rig list"*) printf '{"rigs":[{"name":"y1m40rig","path":"$2","hq":false}]}'; exit 0 ;; esac
exec "$SHIMBIN/gc" "\$@"
SHIM
  chmod +x "$_d/gc"
  [ -n "$3" ] || return 0
  cat > "$_d/bd" <<SHIM
#!/usr/bin/env bash
case "\$*" in *"-C $2 list"*"$3"*) exit 1 ;; esac
exec "$SHIMBIN/bd" "\$@"
SHIM
  chmod +x "$_d/bd"
}
_y1m40_mk_rig_shims rig-ok      "$Y1M40_RIG_REAL"      ""
_y1m40_mk_rig_shims rig-ghost   "$Y1M40_RIG_GHOST_DIR" ""
_y1m40_mk_rig_shims rig-bd-bug  "$Y1M40_RIG_REAL"      "-t bug"
_y1m40_mk_rig_shims rig-bd-debt "$Y1M40_RIG_REAL"      "-l tech-debt"
_y1m40_mk_rig_shims rig-bd-feat "$Y1M40_RIG_REAL"      "-l story:approved"
_y1m40_mk_rig_shims rig-children-fail "$Y1M40_RIG_REAL" "--limit 0"
run_y1m40() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  local _y_pre=""
  case "${4:-}" in
    broken-timeout) _y_pre="$Y1M40_TO_BAD:" ;;
    jq-fail-union)  _y_pre="$Y1M40_JQ_BAD:" ;;
    rig-list-fails) _y_pre="$Y1M40_GC_BAD:" ;;
    rig-ok|rig-ghost|rig-bd-bug|rig-bd-debt|rig-bd-feat|rig-children-fail) _y_pre="$WORK/y1m40-$4:" ;;
  esac
  # The rig override is passed as a one-element array so the real-scan modes can leave the variable UNSET (the dispatcher
  # tests ${VAR+x}: "" would still mean "override present"). ${arr[@]+...} keeps an empty array safe on bash 3.2 + -u.
  local _y_rig=(PILOT_RIG_FALLBACK_OVERRIDE="${3:-[]}")
  case "${4:-}" in
    rig-list-fails|rig-ok|rig-ghost|rig-bd-bug|rig-bd-debt|rig-bd-feat|rig-children-fail) _y_rig=() ;;
  esac
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$_y_pre$SHIMBIN:/usr/bin:/bin:/usr/local/bin:$Y1M40_TO_OK" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="${1:-[]}" \
    FAKE_BLOCKED_IDS="" \
    FAKE_STORE_JSON="${5:-}" \
    FAKE_STORE_FAIL="${6:-0}" \
    FAKE_RIG_LIST_JSON="$Y1M40_RIGS" \
    PILOT_TEST_CREW_BRANCH_BEADS="${2:-}" \
    ${_y_rig[@]+"${_y_rig[@]}"} \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

# run_y1m40_stall: same shape as run_y1m40 but DRY_RUN=0 — Step 5's stall
# counter only persists state when DRY_RUN!=1 (mirrors every other mutation
# in this file). Reuses the SAME FIXCITY/state-file across calls on purpose:
# the streak must survive across separate process invocations, exactly like
# launchd actually runs this script (a fresh process every 300s, no in-memory
# state carries over).
run_y1m40_stall() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN=0 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    DISPATCH_TO_CAPACITY=1 \
    FAKE_BUGS_JSON="${1:-[]}" \
    FAKE_BLOCKED_IDS="" \
    PILOT_TEST_CREW_BRANCH_BEADS="${2:-}" \
    PILOT_RIG_FALLBACK_OVERRIDE="${3:-[]}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

Y1M40_HQ_VETOED='[{"id":"tt-y1m40-hq","title":"HQ bug fixture, permanently vetoed","priority":0,"issue_type":"bug","description":"fixture body — HQ candidate with an existing crew branch (ownership-guard veto), 80+ chars to clear the spec floor","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]'
Y1M40_HQ_FREE='[{"id":"tt-y1m40-hqfree","title":"HQ bug fixture, genuinely dispatchable","priority":0,"issue_type":"bug","description":"fixture body — HQ candidate with no competing ownership signal, 80+ chars to clear the spec floor","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]'
Y1M40_RIG_BUG='[{"id":"wa-y1m40rig","title":"rig bug fixture, buildable","priority":1,"issue_type":"bug","description":"fixture body — rig-native bug, no competing ownership signal, 80+ chars to clear the spec floor","status":"open","labels":[],"assignee":null,"created_at":"2026-06-02T00:00:00Z","metadata":{}}]'

# ga-9t9acg.2: the rig DBs JOIN the HQ pool in Step 2c (one union, ordered once); Step 4b is gone. AC1 (a vetoed
# HQ pool must not hide the rig backlog) now holds because the lane loop walks the WHOLE union; AC2 (HQ
# precedence) is retired — "HQ first" was the first-store-that-yields rule the work order forbids, and priority
# decides instead (scenarios ga-9t9acg.2-U* below). AC3 (the empty-HQ path) is unchanged.
#   _nth_title <log> <bead-id> — the line number of the bead's dispatch ("Task title:") in the sweep log, "" if none.
_nth_title() { printf '%s\n' "$1" | grep -n "Task title:.*$2" | head -1 | cut -d: -f1; }

echo "Scenario ga-y1m40-a (AC1): HQ candidate vetoed (dispatched=0) + rig has buildable work + free slots -> rig candidate IS dispatched"
LOG_Y1M40A="$(run_y1m40 "$Y1M40_HQ_VETOED" "tt-y1m40-hq" "$Y1M40_RIG_BUG")"
if echo "$LOG_Y1M40A" | grep "Task title:.*wa-y1m40rig" >/dev/null; then
  ok "ga-y1m40 AC1: rig candidate (wa-y1m40rig) IS picked/dispatched after the sole HQ candidate was vetoed"
else
  bad "ga-y1m40 AC1 REGRESSION: rig candidate NOT dispatched even though HQ's only candidate was vetoed and slots were free — the exact 4h-stall bug"
fi
if echo "$LOG_Y1M40A" | grep "ga-9t9acg.2: HQ pool has 1 candidate(s) — scanning rig DBs to JOIN" >/dev/null; then
  ok "ga-y1m40 AC1: the rig scan announced itself as a JOIN of the HQ pool (not a post-lane fallback)"
else
  bad "ga-y1m40 AC1: the rig scan did not announce the join in the log"
fi
if echo "$LOG_Y1M40A" | grep -E "dispatched=1 " >/dev/null; then
  ok "ga-y1m40 AC1: sweep summary reports dispatched=1 (rescued by the rig pool, not stuck at 0)"
else
  bad "ga-y1m40 AC1: sweep summary did not report a successful dispatch"
fi
if echo "$LOG_Y1M40A" | grep "ga-htjni: REFUSING dispatch of tt-y1m40-hq" >/dev/null; then
  ok "ga-y1m40 AC1: precondition confirmed — the HQ candidate was actually refused by the ownership guard (not some other reason)"
else
  bad "ga-y1m40 AC1: precondition failed — ownership guard did not refuse tt-y1m40-hq as expected"
fi
if echo "$LOG_Y1M40A" | grep "Task title:.*tt-y1m40-hq" >/dev/null; then
  bad "ga-y1m40 AC1: the permanently-vetoed HQ bead (tt-y1m40-hq) was dispatched — ownership guard was bypassed, not respected"
else
  ok "ga-y1m40 AC1: the permanently-vetoed HQ bead (tt-y1m40-hq) correctly never dispatches"
fi
if echo "$LOG_Y1M40A" | grep "ga-y1m40: HQ pool had candidate(s) but dispatched=0" >/dev/null; then
  bad "ga-y1m40 AC1: the retired Step 4b post-lane fallback fired — the scan must happen ONCE, before the lane loops"
else
  ok "ga-y1m40 AC1: no post-lane (Step 4b) rescan — the one union scan already covered the rigs"
fi

echo "Scenario ga-y1m40-b (AC2, rewritten by ga-9t9acg.2): HQ P0 bug dispatchable + rig P1 bug -> ONE pool: HQ P0 first by PRIORITY, the rig P1 after it in the same sweep"
LOG_Y1M40B="$(run_y1m40 "$Y1M40_HQ_FREE" "" "$Y1M40_RIG_BUG")"
_lb_hq="$(_nth_title "$LOG_Y1M40B" tt-y1m40-hqfree)"; _lb_rig="$(_nth_title "$LOG_Y1M40B" wa-y1m40rig)"
if [ -n "$_lb_hq" ]; then
  ok "ga-y1m40 AC2: the dispatchable HQ P0 candidate dispatches"
else
  bad "ga-y1m40 AC2 REGRESSION: dispatchable HQ candidate did NOT dispatch"
fi
if [ -n "$_lb_rig" ]; then
  ok "ga-y1m40 AC2: the rig P1 candidate is in the SAME pool and dispatches too while slots are free (no 'HQ first, rigs only if nothing went')"
else
  bad "ga-y1m40 AC2: the rig candidate never dispatched although a lane slot was free — the rig DBs did not join the pool"
fi
if [ -n "$_lb_hq" ] && [ -n "$_lb_rig" ] && [ "$_lb_hq" -lt "$_lb_rig" ]; then
  ok "ga-y1m40 AC2: P0 (HQ) is dispatched BEFORE P1 (rig) — by priority, not by store"
else
  bad "ga-y1m40 AC2: order wrong (HQ P0 at line [$_lb_hq], rig P1 at line [$_lb_rig]) — priority must decide, in either store"
fi
if echo "$LOG_Y1M40B" | grep "ga-y1m40: HQ pool had candidate(s) but dispatched=0" >/dev/null; then
  bad "ga-y1m40 AC2 REGRESSION: the retired Step 4b post-lane fallback fired"
else
  ok "ga-y1m40 AC2: no post-lane rescan (Step 4b is retired)"
fi

echo "Scenario ga-y1m40-c (AC3 non-regression): HQ pool genuinely EMPTY -> the empty-pool announcement is unchanged, and the rigs are scanned exactly ONCE"
LOG_Y1M40C="$(run_y1m40 "[]" "" "$Y1M40_RIG_BUG")"
if echo "$LOG_Y1M40C" | grep "HQ returned no candidates (bugs/debt + stories) — scanning rig DBs as fallback" >/dev/null; then
  ok "ga-y1m40 AC3: original Step 2c empty-pool log line still fires unchanged"
else
  bad "ga-y1m40 AC3 REGRESSION: Step 2c empty-pool fallback log line missing"
fi
if echo "$LOG_Y1M40C" | grep "Task title:.*wa-y1m40rig" >/dev/null; then
  ok "ga-y1m40 AC3: rig candidate still dispatches via the empty-pool path"
else
  bad "ga-y1m40 AC3 REGRESSION: rig candidate not dispatched when HQ pool is genuinely empty"
fi
_lc_scans="$(printf '%s\n' "$LOG_Y1M40C" | grep -c 'scanning rig DBs')" || _lc_scans=0
if [ "$_lc_scans" = "1" ]; then
  ok "ga-y1m40 AC3: the rig DBs were scanned exactly once this sweep (no double-scan)"
else
  bad "ga-y1m40 AC3: the rig DBs were scanned $_lc_scans times in one sweep — expected exactly 1"
fi

echo "Scenario ga-y1m40-d (control): HQ vetoed AND rig scan finds nothing -> dispatched=0, no crash, clean log"
LOG_Y1M40D="$(run_y1m40 "$Y1M40_HQ_VETOED" "tt-y1m40-hq" "[]")"
if echo "$LOG_Y1M40D" | grep -E "dispatched=0 " >/dev/null; then
  ok "ga-y1m40 control: dispatched=0 when neither HQ nor rig has anything dispatchable (no false dispatch, no crash)"
else
  bad "ga-y1m40 control: unexpected dispatch outcome when nothing should be dispatchable"
fi
if echo "$LOG_Y1M40D" | grep "ga-9t9acg.2: rig DB scan found no candidate to join the HQ pool" >/dev/null; then
  ok "ga-y1m40 control: an empty rig scan is logged explicitly (not silent)"
else
  bad "ga-y1m40 control: empty rig scan outcome not logged"
fi

echo "Scenario ga-y1m40-e: structural — fix wiring verified in dispatcher source"
has "$DISPATCHER" '_scan_rig_fallback_pool'        "ga-y1m40: rig-scan extracted into a reusable function"
has "$DISPATCHER" '_split_candidates_by_lane'      "ga-y1m40: lane-split extracted into a reusable function"
has "$DISPATCHER" 'PILOT_RIG_FALLBACK_OVERRIDE'    "ga-y1m40: hermetic test seam for the rig-scan function defined"
has "$DISPATCHER" 'Step 4b: REMOVED'               "ga-9t9acg.2: Step 4b tombstone present (the union replaced it)"
has "$DISPATCHER" 'PILOT_STALL_STATE'              "ga-y1m40: stall-streak state file path defined (observability)"
has "$DISPATCHER" 'PILOT_STALL_ALERT_CAP'          "ga-y1m40: stall-alert cooldown cap knob defined (observability)"
if grep -v '^[[:space:]]*#' "$DISPATCHER" | grep 'STEP2C_RAN' >/dev/null; then
  bad "ga-9t9acg.2: STEP2C_RAN is still in the code — it only existed to keep Step 4b from rescanning"
else
  ok "ga-9t9acg.2: STEP2C_RAN is gone (nothing rescans)"
fi

# ── Scenarios ga-9t9acg.2-U*: ONE pool across stores, ordered ONCE (Athos 2026-10-06) ─────────────────────────────
# The HQ pool and the rig DBs are UNIONed before Step 3 and the lane loop picks the first of the union: a P0 feature
# that lives in a rig outside the HQ tier is dispatched BEFORE an HQ P2 (it used to wait for "HQ empty / nothing
# dispatched"). Eligibility is unchanged: the rig fixture goes through the same filter chain as always
# (PILOT_RIG_FALLBACK_OVERRIDE runs _scan_rig_fallback_pool's filters on it).
U_HQ_P2='[{"id":"tt-9t9acg2-hqp2","title":"HQ P2 bug fixture","priority":2,"issue_type":"bug","description":"fixture body — an HQ bug of priority 2, 80+ chars to clear the spec floor and the empty-spec gate","status":"open","labels":[],"assignee":null,"created_at":"2026-01-01T00:00:00Z","metadata":{}}]'
U_RIG_P0_FEATURE='[{"id":"wa-9t9acg2-p0feat","title":"rig P0 feature fixture","priority":0,"issue_type":"feature","description":"fixture body — a rig story:approved feature of priority 0, 80+ chars to clear the spec floor and the empty-spec gate","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-09-01T00:00:00Z","metadata":{}}]'
U_HQ_P0_BUG_OLD='[{"id":"tt-9t9acg2-hqbug","title":"HQ P0 bug fixture, older","priority":0,"issue_type":"bug","description":"fixture body — an HQ P0 bug OLDER than the rig feature, 80+ chars to clear the spec floor and the empty-spec gate","status":"open","labels":[],"assignee":null,"created_at":"2026-01-01T00:00:00Z","metadata":{}}]'
U_RIG_P0_BUG_NEW='[{"id":"wa-9t9acg2-rigbug","title":"rig P0 bug fixture, newer","priority":0,"issue_type":"bug","description":"fixture body — a rig P0 bug NEWER than the HQ one, 80+ chars to clear the spec floor and the empty-spec gate","status":"open","labels":[],"assignee":null,"created_at":"2026-09-01T00:00:00Z","metadata":{}}]'
U_RIG_P0_FEATURE_NEW='[{"id":"wa-9t9acg2-p0feat","title":"rig P0 feature fixture, newer","priority":0,"issue_type":"feature","description":"fixture body — a rig story:approved feature of priority 0 NEWER than the HQ bug, 80+ chars to clear the spec floor","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-09-01T00:00:00Z","metadata":{}}]'

echo "Scenario ga-9t9acg.2-U1: a P0 feature in a RIG outside the HQ tier beats an HQ P2 in the unified pool"
LOG_U1="$(run_y1m40 "$U_HQ_P2" "" "$U_RIG_P0_FEATURE")"
_u1_rig="$(_nth_title "$LOG_U1" wa-9t9acg2-p0feat)"; _u1_hq="$(_nth_title "$LOG_U1" tt-9t9acg2-hqp2)"
if [ -n "$_u1_rig" ] && [ -n "$_u1_hq" ] && [ "$_u1_rig" -lt "$_u1_hq" ]; then
  ok "ga-9t9acg.2-U1: the rig P0 feature is dispatched BEFORE the HQ P2 (lines $_u1_rig < $_u1_hq)"
else
  bad "ga-9t9acg.2-U1: expected rig P0 feature (line [$_u1_rig]) before HQ P2 (line [$_u1_hq]) — the rig still waits for HQ"
fi
if echo "$LOG_U1" | grep "Lane picks — small: wa-9t9acg2-p0feat" >/dev/null; then
  ok "ga-9t9acg.2-U1: the lane's first pick is the rig P0 feature"
else
  bad "ga-9t9acg.2-U1: 'Lane picks' does not name the rig P0 feature first — $(echo "$LOG_U1" | grep 'Lane picks' | head -1 | cut -c1-160)"
fi

echo "Scenario ga-9t9acg.2-U2: at equal priority a FEATURE beats an OLDER bug, across stores (type before age)"
LOG_U2="$(run_y1m40 "$U_HQ_P0_BUG_OLD" "" "$U_RIG_P0_FEATURE_NEW")"
_u2_feat="$(_nth_title "$LOG_U2" wa-9t9acg2-p0feat)"; _u2_bug="$(_nth_title "$LOG_U2" tt-9t9acg2-hqbug)"
if [ -n "$_u2_feat" ] && [ -n "$_u2_bug" ] && [ "$_u2_feat" -lt "$_u2_bug" ]; then
  ok "ga-9t9acg.2-U2: the newer rig P0 feature is dispatched before the older HQ P0 bug"
else
  bad "ga-9t9acg.2-U2: expected the P0 feature (line [$_u2_feat]) before the older P0 bug (line [$_u2_bug])"
fi

echo "Scenario ga-9t9acg.2-U3: at equal priority AND type the OLDEST goes first, across stores"
LOG_U3="$(run_y1m40 "$U_HQ_P0_BUG_OLD" "" "$U_RIG_P0_BUG_NEW")"
_u3_old="$(_nth_title "$LOG_U3" tt-9t9acg2-hqbug)"; _u3_new="$(_nth_title "$LOG_U3" wa-9t9acg2-rigbug)"
if [ -n "$_u3_old" ] && [ -n "$_u3_new" ] && [ "$_u3_old" -lt "$_u3_new" ]; then
  ok "ga-9t9acg.2-U3: the older HQ P0 bug is dispatched before the newer rig P0 bug (oldest first)"
else
  bad "ga-9t9acg.2-U3: expected the older HQ bug (line [$_u3_old]) before the newer rig bug (line [$_u3_new])"
fi

echo "Scenario ga-9t9acg.2-U4 (ga-5je3zv kept): a sweep whose live session count is UNREADABLE does not scan the rig DBs to join the HQ pool"
LOG_U4="$(run_y1m40 "$U_HQ_P2" "" "$U_RIG_P0_FEATURE" "broken-timeout")"
if echo "$LOG_U4" | grep "NOT scanning the rig DBs to join the HQ pool" >/dev/null; then
  ok "ga-9t9acg.2-U4: the skipped join is announced in the log (not silent)"
else
  bad "ga-9t9acg.2-U4: unreadable session count, but no 'NOT scanning the rig DBs to join' line — the halt gate on the join is gone"
fi
if echo "$LOG_U4" | grep "scanning rig DBs to JOIN" >/dev/null; then
  bad "ga-9t9acg.2-U4: the rig DBs were scanned to join although the session count was unreadable (ga-5je3zv regression)"
else
  ok "ga-9t9acg.2-U4: no rig scan was paid for on a sweep that cannot read the session count"
fi
if echo "$LOG_U4" | grep "wa-9t9acg2-p0feat" >/dev/null; then
  bad "ga-9t9acg.2-U4: the rig P0 feature was considered although the join was halted"
else
  ok "ga-9t9acg.2-U4: the rig P0 feature never entered the pool (the HQ pool alone was walked)"
fi
# Control: the SAME fixture with a readable count (U1) joined and did NOT print the halt line — the line above is the
# count's doing, not something the fixture always prints.
if echo "$LOG_U1" | grep "NOT scanning the rig DBs to join the HQ pool" >/dev/null; then
  bad "ga-9t9acg.2-U4 control: the readable-count run (U1) printed the halt line too — the gate fires unconditionally"
else
  ok "ga-9t9acg.2-U4 control: the readable-count run (U1) joined and printed no halt line"
fi

# ── U5-U8: the join must never turn a fault into a verdict (gate round 1, ga-9t9acg.2) ─────────────────────────────
# Reality has three answers here: the rig pool was joined / it was found empty / it could not be looked at or joined.
# The first review of this slice found the join reporting "joined" (and re-deriving the tier hint) after the union had
# FAILED, the HQ-empty path turned into "No dispatchable candidates" by that same fallible union, and a rig scan that
# could not read anything logging "found no candidate". Each scenario injects exactly one fault and asserts the sweep
# stays inert (HQ work still dispatched), the log SAYS what happened, and no line claims what did not happen.

echo "Scenario ga-9t9acg.2-U5: the HQ+rig UNION fails -> the HQ pool is kept, the WARN and the 'NOT joined' line say so, nothing claims a join"
LOG_U5="$(run_y1m40 "$U_HQ_P2" "" "$U_RIG_P0_FEATURE" "jq-fail-union")"
if echo "$LOG_U5" | grep "could not union the HQ pool with the rig pool" >/dev/null; then
  ok "ga-9t9acg.2-U5: the failed union is a visible WARN (and proves the injected fault reached the union)"
else
  bad "ga-9t9acg.2-U5: the union was made to fail but there is no 'could not union' WARN — the fault is silent (or the shim never fired)"
fi
if echo "$LOG_U5" | grep "NOT joined (the union failed" >/dev/null; then
  ok "ga-9t9acg.2-U5: the log says the rig candidate(s) were found but NOT joined"
else
  bad "ga-9t9acg.2-U5: no 'NOT joined' line after a failed union"
fi
if echo "$LOG_U5" | grep "joined with HQ into one pool" >/dev/null; then
  bad "ga-9t9acg.2-U5: the log claims the rig pool was 'joined with HQ' although the union failed — a failure logged as success"
else
  ok "ga-9t9acg.2-U5: no 'joined with HQ' line after a failed union"
fi
if echo "$LOG_U5" | grep "Dispatch tier: bug (1 candidate(s))" >/dev/null; then
  ok "ga-9t9acg.2-U5: the tier hint and the count are the HQ pool's (bug, 1) — not re-derived over a pool that was never built"
else
  bad "ga-9t9acg.2-U5: the dispatch tier line is not the HQ pool's — $(echo "$LOG_U5" | grep 'Dispatch tier' | head -1 | cut -c1-120)"
fi
if echo "$LOG_U5" | grep "Task title:.*tt-9t9acg2-hqp2" >/dev/null; then
  ok "ga-9t9acg.2-U5: the HQ P2 is still dispatched — a rig problem never drops HQ work"
else
  bad "ga-9t9acg.2-U5: the HQ pool was NOT dispatched after the union failed"
fi
if echo "$LOG_U5" | grep "Task title:.*wa-9t9acg2-p0feat" >/dev/null; then
  bad "ga-9t9acg.2-U5: the rig P0 feature was dispatched although it never entered the pool"
else
  ok "ga-9t9acg.2-U5: the rig P0 feature (never joined) was not dispatched"
fi
# Control: the SAME fixture without the fault (U1) joined, and printed none of the failure lines.
if echo "$LOG_U1" | grep -e "could not union" -e "NOT joined" >/dev/null; then
  bad "ga-9t9acg.2-U5 control: the fault-free run (U1) printed a union-failure line — the lines above are not the fault's doing"
elif echo "$LOG_U1" | grep "joined with HQ into one pool" >/dev/null; then
  ok "ga-9t9acg.2-U5 control: the fault-free run (U1) joined and printed no failure line"
else
  bad "ga-9t9acg.2-U5 control: the fault-free run (U1) printed no 'joined with HQ' line either"
fi

echo "Scenario ga-9t9acg.2-U6: the HQ pool is EMPTY and the same union fault is armed -> the rig pool is still the pool (no union is paid, so it cannot fail into 'no candidates')"
LOG_U6="$(run_y1m40 "[]" "" "$U_RIG_P0_FEATURE" "jq-fail-union")"
if echo "$LOG_U6" | grep "Task title:.*wa-9t9acg2-p0feat" >/dev/null; then
  ok "ga-9t9acg.2-U6: the rig P0 feature is dispatched from an empty HQ pool"
else
  bad "ga-9t9acg.2-U6: nothing was dispatched from an empty HQ pool with a rig candidate waiting — $(echo "$LOG_U6" | tail -2 | tr '\n' '|' | cut -c1-200)"
fi
if echo "$LOG_U6" | grep -e "could not union" -e "No dispatchable candidates" >/dev/null; then
  bad "ga-9t9acg.2-U6: the empty-HQ path went through the fallible union (or ended as 'No dispatchable candidates') — a rig bead waiting reads as an empty queue"
else
  ok "ga-9t9acg.2-U6: the empty-HQ path never touched the union and never ended as 'No dispatchable candidates'"
fi

echo "Scenario ga-9t9acg.2-U7: the rig scan CANNOT LOOK (gc rig list fails) -> the log says UNKNOWN, never 'found no candidate'; HQ work still dispatched"
LOG_U7="$(run_y1m40 "$U_HQ_P2" "" "" "rig-list-fails")"
if echo "$LOG_U7" | grep "the rig DB scan could NOT read everything (gc rig list failed)" >/dev/null; then
  ok "ga-9t9acg.2-U7: the scan that could not look says so in a WARN, with the reason"
else
  bad "ga-9t9acg.2-U7: gc rig list failed and no 'could NOT read everything' WARN was written — $(echo "$LOG_U7" | grep -i 'rig' | head -2 | tr '\n' '|' | cut -c1-220)"
fi
if echo "$LOG_U7" | grep "UNKNOWN whether a rig bead is waiting, not 'none'" >/dev/null; then
  ok "ga-9t9acg.2-U7: the zero-count line says UNKNOWN, not 'none'"
else
  bad "ga-9t9acg.2-U7: no 'UNKNOWN whether a rig bead is waiting' line after a scan that could not look"
fi
if echo "$LOG_U7" | grep "found no candidate to join the HQ pool" >/dev/null; then
  bad "ga-9t9acg.2-U7: the log claims the rig scan 'found no candidate' although it could not look — 'could not look' read as 'found none'"
else
  ok "ga-9t9acg.2-U7: the log does not claim the rig scan found no candidate"
fi
if echo "$LOG_U7" | grep "Task title:.*tt-9t9acg2-hqp2" >/dev/null; then
  ok "ga-9t9acg.2-U7: the HQ P2 is still dispatched (an unreadable rig scan stays inert)"
else
  bad "ga-9t9acg.2-U7: the HQ pool was NOT dispatched after the rig scan failed"
fi

echo "Scenario ga-9t9acg.2-U7b: HQ EMPTY and the rig scan cannot look -> the empty result is announced as UNKNOWN (the sweep ends, visibly)"
LOG_U7B="$(run_y1m40 "[]" "" "" "rig-list-fails")"
if echo "$LOG_U7B" | grep "UNKNOWN whether a rig bead is waiting, not 'none'" >/dev/null \
   && echo "$LOG_U7B" | grep "the rig DB scan could NOT read everything (gc rig list failed)" >/dev/null; then
  ok "ga-9t9acg.2-U7b: an empty HQ pool plus a scan that could not look is logged as UNKNOWN + WARN, not as an empty queue"
else
  bad "ga-9t9acg.2-U7b: empty HQ + unreadable rig scan left no UNKNOWN/WARN trail — $(echo "$LOG_U7B" | tail -3 | tr '\n' '|' | cut -c1-240)"
fi
# Gate round 2: the UNKNOWN trail above was followed by the unconditional empty-queue sentence — which imparavel-check.py
# reads as an explicit ZERO. The sweep's last word must be the UNKNOWN one, and the empty-queue sentence must not exist.
if echo "$LOG_U7B" | grep "No dispatchable candidates" >/dev/null; then
  bad "ga-9t9acg.2-U7b: the sweep ended with 'No dispatchable candidates' although the rig scan could not look — an unknown read as an empty queue"
else
  ok "ga-9t9acg.2-U7b: the empty-queue sentence is NOT written after a scan that could not look"
fi
if echo "$LOG_U7B" | grep "Candidates UNKNOWN: the HQ pool is empty and the rig DB scan could not read everything (gc rig list failed)" >/dev/null; then
  ok "ga-9t9acg.2-U7b: the exit says 'Candidates UNKNOWN' and names the reason"
else
  bad "ga-9t9acg.2-U7b: no 'Candidates UNKNOWN: ... (gc rig list failed)' exit line — $(echo "$LOG_U7B" | tail -2 | tr '\n' '|' | cut -c1-240)"
fi

echo "Scenario ga-9t9acg.2-U7c (control): HQ EMPTY and the rig scan READS (real rig dir, every bd list answers) and finds nothing -> 'No dispatchable candidates' IS the right line"
LOG_U7C="$(run_y1m40 "[]" "" "" "rig-ok")"
if echo "$LOG_U7C" | grep "No dispatchable candidates (Tier 1 or Tier 2). Exiting." >/dev/null; then
  ok "ga-9t9acg.2-U7c: a scan that really read everything and found nothing ends as an empty queue"
else
  bad "ga-9t9acg.2-U7c: a readable, empty scan did not end as 'No dispatchable candidates' — the scenarios below prove nothing (or the sweep never ran): $(echo "$LOG_U7C" | tail -3 | tr '\n' '|' | cut -c1-240)"
fi
if echo "$LOG_U7C" | grep -e "Candidates UNKNOWN" -e "could NOT read everything" >/dev/null; then
  bad "ga-9t9acg.2-U7c: a readable scan printed the UNKNOWN / 'could not read' lines — the unreadable signal fires unconditionally"
else
  ok "ga-9t9acg.2-U7c: a readable scan printed no UNKNOWN / 'could not read' line"
fi

# U9/U10: every OTHER way the scan itself can fail to look — a registered rig whose directory is gone, and each of the
# three per-rig `bd list` calls — must reach the same UNKNOWN exit. Each fault is armed alone, over the same fixtures as
# the U7c control (which differ only in that nothing fails).
_u_unknown_exit() {  # $1 = scenario tag  $2 = mode  $3 = the reason the log must name
  local _tag="$1" _log
  _log="$(run_y1m40 "[]" "" "" "$2")"
  if echo "$_log" | grep "the rig DB scan could NOT read everything ($3" >/dev/null; then
    ok "$_tag: the scan that could not look says so in a WARN, naming the reason ($3)"
  else
    bad "$_tag: no 'could NOT read everything ($3' WARN — $(echo "$_log" | grep -i 'rig' | tail -2 | tr '\n' '|' | cut -c1-240)"
  fi
  if echo "$_log" | grep "Candidates UNKNOWN: the HQ pool is empty and the rig DB scan could not read everything ($3" >/dev/null; then
    ok "$_tag: the exit says 'Candidates UNKNOWN' and names the reason"
  else
    bad "$_tag: no 'Candidates UNKNOWN: ... ($3' exit line — $(echo "$_log" | tail -2 | tr '\n' '|' | cut -c1-240)"
  fi
  if echo "$_log" | grep "No dispatchable candidates" >/dev/null; then
    bad "$_tag: the sweep ended with 'No dispatchable candidates' although the scan could not look at everything"
  else
    ok "$_tag: the empty-queue sentence is NOT written"
  fi
}
echo "Scenario ga-9t9acg.2-U9: a registered rig whose DIRECTORY IS GONE -> UNKNOWN, not 'found none' (was a silent skip)"
_u_unknown_exit "ga-9t9acg.2-U9" "rig-ghost" "rig path is not a directory: $Y1M40_RIG_GHOST_DIR"
echo "Scenario ga-9t9acg.2-U10a: the rig's BUG list fails -> UNKNOWN"
_u_unknown_exit "ga-9t9acg.2-U10a" "rig-bd-bug" "bd list failed in $Y1M40_RIG_REAL"
echo "Scenario ga-9t9acg.2-U10b: the rig's TECH-DEBT list fails -> UNKNOWN"
_u_unknown_exit "ga-9t9acg.2-U10b" "rig-bd-debt" "bd list failed in $Y1M40_RIG_REAL"
echo "Scenario ga-9t9acg.2-U10c: the rig's story:approved (feature) list fails -> UNKNOWN"
_u_unknown_exit "ga-9t9acg.2-U10c" "rig-bd-feat" "bd list failed in $Y1M40_RIG_REAL"

echo "Scenario ga-9t9acg.2-U8 (control): the rig scan READS and finds nothing -> 'found no candidate' IS the right line, and no UNKNOWN/WARN"
LOG_U8="$(run_y1m40 "$U_HQ_P2" "" "[]")"
if echo "$LOG_U8" | grep "rig DB scan found no candidate to join the HQ pool" >/dev/null; then
  ok "ga-9t9acg.2-U8: a scan that really found nothing says so"
else
  bad "ga-9t9acg.2-U8: a readable, empty rig scan did not print 'found no candidate to join the HQ pool'"
fi
if echo "$LOG_U8" | grep -e "could NOT read everything" -e "UNKNOWN whether a rig bead" >/dev/null; then
  bad "ga-9t9acg.2-U8: a readable scan printed the 'could not read' / UNKNOWN lines — the unreadable signal leaked or fires unconditionally"
else
  ok "ga-9t9acg.2-U8: a readable scan printed no 'could not read' / UNKNOWN line"
fi

# ga-vdac4cj (gate round 1): _filter_open_children holds candidates back when their children cannot be read - UNKNOWN, not "none". The stage runs
# in a pipeline, so it leaves a mark that the rig scan folds into RIG_SCAN_UNREADABLE and the tail of Step 2c reads (the HQ-path sentence is FV3 in
# scenario 19m). RC1/RC2: the override seam (the chain runs on the HQ store); RC3/RC4: the REAL rig scan over one rig whose children read fails.
echo "Scenario ga-vdac4cj-RC1: HQ EMPTY and the rig pool's children cannot be read -> UNKNOWN, never 'No dispatchable candidates'"
LOG_RC1="$(run_y1m40 "[]" "" "[$VDAC_MOTHER]" "" "" 1)"
if echo "$LOG_RC1" | grep -q 'Candidates UNKNOWN: the HQ pool is empty and the rig DB scan could not read everything (the children of 1 candidate(s) could not be read)'; then
  ok "ga-vdac4cj-RC1: the exit says 'Candidates UNKNOWN' and names the unread children"
else
  bad "ga-vdac4cj-RC1: no 'Candidates UNKNOWN: ... (the children of 1 candidate(s) could not be read)' exit line — $(echo "$LOG_RC1" | tail -3 | tr '\n' '|' | cut -c1-260)"
fi
if echo "$LOG_RC1" | grep -q 'No dispatchable candidates'; then
  bad "ga-vdac4cj-RC1: the sweep ended with 'No dispatchable candidates' although the children could not be read"
else
  ok "ga-vdac4cj-RC1: the empty-queue sentence is NOT written"
fi
echo "Scenario ga-vdac4cj-RC2 (control): HQ EMPTY, the rig pool's mother has children IN THE GATE (read fine) -> the empty-queue sentence IS the right one"
LOG_RC2="$(run_y1m40 "[]" "" "[$VDAC_MOTHER]" "" "[$(vdac_kid 1 open '["gate:queued"]')]")"
if echo "$LOG_RC2" | grep -q 'No dispatchable candidates (Tier 1 or Tier 2). Exiting.' && ! echo "$LOG_RC2" | grep -q -e 'Candidates UNKNOWN' -e 'could NOT read everything'; then
  ok "ga-vdac4cj-RC2: a hold on READ children ends as an empty queue, with no UNKNOWN / 'could not read' line"
else
  bad "ga-vdac4cj-RC2: the control did not end as a plain empty queue — $(echo "$LOG_RC2" | tail -3 | tr '\n' '|' | cut -c1-260)"
fi
echo "Scenario ga-vdac4cj-RC3: HQ has work, the REAL rig scan's children read fails -> the join log says UNKNOWN, never 'found no candidate'; HQ work still dispatched"
LOG_RC3="$(run_y1m40 "$U_HQ_P2" "" "" "rig-children-fail")"
if echo "$LOG_RC3" | grep -q 'the rig DB scan could NOT read everything (the children of [0-9][0-9]* candidate(s) could not be read)'; then
  ok "ga-vdac4cj-RC3: the scan says in a WARN that it could not read everything, naming the unread children"
else
  bad "ga-vdac4cj-RC3: no 'could NOT read everything (the children of N candidate(s)...' WARN — $(echo "$LOG_RC3" | grep -i 'rig' | tail -3 | tr '\n' '|' | cut -c1-260)"
fi
if echo "$LOG_RC3" | grep -q "UNKNOWN whether a rig bead is waiting, not 'none'" && ! echo "$LOG_RC3" | grep -q 'found no candidate to join the HQ pool'; then
  ok "ga-vdac4cj-RC3: the zero-count line says UNKNOWN and does not claim the rig scan 'found no candidate'"
else
  bad "ga-vdac4cj-RC3: the rig count 0 was not announced as UNKNOWN (or was claimed as 'found no candidate') — $(echo "$LOG_RC3" | grep -i 'rig DB scan' | tail -3 | tr '\n' '|' | cut -c1-260)"
fi
if echo "$LOG_RC3" | grep -q 'Task title:.*tt-9t9acg2-hqp2'; then
  ok "ga-vdac4cj-RC3: the HQ work is still dispatched (unread rig children stay inert, they do not stop the sweep)"
else
  bad "ga-vdac4cj-RC3: the HQ pool was not dispatched after the rig children could not be read"
fi
echo "Scenario ga-vdac4cj-RC4 (control): the same sweep with the rig's children READABLE -> no 'could not read' line, nothing marked"
LOG_RC4="$(run_y1m40 "$U_HQ_P2" "" "" "rig-ok")"
if echo "$LOG_RC4" | grep -q -e 'could NOT read everything' -e 'UNKNOWN whether a rig bead' -e 'Candidates UNKNOWN'; then
  bad "ga-vdac4cj-RC4: a readable rig scan printed the unread-children lines — the mark fires unconditionally or leaks"
else
  ok "ga-vdac4cj-RC4: a readable rig scan printed no UNKNOWN / 'could not read' line"
fi

echo "Scenario ga-y1m40-f (observability): consecutive dispatched=0-with-free-slots sweeps increment a persisted stall counter across separate process invocations"
# Earlier DRY_RUN=0 scenarios in this file (run_real_dispatch etc.) share this
# same $FIXCITY and may have left a stall-count file behind — clear it so this
# scenario starts from a known zero state. Only done ONCE, before the first of
# the 3 sequential calls below: run_y1m40_stall itself must NOT clear it (the
# whole point is proving the counter persists ACROSS separate invocations).
rm -f "$FIXCITY/.gc/pilot-dispatcher-stall.count"
Y1M40_STALL_LOG1="$(run_y1m40_stall "$Y1M40_HQ_VETOED" "tt-y1m40-hq" "[]")"
Y1M40_STALL_LOG2="$(run_y1m40_stall "$Y1M40_HQ_VETOED" "tt-y1m40-hq" "[]")"
Y1M40_STALL_LOG3="$(run_y1m40_stall "$Y1M40_HQ_VETOED" "tt-y1m40-hq" "[]")"
if echo "$Y1M40_STALL_LOG1" | grep "1 consecutive sweep(s)" >/dev/null \
   && echo "$Y1M40_STALL_LOG2" | grep "2 consecutive sweep(s)" >/dev/null \
   && echo "$Y1M40_STALL_LOG3" | grep "3 consecutive sweep(s)" >/dev/null; then
  ok "ga-y1m40 observability: stall streak persists cross-process and increments 1->2->3 (pilot-dispatcher.sh is not long-lived — file-backed, not in-memory)"
else
  bad "ga-y1m40 observability REGRESSION: stall streak did not increment correctly across invocations"
fi

echo "Scenario ga-y1m40-g (observability control): a dispatching sweep resets the stall streak"
Y1M40_STALL_LOG4="$(run_y1m40_stall "$Y1M40_HQ_FREE" "" "[]")"
if echo "$Y1M40_STALL_LOG4" | grep "consecutive sweep(s)" >/dev/null; then
  bad "ga-y1m40 observability REGRESSION: stall WARN fired even though this sweep dispatched successfully"
else
  ok "ga-y1m40 observability: no stall WARN on a sweep that actually dispatched"
fi
Y1M40_STALL_LOG5="$(run_y1m40_stall "$Y1M40_HQ_VETOED" "tt-y1m40-hq" "[]")"
if echo "$Y1M40_STALL_LOG5" | grep "1 consecutive sweep(s)" >/dev/null; then
  ok "ga-y1m40 observability: streak correctly restarts at 1 after a prior success reset the counter"
else
  bad "ga-y1m40 observability REGRESSION: streak did not reset after a successful dispatch broke it"
fi

# ── Scenario ga-w3vn3: body-text veto must not match a bare CITATION of the
# needs:engine-window label name; a genuine rebuild request must still be caught ──
# The _filter_candidates body-text regex used to carry a lone "engine[ -]window"
# alternative — the own name of the needs:engine-window label, unlike every other
# alternative in the pattern, which requires two strong terms to CO-OCCUR. Any
# bead that merely mentioned the label (not asked for the operation) matched it.
# Real damage: ga-xvxvf (P0) was excluded from 13 consecutive Pilot sweeps because
# its own ALCANCE section listed labels a related bug drops, and the label name
# was one of them — bd-labelcite below reproduces that section verbatim. This is
# a false-positive fixture (today it is wrongly vetoed) paired with a co-occurrence
# control (mirrors tt-engsignal in Scenario 3b) that must remain vetoed — proving
# the fix removed only the bare label-name alternative, not the compound ones.
echo "Scenario ga-w3vn3: bead citing needs:engine-window as a label name is not vetoed; genuine rebuild request still is"
LABELCITE='[
  {"id":"bd-labelcite","assignee":null,"labels":[],"description":"ALCANCE: Qualquer label nao-de-fluxo morre na promocao: area:infra, lane:*, safety:*, crew:*, needs:engine-window, pilot:no-auto-dispatch, blocked-by:*."},
  {"id":"bd-realrebuild","assignee":null,"labels":[],"description":"requires a full gascity engine rebuild + binary swap + town bounce before this can ship"}
]'
[ "$(_fc "$LABELCITE")" = '["bd-labelcite"]' ] \
  && ok "ga-w3vn3: label-name citation survives _filter_candidates (no false-positive); co-occurring rebuild request still vetoed" \
  || bad "ga-w3vn3: unexpected candidate set — false-positive not fixed or co-occurrence control regressed (got: $(_fc "$LABELCITE"))"

# ── Scenario ga-ffop9: the exclusion-TRACE reason must not diverge from the
# SELECT regex — the ga-w3vn3 fix above patched only the inline literal in the
# select; the reason-trace mirror (the _log_exclusions input further down in
# _filter_candidates) kept its own separate copy of the pattern, stray
# "engine[ -]window" alternative and all. Consequence: a bead excluded for an
# UNRELATED reason (e.g. an empty description) whose TITLE happens to cite the
# label name got a second, WRONG reason logged alongside the real one —
# "engine-rebuild-text-pattern" — misdirecting whoever reads the log next (this
# is exactly how the Mayor nearly misdiagnosed ga-w3vn3 itself). Fixed by
# extracting ONE shell variable ($engine_rebuild_re, see _cf_engine_rebuild_re)
# that both the select and the reason block now consume via the identical
# --arg — this fixture proves the reason-block copy is gone, not just the
# select's. _fc_reason mirrors _fc but swaps stdout/stderr so it captures the
# EXCLUÍDO trace lines (written via log "..." >&2 inside _log_exclusions)
# instead of the candidate-id list.
_fc_reason() { ( eval "$_FC_FN"; SELF_BEAD_ID=""; echo "$1" | _filter_candidates 2>&1 1>/dev/null ); }
echo "Scenario ga-ffop9: exclusion-trace reason for engine-window text no longer diverges from the select regex"
GAFFOP9='[
  {"id":"bd-emptydesc-engwin","assignee":null,"labels":[],"title":"needs:engine-window follow-up cleanup","description":""},
  {"id":"bd-ctl-realrebuild","assignee":null,"labels":[],"description":"this bead requires a full gascity engine rebuild + binary swap + town bounce before it can ship"}
]'
GAFFOP9_TRACE="$(_fc_reason "$GAFFOP9")"
EMPTYDESC_LINE="$(printf '%s\n' "$GAFFOP9_TRACE" | grep 'EXCLUÍDO bd-emptydesc-engwin ')"
case "$EMPTYDESC_LINE" in
  *empty-description*engine-rebuild-text-pattern*|*engine-rebuild-text-pattern*empty-description*)
    bad "ga-ffop9 AC2: empty-description bead citing engine-window STILL also logs engine-rebuild-text-pattern (reason-block copy not fixed; got: '$EMPTYDESC_LINE')" ;;
  *empty-description*)
    ok "ga-ffop9 AC2: empty-description bead citing engine-window logs empty-description ONLY (reason-block copy fixed; got: '$EMPTYDESC_LINE')" ;;
  *)
    bad "ga-ffop9 AC2: unexpected/missing trace line for bd-emptydesc-engwin (got: '$EMPTYDESC_LINE')" ;;
esac
CTL_LINE="$(printf '%s\n' "$GAFFOP9_TRACE" | grep 'EXCLUÍDO bd-ctl-realrebuild ')"
case "$CTL_LINE" in
  *engine-rebuild-text-pattern*) ok "ga-ffop9 AC3 control: genuine co-occurrence bead still logs engine-rebuild-text-pattern (real reason not lost; got: '$CTL_LINE')" ;;
  *) bad "ga-ffop9 AC3 control: genuine co-occurrence bead NO LONGER logs engine-rebuild-text-pattern — real reason lost (got: '$CTL_LINE')" ;;
esac
# ── AC1 (structural): exactly ONE literal definition of the veto pattern body
# in the whole file — select and reason block are now structurally unable to
# diverge again because there is only one place to edit.
PATTERN_LITERAL_COUNT="$(grep -c 'gascity\.\*rebuild|rebuild\.\*gascity|swap\.\*bin' "$DISPATCHER")"
[ "$PATTERN_LITERAL_COUNT" = "1" ] \
  && ok "ga-ffop9 AC1: engine-rebuild veto pattern has exactly ONE literal definition in $DISPATCHER (select and reason block both consume it via \$engine_rebuild_re)" \
  || bad "ga-ffop9 AC1: expected exactly 1 literal definition of the veto pattern, found $PATTERN_LITERAL_COUNT — select/reason copies may have re-diverged (got count: $PATTERN_LITERAL_COUNT)"

# ── Scenario ga-j4i3l: engine-rebuild body-text veto must not fire on a bead
# that only MENTIONS/defers/prohibits the rebuild+swap operation — only on one
# that PEDE (requests) it now. Measured live (2026-08-29 12:09 sweep): 8 beads
# excluded by pilot:text-veto:engine-rebuild-text-pattern; every one,
# individually audited, was doctrine boilerplate, an explicit prohibition, a
# citation of this exact doctrine text, or — the sharpest case — a pasted
# `ps aux` capture of an unrelated sessions entire system prompt quoting the
# doctrine paragraph this pattern family is built from. bd-doctrine-deploy and
# bd-pasted-prompt below are representative excerpts of the two originally-
# reported real beads (ga-7sy6j, ga-b5l0v); bd-realrebuild-ctl is the
# pre-existing bare/undecorated control (same text Scenario ga-w3vn3 already
# uses) that MUST remain vetoed, proving the fix does not neuter the veto.
echo "Scenario ga-j4i3l: doctrine-boilerplate/prohibition/citation mentions of engine rebuild survive _filter_candidates; a genuine bare request is still vetoed"
GAJ4I3L_NONREQUEST='[
  {"id":"bd-doctrine-deploy","assignee":null,"labels":[],"description":"The real fix belongs in the engine. Deploy: full rebuild (make build in _src-hookfix) + binary swap (/opt/homebrew/bin/gc) + Mayor-coordinated maintenance window — this bead should route to Mayor-coordinated engine work, not back into a pool worker, which would just have to refuse it per pool:refused:engine-rebuild-required doctrine."},
  {"id":"bd-pasted-prompt","assignee":null,"labels":[],"description":"Achados durante a queda do banco: pid 46392 rodando outra sessao cujo prompt embutido diz Bead pede rebuild+swap do engine gascity? ESCREVA o patch, mas NAO faca o build+swap — doutrina citada dentro do dump de processo colado como evidencia, nao um pedido desta bead."},
  {"id":"bd-realrebuild-ctl","assignee":null,"labels":[],"description":"requires a full gascity engine rebuild + binary swap + town bounce before this can ship"}
]'
GAJ4I3L_OUT="$(_fc "$GAJ4I3L_NONREQUEST" | jq -c 'sort' 2>/dev/null)"
GAJ4I3L_EXPECT='["bd-doctrine-deploy","bd-pasted-prompt"]'
[ "$GAJ4I3L_OUT" = "$GAJ4I3L_EXPECT" ] \
  && ok "ga-j4i3l: doctrine-deploy and pasted-prompt-citation beads survive as candidates; bare co-occurring request still vetoed (got: $GAJ4I3L_OUT)" \
  || bad "ga-j4i3l: expected $GAJ4I3L_EXPECT, got '$GAJ4I3L_OUT'"

# Reason-trace side (mirrors ga-ffop9 AC2/AC3 exactly): force exclusion for an
# UNRELATED reason (non-empty assignee — roster_ok defaults to 0 in this
# extracted-function harness, so any assignee excludes via the ga-46wq5
# failsafe branch, same technique Scenario 1 already relies on) so the trace
# line is guaranteed to exist, then check whether it ALSO spuriously reports
# engine-rebuild-text-pattern despite the negation cue.
GAJ4I3L_TRACE_FIXTURE='[
  {"id":"bd-assigned-nonrequest","assignee":"someone","labels":[],"title":"x","description":"Do NOT attempt to build+swap the deployed bd binary citywide. Leave that to whoever merges the PR."},
  {"id":"bd-assigned-realrebuild","assignee":"someone","labels":[],"description":"requires a full gascity engine rebuild + binary swap + town bounce before this can ship"}
]'
GAJ4I3L_TRACE="$(_fc_reason "$GAJ4I3L_TRACE_FIXTURE")"
NONREQ_LINE="$(printf '%s\n' "$GAJ4I3L_TRACE" | grep 'EXCLUÍDO bd-assigned-nonrequest ')"
case "$NONREQ_LINE" in
  *engine-rebuild-text-pattern*)
    bad "ga-j4i3l reason-trace: bd-assigned-nonrequest STILL reports engine-rebuild-text-pattern despite the negation cue (got: '$NONREQ_LINE')" ;;
  *assignee*)
    ok "ga-j4i3l reason-trace: bd-assigned-nonrequest excluded for assignee only, no spurious engine-rebuild-text-pattern (got: '$NONREQ_LINE')" ;;
  *)
    bad "ga-j4i3l reason-trace: unexpected/missing trace line for bd-assigned-nonrequest (got: '$NONREQ_LINE')" ;;
esac
REALREBUILD_LINE="$(printf '%s\n' "$GAJ4I3L_TRACE" | grep 'EXCLUÍDO bd-assigned-realrebuild ')"
case "$REALREBUILD_LINE" in
  *engine-rebuild-text-pattern*) ok "ga-j4i3l reason-trace control: genuine bare request still logs engine-rebuild-text-pattern (real reason not lost; got: '$REALREBUILD_LINE')" ;;
  *) bad "ga-j4i3l reason-trace control: genuine bare request NO LONGER logs engine-rebuild-text-pattern — real reason lost (got: '$REALREBUILD_LINE')" ;;
esac

# ── AC1 (structural), same discipline as ga-ffop9 above but for the NEW
# negation literal: exactly ONE definition in the whole file.
NONREQ_LITERAL_COUNT="$(grep -c 'do not|don\.t|n\[ãa\]o fa\[çc\]a' "$DISPATCHER")"
[ "$NONREQ_LITERAL_COUNT" = "1" ] \
  && ok "ga-j4i3l AC1: engine-rebuild NONREQUEST pattern has exactly ONE literal definition in $DISPATCHER" \
  || bad "ga-j4i3l AC1: expected exactly 1 literal definition of the nonrequest pattern, found $NONREQ_LITERAL_COUNT (got count: $NONREQ_LITERAL_COUNT)"

# ── Scenario ga-05604.2: durable lane-label write does not gate claim release ──
# Companion to Scenario 5 (ga-2azzj durable story:in-flight). Before this fix,
# `lane:${LANE}` was a single fire-and-forget `label add ... || true` — no
# retry, no verification — while story:in-flight right after it already had
# both. A transient Dolt blip landing in that window silently dropped the lane
# write while story:in-flight (which retried) typically survived the same
# blip, leaving the bead durably story:in-flight with NO lane:* label.
# Proves: (a) happy path — the lane write is retried+verified same as
# in-flight, no false WARN; (b) failure injection — an unconfirmed lane write
# logs a loud WARN but, UNLIKE an unconfirmed in-flight write, does NOT abort
# the dispatch: story:in-flight still lands and pilot:dispatching still
# releases (AC#2 — the builder may already be slung).
echo "Scenario ga-05604.2-a: lane-label write is retried + verified same as story:in-flight (non-dry, happy path)"

LOG_LANE_A="$(run_real_dispatch 0 0)"
if [ -f "$STATE/tt-flight.lane" ] && [ -s "$STATE/tt-flight.lane" ]; then
  ok "lane:* label was set and confirmed"
else
  bad "lane:* label was never set/confirmed on the happy path"
fi
if echo "$LOG_LANE_A" | grep "LANE WRITE UNCONFIRMED" >/dev/null; then
  bad "happy path wrongly reported LANE WRITE UNCONFIRMED"
else
  ok "no false lane-write failure on the happy path"
fi
if [ -f "$STATE/tt-flight.inflight" ] && grep -q "released tt-flight" "$STATE/releases.log" 2>/dev/null; then
  ok "story:in-flight still lands and claim still releases normally alongside the lane write"
else
  bad "REGRESSION: normal in-flight/claim-release behavior broke when the lane retry loop was added"
fi

echo "Scenario ga-05604.2-b: lane-write exhaustion WARNs but does NOT abort the dispatch (unlike in-flight exhaustion)"

LOG_LANE_B="$(run_real_dispatch 0 1)"
if echo "$LOG_LANE_B" | grep "LANE WRITE UNCONFIRMED on tt-flight" >/dev/null; then
  ok "unconfirmed lane write → loud WARN naming the bead"
else
  bad "did not detect/announce the unconfirmed lane write"
fi
if [ -f "$STATE/tt-flight.lane" ]; then
  bad "lane marker unexpectedly present despite FAKE_SUPPRESS_LANE=1 (shim seam broken)"
else
  ok "lane write genuinely did not land under suppression (shim seam correct)"
fi
if [ -f "$STATE/tt-flight.inflight" ]; then
  ok "story:in-flight STILL landed despite the lane write failing — dispatch was not aborted by the lane failure"
else
  bad "REGRESSION: story:in-flight did not land — an unconfirmed lane write incorrectly blocked the rest of dispatch"
fi
if grep -q "released tt-flight" "$STATE/releases.log" 2>/dev/null; then
  ok "pilot:dispatching STILL released despite the lane write failing (lane failure is non-fatal, per AC#2)"
else
  bad "REGRESSION: claim was not released — an unconfirmed lane write incorrectly blocked claim release"
fi
if echo "$LOG_LANE_B" | grep "DURABLE-INFLIGHT FAILED" >/dev/null; then
  bad "REGRESSION: lane-write failure alone triggered the (unrelated) DURABLE-INFLIGHT FAILED abort path"
else
  ok "lane-write failure did not cross-trigger the in-flight abort path"
fi

echo "Scenario ga-2wcz6: structural — _ownership_guard_repos defined before _filter_built and before the unconditional _pilot_emit_dispatchable call (define-after-use regression guard)"
# Bug ga-2wcz6: bash resolves a function call at EXECUTION time, not lexically.
# _filter_built (called from _pilot_emit_dispatchable via _emit_query_one, wa-u5r1's
# "ALWAYS, fail-open" painel-preview emit — the FIRST thing a sweep does after the
# Dolt probe) calls _ownership_guard_repos for its branch consultation. When
# _ownership_guard_repos was defined ~900 lines further down (after _filter_built
# AND after the top-level _pilot_emit_dispatchable call), that first invocation hit
# "_ownership_guard_repos: command not found" — silently, since _pilot_emit_dispatchable's
# whole body is `{ ... } 2>/dev/null`. Effect: the branch-existence built-check
# silently no-op'd for the painel "Aprovadas" preview queue only (confirmed by the
# real Tier1/Tier2 dispatch logic, which calls _filter_built again later in the file
# after the def, being unaffected). This assertion pins the definition BEFORE both
# points that must be able to see it, so the ordering can never silently regress.
GA2WCZ6_DEF_LINE="$(grep -n '^_ownership_guard_repos()' "$DISPATCHER" | head -1 | cut -d: -f1)"
GA2WCZ6_FILTERBUILT_LINE="$(grep -n '^_filter_built()' "$DISPATCHER" | head -1 | cut -d: -f1)"
GA2WCZ6_EMIT_CALL_LINE="$(grep -n '^_pilot_emit_dispatchable$' "$DISPATCHER" | head -1 | cut -d: -f1)"
if [ -n "$GA2WCZ6_DEF_LINE" ] && [ -n "$GA2WCZ6_FILTERBUILT_LINE" ] && [ -n "$GA2WCZ6_EMIT_CALL_LINE" ] \
   && [ "$GA2WCZ6_DEF_LINE" -lt "$GA2WCZ6_FILTERBUILT_LINE" ] && [ "$GA2WCZ6_DEF_LINE" -lt "$GA2WCZ6_EMIT_CALL_LINE" ]; then
  ok "ga-2wcz6: _ownership_guard_repos (L$GA2WCZ6_DEF_LINE) is defined before _filter_built (L$GA2WCZ6_FILTERBUILT_LINE) and before the unconditional top-level _pilot_emit_dispatchable call (L$GA2WCZ6_EMIT_CALL_LINE)"
else
  bad "ga-2wcz6 REGRESSION: _ownership_guard_repos def (L${GA2WCZ6_DEF_LINE:-?}) is not safely before _filter_built (L${GA2WCZ6_FILTERBUILT_LINE:-?}) and/or the top-level _pilot_emit_dispatchable call (L${GA2WCZ6_EMIT_CALL_LINE:-?}) — reintroduces the painel built-check silent no-op"
fi

# ── Scenario ga-pp00f: hex-native WA work dispatches DIRECTLY to a crew, never
# enters the wa-worker pool — even when the owner is busy ────────────────────
# Bug ga-pp00f (Mayor decision, 2026-08-12): Hex-notebook-native work produces
# no git diff, so a wa-worker pool slot can NEVER complete it — the worker
# tries, discovers there is nothing to push/gate, refuses
# (pool:refused:hex-native-no-git-diff / pilot:refused-reason:hex-native-*),
# Pilot re-dispatches the same bead next sweep, and it refuses again. Measured
# across the bead corpus at filing time: 12 wa-* beads hit this label family
# historically, 4 still open (one, wa-nr5b1, a P1 data-correctness bug stuck in
# the loop for its 2nd time). Same "domain structurally pool-incompatible"
# shape as ga-uvfs6/warming (Scenario 17g/17h) — a hex domain is added to
# bead_domain/rig_domain_owner/rig_domain_requires_persistent_owner so
# hex-native WA beads dispatch DIRECTLY to batista-wa (the crew already
# absorbing this work manually per the bead's own diagnosis), bypassing
# wa-worker pool rotation entirely, exactly like warming→oracle-wa.
#
# ONE DELIBERATE DIVERGENCE from the warming precedent, found while tracing
# pick_pool_builder: warming's rig_domain_exclude entry (digo-wa mila-wa
# peter-wa thies-wa — NAMED crew) does not intersect rig_to_builders' actual
# WA pool (wa-worker-1..4, per pilot-rewire) and is therefore INERT — when
# oracle-wa is busy, a warming bead silently falls through to
# pick_pool_builder and CAN land on a wa-worker-N slot (untested by 17g/17h,
# which only exercise the idle-owner path). For hex that fallback would
# reproduce the exact reclaim-loop bug this fix exists to close, so hex's
# rig_domain_exclude is populated with the actual pool-slot names
# ("wa-worker-1 wa-worker-2 wa-worker-3 wa-worker-4") — the form
# pick_pool_builder's exclude-match genuinely consumes today — so a busy
# batista-wa DEFERS the bead to the next sweep instead of leaking it into the
# pool. Scenario ga-pp00f-c below is the busy-owner case; nothing in the
# existing Scenario 17 suite exercises it for warming (noted, not fixed here —
# out of scope for this lane:small change).
HEX_BUG='[{"id":"tt-wahex","title":"celula Hex dedup: normaliza data sem format=mixed","priority":1,"issue_type":"bug","description":"a celula de notebook Hex que decide qual proprietario fica usa pd.to_datetime(errors=coerce) sem format=mixed","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:04Z","metadata":{"story.rig":"whatsapp_automation"}}]'

# ga-nqjgf0: the structural-owner pick now needs POSITIVE evidence that the owner has a live
# session (it used to dispatch to a crew with no session at all — wa-3fx45f → batista-wa, with
# the roster never consulted). "Idle owner" below therefore means an owner that is IN the roster.
# Rosters mirror `gc session list --json` (named crew: name == alias == agent_name, suffixed session_name).
_bwa_sess() { # $1=state  $2=closed(true|false)
  printf '{"id":"ga-wisp-bwa1","name":"batista-wa","alias":"batista-wa","session_name":"batista-wa-gawispbwa1","agent_name":"batista-wa","template":"batista-wa","state":"%s","closed":%s}' "$1" "$2"
}
_other_sess='{"id":"ga-wisp-t1","name":"thies-wa","alias":"thies-wa","session_name":"thies-wa-gawispt1","agent_name":"thies-wa","template":"thies-wa","state":"active","closed":false}'
SESS_BWA_ACTIVE="{\"sessions\":[$(_bwa_sess active false),$_other_sess]}"
SESS_BWA_ASLEEP="{\"sessions\":[$(_bwa_sess asleep false),$_other_sess]}"
SESS_BWA_CLOSED="{\"sessions\":[$(_bwa_sess asleep true),$_other_sess]}"
SESS_NO_BWA="{\"sessions\":[$_other_sess]}"

echo "Scenario ga-pp00f-a: hex-native WA bug dispatches DIRECTLY to batista-wa (idle owner), bypassing the wa-worker pool"
LOG_PP00F_A="$(run_capacity 10 "[]" 1 "$HEX_BUG" "$SESS_BWA_ACTIVE")"
HEX_BUILDER_A="$(builder_for_domain "$LOG_PP00F_A" hex)"
if [ "$HEX_BUILDER_A" = "batista-wa" ]; then
  ok "hex-native bug dispatched DIRECTLY to batista-wa (structural owner, ga-pp00f fix)"
elif echo "$HEX_BUILDER_A" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  bad "REGRESSION (ga-pp00f): hex-native bug went to the generic wa-worker pool ($HEX_BUILDER_A) — reproduces the reclaim-loop this fix exists to close"
else
  bad "hex-native bug routed unexpectedly (got: '${HEX_BUILDER_A:-none}')"
fi
if echo "$LOG_PP00F_A" | grep "gc.routed_to=wa-worker" >/dev/null; then
  bad "REGRESSION (ga-pp00f): hex-native bug still stamped gc.routed_to=wa-worker despite direct batista-wa dispatch"
else
  ok "hex-native bug did NOT receive gc.routed_to=wa-worker stamp (named-crew path used instead)"
fi

echo "Scenario ga-pp00f-b (control): benign 'hex' color mention does NOT misclassify as the hex domain (regex not over-broad)"
HEX_COLOR_BUG='[{"id":"tt-wahexcolor","title":"muda a cor do botao pra #FF5733 (hex) no painel","priority":0,"issue_type":"bug","description":"fixture body — context for veto test; a cosmetic color-code tweak, no other signal intended","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:05Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG_PP00F_B="$(run_capacity 10 "[]" 1 "$HEX_COLOR_BUG")"
if echo "$LOG_PP00F_B" | grep "Builder target:.*domain=hex" >/dev/null; then
  bad "REGRESSION (ga-pp00f): a bare 'hex' color-code mention misclassified as the hex domain (regex too broad)"
else
  ok "bare 'hex' color-code mention did NOT trigger the hex domain (compound-phrase regex holds)"
fi
HEXCOLOR_BUILDER="$(builders_of "$LOG_PP00F_B")"
if echo "$HEXCOLOR_BUILDER" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "hex-color bug still dispatched to a normal wa-worker slot ($HEXCOLOR_BUILDER) — unaffected by the hex domain fix"
else
  bad "hex-color bug did not dispatch to a wa-worker slot as expected (got: '${HEXCOLOR_BUILDER:-none}')"
fi

echo "Scenario ga-pp00f-c: hex-native WA bug with a BUSY batista-wa DEFERS — does NOT leak into the wa-worker pool"
# Reuses the exact busy-crew fixture shape from Scenario 15c/15f (live in-flight
# work + a matching session + sling-map entry) to make batista-wa busy, then
# confirms the hex bug is NOT among this sweep's dispatched builders — proving
# hex's rig_domain_exclude (pool-slot names) actually blocks the fallback
# pick_pool_builder path, unlike warming's inert named-crew exclude (see header
# comment above).
NOW_ISO_PP00F="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
INFLIGHT_PP00F_C="[{\"id\":\"if-batista\",\"labels\":[\"story:in-flight\",\"lane:small\"],\"updated_at\":\"$NOW_ISO_PP00F\",\"metadata\":{\"pilot.sling_bead\":\"tt-sling-batista\"}}]"
SESSIONS_PP00F_C='{"sessions":[{"session_name":"batista-wa","closed":false}]}'
SLINGMAP_PP00F_C='{"tt-sling-batista":"batista-wa"}'
LOG_PP00F_C="$(run_capacity 10 "$INFLIGHT_PP00F_C" 1 "$HEX_BUG" "$SESSIONS_PP00F_C" "$SLINGMAP_PP00F_C")"
if echo "$LOG_PP00F_C" | grep "Busy builders (live in-flight): batista-wa" >/dev/null; then
  ok "busy-builder set computed with batista-wa busy (fixture wired correctly)"
else
  bad "did not compute batista-wa as busy — fixture not wired as intended, the result below is not trustworthy"
fi
HEXBUILDER_C="$(builders_of "$LOG_PP00F_C")"
if echo "$HEXBUILDER_C" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  bad "REGRESSION (ga-pp00f): hex-native bug leaked into the wa-worker pool ($HEXBUILDER_C) when batista-wa was busy — reproduces the reclaim loop on a timing window"
elif [ -z "$HEXBUILDER_C" ]; then
  ok "hex-native bug correctly DEFERRED (no dispatch) while batista-wa is busy — never touches the wa-worker pool"
else
  bad "hex-native bug went to an unexpected target while batista-wa was busy: '$HEXBUILDER_C'"
fi
if echo "$LOG_PP00F_C" | grep "deferring tt-wahex to next sweep" >/dev/null; then
  ok "defer is logged explicitly (domain-excluded from the fallback pool, not a silent drop)"
else
  bad "no explicit defer log line found for tt-wahex — investigate before trusting the outcome above"
fi

echo "Scenario ga-pp00f-d (control): a non-hex WA bug in the SAME sweep as a busy-owner hex bug still dispatches normally"
TWO_BUGS_PP00F="[$(echo "$HEX_BUG" | jq -c '.[0]'),$(echo "$WA_ONE_BUG" | jq -c '.[0]')]"
LOG_PP00F_D="$(run_capacity 10 "$INFLIGHT_PP00F_C" 1 "$TWO_BUGS_PP00F" "$SESSIONS_PP00F_C" "$SLINGMAP_PP00F_C")"
NONHEX_BUILDER_D="$(echo "$LOG_PP00F_D" | grep 'Builder target:' | grep -v 'domain=hex' | sed -E 's/.*Builder target: ([^ ]+).*/\1/' | head -1)"
if echo "$NONHEX_BUILDER_D" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  ok "non-hex WA bug still dispatched to a wa-worker slot ($NONHEX_BUILDER_D) in the same sweep — hex exclusion is domain-scoped, not sweep-wide"
else
  bad "non-hex WA bug did not dispatch as expected (got: '${NONHEX_BUILDER_D:-none}') — hex fix may be over-broad"
fi

echo "Scenario ga-pp00f-e: drift-guard — the hex domain map is wired into the live dispatcher"
if grep -qE 'whatsapp_automation/hex\|wa/hex\)[[:space:]]*echo "batista-wa"' "$DISPATCHER"; then
  ok "hex domain prefers batista-wa (rig_domain_owner)"
else
  bad "hex domain does not map to batista-wa in rig_domain_owner as expected"
fi
if grep -qE 'whatsapp_automation/hex\|wa/hex\)[[:space:]]*return 0' "$DISPATCHER"; then
  ok "hex domain is marked as requiring a persistent owner (structurally pool-incompatible)"
else
  bad "hex domain is not marked as requiring a persistent owner in rig_domain_requires_persistent_owner"
fi
if grep -qE 'whatsapp_automation/hex\|wa/hex\)[[:space:]]*echo "wa-worker' "$DISPATCHER"; then
  ok "hex domain excludes the wa-worker pool slots themselves (the busy-owner leak fix)"
else
  bad "hex domain does not exclude the wa-worker pool slots in rig_domain_exclude"
fi
# Control: re-assert warming (Scenario 17g's own fixture/result) is unaffected by
# the hex addition — the new case must not widen or shadow the existing one.
if [ "$WARM_BUILDER" = "oracle-wa" ]; then
  ok "ga-pp00f control: warming (Scenario 17g fixture) still dispatches to oracle-wa, unaffected by the hex addition"
else
  bad "ga-pp00f REGRESSION: warming routing changed after adding the hex domain (got: '${WARM_BUILDER:-none}')"
fi

# ── Scenario ga-wnojmm-hex: hex-native WA bug with its structural owner
# SUSPENDED (not just busy) must still never leak into the wa-worker pool
# (ga-pp00f-c already proves that for the transient-busy case), but — unlike
# busy, which resolves on its own — a suspended owner never comes back
# without a human action, so the OLD behaviour (Scenario ga-pp00f-c's plain
# "deferring ... to next sweep" log line, no bead-visible label, no
# escalation) means this bead holds mute and unbounded, forever. Route it
# through the same shared hold/escalate counter every other stuck-dispatch
# site already uses (ga-2n7xw), scoped to domain=hex ONLY — warming is
# deliberately excluded (Regra No 4: no behaviour change there without an
# explicit Athos citation, since it touches a real device) and is proven
# unaffected by the control scenario below.
echo "Scenario ga-wnojmm-hex-a: hex-native WA bug with SUSPENDED batista-wa → still never dispatched, but now VISIBLY held (1/3)"
LOG_WNOJMM_HEX_A="$(PILOT_SUSPENDED_CREWS_OVERRIDE="batista-wa" run_capacity 10 "[]" 1 "$HEX_BUG")"
HEXBUILDER_WNOJMM_A="$(builders_of "$LOG_WNOJMM_HEX_A")"
if echo "$HEXBUILDER_WNOJMM_A" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  bad "REGRESSION (ga-pp00f): hex-native bug leaked into the wa-worker pool ($HEXBUILDER_WNOJMM_A) once batista-wa was suspended"
elif [ -n "$HEXBUILDER_WNOJMM_A" ]; then
  bad "hex-native bug with suspended owner routed unexpectedly (got: '$HEXBUILDER_WNOJMM_A')"
else
  ok "hex-native bug with suspended batista-wa correctly never dispatched (structural pool-exclusion still holds)"
fi
if echo "$LOG_WNOJMM_HEX_A" | grep -F "WOULD stamp pilot:held-count:ga-wnojmm-hex:1 on tt-wahex (hold 1/3)" >/dev/null; then
  ok "ga-wnojmm: suspended-owner hex bead now stamps a VISIBLE hold counter (was: silent 'deferring' log only, no bead-visible trace)"
else
  bad "ga-wnojmm REGRESSION: suspended-owner hex bead did not stamp a hold counter — still silent/invisible (log: $LOG_WNOJMM_HEX_A)"
fi
if echo "$LOG_WNOJMM_HEX_A" | grep -i "SUSPENDED" >/dev/null; then
  ok "the hold reason names the real cause (owner suspended, not a generic unmapped-domain hold)"
else
  bad "hold reason does not mention SUSPENDED — can't distinguish this from an unrelated hold"
fi

echo "Scenario ga-wnojmm-hex-b: SAME suspended-owner hex bug, prior hold count=2 → ESCALATES on the 3rd sweep, never loops silently forever"
HEX_BUG_HELD2='[{"id":"tt-wahex","title":"celula Hex dedup: normaliza data sem format=mixed","priority":1,"issue_type":"bug","description":"a celula de notebook Hex que decide qual proprietario fica usa pd.to_datetime(errors=coerce) sem format=mixed","status":"open","labels":["pilot:held-count:ga-wnojmm-hex:2"],"assignee":null,"created_at":"2026-06-01T00:00:04Z","metadata":{"story.rig":"whatsapp_automation"}}]'
LOG_WNOJMM_HEX_B="$(PILOT_SUSPENDED_CREWS_OVERRIDE="batista-wa" run_capacity 10 "[]" 1 "$HEX_BUG_HELD2")"
if echo "$LOG_WNOJMM_HEX_B" | grep -F "WOULD ESCALATE tt-wahex (ga-wnojmm-hex, hold 3/3) to Mayor" >/dev/null; then
  ok "ga-wnojmm: 3rd consecutive hold on a suspended hex owner ESCALATES to the Mayor instead of holding a 4th time — the 'adiam pra sempre' bug is closed"
else
  bad "ga-wnojmm REGRESSION: 3rd hold on suspended hex owner did not escalate (log: $LOG_WNOJMM_HEX_B)"
fi

echo "Scenario ga-wnojmm-hex-c (control, Regra No 4): warming with its owner SUSPENDED is UNCHANGED — no new hold-count stamp, no escalation, no pool leak"
LOG_WNOJMM_WARM_CTL="$(PILOT_SUSPENDED_CREWS_OVERRIDE="oracle-wa" run_capacity 10 "[]" 1 "$WARM_BUG")"
WARMBUILDER_CTL="$(builders_of "$LOG_WNOJMM_WARM_CTL")"
if echo "$WARMBUILDER_CTL" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  bad "REGRESSION: warming leaked into the wa-worker pool once oracle-wa was suspended — Regra No 4 requires NO behaviour change here without an explicit Athos decision"
elif [ -n "$WARMBUILDER_CTL" ]; then
  bad "warming with suspended owner routed unexpectedly (got: '$WARMBUILDER_CTL')"
else
  ok "warming with suspended oracle-wa still never dispatched (unchanged)"
fi
if echo "$LOG_WNOJMM_WARM_CTL" | grep -F "pilot:held-count:ga-wnojmm-hex" >/dev/null; then
  bad "REGRESSION (Regra No 4 violation): warming picked up the NEW hex-only visible-hold treatment — this story deliberately scopes it to domain=hex only"
else
  ok "warming correctly did NOT receive the new visible-hold treatment (scoped to hex only, per Regra No 4 — warming stays exactly as it was)"
fi

# ── Scenario ga-nqjgf0: the structural-owner pick requires a LIVE owner session ────────────
# 2026-10-06 wa-3fx45f (hex) was dispatched to batista-wa — a crew with NO session at all
# (suspended / never started) — and then looped: 46wq5 re-admitted it ("assignee não é dono
# ativo"), htjni refused it (external-claim:batista-wa@in_progress), the nudge never landed
# ("Could not nudge batista-wa"). ga-uvfs6's pick tested "suspended / busy / at-cap / human-engaged"
# but never "does the owner exist right now". Three states, like every other probe in here:
#   live (active or asleep — the REUSE path wakes an asleep crew, gt-4st3n)  → dispatch;
#   none (trusted roster, no non-closed session for the owner)               → defer + VISIBLE hold;
#   unknown (roster unreadable/empty)                                        → defer, NO hold stamp
#       ("não consegui saber" never picks the crew, but never escalates on a flaky read either).
# Scoped to domain=hex like ga-wnojmm's visible hold (Regra No 4: warming is not touched here).
echo "Scenario ga-nqjgf0-a: hex bug, owner batista-wa has NO session (trusted roster) → NOT dispatched, NOT leaked to the pool, VISIBLY held"
LOG_NQJ_A="$(run_capacity 10 "[]" 1 "$HEX_BUG" "$SESS_NO_BWA")"
NQJ_A_BUILDER="$(builders_of "$LOG_NQJ_A")"
if [ "$NQJ_A_BUILDER" = "batista-wa" ]; then
  bad "ga-nqjgf0 REGRESSION: hex bug dispatched to batista-wa although the roster has no session for it — the wa-3fx45f loop is back"
elif echo "$NQJ_A_BUILDER" | grep -E '^wa-worker-[0-9]+$' >/dev/null; then
  bad "ga-nqjgf0: hex bug leaked into the wa-worker pool ($NQJ_A_BUILDER) — pool is structurally incompatible with hex (ga-pp00f)"
elif [ -n "$NQJ_A_BUILDER" ]; then
  bad "ga-nqjgf0: hex bug routed unexpectedly with no owner session (got: '$NQJ_A_BUILDER')"
else
  ok "ga-nqjgf0: owner with no live session is not picked — hex bug deferred (no dispatch, no pool leak)"
fi
if echo "$LOG_NQJ_A" | grep -F "WOULD stamp pilot:held-count:ga-wnojmm-hex:1 on tt-wahex (hold 1/3)" >/dev/null; then
  ok "ga-nqjgf0: the no-session defer stamps the shared VISIBLE hold counter (never a mute retry-forever)"
else
  bad "ga-nqjgf0: no-session defer left no visible hold on the bead (log: $(echo "$LOG_NQJ_A" | grep -iE 'tt-wahex|batista' | tr '\n' '|' | cut -c1-500))"
fi
if echo "$LOG_NQJ_A" | grep -F "has NO live session" >/dev/null; then
  ok "ga-nqjgf0: the log names the reason (owner has no live session)"
else
  bad "ga-nqjgf0: the defer does not say WHY (owner has no live session) — indistinguishable from a busy-owner defer"
fi

echo "Scenario ga-nqjgf0-b: owner session ASLEEP → counts as live (REUSE wakes it, gt-4st3n) → dispatches to batista-wa"
LOG_NQJ_B="$(run_capacity 10 "[]" 1 "$HEX_BUG" "$SESS_BWA_ASLEEP")"
NQJ_B_BUILDER="$(builders_of "$LOG_NQJ_B")"
[ "$NQJ_B_BUILDER" = "batista-wa" ] \
  && ok "ga-nqjgf0: asleep (wakeable) owner session is live — hex bug dispatched to batista-wa" \
  || bad "ga-nqjgf0: asleep owner session wrongly treated as no session (got: '${NQJ_B_BUILDER:-none}') — a quiet crew would never get hex work"

echo "Scenario ga-nqjgf0-c: only a CLOSED owner session in the roster → same as no session → deferred + held"
LOG_NQJ_C="$(run_capacity 10 "[]" 1 "$HEX_BUG" "$SESS_BWA_CLOSED")"
NQJ_C_BUILDER="$(builders_of "$LOG_NQJ_C")"
if [ -z "$NQJ_C_BUILDER" ] && echo "$LOG_NQJ_C" | grep -F "WOULD stamp pilot:held-count:ga-wnojmm-hex:1 on tt-wahex" >/dev/null; then
  ok "ga-nqjgf0: a closed session is not a live owner — deferred and visibly held"
else
  bad "ga-nqjgf0: closed owner session treated as live (builder: '${NQJ_C_BUILDER:-none}')"
fi

echo "Scenario ga-nqjgf0-d: roster UNREADABLE (empty read) → 'não consegui saber' never picks the crew, and does NOT stamp a hold"
LOG_NQJ_D="$(run_capacity 10 "[]" 1 "$HEX_BUG")"
NQJ_D_BUILDER="$(builders_of "$LOG_NQJ_D")"
if [ -n "$NQJ_D_BUILDER" ]; then
  bad "ga-nqjgf0: hex bug picked a crew ('$NQJ_D_BUILDER') on a roster that could not be read — can't-know must not choose the owner"
else
  ok "ga-nqjgf0: unreadable roster → owner not picked, bug not dispatched anywhere"
fi
if echo "$LOG_NQJ_D" | grep -F "pilot:held-count:ga-wnojmm-hex" >/dev/null; then
  bad "ga-nqjgf0: a flaky roster read stamped the visible hold/escalation counter — would escalate to the Mayor on a transient"
else
  ok "ga-nqjgf0: unreadable roster does not feed the hold/escalate counter (transient, retried next sweep)"
fi
if echo "$LOG_NQJ_D" | grep -F "tt-wahex" | grep -F "roster unreadable" >/dev/null; then
  ok "ga-nqjgf0: the unreadable-roster defer is logged with its reason"
else
  bad "ga-nqjgf0: the unreadable-roster defer is silent (log: $(echo "$LOG_NQJ_D" | grep -iE 'tt-wahex|batista' | tr '\n' '|' | cut -c1-400))"
fi

echo "Scenario ga-nqjgf0-e (control, Regra No 4): warming's owner pick is NOT changed by this fix — oracle-wa with no roster entry still dispatches exactly as before"
LOG_NQJ_E="$(run_capacity 10 "[]" 1 "$WARM_BUG" "$SESS_NO_BWA")"
NQJ_E_BUILDER="$(builders_of "$LOG_NQJ_E")"
[ "$NQJ_E_BUILDER" = "oracle-wa" ] \
  && ok "ga-nqjgf0 control: warming still dispatches to oracle-wa regardless of roster (behaviour unchanged; any warming change needs an explicit Athos decision)" \
  || bad "ga-nqjgf0 control: warming routing changed (got: '${NQJ_E_BUILDER:-none}') — Regra No 4: no behaviour change there without an explicit Athos citation"

# ── Scenario 26: ga-m2gqb RAM-pressure back-off (deferred remainder of ga-7xne1) ──
# The mini froze 2026-07-27 (13 jetsam kills) when heavy evals + agent-pool load
# converged. ram-pressure-monitor.sh (separate ~/.gastown repo) now durably
# records its decided level; this gate PAUSES the whole sweep (mirrors the
# quota gate's shape, Scenario 14) when that level reads WARN or EMERGENCY.
echo "Scenario 26a: _pilot_ram_pressure_blocks — pure decision function"
_RPB_FN="$(awk '/^_pilot_ram_pressure_blocks\(\)/{s=1} s{print} s&&/^}$/{exit}' "$DISPATCHER")"
_RPB_LVL="$(mktemp /tmp/pilot-ram-level-selftest.XXXXXX)"
_rpb() { # $1=level $2=age_offset_secs (0=now, N=N seconds in the past) $3=file_exists(1/0,default1) $4=override(default "")
  ( eval "$_RPB_FN"
    PILOT_RAM_MAX_AGE_SECS=7200
    PILOT_RAM_PRESSURE_OVERRIDE="${4:-}"
    if [ "${3:-1}" = "0" ]; then
      rm -f "$_RPB_LVL"
    else
      printf '%s\n%s\n' "$1" "$(( $(date +%s) - ${2:-0} ))" > "$_RPB_LVL"
    fi
    PILOT_RAM_LEVEL_FILE="$_RPB_LVL" _pilot_ram_pressure_blocks
  )
}
[ "$(_rpb OK 0)" = "0" ]        && ok "level=OK → does not block" || bad "level=OK should not block"
[ "$(_rpb WARN 0)" = "1" ]      && ok "level=WARN → blocks (AC: 'aviso ou emergência' get the same response)" || bad "level=WARN should block"
[ "$(_rpb EMERGENCY 0)" = "1" ] && ok "level=EMERGENCY → blocks" || bad "level=EMERGENCY should block"
[ "$(_rpb WARN 0 0)" = "0" ]    && ok "missing level file → fail-OPEN (does not block dispatch)" || bad "missing file should fail-open, not block"
[ "$(_rpb WARN 10000)" = "0" ]  && ok "stale reading (10000s > 7200s max age) → fail-OPEN" || bad "stale reading should fail-open, not block"
_rpb_corrupt() { ( eval "$_RPB_FN"; PILOT_RAM_MAX_AGE_SECS=7200; PILOT_RAM_PRESSURE_OVERRIDE=""; printf 'WARN\nnot-a-number\n' > "$_RPB_LVL"; PILOT_RAM_LEVEL_FILE="$_RPB_LVL" _pilot_ram_pressure_blocks ); }
[ "$(_rpb_corrupt)" = "0" ]     && ok "corrupt timestamp → fail-OPEN (does not block)" || bad "corrupt timestamp should fail-open, not block"
[ "$(_rpb OK 0 1 EMERGENCY)" = "1" ] && ok "override seam forces block regardless of actual file state (test-only seam)" || bad "override seam not honored"

echo "Scenario 26a-2: _pilot_ram_pressure_unreadable — visibility for the fail-open path (self-audit: 'couldn't tell' must not look like 'confirmed clear'; ga-cgls6: ABSENT must not look like STALE/CORRUPT either — same shape ga-w8kbf fixed for quiet-hours)"
_RPU_FN="$(awk '/^_pilot_ram_pressure_unreadable\(\)/{s=1} s{print} s&&/^}$/{exit}' "$DISPATCHER")"
_rpu() { ( eval "$_RPU_FN"; PILOT_RAM_MAX_AGE_SECS=7200; PILOT_RAM_PRESSURE_OVERRIDE=""
  if [ "${2:-1}" = "0" ]; then rm -f "$_RPB_LVL"
  else printf '%s\n%s\n' "$1" "$(( $(date +%s) - ${3:-0} ))" > "$_RPB_LVL"; fi
  PILOT_RAM_LEVEL_FILE="$_RPB_LVL" _pilot_ram_pressure_unreadable ); }
_rpu_corrupt() { ( eval "$_RPU_FN"; PILOT_RAM_MAX_AGE_SECS=7200; PILOT_RAM_PRESSURE_OVERRIDE=""; printf 'WARN\nnot-a-number\n' > "$_RPB_LVL"; PILOT_RAM_LEVEL_FILE="$_RPB_LVL" _pilot_ram_pressure_unreadable ); }
[ "$(_rpu OK 1 0)" = "0" ]     && ok "confirmed OK reading → NOT unreadable (0)" || bad "confirmed OK should not read as unreadable"
[ "$(_rpu WARN 1 0)" = "0" ]   && ok "confirmed WARN reading → NOT unreadable (this is the blocking case, orthogonal to readability)" || bad "confirmed WARN should not read as unreadable"
[ "$(_rpu "" 0)" = "0" ]       && ok "ga-cgls6: missing file → NOT unreadable (0) — absent-by-design must not look like a broken reading (was '1' before this fix)" || bad "ga-cgls6 REGRESSION: missing file should not read as unreadable"
[ "$(_rpu WARN 1 10000)" = "1" ] && ok "stale reading → unreadable (1), must stay VISIBLE — ga-cgls6's fix must not blind this genuine anomaly" || bad "stale reading should read as unreadable"
[ "$(_rpu_corrupt)" = "1" ]    && ok "corrupt (non-numeric) timestamp → unreadable (1), must stay VISIBLE — ga-cgls6's fix must not blind this genuine anomaly" || bad "corrupt timestamp should read as unreadable"
ABSENT_RPU="$(_rpu "" 0)"
STALE_RPU="$(_rpu WARN 1 10000)"
if [ "$ABSENT_RPU" != "$STALE_RPU" ]; then
  ok "ga-cgls6: absent ('$ABSENT_RPU') and stale ('$STALE_RPU') produce DIFFERENT outputs — this is the exact bug ga-cgls6 fixes"
else
  bad "ga-cgls6 REGRESSION: absent and stale collapsed to the SAME output ('$ABSENT_RPU')"
fi

echo "Scenario 26a-3: ga-00qma2 — the SHIPPED DEFAULT PILOT_RAM_MAX_AGE_SECS must make a 59min-old reading STALE, not authoritative (monitor now runs every 600s; a reading this old predates ~6 sampling cycles)"
# Unlike 26a/26a-2 above (which hardcode PILOT_RAM_MAX_AGE_SECS=7200 to test
# the DECISION functions in isolation), this scenario extracts the dispatcher's
# own top-level default-assignment line and evals it with the var unset, so it
# exercises whatever value actually ships — the exact thing ga-00qma2's AC3
# asks to prove was broken (a 59min/3540s-old reading was silently treated as
# fresh because 3540 < the old 7200s bound).
_RPB_DEFAULT_LINE="$(grep -E '^PILOT_RAM_MAX_AGE_SECS=' "$DISPATCHER")"
[ -n "$_RPB_DEFAULT_LINE" ] || bad "ga-00qma2 setup: could not find PILOT_RAM_MAX_AGE_SECS default line in $DISPATCHER"
_rpb_shipped_default() { # $1=level $2=age_offset_secs — level+unreadable using the file's own default, not a test literal
  ( unset PILOT_RAM_MAX_AGE_SECS
    eval "$_RPB_DEFAULT_LINE"
    eval "$_RPB_FN"
    eval "$_RPU_FN"
    PILOT_RAM_PRESSURE_OVERRIDE=""
    printf '%s\n%s\n' "$1" "$(( $(date +%s) - ${2:-0} ))" > "$_RPB_LVL"
    PILOT_RAM_LEVEL_FILE="$_RPB_LVL" _pilot_ram_pressure_blocks
    printf ' '
    PILOT_RAM_LEVEL_FILE="$_RPB_LVL" _pilot_ram_pressure_unreadable
  )
}
_R59=$(_rpb_shipped_default WARN 3540)
[ "$_R59" = "0 1" ] && ok "shipped default: a 59min-old WARN reading reads as STALE (blocks='0' fail-open, unreadable='1' visible) — got '$_R59'" || bad "ga-00qma2 REGRESSION: shipped default still treats a 59min-old WARN reading as fresh (want blocks='0' unreadable='1', got '$_R59')"
_O59=$(_rpb_shipped_default OK 3540)
[ "$_O59" = "0 1" ] && ok "shipped default: a 59min-old OK reading is flagged unreadable ('couldn't tell' must stay visible even when the last-known level was calm) — got '$_O59'" || bad "ga-00qma2 REGRESSION: shipped default silently trusts a 59min-old OK reading as current (want blocks='0' unreadable='1', got '$_O59')"
rm -f "$_RPB_LVL"

echo "Scenario 26b-d: RAM-pressure back-off wired into the REAL sweep (DRY_RUN, SHIMBIN)"
run_ram() { # $1=PILOT_RAM_PRESSURE_OVERRIDE
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    DRY_RUN=1 \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 \
    PILOT_DOLT_CPU_OVERRIDE=10 \
    PILOT_RAM_PRESSURE_OVERRIDE="$1" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    FAKE_BLOCKED_IDS="" \
    FAKE_BUGS_JSON='[{"id":"tt-ram","title":"ram fixture bug","priority":0,"issue_type":"bug","description":"fixture body — context for veto test","status":"open","labels":[],"assignee":null,"created_at":"2026-06-01T00:00:00Z","metadata":{}}]' \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario 26b: RAM WARN → PAUSE sweep, dispatch nothing"
LOG26B="$(run_ram WARN)"
if echo "$LOG26B" | grep "PAUSING all dispatch" >/dev/null; then
  ok "RAM-WARN sweep logs the pause"
else
  bad "RAM-WARN sweep did NOT pause (expected 'PAUSING all dispatch')"
fi
if echo "$LOG26B" | grep "dispatched=0 (paused: pressão de RAM WARN)" >/dev/null; then
  ok "sweep-complete line reports dispatched=0 (paused, level=WARN)"
else
  bad "sweep-complete did not report the RAM-paused state — got: $LOG26B"
fi
if echo "$LOG26B" | grep -E "pegou uma história|gc sling|story:in-flight" >/dev/null; then
  bad "REGRESSION: dispatched/slung a builder despite RAM WARN pressure"
else
  ok "no builder dispatched under RAM WARN (AC: nenhum agente novo começa)"
fi

echo "Scenario 26c: RAM EMERGENCY → PAUSE sweep too (AC: 'aviso ou emergência' — same response, not a differentiated throttle)"
LOG26C="$(run_ram EMERGENCY)"
if echo "$LOG26C" | grep "dispatched=0 (paused: pressão de RAM EMERGENCY)" >/dev/null; then
  ok "RAM-EMERGENCY sweep also pauses identically to WARN"
else
  bad "RAM-EMERGENCY sweep did not pause — got: $LOG26C"
fi

echo "Scenario 26d: RAM confirmed OK → no pause, sweep proceeds normally"
LOG26D="$(run_ram OK)"
if echo "$LOG26D" | grep "PAUSING all dispatch" >/dev/null; then
  bad "REGRESSION: paused the sweep when RAM pressure was clear"
else
  ok "RAM-clear sweep does not pause on the RAM gate (proceeds to dispatch logic)"
fi

echo "Scenario 26e: drift-guard — the RAM back-off is wired into the live sweep"
_ram_has() { if grep -qE "$2" "$1"; then ok "$3"; else bad "$3 — pattern not found: $2"; fi; }
_ram_has "$DISPATCHER" '_pilot_ram_pressure_blocks\(\)' "RAM-pressure probe helper is defined"
_ram_has "$DISPATCHER" '_pilot_ram_pressure_level\(\)'  "RAM-pressure level accessor is defined"
_ram_has "$DISPATCHER" '_pilot_ram_pressure_unreadable\(\)' "RAM-pressure unreadable accessor (fail-open visibility) is defined"
_ram_has "$DISPATCHER" 'signal UNREADABLE'              "fail-open path logs visibly instead of collapsing silently into 'confirmed clear'"
_ram_has "$DISPATCHER" 'PILOT_RAM_PRESSURE_OVERRIDE'    "RAM-pressure override seam wired"
_ram_has "$DISPATCHER" 'paused: pressão de RAM'         "RAM pause gate present in the sweep-complete log line"
_ram_has "$DISPATCHER" 'ram-pressure-monitor\.level'    "RAM-pressure gate reads the monitor's own level-file path convention"
if grep -qE '\[ -f "\$PILOT_RAM_LEVEL_FILE" \] \|\| \{ printf .0.; return 0; \}' "$DISPATCHER"; then
  ok "RAM-pressure probe fail-opens when the level file is absent"
else
  bad "RAM-pressure probe missing the fail-open guard (absent file must not block dispatch)"
fi
# ga-cgls6: scoped to the FULL "RAM-pressure signal UNREADABLE (missing/..."
# prefix, not a bare "UNREADABLE (missing/stale/corrupt" suffix match — a
# loose match here is exactly what let ga-w8kbf's own fix-commit `sed` reword
# this UNRELATED line by accident (caught by gate review, reverted in
# 996129930). Never loosen this back to a bare suffix match.
if grep -q "RAM-pressure signal UNREADABLE (missing/stale/corrupt" "$DISPATCHER"; then
  bad "ga-cgls6 REGRESSION: RAM-pressure log line still claims 'missing' is a possible UNREADABLE cause (absent can no longer be the cause once this fires)"
else
  ok "ga-cgls6: RAM-pressure log wording corrected (no 'missing' claim on its own line)"
fi

# ── Scenario ga-nxj7kc: dispatch template's "Claim your work" assign must match
# bd heartbeat's default actor ───────────────────────────────────────────────
# Bug ga-nxj7kc: both DISPATCH_TASK heredocs' "## Claim your work (do this
# first)" section ran `bd assign "$STORY_ID" "$GC_ALIAS"` (the dispatched
# dog's STABLE pool-slot name, e.g. "gastown.dog-1"). mol-do-work.toml's own
# next step calls bare `bd heartbeat {{issue}}` with no --actor, which
# resolves its actor from $BEADS_ACTOR (bd's own default chain, per `bd
# --help`) — in this city, $BEADS_ACTOR is the per-incarnation session name
# (e.g. "dog-ga5esp5s"), a DIFFERENT string than $GC_ALIAS for every pool
# worker (dog/wa-worker/ps-worker). bd's actor-vs-assignee check is a plain
# string compare, so it refused every dispatched dog's first heartbeat with
# "issue already claimed by <alias>" even though it was genuinely the same
# session — silently breaking the lease refresh mol-do-work.toml itself
# calls non-fatal-but-load-bearing (weakens inflight-reclaim-guard staleness
# detection across every dispatch). Fix: assign via
# "${BEADS_ACTOR:-$GC_ALIAS}" instead — matches what bd heartbeat will
# resolve to whenever $BEADS_ACTOR is set (the normal case, confirmed live:
# gc bd update --claim already assigns via this same identity), falling back
# to the old $GC_ALIAS-only behavior only if $BEADS_ACTOR is somehow unset.
#
# A bare grep for "GC_ALIAS" would stay green even if only one of the two
# DISPATCH_TASK sites (bug-tier, feature-tier) were fixed — count exact
# occurrences of both the retired buggy pattern and the fixed pattern, the
# same dual-count style already used above for $LIVE_VERIFY_SECTION.
BUGGY_ASSIGN_COUNT=$(grep -cF 'assign "$STORY_ID" "\$GC_ALIAS"' "$DISPATCHER")
if [ "$BUGGY_ASSIGN_COUNT" -eq 0 ]; then
  ok "ga-nxj7kc: no DISPATCH_TASK site assigns via bare \$GC_ALIAS (would desync from bd heartbeat's \$BEADS_ACTOR default)"
else
  bad "ga-nxj7kc: REGRESSION — $BUGGY_ASSIGN_COUNT DISPATCH_TASK site(s) still assign via bare \$GC_ALIAS — every dispatched dog's first heartbeat will be refused"
fi

FIXED_ASSIGN_COUNT=$(grep -cF 'assign "$STORY_ID" "\${BEADS_ACTOR:-\$GC_ALIAS}"' "$DISPATCHER")
if [ "$FIXED_ASSIGN_COUNT" -eq 2 ]; then
  ok "ga-nxj7kc: both DISPATCH_TASK 'Claim your work' sites (bug-tier + feature-tier) assign via \${BEADS_ACTOR:-\$GC_ALIAS} — matches bd heartbeat's own actor default"
else
  bad "ga-nxj7kc: expected 2 sites assigning via \${BEADS_ACTOR:-\$GC_ALIAS} (bug-tier + feature-tier), found $FIXED_ASSIGN_COUNT — one DISPATCH_TASK template may be missing the fix"
fi

# ── Scenario ga-gdy2kk: dispatch template's "Claim your work" status-set must
# use a real per-issue setter, not the database-wide dashboard verb ───────────
# Bug ga-gdy2kk: both DISPATCH_TASK heredocs' "## Claim your work (do this
# first)" section ran `bd status in_progress "$STORY_ID"` as their second
# line. `bd status` (no subcommand args consumed) is bd's DATABASE-WIDE
# DASHBOARD verb — it prints total/open/in-progress/closed counts across the
# whole store and silently IGNORES trailing "in_progress <id>" arguments; it
# is not a per-issue status setter. A builder who follows this documented "do
# this first" step literally ends up with the story bead ASSIGNED but still
# status=open, never transitioning to in_progress. The correct form already
# exists elsewhere in this file, in the routed-pool dispatch path: `bd update
# <id> --status in_progress -q`.
#
# Same dual-count style as the ga-nxj7kc scenario immediately above (same two
# DISPATCH_TASK sites) — a bare grep for "status in_progress" would stay
# green even if only one of the two sites were fixed, or even on the WHOLLY
# UNFIXED file, since "status in_progress" is a substring of the fix too.
BUGGY_STATUS_COUNT=$(grep -cF 'bd -C "$STORY_BEAD_CITY" status in_progress "$STORY_ID"' "$DISPATCHER")
if [ "$BUGGY_STATUS_COUNT" -eq 0 ]; then
  ok "ga-gdy2kk: no DISPATCH_TASK site uses the broken 'bd status in_progress <id>' dashboard-verb no-op"
else
  bad "ga-gdy2kk: REGRESSION — $BUGGY_STATUS_COUNT DISPATCH_TASK site(s) still use 'bd status in_progress <id>' (silent no-op — the story bead never reaches in_progress)"
fi

FIXED_STATUS_COUNT=$(grep -cF 'bd -C "$STORY_BEAD_CITY" update "$STORY_ID" --status in_progress -q' "$DISPATCHER")
if [ "$FIXED_STATUS_COUNT" -eq 2 ]; then
  ok "ga-gdy2kk: both DISPATCH_TASK 'Claim your work' sites (bug-tier + feature-tier) set status via 'update ... --status in_progress -q'"
else
  bad "ga-gdy2kk: expected 2 sites setting status via 'update ... --status in_progress -q', found $FIXED_STATUS_COUNT — one DISPATCH_TASK template may be missing the fix"
fi

# ── Scenario ga-ycsl9: beads-repo dispatch brief must instruct the builder to
# label the story bead story:awaiting-external-merge (+ --external-ref) in
# the SAME step as commenting the PR URL ────────────────────────────────────
# Bug ga-ycsl9 (4th recurrence: ga-ahnxx, ga-hqchm, dc-6jaq, ga-9sghx): the
# beads-repo IS_BEADS_REPO_FIX override (DOCTRINE_BLOCK + DISPATCH_STEP5 —
# consumed via variable substitution by BOTH the bug-tier and feature-tier
# DISPATCH_TASK heredocs, same single-definition shape as the ga-nxj7kc/
# ga-gdy2kk scenarios above) told the builder to comment the PR URL and leave
# $STORY_ID open, but never to apply story:awaiting-external-merge or set
# --external-ref — the one marker GAP-3 (quality-gate-guard.sh Step 0c.3,
# ga-jto05) depends on to recognize "already delivered, awaiting upstream
# review" instead of re-dispatching it as untouched work. Without it, GAP-2's
# generic branch-not-found check misdiagnoses the still-open bead, Pilot
# escalates to gate:needs-human, gate-auto-unblock's R1 rule strips the gate
# labels as an orphan stall, and pilot-missing-route-watchdog re-arms the
# bead for dispatch — a fresh builder then re-claims already-finished,
# already CI-green work.
#
# Fixed-string match (not a regex) against the literal command text the
# builder is told to run — since DOCTRINE_BLOCK and DISPATCH_STEP5 are each
# assigned exactly once and consumed by both DISPATCH_TASK sites, the fixed
# instruction text must appear exactly twice in the file (once per variable),
# not zero (missing) and not four (duplicated into each heredoc site
# directly, which would defeat the single-definition discipline this file
# already enforces for $_PILOT_ENGINE_REBUILD_RE and friends).
echo "Scenario ga-ycsl9: beads-repo dispatch brief applies story:awaiting-external-merge + --external-ref"

LABEL_STEP_LITERAL='bd -C \"$STORY_BEAD_CITY\" update \"$STORY_ID\" --add-label story:awaiting-external-merge --external-ref \"<PR URL>\" -q'
LABEL_STEP_COUNT=$(grep -cF "$LABEL_STEP_LITERAL" "$DISPATCHER")
if [ "$LABEL_STEP_COUNT" -eq 2 ]; then
  ok "ga-ycsl9: beads-repo DOCTRINE_BLOCK and DISPATCH_STEP5 both carry the label+external-ref command exactly once each"
else
  bad "ga-ycsl9: REGRESSION — expected the label+external-ref command in exactly 2 places (DOCTRINE_BLOCK + DISPATCH_STEP5), found $LABEL_STEP_COUNT"
fi

grep -qF 'Comment the PR URL on $STORY_ID, then run: bd -C \"$STORY_BEAD_CITY\" update \"$STORY_ID\" --add-label story:awaiting-external-merge' "$DISPATCHER" \
  && ok "ga-ycsl9: DISPATCH_STEP5 keeps the PR-URL comment step and chains the label step onto the SAME numbered step (a builder cannot do one without seeing the other)" \
  || bad "ga-ycsl9: DISPATCH_STEP5's beads-repo branch text changed shape — expected the PR-URL-comment instruction immediately followed by the label instruction in the same step"

# Regression guard: the label instruction must be scoped to the beads-repo
# branch only — it must NOT leak into the normal (gate-done) DISPATCH_STEP5
# default assigned just above this override (`DISPATCH_STEP5="5. Commit,
# push, then run /gate-done."` — a normal rig fix must never be told to
# hand-label story:awaiting-external-merge, that would starve it of a real
# gate review).
NORMAL_STEP5_LITERAL='DISPATCH_STEP5="5. Commit, push, then run /gate-done."'
grep -qF "$NORMAL_STEP5_LITERAL" "$DISPATCHER" \
  && ok "ga-ycsl9: the normal (non-beads-repo) DISPATCH_STEP5 default is untouched — label instruction stays scoped to the beads-repo branch" \
  || bad "ga-ycsl9: REGRESSION — the normal DISPATCH_STEP5 default text changed; verify the label instruction did not leak into the non-beads-repo path"

# ── Scenario ga-3hhnyn: lanes-full backoff log separates waiting from eligible ─
# Bug: the backoff log unconditionally said "both lanes full — none can
# dispatch this sweep", blaming lane capacity even when every waiting
# story:approved bead was independently vetoed (pilot:no-auto-dispatch,
# blocked-on:*, waiting-on:*, next-action:*) and would not have dispatched
# with any number of free slots. Measured live: 8 waiting, 0 eligible, logged
# as a lane-capacity problem.
TIER2_ALL_VETOED='[
  {"id":"tt-lf-blocked","title":"blocked-on veto fixture","priority":1,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:approved","blocked-on:tt-other"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-lf-noauto","title":"pilot:no-auto-dispatch veto fixture","priority":1,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:approved","pilot:no-auto-dispatch"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}},
  {"id":"tt-lf-waiting","title":"waiting-on veto fixture","priority":1,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:approved","waiting-on:pr-9999"],"assignee":null,"created_at":"2026-06-01T00:00:03Z","metadata":{}}
]'

echo "Scenario ga-3hhnyn-a: both lanes full + ALL waiting approved beads vetoed -> log says 0 eligible, does not blame lane capacity"
LOGLFA="$(run_lanefull "$TIER2_ALL_VETOED")"
if echo "$LOGLFA" | grep "Dispatch queue: 3 story:approved waiting (HQ), 0 eligible" >/dev/null; then
  ok "ga-3hhnyn: log reports 3 waiting / 0 eligible when every waiting bead carries a veto label"
else
  bad "ga-3hhnyn: log did NOT report the waiting/eligible split (expected 'Dispatch queue: 3 story:approved waiting (HQ), 0 eligible')"
fi
if echo "$LOGLFA" | grep "none can dispatch this sweep" >/dev/null; then
  bad "ga-3hhnyn: REGRESSION — log still blames lane capacity ('none can dispatch this sweep') when 0 beads were actually eligible"
else
  ok "ga-3hhnyn: log does NOT blame lane capacity when nothing was eligible anyway"
fi
if echo "$LOGLFA" | grep "not lane capacity" >/dev/null; then
  ok "ga-3hhnyn: log honestly states lane occupancy is not the blocker"
else
  bad "ga-3hhnyn: log missing the 'not lane capacity' honesty clause"
fi
if echo "$LOGLFA" | grep "Both lanes full (small=0/0 unclassified_lane=0, big=0/0). Pilot backing off." >/dev/null; then
  ok "ga-3hhnyn: factual slot-occupancy line still prints (informational, not framed as the cause)"
else
  bad "ga-3hhnyn: factual slot-occupancy line missing when all waiting beads were vetoed"
fi

# ── Scenario ga-3hhnyn-b: no over-correction — a genuinely eligible bead still
# gets the lane-capacity attribution when lanes really are the blocker.
TIER2_ONE_ELIGIBLE='[
  {"id":"tt-lf-blocked","title":"blocked-on veto fixture","priority":1,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:approved","blocked-on:tt-other"],"assignee":null,"created_at":"2026-06-01T00:00:01Z","metadata":{}},
  {"id":"tt-lf-clean","title":"no veto - genuinely eligible fixture","priority":1,"issue_type":"feature","description":"fixture body — context for veto test","status":"open","labels":["story:approved"],"assignee":null,"created_at":"2026-06-01T00:00:02Z","metadata":{}}
]'

echo "Scenario ga-3hhnyn-b: both lanes full + at least one ELIGIBLE waiting bead -> log still attributes non-dispatch to lane capacity"
LOGLFB="$(run_lanefull "$TIER2_ONE_ELIGIBLE")"
if echo "$LOGLFB" | grep "Dispatch queue: 2 story:approved waiting, 1 eligible (HQ; both lanes full — none can dispatch this sweep)" >/dev/null; then
  ok "ga-3hhnyn: log reports 2 waiting / 1 eligible AND still attributes non-dispatch to full lanes (true positive preserved)"
else
  bad "ga-3hhnyn: log did not preserve the lane-capacity attribution when a bead WAS actually eligible"
fi
if echo "$LOGLFB" | grep "Both lanes full (small=0/0 unclassified_lane=0, big=0/0). Pilot backing off." >/dev/null; then
  ok "ga-3hhnyn: slot-occupancy line still prints when lane capacity IS the real blocker"
else
  bad "ga-3hhnyn: slot-occupancy line missing/changed when lane capacity IS the real blocker"
fi

# ── Scenario ga-3hhnyn-c: the story:approved query itself FAILS (root-class:
# error-vs-empty) — must report "unknown", never collapse into "0 eligible"
# (which would falsely assert every waiting bead is vetoed) or a specific
# eligible count derived from an empty fallback.
echo "Scenario ga-3hhnyn-c: story:approved query FAILS -> log says counts are unknown, never '0 eligible' or a lane-capacity verdict"
LOGLFC="$(run_lanefull "[]" "1")"
if echo "$LOGLFC" | grep "UNKNOWN this sweep" >/dev/null; then
  ok "ga-3hhnyn: a failed story:approved query is reported as unknown, not silently zero"
else
  bad "ga-3hhnyn: REGRESSION — a failed story:approved query did not produce the 'UNKNOWN this sweep' line"
fi
if echo "$LOGLFC" | grep -E "0 eligible|eligible \(HQ; both lanes full" >/dev/null; then
  bad "ga-3hhnyn: REGRESSION — a failed query was reported as a concrete eligible count (error collapsed into empty)"
else
  ok "ga-3hhnyn: a failed query is NOT reported as any concrete eligible count"
fi

# ── Scenario ga-d3ryi7k: a lane that could not be MEASURED is not a lane that is FULL ─
# 23/11: a decoy Dolt made the rig stores answer "database not found"; the story:in-flight count failed; the Pilot logged "Both lanes full ... backing off"
# and left before the node pass for ~12 h. The mini keeps 0 slots (ga-1fssl); what changes is the wording and, with PILOT_NODE_FIRST=on outside DRY_RUN, the
# node pass (proved on the extracted function and call site in pilot-dispatcher.lanes-unmeasured.selftest.sh). Here: the REAL dispatcher, DRY_RUN=1, bd failing.
echo "Scenario ga-d3ryi7k-a: the story:in-flight count FAILS -> the log says the lanes were NOT MEASURED, never 'Both lanes full'"
LOGUM="$(run_lanefull "$TIER2_ONE_ELIGIBLE" "0" "1")"
if echo "$LOGUM" | grep "story:in-flight query failed for HQ" >/dev/null; then
  ok "ga-d3ryi7k: the ga-1fssl warning for the failed count is still there (the mini's fail-safe is untouched)"
else
  bad "ga-d3ryi7k: the failed story:in-flight count was not reported (the fixture did not reach the Step-1 fetch?)"
fi
if echo "$LOGUM" | grep "ga-d3ryi7k: faixas NÃO MEDIDAS" >/dev/null && echo "$LOGUM" | grep "Lanes NOT MEASURED" >/dev/null; then
  ok "ga-d3ryi7k: the log says the lanes were NOT MEASURED, in the function's line and in the back-off line"
else
  bad "ga-d3ryi7k: a failed in-flight count did not produce the 'NÃO MEDIDAS' / 'Lanes NOT MEASURED' lines"
fi
if echo "$LOGUM" | grep "a leitura do próprio HQ falhou" >/dev/null; then
  ok "ga-d3ryi7k: when the HQ's own count fails the back-off says so (the HQ Dolt is not answering; nothing to continue on)"
else
  bad "ga-d3ryi7k: an HQ whose own count failed was not named as the reason to back off"
fi
if echo "$LOGUM" | grep "Both lanes full" >/dev/null; then
  bad "ga-d3ryi7k: REGRESSION — an UNREAD lane was logged as 'Both lanes full' (the defect of 23/11)"
else
  ok "ga-d3ryi7k: an unread lane is never logged as 'Both lanes full'"
fi
if echo "$LOGUM" | grep "lanes NOT MEASURED this sweep — none can dispatch)" >/dev/null && ! echo "$LOGUM" | grep "both lanes full — none can dispatch" >/dev/null; then
  ok "ga-d3ryi7k: the 'Dispatch queue' line stops blaming lane capacity when the lanes were not measured"
else
  bad "ga-d3ryi7k: the 'Dispatch queue' line still blames lane capacity for lanes nobody measured"
fi
if echo "$LOGUM" | grep -E "unbound variable|syntax error|command not found" >/dev/null; then
  bad "ga-d3ryi7k: the real dispatcher printed a shell error on the unmeasured path: $(echo "$LOGUM" | grep -E 'unbound variable|syntax error|command not found' | head -2)"
else
  ok "ga-d3ryi7k: no shell error (unbound variable / syntax / missing command) on the unmeasured path of the real script"
fi
if [ ! -e "$FIXCITY/.gc/pilot-lanes-unmeasured.count" ]; then
  ok "ga-d3ryi7k: DRY_RUN wrote no alarm counter (a dry sweep makes zero state changes)"
else
  bad "ga-d3ryi7k: DRY_RUN wrote the alarm counter $FIXCITY/.gc/pilot-lanes-unmeasured.count"
fi

echo "Scenario ga-d3ryi7k-c: only a RIG's in-flight count fails (the HQ answers, as on 23/11) -> NOT MEASURED, and the HQ is not blamed"
mkdir -p "$FIXCITY/rig-unmeasured"
LOGUR="$(run_lanefull "$TIER2_ONE_ELIGIBLE" "0" "rig" "{\"schema_version\":\"1\",\"ok\":true,\"rigs\":[{\"name\":\"rigx\",\"path\":\"$FIXCITY/rig-unmeasured\",\"hq\":false}]}" "$FIXCITY/rig-unmeasured")"
if echo "$LOGUR" | grep "story:in-flight query failed for rig db $FIXCITY/rig-unmeasured" >/dev/null && ! echo "$LOGUR" | grep "story:in-flight query failed for HQ" >/dev/null; then
  ok "ga-d3ryi7k: the failed rig count is reported for the RIG, and the HQ count is not reported as failed"
else
  bad "ga-d3ryi7k: the rig-only failure was not isolated to the rig (fixture or wiring): $(echo "$LOGUR" | grep 'story:in-flight query failed' | head -2)"
fi
if echo "$LOGUR" | grep "faixas NÃO MEDIDAS" >/dev/null && ! echo "$LOGUR" | grep "Both lanes full" >/dev/null; then
  ok "ga-d3ryi7k: a rig that could not be counted makes the lanes NOT MEASURED, never 'Both lanes full'"
else
  bad "ga-d3ryi7k: the rig-only failure did not produce NÃO MEDIDAS (or produced 'Both lanes full')"
fi
if echo "$LOGUR" | grep "sem passada do nó para rodar" >/dev/null && ! echo "$LOGUR" | grep "a leitura do próprio HQ falhou" >/dev/null; then
  ok "ga-d3ryi7k: the HQ is NOT blamed when only a rig failed (the reason is the DRY_RUN of the fixture, not an HQ that did not answer)"
else
  bad "ga-d3ryi7k: a rig-only failure was blamed on the HQ (the rig failure tainted the HQ flag?)"
fi

echo "Scenario ga-d3ryi7k-b: the count is READ and the lanes are full -> 'Both lanes full', unchanged, and no 'NOT MEASURED' anywhere"
LOGM="$(run_lanefull "$TIER2_ONE_ELIGIBLE" "0" "0")"
if echo "$LOGM" | grep -F "Both lanes full (small=0/0 unclassified_lane=0, big=0/0). Pilot backing off." >/dev/null && ! echo "$LOGM" | grep -E "NÃO MEDIDAS|NOT MEASURED" >/dev/null; then
  ok "ga-d3ryi7k: a read-and-full lane keeps the original 'Both lanes full' line and never says NOT MEASURED"
else
  bad "ga-d3ryi7k: the read-and-full case changed (missing 'Both lanes full', or it says NOT MEASURED)"
fi

# ── Scenario ga-swnsg3: pool top-up now ALSO runs when Step 1 backs off with
# both lanes full, not just on the (already-covered, TOPUP-6) zero-candidates
# exit. Bug: the "Both lanes full ... backing off" branch (Step 1) did `exit
# 0` before Step 2d was even reached, so a freed wa-worker/ps-worker slot
# idled until the ~45min never-started recovery whenever the Pilot's 4
# dispatch lanes (3 small + 1 big) — which exceed the wa-worker pool cap of 2
# by design — filled with dispatched-but-workerless beads. Measured live:
# wa-v5ya9 (P1) starved 181min this way. run_lanefull_topup combines
# run_lanefull's MAX_SMALL=0/MAX_BIG=0 fixture (forces the lanes-full branch)
# with run_topup_scenario's topup seam (drives the top-up decision), so the
# SAME sweep exercises both halves of the bug at once.
#   $1=PILOT_TEST_WA_WORKER_LIVE_COUNT  $2=PILOT_TEST_WA_WORKER_TOPUP_PENDING
#   $3=DRY_RUN (default 0)              $4=PILOT_DOLT_LATENCY_OVERRIDE_MS (default 100=healthy)
#   $5=PILOT_WA_WORKER_MAX (default 4)
run_lanefull_topup() {
  : > "$FIXCITY/.gc/logs/pilot-dispatcher.log"
  rm -f "$FIXCITY/.gc/pilot-dispatcher.jsonl"
  reset_state
  env -i \
    DRAIN_WINDOW_OVERRIDE="OPEN" \
    PATH="$SHIMBIN:/usr/bin:/bin:/usr/local/bin" \
    HOME="$HOME" \
    PILOT_RAM_LEVEL_FILE="/nonexistent-hermetic-ram-level-for-tests" \
    DISK_FREE_OVERRIDE_MB="${PILOT_TEST_DISK_FREE_MB:-100000}" \
    DRY_RUN="${3:-0}" \
    PILOT_CITY_OVERRIDE="$FIXCITY" \
    PILOT_TEST_STATE="$STATE" \
    PILOT_DISPATCHABLE_FILE="$FIXCITY/.gc/pilot-dispatchable.json" \
    MAX_SMALL=0 \
    MAX_BIG=0 \
    FAKE_TIER2_JSON="[]" \
    FAKE_TIER2_QUERY_FAIL="0" \
    FAKE_BLOCKED_IDS="" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS="${4:-100}" \
    PILOT_WA_WORKER_MAX="${5:-4}" \
    PILOT_TEST_WA_WORKER_LIVE_COUNT="${1:-0}" \
    GC_VARIABLE_SESSION_COUNT_OVERRIDE="${1:-0}" \
    PILOT_TEST_WA_WORKER_TOPUP_PENDING="${2:-}" \
    bash "$DISPATCHER" >/dev/null 2>&1 || true
  cat "$FIXCITY/.gc/logs/pilot-dispatcher.log"
}

echo "Scenario ga-swnsg3-a: both lanes full + wa-worker below cap + a pending routed-unassigned bead -> top-up STILL spawns (the exact incident: top-up used to be unreachable once lanes filled)"
LOG_SW_A="$(run_lanefull_topup "1" "wa-pending-sw-a" "0" "100" "2")"
if echo "$LOG_SW_A" | grep "Both lanes full (small=0/0 unclassified_lane=0, big=0/0). Pilot backing off." >/dev/null; then
  ok "ga-swnsg3: fixture genuinely forces the lanes-full backoff branch (precondition confirmed, not assumed)"
else
  bad "ga-swnsg3: fixture did NOT reach the lanes-full backoff branch — scenario proves nothing"
fi
if echo "$LOG_SW_A" | grep "ga-93yxc: pool top-up — wa-worker has free capacity (live=1 < 2) and wa-pending-sw-a is routed+unassigned with no worker from a prior sweep — spawning." >/dev/null; then
  ok "ga-swnsg3: pool top-up spawns for a routed-unassigned bead EVEN WHEN both lanes are full (fix present)"
else
  bad "ga-swnsg3: REGRESSION — pool top-up did not spawn when lanes were full (the exact incident: a freed builder slot would idle until the ~45min never-started recovery)"
fi

echo "Scenario ga-swnsg3-b: both lanes full + wa-worker AT cap -> top-up still does NOT spawn (cap respected even on the lanes-full path)"
LOG_SW_B="$(run_lanefull_topup "2" "wa-pending-sw-b" "0" "100" "2")"
if echo "$LOG_SW_B" | grep "wa-pending-sw-b" >/dev/null; then
  bad "ga-swnsg3: REGRESSION — top-up spawned (or queried) despite live=2 >= max=2 while lanes were full — cap not respected"
else
  ok "ga-swnsg3: top-up correctly skips when the pool is already at cap, even on the lanes-full path"
fi

echo "Scenario ga-swnsg3-c: both lanes full + DRY_RUN=1 -> top-up logs the WOULD-decision only, no real-spawn claim"
LOG_SW_C="$(run_lanefull_topup "1" "wa-pending-sw-c" "1" "100" "2")"
if echo "$LOG_SW_C" | grep "DRY_RUN=1 — WOULD: pool top-up spawn wa-worker for wa-pending-sw-c" >/dev/null; then
  ok "ga-swnsg3: DRY_RUN=1 still emits the WOULD-log on the lanes-full path"
else
  bad "ga-swnsg3: DRY_RUN=1 did NOT log the top-up decision on the lanes-full path"
fi
if echo "$LOG_SW_C" | grep "pool top-up — wa-worker session spawned for wa-pending-sw-c" >/dev/null; then
  bad "ga-swnsg3: REGRESSION — DRY_RUN=1 claims a real spawn happened on the lanes-full path"
else
  ok "ga-swnsg3: DRY_RUN=1 makes no real-spawn claim on the lanes-full path"
fi

echo "Scenario ga-swnsg3-d: both lanes full + Dolt SATURATED at sweep start -> top-up backs off too (the ACEITE ressalva: top-up must not add load to a hot Dolt)"
LOG_SW_D="$(run_lanefull_topup "1" "wa-pending-sw-d" "0" "3000" "2")"
if echo "$LOG_SW_D" | grep "Both lanes full (small=0/0 unclassified_lane=0, big=0/0). Pilot backing off." >/dev/null; then
  ok "ga-swnsg3: fixture still reaches the lanes-full backoff branch with Dolt saturated"
else
  bad "ga-swnsg3: fixture did NOT reach the lanes-full backoff branch — scenario proves nothing"
fi
if echo "$LOG_SW_D" | grep "ga-swnsg3: pool top-up — Dolt saturated at sweep start, skipping wa-worker top-up" >/dev/null; then
  ok "ga-swnsg3: top-up correctly backs off when Dolt is saturated, even on the lanes-full path"
else
  bad "ga-swnsg3: REGRESSION — top-up did not report backing off for a saturated Dolt"
fi
if echo "$LOG_SW_D" | grep "wa-pending-sw-d" >/dev/null; then
  bad "ga-swnsg3: REGRESSION — top-up considered/spawned a pending bead despite Dolt being saturated"
else
  ok "ga-swnsg3: top-up never even queries the pending bead while Dolt is saturated"
fi

echo "Scenario ga-swnsg3-e: structural — top-up call sites appear BEFORE the 'Both lanes full' backoff exit (TOPUP-6 already proved 'before the zero-candidates exit'; this proves the OTHER early-exit that ga-swnsg3 is actually about)"
_swnsg3_topup_vs_lanefull="$(awk '/^_pilot_pool_topup "wa-worker"/{f=1} f{print} /Pilot backing off\./{if(f)exit}' "$DISPATCHER")"
if printf '%s' "$_swnsg3_topup_vs_lanefull" | grep "Pilot backing off" >/dev/null; then
  ok "ga-swnsg3: top-up call sites appear BEFORE the both-lanes-full backoff exit — a freed pool slot fills even while lanes stay saturated"
else
  bad "ga-swnsg3: REGRESSION — top-up call sites do NOT precede the both-lanes-full backoff exit (a freed slot would idle until the ~45min never-started recovery again)"
fi

# ── ga-a9zz5y: bead_domain / bead_content_rig classify accented words the
# same under LC_ALL=C and UTF-8 ─────────────────────────────────────────────
# bead_domain (hex/real-estate checks) and bead_content_rig (property_scrapers
# check) wrote accented letters as bracket classes ([ée], [áa], [óo], [íi]).
# grep matches a bracket per BYTE, so under LC_ALL=C/POSIX — the locale of the
# com.gascity.pilot launchd job, whose plist sets no LANG/LC_* (measured) — a
# UTF-8 letter is two loose bytes and the bracket never matches it. Same
# defect ga-671p6g fixed in escalation-router.sh's mirror of these functions.
# Measured against the base (pre-fix) bead_domain/bead_content_rig: "célula
# hex" (no "notebook") classified domain="" instead of "hex", "proprietário do
# imóvel" classified domain="" instead of "real-estate", and "proprietário do
# imóvel, cartório, matrícula" classified content_rig="" instead of
# "property_scrapers" — all three under LC_ALL=C only; the identical fixture
# passed under UTF-8, so the same bug hid depending on who ran the selftest.
echo ""
echo "── ga-a9zz5y: bead_domain / bead_content_rig — same answer under C and UTF-8 ──"
_BD_FN_A9ZZ5Y="$(awk '/^bead_domain\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_BCR_FN_A9ZZ5Y="$(awk '/^bead_content_rig\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
_dom_a9zz5y() { ( eval "$_BD_FN_A9ZZ5Y"; bead_domain "$1" ); }
_bcr_a9zz5y() { ( eval "$_BCR_FN_A9ZZ5Y"; bead_content_rig "$1" ); }
dom_loc_eq() {   # dom_loc_eq <label> <bead-json> <want>
  local label="$1" bead="$2" want="$3" got_c got_u
  got_c=$(LC_ALL=C _dom_a9zz5y "$bead")
  got_u=$(LC_ALL=en_US.UTF-8 _dom_a9zz5y "$bead")
  if [ "$got_c" = "$want" ] && [ "$got_u" = "$want" ]; then ok "$label [C | UTF-8] = $want"
  else bad "$label [C | UTF-8] = '$got_c' | '$got_u' (want $want)"; fi
}
bcr_loc_eq() {   # bcr_loc_eq <label> <bead-json> <want>
  local label="$1" bead="$2" want="$3" got_c got_u
  got_c=$(LC_ALL=C _bcr_a9zz5y "$bead")
  got_u=$(LC_ALL=en_US.UTF-8 _bcr_a9zz5y "$bead")
  if [ "$got_c" = "$want" ] && [ "$got_u" = "$want" ]; then ok "$label [C | UTF-8] = $want"
  else bad "$label [C | UTF-8] = '$got_c' | '$got_u' (want $want)"; fi
}
# Without the UTF-8 locale installed the UTF-8 leg above would silently
# degrade to C and prove nothing, so its absence is a failure, not a skip —
# same guard ga-671p6g's own selftest uses.
_A9ZZ5Y_LOCALES="$(locale -a 2>/dev/null)"; _a9zz5y_loc_rc=$?
if [ "$_a9zz5y_loc_rc" -ne 0 ] || [ -z "$_A9ZZ5Y_LOCALES" ]; then
  bad "locale -a gave no usable list (exit $_a9zz5y_loc_rc) — cannot tell whether the UTF-8 leg below is real"
elif echo "$_A9ZZ5Y_LOCALES" | grep -qx 'en_US.UTF-8'; then ok "en_US.UTF-8 locale installed (UTF-8 leg is real)"
else bad "en_US.UTF-8 locale missing — the UTF-8 leg below would silently run as C"; fi

# Single accented keyword only, no OTHER independently-matching alternative in
# the same regex (e.g. "notebook", or the bare unaccented "cadastr"/"scraper"
# substrings) — these fixtures fail closed if the bracket-class bug regresses,
# instead of passing by accident via a sibling keyword in the same alternation.
dom_loc_eq "bead_domain hex: célula (accented, no 'notebook')"      '{"title":"análise da célula hex"}'                          "hex"
dom_loc_eq "bead_domain real-estate: proprietário do imóvel"       '{"title":"proprietário do imóvel"}'                         "real-estate"
bcr_loc_eq "bead_content_rig property_scrapers: proprietário/imóvel/cartório/matrícula" \
  '{"title":"proprietário do imóvel, cartório, matrícula"}' "property_scrapers"

# ga-a9zz5y: structural guard — no non-ASCII character inside a bracket
# expression in bead_domain/bead_content_rig, so the next accented word added
# in the old style is caught. Mirrors ga-671p6g's own structural guard
# (escalation-router.selftest.sh). Comment lines are dropped (they legitimately
# quote accented words) and the scan runs under LC_ALL=C so a UTF-8 character
# shows up as high bytes. It must not be able to pass without having looked —
# three ways that could happen, each its own failure: the bodies are not
# extractable (a rename would pass vacuously); grep itself errored (exit >1
# leaves stdout empty, which reads as "none found"); or the detector cannot
# flag a known-bad line (positive control — a regex some grep build rejects or
# misreads would go quiet instead of loud).
_A9ZZ5Y_MB_BRACKET_RE='\[[^]]*[^[:print:]][^]]*\]'
_a9zz5y_src="$(printf '%s\n%s\n' "$_BD_FN_A9ZZ5Y" "$_BCR_FN_A9ZZ5Y" | grep -v '^[[:space:]]*#')"
printf '%s\n' 'x[óo]y' | LC_ALL=C grep -qE "$_A9ZZ5Y_MB_BRACKET_RE"; _a9zz5y_mb_ctl_rc=$?
_a9zz5y_mb_brackets="$(printf '%s\n' "$_a9zz5y_src" | LC_ALL=C grep -nE "$_A9ZZ5Y_MB_BRACKET_RE")"; _a9zz5y_mb_rc=$?
if [ -z "$_a9zz5y_src" ]; then
  bad "bead_domain/bead_content_rig body not extractable from $DISPATCHER — the multibyte-bracket guard would pass vacuously"
elif [ "$_a9zz5y_mb_ctl_rc" -ne 0 ]; then
  bad "multibyte-bracket detector cannot flag a known-bad line (grep exit $_a9zz5y_mb_ctl_rc) — the guard would pass without looking"
elif [ "$_a9zz5y_mb_rc" -gt 1 ]; then
  bad "multibyte-bracket scan errored (grep exit $_a9zz5y_mb_rc) — an empty result would have read as 'none found'"
elif [ "$_a9zz5y_mb_rc" -eq 0 ]; then
  bad "bead_domain/bead_content_rig has a non-ASCII char inside a bracket expression (per-byte under LC_ALL=C; write (ó|Ó|o) instead): $(printf '%s' "$_a9zz5y_mb_brackets" | head -2 | cut -c1-110 | tr '\n' ' ')"
else
  ok "bead_domain/bead_content_rig: no non-ASCII char inside a bracket expression"
fi

# ── Verdict ───────────────────────────────────────────────────────────────────
echo ""
# ga-ipk1oz: say how far the simulated clock actually moved. A run with PILOT_SELFTEST_FAKE_AGE set whose clock never engaged
# would otherwise "pass" having aged nothing, and look identical to one that did.
[ "${PILOT_SELFTEST_FAKE_AGE:-0}" -gt 0 ] 2>/dev/null \
  && echo "Simulated clock at end of run: +$(cat "$_ST_SKEW_FILE" 2>/dev/null || echo "?")s (PILOT_SELFTEST_FAKE_AGE=$PILOT_SELFTEST_FAKE_AGE per assertion)"
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && { echo "SELFTEST PASS"; exit 0; }
echo "SELFTEST FAIL"
exit 1
