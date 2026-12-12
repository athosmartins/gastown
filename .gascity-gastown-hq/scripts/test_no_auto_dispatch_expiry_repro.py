#!/usr/bin/env python3
"""Repro of ga-n4iqmbp: `pilot:no-auto-dispatch` with no owner never expires.

THE BUG (measured 12/12, Painel Travadas = 264): any worker, dog or crew parks a bead with
`pilot:no-auto-dispatch` (a refusal, "no code to write", a reclaim, a pending decision) and NOTHING
takes the label off again. 92 of them in Dec/2026, 46 by wa-worker; the bead sits in Travadas until a
human triages it by hand.

THE RULE the bead asks for, seen from the outside: one cycle of approved-state-reconciler.py finds an
open bead that carries the label for more than 24 h, with no assignee, with code to write and no sign
that someone else owns the next move, and gives it back to the pool (the label off, exec:auto and
story:approved on). A bead parked for less than 24 h, or that has an owner, stays exactly as it is.

This file is LOCKED by repro-lock (a bug bead's reproduction): more cases go in
test_no_auto_dispatch_expiry.py.

    python3 -m pytest scripts/test_no_auto_dispatch_expiry_repro.py -q
"""
import importlib.util
import json
import os

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
R = "/nonexistent-store-for-ga-n4iqmbp"          # no such directory: the story:approved loop skips it
NOW = 1_800_000_000.0
LABEL = "pilot:no-auto-dispatch"


class FakeBd:
    """A one-store bd: (root, args) -> (rc, stdout), the seam the reconciler's steps use.
    events = {bead id: epoch seconds at which LABEL was last added}."""

    def __init__(self, beads, events):
        self.beads = {b["id"]: b for b in beads}
        self.events = dict(events)
        self.calls = []
        self.comments = []

    def __call__(self, root, args):
        args = list(args)
        self.calls.append(args)
        verb = args[0]
        if verb == "list":
            want_labels = [args[i + 1] for i, a in enumerate(args) if a in ("--label", "-l")]
            want_status = set(args[args.index("--status") + 1].split(",")) if "--status" in args else None
            parent = args[args.index("--parent") + 1] if "--parent" in args else None
            rows = [b for b in self.beads.values()
                    if all(w in b.get("labels", []) for w in want_labels)
                    and (want_status is None or b.get("status", "open") in want_status)
                    and (parent is None or b.get("parent") == parent)]
            return 0, json.dumps(rows)
        if verb == "show":
            b = self.beads.get(args[1])
            return 0, json.dumps([b] if b else [])
        if verb == "sql":
            query = args[-1]
            if "events" not in query:
                return 1, ""
            rows = [{"issue_id": i, "ts": str(int(t))} for i, t in self.events.items() if "'%s'" % i in query]
            return 0, json.dumps(rows)
        if verb == "update":
            b = self.beads.get(args[1])
            if b is None:
                return 1, ""
            if "--if-assignee" in args and (b.get("assignee") or "") != args[args.index("--if-assignee") + 1]:
                return 13, ""
            for i, a in enumerate(args):
                if a == "--add-label" and args[i + 1] not in b["labels"]:
                    b["labels"].append(args[i + 1])
                elif a == "--remove-label" and args[i + 1] in b["labels"]:
                    b["labels"].remove(args[i + 1])
                elif a == "--set-metadata":
                    k, _, v = args[i + 1].partition("=")
                    b.setdefault("metadata", {})[k] = v
            return 0, ""
        if verb == "label":
            b = self.beads.get(args[2])
            if b is None:
                return 1, ""
            for lab in args[3:]:
                if args[1] == "add" and lab not in b["labels"]:
                    b["labels"].append(lab)
                elif args[1] == "remove" and lab in b["labels"]:
                    b["labels"].remove(lab)
            return 0, ""
        if verb == "comment":
            self.comments.append((args[1], args[2] if len(args) > 2 else ""))
            return 0, ""
        raise AssertionError("unexpected bd call: %r" % (args,))


def bead(bead_id, labels=(), issue_type="bug", assignee="", status="open"):
    b = {"id": bead_id, "title": "t " + bead_id, "issue_type": issue_type, "status": status,
         "priority": 1, "labels": [LABEL] + list(labels), "metadata": {}}
    if assignee:
        b["assignee"] = assignee
    return b


@pytest.fixture
def arc(monkeypatch):
    spec = importlib.util.spec_from_file_location(
        "arc_under_test_expiry", os.path.join(HERE, "approved-state-reconciler.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    for name in ("_is_pilot_alive", "_gate_marker_source_beads", "_gate_queue_depth", "_gate_queue_throughput",
                 "_read_pilot_dispatchable", "_read_pilot_sweep_pause_state", "_pilot_cap_evidence"):
        monkeypatch.setattr(m, name, lambda *a, **k: None)
    monkeypatch.setattr(m, "RIG_ROOTS", [R])
    monkeypatch.setattr(m, "DRY_RUN", False)
    monkeypatch.setattr(m, "_bd_approved", None)
    monkeypatch.setattr(m, "_bd_slice_run", None)
    monkeypatch.setattr(m, "_bd_expiry_run", None, raising=False)   # the seam the fix adds
    return m


def test_parked_25h_with_no_owner_goes_back_to_the_pool(arc):
    fake = FakeBd([bead("ga-parked")], {"ga-parked": NOW - 25 * 3600})
    arc._bd_expiry_run = fake
    arc.run_cycle(NOW, {})
    labels = fake.beads["ga-parked"]["labels"]
    assert LABEL not in labels, "ga-n4iqmbp: parked 25 h with no owner was NOT returned to the pool"
    assert "exec:auto" in labels and "story:approved" in labels


def test_parked_23h_stays_parked(arc):
    fake = FakeBd([bead("ga-young")], {"ga-young": NOW - 23 * 3600})
    arc._bd_expiry_run = fake
    arc.run_cycle(NOW, {})
    assert LABEL in fake.beads["ga-young"]["labels"]
    assert [c for c in fake.calls if c[0] in ("update", "label", "comment")] == []


def test_parked_25h_with_a_live_owner_stays_parked(arc):
    fake = FakeBd([bead("ga-owned", assignee="thies-wa")], {"ga-owned": NOW - 25 * 3600})
    arc._bd_expiry_run = fake
    arc.run_cycle(NOW, {})
    assert LABEL in fake.beads["ga-owned"]["labels"]
    assert [c for c in fake.calls if c[0] in ("update", "label", "comment")] == []
