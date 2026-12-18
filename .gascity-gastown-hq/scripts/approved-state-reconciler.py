#!/usr/bin/env python3
"""approved-state-reconciler.py — ensure every story:approved bead is flowing, routed, or alarmed.

WHY THIS EXISTS (2026-06-28): on 2026-06-27/28 the pipeline sat idle all night with 18
story:approved beads, of which 0 were actually buildable by a headless code worker. 10
needed a physical phone (on-device WA warming), 4 needed human judgment, 1 was externally
blocked, 3 were post-build. The painel counted all 18 as "approved" — the operator saw a
contradiction ("approved + nothing building") and correctly diagnosed a system failure. It
WAS: the approval gate approves work the code-pipeline cannot execute, and nothing ejects it.

THE GUARANTEE (spec §4, v1 forcing-function):
  For every story:approved open bead, within a bounded time, exactly one of these is true:
  1. it is in-flight or dispatched (the machine is building it), OR
  2. it has been routed out of story:approved into its true state
     (story:needs-device / story:needs-human / story:blocked) and operator notified, OR
  3. it is assumed-buildable but NOT flowing → ALARM (buildable work is starving; a real
     dispatch failure to investigate). "Approved + 0 execution, silently" is IMPOSSIBLE.

SAFE DEFAULT (cardinal rule): a bead is assumed buildable unless it has an EXPLICIT
non-buildable signal. Ambiguous content → stays approved + ALARMS if starving.
NEVER route out a bead lacking an explicit signal — hiding real work is the one outcome
worse than the status quo.

ROUTING SIGNALS (explicit LABELS only — keywords NEVER trigger routing):
  • needs-device: label story:needs-device ONLY.
  • needs-human: label gate:needs-human* (prefix), story:needs-human, or bare
    needs-human ONLY (ga-m0ksy: bare added — ~half the city's actual usage
    of this signal, not an edge case; see _classify()'s own comment).
    WHERE it lands (ga-gm5rv5): story:needs-human is the Athos's queue, so only a
    gate:needs-human:product bead is stamped with it. A technical/bare/routing/
    on-device gate park is the Mayor's turn: next-action:mayor + a "Pergunta:" comment
    (gate:needs-human* stays on it — that is what keeps Pilot/pool dispatch vetoed).
    WHO holds it (ga-pa3c6h): an assignee already on the bead is never cleared or replaced;
    one it lacks goes to the bead's author (created_by) only when that author is provably a
    live named crew — alive / not alive / could not find out, and only "alive" writes.
  • blocked: label blocked/story:blocked ONLY.
  • post-build: label gate:passed → remove story:approved only (delivery owns it).
  Keywords (warming, aquecimento, celular, etc.) trigger a LOW-PRIORITY FLAG only
  (ledger note + comment); the bead stays story:approved until a human/refino adds the
  explicit label. This prevents buildable beads like "Consolidar painel warming
  (/aquecimento)" — a frontend dashboard — from being hidden (wa-yez60 regression).

SAFETY:
  • DRY_RUN (APPROVED_RECONCILER_DRY_RUN=1): log intended actions, mutate nothing.
  • Kill-switch (APPROVED_RECONCILER_ENABLED, default 1).
  • Multi-store fail-open: per-store query error skips that store, never crashes cycle.
  • Idempotent: already-routed bead (no story:approved) never returned by query.
  • Per-bead cooldowns on both route and alarm (~30 min) to prevent churn/spam.
  • Fail-open on pilot liveness error: assume pilot dead → no alarm.

ALSO (ga-btu250l): once per cycle it takes a `blocked-on:X` label off a bead whose X is done, and closes a split
mother (`story:epic-split`) whose slices are all delivered (esteira_relacoes.py has the rules; own kill-switch
ARC_ESTEIRA_RELACOES_ENABLED, and DRY_RUN covers it too).

ALSO (ga-2xdj1x): once per cycle, apart from the story:approved work above, it retypes task beads that
are slices of a feature to feature (feature_slice_type.py has the rule; own kill-switch
ARC_FEATURE_SLICE_TYPE_ENABLED, and DRY_RUN covers it too).

ALSO (ga-n4iqmbp): once per cycle, open beads with `pilot:no-auto-dispatch` for more than 24 h and no owner go back
to the pool (code work) or get ONE question to the Mayor (no_auto_dispatch_expiry.py has the rule; own kill-switch
ARC_NO_AUTO_DISPATCH_EXPIRY_ENABLED, and DRY_RUN covers it too).

LAUNCHD: one-shot, StartInterval=600 — launchd controls cadence, not internal sleep.
DPW: add com.gascity.approved-state-reconciler to DPW_CRITICAL after Mayor deploys.
"""
import datetime
import fnmatch
import json
import os
import plistlib
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:
    from gc_ledger import gc_ledger_append as _arc_ledger
except ImportError:
    def _arc_ledger(name, data, *, fail_open=False):  # type: ignore
        pass
# ga-9d7it9: a SEPARATE import, so an older gc_ledger that lacks the new name can never
# turn _arc_ledger above into the no-op and silently drop production ledger rows.
# Missing => cannot tell => production behaviour (write the marker).
try:
    from gc_ledger import flow_authority_write_blocked as _arc_fa_blocked
except ImportError:
    def _arc_fa_blocked(path):  # type: ignore
        return None
import park_labels
import bead_state
import esteira_relacoes
import feature_slice_type
import no_auto_dispatch_expiry
import gate_queue_backlog
from gate_queue_backlog import (
    _gate_queue_depth, _gate_queue_throughput, _gate_queue_suppress_reason,
    _gate_queue_body_line, GATE_QUEUE_WINDOW_MIN,
)

# ── paths ─────────────────────────────────────────────────────────────────────
CITY = os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
PILOT_LOG = os.path.join(CITY, ".gc/logs/pilot-dispatcher.log")
GATE_DISPATCHER_LOG = os.path.join(CITY, ".gc/logs/quality-gate-dispatcher.log")
# PILOT_DISPATCHABLE_FILE (ga-tky97): the Pilot's own fully-filtered, dispatch-
# ordered candidate queue, emitted fresh every sweep (ttl_seconds=600) by
# _pilot_emit_dispatchable() in pilot-dispatcher.sh. Same env var name as that
# script so both can be overridden together; same default path.
PILOT_DISPATCHABLE_FILE = os.environ.get(
    "PILOT_DISPATCHABLE_FILE",
    os.path.join(os.environ.get("HOME", os.path.expanduser("~")), ".gc/pilot-dispatchable.json"))
# PILOT_SWEEP_PAUSE_STATE_FILE (ga-nq0jo): whether the Pilot's LAST sweep
# exited with dispatched=0 for a whole-sweep pause (quota-limited ga-x3nmz,
# cross-stage yield ga-d0hz3), written by _pilot_write_sweep_pause_state() in
# pilot-dispatcher.sh. Deliberately a SEPARATE file from
# PILOT_DISPATCHABLE_FILE above, not a new field on it — that contract
# already has other consumers (the painel) depending on its current shape.
PILOT_SWEEP_PAUSE_STATE_FILE = os.environ.get(
    "PILOT_SWEEP_PAUSE_STATE_FILE",
    os.path.join(os.environ.get("HOME", os.path.expanduser("~")), ".gc/pilot-sweep-pause-state.json"))
# GATE_FOCUS_LIB / GATE_FOCUS_STATE_FILE (ga-pfnfr5): the gate focus mode (ga-kqa08j) is decided
# by ONE owner, gate-focus-mode.sh, which writes GATE_FOCUS_STATE_FILE; the READ side (what
# counts as fresh, what counts as unknown) lives in gate-focus-lib.sh and is called, not
# re-implemented, so there is no second copy of that rule to drift from the Pilot's. Same env
# names as the lib and the Pilot use, so an override means the same thing in each process
# (it still has to be set in each: the environment is per process).
GATE_FOCUS_LIB = os.environ.get(
    "GATE_FOCUS_LIB",
    os.path.join(CITY, "packs/town-deltas/assets/scripts/gate-focus-lib.sh"))
GATE_FOCUS_STATE_FILE = os.environ.get(
    "GATE_FOCUS_STATE_FILE", os.path.join(CITY, ".gc/gate-focus.state"))
# DISK_LIB (ga-4mxaa8): the free-disk reading and the "under the floor" verdict are decided by ONE
# owner, disk-headroom-lib.sh — the one pool-probe.sh (holds new stories back) and the Pilot's disk
# floor (pauses the sweep) call. The reconciler calls it too instead of re-implementing df and the
# 5120 MB floor, so there is no second copy of the rule to drift from theirs. Same override name as
# pool-probe.sh (POOL_PROBE_DISK_LIB) and the same reading of it (${POOL_PROBE_DISK_LIB:-default}: an
# EMPTY value is the default path), so one override means the same thing in each process.
DISK_LIB = os.environ.get("POOL_PROBE_DISK_LIB") or os.path.join(
    CITY, "packs/town-deltas/assets/scripts/disk-headroom-lib.sh")
# QPOS_ABSENT/QPOS_UNREADABLE (ga-tky97 GATE-FEEDBACK fix): a bead's queue
# position can fail to resolve to an int for two causally different reasons —
# the dispatch queue snapshot itself was unreadable this cycle (unmeasured),
# or the snapshot was read fine and the bead simply wasn't in it (measured,
# confirmed absent). Both used to collapse to bare `None`, so a later delta
# comparison could assert "unchanged" across a cycle where one side was never
# actually measured. These sentinels (JSON-serializable strings, distinct from
# any int position) keep the two apart through state persistence and re-read.
QPOS_ABSENT = "absent"
QPOS_UNREADABLE = "unreadable"
NOTIFY_BIN = os.environ.get("NOTIFY_BIN", "/Users/athos/.local/bin/notify")
GC_BIN = os.environ.get("GC_BIN", "gc")
# ga-7vhjr3m: `gc session list --json` takes 45-79 s on the mini today and this sweep asked it directly, twice per sweep, on top of 4 other
# watchers doing the same (Dolt "connection went away" at ~1600/h). It reads the list through the shared single-flight cache instead.
# Fresh ≤ 60 s is served as is; older (≤ the ceiling) is served at once while ONE detached refresh runs; older than the ceiling, or no list
# at all, is UNKNOWN — rc≠0 and no stdout — which both callers below already treat as "cannot tell" (capacity: conservative alarm; liveness:
# None → nothing is touched). 120 s: the 60 s window plus a worst-case 79 s refresh is ~139 s, so now and then the answer is "unknown" —
# deliberately: this reader authorizes an ASSIGN, and unknown is the safe direction (no assign) where an old list is not.
SESSION_LIST_SHIM = os.path.join(CITY, "scripts", "gc-session-list-cached.sh")
SESSION_LIST_TTL_SEC = 60
SESSION_LIST_MAX_AGE_SEC = 120


def _session_list_argv():
    """argv of `gc session list --json` read through the cache (see SESSION_LIST_SHIM above). The knobs travel as `env` words so the call
    needs no extra argument of _sh()."""
    return ["env", "GC_SESSION_CACHE_TTL=%d" % SESSION_LIST_TTL_SEC, "GC_SESSION_CACHE_MAX_AGE=%d" % SESSION_LIST_MAX_AGE_SEC,
            "bash", SESSION_LIST_SHIM]
BD_BIN = os.environ.get("BD_BIN", "bd")
BD_LIST_CACHED = os.path.join(CITY, "scripts/bd-list-cached.sh")  # ga-xwza2: read-cache shim (ga-48xcv) — drop-in ["bash", BD_LIST_CACHED] prefix replaces BD_BIN at read-only (list/show/query) call sites; only-list/show/query safety boundary lives in the shim itself, so a write accidentally routed through it still passes straight to the real bd, unaffected
FLOW_AUTHORITY_FILE = os.environ.get(
    "ARC_FLOW_AUTHORITY_FILE",
    os.path.join(CITY, ".gc/runtime/flow-authority.json"))
STATE_FILE = os.environ.get(
    "ARC_STATE_FILE",
    os.path.join(CITY, ".gc/approved-state-reconciler-state.json"))

# IMPORTANT: each root must be the BEAD STORE path (bd -C <root>), NOT the git repo root.
# For HQ the bead store is .gascity-gastown-hq (== CITY), NOT /Users/athos/gt — those are
# different paths. Using the bare git root causes bd -C to fail silently (rc=1, fail-open).
RIG_ROOTS = os.environ.get(
    "ARC_RIG_ROOTS",
    "/Users/athos/gt/.gascity-gastown-hq:"
    "/Users/athos/gt/whatsapp_automation:"
    "/Users/athos/gt/property_scrapers",
).split(":")

MAYOR_ADDR = os.environ.get("ARC_MAYOR_ADDR", "mayor")

# ── knobs (all env-overridable) ───────────────────────────────────────────────
ENABLED = os.environ.get("APPROVED_RECONCILER_ENABLED", "1") == "1"
DRY_RUN = os.environ.get("APPROVED_RECONCILER_DRY_RUN", "0") == "1"
# ga-btu250l: the step that lets go of a blocker label whose blocker is done and closes a split mother whose slices
# are all delivered (esteira_relacoes.py). Its own kill-switch; DRY_RUN above covers it too; the cap bounds how many
# beads ONE cycle may write.
ESTEIRA_RELACOES_ENABLED = os.environ.get("ARC_ESTEIRA_RELACOES_ENABLED", "1") == "1"
try:
    ESTEIRA_RELACOES_MAX_FIXES = int(os.environ.get(
        "ARC_ESTEIRA_RELACOES_MAX_FIXES", str(esteira_relacoes.DEFAULT_MAX_FIXES)))
except ValueError:      # a typo in this env must not stop the whole reconciler at import
    ESTEIRA_RELACOES_MAX_FIXES = esteira_relacoes.DEFAULT_MAX_FIXES
# ga-2xdj1x: the step that retypes a task slice of a feature to feature (feature_slice_type.py).
# Its own kill-switch, so it can be turned off without taking the reconciler down with it; DRY_RUN
# above covers it too. The cap bounds how many retypes ONE cycle may attempt.
FEATURE_SLICE_TYPE_ENABLED = os.environ.get("ARC_FEATURE_SLICE_TYPE_ENABLED", "1") == "1"
try:
    FEATURE_SLICE_TYPE_MAX_FIXES = int(os.environ.get(
        "ARC_FEATURE_SLICE_TYPE_MAX_FIXES", str(feature_slice_type.DEFAULT_MAX_FIXES)))
except ValueError:      # a typo in this env must not stop the whole reconciler at import
    FEATURE_SLICE_TYPE_MAX_FIXES = feature_slice_type.DEFAULT_MAX_FIXES
# ga-n4iqmbp: the `pilot:no-auto-dispatch` expiry (no_auto_dispatch_expiry.py): own kill-switch, DRY_RUN covers it too;
# the cap bounds how many beads ONE cycle may return or ask about.
NO_AUTO_DISPATCH_EXPIRY_ENABLED = os.environ.get("ARC_NO_AUTO_DISPATCH_EXPIRY_ENABLED", "1") == "1"
try:
    NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES = int(os.environ.get(
        "ARC_NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES", str(no_auto_dispatch_expiry.DEFAULT_MAX_FIXES)))
except ValueError:      # a typo in this env must not stop the whole reconciler at import
    NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES = no_auto_dispatch_expiry.DEFAULT_MAX_FIXES
# STARVE_MIN: a buildable bead should dispatch within ~2 pilot sweeps (5min each) + margin.
STARVE_MIN = int(os.environ.get("STARVE_MIN", "20"))
# STARVE_MIN_PRI2/PRI3: lower-priority beads legitimately queue longer behind higher-
# priority work under a fixed-size pool (e.g. a priority-3 "não-urgente" bead behind a
# handful of priority-1/2 bugs) — that's fair-share ordering, not a dispatch failure.
# Scale the grace window by priority so low-priority beads don't alarm on the same SLA
# as urgent ones. Priority 0/1 keep the base STARVE_MIN (most conservative).
STARVE_MIN_PRI2 = int(os.environ.get("STARVE_MIN_PRI2", str(STARVE_MIN * 2)))
STARVE_MIN_PRI3 = int(os.environ.get("STARVE_MIN_PRI3", str(STARVE_MIN * 6)))
# RARO_STARVE_MIN (ga-blns1af): a fix of a rare finding (label raro-de:*) waits behind the features and takes at most 1 of
# every 4 worker slots BY DECISION (Athos 11/12, ga-dnap4dj; pilot-dispatcher.sh "ga-dnap4dj.1"), so a long wait is its
# normal state, not a failing dispatch path: on 15/12 five of them were mailed "dispatch failing" at 1271-1523 min. The
# starve alarm for one starts at this ceiling (72 h, the Mayor's figure) instead of at the priority grace above; the
# longer of the two wins, so 0 (or less) turns the exception off — and so does `off`, written like the Pilot's
# PILOT_RARO_CAP=off (ga-6atf5aa).
RARO_STARVE_MIN_DEFAULT = 4320


def _raro_starve_min_from_env(raw):
    """The value of ARC_RARO_STARVE_MIN, three outcomes kept apart (ga-6atf5aa):
      ausente ou vazio → 4320, sem aviso (não pediram nada);
      `off` (qualquer caixa) → 0, a exceção desligada de propósito;
      ilegível (não é inteiro, ex. `72h`) → 4320 E uma linha de WARN com o valor: esse é o lado que SILENCIA o alarme, então
      um typo que desligava a exceção na cabeça do operador não pode passar calado. O import nunca levanta: o reconciler
      precisa subir mesmo com o env errado (esta função roda no import, antes de `_log` existir, por isso o print próprio)."""
    text = (raw if raw is not None else "").strip()
    if not text:
        return RARO_STARVE_MIN_DEFAULT
    if text.lower() == "off":
        return 0
    try:
        return int(text)
    except ValueError:
        print("[arc] WARN: ARC_RARO_STARVE_MIN=%r is not an integer (nor `off`); using %d min (the raro exception stays ON — "
              "write `off` or 0 to turn it off)" % (raw, RARO_STARVE_MIN_DEFAULT), flush=True)
        return RARO_STARVE_MIN_DEFAULT


RARO_STARVE_MIN = _raro_starve_min_from_env(os.environ.get("ARC_RARO_STARVE_MIN"))
# RECLAIM_CAP: mirrors MAX_RECLAIMS in inflight-reclaim-guard.py (scripts/
# inflight-reclaim-guard.py:106) and _FILTER_RECLAIM_CAP in pilot-dispatcher.sh:1111.
# No single source of truth yet — keep in sync by hand. (POOL_BY_RIG_BASENAME below had
# this same hand-copied-number problem and it drifted in both pools — ga-zowwdz; it now
# derives its number at runtime. This one has not been given that treatment.)
RECLAIM_CAP = int(os.environ.get("ARC_RECLAIM_CAP", "3"))
# BRANCH_STRANDED_STALE_HOURS (ga-32u6s): a crew/fix branch's last commit older than
# this, still unmerged into origin/main, with the bead itself unassigned (guaranteed
# by the time _branch_stranded_reason() is consulted — see its call site) is treated
# as an abandoned build rather than active work. Same default/semantics as
# PILOT_ORPHAN_BRANCH_STALE_HOURS in pilot-dispatcher.sh's ga-8jxe1 classifier
# (packs/town-deltas/assets/pilot-dispatcher.sh:353) — reusing an already-vetted
# number instead of inventing a new one, independently override-able via its own env var.
BRANCH_STRANDED_STALE_HOURS = int(os.environ.get("ARC_BRANCH_STRANDED_STALE_HOURS", "48"))
# FLOW_GRACE_MIN: recently-dispatched beads are assumed to be flowing.
FLOW_GRACE_MIN = int(os.environ.get("FLOW_GRACE_MIN", "10"))
# Per-bead cooldowns to prevent churn/spam on repeated runs.
ROUTE_COOLDOWN_SEC = int(os.environ.get("ARC_ROUTE_COOLDOWN_SEC", "1800"))   # 30min
ALARM_COOLDOWN_SEC = int(os.environ.get("ARC_ALARM_COOLDOWN_SEC", "1800"))   # 30min
BD_TIMEOUT = int(os.environ.get("ARC_BD_TIMEOUT", "25"))
# Pilot alive window: if no Pilot sweep-complete within this many minutes → pilot dead.
PILOT_ALIVE_WINDOW_MIN = int(os.environ.get("ARC_PILOT_ALIVE_WINDOW_MIN", "20"))
LOG_TAIL = int(os.environ.get("ARC_LOG_TAIL", "2000"))
# GATE_LOG_TAIL/GATE_QUEUE_WINDOW_MIN moved to gate_queue_backlog.py (ga-ahn3v) —
# imported above alongside the 4 gate-queue-backlog functions.
# PILOT_SWEEP_HISTORY_* (ga-tma6wc): a separate, much larger tail budget + lookback
# cap for _pilot_sweep_pause_history() — that function answers "how many of the
# Pilot's sweeps across THIS BEAD'S WHOLE WAIT were a deliberate whole-sweep pause",
# which can span many hours (a starving bead's age_min), unlike LOG_TAIL's 2000-line
# budget sized only for PILOT_ALIVE_WINDOW_MIN's ~20min liveness check above.
# Measured live 2026-08-22 against the real pilot-dispatcher.log: ~150-170 lines
# between consecutive "Pilot sweep complete" markers under normal load, with one
# observed burst to ~2427 during a heavy dispatch-decision sweep; 20000 gives
# multi-day margin under typical load and comfortable same-day margin even across a
# couple of bursts. Capped separately at 24h of wall-clock lookback so a bead that
# has been starving for days (e.g. ga-il5hs, 49h) doesn't force an ever-growing read
# — matches the daily granularity the Mayor's own manual measurement used (ga-tma6wc:
# "91 sweeps completos" counted over one day). Both are fail-safe in the UNDER
# direction only: _pilot_sweep_pause_history() returns unmeasurable (None, None)
# rather than a falsely-low count whenever the read tail doesn't reach back the full
# window — see that function's own docstring.
PILOT_SWEEP_HISTORY_TAIL = int(os.environ.get("ARC_PILOT_SWEEP_HISTORY_TAIL", "20000"))
PILOT_SWEEP_HISTORY_MAX_WINDOW_MIN = int(
    os.environ.get("ARC_PILOT_SWEEP_HISTORY_MAX_WINDOW_MIN", "1440"))
# PAUSE_COMMON_* (ga-5bzrzu): when ≥ PAUSE_COMMON_MIN_PCT % of the Pilot's sweeps in a bead's
# own wait window (and at least PAUSE_COMMON_MIN_SWEEPS of them — a handful of sweeps is not
# evidence) were whole-sweep pauses, the pause is the COMMON cause of that bead's wait and the
# bead goes into ONE per-cause note instead of its own "dispatch failing" mail (11/10: 20+ mails
# for one RAM-pressure cause). 25 is measured, not guessed: over 3h windows of the real
# pilot-dispatcher.log (2026-09-10..10-11, 420 windows) the paused share is median 0%, p75 10%,
# p90 20% — while the incident ran at 17/56 = 30%. 25% sits above the normal tail and below the
# incident; both are env-overridable.
PAUSE_COMMON_MIN_PCT = int(os.environ.get("ARC_PAUSE_COMMON_MIN_PCT", "25"))
PAUSE_COMMON_MIN_SWEEPS = int(os.environ.get("ARC_PAUSE_COMMON_MIN_SWEEPS", "10"))
PAUSE_NOTE_OLDEST_N = 5   # beads named in the cause note (the count covers all of them)
PAUSE_CAUSE_KEY = "pilot-pause"   # ONE bucket: a flip of the dominant reason is not a new incident
DISK_LOW_CAUSE_KEY = "disk-low"   # ga-4mxaa8: ONE bucket for the live-disk cause (same pause_cause dict, own key)
FLOW_AUTHORITY_TTL_SEC = int(os.environ.get("ARC_FLOW_AUTHORITY_TTL_SEC", "3600"))
# Marker label stamped on a bead after its first Step 1b keyword-flag comment. Idempotency
# gate (ga-1iz2e/AC1): a bead that already carries this label is skipped — comment once,
# then wait for a human/refino to add the real routing label. No reset path needed: once
# the real label lands, _classify() routes the bead away before Step 1b is reached again.
FLAG_REVIEW_LABEL = os.environ.get("ARC_FLAG_REVIEW_LABEL", "needs-label-review")

# ── on-device detection patterns ──────────────────────────────────────────────
# Each matches an EXPLICIT on-device signal in bead title/body/AC.
# "aquecimento" and "warming" match chip-warming on a live phone; the context of
# the bead (WA automation) makes these unambiguous on-device signals in this codebase.
_ONDEVICE_PATS = [
    re.compile(r'\bon-device\b', re.I),
    re.compile(r'\baquecimento\b', re.I),
    re.compile(r'\bwarming\b', re.I),
    re.compile(r'\bUIAutomator\b', re.I),
    re.compile(r'\bscreencap\b', re.I),
    re.compile(r'\btela do\b', re.I),
    re.compile(r'\bcelular\b', re.I),
    re.compile(r'DPR\s+foreground', re.I),
]

# ── blocked-wording detection patterns ────────────────────────────────────────
_BLOCKED_PATS = [
    re.compile(r'bloqueado por', re.I),
    re.compile(r'quando o datastore', re.I),
    re.compile(r'aguardando\s+\S', re.I),   # "aguardando <serviço>"
]

# ── log timestamp pattern ─────────────────────────────────────────────────────
_TS_RE = re.compile(r"\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]")
_PILOT_SWEEP_RE = re.compile(r"Pilot sweep complete:")
# _PILOT_SWEEP_PAUSED_RE (ga-tma6wc): matches the exact 4 whole-sweep pause/yield
# reasons pilot-dispatcher.sh logs right where it also calls
# _pilot_write_sweep_pause_state(1, ...) — quota-limited/ram-pressure/quiet-hours
# ("... dispatched=0 (paused: ...)") and cross-stage-yield ("... dispatched=0
# (deferred: ...)"). Deliberately the SAME 4 reasons _pilot_sweep_pause_suppress_
# reason() already treats as suppression-worthy (ga-nq0jo) — this regex counts
# HISTORY across many sweeps, that function checks only the latest one.
_PILOT_SWEEP_PAUSED_RE = re.compile(
    r"Pilot sweep complete: dispatched=0 \((?:paused|deferred):")
# ga-oa0fe1: the disk-floor NODE-ONLY pass (pilot-dispatcher.sh, ga-2hd02v.1.20) pauses the MINI for the whole sweep
# but the sweep runs on for the node and ends in a NORMAL "Pilot sweep complete: dispatched=N (small_slots=...)" line,
# which _PILOT_SWEEP_PAUSED_RE does not match: the history counted it as a healthy sweep (20/10: "Pilot pausado 1/15"
# while the mini got nothing since 10:00). The two lines below are logged earlier in that same sweep: the pass itself,
# and the reading (PILOT_DISK_FLOOR_DETAIL) in the WARN that precedes it (also in the full pause, "paused: disk floor").
_PILOT_NODE_ONLY_RE = re.compile(r"Disk floor: passada só-nó")
_PILOT_DISK_READING_RE = re.compile(r"Disk floor \(disk_free=(\d+)MB floor=(\d+)MB\)")
_NODE_ONLY_PAUSE_REASON = "disk floor (passada só-nó)"   # stable on purpose: the MB flip from sweep to sweep
_DISK_PAUSE_REASONS = ("disk floor", _NODE_ONLY_PAUSE_REASON)   # the full pause files itself under its own text
# _PILOT_SWEEP_SLOTS_RE (ga-2yyez case 3 "lane x pool"): extracts small_slots/
# big_slots from a NORMAL (non-paused/non-deferred) sweep-complete line.
#
# GATE-FIX (ga-5d5se attempt 1 FAIL): the first version of this regex ended
# in a literal `\)` right after big_slots=(\d+) — matching only a HYPOTHETICAL
# line shaped like "...(small_slots=2 big_slots=1)===", built from a
# paraphrased log excerpt quoted in this bead's own comments and this file's
# OWN test fixture, never checked against the real emission site. The actual
# writer (packs/town-deltas/assets/pilot-dispatcher.sh:9053) is:
#   log "=== Pilot sweep complete: dispatched=$DISPATCHED (small_slots=$SMALL_SLOTS big_slots=$BIG_SLOTS dolt_saturated_at_start=${PILOT_DOLT_SATURATED_AT_START:-0}) ==="
# — a THIRD field, dolt_saturated_at_start=N, always sits between big_slots=N
# and the closing paren, so the old regex could never match a single real
# production line: this reconciler's whole case-3 fix was dead code. Fixed by
# not anchoring on the closing paren at all — matches regardless of what
# follows big_slots=(\d+), so a FUTURE field added the same way (another
# `... foo=$FOO)`) doesn't reproduce this exact bug again. Verified directly
# against the real source line above, not against this file's own fixture.
_PILOT_SWEEP_SLOTS_RE = re.compile(
    r"Pilot sweep complete: dispatched=\d+ \(small_slots=(\d+) big_slots=(\d+)")

# ── pool-cap containment evidence (ga-9ekn2l) ────────────────────────────────
# When a builder pool (wa-worker/ps-worker) is at its session cap, the Pilot
# QUEUES the bead without writing anything and says so, PER BEAD, in its own log
# (ga-in9ebr): "pool at session cap (N active/creating >= M max)". This
# reconciler did not read that. What it had, _pool_has_capacity(), answers for the
# POOL and never for a bead: it compares live sessions against the cap read from
# the installed Pilot plist (_pool_cap(), ga-zowwdz) — before ga-zowwdz, against a
# hand-copied constant that had drifted from the cap the Pilot really enforced
# (WA 4 vs live 2, PS 2 vs live 1; the cap is an operator lever, PILOT_WA_WORKER_MAX
# in com.gascity.pilot.plist, and went 4→2 on 2026-09-19 alone, commit 03860b70c).
# For a pool that IS at its cap that call can only end in a log-only "pool SATURATED
# — skip alarm" (cap read correctly) or in "capacity unknown" (unreadable plist →
# conservative alarm). Neither tells the Mayor that THIS bead is waiting because of
# the cap, nor for how long. The Pilot's own words do, so that is what gets read here.
#
# Consequence of the blind spot (measured 2026-09-20, before ga-zowwdz derived the
# cap live): the FRONT-of-queue bead — the one _pilot_queue_suppress_reason()
# deliberately never suppresses — alarmed "dispatch failing" for a wait that was
# working exactly as designed (wa-ho1ol, 1774min, mail ga-wisp-frc2n), sending the
# reader to hunt a filter bug in pilot-dispatcher.sh that did not exist.
#
# The two emission shapes below are the ones packs/town-deltas/assets/
# pilot-dispatcher.sh writes today (its lines ~10164/10231 and ~10776). Both
# were checked against the REAL log, 1011 + 17 lines — not against a
# paraphrase, which is exactly how _PILOT_SWEEP_SLOTS_RE above shipped matching
# zero real lines (ga-5d5se). `—` is the em dash the Pilot writes.
#   pick preflight: "ga-in9ebr: <bead> QUEUED — routed to <pool>, pool at session
#                    cap (<live> active/creating >= <max> max); not claimed, ..."
#   dispatch_one:   "ga-in9ebr: <pool> pool at session cap (<live> active/creating
#                    >= <max> max) — QUEUED <bead>: claim released, ..."
# (An older "ga-mfeip: ... pool at session cap ... — skip spawn for <bead>" shape
# also sits in the log history; the current pilot source no longer emits it, so it
# is deliberately not matched — an unmatched line only ever means "no evidence".)
_PILOT_CAP_PICK_RE = re.compile(
    r"ga-in9ebr: (?P<bead>\S+) QUEUED — routed to (?P<pool>[^,\s]+), "
    r"pool at session cap \((?P<live>\d+) active/creating >= (?P<max>\d+) max\)")
_PILOT_CAP_DISPATCH_RE = re.compile(
    r"ga-in9ebr: (?P<pool>\S+) pool at session cap "
    r"\((?P<live>\d+) active/creating >= (?P<max>\d+) max\) — QUEUED (?P<bead>[^\s:]+):")
# The third shape (ga-80yi6w, Mayor 14/10): a P2+ bead the Pilot did NOT queue at a cap itself
# but CEDED to a P0/P1 that waits behind a full pool (ga-5fn5p3, the cross-rig priority yield).
# Same cause, same wait: the pool named is the WAITER's pool (the yield is cross-pool — while a
# P0/P1 waits behind it, no P2+ bead opens a session in ANY pool — so the ceded bead itself may
# route elsewhere) and live/max are that pool's session count and cap. The entry carries the same
# (pool, live, max, epoch) as a cap line and the note is coalesced into the same one-per-pool
# mail. Checked against the REAL log (2409 lines on 14/10 09:58): all three emitters of
# _pilot_priority_yield_say write this one prefix; only the text after the closing parenthesis
# differs, so the pattern stops there. <rig> and the classes can be "?" when the Pilot had
# nothing to say; live/max "?" simply does not match (an unmatched line only ever means
# "no evidence").
#   "ga-5fn5p3: <bead> P<class> cedida a P0/P1 de <rig> (P<prio> <waiter> waits behind
#    <pool> <live>/<max>) — not claimed, no writes this sweep; ..."
_PILOT_CAP_YIELD_RE = re.compile(
    r"ga-5fn5p3: (?P<bead>\S+) P(?:\d|\?) cedida a P0/P1 de (?:\S+) "
    r"\(P(?:\d|\?) (?P<waiter>\S+) waits behind (?P<pool>\S+) "
    r"(?P<live>\d+)/(?P<max>\d+)\)")
# How long a cap line stays evidence. Same margin reasoning as
# PILOT_DISPATCHABLE_TTL / PILOT_SWEEP_PAUSE_TTL_SEC (ga-abfcdz, ga-ndh7jm):
# real sweep-to-sweep intervals run 640-1394s, and a whole-sweep deferral (which
# evaluates nothing, so refreshes nothing) can stretch the gap to ~2 sweeps —
# 1800s stays above that while still going stale if the Pilot genuinely stops
# evaluating. Past it the evidence is dropped and the bead is judged on the
# other signals, exactly as before this fix.
PILOT_CAP_EVIDENCE_TTL_SEC = 1800
# Clock-skew allowance for a cap line dated slightly AHEAD of `now` (the log stamps
# local wall time; this process reads its own clock). Beyond it the line is dropped
# — a future-dated line cannot be shown to be fresh.
_CAP_EVIDENCE_FUTURE_SKEW_SEC = 300

# ── which sweeps PROVE the Pilot walked every candidate (ga-9ekn2l gate-fix 1) ─────
# GATE-FIX (attempt 1 FAIL, root-class:error-vs-empty): the first version read EVERY
# normal "Pilot sweep complete" line as an exhaustive walk of the candidate pool, so a
# bead ABSENT from a later sweep's cap lines was taken as positively "not held at the
# cap" — its older evidence was erased and the alarm body asserted "the Pilot did NOT
# queue it". False: the Pilot logs a cap line only for a candidate it WALKS, and
# dispatch_lane() (pilot-dispatcher.sh ~10730) runs `while filled < cap && slots > 0`,
# so the moment a lane's slots/cap are consumed the candidates behind the dispatch are
# never looked at — they get no line although their pool is still at its cap.
# Measured over the whole real log on 2026-09-20 (892 normal sweeps, 890 of them with a
# neighbour on each side): the beads capped in the sweeps before AND after a sweep k were
# missing from k in 4 of the 403 dispatched>=1 sweeps (62 bead-absences) and in 0 of the
# 487 dispatched=0 ones. Worked example, verbatim in
# the tests: 2026-09-19 16:52:20, "Lane small: dispatched 1 this sweep (cap=1,
# slots_left=0)" — 28 beads capped at 16:37:45 and 30 at 17:07:44, only 2 at 16:52:20;
# the 26 in between (wa-c8s2w, front of its queue, among them) were simply not walked.
#
# A dispatched=0 sweep is not automatically a full walk either — three things leave
# candidates unattempted without dispatching anything:
#   * a lane that started with NO free slot is never entered (dispatch_lane is only
#     called when slots>0). The complete line's small_slots/big_slots are the START
#     values (the globals are passed by value), so a 0 there means that lane was not
#     walked at all;
#   * the mid-loop Dolt back-off and the iteration guard `break` out of a lane loop, and
#     each logs "... — stopping [small|big ]loop ...". Real occurrence: 2026-09-15
#     09:29:52 "Dolt health UNREADABLE mid-sweep ... stopping small loop after 0
#     dispatch(es)" — a dispatched=0 sweep that walked only part of its pool. (The other
#     two texts have no occurrence in the log yet; they are matched from the source.)
#   * a complete line carrying no counters this reader can parse, or no usable timestamp.
# So a sweep counts as a FULL WALK only when it dispatched nothing, BOTH lanes started
# with a free slot, and no lane loop was cut short; everything else is NON-EXHAUSTIVE
# (see _sweep_walk_verdict). A non-exhaustive sweep's own cap lines still add/refresh
# evidence, but it neither erases older evidence (the per-line TTL bounds that) nor
# licenses "the Pilot did not queue this bead" — absence proves nothing there.
# Both regexes were checked against the REAL log on 2026-09-20 (not just a fixture — the
# ga-5d5se lesson): _PILOT_SWEEP_WALK_RE matches every normal complete line (893/893),
# _PILOT_LOOP_CUT_RE both real cut-short lines (2/2).
#
# ga-i2uwym (2026-10-06): ONE more way a dispatched=0 sweep with both lanes free leaves
# candidates un-attempted — and it logs no "stopping ... loop" line, so it was read as a full
# walk. 28 "buildable bead starving — dispatch failing" mails went out that morning (the
# Mayor's count, ga-i2uwym), their bodies saying the Pilot's newest sweep "walked every
# candidate and did NOT queue it" at a pool cap — for beads the Pilot had cap-queued earlier
# and the newest sweeps never reached:
#   * the dispatch phase HALTED (ga-5je3zv): PILOT_DISPATCH_MAX_SECS spent ("time-budget") or the
#     live session count unreadable ("session-count-unreadable"). dispatch_lane() then starts no
#     further candidate, in either lane. Logged as a WARN when it is decided ("ga-5je3zv:
#     dispatch phase HALTED for the rest of this sweep (<reason>)") and again, just before the
#     complete line, as "ga-5je3zv: dispatch phase was HALTED this sweep (<reason>)". Real:
#     2026-10-06 07:11:42 (time-budget, 974s>900s) and 09:34:24 (session-count-unreadable).
# That marker makes its sweep NON-EXHAUSTIVE through the same path as a cut-short lane loop —
# the older evidence stays (the per-line TTL bounds it) and `why` names the halt.
#
# A slow-spawn DEFERRAL (ga-6hr8p7) is deliberately NOT a marker (GATE-FIX 1, attempt 1 FAIL —
# the first version of this block matched it). It looks the same in the complete line
# (dispatched=0, both lanes free, candidates parked for the next sweep) but dispatch_lane()
# runs `_pilot_pool_cap_full_for` BEFORE `_pilot_slow_spawn_deferred_for` (cap full → the
# QUEUED line + continue), and dispatch_one()'s own "spawn of <pool> for <bead> DEFERRED" sits
# in the ELSE of `live >= MAX`: a candidate only reaches a deferral AFTER its pool was read as
# having room. So in a deferral sweep a bead with no cap line IS positively "not held at the
# cap", and treating it as unmeasured did two harms: the alarm body claimed the cap was
# "neither confirmed nor ruled out" (it WAS ruled out), and the older "queued at the cap" line
# outranked the fresher measured negative (_process_store gives retained evidence priority),
# so a bead whose pool had room read as a capacity wait for up to PILOT_CAP_EVIDENCE_TTL_SEC.
# The Pilot's own comment says the same: a deferral "is not a full pool" and "the Step 5 stall
# streak must keep seeing it". (Only PILOT_POOL_CAP_PRECLAIM_SKIP=0 — a debug switch, not the
# live setting — turns the pre-claim cap probe off.) Likewise a pool TOP-UP deferral ("pool
# top-up spawn for <pool> (N) DEFERRED") defers a spawn and no candidate.
# Measured on the WHOLE real log, 2026-10-06 (351,187 lines — not just the fixtures, the
# ga-5d5se lesson): 5 lines contain "HALTED"; _PILOT_DISPATCH_HALT_RE matches 4 of them — both
# real halts, WARN + closing line each (07:11:42, 09:34:24) — and not the fifth, the ga-in9ebr
# WARN at 09:34:24 ("... the dispatch phase is HALTED ..."). Of 2046 completed (non-paused)
# sweeps 1064 are full walks and exactly 2 are non-walks because of a halt. The old
# deferral marker would have downgraded 23 further sweeps (83 DEFERRED lines) that were full
# walks; the 29 pool top-up DEFERRED lines match nothing here.
_PILOT_SWEEP_WALK_RE = re.compile(
    r"Pilot sweep complete: dispatched=(?P<dispatched>\d+) "
    r"\(small_slots=(?P<small>\d+) big_slots=(?P<big>\d+)")
_PILOT_LOOP_CUT_RE = re.compile(r"stopping (?:(?:small|big) )?loop")
# Anchored on the Pilot's own log tag + the ga-5je3zv prefix, NOT on the bare words: the Pilot
# also logs candidate TITLES ("[pilot-dispatcher]   [small] <id> P1 — <title>") and bead titles
# quote "ga-5je3zv: dispatch phase HALTED" verbatim, and the ga-in9ebr WARN says "the dispatch
# phase is HALTED" in another sentence — neither is a halt.
_PILOT_DISPATCH_HALT_RE = re.compile(
    r"\[pilot-dispatcher\] (?:WARN: )?ga-5je3zv: dispatch phase (?:was )?HALTED\b"
    r"(?:[^(]*\((?P<reason>[a-z0-9-]+)\))?")
# A sweep that STARTED and never logged its complete line (killed, crashed: measured
# 2026-09-20, 100 of 1059 starts in the real log, one of them leaving cap lines behind)
# walked an unknown part of its pool — the very case of this block. Without a start marker
# its lines would be merged into the NEXT sweep's block, and a later full walk would then
# inherit the aborted sweep's stale cap lines as if they were its own.
_PILOT_SWEEP_START_RE = re.compile(r"=== Pilot sweep start")

# ── test seams (monkeypatched in --selftest) ───────────────────────────────────
# These module-level callables let selftests redirect I/O without spawning subprocesses.
# None = use the real implementation; any callable = use that callable instead.
_bd_approved = None         # (rig_root) -> list[dict]|None; None return = query error
_bd_label_add = None        # (rig_root, bead_id, label) -> bool
_bd_label_remove = None     # (rig_root, bead_id, label) -> bool
_bd_comment = None          # (rig_root, bead_id, text) -> bool
_bd_assign = None           # (rig_root, bead_id, who) -> bool                        (ga-pa3c6h)
_bd_read_assignee = None    # (rig_root, bead_id) -> str|None; None = could not read   (ga-pa3c6h)
_gc_live_sessions = None    # () -> frozenset[str]|None; None = could not ask          (ga-pa3c6h)
_do_notify = None           # (msg, prio) -> None
_do_mail_mayor = None       # (subject, body) -> bool
_read_pilot_log_lines = None  # () -> list[str]
_bd_gate_markers = None     # () -> list[dict]|None; OPEN quality-gate-markers in the HQ store
_bd_blocked = None          # (rig_root) -> list[dict]|None; None return = query error
_bd_blocker_rows = None      # (rig_root, bead_id) -> list[dict]|None; the `dependencies` rows `bd show`
                            # expands (id/status/closed_at/dependency_type); None = could not read (ga-9lcp7m)
_bd_has_built_branch = None  # (bead_id) -> bool; True iff a delivery branch for the bead
                              # (the shared delivery-branch-patterns.sh list) exists (local or
                              # origin remote-tracking) anywhere
_bd_delivery_branch_prefixes = None  # () -> list[str]|None; ga-3ebneo — the shared prefix list;
                                      # None return = "could not read it"
_bd_branch_stranded = None  # (bead_id) -> (repo, ref, age_days)|None; ga-32u6s orphan-branch probe
_bd_relacoes_run = None     # (rig_root, args) -> (rc, stdout)|None; every bd call of the esteira-relacoes step
                            # (ga-btu250l) — list, show, label remove, close, comment
_bd_slice_run = None        # (rig_root, args) -> (rc, stdout)|None; every bd call of the
                            # slice-type step (ga-2xdj1x) — list, show, update, comment
_bd_expiry_run = None       # (rig_root, args) -> (rc, stdout)|None; every bd call of the expiry step (ga-n4iqmbp)
# _bd_gate_queue_markers/_read_gate_log_lines moved to gate_queue_backlog.py (ga-ahn3v) —
# selftest scenarios below stub them as gate_queue_backlog.<name>, not a local global.
_read_pilot_dispatchable_file = None  # () -> dict|None; parsed+freshness-checked
                                        # pilot-dispatchable.json (ga-tky97 test seam)
_pilot_dispatchable_reason_file = None  # () -> "absent"|"malformed"|"stale"|None
                                          # (ga-abfcdz test seam for the companion
                                          # classifier below, independent of the
                                          # _read_pilot_dispatchable_file seam above)
_read_pilot_sweep_pause_state_file = None  # () -> dict|None; parsed+freshness-checked
                                             # pilot-sweep-pause-state.json (ga-nq0jo test seam)
_read_gate_focus_file = None  # () -> {"active": bool, "depth": str}|None; the gate focus mode
                                # as _read_gate_focus() would answer it (ga-pfnfr5 test seam)
_read_token_pace_file = None   # () -> {"level": 0|1|2}|None; the token pace brake as _read_token_pace()
                                # would answer it (ga-nx5cqvk.5 test seam)
_read_disk_state_file = None  # () -> {"state": "ok"|"low", "free_mb": int, "floor_mb": int}|None; the
                                # free disk as _read_disk_state() would answer it (ga-4mxaa8 test seam)


# ── guarded subprocess ────────────────────────────────────────────────────────
def _sh(args, timeout=20):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except Exception:
        return None


def _log(msg):
    print("[arc] %s" % msg, flush=True)


# ── state persistence ─────────────────────────────────────────────────────────
def _load_state():
    try:
        with open(STATE_FILE) as f:
            d = json.load(f)
            if isinstance(d, dict):
                d.setdefault("routed", {})
                d.setdefault("alarmed", {})
                d.setdefault("first_seen_approved", {})
                d.setdefault("flagged", {})
                d.setdefault("reclaim_exhausted", {})
                d.setdefault("branch_stranded", {})
                d.setdefault("capacity_wait", {})
                d.setdefault("pause_cause", {})
                return d
    except Exception:
        pass
    return {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {},
            "reclaim_exhausted": {}, "branch_stranded": {}, "capacity_wait": {},
            "pause_cause": {}}


def _save_state(state):
    try:
        os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
        with open(STATE_FILE, "w") as f:
            json.dump(state, f)
    except Exception as e:
        _log("WARN: failed to save state: %r" % e)


def _prune_state(state, now):
    """Prune state entries older than 7 days to prevent unbounded growth.

    Pruning is conservative: a stale entry that survives at worst suppresses one
    cooldown re-trigger — not a safety issue. Better than unbounded memory growth.

    NOTE: "alarmed" entries are either a bare epoch float (legacy, pre-AC3) or a
    {"last": epoch, "count": N, "fp": ...} dict (AC3 escalating backoff) — pull
    the timestamp out of either shape rather than assuming a bare number.

    A malformed record must not take the cycle down (ga-zowwdz): this runs first in
    every run_cycle(), and main() only calls _save_state() AFTER run_cycle() returns —
    so an exception here leaves the bad record on disk and the job fails identically
    on every launchd tick, forever. Unreadable records are dropped WITH a warning,
    never silently; dropping one costs at most one early re-fire of that bead's
    cooldown, which is the same trade-off this function already documents above.
    """
    cutoff = now - 7 * 24 * 3600
    for key in ("routed", "alarmed", "first_seen_approved", "flagged", "reclaim_exhausted",
                "branch_stranded", "capacity_wait", "pause_cause"):
        bucket = state.get(key, {})
        if not isinstance(bucket, dict):
            _log("WARN: state[%r] is a %s, not a mapping — reset to empty" % (
                 key, type(bucket).__name__))
            state[key] = {}
            continue
        stale = []
        for bid, v in bucket.items():
            ts = v.get("last", 0.0) if isinstance(v, dict) else v
            if not isinstance(ts, (int, float)):
                # str/None/list would raise TypeError on the comparison below. Treat it
                # like a record with no timestamp at all — the .get() default above
                # already reads that as 0.0, i.e. expired.
                _log("WARN: state[%r][%r] has a non-numeric timestamp %.60r — dropped" % (
                     key, bid, ts))
                ts = 0.0
            if ts < cutoff:
                stale.append(bid)
        for bid in stale:
            del bucket[bid]
        if stale:
            _log("  pruned %d stale %s entries" % (len(stale), key))


# ── bd JSON parse ─────────────────────────────────────────────────────────────
def _parse_bd_json(raw, strict=False):
    """Parse bd --json output (array or {issues:[]} envelope). Returns [] on any failure.

    With strict=True, returns None instead of [] specifically when the payload could
    not be parsed as JSON at all (both the initial parse and the truncate-and-retry
    recovery failed) — callers that must not conflate "confirmed empty" with
    "unreadable" (root-class:error-vs-empty) should pass strict=True and treat a None
    return as unknown, not zero rows. strict=True does NOT change the empty-input or
    wrong-shape cases: empty/whitespace stdout and syntactically-valid-but-unexpected
    JSON (e.g. a bare number) both remain [] even in strict mode, since those ARE the
    command legitimately saying "nothing here" rather than a parse failure.
    """
    if not raw or not raw.strip():
        return []
    try:
        d = json.loads(raw)
    except json.JSONDecodeError as e:
        _log("WARN: _parse_bd_json: partial JSON at pos=%d — truncating; "
             "dropped beads stay story:approved (safe) but investigate bd output" % e.pos)
        try:
            d = json.loads(raw[:e.pos])
        except Exception:
            return None if strict else []
    except Exception:
        return None if strict else []
    if isinstance(d, list):
        return d
    if isinstance(d, dict):
        return d.get("issues") or d.get("beads") or d.get("items") or []
    return []


# ── bead field helpers ────────────────────────────────────────────────────────
def _get_labels(bead):
    """Normalize bead label field to a frozenset of strings."""
    raw = bead.get("labels") or bead.get("label") or []
    if isinstance(raw, list):
        return frozenset(str(l).strip() for l in raw if l)
    if isinstance(raw, str):
        return frozenset(x.strip() for x in raw.split(",") if x.strip())
    return frozenset()


def _has_prefix(labels, prefix):
    """True if any label equals prefix or starts with prefix + ':'."""
    for lab in labels:
        if lab == prefix or lab.startswith(prefix + ":"):
            return True
    return False


def _is_raro_fix(bead):
    """True iff `bead` is the fix of a rare finding that waits behind the features by design (ga-blns1af): a label that
    starts with "raro-de:" — the Pilot's own test for what it holds under the 1-in-4 cap (pilot-dispatcher.sh
    _pilot_raro_label_state: any(startswith("raro-de:"))) — AND priority 2, 3 or 4. The guard opens these at P3
    (quality-gate-guard.sh), so a P0/P1 one was raised by somebody who wants it now: if the cap holds it, that is news
    for the Mayor, and it keeps the strict grace like every P0/P1 (see STARVE_MIN_PRI2). Labels are read through
    _get_labels: a bead whose labels it cannot read has none, and a priority that is missing or is not the number 2, 3
    or 4 (the string "3" included) is not 2-4 — both land on "not raro", the alarm side, the safe direction for an
    exception that mutes."""
    return (any(lab.startswith("raro-de:") for lab in _get_labels(bead))
            and bead.get("priority") in (2, 3, 4))


def _is_epic(bead):
    """True iff bead.issue_type (or legacy .type) is 'epic' (ga-2yyez case 1).

    pilot-dispatcher.sh excludes issue_type=='epic' from dispatch BY DESIGN,
    in three places (its line-15 comment, its jq candidate filter, and
    --exclude-type epic on every candidate query) — an epic is a container
    for its own sliced children, never dispatched itself. This reconciler had
    NO concept of issue_type at all (grep 'issue_type|epic' on this file was
    0 hits): every suppression check here is LABEL-based, and issue_type is
    not a label, so an epic fell through every one of them and alarmed
    "dispatch path failing" against a Pilot that was correctly, permanently
    declining to dispatch it (wa-ielq6, 5 alarms/33h).

    Checks BOTH field names because different JSON producers surface one or
    the other — mirrors pilot-dispatcher.sh's own (.issue_type // .type)
    fallback; replicating only .issue_type would leave the same blind spot
    for whichever producer uses .type instead.
    """
    return (bead.get("issue_type") or bead.get("type") or "") == "epic"

# A decision (ga-rahls6k) is somebody's call to make, not a build: the Pilot, the pool probes and the pilot-missing-route
# watchdog all leave issue_type=decision out of "buildable". This is the probes' own expression,
# ((.issue_type // .type // "") | tostring | ascii_downcase) == "decision": jq's `//` falls through on null AND false
# (not on "" or 0), tostring never raises (a type that is not a string reads as "not a decision", never as an error),
# and ascii_downcase lowers only A-Z (str.lower() would also fold non-ASCII letters, e.g. a dotted capital I).
_DECISION_ASCII_LOWER = {c: c + 32 for c in range(ord("A"), ord("Z") + 1)}


def _is_decision(bead):
    """True iff the bead's type reads as "decision" the way the pool probes read it.

    Three states, none collapsed into another: a decision (True); a bead of another type, no type at all, or a type
    that is not a string (False: the bead is judged on its other fields, exactly as the probes do it).
    """
    kind = bead.get("issue_type")
    if kind is None or kind is False:
        kind = bead.get("type")
    if kind is None or kind is False:
        return False
    return isinstance(kind, str) and kind.translate(_DECISION_ASCII_LOWER) == "decision"



def _parse_reclaim_count(labels):
    """Extract pilot:reclaim-count:N from labels. Returns 0 if absent or invalid.

    Mirrors parse_reclaim_count() in inflight-reclaim-guard.py (that daemon owns
    stamping this label; no shared constants module exists between the two — see
    RECLAIM_CAP comment above).
    """
    for lab in labels:
        if lab.startswith("pilot:reclaim-count:"):
            try:
                return int(lab[len("pilot:reclaim-count:"):])
            except ValueError:
                pass
    return 0


# ── extra explicit non-buildable label prefixes (ga-an81u AC1) ───────────────
# Beyond the routing labels in _classify() and the flowing/gate/pilot checks in
# _process_store(), these prefixes are OTHER explicit non-buildable signals a
# human or another daemon wrote onto the bead — dependency blocks, delegation
# to a named crew, or a pool worker that already declined it. None of these
# ROUTE the bead (the safe-default/never-route rule in _classify() still
# holds) — they only suppress the STARVE ALARM, because they mean "the Pilot's
# generic dispatch path isn't the mechanism in play right now," which is
# exactly the condition the alarm exists to detect the absence of.
#
# Before this fix, NONE of these were recognized: a bead like wa-4e2m8 carrying
# blocked-on:wa-qfp58 + waiting-on:wa-qfp58 (an explicit, human-written
# dependency block) got mailed "This bead has NO explicit non-buildable
# signal" — false, 44 times, ~every 30min, burying real alerts (disk-floor
# CRITICAL) in the same inbox. next-action:<crew>-constroi means "ready, but
# THIS named crew builds it, not the generic pool" (see memory
# pilot-next-action-label-vetoes-own-dispatch) — the opposite of blocked, but
# still not something the Pilot's dispatch path should be blamed for.
#
# "blocked" (ga-yavyq AC1): a bare-prefix sibling of blocked-on: — a human writes
# blocked:<reason> (e.g. blocked:needs-pregao-deployed) to mean "explicitly
# blocked, here's why" without naming a specific bead id (the blocked-on:<id>
# shape doesn't fit when there's no single blocking bead). _has_prefix("blocked-on")
# does NOT match "blocked:needs-pregao-deployed" — different prefix string — so it
# fell through every check and alarmed falsely (wa-4uh2w, twice). Bare "blocked"/
# "story:blocked" (no colon-suffix) are unaffected: _classify() already intercepts
# those upstream as a ROUTE (story:approved -> story:blocked), so this prefix only
# ever matches the colon-namespaced form in practice.
_EXTRA_ALARM_SUPPRESS_PREFIXES = (
    ("blocked-on", "blocked-on:* (dependency block)"),
    ("blocked", "blocked:* (explicit block, reason given, no single blocking bead)"),
    ("waiting-on", "waiting-on:* (dependency block)"),
    ("depends-on", "depends-on:* (dependency block)"),
    ("next-action", "next-action:* (delegated to a named crew, not the generic pool)"),
    ("pool:refused", "pool:refused:* (a pool worker already declined this)"),
    # ga-6om6a: mirrors _filter_candidates' startswith("pilot:refused-reason:") —
    # inflight-reclaim-guard.py's _promote_refusal_labels() promotes pool:refused[:reason]
    # INTO this PERMANENT audit label once a bead survives past its first reclaim cycle
    # (ga-uvfs6), consuming the ephemeral pool:refused one. Without this clause such a
    # bead re-enters candidacy here exactly like a never-refused bead.
    ("pilot:refused-reason", "pilot:refused-reason:* (permanent refusal audit label, ga-uvfs6)"),
    # ga-eu2x (2026-07-30): an ENGINE-WINDOW bead is buildable in principle but by
    # DOCTRINE no pool worker may build it — the fix is a go:embed'd source edit +
    # `go build` + swap of the shared /opt/homebrew/bin/gc binary + town bounce,
    # which is Mayor/operator-coordinated (see the pool:refused:engine-rebuild-required
    # convention in the town-deltas doctrine fragment). The Mayor parks such a bead by
    # adding needs:engine-window + no-auto-dispatch and stripping ctx:ready/exec:auto.
    # Neither park label was in this table, so the parked bead kept matching "NONE of
    # this reconciler's known non-buildable signals" and alarmed as "dispatch path
    # failing" — blaming the Pilot for correctly declining to dispatch it. Same class
    # as the blocked:* miss above: a deliberate park read as a broken dispatch path.
    # This affects the whole engine-window class (ga-yxuab, ga-s2eri, ga-hssb1, …),
    # not just the bead that surfaced it, and would repeat every STARVE_MIN forever.
    ("needs:engine-window", "needs:engine-window (Mayor/operator-coordinated gc engine rebuild — no pool worker may build it)"),
    # ga-1mqdz/ga-rfpm9: the Pilot hard-honors BOTH spellings as a stop order, and
    # treats them as DIFFERENT labels (pilot-dispatcher.sh ~L2699/L2700). _has_prefix
    # is a PREFIX match, so the bare entry below does NOT cover the pilot: form --
    # "pilot:no-auto-dispatch".startswith("no-auto-dispatch") is False. Without this
    # line the reconciler alarms "dispatch failing" at a bead the Pilot is correctly
    # declining to dispatch (measured: wa-iaan0, 1088min, repeat alarm #2) -- exactly
    # the blame-the-Pilot class this tuple's own docstring warns about.
    ("pilot:no-auto-dispatch", "pilot:no-auto-dispatch (Mayor/human stop order; the Pilot hard-honors it, ga-1mqdz AC1)"),
    ("no-auto-dispatch", "no-auto-dispatch (explicitly parked out of automatic dispatch)"),
    # ga-qt0mj: pilot-dispatcher.sh's _filter_candidates has 4 TEXT-based vetoes
    # (engine-rebuild / DECISAO-title / "só o Athos decide" / 🚨 compliance-marker)
    # that scan title+description directly and never touch a label — deliberately,
    # because the equivalent label can be destroyed by the auto-refino --description
    # rewrite before this filter ever runs (see the veto's own comment, ga-fnnyy).
    # Before this entry, a bead vetoed purely by TEXT was invisible here too: this
    # reconciler alarmed "matched NONE of this reconciler's known non-buildable
    # signals" while blind to the real cause, which existed only in the Pilot's log
    # (ga-4oc2k, 70min/14 occurrences). pilot-dispatcher.sh now reconciles
    # pilot:text-veto:<pattern> onto the bead itself every sweep — added while the
    # text matches, REMOVED the moment it stops matching (see
    # _reconcile_text_veto_labels there) — so, unlike pilot:refused-reason above,
    # this signal tracks the CURRENT text, not a permanent audit trail. _has_prefix
    # matches the whole pilot:text-veto:* family from this one entry.
    ("pilot:text-veto", "pilot:text-veto:* (Pilot's prose-only dispatch veto currently matches this bead's title/description — see the label suffix for which pattern, ga-qt0mj)"),
    # ga-ulg9j (6th recurrence of this exact bug class — see ga-eu2x, ga-1mqdz/
    # ga-rfpm9, ga-it3e8, ga-qt0mj, wa-4uh2w above): this table is a HAND-mirror
    # of pilot-dispatcher.sh's static exact-match label vetoes in
    # _filter_candidates (~L2870-3002), and the two had drifted again — 5 of
    # the Pilot's vetoes were entirely absent here, so a bead carrying ONLY
    # one of them + story:approved matched none of this reconciler's known
    # non-buildable signals and alarmed "dispatch failing" forever, blaming
    # the Pilot for correctly declining to dispatch it (measured live:
    # framework:engine on ga-o99jf/ga-8j89i/ga-6rawu). See
    # _pilot_static_exact_veto_labels()/the "(ga-ulg9j)" selftest scenario
    # below for the guard that now catches the NEXT drift in --selftest
    # instead of waiting weeks for a real bead to false-alarm in production.
    ("engine-window:pending", "engine-window:pending (Phase-1 code fix done, Phase-2 deploy deliberately batched with sibling bugs, ga-2lqv)"),
    ("framework:engine", "framework:engine (manual human/dog-applied marker: needs a gascity engine rebuild, Mayor/operator-coordinated — no pool worker builds it, ga-vhyd)"),
    ("story:awaiting-external-merge", "story:awaiting-external-merge (fix already exists as an open PR against an external, non-rig repo awaiting human/upstream merge, ga-spux4)"),
    ("pinned", "pinned (permanent-reference/preservation note, never ordinary dispatchable work, ga-gzv7g)"),
    ("gt:message", "gt:message (self-continuity handoff/patrol note an agent leaves for itself across session cycling, ga-4yii8z)"),
    # ga-nf4x5: story:needs-approval is the Athos MERIT/legal sign-off gate —
    # semantically distinct from story:needs-human (an info-gap) but, like it,
    # a human decision gate no autonomous gate-fix/review loop can ever clear.
    # The bug that surfaced this table's other 5 gaps (ga-ulg9j) flagged this
    # one too but noted _classify() might already route it as a ROUTE (the
    # way it does story:blocked) — confirmed NOT the case (zero occurrences
    # of "needs-approval" anywhere in _classify()), so it needs the same
    # explicit suppression as the others or it false-alarms identically.
    ("story:needs-approval", "story:needs-approval (Athos MERIT/legal sign-off gate — human decision, not a code-quality gate, ga-nf4x5)"),
    # ga-ulg9j (found LIVE by the class-level guard this same fix adds, not
    # hand-derived from the bug report like the entries above it — proof the
    # guard earns its keep on day one): pilot-dispatcher.sh's static veto
    # block treats bare "on-device" as its OWN exact-match label, independent
    # of story:needs-device (two separate `or . == "..."` clauses,
    # ~L2941-2942). This reconciler's _classify() deliberately routes ONLY
    # story:needs-device — see this file's own header docstring: "needs-
    # device: label story:needs-device ONLY" — so bare "on-device" as a LABEL
    # (not the title/body keyword _keyword_flags() separately scans for,
    # which only emits a low-priority flag and never suppresses the alarm)
    # fell through every check and false-alarmed identically to the other
    # entries here. Suppressed here rather than added to _classify()'s route
    # table, since routing it would contradict the "ONLY story:needs-device"
    # contract this reconciler documents elsewhere as authoritative.
    ("on-device", "on-device (Pilot's static veto, bare-label form — distinct from the story:needs-device ROUTE this reconciler documents as the only routing trigger, ga-ulg9j)"),
)


# ── ga-d3b5yr: a bead PARKED for a person, and the labels the pool probes refuse ─────────────────────
# Measured 19/10 03:50Z (mail ga-wisp-urnyd2, "nota #12"): "Pilot pausado 25/28 sweeps — 2 beads
# esperando" named ga-hg8amk (needs-human-decision) and ga-x29cqt (blocked-reason:decision). Both sat in
# the Athos's queue with athos.acao filled; neither waited on the Pilot, and the pause behind the note
# (disk floor / RAM) had ended hours earlier. Neither label was known here: the table above matches
# blocked: and blocked-on: but not blocked-reason:*, and _has_prefix("needs-human") stops at ":", so it
# never reached the "-" family (needs-human-decision; needs-human-followup is a real label, ga-3lsy1).
#
# That is the 7th time this table trailed the dispatch path (ga-eu2x, ga-1mqdz, ga-it3e8, ga-qt0mj,
# wa-4uh2w, ga-ulg9j, now this one) — and by far more than 2 labels. Replayed end to end against
# pool-probe-vetoes.sh, the file every pool worker's probe takes its refusals from, 15 of the 32 labels
# it lists raised "dispatch failing" here (14 exact labels and the blocked-reason: family; the other 17
# were already caught by the table above, by _classify() or by a check in _process_store()). So two layers:
#   1. _EXTRA_ALARM_SUPPRESS_FAMILIES — the two parks that produced this bug, written down. They hold
#      even when layer 2 cannot be read, so the bead that raised the note stays quiet if
#      pool-probe-vetoes.sh is moved or broken. Matched by park_labels.is_labeled (the base itself, or a
#      ":"- or "-"-suffixed variant) — the rule bead_state.py and the other park readers already use.
#   2. _pool_probe_vetoes() — every label ANY pool probe refuses, READ from pool-probe-vetoes.sh
#      instead of copied a 7th time, so the next veto added there needs no edit here (the class guard in
#      test_approved_state_reconciler.py fails if it ever does).
# Layer 2 is the UNION of the pools (pool_veto_cfg any): a label only ONE pool refuses (blocked-reason:
# is dog-only, delivery:pending-restart wa-only) also silences the alarm for a bead routed to the other
# pool. Accepted: that touches only a bead carrying such a label AND routed to the pool that does not
# refuse it, and every bead without one still alarms, so a failing dispatch path is still reported.
_EXTRA_ALARM_SUPPRESS_FAMILIES = (
    (park_labels.NEEDS_HUMAN_BARE_LABEL,
     "needs-human[-*] (a person decides — the Pilot vetoes startswith(\"needs-human\") and both pool probes refuse "
     "needs-human and needs-human-decision: parked, not starving, ga-d3b5yr)"),
    ("blocked-reason",
     "blocked-reason:* (parked on a blocker or a decision someone else owns — blocked-reason:decision is the Athos's "
     "queue marker, and the dog probe refuses the prefix: parked, not starving, ga-d3b5yr)"),
)

_POOL_PROBE_VETOES = None  # memo for this process (one-shot per launchd tick): (exact, prefixes); None = not read yet
_POOL_PROBE_VETOES_WARNED = False  # the "list unusable" line below is logged once per process
_POOL_VETO_VARS = ("POOL_VETO_EXACT_DOG", "POOL_VETO_EXACT_WA", "POOL_VETO_PREFIX_DOG", "POOL_VETO_PREFIX_WA")
_POOL_VETO_LABEL_RE = re.compile(r"[a-z0-9][a-z0-9._:-]+")  # what a label token looks like; '' or ' ' would match anything
_POOL_VETO_MIN_EXACT = 10   # the file lists 26 exact labels and 6 prefixes (ga-d3b5yr); far fewer means a half-parsed list
_POOL_VETO_MIN_PREFIX = 3


def _pool_probe_vetoes_path():
    """scripts/pool-probe-vetoes.sh beside the LIVE pilot-dispatcher.sh — the same sibling the Pilot sources
    it from (its _GC_PPV_SIBLING), so this reader cannot answer from a different copy than the one that gates
    dispatch."""
    return os.path.join(os.path.dirname(_pilot_dispatcher_sh_path()), "scripts", "pool-probe-vetoes.sh")


def _pool_probe_vetoes_unusable(why):
    """Log (once per process) that the probes' veto list cannot be used, and answer None ("could not tell").
    The answer stays fail-open — a label that lives only in the list alarms again, as before ga-d3b5yr — but
    not quiet: without this line the only visible symptom would be those alarms, with nothing pointing at why."""
    global _POOL_PROBE_VETOES_WARNED
    if not _POOL_PROBE_VETOES_WARNED:
        _POOL_PROBE_VETOES_WARNED = True
        _log("WARN ga-d3b5yr: the pool probes' veto list (%s) is unusable: %s — every label that lives only in "
             "it alarms 'dispatch failing' again until it is restored (needs-human[-*] and blocked-reason:* "
             "still hold)" % (_pool_probe_vetoes_path(), why))
    return None


def _pool_probe_vetoes():
    """(exact, prefixes) the pool probes refuse — the UNION of the dog and wa lists in pool-probe-vetoes.sh,
    exactly what its pool_veto_cfg any prints — or None when the file cannot be read. Three states, never two:
    a missing, renamed, truncated or corrupt file is "could not tell" (logged once, see
    _pool_probe_vetoes_unusable), never an empty list that would read as "nothing is refused".

    The file is bash, sourced by its other consumers; this reader parses its four JSON assignments instead of
    running bash and jq, so the daemon needs neither. A format it does not recognise ends as None."""
    global _POOL_PROBE_VETOES
    if _POOL_PROBE_VETOES is not None:
        return _POOL_PROBE_VETOES
    try:
        with open(_pool_probe_vetoes_path(), encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, ValueError) as exc:   # ValueError: bytes that are not UTF-8 text
        return _pool_probe_vetoes_unusable("cannot read it (%s)" % type(exc).__name__)
    lists = {}
    for var in _POOL_VETO_VARS:
        found = re.findall(r"^%s='([^'\n]*)'[ \t]*$" % var, text, re.MULTILINE)
        if len(found) != 1:   # bash would let the LAST assignment win; two of them are ambiguous, not a guess
            return _pool_probe_vetoes_unusable("%s='[...]' is assigned %d times, expected once" % (var, len(found)))
        try:
            items = json.loads(found[0])
        except ValueError:
            return _pool_probe_vetoes_unusable("%s is not JSON" % var)
        if not (isinstance(items, list) and items
                and all(isinstance(x, str) and _POOL_VETO_LABEL_RE.fullmatch(x) for x in items)):
            return _pool_probe_vetoes_unusable("%s is not a non-empty list of label strings" % var)
        lists[var] = items
    exact = frozenset(lists["POOL_VETO_EXACT_DOG"]) | frozenset(lists["POOL_VETO_EXACT_WA"])
    prefixes = tuple(sorted(set(lists["POOL_VETO_PREFIX_DOG"]) | set(lists["POOL_VETO_PREFIX_WA"])))
    if len(exact) < _POOL_VETO_MIN_EXACT or len(prefixes) < _POOL_VETO_MIN_PREFIX:
        return _pool_probe_vetoes_unusable(
            "only %d exact label(s) and %d prefix(es) — far fewer than the file holds" % (len(exact), len(prefixes)))
    # Every bead this reconciler alarms on carries story:approved. A list that refuses it (or a prefix of it)
    # would silence EVERY alarm, which no probe list means to do: corrupt, not a veto.
    if "story:approved" in exact or any("story:approved".startswith(p) for p in prefixes):
        return _pool_probe_vetoes_unusable(
            "it refuses story:approved, which every bead this check sees carries — that would mute every alarm")
    _POOL_PROBE_VETOES = (exact, prefixes)
    return _POOL_PROBE_VETOES


def _extra_alarm_suppress_reason(labels):
    """Return a human-readable reason if `labels` carries an explicit non-buildable signal, else None: a prefix
    in _EXTRA_ALARM_SUPPRESS_PREFIXES, a family in _EXTRA_ALARM_SUPPRESS_FAMILIES, or (ga-d3b5yr) a label the
    pool probes refuse, read from pool-probe-vetoes.sh. When that file cannot be read the third kind simply
    does not apply and the answer is None, so a label that lives only there alarms again."""
    for prefix, reason in _EXTRA_ALARM_SUPPRESS_PREFIXES:
        if _has_prefix(labels, prefix):
            return reason
    for base, reason in _EXTRA_ALARM_SUPPRESS_FAMILIES:
        if park_labels.is_labeled(labels, base):
            return reason
    vetoes = _pool_probe_vetoes()
    if vetoes is not None:
        exact, prefixes = vetoes
        for lab in sorted(labels):
            if lab in exact:
                rule = "exact label"
            else:
                hit = next((p for p in prefixes if lab.startswith(p)), None)
                if hit is None:
                    continue
                rule = "prefix %s" % hit
            return ("%s (%s in pool-probe-vetoes.sh: at least one pool probe refuses it, so it is counted as parked, "
                    "not starving — the list is the union of the pools, so this also holds for a bead routed to a pool "
                    "that does not refuse it, ga-d3b5yr)" % (lab, rule))
    return None


def _pilot_dispatcher_sh_path():
    """Live path to pilot-dispatcher.sh. Prefers asking launchd what
    com.gascity.pilot actually execs — never trust a path written in a doc or
    comment; stale copies exist under ~/gt/packs/ and inside per-bead
    worktrees (see the town CLAUDE.md 'three things named gascity' warning).
    Falls back to the $GC_CITY_PATH-anchored path (same CITY constant this
    file already trusts for PILOT_LOG etc.) if launchd is unreachable — e.g.
    this selftest running outside the city's own launchd session. There is no
    compiled artifact here to drift from the source: bash reads this exact
    file directly on every sweep, so the fallback is not a lie, just a second
    way to name the same file.
    """
    try:
        out = subprocess.run(
            ["launchctl", "print", "gui/%d/com.gascity.pilot" % os.getuid()],
            capture_output=True, text=True, timeout=5)
        if out.returncode == 0:
            m = re.search(r"^\s*(\S*/pilot-dispatcher\.sh)\s*$", out.stdout, re.MULTILINE)
            if m:
                return m.group(1)
    except Exception:
        pass
    return os.path.join(CITY, "packs/town-deltas/assets/pilot-dispatcher.sh")


def _pilot_static_exact_veto_labels():
    """Parse Pilot's static EXACT-MATCH label vetoes straight out of the live
    pilot-dispatcher.sh instead of hand-copying a second list — this table's
    own history is 6 rounds of exactly that hand-copy drifting silently (see
    the ga-ulg9j comment block above _EXTRA_ALARM_SUPPRESS_PREFIXES's last
    entries). Anchored on the unique block that actually gates dispatch in
    _filter_candidates (~L2870-3002 as of ga-ulg9j): 'and ((.labels // []) |
    map(select(' ... ')) | length) == 0' — NOT the cosmetic 'blocking-label:'
    trace mirror further down in that file, which its own comments already
    flag as separately, manually kept in sync (same-class risk, out of scope
    here).

    Returns (labels_set, None) on success, or (None, reason) if the anchor
    can't be found/read. Deliberately NEVER returns (empty_set, None): a
    block that moved or got reworded must fail LOUD, not silently validate
    every bead against zero known vetoes — the exact "error and empty must
    not collapse to the same result" failure mode this whole bug is an
    instance of, just one level up (a guard that can silently see nothing is
    the same defect as a table that silently knows nothing).

    Excludes the startswith(...) prefix clauses in the same block
    (gate:needs-human*, needs-human*, pool:refused*, pilot:refused-reason:*)
    on purpose — those are prefix FAMILIES already covered by
    _EXTRA_ALARM_SUPPRESS_PREFIXES/_classify()'s own prefix-based checks, and
    a straight label-set membership test cannot validate a startswith rule
    anyway.
    """
    path = _pilot_dispatcher_sh_path()
    try:
        with open(path, "r", encoding="utf-8") as fh:
            text = fh.read()
    except OSError as exc:
        return None, "cannot read pilot-dispatcher.sh at %s: %s" % (path, exc)
    m = re.search(
        r"and \(\(\.labels // \[\]\) \| map\(select\((.*?)\)\) \| length\) == 0",
        text, re.DOTALL)
    if not m:
        return None, (
            "anchor 'and ((.labels // []) | map(select( ... )) | length) == "
            "0' not found in %s — _filter_candidates' veto block moved or "
            "was reworded; update _pilot_static_exact_veto_labels()'s regex "
            "to match its new shape" % path)
    exact = set(re.findall(r'\. == "([^"]+)"', m.group(1)))
    if len(exact) < 12:
        return None, (
            "only matched %d label(s) (%r) inside the anchored block — "
            "expected >=12 (12 known as of ga-ulg9j); the regex likely "
            "stopped at the wrong ')) | length) == 0' occurrence" % (
                len(exact), sorted(exact)))
    return exact, None


def _bead_text(bead):
    """Combined searchable text from title + body/AC."""
    title = bead.get("title") or bead.get("name") or ""
    body = (bead.get("body") or bead.get("description") or
            bead.get("ac") or bead.get("acceptance_criteria") or "")
    return title + " " + body


def _bead_age_min(bead, now):
    """Minutes since the bead was last updated (proxy for story:approved age)."""
    raw = (bead.get("updated_at") or bead.get("updated") or
           bead.get("created_at") or bead.get("created") or "")
    if not raw:
        return 0.0
    for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%d %H:%M:%S"):
        try:
            epoch = time.mktime(time.strptime(raw[:19], fmt))
            return max(0.0, (now - epoch) / 60.0)
        except Exception:
            pass
    return 0.0


# ── classification — explicit LABELS only, no keyword routing ────────────────
def _classify(bead):
    """Return (route_to, signal) or (None, None) if NO explicit label-based signal.

    route_to: one of 'needs-device', 'needs-human', 'blocked', 'post-build', or None.
    signal: human-readable string naming the exact signal that triggered the route.

    §4 HARD RAIL: ONLY explicit LABELS trigger routing. Keywords in title/body are NOT
    sufficient — they appear in buildable code beads (e.g., "Consolidar painel warming
    (/aquecimento)" is a frontend dashboard, not an on-device bead — wa-yez60 regression).
    Keyword detection is handled separately by _keyword_flags() for FLAG EMISSION ONLY.
    """
    labels = _get_labels(bead)

    # ga-hzt8s: label spellings below are sourced from park_labels.py (shared
    # with imparavel-check.py + throughput-stall-watchdog.py) so this routing
    # table can't drift from the other two park-label consumers. The BUCKET
    # SHAPE (routing to a target state) stays local — painel's _travada_reason
    # and imparavel's classify_bead each have their own, not unified here.

    # 0. delivery-retry-in-flight (ga-kyvpk): gate:passed + delivery:failed,
    # and no terminal-ish signal (story:done / blocked / needs-human) yet —
    # story-delivery.sh's own Step 1 re-picks a delivery:failed bead every
    # cycle on its own (a non-terminal, retry-until-fixed state by design,
    # per its own commentary — "delivery:failed is re-picked every cycle
    # until fixed") AS LONG AS story:approved stays on the bead (Step 1's
    # selection query requires story:approved AND gate:passed together).
    # This reconciler was stripping story:approved purely because
    # gate:passed was present, with no compensating label at all, silently
    # defeating that retry (confirmed live on wa-vl6m8) — the same class of
    # gap ga-iwv0 already closed for delivery:deploy-pending in
    # story-delivery.sh itself. Leave the bead untouched here (no route at
    # all) so Step 1 keeps retrying; fall through to the normal post-build
    # handling below once something else has actually parked or finished
    # the bead.
    #
    # ga-2kaan2: delivery:pending-vm is the same kind of state — story-delivery
    # HOLDS a story whose merge touches the voicebot while the dialer VM still runs
    # old code, leaving story:approved + gate:passed on and re-asking the VM every
    # cycle until it is em dia. Stripping story:approved here would end that
    # re-asking for good, so it gets the same carve-out (and the same
    # already_parked escape hatch below).
    if (("delivery:failed" in labels or "delivery:pending-vm" in labels)
            and _has_prefix(labels, park_labels.GATE_PASSED_LABEL)):
        already_parked = (
            "story:done" in labels
            or any(lab in labels for lab in park_labels.BLOCKED_LABELS)
            or park_labels.NEEDS_HUMAN_LABEL in labels
            or park_labels.NEEDS_HUMAN_BARE_LABEL in labels
            or any(lab.startswith(park_labels.GATE_NEEDS_HUMAN_PREFIX) for lab in labels)
        )
        if not already_parked:
            return None, None

    # 1. post-build: gate:passed — the bead already built; delivery owns next state.
    if _has_prefix(labels, park_labels.GATE_PASSED_LABEL):
        for lab in labels:
            if lab == park_labels.GATE_PASSED_LABEL or lab.startswith(park_labels.GATE_PASSED_LABEL + ":"):
                return "post-build", "label %s" % lab
        return "post-build", "gate:passed label present"

    # 2. needs-device: LABEL ONLY.
    if park_labels.NEEDS_DEVICE_LABEL in labels:
        return "needs-device", "label %s" % park_labels.NEEDS_DEVICE_LABEL

    # 3. needs-human: gate:needs-human* (prefix), story:needs-human, or the
    # BARE "needs-human" LABEL — ga-m0ksy: bare was missing here despite
    # being an established, near-equally-common spelling (measured across
    # 3 stores: 10 gate:needs-human, 9 bare needs-human, 6/5 gate:needs-
    # human:technical/:refused, 4 story:needs-human — bare is roughly half
    # the city's actual usage of this signal, not an outlier). A bead
    # correctly parked on human decision with the bare spelling (e.g.
    # wa-41fry, a P0 waiting on an owner-key-exposure decision) was
    # therefore treated as unrouted-and-starving and alarmed every cycle
    # indefinitely. Fixing the reader's incomplete label set, not the 9
    # writers using an already-legitimate spelling (see park_labels.py's
    # NEEDS_HUMAN_BARE_LABEL docstring for why that's the right direction).
    if park_labels.NEEDS_HUMAN_LABEL in labels:
        return "needs-human", "label %s" % park_labels.NEEDS_HUMAN_LABEL
    if park_labels.NEEDS_HUMAN_BARE_LABEL in labels:
        return "needs-human", "label %s" % park_labels.NEEDS_HUMAN_BARE_LABEL
    for lab in labels:
        if lab.startswith(park_labels.GATE_NEEDS_HUMAN_PREFIX):
            return "needs-human", "label %s" % lab

    # 4. blocked: LABEL ONLY (blocked or story:blocked).
    for lab in park_labels.BLOCKED_LABELS:
        if lab in labels:
            return "blocked", "label %s" % lab

    # No explicit label signal → caller assumes buildable (SAFE DEFAULT).
    # Keywords are checked by _keyword_flags() for low-priority flag emission only.
    return None, None


def _keyword_flags(bead):
    """Detect on-device/blocked KEYWORDS in bead text — for FLAG EMISSION ONLY.

    Returns list of (category, keyword_match) tuples.
    NEVER used for routing. Used to emit a low-priority human-review flag when a bead
    has keyword signals but no explicit routing label, so a human/refino can confirm
    and add the real label before the reconciler acts.
    """
    text = _bead_text(bead)
    flags = []
    for pat in _ONDEVICE_PATS:
        m = pat.search(text)
        if m:
            flags.append(("on-device", m.group(0)))
            break  # one flag per category is sufficient
    for pat in _BLOCKED_PATS:
        m = pat.search(text)
        if m:
            flags.append(("blocked", m.group(0)))
            break
    return flags


# ── pilot liveness ────────────────────────────────────────────────────────────
def _ts_epoch(line):
    """Parse a [YYYY-MM-DD HH:MM:SS] timestamp from a log line; returns epoch or None."""
    m = _TS_RE.search(line)
    if not m:
        return None
    try:
        return time.mktime(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S"))
    except Exception:
        return None


def _tail(path, n):
    try:
        with open(path, errors="replace") as f:
            return f.readlines()[-n:]
    except Exception:
        return []


# ga-iis05u: how many lines BEFORE the LOG_TAIL window the cap-evidence reader may reach back to
# find the start line of the sweep the window begins inside. A sweep logs a line per candidate
# it walks (a P0/P1 the pool probe refused once made the Pilot cede 157 P2+ beads to it for ~9h,
# a cession line each per sweep: ga-qmfm8r), so a sweep can outgrow LOG_TAIL; past this bound the
# reading is declared cut instead of growing without limit.
_CAP_WINDOW_GROW_MAX = 60000


def _tail_whole_sweep(path, n):
    """(lines, cut): the last `n` lines of the Pilot log, GROWN backwards to the
    "=== Pilot sweep start" line of the sweep the window begins inside (ga-iis05u).

    Why: _pilot_cap_evidence reads the log as "start ... cap lines ... complete" blocks, and the
    Pilot logs a bead's cession line in WALK order, so the bead at the FRONT of the queue owns
    the first line of its sweep: the first one a plain readlines()[-n:] drops when the sweep is
    longer than the window. The complete line still arrives, the verdict reads "walked every
    candidate", and the bead whose line was cut reads as positively "not held at the cap": a
    starving alarm for a P2 the Pilot ceded on purpose. That is the shape of the 5 mails about
    wa-vp3yqi (P2, 525 min); that THIS window cut is what happened on 16/10 is not measured (it
    needs the live pilot-dispatcher.log), only reproduced in --selftest. "Its line is out of
    view" is not "it was not there".

    cut is True iff the reading STILL begins inside a sweep whose start it does not hold (no start
    line within _CAP_WINDOW_GROW_MAX lines back, or the log was rotated mid-sweep): the caller must
    not take that first completed sweep as proof of a full walk. A reading of the whole file, or one
    that begins at a start line, is never cut. Unreadable file -> ([], False): no lines is already
    the caller's "cannot tell".
    """
    # vazio → ([], False); falhou/ilegível → ([], False): both reach the caller as "no lines" = cannot tell
    try:
        with open(path, errors="replace") as f:
            everything = f.readlines()
    except Exception:
        return [], False
    first = len(everything) - n if len(everything) > n else 0
    if first == 0:
        return everything, False          # the window IS the file: nothing was cut off
    for line in everything[first:]:
        if _PILOT_SWEEP_START_RE.search(line):
            return everything[first:], False    # begins at a sweep boundary
        if _PILOT_SWEEP_RE.search(line):
            break                               # a COMPLETE before any START: begins inside a sweep
    else:
        return everything[first:], False        # no sweep marker at all: no completed sweep to judge
    stop = first - _CAP_WINDOW_GROW_MAX if first > _CAP_WINDOW_GROW_MAX else 0
    i = first - 1
    while i >= stop:
        if _PILOT_SWEEP_START_RE.search(everything[i]):
            return everything[i:], False
        i -= 1
    return everything[first:], True


def _is_pilot_alive(now):
    """True iff the Pilot logged a sweep-complete within PILOT_ALIVE_WINDOW_MIN.

    Fail-open: if the log is unreadable, returns False (assume pilot dead → no alarm).
    This is the SAFE direction: we never false-alarm when the pilot is merely unreachable.
    Test seam: _read_pilot_log_lines() substitutes the real tail.
    """
    if _read_pilot_log_lines is not None:
        lines = _read_pilot_log_lines()
    else:
        lines = _tail(PILOT_LOG, LOG_TAIL)

    if not lines:
        return False   # fail-open: can't read log → assume dead → no alarm

    window_sec = PILOT_ALIVE_WINDOW_MIN * 60
    for line in reversed(lines):
        if _PILOT_SWEEP_RE.search(line):
            epoch = _ts_epoch(line)
            if epoch is not None and (now - epoch) <= window_sec:
                return True
    return False


def _pilot_sweep_pause_history(now, age_min, node_bead=False):
    """Count how many of the Pilot's logged sweep-completions, within this bead's
    own wait window (min(age_min, PILOT_SWEEP_HISTORY_MAX_WINDOW_MIN) minutes back
    from `now`), were a deliberate whole-sweep pause/yield (quota-limited/ram-
    pressure/quiet-hours/cross-stage-yield — the same 4 reasons
    _pilot_sweep_pause_suppress_reason() already treats as suppression-worthy for
    the LATEST sweep, ga-nq0jo; see _PILOT_SWEEP_PAUSED_RE).

    Returns (paused_n, total_m), or (None, None) if unmeasurable — log missing/
    unreadable, OR the read tail doesn't itself reach back the full window
    (mirrors _gate_queue_throughput()'s oldest-timestamp completeness check: an
    undercounted read must never silently report a falsely-low paused fraction —
    root-class:error-vs-empty, same discipline as every sibling measurement in
    this file).

    ga-tma6wc: this is a HISTORY/CONTEXT signal, not a suppression — unlike
    _pilot_sweep_pause_suppress_reason() (latest sweep only, can fully suppress
    the alarm before it ever fires), this looks back across the bead's WHOLE wait
    and is only ever used to ANNOTATE an alarm that is firing anyway. Two real
    alarms (wa-1ccdz age=301min, ga-il5hs age=2954min, both 2026-08-21) each fired
    for a legitimate CURRENT reason — by the time they fired, the suppress-reason
    check had already correctly stopped applying (the pause had cleared, the
    queue-position explanation was exhausted too — verified in
    .gc/logs/approved-state-reconciler.out: both beads logged correct sweep-pause
    "no alarm" suppressions for over an hour earlier in the same wait) — but a
    human reading either alarm in isolation had no way to see that a large chunk
    of that SAME elapsed age was, in fact, RAM-pressure pause time already caught
    correctly by earlier cycles. Reading "dispatch path failing" against the
    bead's full age as if it were 100% unexplained overstates the problem.
    """
    paused, total, _by_reason, _reading = _pilot_sweep_pause_detail(now, age_min, node_bead)
    return paused, total


def _pilot_sweep_pause_detail(now, age_min, node_bead=False):
    """_pilot_sweep_pause_history() plus what the alarm text needs (ga-oa0fe1): (paused, total,
    {reason: n}, reading) — `reading` is (free_mb, floor_mb) of the newest disk-floor sweep that
    logged one, or None. (None, None, None, None) when unmeasurable, for the same reasons."""
    records = _pilot_sweep_pause_read()
    if records is None:
        return None, None, None, None
    paused, total, by_reason = _pilot_sweep_pause_window(records, now, age_min, node_bead)
    return paused, total, by_reason, records[2]


def _pilot_sweep_pause_read():
    """Read the Pilot log ONCE and reduce it to (oldest_epoch, sweeps, reading) — `oldest_epoch` is
    the oldest timestamp on ANY line (the completeness check needs the tail's own reach, not just
    the sweep lines'), `sweeps` is [(epoch, pause_reason_or_None)] for every datable sweep-
    complete line (a disk-floor NODE-ONLY pass is a pause too, ga-oa0fe1), `reading` the newest
    disk reading of a disk-floor sweep or None. None if the log is missing/unreadable/empty.

    Split out of _pilot_sweep_pause_history (ga-5bzrzu) so one cycle can answer the window
    question for MANY beads from one read of a ~20000-line tail, instead of re-scanning it per
    bead; _pilot_sweep_pause_window() below holds the window semantics, in one place."""
    if _read_pilot_log_lines is not None:
        lines = _read_pilot_log_lines()   # test seam (shared with _is_pilot_alive)
    else:
        lines = _tail(PILOT_LOG, PILOT_SWEEP_HISTORY_TAIL)
    if not lines:
        return None
    oldest_epoch = None
    sweeps = []
    reading = None          # (free_mb, floor_mb) of the newest sweep that paused for the disk and logged the numbers
    node_only = False       # the sweep being read logged "Disk floor: passada só-nó" (ga-oa0fe1)
    sweep_reading = None    # the disk reading that same sweep logged
    for line in lines:
        epoch = _ts_epoch(line)
        if epoch is None:
            continue
        if oldest_epoch is None or epoch < oldest_epoch:
            oldest_epoch = epoch
        if _PILOT_SWEEP_START_RE.search(line):
            # A sweep that started and never completed leaves its flags behind: they must not turn the NEXT one into a pause.
            node_only, sweep_reading = False, None
            continue
        m_read = _PILOT_DISK_READING_RE.search(line)
        if m_read:
            sweep_reading = (int(m_read.group(1)), int(m_read.group(2)))
            continue
        if _PILOT_NODE_ONLY_RE.search(line):
            node_only = True
            continue
        if not _PILOT_SWEEP_RE.search(line):
            continue
        if _PILOT_SWEEP_PAUSED_RE.search(line):
            reason = _pilot_pause_reason(line)
        elif node_only:
            reason = _NODE_ONLY_PAUSE_REASON
        else:
            reason = None
        if reason in _DISK_PAUSE_REASONS and sweep_reading is not None:
            reading = sweep_reading
        sweeps.append((epoch, reason))
        node_only, sweep_reading = False, None
    return oldest_epoch, sweeps, reading


def _is_node_bead(labels):
    """True iff the bead carries the label that sends it to the Hetzner node (node:ok, the opt-in
    pilot-dispatcher.sh's node-only pass reads for a WA bead). The mini's disk floor does not explain
    ITS wait, so the node-only sweeps are not counted for it (ga-oa0fe1). Everything else — no label,
    labels that could not be read — is not the node's: that is the direction the pause note already took."""
    return "node:ok" in (labels or ())


def _pilot_sweep_pause_window(records, now, age_min, node_bead=False):
    """(paused, total, {reason: n}) over the sweeps inside this bead's wait window
    (min(age_min, PILOT_SWEEP_HISTORY_MAX_WINDOW_MIN) minutes back from `now`), or
    (None, None, None) if unmeasurable — the tail does not reach back the whole window, or no
    sweep falls inside it (see _pilot_sweep_pause_history for why those are NOT zero).
    node_bead (ga-oa0fe1): the bead is the node's own — a node-only sweep is a normal sweep for it."""
    oldest_epoch, sweeps, _reading = records
    cutoff = now - min(age_min, PILOT_SWEEP_HISTORY_MAX_WINDOW_MIN) * 60
    if oldest_epoch is None or oldest_epoch > cutoff:
        return None, None, None   # tail doesn't reach back the full window — unmeasurable
    total = paused = 0
    by_reason = {}
    for epoch, reason in sweeps:
        if epoch < cutoff:
            continue
        total += 1
        if node_bead and reason == _NODE_ONLY_PAUSE_REASON:
            reason = None
        if reason is not None:
            paused += 1
            by_reason[reason] = by_reason.get(reason, 0) + 1
    if total == 0:
        return None, None, None
    return paused, total, by_reason


# What a whole-sweep pause says about itself, right after "dispatched=0 (" — the 5 real shapes
# are logged by pilot-dispatcher.sh next to each _pilot_write_sweep_pause_state(1, ...) call
# ("paused: pressão de RAM <level>", "paused: cota 5h limitada, resets ...", "paused: drain
# window", "paused: quiet hours", "deferred: cross-stage gate-congested + resource-contended").
_PILOT_PAUSE_TEXT_RE = re.compile(r"dispatched=0 \((?:paused|deferred): ([^)]*)")
_PILOT_PAUSE_REASONS = (
    ("pressão de RAM", re.compile(r"\bram\b", re.I)),
    ("cota 5h", re.compile(r"\b(?:cota|quota)\b", re.I)),
    ("quiet hours", re.compile(r"quiet[ -]hours", re.I)),
    ("drain window", re.compile(r"drain[ -]window", re.I)),
    ("yield cross-stage", re.compile(r"cross-stage", re.I)),
)


def _pilot_pause_reason(line):
    """Short, STABLE name for why a paused/deferred sweep-complete line paused. The RAM level
    (EMERGENCY/WARN) and the quota reset time are deliberately dropped — they flip from sweep
    to sweep and are not a different reason. A reason this table does not know keeps its own
    (truncated) text rather than being filed under a known one."""
    m = _PILOT_PAUSE_TEXT_RE.search(line)
    if not m:
        return "motivo não lido"
    text = m.group(1).strip()
    for name, rx in _PILOT_PAUSE_REASONS:
        if rx.search(text):
            return name
    return text[:40] or "motivo não lido"


def _disk_wait(by_reason, reading):
    """(n, text) for the mini's disk (ga-oa0fe1): n = paused sweeps of the window that were the disk
    floor (the full pause or the node-only pass), text = 'esperando o disco do mini: X MB < Y MB' —
    or (0, None) when none. No reading in the log is SAID, never filled in with a number."""
    n = sum((by_reason or {}).get(r, 0) for r in _DISK_PAUSE_REASONS)
    if n <= 0:
        return 0, None
    if reading is None:
        return n, "esperando o disco do mini (leitura do disco indisponível no pilot-dispatcher.log)"
    return n, "esperando o disco do mini: %d MB < %d MB" % reading


def _pilot_sweep_pause_body_line(paused, total, by_reason=None, reading=None):
    """Format a 'Pilot pausado em N dos últimos M sweeps' context line for the
    starving alarm's body (ga-tma6wc) — mirrors _gate_queue_body_line()'s
    convention (gate_queue_backlog.py) of ALWAYS rendering something, NEVER
    silently omitting a dimension the alarm checked, even when the measurement
    itself failed or came back a clean zero. by_reason/reading (ga-oa0fe1) add
    the mini's disk when some of those sweeps were the disk floor."""
    if paused is None or total is None:
        return ("Pilot sweep-pause history: NÃO MEDIDO (pilot-dispatcher.log "
                "indisponível, ou o tail lido não cobre toda a janela de espera "
                "deste bead) — não é possível dizer quanto do atraso acima é "
                "pausa deliberada do Pilot.")
    if paused == 0:
        return ("Pilot sweep-pause history: 0 dos últimos %d sweeps logados "
                "durante a espera deste bead foram pausados deliberadamente — o "
                "atraso acima não é explicado por pausa do Pilot." % total)
    line = ("Pilot sweep-pause history: %d dos últimos %d sweeps logados durante "
            "a espera deste bead foram pausados deliberadamente (RAM pressure, "
            "cota 5h, quiet-hours, disk floor ou cross-stage-yield — ver pilot-dispatcher.log) "
            "— parte do atraso acima é despacho pausado de propósito, não "
            "necessariamente falha de despacho." % (paused, total))
    disk_n, disk_text = _disk_wait(by_reason, reading)
    if disk_text:
        line += (" %d desses foram o disk floor (a passada só-nó conta: o mini abaixo do piso não recebe "
                 "despacho por desenho, só o que vai ao nó anda) — %s." % (disk_n, disk_text))
    return line


def _pilot_still_held_reason(labels, now):
    """Suppress reason if pilot-dispatcher.sh's _filter_candidates would currently
    treat this bead as held, else None.

    ga-6om6a ROOT CAUSE: this reconciler re-derives "is this buildable" from its
    own hand-maintained label list, which DRIFTS from what the Pilot actually
    decided — two separate implementations of the same judgment. Gate-fix
    attempt 1 (df5279eae) tried to close the gap by tailing the Pilot's own log
    for a recent per-bead refusal line — REJECTED at gate review AND by author
    RE-FIX GUIDANCE: log-scraping is fragile (an id cited inside a DIFFERENT
    bead's refusal/hold line false-matched via unanchored substring search,
    silently swallowing a genuinely-stuck dependency's alarm) and can drift from
    the Pilot's actual label semantics just as easily as the original hand-
    maintained list did.

    CORRECT APPROACH (mayor RE-FIX GUIDANCE, 2026-07-25): evaluate the bead's
    OWN current labels with the SAME rule _filter_candidates applies — do not
    parse anything else's log or text. held-until labels ACCUMULATE without
    pruning (ga-4aree) — an older expired stamp must never mask a newer
    still-valid one, so this takes the max of every held-until epoch found,
    never just the first.

    The rule, as pilot-dispatcher.sh _filter_candidates states it since
    ga-0eib9f (search "ga-0eib9f" there; pilot-dispatcher.held-until-alone.
    selftest.sh pins the Pilot side). Three label states, not two — the third
    is "cannot tell", and the answer under doubt is INERT (held):
      1. A valid held-until epoch (digits only, like the Pilot's
         ^[0-9]+\\z) whose MAX has not passed → HELD, with or without
         pilot:held. A FUTURE stamp is a hold BY ITSELF (ga-80yi6w: ga-mhe7x7,
         ps-0gsi, ps-pjsg, wa-haoxnx carried only the timed label, this
         function returned None for lack of pilot:held, and the reconciler
         mailed "STILL starving" for a bead the Pilot was deliberately holding).
      2. pilot:held present, no valid epoch → HELD (indefinite hold).
      3. No pilot:held, held-until label(s) present but none a valid epoch →
         HELD (unreadable stamp).
    Not held: valid epochs that have all passed (expired hold), or neither
    pilot:held nor any held-until label.

    This does not re-close the exact ga-t1ub9 timing gap (the brief window
    where the label is fully ABSENT between one hold's expiry and the next
    cycle's re-hold — a purely label-based check has no signal to read at that
    instant, by construction) — the mayor's guidance judged that residual, rare
    race window preferable to log-scraping's worse failure mode of silently
    suppressing real alarms on unrelated beads.
    """
    prefix = park_labels.PILOT_HELD_LABEL + "-until:"
    raw = [lab[len(prefix):] for lab in labels if lab.startswith(prefix)]
    # The Pilot reads an epoch with jq test("^[0-9]+\\z") | tonumber. int() alone
    # would also accept "-5", "+5", " 5" and "5_0", so the shape is checked first.
    epochs = []
    for r in raw:
        if not re.fullmatch(r"[0-9]+", r):
            continue
        try:
            epochs.append(int(r))
        except ValueError:
            # >4300 digits trips Python's int() limit; jq's tonumber reads the same
            # label as an astronomically large epoch, i.e. a hold that never ends.
            epochs.append(float("inf"))
    if epochs:
        latest = max(epochs)
        if latest >= now:
            return "pilot:held-until:%s (not yet expired)" % latest
        # every valid stamp has passed: an expired hold, held no more
        return None
    if park_labels.PILOT_HELD_LABEL in labels:
        return "pilot:held (no held-until epoch — indefinite hold)"
    if raw:
        return ("pilot:held-until:%s (unreadable epoch, no pilot:held — cannot tell "
                "when the hold ends, so it stays held)" % raw[0])
    return None


# ── flowing check ─────────────────────────────────────────────────────────────
def _is_flowing(bead):
    """True iff the bead shows signs of active dispatch or in-flight execution.

    Checks (in order):
    1. story:in-flight label — definitively being built.
    2. pilot:dispatched label — dispatched by the Pilot (assumed within FLOW_GRACE_MIN
       since the lifecycle-coherence-janitor clears stale pilot:dispatched labels via R4).
    3. gate:reviewing / gate:queued label — the gate is actively working this bead (quality-
       gate-guard.sh:1524-1526 stamps gate:reviewing on the SOURCE bead itself as belt-and-
       suspenders, independent of the marker lookup in built_ids below). A bead in the gate
       is flowing by definition — this reconciler's scope is DISPATCH failures, and a bead
       already past dispatch and into review cannot also be a dispatch failure (ga-6927).
    4. Non-empty assignee that is not 'mayor' — some builder holds it.

    Note: FLOW_GRACE_MIN (default 10min) is the env knob for operators to tune
    how long a dispatched bead is considered "freshly flowing" before alarming.
    """
    labels = _get_labels(bead)
    if "story:in-flight" in labels:
        return True
    if "pilot:dispatched" in labels:
        return True
    if "gate:reviewing" in labels or "gate:queued" in labels:
        return True
    assignee = bead.get("assignee") or ""
    if assignee and assignee not in ("mayor", ""):
        return True
    return False


# ── bd mutation helpers ───────────────────────────────────────────────────────
def _do_label_add(rig_root, bead_id, label):
    if DRY_RUN:
        _log("DRY_RUN: would add label %s to %s" % (label, bead_id))
        return True
    if _bd_label_add is not None:
        return _bd_label_add(rig_root, bead_id, label)
    r = _sh([BD_BIN, "-C", rig_root, "label", "add", bead_id, label, "-q"],
            timeout=BD_TIMEOUT)
    return bool(r and r.returncode == 0)


def _do_label_remove(rig_root, bead_id, label):
    if DRY_RUN:
        _log("DRY_RUN: would remove label %s from %s" % (label, bead_id))
        return True
    if _bd_label_remove is not None:
        return _bd_label_remove(rig_root, bead_id, label)
    r = _sh([BD_BIN, "-C", rig_root, "label", "remove", bead_id, label, "-q"],
            timeout=BD_TIMEOUT)
    return bool(r and r.returncode == 0)


def _do_comment_add(rig_root, bead_id, text):
    if DRY_RUN:
        _log("DRY_RUN: would comment on %s: %s" % (bead_id, text[:60]))
        return True
    if _bd_comment is not None:
        return _bd_comment(rig_root, bead_id, text)
    r = _sh([BD_BIN, "-C", rig_root, "comment", bead_id, text], timeout=BD_TIMEOUT)
    return bool(r and r.returncode == 0)


def _do_assign(rig_root, bead_id, who):
    """Set the bead's assignee (ga-pa3c6h). `bd assign` is a plain assignee write — it never
    claims or changes status — and refuses to overwrite a live in_progress claim without
    --force, which we never pass."""
    if DRY_RUN:
        _log("DRY_RUN: would assign %s to %s" % (bead_id, who))
        return True
    if _bd_assign is not None:
        return _bd_assign(rig_root, bead_id, who)
    r = _sh([BD_BIN, "-C", rig_root, "assign", bead_id, who], timeout=BD_TIMEOUT)
    return bool(r and r.returncode == 0)


def _read_assignee(rig_root, bead_id):
    """The assignee bd reports for the bead RIGHT NOW: a string ("" = nobody), or None when
    it could not be read (ga-pa3c6h; root-class:error-vs-empty).

    A failed read must never come back as "" — "the write did not stick" and "I could not
    look" are different facts. rc 0 is not proof of a bead either: an error envelope
    ({"error": ...}) parses as JSON and has no assignee, which would read as "nobody".
    Only a payload that IS this bead (.id matches) is allowed to speak for it."""
    if _bd_read_assignee is not None:
        return _bd_read_assignee(rig_root, bead_id)
    # vazio → "" (nobody holds it); falhou/ilegível/payload de outra bead → None (before the
    # write: nothing is written; after it: reported as unconfirmed)
    r = _sh([BD_BIN, "-C", rig_root, "show", bead_id, "--json"], timeout=BD_TIMEOUT)
    if r is None or r.returncode != 0:
        return None
    out = (r.stdout or "").strip()
    starts = [i for i in (out.find("["), out.find("{")) if i >= 0]
    if not starts:
        return None
    try:
        d = json.loads(out[min(starts):])
    except Exception:
        return None
    if isinstance(d, list):
        d = d[0] if d else None
    if not isinstance(d, dict) or d.get("id") != bead_id:
        return None
    return d.get("assignee") or ""


# ── flow-authority marker ─────────────────────────────────────────────────────
def _write_flow_authority(now, dimension):
    """Write flow-authority.json so other daemons (TSW/PSW/PTH) can defer Mayor mail."""
    # ga-9d7it9: a selftest/pytest run must never overwrite the LIVE marker — the
    # readers defer their Mayor mail off it, so a fixture marker mutes or erases a
    # real one. A hermetic run that points ARC_FLOW_AUTHORITY_FILE at a scratch path
    # is not the live file and still writes.
    blocked = _arc_fa_blocked(FLOW_AUTHORITY_FILE)
    if blocked:
        _log("selftest (%s): NOT writing the LIVE flow-authority marker" % blocked)
        return
    try:
        runtime_dir = os.path.dirname(FLOW_AUTHORITY_FILE)
        os.makedirs(runtime_dir, exist_ok=True)
        with open(FLOW_AUTHORITY_FILE, "w") as f:
            json.dump({
                "escalated_at": now,
                "dimension": dimension,
                "authority": "approved-state-reconciler",
                "expires_at": now + FLOW_AUTHORITY_TTL_SEC,
            }, f)
    except Exception as e:
        _log("WARN: failed to write flow-authority marker: %s" % e)


# ── pool capacity check ───────────────────────────────────────────────────────
# rig_root basename -> (session template, name of the Pilot env var that holds that pool's
# max concurrent active/creating sessions). The NUMBER is deliberately not stored here
# (ga-zowwdz): it is an operator lever — PILOT_WA_WORKER_MAX / PILOT_PS_WORKER_MAX in the
# Pilot's launchd plist, flipped 4→2 on 2026-09-19 alone (commit 03860b70c) — and the
# hand-copied numbers this table used to hold had already drifted in BOTH pools (WA 4 vs a
# live 2, PS 2 vs a live 1). _pool_cap() reads the live value instead.
#
# Why that drift mattered, and why it was asymmetric: a number too HIGH reads a capped pool
# as "has capacity" → a false "dispatch failing" alarm (wa-ho1ol, 1774min); a number too
# LOW reads a pool with room as "saturated" and _process_store() skips the alarm — a real
# dispatch failure hidden, with no trace in any log saying which number it trusted.
POOL_BY_RIG_BASENAME = {
    "whatsapp_automation": ("wa-worker", "PILOT_WA_WORKER_MAX"),
    "property_scrapers": ("ps-worker", "PILOT_PS_WORKER_MAX"),
}
# The Pilot's INSTALLED launchd job definition — the file launchd loads, whose
# EnvironmentVariables carry the two variables above (scripts/com.gascity.pilot.plist is
# only the repo template of it). ARC_PILOT_PLIST overrides it (tests, a relocated install).
PILOT_PLIST = os.environ.get(
    "ARC_PILOT_PLIST",
    os.path.expanduser("~/Library/LaunchAgents/com.gascity.pilot.plist"))
# How long a Pilot log line "<pool> pool at session cap (N active/creating >= M max)" stays
# evidence of the cap the running Pilot enforces. Same 1800s margin, same reason, as
# PILOT_SWEEP_PAUSE_TTL_SEC below (real sweep-to-sweep gaps run 673-1394s): the Pilot
# re-logs the line every sweep while a pool stays capped, so this spans at least one
# sweep; past it the line says nothing about the CURRENT job and is ignored.
POOL_CAP_LOG_TTL_SEC = int(os.environ.get("ARC_POOL_CAP_LOG_TTL_SEC", "1800"))
# A cap line dated slightly AHEAD of `now` is clock skew (the log stamps local wall time,
# this process reads its own clock). Beyond that it is dropped: a future-dated line cannot
# be shown to be fresh.
_POOL_CAP_LOG_FUTURE_SKEW_SEC = 300
# POOL_CEILING_LIB (ga-m9x0lb.6): since ga-m9x0lb.5 the Pilot does not run the plist's number, it runs that number
# FOLLOWED to the pool's effective cap — the engine's fragment entry over agents/<pool>/agent.toml, resolved by
# pool_ceiling_engine_cap_resolve() in pool-ceiling.sh (it LOWERS any pool under pressure and RAISES wa-worker to 3 over
# its committed 2; in doubt the engine's floor). The plist still says 2, so a reader of the plist alone sees a pool
# "saturated" at 2 sessions while the Pilot is free to open a third: the number too LOW, the side that hides a failure.
# That one definition is CALLED here (_read_engine_cap), not re-implemented, so there is no second copy of it to drift
# from the Pilot's and the gate's — the same reason GATE_FOCUS_LIB is called. Same env name as the Pilot and the gate
# use, and the same reading of it (${POOL_CEILING_LIB:-default}: an EMPTY value means the default path), so an
# override means the same thing in each process (it still has to be set in each). This global being EMPTY means do
# not follow the engine at all — _pool_cap() then reads the plist number exactly as it did before ga-m9x0lb.6 — and
# only the selftest sets it so (its hermetic default): the ENVIRONMENT cannot, so a stray empty variable cannot
# switch the follow off in silence.
POOL_CEILING_LIB = os.environ.get("POOL_CEILING_LIB") or os.path.join(
    CITY, "packs/town-deltas/assets/pool-ceiling.sh")


def _read_pilot_plist_cap(cap_env):
    """Read `cap_env` from the installed Pilot plist's EnvironmentVariables.

    Returns (cap, mtime, why). `cap` is a non-negative int when the plist carries a usable
    value; otherwise None and `why` names WHICH failure it was — file missing, file
    unparseable, variable absent/empty, or value not an integer. Those stay distinct on
    purpose (root-class:error-vs-empty): none of them may ever be read as "the cap is N".
    `mtime` is the plist's last-write time (None if the file was not read); it dates the
    value, so a Pilot log line written BEFORE the last edit is never used against it.

    A cap of 0 is a real setting, not an error: the Pilot's own `[ live -ge 0 ]` is then
    always true, i.e. the pool is deliberately closed and every bead waits.

    When the variable is absent the Pilot silently falls back to a default baked into
    pilot-dispatcher.sh (`${PILOT_WA_WORKER_MAX:-4}`). That default is NOT copied here —
    copying it is exactly the drift this replaced — so absence is reported, not guessed.
    """
    try:
        with open(PILOT_PLIST, "rb") as f:
            mtime = os.fstat(f.fileno()).st_mtime
            plist = plistlib.load(f)
    except FileNotFoundError:
        return None, None, "Pilot plist %s not found" % PILOT_PLIST
    except Exception as e:   # unparseable / permission / not a dict — all "could not read"
        return None, None, "Pilot plist %s unreadable (%s)" % (PILOT_PLIST, type(e).__name__)
    env = plist.get("EnvironmentVariables") if isinstance(plist, dict) else None
    raw = env.get(cap_env) if isinstance(env, dict) else None
    if raw is None or str(raw).strip() == "":
        return None, mtime, ("%s is not set in the Pilot plist's EnvironmentVariables (the "
                             "Pilot then uses its own script default, which is not read here)"
                             % cap_env)
    try:
        cap = int(str(raw).strip())
    except ValueError:
        cap = -1
    if cap < 0:
        return None, mtime, ("%s=%r in the Pilot plist is not a non-negative integer"
                             % (cap_env, raw))
    return cap, mtime, ""


def _logged_pool_cap(template, now):
    """(max, epoch) from the NEWEST fresh Pilot log line in which the Pilot itself said
    `template` was at its session cap — "... pool at session cap (N active/creating >= M
    max)" — or (None, None) if there is none.

    The Pilot writes that line only while the pool is AT its cap (ga-in9ebr), and only for a
    candidate it actually walks — its lane loop stops once the lane's slots are used up
    (pilot-dispatcher.sh ~10746, the `_exhausted` flag). So its ABSENCE proves nothing either
    way: a pool with room writes none, and neither does a capped pool for the beads the loop
    never reached. This function therefore only ever answers "the Pilot enforced M" or "no
    evidence" — never "the pool is not capped". Two emission shapes exist
    (pilot-dispatcher.sh ~10164/10231 for dispatch_one,
    and the pick preflight that says "QUEUED — routed to <pool>, pool at session cap");
    both were matched against the REAL log, not a paraphrase of it. A line whose timestamp
    cannot be parsed, is older than POOL_CAP_LOG_TTL_SEC, or is dated in the future beyond
    a clock-skew allowance is skipped — an undatable line cannot be shown to be fresh.
    """
    if _read_pilot_log_lines is not None:
        lines = _read_pilot_log_lines()   # test seam (shared with _is_pilot_alive)
    else:
        lines = _tail(PILOT_LOG, LOG_TAIL)
    pat = re.compile(r"(?:routed to|ga-in9ebr:) %s,? pool at session cap "
                     r"\(\d+ active/creating >= (\d+) max\)" % re.escape(template))
    best_cap, best_epoch = None, None
    for line in lines or []:
        m = pat.search(line)
        if not m:
            continue
        epoch = _ts_epoch(line)
        if epoch is None:
            continue
        age = now - epoch
        if age > POOL_CAP_LOG_TTL_SEC or age < -_POOL_CAP_LOG_FUTURE_SKEW_SEC:
            continue
        if best_epoch is None or epoch >= best_epoch:
            best_cap, best_epoch = int(m.group(1)), epoch
    return best_cap, best_epoch


def _read_engine_cap(pool):
    """The engine's EFFECTIVE cap for `pool`, as pool-ceiling.sh resolves it, or None when it could not be told.

    A dict {"cap", "base", "doubt", "src", "frag_mtime"}:
      cap         what the controller applies: the fragment's entry over agent.toml, never above the engine's
                  ceiling for the pool; with the fragment in doubt, the engine's FLOOR. None = the lib looked
                  and could not tell (agent.toml unreadable and nothing else to lean on): an ANSWER of the lib.
      base        agent.toml's value alone (None = unreadable) — what tells a RAISE from an operator's throttle.
      doubt       True iff the fragment EXISTS but could not be consulted (foreign, unreadable, reader missing).
      src         the lib's own one-line account of where the number came from, for the audit note.
      frag_mtime  when the fragment was last written (None = absent or not stat-able): it dates the setting.

    Three answers, never two (root-class:error-vs-empty): a dict with a cap (found); a dict whose cap is None
    (the lib looked and could not tell); and None = NÃO MEDIDO — lib missing or not loading, no resolver, output
    that is not the expected shape, bash failing or timing out. None is never "the engine changed nothing": the
    caller keeps the plist number AND says it did not look (what the Pilot does when its lib is not loaded).
    """
    # vazio → n/a (a pool with no fragment entry is an ANSWER of the lib: agent.toml's number, not an empty read);
    # falhou/ilegível → None (NÃO MEDIDO: the plist number stands, said out loud in the note)
    script = ('export GC_CITY="$2"; . "$1" || exit 97; '
              'type pool_ceiling_engine_cap_resolve >/dev/null 2>&1 || exit 96; '
              'pool_ceiling_engine_cap_resolve "$3" || exit 95; '
              'printf "ec1\\n%s\\n%s\\n%s\\n%s\\n%s" "$POOL_CEILING_ENGINE_CAP" '
              '"$POOL_CEILING_ENGINE_CAP_BASE" "$POOL_CEILING_ENGINE_CAP_DOUBT" '
              '"$(pool_ceiling_engine_fragment)" "$POOL_CEILING_ENGINE_CAP_SRC"')
    r = _sh(["bash", "-c", script, "engine-cap", POOL_CEILING_LIB, CITY, pool], timeout=10)
    if r is None or r.returncode != 0:
        return None
    parts = (r.stdout or "").split("\n", 5)
    if len(parts) != 6 or parts[0] != "ec1":
        return None
    _sentinel, cap_s, base_s, doubt_s, frag, src = parts
    nums = []
    for s in (cap_s, base_s):
        if s == "":
            nums.append(None)
        elif s.isascii() and s.isdigit():
            nums.append(int(s))
        else:
            return None
    if doubt_s not in ("", "1"):
        return None
    # vazio (the lib names no fragment path) → no date; falhou (absent / not stat-able) → no date: the number
    # stays, only the DATING of the setting is dropped (the plist's date alone, as before ga-m9x0lb.6)
    frag_mtime = None
    if frag:
        try:
            frag_mtime = os.stat(frag).st_mtime
        except OSError:
            frag_mtime = None
    return {"cap": nums[0], "base": nums[1], "doubt": doubt_s == "1", "src": src, "frag_mtime": frag_mtime}


def _pilot_static_cap(cur, eng):
    """(cap, note): the number the Pilot's static cap ends at once it has followed the engine. `cur` is the plist
    number (> 0: 0 is the operator's pause and never gets here), `eng` a dict from _read_engine_cap().

    A MIRROR of _pilot_clamp_to_engine_cap (pilot-dispatcher.sh, between its SELFTEST-EXTRACT
    pilot-clamp-engine-cap markers), not a call: that block lives in a sweep script. Scenario ga-m9x0lb.6-b runs
    the Pilot's REAL block against _follow_engine_cap (this function fed by the real lib) over a matrix of plist
    numbers and fragment/agent.toml shapes, so the two cannot drift apart unnoticed.
      cur above the engine's cap                         -> the engine's cap (it LOWERS any pool under pressure);
      cur below it, agent.toml known, cur >= agent.toml  -> the engine's cap (it RAISES wa-worker over the
                                                            committed 2, Athos rule 03/10; only a fragment entry
                                                            that WAS read puts the cap above agent.toml);
      cur below agent.toml                               -> cur: a deliberate operator throttle is never raised;
      the lib could not tell (cap None)                  -> cur, said in the note (the Pilot warns, leaves it);
      fragment in doubt, nothing to change               -> cur, said in the note (the cap is the engine's floor).
    The notes written here never contain the word the caller keys "capacity unknown" off (see
    _pool_has_capacity); the lib's own `src` text is Portuguese, and scenario ga-m9x0lb.6-f pins the notes.
    """
    cap, base = eng["cap"], eng["base"]
    src = ("fragment in doubt, so the cap is the engine's floor: " if eng["doubt"] else "") + eng["src"]
    if cap is None:
        return cur, "engine cap unreadable (%s) — the Pilot leaves its number alone then, and so does this" % src
    if cur > cap:
        return cap, "plist %d limited DOWN to the engine's effective cap %d (%s)" % (cur, cap, src)
    if base is not None and cur < cap and cur >= base:
        return cap, "plist %d followed UP to the engine's effective cap %d (%s)" % (cur, cap, src)
    if eng["doubt"]:
        return cur, "plist %d stands under the engine's cap %d (%s)" % (cur, cap, src)
    return cur, ""


def _follow_engine_cap(pool, cur):
    """(cap, note, mtime): the Pilot's static cap for `pool` once it has followed the engine, given the plist
    number `cur`; `mtime` is when the engine's fragment was last written (None = no date).

    Nothing to follow — `cur` comes back as it is, with no note and no date — when POOL_CEILING_LIB is empty
    (the selftest's hermetic seam, never the environment) or `cur` is 0 (the operator's pause; the Pilot
    skips it too: `[ cur -gt 0 ] || continue`).
    When the engine cannot be read at all the number also stands, but the note says it did not look.
    """
    if not POOL_CEILING_LIB or cur <= 0:
        return cur, "", None
    eng = _read_engine_cap(pool)
    if eng is None:
        return cur, ("engine cap NOT MEASURED (pool-ceiling.sh gave no usable answer) — the plist number "
                     "stands, as it does for the Pilot when its lib is not loaded"), None
    cap, note = _pilot_static_cap(cur, eng)
    return cap, note, eng["frag_mtime"]


def _pool_cap(template, cap_env, now):
    """Derive a pool's live session cap at runtime. Returns (cap, origin, note).

    Four outcomes, never collapsed into one another:
      (int,  "plist",        why)  read from the installed Pilot plist, not contradicted, and the engine's
                                   effective cap leaves it as it is. `why` is "" unless the engine could not be
                                   read or was in doubt (ga-m9x0lb.6): then it says so, and the number stands.
      (int,  "plist+engine", why)  the plist's number FOLLOWED to the engine's effective cap, as the Pilot's own
                                   clamp does since ga-m9x0lb.4/.5 (down always, up for a pool the engine
                                   raised); `why` says from what to what, and where the engine's number came from.
      (int,  "pilot-log",    why)  the Pilot's OWN log line is what was used — either the plist
                                   could not give a value (why says which failure), or the two
                                   DIVERGED (why says both numbers).
      (None, "unread",       why)  neither source could say. The caller must not invent a number.

    DIVERGED = the plist (followed to the engine's effective cap, ga-m9x0lb.6) says X, yet a
    fresh Pilot log line written AFTER the plist AND the engine's fragment were last written
    says the Pilot enforced M != X — the plist was edited without reloading the Pilot job, or
    the Pilot is not following the engine yet. The log line is what the running Pilot actually
    did, so it wins; and it is the
    safe side in BOTH directions (M > X: trusting the plist would call a pool with room
    "saturated" and silently skip a real dispatch failure; M < X: trusting it would call a
    capped pool "has capacity" and raise a false alarm). A log line older than the last write
    of the plist or of the engine's fragment describes the PREVIOUS setting and is not used
    against it.

    Two known limits, stated so they are not mistaken for guarantees. (1) With no fresh log
    line (the pool is not at its cap) there is nothing to cross-check the plist against, so an
    edited-but-not-reloaded plist is trusted as written. (2) The reverse window: a line logged
    by a sweep that was already running when the plist was edited (and the job then reloaded)
    or the engine's fragment rewritten
    still carries the OLD cap but is dated after the edit, so it reads as DIVERGED and wins —
    for at most POOL_CAP_LOG_TTL_SEC, until a newer line or its expiry replaces it. In both
    cases the note at every skip names the cap and where it came from, so the number stays
    auditable even when it is not authoritative.
    """
    plist_cap, plist_mtime, plist_why = _read_pilot_plist_cap(cap_env)
    log_cap, log_epoch = _logged_pool_cap(template, now)

    def _hms(epoch):
        return time.strftime("%H:%M:%S", time.localtime(epoch))

    if plist_cap is not None:
        # What the Pilot enforces is the plist's number FOLLOWED to the engine's effective cap (ga-m9x0lb.6), so
        # that — not the raw plist number — is what its log line is compared with. The setting this cap rests on
        # is as new as the LATER of the plist and the engine's fragment: a line logged before the engine moved the
        # pool describes the previous level (the usual case right after a RAISE — the pool filled at 2, which is
        # why the engine raised it) and must not hold the cap at the old number.
        cap, eng_note, eng_mtime = _follow_engine_cap(template, plist_cap)
        set_mtime = plist_mtime
        if eng_mtime is not None and eng_mtime > plist_mtime:
            set_mtime = eng_mtime
        if log_cap is not None and log_cap != cap and log_epoch >= set_mtime:
            followed = "" if cap == plist_cap else " (%d once followed to the engine's effective cap)" % cap
            # the engine's own note rides along: a cap that was not measured, or read in doubt, is a reason to
            # read the comparison above with care, and the skip line must let the reader see it
            engine = "" if not eng_note else " [engine: %s]" % eng_note
            return log_cap, "pilot-log", (
                "DIVERGED: %s=%d in the Pilot plist%s, but the Pilot itself logged max=%d at %s "
                "— after the plist and the engine's fragment were last written; plist edited without "
                "reloading the Pilot job? using what the Pilot enforced%s" % (
                    cap_env, plist_cap, followed, log_cap, _hms(log_epoch), engine))
        return cap, ("plist" if cap == plist_cap else "plist+engine"), eng_note
    if log_cap is not None:
        return log_cap, "pilot-log", "%s; using the max the Pilot itself logged at %s" % (
            plist_why, _hms(log_epoch))
    return None, "unread", "%s, and the Pilot log holds no fresh cap line for %s" % (
        plist_why, template)


def _pool_has_capacity(rig_root, now):
    """Check if the target builder pool for rig_root has at least one free slot.

    Returns (has_capacity, note):
    - (True, note): pool has capacity OR capacity cannot be determined (conservative alarm).
    - (False, note): pool definitively saturated; bead legitimately queued (no alarm).

    Per spec §4: unknown capacity → alarm conservatively (True return), logging the gap.
    Silently swallowing a starve alarm is worse than a checkable false-positive alarm.
    That includes an UNREADABLE cap (ga-zowwdz): there is no fallback number to fall back to,
    on purpose — see _pool_cap().

    Mirrors Pilot's own saturation check (pilot-dispatcher.sh ~4163-4171): count sessions
    whose template matches the rig's builder pool and whose state is active or creating,
    compare against that pool's max — read live by _pool_cap() (the plist's number followed to the
    engine's effective cap, as the Pilot follows it), not copied.

    Every note that returns a decision names the cap it used AND where it came from
    ("cap 2 from plist"), because _process_store() logs this note at the moment it skips a
    starve alarm as "pool saturated" — a skip that names neither number nor origin cannot be
    audited. A note for an undetermined capacity always contains the word "unknown" (the
    caller keys off it); no other note may.
    """
    pool = POOL_BY_RIG_BASENAME.get(os.path.basename(rig_root.rstrip("/")))
    if pool is None:
        return True, "capacity unknown — no pool mapping for %s (conservative alarm)" % rig_root
    template, cap_env = pool

    max_active, origin, cap_note = _pool_cap(template, cap_env, now)
    if max_active is None:
        return True, "capacity unknown — %s pool cap unreadable: %s (conservative alarm)" % (
            template, cap_note)

    # vazio (rc 0, no stdout) → "capacity unknown", the conservative alarm; falhou/ilegível (rc≠0: the cache says "unknown" — too old, or no
    # refresh published) → the same note. Never a count of 0 active sessions.
    proc = _sh(_session_list_argv(), timeout=15)
    if proc is None or proc.returncode != 0 or not (proc.stdout or "").strip():
        return True, "capacity unknown — gc session list failed (conservative alarm)"
    try:
        sessions = json.loads(proc.stdout).get("sessions") or []
    except Exception:
        return True, "capacity unknown — gc session list unparseable (conservative alarm)"

    active = sum(
        1 for s in sessions
        if s.get("template") == template and s.get("state") in ("active", "creating")
    )
    basis = "cap %d from %s" % (max_active, origin)
    if cap_note:
        basis += " — " + cap_note
    if active >= max_active:
        return False, "%s pool saturated (%d/%d active/creating; %s)" % (
            template, active, max_active, basis)
    return True, "%s pool has capacity (%d/%d active/creating; %s)" % (
        template, active, max_active, basis)


# ── lane capacity check (ga-2yyez case 3 "lane x pool") ───────────────────────
def _latest_sweep_lane_slots(now):
    """Return (small_slots, big_slots) from the most recently logged NORMAL
    'Pilot sweep complete' line, or None if unmeasurable — log missing/
    unreadable, the most recent sweep-complete line found is a whole-sweep
    pause/yield (no slots to report), or that line is older than
    PILOT_ALIVE_WINDOW_MIN (stale — the Pilot may be down or between sweeps).

    root-class:error-vs-empty: None means "cannot confirm lane capacity",
    NEVER "lane has capacity" — callers must fail toward alarming, the same
    discipline as every sibling measurement in this file (_is_pilot_alive,
    _pilot_sweep_pause_history, etc., all of which share this exact log tail).
    """
    if _read_pilot_log_lines is not None:
        lines = _read_pilot_log_lines()   # test seam (shared with _is_pilot_alive)
    else:
        lines = _tail(PILOT_LOG, LOG_TAIL)
    if not lines:
        return None

    window_sec = PILOT_ALIVE_WINDOW_MIN * 60
    for line in reversed(lines):
        if not _PILOT_SWEEP_RE.search(line):
            continue
        # Most recent sweep-complete line, whichever kind it is. A whole-sweep
        # pause/yield reports no slots — stop here rather than scanning further
        # back for an older normal line, which would describe a stale sweep
        # (and, in practice, a paused latest sweep is already suppressed
        # earlier in _process_store()'s cascade by _pilot_sweep_pause_suppress_
        # reason() before this function is ever reached).
        epoch = _ts_epoch(line)
        if epoch is None or (now - epoch) > window_sec:
            return None
        m = _PILOT_SWEEP_SLOTS_RE.search(line)
        if not m:
            return None
        return int(m.group(1)), int(m.group(2))
    return None


def _lane_capacity_suppress_reason(labels, now):
    """Suppress reason if the bead's OWN lane (lane:small / lane:big label) had
    zero free slots in the most recently logged sweep, else None.

    ROOT CAUSE (ga-2yyez case 3): _pool_has_capacity() above mirrors the
    Pilot's PER-POOL session-count saturation check (e.g. wa-worker sessions
    vs its own configured max) — a completely different resource from the
    LANE budget that actually gates dispatch order (pilot-dispatcher.sh:
    SMALL_SLOTS = MAX_SMALL - IN_FLIGHT_SMALL, a city-wide budget derived
    from in-flight work across every store, not from any one pool's session
    count). A pool can have a free session slot while its own lane is fully
    saturated — exactly what happened to wa-zvs2s (P1, front of the Pilot's
    own dispatch queue, lane=small, that same sweep logged small_slots=0
    big_slots=1) and wa-3mqpj (two alarms while small_slots=0; it dispatched
    on its own, unassisted, the moment a later sweep logged small_slots=1).
    Neither was a dispatch failure — both were healthy capacity queuing this
    reconciler had no signal for. This is also the blind spot in
    _pilot_queue_suppress_reason(): a bead at queue index 0 ("nothing ahead
    of it") is assumed to have nothing explaining its wait, but the Pilot's
    dispatch-queue snapshot carries no per-lane slot info — index 0 across
    the WHOLE queue can still mean zero slots in the bead's OWN lane while a
    different lane has room.

    Returns None (do NOT suppress — fail toward alarming) when:
      - the bead carries neither lane:small nor lane:big (can't determine
        which budget applies, root-class:error-vs-empty)
      - _latest_sweep_lane_slots() is unmeasurable (None)
      - the bead's own lane had >=1 free slot in the most recent sweep

    A reason string (suppress) only when the bead's own lane is positively
    measured at zero slots in the most recently logged sweep.
    """
    if "lane:small" in labels:
        lane = "small"
    elif "lane:big" in labels:
        lane = "big"
    else:
        return None
    slots = _latest_sweep_lane_slots(now)
    if slots is None:
        return None
    small_slots, big_slots = slots
    free = small_slots if lane == "small" else big_slots
    if free > 0:
        return None
    return ("lane:%s saturated (small_slots=%d big_slots=%d in the most recent "
            "Pilot sweep) — legitimately queued behind the city-wide lane "
            "budget, not a dispatch failure (ga-2yyez)" % (lane, small_slots, big_slots))


# ── pool-cap containment evidence reader (ga-9ekn2l) ─────────────────────────
class _CapEvidence(dict):
    """{bead_id: {"pool", "live", "max", "epoch"}} — the pool-cap evidence of one cycle —
    plus what a bead's ABSENCE from that map is worth.

      walked_all  True iff the NEWEST completed evaluating sweep in the Pilot log was
                  positively a FULL WALK of every candidate (_sweep_walk_verdict) and is
                  itself within PILOT_CAP_EVIDENCE_TTL_SEC. Only then is "no cap line for
                  this bead" a MEASURED negative — the Pilot looked at it and it was not
                  capped. False: absence proves nothing (the bead may simply not have
                  been walked).
      why         when walked_all is False, the reason, worded for the alarm body.

    A dict subclass so every plain-map reader (.get/.items/len/truthiness/==) keeps
    working. The class-level defaults are the SAFE ones, so a caller that builds a bare
    map — or hands over a bare dict, read via getattr(x, "walked_all", False) — can never
    assert a negative that nobody measured.
    """
    walked_all = False
    why = "the reading carries no information about which candidates the Pilot walked"


def _sweep_walk_verdict(counters, cut, dated, cut_why=""):
    """(walked_all, why) for one NORMAL sweep-complete line.

    counters — the _PILOT_SWEEP_WALK_RE match on that line (None if it carries none);
    cut      — True iff this sweep left candidates un-attempted without dispatching: a lane
               loop logged "stopping ... loop", or the dispatch phase was HALTED (ga-i2uwym);
    dated    — True iff the line has a parseable, not-future-dated timestamp;
    cut_why  — the clause naming WHICH of those happened ("" = the generic lane-loop wording).
    `why` is only meaningful when walked_all is False: it is a clause worded for the alarm
    body ("... NÃO MEDIDO ...: <why>"). See the comment block above _PILOT_SWEEP_WALK_RE
    for why each condition exists and what was measured.
    """
    if not dated:
        return False, "the Pilot's newest completed sweep line has no usable timestamp"
    if counters is None:
        return False, ("the Pilot's newest completed sweep line carries no dispatched/slots "
                       "counters this reader can parse")
    dispatched = int(counters.group("dispatched"))
    small, big = int(counters.group("small")), int(counters.group("big"))
    if dispatched > 0:
        return False, ("the Pilot's newest completed sweep dispatched %d bead(s), and a lane "
                       "stops walking its candidates the moment its slots/cap are consumed — "
                       "the ones behind the dispatch were never looked at" % dispatched)
    if small < 1 or big < 1:
        return False, ("in the Pilot's newest completed sweep a lane started with no free "
                       "slot (small_slots=%d big_slots=%d), and a lane without slots is not "
                       "walked at all" % (small, big))
    if cut:
        return False, cut_why or (
            "in the Pilot's newest completed sweep a lane loop was cut short (a "
            "'stopping ... loop' warning) with candidates still un-attempted")
    return True, ""


def _sweep_halt_clause(reason):
    """The `why` clause for a sweep whose dispatch phase was HALTED (ga-5je3zv / ga-i2uwym).
    `reason` is the key the Pilot logged in parentheses ("time-budget",
    "session-count-unreadable"), or None when the line carried none."""
    return ("in the Pilot's newest completed sweep the dispatch phase was HALTED%s before "
            "every candidate had been tried — the candidates behind the halt were never "
            "looked at" % (" (%s)" % reason if reason else ""))


def _pilot_cap_evidence(now):
    """Return a _CapEvidence — {bead_id: {"pool", "live", "max", "epoch"}} for every bead
    the Pilot ITSELF reported QUEUED at a pool session cap, or CEDED to a P0/P1 waiting
    behind one (ga-80yi6w: those entries also carry "ceded_to": the waiter's id), within
    PILOT_CAP_EVIDENCE_TTL_SEC — or None when the Pilot log cannot be read or holds no
    fresh evaluating sweep.

    THREE states, never collapsed (root-class:error-vs-empty — the same discipline as
    every other measurement helper in this file), and the third is a property of the
    map itself:
      None                    → the Pilot's CURRENT dispatch decision is NOT in the
                                window: the log was empty/unreadable, holds no evaluating
                                sweep at all (only deferral/pause lines, or nothing
                                datable), or its newest evaluating sweep is older than
                                PILOT_CAP_EVIDENCE_TTL_SEC. Pool-cap containment was
                                neither confirmed nor ruled out. Callers must NOT read
                                this as "not held".
      map, .walked_all=True   → the newest completed evaluating sweep walked EVERY
                                candidate (_sweep_walk_verdict) and is fresh: a bead
                                missing from the map is positively "not held at the cap".
      map, .walked_all=False  → the newest completed sweep did NOT provably walk every
                                candidate (it dispatched, a lane had no slot, a lane loop
                                was cut short, its dispatch phase was HALTED, ...): a bead
                                missing from the map is UNMEASURED — `.why` says why. Its
                                per-bead entries are still positive evidence.

    How sweeps combine (GATE-FIX attempt 1: this used to treat every completed sweep as a
    full walk). The Pilot logs one cap line per still-capped candidate it WALKS. So:
      - a FULL-WALK sweep supersedes: a bead cap-queued in an older sweep but absent from
        it is no longer held by the cap (the cap freed, or something else holds it now)
        and goes back to the normal alarm path — otherwise a genuine dispatch failure
        would stay explained by a stale cap line;
      - a NON-exhaustive sweep only adds/refreshes: its silence about a bead is not a
        statement about that bead, so older evidence stays (bounded by the per-line TTL,
        which is what stops it explaining a bead forever). That includes a sweep whose
        dispatch phase was HALTED (time budget / unreadable session count) — ga-i2uwym: it
        used to read as a full walk ("walked every candidate and did NOT queue it") and
        erase the evidence. A slow-spawn DEFERRAL is NOT in this list: it is a full walk
        (see the comment block above _PILOT_SWEEP_WALK_RE);
      - a whole-sweep pause/deferral ("dispatched=0 (paused|deferred: ...)") evaluates
        nothing, so it neither refreshes nor supersedes; that gap is covered by the
        sweep-pause suppression upstream and bounded here by the TTL;
      - lines logged after the last completed sweep belong to the sweep still running
        and are overlaid on top (absence there disproves nothing yet); a sweep that
        STARTED and never completed (a later start line arrives first) is folded in as a
        non-exhaustive block, so it neither supersedes anything nor leaks its lines and
        its cut-short flag into the next sweep's verdict.

    A cap line whose timestamp cannot be parsed is skipped, never trusted: an
    undatable line cannot be shown to be fresh, and "no evidence" is the
    alarm-preserving direction. The same goes for one dated in the FUTURE beyond
    a small clock-skew allowance (a stepped clock must not make old evidence look
    fresh forever) — and for a sweep-complete line that is undatable or future-dated,
    which can never be the proof of a full walk.
    """
    # vazio → None (cannot tell); falhou/ilegível → ([], False) → None too, never "nothing capped";
    # a window that still begins inside a sweep (head_cut) → that first sweep cannot prove a full walk
    if _read_pilot_log_lines is not None:
        lines, head_cut = _read_pilot_log_lines(), False   # test seam (shared with _is_pilot_alive)
    else:
        lines, head_cut = _tail_whole_sweep(PILOT_LOG, LOG_TAIL)
    if not lines:
        return None

    saw_start = False     # a sweep start line has been seen in the reading
    kept = {}        # evidence carried by COMPLETED evaluating sweeps
    running = {}     # cap lines logged since the last completed sweep (one still running)
    running_cut = False   # a lane loop logged "stopping ... loop", or the dispatch phase was
                          # HALTED, since the last complete line
    running_cut_why = ""  # the clause naming the halt ("" = the generic lane-loop wording)
    newest_eval = None    # epoch of the newest DATABLE proof the Pilot evaluated dispatch
    last_walk = None      # (epoch|None, walked_all, why) of the newest COMPLETED evaluating sweep

    def _proof(t):
        # Only a datable, not-future-dated timestamp counts as proof of an evaluation:
        # a stepped clock must not be able to manufacture a "fresh" measurement.
        nonlocal newest_eval
        if t is not None and (t - now) <= _CAP_EVIDENCE_FUTURE_SKEW_SEC:
            if newest_eval is None or t > newest_eval:
                newest_eval = t

    for line in lines:
        if _PILOT_SWEEP_START_RE.search(line):
            saw_start = True
            # Whatever is still in `running` belongs to a sweep that never completed (a
            # normal sweep's complete line has already emptied it). It walked an unknown
            # part of its pool: fold it in as a NON-exhaustive block — its cap lines stay
            # evidence, but it supersedes nothing and does not bleed into the next verdict.
            kept.update(running)
            running, running_cut, running_cut_why = {}, False, ""
            continue
        if _PILOT_SWEEP_RE.search(line):
            if _PILOT_SWEEP_PAUSED_RE.search(line):
                continue   # whole-sweep pause/deferral: evaluated nothing
            t = _ts_epoch(line)
            _proof(t)
            walked, why = _sweep_walk_verdict(
                _PILOT_SWEEP_WALK_RE.search(line), running_cut,
                t is not None and (t - now) <= _CAP_EVIDENCE_FUTURE_SKEW_SEC,
                running_cut_why)
            if walked and head_cut and not saw_start:
                # ga-iis05u: the reading begins INSIDE this sweep and its start line is out of
                # reach, so the candidates it walked first (the front of the queue) are not in
                # view: it cannot prove "walked every candidate". Non-exhaustive = it adds, never erases.
                walked, why = False, (
                    "the Pilot log window (the last %d lines) begins inside the Pilot's newest "
                    "completed sweep and its start line is out of reach — the candidates that "
                    "sweep walked first are not in view" % LOG_TAIL)
            saw_start = True    # only the FIRST completed sweep of a cut reading lost its head
            if walked:
                kept = running          # a FULL WALK supersedes whatever older sweeps said
            else:
                kept.update(running)    # NON-exhaustive: adds/refreshes, never erases
            last_walk = (t, walked, why)
            running, running_cut, running_cut_why = {}, False, ""
            continue
        if _PILOT_LOOP_CUT_RE.search(line):
            running_cut = True
            continue
        m_halt = _PILOT_DISPATCH_HALT_RE.search(line)
        if m_halt:
            # ga-i2uwym: the dispatch phase stopped starting candidates — logged twice per
            # halted sweep (the WARN, then the closing line); the first one names it.
            running_cut = True
            running_cut_why = running_cut_why or _sweep_halt_clause(m_halt.group("reason"))
            continue
        m = (_PILOT_CAP_PICK_RE.search(line) or _PILOT_CAP_DISPATCH_RE.search(line)
             or _PILOT_CAP_YIELD_RE.search(line))
        if not m:
            continue
        epoch = _ts_epoch(line)
        if epoch is None:
            continue
        _proof(epoch)   # a datable cap line is itself proof a sweep evaluated
        entry = {
            "pool": m.group("pool"),
            "live": int(m.group("live")),
            "max": int(m.group("max")),
            "epoch": epoch,
        }
        if m.re is _PILOT_CAP_YIELD_RE:
            # ga-80yi6w: ceded to a P0/P1 that waits behind this pool — still a capacity
            # wait, but the note words it as priority, not as "queued at the cap".
            entry["ceded_to"] = m.group("waiter")
        running[m.group("bead")] = entry

    if newest_eval is None or (now - newest_eval) > PILOT_CAP_EVIDENCE_TTL_SEC:
        # Readable log, but the Pilot's CURRENT dispatch decision is not in it: no
        # evaluating sweep at all, or the newest one is older than the TTL. Say "don't
        # know" — never "measured: nothing is capped", which is the value an evaluating
        # sweep that queued nothing would return (and which would make the alarm body
        # claim a sweep did not queue the bead when that sweep is too old to say).
        return None

    evidence = dict(kept)
    evidence.update(running)
    out = _CapEvidence(
        (bid, ev) for bid, ev in evidence.items()
        if -_CAP_EVIDENCE_FUTURE_SKEW_SEC <= (now - ev["epoch"]) <= PILOT_CAP_EVIDENCE_TTL_SEC)
    if last_walk is None:
        out.why = ("the Pilot log holds no COMPLETED evaluating sweep, only cap lines of "
                   "one still running")
    else:
        t, walked, why = last_walk
        if not walked:
            out.why = why
        elif (now - t) > PILOT_CAP_EVIDENCE_TTL_SEC:
            out.why = ("the Pilot's newest completed sweep is older than %ds"
                       % PILOT_CAP_EVIDENCE_TTL_SEC)
        else:
            out.walked_all, out.why = True, ""
    return out


# ── route a bead out of story:approved ───────────────────────────────────────
NEXT_ACTION_MAYOR_LABEL = "next-action:mayor"


def _needs_human_owner(bead):
    """Whose queue a needs-human route belongs to: 'athos', 'mayor', or None.

    ga-gm5rv5 (Mayor, 06/10): story:needs-human is the Athos's marker, so only a
    gate:needs-human:<suffix> that bead_state calls the Athos's (ATHOS_GATE_HUMAN_SUFFIXES,
    today just :product) may stamp it. Every other gate:needs-human* variant (:technical,
    bare, :routing, :on-device, ...) is the Mayor's or the crew's → 'mayor'. The suffix
    list is bead_state's, not a second copy here — two lists would drift.

    A :product label wins over any technical one beside it (a product call must never be
    hidden from the Athos). A marker with NO gate:needs-human* label at all (bare
    needs-human / story:needs-human) says nothing about whose it is → None, and the caller
    keeps the legacy stamp: can't-know is not 'mayor'.

    The same can't-know is why a STALE stamp — story:needs-human left on a bead whose
    gate:needs-human* label is long gone (wa-2362s2.1/.3/.4, 06/10) — is not cleared by any
    rule here (ga-pa3c6h, decided: no rule). With no gate label beside it, nothing on the bead
    says whether the stamp is this reconciler's leftover or somebody's deliberate hold
    (refino, the Athos), and clearing it releases the bead to dispatch. Whoever owns such a
    bead clears it by hand.
    """
    labels = _get_labels(bead)
    gate = [l for l in labels if l.startswith(park_labels.GATE_NEEDS_HUMAN_PREFIX)]
    if not gate:
        return None
    pfx = park_labels.GATE_NEEDS_HUMAN_PREFIX + ":"
    if any(l.startswith(pfx) and l[len(pfx):] in bead_state.ATHOS_GATE_HUMAN_SUFFIXES
           for l in gate):
        return "athos"
    return "mayor"


# ── who holds a technical park? (ga-pa3c6h) ───────────────────────────────────
# The Mayor's rule (ga-gm5rv5, 06/10): a technical park is next-action:mayor, and the
# bead keeps — or gets back — the AUTHOR as assignee when the author is a live crew (they
# hold the context; wa-2362s2.2 sat 12.5h unowned until the Mayor restored digo-wa by
# hand). ga-gm5rv5 delivered the label only; this is the assignee half. It has to ask
# whether the author is alive, and that question has THREE answers — alive / not alive /
# could not find out — because the action it authorizes is a WRITE: only "alive" assigns,
# and "could not find out" leaves the bead exactly as it was (can't-know is not "alive").
def _parse_live_session_identifiers(stdout):
    """Identifiers of the sessions that can hold a bead, from `gc session list --json`
    stdout; None when that output cannot be trusted as "the list of sessions".

    Same predicate as the gate's session_matches_author (quality-gate-guard.sh): a session
    counts when it is not closed and its state is not one of bead_state.DEAD_SESSION_STATES
    (asleep/drained/closed/archived/quarantined/failed-create), and it is known by any of
    id / name / session_name / alias / agent_name (bd stores the assignee as session_name,
    humans type the alias). A missing state reads as alive, as it does there.

    {"sessions": []} is a real answer ("nobody is up") → an empty frozenset. An error
    envelope, a non-JSON body, or a payload with no sessions LIST is not — it is None."""
    out = (stdout or "").strip()
    start = out.find("{")
    if start < 0:
        return None
    try:
        data = json.loads(out[start:])
    except Exception:
        return None
    sessions = data.get("sessions") if isinstance(data, dict) else None
    if not isinstance(sessions, list) or not all(isinstance(s, dict) for s in sessions):
        return None   # a list with junk in it is not an answer either — never "nobody is up"
    ids = set()
    for s in sessions:
        if s.get("closed") is True:
            continue
        if str(s.get("state") or "").strip().lower() in bead_state.DEAD_SESSION_STATES:
            continue
        for key in ("id", "name", "session_name", "alias", "agent_name"):
            if s.get(key):
                ids.add(str(s[key]))
    return frozenset(ids)


def _live_session_identifiers():
    """frozenset of live session identifiers, or None when `gc session list` could not be
    asked/parsed (never an empty set for a failed ask)."""
    if _gc_live_sessions is not None:
        return _gc_live_sessions()
    # vazio ({"sessions": []}) → empty frozenset, the author is not live so nothing is assigned;
    # falhou/ilegível (rc≠0 — incl. the cache's "unknown": too old / never published — or an unparseable body) → None, nothing is touched
    proc = _sh(_session_list_argv(), timeout=15)
    if proc is None or proc.returncode != 0:
        return None
    return _parse_live_session_identifiers(proc.stdout)


def _park_author(bead):
    """Who made the bead, as the source bead itself records it ('' = nobody recorded).
    created_by is the only authorship a source bead carries: the gate's own
    gate.submitted_by lives on the marker, and the source beads measured (wa-2362s2.*) have
    no metadata at all. For those slices created_by IS the session that did the work
    (digo-wa-gawispvrmmmf, still live)."""
    # vazio/"null"/"none"/chave ausente → "" (no author: _park_holder leaves the bead unassigned);
    # falhou/ilegível: n/a — a dict read from the sweep's own fetch, there is no read to fail
    who = str(bead.get("created_by") or "").strip()
    return "" if who.lower() in ("null", "none") else who


def _park_holder(bead):
    """Decide whose hands a technical park should sit in → (action, who, note).

      keep     the bead already has an assignee — never cleared, never replaced
      assign   no assignee, and the author is provably a live crew → assign `who`
      leave    no assignee and nobody to hand it to (no author / pool slot or coordinator /
               author not live) — the bead stays unassigned, next-action:mayor names the turn
      unknown  no assignee, but liveness could not be established → nothing is touched

    `note` is the sentence the "Pergunta:" comment carries, so the Mayor reads who holds the
    bead and why without opening anything else.

    Liveness here is EXACT membership of the author's own identifier among the live
    sessions — not bead_state.holder_is_alive(): that one matches by name prefix on purpose
    (it protects a RECLAIM, so it errs toward "alive"), while this verdict authorizes an
    ASSIGN, so the safe direction is the opposite. A recycled author session (same crew,
    new session id) therefore stays unassigned; the gate derives a successor from the
    gate.submitted_by_agent it recorded at submit time, never by regex at dispatch time
    (ga-pyzo) — and a source bead has no such record, so nothing here guesses one."""
    # vazio/chave ausente → no assignee yet, the author is looked up (the sweep's copy is minutes
    # old, so _settle_park_holder re-reads it fresh before any write); falhou/ilegível: n/a here
    held = str(bead.get("assignee") or "").strip()
    if held:
        return "keep", held, "assignee atual (%s) mantido" % held
    author = _park_author(bead)
    if not author:
        return "leave", "", "a bead não registra autor (created_by vazio) — ficou sem assignee"
    if bead_state.is_ephemeral(author) or bead_state.is_coordinator(author):
        return "leave", author, (
            "o autor (%s) é um slot de pool ou um coordenador, não uma crew que segure um "
            "park — ficou sem assignee" % author)
    live = _live_session_identifiers()
    if live is None:
        return "unknown", author, (
            "não consegui verificar se o autor (%s) está vivo (gc session list falhou) — "
            "nada foi atribuído por palpite" % author)
    if author in live:
        return "assign", author, (
            "o autor (%s) é crew viva e ficou com a bead (assignee) — tem o contexto" % author)
    if bead_state.holder_is_alive(author, live) is True:
        return "leave", author, (
            "a sessão do autor (%s) já não existe — há sessão viva com o mesmo prefixo, mas "
            "o reconciler não adivinha sucessor; ficou sem assignee" % author)
    return "leave", author, "o autor (%s) não é uma crew viva — ficou sem assignee" % author


def _settle_park_holder(rig_root, bead, bead_id):
    """Carry out _park_holder's decision for a route that already landed.
    -> (what the "Pergunta:" says about who holds the bead, assignee-unconfirmed?).

    The route (label, story:approved, audit comment) is done and its cooldown is about to be
    set, so nothing here may cost it its "Pergunta:": whatever goes wrong - a decision that
    raises, an assign that fails or raises, a read-back that disagrees - comes back as a note
    + unconfirmed=True, never as an exception and never as a success report that was not
    checked (ga-n7hu2/ga-p5q3: the rc of a write is not the effect of a write - re-read the
    bead).

    The bead dict is from the sweep's fetch, minutes old by the time it is routed, and
    `bd assign` overwrites any assignee that is not a live in_progress claim. So right before
    writing, the assignee is read FRESH: somebody holds it now -> kept; the read failed ->
    nothing is written (can't-know is not "nobody")."""
    try:
        action, who, note = _park_holder(bead)
        if action != "assign":
            _log("  holder %s for %s: %s" % (action, bead_id, note))
            return note, False
        before = _read_assignee(rig_root, bead_id)
        if before is None:
            _log("  holder for %s: could not re-read the assignee before writing - not assigning"
                 % bead_id)
            return ("não consegui reler o assignee antes de gravar (o autor %s está vivo) — "
                    "nada foi atribuído por palpite" % who), False
        if before:
            _log("  holder for %s: %s took it since the sweep fetched it - kept" % (bead_id, before))
            return "assignee atual (%s) mantido — apareceu depois da leitura da varredura" % before, False
        if not _do_assign(rig_root, bead_id, who):
            _log("  WARN: assign %s -> %s FAILED - the bead keeps no assignee" % (bead_id, who))
            return ("tentei atribuir a bead ao autor (%s) e o bd falhou — ficou sem assignee"
                    % who), True
        seen = _read_assignee(rig_root, bead_id)
        if seen == who:
            _log("  assigned %s to its live author %s (re-read confirms)" % (bead_id, who))
            return note, False
        if seen is None:
            return ("atribuí a bead ao autor (%s), mas não consegui reler o assignee para "
                    "confirmar" % who), True
        return "atribuí a bead ao autor (%s), mas o bd mostra assignee '%s'" % (who, seen), True
    except Exception as e:
        _log("WARN: holder step for %s raised %r - the assignee state is UNKNOWN" % (bead_id, e))
        return ("erro interno do reconciler ao decidir/gravar o assignee — o estado dele é "
                "desconhecido, confira a bead"), True


def _route_bead(rig_root, bead, route_to, signal, now, state):
    """Route bead out of story:approved into its true state.

    Removes story:approved, adds the true-state label (except for post-build),
    adds an audit comment. Writes ledger + notify.

    needs-human: only a product decision lands on story:needs-human (the Athos's
    queue); a technical/bare/routing/on-device gate park names the Mayor instead —
    next-action:mayor + a "Pergunta:" comment (ga-gm5rv5). An assignee it already has is
    never cleared or replaced; one it lacks goes to the author only when the author is
    provably a live crew (ga-pa3c6h — _park_holder; unknown liveness touches nothing). The
    gate:needs-human* label stays on the bead: it is what the Pilot and the pool probes
    veto on.

    Returns True if the route was logged/executed; False on cooldown or missing id.
    Never mutates anything when DRY_RUN=True.
    """
    bead_id = bead.get("id") or bead.get("issue_id") or ""
    if not bead_id:
        _log("WARN: bead missing id, skipping route")
        return False

    # Per-bead route cooldown — avoid re-routing repeatedly on bd errors.
    last_routed = state.get("routed", {}).get(bead_id, 0.0)
    if now - last_routed < ROUTE_COOLDOWN_SEC:
        _log("  route cooldown active for %s (%.0fmin ago) — skipping" % (
             bead_id, (now - last_routed) / 60.0))
        return False

    title = (bead.get("title") or bead.get("name") or "?")[:80]
    _log("ROUTE %s → %s | signal: %s | %s" % (bead_id, route_to, signal, title))

    if DRY_RUN:
        _log("DRY_RUN: would route %s → story:%s (signal: %s)" % (bead_id, route_to, signal))
        return True  # no state update, no mutations

    new_label = None  # set below on every route except post-build (no label is added there)
    pergunta_failed = False
    holder_note, holder_unconfirmed = "", False
    if route_to == "post-build":
        # Remove story:approved only; delivery daemon owns the post-build transition.
        comment = ("approved-state-reconciler: removing story:approved — "
                   "gate:passed detected (%s); delivery daemon owns post-build lifecycle." % signal)
        _do_label_remove(rig_root, bead_id, "story:approved")
        _do_comment_add(rig_root, bead_id, comment)
    else:
        mayor_owned = route_to == "needs-human" and _needs_human_owner(bead) == "mayor"
        new_label = NEXT_ACTION_MAYOR_LABEL if mayor_owned else "story:" + route_to
        comment = ("approved-state-reconciler: routed story:approved → %s "
                   "— explicit signal: %s" % (new_label, signal))
        if mayor_owned:
            comment += (" (not a product decision → the Mayor's turn, not story:needs-human; "
                        "gate:needs-human* stays, so dispatch stays vetoed)")
        # IMPORTANT 3 (add-before-remove): add new label FIRST; only if that succeeds,
        # remove story:approved. Prevents orphan-limbo (bead with no lifecycle label)
        # if bd fails mid-sequence. If add fails: log, skip remove, skip cooldown → retry.
        add_ok = _do_label_add(rig_root, bead_id, new_label)
        if not add_ok:
            _log("  WARN: label add %s on %s FAILED — NOT removing story:approved; "
                 "skipping cooldown so next cycle retries" % (new_label, bead_id))
            return False  # not counted as routed; no cooldown set
        _do_label_remove(rig_root, bead_id, "story:approved")
        _do_comment_add(rig_root, bead_id, comment)
        if mayor_owned:
            holder_note, holder_unconfirmed = _settle_park_holder(rig_root, bead, bead_id)
            # Its own comment: next-action-coordinator-alert.sh reads the question as the
            # comment whose text STARTS with "Pergunta:".
            pergunta_failed = not _do_comment_add(rig_root, bead_id, (
                "Pergunta: %s parou no gate (%s) e não é decisão de produto. Como seguimos — "
                "destravar (re-gatear / devolver a um worker) ou reescopar? Fica fora do "
                "despacho enquanto gate:needs-human* estiver nele. Quem segura a bead: %s."
                % (bead_id, signal, holder_note)))
            if pergunta_failed:
                # The route is already done (label added, story:approved gone, cooldown
                # set below), so this cannot be retried — say so instead of leaving a
                # next-action:mayor bead with no question and a notify that reads clean.
                _log("  WARN: 'Pergunta:' comment on %s FAILED — routed to %s without the "
                     "question; the coordinator alert will say it found none" % (
                         bead_id, new_label))

    # Emit human-touch ledger entry.
    _arc_ledger("human-touch", {
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "source_daemon": "approved-state-reconciler",
        "stage": "route",
        "bead_id": bead_id,
        "route_to": route_to,
        "signal": signal,
        "rig_root": rig_root,
    }, fail_open=True)

    msg = ("reconciler: %s → %s (%s)" % (bead_id, new_label, signal)
           if route_to != "post-build" else
           "reconciler: %s story:approved removed (gate:passed — post-build)" % bead_id)
    if pergunta_failed:
        msg += " — 'Pergunta:' comment FAILED, the Mayor was not asked: open the bead"
    if holder_unconfirmed:
        msg += " — assignee NOT confirmed (%s): open the bead" % holder_note
    if _do_notify is not None:
        _do_notify(msg, 2)
    else:
        _sh([NOTIFY_BIN, "-t", "Reconciler route", "-p", "2", msg], timeout=10)

    state.setdefault("routed", {})[bead_id] = now
    # Clear daemon starve-age so it resets if bead ever returns to story:approved.
    state.setdefault("first_seen_approved", {}).pop(bead_id, None)
    return True


# ── starve alarm ──────────────────────────────────────────────────────────────
# AC3 (ga-an81u): a flat ALARM_COOLDOWN_SEC (30min) re-fired the IDENTICAL
# "dispatch failing" mail for as long as a bead sat starving — one bead
# (wa-4e2m8) hit 44 repeats, burying unrelated real alerts (disk-floor
# CRITICAL) in the same inbox. Escalate instead: the 1st repeat requires 1h
# since the last alarm, the 2nd requires 4h, the 3rd+ requires 12h (a cap, not
# a silence — a persistently-starving bead still gets a heartbeat, just never
# more often than every 12h). A label-set change since the last alarm counts
# as a new incident and resets the escalation immediately — see the AC3
# acceptance text ("escalada exponencial ... ou mudança de estado").
#
# Tiers beyond the baseline are fixed; the baseline itself (count=0, i.e. the
# very first alarm for an incident) deliberately reads the ALARM_COOLDOWN_SEC
# *global* at call time rather than a value captured once at import — that
# global is env-overridable in production and reassigned via globals() in
# _selftest(), and a module-level list literal here would silently freeze the
# import-time value, making a selftest override of ALARM_COOLDOWN_SEC a no-op.
_ALARM_ESCALATION_TIERS_SEC = [3600, 14400, 43200]  # 1h, 4h, 12h(cap) — for count>=1


def _alarm_backoff_sec(count):
    """Required gap since the last alarm before firing the (count+1)th, given
    `count` alarms already fired for the CURRENT incident (0 = never fired —
    the caller's own now-last_alarmed check handles that case regardless of
    what this returns, since last_alarmed=0.0 always exceeds any backoff)."""
    if count <= 0:
        return ALARM_COOLDOWN_SEC
    idx = min(count - 1, len(_ALARM_ESCALATION_TIERS_SEC) - 1)
    return _ALARM_ESCALATION_TIERS_SEC[idx]


def _alarm_record(state, bead_id):
    """Return (last_alarmed_epoch, count, labels_fp) for bead_id.

    Transparently migrates the pre-AC3 state format, where state['alarmed'][id]
    was a bare epoch float (implicitly: exactly one alarm already fired, unknown
    label fingerprint). A None fingerprint is treated as NOT a state-change on
    the next check (see _alarm_starving) so upgrading never causes a surprise
    immediate re-fire for a bead already mid-cooldown at deploy time.
    """
    raw = state.get("alarmed", {}).get(bead_id)
    if raw is None:
        return 0.0, 0, None
    if isinstance(raw, dict):
        return float(raw.get("last", 0.0)), int(raw.get("count", 0)), raw.get("fp")
    try:
        return float(raw), 1, None   # legacy float-only format
    except (TypeError, ValueError):
        return 0.0, 0, None


def _alarm_starving(rig_root, bead, age_min, now, state, gate_depth=None, gate_throughput=None,
                     dispatchable=None, cap_evidence=None, gate_focus=None, disk=None):
    """Fire a starve alarm for a buildable bead that has not been dispatched.

    This is case 3 of the core guarantee: the bead matched NONE of this
    reconciler's known non-buildable signals, is not flowing, and has been
    approved longer than STARVE_MIN with the Pilot alive — meaning the dispatch
    path is failing (or a signal this reconciler doesn't recognize yet — the
    mail body says so explicitly, see AC2). The operator MUST investigate.

    Never fires in DRY_RUN mode. See _alarm_backoff_sec()/_ALARM_ESCALATION_TIERS_SEC
    for the per-bead backoff/dedup policy (AC3) — this is no longer a flat cooldown.

    gate_depth/gate_throughput (ga-dbfm9): the once-per-cycle gate-queue backlog
    reading from run_cycle() (None if unmeasurable) — this function only renders
    them into the body via _gate_queue_body_line(); by the time this is called,
    _process_store() has already consulted _gate_queue_suppress_reason() and
    decided the backlog does NOT explain the wait (or couldn't be measured), so
    every alarm that actually fires still needs the context spelled out for the
    operator (AC1).

    dispatchable (ga-tky97): the once-per-cycle Pilot dispatch-queue snapshot
    from run_cycle() (None if unmeasurable) — by the time this is called,
    _process_store() has already consulted _pilot_queue_suppress_reason() and
    decided the bead's queue position does NOT explain the wait, so this only
    renders context via _pilot_queue_body_line() (AC1-AC3) plus a delta against
    the PREVIOUS alarm's recorded position, if any (AC4).

    cap_evidence (ga-9ekn2l): the once-per-cycle _pilot_cap_evidence() map (None
    if the Pilot log was unreadable). A bead the Pilot itself queued at a pool
    session cap never gets here — _process_store() diverts it to
    _alarm_capacity_wait() (a different, correctly-worded note). So this only
    renders WHICH of the remaining two states applies, in the body: measured
    and NOT cap-held (the newest sweep walked every candidate: map.walked_all),
    or unmeasured (no fresh sweep at all, or a sweep that did not provably walk
    every candidate — there a missing cap line proves nothing). Without that
    line a reader cannot tell "checked, not the cap" from "could not check" —
    the two states the old alarm silently collapsed together with the third
    (cap-contained).

    gate_focus (ga-pfnfr5): the once-per-cycle _read_gate_focus() answer (None = NÃO
    MEDIDO; the default for a caller that did not measure it). A bead the focus mode
    is MEASURED to hold never gets here — _process_store() consulted
    _gate_focus_suppress_reason() first — so this only renders which state applies, via
    _gate_focus_body_line().

    disk (ga-4mxaa8): the once-per-cycle _read_disk_state() answer (None = NÃO MEDIDO; the
    default for a caller that did not measure it). Same contract as gate_focus: a new story the
    disk is MEASURED to hold back never gets here (_disk_low_suppress_reason() folds it into the
    one disk note), so this only renders which state applies — a node:ok bead included, which the
    mini's disk does not hold — via _disk_body_line().
    """
    bead_id = bead.get("id") or bead.get("issue_id") or ""
    if not bead_id:
        return

    labels_fp = ",".join(sorted(_get_labels(bead)))
    last_alarmed, count, prev_fp = _alarm_record(state, bead_id)
    prev_alarm_raw = state.get("alarmed", {}).get(bead_id)
    prev_qpos_known = isinstance(prev_alarm_raw, dict) and "qpos" in prev_alarm_raw
    prev_qpos = prev_alarm_raw.get("qpos") if prev_qpos_known else None
    if prev_qpos_known and prev_qpos is None:
        # Legacy record from before this fix: bare None was written for BOTH
        # ABSENT and UNREADABLE, so which one it was is unrecoverable. Treat
        # it as the conservative side — UNREADABLE — so the delta below never
        # asserts a continuity claim it can't actually back up.
        prev_qpos = QPOS_UNREADABLE
    state_changed = prev_fp is not None and prev_fp != labels_fp
    if state_changed:
        count = 0   # new incident — restart escalation

    if not state_changed and (now - last_alarmed) < _alarm_backoff_sec(count):
        _log("  alarm backoff active for %s (count=%d, last %.0fmin ago, "
             "next in >=%.0fmin) — skipping" % (
             bead_id, count, (now - last_alarmed) / 60.0,
             (_alarm_backoff_sec(count) - (now - last_alarmed)) / 60.0))
        return

    alarm_ordinal = count + 1   # 1 = first alarm for this incident, 2 = first repeat, ...
    title = (bead.get("title") or bead.get("name") or "?")[:80]
    _log("ALARM starving: %s | age=%.0fmin | ordinal=%d%s | %s" % (
         bead_id, age_min, alarm_ordinal,
         " (state changed → escalation reset)" if state_changed else "", title))

    if DRY_RUN:
        _log("DRY_RUN: would alarm starving bead %s (age=%.0fmin, ordinal=%d)" % (
             bead_id, age_min, alarm_ordinal))
        return  # no state update, no mutations

    # PILOT SWEEP-PAUSE HISTORY (ga-tma6wc): measured ONCE here (not inside a
    # _body_line-style pure formatter, matching gate_depth/gate_throughput's own
    # measure-once-in-the-caller convention) so both the subject suffix and the
    # body line below come from the exact same read — see
    # _pilot_sweep_pause_history()'s docstring for why this is a HISTORY signal,
    # distinct from the sweep_pause_reason suppression already checked upstream
    # in _process_store() before this function is ever called.
    pause_n, pause_m, pause_by, pause_reading = _pilot_sweep_pause_detail(
        now, age_min, _is_node_bead(_get_labels(bead)))
    pause_line = _pilot_sweep_pause_body_line(pause_n, pause_m, pause_by, pause_reading)
    # Subject stays terse (a notification/inbox-preview surface) — only add the
    # suffix when there's an actual nonzero count to report; "0/M" or "NÃO
    # MEDIDO" in a one-line subject would be noise, unlike in the always-explicit
    # body line above. The mini's disk goes in only when it is most of the paused sweeps (ga-oa0fe1).
    disk_n, disk_text = _disk_wait(pause_by, pause_reading)
    pause_subject_suffix = (" (Pilot pausado %d/%d sweeps recentes%s)" % (
        pause_n, pause_m, "; " + disk_text if disk_text and disk_n * 2 > pause_n else "")
        if pause_n else "")

    # AC4: repeats are a known-issue heartbeat, not a fresh incident — tag the
    # subject distinctly (filterable/collapsible) and demote notify priority so
    # they don't bury a genuinely different alert class (disk-floor, circuit-
    # break, lca) landing in the same inbox window.
    if alarm_ordinal == 1:
        subject = ("Reconciler: buildable bead %s starving %dmin — dispatch failing%s"
                   % (bead_id, int(age_min), pause_subject_suffix))
        notify_prio = 4
    else:
        subject = ("Reconciler: buildable bead %s STILL starving %dmin (repeat #%d) "
                   "— dispatch failing%s" % (bead_id, int(age_min), alarm_ordinal,
                                              pause_subject_suffix))
        notify_prio = 2

    # AC2: the old body asserted "This bead has NO explicit non-buildable signal"
    # as an absolute fact — false whenever the checked-signal list was
    # incomplete (exactly this bug: blocked-on:/waiting-on:/etc. WERE explicit
    # signals the reconciler simply didn't know). Say what was actually
    # checked, and hedge honestly that the list can itself go stale again.
    gate_line = _gate_queue_body_line(gate_depth, gate_throughput, age_min)
    focus_line = _gate_focus_body_line(gate_focus, _get_labels(bead))
    disk_line = _disk_body_line(disk, bead)   # ga-4mxaa8: which of its states the disk reading was in

    # ga-tky97 AC4: a repeat alarm should say what changed since the last one
    # (position improved/worsened/unchanged), not just repeat the same claim —
    # only meaningful when a PRIOR alarm actually recorded a qpos (a bead's
    # first-ever alarm, or one alarmed before this feature shipped, has none).
    #
    # cur_qpos is one of: an int (0-based queue position, measured), QPOS_ABSENT
    # (queue read fine, bead confirmed not in it), or QPOS_UNREADABLE (the
    # snapshot itself couldn't be read this cycle — unmeasured). GATE-FEEDBACK
    # (attempt 1): collapsing ABSENT and UNREADABLE into bare None let the delta
    # below assert "unchanged" across a comparison where one side was never
    # measured — e.g. the mail body saying both "COULD NOT READ ... UNCERTAIN"
    # and "Since last alarm: unchanged" in the same message. The discriminated
    # values below make an unmeasured operand impossible to compare silently.
    if dispatchable is None:
        cur_qpos = QPOS_UNREADABLE
    else:
        cur_qpos_pos = _pilot_queue_position(bead_id, dispatchable)
        cur_qpos = cur_qpos_pos[0] if cur_qpos_pos is not None else QPOS_ABSENT
    queue_line = _pilot_queue_body_line(bead_id, dispatchable, now)
    if alarm_ordinal > 1 and prev_qpos_known:
        def _qpos_desc(q):
            if q == QPOS_UNREADABLE:
                return "queue unreadable"
            if q == QPOS_ABSENT:
                return "not found in queue"
            return "front of queue (position 1)" if q == 0 else "position %d" % (q + 1)
        if cur_qpos == QPOS_UNREADABLE or prev_qpos == QPOS_UNREADABLE:
            # At least one side was never measured — "unchanged"/"changed" would
            # be a continuity claim neither side can support. Say so explicitly
            # instead (this is the exact contradiction the gate reviewer
            # reproduced: "COULD NOT READ ... UNCERTAIN" next to "unchanged").
            if prev_qpos == QPOS_UNREADABLE and cur_qpos == QPOS_UNREADABLE:
                where = "in the previous cycle and this cycle"
            elif prev_qpos == QPOS_UNREADABLE:
                where = "in the previous cycle"
            else:
                where = "in this cycle"
            queue_line += (" Since last alarm: not comparable — the Pilot "
                            "dispatch queue could not be read %s." % where)
        elif prev_qpos == cur_qpos:
            queue_line += " Since last alarm: unchanged (%s)." % _qpos_desc(cur_qpos)
        else:
            queue_line += " Since last alarm: changed from %s to %s." % (
                _qpos_desc(prev_qpos), _qpos_desc(cur_qpos))

    # ga-9ekn2l: say which of the three states this alarm is in — dispatch failed
    # (this alarm, cap checked and negative), contained by the pool cap (never
    # reaches here; see _alarm_capacity_wait), or cannot tell (log unreadable).
    # "NÃO MEDIDO" is deliberately not the "COULD NOT READ"/"COULD NOT MEASURE"
    # phrase the queue/gate lines use — other checks key off those substrings.
    if cap_evidence is None:
        cap_line = ("Pool-cap evidence (Pilot log): NÃO MEDIDO — the Pilot log holds no FRESH "
                    "dispatch-evaluating sweep (unreadable, only deferral/pause lines, or older "
                    "than %ds), so containment by the pool session cap was neither confirmed "
                    "nor ruled out." % PILOT_CAP_EVIDENCE_TTL_SEC)
    elif getattr(cap_evidence, "walked_all", False):
        # A MEASURED negative: the newest completed sweep walked every candidate, so a
        # missing cap line means the Pilot looked at this bead and it was not capped.
        cap_line = ("Pool-cap evidence (Pilot log): none for this bead — the Pilot's most "
                    "recent dispatch-evaluating sweep walked every candidate and did NOT "
                    "queue it at a pool session cap, so this is not cap containment.")
    else:
        # GATE-FIX (attempt 1): a missing cap line only means "not capped" when the sweep
        # walked the bead. A sweep that dispatched (its lane stops at cap/slots), had a
        # lane without slots, or was cut short never looked at the candidates behind it,
        # so absence there is UNMEASURED — asserting "did NOT queue it" was a false
        # sentence that also pointed the reader away from the cap. A bare dict (no
        # attribute) lands here too: the safe default is "not measured", never "negative".
        cap_line = ("Pool-cap evidence (Pilot log): NÃO MEDIDO — no cap line for this "
                    "bead, but that does not show the pool cap is not the cause: %s. "
                    "Containment by the pool session cap was neither confirmed nor ruled "
                    "out." % (getattr(cap_evidence, "why", "") or _CapEvidence.why))
    if _is_raro_fix(bead):   # ga-blns1af: past the ceiling, the one line that says what kind of bead this is
        cap_line += ("\nRaro fix (label raro-de:*): by the Athos's decision of 11/12 (ga-dnap4dj) it waits behind the features "
                     "and takes at most 1 of every 4 worker slots, so it alarms only after ARC_RARO_STARVE_MIN=%dmin of "
                     "waiting and this one is past it — check whether the raro lane drains (docs/runbooks/pilot-raro-cap.md), "
                     "not only the dispatch path." % RARO_STARVE_MIN)

    body = (
        "APPROVED-STATE-RECONCILER: buildable bead starving — dispatch path failing\n\n"
        "Bead: %s — %s\n"
        "Status: story:approved, age: %dmin, not dispatched, pilot alive, "
        "alarm #%d for this incident\n"
        "%s\n"
        "%s\n"
        "%s\n"
        "%s\n"
        "%s\n"
        "%s\n\n"
        "This bead matched NONE of this reconciler's known non-buildable signals\n"
        "(blocked-on:*, waiting-on:*, depends-on:*, next-action:*, pool:refused:*,\n"
        "gate:{needs-fix,failed,queued,reviewing,needs-human}, exec:manual, ctx:thin,\n"
        "needs-human[-*], blocked-reason:*, any label scripts/pool-probe-vetoes.sh refuses,\n"
        "pilot:held(-until:*), pilot:reclaim-count:N, gate focus mode ON for a non-fix\n"
        "bead, free disk under the floor for a new story). It should have been\n"
        "dispatched within %dmin.\n\n"
        "INVESTIGAR:\n"
        "1. tail -40 .gc/logs/pilot-dispatcher.log — o Pilot está varrendo?\n"
        "2. bd -C %s show %s — labels corretos?\n"
        "3. gc rig list — algum rig suspenso?\n"
        "4. Se o Pilot varre e ignora este bead → bug de query ou filtro no pilot-dispatcher.sh.\n"
        "5. Se o bead É legitimamente non-buildable, ele pode precisar de um sinal que\n"
        "   este reconciler ainda não reconhece — ver _process_store()/\n"
        "   _extra_alarm_suppress_reason() em scripts/approved-state-reconciler.py antes\n"
        "   de re-despachar manualmente ou adicionar story:approved de volta.\n"
    ) % (bead_id, title, int(age_min), alarm_ordinal, gate_line, queue_line, pause_line,
         focus_line, disk_line, cap_line, STARVE_MIN, rig_root, bead_id)

    notify_msg = ("STARVE ALARM%s: bead %s story:approved há %dmin, pilot alive, "
                  "não despachado — dispatch path failing" % (
                  "" if alarm_ordinal == 1 else " (repeat #%d)" % alarm_ordinal,
                  bead_id, int(age_min)))

    _arc_ledger("human-touch", {
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "source_daemon": "approved-state-reconciler",
        "stage": "starve-alarm",
        "bead_id": bead_id,
        "age_min": int(age_min),
        "alarm_ordinal": alarm_ordinal,
        "rig_root": rig_root,
    }, fail_open=True)

    # Dolt-independent: notify fires FIRST and unconditionally.
    if _do_notify is not None:
        _do_notify(notify_msg, notify_prio)
    else:
        _sh([NOTIFY_BIN, "-t", "Starve ALARM", "-p", str(notify_prio), notify_msg], timeout=10)

    if _do_mail_mayor is not None:
        _do_mail_mayor(subject, body)
    else:
        _sh([GC_BIN, "mail", "send", MAYOR_ADDR, "-s", subject, "-m", body, "--notify"],
            timeout=45)

    _write_flow_authority(now, "approved-starve:%s" % bead_id)
    state.setdefault("alarmed", {})[bead_id] = {
        "last": now, "count": alarm_ordinal, "fp": labels_fp, "qpos": cur_qpos,
    }


# ── pool-cap capacity-wait note (ga-9ekn2l) ───────────────────────────────────
def _alarm_capacity_wait(rig_root, bead, age_min, ev, cap_evidence, now, state):
    """Mail the Mayor a 'waiting for pool CAPACITY — NOT a dispatch failure' note
    for a bead the Pilot itself queued at a pool session cap.

    This is the reclassification the "dispatch failing" alarm was missing. The
    bead is NOT silently dropped: that it has waited Nmin is real information,
    and a cap that holds work for hours is a capacity decision the Mayor owns.
    What changes is the SUBJECT and the DIAGNOSIS — they now name the true cause,
    so nobody is sent hunting a filter bug in pilot-dispatcher.sh that does not
    exist (the wa-ho1ol mail, ga-wisp-frc2n, did exactly that).

    Rate-limited per POOL, not per bead. Containment is a property of the pool:
    with the cap at 2 and 37 approved beads behind it the Pilot logs a cap line
    for every one of them, so a per-bead policy would mail the Mayor once per bead
    as the queue drains — trading a false alarm for a flood. One note per pool per
    backoff window (the AC3 tiers, _alarm_backoff_sec) keeps it a heartbeat, and
    each note names the queue depth and the oldest waiter, so nothing the per-bead
    mails would have said is lost. A change of the cap itself (fingerprint
    "pool:max") is a NEW incident and fires immediately: the operator moved the
    lever, and the Mayor should hear what that did to the queue.

    Deliberately NOT done, each for a reason:
      - no _write_flow_authority(): that marker tells the throughput/production
        stall watchdogs to defer THEIR Mayor mail. A capacity note is not an
        escalation of a flow stall — and a pool "at cap" whose sessions are zombies
        is precisely what those watchdogs exist to catch. Claiming authority here
        would mute them.
      - no ntfy phone push and no human-touch ledger entry: nothing here asks a
        human to act (the false alarm this replaces DID count as a human touch).

    ga-80yi6w: a bead the Pilot CEDED to a P0/P1 waiting behind this pool (the priority
    yield, ga-5fn5p3) is a capacity wait too: this pool's cap is what holds the waiter, and
    while it waits NO P2+ bead opens a session in ANY pool (those sessions would take the RAM
    the waiter needs). So the ceded bead may belong to a DIFFERENT pool than the one named
    here; it is grouped under the WAITER's pool because that cap is the cause. It rides this
    same one-note-per-pool path (never one mail per ceded bead); only the wording differs, and
    ONLY when at least one ceded bead is in the queue — a pool with none gets the note
    byte-for-byte as before.

    Never fires in DRY_RUN mode (no state update, no mutation).
    """
    bead_id = bead.get("id") or bead.get("issue_id") or ""
    if not bead_id:
        return

    pool = ev["pool"]
    # The cap/live named in the note — and fingerprinted for the backoff — are the POOL's
    # newest reading, never the trigger bead's own line. Evidence kept across NON-exhaustive
    # sweeps can legitimately mix a pre-flip cap with a post-flip one (real, 2026-09-19:
    # wa-c8s2w's line says 4>=4 at 16:36, the sweep after says 3>=2), and fingerprinting the
    # trigger bead's own line makes the fingerprint flip with iteration order — every flip
    # is "the cap moved, a NEW incident", which fires immediately (probe of the first
    # version: caps [2,4,2,4,2,4] -> 6 notes instead of 1). The (epoch, max, live) key is
    # total, so the pick does not depend on dict order either.
    cur = max((e for e in cap_evidence.values() if e["pool"] == pool) if cap_evidence else (),
              key=lambda e: (e["epoch"], e["max"], e["live"]), default=ev)
    cap = cur["max"]
    live = cur["live"]
    fp = "%s:%d" % (pool, cap)

    bucket = state.setdefault("capacity_wait", {})
    raw = bucket.get(pool)
    last, count, prev_fp = 0.0, 0, None
    if isinstance(raw, dict):
        try:
            last, count, prev_fp = float(raw.get("last", 0.0)), int(raw.get("count", 0)), raw.get("fp")
        except (TypeError, ValueError):
            # Corrupt record: treat as "no prior note" — a visible note is better than
            # an exception that aborts every remaining bead in this rig for the cycle.
            last, count, prev_fp = 0.0, 0, None
    state_changed = prev_fp is not None and prev_fp != fp
    if state_changed:
        count = 0   # the cap moved — new incident, restart escalation

    if not state_changed and (now - last) < _alarm_backoff_sec(count):
        _log("  capacity-wait backoff active for pool %s (count=%d, last %.0fmin ago, "
             "next in >=%.0fmin) — skipping %s" % (
             pool, count, (now - last) / 60.0,
             (_alarm_backoff_sec(count) - (now - last)) / 60.0, bead_id))
        return

    ordinal = count + 1

    # Queue depth and oldest waiter at THIS cap, from the same evidence read that
    # diverted this bead here — the age comes from the daemon's own first-seen
    # clock (never updated_at, which any comment resets), same as the alarm path.
    # Beads with a FRESH cap line for this pool. Evidence is kept across sweeps that did not
    # walk everyone, so a bead dispatched inside the TTL is still counted until its line
    # ages out: the depth is informational (it names the queue's size), not a live length.
    waiting = [b for b, e in cap_evidence.items() if e["pool"] == pool]
    # Of those, the ones ceded to a P0/P1 (ga-80yi6w) — sorted so the example named in the
    # note does not depend on dict order.
    ceded = sorted(b for b in waiting if cap_evidence[b].get("ceded_to"))
    fsa = state.get("first_seen_approved", {})
    waits = sorted(((now - fsa[b]) / 60.0, b) for b in waiting if b in fsa)
    if waits:
        oldest_age, oldest_id = waits[-1]
    else:
        oldest_age, oldest_id = age_min, bead_id

    _log("CAPACITY-WAIT (not dispatch-failing): pool %s | %d active/creating >= %d max | "
         "%d queued at the cap (%d ceded to P0/P1) | oldest %s %.0fmin | trigger %s | "
         "ordinal=%d%s" % (
         pool, live, cap, len(waiting), len(ceded), oldest_id, oldest_age, bead_id, ordinal,
         " (cap changed → escalation reset)" if state_changed else ""))

    if DRY_RUN:
        _log("DRY_RUN: would send capacity-wait note for pool %s (trigger %s, ordinal=%d)" % (
             pool, bead_id, ordinal))
        return  # no state update, no mutations

    cap_env = "PILOT_%s_MAX" % re.sub(r"[^A-Z0-9]+", "_", pool.upper())
    seen_at = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(cur["epoch"]))
    subject = ("Reconciler: aguardando capacidade do pool %s — %d ativa(s) no teto %d, "
               "%d bead(s) na fila%s (mais antiga %s, %dmin) — NÃO é falha de despacho%s"
               % (pool, live, cap, len(waiting),
                  ", %d cedida(s) a P0/P1" % len(ceded) if ceded else "",
                  oldest_id, int(oldest_age),
                  "" if ordinal == 1 else " (repeat #%d)" % ordinal))
    ceded_para = ""
    if ceded:
        waiter = sorted(cap_evidence[b]["ceded_to"] for b in ceded)[0]
        ceded_para = (
            "CEDIDAS: %d das beads da fila foram CEDIDAS (ga-5fn5p3): enquanto uma bead P0/P1\n"
            "espera vaga atrás deste teto (ex.: %s), o Pilot não abre sessão para NENHUMA bead\n"
            "P2+, em NENHUM pool — essas sessões tomariam a RAM de que a P0/P1 precisa. A cedida\n"
            "pode ser de outro pool (o teto que a segura é este). É prioridade, não falha: nada\n"
            "a consertar na bead cedida; ela volta sozinha quando a P0/P1 conseguir a vaga.\n"
            "Ex. cedida: %s.\n\n" % (len(ceded), waiter, ceded[0]))
    body = (
        "APPROVED-STATE-RECONCILER: aguardando CAPACIDADE do pool — NÃO é falha de despacho\n\n"
        "Pool: %s — %d sessão(ões) active/creating para um teto de %d (palavras do próprio\n"
        "Pilot, linha mais recente deste pool no log, hora local %s)\n"
        "Fila neste teto: %d bead(s) que o Pilot deixou QUEUED; a mais antiga é %s (%dmin).\n"
        "Nota #%d para este pool (disparada ao avaliar %s — só rastro, não é a bead que mais espera).\n\n"
        "O QUE É: o Pilot viu a bead, achou-a despachável e a enfileirou SEM escrever nada\n"
        "porque o pool está no teto de sessões (ga-in9ebr). É contenção deliberada de\n"
        "capacidade — não é bug de query nem de filtro no pilot-dispatcher.sh. A bead sai\n"
        "sozinha quando um slot libera. Esta nota é UMA por pool (backoff 1h/4h/12h), não\n"
        "uma por bead.\n\n"
        "%s"
        "CONFERIR (só se a espera parecer longa demais):\n"
        "1. gc session list | grep %s — as %d sessões ativas estão progredindo? Sessão\n"
        "   zumbi/fantasma ocupando o teto trava a fila SEM o despacho falhar: teto cheio\n"
        "   é o sintoma, não a causa.\n"
        "2. O teto %d é o desejado? Vem do env %s do Pilot (com.gascity.pilot.plist) —\n"
        "   é alavanca operacional; mexer nela é decisão de capacidade, não de despacho.\n"
        "Fonte: linhas 'ga-in9ebr: ... pool at session cap'%s de .gc/logs/pilot-dispatcher.log.\n"
    ) % (pool, live, cap, seen_at, len(waiting), oldest_id, int(oldest_age),
         ordinal, bead_id, ceded_para, pool, live, cap, cap_env,
         " e 'ga-5fn5p3: ... cedida a P0/P1'" if ceded else "")

    if _do_mail_mayor is not None:
        sent = bool(_do_mail_mayor(subject, body))
    else:
        proc = _sh([GC_BIN, "mail", "send", MAYOR_ADDR, "-s", subject, "-m", body, "--notify"],
                   timeout=45)
        sent = proc is not None and getattr(proc, "returncode", 1) == 0
    if not sent:
        # Same convention as _alarm_starving (state is recorded either way, so a dead
        # mail path is not retried once per bead per cycle) — but never SILENT: the
        # reader of this log must be able to see the note did not go out.
        _log("WARN: capacity-wait mail to %s FAILED for pool %s — state still recorded, "
             "so the next note is due only after the backoff" % (MAYOR_ADDR, pool))

    bucket[pool] = {"last": now, "count": ordinal, "fp": fp}


# ── "Pilot pausado" common-cause note (ga-5bzrzu) ─────────────────────────────
class _PauseAggregator(object):
    """Folds every starving bead whose wait the Pilot's whole-sweep pauses explain IN COMMON
    into ONE note per cycle, instead of one "dispatch failing" mail per bead.

    WHY (ga-5bzrzu, measured 11/10 09:2x-10:1x): 20+ mails "buildable bead <id> starving —
    dispatch failing (Pilot pausado 17/56 sweeps recentes)", one per bead, ONE cause — the Pilot
    paused for RAM pressure in ~30% of its sweeps. The other common cause, a pool at its session
    cap, already coalesces into one note per pool (_alarm_capacity_wait, ga-9ekn2l); this is the
    same fix for the pause. A cause that is specific to one bead keeps its own _alarm_starving.

    A bead is folded in only on MEASURED evidence: inside its own wait window (the window
    _pilot_sweep_pause_history uses) at least PAUSE_COMMON_MIN_SWEEPS sweeps were logged and at
    least PAUSE_COMMON_MIN_PCT % of them were whole-sweep pauses. Anything unmeasurable (log
    unreadable, tail too short for the window, too few sweeps) or below that bar is NOT a common
    cause and falls through to _alarm_starving unchanged — a broken log can never silence an
    alarm (root-class:error-vs-empty, same direction as every sibling check in this file).

    ONE bucket (PAUSE_CAUSE_KEY), not one per reason: with a mix like 8 RAM + 7 cross-stage
    neither reason alone reaches the bar, and a bucket per dominant reason would re-fire every
    time the dominant one flipped — the same flood, one level up (the capacity-wait fingerprint
    has the same hazard, see the comment in _alarm_capacity_wait). The reasons are listed in the
    note instead.

    One aggregator per run_cycle(), shared across rigs, so the count is the whole city's and a
    later rig cannot send a second note; _process_store() makes its own when called alone.

    Deliberately NOT done, same reasons as _alarm_capacity_wait: no _write_flow_authority() (that
    tells the stall watchdogs to defer THEIR Mayor mail, and a pause note is not an escalation of
    a flow stall — a pause that never ends is precisely what they exist to catch), no phone push
    and no human-touch ledger row (nothing here asks a human to act).

    Second cause, same object (ga-4mxaa8): new stories held back by a free disk MEASURED under the
    floor fold in through add_disk() and go out as their own ONE note (DISK_LOW_CAUSE_KEY, same
    1h/4h/12h backoff). The pause history above lags the disk by up to a sweep; this is the disk read now.
    """

    def __init__(self, now):
        self.now = now
        self._records = None
        self._read = False
        self.items = {}
        self.disk_items = {}   # ga-4mxaa8: beads folded because the live disk reading is under the floor
        self.disk = None       # the reading they were folded under (one per cycle, same for all)

    def attribute(self, age_min, node_bead=False):
        """(paused, total, {reason: n}) if the pause is the common cause of a bead that has
        waited `age_min`, else None (unmeasurable, too few sweeps, or below the bar).
        node_bead (ga-oa0fe1): the node's own bead — the node-only sweeps are not a pause for it."""
        if not self._read:
            self._records = _pilot_sweep_pause_read()
            self._read = True
        if self._records is None:
            return None
        paused, total, by_reason = _pilot_sweep_pause_window(self._records, self.now, age_min, node_bead)
        if paused is None or paused <= 0 or total < PAUSE_COMMON_MIN_SWEEPS:
            return None
        if paused * 100 < PAUSE_COMMON_MIN_PCT * total:   # integer math: 14/56 is exactly 25%
            return None
        return paused, total, by_reason

    def add(self, bead, age_min, attribution):
        bead_id = bead.get("id") or bead.get("issue_id") or ""
        if not bead_id or bead_id in self.items:   # same id from two rig stores counts once
            return
        paused, total, by_reason = attribution
        self.items[bead_id] = {
            "id": bead_id, "age_min": age_min, "paused": paused, "total": total,
            "by_reason": by_reason, "title": (bead.get("title") or bead.get("name") or "?")[:70]}

    def add_disk(self, bead, age_min, disk):
        """Fold a new story the free disk (MEASURED under the floor) holds back — ga-4mxaa8."""
        bead_id = bead.get("id") or bead.get("issue_id") or ""
        if not bead_id or bead_id in self.disk_items:   # same id from two rig stores counts once
            return
        self.disk = disk
        self.disk_items[bead_id] = {
            "id": bead_id, "age_min": age_min,
            "title": (bead.get("title") or bead.get("name") or "?")[:70]}

    def flush(self, state):
        """Send this cycle's notes: the pause-cause one and the disk one — each its own backoff
        bucket, and one failing must not cost the other."""
        try:
            self._flush_pause(state)
        finally:
            self._flush_disk(state)

    def _flush_disk(self, state):
        """The ONE disk note for this cycle's folded beads, if the backoff allows it (ga-4mxaa8).

        Same shape as the pause note and the same reasons for what it does NOT do (no
        _write_flow_authority, no phone push, no human-touch ledger row: nothing here asks a human to
        act — the disk guards own the escalation, this only says why beads are waiting). Own bucket
        key (DISK_LOW_CAUSE_KEY) in the same pause_cause dict, so the pruning and the corrupt-record
        handling are the ones the pause note already has."""
        if not self.disk_items:
            return
        now = self.now
        disk = self.disk or {}
        beads = sorted(self.disk_items.values(), key=lambda b: (-b["age_min"], b["id"]))
        self.disk_items = {}
        head = beads[0]

        bucket = state.setdefault("pause_cause", {})
        raw = bucket.get(DISK_LOW_CAUSE_KEY)
        last, count = 0.0, 0
        if isinstance(raw, dict):
            try:
                last, count = float(raw.get("last", 0.0)), int(raw.get("count", 0))
            except (TypeError, ValueError):
                # Corrupt record: "no prior note" — a visible note beats an exception that aborts the cycle.
                last, count = 0.0, 0

        if (now - last) < _alarm_backoff_sec(count):
            _log("  disk-low backoff active (count=%d, last %.0fmin ago, next in >=%.0fmin) "
                 "— %d bead(s) folded, no note" % (
                 count, (now - last) / 60.0,
                 (_alarm_backoff_sec(count) - (now - last)) / 60.0, len(beads)))
            return

        ordinal = count + 1
        free, floor = disk.get("free_mb"), disk.get("floor_mb")
        _log("DISK-LOW (common cause, not a per-bead dispatch failure): %d bead(s) | oldest %s %.0fmin | "
             "free=%sMB floor=%sMB | ordinal=%d" % (len(beads), head["id"], head["age_min"], free, floor, ordinal))

        if DRY_RUN:
            _log("DRY_RUN: would send the disk-low note for %d bead(s) (ordinal=%d)" % (len(beads), ordinal))
            return  # no state update, no mutations

        subject = ("Reconciler: disco livre %sMB abaixo do piso %sMB — %d bead(s) esperando "
                   "(mais antiga %s, %dmin) — causa comum, 1 nota por causa%s" % (
                   free, floor, len(beads), head["id"], int(head["age_min"]),
                   "" if ordinal == 1 else " (repeat #%d)" % ordinal))
        lines = [
            "APPROVED-STATE-RECONCILER: DISCO abaixo do piso — causa comum de %d bead(s) esperando" % len(beads),
            "(uma nota por CAUSA, não uma por bead)",
            "",
            "Causa: o disco livre do MINI foi MEDIDO agora em %sMB, abaixo do piso de %sMB (disk-headroom-lib.sh). "
            "Com o disco assim o pool probe segura toda história nova e o Pilot não despacha ao mini (só a "
            "passada só-nó segue, para o que vai ao nó), por desenho (ga-vln2py): uma história nova que só o "
            "mini constrói não despacha, e isso não é falha do despacho." % (free, floor),
            "Beads: %d, todas história nova segurada pelo disco. As %d mais antigas:" % (
                len(beads), PAUSE_NOTE_OLDEST_N),
        ]
        for i, b in enumerate(beads[:PAUSE_NOTE_OLDEST_N], 1):
            lines.append("  %d. %s — %dmin — %s" % (i, b["id"], int(b["age_min"]), b["title"]))
        if len(beads) > PAUSE_NOTE_OLDEST_N:
            lines.append("  (+%d outra(s) com a mesma causa)" % (len(beads) - PAUSE_NOTE_OLDEST_N))
        lines += [
            "",
            "Nota #%d para esta causa. Backoff desta nota: 1h/4h/12h." % ordinal,
            "",
            "LIMITE: é UMA leitura, deste ciclo. Passo de fórmula e pool demand (gc.kind / gc.step_ref / "
            "gc.pool_demand) e tipos que não são de história seguem despachando com o disco baixo e, "
            "se pararem, alarmam por conta própria. A bead com o label node:ok (a que o nó leva) não é "
            "segurada por este disco, que é o do mini: fica fora desta nota e alarma por conta própria; o "
            "reconciliador não sabe, bead a bead, se a passada só-nó do Pilot leva uma dog do HQ (ga-*) ou "
            "uma bead de WA (PILOT_WA_NODE_ROUTE=auto) sem esse label — essas entram aqui como se fossem "
            "do mini. Quando o disco voltar acima do piso, cada bead que seguir parada volta a alarmar "
            "sozinha ('dispatch failing').",
            "",
            "CONFERIR:",
            "1. df -m /private/var/vm — o disco livre agora (o mesmo caminho da lib).",
            "2. dolt-disk-floor-guard / disk-ballast-guard: quem já está liberando espaço.",
            "3. cat %s — o Pilot gravou a pausa 'disk floor'?" % PILOT_SWEEP_PAUSE_STATE_FILE,
        ]
        body = "\n".join(lines) + "\n"

        if _do_mail_mayor is not None:
            sent = bool(_do_mail_mayor(subject, body))
        else:
            proc = _sh([GC_BIN, "mail", "send", MAYOR_ADDR, "-s", subject, "-m", body, "--notify"],
                       timeout=45)
            sent = proc is not None and getattr(proc, "returncode", 1) == 0
        if not sent:
            _log("WARN: disk-low mail to %s FAILED for %d bead(s) — state still recorded, "
                 "so the next note is due only after the backoff" % (MAYOR_ADDR, len(beads)))

        bucket[DISK_LOW_CAUSE_KEY] = {"last": now, "count": ordinal}

    def _flush_pause(self, state):
        """Send the one pause-cause note for this cycle's folded beads, if the backoff allows it."""
        if not self.items:
            return
        now = self.now
        beads = sorted(self.items.values(), key=lambda b: (-b["age_min"], b["id"]))
        self.items = {}
        head = beads[0]   # widest wait window → the headline numbers come from it

        bucket = state.setdefault("pause_cause", {})
        raw = bucket.get(PAUSE_CAUSE_KEY)
        last, count = 0.0, 0
        if isinstance(raw, dict):
            try:
                last, count = float(raw.get("last", 0.0)), int(raw.get("count", 0))
            except (TypeError, ValueError):
                # Corrupt record: "no prior note" — a visible note beats an exception that
                # aborts the cycle (same rule as _alarm_capacity_wait).
                last, count = 0.0, 0

        if (now - last) < _alarm_backoff_sec(count):
            _log("  pause-cause backoff active (count=%d, last %.0fmin ago, next in >=%.0fmin) "
                 "— %d bead(s) folded, no note" % (
                 count, (now - last) / 60.0,
                 (_alarm_backoff_sec(count) - (now - last)) / 60.0, len(beads)))
            return

        ordinal = count + 1
        reasons = ", ".join("%s %d" % (r, n) for r, n in sorted(
            head["by_reason"].items(), key=lambda kv: (-kv[1], kv[0])))
        _log("PAUSE-CAUSE (common cause, not a per-bead dispatch failure): %d bead(s) | oldest "
             "%s %.0fmin | %d/%d sweeps paused (%s) | ordinal=%d" % (
             len(beads), head["id"], head["age_min"], head["paused"], head["total"],
             reasons, ordinal))

        if DRY_RUN:
            _log("DRY_RUN: would send the pause-cause note for %d bead(s) (ordinal=%d)" % (
                 len(beads), ordinal))
            return  # no state update, no mutations

        subject = ("Reconciler: Pilot pausado em %d/%d sweeps (%s) — %d bead(s) esperando "
                   "(mais antiga %s, %dmin) — causa comum atribuída, 1 nota por causa%s" % (
                   head["paused"], head["total"], reasons, len(beads), head["id"],
                   int(head["age_min"]), "" if ordinal == 1 else " (repeat #%d)" % ordinal))
        lines = [
            "APPROVED-STATE-RECONCILER: Pilot PAUSADO — causa comum de %d bead(s) esperando" % len(beads),
            "(uma nota por CAUSA, não uma por bead)",
            "",
            "Causa: o Pilot pausou o sweep inteiro de propósito em %d dos últimos %d sweeps "
            "logados (%d%%) durante a espera da bead mais antiga (%s, %dmin). Motivos: %s." % (
                head["paused"], head["total"], 100 * head["paused"] // head["total"],
                head["id"], int(head["age_min"]), reasons),
        ]
        disk_n, disk_text = _disk_wait(head["by_reason"], self._records[2] if self._records else None)
        if disk_text:
            lines.append("Disco: %d desses sweeps foram o disk floor (a passada só-nó conta: o mini abaixo do "
                         "piso não recebe despacho por desenho, só o que vai ao nó anda) — %s." % (disk_n, disk_text))
        lines.append(
            "Beads: %d, cada uma medida na PRÓPRIA janela de espera (só entra quem teve ≥%d%% dos "
            "sweeps pausados, com no mínimo %d sweeps logados). As %d mais antigas:" % (
                len(beads), PAUSE_COMMON_MIN_PCT, PAUSE_COMMON_MIN_SWEEPS, PAUSE_NOTE_OLDEST_N))
        for i, b in enumerate(beads[:PAUSE_NOTE_OLDEST_N], 1):
            lines.append("  %d. %s — %dmin — pausado %d/%d — %s" % (
                i, b["id"], int(b["age_min"]), b["paused"], b["total"], b["title"]))
        if len(beads) > PAUSE_NOTE_OLDEST_N:
            lines.append("  (+%d outra(s) com a mesma causa)" % (len(beads) - PAUSE_NOTE_OLDEST_N))
        lines += [
            "",
            "Nota #%d para esta causa." % ordinal,
            "",
            "O QUE É: sweep pausado é um ciclo em que o Pilot não despacha NADA (pressão de RAM, "
            "cota 5h, quiet hours, drain window, disk floor ou yield cross-stage); a passada só-nó do "
            "disk floor conta porque nada vai ao mini, só o que vai ao nó. Estas beads passaram por "
            "todos os filtros de supressão do reconciliador e seguem sem despachar (a idade de "
            "cada uma está na lista); antes desta nota cada uma mandava o próprio alarme "
            "'dispatch failing' com a MESMA causa. Backoff desta nota: 1h/4h/12h.",
            "LIMITE: o Pilot também rodou sweeps normais nesta janela — a pausa explica PARTE da "
            "espera, não prova que nenhuma bead tenha, além dela, uma falha de despacho própria. "
            "Se a pausa cair abaixo de %d%% dos sweeps, cada bead que seguir parada volta a "
            "alarmar sozinha ('dispatch failing'). A bead com o label node:ok (a que o nó leva) não "
            "entra na conta da passada só-nó e alarma por conta própria; o reconciliador não sabe, "
            "bead a bead, se o nó tem vaga para uma dog do HQ sem esse label." % PAUSE_COMMON_MIN_PCT,
            "",
            "CONFERIR (só se a espera parecer longa demais):",
            "1. cat %s — a pausa está ativa agora? qual motivo?" % PILOT_SWEEP_PAUSE_STATE_FILE,
            "2. grep 'Pilot sweep complete' .gc/logs/pilot-dispatcher.log | tail -60 — a "
            "distribuição dos motivos.",
            "3. RAM, cota 5h e quiet hours passam sozinhas; yield cross-stage é fila do gate "
            "(gate_queue_backlog), não do despacho.",
            "Fonte: linhas 'Pilot sweep complete: dispatched=0 (paused|deferred: ...)' de "
            ".gc/logs/pilot-dispatcher.log.",
        ]
        body = "\n".join(lines) + "\n"

        if _do_mail_mayor is not None:
            sent = bool(_do_mail_mayor(subject, body))
        else:
            proc = _sh([GC_BIN, "mail", "send", MAYOR_ADDR, "-s", subject, "-m", body, "--notify"],
                       timeout=45)
            sent = proc is not None and getattr(proc, "returncode", 1) == 0
        if not sent:
            # State is recorded either way (a dead mail path is not retried every cycle), but
            # never SILENTLY: the reader of this log must be able to see the note did not go out.
            _log("WARN: pause-cause mail to %s FAILED for %d bead(s) — state still recorded, "
                 "so the next note is due only after the backoff" % (MAYOR_ADDR, len(beads)))

        bucket[PAUSE_CAUSE_KEY] = {"last": now, "count": ordinal}


# ── reclaim-exhausted note (ga-ag16) ──────────────────────────────────────────
def _alarm_reclaim_exhausted(rig_root, bead, reclaim_count, now, state):
    """Emit a ONE-TIME 'reclaim-exhausted' note for a bead at/above RECLAIM_CAP.

    Distinct from _alarm_starving: this is explicitly NOT "dispatch path failing" —
    the pilot correctly backed off after RECLAIM_CAP failed reclaim attempts.
    inflight-reclaim-guard already escalates (gate:needs-human + a "[POOL-ZOMBIE-
    ESCALATED]" mail) the moment reclaim-count crosses the cap — see do_escalate()
    in inflight-reclaim-guard.py. This function does NOT re-mail; it leaves a
    comment + ledger entry for reconciler-side audit trail, and — unlike
    _alarm_starving's ALARM_COOLDOWN_SEC re-fire — never repeats for the same
    bead_id (no cooldown expiry; only pruned after 7 days like other state).
    """
    bead_id = bead.get("id") or bead.get("issue_id") or ""
    if not bead_id:
        return

    if bead_id in state.get("reclaim_exhausted", {}):
        return  # already noted once — never repeat (this is not a recurring alarm)

    title = (bead.get("title") or bead.get("name") or "?")[:80]
    _log("RECLAIM-EXHAUSTED (not dispatch-failing): %s | reclaim=%d/%d | %s" % (
         bead_id, reclaim_count, RECLAIM_CAP, title))

    if DRY_RUN:
        _log("DRY_RUN: would note reclaim-exhausted %s (reclaim=%d)" % (bead_id, reclaim_count))
        return  # no state update, no mutations

    note = (
        "approved-state-reconciler: reclaim-exhausted (%d/%d) — the pilot correctly "
        "backed off after repeated failed reclaims; this is NOT a dispatch failure. "
        "inflight-reclaim-guard should already have escalated this bead "
        "(gate:needs-human). Needs re-route/human triage, not a re-dispatch retry."
    ) % (reclaim_count, RECLAIM_CAP)
    _do_comment_add(rig_root, bead_id, note)

    _arc_ledger("human-touch", {
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "source_daemon": "approved-state-reconciler",
        "stage": "reclaim-exhausted",
        "bead_id": bead_id,
        "reclaim_count": reclaim_count,
        "rig_root": rig_root,
    }, fail_open=True)

    notify_msg = ("RECLAIM-EXHAUSTED (not dispatch-failing): bead %s reclaimed %d/%d "
                  "times, pilot backed off — needs re-route/human, not re-dispatch" % (
                  bead_id, reclaim_count, RECLAIM_CAP))
    if _do_notify is not None:
        _do_notify(notify_msg, 2)
    else:
        _sh([NOTIFY_BIN, "-t", "Reclaim exhausted", "-p", "2", notify_msg], timeout=10)

    state.setdefault("reclaim_exhausted", {})[bead_id] = now


# ── branch-stranded alert (ga-32u6s) ────────────────────────────────────────────
def _alarm_branch_stranded(rig_root, bead, repo, ref, age_days, now, state):
    """ONE-TIME mail + pilot:orphan-branch label for a bead whose crew/fix branch
    is a stranded orphan: built, unmerged into origin/main, idle past
    BRANCH_STRANDED_STALE_HOURS, unassigned.

    WHY THIS EXISTS (ga-32u6s / wa-juety: 6 days, 83h starving): _filter_built
    (packs/town-deltas/assets/pilot-dispatcher.sh:2148-2175) drops a candidate
    from the dispatch pool FOREVER the moment a matching crew/fix branch merely
    EXISTS — no merge check, no age check, no live-owner check. Pilot's own
    smarter classifier for exactly this situation (_beadid_branch_signal's
    'orphan' verdict, ga-8jxe1, pilot-dispatcher.sh:3065) only ever runs inside
    dispatch_one(), on a candidate that already SURVIVED _filter_built — so for
    the precise case ga-8jxe1 was built to fix, its own classifier is
    unreachable, and the bead never gets pilot:orphan-branch or any other
    signal. This reconciler-side check is an independent backstop that does
    not depend on ever reaching dispatch_one: it reuses the SAME branch-probe
    shape (_real_has_built_branch/_ownership_guard_repos, ga-tkcam) already
    proven correct here, adds the merge-ancestry + age checks ga-8jxe1 already
    validated as the right judgment call, and — critically — actually fires an
    alert instead of silently relying on a label nobody applied.

    Distinct from _alarm_starving: NOT "dispatch path failing". The branch is
    real, finished (or at least real) work sitting unmerged; the correct next
    step is a human triage call (re-anchor vs rebuild vs abandon per the bead's
    own text), not a re-dispatch retry. Like _alarm_reclaim_exhausted, this
    mails/labels ONCE per bead rather than repeating on ALARM_COOLDOWN_SEC —
    the diagnosis doesn't change cycle to cycle until a human acts on it, and
    pilot:orphan-branch (shared vocabulary with ga-8jxe1's own labeling) keeps
    the state durably queryable (`bd list -l pilot:orphan-branch`) without a
    repeat alarm. Never touches the branch itself — deleting it would destroy
    real unmerged work; that decision is explicitly out of scope here.
    """
    bead_id = bead.get("id") or bead.get("issue_id") or ""
    if not bead_id:
        return
    if bead_id in state.get("branch_stranded", {}):
        return  # already alerted once — never repeat

    title = (bead.get("title") or bead.get("name") or "?")[:80]
    repo_name = os.path.basename(repo.rstrip("/")) or repo
    _log("BRANCH-STRANDED (not dispatch-failing): %s | ref=%s | repo=%s | age=%.1fd | %s" % (
         bead_id, ref, repo_name, age_days, title))

    if DRY_RUN:
        _log("DRY_RUN: would alert branch-stranded %s (ref=%s, age=%.1fd)" % (
             bead_id, ref, age_days))
        return  # no state update, no mutations

    subject = ("Reconciler: bead %s has an UNMERGED BUILD BRANCH stranded %dd "
               "— needs re-anchor decision" % (bead_id, int(age_days)))
    body = (
        "APPROVED-STATE-RECONCILER: branch stranded, not a dispatch failure\n\n"
        "Bead: %s — %s\n"
        "Branch: %s (repo %s), last commit ~%.1f days ago, NOT merged into origin/main\n"
        "Bead is unassigned, not flowing, no open gate marker, no formal block "
        "(see approved-state-reconciler's earlier checks this cycle).\n\n"
        "DIAGNOSTICO: trabalho pronto e nao mergeado em %s; decida re-anchor vs "
        "rebuild vs abandon.\n\n"
        "Este NAO e um caso de \"dispatch path failing\": _filter_built "
        "(pilot-dispatcher.sh) veta a candidatura deste bead permanentemente so por "
        "a branch existir, sem checar merge/idade/dono — entao o classificador "
        "inteligente que o Pilot ja tem para essa situacao (ga-8jxe1, "
        "_beadid_branch_signal em dispatch_one()) nunca chega a rodar nele.\n\n"
        "Nao feche nem apague a branch automaticamente — ela pode conter o "
        "entregavel inteiro. Rotulo pilot:orphan-branch aplicado neste bead; "
        "consultavel via `bd list -l pilot:orphan-branch`.\n"
    ) % (bead_id, title, ref, repo_name, age_days, ref)

    notify_msg = ("BRANCH STRANDED: bead %s tem branch %s pronta, nao mergeada ha "
                  "~%.0fd, sem dono — decisao de re-anchor/rebuild/abandon precisa "
                  "de humano" % (bead_id, ref, age_days))

    _arc_ledger("human-touch", {
        "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "source_daemon": "approved-state-reconciler",
        "stage": "branch-stranded",
        "bead_id": bead_id,
        "branch": ref,
        "repo": repo_name,
        "age_days": round(age_days, 1),
        "rig_root": rig_root,
    }, fail_open=True)

    if _do_notify is not None:
        _do_notify(notify_msg, 3)
    else:
        _sh([NOTIFY_BIN, "-t", "Branch stranded", "-p", "3", notify_msg], timeout=10)

    if _do_mail_mayor is not None:
        _do_mail_mayor(subject, body)
    else:
        _sh([GC_BIN, "mail", "send", MAYOR_ADDR, "-s", subject, "-m", body, "--notify"],
            timeout=45)

    _do_label_add(rig_root, bead_id, "pilot:orphan-branch")

    state.setdefault("branch_stranded", {})[bead_id] = now


# ── built-bead index ──────────────────────────────────────────────────────────
def _gate_marker_source_beads():
    """Set of bead ids that an OPEN quality-gate-marker points at (label source-bead:<id>).
    Such a bead is BUILT and awaiting the gate — PAST the dispatch stage — so the starve
    alarm must skip it: a built-but-still-story:approved bead is NOT a dispatch failure.
    (A marker can even be orphaned by the HQ-only gate scan — ga-pnugy — leaving the bead
    story:approved forever; that is a GATE bug, not a dispatch failure.)

    Markers are ALWAYS created in the HQ store (CITY), never in a rig's own store —
    quality-gate-guard.sh:1517 always runs `bd -C "$GC_CITY" label add "$MARKER_ID"
    "source-bead:$BEAD_ID"` regardless of which rig the source bead lives in. Query CITY
    once per cycle — NOT rig_root: the original implementation queried rig_root and so
    could never find a marker for any non-HQ rig bead (a rig store never holds a
    quality-gate-marker row), making built_ids silently always-empty for every
    whatsapp_automation/property_scrapers bead since this check was introduced — its own
    motivating example (wa-huo0d) would never have matched (ga-6927).

    Returns None on query/parse error — the caller MUST treat None as "unknown, not
    confirmed empty" and fail toward NOT alarming, mirroring the existing _bd_approved
    convention (None = query error, distinct from a genuinely empty result) rather than
    the old "empty set on error" behavior. Collapsing "query failed" into "empty set" is
    exactly the error-vs-empty conflation this bug is about: an unreadable marker query
    says nothing about whether a bead is built, so it must not silently license the starve
    alarm (root-class:error-vs-empty)."""
    if _bd_gate_markers is not None:
        rows = _bd_gate_markers()          # test seam
    else:
        # ga-xwza2: routed through the read-cache shim — informational membership
        # check (which beads have a BUILT marker), computed once per 30min cycle;
        # nothing in this cycle writes then re-reads this exact query.
        # --include-infra (ga-vm20x, Mayor 07/08): markers are born --ephemeral
        # (INFRA), hidden from `bd list` by default under bd 1.1.0 — without
        # this flag a genuinely-built bead reads as having no marker, which
        # (per the docstring above) risks licensing a false starve alarm.
        r = _sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", "--include-infra",
                 "-l", "type:quality-gate-marker",
                 "--json", "-n", "200"], timeout=BD_TIMEOUT)
        if r is None or r.returncode != 0:
            return None
        rows = _parse_bd_json(r.stdout, strict=True)
    if rows is None:
        return None
    out = set()
    for m in (rows or []):
        if not isinstance(m, dict):
            continue
        if (m.get("status") or "open") == "closed":
            continue
        for lab in _get_labels(m):
            if lab.startswith("source-bead:"):
                out.add(lab[len("source-bead:"):])
    return out


# ── gate-queue backlog (ga-dbfm9) ──────────────────────────────────────────────
# _gate_queue_depth/_gate_queue_throughput/_gate_queue_suppress_reason/
# _gate_queue_body_line extracted to gate_queue_backlog.py (ga-ahn3v) — the same
# mechanism also confirmed and adopted by throughput-stall-watchdog.py (ga-u2u8z).
# Imported above; call sites below are unchanged.


# ── pilot dispatch-queue position (ga-tky97) ──────────────────────────────────
def _read_pilot_dispatchable(now):
    """Return the parsed pilot-dispatchable.json contract dict, or None if the
    file is missing, unreadable, malformed, or past its own ttl_seconds.

    Contract (packs/town-deltas/assets/pilot-dispatcher.sh, _pilot_emit_dispatchable):
      {"generated_at": "<ISO8601 UTC>", "ttl_seconds": <int>, "count": <int>,
       "items": [ {"id","title","type","rig","priority","created_at","assignee",
                   "store"}, … ]}
    `items` is pre-sorted in the SAME dispatch order (priority, created_at, id)
    the Pilot's real sweep uses, across every store — this reads that queue, it
    does not re-derive or guess at ordering.

    A stale/missing/malformed file means "cannot confirm queue position", NEVER
    "queue is empty" (root-class:error-vs-empty, same convention as every other
    None-on-error helper in this file) — callers must treat None as unmeasured,
    never as "bead not queued".
    """
    if _read_pilot_dispatchable_file is not None:
        return _read_pilot_dispatchable_file()   # test seam
    try:
        with open(PILOT_DISPATCHABLE_FILE) as f:
            data = json.load(f)
    except Exception:
        return None
    if not isinstance(data, dict) or not isinstance(data.get("items"), list):
        return None
    gen = data.get("generated_at") or ""
    ttl = data.get("ttl_seconds")
    if not gen or not isinstance(ttl, (int, float)):
        return None
    try:
        gen_epoch = datetime.datetime.strptime(
            gen[:19], "%Y-%m-%dT%H:%M:%S").replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except Exception:
        return None
    if (now - gen_epoch) > ttl:
        return None
    return data


def _pilot_dispatchable_unreadable_reason(now):
    """Classify WHY _read_pilot_dispatchable(now) returned None this cycle
    (ga-abfcdz) — mirrors pilot-dispatcher.sh's _pilot_ram_pressure_unreadable()
    convention: a companion classifier, duplicated rather than shared, kept
    pure so a caller can log/render WHICH failure mode occurred without
    changing _read_pilot_dispatchable's existing dict-or-None contract
    (already relied on by every other caller and by the embedded selftest's
    _read_pilot_dispatchable_file seam).

    Returns one of "absent" (file does not exist), "malformed" (exists but
    fails a shape/field/timestamp check), "stale" (parses fine but
    now - generated_at > ttl_seconds), or None (file reads fresh and valid —
    a caller that already knows _read_pilot_dispatchable(now) returned None
    this same cycle should never see this, but None is returned rather than
    guessing if called out of that context).

    WHY the distinction matters (root-class:error-vs-empty): "absent" means
    the Pilot's own emit never ran at all — a real anomaly. "stale" is, as of
    ga-abfcdz, the COMMON, non-anomalous state (the write-side TTL was
    raised to 1800s specifically because real emission intervals run
    673-1394s — even after that fix, an occasional abnormally slow sweep can
    still legitimately go stale). Collapsing both into one "missing/stale/
    unreadable" phrase told the same false story either way: it could not
    say whether the writer is broken or just running a bit slow this cycle.

    ga-abfcdz gate-fix 1 (found live, in this function's OWN selftest run):
    when _read_pilot_dispatchable_file is stubbed (the OLD, still-common
    seam style — a scenario simulating dict-or-None abstractly, with no
    fixture file on disk at all) but no reason-seam was set for that same
    scenario, falling through to a REAL open() here read whatever this
    process's PILOT_DISPATCHABLE_FILE actually resolves to — on a live Gas
    Town machine, that can be the ACTUAL production file, making this
    "classifier" itself a source of non-hermetic, environment-dependent test
    results (the exact silent-guess shape this function exists to prevent,
    reproduced in its own harness). Treat "main seam stubbed, no reason-seam"
    as reason genuinely UNKNOWN (None) rather than guessing via uncontrolled
    I/O — callers already fall back to the old generic phrasing when this
    returns None, so every pre-existing scenario keeps its exact prior
    behavior untouched.
    """
    if _pilot_dispatchable_reason_file is not None:
        return _pilot_dispatchable_reason_file()   # test seam
    if _read_pilot_dispatchable_file is not None:
        return None   # main reader stubbed abstractly; no real file to classify
    try:
        with open(PILOT_DISPATCHABLE_FILE) as f:
            data = json.load(f)
    except FileNotFoundError:
        return "absent"
    except Exception:
        return "malformed"
    if not isinstance(data, dict) or not isinstance(data.get("items"), list):
        return "malformed"
    gen = data.get("generated_at") or ""
    ttl = data.get("ttl_seconds")
    if not gen or not isinstance(ttl, (int, float)):
        return "malformed"
    try:
        gen_epoch = datetime.datetime.strptime(
            gen[:19], "%Y-%m-%dT%H:%M:%S").replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except Exception:
        return "malformed"
    if (now - gen_epoch) > ttl:
        return "stale"
    return None


_PILOT_DISPATCHABLE_REASON_TEXT = {
    "absent": "MISSING (file does not exist — the Pilot's own emit may not be running)",
    "malformed": "MALFORMED (exists but failed a shape/field/timestamp check — possible corruption)",
    "stale": "STALE (past its own ttl_seconds — the Pilot may simply be mid-sweep; see PILOT_DISPATCHABLE_TTL in pilot-dispatcher.sh)",
}


# ga-ndh7jm: MEASURED (15/15 consecutive real sweep-to-sweep intervals, read
# from pilot-dispatcher.log's per-sweep "Dolt health OK/SATURATED/UNREADABLE"
# marker — logged moments before this file's own write on every sweep, so
# consecutive marker timestamps are a direct proxy for this file's real
# write-to-write cadence): 731 713 759 736 706 641 644 640 648 641 755 729
# 702 711 737 seconds — every single one exceeds the old 600s default, same
# bug class ga-abfcdz just fixed for PILOT_DISPATCHABLE_TTL (this file is
# written a few cheap checks after that one, within the same sweep, so the
# two share essentially the same cadence). Raised to 1800s to match
# PILOT_DISPATCHABLE_TTL exactly — same convention (600s == one nominal
# StartInterval, still a fixed Python-side constant rather than a field in
# the JSON, since this state is a single flag, not a queue the writer might
# reasonably want to tune per-call), same margin reasoning (~2.5x the
# measured median, comfortably above the measured max, while still going
# stale if a sweep is genuinely abnormal).
PILOT_SWEEP_PAUSE_TTL_SEC = 1800


def _read_pilot_sweep_pause_state(now):
    """Return the parsed pilot-sweep-pause-state.json dict, or None if the
    file is missing, unreadable, malformed, or older than
    PILOT_SWEEP_PAUSE_TTL_SEC.

    Contract (packs/town-deltas/assets/pilot-dispatcher.sh,
    _pilot_write_sweep_pause_state): {"active": bool, "reason": str,
    "detail": str, "at": "<ISO8601 UTC>"}. Written on EVERY sweep that
    reaches the quota/cross-stage checks — active=true at the two whole-
    sweep-pause exit points (ga-x3nmz, ga-d0hz3), active=false once a sweep
    proceeds past both without pausing — so a stale file (past the TTL)
    means the Pilot hasn't run a sweep recently at all, not "confirmed not
    paused right now".

    A stale/missing/malformed file means "cannot confirm sweep-pause state",
    NEVER "confirmed not paused" (root-class:error-vs-empty, same convention
    as _read_pilot_dispatchable) — callers must treat None as unmeasured.
    """
    if _read_pilot_sweep_pause_state_file is not None:
        return _read_pilot_sweep_pause_state_file()   # test seam
    try:
        with open(PILOT_SWEEP_PAUSE_STATE_FILE) as f:
            data = json.load(f)
    except Exception:
        return None
    if not isinstance(data, dict) or "active" not in data:
        return None
    at = data.get("at") or ""
    if not at:
        return None
    try:
        at_epoch = datetime.datetime.strptime(
            at[:19], "%Y-%m-%dT%H:%M:%S").replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except Exception:
        return None
    if (now - at_epoch) > PILOT_SWEEP_PAUSE_TTL_SEC:
        return None
    return data


def _pilot_sweep_pause_suppress_reason(sweep_pause_state):
    """Suppress reason if the Pilot's LAST sweep (within TTL) deliberately
    paused the WHOLE sweep — quota-limited (ga-x3nmz) or cross-stage yield
    to a congested Gate (ga-d0hz3) — else None (ga-nq0jo).

    ROOT CAUSE (ga-sb11i.4, 2026-08-14 10:37-10:42): _alarm_starving had no
    signal for "did the Pilot even attempt to dispatch this cycle at all."
    A perfectly healthy, front-of-queue bead alarmed "dispatch path failing"
    while the Pilot was deliberately yielding to a congested Gate — dispatch
    was working exactly as designed (backpressure, ga-d0hz3), same failure
    shape as ga-tky97's queue-position false positive, one level up: this
    checks whether the Pilot ran AT ALL, not where in its queue a bead sits.
    Checked FIRST among the measurement-based suppressions in
    _process_store() — cheaper than the per-bead queue-position/gate-depth
    checks, and if the whole sweep paused, it explains EVERY starving bead
    identically, so there's nothing more specific to learn by checking the
    others first.

    Returns None (do NOT suppress — fall through to the other checks, and
    possibly the alarm) when:
      - sweep_pause_state is None (file missing/stale/unreadable — an
        unmeasured pause state must never license a suppression,
        root-class:error-vs-empty, same discipline as every sibling
        suppress-reason function in this file)
      - sweep_pause_state["active"] is not True (the Pilot's last sweep
        within the TTL window ran normally — confirmed NOT paused, so this
        check has nothing to explain the wait with)

    A reason string (suppress) only when the state was measured, fresh, and
    positively says the Pilot paused — never a default.
    """
    if sweep_pause_state is None:
        return None
    if sweep_pause_state.get("active") is not True:
        return None
    reason = sweep_pause_state.get("reason") or "unspecified"
    detail = sweep_pause_state.get("detail") or ""
    at = sweep_pause_state.get("at") or "?"
    return ("Pilot's último sweep (%s) pausou o sweep inteiro deliberadamente "
            "(%s%s) — despacho saudável, não é falha" % (
            at, reason, (": " + detail) if detail else ""))


# ── gate focus mode (ga-pfnfr5) ───────────────────────────────────────────────
# While the gate is the bottleneck (gate-focus-mode.sh, ga-kqa08j: ON when the gate queue is deep,
# OFF when it has drained — the thresholds are that script's, and have already been retuned once)
# the Pilot hands a session ONLY to a bead of the fix class — a decision by Athos (07/10), not a
# failure. This reconciler did not know the mode existed, so a new build held
# back by it looked like "buildable bead starving — dispatch failing" (ga-9t9acg.11 1737 min and
# 1908 min on 07/10, wa-xmr1fw.2.2 154 min on 13/10: the same false alarm three times).
#
# The label set below is the predicate of the focus clause in _filter_candidates
# (pilot-dispatcher.sh) and of the `focus_fix` field of its dispatchable emit — keep the three
# in sync. A bead that carries one of them is NOT held by the mode, so a starve on it is real.
GATE_FOCUS_FIX_LABELS = (park_labels.GATE_NEEDS_FIX_LABEL, "origem:auto-healer-notify",
                         "impacto:dano-ao-vivo")
GATE_FOCUS_FIX_PREFIX = "gate:fix-attempt:"


def _is_gate_focus_fix(labels):
    """True if `labels` (a frozenset from _get_labels) put the bead in the focus mode's fix class."""
    return any(l in GATE_FOCUS_FIX_LABELS or l.startswith(GATE_FOCUS_FIX_PREFIX) for l in labels)


def _read_gate_focus(now):
    """The gate focus mode as {"active": bool, "depth": str}, or None when it cannot be told.

    Asks gate-focus-lib.sh (gate_focus_active) instead of parsing gate-focus.state here: what
    counts as fresh (GATE_FOCUS_STALE_S) and as unknown lives in ONE place, the one the Pilot
    reads too. `now` goes to the lib as GATE_FOCUS_NOW so staleness is judged against this
    cycle's clock, like every other reader in this file.

    Three answers, never two (root-class:error-vs-empty): ON, OFF, and None = NÃO MEDIDO. None
    covers everything that is not a clean 0/1 from the lib — state file missing, corrupt or
    stale (the lib says "unknown"), lib missing or not sourceable, bash failing or timing out,
    output that is not 0/1. Callers must read None as "cannot confirm the mode is on", never as
    OFF-confirmed and never as ON: it neither licenses a suppression nor is reported as a fact.
    """
    if _read_gate_focus_file is not None:
        return _read_gate_focus_file()   # test seam
    script = ('export GATE_FOCUS_NOW="$2" GATE_FOCUS_STATE_FILE="$3"; '
              '. "$1" || exit 97; gate_focus_active; printf " "; gate_focus_depth')
    # vazio → n/a (a missing state file is "unknown" for the lib, not an empty answer);
    # falhou/ilegível → None (NÃO MEDIDO: no suppression, the alarm says it did not know)
    r = _sh(["bash", "-c", script, "gate-focus", GATE_FOCUS_LIB, str(int(now)),
             GATE_FOCUS_STATE_FILE], timeout=10)
    if r is None or r.returncode != 0:
        return None
    parts = (r.stdout or "").split()
    if not parts or parts[0] not in ("0", "1"):
        return None
    depth = parts[1] if len(parts) > 1 and parts[1].isdigit() else ""
    return {"active": parts[0] == "1", "depth": depth}


def _gate_focus_suppress_reason(gate_focus, labels):
    """Suppress reason when the gate focus mode is MEASURED ON and the bead is not of the fix
    class — its wait is the mode doing what Athos asked, not a dispatch failure — else None.

    None (do NOT suppress; fall through to the other checks and possibly the alarm) when:
      - gate_focus is None (NÃO MEDIDO: an unmeasured mode must never license a suppression);
      - the mode is measured OFF (it explains nothing);
      - the bead is of the fix class (the mode lets it through, so a starve on it is real).
    The 24 h "focus has lasted too long" escalation is gate-focus-mode.sh's own; repeating it
    here per bead would be the same alarm N times.
    """
    if gate_focus is None or gate_focus.get("active") is not True:
        return None
    if _is_gate_focus_fix(labels):
        return None
    return ("modo foco do gate LIGADO (fila=%s) — build NOVA pausada por decisão (ga-kqa08j), só "
            "conserto despacha; este bead não é da classe conserto, então a espera é "
            "intencional, não falha de despacho" % (gate_focus.get("depth") or "?"))


def _gate_focus_body_line(gate_focus, labels):
    """The alarm-body line for the gate focus mode: which of its three states this alarm is in.
    By the time an alarm fires the mode did not explain the wait — either it is OFF, it let this
    bead through, or nobody could tell; the line says which, so the reader does not have to
    guess whether the mode was ruled out (the "NÃO MEDIDO" wording matches cap_line's)."""
    if gate_focus is None:
        return ("Modo foco do gate: NÃO MEDIDO — gate-focus.state ausente, ilegível ou velho "
                "(ou a lib não respondeu); o Pilot lê isso como DESLIGADO, mas se o modo estiver "
                "ligado de fato esta espera pode ser a pausa por decisão (só conserto despacha).")
    if gate_focus.get("active") is True:
        depth = gate_focus.get("depth") or "?"
        if _is_gate_focus_fix(labels):
            return ("Modo foco do gate: LIGADO (fila=%s), mas este bead é da classe conserto — o "
                    "modo não o segura, então não explica a espera." % depth)
        # _process_store suppresses this case before it gets here; a direct caller can still
        # reach it, and then the honest sentence is the opposite of the one above.
        return ("Modo foco do gate: LIGADO (fila=%s) e este bead NÃO é da classe conserto — o "
                "modo o segura, esta espera é provavelmente a pausa por decisão." % depth)
    return "Modo foco do gate: DESLIGADO (medido) — não explica a espera."


# ── token pace brake (ga-nx5cqvk.5) ───────────────────────────────────────────────
# Acima do ritmo semanal das 4 contas o Pilot não abre sessão para bead P3/P4 (nível 1) nem P2/P3/P4 (nível 2); P0/P1 nunca param (decisão 7 do
# Athos, 18/12, épico ga-nx5cqvk). token-pace-mode.py é o ÚNICO dono do nível (.gc/token-pace.state); aqui só se LÊ, pelo próprio `level` dele, para
# não haver segunda cópia da regra de "fresco" e de "unknown". Sem isto, a bead segurada pelo freio parece "buildable bead starving — dispatch failing"
# — o mesmo falso alarme que o modo foco do gate já causou 3 vezes (ga-pfnfr5).
TOKEN_PACE_PY = os.environ.get("TOKEN_PACE_PY", os.path.join(CITY, "packs/town-deltas/assets/token-pace-mode.py"))


def _read_token_pace(now):
    """The token pace brake as {"level": 1|2|0}, or None when it cannot be told.

    Three answers, never two: LIGADO (1/2), solto (0) and None = NÃO MEDIDO. None covers everything that is not a clean 0/1/2 from
    `token-pace-mode.py level` — script missing, python failing or timing out, `unknown` (state missing, corrupt, stale or future-dated),
    output that is not 0/1/2. Callers read None as "cannot confirm the brake is on": it never licenses a suppression.
    """
    if _read_token_pace_file is not None:
        return _read_token_pace_file()   # test seam
    # vazio (nenhuma saída) -> None (NÃO MEDIDO); falhou/ilegível (python que não roda, rc != 0, `unknown`, texto torto) -> None, sem suprimir
    r = _sh(["env", "MTM_NOW=" + time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now)), "python3", "-I", TOKEN_PACE_PY, "level"], timeout=15)
    if r is None or r.returncode != 0:
        return None
    word = (r.stdout or "").strip()
    return {"level": int(word)} if word in ("0", "1", "2") else None


def _bead_priority_num(bead):
    """The bead's priority as a number, or None when it cannot be read (absent, null, text with no number, object).

    None is NOT P3: an unreadable priority never counts as pausable — a bead that might be P0 is not folded away for lack of data (the Pilot's
    token-pace filter reads it the same way: a number, or text "P3"/"3", and only within 0..9 — "inf", NaN and 99 are unreadable)."""
    pri = bead.get("priority")
    if isinstance(pri, bool):
        return None
    if isinstance(pri, str):
        t = pri.strip()
        t = t[1:] if t[:1] in ("P", "p") else t
        try:
            pri = float(t)
        except ValueError:
            return None
    if isinstance(pri, (int, float)) and 0 <= pri <= 9:     # `0 <= pri` is False for NaN and for inf, so those are unreadable too
        return pri
    return None


def _token_pace_suppress_reason(token_pace, bead):
    """Suppress reason when the token pace brake is MEASURED ON and this bead is of a priority it holds (P3+ at level 1, P2+ at level 2) — its wait
    is the brake doing what Athos asked, not a dispatch failure — else None.

    None (do NOT suppress; fall through to the other checks and possibly the alarm) when: token_pace is None (NÃO MEDIDO never licenses a
    suppression); the level is 0; the bead's priority is below the held class (P0/P1 always, P2 at level 1); the priority cannot be read.
    """
    if token_pace is None:
        return None
    level = token_pace.get("level")
    if level not in (1, 2):
        return None
    pri = _bead_priority_num(bead)
    floor = 3 if level == 1 else 2
    if pri is None or pri < floor:
        return None
    return ("freio de tokens LIGADO (nível %d) — P%g pausado por decisão (ga-nx5cqvk.5): o Pilot não abre sessão para %s; a espera é "
            "intencional, não falha de despacho" % (level, pri, "P3/P4" if level == 1 else "P2/P3/P4"))


# ── free disk under the floor (ga-4mxaa8) ─────────────────────────────────────
# 17/10 21:00-21:40, free disk under the floor: the pool probes hold every NEW STORY back (ga-09hfgh /
# ga-vln2py, pool-probe.sh) and the Pilot's disk floor pauses the sweep, yet this reconciler mailed 25+
# "STILL starving" alarms (repeat #2-#6), one per bead, for beads sitting deep in a ~190-item queue.
# What it knew about the disk was INDIRECT: the Pilot's last-sweep pause record, written once per sweep
# (11-40 min apart), so it is oldest exactly while the disk is falling — a record from before the drop
# says "not paused", a missing/stale one says nothing — and it never looked at the disk itself. This reads
# the disk directly, through the same lib the holders use, and folds the held beads into ONE note.
# (The 17/10 log lines were rotated out before this was looked at, so the exact path that let those beads
# through is not replayed from evidence; the lag above is a property of the code, not a reconstruction.)
#
# What the disk holds is a CLASS, not every bead: the lib's DISK_HOLD_NEW_STORIES_JQ. The beads it does
# NOT cover keep the ordinary alarm. Python copy below, with a parity scenario in --selftest that runs
# the lib's own jq text over a table of beads built from today's rule AND from every literal the lib's text
# names, so a story type or exemption key added to the lib fails here instead of drifting. And it is the
# MINI's disk: a bead the node takes (node:ok) is not held either, see _disk_hold_verdict.
DISK_HOLD_ISSUE_TYPES = ("task", "bug", "feature", "chore", "epic", "spike")
DISK_HOLD_EXEMPT_METADATA = ("gc.kind", "gc.step_ref", "gc.pool_demand")


def _read_disk_state():
    """The free disk as {"state": "ok"|"low", "free_mb": int, "floor_mb": int}, or None when it
    cannot be told. `floor_mb` is the new-work floor the lib itself reports (DISK_NEW_WORK_MIN_MB) —
    the one pool-probe.sh and the Pilot's disk floor use, so "low" here means what it means there.

    Asks disk-headroom-lib.sh (disk_free_mb + disk_state_of) instead of running df here: where the
    free space is read from, the floor, the kill switch and the override all live in ONE place.

    Three answers, never two (root-class:error-vs-empty): ok, low, and None = NÃO MEDIDO. None covers
    everything that is not a clean ok/low WITH a number: lib missing or not sourceable, bash failing or
    timing out, df unreadable (the lib then says "unknown"), output of any other shape. A caller must
    read None as "cannot confirm the disk is low", never as ok and never as low: it neither licenses
    a suppression nor is reported as a fact.
    """
    if _read_disk_state_file is not None:
        return _read_disk_state_file()   # test seam
    script = ('. "$1" || exit 97; f=$(disk_free_mb) || f=""; '
              'printf "%s %s %s" "$(disk_state_of "$f" "$DISK_NEW_WORK_MIN_MB")" "$f" "$DISK_NEW_WORK_MIN_MB"')
    # vazio → n/a (an empty reading is "unknown" for the lib, which prints no number: 2 words, not 3);
    # falhou/ilegível → None (NÃO MEDIDO: no suppression, the alarm says it did not know)
    r = _sh(["bash", "-c", script, "disk-headroom", DISK_LIB], timeout=10)
    if r is None or r.returncode != 0:
        return None
    parts = (r.stdout or "").split()
    if len(parts) != 3 or parts[0] not in ("ok", "low"):
        return None
    if not (re.fullmatch(r"[0-9]{1,9}", parts[1]) and re.fullmatch(r"[0-9]{1,9}", parts[2])):
        return None
    return {"state": parts[0], "free_mb": int(parts[1]), "floor_mb": int(parts[2])}


def _is_disk_held_story(bead):
    """True if the lib's hold covers THIS bead's type and marks: a NEW STORY — the lib's
    DISK_HOLD_NEW_STORIES_JQ keeps a bead only if its issue_type is not a story type, or it carries
    gc.kind / gc.step_ref / gc.pool_demand metadata (formula steps and pool demand keep flowing);
    anything else is held. Follows the jq to the letter, including where it reads a bead as "kept":
    a missing issue_type, and a metadata value that is neither null nor false (jq's `// ""`).
    Only the jq's class: whether the NODE takes the bead is _disk_hold_verdict()'s call.

    vazio → not held (no type = not a story, as in the jq); falhou/ilegível (metadata that is not an
    object) → NOT held either: a bead this cannot read keeps the ordinary alarm, never a silence.
    """
    # vazio (no issue_type, or one that is not a story type) → not held, as in the jq; falhou/ilegível
    # (a type that is not a string) → not in the tuple → not held: the ordinary alarm, never a silence
    if bead.get("issue_type") not in DISK_HOLD_ISSUE_TYPES:
        return False
    # vazio (no metadata) → {} → no exemption key → held; falhou/ilegível (metadata that is not an
    # object) → not held, same direction as above
    meta = bead.get("metadata")
    if meta is None:
        meta = {}
    if not isinstance(meta, dict):
        return False
    for k in DISK_HOLD_EXEMPT_METADATA:
        # vazio (key absent, null, false or "") → this key exempts nothing; any other value, of any
        # type, exempts (jq's `(.x // "") != ""`); a value that cannot be read as one of those
        # cannot exist in JSON, so there is no falhou/ilegível case left for this read
        v = meta.get(k)
        if v is not None and v is not False and v != "":
            return False
    return True


def _disk_hold_verdict(bead):
    """What the free disk under the floor does to THIS bead: "held" (a new story only the mini builds),
    "node" (the node takes it) or "not-story" (the lib's hold does not cover its type or marks).

    The disk is the MINI's. With PILOT_NODE_FIRST=on (the production plist) the Pilot answers a low disk
    with the node-only pass — "nada vai ao mini" — and the node's worktree and build do not spend that
    disk, so a bead the node takes is not held by it. This file cannot see, bead by bead, what that pass
    takes (the Pilot decides per sweep: a node verdict and a slot for an HQ dog bead, a probe for a WA
    bead), so "node" is the approximation _is_node_bead() already is for the pause note: the node:ok
    label. A node bead without it is counted as the mini's, and the disk note's LIMITE says so.

    One answer for both consumers — the suppression and the alarm body — so they cannot disagree.
    """
    if not _is_disk_held_story(bead):
        return "not-story"
    # vazio (no node:ok label, or no `labels` key: bd omits it when there are none) → the mini's, as in
    # _is_node_bead(); falhou/ilegível (labels that are neither a list nor text) → _get_labels() says
    # empty, so the mini's too: the bead is COUNTED in the disk note (named when among the oldest), never silently away
    return "node" if _is_node_bead(_get_labels(bead)) else "held"


def _disk_low_suppress_reason(disk, bead):
    """Suppress reason when the free disk is MEASURED under the floor and `bead` is a new story the
    holders keep back — its wait is the disk, not a dispatch failure — else None.

    None (do NOT suppress; fall through to the other checks and possibly the alarm) when:
      - disk is None (NÃO MEDIDO: an unmeasured disk must never license a suppression);
      - the disk is measured ok (it explains nothing);
      - the bead is not of the held class (formula step / pool demand / not a story type) or is the
        NODE's (node:ok): the mini's disk hold does not cover it, so a starve on it is real.
    """
    if disk is None or disk.get("state") != "low":
        return None
    if _disk_hold_verdict(bead) != "held":
        return None
    return ("disco livre %s MB abaixo do piso de %s MB — história nova segurada por desenho "
            "(pool probe + piso do Pilot, ga-vln2py), a espera é o disco, não falha de despacho"
            % (disk.get("free_mb"), disk.get("floor_mb")))


def _disk_body_line(disk, bead):
    """The alarm-body line for the free disk: which of its states this alarm is in. By the time an
    alarm fires the disk did not explain the wait — it is fine, it does not cover this bead, or nobody
    could tell; the line says which, so the reader does not have to guess whether the disk was ruled out."""
    if disk is None:
        return ("Disco livre: NÃO MEDIDO — a lib disk-headroom-lib.sh não respondeu ou o df não "
                "deu número; se o disco estiver abaixo do piso de fato, esta espera pode ser a retenção "
                "de história nova (pool probe + piso do Pilot).")
    free, floor = disk.get("free_mb"), disk.get("floor_mb")
    if disk.get("state") == "low":
        verdict = _disk_hold_verdict(bead)
        if verdict == "node":
            return ("Disco livre: %s MB, ABAIXO do piso de %s MB (medido), mas é o disco do MINI e este "
                    "bead é do nó (node:ok): a passada só-nó do Pilot não passa pelo mini — a retenção "
                    "por disco não o cobre, então não explica a espera." % (free, floor))
        if verdict == "not-story":
            return ("Disco livre: %s MB, ABAIXO do piso de %s MB (medido), mas este bead não é "
                    "história nova (passo de fórmula/pool demand ou tipo que não é de história) — a "
                    "retenção por disco não o cobre, então não explica a espera." % (free, floor))
        # _process_store folds this case into the disk note before it gets here; a direct caller can
        # still reach it, and then the honest sentence is the opposite of the ones above.
        return ("Disco livre: %s MB, ABAIXO do piso de %s MB (medido) e este bead é história nova — a "
                "retenção por disco o segura, esta espera é provavelmente o disco." % (free, floor))
    if isinstance(free, int) and isinstance(floor, int) and free < floor:
        # the lib said ok with the number under the floor: only its kill switch does that
        return ("Disco livre: %s MB, abaixo do número do piso (%s MB), mas a lib respondeu ok: o "
                "interruptor DISK_HEADROOM_ENABLED=0 está ligado NESTE processo (nunca em produção), então "
                "o piso não foi medido aqui — este número não diz se o disco explica a espera." % (free, floor))
    return ("Disco livre: %s MB, acima do piso de %s MB (medido) — não explica a espera. "
            "(Entre o piso e o piso do passo pesado do build, DISK_HEAVY_MIN_MB, o passo pesado ainda "
            "recusa, heavy-guard rc 75, mas o despacho não é segurado.)" % (free, floor))


def _pilot_queue_position(bead_id, dispatchable):
    """Return (index, total, ahead_by_priority) for bead_id within an already-
    read `dispatchable` dict (see _read_pilot_dispatchable), or None if
    `dispatchable` is None or bead_id isn't present in its items.

    `index` is the bead's 0-based position in the Pilot's own dispatch-ordered
    queue (0 = next to be dispatched); `ahead_by_priority` is a {priority: count}
    breakdown of the `index` items strictly ahead of it, used to render "atrás
    de N itens de prioridade maior (P0=a, P1=b)" in the suppression log line.
    """
    if dispatchable is None:
        return None
    items = dispatchable.get("items") or []
    for i, item in enumerate(items):
        if item.get("id") == bead_id:
            ahead = {}
            for prior in items[:i]:
                p = prior.get("priority")
                ahead[p] = ahead.get(p, 0) + 1
            return i, len(items), ahead
    return None


def _pilot_queue_suppress_reason(bead_id, dispatchable):
    """Suppress reason if the Pilot's OWN dispatch-ordered queue snapshot shows
    `bead_id` legitimately queued behind other work, else None (ga-tky97).

    ROOT CAUSE (mail ga-wisp-6ab3m74, alarm #3 for ga-m3n1x, 2026-08-02):
    _alarm_starving had no signal for WHERE in the Pilot's actual dispatch
    order a starving bead sits. ga-m3n1x — a correctly-P2 feature queued behind
    a P0 task and two P1 bugs in a saturated 5-slot "small" lane — alarmed 3x as
    "dispatch path failing" while dispatch was working exactly as designed
    (bugs/tech-debt before features). The queue-position data already exists —
    the Pilot emits its fully-filtered, dispatch-ordered candidate queue every
    sweep (pilot-dispatchable.json, ttl=600s) — this reads it rather than
    re-deriving or guessing at order.

    Returns None (do NOT suppress — fall through to the alarm) when:
      - dispatchable is None (file missing/stale/unreadable — an unmeasured
        queue must never license a suppression, root-class:error-vs-empty;
        _pilot_queue_body_line() still marks the resulting alarm UNCERTAIN)
      - bead_id is not present in the queue (AC2: a bead genuinely invisible to
        the Pilot's own dispatch queue must keep alarming — this fix must not
        turn a false positive into a false negative)
      - bead_id IS present but at index 0 (nothing ahead of it) — an unexplained
        wait at the front of the queue is still a real dispatch-failure
        candidate; this signal has nothing to explain it with

    A reason string (suppress) only when the bead is found with >=1 item ahead
    of it in the Pilot's own dispatch order — a positively-measured explanation,
    never a default.
    """
    pos = _pilot_queue_position(bead_id, dispatchable)
    if pos is None:
        return None
    index, total, ahead = pos
    if index == 0:
        return None
    ahead_desc = ", ".join(
        "P%s=%d" % (p, n)
        for p, n in sorted(ahead.items(), key=lambda kv: (kv[0] is None, kv[0])))
    return ("enfileirado atrás de %d item(ns) no dispatch queue do Pilot "
             "(%s) — posição %d/%d, despacho saudável"
             % (index, ahead_desc, index + 1, total))


def _pilot_queue_body_line(bead_id, dispatchable, now):
    """Format the Pilot dispatch-queue context line for _alarm_starving's mail
    body (ga-tky97 AC1-AC3) — NEVER silent, NEVER fabricates a position for a
    queue that could not be read (mirrors _gate_queue_body_line's convention).

    Only reached for a bead _pilot_queue_suppress_reason() did NOT suppress, so
    in practice this only ever describes 'unreadable', 'not found', or 'first'
    — the index>0 branch below is kept for defensive completeness only.

    `now` (ga-abfcdz): only consulted when dispatchable is None, to classify
    WHY via _pilot_dispatchable_unreadable_reason() — absent/malformed/stale
    must not share the same phrase (root-class:error-vs-empty); see that
    function's docstring. Keeps "COULD NOT READ"/"UNCERTAIN" as stable
    substrings other callers and the embedded selftest already key off of.
    """
    if dispatchable is None:
        _reason = _pilot_dispatchable_unreadable_reason(now)
        _reason_text = _PILOT_DISPATCHABLE_REASON_TEXT.get(
            _reason, "missing/stale/unreadable")
        return ("Pilot dispatch queue (pilot-dispatchable.json): COULD NOT READ "
                 "— %s — position-based suppression NOT "
                 "applied; alarm kept but UNCERTAIN: cannot confirm this is a "
                 "genuine dispatch failure vs. an unread queue position."
                 % _reason_text)
    pos = _pilot_queue_position(bead_id, dispatchable)
    total = len(dispatchable.get("items") or [])
    if pos is None:
        return ("Pilot dispatch queue (pilot-dispatchable.json): bead NOT found "
                 "among %d dispatchable item(s) — position-based suppression NOT "
                 "applied; this may indicate a real filter/query bug." % total)
    index, total, ahead = pos
    if index == 0:
        return ("Pilot dispatch queue (pilot-dispatchable.json): bead is FIRST "
                 "(position 1/%d, nothing ahead of it) — position-based "
                 "suppression NOT applied; an unexplained wait at the front of "
                 "the queue is a real dispatch-failure candidate." % total)
    ahead_desc = ", ".join(
        "P%s=%d" % (p, n)
        for p, n in sorted(ahead.items(), key=lambda kv: (kv[0] is None, kv[0])))
    return ("Pilot dispatch queue (pilot-dispatchable.json): bead at position "
             "%d/%d, %d item(s) ahead (%s) — this should already have been "
             "suppressed; treat as a _pilot_queue_suppress_reason() bug if seen "
             "live." % (index + 1, total, index, ahead_desc))


def _blocked_bead_ids(rig_root):
    """Set of bead ids in `rig_root` currently blocked by an open formal dependency
    (ga-yavyq AC2), per bd's own blocker-aware `bd blocked` computation.

    Unlike built_ids (HQ-only, computed once per cycle), dependencies are rig-scoped —
    this must be called once PER rig_root, same as the story:approved query itself.

    Why `bd blocked` and not the `dependencies` field already in the story:approved
    list result: the list-mode `dependencies` entries only carry {depends_on_id, type}
    — no status for the target bead — so "is this dep still open" cannot be answered
    from that array without an extra per-bead lookup. `bd blocked` is a single call
    that reuses bd's own already-correct, already-shipped blocker computation (the
    same one pilot-dispatcher.sh's _filter_unblocked has gated dispatch on since
    ga-5ew) instead of re-deriving dependency-closed-ness here.

    Returns None on query/parse error — same fail-toward-NOT-alarming convention as
    _gate_marker_source_beads()/built_ids: an unreadable blocked-set says nothing
    about whether a bead is genuinely blocked, so it must not silently license the
    starve alarm (root-class:error-vs-empty, ga-05604)."""
    if _bd_blocked is not None:
        rows = _bd_blocked(rig_root)       # test seam
    else:
        r = _sh([BD_BIN, "-C", rig_root, "blocked", "--json"], timeout=BD_TIMEOUT)
        if r is None or r.returncode != 0:
            return None
        rows = _parse_bd_json(r.stdout, strict=True)
    if rows is None:
        return None
    out = set()
    for b in (rows or []):
        if not isinstance(b, dict):
            continue
        bid = b.get("id") or b.get("issue_id") or ""
        if bid:
            out.add(bid)
    return out


# ── when a blocked bead was RELEASED (ga-9lcp7m) ─────────────────────────────────────────────────────
# The starve clock (first_seen_approved) starts the first cycle this daemon sees the bead approved and
# not flowing — and a bead held by an open `blocks` dependency is, correctly, never alarmed (above), so
# nothing ever refreshes the clock while it waits. The cycle right after the LAST blocker closes then
# reads the whole blocked time as starvation: measured 24/10 ~00:50, wa-bwo99o.7 and .8, blocked by
# wa-bwo99o.5 (closed 03:45:42Z), alarmed "starving 2026min — dispatch failing ... may indicate a real
# filter/query bug" — a sequential program turning every slice into a false alarm. The wait that can
# indicate a dispatch failure only starts when nothing blocks the bead any more.
# The dependency types the engine's own ready-work probe counts as blocking (the Pilot asks `bd blocked`
# instead, and so does the check that gates this one). parent-child is containment, not a block: the
# epic wa-bwo99o is still open and its slices were dispatched once their `blocks` dependency closed.
_BLOCKING_DEP_TYPES = ("blocks", "waits-for", "conditional-blocks")
# A closed_at later than this past `now` is not a clock skew, it is garbage: unreadable, not "just now".
_BLOCKER_FUTURE_SKEW_SEC = 300


def _blocker_rows(rig_root, bead_id):
    """The `dependencies` rows `bd show` expands for the bead — {id, status, closed_at,
    dependency_type, ...}, which the list-mode rows ({depends_on_id, type}) do not carry — or None
    when they could not be read (ga-9lcp7m; root-class:error-vs-empty).

    [] means "bd answered and this bead has no dependency rows"; a failed call, a payload that is not
    JSON, an error envelope or the payload of ANOTHER bead is None. Only a payload that IS this bead
    (.id matches) is allowed to speak for it — same rule as _read_assignee()."""
    if _bd_blocker_rows is not None:
        return _bd_blocker_rows(rig_root, bead_id)
    # vazio → [] (bd answered, no dependency rows); falhou/ilegível/payload de outra bead → None
    # (the caller does not alarm on a release time it could not read)
    r = _sh([BD_BIN, "-C", rig_root, "show", bead_id, "--json"], timeout=BD_TIMEOUT)
    if r is None or r.returncode != 0:
        return None
    out = (r.stdout or "").strip()
    starts = [i for i in (out.find("["), out.find("{")) if i >= 0]
    if not starts:
        return None
    try:
        d = json.loads(out[min(starts):])
    except Exception:
        return None
    if isinstance(d, list):
        d = d[0] if d else None
    if not isinstance(d, dict) or d.get("id") != bead_id:
        return None
    rows = d.get("dependencies")
    if rows is None:
        return []
    if not isinstance(rows, list):
        return None
    return [x for x in rows if isinstance(x, dict)]


_RFC3339_RE = re.compile(
    r"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?\s*(Z|[+-]\d{2}:?\d{2})?$")


def _utc_epoch(raw):
    """Epoch of an RFC 3339 timestamp as bd writes it ("2026-10-24T03:45:42Z"; any fraction of a second
    is dropped, a numeric offset is honored, no offset means UTC), or None when it is missing or not a
    timestamp. Parsed by hand, not with datetime.fromisoformat: the launchd job runs /usr/bin/python3
    (3.9), whose fromisoformat refuses a fraction that is not 3 or 6 digits — a closed_at bd wrote with
    nanoseconds would read as "unreadable" and mute the alarm of that bead for good."""
    if not isinstance(raw, str):
        return None
    m = _RFC3339_RE.match(raw.strip())
    if not m:
        return None
    try:
        y, mo, d, h, mi, sec = (int(g) for g in m.groups()[:6])
        dt = datetime.datetime(y, mo, d, h, mi, sec, tzinfo=datetime.timezone.utc)
    except Exception:
        return None
    off = m.group(7)
    if off and off != "Z":
        sign = -1 if off[0] == "-" else 1
        digits = off[1:].replace(":", "")
        dt -= sign * datetime.timedelta(hours=int(digits[:2]), minutes=int(digits[2:]))
    return dt.timestamp()


def _blockers_release_epoch(rig_root, bead, now):
    """(epoch, detail): when the LAST blocking dependency of `bead` closed, so the caller can start the
    starve clock there (ga-9lcp7m). Meant for a bead that `bd blocked` says is NOT blocked (the caller
    checks that — bd's own computation stays the authority, as in the Pilot's _filter_unblocked).

      * (0.0, ...)   — the bead declares no blocking dependency: there is no release to wait for, the
                       clock stays where it is (and no `bd show` is spent on it).
      * (epoch, id)  — latest closed_at among its closed blocking dependencies; `id` is that blocker.
      * (None, why)  — it could not be told: the rows are unreadable, a declared blocker is missing from
                       them, or a closed blocker has no readable (or a future) closed_at. Unknown is not
                       "released long ago": the caller does not alarm on it.

    A blocking dependency that is still open is skipped, not held against the bead: the caller only asks
    for a bead `bd blocked` does not list, i.e. one the Pilot dispatches, so its wait is real."""
    bead_id = bead.get("id") or bead.get("issue_id") or ""
    declared = []
    # vazio/ausente → 0.0 (no dependency declared, the clock stays); ilegível (não é lista, ou linha que
    # não é objeto) → None (unknown: a row we cannot read could be the blocker)
    deps = bead.get("dependencies")
    if deps is None:
        deps = []
    if not isinstance(deps, list):
        return None, "the bead's dependency list is not a list"
    for d in deps:
        if not isinstance(d, dict):
            return None, "a dependency row of the bead is not an object"
        if (d.get("type") or d.get("dependency_type") or "") in _BLOCKING_DEP_TYPES:
            dep_id = d.get("depends_on_id") or d.get("id") or ""
            if dep_id:
                declared.append(dep_id)
    if not declared:
        return 0.0, "no blocking dependency declared"
    rows = _blocker_rows(rig_root, bead_id)
    if rows is None:
        return None, "`bd show` dependency rows unreadable"
    by_id = {x.get("id"): x for x in rows}
    latest, latest_id = 0.0, ""
    for dep_id in declared:
        # vazio (não está nas linhas) → None: a declared blocker bd did not show is unknown, not released
        row = by_id.get(dep_id)
        if row is None:
            return None, "blocker %s missing from `bd show`" % dep_id
        if (row.get("status") or "") != "closed":
            continue
        # vazio/ilegível closed_at → None: closed at an unknown time is not "closed long ago"
        closed = _utc_epoch(row.get("closed_at"))
        if closed is None:
            return None, "blocker %s is closed but its closed_at is unreadable" % dep_id
        if closed > now + _BLOCKER_FUTURE_SKEW_SEC:
            return None, "blocker %s closed_at is in the future (%s)" % (dep_id, row.get("closed_at"))
        if closed > latest:
            latest, latest_id = closed, dep_id
    return latest, latest_id


# ── a bead the Pilot holds until its defer_until (ga-xow2igp) ────────────────────────────────────────────────────
# bd hides a bead from `bd ready` until its defer_until, and pilot-dispatcher.sh's _filter_candidates drops one whose
# defer_until is still ahead WHATEVER its status string says (ga-w8btn: inflight-reclaim-guard resets the status to
# open and leaves the date alone; a lapsed date must not strand the bead, so only "still ahead" holds). This reconciler
# lists status=deferred on purpose (ga-hzt8s) but nothing read the date, so a bead the Mayor parked for days fell
# through every suppression below into "dispatch failing" (03/11: wa-3v5l89, deferred until 05/11 12:00Z, mailed
# "starving 1203min" — ga-wisp-rmr7d — and was named by the disk note as the oldest waiter — ga-wisp-8qkgp).
def _deferred_until_reason(bead, now):
    """Why the Pilot holds `bead` until later — a defer_until still ahead of `now` — or None when it does not.

    Never raises (an exception in _process_store costs the whole rig its cycle). Three answers:
      * a timestamp strictly ahead of `now` → the reason: the caller keeps the bead out of every starve path;
      * absent / null / blank / at or before `now` → None: not held, evaluated exactly as before. A lapsed date is
        not a hold (the Pilot's own filter stops holding at the same instant); the status string can stay "deferred"
        until `bd ready` next runs, and the bead is then evaluated again like any other;
      * present but not readable as a timestamp (a number, a list, a string bd would never write, a well-formed one
        an offset pushes off the calendar) → None as well, and logged: when the bead is released could not be told,
        which is neither "held" nor "released long ago" — it keeps going through the alarm path (the SAFE DEFAULT in
        the module docstring) instead of being muted on a value nobody could read.
    """
    bead_id = bead.get("id") or bead.get("issue_id") or "?"
    # vazio (ausente/null/em branco) → None: not held, evaluated as before; ilegível → None too, but logged: the old path (alarm, if it starves) keeps the bead
    raw = bead.get("defer_until")
    if raw is None or (isinstance(raw, str) and not raw.strip()):
        return None
    try:
        epoch = _utc_epoch(raw)
    except Exception:   # noqa: BLE001 — an offset can push the ends of the calendar out of range (9999-12-31T23:59:59-03:00)
        epoch = None
    if epoch is None:
        _log("  %s: defer_until %.60r cannot be read as a timestamp — not treated as a hold, the bead is evaluated as "
             "before" % (bead_id, raw))
        return None
    if epoch <= now:
        return None
    return "defer_until %s is still ahead (in %.0fmin)" % (raw.strip(), (epoch - now) / 60.0)


# ── built-branch check (ga-tkcam, ga-lzxhi) ───────────────────────────────────
# _built_branch_reason() is called per-bead from _process_store(), and only for
# a bead that has already survived every cheaper suppression this cycle (see
# call site) — the rare near-alarm case, not the whole story:approved scan. It
# needs a git branch probe per bead, so it stays last in the chain.
_OWNERSHIP_REPOS = None  # memoized for this process (script runs one-shot per launchd tick)


def _ownership_guard_repos():
    """Every repo a crew/fix branch could live in: the monorepo town root
    (dirname(CITY)) plus each registered rig's own path, de-duped. Mirrors
    pilot-dispatcher.sh's _ownership_guard_repos() (packs/town-deltas/assets/
    pilot-dispatcher.sh:2638). Fail-open: a `gc rig list` error yields just the
    town root — the branch probe below then simply finds no branch, never a
    false suppression."""
    global _OWNERSHIP_REPOS
    if _OWNERSHIP_REPOS is not None:
        return _OWNERSHIP_REPOS
    repos = [os.path.dirname(CITY.rstrip("/"))]
    r = _sh([GC_BIN, "--city", CITY, "rig", "list", "--json"], timeout=20)
    if r is not None and r.returncode == 0 and (r.stdout or "").strip():
        try:
            for rig in (json.loads(r.stdout).get("rigs") or []):
                p = rig.get("path")
                if p:
                    repos.append(p)
        except Exception:
            pass
    seen = set()
    out = []
    for p in repos:
        if p and p not in seen:
            seen.add(p)
            out.append(p)
    _OWNERSHIP_REPOS = out
    return out


# ── ga-3ebneo: which branch names count as "this bead's delivery" ───────────────────
# _real_has_built_branch and _matched_built_branch_ref MIRROR pilot-dispatcher.sh's
# _filter_built and _beadid_matched_crew_branch_ref: the reconciler uses them to tell "the
# Pilot is skipping this bead because it is already built" from "the dispatch path is
# failing". Both sides used to carry their own hand-written crew/*/<id> + fix/<id>-* list,
# so they agreed. ga-3ebneo made the Pilot read delivery-branch-patterns.sh (fix feat feature
# refactor docs chore test, then crew/*/<id>[-*]); a mirror that kept the old list would page
# the Mayor "dispatch failing" for every bead the Pilot now, correctly, skips because it was
# delivered on feat/<id>. So the mirror reads the SAME file — parsed from the live Pilot's own
# directory, the way _pilot_static_exact_veto_labels reads the Pilot's label vetoes — never a
# copy of the list. Every helper answers in three states (found / looked and none / could
# not tell); "could not tell" ends as NOT built (this file's fail-open direction here), never as
# a delivery.
_DELIVERY_PREFIXES = None  # memo for this process (one-shot per launchd tick); None = not read yet


def _delivery_branch_lib_path():
    """delivery-branch-patterns.sh next to the LIVE pilot-dispatcher.sh — the file the Pilot sources."""
    return os.path.join(os.path.dirname(_pilot_dispatcher_sh_path()), "delivery-branch-patterns.sh")


_DELIVERY_LIB_WARNED = False  # the "list unusable" line below is logged once per process


def _delivery_lib_unusable(why):
    """Log (once per process) that the shared list cannot be used, and answer None ("could not
    tell"). The answer stays fail-open — the callers end in NOT built — but not quiet: with the list
    gone, a bead the Pilot skips as already built stops being recognised as built here, so
    _built_branch_reason stops suppressing it and this run can report it as a failing dispatch.
    Without this line the only visible symptom would be those reports, with nothing pointing at why."""
    global _DELIVERY_LIB_WARNED
    if not _DELIVERY_LIB_WARNED:
        _DELIVERY_LIB_WARNED = True
        _log("WARN ga-3ebneo: the shared delivery-branch list (%s) is unusable: %s — every "
             "'already built?' probe answers NOT built until it is restored"
             % (_delivery_branch_lib_path(), why))
    return None


def _delivery_branch_prefixes():
    """The shared prefix list in priority order (fix first), or None when it cannot be read —
    a missing/unreadable/corrupt lib is "could not tell" (logged once, see _delivery_lib_unusable),
    never an empty list that would read as "no branch counts as a delivery"."""
    global _DELIVERY_PREFIXES
    if _bd_delivery_branch_prefixes is not None:
        return _bd_delivery_branch_prefixes()
    if _DELIVERY_PREFIXES is not None:
        return _DELIVERY_PREFIXES
    try:
        with open(_delivery_branch_lib_path(), encoding="utf-8") as fh:
            text = fh.read()
    except OSError as exc:
        return _delivery_lib_unusable("cannot read it (%s)" % type(exc).__name__)
    m = re.search(r'^GC_DELIVERY_BRANCH_PREFIXES="([^"\n]*)"[ \t]*$', text, re.MULTILINE)
    if not m:
        return _delivery_lib_unusable("no GC_DELIVERY_BRANCH_PREFIXES line")
    prefixes = m.group(1).split()
    if not prefixes or not all(re.fullmatch(r"[a-z0-9._-]+", x) for x in prefixes):
        return _delivery_lib_unusable("the prefix list is empty or has a malformed token")
    _DELIVERY_PREFIXES = prefixes
    return prefixes


def _delivery_branch_globs(bead_id):
    """Branch-NAME globs that count as bead_id's delivery, priority order — the same shape as
    gc_delivery_branch_globs: <prefix>/<id> and <prefix>/<id>-* per prefix, then crew/*/<id>[-*].
    None = could not tell. The bare <id> and "<id>-" forms stay separate: <id>* would also match a
    DIFFERENT, longer bead id that merely starts with this one."""
    prefixes = _delivery_branch_prefixes()
    if not bead_id or not prefixes:
        return None
    out = []
    for p in prefixes:
        out.append("%s/%s" % (p, bead_id))
        out.append("%s/%s-*" % (p, bead_id))
    out.append("crew/*/%s" % bead_id)
    out.append("crew/*/%s-*" % bead_id)
    return out


def _delivery_branch_pick(bead_id, refs):
    """First ref (full refname) in priority order whose branch name REALLY is bead_id's delivery.
    git for-each-ref also matches a literal pattern as a path prefix (x/<id>/child), so every line
    is re-checked with an anchored match — a decoy can neither be taken for the delivery nor hide
    the real branch. None = no ref qualifies (or no usable glob list)."""
    globs = _delivery_branch_globs(bead_id)
    if not globs:
        return None
    for g in globs:
        for ref in refs:
            if ref.startswith("refs/heads/"):
                name = ref[len("refs/heads/"):]
            elif ref.startswith("refs/remotes/origin/"):
                name = ref[len("refs/remotes/origin/"):]
            else:
                continue
            if fnmatch.fnmatchcase(name, g):
                return ref
    return None


def _delivery_branch_in_repo(repo, bead_id):
    """bead_id's delivery branch among repo's local branches and the origin refs it has fetched:
    the full refname when found, "" when looked and there is none, None when it could not tell
    (no globs, git failed or timed out)."""
    globs = _delivery_branch_globs(bead_id)
    if globs is None:
        return None
    pats = []
    for g in globs:
        pats.append("refs/heads/%s" % g)
        pats.append("refs/remotes/origin/%s" % g)
    r = _sh(["git", "-C", repo, "for-each-ref", "--format=%(refname)"] + pats, timeout=10)
    if r is None or r.returncode != 0:
        return None
    refs = [ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()]
    return _delivery_branch_pick(bead_id, refs) or ""


def _real_has_built_branch(bead_id):
    """True iff a delivery branch for the bead (the shared delivery-branch-patterns.sh list: <prefix>/<id>
    and <prefix>/<id>-* for fix feat feature refactor docs chore test, plus crew/*/<id>[-*]) exists,
    local or origin remote-tracking, in any known repo. Mirrors the branch consultation in
    pilot-dispatcher.sh's _filter_built (through its _delivery_branch_local_ref) — same list, same
    fail-open-to-False direction (no git / no repos / probe error / list unreadable → NOT built;
    never invent a false suppression signal)."""
    if not bead_id:
        return False
    for repo in _ownership_guard_repos():
        if not repo or not os.path.isdir(repo):
            continue
        if _delivery_branch_in_repo(repo, bead_id):
            return True
    return False


def _has_built_branch(bead_id):
    if _bd_has_built_branch is not None:
        return _bd_has_built_branch(bead_id)
    return _real_has_built_branch(bead_id)


def _built_branch_reason(bead_id):
    """Suppress reason if a delivery branch (shared list) exists for this bead, else None.

    Mirrors pilot-dispatcher.sh's _filter_built EXACTLY (ga-lzxhi): _filter_built's
    branch probe (packs/town-deltas/assets/pilot-dispatcher.sh:2164-2166) is keyed
    on bead_id alone — it never consults pilot.dispatched_at or pilot.sling_bead.

    The prior version of this check (ga-tkcam) additionally required
    pilot.dispatched_at metadata to be set on THIS bead before probing for a
    branch. That extra condition under-suppressed: a branch built by a live crew
    agent commonly carries commits for SEVERAL beads in one push (e.g. a single
    crew/digo/* branch covering wa-miai9/wa-n2anz/wa-4s4cc/wa-2lt43), and only the
    bead that triggered the ORIGINAL dispatch gets pilot.dispatched_at stamped —
    sibling beads riding the same branch never do, even though _filter_built
    already excludes all of them by branch alone. Live repro (ga-lzxhi): wa-4s4cc
    paged the Mayor twice ("dispatch failing") while digo-wa was actively
    committing to crew/digo/wa-4s4cc, because pilot.dispatched_at was never set
    on wa-4s4cc specifically.

    Checked LAST in _process_store: needs a git branch probe, so it only runs
    for a bead that survived every cheaper suppression above. Fail-open (see
    _real_has_built_branch): a git/repo probe error returns NOT built, so an
    unreadable probe can never invent a false suppression.
    """
    if _has_built_branch(bead_id):
        return "built branch exists (mirrors pilot-dispatcher _filter_built)"
    return None


def _matched_built_branch_ref(bead_id):
    """Like _real_has_built_branch but also returns WHICH (repo, ref) matched —
    needed to name the specific stranded branch in an alert. Same shared branch
    list (the highest-priority branch wins: fix/ first), same repos, same
    fail-open (no match) direction; deliberately a separate
    probe rather than a refactor of _real_has_built_branch, matching this
    file's established pattern of several independently-testable branch-probe
    functions (mirrors pilot-dispatcher.sh's _beadid_has_crew_branch vs.
    _beadid_matched_crew_branch_ref split, ga-8jxe1 AC2)."""
    if not bead_id:
        return None
    for repo in _ownership_guard_repos():
        if not repo or not os.path.isdir(repo):
            continue
        ref = _delivery_branch_in_repo(repo, bead_id)
        if ref:
            return (repo, ref)
    return None


def _real_branch_stranded_reason(bead_id):
    """Real-git implementation behind _branch_stranded_reason() — see that
    function's docstring for the full judgment call. FAIL-OPEN throughout:
    no branch / no git / unresolvable merge-base / unresolvable commit date
    all return None (never invent a stranded-branch alert on unprobable
    data — the opposite direction from _filter_built's own fail-open, which
    is deliberate: a missed alert just means silence continues one more
    cycle, but a FALSE alert wastes a human triage cycle on nothing)."""
    matched = _matched_built_branch_ref(bead_id)
    if matched is None:
        return None
    repo, ref = matched

    r = _sh(["git", "-C", repo, "merge-base", "--is-ancestor", ref, "origin/main"], timeout=10)
    if r is None or r.returncode not in (0, 1):
        return None  # no git / unresolvable merge-base (e.g. origin/main missing, timeout) — fail open
    if r.returncode == 0:
        return None  # merged — landed, not stranded (a DIFFERENT bug: bead should have closed)
    # r.returncode == 1 here: confirmed NOT an ancestor of origin/main — proceed to staleness check

    r2 = _sh(["git", "-C", repo, "log", "-1", "--format=%ct", ref], timeout=10)
    if r2 is None or r2.returncode != 0:
        return None
    raw = (r2.stdout or "").strip()
    if not raw:
        return None
    try:
        commit_epoch = int(raw.splitlines()[0].strip())
    except (ValueError, IndexError):
        return None

    age_sec = time.time() - commit_epoch
    if age_sec <= BRANCH_STRANDED_STALE_HOURS * 3600:
        return None  # fresh — could be legitimately in-progress work, not abandoned

    return (repo, ref, age_sec / 86400.0)


def _branch_stranded_reason(bead_id):
    """Returns (repo, ref, age_days) iff bead_id has a matched crew/fix branch
    that is unmerged into origin/main and idle past BRANCH_STRANDED_STALE_HOURS.
    None if no branch, branch is merged, or branch is fresh.

    Caller (_process_store) reaches this check only after the bead has already
    passed every earlier suppression in the gauntlet — in particular
    _is_flowing() already guarantees the bead is unassigned (or assignee ==
    'mayor', itself continue'd earlier) and not gate:reviewing/queued, and the
    built_ids/blocked_ids/_dispatched_and_built_reason checks above already
    guarantee no open gate marker and no formal dependency block — so unlike
    pilot-dispatcher.sh's ga-8jxe1 _beadid_branch_signal (which re-checks the
    bead's own assignee snapshot itself, since dispatch_one() has no equivalent
    upstream gauntlet), this function only needs to answer the branch-state
    question: does a stale, unmerged, matching branch exist."""
    if _bd_branch_stranded is not None:
        return _bd_branch_stranded(bead_id)
    return _real_branch_stranded_reason(bead_id)


# ── process one store ─────────────────────────────────────────────────────────
def _process_store(rig_root, now, state, pilot_alive, built_ids, blocked_ids,
                    gate_depth=None, gate_throughput=None, dispatchable=None,
                    sweep_pause_state=None, cap_evidence=None, pause_agg=None,
                    gate_focus=None, disk=None, token_pace=None):
    """Scan story:approved open beads in rig_root; classify and act on each one.

    built_ids: set of bead ids with a live BUILT marker (from _gate_marker_source_beads(),
    computed ONCE per cycle in run_cycle() — markers live only in HQ, not per-rig), or None
    if that query failed (fail-safe: caller must not alarm when built-state is unknown).

    blocked_ids: set of bead ids in THIS rig_root blocked by an open formal dependency
    (from _blocked_bead_ids(rig_root), computed once per rig_root — dependencies are
    rig-scoped, unlike built_ids), or None if that query failed (same fail-safe: caller
    must not alarm when dependency-block state is unknown, ga-yavyq AC2).

    gate_depth/gate_throughput (ga-dbfm9): gate-review backlog reading from
    _gate_queue_depth()/_gate_queue_throughput(), computed ONCE per cycle in
    run_cycle() (HQ-global, same reasoning as built_ids) — None if unmeasurable.
    Consulted by _gate_queue_suppress_reason() immediately before the starve
    alarm fires, and rendered into that alarm's body regardless.

    dispatchable (ga-tky97): the Pilot's own fully-filtered, dispatch-ordered
    candidate queue from _read_pilot_dispatchable(), computed ONCE per cycle in
    run_cycle() (HQ-independent — the Pilot emits one cross-store file), or
    None if missing/stale/unreadable. Consulted by _pilot_queue_suppress_reason()
    immediately before the starve alarm fires, and rendered into that alarm's
    body regardless (same pattern as gate_depth/gate_throughput above).

    cap_evidence (ga-9ekn2l): the beads the Pilot itself reported QUEUED at a
    pool session cap within the evidence TTL, from _pilot_cap_evidence(),
    computed ONCE per cycle in run_cycle() (the Pilot log is HQ-wide). None if
    the log was unreadable — a bead is then judged as before but its alarm says
    the cap question was NÃO MEDIDO, never "not held". The map also carries
    .walked_all: whether the newest sweep walked EVERY candidate, i.e. whether a
    bead's absence from the map is a measured "not held" or just unmeasured.

    pause_agg (ga-5bzrzu): the _PauseAggregator shared by every rig of one run_cycle(), which
    flushes it ONCE after the last rig. A bead whose wait the Pilot's whole-sweep pauses explain
    in common is folded into it instead of getting its own "dispatch failing" mail — and is NOT
    counted in `alarmed`, same as a capacity wait. None (a direct call) → this function makes
    its own and flushes it before returning, so the feature never depends on the caller opting in.

    gate_focus (ga-pfnfr5): the gate focus mode from _read_gate_focus(), read ONCE per cycle in
    run_cycle() — {"active", "depth"}, or None = NÃO MEDIDO (also what a direct call that does not
    pass it gets). Measured ON suppresses the alarm of a bead outside the fix class; None never does.

    Returns (processed, routed, alarmed) int counts.
    On query error: logs + returns (0, 0, 0) — fail-open; other stores are unaffected.
    """
    own_pause_agg = pause_agg is None
    if own_pause_agg:
        pause_agg = _PauseAggregator(now)

    # Query story:approved open beads.
    #
    # IMPORTANT: story:approved is NOT a pipeline stage — it is a durable ELIGIBILITY
    # marker. It is set once (Mayor approval) and stays on the bead across build, gate
    # review, and merge; the only removals in the whole framework are post-merge
    # (story-delivery.sh, merged-bead-janitor.sh) or the post-build path in _route_bead()
    # above. So this query's result set routinely contains beads that are already
    # in-flight, in the gate, or fully built and awaiting the gate — membership here means
    # "approved", not "waiting to be dispatched". Every consumer below (built_ids,
    # _is_flowing, the label-based suppressions) exists BECAUSE reading this query alone as
    # "not yet dispatched" is exactly the mistake that caused ga-6927.
    if _bd_approved is not None:
        # Test seam: stub provided.
        beads = _bd_approved(rig_root)
        if beads is None:
            _log("  [%s] bd query error (stub returned None) — skipping store (fail-open)"
                 % os.path.basename(rig_root))
            return 0, 0, 0
    else:
        # ga-xwza2: routed through the read-cache shim — this is the "reconciler"
        # named in the bug (30min poll), a pure eligibility-membership scan, not a
        # read-after-write (this cycle never writes story:approved then re-reads it).
        #
        # ga-hzt8s (2026-07-20, deliverable 1): widened from "open" only to also
        # include in_progress/deferred (mirrors painel_visibilidade.py's kanban
        # query, ~line 2154) — a bead that flipped to in_progress/deferred (e.g.
        # gate-failed, still carrying story:approved) was previously INVISIBLE to
        # this reconciler entirely, so it could never be seen, classified, flowing-
        # checked, or alarmed on. _classify() and _is_flowing() below (unchanged
        # order — see the comment at the _is_flowing() call site) are what keep
        # this widening safe now that non-open statuses are in scope.
        r = _sh(["bash", BD_LIST_CACHED, "-C", rig_root, "list", "-l", "story:approved",
                 "--status", "open,in_progress,deferred", "--json", "-n", "200"],
                timeout=BD_TIMEOUT)
        if r is None or r.returncode != 0:
            _log("  [%s] bd list story:approved failed (rc=%s) — skipping store (fail-open)"
                 % (os.path.basename(rig_root), r.returncode if r else "err"))
            return 0, 0, 0
        beads = _parse_bd_json(r.stdout)

    if not beads:
        _log("  [%s] 0 story:approved bead(s) (open/in_progress/deferred)" % os.path.basename(rig_root))
        return 0, 0, 0

    _log("  [%s] %d story:approved bead(s) to evaluate (open/in_progress/deferred)" % (
         os.path.basename(rig_root), len(beads)))

    processed = routed = alarmed = 0

    for bead in beads:
        if not isinstance(bead, dict):
            continue
        processed += 1
        bead_id = bead.get("id") or bead.get("issue_id") or "?"
        labels = _get_labels(bead)

        # ── Step 0: issue_type == 'epic' → structurally never dispatchable ──
        # (ga-2yyez case 1). Checked before Step 1's _classify() — an epic
        # should never be routed, flagged, OR alarmed; unlike every other
        # suppression below it does not depend on labels, age, or any
        # measured signal, so there is nothing to gain by deferring it. See
        # _is_epic()'s docstring for the wa-ielq6 root-cause repro.
        if _is_epic(bead):
            _log("  %s: issue_type=epic — structurally non-dispatchable "
                 "(pilot-dispatcher.sh excludes epic by design) — no alarm" % bead_id)
            continue

        # ── Step 1: explicit label-based signal → route out ────────────────
        route_to, signal = _classify(bead)

        if route_to is not None:
            ok = _route_bead(rig_root, bead, route_to, signal, now, state)
            if ok:
                routed += 1
            continue  # classification done regardless of DRY_RUN/cooldown

        # ── Step 1b: keyword flag (no routing label) — flag only, NEVER route ─
        # §4 HARD RAIL: if _classify returned (None,None) but keywords match,
        # emit a low-priority flag so a human/refino can add the real label.
        # The bead STAYS story:approved. This is the wa-yez60 regression fix.
        #
        # Idempotency (ga-1iz2e/AC1): gate on FLAG_REVIEW_LABEL presence, not a time
        # cooldown — the old ALARM_COOLDOWN_SEC gate re-fired forever (nothing in this
        # loop ever applied the label it asked a human for), producing +60 identical
        # comments in 4h across 5 beads before this fix.
        #
        # ga-zcb20: the bd label-add below can itself fail (timeout, Dolt pressure,
        # etc.) without raising — when it does, FLAG_REVIEW_LABEL never actually lands
        # in `labels`, so the check above stays true forever and this branch re-fires
        # every cycle. Live repro: wa-ielq6 got 50+ byte-identical flag comments over
        # ~2 days at ~30min cadence. `flagged_ids` is a local, durable backstop
        # (persisted in STATE_FILE like routed/alarmed/reclaim_exhausted) that records
        # the flag the moment it's emitted, independent of whether the bd write itself
        # succeeded — the bd label stays the human-visible signal, this is what
        # actually guarantees "comment once."
        kw_flags = _keyword_flags(bead)
        flagged_ids = state.setdefault("flagged", {})
        if kw_flags and FLAG_REVIEW_LABEL not in labels and bead_id not in flagged_ids:
            for cat, kw in kw_flags:
                _log("  %s: keyword flag [%s] %r — no routing label; "
                     "bead stays approved, flag emitted for human review" % (
                     bead_id, cat, kw))
            if not DRY_RUN:
                flag_note = (
                    "approved-state-reconciler: bead parece %s (keyword %r) mas sem "
                    "label explícito. Um humano/refino deve confirmar e adicionar o label "
                    "correto. Bead permanece story:approved." % (
                    kw_flags[0][0], kw_flags[0][1]))
                _do_comment_add(rig_root, bead_id, flag_note)
                _do_label_add(rig_root, bead_id, FLAG_REVIEW_LABEL)
                flagged_ids[bead_id] = now
                _arc_ledger("flow-ledger", {
                    "ts": datetime.datetime.now(
                        datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "source_daemon": "approved-state-reconciler",
                    "stage": "keyword-flag",
                    "bead_id": bead_id,
                    "flags": [{"cat": c, "kw": k} for c, k in kw_flags],
                    "note": "keyword match without routing label — flag emitted, "
                            "bead stays approved",
                }, fail_open=True)

        # ── Step 1c: issue_type == 'decision' → not buildable, so Step 2's "assumed buildable" does not hold ──
        # (ga-rahls6k). The Pilot no longer dispatches a decision and no pool worker may claim one, so "approved, not
        # flowing, past STARVE_MIN" is its permanent state, not a sign of "dispatch path failing": alarming on it is the
        # standing "why has the Pilot not touched it" noise the epic check above exists to prevent (wa-ielq6). It sits AFTER
        # _classify() and the keyword flag, unlike the epic check, on purpose: a decision that carries a real parking label
        # (needs-device, needs-human, blocked, gate:passed...) is still parked by Step 1 exactly as before - only the
        # starvation/dispatch-failing path is skipped. The decision stays with whoever decides it (the panel queue).
        if _is_decision(bead):
            _log("  %s: issue_type=decision — somebody's call, not a build (the Pilot does not dispatch it, no pool worker "
                 "may claim it) — not starving: no alarm" % bead_id)
            continue

        # ── Step 2: no explicit signal → assumed buildable ─────────────────
        # Safety: we NEVER route here. Only flow-or-alarm.

        # mayor-assigned approved: reserved category — ledger note, no alarm.
        assignee = bead.get("assignee") or ""
        if assignee == "mayor":
            _log("  %s: mayor-assigned approved → low-priority ledger note (no alarm)" % bead_id)
            if not DRY_RUN:
                _arc_ledger("flow-ledger", {
                    "ts": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "source_daemon": "approved-state-reconciler",
                    "stage": "mayor-approved",
                    "bead_id": bead_id,
                    "note": "mayor-assigned approved — reserved category, no alarm",
                }, fail_open=True)
            continue

        # If the bead is in-flight or dispatched → already flowing, no action.
        #
        # ga-hzt8s (2026-07-20): deliberately NOT checked before Step 1's _classify()
        # call — an earlier draft of this fix moved it there, reasoning that routing
        # strips story:approved just as destructively as a false starve-alarm. Live
        # data proved that wrong: wa-srgv and wa-6cx36 (both in_progress, both newly
        # in scope via the widened --status filter above) carry a STALE flowing
        # signal (pilot:dispatched left over from a prior dispatch/escalation cycle)
        # ALONGSIDE an accurate, current gate:needs-human* label — gating classify()
        # on _is_flowing() would have left story:approved stuck on them forever,
        # reproducing the exact bug this fix targets. _classify()'s routing labels
        # (gate:passed/needs-device/needs-human/blocked) already take precedence over
        # flowing/assignee signals for OPEN beads in the pre-existing code — that
        # precedence is unchanged here, just now also reached by in_progress/deferred
        # beads. See selftest scenario (pp) for the regression guard.
        if _is_flowing(bead):
            _log("  %s: flowing (story:in-flight / pilot:dispatched / assignee) — OK" % bead_id)
            continue

        # A bead the Pilot holds until its defer_until is waiting for the date, not for a dispatch (ga-xow2igp, see
        # _deferred_until_reason). It stays out of the clock, the alarms and the notes below, and its wait records are
        # dropped every cycle it is held: the wait that can mean "dispatch failing" starts when the hold ends, so the
        # first cycle after it starts the clock afresh (a first-seen from before the hold would read the whole hold as
        # starvation — the mistake ga-9lcp7m fixed for blockers) and its first alarm is a first alarm, not a "STILL
        # starving (repeat #N)" of the episode before the hold. After _classify(), the keyword flag and _is_flowing()
        # on purpose: a held bead is still classified and routed out by its labels (ga-hzt8s widened the query so
        # that deferred beads get classified).
        defer_reason = _deferred_until_reason(bead, now)
        if defer_reason is not None:
            _log("  %s: %s — held by the Pilot until then, not starving: no alarm, no common-cause note, "
                 "wait clock reset" % (bead_id, defer_reason))
            state.setdefault("first_seen_approved", {}).pop(bead_id, None)
            state.setdefault("alarmed", {}).pop(bead_id, None)
            continue

        # IMPORTANT 2: track approved-age in daemon state, not updated_at.
        # updated_at resets on any label-touch or comment, which would suppress the starve
        # alarm for beads that have been quietly stuck for hours. We track the FIRST cycle
        # the daemon sees the bead as story:approved-and-not-flowing, and compute starve-age
        # from that. The entry is cleared when the bead is successfully routed.
        fsa = state.setdefault("first_seen_approved", {})
        if bead_id not in fsa:
            fsa[bead_id] = now
        starve_age_min = (now - fsa[bead_id]) / 60.0

        # Grace window: too fresh (daemon-side) to alarm. Priority-scaled: lower-priority
        # beads get more slack (see STARVE_MIN_PRI2/PRI3 above).
        priority = bead.get("priority")
        effective_starve_min = (
            STARVE_MIN_PRI3 if priority == 3 else
            STARVE_MIN_PRI2 if priority == 2 else
            STARVE_MIN
        )
        # ga-blns1af: a raro-de:* fix waits behind the features by the Athos's decision (see RARO_STARVE_MIN above): its
        # grace is the longer of the raro ceiling and the priority's. Past it the bead goes through every check below like any other.
        grace_why = "priority=%s" % priority
        if _is_raro_fix(bead):
            effective_starve_min = max(effective_starve_min, RARO_STARVE_MIN)
            grace_why += ", raro-de:* fix: waits behind the features by design, ARC_RARO_STARVE_MIN"
        if starve_age_min < effective_starve_min:
            _log("  %s: no signal, not flowing, first-seen-approved=%.1fmin "
                 "< STARVE_MIN=%d (%s) — grace" % (
                 bead_id, starve_age_min, effective_starve_min, grace_why))
            continue

        # ga-9lcp7m: a bead that was BLOCKED waits from the release, not from the approval. The clock
        # above was started when the daemon first saw the bead and is not refreshed while an open
        # `blocks` dependency holds it (that wait is never alarmed, see the bd-blocked check below), so
        # the cycle after the last blocker closes would otherwise read the whole blocked time as
        # starvation (wa-bwo99o.7/.8: "2026min — dispatch failing" for a slice the Pilot had correctly
        # excluded until minutes before). Only asked for a bead bd says is NOT blocked, and only once
        # the naive age is past the grace — so a blocked bead costs no `bd show`, and neither does one
        # still inside the grace. blocked_ids is None → skipped here; the bd-blocked check below keeps
        # that bead out of the starve alarm.
        if blocked_ids is not None and bead_id not in blocked_ids:
            release_epoch, release_what = _blockers_release_epoch(rig_root, bead, now)
            if release_epoch is None:
                _log("  %s: no signal, daemon-age=%.0fmin, when its blocking dependencies closed could "
                     "not be told (%s) — fail-safe, no alarm" % (bead_id, starve_age_min, release_what))
                continue
            if release_epoch > fsa[bead_id]:
                fsa[bead_id] = release_epoch
                starve_age_min = (now - release_epoch) / 60.0
                _log("  %s: released from its blocking dependencies by %s — the wait counts from there "
                     "(%.1fmin), not from the approval" % (bead_id, release_what, starve_age_min))
                if starve_age_min < effective_starve_min:
                    _log("  %s: no signal, released %.1fmin ago < STARVE_MIN=%d (%s) — grace" % (
                         bead_id, starve_age_min, effective_starve_min, grace_why))
                    continue

        # pilot:held / pilot:held-until:<epoch> — mirrors pilot-dispatcher.sh's
        # _filter_candidates (ga-6om6a RE-FIX, held-until-alone clause ga-80yi6w):
        # the latest/max valid held-until epoch not yet passed holds the bead with
        # or without pilot:held; pilot:held with no valid epoch, or an unreadable
        # stamp, also holds. See _pilot_still_held_reason() docstring for the full
        # rule and for why this replaced gate-fix attempt 1's log-scraping
        # approach (ga-an81u AC1 for the original bare pilot:held signal).
        pilot_held_reason = _pilot_still_held_reason(labels, now)
        if pilot_held_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, pilot_held_reason))
            continue

        # blocked-on:*/waiting-on:*/depends-on:*/next-action:*/pool:refused:* —
        # see _EXTRA_ALARM_SUPPRESS_PREFIXES docstring above (ga-an81u AC1).
        extra_reason = _extra_alarm_suppress_reason(labels)
        if extra_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, extra_reason))
            continue

        # pilot:reclaim-count:N (ga-ag16) — bead drained at least once (worker spawned but
        # made no branch progress) and inflight-reclaim-guard reset it to open for re-dispatch.
        # This is NOT a dispatch failure: the reclaim-guard loop owns re-dispatch retries, and
        # its own cap (N >= RECLAIM_CAP → gate:needs-human, escalated by the guard itself) is
        # the real backstop — same structure as the gate:needs-fix suppression below. Below cap
        # the pilot is actively retrying (drain-cycling, not starving); at/above cap the guard
        # has already escalated (or will next cycle), so emit our own ONE-TIME "reclaim-exhausted"
        # note instead of repeating "dispatch failing" every ALARM_COOLDOWN_SEC.
        reclaim_count = _parse_reclaim_count(labels)
        if reclaim_count >= RECLAIM_CAP:
            _alarm_reclaim_exhausted(rig_root, bead, reclaim_count, now, state)
            continue
        if reclaim_count >= 1:
            _log("  %s: no signal, daemon-age=%.0fmin, pilot:reclaim-count:%d (reclaim-guard "
                 "owns re-dispatch; cap→escalate is the backstop) — no alarm" % (
                 bead_id, starve_age_min, reclaim_count))
            continue

        # gate:needs-fix — bead is in the autonomous gate-fix loop, NOT starving.
        # When a build FAILs the gate, the gate clears story:in-flight + assignee and
        # labels the bead gate:needs-fix (+ gate:fix-attempt:N); the Pilot then re-dispatches
        # a fixer with the reviewer feedback on its OWN cadence. Between a gate FAIL and the
        # next re-dispatch the bead is briefly story:approved + unassigned — which looks
        # identical to a starving approved bead (and starve-age counts from first-seen-approved,
        # so a bead cycling the loop for >STARVE_MIN trips this every gap). It is NOT a dispatch
        # failure: the gate-fix loop owns re-dispatch, and its own fix-cap (gate:fix-attempt:N →
        # gate:needs-human at cap, escalated by the gate itself) is the real backstop — and
        # gate:needs-human is already excluded as a non-buildable signal above. Suppress here.
        if park_labels.GATE_NEEDS_FIX_LABEL in labels:
            _log("  %s: no signal, daemon-age=%.0fmin, gate:needs-fix (gate-fix loop owns "
                 "re-dispatch; cap→needs-human is the backstop) — no alarm" % (
                 bead_id, starve_age_min))
            continue

        # gate:failed — same lifecycle moment as gate:needs-fix (a build just FAILed
        # the gate); depending on exactly when this reconciler runs relative to the
        # gate daemon, a bead can be observed carrying gate:failed before/without
        # gate:needs-fix yet being stamped (ga-an81u AC1: wa-pltmi carried both
        # gate:failed and gate:needs-fix while still getting falsely alarmed).
        # Same suppression rationale as gate:needs-fix above.
        if park_labels.GATE_FAILED_LABEL in labels:
            _log("  %s: no signal, daemon-age=%.0fmin, gate:failed (gate-fix loop owns "
                 "re-dispatch) — no alarm" % (bead_id, starve_age_min))
            continue

        # exec:manual — bead requires human/supervised execution; the headless pool never
        # dispatches it by design (ga-u4sd: 3 beads Mayor approved stayed story:approved +
        # exec:manual and alarmed "starving 90min" every cycle forever, since nothing else
        # here suppresses them). Not a dispatch failure — it's a legitimate final state
        # awaiting a human to run it. Same shape as gate:needs-fix above: suppress the alarm,
        # do NOT reclassify (no target state exists; the bead correctly stays story:approved).
        # Exact-match only (not a prefix check) — exec:auto must keep alarming if it starves.
        if park_labels.EXEC_MANUAL_LABEL in labels:
            _log("  %s: no signal, daemon-age=%.0fmin, exec:manual (awaiting human execution, "
                 "not a dispatch failure) — no alarm" % (bead_id, starve_age_min))
            continue

        # ga-it3e8: ctx:thin — bead has too little context to build; it needs
        # refino, not a builder, and the Pilot is correctly declining to
        # dispatch it. This reconciler had NO concept of ctx:thin at all
        # (grep -c 'ctx:thin' on this file was 0) despite it already being a
        # NAMED member of park_labels.NOT_READY_LABELS — the other two
        # park_labels consumers (imparavel-check.py, throughput-stall-
        # watchdog.py) already recognize it; this reconciler's bespoke
        # starve-alarm check is the one that had fallen out of sync (same
        # class of gap ga-hzt8s/ga-m0ksy already fixed here for other
        # labels). wa-b3eae (story:approved + ctx:thin + refino:creator-
        # swept, no ctx:ready/exec:auto) alarmed "dispatch path failing"
        # every cycle indefinitely, blaming the Pilot for a bead it was
        # correctly leaving alone. Same shape as exec:manual above: suppress
        # the alarm, do NOT reclassify — refino (not this reconciler) owns
        # what happens to a ctx:thin bead next. Exact-match only — ctx:ready
        # must keep alarming if it starves.
        if park_labels.CTX_THIN_LABEL in labels:
            _log("  %s: no signal, daemon-age=%.0fmin, ctx:thin (awaiting refino, "
                 "not a dispatch failure) — no alarm" % (bead_id, starve_age_min))
            continue

        # Pilot dead → can't blame dispatch; don't alarm.
        if not pilot_alive:
            _log("  %s: no signal, daemon-age=%.0fmin, starving BUT pilot dead — no alarm" % (
                 bead_id, starve_age_min))
            continue

        # POOL-CAP CONTAINMENT (ga-9ekn2l): the Pilot itself logged, within the
        # evidence TTL, that it queued THIS bead at a pool session cap — in the newest
        # sweep that walked the bead, which is NOT necessarily the newest sweep at all
        # (evidence is kept across sweeps that did not walk every candidate, see
        # _pilot_cap_evidence). That is the Pilot's own statement of why the bead
        # waits, so it outranks any re-derivation below — in particular
        # _pool_has_capacity(), which answers for the whole pool and can also read
        # "capacity unknown" (unreadable Pilot plist → conservative alarm), i.e. a
        # false "dispatch failing" for a bead the Pilot is deliberately holding.
        # Checked BEFORE that call for a second reason: since ga-zowwdz it reads the
        # cap live, and a correctly read cap makes it `continue` silently ("pool
        # SATURATED — skip alarm", log only) — but this wait must stay visible (the
        # Mayor asked for the alarm to be reclassified, not erased). Scenario
        # (ga-9ekn2l-g2) pins that order. Not counted in `alarmed`: this is
        # deliberately not an alarm about a failure.
        cap_ev = cap_evidence.get(bead_id) if cap_evidence else None
        if cap_ev is not None:
            if cap_ev.get("ceded_to"):
                _log("  %s: daemon-age=%.0fmin, the Pilot ceded it to P0/P1 %s, which waits "
                     "behind the %s session cap (%d/%d) — capacity wait, NOT dispatch failing" % (
                     bead_id, starve_age_min, cap_ev["ceded_to"], cap_ev["pool"],
                     cap_ev["live"], cap_ev["max"]))
            else:
                _log("  %s: daemon-age=%.0fmin, the Pilot queued it at the %s session cap "
                     "(%d active/creating >= %d max) — capacity wait, NOT dispatch failing" % (
                     bead_id, starve_age_min, cap_ev["pool"], cap_ev["live"], cap_ev["max"]))
            _alarm_capacity_wait(rig_root, bead, starve_age_min, cap_ev, cap_evidence,
                                 now, state)
            continue

        # IMPORTANT 1: capacity check — only alarm if builder pool has free slots.
        # A saturated pool means the bead is legitimately queued behind active work.
        has_cap, cap_note = _pool_has_capacity(rig_root, now)
        if not has_cap:
            _log("  %s: starving but pool SATURATED — skip alarm "
                 "(bead legitimately queued; %s)" % (bead_id, cap_note))
            continue
        if "unknown" in cap_note:
            _log("  %s: pool capacity unknown — alarming conservatively (%s)" % (
                 bead_id, cap_note))

        # BUILT (open gate marker references it) → past dispatch, awaiting the gate. NOT a
        # dispatch failure — the reconciler's scope is dispatch. (If the gate never reviews it,
        # that's a GATE bug — ga-pnugy — surfaced elsewhere, not as a false "dispatch failing".)
        # built_ids is None when the HQ marker query itself failed — treat that as UNKNOWN,
        # never as "confirmed not built": firing a dispatch-failing alarm on unreadable data is
        # the same error-vs-empty mistake that made this check a no-op for rig beads for weeks
        # (ga-6927).
        if built_ids is None:
            _log("  %s: no signal, daemon-age=%.0fmin, gate-marker query failed (built-state "
                 "unknown) — fail-safe, no alarm" % (bead_id, starve_age_min))
            continue
        if bead_id in built_ids:
            _log("  %s: no signal, daemon-age=%.0fmin, BUILT (open gate marker) — awaiting "
                 "gate, not a dispatch failure — no alarm" % (bead_id, starve_age_min))
            continue

        # BLOCKED by an open formal dependency (ga-yavyq AC2) — independent of any label.
        # wa-4uh2w carried a real `blocks` dependency on wa-89enh (in_progress) and still
        # alarmed, because until this fix nothing here ever consulted bd's own dependency
        # graph — only labels. blocked_ids is None when the `bd blocked` query itself
        # failed — same fail-safe direction as built_ids is None above: an unreadable
        # dependency-block query must not license the alarm either.
        if blocked_ids is None:
            _log("  %s: no signal, daemon-age=%.0fmin, bd-blocked query failed (dependency-"
                 "block state unknown) — fail-safe, no alarm" % (bead_id, starve_age_min))
            continue
        if bead_id in blocked_ids:
            _log("  %s: no signal, daemon-age=%.0fmin, BLOCKED (open formal dependency, "
                 "`bd blocked`) — no alarm" % (bead_id, starve_age_min))
            continue

        # BUILT BRANCH (ga-tkcam, ga-lzxhi): mirrors pilot-dispatcher.sh's
        # _filter_built — a matching crew/fix branch exists for this bead, so
        # it is past dispatch and awaiting merge/gate, not starving.
        # Branch-existence ALONE is the real _filter_built condition — it
        # never consults pilot.dispatched_at (see _built_branch_reason
        # docstring). Checked LAST: needs a git branch probe, so it only runs
        # for a bead that survived every cheaper suppression above.
        built_reason = _built_branch_reason(bead_id)
        if built_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, built_reason))
            continue

        # BRANCH STRANDED (ga-32u6s): already flagged by this check (a prior cycle)
        # OR by pilot-dispatcher.sh's own ga-8jxe1 classifier (shared label
        # vocabulary) → already surfaced to a human, don't re-alert. Checked before
        # the git probe below so an already-labeled bead skips it entirely.
        if "pilot:orphan-branch" in labels:
            _log("  %s: no signal, daemon-age=%.0fmin, pilot:orphan-branch already "
                 "flagged — no alarm" % (bead_id, starve_age_min))
            continue

        # BRANCH STRANDED (ga-32u6s): a matching crew/fix branch exists, is unmerged,
        # and has sat idle past BRANCH_STRANDED_STALE_HOURS — built work abandoned
        # mid-flight, not a dispatch failure. See _alarm_branch_stranded()'s docstring
        # for why this is checked here rather than relying on pilot-dispatcher.sh's own
        # ga-8jxe1 classifier (unreachable for exactly this case — _filter_built drops
        # the candidate before dispatch_one ever sees it).
        stranded = _branch_stranded_reason(bead_id)
        if stranded is not None:
            s_repo, s_ref, s_age_days = stranded
            _alarm_branch_stranded(rig_root, bead, s_repo, s_ref, s_age_days, now, state)
            alarmed += 1
            continue

        # PILOT WHOLE-SWEEP PAUSE (ga-nq0jo): checked before the per-bead
        # queue-position/gate-depth suppressions below — cheapest of the
        # measurement-based checks (no per-bead lookup at all) and, if the
        # Pilot's last sweep paused entirely, it explains EVERY starving bead
        # in this cycle identically, so there is nothing more specific to
        # learn from the others first. See _pilot_sweep_pause_suppress_
        # reason()'s docstring for the ga-sb11i.4 false-positive this closes.
        sweep_pause_reason = _pilot_sweep_pause_suppress_reason(sweep_pause_state)
        if sweep_pause_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, sweep_pause_reason))
            continue

        # FREE DISK UNDER THE FLOOR (ga-4mxaa8): the pause record above is the Pilot's LAST sweep,
        # up to a sweep old — it cannot see a disk that fell since. This is the disk read NOW, once
        # per cycle, through the same lib the holders use. A new story only the MINI builds is held
        # back by design while the disk is under the floor (pool probes + the Pilot's disk floor,
        # ga-vln2py), whatever its place in the queue — the front of it included — so no per-bead
        # alarm: the beads are folded into ONE disk note (backoff 1h/4h/12h), like the pause-cause
        # fold at the end of this cascade. Not measured / measured ok / a bead of the class the disk
        # does not hold / a bead the NODE takes (node:ok: the disk is the mini's, see
        # _disk_hold_verdict) → None → on to the checks below, exactly as before (the alarm body
        # names the disk state).
        disk_reason = _disk_low_suppress_reason(disk, bead)
        if disk_reason is not None:
            _log("  %s: daemon-age=%.0fmin, %s — folded into the disk-low note (no per-bead alarm)" % (
                 bead_id, starve_age_min, disk_reason))
            pause_agg.add_disk(bead, starve_age_min, disk)
            continue

        # GATE FOCUS MODE (ga-pfnfr5): a whole-sweep pause for everything that is not a fix,
        # decided by Athos (07/10) while the gate queue is the bottleneck. The Pilot never hands
        # such a bead a session, so its wait is the mode working — three false "dispatch
        # failing" mails on 07/10-13/10 (ga-9t9acg.11 twice, wa-xmr1fw.2.2) before this. Same
        # family and place as the sweep pause above: cheap, no per-bead lookup beyond labels.
        # Checked AFTER built/blocked/branch-stranded, so those more specific findings still
        # win; a fix-class bead or an unmeasured mode is not suppressed here and goes on to the
        # checks below (and, if none explains the wait, to the alarm, whose body names the mode).
        focus_reason = _gate_focus_suppress_reason(gate_focus, labels)
        if focus_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, focus_reason))
            continue

        # TOKEN PACE BRAKE (ga-nx5cqvk.5): same family and place as the gate focus mode above. A P3 (level 1) or P2 (level 2) bead is held by
        # decision while the 4 accounts run above the weekly pace; P0/P1, an unreadable priority and an unmeasured brake are NOT suppressed.
        pace_reason = _token_pace_suppress_reason(token_pace, bead)
        if pace_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, pace_reason))
            continue

        # PILOT DISPATCH-QUEUE POSITION (ga-tky97): the Pilot's own fully-
        # filtered, dispatch-ordered candidate queue (pilot-dispatchable.json)
        # is a more direct, per-bead signal than any label or backlog estimate
        # — if it shows this bead legitimately queued behind other work, the
        # wait is healthy dispatch pacing, not a broken dispatch path (3x false
        # alarm on ga-m3n1x: a correctly-P2 feature behind a P0 and two P1s in
        # a saturated lane — mail ga-wisp-6ab3m74). See
        # _pilot_queue_suppress_reason()'s docstring for the false-positive
        # history and the AC2 false-negative guard (a bead absent from the
        # Pilot's own queue must still alarm). Checked before the gate-queue
        # backlog check below — both are "last, measurement-based"
        # suppressions; this one is the more precise, per-bead signal.
        pilot_queue_suppress_reason = _pilot_queue_suppress_reason(bead_id, dispatchable)
        if pilot_queue_suppress_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, pilot_queue_suppress_reason))
            continue

        # LANE CAPACITY (ga-2yyez case 3 "lane x pool"): _pool_has_capacity above
        # and _pilot_queue_suppress_reason above both miss the same resource —
        # neither knows about the city-wide per-LANE slot budget that actually
        # gates dispatch (pilot-dispatcher.sh's SMALL_SLOTS/BIG_SLOTS). A bead
        # can have a free pool session slot AND sit at queue index 0 (nothing
        # ahead of it) while its own lane is still at zero slots — exactly the
        # wa-zvs2s/wa-3mqpj false positives. See _lane_capacity_suppress_
        # reason()'s docstring for the full root-cause writeup. Checked here,
        # right after queue-position and before the gate-queue backlog check
        # below — same class of measurement-based suppression as both.
        lane_reason = _lane_capacity_suppress_reason(labels, now)
        if lane_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, lane_reason))
            continue

        # GATE QUEUE BACKLOG (ga-dbfm9): the gate-review queue is a separate resource
        # from the builder pool _pool_has_capacity already checked above; a deep
        # backlog there paces down how fast the Pilot effectively gets to new
        # dispatches even with a free pool slot (3 false positives 2026-08-01:
        # wa-skhsx, wa-n2anz, wa-4s4cc — see _gate_queue_suppress_reason()'s
        # docstring for the full incident analysis). Checked LAST, right before the
        # alarm itself — every other, cheaper/more-specific suppression above still
        # wins first.
        gate_suppress_reason = _gate_queue_suppress_reason(
            gate_depth, gate_throughput, starve_age_min)
        if gate_suppress_reason is not None:
            _log("  %s: no signal, daemon-age=%.0fmin, %s — no alarm" % (
                 bead_id, starve_age_min, gate_suppress_reason))
            continue

        # COMMON CAUSE (ga-5bzrzu): everything above is per-bead and found nothing that
        # explains this wait, but the Pilot's own history may — if it paused the whole sweep in
        # >= PAUSE_COMMON_MIN_PCT % of the sweeps of THIS bead's wait window, the pause is the
        # cause it shares with every other bead in the same spot (11/10: 20+ mails, one cause).
        # Fold it into the per-cause note instead of mailing it alone. Unmeasurable or below the
        # bar → None → the per-bead alarm below, exactly as before. Not counted in `alarmed`
        # and no per-bead alarm state: this is deliberately not an alarm about a failure.
        pause_attr = pause_agg.attribute(starve_age_min, _is_node_bead(labels))
        if pause_attr is not None:
            _log("  %s: daemon-age=%.0fmin, the Pilot paused %d of the last %d sweeps of this "
                 "wait — common cause, folded into the pause-cause note (no per-bead alarm)" % (
                 bead_id, starve_age_min, pause_attr[0], pause_attr[1]))
            pause_agg.add(bead, starve_age_min, pause_attr)
            continue

        # ALARM: buildable bead starving, pilot alive, pool has capacity, dispatch failing.
        _alarm_starving(rig_root, bead, starve_age_min, now, state, gate_depth, gate_throughput,
                         dispatchable, cap_evidence, gate_focus, disk)
        alarmed += 1

    if own_pause_agg:
        pause_agg.flush(state)
    return processed, routed, alarmed


# ── esteira-relacoes step (ga-btu250l) ─────────────────────────────────────────
def _sweep_esteira_relacoes():
    """Blocker labels whose blocker is done come off, and a split mother whose slices are all delivered closes
    (esteira_relacoes.py has the rules and what a read can answer). Returns the counters, or None when the step did
    not run (kill-switch off, or the stubbed world: it reads and writes bd in EVERY store, so the hermetic --selftest
    scenarios — `_bd_approved` stubbed, no `_bd_relacoes_run` — must not reach it; a test of this step sets the seam)."""
    if not ESTEIRA_RELACOES_ENABLED:
        _log("  esteira-relacoes step disabled via ARC_ESTEIRA_RELACOES_ENABLED=0")
        return None
    run = _bd_relacoes_run
    roots = [r.strip() for r in RIG_ROOTS if r.strip()]
    if run is None:
        if _bd_approved is not None:
            return None
        roots = [r for r in roots if os.path.isdir(r)]
        run = lambda root, args: esteira_relacoes.real_bd(root, args, BD_BIN)
    counters = esteira_relacoes.sweep(
        roots, run, dry_run=DRY_RUN, log=_log, max_fixes=ESTEIRA_RELACOES_MAX_FIXES)
    _log("  " + esteira_relacoes.summary_line(counters))
    return counters


# ── slice-type step (ga-2xdj1x) ───────────────────────────────────────────────
def _sweep_feature_slice_types(now=None, state=None):
    """A task bead that is a slice of a feature becomes a feature (feature_slice_type.py has the
    rule, the three answers it can give and the safety limits). Returns the counters dict, or
    None when the step did not run (kill-switch off, or the stubbed world below).

    It reads and writes through bd in EVERY store, so the ~100 hermetic scenarios of --selftest —
    which stub `_bd_approved` and never expect a live bd — must not reach it: with `_bd_approved`
    stubbed and no `_bd_slice_run` of its own, the step stays out (the same signal run_cycle's
    isdir check already uses for "this is a stubbed world"). A test of this step sets
    `_bd_slice_run`. The last counters are kept in state["slice_type_last"] so an `unreadable` that
    does not go away can be seen across cycles; nothing reads that key yet (the log line is the
    count today)."""
    if not FEATURE_SLICE_TYPE_ENABLED:
        _log("  slice-type step disabled via ARC_FEATURE_SLICE_TYPE_ENABLED=0")
        return None
    run = _bd_slice_run
    roots = [r.strip() for r in RIG_ROOTS if r.strip()]
    if run is None:
        if _bd_approved is not None:
            return None
        roots = [r for r in roots if os.path.isdir(r)]
        run = lambda root, args: feature_slice_type.real_bd(root, args, BD_BIN)
    counters = feature_slice_type.sweep(
        roots, run, dry_run=DRY_RUN, log=_log, max_fixes=FEATURE_SLICE_TYPE_MAX_FIXES)
    _log("  " + feature_slice_type.summary_line(counters))
    if isinstance(state, dict):
        state["slice_type_last"] = {
            k: v for k, v in counters.items() if not isinstance(v, list)}
        state["slice_type_last"]["ts"] = now if now is not None else time.time()
    return counters


# ── no-auto-dispatch expiry step (ga-n4iqmbp) ─────────────────────────────────
def _sweep_no_auto_dispatch_expiry(now=None):
    """The expiry step (no_auto_dispatch_expiry.py has the rule). Returns the counters, or None when it did not run
    (kill-switch off, or the stubbed world: like _sweep_feature_slice_types it reads and writes bd in EVERY store, so
    the hermetic --selftest scenarios — `_bd_approved` stubbed, no `_bd_expiry_run` — must not reach it)."""
    if not NO_AUTO_DISPATCH_EXPIRY_ENABLED:
        _log("  no-auto-dispatch expiry step disabled via ARC_NO_AUTO_DISPATCH_EXPIRY_ENABLED=0")
        return None
    run = _bd_expiry_run
    roots = [r.strip() for r in RIG_ROOTS if r.strip()]
    if run is None:
        if _bd_approved is not None:
            return None
        roots = [r for r in roots if os.path.isdir(r)]
        run = lambda root, args: no_auto_dispatch_expiry.real_bd(root, args, BD_BIN)
    counters = no_auto_dispatch_expiry.sweep(
        roots, run, now=now, dry_run=DRY_RUN, log=_log, max_fixes=NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES)
    _log("  " + no_auto_dispatch_expiry.summary_line(counters))
    return counters


# ── main reconciliation cycle ─────────────────────────────────────────────────
def run_cycle(now, state):
    """One full cycle across all rig stores. Returns (processed, routed, alarmed)."""
    _log("=== reconciler cycle: %s ===" %
         datetime.datetime.fromtimestamp(now, tz=datetime.timezone.utc).strftime(
             "%Y-%m-%d %H:%M:%SZ"))

    _prune_state(state, now)
    pilot_alive = _is_pilot_alive(now)
    _log("pilot alive: %s (window=%dmin)" % (pilot_alive, PILOT_ALIVE_WINDOW_MIN))

    # Gate markers live ONLY in the HQ store, never per-rig — index once per cycle
    # (ga-6927), not once per rig_root (the old per-store call was 3x redundant AND
    # queried the wrong store for non-HQ rigs). None = query failed; _process_store
    # treats that as fail-safe (unknown built-state → no alarm), not as "nothing built".
    built_ids = _gate_marker_source_beads()
    if built_ids is None:
        _log("  gate-marker query FAILED — built-bead check degrades fail-safe "
             "(no starve alarms this cycle on the BUILT check; see ga-6927)")

    # Gate-review backlog (ga-dbfm9): also HQ-global — same once-per-cycle
    # reasoning as built_ids above, not once-per-bead (would re-run the same bd
    # query and re-scan the same log tail once per starving bead in this cycle).
    # None = unmeasurable; _gate_queue_suppress_reason() treats that as "cannot
    # confirm suppression" (fail toward alarming), never as an empty/zero queue.
    gate_depth = _gate_queue_depth()
    if gate_depth is None:
        _log("  gate-queue depth query FAILED — starve-alarm queue-backlog "
             "suppression degrades to 'unmeasured' this cycle (see ga-dbfm9)")
    gate_throughput = _gate_queue_throughput(now)
    if gate_throughput is None:
        _log("  gate-queue throughput unmeasurable (log unreadable or tail didn't "
             "reach back %dmin) — starve-alarm queue-backlog suppression degrades "
             "to 'unmeasured' this cycle (see ga-dbfm9)" % GATE_QUEUE_WINDOW_MIN)

    # Pilot dispatch-queue snapshot (ga-tky97): also HQ-independent (the Pilot
    # emits ONE cross-store file) — read once per cycle, not once per bead.
    # None = missing/stale/unreadable; _pilot_queue_suppress_reason() treats
    # that as "cannot confirm queue position" (fail toward alarming, AC3),
    # never as "bead not queued".
    dispatchable = _read_pilot_dispatchable(now)
    if dispatchable is None:
        # ga-abfcdz: absent/malformed/stale must not share one log phrase —
        # see _pilot_dispatchable_unreadable_reason()'s docstring.
        _dispatchable_reason = _pilot_dispatchable_unreadable_reason(now)
        _dispatchable_reason_text = _PILOT_DISPATCHABLE_REASON_TEXT.get(
            _dispatchable_reason, "missing/stale/unreadable")
        _log("  pilot-dispatchable.json %s — starve-alarm "
             "queue-position suppression degrades to 'unmeasured' this cycle "
             "(see ga-tky97, ga-abfcdz)" % _dispatchable_reason_text)

    # Pilot whole-sweep pause state (ga-nq0jo): also HQ-independent, read once
    # per cycle. None = missing/stale/unreadable; _pilot_sweep_pause_suppress_
    # reason() treats that as "cannot confirm pause state" (fail toward
    # alarming), never as "confirmed not paused".
    sweep_pause_state = _read_pilot_sweep_pause_state(now)
    if sweep_pause_state is None:
        _log("  pilot-sweep-pause-state.json missing/stale/unreadable — "
             "starve-alarm sweep-pause suppression degrades to 'unmeasured' "
             "this cycle (see ga-nq0jo)")

    # Pool-cap containment evidence (ga-9ekn2l): what the Pilot ITSELF logged as
    # QUEUED at a pool session cap (kept across sweeps that did not walk every
    # candidate, bounded by the per-line TTL). The Pilot log is HQ-wide, so read
    # once per cycle. None = log unreadable; _process_store() / _alarm_starving()
    # treat that as NÃO MEDIDO (containment neither confirmed nor ruled out), never
    # as "no bead is held at the cap". The same goes for a bead missing from a map
    # whose newest sweep did not walk every candidate (.walked_all False).
    cap_evidence = _pilot_cap_evidence(now)
    if cap_evidence is None:
        _log("  pilot log unreadable or holds no fresh evaluating sweep — starve-alarm "
             "pool-cap containment degrades to 'unmeasured' this cycle (see ga-9ekn2l)")
    else:
        _log("  pilot pool-cap evidence: %d bead(s) with a fresh 'QUEUED at a session cap' "
             "line; a bead missing from it is %s" % (
             len(cap_evidence),
             "MEASURED not-held (the newest sweep walked every candidate)"
             if getattr(cap_evidence, "walked_all", False) else
             "UNMEASURED (%s)" % (getattr(cap_evidence, "why", "") or _CapEvidence.why)))

    # Gate focus mode (ga-pfnfr5): also city-wide, read once per cycle. None = NÃO MEDIDO (state
    # file missing/corrupt/stale or the lib did not answer); _gate_focus_suppress_reason() reads
    # that as "cannot confirm the mode is on" — it never suppresses — and the alarm body says so.
    gate_focus = _read_gate_focus(now)
    if gate_focus is None:
        _log("  gate focus mode NÃO MEDIDO (gate-focus.state missing/corrupt/stale, or "
             "gate-focus-lib.sh did not answer) — a new build held back by the mode is not "
             "recognised this cycle, the alarm keeps firing and says so (see ga-pfnfr5)")
    else:
        _log("  gate focus mode: %s%s" % (
             "ON" if gate_focus.get("active") else "OFF",
             " (gate queue=%s)" % gate_focus.get("depth") if gate_focus.get("depth") else ""))

    # Token pace brake (ga-nx5cqvk.5): also city-wide, read once per cycle. None = NÃO MEDIDO (state missing/corrupt/stale, or token-pace-mode.py
    # did not answer); _token_pace_suppress_reason() reads that as "cannot confirm the brake is on" — it never suppresses.
    token_pace = _read_token_pace(now)
    if token_pace is None:
        _log("  token pace brake NÃO MEDIDO (token-pace.state missing/corrupt/stale, or token-pace-mode.py did not answer) — a bead held back by the "
             "brake is not recognised this cycle, the alarm keeps firing (see ga-nx5cqvk.5)")
    else:
        _log("  token pace brake: nível %d" % token_pace["level"])

    # Free disk (ga-4mxaa8): also city-wide, read once per cycle. None = NÃO MEDIDO (lib missing or
    # not sourceable, df unreadable); _disk_low_suppress_reason() reads that as "cannot confirm the
    # disk is low" — it never suppresses — and the alarm body says so.
    disk = _read_disk_state()
    if disk is None:
        _log("  free disk NÃO MEDIDO (disk-headroom-lib.sh did not answer or df gave no number) — a "
             "new story held back by a low disk is not recognised this cycle, the alarm keeps firing "
             "and says so (see ga-4mxaa8)")
    else:
        _log("  free disk: %s MB (floor %s MB) — %s" % (
             disk.get("free_mb"), disk.get("floor_mb"),
             "UNDER the floor: the mini holds new stories back (a node:ok bead is not held)"
             if disk.get("state") == "low" else "ok"))

    total_p = total_r = total_a = 0
    pause_agg = _PauseAggregator(now)   # ga-5bzrzu: one per cycle, shared by every rig

    for rig_root in RIG_ROOTS:
        rig_root = rig_root.strip()
        if not rig_root:
            continue
        # In production, skip non-existent directories.
        # When _bd_approved is stubbed (selftest), skip the isdir check — trust the stub.
        if _bd_approved is None and not os.path.isdir(rig_root):
            _log("  [%s] directory not found — skipping" % rig_root)
            continue
        # Dependencies are rig-scoped (unlike built_ids, HQ-global) — query per rig_root,
        # same cadence as the story:approved query itself (ga-yavyq AC2).
        blocked_ids = _blocked_bead_ids(rig_root)
        if blocked_ids is None:
            _log("  [%s] bd-blocked query FAILED — dependency-block check degrades "
                 "fail-safe (no starve alarms this cycle for this rig on the BLOCKED "
                 "check; see ga-yavyq)" % rig_root)
        try:
            p, r, a = _process_store(rig_root, now, state, pilot_alive, built_ids,
                                      blocked_ids, gate_depth, gate_throughput,
                                      dispatchable, sweep_pause_state, cap_evidence,
                                      pause_agg, gate_focus, disk, token_pace)
            total_p += p
            total_r += r
            total_a += a
        except Exception as e:
            _log("  [%s] UNEXPECTED ERROR (fail-open): %r" % (rig_root, e))

    try:
        pause_agg.flush(state)
    except Exception as e:
        _log("  pause-cause note UNEXPECTED ERROR (fail-open): %r" % (e,))

    # ga-btu250l: a done blocker lets its bead go, a split mother with every slice delivered closes — its own
    # fail-open try, like the steps around it.
    try:
        _sweep_esteira_relacoes()
    except Exception as e:
        _log("  esteira-relacoes step UNEXPECTED ERROR (fail-open): %r" % (e,))

    # ga-2xdj1x: a slice of a feature is a feature — its own fail-open try, so a problem in this
    # step can never cost the story:approved work above (or the "cycle done" line below).
    try:
        _sweep_feature_slice_types(now, state)
    except Exception as e:
        _log("  slice-type step UNEXPECTED ERROR (fail-open): %r" % (e,))

    # ga-n4iqmbp: `pilot:no-auto-dispatch` with no owner expires after 24 h (its own fail-open try, like the step above)
    try:
        _sweep_no_auto_dispatch_expiry(now)
    except Exception as e:
        _log("  no-auto-dispatch expiry step UNEXPECTED ERROR (fail-open): %r" % (e,))

    _log("cycle done:%d processed, %d routed, %d alarmed" % (total_p, total_r, total_a))
    return total_p, total_r, total_a


# ── main entry point (one-shot — launchd controls cadence via StartInterval) ──
def main():
    if not ENABLED:
        _log("disabled via APPROVED_RECONCILER_ENABLED=0 — no-op")
        return

    _log("approved-state-reconciler starting "
         "(STARVE_MIN=%d FLOW_GRACE_MIN=%d DRY_RUN=%s)" % (
          STARVE_MIN, FLOW_GRACE_MIN, DRY_RUN))

    state = _load_state()
    try:
        run_cycle(time.time(), state)
        _save_state(state)
    except Exception as e:
        _log("cycle error: %r" % e)
        raise


# ── selftest ──────────────────────────────────────────────────────────────────
def _selftest():
    """Hermetic selftest — stubs all I/O via module globals. sys.exit(1) if any fail.

    Scenarios:
      (a)       on-device-labeled → routed to needs-device
      (b)       on-device by TITLE keyword (no label) → NOT routed + flag emitted [INVERTED]
      (wa-yez60) buildable bead "Consolidar painel warming (/aquecimento)" → NEVER routed
      (c)       needs-human label → routed
      (d)       story:blocked label → routed (label-based, not keyword)
      (e)       gate:passed → story:approved removed, no new state label added
      (ga-kyvpk) gate:passed + delivery:failed, no terminal label → story:approved
                left in place (story-delivery.sh's own Step 1 retries a
                delivery:failed bead every cycle on its own; this reconciler
                must not strip its way out from under that retry)
      (ga-kyvpk-b) falsification: same as above but story:done ALSO present →
                normal post-build strip resumes (carve-out doesn't swallow a
                genuinely-done bead forever)
      (f)       NO signal + in-flight label → no action
      (g)       NO signal + daemon-age>STARVE_MIN + pilot alive → ALARM
      (h)       NO signal + daemon-age>STARVE_MIN + pilot DEAD → no alarm
      (i)       mayor-assigned + starving → ledger note only, NO alarm
      (j)       NO explicit signal + ambiguous content → NEVER routed (safety)
      (k)       DRY_RUN=1 → zero label/comment/mail mutations
      (l)       idempotency — already-routed bead no longer has story:approved → no-op
      (m)       per-store bd error → that store skipped, others processed, no crash
      (n)       add-before-remove: label add fails → story:approved NOT removed
      (o)       first_seen_approved: starve alarm fires despite fresh updated_at
      (p)       gate:needs-fix bead in gate-fix loop → no starve alarm
      (q)       BUILT bead (open gate marker) → no starve alarm
      (r)       pilot:reclaim-count:1 (below RECLAIM_CAP) → no starve alarm (ga-ag16)
      (s)       pilot:reclaim-count:RECLAIM_CAP → no starve alarm; ONE reclaim-exhausted
                note (comment + ledger + low-prio notify), NOT a mayor mail (ga-ag16)
      (t)       reclaim-exhausted note does not repeat across cycles (ga-ag16)
      (u)       exec:manual bead → no starve alarm (awaiting human execution) (ga-u4sd)
      (v)       exec:auto bead (not exec:manual) → STILL alarms — regression guard, exact-
                label match must not swallow other exec:* variants (ga-u4sd)
      (w)       BUILT bead in a NON-HQ rig, no flowing label → no starve alarm — isolates
                the built_ids store-scope fix (queries HQ, not rig_root) (ga-6927)
      (x)       gate:reviewing label, no marker anywhere → no starve alarm — isolates the
                _is_flowing fix (ga-6927)
      (y)       no marker, no gate:*, not flowing → STILL alarms — regression guard, the
                ga-6927 fix must not become over-permissive
      (z)       HQ gate-marker query FAILS (built_ids=None) → no starve alarm — fail-safe,
                error must not collapse into "nothing built" (ga-6927)
      (aa)      HQ gate-marker query returns UNPARSEABLE JSON (rc=0) via the REAL _sh +
                _parse_bd_json path, not the _bd_gate_markers test seam — closes the gap
                where gate attempt 1 left the actual parse-failure branch uncovered (z
                only exercises the seam) (ga-6927 gate attempt 1 FAIL)
      (bb)      AC1 (ga-an81u): each extra-suppress label (blocked-on:*, waiting-on:*,
                depends-on:*, next-action:*, pool:refused:*, gate:failed, bare pilot:held)
                individually blocks the starve alarm
      (cc)      AC2 (ga-an81u): alarm body no longer asserts the false absolute claim
                "NO explicit non-buildable signal" — says what was actually checked
      (dd)      AC3 (ga-an81u): escalating backoff — +40min repeat suppressed (the OLD
                flat 30min cooldown would have refired), +61min fires as repeat #2 with
                notify priority demoted to 2 (AC4)
      (ee)      AC3 (ga-an81u): escalation continues to the 4h tier — +3h after the 2nd
                alarm suppressed, +4h1min fires as repeat #3
      (ff)      AC3 (ga-an81u): escalation caps at 12h — +11h after the 3rd alarm
                suppressed, +12h1min fires repeat #4, another +12h1min fires repeat #5
                (cap holds, never grows further, never fully silences)
      (gg)      AC3 (ga-an81u): a label-set change resets the escalation and fires
                immediately even well inside the current backoff window
      (hh)      AC3 (ga-an81u): legacy float-only 'alarmed' state (pre-AC3 format)
                migrates cleanly — treated as count=1, no crash in _prune_state
      (ii)      AC1 (ga-1iz2e): keyword flag with no marker label yet → comments
                ONCE and stamps FLAG_REVIEW_LABEL; bead still NOT routed, still
                story:approved (Step 1b safety rail unchanged)
      (jj)      AC1/AC3 (ga-1iz2e): keyword flag with FLAG_REVIEW_LABEL already
                present (as bd would report it after (ii)'s label-add landed) →
                ZERO additional comments — the old flat 30min cooldown would have
                refired here; this is the +60-comments-in-4h regression guard
      (kk)      AC1 (ga-yavyq): bare "blocked:<reason>" label suppresses the alarm
                same as blocked-on:/waiting-on:/etc — namespace unification
      (ll)      AC2 (ga-yavyq): bead with an OPEN formal 'blocks' dependency
                (present in `bd blocked`) suppresses the alarm, independent of
                any label
      (mm)      AC3 (ga-yavyq) falsification: dep CLOSED (not in `bd blocked`)
                + no blocking label → STILL alarms (AC2 fix isn't over-permissive)
      (nn)      AC3 (ga-yavyq) fail-safe: `bd blocked` query FAILS (blocked_ids=
                None) → no starve alarm, same direction as built_ids=None (z)
      (oo)      ga-hzt8s deliverable 1: the real bd-list query's --status arg is
                'open,in_progress,deferred', not just 'open'
      (pp)      ga-hzt8s regression guard: a bead with a stale flowing signal
                (pilot:dispatched) PLUS an explicit routing label (gate:needs-
                human) still gets routed — classify() takes precedence over a
                stale flowing/assignee signal, matching pre-existing open-bead
                behavior (live repro: wa-srgv, wa-6cx36)
      (rr)      ga-tkcam: built branch exists → no starve alarm (mirrors
                pilot-dispatcher _filter_built)
      (ss)      ga-lzxhi: built branch exists but this bead was never
                individually dispatched (multi-bead branch shape — a sibling
                bead triggered the original dispatch) → STILL no starve
                alarm; _filter_built keys off the branch alone, never
                pilot.dispatched_at, so this check can't either (live repro:
                wa-4s4cc paged the Mayor 2x while digo-wa built it on
                crew/digo/wa-4s4cc)
      (tt)      falsification: NO built branch → STILL alarms (fix isn't
                over-permissive)
      (uu)      ga-6om6a RE-FIX (gate-fix attempt 2, replaces log-scraping attempt
                1): pilot:held + pilot:held-until:<PAST epoch> (expired hold) +
                no other signal → STILL alarms — mirrors _filter_candidates
                treating an expired hold as NOT held, exactly (falsification:
                a bare presence check would wrongly suppress here forever)
      (vv)      ga-6om6a RE-FIX falsification: pilot:held + pilot:held-until:
                <FUTURE epoch> (not yet expired) → no alarm
      (ww)      ga-6om6a RE-FIX (ga-4aree accumulation shape): MULTIPLE
                pilot:held-until labels on the same bead (they accumulate,
                never get pruned) — an older EXPIRED stamp plus a newer
                still-valid one → must take the MAX/latest, not the first →
                no alarm
      (xx)      ga-6om6a RE-FIX: pilot:refused-reason:<slug> label (the
                PERMANENT audit label inflight-reclaim-guard.py promotes
                pool:refused[:reason] into, ga-uvfs6) → no alarm
      (ga-32u6s-a) stranded unmerged crew/fix branch, idle past
                BRANCH_STRANDED_STALE_HOURS, unassigned → branch-stranded
                alert fires (NOT the generic "dispatch failing" alarm) —
                wa-juety repro (6 days / 83min-scale starvation with the
                wrong diagnosis, root cause: _filter_built vetoes dispatch
                candidacy on branch-existence alone, so ga-8jxe1's own
                smarter classifier — which lives inside dispatch_one() —
                never gets a chance to run on this exact case)
      (ga-32u6s-b) falsification: no branch signal at all → STILL alarms via
                the generic starve path (fix isn't over-permissive)
      (ga-32u6s-c) bead already carries pilot:orphan-branch (this check's own
                prior cycle, OR pilot-dispatcher.sh's ga-8jxe1 classifier —
                shared label vocabulary) → skip re-alert entirely, even
                though the branch probe would still report stranded
      (ga-32u6s-d) branch-stranded alert does not repeat across cycles for
                the same bead — local state backstop, mirrors
                _alarm_reclaim_exhausted's one-time-only shape (scenario (t))
      (ga-dbfm9-a) gate queue backlog (depth=30, throughput=5/h) projects a
                wait longer than this bead's age → starve alarm SUPPRESSED
                (the wa-skhsx/wa-n2anz/wa-4s4cc false-positive shape)
      (ga-dbfm9-b) falsification: small backlog (projected drain < bead age)
                → STILL alarms; body carries the measured depth+throughput+
                projected drain (AC1)
      (ga-dbfm9-c) both queue measurements fail (depth query errors, log
                unreadable) → STILL alarms (never silently suppressed on
                unmeasurable data) with body saying "COULD NOT MEASURE",
                never a fabricated 0 (root-class:error-vs-empty, AC4)
      (ga-dbfm9-d) depth=0 (confirmed EMPTY queue) → STILL alarms regardless
                of throughput — explicit non-suppression floor ("não
                desligue a checagem... fila VAZIA continua alarmando")
      (ga-dbfm9-e) throughput=0 measured (e.g. stalled gate) with depth>0 →
                STILL alarms, no division-by-zero crash
      (ga-tky97-a) AC1: bead found in the Pilot's own dispatch queue with 3
                higher-precedence items ahead of it → starve alarm SUPPRESSED
                — the ga-m3n1x 3x false-positive shape (P2 feature correctly
                behind a P0 task + two P1 bugs in a saturated lane)
      (ga-tky97-b) AC2 falsification: bead NOT present in a FRESH dispatch
                queue → STILL alarms — a bead genuinely invisible to the
                Pilot's own queue must keep alarming; this fix must not turn
                a false positive into a false negative
      (ga-tky97-c) falsification: bead is FIRST in the queue (index 0,
                nothing ahead of it) → STILL alarms — this signal has
                nothing to explain an unexplained front-of-queue wait with
      (ga-tky97-d) AC3: pilot-dispatchable.json missing/stale/unreadable →
                STILL alarms, body says "COULD NOT READ" / UNCERTAIN — never
                silently trusts an unmeasured queue (root-class:error-vs-empty)
      (ga-tky97-e) AC4: a second, still-unsuppressed repeat alarm reports the
                queue-position delta since the previous alarm ("changed from
                not found in queue to front of queue"), not just a bare
                repeat count
      (ga-tky97-f) hermetic-selftest-blind-to-bootstrap guard: with the test
                seam OFF, the REAL _read_pilot_dispatchable() (actual file
                I/O + UTC-epoch math, never exercised by a-e above) parses a
                genuinely fresh file, rejects a stale one (past ttl_seconds),
                and returns None for a missing file
      (ga-tky97-g..i) GATE-FEEDBACK fix (attempt 1 FAIL): qpos=None used to
                mean both ABSENT (queue read fine, bead not in it) and
                UNREADABLE (snapshot itself failed this cycle) — a delta
                comparing two such Nones could assert "unchanged" across an
                unmeasured cycle. g/h/i cover the three UNREADABLE-involved
                transitions (prev-unreadable→cur-absent, prev-absent→
                cur-unreadable — the exact reviewer repro — and both-
                unreadable): none may claim unchanged/changed, and h/i assert
                the literal symptom never recurs (same body never pairs
                "COULD NOT READ" with a continuity claim)
      (ga-tky97-j) GATE-FEEDBACK fix overcorrection guard: prev=ABSENT and
                cur=ABSENT are BOTH measured (queue read fine both times, bead
                genuinely not in it) — delta must still say "unchanged"; the
                fix must not blanket every non-int qpos as incomparable
      (ga-32u6s-e) gate-fix-1 regression guard: _real_branch_stranded_reason's
                merge-base ancestry check must fail OPEN (None) when
                `git merge-base --is-ancestor` is unresolvable — both
                r is None (subprocess exception/timeout) and a non-{0,1}
                returncode (e.g. 128, no origin/main ref) — instead of
                silently falling through toward "confirmed unmerged", which
                would misreport an unrelated git failure as a stranded
                branch. Exercises the REAL function (not the
                _bd_branch_stranded stub scenarios a-d use), matching how
                the gate reviewer who caught this actually reproduced it.
      (ga-2yyez-epic-a) _is_epic() recognizes issue_type and the legacy .type
                fallback, and only the literal value 'epic'
      (ga-2yyez-epic-b) epic + story:approved, starving, pilot alive, zero
                other signals → NO alarm, NOT routed, NOT flagged (wa-ielq6:
                5 alarms/33h against a bead the Pilot never dispatches by
                design — issue_type is not a label, so it matched none of
                this reconciler's label-based suppressions)
      (ga-2yyez-epic-c) falsification: same shape but issue_type='bug' (not
                epic) → STILL alarms (fix isn't over-permissive)
      (ga-2yyez-lane-a..d) _latest_sweep_lane_slots(): reads small_slots/
                big_slots off the MOST RECENT normal sweep line (a); a
                paused most-recent sweep has no slots to report → None, never
                borrowed from an older normal line (b); a stale most-recent
                line → None (root-class:error-vs-empty) (c); no log lines →
                None (d)
      (ga-2yyez-lane-e) _lane_capacity_suppress_reason(): suppresses iff the
                bead's OWN lane (lane:small/lane:big label) is measured at
                zero slots in the latest sweep; never suppresses when the
                bead carries neither lane label or when slots are
                unmeasurable
      (ga-2yyez-lane-f) END-TO-END, mirrors wa-zvs2s: lane:small bead, front
                of an unmeasurable dispatch queue, pool has capacity, but the
                latest sweep logged small_slots=0 → NO alarm — the false
                positive neither _pool_has_capacity (measures POOL session
                count) nor _pilot_queue_suppress_reason (measures queue
                POSITION, not per-lane slots) can catch alone
      (ga-2yyez-lane-g) falsification, mirrors wa-3mqpj sweep B: same shape
                but small_slots=1 → STILL alarms (fix is not a blanket
                suppress)
      (ga-2yyez-lane-h) cross-lane isolation: small_slots=0 but the bead is
                lane:big with big_slots=1 → STILL alarms — small-lane
                saturation must never suppress a big-lane bead
      (ga-9ekn2l-a..f) _pilot_cap_evidence() — the Pilot's OWN "QUEUED at pool
                session cap" log line as per-bead evidence: both REAL emission
                shapes parse, verbatim (a); a whole-sweep deferral neither
                supersedes nor refreshes evidence and the TTL bounds it (b); a
                bead absent from a later FULL-WALK evaluating sweep is no
                longer cap-held (c); lines of the sweep still running overlay
                without disproving the older ones (d); unreadable log → None
                vs read-but-empty → {} (e); an undatable line is never
                evidence (f)
      (ga-9ekn2l-b2) the per-line TTL drops a STALE cap line riding along with
                FRESH evidence (old completed sweep + long deferral + a fresh
                in-progress sweep)
      (ga-9ekn2l-g) END-TO-END, mirrors wa-ho1ol (1774min, mail ga-wisp-frc2n):
                front-of-queue bead whose pool the Pilot itself logged as at
                cap, while _pool_has_capacity cannot say "saturated" (the
                selftest's Pilot plist is unreadable → "capacity unknown" →
                conservative alarm) → NO "dispatch failing"; exactly ONE
                capacity-wait note; no flow-authority claim, no human-touch
                row, no push
      (ga-9ekn2l-g2) same bead and log, but the live cap is READ correctly
                (throwaway plist WA=2, 2 wa-worker active): _pool_has_capacity
                would `continue` silently ("pool SATURATED"); the evidence check
                runs first, so the wait is still reported — exactly ONE
                capacity-wait note, 0 "dispatch failing", no silent skip
      (ga-9ekn2l-h,i) falsification: no cap line for the bead in the latest
                evaluating sweep (h), or a cap line only in an OLDER sweep (i)
                → STILL "dispatch failing", body says the cap was checked and
                is not the cause
      (ga-9ekn2l-j) volume: 3 cap-queued beads x every rig → ONE note per pool;
                none inside the backoff; repeat #2 after 1h; a change of the
                cap itself fires immediately
      (ga-9ekn2l-l) third state: cap evidence unmeasured → alarm kept, body
                says NÃO MEDIDO, never "not held"
      (ga-9ekn2l-m,o) DRY_RUN mails and records nothing; _prune_state expires
                capacity_wait entries
      (ga-9ekn2l-e2,f2) self-audit fixes: a readable log holding NO evaluating
                sweep (only deferral/pause lines) is unmeasured (None), not
                "measured: nothing capped" (e2); a cap line dated in the FUTURE
                beyond the skew allowance is dropped, one inside it kept (f2)
      (ga-9ekn2l-p,q) a capacity_wait record with a corrupt count does not
                abort the rig's cycle — the note still goes out (p); a failed
                mail send is logged, never silent (q)
      (ga-9ekn2l-c2,h2,r,r2,r3,w) GATE-FIX 1 (attempt 1 FAIL: every completed
                sweep was read as a full walk, so a bead absent from a sweep
                that DISPATCHED — whose lane stopped at slots_left=0 — lost its
                evidence and the alarm claimed "did NOT queue it"). A sweep
                counts as a full walk only if dispatched=0, both lanes started
                with a slot and no lane loop was cut short (c2: a dispatching
                sweep keeps older evidence; h2/r3: the alarm body says NÃO
                MEDIDO there; w: the whole class of non-walk reasons, plus
                running-only and stale-walk). r/r2: the REAL 2026-09-19
                16:37/16:52/17:07 sweeps, verbatim — wa-c8s2w stays explained
                across the dispatching sweep, ONE note naming the pool's newest
                cap although the kept lines mix caps 4 and 2
      (ga-pfnfr5-a..h) gate focus mode: a new build held back by the mode (ON, outside the fix class)
                is not "dispatch failing" — a: the repro, log names the mode; b: fix-class beads
                still alarm, mixed cycle; c: OFF does not suppress; d: NOT MEASURED does not
                suppress and the body says NÃO MEDIDO; e: a caller that did not measure it; f: the
                predicate and its near-misses; g: drift guard against the Pilot's own label set;
                h: the REAL reader through the real lib (ON/OFF/stale/future/corrupt/missing/
                lib missing/garbage)
      (ga-5bzrzu-a..l) one note per COMMON CAUSE for the "Pilot pausado" starving
                mails — a: replay of the 11/10 flood (12 beads x 3 rigs → 1 note,
                count + 5 oldest, no push/ledger/flow-authority); b: a bead whose OWN
                window shows no pause keeps its own mail; c: 1h/4h backoff; d: an
                unreadable window is UNMEASURED, never a cause; e: the >=25% boundary
                (14/56 in, 13/56 out); f: the 10-sweep floor; g: mixed reasons share
                ONE bucket (a flip of the dominant reason does not re-fire); h: DRY_RUN;
                i: a failed send is logged; j: prune + corrupt record; k: a direct
                _process_store() call aggregates too; l: the reason classifier on the
                REAL log shapes
      (ga-d3b5yr-a..c) a bead PARKED by a label the pool probes refuse is not starving —
                a: per bead (needs-human-decision / blocked-reason:decision / needs-human-
                followup → no 'dispatch failing' mail); b: replay of the 19/10 "nota #12"
                (a Pilot paused in 17 of 56 sweeps, the only two waiting beads parked for the
                Athos → no 'Pilot pausado' note) plus its control (parked + one buildable
                bead → the note counts and names ONLY the buildable one); c: layer 2 end to
                end against a throwaway pool-probe-vetoes.sh (an exact label / a prefix that
                lives only in the list is quiet, an unrelated bead alarms, an unreadable list
                puts both back to alarming). The selftest pins the REAL list to a missing file
                everywhere else, so (u) and (ga-it3e8-a) are answered by their own handlers
      (ga-xow2igp-a..h) a bead the Pilot HOLDS until its defer_until (the date decides, whatever the status
                string says, as in the Pilot's own filter) is not starving — a: the repro (no mail, no push,
                wait clock and alarm record dropped); b: the line (a minute past / equal to now alarm, one
                second ahead is held); c: a whole life cycle by cycle (the wait counts from the release, as a
                FIRST alarm); d, e: neither the disk note nor the pause-cause note counts or names it; f: status
                open / no status are held too; g: controls (no date, an unreadable date, a held bead is still
                routed out by its labels); h: the reader over 20 shapes (offsets, a 9-digit fraction, the ends
                of the calendar, what is not a timestamp)
    """
    global _bd_approved, _bd_label_add, _bd_label_remove, _bd_comment
    global _do_notify, _do_mail_mayor, _read_pilot_log_lines, _bd_gate_markers, _sh
    global _bd_blocked, _bd_blocker_rows, _bd_show_full, _bd_has_built_branch, _bd_branch_stranded
    global _read_pilot_dispatchable_file, _read_pilot_sweep_pause_state_file
    global _read_gate_focus_file, _read_disk_state_file, _read_token_pace_file
    global _pilot_dispatchable_reason_file
    global _arc_ledger, _write_flow_authority
    global DRY_RUN, STARVE_MIN, FLOW_GRACE_MIN, ROUTE_COOLDOWN_SEC, ALARM_COOLDOWN_SEC
    global _OWNERSHIP_REPOS, _bd_delivery_branch_prefixes

    ok_count = [0]
    fail_count = [0]

    def _ok(label):
        ok_count[0] += 1
        print("  ok  %s" % label)

    def _bad(label, detail=""):
        fail_count[0] += 1
        print("  FAIL %s%s" % (label, ": " + detail if detail else ""))

    # ── fixed epoch and knobs for reproducibility ─────────────────────────────
    NOW = 1_750_000_000.0
    _STARVE = 20
    globals()["STARVE_MIN"] = _STARVE
    globals()["FLOW_GRACE_MIN"] = 10
    globals()["ROUTE_COOLDOWN_SEC"] = 1800
    globals()["ALARM_COOLDOWN_SEC"] = 1800
    # Hermetic default for the pool-cap read (ga-zowwdz): _pool_cap() does its own file I/O
    # on the INSTALLED Pilot plist, so unstubbed it would read this machine's real
    # ~/Library/LaunchAgents/com.gascity.pilot.plist in every scenario that reaches
    # _pool_has_capacity — making the suite's outcome depend on whichever cap the operator
    # last set. A path that cannot exist → "cap unreadable" → the same conservative
    # alarm-preserving outcome those scenarios always got. Scenarios that DO test the derived
    # cap point PILOT_PLIST at a throwaway plist and restore this afterwards.
    _NO_PILOT_PLIST = "/nonexistent/approved-state-reconciler-selftest/com.gascity.pilot.plist"
    globals()["PILOT_PLIST"] = _NO_PILOT_PLIST
    # Hermetic default for the engine's effective cap (ga-m9x0lb.6): _pool_cap() asks pool-ceiling.sh for
    # it — a bash call against the agents/ and the fragment of whichever city is under test, and the blanket
    # _sh stub below would answer that call "[]". An EMPTY lib path is how the reader is told not to follow
    # the engine at all (the plist number stands, nothing is said), which is what every scenario written
    # before the engine mattered expects. The scenarios that DO test the follow switch it on with _ec_on()
    # and restore this afterwards.
    globals()["POOL_CEILING_LIB"] = ""
    # Hermetic default for the pool probes' veto list (ga-d3b5yr): _pool_probe_vetoes() reads
    # pool-probe-vetoes.sh from the LIVE city tree (the sibling of the pilot-dispatcher.sh launchd runs), not from the
    # branch under test — and it answers for exec:manual and ctx:thin BEFORE their dedicated handlers in
    # _process_store. Unpinned, scenarios (u) and (ga-it3e8-a) pass through that list on a machine that has the city
    # tree and through the handlers on one that does not (gate 19/10: with either handler disabled the suite still
    # said 192/0), so the handlers — the only guard when the list is unreadable — would be unguarded. A path that
    # cannot exist → "could not tell" → the handlers answer. The scenario that DOES test the derived layer points the
    # reader at a throwaway list and restores this afterwards. WARNED starts True: the one-time "list unusable" line
    # is for a file that went missing by accident, not for the one this suite hides on purpose.
    _NO_VETO_FILE = "/nonexistent/approved-state-reconciler-selftest/pool-probe-vetoes.sh"
    globals()["_pool_probe_vetoes_path"] = lambda: _NO_VETO_FILE
    globals()["_POOL_PROBE_VETOES"] = None
    globals()["_POOL_PROBE_VETOES_WARNED"] = True

    # ── capture lists ─────────────────────────────────────────────────────────
    label_adds = []
    label_removes = []
    comments = []
    mail_calls = []
    notify_calls = []

    def _stub_label_add(root, bid, label):
        label_adds.append((bid, label))
        return True

    def _stub_label_remove(root, bid, label):
        label_removes.append((bid, label))
        return True

    def _stub_comment(root, bid, text):
        comments.append((bid, text))
        return True

    def _stub_mail(subject, body):
        mail_calls.append((subject, body))
        return True

    def _stub_notify(msg, prio):
        notify_calls.append((msg, prio))

    def _stub_sh_fast(args, timeout=20):
        """Fast stand-in for the real _sh() — avoids real subprocess calls (e.g.
        `gc session list --json`, invoked by _pool_has_capacity for every bead
        that reaches the alarm path) so the selftest stays hermetic per its own
        docstring, instead of ballooning in wall-clock as scenario count grows.

        Returns a generic "successful, empty" response (rc=0, stdout="[]") rather
        than a failure — the two real call sites this can reach when their own
        seam is unstubbed (_pool_has_capacity's `gc session list` and
        _gate_marker_source_beads' `bd ... type:quality-gate-marker` fallback)
        need DIFFERENT-looking failure handling: an rc!=0 here would make the
        marker query return None (query error) instead of an empty set, which
        flips built_ids-is-None → "unknown, fail-safe, no alarm" for every
        scenario that doesn't explicitly stub _bd_gate_markers — silently
        suppressing the very alarms scenarios (g)/(o)/(dd)/etc. exist to check
        for. "[]" satisfies both: the marker query parses it as zero rows
        (correct, harmless); gc-session-list's dict .get() raises on a bare
        list, caught by that call site's own try/except → "capacity unknown,
        alarm conservatively" — the same fail-open outcome, just via the
        exception path instead of the empty-stdout path. Every OTHER real _sh
        call site (label add/remove/comment, notify, mail send, the main
        story:approved query) is only reached when its own dedicated seam
        (_bd_label_add etc.) is None, and every scenario in this suite always
        stubs those directly — this generic fallback never reaches them.

        ga-ahn3v: `_gate_queue_depth`'s `bd ... gate-status:queued` fallback
        used to be a third call site this stub covered, back when
        _gate_queue_depth lived inside this file and its bare `_sh(...)` call
        resolved to this same global. The ga-ahn3v extraction moved it (plus
        the other 3 gate-queue-backlog functions) into gate_queue_backlog.py,
        which keeps its own separate `_sh` — rebinding THIS `_sh` no longer
        reaches it. See the `gate_queue_backlog._bd_gate_queue_markers`
        blanket default set right after this stub is installed below.

        ga-lzxhi: `git for-each-ref` (_real_has_built_branch, reached whenever a
        scenario doesn't stub _bd_has_built_branch) is NOT a JSON caller — it
        checks raw stdout non-emptiness for a matched ref. The literal text
        "[]" is non-empty, so the JSON-shaped default used to read as "a ref
        was found", falsely suppressing the alarm on EVERY scenario that
        reaches the built-branch check without an explicit
        _bd_has_built_branch stub (12 scenarios broke this way when the
        pilot.dispatched_at gate was dropped and this became reachable from
        the main alarm path, not just rr/ss/tt). Real `git for-each-ref` with
        no matches prints nothing, so mirror that here. Every OTHER real _sh
        call site (label add/remove/comment, notify, mail send, the main
        story:approved query) is only reached when its own dedicated seam
        (_bd_label_add etc.) is None, and every scenario in this suite always
        stubs those directly — this generic fallback never reaches them.
        """
        if args and args[0] == "git":
            return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="[]", stderr="")

    _bd_label_add = _stub_label_add
    _bd_label_remove = _stub_label_remove
    _bd_comment = _stub_comment
    _do_mail_mayor = _stub_mail
    _do_notify = _stub_notify
    _sh = _stub_sh_fast
    # ga-9ekn2l HERMETICITY FIX: until now this selftest ran the REAL _arc_ledger
    # and the REAL _write_flow_authority on every alarm-path scenario, so each run
    # (two of them mine, measured) appended fake rows
    # (bead ids like hq-038, wa-001) to the live human-touch/flow ledgers and
    # overwrote the live flow-authority.json with an expired marker. Measured
    # 2026-09-20 with a deliberately strict rule (a bead id of the form hq-NNN or
    # wa-NNN, which no real bead has): AT LEAST 3940 of the reconciler's 5845
    # human-touch rows (67%) and 799 of its 2202 flow-ledger rows (36%) are
    # fixtures — the human-touch metric was mostly test artifacts. Both are stubbed
    # to capture lists now (cleared by _reset()), which also lets a scenario assert
    # what a code path did NOT do — e.g. that a capacity-wait note claims no flow
    # authority and writes no human-touch row. Rows already written are NOT
    # removed here: that ledger is append-only and other processes write it live.
    # The historical rows and the other selftests (not audited) are ga-9d7it9.
    ledger_calls = []
    flow_authority_calls = []
    _arc_ledger = lambda name, data, *, fail_open=False: ledger_calls.append((name, data))
    _write_flow_authority = lambda now, dimension: flow_authority_calls.append(dimension)
    # Hermetic defaults for the gate-queue-backlog module (ga-dbfm9/ga-ahn3v):
    # gate_queue_backlog.py keeps its own separate _sh (deliberately not shared
    # with callers — see that module's docstring), so rebinding _sh above does
    # NOT cover it — neither _gate_queue_depth() nor _gate_queue_throughput()
    # route through this file's _sh/_stub_sh_fast. Both need their OWN blanket
    # default here, or every scenario below that doesn't explicitly test the
    # gate-queue feature would shell out for real / read the REAL
    # quality-gate-dispatcher.log on disk, violating this suite's own "stubs
    # all I/O" docstring — and could non-deterministically suppress an
    # unrelated alarm depending on the live gate queue's actual depth/
    # throughput at the moment the suite happens to run (GATE-FEEDBACK,
    # ga-ahn3v attempt 1: this was caught as a hermetic-selftest regression
    # introduced by extracting these functions out of this file).
    #   depth: confirmed-empty (`[]`) is the same neutral default _stub_sh_fast
    #   used to produce for this call before the extraction — a query/parse
    #   error would be `None` instead, but that's what the (dd)-lettered
    #   scenario explicitly stubs when it wants to test that path.
    #   _gate_queue_suppress_reason() never suppresses on a confirmed-empty
    #   queue, so scenarios that don't care about the gate-queue feature are
    #   unaffected.
    #   throughput: empty tail → unmeasurable (None) → same never-suppress
    #   outcome.
    # Scenarios below that DO test the feature override these directly, same
    # convention as _read_pilot_log_lines.
    gate_queue_backlog._bd_gate_queue_markers = lambda: []
    gate_queue_backlog._read_gate_log_lines = lambda: []
    # Hermetic default for the Pilot dispatch-queue read (ga-tky97): unlike the
    # bd-query seams above, _read_pilot_dispatchable() does its own file I/O
    # (json.load) when _read_pilot_dispatchable_file is unstubbed — it never
    # routes through _sh/_stub_sh_fast, so without this it would read the REAL
    # pilot-dispatchable.json on disk during every scenario below. None
    # (missing/unreadable) → _pilot_queue_suppress_reason() never suppresses —
    # the same neutral, alarm-preserving default any scenario not explicitly
    # testing the queue-position feature relies on. Scenarios below that DO
    # test it override this directly, same convention as _read_gate_log_lines.
    _read_pilot_dispatchable_file = lambda: None
    # Same hermetic default for the whole-sweep pause state (ga-nq0jo): unstubbed, the suite
    # read the LIVE ~/.gc/pilot-sweep-pause-state.json, and whenever the real Pilot happened to
    # be paused (measured 2026-10-11 10:40, ram-pressure WARN) 29 unrelated scenarios failed
    # with "mail_calls=[]" — the file's `at` is "in the future" next to this suite's fixed NOW,
    # so it always reads as fresh. None → "cannot confirm pause state" → never suppresses, the
    # same alarm-preserving default as the dispatchable read above.
    _read_pilot_sweep_pause_state_file = lambda: None
    # Same hermetic default for the gate focus mode (ga-pfnfr5): unstubbed, _read_gate_focus()
    # runs the real gate-focus-lib.sh against the LIVE .gc/gate-focus.state, so whether the
    # city's gate queue happened to be deep would decide the outcome of unrelated scenarios.
    # None (NÃO MEDIDO) never suppresses — the same alarm-preserving default as the two reads above.
    _read_gate_focus_file = lambda: None
    # Same for the token pace brake (ga-nx5cqvk.5): unstubbed, _read_token_pace() would run the real script against the LIVE .gc/token-pace.state,
    # so whether the city's accounts happened to be over the pace would decide unrelated scenarios. None (NÃO MEDIDO) never suppresses.
    _read_token_pace_file = lambda: None
    # And for the free disk (ga-4mxaa8): unstubbed, _read_disk_state() would run the real lib against the
    # LIVE disk, so whether the machine running the selftest happened to be low on space would decide
    # unrelated scenarios. None (NÃO MEDIDO) never suppresses — the same alarm-preserving default.
    _read_disk_state_file = lambda: None

    # ── helpers ───────────────────────────────────────────────────────────────
    def _make_bead(bid, labels=None, title="Test story", assignee="",
                   age_min=5.0, body="", issue_type=None, priority=None):
        """Create a minimal bead dict; age_min=minutes since last updated."""
        epoch = NOW - age_min * 60.0
        bead = {
            "id": bid,
            "title": title,
            "body": body,
            "labels": labels if labels is not None else ["story:approved"],
            "assignee": assignee,
            "updated_at": time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(epoch)),
        }
        if issue_type is not None:
            bead["issue_type"] = issue_type
        if priority is not None:
            bead["priority"] = priority
        return bead

    def _pilot_recent(n=1):
        """n pilot sweep-complete lines within PILOT_ALIVE_WINDOW_MIN of NOW."""
        lines = []
        for i in range(n):
            e = NOW - 60 * i
            ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(e))
            lines.append("%s [pilot-dispatcher] === Pilot sweep complete: "
                         "dispatched=0 ===" % ts)
        return lines

    def _pilot_old():
        """Pilot sweep-complete line OUTSIDE the alive window."""
        e = NOW - (PILOT_ALIVE_WINDOW_MIN + 5) * 60
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(e))
        return ["%s [pilot-dispatcher] === Pilot sweep complete: dispatched=0 ===" % ts]

    def _pilot_recent_at(t):
        """Pilot sweep-complete line within PILOT_ALIVE_WINDOW_MIN of `t` (NOT the
        fixed module NOW). Multi-cycle scenarios that advance `now` by hours across
        several run_cycle() calls must re-derive this per call — _pilot_recent()
        freezes its line at NOW, so a cycle run hours later would see a stale line,
        read the pilot as dead, and mask whatever the scenario is actually testing."""
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(t))
        return ["%s [pilot-dispatcher] === Pilot sweep complete: dispatched=0 ===" % ts]

    def _reset():
        label_adds.clear()
        label_removes.clear()
        comments.clear()
        mail_calls.clear()
        notify_calls.clear()
        ledger_calls.clear()
        flow_authority_calls.clear()
        return {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}

    def _reset_captures():
        """Clear capture lists only — preserves state dict (for multi-cycle tests)."""
        label_adds.clear()
        label_removes.clear()
        comments.clear()
        mail_calls.clear()
        notify_calls.clear()
        ledger_calls.clear()
        flow_authority_calls.clear()

    globals()["DRY_RUN"] = False

    print("\n[reconciler selftest] running scenarios...\n")

    # ── (a) on-device label → routed to story:needs-device ───────────────────
    print("Scenario (a): on-device label → needs-device route")
    _bd_approved = lambda root: [
        _make_bead("hq-001", labels=["story:approved", "story:needs-device"])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    run_cycle(NOW, st)
    removed_approved = ("hq-001", "story:approved") in label_removes
    added_needs_device = ("hq-001", "story:needs-device") in label_adds
    if removed_approved and added_needs_device:
        _ok("(a): story:needs-device label → routed; story:approved removed, story:needs-device added")
    else:
        _bad("(a)", "removes=%s adds=%s" % (label_removes, label_adds))

    # ── (b) on-device title keyword + NO label → NOT routed + flag emitted ──────
    # §4 HARD RAIL: keywords alone must NEVER route (INVERTED from original scenario).
    print("\nScenario (b): on-device title keyword (no label) → NOT routed + flag emitted")
    _bd_approved = lambda root: [
        _make_bead("hq-002", title="feat: warming chip via UIAutomator")]
    st = _reset()
    run_cycle(NOW, st)
    not_removed_b = ("hq-002", "story:approved") not in label_removes
    not_added_device_b = ("hq-002", "story:needs-device") not in label_adds
    flag_comment_b = any(bid == "hq-002" for bid, _ in comments)
    if not_removed_b and not_added_device_b and flag_comment_b:
        _ok("(b): keyword-in-title + no label → NOT routed; story:approved kept; flag emitted")
    else:
        _bad("(b): SAFETY VIOLATION — keyword alone should not route bead",
             "not_removed=%s not_added=%s flag_comment=%s removes=%s adds=%s" % (
             not_removed_b, not_added_device_b, flag_comment_b,
             label_removes, label_adds))

    # ── (wa-yez60 regression) buildable bead with keywords → NEVER routed ──────
    print("\nScenario (wa-yez60): 'Consolidar painel warming (/aquecimento)' + no label → NOT routed")
    _bd_approved = lambda root: [
        _make_bead("wa-yez60", title="Consolidar painel warming (/aquecimento)",
                   labels=["story:approved"])]
    st = _reset()
    run_cycle(NOW, st)
    not_removed_waz = ("wa-yez60", "story:approved") not in label_removes
    not_added_waz = ("wa-yez60", "story:needs-device") not in label_adds
    if not_removed_waz and not_added_waz:
        _ok("(wa-yez60): keyword-in-title buildable bead → NOT routed (regression guard)")
    else:
        _bad("(wa-yez60): REGRESSION — wa-yez60 bead was hidden by keyword route!",
             "removes=%s adds=%s" % (label_removes, label_adds))

    # ── (c) needs-human label → routed ───────────────────────────────────────
    print("\nScenario (c): gate:needs-human:product label → needs-human route")
    _bd_approved = lambda root: [
        _make_bead("hq-003", labels=["story:approved", "gate:needs-human:product"])]
    st = _reset()
    run_cycle(NOW, st)
    if ("hq-003", "story:approved") in label_removes and \
       ("hq-003", "story:needs-human") in label_adds:
        _ok("(c): gate:needs-human:product → routed to story:needs-human")
    else:
        _bad("(c)", "removes=%s adds=%s" % (label_removes, label_adds))

    # ── (c2) ga-m0ksy: BARE needs-human label → routed (THE FIX) ────────────
    # wa-41fry's actual shape (P0, owner-key-exposure, correctly parked awaiting
    # Athos's decision) — was alarmed every cycle indefinitely before this fix
    # because bare "needs-human" matched neither of the two forms _classify()
    # previously checked.
    print("\nScenario (c2): bare 'needs-human' label → needs-human route (ga-m0ksy fix)")
    _bd_approved = lambda root: [
        _make_bead("wa-41fry", labels=["story:approved", "needs-human"])]
    st = _reset()
    run_cycle(NOW, st)
    if ("wa-41fry", "story:approved") in label_removes and \
       ("wa-41fry", "story:needs-human") in label_adds:
        _ok("(c2): bare needs-human → routed to story:needs-human (ga-m0ksy)")
    else:
        _bad("(c2): ga-m0ksy REGRESSION — bare needs-human NOT routed, would alarm forever "
             "on a bead correctly parked awaiting human decision",
             "removes=%s adds=%s" % (label_removes, label_adds))

    # ── (c3) ga-m0ksy: story:needs-human label (exact INPUT form) → routed ──
    # Pre-existing path, unmodified by this fix — asserted here per the bead's
    # own acceptance criteria ("teste cobre as 3 grafias") so all three
    # spellings have an explicit, individually-checkable regression case in
    # one place, not just the prefix form (c) already covered.
    print("\nScenario (c3): story:needs-human label (exact) → needs-human route")
    _bd_approved = lambda root: [
        _make_bead("wa-6xn82", labels=["story:approved", "story:needs-human"])]
    st = _reset()
    run_cycle(NOW, st)
    if ("wa-6xn82", "story:approved") in label_removes and \
       ("wa-6xn82", "story:needs-human") in label_adds:
        _ok("(c3): story:needs-human (exact) → routed to story:needs-human")
    else:
        _bad("(c3)", "removes=%s adds=%s" % (label_removes, label_adds))

    # ── (c4) ga-m0ksy: story:approved with NO park signal at all → STILL alarms ──
    # The acceptance criterion the fix must NOT break: this is the reconciler's
    # actual job (§4 case 3, buildable-but-not-flowing → ALARM). Without this
    # assertion surviving, "recognize bare needs-human" could silently regress
    # into "stop alarming altogether" and nobody would notice until real
    # dispatch failures went quiet.
    print("\nScenario (c4): story:approved, zero park signals, starving → STILL alarms "
          "(ga-m0ksy: the fix must not swallow real dispatch failures)")
    _bd_approved = lambda root: [_make_bead(
        "hq-c4", labels=["story:approved"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_c4 = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_c4["first_seen_approved"]["hq-c4"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_c4)
    alarmed_c4 = any("hq-c4" in subj for subj, _ in mail_calls)
    if alarmed_c4:
        _ok("(c4): no park signal + starving → still alarms (ga-m0ksy did not over-suppress)")
    else:
        _bad("(c4): ga-m0ksy REGRESSION — genuinely starving bead with NO park signal "
             "failed to alarm; the bare-needs-human fix over-reached",
             "mail_calls=%s" % mail_calls)

    # ── (d) story:blocked label → routed ─────────────────────────────────────
    # Keywords alone no longer route; test label-based blocked routing instead.
    print("\nScenario (d): story:blocked label → blocked route (label-based only)")
    _bd_approved = lambda root: [
        _make_bead("hq-004", labels=["story:approved", "story:blocked"])]
    st = _reset()
    run_cycle(NOW, st)
    if ("hq-004", "story:approved") in label_removes and \
       ("hq-004", "story:blocked") in label_adds:
        _ok("(d): story:blocked label → routed to story:blocked")
    else:
        _bad("(d)", "removes=%s adds=%s" % (label_removes, label_adds))

    # ── (e) gate:passed → story:approved removed, no new state label ─────────
    print("\nScenario (e): gate:passed → story:approved removed, no new state added")
    _bd_approved = lambda root: [
        _make_bead("hq-005", labels=["story:approved", "gate:passed"])]
    st = _reset()
    run_cycle(NOW, st)
    removed_approved_e = ("hq-005", "story:approved") in label_removes
    # No new lifecycle label should be added (post-build → delivery owns it)
    added_lifecycle = any(
        bid == "hq-005" and lab.startswith("story:")
        for bid, lab in label_adds)
    if removed_approved_e and not added_lifecycle:
        _ok("(e): gate:passed → story:approved removed, no new story:* label")
    else:
        _bad("(e)", "removed=%s added_lifecycle=%s adds=%s" % (
             removed_approved_e, added_lifecycle, label_adds))

    # ── (f) NO signal + in-flight → no action ────────────────────────────────
    print("\nScenario (f): NO signal + story:in-flight → no action (flowing)")
    _bd_approved = lambda root: [
        _make_bead("hq-006",
                   labels=["story:approved", "story:in-flight"],
                   age_min=_STARVE + 10.0)]
    st = _reset()
    run_cycle(NOW, st)
    if not label_removes and not label_adds and not mail_calls:
        _ok("(f): in-flight → no routing, no alarm (flowing)")
    else:
        _bad("(f)", "removes=%s adds=%s mails=%d" % (label_removes, label_adds, len(mail_calls)))

    # ── (g) NO signal + daemon-age>STARVE + pilot alive → ALARM ──────────────
    # Pre-seed first_seen_approved: daemon has tracked this bead as approved for STARVE+5 min.
    print("\nScenario (g): NO signal + daemon-age>STARVE_MIN + pilot alive → ALARM")
    _bd_approved = lambda root: [_make_bead("hq-007", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-007"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    mailed_g = any("hq-007" in subj for subj, _ in mail_calls)
    notified_g = any("hq-007" in msg for msg, _ in notify_calls)
    if mailed_g and notified_g:
        _ok("(g): starving buildable bead → ALARM fired (gc mail send mayor + notify)")
    else:
        _bad("(g): expected ALARM", "mail_calls=%s notify_calls=%s" % (mail_calls, notify_calls))

    # ── (h) NO signal + daemon-age>STARVE + pilot DEAD → no alarm ────────────
    print("\nScenario (h): NO signal + daemon-age>STARVE + pilot DEAD → no alarm")
    _bd_approved = lambda root: [_make_bead("hq-008", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_old()
    st = _reset()
    st["first_seen_approved"]["hq-008"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    if not mail_calls and not notify_calls:
        _ok("(h): pilot dead → no alarm (can't blame dispatch path when pilot is down)")
    else:
        _bad("(h)", "mail_calls=%d notify_calls=%d" % (len(mail_calls), len(notify_calls)))

    # ── (ga-zowwdz-a/b) the pool cap is DERIVED from the Pilot plist, not copied ──
    # POOL_BY_RIG_BASENAME used to hold hand-copied caps (WA 4, PS 2) that had drifted from
    # the live ones (WA 2, PS 1). A number too HIGH raises a false "dispatch failing" alarm on
    # a capped pool; a number too LOW silently swallows a real one. Both directions are pinned
    # here through the real run_cycle → _process_store → _pool_has_capacity path, against a
    # throwaway Pilot plist — and each one FAILS on the pre-fix code, which never reads it.
    import contextlib
    import io
    import plistlib   # local on purpose: the scenario builds its own throwaway plist
    import tempfile

    def _wa_store_only(bead):
        """Serve `bead` from the WhatsApp store only (the other stores stay empty), so the
        pool mapping in play is unambiguous."""
        return lambda root: [bead] if os.path.basename(root.rstrip("/")) == "whatsapp_automation" else []

    def _fake_session_list(template, n, real_bash=False):
        """A `gc session list --json` reporting `n` active `template` sessions; every other
        _sh call falls through to the suite's blanket stub. real_bash=True lets ONE more call
        through to a real bash — the engine-cap read of ga-m9x0lb.6 (its $0 is "engine-cap") —
        so a whole run_cycle can be driven against the real pool-ceiling.sh."""
        payload = json.dumps({"sessions": [{"template": template, "state": "active"}] * n})

        def _fake(args, timeout=20):
            if SESSION_LIST_SHIM in list(args):
                return subprocess.CompletedProcess(args=args, returncode=0, stdout=payload,
                                                   stderr="")
            if real_bash and list(args[:2]) == ["bash", "-c"] and list(args[3:4]) == ["engine-cap"]:
                return _ec_true_sh(args, timeout)
            return _stub_sh_fast(args, timeout)
        return _fake

    def _run_wa_cap_cycle(bead_id, live_cap, active, real_bash=False):
        """One run_cycle over a starving WA bead with a throwaway Pilot plist setting
        PILOT_WA_WORKER_MAX=live_cap and `active` wa-worker sessions running. Returns
        (alarmed, captured_stdout); the suite's globals are restored afterwards."""
        global _sh
        fd, plist_path = tempfile.mkstemp(prefix="arc-selftest-pilot-", suffix=".plist")
        with os.fdopen(fd, "wb") as f:
            plistlib.dump({"EnvironmentVariables": {"PILOT_WA_WORKER_MAX": str(live_cap)}}, f)
        globals()["PILOT_PLIST"] = plist_path
        _sh = _fake_session_list("wa-worker", active, real_bash)
        try:
            globals()["_bd_approved"] = _wa_store_only(
                _make_bead(bead_id, age_min=_STARVE + 5.0))
            globals()["_read_pilot_log_lines"] = lambda: _pilot_recent()
            st = _reset()
            st["first_seen_approved"][bead_id] = NOW - (_STARVE + 5) * 60
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                run_cycle(NOW, st)
            sys.stdout.write(buf.getvalue())   # keep the suite's own output complete
            alarmed = (any(bead_id in subj for subj, _ in mail_calls)
                       or any(bead_id in msg for msg, _ in notify_calls))
            return alarmed, buf.getvalue()
        finally:
            _sh = _stub_sh_fast
            globals()["PILOT_PLIST"] = _NO_PILOT_PLIST
            os.unlink(plist_path)

    print("\nScenario (ga-zowwdz-a): operator LOWERED the cap (plist WA=2, old table said 4), "
          "pool full at 2/2 → NO alarm, skip line names cap + origin")
    alarmed_a, out_a = _run_wa_cap_cycle("wa-capa", live_cap=2, active=2)
    if not alarmed_a and "cap 2 from plist" in out_a:
        _ok("(ga-zowwdz-a): capped pool (2/2 live cap) → no false 'dispatch failing' alarm; "
            "the skip is logged with 'cap 2 from plist'")
    else:
        _bad("(ga-zowwdz-a)", "alarmed=%s cap-named-in-log=%s" % (
             alarmed_a, "cap 2 from plist" in out_a))

    print("\nScenario (ga-zowwdz-b): operator RAISED the cap (plist WA=6, old table said 4), "
          "4 running → room left → ALARM (the old table swallowed it silently)")
    alarmed_b, out_b = _run_wa_cap_cycle("wa-capb", live_cap=6, active=4)
    if alarmed_b and "SATURATED" not in out_b:
        _ok("(ga-zowwdz-b): pool has room under the live cap (4/6) → starving bead still "
            "alarms; not skipped as 'saturated'")
    else:
        _bad("(ga-zowwdz-b)", "alarmed=%s saturated-skip-logged=%s" % (
             alarmed_b, "SATURATED" in out_b))
    _reset()   # the two scenarios above leave capture lists populated

    # ── (ga-zowwdz-c) _pool_cap(): read / not-read / diverged stay three different answers ──
    # Deriving the cap is only an improvement if NO failure of the derivation can ever read as
    # "the cap is N" (root-class:error-vs-empty) — a hand-copied constant was exactly a number
    # that looked right and was not. Each case builds a throwaway Pilot plist whose mtime is
    # set relative to NOW (its real mtime is wall-clock, this suite's NOW is fixed in the past:
    # every log line would predate the "edit" and DIVERGED could never fire), and feeds the
    # Pilot log through the seam _is_pilot_alive() uses. The two log shapes are the Pilot's
    # REAL emissions (pilot-dispatcher.sh ~10776 pick preflight, ~10164 dispatch_one).
    print("\nScenario (ga-zowwdz-c): _pool_cap() keeps read / not-read / diverged apart")
    _NO_PLIST_FILE = "/nonexistent/approved-state-reconciler-selftest/com.gascity.pilot.plist"
    _tmp_plists = []

    def _cap_line(template, cap, age_sec, shape):
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(NOW - age_sec))
        if shape == "pick":
            return ("%s [pilot-dispatcher] ga-in9ebr: wa-c0001 QUEUED — routed to %s, pool at "
                    "session cap (%d active/creating >= %d max); not claimed, no writes this "
                    "sweep (the ga-93yxc pool top-up opens a session once a slot frees)."
                    % (ts, template, cap, cap))
        return ("%s [pilot-dispatcher]   ga-in9ebr: %s pool at session cap (%d active/creating "
                ">= %d max) — QUEUED wa-c0002: claim released, story:approved + gc.routed_to=%s "
                "kept, NOT marked in-flight/dispatched (ga-93yxc pool top-up opens a session "
                "once a slot frees)." % (ts, template, cap, cap, template))

    def _pilot_plist(env=None, edited_ago=3600, raw=None):
        """A throwaway stand-in for the installed Pilot plist, last written `edited_ago`
        seconds before NOW. Returns its path; the scenario unlinks every one it made."""
        fd, path = tempfile.mkstemp(prefix="arc-selftest-pilot-", suffix=".plist")
        with os.fdopen(fd, "wb") as f:
            f.write(raw if raw is not None
                    else plistlib.dumps({"EnvironmentVariables": env or {}}))
        os.utime(path, (NOW - edited_ago, NOW - edited_ago))
        _tmp_plists.append(path)
        return path

    def _cap_case(label, want_cap, want_origin, note_has=(), env=None, edited_ago=3600,
                  raw=None, missing=False, log=(), tpl="wa-worker",
                  cap_env="PILOT_WA_WORKER_MAX"):
        global _read_pilot_log_lines
        globals()["PILOT_PLIST"] = (_NO_PLIST_FILE if missing
                                    else _pilot_plist(env, edited_ago, raw))
        _read_pilot_log_lines = lambda: list(log)
        try:
            got = _pool_cap(tpl, cap_env, NOW)
        except Exception as e:   # noqa: BLE001 — pre-fix code has no _pool_cap at all
            got = e
        finally:
            globals()["PILOT_PLIST"] = _NO_PILOT_PLIST
            _read_pilot_log_lines = lambda: _pilot_recent()
        if isinstance(got, Exception):
            _bad("(ga-zowwdz-c) %s" % label, "raised %s: %s" % (type(got).__name__, got))
            return
        cap, origin, note = got
        missing_words = [w for w in note_has if w not in note]
        good = (cap == want_cap and origin == want_origin and not missing_words
                and (note == "" if want_origin == "plist" else True))
        if good:
            _ok("(ga-zowwdz-c) %s → cap=%r origin=%s" % (label, cap, origin))
        else:
            _bad("(ga-zowwdz-c) %s" % label, "got (%r, %r, %r); want cap=%r origin=%s, note "
                 "containing %r" % (cap, origin, note, want_cap, want_origin, list(note_has)))

    _cap_case("plist read, no Pilot log line to cross-check", 3, "plist",
              env={"PILOT_WA_WORKER_MAX": "3"})
    _cap_case("plist and the Pilot's own log agree (pick shape) — not a divergence", 2, "plist",
              env={"PILOT_WA_WORKER_MAX": "2"}, log=[_cap_line("wa-worker", 2, 60, "pick")])
    _cap_case("DIVERGED (pick shape): plist edited 1h ago says 4, Pilot logged 2 a minute ago",
              2, "pilot-log", note_has=("DIVERGED", "PILOT_WA_WORKER_MAX=4", "max=2"),
              env={"PILOT_WA_WORKER_MAX": "4"}, log=[_cap_line("wa-worker", 2, 60, "pick")])
    _cap_case("DIVERGED (dispatch shape): same, other emission", 2, "pilot-log",
              note_has=("DIVERGED",), env={"PILOT_WA_WORKER_MAX": "4"},
              log=[_cap_line("wa-worker", 2, 60, "dispatch")])
    # ga-zowwdz scope item 3 asked for divergence in BOTH directions; every case above only
    # exercises the plist reading HIGHER than the Pilot enforced. This is the other one, and
    # it is the dangerous side per _pool_cap's own docstring: if the plist under-reports the
    # live cap, a pool that still has room reads as saturated, so a real dispatch failure is
    # skipped in silence instead of alarmed. Same shape as the case above, inverted.
    _cap_case("DIVERGED upward: plist says 2, Pilot logged max=4 — a pool WITH room would "
              "otherwise read saturated and hide a real dispatch failure",
              4, "pilot-log", note_has=("DIVERGED", "PILOT_WA_WORKER_MAX=2", "max=4"),
              env={"PILOT_WA_WORKER_MAX": "2"}, log=[_cap_line("wa-worker", 4, 60, "pick")])
    _cap_case("a cap line written BEFORE the plist edit describes the old setting, not "
              "evidence against the plist", 4, "plist", env={"PILOT_WA_WORKER_MAX": "4"},
              edited_ago=60, log=[_cap_line("wa-worker", 2, 600, "pick")])
    _cap_case("plist missing + fresh Pilot log line → visible fallback to what the Pilot "
              "enforced", 2, "pilot-log",
              note_has=("not found", "the max the Pilot itself logged"), missing=True,
              log=[_cap_line("wa-worker", 2, 60, "dispatch")])
    _cap_case("plist missing + no log line → UNREAD, never a number", None, "unread",
              note_has=("not found", "no fresh cap line"), missing=True)
    _cap_case("variable absent from the plist's EnvironmentVariables → UNREAD", None, "unread",
              note_has=("PILOT_WA_WORKER_MAX is not set",), env={"SOMETHING_ELSE": "1"})
    _cap_case("non-integer value → UNREAD", None, "unread",
              note_has=("not a non-negative integer",), env={"PILOT_WA_WORKER_MAX": "two"})
    _cap_case("negative value → UNREAD", None, "unread",
              note_has=("not a non-negative integer",), env={"PILOT_WA_WORKER_MAX": "-1"})
    _cap_case("unparseable plist → UNREAD", None, "unread", note_has=("unreadable",),
              raw=b"this is not a plist")
    _cap_case("cap 0 is a real setting (pool deliberately closed), not an error", 0, "plist",
              env={"PILOT_WA_WORKER_MAX": "0"})
    _cap_case("a cap line older than POOL_CAP_LOG_TTL_SEC is no evidence", None, "unread",
              missing=True, log=[_cap_line("wa-worker", 2, POOL_CAP_LOG_TTL_SEC + 200, "pick")])
    _cap_case("a cap line dated beyond the clock-skew allowance ahead of now is no evidence",
              None, "unread", missing=True, log=[_cap_line("wa-worker", 2, -600, "pick")])
    _cap_case("another pool's cap line is not this pool's evidence", None, "unread",
              missing=True, log=[_cap_line("ps-worker", 5, 60, "pick")])
    _cap_case("two pools share one plist without cross-talk (ps-worker ignores wa-worker's "
              "log line)", 1, "plist", tpl="ps-worker", cap_env="PILOT_PS_WORKER_MAX",
              env={"PILOT_WA_WORKER_MAX": "2", "PILOT_PS_WORKER_MAX": "1"},
              log=[_cap_line("wa-worker", 2, 60, "pick")])

    # The two ends of the decision that reads it: an UNREAD cap must keep the alarm alive and
    # say why, and cap 0 must read as saturated (0 >= 0, exactly the Pilot's own `[ live -ge 0 ]`).
    globals()["PILOT_PLIST"] = _NO_PLIST_FILE
    _read_pilot_log_lines = lambda: []
    try:
        has_cap_u, note_u = _pool_has_capacity("/x/whatsapp_automation", NOW)
    except Exception as e:   # noqa: BLE001
        has_cap_u, note_u = None, "raised %s: %s" % (type(e).__name__, e)
    if has_cap_u is True and "unknown" in note_u and "not found" in note_u:
        _ok("(ga-zowwdz-c) unreadable cap → conservative alarm, and the note says why")
    else:
        _bad("(ga-zowwdz-c) unreadable cap", "has_cap=%r note=%r" % (has_cap_u, note_u))
    globals()["PILOT_PLIST"] = _pilot_plist({"PILOT_WA_WORKER_MAX": "0"})
    _sh = _fake_session_list("wa-worker", 0)
    try:
        has_cap_z, note_z = _pool_has_capacity("/x/whatsapp_automation", NOW)
    except Exception as e:   # noqa: BLE001
        has_cap_z, note_z = None, "raised %s: %s" % (type(e).__name__, e)
    if has_cap_z is False and "0/0" in note_z and "cap 0 from plist" in note_z:
        _ok("(ga-zowwdz-c) cap 0 → pool reads saturated, and the note names cap + origin")
    else:
        _bad("(ga-zowwdz-c) cap 0", "has_cap=%r note=%r" % (has_cap_z, note_z))
    _sh = _stub_sh_fast
    globals()["PILOT_PLIST"] = _NO_PILOT_PLIST
    _read_pilot_log_lines = lambda: _pilot_recent()
    for _p in _tmp_plists:
        os.unlink(_p)

    # ── (ga-m9x0lb.6) the pool cap FOLLOWS the engine's effective cap, as the Pilot does ──
    # Since ga-m9x0lb.5 the Pilot admits wa-worker up to the engine's EFFECTIVE cap (the fragment's entry
    # over agents/wa-worker/agent.toml, resolved by pool-ceiling.sh) while the plist keeps saying 2.
    # _pool_cap() went on reading the plist: with the engine at 3 and 2 sessions up the pool read as
    # saturated and a starvation alarm the Pilot would answer by opening a third session was skipped —
    # the number too LOW, the side that hides a failure. These scenarios run the REAL pool-ceiling.sh
    # against a throwaway city (agent.toml + fragment) and the Pilot's REAL clamp block, so the Python
    # side cannot drift from either of them without this suite saying so.
    print("\nScenario (ga-m9x0lb.6): the pool cap follows the engine's effective cap")
    _EC_ASSETS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs",
                              "town-deltas", "assets")
    _EC_LIB = os.path.join(_EC_ASSETS, "pool-ceiling.sh")
    _EC_PILOT = os.path.join(_EC_ASSETS, "pilot-dispatcher.sh")
    _EC_SEAMS = ("POOL_CEILING_AGENTS_DIR", "POOL_CEILING_ENGINE_FRAGMENT", "POOL_CEILING_ENGINE_SH")
    _EC_FRAG_HEAD = "# GENERATED by pool-ceiling-engine.sh\n# Empty or comment-only = no override.\n"

    def _ec_true_sh(args, timeout=20):
        try:
            return subprocess.run(args, capture_output=True, text=True, timeout=timeout)   # third-state-waiver: test-only copy of _sh; the reader's handling of its None answer is injected in scenario (c) (_sh -> None)
        except Exception:
            return None

    def _ec_city(root, wa=2, ps=1, frag=None, frag_text=None, frag_age=3600, drop=()):
        """(Re)build the throwaway city under `root`: agents/<pool>/agent.toml (max_active_sessions =
        wa / ps; a pool in `drop` gets none, i.e. an agent.toml the lib cannot read) and the engine's
        fragment — `frag` {pool: level} in the shape the engine writes, or `frag_text` verbatim, or none
        at all — last written `frag_age` seconds before NOW (its real mtime is wall-clock, this suite's
        NOW is fixed in the past). Returns the fragment's path."""
        frag_path = os.path.join(root, ".gc", "pool-ceiling-engine.toml")
        os.makedirs(os.path.dirname(frag_path), exist_ok=True)
        for pool, level in (("wa-worker", wa), ("ps-worker", ps)):
            adir = os.path.join(root, "agents", pool)
            os.makedirs(adir, exist_ok=True)
            toml = os.path.join(adir, "agent.toml")
            if pool in drop:
                if os.path.exists(toml):
                    os.unlink(toml)
            else:
                with open(toml, "w") as f:
                    f.write("min_active_sessions = 0\nmax_active_sessions = %d\n" % level)
        if os.path.exists(frag_path):
            os.unlink(frag_path)
        text = frag_text
        if text is None and frag is not None:
            text = _EC_FRAG_HEAD + "".join(
                '\n[[patches.agent]]\ndir = ""\nname = "%s"\nmax_active_sessions = %d\n' % (p, n)
                for p, n in frag.items())
        if text is not None:
            with open(frag_path, "w") as f:
                f.write(text)
            os.utime(frag_path, (NOW - frag_age, NOW - frag_age))
        return frag_path

    @contextlib.contextmanager
    def _ec_on(root, lib=None, via_city=False):
        """Point the engine reader at the REAL pool-ceiling.sh (or `lib`) and at the throwaway city
        `root`, with the real _sh. Default: through the lib's own hermetic seam (POOL_CEILING_AGENTS_DIR;
        the fragment is the `.gc` next to it). via_city=True: through CITY alone, i.e. the production
        wiring (the reader exports GC_CITY and the lib derives agents/ and .gc/ from it). Every seam of
        the lib is cleared first, so nothing of the machine running the suite leaks in."""
        global _sh
        saved = {k: os.environ.get(k) for k in _EC_SEAMS}
        saved_lib, saved_city, saved_sh = globals()["POOL_CEILING_LIB"], globals()["CITY"], _sh
        for k in _EC_SEAMS:
            os.environ.pop(k, None)
        if via_city:
            globals()["CITY"] = root
        else:
            os.environ["POOL_CEILING_AGENTS_DIR"] = os.path.join(root, "agents")
        globals()["POOL_CEILING_LIB"] = _EC_LIB if lib is None else lib
        _sh = _ec_true_sh
        try:
            yield
        finally:
            _sh = saved_sh
            globals()["POOL_CEILING_LIB"], globals()["CITY"] = saved_lib, saved_city
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v

    def _ec_try(fn, *a):
        """fn(*a), or the exception it raised. `fn` may be the NAME of a module-level function, looked
        up inside the try: on the pre-fix code the new functions do not exist, and a NameError raised
        while the call is being written must come out as a FAIL line of its own scenario, not abort
        the whole suite."""
        try:
            if isinstance(fn, str):
                fn = globals()[fn]
            return fn(*a)
        except Exception as e:   # noqa: BLE001
            return e

    # (a) the bead's own acceptance, through the real run_cycle → _process_store → _pool_has_capacity
    print("\nScenario (ga-m9x0lb.6-a): plist 2, agent.toml 2, fragment wa-worker=3, 2 sessions up, an "
          "approved bead without an owner → the starvation path OPENS; fragment at 2 → saturated, as today")
    _ec_acc = {}
    with tempfile.TemporaryDirectory(prefix="arc-selftest-engine-") as _ec_root:
        for _lvl in (3, 2):
            _ec_city(_ec_root, wa=2, frag={"wa-worker": _lvl})
            with _ec_on(_ec_root):
                _ec_acc[_lvl] = _ec_try(_run_wa_cap_cycle, "wa-ec%d" % _lvl, 2, 2, True)
    _reset()
    _a3, _a2 = _ec_acc.get(3), _ec_acc.get(2)
    if isinstance(_a3, tuple) and _a3[0] and "SATURATED" not in _a3[1]:
        _ok("(ga-m9x0lb.6-a) engine at 3 over plist 2 / agent.toml 2, 2 sessions up → the pool has room "
            "and the starving bead ALARMS (the plist-only cap skipped it as 'saturated 2/2')")
    else:
        _bad("(ga-m9x0lb.6-a) engine at 3", "got %r" % (
             ((_a3[0], "SATURATED" in _a3[1]) if isinstance(_a3, tuple) else _a3),))
    if isinstance(_a2, tuple) and not _a2[0] and "SATURATED" in _a2[1] and "cap 2 from plist" in _a2[1]:
        _ok("(ga-m9x0lb.6-a) engine at 2 (= plist = agent.toml), 2 sessions up → saturated and no alarm, "
            "'cap 2 from plist' in the skip line, exactly as before the change")
    else:
        _bad("(ga-m9x0lb.6-a) engine at 2", "got %r" % (
             ((_a2[0], "SATURATED" in _a2[1], "cap 2 from plist" in _a2[1]) if isinstance(_a2, tuple) else _a2),))

    # (b) the Python mirror of the Pilot's clamp against the Pilot's REAL block, over a matrix
    print("\nScenario (ga-m9x0lb.6-b): the cap the reconciler derives == the number the Pilot's REAL "
          "_pilot_clamp_to_engine_cap leaves in PILOT_WA/PS_WORKER_MAX, for every plist number and "
          "every fragment/agent.toml shape (raise, squeeze, none, empty, foreign, unreadable)")
    _ec_block = None
    try:
        with open(_EC_PILOT, encoding="utf-8") as _f:   # third-state-waiver: test-only read; an unreadable or marker-less Pilot source leaves _ec_block None and scenario (b) FAILS via _bad
            _ec_src = _f.read().splitlines()
        _ec_bi = [i for i, l in enumerate(_ec_src) if "SELFTEST-EXTRACT pilot-clamp-engine-cap: BEGIN" in l]
        _ec_ei = [i for i, l in enumerate(_ec_src) if "SELFTEST-EXTRACT pilot-clamp-engine-cap: END" in l]
        if len(_ec_bi) == 1 and len(_ec_ei) == 1 and _ec_bi[0] < _ec_ei[0]:
            _ec_block = "\n".join(_ec_src[_ec_bi[0]:_ec_ei[0] + 1])
    except OSError:
        _ec_block = None

    def _ec_pilot_clamp(root, curs):
        """{cur: (wa, ps)} as the Pilot's real block leaves PILOT_WA_WORKER_MAX / PILOT_PS_WORKER_MAX
        when both start at `cur`, run in bash against the city `root`; None if it could not run."""
        env = {k: v for k, v in os.environ.items() if k not in _EC_SEAMS}
        env["POOL_CEILING_AGENTS_DIR"] = os.path.join(root, "agents")
        script = ('. "$1" || exit 97; _POOL_CEILING_OK=1; log() { :; }; warn() { :; }; eval "$2"; '
                  'for c in $3; do PILOT_WA_WORKER_MAX=$c; PILOT_PS_WORKER_MAX=$c; '
                  '_pilot_clamp_to_engine_cap; echo "$c $PILOT_WA_WORKER_MAX $PILOT_PS_WORKER_MAX"; done')
        try:
            # third-state-waiver: test-only; a bash that cannot run returns None and scenario (b) FAILS via _bad
            r = subprocess.run(["bash", "-c", script, "pilot-clamp", _EC_LIB, _ec_block,
                                " ".join(str(c) for c in curs)],
                               capture_output=True, text=True, timeout=30, env=env)
        except Exception:
            return None
        if r.returncode != 0:
            return None
        out = {}
        for line in r.stdout.splitlines():
            p = line.split()
            if len(p) == 3:
                out[p[0]] = (p[1], p[2])
        return out

    _EC_MATRIX = [
        ("no fragment", {}),
        ("engine raised wa-worker to 3", dict(frag={"wa-worker": 3, "ps-worker": 1})),
        ("engine at the committed levels", dict(frag={"wa-worker": 2, "ps-worker": 1})),
        ("engine squeezed wa-worker to 1", dict(frag={"wa-worker": 1, "ps-worker": 1})),
        ("fragment for another pool only", dict(frag={"gate-reviewer": 2})),
        ("fragment empty", dict(frag_text="")),
        ("fragment foreign", dict(frag_text="garbage\n")),
        ("agent.toml 4/2, engine 2/1", dict(wa=4, ps=2, frag={"wa-worker": 2, "ps-worker": 1})),
        ("agent.toml unreadable, engine raised", dict(drop=("wa-worker", "ps-worker"),
                                                      frag={"wa-worker": 3, "ps-worker": 1})),
        ("agent.toml unreadable, no fragment", dict(drop=("wa-worker", "ps-worker"))),
        # a pool committed at 0 with the engine at 3: only the pause guard keeps plist 0 at 0 (0 >= base 0 would read as a RAISE)
        ("agent.toml 0 (a closed pool), engine at 3", dict(wa=0, ps=0, frag={"wa-worker": 3, "ps-worker": 1})),
    ]
    _EC_CURS = (0, 1, 2, 3, 4)
    _ec_diffs, _ec_cells = [], 0
    if _ec_block is None:
        _ec_diffs.append("the Pilot's clamp block (SELFTEST-EXTRACT pilot-clamp-engine-cap) was not found")
    else:
        with tempfile.TemporaryDirectory(prefix="arc-selftest-engine-") as _ec_root:
            for _lab, _kw in _EC_MATRIX:
                _ec_city(_ec_root, **_kw)
                _pil = _ec_pilot_clamp(_ec_root, _EC_CURS)
                if _pil is None:
                    _ec_diffs.append("%s: the Pilot's real block did not run" % _lab)
                    continue
                with _ec_on(_ec_root):
                    for _cur in _EC_CURS:
                        for _ix, _pool in enumerate(("wa-worker", "ps-worker")):
                            _got = _ec_try("_follow_engine_cap", _pool, _cur)
                            _got = _got[0] if isinstance(_got, tuple) else "raised %s" % type(_got).__name__
                            _want = _pil.get(str(_cur), ("?", "?"))[_ix]
                            _ec_cells += 1
                            if str(_got) != _want:
                                _ec_diffs.append("%s / %s / plist %d: reconciler %s, Pilot %s" % (
                                    _lab, _pool, _cur, _got, _want))
    if not _ec_diffs and _ec_cells == len(_EC_MATRIX) * len(_EC_CURS) * 2:
        _ok("(ga-m9x0lb.6-b) %d cells (%d fixtures x %d plist numbers x 2 pools): the reconciler's cap "
            "equals what the Pilot's real clamp leaves" % (_ec_cells, len(_EC_MATRIX), len(_EC_CURS)))
    else:
        _bad("(ga-m9x0lb.6-b)", "%d cell(s) differ or did not run (%d compared): %s" % (
             len(_ec_diffs), _ec_cells, "; ".join(_ec_diffs[:6])))

    # (c) the read itself: found / not-found / could-not-find-out stay three different answers
    print("\nScenario (ga-m9x0lb.6-c): _read_engine_cap() — found, found-nothing, and could-not-find-out "
          "(lib missing, not loading, answering garbage, bash that cannot run) never read as each other")

    def _ec_fake_lib(root, name, body):
        path = os.path.join(root, name)
        with open(path, "w") as f:
            f.write(body)
        return path

    def _ec_resolver(cap, base, doubt, src, frag=""):
        return ('pool_ceiling_engine_cap_resolve() { POOL_CEILING_ENGINE_CAP="%s"; '
                'POOL_CEILING_ENGINE_CAP_BASE="%s"; POOL_CEILING_ENGINE_CAP_DOUBT="%s"; '
                'POOL_CEILING_ENGINE_CAP_SRC="%s"; }\n'
                'pool_ceiling_engine_fragment() { printf "%%s" "%s"; }\n' % (cap, base, doubt, src, frag))

    _ec_c = []   # (label, ok, detail)
    with tempfile.TemporaryDirectory(prefix="arc-selftest-engine-") as _ec_root:
        _ec_city(_ec_root, wa=2, frag={"wa-worker": 3})
        with _ec_on(_ec_root):
            _r = _ec_try("_read_engine_cap", "wa-worker")
        _ec_c.append(("real lib, fragment 3 over agent.toml 2 → cap 3, base 2, no doubt, the fragment's mtime",
                      isinstance(_r, dict) and _r.get("cap") == 3 and _r.get("base") == 2
                      and _r.get("doubt") is False and _r.get("frag_mtime") == NOW - 3600
                      and "fragmento" in _r.get("src", ""), _r))
        _ec_city(_ec_root, wa=2)
        with _ec_on(_ec_root):
            _r = _ec_try("_read_engine_cap", "wa-worker")
        _ec_c.append(("real lib, no fragment → cap 2 = agent.toml, no doubt, no mtime (found nothing, not 'unreadable')",
                      isinstance(_r, dict) and _r.get("cap") == 2 and _r.get("base") == 2
                      and _r.get("doubt") is False and _r.get("frag_mtime") is None, _r))
        _ec_city(_ec_root, wa=2, frag_text="garbage\n")
        with _ec_on(_ec_root):
            _r = _ec_try("_read_engine_cap", "wa-worker")
        _ec_c.append(("real lib, foreign fragment → the engine floor 2 AND doubt=True (not agent.toml's number, not 'no override')",
                      isinstance(_r, dict) and _r.get("cap") == 2 and _r.get("doubt") is True, _r))
        _ec_city(_ec_root, wa=2, drop=("wa-worker",))
        with _ec_on(_ec_root):
            _r = _ec_try("_read_engine_cap", "wa-worker")
        _ec_c.append(("real lib, agent.toml unreadable and no fragment → cap None (the lib says it cannot tell), never a number",
                      isinstance(_r, dict) and _r.get("cap") is None and _r.get("base") is None
                      and "ILEGIVEL" in _r.get("src", ""), _r))
        _fz = os.path.join(_ec_root, "frag.toml")
        with open(_fz, "w") as f:
            f.write("x\n")
        os.utime(_fz, (NOW - 100, NOW - 100))
        _ok_lib = _ec_fake_lib(_ec_root, "ok-lib.sh", _ec_resolver("3", "2", "", "fake src", _fz))
        _gone_lib = _ec_fake_lib(_ec_root, "gone-frag-lib.sh", _ec_resolver("3", "2", "", "fake", "/nonexistent/f.toml"))
        with _ec_on(_ec_root, lib=_ok_lib):
            _r = _ec_try("_read_engine_cap", "wa-worker")
        _ec_c.append(("a lib that answers with a fragment path → its mtime is read from that path",
                      isinstance(_r, dict) and _r.get("frag_mtime") == NOW - 100 and _r.get("cap") == 3, _r))
        with _ec_on(_ec_root, lib=_gone_lib):
            _r = _ec_try("_read_engine_cap", "wa-worker")
        _ec_c.append(("a fragment path that cannot be stat'ed → the number stays, only the DATE is dropped (None)",
                      isinstance(_r, dict) and _r.get("cap") == 3 and _r.get("frag_mtime") is None, _r))
        _bad_libs = [
            ("lib file missing", os.path.join(_ec_root, "no-such-lib.sh")),
            ("lib that does not load (return 1)", _ec_fake_lib(_ec_root, "noload.sh", "return 1\n")),
            ("lib without the resolver", _ec_fake_lib(_ec_root, "nofn.sh", ":\n")),
            ("lib that prints noise while loading", _ec_fake_lib(_ec_root, "noisy.sh", "echo noise\n" + _ec_resolver("3", "2", "", "x"))),
            # four blank lines shift every field by four: cap/base/doubt all read EMPTY and the sentinel lands in the
            # fragment slot — without the sentinel check that would pass as "the lib looked and could not tell"
            ("lib that prints four blank lines while loading", _ec_fake_lib(_ec_root, "blank4.sh", "echo;echo;echo;echo\n" + _ec_resolver("3", "2", "", "x"))),
            # a COMPLETE answer on stdout from a bash that then failed is the output of a process that failed
            ("lib that prints a complete answer and then exits 7", _ec_fake_lib(_ec_root, "exit7.sh", "printf 'ec1\\n3\\n2\\n\\n\\nx'\nexit 7\n")),
            ("resolver answering a non-number cap", _ec_fake_lib(_ec_root, "banana.sh", _ec_resolver("banana", "2", "", "x"))),
            ("resolver answering a non-number base", _ec_fake_lib(_ec_root, "banana2.sh", _ec_resolver("3", "two", "", "x"))),
            ("resolver answering a doubt flag that is neither empty nor 1", _ec_fake_lib(_ec_root, "maybe.sh", _ec_resolver("3", "2", "maybe", "x"))),
            ("resolver that itself fails", _ec_fake_lib(_ec_root, "rc3.sh", "pool_ceiling_engine_cap_resolve() { return 3; }\n")),
        ]
        for _lab, _lib in _bad_libs:
            with _ec_on(_ec_root, lib=_lib):
                _r = _ec_try("_read_engine_cap", "wa-worker")
            _ec_c.append(("%s → None (NOT MEASURED), neither a number nor 'no override'" % _lab, _r is None, _r))
        with _ec_on(_ec_root):
            _sh = lambda *a, **kw: None     # what _sh answers when bash cannot run or times out
            _r = _ec_try("_read_engine_cap", "wa-worker")
        _ec_c.append(("bash that cannot run (_sh → None) → None", _r is None, _r))
        with _ec_on(_ec_root, lib=""):
            _r = _ec_try("_follow_engine_cap", "wa-worker", 2)
        _ec_c.append(("empty lib path (the selftest's hermetic seam) → the plist number, no note, no date",
                      _r == (2, "", None), _r))
        # The ENVIRONMENT cannot reach that seam: the Pilot and the gate read ${POOL_CEILING_LIB:-default}, so an
        # empty value there means the default path — one stray empty variable must not switch the follow off in silence.
        _ec_envs = {}
        for _env_val in ("", "/x/own-lib.sh"):
            _env = dict(os.environ, POOL_CEILING_LIB=_env_val, GC_CITY_PATH="/x/city")
            try:
                # third-state-waiver: test-only; a python that cannot run leaves the answer None and the check below FAILS via _bad
                _p = subprocess.run(
                    [sys.executable, "-I", "-c",
                     "import importlib.util as u,sys; s=u.spec_from_file_location('arc',sys.argv[1]); "
                     "m=u.module_from_spec(s); s.loader.exec_module(m); print(m.POOL_CEILING_LIB)",
                     os.path.abspath(__file__)],
                    capture_output=True, text=True, timeout=60, env=_env)
                _ec_envs[_env_val] = _p.stdout.strip() if _p.returncode == 0 else None
            except Exception:   # noqa: BLE001
                _ec_envs[_env_val] = None
        _ec_c.append(("POOL_CEILING_LIB empty in the environment → the default path under CITY; set → that path",
                      _ec_envs.get("") == "/x/city/packs/town-deltas/assets/pool-ceiling.sh"
                      and _ec_envs.get("/x/own-lib.sh") == "/x/own-lib.sh", _ec_envs))
    for _lab, _good, _det in _ec_c:
        if _good:
            _ok("(ga-m9x0lb.6-c) %s" % _lab)
        else:
            _bad("(ga-m9x0lb.6-c) %s" % _lab, "got %r" % (_det,))

    # (d)+(e) _pool_cap() with the engine on: the rows of the decision, then the dating against the Pilot's log
    print("\nScenario (ga-m9x0lb.6-d): _pool_cap() with the engine on — followed UP, limited DOWN, an operator "
          "throttle and a pause left alone, doubt = the floor, unmeasured = the plist number said out loud")
    _ec_notes = []

    def _ec_row(label, city, want_cap, want_origin, note_has=(), note_empty=False, plist=2,
                edited_ago=3600, log=(), tpl="wa-worker", cap_env="PILOT_WA_WORKER_MAX", lib=None,
                via_city=False, path=None):
        global _read_pilot_log_lines
        with tempfile.TemporaryDirectory(prefix="arc-selftest-engine-") as root:
            _ec_city(root, **city)
            globals()["PILOT_PLIST"] = _pilot_plist({cap_env: str(plist)}, edited_ago)
            _read_pilot_log_lines = lambda: list(log)
            old_path = os.environ.get("PATH")
            if path is not None:
                os.environ["PATH"] = path
            try:
                with _ec_on(root, lib=lib, via_city=via_city):
                    got = _ec_try(_pool_cap, tpl, cap_env, NOW)
            finally:
                if path is not None:
                    os.environ["PATH"] = old_path
                globals()["PILOT_PLIST"] = _NO_PILOT_PLIST
                _read_pilot_log_lines = lambda: _pilot_recent()
        if not isinstance(got, tuple):
            _bad("(ga-m9x0lb.6-d) %s" % label, "raised %s: %s" % (type(got).__name__, got))
            return
        cap, origin, note = got
        _ec_notes.append(note)
        missing = [w for w in note_has if w not in note]
        if cap == want_cap and origin == want_origin and not missing and (note == "" or not note_empty):
            _ok("(ga-m9x0lb.6-d) %s → cap=%r origin=%s" % (label, cap, origin))
        else:
            _bad("(ga-m9x0lb.6-d) %s" % label, "got (%r, %r, %r); want cap=%r origin=%s note containing %r%s" % (
                 cap, origin, note, want_cap, want_origin, list(note_has), " and EMPTY" if note_empty else ""))

    _ec_row("engine raised wa-worker to 3, plist 2 (agent.toml 2): followed UP",
            dict(wa=2, frag={"wa-worker": 3}), 3, "plist+engine", ("followed UP",))
    _ec_row("engine squeezed wa-worker to 2, plist 3 (agent.toml 3): limited DOWN",
            dict(wa=3, frag={"wa-worker": 2}), 2, "plist+engine", ("limited DOWN",), plist=3)
    _ec_row("operator throttle: plist 1 under agent.toml 2 stays 1 even with the engine at 3",
            dict(wa=2, frag={"wa-worker": 3}), 1, "plist", note_empty=True, plist=1)
    _ec_row("the operator's pause (plist 0) is left alone, engine at 3 or not",
            dict(wa=2, frag={"wa-worker": 3}), 0, "plist", note_empty=True, plist=0)
    _ec_row("no fragment: agent.toml 2 = plist 2, nothing to follow",
            dict(wa=2), 2, "plist", note_empty=True)
    _ec_row("fragment FOREIGN, plist 2 = the floor: unchanged, but the doubt is said",
            dict(wa=2, frag_text="garbage\n"), 2, "plist", ("in doubt",))
    _ec_row("fragment FOREIGN, plist 3: comes down to the engine floor 2, not to agent.toml's 3",
            dict(wa=3, frag_text="garbage\n"), 2, "plist+engine", ("limited DOWN", "in doubt"), plist=3)
    _ec_row("ps-worker: plist 1, agent.toml 1, engine at 1 — untouched",
            dict(ps=1, frag={"ps-worker": 1}), 1, "plist", note_empty=True, plist=1, tpl="ps-worker",
            cap_env="PILOT_PS_WORKER_MAX")
    _ec_row("production wiring (CITY alone, no seam): engine raised → followed UP",
            dict(wa=2, frag={"wa-worker": 3}), 3, "plist+engine", ("followed UP",), via_city=True)
    _ec_row("production wiring (CITY alone), no fragment → plist stands",
            dict(wa=2), 2, "plist", note_empty=True, via_city=True)
    _ec_row("the launchd PATH of the reconciler's plist minus Homebrew (/usr/bin:/bin): the lib still answers",
            dict(wa=2, frag={"wa-worker": 3}), 3, "plist+engine", ("followed UP",), path="/usr/bin:/bin")
    with tempfile.TemporaryDirectory(prefix="arc-selftest-engine-") as _ec_root:
        _ec_gone = os.path.join(_ec_root, "no-such-lib.sh")
        _ec_nofn = _ec_fake_lib(_ec_root, "cannot-tell.sh", _ec_resolver("", "", "", "teto do motor ILEGIVEL (fake)"))
        _ec_row("lib missing: NOT MEASURED — the plist number stands and the note says so",
                dict(wa=2, frag={"wa-worker": 3}), 2, "plist", ("NOT MEASURED",), lib=_ec_gone)
        _ec_row("the lib itself cannot tell (agent.toml and fragment unreadable): the plist number stands, the note says so",
                dict(wa=2, frag={"wa-worker": 3}), 2, "plist", ("unreadable",), lib=_ec_nofn)
        # the Pilot's own fresh line carries the truth the lib could not give; the note must say BOTH, or the skip
        # line names a cap whose reliability the reader cannot see
        _ec_row("a DIVERGED line while the lib is missing: the Pilot's max=3 wins and the note carries both facts",
                dict(wa=2, frag={"wa-worker": 3}), 3, "pilot-log", ("DIVERGED", "NOT MEASURED"), lib=_ec_gone,
                log=[_cap_line("wa-worker", 3, 30, "pick")])
        _ec_row("a DIVERGED line while the fragment is foreign: the note carries the doubt too",
                dict(wa=2, frag_text="garbage\n"), 4, "pilot-log", ("DIVERGED", "in doubt"),
                log=[_cap_line("wa-worker", 4, 30, "pick")])

    print("\nScenario (ga-m9x0lb.6-e): a Pilot log line older than the last write of the plist OR of the "
          "fragment describes the previous setting; a newer one is what the Pilot enforced")
    _ec_row("log 'max=2' from BEFORE the engine raised wa-worker (fragment written 60 s ago): not evidence against it",
            dict(wa=2, frag={"wa-worker": 3}, frag_age=60), 3, "plist+engine", ("followed UP",),
            log=[_cap_line("wa-worker", 2, 600, "pick")])
    _ec_row("log 'max=2' from AFTER the raise (the Pilot did not follow, e.g. an older Pilot build): DIVERGED, what the Pilot enforced wins",
            dict(wa=2, frag={"wa-worker": 3}, frag_age=60), 2, "pilot-log", ("DIVERGED", "max=2"),
            log=[_cap_line("wa-worker", 2, 30, "pick")])
    _ec_row("log 'max=3' after the raise: the Pilot followed it, no divergence",
            dict(wa=2, frag={"wa-worker": 3}, frag_age=60), 3, "plist+engine", ("followed UP",),
            log=[_cap_line("wa-worker", 3, 30, "dispatch")])
    _ec_row("the plist edited AFTER the fragment: the LATER of the two dates counts (log from between them is old)",
            dict(wa=2, frag={"wa-worker": 3}, frag_age=3600), 3, "plist+engine", ("followed UP",),
            edited_ago=60, log=[_cap_line("wa-worker", 2, 600, "pick")])
    _ec_row("a log line newer than both and ABOVE the computed cap: what the Pilot enforced wins (the hiding side stays closed)",
            dict(wa=2, frag={"wa-worker": 3}, frag_age=3600), 4, "pilot-log", ("DIVERGED", "max=4"),
            log=[_cap_line("wa-worker", 4, 30, "pick")])

    # (f) the end of the chain, and the guards against drift
    print("\nScenario (ga-m9x0lb.6-f): _pool_has_capacity() names cap + origin; no note of the engine path "
          "contains the word the caller keys 'capacity unknown' off; the Pilot's pools/variables are the reconciler's")
    _ec_f = {}
    with tempfile.TemporaryDirectory(prefix="arc-selftest-engine-") as _ec_root:
        for _lvl in (3, 2):
            _ec_city(_ec_root, wa=2, frag={"wa-worker": _lvl})
            globals()["PILOT_PLIST"] = _pilot_plist({"PILOT_WA_WORKER_MAX": "2"})
            with _ec_on(_ec_root):
                _sh = _fake_session_list("wa-worker", 2, True)
                try:
                    _ec_f[_lvl] = _ec_try(_pool_has_capacity, "/x/whatsapp_automation", NOW)
                finally:
                    _sh = _stub_sh_fast
            globals()["PILOT_PLIST"] = _NO_PILOT_PLIST
    _f3, _f2 = _ec_f.get(3), _ec_f.get(2)
    if (isinstance(_f3, tuple) and _f3[0] is True and "2/3" in _f3[1] and "cap 3 from plist+engine" in _f3[1]
            and "followed UP" in _f3[1]):
        _ok("(ga-m9x0lb.6-f) engine at 3, 2 up → has capacity (2/3), the note names 'cap 3 from plist+engine' and why")
    else:
        _bad("(ga-m9x0lb.6-f) engine at 3", "got %r" % (_f3,))
    if isinstance(_f2, tuple) and _f2[0] is False and "2/2" in _f2[1] and "cap 2 from plist" in _f2[1]:
        _ok("(ga-m9x0lb.6-f) engine at 2, 2 up → saturated (2/2), 'cap 2 from plist', as before")
    else:
        _bad("(ga-m9x0lb.6-f) engine at 2", "got %r" % (_f2,))
    _ec_unk = [n for n in _ec_notes + [_f3[1] if isinstance(_f3, tuple) else ""] if "unknown" in n]
    if _ec_notes and not _ec_unk:
        _ok("(ga-m9x0lb.6-f) none of the %d engine-path notes contains 'unknown' (the word _process_store keys "
            "'capacity unknown — alarming conservatively' off)" % len(_ec_notes))
    else:
        _bad("(ga-m9x0lb.6-f) 'unknown' in a note", "notes=%d offenders=%r" % (len(_ec_notes), _ec_unk[:3]))
    _ec_pools = dict(POOL_BY_RIG_BASENAME.values())
    _ec_loop = re.search(r"for _ec_pool in ([a-z -]+); do", _ec_block or "")
    if (_ec_pools == {"wa-worker": "PILOT_WA_WORKER_MAX", "ps-worker": "PILOT_PS_WORKER_MAX"} and _ec_loop
            and set(_ec_loop.group(1).split()) == set(_ec_pools)
            and all(v in (_ec_block or "") for v in _ec_pools.values())):
        _ok("(ga-m9x0lb.6-f) POOL_BY_RIG_BASENAME's pools/variables %s are exactly the ones the Pilot's clamp loops over"
            % list(_ec_pools))
    else:
        _bad("(ga-m9x0lb.6-f) pool table drift", "table=%r loop=%r" % (_ec_pools, _ec_loop.group(1) if _ec_loop else None))
    for _p in _tmp_plists:   # the zowwdz-c loop above already removed its own; this block made more
        if os.path.exists(_p):
            os.unlink(_p)
    _reset()

    # ── (ga-zowwdz-d) one malformed state record must not take the whole cycle down ──
    # _prune_state() runs FIRST in every run_cycle(), and main() only saves state AFTER
    # run_cycle() returns — so a record it chokes on stays on disk and the job fails the same
    # way on every launchd tick, forever. Malformed records are dropped WITH a warning.
    print("\nScenario (ga-zowwdz-d): malformed state records are dropped WITH a warning, "
          "not fatal to run_cycle()")
    st = {"routed": {"fresh": NOW - 60, "stale": NOW - 8 * 24 * 3600, "junk-str": "yesterday",
                     "junk-none": None, "junk-dict": {"last": "x", "count": 1}},
          "alarmed": {"a-fresh": {"last": NOW - 5, "count": 1}},
          "flagged": ["not", "a", "mapping"],
          "first_seen_approved": None}
    buf = io.StringIO()
    err_d = None
    try:
        with contextlib.redirect_stdout(buf):
            _prune_state(st, NOW)
    except Exception as e:   # noqa: BLE001 — on the pre-fix code: TypeError / AttributeError
        err_d = e
    out_d = buf.getvalue()
    sys.stdout.write(out_d)   # keep the suite's own output complete
    if (err_d is None and st["routed"] == {"fresh": NOW - 60}
            and list(st["alarmed"]) == ["a-fresh"] and st["flagged"] == {}
            and st["first_seen_approved"] == {}
            and all(w in out_d for w in ("junk-str", "junk-none", "junk-dict", "non-numeric",
                                         "not a mapping"))):
        _ok("(ga-zowwdz-d): junk records dropped and named in the log; fresh ones kept; "
            "a stale one still expires; non-mapping buckets reset")
    else:
        _bad("(ga-zowwdz-d)", "raised=%r routed=%r alarmed=%r flagged=%r first_seen=%r "
             "warned=%s" % (err_d, st.get("routed"), st.get("alarmed"), st.get("flagged"),
                            st.get("first_seen_approved"), "non-numeric" in out_d))
    st = _reset()
    st["alarmed"]["wa-junk"] = {"last": "not-a-number", "count": 1}
    _bd_approved = lambda root: []
    _read_pilot_log_lines = lambda: _pilot_recent()
    buf = io.StringIO()
    err_d = None
    try:
        with contextlib.redirect_stdout(buf):
            run_cycle(NOW, st)
    except Exception as e:   # noqa: BLE001
        err_d = e
    sys.stdout.write(buf.getvalue())
    if err_d is None and "wa-junk" not in st["alarmed"]:
        _ok("(ga-zowwdz-d): run_cycle() survives a state record with a non-numeric timestamp")
    else:
        _bad("(ga-zowwdz-d) run_cycle", "raised=%r record-still-in-state=%s" % (
             err_d, "wa-junk" in st["alarmed"]))
    _reset()

    # ── (i) mayor-assigned + starving → ledger note only, no alarm ───────────
    print("\nScenario (i): mayor-assigned approved + starving → ledger note, NO alarm")
    _bd_approved = lambda root: [
        _make_bead("hq-009", assignee="mayor", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    run_cycle(NOW, st)
    if not mail_calls and not label_removes and not label_adds:
        _ok("(i): mayor-assigned → no alarm, no routing (reserved category)")
    else:
        _bad("(i)", "mail_calls=%d removes=%s adds=%s" % (
             len(mail_calls), label_removes, label_adds))

    # ── (j) NO explicit signal → NEVER routed out (safety) ───────────────────
    print("\nScenario (j): no explicit signal, fresh bead → NOT routed (safe default)")
    _bd_approved = lambda root: [
        _make_bead("hq-010", title="feat: generic feature with no device/human/block signal",
                   age_min=3.0)]
    st = _reset()
    run_cycle(NOW, st)
    if not label_removes and not label_adds and not mail_calls:
        _ok("(j): no explicit signal → bead NOT routed out; no alarm (within grace)")
    else:
        _bad("(j): SAFETY VIOLATION — bead was routed without explicit signal!",
             "removes=%s adds=%s mails=%d" % (label_removes, label_adds, len(mail_calls)))

    # ── (k) DRY_RUN → zero mutations ─────────────────────────────────────────
    print("\nScenario (k): DRY_RUN=1 → zero label/comment/mail mutations")
    globals()["DRY_RUN"] = True
    _bd_approved = lambda root: [
        _make_bead("hq-011", labels=["story:approved", "story:needs-device"]),
        _make_bead("hq-012", age_min=_STARVE + 5.0),   # would alarm if not DRY_RUN
    ]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-012"] = NOW - (_STARVE + 5) * 60  # would trigger alarm
    run_cycle(NOW, st)
    if not label_removes and not label_adds and not comments and not mail_calls:
        _ok("(k): DRY_RUN=1 → zero label/comment/mail mutations (logs only)")
    else:
        _bad("(k)", "removes=%s adds=%s comments=%s mails=%d" % (
             label_removes, label_adds, comments, len(mail_calls)))
    globals()["DRY_RUN"] = False

    # ── (l) idempotency — already-routed bead is no-op ───────────────────────
    print("\nScenario (l): idempotency — already-routed bead has no story:approved → no-op")
    # A routed bead no longer has story:approved; bd query returns it as empty.
    _bd_approved = lambda root: []
    st = _reset()
    run_cycle(NOW, st)
    if not label_removes and not label_adds and not mail_calls:
        _ok("(l): no story:approved beads returned → zero mutations (idempotent)")
    else:
        _bad("(l)", "removes=%s adds=%s mails=%d" % (label_removes, label_adds, len(mail_calls)))

    # ── (m) per-store bd error → store skipped, others processed, no crash ───
    print("\nScenario (m): HQ bd error → HQ skipped (fail-open), WA processed, no crash")
    call_count = [0]

    def _bd_approved_m(root):
        call_count[0] += 1
        if "gascity-gastown-hq" in root:
            return None   # query error for HQ
        return [_make_bead("wa-001", labels=["story:approved", "story:needs-device"])]

    _bd_approved = _bd_approved_m
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    try:
        run_cycle(NOW, st)
        wa_removed = ("wa-001", "story:approved") in label_removes
        wa_added = ("wa-001", "story:needs-device") in label_adds
        if wa_removed and wa_added:
            _ok("(m): HQ bd error skipped (fail-open); WA store processed correctly; no crash")
        else:
            _bad("(m)", "WA not processed. removes=%s adds=%s calls=%d" % (
                 label_removes, label_adds, call_count[0]))
    except Exception as exc:
        _bad("(m): raised unexpected exception: %r" % exc)

    # ── (n) add-before-remove: label add fails → story:approved NOT removed ─────
    print("\nScenario (n): label add fails → story:approved NOT removed (orphan-limbo prevention)")

    def _stub_add_always_fail_for_014(root, bid, label):
        if bid == "hq-014":
            return False  # always fail for this bead (across all stores)
        label_adds.append((bid, label))
        return True

    _bd_label_add = _stub_add_always_fail_for_014
    _bd_approved = lambda root: [
        _make_bead("hq-014", labels=["story:approved", "story:needs-device"])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    run_cycle(NOW, st)
    not_removed_n = ("hq-014", "story:approved") not in label_removes
    if not_removed_n:
        _ok("(n): add-before-remove — add failed → story:approved NOT removed; no orphan-limbo")
    else:
        _bad("(n): SAFETY VIOLATION — story:approved removed despite add failure!",
             "removes=%s adds=%s" % (label_removes, label_adds))
    _bd_label_add = _stub_label_add  # restore

    # ── (o) first_seen_approved: starve alarm fires despite fresh updated_at ───
    print("\nScenario (o): first_seen_approved — starve age not reset by updated_at touch")
    # Bead has very fresh updated_at (age_min=0.1) but daemon has tracked it approved
    # for STARVE_MIN+5 minutes → alarm should fire (daemon-side age, not updated_at).
    _bd_approved = lambda root: [_make_bead("hq-015", age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_o = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_o["first_seen_approved"]["hq-015"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_o)
    alarmed_o = any("hq-015" in subj for subj, _ in mail_calls)
    if alarmed_o:
        _ok("(o): first_seen_approved — alarm fires despite fresh updated_at (daemon-side age)")
    else:
        _bad("(o): first_seen_approved not working — alarm not fired despite daemon age > STARVE_MIN",
             "mail_calls=%s" % mail_calls)

    print("\nScenario (p): gate:needs-fix bead in gate-fix loop → no starve alarm")
    # A bead cycling the autonomous gate-fix loop sits story:approved + unassigned between a
    # gate FAIL and the Pilot's re-dispatch. Its daemon-age exceeds STARVE_MIN (it has been
    # looping for a while), so without the exclusion it would FALSELY alarm "dispatch failing".
    # gate:needs-fix means the gate-fix loop owns re-dispatch (cap → gate:needs-human is the
    # real backstop) — it must NOT trip the starve alarm. (Regression guard for the false
    # ps-2w5d "starving 90min" reconciler mail.)
    _bd_approved = lambda root: [_make_bead(
        "hq-016", labels=["story:approved", "gate:needs-fix", "gate:fix-attempt:2"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_p = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_p["first_seen_approved"]["hq-016"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_p)
    alarmed_p = any("hq-016" in subj for subj, _ in mail_calls)
    if not alarmed_p:
        _ok("(p): gate:needs-fix bead — no starve alarm (gate-fix loop owns re-dispatch)")
    else:
        _bad("(p): gate:needs-fix bead FALSELY alarmed as starving (false dispatch-failure mail)",
             "mail_calls=%s" % mail_calls)

    print("\nScenario (q): BUILT bead (open gate marker) → no starve alarm (not a dispatch failure)")
    # A bead an OPEN quality-gate-marker points at is built + awaiting the gate; it may sit
    # story:approved (e.g. wa-huo0d, whose marker the HQ-only gate scan never picks up — ga-pnugy)
    # yet is NOT a dispatch failure. The reconciler must not false-alarm "dispatch failing" on it.
    _bd_approved = lambda root: [_make_bead("hq-017", labels=["story:approved"], age_min=0.1)]
    _bd_gate_markers = lambda: [
        {"id": "wisp-q", "status": "open",
         "labels": ["type:quality-gate-marker", "source-bead:hq-017", "gate-status:ready"]}]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_q = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_q["first_seen_approved"]["hq-017"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_q)
    alarmed_q = any("hq-017" in subj for subj, _ in mail_calls)
    _bd_gate_markers = None
    if not alarmed_q:
        _ok("(q): built bead (open gate marker) — no starve alarm (real issue is the gate, ga-pnugy)")
    else:
        _bad("(q): built bead FALSELY alarmed as starving/dispatch-failing", "mail_calls=%s" % mail_calls)

    print("\nScenario (r): pilot:reclaim-count:1 (below RECLAIM_CAP) → no starve alarm (ga-ag16)")
    # A bead that drained once and was reclaimed by inflight-reclaim-guard sits
    # story:approved + unassigned with pilot:reclaim-count:1 — no pilot:held is stamped
    # until the 2nd+ reclaim (do_reclaim only holds on reclaim_count>=1 PRIOR to bump), so
    # without this exclusion it would FALSELY alarm "dispatch failing" during that gap.
    _bd_approved = lambda root: [_make_bead(
        "hq-018", labels=["story:approved", "pilot:reclaim-count:1"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_r = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {},
            "reclaim_exhausted": {}}
    st_r["first_seen_approved"]["hq-018"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_r)
    alarmed_r = any("hq-018" in subj for subj, _ in mail_calls)
    if not alarmed_r:
        _ok("(r): pilot:reclaim-count:1 (below cap) — no starve alarm (reclaim-guard owns re-dispatch)")
    else:
        _bad("(r): drain-cycling bead FALSELY alarmed as dispatch-failing", "mail_calls=%s" % mail_calls)

    print("\nScenario (s): pilot:reclaim-count:RECLAIM_CAP → no dispatch-failing mail; "
          "ONE reclaim-exhausted note instead (ga-ag16)")
    # Reclaim cap exhausted: the pilot correctly backed off (inflight-reclaim-guard already
    # escalated with its own mail — see do_escalate()). The reconciler must NOT send its own
    # "dispatch path failing" mail; at most a distinct one-time comment/ledger/notify.
    _bd_approved = lambda root: [_make_bead(
        "hq-019", labels=["story:approved", "pilot:reclaim-count:%d" % RECLAIM_CAP], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_s = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {},
            "reclaim_exhausted": {}}
    st_s["first_seen_approved"]["hq-019"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_s)
    starve_mailed_s = any("hq-019" in subj for subj, _ in mail_calls)
    noted_s = any(bid == "hq-019" for bid, _ in comments)
    notified_s = any("hq-019" in msg for msg, _ in notify_calls)
    state_set_s = "hq-019" in st_s.get("reclaim_exhausted", {})
    if not starve_mailed_s and noted_s and notified_s and state_set_s:
        _ok("(s): reclaim-cap-exhausted bead — no dispatch-failing mail; one reclaim-exhausted "
            "comment+notify fired instead")
    else:
        _bad("(s)", "starve_mailed=%s noted=%s notified=%s state_set=%s mail_calls=%s comments=%s" % (
             starve_mailed_s, noted_s, notified_s, state_set_s, mail_calls, comments))

    print("\nScenario (t): reclaim-exhausted note does not repeat across cycles (ga-ag16)")
    # Re-run the same reclaim-capped bead against the SAME state dict (simulating the next
    # launchd cycle, 10min later) — the one-time note must not fire again.
    _reset_captures()
    run_cycle(NOW, st_s)
    if not comments and not notify_calls and not mail_calls:
        _ok("(t): reclaim-exhausted note fired exactly once — no repeat on next cycle")
    else:
        _bad("(t): reclaim-exhausted note REPEATED on second cycle",
             "comments=%s notify_calls=%s mail_calls=%s" % (comments, notify_calls, mail_calls))

    print("\nScenario (u): exec:manual bead → no starve alarm (awaiting human execution)")
    # A story:approved bead labeled exec:manual requires human/supervised execution — the
    # headless pool never dispatches it by design. Without this exclusion an approved
    # exec:manual bead alarms "starving" every cycle forever (ga-u4sd: 3 beads Mayor approved
    # fired "buildable bead starving 90min — dispatch failing" repeatedly).
    _bd_approved = lambda root: [_make_bead(
        "hq-020", labels=["story:approved", "exec:manual"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_u = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_u["first_seen_approved"]["hq-020"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_u)
    alarmed_u = any("hq-020" in subj for subj, _ in mail_calls)
    if not alarmed_u:
        _ok("(u): exec:manual bead — no starve alarm (awaiting human execution, ga-u4sd)")
    else:
        _bad("(u): exec:manual bead FALSELY alarmed as starving (false dispatch-failure mail)",
             "mail_calls=%s" % mail_calls)

    print("\nScenario (v): exec:auto bead (not exec:manual) → STILL alarms (regression)")
    # Guard against a future refactor loosening the exec:manual check to a prefix/substring
    # match — exec:auto means the pool SHOULD pick this up, so a starving exec:auto bead is a
    # real dispatch failure and must keep alarming.
    _bd_approved = lambda root: [_make_bead(
        "hq-021", labels=["story:approved", "exec:auto"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_v = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_v["first_seen_approved"]["hq-021"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_v)
    alarmed_v = any("hq-021" in subj for subj, _ in mail_calls)
    if alarmed_v:
        _ok("(v): exec:auto bead — still alarms (exact-match guard, not swallowed by the "
            "exec:manual fix)")
    else:
        _bad("(v): exec:auto bead FAILED to alarm — exec:manual fix regressed exec:auto "
             "dispatch-failure detection", "mail_calls=%s" % mail_calls)

    print("\nScenario (ga-it3e8-a): ctx:thin bead → no starve alarm (awaiting refino, ga-it3e8)")
    # Reproduces wa-b3eae's exact real-world label shape: story:approved + ctx:thin +
    # refino:creator-swept, NO ctx:ready/exec:auto. ctx:thin means "too little context to
    # build" — the bead needs refino, not a builder, and the Pilot is correctly declining to
    # dispatch it. Before this fix the reconciler had NO concept of ctx:thin at all (grep -c
    # 'ctx:thin' on this file was 0) despite it already being a named member of
    # park_labels.NOT_READY_LABELS — the alarm fired "dispatch path failing" every cycle,
    # blaming the Pilot for a bead it was correctly leaving alone.
    _bd_approved = lambda root: [_make_bead(
        "wa-it3e8a", labels=["story:approved", "ctx:thin", "refino:creator-swept"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_it3e8a = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_it3e8a["first_seen_approved"]["wa-it3e8a"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_it3e8a)
    alarmed_it3e8a = any("wa-it3e8a" in subj for subj, _ in mail_calls)
    if not alarmed_it3e8a:
        _ok("(ga-it3e8-a): ctx:thin bead — no starve alarm (awaiting refino, ga-it3e8)")
    else:
        _bad("(ga-it3e8-a): ctx:thin bead FALSELY alarmed as starving (false dispatch-failure mail)",
             "mail_calls=%s" % mail_calls)

    print("\nScenario (ga-it3e8-b): ctx:ready bead (not ctx:thin) → STILL alarms (regression guard)")
    # Guard against a future refactor loosening the ctx:thin check to a prefix/substring match
    # (or otherwise widening it) — ctx:ready means the bead HAS enough context and the Pilot
    # should dispatch it, so a starving ctx:ready bead is a real dispatch failure and must keep
    # alarming. Mirrors scenario (v)'s role for exec:manual/exec:auto — the test has to fail on
    # the PRIOR HEAD's fix-less code too, but that code never suppressed ctx:ready either, so
    # this scenario's real job is catching a FUTURE overcorrection, not this bead's own bug.
    _bd_approved = lambda root: [_make_bead(
        "wa-it3e8b", labels=["story:approved", "ctx:ready"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_it3e8b = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_it3e8b["first_seen_approved"]["wa-it3e8b"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_it3e8b)
    alarmed_it3e8b = any("wa-it3e8b" in subj for subj, _ in mail_calls)
    if alarmed_it3e8b:
        _ok("(ga-it3e8-b): ctx:ready bead — still alarms (exact-match guard, not swallowed by "
            "the ctx:thin fix)")
    else:
        _bad("(ga-it3e8-b): ctx:ready bead FAILED to alarm — ctx:thin fix regressed ctx:ready "
             "dispatch-failure detection", "mail_calls=%s" % mail_calls)

    print("\nScenario (w): BUILT bead (marker lives in HQ), NOT flowing → no starve alarm "
          "— isolates the built_ids store-scope fix (ga-6927)")
    # Reproduces the ORIGINAL bug precisely: the bead has NO story:in-flight/pilot:dispatched/
    # gate:reviewing/gate:queued label and no assignee (_is_flowing is False — CAUSA 2 does
    # NOT explain the suppression here), yet a live quality-gate-marker in the HQ store
    # references it. Pre-fix, built_ids was computed via `bd -C rig_root list -l
    # type:quality-gate-marker` — a rig store (whatsapp_automation, property_scrapers) NEVER
    # holds a quality-gate-marker row (markers only ever live in HQ) — so built_ids was
    # silently always-empty and this bead would have FALSELY alarmed.
    _bd_approved = lambda root: [_make_bead("wa-025", labels=["story:approved"], age_min=0.1)]
    _bd_gate_markers = lambda: [
        {"id": "wisp-w", "status": "open",
         "labels": ["type:quality-gate-marker", "source-bead:wa-025", "gate-status:reviewing"]}]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_w = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_w["first_seen_approved"]["wa-025"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_w)
    _bd_gate_markers = None
    alarmed_w = any("wa-025" in subj for subj, _ in mail_calls)
    if not alarmed_w:
        _ok("(w): BUILT bead, not flowing — no starve alarm (built_ids store-scope fix, ga-6927)")
    else:
        _bad("(w): FALSE ALARM on a built bead — built_ids store-scope fix regressed",
             "mail_calls=%s" % mail_calls)

    print("\nScenario (x): gate:reviewing label, NO marker anywhere → no starve alarm — "
          "isolates the _is_flowing fix (ga-6927)")
    # built_ids has no entry at all here (marker orphaned/never created/already closed — e.g.
    # the ga-pnugy HQ-only-scan gap) — CAUSA 1's fix does NOT explain the suppression. Only
    # the gate:reviewing → _is_flowing addition can suppress this alarm.
    _bd_approved = lambda root: [_make_bead(
        "hq-026", labels=["story:approved", "gate:reviewing"], age_min=0.1)]
    _bd_gate_markers = lambda: []   # query succeeds, genuinely no open markers
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_x = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_x["first_seen_approved"]["hq-026"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_x)
    _bd_gate_markers = None
    alarmed_x = any("hq-026" in subj for subj, _ in mail_calls)
    if not alarmed_x:
        _ok("(x): gate:reviewing, no marker — no starve alarm (_is_flowing fix, ga-6927)")
    else:
        _bad("(x): FALSE ALARM on a gate:reviewing bead — _is_flowing fix regressed",
             "mail_calls=%s" % mail_calls)

    print("\nScenario (y): no marker, no gate:*, not flowing → STILL alarms (regression guard)")
    # Guards against the ga-6927 fix becoming so permissive it swallows real dispatch
    # failures — a genuinely stalled bead (no marker, no flowing/suppression label) must
    # keep alarming exactly as before.
    _bd_approved = lambda root: [_make_bead("hq-027", age_min=0.1)]
    _bd_gate_markers = lambda: []   # query succeeds, genuinely no open markers
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_y = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_y["first_seen_approved"]["hq-027"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_y)
    _bd_gate_markers = None
    alarmed_y = any("hq-027" in subj for subj, _ in mail_calls)
    if alarmed_y:
        _ok("(y): genuinely stalled bead — still alarms (ga-6927 fix isn't over-permissive)")
    else:
        _bad("(y): genuinely stalled bead FAILED to alarm — ga-6927 fix became over-permissive",
             "mail_calls=%s" % mail_calls)

    print("\nScenario (z): HQ gate-marker query FAILS (built_ids=None) → no starve alarm "
          "— fail-safe, error != empty (ga-6927)")
    # The core error-vs-empty fix: a failed marker query must not collapse into "nothing
    # built" and license the starve alarm. built_ids=None (query error) must suppress the
    # alarm — the SAME fail-toward-no-alarm direction as _is_pilot_alive's own fail-open,
    # not the old "empty set on error, still evaluate the alarm" bias (that bias only made
    # sense if the query normally worked, which — per scenario (w) — it never did for rig
    # beads).
    _bd_approved = lambda root: [_make_bead("hq-028", age_min=0.1)]
    _bd_gate_markers = lambda: None   # simulated query error
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_z = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_z["first_seen_approved"]["hq-028"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_z)
    _bd_gate_markers = None
    alarmed_z = any("hq-028" in subj for subj, _ in mail_calls)
    if not alarmed_z:
        _ok("(z): HQ gate-marker query failure → fail-safe, no alarm (error-vs-empty fix)")
    else:
        _bad("(z): SAFETY VIOLATION — alarmed despite unreadable marker query "
             "(error-vs-empty conflation)", "mail_calls=%s" % mail_calls)

    print("\nScenario (aa): HQ gate-marker query returns UNPARSEABLE JSON (rc=0) via the "
          "REAL _sh + _parse_bd_json path → no starve alarm — closes the gate-attempt-1 "
          "coverage gap (ga-6927)")
    # (z) stubs _bd_gate_markers directly, which short-circuits _gate_marker_source_beads()
    # before it ever calls _sh()/_parse_bd_json() — the real production code path where the
    # gate-attempt-1 bug lived (_parse_bd_json's truncate-and-retry ALSO failing) had zero
    # coverage. Here we clear the _bd_gate_markers seam so the real branch runs, and stub
    # _sh() itself to simulate `bd ... --json` exiting 0 with a body that is not valid JSON
    # at all (not merely truncated-but-recoverable) — the exact shape _parse_bd_json's
    # docstring says collapses to [] "on any failure". If _gate_marker_source_beads() calls
    # _parse_bd_json without strict=True (or strict mode doesn't propagate None through the
    # truncate-retry-also-fails path), this bead falsely alarms.
    _bd_approved = lambda root: [_make_bead("hq-029", age_min=0.1)]
    _bd_gate_markers = None   # force the real _sh + _parse_bd_json branch, not the seam
    _real_sh = _sh
    _sh = lambda *a, **kw: subprocess.CompletedProcess(
        args=[], returncode=0, stdout="not valid json at all {{{")
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_aa = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_aa["first_seen_approved"]["hq-029"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_aa)
    _sh = _real_sh
    alarmed_aa = any("hq-029" in subj for subj, _ in mail_calls)
    if not alarmed_aa:
        _ok("(aa): unparseable HQ gate-marker JSON via the real _sh/_parse_bd_json path — "
            "fail-safe, no alarm")
    else:
        _bad("(aa): SAFETY VIOLATION — alarmed on unparseable gate-marker JSON via the real "
             "_sh/_parse_bd_json path (error-vs-empty conflation the seam-only tests in "
             "gate attempt 1 could not catch)", "mail_calls=%s" % mail_calls)

    print("\nScenario (bb): AC1 — each extra-suppress label individually blocks the alarm")
    # ga-an81u AC1: blocked-on:*, waiting-on:*, depends-on:*, next-action:*, pool:refused:*,
    # bare pilot:held, and gate:failed are all explicit non-buildable signals this
    # reconciler did NOT recognize before this fix — each, alone, must suppress the alarm.
    bb_cases = [
        ("hq-030", ["story:approved", "blocked-on:hq-999"], "blocked-on:*"),
        ("hq-031", ["story:approved", "waiting-on:hq-999"], "waiting-on:*"),
        ("hq-032", ["story:approved", "depends-on:hq-999"], "depends-on:*"),
        ("hq-033", ["story:approved", "next-action:wa-worker-constroi"], "next-action:*"),
        ("hq-034", ["story:approved", "pool:refused:engine-rebuild-required"], "pool:refused:*"),
        ("hq-035", ["story:approved", "gate:failed"], "gate:failed"),
        ("hq-036", ["story:approved", "pilot:held"], "bare pilot:held"),
    ]
    _read_pilot_log_lines = lambda: _pilot_recent()
    bb_failures = []
    for bid, labs, desc in bb_cases:
        _bd_approved = lambda root, labs=labs, bid=bid: [_make_bead(bid, labels=labs, age_min=0.1)]
        st_bb = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
        st_bb["first_seen_approved"][bid] = NOW - (_STARVE + 5) * 60
        _reset_captures()
        run_cycle(NOW, st_bb)
        if any(bid in subj for subj, _ in mail_calls):
            bb_failures.append("%s (%s) FALSELY alarmed" % (bid, desc))
    if not bb_failures:
        _ok("(bb): all 7 AC1 extra-suppress labels individually block the starve alarm")
    else:
        _bad("(bb)", "; ".join(bb_failures))

    print("\nScenario (cc): AC2 — alarm body no longer asserts the false absolute claim")
    _bd_approved = lambda root: [_make_bead("hq-037", age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_cc = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_cc["first_seen_approved"]["hq-037"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_cc)
    cc_body = next((b for s, b in mail_calls if "hq-037" in s), None)
    old_false_claim = cc_body is not None and "NO explicit non-buildable signal" in cc_body
    new_honest_claim = cc_body is not None and "matched NONE of this reconciler's known" in cc_body
    if cc_body is not None and not old_false_claim and new_honest_claim:
        _ok("(cc): alarm body says 'matched NONE of KNOWN signals' — no longer an absolute claim")
    else:
        _bad("(cc)", "body=%r" % (cc_body,))

    print("\nScenario (dd): AC3 escalating backoff — +40min repeat suppressed (old flat "
          "30min cooldown would have refired), +61min fires as repeat #2 with notify "
          "priority demoted to 2 (AC4)")
    T0 = NOW
    _bd_approved = lambda root: [_make_bead("hq-038", age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent_at(T0)
    st_dd = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_dd["first_seen_approved"]["hq-038"] = T0 - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(T0, st_dd)
    first_subj = next((s for s, _ in mail_calls if "hq-038" in s), None)
    first_prio = next((p for m, p in notify_calls if "hq-038" in m), None)

    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(T0 + 40 * 60)
    run_cycle(T0 + 40 * 60, st_dd)   # +40min — inside the 1h tier, must NOT refire
    suppressed_40min = not any("hq-038" in s for s, _ in mail_calls)

    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(T0 + 61 * 60)
    run_cycle(T0 + 61 * 60, st_dd)   # +61min — past the 1h tier, must refire as repeat #2
    second_subj = next((s for s, _ in mail_calls if "hq-038" in s), None)
    second_prio = next((p for m, p in notify_calls if "hq-038" in m), None)

    if (first_subj and "repeat" not in first_subj and first_prio == 4
            and suppressed_40min
            and second_subj and "repeat #2" in second_subj and second_prio == 2):
        _ok("(dd): 1st alarm (prio 4) fires; +40min suppressed; +61min fires as "
            "repeat #2 (prio 2 — AC4 demotion)")
    else:
        _bad("(dd)", "first_subj=%r first_prio=%s suppressed_40min=%s second_subj=%r "
             "second_prio=%s" % (first_subj, first_prio, suppressed_40min,
             second_subj, second_prio))

    print("\nScenario (ee): AC3 escalation continues — 4h tier")
    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(T0 + 61 * 60 + 3 * 3600)
    run_cycle(T0 + 61 * 60 + 3 * 3600, st_dd)   # +3h after 2nd alarm — inside 4h tier
    suppressed_3h = not any("hq-038" in s for s, _ in mail_calls)

    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(T0 + 61 * 60 + 4 * 3600 + 60)
    run_cycle(T0 + 61 * 60 + 4 * 3600 + 60, st_dd)   # +4h1min after 2nd — past 4h tier
    third_subj = next((s for s, _ in mail_calls if "hq-038" in s), None)
    if suppressed_3h and third_subj and "repeat #3" in third_subj:
        _ok("(ee): +3h after 2nd alarm suppressed (4h tier); +4h1min fires as repeat #3")
    else:
        _bad("(ee)", "suppressed_3h=%s third_subj=%r" % (suppressed_3h, third_subj))

    print("\nScenario (ff): AC3 escalation caps at 12h (holds, never grows further, "
          "never fully silences)")
    base = T0 + 61 * 60 + 4 * 3600 + 60   # timestamp of the 3rd alarm
    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(base + 11 * 3600)
    run_cycle(base + 11 * 3600, st_dd)   # +11h after 3rd alarm — inside the 12h cap tier
    suppressed_11h = not any("hq-038" in s for s, _ in mail_calls)

    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(base + 12 * 3600 + 60)
    run_cycle(base + 12 * 3600 + 60, st_dd)   # +12h1min — past the cap, fires repeat #4
    fourth_subj = next((s for s, _ in mail_calls if "hq-038" in s), None)

    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(base + 12 * 3600 + 60 + 12 * 3600 + 60)
    run_cycle(base + 12 * 3600 + 60 + 12 * 3600 + 60, st_dd)   # another +12h1min — fires #5
    fifth_subj = next((s for s, _ in mail_calls if "hq-038" in s), None)

    if (suppressed_11h and fourth_subj and "repeat #4" in fourth_subj
            and fifth_subj and "repeat #5" in fifth_subj):
        _ok("(ff): 12h cap holds — suppressed at +11h, fires #4 at +12h1min, "
            "fires #5 another +12h1min later (cap doesn't keep growing)")
    else:
        _bad("(ff)", "suppressed_11h=%s fourth_subj=%r fifth_subj=%r" % (
             suppressed_11h, fourth_subj, fifth_subj))

    print("\nScenario (gg): AC3 — a label-set change resets escalation and fires "
          "immediately despite being well inside the backoff window")
    _bd_approved = lambda root: [_make_bead(
        "hq-039", labels=["story:approved", "priority:x"], age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW)
    st_gg = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_gg["first_seen_approved"]["hq-039"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_gg)   # 1st alarm — count 0→1, fp captured
    first_gg = any("hq-039" in s for s, _ in mail_calls)

    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 10 * 60)
    run_cycle(NOW + 10 * 60, st_gg)   # +10min, SAME labels — well inside 1h tier, suppressed
    suppressed_unchanged = not any("hq-039" in s for s, _ in mail_calls)

    _bd_approved = lambda root: [_make_bead(   # labels CHANGED (simulates real churn)
        "hq-039", labels=["story:approved", "priority:x", "priority:y"], age_min=0.1)]
    _reset_captures()
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 20 * 60)
    run_cycle(NOW + 20 * 60, st_gg)   # +20min total — still well inside 1h, but labels differ
    changed_subj = next((s for s, _ in mail_calls if "hq-039" in s), None)
    fired_on_change = changed_subj is not None and "repeat" not in changed_subj

    if first_gg and suppressed_unchanged and fired_on_change:
        _ok("(gg): unchanged labels stay suppressed inside the 1h tier; a label-set "
            "change fires immediately (new incident) despite being well inside it")
    else:
        _bad("(gg)", "first=%s suppressed_unchanged=%s changed_subj=%r" % (
             first_gg, suppressed_unchanged, changed_subj))

    print("\nScenario (hh): legacy float-only 'alarmed' state (pre-AC3 format) "
          "migrates cleanly, no crash in _prune_state")
    LEGACY_TS = NOW - 100   # "already alarmed 100s ago" under the OLD pre-AC3 format
    st_hh = {"routed": {}, "alarmed": {"hq-040": LEGACY_TS}, "first_seen_approved": {},
             "flagged": {}}
    st_hh["first_seen_approved"]["hq-040"] = NOW - (_STARVE + 5) * 60
    _bd_approved = lambda root: [_make_bead("hq-040", age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW)

    _reset_captures()
    try:
        run_cycle(NOW, st_hh)   # 100s after the legacy timestamp — well inside 1h, suppressed
        no_crash = True
    except Exception as exc:
        no_crash = False
        _bad("(hh): run_cycle raised on legacy float state", "%r" % exc)
    suppressed_legacy = no_crash and not any("hq-040" in s for s, _ in mail_calls)

    if no_crash:
        _reset_captures()
        _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 61 * 60)
        run_cycle(NOW + 61 * 60, st_hh)   # +61min from LEGACY_TS — past 1h, fires repeat #2
        legacy_repeat_subj = next((s for s, _ in mail_calls if "hq-040" in s), None)
    else:
        legacy_repeat_subj = None

    if no_crash and suppressed_legacy and legacy_repeat_subj and "repeat #2" in legacy_repeat_subj:
        _ok("(hh): legacy float 'alarmed' entry migrates cleanly — treated as count=1, "
            "1h tier applies, no crash in _prune_state")
    else:
        _bad("(hh)", "no_crash=%s suppressed_legacy=%s legacy_repeat_subj=%r" % (
             no_crash, suppressed_legacy, legacy_repeat_subj))

    # ── (ii) AC1 (ga-1iz2e): keyword flag, no marker label yet → comment once, ──
    #        stamp FLAG_REVIEW_LABEL; bead still not routed, still story:approved
    print("\nScenario (ii): keyword flag, no marker label → comments once, stamps "
          "FLAG_REVIEW_LABEL")
    _bd_approved = lambda root: [
        _make_bead("hq-041", title="feat: warming chip via UIAutomator")]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_ii = _reset()
    run_cycle(NOW, st_ii)
    # NOTE: the stub ignores `root`, so run_cycle's 3-rig loop sees the same fake bead
    # 3x in one call — like every other first-occurrence scenario in this suite (e.g.
    # (s)'s `noted_s = any(...)`), assert PRESENCE, not exact count.
    commented_ii = any(bid == "hq-041" for bid, _ in comments)
    labeled_ii = ("hq-041", FLAG_REVIEW_LABEL) in label_adds
    not_removed_ii = ("hq-041", "story:approved") not in label_removes
    if commented_ii and labeled_ii and not_removed_ii:
        _ok("(ii): first sighting → flag comment emitted, FLAG_REVIEW_LABEL stamped, "
            "story:approved kept")
    else:
        _bad("(ii)", "commented=%s labeled=%s not_removed=%s" % (
             commented_ii, labeled_ii, not_removed_ii))

    # ── (jj) AC1/AC3 (ga-1iz2e): marker label already present, PAST the old ──
    #        30min cooldown window → zero repeat comments. The offset matters: at
    #        only +60s even the OLD buggy cooldown-based gate would stay quiet, so
    #        this must cross ALARM_COOLDOWN_SEC to actually distinguish old from
    #        new behavior (verified: this scenario FAILS against the pre-fix
    #        cooldown-based gate when run at this offset, passes at +60s either
    #        way — the +60s case alone would be a vacuous regression guard).
    #        story:in-flight neutralizes the unrelated Step 2 starve-alarm path
    #        (crossing STARVE_MIN=20min too) so only Step 1b's behavior is under
    #        test here.
    print("\nScenario (jj): keyword flag, FLAG_REVIEW_LABEL already present, "
          "past old 30min cooldown → zero repeat comments")
    _bd_approved = lambda root: [
        _make_bead("hq-041", title="feat: warming chip via UIAutomator",
                   labels=["story:approved", "story:in-flight", FLAG_REVIEW_LABEL])]
    _reset_captures()
    run_cycle(NOW + ALARM_COOLDOWN_SEC + 100, st_ii)   # same state dict — next cycle
    comments_jj = [text for bid, text in comments if bid == "hq-041"]
    labeled_jj = ("hq-041", FLAG_REVIEW_LABEL) in label_adds
    if len(comments_jj) == 0 and not labeled_jj:
        _ok("(jj): marker label present → zero additional comments, zero "
            "additional label-adds even past the old 30min cooldown (converges — "
            "was: repeats every 30min forever)")
    else:
        _bad("(jj)", "comments=%s labeled=%s" % (comments_jj, labeled_jj))

    print("\nScenario (kk): AC1 (ga-yavyq) — bare 'blocked:<reason>' label blocks the "
          "alarm same as blocked-on:/waiting-on:/etc (namespace unification)")
    # ga-yavyq: mila labeled wa-4uh2w 'blocked:needs-pregao-deployed' (colon-namespaced,
    # like blocked-on:/pool:refused:) expecting it to read as an explicit block — but
    # _has_prefix(labels, "blocked-on") does NOT match "blocked:needs-pregao-deployed"
    # (different prefix string), so it fell through every suppression check and the
    # bead alarmed "starving" twice despite being genuinely, explicitly blocked.
    _bd_approved = lambda root: [
        _make_bead("wa-042", labels=["story:approved", "blocked:needs-pregao-deployed"],
                   age_min=0.1)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_kk = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_kk["first_seen_approved"]["wa-042"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_kk)
    if not any("wa-042" in subj for subj, _ in mail_calls):
        _ok("(kk): bare blocked:<reason> label suppresses the starve alarm (AC1)")
    else:
        _bad("(kk)", "FALSELY alarmed despite blocked:needs-pregao-deployed label; "
             "mail_calls=%s" % mail_calls)

    print("\nScenario (ll): AC2 (ga-yavyq) — bead with an OPEN formal 'blocks' "
          "dependency (present in `bd blocked`) suppresses the alarm, independent "
          "of any label")
    # ga-yavyq CAUSA (b): wa-4uh2w had a REAL, FORMAL bd dependency (blocks) on
    # wa-89enh (in_progress, not closed) — and the reconciler alarmed anyway,
    # because it only ever looked at LABELS, never at bd's own dependency graph.
    # `bd blocked` is the authoritative, already-proven source (pilot-dispatcher.sh's
    # _filter_unblocked, ga-5ew, has gated dispatch on it for a while) — port the
    # same check into the reconciler's starve-alarm path instead of re-deriving
    # dependency-closed-ness from the (differently-shaped, status-less) list-mode
    # `dependencies` field.
    _bd_approved = lambda root: [_make_bead("wa-043", age_min=0.1)]   # zero extra labels
    _bd_blocked = lambda root: [{"id": "wa-043"}]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_ll = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_ll["first_seen_approved"]["wa-043"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_ll)
    _bd_blocked = None
    if not any("wa-043" in subj for subj, _ in mail_calls):
        _ok("(ll): open formal 'blocks' dependency suppresses the alarm, no label needed (AC2)")
    else:
        _bad("(ll)", "FALSELY alarmed despite open formal dependency (bd blocked); "
             "mail_calls=%s" % mail_calls)

    print("\nScenario (mm): AC3 falsification — dep CLOSED (bead not in `bd blocked`) "
          "and no blocking label → STILL alarms (don't over-suppress)")
    _bd_approved = lambda root: [_make_bead("wa-044", age_min=0.1)]
    _bd_blocked = lambda root: []   # query succeeds, genuinely nothing blocked
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_mm = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_mm["first_seen_approved"]["wa-044"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_mm)
    _bd_blocked = None
    if any("wa-044" in subj for subj, _ in mail_calls):
        _ok("(mm): no open dependency, no blocking label — still alarms "
            "(AC2 fix isn't over-permissive)")
    else:
        _bad("(mm)", "FAILED to alarm on a genuinely buildable, starving bead — AC2 fix "
             "became over-permissive; mail_calls=%s" % mail_calls)

    print("\nScenario (nn): `bd blocked` query FAILS (blocked_ids=None) → no starve "
          "alarm — fail-safe, error != empty (same direction as built_ids=None, "
          "scenario z)")
    _bd_approved = lambda root: [_make_bead("wa-045", age_min=0.1)]
    _bd_blocked = lambda root: None   # simulates a query/parse error
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_nn = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_nn["first_seen_approved"]["wa-045"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_nn)
    _bd_blocked = None
    if not any("wa-045" in subj for subj, _ in mail_calls):
        _ok("(nn): bd-blocked query failure fails SAFE — no alarm on unknown dep-state")
    else:
        _bad("(nn)", "FALSELY alarmed when bd-blocked query failed (dep-state unknown); "
             "mail_calls=%s" % mail_calls)

    # ── ga-9lcp7m: the wait of a bead that was BLOCKED is counted from the release ─────────────────
    # Measured 24/10 ~00:50: wa-bwo99o.7 and .8 depended (blocks) on wa-bwo99o.5, which closed at
    # 03:45:42Z; the Pilot (correctly) excluded them until then, and the cycle right after the close
    # alarmed "starving 2026min — dispatch failing": first_seen_approved is never refreshed while the
    # bead is blocked, so the moment the blocker closed the age jumped to the whole blocked time. The
    # clock has to restart at the closing of the LAST blocking dependency (bd's closed_at).
    def _iso_utc_9l(epoch):
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(epoch))

    def _blocked_bead_9l(bid, dep_ids, dtype="blocks"):
        b = _make_bead(bid, age_min=0.1)
        b["dependencies"] = [{"issue_id": bid, "depends_on_id": d, "type": dtype} for d in dep_ids]
        return b

    def _run_9l(bead, rows, blocked, fsa_age_min=2026):
        """One cycle over `bead` with `rows` as what `bd show` expands (or None = unreadable) and
        `blocked` as the `bd blocked` set. Returns (alarmed, fsa after, seam calls)."""
        global _bd_approved, _bd_blocked, _bd_blocker_rows, _read_pilot_log_lines
        calls = []

        def _rows(root, bid):
            calls.append(bid)
            return rows
        _bd_approved = lambda root: [bead]
        _bd_blocked = lambda root: [{"id": x} for x in blocked]
        _bd_blocker_rows = _rows
        _read_pilot_log_lines = lambda: _pilot_recent()
        st_9l = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
        st_9l["first_seen_approved"][bead["id"]] = NOW - fsa_age_min * 60
        _reset_captures()
        run_cycle(NOW, st_9l)
        _bd_blocked = None
        _bd_blocker_rows = None
        return (any(bead["id"] in subj for subj, _ in mail_calls),
                st_9l["first_seen_approved"].get(bead["id"]), calls)

    def _blk_row_9l(dep_id, closed_ago_min, dtype="blocks"):
        return {"id": dep_id, "status": "closed", "dependency_type": dtype,
                "closed_at": _iso_utc_9l(NOW - closed_ago_min * 60)}

    print("\nScenario (ga-9lcp7m-a): blocker closed 5 min ago (bead no longer in `bd blocked`), "
          "approved 2026 min ago → NO alarm, and the wait restarts at the close")
    al, fsa, calls = _run_9l(_blocked_bead_9l("wa-9l1", ["wa-d1"]), [_blk_row_9l("wa-d1", 5)], [])
    if not al and fsa == NOW - 5 * 60:
        _ok("(ga-9lcp7m-a): no alarm; first_seen_approved moved to the blocker's closed_at")
    else:
        _bad("(ga-9lcp7m-a)", "alarmed=%s fsa=%r (want no alarm, fsa=%r)" % (al, fsa, NOW - 5 * 60))

    print("\nScenario (ga-9lcp7m-b): blocker closed LONGER ago than the threshold → STILL alarms "
          "(the fix must not mute a bead that is really starving after its release)")
    al, fsa, calls = _run_9l(_blocked_bead_9l("wa-9l2", ["wa-d1"]),
                             [_blk_row_9l("wa-d1", _STARVE + 3)], [])
    if al and fsa == NOW - (_STARVE + 3) * 60:
        _ok("(ga-9lcp7m-b): alarms, with the wait counted from the close (%d min), not from the approval" % (_STARVE + 3))
    else:
        _bad("(ga-9lcp7m-b)", "alarmed=%s fsa=%r (want alarm, fsa=%r)" % (al, fsa, NOW - (_STARVE + 3) * 60))

    print("\nScenario (ga-9lcp7m-c): still in `bd blocked` → no alarm, clock untouched, no `bd show` spent")
    al, fsa, calls = _run_9l(_blocked_bead_9l("wa-9l3", ["wa-d1"]),
                             [{"id": "wa-d1", "status": "open", "dependency_type": "blocks"}], ["wa-9l3"])
    if not al and fsa == NOW - 2026 * 60 and calls == []:
        _ok("(ga-9lcp7m-c): blocked bead: no alarm, first_seen_approved untouched, seam not called")
    else:
        _bad("(ga-9lcp7m-c)", "alarmed=%s fsa=%r calls=%r" % (al, fsa, calls))

    print("\nScenario (ga-9lcp7m-d): several blockers → the clock starts at the LAST one to close; "
          "a parent-child epic closed a minute ago is not a blocker and does not move it")
    al, fsa, calls = _run_9l(_blocked_bead_9l("wa-9l4", ["wa-d1", "wa-d2"]),
                             [_blk_row_9l("wa-d1", 90), _blk_row_9l("wa-d2", 5)], [])
    if not al and fsa == NOW - 5 * 60:
        _ok("(ga-9lcp7m-d): last of two blockers wins (closed 5 min ago → no alarm)")
    else:
        _bad("(ga-9lcp7m-d)", "alarmed=%s fsa=%r (want no alarm, fsa=%r)" % (al, fsa, NOW - 5 * 60))
    bead_d2 = _blocked_bead_9l("wa-9l5", ["wa-d1"])
    bead_d2["dependencies"].append({"issue_id": "wa-9l5", "depends_on_id": "wa-epic", "type": "parent-child"})
    al, fsa, calls = _run_9l(bead_d2, [_blk_row_9l("wa-d1", _STARVE + 3),
                                       _blk_row_9l("wa-epic", 1, dtype="parent-child")], [])
    if al and fsa == NOW - (_STARVE + 3) * 60:
        _ok("(ga-9lcp7m-d): parent-child dependency ignored (still alarms, clock at the real blocker's close)")
    else:
        _bad("(ga-9lcp7m-d)", "alarmed=%s fsa=%r (want alarm, fsa=%r)" % (al, fsa, NOW - (_STARVE + 3) * 60))

    print("\nScenario (ga-9lcp7m-e): `bd show` unreadable / blocker missing / closed_at missing, garbage or "
          "future-dated → NO alarm and the clock is left alone (error is not 'empty', ga-05604)")
    cases_e = [
        ("unreadable (None)", None),
        ("blocker missing from the rows", []),
        ("closed without closed_at", [{"id": "wa-d1", "status": "closed", "dependency_type": "blocks"}]),
        ("closed_at garbage", [{"id": "wa-d1", "status": "closed", "dependency_type": "blocks",
                                "closed_at": "ontem"}]),
        ("closed_at in the future", [_blk_row_9l("wa-d1", -60)]),
    ]
    for i, (what, rows) in enumerate(cases_e):
        al, fsa, calls = _run_9l(_blocked_bead_9l("wa-9le%d" % i, ["wa-d1"]), rows, [])
        if not al and fsa == NOW - 2026 * 60:
            _ok("(ga-9lcp7m-e): %s → fail-safe, no alarm, first_seen_approved untouched" % what)
        else:
            _bad("(ga-9lcp7m-e)", "%s: alarmed=%s fsa=%r" % (what, al, fsa))

    for what, deps in (("dependency row is not an object", ["wa-d1"]),
                       ("dependency list is not a list", "wa-d1")):
        bead_m = _make_bead("wa-9lm", age_min=0.1)
        bead_m["dependencies"] = deps
        al, fsa, calls = _run_9l(bead_m, [_blk_row_9l("wa-d1", 5)], [])
        if not al and fsa == NOW - 2026 * 60 and calls == []:
            _ok("(ga-9lcp7m-e): bead's %s → fail-safe, no alarm, nothing guessed" % what)
        else:
            _bad("(ga-9lcp7m-e)", "%s: alarmed=%s fsa=%r calls=%r" % (what, al, fsa, calls))

    print("\nScenario (ga-9lcp7m-f): no blocking dependency declared → no extra `bd show`, alarms as before")
    plain_f = _make_bead("wa-9l6", age_min=0.1)
    al, fsa, calls = _run_9l(plain_f, None, [])
    child_f = _blocked_bead_9l("wa-9l7", ["wa-epic"], dtype="parent-child")
    al2, fsa2, calls2 = _run_9l(child_f, None, [])
    if al and calls == [] and al2 and calls2 == [] and fsa2 == NOW - 2026 * 60:
        _ok("(ga-9lcp7m-f): no dependencies / only parent-child → seam not called, alarm unchanged")
    else:
        _bad("(ga-9lcp7m-f)", "plain: alarmed=%s calls=%r | parent-child: alarmed=%s calls=%r fsa=%r" % (
             al, calls, al2, calls2, fsa2))

    print("\nScenario (ga-9lcp7m-g): a dep that is still open but NOT in `bd blocked` is no reason to hold "
          "the clock — bd blocked is the authority (the Pilot dispatches it), the closed one sets the floor")
    al, fsa, calls = _run_9l(_blocked_bead_9l("wa-9l8", ["wa-d1", "wa-d2"]),
                             [_blk_row_9l("wa-d1", _STARVE + 3),
                              {"id": "wa-d2", "status": "open", "dependency_type": "blocks"}], [])
    if al and fsa == NOW - (_STARVE + 3) * 60:
        _ok("(ga-9lcp7m-g): open-but-unlisted blocker ignored; alarms from the closed blocker's close")
    else:
        _bad("(ga-9lcp7m-g)", "alarmed=%s fsa=%r" % (al, fsa))

    print("\nScenario (ga-9lcp7m-i): _utc_epoch() reads what bd writes on every python the job may run on "
          "(3.9 has no fromisoformat for a 9-digit fraction) and refuses what is not a timestamp")
    _want_i = 1_792_813_542.0   # 2026-10-24T03:45:42Z
    _fmt_i = {"2026-10-24T03:45:42Z": _want_i,
              "2026-10-24T03:45:42.123456789Z": _want_i,
              "2026-10-24T03:45:42.5Z": _want_i,
              "2026-10-24T03:45:42": _want_i,
              "2026-10-24 03:45:42": _want_i,
              "2026-10-24T00:45:42-03:00": _want_i,
              "2026-10-24T06:45:42+0300": _want_i,
              " 2026-10-24T03:45:42Z ": _want_i}
    _bad_i = [x for x, w in _fmt_i.items() if _utc_epoch(x) != w]
    _junk_i = [x for x in ("", "   ", None, 0, "ontem", "2026-13-40T99:99:99Z", "2026-10-24", "1792813542")
               if _utc_epoch(x) is not None]
    if not _bad_i and not _junk_i:
        _ok("(ga-9lcp7m-i): Z / fraction of any size / offsets / no offset parse to the same instant; "
            "empty, None, a number, a date alone and an impossible date → None")
    else:
        _bad("(ga-9lcp7m-i)", "wrongly parsed=%r wrongly accepted=%r" % (_bad_i, _junk_i))

    print("\nScenario (ga-9lcp7m-h): the REAL _blocker_rows() (seam OFF) — rows / empty / failure / "
          "payload of another bead; failure is None, never []")
    _argv_h = []

    class _RH:
        def __init__(self, rc, out):
            self.returncode, self.stdout = rc, out

    def _fake_sh_h(out, rc=0):
        def _f(args, timeout=20):
            _argv_h.append(args)
            return _RH(rc, out) if out is not None else None
        return _f
    _bd_blocker_rows = None
    _saved_sh_h = _sh
    try:
        _sh = _fake_sh_h(json.dumps([{"id": "wa-9lh", "dependencies": [_blk_row_9l("wa-d1", 5)]}]))
        rows_ok = _blocker_rows("/rig", "wa-9lh")
        _sh = _fake_sh_h(json.dumps([{"id": "wa-9lh"}]))
        rows_empty = _blocker_rows("/rig", "wa-9lh")
        _sh = _fake_sh_h("", rc=1)
        rows_rc = _blocker_rows("/rig", "wa-9lh")
        _sh = _fake_sh_h(None)
        rows_none = _blocker_rows("/rig", "wa-9lh")
        _sh = _fake_sh_h("not json at all")
        rows_garbage = _blocker_rows("/rig", "wa-9lh")
        _sh = _fake_sh_h(json.dumps([{"id": "wa-OTHER", "dependencies": [_blk_row_9l("wa-d1", 5)]}]))
        rows_other = _blocker_rows("/rig", "wa-9lh")
        _sh = _fake_sh_h(json.dumps({"error": "boom"}))
        rows_err = _blocker_rows("/rig", "wa-9lh")
    finally:
        _sh = _saved_sh_h
    if (isinstance(rows_ok, list) and len(rows_ok) == 1 and rows_ok[0]["id"] == "wa-d1"
            and rows_empty == [] and rows_rc is None and rows_none is None
            and rows_garbage is None and rows_other is None and rows_err is None
            and _argv_h and _argv_h[0][-3:] == ["show", "wa-9lh", "--json"]):
        _ok("(ga-9lcp7m-h): rows → list; no dependencies → []; rc≠0 / no process / garbage / another "
            "bead's payload / error envelope → None")
    else:
        _bad("(ga-9lcp7m-h)", "ok=%r empty=%r rc=%r none=%r garbage=%r other=%r err=%r argv0=%r" % (
             rows_ok, rows_empty, rows_rc, rows_none, rows_garbage, rows_other, rows_err,
             _argv_h[0] if _argv_h else None))

    print("\nScenario (oo): ga-hzt8s deliverable 1 — the real bd-list query's --status "
          "arg is widened to 'open,in_progress,deferred' (not just 'open')")
    _captured_argv_oo = []

    def _fake_sh_capture_oo(args, timeout=20):
        _captured_argv_oo.append(args)
        class _R:
            returncode = 0
            stdout = "[]"
        return _R()

    _bd_approved = None                # force the REAL query-building code path
    _sh = _fake_sh_capture_oo
    _process_store(RIG_ROOTS[0], NOW, {"first_seen_approved": {}}, True, set(), set())
    _sh = _stub_sh_fast
    _status_arg_oo = None
    for _argv in _captured_argv_oo:
        if "story:approved" in _argv and "--status" in _argv:
            _status_arg_oo = _argv[_argv.index("--status") + 1]
            break
    if _status_arg_oo == "open,in_progress,deferred":
        _ok("(oo): story:approved query --status widened to 'open,in_progress,deferred'")
    else:
        _bad("(oo)", "expected --status 'open,in_progress,deferred', got %r (captured=%r)" % (
             _status_arg_oo, _captured_argv_oo))

    print("\nScenario (pp): ga-hzt8s regression guard — a bead carrying BOTH a stale "
          "flowing signal (pilot:dispatched) AND an explicit routing label "
          "(gate:needs-human) IS ROUTED (classify wins over flowing/assignee, matching "
          "pre-existing behavior for open beads). Live repro: wa-srgv and wa-6cx36 "
          "(whatsapp_automation) are in_progress with a stale pilot:dispatched left over "
          "from a prior dispatch/escalation cycle, plus a current gate:needs-human* label "
          "— an earlier draft of this fix checked _is_flowing() before _classify() and "
          "left story:approved stuck on both forever; this guards against reintroducing "
          "that regression.")
    _bd_approved = lambda root: [_make_bead(
        "wa-046", labels=["story:approved", "pilot:dispatched", "gate:needs-human"])]
    st_pp = _reset()
    run_cycle(NOW, st_pp)
    # ga-gm5rv5: a bare gate:needs-human is not a product decision, so the destination is
    # the Mayor's turn (next-action:mayor), not the Athos's story:needs-human. What this
    # guard protects is unchanged: the bead IS routed and story:approved IS stripped.
    routed_pp = ("wa-046", "story:approved") in label_removes and \
                ("wa-046", "next-action:mayor") in label_adds and \
                ("wa-046", "story:needs-human") not in label_adds
    if routed_pp:
        _ok("(pp): stale-flowing + gate:needs-human → routed to next-action:mayor "
            "(story:approved finally stripped, matching the wa-srgv/wa-6cx36 fix; "
            "not story:needs-human — ga-gm5rv5)")
    else:
        _bad("(pp)", "expected routing to next-action:mayor despite pilot:dispatched — "
             "removes=%s adds=%s" % (label_removes, label_adds))

    # ── (qq) ga-zcb20: FLAG_REVIEW_LABEL bd write fails every cycle → local ──
    #        `flagged` state still suppresses every repeat after the first. Live
    #        repro: wa-ielq6 got 50+ byte-identical flag comments over ~2 days
    #        (07-16→18) at ~30min cadence — the bd label add was never
    #        succeeding, and the old gate (FLAG_REVIEW_LABEL not in labels) had
    #        no fallback, so it re-matched forever.
    print("\nScenario (qq): ga-zcb20 — FLAG_REVIEW_LABEL bd write fails every cycle → "
          "local state backstop still stops the repeat (was: reposted forever)")

    def _stub_label_add_always_fails(root, bid, label):
        return False  # simulate the bd write never landing, every single cycle

    _bd_label_add = _stub_label_add_always_fails
    _bd_approved = lambda root: [
        _make_bead("wa-ielq6", title="feat: warming chip via UIAutomator",
                   labels=["story:approved"])]
    st_qq = _reset()
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW)
    run_cycle(NOW, st_qq)
    first_count_qq = len([b for b, _ in comments if b == "wa-ielq6"])
    _reset_captures()
    # Same state dict across 3 more cycles spanning +90min; the bead's bd labels
    # never change (the label-add never actually took) — exactly the live
    # failure mode, not a one-off repeat.
    for _dt_min in (30, 60, 90):
        _read_pilot_log_lines = lambda dt=_dt_min: _pilot_recent_at(NOW + dt * 60)
        run_cycle(NOW + _dt_min * 60, st_qq)
    repeat_comments_qq = [b for b, _ in comments if b == "wa-ielq6"]
    _bd_label_add = _stub_label_add  # restore
    if first_count_qq >= 1 and len(repeat_comments_qq) == 0:
        _ok("(qq): label-add failure doesn't reopen the repost loop — local "
            "'flagged' state holds even with the bd label permanently missing")
    else:
        _bad("(qq)", "first_count=%d repeat_comments=%s" % (
             first_count_qq, repeat_comments_qq))

    print("\nScenario (rr): ga-tkcam — built branch exists → no starve alarm "
          "(mirrors pilot-dispatcher _filter_built)")
    _bd_approved = lambda root: [_make_bead("ga-rr1", age_min=0.1)]
    _bd_has_built_branch = lambda bid: bid == "ga-rr1"
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_rr = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_rr["first_seen_approved"]["ga-rr1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_rr)
    _bd_has_built_branch = None
    if not any("ga-rr1" in subj for subj, _ in mail_calls):
        _ok("(rr): built branch exists → no alarm")
    else:
        _bad("(rr)", "FALSELY alarmed on a built bead; mail_calls=%s" % mail_calls)

    print("\nScenario (ss): ga-lzxhi — built branch exists but this bead was "
          "NEVER individually dispatched (multi-bead branch shape: a sibling "
          "bead triggered the original dispatch, e.g. crew/digo/wa-4s4cc "
          "carrying commits for wa-miai9/wa-n2anz/wa-4s4cc/wa-2lt43 at once) "
          "→ STILL no starve alarm — _filter_built doesn't consult "
          "pilot.dispatched_at, so neither does this check (live repro: "
          "wa-4s4cc paged the Mayor 2x while digo-wa built it)")
    _bd_approved = lambda root: [_make_bead("ga-ss1", age_min=0.1)]
    _bd_has_built_branch = lambda bid: bid == "ga-ss1"
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_ss = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_ss["first_seen_approved"]["ga-ss1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_ss)
    _bd_has_built_branch = None
    if not any("ga-ss1" in subj for subj, _ in mail_calls):
        _ok("(ss): built branch, never individually dispatched → no alarm "
            "(ga-lzxhi fix)")
    else:
        _bad("(ss)", "FALSELY alarmed on a built-but-never-individually-"
             "dispatched bead — ga-lzxhi regressed; mail_calls=%s" % mail_calls)

    print("\nScenario (tt): falsification — NO built branch → STILL alarms "
          "(fix isn't over-permissive)")
    _bd_approved = lambda root: [_make_bead("ga-tt1", age_min=0.1)]
    _bd_has_built_branch = lambda bid: False
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_tt = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_tt["first_seen_approved"]["ga-tt1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_tt)
    _bd_has_built_branch = None
    if any("ga-tt1" in subj for subj, _ in mail_calls):
        _ok("(tt): no built branch → still alarms (fix isn't over-permissive)")
    else:
        _bad("(tt)", "FAILED to alarm on a genuinely starving, not-built "
             "bead — fix became over-permissive; mail_calls=%s" % mail_calls)

    print("\nScenario (uu): ga-6om6a RE-FIX — pilot:held + pilot:held-until:<PAST "
          "epoch> (expired) + no other signal → STILL alarms (mirrors "
          "_filter_candidates: an expired hold is NOT held)")
    _bd_approved = lambda root: [_make_bead(
        "ga-uu1", age_min=0.1,
        labels=["story:approved", "pilot:held",
                "pilot:held-until:%d" % int(NOW - 3600)])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_uu = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_uu["first_seen_approved"]["ga-uu1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_uu)
    if any("ga-uu1" in subj for subj, _ in mail_calls):
        _ok("(uu): pilot:held + EXPIRED held-until → still alarms "
            "(not permanently suppressed by bare label presence)")
    else:
        _bad("(uu)", "FAILED to alarm despite an expired hold; "
             "mail_calls=%s" % mail_calls)

    print("\nScenario (vv): ga-6om6a RE-FIX falsification — pilot:held + "
          "pilot:held-until:<FUTURE epoch> (not yet expired) → no alarm")
    _bd_approved = lambda root: [_make_bead(
        "ga-vv1", age_min=0.1,
        labels=["story:approved", "pilot:held",
                "pilot:held-until:%d" % int(NOW + 3600)])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_vv = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_vv["first_seen_approved"]["ga-vv1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_vv)
    if not any("ga-vv1" in subj for subj, _ in mail_calls):
        _ok("(vv): pilot:held + not-yet-expired held-until → no alarm")
    else:
        _bad("(vv)", "FALSELY alarmed despite an active, not-yet-expired hold; "
             "mail_calls=%s" % mail_calls)

    print("\nScenario (ww): ga-6om6a RE-FIX (ga-4aree accumulation shape) — "
          "MULTIPLE pilot:held-until labels, an older EXPIRED stamp listed "
          "BEFORE a newer still-valid one → must take the MAX/latest, not "
          "the first, → no alarm")
    _bd_approved = lambda root: [_make_bead(
        "ga-ww1", age_min=0.1,
        labels=["story:approved", "pilot:held",
                "pilot:held-until:%d" % int(NOW - 3600),
                "pilot:held-until:%d" % int(NOW + 3600)])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_ww = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_ww["first_seen_approved"]["ga-ww1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_ww)
    if not any("ga-ww1" in subj for subj, _ in mail_calls):
        _ok("(ww): stale+fresh held-until labels together → takes the MAX, "
            "no alarm (ga-4aree regression guard)")
    else:
        _bad("(ww)", "FALSELY alarmed — took the FIRST held-until label "
             "instead of the MAX/latest; mail_calls=%s" % mail_calls)

    # ga-80yi6w: the Pilot (ga-0eib9f) treats a FUTURE pilot:held-until:<epoch> as a
    # hold BY ITSELF — no pilot:held needed. This reconciler used to return "not held"
    # the moment pilot:held was absent, so ga-mhe7x7 (held-until 18/10, deliberately)
    # alarmed "STILL starving 3208min". Four scenarios pin the four label shapes the
    # Pilot's _filter_candidates distinguishes when pilot:held is ABSENT.
    print("\nScenario (ga-80yi6w-a): pilot:held-until:<FUTURE> ALONE (no pilot:held) "
          "→ no alarm (the Pilot holds it; ga-mhe7x7 / ps-0gsi / wa-haoxnx repro)")
    _bd_approved = lambda root: [_make_bead(
        "ga-hu1", age_min=0.1,
        labels=["story:approved", "pilot:held-until:%d" % int(NOW + 3600)])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_hu1 = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_hu1["first_seen_approved"]["ga-hu1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_hu1)
    if not any("ga-hu1" in subj for subj, _ in mail_calls):
        _ok("(ga-80yi6w-a): held-until:<future> alone → no alarm")
    else:
        _bad("(ga-80yi6w-a)", "FALSELY alarmed a bead the Pilot holds by its "
             "future held-until alone; mail_calls=%s" % mail_calls)

    print("\nScenario (ga-80yi6w-b): pilot:held-until:<PAST> ALONE (no pilot:held) → "
          "STILL alarms (an expired stamp is not a hold; fix is not over-permissive)")
    _bd_approved = lambda root: [_make_bead(
        "ga-hu2", age_min=0.1,
        labels=["story:approved", "pilot:held-until:%d" % int(NOW - 3600)])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_hu2 = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_hu2["first_seen_approved"]["ga-hu2"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_hu2)
    if any("ga-hu2" in subj for subj, _ in mail_calls):
        _ok("(ga-80yi6w-b): expired held-until alone → still alarms")
    else:
        _bad("(ga-80yi6w-b)", "FAILED to alarm on a bead whose only hold stamp is "
             "expired — fix became over-permissive; mail_calls=%s" % mail_calls)

    print("\nScenario (ga-80yi6w-c): pilot:held-until:<UNREADABLE> ALONE (no "
          "pilot:held) → no alarm (cannot tell → INERT, same as the Pilot)")
    _bd_approved = lambda root: [_make_bead(
        "ga-hu3", age_min=0.1,
        labels=["story:approved", "pilot:held-until:soon"])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_hu3 = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_hu3["first_seen_approved"]["ga-hu3"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_hu3)
    if not any("ga-hu3" in subj for subj, _ in mail_calls):
        _ok("(ga-80yi6w-c): unreadable held-until alone → no alarm (inert under doubt)")
    else:
        _bad("(ga-80yi6w-c)", "alarmed on an unreadable held-until stamp the Pilot "
             "treats as a hold; mail_calls=%s" % mail_calls)

    print("\nScenario (ga-80yi6w-d): epoch shapes the Pilot's ^[0-9]+\\z rejects "
          "(\"-5\", \"+5\", \" 5\", \"5_0\") are UNREADABLE, not epochs — Python's "
          "int() would have read them as numbers")
    _shape_bad = []
    for _shape in ("-5", "+9999999999", " 9999999999", "9_9_9_9_9_9_9_9_9_9", ""):
        if _pilot_still_held_reason(
                ["story:approved", "pilot:held-until:" + _shape], NOW) is None:
            _shape_bad.append(_shape)
        # …and with pilot:held present, an unreadable-only stamp stays an indefinite hold
        if _pilot_still_held_reason(
                ["story:approved", "pilot:held", "pilot:held-until:" + _shape],
                NOW) is None:
            _shape_bad.append("pilot:held+" + _shape)
    if not _shape_bad:
        _ok("(ga-80yi6w-d): non-[0-9]+ epochs are unreadable → held, with or "
            "without pilot:held")
    else:
        _bad("(ga-80yi6w-d)", "treated these as an expired/absent hold: %r" % _shape_bad)

    print("\nScenario (xx): ga-6om6a — pilot:refused-reason:<slug> (the "
          "PERMANENT audit label inflight-reclaim-guard.py promotes "
          "pool:refused[:reason] into, ga-uvfs6) → no alarm")
    _bd_approved = lambda root: [_make_bead(
        "ga-xx1", age_min=0.1,
        labels=["story:approved", "pilot:refused-reason:oracle-named-executor"])]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_xx = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_xx["first_seen_approved"]["ga-xx1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_xx)
    if not any("ga-xx1" in subj for subj, _ in mail_calls):
        _ok("(xx): pilot:refused-reason:* → no alarm")
    else:
        _bad("(xx)", "FALSELY alarmed despite pilot:refused-reason:*; "
             "mail_calls=%s" % mail_calls)

    print("\nScenario (ga-32u6s-a): stranded unmerged crew/fix branch, idle past "
          "BRANCH_STRANDED_STALE_HOURS, unassigned → branch-stranded alert fires "
          "(NOT the generic 'dispatch failing' alarm) — wa-juety repro")
    _bd_approved = lambda root: [_make_bead("ga-bsa1", age_min=0.1)]
    _bd_branch_stranded = lambda bid: (
        ("/Users/athos/gt/whatsapp_automation", "refs/remotes/origin/crew/wa-worker/ga-bsa1", 6.2)
        if bid == "ga-bsa1" else None)
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_bsa = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_bsa["first_seen_approved"]["ga-bsa1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_bsa)
    _bd_branch_stranded = None
    bsa_mail = [(subj, body) for subj, body in mail_calls if "ga-bsa1" in subj]
    bsa_stranded_subject = any("UNMERGED BUILD BRANCH" in subj for subj, _ in bsa_mail)
    bsa_generic_subject = any("dispatch failing" in subj for subj, _ in bsa_mail)
    bsa_labeled = ("ga-bsa1", "pilot:orphan-branch") in label_adds
    bsa_state_recorded = "ga-bsa1" in st_bsa.get("branch_stranded", {})
    if bsa_stranded_subject and not bsa_generic_subject and bsa_labeled and bsa_state_recorded:
        _ok("(ga-32u6s-a): stranded branch → branch-stranded alert (not generic starve), "
            "pilot:orphan-branch labeled, state recorded")
    else:
        _bad("(ga-32u6s-a)", "stranded_subject=%s generic_subject=%s labeled=%s "
             "state_recorded=%s mail_calls=%s label_adds=%s" % (
             bsa_stranded_subject, bsa_generic_subject, bsa_labeled, bsa_state_recorded,
             bsa_mail, label_adds))

    print("\nScenario (ga-32u6s-b) falsification: no branch signal at all "
          "(_branch_stranded_reason → None) → STILL alarms via the generic starve "
          "path — the new check must not swallow a genuine dispatch-failing case")
    _bd_approved = lambda root: [_make_bead("ga-bsb1", age_min=0.1)]
    _bd_branch_stranded = lambda bid: None
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_bsb = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_bsb["first_seen_approved"]["ga-bsb1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_bsb)
    _bd_branch_stranded = None
    if any("ga-bsb1" in subj and "dispatch failing" in subj for subj, _ in mail_calls):
        _ok("(ga-32u6s-b): no branch signal → still alarms via the generic path "
            "(fix isn't over-permissive)")
    else:
        _bad("(ga-32u6s-b)", "FAILED to alarm a genuinely starving bead with no branch "
             "signal; mail_calls=%s" % mail_calls)

    print("\nScenario (ga-32u6s-c): bead ALREADY carries pilot:orphan-branch (applied "
          "by this check on a prior cycle, OR by pilot-dispatcher.sh's own ga-8jxe1 "
          "classifier — shared label vocabulary) → skip re-alert entirely, even "
          "though the branch probe would still report stranded if consulted")
    _bd_approved = lambda root: [_make_bead(
        "ga-bsc1", age_min=0.1, labels=["story:approved", "pilot:orphan-branch"])]
    _bd_branch_stranded = lambda bid: (
        ("/Users/athos/gt/whatsapp_automation", "refs/heads/fix/ga-bsc1-slug", 10.0)
        if bid == "ga-bsc1" else None)
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_bsc = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_bsc["first_seen_approved"]["ga-bsc1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_bsc)
    _bd_branch_stranded = None
    if not any("ga-bsc1" in subj for subj, _ in mail_calls):
        _ok("(ga-32u6s-c): pilot:orphan-branch already present → no re-alert "
            "(idempotent vs. ga-8jxe1's shared label vocabulary)")
    else:
        _bad("(ga-32u6s-c)", "FALSELY re-alerted on an already-flagged bead; "
             "mail_calls=%s" % mail_calls)

    print("\nScenario (ga-32u6s-d): branch-stranded alert does not repeat across "
          "cycles for the same bead — local state backstop, mirrors "
          "_alarm_reclaim_exhausted's one-time-only shape (scenario (t))")
    _bd_approved = lambda root: [_make_bead("ga-bsd1", age_min=0.1)]
    _bd_branch_stranded = lambda bid: (
        ("/Users/athos/gt/whatsapp_automation", "refs/remotes/origin/crew/wa-worker/ga-bsd1", 6.2)
        if bid == "ga-bsd1" else None)
    _read_pilot_log_lines = lambda: _pilot_recent()
    st_bsd = {"routed": {}, "alarmed": {}, "first_seen_approved": {}, "flagged": {}}
    st_bsd["first_seen_approved"]["ga-bsd1"] = NOW - (_STARVE + 5) * 60
    _reset_captures()
    run_cycle(NOW, st_bsd)
    first_cycle_count = len([s for s, _ in mail_calls if "ga-bsd1" in s])
    _reset_captures()
    # +1h, same state dict, branch still stranded. Re-derive the pilot-alive log line
    # at the NEW now (_pilot_recent_at, not _pilot_recent) — see that helper's docstring:
    # a frozen-at-NOW line would read as pilot-dead an hour later and suppress the alarm
    # for the WRONG reason, making this assertion pass even with a broken idempotency guard.
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 3600)
    run_cycle(NOW + 3600, st_bsd)
    _bd_branch_stranded = None
    second_cycle_count = len([s for s, _ in mail_calls if "ga-bsd1" in s])
    if first_cycle_count == 1 and second_cycle_count == 0:
        _ok("(ga-32u6s-d): branch-stranded alert fires once, never repeats for the "
            "same bead across later cycles")
    else:
        _bad("(ga-32u6s-d)", "first_cycle_count=%d second_cycle_count=%d" % (
             first_cycle_count, second_cycle_count))

    # ── gate-queue backlog suppression (ga-dbfm9) ─────────────────────────────
    def _gate_log_fixture(verdict_epochs, filler_before=True):
        """Fake quality-gate-dispatcher.log lines: one 'Gate run complete ...
        verdict=' line per epoch in verdict_epochs, plus (if filler_before) one
        OLD non-matching line at NOW-2h so _gate_queue_throughput's reach-back
        completeness check is satisfied without the fixture needing to straddle
        the exact 1h window boundary itself."""
        lines = []
        if filler_before:
            old_ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(NOW - 2 * 3600))
            lines.append("%s [quality-gate-dispatcher] unrelated log line" % old_ts)
        for e in verdict_epochs:
            ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(e))
            lines.append("%s [quality-gate-dispatcher] === Gate run complete: "
                          "gate_run=ga-wisp-x branch=crew/x verdict=PASS elapsed=1s ==="
                          % ts)
        return lines

    print("\nScenario (ga-dbfm9-a): gate queue backlog (depth=30, throughput=5/h) "
          "projects a wait > bead age → starve alarm SUPPRESSED")
    gate_queue_backlog._bd_gate_queue_markers = lambda: [{"id": "ga-wisp-%d" % i} for i in range(30)]
    gate_queue_backlog._read_gate_log_lines = lambda: _gate_log_fixture([NOW - i * 600 for i in range(5)])
    _bd_approved = lambda root: [_make_bead("hq-042", age_min=_STARVE + 5.0)]  # 25min old
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-042"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    if not mail_calls and not notify_calls:
        _ok("(ga-dbfm9-a): depth=30/throughput=5.0/h projects ~360min wait > "
            "bead age 25min → starve alarm suppressed")
    else:
        _bad("(ga-dbfm9-a)", "mail_calls=%s notify_calls=%s" % (mail_calls, notify_calls))

    print("\nScenario (ga-dbfm9-b): falsification — small backlog (depth=1, "
          "throughput=5/h) does NOT explain the wait → STILL alarms; body carries "
          "measured depth+throughput+projected drain (AC1)")
    gate_queue_backlog._bd_gate_queue_markers = lambda: [{"id": "ga-wisp-only"}]
    gate_queue_backlog._read_gate_log_lines = lambda: _gate_log_fixture([NOW - i * 600 for i in range(5)])
    _bd_approved = lambda root: [_make_bead("hq-043", age_min=_STARVE + 5.0)]  # 25min old
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-043"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    body_b = next((b for s, b in mail_calls if "hq-043" in s), None)
    has_depth_b = body_b is not None and "1 marker(s)" in body_b
    has_tp_b = body_b is not None and "5.0 verdict(s)/h" in body_b
    has_drain_b = body_b is not None and "projected drain" in body_b
    if body_b is not None and has_depth_b and has_tp_b and has_drain_b:
        _ok("(ga-dbfm9-b): depth=1/throughput=5.0/h projects ~12min wait <= bead "
            "age 25min → alarm fires; body shows depth+throughput+projected drain")
    else:
        _bad("(ga-dbfm9-b)", "body=%r" % (body_b,))

    print("\nScenario (ga-dbfm9-c): both queue measurements fail (depth query "
          "errors, log unreadable) → STILL alarms, body says COULD NOT MEASURE "
          "(never silent, never a fabricated 0 — root-class:error-vs-empty, AC4)")
    gate_queue_backlog._bd_gate_queue_markers = lambda: None   # simulated query error
    gate_queue_backlog._read_gate_log_lines = lambda: []       # simulated unreadable/empty log
    _bd_approved = lambda root: [_make_bead("hq-044", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-044"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    body_c = next((b for s, b in mail_calls if "hq-044" in s), None)
    if body_c is not None and "COULD NOT MEASURE" in body_c and "0 marker" not in body_c:
        _ok("(ga-dbfm9-c): unmeasurable queue → alarm STILL fires (not silenced) "
            "with an honest 'COULD NOT MEASURE' note, not a fabricated 0")
    else:
        _bad("(ga-dbfm9-c)", "body=%r" % (body_c,))

    print("\nScenario (ga-dbfm9-d): confirmed EMPTY gate queue (depth=0) → STILL "
          "alarms regardless of throughput (empty queue never explains a wait)")
    gate_queue_backlog._bd_gate_queue_markers = lambda: []     # confirmed empty, not an error
    gate_queue_backlog._read_gate_log_lines = lambda: _gate_log_fixture([NOW - i * 150 for i in range(20)])
    _bd_approved = lambda root: [_make_bead("hq-045", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-045"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    if any("hq-045" in subj for subj, _ in mail_calls):
        _ok("(ga-dbfm9-d): depth=0 (confirmed empty) → alarm still fires, high "
            "throughput does not create a false suppression")
    else:
        _bad("(ga-dbfm9-d)", "mail_calls=%s" % (mail_calls,))

    print("\nScenario (ga-dbfm9-e): throughput=0 measured (stalled gate) + depth=10 "
          "→ STILL alarms, no division-by-zero crash")
    gate_queue_backlog._bd_gate_queue_markers = lambda: [{"id": "ga-wisp-%d" % i} for i in range(10)]
    gate_queue_backlog._read_gate_log_lines = lambda: _gate_log_fixture([])  # filler only, zero verdicts
    _bd_approved = lambda root: [_make_bead("hq-046", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-046"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    body_e = next((b for s, b in mail_calls if "hq-046" in s), None)
    if body_e is not None and "0 verdict(s)/h" in body_e:
        _ok("(ga-dbfm9-e): throughput=0.0/h (measured, stalled gate) + depth=10 → "
            "alarm still fires (undefined projection ≠ suppression), no crash")
    else:
        _bad("(ga-dbfm9-e)", "mail_calls=%s body=%r" % (mail_calls, body_e))

    # Restore the neutral hermetic defaults so later scenarios (which don't
    # exercise the gate-queue feature) are unaffected by the last fixture
    # above. `None` would silently un-stub the seam and fall through to
    # gate_queue_backlog's own real _sh (GATE-FEEDBACK, ga-ahn3v attempt 1) —
    # restore to the same `lambda: []` neutral default set at selftest setup,
    # not to `None`.
    gate_queue_backlog._bd_gate_queue_markers = lambda: []
    gate_queue_backlog._read_gate_log_lines = lambda: []

    # ── pilot dispatch-queue position suppression (ga-tky97) ─────────────────
    print("\nScenario (ga-tky97-a): bead queued behind 3 higher-precedence "
          "items in the Pilot's own dispatch queue → starve alarm SUPPRESSED "
          "(the ga-m3n1x 3x false-positive shape, AC1)")
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
        "ttl_seconds": 600,
        "count": 4,
        "items": [
            {"id": "ga-ub8yq", "priority": 0},
            {"id": "wa-q6rbe", "priority": 1},
            {"id": "ga-zkxdw", "priority": 1},
            {"id": "hq-070", "priority": 2},
        ],
    }
    _bd_approved = lambda root: [_make_bead("hq-070", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-070"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    if not mail_calls and not notify_calls:
        _ok("(ga-tky97-a): bead at position 4/4 (3 higher-precedence items "
            "ahead) in the Pilot's own queue → starve alarm suppressed")
    else:
        _bad("(ga-tky97-a)", "mail_calls=%s notify_calls=%s" % (mail_calls, notify_calls))

    print("\nScenario (ga-tky97-b): falsification (AC2) — bead absent from a "
          "FRESH dispatch queue → STILL alarms (must not become a false negative)")
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "ga-someone-else", "priority": 1}],
    }
    _bd_approved = lambda root: [_make_bead("hq-071", age_min=_STARVE + 5.0)]
    st = _reset()
    st["first_seen_approved"]["hq-071"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    body_tky_b = next((b for s, b in mail_calls if "hq-071" in s), None)
    if body_tky_b is not None and "NOT found among 1 dispatchable" in body_tky_b:
        _ok("(ga-tky97-b): bead absent from a fresh queue → alarm STILL fires; "
            "body notes it wasn't found (possible real filter/query bug)")
    else:
        _bad("(ga-tky97-b)", "mail_calls=%s body=%r" % (mail_calls, body_tky_b))

    print("\nScenario (ga-tky97-c): falsification — bead is FIRST in the "
          "queue (index 0, nothing ahead) → STILL alarms")
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "hq-072", "priority": 1}],
    }
    _bd_approved = lambda root: [_make_bead("hq-072", age_min=_STARVE + 5.0)]
    st = _reset()
    st["first_seen_approved"]["hq-072"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    body_tky_c = next((b for s, b in mail_calls if "hq-072" in s), None)
    if body_tky_c is not None and "bead is FIRST" in body_tky_c:
        _ok("(ga-tky97-c): bead first in queue, nothing ahead → alarm STILL "
            "fires (this signal has nothing to explain the wait with)")
    else:
        _bad("(ga-tky97-c)", "mail_calls=%s body=%r" % (mail_calls, body_tky_c))

    print("\nScenario (ga-tky97-d): AC3 — pilot-dispatchable.json missing/"
          "stale/unreadable → STILL alarms, body says COULD NOT READ / "
          "UNCERTAIN (never trusts an unmeasured queue, root-class:error-vs-empty)")
    _read_pilot_dispatchable_file = lambda: None   # simulated missing/stale/unreadable
    _bd_approved = lambda root: [_make_bead("hq-073", age_min=_STARVE + 5.0)]
    st = _reset()
    st["first_seen_approved"]["hq-073"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    body_tky_d = next((b for s, b in mail_calls if "hq-073" in s), None)
    if body_tky_d is not None and "COULD NOT READ" in body_tky_d and "UNCERTAIN" in body_tky_d:
        _ok("(ga-tky97-d): unreadable dispatch queue → alarm STILL fires, "
            "body honestly says COULD NOT READ / UNCERTAIN, never fabricates "
            "a position")
    else:
        _bad("(ga-tky97-d)", "mail_calls=%s body=%r" % (mail_calls, body_tky_d))

    print("\nScenario (ga-tky97-e): AC4 — a second, still-unsuppressed repeat "
          "alarm reports the queue-position delta since the previous alarm, "
          "not just a bare repeat count")
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "ga-someone-else", "priority": 1}],   # hq-074 absent
    }
    _bd_approved = lambda root: [_make_bead("hq-074", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-074"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)   # alarm #1 — bead absent from queue, qpos=QPOS_ABSENT recorded
    first_body_e = next((b for s, b in mail_calls if "hq-074" in s), None)
    # Second cycle >1h later (past the AC3 1h escalation tier): hq-074 now
    # appears at the FRONT of a fresh queue — still not suppressed (index 0),
    # so alarm #2 fires; its body should say what changed since alarm #1.
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW + 3700)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "hq-074", "priority": 1}],
    }
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 3700)
    _reset_captures()
    run_cycle(NOW + 3700, st)
    second_body_e = next((b for s, b in mail_calls if "hq-074" in s), None)
    if (first_body_e is not None and "NOT found among 1 dispatchable" in first_body_e
            and second_body_e is not None
            and "changed from not found in queue to front of queue" in second_body_e):
        _ok("(ga-tky97-e): repeat alarm #2 reports the queue-status delta "
            "('not found' → 'front of queue') since alarm #1, not just a "
            "bare repeat count")
    else:
        _bad("(ga-tky97-e)", "first_body=%r second_body=%r" % (first_body_e, second_body_e))

    # (ga-tky97-f) hermetic-selftest-cannot-test-the-bootstrap-it-stubs class:
    # every scenario above bypasses _read_pilot_dispatchable()'s ACTUAL file
    # I/O + UTC-epoch math via the _read_pilot_dispatchable_file seam — a bug
    # in that real parsing logic (e.g. a local-time-vs-UTC mistake) would ship
    # with every scenario above still green. Un-stub the seam and exercise the
    # real function against a genuine file on disk.
    print("\nScenario (ga-tky97-f): REAL _read_pilot_dispatchable() (seam OFF) "
          "— a genuinely fresh file parses correctly, a stale one (past its "
          "own ttl_seconds) returns None, a missing file returns None")
    _read_pilot_dispatchable_file = None   # un-stub — force the real function body
    _tmp_pd_path = "/tmp/arc-selftest-pilot-dispatchable-%d.json" % os.getpid()
    _real_pd_const = PILOT_DISPATCHABLE_FILE
    globals()["PILOT_DISPATCHABLE_FILE"] = _tmp_pd_path
    _fresh_gen = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - 60))    # 1min old
    _stale_gen = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - 700))   # 11.67min old
    with open(_tmp_pd_path, "w") as _f:
        json.dump({"generated_at": _fresh_gen, "ttl_seconds": 600, "count": 1,
                    "items": [{"id": "hq-099", "priority": 1}]}, _f)
    fresh_result = _read_pilot_dispatchable(NOW)
    with open(_tmp_pd_path, "w") as _f:
        json.dump({"generated_at": _stale_gen, "ttl_seconds": 600, "count": 1,
                    "items": [{"id": "hq-099", "priority": 1}]}, _f)
    stale_result = _read_pilot_dispatchable(NOW)
    os.remove(_tmp_pd_path)
    missing_result = _read_pilot_dispatchable(NOW)
    globals()["PILOT_DISPATCHABLE_FILE"] = _real_pd_const
    fresh_ok = (fresh_result is not None
                and fresh_result.get("items") == [{"id": "hq-099", "priority": 1}])
    stale_ok = stale_result is None
    missing_ok = missing_result is None
    if fresh_ok and stale_ok and missing_ok:
        _ok("(ga-tky97-f): REAL file I/O — fresh file (1min old, ttl=600s) "
            "parses correctly; stale file (11.67min old, ttl=600s) → None; "
            "missing file → None (never silently trusts unmeasured data)")
    else:
        _bad("(ga-tky97-f)", "fresh_result=%r stale_result=%r missing_result=%r" % (
             fresh_result, stale_result, missing_result))

    # (ga-abfcdz-a) the reader's bare None collapses absent/malformed/stale —
    # this proves the COMPANION classifier tells them apart via REAL file I/O
    # (both seams off, mirroring ga-tky97-f's own methodology exactly), not
    # just via a mocked seam.
    print("\nScenario (ga-abfcdz-a): REAL _pilot_dispatchable_unreadable_reason() "
          "(both seams OFF) — absent/malformed/stale classified DISTINCTLY, "
          "never collapsed to one value")
    _read_pilot_dispatchable_file = None      # un-stub (mirrors ga-tky97-f)
    _pilot_dispatchable_reason_file = None    # un-stub — force the real function body
    _tmp_pdr_path = "/tmp/arc-selftest-pilot-dispatchable-reason-%d.json" % os.getpid()
    _real_pdr_const = PILOT_DISPATCHABLE_FILE
    globals()["PILOT_DISPATCHABLE_FILE"] = _tmp_pdr_path
    if os.path.exists(_tmp_pdr_path):
        os.remove(_tmp_pdr_path)
    absent_reason = _pilot_dispatchable_unreadable_reason(NOW)
    with open(_tmp_pdr_path, "w") as _f:
        _f.write("{not valid json at all")
    malformed_reason = _pilot_dispatchable_unreadable_reason(NOW)
    with open(_tmp_pdr_path, "w") as _f:
        json.dump({"generated_at": _stale_gen, "ttl_seconds": 600, "count": 0,
                    "items": []}, _f)
    stale_reason = _pilot_dispatchable_unreadable_reason(NOW)
    os.remove(_tmp_pdr_path)
    globals()["PILOT_DISPATCHABLE_FILE"] = _real_pdr_const
    if absent_reason == "absent" and malformed_reason == "malformed" and stale_reason == "stale":
        _ok("(ga-abfcdz-a): REAL file I/O correctly classifies all 3 distinctly "
            "— absent=%r malformed=%r stale=%r (never the same value)" % (
            absent_reason, malformed_reason, stale_reason))
    else:
        _bad("(ga-abfcdz-a)", "absent_reason=%r malformed_reason=%r stale_reason=%r "
             "(want 'absent'/'malformed'/'stale')" % (
             absent_reason, malformed_reason, stale_reason))

    # (ga-abfcdz-b) the actual human-facing text must differ too, not just the
    # internal reason value — this is what a reviewer/Mayor reading the mail
    # body or the cycle log actually sees.
    print("\nScenario (ga-abfcdz-b): _pilot_queue_body_line renders DISTINCT "
          "text for absent vs stale — no longer the same 'missing/stale/"
          "unreadable' phrase for both (ga-abfcdz)")
    _pilot_dispatchable_reason_file = lambda: "absent"
    absent_body = _pilot_queue_body_line("some-bead", None, NOW)
    _pilot_dispatchable_reason_file = lambda: "stale"
    stale_body = _pilot_queue_body_line("some-bead", None, NOW)
    _pilot_dispatchable_reason_file = None
    if (absent_body != stale_body
            and "MISSING" in absent_body and "STALE" in stale_body
            and "COULD NOT READ" in absent_body and "COULD NOT READ" in stale_body
            and "UNCERTAIN" in absent_body and "UNCERTAIN" in stale_body):
        _ok("(ga-abfcdz-b): absent and stale render DISTINCT body text (absent "
            "says MISSING, stale says STALE) while both keep the stable "
            "'COULD NOT READ'/'UNCERTAIN' substrings older callers key off of")
    else:
        _bad("(ga-abfcdz-b)", "absent_body=%r stale_body=%r" % (absent_body, stale_body))

    # (ga-tky97-g..j) GATE-FEEDBACK fix (attempt 1 FAIL): qpos=None used to mean
    # both ABSENT (queue read fine, bead not in it) and UNREADABLE (queue snapshot
    # itself failed this cycle) — a delta comparing two such Nones could assert
    # "unchanged" across a cycle that was never actually measured. These four
    # scenarios are the falsifiable AC from the Mayor's fix spec: the three
    # UNREADABLE-involved transitions must never claim unchanged/changed, and the
    # one all-measured transition (ABSENT -> ABSENT) still must.
    print("\nScenario (ga-tky97-g): GATE-FEEDBACK fix — previous cycle's queue was "
          "UNREADABLE, current cycle confirms the bead absent from a fresh read → "
          "delta must NOT claim unchanged/changed (previous side was never measured)")
    _read_pilot_dispatchable_file = lambda: None   # cycle 1: unreadable
    _bd_approved = lambda root: [_make_bead("hq-075", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-075"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)   # alarm #1 — dispatchable unreadable, qpos=QPOS_UNREADABLE recorded
    first_body_g = next((b for s, b in mail_calls if "hq-075" in s), None)
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW + 3700)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "ga-someone-else", "priority": 1}],   # hq-075 confirmed absent
    }
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 3700)
    _reset_captures()
    run_cycle(NOW + 3700, st)   # alarm #2 — queue now readable, bead confirmed absent
    second_body_g = next((b for s, b in mail_calls if "hq-075" in s), None)
    if (first_body_g is not None and "COULD NOT READ" in first_body_g
            and second_body_g is not None
            and "not comparable" in second_body_g
            and "previous cycle" in second_body_g
            and "unchanged" not in second_body_g and "changed from" not in second_body_g):
        _ok("(ga-tky97-g): prev cycle unreadable, current confirmed-absent → "
            "delta says not-comparable instead of fabricating unchanged/changed")
    else:
        _bad("(ga-tky97-g)", "first_body=%r second_body=%r" % (first_body_g, second_body_g))

    print("\nScenario (ga-tky97-h): GATE-FEEDBACK fix — THE EXACT REVIEWER REPRO: "
          "previous cycle confirmed the bead absent from a readable queue, current "
          "cycle's queue is UNREADABLE → the same mail body must not say both "
          "'COULD NOT READ ... UNCERTAIN' and 'Since last alarm: unchanged'")
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "ga-someone-else", "priority": 1}],   # hq-076 confirmed absent
    }
    _bd_approved = lambda root: [_make_bead("hq-076", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-076"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)   # alarm #1 — confirmed absent, qpos=QPOS_ABSENT recorded
    first_body_h = next((b for s, b in mail_calls if "hq-076" in s), None)
    _read_pilot_dispatchable_file = lambda: None   # cycle 2: unreadable
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 3700)
    _reset_captures()
    run_cycle(NOW + 3700, st)   # alarm #2 — dispatchable unreadable this cycle
    second_body_h = next((b for s, b in mail_calls if "hq-076" in s), None)
    if (first_body_h is not None and "NOT found among 1 dispatchable" in first_body_h
            and second_body_h is not None
            and "COULD NOT READ" in second_body_h
            and "not comparable" in second_body_h
            and "this cycle" in second_body_h
            and "unchanged" not in second_body_h and "changed from" not in second_body_h):
        _ok("(ga-tky97-h): prev confirmed-absent, current unreadable → same "
            "message never pairs COULD NOT READ with a continuity claim")
    else:
        _bad("(ga-tky97-h)", "first_body=%r second_body=%r" % (first_body_h, second_body_h))

    print("\nScenario (ga-tky97-i): GATE-FEEDBACK fix — BOTH the previous and "
          "current cycle's queue were UNREADABLE → delta must NOT claim "
          "unchanged/changed (neither side was ever measured)")
    _read_pilot_dispatchable_file = lambda: None
    _bd_approved = lambda root: [_make_bead("hq-077", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-077"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)   # alarm #1 — unreadable
    first_body_i = next((b for s, b in mail_calls if "hq-077" in s), None)
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 3700)
    _reset_captures()
    run_cycle(NOW + 3700, st)   # alarm #2 — still unreadable
    second_body_i = next((b for s, b in mail_calls if "hq-077" in s), None)
    if (first_body_i is not None and "COULD NOT READ" in first_body_i
            and second_body_i is not None
            and "COULD NOT READ" in second_body_i
            and "not comparable" in second_body_i
            and "previous cycle and this cycle" in second_body_i
            and "unchanged" not in second_body_i and "changed from" not in second_body_i):
        _ok("(ga-tky97-i): both cycles unreadable → delta names both sides as "
            "not comparable, never fabricates continuity")
    else:
        _bad("(ga-tky97-i)", "first_body=%r second_body=%r" % (first_body_i, second_body_i))

    print("\nScenario (ga-tky97-j): GATE-FEEDBACK fix guard — both the previous "
          "AND current cycle confirm the bead absent from a freshly-read queue → "
          "delta MUST still say 'unchanged' (both sides were actually measured; "
          "the fix must not overcorrect into treating every non-int qpos as "
          "incomparable)")
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "ga-someone-else", "priority": 1}],   # hq-078 confirmed absent
    }
    _bd_approved = lambda root: [_make_bead("hq-078", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["hq-078"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)   # alarm #1 — confirmed absent
    first_body_j = next((b for s, b in mail_calls if "hq-078" in s), None)
    _read_pilot_dispatchable_file = lambda: {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW + 3700)),
        "ttl_seconds": 600,
        "count": 1,
        "items": [{"id": "ga-someone-else", "priority": 1}],   # still absent
    }
    _read_pilot_log_lines = lambda: _pilot_recent_at(NOW + 3700)
    _reset_captures()
    run_cycle(NOW + 3700, st)   # alarm #2 — still confirmed absent
    second_body_j = next((b for s, b in mail_calls if "hq-078" in s), None)
    if (first_body_j is not None and "NOT found among 1 dispatchable" in first_body_j
            and second_body_j is not None
            and "unchanged (not found in queue)" in second_body_j):
        _ok("(ga-tky97-j): both cycles confirm absence (measured, not unreadable) "
            "→ delta correctly says 'unchanged' — fix doesn't overcorrect into "
            "blanket uncertainty")
    else:
        _bad("(ga-tky97-j)", "first_body=%r second_body=%r" % (first_body_j, second_body_j))

    # Restore the neutral hermetic default so later scenarios (which don't
    # exercise the pilot-queue-position feature) are unaffected.
    _read_pilot_dispatchable_file = lambda: None

    print("\nScenario (ga-32u6s-e) gate-fix-1 regression guard: unresolvable "
          "`git merge-base --is-ancestor` (r is None, or returncode not in (0,1) e.g. "
          "128 for a missing origin/main ref) must fail OPEN — calls the REAL "
          "_real_branch_stranded_reason() directly (bypassing the _bd_branch_stranded "
          "stub scenarios a-d rely on), the exact path the gate reviewer's own repro "
          "exercised")
    _real_sh = _sh
    _real_ownership_repos = _OWNERSHIP_REPOS
    _OWNERSHIP_REPOS = ["/tmp"]  # any real dir — _sh is faked below, no real git runs
    # ga-3ebneo: the probe reads the shared branch list; pin it so this scenario does not depend on
    # whether the live Pilot's delivery-branch-patterns.sh resolves in the environment it runs in.
    _real_dbp = _bd_delivery_branch_prefixes
    _bd_delivery_branch_prefixes = lambda: ["fix", "feat", "feature", "refactor", "docs", "chore", "test"]
    OLD_EPOCH_E = int(NOW) - 30 * 86400  # 30d old — well past BRANCH_STRANDED_STALE_HOURS,
                                          # so a code path that WRONGLY proceeds past the
                                          # merge-base check reaches a "stranded" verdict
                                          # instead of silently no-oping into the same None

    def _fake_sh_e_none(args, timeout=20):
        if "for-each-ref" in args:
            return subprocess.CompletedProcess(
                args=args, returncode=0, stdout="refs/heads/fix/ga-eee1-slug\n")
        if "merge-base" in args:
            return None  # _sh's own except-Exception shape (subprocess timeout/error)
        if "log" in args:
            return subprocess.CompletedProcess(
                args=args, returncode=0, stdout="%d\n" % OLD_EPOCH_E)
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="")

    _sh = _fake_sh_e_none
    # Non-vacuity guard (ga-3ebneo): "returns None" below only proves fail-OPEN if the probe really
    # matched the fake's ref first — an unreadable branch list would also end in None.
    matched_e = _matched_built_branch_ref("ga-eee1")
    res_e_none = _real_branch_stranded_reason("ga-eee1")

    def _fake_sh_e_128(args, timeout=20):
        if "for-each-ref" in args:
            return subprocess.CompletedProcess(
                args=args, returncode=0, stdout="refs/heads/fix/ga-eee2-slug\n")
        if "merge-base" in args:
            return subprocess.CompletedProcess(
                args=args, returncode=128, stdout="", stderr="fatal: no such ref 'origin/main'")
        if "log" in args:
            return subprocess.CompletedProcess(
                args=args, returncode=0, stdout="%d\n" % OLD_EPOCH_E)
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="")

    _sh = _fake_sh_e_128
    res_e_128 = _real_branch_stranded_reason("ga-eee2")

    _sh = _real_sh
    _OWNERSHIP_REPOS = _real_ownership_repos
    _bd_delivery_branch_prefixes = _real_dbp
    if matched_e != ("/tmp", "refs/heads/fix/ga-eee1-slug"):
        _bad("(ga-32u6s-e)", "VACUOUS — the probe did not match the fake's ref (%r), so the "
             "fail-open assertion below proves nothing" % (matched_e,))
    if res_e_none is None and res_e_128 is None:
        _ok("(ga-32u6s-e): unresolvable merge-base (r=None / returncode=128) fails "
            "OPEN — returns None instead of misreporting stranded")
    else:
        _bad("(ga-32u6s-e)", "SAFETY VIOLATION — unresolvable merge-base treated as "
             "confirmed-unmerged, would fire a FALSE stranded-branch alert to the "
             "Mayor; res_e_none=%r res_e_128=%r" % (res_e_none, res_e_128))

    # ── ga-nq0jo: Pilot whole-sweep pause suppression ───────────────────────────
    print("\nScenario (ga-nq0jo-a): THE EXACT ga-sb11i.4 REPRO — healthy front-of-"
          "queue starving bead, Pilot's last sweep paused for cross-stage yield "
          "→ starve alarm SUPPRESSED")
    _read_pilot_sweep_pause_state_file = lambda: {
        "active": True, "reason": "cross-stage-yield",
        "detail": "gate_congested=1 quota_limited=0 dolt_hot=1",
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
    }
    _read_pilot_dispatchable_file = lambda: None   # no queue-position excuse either — front of queue
    _bd_approved = lambda root: [_make_bead("ga-sb11i4", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["ga-sb11i4"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    if not mail_calls and not notify_calls:
        _ok("(ga-nq0jo-a): sweep-pause active+fresh suppresses the alarm — "
            "healthy backpressure, not dispatch failure")
    else:
        _bad("(ga-nq0jo-a)", "mail_calls=%s notify_calls=%s" % (mail_calls, notify_calls))

    print("\nScenario (ga-nq0jo-b): falsification — sweep-pause CONFIRMED "
          "inactive (Pilot's last sweep ran normally) → bead STILL alarms "
          "(must not become a false negative)")
    _read_pilot_sweep_pause_state_file = lambda: {
        "active": False, "reason": "", "detail": "",
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
    }
    _read_pilot_dispatchable_file = lambda: None
    _bd_approved = lambda root: [_make_bead("ga-sb11i4b", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["ga-sb11i4b"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    if mail_calls or notify_calls:
        _ok("(ga-nq0jo-b): confirmed-inactive sweep-pause does NOT suppress — "
            "alarm still fires (no false negative introduced)")
    else:
        _bad("(ga-nq0jo-b)", "SAFETY VIOLATION — a confirmed-healthy sweep "
             "(active=False) suppressed a real starving bead; "
             "mail_calls=%s notify_calls=%s" % (mail_calls, notify_calls))

    print("\nScenario (ga-nq0jo-c): falsification (root-class:error-vs-empty) — "
          "sweep-pause-state file missing/unreadable (seam returns None) → "
          "bead STILL alarms (unmeasured must never license a suppression)")
    _read_pilot_sweep_pause_state_file = lambda: None
    _read_pilot_dispatchable_file = lambda: None
    _bd_approved = lambda root: [_make_bead("ga-sb11i4c", age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["ga-sb11i4c"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    if mail_calls or notify_calls:
        _ok("(ga-nq0jo-c): unmeasurable sweep-pause state does NOT suppress — "
            "'don't know' never collapses into 'confirmed paused'")
    else:
        _bad("(ga-nq0jo-c)", "SAFETY VIOLATION — an UNREADABLE sweep-pause file "
             "suppressed a real starving bead (root-class:error-vs-empty); "
             "mail_calls=%s notify_calls=%s" % (mail_calls, notify_calls))

    print("\nScenario (ga-nq0jo-d): REAL _read_pilot_sweep_pause_state() (seam "
          "OFF) — a genuinely fresh file parses correctly, a stale one (past "
          "PILOT_SWEEP_PAUSE_TTL_SEC) returns None, a missing file returns "
          "None. Mirrors ga-tky97-f's real-file-I/O methodology.")
    _read_pilot_sweep_pause_state_file = None   # un-stub — force the real function body
    _tmp_ps_path = "/tmp/arc-selftest-pilot-sweep-pause-%d.json" % os.getpid()
    _real_ps_const = PILOT_SWEEP_PAUSE_STATE_FILE
    globals()["PILOT_SWEEP_PAUSE_STATE_FILE"] = _tmp_ps_path
    _fresh_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - 60))   # 1min old
    _stale_at = time.strftime("%Y-%m-%dT%H:%M:%SZ",
                               time.gmtime(NOW - PILOT_SWEEP_PAUSE_TTL_SEC - 120))  # past TTL
    with open(_tmp_ps_path, "w") as _f:
        json.dump({"active": True, "reason": "cross-stage-yield",
                    "detail": "gate_congested=1", "at": _fresh_at}, _f)
    fresh_result = _read_pilot_sweep_pause_state(NOW)
    with open(_tmp_ps_path, "w") as _f:
        json.dump({"active": True, "reason": "cross-stage-yield",
                    "detail": "stale entry", "at": _stale_at}, _f)
    stale_result = _read_pilot_sweep_pause_state(NOW)
    os.remove(_tmp_ps_path)
    missing_result = _read_pilot_sweep_pause_state(NOW)
    globals()["PILOT_SWEEP_PAUSE_STATE_FILE"] = _real_ps_const
    fresh_ok = (fresh_result is not None and fresh_result.get("active") is True)
    stale_ok = stale_result is None
    missing_ok = missing_result is None
    if fresh_ok and stale_ok and missing_ok:
        _ok("(ga-nq0jo-d): REAL file I/O — fresh file (1min old, ttl=%ds) "
            "parses correctly; stale file (past ttl) → None; missing file → "
            "None (never silently trusts unmeasured/stale data)" % PILOT_SWEEP_PAUSE_TTL_SEC)
    else:
        _bad("(ga-nq0jo-d)", "fresh_result=%r stale_result=%r missing_result=%r" % (
             fresh_result, stale_result, missing_result))

    # Leave the seam hermetic for any test after this one: None here would be the REAL reader
    # again, i.e. the live ~/.gc/pilot-sweep-pause-state.json (see the default set up top).
    _read_pilot_sweep_pause_state_file = lambda: None

    print("\nScenario (ga-ndh7jm): the SHIPPED DEFAULT PILOT_SWEEP_PAUSE_TTL_SEC "
          "must comfortably exceed the measured real sweep-to-sweep intervals, "
          "not just equal the nominal StartInterval (same bug class as ga-abfcdz)")
    # 15 real consecutive intervals measured from pilot-dispatcher.log's per-sweep
    # "Dolt health OK/SATURATED/UNREADABLE" marker (logged moments before this
    # file's own write on every sweep — see this constant's own comment above):
    # 731 713 759 736 706 641 644 640 648 641 755 729 702 711 737. The OLD
    # default (600s = StartInterval) was LESS than every single one — proven RED
    # against the pre-fix 600 default (600 < 759, the measured max) and GREEN
    # against this fix's 1800.
    _MAX_MEASURED_SWEEP_PAUSE = 759
    if PILOT_SWEEP_PAUSE_TTL_SEC > _MAX_MEASURED_SWEEP_PAUSE:
        _ok("(ga-ndh7jm): shipped PILOT_SWEEP_PAUSE_TTL_SEC default (%d) exceeds "
            "the measured max real interval (%ds) — a fresh write is reachable, "
            "not permanently stale" % (
                PILOT_SWEEP_PAUSE_TTL_SEC, _MAX_MEASURED_SWEEP_PAUSE))
    else:
        _bad("(ga-ndh7jm)", "REGRESSION: shipped PILOT_SWEEP_PAUSE_TTL_SEC "
             "default (%d) does NOT exceed the measured max real interval "
             "(%ds) — consumers can never confirm a fresh read" % (
                 PILOT_SWEEP_PAUSE_TTL_SEC, _MAX_MEASURED_SWEEP_PAUSE))
    # Upper sanity bound (ga-00qma2's own lesson, applied here too — same as
    # ga-abfcdz's sibling scenario): a TTL so generous that staleness becomes
    # structurally unreachable is the same bug in the other direction.
    if PILOT_SWEEP_PAUSE_TTL_SEC < 7200:
        _ok("(ga-ndh7jm): shipped PILOT_SWEEP_PAUSE_TTL_SEC default (%d) is not "
            "so generous that staleness becomes unreachable (< 7200s ceiling, "
            "ga-00qma2 lesson)" % PILOT_SWEEP_PAUSE_TTL_SEC)
    else:
        _bad("(ga-ndh7jm)", "shipped PILOT_SWEEP_PAUSE_TTL_SEC default (%d) is "
             ">= 7200s — staleness may be structurally unreachable again, same "
             "class as ga-00qma2" % PILOT_SWEEP_PAUSE_TTL_SEC)

    # ── ga-tma6wc: sweep-pause HISTORY context on the starving alarm ───────────
    def _sweep_log_line(epoch, paused_reason=None):
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(epoch))
        if paused_reason:
            return ("%s [pilot-dispatcher] === Pilot sweep complete: dispatched=0 "
                     "(paused: %s) ===" % (ts, paused_reason))
        return ("%s [pilot-dispatcher] === Pilot sweep complete: dispatched=3 "
                 "(small_slots=2 big_slots=1) ===" % ts)

    print("\nScenario (ga-tma6wc-a): _pilot_sweep_pause_history() counts paused "
          "vs total sweeps WITHIN the bead's wait window, correctly EXCLUDING an "
          "older paused sweep that falls outside it (boundary correctness)")
    _read_pilot_log_lines = lambda: [
        _sweep_log_line(NOW - 4000, "ram-pressure"),   # OUTSIDE 60min window — must be excluded
        _sweep_log_line(NOW - 600),                     # in-window, normal
        _sweep_log_line(NOW - 500),                     # in-window, normal
        _sweep_log_line(NOW - 400, "ram-pressure"),      # in-window, paused
        _sweep_log_line(NOW - 300, "quota-limited"),     # in-window, paused
        _sweep_log_line(NOW - 200, "quiet-hours"),       # in-window, paused
        _sweep_log_line(NOW - 100, "ram-pressure"),      # in-window, paused
    ]
    paused_a, total_a = _pilot_sweep_pause_history(NOW, 60.0)
    if (paused_a, total_a) == (4, 6):
        _ok("(ga-tma6wc-a): 4 paused / 6 total within the 60min window — the "
            "older paused sweep outside the window was correctly excluded from "
            "both counts, not just from 'paused'")
    else:
        _bad("(ga-tma6wc-a)", "got (paused, total)=(%r, %r), want (4, 6)" % (paused_a, total_a))

    print("\nScenario (ga-tma6wc-b): falsification (root-class:error-vs-empty) — "
          "tail doesn't reach back the full window → UNMEASURABLE (None, None), "
          "never a falsely-low count; body line says NÃO MEDIDO, never fabricates 0")
    _read_pilot_log_lines = lambda: [
        _sweep_log_line(NOW - 600),
        _sweep_log_line(NOW - 500),
        _sweep_log_line(NOW - 400, "ram-pressure"),
    ]   # oldest line is only 600s back — does NOT reach the 3600s (60min) cutoff
    paused_b, total_b = _pilot_sweep_pause_history(NOW, 60.0)
    body_b = _pilot_sweep_pause_body_line(paused_b, total_b)
    if paused_b is None and total_b is None and "NÃO MEDIDO" in body_b:
        _ok("(ga-tma6wc-b): incomplete tail → (None, None), body line says NÃO "
            "MEDIDO — never silently reports a falsely-low paused count")
    else:
        _bad("(ga-tma6wc-b)", "got (paused, total)=(%r, %r) body=%r" % (
             paused_b, total_b, body_b))

    print("\nScenario (ga-tma6wc-c): END-TO-END, mirrors the real wa-1ccdz/"
          "ga-il5hs repro — a starving bead that is NOT currently suppressed "
          "(sweep-pause confirmed inactive, no queue-position excuse) still "
          "alarms (correctly — something IS currently unexplained), but the "
          "fired alarm's subject+body now NAME the sweep-pause history instead "
          "of leaving the reader to think the full age is 100% unexplained "
          "dispatch failure")
    _read_pilot_sweep_pause_state_file = lambda: {
        "active": False, "reason": "", "detail": "",
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
    }
    _read_pilot_dispatchable_file = lambda: None
    _bd_approved = lambda root: [_make_bead("ga-tma6wc-c", age_min=70.0)]
    _read_pilot_log_lines = lambda: [
        _sweep_log_line(NOW - 4300, "ram-pressure"),   # OUTSIDE 70min window — excluded
        _sweep_log_line(NOW - 3000, "ram-pressure"),    # in-window, paused
        _sweep_log_line(NOW - 2000, "ram-pressure"),    # in-window, paused
        _sweep_log_line(NOW - 1000),                    # in-window, normal
        _sweep_log_line(NOW - 500),                     # in-window, normal
        _sweep_log_line(NOW - 100),                     # in-window, normal (also satisfies pilot-alive)
    ]
    st = _reset()
    st["first_seen_approved"]["ga-tma6wc-c"] = NOW - 70.0 * 60
    run_cycle(NOW, st)
    fired = [c for c in mail_calls if "ga-tma6wc-c" in c[0]]
    if fired:
        subject, body = fired[0]
        subject_ok = "Pilot pausado 2/5 sweeps recentes" in subject
        body_ok = "2 dos últimos 5 sweeps" in body and "dispatch failing" in subject
        if subject_ok and body_ok:
            _ok("(ga-tma6wc-c): alarm still fires (genuinely unexplained by any "
                "current suppression) AND subject/body now name the sweep-pause "
                "history (2/5) instead of presenting the full age as unexplained")
        else:
            _bad("(ga-tma6wc-c)", "subject=%r body=%r" % (subject, body))
    else:
        _bad("(ga-tma6wc-c)", "expected an alarm (nothing currently suppresses "
             "this bead) but none fired — mail_calls=%s" % (mail_calls,))

    print("\nScenario (ga-tma6wc-d): falsification — zero paused sweeps measured "
          "in the window → subject gets NO suffix (no noise on the common case), "
          "body still explicitly says '0 dos últimos M sweeps' (never silent)")
    _read_pilot_dispatchable_file = lambda: None
    _bd_approved = lambda root: [_make_bead("ga-tma6wc-d", age_min=70.0)]
    _read_pilot_log_lines = lambda: [
        _sweep_log_line(NOW - 4300),   # OUTSIDE window, satisfies completeness
        _sweep_log_line(NOW - 3000),
        _sweep_log_line(NOW - 1000),
        _sweep_log_line(NOW - 100),
    ]
    st = _reset()
    st["first_seen_approved"]["ga-tma6wc-d"] = NOW - 70.0 * 60
    run_cycle(NOW, st)
    fired_d = [c for c in mail_calls if "ga-tma6wc-d" in c[0]]
    if fired_d:
        subject_d, body_d = fired_d[0]
        if ("Pilot pausado" not in subject_d
                and "0 dos últimos 3 sweeps" in body_d):
            _ok("(ga-tma6wc-d): zero-paused case adds no subject noise, "
                "body still explicit ('0 dos últimos 3 sweeps')")
        else:
            _bad("(ga-tma6wc-d)", "subject=%r body=%r" % (subject_d, body_d))
    else:
        _bad("(ga-tma6wc-d)", "expected an alarm but none fired — "
             "mail_calls=%s" % (mail_calls,))

    # ── ga-2yyez case 1: issue_type=='epic' → structurally never dispatchable ──
    print("\nScenario (ga-2yyez-epic-a): _is_epic() recognizes issue_type and "
          "the legacy .type fallback, and only the literal value 'epic'")
    if (_is_epic({"issue_type": "epic"}) and _is_epic({"type": "epic"})
            and not _is_epic({"issue_type": "bug"}) and not _is_epic({})):
        _ok("(ga-2yyez-epic-a): true for issue_type/type=='epic', false for "
            "other issue_type and for a bead with neither field")
    else:
        _bad("(ga-2yyez-epic-a)", "issue_type=%r type=%r bug=%r empty=%r" % (
             _is_epic({"issue_type": "epic"}), _is_epic({"type": "epic"}),
             _is_epic({"issue_type": "bug"}), _is_epic({})))

    print("\nScenario (ga-2yyez-epic-b): epic + story:approved, starving, "
          "pilot alive, zero other signals → NO alarm, NOT routed, NOT "
          "flagged (wa-ielq6 repro — 5 alarms/33h before this fix)")
    _bd_approved = lambda root: [_make_bead(
        "ga-2yyez-b", labels=["story:approved"], issue_type="epic")]
    _read_pilot_log_lines = lambda: _pilot_recent()
    _read_pilot_sweep_pause_state_file = lambda: {
        "active": False, "reason": "", "detail": "",
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
    }
    st = _reset()
    # Deliberately aged PAST STARVE_MIN (not left at the fresh/grace-window
    # default) — otherwise this scenario would pass on unfixed code too, for
    # the wrong reason (grace window, not the epic check), and never actually
    # falsify the fix. Caught by running this exact scenario against the
    # fix reverted: without pre-seeding, it reported "ok" despite no Step 0
    # existing at all.
    st["first_seen_approved"]["ga-2yyez-b"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    alarmed_b = any("ga-2yyez-b" in subj for subj, _ in mail_calls)
    routed_b = ("ga-2yyez-b", "story:approved") in label_removes
    flagged_b = any(bid == "ga-2yyez-b" for bid, _ in comments)
    if not alarmed_b and not routed_b and not flagged_b:
        _ok("(ga-2yyez-epic-b): epic bead never alarms/routes/flags "
            "regardless of age (wa-ielq6 root cause)")
    else:
        _bad("(ga-2yyez-epic-b)", "mail_calls=%s label_removes=%s comments=%s" % (
             mail_calls, label_removes, comments))

    print("\nScenario (ga-2yyez-epic-c): falsification — SAME shape but "
          "issue_type='bug' (not epic) → STILL alarms (fix isn't over-"
          "permissive)")
    _bd_approved = lambda root: [_make_bead(
        "ga-2yyez-c", labels=["story:approved"], issue_type="bug")]
    _read_pilot_log_lines = lambda: _pilot_recent()
    _read_pilot_sweep_pause_state_file = lambda: {
        "active": False, "reason": "", "detail": "",
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
    }
    st = _reset()
    st["first_seen_approved"]["ga-2yyez-c"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    alarmed_c = any("ga-2yyez-c" in subj for subj, _ in mail_calls)
    if alarmed_c:
        _ok("(ga-2yyez-epic-c): non-epic starving bead still alarms "
            "(regression guard)")
    else:
        _bad("(ga-2yyez-epic-c)", "expected an alarm but none fired — "
             "mail_calls=%s" % (mail_calls,))

    # ── ga-rahls6k: issue_type=='decision' → not buildable, so a starving one is not "dispatch failing" ──
    print("\nScenario (ga-rahls6k-a): _is_decision() reads the type the way the pool probes do "
          "(case-folded A-Z only, legacy .type only when issue_type is null/false, a non-string is not a decision)")
    _dec_cases = [
        ({"issue_type": "decision"}, True), ({"issue_type": "Decision"}, True), ({"issue_type": "DECISION"}, True),
        ({"type": "decision"}, True), ({"issue_type": None, "type": "decision"}, True),
        ({"issue_type": False, "type": "Decision"}, True),
        ({"issue_type": "task", "type": "decision"}, False),   # issue_type wins once it is set
        ({"issue_type": "", "type": "decision"}, False),       # "" is not null/false to jq: no fall-through
        ({"issue_type": 0, "type": "decision"}, False),        # nor is 0
        ({"issue_type": "task"}, False), ({"issue_type": "bug"}, False), ({"issue_type": "epic"}, False),
        ({"issue_type": "decision-record"}, False), ({"issue_type": "decisions"}, False),
        ({"issue_type": 5}, False), ({"issue_type": ["decision"]}, False), ({"issue_type": {"x": 1}}, False),
        ({"issue_type": True}, False), ({"issue_type": "d\u0130cision"}, False), ({}, False),
    ]
    _dec_bad = [(b, want, _is_decision(b)) for b, want in _dec_cases if _is_decision(b) is not want]
    if not _dec_bad:
        _ok("(ga-rahls6k-a): %d type shapes read as the probes read them" % len(_dec_cases))
    else:
        _bad("(ga-rahls6k-a)", "mismatches (bead, want, got): %r" % (_dec_bad,))

    print("\nScenario (ga-rahls6k-b): decision + story:approved, starving, pilot alive, zero other signals → NO alarm, "
          "NOT routed, NOT flagged")
    _bd_approved = lambda root: [_make_bead(
        "ga-rahls6k-b", labels=["story:approved"], issue_type="decision")]
    _read_pilot_log_lines = lambda: _pilot_recent()
    _read_pilot_sweep_pause_state_file = lambda: {
        "active": False, "reason": "", "detail": "",
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
    }
    st = _reset()
    # Aged PAST STARVE_MIN on purpose (as the epic scenario above): left fresh, it would pass on unfixed code too,
    # for the grace window and not for the decision check.
    st["first_seen_approved"]["ga-rahls6k-b"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    alarmed_rb = any("ga-rahls6k-b" in subj for subj, _ in mail_calls)
    routed_rb = ("ga-rahls6k-b", "story:approved") in label_removes
    flagged_rb = any(bid == "ga-rahls6k-b" for bid, _ in comments)
    if not alarmed_rb and not routed_rb and not flagged_rb:
        _ok("(ga-rahls6k-b): a starving decision never alarms/routes/flags (the Pilot does not dispatch it, by design)")
    else:
        _bad("(ga-rahls6k-b)", "mail_calls=%s label_removes=%s comments=%s" % (mail_calls, label_removes, comments))

    print("\nScenario (ga-rahls6k-c): falsification — a decision AND a task, both starving in the SAME cycle → the task "
          "STILL alarms, the decision does not (the exclusion is by type, not by store or by cycle)")
    _bd_approved = lambda root: [
        _make_bead("ga-rahls6k-cd", labels=["story:approved"], issue_type="Decision"),
        _make_bead("ga-rahls6k-ct", labels=["story:approved"], issue_type="task"),
    ]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["ga-rahls6k-cd"] = NOW - (_STARVE + 5) * 60
    st["first_seen_approved"]["ga-rahls6k-ct"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    alarmed_cd = any("ga-rahls6k-cd" in subj for subj, _ in mail_calls)
    alarmed_ct = any("ga-rahls6k-ct" in subj for subj, _ in mail_calls)
    if alarmed_ct and not alarmed_cd:
        _ok("(ga-rahls6k-c): the task beside the decision still alarms; the decision does not")
    else:
        _bad("(ga-rahls6k-c)", "alarmed task=%s alarmed decision=%s mail_calls=%s" % (alarmed_ct, alarmed_cd, mail_calls))

    print("\nScenario (ga-rahls6k-d): a decision that carries a real parking label (story:needs-device) is STILL parked "
          "by Step 1 — the exclusion only removes the starvation alarm, it does not skip classification")
    _bd_approved = lambda root: [_make_bead(
        "ga-rahls6k-d", labels=["story:approved", "story:needs-device"], issue_type="decision")]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    run_cycle(NOW, st)
    removed_rd = ("ga-rahls6k-d", "story:approved") in label_removes
    added_rd = ("ga-rahls6k-d", "story:needs-device") in label_adds
    if removed_rd and added_rd:
        _ok("(ga-rahls6k-d): a labelled decision is still routed out of story:approved")
    else:
        _bad("(ga-rahls6k-d)", "removes=%s adds=%s" % (label_removes, label_adds))

    # ── ga-2yyez case 3 "lane x pool": lane capacity check ───────────────────
    # ga-5d5se gate-fix: this fixture used to omit the trailing
    # dolt_saturated_at_start=N field that the REAL writer
    # (pilot-dispatcher.sh:9053) always includes — every scenario below was
    # validating _PILOT_SWEEP_SLOTS_RE against a format that does not occur
    # in production, which is exactly how the regex's original `\)`-anchored
    # bug passed every test here while matching zero real log lines. Mirror
    # the real emission line exactly (verified against 3 live lines pulled
    # from .gc/logs/pilot-dispatcher.log) so these scenarios only pass when
    # the regex actually works against reality.
    def _sweep_log_line_slots(epoch, small, big, dolt_saturated=0, dispatched=1):
        # `dispatched` defaults to 1, as this fixture always did (the ga-2yyez lane
        # scenarios do not care). ga-9ekn2l gate-fix 1: it DOES matter there — a sweep
        # that dispatched did not walk every candidate — so those scenarios pass it
        # explicitly instead of inheriting a default that silently meant "non-exhaustive".
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(epoch))
        return ("%s [pilot-dispatcher] === Pilot sweep complete: dispatched=%d "
                "(small_slots=%d big_slots=%d dolt_saturated_at_start=%d) ===" % (
                ts, dispatched, small, big, dolt_saturated))

    print("\nScenario (ga-2yyez-lane-a): _latest_sweep_lane_slots() reads "
          "small_slots/big_slots off the MOST RECENT normal sweep line, not "
          "an older one")
    _read_pilot_log_lines = lambda: [
        _sweep_log_line_slots(NOW - 600, 2, 1),
        _sweep_log_line_slots(NOW - 100, 0, 1),
    ]
    slots_a = _latest_sweep_lane_slots(NOW)
    if slots_a == (0, 1):
        _ok("(ga-2yyez-lane-a): most recent sweep's slots read correctly, (0, 1)")
    else:
        _bad("(ga-2yyez-lane-a)", "got %r, want (0, 1)" % (slots_a,))

    print("\nScenario (ga-2yyez-lane-b): most recent sweep was a whole-sweep "
          "pause (no slots reported) → unmeasurable (None), never a stale "
          "value borrowed from an older normal line")
    _read_pilot_log_lines = lambda: [
        _sweep_log_line_slots(NOW - 600, 2, 1),
        _sweep_log_line(NOW - 100, "ram-pressure"),
    ]
    slots_b = _latest_sweep_lane_slots(NOW)
    if slots_b is None:
        _ok("(ga-2yyez-lane-b): most recent sweep paused → None, not the "
            "older normal line's slots")
    else:
        _bad("(ga-2yyez-lane-b)", "got %r, want None" % (slots_b,))

    print("\nScenario (ga-2yyez-lane-c): falsification (root-class:error-vs-"
          "empty) — most recent sweep line is STALE (older than "
          "PILOT_ALIVE_WINDOW_MIN) → unmeasurable (None), never a falsely-"
          "confident slot count")
    _read_pilot_log_lines = lambda: [
        _sweep_log_line_slots(NOW - (PILOT_ALIVE_WINDOW_MIN + 5) * 60, 0, 0),
    ]
    slots_c = _latest_sweep_lane_slots(NOW)
    if slots_c is None:
        _ok("(ga-2yyez-lane-c): stale sweep line → None")
    else:
        _bad("(ga-2yyez-lane-c)", "got %r, want None" % (slots_c,))

    print("\nScenario (ga-2yyez-lane-d): no log lines at all → unmeasurable (None)")
    _read_pilot_log_lines = lambda: []
    slots_d = _latest_sweep_lane_slots(NOW)
    if slots_d is None:
        _ok("(ga-2yyez-lane-d): empty log → None")
    else:
        _bad("(ga-2yyez-lane-d)", "got %r, want None" % (slots_d,))

    print("\nScenario (ga-2yyez-lane-e): _lane_capacity_suppress_reason() — "
          "lane:small at small_slots=0 suppresses; lane:small with a free "
          "slot does not; lane:big saturated suppresses; no lane label never "
          "suppresses (can't tell which budget applies); unmeasurable slots "
          "never suppress")
    checks = [
        (["lane:small"], (0, 1), True, "lane:small saturated"),
        (["lane:small"], (1, 1), False, "lane:small has a free slot"),
        (["lane:big"], (2, 0), True, "lane:big saturated"),
        ([], (0, 0), False, "no lane label — can't determine budget"),
    ]
    all_ok = True
    for lbls, slots_tuple, expect_suppress, desc in checks:
        _read_pilot_log_lines = lambda: [
            _sweep_log_line_slots(NOW - 100, slots_tuple[0], slots_tuple[1])]
        reason = _lane_capacity_suppress_reason(lbls, NOW)
        got_suppress = reason is not None
        if got_suppress != expect_suppress:
            all_ok = False
            _bad("(ga-2yyez-lane-e)", "%s: got reason=%r, expected suppress=%s" % (
                 desc, reason, expect_suppress))
    _read_pilot_log_lines = lambda: []
    reason_unmeasurable = _lane_capacity_suppress_reason(["lane:small"], NOW)
    if reason_unmeasurable is not None:
        all_ok = False
        _bad("(ga-2yyez-lane-e)", "unmeasurable slots must never suppress, "
             "got %r" % (reason_unmeasurable,))
    if all_ok:
        _ok("(ga-2yyez-lane-e): suppress/no-suppress correct across "
            "saturated/free/no-label/unmeasurable cases")

    print("\nScenario (ga-2yyez-lane-f): END-TO-END, mirrors wa-zvs2s — bead "
          "is lane:small, dispatch queue position unmeasurable (so "
          "_pilot_queue_suppress_reason alone would NOT suppress) and pool "
          "has capacity (so _pool_has_capacity alone would NOT suppress "
          "either), but the latest sweep logged small_slots=0 → NO alarm")
    _bd_approved = lambda root: [_make_bead(
        "ga-2yyez-f", labels=["story:approved", "lane:small"])]
    _read_pilot_log_lines = lambda: [_sweep_log_line_slots(NOW - 100, 0, 1)]
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_sweep_pause_state_file = lambda: {
        "active": False, "reason": "", "detail": "",
        "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW)),
    }
    st = _reset()
    st["first_seen_approved"]["ga-2yyez-f"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    alarmed_f = any("ga-2yyez-f" in subj for subj, _ in mail_calls)
    if not alarmed_f:
        _ok("(ga-2yyez-lane-f): lane:small bead with small_slots=0 does NOT "
            "alarm — legitimately queued behind the lane budget (wa-zvs2s)")
    else:
        _bad("(ga-2yyez-lane-f)", "expected no alarm, got mail_calls=%s" % (mail_calls,))

    print("\nScenario (ga-2yyez-lane-g): falsification, mirrors wa-3mqpj "
          "sweep B — SAME bead shape, but the latest sweep logged "
          "small_slots=1 (a slot opened up) → STILL alarms (fix is not a "
          "blanket suppress)")
    _bd_approved = lambda root: [_make_bead(
        "ga-2yyez-g", labels=["story:approved", "lane:small"])]
    _read_pilot_log_lines = lambda: [_sweep_log_line_slots(NOW - 100, 1, 0)]
    st = _reset()
    st["first_seen_approved"]["ga-2yyez-g"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    alarmed_g = any("ga-2yyez-g" in subj for subj, _ in mail_calls)
    if alarmed_g:
        _ok("(ga-2yyez-lane-g): lane:small bead with a free small_slots "
            "still alarms (regression guard)")
    else:
        _bad("(ga-2yyez-lane-g)", "expected an alarm but none fired — "
             "mail_calls=%s" % (mail_calls,))

    print("\nScenario (ga-2yyez-lane-h): cross-lane isolation — "
          "small_slots=0 but THIS bead is lane:big with big_slots=1 → STILL "
          "alarms; small-lane saturation must never suppress a big-lane bead")
    _bd_approved = lambda root: [_make_bead(
        "ga-2yyez-h", labels=["story:approved", "lane:big"])]
    _read_pilot_log_lines = lambda: [_sweep_log_line_slots(NOW - 100, 0, 1)]
    st = _reset()
    st["first_seen_approved"]["ga-2yyez-h"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    alarmed_h = any("ga-2yyez-h" in subj for subj, _ in mail_calls)
    if alarmed_h:
        _ok("(ga-2yyez-lane-h): lane:big bead unaffected by small-lane "
            "saturation, still alarms (cross-lane isolation)")
    else:
        _bad("(ga-2yyez-lane-h)", "expected an alarm but none fired — "
             "mail_calls=%s" % (mail_calls,))

    print("\nScenario (ga-kyvpk): gate:passed + delivery:failed, no terminal "
          "label → story:approved left in place (story-delivery.sh's own "
          "Step 1 retries a delivery:failed bead every cycle on its own; "
          "this reconciler must not strip story:approved out from under "
          "that retry just because gate:passed is also present)")
    _bd_approved = lambda root: [_make_bead(
        "ga-kyvpk-1", labels=["story:approved", "gate:passed", "delivery:failed"])]
    st = _reset()
    run_cycle(NOW, st)
    if not label_removes and not label_adds and not mail_calls:
        _ok("(ga-kyvpk): gate:passed+delivery:failed → no label mutation, "
            "story:approved preserved for Step 1 retry")
    else:
        _bad("(ga-kyvpk)", "removes=%s adds=%s mails=%d" % (
            label_removes, label_adds, len(mail_calls)))

    print("\nScenario (ga-kyvpk-b): falsification — same as above but "
          "story:done ALSO present (delivery already finished this story) "
          "→ normal post-build strip resumes; the carve-out must not "
          "swallow a genuinely-done bead forever")
    _bd_approved = lambda root: [_make_bead(
        "ga-kyvpk-2",
        labels=["story:approved", "gate:passed", "delivery:failed", "story:done"])]
    st = _reset()
    run_cycle(NOW, st)
    removed_kyvpk_b = ("ga-kyvpk-2", "story:approved") in label_removes
    if removed_kyvpk_b:
        _ok("(ga-kyvpk-b): story:done present → post-build strip resumes "
            "(carve-out correctly narrows itself)")
    else:
        _bad("(ga-kyvpk-b)", "expected story:approved removed, "
             "removes=%s" % (label_removes,))

    print("\nScenario (ga-ulg9j): CLASS guard — every static EXACT-MATCH "
          "label veto in the LIVE pilot-dispatcher.sh's _filter_candidates "
          "block must be mirrored somewhere in this reconciler (a _classify() "
          "route, or _EXTRA_ALARM_SUPPRESS_PREFIXES), or a bead carrying "
          "ONLY that label + story:approved false-alarms 'dispatch failing' "
          "forever — this exact gap has now shipped 6 times (ga-eu2x, "
          "ga-1mqdz/ga-rfpm9, ga-it3e8, ga-qt0mj, wa-4uh2w, ga-ulg9j itself). "
          "Parses the veto label straight out of pilot-dispatcher.sh instead "
          "of trusting a second hand-copied list, so the NEXT Pilot veto "
          "fails HERE in --selftest instead of waiting weeks for a real bead "
          "to alarm in production.")
    veto_labels, veto_parse_err = _pilot_static_exact_veto_labels()
    if veto_parse_err is not None:
        _bad("(ga-ulg9j-parse)", veto_parse_err)
    else:
        _ok("(ga-ulg9j-parse): extracted %d static exact-match veto label(s) "
            "from %s" % (len(veto_labels), _pilot_dispatcher_sh_path()))
        _read_pilot_log_lines = lambda: _pilot_recent()
        for _veto_lbl in sorted(veto_labels):
            _veto_bid = "ga-ulg9j-%s" % re.sub(
                r"[^a-z0-9]+", "-", _veto_lbl.lower()).strip("-")
            _bd_approved = lambda root, _lbl=_veto_lbl, _bid=_veto_bid: [
                _make_bead(_bid, labels=["story:approved", _lbl])]
            st = _reset()
            st["first_seen_approved"][_veto_bid] = NOW - (_STARVE + 5) * 60
            run_cycle(NOW, st)
            veto_alarmed = any(_veto_bid in subj for subj, _ in mail_calls)
            if veto_alarmed:
                _bad("(ga-ulg9j: %s)" % _veto_lbl,
                     "Pilot statically vetoes this label but the reconciler "
                     "still alarmed 'dispatch failing' on %s — add it to "
                     "_classify() or _EXTRA_ALARM_SUPPRESS_PREFIXES" % (
                         _veto_bid,))
            else:
                _ok("(ga-ulg9j: %s): no false alarm" % _veto_lbl)

    # ── ga-9ekn2l: pool-cap containment — the Pilot's own "QUEUED at session cap" ─
    # FIXTURES: the four _REAL_* constants are REAL pilot-dispatcher.log lines,
    # verbatim (copied 2026-09-20 from .gc/logs/pilot-dispatcher.log) — not a
    # paraphrase: ga-5d5se shipped a regex validated only against a paraphrased
    # fixture and it matched zero real lines. — is the em dash the Pilot
    # writes. Scenarios that need lines "recent" relative to NOW re-derive them
    # from the same text with the helpers below.
    _REAL_CAP_PICK = (
        "[2026-09-20 01:24:13] [pilot-dispatcher] ga-in9ebr: wa-ho1ol QUEUED — routed to "
        "wa-worker, pool at session cap (2 active/creating >= 2 max); not claimed, no writes "
        "this sweep (the ga-93yxc pool top-up opens a session once a slot frees).")
    _REAL_CAP_DISPATCH = (
        "[2026-09-19 16:05:16] [pilot-dispatcher]   ga-in9ebr: wa-worker pool at session cap "
        "(4 active/creating >= 4 max) — QUEUED wa-zdzc8: claim released, story:approved + "
        "gc.routed_to=wa-worker kept, NOT marked in-flight/dispatched (ga-93yxc pool top-up "
        "opens a session once a slot frees).")
    _REAL_SWEEP_NORMAL = (
        "[2026-09-20 01:24:14] [pilot-dispatcher] === Pilot sweep complete: dispatched=1 "
        "(small_slots=3 big_slots=1 dolt_saturated_at_start=0) ===")
    _REAL_SWEEP_DEFERRED = (
        "[2026-09-20 01:35:11] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 "
        "(deferred: cross-stage gate-congested + resource-contended, ga-d0hz3) ===")

    # GATE-FIX 1 (attempt 1 FAIL) regression fixtures: the THREE consecutive REAL sweeps of
    # 2026-09-19 the gate reviewer replayed, verbatim from .gc/logs/pilot-dispatcher.log
    # (only the lines that matter; nothing edited, "—" is the em dash the Pilot writes).
    #   A 16:37:45  dispatched=0, both lanes with a slot: a FULL WALK; wa-c8s2w capped 4>=4.
    #   B 16:52:20  dispatched=1: "Lane small: dispatched 1 (cap=1, slots_left=0)" — the small
    #               lane stopped after ga-owlmfj, so wa-c8s2w (and 25 more beads capped in
    #               A *and* C) was never walked and got NO line; the big lane still had a
    #               slot and logged its two.
    #   C 17:07:44  dispatched=0, full walk; wa-c8s2w capped again, now 2>=2 (the cap moved).
    _REAL_SWEEP_A = [
        "[2026-09-19 16:36:28] [pilot-dispatcher] ga-in9ebr: wa-c8s2w QUEUED — routed to wa-worker, pool at session cap (4 active/creating >= 4 max); not claimed, no writes this sweep (the ga-93yxc pool top-up opens a session once a slot frees).",
        "[2026-09-19 16:37:45] [pilot-dispatcher] Lane small: dispatched 0 this sweep (cap=1, slots_left=1).",
        "[2026-09-19 16:37:45] [pilot-dispatcher] Lane big: dispatched 0 this sweep (cap=1, slots_left=1).",
        "[2026-09-19 16:37:45] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 (small_slots=1 big_slots=1 dolt_saturated_at_start=0) ===",
    ]
    _REAL_SWEEP_B = [
        "[2026-09-19 16:52:15] [pilot-dispatcher] Lane small: dispatched 1 this sweep (cap=1, slots_left=0).",
        "[2026-09-19 16:52:20] [pilot-dispatcher] ga-in9ebr: wa-jjztr QUEUED — routed to wa-worker, pool at session cap (3 active/creating >= 2 max); not claimed, no writes this sweep (the ga-93yxc pool top-up opens a session once a slot frees).",
        "[2026-09-19 16:52:20] [pilot-dispatcher] ga-in9ebr: wa-0r2bt QUEUED — routed to wa-worker, pool at session cap (3 active/creating >= 2 max); not claimed, no writes this sweep (the ga-93yxc pool top-up opens a session once a slot frees).",
        "[2026-09-19 16:52:20] [pilot-dispatcher] Lane big: dispatched 0 this sweep (cap=1, slots_left=1).",
        "[2026-09-19 16:52:20] [pilot-dispatcher] === Pilot sweep complete: dispatched=1 (small_slots=1 big_slots=1 dolt_saturated_at_start=0) ===",
    ]
    _REAL_SWEEP_C = [
        "[2026-09-19 17:06:03] [pilot-dispatcher] ga-in9ebr: wa-c8s2w QUEUED — routed to wa-worker, pool at session cap (2 active/creating >= 2 max); not claimed, no writes this sweep (the ga-93yxc pool top-up opens a session once a slot frees).",
        "[2026-09-19 17:07:44] [pilot-dispatcher] Lane small: dispatched 0 this sweep (cap=1, slots_left=1).",
        "[2026-09-19 17:07:44] [pilot-dispatcher] Lane big: dispatched 0 this sweep (cap=1, slots_left=1).",
        "[2026-09-19 17:07:44] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 (small_slots=1 big_slots=1 dolt_saturated_at_start=0) ===",
    ]
    # The one REAL "a lane loop was cut short with dispatched=0" line (2026-09-15 09:29:52).
    _REAL_LOOP_CUT = (
        "[2026-09-15 09:29:52] [pilot-dispatcher] WARN: Dolt health UNREADABLE mid-sweep "
        "(cpu=% lat=?ms — probe returned no signal, NOT a measured value) — stopping small "
        "loop after 0 dispatch(es), same fail-safe as genuine saturation (ga-hzt7; ga-rk5va "
        "backoff).")

    # ga-i2uwym REAL fixtures, verbatim from .gc/logs/pilot-dispatcher.log, 2026-10-06 (the
    # morning 28 'dispatch failing' mails went out for beads the Pilot had cap-queued earlier).
    #   cap line + its complete line  06:23:56 / 06:29:51  a full walk that capped wa-ulioob (2>=2)
    #   HALTED sweep                  07:11:42  dispatch phase HALTED (time-budget) after 974s: the
    #                                 beads behind the halt were never looked at, yet the complete
    #                                 line reads dispatched=0 (small_slots=3 big_slots=1) and NO
    #                                 "stopping ... loop" line was logged
    #   DEFERRED sweep                07:35:49 / 07:43:36  one slow spawn → every later pool-routed
    #                                 candidate deferred pre-claim (logged once, then silent) —
    #                                 NOT a cut sweep: each of those candidates was cap-probed
    #                                 first (GATE-FIX 1, scenario ga-i2uwym-b)
    #   UNREADABLE-count halt         09:34:24  the second real halt reason; also carries the
    #                                 ga-in9ebr WARN whose "the dispatch phase is HALTED"
    #                                 wording must NOT be taken for the ga-5je3zv marker
    _REAL_I2_CAP = (
        "[2026-10-06 06:23:56] [pilot-dispatcher] ga-in9ebr: wa-ulioob QUEUED — routed to "
        "wa-worker, pool at session cap (2 active/creating >= 2 max); not claimed, no writes "
        "this sweep (the ga-93yxc pool top-up opens a session once a slot frees).")
    _REAL_I2_CAP_SWEEP = (
        "[2026-10-06 06:29:51] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 "
        "(small_slots=3 big_slots=1 dolt_saturated_at_start=0) ===")
    _REAL_I2_HALT = [
        "[2026-10-06 07:11:42] [pilot-dispatcher] WARN: ga-5je3zv: dispatch phase HALTED for the "
        "rest of this sweep (time-budget): the dispatch phase has run 974s, over "
        "PILOT_DISPATCH_MAX_SECS=900s — candidates not yet attempted stay story:approved for the "
        "next sweep (set PILOT_DISPATCH_MAX_SECS=0 to lift the cap).",
        "[2026-10-06 07:11:42] [pilot-dispatcher] Lane small: dispatched 0 this sweep (cap=3, "
        "slots_left=3).",
        "[2026-10-06 07:11:42] [pilot-dispatcher] Lane big: dispatched 0 this sweep (cap=1, "
        "slots_left=1).",
        "[2026-10-06 07:11:42] [pilot-dispatcher] ga-5je3zv: dispatch phase was HALTED this "
        "sweep (time-budget) after 974s; dispatched=0 — candidates not attempted stay "
        "story:approved for the next sweep.",
        "[2026-10-06 07:11:42] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 "
        "(small_slots=3 big_slots=1 dolt_saturated_at_start=0) ===",
    ]
    _REAL_I2_DEFER = [
        "[2026-10-06 07:35:49] [pilot-dispatcher] ga-6hr8p7: pool-routed candidates DEFERRED "
        "this sweep (first: wa-isw4t4) — a spawn earlier this sweep was slow (>= 60s or timed "
        "out); one slow spawn per sweep, not claimed, no writes (the next sweep retries).",
        "[2026-10-06 07:43:35] [pilot-dispatcher] Lane small: dispatched 0 this sweep (cap=3, "
        "slots_left=3).",
        "[2026-10-06 07:43:36] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 "
        "(small_slots=3 big_slots=1 dolt_saturated_at_start=0) ===",
    ]
    _REAL_I2_UNREAD = [
        "[2026-10-06 09:34:24] [pilot-dispatcher] WARN: ga-in9ebr: cannot read the wa-worker "
        "live session count (session list unreadable) — the pre-claim pool-cap skip cannot "
        "tell full from free for wa-worker this sweep, so the dispatch phase is HALTED rather "
        "than claiming beads dispatch_one() could only refuse (ga-5je3zv); nothing is spawned "
        "without the count (ga-oa004t fail-closed).",
        "[2026-10-06 09:34:24] [pilot-dispatcher] WARN: ga-5je3zv: dispatch phase HALTED for "
        "the rest of this sweep (session-count-unreadable): the live session count could not "
        "be read (session list unreadable/timed out) on the pre-claim probe for wa-9hcj2p — "
        "no further candidate is claimed this sweep (fail-closed gates unchanged; the next "
        "sweep re-reads from scratch).",
        "[2026-10-06 09:34:24] [pilot-dispatcher] Lane small: dispatched 0 this sweep (cap=2, "
        "slots_left=2).",
        "[2026-10-06 09:34:24] [pilot-dispatcher] Lane big: dispatched 0 this sweep (cap=1, "
        "slots_left=1).",
        "[2026-10-06 09:34:24] [pilot-dispatcher] No dispatches this sweep (lane slots may "
        "have been won by a concurrent process, or all picks skipped).",
        "[2026-10-06 09:34:24] [pilot-dispatcher] ga-5je3zv: dispatch phase was HALTED this "
        "sweep (session-count-unreadable) after 0s; dispatched=0 — candidates not attempted "
        "stay story:approved for the next sweep.",
        "[2026-10-06 09:34:24] [pilot-dispatcher] WARN: ga-y1m40: dispatched=0 with free "
        "slots (small=2 big=1) — 2 consecutive sweep(s).",
        "[2026-10-06 09:34:24] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 "
        "(small_slots=2 big_slots=1 dolt_saturated_at_start=0) ===",
    ]

    def _restamp_real(lines, shift):
        """The SAME real lines with only the leading timestamp moved by `shift` seconds —
        relative spacing kept to the second. The selftest's clock is NOW, not 2026-09-19."""
        out = []
        for l in lines:
            ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(_ts_epoch(l) + shift))
            out.append(re.sub(r"^\[[^\]]+\]", ts, l, count=1))
        return out

    def _cap_pick_line(epoch, bead, pool="wa-worker", live=2, cap=2):
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(epoch))
        return ("%s [pilot-dispatcher] ga-in9ebr: %s QUEUED — routed to %s, pool at "
                "session cap (%d active/creating >= %d max); not claimed, no writes this "
                "sweep (the ga-93yxc pool top-up opens a session once a slot frees)."
                % (ts, bead, pool, live, cap))

    def _cap_log_at(t, beads, live=2, cap=2, dispatched=0):
        """One evaluating sweep ending at t: a cap line per bead, then the real-shaped
        sweep-complete line (small_slots=3, so the lane check can never explain the wait).
        By default a FULL WALK (dispatched=0, both lanes with a slot): these fixtures model
        "everything the Pilot could try is queued at the cap", the shape a bead's absence
        is a MEASURED negative in. Pass dispatched=N for a sweep that did not walk everyone."""
        lines = [_cap_pick_line(t - 60 + i, b, live=live, cap=cap)
                 for i, b in enumerate(beads)]
        lines.append(_sweep_log_line_slots(t - 40, 3, 1, dispatched=dispatched))
        return lines

    def _sh_wa_two_active(args, timeout=20):
        """`gc session list --json` reporting 2 active wa-worker sessions — the Pilot's
        real cap of 2 when wa-ho1ol false-alarmed (2026-09-20). What _pool_has_capacity
        makes of it depends on the cap it can READ: with the selftest's unreadable Pilot
        plist (the suite default, ga-zowwdz) it says "capacity unknown" and the alarm
        stays conservative (g); with a throwaway plist of WA=2 it says "saturated" (g2)."""
        if SESSION_LIST_SHIM in list(args):
            return subprocess.CompletedProcess(
                args=args, returncode=0, stderr="",
                stdout=json.dumps({"sessions": [
                    {"template": "wa-worker", "state": "active"},
                    {"template": "wa-worker", "state": "active"}]}))
        return _stub_sh_fast(args, timeout)

    def _sweep_deferred_line9(epoch):
        """A whole-sweep deferral in the REAL shape (evaluates nothing)."""
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(epoch))
        return ("%s [pilot-dispatcher] === Pilot sweep complete: dispatched=0 (deferred: "
                "cross-stage gate-congested + resource-contended, ga-d0hz3) ===" % ts)

    def _cap_mails():
        return [(s, b) for s, b in mail_calls if "aguardando capacidade" in s]

    def _df_mails():
        return [(s, b) for s, b in mail_calls if "dispatch failing" in s]

    def _pause_off():
        return {"active": False, "reason": "", "detail": "",
                "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW))}

    def _dispatchable_front(bid):
        return {"items": [{"id": bid, "priority": 2},
                          {"id": "ga-9ekn2l-o1", "priority": 2},
                          {"id": "ga-9ekn2l-o2", "priority": 2}]}

    _LBL9 = ["story:approved", "ctx:ready", "exec:auto", "lane:small"]

    print("\nScenario (ga-9ekn2l-a): the two REAL cap-line shapes, verbatim, parse "
          "into per-bead evidence (pool, live, max)")
    _read_pilot_log_lines = lambda: [_REAL_CAP_PICK, _REAL_SWEEP_NORMAL]
    ev9a = _pilot_cap_evidence(_ts_epoch(_REAL_SWEEP_NORMAL) + 60)
    _read_pilot_log_lines = lambda: [_REAL_CAP_DISPATCH]
    ev9a2 = _pilot_cap_evidence(_ts_epoch(_REAL_CAP_DISPATCH) + 60)
    _pick_ok = bool(ev9a) and ev9a.get("wa-ho1ol", {}).get("pool") == "wa-worker" \
        and ev9a["wa-ho1ol"]["live"] == 2 and ev9a["wa-ho1ol"]["max"] == 2
    _disp_ok = bool(ev9a2) and ev9a2.get("wa-zdzc8", {}).get("pool") == "wa-worker" \
        and ev9a2["wa-zdzc8"]["live"] == 4 and ev9a2["wa-zdzc8"]["max"] == 4
    if _pick_ok and _disp_ok:
        _ok("(ga-9ekn2l-a): pick-preflight (wa-ho1ol 2>=2) and dispatch_one "
            "(wa-zdzc8 4>=4) shapes both parse")
    else:
        _bad("(ga-9ekn2l-a)", "pick=%r dispatch=%r" % (ev9a, ev9a2))

    print("\nScenario (ga-9ekn2l-b): the REAL 01:24 evaluating sweep followed by the "
          "REAL 01:35 whole-sweep deferral — a deferral evaluates nothing, so it must "
          "NOT supersede the evidence; the TTL still bounds it")
    _read_pilot_log_lines = lambda: [_REAL_CAP_PICK, _REAL_SWEEP_NORMAL, _REAL_SWEEP_DEFERRED]
    _t_cap = _ts_epoch(_REAL_CAP_PICK)
    ev9b_in = _pilot_cap_evidence(_t_cap + 22 * 60)   # the moment this was measured live
    ev9b_out = _pilot_cap_evidence(_t_cap + PILOT_CAP_EVIDENCE_TTL_SEC + 60)
    if ev9b_in is not None and "wa-ho1ol" in ev9b_in and ev9b_out is None:
        _ok("(ga-9ekn2l-b): still evidence 22min after the cap line across a deferral; "
            "once the newest evaluating sweep is older than the TTL the answer is "
            "'unmeasured' (None) — not 'measured: nothing capped' ({})")
    else:
        _bad("(ga-9ekn2l-b)", "in=%r out=%r" % (ev9b_in, ev9b_out))

    print("\nScenario (ga-9ekn2l-b2): the per-line TTL is what stops a STALE cap line "
          "riding along with FRESH evidence — an old completed sweep capped x, the "
          "Pilot then deferred for a long stretch, and the sweep now running caps only "
          "y: newest proof is fresh (measured), yet x's own line is past the TTL")
    _read_pilot_log_lines = lambda: [
        _cap_pick_line(NOW - 3000, "ga-9ekn2l-x"), _sweep_log_line_slots(NOW - 2999, 3, 1),
        _sweep_deferred_line9(NOW - 100),
        _cap_pick_line(NOW - 30, "ga-9ekn2l-y"),
    ]
    ev9b2 = _pilot_cap_evidence(NOW)
    if ev9b2 is not None and set(ev9b2) == {"ga-9ekn2l-y"}:
        _ok("(ga-9ekn2l-b2): fresh in-progress line kept, 50-minute-old line dropped")
    else:
        _bad("(ga-9ekn2l-b2)", "got %r, want only ga-9ekn2l-y" % (ev9b2,))

    print("\nScenario (ga-9ekn2l-c): a bead cap-queued in an older sweep but ABSENT "
          "from a later FULL-WALK evaluating sweep (dispatched=0, both lanes with a "
          "slot, nothing cut short) is no longer cap-held (both are inside the TTL, so "
          "only the supersede rule can exclude it) — and against that sweep a bead "
          "missing from the map is a MEASURED not-held (walked_all)")
    _read_pilot_log_lines = lambda: [
        _cap_pick_line(NOW - 1500, "ga-9ekn2l-x"), _cap_pick_line(NOW - 1499, "ga-9ekn2l-y"),
        _sweep_log_line_slots(NOW - 1498, 3, 1),
        _cap_pick_line(NOW - 700, "ga-9ekn2l-y"),
        _sweep_log_line_slots(NOW - 699, 3, 1, dispatched=0),
    ]
    ev9c = _pilot_cap_evidence(NOW)
    if ev9c is not None and set(ev9c) == {"ga-9ekn2l-y"} and ev9c.walked_all:
        _ok("(ga-9ekn2l-c): only the bead still capped in the latest FULL-WALK sweep "
            "remains evidence; absence from it is measured (walked_all)")
    else:
        _bad("(ga-9ekn2l-c)", "got %r walked_all=%r, want only ga-9ekn2l-y measured" % (
             ev9c, getattr(ev9c, "walked_all", None)))

    print("\nScenario (ga-9ekn2l-c2): GATE-FIX 1 — the SAME shape, but the later sweep "
          "DISPATCHED (dispatched=1): it stopped walking once its slots were consumed, "
          "so x's silence in it proves nothing → x STAYS evidence (older, still inside "
          "the TTL), y is refreshed, and a bead missing from the map is UNMEASURED "
          "(walked_all False, and the reason names the dispatch)")
    _read_pilot_log_lines = lambda: [
        _cap_pick_line(NOW - 1500, "ga-9ekn2l-x"), _cap_pick_line(NOW - 1499, "ga-9ekn2l-y"),
        _sweep_log_line_slots(NOW - 1498, 3, 1),
        _cap_pick_line(NOW - 700, "ga-9ekn2l-y"),
        _sweep_log_line_slots(NOW - 699, 3, 1, dispatched=1),
    ]
    ev9c2 = _pilot_cap_evidence(NOW)
    if (ev9c2 is not None and set(ev9c2) == {"ga-9ekn2l-x", "ga-9ekn2l-y"}
            and ev9c2["ga-9ekn2l-y"]["epoch"] == NOW - 700
            and not ev9c2.walked_all and "dispatched 1 bead" in ev9c2.why):
        _ok("(ga-9ekn2l-c2): a dispatching sweep keeps the older evidence and reads as "
            "UNMEASURED for the beads it did not list")
    else:
        _bad("(ga-9ekn2l-c2)", "got %r walked_all=%r why=%r" % (
             ev9c2, getattr(ev9c2, "walked_all", None), getattr(ev9c2, "why", None)))

    print("\nScenario (ga-9ekn2l-d): lines of the sweep STILL RUNNING (no complete "
          "line yet) overlay the last completed sweep without disproving it")
    _read_pilot_log_lines = lambda: [
        _cap_pick_line(NOW - 900, "ga-9ekn2l-x"), _sweep_log_line_slots(NOW - 899, 3, 1),
        _cap_pick_line(NOW - 100, "ga-9ekn2l-z"),
    ]
    ev9d = _pilot_cap_evidence(NOW)
    if ev9d is not None and set(ev9d) == {"ga-9ekn2l-x", "ga-9ekn2l-z"}:
        _ok("(ga-9ekn2l-d): completed-sweep and in-progress-sweep evidence both kept")
    else:
        _bad("(ga-9ekn2l-d)", "got %r" % (ev9d,))

    print("\nScenario (ga-9ekn2l-e): root-class:error-vs-empty — unreadable log is "
          "None, a log that WAS read with no cap lines is {} (never the same value)")
    _read_pilot_log_lines = lambda: []
    ev9e_unread = _pilot_cap_evidence(NOW)
    _read_pilot_log_lines = lambda: _pilot_recent()
    ev9e_empty = _pilot_cap_evidence(NOW)
    if ev9e_unread is None and ev9e_empty == {}:
        _ok("(ga-9ekn2l-e): unreadable -> None, read-but-empty -> {}")
    else:
        _bad("(ga-9ekn2l-e)", "unreadable=%r empty=%r" % (ev9e_unread, ev9e_empty))

    print("\nScenario (ga-9ekn2l-f): a cap line with no parseable timestamp is never "
          "evidence (it cannot be shown to be fresh)")
    _read_pilot_log_lines = lambda: [
        "[pilot-dispatcher] ga-in9ebr: ga-9ekn2l-u QUEUED — routed to wa-worker, pool at "
        "session cap (2 active/creating >= 2 max); not claimed, no writes this sweep",
        _sweep_log_line_slots(NOW - 60, 3, 1)]
    ev9f = _pilot_cap_evidence(NOW)
    if ev9f == {}:
        _ok("(ga-9ekn2l-f): undatable cap line skipped")
    else:
        _bad("(ga-9ekn2l-f)", "got %r" % (ev9f,))

    print("\nScenario (ga-9ekn2l-g): END-TO-END, mirrors wa-ho1ol (1774min, mail "
          "ga-wisp-frc2n) — front-of-queue bead, the Pilot itself logged the pool at "
          "its cap, _pool_has_capacity cannot say 'saturated' (Pilot plist unreadable "
          "→ 'capacity unknown'), the lane has free slots: NO 'dispatch failing'; ONE "
          "capacity-wait note that claims no flow authority, writes no human-touch "
          "row, sends no push")
    _b9g = "ga-9ekn2l-g"
    _bd_approved = lambda root: [_make_bead(_b9g, labels=list(_LBL9))]
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, [_b9g, "ga-9ekn2l-o1", "ga-9ekn2l-o2"])
    _read_pilot_dispatchable_file = lambda: _dispatchable_front(_b9g)
    _read_pilot_sweep_pause_state_file = _pause_off
    _sh = _sh_wa_two_active
    st = _reset()
    st["first_seen_approved"][_b9g] = NOW - 1774 * 60
    run_cycle(NOW, st)
    _sh = _stub_sh_fast
    cap9g, df9g = _cap_mails(), _df_mails()
    _g_problems = []
    if df9g:
        _g_problems.append("still alarmed 'dispatch failing': %r" % (df9g,))
    if len(cap9g) != 1:
        _g_problems.append("want exactly 1 capacity-wait note, got %d" % len(cap9g))
    else:
        _s9g, _b9g_body = cap9g[0]
        for needle in ("wa-worker", "teto 2", "3 bead(s) na fila", "1774min",
                       "NÃO é falha de despacho"):
            if needle not in _s9g:
                _g_problems.append("subject missing %r: %r" % (needle, _s9g))
        for needle in ("PILOT_WA_WORKER_MAX", "ga-in9ebr", "gc session list"):
            if needle not in _b9g_body:
                _g_problems.append("body missing %r" % needle)
        if "dispatch path failing" in _b9g_body:
            _g_problems.append("body still says 'dispatch path failing'")
    if flow_authority_calls:
        _g_problems.append("claimed flow authority: %r" % (flow_authority_calls,))
    if any(n == "human-touch" for n, _ in ledger_calls):
        _g_problems.append("wrote a human-touch ledger row")
    if notify_calls:
        _g_problems.append("pushed a notification: %r" % (notify_calls,))
    if label_adds or label_removes:
        _g_problems.append("touched labels: %r %r" % (label_adds, label_removes))
    if st.get("capacity_wait", {}).get("wa-worker", {}).get("count") != 1:
        _g_problems.append("capacity_wait state not recorded: %r" % (st.get("capacity_wait"),))
    if _g_problems:
        _bad("(ga-9ekn2l-g)", "; ".join(_g_problems))
    else:
        _ok("(ga-9ekn2l-g): reclassified — 1 capacity-wait note, 0 'dispatch failing', "
            "no flow-authority/ledger/push side effects")

    print("\nScenario (ga-9ekn2l-g2): the SAME bead and Pilot log as (g), but the live cap "
          "is READ correctly (throwaway Pilot plist WA=2, 2 wa-worker active): "
          "_pool_has_capacity now says SATURATED and, were it to run first, would "
          "`continue` silently (ga-zowwdz) — the evidence check runs BEFORE it, so the "
          "wait is still reported: ONE capacity-wait note, 0 'dispatch failing', and no "
          "silent 'pool SATURATED — skip alarm'")
    _fd9g2, _plist9g2 = tempfile.mkstemp(prefix="arc-selftest-pilot-", suffix=".plist")
    with os.fdopen(_fd9g2, "wb") as _f9g2:
        plistlib.dump({"EnvironmentVariables": {"PILOT_WA_WORKER_MAX": "2"}}, _f9g2)
    globals()["PILOT_PLIST"] = _plist9g2
    _bd_approved = _wa_store_only(_make_bead(_b9g, labels=list(_LBL9)))
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, [_b9g, "ga-9ekn2l-o1", "ga-9ekn2l-o2"])
    _sh = _sh_wa_two_active
    try:
        # The precondition that gives this scenario its meaning: with THIS plist and THESE
        # sessions the pool-level check answers "saturated". Were it to say "has capacity"
        # or "unknown", the run below would pass for a reason that has nothing to do with
        # which of the two checks comes first.
        _has9g2, _note9g2 = _pool_has_capacity("/x/whatsapp_automation", NOW)
        st = _reset()
        st["first_seen_approved"][_b9g] = NOW - 1774 * 60
        _buf9g2 = io.StringIO()
        with contextlib.redirect_stdout(_buf9g2):
            run_cycle(NOW, st)
        sys.stdout.write(_buf9g2.getvalue())   # keep the suite's own output complete
    finally:
        _sh = _stub_sh_fast
        globals()["PILOT_PLIST"] = _NO_PILOT_PLIST
        os.unlink(_plist9g2)
        _bd_approved = lambda root: [_make_bead(_b9g, labels=list(_LBL9))]   # (g)'s, for (h)…
    cap9g2, df9g2 = _cap_mails(), _df_mails()
    _g2_problems = []
    if _has9g2 or "pool saturated" not in _note9g2 or "cap 2 from plist" not in _note9g2:
        _g2_problems.append("precondition broken — with a plist cap of 2 and 2 active the "
                            "pool-level check must say saturated: %r %r" % (_has9g2, _note9g2))
    if df9g2:
        _g2_problems.append("still alarmed 'dispatch failing': %r" % ([s for s, _ in df9g2],))
    if len(cap9g2) != 1:
        _g2_problems.append("want exactly 1 capacity-wait note, got %d (0 = the wait went "
                            "SILENT behind the pool-level skip)" % len(cap9g2))
    if "pool SATURATED — skip alarm" in _buf9g2.getvalue():
        _g2_problems.append("the silent 'pool SATURATED — skip alarm' path ran for the bead")
    if "capacity wait, NOT dispatch failing" not in _buf9g2.getvalue():
        _g2_problems.append("the evidence diversion did not log")
    if flow_authority_calls or notify_calls or any(n == "human-touch" for n, _ in ledger_calls):
        _g2_problems.append("side effects: flow=%r notify=%r ledger=%r" % (
            flow_authority_calls, notify_calls, [n for n, _ in ledger_calls]))
    if _g2_problems:
        _bad("(ga-9ekn2l-g2)", "; ".join(_g2_problems))
    else:
        _ok("(ga-9ekn2l-g2): plist cap 2 read → the pool-level check says saturated, yet the "
            "wait is reported (1 capacity-wait note, 0 'dispatch failing', no silent skip)")

    print("\nScenario (ga-9ekn2l-h): falsification — SAME bead and fixtures but the "
          "latest evaluating sweep logged a cap line only for OTHER beads → STILL "
          "'dispatch failing' (the fix is not a blanket suppress), and the body says "
          "the cap was checked and is not the cause")
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, ["ga-9ekn2l-o1", "ga-9ekn2l-o2"])
    _sh = _sh_wa_two_active
    st = _reset()
    st["first_seen_approved"][_b9g] = NOW - 1774 * 60
    run_cycle(NOW, st)
    _sh = _stub_sh_fast
    df9h, cap9h = _df_mails(), _cap_mails()
    if (len(df9h) == 1 and not cap9h
            and "Pool-cap evidence (Pilot log): none for this bead" in df9h[0][1]
            and flow_authority_calls == ["approved-starve:%s" % _b9g]
            and any(n == "human-touch" for n, _ in ledger_calls)):
        _ok("(ga-9ekn2l-h): still alarms; body states the cap was checked and is not "
            "the cause; the real alarm keeps its flow-authority claim and ledger row")
    else:
        _bad("(ga-9ekn2l-h)", "df=%r cap=%r flow=%r ledger=%r" % (
             [s for s, _ in df9h], [s for s, _ in cap9h], flow_authority_calls,
             [n for n, _ in ledger_calls]))

    print("\nScenario (ga-9ekn2l-h2): GATE-FIX 1 — SAME bead, but the latest evaluating "
          "sweep DISPATCHED (so it stopped walking its pool): the missing cap line "
          "proves nothing → STILL 'dispatch failing' (nothing is suppressed), but the "
          "body says NÃO MEDIDO, names why, and does NOT assert 'did NOT queue it'")
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, ["ga-9ekn2l-o1", "ga-9ekn2l-o2"],
                                                dispatched=1)
    _sh = _sh_wa_two_active
    st = _reset()
    st["first_seen_approved"][_b9g] = NOW - 1774 * 60
    run_cycle(NOW, st)
    _sh = _stub_sh_fast
    df9h2, cap9h2 = _df_mails(), _cap_mails()
    if (len(df9h2) == 1 and not cap9h2
            and "Pool-cap evidence (Pilot log): NÃO MEDIDO" in df9h2[0][1]
            and "dispatched 1 bead" in df9h2[0][1]
            and "none for this bead" not in df9h2[0][1]
            and "did NOT queue it" not in df9h2[0][1]):
        _ok("(ga-9ekn2l-h2): still alarms; the body says NÃO MEDIDO with the reason, "
            "never the false 'did NOT queue it'")
    else:
        _bad("(ga-9ekn2l-h2)", "df=%r cap=%r body=%r" % (
             [s for s, _ in df9h2], [s for s, _ in cap9h2],
             [l for l in (df9h2[0][1] if df9h2 else "").splitlines() if "Pool-cap" in l]))

    print("\nScenario (ga-9ekn2l-i): falsification — the bead WAS cap-queued, but only "
          "in an OLDER sweep; the latest evaluating sweep (a FULL WALK) does not list "
          "it → STILL 'dispatch failing' (a stale cap line must not hide a genuine "
          "failure)")
    _read_pilot_log_lines = lambda: [
        _cap_pick_line(NOW - 1400, _b9g), _sweep_log_line_slots(NOW - 1399, 3, 1),
        _cap_pick_line(NOW - 700, "ga-9ekn2l-o1"),
        _sweep_log_line_slots(NOW - 40, 3, 1, dispatched=0),
    ]
    st = _reset()
    st["first_seen_approved"][_b9g] = NOW - 1774 * 60
    run_cycle(NOW, st)
    if len(_df_mails()) == 1 and not _cap_mails():
        _ok("(ga-9ekn2l-i): superseded cap line does not suppress")
    else:
        _bad("(ga-9ekn2l-i)", "df=%r cap=%r" % (
             [s for s, _ in _df_mails()], [s for s, _ in _cap_mails()]))

    # ── GATE-FIX 1 (attempt 1 FAIL): a sweep that did not walk everyone must not erase ──
    print("\nScenario (ga-9ekn2l-r): GATE-FIX 1, the REAL REPLAY — sweeps A 16:37:45 "
          "(dispatched=0), B 16:52:20 (dispatched=1, 'Lane small: dispatched 1 (cap=1, "
          "slots_left=0)') and C 17:07:44 (dispatched=0), verbatim. wa-c8s2w is capped "
          "in A and C and has NO line in B only because B never walked it: evidence "
          "must survive B (and B's absences read UNMEASURED), C's full walk refreshes it")
    _shift_r = (NOW - 30) - _ts_epoch(_REAL_SWEEP_B[-1])   # B's complete line -> NOW-30
    _rA, _rB, _rC = (_restamp_real(s, _shift_r)
                     for s in (_REAL_SWEEP_A, _REAL_SWEEP_B, _REAL_SWEEP_C))
    _now_rA, _now_rB, _now_rC = _ts_epoch(_rA[-1]) + 30, NOW, _ts_epoch(_rC[-1]) + 30
    _read_pilot_log_lines = lambda: list(_rA)
    ev_rA = _pilot_cap_evidence(_now_rA)
    _read_pilot_log_lines = lambda: list(_rA) + list(_rB)
    ev_rB = _pilot_cap_evidence(_now_rB)
    _read_pilot_log_lines = lambda: list(_rA) + list(_rB) + list(_rC)
    ev_rC = _pilot_cap_evidence(_now_rC)
    _r_problems = []
    if not (ev_rA is not None and set(ev_rA) == {"wa-c8s2w"} and ev_rA.walked_all
            and ev_rA["wa-c8s2w"]["max"] == 4):
        _r_problems.append("after A: %r walked_all=%r" % (
            ev_rA, getattr(ev_rA, "walked_all", None)))
    if not (ev_rB is not None and set(ev_rB) == {"wa-c8s2w", "wa-jjztr", "wa-0r2bt"}
            and not ev_rB.walked_all and "dispatched 1 bead" in ev_rB.why):
        _r_problems.append("after B (the 16:52 false negative): %r walked_all=%r why=%r" % (
            ev_rB, getattr(ev_rB, "walked_all", None), getattr(ev_rB, "why", None)))
    # C in this trimmed fixture lists only wa-c8s2w; being a full walk it supersedes B's two.
    if not (ev_rC is not None and set(ev_rC) == {"wa-c8s2w"} and ev_rC.walked_all
            and ev_rC["wa-c8s2w"]["max"] == 2):
        _r_problems.append("after C: %r walked_all=%r" % (
            ev_rC, getattr(ev_rC, "walked_all", None)))
    if _r_problems:
        _bad("(ga-9ekn2l-r)", "; ".join(_r_problems))
    else:
        _ok("(ga-9ekn2l-r): wa-c8s2w stays evidence across the dispatching 16:52 sweep "
            "(which reads UNMEASURED); the 17:07 full walk refreshes it and reads measured")

    print("\nScenario (ga-9ekn2l-r2): the same REAL replay END-TO-END at the cycle right "
          "after B — 3 approved beads, all with evidence, with MIXED caps (wa-c8s2w's "
          "kept line says 4>=4, the sweep after says 3>=2): NO 'dispatch failing', ONE "
          "capacity-wait note, naming the POOL's newest cap (2) — not the trigger "
          "bead's own (4), which would flip the fingerprint and mail again at once")
    _rb = ["wa-c8s2w", "wa-jjztr", "wa-0r2bt"]
    _bd_approved = lambda root: [_make_bead(b, labels=list(_LBL9)) for b in _rb]
    _read_pilot_log_lines = lambda: list(_rA) + list(_rB)
    _read_pilot_dispatchable_file = lambda: _dispatchable_front("wa-c8s2w")
    _read_pilot_sweep_pause_state_file = _pause_off
    _sh = _sh_wa_two_active
    st = _reset()
    for _b in _rb:
        st["first_seen_approved"][_b] = NOW - 600 * 60
    run_cycle(NOW, st)
    _sh = _stub_sh_fast
    cap9r, df9r = _cap_mails(), _df_mails()
    _r2_problems = []
    if df9r:
        _r2_problems.append("still alarmed 'dispatch failing': %r" % ([s for s, _ in df9r],))
    if len(cap9r) != 1:
        _r2_problems.append("want exactly 1 capacity-wait note, got %d: %r" % (
            len(cap9r), [s for s, _ in cap9r]))
    else:
        if "teto 2" not in cap9r[0][0] or "teto 4" in cap9r[0][0]:
            _r2_problems.append("note must name the pool's newest cap (2): %r" % cap9r[0][0])
        if "3 bead(s) na fila" not in cap9r[0][0]:
            _r2_problems.append("queue depth should count all 3 beads: %r" % cap9r[0][0])
    if st.get("capacity_wait", {}).get("wa-worker", {}).get("fp") != "wa-worker:2":
        _r2_problems.append("fingerprint should be wa-worker:2: %r" % (st.get("capacity_wait"),))
    if flow_authority_calls or notify_calls or any(n == "human-touch" for n, _ in ledger_calls):
        _r2_problems.append("side effects: flow=%r notify=%r ledger=%r" % (
            flow_authority_calls, notify_calls, [n for n, _ in ledger_calls]))
    if _r2_problems:
        _bad("(ga-9ekn2l-r2)", "; ".join(_r2_problems))
    else:
        _ok("(ga-9ekn2l-r2): the false alarm does not re-fire after the dispatching "
            "sweep; one note, pool-level cap, no flow-authority/ledger/push")

    print("\nScenario (ga-9ekn2l-r3): the same REAL log at the same cycle, but for a bead "
          "with NO cap line at all: still 'dispatch failing' (not suppressed), and since "
          "B did not walk everyone the body says NÃO MEDIDO — never 'did NOT queue it'")
    _b9r3 = "ga-9ekn2l-r3"
    _bd_approved = lambda root: [_make_bead(_b9r3, labels=list(_LBL9))]
    _read_pilot_dispatchable_file = lambda: _dispatchable_front(_b9r3)
    _sh = _sh_wa_two_active
    st = _reset()
    st["first_seen_approved"][_b9r3] = NOW - 600 * 60
    run_cycle(NOW, st)
    _sh = _stub_sh_fast
    df9r3, cap9r3 = _df_mails(), _cap_mails()
    if (len(df9r3) == 1 and not cap9r3
            and "Pool-cap evidence (Pilot log): NÃO MEDIDO" in df9r3[0][1]
            and "dispatched 1 bead" in df9r3[0][1]
            and "none for this bead" not in df9r3[0][1]
            and "did NOT queue it" not in df9r3[0][1]):
        _ok("(ga-9ekn2l-r3): unrelated bead still alarms, honestly — NÃO MEDIDO, with "
            "the reason from the real 16:52 sweep")
    else:
        _bad("(ga-9ekn2l-r3)", "df=%r cap=%r" % (
             [s for s, _ in df9r3], [s for s, _ in cap9r3]))

    print("\nScenario (ga-9ekn2l-w): GATE-FIX 1, the CLASS — every reason a completed "
          "sweep can fail to have walked all its candidates (a dispatch; a lane with no "
          "slot, either lane; a lane loop cut short — the REAL 2026-09-15 line; a "
          "complete line with no counters; an undatable one) KEEPS older evidence and "
          "reads UNMEASURED; the control (a genuine full walk) supersedes and reads "
          "measured. Two more: cap lines of a sweep still running with no completed "
          "sweep at all, and a full walk older than the TTL beside a fresh running line")
    # x is capped in an OLDER completed sweep (cap line + its complete line, both inside
    # the TTL); each case below is the LATER sweep. Without _w_prev x's line would belong
    # to the later sweep's own block and nothing could supersede it.
    _w_x = _cap_pick_line(NOW - 1500, "ga-9ekn2l-wx")
    _w_prev = _sweep_log_line_slots(NOW - 1499, 3, 1)
    _w_cut = _restamp_real([_REAL_LOOP_CUT], (NOW - 150) - _ts_epoch(_REAL_LOOP_CUT))
    _w_cases = [
        ("a dispatch", [_sweep_log_line_slots(NOW - 100, 3, 1, dispatched=1)]),
        ("small lane has no slot", [_sweep_log_line_slots(NOW - 100, 0, 1, dispatched=0)]),
        ("big lane has no slot", [_sweep_log_line_slots(NOW - 100, 3, 0, dispatched=0)]),
        ("lane loop cut short (REAL line)",
         _w_cut + [_sweep_log_line_slots(NOW - 100, 3, 1, dispatched=0)]),
        ("no counters on the line",
         [time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(NOW - 100)) +
          " [pilot-dispatcher] === Pilot sweep complete: dispatched=0 ==="]),
        ("undatable complete line",
         ["[pilot-dispatcher] === Pilot sweep complete: dispatched=0 (small_slots=3 "
          "big_slots=1 dolt_saturated_at_start=0) ==="]),
        ("future-dated full-walk line (+3600s: a stepped clock is not proof)",
         [_sweep_log_line_slots(NOW + 3600, 3, 1, dispatched=0)]),
    ]
    _w_problems = []
    for _w_name, _w_tail in _w_cases:
        _read_pilot_log_lines = lambda: [_w_x, _w_prev] + _w_tail
        _w_ev = _pilot_cap_evidence(NOW)
        if not (_w_ev is not None and "ga-9ekn2l-wx" in _w_ev and not _w_ev.walked_all
                and _w_ev.why):
            _w_problems.append("%s: got %r walked_all=%r why=%r" % (
                _w_name, _w_ev, getattr(_w_ev, "walked_all", None),
                getattr(_w_ev, "why", None)))
    _read_pilot_log_lines = lambda: [
        _w_x, _w_prev, _sweep_log_line_slots(NOW - 100, 3, 1, dispatched=0)]
    _w_ctl = _pilot_cap_evidence(NOW)
    if not (_w_ctl is not None and "ga-9ekn2l-wx" not in _w_ctl and _w_ctl.walked_all):
        _w_problems.append("control (full walk): got %r walked_all=%r" % (
            _w_ctl, getattr(_w_ctl, "walked_all", None)))
    # The cut-short flag belongs to ONE sweep: a clean full walk that follows a cut-short
    # one is a full walk again. A flag that leaked across sweeps would keep x for good.
    _w_cut2 = _restamp_real([_REAL_LOOP_CUT], (NOW - 800) - _ts_epoch(_REAL_LOOP_CUT))
    _read_pilot_log_lines = lambda: [
        _w_x, _w_prev] + _w_cut2 + [
        _sweep_log_line_slots(NOW - 790, 3, 1, dispatched=0),   # cut short: keeps x
        _sweep_log_line_slots(NOW - 100, 3, 1, dispatched=0)]   # clean: supersedes
    _w_leak = _pilot_cap_evidence(NOW)
    if not (_w_leak is not None and "ga-9ekn2l-wx" not in _w_leak and _w_leak.walked_all):
        _w_problems.append("clean full walk after a cut-short sweep: got %r walked_all=%r" % (
            _w_leak, getattr(_w_leak, "walked_all", None)))
    # A sweep that STARTED and never completed (100 of 1059 real starts; one left cap lines
    # behind) walked an unknown part of its pool. Its lines must not be inherited by the next
    # sweep's block: a later genuine full walk supersedes them; a later non-walk keeps them.
    _w_start = lambda t: (time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(t))
                          + " [pilot-dispatcher] === Pilot sweep start (DRY_RUN=0) ===")
    _read_pilot_log_lines = lambda: [
        _w_x, _w_prev,
        _w_start(NOW - 1400), _cap_pick_line(NOW - 1300, "ga-9ekn2l-wa"),   # never completed
        _w_start(NOW - 600), _sweep_log_line_slots(NOW - 100, 3, 1, dispatched=0)]
    _w_ab = _pilot_cap_evidence(NOW)
    if not (_w_ab is not None and dict(_w_ab) == {} and _w_ab.walked_all):
        _w_problems.append("aborted sweep bled into the next full walk: got %r walked_all=%r" % (
            _w_ab, getattr(_w_ab, "walked_all", None)))
    _read_pilot_log_lines = lambda: [
        _w_x, _w_prev,
        _w_start(NOW - 1400), _cap_pick_line(NOW - 1300, "ga-9ekn2l-wa"),
        _w_start(NOW - 600), _sweep_log_line_slots(NOW - 100, 3, 1, dispatched=1)]
    _w_ab2 = _pilot_cap_evidence(NOW)
    if not (_w_ab2 is not None and set(_w_ab2) == {"ga-9ekn2l-wx", "ga-9ekn2l-wa"}
            and not _w_ab2.walked_all):
        _w_problems.append("aborted sweep's lines lost under a non-walk: got %r walked_all=%r" % (
            _w_ab2, getattr(_w_ab2, "walked_all", None)))
    _read_pilot_log_lines = lambda: [_cap_pick_line(NOW - 100, "ga-9ekn2l-wr")]
    _w_run = _pilot_cap_evidence(NOW)
    if not (_w_run is not None and set(_w_run) == {"ga-9ekn2l-wr"} and not _w_run.walked_all
            and "COMPLETED" in _w_run.why):
        _w_problems.append("running-only: got %r walked_all=%r why=%r" % (
            _w_run, getattr(_w_run, "walked_all", None), getattr(_w_run, "why", None)))
    _read_pilot_log_lines = lambda: [
        _sweep_log_line_slots(NOW - 2000, 3, 1, dispatched=0),
        _cap_pick_line(NOW - 100, "ga-9ekn2l-ws")]
    _w_old = _pilot_cap_evidence(NOW)
    if not (_w_old is not None and set(_w_old) == {"ga-9ekn2l-ws"} and not _w_old.walked_all
            and "older than" in _w_old.why):
        _w_problems.append("stale full walk: got %r walked_all=%r why=%r" % (
            _w_old, getattr(_w_old, "walked_all", None), getattr(_w_old, "why", None)))
    if _w_problems:
        _bad("(ga-9ekn2l-w)", "; ".join(_w_problems))
    else:
        _ok("(ga-9ekn2l-w): 7 non-walk classes + running-only + stale-walk keep evidence "
            "and read UNMEASURED; the control full walk supersedes and reads measured, "
            "also right after a cut-short or an aborted sweep")

    # ── ga-iis05u: a sweep LONGER than the LOG_TAIL window ──
    print("\nScenario (ga-iis05u): the REAL wa-vp3yqi cession line (a P2 ceded to a P1 behind "
          "wa-worker 2/2) is the FIRST line of a sweep that outgrows the LOG_TAIL window. The "
          "reader grows the window back to the sweep's start line, so the Pilot's own statement "
          "of why the bead waits is still seen (capacity wait, no starving alarm); when the start "
          "is out of reach the sweep reads UNMEASURED, never 'walked every candidate'")
    import tempfile as _tf_i5

    def _i5_line(t, text):
        return (time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(t))
                + " [pilot-dispatcher] " + text + "\n")

    def _i5_log(n_filler):
        out = [_i5_line(NOW - 600, "=== Pilot sweep start (DRY_RUN=0) ==="),
               _i5_line(NOW - 599, "ga-5fn5p3: wa-vp3yqi P2 cedida a P0/P1 de whatsapp_automation "
                                   "(P1 wa-hut4l5.4 waits behind wa-worker 2/2) — not claimed, no "
                                   "writes this sweep; stays story:approved and is re-evaluated "
                                   "every sweep.")]
        out += [_i5_line(NOW - 598, "  [small] wa-fill%04d P2 — some candidate title" % k)
                for k in range(n_filler)]
        out.append(_i5_line(NOW - 30, "=== Pilot sweep complete: dispatched=0 (small_slots=3 "
                                      "big_slots=1 dolt_saturated_at_start=0) ==="))
        return out

    _i5_saved = (globals()["PILOT_LOG"], globals()["LOG_TAIL"],
                 globals()["_CAP_WINDOW_GROW_MAX"], _read_pilot_log_lines)
    _i5_problems = []
    try:
        _read_pilot_log_lines = None     # the REAL window (_tail_whole_sweep), not the seam
        globals()["LOG_TAIL"] = 40
        with _tf_i5.TemporaryDirectory() as _i5_dir:
            globals()["PILOT_LOG"] = os.path.join(_i5_dir, "pilot-dispatcher.log")

            def _i5_read(lines, grow_max=_i5_saved[2]):
                with open(globals()["PILOT_LOG"], "w") as _f:
                    _f.writelines(lines)
                globals()["_CAP_WINDOW_GROW_MAX"] = grow_max
                return _pilot_cap_evidence(NOW)

            _i5_ctl = _i5_read(_i5_log(10))                 # 14 lines: the sweep fits the window
            if not (_i5_ctl is not None and _i5_ctl.walked_all
                    and (_i5_ctl.get("wa-vp3yqi") or {}).get("ceded_to") == "wa-hut4l5.4"):
                _i5_problems.append("control (sweep fits the window): got %r walked_all=%r" % (
                    _i5_ctl, getattr(_i5_ctl, "walked_all", None)))
            _i5_big = _i5_read(_i5_log(100))                # 104 lines > the 40-line window
            if not (_i5_big is not None and _i5_big.walked_all
                    and (_i5_big.get("wa-vp3yqi") or {}).get("ceded_to") == "wa-hut4l5.4"):
                _i5_problems.append("sweep longer than the window: want the front bead's "
                                    "cession seen and walked_all, got keys=%r walked_all=%r" % (
                                    list(_i5_big or {}), getattr(_i5_big, "walked_all", None)))
            _i5_far = _i5_read(_i5_log(100), grow_max=20)   # start line 100+ lines back: out of reach
            if not (_i5_far is not None and "wa-vp3yqi" not in _i5_far and not _i5_far.walked_all
                    and "begins inside" in _i5_far.why):
                _i5_problems.append("start out of reach: want UNMEASURED naming the window, got "
                                    "keys=%r walked_all=%r why=%r" % (
                                    list(_i5_far or {}), getattr(_i5_far, "walked_all", None),
                                    getattr(_i5_far, "why", None)))
            _i5_all = _i5_log(100)
            _i5_rot = _i5_read(_i5_all[1:2] + _i5_all[-1:])  # 2 lines: starts mid-sweep, shorter than the window
            if not (_i5_rot is not None and _i5_rot.walked_all):
                _i5_problems.append("short rotated log (nothing cut by the window) must keep "
                                    "reading as before: got %r walked_all=%r" % (
                                    _i5_rot, getattr(_i5_rot, "walked_all", None)))
    finally:
        globals()["PILOT_LOG"], globals()["LOG_TAIL"], globals()["_CAP_WINDOW_GROW_MAX"] = (
            _i5_saved[0], _i5_saved[1], _i5_saved[2])
        _read_pilot_log_lines = _i5_saved[3]
    if _i5_problems:
        _bad("(ga-iis05u)", "; ".join(_i5_problems))
    else:
        _ok("(ga-iis05u): control + a sweep longer than the window keep the front bead's "
            "cession line; start out of reach reads UNMEASURED; a short rotated log is unchanged")

    # ── ga-i2uwym: a sweep whose dispatch phase was HALTED / DEFERRED did not walk everyone ──
    print("\nScenario (ga-i2uwym-a): the REAL 2026-10-06 07:11 sweep, verbatim — its dispatch "
          "phase was HALTED (time-budget, 974s > 900s) with candidates un-attempted, yet its "
          "complete line reads dispatched=0 with both lanes free and NO 'stopping ... loop' "
          "line. It is not a full walk: it must not erase the cap evidence the sweep before "
          "it left, and its absences read UNMEASURED, naming the halt")
    _i2_shift = (NOW - 100) - _ts_epoch(_REAL_I2_HALT[-1])
    _i2_halt = _restamp_real(_REAL_I2_HALT, _i2_shift)
    # wa-ulioob capped in an older full walk, 10 min before the halted sweep (the REAL cap line
    # is 48 min before it — past the TTL on its own, which is the second half of the check).
    _i2_prev = [_cap_pick_line(NOW - 700, "wa-ulioob"),
                _sweep_log_line_slots(NOW - 660, 3, 1, dispatched=0)]
    _read_pilot_log_lines = lambda: list(_i2_prev) + list(_i2_halt)
    _i2a = _pilot_cap_evidence(NOW)
    _read_pilot_log_lines = lambda: (_restamp_real([_REAL_I2_CAP, _REAL_I2_CAP_SWEEP], _i2_shift)
                                     + list(_i2_halt))
    _i2a_real = _pilot_cap_evidence(NOW)
    _i2a_problems = []
    if not (_i2a is not None and "wa-ulioob" in _i2a and not _i2a.walked_all
            and "HALTED" in _i2a.why and "time-budget" in _i2a.why):
        _i2a_problems.append("halted sweep after a cap line: got %r walked_all=%r why=%r" % (
            _i2a, getattr(_i2a, "walked_all", None), getattr(_i2a, "why", None)))
    if not (_i2a_real is not None and not _i2a_real.walked_all
            and "HALTED" in _i2a_real.why):
        _i2a_problems.append("the REAL 06:23/06:29/07:11 replay: got %r walked_all=%r why=%r" % (
            _i2a_real, getattr(_i2a_real, "walked_all", None), getattr(_i2a_real, "why", None)))
    if _i2a_problems:
        _bad("(ga-i2uwym-a)", "; ".join(_i2a_problems))
    else:
        _ok("(ga-i2uwym-a): the HALTED 07:11 sweep keeps the older cap evidence and reads "
            "UNMEASURED, with the halt reason in the body clause")

    print("\nScenario (ga-i2uwym-b): GATE-FIX 1 (attempt 1 FAIL) — the REAL 2026-10-06 07:35:49 / "
          "07:43:36 sweep, verbatim: 'pool-routed candidates DEFERRED this sweep' (one slow "
          "spawn per sweep) then a complete line with dispatched=0 and both lanes free. It IS "
          "a full walk for cap evidence: dispatch_lane() cap-probes every pool-routed candidate "
          "BEFORE it can be deferred (full pool → QUEUED line + continue; only a pool WITH "
          "ROOM reaches the deferral), so a bead with no cap line there is positively 'not "
          "held at the cap'. It must SUPERSEDE the older cap line — reading it UNMEASURED kept "
          "'queued at the cap' alive as a capacity wait, for up to 30 min, for a bead whose "
          "pool the newest sweep had just measured as having room")
    _i2_dshift = (NOW - 100) - _ts_epoch(_REAL_I2_DEFER[-1])
    _i2_defer = _restamp_real(_REAL_I2_DEFER, _i2_dshift)
    _read_pilot_log_lines = lambda: list(_i2_prev) + list(_i2_defer)
    _i2b = _pilot_cap_evidence(NOW)
    _i2b_problems = []
    if not (_i2b is not None and "wa-ulioob" not in _i2b and _i2b.walked_all):
        _i2b_problems.append("a DEFERRED sweep must supersede older cap evidence as a full "
                             "walk: got %r walked_all=%r why=%r" % (
                                 _i2b, getattr(_i2b, "walked_all", None),
                                 getattr(_i2b, "why", None)))
    # end to end, the CONSEQUENCE the reviewer measured: the bead the older sweep cap-queued
    # must reach the NORMAL alarm — measured negative, 'did NOT queue it' (accurate: its pool
    # had room, the Pilot parked it on purpose) — and NOT the 'capacity wait' note that the
    # retained cap line used to raise.
    _b9i2b = "wa-ulioob"
    _bd_approved = lambda root: [_make_bead(_b9i2b, labels=list(_LBL9))]
    _read_pilot_dispatchable_file = lambda: _dispatchable_front(_b9i2b)
    _read_pilot_sweep_pause_state_file = _pause_off
    _sh = _sh_wa_two_active
    st = _reset()
    st["first_seen_approved"][_b9i2b] = NOW - 600 * 60
    run_cycle(NOW, st)
    _sh = _stub_sh_fast
    df9i2b, cap9i2b = _df_mails(), _cap_mails()
    if not (len(df9i2b) == 1 and not cap9i2b
            and "walked every candidate and did NOT queue it" in df9i2b[0][1]
            and "NÃO MEDIDO" not in df9i2b[0][1].split("Pool-cap evidence", 1)[-1]):
        _i2b_problems.append("end to end: df=%r cap=%r body=%r" % (
            [s for s, _ in df9i2b], [s for s, _ in cap9i2b],
            [l for l in (df9i2b[0][1] if df9i2b else "").splitlines() if "Pool-cap" in l]))
    if _i2b_problems:
        _bad("(ga-i2uwym-b)", "; ".join(_i2b_problems))
    else:
        _ok("(ga-i2uwym-b): the DEFERRED 07:43 sweep is a full walk — it supersedes the older "
            "cap line, and the bead gets the normal, accurate 'did NOT queue it' alarm, not a "
            "stale capacity-wait note")

    print("\nScenario (ga-i2uwym-c): END-TO-END on the REAL 07:11 sweep — a buildable bead the "
          "halted sweep never reached has no cap line: it still alarms (fail toward alarming) "
          "but the body says NÃO MEDIDO and names the halt — never the false 'walked every "
          "candidate and did NOT queue it' that sent the 28 mails")
    _b9i2 = "ga-i2uwym-c"
    _bd_approved = lambda root: [_make_bead(_b9i2, labels=list(_LBL9))]
    _read_pilot_log_lines = lambda: list(_i2_halt)
    _read_pilot_dispatchable_file = lambda: _dispatchable_front(_b9i2)
    _read_pilot_sweep_pause_state_file = _pause_off
    _sh = _sh_wa_two_active
    st = _reset()
    st["first_seen_approved"][_b9i2] = NOW - 600 * 60
    run_cycle(NOW, st)
    _sh = _stub_sh_fast
    df9i2, cap9i2 = _df_mails(), _cap_mails()
    if (len(df9i2) == 1 and not cap9i2
            and "Pool-cap evidence (Pilot log): NÃO MEDIDO" in df9i2[0][1]
            and "HALTED" in df9i2[0][1] and "time-budget" in df9i2[0][1]
            and "none for this bead" not in df9i2[0][1]
            and "did NOT queue it" not in df9i2[0][1]):
        _ok("(ga-i2uwym-c): still alarms, honestly — NÃO MEDIDO naming the HALTED "
            "dispatch phase; the false 'did NOT queue it' is gone")
    else:
        _bad("(ga-i2uwym-c)", "df=%r cap=%r body=%r" % (
             [s for s, _ in df9i2], [s for s, _ in cap9i2],
             [l for l in (df9i2[0][1] if df9i2 else "").splitlines() if "Pool-cap" in l]))

    print("\nScenario (ga-i2uwym-d): the CLASS — the other shapes of a HALTED dispatch phase (the "
          "REAL 09:34 session-count-unreadable halt; the closing 'was HALTED' line alone, its "
          "WARN fallen off the tail) KEEP older evidence and read UNMEASURED; EVERY deferral "
          "(pool-routed, per-bead, pool top-up) is a candidate the Pilot cap-measured first or "
          "no candidate at all, so each stays a FULL walk; a halt's marker is anchored on "
          "ga-5je3zv (a candidate TITLE or the ga-in9ebr WARN is not a halt); and the halt "
          "flag AND its wording belong to ONE sweep — nothing leaks into the next")
    _i2_t = lambda t, text: (time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(t))
                             + " [pilot-dispatcher] " + text)
    # The unreadable-count halt is the REAL 09:34:24 sweep, verbatim (restamped, spacing kept).
    # The shapes below that the real log does not hold are copied from pilot-dispatcher.sh
    # (ga-5je3zv / ga-6hr8p7 log/warn calls): the closing line alone, the per-bead deferral
    # and the pool top-up deferral.
    _i2_unread_real = _restamp_real(
        _REAL_I2_UNREAD, (NOW - 100) - _ts_epoch(_REAL_I2_UNREAD[-1]))
    _i2_unread = _i2_unread_real[1]    # the real ga-5je3zv WARN, alone (no complete line)
    _i2_close = _i2_t(NOW - 140, "ga-5je3zv: dispatch phase was HALTED this sweep "
                      "(time-budget) after 974s; dispatched=0 — candidates not attempted stay "
                      "story:approved for the next sweep.")
    _i2_spawn = _i2_t(NOW - 150, "  ga-6hr8p7: spawn of wa-worker for wa-x DEFERRED — a spawn "
                      "earlier this sweep was slow (>= 60s or timed out); one slow spawn per "
                      "sweep (claim released, story:approved + gc.routed_to=wa-worker kept; "
                      "the next sweep retries).")
    _i2_topup = _i2_t(NOW - 150, "  ga-6hr8p7: pool top-up spawn for wa-worker (2) DEFERRED — a "
                      "spawn earlier this sweep was slow (>= 60s or timed out); one slow spawn "
                      "per sweep, the next sweep's live count decides.")
    _i2_done = _sweep_log_line_slots(NOW - 100, 3, 1, dispatched=0)
    _i2_cases = [
        ("REAL session-count-unreadable halt", list(_i2_unread_real), "session-count-unreadable"),
        ("closing 'was HALTED' line alone", [_i2_close, _i2_done], "HALTED"),
    ]
    _i2d_problems = []
    for _i2_name, _i2_tail, _i2_word in _i2_cases:
        _read_pilot_log_lines = lambda: list(_i2_prev) + _i2_tail
        _i2d = _pilot_cap_evidence(NOW)
        if not (_i2d is not None and "wa-ulioob" in _i2d and not _i2d.walked_all
                and _i2_word in _i2d.why):
            _i2d_problems.append("%s: got %r walked_all=%r why=%r" % (
                _i2_name, _i2d, getattr(_i2d, "walked_all", None), getattr(_i2d, "why", None)))
    # control 1: a deferral is no un-attempted candidate — the per-bead dispatch_one one sits in
    # the ELSE of `live >= MAX` (after "not at cap" was read), the pool-routed one after the
    # pre-claim cap probe, the pool top-up one defers a spawn and no candidate — so each is still
    # a full walk that supersedes the older cap line (GATE-FIX 1, same reading as scenario b).
    for _i2_name, _i2_defer_line in (("per-bead dispatch_one deferral", _i2_spawn),
                                     ("pool top-up deferral", _i2_topup),
                                     ("pool-routed deferral (REAL 07:35)", _i2_defer[0])):
        _read_pilot_log_lines = lambda: list(_i2_prev) + [_i2_defer_line, _i2_done]
        _i2_ctl = _pilot_cap_evidence(NOW)
        if not (_i2_ctl is not None and "wa-ulioob" not in _i2_ctl and _i2_ctl.walked_all):
            _i2d_problems.append("%s wrongly read as a non-walk: got %r walked_all=%r why=%r" % (
                _i2_name, _i2_ctl, getattr(_i2_ctl, "walked_all", None),
                getattr(_i2_ctl, "why", None)))
    # control 2: the halted sweep's OWN cap lines are still evidence (it walked those beads).
    _read_pilot_log_lines = lambda: list(_i2_prev) + [
        _cap_pick_line(NOW - 160, "wa-own"), _i2_unread, _i2_done]
    _i2_own = _pilot_cap_evidence(NOW)
    if not (_i2_own is not None and {"wa-ulioob", "wa-own"} <= set(_i2_own)
            and not _i2_own.walked_all):
        _i2d_problems.append("halted sweep's own cap line lost: got %r" % (_i2_own,))
    # control 3: no leak — a halted sweep, then a CLEAN full walk → supersedes, reads measured.
    _read_pilot_log_lines = lambda: list(_i2_prev) + [
        _i2_unread, _sweep_log_line_slots(NOW - 140, 3, 1, dispatched=0),
        _sweep_log_line_slots(NOW - 60, 3, 1, dispatched=0)]
    _i2_leak = _pilot_cap_evidence(NOW)
    if not (_i2_leak is not None and "wa-ulioob" not in _i2_leak and _i2_leak.walked_all):
        _i2d_problems.append("a clean full walk after a halted sweep did not supersede: "
                             "got %r walked_all=%r" % (_i2_leak, getattr(_i2_leak, "walked_all", None)))
    # control 4: no WORDING leak. A halted sweep completes; the NEXT sweep is cut by a plain lane
    # loop 'stopping ... loop' — its why must be the lane-loop sentence, not the halt's. (The flag
    # resetting was pinned by control 3; a wording left un-reset passed every test — the
    # reviewer's low finding — and would blame a halt for a sweep that never had one.)
    _read_pilot_log_lines = lambda: list(_i2_prev) + [
        _i2_unread, _i2_close, _sweep_log_line_slots(NOW - 130, 3, 1, dispatched=0),
        _REAL_LOOP_CUT, _sweep_log_line_slots(NOW - 60, 3, 1, dispatched=0)]
    _i2_wl1 = _pilot_cap_evidence(NOW)
    if not (_i2_wl1 is not None and not _i2_wl1.walked_all
            and "lane loop was cut short" in _i2_wl1.why and "HALTED" not in _i2_wl1.why):
        _i2d_problems.append("the halt's wording leaked into the next sweep's verdict: got "
                             "walked_all=%r why=%r" % (getattr(_i2_wl1, "walked_all", None),
                                                       getattr(_i2_wl1, "why", None)))
    # control 5: same, through the OTHER reset — a halted sweep that never completed (a later
    # 'Pilot sweep start' arrives first) must not lend its halt wording to the sweep after it.
    _i2_start = _i2_t(NOW - 120, "=== Pilot sweep start (DRY_RUN=0) ===")
    _read_pilot_log_lines = lambda: list(_i2_prev) + [
        _i2_unread, _i2_start, _REAL_LOOP_CUT,
        _sweep_log_line_slots(NOW - 60, 3, 1, dispatched=0)]
    _i2_wl2 = _pilot_cap_evidence(NOW)
    if not (_i2_wl2 is not None and not _i2_wl2.walked_all
            and "lane loop was cut short" in _i2_wl2.why and "HALTED" not in _i2_wl2.why):
        _i2d_problems.append("an aborted halted sweep's wording leaked past the next start "
                             "marker: got walked_all=%r why=%r" % (
                                 getattr(_i2_wl2, "walked_all", None),
                                 getattr(_i2_wl2, "why", None)))
    # control 6: the marker is the ga-5je3zv line, not any line that merely contains the words.
    #   (a) the Pilot logs candidate TITLES ("[small] <id> P1 — <title>"); a bead titled with the
    #       halt phrase must not flag its whole sweep as halted;
    #   (b) the REAL ga-in9ebr WARN says "the dispatch phase is HALTED" — a different sentence.
    _i2_title = _i2_t(NOW - 150, "  [small] wa-title P1 — dispatch phase HALTED (time-budget): "
                      "o Pilot parou de despachar?")
    for _i2_name, _i2_noise in (("a candidate title containing the halt phrase", _i2_title),
                                ("the REAL ga-in9ebr 'dispatch phase is HALTED' WARN",
                                 _i2_unread_real[0])):
        _read_pilot_log_lines = lambda: list(_i2_prev) + [_i2_noise, _i2_done]
        _i2_anch = _pilot_cap_evidence(NOW)
        if not (_i2_anch is not None and "wa-ulioob" not in _i2_anch and _i2_anch.walked_all):
            _i2d_problems.append("%s flagged a clean sweep as halted: got %r walked_all=%r "
                                 "why=%r" % (_i2_name, _i2_anch,
                                             getattr(_i2_anch, "walked_all", None),
                                             getattr(_i2_anch, "why", None)))
    if _i2d_problems:
        _bad("(ga-i2uwym-d)", "; ".join(_i2d_problems))
    else:
        _ok("(ga-i2uwym-d): the real unreadable-count halt and the closing line keep evidence "
            "and read UNMEASURED; all 3 deferral shapes stay full walks; own cap lines "
            "survive; no flag or wording leaks into the next sweep; the halt marker is "
            "anchored on ga-5je3zv")

    print("\nScenario (ga-9ekn2l-j): volume — 3 cap-queued beads x every rig → ONE "
          "note per pool, none inside the backoff, repeat #2 after 1h, and a change "
          "of the cap itself fires immediately (a per-bead policy would mail once "
          "per bead as the queue drains)")
    _beads_j = ["ga-9ekn2l-j0", "ga-9ekn2l-j1", "ga-9ekn2l-j2"]
    _bd_approved = lambda root: [_make_bead(b, labels=list(_LBL9)) for b in _beads_j]
    _read_pilot_dispatchable_file = lambda: None
    st = _reset()
    for _bj in _beads_j:
        st["first_seen_approved"][_bj] = NOW - 1774 * 60
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, _beads_j)
    run_cycle(NOW, st)
    n9j1, subj9j1 = len(_cap_mails()), [s for s, _ in _cap_mails()]
    _reset_captures()
    _t2 = NOW + 600
    _read_pilot_log_lines = lambda: _cap_log_at(_t2, _beads_j)
    run_cycle(_t2, st)
    n9j2 = len(_cap_mails())
    _reset_captures()
    _t3 = NOW + 3700
    _read_pilot_log_lines = lambda: _cap_log_at(_t3, _beads_j)
    run_cycle(_t3, st)
    n9j3, subj9j3 = len(_cap_mails()), [s for s, _ in _cap_mails()]
    _reset_captures()
    _t4 = NOW + 4300
    _read_pilot_log_lines = lambda: _cap_log_at(_t4, _beads_j, live=4, cap=4)
    run_cycle(_t4, st)
    n9j4, subj9j4 = len(_cap_mails()), [s for s, _ in _cap_mails()]
    if (n9j1 == 1 and n9j2 == 0 and n9j3 == 1 and "repeat #2" in subj9j3[0]
            and n9j4 == 1 and "teto 4" in subj9j4[0] and "repeat" not in subj9j4[0]
            and not _df_mails()):
        _ok("(ga-9ekn2l-j): 1 note / 0 inside backoff / repeat #2 at +1h / immediate "
            "note when the cap moved 2->4; never 'dispatch failing'")
    else:
        _bad("(ga-9ekn2l-j)", "n1=%s n2=%s n3=%s(%s) n4=%s(%s)" % (
             n9j1, n9j2, n9j3, subj9j3, n9j4, subj9j4))

    print("\nScenario (ga-9ekn2l-l): third state — cap evidence UNMEASURED (None) → "
          "the alarm is kept and its body says NÃO MEDIDO, never 'not held'")
    _b9l = "ga-9ekn2l-l"
    _bd_approved = lambda root: [_make_bead(_b9l, labels=list(_LBL9))]
    _read_pilot_log_lines = lambda: _pilot_recent()
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_sweep_pause_state_file = lambda: None
    st = _reset()
    st["first_seen_approved"][_b9l] = NOW - 1774 * 60
    _process_store(RIG_ROOTS[0], NOW, st, True, set(), set())   # cap_evidence defaults to None
    df9l = _df_mails()
    if (len(df9l) == 1 and "NÃO MEDIDO" in df9l[0][1]
            and "none for this bead" not in df9l[0][1] and not _cap_mails()):
        _ok("(ga-9ekn2l-l): unmeasured cap evidence alarms and says NÃO MEDIDO")
    else:
        _bad("(ga-9ekn2l-l)", "df=%r cap=%r" % (df9l, _cap_mails()))

    print("\nScenario (ga-9ekn2l-m): DRY_RUN — a cap-contained bead mails nothing and "
          "records no capacity_wait state")
    globals()["DRY_RUN"] = True
    _bd_approved = lambda root: [_make_bead(_b9g, labels=list(_LBL9))]
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, [_b9g])
    _read_pilot_sweep_pause_state_file = _pause_off
    st = _reset()
    st["first_seen_approved"][_b9g] = NOW - 1774 * 60
    run_cycle(NOW, st)
    globals()["DRY_RUN"] = False
    if not mail_calls and not st.get("capacity_wait"):
        _ok("(ga-9ekn2l-m): DRY_RUN sent nothing and recorded nothing")
    else:
        _bad("(ga-9ekn2l-m)", "mail=%r state=%r" % (mail_calls, st.get("capacity_wait")))

    print("\nScenario (ga-9ekn2l-o): _prune_state expires a stale capacity_wait entry "
          "(>7d) and keeps a fresh one")
    st = _reset()
    st["capacity_wait"] = {
        "wa-worker": {"last": NOW - 8 * 86400, "count": 2, "fp": "wa-worker:2"},
        "ps-worker": {"last": NOW - 3600, "count": 1, "fp": "ps-worker:1"}}
    _prune_state(st, NOW)
    if "wa-worker" not in st["capacity_wait"] and "ps-worker" in st["capacity_wait"]:
        _ok("(ga-9ekn2l-o): stale capacity_wait pruned, fresh kept")
    else:
        _bad("(ga-9ekn2l-o)", "got %r" % (st["capacity_wait"],))

    print("\nScenario (ga-9ekn2l-e2): self-audit fix — a READABLE log that holds no "
          "evaluating sweep at all (only whole-sweep deferrals) is 'don't know' "
          "(None), never 'measured: nothing is capped' ({})")
    _read_pilot_log_lines = lambda: [_sweep_deferred_line9(NOW - 900),
                                     _sweep_deferred_line9(NOW - 300)]
    ev9e2 = _pilot_cap_evidence(NOW)
    _read_pilot_log_lines = lambda: [_sweep_deferred_line9(NOW - 300),
                                     _cap_pick_line(NOW - 100, "ga-9ekn2l-e2")]
    ev9e2b = _pilot_cap_evidence(NOW)
    if ev9e2 is None and ev9e2b is not None and "ga-9ekn2l-e2" in ev9e2b:
        _ok("(ga-9ekn2l-e2): deferral-only log -> None; a datable cap line proves "
            "a sweep evaluated -> measured")
    else:
        _bad("(ga-9ekn2l-e2)", "deferral-only=%r with-cap-line=%r" % (ev9e2, ev9e2b))

    print("\nScenario (ga-9ekn2l-f2): self-audit fix — a cap line dated in the FUTURE "
          "beyond the clock-skew allowance is dropped (a stepped clock must not make "
          "old evidence look fresh); one inside the allowance is kept")
    _read_pilot_log_lines = lambda: [
        _cap_pick_line(NOW + 3600, "ga-9ekn2l-future"),
        _cap_pick_line(NOW + 60, "ga-9ekn2l-skew"),
        _sweep_log_line_slots(NOW - 10, 3, 1)]
    # list order is chronological order; the timestamps are deliberately NOT — that is
    # what a stepped clock looks like. Both cap lines belong to the sweep that ends at
    # the complete line, so only the future-dating rule can tell them apart.
    ev9f2 = _pilot_cap_evidence(NOW)
    # ...and if the ONLY evaluation proof is future-dated, it must not count as a fresh
    # measurement either: unmeasured (None), not "measured: nothing capped" ({}).
    _read_pilot_log_lines = lambda: [_cap_pick_line(NOW + 3600, "ga-9ekn2l-future")]
    ev9f2b = _pilot_cap_evidence(NOW)
    if ev9f2 is not None and set(ev9f2) == {"ga-9ekn2l-skew"} and ev9f2b is None:
        _ok("(ga-9ekn2l-f2): +3600s dropped, +60s kept; future-only proof -> unmeasured")
    else:
        _bad("(ga-9ekn2l-f2)", "got %r; future-only=%r" % (ev9f2, ev9f2b))

    print("\nScenario (ga-9ekn2l-p): a CORRUPT capacity_wait record (non-numeric "
          "'count') must not abort the rig's cycle — the note still goes out. ('last' "
          "is deliberately left numeric: a corrupt 'last' never gets this far, the "
          "shared _prune_state() at the top of run_cycle() trips on it first — a "
          "pre-existing fragility of every state bucket, not this change's scope)")
    _b9p = "ga-9ekn2l-p"
    _bd_approved = lambda root: [_make_bead(_b9p, labels=list(_LBL9))]
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, [_b9p])
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_sweep_pause_state_file = _pause_off
    st = _reset()
    st["first_seen_approved"][_b9p] = NOW - 1774 * 60
    st["capacity_wait"] = {"wa-worker": {"last": NOW - 60, "count": "x", "fp": "wa-worker:2"}}
    _p_exc = None
    try:
        run_cycle(NOW, st)
    except Exception as _e:   # run_cycle fail-opens per rig, so also inspect the log below
        _p_exc = _e
    if _p_exc is None and len(_cap_mails()) == 1 and st["capacity_wait"]["wa-worker"]["count"] == 1:
        _ok("(ga-9ekn2l-p): corrupt record treated as 'no prior note'; note sent, "
            "state rewritten clean")
    else:
        _bad("(ga-9ekn2l-p)", "exc=%r mails=%r state=%r" % (
             _p_exc, [s for s, _ in _cap_mails()], st.get("capacity_wait")))

    print("\nScenario (ga-9ekn2l-q): a FAILED mail send is logged (never silent); "
          "state is still recorded, same convention as _alarm_starving")
    import io as _io9, contextlib as _ctx9
    _do_mail_mayor = lambda subject, body: False
    _bd_approved = lambda root: [_make_bead(_b9p, labels=list(_LBL9))]
    st = _reset()
    st["first_seen_approved"][_b9p] = NOW - 1774 * 60
    _q_buf = _io9.StringIO()
    with _ctx9.redirect_stdout(_q_buf):
        run_cycle(NOW, st)
    _do_mail_mayor = _stub_mail
    if ("capacity-wait mail" in _q_buf.getvalue() and "FAILED" in _q_buf.getvalue()
            and st.get("capacity_wait", {}).get("wa-worker", {}).get("count") == 1):
        _ok("(ga-9ekn2l-q): failed send logged WARN; state recorded")
    else:
        _bad("(ga-9ekn2l-q)", "log=%r state=%r" % (
             [l for l in _q_buf.getvalue().splitlines() if "capacity" in l][:3],
             st.get("capacity_wait")))

    # ── ga-80yi6w (scope extension, Mayor 14/10): a P2+ bead CEDED to a P0/P1 by the priority ──
    # yield (ga-5fn5p3) is a capacity wait, not "dispatch failing". Measured 14/10: wa-i4rygj,
    # wa-ul6arx.1, wa-1bthqx ... each drew its own starving mail while the Pilot log said, per
    # sweep, "cedida a P0/P1 ... (P1 <waiter> waits behind wa-worker 3/2)". The fixtures below
    # use the REAL line shape of pilot-dispatcher.log (verified 14/10, three emitter tails).
    def _cede_line(epoch, bead, waiter="wa-hut4l5.4", pool="wa-worker", live=3, cap=2,
                   rig="whatsapp_automation", tail=None):
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(epoch))
        return ("%s [pilot-dispatcher] ga-5fn5p3: %s P2 cedida a P0/P1 de %s (P1 %s waits "
                "behind %s %d/%d) — %s" % (
                ts, bead, rig, waiter, pool, live, cap,
                tail or "not claimed, no writes this sweep; stays story:approved and is "
                        "re-evaluated every sweep."))

    def _cede_log_at(t, ceded, queued=(), live=3, cap=2, dispatched=0):
        """One evaluating sweep ending at t (a FULL WALK by default): a cession line per
        `ceded` bead, a cap-queued line per `queued` bead, then the sweep-complete line."""
        lines = [_cede_line(t - 60 + i, b, live=live, cap=cap) for i, b in enumerate(ceded)]
        lines += [_cap_pick_line(t - 50 + i, b, live=live, cap=cap)
                  for i, b in enumerate(queued)]
        lines.append(_sweep_log_line_slots(t - 40, 3, 1, dispatched=dispatched))
        return lines

    print("\nScenario (ga-80yi6w-e): the REAL cession-line shapes (all three emitter tails, "
          "rig '?' and a named rig, dotted bead id, live > max) parse into evidence that "
          "carries the waiter; a plain cap-queued entry gains no 'ceded_to' key")
    _t_e = NOW - 100
    _read_pilot_log_lines = lambda: [
        _cede_line(_t_e - 3, "wa-ul6arx.1"),
        _cede_line(_t_e - 2, "wa-f8ia8v", waiter="wa-ycufyg", rig="?", live=2, cap=2),
        _cede_line(_t_e - 1, "ga-80yi6w-e3", waiter="ga-zzzzzz", pool="gastown.dog", live=2,
                   cap=2, tail="claim released before the prompt is built (target "
                                "gastown.dog is a pool); stays story:approved, re-evaluated "
                                "next sweep."),
        _cap_pick_line(_t_e, "ga-80yi6w-e4"),
        _sweep_log_line_slots(_t_e + 1, 3, 1)]
    ev_e = _pilot_cap_evidence(NOW)
    _e_ok = ev_e is not None
    if _e_ok:
        _e_ok = (ev_e.get("wa-ul6arx.1", {}).get("ceded_to") == "wa-hut4l5.4"
                 and ev_e["wa-ul6arx.1"]["pool"] == "wa-worker"
                 and ev_e["wa-ul6arx.1"]["live"] == 3 and ev_e["wa-ul6arx.1"]["max"] == 2
                 and ev_e.get("wa-f8ia8v", {}).get("ceded_to") == "wa-ycufyg"
                 and ev_e.get("ga-80yi6w-e3", {}).get("pool") == "gastown.dog"
                 and ev_e["ga-80yi6w-e3"]["ceded_to"] == "ga-zzzzzz"
                 and "ceded_to" not in ev_e.get("ga-80yi6w-e4", {"ceded_to": 1}))
    if _e_ok:
        _ok("(ga-80yi6w-e): 3 cession tails parse (pool, live/max, waiter); queued entry "
            "keeps its original shape")
    else:
        _bad("(ga-80yi6w-e)", "got %r" % (ev_e,))

    print("\nScenario (ga-80yi6w-f): END-TO-END — 3 beads ceded + 1 plain cap-queued in ONE "
          "pool, the same list in each of the 3 rigs, all in the latest FULL-WALK sweep: "
          "exactly ONE capacity-wait note for the pool (never one per bead), 0 'dispatch "
          "failing', the note says CEDIDAS and names the waiter; a second cycle inside the "
          "backoff sends nothing")
    _ced_f = ["ga-80yi6w-f0", "ga-80yi6w-f1", "ga-80yi6w-f2"]
    _que_f = ["ga-80yi6w-f3"]
    _bd_approved = lambda root: [_make_bead(b, labels=list(_LBL9)) for b in _ced_f + _que_f]
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_sweep_pause_state_file = _pause_off
    st = _reset()
    for _bf in _ced_f + _que_f:
        st["first_seen_approved"][_bf] = NOW - 1774 * 60
    _read_pilot_log_lines = lambda: _cede_log_at(NOW, _ced_f, _que_f)
    run_cycle(NOW, st)
    cap80f, df80f = _cap_mails(), _df_mails()
    _reset_captures()
    _t_f2 = NOW + 600
    _read_pilot_log_lines = lambda: _cede_log_at(_t_f2, _ced_f, _que_f)
    run_cycle(_t_f2, st)
    n80f2 = len(_cap_mails())
    _f_problems = []
    if df80f:
        _f_problems.append("still 'dispatch failing': %r" % ([s for s, _ in df80f],))
    if len(cap80f) != 1:
        _f_problems.append("want exactly 1 capacity-wait note, got %d" % len(cap80f))
    else:
        _s80f, _b80f = cap80f[0]
        for needle in ("wa-worker", "4 bead(s) na fila", "3 cedida(s) a P0/P1",
                       "NÃO é falha de despacho"):
            if needle not in _s80f:
                _f_problems.append("subject missing %r: %r" % (needle, _s80f))
        for needle in ("CEDIDAS: 3", "ga-5fn5p3", "wa-hut4l5.4", "É prioridade, não",
                       "NENHUMA bead", "outro pool", "PILOT_WA_WORKER_MAX"):
            if needle not in _b80f:
                _f_problems.append("body missing %r" % needle)
    if n80f2:
        _f_problems.append("repeat inside the backoff mailed %d" % n80f2)
    if st.get("capacity_wait", {}).get("wa-worker", {}).get("count") != 1:
        _f_problems.append("capacity_wait state: %r" % (st.get("capacity_wait"),))
    if flow_authority_calls or notify_calls:
        _f_problems.append("side effects: flow=%r notify=%r" % (flow_authority_calls, notify_calls))
    if _f_problems:
        _bad("(ga-80yi6w-f)", "; ".join(_f_problems))
    else:
        _ok("(ga-80yi6w-f): 12 bead-rig evaluations → 1 note naming 3 ceded; 0 inside the "
            "backoff; 0 'dispatch failing'")

    print("\nScenario (ga-80yi6w-g): regression — a pool whose queue holds NO ceded bead "
          "gets the capacity-wait note without any cession wording (subject and body are "
          "as before ga-80yi6w)")
    _que_g = ["ga-80yi6w-g0", "ga-80yi6w-g1"]
    _bd_approved = lambda root: [_make_bead(b, labels=list(_LBL9)) for b in _que_g]
    st = _reset()
    for _bg in _que_g:
        st["first_seen_approved"][_bg] = NOW - 1774 * 60
    _read_pilot_log_lines = lambda: _cap_log_at(NOW, _que_g)
    run_cycle(NOW, st)
    cap80g = _cap_mails()
    if (len(cap80g) == 1 and "cedida" not in cap80g[0][0] and "CEDIDAS" not in cap80g[0][1]
            and "cedida a P0/P1" not in cap80g[0][1] and not _df_mails()):
        _ok("(ga-80yi6w-g): queued-only pool → note carries no cession wording")
    else:
        _bad("(ga-80yi6w-g)", "cap=%r df=%r" % (cap80g, _df_mails()))

    print("\nScenario (ga-80yi6w-h): falsification — the bead WAS ceded, but only in an OLDER "
          "sweep; the latest evaluating sweep (a FULL WALK) does not list it → STILL "
          "'dispatch failing' (a stale cession line must not hide a genuine failure); and a "
          "cession line past the evidence TTL is no evidence at all")
    _h_bead = "ga-80yi6w-h"
    _bd_approved = lambda root: [_make_bead(_h_bead, labels=list(_LBL9))]
    _read_pilot_log_lines = lambda: [
        _cede_line(NOW - 1400, _h_bead), _sweep_log_line_slots(NOW - 1399, 3, 1),
        _cede_line(NOW - 700, "ga-80yi6w-other"),
        _sweep_log_line_slots(NOW - 40, 3, 1, dispatched=0)]
    st = _reset()
    st["first_seen_approved"][_h_bead] = NOW - 1774 * 60
    run_cycle(NOW, st)
    _h_df, _h_cap = len(_df_mails()), len(_cap_mails())
    _read_pilot_log_lines = lambda: [
        _cede_line(NOW - 3000, "ga-80yi6w-old"), _sweep_log_line_slots(NOW - 2999, 3, 1),
        _sweep_log_line_slots(NOW - 30, 3, 1, dispatched=0)]
    ev_h = _pilot_cap_evidence(NOW)
    if _h_df == 1 and _h_cap == 0 and ev_h is not None and "ga-80yi6w-old" not in ev_h:
        _ok("(ga-80yi6w-h): superseded cession still alarms; 50-minute-old cession line "
            "is dropped")
    else:
        _bad("(ga-80yi6w-h)", "df=%s cap=%s ev=%r" % (_h_df, _h_cap, ev_h))

    print("\nScenario (ga-80yi6w-i): a cession line without a readable pool N/M (the '?' "
          "placeholders) is NOT evidence — the capacity claim needs the numbers")
    _read_pilot_log_lines = lambda: [
        "%s [pilot-dispatcher] ga-5fn5p3: ga-80yi6w-i P2 cedida a P0/P1 de ? (P1 wa-x "
        "waits behind wa-worker ?/?) — not claimed, no writes this sweep" % time.strftime(
            "[%Y-%m-%d %H:%M:%S]", time.localtime(NOW - 60)),
        _sweep_log_line_slots(NOW - 40, 3, 1)]
    ev_i = _pilot_cap_evidence(NOW)
    if ev_i == {}:
        _ok("(ga-80yi6w-i): '?/?' cession carries no evidence")
    else:
        _bad("(ga-80yi6w-i)", "got %r" % (ev_i,))

    # ── ga-5bzrzu: ONE note per COMMON CAUSE for the "Pilot pausado" starving mails ──
    # Measured 11/10 09:2x-10:1x: 20+ "buildable bead <id> starving — dispatch failing (Pilot
    # pausado 17/56 sweeps recentes)" mails, one per bead, ONE cause (the Pilot paused for RAM
    # pressure in ~30% of its sweeps). The pool-cap branch already coalesced into one note per
    # pool (ga-9ekn2l); this branch still mailed once per bead. The fixtures below use the REAL
    # pause-line shapes of pilot-dispatcher.log (the older ga-tma6wc fixtures use invented ones).
    _PC_SHAPES = {
        "ram": "paused: pressão de RAM EMERGENCY",
        "ram-warn": "paused: pressão de RAM WARN",
        "quota": "paused: cota 5h limitada, resets 3:00pm (in 45min)",
        "drain": "paused: drain window",
        "quiet": "paused: quiet hours",
        "xstage": "deferred: cross-stage gate-congested + resource-contended, ga-d0hz3",
    }

    def _pc_line(epoch, shape=None):
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(epoch))
        if shape is None:
            return ("%s [pilot-dispatcher] === Pilot sweep complete: dispatched=3 "
                    "(small_slots=2 big_slots=1 dolt_saturated_at_start=0) ===" % ts)
        return ("%s [pilot-dispatcher] === Pilot sweep complete: dispatched=0 (%s) ===" % (
                ts, _PC_SHAPES[shape]))

    def _pc_log(t, old_total, old_paused, shapes=("ram",), recent_normal=0):
        """A Pilot log as read at epoch `t`. One normal ANCHOR sweep 1500min back (outside every
        window, proves the tail reaches back), then `old_total` sweeps spread over the 24h window
        of which EXACTLY `old_paused` are whole-sweep pauses (cycling through `shapes`), then
        `recent_normal` normal sweeps inside the last 65min. The last line is always within the
        pilot-alive window."""
        lines = [_pc_line(t - 1500 * 60)]
        start = t - 1400 * 60
        end = t - (80 * 60 if recent_normal else 100)
        used = 0
        for i in range(old_total):
            e = start + (end - start) * i / max(old_total - 1, 1)
            if (i * old_paused) // old_total != ((i + 1) * old_paused) // old_total:
                lines.append(_pc_line(e, shapes[used % len(shapes)]))
                used += 1
            else:
                lines.append(_pc_line(e))
        for j in range(recent_normal):
            lines.append(_pc_line((t - 65 * 60) + (65 * 60 - 100) * j / max(recent_normal - 1, 1)))
        return lines

    def _pc_mails():
        return [(s, b) for s, b in mail_calls if "causa comum" in s and "Pilot pausado" in s]

    _PC_AGES = [8016, 7376, 6985, 5268, 3455, 2779, 2367, 2305, 1700, 1600, 1550, 1500]
    _pc_ids = ["ga-5bzrzu-b%02d" % i for i in range(len(_PC_AGES))]
    _pc_age = dict(zip(_pc_ids, _PC_AGES))

    def _pc_setup(ids, ages=None):
        """Stub the approved store (the SAME list in every rig, like the other multi-bead
        scenarios) and return a fresh state with each bead first seen `age` minutes ago."""
        global _bd_approved, _read_pilot_dispatchable_file
        _bd_approved = lambda root: [_make_bead(b, labels=["story:approved"], title="Title of %s" % b)
                                     for b in ids]
        _read_pilot_dispatchable_file = lambda: None
        s = _reset()
        for b in ids:
            s["first_seen_approved"][b] = NOW - (ages or _pc_age)[b] * 60
        return s

    print("\nScenario (ga-5bzrzu-a): END-TO-END replay of the 11/10 flood — 12 starving beads "
          "(the same list in each of the 3 rigs), ONE cause (the Pilot paused for RAM in 17 of "
          "56 sweeps) → ONE note carrying the count and the 5 OLDEST, zero per-bead "
          "'dispatch failing' mails, and no phone push / ledger row / flow authority "
          "(nothing here asks a human to act)")
    _read_pilot_sweep_pause_state_file = _pause_off
    st = _pc_setup(_pc_ids)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 17)
    run_cycle(NOW, st)
    _pca = _pc_mails()
    _pca_subj, _pca_body = (_pca[0] if _pca else ("", ""))
    _pca_problems = []
    if len(_pca) != 1:
        _pca_problems.append("want 1 cause note, got %d (subjects=%r)" % (
            len(_pca), [s for s, _ in mail_calls]))
    if _df_mails():
        _pca_problems.append("%d per-bead 'dispatch failing' mails still went out" % len(_df_mails()))
    for _need in ("17/56", "12 bead(s)", _pc_ids[0], "8016min"):
        if _need not in _pca_subj:
            _pca_problems.append("subject lacks %r: %r" % (_need, _pca_subj))
    for _id in _pc_ids[:5]:
        if _id not in _pca_body:
            _pca_problems.append("oldest-5 bead %s missing from the body" % _id)
    for _id in _pc_ids[5:]:
        if _id in _pca_body:
            _pca_problems.append("bead %s is NOT among the 5 oldest but is listed" % _id)
    if "pressão de RAM" not in _pca_body:
        _pca_problems.append("body does not name the cause (pressão de RAM)")
    if notify_calls or ledger_calls or flow_authority_calls:
        _pca_problems.append("a cause note must not push/ledger/claim flow authority: "
                             "notify=%r ledger=%r flow=%r" % (
                                 notify_calls, ledger_calls, flow_authority_calls))
    if st.get("alarmed"):
        _pca_problems.append("per-bead alarm state was written for aggregated beads: %r" % (
            list(st["alarmed"]),))
    if st.get("pause_cause", {}).get("pilot-pause", {}).get("count") != 1:
        _pca_problems.append("pause_cause state wrong: %r" % (st.get("pause_cause"),))
    if _pca_problems:
        _bad("(ga-5bzrzu-a)", "; ".join(_pca_problems))
    else:
        _ok("(ga-5bzrzu-a): 12 beads x 3 rigs → 1 note (count 12 — not 36 — plus the 5 oldest), "
            "0 'dispatch failing' mails, cause named, no push/ledger/flow-authority")

    print("\nScenario (ga-5bzrzu-b): FALSIFICATION — a bead whose OWN wait window shows no "
          "pause (70min, 12 sweeps, 0 paused) keeps its own mail while the old beads whose "
          "24h window is 17/60 paused go into the cause note; the note does not list it")
    _pc_b_old = ["ga-5bzrzu-bo0", "ga-5bzrzu-bo1", "ga-5bzrzu-bo2"]
    _pc_b_young = "ga-5bzrzu-by"
    _pc_b_ages = {"ga-5bzrzu-bo0": 5000, "ga-5bzrzu-bo1": 4000, "ga-5bzrzu-bo2": 3000,
                  _pc_b_young: 70}
    st = _pc_setup(_pc_b_old + [_pc_b_young], _pc_b_ages)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 48, 17, recent_normal=12)
    run_cycle(NOW, st)
    _pcb_cause = _pc_mails()
    _pcb_df = _df_mails()
    _pcb_problems = []
    if len(_pcb_cause) != 1 or "3 bead(s)" not in _pcb_cause[0][0]:
        _pcb_problems.append("want 1 cause note for 3 beads, got %r" % ([s for s, _ in _pcb_cause],))
    elif _pc_b_young in _pcb_cause[0][1] or _pc_b_young in _pcb_cause[0][0]:
        _pcb_problems.append("the bead with its OWN cause leaked into the cause note")
    if len(_pcb_df) != 1 or _pc_b_young not in _pcb_df[0][0]:
        _pcb_problems.append("want exactly 1 per-bead mail for %s, got %r" % (
            _pc_b_young, [s for s, _ in _pcb_df]))
    if _pcb_problems:
        _bad("(ga-5bzrzu-b)", "; ".join(_pcb_problems))
    else:
        _ok("(ga-5bzrzu-b): 3 old beads → 1 cause note; the young bead with no pause in its own "
            "window → its own 'dispatch failing' mail")

    print("\nScenario (ga-5bzrzu-c): backoff — the cause note repeats on the SAME 1h/4h/12h "
          "tiers as the per-bead alarm and the pool note: nothing at +10min, 'repeat #2' at "
          "+1h, nothing again inside the next window, 'repeat #3' only after 4h")
    st = _pc_setup(_pc_ids)
    _pcc = []
    for _dt in (0, 600, 3700, 3700 + 600, 3700 + 14400 + 60):
        _reset_captures()
        _t = NOW + _dt
        _read_pilot_log_lines = lambda: _pc_log(_t, 56, 17)
        run_cycle(_t, st)
        _pcc.append([s for s, _ in _pc_mails()])
    if (len(_pcc[0]) == 1 and _pcc[1] == [] and len(_pcc[2]) == 1 and "repeat #2" in _pcc[2][0]
            and _pcc[3] == [] and len(_pcc[4]) == 1 and "repeat #3" in _pcc[4][0]):
        _ok("(ga-5bzrzu-c): 1 / 0 / repeat #2 at +1h / 0 / repeat #3 after 4h more")
    else:
        _bad("(ga-5bzrzu-c)", "per-cycle cause subjects: %r" % (_pcc,))

    print("\nScenario (ga-5bzrzu-d): root-class:error-vs-empty — a Pilot log whose tail does NOT "
          "reach back the bead's window is UNMEASURED, never 'a common cause': the per-bead "
          "alarm (with its own 'NÃO MEDIDO') is kept, so a broken log cannot silence anything")
    _pc_d = ["ga-5bzrzu-d0", "ga-5bzrzu-d1", "ga-5bzrzu-d2"]
    st = _pc_setup(_pc_d, {b: 1700 for b in _pc_d})
    _read_pilot_log_lines = lambda: [_pc_line(NOW - (100 - 8 * i) * 60, "ram" if i % 2 else None)
                                     for i in range(12)]   # 12 sweeps in the last 100min, newest 12min back
    run_cycle(NOW, st)
    if (not _pc_mails() and len(_df_mails()) == 3
            and all("NÃO MEDIDO" in b for _, b in _df_mails())):
        _ok("(ga-5bzrzu-d): unreadable window → 3 per-bead mails, each says NÃO MEDIDO, 0 cause notes")
    else:
        _bad("(ga-5bzrzu-d)", "cause=%r df=%r" % ([s for s, _ in _pc_mails()],
                                                  [s for s, _ in _df_mails()]))

    print("\nScenario (ga-5bzrzu-e): the threshold is ≥25% (integer math, no float): 14/56 = "
          "25.0% → aggregated; 13/56 = 23.2% → each bead still mails on its own")
    _pc_e = ["ga-5bzrzu-e0", "ga-5bzrzu-e1", "ga-5bzrzu-e2"]
    _pc_e_ages = {b: 1700 for b in _pc_e}
    st = _pc_setup(_pc_e, _pc_e_ages)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 14)
    run_cycle(NOW, st)
    _pce_at, _pce_at_df = len(_pc_mails()), len(_df_mails())
    _reset_captures()
    st = _pc_setup(_pc_e, _pc_e_ages)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 13)
    run_cycle(NOW, st)
    _pce_below, _pce_below_df = len(_pc_mails()), _df_mails()
    if (_pce_at == 1 and _pce_at_df == 0 and _pce_below == 0 and len(_pce_below_df) == 3
            and all("Pilot pausado 13/56 sweeps recentes" in s for s, _ in _pce_below_df)):
        _ok("(ga-5bzrzu-e): 14/56 → 1 note, 0 per-bead; 13/56 → 0 notes, 3 per-bead mails "
            "that still carry the '13/56' suffix")
    else:
        _bad("(ga-5bzrzu-e)", "at: cause=%d df=%d; below: cause=%d df=%r" % (
             _pce_at, _pce_at_df, _pce_below, [s for s, _ in _pce_below_df]))

    print("\nScenario (ga-5bzrzu-f): a window with too few sweeps is not evidence of a common "
          "cause — 8 of 8 paused (100%) is below the 10-sweep floor, so each bead keeps its "
          "own mail; at 10 of 10 the floor is met and the cause note replaces them")
    _pc_f = ["ga-5bzrzu-f0", "ga-5bzrzu-f1"]
    st = _pc_setup(_pc_f, {b: 1700 for b in _pc_f})
    _read_pilot_log_lines = lambda: _pc_log(NOW, 8, 8)
    run_cycle(NOW, st)
    _pcf_small = (len(_pc_mails()), len(_df_mails()))
    _reset_captures()
    st = _pc_setup(_pc_f, {b: 1700 for b in _pc_f})
    _read_pilot_log_lines = lambda: _pc_log(NOW, 10, 10)
    run_cycle(NOW, st)
    _pcf_floor = (len(_pc_mails()), len(_df_mails()))
    if _pcf_small == (0, 2) and _pcf_floor == (1, 0):
        _ok("(ga-5bzrzu-f): 8/8 → 2 per-bead mails; 10/10 → 1 cause note")
    else:
        _bad("(ga-5bzrzu-f)", "8/8 (cause, per-bead)=%r  10/10=%r" % (_pcf_small, _pcf_floor))

    print("\nScenario (ga-5bzrzu-g): MIXED reasons share ONE bucket — 15/56 paused (8 RAM + 7 "
          "cross-stage; neither alone reaches 25%) → one note naming both; when the dominant "
          "reason flips next cycle it is still the same incident, not a new immediate note")
    st = _pc_setup(_pc_ids)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 15, shapes=("ram", "xstage"))
    run_cycle(NOW, st)
    _pcg1 = _pc_mails()
    _reset_captures()
    _t = NOW + 600
    _read_pilot_log_lines = lambda: _pc_log(_t, 56, 15, shapes=("xstage", "ram", "xstage"))
    run_cycle(_t, st)
    _pcg2 = _pc_mails()
    if (len(_pcg1) == 1 and "pressão de RAM" in _pcg1[0][1] and "yield cross-stage" in _pcg1[0][1]
            and "15/56" in _pcg1[0][0] and _pcg2 == []):
        _ok("(ga-5bzrzu-g): one note naming RAM + cross-stage (15/56); the flip of the dominant "
            "reason did not re-fire")
    else:
        _bad("(ga-5bzrzu-g)", "first=%r second=%r" % ([(s, b[:300]) for s, b in _pcg1], _pcg2))

    print("\nScenario (ga-5bzrzu-h): DRY_RUN — the cause note is NOT sent and records no state")
    globals()["DRY_RUN"] = True
    st = _pc_setup(_pc_ids)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 17)
    run_cycle(NOW, st)
    globals()["DRY_RUN"] = False
    if not mail_calls and not st.get("pause_cause"):
        _ok("(ga-5bzrzu-h): DRY_RUN sent nothing and recorded nothing")
    else:
        _bad("(ga-5bzrzu-h)", "mail=%r state=%r" % (mail_calls, st.get("pause_cause")))

    print("\nScenario (ga-5bzrzu-i): a FAILED mail send is logged (never silent); state is "
          "still recorded so a dead mail path is not retried once per cycle")
    import io as _io5, contextlib as _ctx5
    _do_mail_mayor = lambda subject, body: False
    st = _pc_setup(_pc_ids)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 17)
    _pci_buf = _io5.StringIO()
    with _ctx5.redirect_stdout(_pci_buf):
        run_cycle(NOW, st)
    _do_mail_mayor = _stub_mail
    if ("pause-cause mail" in _pci_buf.getvalue() and "FAILED" in _pci_buf.getvalue()
            and st.get("pause_cause", {}).get("pilot-pause", {}).get("count") == 1):
        _ok("(ga-5bzrzu-i): failed send logged WARN; state recorded")
    else:
        _bad("(ga-5bzrzu-i)", "log=%r state=%r" % (
             [l for l in _pci_buf.getvalue().splitlines() if "pause" in l][:3],
             st.get("pause_cause")))

    print("\nScenario (ga-5bzrzu-j): _prune_state expires a stale pause_cause entry (>7d), keeps "
          "a fresh one; and a CORRUPT record (non-numeric count) does not abort the cycle — the "
          "note still goes out and the record is rewritten clean")
    st = _reset()
    st["pause_cause"] = {"old-cause": {"last": NOW - 8 * 86400, "count": 2},
                         "pilot-pause": {"last": NOW - 3600, "count": 1}}
    _prune_state(st, NOW)
    _pcj_prune_ok = "old-cause" not in st["pause_cause"] and "pilot-pause" in st["pause_cause"]
    st = _pc_setup(_pc_ids)
    st["pause_cause"] = {"pilot-pause": {"last": NOW - 60, "count": "x"}}
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 17)
    _pcj_exc = None
    try:
        run_cycle(NOW, st)
    except Exception as _e:
        _pcj_exc = _e
    if (_pcj_prune_ok and _pcj_exc is None and len(_pc_mails()) == 1
            and st["pause_cause"]["pilot-pause"]["count"] == 1):
        _ok("(ga-5bzrzu-j): stale pruned/fresh kept; corrupt record treated as 'no prior note'")
    else:
        _bad("(ga-5bzrzu-j)", "prune_ok=%r exc=%r mails=%d state=%r" % (
             _pcj_prune_ok, _pcj_exc, len(_pc_mails()), st.get("pause_cause")))

    print("\nScenario (ga-5bzrzu-k): _process_store() called on its own (no shared aggregator "
          "from run_cycle) still aggregates — the feature does not depend on the caller "
          "remembering to opt in")
    st = _pc_setup(_pc_ids)
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 17)
    _process_store(RIG_ROOTS[0], NOW, st, True, set(), set())
    if len(_pc_mails()) == 1 and not _df_mails() and "12 bead(s)" in _pc_mails()[0][0]:
        _ok("(ga-5bzrzu-k): direct _process_store → 1 note for 12 beads, 0 per-bead")
    else:
        _bad("(ga-5bzrzu-k)", "cause=%r df=%d" % ([s for s, _ in _pc_mails()], len(_df_mails())))

    print("\nScenario (ga-5bzrzu-l): _pilot_pause_reason() classifies the REAL log shapes (and "
          "the invented ga-tma6wc fixture ones), and an unknown reason keeps its own text "
          "instead of being swallowed as a known one")
    try:
        _pcl = {k: _pilot_pause_reason(_pc_line(NOW, k)) for k in _PC_SHAPES}
        _pcl_unknown = _pilot_pause_reason(
            "[2026-10-11 07:57:33] [pilot-dispatcher] === Pilot sweep complete: dispatched=0 "
            "(paused: janela de manutenção XYZ) ===")
        _pcl_old = [_pilot_pause_reason(_sweep_log_line(NOW, r))
                    for r in ("ram-pressure", "quota-limited", "quiet-hours")]
        if (_pcl["ram"] == _pcl["ram-warn"] == "pressão de RAM"
                and _pcl["quota"] == "cota 5h" and _pcl["drain"] == "drain window"
                and _pcl["quiet"] == "quiet hours" and _pcl["xstage"] == "yield cross-stage"
                and "manutenção XYZ" in _pcl_unknown
                and _pcl_old == ["pressão de RAM", "cota 5h", "quiet hours"]):
            _ok("(ga-5bzrzu-l): 6 real shapes + 3 fixture shapes classified; unknown keeps its text")
        else:
            _bad("(ga-5bzrzu-l)", "real=%r unknown=%r fixtures=%r" % (_pcl, _pcl_unknown, _pcl_old))
    except NameError as _e:
        _bad("(ga-5bzrzu-l)", "missing: %s" % _e)

    # ── ga-oa0fe1: the disk-floor NODE-ONLY pass is a pause of the MINI, and the alarm said "dispatch failing" ──
    # 20/10 10:3x: "buildable bead wa-ekvjuo.1 STILL starving 519min (Pilot pausado 1/15 sweeps recentes)" while every
    # sweep since 10:00 was the node-only pass (the mini receives nothing by design). That pass ends with a NORMAL
    # "Pilot sweep complete: dispatched=N (small_slots=...)" line, so it counted as a healthy sweep. The fixture lines
    # are the emission shapes in pilot-dispatcher.sh (sweep start, the WARN that carries PILOT_DISK_FLOOR_DETAIL, the
    # "passada só-nó" line, the normal complete line). The live pilot-dispatcher.log is mini-only: not read from here.
    def _oa_sweep(epoch, kind="normal", free_mb=4700):
        ts = time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(epoch))
        if kind == "ram":
            return [_pc_line(epoch, "ram")]
        out = ["%s [pilot-dispatcher] === Pilot sweep start (DRY_RUN=0) ===" % ts]
        if kind in ("node", "node-noreading", "node-unfinished"):
            if kind == "node":
                out.append("%s [pilot-dispatcher] WARN: Disk floor (disk_free=%dMB floor=5120MB) — the MINI is paused "
                           "(no builder, no pool top-up, no claim of a bead that is not going to the node), but "
                           "PILOT_NODE_FIRST=on: this sweep still runs the NODE-ONLY pass (ga-2hd02v.1.20)." % (ts, free_mb))
            out.append("%s [pilot-dispatcher] Disk floor: passada só-nó — só bead de dog do HQ com veredito node e "
                       "vaga vai adiante; nada vai ao mini (ga-2hd02v.1.20)." % ts)
        if kind != "node-unfinished":
            out.append("%s [pilot-dispatcher] === Pilot sweep complete: dispatched=0 (small_slots=2 big_slots=1 "
                       "dolt_saturated_at_start=0) ===" % ts)
        return out

    def _oa_log(t, kinds, free_mb=4700):
        """The Pilot log as read at epoch `t`: a normal ANCHOR sweep 1500min back (outside every window, proves the tail
        reaches back), then one sweep per entry of `kinds` spread over the last 500min (the last one 100s before `t`)."""
        lines = [_pc_line(t - 1500 * 60)]
        for i, k in enumerate(kinds):
            lines += _oa_sweep(t - 500 * 60 + (500 * 60 - 100) * i / max(len(kinds) - 1, 1), k, free_mb)
        return lines

    _OA_AGE = 519.0
    _OA_DISK = "disk floor (passada só-nó)"

    print("\nScenario (ga-oa0fe1-a): the node-only pass counts as a pause (reason 'disk floor') inside the bead's wait "
          "window — the 20/10 repro (14 node-only sweeps + 1 RAM pause, bead waiting 519min) reads 15/15, not 1/15")
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["ram"] + ["node"] * 14)
    try:
        _oa_a = _pilot_sweep_pause_history(NOW, _OA_AGE)
        _oa_a_by = (_pilot_sweep_pause_window(_pilot_sweep_pause_read(), NOW, _OA_AGE)[2] or {})
    except Exception as _e:
        _oa_a, _oa_a_by = None, {}
        _bad("(ga-oa0fe1-a)", "raised %r" % (_e,))
    if _oa_a == (15, 15) and _oa_a_by.get(_OA_DISK) == 14 and _oa_a_by.get("pressão de RAM") == 1:
        _ok("(ga-oa0fe1-a): 15/15 paused — 14 'disk floor (passada só-nó)' + 1 'pressão de RAM'")
    elif _oa_a is not None:
        _bad("(ga-oa0fe1-a)", "history=%r by_reason=%r, want (15, 15) with 14 %r + 1 RAM" % (_oa_a, _oa_a_by, _OA_DISK))

    print("\nScenario (ga-oa0fe1-b): END-TO-END — 3 starving beads that are not the node's, same log: ONE common-cause note "
          "that says the MINI's disk is the wait (reading and floor in MB, the node-only pass named) and ZERO per-bead "
          "'dispatch failing' mails")
    _read_pilot_sweep_pause_state_file = _pause_off
    _oa_ids = ["wa-oa0fe1-1", "wa-oa0fe1-2", "wa-oa0fe1-3"]
    st = _pc_setup(_oa_ids, {"wa-oa0fe1-1": 519, "wa-oa0fe1-2": 505, "wa-oa0fe1-3": 490})
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["ram"] + ["node"] * 14)
    run_cycle(NOW, st)
    _oa_b = _pc_mails()
    _oa_b_subj, _oa_b_body = (_oa_b[0] if _oa_b else ("", ""))
    _oa_b_problems = []
    if len(_oa_b) != 1:
        _oa_b_problems.append("want 1 cause note, got %d (subjects=%r)" % (len(_oa_b), [s for s, _ in mail_calls]))
    if _df_mails():
        _oa_b_problems.append("%d per-bead 'dispatch failing' mails still went out" % len(_df_mails()))
    for _need in ("esperando o disco do mini: 4700 MB < 5120", "passada só-nó"):
        if _need not in _oa_b_body:
            _oa_b_problems.append("body lacks %r" % _need)
    if "15/15" not in _oa_b_subj:
        _oa_b_problems.append("subject lacks 15/15: %r" % _oa_b_subj)
    if not _oa_b_problems:
        _ok("(ga-oa0fe1-b): one cause note (15/15), 'esperando o disco do mini: 4700 MB < 5120' in the body, 0 per-bead mails")
    else:
        _bad("(ga-oa0fe1-b)", "; ".join(_oa_b_problems))

    print("\nScenario (ga-oa0fe1-c): a bead the NODE takes (label node:ok) is not explained by the mini's disk — the node-only "
          "sweeps do not count for it (1/15, as before) and it keeps its own 'dispatch failing' alarm")
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["ram"] + ["node"] * 14)
    try:
        _oa_c = _pilot_sweep_pause_history(NOW, _OA_AGE, node_bead=True)
    except Exception as _e:
        _oa_c = "raised %r" % (_e,)
    _bd_approved = lambda root: [_make_bead("wa-oa0fe1-n", labels=["story:approved", "node:ok"], title="Node bead")]
    _read_pilot_dispatchable_file = lambda: None
    st = _reset()
    st["first_seen_approved"]["wa-oa0fe1-n"] = NOW - 519 * 60
    run_cycle(NOW, st)
    _oa_c_mails = [s for s, _ in mail_calls if "wa-oa0fe1-n" in s and "dispatch failing" in s]
    if (_oa_c == (1, 15) and len(_oa_c_mails) == 1 and "Pilot pausado 1/15 sweeps recentes)" in _oa_c_mails[0]
            and not _pc_mails()):
        _ok("(ga-oa0fe1-c): node:ok bead — 1/15, its own 'dispatch failing' alarm, no cause note")
    else:
        _bad("(ga-oa0fe1-c)", "history=%r per-bead=%r cause=%d" % (_oa_c, _oa_c_mails, len(_pc_mails())))

    print("\nScenario (ga-oa0fe1-d): falsification — (1) a 'passada só-nó' line of a sweep that never completed does not turn "
          "the NEXT normal sweep into a pause; (2) a node-only sweep with no disk reading still counts, but the text says "
          "the reading is unavailable and invents no number")
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["node-unfinished"] + ["normal"] * 12)
    _oa_d1 = _pilot_sweep_pause_history(NOW, _OA_AGE)
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["node-noreading"] * 12)
    try:
        _oa_rec = _pilot_sweep_pause_read()
        _oa_d2 = _pilot_sweep_pause_window(_oa_rec, NOW, _OA_AGE)
        _oa_d2_body = _pilot_sweep_pause_body_line(_oa_d2[0], _oa_d2[1], _oa_d2[2], _oa_rec[2])
    except Exception as _e:
        _oa_d2, _oa_d2_body = None, "raised %r" % (_e,)
    if (_oa_d1 == (0, 12) and _oa_d2 is not None and _oa_d2[:2] == (12, 12)
            and "disco do mini" in _oa_d2_body and "indisponível" in _oa_d2_body
            and "4700" not in _oa_d2_body and "MB <" not in _oa_d2_body):
        _ok("(ga-oa0fe1-d): unfinished sweep leaks nothing (0/12); no-reading sweeps 12/12 and the text says "
            "'indisponível', no made-up MB")
    else:
        _bad("(ga-oa0fe1-d)", "unfinished=%r noreading=%r body=%r" % (_oa_d1, _oa_d2, _oa_d2_body))

    print("\nScenario (ga-oa0fe1-e): below the common-cause bar (3 of 20 sweeps) the per-bead alarm still fires and its "
          "subject and body name the mini's disk with the numbers")
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["normal"] * 17 + ["node"] * 3)
    _bd_approved = lambda root: [_make_bead("wa-oa0fe1-e", labels=["story:approved"], title="Below the bar")]
    st = _reset()
    st["first_seen_approved"]["wa-oa0fe1-e"] = NOW - 519 * 60
    run_cycle(NOW, st)
    _oa_e = [(s, b) for s, b in mail_calls if "wa-oa0fe1-e" in s and "dispatch failing" in s]
    if (len(_oa_e) == 1 and "Pilot pausado 3/20 sweeps recentes" in _oa_e[0][0]
            and "esperando o disco do mini: 4700 MB < 5120" in _oa_e[0][0]
            and "esperando o disco do mini: 4700 MB < 5120" in _oa_e[0][1]):
        _ok("(ga-oa0fe1-e): per-bead alarm keeps 3/20 and names 'esperando o disco do mini: 4700 MB < 5120' in subject and body")
    else:
        _bad("(ga-oa0fe1-e)", "mails=%r" % (_oa_e,))

    print("\nScenario (ga-oa0fe1-f): the FULL disk pause ('paused: disk floor', with its own reading) is the mini's disk "
          "too; and when the disk is only a MINORITY of the paused sweeps (1 of 4) the subject stays on the count and "
          "only the body names the disk")
    _oa_full = [_pc_line(NOW - 1500 * 60)] + _oa_sweep(NOW - 400 * 60) + [
        "%s [pilot-dispatcher] WARN: Disk floor (disk_free=3900MB floor=5120MB) — PAUSING all dispatch this sweep"
        % time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(NOW - 300 * 60)),
        "%s [pilot-dispatcher] === Pilot sweep complete: dispatched=0 (paused: disk floor) ==="
        % time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(NOW - 300 * 60))] + _oa_sweep(NOW - 100)
    _read_pilot_log_lines = lambda: _oa_full
    try:
        _oa_f_rec = _pilot_sweep_pause_read()
        _oa_f_win = _pilot_sweep_pause_window(_oa_f_rec, NOW, _OA_AGE)
        _oa_f_text = _disk_wait(_oa_f_win[2], _oa_f_rec[2])[1]
    except Exception as _e:
        _oa_f_win, _oa_f_text = None, "raised %r" % (_e,)
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["normal"] * 16 + ["ram"] * 3 + ["node"])
    _bd_approved = lambda root: [_make_bead("wa-oa0fe1-f", labels=["story:approved"], title="Disk is a minority")]
    st = _reset()
    st["first_seen_approved"]["wa-oa0fe1-f"] = NOW - 519 * 60
    run_cycle(NOW, st)
    _oa_f = [(s, b) for s, b in mail_calls if "wa-oa0fe1-f" in s and "dispatch failing" in s]
    if (_oa_f_win is not None and _oa_f_win[2] == {"disk floor": 1} and _oa_f_text == "esperando o disco do mini: 3900 MB < 5120 MB"
            and len(_oa_f) == 1 and "Pilot pausado 4/20 sweeps recentes)" in _oa_f[0][0]
            and "esperando o disco do mini" not in _oa_f[0][0] and "esperando o disco do mini: 4700 MB < 5120 MB" in _oa_f[0][1]):
        _ok("(ga-oa0fe1-f): full disk pause counted with its reading (3900 MB); disk minority (1 of 4) — subject stays "
            "'4/20', body names the disk")
    else:
        _bad("(ga-oa0fe1-f)", "window=%r text=%r mails=%r" % (_oa_f_win, _oa_f_text, _oa_f))

    # ── ga-d3b5yr: a bead PARKED by a label the pool probes refuse is not "starving" ──
    # Measured 19/10 03:50Z (mail ga-wisp-urnyd2, "nota #12"): "Pilot pausado 25/28 sweeps — 2 beads
    # esperando" named ga-hg8amk (needs-human-decision) and ga-x29cqt (blocked-reason:decision), both
    # correctly in the Athos's queue (athos.acao filled), neither waiting on the Pilot. The label set
    # this reconciler knew was a hand copy of the dispatch path's vetoes; it now reads
    # pool-probe-vetoes.sh (the unit-level class guard lives in test_approved_state_reconciler.py,
    # held against that file's own pool_veto_cfg). These scenarios pin the two ends of the pipeline:
    # the per-bead alarm and the pause-cause note that the measured mail really was.
    print("\nScenario (ga-d3b5yr-a): story:approved + ctx:ready + exec:auto + ONE park label "
          "(needs-human-decision / blocked-reason:decision / needs-human-followup), starving past "
          "STARVE_MIN with a live Pilot → no 'dispatch failing' mail and no alarm state: the bead "
          "is parked for a human, not starving")
    _read_pilot_sweep_pause_state_file = _pause_off
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_log_lines = lambda: _pilot_recent()
    for _d3_lbl in ("needs-human-decision", "blocked-reason:decision", "needs-human-followup"):
        _d3_bid = "ga-d3b5yr-%s" % re.sub(r"[^a-z0-9]+", "-", _d3_lbl.lower()).strip("-")
        _bd_approved = lambda root, _b=_d3_bid, _l=_d3_lbl: [
            _make_bead(_b, labels=["story:approved", "ctx:ready", "exec:auto", _l])]
        st = _reset()
        st["first_seen_approved"][_d3_bid] = NOW - (_STARVE + 5) * 60
        run_cycle(NOW, st)
        if any(_d3_bid in subj for subj, _ in mail_calls) or _df_mails() or st.get("alarmed"):
            _bad("(ga-d3b5yr-a: %s)" % _d3_lbl,
                 "still alarmed: mails=%r alarmed=%r" % (
                     [s for s, _ in mail_calls], list(st.get("alarmed", {}))))
        else:
            _ok("(ga-d3b5yr-a: %s): parked, not starving — no alarm" % _d3_lbl)

    print("\nScenario (ga-d3b5yr-b): REPLAY of the 19/10 'nota #12' — the Pilot paused 17 of its last "
          "56 sweeps, and the only two beads waiting are the ones parked for the Athos "
          "(needs-human-decision, blocked-reason:decision) → NOT ONE 'Pilot pausado ... causa "
          "comum' note, no per-bead mail, and neither id anywhere in a mail")
    _d3b_labels = {"ga-d3b5yr-hg8amk": "needs-human-decision",
                   "ga-d3b5yr-x29cqt": "blocked-reason:decision"}
    _d3b_ages = {"ga-d3b5yr-hg8amk": 1700, "ga-d3b5yr-x29cqt": 1600}
    _bd_approved = lambda root: [
        _make_bead(b, labels=["story:approved", "ctx:ready", "exec:auto", l])
        for b, l in _d3b_labels.items()]
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_log_lines = lambda: _pc_log(NOW, 56, 17)
    st = _reset()
    for _b, _age in _d3b_ages.items():
        st["first_seen_approved"][_b] = NOW - _age * 60
    run_cycle(NOW, st)
    _d3b_leaks = [s for s, body in mail_calls if any(b in s or b in body for b in _d3b_labels)]
    if _pc_mails() or _df_mails() or _d3b_leaks or st.get("pause_cause"):
        _bad("(ga-d3b5yr-b)", "pause notes=%r per-bead=%r leaks=%r pause_cause=%r" % (
             [s for s, _ in _pc_mails()], [s for s, _ in _df_mails()], _d3b_leaks,
             st.get("pause_cause")))
    else:
        _ok("(ga-d3b5yr-b): 2 parked beads under a 17/56-paused Pilot → no cause note, no mail, "
            "no pause_cause state")

    print("\nScenario (ga-d3b5yr-b2): CONTROL for (b) — the same paused Pilot and the same two parked "
          "beads, plus ONE plain buildable bead (story:approved + ctx:ready + exec:auto): the cause "
          "note still goes out, counts 1 bead and names ONLY the buildable one (the fixture is "
          "live, so (b) is not passing vacuously)")
    _d3b_build = "ga-d3b5yr-build"
    _bd_approved = lambda root: [
        _make_bead(b, labels=["story:approved", "ctx:ready", "exec:auto", l])
        for b, l in _d3b_labels.items()
    ] + [_make_bead(_d3b_build, labels=["story:approved", "ctx:ready", "exec:auto"])]
    st = _reset()
    for _b, _age in _d3b_ages.items():
        st["first_seen_approved"][_b] = NOW - _age * 60
    st["first_seen_approved"][_d3b_build] = NOW - 1500 * 60
    run_cycle(NOW, st)
    _d3b2 = _pc_mails()
    _d3b2_subj, _d3b2_body = (_d3b2[0] if _d3b2 else ("", ""))
    _d3b2_problems = []
    if len(_d3b2) != 1:
        _d3b2_problems.append("want 1 cause note, got %d" % len(_d3b2))
    if "1 bead(s)" not in _d3b2_subj:
        _d3b2_problems.append("subject does not count exactly 1 bead: %r" % (_d3b2_subj,))
    if _d3b_build not in _d3b2_body:
        _d3b2_problems.append("the buildable bead is missing from the body")
    for _b in _d3b_labels:
        if _b in _d3b2_body or _b in _d3b2_subj:
            _d3b2_problems.append("parked bead %s is named in the note" % _b)
    if _d3b2_problems:
        _bad("(ga-d3b5yr-b2)", "; ".join(_d3b2_problems))
    else:
        _ok("(ga-d3b5yr-b2): 1 buildable + 2 parked → ONE note, '1 bead(s)', only the buildable bead named")

    print("\nScenario (ga-d3b5yr-c): layer 2 END TO END — the reader pointed at a throwaway pool-probe-vetoes.sh. A starving "
          "bead whose ONLY park signal is an exact label (listed by one pool) or a prefix (listed by the other) that "
          "lives nowhere else raises no alarm. Controls: an unrelated bead still alarms with the list loaded, and the "
          "SAME exact-label bead alarms once the list is unreadable — so the list is what silenced it, and a "
          "missing list ends as 'could not tell', never as 'nothing refused'")
    _d3c_exact = ["selftest-veto-%02d" % _i for _i in range(12)]
    _d3c_vars = {
        "POOL_VETO_EXACT_DOG": _d3c_exact[:8], "POOL_VETO_EXACT_WA": _d3c_exact[4:],
        "POOL_VETO_PREFIX_DOG": ["selftest-pfx-a:", "selftest-pfx-b"],
        "POOL_VETO_PREFIX_WA": ["selftest-pfx-b", "selftest-pfx-c:"],
    }
    _d3c_ex, _d3c_pf, _d3c_plain = "ga-d3b5yr-c-exact", "ga-d3b5yr-c-prefix", "ga-d3b5yr-c-plain"
    _d3c_labels = {_d3c_ex: "selftest-veto-11",           # only POOL_VETO_EXACT_WA lists it
                   _d3c_pf: "selftest-pfx-c:anything",    # only POOL_VETO_PREFIX_WA lists it
                   _d3c_plain: "selftest-not-in-any-list"}
    _d3c_fd, _d3c_file = tempfile.mkstemp(prefix="arc-selftest-vetoes-", suffix=".sh")
    with os.fdopen(_d3c_fd, "w", encoding="utf-8") as _f:
        _f.write("".join("%s='%s'\n" % (k, json.dumps(v)) for k, v in _d3c_vars.items()))

    def _d3c_cycle(path, ids):
        """One starving cycle over `ids` with the veto reader pointed at `path`; returns the ids that drew a
        'dispatch failing' mail. Clears the reader's memo so no run answers from the one before, and keeps its
        one-time WARN quiet (the missing-file run is on purpose)."""
        globals()["_pool_probe_vetoes_path"] = lambda: path
        globals()["_POOL_PROBE_VETOES"] = None
        globals()["_POOL_PROBE_VETOES_WARNED"] = True
        globals()["_bd_approved"] = lambda root: [
            _make_bead(b, labels=["story:approved", "ctx:ready", "exec:auto", _d3c_labels[b]]) for b in ids]
        st = _reset()
        for b in ids:
            st["first_seen_approved"][b] = NOW - (_STARVE + 5) * 60
        run_cycle(NOW, st)
        return {b for b in ids if any(b in s for s, _ in _df_mails())}

    _read_pilot_sweep_pause_state_file = _pause_off
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_log_lines = lambda: _pilot_recent()
    try:
        _d3c_loaded = _d3c_cycle(_d3c_file, [_d3c_ex, _d3c_pf, _d3c_plain])
        _d3c_missing = _d3c_cycle(_NO_VETO_FILE, [_d3c_ex, _d3c_pf])
    finally:
        os.unlink(_d3c_file)
        globals()["_pool_probe_vetoes_path"] = lambda: _NO_VETO_FILE
        globals()["_POOL_PROBE_VETOES"] = None
        globals()["_POOL_PROBE_VETOES_WARNED"] = True
    if _d3c_loaded == {_d3c_plain} and _d3c_missing == {_d3c_ex, _d3c_pf}:
        _ok("(ga-d3b5yr-c): list loaded → the exact-label and the prefix bead are quiet, the unrelated bead alarms; "
            "list unreadable → both alarm again (fail-open, never a muted-everything)")
    else:
        _bad("(ga-d3b5yr-c)", "loaded: alarmed=%r want only %r; missing: alarmed=%r want %r" % (
             sorted(_d3c_loaded), [_d3c_plain], sorted(_d3c_missing), sorted([_d3c_ex, _d3c_pf])))

    # ── ga-pfnfr5: gate focus mode ───────────────────────────────────────────────
    # While the gate focus mode (ga-kqa08j) is ON the Pilot dispatches only fixes, so a new build
    # waiting behind it is the mode working, not a dispatch failure. 07/10-13/10: three false
    # "buildable bead starving — dispatch failing" mails (ga-9t9acg.11 x2, wa-xmr1fw.2.2).
    import contextlib
    import io
    import tempfile

    def _run_logged(st):
        """One run_cycle(NOW, st), returning what it logged (the reason must be named, not just silent)."""
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            run_cycle(NOW, st)
        return buf.getvalue()

    _FOCUS_ON = {"active": True, "depth": "16"}
    _FNEW = ["story:approved", "ctx:ready", "exec:auto"]   # a new build: no fix label

    print("\nScenario (ga-pfnfr5-a): THE REPRO — focus mode measured ON (gate queue 16), a new build "
          "(no fix label) starving past STARVE_MIN → NO alarm, and the log names the mode as the reason")
    _read_gate_focus_file = lambda: dict(_FOCUS_ON)
    _read_pilot_dispatchable_file = lambda: None
    _bd_approved = lambda root: [_make_bead("ga-pfnfr5a", labels=list(_FNEW), age_min=_STARVE + 5.0)]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    st["first_seen_approved"]["ga-pfnfr5a"] = NOW - (_STARVE + 5) * 60
    _pf_out = _run_logged(st)
    if (not mail_calls and not notify_calls
            and any("ga-pfnfr5a" in l and "modo foco do gate LIGADO (fila=16)" in l and "no alarm" in l
                    for l in _pf_out.splitlines())):
        _ok("(ga-pfnfr5-a): focus ON + non-fix bead → no mail, no notify; the log line names 'modo foco do gate LIGADO (fila=16)'")
    else:
        _bad("(ga-pfnfr5-a)", "mail_calls=%s notify_calls=%s log=%r" % (
             mail_calls, notify_calls, [l for l in _pf_out.splitlines() if "ga-pfnfr5a" in l]))

    print("\nScenario (ga-pfnfr5-b): focus ON, ONE cycle with a new build AND three fix-class beads → only "
          "the fix-class ones alarm (the mode does not hold them, so their starve is real), and their body "
          "says the mode is ON but does not explain the wait")
    _read_gate_focus_file = lambda: dict(_FOCUS_ON)
    _pf_fix = {"ga-pfnfr5b1": "gate:fix-attempt:2", "ga-pfnfr5b2": "origem:auto-healer-notify",
               "ga-pfnfr5b3": "impacto:dano-ao-vivo"}
    _bd_approved = lambda root: [_make_bead("ga-pfnfr5b0", labels=list(_FNEW), age_min=_STARVE + 5.0)] + [
        _make_bead(b, labels=["story:approved", "ctx:ready", "exec:auto", lab], age_min=_STARVE + 5.0)
        for b, lab in _pf_fix.items()]
    _read_pilot_log_lines = lambda: _pilot_recent()
    st = _reset()
    for _b in ["ga-pfnfr5b0"] + list(_pf_fix):
        st["first_seen_approved"][_b] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    _pf_mailed = sorted(b for b in ["ga-pfnfr5b0"] + list(_pf_fix)
                        if any(b in s and "dispatch failing" in s for s, _ in mail_calls))
    _pf_bodies_ok = all("Modo foco do gate: LIGADO (fila=16), mas este bead é da classe conserto" in body
                        for s, body in mail_calls if "dispatch failing" in s)
    if _pf_mailed == sorted(_pf_fix) and _pf_bodies_ok:
        _ok("(ga-pfnfr5-b): the three fix-class beads alarm, the new build does not; each body says "
            "'LIGADO (fila=16), mas este bead é da classe conserto'")
    else:
        _bad("(ga-pfnfr5-b)", "mailed=%s bodies_ok=%s subjects=%s" % (
             _pf_mailed, _pf_bodies_ok, [s for s, _ in mail_calls]))

    print("\nScenario (ga-pfnfr5-c): falsification — focus mode measured OFF → the same new build STILL "
          "alarms (the fix must not become a blanket mute), and the body says OFF was MEASURED")
    _read_gate_focus_file = lambda: {"active": False, "depth": "4"}
    _bd_approved = lambda root: [_make_bead("ga-pfnfr5c", labels=list(_FNEW), age_min=_STARVE + 5.0)]
    st = _reset()
    st["first_seen_approved"]["ga-pfnfr5c"] = NOW - (_STARVE + 5) * 60
    run_cycle(NOW, st)
    _pf_c = [b for s, b in mail_calls if "ga-pfnfr5c" in s and "dispatch failing" in s]
    if len(_pf_c) == 1 and "Modo foco do gate: DESLIGADO (medido)" in _pf_c[0]:
        _ok("(ga-pfnfr5-c): focus OFF does not suppress; body says 'DESLIGADO (medido)'")
    else:
        _bad("(ga-pfnfr5-c)", "SAFETY VIOLATION or wrong body — mails=%s" % (_pf_c,))

    print("\nScenario (ga-pfnfr5-d): falsification (root-class:error-vs-empty) — focus mode NOT MEASURED "
          "(seam returns None) → the new build STILL alarms, and the body says NÃO MEDIDO — 'could not "
          "tell' is neither 'off' nor 'on'")
    _read_gate_focus_file = lambda: None
    _bd_approved = lambda root: [_make_bead("ga-pfnfr5d", labels=list(_FNEW), age_min=_STARVE + 5.0)]
    st = _reset()
    st["first_seen_approved"]["ga-pfnfr5d"] = NOW - (_STARVE + 5) * 60
    _pf_out = _run_logged(st)
    _pf_d = [b for s, b in mail_calls if "ga-pfnfr5d" in s and "dispatch failing" in s]
    if (len(_pf_d) == 1 and "Modo foco do gate: NÃO MEDIDO" in _pf_d[0]
            and "Modo foco do gate: DESLIGADO" not in _pf_d[0]
            and "gate focus mode NÃO MEDIDO" in _pf_out):
        _ok("(ga-pfnfr5-d): unmeasured mode does NOT suppress; body 'NÃO MEDIDO' (not 'DESLIGADO'); cycle log says so too")
    else:
        _bad("(ga-pfnfr5-d)", "SAFETY VIOLATION — an UNMEASURED focus mode silenced or mislabelled a "
             "starving bead (root-class:error-vs-empty); mails=%s" % (_pf_d,))

    print("\nScenario (ga-pfnfr5-e): a direct _process_store() call that never heard of the focus mode "
          "(gate_focus not passed) keeps the old behaviour — alarm, body NÃO MEDIDO")
    _read_gate_focus_file = lambda: dict(_FOCUS_ON)    # would suppress IF run_cycle had passed it down
    _bd_approved = lambda root: [_make_bead("ga-pfnfr5e", labels=list(_FNEW), age_min=_STARVE + 5.0)]
    st = _reset()
    st["first_seen_approved"]["ga-pfnfr5e"] = NOW - (_STARVE + 5) * 60
    _process_store(RIG_ROOTS[0].strip(), NOW, st, True, set(), set())
    _pf_e = [b for s, b in mail_calls if "ga-pfnfr5e" in s and "dispatch failing" in s]
    if len(_pf_e) == 1 and "Modo foco do gate: NÃO MEDIDO" in _pf_e[0]:
        _ok("(ga-pfnfr5-e): a caller that did not measure the mode gets no suppression and an honest NÃO MEDIDO")
    else:
        _bad("(ga-pfnfr5-e)", "mails=%s" % (_pf_e,))

    print("\nScenario (ga-pfnfr5-f): the fix-class predicate — each label of the class, the prefix, and the "
          "near-misses that must NOT count")
    _pf_yes = [["gate:needs-fix"], ["gate:fix-attempt:1"], ["gate:fix-attempt:3", "x"],
               ["origem:auto-healer-notify"], ["impacto:dano-ao-vivo"]]
    _pf_no = [[], ["story:approved"], ["gate:fix-attempt"], ["gate:fix-attemptX"], ["gate:failed"],
              ["impacto:dano-ao-vivo-x"], ["origem:auto-healer"], ["gate:needs-fix-x"]]
    _pf_yes_bad = [l for l in _pf_yes if not _is_gate_focus_fix(frozenset(l))]
    _pf_no_bad = [l for l in _pf_no if _is_gate_focus_fix(frozenset(l))]
    _pf_unit = (_gate_focus_suppress_reason(None, frozenset(_FNEW)),
                _gate_focus_suppress_reason({"active": False, "depth": "4"}, frozenset(_FNEW)),
                _gate_focus_suppress_reason(dict(_FOCUS_ON), frozenset(_FNEW + ["impacto:dano-ao-vivo"])),
                _gate_focus_suppress_reason(dict(_FOCUS_ON), frozenset(_FNEW)))
    if (not _pf_yes_bad and not _pf_no_bad and _pf_unit[:3] == (None, None, None)
            and _pf_unit[3] and "fila=16" in _pf_unit[3]):
        _ok("(ga-pfnfr5-f): predicate and suppress-reason: unmeasured/OFF/fix-class → None; ON + new build → reason with the depth")
    else:
        _bad("(ga-pfnfr5-f)", "yes_bad=%s no_bad=%s unit=%s" % (_pf_yes_bad, _pf_no_bad, _pf_unit))

    print("\nScenario (ga-pfnfr5-g): drift guard — the label set above is EXACTLY the one the Pilot filters on "
          "(its focus clause and the focus_fix field of its dispatchable emit)")
    _pf_src_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs", "town-deltas",
                                "assets", "pilot-dispatcher.sh")
    try:
        with open(_pf_src_path) as _f:   # third-state-waiver: test-only read; unreadable source sets _pf_lines=None and the scenario FAILS via _bad
            _pf_lines = [l for l in _f.read().splitlines()
                         if 'startswith("gate:fix-attempt:")' in l and "impacto:dano-ao-vivo" in l]
    except Exception as _e:
        _pf_lines = None
    _pf_mine = set(GATE_FOCUS_FIX_LABELS) | {GATE_FOCUS_FIX_PREFIX}
    if _pf_lines:
        _pf_theirs = [set(re.findall(r'"((?:gate|origem|impacto):[a-z:-]+)"', l)) for l in _pf_lines]
    else:
        _pf_theirs = []
    if _pf_lines and all(t == _pf_mine for t in _pf_theirs):
        _ok("(ga-pfnfr5-g): %d Pilot line(s) carry the focus predicate and all equal this file's set %s"
            % (len(_pf_lines), sorted(_pf_mine)))
    else:
        _bad("(ga-pfnfr5-g)", "pilot lines=%s sets=%s mine=%s (unreadable pilot source or the Pilot's focus "
             "predicate drifted from GATE_FOCUS_FIX_LABELS)" % (
             None if _pf_lines is None else len(_pf_lines), _pf_theirs, sorted(_pf_mine)))

    print("\nScenario (ga-pfnfr5-h): REAL _read_gate_focus() (seam OFF, real bash + the checked-out "
          "gate-focus-lib.sh, real state files) — ON / OFF / stale / future-dated / missing / corrupt / "
          "lib missing / lib answering garbage; every non-clean answer is None, never OFF and never ON")
    _pf_lib = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs", "town-deltas",
                           "assets", "scripts", "gate-focus-lib.sh")
    _pf_dir = tempfile.mkdtemp(prefix="arc-selftest-gate-focus-")
    _pf_state = os.path.join(_pf_dir, "gate-focus.state")
    _pf_fake_lib = os.path.join(_pf_dir, "garbage-lib.sh")
    with open(_pf_fake_lib, "w") as _f:
        _f.write("gate_focus_active() { printf 'banana'; }\ngate_focus_depth() { :; }\n")

    def _pf_write(active, at, depth="16"):
        with open(_pf_state, "w") as _f:
            _f.write("active=%s\nsince=%d\ndepth=%s\nat=%s\nescalated=0\n" % (active, NOW - 3600, depth, at))

    def _true_sh(args, timeout=20):
        try:
            return subprocess.run(args, capture_output=True, text=True, timeout=timeout)   # third-state-waiver: test-only copy of _sh; the reader's handling of its None answer is injected in this scenario (shnone)
        except Exception:
            return None

    _pf_saved = (GATE_FOCUS_LIB, GATE_FOCUS_STATE_FILE, _sh, _read_gate_focus_file)
    _pf_res = {}
    try:
        globals()["GATE_FOCUS_LIB"] = _pf_lib
        globals()["GATE_FOCUS_STATE_FILE"] = _pf_state
        _sh = _true_sh
        _read_gate_focus_file = None     # un-stub — force the real function body
        _pf_write(1, int(NOW) - 60); _pf_res["on"] = _read_gate_focus(NOW)
        _pf_write(0, int(NOW) - 60, depth="4"); _pf_res["off"] = _read_gate_focus(NOW)
        _pf_write(1, int(NOW) - 7200 - 120); _pf_res["stale"] = _read_gate_focus(NOW)
        _pf_write(1, int(NOW) + 600); _pf_res["future"] = _read_gate_focus(NOW)
        _pf_write("maybe", int(NOW) - 60); _pf_res["corrupt"] = _read_gate_focus(NOW)
        os.remove(_pf_state); _pf_res["missing"] = _read_gate_focus(NOW)
        _pf_write(1, int(NOW) - 60)
        globals()["GATE_FOCUS_LIB"] = os.path.join(_pf_dir, "no-such-lib.sh")
        _pf_res["nolib"] = _read_gate_focus(NOW)
        globals()["GATE_FOCUS_LIB"] = _pf_fake_lib
        _pf_res["garbage"] = _read_gate_focus(NOW)
        _sh = lambda *a, **kw: None     # what _sh answers when bash cannot run or times out
        _pf_res["shnone"] = _read_gate_focus(NOW)
    finally:
        globals()["GATE_FOCUS_LIB"], globals()["GATE_FOCUS_STATE_FILE"] = _pf_saved[0], _pf_saved[1]
        _sh, _read_gate_focus_file = _pf_saved[2], lambda: None   # hermetic again for anything after this
        for _p in (_pf_state, _pf_fake_lib):
            if os.path.exists(_p):
                os.remove(_p)
        os.rmdir(_pf_dir)
    if (_pf_res.get("on") == {"active": True, "depth": "16"}
            and _pf_res.get("off") == {"active": False, "depth": "4"}
            and all(_pf_res.get(k, "unset") is None for k in (
                "stale", "future", "corrupt", "missing", "nolib", "garbage", "shnone"))):
        _ok("(ga-pfnfr5-h): on/off read through the real lib against this cycle's clock (NOW is in 2025, so "
            "fresh-vs-the-real-clock would have read stale); stale, future-dated, corrupt, missing, lib "
            "missing, lib answering 'banana' and bash that cannot run (_sh → None) → None")
    else:
        _bad("(ga-pfnfr5-h)", "results=%r" % (_pf_res,))

    # ── ga-nx5cqvk.5: token pace brake — a P3 (level 1) / P2 (level 2) bead held by decision is not a dispatch failure ──
    # Acima do ritmo semanal das 4 contas o Pilot não abre sessão para elas; sem isto o reconciler as lê como "buildable bead starving".
    _TP_AGE = max(STARVE_MIN, STARVE_MIN_PRI2, STARVE_MIN_PRI3) + 5.0     # past every priority-scaled grace window: an unsuppressed bead alarms
    _read_gate_focus_file = lambda: None      # hermetic: nothing but the brake may explain a wait here
    _read_pilot_dispatchable_file = lambda: None
    _read_pilot_log_lines = lambda: _pilot_recent()

    def _tp_cycle(token_pace, beads):
        """One run_cycle with the brake reading `token_pace`; `beads` = [(id, priority)]. Returns (log text, ids that got a 'dispatch failing' mail)."""
        global _read_token_pace_file, _bd_approved
        _read_token_pace_file = (lambda: dict(token_pace)) if token_pace is not None else (lambda: None)
        _bd_approved = lambda root: [_make_bead(b, labels=list(_FNEW), age_min=_TP_AGE, priority=pr) for b, pr in beads]
        st = _reset()
        for b, _pr in beads:
            st["first_seen_approved"][b] = NOW - _TP_AGE * 60
        out = _run_logged(st)
        return out, sorted(b for b, _pr in beads if any(b in sj and "dispatch failing" in sj for sj, _ in mail_calls))

    print("\nScenario (ga-nx5cqvk.5-a): THE REPRO — brake level 1 (P3 held), a starving P3 → NO alarm, and the log names the brake")
    _tp_out, _tp_mailed = _tp_cycle({"level": 1}, [("ga-nx5cqvk5a3", 3)])
    if (not _tp_mailed and not notify_calls
            and any("ga-nx5cqvk5a3" in l and "freio de tokens LIGADO (nível 1)" in l and "no alarm" in l for l in _tp_out.splitlines())):
        _ok("(ga-nx5cqvk.5-a): level 1 + P3 → no mail, no notify; the log line names 'freio de tokens LIGADO (nível 1)'")
    else:
        _bad("(ga-nx5cqvk.5-a)", "mailed=%s notify=%s log=%r" % (_tp_mailed, notify_calls, [l for l in _tp_out.splitlines() if "ga-nx5cqvk5a3" in l]))

    print("\nScenario (ga-nx5cqvk.5-b): falsification — level 1 holds P3 only: a starving P2, P1 and P0 STILL alarm (the fix is not a blanket mute)")
    _tp_out, _tp_mailed = _tp_cycle({"level": 1}, [("ga-nx5cqvk5b2", 2), ("ga-nx5cqvk5b1", 1), ("ga-nx5cqvk5b0", 0), ("ga-nx5cqvk5b3", 3)])
    if _tp_mailed == ["ga-nx5cqvk5b0", "ga-nx5cqvk5b1", "ga-nx5cqvk5b2"]:
        _ok("(ga-nx5cqvk.5-b): level 1 → P0/P1/P2 alarm, the P3 does not")
    else:
        _bad("(ga-nx5cqvk.5-b)", "mailed=%s (expected P0, P1 and P2 only)" % (_tp_mailed,))

    print("\nScenario (ga-nx5cqvk.5-c): level 2 holds P2 and P3 too — both silent; P0/P1 NEVER suppressed ('P0/P1 nunca param')")
    _tp_out, _tp_mailed = _tp_cycle({"level": 2}, [("ga-nx5cqvk5c2", 2), ("ga-nx5cqvk5c3", 3), ("ga-nx5cqvk5c4", 4), ("ga-nx5cqvk5c1", 1), ("ga-nx5cqvk5c0", 0)])
    if (_tp_mailed == ["ga-nx5cqvk5c0", "ga-nx5cqvk5c1"]
            and all(any(b in l and "freio de tokens LIGADO (nível 2)" in l for l in _tp_out.splitlines()) for b in ("ga-nx5cqvk5c2", "ga-nx5cqvk5c3", "ga-nx5cqvk5c4"))):
        _ok("(ga-nx5cqvk.5-c): level 2 → P2/P3/P4 silent with the reason in the log; P0 and P1 alarm")
    else:
        _bad("(ga-nx5cqvk.5-c)", "mailed=%s" % (_tp_mailed,))

    print("\nScenario (ga-nx5cqvk.5-d): falsification (root-class:error-vs-empty) — brake NÃO MEDIDO (None) or level 0 → the same P3 STILL alarms")
    _tp_out, _tp_mailed = _tp_cycle(None, [("ga-nx5cqvk5d3", 3)])
    _tp_out0, _tp_mailed0 = _tp_cycle({"level": 0}, [("ga-nx5cqvk5d0", 3)])
    if (_tp_mailed == ["ga-nx5cqvk5d3"] and _tp_mailed0 == ["ga-nx5cqvk5d0"]
            and any("token pace brake NÃO MEDIDO" in l for l in _tp_out.splitlines())):
        _ok("(ga-nx5cqvk.5-d): None and level 0 do not suppress; the log says NÃO MEDIDO for the first")
    else:
        _bad("(ga-nx5cqvk.5-d)", "unmeasured mailed=%s level0 mailed=%s" % (_tp_mailed, _tp_mailed0))

    print("\nScenario (ga-nx5cqvk.5-e): an unreadable priority (absent, text with no number, object, bool, 'inf', 99) is NEVER held, even at level 2; 'P3' and '3' as text are read")
    _tp_out, _tp_mailed = _tp_cycle({"level": 2}, [("ga-nx5cqvk5e-none", None), ("ga-nx5cqvk5e-junk", "alta"), ("ga-nx5cqvk5e-obj", {"v": 3}), ("ga-nx5cqvk5e-bool", True),
                                                  ("ga-nx5cqvk5e-inf", "inf"), ("ga-nx5cqvk5e-big", 99), ("ga-nx5cqvk5e-p3", "P3"), ("ga-nx5cqvk5e-3", "3")])
    if _tp_mailed == ["ga-nx5cqvk5e-big", "ga-nx5cqvk5e-bool", "ga-nx5cqvk5e-inf", "ga-nx5cqvk5e-junk", "ga-nx5cqvk5e-none", "ga-nx5cqvk5e-obj"]:
        _ok("(ga-nx5cqvk.5-e): unreadable priorities alarm (not held); 'P3' and '3' as text are held")
    else:
        _bad("(ga-nx5cqvk.5-e)", "mailed=%s" % (_tp_mailed,))
    _read_token_pace_file = lambda: None      # hermetic again

    print("\nScenario (ga-nx5cqvk.5-f): REAL _read_token_pace() — the real `token-pace-mode.py level` against real state files: 0/1/2 are read, "
          "stale / future-dated / missing / corrupt / script missing / python failing → None, never 0 and never ON")
    _tp_py = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs", "town-deltas", "assets", "token-pace-mode.py")
    _tp_dir = tempfile.mkdtemp(prefix="arc-selftest-token-pace-")
    _tp_state = os.path.join(_tp_dir, "token-pace.state")
    _tp_saved = (TOKEN_PACE_PY, os.environ.get("TOKEN_PACE_STATE_FILE"), _sh, _read_token_pace_file)

    def _tp_write(level, at):
        with open(_tp_state, "w") as _f:
            _f.write("level=%s\nsince=%d\np3_since=%d\npace=130.0\nmeasured=4\naccounts=4\nat=%s\n" % (level, NOW - 3600, NOW - 3600, at))

    _tp_res = {}
    try:
        _read_token_pace_file = None          # un-stub: force the real function body
        _sh = _true_sh
        os.environ["TOKEN_PACE_STATE_FILE"] = _tp_state
        globals()["TOKEN_PACE_PY"] = _tp_py
        for _lvl in (0, 1, 2):
            _tp_write(_lvl, int(NOW) - 60); _tp_res["l%d" % _lvl] = _read_token_pace(NOW)
        _tp_write(1, int(NOW) - 7200 - 120); _tp_res["stale"] = _read_token_pace(NOW)
        _tp_write(1, int(NOW) + 600); _tp_res["future"] = _read_token_pace(NOW)
        _tp_write(7, int(NOW) - 60); _tp_res["corrupt"] = _read_token_pace(NOW)
        os.remove(_tp_state); _tp_res["missing"] = _read_token_pace(NOW)
        _tp_write(1, int(NOW) - 60)
        globals()["TOKEN_PACE_PY"] = os.path.join(_tp_dir, "no-such-script.py"); _tp_res["noscript"] = _read_token_pace(NOW)
        globals()["TOKEN_PACE_PY"] = _tp_py
        _sh = lambda *a, **kw: None           # what _sh answers when python cannot run or times out
        _tp_res["shnone"] = _read_token_pace(NOW)
    finally:
        globals()["TOKEN_PACE_PY"] = _tp_saved[0]
        if _tp_saved[1] is None:
            os.environ.pop("TOKEN_PACE_STATE_FILE", None)
        else:
            os.environ["TOKEN_PACE_STATE_FILE"] = _tp_saved[1]
        _sh, _read_token_pace_file = _tp_saved[2], lambda: None
        if os.path.exists(_tp_state):
            os.remove(_tp_state)
        os.rmdir(_tp_dir)
    if (_tp_res.get("l0") == {"level": 0} and _tp_res.get("l1") == {"level": 1} and _tp_res.get("l2") == {"level": 2}
            and all(_tp_res.get(k, "unset") is None for k in ("stale", "future", "corrupt", "missing", "noscript", "shnone"))):
        _ok("(ga-nx5cqvk.5-f): 0/1/2 read through the real script against this cycle's clock; stale, future-dated, corrupt, missing state, "
            "missing script and a python that cannot run → None")
    else:
        _bad("(ga-nx5cqvk.5-f)", "results=%r" % (_tp_res,))

    print("\nScenario (ga-nx5cqvk.5-g): drift guard — the held-priority floors here (P3 at level 1, P2 at level 2) are EXACTLY the Pilot's `_tp_min` mapping")
    _tp_src = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs", "town-deltas", "assets", "pilot-dispatcher.sh")
    try:
        with open(_tp_src) as _f:   # third-state-waiver: test-only read; unreadable source sets _tp_text=None and the scenario FAILS via _bad
            _tp_text = _f.read()
    except Exception:
        _tp_text = None
    _tp_ok = bool(_tp_text) and re.search(r"^\s*1\) _tp_min=3 ;;\s*$", _tp_text, re.M) and re.search(r"^\s*2\) _tp_min=2 ;;\s*$", _tp_text, re.M)
    _tp_mine = (_token_pace_suppress_reason({"level": 1}, {"priority": 3}) is not None and _token_pace_suppress_reason({"level": 1}, {"priority": 2}) is None
                and _token_pace_suppress_reason({"level": 2}, {"priority": 2}) is not None and _token_pace_suppress_reason({"level": 2}, {"priority": 1}) is None)
    if _tp_ok and _tp_mine:
        _ok("(ga-nx5cqvk.5-g): the Pilot maps level 1 → P3+ and level 2 → P2+, and this file holds exactly those")
    else:
        _bad("(ga-nx5cqvk.5-g)", "pilot mapping found=%s mine=%s (drift between the Pilot's _tp_min and _token_pace_suppress_reason)" % (bool(_tp_ok), _tp_mine))
    _read_gate_focus_file = lambda: None

    # ── ga-4mxaa8: free disk under the floor — one note, not one alarm per bead ───────────────────
    # 17/10 21:00-21:40: 25+ "STILL starving" mails (repeat #2-#6), one per bead, while the disk was under the
    # floor and the pool probes / the Pilot were holding every new story back by design. The reconciler's only
    # disk signal was the Pilot's LAST-sweep pause record (up to a sweep old); it never read the disk.
    _read_gate_focus_file = lambda: None      # hermetic again: nothing but the disk may explain a wait here
    _DK_LOW = {"state": "low", "free_mb": 3900, "floor_mb": 5120}
    _DK_OK = {"state": "ok", "free_mb": 9000, "floor_mb": 5120}
    _DK_IDS = ["ga-4mxaa8-s%d" % i for i in range(6)]
    _DK_TYPES = ["task", "bug", "feature", "chore", "task", "bug"]

    def _dk_beads(ids=None, types=None):
        ids = ids if ids is not None else _DK_IDS
        types = types if types is not None else _DK_TYPES
        return [_make_bead(b, labels=list(_FNEW), age_min=_STARVE + 5.0 + i, issue_type=t)
                for i, (b, t) in enumerate(zip(ids, types))]

    def _dk_seen(st, ids=None):
        for i, b in enumerate(ids if ids is not None else _DK_IDS):
            st["first_seen_approved"][b] = NOW - (_STARVE + 5 + i) * 60

    def _dk_notes():
        return [(s, b) for s, b in mail_calls if "disco livre" in s]

    def _dk_alarmed():
        return sorted({b for b in _DK_IDS + ["ga-4mxaa8-front"] if any(b in s for s, _ in _df_mails())})

    # Pilot sweep record present and NOT paused (the stale-record case) and a queue snapshot that does not list
    # these beads: before the fix every one of them reaches the alarm (AC2: a bead absent from the queue alarms).
    _read_pilot_sweep_pause_state_file = _pause_off
    _read_pilot_dispatchable_file = lambda: {"items": [{"id": "ga-4mxaa8-other", "priority": 2}]}
    _read_pilot_log_lines = lambda: _pilot_recent()

    print("\nScenario (ga-4mxaa8-a): THE REPRO — disk MEASURED under the floor, 6 new stories starving, the "
          "Pilot's last sweep record says 'not paused' → NO per-bead 'dispatch failing', ONE disk note naming "
          "them, and the log says each was folded")
    _read_disk_state_file = lambda: dict(_DK_LOW)
    _bd_approved = lambda root: _dk_beads()
    st = _reset()
    _dk_seen(st)
    _dk_out = _run_logged(st)
    _dk_n = _dk_notes()
    if (not _df_mails() and len(_dk_n) == 1 and "6 bead(s)" in _dk_n[0][0]
            and "3900MB abaixo do piso 5120MB" in _dk_n[0][0]
            and all(b in _dk_n[0][1] for b in _DK_IDS[1:]) and _DK_IDS[0] not in _dk_n[0][1]   # the 5 OLDEST (age grows with the index)
            and "(+1 outra(s)" in _dk_n[0][1]
            and not notify_calls and not flow_authority_calls
            and any("ga-4mxaa8-s0" in l and "folded into the disk-low note" in l for l in _dk_out.splitlines())
            and "free disk: 3900 MB (floor 5120 MB) — UNDER the floor" in _dk_out):
        _ok("(ga-4mxaa8-a): 0 per-bead mails, 1 disk note (6 beads, the 5 oldest named + '+1'), no push, no flow authority; "
            "cycle log shows the reading and each fold")
    else:
        _bad("(ga-4mxaa8-a)", "df=%s notes=%s notify=%s log=%r" % (
             [s for s, _ in _df_mails()], [s for s, _ in _dk_n], notify_calls,
             [l for l in _dk_out.splitlines() if "ga-4mxaa8" in l or "free disk" in l][:4]))

    print("\nScenario (ga-4mxaa8-b): backoff — the disk note repeats on the SAME 1h/4h/12h tiers: 1 / 0 at +10min / "
          "'repeat #2' at +1h / 0 / 'repeat #3' after 4h more")
    st = _reset()
    _dk_seen(st)
    _dkb = []
    for _dt in (0, 600, 3700, 3700 + 600, 3700 + 14400 + 60):
        _reset_captures()
        _t = NOW + _dt
        _read_pilot_log_lines = lambda: _pilot_recent_at(_t)
        run_cycle(_t, st)
        _dkb.append(([s for s, _ in _dk_notes()], len(_df_mails())))
    _read_pilot_log_lines = lambda: _pilot_recent()
    if (len(_dkb[0][0]) == 1 and _dkb[1][0] == [] and len(_dkb[2][0]) == 1 and "repeat #2" in _dkb[2][0][0]
            and _dkb[3][0] == [] and len(_dkb[4][0]) == 1 and "repeat #3" in _dkb[4][0][0]
            and all(n == 0 for _, n in _dkb)):
        _ok("(ga-4mxaa8-b): 1 / 0 / repeat #2 at +1h / 0 / repeat #3 after 4h more, and never a per-bead mail in between")
    else:
        _bad("(ga-4mxaa8-b)", "per-cycle (notes, per-bead mails): %r" % (_dkb,))

    print("\nScenario (ga-4mxaa8-c): falsification — disk measured OK → the same 6 beads STILL alarm one by one "
          "(the fix is not a blanket mute), no disk note, and each body says the disk was measured OK")
    _read_disk_state_file = lambda: dict(_DK_OK)
    st = _reset()
    _dk_seen(st)
    run_cycle(NOW, st)
    _dkc = [b for s, b in _df_mails()]
    if (_dk_alarmed() == sorted(_DK_IDS) and not _dk_notes() and _dkc
            and all("Disco livre: 9000 MB, acima do piso de 5120 MB (medido)" in b for b in _dkc)):
        _ok("(ga-4mxaa8-c): disk OK → 6 per-bead alarms, 0 disk notes, bodies say 'acima do piso ... (medido)'")
    else:
        _bad("(ga-4mxaa8-c)", "SAFETY VIOLATION or wrong body — alarmed=%s notes=%s" % (
             _dk_alarmed(), [s for s, _ in _dk_notes()]))

    print("\nScenario (ga-4mxaa8-d): falsification (root-class:error-vs-empty) — disk NOT MEASURED (seam returns None) "
          "→ the 6 beads STILL alarm, the body says NÃO MEDIDO (not 'ok'), and the cycle log says so")
    _read_disk_state_file = lambda: None
    st = _reset()
    _dk_seen(st)
    _dk_out = _run_logged(st)
    _dkd = [b for s, b in _df_mails()]
    if (_dk_alarmed() == sorted(_DK_IDS) and not _dk_notes() and _dkd
            and all("Disco livre: NÃO MEDIDO" in b and "acima do piso" not in b for b in _dkd)
            and "free disk NÃO MEDIDO" in _dk_out):
        _ok("(ga-4mxaa8-d): unmeasured disk does NOT suppress; body 'NÃO MEDIDO' (not 'acima do piso'); cycle log says so too")
    else:
        _bad("(ga-4mxaa8-d)", "SAFETY VIOLATION — an UNMEASURED disk silenced or mislabelled a starving bead "
             "(root-class:error-vs-empty); alarmed=%s notes=%s" % (_dk_alarmed(), [s for s, _ in _dk_notes()]))

    print("\nScenario (ga-4mxaa8-e): disk LOW but the held CLASS is only new stories — 2 stories fold into the note; "
          "a formula step (gc.kind), a pool-demand bead, a non-story type and a bead with no type STILL alarm, "
          "and their bodies say the disk hold does not cover them")
    _read_disk_state_file = lambda: dict(_DK_LOW)
    _dke_story = ["ga-4mxaa8-e-s1", "ga-4mxaa8-e-s2"]
    _dke_other = {"ga-4mxaa8-e-kind": ("task", {"gc.kind": "step"}),
                  "ga-4mxaa8-e-demand": ("bug", {"gc.pool_demand": "wa-worker"}),
                  "ga-4mxaa8-e-type": ("molecule", {}),
                  "ga-4mxaa8-e-none": (None, {})}
    _dke_beads = _dk_beads(_dke_story, ["task", "bug"])
    for _b, (_t, _m) in _dke_other.items():
        _bb = _make_bead(_b, labels=list(_FNEW), age_min=_STARVE + 5.0, issue_type=_t)
        _bb["metadata"] = dict(_m)
        _dke_beads.append(_bb)
    _bd_approved = lambda root: [dict(b) for b in _dke_beads]
    st = _reset()
    _dk_seen(st, _dke_story + list(_dke_other))
    run_cycle(NOW, st)
    _dke_alarm = sorted(b for b in _dke_other if any(b in s for s, _ in _df_mails()))
    _dke_n = _dk_notes()
    if (_dke_alarm == sorted(_dke_other) and len(_dke_n) == 1 and "2 bead(s)" in _dke_n[0][0]
            and all(b in _dke_n[0][1] for b in _dke_story) and not any(b in _dke_n[0][1] for b in _dke_other)
            and all("ABAIXO do piso de 5120 MB (medido), mas este bead não é história nova" in b
                    for s, b in _df_mails())):
        _ok("(ga-4mxaa8-e): 2 stories folded; step / pool-demand / non-story type / typeless bead alarm and say "
            "'não é história nova'")
    else:
        _bad("(ga-4mxaa8-e)", "alarmed=%s notes=%s" % (_dke_alarm, [(s, [b for b in _dke_story + list(_dke_other) if b in bd]) for s, bd in _dke_n]))

    print("\nScenario (ga-4mxaa8-f): queue position — FRONT of the queue is no exception while the disk is low "
          "(folded), and with the disk OK 'starving' stays for the 1st in the queue only (the 2nd, queued behind it, is quiet)")
    _read_pilot_dispatchable_file = lambda: {"items": [{"id": "ga-4mxaa8-front", "priority": 2},
                                                       {"id": "ga-4mxaa8-second", "priority": 2}]}
    _dkf_ids = ["ga-4mxaa8-front", "ga-4mxaa8-second"]
    _bd_approved = lambda root: _dk_beads(_dkf_ids, ["task", "task"])
    _read_disk_state_file = lambda: dict(_DK_LOW)
    st = _reset()
    _dk_seen(st, _dkf_ids)
    run_cycle(NOW, st)
    _dkf_low = (len(_df_mails()), [s for s, _ in _dk_notes()])
    _read_disk_state_file = lambda: dict(_DK_OK)
    st = _reset()
    _dk_seen(st, _dkf_ids)
    run_cycle(NOW, st)
    _dkf_ok = sorted({b for b in _dkf_ids if any(b in s for s, _ in _df_mails())})
    if (_dkf_low[0] == 0 and len(_dkf_low[1]) == 1 and "2 bead(s)" in _dkf_low[1][0]
            and _dkf_ok == ["ga-4mxaa8-front"] and not _dk_notes()):
        _ok("(ga-4mxaa8-f): disk low → front + second in ONE note, 0 alarms; disk ok → only the front alarms")
    else:
        _bad("(ga-4mxaa8-f)", "low=%r ok_alarmed=%r notes_after_ok=%r" % (_dkf_low, _dkf_ok, [s for s, _ in _dk_notes()]))
    _read_pilot_dispatchable_file = lambda: {"items": [{"id": "ga-4mxaa8-other", "priority": 2}]}

    print("\nScenario (ga-4mxaa8-g): a direct _process_store() call that never heard of the disk (disk not passed) keeps "
          "the old behaviour — alarm, body NÃO MEDIDO")
    _read_disk_state_file = lambda: dict(_DK_LOW)      # would suppress IF run_cycle had passed it down
    _bd_approved = lambda root: _dk_beads(_DK_IDS[:1], _DK_TYPES[:1])
    st = _reset()
    _dk_seen(st, _DK_IDS[:1])
    _process_store(RIG_ROOTS[0].strip(), NOW, st, True, set(), set())
    _dkg = [b for s, b in _df_mails() if _DK_IDS[0] in s]
    if len(_dkg) == 1 and "Disco livre: NÃO MEDIDO" in _dkg[0] and not _dk_notes():
        _ok("(ga-4mxaa8-g): a caller that did not measure the disk gets no suppression and an honest NÃO MEDIDO")
    else:
        _bad("(ga-4mxaa8-g)", "mails=%s notes=%s" % (_dkg, _dk_notes()))

    print("\nScenario (ga-4mxaa8-h): the suppress-reason and the held-class predicate — table, and PARITY with the "
          "lib's own DISK_HOLD_NEW_STORIES_JQ run through the real jq")
    _dkh_story = {"issue_type": "task", "metadata": {}}
    _dkh_unit = (_disk_low_suppress_reason(None, _dkh_story),
                 _disk_low_suppress_reason(dict(_DK_OK), _dkh_story),
                 _disk_low_suppress_reason(dict(_DK_LOW), {"issue_type": "task", "metadata": {"gc.kind": "step"}}),
                 _disk_low_suppress_reason(dict(_DK_LOW), _dkh_story))
    _dkh_beads = [{"issue_type": t, "metadata": m}
                  for t in ("task", "bug", "feature", "chore", "epic", "spike", "molecule", "", None, "Task", 7)
                  for m in (None, {}, {"gc.kind": "step"}, {"gc.step_ref": "x"}, {"gc.pool_demand": "wa-worker"},
                            {"gc.kind": ""}, {"gc.kind": None}, {"gc.kind": False}, {"gc.kind": 0},
                            {"gc.kind": []}, {"gc.kind": "step", "gc.pool_demand": ""}, {"other": "x"})]
    _dkh_beads += [{"metadata": {}}, {"issue_type": "task"}, {}]    # fields absent altogether
    _dkh_lib = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs", "town-deltas",
                            "assets", "scripts", "disk-headroom-lib.sh")
    _dkh_diff, _dkh_lits = None, []
    try:
        # third-state-waiver: test-only; an empty/failed read leaves _dkh_diff None and the scenario FAILS via _bad
        _jq_text = subprocess.run(["bash", "-c", '. "$1" || exit 97; printf "%s" "$DISK_HOLD_NEW_STORIES_JQ"', "x",
                                   _dkh_lib], capture_output=True, text=True, timeout=10).stdout
        _dkh_jq = subprocess.run(["jq", "-c", "length"], input="[]", capture_output=True, text=True, timeout=10)   # third-state-waiver: test-only jq probe; failure FAILS the scenario via _bad
        # every literal the lib's own rule names: a story type or an exemption key the lib ADDS shows up here and is
        # compared too (the fixed table above only knows today's), so that drift fails this scenario instead of passing
        _dkh_lits = [s for s in re.findall(r'"([^"]*)"', _jq_text) if s]   # [^"]*: the jq's own "" must not shift the pairing
        _dkh_beads += [{"issue_type": s, "metadata": {}} for s in _dkh_lits if not s.startswith("gc.")]
        _dkh_beads += [{"issue_type": "task", "metadata": {s: "x"}} for s in _dkh_lits if s.startswith("gc.")]
        _dkh_diff = []
        if _jq_text and _dkh_jq.returncode == 0:
            for _bd in _dkh_beads:
                _o = subprocess.run(["jq", "-c", _jq_text], input=json.dumps([_bd]), capture_output=True, text=True, timeout=10)   # third-state-waiver: test-only; a jq failure is recorded in _dkh_diff as a mismatch
                _kept = _o.returncode == 0 and len(json.loads(_o.stdout or "[]")) == 1
                if _o.returncode != 0 or _kept == _is_disk_held_story(_bd):
                    _dkh_diff.append(_bd)
        else:
            _dkh_diff = None
    except Exception as _e:
        _dkh_diff = None
    _dkh_illegible = [_is_disk_held_story({"issue_type": "task", "metadata": m}) for m in ("x", ["gc.kind"], 3)]
    if (_dkh_unit[:3] == (None, None, None) and _dkh_unit[3] and "3900" in _dkh_unit[3] and "5120" in _dkh_unit[3]
            and _dkh_diff == [] and _dkh_illegible == [False, False, False]
            and set(DISK_HOLD_ISSUE_TYPES + DISK_HOLD_EXEMPT_METADATA) <= set(_dkh_lits)):   # the literals were really found
        _ok("(ga-4mxaa8-h): None/ok/step-bead → no reason; low + story → reason with both numbers; %d beads agree with the "
            "lib's own jq; illegible metadata → not held" % len(_dkh_beads))
    else:
        _bad("(ga-4mxaa8-h)", "unit=%r diff=%r illegible=%r lits=%r (diff None = the lib text or jq could not be read)" % (
             _dkh_unit, _dkh_diff if _dkh_diff is None else _dkh_diff[:3], _dkh_illegible, _dkh_lits[:12]))

    print("\nScenario (ga-4mxaa8-i): REAL _read_disk_state() (seam OFF, real bash + the checked-out lib, the lib's "
          "DISK_FREE_OVERRIDE_MB) — low / ok / floor from the environment / kill switch / unreadable reading / lib "
          "missing / fake libs wrong in one place each / bash that cannot run; every non-clean answer is None, never ok and never low")
    _dki_dir = tempfile.mkdtemp(prefix="arc-selftest-disk-")
    # Fake libs, one per row, each wrong in exactly ONE place and clean in the rest, so each case reaches the guard of
    # _read_disk_state() it is named for and not an earlier one (a reading is "<state> <free> <floor>": 3 words, rc 0).
    # The real lib cannot reach the last guards (it answers "unknown" for a reading that is not a number or over 9
    # digits, and replaces a bad floor with 5120), so those need fakes. A mutant that deletes the guard turns this red.
    _dki_rows = (   # name, state word, free MB, floor MB (None = the lib never sets it), bash exit status
        ("state",    "banana", "4000",       "5120",       0),   # parts[0] is not ok/low
        ("toomany",  "ok 7",   "4000",       "5120",       0),   # 4 words, each of them a clean one
        ("nofloor",  "ok",     "4000",       None,         0),   # 2 words: the floor was never printed
        ("freenan",  "ok",     "4000MB",     "5120",       0),   # free MB is not a number
        ("floornan", "ok",     "4000",       "abc",        0),   # floor MB is not a number
        ("freebig",  "ok",     "1234567890", "5120",       0),   # free MB over 9 digits
        ("floorbig", "ok",     "4000",       "1234567890", 0),   # floor MB over 9 digits
        ("badrc",    "ok",     "4000",       "5120",       5),   # a clean 3-word answer, but bash exits non-zero
    )
    _dki_libs = {}
    for _dki_n, _dki_st, _dki_fr, _dki_fl, _dki_rc in _dki_rows:
        _dki_libs[_dki_n] = os.path.join(_dki_dir, _dki_n + "-lib.sh")
        with open(_dki_libs[_dki_n], "w") as _f:
            _f.write("disk_free_mb() { printf '%s' '" + _dki_fr + "'; }\n"
                     "disk_state_of() { printf '%s' '" + _dki_st + "'; }\n"
                     + ("DISK_NEW_WORK_MIN_MB=" + _dki_fl + "\n" if _dki_fl is not None else "")
                     + ("trap 'exit " + str(_dki_rc) + "' EXIT\n" if _dki_rc else ""))
    _dki_env_keys = ("DISK_FREE_OVERRIDE_MB", "DISK_NEW_WORK_MIN_MB", "DISK_HEADROOM_ENABLED")
    _dki_env = {k: os.environ.pop(k, None) for k in _dki_env_keys}
    _dki_saved = (DISK_LIB, _sh, _read_disk_state_file)
    _dki = {}

    def _dki_read(free, **env):
        for k in _dki_env_keys:
            os.environ.pop(k, None)
        if free is not None:
            os.environ["DISK_FREE_OVERRIDE_MB"] = free
        os.environ.update(env)
        try:
            return _read_disk_state()
        except Exception as e:   # a guard that is gone lets the function raise: a red result, not a selftest crash
            return ("RAISED", repr(e))

    try:
        globals()["DISK_LIB"] = _dkh_lib
        _sh = _true_sh
        _read_disk_state_file = None     # un-stub — force the real function body
        _dki["low"] = _dki_read("3000")
        _dki["ok"] = _dki_read("9000")
        _dki["edge"] = _dki_read("5120")          # exactly the floor is NOT under it (the lib's -lt)
        _dki["env_floor"] = _dki_read("3000", DISK_NEW_WORK_MIN_MB="2000")
        _dki["killed"] = _dki_read("3000", DISK_HEADROOM_ENABLED="0")
        # the real lib answers both with "unknown" and no number (2 words): the word-count OR the state-word guard of
        # _read_disk_state() stops them, and neither one alone is pinned by them; the digit-count guard is never
        # reached with the real lib — only the fake libs below pin each of those guards
        _dki["bad_reading"] = _dki_read("abc")
        _dki["huge"] = _dki_read("99999999999")
        globals()["DISK_LIB"] = os.path.join(_dki_dir, "no-such-lib.sh")
        _dki["nolib"] = _dki_read("3000")
        for _dki_n, _dki_p in _dki_libs.items():
            globals()["DISK_LIB"] = _dki_p
            _dki[_dki_n] = _dki_read("3000")
        globals()["DISK_LIB"] = _dkh_lib
        _sh = lambda *a, **kw: None     # what _sh answers when bash cannot run or times out
        _dki["shnone"] = _dki_read("3000")
    finally:
        globals()["DISK_LIB"], _sh, _read_disk_state_file = _dki_saved[0], _dki_saved[1], lambda: None
        for k in _dki_env_keys:
            os.environ.pop(k, None)
            if _dki_env[k] is not None:
                os.environ[k] = _dki_env[k]
        for _dki_p in _dki_libs.values():
            os.remove(_dki_p)
        os.rmdir(_dki_dir)
    if (_dki.get("low") == {"state": "low", "free_mb": 3000, "floor_mb": 5120}
            and _dki.get("ok") == {"state": "ok", "free_mb": 9000, "floor_mb": 5120}
            and _dki.get("edge") == {"state": "ok", "free_mb": 5120, "floor_mb": 5120}
            and _dki.get("env_floor") == {"state": "ok", "free_mb": 3000, "floor_mb": 2000}
            and _dki.get("killed") == {"state": "ok", "free_mb": 3000, "floor_mb": 5120}
            and all(_dki.get(k, "unset") is None
                    for k in ("bad_reading", "huge", "nolib", "shnone") + tuple(_dki_libs))):
        _ok("(ga-4mxaa8-i): 3000→low, 9000→ok, exactly the floor→ok, floor from the environment honoured, kill switch "
            "→ok; unreadable / over-long reading, lib missing and bash that cannot run → None; a lib wrong in ONE place "
            "(state word, 4 words, 2 words, free or floor not a number / over 9 digits, bash exit status) → None, each "
            "through its own guard")
    else:
        _bad("(ga-4mxaa8-i)", "results=%r" % (_dki,))

    print("\nScenario (ga-4mxaa8-j): the two notes are independent — a pause-note flush that blows up still lets "
          "the disk note out (and the error is not swallowed); DRY_RUN sends nothing and records nothing")
    _dkj_agg = _PauseAggregator(NOW)
    _dkj_agg.add_disk({"id": "ga-4mxaa8-j", "title": "t"}, 90.0, dict(_DK_LOW))
    _dkj_orig = _PauseAggregator._flush_pause
    _dkj_state = {"pause_cause": {}}
    _dkj_exc = None
    _reset_captures()
    try:
        _PauseAggregator._flush_pause = lambda self, state: (_ for _ in ()).throw(RuntimeError("boom"))
        try:
            _dkj_agg.flush(_dkj_state)
        except RuntimeError as _e:
            _dkj_exc = _e
    finally:
        _PauseAggregator._flush_pause = _dkj_orig
    _dkj_sent = len(_dk_notes())
    _dkj_agg = _PauseAggregator(NOW)
    _dkj_agg.add_disk({"id": "ga-4mxaa8-j", "title": "t"}, 90.0, dict(_DK_LOW))
    _dkj_dry = {"pause_cause": {}}
    _reset_captures()
    DRY_RUN = True
    try:
        _dkj_agg.flush(_dkj_dry)
    finally:
        DRY_RUN = False
    if (_dkj_exc is not None and _dkj_sent == 1 and _dkj_state["pause_cause"].get(DISK_LOW_CAUSE_KEY, {}).get("count") == 1
            and not _dk_notes() and _dkj_dry["pause_cause"] == {}):
        _ok("(ga-4mxaa8-j): disk note sent and recorded although the pause flush raised (the error still propagates); "
            "DRY_RUN → no mail, no state")
    else:
        _bad("(ga-4mxaa8-j)", "exc=%r sent=%r state=%r dry_mails=%r dry_state=%r" % (
             _dkj_exc, _dkj_sent, _dkj_state, _dk_notes(), _dkj_dry))

    print("\nScenario (ga-4mxaa8-k): GATE-FEEDBACK 1 — the free disk is the MINI's, and a story the NODE takes (label "
          "node:ok; PILOT_NODE_FIRST=on runs the node-only pass on a low disk) is not held by it: next to a plain "
          "story that folds into the disk note it keeps its own 'dispatch failing' alarm, stays out of the note, and "
          "its body says the disk does not explain its wait")
    _read_disk_state_file = lambda: dict(_DK_LOW)
    _dkk_ids = ["ga-4mxaa8-k-plain", "ga-4mxaa8-k-node"]
    _dkk_beads = [_make_bead(_dkk_ids[0], labels=list(_FNEW), age_min=_STARVE + 5.0, issue_type="task"),
                  _make_bead(_dkk_ids[1], labels=list(_FNEW) + ["node:ok"], age_min=_STARVE + 6.0, issue_type="bug")]
    _bd_approved = lambda root: [dict(b) for b in _dkk_beads]
    st = _reset()
    _dk_seen(st, _dkk_ids)
    run_cycle(NOW, st)
    _dkk_df, _dkk_n = _df_mails(), _dk_notes()
    _dkk_unit = [_disk_low_suppress_reason(dict(_DK_LOW), b) for b in _dkk_beads]
    if (len(_dkk_df) == 1 and _dkk_ids[1] in _dkk_df[0][0] and "este bead é do nó (node:ok)" in _dkk_df[0][1]
            and "a retenção por disco o segura" not in _dkk_df[0][1]
            and len(_dkk_n) == 1 and "1 bead(s)" in _dkk_n[0][0] and _dkk_ids[0] in _dkk_n[0][1]
            and _dkk_ids[1] not in _dkk_n[0][1] and "label node:ok" in _dkk_n[0][1]
            and _dkk_unit[0] is not None and _dkk_unit[1] is None):
        _ok("(ga-4mxaa8-k): plain story → the disk note (which names the node:ok limit); node:ok story → its own alarm "
            "saying the disk does not explain it, not in the note")
    else:
        _bad("(ga-4mxaa8-k)", "SAFETY VIOLATION — a node-bound story was silenced by the MINI's disk: alarmed=%s notes=%s "
             "unit=%r body=%r" % ([s for s, _ in _dkk_df], [(s, [i for i in _dkk_ids if i in b]) for s, b in _dkk_n],
                                  [u is None for u in _dkk_unit], [b for _, b in _dkk_df][:1]))

    print("\nScenario (ga-4mxaa8-l): GATE-FEEDBACK 1, the reviewer's repro — ga-oa0fe1-c's world (node-only sweeps in "
          "the Pilot log, reading 4700 < 5120) with the node:ok bead TYPED like every real bd bead and the live disk "
          "MEASURED low: its own 'dispatch failing' alarm (1/15) stays, no cause note, no disk note")
    _read_pilot_log_lines = lambda: _oa_log(NOW, ["ram"] + ["node"] * 14)
    _read_disk_state_file = lambda: {"state": "low", "free_mb": 4700, "floor_mb": 5120}
    _bd_approved = lambda root: [_make_bead("wa-oa0fe1-n", labels=["story:approved", "node:ok"], title="Node bead",
                                            issue_type="task")]
    _read_pilot_dispatchable_file = lambda: None
    st = _reset()
    st["first_seen_approved"]["wa-oa0fe1-n"] = NOW - 519 * 60
    run_cycle(NOW, st)
    _dkl = [s for s, _ in mail_calls if "wa-oa0fe1-n" in s and "dispatch failing" in s]
    if len(_dkl) == 1 and "Pilot pausado 1/15 sweeps recentes)" in _dkl[0] and not _pc_mails() and not _dk_notes():
        _ok("(ga-4mxaa8-l): typed node:ok bead, low disk, node-only sweeps → 1/15, its own alarm, no cause note, no disk note")
    else:
        _bad("(ga-4mxaa8-l)", "history/per-bead=%r cause=%d disk-notes=%d" % (_dkl, len(_pc_mails()), len(_dk_notes())))
    _read_pilot_log_lines = lambda: _pilot_recent()
    _read_pilot_dispatchable_file = lambda: {"items": [{"id": "ga-4mxaa8-other", "priority": 2}]}

    print("\nScenario (ga-4mxaa8-m): GATE-FEEDBACK lows — (1) an EMPTY POOL_PROBE_DISK_LIB is the default lib, as in "
          "pool-probe.sh's ${...:-}; (2) a reading the lib calls ok while UNDER the floor (its kill switch) is not "
          "described as above the floor; (3) the ok text does not hard-code the heavy-guard floor")
    _dkm_envs = {}
    for _v in ("", "/x/own-lib.sh"):
        try:
            # third-state-waiver: test-only; a python that cannot run leaves the answer None and the check below FAILS via _bad
            _p = subprocess.run(
                [sys.executable, "-I", "-c",
                 "import importlib.util as u,sys; s=u.spec_from_file_location('arc',sys.argv[1]); "
                 "m=u.module_from_spec(s); s.loader.exec_module(m); print(m.DISK_LIB)", os.path.abspath(__file__)],
                capture_output=True, text=True, timeout=60,
                env=dict(os.environ, POOL_PROBE_DISK_LIB=_v, GC_CITY_PATH="/x/city"))
            _dkm_envs[_v] = _p.stdout.strip() if _p.returncode == 0 else None
        except Exception:   # noqa: BLE001
            _dkm_envs[_v] = None
    _dkm_bead = _make_bead("ga-4mxaa8-m", labels=list(_FNEW), issue_type="task")
    _dkm_bent = _disk_body_line({"state": "ok", "free_mb": 3000, "floor_mb": 5120}, _dkm_bead)
    _dkm_ok = _disk_body_line(dict(_DK_OK), _dkm_bead)
    for _lab, _good, _det in (
            ("POOL_PROBE_DISK_LIB empty in the environment → the default lib under CITY; set → that path",
             _dkm_envs.get("") == "/x/city/packs/town-deltas/assets/scripts/disk-headroom-lib.sh"
             and _dkm_envs.get("/x/own-lib.sh") == "/x/own-lib.sh", _dkm_envs),
            ("lib says ok with 3000 < 5120 (kill switch) → no 'acima do piso', names DISK_HEADROOM_ENABLED",
             "acima do piso" not in _dkm_bent and "DISK_HEADROOM_ENABLED" in _dkm_bent, _dkm_bent),
            ("measured ok → 'acima do piso ... (medido)', and no hard-coded heavy-guard number (names DISK_HEAVY_MIN_MB)",
             "acima do piso de 5120 MB (medido)" in _dkm_ok and "6144" not in _dkm_ok and "DISK_HEAVY_MIN_MB" in _dkm_ok,
             _dkm_ok)):
        if _good:
            _ok("(ga-4mxaa8-m) %s" % _lab)
        else:
            _bad("(ga-4mxaa8-m) %s" % _lab, "got %r" % (_det,))
    _read_pilot_dispatchable_file = lambda: None

    # ── ga-xow2igp: a bead the Pilot HOLDS until its defer_until is not starving ────────────────────────────
    # 03/11: wa-3v5l89 (status=deferred, defer_until 2026-11-05T12:00Z — a three-night proof the Mayor parked on
    # purpose) mailed "buildable bead wa-3v5l89 starving 1203min — dispatch failing" (ga-wisp-rmr7d), and the disk
    # note (ga-wisp-8qkgp) named it the oldest waiter. The store query lists status=deferred on purpose (ga-hzt8s)
    # but nothing read defer_until, which the Pilot treats as a hold whatever the status string says (ga-w8btn).
    def _xw_iso(epoch):
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(epoch))

    _XW_AHEAD = _xw_iso(NOW + 2 * 86400)    # like wa-3v5l89: two days ahead
    _XW_FP = "ctx:ready,exec:auto,story:approved"

    def _xw_bead(bid, defer, status="deferred", age_min=1203.0, labels=None):
        b = _make_bead(bid, labels=list(labels if labels is not None else _FNEW), age_min=age_min, issue_type="task")
        if status is not None:
            b["status"] = status
        if defer is not None:
            b["defer_until"] = defer
        return b

    def _xw_world(disk=None, log=None):
        """Where every scenario here starts: the Pilot alive and not paused, a queue snapshot that does not list the
        beads (a bead absent from it alarms, ga-tky97 AC2), no gate focus, the disk as given (None = NÃO MEDIDO)."""
        global _read_gate_focus_file, _read_disk_state_file, _read_pilot_sweep_pause_state_file
        global _read_pilot_dispatchable_file, _read_pilot_log_lines
        _read_gate_focus_file = lambda: None
        _read_disk_state_file = (lambda: dict(disk)) if disk is not None else (lambda: None)
        _read_pilot_sweep_pause_state_file = _pause_off
        _read_pilot_dispatchable_file = lambda: {"items": [{"id": "ga-xow2igp-other", "priority": 2}]}
        _read_pilot_log_lines = log if log is not None else (lambda: _pilot_recent())

    def _xw_seen(st, ids, age_min=1203.0):
        for b in ids:
            st["first_seen_approved"][b] = NOW - age_min * 60

    print("\nScenario (ga-xow2igp-a): THE REPRO — status=deferred, defer_until two days ahead, first seen 1203min ago "
          "and alarmed once before, the Pilot alive → NO mail of any kind, the log names the date, and the bead's "
          "wait clock and alarm record are dropped (the wait starts again at the release)")
    _xw_world()
    _xwa = "ga-xow2igp-a"
    _bd_approved = lambda root: [_xw_bead(_xwa, _XW_AHEAD)]
    st = _reset()
    _xw_seen(st, [_xwa])
    st["alarmed"][_xwa] = {"last": NOW - 86400, "count": 1, "fp": _XW_FP}
    _xw_out = _run_logged(st)
    if (not mail_calls and not notify_calls and not flow_authority_calls and not ledger_calls
            and _xwa not in st["first_seen_approved"] and _xwa not in st["alarmed"]
            and any(_xwa in l and "defer_until %s is still ahead" % _XW_AHEAD in l and "no alarm" in l
                    for l in _xw_out.splitlines())):
        _ok("(ga-xow2igp-a): deferred until a date ahead → no mail / push / ledger; the log names the date; "
            "first-seen clock and alarm record dropped")
    else:
        _bad("(ga-xow2igp-a)", "mails=%s notify=%s first_seen=%s alarmed=%s log=%r" % (
             [s for s, _ in mail_calls], notify_calls, list(st["first_seen_approved"]), list(st["alarmed"]),
             [l for l in _xw_out.splitlines() if _xwa in l][:3]))

    print("\nScenario (ga-xow2igp-b): the line, drawn as the Pilot draws it (held only while defer_until > now) — a "
          "date that passed a minute ago (the status can stay 'deferred' until `bd ready` next runs) and a date equal "
          "to now are evaluated as before and alarm; one second ahead is held")
    _xw_world()
    _xwb = ["ga-xow2igp-b-past", "ga-xow2igp-b-now", "ga-xow2igp-b-1s"]
    _bd_approved = lambda root: [_xw_bead(_xwb[0], _xw_iso(NOW - 60)), _xw_bead(_xwb[1], _xw_iso(NOW)),
                                 _xw_bead(_xwb[2], _xw_iso(NOW + 1))]
    st = _reset()
    _xw_seen(st, _xwb)
    run_cycle(NOW, st)
    _xwb_alarmed = [b for b in _xwb if any(b in s for s, _ in _df_mails())]
    if _xwb_alarmed == _xwb[:2]:
        _ok("(ga-xow2igp-b): passed a minute ago → alarms as before; equal to now → alarms; one second ahead → held")
    else:
        _bad("(ga-xow2igp-b)", "alarmed=%r (want the first two only)" % (_xwb_alarmed,))

    print("\nScenario (ga-xow2igp-c): the whole life, cycle by cycle — deferred for 3h (silent at +0 and +2h, no wait "
          "clock), the first cycle after the release starts the wait (inside the grace, silent), 25min later it "
          "alarms with age 25min — counted from the release, not from the first sighting — and as a FIRST alarm (the "
          "old record was dropped: no 'STILL starving / repeat')")
    _xwc = "ga-xow2igp-c"
    _xwc_rel = 3 * 3600
    _bd_approved = lambda root: [_xw_bead(_xwc, _xw_iso(NOW + _xwc_rel))]
    st = _reset()
    _xw_seen(st, [_xwc])
    st["alarmed"][_xwc] = {"last": NOW - 86400, "count": 2, "fp": _XW_FP}
    _xwc_rows = []
    for _dt in (0, 2 * 3600, _xwc_rel + 60, _xwc_rel + 60 + 25 * 60):
        _reset_captures()
        _t = NOW + _dt
        _xw_world(log=lambda: _pilot_recent_at(_t))
        run_cycle(_t, st)
        _xwc_rows.append(([s for s, _ in _df_mails()], st["first_seen_approved"].get(_xwc)))
    _xw_world()
    if (_xwc_rows[0] == ([], None) and _xwc_rows[1] == ([], None)
            and _xwc_rows[2] == ([], NOW + _xwc_rel + 60)
            and len(_xwc_rows[3][0]) == 1 and "starving 25min" in _xwc_rows[3][0][0]
            and "STILL" not in _xwc_rows[3][0][0] and "repeat" not in _xwc_rows[3][0][0]):
        _ok("(ga-xow2igp-c): +0 / +2h silent with no clock; the cycle after the release starts it (silent); +25min "
            "→ one FIRST alarm saying 25min")
    else:
        _bad("(ga-xow2igp-c)", "per-cycle (mails, first-seen): %r" % (_xwc_rows,))

    print("\nScenario (ga-xow2igp-d): the disk note (ga-4mxaa8) — disk MEASURED under the floor, a plain starving "
          "story and the deferred one (by far the oldest) → ONE note that counts and names only the plain story, and "
          "no per-bead mail for either")
    _xw_world(disk=_DK_LOW)
    _xwd = ["ga-xow2igp-d-held", "ga-xow2igp-d-plain"]
    _bd_approved = lambda root: [_xw_bead(_xwd[0], _XW_AHEAD),
                                 _xw_bead(_xwd[1], None, status="open", age_min=_STARVE + 5.0)]
    st = _reset()
    _xw_seen(st, _xwd[:1])
    _xw_seen(st, _xwd[1:], age_min=_STARVE + 5.0)
    run_cycle(NOW, st)
    _xwd_n = _dk_notes()
    if (len(_xwd_n) == 1 and "1 bead(s)" in _xwd_n[0][0] and _xwd[1] in _xwd_n[0][1]
            and _xwd[0] not in _xwd_n[0][0] and _xwd[0] not in _xwd_n[0][1] and not _df_mails()):
        _ok("(ga-xow2igp-d): 1 disk note for 1 bead (the plain one, named); the deferred one is neither counted nor "
            "named; 0 per-bead mails")
    else:
        _bad("(ga-xow2igp-d)", "notes=%s per-bead=%s" % (
             [(s, [i for i in _xwd if i in b]) for s, b in _xwd_n], [s for s, _ in _df_mails()]))

    print("\nScenario (ga-xow2igp-e): the pause-cause note (ga-5bzrzu) — the Pilot paused 17 of 56 sweeps; two plain "
          "old stories and the deferred one (the oldest of all) → ONE cause note for 2 beads whose oldest is a plain "
          "one; the deferred bead is neither counted nor named")
    _xw_world(log=lambda: _pc_log(NOW, 56, 17))
    _read_pilot_dispatchable_file = lambda: None
    _xwe = ["ga-xow2igp-e-held", "ga-xow2igp-e-p1", "ga-xow2igp-e-p2"]
    _xwe_ages = {_xwe[0]: 8016, _xwe[1]: 3455, _xwe[2]: 2367}
    _bd_approved = lambda root: [_xw_bead(_xwe[0], _XW_AHEAD, age_min=8016.0),
                                 _xw_bead(_xwe[1], None, status="open", age_min=3455.0),
                                 _xw_bead(_xwe[2], None, status="open", age_min=2367.0)]
    st = _reset()
    for _b, _a in _xwe_ages.items():
        _xw_seen(st, [_b], age_min=float(_a))
    run_cycle(NOW, st)
    _xwe_n = _pc_mails()
    if (len(_xwe_n) == 1 and "2 bead(s)" in _xwe_n[0][0] and _xwe[1] in _xwe_n[0][0] and "3455min" in _xwe_n[0][0]
            and _xwe[0] not in _xwe_n[0][0] and _xwe[0] not in _xwe_n[0][1] and _xwe[2] in _xwe_n[0][1]
            and not _df_mails()):
        _ok("(ga-xow2igp-e): 1 cause note, 2 beads, oldest = the plain 3455min one; the deferred bead (8016min) is "
            "neither counted nor named; 0 per-bead mails")
    else:
        _bad("(ga-xow2igp-e)", "notes=%s per-bead=%s" % ([s for s, _ in _xwe_n], [s for s, _ in _df_mails()]))

    print("\nScenario (ga-xow2igp-f): the hold is the DATE, as in the Pilot's own filter (ga-w8btn) — a future "
          "defer_until on a bead whose status was reset to open (something else rewrote it, the date was left alone) "
          "and on one with no status field at all is a hold too")
    _xw_world()
    _xwf = ["ga-xow2igp-f-open", "ga-xow2igp-f-nostatus"]
    _bd_approved = lambda root: [_xw_bead(_xwf[0], _XW_AHEAD, status="open"), _xw_bead(_xwf[1], _XW_AHEAD, status=None)]
    st = _reset()
    _xw_seen(st, _xwf)
    run_cycle(NOW, st)
    if not mail_calls and not any(b in st["first_seen_approved"] for b in _xwf):
        _ok("(ga-xow2igp-f): future defer_until on status=open and on a bead with no status → no mail, no wait clock")
    else:
        _bad("(ga-xow2igp-f)", "mails=%s first_seen=%s" % ([s for s, _ in mail_calls], list(st["first_seen_approved"])))

    print("\nScenario (ga-xow2igp-g): controls — (1) what is NOT a hold keeps going through the old path: a deferred "
          "bead with no defer_until, one holding a string that is not a timestamp, one holding a number (the last two "
          "are named in the log: a date nobody could read mutes nothing); (2) a bead that IS held is still classified "
          "and routed out by its labels (ga-hzt8s widened the query so that deferred beads get classified)")
    _xw_world()
    _xwg = ["ga-xow2igp-g-nodate", "ga-xow2igp-g-junk", "ga-xow2igp-g-number"]
    _xwg_route = "ga-xow2igp-g-route"
    _bd_approved = lambda root: [_xw_bead(_xwg[0], None), _xw_bead(_xwg[1], "depois do almoço"),
                                 _xw_bead(_xwg[2], 1893456000),
                                 _xw_bead(_xwg_route, _XW_AHEAD, labels=["story:approved", "story:needs-device"])]
    st = _reset()
    _xw_seen(st, _xwg)
    _xw_out = _run_logged(st)
    _xwg_alarmed = [b for b in _xwg if any(b in s for s, _ in _df_mails())]
    _xwg_lines = _xw_out.splitlines()
    for _lab, _good, _det in (
            ("no defer_until / a string that is not a timestamp / a number → all three alarm as before",
             _xwg_alarmed == _xwg, _xwg_alarmed),
            ("the string and the number are named in the log as unreadable; the missing date is not",
             all(any(b in l and "cannot be read as a timestamp" in l for l in _xwg_lines) for b in _xwg[1:])
             and not any(_xwg[0] in l and "cannot be read as a timestamp" in l for l in _xwg_lines),
             [l for l in _xwg_lines if "cannot be read as a timestamp" in l][:3]),
            ("a held bead (defer_until ahead) carrying story:needs-device is still routed out of story:approved",
             (_xwg_route, "story:approved") in label_removes and (_xwg_route, "story:needs-device") in label_adds,
             (label_removes, label_adds))):
        if _good:
            _ok("(ga-xow2igp-g) %s" % _lab)
        else:
            _bad("(ga-xow2igp-g) %s" % _lab, "got %r" % (_det,))

    print("\nScenario (ga-xow2igp-h): the reader itself — RFC 3339 as bd writes it and the shapes around it: Z, a "
          "numeric offset (the INSTANT counts, not the wall clock), a 9-digit fraction (python 3.9 cannot "
          "fromisoformat it), past / now / ahead, absent / null / blank, the ends of the calendar, and what is not a "
          "timestamp (logged, never an exception)")

    def _xw_east(epoch):
        return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(epoch + 3 * 3600)) + "+03:00"

    def _xw_call(raw, present=True):
        bead = {"id": "ga-xow2igp-h"}
        if present:
            bead["defer_until"] = raw
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            try:
                got = _deferred_until_reason(bead, NOW)
            except Exception as e:   # noqa: BLE001
                got = "RAISED %r" % (e,)
        return got, buf.getvalue()

    # (label, raw, key present, held, named in the log as not a timestamp)
    _xwh = [
        ("key absent", None, False, False, False),
        ("null", None, True, False, False),
        ("empty string", "", True, False, False),
        ("blank string", "   ", True, False, False),
        ("Z, one second ahead", _xw_iso(NOW + 1), True, True, False),
        ("Z, equal to now", _xw_iso(NOW), True, False, False),
        ("Z, one second behind", _xw_iso(NOW - 1), True, False, False),
        ("+00:00, ahead", _xw_iso(NOW + 3600)[:-1] + "+00:00", True, True, False),
        ("+03:00, the instant is 1h ahead (the wall clock reads 4h ahead)", _xw_east(NOW + 3600), True, True, False),
        ("+03:00, the instant is 1h BEHIND though the wall clock reads 2h ahead", _xw_east(NOW - 3600), True, False, False),
        ("9-digit fraction, ahead", _xw_iso(NOW + 3600)[:-1] + ".123456789Z", True, True, False),
        ("end of the calendar", "9999-12-31T23:59:59Z", True, True, False),
        ("Go's zero time", "0001-01-01T00:00:00Z", True, False, False),
        ("end of the calendar with an offset that overflows", "9999-12-31T23:59:59-03:00", True, False, True),
        ("start of the calendar with an offset that overflows", "0001-01-01T00:00:00+03:00", True, False, True),
        ("not a timestamp", "next week", True, False, True),
        ("a date that does not exist", "2026-13-45T99:99:99Z", True, False, True),
        ("a number", 1893456000, True, False, True),
        ("a boolean", True, True, False, True),
        ("a list", [_xw_iso(NOW + 3600)], True, False, True),
    ]
    _xwh_bad = []
    for _lab, _raw, _present, _held, _named in _xwh:
        _got, _logged = _xw_call(_raw, _present)
        _is_held = isinstance(_got, str) and _got.startswith("defer_until ")
        _is_named = "cannot be read as a timestamp" in _logged
        if _is_held != _held or _is_named != _named or (_got is not None and not _is_held):
            _xwh_bad.append((_lab, _got, _logged.strip()[:80]))
    if not _xwh_bad:
        _ok("(ga-xow2igp-h): %d shapes — ahead (any offset, any fraction) → the reason; absent / blank / at or before "
            "now → None; not a timestamp → None AND logged; no exception on any of them" % len(_xwh))
    else:
        _bad("(ga-xow2igp-h)", "%d of %d wrong: %r" % (len(_xwh_bad), len(_xwh), _xwh_bad[:4]))
    _read_pilot_dispatchable_file = lambda: None

    # ── result ────────────────────────────────────────────────────────────────
    print("\n[reconciler selftest] %d passed, %d failed" % (ok_count[0], fail_count[0]))
    if fail_count[0]:
        sys.exit(1)


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        _selftest()
    else:
        main()
