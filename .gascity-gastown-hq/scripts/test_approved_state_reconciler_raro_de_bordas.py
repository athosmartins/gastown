#!/usr/bin/env python3
"""test_approved_state_reconciler_raro_de_bordas.py — ga-blns1af: the edges of the raro-de:* exception in
approved-state-reconciler.py. The reproduction is locked in test_approved_state_reconciler_raro_de.py (repro-lock) and its
harness is reused here; more cases go in THIS file.

Every wait below is a literal, never computed from the constant under test: CEILING is the Mayor's "72 h" of the bead,
written out, so a ceiling that drifts from it fails here instead of following it.

Run: python3 -m pytest scripts/test_approved_state_reconciler_raro_de_bordas.py -q --tb=line
"""
from __future__ import annotations

import importlib.util
from datetime import datetime, timezone

import pytest

from test_approved_state_reconciler_raro_de import MOD_PATH, NOW, RIG, asr, bead, run_store

CEILING = 72 * 60   # minutes
RARO = ["exec:auto", "story:approved", "raro-de:ga-src1"]
PLAIN = ["exec:auto", "story:approved"]
MISSING = object()


def alarms(out, bead_id):
    return [s for s in out.mail if bead_id in s and "dispatch failing" in s]


@pytest.fixture(autouse=True)
def the_default_ceiling(monkeypatch):
    # the env of the machine running the suite must not move the ceiling these cases are written against
    monkeypatch.setattr(asr, "RARO_STARVE_MIN", CEILING)


@pytest.mark.parametrize("waited_min, alarms_now", [(CEILING - 1, False), (CEILING, True), (CEILING + 1, True), (5000, True)])
def test_the_raro_alarm_starts_at_the_ceiling(monkeypatch, waited_min, alarms_now):
    out = run_store(monkeypatch, [bead("ga-raro1", RARO)], waited_min)
    assert bool(alarms(out, "ga-raro1")) == alarms_now, (waited_min, out.mail)


def test_the_ceiling_is_the_knob_not_a_constant(monkeypatch):
    monkeypatch.setattr(asr, "RARO_STARVE_MIN", 600)
    assert not alarms(run_store(monkeypatch, [bead("ga-raro1", RARO)], 500), "ga-raro1")
    assert alarms(run_store(monkeypatch, [bead("ga-raro1", RARO)], 700), "ga-raro1")


@pytest.mark.parametrize("knob", [0, -5])
def test_a_knob_that_is_not_longer_than_the_priority_grace_turns_the_exception_off(monkeypatch, knob):
    # the P3 grace is 120 min (pinned by run_store): inside it nothing alarms, past it a raro fix alarms like a plain bead
    monkeypatch.setattr(asr, "RARO_STARVE_MIN", knob)
    assert not alarms(run_store(monkeypatch, [bead("ga-raro1", RARO)], 100), "ga-raro1")
    assert alarms(run_store(monkeypatch, [bead("ga-raro1", RARO)], 1271), "ga-raro1")


def knob_from_env(monkeypatch, value):
    if value is None:
        monkeypatch.delenv("ARC_RARO_STARVE_MIN", raising=False)
    else:
        monkeypatch.setenv("ARC_RARO_STARVE_MIN", value)
    spec = importlib.util.spec_from_file_location("approved_state_reconciler_raro_de_env", MOD_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)   # a typo in the env must not raise here: the reconciler would not start
    return mod.RARO_STARVE_MIN


@pytest.mark.parametrize("value, want", [(None, CEILING), ("900", 900), (" 900 ", 900), ("", CEILING), ("72h", CEILING)])
def test_the_env_knob_and_what_a_typo_falls_back_to(monkeypatch, value, want):
    assert knob_from_env(monkeypatch, value) == want


@pytest.mark.parametrize("labels, priority, want", [
    (["raro-de:ga-src1"], 3, True), (["raro-de:ga-src1"], 2, True), (["raro-de:ga-src1"], 4, True),
    (["raro-de:ga-src1"], 0, False), (["raro-de:ga-src1"], 1, False),   # raised above the P3 the guard opens it with
    (["raro-de:ga-src1"], None, False), (["raro-de:ga-src1"], "3", False), (["raro-de:ga-src1"], MISSING, False),
    (["raro-de:"], 3, True),   # the Pilot's own test is startswith("raro-de:"): the bare prefix counts there too
    (["story:raro-de:x"], 3, False), (["RARO-DE:x"], 3, False), (["raro-de"], 3, False), (["raro-defeito:x"], 3, False),
    (["raro:de:x"], 3, False), ([], 3, False), (7, 3, False), (None, 3, False), ({"raro-de:x": 1}, 3, False),
])
def test_what_counts_as_a_raro_fix(labels, priority, want):
    b = {"id": "ga-x", "labels": labels}
    if priority is not MISSING:
        b["priority"] = priority
    assert asr._is_raro_fix(b) is want, (labels, priority)


@pytest.mark.parametrize("priority", [2, 3, 4])
def test_a_raro_fix_of_priority_2_to_4_waits_in_grace(monkeypatch, priority):
    out = run_store(monkeypatch, [bead("ga-raro1", RARO, priority)], 1271)
    assert not out.mail and not out.notify, (priority, out.mail)


@pytest.mark.parametrize("labels, priority", [
    (RARO, 0), (RARO, 1),
    (["exec:auto", "story:approved", "story:raro-de:x"], 3), (["exec:auto", "story:approved", "raro-de"], 3),
    (7, 3),   # labels the module cannot read read as none: no label, no exception
])
def test_what_is_not_a_raro_fix_still_alarms(monkeypatch, labels, priority):
    out = run_store(monkeypatch, [bead("ga-x1", labels, priority)], 1271)
    assert alarms(out, "ga-x1"), (labels, priority, out.mail)


def test_past_the_ceiling_a_raro_fix_is_judged_like_any_other_bead(monkeypatch):
    # the exception delays the alarm, it does not skip the checks below it: a parked signal still silences the bead
    parked = bead("ga-raro1", RARO + ["next-action:mayor"])
    assert not alarms(run_store(monkeypatch, [parked], 5000), "ga-raro1")
    assert alarms(run_store(monkeypatch, [bead("ga-raro2", RARO)], 5000), "ga-raro2")


def test_the_wait_clock_keeps_running_while_the_bead_is_in_grace(monkeypatch):
    first = run_store(monkeypatch, [bead("ga-raro1", RARO)], 1271)
    assert not first.mail and first.state["first_seen_approved"]["ga-raro1"] == NOW - 1271 * 60
    # the same state 4000 min later (the stubs are still in place): the wait counts from the first sighting, 5271 min now
    asr._process_store(RIG, NOW + 4000 * 60, first.state, True, set(), set())
    assert alarms(first, "ga-raro1"), first.mail


def test_a_raro_fix_released_from_its_blocker_waits_from_the_release(monkeypatch, capsys):
    # first seen 5000 min ago (past the ceiling), but the blocker it waited for closed 1000 min ago: the wait counts from there
    b = bead("ga-raro1", RARO)
    b["dependencies"] = [{"type": "blocks", "depends_on_id": "ga-blk1"}]
    closed_at = datetime.fromtimestamp(NOW - 1000 * 60, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    monkeypatch.setattr(asr, "_bd_blocker_rows", lambda root, bead_id: [
        {"id": "ga-blk1", "status": "closed", "closed_at": closed_at, "dependency_type": "blocks"}])
    out = run_store(monkeypatch, [b], 5000)
    assert not alarms(out, "ga-raro1"), out.mail
    assert "released 1000.0min ago < STARVE_MIN=4320 (priority=3, raro-de:* fix" in capsys.readouterr().out


def test_the_grace_log_line_says_why_and_the_plain_one_is_unchanged(monkeypatch, capsys):
    run_store(monkeypatch, [bead("ga-raro1", RARO)], 1271)
    run_store(monkeypatch, [bead("ga-plain1", PLAIN)], 100)
    log = capsys.readouterr().out
    assert ("ga-raro1: no signal, not flowing, first-seen-approved=1271.0min < STARVE_MIN=4320 "
            "(priority=3, raro-de:* fix: waits behind the features by design, ARC_RARO_STARVE_MIN) — grace") in log
    assert "ga-plain1: no signal, not flowing, first-seen-approved=100.0min < STARVE_MIN=120 (priority=3) — grace" in log


def alarm_bodies(monkeypatch, b, age_min):
    sent = []
    for name, value in {
        "_do_notify": lambda msg, prio: None,
        "_do_mail_mayor": lambda subject, body: sent.append(body) or True,
        "_arc_ledger": lambda name, data, *, fail_open=False: None,
        "_write_flow_authority": lambda now, dimension: None,
        "_read_pilot_log_lines": lambda: [],
        "_read_pilot_dispatchable_file": lambda: None,
        "DRY_RUN": False,
    }.items():
        monkeypatch.setattr(asr, name, value)
    asr._alarm_starving(RIG, b, age_min, NOW, {})
    return sent


def test_the_alarm_body_of_a_raro_fix_says_what_it_is(monkeypatch):
    monkeypatch.setattr(asr, "RARO_STARVE_MIN", 5555)
    (raro_body,) = alarm_bodies(monkeypatch, bead("ga-raro1", RARO), 6000)
    assert "Raro fix (label raro-de:*)" in raro_body and "ga-dnap4dj" in raro_body
    assert "ARC_RARO_STARVE_MIN=5555min" in raro_body   # the knob's value, not a number written into the text
    doc = "docs/runbooks/pilot-raro-cap.md"
    assert doc in raro_body and (MOD_PATH.parent.parent / doc).is_file()   # the pointer in the mail leads somewhere
    for kept in (bead("ga-plain1", PLAIN), bead("ga-urgent0", RARO, 0)):   # a plain bead and an urgent raro: no raro line
        (body,) = alarm_bodies(monkeypatch, kept, 6000)
        assert "Raro fix" not in body and "ARC_RARO_STARVE_MIN" not in body, kept["id"]
