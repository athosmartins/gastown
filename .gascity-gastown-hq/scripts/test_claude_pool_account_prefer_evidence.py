"""ga-kyvxdip - the cases around the locked repro (test_claude_pool_account_ended_window.py): how a row's weekly window end is read, which
ends are 'over', and the other places the same reading gate is used (the next candidate, the active account, the failback, the log).
Same world and same fakes as the repro; the third account `b` is added here to the shared token table."""
import re

import pytest

from test_claude_pool_account_ended_window import A, C, DAY, T, TOKEN, World, daemon, iso, row

B = "b@t.test"
TOKEN[B] = "sk-ant-oat01-TESTbbbbbbbbbbbbbbbb"
C_ROW = row(C, read_at=T - 600, week_end=T + DAY, week=78, session=100)   # the account in use, banded 'esgotada' by a stale 5h reading


def a_row(end, read_at=T - 1800):
    """a's row with the weekly end set to `end`: an epoch, "none" (the row names no end) or a text put there as it is."""
    r = row(A, read_at=read_at, week_end=T + DAY)
    if end == "none":
        r["weekly_all"].pop("resets_at")
    else:
        r["weekly_all"]["resets_at"] = end if isinstance(end, str) else iso(end)
    return r


@pytest.mark.parametrize("weekly_all, want", [
    (None, "none"), ({}, "none"), ({"resets_at": None}, "none"), ({"resets_at": ""}, "none"),     # no end named: nothing to have ended
    ({"resets_at": "2030-03-18T17:46:40+00:00"}, T + DAY), ({"resets_at": "2030-03-18T17:46:40Z"}, T + DAY),
    ({"resets_at": "2030-03-18T14:46:40-03:00"}, T + DAY),
    ({"resets_at": "2030-03-18T17:46:40.5+00:00"}, T + DAY + 0.5), ({"resets_at": "2030-03-18T17:46:40.569377123+00:00"}, T + DAY + 0.569377),
    ({"resets_at": "2030-03-18T17:46:40"}, "unreadable"), ({"resets_at": "next tuesday"}, "unreadable"),   # an end that cannot be set against the clock
    ({"resets_at": 1900086400}, "unreadable"), ({"resets_at": ["x"]}, "unreadable"), ([], "unreadable"), ("soon", "unreadable"),
])
def test_the_weekly_end_of_a_row_is_read_in_three_states(weekly_all, want):
    end, why = daemon._weekly_end({"email": A} if weekly_all is None else {"email": A, "weekly_all": weekly_all})
    if want == "none":
        assert (end, why) == (None, "")
    elif want == "unreadable":
        assert end is None and why, "an end that cannot be read must not look like 'the row names none'"
    else:
        assert why == "" and end == pytest.approx(want, abs=1e-6)


def test_the_end_is_readable_on_the_interpreter_of_the_plist(monkeypatch):
    class Py39(daemon.datetime):           # launchd runs /usr/bin/python3 (3.9): fromisoformat takes 3 or 6 fraction digits and no "Z" (3.11+ takes both)
        @classmethod
        def fromisoformat(cls, s):
            if s.endswith("Z") or re.search(r"\.(\d{1,2}|\d{4,5}|\d{7,})(?=[+-]|$)", s):
                raise ValueError(s)
            return super().fromisoformat(s)
    monkeypatch.setattr(daemon, "datetime", Py39)
    for text, want in [("2030-03-18T17:46:40.5+00:00", T + DAY + 0.5), ("2030-03-18T17:46:40.569377123+00:00", T + DAY + 0.569377), ("2030-03-18T17:46:40Z", T + DAY)]:
        end, why = daemon._weekly_end({"weekly_all": {"resets_at": text}})
        assert why == "" and end == pytest.approx(want, abs=1e-6), text


@pytest.mark.parametrize("end, moves", [
    (T - 1, False), (T, False),            # over, and 'over' includes the very second
    (T + 1, True),                         # still open
    ("none", True),                        # the row names no end: nothing to have ended, still a candidate (the library ranks it last in its band)
    ("next tuesday", False), ("2030-03-17T18:00:00", False),   # cannot tell whether it ended (not a time / no zone): the rank is a guess
])
def test_prefer_goes_by_the_rank_only_when_the_weekly_window_is_known_to_be_open(tmp_path, monkeypatch, end, moves):
    w = World(tmp_path, monkeypatch, rows=[a_row(end), C_ROW])
    assert w.run() == (A if moves else C)
    assert (A in w.probed) is moves, "a candidate that cannot be taken is not asked (and one that can is)"


def test_the_next_candidate_ahead_gets_its_turn(tmp_path, monkeypatch):
    w = World(tmp_path, monkeypatch, order=(A, B, C), rows=[a_row(T - 300), row(B, read_at=T - 120, week_end=T + 2 * DAY), C_ROW])
    assert w.run() == B and w.probed == [C, B]


def test_an_ended_window_on_the_active_account_does_not_hold_the_pool(tmp_path, monkeypatch):
    # c just renewed: its next renewal is the farthest of all, so leaving it is what the fresh order would do too
    w = World(tmp_path, monkeypatch, rows=[a_row(T + 7 * DAY, read_at=T - 120), row(C, read_at=T - 1800, week_end=T - 300, week=78, session=100)])
    assert w.run() == A


def test_the_5h_window_is_not_this_rule(tmp_path, monkeypatch):
    r = a_row(T + 7 * DAY, read_at=T - 120)
    r["session"]["resets_at"] = iso(T - 60)
    assert World(tmp_path, monkeypatch, rows=[r, C_ROW]).run() == A


@pytest.mark.parametrize("end, back", [(T - 10, False), (T + 7 * DAY, True)])
def test_the_failback_waits_for_a_collection_of_the_window_in_course(tmp_path, monkeypatch, capsys, end, back):
    w = World(tmp_path, monkeypatch, rows=[a_row(end, read_at=T - 30), C_ROW])    # always read AFTER a's stored reset (T - 60); in the first case its weekly window ended after that
    w.state["exhausted"] = {A: {"reset_epoch": T - 60, "claim": "five_hour", "seen": T - 3600, "why": "rejected"}}
    assert (w.run() == A) is back and (A in w.state["exhausted"]) is not back and w.probed == [C]
    assert ("waiting for a usage collection of a@t.test" in capsys.readouterr().err) is not back


@pytest.mark.parametrize("end, said", [(T - 300, "its weekly window ended 2030-03-17T17:41:40Z"), ("next tuesday", "its weekly reset time 'next tuesday' cannot be read")])
def test_a_due_minute_says_why_the_candidate_was_left_out(tmp_path, monkeypatch, capsys, end, said):
    w = World(tmp_path, monkeypatch, rows=[a_row(end), C_ROW])
    w.run()
    assert "ranks ahead of" not in capsys.readouterr().err, "not a minute that is a multiple of 10: the run says nothing about it"
    monkeypatch.setenv("CLAUDE_POOL_NOW", str(T + 240))                           # a due minute (the note is said every 10th minute)
    w.run()
    assert f"prefer: {A} ranks ahead of {C} but is not a candidate this run - {said}" in capsys.readouterr().err
