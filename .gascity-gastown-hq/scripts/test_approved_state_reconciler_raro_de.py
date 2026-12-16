#!/usr/bin/env python3
"""test_approved_state_reconciler_raro_de.py — ga-blns1af: a rare-finding fix (label `raro-de:*`) waits behind the
features ON PURPOSE (Athos 11/12, ga-dnap4dj: a fix of a rare finding is out of the 160 target, behind the features, and
takes at most 1 of every 4 worker slots), yet approved-state-reconciler mailed "buildable bead <id> starving <N>min —
dispatch failing" for it (15/12 13:5x: wa-2rmxp7, wa-23u8gz, wa-1u72pn, wa-li32s7, wa-638pvz, all P3, 1271-1523 min).

Hermetic: every seam _process_store reaches is stubbed — no bd/gc/git call, no live ledger, and the only file opened is
the pool probes' veto list, pointed at a path that does not exist (measured with a spy on subprocess and open).
The cases here are the reproduction (locked by repro-lock); more cases go in test_approved_state_reconciler_raro_de_bordas.py.

Run: python3 -m pytest scripts/test_approved_state_reconciler_raro_de.py -q --tb=line
"""
from __future__ import annotations

import importlib.util
import subprocess
import types
from pathlib import Path

import pytest

MOD_PATH = Path(__file__).resolve().parent / "approved-state-reconciler.py"

NOW = 1_750_000_000.0   # the fixed epoch of the module's own --selftest
RIG = "/rigs/not-in-the-pool-table"   # no pool mapping → "capacity unknown" → the conservative alarm path, no gc call


def _load_asr():
    # approved-state-reconciler.py has hyphens, so it is loaded by file path (same idiom as test_approved_state_reconciler.py).
    spec = importlib.util.spec_from_file_location("approved_state_reconciler_raro_de", MOD_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


asr = _load_asr()


def bead(bead_id, labels, priority=3):
    """An approved, unassigned, not-in-flight bug: the shape of the five beads the Mayor listed."""
    return {"id": bead_id, "title": "Fix a defect the gate found outside the reviewed bead", "priority": priority,
            "issue_type": "bug", "status": "open", "assignee": "", "labels": labels}


def run_store(monkeypatch, beads, waited_min):
    """One _process_store pass over `beads` as run_cycle would hand them, every one first seen `waited_min` minutes ago
    with the Pilot alive. Returns what left the process: the mails, the notifications and every write."""
    out = types.SimpleNamespace(mail=[], notify=[], writes=[])

    def _sh(args, timeout=20):
        # git → nothing found; anything else → an empty JSON list, the answer the module's --selftest gives
        return subprocess.CompletedProcess(args, 0, "" if args and args[0] == "git" else "[]", "")

    stubs = {
        "_bd_approved": lambda root: beads,
        "_bd_label_add": lambda root, bid, label: out.writes.append(("label_add", bid, label)) or True,
        "_bd_label_remove": lambda root, bid, label: out.writes.append(("label_remove", bid, label)) or True,
        "_bd_comment": lambda root, bid, text: out.writes.append(("comment", bid)) or True,
        "_do_notify": lambda msg, prio: out.notify.append(msg),
        "_do_mail_mayor": lambda subject, body: out.mail.append(subject) or True,
        "_arc_ledger": lambda name, data, *, fail_open=False: None,
        "_write_flow_authority": lambda now, dimension: None,
        "_sh": _sh,
        "_read_pilot_log_lines": lambda: [],
        "_read_pilot_dispatchable_file": lambda: None,   # unstubbed, the alarm body's queue line open()s the live file
        "_bd_has_built_branch": lambda bead_id: False,
        "_bd_branch_stranded": lambda bead_id: None,
        "_pool_probe_vetoes_path": lambda: "/nonexistent/approved-state-reconciler-raro-de/pool-probe-vetoes.sh",
        "_POOL_PROBE_VETOES": None,
        "_POOL_PROBE_VETOES_WARNED": True,
        "DRY_RUN": False,
        "STARVE_MIN": 20,
        "STARVE_MIN_PRI2": 40,
        "STARVE_MIN_PRI3": 120,
    }
    for name, value in stubs.items():
        monkeypatch.setattr(asr, name, value)
    state = {"routed": {}, "alarmed": {}, "flagged": {},
             "first_seen_approved": {b["id"]: NOW - waited_min * 60 for b in beads}}
    out.state = state
    out.counts = asr._process_store(RIG, NOW, state, True, set(), set())
    return out


@pytest.mark.parametrize("waited_min", [1271, 1523])   # the youngest and the oldest of the five alarms of 15/12
def test_a_raro_fix_waiting_behind_the_features_gets_no_dispatch_failing_alarm(monkeypatch, waited_min):
    # control first: the SAME bead without the raro label alarms at this age, so the pass below does reach the alarm
    plain = run_store(monkeypatch, [bead("ga-plain1", ["exec:auto", "story:approved"])], waited_min)
    assert [s for s in plain.mail if "ga-plain1" in s and "dispatch failing" in s], plain.mail

    raro = run_store(monkeypatch, [bead("ga-raro1", ["exec:auto", "story:approved", "raro-de:ga-src1"])], waited_min)
    assert not raro.mail and not raro.notify, (
        f"raro-de:* fix ga-raro1 (P3, waiting {waited_min} min behind the features by design) got the "
        f"dispatch failing alarm: mail={raro.mail} notify={raro.notify}")
    assert "ga-raro1" not in raro.state["alarmed"], raro.state["alarmed"]
