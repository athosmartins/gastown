#!/usr/bin/env python3
"""ga-btu250l slice 1 (esteira_relacoes.py): the matrix behind the locked repro (test_esteira_relacoes_repro.py, which
also owns the FakeBd these cases share).

    python3 -m pytest scripts/test_esteira_relacoes.py -q
"""
import importlib.util
import json
import os
import subprocess
from types import SimpleNamespace
from unittest import mock

import pytest

import esteira_relacoes as er
from test_esteira_relacoes_repro import FakeBd, bead, R, NOW, arc  # noqa: F401  (arc is a fixture)

DONE = ["gate:passed", "story:done"]
HELD = "blocked-on:ga-x"
GARBAGE = [None, (1, ""), (0, "{not json"), (0, '{"error": "boom"}'), (0, "[]"), (0, '[{"id": "ga-other"}]'),
           (1, '[{"id": "ga-x", "status": "closed"}]')]                      # the record is there but bd said it failed


def labels(fake, bid):
    return fake.beads()[bid]["labels"]


def writes(fake):
    return [c for c in fake.calls if c[0] in ("label", "close", "comment")]


def flaky(fake, match, answer):
    """A bd that answers `answer` ((rc, stdout) or None) to every call `match` accepts, and is `fake` otherwise;
    `.seen` has every call it got, the intercepted ones too."""
    def bd(root, args):
        bd.seen.append(list(args))
        return answer if match(list(args)) else fake(root, args)
    bd.seen = []
    return bd


def held(blocker=None, **kw):
    return FakeBd([bead("ga-held", labels=["story:approved", HELD], **kw), blocker or bead("ga-x", status="closed")])


def mom(assignee=None, labels=(), **kw):
    b = bead("ga-mom", labels=["story:epic-split"] + list(labels), issue_type="epic", **kw)
    if assignee:
        b["assignee"] = assignee
    return b


def kid(n, status="closed", labels=DONE):
    return bead("ga-mom.%d" % n, status=status, labels=list(labels), parent="ga-mom")


@pytest.mark.parametrize("blocker, gone", [
    (bead("ga-x", status="closed"), True),
    (bead("ga-x", labels=["gate:passed", "delivery:partial"]), True),                     # merged and still open
    (bead("ga-x", labels=["gate:passed", "delivery:close-retry-exhausted"]), True),
    (bead("ga-x", labels=["delivery:close-retry-exhausted"]), False),                     # no gate:passed: no proof (wa-mhtcn4)
    (bead("ga-x", labels=["gate:passed"]), False),
    (bead("ga-x", labels=["delivery:partial"]), False),
    (bead("ga-x", status="in_progress"), False),
    (bead("ga-x", status="deferred", labels=DONE[:1]), False),
])
def test_blocker_state_decides(blocker, gone):
    fake = held(blocker=blocker)
    c = er.sweep([R], fake)
    assert (HELD not in labels(fake, "ga-held")) is gone
    assert c["refs_done" if gone else "refs_pending"] == 1 and c["labels_removed"] == int(gone)


def test_one_label_per_call_one_comment_and_only_the_done_blocker():
    fake = FakeBd([bead("ga-held", labels=[HELD, "blocked-on:ga-y", "pool:refused:stacked-on-unmerged-ga-x"]),
                   bead("ga-x", status="closed"), bead("ga-y")])
    c = er.sweep([R], fake)
    assert labels(fake, "ga-held") == ["blocked-on:ga-y"]
    assert [x for x in fake.calls if x[0] == "label"] == [["label", "remove", "ga-held", HELD],
                                                          ["label", "remove", "ga-held", "pool:refused:stacked-on-unmerged-ga-x"]]
    assert len([x for x in fake.calls if x[0] == "comment"]) == 1 and c["unheld"] == 1 and c["labels_removed"] == 2


def test_blocker_in_another_store_and_free_text_and_self():
    fake = FakeBd([bead("ga-held", labels=["blocked-on:wa-z", "blocked-on:ata-dedicada", "blocked-on:ga-held"])])
    fake.stores["/other"] = {"wa-z": bead("wa-z", status="closed")}
    c = er.sweep([R, "/other"], fake)
    assert labels(fake, "ga-held") == ["blocked-on:ata-dedicada", "blocked-on:ga-held"]
    assert c["refs_done"] == 1 and c["refs_unknown"] == 2 and c["refs_unreadable"] == 0


@pytest.mark.parametrize("answer", GARBAGE)
def test_unreadable_blocker_is_counted_and_left_alone(answer):
    fake = held()
    c = er.sweep([R], flaky(fake, lambda a: a[:2] == ["show", "ga-x"], answer))
    assert HELD in labels(fake, "ga-held") and writes(fake) == []
    assert c["refs_unreadable"] == 1 and c["refs_unknown"] == 0 and c["unreadable_ids"] == ["ga-held"]


def test_a_ref_that_no_store_has_is_unknown_and_a_store_that_cannot_answer_makes_it_unreadable():
    fake = FakeBd([bead("ga-held", labels=[HELD])])
    fake.stores["/other"] = {}                                  # both stores answer the "no issues found" envelope
    assert er.sweep([R, "/other"], fake)["refs_unknown"] == 1
    c = er.sweep([R, "/other"], lambda root, a: None if root == "/other" and a[0] == "show" else fake(root, a))
    assert c["refs_unreadable"] == 1 and c["refs_unknown"] == 0 and HELD in labels(fake, "ga-held")


@pytest.mark.parametrize("status, expect", [("open", True), ("blocked", True), ("deferred", True), ("in_progress", False)])
def test_only_beads_without_a_live_owner_are_looked_at(status, expect):
    fake = held(status=status)
    er.sweep([R], fake)
    assert (HELD not in labels(fake, "ga-held")) is expect


@pytest.mark.parametrize("hook, answer, removed", [
    (lambda a: a[:2] == ["label", "remove"], (1, ""), 0),                    # bd says no
    (lambda a: a[:2] == ["label", "remove"], (0, ""), 0),                    # bd says yes and does nothing
    (lambda a: a[:2] == ["show", "ga-held"], (0, "{not json"), 0),           # removed, but the read-back is garbage
    (lambda a: a[0] == "comment", (1, ""), 1),                               # the comment is not the fix
])
def test_a_write_counts_only_after_the_read_back(hook, answer, removed):
    bd = flaky(held(), hook, answer)
    c = er.sweep([R], bd)
    assert (c["labels_removed"], c["unheld"], c["unhold_failed"]) == (removed, removed, 1 - removed)
    assert len([x for x in bd.seen if x[0] == "comment"]) == removed         # no explanation for a label that is still there


def test_dry_run_audit_and_the_cap_of_writes_per_cycle():
    for kw, key in (({"dry_run": True}, "would_unhold"), ({"apply": False}, None)):
        fake = held()
        c = er.sweep([R], fake, **kw)
        assert writes(fake) == [] and c["todo_ids"] == ["ga-held"] and (key is None or c[key] == 1)
    fake = FakeBd([bead("ga-h%d" % i, labels=[HELD]) for i in range(3)] + [bead("ga-x", status="closed")])
    c = er.sweep([R], fake, max_fixes=2)
    assert c["unheld"] == 2 and c["deferred"] == 1
    fake = FakeBd([bead("ga-h", labels=[HELD]), bead("ga-x", status="closed"), mom(), kid(1)])
    c = er.sweep([R], fake, max_fixes=1)
    assert c["unheld"] + c["closed"] == 1 and c["deferred"] == 1


def test_failed_writes_count_toward_the_cap_and_so_does_a_close_made_in_another_store():
    fake = FakeBd([bead("ga-h1", labels=[HELD]), bead("ga-h2", labels=[HELD]), bead("ga-x", status="closed")])
    c = er.sweep([R], flaky(fake, lambda a: a[:2] == ["label", "remove"], (1, "")), max_fixes=1)
    assert c["unhold_failed"] == 1 and c["deferred"] == 1
    fake = FakeBd([mom(), kid(1)])
    fake.stores["/other"] = {"ga-h": bead("ga-h", labels=[HELD]), "ga-x": bead("ga-x", status="closed")}
    c = er.sweep([R, "/other"], fake, max_fixes=1)
    assert c["closed"] == 1 and c["unheld"] == 0 and c["deferred"] == 1


def test_garbage_in_a_listed_row_is_skipped_and_never_acted_on():
    rows = [bead("ga-h1", labels=[None, 7, HELD]), bead("ga-h2", labels=[HELD]), bead("ga-h3", labels=[HELD]),
            bead("ga-x", status="closed")]
    rows[1]["labels"] = HELD                                  # not a list: no labels
    fake = FakeBd(rows)
    fake.beads()["ga-h3"]["id"] = 7                           # not a string: nothing to write to
    c = er.sweep([R], fake)
    assert labels(fake, "ga-h1") == [None, 7] and c["held"] == 1 and c["unheld"] == 1
    assert [x[2] for x in fake.calls if x[0] == "label"] == ["ga-h1"]


@pytest.mark.parametrize("answer", GARBAGE[:4])
def test_unreadable_listings_are_counted_and_nothing_is_written(answer):
    fake = held()
    c = er.sweep([R], flaky(fake, lambda a: a[0] == "list", answer))
    assert c["lists_unreadable"] == 2 and c["held"] == 0 and c["shells"] == 0 and writes(fake) == []


@pytest.mark.parametrize("slices", [
    [kid(1), kid(2)],
    [kid(1, labels=["gate:passed"]), kid(2, labels=["story:done"])],
    [kid(1), kid(2, labels=["story:epic-split"])],                           # a slice that is a closed split mother
])
def test_mother_closes_when_every_slice_has_proof(slices):
    fake = FakeBd([mom(labels=["pilot:no-auto-dispatch", "needs-label-review"])] + slices)
    c = er.sweep([R], fake)
    assert fake.beads()["ga-mom"]["status"] == "closed" and c["closed"] == 1
    close = [x for x in fake.calls if x[0] == "close"]
    assert len(close) == 1 and "ga-mom.1" in close[0][3] and "ga-mom.2" in close[0][3]


@pytest.mark.parametrize("slices, key", [
    ([], "shells_no_slices"),
    ([kid(1), kid(2, status="open")], "shells_pending"),
    ([kid(1), kid(2, status="in_progress")], "shells_pending"),
    ([kid(1), kid(2, status="blocked")], "shells_pending"),
    ([kid(1), kid(2, status="deferred", labels=DONE)], "shells_pending"),
    ([kid(1), kid(2, labels=[])], "shells_unproven"),                       # closed without proof (wontfix, duplicate)
    ([kid(1), kid(2, labels=["story:epic-split"], status="open")], "shells_pending"),
])
def test_mother_stays_open_without_every_slice_delivered(slices, key):
    fake = FakeBd([mom()] + slices)
    c = er.sweep([R], fake)
    assert fake.beads()["ga-mom"]["status"] == "open" and c[key] == 1 and c["closed"] == 0 and writes(fake) == []


@pytest.mark.parametrize("extra", [{"assignee": "thies-wa"}] + [{"labels": [x]} for x in (
    "aguarda:athos", "next-action:mayor", "needs-human", "gate:needs-human:technical", "story:needs-human", "exec:manual",
    "story:in-flight", "pilot:dispatched", "pilot:dispatching", "gate:queued", "gate:reviewing", "gate:needs-fix",
    "gate:needs-rebase")])
def test_mother_with_an_owner_or_a_wait_is_not_closed(extra):
    fake = FakeBd([mom(**extra), kid(1)])
    c = er.sweep([R], fake)
    assert fake.beads()["ga-mom"]["status"] == "open" and c["shells_owned"] + c["shells_waiting"] == 1 and writes(fake) == []


def test_only_open_split_mothers_are_looked_at():
    fake = FakeBd([mom(status="in_progress"), kid(1), bead("ga-plain"), bead("ga-plain.1", status="closed", labels=DONE, parent="ga-plain")])
    c = er.sweep([R], fake)
    assert c["shells"] == 0 and writes(fake) == []


@pytest.mark.parametrize("answer", GARBAGE[:4])
def test_unreadable_slices_are_not_the_same_as_no_slices(answer):
    fake = FakeBd([mom(), kid(1)])
    c = er.sweep([R], flaky(fake, lambda a: a[0] == "list" and "--parent" in a, answer))
    assert c["shells_unreadable"] == 1 and c["shells_no_slices"] == 0 and c["unreadable_ids"] == ["ga-mom"] and writes(fake) == []


def test_one_unreadable_entry_makes_the_whole_listing_unreadable_never_a_shorter_list():
    fake = FakeBd([mom(), kid(1)])
    both = json.dumps([kid(1), "garbage"])                    # the good slice alone would close the mother
    c = er.sweep([R], flaky(fake, lambda a: a[0] == "list" and "--parent" in a, (0, both)))
    assert c["shells_unreadable"] == 1 and c["closed"] == 0 and writes(fake) == []


def test_a_mother_whose_record_does_not_show_the_label_it_was_listed_by_is_unreadable():
    fake = FakeBd([mom(), kid(1)])
    garbled = json.dumps([dict(mom(), labels="story:epic-split")])
    c = er.sweep([R], flaky(fake, lambda a: a[0] == "list" and "--label" in a, (0, garbled)))
    assert c["shells_unreadable"] == 1 and c["unreadable_ids"] == ["ga-mom"] and c["closed"] == 0 and writes(fake) == []


@pytest.mark.parametrize("answer", [(1, ""), None, (0, "")])
def test_a_close_counts_only_after_the_read_back(answer):
    fake = FakeBd([mom(), kid(1)])
    c = er.sweep([R], flaky(fake, lambda a: a[0] == "close", answer))
    assert c["closed"] == 0 and c["close_failed"] == 1 and fake.beads()["ga-mom"]["status"] == "open"


def test_a_close_that_bd_reports_as_failed_but_the_read_back_shows_closed_counts():
    fake = FakeBd([mom(), kid(1)])
    ran = lambda root, a: (fake(root, a), (1, "boom"))[1] if a[0] == "close" else fake(root, a)
    c = er.sweep([R], ran)
    assert c["closed"] == 1 and c["close_failed"] == 0 and fake.beads()["ga-mom"]["status"] == "closed"


def test_mother_close_dry_run_and_audit_write_nothing():
    for kw in ({"dry_run": True}, {"apply": False}):
        fake = FakeBd([mom(), kid(1)])
        c = er.sweep([R], fake, **kw)
        assert writes(fake) == [] and c["todo_ids"] == ["ga-mom"] and c["closed"] == 0


def test_step_in_the_reconciler_obeys_its_switches(arc, monkeypatch):
    fake = held()
    arc._bd_relacoes_run = fake
    monkeypatch.setattr(arc, "ESTEIRA_RELACOES_ENABLED", False)
    arc.run_cycle(NOW, {})
    assert fake.calls == []
    monkeypatch.setattr(arc, "ESTEIRA_RELACOES_ENABLED", True)
    monkeypatch.setattr(arc, "DRY_RUN", True)
    arc.run_cycle(NOW, {})
    assert writes(fake) == [] and HELD in labels(fake, "ga-held")


def test_step_stays_out_of_a_stubbed_world_and_a_crash_in_it_does_not_stop_the_cycle(arc, monkeypatch):
    monkeypatch.setattr(arc, "_bd_approved", lambda *a, **k: [])
    monkeypatch.setattr(arc.esteira_relacoes, "real_bd", mock.Mock(side_effect=AssertionError("must not run")))
    assert arc._sweep_esteira_relacoes() is None
    monkeypatch.setattr(arc, "_bd_approved", None)
    arc._bd_relacoes_run = held()
    monkeypatch.setattr(arc.esteira_relacoes, "sweep", mock.Mock(side_effect=RuntimeError("boom")))
    assert len(arc.run_cycle(NOW, {})) == 3


def test_without_a_seam_only_stores_that_exist_are_swept(arc, monkeypatch, tmp_path):
    seen = []
    monkeypatch.setattr(arc, "RIG_ROOTS", [R, str(tmp_path)])
    monkeypatch.setattr(arc.esteira_relacoes, "real_bd", lambda root, args, bd_bin=None: seen.append(root) or (0, "[]"))
    assert arc._sweep_esteira_relacoes() is not None and set(seen) == {str(tmp_path)}


def test_a_typo_in_the_cap_env_falls_back_to_the_default(monkeypatch):
    monkeypatch.setenv("ARC_ESTEIRA_RELACOES_MAX_FIXES", "many")
    spec = importlib.util.spec_from_file_location(
        "arc_env_typo", os.path.join(os.path.dirname(os.path.abspath(__file__)), "approved-state-reconciler.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    assert m.ESTEIRA_RELACOES_MAX_FIXES == er.DEFAULT_MAX_FIXES


def test_real_bd_answers_none_when_bd_cannot_run_and_the_audit_exit_codes(monkeypatch, capsys):
    for exc in (subprocess.TimeoutExpired("bd", 1), FileNotFoundError("bd")):
        with mock.patch.object(subprocess, "run", side_effect=exc):
            assert er.real_bd(R, ["list"], "bdx") is None
    with mock.patch.object(subprocess, "run", return_value=SimpleNamespace(returncode=3, stdout="out")) as run:
        assert er.real_bd(R, ["list"], "bdx") == (3, "out") and run.call_args[0][0] == ["bdx", "-C", R, "list"]
    for beads, code in (([bead("ga-held", labels=[HELD]), bead("ga-x", status="closed")], 1), ([bead("ga-plain")], 0)):
        monkeypatch.setattr(er, "real_bd", FakeBd(beads))
        assert er._main(["--audit", R]) == code
    monkeypatch.setattr(er, "real_bd", lambda root, args, bd_bin=None: None)
    assert er._main(["--audit", R]) == 1 and er._main([]) == 2
    assert "relacoes: stores=1" in capsys.readouterr().out
