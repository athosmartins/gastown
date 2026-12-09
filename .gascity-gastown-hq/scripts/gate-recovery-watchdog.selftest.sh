#!/usr/bin/env bash
# gate-recovery-watchdog.selftest.sh — Regression harness for the gate watchdog's
# orphaned-queued-marker detector (gt-mqkwj; proof rebuilt on the dispatcher's
# PUBLISHED queue order in ga-dtecvq).
#
# The detector closes a blind spot the other checks miss: a gate-status:queued
# marker whose gate_run was DROPPED during a dispatcher outage never reaches the
# dispatcher's input again — its source bead stays in_progress and the reconciler
# re-spawns a worker ~6x onto finished work. It is invisible to recent_timeouts
# (no TIMEOUT), stuck_dispatching (not 'dispatching'), and headofline_stall (the
# queue drains for OTHER branches).
#
# These scenarios drive the PURE core _orphan_verdict() (and _iso_epoch()) against
# synthetic published-order fixtures — no live Dolt, no live log, no gc/bd. The key
# risk the harness pins down is the FALSE-POSITIVE surface: since ga-q8tj7p the order
# is priority > feature > age, so a P3 marker that waits behind a stream of P0s is
# working as designed and must stay silent however old it is (Scenario 2). Only a
# marker ABSENT from the dispatcher's published order for K consecutive sweeps is an
# orphan (Scenario 1), and every input the published file cannot establish is
# "cannot prove", never "orphan" (Scenarios 3, 6, 8). The composition — the real
# publisher, the dispatcher's real select block and the real reader — is pinned in
# gate-recovery-watchdog.orphan-proof-order.selftest.sh.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WD="${WD_OVERRIDE:-$SCRIPT_DIR/gate-recovery-watchdog.py}"   # WD_OVERRIDE=<other copy>: prove the selftest fails on older code

/usr/bin/python3 - "$WD" <<'PY'
import sys, importlib.util, datetime, time, tempfile, os, io, contextlib

wd_path = sys.argv[1]
spec = importlib.util.spec_from_file_location("gate_recovery_watchdog", wd_path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)   # top-level only defines; main() is guarded by __main__

PASS = 0
FAIL = 0
def ok(msg):
    global PASS; PASS += 1; print("  ok: %s" % msg)
def bad(msg):
    global FAIL; FAIL += 1; print("  BAD: %s" % msg)

NOW = 1_000_000.0   # fixed synthetic "now" (epoch seconds)
MIN_AGE = m.ORPHAN_MIN_AGE_SEC
FRESH = m.ORPHAN_DRAIN_FRESH_SEC
MARGIN = m.ORPHAN_ORDER_MARGIN_SEC
K = m.ORPHAN_ORDER_SWEEPS
GAP = 180           # the dispatcher's sweep cadence (~3min)

# ── shared fixtures for the ga-dtecvq (published-order) proof ─────────────────────────────────────────────
def mk(mid, branch, age_sec, labels=()):
    """queued-marker row (id, branch, created, labels): created `age_sec` ago."""
    return (mid, branch, NOW - age_sec, tuple(labels))

def sweep(ago, order=(), aside=()):
    """one published sweep `ago` seconds back, in the file's real shape, parsed by the real validator."""
    s = m._published_sweep({"at": NOW - ago, "order": [{"id": i, "class": "P0/feature"} for i in order],
                            "set_aside": list(aside)})
    assert s is not None
    return s

def last(n, order=(), aside=(), newest_ago=60):
    """the last n consecutive sweeps (oldest first), GAP apart, the newest `newest_ago` ago, each ordering `order`
    and setting aside `aside`."""
    return [sweep(newest_ago + GAP * (n - 1 - i), order, aside) for i in range(n)]

def verdict(markers, pubs, why="", queued_for=None, watching_for=86400):
    """`queued_for`: how long the WATCHDOG has seen every marker queued without a break (default: since it was created,
    long before any window); `watching_for`: how long its polls have been unbroken (default: a day)."""
    since = dict((r[0], r[2] if queued_for is None else NOW - queued_for) for r in markers)
    return m._orphan_verdict(markers, pubs, why, NOW, since, NOW - watching_for)

# ── Scenario 1: a TRUE orphan is detected (old, watched queued all along, in NONE of the last K published sweeps) ──
print("Scenario 1: genuine orphan detected (queued and watched since before the window, absent from the last %d published sweeps)" % K)
head_age = 2 * 3600
markers = [mk("ga-wisp-orphan", "crew/wa/wa-uzai", head_age), mk("ga-wisp-seen", "crew/wa/wa-seen", head_age - 600)]
orphan, reason, detail = verdict(markers, last(K, order=["ga-wisp-seen", "ga-wisp-p0a", "ga-wisp-p0b"]))
if (orphan == ("ga-wisp-orphan", "crew/wa/wa-uzai", head_age) and reason == "orphan"
        and "absent from the dispatcher's published queue order" in detail and ("last %d sweeps" % K) in detail
        and "never saw it" in detail):
    ok("flagged as (id, branch, age) with evidence naming the window: %s" % detail[:90])
else:
    bad("expected the orphan with evidence, got %r %r %r" % (orphan, reason, detail))

# ── Scenario 2: NO false fire on a marker that WAITS in the order, however old and however low its priority ──
print("Scenario 2: a P3 marker waiting behind a stream of P0s is IN the published order → silent (the ga-q8tj7p shape)")
p3_age = 30 * 86400
p0s = ["ga-p0-%d" % i for i in range(5)]
orphan, reason, detail = verdict([mk("ga-wisp-p3", "crew/wa/wa-p3", p3_age)], last(K, order=p0s + ["ga-wisp-p3"]))
if orphan is None and reason == "no-orphan" and reason not in m._ORPHAN_NOTES:
    ok("a 30-day-old P3 at the back of every published order is not an orphan, and nothing is noted either")
else:
    bad("REGRESSION: a waiting P3 was treated as %r %r" % (orphan, reason))
# present in ONE of the K sweeps is enough: the proof needs absence from ALL of them
for where, pubs in (("oldest", [sweep(60 + 2 * GAP, ["ga-wisp-p3"])] + last(K - 1, p0s)),
                    ("newest", last(K - 1, p0s, newest_ago=60 + GAP) + [sweep(60, ["ga-wisp-p3"])])):
    orphan, reason, _d = verdict([mk("ga-wisp-p3", "crew/wa/wa-p3", p3_age)], pubs)
    if orphan is None:
        ok("seen in only the %s of the %d sweeps → not an orphan (absent from ALL is the bar)" % (where, K))
    else:
        bad("expected None (seen in the %s sweep), got %r" % (where, orphan))

# ── Scenario 3: dispatcher not publishing (stale newest publication) → cannot prove ──────────
print("Scenario 3: the newest publication is older than %dmin → 'stale', never an orphan" % (FRESH // 60))
orphan, reason, detail = verdict([mk("ga-wisp-orphan", "crew/wa/wa-uzai", 2 * 3600)], last(K, order=["ga-x"], newest_ago=FRESH + 600))
if orphan is None and reason == "stale" and reason in m._ORPHAN_NOTES:
    ok("a stale file describes a dispatcher that is not running or not publishing — said ('stale'), not guessed")
else:
    bad("expected (None, 'stale'), got %r %r" % (orphan, reason))

# ── Scenario 4: a marker the dispatcher SET ASIDE (retry cooldown) was seen → not an orphan ──
print("Scenario 4: set aside (retry cooldown) in every sweep → seen, not an orphan")
orphan, reason, _d = verdict([mk("ga-wisp-cool", "crew/wa/wa-cool", 3 * 3600)], last(K, order=["ga-x"], aside=["ga-wisp-cool"]))
if orphan is None and reason == "no-orphan":
    ok("set_aside counts as seen: the dispatcher read it and excluded it on purpose")
else:
    bad("expected (None, 'no-orphan'), got %r %r" % (orphan, reason))

# ── Scenario 5: young / re-queued / unwatched markers are never proven invisible ──────────────────────────
# bd's updated_at is NOT evidence of a re-queue: `bd label add/remove` — what the dispatcher and the watchdog use to move a
# marker between gate-status:* — never bumps it (ga-bt12x0). So "queued continuously since before the window" is the
# WATCHDOG's own observation (its polls of the queued list), handed to the verdict as `since` / `watch0`.
print("Scenario 5: young marker, a marker first seen queued INSIDE the window, a watch that began inside it → no verdict")
orphan, reason, _d = verdict([mk("ga-wisp-young", "crew/wa/wa-young", MIN_AGE - 60)], last(K, order=["ga-x"]))
if orphan is None and reason == "no-candidate":
    ok("a marker younger than ORPHAN_MIN_AGE_SEC is not even a candidate")
else:
    bad("expected (None, 'no-candidate'), got %r %r" % (orphan, reason))
window_start = 60 + GAP * (K - 1)             # seconds before NOW that the oldest sweep of last(K) was published
edge = window_start + MARGIN                   # watched at least this long (margin included) = was queued before the window began
pubs = last(K, order=["ga-x"])
rq = [mk("ga-wisp-rq", "crew/wa/wa-rq", 5 * 3600)]
o_in, r_in, _ = verdict(rq, pubs, queued_for=edge, watching_for=edge)
o_out, r_out, _ = verdict(rq, pubs, queued_for=edge - 1)
if o_in is not None and o_out is None and r_out == "no-orphan" and r_out not in m._ORPHAN_NOTES:
    ok("queued (as the watchdog saw it) since before the window → orphan; first seen 1s later → silent: it may have been re-queued, so it was never in a position to be seen")
else:
    bad("boundary: continuous=%r first-seen-1s-later=%r %r" % (o_in, o_out, r_out))
o_w, r_w, d_w = verdict(rq, pubs, watching_for=edge - 1)
o_w2, r_w2, _d = verdict(rq, pubs, watching_for=edge)
if o_w is None and r_w == "unwatched" and r_w in m._ORPHAN_NOTES and "watch" in d_w and o_w2 is not None:
    ok("the watchdog's polls began 1s inside the window (a restart) → 'unwatched', said; 1s earlier → judged")
else:
    bad("watch boundary: %r %r %r / %r" % (o_w, r_w, d_w, o_w2))
o_unk, r_unk, _d = m._orphan_verdict(rq, pubs, "", NOW, {}, NOW - 86400)
if o_unk is None and r_unk == "no-orphan":
    ok("a marker the tracker has no first sighting for is not judged (the inert answer, never an orphan)")
else:
    bad("expected (None, 'no-orphan') for an untracked marker, got %r %r" % (o_unk, r_unk))

# ── Scenario 5b: the continuity is the watchdog's own, kept across polls — through the REAL _queued_markers_read ──
# The failure this pins (ga-dtecvq.2 gate round 1): a marker re-queued by a LABEL write (parked -> queued) keeps its old
# bd updated_at, so a proof read from updated_at called a healthy, just-re-queued marker an orphan. Every row below
# carries the updated_at bd really leaves behind (the creation time, frozen), and the re-queue is a poll that did not
# list the marker.
print("Scenario 5b: continuity across polls — a label-only re-queue (updated_at frozen) is silent; an unbroken watch is judged")
# bd's answer for `bd list ... --json`, as sh() returns it
def _fake_sh_rows(rows):
    class _R:
        def __init__(self):
            self.returncode = 0
            self.stdout = m.json.dumps(rows)
    def _inner(args, timeout=25, stdin=None):
        return _R()
    return _inner

class _Clock(object):
    """stands in for the `time` module inside one watchdog copy: time() is the poll's instant, the rest is the real module."""
    def __init__(self, t): self.t = t
    def time(self): return self.t
    def __getattr__(self, k): return getattr(time, k)

class Watch(object):
    """A watchdog process that has just started (a fresh copy of the module: no polling state carries over)."""
    def __init__(self):
        self.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.m)
    def poll(self, ago, rows, pubs=None):
        """One poll `ago` seconds before NOW. bd lists `rows` (None: bd fails); the order file holds `pubs` (None: no file yet)."""
        w = self.m
        w.time = _Clock(NOW - ago)
        w.sh = _fake_sh_rows(rows) if rows is not None else (lambda args, timeout=25, stdin=None: None)
        w._read_published_orders = lambda path=None: (pubs, "") if pubs is not None else (None, "no queue-order file")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            res = w.orphaned_queued_marker()
        return res, buf.getvalue()

def iso(t): return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))

def bd_row(mid, br, age):
    """a queued marker as bd prints it: updated_at is still the creation time — a label write never moves it."""
    return {"id": mid, "status": "open", "labels": ["type:quality-gate-marker", "gate-status:queued", "branch:" + br],
            "created_at": iso(NOW - age), "updated_at": iso(NOW - age)}

QUIET = (None, None, 0)
head = bd_row("ga-wisp-rq", "crew/wa/wa-rq", 5 * 3600)
pubs = last(K, order=["ga-x"])                  # the window is NOW-420 .. NOW-60; the marker is in none of its sweeps

w = Watch()
for ago, rows in ((600, [head]), (480, []), (360, [head]), (240, [head]), (120, [head])):
    w.poll(ago, rows)
res, out = w.poll(0, [head], pubs)
if res == QUIET and "orphan" not in out and "unwatched" not in out:
    ok("re-queued by a label write inside the window (absent from one poll, updated_at frozen) → silent: no orphan, no note")
else:
    bad("REGRESSION: a healthy re-queued marker was judged: %r, output %r" % (res, out))

w = Watch()
for ago in (600, 480, 360, 240, 120):
    w.poll(ago, [head])
res, out = w.poll(0, [head], pubs)
if res[0] == "ga-wisp-rq" and res[1] == "crew/wa/wa-rq" and "queued and watched since" in w.m._ORPHAN_EVIDENCE.get("ga-wisp-rq", ""):
    ok("queued at every poll since before the window, absent from all its sweeps → orphan, and the evidence says it was WATCHED (not 'untouched')")
else:
    bad("an unbroken watch was not judged: %r %r" % (res, w.m._ORPHAN_EVIDENCE))

w = Watch()
aging = bd_row("ga-wisp-aging", "crew/wa/wa-aging", MIN_AGE + 100)          # reaches ORPHAN_MIN_AGE_SEC only 100s before the last poll
for ago in (600, 480, 360, 240, 120):
    w.poll(ago, [aging])                                                    # not a candidate yet, and no order file: still being watched
res, out = w.poll(0, [aging], pubs)
if res[0] == "ga-wisp-aging":
    ok("the watch does not wait for a marker to be old enough or for a proof to be possible: it is kept at every poll")
else:
    bad("a marker watched since before it was a candidate was not judged: %r %r" % (res, out))

w = Watch()
w.poll(600, [head]); w.poll(480, None)
for ago in (360, 240, 120):
    w.poll(ago, [head])
res, out = w.poll(0, [head], pubs)
if res == QUIET and "orphan-proof unavailable (unwatched)" in out:
    ok("bd failing for one poll breaks the watch: nothing is proven about a queue that was not read — 'unwatched', said, never an orphan")
else:
    bad("an unreadable poll did not reset the watch: %r %r" % (res, out))

w = Watch()
w.poll(900, [head])
res, out = w.poll(0, [head], pubs)
if res == QUIET and "orphan-proof unavailable (unwatched)" in out:
    ok("15 minutes without a poll (the loop was stuck or crashed) → the marker could have left the queue and come back unseen: 'unwatched'")
else:
    bad("a long gap between polls kept the watch: %r %r" % (res, out))
w = Watch()
for ago in (600, 360, 120):
    w.poll(ago, [head])
res, out = w.poll(0, [head], pubs)
if res[0] == "ga-wisp-rq":
    ok("...but a poll or two skipped (one slow loop) does not break it")
else:
    bad("a skipped poll broke the watch: %r %r" % (res, out))

w = Watch()
w.poll(120, [head])
res, out = w.poll(0, [head], pubs)
if res == QUIET and "orphan-proof unavailable (unwatched)" in out:
    ok("a watchdog that just (re)started has not watched the window: 'unwatched', said — not silence, which would read as 'no orphan'")
else:
    bad("a freshly started watchdog judged a marker: %r %r" % (res, out))

older = bd_row("ga-wisp-older", "crew/wa/wa-older", 6 * 3600)
w = Watch()
for ago, rows in ((600, [older, head]), (480, [head]), (360, [older, head]), (240, [older, head]), (120, [older, head])):
    w.poll(ago, rows)
res, out = w.poll(0, [older, head], pubs)
if res[0] == "ga-wisp-rq" and "more queued marker" not in w.m._ORPHAN_EVIDENCE.get("ga-wisp-rq", ""):
    ok("the watch is per marker: the one re-queued is silent, the one watched all along (and younger) is the verdict")
else:
    bad("a re-queued marker was reported with the unbroken one: %r %r" % (res, w.m._ORPHAN_EVIDENCE))

# ── Scenario 6: the published order cannot be established → cannot prove, never orphan ──────
print("Scenario 6: unreadable / short / untrustworthy publications → 'cannot prove', never 'orphan'")
old = [mk("ga-wisp-orphan", "crew/wa/wa-uzai", 2 * 3600)]
orphan, reason, detail = verdict(old, None, "no queue-order file at /x — the dispatcher has not published one")
if orphan is None and reason == "order-unreadable" and "no queue-order file" in detail and reason in m._ORPHAN_NOTES:
    ok("order unreadable → (None, 'order-unreadable') carrying the reason — a missing file is not 'no marker was seen'")
else:
    bad("expected (None, 'order-unreadable'), got %r %r %r" % (orphan, reason, detail))
orphan, reason, _d = verdict(old, last(K - 1, order=["ga-x"]))
if orphan is None and reason == "short-history" and reason in m._ORPHAN_NOTES:
    ok("%d publication(s) < %d consecutive sweeps → 'short-history' (right after a deploy)" % (K - 1, K))
else:
    bad("expected (None, 'short-history'), got %r %r" % (orphan, reason))
back = [sweep(60, ["ga-x"])] + [sweep(60 + GAP * i, ["ga-x"]) for i in range(1, K)]   # newest-first = time runs backwards
o2, r2, _d2 = verdict(old, back)
fut = last(K, order=["ga-x"], newest_ago=-(MARGIN + 600))                              # newest publication in the FUTURE
o3, r3, _d3 = verdict(old, fut)
if o2 is None and r2 == "clock" and o3 is None and r3 == "clock" and r2 in m._ORPHAN_NOTES:
    ok("publication times that run backwards, or sit in the future → 'clock', not a verdict")
else:
    bad("expected (None, 'clock') twice, got %r %r / %r %r" % (o2, r2, o3, r3))
for bad_pub in ({"at": "x", "order": [], "set_aside": []}, {"at": float("nan"), "order": [], "set_aside": []},
                {"at": NOW, "order": [{"class": "P0"}], "set_aside": []}, {"at": NOW, "order": [], "set_aside": [7]},
                {"at": True, "order": [], "set_aside": []}, "not-an-object"):
    if m._published_sweep(bad_pub) is not None:
        bad("a malformed publication was accepted: %r" % (bad_pub,))
        break
else:
    ok("malformed publications (bad time, NaN, id-less order entry, non-string set_aside, bool time, non-object) are rejected")

# ── Scenario 7: _iso_epoch parses UTC and compares across the tz boundary ─────
print("Scenario 7: _iso_epoch — UTC marker time compares correctly with local log epoch")
e = m._iso_epoch("2026-06-12T23:00:37Z")
if e is None:
    bad("_iso_epoch returned None for a valid UTC stamp")
else:
    # same instant via datetime → epoch
    want = datetime.datetime(2026, 6, 12, 23, 0, 37, tzinfo=datetime.timezone.utc).timestamp()
    if abs(e - want) < 1e-6:
        ok("UTC 'Z' stamp → correct absolute epoch (%.0f)" % e)
    else:
        bad("epoch mismatch: got %r want %r" % (e, want))
if m._iso_epoch("garbage") is None and m._iso_epoch(None) is None:
    ok("malformed/empty created_at → None (fail-safe)")
else:
    bad("expected None for malformed/empty created_at")

# ── Scenario 8: REPLAY the live 2026-06-12 incident shape → must stay SILENT ──
print("Scenario 8: live-incident replay — 12 queued markers, dispatcher wedged on its current run (publication stale)")
# Real shape: the dispatcher recovered, published ONE sweep, then wedged on the current run. Its newest publication is
# ~33min stale: nothing the file says about the 12 queued markers is current. None of the backlog may be flagged.
markers = [mk("ga-wisp-v3z4z", "fix/ga-v3z4z-pilot-neverstarted-recovery", 3 * 3600)]
markers += [mk("ga-wisp-b%d" % i, "crew/wa/wa-b%d" % i, 2 * 3600 + i * 120) for i in range(11)]
orphan, reason, _d = verdict(markers, [sweep(33 * 60, ["ga-wisp-v3z4z"])])
if orphan is None and reason == "short-history":
    ok("one stale publication → no verdict for any of the 12 (the literal AC would have flagged all of them)")
else:
    bad("REGRESSION: live-incident backlog flagged: %r %r" % (orphan, reason))
orphan, reason, _d = verdict(markers, last(K, order=["ga-wisp-v3z4z"], newest_ago=33 * 60))
if orphan is None and reason == "stale":
    ok("even a full window of publications is not trusted once the newest is 33min old")
else:
    bad("REGRESSION: wedged dispatcher's backlog flagged: %r %r" % (orphan, reason))

# ── Scenario 9: only the markers the dispatcher never saw are reported ───────────────────────
print("Scenario 9: a sunk (rebase-fail) marker and the markers behind it are IN the order → silent; invisible ones are reported oldest-first")
# A rebase-fail marker sits at the BACK of the dispatcher's order (class rebase-fail) — it is still in the published
# order, so it is not an orphan whatever its labels say. Two markers the dispatcher never saw ARE reported: the oldest
# as the verdict, the other counted in the evidence.
markers = [
    mk("ga-wisp-sunk", "crew/wa/wa-sunk", 9 * 3600, labels=["gate:exiled-tier5:2"]),
    mk("ga-wisp-mid", "crew/wa/wa-mid", 6 * 3600),
    mk("ga-wisp-lost1", "crew/wa/wa-lost1", 5 * 3600),
    mk("ga-wisp-lost2", "crew/wa/wa-lost2", 4 * 3600),
]
orphan, reason, detail = verdict(markers, last(K, order=["ga-wisp-mid", "ga-wisp-sunk"]))
if orphan is not None and orphan[0] == "ga-wisp-lost1" and "1 more queued marker(s) are invisible" in detail:
    ok("the sunk marker and the one behind it are silent; the two unseen ones are reported (oldest first, the other counted)")
else:
    bad("expected ga-wisp-lost1 with '1 more', got %r %r" % (orphan, detail))

# ── Scenario 9b: _queued_markers_read() excludes a closed marker with a stale label ──
# (ga-huke4: a marker closed via the ad-hoc withdrawal path — e.g. "WITHDRAWN as
# duplicate" — often keeps its gate-status:queued label; --all (needed to reveal
# the gate-marker type at all) must not let that stale label make a dead marker
# look like a live one to the orphan proof.)
print("Scenario 9b: _queued_markers_read() filters out a closed marker with a stale gate-status:queued label")
_real_sh_qm = m.sh
m.sh = _fake_sh_rows([
    {"id": "ga-wisp-open", "status": "open",
     "labels": ["type:quality-gate-marker", "gate-status:queued", "branch:crew/wa/wa-open"],
     "created_at": "2026-07-16T00:00:00Z", "updated_at": "2026-07-16T01:30:00Z"},
    {"id": "ga-wisp-withdrawn", "status": "closed",
     "labels": ["type:quality-gate-marker", "gate-status:queued", "branch:crew/wa/wa-withdrawn"],
     "created_at": "2026-06-30T00:48:57Z"},
])
qm = m._queued_markers_read()
qm_ids = [q[0] for q in qm]
m.sh = _real_sh_qm
if qm_ids == ["ga-wisp-open"]:
    ok("closed marker excluded even though it still carries the gate-status:queued label")
else:
    bad("expected only ['ga-wisp-open'], got %r — closed/withdrawn marker leaked through" % (qm_ids,))
# The labels ride along. updated_at does NOT (ga-dtecvq.2): bd never moves it on a label write, so a proof that read it would
# call a re-queued marker "untouched" — the row stays a 4-tuple and the continuity the proof needs is the watchdog's own.
if (qm and len(qm[0]) == 4 and "gate-status:queued" in qm[0][3] and "branch:crew/wa/wa-open" in qm[0][3]
        and qm[0][2] == m._iso_epoch("2026-07-16T00:00:00Z")):
    ok("_queued_markers_read() returns (id, branch, created, labels) with the marker's real labels — and nothing of updated_at")
else:
    bad("expected a 4-tuple (id, branch, created, labels), got %r" % (qm,))

# ── Drift guard: the live script actually wires the detector in ──────────────
print("Scenario 10: drift-guard — detector defined and wired into main()")
src = open(wd_path).read()
for needle, desc in [
    ("def orphaned_queued_marker(", "public orphaned_queued_marker() is defined"),
    ("def _orphan_verdict(", "pure _orphan_verdict() is defined"),
    ("def _read_published_orders(", "the published-order reader is defined"),
    ("def _orphan_track(", "the watchdog's own continuity tracker is defined"),
    ("_orphan_track(rows, now)", "orphaned_queued_marker() tracks EVERY poll's queue, before any early return"),
    ("def _iso_epoch(", "_iso_epoch() helper is defined"),
    ("orphan_id, orphan_branch, orphan_age = orphaned_queued_marker()", "main() calls the detector each loop"),
    ('"gate-orphan", orphan_branch', "gate-orphan repair is dispatched"),  # ga: needle updated to the governed_spawn refactor (was stale kind="gate-orphan")
    ("ORPHAN_DRAIN_FRESH_SEC", "drain-freshness guard constant present"),
    # direct self-heal (the two manual toils) — defined + wired into main()
    ("def hung_run_verdict(", "FIX1 pure reap decision is defined"),
    ("def reap_hung_runs(", "FIX1 reap_hung_runs() driver is defined"),
    ("def error_requeue_verdict(", "FIX2 pure requeue decision is defined"),
    ("def requeue_error_markers(", "FIX2 requeue_error_markers() driver is defined"),
    ("reap_hung_runs(sessions, now, rstate, open_running_runs)", "main() reaps hung reviewers each loop"),  # ga-dr1g9: needle updated for ga-7e7a's open_running_runs dedup param (was stale 3-arg form)
    ("requeue_error_markers(now, rstate)", "main() requeues stuck error markers each loop"),
    ("def set_gate_status_py(", "canonical gate-status transition helper is defined"),
    # ga-m1o5: Pilot-silence sleep/wake grace (ports daemon-presence-watchdog.sh's DPW_WAKE_GRACE)
    ("def secs_since_avail(", "secs_since_avail() boottime/waketime helper is defined"),
    ("def pilot_stall_verdict(", "pure pilot_stall_verdict() decision is defined"),
    ("GRW_WAKE_GRACE", "GRW_WAKE_GRACE opt-out constant is present"),
    ("pilot_stall_verdict(now - mtime, secs_since_avail(now), PILOT_STALL_SEC, GRW_WAKE_GRACE)",
     "pilot_jammed() actually wires the grace-aware verdict in (not just defined-but-unused)"),
    # FIX9 (ga-7b19e): needs-rebase silent-park recovery — defined + wired into main()
    ("def needs_rebase_verdict(", "FIX9 pure needs-rebase decision is defined"),
    ("def recover_needs_rebase_markers(", "FIX9 recover_needs_rebase_markers() driver is defined"),
    ("recover_needs_rebase_markers(now, rstate)", "main() recovers/escalates needs-rebase markers each loop"),
]:
    if needle in src:
        ok(desc)
    else:
        bad("MISSING: %s (needle %r)" % (desc, needle))

# The proof must not lean on bd's modification time again: a label write (how a marker is re-queued) never moves it. Comment
# lines are stripped — the WHY lives there — so only code and docstrings are searched.
import inspect
for fn in ("_queued_markers_read", "_orphan_candidates", "_orphan_verdict", "_orphan_track", "orphaned_queued_marker"):
    body = "\n".join(l for l in inspect.getsource(getattr(m, fn)).splitlines() if not l.lstrip().startswith("#"))
    if "updated" in body:
        bad("%s() reads or mentions bd's updated_at: a label-only re-queue never moves it, it cannot prove a marker 'untouched'" % fn)
        break
else:
    ok("none of the proof's functions reads bd's updated_at (label writes never move it)")

# ═══ DIRECT SELF-HEAL — the two toils the Mayor fixed by hand (pure decisions) ═══
HANG = m.REVIEW_HANG_MINUTES * 60

# ── Scenario 11 (FIX1 i): a genuinely HUNG run is reaped ──────────────────────
print("Scenario 11 (FIX1 i): old run + 0 verdicts + dead reviewer sustained → reap + (marker re-queued)")
if m.hung_run_verdict(HANG + 1800, HANG, 3, 0, False, 0) == "reap":
    ok("age>threshold, real review run (3 verdict beads), 0 delivered, reviewer inactive both samples → reap")
else:
    bad("expected reap, got %r" % (m.hung_run_verdict(HANG + 1800, HANG, 3, 0, False, 0),))

# ── Scenario 12 (FIX1 ii): a genuinely-working / slow review is NEVER reaped ──
print("Scenario 12 (FIX1 ii): a working-or-slow review is fail-safe KEPT (6 ways)")
keep_cases = [
    ("young",            m.hung_run_verdict(HANG - 60,   HANG, 3, 0, False, 0), "skip:young"),
    ("reviewer-active",  m.hung_run_verdict(HANG + 1800, HANG, 3, 0, True,  0), "skip:reviewer-active"),
    ("producing",        m.hung_run_verdict(HANG + 1800, HANG, 3, 1, False, 0), "skip:producing"),
    ("verdict-landed",   m.hung_run_verdict(HANG + 1800, HANG, 3, 0, False, 1), "skip:verdict-landed"),
    ("liveness-unknown", m.hung_run_verdict(HANG + 1800, HANG, 3, 0, None,  0), "skip:liveness-unknown"),
    ("tracking-run",     m.hung_run_verdict(HANG + 1800, HANG, 0, 0, False, 0), "skip:not-a-review-run"),
]
_all = True
for name, got, want in keep_cases:
    if got != want:
        _all = False; bad("keep case %s: got %r want %r" % (name, got, want))
if _all:
    ok("slow/working review NEVER reaped: young, reviewer-active, producing, verdict-landed, liveness-unknown, guard-tracking-run all → skip")

# ── Scenario 13 (FIX2 iii): stuck error marker, branch unmerged → requeue ─────
ETH = m.ERROR_REQUEUE_MINUTES * 60
KMAX = m.ERROR_REQUEUE_MAX_ATTEMPTS
print("Scenario 13 (FIX2 iii): error>threshold, source bead OPEN (branch unmerged), under cap → requeue")
if m.error_requeue_verdict(ETH + 600, ETH, True, False, False, 0, KMAX) == "requeue":
    ok("old error marker whose source bead is still open → error→queued requeue")
else:
    bad("expected requeue, got %r" % (m.error_requeue_verdict(ETH + 600, ETH, True, False, False, 0, KMAX),))
if m.error_requeue_verdict(ETH + 600, ETH, False, False, False, 0, KMAX) == "requeue":
    ok("unresolved source (rig bead unreadable) fails toward recovery → requeue (dispatcher re-validates)")
else:
    bad("expected requeue for unresolved source")

# ── Scenario 14 (FIX2 iv): error marker whose source bead is CLOSED → close ───
print("Scenario 14 (FIX2 iv): source bead CLOSED + branch VERIFIED merged/absent → close marker, NOT requeue")
if m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "merged") == "close:source-done":
    ok("done marker (closed source bead, branch MERGED) is closed, never re-queued")
else:
    bad("expected close:source-done, got %r" % (m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "merged"),))
if m.error_requeue_verdict(30, ETH, True, True, False, 0, KMAX, "merged") == "close:source-done":
    ok("closed source + branch MERGED short-circuits BEFORE the age gate — a done marker closes immediately, doesn't wait")
else:
    bad("expected close:source-done for young+closed+merged")
if m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "missing") == "close:source-done":
    ok("done marker (closed source bead, branch MISSING/abandoned) is also closed — same as merged")
else:
    bad("expected close:source-done for closed+missing, got %r" % (m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "missing"),))

# ── Scenario 14b (FIX2 iv, ga-hckn3): closed source ALONE does NOT prove done ──
# The ga-w5agg/ga-d2jil bug class, ported here from FIX 4's orphan_marker_verdict via
# ga-gd706's FIX 7 hardening: the normal dog-self-closes-its-sling-bead-on-submission
# doctrine closes the source bead immediately after /gate-done, regardless of whether a
# reviewer ever ran — so "source closed" alone is common, not rare, and must NEVER
# false-close a marker whose branch never actually landed.
print("Scenario 14b (FIX2 iv, ga-hckn3): source CLOSED but branch UNMERGED/UNKNOWN → NEVER close, falls through")
if m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "unmerged") == "requeue":
    ok("closed source + branch UNMERGED (real stranding) → falls through to requeue, NEVER false-close")
else:
    bad("expected requeue for closed+unmerged (must NOT false-close), got %r" % (m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "unmerged"),))
if m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "unknown") == "requeue":
    ok("closed source + branch state UNKNOWN (git check couldn't verify) → falls through to requeue, fail-safe")
else:
    bad("expected requeue for closed+unknown (fail-safe), got %r" % (m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX, "unknown"),))
if m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX) == "requeue":
    ok("branch_state omitted defaults to 'unknown' — never close-as-done without explicit verification")
else:
    bad("expected requeue when branch_state omitted (default must be fail-safe), got %r" % (m.error_requeue_verdict(ETH + 600, ETH, True, True, False, 0, KMAX),))

# ── Scenario 15 (FIX2 v): oscillating marker (K re-errors) → escalate ─────────
print("Scenario 15 (FIX2 v): marker re-errored ERROR_REQUEUE_MAX_ATTEMPTS times → escalate, NOT infinite requeue")
if m.error_requeue_verdict(ETH + 600, ETH, True, False, False, KMAX, KMAX) == "escalate:oscillating":
    ok("at the requeue cap the marker escalates to the Mayor instead of looping forever")
else:
    bad("expected escalate:oscillating, got %r" % (m.error_requeue_verdict(ETH + 600, ETH, True, False, False, KMAX, KMAX),))
if m.error_requeue_verdict(ETH + 600, ETH, True, False, True, 0, KMAX) == "skip:parked-needs-human":
    ok("a ga-acb needs-human parked marker is left for the human, never requeued")
else:
    bad("expected skip:parked-needs-human")

# ═══ ga-gd706: FIX 7's close:source-done branch gains a branch_state guard ════
# RAIZ: deferred_requeue_verdict()'s close:source-done fired purely off
# (source_resolved AND source_closed) — but the NORMAL dog-self-closes-its-own-
# sling-bead-on-submission doctrine closes the branch-embedded source bead
# immediately after /gate-done, regardless of whether a reviewer ever ran. A
# marker only REACHES gate-status:deferred because authorship couldn't be
# verified in the first place (guard.sh Step 5) — so "source closed" is the
# COMMON case here, not a rare one, and closing on it alone silently stranded
# every multi-attempt gate-fix cycle whose branch-embedded bead got
# force-reclaimed (assignee nulled) mid-cycle: the deferred marker got closed
# as "superseded", which reads as routine cleanup, while the branch itself
# never merged. Same discipline FIX 4's orphan_marker_verdict already applies
# (ga-w5agg/ga-d2jil) — branch_state is the truth, a closed source is not.
DTH = m.DEFERRED_REQUEUE_MINUTES * 60
DMAX = m.DEFERRED_REQUEUE_MAX_ATTEMPTS

print("Scenario 19 (ga-gd706 i): source CLOSED but branch UNMERGED (real stranding) → NOT closed")
v = m.deferred_requeue_verdict(DTH + 600, DTH, True, True, False, True, 0, DMAX, branch_state="unmerged")
if v == "requeue":
    ok("closed source + unmerged branch + derivable author → requeue (give the dispatcher a real shot), never silently superseded")
else:
    bad("REGRESSION ga-gd706: expected requeue for closed-source/unmerged-branch, got %r" % (v,))

print("Scenario 20 (ga-gd706 ii): source CLOSED, branch UNMERGED, author NOT derivable, cap exhausted → LOUD close, never silent")
v = m.deferred_requeue_verdict(DTH + 600, DTH, True, True, False, False, DMAX, DMAX, branch_state="unmerged")
if v == "close:unresolvable":
    ok("still terminates (doesn't rot forever) but via the LOUD, explicit close:unresolvable path — not the silent close:source-done")
else:
    bad("expected close:unresolvable, got %r" % (v,))

print("Scenario 21 (ga-gd706 iii): source CLOSED, branch_state UNKNOWN (git check failed) → fail-safe, NOT closed")
v = m.deferred_requeue_verdict(DTH + 600, DTH, True, True, False, True, 0, DMAX, branch_state="unknown")
if v == "requeue":
    ok("can't verify branch state → never treat as done (fail-safe), falls through to normal resolvable handling")
else:
    bad("expected requeue (fail-safe fallthrough) for unknown branch_state, got %r" % (v,))

print("Scenario 22 (ga-gd706 iv): source CLOSED and branch actually MERGED → close:source-done (unchanged happy path)")
v = m.deferred_requeue_verdict(DTH + 600, DTH, True, True, False, True, 0, DMAX, branch_state="merged")
if v == "close:source-done":
    ok("genuinely landed work still closes normally — the fix doesn't block the true-done case")
else:
    bad("REGRESSION: expected close:source-done when branch is actually merged, got %r" % (v,))

print("Scenario 22b (ga-gd706 iv-b): closed+merged still short-circuits BEFORE the age gate (unchanged FIX7 ordering)")
v = m.deferred_requeue_verdict(30, DTH, True, True, False, True, 0, DMAX, branch_state="merged")
if v == "close:source-done":
    ok("young+closed+merged still closes immediately — the branch_state guard doesn't disturb the existing closed-before-age ordering")
else:
    bad("REGRESSION: closed+merged should short-circuit before the age gate regardless of age, got %r" % (v,))

print("Scenario 23 (ga-gd706 v): source CLOSED and branch MISSING (deleted/renamed) → close:source-done (abandoned)")
v = m.deferred_requeue_verdict(DTH + 600, DTH, True, True, False, True, 0, DMAX, branch_state="missing")
if v == "close:source-done":
    ok("no branch left to ever review → safe to close as abandoned")
else:
    bad("expected close:source-done for a missing branch, got %r" % (v,))

print("Scenario 24 (ga-gd706 vi): omitting branch_state defaults to 'unknown' — fail-safe, never a silent close-by-omission")
v = m.deferred_requeue_verdict(DTH + 600, DTH, True, True, False, True, 0, DMAX)
if v == "requeue":
    ok("callers that forget to pass branch_state get the fail-safe default, not the old silent-close behavior")
else:
    bad("expected requeue when branch_state is omitted (safe default), got %r" % (v,))

# ── Drift guard: the wiring actually computes and passes branch_state ────────
print("Scenario 25 (ga-gd706 vii): requeue_deferred_markers() wiring computes branch_state before trusting a closed source")
if 'branch_state = _branch_merged_state(branch, rig_name) if (resolved and sclosed) else "unknown"' in src:
    ok("wiring gates the git-ancestry check the same lazy way FIX 4 does (only when resolved+closed)")
else:
    bad("MISSING: requeue_deferred_markers does not compute branch_state — the pure-function fix is unreachable from the real sweep")
if ("def requeue_deferred_markers(" in src
        and "DEFERRED_REQUEUE_MAX_ATTEMPTS, branch_state)" in src):
    ok("branch_state is actually threaded into the deferred_requeue_verdict() call, not just computed and dropped")
else:
    bad("MISSING: branch_state computed but not passed into deferred_requeue_verdict()")

# ═══ ga-5t5w: FIX5 stranded-verdict recovery anchored on LAST-VERDICT time ════
# RAIZ: reap_stranded_verdict_runs anchored its age on the RUN's created_at instead
# of the LAST VERDICT's delivered_at. A slow-but-healthy review and a genuinely
# wedged finalize both keep a run open a long time; only recency of the last
# verdict tells them apart. Measuring from run-creation made a 16-minute (healthy)
# review indistinguishable from a dead finalizer and discarded 11 COMPLETE,
# delivered verdicts in a single day (4 escalated to a human). These scenarios
# pin the PURE stranded_verdict_verdict() contract, the _run_verdicts() data
# plumbing that derives the new anchor from real bd rows, and a drift-guard that
# the caller is actually wired to the new anchor (not silently reverted).
SRM = m.STRANDED_RUN_MINUTES * 60

# ── Scenario 15b (FIX5 i): all verdicts in, stale since last delivery → recover ──
print("Scenario 15b (FIX5 i): verdicts complete, stale since LAST delivery → recover")
if m.stranded_verdict_verdict(SRM + 300, SRM, 3, 3) == "recover":
    ok("total>=1, delivered==total, age(since last verdict)>=threshold → recover")
else:
    bad("expected recover, got %r" % (m.stranded_verdict_verdict(SRM + 300, SRM, 3, 3),))

# ── Scenario 15c (FIX5 ii): fail-safe skips ───────────────────────────────────
print("Scenario 15c (FIX5 ii): every ambiguous/incomplete case is fail-safe SKIPPED")
skip_cases = [
    ("query-failed",        m.stranded_verdict_verdict(SRM + 300, SRM, -1, -1),   "skip:query-failed"),
    ("not-a-run",           m.stranded_verdict_verdict(SRM + 300, SRM, 0, 0),     "skip:not-a-run"),
    ("collecting",          m.stranded_verdict_verdict(SRM + 300, SRM, 1, 3),     "skip:collecting"),
    ("verdict-time-unknown",m.stranded_verdict_verdict(None,     SRM, 3, 3),      "skip:verdict-time-unknown"),
    ("young",               m.stranded_verdict_verdict(SRM - 60, SRM, 3, 3),      "skip:young"),
]
_all5c = True
for name, got, want in skip_cases:
    if got != want:
        _all5c = False; bad("skip case %s: got %r want %r" % (name, got, want))
if _all5c:
    ok("query-failed, not-a-run, collecting, verdict-time-unknown, young all → skip (never act ambiguously)")

# ── Scenario 15d (THE mutation, ga-5t5w core fix): old RUN, fresh VERDICT ─────
# The exact incident shape: a review takes 20 minutes (run age = 20m) but the
# reviewer finished ON TIME and the last verdict landed just 1 minute ago. Anchor
# on the RUN's age (the bug) → wrongly "recover" (discards a live finalize-in-
# progress). Anchor on the LAST VERDICT's age (the fix) → correctly "skip:young".
print("Scenario 15d (THE mutation, ga-5t5w): run=20m old, last verdict delivered 1m ago")
RUN_AGE_SEC = 20 * 60
VERDICT_AGE_SEC = 60
buggy_anchor_verdict = m.stranded_verdict_verdict(RUN_AGE_SEC, SRM, 3, 3)      # what the OLD code effectively asked
fixed_anchor_verdict = m.stranded_verdict_verdict(VERDICT_AGE_SEC, SRM, 3, 3)  # what the NEW code asks
if fixed_anchor_verdict == "skip:young":
    ok("anchored on last-verdict-delivered (1m ago) → skip:young — the dispatcher still gets its chance to finalize")
else:
    bad("REGRESSION ga-5t5w: verdict-anchored age wrongly returned %r (want skip:young) — "
        "a just-finished healthy review would be superseded again" % (fixed_anchor_verdict,))
if buggy_anchor_verdict == "recover":
    ok("(confirms the OLD run-creation anchor WOULD have wrongly fired 'recover' here — this is exactly the bug)")
else:
    bad("expected the OLD anchor to demonstrate 'recover' for contrast, got %r — mutation control invalid" % (buggy_anchor_verdict,))

# ── Scenario 15e (regression guard): a GENUINELY stranded run is still recovered ──
# Verdicts complete 10 minutes ago (well past the new 5min default) and the run
# itself might be arbitrarily old or young — recovery must still fire; the fix
# must never overcorrect into "nothing is ever recovered".
print("Scenario 15e (regression): verdicts complete 10m ago, dispatcher dead → STILL recovered")
if m.stranded_verdict_verdict(10 * 60, SRM, 2, 2) == "recover":
    ok("a truly stale, fully-delivered run is still recovered under the new anchor (no false 'always skip')")
else:
    bad("REGRESSION: genuinely stranded run (10m since last verdict) not recovered, got %r"
        % (m.stranded_verdict_verdict(10 * 60, SRM, 2, 2),))

# ── Scenario 15f: _run_verdicts() derives last_delivered_epoch from CLOSED rows'
#    updated_at (the MAX among them), never from an open/pending row ──────────
print("Scenario 15f: _run_verdicts() last_delivered_epoch = newest updated_at among CLOSED verdict beads")
def _fake_sh_verdicts(rows):
    class _R:
        def __init__(self):
            self.returncode = 0
            self.stdout = m.json.dumps(rows)
    def _inner(args, timeout=25, stdin=None):
        return _R()
    return _inner
_real_sh_rv = m.sh
m.sh = _fake_sh_verdicts([
    {"id": "v1", "assignee": "gate-reviewer-a", "status": "closed", "updated_at": "2026-07-17T09:00:00Z"},
    {"id": "v2", "assignee": "gate-reviewer-b", "status": "closed", "updated_at": "2026-07-17T09:05:00Z"},
    {"id": "v3", "assignee": "gate-reviewer-c", "status": "open",   "updated_at": "2026-07-17T09:59:59Z"},
])
names, delivered, total, last_delivered = m._run_verdicts("ga-wisp-fake")
m.sh = _real_sh_rv
want_epoch = m._iso_epoch("2026-07-17T09:05:00Z")
if delivered == 2 and total == 3 and last_delivered == want_epoch:
    ok("2/3 delivered; last_delivered_epoch is the newer CLOSED row's updated_at (09:05), ignoring the still-open row's later timestamp")
else:
    bad("expected (delivered=2, total=3, last_delivered=%r), got (delivered=%r, total=%r, last_delivered=%r)"
        % (want_epoch, delivered, total, last_delivered))

# ── Scenario 15g: drift-guard — the caller is actually wired to the new anchor ──
print("Scenario 15g: drift-guard — reap_stranded_verdict_runs anchors on _run_verdicts' 4th value, not run started_at")
src2 = open(wd_path).read()
import re as _re_dg
fn_match = _re_dg.search(r"def reap_stranded_verdict_runs\(now, open_running_runs\):.*?(?=\ndef )", src2, _re_dg.S)  # ga-dr1g9: signature gained open_running_runs (ga-7e7a dedup); was stale \(now\)-only pattern
if not fn_match:
    bad("could not isolate reap_stranded_verdict_runs() body for drift-guard scan")
else:
    body = fn_match.group(0)
    for needle, desc in [
        ("_run_verdicts(rid)", "calls _run_verdicts for the primary sample"),
        ("last_delivered", "binds the 4th (last-delivered-epoch) return value"),
        ("stranded_verdict_verdict(age", "feeds the derived age into the pure decision function"),
    ]:
        if needle in body:
            ok(desc)
        else:
            bad("MISSING in reap_stranded_verdict_runs(): %s (needle %r)" % (desc, needle))
    if '_parse_run_field(desc, "started_at")' in body:
        bad("REGRESSION ga-5t5w: reap_stranded_verdict_runs() reads started_at again — "
            "the run-creation anchor is back, the original bug has returned")
    else:
        ok("no reference to started_at — the run-creation anchor was fully removed from FIX5's age computation")

# ═══ ga-m1o5: Pilot-silence sleep/wake grace ══════════════════════════════════
# Incident ga-me4x: a machine sleep spanning the 40min PILOT_STALL_SEC threshold
# made pilot-dispatcher.log look "silent >40min" and triggered an unnecessary
# repair-dog dispatch, even though Pilot self-resumed and was never actually
# dead. daemon-presence-watchdog.sh already suppresses this exact shape for its
# heartbeat-WEDGE check (DPW_WAKE_GRACE / _secs_since_avail); these scenarios
# pin the ported equivalent here.

class _FakeResult:
    def __init__(self, returncode, stdout, stderr=""):
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr

def _fake_sh(responses):
    """Stand-in for m.sh() keyed on the last arg (the sysctl key). Missing
    keys behave like a failed sysctl call (returncode=1), matching how
    secs_since_avail() treats any sh() failure — `continue` past that key."""
    def _inner(args, timeout=20, stdin=None):
        key = args[-1] if args else None
        if key in responses:
            rc, out = responses[key]
            return _FakeResult(rc, out)
        return _FakeResult(1, "")
    return _inner

_real_sh = m.sh

# ── Scenario 16: secs_since_avail() — sysctl 'sec' parsing (mirrors DPW bash Scenario 7e) ──
print("Scenario 16: secs_since_avail() — boottime/waketime sysctl parsing")
m.sh = _fake_sh({
    "kern.boottime": (0, "{ sec = 1000000000, usec = 999999 } Fake Boot Date"),
    "kern.waketime": (0, "{ sec = 0, usec = 0 } Thu Jan  1 00:00:00 1970"),
})
av = m.secs_since_avail(1000000500)
if av == 500:
    ok("parses the 'sec' field (not the usec collision) and ignores unpopulated waketime=0")
else:
    bad("mis-parsed boottime (got %r; expected 500 — usec-collision regex regression?)" % (av,))

m.sh = _fake_sh({
    "kern.boottime": (0, "{ sec = 1000000000, usec = 0 }"),
    "kern.waketime": (0, "{ sec = 1000000400, usec = 0 }"),  # later epoch (Intel-style sleep)
})
av2 = m.secs_since_avail(1000000900)
if av2 == 500:
    ok("takes MAX(boottime, waketime) — the later (more-recently-available) epoch wins")
else:
    bad("expected 500 (now - max epoch), got %r" % (av2,))

m.sh = _fake_sh({})  # both sysctls fail/unparseable
av3 = m.secs_since_avail(1000000900)
if av3 is None:
    ok("returns None when neither sysctl parses (fail-OPEN contract for the caller)")
else:
    bad("expected None when both sysctls fail, got %r" % (av3,))
m.sh = _real_sh

# ── Scenario 17: pilot_stall_verdict() — pure grace decision ─────────────────
print("Scenario 17: pilot_stall_verdict() — wake/boot grace suppresses ONLY a sleep-explained silence")
TH = m.PILOT_STALL_SEC
if m.pilot_stall_verdict(TH - 1, 50, TH, True) == False:
    ok("silence under threshold → never a stall, regardless of avail_age")
else:
    bad("expected False for silence <= threshold")

if m.pilot_stall_verdict(TH + 600, None, TH, True) == True:
    ok("avail_age unknown (neither sysctl parsed) fails OPEN — judged on silence alone")
else:
    bad("expected True when avail_age_sec is None (fail-open)")

if m.pilot_stall_verdict(TH + 600, 100, TH, True) == False:
    ok("recent wake/boot (avail_age < threshold) fully explains the silence → suppressed (the ga-m1o5 fix)")
else:
    bad("REGRESSION ga-m1o5: recent-wake case not suppressed — false-positive dispatch would recur")

if m.pilot_stall_verdict(TH + 600, TH + 1, TH, True) == True:
    ok("machine long since up (avail_age >= threshold) → silence is a REAL stall, still fires")
else:
    bad("expected True when avail_age_sec >= threshold (genuine stall must still fire)")

if m.pilot_stall_verdict(TH + 600, 100, TH, False) == True:
    ok("GRW_WAKE_GRACE=0 (wake_grace=False) reverts to legacy behaviour — fires even right after wake")
else:
    bad("expected True with wake_grace=False (explicit opt-out)")

# ── Scenario 18: pilot_jammed() end-to-end — replays the ga-me4x incident shape ──
print("Scenario 18: pilot_jammed() end-to-end — recent wake fully explains a stale pilot log")
_tmp_log = tempfile.NamedTemporaryFile(delete=False)
_tmp_log.close()
_stale_mtime = time.time() - (m.PILOT_STALL_SEC + 600)  # log silent > threshold
os.utime(_tmp_log.name, (_stale_mtime, _stale_mtime))

_real_pilot_log = m.PILOT_LOG
m.PILOT_LOG = _tmp_log.name
try:
    m.sh = _fake_sh({"kern.boottime": (0, "{ sec = %d, usec = 0 }" % int(time.time() - 100))})  # woke 100s ago
    jammed, reason = m.pilot_jammed()
    if jammed == False:
        ok("stale pilot log right after a machine wake is NOT reported jammed (ga-me4x false-positive fixed)")
    else:
        bad("REGRESSION ga-m1o5: pilot_jammed() fired on a sleep-explained stale log: %r" % (reason,))

    # Same stale log, but the machine has been up far longer than the threshold → genuine stall.
    m.sh = _fake_sh({"kern.boottime": (0, "{ sec = %d, usec = 0 }" % int(time.time() - (m.PILOT_STALL_SEC * 3)))})
    jammed2, reason2 = m.pilot_jammed()
    if jammed2 == True and "silencioso" in reason2:
        ok("same stale log but machine long-since up → genuinely jammed, still detected")
    else:
        bad("expected a genuine stall to still fire when avail_age >= threshold, got jammed=%r reason=%r" % (jammed2, reason2))
finally:
    m.PILOT_LOG = _real_pilot_log
    m.sh = _real_sh
    os.unlink(_tmp_log.name)

# ── Scenario ga-me98r: daemon_deliberately_stopped() must scope its city.toml ──
# match to the target agent's OWN [[patches.agent]] block, not a bare substring
# search across the whole file. Root cause of the Scenario 18 regression above:
# cfg.split("[[patches.agent]]")[0] is the [workspace]/[providers]/[imports]/
# [[rigs]] preamble — never a real per-agent block — and the old code scanned it
# too, unscoped. On the live city.toml an unrelated rig's comment mentioning
# "pilot fix" and a DIFFERENT unrelated rig's real `suspended = true`, both
# merely landing inside that one oversized first chunk, combined into a false
# "pilot is deliberately stopped" verdict that silently neutered pilot_jammed()
# in production (this label's only caller) — replayed here with a synthetic
# file so the regression is pinned independent of live disk state.
print("Scenario ga-me98r: daemon_deliberately_stopped() name-scoped city.toml matching")
_tmp_city_dir = tempfile.mkdtemp()
_fake_city_toml = os.path.join(_tmp_city_dir, "city.toml")
with open(_fake_city_toml, "w") as f:
    f.write(
        '# comment mentioning pilot fix for an unrelated rig, not a real agent block\n'
        '[[rigs]]\n'
        'name = "property_scrapers"\n'
        'suspended = true\n'
        '\n'
        '[[patches.agent]]\n'
        'name = "gastown.mayor"\n'
        'suspended = false\n'
        '\n'
        '[[patches.agent]]\n'
        'name = "gastown.boot"\n'
        'suspended = true\n'
    )
_real_city = m.CITY
m.CITY = _tmp_city_dir
_real_sh_dds = m.sh
m.sh = _fake_sh({})  # launchctl print-disabled unavailable -> falls through to city.toml
try:
    if m.daemon_deliberately_stopped("com.gascity.pilot") is False:
        ok("unrelated 'pilot' comment + unrelated rig's suspended=true (both in the preamble chunk) no longer false-positive (ga-me98r)")
    else:
        bad("REGRESSION ga-me98r: daemon_deliberately_stopped() false-positived on preamble text unrelated to the target agent")

    if m.daemon_deliberately_stopped("com.gascity.boot") is True:
        ok("a genuinely suspended agent's own [[patches.agent]] block (name-matched) is still detected")
    else:
        bad("expected a real suspended=true in gastown.boot's own block to be detected")

    if m.daemon_deliberately_stopped("com.gascity.mayor") is False:
        ok("an agent whose own block explicitly sets suspended=false is not reported stopped")
    else:
        bad("REGRESSION: gastown.mayor (suspended=false) reported as deliberately stopped")
finally:
    m.CITY = _real_city
    m.sh = _real_sh_dds
    os.unlink(_fake_city_toml)
    os.rmdir(_tmp_city_dir)

# ═══ ga-42nfj: reap_frozen_reviewers() must not kill a session blocked on a REAL ═══
# ═══ permission-prompt dialog (same bug class as ga-lxk26, different mechanism) ═══
# FIX 3 kills any gate-reviewer session that reads state=active but has been silent
# past FROZEN_KILL_SECS — with no check for whether that silence is a wedged Claude
# (the case it exists to fix) or a reviewer sitting at a permission dialog waiting on
# a human keypress. Killing a session blocked on a real dialog destroys the evidence
# and never even asks (ga-lxk26 fixed the analogous gap in agent-stuck-escalation.sh's
# separate stall path; this is the DIFFERENT mechanism the fix's own follow-up noted).

print("Scenario ga-42nfj-1: pane_shows_permission_prompt() — FAIL-CLOSED contract")

def _fake_sh_peek(rc, out):
    def _inner(args, timeout=20, stdin=None):
        return _FakeResult(rc, out)
    return _inner

_real_sh_pp = m.sh

m.sh = _fake_sh_peek(0, "Permission rule Bash(rm -rf:*) requires confirmation for this command.\nDo you want to proceed?\n1. Yes\n2. Yes, and don't ask again\n3. No")
if m.pane_shows_permission_prompt("any-sid") is True:
    ok("confirmed dialog ('Do you want to proceed?') in the tail -> True")
else:
    bad("expected True for a confirmed dialog in the tail")

m.sh = _fake_sh_peek(0, "some tool is blocked and this action requires confirmation before it can continue")
if m.pane_shows_permission_prompt("any-sid") is True:
    ok("'requires confirmation' alone in the tail -> True")
else:
    bad("expected True for 'requires confirmation' in the tail")

m.sh = _fake_sh_peek(0, "Reading file foo.py...\nWriting file bar.py...\nRunning tests...\nAll green.")
if m.pane_shows_permission_prompt("any-sid") is False:
    ok("normal reviewer output, no dialog signature -> False")
else:
    bad("REGRESSION: normal output false-flagged as a permission prompt")

_stale_lines = ["Do you want to proceed?"] + ["normal output line %d" % i for i in range(20)]
m.sh = _fake_sh_peek(0, "\n".join(_stale_lines))
if m.pane_shows_permission_prompt("any-sid") is False:
    ok("dialog phrase present but pushed out of the last-12-line tail (old scrollback) -> False (not a currently-open dialog)")
else:
    bad("REGRESSION: matched a stale scrollback mention outside the tail window -- would false-positive on e.g. an agent discussing this very check")

m.sh = _fake_sh_peek(1, "")
if m.pane_shows_permission_prompt("any-sid") is False:
    ok("peek command fails (non-zero rc) -> False (fail-closed, never blocks a legitimate kill on a read error)")
else:
    bad("expected False when the peek command itself fails")

m.sh = _fake_sh_peek(0, "")
if m.pane_shows_permission_prompt("any-sid") is False:
    ok("empty peek output -> False (fail-closed)")
else:
    bad("expected False for empty peek output")

def _fake_sh_none(args, timeout=20, stdin=None):
    return None
m.sh = _fake_sh_none
if m.pane_shows_permission_prompt("any-sid") is False:
    ok("sh() itself returns None (gc unreachable) -> False (fail-closed)")
else:
    bad("expected False when sh() returns None")

m.sh = _real_sh_pp

print("Scenario ga-42nfj-2: reap_frozen_reviewers() -- FIXTURE (dialog open) skipped, CONTROL (no dialog) still killed, same sweep")

NOW42 = 3_000_000.0
FROZEN_LA_42 = datetime.datetime.utcfromtimestamp(NOW42 - m.FROZEN_KILL_SECS - 120).strftime("%Y-%m-%dT%H:%M:%SZ")
FIXTURE_SID = "gate-reviewer-permblocked"
CONTROL_SID = "gate-reviewer-genuinelyfrozen"

def _mk_frozen_reviewer(sid):
    return {"id": sid, "template": "gate-reviewer", "closed": False, "state": "active", "last_active": FROZEN_LA_42}

_PANE_BY_SID = {
    FIXTURE_SID: "Permission rule Bash(rm -rf:*) requires confirmation for this command.\nDo you want to proceed?\n1. Yes\n2. Yes, and don't ask again\n3. No",
    CONTROL_SID: "Reading file foo.py...\nWriting file bar.py...\nStill thinking...",
}
_kill_calls = []
_peek_calls = []

def _fake_sh_reap(args, timeout=20, stdin=None):
    if len(args) >= 3 and args[0] == "gc" and args[1] == "session" and args[2] == "list":
        rows = [_mk_frozen_reviewer(FIXTURE_SID), _mk_frozen_reviewer(CONTROL_SID)]
        return _FakeResult(0, m.json.dumps({"sessions": rows}))
    if len(args) >= 4 and args[0] == "gc" and args[1] == "session" and args[2] == "peek":
        _peek_calls.append(args[3])
        return _FakeResult(0, _PANE_BY_SID.get(args[3], ""))
    if len(args) >= 4 and args[0] == "gc" and args[1] == "session" and args[2] == "kill":
        _kill_calls.append(args[3])
        return _FakeResult(0, "")
    return _FakeResult(0, "")

_real_sh_42 = m.sh
_real_resample_42 = m.LIVENESS_RESAMPLE_SEC
_real_reclog_42 = m.RECOVERY_LOG
_tmp_reclog_42 = tempfile.NamedTemporaryFile(delete=False, suffix=".jsonl")
_tmp_reclog_42.close()
m.RECOVERY_LOG = _tmp_reclog_42.name
try:
    m.sh = _fake_sh_reap
    m.LIVENESS_RESAMPLE_SEC = 0  # skip the real 8s SUSTAINED-confirm gap in the test
    sessions42 = [_mk_frozen_reviewer(FIXTURE_SID), _mk_frozen_reviewer(CONTROL_SID)]
    m.reap_frozen_reviewers(sessions42, NOW42, None, None)

    if FIXTURE_SID in _peek_calls and CONTROL_SID in _peek_calls:
        ok("both SUSTAINED-confirmed-frozen candidates were pane-checked before any kill decision")
    else:
        bad("expected both %r and %r to be peeked, got peek_calls=%r" % (FIXTURE_SID, CONTROL_SID, _peek_calls))

    if FIXTURE_SID not in _kill_calls:
        ok("FIXTURE (pane shows an open permission dialog) was NOT killed -- ga-42nfj fail-safe")
    else:
        bad("REGRESSION ga-42nfj: killed a reviewer session that was blocked on a real permission dialog")

    if CONTROL_SID in _kill_calls:
        ok("CONTROL (frozen, no dialog) was still killed -- the pre-existing FIX 3 behavior is unchanged")
    else:
        bad("REGRESSION: a genuinely-frozen reviewer with no permission dialog was no longer killed")

    if _kill_calls == [CONTROL_SID]:
        ok("the SAME sweep produced two DIFFERENT outcomes for the two candidates -- proves the check discriminates, not a blanket suppress")
    else:
        bad("expected kill_calls == [%r] exactly, got %r" % (CONTROL_SID, _kill_calls))

    # ── Scenario ga-42nfj-3: operator escape hatch -- toggle OFF reverts to legacy kill-on-sight ──
    print("Scenario ga-42nfj-3: GRW_FROZEN_PERMISSION_CHECK_ENABLED=False reverts to legacy kill-on-sight (operator escape hatch)")
    _kill_calls3 = []

    def _fake_sh_reap3(args, timeout=20, stdin=None):
        if len(args) >= 3 and args[0] == "gc" and args[1] == "session" and args[2] == "list":
            rows = [_mk_frozen_reviewer(FIXTURE_SID)]
            return _FakeResult(0, m.json.dumps({"sessions": rows}))
        if len(args) >= 4 and args[0] == "gc" and args[1] == "session" and args[2] == "peek":
            return _FakeResult(0, _PANE_BY_SID[FIXTURE_SID])
        if len(args) >= 4 and args[0] == "gc" and args[1] == "session" and args[2] == "kill":
            _kill_calls3.append(args[3])
            return _FakeResult(0, "")
        return _FakeResult(0, "")

    _real_toggle_43 = m.GRW_FROZEN_PERMISSION_CHECK_ENABLED
    m.sh = _fake_sh_reap3
    m.GRW_FROZEN_PERMISSION_CHECK_ENABLED = False
    try:
        m.reap_frozen_reviewers([_mk_frozen_reviewer(FIXTURE_SID)], NOW42, None, None)
    finally:
        m.GRW_FROZEN_PERMISSION_CHECK_ENABLED = _real_toggle_43

    if _kill_calls3 == [FIXTURE_SID]:
        ok("toggle OFF -> the SAME dialog-blocked session is killed exactly as pre-ga-42nfj code -- confirms the new check (not something else) gates the skip")
    else:
        bad("expected the toggle-off path to kill %r regardless of the open dialog, got kill_calls=%r" % (FIXTURE_SID, _kill_calls3))
finally:
    m.sh = _real_sh_42
    m.LIVENESS_RESAMPLE_SEC = _real_resample_42
    m.RECOVERY_LOG = _real_reclog_42
    os.unlink(_tmp_reclog_42.name)

# ── ga-o2dlg8: _close_pending_verdicts_for_run actually closes in production ──
# ga-9as9h built this reclaim step but its `bd close` call (no --force, no
# explicit actor override) refuses deterministically: the watchdog's own actor
# resolves to "automation" (BD_ACTOR in the launchd plist), which never
# matches a verdict bead's assignee (a per-session name). Confirmed live:
# every real close attempt since ga-9as9h shipped failed silently (only 4
# close_pending_verdict_on_supersede ledger events ever, all from the
# 2026-08-10 TESTCTX selftest run, zero from real production triggers) while
# the "Closing this verdict bead" comment was posted unconditionally BEFORE
# the close was even attempted — so the bead's own thread narrated success
# that never happened. These two scenarios drive the REAL function against a
# fake `bd` that reproduces the exact observed refusal (verified live via
# `env -u BEADS_ACTOR BD_ACTOR=automation bd close <id>` — see ga-o2dlg8), so
# Scenario RECLAIM-1 would FAIL against the pre-fix code (no --force in the
# close argv -> the fake refuses -> closed stays empty) and only PASSES once
# --force is present. RECLAIM-2 is the negative control: even with --force,
# an unrelated close failure (Dolt hiccup, etc.) must be reported, never
# silently claimed as success.

FIXTURE_RID = "ga-fixture-run-o2dlg8"
FIXTURE_VID = "ga-fixture-verdict-o2dlg8"

def _mk_pending_verdict_row(vid):
    return {"id": vid, "status": "in_progress", "assignee": "gate-reviewer-adhoc-fixture"}

print("Scenario RECLAIM-1: close succeeds only once --force is sent (reproduces the real actor!=assignee refusal)")
_calls_r1 = []
def _fake_sh_reclaim1(args, timeout=20, stdin=None):
    _calls_r1.append(list(args))
    if args and (args[0] == "bash" or "sql" in args):   # ga-nvd46nx.1: the verdict read is `bd sql` (label index) now; it used to be the bd-list-cached shim ("bash")
        return _FakeResult(0, m.json.dumps([_mk_pending_verdict_row(FIXTURE_VID)]))
    if "close" in args:
        if "--force" in args:
            return _FakeResult(0, "")
        return _FakeResult(1, "", 'cannot close %s: assignee is "gate-reviewer-adhoc-fixture", actor is "automation"; reclaim or use --force to override' % FIXTURE_VID)
    if "comment" in args:
        return _FakeResult(0, "")
    return _FakeResult(0, "")

_real_sh_r1 = m.sh
_real_reclog_r1 = m.RECOVERY_LOG
_tmp_reclog_r1 = tempfile.NamedTemporaryFile(delete=False, suffix=".jsonl")
_tmp_reclog_r1.close()
m.RECOVERY_LOG = _tmp_reclog_r1.name
m.sh = _fake_sh_reclaim1
m.GRW_ENABLED = True
m.GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED = True
m.GRW_DRY_RUN = False
try:
    closed_r1 = m._close_pending_verdicts_for_run(FIXTURE_RID, "run superseded", "RECLAIM1")
finally:
    m.sh = _real_sh_r1
    ledger_r1 = [m.json.loads(l) for l in open(_tmp_reclog_r1.name) if l.strip()]
    m.RECOVERY_LOG = _real_reclog_r1
    os.unlink(_tmp_reclog_r1.name)

close_calls_r1 = [c for c in _calls_r1 if "close" in c]
comment_calls_r1 = [c for c in _calls_r1 if "comment" in c]
if len(close_calls_r1) == 1 and "--force" in close_calls_r1[0]:
    ok("close call carries --force (the real fix -- pre-fix code never sent this)")
else:
    bad("expected exactly one close call containing --force, got %r" % (close_calls_r1,))
if closed_r1 == [FIXTURE_VID]:
    ok("verdict bead reported closed after the forced close succeeded")
else:
    bad("expected closed==[%r], got %r" % (FIXTURE_VID, closed_r1))
if len(comment_calls_r1) == 1 and "Closed this verdict bead" in comment_calls_r1[0][-1]:
    ok("success comment uses past tense ('Closed', not 'Closing') and was posted")
else:
    bad("expected exactly one past-tense success comment, got %r" % (comment_calls_r1,))
if comment_calls_r1 and close_calls_r1 and _calls_r1.index(comment_calls_r1[0]) > _calls_r1.index(close_calls_r1[0]):
    ok("comment posted AFTER the close call, not before -- fixes the unconditional-announce bug")
else:
    bad("expected the comment call to occur strictly after the close call in %r" % (_calls_r1,))
success_events_r1 = [e for e in ledger_r1 if e.get("event") == "close_pending_verdict_on_supersede"]
if len(success_events_r1) == 1 and success_events_r1[0].get("verdict") == FIXTURE_VID:
    ok("ledger recorded close_pending_verdict_on_supersede for the closed bead")
else:
    bad("expected one close_pending_verdict_on_supersede ledger event for %r, got %r" % (FIXTURE_VID, ledger_r1))

print("Scenario RECLAIM-2: close fails even WITH --force (e.g. unrelated Dolt hiccup) -> reported, never silently claimed as success")
_calls_r2 = []
def _fake_sh_reclaim2(args, timeout=20, stdin=None):
    _calls_r2.append(list(args))
    if args and (args[0] == "bash" or "sql" in args):   # ga-nvd46nx.1: the verdict read is `bd sql` (label index) now; it used to be the bd-list-cached shim ("bash")
        return _FakeResult(0, m.json.dumps([_mk_pending_verdict_row(FIXTURE_VID)]))
    if "close" in args:
        return _FakeResult(1, "", "dolt: connection refused")
    if "comment" in args:
        return _FakeResult(0, "")
    return _FakeResult(0, "")

_real_sh_r2 = m.sh
_real_reclog_r2 = m.RECOVERY_LOG
_tmp_reclog_r2 = tempfile.NamedTemporaryFile(delete=False, suffix=".jsonl")
_tmp_reclog_r2.close()
m.RECOVERY_LOG = _tmp_reclog_r2.name
m.sh = _fake_sh_reclaim2
try:
    closed_r2 = m._close_pending_verdicts_for_run(FIXTURE_RID, "run superseded", "RECLAIM2")
finally:
    m.sh = _real_sh_r2
    ledger_r2 = [m.json.loads(l) for l in open(_tmp_reclog_r2.name) if l.strip()]
    m.RECOVERY_LOG = _real_reclog_r2
    os.unlink(_tmp_reclog_r2.name)

comment_calls_r2 = [c for c in _calls_r2 if "comment" in c]
if closed_r2 == []:
    ok("a real close failure does NOT get reported as closed")
else:
    bad("expected closed==[] on close failure, got %r" % (closed_r2,))
if not any("Closed this verdict bead" in c[-1] for c in comment_calls_r2):
    ok("no success comment posted when the close actually failed -- the exact ga-1pej8n regression this fix closes")
else:
    bad("posted a success comment despite the close failing: %r" % (comment_calls_r2,))
failed_events_r2 = [e for e in ledger_r2 if e.get("event") == "close_pending_verdict_on_supersede_FAILED"]
if len(failed_events_r2) == 1 and failed_events_r2[0].get("returncode") == 1 and "dolt" in failed_events_r2[0].get("stderr", ""):
    ok("ledger recorded the FAILED event with returncode+stderr for diagnosis -- symmetric with this function's existing query-failure fail-safe prints")
else:
    bad("expected one close_pending_verdict_on_supersede_FAILED ledger event with returncode/stderr, got %r" % (ledger_r2,))

# ═══ ga-mb253h: RecoveryState.escalate_once quiet-hours discount (needs-rebase ═══
# ═══ re-escalation only) ══════════════════════════════════════════════════════
# The 7th quiet-hours false alarm cited in ga-lda92s ("marker preso em
# needs-rebase, ninguem foi avisado"), traced to THIS file's own re-escalation
# cooldown -- NOT one of the 4 watchdogs ga-lda92s fixed
# (production-stall-watchdog.py etc). Same bidirectional acceptance bar as
# ga-lda92s's own tests: QUIET explains a gap -> no re-page; OPEN (or
# unconfirmed) -> still pages. Uses the real NEEDS_REBASE_ALERT_COOLDOWN_SEC
# constant so a future change to it is exercised here too, not a hand-picked
# stand-in value.

print("Scenario ga-mb253h-1: escalate_once(quiet_adjust=True) -- quiet-hours-explained gap does NOT re-page")
_qh_today = time.strftime("%Y-%m-%d")
def _qh_at(hms, day_offset=0):
    t = time.mktime(time.strptime("%s %s" % (_qh_today, hms), "%Y-%m-%d %H:%M:%S"))
    return t + day_offset * 86400
_qh_rs = m.RecoveryState()
_qh_rs.escalate_once("qh:a", _qh_at("00:30:00"), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC, quiet_adjust=True)  # seed
if _qh_rs.escalate_once("qh:a", _qh_at("08:05:00"), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC, quiet_adjust=True) is False:
    ok("raw gap 00:30->08:05 (455min) exceeds the 6h cooldown, but quiet hours (00h-08h) explain ~450 of those minutes -- effective ~5min -> no re-page")
else:
    bad("REGRESSION ga-mb253h: quiet-hours-explained gap wrongly re-paged")

print("Scenario ga-mb253h-2: live signal OPEN inside tonight's window -- re-page still fires (bidirectional pair)")
_qh_rs.escalate_once("qh:b", _qh_at("21:00:00", day_offset=-1), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC, quiet_adjust=True)  # seed, yesterday 21:00
os.environ["QUIET_HOURS_OVERRIDE"] = "OPEN"
try:
    if _qh_rs.escalate_once("qh:b", _qh_at("03:30:00"), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC, quiet_adjust=True) is True:
        ok("live signal reads OPEN: raw gap 6.5h still exceeds the 6h cooldown with nothing discounted -> re-page fires (the fix must not be a blanket mute)")
    else:
        bad("REGRESSION ga-mb253h: OPEN-override gap did not re-page (fix over-suppressed)")
finally:
    os.environ.pop("QUIET_HOURS_OVERRIDE", None)

print("Scenario ga-mb253h-3: ordinary daytime gap is unaffected by the discount")
_qh_rs.escalate_once("qh:c", _qh_at("09:00:00"), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC, quiet_adjust=True)  # seed
if _qh_rs.escalate_once("qh:c", _qh_at("17:00:00"), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC, quiet_adjust=True) is True:
    ok("gap entirely during the day (09:00->17:00, no night-window overlap) -> adjustment is a no-op, re-page fires exactly as before this fix")
else:
    bad("REGRESSION ga-mb253h: ordinary daytime gap wrongly suppressed")

print("Scenario ga-mb253h-4: quiet_adjust defaults to False -- the other 5 escalate_once call sites are unaffected")
_qh_rs.escalate_once("qh:d", _qh_at("00:30:00"), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC)  # seed, quiet_adjust omitted
if _qh_rs.escalate_once("qh:d", _qh_at("08:05:00"), window=m.NEEDS_REBASE_ALERT_COOLDOWN_SEC) is True:
    ok("the SAME quiet-hours-shaped gap that Scenario ga-mb253h-1 discounts still re-pages when the caller doesn't opt in -- proves the other 5 escalate_once call sites in this file keep their exact prior behavior")
else:
    bad("REGRESSION: quiet_adjust default changed behavior for callers that don't pass it")

print("Scenario ga-30xi3: snapshot()'s sessions dump must not collapse a text-decode "
      "failure into the same '(failed)' a genuine command failure produces")
# gc session list's table form truncates titles to fit column width; a cut mid
# multi-byte UTF-8 char makes stdout invalid UTF-8. text=True decodes INSIDE
# subprocess.run, so a strict (default) decode raises UnicodeDecodeError there —
# caught by sh()'s existing `except Exception: return None`, which snapshot()
# renders as the SAME "(failed)" a genuinely dead command produces. That is
# exactly backwards for a diagnostic: it is read by a human AFTER an alarm, as
# proof of state, right when a corrupted-but-still-live session most needs to
# show up.
import types as _types_30xi3

def _fake_run_grw_30xi3(args, **kwargs):
    if kwargs.get("errors") != "replace":
        raise UnicodeDecodeError("utf-8", b"\xe2\x80", 0, 2, "invalid continuation byte")
    if len(args) >= 3 and args[0] == "gc" and args[1] == "session" and args[2] == "list":
        return _types_30xi3.SimpleNamespace(
            returncode=0,
            stdout="s1  gate-reviewer  active  wa-mgnkf: Broken capture �\n")
    return _types_30xi3.SimpleNamespace(returncode=0, stdout="")

_orig_run_30xi3 = m.subprocess.run
m.subprocess.run = _fake_run_grw_30xi3
_snap_path_30xi3 = m.snapshot("ga-30xi3 selftest", 0)
m.subprocess.run = _orig_run_30xi3
with open(_snap_path_30xi3) as _f30xi3:
    _snap_content_30xi3 = _f30xi3.read()
os.unlink(_snap_path_30xi3)

if "gate-reviewer" in _snap_content_30xi3 and "(failed)" not in _snap_content_30xi3:
    ok("ga-30xi3: sessions section shows the real (corrupted-but-live) session, no '(failed)' anywhere in the dump")
else:
    bad("ga-30xi3: a decode failure hid the sessions dump behind '(failed)' (content: %r)" % (_snap_content_30xi3,))

print("")
print("Scenario ga-54n6v: generated repair-runbook text (REPAIR_HEADER + repair_runbook(),"
      " every kind) must not trip any live _TEXT_VETO_PATTERNS from pilot-dispatcher.sh")
import re as _re_54n6v, json as _json_54n6v, subprocess as _subprocess_54n6v

# Extract the SAME _TEXT_VETO_PATTERNS pilot-dispatcher.sh defines, live, instead of
# hand-copying the regex list here — a hand-copied list drifts silently the moment the
# real patterns change (ga-qt0mj's own single-source-of-truth discipline for that
# array). Anchor-based, not a fixed line range: line numbers drift as the file grows,
# and a stale numeric range would silently extract the wrong slice and pass vacuously.
_scripts_dir_54n6v = os.path.dirname(os.path.abspath(wd_path))
_pd_path_54n6v = os.path.normpath(os.path.join(
    _scripts_dir_54n6v, "..", "packs", "town-deltas", "assets", "pilot-dispatcher.sh"))
_patterns_54n6v = None
if not os.path.isfile(_pd_path_54n6v):
    bad("ga-54n6v: pilot-dispatcher.sh not found at %r — path moved? update this "
        "selftest's extraction path" % (_pd_path_54n6v,))
else:
    with open(_pd_path_54n6v, "r", encoding="utf-8") as _f_54n6v:
        _pd_lines_54n6v = _f_54n6v.readlines()
    _start_54n6v = next((i for i, l in enumerate(_pd_lines_54n6v)
                          if l.startswith("_PILOT_ENGINE_REBUILD_RE=")), None)
    _end_54n6v = None
    if _start_54n6v is None:
        bad("ga-54n6v: extraction start-anchor '_PILOT_ENGINE_REBUILD_RE=' not found in "
            "pilot-dispatcher.sh — the anchor moved; update this selftest's extraction range")
    else:
        _end_54n6v = next((j for j in range(_start_54n6v, len(_pd_lines_54n6v))
                            if _pd_lines_54n6v[j].rstrip("\n") == "]')"), None)
        if _end_54n6v is None:
            bad("ga-54n6v: extraction end-anchor \"]')\" not found after "
                "_PILOT_ENGINE_REBUILD_RE= — update this selftest's extraction range")
    if _end_54n6v is not None:
        _snippet_54n6v = "".join(_pd_lines_54n6v[_start_54n6v:_end_54n6v + 1])
        _extract_54n6v = _subprocess_54n6v.run(
            ["bash", "-c", _snippet_54n6v + "\nprintf '%s' \"$_TEXT_VETO_PATTERNS\""],
            capture_output=True, text=True, timeout=15)
        if _extract_54n6v.returncode == 0 and _extract_54n6v.stdout.strip():
            try:
                _patterns_54n6v = _json_54n6v.loads(_extract_54n6v.stdout)
            except Exception as _e_54n6v:
                bad("ga-54n6v: extracted _TEXT_VETO_PATTERNS is not valid JSON: %r (stdout=%r)"
                    % (_e_54n6v, _extract_54n6v.stdout[:300]))
        else:
            bad("ga-54n6v: extracting _TEXT_VETO_PATTERNS from pilot-dispatcher.sh failed "
                "(rc=%s stderr=%r) — is bash/jq available?"
                % (_extract_54n6v.returncode, _extract_54n6v.stderr[:300]))

if _patterns_54n6v is not None and len(_patterns_54n6v) == 0:
    # Distinct from the extraction-FAILED case above (_patterns_54n6v is None,
    # already bad()'d at the point of failure): this is a SUCCESSFUL parse that
    # came back empty. Silently skipping the checks below (the old bare
    # `if _patterns_54n6v:` truthiness check treated [] the same as None) would
    # be exactly the "don't know" collapsing into a quiet non-verdict this
    # self-audit exists to catch — not a real "no vetoes exist" fact.
    bad("ga-54n6v: _TEXT_VETO_PATTERNS parsed successfully but is an EMPTY list — "
        "either pilot-dispatcher.sh really lost all 5 patterns (real regression) "
        "or the extraction anchors captured the wrong slice (harness bug); either "
        "way this must not pass silently")

if _patterns_54n6v:
    ok("extracted %d live _TEXT_VETO_PATTERNS from pilot-dispatcher.sh (%s)"
       % (len(_patterns_54n6v), ", ".join(p["slug"] for p in _patterns_54n6v)))

    def _matches_pattern_54n6v(title, description, p):
        """Mirror _reconcile_text_veto_labels' exact jq semantics (case-insensitive
        test(), title-only scan for field=="title", not_re CANCELS a positive match)
        so this can only fail the same way the real Pilot fails — never stricter,
        never looser."""
        text = title if p.get("field") == "title" else (title + " " + description)
        pos = _re_54n6v.search(p["re"], text, _re_54n6v.IGNORECASE) is not None
        not_re = p.get("not_re") or ""
        neg = bool(not_re) and _re_54n6v.search(not_re, text, _re_54n6v.IGNORECASE) is not None
        return pos and not neg

    # Positive control FIRST: prove the harness can actually catch a violation before
    # trusting it to report a clean bill of health below. A silently-empty pattern
    # list, or a broken _matches_pattern_54n6v, would otherwise make every kind
    # "pass" vacuously — same trap as a test that can never fail.
    _control_hit_54n6v = [p["slug"] for p in _patterns_54n6v
                           if _matches_pattern_54n6v("REPAIR test", "escale com notify \U0001F6A8 -p 5", p)]
    if _control_hit_54n6v == ["compliance-marker-text-pattern"]:
        ok("positive control: a synthetic siren-emoji description IS caught by the "
           "harness (compliance-marker-text-pattern) — the checks below are not vacuous")
    else:
        bad("positive control FAILED: expected the synthetic siren-emoji string to trip "
            "exactly ['compliance-marker-text-pattern'], got %r — the checks below "
            "cannot be trusted until this is fixed" % (_control_hit_54n6v,))

    # Real generated text, per kind — built from the ACTUAL REPAIR_HEADER constant and
    # repair_runbook() function (not a hand-copied approximation), assembled the same
    # way spawn_repair_agent() assembles a repair bead's body (REPAIR_HEADER +
    # repair_runbook(...)) so this exercises the real production strings, not a
    # paraphrase of them. Covers every kind repair_runbook() branches on, including
    # the "gate" default fallback — not just the 3 lines the bead cited (line numbers
    # drift; the two beads that actually got vetoed, ga-wjk8l/ga-5755t, were both
    # "gate-orphan" repairs, a kind the bead's own citation missed).
    _kind_args_54n6v = {
        "pilot":       dict(reason="dolt instability detected", diag_path="/tmp/diag-pilot.txt", dolt_hits=0),
        "gate-loop":   dict(reason="crew/wa/wa-9x8y7", diag_path="/tmp/diag-gate-loop.txt", dolt_hits=0),
        "supervisor":  dict(reason="rig missing path", diag_path="/tmp/diag-supervisor.txt", dolt_hits="/Users/athos/gt/some-rig/.gc/site.toml"),
        "gate-orphan": dict(reason="crew/wa/wa-1234", diag_path="/tmp/diag-gate-orphan.txt", dolt_hits="ga-marker123"),
        "gate":        dict(reason="dolt connection reset", diag_path="/tmp/diag-gate.txt", dolt_hits=7),
    }
    for _kind_54n6v, _kw_54n6v in _kind_args_54n6v.items():
        _title_54n6v = "REPAIR gate-watchdog (%s): %s" % (_kind_54n6v, _kw_54n6v["reason"])
        _desc_54n6v = m.REPAIR_HEADER + m.repair_runbook(
            _kw_54n6v["reason"], _kw_54n6v["diag_path"], _kw_54n6v["dolt_hits"], _kind_54n6v)
        _hits_54n6v = [p["slug"] for p in _patterns_54n6v
                       if _matches_pattern_54n6v(_title_54n6v, _desc_54n6v, p)]
        if not _hits_54n6v:
            ok("kind=%r: generated repair bead text (title+description) trips none of "
               "the %d live veto patterns" % (_kind_54n6v, len(_patterns_54n6v)))
        else:
            bad("kind=%r: generated repair bead text trips %r — this repair bead would "
                "be born invisible to the Pilot, exactly like ga-wjk8l/ga-5755t"
                % (_kind_54n6v, _hits_54n6v))

print("")
print("Results: %d passed, %d failed" % (PASS, FAIL))
if FAIL == 0:
    print("SELFTEST PASS"); sys.exit(0)
print("SELFTEST FAIL"); sys.exit(1)
PY
