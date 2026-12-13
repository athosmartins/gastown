#!/usr/bin/env python3
"""ga-n4iqmbp: matrix for the `pilot:no-auto-dispatch` expiry (no_auto_dispatch_expiry.py + its reconciler step).
The bug's own repro (test_no_auto_dispatch_expiry_repro.py) is locked by repro-lock; this file is the rest.

    python3 -m pytest scripts/test_no_auto_dispatch_expiry.py -q
"""
import importlib.util
import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import no_auto_dispatch_expiry as nade  # noqa: E402
from test_no_auto_dispatch_expiry_repro import (  # noqa: E402,F401  (`arc` is a fixture: pytest finds it here)
    FakeBd as _Base, LABEL, NOW, R, arc, bead as _bead)

H = 3600
_ABSENT = object()


class FakeBd(_Base):
    """The repro's one-store bd plus the failure modes of this matrix. `fail(root, args)` -> False (serve it),
    True (rc 1) or a (rc, stdout) tuple; `lie` answers every update rc 0 without writing; `on_show(beads, id)`
    runs before a show (a race). A raw `events` value is served as is (the base fake would int() it)."""

    def __init__(self, beads, events, fail=None, lie=False, on_show=None):
        super().__init__(beads, events)
        self.fail, self.lie, self.on_show, self.sql_queries = fail, lie, on_show, []

    def writes(self):
        return [c for c in self.calls if c[0] in ("update", "label", "comment")]

    def __call__(self, root, args):
        args = list(args)
        bad = self.fail and self.fail(root, args)
        if bad:
            self.calls.append(args)
            return bad if isinstance(bad, tuple) else (1, "")
        if args[0] == "update" and self.lie:
            self.calls.append(args)
            return 0, ""
        if args[0] == "sql":
            self.calls.append(args)
            self.sql_queries.append(args[-1])
            return 0, json.dumps([{"issue_id": i, "ts": str(t)} for i, t in self.events.items()
                                  if "'%s'" % i in args[-1]])
        if args[0] == "show" and self.on_show:
            self.on_show(self.beads, args[1])
        return super().__call__(root, args)


def bead(bead_id, labels=(), title=None, parent=None, **kw):
    b = _bead(bead_id, labels, **kw)
    b.update({"title": title} if title else {})
    b.update({"parent": parent} if parent else {})
    return b


def kid(bead_id, parent, status="open"):
    return dict(bead(bead_id, parent=parent, status=status), labels=[])


def run(fake, **kw):
    return nade.sweep([R], fake, **dict({"now": NOW, "log": lambda m: None}, **kw))


def aged(bead_obj, hours):
    return FakeBd([bead_obj], {bead_obj["id"]: NOW - hours * H})


# ── (a) back to the pool ──────────────────────────────────────────────────────
def test_25h_no_owner_returns_to_the_pool_in_the_safe_order():
    fake = aged(bead("ga-a"), 25)
    c = run(fake)
    assert c["returned"] == 1
    labels = fake.beads["ga-a"]["labels"]
    assert LABEL not in labels and "exec:auto" in labels and "story:approved" in labels
    verbs = [(c_[0], tuple(a for a in c_ if a.startswith("--"))) for c_ in fake.writes()]
    assert verbs == [("update", ("--add-label", "--add-label")), ("update", ("--remove-label",)), ("comment", ())]
    assert "expirou (24 h sem dono)" in fake.comments[0][1]       # the comment is LAST: a failure midway never duplicates it


@pytest.mark.parametrize("hours,expires", [(23.99, False), (24.0, True), (24.01, True)])
def test_the_24h_threshold(hours, expires):
    fake = aged(bead("ga-t"), hours)
    c = run(fake)
    assert (c["returned"] == 1) is expires and (c["young"] == 1) is (not expires)
    assert (LABEL not in fake.beads["ga-t"]["labels"]) is expires and bool(fake.writes()) is expires


def test_the_event_query_takes_the_newest_label_and_takes_the_time_zone_skew_out():
    # the server zone is SYSTEM (UTC-3) while created_at is UTC: a bare UNIX_TIMESTAMP(created_at) reads 25 h as 22 h
    fake = aged(bead("ga-re"), 2)
    c = run(fake)
    q = fake.sql_queries[0]
    assert c["young"] == 1 and fake.writes() == []
    assert "MAX(" in q and "GROUP BY issue_id" in q and "event_type='label_added'" in q
    assert "UNIX_TIMESTAMP(UTC_TIMESTAMP())" in q and "UNIX_TIMESTAMP(NOW())" in q


@pytest.mark.parametrize("t", ["bug", "feature", "task", "chore"])
def test_code_types_return_to_the_pool(t):
    assert run(aged(bead("ga-t", issue_type=t), 30))["returned"] == 1


# ── the stays ─────────────────────────────────────────────────────────────────
def test_live_owner_stays_and_costs_no_event_read():
    fake = aged(bead("ga-own", assignee="thies-wa"), 100)
    c = run(fake)
    assert c["com_dono"] == 1 and c["returned"] == 0 and fake.writes() == [] and fake.sql_queries == []


@pytest.mark.parametrize("reason", sorted(nade.PARK_REASONS))
def test_park_reason_from_the_closed_vocabulary_never_expires(reason):
    fake = aged(bead("ga-pr", ["pilot:park-reason:" + reason]), 25)
    c = run(fake)
    assert c["park_reason"] == 1 and fake.writes() == [] and LABEL in fake.beads["ga-pr"]["labels"]


def test_an_unknown_park_reason_value_does_not_protect():
    assert run(aged(bead("ga-unk", ["pilot:park-reason:porque-sim"]), 25))["returned"] == 1


@pytest.mark.parametrize("label", [
    "next-action:mayor", "aguarda:athos", "exec:manual", "waiting-on:janela-engine", "blocked-on:wa-x",
    "needs:engine-window", "ctx:thin", "gate:queued", "story:in-flight", "pilot:dispatched", "needs-human",
    "on-device", "pilot:held-until:1900000000", "pilot:refused-reason:umbrella", "gt:rig",
])
def test_someone_elses_move_stays_and_nothing_is_written(label):
    fake = aged(bead("ga-o", [label]), 100)
    c = run(fake)
    assert c["outro_dono"] == 1 and c["returned"] == 0 and c["escalated"] == 0 and fake.writes() == []


# ── (b) the question ──────────────────────────────────────────────────────────
@pytest.mark.parametrize("b,why", [
    (bead("ga-b", issue_type="epic"), "epic"),
    (bead("ga-b", title="EPIC: tudo"), "epic"),
    (bead("ga-b", ["story:epic"]), "epic"),
    (bead("ga-b", issue_type="ops"), "ops"),
    (bead("ga-b", ["gate:passed"]), "gate:passed"),
    (bead("ga-b", ["story:done"]), "story:done"),
    (bead("ga-b", ["scope:needs-review"]), "scope:needs-review"),
    (bead("ga-b", ["story:quantico"]), "story:quantico"),
])
def test_not_code_work_asks_the_mayor_once(b, why):
    fake = aged(b, 30)
    c = run(fake)
    assert c["escalated"] == 1 and c["returned"] == 0
    labels = fake.beads["ga-b"]["labels"]
    assert LABEL in labels and "next-action:mayor" in labels            # (b) never takes the veto label off
    assert "exec:auto" not in labels and "story:approved" not in labels
    assert len(fake.comments) == 1 and why in fake.comments[0][1]
    assert fake.beads["ga-b"]["metadata"][nade.ESCALATED_KEY] == str(int(NOW - 30 * H))


def test_open_children_ask_the_mayor_closed_children_do_not():
    fake = FakeBd([bead("ga-p"), kid("ga-p.1", "ga-p"), kid("ga-p.2", "ga-p", "closed")], {"ga-p": NOW - 30 * H})
    c = run(fake)
    assert c["escalated"] == 1 and "ga-p.1" in fake.comments[0][1]
    fake2 = FakeBd([bead("ga-q"), kid("ga-q.1", "ga-q", "closed")], {"ga-q": NOW - 30 * H})
    assert run(fake2)["returned"] == 1


@pytest.mark.parametrize("shift,asked_again", [(-1, False), (0, False), (-2, True), (1, True)])
def test_a_stamp_written_before_ga_l59yjxw_is_one_second_lower_and_still_counts_as_asked(shift, asked_again):
    # the old query kept a sub-second part in the skew, so the stamps already on beads are label epoch - 1; a stamp two
    # seconds off (or ahead) is another parking
    fake = aged(bead("ga-lg", issue_type="epic"), 30)
    fake.beads["ga-lg"]["metadata"][nade.ESCALATED_KEY] = str(int(NOW - 30 * H) + shift)
    c = run(fake)
    assert (c["escalated"] == 1) is asked_again and (c["already_escalated"] == 1) is (not asked_again)
    assert len(fake.comments) == (1 if asked_again else 0)


@pytest.mark.parametrize("meta", [None, "x", ["a"], {}, {nade.ESCALATED_KEY: ""}])
def test_without_a_readable_stamp_the_bead_counts_as_not_asked(meta):
    # vazio e ilegível dão o mesmo resultado AQUI de propósito: uma cópia a mais da pergunta, nunca silêncio
    assert nade._already_asked(meta, NOW - 30 * H) is False


def test_the_question_is_asked_once_per_parking_not_every_cycle():
    fake = aged(bead("ga-d", issue_type="epic"), 30)
    assert run(fake)["escalated"] == 1
    fake.beads["ga-d"]["labels"].remove("next-action:mayor")   # the Mayor answered and left the veto label: same parking
    c = run(fake)
    assert c["already_escalated"] == 1 and c["escalated"] == 0 and len(fake.comments) == 1
    fake.events["ga-d"] = NOW - 25 * H                         # a NEW parking (newer label_added) is a new question
    assert run(fake)["escalated"] == 1 and len(fake.comments) == 2


# ── não verificado: nothing is written, and it is counted ─────────────────────
@pytest.mark.parametrize("raw", [_ABSENT, "abc", "", None, "nan", "-5", "0", str(NOW + 3 * H)])
def test_a_label_time_that_is_missing_or_not_trustworthy_is_nao_verificado(raw):
    fake = FakeBd([bead("ga-bad")], {} if raw is _ABSENT else {"ga-bad": raw})
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["returned"] == 0
    assert fake.writes() == []


@pytest.mark.parametrize("field,value", [("labels", LABEL), ("assignee", {"name": "x"}), ("issue_type", _ABSENT)])
def test_an_unreadable_or_missing_field_is_nao_verificado(field, value):
    b = bead("ga-f")
    b.pop(field) if value is _ABSENT else b.update({field: value})
    fake = FakeBd([b], {"ga-f": NOW - 30 * H})
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["returned"] == 0 and c["escalated"] == 0 and fake.writes() == []


@pytest.mark.parametrize("fail", [
    lambda r, a: a[0] == "sql",                                              # the event query fails
    lambda r, a: (0, "ERROR 1105: nope") if a[0] == "sql" else False,        # it answers with something that is not JSON
    lambda r, a: a[0] == "list" and "--parent" in a,                         # the children read fails
    lambda r, a: a[0] == "show",                                             # the re-read before the write fails
])
def test_a_failed_or_garbled_read_is_nao_verificado_never_the_empty_answer(fail):
    fake = FakeBd([bead("ga-k")], {"ga-k": NOW - 30 * H}, fail=fail)
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["returned"] == 0 and fake.writes() == []


@pytest.mark.parametrize("answer", [True, (0, '[{"id": "ga-c", "labels": [corrupt')])
def test_an_unreadable_list_skips_that_store_counts_it_and_the_next_store_still_runs(answer):
    fake = FakeBd([bead("ga-good")], {"ga-good": NOW - 30 * H},
                  fail=lambda root, args: answer if root == "/bad" else False)
    c = nade.sweep(["/bad", R], fake, now=NOW, log=lambda m: None)
    assert c["stores_unreadable"] == 1 and c["stores"] == 1 and c["returned"] == 1


def test_parse_json_reads_behind_a_warning_line_and_corrupt_output_is_never_an_empty_list():
    assert nade.parse_json('warning: stale cache\n[{"id": "ga-w"}]') == [{"id": "ga-w"}]
    for out in ("garbage that is not json", 'warning: x\n[{"id": "ga-t", truncated', "", None):
        with pytest.raises(nade._Unreadable):
            nade.parse_json(out)


def test_an_id_that_could_not_be_quoted_safely_never_reaches_the_sql():
    evil = "ga-x' OR '1'='1"
    fake = FakeBd([bead(evil)], {evil: NOW - 30 * H})
    c = run(fake)
    assert c["nao_verificado"] == 1 and fake.sql_queries == [] and fake.writes() == []


# ── writes that fail or lie, and races ────────────────────────────────────────
@pytest.mark.parametrize("kw", [
    {"fail": lambda r, a: a[0] == "update"},
    {"fail": lambda r, a: a[0] == "update" and "--remove-label" in a},
    {"lie": True},
])
def test_a_write_that_fails_or_lies_leaves_it_parked_uncommented_and_not_reported_returned(kw):
    fake = FakeBd([bead("ga-w")], {"ga-w": NOW - 30 * H}, **kw)
    c = run(fake)
    assert c["write_failed"] == 1 and c["returned"] == 0 and fake.comments == []
    assert LABEL in fake.beads["ga-w"]["labels"]


def test_a_comment_that_fails_after_the_return_is_counted_never_swallowed():
    fake = FakeBd([bead("ga-c")], {"ga-c": NOW - 30 * H}, fail=lambda r, a: a[0] == "comment")
    c = run(fake)
    assert c["returned"] == 1 and c["comment_failed"] == 1 and c["write_failed"] == 0       # back in the pool, trace missing
    assert LABEL not in fake.beads["ga-c"]["labels"]


def test_a_question_whose_comment_fails_leaves_no_label_and_no_stamp_so_the_next_cycle_asks():
    state = {"fail": True}
    fake = FakeBd([bead("ga-q", issue_type="epic")], {"ga-q": NOW - 30 * H},
                  fail=lambda root, args: state["fail"] and args[0] == "comment")
    c = run(fake)
    assert c["write_failed"] == 1 and c["escalated"] == 0
    assert "next-action:mayor" not in fake.beads["ga-q"]["labels"] and nade.ESCALATED_KEY not in fake.beads["ga-q"]["metadata"]
    state["fail"] = False                                  # the question was never asked, so the next cycle asks it
    c = run(fake)
    assert c["escalated"] == 1 and c["already_escalated"] == 0 and len(fake.comments) == 1


@pytest.mark.parametrize("lost", ["exec:auto", "story:approved"])
def test_a_label_that_the_write_reported_but_did_not_land_is_not_reported_returned(lost):
    def drop(beads, bid):                                  # before every show: the re-read has no `lost` label yet, the read-back does
        beads[bid]["labels"] = [lab for lab in beads[bid]["labels"] if lab != lost]
    c = run(FakeBd([bead("ga-nl")], {"ga-nl": NOW - 30 * H}, on_show=drop))
    assert c["write_failed"] == 1 and c["returned"] == 0


def test_a_question_whose_label_write_lies_is_not_reported_asked():
    fake = FakeBd([bead("ga-l", issue_type="epic")], {"ga-l": NOW - 30 * H}, lie=True)
    c = run(fake)
    assert c["write_failed"] == 1 and c["escalated"] == 0 and "next-action:mayor" not in fake.beads["ga-l"]["labels"]


@pytest.mark.parametrize("b", [bead("ga-rb"), bead("ga-rb", issue_type="epic")])
def test_a_read_back_that_fails_is_never_reported_done(b):
    shows = []

    def fail(root, args):
        if args[0] != "show":
            return False
        shows.append(args)
        return len(shows) > 1                              # the re-read before the writes answers, the read-back does not
    c = run(FakeBd([b], {"ga-rb": NOW - 30 * H}, fail=fail))
    assert c["write_failed"] == 1 and c["returned"] == 0 and c["escalated"] == 0


def test_a_label_write_that_fails_after_the_comment_is_retried_next_cycle_and_never_silenced():
    state = {"fail": True}
    fake = FakeBd([bead("ga-q", issue_type="epic")], {"ga-q": NOW - 30 * H},
                  fail=lambda root, args: state["fail"] and args[0] == "update")
    assert run(fake)["write_failed"] == 1 and len(fake.comments) == 1       # the comment goes first: it is there, the label is not
    state["fail"] = False
    assert run(fake)["escalated"] == 1 and len(fake.comments) == 2          # asked again (one more copy), never "already asked"


@pytest.mark.parametrize("appears", [
    lambda beads, bid: beads[bid].update(assignee="wa-worker-adhoc-1"),
    lambda beads, bid: beads[bid]["labels"].append("pilot:park-reason:hardware"),
    lambda beads, bid: beads[bid]["labels"].append("gate:passed"),          # it stopped being code work: no exec:auto for it
])
def test_an_owner_a_park_reason_or_a_gate_pass_that_appears_between_list_and_write_wins(appears):
    fake = FakeBd([bead("ga-race")], {"ga-race": NOW - 30 * H}, on_show=appears)
    c = run(fake)
    assert c["race_skipped"] == 1 and c["returned"] == 0 and fake.writes() == []


def test_a_re_read_that_lost_the_issue_type_is_nao_verificado_not_a_crash():
    fake = FakeBd([bead("ga-nt")], {"ga-nt": NOW - 30 * H}, on_show=lambda beads, bid: beads[bid].pop("issue_type"))
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["returned"] == 0 and fake.writes() == []


# ── dry-run and the cap ───────────────────────────────────────────────────────
def test_dry_run_writes_nothing_and_says_what_it_would_do():
    fake = FakeBd([bead("ga-r"), bead("ga-e", issue_type="epic")], {"ga-r": NOW - 30 * H, "ga-e": NOW - 30 * H})
    c = run(fake, dry_run=True)
    assert c["would_return"] == 1 and c["would_escalate"] == 1 and c["returned"] == 0 and c["escalated"] == 0
    assert fake.writes() == [] and "would_return=1" in nade.summary_line(c)


@pytest.mark.parametrize("world,rc", [
    (FakeBd([], {}), 0),
    (FakeBd([bead("ga-x")], {}), 3),                          # a parked bead with no label_added event: not verified
    (FakeBd([], {}, fail=lambda r, a: True), 3),              # the list itself failed: a blind store
])
def test_the_audit_exits_nonzero_when_part_of_the_world_could_not_be_read(monkeypatch, world, rc):
    monkeypatch.setattr(nade, "real_bd", world)
    assert nade._main(["--audit", "--root", R]) == rc


def test_the_cap_bounds_the_writes_of_one_pass_but_not_a_dry_run_audit():
    beads = [bead("ga-m%d" % i) for i in range(5)]
    fake = FakeBd(beads, {b["id"]: NOW - 30 * H for b in beads})
    assert run(fake, dry_run=True, max_fixes=2)["would_return"] == 5
    c = run(fake, max_fixes=2)
    assert c["returned"] == 2 and c["deferred"] == 3
    assert sum(1 for call in fake.calls if call[0] == "list" and "--parent" in call) == 5 + 2   # a deferred bead: no read


# ── the reconciler's step (the `arc` fixture is the repro's) ──────────────────
def test_the_step_is_wired_into_run_cycle(arc):
    fake = aged(bead("ga-w"), 30)
    arc._bd_expiry_run = fake
    arc.run_cycle(NOW, {})
    assert LABEL not in fake.beads["ga-w"]["labels"]


@pytest.mark.parametrize("attr,value", [("NO_AUTO_DISPATCH_EXPIRY_ENABLED", False), ("DRY_RUN", True)])
def test_the_kill_switch_and_the_reconciler_dry_run_both_stop_the_writes(arc, monkeypatch, attr, value):
    monkeypatch.setattr(arc, attr, value)
    fake = aged(bead("ga-ks"), 30)
    arc._bd_expiry_run = fake
    arc.run_cycle(NOW, {})
    assert fake.writes() == [] and LABEL in fake.beads["ga-ks"]["labels"]


def test_the_hermetic_selftest_world_never_reaches_a_live_bd(arc, monkeypatch):
    # --selftest stubs `_bd_approved` and has no seam of its own: the step must stay out (no subprocess at all)
    monkeypatch.setattr(arc, "_bd_approved", lambda *a, **k: None)
    monkeypatch.setattr(nade, "real_bd", lambda *a, **k: pytest.fail("a live bd call from the hermetic world"))
    assert arc._sweep_no_auto_dispatch_expiry(NOW) is None


def test_a_crash_in_the_step_does_not_stop_the_cycle(arc, monkeypatch, capsys):
    def boom(*a, **k):
        raise RuntimeError("kaboom")
    monkeypatch.setattr(nade, "sweep", boom)
    arc._bd_expiry_run = aged(bead("ga-cr"), 30)
    assert arc.run_cycle(NOW, {}) == (0, 0, 0)
    out = capsys.readouterr()
    assert "no-auto-dispatch expiry step UNEXPECTED ERROR (fail-open)" in (out.out + out.err)


def test_a_typo_in_the_max_fixes_env_does_not_stop_the_reconciler_at_import(monkeypatch):
    monkeypatch.setenv("ARC_NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES", "dez")
    spec = importlib.util.spec_from_file_location("arc_env_typo", os.path.join(HERE, "approved-state-reconciler.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    assert m.NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES == nade.DEFAULT_MAX_FIXES
