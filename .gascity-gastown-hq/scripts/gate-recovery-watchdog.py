#!/usr/bin/env python3
"""Self-healing gate watchdog — SPAWNS A DEDICATED REPAIR AGENT, Athos is FYI-only.

Philosophy (per Athos, 2026-06-07; sharpened 2026-06-11 / ga-afytf): a serious
problem must not merely ping the human who can't fix it. Autonomy does not require
a 100%-automatic fix — it requires WAKING AN AGENT that investigates and resolves
without depending on the Mayor being awake. So on detect this watchdog now SPAWNS
a dedicated repair agent (a gastown.dog) and hands it the runbook + diagnostics;
the agent runs the recovery ladder itself and escalates to the human only if it
fails. The Mayor is a FALLBACK (woken only if a repair agent could not be spawned),
not the primary actor. Athos is notified as a courtesy FYI ("detectei X, despachei
reparo") and paged LOUDLY only as a last resort if recovery never lands.

This is the "automatic crew member" that the 2026-06-07 outage lacked: the gate
died at ~20:00 and was only fixed hours later because a human crew member happened
to notice and mailed the Mayor. This watchdog is that noticer — in minutes — and
now also the dispatcher of the fixer, so recovery does not wait on the Mayor.

DETECTS (gate not producing verdicts — the tonight signature):
  - 2+ "Gate FAILED: TIMEOUT" in the dispatcher log within TIMEOUT_WINDOW, OR
  - a marker stuck gate-status:dispatching past DISPATCH_STUCK_SEC while every
    gate-reviewer session (local or remote) sits non-active (spawned but never
    materialized) — judged only on a session list that could be READ (ga-fwuo49i).
  Corroborated by Dolt instability lines in the supervisor log (connection reset /
  bead store closed / invalid connection) — the root cause that night.

DETECTS (head-of-line stale-branch block — the ga-hl0gq signature, 2026-06-10):
  - the dispatcher keeps re-picking the SAME head-of-queue branch every sweep (the oldest
    one until ga-q8tj7p; since then the first by priority > feature > age), its
    auto-rebase conflicts (dead author), it re-queues gate-status:queued, and the
    whole queue behind it stops draining (zero merges). Signature: the last
    >=HEADOFLINE_MIN_SWEEPS "Dispatcher sweep complete" lines are all
    "verdict=QUEUED (retry ...)" naming the SAME branch.
  This mode is INVISIBLE to the two checks above: no run reaches verdict
  collection, so there is no TIMEOUT and no "Verdicts 0/N" poll line — which is
  exactly why the 2026-06-10 stall ran 49min before a human asked for status.
  Detected here in ~2 sweeps (~6min). The permanent dispatcher-level auto-skip is
  ga-q3ig2; this wake is the detection+recovery bridge until it lands.
  Only THIS ending ('QUEUED (retry N/M, dead author)') gets a repair dog: the runbook
  re-anchors/supersedes a branch that conflicts with main.

OBSERVES (the other QUEUED endings — ga-mlzqg4, 25/09 incident):
  - the dispatcher has more than one 'verdict=QUEUED (...)' ending. The proven-clean
    one ('merge-tree proven clean, transient failures repeat, staying in bounded retry
    — ga-y5c29l') ran 28-30 sweeps on ONE branch (82min) and was invisible to the check
    above, whose pattern only knows '(retry'. It is now recognised (>=
    HEADOFLINE_NONREPAIR_MIN_SWEEPS same-branch sweeps) and LOGGED, rate-limited per
    branch — with NO repair dog: for a branch merge-tree already proved clean the
    'auto-rebase conflicts' premise of the runbook above is false.

DETECTS (orphaned queued marker — the gt-mqkwj signature, 2026-06-12):
  - a gate-status:queued marker created during a dispatcher OUTAGE (a gap with no
    'sweep complete' lines) whose gate_run was dropped, so on recovery the
    dispatcher LEAPFROGS it for newer markers — it never gets dispatched, its
    source bead sits in_progress forever, and the pool reconciler re-spawns a
    worker onto already-finished work ~6x. INVISIBLE to all three checks above:
    not 'dispatching' (stuck_dispatching blind), no TIMEOUT (recent_timeouts
    blind), and not head-of-line (the queue drains for OTHER branches, so
    headofline_stall sees verdicts advancing for those).
  Signature (orphaned_queued_marker, ga-dtecvq — keyed on what the dispatcher SAW, published by the
    dispatcher itself, NOT on which marker it claimed): every sweep that computes the queue order, the
    dispatcher writes {at, order[{id,class}], set_aside[id]} to .gc/runtime/gate-queue-order.json
    (gate-queue-order-publish.lib.sh; the last 6 sweeps are kept, so the history lives in the file, not in
    this daemon's memory). A queued marker M is an orphan only when ALL of these hold:
      (a) M is queued and at least ORPHAN_MIN_AGE_SEC old;
      (b) the published file is readable, holds >= ORPHAN_ORDER_SWEEPS (3) publications with strictly
          increasing times, the newest no further ahead of now than a clock-skew margin (ORPHAN_ORDER_MARGIN_SEC),
          and the newest is fresh (ORPHAN_DRAIN_FRESH_SEC);
      (c) this watchdog has seen M queued at EVERY poll since before the oldest of those publications (less a
          margin) — a marker that left the queue and came back inside the window was never in a position to
          be seen in it. That is the watchdog's own record (_orphan_track), not bd's: a re-queue is a label
          write, and bd's modification time does not move on one;
      (d) M is in NONE of those publications, neither in `order` nor in `set_aside`.
    Why this is a PROOF and not a guess: the selection excludes nothing but a retry cooldown, and a cooldown
    marker is published as set_aside. So a queued marker in neither list was not in the dispatcher's input — a
    fact about what it could see, true whatever the order is. A P3 marker that sits in `order` behind a stream
    of newer P0s is working as designed (priority > feature > age, ga-q8tj7p): it is IN the order, so it is
    never an orphan, however old. The previous proof read the CLAIM order ("a newer marker was claimed while
    an older one was overdue") and rested on a priority-blind overdue tier that no longer exists.
    Three states, never two: every input the file cannot establish — missing, not JSON, a different version, a
    malformed publication, fewer than 3 sweeps (right after a deploy), a stale newest publication (the
    dispatcher is not running, or exits before computing an order — quiet hours, headroom gate), a clock that
    steps backwards, a watchdog that has not been polling the queue since before the window (it just
    started, or a poll failed or was skipped for minutes) — is "cannot prove": said once an hour for as long
    as a candidate exists ("orphan-proof unavailable (<reason>)"), never "orphan". A dispatcher that has not
    been restarted onto the publishing code therefore shows up as "order-unreadable", not as silence.

ON DETECT:
  1. snapshot diagnostics to /tmp/gate-watchdog-diag-<ts>.txt
  2. SPAWN a dedicated repair agent: route the runbook (referencing the
     gate-reviewer-spawn-failure-playbook memory + the known fix) as a task bead to
     the gastown.dog pool AND spawn a dog directly (gc session new) so recovery does
     not depend on the demand-reconciler, which the gate-down failure mode can itself
     wedge. The agent collects diagnostics, runs the runbook (kickstart supervisor,
     kill+re-convene a frozen reviewer, check rig-path/Dolt), and escalates to Athos
     via notify if it cannot recover. If spawning fails, FALL BACK to waking the Mayor.
  3. notify Athos FYI (low priority): "gate travou, despachei agente de reparo".
  4. cooldown WAKE_COOLDOWN before dispatching another repair cycle.

ESCALATE (last resort): if still broken after ESCALATE_AFTER_WAKES repair-cycles,
fire ntfy 🚨 -p 5 to Athos — autonomous recovery couldn't fix it, a human is needed.

Recovers silently: when a Gate PASSED appears after a dispatch, reset state (solved).
Never crashes (every external call guarded); silence = healthy.
"""
import json, time, datetime, subprocess, os, re, inspect
import sys as _sys
_sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__))))
from gc_ledger import gc_ledger_append as _grw_ledger
import quiet_hours

CITY = os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
DISPATCH_LOG = os.path.join(CITY, ".gc/logs/quality-gate-dispatcher.log")
PILOT_LOG = os.path.join(CITY, ".gc/logs/pilot-dispatcher.log")
SUPERVISOR_LOG = "/Users/athos/.gc/supervisor.log"
SITE_TOML = os.path.join(CITY, ".gc/site.toml")
NOTIFY = "/Users/athos/.local/bin/notify"
DOG_TEMPLATE = "gastown.dog"   # utility pool the repair agent is spawned into (ga-afytf)
QUOTA_CHECK = os.path.join(CITY, "scripts/claude-quota-check.sh")  # ground-truth quota verdict (ga-wjlv9)
BD_LIST_CACHED = os.path.join(CITY, "scripts/bd-list-cached.sh")  # ga-h199q: read-cache shim (ga-48xcv) — drop-in ["bash", BD_LIST_CACHED] prefix replaces "bd" at read-only (list/show) call sites; only-list/show/query safety boundary lives in the shim itself, so a write accidentally routed through it still passes straight to the real bd, unaffected
# Flags for EVERY `list` of type:quality-gate-marker (ga-oi8gb4, same rule as ga-vm20x). --include-infra: bd 1.1.0 treats an
# --ephemeral bead as INFRA and omits it from a plain `list --all`; pilot-dispatcher's auto-remerge marker was born that way
# (ga-wisp-*), so the closers below never saw it — four phantoms stayed open 7-20 days and FIX 8 could not see that the
# source bead still had an open marker. --limit 0: bd cuts at 50 rows silently (ga-21kmp).
# vazio → no marker, the sweep has nothing to do; falhou/ilegível → the caller's None/return (inert, never a guess).
MARKER_LIST_FLAGS = ["--all", "--limit", "0", "--include-infra"]

POLL_SEC = 120  # ga-8smq3: was 60; all thresholds below are 12-40min, so 120s loses no detection latency while halving this daemon's Dolt poll load
TIMEOUT_WINDOW_SEC = 1800      # 2+ timeouts within 30min = gate not producing verdicts
DISPATCH_STUCK_SEC = 720       # marker dispatching >12min w/ no active reviewers = spawn fail
PILOT_JAM_WINDOW_SEC = 900     # 2+ sweep-aborts within 15min = Pilot jammed on a bad bead
PILOT_STALL_SEC = 2400         # pilot log silent >40min = Pilot dead/not sweeping
GRW_WAKE_GRACE = os.environ.get("GRW_WAKE_GRACE", "1") != "0"  # ga-m1o5: suppress a stall verdict a machine sleep can fully explain (mirrors daemon-presence-watchdog.sh's DPW_WAKE_GRACE)
HEADOFLINE_MIN_SWEEPS = 2      # >=2 consecutive QUEUED-retry sweeps on the SAME branch = head-of-line block
HEADOFLINE_LOG_FRESH_SEC = 600 # ignore if dispatcher log is staler than this (that's ENGINE-STALL's job)
# ga-mlzqg4: the OTHER `verdict=QUEUED (...)` outcomes (merge-tree-proven-clean retry, live-author
# transient race). Log-only — see headofline_nonrepair(). 5 sweeps ~ 15min at the dispatcher's
# ~3min cadence (the 25/09 incident ran 28-30 sweeps / 82min), long enough that a couple of
# ordinary transient retries on one branch do not trip it.
HEADOFLINE_NONREPAIR_MIN_SWEEPS = int(os.environ.get("GRW_HOL_NONREPAIR_MIN_SWEEPS", "5"))
HEADOFLINE_NONREPAIR_LOG_EVERY_SEC = int(os.environ.get("GRW_HOL_NONREPAIR_LOG_EVERY_SEC", "1800"))
ORPHAN_DRAIN_FRESH_SEC = 1200  # the dispatcher's newest PUBLISHED queue order must be this fresh (20min ~ 6 sweeps at its ~3min cadence): older, and the file describes a dispatcher that is not running or not publishing — 'absent from it' then means nothing
ORPHAN_MIN_AGE_SEC = 1800      # a queued marker younger than this is not even a candidate (ga-yprwyk's floor, kept): the real bar is the published-order window below
# ga-b1iulk: orphaned_queued_marker() was BLIND from 15/09 (strict UTF-8 read of the dispatcher log), so its
# proof was never exercised against today's dispatcher. The first live read after the reader fix flagged
# ga-b9pz7q (age 3.5h) as orphaned; the dispatcher claimed that very marker ~3min later. That proof — "the head's
# branch is unmentioned while a NEWER marker's branch is" — assumed the dispatcher works the queue oldest-first;
# it is tiered (and since ga-q8tj7p it is priority > feature > age, so a newer P0 legitimately beats an older P3
# for as long as P0s keep arriving). Any proof built on CLAIM ORDER is therefore unsound; the proof now rests on
# the dispatcher's PUBLISHED queue order instead (ga-dtecvq, see the module docstring), which says what the
# dispatcher SAW, not which marker won. Each false positive would hold the single repair-dog slot
# (MAX_ACTIVE_REPAIR_DOGS) a real gate outage needs, so the repair path is still OFF unless explicitly enabled;
# the signal is still logged (once per marker per ORPHAN_LOGONLY_EVERY_SEC).
# The acceptance bar for flipping it is an observation, not a unit test: run this detector against the LIVE
# published order through >= 1 complete drain of a deep queue and see ZERO false positives, then flip the default.
GRW_ORPHAN_REPAIR_ENABLED = os.environ.get("GRW_ORPHAN_REPAIR_ENABLED", "0") == "1"
ORPHAN_LOGONLY_EVERY_SEC = int(os.environ.get("GRW_ORPHAN_LOGONLY_EVERY_SEC", "1800"))
# ga-dtecvq knobs: the file the dispatcher publishes its queue order to, and how much of it a verdict needs.
ORPHAN_ORDER_FILE = os.environ.get("GATE_QUEUE_ORDER_FILE") or os.path.join(CITY, ".gc/runtime/gate-queue-order.json")
try:
    ORPHAN_ORDER_SWEEPS = max(2, int(os.environ.get("GRW_ORPHAN_ORDER_SWEEPS", "3")))  # consecutive published sweeps a marker must be absent from; one is a snapshot, not a pattern, so never below 2
except ValueError:
    ORPHAN_ORDER_SWEEPS = 3
ORPHAN_ORDER_MARGIN_SEC = 60       # slack between the dispatcher's sweep clock and this watchdog's poll clock (1s resolution, two processes); a marker must have been watched queued this long BEFORE the window's first publication
ORPHAN_WATCH_GAP_SEC = 3 * POLL_SEC  # two polls further apart than this are not one watch: a marker may have left the queue and come back between them (a poll or two skipped by a slow loop is tolerated)
ORPHAN_NOTE_EVERY_SEC = 3600       # a "cannot prove" note (proof unavailable) is printed at most this often per reason
WAKE_COOLDOWN_SEC = int(os.environ.get("WAKE_COOLDOWN_SEC", "1200"))   # base: don't dispatch a new repair for the SAME condition more than once per 20min
ESCALATE_AFTER_WAKES = int(os.environ.get("ESCALATE_AFTER_WAKES", "2"))  # after N unresolved repair-cycles for one condition, page Athos 🚨

# ---- RUNAWAY GOVERNOR knobs (ga-wisp-q9b3as2: the watchdog spawned ~28 repair
#      dogs — 6 for the SAME marker — because nothing deduped, capped, or backed
#      off; their collective bd/gc poll load became a PRIMARY Dolt-CPU driver that
#      WORSENED the reviewer boot-stall the watchdog was reacting to → it spawned
#      MORE. These bound the loop. All env-overridable; defaults are conservative). ----
GRW_ENABLED = os.environ.get("GRW_ENABLED", "1") != "0"          # kill switch: "0" = detect+log only, never spawn/wake
GRW_DRY_RUN = os.environ.get("GRW_DRY_RUN", "0") == "1"          # "1" = log the spawn decision but do not actually spawn (observability/test)
MAX_ACTIVE_REPAIR_DOGS = int(os.environ.get("MAX_ACTIVE_REPAIR_DOGS", "3"))   # hard cap: never spawn while >= this many watchdog repair dogs are already live
MAX_SPAWNS_PER_CONDITION = int(os.environ.get("MAX_SPAWNS_PER_CONDITION", "3"))  # after N spawns for the SAME condition (no recovery), stop spawning; notify-once only
REPAIR_DOG_STALE_SEC = int(os.environ.get("REPAIR_DOG_STALE_SEC", "3600"))    # a repair dog older than this no longer counts (assumed done/reaped) for dedup+cap
WAKE_BACKOFF_MAX_SEC = int(os.environ.get("WAKE_BACKOFF_MAX_SEC", "7200"))    # exponential per-condition cooldown backoff is capped here (2h)
REPAIR_DUAL_SPAWN = os.environ.get("REPAIR_DUAL_SPAWN", "0") == "1"           # "0" (default) = direct-spawn first, sling durable bead ONLY if direct fails (halves load); "1" = legacy always-both

# ---- DIRECT SELF-HEAL knobs (the two toils the Mayor fixed BY HAND ~6x/day) ----
# Unlike the spawn-a-dog / wake-the-Mayor detectors above, these two features
# perform the recovery MUTATION DIRECTLY (the same `bd close/update/label` +
# `gc session close` the Mayor ran by hand) so the gate self-heals without waiting
# on a dog (which itself can hang) or a Mayor (who may be asleep). Both are bounded,
# fail-SAFE (any query error → skip, never a blind mutation), honor GRW_DRY_RUN
# (log the decision, mutate nothing — used for the live sanity pass) and the
# GRW_ENABLED master kill-switch. They are cheap bd ops, so they run every sweep
# even while the spawn-detectors are infra-throttled (a reap FREES load; a fail-safe
# skip fires automatically if Dolt is wedged and the queries fail).
#
# FIX 1 — auto-reap a HUNG gate-reviewer / stale gate-status:running gate-run.
GRW_REAP_HUNG_ENABLED = os.environ.get("GRW_REAP_HUNG_ENABLED", "1") != "0"
REVIEW_HANG_MINUTES = int(os.environ.get("GRW_REVIEW_HANG_MINUTES", "18"))       # a run must be >this old before reap is even considered — well above a normal 9-min review and below the guard's 55m/90m TTLs so the toil is caught EARLY, not after 30-40m
REAP_MAX_PER_SWEEP = int(os.environ.get("GRW_REAP_MAX_PER_SWEEP", "3"))          # hard cap on hung-run reaps per sweep
LIVENESS_RESAMPLE_SEC = int(os.environ.get("GRW_LIVENESS_RESAMPLE_SEC", "8"))    # gap between the two liveness samples that confirm SUSTAINED-idle (never reap on a single snapshot — a real review can blip asleep between heartbeats)
# FIX 2 — auto-requeue a STUCK gate-status:error marker (error → queued).
GRW_REQUEUE_ERROR_ENABLED = os.environ.get("GRW_REQUEUE_ERROR_ENABLED", "1") != "0"
ERROR_REQUEUE_MINUTES = int(os.environ.get("GRW_ERROR_REQUEUE_MINUTES", "8"))    # a marker must sit in error >this before requeue, so a transient error self-clears on the dispatcher's own next sweep first
ERROR_REQUEUE_MAX_PER_SWEEP = int(os.environ.get("GRW_ERROR_REQUEUE_MAX_PER_SWEEP", "5"))
ERROR_REQUEUE_MAX_ATTEMPTS = int(os.environ.get("GRW_ERROR_REQUEUE_MAX_ATTEMPTS", "3"))  # after K watchdog-requeues of the SAME marker (it keeps re-erroring), STOP and escalate to the Mayor — mirror the gate's own fix-attempt cap philosophy instead of an infinite requeue loop
# FIX 3 — kill a FROZEN gate-reviewer (state=active but last_active silent past the
# threshold). reap_hung_runs (FIX 1) CANNOT catch this: its reviewer reads active, so
# hung_run_verdict returns skip:reviewer-active. The dispatcher's own ga-q8tmn detects
# the freeze and re-convenes, but only MAX_RESPAWNS_PER_SLOT (2) times — after that it
# waits the full 45m outer timeout. That is the ~90-min stall the Mayor cleared by hand
# with `gc session kill` (2026-07-02: reviewer 6ohacd silent 34m, queue starved to
# 531m). A working reviewer refreshes last_active on EVERY tool call, so >this-many
# seconds of silence is a wedged Claude. `gc session kill` makes the reconciler revive
# it in place (same id, fresh runtime → the dispatcher's slot ref stays valid). This is
# the BACKSTOP after the dispatcher gives up, so the threshold sits WELL past its
# ~9-min diff-scaled detection + 2 respawns.
GRW_REAP_FROZEN_ENABLED = os.environ.get("GRW_REAP_FROZEN_ENABLED", "1") != "0"
FROZEN_KILL_SECS = int(os.environ.get("GRW_FROZEN_KILL_SECS", "900"))            # 15min of last_active silence on a STILL-active reviewer = definitively wedged (past the dispatcher's own detect+respawn cycle); SUSTAINED-confirmed on a resample before any kill
FROZEN_KILL_MAX_PER_SWEEP = int(os.environ.get("GRW_FROZEN_KILL_MAX_PER_SWEEP", "2"))  # blast-radius cap: if MANY reviewers are silent at once (systemic Dolt/quota outage) killing them only churns — cap it and let the infra detectors + Mayor escalation handle a mass outage
# ga-krfgc: FROZEN_KILL_SECS above was a FLAT 15min, unaware that quality-gate-
# dispatcher.sh's own verdict_timeout_minutes for the SPECIFIC run a reviewer is
# working (ga-ltr3c: base 22min, diff-scaled up to a 50min cap) can legitimately be
# much larger — and once a reviewer ACKs, nothing in the dispatcher re-checks its
# progress again short of that full outer timeout (gate_scaled_reviewer_stale's
# window governs only the pre-ACK wait). Measured 2026-09-12: 6 gate-runs
# (2026-08-30..09-11) were fully superseded by a frozen-reviewer kill at a flat
# ~19-25min elapsed REGARDLESS of their own verdict_timeout_minutes ranging
# 26-36min (a 10min spread with NO corresponding spread in close time) — 3 of the
# 4 fully-traced sessions had explicitly ACKed ("producing output") before going
# silent, i.e. were confirmed alive, not crashed. GRW_FROZEN_KILL_SCALE_ENABLED
# scales the kill threshold to FROZEN_KILL_SCALE_FRACTION of the run's OWN
# verdict_timeout_minutes (best-effort lookup, only for sessions that already
# crossed the flat floor below — never adds Dolt load per live session), floored
# at FROZEN_KILL_SECS (zero behavior change for the base/default-diff case, which
# is the majority) and capped at FROZEN_KILL_MAX_SECS so this stays a FAST
# backstop, never as patient as the dispatcher's own outer timeout — ga-pp5vh's
# whole point was to beat that timeout, not match it. See scaled_frozen_kill_secs().
GRW_FROZEN_KILL_SCALE_ENABLED = os.environ.get("GRW_FROZEN_KILL_SCALE_ENABLED", "1") != "0"
FROZEN_KILL_SCALE_FRACTION = float(os.environ.get("GRW_FROZEN_KILL_SCALE_FRACTION", "0.6"))
FROZEN_KILL_MAX_SECS = int(os.environ.get("GRW_FROZEN_KILL_MAX_SECS", "1800"))   # 30min ceiling — half of the dispatcher's own 50min worst-case cap
GRW_FROZEN_REQUEUE_ENABLED = os.environ.get("GRW_FROZEN_REQUEUE_ENABLED", "1") != "0"  # ga-pp5vh: after FIX 3 kills a confirmed-frozen reviewer, ALSO supersede+requeue its now-orphaned run if that reviewer was the run's sole pending one — closing the ~15min(kill)->~29min(dispatcher Phase C timeout) gap that zeroed gate throughput 2026-07-22. Independent toggle from GRW_REAP_FROZEN_ENABLED so the requeue extension can be killed without disabling the frozen-reviewer kill itself.
GRW_FROZEN_PERMISSION_CHECK_ENABLED = os.environ.get("GRW_FROZEN_PERMISSION_CHECK_ENABLED", "1") != "0"  # ga-42nfj: before a SUSTAINED-confirmed frozen reviewer is killed, check whether its pane shows an OPEN PERMISSION-PROMPT DIALOG (same class of bug as ga-lxk26, different mechanism — reap_hung_runs (FIX 1)/agent-stuck-escalation.sh never see this path at all) and skip the kill + escalate instead of destroying a session that is one human keypress from resolving. Independent toggle from GRW_REAP_FROZEN_ENABLED, same precedent as GRW_FROZEN_REQUEUE_ENABLED, so the permission check can be killed without disabling the frozen-reviewer reap itself.
GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED = os.environ.get("GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED", "1") != "0"  # ga-9as9h: neither FIX 1 (reap_hung_runs) nor FIX 3's requeue extension (_requeue_run_after_frozen_kill) ever touched the superseded run's own STILL-OPEN verdict bead(s) — only the run bead got closed. A reviewer session that outlives the kill (or gets revived under the same name later) has its OWN startup/poll check ONLY its assigned in_progress work; finding the stale verdict bead still open+assigned, it resumes reviewing a run that can never land a verdict again, while the run that actually needs it sits at zero reviewers. Measured live 2026-08-10: two reviewer sessions each burned a full review on a dead run's verdict bead in a row (3 supersedes on one source-bead chain) before a human manually repointed one by hand. Independent toggle from GRW_REAP_FROZEN_ENABLED/GRW_FROZEN_REQUEUE_ENABLED, same precedent as GRW_FROZEN_PERMISSION_CHECK_ENABLED, so this reclaim step can be killed without disabling the supersede/requeue it rides along with.
# FIX 4 — reap a QUEUED marker whose SOURCE is done, and clear a STALE gate:reviewing
# label that STARVES a queued marker. Root (2026-07-02, a 9h head-of-line stall): a
# reviewer that DRAINS during startup leaves `gate:reviewing` on its SOURCE bead with
# NO terminal path to clear it → the dispatcher skips re-dispatch ("already in review")
# → the marker starves forever (wa-ya17c queued 572min). Separately, several markers'
# SOURCES had already CLOSED (work merged) but the queued markers were never reaped —
# phantom queue depth that inflates the "oldest queued" alarm. FIX 1/2 don't cover a
# gate-status:queued marker (they handle running-run reaps + gate-status:error). The
# Mayor cleaned both by hand; this makes it durable.
GRW_REAP_ORPHAN_ENABLED = os.environ.get("GRW_REAP_ORPHAN_ENABLED", "1") != "0"
ORPHAN_MARKER_MIN_MINUTES = int(os.environ.get("GRW_ORPHAN_MARKER_MIN_MINUTES", "15"))  # a marker must be queued >this before FIX4 touches it — so a normal spin-up (source briefly gate:reviewing before the marker flips to dispatching) is never mistaken for a stale leak
ORPHAN_MAX_PER_SWEEP = int(os.environ.get("GRW_ORPHAN_MAX_PER_SWEEP", "8"))
# FIX 5 — recover a STRANDED-VERDICT run: gate-status:running with ALL required verdicts
# DELIVERED but never finalized (the managing dispatcher sweep died post-verdict → the
# run sits 'running' forever, the source keeps a stale gate:reviewing → the kanban shows
# a phantom 'em revisão' with NO live reviewer; wa-99jug 2026-07-02). reap_hung_runs
# (FIX 1) SKIPS this — it requires 0 delivered verdicts (a delivered verdict reads as
# 'producing'). Recovery = supersede the run + clear the source's stale gate:reviewing +
# re-queue the marker so a fresh sweep re-reviews and finalizes cleanly (merge on PASS,
# needs-fix on FAIL — the watchdog never duplicates that crown-jewel logic). Per-marker
# attempt cap → escalate to needs-human if a marker keeps stranding.
GRW_REAP_STRANDED_ENABLED = os.environ.get("GRW_REAP_STRANDED_ENABLED", "1") != "0"
STRANDED_RUN_MINUTES = int(os.environ.get("GRW_STRANDED_RUN_MINUTES", "5"))       # ga-5t5w: minutes since the LAST VERDICT was DELIVERED (not run creation — see stranded_verdict_verdict). A healthy finalize is seconds after the last verdict; 5min (~1-2 dispatcher Phase C sweeps) past = the managing sweep is dead. SUSTAINED-confirmed on a resample first.
STRANDED_MAX_ATTEMPTS = int(os.environ.get("GRW_STRANDED_MAX_ATTEMPTS", "2"))     # after K recoveries of the SAME marker (finalize keeps dying), escalate to needs-human instead of another futile re-review
GRW_STRANDED_LABEL_RE = re.compile(r"^grw-stranded:(\d+)$")                        # restart-safe per-marker stranded-recovery counter
RECOVERY_LOG = os.path.join(CITY, ".gc/logs/gate-recovery-actions.jsonl")        # durable jsonl audit of every direct reap/requeue (evidence)
GRW_REQUEUE_LABEL_RE = re.compile(r"^grw-requeue:(\d+)$")                          # restart-safe per-marker requeue counter, stamped on the marker as a label
# ga-hp4wrx — a marker the GUARD rejected on purpose is never requeued. EVERY refusal comment
# quality-gate-guard.sh writes on a marker (invalid/unsafe field values, branch-content
# coherence, E11 diff cap, base-commit test check, bash-3.2 syntax check) OPENS with this text;
# requeue_error_markers matches on it. The guard-rejected-no-requeue selftest greps the guard
# source for it, so a reworded refusal fails a test instead of silently turning this off.
GUARD_REJECTION_COMMENT_PREFIX = "Gate guard rejected marker:"
GRW_GUARD_REJECTED_LABEL = "grw-guard-rejected"                                     # durable "the author was already told" stamp — keeps the escalation once-per-marker across watchdog restarts
# FIX 6 — requeue a STRANDED dispatching|reviewing MARKER whose reviewer DIED leaving
# NO open running gate-run (wa-ppe5v, 3× in one session 2026-07-07: wa-b7z7c/wa-jpuu6/
# wa-u3ay1). When a reviewer dies mid-review (drain / machine-sleep / quota / crash),
# the dispatcher does not always leave a running gate-run for FIX 1/5 to reap — it died
# DURING dispatch (marker gate-status:dispatching, run never created) OR the run was
# already closed while the marker never advanced — so the marker sits dispatching|
# reviewing FOREVER. FIX 1 only reaps running RUNS, FIX 4 only touches queued/ready/
# claimed MARKERS, FIX 3 only kills active-but-silent reviewers, and stuck_dispatching()
# only fires while the dispatcher is ACTIVELY polling a live run. Meanwhile the Pilot's
# _beadid_has_active_gate_artifact counts dispatching|reviewing as ACTIVE → it DROPS the
# gate:needs-fix source bead as 'already gating' → the bead is orphaned (never re-
# dispatched NOR re-reviewed) until the Mayor re-slings by hand. Recovery = requeue the
# marker (→ gate-status:queued: a fresh dispatcher sweep re-reviews the EXISTING branch,
# no rebuild) + clear the source's leaked gate:reviewing. A live/hung RUN (has_open_run)
# hands off to FIX 1/5 untouched; a per-marker attempt cap escalates to needs-human if
# reviewers keep dying on the same branch. Sustained-confirmed on a resample; fail-safe.
GRW_REAP_STALE_REVIEW_ENABLED = os.environ.get("GRW_REAP_STALE_REVIEW_ENABLED", "1") != "0"
STALE_REVIEW_MARKER_MINUTES = int(os.environ.get("GRW_STALE_REVIEW_MARKER_MINUTES", "15"))  # a marker must sit dispatching|reviewing >this WITH NO open run before requeue — well past a normal spin-up (a run is created within seconds), so an in-flight dispatch is never mistaken for a dead one
STALE_REVIEW_MAX_PER_SWEEP = int(os.environ.get("GRW_STALE_REVIEW_MAX_PER_SWEEP", "5"))
STALE_REVIEW_MAX_ATTEMPTS = int(os.environ.get("GRW_STALE_REVIEW_MAX_ATTEMPTS", "3"))  # after K requeues of the SAME marker (reviewers keep dying on this branch), escalate to needs-human instead of an infinite re-review loop
GRW_STALE_REVIEW_LABEL_RE = re.compile(r"^grw-stale-review:(\d+)$")                 # restart-safe per-marker stale-review requeue counter
# ga-bt12x0: durable anchor for "when did THIS marker's CURRENT gate-status begin"
# — every FIX 4/6 staleness check below used to read `now - updated_at`, but
# EVERY gate-status transition (this watchdog's own set_gate_status_py, its shell
# twin, or a human's raw `bd label add`) is a label-only mutation, and `bd label
# add`/`remove` never bumps updated_at (confirmed empirically: created_at ==
# updated_at survived a label add+remove; only `bd update`/`--set-metadata`
# moved it). So `now - updated_at` silently measured time since the bead's last
# NON-label write, not time since the current status began — a manual
# parked-needs-human -> queued re-queue left updated_at frozen ~190min in the
# past, and the very next sweep read that as ancient and re-parked it within a
# minute, making manual recovery useless (the ga-tyi7k3/wa-campanha-diaria
# incident this bead is filed from). See gate_status_anchor_verdict() below.
GRW_STATUS_ANCHOR_KEY = "grw.gate_status_since"                                     # metadata key, value '<status>@<epoch>'
# FIX 7 — recover a gate-status:deferred marker (ga-y1kk). quality-gate-dispatcher.sh's
# Step 3 (and quality-gate-guard.sh's own Step 5 copy) fail-safes to gate-status:deferred
# when AUTHOR cannot be derived (no gate.submitted_by metadata on the marker, no
# assignee/created_by/owner on the source bead) — and NOTHING else ever re-reads
# gate-status:deferred; only gate-status:queued is swept. Confirmed live: marker
# ga-wisp-5zki27 sat deferred 77+ minutes until a human manually ran
# `bd update --set-metadata gate.submitted_by=...` + relabeled it back to queued —
# exactly the action this FIX now takes automatically. Unlike FIX 2's transient
# gate-status:error, a blind requeue here is unlikely to help — the marker got stuck
# BECAUSE no author field resolved, so a bare retry just dead-ends right back into
# deferred — so this only requeues once the source bead (or the marker itself, via a
# partial manual recovery) actually has a derivable author. If it never grows one
# across DEFERRED_REQUEUE_MAX_ATTEMPTS sweeps, the marker is closed with an explicit
# reason instead of rotting silently — but never on a single sweep's query blip;
# unresolvability must be confirmed sustained across multiple polls first.
GRW_REQUEUE_DEFERRED_ENABLED = os.environ.get("GRW_REQUEUE_DEFERRED_ENABLED", "1") != "0"
DEFERRED_REQUEUE_MINUTES = int(os.environ.get("GRW_DEFERRED_REQUEUE_MINUTES", "8"))    # a marker must sit deferred >this before we even look — gives a human/automation time to write gate.submitted_by first
DEFERRED_REQUEUE_MAX_PER_SWEEP = int(os.environ.get("GRW_DEFERRED_REQUEUE_MAX_PER_SWEEP", "5"))
DEFERRED_REQUEUE_MAX_ATTEMPTS = int(os.environ.get("GRW_DEFERRED_REQUEUE_MAX_ATTEMPTS", "3"))  # after K sweeps with no derivable author found (or K re-defers despite one), stop: close if never resolvable, escalate if it keeps re-deferring anyway
GRW_DEFER_REQUEUE_LABEL_RE = re.compile(r"^grw-defer-requeue:(\d+)$")               # restart-safe per-marker attempt counter — separate budget from FIX 2's grw-requeue: (a marker can pass through error AND deferred across its lifetime)
# FIX 8 — clear a PHANTOM gate:queued/gate:reviewing label on a SOURCE bead: no open
# type:quality-gate-marker references it AT ALL (ga-yzw06). Stronger than FIX 4's
# clear-stale-reviewing, which requires a real QUEUED marker to exist (just contradicted
# by the source's own gate:reviewing). Here there is no marker whatsoever — the label is
# pure phantom, and it strands the bead on BOTH sides: Pilot's ingate filter skips any
# bead carrying a gate:* label (assumes it's already in the gate), and the gate
# dispatcher only drains from markers, sees none, and does nothing. Measured live
# (ga-tje7u): 2 days silent, discovered only because a human happened to ask for a
# status readout. Deliberately label-only — see reap_orphan_gate_labels()'s docstring
# for why story:*/status/assignee are never touched.
GRW_REAP_ORPHAN_GATE_LABEL_ENABLED = os.environ.get("GRW_REAP_ORPHAN_GATE_LABEL_ENABLED", "1") != "0"
ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD = int(os.environ.get("GRW_ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD", "3"))  # consecutive sweeps (>=this many POLL_SEC apart) a (bead,label) pair must be seen unreferenced before FIX 8 clears it — mirrors orphan-sweep.sh's CONFIRM_THRESHOLD hysteresis; a marker gate-done.md JUST created may not yet be visible to this sweep's query (replication lag), so a single miss must never be enough to act. orphan-sweep.sh found its own CONFIRM_THRESHOLD=2 insufficient (ga-kq4jf) and had to add a second signal — FIX 8 has no equivalent second signal available, so it starts one step more conservative at 3.
ORPHAN_GATE_LABEL_MAX_PER_SWEEP = int(os.environ.get("GRW_ORPHAN_GATE_LABEL_MAX_PER_SWEEP", "5"))
# FIX 9 — recover/escalate a permanently-parked gate-status:needs-rebase marker
# (ga-7b19e). Unlike FIX 2's transient gate-status:error, needs-rebase is reached
# ONLY after the gate itself already confirmed a deterministic conflict (dead
# author, or MAX_REBASE_ATTEMPTS exhausted — quality-gate-dispatcher.sh's own
# needs-rebase bounce sites document "a rebase retry fails identically"). A blind
# requeue would therefore just reproduce the IDENTICAL conflict for nothing — so
# this fix NEVER requeues (contrast FIX 2/FIX 7, both safe retries of a plausibly-
# transient state). It only auto-closes the marker when independently proven moot
# (source bead already closed, or the branch already landed/vanished per
# _branch_merged_state), and otherwise ESCALATES once per cooldown window with the
# marker's age — a permanent SILENT park was the actual bug: measured live in the
# gastown rig, 9 markers piled up at needs-rebase, the oldest 10 days, one
# (wa-juety) holding a real Athos-approved bead hostage 5 days with zero signal
# anywhere (not even gate-throughput-stall-watchdog.sh, which deliberately excludes
# needs-rebase from its "active" count by design). pilot-dispatcher.sh's
# _filter_built excludes a needs-rebase-parked bead via TWO INDEPENDENT paths — the
# open marker itself (_beadid_has_open_gate_marker), AND, if mirrored, the source
# bead's own gate:needs-rebase label — so closing the marker alone is not always
# enough; the close path below also best-effort strips that label from the source
# bead (label-only, same FIX 8 scope discipline: never touches story:*/status/
# assignee). Branch deletion/rebuild/re-anchor stays a human/Mayor decision, same
# as the existing dead-author re-anchor doctrine — this fix never pushes/deletes a
# branch; see the FIX 9 selftest's static source guard.
GRW_RECOVER_NEEDS_REBASE_ENABLED = os.environ.get("GRW_RECOVER_NEEDS_REBASE_ENABLED", "1") != "0"
NEEDS_REBASE_AGE_MINUTES = int(os.environ.get("GRW_NEEDS_REBASE_AGE_MINUTES", "15"))    # a marker must sit needs-rebase >this before the FIRST escalation — mirrors FIX2/FIX7's young-skip window (gives an already-in-progress manual fix time to land first). Deliberately short: the measured failure mode is SILENCE OVER DAYS, not noise over minutes — see NEEDS_REBASE_ALERT_COOLDOWN_SEC for the much longer re-escalation spacing.
NEEDS_REBASE_MAX_PER_SWEEP = int(os.environ.get("GRW_NEEDS_REBASE_MAX_PER_SWEEP", "5"))
# ga-buqnjc: on a dead-author genuine conflict the DISPATCHER no longer mails the Mayor — it opens a repair bead for the dog pool
# (label gate-conflict-repair + conflict-repair-of:<marker> + conflict-repair-branch:<branch> + conflict-repair-repo:<path>;
# quality-gate-dispatcher.sh gate_open_conflict_repair_bead). FIX 9 would re-mail the Mayor ~15min later for the very same marker, so
# while a bead OF THAT MARKER is OPEN and younger than this grace it holds its own escalation; an older one means the dog is stuck or
# gone, and FIX 9 escalates exactly as before. Unreadable repair beads never hold it. The bead is found by MARKER id, not by branch name
# (a branch name recurs across repos; conflict_repair_state explains why).
NEEDS_REBASE_REPAIR_GRACE_MINUTES = int(os.environ.get("GRW_NEEDS_REBASE_REPAIR_GRACE_MINUTES", "180"))
CONFLICT_REPAIR_LABEL = "gate-conflict-repair"
NEEDS_REBASE_ALERT_COOLDOWN_SEC = int(os.environ.get("GRW_NEEDS_REBASE_ALERT_COOLDOWN_SEC", "21600"))  # 6h — mirrors gate-merge-survival-sweep.sh's ALERT_COOLDOWN for the same "keep reminding about a stuck condition that needs a human DECISION, not a fix-attempt" shape; a 2h default (WAKE_BACKOFF_MAX_SEC) would re-page too often for a marker whose own text says "Needs re-anchor/rebuild or a Mayor decision" — this is not urgent-minute-by-minute, it is P3-with-a-known-workaround (the Mayor's own framing on wa-juety)
# A repair dog's session title (set by the watchdog's --title-hint, and kept by the
# dog after it self-renames because the dog naturally echoes the branch/condition)
# matched broadly so we also catch dogs spawned before this process started (restart
# amnesia) or pre-fix pile-ups. Over-matching is the SAFE direction (more skips).
REPAIR_DOG_TITLE_RE = re.compile(
    r"gate[- ]orphan|gate[- ]watchdog|\bREPAIR\b|\breparo\b|marker stuck|marcador .*travado|"
    r"head[- ]of[- ]line|branch stale|branch travado|pilot trav|pilot .*jam|supervisor init|"
    r"init[- ]failure|init failure|gate stall|gate heartbeat|zero merges|sem revisores",
    re.IGNORECASE)
DOLT_SIG = re.compile(r"connection reset|bead store closed|unexpected EOF|invalid connection")
# ga-rwpwz8: supervisor.log's own session-reconciler line ("provider-health
# registry unavailable for ...; treating as green") used to match DOLT_SIG too
# — it is benign and EVERY-CYCLE (measured live 2026-09-14: 87/87 "instability"
# matches that day were this line, zero real signals), not a Dolt symptom. Below,
# dolt_instability() also restricts matches to a recent TIME window instead of
# just the last 200KB of bytes, which can span hours and mix a stale incident
# with right-now.
DOLT_INSTABILITY_WINDOW_SEC = int(os.environ.get("GRW_DOLT_INSTABILITY_WINDOW_SEC", "1800"))  # 30min
DOLT_INSTABILITY_MIN_HITS = int(os.environ.get("GRW_DOLT_INSTABILITY_MIN_HITS", "2"))  # mirrors recent_timeouts()'s n_to>=2 "not a blip" bar
# supervisor.log's own line prefix (Go stdlib `log` package default flags), e.g.
# "2026/09/14 13:55:39 beads cache: reconciled ...". A different shape from
# TS_RE below (bracketed) — that one is the dispatcher log's own format, a
# different process/file.
SUP_TS_RE = re.compile(r"^(\d{4}/\d{2}/\d{2} \d{2}:\d{2}:\d{2})")
TS_RE = re.compile(r"\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]")
# "=== Dispatcher sweep complete: branch=<X> verdict=QUEUED (retry N/M, dead author) ==="
# This is ONE of the dispatcher's QUEUED endings — the conflict + dead-author one, which is the
# one the stale-branch repair runbook is written for. quality-gate-dispatcher.sh also ends a sweep with
#   QUEUED (merge-tree proven clean, transient failures repeat, staying in bounded retry — ga-y5c29l)
#   QUEUED (transient rebase race, author <X> live, retry N/M)
# which this pattern does not (and must not) match — see SWEEP_QUEUED_ANY_RE.
SWEEP_QUEUED_RETRY_RE = re.compile(r"Dispatcher sweep complete: branch=(\S+) verdict=QUEUED \(retry")
# Any QUEUED ending. Checked AFTER SWEEP_QUEUED_RETRY_RE, so a line that matches both is the retry kind.
SWEEP_QUEUED_ANY_RE = re.compile(r"Dispatcher sweep complete: branch=(\S+) verdict=QUEUED\b")
SWEEP_COMPLETE_RE = re.compile(r"Dispatcher sweep complete: branch=(\S+) verdict=")
# Lines that prove a branch LEFT the QUEUED-retry loop (ga-clexh7): a gate-run exists for it, so it was
# admitted to review and is no longer what the FIFO keeps re-picking. None of them is a 'sweep complete'
# line: the finalize line is deliberately named 'Gate run complete', not 'Dispatcher sweep complete'
# (ga-eqjo, comment above its emitter in quality-gate-dispatcher.sh), so a branch that goes on to review +
# merge writes no 'sweep complete' line at all after its last QUEUED one — measured 29/09, 10:47 → 11:12.
# Each pattern names ITS branch, and only that branch: a Phase C line for another branch's in-flight run
# says nothing about the one being counted.
HOL_PROGRESS_RES = (
    re.compile(r"Phase C: gate-run \S+ \(branch=([^\s)]+)\)"),
    re.compile(r"Gate PASSED(?: \([^)]*\))?: branch=(\S+)"),      # also 'Gate PASSED (origin=Pilot): branch=…'
    re.compile(r"Gate run complete: gate_run=\S+ branch=(\S+)"),  # emitted for FAIL too — the 1:1 line
)
MARKER_BRANCH_RE = re.compile(r"^branch:(.+)$")  # marker label form: branch:crew/<rig>-<name>/<bead>  (gt-mqkwj)
# supervisor init-failure loop (ga-h3w2y): a rig with no `path` in site.toml makes
# the supervisor cycle "init failure #N" / "validate rigs: rig \"X\": path is
# required" and NOTHING spawns town-wide. The supervisor.log lines carry no
# [timestamp] prefix, so freshness is judged by the recent tail + a config cross-
# check (the config is STILL broken now) to avoid firing on stale post-fix tails.
SUP_INIT_FAIL_RE = re.compile(r"init failure #\d+")
SUP_VALIDATE_RIGS_RE = re.compile(r"validate rigs:\s*(.+?)(?:\s+see:|\s*\(skipping\)|$)")
SUP_INIT_FAIL_MIN = 2          # >=2 'init failure #' lines in the recent tail = active loop
RIG_HEADER_RE = re.compile(r"^\s*\[\[\s*rig\s*\]\]\s*$")
RIG_TABLE_RE = re.compile(r"^\s*\[")
RIG_KV_RE = re.compile(r'^\s*([A-Za-z0-9_]+)\s*=\s*"([^"]*)"')


def sh(args, timeout=20, stdin=None):
    try:
        # ga-30xi3: errors="replace" — a session title truncated mid multi-byte
        # UTF-8 char makes `gc session list`'s table output invalid UTF-8; a
        # strict (default) decode raises UnicodeDecodeError here, which
        # snapshot() renders as the same "(failed)" a genuinely dead command
        # produces — exactly backwards for a diagnostic read after an alarm.
        return subprocess.run(args, input=stdin, capture_output=True, text=True,
                              errors="replace", timeout=timeout)
    except Exception:
        return None


def daemon_deliberately_stopped(label):
    """True when `label` is intentionally down, not broken (ga-4zyex).

    A maintenance stop and a dead daemon look IDENTICAL from the log alone: the
    log just goes silent. On 2026-08-30 Athos stopped the Pilot on purpose
    (`launchctl disable` + dogs suspended in city.toml) to run a bd/Dolt
    upgrade, which cannot tolerate a concurrent writer. This watchdog read the
    silence as "Pilot may be dead", filed a repair bead, and the repair path's
    own suggested action is `launchctl kickstart` — which would have REVERTED
    the maintenance stop. The `disable` held, so nothing broke; but that was
    the OS refusing us, not this code being careful.

    Two independent signals, either one is sufficient:
      1. launchctl print-disabled  -> the operator disabled the job. This is
         the strong one: `disable` persists across bootstraps, which is exactly
         why an operator reaches for it instead of a bare `bootout`.
      2. city.toml carries `suspended = true` inside THAT agent's own
         `[[patches.agent]]` table (matched by its `name = "..."` field) —
         the Gas City-side equivalent for pool agents.

    FAIL-OPEN on purpose: if the probe itself fails (launchctl missing, timeout,
    unreadable config) we return False and let the alarm fire. A watchdog that
    goes quiet because its own check broke is worse than a noisy one — same
    discipline as pilot_stall_verdict's wake-grace.
    """
    r = sh(["launchctl", "print-disabled", "gui/%d" % os.getuid()], timeout=10)
    if r is not None and r.returncode == 0:
        for line in (r.stdout or "").splitlines():
            if label in line and "=> disabled" in line:
                return True
    try:
        with open(os.path.join(CITY, "city.toml")) as f:
            cfg = f.read()
    except Exception:
        return False
    agent = label.rsplit(".", 1)[-1]
    # ga-me98r: cfg.split(...)[0] is everything BEFORE the first [[patches.agent]]
    # marker — [workspace]/[providers]/[imports]/[[rigs]] preamble, never a real
    # agent-patch block — so it must never be scanned as one. And within a real
    # block, `agent in blk` is a bare substring search with no anchor to the
    # block's actual identity: it matched on an unrelated rig's comment that
    # merely contained the word "pilot", paired with a DIFFERENT unrelated rig's
    # `suspended = true` landing in that same oversized preamble chunk — a false
    # positive that silently neutered pilot_jammed() in production (this label's
    # only caller). Require the block's own `name = "..."` field to match instead.
    for blk in cfg.split("[[patches.agent]]")[1:]:
        name_m = re.search(r'^\s*name\s*=\s*"([^"]+)"', blk, re.M)
        if not name_m or name_m.group(1).rsplit(".", 1)[-1] != agent:
            continue
        if re.search(r"^\s*suspended\s*=\s*true", blk, re.M):
            return True
    return False


def quota_verdict():
    """Ground-truth Claude-quota line for the Mayor's wake-up (ga-wjlv9).

    The 2026-06-10 night was lost diagnosing a gate stall as 'quota exhausted'
    without being able to verify it (it was NOT quota — only 22% used). Every
    wake message below tells the Mayor to go fix the INFRA; lead each one with
    the real quota verdict so the Mayor can rule quota in/out FIRST instead of
    chasing the wrong cause. Fail-safe: any error returns an explicit unknown
    line, never blocks the wake."""
    r = sh([QUOTA_CHECK, "--line"], timeout=18)
    if r is not None and r.returncode in (0, 2):
        line = (r.stdout or "").strip().splitlines()
        if line and line[0].startswith("QUOTA:"):
            tag = "🔴" if r.returncode == 2 else "🟢"
            return "%s %s\n   (fonte: claude-quota-check.sh --line — sinal de verdade do transcript, não chute)\n\n" % (tag, line[0])
    return ("QUOTA: (check indisponível — rode `%s` manualmente p/ confirmar antes de assumir cota)\n\n"
            % QUOTA_CHECK)


def log_ts_epoch(line):
    m = TS_RE.search(line)
    if not m:
        return None
    try:
        # dispatcher log is local time (UTC-3); compare via naive local epoch
        return time.mktime(time.strptime(m.group(1), "%Y-%m-%d %H:%M:%S"))
    except Exception:
        return None


_SYSCTL_SEC_RE = re.compile(r" sec = (\d+)")  # leading space anchors the `sec` field, not `usec`'s


def secs_since_avail(now):
    """Seconds the machine has been awake-and-up since it last became available,
    i.e. now - max(boot_epoch, wake_epoch). Ports daemon-presence-watchdog.sh's
    _secs_since_avail (ga-m1o5) so the Pilot-silence stall check gets the same
    sleep/wake grace its heartbeat-WEDGE check already has: while asleep, launchd
    suspends every StartInterval timer (Pilot's included), so a stale pilot log
    proves nothing about Pilot's health until the machine has been up at least as
    long as the stall threshold. Returns None if neither sysctl parses (caller
    must fail OPEN — no grace, not a false 'never stalls' suppression)."""
    latest = 0
    for key in ("kern.boottime", "kern.waketime"):
        r = sh(["sysctl", "-n", key], timeout=5)
        if r is None or r.returncode != 0:
            continue
        m = _SYSCTL_SEC_RE.search(r.stdout or "")
        if m:
            v = int(m.group(1))
            if v > latest:
                latest = v
    return (now - latest) if latest > 0 else None


def recent_timeouts():
    """count of 'Gate FAILED: TIMEOUT' in dispatcher log within TIMEOUT_WINDOW_SEC."""
    try:
        lines = _read_log_last_lines(DISPATCH_LOG, 4000)   # ga-b1iulk: tolerant of non-UTF-8 bytes
    except Exception:
        return 0, None
    now = time.time()
    hits = []
    for l in lines:
        if "Gate FAILED: TIMEOUT" in l:
            e = log_ts_epoch(l)
            if e and now - e < TIMEOUT_WINDOW_SEC:
                hits.append(e)
    return len(hits), (max(hits) if hits else None)


def last_pass_epoch():
    try:
        lines = _read_log_last_lines(DISPATCH_LOG, 4000)   # ga-b1iulk: strict read returned 0 with 13 PASSED in this very window
    except Exception:
        return 0
    for l in reversed(lines):
        # ga-hqrnmu: the shared verdict recognizer, not a `"Gate PASSED:" in l` substring — that one is blind to
        # the Pilot-origin form `Gate PASSED (origin=Pilot): …` (18% of PASS lines), so a recovery the Pilot
        # merged was not seen until the next plain PASS (median 19 min later, max 6.6 h). Defined with FIX 10 below.
        vm = GATE_VERDICT_LINE_RE.match(l)
        if vm and vm.group(1) == "PASSED":
            return log_ts_epoch(l) or 0
    return 0


# ga-iodjh7: the OLD in-flight signal here matched "Verdicts: G/N received (elapsed: Ys)"
# — the SAME historical dispatcher-log format ga-z0xx1/ga-ohz0x already proved dead in the
# sibling pipeline-throughput-heartbeat.py (identical DISPATCH_LOG, zero emitting sites in
# quality-gate-dispatcher.sh). Since that regex never matched here either, stuck_dispatching()
# always fell through to `return False` — the "marker stuck dispatching w/ no reviewers" arm
# of the gate-down check in main() was permanently, silently disabled. The dispatcher's
# current in-flight-poll line is "Phase C: gate-run <id> (branch=<b>) still in flight (G/N
# verdicts, ELAPSEDs/TIMEOUTs) — leaving for a future sweep." (quality-gate-dispatcher.sh:
# ~7671). Unlike the sibling's PHASE_C_INFLIGHT_RE (which only needs ELAPSED/TIMEOUT), this
# detector's "got == 0" check needs the verdict-received count too, so it gets its own
# pattern rather than reusing that one.
# ga-49l8kr: the pattern ENDS at the word boundary after TIMEOUTs, not at `)` — ga-ufskhy appended
# ", anchor=<src>[+Ns]" inside the parens and a `s\)` ending went dead on 07/10 16:43, silently
# disabling this arm a second time. `\b` reads both shapes and does not name the suffix, so the
# next field added to the line cannot break it again; gate-inflight-line-contract.selftest.sh
# renders the producer's real line against this regex.
STUCK_INFLIGHT_RE = re.compile(r"still in flight \((\d+)/\d+ verdicts, (\d+)s/\d+s\b")
# ga-rzd08j: the run id the in-flight line above is FOR. Kept as its own regex (rather
# than folded into STUCK_INFLIGHT_RE) so a future format change to the id/branch prefix
# can never break the got/elapsed match the rest of this detector depends on — this
# capture is purely additive, used only for the delivered-verdict corroboration below.
# "Phase C: gate-run <id> (branch=<b>) still in flight (...)" is the ONLY emission site
# (quality-gate-dispatcher.sh:~10579) and always carries this prefix on the same line.
STUCK_RUN_ID_RE = re.compile(r"gate-run (\S+) \(branch=")
# ga-hqrnmu: the branch of that same in-flight line, so the REPAIR bead can NAME what is stuck
# (all six beads the Mayor had to close by hand cited only ga-rwpwz8 — none said which run).
STUCK_BRANCH_RE = re.compile(r"gate-run \S+ \(branch=([^)\s]+)\)")


# ga-yg3e22c: the templates whose ACTIVE session proves a reviewer is working. Since 29/10 the gate
# serves some runs from the remote node (template gate-reviewer-remote, flag gate-remote-reviewers.on);
# counting only "gate-reviewer" made every remote-served run past DISPATCH_STUCK_SEC look abandoned
# (measured 29/10 02:27: false "marcador dispatching travado" with the remote reviewer alive at 787s/2160s).
# NOT used by reap_frozen_reviewers(): that one measures the silence of a LOCAL tmux pane, which a remote
# reviewer does not have, so leaving the remote out there is the inert side.
ACTIVE_REVIEWER_TEMPLATES = ("gate-reviewer", "gate-reviewer-remote", "gate-reviewer-remote-mini16", "gate-reviewer-remote-mbp")  # + o revisor do mini 16 (ga-o3jae1a) e o do MBP (ga-2wsr0pn)
# ga-fwuo49i: "alive" is the city's canonical LIVE set (= bead_state.LIVE_SESSION_STATES, the two words the Hetzner reaper and the
# occupancy watch read), not the single word `active`.
LIVE_REVIEWER_STATES = frozenset({"active", "awake"})
# ga-fwuo49i: how long the roster read waits for `gc session list --json`. The city's other readers of the SAME call wait 30 s (the
# dispatcher, GATE_SESSION_LIST_TIMEOUT_SECS, which measured 7-10 s) and 40 s (pool-stuck-prompt-alarm), and crew-no-session-alarm
# MEASURED 5-37 s at load 50-80 — so sh()'s default of 20 s could cut a call that was still going to answer.
SESSION_LIST_TIMEOUT_SEC = 45
# ga-7vhjr3m: `gc session list --json` is 45-79 s on the mini today — longer than the 45 s above, and 5+ watchers asked it in parallel (Dolt "connection
# went away" ~1600/h). Both reads below go through the shared single-flight cache instead: fresh ≤ 60 s is served as is; up to 120 s old is served while ONE
# detached refresh runs; older / never published = UNKNOWN (rc≠0, no stdout) → (None, why) from _session_roster(), which every caller already treats as
# "I could not look" (never as "nobody is up"). 120 s: a 60 s window plus the worst 79 s refresh is ~139 s, so now and then the answer is unknown — the safe
# side for the verdicts that act on "no reviewer is alive".
SESSION_LIST_SHIM = os.path.join(CITY, "scripts", "gc-session-list-cached.sh")
SESSION_LIST_ARGV = ["env", "GC_SESSION_CACHE_TTL=60", "GC_SESSION_CACHE_MAX_AGE=120", "bash", SESSION_LIST_SHIM]


def _session_roster():
    """([session-dict, ...], None) when `gc session list --json` answered with a readable list, (None, why) when it did not.

    ga-fwuo49i: three outcomes, never two. `[]` is a MEASUREMENT ("nothing is running"); `None` is "I could not look" and must never
    be read as `[]` — stuck_dispatching_detail() used to (`... if rs else []`) and read a timeout of the call as "no reviewer is
    alive". Unreadable = the call failed or timed out (sh() is None), exited non-zero, printed text that is not JSON, an
    error envelope ({"ok": false, ...}: a list that comes with one is not to be trusted), a body whose `sessions` is not a list, or a
    list with an entry that is not an object (it may be the very session being looked for). Same contract as the dispatcher's
    _gate_variable_session_count and the Hetzner scripts' read_sessions."""
    # vazio → ([], None), a roster that was read and has nobody in it; falhou/ilegível → (None, why), the caller does nothing on it
    rs = sh(SESSION_LIST_ARGV, timeout=SESSION_LIST_TIMEOUT_SEC)
    if rs is None:
        return (None, "gc did not answer within %ds (timeout, or it could not be run)" % SESSION_LIST_TIMEOUT_SEC)
    if rs.returncode != 0:
        return (None, "gc exited with rc=%s" % rs.returncode)
    try:
        d = json.loads(rs.stdout)
    except (ValueError, TypeError):
        return (None, "output is not JSON" if (rs.stdout or "").strip() else "output is empty")
    if isinstance(d, dict) and "ok" in d and d["ok"] is not True:
        return (None, "error envelope (ok=%r)" % (d["ok"],))
    lst = d.get("sessions") if isinstance(d, dict) else None
    if not isinstance(lst, list):
        return (None, "no `sessions` list in the answer")
    if not all(isinstance(x, dict) for x in lst):
        return (None, "an entry of `sessions` is not an object")
    return (lst, None)


def _name_base(name):
    """`rig/x` and `pack.x` → `x`: the engine qualifies a template or an alias with its rig or pack (the Hetzner reaper tolerates both)."""
    return name.rsplit("/", 1)[-1].rsplit(".", 1)[-1]


def _is_reviewer_session(s):
    """True when the roster row `s` is a gate reviewer, local or remote. ga-fwuo49i: by TEMPLATE or by NAME. The template alone is not
    reliable: ga-2hd02v.3.27 found remote reviewers whose session bead is bare — agent_name/session_name/state, no template or alias
    (e.g. ga-axm0ves) — and inferred that the list then comes out without them (no roster row was captured). So a name that IS a
    reviewer template, or starts with `<template>-` (gate-reviewer-adhoc-<hex>, gate-reviewer-remote-adhoc-<hex>), counts too."""
    if not isinstance(s, dict):
        return False
    tpl = s.get("template")
    if isinstance(tpl, str) and _name_base(tpl) in ACTIVE_REVIEWER_TEMPLATES:
        return True
    for k in ("session_name", "name", "alias", "agent_name"):
        v = s.get(k)
        if isinstance(v, str) and v:
            b = _name_base(v)
            if any(b == t or b.startswith(t + "-") for t in ACTIVE_REVIEWER_TEMPLATES):
                return True
    return False


def _active_reviewer_sessions(sessions):
    """Rows that show a reviewer alive for the in-flight run: a local OR remote reviewer (_is_reviewer_session), not closed, whose
    state is in the city's LIVE set. A row with no state, or a state that is not a string, is not alive."""
    return [s for s in sessions
            if _is_reviewer_session(s) and s.get("closed") is not True
            and isinstance(s.get("state"), str) and s["state"].lower() in LIVE_REVIEWER_STATES]


def _reviewer_rows_summary(sessions, limit=6):
    """`name:state[/closed]` of every row that looks like a gate reviewer, alive or not — the line a positive detection writes to the log
    so that the next false alarm can be read off the log instead of off a roster that has moved on. At most `limit` rows."""
    seen = []
    for s in sessions:
        if _is_reviewer_session(s):
            nm = next((s[k] for k in ("session_name", "name", "alias", "agent_name") if isinstance(s.get(k), str) and s[k]), "?")
            seen.append("%s:%s%s" % (nm, s.get("state"), "/closed" if s.get("closed") is True else ""))
    return (", ".join(seen[:limit]) + (" (+%d more)" % (len(seen) - limit) if len(seen) > limit else "")) or "none"


def stuck_dispatching():
    """Bool view of stuck_dispatching_detail() — kept for every caller/selftest that only needs the verdict."""
    return stuck_dispatching_detail()[0]


def stuck_dispatching_detail():
    """(stuck, run_id, branch) — run_id/branch are None when not stuck or not parseable (ga-hqrnmu).

    True only if the dispatcher is ACTIVELY polling a run that is stuck: the most
    recent dispatcher-log line is a Phase C 'still in flight (0/N verdicts, Ys/Ts)' with
    Y past DISPATCH_STUCK_SEC, the log is fresh (dispatcher still polling, not moved on /
    between runs), no gate-reviewer session (local or remote, ga-yg3e22c; by template or by name, ga-fwuo49i) is alive
    in a session list that could be READ, AND the run has no DELIVERED
    verdict recorded yet either. Keying on the LIVE poll (not a marker label) means a
    stranded 'gate-status:dispatching' marker — e.g. left by a killed dispatcher during
    maintenance — does NOT false-fire. A slow-but-working run (reviewers still active) is
    also not flagged here; the consecutive-TIMEOUT signal covers alive-but-not-delivering.

    ga-iodjh7: deliberately NOT porting the sibling's ga-z0xx1 fix of comparing elapsed
    against the run's OWN diff-scaled timeout instead of a fixed constant. That fix targeted
    a different failure — gate_merge_stall() has no corroboration of its own, and its fixed
    REVIEW_FRESH_SEC (2700s) was simply too small for a run legitimately scaled near the
    dispatcher's 50min/3000s cap. Here DISPATCH_STUCK_SEC (720s) is deliberately much
    SHORTER than any run's own timeout (1200-3000s) BY DESIGN — its own comment calls it a
    "marker dispatching >12min w/ no active reviewers = spawn fail" grace period, not a
    stand-in for the full per-run budget — and this function already has independent
    corroboration the sibling lacks (no active gate-reviewer session, below), which already
    protects a legitimately slow-but-active run without needing a wider elapsed threshold.

    ga-rzd08j: "no active gate-reviewer session" alone is NOT proof of a spawn failure — a
    reviewer that JUST delivered its verdict and exited also shows zero active sessions
    here. Measured live 2026-09-27: the watchdog fired 10s after a reviewer's session
    closed post-delivery, 22s before the dispatcher's own Phase C swept up the verdict and
    merged (overall=PASS). Before calling "no active reviewer" abandonment, also check
    whether the run already has a DELIVERED (closed) verdict bead — label gate-run:<id>,
    via the existing _run_verdicts() helper. A closed verdict bead proves a reviewer
    clearly showed up and did the work; Phase C just hasn't harvested it yet, which is
    "waiting", not "stuck". Fail-safe: no run id parsed, or the verdict-bead query itself
    fails, falls through to the pre-existing active-reviewer-only verdict — this check can
    only ever suppress an alarm, never manufacture one the old code wouldn't already give.

    ga-fwuo49i: "no active reviewer" is only claimed off a roster that was READ (_session_roster). When `gc session list` times
    out, exits non-zero or answers something that is not a list, the poll is "unavailable" — logged, no alarm, asked again at
    the next poll — instead of the fail-open the ga-iodjh7 selftest documented ("rs=None → sessions=[] → fires") and invited a later
    bead to revisit. Four alarms on 08/11 fired with a live remote reviewer; the roster of those instants is gone, so the hole that
    did it was not read off the mini. This closes the three the read had (an unreadable list, a reviewer the list spells differently,
    a live state other than `active`), and the log lines say which one it was if it ever happens again. A run that is truly stuck
    while gc stays unreadable still ends in the dispatcher's own per-run TIMEOUT; this arm just does not guess in the meantime."""
    try:
        if time.time() - os.path.getmtime(DISPATCH_LOG) > 120:
            return (False, None, None)  # dispatcher not actively writing → between runs (ENGINE-STALL covers dead)
        lines = _read_log_last_lines(DISPATCH_LOG, 15)      # ga-b1iulk: tolerant of non-UTF-8 bytes
    except Exception:
        return (False, None, None)
    vm = None
    run_id = None
    branch = None
    for l in reversed(lines):
        if "sweep complete" in l:   # the most recent run already concluded → not stuck
            return (False, None, None)
        mm = STUCK_INFLIGHT_RE.search(l)
        if mm:
            vm = mm
            rm = STUCK_RUN_ID_RE.search(l)
            run_id = rm.group(1) if rm else None
            bm = STUCK_BRANCH_RE.search(l)
            branch = bm.group(1) if bm else None
            break
    if not vm:
        return (False, None, None)
    got, elapsed = int(vm.group(1)), int(vm.group(2))
    if not (got == 0 and elapsed > DISPATCH_STUCK_SEC):
        return (False, None, None)
    # corroborate #1: reviewers spawned for this run are NOT active (dead/start-pending)
    # ga-fwuo49i: only a roster that was READ can say nobody is alive. Unreadable → no alarm this poll, said in the log; empty → a finding.
    sessions, why = _session_roster()
    if sessions is None:
        print("[watchdog] stuck-dispatching unavailable (%s): run %s is %ds in with 0 verdicts, but the session list could not be read, "
              "so whether a reviewer is alive is unknown — not alarming this poll, asking again at the next one (every %ds)"
              % (why, run_id or "?", elapsed, POLL_SEC), flush=True)
        return (False, None, None)
    active = _active_reviewer_sessions(sessions)    # ga-yg3e22c: local AND remote reviewers (ga-fwuo49i: by template or by name)
    if active:
        return (False, None, None)
    # corroborate #2 (ga-rzd08j): a reviewer already DELIVERED (closed verdict bead) for
    # THIS run — not a spawn failure, just an un-harvested verdict. Any failure resolving
    # this (no run_id parsed, bd/Dolt unreachable) falls through to the pre-existing
    # "no active reviewer" verdict below — never widens the window this detector closes.
    if run_id:
        try:
            _names, delivered, _total, _last = _run_verdicts(run_id)
        except Exception:
            delivered = -1
        if delivered > 0:
            return (False, None, None)
    print("[watchdog] stuck-dispatching: run %s (branch %s) is %ds in with 0 verdicts and no live reviewer among the %d session(s) read; "
          "reviewer-like rows: %s" % (run_id or "?", branch or "?", elapsed, len(sessions), _reviewer_rows_summary(sessions)), flush=True)
    return (True, run_id, branch)


def gate_infra_throttled():
    """True if the gate dispatcher is ALIVE but currently DEFERRING on INFRA
    (Dolt-CPU hot or quota), i.e. throttled — NOT wedged. A repair dog cannot
    lower Dolt CPU or restore quota, so the gate-repair detectors (gate:down,
    head-of-line, orphan) must NOT fire while this is true — that is the source
    of the futile 'taskless' dogs (ga-htjni follow-up / dog investigation
    2026-06-15). Requires a FRESH log: a dead/wedged dispatcher has a stale log
    → returns False → ENGINE-STALL / gate:down still fire (a real wedge is never
    masked). Reads the most-recent headroom decision: a fresh 'Headroom OK' or
    'sweep complete' seen first means the gate is admitting/progressing → False."""
    try:
        if time.time() - os.path.getmtime(DISPATCH_LOG) > 180:
            return False  # stale log → not actively throttling; let other detectors judge
        lines = _read_log_last_lines(DISPATCH_LOG, 25)      # ga-b1iulk: tolerant of non-UTF-8 bytes
    except Exception:
        return False
    for l in reversed(lines):
        if "Headroom OK" in l or "sweep complete" in l:
            return False  # most recent decision = admitting / concluded → not throttled now
        if "Headroom DEFER" in l and ("dolt-hot" in l or "quota-limited" in l or "cota=LIMITED" in l):
            return True
    return False


HOL_KIND_CONFLICT_RETRY = "conflict-retry"  # 'QUEUED (retry N/M, dead author)' — the repair runbook fits
HOL_KIND_QUEUED_OTHER = "queued-other"      # any other 'verdict=QUEUED' — deliberately NOT repaired
# Third state (ga-mlzqg4 self-audit): "could not read a fresh dispatcher log" is NOT "no head-of-line".
# A None kind means we READ the log and the newest sweep is not a QUEUED; HOL_KIND_UNKNOWN means we
# did not get to read it. Callers must not treat the second as the end of an episode.
HOL_KIND_UNKNOWN = "unknown"


def _hol_progress_branch(line):
    """Branch named by a HOL_PROGRESS_RES line (a gate-run exists for it), else None. PURE."""
    if "branch=" not in line:
        return None
    for rx in HOL_PROGRESS_RES:
        mp = rx.search(line)
        if mp:
            return mp.group(1)
    return None


def _scan_headofline(lines):
    """PURE (no I/O) trailing-run scan of dispatcher-log lines → (kind, branch, count).

    Walks the 'Dispatcher sweep complete' lines newest → oldest and counts the
    consecutive run that names the SAME branch with the SAME kind of QUEUED ending
    as the newest one (HOL_KIND_CONFLICT_RETRY or HOL_KIND_QUEUED_OTHER). The run
    ends at the first sweep that is anything else — a real PASS/FAIL/merge, another
    branch, or the other kind — so the two kinds never inflate each other's count.
    Returns (None, None, 0) when the newest completion is not a QUEUED at all.

    A branch that leaves the loop for review leaves NO sweep-complete line behind (see
    HOL_PROGRESS_RES), so the sweeps alone cannot tell 'still re-picked' from 'admitted, passed
    and merged since' (ga-clexh7: 2 QUEUED sweeps, then review + PASS + merge, then 25 minutes of
    nothing matching — a repair dog was dispatched for the merged branch). A progress line naming
    the SAME branch therefore ends its run: newer than every counted sweep → no run at all;
    between two counted sweeps → the older ones belong to a previous episode. Progress lines for
    OTHER branches are ignored, exactly like the rest of the noise."""
    kind = None
    branch = None
    count = 0
    progressed = set()   # branches with a progress line NEWER than the sweep being read
    for l in reversed(lines):
        pb = _hol_progress_branch(l)
        if pb is not None:
            if kind is not None and pb == branch:
                break    # the run being counted ends here: older same-branch sweeps are a past episode
            if kind is None:
                progressed.add(pb)
            continue
        if "Dispatcher sweep complete:" not in l:
            continue
        mq = SWEEP_QUEUED_RETRY_RE.search(l)
        if mq:
            k, b = HOL_KIND_CONFLICT_RETRY, mq.group(1)
        else:
            ma = SWEEP_QUEUED_ANY_RE.search(l)
            if not ma:
                # most-recent completion is NOT a QUEUED (a real PASS/FAIL/merge
                # happened, or a different terminal verdict) → not stalled right now.
                break
            k, b = HOL_KIND_QUEUED_OTHER, ma.group(1)
        if kind is None:
            if b in progressed:
                break    # newest QUEUED sweep, but that branch went on to review since → no run
            kind, branch = k, b
        if k != kind or b != branch:
            break  # head-of-line moved to a different branch/kind → not a single-branch wedge
        count += 1
    return (kind, branch, count)


# How much of the dispatcher log tail headofline_scan() reads. The old window was the last 400 LINES,
# but the dispatcher writes ~50-95 lines between two sweeps (measured 25/09: 94, 91, 54), so 400 lines
# held only ~4-5 sweeps. 2MB is ~16k lines (~200 sweeps at that spacing) and reads in milliseconds.
HEADOFLINE_TAIL_BYTES = 2 * 1024 * 1024


def _read_log_tail_lines(path, max_bytes):
    """Lines of the last ~max_bytes of `path`, decoded TOLERANTLY (errors='replace').

    Two things the old `open(path).readlines()[-400:]` got wrong on the live log (ga-mlzqg4):
    it decoded strictly, and it read the WHOLE 25MB file before slicing — so ONE byte that is
    not valid UTF-8 anywhere in the file (the dispatcher's own 'FAIL forensics reviewer' lines
    carry reviewer output cut mid-multibyte-character; 11 such lines since 15/09) raised
    UnicodeDecodeError, which the caller's `except Exception` turned into 'no signal'. Reading
    bytes and decoding with errors='replace' makes an odd byte a replacement character instead
    of an outage. A read that seeks into the middle of a line drops that partial first line."""
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        if size > max_bytes:
            f.seek(size - max_bytes)
        data = f.read()
    lines = data.decode("utf-8", errors="replace").splitlines()
    if size > max_bytes and lines:
        lines = lines[1:]
    return lines


# Smallest byte window _read_log_last_lines() starts from, and the bytes-per-line it budgets for. The
# dispatcher log averages ~120 bytes/line (25MB / 208k lines, 25/09) but its 'FAIL forensics' lines run
# to ~2KB, so the window GROWS until it really holds N lines rather than trusting the average.
LAST_LINES_MIN_BYTES = 64 * 1024
LAST_LINES_BYTES_PER_LINE = 256


def _read_log_last_lines(path, n_lines):
    """The last `n_lines` lines of `path` (fewer if the file is shorter), decoded TOLERANTLY.

    Drop-in for `open(path).readlines()[-n_lines:]` at the sites that count LINES (ga-b1iulk): the
    window stays N lines — it is NOT widened to N bytes, and each detector keeps the window it was
    sized for — but the read no longer decodes strictly and no longer reads the whole file to slice
    it. One byte that is not valid UTF-8 ANYWHERE in the 25MB dispatcher log (11 such lines, first
    on 15/09) used to raise UnicodeDecodeError out of readlines(), which each caller's
    `except Exception` turned into its neutral answer: last_pass_epoch() == 0 ('never passed', with
    13 'Gate PASSED' inside the 4000 lines it reads — 769 in the file, 25/09), recent_timeouts() == (0, None), stuck_dispatching()/gate_infra_throttled()
    == False.

    Built on _read_log_tail_lines(), which drops the partial first line of a tail read; the byte
    window is grown x4 until it yields >= n_lines whole lines or covers the whole file. Lines come
    back WITHOUT their trailing newline (readlines() kept it), so a caller that re-joins them must
    supply the separator. A missing/unreadable file still raises OSError — callers keep their
    existing `except Exception`, which is now reached only for a real I/O failure, not for an odd byte."""
    if n_lines <= 0:
        return []
    size = os.path.getsize(path)
    budget = max(LAST_LINES_MIN_BYTES, n_lines * LAST_LINES_BYTES_PER_LINE)
    while True:
        lines = _read_log_tail_lines(path, budget)
        if len(lines) >= n_lines or budget >= size:
            return lines[-n_lines:]
        budget *= 4


def headofline_scan():
    """Read the dispatcher log and return _scan_headofline()'s (kind, branch, count).

    Requires a fresh log (dispatcher actively sweeping) — a stale log is dead-
    engine territory, covered by the health-monitor's ENGINE-STALL. An unreadable
    or stale log yields (HOL_KIND_UNKNOWN, None, 0): no verdict either way, and
    distinct from (None, None, 0), which means the log WAS read and shows no run."""
    try:
        if time.time() - os.path.getmtime(DISPATCH_LOG) > HEADOFLINE_LOG_FRESH_SEC:
            return (HOL_KIND_UNKNOWN, None, 0)
        lines = _read_log_tail_lines(DISPATCH_LOG, HEADOFLINE_TAIL_BYTES)
    except Exception:
        return (HOL_KIND_UNKNOWN, None, 0)
    return _scan_headofline(lines)


def headofline_stall():
    """Detect the stale-branch FIFO head-of-line block (ga-hl0gq) — the REPAIR signal.

    The dispatcher picks the head of its queue every sweep (the oldest marker until ga-q8tj7p, the first by
    priority > feature > age since); if that branch is
    stale vs origin/main and its auto-rebase conflicts with a dead/empty author,
    the marker is re-queued gate-status:queued and the SAME branch is re-picked
    next sweep — the queue behind it never drains (zero merges). The dispatcher
    keeps logging (no ENGINE-STALL) and no run reaches verdicts (no TIMEOUT, no
    'Verdicts 0/N' poll line), so recent_timeouts()/stuck_dispatching() are blind.

    Signature: the trailing run of 'sweep complete' lines names the SAME branch with
    'verdict=QUEUED (retry'. Returns (branch, count) when count >= HEADOFLINE_MIN_SWEEPS,
    else (None, 0). Only this kind gets a repair dog: its runbook (re-anchor / supersede
    a conflicting stale branch) is about a branch that does NOT merge cleanly."""
    kind, branch, count = headofline_scan()
    if kind == HOL_KIND_CONFLICT_RETRY and count >= HEADOFLINE_MIN_SWEEPS:
        return (branch, count)
    return (None, 0)


# What the marker list says about a head-of-line branch (ga-clexh7). THREE states, never two:
# 'could not read the list' is not 'read it and the branch is not queued'.
HOL_QUEUE_QUEUED = "queued"        # an open gate-status:queued marker names the branch
HOL_QUEUE_NOT_QUEUED = "not-queued"  # the list WAS read and no open queued marker names the branch
HOL_QUEUE_UNKNOWN = "unknown"      # the list could not be read


def _hol_queue_state(rows, branch):
    """PURE: classify `branch` against _queued_markers_read()'s rows (None = unreadable)."""
    if rows is None:
        return HOL_QUEUE_UNKNOWN
    return HOL_QUEUE_QUEUED if any(r[1] == branch for r in rows) else HOL_QUEUE_NOT_QUEUED


def hol_branch_queue_state(branch):
    """Live check of the ARTIFACT behind a head-of-line signal: is the branch still an open
    gate-status:queued marker? The signal itself is read from a log, and a log run can outlive the
    condition it saw (ga-clexh7: the branch was reviewed, PASSED and merged while its two QUEUED
    sweeps were still the newest lines naming it)."""
    return _hol_queue_state(_queued_markers_read(), branch)


def hol_repair_verdict(queue_state):
    """PURE: 'repair' or 'skip:not-queued' for a head-of-line signal, given hol_branch_queue_state().

    Only a READ that shows the branch is no longer queued suppresses the repair dog — the re-anchor
    runbook is for a branch the FIFO keeps re-picking from gate-status:queued, and this one is not (its
    marker is closed or in another gate-status; whatever else is wrong with it is another detector's).
    An unreadable list suppresses nothing: this is the detector for a stuck gate, and going quiet
    because its own read failed would hide a real wedge behind an unrelated bd/Dolt hiccup."""
    return "skip:not-queued" if queue_state == HOL_QUEUE_NOT_QUEUED else "repair"


def headofline_nonrepair():
    """The OTHER QUEUED endings (ga-mlzqg4) — an OBSERVATION signal, never a repair trigger.

    Until this existed, headofline_stall() returned (None, 0) for these on the very first
    line, by construction: measured 25/09, 09:44-11:06, 28-30 sweeps on ONE branch, every
    one ending 'verdict=QUEUED (merge-tree proven clean, transient failures repeat, staying
    in bounded retry — ga-y5c29l)', which SWEEP_QUEUED_RETRY_RE cannot match.

    Not repaired on purpose. For the proven-clean ending the stale-branch runbook's premise
    ('auto-rebase conflicts') is false — merge-tree already proved the branch merges with
    zero conflicts, so the failure is operational (disk / worktree / push race) and a dog
    re-anchoring or force-pushing that branch would be acting on the wrong diagnosis.
    The live-author ending is bounded by the dispatcher's own attempt cap and the author
    is around to act. This watchdog therefore only LOGS the episode (see main()); paging
    the Mayor about a repeating head-of-line belongs to gate-throughput-stall-watchdog.sh
    (ga-a6etc2) — two watchdogs alarming on one episode would be a duplicate.

    Returns (branch, count) when count >= HEADOFLINE_NONREPAIR_MIN_SWEEPS, else (None, 0)."""
    return _nonrepair_signal(*headofline_scan())


def _nonrepair_signal(kind, branch, count):
    """PURE threshold decision behind headofline_nonrepair(); main() feeds it one scan so it
    can also tell 'no run' (kind None) from 'could not read' (HOL_KIND_UNKNOWN)."""
    if kind == HOL_KIND_QUEUED_OTHER and count >= HEADOFLINE_NONREPAIR_MIN_SWEEPS:
        return (branch, count)
    return (None, 0)


def _iso_epoch(s):
    """Parse a bd ISO-8601 UTC timestamp ('2026-06-12T23:09:12Z') to a true Unix
    epoch, comparable with log_ts_epoch() (which returns the true epoch of a
    LOCAL dispatcher-log timestamp). Both are absolute Unix epochs, so they
    compare directly across the timezone difference. Returns None on failure."""
    if not s:
        return None
    try:
        dt = datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ")
        return dt.replace(tzinfo=datetime.timezone.utc).timestamp()
    except Exception:
        return None


def _last_active_epoch(s):
    """Parse a `gc session list --json` last_active to a true Unix epoch. Unlike bd's
    UTC-'Z' timestamps (handled by _iso_epoch), session last_active carries a tz OFFSET
    ('2026-07-02T16:06:29-03:00') — fromisoformat handles both. Returns None on
    empty/unparseable (fail-safe: a session we cannot age is NEVER treated as frozen)."""
    if not s:
        return None
    try:
        t = s.strip()
        if t.endswith("Z"):
            t = t[:-1] + "+00:00"
        dt = datetime.datetime.fromisoformat(t)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt.timestamp()
    except Exception:
        return None


def frozen_reviewer_verdict(state, silence_sec, threshold_sec):
    """PURE decision (no I/O, set -e safe, unit-tested) for FIX 3. 'kill' iff the
    reviewer session is state=active AND has been silent (no last_active refresh) for
    >= threshold; else 'keep'. Fail-safe toward KEEP: a non-active state (the hung-run
    reaper / dispatcher own it), or a None/negative silence (unparseable/future
    last_active) never kills."""
    if str(state or "").lower() != "active":
        return "keep"
    if silence_sec is None or silence_sec < 0:
        return "keep"
    return "kill" if silence_sec >= threshold_sec else "keep"


def scaled_frozen_kill_secs(verdict_timeout_minutes, base_secs=None, max_secs=None, fraction=None):
    """PURE decision (no I/O, unit-tested) — ga-krfgc: the diff-size-aware sibling
    of FROZEN_KILL_SECS. Scales the frozen-reviewer silence tolerance to `fraction`
    (default FROZEN_KILL_SCALE_FRACTION) of the run's OWN diff-scaled
    verdict_timeout_minutes (ga-ltr3c), floored at `base_secs` (default
    FROZEN_KILL_SECS — so a run at the dispatcher's base 22min timeout is
    UNCHANGED from today, zero regression for the common/default-diff case) and
    capped at `max_secs` (default FROZEN_KILL_MAX_SECS — so this remains a FAST
    backstop, never as patient as the dispatcher's own outer timeout even for a
    maximally-scaled 50min-budget run).

    Fail-safe: None/non-numeric/non-positive verdict_timeout_minutes returns
    `base_secs` unchanged — an unresolvable run/verdict-timeout never makes the
    watchdog MORE aggressive than today, and never disables it either (mirrors
    this file's pervasive fail-safe-toward-the-safe-default ethos, e.g.
    frozen_reviewer_verdict's own handling of unparseable silence)."""
    base = FROZEN_KILL_SECS if base_secs is None else base_secs
    cap = FROZEN_KILL_MAX_SECS if max_secs is None else max_secs
    frac = FROZEN_KILL_SCALE_FRACTION if fraction is None else fraction
    try:
        vtm = float(verdict_timeout_minutes)
    except (TypeError, ValueError):
        return base
    if vtm <= 0:
        return base
    scaled = vtm * 60.0 * frac
    eff = max(base, min(cap, scaled))
    return int(eff)


def frozen_reviewer_run_verdict(pending_names, killed_identities):
    """PURE decision (no I/O, unit-tested) for FIX 3's post-kill run/marker recovery
    (ga-pp5vh): given a gate-run's set of PENDING (not-yet-delivered) reviewer names
    and the just-killed session's set of identifier strings (session_name/name/alias/
    agent_name/id — the same key set _session_index uses), decide whether this run
    should be superseded + its marker requeued right now, or left for FIX 1/timeout.
      'supersede'          — the killed session was pending AND the ONLY pending
                             reviewer on this run — nobody else can ever land a
                             verdict, so the run is provably stuck.
      'skip:not-pending'   — the killed session had already delivered its verdict (or
                             was never assigned to this run) — nothing to recover here.
      'skip:other-pending' — another reviewer is still pending on this run → it may
                             still finish; killing ONE dead reviewer must never
                             terminate a run others are still actively working.
      'skip:query-failed'  — pending_names is None (the verdict query failed) →
                             fail-safe, never supersede blind."""
    if pending_names is None:
        return "skip:query-failed"
    if not (pending_names & killed_identities):
        return "skip:not-pending"
    if len(pending_names) > 1:
        return "skip:other-pending"
    return "supersede"


def _queued_markers_read():
    """[(id, branch, created_epoch, labels), ...] for every OPEN gate-status:queued marker (labels: a tuple of the
    marker's label strings), or None when the marker list could NOT be read (bd failed, timed out, or returned something that is not JSON). [] means the read
    succeeded and no open marker is queued — a different fact from None, which says nothing about the queue (ga-clexh7).
    --all is required to surface the normally-hidden gate-marker type, but it also lifts bd's default closed-issue
    hiding — so a marker closed via the ad-hoc withdrawal path (e.g. "WITHDRAWN as duplicate") that kept its
    gate-status:queued label would otherwise be indistinguishable from a genuinely stuck open one. Filtered at both the
    query (--status) and parse (status check) layers, since a future query refactor could silently drop the CLI flag
    (ga-huke4)."""
    # --include-infra é OBRIGATÓRIO (Mayor, 07/08): o bd 1.1.0 classifica bead
    # `--ephemeral` como INFRA e o OMITE de `bd list` por padrão. Markers de gate
    # nasciam ephemeral, então ESTE watchdog — cujo trabalho é justamente detectar
    # gate parado — ficava cego exatamente aos beads que vigia. Medido: enquanto o
    # gate passou 2h sem revisar nada, este vigia não alarmou uma vez, porque para
    # ele não havia marker nenhum parado. Um vigia cego não fica quieto: ele diz
    # que está tudo bem. Era o oposto do fail-safe que o docstring acima promete.
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", "--all", "--limit", "0", "--include-infra",
            "--status", "open,in_progress",  # ga-h199q
            "-l", "type:quality-gate-marker", "-l", "gate-status:queued", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return None
    try:
        rows = json.loads(r.stdout)
    except Exception:
        return None
    if rows is not None and not isinstance(rows, list):
        return None   # a shape we do not know how to read is 'could not read', not 'none queued'
    out = []
    for row in rows or []:
        if row.get("status") not in ("open", "in_progress"):
            continue  # stale label on a closed/withdrawn marker (ga-huke4)
        branch = None
        for lb in (row.get("labels") or []):
            m = MARKER_BRANCH_RE.match(lb)
            if m:
                branch = m.group(1)
                break
        out.append((row.get("id"), branch, _iso_epoch(row.get("created_at")), tuple(row.get("labels") or ())))
    return out


# ---- ga-dtecvq: orphan proof keyed on the dispatcher's PUBLISHED queue order --------------------------------
# quality-gate-dispatcher.sh publishes, for every sweep that computes an order, what it computed
# (packs/town-deltas/assets/gate-queue-order-publish.lib.sh):
#   {"v":1,"pubs":[{"at":<epoch>,"order":[{"id":..,"class":..},..],"set_aside":[<id>,..]}, ..]}     oldest first
# `order` is the queue as ordered (priority > feature > age since ga-q8tj7p); `set_aside` is what the selection excluded
# (retry cooldown). A queued marker in NEITHER, sweep after sweep, is not "low priority" — the dispatcher never saw it.
# That is a fact about the dispatcher's INPUT, so it holds whatever the order is, and it is the only thing proven here:
# a marker that IS in the order and keeps losing to newer ones is a priority outcome, never an orphan.
_ORPHAN_NOTED = {}            # reason -> last time its "cannot prove" note was printed
_ORPHAN_EVIDENCE = {}         # marker id -> why the last detection called it an orphan (read by main()'s log line)
_ORPHAN_QSINCE = {}           # marker id -> the poll that first listed it queued; kept only while EVERY poll since has listed it (_orphan_track)
_ORPHAN_WATCH = {"since": None, "last": None}   # the first and the newest poll of the current unbroken watch of the queued list


def _orphan_note(reason, msg, now=None):
    """Print a 'the proof is unavailable' note, at most once per ORPHAN_NOTE_EVERY_SEC per reason. A detector
    that goes quiet because it CANNOT decide must say so — silence would read as 'no orphan' (ga-b1iulk)."""
    now = time.time() if now is None else now
    if now - _ORPHAN_NOTED.get(reason, 0) >= ORPHAN_NOTE_EVERY_SEC:
        print("[watchdog] orphan-proof unavailable (%s): %s" % (reason, msg), flush=True)
        _ORPHAN_NOTED[reason] = now


def _published_sweep(p):
    """One publication as {"at", "ids", "n_order", "n_aside"}, or None when it is not the documented shape. `ids` is
    every marker the dispatcher SAW that sweep (ordered or set aside)."""
    if not isinstance(p, dict):
        return None
    at, order, aside = p.get("at"), p.get("order"), p.get("set_aside")
    if isinstance(at, bool) or not isinstance(at, (int, float)) or not (0 < at < 1e11):   # NaN/inf fail the chain
        return None
    if not isinstance(order, list) or not isinstance(aside, list):
        return None
    ids = set()
    for e in order:
        if not isinstance(e, dict) or not isinstance(e.get("id"), str) or not e["id"]:
            return None
        ids.add(e["id"])
    for i in aside:
        if not isinstance(i, str) or not i:
            return None
        ids.add(i)
    return {"at": float(at), "ids": frozenset(ids), "n_order": len(order), "n_aside": len(aside)}


def _read_published_orders(path=None):
    """(pubs, why): the dispatcher's published sweeps, oldest first, or (None, why) when the file cannot be read
    AS the documented format. Missing, unreadable, not JSON, a different version or a malformed publication are all
    None — a file that cannot be understood says nothing about the queue, and None must never read as 'no marker
    was seen' (an empty `pubs` list is a different fact: a readable file with no sweep in it)."""
    path = path or ORPHAN_ORDER_FILE
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except FileNotFoundError:
        return (None, "no queue-order file at %s — the dispatcher has not published one" % path)
    except OSError as e:
        return (None, "cannot read %s: %r" % (path, e))
    try:
        doc = json.loads(raw.decode("utf-8"))
    except ValueError:                                       # includes UnicodeDecodeError
        return (None, "%s is not valid JSON" % path)
    if not isinstance(doc, dict) or doc.get("v") != 1 or not isinstance(doc.get("pubs"), list):
        return (None, "%s is not a version-1 queue-order document" % path)
    pubs = []
    for i, p in enumerate(doc["pubs"]):
        s = _published_sweep(p)
        if s is None:
            return (None, "publication #%d in %s is malformed" % (i, path))
        pubs.append(s)
    return (pubs, "")


def _orphan_track(rows, now):
    """Record this poll of the queued-marker list (None: unreadable). A marker's `since` is the first poll of an unbroken run
    of polls that listed it queued: one poll that did not ends its run; an unreadable list, or a pause longer than
    ORPHAN_WATCH_GAP_SEC, ends every run and the watch itself — nothing is known about a queue nobody looked at. bd cannot
    give this continuity: a re-queue is a label write, and bd's modification time does not move on one."""
    w = _ORPHAN_WATCH
    if rows is None or (w["last"] is not None and now - w["last"] > ORPHAN_WATCH_GAP_SEC):
        _ORPHAN_QSINCE.clear()
        w["since"] = w["last"] = None
    if rows is None:
        return
    kept = dict((r[0], _ORPHAN_QSINCE.get(r[0], now)) for r in rows)    # listed before in this run: keep its first poll; not listed now: dropped
    _ORPHAN_QSINCE.clear()
    _ORPHAN_QSINCE.update(kept)
    w["since"] = w["since"] or now
    w["last"] = now


def _orphan_candidates(markers, now, min_age):
    """[(id, branch, created_epoch)] for the queued markers old enough to be worth a proof."""
    return [(m[0], m[1], m[2]) for m in markers if m[0] and m[1] and m[2] and now - m[2] >= min_age]


def _orphan_verdict(markers, pubs, why, now, since, watch0, sweeps=None, min_age=None, fresh_sec=None, margin=None):
    """Decide whether a queued marker is INVISIBLE to the dispatcher. Returns (orphan, reason, detail): orphan is
    (id, branch, age_sec) or None; reason is a short code (the caller notes only the 'cannot prove' ones); detail is the
    evidence for 'orphan' and the explanation for a 'cannot prove'. `since` (marker id -> first poll of its unbroken run
    of polls that listed it queued) and `watch0` (first poll of the unbroken watch) come from _orphan_track.

    A marker is an orphan only when ALL hold:
      - it is queued and old enough (min_age): a younger one has not had a sweep to be seen in;
      - the published order is readable, holds >= `sweeps` publications with strictly increasing times, the newest no
        further ahead of now than `margin` (skew between two processes is tolerated, a clock stepped back is not) and
        fresh (else the file describes a dispatcher that is not publishing, and 'absent from it' means nothing);
      - this watchdog has polled the queue without a break since `margin` before the oldest of those publications (else
        it cannot tell a marker queued all along from one that came back inside the window), and listed the marker
        queued at every poll since (a marker first seen later was perhaps re-queued in the window, so it was not there to be seen);
      - it is in NONE of those publications, ordered or set aside.
    Every other case is a non-verdict; those where the proof itself is unavailable carry a reason other than 'no-orphan'."""
    sweeps = ORPHAN_ORDER_SWEEPS if sweeps is None else sweeps
    min_age = ORPHAN_MIN_AGE_SEC if min_age is None else min_age
    fresh_sec = ORPHAN_DRAIN_FRESH_SEC if fresh_sec is None else fresh_sec
    margin = ORPHAN_ORDER_MARGIN_SEC if margin is None else margin
    cands = _orphan_candidates(markers, now, min_age)
    if not cands:
        return (None, "no-candidate", "")
    if pubs is None:
        return (None, "order-unreadable", why)
    if len(pubs) < sweeps:
        return (None, "short-history", "%d publication(s) on file, %d consecutive sweeps needed" % (len(pubs), sweeps))
    win = pubs[-sweeps:]
    ats = [p["at"] for p in win]
    if any(b <= a for a, b in zip(ats, ats[1:])) or ats[-1] > now + margin:
        return (None, "clock", "the last %d publication times are not strictly increasing, or the newest is more than %ds ahead of now" % (sweeps, margin))
    if now - ats[-1] > fresh_sec:
        return (None, "stale", "the newest publication is %dmin old (limit %dmin)" % ((now - ats[-1]) // 60, fresh_sec // 60))
    fmt = lambda t: time.strftime("%m-%d %H:%M:%S", time.localtime(t))
    if watch0 is None or watch0 + margin > ats[0]:
        return (None, "unwatched", "this watchdog's polls of the queue began %s, after the window began (%s)" % ("never" if watch0 is None else fmt(watch0), fmt(ats[0])))
    found = []
    for (mid, branch, created) in cands:
        seen = since.get(mid)
        if seen is None or seen + margin > ats[0]:
            continue                                         # first seen queued inside the window (or never): perhaps re-queued in it
        if any(mid in p["ids"] for p in win):
            continue                                         # the dispatcher saw it: its place in the order is a priority outcome
        found.append((created, mid, branch, seen))
    if not found:
        return (None, "no-orphan", "")
    found.sort()
    created, mid, branch, seen = found[0]
    detail = ("absent from the dispatcher's published queue order (ordered or set aside) in each of its last %d sweeps "
              "(%s .. %s; they ordered %s marker(s) and set aside %s) although it has been queued and watched since %s "
              "(age %dmin) — the dispatcher never saw it, whatever its priority%s"
              % (sweeps, fmt(ats[0]), fmt(ats[-1]), "/".join(str(p["n_order"]) for p in win),
                 "/".join(str(p["n_aside"]) for p in win), fmt(seen), (now - created) // 60,
                 "" if len(found) == 1 else "; %d more queued marker(s) are invisible the same way" % (len(found) - 1)))
    return ((mid, branch, int(now - created)), "orphan", detail)


_ORPHAN_NOTES = {
    "order-unreadable": "the dispatcher's published queue order cannot be read",
    "short-history": "too few published sweeps to prove a marker invisible",
    "clock": "the published sweep times cannot be trusted",
    "stale": "the dispatcher is not publishing its queue order",
    "unwatched": "the queue has not been watched since before those sweeps (this watchdog just started, or a poll failed or was skipped for minutes)",
}


def orphaned_queued_marker():
    """Detect a gate-status:queued marker the dispatcher provably never SAW (gt-mqkwj; proof rebuilt on the published
    order in ga-dtecvq — see _orphan_verdict). Returns (marker_id, branch, age_sec), else (None, None, 0). The evidence for
    a hit is left in _ORPHAN_EVIDENCE[marker_id]. Three states, never two: a marker the dispatcher saw is no orphan, a
    marker it provably did not see is, and everything the proof cannot establish (the order file missing, unreadable,
    stale, too short or clock-stepped; this watchdog not having polled the queue since before the window; the
    queued-marker list itself unreadable) is 'cannot prove' — said at most once an hour per reason, never 'orphan'. A
    candidate first seen queued inside the window is not 'cannot prove' and is not said: it may just have been
    re-queued, so it is not judged yet, and a later window will."""
    now = time.time()
    rows = _queued_markers_read()
    _orphan_track(rows, now)         # every poll, whatever the rest can prove: the unbroken watch is built here, before any early return
    if rows is None:
        _orphan_note("queue-unreadable", "cannot read the queued-marker list (bd) — nothing can be proven about it", now)
        return (None, None, 0)
    if not _orphan_candidates(rows, now, ORPHAN_MIN_AGE_SEC):
        return (None, None, 0)       # nothing queued long enough to need a proof: the order file is not even read
    pubs, why = _read_published_orders()
    orphan, reason, detail = _orphan_verdict(rows, pubs, why, now, _ORPHAN_QSINCE, _ORPHAN_WATCH["since"])
    if reason in _ORPHAN_NOTES:
        _orphan_note(reason, "%s — %s" % (_ORPHAN_NOTES[reason], detail), now)
    if orphan is None:
        return (None, None, 0)
    _ORPHAN_EVIDENCE.clear()
    _ORPHAN_EVIDENCE[orphan[0]] = detail
    return orphan


def _sup_log_ts_epoch(line):
    """Epoch for a supervisor.log line's own leading timestamp, or None if the
    line doesn't start with one (many lines in this log are printed raw, without
    the Go `log` package's date/time prefix — see SUP_TS_RE)."""
    m = SUP_TS_RE.match(line)
    if not m:
        return None
    try:
        return time.mktime(time.strptime(m.group(1), "%Y/%m/%d %H:%M:%S"))
    except Exception:
        return None


def dolt_instability():
    """count of REAL Dolt-instability signature lines in the tail of the
    supervisor log, restricted to the last DOLT_INSTABILITY_WINDOW_SEC (ga-rwpwz8:
    a raw byte-tail alone can span hours, mixing a stale incident with right now).
    A line without its own parseable timestamp (this log interleaves timestamped
    and raw lines) is bounded by the NEXT timestamp seen AFTER it in the file, or
    "now" if none follows — never by the last one seen before it. Bounding
    forward instead of backward is what keeps this fail-open the way the
    docstring promises: an untimestamped line's true time is unknown, so we
    judge it by the most-recent reading consistent with the log, and only treat
    it as stale when even that generous reading is still outside the window.
    (gate feedback on this function's first cut, ga-rwpwz8: bounding backward
    let one old timestamp 'poison' every untimestamped line after it — including
    a genuinely current one during a live outage, where fresh Dolt-dependent
    timestamped lines are exactly what stops appearing — silently
    under-counting real signal. Same error-vs-empty collapse this function
    exists to eliminate, just inverted.)"""
    try:
        # ga-b1iulk: was a TEXT-mode seek to an arbitrary byte offset + strict read — either an odd
        # byte in the 200KB tail or a seek landing mid-character raised UnicodeDecodeError, which the
        # except below turned into 0 = "no Dolt instability". Bytes + errors='replace' cannot raise.
        tail_lines = _read_log_tail_lines(SUPERVISOR_LOG, 200000)
    except Exception:
        return 0
    cutoff = time.time() - DOLT_INSTABILITY_WINDOW_SEC
    hits = 0
    next_ts = time.time()  # nothing later seen yet → bound trailing lines by "now"
    for line in reversed(tail_lines):
        ts = _sup_log_ts_epoch(line)
        if ts is not None:
            next_ts = ts
        effective_ts = ts if ts is not None else next_ts
        if effective_ts < cutoff:
            continue
        if DOLT_SIG.search(line):
            hits += 1
    return hits


def _rig_paths_invalid():
    """Return a short description of site.toml rig-path problems, or "" if valid.

    Self-contained zero-dependency parse (no tomllib) so this works on the
    plist's /usr/bin/python3. Mirrors the engine's `ValidateRigs` ("path is
    required") plus a path-exists check. Used to cross-check the supervisor
    init-failure tail: we only treat the loop as actionable while the config is
    STILL broken — when the Mayor restores the path, this returns "" and the
    signal clears (recovery)."""
    rigs = []
    cur = None
    try:
        with open(SITE_TOML, errors="replace") as f:
            for line in f:
                if RIG_HEADER_RE.match(line):
                    if cur is not None:
                        rigs.append(cur)
                    cur = {"name": None, "path": None, "has_path": False}
                    continue
                if RIG_TABLE_RE.match(line):
                    if cur is not None:
                        rigs.append(cur)
                    cur = None
                    continue
                if cur is None:
                    continue
                m = RIG_KV_RE.match(line)
                if m:
                    if m.group(1) == "name":
                        cur["name"] = m.group(2)
                    elif m.group(1) == "path":
                        cur["path"] = m.group(2)
                        cur["has_path"] = True
        if cur is not None:
            rigs.append(cur)
    except Exception:
        return ""  # unreadable config → don't fire (avoid false positive)
    probs = []
    for r in rigs:
        name = r.get("name") or "(unnamed)"
        p = r.get("path")
        if not r.get("has_path") or not p:
            probs.append("%s: sem path" % name)
        elif not os.path.isdir(p):
            probs.append("%s: path inexistente (%s)" % (name, p))
    return "; ".join(probs)


def supervisor_init_failure():
    """Detect the ga-h3w2y spawn-outage: the supervisor cycling on init-failure
    because a rig lacks a `path` in site.toml. Returns (reason, detail) when the
    recent supervisor.log tail shows the loop AND the config is STILL invalid
    now; else (None, ""). The config cross-check is what keeps a stale post-fix
    tail (or a non-config init failure already handled elsewhere) from firing."""
    try:
        with open(SUPERVISOR_LOG, errors="replace") as f:
            f.seek(0, os.SEEK_END)
            size = f.tell()
            f.seek(max(0, size - 200000))
            lines = f.read().splitlines()[-400:]
    except Exception:
        return (None, "")
    fails = sum(1 for l in lines if SUP_INIT_FAIL_RE.search(l))
    if fails < SUP_INIT_FAIL_MIN:
        return (None, "")
    invalid = _rig_paths_invalid()
    if not invalid:
        return (None, "")  # loop in tail but config valid now → resolved / not config
    verr = ""
    for l in reversed(lines):
        m = SUP_VALIDATE_RIGS_RE.search(l)
        if m:
            verr = m.group(1).strip()
            break
    return ("supervisor init-failure loop (%s)" % (verr or "validate rigs"), invalid)


def mayor_session():
    # ga-7vhjr3m: the same cached, three-state read as the roster (one parse, one contract). vazio (a roster with no Mayor in it) → None, the
    # fallback cannot wake anybody; falhou/ilegível (roster None: unknown / unreadable) → None as well — this function never claimed more.
    roster, _why = _session_roster()
    if roster is None:
        return None
    for s in roster:
        if s.get("template") == "gastown.mayor":
            return s.get("id")
    return None


def pilot_stall_verdict(silence_sec, avail_age_sec, threshold_sec, wake_grace=True):
    """PURE decision (no I/O, unit-tested) for the pilot-log-silence half of
    pilot_jammed(). True iff the pilot log has been silent >= threshold_sec AND
    that silence is NOT fully explained by the machine having just woken/booted.
    A wake/boot less than threshold_sec ago (avail_age_sec < threshold_sec) means
    the log could not possibly have advanced yet regardless of Pilot's health —
    suppress (False). avail_age_sec is None (neither sysctl parsed) fails OPEN:
    no grace, judge on silence alone — same fail-safe direction as the other
    *_verdict helpers in this file, just inverted (missing data must never mask
    a real stall)."""
    if silence_sec is None or silence_sec <= threshold_sec:
        return False
    if wake_grace and avail_age_sec is not None and avail_age_sec < threshold_sec:
        return False
    return True


def pilot_jammed():
    """(jammed, reason). Detects the Pilot failing to dispatch — the gap that left a
    jam undetected for ~8h on 2026-06-08. Two modes:
      (a) sweep-abort: 2+ 'aborting dispatch' / 'gc sling failed' lines in the pilot log
          within PILOT_JAM_WINDOW (one bad bead — e.g. accented title — jams every sweep).
      (b) stall: pilot log silent > PILOT_STALL_SEC (Pilot dead / not sweeping), unless
          a machine sleep/wake fully explains the silence (ga-m1o5 — see
          pilot_stall_verdict / secs_since_avail)."""
    # ga-4zyex: a deliberate maintenance stop is silent in the log exactly like
    # a dead Pilot. Check that FIRST — before any log reading — so the repair
    # path (whose own remedy is `launchctl kickstart`) can never undo it.
    if daemon_deliberately_stopped("com.gascity.pilot"):
        return (False, "")
    try:
        mtime = os.path.getmtime(PILOT_LOG)
    except Exception:
        return (False, "")
    now = time.time()
    if pilot_stall_verdict(now - mtime, secs_since_avail(now), PILOT_STALL_SEC, GRW_WAKE_GRACE):
        return (True, "Pilot parou de varrer (log silencioso >%dmin) — pode estar morto" % (PILOT_STALL_SEC // 60))
    try:
        # ga-b1iulk: latent twin of the dispatcher-log bug — the pilot log carries bead titles
        # (accented text), so a truncated multibyte char is possible; strict readlines() would
        # turn it into (False, "") = "Pilot fine". Clean today (0 invalid lines, 25/09).
        lines = _read_log_last_lines(PILOT_LOG, 80)
    except Exception:
        return (False, "")
    aborts = 0
    for l in lines:
        if ("aborting dispatch" in l) or ("gc sling failed" in l):
            e = log_ts_epoch(l)
            if e and now - e < PILOT_JAM_WINDOW_SEC:
                aborts += 1
    if aborts >= 2:
        return (True, "Pilot abortou a varredura %dx em %dmin (gc sling falhou num bead) — nao despacha"
                % (aborts, PILOT_JAM_WINDOW_SEC // 60))
    return (False, "")


def snapshot(reason, dolt_hits):
    ts = time.strftime("%Y%m%d-%H%M%S")
    path = "/tmp/gate-watchdog-diag-%s.txt" % ts
    try:
        with open(path, "w") as f:
            f.write("GATE WATCHDOG DIAGNOSTIC %s\nreason: %s\ndolt_instability_lines: %d\n\n"
                    % (ts, reason, dolt_hits))
            for title, args in [
                # ga-xwza2: routed through the read-cache shim, same as the other 13
                # call sites in this file (ga-h199q) — this is a diagnostic dump
                # (triggered only on anomaly detection, not the routine poll path),
                # not a read-after-write.
                # --include-infra/--limit 0: mesma razão da consulta principal. Num
                # dump de diagnóstico a cegueira é especialmente perversa — ele é lido
                # por humano DEPOIS do alarme, como prova do estado, e mostraria uma
                # fila vazia enquanto ela estava cheia.
                ("queued markers", ["bash", BD_LIST_CACHED, "-C", CITY, "list", "--all", "--limit", "0",
                                    "--include-infra", "-l",
                                    "type:quality-gate-marker", "-l", "gate-status:queued", "--json"]),
                ("dispatching markers", ["bash", BD_LIST_CACHED, "-C", CITY, "list", "--all", "--limit", "0",
                                         "--include-infra", "-l",
                                         "type:quality-gate-marker", "-l", "gate-status:dispatching", "--json"]),
                ("sessions", ["gc", "session", "list"]),
            ]:
                r = sh(args)
                f.write("== %s ==\n%s\n\n" % (title, (r.stdout if r else "(failed)")))
            r = sh(["tail", "-30", SUPERVISOR_LOG], timeout=10)
            f.write("== supervisor.log tail ==\n%s\n" % (r.stdout if r else "(failed)"))
            r = sh(["tail", "-20", DISPATCH_LOG], timeout=10)
            f.write("== dispatcher.log tail ==\n%s\n" % (r.stdout if r else "(failed)"))
    except Exception:
        pass
    return path


# Prepended to the runbook when it is handed to a freshly-spawned repair dog so it
# knows the bead IS its task (not a formula to look up) and how to close out cleanly.
REPAIR_HEADER = (
    "🔧 TAREFA DE REPARO AUTÔNOMO — despachada automaticamente pelo gate-recovery-watchdog.\n"
    "Você é o agente de reparo dedicado deste incidente. NÃO procure uma fórmula: a sua "
    "tarefa é executar o RUNBOOK abaixo do início ao fim, verificando entre os passos. "
    "Trabalhe sozinho e com autonomia — o Mayor pode estar dormindo, NÃO dependa dele. "
    "Sequência: (1) colete o diagnóstico (já há um snapshot no caminho citado abaixo; "
    "aprofunde com os greps do runbook), (2) rode o runbook, (3) se RESOLVER, avise via "
    "`notify -p 3 'gate recuperado'`, (4) se NÃO conseguir, escale pro humano com "
    "`notify -p 5` E mande mail pro Mayor com o diagnóstico. Ao terminar (resolvido OU "
    "escalado), feche este bead (`gc bd close <id> --reason ...`) e saia "
    "(`gc runtime drain-ack && exit`).\n\n"
    "========== RUNBOOK ==========\n"
)


def repair_runbook(reason, diag_path, dolt_hits, kind="gate"):
    """The per-kind recovery runbook text. Shared by spawn_repair_agent() (as the
    repair bead's description) and wake_mayor() (as the fallback nudge body) so the
    instructions never drift between the two paths."""
    if kind == "pilot":
        return (
            "O Pilot parou de despachar trabalho. Motivo detectado: %s.\nDiagnóstico já coletado em: %s\n\n"
            "Causa-raiz mais provável (lição de 2026-06-08): o `gc sling` rejeita títulos com acento/travessão "
            "('Incorrect string value \\xC3 for column title') e o Pilot ABORTA a varredura inteira por causa de "
            "um bead ruim → não despacha nada. Veja a memória [[post-outage-remaining-tech-debt]] item 6.\n\n"
            "CONSERTO (verificando entre os passos):\n"
            "1. tail -20 .gc/logs/pilot-dispatcher.log → ache 'gc sling failed for <bead> — aborting dispatch'.\n"
            "2. Se for charset: bd -C . update <bead-culpado> --title '<versão SEM acento/travessão>' (de-acentue).\n"
            "3. Se o log estiver silencioso (Pilot morto): launchctl kickstart -k gui/$(id -u)/com.gascity.pilot.\n"
            "4. Dispare: launchctl kickstart gui/$(id -u)/com.gascity.pilot ; confirme 'dispatched=N' (N>0) na próxima varredura.\n\n"
            "Se destravar, avise (notify -p 3). Só acione o Athos (notify -p 5) se NÃO conseguir destravar."
        ) % (reason, diag_path)
    if kind == "gate-loop":
        return (
            "O gate está preso no MESMO branch stale há vários sweeps: %s. "
            "O auto-rebase bate em conflito (autor morto/ausente), o marker re-enfileira gate-status:queued, "
            "e a FILA INTEIRA atrás dele NÃO drena — zero merges. Foi exatamente o stall de 49min de 2026-06-10 (ga-hl0gq).\n\n"
            "CONSERTO (re-anchor OU supersede — memória [[gate-rebase-error-stale-branch]]):\n"
            "1. Ache o marker do branch travado:\n"
            "   bd -C . list --all -l type:quality-gate-marker -l gate-status:queued --json | "
            "jq -r '.[] | select((.labels//[])[]|contains(\"branch:%s\")) | .id'\n"
            "2. DECIDA o caminho:\n"
            "   (a) Branch ainda quer mergear → RE-ANCHOR: num worktree em origin/main, cherry-pick o commit do branch, "
            "keep-both em conflito de teste, verifique diff additivo (0 deleções), force-push sobre o branch stale, e RE-QUEUE o MESMO marker "
            "(remove gate-status:error/queued antigo, add gate-status:queued) — NÃO duplique.\n"
            "   (b) Branch é zombie/obsoleto → SUPERSEDE: set_gate_status do marker p/ superseded + close, e re-despache fresh se a história ainda vale.\n"
            "3. O objetivo imediato é TIRAR o branch quebrado da cabeça da fila pra os markers saudáveis atrás dele drenarem JÁ.\n"
            "4. Confirme: nos próximos sweeps aparecem 'Gate PASSED' / outros branches avançando (não só QUEUED-retry no mesmo branch).\n\n"
            "Diagnóstico salvo em: %s\n"
            "Se destravar, avise (notify -p 4). Só acione o Athos (notify -p 5) se NÃO conseguir.\n"
            "(Fix permanente do auto-skip no dispatcher = ga-q3ig2 — este reparo é a ponte de detecção+recuperação até ele aterrissar. "
            "Cuidado: o contador gate:rebase-attempt reseta a 0 todo sweep, então o escape de 3-strikes do dispatcher nunca dispara — por isso loopa pra sempre.)"
        ) % (reason, reason, diag_path)
    if kind == "supervisor":
        return (
            "O supervisor está ciclando em init-failure: %s. Config inválido detectado em site.toml: %s.\n"
            "Diagnóstico: %s\n\n"
            "Causa-raiz (incidente ga-h3w2y de 2026-06-10): um rig sem `path` no .gc/site.toml (esquecido numa "
            "migração city.toml→site.toml) faz o supervisor falhar `validate rigs: rig \"X\": path is required` "
            "e entrar em loop → NADA spawna town-wide (gate-reviewers + dogs presos em start-pending). "
            "Achar isso à mão custou ~1h; quota/Dolt/bd-hooks foram pistas FALSAS.\n\n"
            "CONSERTO (verificando entre os passos):\n"
            "1. Confirme o rig culpado: `gc doctor --json | jq '.checks[] | select(.name==\"config-valid\")'` "
            "ou `grep 'validate rigs' ~/.gc/supervisor.log | tail`.\n"
            "2. Restaure o `path` do rig em .gc/site.toml — cada `[[rig]]` precisa de `name=` E "
            "`path=\"/Users/athos/gt/<rig>\"` (o path TEM que existir no disco). NÃO invente; use o diretório canônico.\n"
            "3. Re-valide com `gc doctor` (check config-valid verde) e dispare o supervisor: "
            "`launchctl kickstart -k gui/$(id -u)/com.gascity.supervisor`.\n"
            "4. Confirme: as sessões voltam a spawnar (saem de start-pending). "
            "(O supervisor-config-guard já tenta `gc doctor --fix` sozinho; se a config exige um path que só você "
            "sabe, este wake é pra você restaurá-lo.)\n"
        ) % (reason, dolt_hits, diag_path)
    if kind == "gate-orphan":
        # `reason` carries the orphan branch; `dolt_hits` carries the marker id.
        return (
            "Um marker gate-status:queued ÓRFÃO foi detectado: branch %s (marker %s). "
            "O gate_run dele foi DERRUBADO durante uma janela de outage do dispatcher (um buraco "
            "sem linhas 'sweep complete' no log), então na recuperação o dispatcher NÃO ENXERGA mais esse marker "
            "(ele fica fora da fila que o dispatcher ordena) e despacha os outros — ele nunca roda, o bead de origem fica in_progress pra "
            "SEMPRE, e o reconciler re-spawna worker em cima de trabalho já feito ~6x (incidente gt-mqkwj, "
            "irmão de [[ga-hl0gq-gate-stall-detection-fix]]).\n\n"
            "DIAGNÓSTICO (confirme que É órfão antes de agir):\n"
            "1. Veja o marker: `bd -C . show %s --json | jq '.[0]|{id,status,created_at,labels}'` "
            "(deve estar gate-status:queued, antigo, com source-bead:<X>).\n"
            "2. Confirme ZERO tentativas de claim DESTE marker no log (pelo ID do marker — o branch também casa "
            "uma tentativa ANTERIOR do mesmo branch, e isso já enganou este detector): "
            "`grep -c 'Attempting to claim marker %s ' .gc/logs/quality-gate-dispatcher.log` → se 0, o dispatcher "
            "nunca tentou despachá-lo. (O watchdog já provou que o dispatcher NUNCA VIU este marker: ele está AUSENTE da "
            "ordem publicada em .gc/runtime/gate-queue-order.json — nem em `order` nem em `set_aside` — nas últimas "
            "varreduras, e o watchdog o viu gate-status:queued em TODA leitura desde antes delas (não foi re-enfileirado nesse intervalo); veja a linha 'orphan' no diagnóstico. "
            "Ficar ATRÁS de markers mais novos NÃO é isso: a ordem é prioridade > feature > idade (e P1-P4 com mais de 6 h de espera passam à frente dos P1-P4 que não esperaram tanto), e um marker que "
            "aparece na ordem só está esperando a vez.)\n"
            "3. Confirme que o dispatcher está DRENANDO outros branches (há 'sweep complete' recente p/ branches "
            "DIFERENTES) — senão NÃO é órfão, é o run atual travado (outro modo de falha; não mexa).\n\n"
            "CONSERTO — DECIDA pelo estado do branch:\n"
            "  (a) Branch AINDA quer mergear (código não landou): FECHE este marker e MINTE um novo (clone da descrição, "
            "docs/gate-marker-recipe.md; o novo nasce gate-status:ready, NUNCA queued — o guard rejeita quem nasce queued) — o created_at é IMUTÁVEL: remover e re-adicionar gate-status:queued "
            "(`bd -C . update %s --remove-label gate-status:queued` + `--add-label`) NÃO o refresca e NÃO muda a posição "
            "dele na fila (o próprio dispatcher documenta isso; um repair dog já gastou um ciclo inteiro nesse truque, "
            "ga-gsh1e). Antes de re-mintar, descubra POR QUE o dispatcher o pulou (labels do marker, created_at fora do "
            "formato ...Z, leitura de fila truncada) — senão o marker novo pode ser pulado igual. Confirme no próximo "
            "sweep que o novo aparece em 'Attempting to claim marker'.\n"
            "  (b) Branch JÁ mergeou / é zumbi (código já está em origin/main): SUPERSEDE — feche o marker "
            "(`bd -C . close %s --reason 'orphan run dropped; work already landed (gt-mqkwj)'`) E feche o "
            "source-bead in_progress (veja o label source-bead:<X> do marker; `bd -C . close <X> --reason "
            "'merged; orphan marker superseded (gt-mqkwj)'`) pra PARAR o reconciler de re-spawnar worker.\n"
            "3. O objetivo é tirar o marker órfão do limbo: ou ele roda (re-mint) ou some (supersede+close) — "
            "em ambos os casos o bead de origem deixa de ficar preso in_progress.\n\n"
            "Diagnóstico salvo em: %s\n"
            "Se resolver, avise (notify -p 3). Só acione o Athos (notify -p 5) se NÃO conseguir.\n"
            "(Fix permanente seria o dispatcher detectar markers sem gate_run e re-criar o run — esta detecção+reparo "
            "é a ponte até lá.)"
        ) % (reason, dolt_hits, dolt_hits, dolt_hits, dolt_hits, dolt_hits, diag_path)
    if dolt_hits >= DOLT_INSTABILITY_MIN_HITS:
        return (
            "O gate parou de produzir vereditos. Motivo detectado: %s. "
            "Linhas de instabilidade do Dolt no supervisor.log (reais, últimos %dmin): %d.\n"
            "Diagnóstico já coletado em: %s\n\n"
            "Causa-raiz mais provável (lição de 2026-06-07): instabilidade de conexão do Dolt da cidade (:52756) "
            "→ supervisor não computa a demanda de gate-reviewer → revisores nascem e morrem (start-pending) → "
            "todo run dá TIMEOUT. Rode o diagnostic ladder COMPLETO da memória [[gate-reviewer-spawn-failure-playbook]].\n\n"
            "CONSERTO (na ordem, verificando entre os passos):\n"
            "0. COTA PRIMEIRO (lição de 2026-06-10, ga-wjlv9): rode `scripts/claude-quota-check.sh --line` (ou --json). "
            "Se disser LIMITED, É cota — espere o reset, NÃO persiga infra (a noite de 2026-06-10 foi perdida diagnosticando "
            "um stall como cota sem poder confirmar — e NÃO era cota). Se 'not limited', NÃO é cota → siga pros passos de infra abaixo.\n"
            "1. Colete diagnóstico: grep -E 'connection reset|bead store closed|invalid connection' ~/.gc/supervisor.log | tail\n"
            "2. Reviewer congelado/boot-wedged? `gc session list | grep gate-reviewer` — se algum está start-pending/asleep "
            "segurando o slot, mate-o (`gc session kill <id>`) e deixe o dispatcher re-convocá-lo; veja [[ga-mepb0]] (re-convene + stagger spawns).\n"
            "3. Menos invasivo: launchctl kickstart -k gui/$(id -u)/com.gascity.supervisor ; espere 30s ; "
            "dispare um gate run (launchctl kickstart gui/$(id -u)/com.gascity.quality-gate-dispatcher) e veja se os "
            "revisores ficam 'active' e os vereditos sobem.\n"
            "4. Ainda quebrado? Cheque rig-path/hooks/binário (passos 1-3 do ladder da memória acima) e então "
            "gc dolt restart (da pasta da cidade) — preserva dados, bd volta na hora — depois kickstart do supervisor de novo, e re-verifique um run.\n"
            "5. Confirme com um run REAL passando ponta-a-ponta (3/3 vereditos → PASS). "
            "Sondas ad-hoc (gc session new sem tarefa) saem sozinhas, não servem de teste.\n\n"
            "Se recuperar, avise (notify -p 3). Só acione o Athos (notify -p 5) se NÃO conseguir recuperar."
        ) % (reason, DOLT_INSTABILITY_WINDOW_SEC // 60, dolt_hits, diag_path)
    return (
        "O gate parou de produzir vereditos. Motivo detectado: %s. "
        "Linhas REAIS de instabilidade do Dolt no supervisor.log, últimos %dmin: %d (abaixo do limiar de %d — "
        "NÃO presuma Dolt como causa desta vez).\n"
        "Diagnóstico já coletado em: %s\n\n"
        "SEM evidência de instabilidade do Dolt (lição ga-rwpwz8, 2026-09-14): um alarme idêntico a este mediu "
        "87 linhas de 'instabilidade' no dia — todas eram a linha benigna e rotineira do reconciler de sessão "
        "('provider-health registry unavailable ... treating as green', emitida a CADA ciclo), zero sinal real. "
        "Reiniciar o Dolt não teria consertado nada — só derrubado o plano de dados da cidade inteira. As causas "
        "reais daquele dia foram um spawn de reviewer abortado e um reviewer vivo morto num pico de load, nenhuma "
        "delas relacionada ao Dolt.\n\n"
        "NÃO reinicie o Dolt nem dê kickstart no supervisor como primeiro passo. Investigue antes:\n"
        "0. COTA PRIMEIRO: rode `scripts/claude-quota-check.sh --line`. Se disser LIMITED, é cota — espere o reset.\n"
        "1. Leia o log do dispatcher pelas causas mais comuns de gate travado SEM Dolt: "
        "grep -E 'spawn_err|YIELDED|still in flight' %s | tail -40\n"
        "2. Reviewer congelado/boot-wedged? `gc session list | grep gate-reviewer` — mate quem estiver "
        "start-pending/asleep segurando o slot e deixe o dispatcher re-convocar.\n"
        "3. SÓ SE, depois disso, você encontrar evidência real de conexão ao Dolt (connection reset / bead store "
        "closed / unexpected EOF / invalid connection no supervisor.log), consulte a memória "
        "[[gate-reviewer-spawn-failure-playbook]] para o ladder completo (passos de infra progressivamente mais "
        "invasivos, na ordem certa).\n\n"
        "Este alerta foi direto pra você (Mayor), não para um dog autônomo: sem sinal real do Dolt, o passo "
        "destrutivo não vai para um agente sem supervisão (ga-rwpwz8)."
    ) % (reason, DOLT_INSTABILITY_WINDOW_SEC // 60, dolt_hits, DOLT_INSTABILITY_MIN_HITS, diag_path, DISPATCH_LOG)


# ga-hqrnmu: label that marks a bead as a watchdog ALARM RECORD nobody owns (no assignee, no
# gc.routed_to, pilot:no-auto-dispatch) — the ONLY beads close_recovered_repair_audit_beads()
# ever closes. A bead a dog/Mayor owns (assignee set) or that carries no such label is never touched.
REPAIR_AUDIT_LABEL = "gate-watchdog:repair-audit"


def _create_unrouted_audit_bead(title, reason, diag_path, dolt_hits, kind):
    """ga-rwpwz8: durable audit record for a gate-down alarm with NO positive Dolt
    evidence. Created WITHOUT --assignee (so it never carries gc.routed_to) and
    labeled pilot:no-auto-dispatch, so neither a pool dog's routed-work probe nor
    the Pilot can pick it up — only the Mayor, woken separately, is meant to act
    on it. Best-effort and guarded like every other bd call in this file: returns
    the new bead id, or None if creation failed (the Mayor wake still fires
    either way, it just won't have a bead id to point at).

    ga-hqrnmu: it ALSO carries REPAIR_AUDIT_LABEL and opens with what is stuck (`reason`
    already names the run + branch) and how it closes. Without both, a transient stall
    (spawn after boot, a load spike — the normal outcome) became a permanent card in the
    Mayor's Travadas column that said nothing about WHICH run: six piled up 26-29/09 while
    the gate was already flowing, and the Mayor closed them by hand."""
    body = (
        "O QUE TRAVOU: %s\n"
        "Esta bead é só o REGISTRO do alarme (sem dog, sem rota). O watchdog a FECHA sozinho quando vê "
        "um veredito real do gate (Gate PASSED, ou FAIL de revisor) DEPOIS da criação dela. "
        "Se ela continua aberta, o watchdog não viu (ou não conseguiu verificar) um veredito posterior — "
        "o gate pode de fato estar parado, mas também pode ser log ilegível, consulta de beads "
        "indisponível ou o auto-fechamento desligado. Confira o gate antes de assumir qualquer um dos dois "
        "(ga-hqrnmu).\n\n" % reason
    ) + REPAIR_HEADER + repair_runbook(reason, diag_path, dolt_hits, kind)
    # REPAIR_AUDIT_LABEL rides on the create (atomic) — the sweep finds the bead by it; the
    # pilot:no-auto-dispatch veto keeps its own follow-up label call, unchanged from ga-rwpwz8.
    cr = sh(["bd", "-C", CITY, "create", title, "-t", "task", "--stdin", "--json",
             "-l", REPAIR_AUDIT_LABEL],
            stdin=body, timeout=45)
    if not cr or cr.returncode != 0:
        return None
    try:
        cj = json.loads(cr.stdout)
        bead_id = (cj[0] if isinstance(cj, list) and cj else cj).get("id")
    except Exception:
        return None
    if bead_id:
        sh(["bd", "-C", CITY, "label", "add", bead_id, "pilot:no-auto-dispatch", "-q"], timeout=20)
    return bead_id


def spawn_repair_agent(reason, diag_path, dolt_hits, kind="gate"):
    """PRIMARY recovery action (ga-afytf): dispatch a dedicated autonomous repair
    agent that runs the runbook itself, instead of depending on the Mayor being
    awake. GUARANTEES that some actor is engaged and returns a short status string
    for the operator notification. Never raises — every external call is guarded.

    Recovery ladder:
      1. Route a DURABLE repair task bead to the dog pool (`gc sling --stdin`:
         first line = title, rest = the runbook the dog executes).
      2. DIRECTLY spawn a repair dog (`gc session new --no-attach`) so recovery does
         not wait on the demand-reconciler — which the gate-down failure mode (Dolt
         instability → supervisor can't compute pool demand) can itself wedge. A
         racing reconciler-spawned dog simply finds no work and exits (claims atomic).
      3. If a worker could NOT be directly materialized, WAKE THE MAYOR as the
         human-judgment fallback. Otherwise a routed-but-unworked bead would sit idle
         behind a wedged reconciler in exactly the failure mode this targets. (The
         earlier version returned on sling-success alone and DISCARDED the direct
         spawn's result, so a failed insurance spawn went unnoticed and the Mayor
         fallback never fired — the gate could stay down with no actor at all.)

    The sling title is kept ASCII — rich/emoji detail lives in the body — because the
    `title` column has rejected non-ASCII before (the Pilot charset abort that aborts
    a whole dispatch sweep; the description body carries no such constraint).

    Returns (status_str, session_id_or_None). The session_id lets the caller record
    the spawned dog in the governor ledger so a follow-up detection for the SAME
    condition dedups against THIS dog instead of spawning a sibling (the 6x-same-
    marker root). When REPAIR_DUAL_SPAWN is off (default) the durable sling bead is
    only routed if the direct spawn FAILED — so a healthy spawn produces ONE dog,
    not two, halving the load this watchdog adds."""
    safe_reason = reason.encode("ascii", "replace").decode("ascii")
    title = "REPAIR gate-watchdog (%s): %s" % (kind, safe_reason)
    payload = title + "\n\n" + REPAIR_HEADER + repair_runbook(reason, diag_path, dolt_hits, kind)

    # ga-rwpwz8: for the Dolt-instability narrative (kind=="gate") specifically,
    # never hand an autonomous dog a runbook whose destructive step is a Dolt/
    # supervisor restart without real evidence Dolt is the cause — dolt_hits here
    # is the REAL, time-windowed, noise-excluded signal count from
    # dolt_instability(). Below the threshold: no direct spawn, no pool routing —
    # just a durable audit bead (unrouted, pilot:no-auto-dispatch) and a Mayor
    # wake, so a human judgment call replaces a reflexive Dolt restart. Other
    # kinds (pilot/gate-loop/supervisor/gate-orphan) have unrelated root causes
    # and are untouched by this gate.
    if kind == "gate" and dolt_hits < DOLT_INSTABILITY_MIN_HITS:
        audit_id = _create_unrouted_audit_bead(title, reason, diag_path, dolt_hits, kind)
        no_dispatch_reason = ("%d linha(s) real de instabilidade do Dolt nos últimos %dmin (< limiar %d)"
                              % (dolt_hits, DOLT_INSTABILITY_WINDOW_SEC // 60, DOLT_INSTABILITY_MIN_HITS))
        if audit_id:
            no_dispatch_reason += "; bead de auditoria %s (sem gc.routed_to, pilot:no-auto-dispatch)" % audit_id
        woke = wake_mayor(reason, diag_path, dolt_hits, kind, no_dispatch_reason=no_dispatch_reason)
        if woke:
            return ("sem evidência de Dolt — Mayor acordado, dog autônomo NÃO despachado"
                    + (" (bead %s)" % audit_id if audit_id else ""), None)
        return ("FALHA: sem evidência de Dolt e Mayor ausente"
                + (" — bead %s aberta p/ triagem humana" % audit_id if audit_id else " (bead não criada)"), None)

    def _sling():
        r = sh(["gc", "sling", DOG_TEMPLATE, "--stdin", "--json"], stdin=payload, timeout=45)
        return r is not None and r.returncode == 0

    def _direct():
        # ga-0bigf ROOT FIX: a dog spawned via `gc session new` carries ONLY a
        # title hint — NO bead is routed to it, and `gc session new` sets
        # GC_SESSION_ORIGIN=manual, so the dog's Step-1c routed-pool probe is a
        # no-op (the dog peeks confirm: "Routed pool work (1c): skipped — origin=
        # manual"). Step 1a/1b find nothing either, because nothing was assigned to
        # the session. Result: the repair dog boots TASKLESS with an empty hook and
        # sits idle (the exact ga-0bigf complaint), while the real mission lived only
        # in the _sling() payload that — with REPAIR_DUAL_SPAWN off (default) — was
        # never routed because _direct() "succeeded".
        #
        # The three spawners that DO deliver reliably (gate-reviewer, refino-gate
        # reviewer, auto-refiner) all wire the ga-67hae DURABLE-PULL channel after
        # `gc session new`: capture the new session_name, create a task bead, assign
        # it to that session_name (status in_progress) and embed the task as a
        # comment. Step 1a/1b match `assignee` against $GC_SESSION_NAME/$GC_ALIAS and
        # are NOT origin-gated, so a manual-origin session pulls the work durably.
        # Mirror that here: spawn → create durable repair bead → assign to the
        # session_name + embed the runbook. The dog now boots WITH its mission.
        s = sh(["gc", "session", "new", DOG_TEMPLATE, "--no-attach", "--json",
                "--title-hint", "reparo %s: %s" % (kind, safe_reason[:50])], timeout=45)
        if not s or s.returncode != 0:
            return (False, None)
        sid = None
        sname = None
        try:
            j = json.loads(s.stdout) or {}
            sid = j.get("session_id")
            # `gc session new --json` returns session_name; fall back to alias/agent_name.
            sname = j.get("session_name") or j.get("alias") or j.get("agent_name")
        except Exception:
            sid = None
            sname = None
        # ga-0bigf durable-pull wiring: without a session_name we cannot assign the
        # task, so the dog would boot taskless — treat that as a FAILED direct spawn
        # so the caller falls through to _sling() (durable routed bead) + Mayor
        # fallback rather than leaving an idle dog. The spawned session is harmless:
        # finding no work, a dog drain-acks/exits (or, manual-origin, sits idle
        # briefly until reaped) — far better than the silent taskless-forever state.
        if not sname:
            return (False, sid)
        # Create the durable repair bead and assign it to THIS session so the dog's
        # Step 1a/1b deliver it. The runbook is large, so pass the description via
        # --stdin (NOT argv) to dodge arg-length limits and quoting. `bd create` has
        # no --status flag (this bd version), so set in_progress in a follow-up
        # `bd update` — exactly what the gate/refino/auto-refino spawners do. Best-
        # effort + guarded: if the CREATE fails we report the spawn as un-delivered
        # (False) so the caller routes the _sling() insurance bead + Mayor fallback;
        # the in_progress update is non-fatal (an assigned `open` bead is still found
        # by Step 1b — status only affects Step 1a).
        body = REPAIR_HEADER + repair_runbook(reason, diag_path, dolt_hits, kind)
        cr = sh(["bd", "-C", CITY, "create", title, "-t", "task",
                 "--assignee", sname, "--stdin", "--json"], stdin=body, timeout=45)
        if not cr or cr.returncode != 0:
            return (False, sid)
        repair_bead_id = None
        try:
            cj = json.loads(cr.stdout)
            repair_bead_id = (cj[0] if isinstance(cj, list) and cj else cj).get("id")
        except Exception:
            repair_bead_id = None
        if repair_bead_id:
            # in_progress + (re)assert assignee so Step 1a (assigned in-progress) is
            # the dog's first hit, mirroring the verdict-bead durable-pull wiring.
            sh(["bd", "-C", CITY, "update", repair_bead_id,
                "--assignee", sname, "--status", "in_progress", "-q"], timeout=30)
        return (True, sid)

    routed = False
    if REPAIR_DUAL_SPAWN:
        routed = _sling()   # legacy: always route a durable bead first
    materialized, sid = _direct()
    if materialized:
        return ("agente de reparo despachado" + ("" if (routed or not REPAIR_DUAL_SPAWN) else " (aviso: bead nao enfileirou)"), sid)
    # No worker materialized directly — route the durable bead now (insurance) and do
    # NOT trust a possibly-wedged reconciler to pick it up: wake the Mayor as fallback.
    if not routed:
        routed = _sling()
    woke = wake_mayor(reason, diag_path, dolt_hits, kind)
    if woke:
        return ("reparo enfileirado + Mayor acordado (fallback)" if routed else "Mayor acordado (fallback)", None)
    return ("reparo so enfileirado — sem worker, Mayor ausente" if routed else "FALHA: sem worker e sem Mayor", None)


def wake_mayor(reason, diag_path, dolt_hits, kind="gate", no_dispatch_reason=None):
    """FALLBACK: used when a dedicated repair agent could NOT be spawned, OR (ga-
    rwpwz8, no_dispatch_reason set) when one was deliberately NOT attempted for
    lack of positive evidence. Wakes the Mayor (if awake) and hands off the
    runbook for manual recovery."""
    mid = mayor_session()
    if not mid:
        return False
    if no_dispatch_reason:
        # ga-rwpwz8: distinct framing from the generic fallback below — this is a
        # deliberate policy choice (no evidence → no autonomous destructive step),
        # not a failure to spawn, and saying otherwise would mislead the Mayor.
        preamble = (
            "🔧 ALERTA DO WATCHDOG — o gate parou, mas NÃO despachei um dog autônomo desta vez: %s. "
            "O runbook padrão pode incluir reiniciar o Dolt, e isso não vai para um agente sem "
            "supervisão sem evidência real. Avalie o diagnóstico abaixo e decida.\n\n" % no_dispatch_reason
        )
    else:
        preamble = (
            quota_verdict()  # lead the wake with the real quota verdict (ga-wjlv9): rule quota in/out FIRST
            + "🔧 ALERTA AUTOMÁTICO DO WATCHDOG — não consegui spawnar um agente de reparo, "
            "então te acordei como FALLBACK. Conserta agora, não escale pro Athos a menos que falhe.\n\n"
        )
    task = preamble + repair_runbook(reason, diag_path, dolt_hits, kind)
    sh(["gc", "session", "wake", mid], timeout=20)
    r = sh(["gc", "session", "nudge", mid, task], timeout=25)
    return r is not None and r.returncode == 0


def notify(msg, prio):
    sh([NOTIFY, "-t", "Gate watchdog", "-p", str(prio), msg], timeout=10)


def _session_list_json():
    """[session-dict, ...] or None on query failure (None is distinct from an empty
    list — the governor treats None as 'cannot verify' and fail-safe SKIPS spawning,
    so a Dolt/gc outage can never become a blind-spawn amplifier). ga-fwuo49i: the same reader
    as stuck_dispatching_detail() (_session_roster), so an error envelope, a body with no
    `sessions` list or an entry that is not an object is None here too, not [] — the hung-run
    reaper drains sessions off this list."""
    return _session_roster()[0]


def cond_for(kind, reason, marker_id=None, branch=None):
    """(cond_key, dedup_tokens) for a detected condition. cond_key keys the
    cooldown/backoff/spawn-count state; dedup_tokens are substrings whose presence
    in a LIVE repair-dog title means 'already being worked' (skip). For branch/
    marker-bearing kinds the tokens are the branch + marker id (precise, and they
    survive the dog's self-rename because the dog echoes the branch). For singleton
    kinds the key is fixed (one repair at a time) and tokens are kind signatures."""
    if kind == "gate-orphan":
        key = "gate-orphan:%s" % (branch or marker_id or "?")
        return (key, [t for t in (branch, marker_id) if t])
    if kind == "gate-loop":
        return ("gate-loop:%s" % (branch or reason or "?"), [t for t in (branch,) if t])
    if kind == "pilot":
        return ("pilot:jam", ["pilot"])
    if kind == "supervisor":
        return ("supervisor:initfail", ["supervisor init", "init-failure", "init failure"])
    return ("gate:down", ["marker stuck", "marcador", "sem revisores", "no active reviewer", "stuck"])


def _is_repair_dog(s):
    return s.get("template") == DOG_TEMPLATE and not s.get("closed") \
        and bool(REPAIR_DOG_TITLE_RE.search(s.get("title") or ""))


def _session_fresh(s, now):
    e = _iso_epoch(s.get("created_at"))
    if e is None:
        return True  # unknown age → assume fresh (counts toward cap = safe direction)
    return (now - e) <= REPAIR_DOG_STALE_SEC


class Governor:
    """Bounds watchdog repair-dog spawning: dedup (same condition already worked),
    a hard concurrent cap, and a per-condition cooldown with exponential back-off +
    spawn-count self-limit. Holds in-memory ledger of session_ids it spawned
    (keyed by cond) so dedup is exact go-forward; title matching is the secondary
    net for pre-fix pile-ups / restart amnesia. Pure-decision methods are unit-tested."""

    def __init__(self):
        self.ledger = {}        # cond_key -> [(session_id, spawn_epoch), ...]
        self.last_spawn = {}    # cond_key -> epoch of last spawn
        self.spawn_count = {}   # cond_key -> spawns since last recovery
        self.cooldown = {}      # cond_key -> current effective cooldown sec (back-off)
        self.escalated = {}     # cond_key -> epoch of last 🚨 (rate-limit the page)

    # ---- live repair-dog accounting ----
    def _ledger_live(self, cond_key, sessions, now):
        """session_ids this governor spawned for cond_key that are still present,
        not closed, and not stale."""
        by_id = {s.get("id"): s for s in sessions}
        live = []
        for (sid, _ts) in self.ledger.get(cond_key, []):
            s = by_id.get(sid)
            if s and not s.get("closed") and _session_fresh(s, now):
                live.append(sid)
        return live

    def active_repair_dogs(self, sessions, now):
        """Set of session_ids that are live watchdog repair dogs (ledger ∪ title-
        matched), for the concurrent cap. Union → robust across restart + rename."""
        ids = set()
        for s in sessions:
            if _is_repair_dog(s) and _session_fresh(s, now):
                ids.add(s.get("id"))
        for cond, entries in self.ledger.items():
            by_id = {s.get("id"): s for s in sessions}
            for (sid, _ts) in entries:
                s = by_id.get(sid)
                if s and not s.get("closed") and _session_fresh(s, now):
                    ids.add(sid)
        return ids

    def _dedup_hit(self, cond_key, dedup_tokens, sessions, now):
        if self._ledger_live(cond_key, sessions, now):
            return True
        toks = [t.lower() for t in (dedup_tokens or []) if t]
        if not toks:
            return False
        for s in sessions:
            if s.get("template") != DOG_TEMPLATE or s.get("closed"):
                continue
            if not _session_fresh(s, now):
                continue
            title = (s.get("title") or "").lower()
            if any(t in title for t in toks):
                return True
        return False

    def decide(self, cond_key, dedup_tokens, sessions, now):
        """(allow: bool, reason: str). Order: kill-switch → unavailable-session-list
        fail-safe → cooldown/back-off → per-condition spawn cap (self-limit) → dedup
        → global concurrent cap."""
        if not GRW_ENABLED:
            return (False, "disabled (GRW_ENABLED=0)")
        if sessions is None:
            return (False, "session-list unavailable — fail-safe skip (no blind spawn)")
        cd = self.cooldown.get(cond_key, WAKE_COOLDOWN_SEC)
        last = self.last_spawn.get(cond_key, 0)
        if now - last < cd:
            return (False, "cooldown %ds left" % int(cd - (now - last)))
        if self.spawn_count.get(cond_key, 0) >= MAX_SPAWNS_PER_CONDITION:
            return (False, "maxspawn (%d reached for condition; self-limiting — a repair dog can't fix this root)" % MAX_SPAWNS_PER_CONDITION)
        if self._dedup_hit(cond_key, dedup_tokens, sessions, now):
            return (False, "dedup (live repair dog already targeting %s)" % cond_key)
        n = len(self.active_repair_dogs(sessions, now))
        if n >= MAX_ACTIVE_REPAIR_DOGS:
            return (False, "at repair-dog cap (%d/%d) — deferring" % (n, MAX_ACTIVE_REPAIR_DOGS))
        return (True, "ok")

    def record_spawn(self, cond_key, session_id, now):
        if session_id:
            self.ledger.setdefault(cond_key, []).append((session_id, now))
        self.last_spawn[cond_key] = now
        self.spawn_count[cond_key] = self.spawn_count.get(cond_key, 0) + 1
        # exponential back-off: each repeat for the same condition waits longer
        self.cooldown[cond_key] = min(WAKE_COOLDOWN_SEC * (2 ** (self.spawn_count[cond_key] - 1)),
                                      WAKE_BACKOFF_MAX_SEC)

    def spawns(self, cond_key):
        return self.spawn_count.get(cond_key, 0)

    def should_escalate(self, cond_key, now):
        """True at most once per WAKE_BACKOFF_MAX_SEC for a condition that hit the
        per-condition spawn cap — page the human ONCE, don't spam."""
        if self.spawn_count.get(cond_key, 0) < MAX_SPAWNS_PER_CONDITION:
            return False
        if now - self.escalated.get(cond_key, 0) < WAKE_BACKOFF_MAX_SEC:
            return False
        self.escalated[cond_key] = now
        return True

    def reset_prefix(self, prefix):
        """On recovery, clear all per-condition state for a kind (keys start with
        prefix) so the next genuine incident starts fresh (cooldown + counts)."""
        for d in (self.last_spawn, self.spawn_count, self.cooldown, self.ledger, self.escalated):
            for k in [k for k in d if k.startswith(prefix)]:
                del d[k]


def governed_spawn(gov, sessions, now, kind, reason, diag, dolt_hits, label,
                   marker_id=None, branch=None):
    """Single entry point for every detection block: apply the governor, then spawn
    (or skip / escalate). Returns a short status string for logging, or None if the
    spawn was suppressed. Centralizing this is what makes dedup+cap+back-off apply
    uniformly to all five detectors instead of each re-implementing a coarse per-kind
    cooldown (the old design, which gated by KIND only — so 6 different orphan
    markers, or one marker seen 6 times across cooldown windows, each spawned)."""
    cond_key, dedup_tokens = cond_for(kind, reason, marker_id=marker_id, branch=branch)
    allow, why = gov.decide(cond_key, dedup_tokens, sessions, now)
    if not allow:
        print("[watchdog] %s repair SKIPPED (%s) cond=%s" % (label, why, cond_key), flush=True)
        if gov.should_escalate(cond_key, now):
            notify("🚨 %s: reparo autônomo já tentou %dx p/ %s e não resolveu — precisa de você. Diag: %s"
                   % (label, MAX_SPAWNS_PER_CONDITION, cond_key, diag), 5)
            _grw_ledger("human-touch", {"ts": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"), "source_daemon": "gate-recovery-watchdog", "stage": "revisa", "kind": "technical", "bead_id": "", "reason": "%s: reparo autônomo %dx não resolveu cond=%s" % (label, MAX_SPAWNS_PER_CONDITION, cond_key)}, fail_open=True)
            print("[watchdog] ESCALATED to Athos (%s self-limit reached)" % cond_key, flush=True)
        return None
    if GRW_DRY_RUN:
        print("[watchdog] DRY_RUN would spawn repair: kind=%s cond=%s reason=%s diag=%s"
              % (kind, cond_key, reason, diag), flush=True)
        gov.record_spawn(cond_key, None, now)
        return "DRY_RUN (no spawn)"
    how, sid = spawn_repair_agent(reason, diag, dolt_hits, kind)
    gov.record_spawn(cond_key, sid, now)
    n = gov.spawns(cond_key)
    if n >= ESCALATE_AFTER_WAKES:
        notify("🚨 %s ainda quebrado após %dx de reparo autônomo (cond %s). Precisa de você. Diag: %s"
               % (label, n, cond_key, diag), 5)
        _grw_ledger("human-touch", {"ts": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"), "source_daemon": "gate-recovery-watchdog", "stage": "revisa", "kind": "technical", "bead_id": "", "reason": "%s ainda quebrado após %dx reparo autônomo cond=%s" % (label, n, cond_key)}, fail_open=True)
        print("[watchdog] ESCALATED to Athos (%s, %d cycles)" % (cond_key, n), flush=True)
    else:
        notify("%s (%s) — %s. Você não precisa agir." % (label, reason, how), 3)
    print("[watchdog] repair dispatch (%s) kind=%s cond=%s reason=%s diag=%s"
          % (how, kind, cond_key, reason, diag), flush=True)
    return how


# ═══════════════════════════════════════════════════════════════════════════════
# DIRECT SELF-HEAL — the two toils the Mayor fixed BY HAND ~6x/day
# (1) reap a HUNG gate-reviewer / stale gate-status:running gate-run, and
# (2) auto-requeue a STUCK gate-status:error marker.
# These perform the recovery MUTATION themselves (no dog, no Mayor). Every pure
# DECISION is factored into a *_verdict() function so the selftest unit-tests the
# reap/keep + requeue/close/escalate logic against synthetic fixtures with no live
# Dolt — mirroring reconcile_gaterun_action / classify_sibling_run / gatefix_recovery_decide.
# ═══════════════════════════════════════════════════════════════════════════════

def _recovery_ledger(event, fields):
    """Append a durable jsonl evidence record for every direct reap/requeue.
    Best-effort; never raises (audit must never break recovery)."""
    try:
        rec = {"ts": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"), "event": event}
        rec.update(fields or {})
        with open(RECOVERY_LOG, "a") as f:
            f.write(json.dumps(rec) + "\n")
    except Exception:
        pass


def _parse_run_field(desc, field):
    """Extract a `field: value` line from a gate-run bead description (the same
    key=value block the guard/dispatcher write: source_bead, marker_id, started_at,
    required_reviewers). Canonical, whitespace-tolerant. '' if absent."""
    if not desc:
        return ""
    for line in desc.splitlines():
        if line.startswith(field + ":"):
            return line[len(field) + 1:].strip()
    return ""


def _verdict_timeout_minutes_for_session(sid):
    """ga-krfgc: best-effort diff-scaled verdict_timeout_minutes (ga-ltr3c) of the
    gate-run a reviewer SESSION is currently working, or None if it can't be
    resolved. Two-hop (verdict bead assigned to `sid` → its gate_run field → that
    run bead's verdict_timeout_minutes field), each hop via the read-cache shim,
    consistent with this file's other bd-list-cached.sh call sites. Bounded to
    genuine kill-candidates only (reap_frozen_reviewers calls this AFTER the flat
    FROZEN_KILL_SECS floor already matched, not per session per sweep) so this
    never adds Dolt load proportional to the live-session count.

    Fail-safe: ANY failure (no assigned verdict bead, bd/Dolt error, unparseable
    field) returns None — scaled_frozen_kill_secs() treats None as 'use the flat
    constant', so a lookup failure never makes the watchdog more aggressive NOR
    disables it (same fail-safe-to-the-safe-default shape as every other lookup
    in this file, e.g. _session_list_json's None-on-query-failure)."""
    if not sid:
        return None
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", "--all", "--include-infra",
            "--assignee", str(sid), "--limit", "5", "--json"], timeout=15)
    if not r or r.returncode != 0:
        return None
    try:
        rows = json.loads(r.stdout) or []
    except Exception:
        return None
    run_id = ""
    for row in rows:
        if row.get("status") == "closed":
            continue  # a delivered/moot verdict bead is not this session's LIVE run
        run_id = _parse_run_field(row.get("description") or "", "gate_run")
        if run_id:
            break
    if not run_id:
        return None
    r2 = sh(["bash", BD_LIST_CACHED, "-C", CITY, "show", run_id, "--json"], timeout=15)
    if not r2 or r2.returncode != 0:
        return None
    try:
        run_rows = json.loads(r2.stdout) or []
    except Exception:
        return None
    if not run_rows or not isinstance(run_rows, list):
        return None
    vtm_str = _parse_run_field(run_rows[0].get("description") or "", "verdict_timeout_minutes")
    if not vtm_str:
        return None
    try:
        return float(vtm_str)
    except (TypeError, ValueError):
        return None


def _label_value(bead, prefix):
    """First label value for a `prefix` (e.g. 'source-bead:'), or '' — reads the
    label list already present on a bead dict (no extra query)."""
    for lb in (bead.get("labels") or []):
        if lb.startswith(prefix):
            return lb[len(prefix):]
    return ""


def gate_status_anchor_verdict(anchor_raw, cur_status, now):
    """PURE decision (no I/O, unit-tested): given the raw GRW_STATUS_ANCHOR_KEY
    metadata value ('<status>@<epoch>', or '' if never stamped) and a marker's
    CURRENT gate-status label, decide the staleness age and whether the anchor
    needs (re)stamping.

    Returns (age_sec, needs_write):
      - anchor missing/unparseable, or its recorded status != cur_status: the
        current status is new to us — either this is the first sweep that has
        ever looked at this bead, or the label changed since our last sweep
        (indistinguishable, and both cases must reset the clock the same way,
        since neither means the CURRENT status is actually stale yet).
        -> age=0, needs_write=True.
      - anchor's recorded status == cur_status: the label hasn't moved since we
        last stamped it.
        -> age = now - anchor_epoch, needs_write=False."""
    status_part, sep, epoch_part = (anchor_raw or "").partition("@")
    epoch = None
    if sep:
        try:
            epoch = float(epoch_part)
        except (TypeError, ValueError):
            epoch = None
    if sep and status_part == cur_status and epoch is not None:
        return (max(0, int(now - epoch)), False)
    return (0, True)


def _gate_status_age_sec(bead_id, m, cur_status, now):
    """I/O wrapper around gate_status_anchor_verdict — see GRW_STATUS_ANCHOR_KEY's
    comment for WHY this exists instead of `now - updated_at` (label-only
    transitions never bump it) or a live dolt_diff_labels query (a point-query
    scoped by issue_id still timed out past 20s on a single fresh bead — far too
    slow for a per-marker per-sweep check). Reads the anchor already present in
    `m['metadata']` (bd list/show both include it — no extra query), and — only
    when the PURE verdict says the status just changed — stamps a fresh anchor
    via `bd update --set-metadata`. Best-effort write: a failure here just means
    the next sweep tries the stamp again; this sweep's returned age is correct
    (0) either way. Skips the write entirely under GRW_DRY_RUN, matching every
    other FIX's dry-run contract in this file (observe only, touch nothing)."""
    anchor_raw = (m.get("metadata") or {}).get(GRW_STATUS_ANCHOR_KEY, "")
    age, needs_write = gate_status_anchor_verdict(anchor_raw, cur_status, now)
    if needs_write and not GRW_DRY_RUN:
        sh(["bd", "-C", CITY, "update", bead_id, "--set-metadata",
            "%s=%s@%d" % (GRW_STATUS_ANCHOR_KEY, cur_status, int(now))], timeout=20)
    return age


def set_gate_status_py(bead_id, new_status):
    """Python mirror of the shell set_gate_status (byte-for-byte SEMANTICS, ga-jhyu):
    strip EVERY gate-status:* label currently on the bead, then add exactly the one
    target — so a bead never leaks two gate-status labels (observed live: done+failed,
    passed+superseded). Best-effort; never raises.

    ga-i0n83: the ADD runs BEFORE the removes (mirrors the shell twin's fix in
    quality-gate-guard.sh's set_gate_status). The old remove-then-add order left a
    window where a crash/Dolt-hiccup between the two bd calls dropped a bead to
    ZERO gate-status:* labels — unreachable by construction (ga-5jyo8: invisible
    to every --label-any gate-status:{...} query, undetected for days). Add-first
    means an interrupted transition can at worst leave two labels (old+new) —
    still selected by every query, and the exact shape this function already
    tolerates/cleans up on its next successful run."""
    if not bead_id:
        return
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "show", bead_id, "--json"])  # ga-h199q
    cur = []
    try:
        j = json.loads(r.stdout) if (r and r.returncode == 0) else None
        row = (j[0] if isinstance(j, list) and j else j) or {}
        cur = [l for l in (row.get("labels") or []) if str(l).startswith("gate-status:")]
    except Exception:
        cur = []
    sh(["bd", "-C", CITY, "label", "add", bead_id, "gate-status:%s" % new_status, "-q"])
    for lbl in cur:
        if lbl == "gate-status:%s" % new_status:
            continue
        sh(["bd", "-C", CITY, "label", "remove", bead_id, lbl, "-q"])


def _bead_is_open(bead_id):
    """True/False if a bead is open; None on query failure (caller fail-safe)."""
    if not bead_id:
        return None
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "show", bead_id, "--json"])  # ga-h199q
    if not r or r.returncode != 0:
        return None
    try:
        j = json.loads(r.stdout)
        row = (j[0] if isinstance(j, list) and j else j) or {}
        return row.get("status") != "closed"
    except Exception:
        return None


def _bead_labels(bead_id):
    """A bead's label list ([] on failure) — used by FIX 5's per-marker stranded cap."""
    if not bead_id:
        return []
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "show", bead_id, "--json"])  # ga-h199q
    if not r or r.returncode != 0:
        return []
    try:
        j = json.loads(r.stdout)
        row = (j[0] if isinstance(j, list) and j else j) or {}
        return row.get("labels") or []
    except Exception:
        return []


def _bead_row(bead_id):
    """A bead's full JSON row ({} on failure/missing) — used by FIX 3's post-kill
    recovery (ga-pp5vh) to fetch a single marker for _requeue_or_escalate_review_marker
    outside a list query (FIX 6 gets its `m` from a list row already; FIX 3 only has a
    marker_id parsed out of the gate-run's description, so it needs its own fetch)."""
    if not bead_id:
        return {}
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "show", bead_id, "--json"])  # ga-h199q
    if not r or r.returncode != 0:
        return {}
    try:
        j = json.loads(r.stdout)
        return (j[0] if isinstance(j, list) and j else j) or {}
    except Exception:
        return {}


_RIG_PATHS = {"ts": 0.0, "map": {}, "by_prefix": {}}


def _rig_paths():
    """{rig_name: repo_path} from `gc rig list`, cached ~10min. A marker's source
    bead lives in its RIG store, not HQ, so resolving 'is the source bead closed'
    needs the rig path (mirrors gatefix-deadworker-recovery). {} on failure."""
    if time.time() - _RIG_PATHS["ts"] < 600 and _RIG_PATHS["map"]:
        return _RIG_PATHS["map"]
    r = sh(["gc", "--city", CITY, "rig", "list", "--json"])
    m, mp = {}, {}
    try:
        j = json.loads(r.stdout) if (r and r.returncode == 0) else {}
        for rg in (j.get("rigs", []) if isinstance(j, dict) else []):
            nm, p, pfx = rg.get("name"), rg.get("path"), rg.get("prefix")
            if nm and p:
                m[nm] = p
            if pfx and p:
                mp[pfx] = p
    except Exception:
        m, mp = {}, {}
    if m:
        _RIG_PATHS["map"] = m
        _RIG_PATHS["by_prefix"] = mp
        _RIG_PATHS["ts"] = time.time()
    return _RIG_PATHS["map"]


def _bead_id_prefix(bead_id):
    """Rig-prefix segment of a bead ID ('wa-10srb' -> 'wa', 'ga-wisp-me6y20' ->
    'ga' — split on the FIRST hyphen only), or '' if bead_id is falsy or has no
    hyphen. Pure (unit-tested); feeds _rig_path_by_prefix's ga-c1s8 fallback."""
    if not bead_id or "-" not in bead_id:
        return ""
    return bead_id.split("-", 1)[0]


def _rig_path_by_prefix(prefix):
    """repo_path for a rig's bead-ID prefix (e.g. 'wa' -> whatsapp_automation's
    path), from the same `gc rig list` fetch _rig_paths() caches. Fallback
    source-bead-store resolution for markers with no bead-rig: label: markers
    sourced from non-HQ rigs are NOT reliably labeled with their rig (ga-c1s8 —
    marker ga-wisp-me6y20, source wa-10srb, had no bead-rig: label at all, so
    _source_bead_state could only ever check the HQ store, always failed to
    resolve the source bead, and silently bypassed the needs-human requeue
    carve-out — the dispatcher's circuit-break and grw's requeue ping-ponged
    until the oscillation cap tripped). None if prefix is empty/unknown."""
    if not prefix:
        return None
    _rig_paths()  # ensure cache populated/fresh (same TTL, same fetch)
    return _RIG_PATHS["by_prefix"].get(prefix)


def _source_bead_state(bead_id, rig_name=""):
    """(resolved, closed, needs_human) for a marker's source bead. Tries HQ first,
    then the bead's rig store — from rig_name (the marker's bead-rig: label) if
    given, else derived from the bead ID's own prefix (ga-c1s8 fallback: that
    label is only ever set for HQ-native sources, so a non-HQ-rig-sourced marker
    with no label would otherwise never resolve). resolved=False on any failure →
    the caller treats the source as UNKNOWN and proceeds to requeue (fail toward
    recovery; the dispatcher re-validates the branch, and the oscillation cap
    bounds a bad requeue)."""
    if not bead_id:
        return (False, False, False)
    rigp = (_rig_paths().get(rig_name) if rig_name else None) or _rig_path_by_prefix(_bead_id_prefix(bead_id))
    tries = [[CITY]]
    if rigp and rigp != CITY:
        tries.append([rigp])
    for st in tries:
        r = sh(["bash", BD_LIST_CACHED, "-C", st[0], "show", bead_id, "--json"])  # ga-h199q
        if not r or r.returncode != 0:
            continue
        try:
            j = json.loads(r.stdout)
            row = (j[0] if isinstance(j, list) and j else j) or {}
        except Exception:
            continue
        if not row or not row.get("id"):
            continue
        closed = (row.get("status") == "closed")
        nh = any(str(l).startswith("gate:needs-human") for l in (row.get("labels") or []))
        return (True, closed, nh)
    return (False, False, False)


def _source_bead_has_author_fields(bead_id, rig_name=""):
    """True if a marker's source bead has assignee, created_by, or owner set — the
    same three fields quality-gate-dispatcher.sh Step 3 falls back to once a marker's
    OWN gate.submitted_by metadata is absent (FIX 7, ga-y1kk). A lightweight 'is there
    anything to work with' probe — NOT a re-implementation of the dispatcher's full
    derivation (adhoc-suffix stripping, wa-worker routing, etc. stay the dispatcher's
    sole authoritative job); this only decides whether a requeue is worth attempting.
    False on any query failure (fail-safe: never treat an unreadable bead as
    author-bearing, which would wrongly justify a requeue)."""
    if not bead_id:
        return False
    rigp = (_rig_paths().get(rig_name) if rig_name else None) or _rig_path_by_prefix(_bead_id_prefix(bead_id))
    tries = [CITY] + ([rigp] if (rigp and rigp != CITY) else [])
    for st in tries:
        r = sh(["bash", BD_LIST_CACHED, "-C", st, "show", bead_id, "--json"])  # ga-h199q
        if not r or r.returncode != 0:
            continue
        try:
            j = json.loads(r.stdout)
            row = (j[0] if isinstance(j, list) and j else j) or {}
        except Exception:
            continue
        if not row or not row.get("id"):
            continue
        return bool(row.get("assignee") or row.get("created_by") or row.get("owner"))
    return False


def _source_review_state(bead_id, rig_name=""):
    """(resolved, closed, has_reviewing, store) for a marker's source bead — ONE read,
    used by FIX 4 both to decide (close-source-done vs clear-stale-reviewing) and to know
    WHICH store to clear the label in (the source lives in its RIG, not HQ). resolved=
    False on any failure → FIX 4 fail-safe keeps the marker untouched.

    ga-i0n83: rig resolution now falls back to _rig_path_by_prefix (matching
    _source_bead_state's strategy) when rig_name is empty/unrecognized — a
    non-HQ-rig source is "NOT reliably labeled with their rig" (ga-c1s8), so
    without this fallback a marker missing/wrong on bead-rig: silently resolved
    HERE (fail-safe 'keep') while _source_bead_state — called separately by FIX 4
    for the needs_human signal — WOULD have resolved it. That mismatch gated the
    whole verdict on the weaker of the two reads, making park-source-needs-human
    unreachable for exactly the marker shape most likely to need it."""
    if not bead_id:
        return (False, False, False, CITY)
    rigp = (_rig_paths().get(rig_name) if rig_name else None) or _rig_path_by_prefix(_bead_id_prefix(bead_id))
    tries = [CITY] + ([rigp] if (rigp and rigp != CITY) else [])
    for st in tries:
        r = sh(["bash", BD_LIST_CACHED, "-C", st, "show", bead_id, "--json"])  # ga-h199q
        if not r or r.returncode != 0:
            continue
        try:
            j = json.loads(r.stdout)
            row = (j[0] if isinstance(j, list) and j else j) or {}
        except Exception:
            continue
        if not row or not row.get("id"):
            continue
        labs = row.get("labels") or []
        return (True, row.get("status") == "closed", "gate:reviewing" in labs, st)
    return (False, False, False, CITY)


def _branch_merged_state(branch, rig_name=""):
    """Classify a marker's branch vs the rig's origin/main — the TRUTH about whether the
    work landed (a source bead being closed does NOT prove it, ga-w5agg/ga-d2jil):
      'merged'   — origin/<branch> is an ancestor of origin/main (landed).
      'unmerged' — origin/<branch> exists but is NOT an ancestor (STRANDED — fix pending).
      'missing'  — git ACTUALLY RAN and confirmed no such branch exists on origin
                   (abandoned/renamed → marker is truly moot).
      'unknown'  — fetch failed, or a git subprocess couldn't be confirmed to have run
                   (sh() returned None on exception/timeout), or rig unresolved → caller
                   MUST NOT treat as done (fail-safe).
    GATE-FEEDBACK (ga-7b19e attempt 2 FAIL): sh() returning None (subprocess exception/
    timeout) on the rev-parse call used to fall into the SAME branch as a confirmed-
    absent ref (returncode != 0) — inconsistent with the merge-base check 4 lines below,
    which already treated its own sh()-returns-None case as 'unknown'. Under this city's
    documented load (Dolt-hot, 100+ concurrent worktrees sharing git state) a transient
    subprocess failure is not hypothetical. Every sh() result is now checked for None
    before its returncode is read, and a failed/timed-out `fetch` short-circuits to
    'unknown' before rev-parse even runs — a stale local view must never stand in for a
    freshly confirmed one.
    Bounded git ops in the branch's rig repo (or HQ if rig unresolved)."""
    if not branch:
        return "unknown"
    repo = (_rig_paths().get(rig_name) if rig_name else None) or CITY
    fetch = sh(["git", "-C", repo, "fetch", "origin", "--quiet"], timeout=30)
    if fetch is None or fetch.returncode != 0:
        return "unknown"
    ex = sh(["git", "-C", repo, "rev-parse", "--verify", "-q", "origin/%s^{commit}" % branch], timeout=15)
    if ex is None:
        return "unknown"
    if ex.returncode != 0 or not (ex.stdout or "").strip():
        return "missing"
    anc = sh(["git", "-C", repo, "merge-base", "--is-ancestor",
              "origin/%s" % branch, "origin/main"], timeout=15)
    if anc is None:
        return "unknown"
    if anc.returncode == 0:
        return "merged"
    if anc.returncode == 1:
        return "unmerged"
    return "unknown"


def orphan_marker_verdict(age_sec, min_sec, resolved, source_closed, source_reviewing,
                          branch_state="unknown", source_needs_human=False):
    """PURE decision (no I/O, unit-tested) for FIX 4, on a gate-status:queued marker:
      'close-source-done'      — source CLOSED **and the branch actually merged** (or is
                                 gone) → the marker is moot; close it (phantom depth).
      'recover-stranded'       — source CLOSED but the branch EXISTS and is NOT merged →
                                 a FALSE close (the sling-task-janitor closes fix-task
                                 beads as 'orphan' without the branch merging, which used
                                 to make FIX 4 false-close the marker as 'merged' and
                                 STRAND a complete fix — ga-w5agg/ga-d2jil 2026-07-02).
                                 Re-land it, NEVER close.
      'park-source-needs-human'— source still OPEN but carries an explicit human-park
                                 signal (gate:needs-human*) → NOT covered by
                                 close-source-done (source isn't closed) — the marker was
                                 previously left sitting in gate-status:queued/ready/
                                 claimed FOREVER, silently counted as phantom "in gate"
                                 depth by the painel/dispatcher (ga-i0n83: "source
                                 PARKEADO needs-rebase-cleanup" case). Park the marker
                                 (gate-status:parked-needs-human — the SAME terminal
                                 status FIX 6 already uses for the analogous
                                 dead-reviewer-cap escalation) so it stops being counted
                                 as active-in-gate. NEVER touch the source's own label —
                                 it's the veto (doctrine: never strip veto-dispatch
                                 labels); resuming happens by re-submitting a fresh gate
                                 marker once a human resolves the park (the same recovery
                                 path quality-gate-guard.sh Step 5a already documents for
                                 its own parked-needs-human markers).
      'clear-stale-reviewing'  — source OPEN + carries gate:reviewing while the marker
                                 sits QUEUED (contradictory) → leaked label; clear it.
      'wait'                   — younger than min_sec.
      'keep'                   — source unreadable / branch state unknown (fail-safe) or
                                 nothing to do — NEVER close on a can't-verify.
    branch_state ∈ {'merged','unmerged','missing','unknown'}: a source being closed does
    NOT prove the work landed — the branch's ancestry vs origin/main is the truth.
    source_needs_human takes priority over source_reviewing when both are true (mirrors
    the ga-c1s8 circuit-break carve-out precedence already used by FIX 2/5/9: an explicit
    human park always wins over a merely-stale automatic signal)."""
    if age_sec < min_sec:
        return "wait"
    if not resolved:
        return "keep"
    if source_closed:
        if branch_state in ("merged", "missing"):
            return "close-source-done"   # truly landed, or abandoned (no branch) → close phantom
        if branch_state == "unmerged":
            return "recover-stranded"    # real branch, not merged → stranded fix, never false-close
        return "keep"                    # unknown → fail-safe, NEVER false-close as 'merged'
    if source_needs_human:
        return "park-source-needs-human"
    if source_reviewing:
        return "clear-stale-reviewing"
    return "keep"


def _session_index(sessions):
    """{identifier: session-dict} across every name field a verdict-bead assignee
    could carry (session_name/name/alias/agent_name/id — verified equal live)."""
    idx = {}
    for s in (sessions or []):
        for k in ("session_name", "name", "alias", "agent_name", "id"):
            v = s.get(k)
            if v:
                idx[str(v)] = s
    return idx


def _reviewer_assignee_identifier(s):
    """The identifier a verdict bead's --assignee actually carries for a single
    reviewer session dict `s` — same precedence as _session_index() above
    (session_name/name/alias/agent_name, verified equal live), falling back to
    the session's internal `id` only when none of those name fields are present
    (never worse than passing id outright). gate-feedback ga-8rx980 (this bead,
    ga-krfgc): reap_frozen_reviewers used to pass s.get("id") directly into
    _verdict_timeout_minutes_for_session, which is NEVER what a verdict bead is
    actually assigned to for a real gate-reviewer session — the lookup silently
    returned zero rows every time. Factored out (rather than left inline at the
    call site) so this precedence is unit-tested on its own, independent of the
    two-hop bd lookup it feeds."""
    return (s.get("session_name") or s.get("name") or s.get("alias")
            or s.get("agent_name") or s.get("id"))


def _any_reviewer_active(sessions, names):
    """True if ANY of a run's reviewer sessions (by verdict-bead assignee name) is
    state=='active' (the authoritative session-manager liveness signal — NOT a
    session-id proc grep, which is unreliable because a reviewer's claude cmdline
    carries no session id). False if all non-active/absent. None if the session
    list is unavailable → caller fail-safe SKIPS (a gc/Dolt outage can never
    become a blind reaper)."""
    if sessions is None:
        return None
    if not names:
        return False
    idx = _session_index(sessions)
    for nm in names:
        s = idx.get(str(nm))
        if s and not s.get("closed") and str(s.get("state", "")).lower() == "active":
            return True
    return False


def _gate_run_rows(run_id):
    """Every bead labelled gate-run:<run_id> (the run's verdict beads), as [{id, status, assignee, updated_at}] — or None when the read
    did NOT answer. [] is a real answer ("no verdict bead"); None is "could not read" and every caller must treat it as unknown, never
    as []. (ga-nvd46nx.1)

    Straight from the label index (`bd sql`), not `bd list -l gate-run:<id>`: bd answers that with one hydrate query that LEFT JOINs
    `leases` and GROUP BYs the WHOLE labels / dependencies / comments tables before the label filter reaches them (hq: 59,670 issues,
    233,612 labels). Measured 09/12: 8-10 s per call on a quiet server and past the 30 s read_timeout under 9 wa-workers — and this
    reader runs once per in-flight run per cycle. Same visibility as the `--all --include-infra --limit 0` it replaces: every status, and
    the ephemeral pair (`wisps` / `wisp_labels`) too. Same shape as gate-verdict-query.lib.sh (the dispatcher's twin of this read).

    The run id is spliced into SQL text, so only a plain bead id may get there (else None, nothing sent). `bd sql --json` prints its
    ERROR ENVELOPE on stdout, so the answer is trusted only after rc 0 AND the row shape (id + status are strings) are checked."""
    rid = run_id if isinstance(run_id, str) else ""
    if not rid or not all(c.isalnum() or c in "._-" for c in rid) or not rid.isascii():
        return None
    q = ("SELECT l.issue_id AS id, i.status AS status, i.assignee AS assignee, i.updated_at AS updated_at "
         "FROM labels l JOIN issues i ON i.id = l.issue_id WHERE l.label = 'gate-run:%s' "
         "UNION ALL "
         "SELECT l.issue_id AS id, i.status AS status, i.assignee AS assignee, i.updated_at AS updated_at "
         "FROM wisp_labels l JOIN wisps i ON i.id = l.issue_id WHERE l.label = 'gate-run:%s' "
         "ORDER BY id" % (rid, rid))
    r = sh(["bd", "-C", CITY, "sql", "--json", q], timeout=40)
    if not r or r.returncode != 0:
        return None
    try:
        rows = json.loads(r.stdout)
    except Exception:
        return None
    if not isinstance(rows, list):
        return None
    for row in rows:
        if not (isinstance(row, dict) and isinstance(row.get("id"), str) and isinstance(row.get("status"), str)):
            return None
    return rows


def _run_verdicts(run_id):
    """(reviewer_names:set, delivered:int, total:int, last_delivered_epoch:float|None)
    for a gate-run's verdict beads (label gate-run:<id>). delivered = CLOSED verdict
    beads (a closed verdict bead = a verdict was recorded; open/in_progress =
    pending). last_delivered_epoch = the newest `updated_at` among the CLOSED
    verdict beads — a proxy for when the LAST verdict was delivered (the anchor
    FIX5's stranded-run check needs; ga-5t5w), or None if nothing has been
    delivered yet or no closed row parsed. Returns (set(), -1, -1, None) on query
    failure so the caller fail-safe skips."""
    # Every status and the ephemeral beads too (Mayor, 07/08: a run with a delivered verdict looked like it had none when INFRA beads
    # were hidden, and the caller concluded "the reviewer vanished") — _gate_run_rows reads both, from the label index (ga-nvd46nx.1).
    rows = _gate_run_rows(run_id)
    if rows is None:
        return (set(), -1, -1, None)
    names, delivered = set(), 0
    last_delivered = None
    for row in rows:
        a = row.get("assignee")
        if a:
            names.add(a)
        if row.get("status") == "closed":
            delivered += 1
            e = _iso_epoch(row.get("updated_at"))
            if e is not None and (last_delivered is None or e > last_delivered):
                last_delivered = e
    return (names, delivered, len(rows), last_delivered)


def _run_pending_reviewers(run_id):
    """Set of reviewer names with a NOT-yet-closed (pending) verdict bead on a
    gate-run (label gate-run:<id>) — the subset of _run_verdicts' names that have NOT
    delivered yet. Used by FIX 3's post-kill recovery (ga-pp5vh) to tell whether a
    just-killed reviewer was the run's SOLE pending one. None on query failure
    (fail-safe: caller never supersedes on unreadable state)."""
    # Same read as _run_verdicts (every status, ephemeral beads included): the label index, not `bd list` (ga-nvd46nx.1).
    rows = _gate_run_rows(run_id)
    if rows is None:
        return None
    pending = set()
    for row in rows:
        if row.get("status") != "closed":
            a = row.get("assignee")
            if a:
                pending.add(a)
    return pending


def _close_pending_verdicts_for_run(rid, reason, context):
    """ga-9as9h: after a run is superseded, close any of its STILL-OPEN verdict
    beads (label gate-run:<rid>, status != closed). Without this, a superseded
    run leaves its pending verdict bead(s) open AND still assigned to whatever
    reviewer session was working them. If that session outlives the supersede
    (a `gc session kill` that doesn't actually terminate it — e.g. it was
    blocked at an interactive wall, not truly dead — or gets revived under the
    SAME name later), its OWN startup/poll only ever checks its OWN assigned
    in_progress work (`gc bd list --assignee=$GC_SESSION_NAME ...`); finding
    the stale verdict bead still open+assigned, it resumes reviewing a run
    that can never land a verdict again — while the run that actually needs a
    reviewer sits at zero. MEASURED LIVE (2026-08-10): a source-bead's gate
    went through 3 superseded-run cycles; two reviewer sessions each burned a
    full review on a dead run's verdict bead (closed with a verdict nobody
    could use) before a human noticed and manually repointed one by hand.

    This makes supersede's aftermath safe regardless of WHY the session was
    classified frozen/hung — including a misclassification (e.g. a session
    blocked at a weekly-quota /login wall, which looks exactly like 'active
    but silent' to the frozen-reviewer check; this was ga-9as9h's own trigger,
    9 sessions at once). Closing the verdict bead is idempotent: if the stale
    session eventually does resume and tries to comment/close it anyway, that
    lands on an already-closed bead — inert, not destructive or duplicating
    (the dispatcher only ever finalizes OPEN gate-status:running runs, and
    this run is already superseded+closed by the caller before we get here).

    Deliberately does NOT try to repoint the freed reviewer identity onto a
    replacement run's verdict bead. The dispatcher already has exactly this
    repoint pattern WITHIN one run's live dispatch (respawn_reviewer_slot +
    assign_verdict_bead_verified, ga-vdurb) — reusing it ACROSS runs here
    would mean threading a specific session name into the next dispatch
    cycle, risking a second reviewer racing the same bead if the repoint and
    a fresh spawn both land. Reclaim alone already satisfies the
    supersede-must-not-strand-a-live-session requirement: the freed identity
    becomes an ordinary idle pool slot, available the next time this watchdog
    or the dispatcher needs one — slower than a live repoint (~210s spawn vs
    the ~seconds a manual repoint took) but simple and race-free. Recorded
    here as the deliberate tradeoff call, not an oversight.

    Best-effort; never raises (mirrors every other mutating helper in this
    file — a bug here must not turn a successful supersede into an unhandled
    sweep exception). Returns the list of verdict-bead ids closed."""
    closed = []
    if not GRW_ENABLED or not GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED:
        return closed
    if not rid:
        return closed
    rows = _gate_run_rows(rid)  # ga-nvd46nx.1 — same read as _run_pending_reviewers
    if rows is None:
        # ga-9as9h self-audit: a query FAILURE and "queried fine, nothing open"
        # both return [] below — that collapse is safe (both mean "close
        # nothing"), but silent for the failure case would hide it from
        # anyone reading the sweep log trying to explain why a stale verdict
        # WASN'T reclaimed. Print, matching this file's own convention for
        # every other fail-safe query skip (e.g. reap_hung_runs' "gate-run
        # query unavailable — fail-safe skip").
        print("[watchdog] %s: gate-run:%s verdict query failed — fail-safe skip (no blind close)"
              % (context, rid), flush=True)
        return closed
    for row in rows:
        vid = row.get("id")
        if not vid or row.get("status") == "closed":
            continue
        if GRW_DRY_RUN:
            print("[watchdog] %s DRY would close pending verdict bead=%s (run=%s superseded) — %s"
                  % (context, vid, rid, reason), flush=True)
            _recovery_ledger("would_close_pending_verdict",
                             {"run": rid, "verdict": vid, "context": context, "dry_run": True})
            continue
        # ga-o2dlg8: this watchdog's own actor resolves to "automation" (see
        # BD_ACTOR in the launchd plist), which never matches a verdict
        # bead's assignee (a per-session name like gate-reviewer-adhoc-XXXX)
        # — bd close's ownership guard refuses that deterministically, every
        # time, unless --force is passed (the guard's own error message
        # names --force as the override). Confirmed safe by this function's
        # own docstring: closing an already-superseded run's verdict bead is
        # idempotent, never destructive. --force also bypasses the
        # pinned/unsatisfied-gates checks bd close --help documents, but
        # neither applies to a quality-gate-verdict bead.
        cr = sh(["bd", "-C", CITY, "close", vid, "--force", "-r",
                 "verdict moot: run %s superseded (grw %s verdict-reclaim, ga-9as9h)" % (rid, context)], timeout=25)
        if cr and cr.returncode == 0:
            # ga-o2dlg8: only claim success — in the comment, the ledger,
            # and the caller's `closed` list — AFTER the close is verified.
            # The prior version posted this comment unconditionally BEFORE
            # attempting the close, so every deterministic close failure
            # above left a bead thread narrating "Closing this verdict
            # bead" in present tense while the bead sat in_progress forever
            # — the exact shape ga-1pej8n's half of this bug named ("code
            # announces success without verifying it").
            sh(["bd", "-C", CITY, "comment", vid,
                "gate-recovery-watchdog %s: %s. Closed this verdict bead — its run %s is superseded and can never land a usable verdict; nobody should keep working it. (ga-9as9h)"
                % (context, reason, rid)], timeout=25)
            closed.append(vid)
            _recovery_ledger("close_pending_verdict_on_supersede", {"run": rid, "verdict": vid, "context": context})
        else:
            # ga-o2dlg8: symmetric with this function's existing query-failure
            # fail-safe prints above — a close failure must be as visible in
            # the sweep log/ledger as a query failure already is, not silent.
            stderr_snip = ((cr.stderr or "") if cr else "(sh() returned None — exception or timeout)")[:300]
            print("[watchdog] %s: gate-run:%s verdict=%s CLOSE FAILED (returncode=%s): %s"
                  % (context, rid, vid, (cr.returncode if cr else "N/A"), stderr_snip), flush=True)
            _recovery_ledger("close_pending_verdict_on_supersede_FAILED",
                             {"run": rid, "verdict": vid, "context": context,
                              "returncode": (cr.returncode if cr else None),
                              "stderr": stderr_snip})
    if closed:
        print("[watchdog] %s: closed %d pending verdict bead(s) for superseded run=%s: %s"
              % (context, len(closed), rid, ",".join(closed)), flush=True)
    return closed


def hung_run_verdict(age_sec, hang_sec, n_verdict_beads, n_delivered,
                     reviewer_active, delivered_after_resample):
    """PURE decision: should a gate-status:running gate-run be reaped as HUNG?
    Returns 'reap' or 'skip:<reason>'. Ordered fail-SAFE — every branch that could
    be a genuinely-working (just slow) review returns skip:

      skip:young            — younger than REVIEW_HANG_MINUTES (a real review takes 9+m)
      skip:verdict-query-failed — could not read verdict beads (never reap blind)
      skip:not-a-review-run — 0 verdict beads on an open gate-status:running run. Before
                              ga-f1ngu this was usually the guard's CLAIM-time tracking
                              bead (mislabeled gate-status:running); that bead is now
                              gate-status:claimed and _open_running_runs() never returns
                              it at all. This branch now means the DISPATCHER's own real
                              run bead was created but died before Step 7 ever spawned a
                              reviewer — leave it to the guard's Vector B reconcile
                              (reconcile_zero_verdict_run_action), which handles this
                              case identically regardless of which side created the bead
      skip:producing        — >=1 verdict already delivered → reviewers ARE working
      skip:liveness-unknown — session list unavailable → never reap blind
      skip:reviewer-active  — a reviewer session is state=active → working, not hung
      skip:verdict-landed   — a verdict landed between the two samples → working
      reap                  — old AND a real review run AND 0 delivered AND the reviewer
                              is dead/idle SUSTAINED across both samples.
    """
    if age_sec <= hang_sec:
        return "skip:young"
    if n_verdict_beads < 0:
        return "skip:verdict-query-failed"
    if n_verdict_beads == 0:
        return "skip:not-a-review-run"
    if n_delivered > 0:
        return "skip:producing"
    if reviewer_active is None:
        return "skip:liveness-unknown"
    if reviewer_active:
        return "skip:reviewer-active"
    if delivered_after_resample and delivered_after_resample > 0:
        return "skip:verdict-landed"
    return "reap"


def error_requeue_verdict(age_sec, threshold_sec, source_resolved, source_closed,
                          source_needs_human, requeue_count, max_attempts,
                          branch_state="unknown", guard_refused=False, guard_rejection="none"):
    """PURE decision for a gate-status:error marker. Returns:
      close:guard-refused    — the marker carries a gate-guard:refused* label: a GUARD said no on
                               purpose (e.g. E11 diff cap). Never requeued — a requeue sends the
                               refused diff to review without the guard (measured: ga-h3cje3,
                               27/09, refused 08:27, requeued 08:38, merged 08:48). Closed after
                               the grace period; the builder resubmits with /gate-done.
      close:source-done      — the source bead is CLOSED **and branch_state confirms
                               the work actually landed (merged) or the branch is gone
                               (missing)** → the marker is a leftover; close it, do NOT
                               requeue (checked FIRST, before the age gate: a done
                               marker never waits). A closed source bead ALONE does NOT
                               prove this (ga-hckn3 — the textually identical gap FIX 7's
                               deferred_requeue_verdict had before ga-gd706): the normal
                               dog-self-closes-its-sling-bead-on-submission doctrine
                               closes the source immediately after /gate-done, regardless
                               of whether a reviewer ever ran. Same discipline as FIX 4's
                               orphan_marker_verdict (ga-w5agg/ga-d2jil) and FIX 7's
                               post-ga-gd706 deferred_requeue_verdict — branch_state is
                               the truth, a closed source is not.
      skip:young             — in error < threshold; let a transient self-clear first
      skip:parked-needs-human— source bead carries gate:needs-human (ga-acb permanent
                               park) → deliberately awaiting a human; never requeue
      escalate:guard-rejected— guard_rejection == 'rejected': the guard's own comment on the
                               marker says it rejected it (invalid/unsafe field values,
                               coherence, base-test, bash-3.2 — ga-hp4wrx). That is a decision
                               about THIS marker's content, not a transient: nothing changes
                               by itself, so a requeue only burns attempts and hands the
                               marker to the dispatcher, which never re-runs the guard's
                               checks. Tell the author once; do not requeue. Also wins over
                               'oscillating' once the budget is spent — the real reason beats
                               a "keeps re-erroring" page.
      hold:rejection-unknown — guard_rejection == 'unknown': the marker's comments could not be
                               read, so "did the guard reject it?" has no answer. Inert (no
                               requeue) + alarm, never a guess in the permissive direction.
      escalate:oscillating   — already requeued max_attempts times and it keeps
                               re-erroring → stop the infinite loop, page the Mayor
      requeue                — genuinely stuck transient error → error→queued. Also the
                               recovery path when the source is CLOSED but branch_state
                               is 'unmerged' (real stranding) or 'unknown' (can't verify)
                               — falls through to here instead of closing, same as FIX 7's
                               post-ga-gd706 fall-through.
    branch_state ∈ {'merged','unmerged','missing','unknown'} (ga-hckn3, porting ga-gd706's
    fix shape from FIX 7): only decides the outcome when source_resolved and
    source_closed are both True — the sole case where 'closed' could lie about 'done'.
    'unmerged' (real stranding) and 'unknown' (can't verify — fail-safe default) both
    fall through to the age/needs-human/oscillation handling below instead of closing;
    NEVER false-close a marker whose branch hasn't actually landed.
    guard_rejection ∈ {'none','rejected','unknown'} (ga-hp4wrx) is the three-state answer to
    "does the marker carry a guard rejection comment?": has it / doesn't have it / couldn't
    read it. Default 'none' = the pre-ga-hp4wrx behavior, for callers that never read comments.
    """
    if source_resolved and source_closed and branch_state in ("merged", "missing"):
        return "close:source-done"
    if age_sec <= threshold_sec:
        return "skip:young"
    if guard_refused:
        return "close:guard-refused"
    if source_resolved and source_needs_human:
        return "skip:parked-needs-human"
    if guard_rejection == "rejected":
        return "escalate:guard-rejected"
    if guard_rejection == "unknown":
        return "hold:rejection-unknown"
    if requeue_count >= max_attempts:
        return "escalate:oscillating"
    return "requeue"


def deferred_requeue_verdict(age_sec, threshold_sec, source_resolved, source_closed,
                             source_needs_human, has_derivable_author, attempts, max_attempts,
                             branch_state="unknown"):
    """PURE decision for a gate-status:deferred marker (FIX 7, ga-y1kk). A marker lands
    here when the dispatcher's/guard's own AUTHOR-derivation fail-safe could not resolve
    AUTHOR and nothing else ever re-reads gate-status:deferred. Unlike FIX 2's transient
    gate-status:error, a blind requeue is unlikely to help — the marker got stuck
    BECAUSE no author field resolved, so it only requeues once the source actually has
    something to derive from. Returns:
      close:source-done      — source CLOSED **and branch_state confirms the work
                               actually landed (merged) or the branch is gone
                               (missing)** → close, don't requeue. A closed source
                               bead ALONE does not prove this (ga-gd706): the normal
                               dog-self-closes-its-sling-bead-on-submission doctrine
                               closes the branch-embedded source immediately after
                               /gate-done, regardless of whether a reviewer ever ran
                               — and a marker only reaches gate-status:deferred
                               BECAUSE authorship couldn't be verified in the first
                               place, so "source closed" is the common case here, not
                               a rare one. Same discipline as FIX 4's
                               orphan_marker_verdict (ga-w5agg/ga-d2jil) — branch_state
                               is the truth, a closed source is not.
      skip:young             — deferred < threshold; give gate.submitted_by (written by a
                               human/automation doing a partial manual recovery) or the
                               source bead's own fields time to land before we intervene
      skip:parked-needs-human— source carries gate:needs-human → deliberately parked
      requeue                — has_derivable_author is True (the marker's own
                               gate.submitted_by, set by a partial manual recovery,
                               counts on its own — it does NOT require source_resolved;
                               that's exactly the ga-wisp-5zki27 scenario this fix exists
                               for) → worth another dispatcher pass (it re-derives AUTHOR
                               itself). Also the recovery path when the source is CLOSED
                               but branch_state is 'unmerged' or 'unknown' (ga-gd706
                               stranding, or a git check that couldn't run) — falls
                               through to here instead of closing.
      escalate:oscillating   — attempts exhausted while author WAS derivable (the
                               dispatcher keeps re-deferring for some other reason) →
                               stop looping, page a human
      close:unresolvable     — attempts exhausted while the source was NEVER resolvable
                               or never grew a derivable author (ga-y1kk: "bead também
                               sumiu") → genuinely terminal; close with an explicit
                               reason instead of rotting silently
      skip:unresolvable      — not yet at max_attempts; wait for another sweep before
                               concluding it's genuinely gone (never close on one blip)
    branch_state ∈ {'merged','unmerged','missing','unknown'} (ga-gd706): only decides
    the outcome when source_resolved and source_closed are both True — the sole case
    where 'closed' could lie about 'done'. 'unmerged' (real stranding) and 'unknown'
    (can't verify — fail-safe default) both fall through to the resolvability handling
    below instead of closing; NEVER false-close a marker whose branch hasn't actually
    landed.
    """
    if source_resolved and source_closed and branch_state in ("merged", "missing"):
        return "close:source-done"
    if age_sec <= threshold_sec:
        return "skip:young"
    if source_resolved and source_needs_human:
        return "skip:parked-needs-human"
    # has_derivable_author already folds source_resolved into its own OR (the caller
    # sets it True from EITHER the marker's own gate.submitted_by OR a resolved source
    # bead's author fields) — re-ANDing source_resolved here double-counts that check
    # and wrongly denies resolvability when the source is unresolved but the marker
    # already carries gate.submitted_by (GATE-FEEDBACK ga-wisp-d9fqvt, gate_run
    # ga-y1kk attempt 1: verified false "skip:unresolvable"/"close:unresolvable" with
    # a close reason that falsely claimed gate.submitted_by was absent).
    resolvable = has_derivable_author
    if attempts >= max_attempts:
        return "escalate:oscillating" if resolvable else "close:unresolvable"
    return "requeue" if resolvable else "skip:unresolvable"


class RecoveryState:
    """Tiny in-memory state for the two direct-action features: a per-marker requeue
    counter (backs the durable grw-requeue:N label so oscillation detection survives
    even mid-process) and an escalate-once dedup so a stuck condition pages the Mayor
    at most once per back-off window."""
    def __init__(self):
        self.error_requeues = {}   # marker_id -> requeues this process has done
        self.deferred_requeues = {}  # marker_id -> FIX 7 attempts this process has done (independent budget from error_requeues)
        self.escalated = {}        # key -> last-escalation epoch
        self.orphan_gate_label_hits = {}  # (bead_id, label) -> FIX 8 consecutive-sweep count seen unreferenced
        self.guard_rejected_done = set()  # marker ids whose guard rejection the author was already told about this process (ga-hp4wrx) — covers a failed grw-guard-rejected label write

    def escalate_once(self, key, now, window=None, quiet_adjust=False):
        w = WAKE_BACKOFF_MAX_SEC if window is None else window
        last = self.escalated.get(key, 0)
        elapsed = now - last
        if quiet_adjust and last:
            # ga-mb253h: discount quiet-hours time from the re-escalation
            # clock, same pattern as production-stall-watchdog.py's
            # merge_stall() (ga-lda92s) — opt-in only, so the other 5
            # escalate_once call sites in this file (none flow-gated by the
            # admission pause) keep their exact prior behavior.
            elapsed = max(0, elapsed - quiet_hours.elapsed_adjustment(last, now, now=now))
        if elapsed < w:
            return False
        self.escalated[key] = now
        return True


def _open_running_runs():
    """[gate-run dicts] with type:quality-gate-run + gate-status:running + open.
    None on query failure (fail-safe: caller skips — never reap during a Dolt glitch)."""
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", "--all", "-l", "type:quality-gate-run",  # ga-h199q
            "-l", "gate-status:running", "--status", "open", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return None
    try:
        return json.loads(r.stdout) or []
    except Exception:
        return None


def reap_hung_runs(sessions, now, rstate, open_running_runs):
    """FIX 1: reap a HUNG gate-reviewer. For every open gate-status:running gate-run
    past REVIEW_HANG_MINUTES with 0 verdicts delivered whose reviewer session is
    dead/idle SUSTAINED across two samples, do the FULL manual reap the Mayor did by
    hand: drain the zombie reviewer session(s), supersede+close the run, and re-queue
    its marker so a fresh run reviews it. Bounded, dry-run-aware, fully fail-safe."""
    if not GRW_ENABLED or not GRW_REAP_HUNG_ENABLED:
        return
    runs = open_running_runs
    if runs is None:
        print("[watchdog] reap: gate-run query unavailable — fail-safe skip (no blind reap)", flush=True)
        return
    reaped = 0
    for run in runs:
        if reaped >= REAP_MAX_PER_SWEEP:
            break
        rid = run.get("id")
        if not rid:
            continue
        desc = run.get("description") or ""
        started = _parse_run_field(desc, "started_at")
        se = _iso_epoch(started)
        if not se:
            continue  # no parseable started_at → cannot age → fail-safe skip
        age = int(now - se)
        if age <= REVIEW_HANG_MINUTES * 60:
            continue  # too young — a real review can take 9+ min; never reap early
        names, delivered, total, _ldv = _run_verdicts(rid)
        active1 = _any_reviewer_active(sessions, names)
        v1 = hung_run_verdict(age, REVIEW_HANG_MINUTES * 60, total, delivered, active1, 0)
        if v1 != "reap":
            if GRW_DRY_RUN:
                print("[watchdog] reap DRY skip run=%s (%s) age=%dm beads=%d delivered=%d reviewers=%r"
                      % (rid, v1, age // 60, total, delivered, sorted(names)), flush=True)
            continue
        # CANDIDATE — confirm SUSTAINED-idle: re-sample liveness + verdicts after a gap.
        # A genuinely-working reviewer that blipped asleep will read active on the
        # second sample, or will have LANDED a verdict — either aborts the reap.
        time.sleep(LIVENESS_RESAMPLE_SEC)
        sessions2 = _session_list_json()
        names2, delivered2, total2, _ldv2 = _run_verdicts(rid)
        active2 = _any_reviewer_active(sessions2, names2)
        both_active = None if (active1 is None or active2 is None) else (active1 or active2)
        eff_total = total2 if total2 >= 0 else total
        eff_delivered = delivered2 if delivered2 >= 0 else delivered
        v2 = hung_run_verdict(age, REVIEW_HANG_MINUTES * 60, eff_total, eff_delivered,
                              both_active, eff_delivered)
        if v2 != "reap":
            print("[watchdog] reap: run=%s NOT reaped after resample (%s) age=%dm — fail-safe KEPT (working/slow review)"
                  % (rid, v2, age // 60), flush=True)
            continue
        marker_id = _parse_run_field(desc, "marker_id")
        source_bead = _parse_run_field(desc, "source_bead") or _label_value(run, "source-bead:")
        if GRW_DRY_RUN:
            print("[watchdog] REAP DRY-RUN would reap HUNG run=%s age=%dm 0/%d verdicts reviewers=%r → supersede+close run, drain session(s), re-queue marker=%s"
                  % (rid, age // 60, eff_total, sorted(names), marker_id), flush=True)
            _recovery_ledger("would_reap_hung_run", {"run": rid, "age_min": age // 60,
                             "verdict_beads": eff_total, "delivered": eff_delivered,
                             "reviewers": sorted(names), "marker": marker_id, "dry_run": True})
            reaped += 1
            continue
        # 1) drain the zombie reviewer session(s) — only the NON-active ones (freeing
        #    the max_active_sessions / LIVE_REVIEWERS slot the hung reviewer occupied).
        idx = _session_index(sessions2 if sessions2 is not None else sessions)
        drained = []
        for nm in names:
            s = idx.get(str(nm))
            if s and not s.get("closed") and str(s.get("state", "")).lower() != "active":
                sid = s.get("id")
                if sid:
                    sh(["gc", "session", "close", sid], timeout=20)
                    drained.append(sid)
        # 2) supersede + close the run (mirrors the dispatcher's own ga-jhyu close).
        set_gate_status_py(rid, "superseded")
        sh(["bd", "-C", CITY, "comment", rid,
            "gate-recovery-watchdog: reaped HUNG run (age=%dm, 0/%d verdicts delivered, reviewer session(s) [%s] dead/idle SUSTAINED across 2 samples %ds apart). Superseding + closing so marker %s re-reviews fresh. (grw hung-reviewer self-heal — the manual toil the Mayor did ~6x/day)"
            % (age // 60, eff_total, ",".join(sorted(names)) or "none", LIVENESS_RESAMPLE_SEC, marker_id or "unknown")], timeout=25)
        sh(["bd", "-C", CITY, "close", rid,
            "-r", "gate-run superseded: reviewer hung (grw auto-reap — 0 verdicts, dead reviewer, age %dm)" % (age // 60)], timeout=25)
        # ga-9as9h: reclaim this run's own pending verdict bead(s) too — see
        # _close_pending_verdicts_for_run's docstring. Step 1 above already
        # drains the non-active session(s), but that closes the SESSION, not
        # the verdict BEAD it was assigned — if the drain doesn't stick, or
        # the identity gets reused later, a revived session finds the stale
        # bead exactly like the FIX 3 incident this fix is named for.
        _close_pending_verdicts_for_run(
            rid,
            "its reviewer session(s) [%s] were dead/idle SUSTAINED across 2 samples and reaped by FIX 1 (0/%d verdicts delivered, age %dm)"
            % (",".join(sorted(names)) or "none", eff_total, age // 60),
            "FIX1")
        # 3) re-queue the marker (with the same carve-outs as FIX 2).
        marker_action = "no-marker"
        if marker_id:
            m_open = _bead_is_open(marker_id)
            if m_open is False:
                marker_action = "marker-already-closed"
            elif m_open is None:
                marker_action = "marker-state-unknown-skip"
            else:
                resolved, sclosed, needs_human = _source_bead_state(
                    source_bead, _label_value(run, "bead-rig:"))
                if resolved and sclosed:
                    set_gate_status_py(marker_id, "superseded")
                    sh(["bd", "-C", CITY, "close", marker_id,
                        "-r", "source bead %s closed — gate work done/abandoned; marker superseded (grw)" % source_bead], timeout=25)
                    marker_action = "closed:source-done"
                elif resolved and needs_human:
                    marker_action = "left:needs-human"
                else:
                    set_gate_status_py(marker_id, "queued")
                    sh(["bd", "-C", CITY, "comment", marker_id,
                        "gate-recovery-watchdog: re-queued (→gate-status:queued) after reaping its HUNG run %s (reviewer dead, 0 verdicts, %dm). A fresh dispatcher sweep will re-review this branch. (grw hung-reviewer self-heal)"
                        % (rid, age // 60)], timeout=25)
                    marker_action = "requeued"
        _recovery_ledger("reap_hung_run", {"run": rid, "age_min": age // 60,
                         "verdict_beads": eff_total, "delivered": eff_delivered,
                         "reviewers": sorted(names), "drained_sessions": drained,
                         "marker": marker_id, "marker_action": marker_action,
                         "source_bead": source_bead})
        notify("Gate self-heal: revisor travado reapado (run %s, %dmin, 0 vereditos) — marker %s %s. Você não precisa agir."
               % (rid, age // 60, marker_id or "?", marker_action), 3)
        print("[watchdog] REAPED hung run=%s age=%dm 0/%d verdicts reviewers=%r drained=%r marker=%s action=%s"
              % (rid, age // 60, eff_total, sorted(names), drained, marker_id, marker_action), flush=True)
        reaped += 1
    if reaped:
        print("[watchdog] reap sweep: %d hung run(s) reaped%s" % (reaped, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def stranded_verdict_verdict(age_sec, threshold_sec, delivered, total):
    """PURE decision (unit-tested) for FIX 5: should a gate-status:running run be
    RECOVERED as a STRANDED-VERDICT run — all required verdicts DELIVERED but the run
    never finalized (managing sweep died post-verdict; wa-99jug 2026-07-02)? Returns
    'recover' or 'skip:<reason>'. Fail-safe: any ambiguity → skip.

    ga-5t5w: age_sec is seconds since the LAST VERDICT was DELIVERED — never since
    the run was created. A slow-but-healthy review and a genuinely wedged finalize
    both keep a run open a long time; only recency of the last verdict tells them
    apart. Measuring from run-creation made a review that simply took 16 minutes
    indistinguishable from a dead finalizer, and this reaper discarded 11
    COMPLETE, delivered verdicts in a single day (4 escalated to a human) as a
    result. age_sec may be None when delivered==total but no delivery timestamp
    parsed — never invent a recency signal.
      skip:query-failed          verdict counts unreadable (never act blind)
      skip:not-a-run             0 verdict beads (a guard claim-tracking run, not a review)
      skip:collecting            delivered < total (a REAL in-progress review still gathering verdicts)
      skip:verdict-time-unknown  all verdicts delivered but delivery time didn't parse
      skip:young                 younger than threshold (a healthy finalize is seconds after the
                                 last verdict — wait well past so a mid-finalize run is never touched)
      recover                    total>=1 AND delivered==total AND age_sec>=threshold since the
                                 LAST verdict landed (still running, stale)
    """
    if total < 0 or delivered < 0:
        return "skip:query-failed"
    if total == 0:
        return "skip:not-a-run"
    if delivered < total:
        return "skip:collecting"
    if age_sec is None:
        return "skip:verdict-time-unknown"
    if age_sec < threshold_sec:
        return "skip:young"
    return "recover"


def stranded_escalation_needs_human_targets(marker_id, source_bead):
    """PURE (ga-mwsg): which bead(s) must carry gate:needs-human when FIX 5's
    stranded-cap escalates. FIX 2's error_requeue_verdict skip:parked-needs-human
    carve-out reads ONLY the SOURCE bead's label (_source_bead_state), not the
    marker's — labeling just the marker leaves FIX 2 free to requeue right back
    over the escalation (observed live: marker ga-wisp-0uxxi5 escalated
    08:51:59Z, requeued by FIX 2 08:52:03Z, 4s later — the circuit breaker never
    actually broke the circuit). Marker is always labeled too (existing
    behavior — the marker's own gate-status:error is what makes it visible as
    parked); source_bead is appended only if resolvable (some marker rows lack
    one: fail-safe no-op there, not a crash)."""
    targets = [marker_id]
    if source_bead:
        targets.append(source_bead)
    return targets


def reap_stranded_verdict_runs(now, open_running_runs):
    """FIX 5: recover a STRANDED-VERDICT run (all required verdicts delivered, still
    gate-status:running, managing sweep dead). See stranded_verdict_verdict. Anchored
    on time since the LAST VERDICT was DELIVERED (ga-5t5w) — NOT run creation time;
    the run's own age conflates a slow-but-healthy review with a genuinely wedged
    finalize, which is exactly why this reaper used to supersede runs whose reviewers
    had JUST finished on time (11 delivered-and-discarded verdicts in a single day, 4
    escalated to a human, before this fix). Supersede the run + clear the source's
    stale gate:reviewing (the phantom 'em revisão') + re-queue the marker so a fresh
    sweep re-reviews and finalizes cleanly. The watchdog NEVER duplicates the
    dispatcher's merge/FAIL finalization — it hands the completed branch back to the
    gate. Per-marker cap → escalate to needs-human on repeat. No reviewer-liveness
    needed (the reviewers already delivered). Bounded, dry-run-aware, fully fail-safe
    (query failure / run finalized between samples / unparseable verdict-delivery
    time → skip)."""
    if not GRW_ENABLED or not GRW_REAP_STRANDED_ENABLED:
        return
    runs = open_running_runs
    if runs is None:
        return  # gate-run query unavailable → fail-safe skip
    acted = 0
    for run in runs:
        if acted >= REAP_MAX_PER_SWEEP:
            break
        rid = run.get("id")
        if not rid:
            continue
        desc = run.get("description") or ""
        _names, delivered, total, last_delivered = _run_verdicts(rid)
        age = int(now - last_delivered) if last_delivered is not None else None
        if stranded_verdict_verdict(age, STRANDED_RUN_MINUTES * 60, delivered, total) != "recover":
            continue
        # SUSTAINED confirm: re-read after a gap. If the run finalized (no longer open),
        # or verdict counts changed, a live sweep is handling it → abort (never race it).
        time.sleep(LIVENESS_RESAMPLE_SEC)
        if _bead_is_open(rid) is False:
            print("[watchdog] FIX5: run=%s finalized between samples — a live sweep handled it, no action" % rid, flush=True)
            continue
        _n2, delivered2, total2, last_delivered2 = _run_verdicts(rid)
        eff_delivered = delivered2 if delivered2 >= 0 else delivered
        eff_total = total2 if total2 >= 0 else total
        eff_last_delivered = last_delivered2 if last_delivered2 is not None else last_delivered
        age2 = int(now - eff_last_delivered) if eff_last_delivered is not None else None
        if stranded_verdict_verdict(age2, STRANDED_RUN_MINUTES * 60, eff_delivered, eff_total) != "recover":
            print("[watchdog] FIX5: run=%s not stranded after resample — kept (fail-safe)" % rid, flush=True)
            continue
        # recover is only reachable with a non-None age (stranded_verdict_verdict
        # returns skip:verdict-time-unknown otherwise) — age2 is safe to use below.
        age = age2
        marker_id = _parse_run_field(desc, "marker_id")
        source_bead = _parse_run_field(desc, "source_bead") or _label_value(run, "source-bead:")
        rig = _label_value(run, "bead-rig:")
        if GRW_DRY_RUN:
            print("[watchdog] FIX5 DRY would recover STRANDED run=%s age=%dm %d/%d verdicts → supersede + clear gate:reviewing + re-queue marker=%s"
                  % (rid, age // 60, delivered, total, marker_id), flush=True)
            _recovery_ledger("would_recover_stranded_run", {"run": rid, "age_min": age // 60,
                             "delivered": delivered, "total": total, "marker": marker_id, "dry_run": True})
            acted += 1
            continue
        # 1) supersede + close the stranded run.
        set_gate_status_py(rid, "superseded")
        sh(["bd", "-C", CITY, "comment", rid,
            "gate-recovery-watchdog FIX5: STRANDED-VERDICT run — %d/%d required verdicts DELIVERED but the run stayed gate-status:running %dm (managing sweep died post-verdict; SUSTAINED across 2 samples). Superseding + re-queuing marker %s so a fresh sweep re-reviews and finalizes cleanly. (the wa-99jug phantom-'em revisão' class)"
            % (delivered, total, age // 60, marker_id or "unknown")], timeout=25)
        sh(["bd", "-C", CITY, "close", rid,
            "-r", "gate-run superseded: stranded verdict (grw FIX5 — %d/%d delivered, never finalized, %dm)" % (delivered, total, age // 60)], timeout=25)
        # 2) clear the stale gate:reviewing on the source (the phantom 'em revisão').
        resolved, sclosed, reviewing, store = _source_review_state(source_bead, rig)
        cleared_reviewing = False
        if resolved and reviewing:
            sh(["bd", "-C", store, "label", "remove", source_bead, "gate:reviewing", "-q"], timeout=20)
            cleared_reviewing = True
        # 3) re-queue the marker (source-state carve-outs + per-marker stranded cap).
        marker_action = "no-marker"
        if marker_id:
            m_open = _bead_is_open(marker_id)
            if m_open is False:
                marker_action = "marker-already-closed"
            elif m_open is None:
                marker_action = "marker-state-unknown-skip"
            elif resolved and sclosed:
                set_gate_status_py(marker_id, "superseded")
                sh(["bd", "-C", CITY, "close", marker_id, "-r",
                    "source bead %s closed — gate work done; stranded marker superseded (grw FIX5)" % source_bead], timeout=25)
                marker_action = "closed:source-done"
            else:
                n = 0
                for lb in _bead_labels(marker_id):
                    m = GRW_STRANDED_LABEL_RE.match(str(lb))
                    if m:
                        n = max(n, int(m.group(1)))
                if n + 1 >= STRANDED_MAX_ATTEMPTS:
                    set_gate_status_py(marker_id, "error")
                    # ga-mwsg: also label the SOURCE bead — FIX 2's skip:parked-needs-human
                    # carve-out (error_requeue_verdict) reads ONLY the source bead's label,
                    # never the marker's; a marker-only label left FIX 2 free to requeue
                    # right back over this escalation (see stranded_escalation_needs_human_targets).
                    needs_human_targets = stranded_escalation_needs_human_targets(marker_id, source_bead if resolved else "")
                    sh(["bd", "-C", CITY, "label", "add", marker_id, "gate:needs-human", "-q"], timeout=20)
                    if len(needs_human_targets) > 1:
                        sh(["bd", "-C", store, "label", "add", source_bead, "gate:needs-human", "-q"], timeout=20)
                    sh(["bd", "-C", CITY, "comment", marker_id,
                        "gate-recovery-watchdog FIX5: stranded-verdict recovery hit the cap (%d) — this marker's run keeps delivering verdicts then failing to finalize. Escalating to gate:needs-human (%s); a human/Mayor must finalize by hand (the finalize path itself is likely broken)."
                        % (STRANDED_MAX_ATTEMPTS, "marker + source bead %s" % source_bead if len(needs_human_targets) > 1 else "marker")], timeout=25)
                    notify("Gate: marker %s estranha repetidamente (veredito entregue mas run não finaliza, %dx) — escalado p/ needs-human. Precisa de você." % (marker_id, STRANDED_MAX_ATTEMPTS), 4)
                    marker_action = "escalated:needs-human"
                else:
                    if n > 0:
                        sh(["bd", "-C", CITY, "label", "remove", marker_id, "grw-stranded:%d" % n, "-q"], timeout=15)
                    sh(["bd", "-C", CITY, "label", "add", marker_id, "grw-stranded:%d" % (n + 1), "-q"], timeout=15)
                    set_gate_status_py(marker_id, "queued")
                    sh(["bd", "-C", CITY, "comment", marker_id,
                        "gate-recovery-watchdog FIX5: re-queued (->queued) after superseding its STRANDED run %s (%d/%d verdicts delivered but never finalized, %dm). A fresh sweep re-reviews + finalizes. (recovery %d/%d)"
                        % (rid, delivered, total, age // 60, n + 1, STRANDED_MAX_ATTEMPTS)], timeout=25)
                    marker_action = "requeued"
        _recovery_ledger("recover_stranded_run", {"run": rid, "age_min": age // 60,
                         "delivered": delivered, "total": total, "marker": marker_id,
                         "marker_action": marker_action, "source_bead": source_bead,
                         "cleared_gate_reviewing": cleared_reviewing})
        notify("Gate self-heal: run com veredito órfão recuperado (%s, %d/%d entregues, %dmin, nunca finalizou) — marker %s %s. Você não precisa agir."
               % (rid, delivered, total, age // 60, marker_id or "?", marker_action), 3)
        print("[watchdog] FIX5 RECOVERED stranded run=%s age=%dm %d/%d verdicts marker=%s action=%s cleared_reviewing=%s"
              % (rid, age // 60, delivered, total, marker_id, marker_action, cleared_reviewing), flush=True)
        acted += 1
    if acted:
        print("[watchdog] FIX5 stranded-verdict sweep: %d run(s) recovered%s" % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


_PERMISSION_PROMPT_RE = re.compile(r"Do you want to proceed\?|requires confirmation")


def pane_shows_permission_prompt(sid):
    """ga-42nfj: I/O check mirroring agent-stuck-escalation.sh's pane_shows_permission_prompt()
    (ga-iog1v/ga-q640n) — reads the RENDERED pane (not the transcript JSONL; the dialog
    is CLI chrome, never written to the conversation) via `gc session peek`, looking for
    the confirmation dialog's stable textual signature. Restricted to the LAST lines of
    the peek (not the whole scrollback): a dialog that is genuinely open and blocking is
    always the last thing rendered — old scrollback text that happens to mention these
    phrases (e.g. an agent discussing this very check) does not stay pinned near the end
    once a session is truly frozen.

    FAIL-CLOSED on purpose, mirroring the bash original but the OPPOSITE direction from
    frozen_reviewer_verdict's own fail-safe: a missing/unreadable peek NEVER becomes
    'prompt confirmed' — worst case reap_frozen_reviewers proceeds exactly as it did
    before this fix existed. This check only ever turns a 'kill' into a 'skip', never
    the reverse, so it cannot itself become a new way to strand a genuinely-wedged
    reviewer."""
    r = sh(["gc", "session", "peek", sid, "--lines", "40"], timeout=15)
    if r is None or r.returncode != 0:
        return False
    out = (r.stdout or "").strip()
    if not out:
        return False
    tail = "\n".join(out.splitlines()[-12:])
    return bool(_PERMISSION_PROMPT_RE.search(tail))


def reap_frozen_reviewers(sessions, now, rstate, open_running_runs):
    """FIX 3: kill a FROZEN gate-reviewer — state=active but last_active silent past
    FROZEN_KILL_SECS. This is the gap reap_hung_runs (FIX 1) can't see: a frozen
    reviewer reads active, so hung_run_verdict returns skip:reviewer-active and the
    run is KEPT; meanwhile the dispatcher's ga-q8tmn re-convene runs out of respawn
    budget (2) and waits the full 45m outer timeout — the exact 90-min stall the Mayor
    cleared by hand (2026-07-02: 6ohacd silent 34m, queue starved to 531m). `gc session
    kill` makes the reconciler revive the reviewer in place. SUSTAINED-confirmed (a
    reviewer mid-think that resumes between samples is never killed) + bounded +
    dry-run-aware + fully fail-safe (unparseable/future/fresh last_active → never
    killed; a gc/Dolt outage returns sessions=None → skip).

    ga-pp5vh: after a confirmed kill, also hands the (session, run-set) to
    _requeue_run_after_frozen_kill — killing the session alone left its gate-run
    orphaned at gate-status:running for up to the dispatcher's own ~29min Phase C
    timeout, zeroing throughput on a single-item queue. rstate/open_running_runs are
    threaded through only for that extension (mirrors reap_hung_runs' signature)."""
    if not GRW_ENABLED or not GRW_REAP_FROZEN_ENABLED:
        return
    if sessions is None:
        return  # cannot verify liveness → fail-safe skip (never a blind kill)
    # candidates: active gate-reviewer sessions silent past the threshold
    cand = []
    for s in sessions:
        if s.get("template") != "gate-reviewer" or s.get("closed"):
            continue
        la = _last_active_epoch(s.get("last_active"))
        if la is None:
            continue
        silence = int(now - la)
        if frozen_reviewer_verdict(s.get("state"), silence, FROZEN_KILL_SECS) != "kill":
            continue
        # ga-krfgc: the flat floor above already matched, but a run scaled well
        # above the dispatcher's base (ga-ltr3c) can still legitimately have a
        # reviewer mid-work here. Only NOW (already past the cheap flat check, so
        # this stays rare — never per session per sweep) resolve this run's OWN
        # verdict_timeout_minutes and re-check against the scaled threshold before
        # treating it as a real candidate. Resolution failure fails safe to the
        # flat FROZEN_KILL_SECS (scaled_frozen_kill_secs' own fail-safe), so this
        # can only ever make a kill MORE conservative, never less.
        threshold = FROZEN_KILL_SECS
        vtm = None
        if GRW_FROZEN_KILL_SCALE_ENABLED:
            # gate-feedback ga-8rx980: a verdict bead is assigned to the session's
            # NAME (session_name/alias/agent_name), never to its internal `id`
            # field — two different strings for the same session (the class in
            # session-id-not-derivable-assignee-string). Passing s.get("id") here
            # made bd's --assignee lookup return zero rows for every real
            # gate-reviewer session, so vtm was always None and this whole path
            # silently no-op'd back to the flat FROZEN_KILL_SECS — defeating the
            # fix's entire purpose without ever surfacing an error.
            vtm = _verdict_timeout_minutes_for_session(_reviewer_assignee_identifier(s))
            if vtm is not None:
                threshold = scaled_frozen_kill_secs(vtm)
        if frozen_reviewer_verdict(s.get("state"), silence, threshold) != "kill":
            print("[watchdog] frozen-reviewer %s silent %ds but under its run's diff-scaled threshold (%ds, verdict_timeout_minutes=%s) — NOT a candidate (ga-krfgc)"
                  % (s.get("id"), silence, threshold, vtm), flush=True)
            continue
        # ga-pp5vh: keep the FULL session dict (was: id/last_active/silence scalars
        # only) — the post-kill run/marker recovery needs every identity field a
        # verdict-bead assignee could carry (session_name/alias/agent_name), not
        # just id, to correlate the killed session against a run's pending reviewers.
        cand.append((s, silence, threshold))
    if not cand:
        return
    # SUSTAINED confirm: re-sample after a gap. A reviewer whose last_active ADVANCED
    # (it was mid-think, not wedged) is dropped — only STILL-silent sessions are killed.
    time.sleep(LIVENESS_RESAMPLE_SEC)
    s2 = _session_list_json()
    idx2 = {str(s.get("id")): s for s in s2} if s2 else None
    killed = 0
    for s0, silence, threshold in cand:
        if killed >= FROZEN_KILL_MAX_PER_SWEEP:
            break
        sid = s0.get("id")
        la_iso = s0.get("last_active")
        if not sid:
            continue
        s_fresh = s0
        if idx2 is not None:
            s = idx2.get(str(sid))
            if s is None:
                continue  # session gone on its own (reconciler/dispatcher acted) → done
            la2 = _last_active_epoch(s.get("last_active"))
            now2 = time.time()
            if frozen_reviewer_verdict(s.get("state"),
                                       (int(now2 - la2) if la2 is not None else None),
                                       threshold) != "kill":
                print("[watchdog] frozen-reviewer %s RESUMED/changed on resample — NOT killing (fail-safe)" % sid, flush=True)
                continue
            s_fresh = s
        # ga-42nfj: SUSTAINED-confirmed frozen is not proof of a hang — it is also what a
        # reviewer blocked on a real permission dialog (e.g. an `rm -rf` confirmation)
        # looks like from last_active alone. Check the pane BEFORE killing; a confirmed
        # dialog means a human is one keypress from resolving this, and killing would
        # destroy the evidence and never even ask. Same bug class as ga-lxk26
        # (agent-stuck-escalation.sh's in-gate suppression), different mechanism.
        if GRW_FROZEN_PERMISSION_CHECK_ENABLED and pane_shows_permission_prompt(sid):
            print("[watchdog] frozen-reviewer %s pane shows an OPEN PERMISSION PROMPT (last_active=%s, silent %dm) — NOT killing (ga-42nfj fail-safe)"
                  % (sid, la_iso, silence // 60), flush=True)
            _recovery_ledger("frozen_reviewer_permission_prompt_skip",
                             {"session": sid, "last_active": la_iso, "silent_min": silence // 60, "dry_run": GRW_DRY_RUN})
            if not GRW_DRY_RUN:
                notify("Gate self-heal: revisor CONGELADO %s (%dmin) está BLOQUEADO EM PROMPT DE PERMISSÃO — sessão NÃO foi morta (ga-42nfj). Responda: gc session peek %s --lines 40"
                       % (sid, silence // 60, sid), 5)
            continue
        if GRW_DRY_RUN:
            print("[watchdog] FROZEN DRY-RUN would kill reviewer %s (last_active=%s, silent %dm, threshold=%dm) → reconciler revives fresh"
                  % (sid, la_iso, silence // 60, threshold // 60), flush=True)
            _recovery_ledger("would_kill_frozen_reviewer",
                             {"session": sid, "last_active": la_iso, "silent_min": silence // 60, "threshold_min": threshold // 60, "dry_run": True})
        else:
            sh(["gc", "session", "kill", sid], timeout=20)
            _recovery_ledger("kill_frozen_reviewer",
                             {"session": sid, "last_active": la_iso, "silent_min": silence // 60, "threshold_min": threshold // 60})
            notify("Gate self-heal: revisor CONGELADO morto (%s, %dmin sem atividade, active-mas-mudo) — reconciler sobe fresco. Você não precisa agir."
                   % (sid, silence // 60), 3)
            print("[watchdog] KILLED frozen reviewer %s (last_active=%s, silent %dm, threshold=%dm) — reconciler revives fresh (grw FIX3 frozen-reviewer self-heal)"
                  % (sid, la_iso, silence // 60, threshold // 60), flush=True)
        killed += 1
        # ga-pp5vh: run in BOTH branches — GRW_DRY_RUN is a global flag, so a dry-run
        # sweep hits this function's OWN internal dry-run guard (read-only preview,
        # never mutates) instead of skipping the extension outright. Without this a
        # dry run would never preview the cascading supersede+requeue effect.
        try:
            _requeue_run_after_frozen_kill(s_fresh, sid, now, rstate, open_running_runs, threshold_secs=threshold)
        except Exception as e:
            print("[watchdog] FIX3-requeue error for killed reviewer %s (continuing): %r" % (sid, e), flush=True)
    if killed:
        print("[watchdog] frozen-reviewer sweep: %d killed%s" % (killed, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def _requeue_run_after_frozen_kill(killed_session, sid, now, rstate, open_running_runs, threshold_secs=None):
    """FIX 3 extension (ga-pp5vh): after reap_frozen_reviewers kills a confirmed-frozen
    reviewer, close the gap between that kill (~FROZEN_KILL_SECS) and the dispatcher's
    own Phase C run-timeout (~29min) that used to be the only thing re-queuing the
    orphaned run — on a single-item queue that gap zeroed gate throughput for the full
    interval (the 2026-07-22 incident this bug fixes). If the killed session was the
    run's ONLY pending reviewer, the run is now provably stuck (nobody left who could
    ever deliver a verdict): supersede it and hand its marker to the SAME requeue-or-
    escalate path FIX 6 uses for a dead reviewer with no run — same underlying symptom
    (this branch keeps drawing a dead reviewer), same shared grw-stale-review:<n>
    counter. A run where another reviewer is still pending is left untouched for FIX
    1/timeout — one dead reviewer must never terminate a run others are still working.
    Boot-grace is inherited for free: this only ever runs on a session
    reap_frozen_reviewers already SUSTAINED-confirmed frozen (state=active, silent
    >=FROZEN_KILL_SECS, or its ga-krfgc diff-scaled threshold when one applied).
    `threshold_secs` is the ACTUAL threshold the caller used for this kill (may
    exceed the flat FROZEN_KILL_SECS — ga-krfgc); defaults to FROZEN_KILL_SECS for
    callers that don't have a scaled value (e.g. direct/legacy invocations) so the
    comment text below never regresses to reporting an unresolved value.
    Best-effort; never raises on its own (the caller also wraps it, since a bug here
    must not turn a successful kill into an unhandled sweep exception)."""
    if not GRW_ENABLED or not GRW_FROZEN_REQUEUE_ENABLED:
        return
    kill_threshold_secs = FROZEN_KILL_SECS if threshold_secs is None else threshold_secs
    if open_running_runs is None:
        return  # run query unavailable this sweep → fail-safe skip (no blind supersede)
    identities = set(_session_index([killed_session]).keys()) if killed_session else {str(sid)}
    if not identities:
        return
    for run in open_running_runs:
        rid = run.get("id")
        if not rid:
            continue
        pending = _run_pending_reviewers(rid)
        if frozen_reviewer_run_verdict(pending, identities) != "supersede":
            continue
        # SUSTAINED-confirm: re-read after a gap — a verdict landing or another
        # reviewer joining between the kill and here must abort (never race a live run).
        time.sleep(LIVENESS_RESAMPLE_SEC)
        if _bead_is_open(rid) is False:
            print("[watchdog] FIX3-requeue: run=%s finalized/closed between samples — no action" % rid, flush=True)
            continue
        pending2 = _run_pending_reviewers(rid)
        if frozen_reviewer_run_verdict(pending2, identities) != "supersede":
            print("[watchdog] FIX3-requeue: run=%s no longer solely-pending-on-killed-session after resample — fail-safe KEPT" % rid, flush=True)
            continue
        desc = run.get("description") or ""
        marker_id = _parse_run_field(desc, "marker_id")
        if GRW_DRY_RUN:
            print("[watchdog] FIX3-requeue DRY would supersede run=%s (sole pending reviewer %s just killed) → requeue marker=%s"
                  % (rid, sid, marker_id), flush=True)
            _recovery_ledger("would_requeue_run_after_frozen_kill",
                             {"run": rid, "session": sid, "marker": marker_id, "dry_run": True})
            return
        # 1) supersede + close the now-provably-stuck run.
        set_gate_status_py(rid, "superseded")
        sh(["bd", "-C", CITY, "comment", rid,
            "gate-recovery-watchdog FIX3: sole pending reviewer session %s was just killed as FROZEN (active but silent — see kill_frozen_reviewer above). No other reviewer can land a verdict on this run. Superseding + handing marker %s to the FIX6 requeue path instead of waiting for the dispatcher's ~29min Phase C timeout. (ga-pp5vh)"
            % (sid, marker_id or "unknown")], timeout=25)
        sh(["bd", "-C", CITY, "close", rid,
            "-r", "gate-run superseded: sole pending reviewer frozen+killed (grw FIX3 requeue, ga-pp5vh)"], timeout=25)
        # ga-9as9h: reclaim THIS run's own pending verdict bead(s) too — see
        # _close_pending_verdicts_for_run's docstring. Without this, the killed
        # session (if it outlives the kill, or gets revived under the same
        # name) rediscovers its stale verdict bead via its own assignee poll
        # and resumes reviewing a run that can never land a verdict again.
        _close_pending_verdicts_for_run(
            rid,
            "its sole pending reviewer session %s was frozen (active but last_active silent >=%dm) and killed by FIX 3"
            % (sid, kill_threshold_secs // 60),
            "FIX3")
        # 2) hand the marker to the shared FIX6 requeue-or-escalate mechanism.
        marker_action = "no-marker"
        if marker_id:
            m_open = _bead_is_open(marker_id)
            if m_open is False:
                marker_action = "marker-already-closed"
            elif m_open is None:
                marker_action = "marker-state-unknown-skip"
            else:
                m = _bead_row(marker_id)
                status = _label_value(m, "gate-status:") or "reviewing"
                action, attempts_shown, cleared_reviewing = _requeue_or_escalate_review_marker(
                    marker_id, m, status,
                    "its sole pending reviewer session %s froze (active but last_active silent >=%dm) and was killed by FIX 3; the run was superseded since no one else could ever deliver a verdict"
                    % (sid, kill_threshold_secs // 60),
                    now, rstate, "FIX3")
                marker_action = action
                if action == "requeued":
                    notify("Gate self-heal: run com único revisor CONGELADO morto foi encerrado — marker %s re-enfileirado p/ re-revisão. Você não precisa agir."
                           % marker_id, 3)
                print("[watchdog] FIX3-requeue: run=%s superseded (sole pending reviewer %s killed) marker=%s action=%s cleared_reviewing=%s"
                      % (rid, sid, marker_id, action, cleared_reviewing), flush=True)
        _recovery_ledger("requeue_run_after_frozen_kill",
                         {"run": rid, "session": sid, "marker": marker_id, "marker_action": marker_action})
        return  # a session reviews at most one run at a time — done


def reap_orphan_and_stale_markers(now):
    """FIX 4: for each open gate-status:queued/ready/claimed marker older than
    ORPHAN_MARKER_MIN_MINUTES: close it (SOURCE already closed → orphaned/phantom
    depth), park it (SOURCE still open but explicitly human-parked, gate:needs-human*
    — ga-i0n83: was previously left as silent phantom-in-gate depth forever), or clear
    a leaked gate:reviewing on its OPEN source (the head-of-line STARVATION root — a
    reviewer drained during startup and left the label, so the dispatcher skips
    re-dispatch forever). FIX 1/2 don't cover this (they handle running-run reaps +
    gate-status:error). Bounded, dry-run-aware, fully fail-safe: an unreadable source →
    keep; a query failure → skip the whole sweep."""
    if not GRW_ENABLED or not GRW_REAP_ORPHAN_ENABLED:
        return
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", *MARKER_LIST_FLAGS, "-l", "type:quality-gate-marker",  # ga-h199q, ga-oi8gb4
            "--status", "open", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return  # query failure → fail-safe skip (no blind action)
    try:
        markers = json.loads(r.stdout) or []
    except Exception:
        return
    acted = 0
    for m in markers:
        if acted >= ORPHAN_MAX_PER_SWEEP:
            break
        mid = m.get("id")
        if not mid:
            continue
        cur_status = _label_value(m, "gate-status:")
        if cur_status not in ("queued", "ready", "claimed"):
            continue
        age = _gate_status_age_sec(mid, m, cur_status, now)  # ga-bt12x0: not `now - updated_at`
        src = _label_value(m, "source-bead:")
        rig = _label_value(m, "bead-rig:") or _label_value(m, "rig:")
        resolved, closed, reviewing, store = _source_review_state(src, rig)
        # ga-i0n83: a SEPARATE lookup (not folded into _source_review_state, which two
        # other call sites also use unchanged) — cheap, since _source_bead_state routes
        # through the SAME read-cache shim (ga-h199q) and the source was almost
        # certainly just fetched into that cache by the call above.
        _, _, needs_human = _source_bead_state(src, rig)
        branch = _label_value(m, "branch:")
        # Pay for the git-ancestry check ONLY when the source is CLOSED — the sole case
        # where 'source closed' could be a FALSE 'merged' (the sling-task-janitor closes
        # fix-task beads without the branch landing). Otherwise it's irrelevant.
        branch_state = _branch_merged_state(branch, rig) if (resolved and closed) else "unknown"
        v = orphan_marker_verdict(age, ORPHAN_MARKER_MIN_MINUTES * 60, resolved, closed,
                                  reviewing, branch_state, needs_human)
        if v in ("wait", "keep"):
            continue
        if GRW_DRY_RUN:
            print("[watchdog] FIX4 DRY would %s marker=%s src=%s age=%dm" % (v, mid, src, age // 60), flush=True)
            _recovery_ledger("would_" + v.replace("-", "_"),
                             {"marker": mid, "source_bead": src, "age_min": age // 60, "dry_run": True})
            acted += 1
            continue
        if v == "recover-stranded":
            # Source CLOSED but branch NOT merged → a FALSE 'merged' close stranded a
            # complete fix (ga-w5agg/ga-d2jil). Re-land it: reopen the source (so the
            # janitor/dispatcher treat it as live) + re-queue the marker so a fresh sweep
            # re-reviews and merges. NEVER close a marker whose fix hasn't landed.
            if src:
                sh(["bd", "-C", store, "update", src, "--status", "open"], timeout=20)
            set_gate_status_py(mid, "queued")
            sh(["bd", "-C", CITY, "comment", mid,
                "gate-recovery-watchdog FIX4-recover: source %s is CLOSED but branch %s is NOT merged into origin/main — a false-'merged' close (the janitor orphaned the fix-task without it landing). Reopened the source + re-queued so the fix RE-LANDS instead of being stranded. (the ga-w5agg/ga-d2jil class)" % (src, branch or "?")], timeout=25)
            _recovery_ledger("recover_stranded_marker", {"marker": mid, "source_bead": src,
                             "branch": branch, "age_min": age // 60})
            notify("Gate self-heal: fix ENCALHADO recuperado (marker %s — fonte %s fechada mas branch %s NÃO-mergeado) — reaberto + re-enfileirado. Você não precisa agir." % (mid, src, branch or "?"), 3)
            print("[watchdog] FIX4-recover RE-LANDED stranded marker=%s (source %s closed but branch %s unmerged) — reopened+requeued" % (mid, src, branch), flush=True)
        elif v == "close-source-done":
            set_gate_status_py(mid, "superseded")
            sh(["bd", "-C", CITY, "close", mid, "-r",
                "source bead %s CLOSED and branch %s VERIFIED merged/absent (grw FIX4 phantom-depth self-heal — merge confirmed via git ancestry, not assumed from a closed source)" % (src, branch or "?")], timeout=25)
            _recovery_ledger("close_orphan_marker", {"marker": mid, "source_bead": src, "branch": branch, "branch_state": branch_state, "age_min": age // 60})
            notify("Gate self-heal: marker órfão fechado (%s — fonte %s concluída, merge confirmado). Profundidade-fantasma removida." % (mid, src), 3)
            print("[watchdog] FIX4 CLOSED orphan marker=%s (source %s closed, branch %s, %dm) — phantom depth removed" % (mid, src, branch_state, age // 60), flush=True)
        elif v == "park-source-needs-human":
            # ga-i0n83: source is still OPEN (not closed — that's close-source-done's
            # job above) but carries an explicit human park (gate:needs-human*). This
            # marker was previously left sitting in queued/ready/claimed FOREVER,
            # silently counted as phantom "in gate" depth by the painel/dispatcher —
            # the "source PARKEADO needs-rebase-cleanup" case from the original report.
            # Reuse the SAME terminal status FIX 6 already uses for its own park
            # escalation (gate-status:parked-needs-human) — never invent new vocabulary.
            # Never touch the source's own gate:needs-human label: it's the veto
            # (doctrine: never strip veto-dispatch labels). Recovery path is the one
            # quality-gate-guard.sh Step 5a already documents: re-submit a fresh gate
            # marker once a human resolves the park.
            cur_status = _label_value(m, "gate-status:") or "?"
            set_gate_status_py(mid, "parked-needs-human")
            sh(["bd", "-C", CITY, "comment", mid,
                "gate-recovery-watchdog FIX4-park: source %s carries gate:needs-human (explicit human park) while this marker sat gate-status:%s for %dm — parking the marker (gate-status:parked-needs-human) so the dispatcher stops re-picking it and the painel stops counting it as active-in-gate. Source label untouched (it's the veto, ga-i0n83) — re-submit a fresh gate marker once the park is resolved."
                % (src, cur_status, age // 60)], timeout=25)
            _recovery_ledger("park_source_needs_human_marker",
                             {"marker": mid, "source_bead": src, "prior_status": cur_status, "age_min": age // 60})
            notify("Gate self-heal: marker %s parkeado (fonte %s aguardando decisão humana) — não conta mais como 'em gate' fantasma." % (mid, src), 3)
            print("[watchdog] FIX4 PARKED marker=%s (source %s needs-human, was gate-status:%s, %dm) — removed from active-in-gate count" % (mid, src, cur_status, age // 60), flush=True)
        else:  # clear-stale-reviewing
            sh(["bd", "-C", store, "label", "remove", src, "gate:reviewing", "-q"], timeout=20)
            sh(["bd", "-C", store, "comment", src,
                "grw FIX4: cleared STALE gate:reviewing (marker %s sat QUEUED %dm while source carried gate:reviewing — a reviewer drained during startup and left the label, no terminal path cleared it). The dispatcher can re-dispatch this branch now (was head-of-line starved)." % (mid, age // 60)], timeout=20)
            _recovery_ledger("clear_stale_reviewing", {"marker": mid, "source_bead": src, "store": store, "age_min": age // 60})
            notify("Gate self-heal: gate:reviewing fantasma limpo em %s (marker %s estava faminto %dmin). Volta a despachar." % (src, mid, age // 60), 3)
            print("[watchdog] FIX4 CLEARED stale gate:reviewing on %s (marker %s starved %dm) — starvation self-heal" % (src, mid, age // 60), flush=True)
        acted += 1
    if acted:
        print("[watchdog] FIX4 orphan/stale sweep: %d marker(s) actioned%s" % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def stale_review_marker_verdict(status, age_sec, min_sec, has_open_run):
    """PURE decision (no I/O, unit-tested) for FIX 6, on an OPEN gate-marker whose
    gate-status is dispatching|reviewing:
      'requeue'                — sits dispatching|reviewing past min_sec with NO open
                                 running run (reviewer dead, no hung RUN for FIX 1/5 to
                                 own) → requeue so the dispatcher re-reviews the branch.
      'wait'                   — younger than min_sec (normal dispatch→run-create spin-up).
      'skip:not-review-status' — not a dispatching|reviewing marker (FIX 4 owns queued/
                                 ready/claimed; every other state is terminal).
      'skip:live-run'          — an open running run exists for it → FIX 1/5 own the reap;
                                 FIX 6 never double-handles a live/hung review.
      'skip:run-query-failed'  — has_open_run is None (the run query failed) → fail-safe,
                                 NEVER requeue blind (a Dolt glitch must not duplicate a
                                 live review by falsely concluding 'no run')."""
    if status not in ("dispatching", "reviewing"):
        return "skip:not-review-status"
    if age_sec < min_sec:
        return "wait"
    if has_open_run is None:
        return "skip:run-query-failed"
    if has_open_run:
        return "skip:live-run"
    return "requeue"


def _markers_with_open_run(runs):
    """Set of marker_ids that currently have an OPEN gate-status:running gate-run
    (parsed from each run's `marker_id:` description field). None if runs is None
    (query failure) so the caller fail-safe treats liveness as UNKNOWN and skips."""
    if runs is None:
        return None
    out = set()
    for run in runs:
        mid = _parse_run_field(run.get("description") or "", "marker_id")
        if mid:
            out.add(mid)
    return out


def _requeue_or_escalate_review_marker(mid, m, status, reason, now, rstate, context):
    """Shared dead-reviewer recovery for a review marker: either requeue it back to
    gate-status:queued (clearing its source's leaked gate:reviewing) so a fresh
    dispatcher sweep re-reviews the EXISTING branch — or, once
    STALE_REVIEW_MAX_ATTEMPTS reviewers have died on the SAME marker, escalate to
    parked-needs-human instead of an infinite re-review loop. Shared by FIX 6 (a dead
    reviewer left no open run to reap) and FIX 3 (ga-pp5vh: a frozen reviewer WAS just
    killed and its now-orphaned run superseded) — both are the same underlying symptom
    (this branch keeps drawing a dead reviewer), so they share ONE
    grw-stale-review:<n> counter: a reviewer dying via one path counts toward the
    other's cap too. `reason` is the caller-specific why-clause folded into the bd
    comment/escalation message; `context` is a short provenance tag ('FIX6'/'FIX3')
    for logs/ledger. `m` must carry at least id/labels/metadata/updated_at (a list
    row or a _bead_row() fetch both qualify). Returns (action, attempts_shown,
    cleared_reviewing) — action is 'requeued'|'escalated'."""
    src = _label_value(m, "source-bead:")
    rig = _label_value(m, "bead-rig:") or _label_value(m, "rig:")
    branch = _label_value(m, "branch:")
    age = _gate_status_age_sec(mid, m, status, now)  # ga-bt12x0: not `now - updated_at`
    attempts = 0
    for lb in (m.get("labels") or []):
        mm = GRW_STALE_REVIEW_LABEL_RE.match(str(lb))
        if mm:
            try:
                attempts = int(mm.group(1))
            except Exception:
                attempts = 0
    resolved, sclosed, reviewing, store = _source_review_state(src, rig)
    if attempts >= STALE_REVIEW_MAX_ATTEMPTS:
        # reviewers keep dying on this branch → stop re-reviewing, hand to a human.
        set_gate_status_py(mid, "parked-needs-human")
        sh(["bd", "-C", CITY, "comment", mid,
            "gate-recovery-watchdog %s: marker re-stranded %d× (reviewers keep dying mid-review — %s) — escalating to parked-needs-human instead of another futile re-review. Cleared the phantom gate:reviewing so the Pilot stops seeing a live review. (grw stale-review cap, shared FIX3+FIX6)"
            % (context, attempts, reason)], timeout=25)
        if resolved and reviewing:
            sh(["bd", "-C", store, "label", "remove", src, "gate:reviewing", "-q"], timeout=20)
        _recovery_ledger("escalate_stale_review_marker",
                         {"marker": mid, "source_bead": src, "status": status, "age_min": age // 60,
                          "attempts": attempts, "branch": branch, "context": context})
        if rstate.escalate_once("stale-review-osc:%s" % mid, now):
            notify("🚨 Gate: marker %s encalhou %d× (revisor morre repetido) — parkeado p/ needs-human. Precisa de você (branch %s)."
                   % (mid, attempts, branch or "?"), 5)
            _grw_ledger("human-touch", {"ts": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
                        "source_daemon": "gate-recovery-watchdog", "stage": "revisa", "kind": "technical",
                        "bead_id": src or "", "reason": "stale-review marker %s re-stranded %d× — parked needs-human" % (mid, attempts)}, fail_open=True)
        return ("escalated", attempts, False)
    # 1) stamp the restart-safe counter FIRST (a crash mid-op must not lose the
    #    oscillation history and loop forever), then requeue the marker → the
    #    dispatcher re-reviews the EXISTING branch (no rebuild).
    for lb in (m.get("labels") or []):
        if GRW_STALE_REVIEW_LABEL_RE.match(str(lb)):
            sh(["bd", "-C", CITY, "label", "remove", mid, str(lb), "-q"])
    sh(["bd", "-C", CITY, "label", "add", mid, "grw-stale-review:%d" % (attempts + 1), "-q"])
    set_gate_status_py(mid, "queued")
    sh(["bd", "-C", CITY, "comment", mid,
        "gate-recovery-watchdog %s: %s. Re-queued (→gate-status:queued) so a fresh dispatcher sweep re-reviews branch %s (the existing fix, no rebuild). attempt %d/%d."
        % (context, reason, branch or "?", attempts + 1, STALE_REVIEW_MAX_ATTEMPTS)], timeout=25)
    # 2) clear the source's leaked gate:reviewing (the phantom 'em revisão').
    cleared_reviewing = False
    if resolved and reviewing:
        sh(["bd", "-C", store, "label", "remove", src, "gate:reviewing", "-q"], timeout=20)
        cleared_reviewing = True
    _recovery_ledger("requeue_stale_review_marker",
                     {"marker": mid, "source_bead": src, "status": status, "age_min": age // 60,
                      "attempt": attempts + 1, "cleared_gate_reviewing": cleared_reviewing,
                      "branch": branch, "context": context})
    return ("requeued", attempts + 1, cleared_reviewing)


def reap_stale_review_markers(now, rstate, open_running_runs):
    """FIX 6: requeue a marker STRANDED at gate-status:dispatching|reviewing whose
    reviewer DIED leaving NO open running run — the wa-ppe5v orphan (the Pilot counts
    dispatching|reviewing as active and DROPS the gate:needs-fix source forever). Each
    sweep, for an open dispatching|reviewing marker older than STALE_REVIEW_MARKER_MINUTES
    with NO open running run (confirmed across a resample): requeue → gate-status:queued
    (the dispatcher re-reviews the EXISTING branch, no rebuild) + clear the source's
    leaked gate:reviewing. A per-marker attempt cap escalates to needs-human. Bounded,
    dry-run-aware, fully fail-safe (unreadable → skip; a live/hung run → defer to FIX 1/5)."""
    if not GRW_ENABLED or not GRW_REAP_STALE_REVIEW_ENABLED:
        return
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", *MARKER_LIST_FLAGS, "-l", "type:quality-gate-marker",  # ga-h199q, ga-oi8gb4
            "--status", "open", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return  # query failure → fail-safe skip (no blind action)
    try:
        markers = json.loads(r.stdout) or []
    except Exception:
        return
    open_run_markers = _markers_with_open_run(open_running_runs)
    acted = 0
    for m in markers:
        if acted >= STALE_REVIEW_MAX_PER_SWEEP:
            break
        mid = m.get("id")
        if not mid:
            continue
        status = _label_value(m, "gate-status:")
        if status not in ("dispatching", "reviewing"):
            continue
        age = _gate_status_age_sec(mid, m, status, now)  # ga-bt12x0: not `now - updated_at`
        has_open_run = None if open_run_markers is None else (mid in open_run_markers)
        v = stale_review_marker_verdict(status, age, STALE_REVIEW_MARKER_MINUTES * 60, has_open_run)
        if v != "requeue":
            if GRW_DRY_RUN and v != "skip:not-review-status":
                print("[watchdog] FIX6 DRY skip marker=%s status=%s age=%dm (%s)"
                      % (mid, status, age // 60, v), flush=True)
            continue
        # SUSTAINED-confirm: a dispatch CREATING its run right now (or a transient
        # run-query blip) will show an open run — or the marker will have advanced —
        # on a second sample after a short gap → abort. Never requeue a live review.
        time.sleep(LIVENESS_RESAMPLE_SEC)
        open_run_markers2 = _markers_with_open_run(_open_running_runs())
        if open_run_markers2 is None or (mid in open_run_markers2):
            print("[watchdog] FIX6 marker=%s NOT requeued after resample (run appeared / query failed) — fail-safe KEPT"
                  % mid, flush=True)
            continue
        status2 = _label_value({"labels": _bead_labels(mid)}, "gate-status:")
        if status2 not in ("dispatching", "reviewing"):
            print("[watchdog] FIX6 marker=%s advanced to '%s' during resample — fail-safe KEPT"
                  % (mid, status2 or "?"), flush=True)
            continue
        src = _label_value(m, "source-bead:")
        if GRW_DRY_RUN:
            attempts = 0
            for lb in (m.get("labels") or []):
                mm = GRW_STALE_REVIEW_LABEL_RE.match(str(lb))
                if mm:
                    try:
                        attempts = int(mm.group(1))
                    except Exception:
                        attempts = 0
            print("[watchdog] FIX6 DRY would %s STALE %s marker=%s src=%s age=%dm attempts=%d"
                  % ("ESCALATE" if attempts >= STALE_REVIEW_MAX_ATTEMPTS else "requeue",
                     status, mid, src, age // 60, attempts), flush=True)
            _recovery_ledger("would_requeue_stale_review_marker",
                             {"marker": mid, "source_bead": src, "status": status,
                              "age_min": age // 60, "attempts": attempts, "dry_run": True})
            acted += 1
            continue
        action, attempts_shown, cleared_reviewing = _requeue_or_escalate_review_marker(
            mid, m, status,
            "reviewer died mid-review (drain/sleep/quota/crash) leaving no hung RUN for FIX 1/5 to own; sat gate-status:%s %dm. The Pilot was DROPPING the gate:needs-fix source %s as 'actively gating' on this dead marker (wa-ppe5v)"
            % (status, age // 60, src or "?"),
            now, rstate, "FIX6")
        if action == "escalated":
            print("[watchdog] FIX6 ESCALATED marker=%s (re-stranded %d× at %s) → parked-needs-human"
                  % (mid, attempts_shown, status), flush=True)
        else:
            notify("Gate self-heal: marker travado em %s reapado (%s, %dmin, revisor morto sem run) — re-enfileirado p/ re-revisão. Você não precisa agir."
                   % (status, mid, age // 60), 3)
            print("[watchdog] FIX6 REQUEUED stale %s marker=%s src=%s age=%dm attempt=%d cleared_reviewing=%s"
                  % (status, mid, src, age // 60, attempts_shown, cleared_reviewing), flush=True)
        acted += 1
    if acted:
        print("[watchdog] FIX6 stale-review sweep: %d marker(s) requeued/escalated%s"
              % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def _open_error_markers():
    """[marker dicts] type:quality-gate-marker + gate-status:error + open, in HQ (the
    dispatcher's domain — it only re-processes HQ queued markers). None on query
    failure (fail-safe skip)."""
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", *MARKER_LIST_FLAGS, "-l", "type:quality-gate-marker",  # ga-h199q, ga-oi8gb4
            "-l", "gate-status:error", "--status", "open", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return None
    try:
        return json.loads(r.stdout) or []
    except Exception:
        return None


def guard_rejection_from_comments_json(raw):
    """PURE (ga-hp4wrx): the three-state read of `bd comments <marker> --json` →
    (state, text). state is:
      'rejected' — a comment opens with GUARD_REJECTION_COMMENT_PREFIX; text = the LAST such
                   comment, whole (it carries the rejected field values the author must fix)
      'none'     — the comments were read in full and none is a guard rejection (an empty list
                   counts: a marker with no comments is readable, just uneventful)
      'unknown'  — the answer cannot be known: empty/garbled/non-list output, or an entry we
                   cannot read the text of while no rejection was found elsewhere
    'unknown' is never folded into 'none': "could not look" is not "looked and found nothing",
    and the permissive reading is the one that requeues a refused marker. Only a comment that
    OPENS with the prefix counts — one that merely quotes the phrase does not."""
    if not isinstance(raw, str) or not raw.strip():
        return ("unknown", "")
    try:
        data = json.loads(raw)
    except Exception:
        return ("unknown", "")
    if not isinstance(data, list):
        return ("unknown", "")
    found = None
    unreadable = False
    for c in data:
        text = c.get("text") if isinstance(c, dict) else None
        if not isinstance(text, str):
            unreadable = True
            continue
        if text.lstrip().startswith(GUARD_REJECTION_COMMENT_PREFIX):
            found = text.strip()
    if found is not None:
        return ("rejected", found)
    return ("unknown", "") if unreadable else ("none", "")


def _marker_guard_rejection(mid):
    """(state, text) — see guard_rejection_from_comments_json. A failed or timed-out read is
    'unknown' (sh() returns None on exception/timeout), never 'none'."""
    r = sh(["bd", "-C", CITY, "comments", mid, "--json"], timeout=25)
    if not r or r.returncode != 0:
        return ("unknown", "")
    return guard_rejection_from_comments_json(r.stdout)


def _clip_rejection_text(text, limit=600):
    """The rejection comment echoes the SUBMITTER's field values, which are exactly what the
    guard judged invalid/unsafe — so before they go into a nudge or a mail, drop control
    characters (keeping newlines) and bound the length."""
    clean = "".join(ch for ch in (text or "") if ch == "\n" or (ch >= " " and ch != "\x7f"))
    return clean if len(clean) <= limit else clean[:limit] + "…"


def _escalate_guard_rejected_marker(mid, branch, source_bead, author, rejection_text, age_sec, rstate):
    """ga-hp4wrx: tell whoever must act that the GUARD rejected this marker and it was NOT
    requeued. Nudge the author (gate.submitted_by) first; if there is no author or the nudge
    fails (the author's session is often already retired — ga-xj6rp0), mail the Mayor instead,
    so a retired author cannot swallow the signal. Only a DELIVERED message stamps the marker
    (grw-guard-rejected label + in-process set) so the next sweep stays silent; if both
    channels fail nothing is stamped and the next sweep tries again. Returns True when it
    acted (dry-run: True, nothing written) and False when nobody could be told."""
    shown = _clip_rejection_text(rejection_text)
    if GRW_DRY_RUN:
        print("[watchdog] requeue DRY-RUN would ESCALATE guard-rejected error marker %s to %s (not requeued): %s"
              % (mid, author or "mayor", shown.splitlines()[0] if shown else "?"), flush=True)
        _recovery_ledger("would_escalate_guard_rejected", {"marker": mid, "author": author, "dry_run": True})
        return True
    nudge = (
        "Your marker %s (branch %s, bead %s) was REJECTED by the quality-gate guard and is stuck in "
        "gate-status:error. The watchdog will NOT requeue it — nothing about it changes by itself. "
        "Guard said:\n%s\nFix what the guard names and re-run /gate-done; this marker can be retired."
        % (mid, branch or "?", source_bead or "?", shown))
    via = None
    if author:
        r = sh(["gc", "--city", CITY, "session", "nudge", author, nudge, "--delivery", "wait-idle"], timeout=25)
        if r and r.returncode == 0:
            via = "nudge:%s" % author
    if via is None:
        subject = "Gate: marker %s recusado pelo guard (gate-status:error) — NÃO re-enfileirado" % mid
        body = (
            "O guard recusou o marker %s de propósito e o watchdog não o re-enfileira "
            "(re-enfileirar entrega o marker ao dispatcher, que não roda as checagens do guard).\n\n"
            "Branch: %s\nSource bead: %s\nAutor (gate.submitted_by): %s\nIdade em error: %dmin\n\n"
            "Guard disse:\n%s\n\n"
            "Ação: o autor corrige o que o guard apontou e roda /gate-done de novo; o marker antigo pode ser fechado.\n"
            "(gate-recovery-watchdog FIX 2 — ga-hp4wrx)"
        ) % (mid, branch or "?", source_bead or "?", author or "(sem autor no marker)", age_sec // 60, shown)
        r = sh(["gc", "mail", "send", "mayor", "-s", subject, "-m", body], timeout=45)
        if r and r.returncode == 0:
            via = "mail:mayor"
    if via is None:
        print("[watchdog] WARN: guard-rejected error marker %s NOT requeued, but neither the author (%s) nor the Mayor could be told — retried next sweep"
              % (mid, author or "none"), flush=True)
        _recovery_ledger("escalate_guard_rejected_failed", {"marker": mid, "author": author})
        return False
    rstate.guard_rejected_done.add(mid)
    lr = sh(["bd", "-C", CITY, "label", "add", mid, GRW_GUARD_REJECTED_LABEL, "-q"], timeout=25)
    if not (lr and lr.returncode == 0):
        print("[watchdog] WARN: %s label write FAILED on %s — remembered in-process only; a watchdog restart may tell the author once more"
              % (GRW_GUARD_REJECTED_LABEL, mid), flush=True)
    sh(["bd", "-C", CITY, "comment", mid,
        "gate-recovery-watchdog: NOT requeued — the guard rejected this marker on purpose (comment above), so error→queued would only "
        "burn attempts and bypass the guard's checks. Told %s. Fix what the guard names and re-run /gate-done. (grw ga-hp4wrx)" % via], timeout=25)
    _recovery_ledger("escalated_guard_rejected", {"marker": mid, "branch": branch, "source_bead": source_bead,
                                                  "via": via, "age_min": age_sec // 60})
    print("[watchdog] ESCALATED guard-rejected error marker %s via %s — NOT requeued" % (mid, via), flush=True)
    return True


def _mail_oscillating_error_marker(mid, branch, source_bead, rig_name, req_count,
                                    max_attempts, age_sec, resolved):
    """ga-rwzj: durable, actionable escalation for a gate-status:error marker that
    exhausted its requeue cap. notify() (the caller's other escalation) is a
    transient push — if the Mayor is away when it fires, the signal is gone with
    nothing left to act on; that gap stranded 4 markers 9.9-11.6h until a human
    counted them by hand. This mail is SECONDARY (best-effort, never blocks the
    notify) but persists in the inbox with the branch, a source-clean check, and
    the ready-to-run re-submit command already spelled out, so whoever reads it
    hours later doesn't have to reconstruct context from scratch."""
    clean_desc = (
        "source bead NÃO resolvido (query falhou ou bead sumiu) — confirme o estado "
        "do source ANTES de reenfileirar"
    ) if not resolved else (
        "source aberto e sem gate:needs-human — reenfileirar é seguro SE a causa raiz "
        "(root) já foi corrigida; senão vai re-errorar de novo"
    )
    resubmit_cmd = (
        "bd -C %s label remove %s gate-status:error -q && "
        "bd -C %s label add %s gate-status:queued -q"
    ) % (CITY, mid, CITY, mid)
    subject = "Gate: marker %s preso oscilando em gate-status:error" % mid
    body = (
        "Marker %s esgotou o cap de auto-requeue (%d/%d tentativas) e continua "
        "re-errorando. O watchdog PAROU — não é mais transiente, precisa de você.\n\n"
        "Branch: %s\n"
        "Source bead: %s (%s)\n"
        "Idade em gate-status:error: %dmin\n"
        "Source-clean-check: %s\n\n"
        "Comando de re-submit pronto (rode DEPOIS de confirmar a causa raiz):\n"
        "  %s\n\n"
        "(gate-recovery-watchdog FIX 2 — escalação de oscillating-error, ga-rwzj)"
    ) % (mid, req_count, max_attempts, branch or "?", source_bead or "?", rig_name or "?",
         age_sec // 60, clean_desc, resubmit_cmd)
    r = sh(["gc", "mail", "send", "mayor", "-s", subject, "-m", body], timeout=45)
    if not (r and r.returncode == 0):
        print("[watchdog] WARN: gc mail send mayor FAILED for oscillating marker %s — notify still sent (grw)"
              % mid, flush=True)


def _close_guard_refused_marker(mid, source_bead, branch):
    """Close a guard-refused gate-status:error marker (label gate-guard:refused*), VERIFIED
    (ga-o2dlg8 shape, audit of 72dc10768 finding 5): the close comes FIRST and only a
    returncode-0 close flips the status to superseded and claims success in the log and the
    ledger. A failed close leaves gate-status:error in place — still selected by the next
    sweep, which retries — and says CLOSE FAILED with the stderr. The guard itself closes
    the marker at refusal time since 07/10 afternoon; this is the backstop for a failed
    guard close. Returns True only when the marker is closed (dry-run: True, nothing written)."""
    why = ("guard refusal (label gate-guard:refused*) — a guard's no is a decision, not an infra error; "
           "not requeued, closed after the %d-min grace (ga-ufskhy 07/10)" % ERROR_REQUEUE_MINUTES)
    if GRW_DRY_RUN:
        print("[watchdog] requeue DRY-RUN would CLOSE guard-refused error marker %s (%s)" % (mid, why), flush=True)
        _recovery_ledger("would_close_guard_refused_marker", {"marker": mid, "source_bead": source_bead, "branch": branch, "dry_run": True})
        return True
    cr = sh(["bd", "-C", CITY, "close", mid, "-r", "marker %s closed by gate-recovery-watchdog: %s" % (mid, why)], timeout=25)
    if cr and cr.returncode == 0:
        set_gate_status_py(mid, "superseded")
        _recovery_ledger("closed_guard_refused_marker", {"marker": mid, "source_bead": source_bead, "branch": branch})
        print("[watchdog] CLOSED guard-refused error marker %s (verified close; not requeued)" % mid, flush=True)
        return True
    stderr_snip = ((cr.stderr or "") if cr else "(sh() returned None — exception or timeout)")[:300]
    print("[watchdog] guard-refused error marker %s CLOSE FAILED (returncode=%s): %s — left in gate-status:error, retried next sweep"
          % (mid, (cr.returncode if cr else "N/A"), stderr_snip), flush=True)
    _recovery_ledger("close_guard_refused_marker_failed", {"marker": mid, "source_bead": source_bead, "branch": branch,
                                                            "returncode": (cr.returncode if cr else None), "stderr": stderr_snip})
    return False


def requeue_error_markers(now, rstate):
    """FIX 2: auto-requeue a STUCK gate-status:error marker (error → queued) — the
    error→queued flip the Mayor did by hand ~6x today. Bounded per sweep, dry-run
    aware, fully fail-safe. Carve-outs: a marker whose SOURCE BEAD is closed is
    closed (not requeued); a ga-acb needs-human park is left alone; a marker that
    keeps re-erroring past ERROR_REQUEUE_MAX_ATTEMPTS is escalated to the Mayor
    instead of looped forever. A marker the GUARD rejected on purpose (its own
    'Gate guard rejected marker:' comment — ga-hp4wrx) is not a transient: it is
    never requeued, the author is told once (nudge, else Mayor mail), and an
    unreadable comments list holds the marker instead of guessing."""
    if not GRW_ENABLED or not GRW_REQUEUE_ERROR_ENABLED:
        return
    markers = _open_error_markers()
    if markers is None:
        print("[watchdog] requeue: error-marker query unavailable — fail-safe skip", flush=True)
        return
    # oldest-error first (created_at asc) so the longest-stuck marker is served first
    markers.sort(key=lambda m: _iso_epoch(m.get("created_at")) or 0.0)
    acted = 0
    unreadable = []   # ga-hp4wrx: markers whose comments could not be read this sweep (held, not requeued)
    for mk in markers:
        if acted >= ERROR_REQUEUE_MAX_PER_SWEEP:
            break
        mid = mk.get("id")
        if not mid:
            continue
        age = _gate_status_age_sec(mid, mk, "error", now)  # ga-bt12x0: not `now - updated_at`
        labels = mk.get("labels") or []
        source_bead = _label_value(mk, "source-bead:")
        rig_name = _label_value(mk, "bead-rig:")
        branch = _label_value(mk, "branch:")
        label_count = 0
        for l in labels:
            m = GRW_REQUEUE_LABEL_RE.match(l)
            if m:
                try:
                    label_count = int(m.group(1))
                except Exception:
                    label_count = 0
        req_count = max(label_count, rstate.error_requeues.get(mid, 0))
        resolved, sclosed, needs_human = _source_bead_state(source_bead, rig_name)
        # Pay for the git-ancestry check ONLY when the source is CLOSED — the sole case
        # where 'source closed' could be a FALSE 'done' (ga-hckn3, porting ga-gd706: the
        # normal dog-self-closes-its-sling-bead-on-submission doctrine closes the source
        # immediately after /gate-done, regardless of whether a reviewer ever ran).
        # Mirrors reap_orphan_and_stale_markers' FIX 4 gating exactly.
        branch_state = _branch_merged_state(branch, rig_name) if (resolved and sclosed) else "unknown"
        guard_refused = any(str(l).startswith("gate-guard:refused") for l in labels)
        # ga-hp4wrx: did the GUARD reject this marker on purpose? Three answers (rejected / none /
        # unknown), and the comments read is paid ONLY when the verdict would otherwise act on the
        # marker (requeue / oscillating) — a young, parked or done marker costs nothing extra.
        # A marker we already told the author about (label, or in-process after a failed label
        # write) is 'rejected' without re-reading anything.
        told = GRW_GUARD_REJECTED_LABEL in labels or mid in rstate.guard_rejected_done
        guard_rejection, rejection_text = ("rejected" if told else "none"), ""

        verdict_args = (age, ERROR_REQUEUE_MINUTES * 60, resolved, sclosed, needs_human,
                        req_count, ERROR_REQUEUE_MAX_ATTEMPTS, branch_state)
        verdict = error_requeue_verdict(*verdict_args, guard_refused=guard_refused,
                                        guard_rejection=guard_rejection)
        if verdict in ("requeue", "escalate:oscillating"):
            guard_rejection, rejection_text = _marker_guard_rejection(mid)
            if guard_rejection != "none":
                verdict = error_requeue_verdict(*verdict_args, guard_refused=guard_refused,
                                                guard_rejection=guard_rejection)

        if verdict == "skip:young":
            continue
        if verdict == "skip:parked-needs-human":
            if rstate.escalate_once("error-parked:%s" % mid, now):
                print("[watchdog] error marker %s parked (source %s needs-human) — left for human (grw)"
                      % (mid, source_bead), flush=True)
            continue
        if verdict == "hold:rejection-unknown":
            unreadable.append(mid)       # inert: not requeued; ONE batched alarm after the loop
            continue
        if verdict == "escalate:guard-rejected":
            if told:
                continue                 # the author already knows; nothing to requeue, nothing to repeat
            author = (mk.get("metadata") or {}).get("gate.submitted_by") or ""
            if _escalate_guard_rejected_marker(mid, branch, source_bead, author, rejection_text, age, rstate):
                acted += 1
            continue

        if verdict == "close:guard-refused":
            _close_guard_refused_marker(mid, source_bead, branch)
            acted += 1
            continue
        if verdict == "close:source-done":
            if GRW_DRY_RUN:
                print("[watchdog] requeue DRY-RUN would CLOSE error marker %s (source bead %s closed, branch %s VERIFIED merged/absent — work done)"
                      % (mid, source_bead, branch_state), flush=True)
                _recovery_ledger("would_close_done_marker", {"marker": mid, "source_bead": source_bead, "branch": branch, "branch_state": branch_state, "dry_run": True})
                acted += 1
                continue
            set_gate_status_py(mid, "superseded")
            sh(["bd", "-C", CITY, "close", mid,
                "-r", "source bead %s closed and branch %s VERIFIED merged/absent (%s) — error marker superseded (grw error-marker self-heal, ga-hckn3 hardening — merge confirmed via git ancestry, not assumed from a closed source)"
                % (source_bead, branch or "?", branch_state)], timeout=25)
            _recovery_ledger("closed_done_marker", {"marker": mid, "source_bead": source_bead, "branch": branch, "branch_state": branch_state})
            print("[watchdog] CLOSED done error marker %s (source %s closed, branch %s)" % (mid, source_bead, branch_state), flush=True)
            acted += 1
            continue

        if verdict == "escalate:oscillating":
            if rstate.escalate_once("error-osc:%s" % mid, now):
                notify("🚨 Gate: marker %s (branch %s) re-erra em loop — já re-enfileirei %dx e continua falhando. Precisa de você (não é transiente). (grw)"
                       % (mid, branch or "?", req_count), 5)
                _grw_ledger("human-touch", {"ts": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
                            "source_daemon": "gate-recovery-watchdog", "stage": "revisa", "kind": "technical",
                            "bead_id": source_bead or "", "reason": "error marker %s oscillating (%d watchdog requeues, still re-errors) — needs human" % (mid, req_count)}, fail_open=True)
                _mail_oscillating_error_marker(mid, branch, source_bead, rig_name, req_count,
                                                ERROR_REQUEUE_MAX_ATTEMPTS, age, resolved)
                print("[watchdog] ESCALATED oscillating error marker %s (%d requeues, still re-errors) — NOT requeued again" % (mid, req_count), flush=True)
            continue

        # verdict == "requeue"
        if GRW_DRY_RUN:
            print("[watchdog] requeue DRY-RUN would re-queue error marker %s (branch %s, %dm in error, attempt %d/%d) → gate-status:queued"
                  % (mid, branch or "?", age // 60, req_count + 1, ERROR_REQUEUE_MAX_ATTEMPTS), flush=True)
            _recovery_ledger("would_requeue_error", {"marker": mid, "branch": branch, "age_min": age // 60,
                             "attempt": req_count + 1, "dry_run": True})
            acted += 1
            continue
        # stamp the restart-safe counter FIRST (so a crash mid-op cannot lose the
        # oscillation history and loop forever), then flip error→queued.
        for l in labels:
            if GRW_REQUEUE_LABEL_RE.match(l):
                sh(["bd", "-C", CITY, "label", "remove", mid, l, "-q"])
        sh(["bd", "-C", CITY, "label", "add", mid, "grw-requeue:%d" % (req_count + 1), "-q"])
        rstate.error_requeues[mid] = req_count + 1
        set_gate_status_py(mid, "queued")
        sh(["bd", "-C", CITY, "comment", mid,
            "gate-recovery-watchdog: auto-requeued gate-status:error→queued after %dm stuck in error (attempt %d/%d). A transient dispatcher error/ghost-yield/reclaim left this marker stranded; the dispatcher only re-processes queued markers. (grw error-marker self-heal — the manual error→queued the Mayor did ~6x/day)"
            % (age // 60, req_count + 1, ERROR_REQUEUE_MAX_ATTEMPTS)], timeout=25)
        _recovery_ledger("requeue_error", {"marker": mid, "branch": branch, "source_bead": source_bead,
                         "age_min": age // 60, "attempt": req_count + 1})
        notify("Gate self-heal: marker %s re-enfileirado (error→queued, branch %s, %dmin travado, tentativa %d/%d). Você não precisa agir."
               % (mid, branch or "?", age // 60, req_count + 1, ERROR_REQUEUE_MAX_ATTEMPTS), 3)
        print("[watchdog] REQUEUED error marker %s (branch %s, %dm, attempt %d/%d)"
              % (mid, branch or "?", age // 60, req_count + 1, ERROR_REQUEUE_MAX_ATTEMPTS), flush=True)
        acted += 1
    if unreadable and rstate.escalate_once("error-rejection-unknown", now):
        ids = ", ".join(unreadable[:8]) + (" …" if len(unreadable) > 8 else "")
        notify("⚠️ Gate: não consegui ler os comentários de %d marker(s) em gate-status:error (%s) — NÃO re-enfileirei: sem saber se o guard recusou de propósito, "
               "re-enfileirar pode mandar um marker recusado ao revisor sem o guard. Verifique bd/Dolt; volto a tentar a cada varredura. (grw ga-hp4wrx)"
               % (len(unreadable), ids), 4)
        print("[watchdog] HELD %d error marker(s) — comments unreadable, NOT requeued (ga-hp4wrx): %s" % (len(unreadable), ids), flush=True)
    if acted:
        print("[watchdog] error-requeue sweep: %d marker(s) actioned%s" % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def _open_deferred_markers():
    """[marker dicts] type:quality-gate-marker + gate-status:deferred + open, in HQ.
    None on query failure (fail-safe skip)."""
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", *MARKER_LIST_FLAGS, "-l", "type:quality-gate-marker",  # ga-h199q, ga-oi8gb4
            "-l", "gate-status:deferred", "--status", "open", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return None
    try:
        return json.loads(r.stdout) or []
    except Exception:
        return None


def _mail_oscillating_deferred_marker(mid, branch, source_bead, rig_name, attempts,
                                       max_attempts, age_sec):
    """ga-76kc: durable, actionable escalation for a gate-status:deferred marker that
    exhausted DEFERRED_REQUEUE_MAX_ATTEMPTS while its author WAS derivable —
    deferred_requeue_verdict() only returns escalate:oscillating when
    has_derivable_author is True (an unresolvable marker takes close:unresolvable
    instead, a separate path), so there is no "unresolved" branch to describe here
    the way _mail_oscillating_error_marker's clean_desc has. Mirrors that function
    (added in the ga-rwzj fix) for the deferred path: notify() (the caller's other
    escalation) is a transient push — if the Mayor is away when it fires, the
    signal is gone with nothing left to act on. This mail is SECONDARY
    (best-effort, never blocks the notify) but persists in the inbox with the
    branch and the ready-to-run re-submit command already spelled out, so whoever
    reads it hours later doesn't have to reconstruct context from scratch."""
    author_desc = (
        "author JÁ era derivável (gate.submitted_by do marker OU os campos do "
        "source bead) quando o watchdog esgotou o cap de requeue — o requeue "
        "automático não é o problema; o dispatcher/guard está re-deferindo por "
        "outro motivo. Investigue esse motivo antes de reenfileirar de novo"
    )
    resubmit_cmd = (
        "bd -C %s label remove %s gate-status:deferred -q && "
        "bd -C %s label add %s gate-status:queued -q"
    ) % (CITY, mid, CITY, mid)
    subject = "Gate: marker %s preso oscilando em gate-status:deferred" % mid
    body = (
        "Marker %s esgotou o cap de auto-requeue (%d/%d tentativas) e continua "
        "voltando pra gate-status:deferred. O watchdog PAROU — não é mais "
        "transiente, precisa de você.\n\n"
        "Branch: %s\n"
        "Source bead: %s (%s)\n"
        "Idade em gate-status:deferred: %dmin\n"
        "Author-derivability-check: %s\n\n"
        "Comando de re-submit pronto (rode DEPOIS de investigar por que ele re-defere):\n"
        "  %s\n\n"
        "(gate-recovery-watchdog FIX 7 — escalação de oscillating-deferred, ga-76kc)"
    ) % (mid, attempts, max_attempts, branch or "?", source_bead or "?", rig_name or "?",
         age_sec // 60, author_desc, resubmit_cmd)
    r = sh(["gc", "mail", "send", "mayor", "-s", subject, "-m", body], timeout=45)
    if not (r and r.returncode == 0):
        print("[watchdog] WARN: gc mail send mayor FAILED for oscillating deferred marker %s — notify still sent (grw)"
              % mid, flush=True)


def requeue_deferred_markers(now, rstate):
    """FIX 7 (ga-y1kk): recover a gate-status:deferred marker — the dead-end nothing
    else re-reads (quality-gate-dispatcher.sh Step 3's AUTHOR-derivation fail-safe, and
    quality-gate-guard.sh Step 5's own copy, both dead-end here). A blind requeue rarely
    helps (the marker got stuck precisely because AUTHOR couldn't be derived), so this
    only requeues once the marker's own gate.submitted_by metadata (set by a partial
    manual recovery) or the source bead's assignee/created_by/owner now resolves. If it
    never does across DEFERRED_REQUEUE_MAX_ATTEMPTS sweeps, the marker is closed with an
    explicit reason — but never on a single sweep's query blip. Bounded per sweep,
    dry-run aware, fully fail-safe."""
    if not GRW_ENABLED or not GRW_REQUEUE_DEFERRED_ENABLED:
        return
    markers = _open_deferred_markers()
    if markers is None:
        print("[watchdog] requeue: deferred-marker query unavailable — fail-safe skip", flush=True)
        return
    # oldest-deferred first (created_at asc) so the longest-stuck marker is served first
    markers.sort(key=lambda m: _iso_epoch(m.get("created_at")) or 0.0)
    acted = 0
    for mk in markers:
        if acted >= DEFERRED_REQUEUE_MAX_PER_SWEEP:
            break
        mid = mk.get("id")
        if not mid:
            continue
        age = _gate_status_age_sec(mid, mk, "deferred", now)  # ga-bt12x0: not `now - updated_at`
        labels = mk.get("labels") or []
        source_bead = _label_value(mk, "source-bead:")
        rig_name = _label_value(mk, "bead-rig:")
        branch = _label_value(mk, "branch:")
        label_count = 0
        for l in labels:
            m = GRW_DEFER_REQUEUE_LABEL_RE.match(l)
            if m:
                try:
                    label_count = int(m.group(1))
                except Exception:
                    label_count = 0
        attempts = max(label_count, rstate.deferred_requeues.get(mid, 0))
        marker_meta = mk.get("metadata") or {}
        resolved, sclosed, needs_human = _source_bead_state(source_bead, rig_name)
        has_author = bool(marker_meta.get("gate.submitted_by")) or (
            resolved and _source_bead_has_author_fields(source_bead, rig_name))
        # Pay for the git-ancestry check ONLY when the source is CLOSED — the sole case
        # where 'source closed' could be a FALSE 'done' (ga-gd706: the normal
        # dog-self-closes-its-sling-bead-on-submission doctrine closes the source
        # immediately after /gate-done, regardless of whether a reviewer ever ran).
        # Mirrors reap_orphan_and_stale_markers' FIX 4 gating exactly.
        branch_state = _branch_merged_state(branch, rig_name) if (resolved and sclosed) else "unknown"
        verdict = deferred_requeue_verdict(age, DEFERRED_REQUEUE_MINUTES * 60, resolved,
                                           sclosed, needs_human, has_author, attempts,
                                           DEFERRED_REQUEUE_MAX_ATTEMPTS, branch_state)

        if verdict == "skip:young":
            continue
        if verdict == "skip:parked-needs-human":
            if rstate.escalate_once("deferred-parked:%s" % mid, now):
                print("[watchdog] deferred marker %s parked (source %s needs-human) — left for human (grw)"
                      % (mid, source_bead), flush=True)
            continue

        if verdict == "close:source-done":
            if GRW_DRY_RUN:
                print("[watchdog] requeue DRY-RUN would CLOSE deferred marker %s (source bead %s closed — work done)"
                      % (mid, source_bead), flush=True)
                _recovery_ledger("would_close_done_deferred_marker", {"marker": mid, "source_bead": source_bead, "branch": branch, "dry_run": True})
                acted += 1
                continue
            set_gate_status_py(mid, "superseded")
            sh(["bd", "-C", CITY, "close", mid,
                "-r", "source bead %s closed and branch %s VERIFIED merged/absent (%s) — deferred marker superseded (grw deferred-marker self-heal, ga-gd706 hardening of ga-y1kk — merge confirmed via git ancestry, not assumed from a closed source)"
                % (source_bead, branch or "?", branch_state)], timeout=25)
            _recovery_ledger("closed_done_deferred_marker", {"marker": mid, "source_bead": source_bead, "branch": branch, "branch_state": branch_state})
            print("[watchdog] CLOSED done deferred marker %s (source %s closed)" % (mid, source_bead), flush=True)
            acted += 1
            continue

        if verdict == "skip:unresolvable":
            if not GRW_DRY_RUN:
                for l in labels:
                    if GRW_DEFER_REQUEUE_LABEL_RE.match(l):
                        sh(["bd", "-C", CITY, "label", "remove", mid, l, "-q"])
                sh(["bd", "-C", CITY, "label", "add", mid, "grw-defer-requeue:%d" % (attempts + 1), "-q"])
                rstate.deferred_requeues[mid] = attempts + 1
            print("[watchdog] deferred marker %s source %s still unresolvable (attempt %d/%d)%s"
                  % (mid, source_bead or "?", attempts + 1, DEFERRED_REQUEUE_MAX_ATTEMPTS,
                     " (DRY_RUN, not persisted)" if GRW_DRY_RUN else ""), flush=True)
            continue

        if verdict == "close:unresolvable":
            if GRW_DRY_RUN:
                print("[watchdog] requeue DRY-RUN would CLOSE unresolvable deferred marker %s (source %s — no derivable author after %d attempts)"
                      % (mid, source_bead or "?", attempts), flush=True)
                _recovery_ledger("would_close_unresolvable_deferred_marker", {"marker": mid, "source_bead": source_bead, "branch": branch, "dry_run": True})
                acted += 1
                continue
            set_gate_status_py(mid, "superseded")
            sh(["bd", "-C", CITY, "close", mid,
                "-r", "gate-recovery-watchdog: source bead %s unresolvable (no assignee/created_by/owner/gate.submitted_by) after %d attempts over %dm in gate-status:deferred — closing so it does not rot silently (ga-y1kk); re-submit /gate-done if branch %s still needs review"
                % (source_bead or "?", attempts, age // 60, branch or "?")], timeout=25)
            _recovery_ledger("closed_unresolvable_deferred_marker", {"marker": mid, "source_bead": source_bead, "branch": branch, "attempts": attempts})
            notify("Gate: marker %s (branch %s) ficou %dmin em deferred sem author derivável (source %s) — fechei após %d tentativas pra não apodrecer em silêncio. Re-submeta /gate-done se o branch ainda precisa de review. (grw, ga-y1kk)"
                   % (mid, branch or "?", age // 60, source_bead or "?", attempts), 4)
            print("[watchdog] CLOSED unresolvable deferred marker %s (source %s, %d attempts)" % (mid, source_bead, attempts), flush=True)
            acted += 1
            continue

        if verdict == "escalate:oscillating":
            if rstate.escalate_once("deferred-osc:%s" % mid, now):
                notify("🚨 Gate: marker %s (branch %s) volta pra deferred mesmo com author derivável em %s — já re-enfileirei %dx e continua falhando. Precisa de você. (grw)"
                       % (mid, branch or "?", source_bead or "?", attempts), 5)
                _grw_ledger("human-touch", {"ts": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
                            "source_daemon": "gate-recovery-watchdog", "stage": "revisa", "kind": "technical",
                            "bead_id": source_bead or "", "reason": "deferred marker %s oscillating (%d watchdog requeues, still re-defers despite derivable author) — needs human" % (mid, attempts)}, fail_open=True)
                _mail_oscillating_deferred_marker(mid, branch, source_bead, rig_name, attempts,
                                                   DEFERRED_REQUEUE_MAX_ATTEMPTS, age)
                print("[watchdog] ESCALATED oscillating deferred marker %s (%d attempts, still re-defers) — NOT requeued again" % (mid, attempts), flush=True)
            continue

        # verdict == "requeue"
        if GRW_DRY_RUN:
            print("[watchdog] requeue DRY-RUN would re-queue deferred marker %s (branch %s, %dm deferred, attempt %d/%d) → gate-status:queued"
                  % (mid, branch or "?", age // 60, attempts + 1, DEFERRED_REQUEUE_MAX_ATTEMPTS), flush=True)
            _recovery_ledger("would_requeue_deferred", {"marker": mid, "branch": branch, "age_min": age // 60,
                             "attempt": attempts + 1, "dry_run": True})
            acted += 1
            continue
        for l in labels:
            if GRW_DEFER_REQUEUE_LABEL_RE.match(l):
                sh(["bd", "-C", CITY, "label", "remove", mid, l, "-q"])
        sh(["bd", "-C", CITY, "label", "add", mid, "grw-defer-requeue:%d" % (attempts + 1), "-q"])
        rstate.deferred_requeues[mid] = attempts + 1
        set_gate_status_py(mid, "queued")
        sh(["bd", "-C", CITY, "comment", mid,
            "gate-recovery-watchdog: auto-requeued gate-status:deferred→queued after %dm stuck deferred (source %s now has a derivable author; attempt %d/%d). The dispatcher's own AUTHOR fail-safe dead-ends at deferred with nothing re-reading it (ga-y1kk) — this sweep is that re-read. (grw deferred-marker self-heal)"
            % (age // 60, source_bead or "?", attempts + 1, DEFERRED_REQUEUE_MAX_ATTEMPTS)], timeout=25)
        _recovery_ledger("requeue_deferred", {"marker": mid, "branch": branch, "source_bead": source_bead,
                         "age_min": age // 60, "attempt": attempts + 1})
        notify("Gate self-heal: marker %s re-enfileirado (deferred→queued, branch %s, %dmin travado, tentativa %d/%d). Você não precisa agir."
               % (mid, branch or "?", age // 60, attempts + 1, DEFERRED_REQUEUE_MAX_ATTEMPTS), 3)
        print("[watchdog] REQUEUED deferred marker %s (branch %s, %dm, attempt %d/%d)"
              % (mid, branch or "?", age // 60, attempts + 1, DEFERRED_REQUEUE_MAX_ATTEMPTS), flush=True)
        acted += 1
    if acted:
        print("[watchdog] deferred-requeue sweep: %d marker(s) actioned%s" % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def _open_quality_gate_marker_sources():
    """set() of every source-bead: value referenced by an OPEN type:quality-gate-marker,
    ANY gate-status (queued/ready/claimed/dispatching/running/error/deferred all count —
    FIX 8 only needs to know SOMETHING still tracks the bead, not which phase). None on
    query failure (fail-safe: caller aborts the whole sweep rather than risk treating a
    bead as unreferenced because we simply failed to see its marker)."""
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", *MARKER_LIST_FLAGS, "-l", "type:quality-gate-marker",  # ga-h199q, ga-oi8gb4
            "--status", "open", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return None
    try:
        rows = json.loads(r.stdout) or []
    except Exception:
        return None
    out = set()
    for row in rows:
        src = _label_value(row, "source-bead:")
        if src:
            out.add(src)
    return out


def _gate_label_is_post_merge(labels):
    """PURE (no I/O, unit-tested) — FIX 8 guard (ga-1ze3fr): a bead carrying
    gate:passed, or any delivery:* label, already passed the gate and merged;
    its lingering gate:queued/gate:reviewing label is stale HISTORY (the
    dispatcher's PASS path never strips it), not a stuck phantom state. Before
    this guard, FIX 8 saw "label present, no open marker" and could not tell
    that apart from a genuinely stranded label — it cleared the label and
    declared the bead "a dispatch candidate again" while delivery was still in
    flight (e.g. NEEDS_GUARDED_RESTART), and the painel's route-backfill then
    re-added gc.routed_to, handing the bead to the pool as a false P0 (the
    ga-1ze3fr class: wa-r4ehy.2, wa-q0crq, wa-gabee). True → exclude this bead
    from FIX 8 candidacy, regardless of marker state."""
    labels = labels or []
    if "gate:passed" in labels:
        return True
    return any(l.startswith("delivery:") for l in labels)


def _beads_with_gate_label(label):
    """[(bead_id, store), ...] for every open/in_progress bead across HQ + every known
    rig carrying `label` (gate:queued or gate:reviewing) — a marker's source bead can
    live in any rig, not just HQ (mirrors FIX 4's _source_review_state rig resolution).
    Excludes any bead where _gate_label_is_post_merge() is True (gate:passed or
    delivery:* — already merged, in delivery, not a phantom candidate; ga-1ze3fr).
    None on ANY store query failure (fail-safe: FIX 8 aborts the whole sweep rather than
    scan a partial rig population and risk false-clearing based on incomplete data)."""
    stores = [CITY] + [p for p in _rig_paths().values() if p and p != CITY]
    out = []
    for store in stores:
        r = sh(["bash", BD_LIST_CACHED, "-C", store, "list", "-l", label,  # ga-h199q
                "--status", "open,in_progress", "--json"], timeout=25)
        if not r or r.returncode != 0:
            return None
        try:
            rows = json.loads(r.stdout) or []
        except Exception:
            return None
        for row in rows:
            row_labels = row.get("labels") or []
            if label in row_labels and not _gate_label_is_post_merge(row_labels):
                out.append((row.get("id"), store))
    return out


def children_marker_verdict(child_rows, referenced):
    """PURE (no I/O, unit-tested) — FIX 8 mother shield (ga-vdac4cj). Given the rows of
    `bd list --parent <bead>` (or None when that read failed) and the set of source-bead:
    values of the OPEN gate markers, is this bead a MOTHER whose work belongs to its children?
      'held'    — at least one NOT-closed child is itself referenced by an open marker. The
                  mother's own gate:queued/gate:reviewing label is then LEGITIMATE (a sliced
                  feature, E11: the slices hold the markers, the mother carries the label as
                  the "the gate has this" signal), so it is not a phantom and must not be cleared.
      'none'    — the children were READ and none of them is open-and-marked (no children at
                  all counts: that is the plain phantom this fix was written for, ga-yzw06).
      'unknown' — the children could not be read (None / not a list / a row that is not an
                  object or has no id). Never 'none': a failed read must not become "no
                  children", because 'none' lets FIX 8 strip the label and hand the mother to
                  the pool (the ga-vdac4cj incident)."""
    if not isinstance(child_rows, list):
        return "unknown"
    held = False
    for row in child_rows:
        if not isinstance(row, dict) or not str(row.get("id") or "").strip():
            return "unknown"
        if str(row.get("status") or "") == "closed":
            continue
        if row.get("id") in referenced:
            held = True
    return "held" if held else "none"


_FIX8_MOTHER_LOGGED = set()  # (bead, verdict) pairs already announced, so a held mother is one log line, not one per sweep


def _bead_children_state(store, bid, referenced):
    """'held' | 'none' | 'unknown' for `bid` (see children_marker_verdict). One `bd list --parent`
    read, FRESH on purpose (not bd-list-cached.sh): the answer decides whether a label is
    stripped, and a child that gained its marker a moment ago must not be missed.
    vazio (`[]` with rc 0, which is also what a parent with no children answers) → 'none';
    falhou/ilegível (bd rc≠0, timeout, blank output, output that is not a JSON array) → 'unknown'."""
    r = sh(["bd", "-C", store, "list", "--parent", bid, "--json", "--limit", "0"], timeout=25)
    if not r or r.returncode != 0:
        return "unknown"
    try:
        rows = json.loads(r.stdout) if (r.stdout or "").strip() else None
    except Exception:
        return "unknown"
    return children_marker_verdict(rows, referenced)


def orphan_gate_label_verdict(confirm_hits, confirm_threshold):
    """PURE decision (no I/O, unit-tested) for FIX 8: has a (bead, gate:queued-or-
    -reviewing label) pair now been seen unreferenced by any open marker across enough
    CONSECUTIVE sweeps to act?
      'clear' — confirm_hits >= confirm_threshold: safe to strip the phantom label.
      'wait'  — not yet confirmed; could still be a marker-visibility race."""
    return "clear" if confirm_hits >= confirm_threshold else "wait"


def _update_orphan_gate_label_hits(hits_state, candidate_keys):
    """PURE (no I/O, unit-tested): the CONSECUTIVE-sweep counting rule in one place.
    hits_state is the current {(bead_id, label): consecutive_count}; candidate_keys is
    the SET of (bead_id, label) pairs detected as orphan-candidates THIS sweep (label
    present, no open marker references it). Returns the NEXT hits_state: every
    candidate's count +1, and — critically — every key NOT in candidate_keys this sweep
    is DROPPED, not merely frozen. A pair that was a candidate for 2 sweeps and then
    isn't (a marker appeared, or the label was cleared some other way) starts over from
    0 if it ever reappears, rather than resuming from 2. That drop-not-freeze rule is
    what makes ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD a CONSECUTIVE-sweep guard against the
    marker-visibility race (a marker gate-done.md just created may not be queryable yet)
    rather than a cumulative "seen enough times ever" counter, which a single missed
    sweep would already have satisfied via unrelated intermittent hits."""
    return {key: hits_state.get(key, 0) + 1 for key in candidate_keys}


def reap_orphan_gate_labels(now, rstate):
    """FIX 8 (ga-yzw06): clear a SOURCE bead's gate:queued/gate:reviewing label when NO
    open quality-gate-marker references it at all — see the FIX 8 constants-block
    docstring above for the full incident/rationale. This function owns HOW (candidate
    gather, hysteresis bookkeeping, apply); the constants block owns WHY.

    Scope is deliberately label-only: never touches story:*/status/assignee. Verified
    against the live board's own source (whatsapp_automation/daemons/painel_visibilidade.py,
    function _load_kanban and its helpers _qualifies_for_triagem/_is_auto_dispatch_card/
    _is_automation_bead) — grepped for "gate:queued": ZERO hits. Column placement keys
    on story:*/status/assignee/live-session only; gate:* labels are never read for it, and
    the dedicated Gate column is populated from live MARKERS (_place_gate_cards), not from
    the source's label either. gate-done.md only ADDS gate:queued on marker creation; it
    never removes story:*. So story:*/status/assignee are already intact on every orphan
    this function will ever see, and clearing the phantom gate:* label cannot drop a bead
    off the board — there is nothing to "restore". A stale ASSIGNEE (dead builder session)
    is a separate, already-solved problem: packs/town-deltas/assets/scripts/orphan-sweep.sh
    resets in-progress beads assigned to dead agents on its own 5min-cooldown sweep,
    independent of gate:* labels — this function does not duplicate that.

    Mothers (ga-vdac4cj): a bead whose children carry the gate markers is not a phantom - the
    feature was sliced (E11) and the label on the mother is the legitimate "the gate has this".
    Clearing it made the mother a probe candidate and the pool dispatched a session onto a bead with
    nothing left to build (measured 31/10: ga-hfx1kou, dog refused; wa-zmxywv.18/.19/.30, 2 workers
    refused). A bead with an open child that IS referenced by an open marker is skipped, and so is one
    whose children cannot be read (children_marker_verdict: held / none / unknown).

    Hysteresis via rstate.orphan_gate_label_hits (see orphan_gate_label_verdict): a
    (bead_id, label) pair must be re-detected as a candidate on ORPHAN_GATE_LABEL_
    CONFIRM_THRESHOLD consecutive sweeps before it is cleared. Any pair NOT re-detected
    this sweep (label gone, or a marker now references it) is pruned from the ledger —
    that pruning is what makes the count consecutive rather than "seen N times ever"
    (same shape as packs/town-deltas orphan-sweep.sh's CONFIRM_THRESHOLD ledger).

    Bounded, dry-run-aware, fully fail-safe: any store query failure this sweep (HQ or
    any rig, for either the marker-source set or a labeled-bead scan) aborts the WHOLE
    sweep — never act on a partial population."""
    if not GRW_ENABLED or not GRW_REAP_ORPHAN_GATE_LABEL_ENABLED:
        return
    referenced = _open_quality_gate_marker_sources()
    if referenced is None:
        return  # query failure → fail-safe skip (no blind action)
    candidates = {}  # (bead_id, label) -> store, for every unreferenced sighting this sweep
    mother_state = {}  # bead_id -> 'held'|'none'|'unknown' (one children read per bead per sweep, even if it carries both labels)
    for label in ("gate:queued", "gate:reviewing"):
        beads = _beads_with_gate_label(label)
        if beads is None:
            return  # a store failed to answer → abort the WHOLE sweep, never act on a partial scan
        for bid, store in beads:
            if not bid or bid in referenced:
                continue
            # ga-vdac4cj: a MOTHER of a sliced feature (E11) has no marker of its own - its open children carry them - so
            # "no marker references this bead" is not "phantom" for it. Three states (children_marker_verdict):
            # held -> legitimate label, not a candidate; none -> the plain phantom, candidate as before;
            # unknown (children unreadable) -> not a candidate THIS sweep either (the ledger drops it, so a flapping read
            # never accumulates toward a clear) and said on the log, never a silent "no children".
            if bid not in mother_state:
                mother_state[bid] = _bead_children_state(store, bid, referenced)
            if mother_state[bid] != "none":
                if (bid, mother_state[bid]) not in _FIX8_MOTHER_LOGGED:
                    _FIX8_MOTHER_LOGGED.add((bid, mother_state[bid]))
                    print("[watchdog] FIX8 SKIP %s on %s: %s (ga-vdac4cj)"
                          % (label, bid, "an open child holds a gate marker - the mother's label is legitimate"
                             if mother_state[bid] == "held" else "its children could not be read - not treating it as a phantom"),
                          flush=True)
                continue
            candidates[(bid, label)] = store
    rstate.orphan_gate_label_hits = _update_orphan_gate_label_hits(rstate.orphan_gate_label_hits, set(candidates))
    to_clear = [(bid, candidates[(bid, label)], label, hits)
                for (bid, label), hits in rstate.orphan_gate_label_hits.items()
                if orphan_gate_label_verdict(hits, ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD) == "clear"]
    acted = 0
    for bid, store, label, hits in to_clear:
        if acted >= ORPHAN_GATE_LABEL_MAX_PER_SWEEP:
            break
        if GRW_DRY_RUN:
            print("[watchdog] FIX8 DRY would clear orphan %s on %s (confirmed %d/%d sweeps, no open marker)"
                  % (label, bid, hits, ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD), flush=True)
            _recovery_ledger("would_clear_orphan_gate_label",
                             {"bead": bid, "label": label, "store": store, "hits": hits, "dry_run": True})
            acted += 1
            continue
        sh(["bd", "-C", store, "label", "remove", bid, label, "-q"], timeout=20)
        sh(["bd", "-C", store, "comment", bid,
            "grw FIX8: cleared PHANTOM %s (no open quality-gate-marker referenced this bead across %d consecutive sweeps — Pilot's ingate filter was skipping it and the gate dispatcher had nothing to drain; the ga-yzw06 class). Bead is a dispatch candidate again. If it is still assigned to a dead session, orphan-sweep.sh resets that separately on its own sweep."
            % (label, hits)], timeout=20)
        _recovery_ledger("clear_orphan_gate_label", {"bead": bid, "label": label, "store": store, "confirm_hits": hits})
        notify("Gate self-heal: label fantasma %s limpo em %s (sem marker há %d sweeps seguidos — ga-yzw06). Virou candidato de novo pro Pilot." % (label, bid, hits), 3)
        print("[watchdog] FIX8 CLEARED orphan %s on %s (no marker across %d consecutive sweeps) — Pilot/gate candidacy restored"
              % (label, bid, hits), flush=True)
        del rstate.orphan_gate_label_hits[(bid, label)]
        acted += 1
    if acted:
        print("[watchdog] FIX8 orphan gate-label sweep: %d bead(s) actioned%s" % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def _open_needs_rebase_markers():
    """[marker dicts] type:quality-gate-marker + gate-status:needs-rebase + open, in
    HQ (the dispatcher's domain — mirrors _open_error_markers/_open_deferred_markers).
    None on query failure (fail-safe skip)."""
    r = sh(["bash", BD_LIST_CACHED, "-C", CITY, "list", *MARKER_LIST_FLAGS, "-l", "type:quality-gate-marker",  # ga-h199q, ga-oi8gb4
            "-l", "gate-status:needs-rebase", "--status", "open", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return None
    try:
        return json.loads(r.stdout) or []
    except Exception:
        return None


def conflict_repair_state(marker_id, now):
    """(state, bead_id) of the dog-pool repair bead for the MARKER marker_id (ga-buqnjc). Three states, never two:
      'open'    — a NOT-closed bead labelled gate-conflict-repair + conflict-repair-of:<marker_id>
                  exists and is younger than NEEDS_REBASE_REPAIR_GRACE_MINUTES
      'stale'   — one exists but is older: the dog is stuck or gone, nobody is on it
      'none'    — the list was READ and nothing for this marker is open
      'unknown' — the list could not be read (bd failed / printed non-JSON), or a row is not an object, or
                  this marker's bead has no readable status (neither open nor closed), or an open bead has
                  no parsable created_at so its age cannot be bounded
    Keyed on the MARKER, never on the branch name: a branch NAME recurs across repos in this city (HQ marker
    ga-3uct94 and WA marker ga-z9npl3 are both feat/ga-dxyvxr-quiet-hours-gate), so a bead opened for another
    repo's marker must not read as "a dog is on it" here, whereas a marker id cannot collide. The dispatcher
    writes conflict-repair-of:<marker> when it opens the bead and adds it again when it reuses an open bead for
    a second marker of the same branch+repo (gate_open_conflict_repair_bead). That also means this side needs
    no rig lookup at all — the rig value the dispatcher canonicalises never has to be re-derived here.
    Only 'open' holds the escalation (needs_rebase_verdict); 'unknown' takes the same side as 'none'
    on purpose — FIX 9 fails toward visibility. Reads real bd, not the list cache: a stale cached
    'open' would silence a Mayor escalation for as long as the cache lives."""
    if not marker_id:
        return ("none", "")
    # vazio → [] → 'none' (the list was read and nothing is open for this marker); falhou/ilegível → 'unknown' (never 'none',
    # never 'open'); both land on "escalate" in needs_rebase_verdict, so a doubtful read can only cost a Mayor mail
    r = sh(["bd", "-C", CITY, "list", "--json", "--all", "--include-infra", "--limit", "0",
            "-l", CONFLICT_REPAIR_LABEL], timeout=25)
    if not r or r.returncode != 0:
        return ("unknown", "")
    try:
        rows = json.loads(r.stdout)
    except Exception:
        return ("unknown", "")
    if not isinstance(rows, list):
        return ("unknown", "")
    want = "conflict-repair-of:%s" % marker_id
    youngest = None   # (age_sec, id) of the freshest open bead for the marker
    for row in rows:
        if not isinstance(row, dict):
            return ("unknown", "")   # a row that is not even an object cannot be ruled out as this marker's bead
        if want not in (row.get("labels") or []):
            continue
        status = row.get("status")
        if not isinstance(status, str) or not status:
            return ("unknown", str(row.get("id") or ""))   # this marker's bead, status unreadable: neither open nor closed
        if status == "closed":
            continue
        created = _iso_epoch(row.get("created_at"))
        if created is None:
            return ("unknown", str(row.get("id") or ""))
        age = max(0, now - created)
        if youngest is None or age < youngest[0]:
            youngest = (age, str(row.get("id") or ""))
    if youngest is None:
        return ("none", "")
    if youngest[0] > NEEDS_REBASE_REPAIR_GRACE_MINUTES * 60:
        return ("stale", youngest[1])
    return ("open", youngest[1])


def needs_rebase_verdict(age_sec, threshold_sec, source_resolved, source_closed,
                          source_needs_human, branch_state, repair_state="none"):
    """PURE decision (no I/O, unit-tested) for a gate-status:needs-rebase marker
    (FIX 9, ga-7b19e). See the FIX 9 constants-block docstring for the full
    rationale; in short, this never re-queues the marker — unlike FIX 2's
    transient gate-status:error, needs-rebase means the gate already confirmed a
    deterministic conflict, so blindly flipping it back to queued would reproduce
    that conflict identically.
      skip:young          — parked <= threshold. Checked FIRST, before branch_state
                            is ever consulted (GATE-FEEDBACK attempt 2 FAIL: a
                            marker created moments ago can't yet be trusted to act
                            on — mirrors FIX 4's identical young-marker guard,
                            which also runs before anything else).
      close:branch-landed — branch_state == 'merged' (positive proof of ancestry —
                            closes ALONE, no corroboration needed) OR branch_state
                            == 'missing' AND source_closed (absence of evidence
                            needs corroboration: GATE-FEEDBACK attempt 2 FAIL —
                            'missing' alone was closing markers on a single
                            sweep's git result, the same single-signal shape this
                            bug's own history already rejected once for
                            source_closed; requiring source_closed alongside
                            'missing' mirrors FIX 4's orphan_marker_verdict
                            exactly). `source_closed` ALONE — with branch_state
                            'unmerged' or 'unknown' — is still NEVER enough to
                            close: a source bead being closed does not prove the
                            work landed (ga-w5agg/ga-d2jil). A closed source with
                            a real unmerged branch is a STRANDED fix, not a
                            leftover — it falls through to 'escalate' below,
                            exactly like an open source would.
      skip:parked-needs-human — source already carries gate:needs-human; a
                            different mechanism (gate-needs-human-divergence-
                            sweep) owns escalation for that bead.
      skip:repair-in-flight — repair_state == 'open' (ga-buqnjc): a repair bead OF THIS MARKER
                            is open and inside its grace window, so a dog is already
                            rebasing it and the Mayor must not be asked for the same thing.
                            Checked AFTER the close verdicts (a landed branch still closes
                            the marker) and after needs-human. Any other repair_state —
                            'none', 'stale' (open but past the grace: the dog is stuck) or
                            'unknown' (could not read) — falls through to escalate: a
                            doubtful read never silences the Mayor.
      escalate             — genuinely stuck: branch neither landed nor
                            corroborated-gone (unmerged = real branch pending a
                            human rebase/rebuild decision; unknown = can't
                            verify; missing-without-source_closed = uncorroborated)
                            — fail-safe toward visibility, past the age threshold
                            → mail+notify with age. Fires regardless of source
                            status (open, closed, or unresolvable) whenever the
                            branch signal alone isn't conclusive enough to close.
                            ga-7b19e's acceptance OR-clause (dispatchable-again OR
                            an alert) is satisfied via this branch — dispatch is
                            deliberately NOT force-resumed, since that would just
                            re-hit the identical conflict.
    branch_state ∈ {'merged','unmerged','missing','unknown'} (_branch_merged_state).
    An unresolvable source (source_resolved=False) still reaches 'escalate' once
    old enough — fail TOWARD visibility, never toward silence (the bug this fix
    exists to close)."""
    if age_sec <= threshold_sec:
        return "skip:young"
    if branch_state == "merged":
        return "close:branch-landed"
    if branch_state == "missing" and source_closed:
        return "close:branch-landed"
    if source_resolved and source_needs_human:
        return "skip:parked-needs-human"
    if repair_state == "open":
        return "skip:repair-in-flight"
    return "escalate"


def _mail_stuck_needs_rebase_marker(mid, branch, source_bead, rig_name, age_sec, resolved, repair_note=""):
    """ga-7b19e: durable, actionable escalation for a gate-status:needs-rebase
    marker that has been silently parked past the age threshold. Unlike FIX 2's
    oscillating-error mail, there is no safe one-line resubmit command here —
    needs-rebase means the gate already confirmed a deterministic conflict, so
    the fix requires a human DECISION (re-anchor vs fresh rebuild vs abandon),
    the same doctrine as the dead-author re-anchor case. This mail exists so
    that decision point is never silent again (measured: 9 markers piled up in
    the gastown rig, the oldest 10 days, before a human happened to look)."""
    subject = "Gate: marker %s preso em needs-rebase (%dmin, ninguém foi avisado)" % (mid, age_sec // 60)
    body = (
        "Marker %s está parkeado em gate-status:needs-rebase há %dmin e ninguém "
        "tinha sido avisado até agora — o watchdog detectou e está avisando "
        "(grw FIX9, ga-7b19e).\n\n"
        "Branch: %s\n"
        "Source bead: %s (%s)\n"
        "Source resolvido: %s\n\n"
        "O gate já confirmou um conflito determinístico (autor morto, ou tentativas "
        "de rebase esgotadas) — um requeue automático reproduziria o MESMO conflito, "
        "então o watchdog NÃO tenta. Precisa de uma decisão sua: re-anchor (se ainda "
        "fizer sentido) ou rebuild (RESET pro origin/main atual e reaplicar o fix). "
        "Se o branch já não presta, apague-o (arquive antes com uma tag) e o marker "
        "será fechado automaticamente num sweep futuro (source-done ou branch-landed) "
        "— o watchdog nunca apaga/força-push um branch sozinho.\n\n"
        "%s"
        "(gate-recovery-watchdog FIX 9 — needs-rebase silent-park escalation, ga-7b19e)"
    ) % (mid, age_sec // 60, branch or "?", source_bead or "?", rig_name or "?",
         "sim" if resolved else "não (query falhou ou bead sumiu)", repair_note)
    r = sh(["gc", "mail", "send", "mayor", "-s", subject, "-m", body], timeout=45)
    if not (r and r.returncode == 0):
        print("[watchdog] WARN: gc mail send mayor FAILED for stuck needs-rebase marker %s — notify still sent (grw)"
              % mid, flush=True)


def recover_needs_rebase_markers(now, rstate):
    """FIX 9 (ga-7b19e): close a gate-status:needs-rebase marker when proven moot
    (source closed, or branch landed/gone), else escalate once per cooldown with
    age — NEVER requeue (see needs_rebase_verdict / constants-block docstring for
    why a blind requeue is unsafe here, unlike FIX 2/FIX 7). Bounded per sweep,
    dry-run aware, fully fail-safe."""
    if not GRW_ENABLED or not GRW_RECOVER_NEEDS_REBASE_ENABLED:
        return
    markers = _open_needs_rebase_markers()
    if markers is None:
        print("[watchdog] needs-rebase: marker query unavailable — fail-safe skip", flush=True)
        return
    # oldest-parked first so the longest-silent marker is served first
    markers.sort(key=lambda m: _iso_epoch(m.get("created_at")) or 0.0)
    acted = 0
    for mk in markers:
        if acted >= NEEDS_REBASE_MAX_PER_SWEEP:
            break
        mid = mk.get("id")
        if not mid:
            continue
        age = _gate_status_age_sec(mid, mk, "needs-rebase", now)  # ga-bt12x0: not `now - updated_at`
        source_bead = _label_value(mk, "source-bead:")
        rig_name = _label_value(mk, "bead-rig:")
        branch = _label_value(mk, "branch:")
        resolved, sclosed, needs_human = _source_bead_state(source_bead, rig_name)
        branch_state = _branch_merged_state(branch, rig_name)
        verdict = needs_rebase_verdict(age, NEEDS_REBASE_AGE_MINUTES * 60, resolved,
                                        sclosed, needs_human, branch_state)
        repair_bead = ""
        repair_state = "none"
        if verdict == "escalate":   # ga-buqnjc: only now is it worth a bd read — is a dog already on it?
            repair_state, repair_bead = conflict_repair_state(mid, now)   # by MARKER id: a branch name recurs across repos
            verdict = needs_rebase_verdict(age, NEEDS_REBASE_AGE_MINUTES * 60, resolved,
                                            sclosed, needs_human, branch_state, repair_state)

        if verdict == "skip:young":
            continue
        if verdict == "skip:parked-needs-human":
            continue
        if verdict == "skip:repair-in-flight":
            if rstate.escalate_once("needs-rebase-repair:%s" % mid, now, window=NEEDS_REBASE_ALERT_COOLDOWN_SEC):
                print("[watchdog] needs-rebase marker %s (branch %s, %dm): repair bead %s is open for the dog pool — Mayor escalation held (ga-buqnjc)"
                      % (mid, branch or "?", age // 60, repair_bead or "?"), flush=True)
            continue

        if verdict == "close:branch-landed":
            reason = ("branch %s state=%s (already landed or gone) — needs-rebase marker is moot"
                       % (branch or "?", branch_state))
            if GRW_DRY_RUN:
                print("[watchdog] needs-rebase DRY-RUN would CLOSE marker %s (%s)" % (mid, reason), flush=True)
                _recovery_ledger("would_close_needs_rebase",
                                 {"marker": mid, "source_bead": source_bead, "branch": branch,
                                  "verdict": verdict, "dry_run": True})
                acted += 1
                continue
            set_gate_status_py(mid, "superseded")
            sh(["bd", "-C", CITY, "close", mid, "-r",
                "grw FIX9: %s (ga-7b19e). Closed by watchdog self-heal." % reason], timeout=25)
            # Best-effort: also strip a mirrored gate:needs-rebase label off the SOURCE
            # bead, if it's still open — closing the marker alone leaves _filter_built's
            # OTHER independent exclusion path (the bead's own gate:* label) in place.
            # Label-only, same FIX 8 scope discipline (never touches story:*/status/assignee).
            if source_bead and resolved and not sclosed:
                store = ((_rig_paths().get(rig_name) if rig_name else None)
                         or _rig_path_by_prefix(_bead_id_prefix(source_bead)) or CITY)
                sh(["bd", "-C", store, "label", "remove", source_bead, "gate:needs-rebase", "-q"], timeout=20)
            _recovery_ledger("closed_needs_rebase_marker",
                             {"marker": mid, "source_bead": source_bead, "branch": branch, "verdict": verdict})
            notify("Gate self-heal: marker %s (needs-rebase) fechado — %s. (grw FIX9)" % (mid, reason), 3)
            print("[watchdog] CLOSED needs-rebase marker %s (%s)" % (mid, verdict), flush=True)
            acted += 1
            continue

        # verdict == "escalate"
        if rstate.escalate_once("needs-rebase:%s" % mid, now, window=NEEDS_REBASE_ALERT_COOLDOWN_SEC, quiet_adjust=True):
            notify("🚨 Gate: marker %s (branch %s) preso em needs-rebase há %dmin, ninguém tinha sido avisado. Precisa de uma decisão (re-anchor/rebuild). (grw FIX9)"
                   % (mid, branch or "?", age // 60), 4)
            _grw_ledger("human-touch",
                        {"ts": datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ"),
                         "source_daemon": "gate-recovery-watchdog", "stage": "revisa", "kind": "technical",
                         "bead_id": source_bead or "",
                         "reason": "needs-rebase marker %s silently parked %dmin — needs a Mayor decision (ga-7b19e)"
                                   % (mid, age // 60)}, fail_open=True)
            repair_note = ""
            if repair_state == "stale":
                repair_note = ("Um dog já recebeu o conserto automático (bead %s, ga-buqnjc) e ele continua aberto há mais de %dmin — "
                               "o dog travou ou sumiu; olhe esse bead antes de rebasear à mão.\n\n"
                               % (repair_bead or "?", NEEDS_REBASE_REPAIR_GRACE_MINUTES))
            _mail_stuck_needs_rebase_marker(mid, branch, source_bead, rig_name, age, resolved, repair_note)
            _recovery_ledger("escalated_needs_rebase",
                             {"marker": mid, "source_bead": source_bead, "branch": branch, "age_min": age // 60})
            print("[watchdog] ESCALATED stuck needs-rebase marker %s (%dm, branch %s)"
                  % (mid, age // 60, branch or "?"), flush=True)
    if acted:
        print("[watchdog] needs-rebase sweep: %d marker(s) actioned%s" % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


# ═══════════════════════════════════════════════════════════════════════════════
# FIX 10 (ga-hqrnmu): close a REPAIR audit bead once the gate has recovered on its own.
#
# WHY: with no positive Dolt signal, spawn_repair_agent() files an UNROUTED audit bead
# for the Mayor (ga-rwpwz8 — correct: no destructive runbook goes to an unsupervised dog).
# Nothing ever closed it, and the normal outcome of these alarms is a transient stall that
# clears by itself (a reviewer spawn after boot, a load spike). Measured 29/09: six such
# beads sat in Travadas (26/09 21:53 … 29/09 07:05) while the gate was flowing — at 07:28
# it PASSed ga-7vmcr1 with 2 reviewers. The Mayor closed all six by hand.
#
# THE RULE is a three-state read, never a two-state one — "I found no verdict" and "I could
# not read the log" must not both look like "nothing happened", and neither may look like
# "resolved":
#   verdict AFTER the bead's created_at  -> close, with the verdict quoted as evidence
#   read OK, no verdict after created_at -> leave open (no evidence of recovery — NOT proof it has not)
#   log unreadable / created_at unparsable -> leave open (cannot know — inert state)
# "Open" therefore means only "this watchdog did not see, or could not verify, a later verdict" —
# the same wording the card body uses. It is never a claim about the gate's true state: a kill
# switch, an unreadable log, a failing bd query/close, or a verdict form the recognizer does not
# know all leave a bead open too.
#
# WHAT COUNTS AS A VERDICT: a `Gate PASSED:` / `Gate PASSED (origin=Pilot):` entry, or a
# `Gate FAILED: Reviewer N FAIL:` entry (a reviewer delivered a FAIL). `Gate FAILED: TIMEOUT` is
# NOT one — it is the very failure these alarms report (recent_timeouts() counts it as the
# gate-down signal), so closing on it would close the alarm BECAUSE of the fault. The COMPOSITE
# entry — a Phase C timeout that also collected a reviewer FAIL (dispatcher ga-h8vc8y) — is a
# timeout too, so it is skipped the same way. Merge failures / source-parked / preflight aborts
# are not reviewer verdicts either; leaving those out only ever keeps a bead open.
#
# AN ENTRY IS NOT A PHYSICAL LINE. The dispatcher's log() is `echo "[ts] [quality-gate-dispatcher] $*"`
# and the reviewer's FAIL comment inside `Gate FAILED: $FAIL_REASONS` is multi-line, so only the FIRST
# line carries the prefix; the rest are continuation lines. In the composite, FAIL_REASONS is
# `Reviewer N FAIL: <multi-line comment>\n` + `TIMEOUT: reviewers did not submit verdicts within N
# minutes.` (the `\n` is a literal backslash-n) — so the TIMEOUT sentence ends up on the LAST
# CONTINUATION line, never on the prefixed line. Measured 29/09 on the live log: 448 of 448 `Gate
# FAILED: Reviewer N FAIL:` entries are multi-line. _log_entries() therefore groups each prefixed
# line with the lines that follow it up to the next prefixed line, and the composite/timeout test
# reads the WHOLE entry (gate-run ga-ic6882: the first cut tested only the prefixed line, so the
# guard could never fire and a timed-out run read as a recovery).
# Two consequences, both on the inert side:
#   * the whole-entry search over-skips a real reviewer FAIL whose comment merely QUOTES the sentinel
#     sentence — that only keeps a bead open until the next verdict;
#   * a FAILED entry that is the LAST one in the window is not counted: the TIMEOUT tail is the last
#     thing written, so an entry still being written is indistinguishable from a plain FAIL until a
#     later entry proves it finished. PASS entries are single-line and need no such wait.
# NOT closed by grouping: a quote that starts a continuation line at column 0 is textually identical to
# a real entry start, so it is read as one. It can only reproduce a verdict line copied from the log
# (which then exists twice), or a hand-typed example — accepted, and an indented quote is safe.
#
# SCOPE OF THE EVIDENCE: ANY later verdict closes the bead, not one for the run/branch the alarm
# names. That is the right question for "did the gate come back" — but a run whose reviewers all
# delivered just before the alarm and finalised just after it could close an alarm about a
# DIFFERENT, still-stuck run. Accepted trade-off, not a guarantee: the close reason says so
# ("vale para QUALQUER run — não prova que o run citado no alarme terminou") and quotes the verdict,
# so whoever reads the closed bead can see exactly what it was closed on.
#
# SCOPE OF THE BEADS: only beads labelled REPAIR_AUDIT_LABEL with NO assignee — the unrouted alarm records.
# A bead a dog or the Mayor owns is never touched. Beads a dog was actually spawned for
# (direct-spawn / sling) are closed by that dog per REPAIR_HEADER, not here.
# ═══════════════════════════════════════════════════════════════════════════════
GRW_CLOSE_REPAIR_AUDIT_ENABLED = os.environ.get("GRW_CLOSE_REPAIR_AUDIT_ENABLED", "1") != "0"
REPAIR_AUDIT_MAX_PER_SWEEP = int(os.environ.get("GRW_REPAIR_AUDIT_MAX_PER_SWEEP", "10"))
_REPAIR_AUDIT_DRYRUN_SEEN = set()   # bead ids already reported as would-close under GRW_DRY_RUN (this process)
# The dispatcher emits the verdict in TWO PASS forms (quality-gate-dispatcher.sh:~8232/8235):
#   `Gate PASSED: branch=...`                 — a merge the dispatcher itself ran
#   `Gate PASSED (origin=Pilot): branch=...`  — a merge the Pilot dispatched (18% of PASS lines, 209/1188 measured 29/09)
# so the optional `(origin=...)` tag sits BEFORE the colon. A recognizer that misses it is not merely
# incomplete — it reads a real verdict as "no verdict" and the alarm stays open, with nothing counting
# what was not recognised (gate-run ga-lor9cy). last_pass_epoch() uses this same regex (resolved at call time).
# ANCHORED at the line start, used with .match(): the dispatcher's log() writes `[ts] [quality-gate-dispatcher] <msg>`
# and a multi-line <msg> (a reviewer FAIL comment) puts its 2nd+ lines in the log WITHOUT that prefix. A comment that
# QUOTES a verdict line ("… returns [] for `[ts] [quality-gate-dispatcher] Gate PASSED …`") would otherwise be read
# as a verdict — dated by the QUOTED timestamp — which is the destructive direction (it can close a real alarm).
GATE_VERDICT_LINE_RE = re.compile(r"^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] \[quality-gate-dispatcher\] "
                                  r"Gate (PASSED|FAILED)(?: \(origin=[^)]*\))?: (.*)$")
GATE_REVIEWER_FAIL_RE = re.compile(r"Reviewer \d+ FAIL:")
# The first line of ANY dispatcher-log entry (log()/warn()/err() all write `[ts] [<who>] …`). A line that does not
# start like this is a CONTINUATION of the entry above it (the 2nd+ lines of a multi-line message).
GATE_ENTRY_START_RE = re.compile(r"^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] \[")
# The dispatcher's literal FAIL_REASONS text for a Phase C timeout (quality-gate-dispatcher.sh:~10509, its ONLY emit site).
GATE_TIMEOUT_SENTINEL = "TIMEOUT: reviewers did not submit"


def _log_entries(lines):
    """PURE. Group physical dispatcher-log `lines` into ENTRIES → [(head, continuation_lines, finished)].
    `head` is the prefixed first line; `continuation_lines` are the prefix-less lines after it up to the next
    prefixed line; `finished` is True when a LATER entry exists — proof the writer moved on, so this entry is
    complete. The last entry is not finished (it may still be being written). Continuation lines that come
    before the first prefixed line (a tail read cut mid-entry) belong to an entry outside the window: dropped."""
    entries = []
    for l in lines:
        if GATE_ENTRY_START_RE.match(l):
            entries.append((l, []))
        elif entries:
            entries[-1][1].append(l)
    return [(head, cont, i < len(entries) - 1) for i, (head, cont) in enumerate(entries)]


def _gate_verdicts_in(lines):
    """PURE. [(epoch, head_line_text)] for every REAL gate verdict ENTRY in dispatcher-log `lines`
    (see the FIX 10 block above for what counts and why an entry is not a physical line). An entry
    whose timestamp does not parse is skipped — an undatable verdict can prove nothing about being AFTER anything."""
    out = []
    for head, cont, finished in _log_entries(lines):
        m = GATE_VERDICT_LINE_RE.match(head)
        if not m:
            continue
        if m.group(1) == "FAILED":
            if not GATE_REVIEWER_FAIL_RE.match(m.group(2)):
                continue   # TIMEOUT / merge failure / parked source / preflight abort — not a reviewer verdict
            if GATE_TIMEOUT_SENTINEL in "\n".join([m.group(2)] + cont):
                # a Phase C timeout that ALSO collected a reviewer FAIL (dispatcher ga-h8vc8y): the sentinel sits at
                # the end of the entry's LAST continuation line. The run timed out — the very fault these alarms
                # report — so it is not a recovery. Skipping only ever leaves a bead open (the inert side).
                continue
            if not finished:
                continue   # last entry in the window: its TIMEOUT tail may not be written yet — wait for a later entry
        e = log_ts_epoch(head)
        if e is None:
            continue
        out.append((e, head.strip()))
    return out


def _read_gate_verdicts():
    """[(epoch, line)] of the real verdicts in the dispatcher-log tail, or None when the log
    could not be read (None is NOT an empty list: 'unreadable' must never read as 'no verdicts')."""
    try:
        return _gate_verdicts_in(_read_log_tail_lines(DISPATCH_LOG, HEADOFLINE_TAIL_BYTES))
    except Exception:
        return None


def repair_audit_verdict(created_epoch, verdicts):
    """PURE decision for one REPAIR audit bead → (action, evidence).
      ("close", (epoch, line))  a real verdict landed strictly AFTER the bead's creation;
                                evidence is the EARLIEST such verdict in the window
      ("keep:no-verdict", None) log read fine, nothing after created_at — no evidence of recovery
                                (NOT proof the gate is still down: it may simply not have produced one yet)
      ("keep:unreadable", None) verdicts is None — the log could not be read
      ("keep:unknown-age", None) created_epoch is None — cannot order verdicts against it"""
    if created_epoch is None:
        return ("keep:unknown-age", None)
    if verdicts is None:
        return ("keep:unreadable", None)
    after = [v for v in verdicts if v[0] > created_epoch]
    if not after:
        return ("keep:no-verdict", None)
    return ("close", min(after))


def _open_repair_audit_beads():
    """[bead dicts] open + REPAIR_AUDIT_LABEL, or None on query failure (fail-safe skip).
    --limit 0: a sweep must not silently stop at bd's default 50 (ga-21kmp).
    BD_CACHE_FRESH=1: THIS read decides a `bd close` (the assignee-empty + still-open check), and
    bd-list-cached.sh's own header says such a call site must not decide from a cached read. The
    5s TTL is far below POLL_SEC so the practical risk was nil — but a fresh read removes the
    question, and costs one live query per sweep."""
    r = sh(["env", "BD_CACHE_FRESH=1", "bash", BD_LIST_CACHED, "-C", CITY, "list", "-l", REPAIR_AUDIT_LABEL,
            "--status", "open", "--limit", "0", "--json"], timeout=25)
    if not r or r.returncode != 0:
        return None
    try:
        rows = json.loads(r.stdout)
    except Exception:
        return None
    return rows if isinstance(rows, list) else None


def close_recovered_repair_audit_beads(now):
    """FIX 10 (ga-hqrnmu): close every unowned REPAIR audit bead the gate has since recovered
    from (repair_audit_verdict), quoting the verdict. Bounded per sweep, dry-run aware, fully
    fail-safe — every uncertain read leaves the bead OPEN. Reads the log only when at least one
    such bead is open, so a healthy town pays one bd query per sweep and nothing else."""
    if not GRW_ENABLED or not GRW_CLOSE_REPAIR_AUDIT_ENABLED:
        return
    beads = _open_repair_audit_beads()
    if beads is None:
        print("[watchdog] repair-audit: bead query unavailable — fail-safe skip", flush=True)
        return
    beads = [b for b in beads if b.get("id") and not (b.get("assignee") or "").strip()]
    if not beads:
        return
    verdicts = _read_gate_verdicts()
    if verdicts is None:
        print("[watchdog] repair-audit: dispatcher log unreadable — %d bead(s) left open (cannot tell)"
              % len(beads), flush=True)
        return
    beads.sort(key=lambda b: _iso_epoch(b.get("created_at")) or 0.0)
    acted = 0
    unverifiable = []
    for b in beads:
        if acted >= REPAIR_AUDIT_MAX_PER_SWEEP:
            break
        bid = b["id"]
        action, ev = repair_audit_verdict(_iso_epoch(b.get("created_at")), verdicts)
        if action == "keep:unknown-age":
            unverifiable.append(bid)   # an anomaly (bd always stamps created_at), unlike keep:no-verdict — say so
        if action != "close":
            continue
        v_epoch, v_line = ev
        reason = ("grw FIX10 (ga-hqrnmu): o gate produziu um veredito real às %s (dispatcher log), "
                  "posterior à criação desta bead (%s): %s. Vale para QUALQUER run — não prova que o run "
                  "citado no alarme terminou. Fechada pelo watchdog; reabra se o gate voltar a parar."
                  % (time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(v_epoch)), b.get("created_at"), v_line[:200]))
        if GRW_DRY_RUN:
            # A dry-run never closes, so the SAME bead comes back every POLL_SEC sweep. Record the
            # would-close once per bead per process — otherwise the ledger and log grow without bound
            # for as long as dry-run stays on. (Skipped beads don't count toward the per-sweep cap.)
            if bid in _REPAIR_AUDIT_DRYRUN_SEEN:
                continue
            _REPAIR_AUDIT_DRYRUN_SEEN.add(bid)
            print("[watchdog] repair-audit DRY-RUN would CLOSE %s (%s)" % (bid, v_line[:120]), flush=True)
            _recovery_ledger("would_close_recovered_repair_audit",
                             {"bead": bid, "created_at": b.get("created_at"), "verdict": v_line[:200], "dry_run": True})
            acted += 1
            continue
        r = sh(["bd", "-C", CITY, "close", bid, "-r", reason], timeout=25)
        if not (r and r.returncode == 0):
            print("[watchdog] repair-audit: bd close %s FAILED — left open, will retry next sweep" % bid, flush=True)
            continue
        _recovery_ledger("closed_recovered_repair_audit",
                         {"bead": bid, "created_at": b.get("created_at"), "verdict": v_line[:200]})
        print("[watchdog] CLOSED recovered REPAIR audit bead %s (verdict: %s)" % (bid, v_line[:120]), flush=True)
        acted += 1
    if unverifiable:
        print("[watchdog] repair-audit: %d bead(s) left open — created_at unparsable, cannot order verdicts against it: %s"
              % (len(unverifiable), ", ".join(unverifiable)), flush=True)
    if acted:
        print("[watchdog] repair-audit sweep: %d bead(s) actioned%s" % (acted, " (DRY_RUN)" if GRW_DRY_RUN else ""), flush=True)


def main():
  # ---- state ----
  gov = Governor()       # dedup + concurrent cap + per-condition cooldown/back-off
  rstate = RecoveryState()  # direct self-heal: per-marker requeue count + escalate-once
  saw_gate = False       # we dispatched at least one gate-down repair since last recovery
  saw_pilot = False
  saw_loop = False
  saw_sup = False
  saw_orphan = False
  last_gate_spawn = 0
  last_pilot_spawn = 0
  last_loop_spawn = 0
  last_orphan_spawn = 0
  hol_nonrepair_logged = {}  # ga-mlzqg4: branch -> epoch of the last log-only HOL line (rate limit)
  hol_stale_skip_logged = {}  # ga-clexh7: branch -> epoch of the last 'repair skipped, branch left the queue' line
  orphan_logged = {}         # ga-b1iulk: marker id -> epoch of the last log-only orphan line (rate limit)

  print("[watchdog] gate+pilot watchdog started — governed repair-agent spawner "
        "(dedup + cap=%d + per-condition back-off + self-limit=%d; enabled=%s dry_run=%s) "
        "on gate-down OR pilot-jam OR head-of-line block OR supervisor init-failure OR orphaned queued marker"
        % (MAX_ACTIVE_REPAIR_DOGS, MAX_SPAWNS_PER_CONDITION, GRW_ENABLED, GRW_DRY_RUN), flush=True)
  print("[watchdog] + DIRECT self-heal each sweep: reap HUNG reviewers (run>%dm, 0 verdicts, dead reviewer sustained; enabled=%s) "
        "AND recover STRANDED-VERDICT runs (verdicts complete>%dm ago, all delivered but stuck running/unfinalized, cap %d attempts; enabled=%s) "
        "AND kill FROZEN reviewers (active-but-last_active-silent>%ds, cap %d/sweep, sustained-confirmed; enabled=%s), THEN supersede+requeue its run if that reviewer was the sole pending one (ga-pp5vh; enabled=%s) "
        "AND reap ORPHAN/STALE markers (queued>%dm w/ source closed→close, or leaked gate:reviewing→clear, cap %d/sweep; enabled=%s) "
        "AND requeue STRANDED dispatching|reviewing markers w/ NO open run (dead reviewer, >%dm, cap %d/sweep, esc after %d; enabled=%s) "
        "AND auto-requeue STUCK gate-status:error markers (>%dm in error, cap %d/sweep, osc-escalate after %d; enabled=%s) "
        "AND recover/close STUCK gate-status:deferred markers (>%dm deferred w/ derivable author→requeue, else close after %d attempts, ga-y1kk; cap %d/sweep, enabled=%s) "
        "AND clear PHANTOM gate:queued/gate:reviewing source labels w/ NO open marker at all (confirmed %dx consecutive sweeps, cap %d/sweep, ga-yzw06; enabled=%s) "
        "AND close/escalate permanently-parked gate-status:needs-rebase markers (>%dm parked, close only if branch landed/gone else escalate w/ age every %dm cooldown, cap %d/sweep, NEVER requeue, ga-7b19e; enabled=%s). "
        "All bounded + fail-safe + dry_run=%s."
        % (REVIEW_HANG_MINUTES, GRW_REAP_HUNG_ENABLED, STRANDED_RUN_MINUTES, STRANDED_MAX_ATTEMPTS, GRW_REAP_STRANDED_ENABLED,
           FROZEN_KILL_SECS, FROZEN_KILL_MAX_PER_SWEEP, GRW_REAP_FROZEN_ENABLED, GRW_FROZEN_REQUEUE_ENABLED,
           ORPHAN_MARKER_MIN_MINUTES, ORPHAN_MAX_PER_SWEEP, GRW_REAP_ORPHAN_ENABLED,
           STALE_REVIEW_MARKER_MINUTES, STALE_REVIEW_MAX_PER_SWEEP, STALE_REVIEW_MAX_ATTEMPTS, GRW_REAP_STALE_REVIEW_ENABLED,
           ERROR_REQUEUE_MINUTES, ERROR_REQUEUE_MAX_PER_SWEEP, ERROR_REQUEUE_MAX_ATTEMPTS, GRW_REQUEUE_ERROR_ENABLED,
           DEFERRED_REQUEUE_MINUTES, DEFERRED_REQUEUE_MAX_ATTEMPTS, DEFERRED_REQUEUE_MAX_PER_SWEEP, GRW_REQUEUE_DEFERRED_ENABLED,
           ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD, ORPHAN_GATE_LABEL_MAX_PER_SWEEP, GRW_REAP_ORPHAN_GATE_LABEL_ENABLED,
           NEEDS_REBASE_AGE_MINUTES, NEEDS_REBASE_ALERT_COOLDOWN_SEC // 60, NEEDS_REBASE_MAX_PER_SWEEP, GRW_RECOVER_NEEDS_REBASE_ENABLED,
           GRW_DRY_RUN), flush=True)

  while True:
    try:
        now = time.time()
        # One session-list query per loop, shared by every detector's governor check
        # (replaces the per-block coarse cooldown; bounds this daemon's own gc load).
        sessions = _session_list_json()
        # One gate-run query per loop, shared by FIX 1/5/6's first-look sample (ga-7e7a:
        # each independently issued an identical `bd list --json` every cycle — same
        # data, 3 fresh connections). FIX 6's SUSTAINED-confirm resample (after
        # LIVENESS_RESAMPLE_SEC, inside reap_stale_review_markers) intentionally keeps
        # its OWN fresh _open_running_runs() call — its whole purpose is detecting a run
        # that appeared since this snapshot, so it must not reuse it.
        open_running_runs = _open_running_runs()
        lp = last_pass_epoch()

        # ===== DIRECT SELF-HEAL (no dog, no Mayor) — runs EVERY sweep, independent
        # of the infra-throttle gate below (these are cheap bounded bd mutations that
        # DIRECTLY heal the two toils the Mayor fixed by hand; a reap FREES load, and
        # if Dolt is wedged the queries fail → fail-safe skip). Each is fully guarded.
        try:
            reap_hung_runs(sessions, now, rstate, open_running_runs)
        except Exception as e:
            print("[watchdog] reap_hung_runs error (continuing): %r" % e, flush=True)
        try:
            reap_stranded_verdict_runs(now, open_running_runs)
        except Exception as e:
            print("[watchdog] reap_stranded_verdict_runs error (continuing): %r" % e, flush=True)
        try:
            reap_frozen_reviewers(sessions, now, rstate, open_running_runs)
        except Exception as e:
            print("[watchdog] reap_frozen_reviewers error (continuing): %r" % e, flush=True)
        try:
            reap_orphan_and_stale_markers(now)
        except Exception as e:
            print("[watchdog] reap_orphan_and_stale_markers error (continuing): %r" % e, flush=True)
        try:
            reap_orphan_gate_labels(now, rstate)
        except Exception as e:
            print("[watchdog] reap_orphan_gate_labels error (continuing): %r" % e, flush=True)
        try:
            reap_stale_review_markers(now, rstate, open_running_runs)
        except Exception as e:
            print("[watchdog] reap_stale_review_markers error (continuing): %r" % e, flush=True)
        try:
            requeue_error_markers(now, rstate)
        except Exception as e:
            print("[watchdog] requeue_error_markers error (continuing): %r" % e, flush=True)
        try:
            requeue_deferred_markers(now, rstate)
        except Exception as e:
            print("[watchdog] requeue_deferred_markers error (continuing): %r" % e, flush=True)
        try:
            recover_needs_rebase_markers(now, rstate)
        except Exception as e:
            print("[watchdog] recover_needs_rebase_markers error (continuing): %r" % e, flush=True)
        try:
            close_recovered_repair_audit_beads(now)
        except Exception as e:
            print("[watchdog] close_recovered_repair_audit_beads error (continuing): %r" % e, flush=True)

        # ga-htjni follow-up (dog investigation 2026-06-15): if the gate is
        # ALIVE-but-infra-throttled (Dolt-hot or quota DEFER), a repair dog cannot
        # fix CPU/quota — suppress the three GATE-repair detectors (gate:down /
        # head-of-line / orphan) this cycle so we stop spawning futile taskless
        # dogs. Pilot + supervisor detectors are unaffected (different conditions).
        # A truly wedged dispatcher has a stale log → infra=False → detectors fire.
        infra = gate_infra_throttled()
        if infra:
            print("[watchdog] gate infra-throttled (Dolt-hot/quota DEFER) — alive but throttled; "
                  "skipping gate-repair detectors this cycle (a dog can't fix infra).", flush=True)

        # ===== gate down: 2+ timeouts OR a marker stuck dispatching w/ no reviewers =====
        n_to, last_to = recent_timeouts()
        stuck, stuck_run, stuck_branch = stuck_dispatching_detail()
        problem = ((n_to >= 2) or stuck) and not infra
        if saw_gate and lp and lp > last_gate_spawn:
            print("[watchdog] gate recovered (Gate PASSED after repair dispatch) — resetting", flush=True)
            notify("Gate recuperou (agente de reparo/Mayor) — voltou a passar revisões. Tudo certo.", 3)
            gov.reset_prefix("gate:"); saw_gate = False
        if problem:
            reason = ("%d timeouts em %dmin" % (n_to, TIMEOUT_WINDOW_SEC // 60)) if n_to >= 2 \
                     else "marcador dispatching travado sem revisores ativos"
            if stuck and (stuck_run or stuck_branch):
                # ga-hqrnmu: name WHAT is stuck — in the title too, or every REPAIR card reads the same.
                # Keeps "marcador ... travado" (cond_for's dedup tokens + REPAIR_DOG_TITLE_RE match on it).
                reason += " (run %s, branch %s)" % (stuck_run or "?", stuck_branch or "?")
            dolt_hits = dolt_instability()
            diag = snapshot(reason, dolt_hits)
            how = governed_spawn(gov, sessions, now, "gate", reason, diag, dolt_hits, "Gate travou")
            if how is not None:
                last_gate_spawn = now; saw_gate = True

        # --- PILOT coverage (closes the gap that hid the 2026-06-08 ~8h jam) ---
        pj, pj_reason = pilot_jammed()
        if saw_pilot and not pj:
            print("[watchdog] pilot recovered — resetting", flush=True)
            notify("Pilot voltou a despachar — resolvido.", 3)
            gov.reset_prefix("pilot:"); saw_pilot = False
        if pj:
            pdiag = snapshot(pj_reason, 0)
            phow = governed_spawn(gov, sessions, now, "pilot", pj_reason, pdiag, 0, "Pilot travou")
            if phow is not None:
                last_pilot_spawn = now; saw_pilot = True

        # --- HEAD-OF-LINE block (closes the ga-hl0gq blind spot: 49min undetected) ---
        hb, hcount = headofline_stall()
        if saw_loop and lp and lp > last_loop_spawn:
            print("[watchdog] head-of-line cleared (Gate PASSED after repair dispatch) — resetting", flush=True)
            notify("Gate destravou — fila voltou a drenar (head-of-line resolvido).", 3)
            gov.reset_prefix("gate-loop:"); saw_loop = False
        if hb and not infra:
            # ga-clexh7: hb comes from a LOG run, and a log run can outlive the condition it saw —
            # confirm against the marker (the artifact) before paying for a repair dog.
            if hol_repair_verdict(hol_branch_queue_state(hb)) != "repair":
                if now - hol_stale_skip_logged.get(hb, 0) >= HEADOFLINE_NONREPAIR_LOG_EVERY_SEC:
                    print("[watchdog] head-of-line repair SKIPPED (no dog spawned): the log still shows %d QUEUED-retry "
                          "sweeps on %s, but no open gate-status:queued marker names it any more — it is no longer the "
                          "re-picked head of the queue (its marker moved to another gate-status or closed), so the "
                          "stale-branch runbook has nothing to act on (ga-clexh7)" % (hcount, hb), flush=True)
                    hol_stale_skip_logged[hb] = now
            else:
                ldiag = snapshot("head-of-line block: %dx QUEUED-retry no branch %s" % (hcount, hb), 0)
                lhow = governed_spawn(gov, sessions, now, "gate-loop", hb, ldiag, 0,
                                      "Gate preso em branch stale (head-of-line)", branch=hb)
                if lhow is not None:
                    last_loop_spawn = now; saw_loop = True

        # --- HEAD-OF-LINE, non-conflict QUEUED endings (ga-mlzqg4): LOG ONLY. No
        #     snapshot(), no governed_spawn() — headofline_nonrepair() says why a repair
        #     dog would be the wrong response. Rate-limited per branch; the dict is
        #     cleared once a READ of the log shows the run has ended, so the NEXT episode
        #     logs immediately. A log we could not read (HOL_KIND_UNKNOWN) proves nothing
        #     about the episode and clears nothing. ---
        hk, hbr, hcnt = headofline_scan()
        nb, ncount = _nonrepair_signal(hk, hbr, hcnt)
        if nb:
            if now - hol_nonrepair_logged.get(nb, 0) >= HEADOFLINE_NONREPAIR_LOG_EVERY_SEC:
                print("[watchdog] head-of-line (log-only, NO repair dog spawned): %d consecutive sweeps on %s "
                      "ended verdict=QUEUED but not '(retry ..., dead author)' — proven-clean / live-author "
                      "retry, not a stale-branch conflict; the re-anchor runbook does not apply (ga-mlzqg4)"
                      % (ncount, nb), flush=True)
                hol_nonrepair_logged[nb] = now
        elif hk != HOL_KIND_UNKNOWN:
            hol_nonrepair_logged.clear()

        # --- SUPERVISOR init-failure loop (closes the ga-h3w2y blind spot:
        #     a rig with no path in site.toml → spawn-outage town-wide, ~1h to
        #     find by hand). First-class durable signal; the proactive guard is
        #     supervisor-config-guard, this is the always-on backstop. ---
        sup_reason, sup_detail = supervisor_init_failure()
        if saw_sup and not sup_reason:
            print("[watchdog] supervisor recovered (config valid, no init-failure loop) — resetting", flush=True)
            notify("Supervisor voltou — config válido e spawn normalizado.", 3)
            gov.reset_prefix("supervisor:"); saw_sup = False
        if sup_reason:
            sdiag = snapshot("%s | config inválido: %s" % (sup_reason, sup_detail), 0)
            # 3rd positional carries the config-invalid detail for the kind=supervisor task
            show = governed_spawn(gov, sessions, now, "supervisor", sup_reason, sdiag, sup_detail,
                                  "Supervisor em init-failure (spawn-outage)")
            if show is not None:
                saw_sup = True

        # --- ORPHANED queued marker (closes the gt-mqkwj blind spot: a marker
        #     whose gate_run was dropped in an outage is leapfrogged forever →
        #     bead stuck in_progress → reconciler re-spawns a worker ~6x). The
        #     published-order proof (module docstring, ga-dtecvq) only flags a marker the
        #     dispatcher provably never saw, so a normal backlog / head-of-line block /
        #     deep healthy queue — however long a low-priority marker waits in it — cannot
        #     false-fire (the 6x-same-marker driver). ---
        orphan_id, orphan_branch, orphan_age = orphaned_queued_marker()
        if saw_orphan and lp and lp > last_orphan_spawn:
            print("[watchdog] orphaned marker cleared (Gate PASSED after repair dispatch) — resetting", flush=True)
            notify("Marker órfão resolvido — gate voltou a passar (gt-mqkwj).", 3)
            gov.reset_prefix("gate-orphan:"); saw_orphan = False
        if orphan_id and not infra and not GRW_ORPHAN_REPAIR_ENABLED:
            # ga-b1iulk: LOG ONLY (see GRW_ORPHAN_REPAIR_ENABLED). No snapshot, no repair dog, no push.
            if now - orphan_logged.get(orphan_id, 0) >= ORPHAN_LOGONLY_EVERY_SEC:
                print("[watchdog] orphaned-marker candidate (log-only, NO repair dog spawned): %s branch %s "
                      "queued %dmin — %s. Repair stays off until a live full-drain run shows zero false positives "
                      "(GRW_ORPHAN_REPAIR_ENABLED, ga-yprwyk)"
                      % (orphan_id, orphan_branch, orphan_age // 60, _ORPHAN_EVIDENCE.get(orphan_id, "no evidence recorded")),
                      flush=True)
                orphan_logged[orphan_id] = now
        elif orphan_id and not infra:
            odiag = snapshot("orphaned queued marker %s (branch %s, %dmin sem despacho) — %s"
                             % (orphan_id, orphan_branch, orphan_age // 60, _ORPHAN_EVIDENCE.get(orphan_id, "no evidence recorded")), 0)
            # reason=branch (title), marker id carried for the runbook + dedup key
            ohow = governed_spawn(gov, sessions, now, "gate-orphan", orphan_branch, odiag, orphan_id,
                                  "Marker órfão (run derrubado num outage)",
                                  marker_id=orphan_id, branch=orphan_branch)
            if ohow is not None:
                last_orphan_spawn = now; saw_orphan = True
        if not orphan_id:
            # nothing flagged this sweep → the next candidate logs immediately. orphaned_queued_marker() also
            # answers (None, None, 0) when it cannot prove (unreadable list, unwatched window); the worst that costs here is one repeated log line.
            orphan_logged.clear()
    except Exception as e:
        print("[watchdog] loop error (continuing): %r" % e, flush=True)
    time.sleep(POLL_SEC)


def _selftest():
    """Pure-logic regression checks for FIX 2/3/4/5/6/7 (no I/O). Run: --selftest."""
    p = f = 0
    def ok(c, m):
        nonlocal p, f
        if c: p += 1; print("  ✓", m)
        else: f += 1; print("  ✗", m)
    # frozen_reviewer_verdict — the kill/keep core
    ok(frozen_reviewer_verdict("active", 900, 900) == "kill", "active + silent==threshold → kill")
    ok(frozen_reviewer_verdict("active", 2040, 900) == "kill", "active + silent 34m (the live incident) → kill")
    ok(frozen_reviewer_verdict("active", 300, 900) == "keep", "active + silent 5m (< threshold) → keep")
    ok(frozen_reviewer_verdict("asleep", 5000, 900) == "keep", "non-active state → keep (hung-run reaper/dispatcher own it)")
    ok(frozen_reviewer_verdict("active", None, 900) == "keep", "unparseable silence → keep (fail-safe)")
    ok(frozen_reviewer_verdict("active", -10, 900) == "keep", "future last_active (negative silence) → keep (fail-safe)")
    ok(frozen_reviewer_verdict("", 5000, 900) == "keep", "empty state → keep")
    # scaled_frozen_kill_secs — ga-krfgc diff-size-aware frozen-kill threshold.
    # Defaults exercised here are the module's own (FROZEN_KILL_SECS=900,
    # FROZEN_KILL_SCALE_FRACTION=0.6, FROZEN_KILL_MAX_SECS=1800).
    ok(scaled_frozen_kill_secs(22) == 900, "base/default-diff run (22min, the dispatcher's own base) → UNCHANGED at the flat 900s (zero regression for the common case)")
    ok(scaled_frozen_kill_secs(26) == 936, "26min verdict_timeout (measured: ga-97nf6/ga-wk8mw) → scaled above the flat floor")
    ok(scaled_frozen_kill_secs(34) == 1224, "34min verdict_timeout (measured: ga-572rm) → scaled")
    ok(scaled_frozen_kill_secs(35) == 1260, "35min verdict_timeout (measured: ga-koqne/ga-h8x4v) → scaled")
    ok(scaled_frozen_kill_secs(36) == 1296, "36min verdict_timeout (measured: ga-2dri9) → scaled")
    ok(scaled_frozen_kill_secs(50) == 1800, "50min verdict_timeout (the dispatcher's own worst-case cap, ga-ltr3c) → hits FROZEN_KILL_MAX_SECS exactly")
    ok(scaled_frozen_kill_secs(200) == 1800, "verdict_timeout far beyond any real cap → still clamped at FROZEN_KILL_MAX_SECS (30min), never as patient as the outer timeout")
    ok(scaled_frozen_kill_secs(None) == 900, "unresolvable verdict_timeout (None, e.g. lookup failure) → fail-safe to the flat constant")
    ok(scaled_frozen_kill_secs("garbage") == 900, "unparseable verdict_timeout → fail-safe to the flat constant")
    ok(scaled_frozen_kill_secs(0) == 900, "zero verdict_timeout (parse succeeded but nonsensical) → fail-safe to the flat constant")
    ok(scaled_frozen_kill_secs(-5) == 900, "negative verdict_timeout → fail-safe to the flat constant")
    ok(scaled_frozen_kill_secs(50, base_secs=100, max_secs=200, fraction=0.5) == 200, "explicit base/max/fraction override the module defaults and still clamp correctly")
    # _reviewer_assignee_identifier / _verdict_timeout_minutes_for_session —
    # gate-feedback ga-8rx980 on this same bead: the 12 checks above only ever
    # exercised scaled_frozen_kill_secs() directly with numeric/None inputs,
    # never the --assignee identifier this whole path is keyed on, against
    # realistic session/bead data — which is exactly how the reap_frozen_reviewers
    # call site's bug (passing the session's internal `id`, e.g. "ga-wisp-1n9gxe",
    # when a verdict bead is actually assigned to the session's name/alias, e.g.
    # "gate-reviewer-adhoc-a6280474de") went undetected: every check passed while
    # the fix silently never engaged.
    ok(_reviewer_assignee_identifier({"id": "ga-wisp-1n9gxe", "session_name": "gate-reviewer-adhoc-a6280474de"}) == "gate-reviewer-adhoc-a6280474de",
       "session_name preferred over id when both present — the exact dict shape a live gate-reviewer session carries")
    ok(_reviewer_assignee_identifier({"id": "ga-wisp-1n9gxe", "alias": "gate-reviewer-adhoc-a6280474de"}) == "gate-reviewer-adhoc-a6280474de",
       "alias also preferred over id")
    ok(_reviewer_assignee_identifier({"id": "ga-wisp-1n9gxe"}) == "ga-wisp-1n9gxe",
       "id is still the fail-safe fallback when no name/alias field exists at all — never worse than the pre-fix behavior")
    def _fake_sh_vtms(args, timeout=20, stdin=None):
        if len(args) > 4 and args[4] == "list":
            assignee = args[8] if len(args) > 8 else None
            if assignee == "gate-reviewer-adhoc-a6280474de":
                return subprocess.CompletedProcess(args=args, returncode=0,
                    stdout='[{"status":"in_progress","description":"gate_run: ga-fake-run-1\\n"}]')
            return subprocess.CompletedProcess(args=args, returncode=0, stdout="[]")
        if len(args) > 4 and args[4] == "show":
            return subprocess.CompletedProcess(args=args, returncode=0,
                stdout='[{"description":"verdict_timeout_minutes: 34\\n"}]')
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="")
    _real_sh_vtms = globals()["sh"]
    try:
        globals()["sh"] = _fake_sh_vtms
        ok(_verdict_timeout_minutes_for_session("ga-wisp-1n9gxe") is None,
           "session's internal id form → --assignee lookup matches nothing → None (reproduces the live bug: this is what the pre-fix call site passed)")
        ok(_verdict_timeout_minutes_for_session("gate-reviewer-adhoc-a6280474de") == 34.0,
           "the SAME session's name/alias form (what a verdict bead is actually assigned to) resolves the two-hop lookup correctly — this is what the fixed call site must pass")
    finally:
        globals()["sh"] = _real_sh_vtms
    # _last_active_epoch — must parse the tz-OFFSET form (session JSON), not just UTC-Z
    ok(_last_active_epoch("2026-07-02T16:06:29-03:00") is not None, "tz-offset last_active parses (the session-JSON form)")
    ok(_last_active_epoch("2026-07-02T19:06:29Z") is not None, "UTC-Z last_active parses too")
    ok(_last_active_epoch("") is None and _last_active_epoch("garbage") is None, "empty/garbage → None (never frozen)")
    # the two forms above name the SAME instant → equal epochs (offset math correct)
    a = _last_active_epoch("2026-07-02T16:06:29-03:00"); b = _last_active_epoch("2026-07-02T19:06:29Z")
    ok(a is not None and b is not None and abs(a - b) < 1, "-03:00 and its UTC-Z equivalent map to the same epoch")
    # gate_status_anchor_verdict — ga-bt12x0: durable per-marker staleness anchor
    # (`bd label add`/`remove` — the ONLY mechanism any gate-status transition ever
    # uses — never bumps a bead's updated_at; only `bd update`/`--set-metadata` do.
    # This replaces every `now - updated_at` staleness read across FIX 2/4/6/7/
    # needs-rebase with a watchdog-owned anchor that resets whenever the CURRENT
    # label doesn't match what was last recorded — whether that's this watchdog's
    # own prior transition or a human's raw manual relabel, indistinguishable and
    # both must reset the clock the same way).
    ok(gate_status_anchor_verdict("", "queued", 1000) == (0, True), "no anchor yet (first sight of this bead) → age=0, stamp needed")
    ok(gate_status_anchor_verdict("garbage", "queued", 1000) == (0, True), "unparseable anchor (no '@') → age=0, stamp needed (fail-open, never falsely ancient)")
    ok(gate_status_anchor_verdict("parked-needs-human@100", "queued", 1000) == (0, True), "anchor status != current status (the ga-tyi7k3 manual re-queue shape) → age=0, clock RESET")
    ok(gate_status_anchor_verdict("queued@100", "queued", 1000) == (900, False), "anchor status == current status → age = now - anchor epoch, no re-stamp")
    ok(gate_status_anchor_verdict("dispatching@bogus", "dispatching", 1000) == (0, True), "unparseable epoch half → age=0, stamp needed (fail-open)")
    ok(gate_status_anchor_verdict("dispatching@1000", "dispatching", 1000) == (0, False), "zero elapsed since stamp → age=0, and no re-stamp needed (status already matches)")
    ok(gate_status_anchor_verdict("dispatching@2000", "dispatching", 1000) == (0, False), "future-dated anchor (clock skew) → clamped to age=0, never negative")
    # FIX 4 — orphan_marker_verdict (queued-marker cleanup; now branch-merge-aware)
    M = 15 * 60
    ok(orphan_marker_verdict(9 * 60, M, True, True, True, "merged") == "wait", "young marker (9m<15m) → wait (spin-up race window)")
    ok(orphan_marker_verdict(600 * 60, M, True, True, False, "merged") == "close-source-done", "old + source CLOSED + branch MERGED → close orphan")
    ok(orphan_marker_verdict(600 * 60, M, True, True, False, "missing") == "close-source-done", "old + source CLOSED + branch MISSING (abandoned) → close orphan")
    ok(orphan_marker_verdict(600 * 60, M, True, True, True, "merged") == "close-source-done", "closed+merged WINS over reviewing (done regardless)")
    # the ga-w5agg/ga-d2jil bug: source closed by janitor but branch NOT merged → NEVER false-close
    ok(orphan_marker_verdict(600 * 60, M, True, True, False, "unmerged") == "recover-stranded", "old + source CLOSED but branch UNMERGED → recover, NEVER false-close (the ga-w5agg/ga-d2jil bug)")
    ok(orphan_marker_verdict(600 * 60, M, True, True, False, "unknown") == "keep", "source closed but branch state UNKNOWN → keep (fail-safe, never blind-close as merged)")
    ok(orphan_marker_verdict(572 * 60, M, True, False, True) == "clear-stale-reviewing", "old + source OPEN + gate:reviewing → clear stale (the wa-ya17c case)")
    ok(orphan_marker_verdict(572 * 60, M, True, False, False) == "keep", "old + source open + no reviewing → keep (nothing stale)")
    ok(orphan_marker_verdict(600 * 60, M, False, False, False) == "keep", "source UNREADABLE → keep (fail-safe, never blind-close)")
    # ga-i0n83: source OPEN + explicit human park (gate:needs-human*) — the marker was
    # previously left sitting queued/ready/claimed forever as silent phantom-in-gate
    # depth (the "source PARKEADO needs-rebase-cleanup" case from the original report).
    ok(orphan_marker_verdict(572 * 60, M, True, False, False, "unknown", True) == "park-source-needs-human",
       "old + source OPEN + needs-human (explicit park) → park the marker, stop counting as active-in-gate (ga-i0n83)")
    ok(orphan_marker_verdict(572 * 60, M, True, False, True, "unknown", True) == "park-source-needs-human",
       "needs-human WINS over reviewing when both present (mirrors the ga-c1s8 circuit-break carve-out precedence)")
    ok(orphan_marker_verdict(9 * 60, M, True, False, False, "unknown", True) == "wait",
       "needs-human still respects the young-marker spin-up window (9m<15m)")
    ok(orphan_marker_verdict(600 * 60, M, True, True, False, "merged", True) == "close-source-done",
       "source CLOSED + branch merged WINS over needs-human (closed-and-landed is decisive regardless of a stale park label)")
    ok(orphan_marker_verdict(600 * 60, M, False, False, False, "unknown", True) == "keep",
       "source UNREADABLE still fail-safes to keep even if needs_human was somehow True (can't-verify wins)")
    # ga-i0n83 (Python twin of the shell set_gate_status fix): the ADD must run
    # BEFORE the removes — an interruption (crash/Dolt hiccup) between the two
    # bd calls must never leave a bead with ZERO gate-status:* labels
    # (unreachable by construction, ga-5jyo8). A single failing bd call can't
    # distinguish the two orders (both already swallow a bad returncode via
    # sh()'s own exception handling and keep going), so observe the ACTUAL call
    # order via a fake sh() that logs every subprocess invocation it sees.
    _sgs_calls = []
    def _fake_sh_sgs(args, timeout=20, stdin=None):
        _sgs_calls.append(list(args))
        if len(args) > 4 and args[4] == "show":
            return subprocess.CompletedProcess(args=args, returncode=0,
                stdout='[{"labels":["gate-status:dispatching","other:keepme"]}]')
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="")
    _real_sh_sgs = globals()["sh"]
    try:
        globals()["sh"] = _fake_sh_sgs
        set_gate_status_py("fake-bead-3", "queued")
        label_calls = [c for c in _sgs_calls if len(c) > 3 and c[3] == "label"]
        add_idx = next((i for i, c in enumerate(label_calls) if c[4] == "add"), None)
        remove_idx = next((i for i, c in enumerate(label_calls) if c[4] == "remove"), None)
        ok(add_idx is not None and remove_idx is not None and add_idx < remove_idx,
           "set_gate_status_py ADDs before it REMOVEs (ga-i0n83, Python twin) — no zero-gate-status window")
    finally:
        globals()["sh"] = _real_sh_sgs
    # ga-i0n83: _source_review_state must resolve rigs the SAME way
    # _source_bead_state does (prefix fallback) — without this, FIX 4's
    # needs_human read (via _source_bead_state, called separately in
    # reap_orphan_and_stale_markers) can resolve a source that
    # _source_review_state's weaker resolved= flag then discards, making
    # park-source-needs-human unreachable for exactly the marker shape most
    # likely to need it (a non-HQ-rig source missing/wrong on bead-rig:,
    # ga-c1s8). Structural check (not a full mock — both functions shell out
    # the same way): the two must stay textually in sync on rig resolution.
    ok("_rig_path_by_prefix(_bead_id_prefix(" in inspect.getsource(_source_review_state),
       "_source_review_state falls back to _rig_path_by_prefix like _source_bead_state does (ga-i0n83) — without this the needs_human signal FIX 4 computes separately can never reach a verdict for a source _source_review_state alone couldn't resolve")
    # _branch_merged_state (shared by FIX 4 + FIX 9) — ga-7b19e attempt 3 root-cause fix.
    # GATE-FEEDBACK (attempt 2 FAIL): sh() returning None (subprocess exception/timeout)
    # on the rev-parse call fell into the SAME branch as a confirmed-absent ref, so a
    # transient git failure under this city's documented load (Dolt-hot, 100+ concurrent
    # worktrees) was silently reported as "missing" instead of "unknown" — letting FIX 4
    # or FIX 9 auto-close a marker (and strip a source bead's label) for a branch that
    # was actually still real and unmerged. These monkeypatch sh() itself since
    # _branch_merged_state's whole job is interpreting subprocess results.
    _CP = subprocess.CompletedProcess
    _bms_calls = []
    def _fake_sh_bms(fetch_is_none=False, fetch_rc=0, rev_is_none=False, rev_rc=0,
                      rev_stdout="abc123\n", merge_rc=0):
        def _f(args, timeout=20, stdin=None):
            _bms_calls.append(list(args))
            if "fetch" in args:
                return None if fetch_is_none else _CP(args=args, returncode=fetch_rc, stdout="")
            if "rev-parse" in args:
                return None if rev_is_none else _CP(args=args, returncode=rev_rc, stdout=rev_stdout)
            if "merge-base" in args:
                return _CP(args=args, returncode=merge_rc, stdout="")
            return None
        return _f
    _real_sh = globals()["sh"]
    try:
        globals()["sh"] = _fake_sh_bms(rev_is_none=True)
        ok(_branch_merged_state("br") == "unknown",
           "GATE-FEEDBACK regression (ga-7b19e attempt 2 FAIL): sh() returns None on rev-parse (timeout/exception) → unknown, NOT missing — mirrors the anc-is-None handling a few lines below in the same function")

        _bms_calls.clear()
        globals()["sh"] = _fake_sh_bms(fetch_is_none=True)
        ok(_branch_merged_state("br") == "unknown",
           "sh() returns None on fetch (timeout/exception) → unknown; a wedged fetch must never let a stale local view masquerade as ground truth")
        ok(not any("rev-parse" in c for c in _bms_calls),
           "a failed fetch short-circuits BEFORE rev-parse runs — never trust local refs when fetch itself couldn't confirm them fresh")

        _bms_calls.clear()
        globals()["sh"] = _fake_sh_bms(fetch_rc=1)
        ok(_branch_merged_state("br") == "unknown",
           "fetch runs but returns nonzero (network hiccup etc.) → unknown, same as sh()-returns-None — a failed fetch is a failed fetch regardless of failure mode")
        ok(not any("rev-parse" in c for c in _bms_calls),
           "nonzero-returncode fetch also short-circuits before rev-parse")

        globals()["sh"] = _fake_sh_bms(rev_rc=1, rev_stdout="")
        ok(_branch_merged_state("br") == "missing",
           "fetch OK + rev-parse ACTUALLY RAN and confirmed the ref doesn't resolve (returncode!=0, empty stdout) → missing is still reachable — the fix narrows what counts as missing, it doesn't remove the state")

        globals()["sh"] = _fake_sh_bms(merge_rc=0)
        ok(_branch_merged_state("br") == "merged", "fetch OK + rev-parse OK + merge-base ancestor(rc=0) → merged (unchanged happy path)")

        globals()["sh"] = _fake_sh_bms(merge_rc=1)
        ok(_branch_merged_state("br") == "unmerged", "fetch OK + rev-parse OK + merge-base not-ancestor(rc=1) → unmerged (unchanged happy path)")

        ok(_branch_merged_state("") == "unknown", "empty branch name → unknown (unchanged guard, no sh() call at all)")
    finally:
        globals()["sh"] = _real_sh
    # FIX 5 — stranded_verdict_verdict (delivered==total stuck run recovery)
    S = 15 * 60
    ok(stranded_verdict_verdict(9 * 60, S, 1, 1) == "skip:young", "young run (9m<15m) → skip (a finalize is seconds after last verdict)")
    ok(stranded_verdict_verdict(38 * 60, S, 1, 1) == "recover", "old + 1/1 delivered → recover (the wa-99jug case)")
    ok(stranded_verdict_verdict(38 * 60, S, 3, 3) == "recover", "old + 3/3 delivered → recover")
    ok(stranded_verdict_verdict(38 * 60, S, 0, 1) == "skip:collecting", "0/1 delivered → skip (still collecting — a real in-progress review)")
    ok(stranded_verdict_verdict(38 * 60, S, 1, 3) == "skip:collecting", "1/3 delivered → skip (partial — not fully terminal-ready)")
    ok(stranded_verdict_verdict(38 * 60, S, 0, 0) == "skip:not-a-run", "0 verdict beads → skip (guard claim-tracking run, not a review)")
    ok(stranded_verdict_verdict(38 * 60, S, -1, -1) == "skip:query-failed", "unreadable verdict counts → skip (never act blind)")
    # boundary: FIX 1 (delivered==0) and FIX 5 (delivered==total) are mutually exclusive
    ok(stranded_verdict_verdict(38 * 60, S, 0, 2) != "recover", "delivered==0 is FIX 1's domain, NOT FIX 5 (no double-handling)")
    # ga-mwsg: FIX 5's stranded-cap escalation must label the SOURCE bead too, not just
    # the marker — FIX 2's skip:parked-needs-human carve-out (asserted above) reads ONLY
    # the source bead's gate:needs-human label. A marker-only label leaves FIX 2 free to
    # requeue right back over the escalation (observed live: marker ga-wisp-0uxxi5
    # escalated 08:51:59Z, requeued by FIX 2 08:52:03Z, 4s later — the circuit breaker
    # never actually broke the circuit).
    ok(set(stranded_escalation_needs_human_targets("ga-wisp-mk1", "ga-4cb2")) == {"ga-wisp-mk1", "ga-4cb2"},
       "stranded-cap escalation must label BOTH marker AND source bead (ga-mwsg)")
    ok(stranded_escalation_needs_human_targets("ga-wisp-mk1", "") == ["ga-wisp-mk1"],
       "no resolvable source bead → label marker only (fail-safe, never crash on empty source)")
    # FIX 6 — stale_review_marker_verdict (dispatching|reviewing marker, dead reviewer, NO run)
    R = 15 * 60
    ok(stale_review_marker_verdict("reviewing", 9 * 60, R, False) == "wait", "young reviewing marker (9m<15m) → wait (dispatch→run-create spin-up)")
    ok(stale_review_marker_verdict("reviewing", 40 * 60, R, False) == "requeue", "old reviewing + NO open run → requeue (the wa-b7z7c dead-reviewer orphan)")
    ok(stale_review_marker_verdict("dispatching", 40 * 60, R, False) == "requeue", "old dispatching + NO open run → requeue (reviewer never materialized)")
    ok(stale_review_marker_verdict("reviewing", 40 * 60, R, True) == "skip:live-run", "reviewing + OPEN running run → skip (FIX 1/5 own it)")
    ok(stale_review_marker_verdict("dispatching", 40 * 60, R, True) == "skip:live-run", "dispatching + open run → skip (a live review, not stale)")
    ok(stale_review_marker_verdict("reviewing", 40 * 60, R, None) == "skip:run-query-failed", "run-query failed (None) → skip (never requeue blind on a Dolt glitch)")
    ok(stale_review_marker_verdict("queued", 40 * 60, R, False) == "skip:not-review-status", "queued marker → not FIX 6's domain (FIX 4 owns queued/ready/claimed)")
    ok(stale_review_marker_verdict("passed", 40 * 60, R, False) == "skip:not-review-status", "terminal (passed) marker → skip")
    # boundary: FIX 6 (no run) and FIX 1/5 (open run) partition the dead-reviewer space
    ok(stale_review_marker_verdict("reviewing", 40 * 60, R, True) != "requeue", "an OPEN run is FIX 1/5's domain, NOT FIX 6 (no double-handling)")
    # FIX 3 extension (ga-pp5vh) — frozen_reviewer_run_verdict: post-kill run/marker recovery
    ok(frozen_reviewer_run_verdict({"sess-A"}, {"sess-A", "alias-A"}) == "supersede",
       "killed session is the SOLE pending reviewer (matched via any identity field) → supersede + requeue (ga-pp5vh)")
    ok(frozen_reviewer_run_verdict({"sess-A", "sess-B"}, {"sess-A"}) == "skip:other-pending",
       "another reviewer still pending on the run → skip, leave to FIX 1/timeout (never end a run others are still working)")
    ok(frozen_reviewer_run_verdict({"sess-B"}, {"sess-A"}) == "skip:not-pending",
       "killed session isn't in the run's pending set (never assigned, or already delivered) → skip")
    ok(frozen_reviewer_run_verdict(set(), {"sess-A"}) == "skip:not-pending",
       "no pending reviewers at all (verdicts already fully delivered) → skip, nothing to recover")
    ok(frozen_reviewer_run_verdict(None, {"sess-A"}) == "skip:query-failed",
       "pending-reviewer query failed (None) → fail-safe skip, never supersede blind")
    # AC3 guard-rail: a BOOTING reviewer (state=creating, per quality-gate-dispatcher.sh's
    # session_is_booting) must never be killed nor have its run superseded/marker
    # re-queued. frozen_reviewer_verdict's state!="active" fail-safe already covers this
    # (a booting session is never "active"), so FIX 3's extension inherits the guard for
    # free — this pins that inheritance explicitly rather than relying on the general
    # non-active-state case above.
    ok(frozen_reviewer_verdict("creating", 5000, 900) == "keep", "booting session (state=creating) → keep, NEVER killed (boot-grace inherited for free, AC3 ga-pp5vh)")
    # ga-9as9h: _close_pending_verdicts_for_run — the verdict-reclaim step FIX 1
    # and FIX 3 both call right after superseding a run's OWN close. Same
    # monkeypatched-sh() pattern as the set_gate_status_py check above (real
    # function, fake subprocess layer): this helper's whole job IS bd
    # list/comment/close calls, not pure logic, so it can't be tested purely.
    # The list query always goes through the `bash BD_LIST_CACHED ...` wrapper
    # (args[0]=="bash"); comment/close go through bare `bd` (args[0]=="bd").
    _cpv_calls = []
    def _fake_sh_cpv(args, timeout=20, stdin=None):
        _cpv_calls.append(list(args))
        if args and args[0] == "bash":
            return subprocess.CompletedProcess(args=args, returncode=0, stdout=json.dumps([
                {"id": "vid-open-1", "status": "open", "assignee": "gate-reviewer-adhoc-aaa"},
                {"id": "vid-closed-1", "status": "closed", "assignee": "gate-reviewer-adhoc-bbb"},
                {"status": "open"},  # malformed row, no id — must be skipped, never crash
            ]))
        # ga-o2dlg8: close must carry --force or it's refused, mirroring the
        # REAL ownership guard (this watchdog's actor resolves to
        # "automation", never equal to a verdict bead's per-session
        # assignee — verified live via `env -u BEADS_ACTOR BD_ACTOR=automation
        # bd close <id>`). A fake that returns 0 unconditionally would let
        # this whole scenario pass even if --force were silently dropped
        # again — the exact regression ga-o2dlg8 filed (zero real production
        # successes ever, only this test's own always-succeeds fake made it
        # look covered).
        if "close" in args and "--force" not in args:
            return subprocess.CompletedProcess(args=args, returncode=1, stdout="",
                stderr='cannot close: assignee is "gate-reviewer-adhoc-aaa", actor is "automation"; reclaim or use --force to override')
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="")
    _real_sh_cpv = globals()["sh"]
    try:
        globals()["sh"] = _fake_sh_cpv
        closed = _close_pending_verdicts_for_run("run-X", "test reason", "TESTCTX")
        ok(closed == ["vid-open-1"],
           "ga-9as9h: closes exactly the OPEN verdict bead, skips the already-closed one and the malformed row (got %r)" % closed)
        close_calls = [c for c in _cpv_calls if len(c) > 3 and c[3] == "close"]
        ok(len(close_calls) == 1 and close_calls[0][4] == "vid-open-1",
           "ga-9as9h: exactly one bd close call, targeting the open verdict bead (not the closed one)")
        ok(not any(len(c) > 4 and c[4] == "vid-closed-1" for c in _cpv_calls),
           "ga-9as9h: the already-closed verdict bead is never touched (idempotent — no double-close)")
        ok(bool(close_calls) and "--force" in close_calls[0],
           "ga-o2dlg8: the close call carries --force -- without it this fake refuses (mirrors the real actor!=assignee ownership guard), so 'closed' above would be [] instead of ['vid-open-1']")
    finally:
        globals()["sh"] = _real_sh_cpv
    # ga-9as9h: dry-run must never mutate — same convention as every other FIX.
    _cpv_dry_calls = []
    def _fake_sh_cpv_dry(args, timeout=20, stdin=None):
        _cpv_dry_calls.append(list(args))
        if args and args[0] == "bash":
            return subprocess.CompletedProcess(args=args, returncode=0, stdout=json.dumps([
                {"id": "vid-open-2", "status": "open", "assignee": "gate-reviewer-adhoc-ccc"},
            ]))
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="")
    _real_sh_cpv_dry = globals()["sh"]
    _real_dry_run = globals()["GRW_DRY_RUN"]
    try:
        globals()["sh"] = _fake_sh_cpv_dry
        globals()["GRW_DRY_RUN"] = True
        closed_dry = _close_pending_verdicts_for_run("run-Y", "test reason", "TESTCTX")
        ok(closed_dry == [], "ga-9as9h: dry-run reports nothing 'closed' (mutation never applied)")
        ok(not any(len(c) > 3 and c[0] == "bd" for c in _cpv_dry_calls),
           "ga-9as9h: dry-run issues zero bd comment/close calls — read-only preview only")
    finally:
        globals()["sh"] = _real_sh_cpv_dry
        globals()["GRW_DRY_RUN"] = _real_dry_run
    # ga-9as9h: fail-safe on query failure — never guess which verdicts are pending.
    def _fake_sh_cpv_fail(args, timeout=20, stdin=None):
        return subprocess.CompletedProcess(args=args, returncode=1, stdout="")
    _real_sh_cpv_fail = globals()["sh"]
    try:
        globals()["sh"] = _fake_sh_cpv_fail
        ok(_close_pending_verdicts_for_run("run-Z", "test reason", "TESTCTX") == [],
           "ga-9as9h: bd list failure (returncode!=0) → fail-safe empty, no blind close")
    finally:
        globals()["sh"] = _real_sh_cpv_fail
    # ga-9as9h: the master toggle must short-circuit before any I/O at all.
    _cpv_toggle_calls = []
    def _fake_sh_cpv_toggle(args, timeout=20, stdin=None):
        _cpv_toggle_calls.append(list(args))
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="[]")
    _real_sh_cpv_toggle = globals()["sh"]
    _real_toggle = globals()["GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED"]
    try:
        globals()["sh"] = _fake_sh_cpv_toggle
        globals()["GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED"] = False
        ok(_close_pending_verdicts_for_run("run-W", "test reason", "TESTCTX") == [],
           "ga-9as9h: GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED=False → no-op")
        ok(_cpv_toggle_calls == [],
           "ga-9as9h: disabled toggle short-circuits BEFORE any sh() call (zero I/O, not just zero mutation)")
    finally:
        globals()["sh"] = _real_sh_cpv_toggle
        globals()["GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED"] = _real_toggle
    # ga-9as9h: wiring drift-guards — prove BOTH known supersede-then-leaves-a-
    # verdict-bead-dangling call sites actually call the reclaim helper, not
    # just that the helper exists and works in isolation. Mirrors the
    # _source_review_state/_source_bead_state structural check above (same
    # "helper exists but nobody wired it in" failure shape).
    ok("_close_pending_verdicts_for_run(" in inspect.getsource(_requeue_run_after_frozen_kill),
       "ga-9as9h: FIX 3 (_requeue_run_after_frozen_kill) calls the verdict-reclaim helper after superseding its run")
    ok("_close_pending_verdicts_for_run(" in inspect.getsource(reap_hung_runs),
       "ga-9as9h: FIX 1 (reap_hung_runs) calls the verdict-reclaim helper after superseding its run")
    # FIX 2 — error_requeue_verdict (gate-status:error marker requeue decision; now
    # branch-merge-aware, ga-hckn3 — ports FIX 4's orphan_marker_verdict/FIX 7's
    # deferred_requeue_verdict branch_state discipline to the sibling gate-status:error
    # path, which had the textually identical gap)
    E = 8 * 60
    ok(error_requeue_verdict(300, E, False, False, False, 0, 3, "unknown", guard_refused=True) == "skip:young", "guard-refused + young → skip:young (grace first)")
    ok(error_requeue_verdict(E + 1, E, False, False, False, 0, 3, "unknown", guard_refused=True) == "close:guard-refused", "guard-refused + past grace → close, never requeue (ga-h3cje3 shape)")
    # I/O level (audit of 72dc10768 finding 7): the close is the thing that must happen, verified,
    # BEFORE any status flip; a failed close flips nothing and says so; dry-run writes nothing.
    _gr_calls = []
    _gr_close_rc = [0]
    def _fake_sh_gr(args, timeout=20, stdin=None):
        _gr_calls.append(list(args))
        head = list(args)[:5]
        if "close" in head:
            return subprocess.CompletedProcess(args=args, returncode=_gr_close_rc[0], stdout="", stderr=("bd: nope" if _gr_close_rc[0] else ""))
        if "show" in head:
            return subprocess.CompletedProcess(args=args, returncode=0, stdout='[{"labels":["gate-status:error","gate-guard:refused-e11"]}]')
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="", stderr="")
    _real_sh_gr = globals()["sh"]
    _real_dry_gr = globals()["GRW_DRY_RUN"]
    try:
        globals()["sh"] = _fake_sh_gr
        globals()["GRW_DRY_RUN"] = False
        _gr_calls[:] = []; _gr_close_rc[0] = 0
        r = _close_guard_refused_marker("fake-mk-gr1", "fake-src", "feat/x")
        close_i = next((i for i, c in enumerate(_gr_calls) if "close" in c[:5]), None)
        label_i = next((i for i, c in enumerate(_gr_calls) if "label" in c[:5]), None)
        ok(r is True, "verified close → True")
        ok(close_i is not None and label_i is not None and close_i < label_i, "the close happens BEFORE the status flip (ga-o2dlg8 order)")
        ok(any("superseded" in " ".join(c) for c in _gr_calls if "label" in c[:5]), "status flipped to superseded after a verified close")
        _gr_calls[:] = []; _gr_close_rc[0] = 1
        r = _close_guard_refused_marker("fake-mk-gr2", "fake-src", "feat/x")
        ok(r is False, "failed close → False (never claimed)")
        ok(not any("label" in c[:5] for c in _gr_calls), "failed close flips NO status — the marker stays gate-status:error for the next sweep")
        globals()["GRW_DRY_RUN"] = True
        _gr_calls[:] = []; _gr_close_rc[0] = 0
        r = _close_guard_refused_marker("fake-mk-gr3", "fake-src", "feat/x")
        ok(r is True and _gr_calls == [], "dry-run: True and not one subprocess call")
    finally:
        globals()["sh"] = _real_sh_gr
        globals()["GRW_DRY_RUN"] = _real_dry_gr
    ok(error_requeue_verdict(E + 1, E, True, False, True, 0, 3, "unknown", guard_refused=True) == "close:guard-refused", "guard-refused beats parked-needs-human: the marker is closed either way")
    ok(error_requeue_verdict(E + 1, E, False, False, False, 0, 3, "unknown", guard_refused=False) == "requeue", "no guard label → today's requeue (control)")
    ok(error_requeue_verdict(300, E, True, True, False, 0, 3, "merged") == "close:source-done", "source resolved+CLOSED+branch MERGED → close regardless of age (checked first)")
    ok(error_requeue_verdict(300, E, True, True, False, 0, 3, "missing") == "close:source-done", "source resolved+CLOSED+branch MISSING (abandoned) → close regardless of age")
    # the ga-w5agg/ga-d2jil bug class (ga-hckn3: FIX 2 had the same gap as pre-fix FIX 7/
    # ga-gd706): a closed source bead ALONE does NOT prove the branch landed — the normal
    # dog-self-closes-its-sling-bead-on-submission doctrine closes it immediately after
    # /gate-done regardless of whether a reviewer ever ran. branch_state UNMERGED or
    # UNKNOWN must fall through to the normal age/needs-human/oscillation handling below,
    # NEVER silently close-as-done.
    ok(error_requeue_verdict(600, E, True, True, False, 0, 3, "unmerged") == "requeue", "source CLOSED but branch UNMERGED (real stranding) → falls through to requeue, NEVER false-close (ga-hckn3)")
    ok(error_requeue_verdict(600, E, True, True, False, 0, 3, "unknown") == "requeue", "source CLOSED but branch state UNKNOWN (can't verify) → falls through to requeue, fail-safe (ga-hckn3)")
    ok(error_requeue_verdict(300, E, True, True, False, 0, 3, "unmerged") == "skip:young", "source CLOSED + branch UNMERGED but still in error < threshold → falls through to skip:young, not an immediate close (ga-hckn3)")
    ok(error_requeue_verdict(600, E, True, True, False, 3, 3, "unmerged") == "escalate:oscillating", "source CLOSED + branch UNMERGED + attempts exhausted → falls through to escalate, not a silent close (ga-hckn3)")
    ok(error_requeue_verdict(600, E, True, True, True, 0, 3, "unmerged") == "skip:parked-needs-human", "source CLOSED + branch UNMERGED but source ALSO needs-human → parked carve-out still wins over a bare requeue fall-through (ga-hckn3)")
    ok(error_requeue_verdict(600, E, True, True, False, 0, 3) == "requeue", "branch_state omitted → defaults to 'unknown' (fail-safe default, never close-as-done without explicit verification)")
    ok(error_requeue_verdict(60, E, True, False, False, 0, 3) == "skip:young", "in error < threshold → skip:young (let transient self-clear)")
    ok(error_requeue_verdict(600, E, True, False, True, 0, 3) == "skip:parked-needs-human", "source resolved + needs-human → NEVER requeue (the ga-c1s8 circuit-break carve-out)")
    ok(error_requeue_verdict(600, E, False, False, False, 0, 3) == "requeue", "source UNRESOLVABLE → fail-toward-recovery requeue (bounded by the oscillation cap below — the ga-c1s8 failure mode when rig resolution silently fails)")
    ok(error_requeue_verdict(600, E, True, False, False, 3, 3) == "escalate:oscillating", "requeue_count hit max_attempts → escalate, stop looping")
    ok(error_requeue_verdict(600, E, True, False, False, 2, 3) == "requeue", "requeue_count below max → requeue (one attempt left)")
    # ga-hp4wrx — a guard rejection (read from the marker's comments) is never requeued. The full
    # sweep/contract coverage lives in gate-recovery-watchdog.guard-rejected-no-requeue.selftest.sh.
    ok(error_requeue_verdict(600, E, True, False, False, 0, 3, guard_rejection="rejected") == "escalate:guard-rejected", "guard rejected the marker (comment) → escalate to the author, NOT requeue (ga-hp4wrx; ga-xj6rp0 was requeued 12 min after the guard's own rejection)")
    ok(error_requeue_verdict(600, E, True, False, False, 3, 3, guard_rejection="rejected") == "escalate:guard-rejected", "guard rejected + requeue budget spent → the real reason, not 'oscillating'")
    ok(error_requeue_verdict(600, E, True, False, False, 0, 3, guard_rejection="unknown") == "hold:rejection-unknown", "marker comments unreadable → inert hold, never a requeue (three-state read: unknown is not none)")
    ok(error_requeue_verdict(600, E, True, False, False, 0, 3, guard_rejection="none") == "requeue", "comments read, no guard rejection → requeue as before")
    ok(guard_rejection_from_comments_json('[{"text": "Gate guard rejected marker: invalid/unsafe field values."}]')[0] == "rejected", "comment opening with the guard's prefix → rejected")
    ok(guard_rejection_from_comments_json('[{"text": "auto-requeued"}]')[0] == "none" and guard_rejection_from_comments_json("[]")[0] == "none", "readable comments without a rejection (or none at all) → none")
    ok(guard_rejection_from_comments_json("")[0] == "unknown" and guard_rejection_from_comments_json("{")[0] == "unknown", "empty/garbled comments output → unknown, never none")
    # FIX 7 — deferred_requeue_verdict (gate-status:deferred marker recovery, ga-y1kk)
    D = 8 * 60
    ok(deferred_requeue_verdict(300, D, True, True, False, True, 0, 3, branch_state="merged") == "close:source-done", "source resolved+CLOSED+branch MERGED → close regardless of age/author (checked first; ga-gd706 fix-attempt-2: branch_state now required to reach this verdict)")
    ok(deferred_requeue_verdict(600, D, True, True, False, True, 0, 3, branch_state="unmerged") == "requeue", "source resolved+CLOSED but branch UNMERGED (real stranding, ga-gd706) → falls through to requeue, never silently superseded")
    ok(deferred_requeue_verdict(600, D, True, True, False, True, 0, 3) == "requeue", "branch_state omitted → fail-safe default 'unknown' → falls through same as unmerged, never a silent close-by-omission (ga-gd706)")
    ok(deferred_requeue_verdict(600, D, True, True, False, True, 0, 3, branch_state="missing") == "close:source-done", "source resolved+CLOSED and branch MISSING (deleted/renamed) → close, safe to treat as abandoned")
    ok(deferred_requeue_verdict(60, D, True, False, False, True, 0, 3) == "skip:young", "deferred < threshold → skip:young (give gate.submitted_by/a human time to land)")
    ok(deferred_requeue_verdict(600, D, True, False, True, True, 0, 3) == "skip:parked-needs-human", "source needs-human → never requeue")
    ok(deferred_requeue_verdict(600, D, True, False, False, True, 0, 3) == "requeue", "source resolved + derivable author now present → requeue (the ga-y1kk fix)")
    ok(deferred_requeue_verdict(600, D, True, False, False, True, 3, 3) == "escalate:oscillating", "derivable author present but attempts exhausted → escalate, not another requeue")
    ok(deferred_requeue_verdict(600, D, True, False, False, False, 0, 3) == "skip:unresolvable", "source resolved but STILL no derivable author, attempts remain → wait, don't requeue blind")
    ok(deferred_requeue_verdict(600, D, False, False, False, False, 0, 3) == "skip:unresolvable", "source unresolved (bead lookup failed), attempts remain → wait, never close on one blip")
    ok(deferred_requeue_verdict(600, D, False, False, False, False, 3, 3) == "close:unresolvable", "source unresolved across max_attempts sweeps → genuinely gone (ga-y1kk: 'bead também sumiu') → close with explicit reason")
    ok(deferred_requeue_verdict(600, D, True, False, False, False, 3, 3) == "close:unresolvable", "source resolved but NEVER grew a derivable author across max_attempts → also terminal close (never oscillate — it never had one to lose)")
    ok(deferred_requeue_verdict(600, D, False, False, False, True, 0, 3) == "requeue", "GATE-FEEDBACK gate_run=ga-wisp-d9fqvt attempt 1: source UNRESOLVED (transient query failure or genuinely gone) but marker already carries gate.submitted_by (has_derivable_author=True from the marker's OWN metadata, independent of source resolution — exactly ga-wisp-5zki27's manual-recovery scenario) → requeue, NOT skip:unresolvable")
    ok(deferred_requeue_verdict(600, D, False, False, False, True, 3, 3) == "escalate:oscillating", "same source-unresolved+gate.submitted_by-present marker, attempts now exhausted → escalate (an author WAS derivable the whole time), never close:unresolvable with a reason that would falsely claim gate.submitted_by is absent")
    # ga-c1s8 — _bead_id_prefix, the fallback rig-resolution key when bead-rig: is absent
    ok(_bead_id_prefix("wa-10srb") == "wa", "wa-10srb -> wa (the ga-c1s8 marker's WA-rig source bead)")
    ok(_bead_id_prefix("ga-wisp-me6y20") == "ga", "ga-wisp-me6y20 -> ga (split on the FIRST hyphen only)")
    ok(_bead_id_prefix("") == "" and _bead_id_prefix(None) == "", "empty/None -> '' (fail-safe, never crashes)")
    ok(_bead_id_prefix("noHyphenId") == "", "no hyphen -> '' (unknown prefix, fails safe to HQ-only lookup)")
    # FIX 8 — orphan_gate_label_verdict (phantom gate:queued/gate:reviewing, NO marker at all)
    T = ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD
    ok(orphan_gate_label_verdict(T - 1, T) == "wait", "one sweep short of threshold -> wait")
    ok(orphan_gate_label_verdict(T, T) == "clear", "exactly at threshold -> clear")
    ok(orphan_gate_label_verdict(T + 5, T) == "clear", "past threshold -> still clear")
    ok(orphan_gate_label_verdict(0, T) == "wait", "never seen (0 hits) -> wait")
    ok(orphan_gate_label_verdict(1, 1) == "clear", "sanity: WITHOUT any hysteresis (threshold=1) a single sighting fires immediately — proving ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD=%d is the ONLY thing standing between a marker-visibility race (sweep 1 misses a just-created marker) and a false clear" % T)
    # FIX 8 — _update_orphan_gate_label_hits (the CONSECUTIVE-sweep counting rule)
    ok(_update_orphan_gate_label_hits({}, {("ga-x", "gate:queued")}) == {("ga-x", "gate:queued"): 1},
       "first sighting of a candidate -> hits=1")
    ok(_update_orphan_gate_label_hits({("ga-x", "gate:queued"): 1}, {("ga-x", "gate:queued")}) == {("ga-x", "gate:queued"): 2},
       "re-detected next sweep -> hits increments (consecutive)")
    ok(_update_orphan_gate_label_hits({("ga-x", "gate:queued"): 2}, set()) == {},
       "the ga-yzw06 race guard: NOT re-detected this sweep (a marker appeared, or the label's gone) -> DROPPED entirely, not merely frozen at 2")
    ok(_update_orphan_gate_label_hits({("ga-x", "gate:queued"): 2, ("ga-y", "gate:reviewing"): 5},
                                       {("ga-x", "gate:queued")}) == {("ga-x", "gate:queued"): 3},
       "unrelated pair (ga-y) drops out independently when not re-detected; the still-candidate pair (ga-x) keeps accumulating")
    ok(_update_orphan_gate_label_hits({("ga-x", "gate:queued"): 9}, {("ga-x", "gate:queued")}) != {("ga-x", "gate:queued"): 9},
       "re-detection always increments — a candidate never plateaus (guards against an off-by-one that silently stops counting)")
    # FIX 8 scenario: the exact marker-visibility race the bug (ga-yzw06) asks for —
    # sweep 1 sees a bead as unreferenced (marker just created by gate-done.md, not yet
    # queryable), sweep 2 sees the SAME marker now visible -> must NOT have fired.
    race = _update_orphan_gate_label_hits({}, {("ga-race", "gate:queued")})
    ok(orphan_gate_label_verdict(race[("ga-race", "gate:queued")], T) == "wait",
       "sweep 1 of a fresh candidate -> wait, never clear on a single sighting")
    race = _update_orphan_gate_label_hits(race, set())  # sweep 2: marker now visible, not a candidate
    ok(("ga-race", "gate:queued") not in race,
       "sweep 2 (marker now visible) resets the streak to gone — confirms hysteresis actually prevented the false clear, not just delayed it")
    # FIX 8 — _gate_label_is_post_merge (ga-1ze3fr): a bead that already PASSED
    # the gate and merged must never be treated as a phantom-label candidate,
    # no matter how long it sits with no open marker — it's in delivery, not
    # stuck. wa-r4ehy.2/wa-q0crq/wa-gabee were all this exact shape.
    ok(_gate_label_is_post_merge(["gate:queued"]) is False,
       "gate:queued alone (no gate:passed, no delivery:*) -> NOT post-merge; FIX 8 keeps treating it as a candidate exactly as before (must NOT over-exclude genuine phantoms)")
    ok(_gate_label_is_post_merge(["gate:queued", "gate:passed"]) is True,
       "gate:queued + gate:passed -> post-merge; the ga-1ze3fr bug shape (passed+merged, gate:queued left over, no open marker) — excluded from FIX 8 candidacy")
    ok(_gate_label_is_post_merge(["gate:reviewing", "delivery:pending-restart"]) is True,
       "gate:reviewing + delivery:pending-restart -> post-merge (the NEEDS_GUARDED_RESTART hold, ga-l7n3v) — excluded")
    ok(_gate_label_is_post_merge(["gate:queued", "delivery:running"]) is True,
       "any delivery:* label, not just pending-restart -> excluded (prefix match, not a fixed enum)")
    ok(_gate_label_is_post_merge([]) is False and _gate_label_is_post_merge(None) is False,
       "no labels / None -> not post-merge, never crashes (fail-open to prior behavior, fail-safe on bad input)")
    ok(_gate_label_is_post_merge(["delivery"]) is False,
       "a bare 'delivery' label with no colon does NOT match the delivery:* prefix test (guards a startswith('delivery') typo that would over-exclude unrelated labels)")
    ok(_gate_label_is_post_merge(["deliverywrong:x"]) is False,
       "a label merely starting with the letters 'delivery' but no colon boundary must NOT match — startswith('delivery:') requires the colon")
    # FIX 8 end-to-end (ga-1ze3fr acceptance criteria): prove the guard is
    # actually WIRED into _beads_with_gate_label's I/O path, not just correct
    # in isolation. Mocks sh() (this file's established pattern, e.g. the
    # _fake_sh_vtms block above) for both the `gc rig list` call _rig_paths()
    # makes and the `bd list` call this function makes, and force-resets the
    # _RIG_PATHS cache first so the rig-list mock is guaranteed to be hit
    # regardless of what an earlier test in this run may have cached.
    _real_rig_paths_state = dict(_RIG_PATHS)
    def _fake_sh_fix8(args, timeout=20, stdin=None):
        if args and args[0] == "gc":
            return subprocess.CompletedProcess(args=args, returncode=0, stdout='{"rigs":[]}')
        if len(args) > 4 and args[4] == "list":
            return subprocess.CompletedProcess(args=args, returncode=0,
                stdout='[{"id":"wa-r4ehy.2","labels":["gate:queued","gate:passed","delivery:pending-restart"]},'
                       '{"id":"wa-plain","labels":["gate:queued"]}]')
        return subprocess.CompletedProcess(args=args, returncode=0, stdout="")
    _real_sh_fix8 = globals()["sh"]
    try:
        _RIG_PATHS["ts"] = 0.0
        _RIG_PATHS["map"] = {}
        _RIG_PATHS["by_prefix"] = {}
        globals()["sh"] = _fake_sh_fix8
        fix8_result = _beads_with_gate_label("gate:queued")
        ok(fix8_result is not None, "query succeeds (fake sh answers both the rig-list and bd-list calls)")
        fix8_ids = [bid for bid, _store in (fix8_result or [])]
        ok("wa-r4ehy.2" not in fix8_ids,
           "REGRESSION (reproduces FAIL on pre-fix code): the ga-1ze3fr shape (gate:queued + gate:passed + delivery:pending-restart, no open marker) is EXCLUDED — pre-fix code had no _gate_label_is_post_merge filter and would have included it as an orphan candidate")
        ok("wa-plain" in fix8_ids,
           "a plain gate:queued bead with no gate:passed/delivery:* is still INCLUDED — unchanged prior behavior for the genuine-phantom case")
    finally:
        globals()["sh"] = _real_sh_fix8
        _RIG_PATHS["ts"] = _real_rig_paths_state["ts"]
        _RIG_PATHS["map"] = _real_rig_paths_state["map"]
        _RIG_PATHS["by_prefix"] = _real_rig_paths_state["by_prefix"]
    # FIX 8 mother shield (ga-vdac4cj). children_marker_verdict is PURE: held / none / unknown.
    _MS_REF = {"ga-mom.1", "ga-mom.2"}
    ok(children_marker_verdict([{"id": "ga-mom.1", "status": "open"}], _MS_REF) == "held",
       "ga-vdac4cj: an open child referenced by an open marker -> held (the mother's gate:queued is legitimate)")
    ok(children_marker_verdict([{"id": "ga-mom.1", "status": "closed"}], _MS_REF) == "none",
       "ga-vdac4cj: the only child is CLOSED -> none, even if a marker still names it (the work is no longer in the children's hands)")
    ok(children_marker_verdict([{"id": "ga-other.1", "status": "open"}], _MS_REF) == "none",
       "ga-vdac4cj: an open child with NO marker -> none (nothing in the gate holds the mother's label)")
    ok(children_marker_verdict([], _MS_REF) == "none",
       "ga-vdac4cj: no children at all (the plain ga-yzw06 phantom) -> none, FIX 8 keeps clearing it exactly as before")
    ok(children_marker_verdict(None, _MS_REF) == "unknown",
       "ga-vdac4cj: children read FAILED (None) -> unknown, never 'none'")
    ok(children_marker_verdict({"error": "x"}, _MS_REF) == "unknown" and children_marker_verdict("oops", _MS_REF) == "unknown",
       "ga-vdac4cj: an answer that is not a list -> unknown")
    ok(children_marker_verdict([{"id": "ga-mom.1", "status": "open"}, "junk"], _MS_REF) == "unknown",
       "ga-vdac4cj: a row that is not an object -> unknown (the whole read is distrusted, even if an earlier row was held)")
    ok(children_marker_verdict([{"status": "open"}], _MS_REF) == "unknown",
       "ga-vdac4cj: a child row with no id -> unknown")
    ok(children_marker_verdict([{"id": "ga-mom.9", "status": "open"}, {"id": "ga-mom.2", "status": "in_progress"}], _MS_REF) == "held",
       "ga-vdac4cj: ONE marked child among several is enough (in_progress counts as not closed)")
    # End to end: reap_orphan_gate_labels on a mother. sh() is mocked; every write is recorded. Three sweeps with
    # CONFIRM_THRESHOLD=3 is the point: before this fix the mother was cleared on the third.
    import io, contextlib
    class _MsRstate(object):
        orphan_gate_label_hits = {}
    def _ms_sweep(children_stdout, children_rc=0, n_sweeps=None, mother_labels=None):
        calls = []
        def _fake(args, timeout=20, stdin=None):
            calls.append(list(args))
            if args and args[0] == "gc":
                return subprocess.CompletedProcess(args=args, returncode=0, stdout='{"rigs":[]}')
            if args[:1] == ["bash"] and "type:quality-gate-marker" in args:
                return subprocess.CompletedProcess(args=args, returncode=0,
                    stdout='[{"id":"ga-mk1","labels":["type:quality-gate-marker","source-bead:ga-mom.1","gate-status:queued"]}]')
            if args[:1] == ["bash"] and "gate:queued" in args:
                return subprocess.CompletedProcess(args=args, returncode=0,
                    stdout=json.dumps([{"id": "ga-mom", "labels": mother_labels or ["gate:queued", "story:approved"]}]))
            if args[:1] == ["bash"] and "gate:reviewing" in args:
                return subprocess.CompletedProcess(args=args, returncode=0, stdout="[]")
            if args[:1] == ["bd"] and "--parent" in args:
                return subprocess.CompletedProcess(args=args, returncode=children_rc, stdout=children_stdout)
            return subprocess.CompletedProcess(args=args, returncode=0, stdout="")
        _patched = dict(sh=_fake, GRW_ENABLED=True, GRW_DRY_RUN=False, GRW_REAP_ORPHAN_GATE_LABEL_ENABLED=True,
                        notify=lambda msg, prio: None, _recovery_ledger=lambda *a, **k: None)
        _saved_g = {k: globals()[k] for k in _patched}
        _rs = _MsRstate()
        _rs.orphan_gate_label_hits = {}
        _saved_rp = dict(_RIG_PATHS)
        _buf = io.StringIO()
        try:
            _RIG_PATHS["ts"] = 0.0; _RIG_PATHS["map"] = {}; _RIG_PATHS["by_prefix"] = {}
            globals().update(_patched)
            _FIX8_MOTHER_LOGGED.clear()
            with contextlib.redirect_stdout(_buf):
                for _ in range(n_sweeps or (ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD + 2)):
                    reap_orphan_gate_labels(0.0, _rs)
        finally:
            globals().update(_saved_g)
            _RIG_PATHS["ts"] = _saved_rp["ts"]; _RIG_PATHS["map"] = _saved_rp["map"]; _RIG_PATHS["by_prefix"] = _saved_rp["by_prefix"]
        _removed = [c for c in calls if c[:1] == ["bd"] and "label" in c and "remove" in c]
        return _removed, _rs.orphan_gate_label_hits, _buf.getvalue()
    _ms_held = '[{"id":"ga-mom.1","status":"open","labels":["gate:queued"]},{"id":"ga-mom.2","status":"open","labels":["gate:queued"]}]'
    _removed, _hits, _out = _ms_sweep(_ms_held)
    ok(_removed == [] and _hits == {},
       "ga-vdac4cj REGRESSION (fails on the previous HEAD, which cleared it on sweep %d): a mother whose child .1 holds an open marker keeps its gate:queued across %d sweeps, and no ledger entry builds up" % (ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD, ORPHAN_GATE_LABEL_CONFIRM_THRESHOLD + 2))
    ok(_out.count("FIX8 SKIP gate:queued on ga-mom") == 1,
       "ga-vdac4cj: a held mother is announced ONCE, not once per sweep (the log stays readable)")
    _removed, _hits, _out = _ms_sweep("[]")
    ok(len(_removed) == 1 and _removed[0][-2:] == ["gate:queued", "-q"],
       "ga-vdac4cj: the plain phantom (children read, there are none) is STILL cleared on the confirm threshold - the shield did not switch FIX 8 off")
    _removed, _hits, _out = _ms_sweep('[{"id":"ga-mom.3","status":"open","labels":["story:approved"]}]')
    ok(len(_removed) == 1,
       "ga-vdac4cj: a mother whose open child has NO marker is a phantom again -> cleared (the shield is not 'has children')")
    _removed, _hits, _out = _ms_sweep("", children_rc=1)
    ok(_removed == [] and _hits == {} and "children could not be read" in _out,
       "ga-vdac4cj: the children read FAILED (rc 1) -> nothing is cleared, no ledger entry, and the log says so (inert and loud)")
    _removed, _hits, _out = _ms_sweep("not json at all")
    ok(_removed == [] and _hits == {} and "children could not be read" in _out,
       "ga-vdac4cj: the children read printed something that is not JSON -> inert and loud, same as a failed read")
    _removed, _hits, _out = _ms_sweep("")
    ok(_removed == [] and "children could not be read" in _out,
       "ga-vdac4cj: blank output with rc 0 is NOT '[]': unreadable, never 'no children'")
    # FIX 8 scope guard: reap_orphan_gate_labels must NEVER touch story:*/assignee — the
    # ga-yzw06 trap this bug explicitly warns against (an over-eager fix that repositions
    # lifecycle state instead of just clearing the phantom label). Static source-inspection
    # mutation guard: if this invariant is ever violated by a future edit, this goes RED.
    _fix8_src = inspect.getsource(reap_orphan_gate_labels)
    ok('"story:' not in _fix8_src and "'story:" not in _fix8_src,
       "FIX 8 source never references a story:* label literal (label-only fix; painel's column derivation never reads gate:* labels, so there is nothing to 'restore')")
    ok("--assignee" not in _fix8_src and '"update"' not in _fix8_src,
       "FIX 8 source never reassigns/updates the bead (dead-assignee reset is orphan-sweep.sh's job, not this fix's — no double-handling)")
    ok('"label", "remove"' in _fix8_src,
       "sanity: the guard above isn't vacuous — FIX 8 does perform its OWN real mutation (label remove)")
    # FIX 9 — needs_rebase_verdict (permanent gate-status:needs-rebase park recovery,
    # ga-7b19e). Unlike FIX2/FIX7, this verdict NEVER returns "requeue" — needs-rebase
    # is reached only after the gate itself already confirmed a deterministic conflict
    # (dead author, or MAX_REBASE_ATTEMPTS exhausted), so a blind requeue would just
    # reproduce the identical conflict for nothing.
    NR = 15 * 60
    ok(needs_rebase_verdict(300, NR, True, True, False, "merged") == "skip:young",
       "GATE-FEEDBACK regression (ga-7b19e attempt 2 FAIL): a brand-new marker (age < threshold) never closes on sweep 1 even when branch_state is already MERGED — the age gate now runs before branch_state is ever consulted, mirroring FIX 4's own young-marker guard instead of letting a single sweep act on a signal that may not have replicated yet")
    ok(needs_rebase_verdict(600 * 60, NR, True, True, False, "unmerged") == "escalate",
       "GATE-FEEDBACK regression (ga-7b19e attempt 1 FAIL): source resolved+CLOSED but branch UNMERGED (stranded fix) must NEVER close — a closed source does not prove the work landed (mirrors FIX 4's orphan_marker_verdict recover-stranded guard, ga-w5agg/ga-d2jil class). The original FIX 9 draft closed here unconditionally; this is the falsifying case for that exact bug.")
    ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "merged") == "close:branch-landed",
       "source OPEN but branch MERGED → close (work landed some other way)")
    ok(needs_rebase_verdict(600 * 60, NR, True, True, False, "missing") == "close:branch-landed",
       "branch MISSING (abandoned) + source CLOSED → close (moot, corroborated) — mirrors FIX 4's orphan_marker_verdict: missing needs source_closed alongside it, merged doesn't")
    ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "missing") == "escalate",
       "GATE-FEEDBACK regression (ga-7b19e attempt 2 FAIL): branch MISSING but source still OPEN → does NOT close, falls through to escalate. 'missing' is absence of evidence — closing on it ALONE would reproduce the exact silent-stranding class (ga-w5agg/ga-d2jil) this fix exists to prevent; only 'merged' is positive-enough proof to close unaccompanied")
    ok(needs_rebase_verdict(60, NR, True, False, False, "unmerged") == "skip:young",
       "parked < threshold → skip:young (give a human time to react organically first)")
    ok(needs_rebase_verdict(600 * 60, NR, True, False, True, "unmerged") == "skip:parked-needs-human",
       "source needs-human → a different mechanism (needs-human-divergence-sweep) owns escalation")
    ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "unmerged") == "escalate",
       "the wa-juety case: old + source open + branch real & unmerged → escalate, NEVER requeue (would reproduce the identical gate-confirmed conflict)")
    ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "unknown") == "escalate",
       "branch state unknown (git/rig error) → escalate (the safe direction), NEVER auto-close blind")
    ok(needs_rebase_verdict(600 * 60, NR, False, False, False, "unmerged") == "escalate",
       "source unresolvable (query failed) but old → escalate rather than silently do nothing (fail toward visibility, not silence)")
    # ga-7b19e FALSIFYING TEST — the exact wa-juety scenario from the bug's acceptance
    # criteria: marker at gate-status:needs-rebase (open), branch on origin (real work,
    # unmerged), source bead ctx:ready/exec:auto/story:approved (open, no needs-human).
    # Before this fix NOTHING ever revisited this marker — it aged silently (measured:
    # wa-juety sat 5 days, the oldest of 9 sibling markers sat 10, before a human
    # happened to look). The bead must exit limbo via one of ga-7b19e's two sanctioned
    # outcomes — dispatchable again (deliberately NOT attempted, see FIX 9's constants
    # docstring for why that's unsafe) OR a visible alert carrying its age. This asserts
    # the escalate path fires for that exact shape — proving silence is no longer the
    # outcome. Without this fix, the deadlock stays intact — exactly what happened for
    # 5 real days.
    ok(needs_rebase_verdict(7 * 24 * 3600, NR, True, False, False, "unmerged") == "escalate",
       "ga-7b19e falsifying test: wa-juety-shaped scenario (5d parked, source open+approved, real unmerged branch on origin) → escalate, the bead exits limbo instead of staying silent")
    # ga-buqnjc — a dead-author genuine conflict now goes to a REPAIR BEAD for the dog pool instead of a mail
    # to the Mayor; FIX 9 must not re-mail the Mayor for the same marker while that bead is open.
    ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "unmerged", "open") == "skip:repair-in-flight",
       "ga-buqnjc: old marker + real unmerged branch + an OPEN repair bead → hold the Mayor escalation (a dog is already rebasing it)")
    for _rs in ("none", "stale", "unknown"):
        ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "unmerged", _rs) == "escalate",
           "ga-buqnjc: repair_state=%r never holds the escalation — only a READ, FRESH, open repair bead does (a doubtful read must not silence the Mayor)" % _rs)
    ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "unmerged") == "escalate",
       "ga-buqnjc: repair_state defaults to 'none' — every pre-existing caller keeps the old behaviour")
    ok(needs_rebase_verdict(600 * 60, NR, True, False, False, "merged", "open") == "close:branch-landed",
       "ga-buqnjc: a landed branch still closes its marker with a repair bead open — the hold only ever replaces the ESCALATE verdict")
    ok(needs_rebase_verdict(60, NR, True, False, False, "unmerged", "open") == "skip:young",
       "ga-buqnjc: young stays young")
    ok(needs_rebase_verdict(600 * 60, NR, True, False, True, "unmerged", "open") == "skip:parked-needs-human",
       "ga-buqnjc: needs-human keeps its own skip")
    import io, contextlib
    _CRS_NOW = 1_800_000_000.0
    def _crs_ts(ago_sec):
        return datetime.datetime.fromtimestamp(_CRS_NOW - ago_sec, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    def _crs_row(rid, marker, status="open", ago=600, created=None, branch="fix/ga-1-x", repo="/repo/a"):
        return {"id": rid, "status": status, "created_at": (_crs_ts(ago) if created is None else created),
                "labels": ["gate-conflict-repair", "conflict-repair-of:%s" % marker,
                           "conflict-repair-branch:%s" % branch, "conflict-repair-repo:%s" % repo]}
    _crs_calls = []
    def _crs_sh(stdout="", rc=0, dead=False):
        def _fake(args, timeout=20, stdin=None):
            _crs_calls.append(list(args))
            if dead:
                return None
            return subprocess.CompletedProcess(args=args, returncode=rc, stdout=stdout)
        return _fake
    _CRS_BR = "fix/ga-1-x"
    _CRS_MK = "m-nr1"
    _real_sh_crs = globals()["sh"]
    try:
        def _crs(rows=None, **kw):
            globals()["sh"] = _crs_sh(stdout=(json.dumps(rows) if rows is not None else kw.pop("stdout", "")), **kw)
            return conflict_repair_state(_CRS_MK, _CRS_NOW)
        ok(_crs([_crs_row("ga-rep1", _CRS_MK)]) == ("open", "ga-rep1"),
           "ga-buqnjc conflict_repair_state: a fresh open repair bead OF THE MARKER → ('open', id)")
        ok(any("list" in c and "gate-conflict-repair" in c for c in _crs_calls) and not any(c[0] == "bash" for c in _crs_calls),
           "ga-buqnjc conflict_repair_state: reads real bd (not the list cache) filtered on the gate-conflict-repair label")
        ok(_crs([_crs_row("ga-rep1", _CRS_MK, status="closed")]) == ("none", ""),
           "ga-buqnjc conflict_repair_state: a CLOSED repair bead holds nothing → 'none'")
        ok(_crs([_crs_row("ga-rep2", "m-other", branch="fix/other")]) == ("none", ""),
           "ga-buqnjc conflict_repair_state: another marker's (and branch's) open repair bead holds nothing → 'none'")
        # THE gate-fix 1 class (identity collapse): the SAME branch name under another repo's marker is not "a dog is on it" here.
        ok(_crs([_crs_row("ga-repWA", "m-wa-marker", branch=_CRS_BR, repo="/repo/b")]) == ("none", ""),
           "ga-buqnjc conflict_repair_state: SAME branch NAME but another repo's marker → 'none' (a bead found by branch name alone would read 'open' and silence the Mayor)")
        ok(_crs([_crs_row("ga-repWA", "m-wa-marker", branch=_CRS_BR, repo="/repo/b"), _crs_row("ga-rep1", _CRS_MK)]) == ("open", "ga-rep1"),
           "ga-buqnjc conflict_repair_state: the other repo's bead beside our own → OUR bead decides ('open', ours)")
        ok(_crs([_crs_row("ga-rep1", _CRS_MK, branch="fix/x", repo="/repo/a")]) == ("open", "ga-rep1"),
           "ga-buqnjc conflict_repair_state: a bead the dispatcher linked to this marker holds it (the 'existing' case: one bead, several markers)")
        ok(_crs([]) == ("none", ""), "ga-buqnjc conflict_repair_state: a read that found no repair bead at all → 'none'")
        ok(_crs([_crs_row("ga-rep1", _CRS_MK, ago=(NEEDS_REBASE_REPAIR_GRACE_MINUTES + 1) * 60)]) == ("stale", "ga-rep1"),
           "ga-buqnjc conflict_repair_state: open but past the grace → 'stale' (the dog is stuck; FIX 9 escalates again)")
        ok(_crs([_crs_row("ga-old", _CRS_MK, ago=(NEEDS_REBASE_REPAIR_GRACE_MINUTES + 60) * 60), _crs_row("ga-new", _CRS_MK, ago=300)]) == ("open", "ga-new"),
           "ga-buqnjc conflict_repair_state: a stale bead plus a fresh one → the FRESH one decides ('open')")
        ok(_crs(rc=1, stdout="") == ("unknown", "") and _crs(dead=True) == ("unknown", ""),
           "ga-buqnjc conflict_repair_state: bd failed / sh() returned None → 'unknown' (error != empty)")
        ok(_crs(stdout="not json")[0] == "unknown" and _crs(stdout='{"error":"database is locked"}')[0] == "unknown" and _crs(stdout="")[0] == "unknown",
           "ga-buqnjc conflict_repair_state: non-JSON / error envelope / empty output → 'unknown', never read as 'none'")
        ok(_crs([_crs_row("ga-rep1", _CRS_MK, created="garbage")])[0] == "unknown",
           "ga-buqnjc conflict_repair_state: an open bead whose age cannot be parsed cannot be bounded → 'unknown'")
        _nostat = _crs_row("ga-rep1", _CRS_MK)
        del _nostat["status"]
        ok(_crs([_nostat]) == ("unknown", "ga-rep1") and _crs([dict(_nostat, status=None)])[0] == "unknown" and _crs([dict(_nostat, status="")])[0] == "unknown",
           "ga-buqnjc conflict_repair_state: this marker's bead with NO readable status (absent / null / empty) is neither open nor closed → 'unknown', never 'open' (a missing status must not silence the Mayor)")
        ok(_crs([_crs_row("ga-rep2", "m-other", status="closed"), "junk"])[0] == "unknown",
           "ga-buqnjc conflict_repair_state: a row that is not an object cannot be ruled out → 'unknown'")
        ok(_crs([dict(_crs_row("ga-rep2", "m-other"), status=None)]) == ("none", ""),
           "ga-buqnjc conflict_repair_state: ANOTHER marker's bead with no status is not ours → still 'none' (status only matters for the row that would hold us)")
        _crs_calls.clear()
        globals()["sh"] = _crs_sh()
        ok(conflict_repair_state("", _CRS_NOW) == ("none", "") and not _crs_calls,
           "ga-buqnjc conflict_repair_state: no marker id → 'none' without touching bd")
    finally:
        globals()["sh"] = _real_sh_crs
    # the WIRING: drive recover_needs_rebase_markers itself, every collaborator stubbed, and count the mails
    def _nr_patch(**kw):
        saved = {k: globals()[k] for k in kw}
        globals().update(kw)
        return lambda: globals().update(saved)
    def _nr_run(repair, age_sec=600 * 60, branch_state="unmerged", dry=False):
        mails, notes, reads = [], [], []
        mk = {"id": "m-nr1", "created_at": _crs_ts(age_sec), "metadata": {},
              "labels": ["type:quality-gate-marker", "gate-status:needs-rebase", "branch:%s" % _CRS_BR,
                         "source-bead:ga-1", "bead-rig:gastown"]}
        def _crs_stub(marker_id, now):
            reads.append(marker_id)
            return repair
        restore = _nr_patch(
            GRW_ENABLED=True, GRW_DRY_RUN=dry, GRW_RECOVER_NEEDS_REBASE_ENABLED=True,
            _open_needs_rebase_markers=lambda: [mk],
            _gate_status_age_sec=lambda bead_id, m, cur_status, now: age_sec,
            _source_bead_state=lambda bead, rig="": (True, False, False),
            _branch_merged_state=lambda branch, rig="": branch_state,
            conflict_repair_state=_crs_stub,
            _mail_stuck_needs_rebase_marker=lambda *a, **k: mails.append((a, k)),
            notify=lambda msg, prio: notes.append((msg, prio)),
            _grw_ledger=lambda *a, **k: None,
            _recovery_ledger=lambda *a, **k: None)
        buf = io.StringIO()
        try:
            with contextlib.redirect_stdout(buf):
                recover_needs_rebase_markers(_CRS_NOW, RecoveryState())
        finally:
            restore()
        return mails, notes, reads, buf.getvalue()
    _m, _n, _r, _out = _nr_run(("open", "ga-rep1"))
    ok(not _m and not _n and "ga-rep1" in _out and "Mayor escalation held" in _out,
       "ga-buqnjc WIRING: an open repair bead → NO Mayor mail and NO notify from FIX 9, and the log names the repair bead (out=%r)" % _out)
    ok(_r == ["m-nr1"] and _r != [_CRS_BR],
       "ga-buqnjc WIRING: FIX 9 looks the repair bead up by the MARKER id (m-nr1), not by the branch name %r — a branch name recurs across repos (reads=%r)" % (_CRS_BR, _r))
    _m, _n, _r, _out = _nr_run(("none", ""))
    ok(len(_m) == 1 and len(_n) == 1 and _m[0][0][-1] == "" if _m and _m[0][0] else False,
       "ga-buqnjc WIRING: no repair bead → FIX 9 escalates exactly as before (one mail, one notify, no repair note)")
    _m, _n, _r, _out = _nr_run(("stale", "ga-rep1"))
    ok(len(_m) == 1 and len(_n) == 1 and "ga-rep1" in (_m[0][0][-1] if _m and _m[0][0] else ""),
       "ga-buqnjc WIRING: a STALE repair bead → FIX 9 escalates and the mail says a dog was already tried (bead id in the note)")
    _m, _n, _r, _out = _nr_run(("unknown", ""))
    ok(len(_m) == 1 and len(_n) == 1,
       "ga-buqnjc WIRING: unreadable repair beads → FIX 9 escalates (fails toward visibility, never toward silence)")
    _m, _n, _r, _out = _nr_run(("open", "ga-rep1"), age_sec=60)
    ok(not _m and not _r,
       "ga-buqnjc WIRING: a young marker never reaches the repair-bead read (no bd call spent before the age gate says go)")
    _m, _n, _r, _out = _nr_run(("open", "ga-rep1"), branch_state="merged", dry=True)   # dry: the close path must not touch a real bd from a selftest
    ok(not _m and not _r,
       "ga-buqnjc WIRING: a landed branch takes the close path — the repair-bead read is not even made")
    _nr_src = inspect.getsource(needs_rebase_verdict)
    ok('"requeue"' not in _nr_src,
       "needs_rebase_verdict source never returns 'requeue' — the entire point of FIX 9 (a blind requeue would reproduce a gate-confirmed deterministic conflict, unlike FIX2's transient error)")
    _nr_action_src = inspect.getsource(recover_needs_rebase_markers)
    ok("push" not in _nr_action_src and "--force" not in _nr_action_src,
       "FIX 9 action never pushes/force-pushes the branch — branch deletion/rebuild stays a human/Mayor decision (never autonomous), matching the dead-author re-anchor doctrine")
    print("gate-recovery-watchdog FIX2+FIX3+FIX4+FIX5+FIX6+FIX7+FIX8+FIX9 selftest: PASS=%d FAIL=%d" % (p, f))
    return 0 if f == 0 else 1


if __name__ == "__main__":
    if "--selftest" in _sys.argv:
        _sys.exit(_selftest())
    main()
