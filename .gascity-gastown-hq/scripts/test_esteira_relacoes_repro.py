#!/usr/bin/env python3
"""Repro of ga-btu250l (slice 1): a hold whose reason has ended, and a split mother whose slices are done,
stay as they are for ever.

THE BUG (Travadas = 264 on 12/12): (3) `blocked-on:X` / `pool:refused:stacked-on-unmerged-X` stay on a bead after X
is closed or merged, so it never comes back to the pool; (6) a mother split into slices (`story:epic-split`) never
closes when every slice is closed and delivered. Nobody takes either off by hand.

THE RULES, seen from the outside: one cycle of approved-state-reconciler.py takes a blocker label off when its bead
is closed (one label per `bd label remove`, which treats extra args as ids), and closes a split mother whose slices
are ALL closed with proof. A blocker still open, or a slice still open, leaves the bead exactly as it is.

This file is LOCKED by repro-lock (a bug bead's reproduction): more cases go in test_esteira_relacoes.py.

    python3 -m pytest scripts/test_esteira_relacoes_repro.py -q
"""
import copy
import importlib.util
import json
import os

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
R = "/nonexistent-store-for-ga-btu250l"          # no such directory: the story:approved loop skips it
NOW = 1_800_000_000.0
MISSING = '{"error": "no issues found matching the provided IDs", "schema_version": 1}'


class FakeBd:
    """A bd with one store per root: (root, args) -> (rc, stdout), the seam the reconciler's steps use.
    Like the real one: `list` hides closed beads unless --status names them, `show` of an unknown id exits 1 with
    an error envelope, and `label remove <id> a b` takes `a` for an id and removes only `b` (the last arg)."""

    def __init__(self, beads, root=R):
        self.stores = {root: {b["id"]: b for b in beads}}
        self.calls = []

    def beads(self, root=R):
        return self.stores[root]

    def __call__(self, root, args):
        args = list(args)
        self.calls.append(args)
        store = self.stores.get(root)
        if store is None:
            return 1, ""
        verb = args[0]
        if verb == "list":
            labels = [args[i + 1] for i, a in enumerate(args) if a == "--label"]
            status = set(args[args.index("--status") + 1].split(",")) if "--status" in args \
                else {"open", "in_progress", "blocked", "deferred"}
            parent = args[args.index("--parent") + 1] if "--parent" in args else None
            rows = [b for b in store.values() if b["status"] in status and all(w in b["labels"] for w in labels)
                    and (parent is None or b.get("parent") == parent)]
            return 0, json.dumps(copy.deepcopy(rows))
        if verb == "show":
            b = store.get(args[1])
            return (0, json.dumps([copy.deepcopy(b)])) if b else (1, MISSING)
        if verb == "label":
            ids, label = args[2:-1], args[-1]
            for i in ids:
                b = store.get(i)
                if b is not None and args[1] == "remove" and label in b["labels"]:
                    b["labels"].remove(label)
            return 0, ""
        if verb == "close":
            b = store.get(args[1])
            if b is None:
                return 1, ""
            b["status"] = "closed"
            return 0, ""
        if verb == "comment":
            return 0, ""
        raise AssertionError("unexpected bd call: %r" % (args,))


def bead(bead_id, status="open", labels=(), issue_type="task", parent=None):
    b = {"id": bead_id, "title": "t " + bead_id, "issue_type": issue_type, "status": status,
         "priority": 1, "labels": list(labels), "metadata": {}}
    if parent:
        b["parent"] = parent
    return b


@pytest.fixture
def arc(monkeypatch):
    spec = importlib.util.spec_from_file_location(
        "arc_under_test_relacoes", os.path.join(HERE, "approved-state-reconciler.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    for name in ("_is_pilot_alive", "_gate_marker_source_beads", "_gate_queue_depth", "_gate_queue_throughput",
                 "_read_pilot_dispatchable", "_read_pilot_sweep_pause_state", "_pilot_cap_evidence"):
        monkeypatch.setattr(m, name, lambda *a, **k: None)
    monkeypatch.setattr(m, "RIG_ROOTS", [R])
    monkeypatch.setattr(m, "DRY_RUN", False)
    monkeypatch.setattr(m, "_bd_approved", None)
    monkeypatch.setattr(m, "_bd_slice_run", None)
    monkeypatch.setattr(m, "_bd_expiry_run", None, raising=False)       # another step's seam, if it is merged
    monkeypatch.setattr(m, "_bd_relacoes_run", None, raising=False)     # the seam the fix adds
    return m


def test_labels_of_a_closed_blocker_come_off(arc):
    held = ["blocked-on:ga-x", "pool:refused:stacked-on-unmerged-ga-x"]
    fake = FakeBd([bead("ga-held", labels=["story:approved"] + held), bead("ga-x", status="closed")])
    arc._bd_relacoes_run = fake
    arc.run_cycle(NOW, {})
    assert fake.beads()["ga-held"]["labels"] == ["story:approved"], \
        "ga-btu250l: the bead still carries %s although ga-x is closed (label NOT removed)" % held


def test_split_mother_whose_slices_are_all_delivered_is_closed(arc):
    done = ["gate:passed", "story:done"]
    fake = FakeBd([bead("ga-mom", labels=["story:epic-split"], issue_type="epic"),
                   bead("ga-mom.1", status="closed", labels=done, parent="ga-mom"),
                   bead("ga-mom.2", status="closed", labels=done, parent="ga-mom")])
    arc._bd_relacoes_run = fake
    arc.run_cycle(NOW, {})
    assert fake.beads()["ga-mom"]["status"] == "closed", \
        "ga-btu250l: the split mother has every slice closed and delivered but was NOT closed"


def test_open_blocker_and_open_slice_leave_everything_as_it_is(arc):
    fake = FakeBd([bead("ga-held", labels=["blocked-on:ga-y"]), bead("ga-y", status="in_progress"),
                   bead("ga-mom", labels=["story:epic-split"], issue_type="epic"),
                   bead("ga-mom.1", status="closed", labels=["gate:passed"], parent="ga-mom"),
                   bead("ga-mom.2", status="open", parent="ga-mom")])
    arc._bd_relacoes_run = fake
    arc.run_cycle(NOW, {})
    assert fake.beads()["ga-held"]["labels"] == ["blocked-on:ga-y"]
    assert fake.beads()["ga-mom"]["status"] == "open"
    assert [c for c in fake.calls if c[0] in ("label", "close", "comment")] == []
