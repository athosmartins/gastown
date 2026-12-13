#!/usr/bin/env bash
# lifecycle-coherence-janitor.sh — normalize INCOHERENT bead lifecycle state across stores.
#
# Born 2026-06-22: the painel's "Em Execução" column repeatedly showed phantom cards because
# a bead's STATUS and its story:* lifecycle LABEL drifted out of sync, and nothing reconciled
# them. Three recurring incoherences, each user-visible on the Kanban:
#   R1  status=closed   + label story:in-flight  → vestigial: `bd close` does NOT strip the
#       lifecycle label, so a DONE bead keeps story:in-flight and renders in Em Execução.
#   R2  status=blocked  + label story:in-flight  → leak: a blocked/design-first bead carries
#       the execution label and renders as actively executing.
#   R3  status=in_progress + assignee EMPTY      → a released/un-claimed bead whose status was
#       never reset (assignee cleared but status left in_progress) → renders as a live worker
#       with no one building it (the painel keys Em Execução on status=in_progress).
#
# The janitor ONLY touches PROVABLY-incoherent beads (a terminal/blocked status with an
# execution label, or in_progress with NO worker). A genuinely-building bead (in_progress +
# a live assignee) is NEVER touched — that is the Pilot's owner-grace / never-started domain.
# FAIL-OPEN: any bd/jq error skips that bead; the sweep never aborts. Idempotent. Knobs:
# LCJ_STORES, LCJ_DRY_RUN=1 (report only), LCJ_ENABLED=0 (off). Test seam: LCJ_BD.
#
# ga-ibz0 (2026-07-11): R3/R7 additionally exclude any bead with an active/pending gate
# marker (gate-status:ready|dispatching|queued|claimed) — see _gate_active_beads below.
# quality-gate-guard.sh silently detaches a bead's assignee for the FULL gate duration
# (no bd comment), and a marker can sit queued for a long time; without this exclusion R3
# reopens such a bead the instant it crosses the 30min staleness threshold — a SILENT
# status/assignee revert on a bead that is still actively/pending gated (confirmed live on
# wa-bkjy7 2026-07-11, and via quality-gate-guard.log on ga-ibz0's original wa-ntakm/wa-2mxsb).
#
# ga-6plfv/ga-u8e55 (2026-07-18): R4 and R5 were surgically disabled 2026-07-09
# (MAYOR-DISABLED markers) after R4 cleared LIVE builders' assignees (duplicate
# work) and R5 stamped story:done on active, not-actually-done beads. The stated
# re-enable condition was DUAL: (a) wa-muesb merges, AND (b) R4/R5 gain a real
# session-liveness/merge check. The script was reverted 2026-07-17 with (a) true
# but (b) never implemented — R4 ran for a full day clearing live crews' assignees
# every ~15min sweep (102 firings) before this fix landed. Lesson operationalized
# here, not just noted: (b) is now actual code (_provably_dead(), R4's live-assignee
# selftest fixtures below) rather than a bead comment a future re-enable could miss
# — the check IS the precondition, it can't silently regress without failing
# --selftest. R5 gained a narrower, zero-git-risk partial fix (AC3: skip beads
# still carrying gate:failed/gate:needs-fix — the exact wa-g1b58 failure shape);
# full git-ancestry merge verification was assessed and deferred (see follow-up
# bead) because this codebase's rig-repo topology is genuinely inconsistent
# across HQ/whatsapp_automation/property_scrapers (see rig-repo-topology in
# project memory) and a rushed generic implementation risks a NEW false-verdict
# class, not just leaving the known one unfixed.
#
# KNOWN GAP left open by ga-6plfv (AC2, documented per that bug's own "or
# documented" clause rather than built): queued-but-not-yet-started work (the
# 2nd/3rd/4th bead in a crew's queue) has no lifecycle state that survives BOTH
# R4 and inflight-reclaim-guard.py. Without story:in-flight, R4 clears the
# assignee in ~1 sweep (now gated on liveness, but a live crew's QUEUED-not-yet-
# started bead has no in-flight signal to protect it either way). With
# story:in-flight, inflight-reclaim-guard.py's RECLAIM_TTL takes the bead back
# after ~25min of no branch progress. A crew can only "hold" the ONE bead it is
# actively building right now — there is no representable "mine, next in queue"
# state. Fixing this needs coordinated change across this janitor AND
# inflight-reclaim-guard.py AND however Pilot enqueues multi-bead dispatches to
# one crew — out of scope for a single dispatch; a design bead should own it if/
# when queued-dispatch becomes load-bearing.
set -uo pipefail

# ga-3xfndz: captured BEFORE the default-fill below, since after that line
# LCJ_STORES is never empty again — this is the ONLY point in the script
# that can tell "caller passed LCJ_STORES" apart from "using the built-in
# default", which the derivation block further down needs (test seam: an
# explicit LCJ_STORES, from a real env var OR the --selftest block's own
# later reassignment, must always win over dynamic derivation).
_LCJ_STORES_CALLER_SET=0
[ -n "${LCJ_STORES:-}" ] && _LCJ_STORES_CALLER_SET=1

LCJ_STORES="${LCJ_STORES:-/Users/athos/gt/.gascity-gastown-hq /Users/athos/gt/whatsapp_automation /Users/athos/gt/property_scrapers}"
LCJ_DRY_RUN="${LCJ_DRY_RUN:-0}"
LCJ_ENABLED="${LCJ_ENABLED:-1}"
BD="${LCJ_BD:-bd}"
GC="${LCJ_GC:-gc}"
LCJ_GIT="${LCJ_GIT:-git}"
LOG="${LCJ_LOG:-/Users/athos/gt/.gascity-gastown-hq/.gc/logs/lifecycle-coherence-janitor.log}"
LCJ_NOTIFY="${LCJ_NOTIFY:-/Users/athos/.local/bin/notify}"
# ga-hn34 (2026-07-14): cancellation/obsolescence keyword regex tested against a closed
# bead's close_reason by R1/R5 below. Nothing enforces stamping story:cancelled AT
# close-time — there is no dedicated cancel path anywhere; cancellation today is just a
# plain `bd close -r "<prose reason>"`. Without this, a closed bead that still carries an
# active lifecycle label falls through to R1/R5's default of story:done, silently
# converting an intentional cancellation into a fake completion (confirmed live: wa-flba
# + 4 siblings, data-fixed under ga-9pj4). Mirrors LCA_SUPPRESS_RE, added to
# lifecycle-correctness-auditor.sh by that same bug — that fix suppresses a downstream
# FALSE-CLOSE warning; this one fixes the mislabeling at its source instead.
LCJ_CANCEL_RE="${LCJ_CANCEL_RE:-obsolet[oa]|obsolete|cancelad[oa]|cancell?ed|descomission|decommission|discontinu|deprecat}"
# imp10: per-bead lifecycle advisory lock. Any process that will mutate lifecycle labels
# on a specific bead should create $LIFECYCLE_LOCK_DIR/<bead-id> (containing "pid:epoch")
# with a TTL of LIFECYCLE_LOCK_TTL seconds. The janitor skips any bead with a fresh lock,
# preventing concurrent writes from racing. Sweep-level flock prevents concurrent janitor
# sweeps from starting.
LIFECYCLE_LOCK_DIR="${LIFECYCLE_LOCK_DIR:-/tmp/gc-lifecycle-lock}"
LIFECYCLE_LOCK_TTL="${LIFECYCLE_LOCK_TTL:-30}"
LIFECYCLE_SWEEP_LOCK="${LIFECYCLE_LOCK_DIR}/.janitor-sweep.lock"
_bead_locked() {  # bead-id → return 0 if locked (fresh advisory lock exists), 1 otherwise
  local lockfile="$LIFECYCLE_LOCK_DIR/$1"
  [ -f "$lockfile" ] || return 1
  local ts; ts=$(cut -d: -f2 "$lockfile" 2>/dev/null) || return 1
  local now; now=$(date +%s)
  [ "$(( now - ts ))" -lt "$LIFECYCLE_LOCK_TTL" ] && return 0 || return 1
}
ts()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { mkdir -p "$(dirname "$LOG")" 2>/dev/null || true; echo "[$(ts)] $*" >> "$LOG" 2>/dev/null || true; }
notify_fail() { "$LCJ_NOTIFY" -t "Lifecycle Coherence Janitor" -p 4 "🚨 $*" 2>/dev/null || true; }

# ── LCJ_STORES: derived from the live rig list, not hardcoded (ga-3xfndz) ────
# Born 2026-06-22 with 3 stores (HQ/whatsapp_automation/property_scrapers)
# hardcoded and never revisited. `gc rig list` grew to 7 rigs since (lexbh,
# marketing, gastown, deacon added) and this file's default never followed —
# R6's pilot:held-expiry undefer (and R1-R5/R7/R8) silently never reached
# those 4 stores. Confirmed live: lx-fdl sat past its own pilot:held-until
# for 19 days, invisible to `bd ready`, because R6 never walked lexbh.
#
# UNLIKE root-class-count.sh's derivation (which hard-FATALs when `gc rig
# list` fails — correct THERE because a one-shot count silently sampling a
# partial store list is itself the exact bug class that script measures),
# this is a long-running sweep on a 10min timer: aborting because `gc rig
# list` hiccuped would make the janitor LESS reliable, not more. So failure
# here falls back to the static list above (already the value LCJ_STORES
# holds at this point) and logs DEGRADED loudly instead — never fewer
# stores AND silent, never zero, never a hard stop.
#
# `gc rig list` alone can take 8-17s under load (ga-eu2x) — bounded so a
# slow city never blocks a sweep indefinitely.
#
# Test seam (requirement, ga-3xfndz): an LCJ_STORES the caller explicitly
# set — a real env var, OR the --selftest block's own later `LCJ_STORES="$TMP"`
# reassignment — always wins; derivation never runs in that case. Skipped
# entirely under --selftest for a second, independent reason: at the point
# this code runs, GC is still the REAL `gc` binary (the --selftest block
# only swaps GC to its hermetic shim after this point, at run_sweep() call
# time), so running derivation there would shell out to production `gc rig
# list` on every hermetic test run — slow, flaky-if-gc-unavailable, and a
# pointless call since --selftest overrides LCJ_STORES again immediately
# after anyway. See memory hermetic-selftest-cannot-test-the-bootstrap-it-
# stubs: because --selftest skips this block, IT PROVIDES ZERO COVERAGE of
# the derivation logic itself — that gap is closed separately by
# --print-stores below plus the two real-subprocess bootstrap checks inside
# --selftest's own script (search "print-stores" in this file), not by
# adding assertions inside this block.
_lcj_derive_stores() {
  timeout 20 "$GC" rig list --json 2>/dev/null | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
rigs = d if isinstance(d, list) else (d.get("rigs") or [])
out = []
for r in rigs:
    if not isinstance(r, dict):
        continue
    p = (r.get("path") or r.get("work_dir") or "").strip()
    if p and p not in out:
        out.append(p)
if not out:
    sys.exit(1)
print(" ".join(out))
' 2>/dev/null
}
if [ "$_LCJ_STORES_CALLER_SET" != "1" ] && [ "${1:-}" != "--selftest" ]; then
  _lcj_dyn=$(_lcj_derive_stores)
  if [ -n "$_lcj_dyn" ]; then
    LCJ_STORES="$_lcj_dyn"
  else
    log "DEGRADED lcj-stores: 'gc rig list' failed/timed out/returned nothing parseable — using static fallback ($LCJ_STORES). Coverage may be INCOMPLETE (any rig not in this static list, e.g. one added since) until the next successful derivation."
    notify_fail "lifecycle-coherence-janitor: gc rig list falhou/vazio nesta execucao — usando lista estatica de fallback, cobertura pode estar incompleta"
  fi
fi
# Cheap introspection seam for the bootstrap-coverage tests noted above:
# print the REAL, fully-resolved LCJ_STORES and exit — no store is touched,
# no bead is read. Lets a test invoke this script as a genuine subprocess
# (not sourced/stubbed) and assert on the derived list itself.
if [ "${1:-}" = "--print-stores" ]; then
  printf '%s\n' "$LCJ_STORES"
  exit 0
fi

_strip() {  # store id label
  [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would strip $3 from $2"; return 0; }
  "$BD" -C "$1" label remove "$2" "$3" -q >/dev/null 2>&1 || true
}
_strip_checked() {  # store id label — like _strip, but RETURNS bd's verdict (ga-a05uwz)
  # _strip swallows bd errors (`|| true`), so a caller can never tell a strip that landed from
  # one Dolt rejected. R5's ga-a05uwz strip path (_r5_strip_ctx_ready: the closed+story:done
  # and no-merge-proof arms) uses this one, so ITS "stripped" log line is only written when bd
  # accepted the strip and a run of bd failures can stop the batch. Scope, stated plainly: the
  # verified-merged arm and the cancelled arm still use plain _strip and log unconditionally
  # (pre-existing, unchanged here); a rejected strip there is simply retried next sweep.
  [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would strip $3 from $2"; return 0; }
  "$BD" -C "$1" label remove "$2" "$3" -q >/dev/null 2>&1
}
_open() {   # store id
  [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would set $2 status=open"; return 0; }
  "$BD" -C "$1" update "$2" --status open -q >/dev/null 2>&1 || true
}
_add() {    # store id label
  [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would add $3 to $2"; return 0; }
  "$BD" -C "$1" label add "$2" "$3" -q >/dev/null 2>&1 || true
}
_undefer() {  # store id — ga-sfj3i.1: dedicated command, not _open() + manual
  # defer_until clear. `bd defer`/`bd ready --help` confirm bd ready excludes
  # by the STORED status field alone (in_progress/blocked/deferred/hooked) —
  # it never dynamically compares defer_until to now, so a bead a Pilot hold
  # deferred does NOT self-revert once defer_until passes; something must
  # explicitly undefer it. `bd undefer` does the full, correct job in one
  # call: flips status back to open AND clears defer_until to null (verified
  # live, ga-z2tl2) — a raw `_open()` (--status open) would leave a stale
  # past-dated defer_until sitting on the bead.
  [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would undefer $2"; return 0; }
  "$BD" -C "$1" undefer "$2" >/dev/null 2>&1 || true
}
_unassign() {  # store id — clear a stale assignee (R4)
  [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would clear assignee of $2"; return 0; }
  "$BD" -C "$1" update "$2" --assignee "" -q >/dev/null 2>&1 || true
}
_unset_metadata() { # store id key [key2 key3...] — clear routing metadata (R7)
  local store="$1" id="$2"
  shift 2
  local key
  for key in "$@"; do
    [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would unset-metadata $key from $id"; continue; }
    "$BD" -C "$store" update "$id" --unset-metadata "$key" -q >/dev/null 2>&1 || true
  done
}
_close_bead() { # store id notes — close a non-implementable bead's sling/molecule/step (R7)
  [ "$LCJ_DRY_RUN" = "1" ] && { log "  DRY: would close $2 (notes: $3)"; return 0; }
  "$BD" -C "$1" update "$2" --status closed --notes "$3" -q >/dev/null 2>&1 || true
}
_ids() {    # store + list-args → bead ids (one per line), jq-filtered
  "$BD" -C "$1" "${@:2}" --json -n 0 2>/dev/null | jq -r "$JQ" 2>/dev/null
}

# ── Gate-active protection (ga-ibz0 / wa-bkjy7, 2026-07-11) ──────────────────
# quality-gate-guard.sh detaches a bead's assignee the INSTANT /gate-done is
# submitted (Step 5b, ga-e7zk7/gt-gwng6) — silently, no bd comment, status left
# in_progress — on the reasoning that inflight-reclaim-guard.py already excludes
# any gate-active bead from reclaim. True for THAT guard (it queries gate
# markers directly), but R3/R7 below had no equivalent check: a marker can sit
# QUEUED for a long time (quality-gate-guard.sh's own comment: "hours behind
# the single-threaded backlog"), so R3's 30min in_progress-stale-no-assignee
# sweep can fire on a bead that is still actively/pending gated — flipping
# status=open with ZERO comment and ZERO reclaim-count interaction. Confirmed
# LIVE on wa-bkjy7: R3 fired 18:42:28Z, four minutes before the dispatcher even
# claimed the still-queued marker (gate passed clean nine minutes later
# regardless — the danger is the open+unassigned WINDOW, not gate breakage: any
# pool worker/dog querying for ready work during that window sees a false
# vacancy — exactly ga-ibz0's "completed+gated bead → open/assignee:null"
# report, confirmed separately via quality-gate-guard.log on both of its
# original beads, wa-ntakm and wa-2mxsb).
#
# Mirrors inflight-reclaim-guard.py's list_gate_active_source_beads() (ga-cxzby
# "ready" inclusion + ga-lrglm sling back-reference), ported to bash/jq. Gate
# markers always live in the HQ store regardless of which store the source
# bead is native to (mirrors quality-gate-guard.sh's own -C "$GC_CITY" writes).
#
# FAIL-SAFE (deliberately stricter than this file's own FAIL-OPEN mutation
# contract, see file header): a query FAILURE is NOT the same as "zero active
# markers" — conflating them would silently drop gate protection exactly when
# Dolt is under the contention that makes false reclaims most likely (the same
# guard-bug class already fixed twice elsewhere, ga-ap7od/ga-jfo7). On failure
# this returns a sentinel and R3/R7 skip their mutations entirely for the
# sweep rather than proceeding as if nothing were gated.
LCJ_GATE_CITY="${LCJ_GATE_CITY:-/Users/athos/gt/.gascity-gastown-hq}"
_GATE_UNKNOWN_SENTINEL="__GATE_ACTIVE_UNKNOWN__"
_gate_active_beads() {
  local lbl raw ids="" resolved
  for lbl in gate-status:ready gate-status:dispatching gate-status:queued gate-status:claimed; do
    # --include-infra (ga-vm20x, Mayor 07/08): gate markers are born
    # --ephemeral, which bd 1.1.0 classifies INFRA and hides from `bd list`
    # by default. This function's whole job is gate PROTECTION for R3/R7 —
    # without this flag it would silently see zero active markers and let a
    # gated bead's labels get mutated as if nothing were in flight, the
    # exact false-reclaim class the comment above already warns about.
    raw=$("$BD" -C "$LCJ_GATE_CITY" list --include-infra --label type:quality-gate-marker --label "$lbl" --json -n 0 2>/dev/null)
    if [ $? -ne 0 ]; then
      printf '%s' "$_GATE_UNKNOWN_SENTINEL"
      return 0
    fi
    [ -z "$raw" ] && continue
    ids="$ids
$(printf '%s' "$raw" | jq -r '.[]?.labels[]? | select(startswith("source-bead:")) | ltrimstr("source-bead:")' 2>/dev/null)"
  done
  ids=$(printf '%s\n' "$ids" | awk 'NF && !seen[$0]++')
  # ga-lrglm parity: a bug/story dispatched through the standard sling-task
  # wrapper ("fix bug <ID>: ..." / "build story <ID>: ...") has its gate marker
  # keyed on the SLING bead's id, not the original's — resolve the original
  # too. Best-effort: a lookup failure here keeps the directly-active set as-is
  # (never widens the fail-safe contract above — that only applies to the
  # primary marker queries).
  if [ -n "$ids" ]; then
    resolved=$("$BD" -C "$LCJ_GATE_CITY" show $ids --json 2>/dev/null)
    if [ $? -eq 0 ] && [ -n "$resolved" ]; then
      ids="$ids
$(printf '%s' "$resolved" | jq -r '
          (if type=="array" then . else [.] end)[]
          | (.title // "")
          | capture("^(?:fix bug|build story)\\s+(?<sid>\\S+):")? | .sid' 2>/dev/null)"
      ids=$(printf '%s\n' "$ids" | awk 'NF && !seen[$0]++')
    fi
  fi
  printf ' %s ' "$(printf '%s' "$ids" | tr '\n' ' ')"
}

# ── Session-liveness for R4 (ga-6plfv/ga-u8e55, 2026-07-18) ──────────────────
# R4 must only clear an assignee when the owning session is PROVABLY dead — not
# merely "doesn't carry an in-flight label" (the bug: R4 was re-enabled
# 2026-07-17 without ever gaining this check, so it ripped live crews'
# assignees every ~15min sweep; see the file header note above and ga-6plfv for
# the full incident). Reuses the canonical claimant_provably_dead() from
# inflight-reclaim-guard.py, via its reclaim_liveness.py re-export (already the
# pattern dog-pool-preflight-reclaim.py uses) — instead of writing a FIFTH
# independent liveness check. This codebase already has four
# (gate-recovery-watchdog.py, quorum-convergence-watchdog.py,
# gatefix-deadworker-recovery.sh, and inflight-reclaim-guard.py's own rails),
# each checking a different subset of identifier fields / dead-state lists and
# silently disagreeing with each other — adding a bash-native fifth here would
# make that worse, not better.
#
# "Provably dead" (not merely "not proven live") is deliberately the STRICTER
# predicate — a session that's present but stale/frozen, or in an unrecognized
# state, is NOT provably dead, so R4 leaves it alone (fail-safe). This matches
# AC1's own wording ("sessao dona... comprovadamente MORTA") and R4's shape: it
# has no hysteresis/TTL (fires every sweep, unlike inflight-reclaim-guard.py's
# RECLAIM_TTL-gated reclaim), so only a CERTAIN verdict should act immediately.
# Side benefit: claimant_provably_dead()'s is_coordinator() check also protects
# "deacon" assignees, a gap R4's own jq prefilter never closed (it only ever
# excluded the literal "mayor").
#
# Sessions are fetched ONCE per sweep (mirrors _gate_active_beads' "computed
# once" pattern above) — one `gc session list` call regardless of how many
# candidate beads R4 walks across all stores.
LCJ_RECLAIM_LIB="${LCJ_RECLAIM_LIB:-/Users/athos/gt/.gascity-gastown-hq/scripts}"
_SESSIONS_JSON=""
# ga-7vhjr3m: the roster comes through the shared single-flight cache (scripts/gc-session-list-cached.sh), not straight from `gc session list --json`
# (45-79 s on the mini today; 5+ watchers asked it in parallel — Dolt "connection went away" ~1600/h). Fresh ≤ 60 s is served as is; up to 120 s old is
# served while ONE detached refresh runs; older / never published = the shim exits non-zero with no stdout (UNKNOWN).
LCJ_SESSION_LIST_SHIM="${LCJ_SESSION_LIST_SHIM:-$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)/gc-session-list-cached.sh}"
_sessions_json() {
  [ -n "$_SESSIONS_JSON" ] && { printf '%s' "$_SESSIONS_JSON"; return 0; }
  # vazio/falhou/ilegível (the cache says unknown, gc failed, nothing printed) → "{}": a roster with NO sessions in it, which claimant_provably_dead()
  # answers "not provably dead" (an empty/None roster proves nothing) — R4 leaves the bead alone. Never a roster that looks complete.
  _SESSIONS_JSON=$(GC_SESSION_GC_BIN="$GC" GC_SESSION_CACHE_TTL=60 GC_SESSION_CACHE_MAX_AGE=120 bash "$LCJ_SESSION_LIST_SHIM" 2>/dev/null)
  [ -n "$_SESSIONS_JSON" ] || _SESSIONS_JSON="{}"
  printf '%s' "$_SESSIONS_JSON"
}
# _provably_dead <assignee> → return 0 if PROVABLY dead, 1 otherwise. Fail-safe:
# an empty assignee, an unreadable session roster, or a python/import failure
# all resolve to "not provably dead" (1) — R4 leaves the bead alone rather than
# risk clearing a live claim on a diagnostic hiccup.
_provably_dead() {
  local assignee="$1"
  [ -n "$assignee" ] || return 1
  # `_sessions_json | python3` runs the left side in a subshell, so its memo would be lost and every candidate bead would read the roster again:
  # fill the memo here, in the main shell, first (a no-op once filled).
  [ -n "$_SESSIONS_JSON" ] || _sessions_json >/dev/null
  _sessions_json | python3 -c '
import sys, json
sys.path.insert(0, "'"$LCJ_RECLAIM_LIB"'")
try:
    import reclaim_liveness as rl
except Exception:
    sys.exit(1)
assignee = sys.argv[1]
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
sessions = d.get("sessions", []) if isinstance(d, dict) else (d or [])
sys.exit(0 if rl.claimant_provably_dead(assignee, sessions) else 1)
' "$assignee" 2>/dev/null
}

# ── Canonical PARK vocabulary for R4/R8 (ga-8lrud) ───────────────────────────
# scripts/bead_state.py's PARK_PREFIXES/PARK_EXACT is the city's single park
# vocabulary (same disease/cure as _provably_dead above and production-stall-
# watchdog.py's _canonical_turn_is_elsewhere, née _canonical_is_parked,
# ga-qhca1/cbbc13660, renamed in ga-teljci): R8's own park check
# was a private 3-signal copy (needs-human exact, story:blocked, pool:refused:*
# prefix) — measured 2026-08-10 against the live population, 14+ HQ beads and
# 3+ whatsapp_automation beads carry ctx:ready/exec:auto together with a
# canonical park label the old 3-signal check missed entirely (gate:needs-human*,
# blocked-on:*, framework:engine, pilot:refused-reason:* — the last one is the
# ACTUAL label pool workers write on self-refusal per this repo's own
# "pool:refused:engine-rebuild-required" doctrine; R8's old pool:refused:*
# prefix never matched the pilot:refused-reason: form).
#
# Fetched ONCE per sweep (mirrors _gate_active_beads/_sessions_json above) as a
# JSON snapshot of the two vocabulary sets — never re-derived per bead, and
# never hand-copied: this prints bead_state.py's OWN constants, so it cannot
# silently drift from them the way the old hardcoded 3-signal list did.
# FAIL-OPEN: any import/parse error yields {} (empty vocab), which — because
# callers below UNION it with their pre-existing hardcoded checks rather than
# replacing them — is exactly equivalent to "canonical unavailable, behave
# exactly as before" with zero extra branching (same defensive contract as
# _CANONICAL_STATE_FN in production-stall-watchdog.py, just expressed as data
# instead of a function reference since bash can't pass a callable across the
# python3 boundary).
#
# Deliberately does NOT use bead_state.derive()/GATE_ACTIVE or the "parked"
# state as a whole — only the raw PARK_PREFIXES/PARK_EXACT membership. R8's own
# invariant is explicitly UNCONDITIONAL across status (see R8 below, "No status
# filter"); derive()'s rule ordering would make a CLOSED bead's park labels
# invisible (closed short-circuits before the park rule), silently narrowing
# R8's own documented scope. Using the flat vocabulary instead of full derive()
# keeps R8/R4's status-agnostic intent intact while still sourcing the label
# SET from the single canonical place.
LCJ_BEAD_STATE_LIB="${LCJ_BEAD_STATE_LIB:-/Users/athos/gt/.gascity-gastown-hq/scripts}"
_PARK_VOCAB_JSON=""
_park_vocab_json() {
  [ -n "$_PARK_VOCAB_JSON" ] && { printf '%s' "$_PARK_VOCAB_JSON"; return 0; }
  _PARK_VOCAB_JSON=$(python3 -c '
import sys, json
sys.path.insert(0, "'"$LCJ_BEAD_STATE_LIB"'")
try:
    from bead_state import PARK_PREFIXES, PARK_EXACT
    print(json.dumps({"prefixes": list(PARK_PREFIXES), "exact": list(PARK_EXACT)}))
except Exception:
    print("{}")
' 2>/dev/null)
  case "$_PARK_VOCAB_JSON" in
    '{'*'}') : ;;  # looks like a JSON object, keep it
    *) _PARK_VOCAB_JSON="{}" ;;  # empty output / crash / anything unexpected → fail open
  esac
  printf '%s' "$_PARK_VOCAB_JSON"
}

# ── AC3 (ga-to242): bead-id → branch(es) resolution + real git-ancestry merge
# verification for R5. R4/R5 were re-enabled 2026-07-17 (ga-6plfv) with R5 only
# partially fixed: it skipped beads still carrying gate:failed/needs-fix at sweep
# time, but a bead closed+relabeled some other way was never checked against git
# at all — "closed" does NOT prove "merged" (same lesson as gate-recovery-
# watchdog.py's orphan_marker_verdict, ga-w5agg/ga-d2jil, and lifecycle-
# correctness-auditor.sh's FALSE-CLOSE check, which independently confirmed the
# identical failure shape live on wa-g1b58).
#
# R5 fires on the SOURCE bead directly — by the time it runs, any gate marker
# that might have recorded a known branch name is long gone — so unlike
# gate-recovery-watchdog.py's _branch_merged_state(branch, rig_name)
# (scripts/gate-recovery-watchdog.py:1487-1510), which takes an already-known
# branch name, R5 first has to DISCOVER candidate branch names from the bead id
# itself. Any local or origin branch where the bead id appears as a /-or--
# delimited path component is a candidate — this covers crew/<owner>/<bead>,
# fix/<bead>-*, feat/<bead>-*, crew/worker-<bead>, and any other prefix
# convention sharing that same delimiter shape. Deliberately NOT a hardcoded
# enum of prefixes: chore/, feat/, and a handful of legacy bare-<bead>-<slug>
# branches (no prefix at all) were all observed live in this repo's actual
# branch history — a fixed 3-pattern whitelist would have missed them. Escapes
# the bead id the same way R7 already does for sling-title matching (rxesc,
# above) — ids contain literal dots (e.g. wa-8yw4i.1). KNOWN RESIDUAL RISK: if
# one bead's full id happens to be an exact prefix of a second bead's full id
# (e.g. "ga-ab" vs "ga-abcd"), a branch belonging to the second bead could
# spuriously match the first — inherent to any delimiter-based heuristic
# search with no registry of id→branch truth to check against; accepted as a
# rare residual given the alternative (today's unconditional stamp, ga-to242's
# whole reason for existing) is a confirmed-live, strictly worse failure mode.
#
# The merge-ancestry CHECK itself mirrors _branch_merged_state's semantics
# exactly (rev-parse --verify, merge-base --is-ancestor against origin/main;
# fetch is done ONCE per store by the caller, see R5 below, not per-call here
# — a live backlog of ~148 closed+ctx:ready beads in a single store was
# observed while verifying this fix, and fetching inside this function would
# mean up to several hundred redundant `git fetch` calls in one sweep;
# mirrors lifecycle-correctness-auditor.sh's fetch_rig(), called once per
# store outside its own per-bead loop) — ported to bash rather than shelled
# out to, matching this file's own precedent (_gate_active_beads above
# already mirrors inflight-reclaim-guard.py's list_gate_active_source_beads()
# the same way, "ported to bash/jq"). Deliberately the SIMPLER ancestor-only
# signal, not lifecycle-correctness-auditor.sh's squash-aware 3-signal branch_merged_in_main
# (ancestor OR patch-id content-equivalence OR scoped-commit-subject) — that
# auditor is DETECTION-ONLY and free to spend extra git calls chasing every
# signal; R5 is a live per-sweep mutation gate, and its OWN fail-safe below (no
# positive merge evidence → skip, never stamp done) already makes a missed
# squash-merge safe (a real done-via-squash bead just stays unlabelled-but-
# visible instead of being silently mislabeled) rather than another false-close.
_bead_id_regex() {  # bead-id → grep -E safe: escapes literal dots (e.g. wa-8yw4i.1) so
                     # "." is matched literally, not as ERE any-char. Real bead ids are
                     # lowercase alnum + hyphens + occasional dot (never the other ERE
                     # metachars), so a dot-only escape is sufficient here — a broader
                     # bracket-expression escape (mirroring R7's jq rxesc) was tried first
                     # and PROVEN silently non-functional on this platform's sed (backslash
                     # has no escaping meaning inside a POSIX bracket expression, so `\.`
                     # inside `[...]` was passed through literally and matched nothing);
                     # this narrower, verified-correct version replaces it.
  printf '%s' "$1" | sed -e 's/\./\\./g'
}
_resolve_bead_branches() {  # store bead-id → candidate branch short-names (origin/ stripped, deduped, one per line)
  # rc 0 = git answered (an EMPTY list is then a real answer: no such branch); rc 2 = git could not
  # list refs at all, which says NOTHING about whether a branch exists (ga-a05uwz gate round 1,
  # error-vs-empty). The ref listing is captured on its own on purpose: inside one pipeline a failing
  # for-each-ref is hidden behind sed/grep/sort and "git is broken" reads as "no branches".
  local store="$1" bid="$2" bre refs cand rc
  bre=$(_bead_id_regex "$bid")
  refs=$("$LCJ_GIT" -C "$store" for-each-ref --format='%(refname:short)' refs/heads refs/remotes/origin 2>/dev/null) || return 2
  cand=$(printf '%s\n' "$refs" | sed 's#^origin/##' | grep -E "(^|/|-)${bre}(-|/|\$)" 2>/dev/null)
  rc=$?   # pipefail is on, so this is the pipeline's rc: 0 matched, 1 none matched (a real answer), >1 grep failed (no answer). A sed failure is not told apart (constant s### on in-memory text; it cannot realistically fail)
  [ "$rc" -le 1 ] || return 2
  [ -n "$cand" ] && printf '%s\n' "$cand" | sort -u
  return 0
}
_branch_merged_state() {  # store branch → merged|unmerged|missing|unknown (mirrors gate-recovery-watchdog.py:1487-1510)
  # NOTE: does NOT fetch — caller (R5, once per store) is responsible. See comment above.
  # missing  = git ANSWERED "no such ref" (rev-parse --verify -q rc 1).
  # unknown  = git did NOT answer (rc >1: repo broken, lock, OOM... — verified: a non-repo gives 128).
  # The two used to be one: any non-zero rev-parse meant "missing", so a broken git looked like a
  # branch that was never there.
  local store="$1" branch="$2" rc
  [ -z "$branch" ] && { echo "unknown"; return; }
  "$LCJ_GIT" -C "$store" rev-parse --verify -q "origin/${branch}^{commit}" >/dev/null 2>&1
  rc=$?
  case "$rc" in
    0) ;;
    1) echo "missing"; return ;;
    *) echo "unknown"; return ;;
  esac
  "$LCJ_GIT" -C "$store" merge-base --is-ancestor "origin/${branch}" origin/main 2>/dev/null
  rc=$?
  case "$rc" in
    0) echo "merged" ;;
    1) echo "unmerged" ;;
    *) echo "unknown" ;;
  esac
}
# _r5_merge_verdict store bead-id → merged|stranded|unresolved|unverifiable
#   merged       — at least one candidate branch is a positive ancestor of origin/main:
#                  safe to stamp story:done.
#   stranded     — EVERY candidate branch resolved definitively (none missing/unknown)
#                  and at least one is confirmed unmerged: the wa-g1b58 false-close
#                  shape. Never touch; rare + actionable, so escalate loudly (see
#                  _r5_stranded_notify_once below).
#   unresolved   — git ANSWERED, and there is no merge proof: no candidate branch exists at
#                  all, OR candidates exist but at least one is absent from origin (missing)
#                  with no "merged" verdict found elsewhere. The caller may drop the
#                  vestigial ctx:ready (the only thing R5 may do without proof).
#   unverifiable — git did NOT answer: the ref listing failed, or a candidate came back
#                  "unknown" (rev-parse/merge-base errored). Absence of an answer is not an
#                  answer: it may be the merged branch, it may be the stranded one. The
#                  caller MUST leave the bead exactly as it is (ctx:ready kept, so it is
#                  re-checked next sweep) — stripping is irreversible, a deferral is not.
#   (Three-state doctrine: has / doesn't have / couldn't find out. Under doubt, the default is
#   the INERT state. "merged" found among the candidates still wins over an "unknown" sibling —
#   ancestry only grows, so a positive proof stands whatever else git failed to say.)
#
# WHY a mixed missing+unmerged set is "unresolved", not "stranded" (found live
# while verifying this fix, not a hypothetical): a bead can have MULTIPLE
# candidate branches — an abandoned/superseded first attempt plus the branch
# that actually shipped (see the r5mb selftest fixture, and real precedent:
# ga-26df had 3 historical attempt branches). If the ACTUAL winning branch was
# deleted after merging (confirmed live on wa-1t8x9/wa-tkvwb — both closed with
# a close_reason citing a specific merged sha that `merge-base --is-ancestor`
# confirms IS on origin/main, yet the branch recorded in bd metadata no longer
# exists on origin) while an EARLIER, unrelated attempt branch still lingers
# and resolves "unmerged", treating that alone as proof of a false-close would
# itself be a false positive — the exact failure class this fix exists to
# prevent, just relocated. Only trust "stranded" when every candidate could be
# checked and NONE came back merged.
_r5_merge_verdict() {
  local store="$1" bid="$2" branches b state any_unmerged=0 any_missing=0 any_unknown=0 verdict="unresolved"
  branches=$(_resolve_bead_branches "$store" "$bid") || { echo "unverifiable"; return; }
  [ -z "$branches" ] && { echo "unresolved"; return; }
  while IFS= read -r b; do
    [ -z "$b" ] && continue
    state=$(_branch_merged_state "$store" "$b")
    case "$state" in
      merged)   verdict="merged"; break ;;
      unmerged) any_unmerged=1 ;;
      missing)  any_missing=1 ;;   # git answered: not on origin
      *)        any_unknown=1 ;;   # git did not answer
    esac
  done <<< "$branches"
  if [ "$verdict" != "merged" ]; then
    if [ "$any_unknown" -eq 1 ]; then
      verdict="unverifiable"       # an unjudged candidate could be the merged one OR the stranded one
    elif [ "$any_unmerged" -eq 1 ] && [ "$any_missing" -eq 0 ]; then
      verdict="stranded"
    else
      verdict="unresolved"
    fi
  fi
  echo "$verdict"
}
# Cooldown for the R5 "stranded" push-notification specifically (NOT the log
# line, which stays append-only every sweep) — R5's own sweep runs every 30min
# (lifecycle-coherence-janitor.plist StartInterval=600 até 04/12; 1800 desde ga-ugicin6.1); without a cooldown a
# still-stranded bead would re-notify every single sweep until a human
# intervenes. Separate namespace from $LIFECYCLE_LOCK_DIR's flat <bead-id>
# advisory-lock files (_bead_locked) — writing flat files here would collide
# with real locks and make R4-R8 wrongly treat a notified bead as locked.
# Cooldown state is only touched/consulted in real (non-dry) runs — a DRY_RUN
# preview always notifies, mirroring the gate-unknown-sentinel notify_fail
# above which likewise never gates on LCJ_DRY_RUN (a detection signal, not a
# bead mutation).
R5_STRANDED_NOTIFY_COOLDOWN_SEC="${R5_STRANDED_NOTIFY_COOLDOWN_SEC:-21600}"
_r5_stranded_notify_once() {  # bead-id message → notify_fail at most once per cooldown window
  # $LIFECYCLE_LOCK_DIR resolved HERE, not cached at top-level load time — the
  # selftest reassigns it to a sandboxed $TMP path AFTER this file is sourced,
  # and a top-level ${LIFECYCLE_LOCK_DIR}/... assignment would have frozen in
  # the pre-reassignment (real /tmp/gc-lifecycle-lock) default, leaking
  # cooldown-marker writes outside the test sandbox.
  local id="$1" msg="$2" notify_dir="${LIFECYCLE_LOCK_DIR}/.r5-stranded-notify" marker fts now
  marker="$notify_dir/$id"
  if [ "$LCJ_DRY_RUN" != "1" ]; then
    mkdir -p "$notify_dir" 2>/dev/null || true
    if [ -f "$marker" ]; then
      fts=$(cat "$marker" 2>/dev/null) || fts=0
      now=$(date +%s)
      [ "$(( now - ${fts:-0} ))" -lt "$R5_STRANDED_NOTIFY_COOLDOWN_SEC" ] 2>/dev/null && return 0
    fi
    date +%s > "$marker" 2>/dev/null || true
  fi
  notify_fail "$msg"
}

# ── R5 backlog economics (ga-a05uwz) ────────────────────────────────────────
# Live 2026-10-09: ~1,429 closed beads carried ctx:ready that R5 could never settle, so every
# sweep re-ran `bd show` + a per-bead `git for-each-ref` over the same set (a 10-minute sweep
# took 72 min to 2h24 and kept git/bd busy on an already overloaded box). Two classes never left
# R5's list: "unresolved" (no merge proof → the bead was left untouched) and closed+story:done
# (hit a silent `continue`, ctx:ready never stripped). Both now shed their ctx:ready — the only
# thing R5 may do without proof — so they leave the list after ONE visit. The initial drain of
# a backlog that size is bounded per store per sweep (R5_BATCH_MAX, default 100) and paced
# (R5_STRIP_PACE_SEC between mutations, default 0.5s) instead of ~1.4k calls in a burst.
#
# That strip is IRREVERSIBLE (the bead leaves R5's list and is never re-verified), so it is only
# ever applied on a verdict meaning "git answered, and there is nothing to find" — never on "git
# could not tell me" (the `unverifiable` verdict, a failed fetch's stale refs, a missing origin/main,
# a failed `bd list`). Those beads stay exactly as they are and are counted loudly in ONE
# `R5 unverifiable` line per store per sweep. They do not count against the batch cap: counting
# them would let a few permanently-unjudgeable beads at the head of the list starve everything
# behind them. A store-wide git outage is caught by ONE origin/main probe per store, not a failing
# call per candidate. Accepted residuals (documented, not fixed):
#   * the cap is checked BEFORE verification (verifying is the expensive part this bead cuts), so
#     during the one-time initial drain (~backlog/cap sweeps) a stranded bead can wait for its turn
#     before its alert fires; steady state has no backlog, so no delay.
#   * TOCTOU: a bead's labels are a snapshot from the sweep's `bd list`; a paced strip can land up
#     to a few minutes later. The only label R5 strips without proof is the vestigial ctx:ready of
#     a CLOSED bead (nothing is dispatched from it), so a stale snapshot cannot cause a wrong
#     mutation: at worst the label is already gone and bd answers a no-op or a rejection, both of
#     which the failure policy above already handles.
#   * a bead whose strip bd rejects EVERY time is retried every sweep (3 consecutive failures stop
#     the batch, so it costs 3 calls, not a storm) and is logged `R5 strip-failed` each time.
_r5_pace() {  # breathing room between backlog mutations; never in DRY_RUN
  [ "$LCJ_DRY_RUN" = "1" ] && return 0
  case "${R5_STRIP_PACE_SEC:-0.5}" in 0|0.0) return 0 ;; esac
  sleep "${R5_STRIP_PACE_SEC:-0.5}" 2>/dev/null || true
}
_r5_candidate_ids() {  # list-json done(true|false) → R5 candidates (not cancelled / cancel-reason / gate-failed) split by story:done
  printf '%s' "$1" | jq -r --arg re "$LCJ_CANCEL_RE" --argjson done "$2" \
    '.[] | select(([.labels[]?]|index("story:cancelled"))|not)
         | select(((.close_reason // "") | test($re; "i")) | not)
         | select(([.labels[]?]|any(test("^gate:failed(:.*)?$|^gate:needs-fix(:.*)?$")))|not)
         | select(([.labels[]?]|index("story:done") != null) == $done)
         | .id' 2>/dev/null
}
# The ONLY mutation R5 applies without merge proof: drop the leftover ctx:ready of a CLOSED bead
# (no story:done — nothing proves delivery; nothing is dispatched — the bead is closed). Runs
# inside run_sweep and updates ITS locals ($n, $_r5_acted, $_r5_failrun, $_r5_abort) by bash
# dynamic scoping, so the done-class and unresolved paths share one failure policy: log
# "stripped" only if bd accepted it, and 3 consecutive rejections abort the store's batch.
_r5_strip_ctx_ready() {  # store id log-tag reason
  local store="$1" id="$2" tag="$3" why="$4"
  _r5_acted=$((_r5_acted+1))
  if _strip_checked "$store" "$id" ctx:ready; then
    _r5_failrun=0; n=$((n+1))
    log "R5 $tag (ga-a05uwz): $id ($(basename "$store")) — $why"
    _r5_pace
  else
    _r5_failrun=$((_r5_failrun+1))
    log "R5 strip-failed (ga-a05uwz): $id ($(basename "$store")) — bd label remove ctx:ready was rejected; still in R5's list, retried next sweep"
    if [ "$_r5_failrun" -ge 3 ]; then
      _r5_abort=1
      log "R5 abort (ga-a05uwz): $(basename "$store") — $_r5_failrun consecutive strip failures (bd/Dolt unhealthy); stopping this store's R5 batch until the next sweep instead of hammering it"
    fi
  fi
}

# ── R6 held-until-alone (ga-eplel5u) ─────────────────────────────────────────────────────────────────────────────────────────
# R6 finds holds with `bd list -l pilot:held`. A pilot:held-until stamp WITHOUT pilot:held is a hold too — the Pilot, the pool probes
# and bead_state.derive() honour a future one by itself (ga-0eib9f) — but R6 never saw it, so once its epoch passed the label stayed
# for ever. The Pilot and derive() read an expired stamp as "no hold"; R8 reads the flat vocabulary (PARK_PREFIXES has
# "pilot:held-until:") with no notion of expiry and keeps stripping ctx:ready/exec:auto from the bead, which the context-check
# dispatcher re-armed (ga-eplel5u reports every ~25 min; ga-1wvxej0 on the live HQ is an armed bead with exactly that expired stamp,
# and ps-m0bn in property_scrapers is reported the same). The cure is to take the stale label
# off, with derive()'s own rule (bead_state._labels_after_expired_hold — the selftest runs both on one corpus): the highest READABLE
# epoch (digits only) is < now ⇒ the hold is over and every pilot:held-until label goes, unreadable ones too. A live stamp, or one
# with no readable epoch, is never touched: "cannot tell" is not "expired", and the MAX decides because stamps accumulate (ga-4aree).
# A bead that carries pilot:held belongs to the R6 loop in run_sweep. One tab-separated line per bead to prune: its id, then its
# stamps. A named variable so the selftest runs this SHIPPED text against the oracle.
_R6_STAMP_ALONE_JQ='
  .[] | (.labels // []) as $L
  | ($L | map(select(type == "string" and startswith("pilot:held-until:")))) as $raw
  | ($raw | map(ltrimstr("pilot:held-until:") | select(test("^[0-9]+\\z")) | tonumber)) as $ep
  | select(($ep | length) > 0 and ($ep | max) < $now and (($L | index("pilot:held")) == null))
  | ([.id] + $raw) | @tsv
'

run_sweep() {
  if [ "$LCJ_ENABLED" != "1" ]; then log "disabled (LCJ_ENABLED!=1)"; return 0; fi
  # imp10: sweep-level mutual exclusion — only one janitor sweep at a time.
  mkdir -p "$LIFECYCLE_LOCK_DIR" 2>/dev/null || true
  exec 9>"$LIFECYCLE_SWEEP_LOCK" && flock -n 9 2>/dev/null || { log "sweep: concurrent sweep in progress (flock) — skipping"; return 0; }
  # ga-3xfndz req#4: log the effective store list every sweep, regardless of
  # whether it came from an explicit override, live derivation, or the
  # static DEGRADED fallback — so "which rigs did R1-R8 actually walk this
  # run" is always answerable from the log alone.
  log "lcj-stores efetivos: $LCJ_STORES"
  local store id n=0 lbl
  # ga-ibz0: computed ONCE per sweep (same marker set regardless of which
  # store's beads R3/R7 are currently walking) — see _gate_active_beads above.
  local _gate_active; _gate_active=$(_gate_active_beads)
  case "$_gate_active" in
    *"$_GATE_UNKNOWN_SENTINEL"*) notify_fail "lifecycle-coherence-janitor: consulta de gate-markers FALHOU nesta sweep — protecoes R3/R7 degradadas (fail-safe ativo, bd/Dolt pode estar instavel)" ;;
  esac
  # ga-8lrud: canonical park vocabulary, computed once per sweep (same reasoning
  # as _gate_active above — R4/R8 below consult the SAME snapshot regardless of
  # which store they're currently walking).
  local _park_vocab; _park_vocab=$(_park_vocab_json)
  # ── R4 hysteresis ledger (ga-51sbkb) ───────────────────────────────────────
  # Mirrors orphan-sweep.sh's own fix for the IDENTICAL bug class (ga-u0vzx/
  # ga-kq4jf/ga-114ll): a single `gc session list` snapshot is not reliable
  # enough to treat _provably_dead()'s "absent from roster" verdict as proof
  # by itself — a session's own restart (old session closes, new one has not
  # registered yet) makes it momentarily absent, and R4 (unlike
  # inflight-reclaim-guard.py's RECLAIM_TTL-gated reclaim) had no hysteresis
  # at all, acting on the very next sweep. Confirmed live 2026-09-16
  # (ga-51sbkb): oracle-wa's own assignee was cleared 3 separate times, always
  # at the exact instant its old session closed and the new one had not yet
  # reappeared in the roster — never because it was actually dead.
  #
  # This deliberately does NOT touch _provably_dead()/claimant_provably_dead()
  # itself — that predicate's "absent = dead" branch is inflight-reclaim-
  # guard.py's own regression-anchored fast-reclaim path (its DD-1 test:
  # "was re-offered pre-fix"); weakening it at the source would resurrect
  # THAT bug. Instead R4 must see the SAME bead provably-dead on
  # R4_CONFIRM_THRESHOLD *consecutive* sweeps (default 2 — spans one full
  # ~10min cooldown) before acting, or skip it while its `updated_at` is more
  # recent than R4_RECENT_UPDATE_GRACE_SECS (default 1800s/30min) — a bead
  # with fresh activity has an active owner even when this sweep's roster
  # read didn't resolve them. A bead that drops out of candidacy on any
  # intervening sweep (session reappeared, bead reassigned/relabeled/closed,
  # or protected by the update-grace) has its counter pruned immediately, so
  # only a SUSTAINED verdict — never a one-off gap — can ever fire. Fail-open
  # toward "needs re-confirmation, never act yet": a corrupt/missing ledger
  # must never make R4 MORE aggressive than its designed default.
  local R4_LEDGER="${LCJ_R4_LEDGER:-$(dirname "$LOG")/lifecycle-coherence-janitor-r4-ledger.json}"
  local R4_CONFIRM_THRESHOLD="${R4_CONFIRM_THRESHOLD:-2}"
  local R4_RECENT_UPDATE_GRACE_SECS="${R4_RECENT_UPDATE_GRACE_SECS:-1800}"
  mkdir -p "$(dirname "$R4_LEDGER")" 2>/dev/null || true
  [ -f "$R4_LEDGER" ] || echo '{}' > "$R4_LEDGER" 2>/dev/null || true
  local _r4_counts; _r4_counts=$(cat "$R4_LEDGER" 2>/dev/null) || _r4_counts='{}'
  echo "$_r4_counts" | jq -e 'type == "object"' >/dev/null 2>&1 || _r4_counts='{}'
  local _r4_candidates='{}'
  for store in $LCJ_STORES; do
    [ -d "$store" ] || continue

    # R1: terminal status carrying an ACTIVE lifecycle label (story:in-flight OR story:approved)
    # → strip it + transition to story:done. The close path skipped the lifecycle update, so a
    # DONE/implemented bead lingered in the painel's Em-Execução / Aprovadas columns (Athos:
    # "várias coisas em aprovados que já foram implementadas"). A bead explicitly marked
    # story:cancelled is left cancelled (never re-labelled done).
    for lbl in story:in-flight story:approved; do
      local _r1_list; _r1_list=$("$BD" -C "$store" list -l "$lbl" --status closed --json -n 0 2>/dev/null)
      for id in $(printf '%s' "$_r1_list" | jq -r --arg re "$LCJ_CANCEL_RE" \
                  '.[] | select(([.labels[]?]|index("story:cancelled"))|not)
                       | select(((.close_reason // "") | test($re; "i")) | not)
                       | .id' 2>/dev/null); do
        [ -n "$id" ] || continue
        _strip "$store" "$id" "$lbl"; _strip "$store" "$id" pilot:dispatched; _add "$store" "$id" story:done
        log "R1 closed-vestigial: $id ($(basename "$store")) — stripped $lbl, set story:done"; n=$((n+1))
      done
      # ga-hn34: close_reason carries a cancellation/obsolescence keyword but the
      # story:cancelled label was never applied (no dedicated cancel path stamps it
      # atomically at close-time) — land on story:cancelled instead of the story:done
      # default, so a label-less cancel is never silently converted into a fake completion.
      for id in $(printf '%s' "$_r1_list" | jq -r --arg re "$LCJ_CANCEL_RE" \
                  '.[] | select(([.labels[]?]|index("story:cancelled"))|not)
                       | select((.close_reason // "") | test($re; "i"))
                       | .id' 2>/dev/null); do
        [ -n "$id" ] || continue
        _strip "$store" "$id" "$lbl"; _strip "$store" "$id" pilot:dispatched; _add "$store" "$id" story:cancelled
        log "R1 closed-vestigial-cancelled (ga-hn34): $id ($(basename "$store")) — stripped $lbl, close_reason matched cancellation keywords, set story:cancelled"; n=$((n+1))
      done
    done

    # R2: blocked status carrying story:in-flight → strip (blocked ≠ executing). Keep blocked.
    for id in $("$BD" -C "$store" list -l story:in-flight --status blocked --json -n 0 2>/dev/null | jq -r '.[].id' 2>/dev/null); do
      [ -n "$id" ] || continue
      _strip "$store" "$id" story:in-flight; _strip "$store" "$id" pilot:dispatched
      log "R2 blocked-leak: $id ($(basename "$store")) — stripped story:in-flight"; n=$((n+1))
    done

    # R3: in_progress with NO assignee → no worker is building it → reset status=open. A bead
    # WITH a live assignee is left alone (genuine build OR Pilot owner-grace territory).
    # GUARD (routed-pool double-dispatch fix, 2026-07-03): R3 was the odd rule out — it had
    # NO advisory-lock check and NO age-grace, unlike R4/R5/R6 (`_bead_locked && continue`).
    # A live NAMED crew that self-selects work sets in_progress with an EMPTY assignee for a
    # brief window before it claims/pushes; R3 flipped it back to `open` on the very next
    # sweep → the routed-pool then legitimately dispatched a wa-worker onto the crew's active
    # bead (mila-wa, 3x: wa-6j2b6/wa-ya17c/wa-4dcbg — R3 was the empirical enabler). Now: skip
    # a still-fresh bead (updated within R3_GRACE_MIN) and honor the advisory lock, so R3 only
    # resets a GENUINELY-abandoned in_progress bead (stale) and never races a live build.
    R3_GRACE_MIN="${R3_GRACE_MIN:-30}"
    _r3_cutoff=$(( $(date +%s) - R3_GRACE_MIN * 60 ))
    for id in $("$BD" -C "$store" list --status in_progress --json -n 0 2>/dev/null \
               | jq -r --argjson cut "$_r3_cutoff" '.[]
                       | select((.assignee // "") == "")
                       | select(((( .updated_at // .created_at // "") | fromdateiso8601?) // 9999999999) < $cut)
                       | .id' 2>/dev/null); do
      [ -n "$id" ] || continue
      case "$_gate_active" in
        *"$_GATE_UNKNOWN_SENTINEL"*) log "R3 skip-gate-unknown: $id — gate-active query failed this sweep, treating as protected (fail-safe, ga-ibz0)"; continue ;;
        *" $id "*) log "R3 skip-gate-active: $id ($(basename "$store")) — active/pending gate marker, protected (ga-ibz0)"; continue ;;
      esac
      _bead_locked "$id" && { log "R3 skip-locked: $id — advisory lock active (live build)"; continue; }
      _open "$store" "$id"; _strip "$store" "$id" pilot:dispatched
      log "R3 in_progress-no-worker (stale >${R3_GRACE_MIN}m): $id ($(basename "$store")) — set status=open"; n=$((n+1))
    done

    # R4: READY (story:approved OR ctx:ready), status=open, WITH an assignee but NOT being built
    # (no story:in-flight) → the assignee is a STALE/phantom worker. Athos: "quase todas as Aprovadas
    # com worker desnecessário" — manual cleanups kept recurring (the Pilot/refiner leaves an assignee
    # on a bead that then sits ready, not building). Clear it so the painel shows it unassigned and the
    # Pilot re-routes cleanly on real dispatch. EXCLUDE intentional assignments: exec:manual (held for
    # a human), gate:needs-human (braked for review), story:blocked (assignee may be unblocking).
    # NOTE (wa-muesb, corrected after gate_run=ga-wisp-05leh8 FAIL): gate:needs-human is written
    # BOTH bare (inflight-reclaim-guard.py, quorum-convergence-watchdog.py, gate-recovery-watchdog.py
    # all add the plain label with no suffix) AND colon-suffixed with a reason (e.g.
    # gate:needs-human:review). A first attempt here matched only the colon-suffixed form via
    # test("^gate:needs-human:") — that traded the original exact-match gap for a new one, still
    # missing the bare label actively written by production code. Matched by PREFIX with an
    # optional colon-suffix instead, so both forms are covered.
    # ga-8lrud: the gate:needs-human*/story:blocked checks below are now UNIONED
    # with the canonical park vocabulary ($_park_vocab, see definition above) —
    # story:in-flight/exec:manual stay as their own hardcoded exclusions since
    # they are NOT "parked" concepts (in-flight = actively building; exec:manual
    # = explicitly handed to a human), they're a different reason to leave the
    # assignee alone. Measured live 2026-08-10: wa-5b6yw carries
    # pilot:refused-reason:device-coupled-batista-directive, which the OLD
    # 2-signal check missed entirely (would have cleared batista-wa's assignee
    # the moment liveness ever lapses, undoing an explicit device-coupled hold).
    _r4_seen=" "
    for _rlbl in story:approved ctx:ready; do
      for _pair in $("$BD" -C "$store" list -l "$_rlbl" --status open --json -n 0 2>/dev/null \
                  | jq -r --argjson pv "$_park_vocab" 'now as $now
                          | .[] | select((.assignee // "") != "" and (.assignee // "") != "mayor")
                          | ([.labels[]?]) as $l
                          | select(($l|index("story:in-flight"))==null and ($l|index("exec:manual"))==null
                                   and (($l | any(
                                         . as $lbl
                                         | ($lbl | test("^gate:needs-human(:.*)?$")) or ($lbl == "story:blocked")
                                           or ((($pv.exact // []) | index($lbl)) != null)
                                           or (($pv.prefixes // []) | any(. as $p | $lbl | startswith($p)))
                                       )) | not))
                          | ((.updated_at // .created_at // "") | try fromdateiso8601 catch null) as $epoch
                          | (if $epoch != null then (($now - $epoch) | floor) else -1 end) as $age
                          | .id + "|" + .assignee + "|" + ($age | tostring)' 2>/dev/null); do
        [ -n "$_pair" ] || continue
        id="${_pair%%|*}"; _r4_rest="${_pair#*|}"; _r4_assignee="${_r4_rest%%|*}"; _r4_update_age="${_r4_rest#*|}"
        case "$_r4_seen" in *" $id "*) continue ;; esac
        _r4_seen="$_r4_seen$id "
        _bead_locked "$id" && { log "R4 skip-locked (imp10): $id — advisory lock active"; continue; }
        if ! _provably_dead "$_r4_assignee"; then
          log "R4 skip-live-assignee (ga-6plfv): $id ($(basename "$store")) — assignee '$_r4_assignee' not provably dead, protected"; continue
        fi
        # ga-51sbkb: provably-dead is a CANDIDATE, not a verdict (see the
        # hysteresis ledger set up above _park_vocab). A recent update
        # protects outright — an active owner just touched this bead even
        # though this sweep's roster read didn't resolve them; an unknown
        # age (-1, no parseable timestamp) fails toward the SAME protection
        # rather than toward acting. Otherwise the bead must reconfirm across
        # R4_CONFIRM_THRESHOLD consecutive sweeps before R4 acts.
        if [ "$_r4_update_age" -lt "$R4_RECENT_UPDATE_GRACE_SECS" ]; then
          log "R4 skip-recent-update (ga-51sbkb): $id ($(basename "$store")) — assignee '$_r4_assignee' provably dead but bead updated ${_r4_update_age}s ago (< ${R4_RECENT_UPDATE_GRACE_SECS}s grace), protected"; continue
        fi
        _r4_candidates=$(echo "$_r4_candidates" | jq --arg id "$id" '.[$id] = 1') || _r4_candidates='{}'
        _r4_prev=$(echo "$_r4_counts" | jq -r --arg id "$id" '.[$id] // 0' 2>/dev/null) || _r4_prev=0
        _r4_new=$(( _r4_prev + 1 ))
        if [ "$_r4_new" -ge "$R4_CONFIRM_THRESHOLD" ]; then
          _unassign "$store" "$id"; _strip "$store" "$id" pilot:dispatched
          log "R4 ready-stale-assignee: $id ($(basename "$store")) — cleared assignee ($_r4_assignee, provably dead, confirmed ${_r4_new}x consecutive sweeps)"; n=$((n+1))
          _r4_counts=$(echo "$_r4_counts" | jq --arg id "$id" 'del(.[$id])') || true
        else
          log "R4 skip-unconfirmed (ga-51sbkb): $id ($(basename "$store")) — assignee '$_r4_assignee' provably dead (${_r4_new}/${R4_CONFIRM_THRESHOLD} consecutive sweeps), awaiting reconfirmation before clearing"
          _r4_counts=$(echo "$_r4_counts" | jq --arg id "$id" --argjson n "$_r4_new" '.[$id] = $n') || true
        fi
      done
    done
    # R6 (imp19 pilot:held expiry): pilot:held + pilot:held-until:<past-epoch> → strip both
    # (the hold expired). pilot:held + NO pilot:held-until:* → set a 24h default expiry so
    # permanent trapdoors are impossible: every hold now has a ceiling.
    # (This loop only sees beads that carry pilot:held; an expired pilot:held-until stamp WITHOUT it is pruned by the "R6
    # held-until-alone" block right after this loop — ga-eplel5u.)
    #
    # ga-sfj3i.1: since that fix, ga-lfvs6/ga-4zqwm ALSO set the bead's real
    # defer_until (bd ready's own field) alongside these labels — but nothing
    # about defer_until self-expires. `bd ready --help` confirms it excludes
    # by the STORED status field alone (in_progress/blocked/deferred/hooked),
    # never by comparing defer_until to now; a bead status=deferred stays
    # status=deferred, and thus permanently invisible to Pilot's own scan AND
    # every pool self-serve probe, until something explicitly calls `bd
    # undefer` — verified live (ga-z2tl2): stayed status=deferred and hidden
    # for 45s+ past its own defer_until with zero self-recovery, then flipped
    # instantly on an explicit undefer. Without this, ga-sfj3i.1 would trade
    # "occasionally dispatched slightly early" for "stuck invisible forever" —
    # strictly worse. `_undefer` is a safe no-op on a bead that was never
    # actually deferred (status=open the whole time, from before this fix, or
    # from ga-jazy9 which never sets defer_until) — verified live (ga-ua2ve):
    # exit 0, no state change, just an informational message.
    _now_lcj=$(date +%s)
    for id in $("$BD" -C "$store" list -l pilot:held --json -n 0 2>/dev/null | jq -r '.[].id' 2>/dev/null); do
      [ -n "$id" ] || continue
      _bead_locked "$id" && { log "R6 skip-locked (imp10): $id"; continue; }
      # Get label list
      _lbls=$("$BD" -C "$store" show "$id" --json 2>/dev/null \
              | jq -r 'if type=="array" then .[0] else . end | (.labels // []) | .[]' 2>/dev/null) || continue
      _expiry_lbl=$(printf '%s\n' "$_lbls" | grep -E '^pilot:held-until:[0-9]+$' | head -1)
      if [ -n "$_expiry_lbl" ]; then
        _expiry_ep=$(echo "$_expiry_lbl" | cut -d: -f3)
        if [ "$(( _expiry_ep + 0 ))" -lt "$_now_lcj" ] 2>/dev/null; then
          _strip "$store" "$id" pilot:held; _strip "$store" "$id" "$_expiry_lbl"
          _undefer "$store" "$id"
          log "R6 pilot-held-expired: $id ($(basename "$store")) — hold expired at $(date -r "$_expiry_ep" 2>/dev/null || echo "$_expiry_ep"), stripped + undeferred (ga-sfj3i.1)"; n=$((n+1))
        fi
      else
        # No expiry: stamp a 24h ceiling so the hold can't be permanent
        _default_expiry="pilot:held-until:$(( _now_lcj + 86400 ))"
        _add "$store" "$id" "$_default_expiry"
        log "R6 pilot-held-no-expiry: $id ($(basename "$store")) — stamped default 24h expiry ($_default_expiry)"; n=$((n+1))
      fi
    done
    # R6 held-until-alone (ga-eplel5u): a pilot:held-until stamp with NO pilot:held, expired — see _R6_STAMP_ALONE_JQ above. Strip
    # only, never an undefer: a deferral this block did not stamp as a pair with pilot:held is not its to undo.
    # vazio → nothing to prune, silent; falhou/ilegível (bd list fails, prints no JSON array, jq cannot read it) → one log line saying
    # the stamps were NOT pruned (not 'none found'), nothing touched, the next sweep asks again.
    _r6a_rc=0; _r6a_out=""
    _r6a_json=$("$BD" -C "$store" list --json -n 0 2>/dev/null) || _r6a_rc=$?
    if [ "$_r6a_rc" -ne 0 ] || ! _r6a_out=$(printf '%s' "$_r6a_json" | jq -r --argjson now "$_now_lcj" "$_R6_STAMP_ALONE_JQ" 2>/dev/null); then
      log "R6 held-until-alone (ga-eplel5u): bd list failed or was unreadable in $(basename "$store") (bd rc=$_r6a_rc) — expired pilot:held-until stamps NOT pruned this sweep (not 'none found'); retried next sweep"
    elif [ -n "$_r6a_out" ]; then
      while IFS=$'\t' read -r -a _r6a_row; do
        _r6a_id="${_r6a_row[0]:-}"
        [ -n "$_r6a_id" ] || continue
        _bead_locked "$_r6a_id" && { log "R6 skip-locked (imp10): $_r6a_id"; continue; }
        for _r6a_stamp in "${_r6a_row[@]:1}"; do _strip "$store" "$_r6a_id" "$_r6a_stamp"; done
        log "R6 held-until-alone-expired (ga-eplel5u): $_r6a_id ($(basename "$store")) — no pilot:held and every readable pilot:held-until stamp is past, stripped $(( ${#_r6a_row[@]} - 1 )) stamp(s)"; n=$((n+1))
      done <<< "$_r6a_out"
    fi
    # R5 (imp15 invariant auditor): ctx:ready + status=closed → strip ctx:ready + set
    # story:done. R1 already handles story:in-flight and story:approved on closed beads;
    # ctx:ready was missing. A closed bead carrying ctx:ready shows up in the Aprovadas
    # column (which unions story:approved + ctx:ready) as a zombie card. Same exclusion as
    # R1: a story:cancelled bead stays cancelled, never re-labelled done.
    # ga-to242 AC3: "closed" is NOT proof of "merged" — the ga-6plfv partial fix only
    # caught beads still carrying gate:failed/needs-fix at sweep time. Require positive
    # git-ancestry evidence (see _r5_merge_verdict above) before stamping story:done.
    # ga-a05uwz: a closed bead's ctx:ready is vestigial whatever the merge verdict — stripping
    # it dispatches nothing and leaves delivery state alone — so R5 settles EVERY candidate it
    # visits except the stranded ones (unmerged branch: kept visible for manual recovery) and
    # the gate-failed ones (parked on purpose, handled below). A candidate therefore costs one
    # visit, not one per sweep; see the "R5 backlog economics" block above for the live numbers.
    # A FAILED list is not an EMPTY one: "" reads exactly like "backlog drained" (zero R5 work — the
    # very metric ga-a05uwz is measured by). Rc and shape are both checked; on failure R5 skips this
    # store for the sweep and says so. (The other rules' lists share the weakness — out of scope here.)
    local _r5_list; _r5_list=$("$BD" -C "$store" list -l ctx:ready --status closed --json -n 0 2>/dev/null)
    if [ $? -ne 0 ] || ! printf '%s' "$_r5_list" | jq -e 'type == "array"' >/dev/null 2>&1; then
      log "R5 list-failed (ga-a05uwz): $(basename "$store") — bd list errored or returned non-JSON; skipping R5 for this store this sweep (a failed list is not 'backlog drained')"
      _r5_list="[]"
    fi
    local _r5_cap="${R5_BATCH_MAX:-100}" _r5_acted=0 _r5_deferred=0 _r5_failrun=0 _r5_abort=0 _r5_fetched=0
    local _r5_fresh=1 _r5_mainok=1 _r5_v _r5_unv=0 _r5_unv_main=0 _r5_unv_stale=0 _r5_unv_err=0
    # (a) already story:done: only the leftover ctx:ready zombie remains. No git, no bd show —
    # the labels are in the list JSON we already hold. (Before ga-a05uwz these hit a silent
    # `continue` and cost a `bd show` per bead per sweep forever: 845 of WA's 1,429.)
    for id in $(_r5_candidate_ids "$_r5_list" true); do
      [ -n "$id" ] || continue
      [ "$_r5_abort" = 1 ] && break
      _bead_locked "$id" && { log "R5 skip-locked (imp10): $id — advisory lock active"; continue; }
      [ "$_r5_acted" -ge "$_r5_cap" ] && { _r5_deferred=$((_r5_deferred+1)); continue; }
      _r5_strip_ctx_ready "$store" "$id" ctx-ready-vestigial-done "closed+story:done, stripped the leftover ctx:ready (delivery state untouched)"
    done
    # (b) no story:done yet: needs merge proof before story:done may be stamped.
    for id in $(_r5_candidate_ids "$_r5_list" false); do
      [ -n "$id" ] || continue
      [ "$_r5_abort" = 1 ] && break
      _bead_locked "$id" && { log "R5 skip-locked (imp10): $id — advisory lock active"; continue; }
      [ "$_r5_acted" -ge "$_r5_cap" ] && { _r5_deferred=$((_r5_deferred+1)); continue; }
      # Fetch ONCE per store, lazily on the first bead that really needs verifying — not once
      # per bead/branch inside _branch_merged_state (see comment on that function for why: a
      # live backlog of ~148 candidates in one store was observed while verifying this fix).
      # --prune: without it, a branch deleted on origin after merging (confirmed live —
      # not every rig keeps merged branches around the way gascity/HQ's fix/* convention
      # does) leaves a STALE local refs/remotes/origin/* entry behind; rev-parse would
      # then "successfully" resolve that stale tip and merge-base would ancestor-check
      # against content that no longer represents anything real on the remote, instead of
      # correctly reporting "missing" (which _r5_merge_verdict's mixed-signal handling
      # above depends on to avoid a false "stranded").
      # The fetch's RESULT matters: after a failed fetch every ref is as of the last good one. Ancestry
      # only grows, so a positive "merged" still stands; but "no branch" / "unmerged" off stale refs
      # may just mean "pushed since" — those beads are left alone (see _r5_v below). Same probe step:
      # origin/main is the reference every verdict is judged against; if it does not resolve (rig
      # topology inconsistent, repo broken) NOTHING can be judged, so one probe per store replaces a
      # failing git call per candidate.
      if [ "$_r5_fetched" != 1 ]; then
        _r5_fetched=1
        if ! "$LCJ_GIT" -C "$store" fetch origin --prune --quiet 2>/dev/null; then
          _r5_fresh=0
          log "R5 fetch-failed (ga-a05uwz): $(basename "$store") — git fetch origin --prune failed; refs may be stale, so only a positive 'merged' proof is trusted this sweep"
        fi
        "$LCJ_GIT" -C "$store" rev-parse --verify -q "origin/main^{commit}" >/dev/null 2>&1 || _r5_mainok=0
      fi
      if [ "$_r5_mainok" = 1 ]; then _r5_v=$(_r5_merge_verdict "$store" "$id"); else _r5_v="no-origin-main"; fi
      if [ "$_r5_fresh" = 0 ]; then
        case "$_r5_v" in stranded|unresolved) _r5_v="stale-refs" ;; esac
      fi
      case "$_r5_v" in
        merged)
          _r5_acted=$((_r5_acted+1))
          _strip "$store" "$id" ctx:ready; _strip "$store" "$id" pilot:dispatched; _add "$store" "$id" story:done
          log "R5 ctx-ready-vestigial: $id ($(basename "$store")) — verified merged, stripped ctx:ready, set story:done"; n=$((n+1))
          _r5_pace
          ;;
        stranded)
          # Deliberately NOT settled (and not counted against the cap): the unmerged branch is
          # the only breadcrumb a human has for a false-close, and notify-once keeps it quiet.
          log "R5 skip-stranded (ga-to242 AC3): $id ($(basename "$store")) — closed+ctx:ready but its candidate branch exists on origin and is NOT merged into origin/main; NOT stamping story:done (wa-g1b58 false-close shape)"
          _r5_stranded_notify_once "$id" "lifecycle-coherence-janitor: $id ($(basename "$store")) closed+ctx:ready but its branch is UNMERGED — possible false-close, needs manual recovery (ga-to242 AC3)"
          ;;
        unresolved)
          # ga-a05uwz: NO story:done (no proof), but the ctx:ready goes — see the block comment.
          # Reached ONLY when git ANSWERED and found nothing (fresh refs, origin/main resolves, the
          # ref listing and every candidate check succeeded) — never on "git could not tell me".
          _r5_strip_ctx_ready "$store" "$id" unverified-stripped "closed+ctx:ready, git answered but there is no merge proof (no branch matching the bead-id naming conventions, or none still on origin); stripped ONLY ctx:ready, NOT stamping story:done (ga-to242 AC3). Logged once: the bead leaves R5's sweep"
          ;;
        *)
          # unverifiable | stale-refs | no-origin-main — git gave no trustworthy answer. INERT: no
          # strip, no story:done, no stranded alert. ctx:ready stays so the bead is re-checked next
          # sweep, once git is healthy. Counted (not cap-charged) and reported once, below.
          _r5_unv=$((_r5_unv+1))
          case "$_r5_v" in
            no-origin-main) _r5_unv_main=$((_r5_unv_main+1)) ;;
            stale-refs)     _r5_unv_stale=$((_r5_unv_stale+1)) ;;
            *)              _r5_unv_err=$((_r5_unv_err+1)) ;;
          esac
          ;;
      esac
    done
    [ "$_r5_unv" -gt 0 ] && log "R5 unverifiable (ga-a05uwz): $(basename "$store") — $_r5_unv candidate(s) left untouched (ctx:ready kept, re-checked next sweep) because git gave no trustworthy answer [origin/main unresolved: $_r5_unv_main, stale refs after failed fetch: $_r5_unv_stale, git read error / unjudgeable branch: $_r5_unv_err]"
    [ "$_r5_deferred" -gt 0 ] && log "R5 batch-cap (ga-a05uwz): $(basename "$store") — settled $_r5_acted candidate(s) this sweep, $_r5_deferred deferred to the next (R5_BATCH_MAX=$_r5_cap, paced ${R5_STRIP_PACE_SEC:-0.5}s)"
    # ga-6plfv (AC3, partial/zero-git-risk subset — full merge-ancestry
    # verification deferred, see file header): a closed+ctx:ready bead that
    # STILL carries gate:failed/gate:needs-fix is definitely not "done" — R5's
    # default-to-story:done assumption is exactly wrong here (confirmed live:
    # wa-g1b58, deliberately parked/hard-stopped with gate:failed+gate:needs-fix
    # still attached, got story:done stamped anyway 2026-07-17). Log-only, no
    # notify — this file's convention reserves notify for genuine anomalies, and
    # a backlog of these would otherwise spam every sweep; left for human/Mayor
    # triage (story:done vs story:cancelled) via the follow-up audit bead.
    for id in $(printf '%s' "$_r5_list" | jq -r --arg re "$LCJ_CANCEL_RE" \
                '.[] | select(([.labels[]?]|index("story:cancelled"))|not)
                     | select(((.close_reason // "") | test($re; "i")) | not)
                     | select([.labels[]?]|any(test("^gate:failed(:.*)?$|^gate:needs-fix(:.*)?$")))
                     | .id' 2>/dev/null); do
      [ -n "$id" ] || continue
      log "R5 skip-gate-failed (ga-6plfv AC3): $id ($(basename "$store")) — closed+ctx:ready but still carries gate:failed/needs-fix; NOT stamping story:done (not proven delivered), needs human/Mayor triage"
    done
    # ga-hn34: close_reason carries a cancellation/obsolescence keyword but the
    # story:cancelled label was never applied — land on story:cancelled instead of the
    # story:done default (mirrors the R1 cancel-keyword check above).
    for id in $(printf '%s' "$_r5_list" | jq -r --arg re "$LCJ_CANCEL_RE" \
                '.[] | select(([.labels[]?]|index("story:cancelled"))|not)
                     | select((.close_reason // "") | test($re; "i"))
                     | .id' 2>/dev/null); do
      [ -n "$id" ] || continue
      _bead_locked "$id" && { log "R5 skip-locked-cancelled (imp10): $id — advisory lock active"; continue; }
      _strip "$store" "$id" ctx:ready; _strip "$store" "$id" pilot:dispatched; _add "$store" "$id" story:cancelled
      log "R5 ctx-ready-vestigial-cancelled (ga-hn34): $id ($(basename "$store")) — stripped ctx:ready, close_reason matched cancellation keywords, set story:cancelled"; n=$((n+1))
    done

    # R7 (wa-muesb, 3rd recurrence of this leak class: wa-o4kuh, wa-06yog, wa-8yw4i.1): a
    # NON-implementable bead (epic, unrefined, needs-approval, in escalated/in-progress refino, or
    # braked gate:needs-human:*) gets slung to the impl pool (gc.routed_to set + a sling/molecule
    # created) — often because the label lands AFTER routing, or a human/Mayor slings prematurely.
    # `gc hook` then offers it to every worker that spawns: each claims, detects it's
    # non-implementable, drains — burning pool slots in a loop with zero useful work. Self-heals:
    # any bead carrying one of these labels AND active routing/sling/molecule → clear the routing
    # metadata (open it back up if in_progress), and close the sling/molecule (and its steps).
    #
    # ga-rccry (2026-08-06): the refino family used to be matched by a BROAD prefix
    # (^refino:|^auto-refino:) that also caught bookkeeping/terminal labels never meant to
    # block implementability — refino:creator-swept (creation-sweep accounting, ~94% of what
    # the old prefix captured in a live count) and refino:done (refino JUST FINISHED, i.e. the
    # bead is BY DEFINITION implementable — clearing its route was the bug's most damning
    # symptom). Fixed by enumerating the labels that actually indicate a blocked refino state
    # instead of excluding the ones that don't: a denylist silently misclassifies any future
    # accounting label as blocking; an allowlist defaults new labels to non-blocking.
    # ga-8lrud: ^ctx:thin$|^story:triage$ added — both are canonical UNREFINED
    # (scripts/bead_state.py) but were absent from this enumeration. Measured
    # live 2026-08-10: 19 HQ + 3 whatsapp_automation beads carry ctx:thin with
    # gc.routed_to still set (all closed or open-unassigned, none in_progress —
    # low-risk: this only clears stale routing metadata / closes orphaned
    # slings, never touches a live worker). Kept as a hardcoded mirror rather
    # than a live python3 fetch (unlike R4/R8's _park_vocab_json): this
    # enumeration already combines FOUR different canonical buckets (UNREFINED,
    # ATHOS_TURN's story:needs-approval, the janitor-specific auto-refino:
    # escalated, and gate:needs-human*) that don't correspond to any single
    # bead_state.py set, and --all can return hundreds of rows per store where
    # R4/R8's candidate sets are a handful — a per-row python3 dispatch here
    # would be materially more expensive for no correctness gain over a
    # hand-verified literal mirror.
    # ga-ehwjvf (2026-08-15): single source of truth for the "non-implementable"
    # label regex — referenced by BOTH the candidate query below AND the
    # story:approved contradiction check inside the loop. A second hand-copied
    # regex there would be exactly the drift class this file keeps re-discovering
    # (see R8's canonical-park-vocabulary rationale above for the same lesson).
    local R7_NONIMPL_RE='^story:epic$|^story:unrefined$|^story:needs-approval$|^story:refino-|^story:refinement-in-progress$|^refino:policy-gap$|^refino:info-gap$|^auto-refino:escalated$|^gate:needs-human(:.*)?$|^ctx:thin$|^story:triage$'
    local non_imp_beads
    non_imp_beads=$("$BD" -C "$store" list --all --json 2>/dev/null \
                    | jq -r --arg re "$R7_NONIMPL_RE" '.[] | select([.labels[]?] | any(test($re)) ) | .id' 2>/dev/null)
    for id in $non_imp_beads; do
      [ -n "$id" ] || continue
      case "$_gate_active" in
        *"$_GATE_UNKNOWN_SENTINEL"*) log "R7 skip-gate-unknown: $id — gate-active query failed this sweep, treating as protected (fail-safe, ga-ibz0)"; continue ;;
        *" $id "*) log "R7 skip-gate-active: $id ($(basename "$store")) — active/pending gate marker, protected (ga-ibz0)"; continue ;;
      esac
      _bead_locked "$id" && { log "R7 skip-locked: $id — advisory lock active"; continue; }

      local bead_json; bead_json=$("$BD" -C "$store" show "$id" --json 2>/dev/null)
      local routed_to; routed_to=$(echo "$bead_json" | jq -r 'if type=="array" then .[0] else . end | (.metadata // {})["gc.routed_to"] // ""' 2>/dev/null)
      local status; status=$(echo "$bead_json" | jq -r 'if type=="array" then .[0] else . end | .status // ""' 2>/dev/null)
      local mutated=0

      # ga-egd5av (2026-08-15): grace period — a bead updated very recently
      # is left alone THIS sweep even though it already carries a
      # non-implementable label. Same rationale and same shape as
      # R3_GRACE_MIN above (a fast sweep racing a legitimate, very-recent
      # state change): R7 sweeps run every ~1-2min (observed live), and a
      # human/Mayor resolving a circuit-break (clear gate:needs-human,
      # re-set gc.routed_to) is exactly the kind of fresh, deliberate write
      # this race clobbers. Measured live: wa-uknuq's gc.routed_to (freshly
      # set by the Mayor) was wiped by R7 ~100s after inflight-reclaim-guard
      # re-added gate:needs-human on a stale reclaim-count replay
      # (ga-egd5av — see that fix in inflight-reclaim-guard.py for the root
      # cause of the relabel; R7 was correct given the label it saw, but had
      # zero opportunity to distinguish "this route was just set on purpose"
      # from "this route has been stale for hours"). A short grace window
      # buys exactly that distinction cheaply: a genuinely-stale
      # non-implementable bead (R7's real target) clears this cutoff by
      # definition and is cleared as before; a real fresh circuit-break
      # still gets cleared, just on a later sweep instead of losing a race a
      # human has no way to win.
      #
      # THIRD STATE: missing/unparseable updated_at fails OPEN (proceed with
      # the pre-existing behavior), not closed. This is deliberately NOT the
      # same choice as the labels_json fail-safe a few lines below — and that
      # asymmetry is safe, not inconsistent, for two independent reasons: (1)
      # `updated_at` is a NOT NULL, DEFAULT-generated column (see `issues`
      # schema) — a real `bd show` response always carries it; this branch is
      # reachable in practice only from a minimal test fixture that never set
      # it, never from a genuinely-corrupt production read. (2) Even in the
      # hypothetical case bead_json itself came back broken, THIS check
      # reuses that same bead_json rather than issuing its own fresh read, so
      # a broken read leaves `routed_to`/`status` empty too — and the
      # PRE-EXISTING labels_json fail-safe immediately below independently
      # catches exactly that case and skips the mutation regardless of what
      # this check decided. Failing open here only means "this ADDITIONAL
      # layer of protection didn't activate," never "all protection was
      # bypassed."
      R7_GRACE_MIN="${R7_GRACE_MIN:-5}"
      local updated_epoch
      updated_epoch=$(echo "$bead_json" | jq -r 'if type=="array" then .[0] else . end | ((.updated_at // .created_at // "") | fromdateiso8601?) // empty' 2>/dev/null)
      if [ -n "$updated_epoch" ]; then
        local _r7_cutoff=$(( $(date +%s) - R7_GRACE_MIN * 60 ))
        if [ "$updated_epoch" -gt "$_r7_cutoff" ] 2>/dev/null; then
          log "R7 skip-fresh (ga-egd5av, <${R7_GRACE_MIN}m old): $id ($(basename "$store")) — updated too recently to safely clear routing; a later sweep re-checks"
          continue
        fi
      fi

      # ga-ehwjvf (2026-08-15): story:approved contradicts every label in
      # $R7_NONIMPL_RE — a bead can be re-labelled story:approved (implementable)
      # while a stale story:unrefined/needs-approval/refino-escalado/etc. from an
      # earlier stage is never stripped (measured live: wa-v89e3.9 carried both
      # story:approved AND story:unrefined at once). R7 used to resolve that
      # CONTRADICTION unilaterally — clear the route, same as any other
      # non-implementable bead — while pilot-missing-route-watchdog.sh resolves
      # the SAME contradiction the OPPOSITE way (story:approved with no route is
      # a bug to alert on): Mayor re-routes, R7 clears again, forever (two
      # identical mails observed live, ga-wisp-od7ly53/q8ifza4). The fix is not
      # "R7 is wrong" — a bead with ONLY a non-implementable label and no
      # story:approved must still be cleared exactly as before (see the
      # t-unrefined/t-refinement/etc. fixtures below, unchanged). The fix is
      # DETECTING the contradiction and signaling instead of silently picking a
      # side: leave routing/molecule/sling completely untouched, stamp a
      # distinguishable label + log line naming every conflicting label, and
      # move on — never trade the routing loop for a per-sweep alert loop (this
      # runs at most once per bead per sweep, same as every other R7 outcome).
      # FAIL-SAFE (mirrors _GATE_UNKNOWN_SENTINEL above): every id in $non_imp_beads
      # was already proven to carry ≥1 non-implementable label by the candidate
      # query, so a labels_json read that comes back empty/unparseable here is a
      # DESYNC signal, not "no labels" — treating it as "no story:approved" would
      # fall through to the OLD clear-the-route behavior on exactly the read
      # failure this fix cannot afford to guess wrong on. Skip the bead entirely
      # this sweep instead (next sweep retries) — same shape as R3/R7's existing
      # gate-active fail-safe, applied to this new read.
      local labels_json
      if ! labels_json=$(echo "$bead_json" | jq -c 'if type=="array" then .[0] else . end | (.labels // [])' 2>/dev/null) || [ -z "$labels_json" ] || [ "$labels_json" = "[]" ]; then
        log "R7 skip-unreadable-labels (ga-ehwjvf fail-safe): $id ($(basename "$store")) — could not confirm labels this sweep (desync: candidate query found a match but the per-bead read came back empty), skipping mutation rather than risk clearing an approved bead's route"
        continue
      fi
      if printf '%s' "$labels_json" | jq -e 'any(. == "story:approved")' >/dev/null 2>&1; then
        local conflict_labels; conflict_labels=$(printf '%s' "$labels_json" | jq -r --arg re "$R7_NONIMPL_RE" '[.[] | select(test($re))] | join(",")' 2>/dev/null)
        _add "$store" "$id" lifecycle:label-conflict
        log "R7 label-conflict (ga-ehwjvf): $id ($(basename "$store")) — story:approved contradicts [$conflict_labels], route left untouched, signaling only"
        n=$((n+1))
        continue
      fi

      # 1. Clear routing metadata if set
      if [ -n "$routed_to" ] && [ "$routed_to" != "null" ]; then
        _unset_metadata "$store" "$id" "gc.routed_to" "gc.session_name" "gc.work_dir"
        if [ "$status" = "in_progress" ]; then
          _open "$store" "$id"
          # Same intentional-hold convention R4 already uses (its != "mayor" exclusion above):
          # don't strip an assignee that IS "mayor". Without this, reopening leaves
          # status=open + assignee=<worker> — the exact incoherent "phantom card" state this
          # whole janitor exists to prevent (see file header) — and R4 won't clean it up after
          # the fact here, since these non-implementable beads (epic/unrefined/refino-escalated/
          # gate:needs-human) typically carry neither story:approved nor ctx:ready, R4's own triggers.
          local assignee; assignee=$(echo "$bead_json" | jq -r 'if type=="array" then .[0] else . end | .assignee // ""' 2>/dev/null)
          if [ -n "$assignee" ] && [ "$assignee" != "mayor" ]; then
            _unassign "$store" "$id"
          fi
        fi
        mutated=1
      fi

      # 2. Find and close molecules (via metadata)
      local metadata_mol_id; metadata_mol_id=$(echo "$bead_json" | jq -r 'if type=="array" then .[0] else . end | (.metadata // {}).molecule_id // ""' 2>/dev/null)
      if [ -n "$metadata_mol_id" ] && [ "$metadata_mol_id" != "null" ]; then
        local m_status; m_status=$("$BD" -C "$store" show "$metadata_mol_id" --json 2>/dev/null | jq -r 'if type=="array" then .[0] else . end | .status // ""' 2>/dev/null)
        if [ "$m_status" = "open" ] || [ "$m_status" = "in_progress" ]; then
          _close_bead "$store" "$metadata_mol_id" "Closed by lifecycle-coherence-janitor: parent bead is non-implementable"
          local child_id
          for child_id in $("$BD" -C "$store" list --parent "$metadata_mol_id" --status open,in_progress --json 2>/dev/null | jq -r '.[].id' 2>/dev/null); do
            [ -n "$child_id" ] || continue
            _close_bead "$store" "$child_id" "Closed by lifecycle-coherence-janitor: parent molecule closed"
          done
          mutated=1
        fi
      fi

      # 3. Find and close molecules (via gc.var.issue query)
      local mol_id
      for mol_id in $("$BD" -C "$store" list -t molecule --metadata-field gc.var.issue="$id" --status open,in_progress --json 2>/dev/null | jq -r '.[].id' 2>/dev/null); do
        [ -n "$mol_id" ] || continue
        _close_bead "$store" "$mol_id" "Closed by lifecycle-coherence-janitor: parent bead is non-implementable"
        local child_id
        for child_id in $("$BD" -C "$store" list --parent "$mol_id" --status open,in_progress --json 2>/dev/null | jq -r '.[].id' 2>/dev/null); do
          [ -n "$child_id" ] || continue
          _close_bead "$store" "$child_id" "Closed by lifecycle-coherence-janitor: parent molecule closed"
        done
        mutated=1
      done

      # 4. Find and close slings. $bid is regex-escaped (rxesc) before use in test() — bead ids
      # can contain literal dots (e.g. wa-8yw4i.1); unescaped, "." is regex any-char and would
      # false-positive match an unrelated sibling id differing by exactly one character.
      # SAFETY (wa-muesb, corrected after gate_run=ga-wisp-05leh8 FAIL): a bare dependency-link
      # check with no type/issue_type filter closes ANY open dependent of the target — including
      # a real in-progress child story (parent-child) or a bug that merely tracks/relates to an
      # unrefined story (discovered-from/related), not just disposable wrappers (confirmed live:
      # wa-tpr3t depends on wa-ffg4c via discovered-from and is a real P0 bug, not a wrapper).
      # `gc sling` (see --help) auto-creates a coordination wrapper unless --no-convoy/--owned is
      # passed: issue_type=convoy, title "sling-<target-id>", linked via dependency type "tracks"
      # (confirmed against live beads, e.g. wa-0w6ig/wa-zbnb5/wa-vmhza). This is the SAME wrapper
      # signature quality-gate-dispatcher.sh's merge-boundary reaper (ga-dcclose) already uses to
      # safely auto-close coordination beads — mirrored here rather than inventing a new rule.
      # Gate the whole find (title OR dependency match) on that signature so a same-named or
      # dependency-linked REAL story/bug is never touched. Also fixes a latent bug: dependency
      # objects carry `depends_on_id` (confirmed via live data), never `.id` — the old
      # `.dependencies[]?.id` reference was always null, so the dependency-match arm never fired.
      local sling_id
      for sling_id in $("$BD" -C "$store" list --status open,in_progress --json 2>/dev/null \
                       | jq -r --arg bid "$id" '
                           def rxesc: gsub("(?<c>[.^$*+?()\\[\\]{}|\\\\])"; "\\\(.c)");
                           ($bid | rxesc) as $ebid
                           | .[] | select(.id != $bid)
                           | select(((.issue_type // .type // "") == "convoy") or (((.id // "") | startswith("dc-"))))
                           | select(
                               (.title // "" | test("^sling-" + $ebid + "$|^(build story|fix bug|build|fix|implement)\\s+" + $ebid + "$"; "i")) or
                               ([.dependencies[]? | select((.type // "") == "tracks") | .depends_on_id] | any(. == $bid))
                             ) | .id' 2>/dev/null); do
        [ -n "$sling_id" ] || continue
        _close_bead "$store" "$sling_id" "Closed by lifecycle-coherence-janitor: parent bead is non-implementable"
        mutated=1
      done

      if [ "$mutated" -eq 1 ]; then
        log "R7 non-implementable-cleanup: $id ($(basename "$store")) — cleared routing metadata, closed sling/molecule"
        n=$((n+1))
      fi
    done

    # R8 (ga-ipm4): PARK and ARM are orthogonal states that must never coexist. A bead
    # carrying an arm label (exec:auto or ctx:ready) that is ALSO parked (needs-human,
    # pool:refused:<any reason>, or story:blocked) must have the arm labels stripped —
    # parking is a deliberate human/dog decision that must survive automated
    # re-classification (same lesson as R4's bare+colon-suffixed gate:needs-human fix,
    # here applied to a different label family). No status filter: the invariant is
    # unconditional, not just for open beads. Confirmed live: ga-66wc carried
    # needs-human + pool:refused:engine-rebuild-required alongside ctx:ready + exec:auto
    # simultaneously; context-check-dispatcher.sh (separately fixed, ga-ipm4) re-added
    # the arm labels on its next ~10min sweep the moment a human/dog stripped them,
    # because a stripped bead has no ctx:* label left and looks unjudged again — 17+
    # dog sessions re-claimed and re-confirmed the same refused verdict over 11 hours.
    # Only the arm labels are stripped; the park labels are the correct, intended state
    # and are left untouched. Strip-only footprint (no status/assignee mutation), so —
    # like R1/R2/R5/R6 — this does NOT consult _gate_active_beads (that check is
    # reserved for R3/R7's status-flip/close mutations); it DOES honor the advisory
    # lock, matching R4-R7.
    # ga-8lrud: the 3-signal check below is now UNIONED with the canonical park
    # vocabulary ($_park_vocab, see definition above) — needs-human/story:blocked/
    # pool:refused:* stay as an explicit OR-clause (redundant with canonical but
    # harmless, and keeps the fail-open fallback behavior IDENTICAL to before
    # this change when $_park_vocab degrades to {}). Measured live 2026-08-10:
    # 14+ HQ beads + 3+ whatsapp_automation beads carry ctx:ready/exec:auto
    # together with a canonical park label this 3-signal check missed (see the
    # full rationale on _park_vocab_json above).
    _r8_seen=" "
    for _armlbl in exec:auto ctx:ready; do
      for id in $("$BD" -C "$store" list -l "$_armlbl" --json -n 0 2>/dev/null \
                  | jq -r --argjson pv "$_park_vocab" '.[] | ([.labels[]?]) as $l
                          | select($l | any(
                              . as $lbl
                              | ($lbl == "needs-human") or ($lbl == "story:blocked") or ($lbl | test("^pool:refused:"))
                                or ((($pv.exact // []) | index($lbl)) != null)
                                or (($pv.prefixes // []) | any(. as $p | $lbl | startswith($p)))
                            ))
                          | .id' 2>/dev/null); do
        [ -n "$id" ] || continue
        case "$_r8_seen" in *" $id "*) continue ;; esac
        _r8_seen="$_r8_seen$id "
        _bead_locked "$id" && { log "R8 skip-locked: $id — advisory lock active"; continue; }
        _strip "$store" "$id" exec:auto
        _strip "$store" "$id" ctx:ready
        log "R8 park-arm-invariant (ga-ipm4): $id ($(basename "$store")) — parked bead carried exec:auto/ctx:ready, stripped both"; n=$((n+1))
      done
    done

    # R9 (ga-hqvel): pilot:dispatched / pilot:dispatching + status=closed → strip the claim
    # label(s). R1 already strips pilot:dispatched off closed beads that carry story:in-flight
    # or story:approved — but the Pilot stamps pilot:dispatched/pilot:dispatching the MOMENT it
    # claims a candidate, before the bead ever reaches story:in-flight, and a bead can close
    # (delivery-task reconciler, gate-dispatcher direct-close) without ever crossing that
    # threshold. R1's `-l story:in-flight`/`-l story:approved` queries never see that shape, so
    # the claim label lived forever — same leak class as R5's ctx:ready gap, one label family
    # over. MEASURED live (ga-hqvel, 2026-09-04): 209 whatsapp_automation + 26 hq +
    # 9 property_scrapers closed beads stuck this way (244 total; repro case wa-po5iq — closed,
    # gate:passed, merge-verified by the delivery-task reconciler's own close_reason, still
    # carrying pilot:dispatched with no story:in-flight/story:approved ever set).
    # Unlike R1/R5, no story:done/story:cancelled stamp is needed here: pilot:dispatched/
    # pilot:dispatching are pure Pilot-internal claim bookkeeping, not a lifecycle-stage label
    # the painel's column bucketing keys off — _closed_bead_belongs_in_done (painel_visibilidade.py)
    # decides Done-column membership from close_reason alone, never from this label. Confirmed by
    # reading the LIVE deployed painel (painel-prod, not just the source tree — the three trees
    # can diverge): every raw_board fetch path for the in-flight/approved/triagem columns already
    # filters --status to exclude closed, so a closed bead cannot re-enter any of those columns
    # via label alone; this rule is pure hygiene (stop the label count from growing + clear the
    # existing backlog), not a rendering fix for a currently-reachable code path.
    for _dlbl in pilot:dispatched pilot:dispatching; do
      for id in $("$BD" -C "$store" list -l "$_dlbl" --status closed --json -n 0 2>/dev/null | jq -r '.[].id' 2>/dev/null); do
        [ -n "$id" ] || continue
        _bead_locked "$id" && { log "R9 skip-locked: $id — advisory lock active"; continue; }
        _strip "$store" "$id" "$_dlbl"
        log "R9 closed-dispatched-vestigial (ga-hqvel): $id ($(basename "$store")) — stripped $_dlbl"; n=$((n+1))
      done
    done
  done
  # ga-51sbkb: prune R4's ledger to only the beads that were STILL a
  # provably-dead-and-past-grace candidate on THIS sweep — a bead that
  # resolved live/unknown, got reassigned/relabeled/closed, or fell inside
  # the update-grace this time round loses any count it had accumulated
  # before. Only a run of CONSECUTIVE candidacy should ever reach
  # R4_CONFIRM_THRESHOLD (mirrors orphan-sweep.sh's own ledger-prune step).
  _r4_counts=$(echo "$_r4_counts" | jq --argjson keep "$_r4_candidates" \
      'to_entries | map(select(.key as $k | $keep[$k] != null)) | from_entries' 2>/dev/null) || _r4_counts='{}'
  echo "$_r4_counts" > "$R4_LEDGER" 2>/dev/null || true
  # CRITICAL: Dolt auto-commit is OFF (dolt.auto-commit=off). A `bd label remove`/`update` writes
  # to the WORKING SET but does NOT commit — so OTHER processes that read committed HEAD (the
  # painel's `bd list`, a fresh bd) never see the change, and the phantom card persists despite
  # this janitor running. We MUST commit, or the normalization is invisible to exactly the reader
  # it exists to fix. (Diagnosed 2026-06-22: stripped labels stayed visible to the painel until an
  # explicit `bd dolt commit`.)
  if [ "$n" -gt 0 ] && [ "$LCJ_DRY_RUN" != "1" ]; then
    for store in $LCJ_STORES; do
      [ -d "$store" ] || continue
      "$BD" -C "$store" dolt commit -m "lifecycle-coherence-janitor: persist label/status normalization" >/dev/null 2>&1 || true
    done
    log "committed Dolt working set across stores (auto-commit is off → uncommitted strips stay invisible to the painel)"
  fi
  log "sweep complete: normalized $n bead(s)$([ "$LCJ_DRY_RUN" = "1" ] && echo ' (DRY)')"
  return 0
}

# ── selftest (hermetic bd shim records actions; no real beads touched) ─────────
if [ "${1:-}" = "--selftest" ]; then
  PASS=0; FAIL=0; ok(){ PASS=$((PASS+1)); echo "  ✓ $1"; }; bad(){ FAIL=$((FAIL+1)); echo "  ✗ $1"; }
  TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
  ACT="$TMP/actions"; : > "$ACT"
  # r4-asg: open story:approved with stale assignee (no story:in-flight/exec:manual/gate:needs-human/story:blocked)
  # r4-human: same shape as r4-asg but ALSO carries gate:needs-human:foo — must be EXCLUDED (regression
  #           for the original exact-match bug: index("gate:needs-human") never matches a colon-suffixed label)
  # r4-human-bare: same shape but carries the BARE gate:needs-human label (no suffix) — must ALSO be
  #           EXCLUDED (regression for gate_run=ga-wisp-05leh8: a colon-only test("^gate:needs-human:")
  #           traded one gap for another, missing the bare form production code actually writes)
  # ga-6plfv/ga-u8e55 (2026-07-18) R4 liveness fixtures — regression coverage for the incident
  # itself: R4 was re-enabled 2026-07-17 with NO session-liveness check and ripped live crews'
  # assignees every sweep. Fake session roster (see the "gc" shim below) has exactly two entries:
  # "crew-live" (state:active) and "crew-ambiguous" (an unrecognized state string). "mila-wa" (used
  # by r4-asg/r4-human/r4-human-bare above) deliberately does NOT appear in that roster, so it stays
  # provably-dead and those fixtures' existing cleared/excluded assertions are unchanged by this fix.
  # r4-live: same shape as r4-asg but assignee="crew-live" (a LIVE session) — R4 must NOT clear it.
  #          This is the direct regression test: this fixture would have caught ga-6plfv before it
  #          shipped (assignee present, no protecting label, but liveness says "leave it alone").
  # r4-ambiguous: assignee="crew-ambiguous" (a session that exists but whose state matches neither
  #          the live nor the dead vocabulary) — R4 must NOT clear it either (fail-safe: unknown is
  #          not proof of death, matches claimant_provably_dead()'s own documented contract).
  # r4-deacon: assignee="deacon" — R4's own jq prefilter only ever excluded the literal "mayor", not
  #          "deacon"; the liveness check's is_coordinator() closes that gap as a side effect — must
  #          NOT be cleared regardless of what (if anything) "deacon" resolves to in the roster.
  # r5: closed ctx:ready without story:done (R5 target)
  # r5-locked: closed ctx:ready with an advisory lock (imp10 — must be SKIPPED by R5)
  # r5-gate-failed (ga-6plfv AC3, partial fix): closed+ctx:ready but STILL carries gate:failed +
  #          gate:needs-fix — must NOT get story:done stamped (wa-g1b58's exact live shape: parked/
  #          hard-stopped, not delivered). Log-only skip, no story:cancelled/story:done mutation.
  # AC3 (ga-to242) fixtures — R5 must now verify git-ancestry before stamping story:done:
  # r5m: candidate branch fix/r5m-some-fix IS an ancestor of origin/main → story:done (merged path)
  # r5s: candidate branch fix/r5s-some-fix EXISTS on origin but is NOT an ancestor → left alone,
  #      logged "skip-stranded", notified once (the wa-g1b58 false-close shape)
  # r5u: NO branch matches any naming convention → ga-a05uwz: ONLY ctx:ready is stripped (no
  #      story:done — nothing proves it merged; the bead is closed, so the strip dispatches nothing),
  #      logged once, no notify. The old "left alone" behaviour re-verified it every sweep forever.
  # r5-donevest: closed + ctx:ready + story:done (ga-a05uwz) — already done, only the leftover
  #      ctx:ready zombie remains → stripped with NO git verification and nothing else touched.
  # r9dot.1: dot-escaping regression (mirrors R7's wa-8yw4i.1/sling-8yw4iX1 pair) — its REAL
  #      branch fix/r9dot.1-real is UNMERGED (stranded); a DECOY branch fix/r9dotX1-decoy
  #      (literal X where r9dot.1 has a literal dot) IS merged. If the dot were treated as
  #      ERE any-char instead of a literal, the decoy would wrongly match and r9dot.1 would
  #      be misreported "merged" instead of "stranded". (Named r9, not r5-prefixed, so its
  #      id does not itself collide with the bare "r5" fixture's own delimiter match — "r5"
  #      is a literal prefix of "r5-dot...", which DOES spuriously match "fix/r5-dot...-*"
  #      branches; verified empirically before picking this naming.)
  # r5's own AC3 branch is fix/r5-legacy-fix (merged) — added so the pre-existing "r5 →
  # story:done" assertion still holds under the new merge-gated R5.
  # R8 fixtures (ga-ipm4, park+arm invariant): r8-parked-auto (exec:auto+pool:refused:<reason>),
  # r8-parked-auto2 (exec:auto+a DIFFERENT pool:refused:<reason> suffix — proves prefix
  # genericity), r8-parked-ready (ctx:ready+needs-human), r8-parked-both (BOTH arm labels+
  # story:blocked — dedup guard: must be processed exactly once, not once per arm-label pass),
  # r8-locked (ctx:ready+needs-human, advisory-locked — must be SKIPPED like R4-R7),
  # r8-clean-auto/r8-clean-ready (arm label, no park label — must be left alone).
  # r8-flag-only (ga-58bnot: BOTH arm labels+needs-label-review — a heuristic keyword
  # flag, not a confirmed park reason — must be left alone, same as r8-clean-*).
  # R7 fixtures (list --all): 3 historical recurrences (wa-o4kuh epic+molecule, wa-06yog
  # needs-approval+sling, wa-8yw4i.1 in-progress escalated-refino+molecule+step+sling — id has a
  # literal dot to regression-test regex-escaping) + one bead per remaining exclusion label
  # (t-unrefined/t-refinement/t-refino/t-auto/t-human/t-human-bare) + t-valid (a genuinely
  # in-flight bead that R7 must NEVER touch). sling-8yw4iX1 is a DECOY sibling whose title differs
  # from wa-8yw4i.1 by one character (X vs literal dot) — must NOT close (regression for the
  # sling-regex-escape bug). All three sling-* fixtures now carry issue_type:convoy, matching real
  # `gc sling` wrapper beads (confirmed live: wa-0w6ig/wa-zbnb5/wa-vmhza) — regression fixtures for
  # gate_run=ga-wisp-05leh8's second finding:
  # dep-only-wrap: convoy, title does NOT match the sling-title pattern, found ONLY via a
  #           dependency of type "tracks" pointing at wa-06yog — must close (also regression-tests
  #           the .depends_on_id field-name fix; the old `.dependencies[]?.id` reference was
  #           always null since dependency objects never carry a bare `.id` key).
  # real-tracker-bug: issue_type:bug, linked via the SAME "tracks" dependency type to wa-06yog —
  #           must survive (a bug that merely tracks a non-implementable bead is not a disposable
  #           wrapper; the reviewer's exact cited hazard).
  # real-title-collision: issue_type:bug, title literally "fix wa-06yog" (matches the title regex)
  #           — must survive; the issue_type gate now applies to the title-match arm too, not just
  #           the dependency arm.
  cat > "$TMP/bd" <<SHIM
#!/usr/bin/env bash
a="\$*"
case "\$a" in
  *"list -l story:in-flight --status closed"*)  echo '[{"id":"cl-1"},{"id":"cl-2"},{"id":"cl-byreason","close_reason":"Obsoleto pelo pivo on-device — descomissionamento do Whapi/proxy"}]' ;;
  *"list -l story:approved --status closed"*)   echo '[{"id":"ca-1"},{"id":"ca-cancel","labels":["story:cancelled","story:approved"]},{"id":"ca-byreason","close_reason":"CANCELLED — requirements changed, replaced by ga-xyz"}]' ;;
  *"list -l story:in-flight --status blocked"*) echo '[{"id":"bl-1"}]' ;;
  *"list --status in_progress"*)                echo '[{"id":"ip-noasg","assignee":"","updated_at":"2020-01-01T00:00:00Z"},{"id":"ip-fresh","assignee":"","updated_at":"'"$(date -u '+%Y-%m-%dT%H:%M:%SZ')"'"},{"id":"ip-asg","assignee":"mila-wa"},{"id":"ip-gate-active","assignee":"","updated_at":"2020-01-01T00:00:00Z"}]' ;;
  *"list -l story:approved --status open"*)     echo '[{"id":"r4-asg","assignee":"mila-wa","labels":["story:approved"],"updated_at":"2020-01-01T00:00:00Z"},{"id":"r4-human","assignee":"mila-wa","labels":["story:approved","gate:needs-human:foo"]},{"id":"r4-human-bare","assignee":"mila-wa","labels":["story:approved","gate:needs-human"]},{"id":"r4-live","assignee":"crew-live","labels":["story:approved"]},{"id":"r4-ambiguous","assignee":"crew-ambiguous","labels":["story:approved"]},{"id":"r4-deacon","assignee":"deacon","labels":["story:approved"]},{"id":"r4-canon-blocked","assignee":"mila-wa","labels":["story:approved","blocked:needs-oracle-approval"],"updated_at":"2020-01-01T00:00:00Z"},{"id":"r4-recent-dead","assignee":"mila-wa","labels":["story:approved"],"updated_at":"'"$(date -u '+%Y-%m-%dT%H:%M:%SZ')"'"}]' ;;
  *"list -l ctx:ready --status open"*)          echo '[]' ;;
  *"list -l ctx:ready --status closed"*)        echo '[{"id":"r5","labels":["ctx:ready"]},{"id":"r5-locked","labels":["ctx:ready"]},{"id":"r5-cancel","labels":["ctx:ready","story:cancelled"]},{"id":"r5-byreason","labels":["ctx:ready"],"close_reason":"discontinued: replaced by wa-xyz redesign"},{"id":"r5-gate-failed","labels":["ctx:ready","gate:failed","gate:needs-fix"]},{"id":"r5m","labels":["ctx:ready"]},{"id":"r5s","labels":["ctx:ready"]},{"id":"r5u","labels":["ctx:ready"]},{"id":"r9dot.1","labels":["ctx:ready"]},{"id":"r5mb","labels":["ctx:ready"]},{"id":"r5mm","labels":["ctx:ready"]},{"id":"r5-donevest","labels":["ctx:ready","story:done"]}]' ;;
  *"show r5 "*|*"show r5-locked "*)             echo '[{"id":"r5","labels":["ctx:ready"]}]' ;;
  *"show r5m"*)                                 echo '[{"id":"r5m","labels":["ctx:ready"]}]' ;;
  *"show r5s"*)                                 echo '[{"id":"r5s","labels":["ctx:ready"]}]' ;;
  *"show r5mb"*)                                echo '[{"id":"r5mb","labels":["ctx:ready"]}]' ;;
  *"show r5mm"*)                                echo '[{"id":"r5mm","labels":["ctx:ready"]}]' ;;
  *"show r5u"*)                                 echo '[{"id":"r5u","labels":["ctx:ready"]}]' ;;
  *"show r9dot.1"*)                             echo '[{"id":"r9dot.1","labels":["ctx:ready"]}]' ;;
  # R6 (imp19): r6-exp has an expired held-until; r6-noexp has pilot:held but no expiry
  *"list -l pilot:held"*)                       echo '[{"id":"r6-exp","labels":["pilot:held","pilot:held-until:1000000"]},{"id":"r6-noexp","labels":["pilot:held"]}]' ;;
  *"show r6-exp"*) echo '[{"id":"r6-exp","labels":["pilot:held","pilot:held-until:1000000"]}]' ;;
  *"show r6-noexp"*) echo '[{"id":"r6-noexp","labels":["pilot:held"]}]' ;;
  # R7 (wa-muesb): historical recurrences + one bead per exclusion label + a valid control
  # ga-rccry: t-auto now carries the REAL enumerated blocking label (auto-refino:escalated);
  # t-auto-generic proves a non-enumerated auto-refino:* label is left alone; t-refino-swept/
  # t-refino-done prove bookkeeping/terminal refino labels are left alone; t-refino-combo proves
  # a real blocking label wins over a bookkeeping label on the same bead; t-refino-infogap covers
  # the third enumerated blocker (refino:info-gap, alongside t-refino's refino:policy-gap).
  # ga-6dpoa: t-scope-review carries the scope guard's OWN label (scope:needs-review,
  # never gate:needs-human) — proves the two systems no longer share a label.
  *"list --all"*)                               echo '[{"id":"wa-o4kuh","status":"open","labels":["story:epic"],"metadata":{"gc.routed_to":"pool","molecule_id":"mol-o4kuh"}},{"id":"wa-06yog","status":"open","labels":["story:needs-approval"],"metadata":{"gc.routed_to":"pool"}},{"id":"wa-8yw4i.1","status":"in_progress","assignee":"mila-wa","labels":["story:refino-escalado"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-unrefined","status":"open","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-refinement","status":"open","labels":["story:refinement-in-progress"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-refino","status":"open","labels":["refino:policy-gap"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-refino-infogap","status":"open","labels":["refino:info-gap"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-refino-swept","status":"open","labels":["refino:creator-swept"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-refino-done","status":"open","labels":["refino:done"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-refino-combo","status":"open","labels":["refino:creator-swept","auto-refino:escalated"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-auto","status":"open","labels":["auto-refino:escalated"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-auto-generic","status":"open","labels":["auto-refino:foo"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-human","status":"open","labels":["gate:needs-human:bar"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-human-bare","status":"open","labels":["gate:needs-human"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-scope-review","status":"open","labels":["delivery:partial","gate:passed","scope:needs-review"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-valid","status":"in_progress","labels":["story:in-flight"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-mayor-assigned","status":"in_progress","assignee":"mayor","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}},{"id":"wa-gate-protect","status":"open","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}},{"id":"r7-original-target","status":"open","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-ctxthin","status":"open","labels":["ctx:thin"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-triage","status":"open","labels":["story:triage"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-approved-unrefined","status":"open","labels":["story:approved","story:unrefined"],"metadata":{"gc.routed_to":"pool"}},{"id":"t-fresh-needs-human","status":"open","labels":["gate:needs-human"],"metadata":{"gc.routed_to":"mila-wa"}},{"id":"t-stale-needs-human","status":"open","labels":["gate:needs-human"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show wa-o4kuh"*)                             echo '[{"id":"wa-o4kuh","status":"open","labels":["story:epic"],"metadata":{"gc.routed_to":"pool","molecule_id":"mol-o4kuh"}}]' ;;
  *"show wa-06yog"*)                             echo '[{"id":"wa-06yog","status":"open","labels":["story:needs-approval"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show wa-8yw4i.1"*)                           echo '[{"id":"wa-8yw4i.1","status":"in_progress","assignee":"mila-wa","labels":["story:refino-escalado"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-mayor-assigned"*)                     echo '[{"id":"t-mayor-assigned","status":"in_progress","assignee":"mayor","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-unrefined"*)                          echo '[{"id":"t-unrefined","status":"open","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-approved-unrefined"*)                 echo '[{"id":"t-approved-unrefined","status":"open","labels":["story:approved","story:unrefined"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  # ga-egd5av: t-fresh-needs-human's updated_at is baked in AT SHIM-GENERATION TIME (this
  # heredoc's delimiter is unquoted, same idiom as R3_GRACE_MIN's own live-timestamp fixture
  # above) — always "just now" relative to the grace check the sweep runs moments later.
  # t-stale-needs-human uses the same ancient 2020 date as R3's stale fixtures: proves the
  # grace period does NOT over-protect a genuinely-stale non-implementable bead.
  *"show t-fresh-needs-human"*)                  echo '[{"id":"t-fresh-needs-human","status":"open","labels":["gate:needs-human"],"metadata":{"gc.routed_to":"mila-wa"},"updated_at":"'"$(date -u '+%Y-%m-%dT%H:%M:%SZ')"'"}]' ;;
  *"show t-stale-needs-human"*)                  echo '[{"id":"t-stale-needs-human","status":"open","labels":["gate:needs-human"],"metadata":{"gc.routed_to":"pool"},"updated_at":"2020-01-01T00:00:00Z"}]' ;;
  *"show t-ctxthin"*)                            echo '[{"id":"t-ctxthin","status":"open","labels":["ctx:thin"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-triage"*)                             echo '[{"id":"t-triage","status":"open","labels":["story:triage"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-refinement"*)                         echo '[{"id":"t-refinement","status":"open","labels":["story:refinement-in-progress"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-refino "*)                            echo '[{"id":"t-refino","status":"open","labels":["refino:policy-gap"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-refino-infogap"*)                     echo '[{"id":"t-refino-infogap","status":"open","labels":["refino:info-gap"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-refino-swept"*)                       echo '[{"id":"t-refino-swept","status":"open","labels":["refino:creator-swept"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-refino-done"*)                        echo '[{"id":"t-refino-done","status":"open","labels":["refino:done"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-refino-combo"*)                       echo '[{"id":"t-refino-combo","status":"open","labels":["refino:creator-swept","auto-refino:escalated"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-auto "*)                              echo '[{"id":"t-auto","status":"open","labels":["auto-refino:escalated"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-auto-generic"*)                       echo '[{"id":"t-auto-generic","status":"open","labels":["auto-refino:foo"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-human "*)                             echo '[{"id":"t-human","status":"open","labels":["gate:needs-human:bar"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-human-bare"*)                         echo '[{"id":"t-human-bare","status":"open","labels":["gate:needs-human"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-scope-review"*)                       echo '[{"id":"t-scope-review","status":"open","labels":["delivery:partial","gate:passed","scope:needs-review"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show t-valid"*)                              echo '[{"id":"t-valid","status":"in_progress","labels":["story:in-flight"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show mol-o4kuh"*)                            echo '[{"id":"mol-o4kuh","status":"open"}]' ;;
  *"show mol-8yw4i"*)                            echo '[{"id":"mol-8yw4i","status":"open"}]' ;;
  *"list -t molecule --metadata-field gc.var.issue=wa-8yw4i.1"*) echo '[{"id":"mol-8yw4i","status":"open"}]' ;;
  *"list --parent mol-8yw4i"*)                   echo '[{"id":"step-8yw4i","status":"open"}]' ;;
  *"list --status open,in_progress"*)            echo '[{"id":"sling-wa-06yog","title":"sling-wa-06yog","status":"open","issue_type":"convoy"},{"id":"sling-8yw4i","title":"fix wa-8yw4i.1","status":"open","issue_type":"convoy"},{"id":"sling-8yw4iX1","title":"fix wa-8yw4iX1","status":"open","issue_type":"convoy"},{"id":"dep-only-wrap","title":"tracks wa-06yog work","status":"open","issue_type":"convoy","dependencies":[{"depends_on_id":"wa-06yog","type":"tracks"}]},{"id":"real-tracker-bug","title":"investigate related issue","status":"open","issue_type":"bug","dependencies":[{"depends_on_id":"wa-06yog","type":"tracks"}]},{"id":"real-title-collision","title":"fix wa-06yog","status":"open","issue_type":"bug"}]' ;;
  # Gate-active fixtures (ga-ibz0): gm-r3/gm-sling under gate-status:ready, gm-r7 under
  # gate-status:queued. LCJ_TEST_GATE_FAIL toggles a simulated query failure (fail-safe test).
  # Wildcarded between "list" and "--label" (ga-vm20x): a fixed-substring
  # pattern (no gap) broke the instant _gate_active_beads() gained
  # --include-infra ahead of --label — matching by flag-presence instead of
  # exact adjacency survives the next flag insertion too.
  *"list "*"--label type:quality-gate-marker --label gate-status:ready"*)
    [ "\${LCJ_TEST_GATE_FAIL:-0}" = "1" ] && exit 1
    echo '[{"id":"gm-r3","labels":["type:quality-gate-marker","gate-status:ready","source-bead:ip-gate-active"]},{"id":"gm-sling","labels":["type:quality-gate-marker","gate-status:ready","source-bead:sling-gate-src"]}]' ;;
  *"list "*"--label type:quality-gate-marker --label gate-status:dispatching"*)
    [ "\${LCJ_TEST_GATE_FAIL:-0}" = "1" ] && exit 1
    echo '[]' ;;
  *"list "*"--label type:quality-gate-marker --label gate-status:queued"*)
    [ "\${LCJ_TEST_GATE_FAIL:-0}" = "1" ] && exit 1
    echo '[{"id":"gm-r7","labels":["type:quality-gate-marker","gate-status:queued","source-bead:wa-gate-protect"]}]' ;;
  *"list "*"--label type:quality-gate-marker --label gate-status:claimed"*)
    [ "\${LCJ_TEST_GATE_FAIL:-0}" = "1" ] && exit 1
    echo '[]' ;;
  # Multi-id resolve of the directly-active source beads (ga-lrglm sling→original parity):
  # sling-gate-src's title resolves back to r7-original-target.
  *"show ip-gate-active"*)
    echo '[{"id":"ip-gate-active","title":"gate-active in_progress bead"},{"id":"sling-gate-src","title":"fix bug r7-original-target: gate parity test"},{"id":"wa-gate-protect","title":"gate-active non-implementable bead"}]' ;;
  # Individual per-id shows R7 would issue ONLY if the gate-active skip regresses — real
  # routed_to data here means a regression is caught (not masked by an empty-shim fallback).
  *"show wa-gate-protect"*)     echo '[{"id":"wa-gate-protect","status":"open","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  *"show r7-original-target"*)  echo '[{"id":"r7-original-target","status":"open","labels":["story:unrefined"],"metadata":{"gc.routed_to":"pool"}}]' ;;
  # R8 (ga-ipm4): park+arm invariant. r8-parked-auto (exec:auto + pool:refused:<reason>),
  # r8-parked-auto2 (exec:auto + a DIFFERENT pool:refused:<reason> suffix, proves prefix
  # genericity, not a single hardcoded reason string), r8-parked-ready (ctx:ready +
  # needs-human), r8-parked-both (BOTH arm labels + story:blocked — one bead, one pass,
  # dedup guard), r8-locked (ctx:ready + needs-human, advisory-locked — must be skipped),
  # r8-clean-auto/r8-clean-ready (arm label, no park label — must be left alone).
  # r8-flag-only (ga-58bnot, wa-ycawt): BOTH arm labels + needs-label-review — the
  # approved-state-reconciler.py keyword-flag label, NOT a confirmed park reason
  # (bead_state.py's PARK_EXACT no longer includes it, see its own comment) — must be
  # left alone exactly like r8-clean-auto/r8-clean-ready, never stripped.
  *"list -l exec:auto --json"*)
    echo '[{"id":"r8-parked-auto","labels":["exec:auto","pool:refused:engine-rebuild-required"]},{"id":"r8-parked-auto2","labels":["exec:auto","pool:refused:some-other-reason"]},{"id":"r8-parked-both","labels":["exec:auto","ctx:ready","story:blocked"]},{"id":"r8-clean-auto","labels":["exec:auto","lane:small"]},{"id":"r8-parked-canon-exact","labels":["exec:auto","framework:engine"]},{"id":"r8-parked-canon-prefix","labels":["exec:auto","pilot:refused-reason:engine-rebuild-required"]},{"id":"r8-flag-only","labels":["exec:auto","ctx:ready","story:approved","needs-label-review"]}]' ;;
  *"list -l ctx:ready --json"*)
    echo '[{"id":"r8-parked-ready","labels":["ctx:ready","needs-human"]},{"id":"r8-parked-both","labels":["exec:auto","ctx:ready","story:blocked"]},{"id":"r8-locked","labels":["ctx:ready","needs-human"]},{"id":"r8-clean-ready","labels":["ctx:ready","lane:small"]},{"id":"r8-parked-canon-blockedon","labels":["ctx:ready","blocked-on:wa-d9a0j"]},{"id":"r8-flag-only","labels":["exec:auto","ctx:ready","story:approved","needs-label-review"]}]' ;;
  # R9 (ga-hqvel): closed+pilot:dispatched / closed+pilot:dispatching → strip. r9pd-closed
  # and r9pding-closed prove each label family independently; r9pd-locked (advisory-locked,
  # see lock-planting below) proves R9 honors the same lock convention as R3-R8.
  *"list -l pilot:dispatched --status closed"*)
    echo '[{"id":"r9pd-closed","labels":["pilot:dispatched"]},{"id":"r9pd-locked","labels":["pilot:dispatched"]}]' ;;
  *"list -l pilot:dispatching --status closed"*)
    echo '[{"id":"r9pding-closed","labels":["pilot:dispatching"]}]' ;;
  # R6 held-until-alone (ga-eplel5u): the one unfiltered \`list --json -n 0\` (every non-closed bead) the new R6 block reads — the old
  # R6 reads \`list -l pilot:held\`. r6a-exp: one EXPIRED stamp alone; r6a-exp2: two expired + an ordinary label; r6a-live: a live
  # stamp alone (a hold by itself); r6a-mixed: expired + live (the MAX decides); r6a-unreadable: a stamp with no epoch (cannot tell);
  # r6a-exp-unreadable: expired + unreadable (derive() drops every stamp); r6a-with-held: has pilot:held (the OLD loop's bead, not this
  # block's); r6a-locked: expired, advisory-locked; r6a-none / r6a-nolabels: nothing to prune; r6a-nonstr: an expired stamp next to a
  # number and a null (a malformed entry must not take the store's R6 down). LCJ_TEST_R6A_FAIL=1 → bd fails,
  # =garbage → bd prints no JSON.
  *"list --json -n 0"*)
    [ "\${LCJ_TEST_R6A_FAIL:-0}" = "1" ] && exit 1
    [ "\${LCJ_TEST_R6A_FAIL:-0}" = "garbage" ] && { echo 'not json at all'; exit 0; }
    echo '[{"id":"r6a-exp","labels":["pilot:held-until:1000000"]},{"id":"r6a-exp2","labels":["lane:small","pilot:held-until:1000000","pilot:held-until:1000001"]},{"id":"r6a-live","labels":["pilot:held-until:$(( $(date +%s) + 86400 ))"]},{"id":"r6a-mixed","labels":["pilot:held-until:1000000","pilot:held-until:$(( $(date +%s) + 86400 ))"]},{"id":"r6a-unreadable","labels":["pilot:held-until:soon"]},{"id":"r6a-exp-unreadable","labels":["pilot:held-until:1000000","pilot:held-until:soon"]},{"id":"r6a-with-held","labels":["pilot:held","pilot:held-until:1000000"]},{"id":"r6a-locked","labels":["pilot:held-until:1000000"]},{"id":"r6a-none","labels":["lane:small"]},{"id":"r6a-nolabels"},{"id":"r6a-nonstr","labels":["pilot:held-until:1000000",5,null]}]' ;;
  *"label remove"*|*"label add"*|*"update"*|*"dolt commit"*|*"undefer"*) echo "\$a" >> "$ACT" ;;
  *) echo '[]' ;;
esac
SHIM
  chmod +x "$TMP/bd"
  NOTIFY_LOG="$TMP/notify.log"
  cat > "$TMP/notify" <<NOTIFYSHIM
#!/usr/bin/env bash
echo "\$*" >> "${TMP}/notify.log"
NOTIFYSHIM
  chmod +x "$TMP/notify"
  # ga-6plfv: fake session roster for R4's liveness check. "crew-live" is active
  # (must protect r4-live), "crew-ambiguous" carries a state in neither the live
  # nor dead vocabulary (must ALSO protect r4-ambiguous — fail-safe). "mila-wa"
  # and "deacon" deliberately do NOT appear here: mila-wa must still resolve
  # provably-dead (absent from the roster, matching the pre-fix r4-asg/r4-human/
  # r4-human-bare assertions below), and deacon must be protected regardless of
  # roster contents (is_coordinator() short-circuits before any session lookup).
  # _provably_dead() runs the REAL reclaim_liveness.py/claimant_provably_dead()
  # against this fake roster — only `gc session list` itself is shimmed, so the
  # selftest exercises the actual canonical liveness logic, not a re-mocked copy.
  cat > "$TMP/gc" <<'GCSHIM'
#!/usr/bin/env bash
case "$*" in
  *"session list --json"*) echo '{"sessions":[{"id":"sess-1","name":"crew-live","session_name":"crew-live","state":"active","closed":false},{"id":"sess-2","name":"crew-ambiguous","session_name":"crew-ambiguous","state":"paused-unknown-state","closed":false}]}' ;;
  *) echo '{}' ;;
esac
GCSHIM
  chmod +x "$TMP/gc"
  # AC3 (ga-to242) git shim: for-each-ref always returns the full fixed branch set (real
  # git for-each-ref takes no bead-id filter — _resolve_bead_branches does the grep
  # filtering); rev-parse/merge-base respond per-branch so each fixture gets an
  # independent merged/unmerged/missing verdict.
  cat > "$TMP/git" <<GITSHIM
#!/usr/bin/env bash
a="\$*"
case "\$a" in
  *"for-each-ref"*)
    echo "origin/fix/r5-legacy-fix"
    echo "origin/fix/r5m-some-fix"
    echo "origin/fix/r5s-some-fix"
    echo "origin/fix/r9dot.1-real"
    echo "origin/fix/r9dotX1-decoy"
    echo "origin/fix/r5mb-attempt1"
    echo "origin/fix/r5mb-attempt2"
    echo "origin/fix/r5mm-attempt1"
    echo "origin/fix/r5mm-attempt2"
    echo "origin/fix/gfs-stranded"
    ;;
  *"fetch"*) exit 0 ;;
  *"origin/main^{commit}"*) exit 0 ;;   # the reference ref R5 checks before judging any merge (ga-a05uwz gate-fix)
  *"fix/gfs-stranded^{commit}"*)  exit 0 ;;   # unmerged by the generic is-ancestor default below
  *"fix/r5-legacy-fix^{commit}"*) exit 0 ;;
  *"fix/r5m-some-fix^{commit}"*)  exit 0 ;;
  *"fix/r5s-some-fix^{commit}"*)  exit 0 ;;
  *"fix/r9dot.1-real^{commit}"*)  exit 0 ;;
  *"fix/r9dotX1-decoy^{commit}"*) exit 0 ;;
  *"fix/r5mb-attempt1^{commit}"*) exit 0 ;;
  *"fix/r5mb-attempt2^{commit}"*) exit 0 ;;
  *"fix/r5mm-attempt2^{commit}"*) exit 0 ;;
  # r5mm-attempt1 deliberately has NO rev-parse case here — falls through to the
  # generic "^{commit}" miss below (exit 1 = missing), simulating a candidate
  # branch name that was found by for-each-ref (e.g. a stale/local ref) but does
  # not actually resolve on origin (the wa-1t8x9/wa-tkvwb real shape: the branch
  # that actually merged was deleted afterward; a DIFFERENT, unrelated candidate
  # for the same bead id lingers and resolves fine).
  *"^{commit}"*) exit 1 ;;
  *"is-ancestor origin/fix/r5-legacy-fix"*) exit 0 ;;  # merged
  *"is-ancestor origin/fix/r5m-some-fix"*)  exit 0 ;;  # merged
  *"is-ancestor origin/fix/r5s-some-fix"*)  exit 1 ;;  # unmerged (stranded)
  *"is-ancestor origin/fix/r9dot.1-real"*)  exit 1 ;;  # unmerged (stranded — the REAL match)
  *"is-ancestor origin/fix/r9dotX1-decoy"*) exit 0 ;;  # merged (decoy — must NOT be reached)
  *"is-ancestor origin/fix/r5mb-attempt1"*) exit 1 ;;  # unmerged (an earlier abandoned attempt)
  *"is-ancestor origin/fix/r5mb-attempt2"*) exit 0 ;;  # merged (the successful re-attempt)
  *"is-ancestor origin/fix/r5mm-attempt2"*) exit 1 ;;  # unmerged — but attempt1 is MISSING, not confirmed unmerged: must be "unresolved", not "stranded"
  *"is-ancestor"*) exit 1 ;;
  *) exit 0 ;;
esac
GITSHIM
  chmod +x "$TMP/git"
  # Reassign script vars DIRECTLY (top-level reads happen at LOAD, before this block).
  R5_STRIP_PACE_SEC=0  # ga-a05uwz: no real sleeps between shimmed mutations
  # The advisory-lock TTL (30 s) is wall-clock: on the overloaded box a full sweep outlasts it, the
  # planted r8-locked/r9pd-locked locks expire before R8/R9 run, and those two "skipped the locked
  # bead" assertions fail on an untouched HEAD (observed 2026-10-09, load ~76, 211 s selftest).
  LIFECYCLE_LOCK_TTL=3600
  BD="$TMP/bd"; GC="$TMP/gc"; LCJ_STORES="$TMP"; LOG="$TMP/log"; LCJ_DRY_RUN=0; LCJ_ENABLED=1
  # ga-7vhjr3m: the roster read goes through the cache shim; the selftest asks its fake gc live (kill switch) into a throwaway cache dir
  export GC_SESSION_CACHE_OFF=1 GC_SESSION_CACHE_DIR="$TMP/sesscache"
  LCJ_NOTIFY="$TMP/notify"; LCJ_GIT="$TMP/git"
  LCJ_GATE_CITY="$TMP"  # ga-ibz0: route _gate_active_beads() through the same shim
  LIFECYCLE_LOCK_DIR="$TMP/.lifecycle-lock"
  LIFECYCLE_SWEEP_LOCK="$LIFECYCLE_LOCK_DIR/.janitor-sweep.lock"
  # imp10: plant an advisory lock for r5-locked to verify the janitor skips it
  mkdir -p "$LIFECYCLE_LOCK_DIR"
  echo "$$:$(date +%s)" > "$LIFECYCLE_LOCK_DIR/r5-locked"
  # ga-ipm4: same, for r8-locked (R8 park+arm invariant must also honor the advisory lock)
  echo "$$:$(date +%s)" > "$LIFECYCLE_LOCK_DIR/r8-locked"
  # ga-hqvel: same, for r9pd-locked (R9 closed-dispatched-vestigial must also honor it)
  echo "$$:$(date +%s)" > "$LIFECYCLE_LOCK_DIR/r9pd-locked"
  # ga-eplel5u: same, for r6a-locked (R6 held-until-alone must also honor it)
  echo "$$:$(date +%s)" > "$LIFECYCLE_LOCK_DIR/r6a-locked"
  run_sweep
  echo "Scenario: janitor normalizes R1-R5 incoherences, respects locks (imp10), never touches coherent beads"
  grep -q 'label remove cl-1 story:in-flight' "$ACT" && ok "R1: closed+story:in-flight → stripped"            || bad "R1 not stripped"
  grep -q 'label add cl-1 story:done'         "$ACT" && ok "R1: closed bead transitioned to story:done"       || bad "R1 did not set story:done"
  grep -q 'label remove ca-1 story:approved'  "$ACT" && ok "R1: closed+story:approved → stripped (Aprovadas pollution fix)" || bad "R1 approved-vestigial not stripped"
  grep -q 'ca-cancel'                         "$ACT" && bad "TOUCHED a story:cancelled closed bead (must stay cancelled)" || ok "left the story:cancelled closed bead alone"
  grep -q 'label remove cl-byreason story:in-flight' "$ACT" && ok "R1 (ga-hn34): closed+story:in-flight w/ cancellation close_reason → still stripped the active label" || bad "R1 (ga-hn34) did not strip story:in-flight on cl-byreason"
  grep -q 'label add cl-byreason story:cancelled'    "$ACT" && ok "R1 (ga-hn34): close_reason matched a cancellation keyword → set story:cancelled instead of story:done" || bad "R1 (ga-hn34) did not set story:cancelled on cl-byreason"
  grep -q 'label add cl-byreason story:done'         "$ACT" && bad "R1 (ga-hn34): mislabeled a cancelled-by-close_reason bead story:done — the exact silent mislabeling this fix exists to prevent" || ok "R1 (ga-hn34): did not mislabel cl-byreason story:done"
  grep -q 'label add ca-byreason story:cancelled'    "$ACT" && ok "R1 (ga-hn34): keyword match is case-insensitive (CANCELLED, uppercase) and works on the story:approved path too" || bad "R1 (ga-hn34) did not set story:cancelled on ca-byreason (case-insensitivity or story:approved path broken)"
  grep -q 'label add ca-byreason story:done'         "$ACT" && bad "R1 (ga-hn34): mislabeled ca-byreason story:done" || ok "R1 (ga-hn34): did not mislabel ca-byreason story:done"
  grep -q 'label remove bl-1 story:in-flight' "$ACT" && ok "R2: blocked+story:in-flight → stripped"           || bad "R2 not stripped"
  grep -q 'update ip-noasg --status open'     "$ACT" && ok "R3: STALE in_progress + no assignee → status=open" || bad "R3 not opened"
  grep -q 'ip-fresh'                          "$ACT" && bad "R3 flipped a FRESH in_progress bead (routed-pool race!)" || ok "R3: fresh in_progress + no assignee → LEFT ALONE (grace protects a live crew build)"
  grep -q 'ip-asg'                            "$ACT" && bad "TOUCHED an in_progress bead WITH an assignee (unsafe!)" || ok "left the assigned in_progress bead alone (safe)"
  grep -q 'update r4-asg --assignee'          "$ACT" && bad "R4 hysteresis (ga-51sbkb): cleared a phantom worker's assignee on the FIRST sweep — a lone provably-dead verdict must only be COUNTED, never acted on immediately (see the 2-sweep confirmation test below)" || ok "R4 (ga-51sbkb): first sweep only counts a provably-dead verdict, does not clear yet"
  grep -q 'update r4-human --assignee'        "$ACT" && bad "R4: cleared assignee on a gate:needs-human:foo bead (must be excluded — human braked for review)" || ok "R4: left gate:needs-human:foo bead's assignee alone (colon-suffixed exclusion works)"
  grep -q 'update r4-human-bare --assignee'   "$ACT" && bad "R4 bare-label bug (gate_run=ga-wisp-05leh8): cleared assignee on a BARE gate:needs-human bead (production code writes this form with no suffix)" || ok "R4: left bare gate:needs-human bead's assignee alone (bare-label exclusion works)"
  grep -q 'update r4-live --assignee'         "$ACT" && bad "R4 REGRESSION (ga-6plfv): cleared the assignee of a PROVABLY-LIVE session — this is the exact incident that ran 102 times in production before this fix" || ok "R4 (ga-6plfv): left a live session's assignee alone (liveness check works)"
  grep -q 'update r4-ambiguous --assignee'    "$ACT" && bad "R4 (ga-6plfv): cleared the assignee of a session in an UNRECOGNIZED state — unknown must fail safe as NOT provably dead" || ok "R4 (ga-6plfv): left an ambiguous-state session's assignee alone (fail-safe on unknown state)"
  grep -q 'update r4-deacon --assignee'       "$ACT" && bad "R4 (ga-6plfv): cleared assignee=deacon — coordinator exclusion gap the liveness check was supposed to close" || ok "R4 (ga-6plfv): left assignee=deacon alone (is_coordinator() protects it, same convention as assignee=mayor)"
  grep -q 'update r4-recent-dead --assignee'  "$ACT" && bad "R4 update-grace (ga-51sbkb): cleared a provably-dead assignee whose bead was updated moments ago — RECENT_UPDATE_GRACE must protect fresh activity regardless of the liveness verdict" || ok "R4 (ga-51sbkb): left a recently-updated-but-provably-dead bead alone (update-grace protects it)"
  # R4 canonical-park widening (ga-8lrud): r4-canon-blocked's assignee (mila-wa) is
  # the SAME dead/absent-from-roster identity as r4-asg above (which eventually
  # clears once R4_CONFIRM_THRESHOLD consecutive sweeps confirm it — ga-51sbkb) —
  # so this fixture isolates the park-exclusion itself: if it were ever
  # cleared, this test would fail even though liveness alone would have allowed
  # it, proving the canonical park check fires (and wins) before liveness is
  # even consulted.
  grep -q 'update r4-canon-blocked --assignee' "$ACT" && bad "R4 (ga-8lrud): cleared assignee on a bead carrying blocked:* (canonical PARK_PREFIXES, not in the old gate:needs-human*/story:blocked exclusion) — canonical park widening broken" || ok "R4 (ga-8lrud): left blocked:* bead's assignee alone (canonical PARK_PREFIXES widening works)"
  grep -q 'label remove r6-exp pilot:held'     "$ACT" && ok "R6 (imp19): expired pilot:held-until → stripped pilot:held" || bad "R6 did not strip expired pilot:held"
  grep -q 'label remove r6-exp pilot:held-until:1000000' "$ACT" && ok "R6 (imp19): stripped the expiry label" || bad "R6 did not strip expiry label"
  grep -q 'label add r6-noexp pilot:held-until:' "$ACT" && ok "R6 (imp19): pilot:held with no expiry → stamped default 24h expiry" || bad "R6 did not stamp default expiry"
  # ga-sfj3i.1: an expired hold must ALSO undefer the bead — the label strip
  # alone never did (bd ready excludes by the STORED status field, not by
  # comparing defer_until to now; verified live, see the fix's own comment).
  # Without this, a bead ga-lfvs6/ga-4zqwm deferred stays status=deferred and
  # invisible to every bd-ready-based probe FOREVER once its hold expires,
  # trading "dispatched slightly early" for "stuck invisible forever".
  grep -q 'undefer r6-exp'    "$ACT" && ok "R6 (ga-sfj3i.1): expired hold → also undeferred (restores bd-ready visibility, not just the label)" || bad "R6 (ga-sfj3i.1) regression: expired hold did not undefer — a real-world hold would stay invisible forever"
  grep -q 'undefer r6-noexp'  "$ACT" && bad "R6 (ga-sfj3i.1) regression: undeferred a bead whose hold has NOT expired this pass (it just got a fresh default-ceiling stamp)" || ok "R6 (ga-sfj3i.1): did not undefer the fresh-ceiling bead (no expiry to act on yet)"
  # R6 held-until-alone (ga-eplel5u): R6 found holds by `list -l pilot:held`, so a pilot:held-until stamp WITHOUT pilot:held — a hold the
  # Pilot honours by itself — was never looked at. Once expired it stayed a park label for R8 (which reads the flat vocabulary, no
  # expiry) for ever, while the Pilot and bead_state.derive() already read it as "no hold": ga-1wvxej0 / ps-m0bn. The rule is derive()'s
  # (the oracle test below runs both): the highest READABLE epoch is past ⇒ every pilot:held-until stamp goes. Strip only — it never
  # undefers: a deferral this block did not stamp as a pair with pilot:held is not its to undo.
  grep -q 'label remove r6a-exp pilot:held-until:1000000' "$ACT" && ok "R6 held-until-alone (ga-eplel5u): an EXPIRED pilot:held-until stamp with no pilot:held → stripped (the ga-1wvxej0 / ps-m0bn shape)" || bad "R6 held-until-alone (ga-eplel5u): did not strip the expired stamp of r6a-exp (no pilot:held)"
  { grep -q 'label remove r6a-exp2 pilot:held-until:1000000' "$ACT" && grep -q 'label remove r6a-exp2 pilot:held-until:1000001' "$ACT"; } && ok "R6 held-until-alone (ga-eplel5u): TWO expired stamps → both stripped (stamps accumulate, ga-4aree)" || bad "R6 held-until-alone (ga-eplel5u): r6a-exp2 did not lose both expired stamps"
  grep -q 'label remove r6a-nonstr pilot:held-until:1000000' "$ACT" && ok "R6 held-until-alone (ga-eplel5u): a non-string entry among the labels (a number, a null) does not take the store's R6 down — its stamp, and every other bead's, is still stripped" || bad "R6 held-until-alone (ga-eplel5u): r6a-nonstr (a number and a null among its labels) was not processed — one malformed entry must not stop the whole store"
  grep -q 'r6a-exp2 lane:small' "$ACT" && bad "R6 held-until-alone (ga-eplel5u): stripped a label that is not a pilot:held-until stamp" || ok "R6 held-until-alone (ga-eplel5u): only stamps are stripped, the ordinary label stays"
  grep -q 'r6a-live' "$ACT" && bad "R6 held-until-alone (ga-eplel5u): touched a LIVE stamp alone — a hold by itself (ga-0eib9f)" || ok "R6 held-until-alone (ga-eplel5u): a live stamp alone is left alone"
  grep -q 'r6a-mixed' "$ACT" && bad "R6 held-until-alone (ga-eplel5u): acted on an expired + LIVE pair — the highest epoch decides (ga-4aree), the hold is still live" || ok "R6 held-until-alone (ga-eplel5u): expired + live stamps → left alone (the MAX decides)"
  grep -q 'r6a-unreadable ' "$ACT" && bad "R6 held-until-alone (ga-eplel5u): stripped an UNREADABLE stamp alone — 'cannot tell' is not 'expired'" || ok "R6 held-until-alone (ga-eplel5u): an unreadable stamp alone is left alone (cannot tell → inert)"
  { grep -q 'label remove r6a-exp-unreadable pilot:held-until:1000000' "$ACT" && grep -q 'label remove r6a-exp-unreadable pilot:held-until:soon' "$ACT"; } && ok "R6 held-until-alone (ga-eplel5u): expired + unreadable → both go, as derive() drops every stamp once a readable one is past" || bad "R6 held-until-alone (ga-eplel5u): r6a-exp-unreadable kept a stamp derive() would drop"
  grep -q 'r6a-with-held' "$ACT" && bad "R6 held-until-alone (ga-eplel5u): took a bead that has pilot:held — the pilot:held loop owns it" || ok "R6 held-until-alone (ga-eplel5u): a bead with pilot:held is not this block's (no double handling)"
  grep -q 'r6a-locked' "$ACT" && bad "R6 held-until-alone (ga-eplel5u): touched an advisory-locked bead (must be skipped, R4-R9 convention)" || ok "R6 held-until-alone (ga-eplel5u): skipped the advisory-locked bead"
  { grep -q 'r6a-none' "$ACT" || grep -q 'r6a-nolabels' "$ACT"; } && bad "R6 held-until-alone (ga-eplel5u): touched a bead with no stamp (or no labels at all)" || ok "R6 held-until-alone (ga-eplel5u): beads without a stamp, or without a labels key, are left alone"
  grep -q 'undefer r6a' "$ACT" && bad "R6 held-until-alone (ga-eplel5u): undeferred a bead it only stripped a stamp from" || ok "R6 held-until-alone (ga-eplel5u): strip only, never an undefer"
  [ "$(grep -c 'label remove r6-exp pilot:held-until:1000000' "$ACT")" = "1" ] && ok "R6 held-until-alone (ga-eplel5u): the old pilot:held bead r6-exp was stripped exactly once (the new block did not repeat it)" || bad "R6 held-until-alone (ga-eplel5u): r6-exp's stamp was stripped $(grep -c 'label remove r6-exp pilot:held-until:1000000' "$ACT") times"  # third-state-waiver: test assertion; a failed grep leaves an empty count, the comparison is false and the case reports bad
  grep -q 'label remove r5 ctx:ready'         "$ACT" && ok "R5 (imp15): closed+ctx:ready → stripped (Aprovadas zombie fix)" || bad "R5 did not strip ctx:ready"
  grep -q 'label add r5 story:done'           "$ACT" && ok "R5 (imp15): closed ctx:ready bead → set story:done" || bad "R5 did not set story:done"

  # R5 AC3 (ga-to242): closed is not proof of merged — require positive git-ancestry
  # evidence before stamping story:done. (The "r5"/"r5 story:done" assertions just above
  # already prove the merged path still works via r5's own dedicated fix/r5-legacy-fix
  # branch; these add the stranded/unresolved fail-safe paths + the dot-escaping regression.)
  grep -q 'label add r5m story:done'          "$ACT" && ok "R5 AC3: merged branch found (r5m) → story:done stamped" || bad "R5 AC3: r5m (merged branch) did NOT get story:done"
  grep -q 'label remove r5m ctx:ready'        "$ACT" && ok "R5 AC3: r5m ctx:ready stripped on the merged path" || bad "R5 AC3: r5m ctx:ready not stripped"
  grep -q 'r5s'                               "$ACT" && bad "R5 AC3: TOUCHED r5s (branch exists but UNMERGED — must never stamp story:done, wa-g1b58 false-close shape)" || ok "R5 AC3: left r5s alone (stranded — branch found but not merged)"
  grep -q 'r5s' "$NOTIFY_LOG" 2>/dev/null     && ok "R5 AC3: stranded finding (r5s) was escalated via notify_fail" || bad "R5 AC3: stranded finding (r5s) was NOT notified — silent false-close risk"
  # ga-a05uwz: "unresolved" used to leave the bead untouched, so every sweep re-verified the
  # same ~1,4k closed beads forever (a 10-min sweep took 2h24). Now the leftover ctx:ready is
  # stripped (it is vestigial on a closed bead, and stripping it dispatches nothing) but
  # story:done is NEVER stamped without merge proof.
  grep -q 'label remove r5u ctx:ready'        "$ACT" && ok "R5 (ga-a05uwz): unverified (no branch found) → ctx:ready stripped, the bead leaves R5's sweep" || bad "R5 (ga-a05uwz): r5u (no branch found) kept its ctx:ready — it would be re-verified every sweep forever"
  grep -q 'label add r5u '                    "$ACT" && bad "R5 AC3: stamped a label on r5u (no branch found at all — must never stamp story:done without merge proof)" || ok "R5 AC3: r5u got no story:done (unresolved — no merge proof)"
  grep -q 'r5-donevest'                       "$ACT" && ok "R5 (ga-a05uwz): closed+ctx:ready+story:done → touched" || bad "R5 (ga-a05uwz): r5-donevest (already story:done) was never touched — its leftover ctx:ready costs a lookup every sweep forever"
  grep -q 'label remove r5-donevest ctx:ready' "$ACT" && ok "R5 (ga-a05uwz): closed+ctx:ready+story:done → leftover ctx:ready stripped" || bad "R5 (ga-a05uwz): r5-donevest kept its leftover ctx:ready"
  grep -q 'label add r5-donevest'             "$ACT" && bad "R5 (ga-a05uwz): relabelled an already-story:done bead (r5-donevest) — only ctx:ready may go" || ok "R5 (ga-a05uwz): r5-donevest's lifecycle labels untouched (strip-only)"
  grep -q 'r5u' "$NOTIFY_LOG" 2>/dev/null     && bad "R5 AC3: notified for r5u (unresolved/no-branch is the expected common case, not push-worthy — only 'stranded' should notify)" || ok "R5 AC3: did not notify for r5u (unresolved stays log-only, avoiding notification spam)"
  grep -q 'r9dot.1'                           "$ACT" && bad "R5 AC3 dot-escaping regression: r9dot.1 got touched via its UNMERGED real branch leaking a match from the MERGED decoy (fix/r9dotX1-decoy) — dot was treated as ERE any-char instead of literal" || ok "R5 AC3: dot-escaping correct — r9dot.1 (unmerged real branch) did not pick up the merged decoy's verdict"
  grep -q 'label add r5mb story:done'         "$ACT" && ok "R5 AC3 multi-branch (real shape: ga-26df had 3 attempt branches): an UNMERGED first candidate does not short-circuit — a LATER merged candidate still stamps story:done" || bad "R5 AC3 multi-branch: r5mb (2 candidates, 2nd merged) did NOT get story:done — early-unmerged wrongly won"
  grep -q 'label add r5mm '                    "$ACT" && bad "R5 AC3 mixed-signal false-positive (real shape: wa-1t8x9/wa-tkvwb — the winning branch was deleted after merge, an unrelated abandoned attempt lingers): r5mm got a label stamped — a missing+unmerged mix must never be confident enough for story:done" || ok "R5 AC3 mixed-signal: r5mm (1 missing candidate + 1 unmerged candidate) got no story:done — correctly downgraded to unresolved, not falsely 'stranded'"
  grep -q 'label remove r5mm ctx:ready'        "$ACT" && ok "R5 (ga-a05uwz): r5mm (unresolved) → ctx:ready stripped like r5u" || bad "R5 (ga-a05uwz): r5mm (unresolved) kept its ctx:ready"
  grep -q 'r5mm' "$NOTIFY_LOG" 2>/dev/null     && bad "R5 AC3 mixed-signal: notified for r5mm — 'unresolved' must stay log-only like r5u, not escalate on an inconclusive mix" || ok "R5 AC3 mixed-signal: did not notify for r5mm (correctly treated as unresolved, not stranded)"

  grep -q 'r5-locked'                         "$ACT" && bad "imp10: touched a lifecycle-locked bead (must be skipped)" || ok "imp10: skipped the advisory-locked bead (r5-locked)"
  grep -q 'r5-cancel'                         "$ACT" && bad "R5: TOUCHED a story:cancelled closed ctx:ready bead (must stay cancelled)" || ok "R5: left story:cancelled bead alone"
  grep -q 'label remove r5-byreason ctx:ready'    "$ACT" && ok "R5 (ga-hn34): closed+ctx:ready w/ cancellation close_reason → still stripped ctx:ready" || bad "R5 (ga-hn34) did not strip ctx:ready on r5-byreason"
  grep -q 'label add r5-byreason story:cancelled' "$ACT" && ok "R5 (ga-hn34): close_reason matched a cancellation keyword → set story:cancelled instead of story:done" || bad "R5 (ga-hn34) did not set story:cancelled on r5-byreason"
  grep -q 'label add r5-byreason story:done'      "$ACT" && bad "R5 (ga-hn34): mislabeled a cancelled-by-close_reason bead story:done — the exact silent mislabeling this fix exists to prevent" || ok "R5 (ga-hn34): did not mislabel r5-byreason story:done"
  grep -q 'r5-gate-failed'                        "$ACT" && bad "R5 (ga-6plfv AC3): mutated a closed+ctx:ready bead that still carries gate:failed/gate:needs-fix — wa-g1b58's exact failure shape (parked/hard-stopped, not delivered)" || ok "R5 (ga-6plfv AC3): left a gate:failed/needs-fix bead alone (no story:done stamped on unproven work)"
  grep -q 'dolt commit'                       "$ACT" && ok "commits the Dolt working set (auto-commit off → else strips invisible to painel)" || bad "did NOT commit → normalization invisible to readers"

  # R7 (wa-muesb — historical recurrences, pattern coverage, and the two gate-flagged bugs)
  grep -q 'update wa-o4kuh --unset-metadata gc.routed_to' "$ACT" && ok "R7 (historical wa-o4kuh): unset gc.routed_to on story:epic" || bad "R7 did not unset gc.routed_to on wa-o4kuh"
  grep -q 'update mol-o4kuh --status closed' "$ACT" && ok "R7 (historical wa-o4kuh): closed molecule mol-o4kuh" || bad "R7 did not close molecule mol-o4kuh"
  grep -q 'update wa-06yog --unset-metadata gc.routed_to' "$ACT" && ok "R7 (historical wa-06yog): unset gc.routed_to on story:needs-approval" || bad "R7 did not unset gc.routed_to on wa-06yog"
  grep -q 'update sling-wa-06yog --status closed' "$ACT" && ok "R7 (historical wa-06yog): closed sling sling-wa-06yog" || bad "R7 did not close sling-wa-06yog"
  grep -q 'update wa-8yw4i.1 --status open' "$ACT" && ok "R7 (historical wa-8yw4i.1): reset in_progress bead to open" || bad "R7 did not reset wa-8yw4i.1 status"
  grep -q 'update wa-8yw4i.1 --assignee' "$ACT" && ok "R7 (historical wa-8yw4i.1): cleared stale worker assignee on reopen" || bad "R7 reopened wa-8yw4i.1 but left its assignee set — recreates the open+assigned phantom-card state this janitor exists to prevent, and R4 won't catch it (no story:approved/ctx:ready on an escalated-refino bead)"
  grep -q 'update t-mayor-assigned --status open' "$ACT" && ok "R7: reopened mayor-assigned in_progress bead" || bad "R7 did not reopen t-mayor-assigned"
  grep -q 'update t-mayor-assigned --assignee' "$ACT" && bad "R7: cleared assignee=mayor on reopen (must be excluded — same intentional-hold convention R4 already uses)" || ok "R7: left assignee=mayor alone on reopen (matches R4's convention)"
  grep -q 'update mol-8yw4i --status closed' "$ACT" && ok "R7 (historical wa-8yw4i.1): closed molecule mol-8yw4i" || bad "R7 did not close molecule mol-8yw4i"
  grep -q 'update step-8yw4i --status closed' "$ACT" && ok "R7 (historical wa-8yw4i.1): closed molecule child step-8yw4i" || bad "R7 did not close step-8yw4i"
  grep -q 'update sling-8yw4i --status closed' "$ACT" && ok "R7 (historical wa-8yw4i.1): closed matching sling sling-8yw4i" || bad "R7 did not close sling-8yw4i"
  grep -q 'update sling-8yw4iX1 --status closed' "$ACT" && bad "R7 sling-regex bug: unescaped dot false-matched a DIFFERENT sibling id (wa-8yw4iX1 vs wa-8yw4i.1)" || ok "R7 sling-regex: correctly spared a differently-named sibling (bead id is regex-escaped)"
  grep -q 'update dep-only-wrap --status closed' "$ACT" && ok "R7 (gate_run=ga-wisp-05leh8 fix): closed a convoy wrapper found ONLY via tracks-dependency (title didn't match; also proves the depends_on_id field-name fix)" || bad "R7 did not close dep-only-wrap (convoy, tracks-linked, non-matching title) — dependency-match arm still broken"
  grep -q 'update real-tracker-bug --status closed' "$ACT" && bad "R7 over-broad fix (gate_run=ga-wisp-05leh8 hazard): closed a real bug that merely TRACKS a non-implementable bead — not a disposable wrapper" || ok "R7: left real-tracker-bug alone (tracks-dependency alone is not enough without issue_type:convoy)"
  grep -q 'update real-title-collision --status closed' "$ACT" && bad "R7 over-broad fix (gate_run=ga-wisp-05leh8 hazard): closed a real bug whose title coincidentally matched the sling-title pattern" || ok "R7: left real-title-collision alone (title match alone is not enough without issue_type:convoy)"
  grep -q 'update t-unrefined --unset-metadata gc.routed_to' "$ACT" && ok "R7: unset gc.routed_to on story:unrefined" || bad "R7 did not unset gc.routed_to on t-unrefined"
  grep -q 'update t-refinement --unset-metadata gc.routed_to' "$ACT" && ok "R7: unset gc.routed_to on story:refinement-in-progress" || bad "R7 did not unset gc.routed_to on t-refinement"
  grep -q 'update t-refino --unset-metadata gc.routed_to' "$ACT" && ok "R7: unset gc.routed_to on refino:policy-gap" || bad "R7 did not unset gc.routed_to on t-refino"
  grep -q 'update t-refino-infogap --unset-metadata gc.routed_to' "$ACT" && ok "R7 (ga-rccry): unset gc.routed_to on refino:info-gap" || bad "R7 (ga-rccry) did not unset gc.routed_to on t-refino-infogap"
  grep -q 'update t-auto --unset-metadata gc.routed_to' "$ACT" && ok "R7 (ga-rccry): unset gc.routed_to on auto-refino:escalated" || bad "R7 (ga-rccry) did not unset gc.routed_to on t-auto (auto-refino:escalated)"
  grep -q 'update t-human --unset-metadata gc.routed_to' "$ACT" && ok "R7: unset gc.routed_to on gate:needs-human:bar" || bad "R7 did not unset gc.routed_to on t-human"
  grep -q 'update t-human-bare --unset-metadata gc.routed_to' "$ACT" && ok "R7 (gate_run=ga-wisp-05leh8 fix): unset gc.routed_to on BARE gate:needs-human" || bad "R7 did not unset gc.routed_to on t-human-bare (bare-label trigger still broken)"
  grep -q 't-valid' "$ACT" && bad "R7: modified a valid in-flight bead (t-valid)" || ok "R7 left valid bead t-valid alone"
  # ga-ehwjvf: story:approved + story:unrefined together (wa-v89e3.9's live shape) is a
  # DATA contradiction, not a non-implementable bead — R7 must signal, not pick a side.
  grep -q 'update t-approved-unrefined --unset-metadata' "$ACT" && bad "R7 (ga-ehwjvf): cleared gc.routed_to on a story:approved+story:unrefined bead — the exact silent side-picking this fix exists to stop (route MUST survive so the downstream route-watchdog has nothing to alert on)" || ok "R7 (ga-ehwjvf): left t-approved-unrefined's route untouched (contradiction detected, not acted on)"
  grep -q 'label add t-approved-unrefined lifecycle:label-conflict' "$ACT" && ok "R7 (ga-ehwjvf): stamped lifecycle:label-conflict on the contradictory bead" || bad "R7 (ga-ehwjvf): did not stamp the inconsistency label on t-approved-unrefined"
  [ "$(grep -c 'label add t-approved-unrefined lifecycle:label-conflict' "$ACT")" = "1" ] && ok "R7 (ga-ehwjvf) AC(d): signaled exactly once per bead per sweep, not a new alert loop" || bad "R7 (ga-ehwjvf) AC(d): signaled t-approved-unrefined more than once in a single sweep"
  grep -q 'R7 label-conflict' "$TMP/log" 2>/dev/null && ok "R7 (ga-ehwjvf) AC(c): log line uses a tag (R7 label-conflict) distinguishable from R7 non-implementable-cleanup" || bad "R7 (ga-ehwjvf) AC(c): label-conflict log line missing or not text-distinguishable from non-implementable-cleanup"
  # AC(b) regression anchor: a bead with ONLY story:unrefined (no story:approved) must still
  # be cleared exactly as before — t-unrefined's existing assertion above already proves this
  # (unchanged), so this just makes the AC(b) intent explicit rather than implicit.
  grep -q 'update t-unrefined --unset-metadata gc.routed_to' "$ACT" && ok "R7 (ga-ehwjvf) AC(b): story:unrefined WITHOUT story:approved is still cleared normally (no regression from the contradiction check)" || bad "R7 (ga-ehwjvf) AC(b) regression: story:unrefined-only bead stopped being cleared"
  # ga-rccry: refino:creator-swept and refino:done are bookkeeping/terminal, not blocking —
  # must be left alone. auto-refino:foo is a non-enumerated auto-refino:* label — also left
  # alone (allowlist, not denylist). t-refino-combo carries creator-swept (bookkeeping) AND
  # escalated (real block) on the SAME bead — the real state must still win.
  grep -q 't-refino-swept' "$ACT" && bad "R7 (ga-rccry) over-broad: touched t-refino-swept (refino:creator-swept is bookkeeping, not blocking)" || ok "R7 (ga-rccry): left t-refino-swept alone (refino:creator-swept is bookkeeping, not blocking)"
  grep -q 't-refino-done' "$ACT" && bad "R7 (ga-rccry) over-broad: touched t-refino-done (refino:done means the bead is IMPLEMENTABLE — the bug's most damning false positive)" || ok "R7 (ga-rccry): left t-refino-done alone (refino:done means implementable)"
  grep -q 't-auto-generic' "$ACT" && bad "R7 (ga-rccry) over-broad: touched t-auto-generic (auto-refino:foo is not an enumerated blocking state)" || ok "R7 (ga-rccry): left t-auto-generic alone (non-enumerated auto-refino:* label is not blocking)"
  grep -q 'update t-refino-combo --unset-metadata gc.routed_to' "$ACT" && ok "R7 (ga-rccry): real blocking label (auto-refino:escalated) wins over bookkeeping label (refino:creator-swept) on the same bead" || bad "R7 (ga-rccry) did not unset gc.routed_to on t-refino-combo — blocking label should win over bookkeeping label"
  # ga-6dpoa: the scope guard's OWN label (scope:needs-review) must never collide with
  # R7's non-implementable matcher — it signals "a human should confirm full scope
  # delivery", not "this bead cannot be automated". Unlike gate:needs-human:partial-delivery
  # (the old shared label this replaces), scope:needs-review carries no gate:needs-human
  # prefix at all, so no R7 pattern change was needed — this test locks that in.
  grep -q 't-scope-review' "$ACT" && bad "R7 (ga-6dpoa): touched scope:needs-review bead — scope guard's review signal must not be read as non-implementable" || ok "R7 (ga-6dpoa): left t-scope-review alone (scope:needs-review is a review signal, not a blocking state)"
  # R7 canonical UNREFINED widening (ga-8lrud): ctx:thin/story:triage are in
  # bead_state.py's UNREFINED set but were absent from this file's own
  # enumeration. Measured live 2026-08-10: 22 real beads (19 HQ, 3 WA) carry
  # ctx:thin with gc.routed_to still set.
  grep -q 'update t-ctxthin --unset-metadata gc.routed_to' "$ACT" && ok "R7 (ga-8lrud): unset gc.routed_to on ctx:thin (canonical UNREFINED, previously missing from R7's enumeration)" || bad "R7 (ga-8lrud) did not unset gc.routed_to on t-ctxthin"
  grep -q 'update t-triage --unset-metadata gc.routed_to' "$ACT" && ok "R7 (ga-8lrud): unset gc.routed_to on story:triage (canonical UNREFINED, previously missing from R7's enumeration)" || bad "R7 (ga-8lrud) did not unset gc.routed_to on t-triage"

  # ga-egd5av: R7 grace period — FALSIFIABLE regression anchor for the wa-uknuq
  # incident (a human's freshly-set gc.routed_to was wiped by R7 ~100s after
  # inflight-reclaim-guard re-added gate:needs-human on a stale reclaim-count
  # replay). t-fresh-needs-human's updated_at is "now" (baked in at shim
  # generation, see the show-mock comment above) — R7 must leave it COMPLETELY
  # untouched this sweep. t-stale-needs-human is the control: same labels, an
  # ancient updated_at — R7 must still clear it exactly as before, proving the
  # grace period does not blanket-protect every gate:needs-human bead, only
  # ones updated within the R7_GRACE_MIN window.
  grep -q 't-fresh-needs-human' "$ACT" && bad "R7 (ga-egd5av): touched a bead updated within the grace window — races a human's very-recent fix, reproducing the wa-uknuq incident" || ok "R7 (ga-egd5av): left a freshly-updated gate:needs-human bead alone (grace period held)"
  grep -q 'update t-stale-needs-human --unset-metadata gc.routed_to' "$ACT" && ok "R7 (ga-egd5av): still clears gc.routed_to on a STALE gate:needs-human bead (grace period does not over-protect)" || bad "R7 (ga-egd5av): grace period incorrectly protected a genuinely-stale non-implementable bead"

  # R8 (ga-ipm4): park+arm invariant — a parked bead (needs-human/pool:refused:*/
  # story:blocked) must never keep exec:auto/ctx:ready. Reproduced live on ga-66wc.
  grep -q 'label remove r8-parked-auto exec:auto' "$ACT" && ok "R8: exec:auto + pool:refused:<reason> → stripped exec:auto" || bad "R8 did not strip exec:auto on r8-parked-auto"
  grep -q 'label remove r8-parked-auto2 exec:auto' "$ACT" && ok "R8: pool:refused:* prefix matches a DIFFERENT reason suffix, not one hardcoded string" || bad "R8 did not strip exec:auto on r8-parked-auto2 (pool:refused:* prefix match broken)"
  grep -q 'label remove r8-parked-ready ctx:ready' "$ACT" && ok "R8: ctx:ready + needs-human → stripped ctx:ready" || bad "R8 did not strip ctx:ready on r8-parked-ready"
  grep -q 'label remove r8-parked-both exec:auto' "$ACT" && ok "R8: bead with BOTH arm labels + story:blocked → stripped exec:auto" || bad "R8 did not strip exec:auto on r8-parked-both"
  grep -q 'label remove r8-parked-both ctx:ready' "$ACT" && ok "R8: bead with BOTH arm labels + story:blocked → stripped ctx:ready" || bad "R8 did not strip ctx:ready on r8-parked-both"
  [ "$(grep -c 'r8-parked-both' "$ACT")" = "2" ] && ok "R8: r8-parked-both processed exactly once despite matching both the exec:auto and ctx:ready queries (dedup guard)" || bad "R8 dedup guard broken: r8-parked-both processed more than once (found in both arm-label passes)"
  grep -q 'r8-locked' "$ACT" && bad "R8: touched an advisory-locked parked+armed bead (must be skipped, matches R4-R7 convention)" || ok "R8: skipped the advisory-locked bead (r8-locked)"
  grep -q 'r8-clean-auto' "$ACT" && bad "R8: touched an exec:auto bead with NO park label (false positive)" || ok "R8: left a clean exec:auto bead alone (no park label)"
  grep -q 'r8-clean-ready' "$ACT" && bad "R8: touched a ctx:ready bead with NO park label (false positive)" || ok "R8: left a clean ctx:ready bead alone (no park label)"
  grep -q 'r8-flag-only' "$ACT" && bad "R8 (ga-58bnot): stripped exec:auto/ctx:ready from a bead carrying only needs-label-review (approved-state-reconciler.py's heuristic keyword flag, not a confirmed park reason — reproduces the wa-ycawt incident)" || ok "R8 (ga-58bnot): left a needs-label-review-flagged armed bead alone (ctx:ready+exec:auto intact, wa-ycawt regression)"

  # R8 canonical-park widening (ga-8lrud): labels the OLD 3-signal check could
  # never catch (framework:engine is PARK_EXACT; pilot:refused-reason:*/
  # blocked-on:* match PARK_PREFIXES entries pilot:refused/blocked-on:). Exercises
  # the REAL scripts/bead_state.py (not shimmed — _park_vocab_json has no I/O to
  # fake, it only introspects static module constants), so this is genuine
  # integration coverage, not a re-mocked copy of the vocabulary.
  grep -q 'label remove r8-parked-canon-exact exec:auto' "$ACT" && ok "R8 (ga-8lrud): exec:auto + framework:engine (canonical PARK_EXACT, not in the old 3-signal list) → stripped exec:auto" || bad "R8 (ga-8lrud): did not strip exec:auto on r8-parked-canon-exact — canonical PARK_EXACT widening broken"
  grep -q 'label remove r8-parked-canon-prefix exec:auto' "$ACT" && ok "R8 (ga-8lrud): exec:auto + pilot:refused-reason:* (canonical 'pilot:refused' PREFIX — the ACTUAL label pool workers write, distinct from the old check's pool:refused:* only) → stripped exec:auto" || bad "R8 (ga-8lrud): did not strip exec:auto on r8-parked-canon-prefix — canonical PARK_PREFIXES widening broken"
  grep -q 'label remove r8-parked-canon-blockedon ctx:ready' "$ACT" && ok "R8 (ga-8lrud): ctx:ready + blocked-on:<id> (canonical PARK_PREFIXES, not in the old 3-signal list) → stripped ctx:ready" || bad "R8 (ga-8lrud): did not strip ctx:ready on r8-parked-canon-blockedon — canonical PARK_PREFIXES widening broken"

  # R9 (ga-hqvel): closed beads carrying the Pilot's own claim label, past the point R1's
  # story:in-flight/story:approved queries would ever see them (wa-po5iq's live shape).
  grep -q 'label remove r9pd-closed pilot:dispatched' "$ACT" && ok "R9: closed+pilot:dispatched (no story:in-flight/approved) → stripped" || bad "R9 did not strip pilot:dispatched on r9pd-closed"
  grep -q 'label remove r9pding-closed pilot:dispatching' "$ACT" && ok "R9: closed+pilot:dispatching → stripped" || bad "R9 did not strip pilot:dispatching on r9pding-closed"
  grep -q 'r9pd-locked' "$ACT" && bad "R9: touched an advisory-locked closed+pilot:dispatched bead (must be skipped, matches R3-R8 convention)" || ok "R9: skipped the advisory-locked bead (r9pd-locked)"
  grep -q 'label add r9pd-closed' "$ACT" && bad "R9: stamped a lifecycle label (story:done/cancelled) — pilot:dispatched is claim bookkeeping, not a lifecycle-stage label; R9 must be strip-only" || ok "R9: strip-only, no lifecycle label stamped"

  # Gate-active protection (ga-ibz0/wa-bkjy7, 2026-07-11): quality-gate-guard.sh silently
  # detaches a bead's assignee for the FULL gate duration (no bd comment); R3/R7 must never
  # mutate a bead with an active/pending gate marker, mirroring inflight-reclaim-guard.py's
  # list_gate_active_source_beads() (including its sling→original title back-reference).
  grep -q 'update ip-gate-active --status open' "$ACT" && bad "R3 (ga-ibz0): reopened a bead with an ACTIVE gate marker — reproduces the exact silent revert this fix exists to prevent" || ok "R3 (ga-ibz0): left a gate-active in_progress-no-assignee bead alone (protected)"
  grep -q 'wa-gate-protect' "$ACT" && bad "R7 (ga-ibz0): touched a bead directly referenced by an ACTIVE gate marker" || ok "R7 (ga-ibz0): left a directly gate-active non-implementable bead alone (protected)"
  grep -q 'r7-original-target' "$ACT" && bad "R7 (ga-ibz0/ga-lrglm parity): touched the ORIGINAL bead behind a gate-active sling wrapper — sling-title back-reference not applied" || ok "R7 (ga-ibz0/ga-lrglm parity): left the original bead behind a gate-active sling wrapper alone (resolved via sling-gate-src's title)"

  # FAIL-SAFE (ga-ibz0): a gate-active query FAILURE is NOT the same as "zero active
  # markers" — conflating them would silently drop gate protection exactly when Dolt is
  # under the contention that makes false reclaims most likely (same guard-bug class fixed
  # twice elsewhere: ga-ap7od/ga-jfo7). On failure, R3/R7 must skip ALL mutations for the
  # sweep rather than proceed as if nothing were gated.
  : > "$ACT"; : > "$NOTIFY_LOG"; export LCJ_TEST_GATE_FAIL=1; run_sweep; export LCJ_TEST_GATE_FAIL=0
  grep -q 'update ip-noasg --status open' "$ACT" && bad "R3 fail-safe (ga-ibz0): fired despite a gate-active query FAILURE (should treat as protected, not as zero-active)" || ok "R3 fail-safe (ga-ibz0): gate-query failure → skipped mutation entirely"
  grep -q 'wa-o4kuh' "$ACT" && bad "R7 fail-safe (ga-ibz0): fired despite a gate-active query FAILURE (should treat as protected, not as zero-active)" || ok "R7 fail-safe (ga-ibz0): gate-query failure → skipped mutation entirely"
  grep -q 'lifecycle-coherence-janitor' "$NOTIFY_LOG" && ok "gate-query failure (ga-4zpf): notified — R3/R7 protection degradation is not silent" || bad "gate-query failure (ga-4zpf): did NOT notify — silent degradation of R3/R7 protection (ga-4zpf regression)"

  # R6 held-until-alone FAIL-SAFE (ga-eplel5u): the unfiltered list FAILING, or printing something that is no JSON array, is "could
  # not look" — never "no stale stamp to prune". Nothing is touched, and the log says the stamps were NOT pruned this sweep.
  for _r6a_mode in 1 garbage; do
    : > "$ACT"; : > "$LOG"; export LCJ_TEST_R6A_FAIL="$_r6a_mode"; run_sweep; export LCJ_TEST_R6A_FAIL=0
    if ! grep -q 'r6a-' "$ACT" && grep -E "R6 held-until-alone \(ga-eplel5u\): bd list failed or was unreadable in .* NOT pruned this sweep \(not 'none found'\)" "$LOG" >/dev/null; then
      ok "R6 held-until-alone fail-safe (ga-eplel5u): bd list '$_r6a_mode' → no stamp touched, and the log says NOT pruned (not 'none found')"
    else
      bad "R6 held-until-alone fail-safe (ga-eplel5u): bd list '$_r6a_mode' mishandled (actions on r6a-: $(grep -c 'r6a-' "$ACT"), log: $(grep -c 'R6 held-until-alone' "$LOG") line(s))"  # third-state-waiver: test diagnostic on a branch that already reports bad; the greps only print counts
    fi
  done
  # R6 held-until-alone vs bead_state._labels_after_expired_hold — the rule is derive()'s, so it is RUN, not assumed: the jq program
  # the sweep uses (_R6_STAMP_ALONE_JQ) and the oracle see the same label sets and must name the same stamps (and no bead with
  # pilot:held — the old loop's — at all).
  cat > "$TMP/r6a-oracle.py" <<'R6AEOF'
import json, subprocess, sys
libdir, prog, now = sys.argv[1], sys.argv[2], int(sys.argv[3])
sys.path.insert(0, libdir)
from bead_state import _labels_after_expired_hold
H = "pilot:held-until:"
past, past2, future = H + str(now - 1000), H + str(now - 2000), H + str(now + 1000)
corpus = [[], ["lane:small"], [past], [future], [H + str(now)], [H + str(now - 1)], [past, future], [past, past2],
          [past, H + "soon"], [future, H + "soon"], [H + "soon"], [H], [past, "lane:small", "needs-human"], [H + "007"],
          ["pilot:held", past], ["pilot:held"], ["pilot:held", past, future], ["pilot:held-count:ga-x:2", past], ["pilot:held-count:ga-x:2"]]
beads = [{"id": "c%d" % i, "labels": L} for i, L in enumerate(corpus)] + [{"id": "cnone"}]
p = subprocess.run(["jq", "-r", "--argjson", "now", str(now), prog], input=json.dumps(beads), capture_output=True, text=True)
if p.returncode != 0:
    print("JQ-FAILED rc=%d %s" % (p.returncode, p.stderr[:200])); sys.exit(2)
got = {}
for line in p.stdout.splitlines():
    f = line.split("\t"); got[f[0]] = sorted(f[1:])
bad = []
for b in beads:
    L = b.get("labels") or []
    want = [] if "pilot:held" in L else sorted(set(L) - set(_labels_after_expired_hold(frozenset(L), now)))
    if got.get(b["id"], []) != want:
        bad.append([b["id"], L, got.get(b["id"], []), want])
print("OK %d label sets" % len(beads) if not bad else "MISMATCH " + json.dumps(bad))
R6AEOF
  _r6a_orc="$(python3 -I "$TMP/r6a-oracle.py" "$LCJ_BEAD_STATE_LIB" "${_R6_STAMP_ALONE_JQ:-}" "$(date +%s)" 2>&1 | head -c 600)"  # third-state-waiver: test oracle; one that fails or prints nothing lands in the case's * branch and reports bad
  case "$_r6a_orc" in
    "OK "*) ok "R6 held-until-alone (ga-eplel5u): the sweep's jq and bead_state._labels_after_expired_hold agree — $_r6a_orc" ;;
    *)      bad "R6 held-until-alone (ga-eplel5u): the sweep's jq and bead_state._labels_after_expired_hold DISAGREE (or the oracle could not run): ${_r6a_orc:-<nothing>}" ;;
  esac

  # R6 held-until-alone COMMITS (ga-eplel5u): Dolt auto-commit is OFF, so a strip no `dolt commit` follows stays invisible to every other
  # reader (the painel, a fresh bd). The sweep commits only when it counted something (n > 0), so the block must count what it strips:
  # here it is the ONLY thing the sweep does (every other query answers []).
  cat > "$TMP/bd-r6a" <<'R6ASHIM'
#!/usr/bin/env bash
case "$*" in
  *"list --json -n 0"*) echo '[{"id":"solo","labels":["pilot:held-until:1000000"]}]' ;;
  *"label remove"*|*"dolt commit"*) echo "$*" >> "$R6A_ACT" ;;
  *) echo '[]' ;;
esac
R6ASHIM
  chmod +x "$TMP/bd-r6a"
  export R6A_ACT="$TMP/r6a-act"; : > "$R6A_ACT"; : > "$LOG"
  _r6a_bd_main="$BD"; BD="$TMP/bd-r6a"; run_sweep; BD="$_r6a_bd_main"
  if grep -q 'label remove solo pilot:held-until:1000000' "$R6A_ACT" && grep -q 'dolt commit' "$R6A_ACT"; then
    ok "R6 held-until-alone (ga-eplel5u): a sweep whose only act is that strip is COUNTED — the Dolt working set is committed, so the strip is visible to other readers"
  else
    bad "R6 held-until-alone (ga-eplel5u): the lone strip was not committed (auto-commit is off: the strip would stay invisible) — recorded: $(tr '\n' ';' < "$R6A_ACT")"
  fi

  # DRY-RUN makes no changes
  : > "$ACT"; LCJ_DRY_RUN=1; run_sweep
  [ ! -s "$ACT" ] && ok "DRY_RUN performs zero mutations" || bad "DRY_RUN mutated beads"
  # ga-51sbkb: every run_sweep() call below this point (the R4 hysteresis
  # e2e block) needs REAL mutations to land in $ACT to assert on them — a
  # DRY_RUN left dangling here would make _unassign() silently no-op while
  # the ledger bookkeeping still advances/clears as if it had acted,
  # exactly the false-pass this reset prevents.
  LCJ_DRY_RUN=0

  # ── R5 backlog drain, across sweeps (ga-a05uwz) ────────────────────────────
  # Live 2026-10-09: ~1,429 closed beads carried ctx:ready that R5 could never verify
  # ("unresolved" never mutated the bead, and the already-story:done ones hit a silent
  # `continue`), so EVERY sweep re-ran `bd show` + a per-bead `git for-each-ref` over the same
  # set — a 10-minute sweep took 72 min to 2h24. The main-flow shim above is STATELESS (fixed
  # JSON), so it can show what ONE sweep does to a bead but never what the NEXT sweep does
  # about it — which is the whole bug. This shim is stateful: a bead whose ctx:ready was
  # stripped disappears from the next `list -l ctx:ready --status closed`, exactly as in bd.
  # It also records every `bd show` and (via the git wrapper) every git call, so "the 2nd
  # sweep doesn't even look at it" is measured as zero lookups, not inferred from a label.
  export R5T_DIR="$TMP" R5T_ACT="$ACT"
  cat > "$TMP/bd-r5" <<'R5SHIM'
#!/usr/bin/env bash
a="$*"
case "$a" in
  *"list -l ctx:ready --status closed"*)
    [ "${LCJ_TEST_R5_LIST_FAIL:-0}" = "1" ] && exit 1
    jq -c --rawfile s "$R5T_DIR/r5-stripped" '($s | split("\n")) as $x | map(select(.id as $i | ($x | index($i)) | not))' "$R5T_DIR/r5-cands.json" ;;
  *" show "*) echo "$a" >> "$R5T_DIR/r5-show-calls"; echo '[]' ;;
  *"label remove"*)
    echo "$a" >> "$R5T_DIR/r5-attempts"
    [ "${LCJ_TEST_R5_STRIP_FAIL:-0}" = "1" ] && exit 1
    echo "$a" >> "$R5T_ACT"
    printf '%s\n' "$a" | awk '{for(i=1;i<=NF;i++) if ($i=="remove" && $(i+2)=="ctx:ready") print $(i+1)}' >> "$R5T_DIR/r5-stripped" ;;
  *"label add"*|*"update"*|*"dolt commit"*|*"undefer"*) echo "$a" >> "$R5T_ACT" ;;
  *) echo '[]' ;;
esac
R5SHIM
  chmod +x "$TMP/bd-r5"
  cat > "$TMP/git-r5" <<'R5GIT'
#!/usr/bin/env bash
echo "$*" >> "$R5T_DIR/git-calls"
# LCJ_TEST_GIT_FAIL injects the third state — "git could not tell me" (rc 128: broken repo, ref
# lock, no origin) — into ONE family of calls and leaves the rest healthy. rc 128 is deliberately
# NOT rc 1: for rev-parse --verify -q, 1 is a real answer ("no such ref"); 128 is no answer.
#   foreachref  the ref listing fails          mergebase  merge-base --is-ancestor fails
#   revparse    a candidate's rev-parse fails  nomain     origin/main does not resolve
#   fetch       git fetch fails (refs are stale)
case "${LCJ_TEST_GIT_FAIL:-}" in
  foreachref) case "$*" in *for-each-ref*) exit 128 ;; esac ;;
  mergebase)  case "$*" in *is-ancestor*) exit 128 ;; esac ;;
  revparse)   case "$*" in *rev-parse*"fix/"*) exit 128 ;; esac ;;
  nomain)     case "$*" in *rev-parse*"origin/main"*) exit 1 ;; *is-ancestor*) exit 128 ;; esac ;;
  fetch)      case "$*" in *" fetch "*) exit 1 ;; esac ;;
esac
exec "$R5T_DIR/git" "$@"
R5GIT
  chmod +x "$TMP/git-r5"
  _r5t_reset() { : > "$TMP/r5-stripped"; : > "$TMP/r5-show-calls"; : > "$TMP/r5-attempts"; : > "$TMP/git-calls"; : > "$ACT"; }
  _r5t_count() { local c; c=$(grep -c -- "$1" "$2" 2>/dev/null) || true; echo "${c:-0}"; }
  BD_MAIN="$BD"; GIT_MAIN="$LCJ_GIT"; BD="$TMP/bd-r5"; LCJ_GIT="$TMP/git-r5"
  R5_BATCH_MAX=100

  # Scenario 1 — the bead's own acceptance test: closed+ctx:ready with no branch → the 1st sweep
  # strips ctx:ready, the 2nd doesn't even look at it. Controls: an already-story:done bead
  # (strip only, no git), a merged one (still stamped story:done), a stranded one (still alone).
  _r5t_reset
  echo '[{"id":"s2-unv","labels":["ctx:ready"]},{"id":"s2-done","labels":["ctx:ready","story:done"]},{"id":"r5m","labels":["ctx:ready"]},{"id":"r5s","labels":["ctx:ready"]}]' > "$TMP/r5-cands.json"
  run_sweep
  grep -q 'label remove s2-unv ctx:ready' "$ACT" && ok "R5 2-sweep (ga-a05uwz): sweep 1 strips ctx:ready from the unverifiable bead" || bad "R5 2-sweep (ga-a05uwz): sweep 1 did not strip ctx:ready from s2-unv"
  grep -q 'label add s2-unv' "$ACT" && bad "R5 2-sweep (ga-a05uwz): stamped a label on s2-unv without merge proof — the mutant 'R5 stamps story:done unproven' (ga-to242)" || ok "R5 2-sweep (ga-a05uwz): s2-unv got NO story:done (no merge proof)"
  grep -q 'label remove s2-done ctx:ready' "$ACT" && ok "R5 2-sweep (ga-a05uwz): sweep 1 strips the leftover ctx:ready of an already-story:done bead" || bad "R5 2-sweep (ga-a05uwz): s2-done (story:done) kept its leftover ctx:ready"
  grep -q 'label add s2-done' "$ACT" && bad "R5 2-sweep (ga-a05uwz): relabelled s2-done" || ok "R5 2-sweep (ga-a05uwz): s2-done's lifecycle labels untouched"
  grep -q 'label add r5m story:done' "$ACT" && ok "R5 2-sweep (ga-a05uwz): a MERGED bead still gets story:done (merge-proof path intact)" || bad "R5 2-sweep (ga-a05uwz): merged r5m lost its story:done stamp"
  grep -q 'r5s' "$ACT" && bad "R5 2-sweep (ga-a05uwz): touched the STRANDED bead r5s (unmerged branch — must stay as-is for manual recovery)" || ok "R5 2-sweep (ga-a05uwz): stranded r5s left alone"
  [ ! -s "$TMP/r5-show-calls" ] && ok "R5 2-sweep (ga-a05uwz): no per-bead 'bd show' — labels come from the list JSON already in hand" || bad "R5 2-sweep (ga-a05uwz): R5 still issues a 'bd show' per candidate ($(wc -l < "$TMP/r5-show-calls") calls) — a Dolt round-trip per bead per sweep"
  [ "$(_r5t_count for-each-ref "$TMP/git-calls")" = "3" ] && ok "R5 2-sweep (ga-a05uwz): git verification ran for exactly the 3 beads that need it (s2-done needs none)" || bad "R5 2-sweep (ga-a05uwz): expected 3 for-each-ref (s2-unv, r5m, r5s), got $(_r5t_count for-each-ref "$TMP/git-calls")"
  [ "$(_r5t_count 's2-unv' "$LOG")" = "1" ] && ok "R5 2-sweep (ga-a05uwz): the unverified bead is logged once" || bad "R5 2-sweep (ga-a05uwz): s2-unv logged $(_r5t_count 's2-unv' "$LOG") times in sweep 1 (want 1)"
  : > "$ACT"; : > "$TMP/git-calls"
  run_sweep
  grep -qE 's2-unv|s2-done|r5m' "$ACT" && bad "R5 2-sweep (ga-a05uwz): sweep 2 touched a bead sweep 1 already settled" || ok "R5 2-sweep (ga-a05uwz): sweep 2 mutates nothing it already settled"
  [ "$(_r5t_count for-each-ref "$TMP/git-calls")" = "1" ] && ok "R5 2-sweep (ga-a05uwz): sweep 2 verifies ONLY the one bead still pending (stranded r5s) — the settled ones cost nothing" || bad "R5 2-sweep (ga-a05uwz): sweep 2 ran $(_r5t_count for-each-ref "$TMP/git-calls") for-each-ref, want 1 — settled beads are still being re-verified"
  [ ! -s "$TMP/r5-show-calls" ] && ok "R5 2-sweep (ga-a05uwz): sweep 2 issued no 'bd show' either" || bad "R5 2-sweep (ga-a05uwz): sweep 2 issued 'bd show' calls"
  [ "$(_r5t_count 's2-unv' "$LOG")" = "1" ] && ok "R5 2-sweep (ga-a05uwz): still ONE log line for s2-unv after sweep 2 (log once, not every sweep)" || bad "R5 2-sweep (ga-a05uwz): s2-unv logged $(_r5t_count 's2-unv' "$LOG") times after 2 sweeps (want 1)"

  # Scenario 2 — the initial cleanup runs in paced batches, never ~1,4k mutations in one burst.
  # 7 unverifiable beads, cap 3 per sweep → 3 + 3 + 1, then silence.
  _r5t_reset
  jq -nc '[range(0;7) | {id: "capu-\(.)", labels: ["ctx:ready"]}]' > "$TMP/r5-cands.json"
  R5_BATCH_MAX=3; _cap0=$(_r5t_count 'R5 batch-cap' "$LOG")
  run_sweep
  [ "$(_r5t_count 'label remove capu-' "$ACT")" = "3" ] && ok "R5 batch (ga-a05uwz): sweep 1 strips exactly R5_BATCH_MAX (3) of 7" || bad "R5 batch (ga-a05uwz): sweep 1 stripped $(_r5t_count 'label remove capu-' "$ACT") of 7 (cap 3)"
  [ "$(_r5t_count for-each-ref "$TMP/git-calls")" = "3" ] && ok "R5 batch (ga-a05uwz): verification is capped too (3 git lookups, not 7)" || bad "R5 batch (ga-a05uwz): $(_r5t_count for-each-ref "$TMP/git-calls") git lookups in a capped sweep (want 3)"
  [ "$(( $(_r5t_count 'R5 batch-cap' "$LOG") - _cap0 ))" = "1" ] && ok "R5 batch (ga-a05uwz): one 'batch-cap' line says how many were deferred" || bad "R5 batch (ga-a05uwz): expected exactly one batch-cap log line after sweep 1"
  : > "$ACT"; run_sweep
  [ "$(_r5t_count 'label remove capu-' "$ACT")" = "3" ] && ok "R5 batch (ga-a05uwz): sweep 2 drains the next 3" || bad "R5 batch (ga-a05uwz): sweep 2 stripped $(_r5t_count 'label remove capu-' "$ACT") (want 3)"
  : > "$ACT"; run_sweep
  [ "$(_r5t_count 'label remove capu-' "$ACT")" = "1" ] && ok "R5 batch (ga-a05uwz): sweep 3 drains the last 1" || bad "R5 batch (ga-a05uwz): sweep 3 stripped $(_r5t_count 'label remove capu-' "$ACT") (want 1)"
  [ "$(( $(_r5t_count 'R5 batch-cap' "$LOG") - _cap0 ))" = "2" ] && ok "R5 batch (ga-a05uwz): no batch-cap line once nothing is deferred (2 total across 3 sweeps)" || bad "R5 batch (ga-a05uwz): batch-cap line count off after sweep 3"
  : > "$ACT"; : > "$TMP/git-calls"; run_sweep
  [ "$(_r5t_count 'label remove capu-' "$ACT")" = "0" ] && [ "$(_r5t_count for-each-ref "$TMP/git-calls")" = "0" ] && ok "R5 batch (ga-a05uwz): backlog drained — sweep 4 does zero R5 work" || bad "R5 batch (ga-a05uwz): sweep 4 still doing R5 work after the backlog drained"

  # Scenario 3 — Dolt unhappy: a strip that bd REJECTED must not be logged as done, and a run of
  # failures must stop the batch instead of hammering a struggling Dolt with the whole backlog.
  _r5t_reset
  jq -nc '[range(0;6) | {id: "capf-\(.)", labels: ["ctx:ready"]}]' > "$TMP/r5-cands.json"
  R5_BATCH_MAX=100
  export LCJ_TEST_R5_STRIP_FAIL=1; run_sweep; export LCJ_TEST_R5_STRIP_FAIL=0
  [ "$(_r5t_count 'label remove' "$TMP/r5-attempts")" = "3" ] && ok "R5 failure (ga-a05uwz): 3 consecutive bd failures abort the batch (3 attempts, not 6)" || bad "R5 failure (ga-a05uwz): $(_r5t_count 'label remove' "$TMP/r5-attempts") strip attempts against a failing bd (want 3)"
  grep -q 'unverified-stripped.*capf-' "$LOG" && bad "R5 failure (ga-a05uwz): logged a strip as done though bd rejected it — a lie in the log" || ok "R5 failure (ga-a05uwz): nothing logged as stripped when bd failed"
  : > "$ACT"; run_sweep
  [ "$(_r5t_count 'label remove capf-' "$ACT")" = "6" ] && ok "R5 failure (ga-a05uwz): next sweep retries and strips all 6 (nothing was lost)" || bad "R5 failure (ga-a05uwz): recovery sweep stripped $(_r5t_count 'label remove capf-' "$ACT") of 6"

  # Scenario 4 — "git could not tell me" is not "there is nothing to find" (gate round 1,
  # root-class:error-vs-empty). Stripping ctx:ready on `unresolved` is an IRREVERSIBLE exit from R5's
  # sweep, and `unresolved` used to be ALSO what a failed git read produced (the for-each-ref pipeline
  # turned an error into an empty list; merge-base rc>1 became "unknown" → inconclusive). Strip on that
  # and the bead is never re-verified, so once git recovers the stranded alert — the only breadcrumb of
  # a false-close — can never fire for it. Three beads: gf-none (no branch anywhere), gfs-stranded (a
  # real UNMERGED branch), r5m (a merged one). Each mode breaks ONE family of git calls for one sweep.
  _r5t_newlog() { tail -n +"$(( $1 + 1 ))" "$LOG"; }
  _r5t_gitfail() {  # mode → one sweep over the three beads with that git call family failing
    _r5t_reset; : > "$NOTIFY_LOG"; _lg0=$(wc -l < "$LOG")
    echo '[{"id":"gf-none","labels":["ctx:ready"]},{"id":"gfs-stranded","labels":["ctx:ready"]},{"id":"r5m","labels":["ctx:ready"]}]' > "$TMP/r5-cands.json"
    export LCJ_TEST_GIT_FAIL="$1"; run_sweep; export LCJ_TEST_GIT_FAIL=""
  }
  _r5t_unverifiable_logged() {  # the third state must be LOUD: one summary line for the sweep, not silence
    [ "$(_r5t_newlog "$_lg0" | grep -c 'R5 unverifiable')" = "1" ]
  }

  # 4a: the ref listing fails (rc 128) → NOTHING can be concluded about any of the three.
  _r5t_gitfail foreachref
  [ ! -s "$ACT" ] && ok "R5 git-fail (ga-a05uwz): a failed ref listing mutates NOTHING — it is not an empty list" || bad "R5 git-fail (ga-a05uwz): a sweep whose git for-each-ref FAILED still mutated beads: $(tr '\n' ';' < "$ACT")"
  _r5t_unverifiable_logged && ok "R5 git-fail (ga-a05uwz): the failed ref listing is reported (one 'R5 unverifiable' line), not silent" || bad "R5 git-fail (ga-a05uwz): no single 'R5 unverifiable' line for a failed ref listing"
  _r5t_newlog "$_lg0" | grep -q 'no branch matching' && bad "R5 git-fail (ga-a05uwz): logged 'no branch matching' though git never answered — the log lies about WHY" || ok "R5 git-fail (ga-a05uwz): no false 'no branch matching' reason logged"
  grep -q 'gfs-stranded' "$NOTIFY_LOG" && bad "R5 git-fail (ga-a05uwz): stranded alert fired off a failed git read" || ok "R5 git-fail (ga-a05uwz): no stranded alert off a failed git read"
  # 4b/4c: the listing works but a verdict call fails (merge-base rc 128 / candidate rev-parse rc 128):
  # the bead with NO candidate is genuinely branchless (strip is right); every bead that HAS a
  # candidate git could not judge stays untouched — it might be the merged one, or the stranded one.
  for _m in mergebase revparse; do
    _r5t_gitfail "$_m"
    grep -q 'label remove gf-none ctx:ready' "$ACT" && ok "R5 git-fail/$_m (ga-a05uwz): a bead with no candidate branch at all is still stripped (listing worked, so 'none' is a real answer)" || bad "R5 git-fail/$_m (ga-a05uwz): gf-none (no branch) not stripped"
    grep -qE 'gfs-stranded|r5m' "$ACT" && bad "R5 git-fail/$_m (ga-a05uwz): mutated a bead whose branch git could not judge: $(tr '\n' ';' < "$ACT")" || ok "R5 git-fail/$_m (ga-a05uwz): beads with an unjudgeable candidate branch left untouched"
    _r5t_unverifiable_logged && ok "R5 git-fail/$_m (ga-a05uwz): one 'R5 unverifiable' line" || bad "R5 git-fail/$_m (ga-a05uwz): expected exactly one 'R5 unverifiable' line"
    grep -q 'gfs-stranded' "$NOTIFY_LOG" && bad "R5 git-fail/$_m (ga-a05uwz): stranded alert off an unjudgeable branch" || ok "R5 git-fail/$_m (ga-a05uwz): no stranded alert off an unjudgeable branch"
  done

  # 4d: origin/main does not resolve (rig topology is inconsistent — the file header says so):
  # nothing can be judged against a missing reference, including "no branch" and "missing".
  _r5t_gitfail nomain
  [ ! -s "$ACT" ] && ok "R5 git-fail/nomain (ga-a05uwz): no origin/main → nothing mutated" || bad "R5 git-fail/nomain (ga-a05uwz): mutated beads with no origin/main to judge against: $(tr '\n' ';' < "$ACT")"
  _r5t_unverifiable_logged && ok "R5 git-fail/nomain (ga-a05uwz): one 'R5 unverifiable' line" || bad "R5 git-fail/nomain (ga-a05uwz): expected exactly one 'R5 unverifiable' line"

  # 4e: the fetch fails → refs are STALE. A merge that was already on origin/main stays merged
  # (ancestry only grows), so positive proof is still trusted; but "no branch" / "unmerged" off stale
  # refs may just mean "pushed since the last fetch", so those beads stay untouched.
  _r5t_gitfail fetch
  grep -q 'label add r5m story:done' "$ACT" && ok "R5 git-fail/fetch (ga-a05uwz): positive merge proof is still trusted on stale refs" || bad "R5 git-fail/fetch (ga-a05uwz): r5m (merged) not stamped — a fetch failure froze even positive proof"
  grep -qE 'gf-none|gfs-stranded' "$ACT" && bad "R5 git-fail/fetch (ga-a05uwz): acted on a 'no branch'/'unmerged' conclusion drawn from stale refs: $(tr '\n' ';' < "$ACT")" || ok "R5 git-fail/fetch (ga-a05uwz): no-branch / unmerged conclusions off stale refs left untouched"
  _r5t_newlog "$_lg0" | grep -q 'R5 fetch-failed' && ok "R5 git-fail/fetch (ga-a05uwz): the failed fetch is logged" || bad "R5 git-fail/fetch (ga-a05uwz): no 'R5 fetch-failed' line"
  _r5t_unverifiable_logged && ok "R5 git-fail/fetch (ga-a05uwz): one 'R5 unverifiable' line" || bad "R5 git-fail/fetch (ga-a05uwz): expected exactly one 'R5 unverifiable' line"
  grep -q 'gfs-stranded' "$NOTIFY_LOG" && bad "R5 git-fail/fetch (ga-a05uwz): stranded alert off stale refs" || ok "R5 git-fail/fetch (ga-a05uwz): no stranded alert off stale refs"

  # 4f: outage → recovery, with the bd shim's REAL persistence: a bead whose ctx:ready was stripped
  # leaves R5's list for good ($TMP/r5-stripped is deliberately NOT reset between the two sweeps).
  # That is the harm itself — strip during the outage and the recovery sweep never sees the bead, so
  # r5m never gets story:done and gfs-stranded's alert (the only breadcrumb of a false-close) never fires.
  # Runs LAST on purpose: the recovery sweep plants the stranded-notify cooldown marker for gfs-stranded,
  # which would make every "no stranded alert" assertion above vacuous if it ran earlier.
  _r5t_gitfail foreachref
  : > "$ACT"; : > "$NOTIFY_LOG"; run_sweep
  grep -q 'label remove gf-none ctx:ready' "$ACT" && ok "R5 git-fail (ga-a05uwz): after recovery the genuinely branchless bead is stripped (the outage left it in R5's list)" || bad "R5 git-fail (ga-a05uwz): gf-none was lost from R5's list while git was down"
  grep -q 'label add r5m story:done' "$ACT" && ok "R5 git-fail (ga-a05uwz): after recovery the merged bead still gets story:done" || bad "R5 git-fail (ga-a05uwz): r5m lost its story:done stamp across a git outage"
  grep -q 'gfs-stranded' "$ACT" && bad "R5 git-fail (ga-a05uwz): touched the stranded bead after recovery" || ok "R5 git-fail (ga-a05uwz): stranded bead left alone after recovery"
  grep -q 'gfs-stranded' "$NOTIFY_LOG" && ok "R5 git-fail (ga-a05uwz): after recovery the stranded alert fires — the false-close breadcrumb survived the outage" || bad "R5 git-fail (ga-a05uwz): the stranded alert for gfs-stranded never fired after git recovered — the strip destroyed its only breadcrumb"

  # Scenario 5 — a FAILED `bd list` is not "the backlog is drained" (same family, on the sweep's own
  # input: an empty string reads exactly like zero R5 work, which is the metric this bead is measured by).
  _r5t_reset; _lg0=$(wc -l < "$LOG")
  echo '[{"id":"ls-1","labels":["ctx:ready"]}]' > "$TMP/r5-cands.json"
  export LCJ_TEST_R5_LIST_FAIL=1; run_sweep; export LCJ_TEST_R5_LIST_FAIL=0
  _r5t_newlog "$_lg0" | grep -q 'R5 list-failed' && ok "R5 list-fail (ga-a05uwz): a failed bd list is reported, not read as 'nothing to do'" || bad "R5 list-fail (ga-a05uwz): a failed bd list was silent — it reads as 'backlog drained'"
  grep -q 'ls-1' "$ACT" && bad "R5 list-fail (ga-a05uwz): acted on a bead off a failed list" || ok "R5 list-fail (ga-a05uwz): nothing acted on off a failed list"
  : > "$ACT"; run_sweep
  grep -q 'label remove ls-1 ctx:ready' "$ACT" && ok "R5 list-fail (ga-a05uwz): the next healthy sweep settles it (nothing was lost)" || bad "R5 list-fail (ga-a05uwz): ls-1 not settled after bd recovered"

  BD="$BD_MAIN"; LCJ_GIT="$GIT_MAIN"; unset R5_BATCH_MAX R5T_DIR R5T_ACT LCJ_TEST_GIT_FAIL LCJ_TEST_R5_LIST_FAIL

  # ── Bootstrap coverage for the LCJ_STORES derivation (ga-3xfndz) ───────────
  # Every assertion above ran run_sweep() in-process with GC/BD/LCJ_NOTIFY
  # already swapped to hermetic shims — but the derivation block explicitly
  # skips itself whenever "${1:-}" = "--selftest" (see that block's own
  # comment, right after notify_fail() near the top of this file), precisely
  # so those ~200 assertions never shell out to the real `gc` binary. That
  # means NONE of them exercise the derivation code at all. Per memory
  # hermetic-selftest-cannot-test-the-bootstrap-it-stubs: a selftest that
  # early-returns/skips past a bootstrap section proves nothing about that
  # section, no matter how much runs on the other side of the skip — the
  # fix there was a real mol-dog-backup script that passed 20/20 while a
  # line past its own lib-mode early-return would have killed every Dolt
  # backup city-wide. Close that gap the same way: invoke the REAL script
  # file as a genuine subprocess (bash "$0" --print-stores) — never
  # sourced, never stubbed — so the derivation lines actually execute.
  # LCJ_LOG/LCJ_NOTIFY are always overridden to $TMP paths (reusing the
  # existing notify shim) so these calls never touch the real janitor log
  # or fire a real push notification.
  BOOT_LOG="$TMP/boot.log"

  # 1. Test seam (requirement #3): explicit LCJ_STORES wins over derivation
  #    even with a broken GC — this is also what every assertion ABOVE this
  #    point implicitly relies on (LCJ_STORES="$TMP" at selftest setup).
  _boot_override=$(LCJ_STORES="fixture-a fixture-b" LCJ_GC="$TMP/does-not-exist" LCJ_LOG="$BOOT_LOG" LCJ_NOTIFY="$TMP/notify" bash "$0" --print-stores 2>/dev/null)
  [ "$_boot_override" = "fixture-a fixture-b" ] \
    && ok "bootstrap (ga-3xfndz): explicit LCJ_STORES wins over derivation even with a broken GC" \
    || bad "bootstrap (ga-3xfndz): explicit LCJ_STORES was not honored verbatim (got: '$_boot_override')"

  # 2. Derivation FAILS (gc exits non-zero) → falls back to the ORIGINAL
  #    static 3-store default — this file's entire behavior before
  #    ga-3xfndz — never empty, never a crash, and logs+notifies DEGRADED
  #    rather than failing silently.
  cat > "$TMP/gc-broken" <<'BROKENSHIM'
#!/usr/bin/env bash
exit 1
BROKENSHIM
  chmod +x "$TMP/gc-broken"
  : > "$BOOT_LOG"; : > "$NOTIFY_LOG"
  _boot_fallback=$(LCJ_GC="$TMP/gc-broken" LCJ_LOG="$BOOT_LOG" LCJ_NOTIFY="$TMP/notify" bash "$0" --print-stores 2>/dev/null)
  [ "$_boot_fallback" = "/Users/athos/gt/.gascity-gastown-hq /Users/athos/gt/whatsapp_automation /Users/athos/gt/property_scrapers" ] \
    && ok "bootstrap (ga-3xfndz): gc rig list failure falls back to the static 3-store default" \
    || bad "bootstrap (ga-3xfndz): fallback did not match the static default (got: '$_boot_fallback')"
  grep -q 'DEGRADED lcj-stores' "$BOOT_LOG" 2>/dev/null \
    && ok "bootstrap (ga-3xfndz): gc rig list failure logs DEGRADED (not silent)" \
    || bad "bootstrap (ga-3xfndz): gc rig list failure did NOT log DEGRADED"
  grep -q 'lifecycle-coherence-janitor' "$NOTIFY_LOG" 2>/dev/null \
    && ok "bootstrap (ga-3xfndz): gc rig list failure fires a push notification (degradation is not silent)" \
    || bad "bootstrap (ga-3xfndz): gc rig list failure did NOT notify"

  # 3. Derivation SUCCEEDS with rigs beyond the static 3 — the actual bug
  #    (lexbh/marketing/gastown/deacon were unreachable before this fix,
  #    solely because they were never in the hardcoded list; lx-fdl sat
  #    past its own pilot:held-until for 19 days as a result). REPROVA
  #    against the pre-fix script — before ga-3xfndz, LCJ_STORES was
  #    ALWAYS the static 3 regardless of what `gc rig list` returned, so
  #    these 4 extra fixture rigs could never have appeared — and PASSES
  #    after this fix.
  mkdir -p "$TMP/rig-hq" "$TMP/rig-wa" "$TMP/rig-ps" "$TMP/rig-lexbh" "$TMP/rig-marketing" "$TMP/rig-gastown" "$TMP/rig-deacon"
  cat > "$TMP/gc-multirig" <<GCMULTISHIM
#!/usr/bin/env bash
case "\$*" in
  *"rig list --json"*) cat <<'JSON'
{"rigs":[{"name":"gascity","path":"$TMP/rig-hq"},{"name":"whatsapp_automation","path":"$TMP/rig-wa"},{"name":"property_scrapers","path":"$TMP/rig-ps"},{"name":"lexbh","path":"$TMP/rig-lexbh"},{"name":"marketing","path":"$TMP/rig-marketing"},{"name":"gastown","path":"$TMP/rig-gastown"},{"name":"deacon","path":"$TMP/rig-deacon"}]}
JSON
    ;;
  *) echo '{}' ;;
esac
GCMULTISHIM
  chmod +x "$TMP/gc-multirig"
  _boot_derived=$(LCJ_GC="$TMP/gc-multirig" LCJ_LOG="$BOOT_LOG" LCJ_NOTIFY="$TMP/notify" bash "$0" --print-stores 2>/dev/null)
  case "$_boot_derived" in
    *"rig-lexbh"*) ok "bootstrap (ga-3xfndz): derived LCJ_STORES includes a rig outside the old static 3 (lexbh) — the exact gap lx-fdl fell through" ;;
    *) bad "bootstrap (ga-3xfndz): derived LCJ_STORES did NOT include lexbh (got: '$_boot_derived')" ;;
  esac
  _boot_derived_count=$(printf '%s\n' "$_boot_derived" | tr ' ' '\n' | grep -c .)
  [ "$_boot_derived_count" -eq 7 ] \
    && ok "bootstrap (ga-3xfndz): derived LCJ_STORES carries all 7 live rigs, none dropped" \
    || bad "bootstrap (ga-3xfndz): expected 7 derived stores, got $_boot_derived_count ('$_boot_derived')"

  # ── R4 hysteresis, end-to-end across sweeps (ga-51sbkb) ────────────────────
  # The assertions above (the main run_sweep() call near the top) already
  # proved a single sweep only COUNTS r4-asg's provably-dead verdict and
  # never acts on it. This block proves the other half of the same contract:
  # the fix must delay R4's clear, not disable it — a genuinely, permanently
  # dead assignee still has to go, or R4 stops doing the one job it exists
  # for. Isolated to its own ledger file (a fresh path under $TMP) so it
  # neither inherits nor is confused by whatever count the main flow's own
  # run_sweep() calls already left in the DEFAULT ($TMP/log-derived) ledger.
  LCJ_R4_LEDGER="$TMP/r4-ledger-e2e.json"; export LCJ_R4_LEDGER
  : > "$ACT"
  run_sweep
  grep -q 'update r4-asg --assignee' "$ACT" \
    && bad "R4 hysteresis (ga-51sbkb): cleared r4-asg on its FIRST sweep against a fresh ledger — a lone provably-dead snapshot must never act immediately" \
    || ok "R4 hysteresis (ga-51sbkb): first sweep against a fresh ledger only counts r4-asg (1/2), does not clear it"
  grep -q '"r4-asg"' "$LCJ_R4_LEDGER" 2>/dev/null \
    && ok "R4 hysteresis (ga-51sbkb): first sweep recorded r4-asg in the confirmation ledger" \
    || bad "R4 hysteresis (ga-51sbkb): ledger does not contain r4-asg after sweep 1 (got: $(cat "$LCJ_R4_LEDGER" 2>/dev/null))"
  : > "$ACT"
  run_sweep
  grep -q 'update r4-asg --assignee' "$ACT" \
    && ok "R4 hysteresis (ga-51sbkb): SECOND consecutive provably-dead sweep clears the genuinely-phantom assignee (confirmed 2/2)" \
    || bad "R4 hysteresis (ga-51sbkb): still not cleared after 2 consecutive confirming sweeps — fix must not disable R4 entirely"
  grep -q '"r4-asg"' "$LCJ_R4_LEDGER" 2>/dev/null \
    && bad "R4 hysteresis (ga-51sbkb): r4-asg still sitting in the ledger after R4 acted on it (must be removed once cleared)" \
    || ok "R4 hysteresis (ga-51sbkb): ledger entry removed once R4 acted on it"
  grep -q 'update r4-recent-dead --assignee' "$ACT" \
    && bad "R4 update-grace (ga-51sbkb): cleared a recently-updated bead on the SECOND sweep too — grace must protect it on every sweep it stays fresh, not just the first" \
    || ok "R4 update-grace (ga-51sbkb): recently-updated bead still protected on the second sweep"
  unset LCJ_R4_LEDGER

  echo ""; echo "lifecycle-coherence-janitor selftest: PASS=$PASS FAIL=$FAIL"; [ "$FAIL" -eq 0 ] && exit 0 || exit 1
fi

run_sweep
