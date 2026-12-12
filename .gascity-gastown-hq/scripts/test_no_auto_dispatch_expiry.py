#!/usr/bin/env python3
"""ga-n4iqmbp: the full matrix of the `pilot:no-auto-dispatch` expiry (no_auto_dispatch_expiry.py + its step in
approved-state-reconciler.py). The reproduction of the bug itself is in test_no_auto_dispatch_expiry_repro.py
(locked by repro-lock); this file is everything else the bead's selftests ask for and the edges around them.

    python3 -m pytest scripts/test_no_auto_dispatch_expiry.py -q
"""
import copy
import importlib.util
import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import no_auto_dispatch_expiry as nade  # noqa: E402

R = "/nonexistent-store-for-ga-n4iqmbp"
NOW = 1_800_000_000.0
H = 3600
LABEL = nade.LABEL


class FakeBd:
    """A bd over one or more stores: (root, args) -> (rc, stdout). `stores` maps root -> {id: bead}.
    events = {id: epoch (or any raw value, to feed garbage)}; an id with no key has NO label_added event."""

    def __init__(self, beads, events, root=R, fail=None, lie_on_update=False, on_show=None):
        self.stores = {root: {b["id"]: b for b in beads}}
        self.events = dict(events)
        self.calls = []
        self.comments = []
        self.sql_queries = []
        self.fail = fail or (lambda root, args: False)
        self.lie = lie_on_update
        self.on_show = on_show

    @property
    def beads(self):
        return next(iter(self.stores.values()))

    def writes(self):
        return [c for c in self.calls if c[0] in ("update", "label", "comment")]

    def __call__(self, root, args):
        args = list(args)
        self.calls.append(args)
        if self.fail(root, args):
            return 1, ""
        store = self.stores.get(root, {})
        verb = args[0]
        if verb == "list":
            want = [args[i + 1] for i, a in enumerate(args) if a in ("--label", "-l")]
            status = set(args[args.index("--status") + 1].split(",")) if "--status" in args else None
            parent = args[args.index("--parent") + 1] if "--parent" in args else None
            rows = [b for b in store.values()
                    if all(w in b.get("labels", []) for w in want)
                    and (status is None or b.get("status", "open") in status)
                    and (parent is None or b.get("parent") == parent)]
            return 0, json.dumps(copy.deepcopy(rows))
        if verb == "show":
            if self.on_show:
                self.on_show(store, args[1])
            b = store.get(args[1])
            return 0, json.dumps([copy.deepcopy(b)] if b else [])
        if verb == "sql":
            query = args[-1]
            self.sql_queries.append(query)
            if "events" not in query:
                return 1, ""
            rows = [{"issue_id": i, "ts": str(t)} for i, t in self.events.items() if "'%s'" % i in query]
            return 0, json.dumps(rows)
        if verb == "update":
            b = store.get(args[1])
            if b is None:
                return 1, ""
            if self.lie:
                return 0, ""
            for i, a in enumerate(args):
                if a == "--add-label" and args[i + 1] not in b["labels"]:
                    b["labels"].append(args[i + 1])
                elif a == "--remove-label" and args[i + 1] in b["labels"]:
                    b["labels"].remove(args[i + 1])
                elif a == "--set-metadata":
                    k, _, v = args[i + 1].partition("=")
                    b.setdefault("metadata", {})[k] = v
            return 0, ""
        if verb == "comment":
            self.comments.append((args[1], args[2] if len(args) > 2 else ""))
            return 0, ""
        raise AssertionError("unexpected bd call: %r" % (args,))


def bead(bead_id, labels=(), issue_type="bug", assignee="", status="open", title=None, parent=None):
    b = {"id": bead_id, "title": title or ("t " + bead_id), "issue_type": issue_type, "status": status,
         "priority": 1, "labels": [LABEL] + list(labels), "metadata": {}}
    if assignee:
        b["assignee"] = assignee
    if parent:
        b["parent"] = parent
    return b


def run(fake, **kw):
    kw.setdefault("now", NOW)
    kw.setdefault("log", lambda m: None)
    return nade.sweep([R], fake, **kw)


def aged(bead_obj, hours):
    return FakeBd([bead_obj], {bead_obj["id"]: NOW - hours * H})


# ── (a) the pool ──────────────────────────────────────────────────────────────
def test_25h_no_owner_returns_to_the_pool_in_the_safe_order():
    fake = aged(bead("ga-a"), 25)
    c = run(fake)
    assert c["returned"] == 1 and c["returned_ids"] == ["ga-a"]
    labels = fake.beads["ga-a"]["labels"]
    assert LABEL not in labels and "exec:auto" in labels and "story:approved" in labels
    verbs = [(c_[0], tuple(a for a in c_ if a.startswith("--"))) for c_ in fake.writes()]
    assert verbs == [("update", ("--add-label", "--add-label")), ("update", ("--remove-label",)), ("comment", ())]
    assert "expirou (24 h sem dono)" in fake.comments[0][1]
    assert fake.writes()[-1][0] == "comment"               # the comment is LAST: a failure midway never duplicates it


@pytest.mark.parametrize("hours,expires", [(23.99, False), (24.0, True), (24.01, True)])
def test_the_24h_threshold(hours, expires):
    fake = aged(bead("ga-t"), hours)
    c = run(fake)
    assert (c["returned"] == 1) is expires and (c["young"] == 1) is (not expires)
    assert (LABEL not in fake.beads["ga-t"]["labels"]) is expires
    if not expires:
        assert fake.writes() == []


def test_label_age_is_the_newest_label_added_not_the_first():
    # a bead re-parked 2 h ago is young even though a label_added from 3 days ago exists: the query takes MAX per bead
    fake = aged(bead("ga-re"), 2)
    c = run(fake)
    assert c["young"] == 1 and fake.writes() == []
    assert "MAX(" in fake.sql_queries[0] and "GROUP BY issue_id" in fake.sql_queries[0]


def test_time_zone_skew_is_taken_out_inside_the_statement():
    # measured 12/12: the server's zone is SYSTEM (UTC-3) while created_at is UTC, so a bare UNIX_TIMESTAMP(created_at)
    # is 10800 s too large and a 25 h label would read 22 h. The zone offset must be subtracted in the same statement.
    fake = aged(bead("ga-tz"), 25)
    run(fake)
    q = fake.sql_queries[0]
    assert "UNIX_TIMESTAMP(UTC_TIMESTAMP())" in q and "UNIX_TIMESTAMP(NOW())" in q
    assert "event_type='label_added'" in q and "'Added label: %s'" % LABEL in q


def test_a_type_chore_and_feature_and_task_are_code_work():
    for t in ("chore", "feature", "task", "bug"):
        fake = aged(bead("ga-%s" % t, issue_type=t), 30)
        assert run(fake)["returned"] == 1, t


# ── the stays ─────────────────────────────────────────────────────────────────
def test_live_owner_stays_and_costs_no_event_read():
    fake = aged(bead("ga-own", assignee="thies-wa"), 100)
    c = run(fake)
    assert c["com_dono"] == 1 and c["returned"] == 0 and fake.writes() == []
    assert fake.sql_queries == []                           # nothing to age: no event query for a bead that stays anyway


@pytest.mark.parametrize("reason", sorted(nade.PARK_REASONS))
def test_park_reason_from_the_closed_vocabulary_never_expires(reason):
    fake = aged(bead("ga-pr", ["pilot:park-reason:" + reason]), 500)
    c = run(fake)
    assert c["park_reason"] == 1 and fake.writes() == []
    assert LABEL in fake.beads["ga-pr"]["labels"]


def test_park_reason_decisao_produto_stays_for_the_spec_selftest():
    fake = aged(bead("ga-dp", ["pilot:park-reason:decisao-produto"]), 25)
    assert run(fake)["park_reason"] == 1 and fake.writes() == []


def test_an_unknown_park_reason_value_does_not_protect():
    fake = aged(bead("ga-unk", ["pilot:park-reason:porque-sim"]), 25)
    assert run(fake)["returned"] == 1


@pytest.mark.parametrize("label", [
    "next-action:mayor", "next-action:athos", "aguarda:athos", "exec:manual", "waiting-on:janela-engine",
    "blocked-on:wa-x", "needs:engine-window", "needs:build:gc", "ctx:thin", "gate:queued", "gate:needs-fix",
    "story:in-flight", "pilot:dispatched", "story:needs-human", "needs-human", "needs-human-decision",
    "on-device", "framework:engine", "pilot:held-until:1900000000", "pilot:refused-reason:umbrella",
    "decisao-athos:2026-10-26", "gt:rig", "status:docked", "wa:rig",
])
def test_someone_elses_move_stays_and_nothing_is_written(label):
    fake = aged(bead("ga-o", [label]), 100)
    c = run(fake)
    assert c["outro_dono"] == 1 and c["returned"] == 0 and c["escalated"] == 0
    assert fake.writes() == []


# ── (b) the question ──────────────────────────────────────────────────────────
@pytest.mark.parametrize("kind,b,why", [
    ("epic type", bead("ga-b", issue_type="epic"), "epic"),
    ("epic title", bead("ga-b", title="EPIC: tudo"), "epic"),
    ("épico title", bead("ga-b", title="ÉPICO — tudo"), "epic"),
    ("story:epic", bead("ga-b", ["story:epic"]), "epic"),
    ("ops type", bead("ga-b", issue_type="ops"), "ops"),
    ("decision type", bead("ga-b", issue_type="decision"), "decision"),
    ("gate:passed", bead("ga-b", ["gate:passed"]), "gate:passed"),
    ("story:done", bead("ga-b", ["story:done"]), "story:done"),
    ("scope:needs-review", bead("ga-b", ["scope:needs-review"]), "scope:needs-review"),
    ("unknown story state", bead("ga-b", ["story:quantico"]), "story:quantico"),
])
def test_not_code_work_asks_the_mayor_once(kind, b, why):
    fake = aged(b, 30)
    c = run(fake)
    assert c["escalated"] == 1 and c["returned"] == 0, kind
    labels = fake.beads["ga-b"]["labels"]
    assert LABEL in labels and "next-action:mayor" in labels            # (b) never takes the veto label off
    assert "exec:auto" not in labels and "story:approved" not in labels
    assert len(fake.comments) == 1 and why in fake.comments[0][1]
    assert fake.beads["ga-b"]["metadata"][nade.ESCALATED_KEY] == str(int(NOW - 30 * H))


def test_open_children_ask_the_mayor_closed_children_do_not():
    parent = bead("ga-p")
    kid_open = bead("ga-p.1", [], parent="ga-p")
    kid_open["labels"] = []
    kid_closed = bead("ga-p.2", [], parent="ga-p", status="closed")
    kid_closed["labels"] = []
    fake = FakeBd([parent, kid_open, kid_closed], {"ga-p": NOW - 30 * H})
    c = run(fake)
    assert c["escalated"] == 1 and "ga-p.1" in fake.comments[0][1]

    parent2 = bead("ga-q")
    kid_closed2 = bead("ga-q.1", [], parent="ga-q", status="closed")
    kid_closed2["labels"] = []
    fake2 = FakeBd([parent2, kid_closed2], {"ga-q": NOW - 30 * H})
    assert run(fake2)["returned"] == 1


def test_the_question_is_asked_once_per_parking_not_every_cycle():
    fake = aged(bead("ga-d", issue_type="epic"), 30)
    assert run(fake)["escalated"] == 1
    # the Mayor answers, takes next-action:mayor off and leaves the veto label: same parking -> NOT asked again
    fake.beads["ga-d"]["labels"].remove("next-action:mayor")
    n_comments = len(fake.comments)
    c = run(fake)
    assert c["already_escalated"] == 1 and c["escalated"] == 0 and len(fake.comments) == n_comments
    # a NEW parking (a newer label_added) is a new question
    fake.events["ga-d"] = NOW - 25 * H
    c = run(fake)
    assert c["escalated"] == 1 and len(fake.comments) == n_comments + 1


def test_a_bead_already_carrying_next_action_is_not_asked_again():
    fake = aged(bead("ga-na", ["next-action:mayor"], issue_type="epic"), 30)
    c = run(fake)
    assert c["outro_dono"] == 1 and fake.writes() == []


# ── não verificado: nothing is written, and it is counted ─────────────────────
def test_missing_event_is_nao_verificado_not_old():
    fake = FakeBd([bead("ga-noev")], {})
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["returned"] == 0 and fake.writes() == []
    assert c["nao_verificado_ids"] == ["ga-noev"]


@pytest.mark.parametrize("raw", ["abc", "", None, "nan", "-5", "0", str(NOW + 3 * H)])
def test_an_event_time_that_is_not_a_trustworthy_time_is_nao_verificado(raw):
    fake = FakeBd([bead("ga-bad")], {"ga-bad": raw})
    c = run(fake)
    assert c["nao_verificado"] == 1 and fake.writes() == []


def test_an_unreadable_label_array_is_nao_verificado():
    b = bead("ga-lab")
    b["labels"] = "pilot:no-auto-dispatch"                    # a string, not a list
    fake = FakeBd([], {"ga-lab": NOW - 30 * H})
    fake.beads["ga-lab"] = b
    c = run(fake)
    assert c["nao_verificado"] == 1 and fake.writes() == []


def test_an_unreadable_assignee_is_nao_verificado():
    b = bead("ga-as")
    b["assignee"] = {"name": "x"}
    fake = FakeBd([b], {"ga-as": NOW - 30 * H})
    c = run(fake)
    assert c["nao_verificado"] == 1 and fake.writes() == []


def test_a_bead_with_no_type_is_nao_verificado_not_not_code():
    b = bead("ga-nt")
    del b["issue_type"]
    fake = FakeBd([b], {"ga-nt": NOW - 30 * H})
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["escalated"] == 0 and fake.writes() == []


def test_a_failed_event_query_leaves_every_bead_of_the_chunk_unchanged():
    fake = FakeBd([bead("ga-x"), bead("ga-y")], {"ga-x": NOW - 30 * H, "ga-y": NOW - 30 * H},
                  fail=lambda root, args: args[0] == "sql")
    c = run(fake)
    assert c["nao_verificado"] == 2 and c["returned"] == 0 and fake.writes() == []


def test_a_non_json_event_answer_is_nao_verificado():
    class Garbled(FakeBd):
        def __call__(self, root, args):
            if args[0] == "sql":
                return 0, "ERROR 1105: nope"
            return super().__call__(root, args)
    fake = Garbled([bead("ga-g")], {"ga-g": NOW - 30 * H})
    c = run(fake)
    assert c["nao_verificado"] == 1 and fake.writes() == []


def test_a_failed_children_read_is_nao_verificado_not_no_children():
    fake = FakeBd([bead("ga-k")], {"ga-k": NOW - 30 * H},
                  fail=lambda root, args: args[0] == "list" and "--parent" in args)
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["returned"] == 0 and fake.writes() == []


def test_a_failed_list_skips_the_store_and_counts_it_not_zero():
    fake = FakeBd([bead("ga-l")], {"ga-l": NOW - 30 * H}, fail=lambda root, args: args[0] == "list")
    c = run(fake)
    assert c["stores_unreadable"] == 1 and c["stores"] == 0 and fake.writes() == []


def test_a_bad_store_does_not_stop_the_next_one():
    fake = FakeBd([bead("ga-good")], {"ga-good": NOW - 30 * H}, root="/good",
                  fail=lambda root, args: root == "/bad")
    c = nade.sweep(["/bad", "/good"], fake, now=NOW, log=lambda m: None)
    assert c["stores_unreadable"] == 1 and c["stores"] == 1 and c["returned"] == 1


def test_a_failed_reread_before_the_write_is_nao_verificado():
    fake = FakeBd([bead("ga-rr")], {"ga-rr": NOW - 30 * H}, fail=lambda root, args: args[0] == "show")
    c = run(fake)
    assert c["nao_verificado"] == 1 and fake.writes() == []


def test_parse_json_reads_a_payload_behind_a_warning_line():
    assert nade.parse_json('warning: stale cache\n[{"id": "ga-w"}]') == [{"id": "ga-w"}]
    assert nade.parse_json('{"id": "ga-w"}') == {"id": "ga-w"}


@pytest.mark.parametrize("out", [
    "garbage that is not json at all",
    '[{"id": "ga-c", "labels": [corrupt',
    'warning: stale cache\n[{"id": "ga-t", truncated',
    "",
    None,
])
def test_parse_json_on_corrupt_or_empty_output_is_unreadable_never_an_empty_list(out):
    with pytest.raises(nade._Unreadable):
        nade.parse_json(out)


def test_a_corrupt_bead_list_skips_the_store_and_writes_nothing():
    class Corrupt(FakeBd):
        def __call__(self, root, args):
            if args[0] == "list" and "--parent" not in args:
                return 0, '[{"id": "ga-c", "labels": [corrupt'
            return super().__call__(root, args)
    fake = Corrupt([bead("ga-c")], {"ga-c": NOW - 30 * H})
    c = run(fake)
    assert c["stores_unreadable"] == 1 and c["returned"] == 0 and c["escalated"] == 0 and fake.writes() == []


def test_an_id_that_could_not_be_quoted_safely_never_reaches_the_sql():
    evil = "ga-x' OR '1'='1"
    fake = FakeBd([bead(evil)], {evil: NOW - 30 * H})
    c = run(fake)
    assert c["nao_verificado"] == 1 and fake.sql_queries == [] and fake.writes() == []


def test_the_event_query_is_chunked_by_50():
    beads = [bead("ga-c%03d" % i) for i in range(120)]
    fake = FakeBd(beads, {b["id"]: NOW - 1 * H for b in beads})
    c = run(fake)
    assert len(fake.sql_queries) == 3 and c["young"] == 120


# ── writes that fail or lie ───────────────────────────────────────────────────
def test_a_failed_first_write_leaves_the_bead_parked_with_no_comment():
    fake = FakeBd([bead("ga-w")], {"ga-w": NOW - 30 * H}, fail=lambda root, args: args[0] == "update")
    c = run(fake)
    assert c["write_failed"] == 1 and c["returned"] == 0
    assert LABEL in fake.beads["ga-w"]["labels"] and fake.comments == []


def test_a_failed_label_removal_leaves_it_parked_and_does_not_comment():
    fake = FakeBd([bead("ga-w")], {"ga-w": NOW - 30 * H},
                  fail=lambda root, args: args[0] == "update" and "--remove-label" in args)
    c = run(fake)
    assert c["write_failed"] == 1 and LABEL in fake.beads["ga-w"]["labels"] and fake.comments == []


def test_a_read_back_that_does_not_confirm_is_not_reported_as_returned():
    fake = FakeBd([bead("ga-lie")], {"ga-lie": NOW - 30 * H}, lie_on_update=True)
    c = run(fake)
    assert c["write_failed"] == 1 and c["returned"] == 0 and fake.comments == []


def test_a_failed_question_write_is_retried_next_cycle_and_never_double_commented():
    state = {"fail": True}
    fake = FakeBd([bead("ga-q", issue_type="epic")], {"ga-q": NOW - 30 * H},
                  fail=lambda root, args: state["fail"] and args[0] == "update")
    assert run(fake)["write_failed"] == 1 and fake.comments == []
    state["fail"] = False
    assert run(fake)["escalated"] == 1 and len(fake.comments) == 1


def test_an_owner_that_appears_between_list_and_write_wins():
    def claim(store, bid):
        store[bid]["assignee"] = "wa-worker-adhoc-1"
    fake = FakeBd([bead("ga-race")], {"ga-race": NOW - 30 * H}, on_show=claim)
    c = run(fake)
    assert c["race_skipped"] == 1 and c["returned"] == 0 and fake.writes() == []


def test_a_park_reason_that_appears_between_list_and_write_wins():
    def park(store, bid):
        store[bid]["labels"].append("pilot:park-reason:hardware")
    fake = FakeBd([bead("ga-race2")], {"ga-race2": NOW - 30 * H}, on_show=park)
    c = run(fake)
    assert c["race_skipped"] == 1 and fake.writes() == []


# ── dry-run and the cap ───────────────────────────────────────────────────────
def test_dry_run_writes_nothing_and_says_what_it_would_do():
    fake = FakeBd([bead("ga-r"), bead("ga-e", issue_type="epic")],
                  {"ga-r": NOW - 30 * H, "ga-e": NOW - 30 * H})
    c = run(fake, dry_run=True)
    assert c["would_return"] == 1 and c["would_escalate"] == 1 and c["returned"] == 0 and c["escalated"] == 0
    assert fake.writes() == []


def test_the_cap_bounds_the_writes_of_one_pass_and_the_rest_wait_for_the_next():
    beads = [bead("ga-m%d" % i) for i in range(5)]
    fake = FakeBd(beads, {b["id"]: NOW - 30 * H for b in beads})
    c = run(fake, max_fixes=2)
    assert c["returned"] == 2 and c["deferred"] == 3
    # a deferred bead costs no children read and no write
    assert sum(1 for call in fake.calls if call[0] == "list" and "--parent" in call) == 2
    c2 = run(fake, max_fixes=2)
    assert c2["returned"] == 2 and c2["deferred"] == 1


def test_the_cap_does_not_limit_a_dry_run_audit():
    beads = [bead("ga-m%d" % i) for i in range(5)]
    fake = FakeBd(beads, {b["id"]: NOW - 30 * H for b in beads})
    assert run(fake, dry_run=True, max_fixes=2)["would_return"] == 5


def test_a_returned_bead_is_not_seen_again_but_a_reparked_one_is_young_for_24h():
    fake = aged(bead("ga-pp"), 30)
    assert run(fake)["returned"] == 1
    assert run(fake)["parked"] == 0                         # the label is gone: not even a candidate
    fake.beads["ga-pp"]["labels"].append(LABEL)             # the pool refused it and parked it again, just now
    fake.events["ga-pp"] = NOW - 60
    c = run(fake)
    assert c["young"] == 1 and c["returned"] == 0 and fake.writes()[-1][0] == "comment"   # the one write is the earlier return


def test_summary_line_names_every_counter_it_counts():
    line = nade.summary_line(nade._new_counters())
    for k in ("parked", "young", "com_dono", "park_reason", "outro_dono", "returned", "would_return", "escalated",
              "would_escalate", "already_escalated", "nao_verificado", "race_skipped", "write_failed", "deferred"):
        assert k + "=" in line


# ── the reconciler's step ─────────────────────────────────────────────────────
@pytest.fixture
def arc(monkeypatch):
    spec = importlib.util.spec_from_file_location(
        "arc_under_test_expiry_full", os.path.join(HERE, "approved-state-reconciler.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    for name in ("_is_pilot_alive", "_gate_marker_source_beads", "_gate_queue_depth", "_gate_queue_throughput",
                 "_read_pilot_dispatchable", "_read_pilot_sweep_pause_state", "_pilot_cap_evidence"):
        monkeypatch.setattr(m, name, lambda *a, **k: None)
    monkeypatch.setattr(m, "RIG_ROOTS", [R])
    monkeypatch.setattr(m, "DRY_RUN", False)
    monkeypatch.setattr(m, "_bd_approved", None)
    monkeypatch.setattr(m, "_bd_slice_run", None)
    monkeypatch.setattr(m, "_bd_expiry_run", None)
    return m


def test_the_step_is_wired_into_run_cycle_and_records_its_counters(arc):
    fake = aged(bead("ga-w"), 30)
    arc._bd_expiry_run = fake
    state = {}
    arc.run_cycle(NOW, state)
    assert LABEL not in fake.beads["ga-w"]["labels"]
    assert state["noauto_expiry_last"]["returned"] == 1 and state["noauto_expiry_last"]["ts"] == NOW


def test_the_kill_switch_turns_the_step_off(arc, monkeypatch):
    monkeypatch.setattr(arc, "NO_AUTO_DISPATCH_EXPIRY_ENABLED", False)
    fake = aged(bead("ga-ks"), 30)
    arc._bd_expiry_run = fake
    arc.run_cycle(NOW, {})
    assert fake.calls == [] and LABEL in fake.beads["ga-ks"]["labels"]


def test_dry_run_of_the_reconciler_covers_the_step(arc, monkeypatch):
    monkeypatch.setattr(arc, "DRY_RUN", True)
    fake = aged(bead("ga-dr"), 30)
    arc._bd_expiry_run = fake
    arc.run_cycle(NOW, {})
    assert fake.writes() == [] and LABEL in fake.beads["ga-dr"]["labels"]


def test_the_hermetic_selftest_world_never_reaches_a_live_bd(arc, monkeypatch):
    # --selftest stubs `_bd_approved` and has no seam of its own: the step must stay out (no subprocess at all)
    monkeypatch.setattr(arc, "_bd_approved", lambda *a, **k: None)
    monkeypatch.setattr(arc.no_auto_dispatch_expiry, "real_bd",
                        lambda *a, **k: pytest.fail("a live bd call from the hermetic world"))
    assert arc._sweep_no_auto_dispatch_expiry(NOW, {}) is None


def test_a_crash_in_the_step_does_not_stop_the_cycle(arc, monkeypatch, capsys):
    def boom(*a, **k):
        raise RuntimeError("kaboom")
    monkeypatch.setattr(arc.no_auto_dispatch_expiry, "sweep", boom)
    arc._bd_expiry_run = aged(bead("ga-cr"), 30)
    result = arc.run_cycle(NOW, {})
    assert result == (0, 0, 0)
    out = capsys.readouterr()
    assert "no-auto-dispatch expiry step UNEXPECTED ERROR (fail-open)" in (out.out + out.err)


def test_a_typo_in_the_max_fixes_env_does_not_stop_the_reconciler_at_import(monkeypatch):
    monkeypatch.setenv("ARC_NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES", "dez")
    spec = importlib.util.spec_from_file_location(
        "arc_under_test_expiry_env", os.path.join(HERE, "approved-state-reconciler.py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    assert m.NO_AUTO_DISPATCH_EXPIRY_MAX_FIXES == nade.DEFAULT_MAX_FIXES
