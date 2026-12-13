#!/usr/bin/env python3
"""Pipeline throughput heartbeat — detects flow==0-under-demand the other monitors miss.

WHY THIS EXISTS (ga-kcb2b). The two existing monitors key on gate FAILURE
SIGNATURES — gate-health-monitor on JSONL events (TIMEOUT, REAL-JAM, GATE-NOMERGE),
gate-recovery-watchdog on dispatcher-log signatures (2+ TIMEOUT, head-of-line,
spawn-outage, >40min pilot-log silence). Both are BLIND to three real failure modes
that slipped every monitor on 2026-06-11:

  (a) Pilot running-but-dispatching-zero. The Pilot keeps sweeping and logs a line
      every sweep, so the watchdog's >40min log-silence detector never trips — yet
      `dispatched=0` sweep after sweep while bugs sit ready and lane slots are free.
  (b) The bare-main false-fail storm. A run can FF-merge to GitHub yet FAIL the
      durable-landing audit (merge SHA not an ancestor of rig-canonical/origin main —
      a shared-remote clobber). Runs COMPLETE, so to a pure outcome-counter it looks
      like flow; nothing merges durably. This needs its OWN log signature.
  (c) Per-session rot. A single in-flight worker (gate-reviewer / dog) can freeze for
      hours with zero transitions while AGGREGATE flow is nonzero, so no flow-based
      check sees it.

DESIGN (adversarially hardened — pure outcome-based is INSUFFICIENT):
  - Built from APPEND-ONLY LOG timestamps (pilot/gate dispatcher logs) and the runtime
    session list — NOT live bead/Dolt queries. A monitor that polls Dolt would wedge
    on the very data-plane stall it is meant to police. (`gc session list` reads the
    supervisor runtime, not Dolt, so it stays safe when Dolt is sick.)
  - Primary signal = FLOW-UNDER-DEMAND, checked independently for each pipeline stage:
      * Pilot dispatch: every completed sweep in the window dispatched 0, the most
        recent sweep HAD candidates (a `Dispatch tier: X (N candidate(s))` line, not
        `No dispatchable candidates`), AND lane slots were free. The slots+demand
        guards prevent false positives on an empty backlog or a saturated pool.
      * Gate merge: zero `Gate PASSED` in the window WHILE queued markers exist AND no
        review is legitimately in-flight younger than its own timeout AND the gate is not
        deliberately throttling reviews via the ga-cw4pm headroom logic (a fresh `Headroom
        DEFER` line — Dolt protection, not a stall; ga-r1u20) AND the dispatcher's latest
        admission decision is not a deliberate pause (RAM pressure / global session cap /
        drain window / quiet hours — ga-wduv5z; a condition-driven pause stops suppressing
        after ADMISSION_PAUSE_CEILING_SEC) AND no run is mid-ASSEMBLY (the newest `Spawning N
        independent reviewer session(s)` line is not yet admitted/aborted and its chain of spawn
        attempts is under ASSEMBLY_CEILING_SEC — ga-7wcq1l; the first `still in flight` poll only
        lands on the sweep AFTER the run is admitted). The in-flight + throttle guards are what
        stop a single honest 40-minute review, or an intentional deferral, from tripping the alarm.
  - SPECIFIC assertion for the bare-main storm (pure-outcome cannot see it): alert on
    the `Durable-landing ... FAILED / not ancestor` log pattern within the window.
  - Per-session liveness: alert on any ephemeral worker session (gate-reviewer / dog)
    that is active-but-frozen — `last_active` older than the rot threshold.
  - ON ALERT → hand off to the ga-afytf repair-agent mechanism: route the runbook to
    the gastown.dog pool (`gc sling --stdin`) and spawn a dog directly
    (`gc session new --no-attach`) so recovery does not depend on the demand
    reconciler the stall may itself have wedged. Spawns are RATE-LIMITED per kind AND
    globally — the repair agent needs Dolt + `gc prime` to boot, so during saturation
    a swarm of repair dogs would just fail to boot and add load. Mayor/Athos get a
    notify only; escalate 🚨 to Athos only after repeated unresolved cycles.

Recovers silently: when the corresponding flow resumes, that kind's state resets.
Never crashes (every external call guarded); silence = healthy.
"""
import json, time, subprocess, os, re
import sys as _sys
_sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__))))
from gc_ledger import gc_ledger_append as _ledger

CITY = os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
PILOT_LOG = os.path.join(CITY, ".gc/logs/pilot-dispatcher.log")
DISPATCH_LOG = os.path.join(CITY, ".gc/logs/quality-gate-dispatcher.log")
NOTIFY = "/Users/athos/.local/bin/notify"
DOG_TEMPLATE = "gastown.dog"   # utility pool the repair agent is spawned into (ga-afytf)

# imp14: flow-authority advisory file (written by TSW after it escalates to Mayor).
# PTH defers repair-dog spawning for pilot/gate-merge kinds when TSW is the active
# authority — those signals overlap and stacking repair dogs adds load without benefit.
# durable and session-rot are UNIQUE to PTH and are never suppressed.
_FLOW_AUTHORITY_FILE = os.environ.get(
    "PTH_FLOW_AUTHORITY_FILE",
    os.path.join(CITY, ".gc/runtime/flow-authority.json"))
_PTH_FLOW_AUTHORITY_DEFER = os.environ.get("PTH_FLOW_AUTHORITY_DEFER", "1") == "1"
# Kinds whose repair-dog spawn is suppressed when TSW is active (overlap with TSW signals).
_PTH_TSW_SUPPRESS_KINDS = frozenset(["pilot", "gate-merge"])


def _tsw_flow_authority_active(now):
    """imp14: return True if TSW has escalated and is the active flow authority."""
    if not _PTH_FLOW_AUTHORITY_DEFER:
        return False
    try:
        with open(_FLOW_AUTHORITY_FILE) as f:
            data = json.load(f)
        return float(data.get("expires_at", 0)) > now
    except Exception:
        return False

# ── cadence / thresholds ─────────────────────────────────────────────────────
POLL_SEC = 300                 # throughput cadence (matches Pilot/delivery 5-min sweep)
FLOW_WINDOW_SEC = 1800         # rolling window for flow-under-demand judgements (30min)
MIN_PILOT_SWEEPS = 2           # need >=2 all-zero completes before calling a pilot stall
                               # (filters a single benign lane-race sweep)
REVIEW_FRESH_SEC = 2700        # a gate review with elapsed < this is "legitimately running"
                               # → suppresses the gate-merge stall (a single 45min review
                               # must NOT fire; the gate's own TIMEOUT handles longer)
# ga-z0xx1: the assumption above ("the gate's own TIMEOUT handles longer") doesn't hold —
# the dispatcher scales that timeout by diff size up to a 50min cap (ga-ltr3c), which is
# ABOVE this fixed 45min constant. REVIEW_SCAN_HORIZON_SEC is how far back we'll trust a
# PHASE_C_INFLIGHT_RE "still in flight" line (below) as evidence for a run near that cap.
# A first version of this fix widened only the outer scan-loop cutoff and left the
# PHASE_C_INFLIGHT_RE branch's own freshness check at a tight POLL_SEC*2 (10min) — which
# made the widening a no-op, since nothing inside the loop actually used the wider bound
# (caught by adversarial review, not by the selftest, before merge). The actual fix is
# that a stale-but-in-horizon line's elapsed is PROJECTED forward by the gap since it was
# logged (see _fresh_review_in_progress) rather than compared raw — so a line up to
# REVIEW_SCAN_HORIZON_SEC old stays USABLE without becoming inaccurate, and this constant
# does real work. The +600s beyond REVIEW_FRESH_SEC is slack for a slow Phase-C sweep
# cadence under Dolt load. Not proof of a specific observed gap in THIS check, but
# quality-gate-dispatcher.sh's own ga-dupnv note documents a real adjacent incident (a
# 12min reviewer-nudge hang that let launchd's ~2min StartInterval overlap fresh sweeps)
# — evidence this pipeline's sweep cadence is not perfectly metronomic, which is the
# scenario this slack is for. Not a second timeout budget in itself.
REVIEW_SCAN_HORIZON_SEC = REVIEW_FRESH_SEC + 600
LOG_FRESH_SEC = 600            # ignore a stage whose log is staler than this — a dead
                               # engine is ENGINE-STALL's job, not throughput's
DURABLE_FAIL_WINDOW_SEC = 1800 # look-back for the durable-landing-FAIL signature
SESSION_ROT_SEC = 7200         # ephemeral worker active+frozen > 2h = rotting
REPAIR_COOLDOWN_SEC = 1200     # per-kind: at most one repair cycle per 20min
GLOBAL_SPAWN_COOLDOWN_SEC = 300  # never spawn two repair agents back-to-back (anti-swarm)
ESCALATE_AFTER = 2             # after N unresolved cycles of a kind, page Athos 🚨
# Anti-flap hysteresis (ga-vym2m / ga-hwhtt). The gate-merge check flapped: it fired
# on a single momentary gap (no `Gate PASSED` in the exact 30min window at the instant
# of the poll) and RECOVERED on the very next tick — proven by every historical spawn in
# the launchd log being immediately followed by `gate-merge recovered — resetting`. The
# gate was draining the whole time (slow under Dolt CPU 247%, ~12min/run), not stalled.
# Require the SAME kind to be detected on CONFIRM_TICKS consecutive ticks before spawning;
# a stall that clears within one poll never spawns a repair dog (AC1).
CONFIRM_TICKS = 2              # consecutive detections required before a repair-spawn
# A heartbeat-spawned repair dog carries this signature in its session title (from the
# `--title-hint "reparo heartbeat: ..."` at spawn). Used as a restart-resilient fallback
# to recognise our own live repair dogs when the in-memory tracked-id set was lost to a
# process restart. Specific enough not to match normal pool dogs ("gastown.dog-N").
REPAIR_DOG_TITLE_RE = re.compile(r"reparo\s+heartbeat", re.I)

# ── log-line patterns (verified against the live dispatchers) ─────────────────
TS_RE = re.compile(r"\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]")
# "=== Pilot sweep complete: dispatched=N (small_slots=X big_slots=Y) ==="
PILOT_COMPLETE_RE = re.compile(
    r"Pilot sweep complete: dispatched=(\d+) \(small_slots=(\d+) big_slots=(\d+)\)")
PILOT_START_RE = re.compile(r"Pilot sweep start")
# "Dispatch tier: <tier> (N candidate(s))" — logged ONLY when backlog>0 (after the
# "No dispatchable candidates ... Exiting" early-return), so it is a clean demand flag.
PILOT_DEMAND_RE = re.compile(r"Dispatch tier: \S+ \((\d+) candidate\(s\)\)")
PILOT_NO_DEMAND = "No dispatchable candidates"
# "Gate PASSED:" and "Gate PASSED (origin=Pilot):" both contain this substring.
GATE_PASS = "Gate PASSED"
GATE_QUEUED_RE = re.compile(r"Found (\d+) queued marker\(s\)")
# ga-ohz0x: VERDICTS_RE ("  Verdicts: G/N received (elapsed: Ys)") used to live here as the
# in-flight-poll signal. Removed — ga-z0xx1 verified against the live dispatcher log (19.8k
# lines, 2026-09-11) that no code path emits that format anymore (confirmed again here: zero
# `echo`/`printf` sites for it anywhere in quality-gate-dispatcher.sh, only a comment
# describing a past incident). The dispatcher's real in-flight-poll line is
# PHASE_C_INFLIGHT_RE below, which is what _fresh_review_in_progress() now relies on alone.
# "Phase C: gate-run <id> (branch=<b>) still in flight (G/N verdicts, ELAPSEDs/TIMEOUTs
# [, anchor=<src>[+Ns]]) — leaving for a future sweep." (quality-gate-dispatcher.sh, gate_run
# "still in flight" log line). TIMEOUT here is the run's OWN already diff-scaled verdict timeout
# in seconds (ga-ltr3c scales it up to a 50min cap by default) — self-contained per-run signal, no
# separate pairing with the "scaled verdict timeout" announcement line needed. ga-z0xx1:
# this is the fix for the fixed-REVIEW_FRESH_SEC-vs-escalated-cap false positive — compare
# a run's elapsed against ITS OWN reported timeout instead of a global 45min constant.
# ga-49l8kr: the pattern ENDS at the word boundary after TIMEOUTs, not at `)` — ga-ufskhy appended
# ", anchor=..." inside the parens and a `s\)` ending went dead on 07/10 16:43 (false "Pipeline
# parado (gate-merge)"). `\b` reads both shapes and does not name the suffix, so the next field
# added to the line cannot break this again; gate-inflight-line-contract.selftest.sh renders the
# producer's real line against this regex.
PHASE_C_INFLIGHT_RE = re.compile(r"still in flight \(\d+/\d+ verdicts, (\d+)s/(\d+)s\b")
GATE_MERGING = "proceeding to merge branch"
# ga-cw4pm headroom decision (gate's own throttle self-assessment, one per sweep):
#   "Headroom DEFER: gate em N runs (...) — dolt-hot; ceiling=0 reviewers, leaving M
#    marker(s) queued (ga-cw4pm)."   ← consciously NOT admitting a review (Dolt protection)
#   "Headroom OK:    gate em N runs (...) — dolt-calm; ceiling=6 reviewers, admitting a new
#    run (ga-cw4pm)."                ← admitting reviews normally
# A fresh DEFER as the latest decision is throttled-not-stalled (ga-r1u20).
HEADROOM_DECISION_RE = re.compile(r"Headroom (OK|DEFER)\b")
# ga-wduv5z: the dispatcher's OTHER deliberate admission pauses. Each logs and exits BEFORE the
# headroom gate, so none of them emits a Headroom line or an in-flight poll — the two things
# gate_merge_stall() looked for — and every one was read as a stall (live 2026-10-05: 483
# 'PAUSING new-run admission' lines, 149 cap-hit lines in the current log).
# Condition-driven — the pause lasts exactly as long as the condition holds:
#   "RAM pressure WARN|EMERGENCY (...) — PAUSING new-run admission this sweep ..."   (ga-jezvn)
#   "GLOBAL variable-session cap hit (9/9: ...) — QUEUED, leaving N marker(s) ..."   (ga-jezvn)
ADMISSION_PAUSE_CONDITION_RE = re.compile(
    r"RAM pressure \w+ .*PAUSING new-run admission|GLOBAL variable-session cap hit")
# Scheduled — bounded by the clock, so a run of them legitimately outlasts any ceiling:
#   "Drain window (...) — PAUSING new-run admission this sweep ..."      (ga-a2v0bz, until the reboot)
#   "Quiet hours (...) — PAUSING new-run admission this sweep (00h-08h ...)"   (ga-dxyvxr)
ADMISSION_PAUSE_SCHEDULED_RE = re.compile(
    r"(?:Drain window|Quiet hours) .*PAUSING new-run admission")
# A condition-driven pause stops suppressing after this long without a merge. RAM in WARN for
# hours is a problem somebody has to look at, and a suppressor with no upper bound would
# silence it forever. Past the ceiling the normal alarm path runs (hysteresis, cooldowns, and
# the 🚨 escalation to Athos after ESCALATE_AFTER unresolved cycles).
ADMISSION_PAUSE_CEILING_SEC = 7200
# Dispatcher-log lines gate_merge_stall() reads (it used to be a bare 800). The ceiling is only
# enforceable if the tail reaches back past it: a paused sweep logs ~3.8 lines/min (measured
# 2026-10-05 16:08-16:34, RAM pause), so 800 lines ≈ 3.5h — but a pause with several live
# reviewers logs far more per sweep, and a tail shorter than the ceiling would under-measure the
# pause and suppress past it. 3000 keeps ≥2h of headroom down to ~25 lines/min. Costs nothing:
# tail_lines() already parses the whole file and slices; every other scan in
# gate_merge_stall() stops at a timestamp horizon, not at a line count.
GATE_TAIL_LINES = 3000
# ga-7wcq1l: a run still being ASSEMBLED is not a stall either. Once a pause ends the first run
# logs `Headroom OK` -> `Marker <id> claimed for dispatching.` -> `Spawning N independent reviewer
# session(s)` -> `Reviewer session N spawned` -> `Verdicts requested` -> `Run <id> admitted: ...`,
# and only the NEXT sweep's Phase C writes the first `still in flight` line — the one in-flight
# signal _fresh_review_in_progress() reads. Measured over the whole dispatcher log (2026-09-09..
# 10-05, 2546 claim -> admitted pairs): p50 141s, p99 438s, max 814s — often longer than a 5-min
# tick, so CONFIRM_TICKS=2 spawned a repair dog on two healthy runs (10-04 23:55 and 10-05 15:35,
# both right after a pause ended).
#
# The evidence is the `Spawning` line, NOT the bare claim. Of 3137 claims, 508 are handed straight
# back (`=== Dispatcher sweep complete: ... verdict=QUEUED|NEEDS_REBASE|YIELDED|...`) and not one
# of them reaches `Spawning`; every claim that really assembles does (claim -> Spawning p50 11s,
# p99 62s, max 190s). A bare claim is assembly evidence only in the ~20s before the sweep hands it
# back, but a retry loop is claim -> QUEUED every ~2.3min (2026-09-25 03:41-04:05, ga-r6bore), so
# that window alone suppressed ~1 tick in 5 of a real 2-hour stall.
#   "Spawning 1 independent reviewer session(s) ..."
#   "Run ga-aglpqb admitted: 0/2 verdict(s) in so far — reviewers keep working independently ..."
ASSEMBLY_SPAWNING_RE = re.compile(r"Spawning \d+ independent reviewer session")
ASSEMBLY_ADMITTED_RE = re.compile(r"Run \S+ admitted: ")
# What CLOSES the newest attempt without admitting it (so nothing is assembling any more): the gate
# aborts (reviewer spawn / verdict-bead failure — 38 of 3137 claims) or a later sweep completes with
# a verdict (a handed-back claim, which never reaches `Spawning` itself).
#   "=== Dispatcher sweep complete: branch=B verdict=QUEUED (retry 1/3, ...) ==="
#   "ERROR: Failed to spawn reviewer session 1 (ga-mzc3h). Aborting gate. spawn_err=..."
ASSEMBLY_SWEEP_DONE_RE = re.compile(r"=== Dispatcher sweep complete: .*verdict=")
ASSEMBLY_ABORT_RE = re.compile(r"Aborting gate")
# How long a chain of spawn attempts may suppress. 900s clears the measured max (814s) and stays
# inside the bead's 10-15min bound. It is the whole point of the guard that it has a bound: an
# attempt that dies mid-way (reviewers spawned, then the sweep is killed or Dolt times out) IS the
# stall the repair dog exists for. That is common, not hypothetical — 36 spawned claims never reach
# 'admitted' and get re-claimed (one dead chain: 64 claims over 156min, 2026-09-25 01:45).
ASSEMBLY_CEILING_SEC = 900
# Durable-landing FAIL signatures (quality-gate-dispatcher.sh ~lines 1840/1846/1857/1863):
#   "Durable-landing AUDIT FAILED: merge <sha> not in rig-canonical main ..."
#   "Durable-landing AUDIT FAILED: merge <sha> not in origin/main ... shared-remote clobber"
#   "Durable-landing: update-ref of bare main -> <sha> FAILED"
#   "Durable-landing: bare main (<sha>) not ancestor of merge (<sha>) — refusing non-FF ref move"
DURABLE_FAIL_RE = re.compile(r"Durable-landing.*(FAILED|not ancestor)")
# Ephemeral worker templates that should finish in minutes — an active one frozen for
# hours is genuinely rotting. Persistent coordinators (mayor/deacon/witness) and crew
# (handled by crew-hang-detector) are deliberately excluded to avoid false positives.
EPHEMERAL_WORKER_TEMPLATES = ("gate-reviewer", "gastown.dog")


def sh(args, timeout=20, stdin=None):
    try:
        # ga-30xi3: errors="replace" — a session title truncated mid multi-byte
        # UTF-8 char makes `gc session list`'s table output invalid UTF-8; a
        # strict (default) decode raises UnicodeDecodeError here, which
        # snapshot() renders as the same "(failed)" a genuinely dead command
        # produces — exactly backwards for a diagnostic read after an alert.
        return subprocess.run(args, capture_output=True, text=True, errors="replace",
                              timeout=timeout, input=stdin)
    except Exception:
        return None


def log_ts_epoch(line):
    """Epoch of a dispatcher log line's [YYYY-MM-DD HH:MM:SS] prefix (local time)."""
    m = TS_RE.search(line)
    if not m:
        return None
    try:
        return time.mktime(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S"))
    except Exception:
        return None


def parse_iso_epoch(s):
    """Epoch of an ISO-8601 timestamp, tolerant of 'Z' and '+/-HH:MM' offsets and a
    bare (naive, local) timestamp. Returns None on anything unparseable."""
    if not s:
        return None
    s = s.strip()
    try:
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        dt = __import__("datetime").datetime.fromisoformat(s)
        if dt.tzinfo is None:
            return time.mktime(dt.timetuple())
        return dt.timestamp()
    except Exception:
        return None


def tail_lines(path, n):
    try:
        # ga-b1iulk: errors="replace" — the dispatcher log holds lines cut mid-multibyte-character
        # (11 since 2026-09-15); a strict read raised UnicodeDecodeError, and the [] below made
        # gate_merge_stall() and durable_landing_fail() answer None = "all fine" for every poll.
        with open(path, errors="replace") as f:
            return f.readlines()[-n:]
    except Exception:
        return []


def file_fresh(path, max_age=LOG_FRESH_SEC, now=None):
    """True if the file was written within max_age seconds (engine actively logging)."""
    now = now if now is not None else time.time()
    try:
        return (now - os.path.getmtime(path)) <= max_age
    except Exception:
        return False


# ── CHECK A: Pilot dispatching-zero under demand (blind spot a) ───────────────
def pilot_dispatch_stall(now=None):
    """Returns a reason string when the Pilot is running but dispatching nothing while
    work is ready and lane slots are free; else None.

    Signature: within FLOW_WINDOW, every completed sweep dispatched 0 (>=MIN_PILOT_SWEEPS
    of them, to clear a one-off lane race), the most recent sweep HAD candidates
    (a `Dispatch tier: X (N>=1 candidate(s))` line, not `No dispatchable candidates`),
    and that sweep's lane slots were free. Requires a fresh log (a dead Pilot is the
    watchdog's PILOT_STALL job, not ours)."""
    now = now if now is not None else time.time()
    if not file_fresh(PILOT_LOG, now=now):
        return None
    lines = tail_lines(PILOT_LOG, 600)
    if not lines:
        return None

    completes = []  # (epoch, dispatched, small_slots, big_slots, line_index)
    for i, l in enumerate(lines):
        m = PILOT_COMPLETE_RE.search(l)
        if not m:
            continue
        e = log_ts_epoch(l)
        if e is None or now - e > FLOW_WINDOW_SEC:
            continue
        completes.append((e, int(m.group(1)), int(m.group(2)), int(m.group(3)), i))
    if len(completes) < MIN_PILOT_SWEEPS:
        return None
    if any(c[1] > 0 for c in completes):
        return None  # at least one sweep dispatched real work → flow exists

    # All completed sweeps in the window dispatched 0. Inspect the most recent sweep
    # for demand + free slots.
    _, _, s_slots, b_slots, last_idx = completes[-1]
    free_slots = (s_slots > 0) or (b_slots > 0)
    if not free_slots:
        return None  # zero dispatch is CORRECT when the pool is saturated

    # Walk back from the last complete line to its matching sweep start.
    start_idx = 0
    for j in range(last_idx, -1, -1):
        if PILOT_START_RE.search(lines[j]):
            start_idx = j
            break
    sweep = lines[start_idx:last_idx + 1]
    if any(PILOT_NO_DEMAND in l for l in sweep):
        return None  # backlog genuinely empty → not a stall
    demand = 0
    for l in sweep:
        dm = PILOT_DEMAND_RE.search(l)
        if dm:
            demand = max(demand, int(dm.group(1)))
    if demand <= 0:
        return None

    return ("Pilot despachou 0 em %d sweeps consecutivos (%dmin) com %d candidato(s) "
            "prontos e slots livres (small=%d big=%d) — pipeline parado sob demanda"
            % (len(completes), FLOW_WINDOW_SEC // 60, demand, s_slots, b_slots))


# ── CHECK B: Gate not merging under demand (with live-review guard) ───────────
def _fresh_review_in_progress(lines, now):
    """True if the gate is legitimately mid-flight: a Phase-C "still in flight" poll whose
    own elapsed is under ITS OWN reported timeout, or a 'proceeding to merge' line, appears
    recently. This is the guard that keeps a single honest long review — or a slow run
    that is still making progress under Dolt load — from tripping the alarm.

    ga-z0xx1: PHASE_C_INFLIGHT_RE is checked against the run's OWN self-reported timeout
    (already diff-scaled, up to the dispatcher's 50min cap — ga-ltr3c) instead of the fixed
    REVIEW_FRESH_SEC constant, which under-covers a large diff scaled past 45min. This is
    today's ONLY in-flight signal — ga-ohz0x removed the old VERDICTS_RE fallback as dead
    code: it matched a "Verdicts: G/N received (elapsed: Ys)" log line no live dispatcher
    code path emits anymore, and nothing in this function depended on it ever firing.

    ga-z0xx1 (adversarial-review correction): a PHASE_C_INFLIGHT_RE line's own `elapsed`
    field is only accurate as of when it was LOGGED, not as of `now` — a first version of
    this fix compared it raw and gated on a tight POLL_SEC*2 recency window, which made the
    wider REVIEW_SCAN_HORIZON_SEC scan bound a no-op (nothing inside the loop actually used
    it). Fixed by PROJECTING elapsed forward by the gap since the line was logged
    (`pc_elapsed + (now - e)`) before comparing to that run's own timeout — accurate
    regardless of how stale the line is within the scan horizon, and it naturally stops
    suppressing once enough real time has passed that the run's own budget would be spent
    even if it hasn't logged again since.

    ga-vym2m: scan by TIMESTAMP, not a fixed 40-line tail. Under Dolt CPU saturation the
    dispatcher logs many headroom-defer / retry lines per sweep, so the in-flight review's
    last Phase-C poll routinely scrolls past a short fixed-line window — which made the
    guard miss a live review and the check false-fire. Walk the recent tail and consider
    every line whose own timestamp is within the freshness horizon."""
    for l in reversed(lines):
        e = log_ts_epoch(l)
        # Stop once we walk past the scan horizon — lines are chronological, so anything
        # older cannot make the review "fresh" and bounds the scan. Widened past the base
        # REVIEW_FRESH_SEC (ga-z0xx1) so a run legitimately scaled near the dispatcher's cap
        # isn't cut off before its own PHASE_C_INFLIGHT_RE evidence is reached.
        if e is not None and now - e > REVIEW_SCAN_HORIZON_SEC:
            break
        pc = PHASE_C_INFLIGHT_RE.search(l)
        if pc is not None and e is not None:
            pc_elapsed, pc_timeout = int(pc.group(1)), int(pc.group(2))
            # ga-z0xx1: project elapsed forward to `now` — this line's own elapsed is only
            # accurate as of `e`. A fresh line (e near now) behaves as a near-direct
            # comparison; a stale-but-in-horizon line is corrected for the gap instead of
            # trusted raw or discarded outright. Compares against THIS run's own scaled
            # timeout (already in the line), not the fixed REVIEW_FRESH_SEC — fixes the
            # false-positive class where a diff-scaled run legitimately runs past 45min but
            # under its own <=50min cap.
            projected_elapsed = pc_elapsed + (now - e)
            if projected_elapsed < pc_timeout:
                return True
        if GATE_MERGING in l:
            if e and now - e < REVIEW_FRESH_SEC:
                return True
    return False


def _headroom_deferring(lines, now):
    """True if the gate's MOST RECENT headroom decision within FLOW_WINDOW is a DEFER — i.e.
    it is DELIBERATELY throttling reviews to protect Dolt (ga-cw4pm), not stalled (ga-r1u20).

    When Dolt is hot the dispatcher defers every review (ceiling=0 / cap-reached), so it
    emits no in-flight-review polls and _fresh_review_in_progress() sees nothing in flight —
    which made gate_merge_stall() mistake a healthy intentional throttle for a stall and
    spawn repair dogs (observed live 2026-06-12 17:00-17:09 under Dolt CPU 102-297%).

    The latest OK/DEFER line is the gate's current self-assessment: a fresh DEFER means 'I
    chose not to admit a run'. A subsequent OK (gate resumed admitting) does NOT suppress —
    if it admitted and STILL isn't merging, that is a genuine stall worth surfacing. A
    decision older than the window is ignored (don't suppress on a stale throttle)."""
    for l in reversed(lines):
        m = HEADROOM_DECISION_RE.search(l)
        if not m:
            continue
        e = log_ts_epoch(l)
        if e is None or now - e > FLOW_WINDOW_SEC:
            return False  # most recent decision is stale/undated → don't suppress on it
        return m.group(1) == "DEFER"
    return False


def _admission_resumed(line):
    """True for a line that proves the sweep got PAST the dispatcher's pause gates (or merged):
    a headroom decision, a merge, or the session-list probe failing closed. That last one is a
    blind spot, not a throttle — it ends a pause run instead of extending it (error ≠ paused)."""
    return bool(HEADROOM_DECISION_RE.search(line) or "fail CLOSED" in line
                or GATE_PASS in line or GATE_MERGING in line)


def _admission_pause_state(lines, now):
    """('condition'|'scheduled', seconds_the_run_has_lasted) when the MOST RECENT admission
    decision in the window is a deliberate pause, else None.

    Mirrors _headroom_deferring: the latest decision is the gate's current self-assessment, so
    a pause followed by anything that got past the pause gates (_admission_resumed) is over —
    'admitting and STILL not merging' stays an alarm — and a decision older than
    FLOW_WINDOW_SEC, or one with no timestamp, never suppresses. The run length is how far back
    the same kind of pause continues unbroken — no resumed line, and no hole wider than
    FLOW_WINDOW_SEC between pause lines; if `lines` ends first it is a lower bound."""
    kind = run_start = None
    for l in reversed(lines):
        if ADMISSION_PAUSE_CONDITION_RE.search(l):
            this = "condition"
        elif ADMISSION_PAUSE_SCHEDULED_RE.search(l):
            this = "scheduled"
        elif _admission_resumed(l):
            this = "resumed"
        else:
            continue  # sweep noise (Phase C polls, 'Found N queued', ...) is not a decision
        e = log_ts_epoch(l)
        if kind is None:
            if this == "resumed" or e is None or now - e > FLOW_WINDOW_SEC:
                return None
            kind, run_start = this, e
        elif this != kind:
            break  # the run ended here (admission resumed, or a different pause took over)
        elif e is not None:
            if run_start - e > FLOW_WINDOW_SEC:
                break  # a hole in the log, not pause time: nothing says what happened in it
            run_start = e
    return (kind, now - run_start) if kind else None


def _admission_pause_deferring(lines, now):
    """(deferring, paused_sec). deferring=True: the gate is throttled on purpose (ga-wduv5z) —
    RAM-pressure pause or global session cap (ga-jezvn), drain window (ga-a2v0bz), quiet hours
    (ga-dxyvxr) — and no merges is EXPECTED, not a stall. A repair dog is the worst answer to
    the RAM case: it spawns another session on a machine the pause is trying to relieve.

    deferring=False with paused_sec>0: a CONDITION-driven pause has outlasted
    ADMISSION_PAUSE_CEILING_SEC with no merge — stop suppressing (the caller says so in its
    reason). Scheduled pauses are exempt from the ceiling: a 00h-08h pause is 8h by design."""
    state = _admission_pause_state(lines, now)
    if state is None:
        return (False, 0)
    kind, paused = state
    if kind == "condition" and paused > ADMISSION_PAUSE_CEILING_SEC:
        return (False, paused)
    return (True, paused)


def _assembly_chain_ended(line):
    """True for a line after which earlier spawn attempts no longer count as one 'assembling'
    chain (ga-7wcq1l): a run was ADMITTED (Phase C polls take over from there) or merged, or the
    dispatcher DECLINED to admit (headroom DEFER, or one of the deliberate pauses that
    _admission_pause_state() knows) — so an attempt logged after it is a fresh one and does not
    inherit the minutes the gate spent throttled. 'Headroom OK', an aborted attempt and a
    handed-back claim deliberately do NOT end a chain: none of them is progress, and a retry loop
    must not hand out a fresh grace period per retry (error ≠ declined, same rule as
    _admission_resumed)."""
    if (ASSEMBLY_ADMITTED_RE.search(line) or GATE_MERGING in line or GATE_PASS in line
            or ADMISSION_PAUSE_CONDITION_RE.search(line)
            or ADMISSION_PAUSE_SCHEDULED_RE.search(line)):
        return True
    m = HEADROOM_DECISION_RE.search(line)
    return bool(m and m.group(1) == "DEFER")


def _run_assembling(lines, now):
    """True if the gate is mid-ASSEMBLY of a run (ga-7wcq1l): the newest `Spawning N independent
    reviewer session(s)` line is still OPEN (nothing after it admitted, completed or aborted it)
    AND the chain of spawn attempts it belongs to started no more than ASSEMBLY_CEILING_SEC ago.

    The chain, not just the newest attempt, is what gets bounded. An attempt that dies silently is
    re-claimed on a later sweep, and a ceiling measured from the NEWEST attempt would restart on
    every retry — one measured stall re-claimed 64 times over 156min — hiding exactly the stall
    this check exists to catch. So walk back through the attempts until something ends the chain
    (_assembly_chain_ended), the log goes quiet for longer than FLOW_WINDOW_SEC (a hole is not
    assembly time — same rule as _admission_pause_state), or the chain outlasts the ceiling.
    Aborted attempts and handed-back claims in between are skipped, not chain ends.

    Mirrors _headroom_deferring: the latest decision is the gate's current self-assessment, so
    when the newest relevant line is an admission, an abort or a verdict, nothing is being
    assembled."""
    start = None
    for l in reversed(lines):
        if ASSEMBLY_SPAWNING_RE.search(l):
            e = log_ts_epoch(l)
            if e is None:
                continue  # an undated line cannot be aged, so it is no evidence
            if start is not None and start - e > FLOW_WINDOW_SEC:
                break  # a hole in the log, not assembly time: nothing says what happened in it
            start = e
            if now - start > ASSEMBLY_CEILING_SEC:
                return False  # newest attempt already stale, or the chain outlasted the ceiling
        elif _assembly_chain_ended(l):
            break
        elif start is None and (ASSEMBLY_SWEEP_DONE_RE.search(l) or ASSEMBLY_ABORT_RE.search(l)):
            return False  # the newest attempt was already aborted / handed back: it is closed
    return start is not None


def gate_merge_stall(now=None):
    """Returns a reason string when the gate has queued work but produced no merge in
    the window and no review is legitimately running; else None. Independent of the
    Pilot check (a gate that stops merging while the Pilot still dispatches is its own
    failure). Conservative by design — overlaps existing GATE-NOMERGE but the per-kind
    cooldown keeps it from double-spawning."""
    now = now if now is not None else time.time()
    if not file_fresh(DISPATCH_LOG, now=now):
        return None  # dead engine = ENGINE-STALL's job
    lines = tail_lines(DISPATCH_LOG, GATE_TAIL_LINES)
    if not lines:
        return None

    # any merge in the window? → flow.
    for l in lines:
        if GATE_PASS in l:
            e = log_ts_epoch(l)
            if e and now - e <= FLOW_WINDOW_SEC:
                return None

    # backlog: latest "Found N queued marker(s)".
    backlog = 0
    for l in reversed(lines):
        qm = GATE_QUEUED_RE.search(l)
        if qm:
            backlog = int(qm.group(1))
            break
    if backlog <= 0:
        return None  # empty queue → no demand

    if _fresh_review_in_progress(lines, now):
        return None  # a real review is in flight (incl. a legit long one) → not a stall

    if _headroom_deferring(lines, now):
        return None  # ga-r1u20: gate is deliberately deferring reviews to protect Dolt
                     # (ga-cw4pm headroom throttle) → no Verdicts polls is EXPECTED, not a
                     # stall. Suppress the false-positive at the source.

    deferring, paused = _admission_pause_deferring(lines, now)
    if deferring:
        return None  # ga-wduv5z: admission paused on purpose (RAM pressure / session cap /
                     # drain window / quiet hours) → zero merges is EXPECTED, not a stall.
    if paused:
        return ("Gate com %d marker(s) na fila e ZERO merges: admissão em pausa deliberada "
                "(RAM/teto de sessões) há %dmin — passou do teto de %dmin de supressão; uma "
                "pausa que dura tanto precisa de olho humano" %
                (backlog, paused // 60, ADMISSION_PAUSE_CEILING_SEC // 60))

    if _run_assembling(lines, now):
        return None  # ga-7wcq1l: reviewers were being spawned for a run within ASSEMBLY_CEILING_SEC
                     # and it is neither admitted nor aborted yet → the first 'still in flight'
                     # poll just has not been written. Bounded: a chain of spawn attempts that
                     # outlasts the ceiling falls through to the alarm below.

    return ("Gate com %d marker(s) na fila e ZERO merges em %dmin, sem revisão ativa "
            "em andamento — fila não drena sob demanda" % (backlog, FLOW_WINDOW_SEC // 60))


# ── CHECK C: durable-landing FAIL (the bare-main storm, blind spot b) ─────────
def durable_landing_fail(now=None):
    """Returns a reason string when a run FF-merged to GitHub but FAILED the
    durable-landing audit (merge SHA not an ancestor of rig-canonical/origin main) in
    the window; else None. Pure outcome-counting cannot see this — the run 'completes',
    so it must be matched by its own log signature."""
    now = now if now is not None else time.time()
    lines = tail_lines(DISPATCH_LOG, 800)
    hits = 0
    last = None
    for l in lines:
        if DURABLE_FAIL_RE.search(l):
            e = log_ts_epoch(l)
            if e and now - e <= DURABLE_FAIL_WINDOW_SEC:
                hits += 1
                last = l.strip()
    if hits <= 0:
        return None
    return ("durable-landing FAILOU %dx em %dmin (FF-merge pro GitHub OK mas merge não "
            "atercou em rig-canonical/origin main — possível clobber de remote "
            "compartilhado). Última: %s" % (hits, DURABLE_FAIL_WINDOW_SEC // 60,
                                            (last or "")[:200]))


# ── CHECK D: per-session rot (blind spot c) ───────────────────────────────────
# ga-7vhjr3m: `gc session list --json` is 45-79 s on the mini today; read it through the shared single-flight cache, not directly (one of 5+ watchers
# that asked it in parallel: Dolt "connection went away" ~1600/h). Fresh ≤ 60 s is served as is; up to 180 s old (a 60 s window plus the worst 79 s
# refresh, with margin) is served while ONE detached refresh runs; older / never published = UNKNOWN (rc≠0, no stdout).
SESSION_LIST_SHIM = os.path.join(CITY, "scripts", "gc-session-list-cached.sh")
SESSION_LIST_ARGV = ["env", "GC_SESSION_CACHE_TTL=60", "GC_SESSION_CACHE_MAX_AGE=180", "bash", SESSION_LIST_SHIM]


def session_list():
    """Runtime session list (NOT Dolt), through the cache. Tolerates both the bare-array and {sessions:[]}
    JSON shapes. Three answers: a non-empty list (who is up), [] (the list was read and nobody is up) and
    None (UNKNOWN: the cache has nothing within its age ceiling, gc failed, or the body is not a session list).
    None is never [] — run_tick reads "nobody is up" as "no repair dog alive, nothing rotting"."""
    # vazio (rc 0 but no stdout) → None; falhou/ilegível (rc≠0, incl. the cache's "unknown"; or not JSON; or no sessions list) → None
    r = sh(SESSION_LIST_ARGV)
    if not r or r.returncode != 0 or not (r.stdout or "").strip():
        return None
    try:
        data = json.loads(r.stdout)
    except Exception:
        return None
    if isinstance(data, dict):
        v = data.get("sessions")
        return v if isinstance(v, list) else None
    return data if isinstance(data, list) else None


def live_repair_dogs(sessions, tracked_ids):
    """Identifiers of heartbeat-spawned repair dogs that are still ALIVE (ga-vym2m).

    A repair dog is "ours and live" when it is a non-closed gastown.dog session that
    either (a) was spawned by us this process lifetime — its id/session_name is in the
    in-memory tracked_ids set, or (b) carries the `reparo heartbeat` title signature (the
    restart-resilient fallback for when tracked_ids was lost to a process restart).

    This is the durable break in the feedback loop: time-based cooldowns alone cannot stop
    a SECOND repair dog from being spawned while the FIRST is still booting/working — and
    under the very Dolt saturation that triggers the false alarm, `gc prime` boots slowly,
    so a 20min cooldown routinely expires before the prior dog finishes. Spawning while a
    sibling is live is exactly the load-amplifying loop ga-hwhtt describes. Reads the
    runtime session list (NOT Dolt), so it stays safe when the data plane is sick."""
    out = []
    for s in sessions or []:
        if s.get("closed"):
            continue
        if s.get("template") != DOG_TEMPLATE:
            continue
        if s.get("state") in ("closed", "exited", "dead", "stopped"):
            continue
        ident = s.get("id") or s.get("session_name") or s.get("name") or ""
        name = s.get("session_name") or s.get("name") or ""
        title = s.get("title") or ""
        is_tracked = bool(tracked_ids) and (
            ident in tracked_ids or name in tracked_ids
            or s.get("id") in tracked_ids or s.get("name") in tracked_ids)
        is_signature = bool(REPAIR_DOG_TITLE_RE.search(title))
        if is_tracked or is_signature:
            if ident:
                out.append(ident)
    return out


def rotting_sessions(now=None, self_name=None, sessions=None):
    """List of (agent, age_sec) for ephemeral worker sessions that are active but frozen
    (last_active older than SESSION_ROT_SEC). Excludes attached/closed sessions, this
    process's own session, and non-ephemeral templates (crew is the crew-hang-detector's
    job; coordinators idle legitimately)."""
    now = now if now is not None else time.time()
    self_name = self_name or os.environ.get("GC_SESSION_NAME") or os.environ.get("GC_ALIAS")
    out = []
    sessions = sessions if sessions is not None else session_list()
    if sessions is None:
        return []   # unknown list → nothing is judged frozen this tick (not "everything is fine": run_tick says so in its log)
    for s in sessions:
        if s.get("closed") or s.get("attached"):
            continue
        if s.get("template") not in EPHEMERAL_WORKER_TEMPLATES:
            continue
        if s.get("state") != "active":
            continue
        name = s.get("session_name") or s.get("name") or s.get("id") or ""
        if self_name and name in (self_name, s.get("alias"), s.get("name")):
            continue
        if name == os.environ.get("GC_SESSION_NAME") or name == os.environ.get("GC_ALIAS"):
            continue
        e = parse_iso_epoch(s.get("last_active"))
        if e is None:
            continue
        age = now - e
        if age > SESSION_ROT_SEC:
            label = s.get("alias") or s.get("name") or name
            out.append((label, name, int(age)))
    return out


# ── repair-agent handoff (ga-afytf mechanism), rate-limited ───────────────────
# ga-4s4t6: this text becomes the repair bead's DESCRIPTION (via
# build_repair_payload → `gc sling --stdin`). It must never contain a literal
# 🚨 — the Pilot's compliance-marker-text-pattern veto (pilot-dispatcher.sh,
# _TEXT_VETO_PATTERNS) matches that exact glyph in title+description and
# excludes the bead from dispatch entirely, so the autonomous repair this
# mechanism exists for would never run. The `notify` CLI call an executing
# repair dog actually makes is free to use the emoji (see notify() below and
# the 🚨-paging call in run_tick) — only the TEMPLATE TEXT that becomes bead
# content is constrained.
REPAIR_HEADER = (
    "Você é um agente de REPARO autônomo despachado pelo pipeline-throughput-heartbeat. "
    "Rode o runbook abaixo SOZINHO (colete diag, conserte, verifique). Só acione o humano "
    "(notify -p 5) se NÃO conseguir resolver. Quando terminar, feche seu bead e saia.\n\n")


def repair_runbook(kind, reason):
    if kind == "pilot":
        body = (
            "PROBLEMA: o Pilot está VARRENDO mas despachando ZERO com backlog pronto e "
            "slots livres (blind spot que escapou de todos os monitores em 2026-06-11).\n"
            "Motivo: %s\n\n"
            "CONSERTO:\n"
            "1. tail -40 .gc/logs/pilot-dispatcher.log — confirme 'dispatched=0' repetido "
            "com 'Dispatch tier: X (N candidate(s))' N>=1 e slots livres.\n"
            "2. Causa comum: o `gc sling` rejeita o bead-alvo (título com acento/travessão "
            "→ 'Incorrect string value \\xC3') e a varredura aborta antes de despachar — "
            "de-acentue o título do candidato (bd update <id> --title '...').\n"
            "3. Ou o reconciler/Dolt está lento: gc dolt status; se wedged, gc dolt restart.\n"
            "4. Force uma varredura: launchctl kickstart gui/$(id -u)/com.gascity.pilot ; "
            "confirme 'dispatched=N' N>0 na próxima.\n" % reason)
    elif kind == "gate-merge":
        body = (
            "PROBLEMA: o gate tem markers na fila mas ZERO merges, sem revisão ativa — a "
            "fila não drena sob demanda.\n"
            "Motivo: %s\n\n"
            "CONSERTO:\n"
            "1. tail -40 .gc/logs/quality-gate-dispatcher.log — veja se o dispatcher re-pega "
            "o MESMO branch (head-of-line) ou se revisores nascem e morrem (spawn-fail).\n"
            "2. Head-of-line: re-anchor OU supersede o marker do branch stale na cabeça da "
            "fila (memória [[gate-rebase-error-stale-branch]]).\n"
            "3. Spawn-fail: gc dolt status; kickstart supervisor + quality-gate-dispatcher; "
            "confirme revisores 'active' e vereditos subindo.\n" % reason)
    elif kind == "durable":
        body = (
            "PROBLEMA: runs FF-mergeram pro GitHub mas FALHARAM a auditoria de durable-landing "
            "(merge SHA não é ancestral de rig-canonical/origin main) — bare-main false-fail.\n"
            "Motivo: %s\n\n"
            "CONSERTO:\n"
            "1. grep 'Durable-landing' .gc/logs/quality-gate-dispatcher.log | tail -20.\n"
            "2. Verifique divergência rig-canonical vs origin main (clobber de remote "
            "compartilhado — memória [[town-gastown-shared-remote]]); re-sincronize a main "
            "bare/origin e re-gate o branch afetado.\n"
            "3. Confirme um merge que aterre durável (audit ancestral em AMBOS).\n" % reason)
    elif kind == "session-rot":
        body = (
            "PROBLEMA: sessão(ões) de worker efêmero (gate-reviewer/dog) ATIVA mas congelada "
            ">2h sem transições — segura o slot e trava o pipeline.\n"
            "Motivo: %s\n\n"
            "CONSERTO:\n"
            "1. gc session peek <id> --lines 60 — confirme que está parada (sem output novo).\n"
            "2. Rode o shutdown-dance (3 nudges com timeout) — se não responder, "
            "gc session kill <id> pra liberar o slot; o controller recicla.\n"
            "3. Confirme que o slot voltou e o trabalho foi re-despachado.\n" % reason)
    else:
        body = "Motivo: %s\n" % reason
    return body


def _parse_spawned_id(r):
    """Best-effort extraction of the new session id/name from `gc session new --json`
    output, tolerant of several envelope shapes. Returns a string id or None — the live
    sibling guard's primary signal is this id, so a parse miss degrades gracefully to the
    title-signature fallback rather than breaking suppression."""
    if r is None or r.returncode != 0 or not (r.stdout or "").strip():
        return None
    try:
        data = json.loads(r.stdout)
    except Exception:
        return None
    if isinstance(data, dict):
        node = data.get("session") if isinstance(data.get("session"), dict) else data
        for k in ("id", "session_name", "name", "session_id"):
            v = node.get(k)
            if isinstance(v, str) and v:
                return v
    return None


def build_repair_payload(kind, reason, diag_path):
    """Pure render of the repair bead's title+body — no subprocess calls. This is the
    EXACT text spawn_repair_agent hands to `gc sling --stdin` (title = first line,
    REPAIR_HEADER + runbook + diag path = the rest). Split out so a selftest can render
    it and check it against the Pilot's own text-veto patterns without touching gc/bd
    (ga-4s4t6)."""
    title = "🔧 REPARO AUTÔNOMO heartbeat (%s): %s" % (kind, reason[:80])
    payload = (title + "\n\n" + REPAIR_HEADER + repair_runbook(kind, reason)
               + "\nDiagnóstico salvo em: %s\n" % diag_path)
    return title, payload


def spawn_repair_agent(kind, reason, diag_path):
    """PRIMARY recovery (ga-afytf mechanism): route the runbook to the gastown.dog pool
    AND spawn a dog directly so recovery doesn't depend on the demand reconciler the
    stall may have wedged.

    Returns the spawned dog's session id/name (str) on success so the caller can track it
    as a live sibling (ga-vym2m), the literal string "routed" if the bead routed but the
    spawned id could not be parsed (still a success — the title signature will catch the
    dog), or None if routing itself failed."""
    title, payload = build_repair_payload(kind, reason, diag_path)
    r = sh(["gc", "sling", DOG_TEMPLATE, "--stdin", "--json"], stdin=payload, timeout=45)
    routed = r is not None and r.returncode == 0
    if not routed:
        return None
    nr = sh(["gc", "session", "new", DOG_TEMPLATE, "--no-attach", "--json",
             "--title-hint", "reparo heartbeat: " + reason[:50]], timeout=45)
    return _parse_spawned_id(nr) or "routed"


def snapshot(kind, reason):
    """Diagnostics bundle — logs + session list only (NO Dolt query, to stay independent
    of the data-plane stalls this monitor polices)."""
    ts = time.strftime("%Y%m%d-%H%M%S")
    path = "/tmp/heartbeat-diag-%s-%s.txt" % (kind, ts)
    try:
        with open(path, "w") as f:
            f.write("PIPELINE THROUGHPUT HEARTBEAT DIAG %s\nkind: %s\nreason: %s\n\n"
                    % (ts, kind, reason))
            for title, pth in [("pilot-dispatcher.log tail", PILOT_LOG),
                               ("quality-gate-dispatcher.log tail", DISPATCH_LOG)]:
                f.write("== %s ==\n%s\n\n" % (title, "".join(tail_lines(pth, 30))))
            r = sh(["gc", "session", "list"], timeout=15)
            f.write("== sessions ==\n%s\n" % (r.stdout if r else "(failed)"))
    except Exception:
        pass
    return path


def notify(msg, prio):
    sh([NOTIFY, "-t", "Pipeline heartbeat", "-p", str(prio), msg], timeout=10)


def new_state():
    """Fresh per-kind recovery state: last spawn epoch, unresolved-cycle counter, and the
    consecutive-detection counter (`pending`) that drives the anti-flap hysteresis."""
    return {k: {"last_spawn": 0.0, "cycles": 0, "pending": 0}
            for k in ("pilot", "gate-merge", "durable", "session-rot")}


def detect(now, sessions=None):
    """Run all four checks; return a list of (kind, reason) findings. Pure detection —
    no side effects — so it is straightforward to unit-test. `sessions` is the already
    fetched runtime session list (passed in so the per-tick fetch is shared with the
    live-sibling guard); None means fetch on demand."""
    findings = []
    r = pilot_dispatch_stall(now)
    if r:
        findings.append(("pilot", r))
    r = gate_merge_stall(now)
    if r:
        findings.append(("gate-merge", r))
    r = durable_landing_fail(now)
    if r:
        findings.append(("durable", r))
    rot = rotting_sessions(now, sessions=sessions)
    if rot:
        reason = "; ".join("%s congelada há %dmin" % (lbl, age // 60)
                           for lbl, _name, age in rot)
        findings.append(("session-rot", reason))
    return findings


def run_tick(now, state, last_global_spawn, tracked=None):
    """One evaluation cycle: detect, reset recovered kinds, and fire repair-spawns gated by
    anti-flap hysteresis (ga-vym2m), a live-sibling guard, and the per-kind/global
    cooldowns. Returns the updated last_global_spawn epoch. `tracked` is a mutable set of
    live repair-dog ids carried across ticks by the caller (pruned + extended here). All
    spawn/notify/snapshot/session_list go through module functions so a test can
    monkeypatch them."""
    if tracked is None:
        tracked = set()
    sessions = session_list()
    # ga-7vhjr3m: sessions is None = the list is UNKNOWN this tick (not "nobody is up"). Then: no session-rot verdict, the tracked repair dogs are
    # kept as they are (not pruned to zero), and NO repair dog is spawned — "at most 1 alive" cannot be confirmed without the list.
    sessions_known = sessions is not None
    findings = detect(now, sessions if sessions_known else [])
    fired = {k for k, _ in findings}
    if not sessions_known:
        print("[heartbeat] session list unknown this tick (cache stale/unreadable) — no session-rot verdict, no repair-dog spawn", flush=True)

    # Prune the tracked set to repair dogs still alive, and learn the full live set
    # (tracked ids + title-signature, restart-resilient). One live sibling suppresses ALL
    # new spawns this tick — the hard guarantee of "at most 1 recovery-dog alive" (AC2)
    # and the durable break in the load-amplifying feedback loop (AC3).
    if sessions_known:
        live = live_repair_dogs(sessions, tracked)
        tracked.clear()
        tracked.update(live)
    else:
        live = list(tracked)

    # recovery: a kind that previously alerted OR was mid-confirmation but is now clear
    # resets both counters. A kind that recovers before confirming never spawned — exactly
    # the historical flapping case (detected at tick T, recovered at T+1).
    for kind, st in state.items():
        if kind == "session-rot" and not sessions_known:
            continue   # not evaluated this tick: neither "recovered" nor "still rotting"
        if kind not in fired and (st["cycles"] > 0 or st["pending"] > 0):
            if st["cycles"] > 0:
                print("[heartbeat] %s recovered — resetting" % kind, flush=True)
                if kind in ("pilot", "gate-merge"):
                    notify("Fluxo recuperado (%s)." % kind, 3)
            else:
                print("[heartbeat] %s cleared before confirmation (flap suppressed)"
                      % kind, flush=True)
            st["cycles"] = 0
            st["pending"] = 0

    for kind, reason in findings:
        st = state[kind]
        # Anti-flap hysteresis (AC1): require CONFIRM_TICKS consecutive detections. A stall
        # that clears within one poll (the gate was slow-but-draining, not stuck) never
        # reaches the spawn path.
        st["pending"] += 1
        if st["pending"] < CONFIRM_TICKS:
            print("[heartbeat] %s detected (%d/%d) — awaiting confirmation: %s"
                  % (kind, st["pending"], CONFIRM_TICKS, reason), flush=True)
            continue
        # ga-7vhjr3m: without the session list the live-sibling guard below cannot be checked — wait for a tick that knows.
        if not sessions_known:
            print("[heartbeat] %s confirmed but the session list is unknown — spawn deferred to a tick that can check for a live repair dog" % kind, flush=True)
            continue
        # Live-sibling guard (AC2/AC3): never run two repair dogs at once.
        if live:
            print("[heartbeat] %s confirmed but a repair dog is still alive (%s) — "
                  "suppressing spawn (anti feedback-loop)" % (kind, ",".join(live)),
                  flush=True)
            continue
        # imp14: for pilot/gate-merge, defer repair-dog spawn when TSW is the active
        # flow authority — those signals overlap with TSW's and stacking repair dogs adds
        # load without benefit. durable and session-rot are unique to PTH; always spawn.
        if kind in _PTH_TSW_SUPPRESS_KINDS and _tsw_flow_authority_active(now):
            print("[heartbeat] imp14: %s detected but TSW flow-authority active — "
                  "deferring repair-dog spawn (no redundant kickstart)" % kind, flush=True)
            continue
        # per-kind cooldown AND global anti-swarm cooldown
        if now - st["last_spawn"] <= REPAIR_COOLDOWN_SEC:
            continue
        if now - last_global_spawn <= GLOBAL_SPAWN_COOLDOWN_SEC:
            continue
        diag = snapshot(kind, reason)
        spawned = spawn_repair_agent(kind, reason, diag)
        if not spawned:
            print("[heartbeat] %s spawn FAILED to route — will retry next tick" % kind,
                  flush=True)
            continue
        # Track the new dog so the live-sibling guard suppresses further spawns until it
        # finishes — including for OTHER kinds later in this same tick.
        tracked.add(spawned)
        live = list(tracked)
        st["last_spawn"] = now
        last_global_spawn = now
        st["cycles"] += 1
        if st["cycles"] >= ESCALATE_AFTER:
            notify("🚨 PIPELINE ainda parado (%s) após %d ciclos de reparo. "
                   "Precisa de você. Diag: %s" % (kind, st["cycles"], diag), 5)
            _ledger("human-touch", {"ts": __import__("datetime").datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"), "source_daemon": "pipeline-throughput-heartbeat", "stage": "executa", "kind": "technical", "bead_id": "", "reason": "PIPELINE parado %s após %d ciclos de reparo" % (kind, st["cycles"])}, fail_open=True)
            print("[heartbeat] ESCALATED to Athos (%s, %d cycles)"
                  % (kind, st["cycles"]), flush=True)
        else:
            notify("Pipeline parado (%s) — agente de reparo despachado. "
                   "Você não precisa agir." % kind, 3)
            print("[heartbeat] repair spawned kind=%s id=%s reason=%s diag=%s"
                  % (kind, spawned, reason, diag), flush=True)
    return last_global_spawn


def main():
    state = new_state()
    tracked = set()           # live repair-dog ids, carried across ticks (ga-vym2m)
    last_global_spawn = 0.0
    print("[heartbeat] pipeline throughput heartbeat started — flow-under-demand + "
          "durable-landing-FAIL + session-rot; anti-flap hysteresis + live-sibling guard "
          "+ rate-limited repair-spawn", flush=True)
    while True:
        try:
            last_global_spawn = run_tick(time.time(), state, last_global_spawn, tracked)
        except Exception as e:
            print("[heartbeat] loop error (continuing): %r" % e, flush=True)
        time.sleep(POLL_SEC)


if __name__ == "__main__":
    main()
