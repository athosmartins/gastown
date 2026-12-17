#!/usr/bin/env python3
"""Selftest: the READY-STALL detector never reads "could not tell" as "nobody waits", and never goes dark without saying so (ga-gn8qv3eg, gate round 1).

THE TWO HOLES THE GATE FOUND (reviewer 1, class error-vs-empty), both in gate-health-monitor.py:
 1. read_ready_ages() dropped every marker whose updated_at / created_at did not parse, then returned what was left. With markers ready but
    NONE readable it returned [] and the decision read [] as "ok: no ready marker has waited more than 1800 s" (and reset the episode flag).
    The ruler could not know how long they waited and answered as if it knew nobody waits. Now: the readers COUNT the unreadable ones; no
    readable age at all = None = "skip"; a young readable marker beside unreadable ones is "skip" too (the unreadable one may be the old one).
 2. A "skip" (bd list failed, guard_queued log unreadable, gc off PATH) printed nothing and was not counted, so the detector built for
    "nobody knew the guard was dead" could itself be blind with the same output as healthy. Now: after READY_STALL_BLIND_POLLS consecutive
    blind skips ONE `[READY-STALL] blind: <why>` line goes out per episode; the first non-blind cycle clears it. A stated pause (quota
    exhausted, switch off) is a skip that SEES, so it is not blindness and does not count.

(The locked selftest gate-ready-stall.selftest.py pins the rest of the contract and is not touched: repro-lock.)

Run:  python3 gate-ready-stall-blind.selftest.py     Exit 0 = all pass.   GATE_HEALTH_MONITOR_PATH=<other copy> for A/B.
"""
import importlib.util
import json
import os
import pathlib
import sys
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))


def load():
    spec = importlib.util.spec_from_file_location("gate_health_monitor_ready_stall_blind", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


M = load()
H = 3600
NOW = 1_800_000_000.0


def iso(sec_ago):
    import datetime
    return datetime.datetime.fromtimestamp(NOW - sec_ago, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def bd_list(beads, rc=0, raw=None):
    """A fake `gc bd list` result for subprocess.run."""
    return mock.Mock(returncode=rc, stdout=raw if raw is not None else json.dumps(beads), stderr="")


def read(beads, **kw):
    with mock.patch.object(M.subprocess, "run", return_value=bd_list(beads, **kw)):
        return M.read_ready_ages(now=NOW)


def decide(ages, unreadable, adm=0, quota="ok", switch="on"):
    return M.ready_stall_decision(ages, adm, quota, switch, unreadable=unreadable)


class ReadAges(unittest.TestCase):
    """Hole 1: a marker whose age cannot be read is COUNTED, never silently dropped."""

    def test_all_ready_markers_unreadable_is_none_not_empty(self):
        ages, unreadable = read([{"id": "m1", "updated_at": "garbage-format", "labels": []}])
        self.assertIsNone(ages)                    # the old code returned [] here, which the decision read as "nobody waits"
        self.assertEqual(unreadable, 1)

    def test_missing_both_stamps_is_unreadable(self):
        ages, unreadable = read([{"id": "m1", "labels": []}])
        self.assertIsNone(ages)
        self.assertEqual(unreadable, 1)

    def test_a_stamp_in_the_future_is_unreadable_not_young(self):
        ages, unreadable = read([{"id": "m1", "updated_at": iso(-3 * H)}])
        self.assertIsNone(ages)
        self.assertEqual(unreadable, 1)

    def test_mixed_keeps_the_readable_and_counts_the_rest(self):
        ages, unreadable = read([{"id": "a", "updated_at": iso(5 * 60)}, {"id": "b", "updated_at": "???"}, {"id": "c", "created_at": iso(2 * H)}])
        self.assertEqual(sorted(int(a) for a in ages), [300, 2 * H])
        self.assertEqual(unreadable, 1)

    def test_no_ready_markers_is_an_empty_list_and_zero_unreadable(self):
        self.assertEqual(read([]), ([], 0))                             # `bd list --json` prints [] when nothing matches (measured 17/12)

    def test_zero_bytes_with_rc_0_is_unreadable_not_empty(self):
        # ga-gn8qv3eg (gate round 2, same class as hole 1): the answer for "nothing matches" is the JSON document [], so a reply of NO bytes is not
        # that answer. Read as [] it said "nobody waits" for a bd that printed nothing: the detector meant to not go dark would have gone dark, quietly.
        self.assertEqual(read([], raw=""), (None, 0))
        self.assertEqual(read([], raw="  \n"), (None, 0))

    def test_superseded_markers_are_not_waiting_and_not_counted(self):
        ages, unreadable = read([{"id": "s", "updated_at": "???", "labels": ["gate-status:superseded"]}, {"id": "a", "updated_at": iso(60)}])
        self.assertEqual([int(a) for a in ages], [60])
        self.assertEqual(unreadable, 0)

    def test_list_that_cannot_be_read_is_none_and_zero(self):
        self.assertEqual(read([], rc=1), (None, 0))                     # bd failed
        self.assertEqual(read([], raw="not json"), (None, 0))           # garbage
        self.assertEqual(read([], raw='{"a": 1}'), (None, 0))           # not a list
        with mock.patch.object(M.subprocess, "run", side_effect=OSError("no gc")):
            self.assertEqual(M.read_ready_ages(now=NOW), (None, 0))


class Decision(unittest.TestCase):
    def test_unreadable_age_beside_a_young_one_is_skip_not_ok(self):
        self.assertEqual(decide([60], 1)[0], "skip")

    def test_unreadable_age_with_no_readable_marker_is_skip(self):
        self.assertEqual(decide(None, 2)[0], "skip")

    def test_an_old_readable_marker_still_alarms_whatever_else_is_unreadable(self):
        self.assertEqual(decide([3 * H], 4)[0], "alarm")

    def test_an_admission_in_the_window_clears_it_even_with_unreadable_ages(self):
        self.assertEqual(decide([60], 1, adm=2)[0], "ok")

    def test_nothing_unreadable_keeps_the_old_answers(self):
        self.assertEqual(decide([], 0)[0], "ok")
        self.assertEqual(decide([60], 0)[0], "ok")

    def test_the_reason_names_the_blindness(self):
        verdict, why = decide([60], 3)
        self.assertEqual(verdict, "skip")
        self.assertTrue(why.startswith("blind:"), why)
        self.assertIn("3", why)

    def test_a_stated_pause_is_not_blindness(self):
        verdict, why = decide([3 * H], 0, quota="limited")
        self.assertEqual(verdict, "skip")
        self.assertFalse(why.startswith("blind:"), why)


class Blind(unittest.TestCase):
    """Hole 2: a detector that cannot see says so, once per episode, after N consecutive blind polls."""

    def run_ticks(self, seq, n=None, **kw):
        """seq: list of (ready_ages, admissions, unreadable, quota). Returns (state, sent_alarms, blind_lines)."""
        sent, blind, st = [], [], {}
        for ages, adm, unr, quota in seq:
            M.ready_stall_tick(st, ages, adm, quota, "on", lambda m: (sent.append(m), True)[1], unreadable=unr, blind=blind.append, **kw)
        return st, sent, blind

    def test_threshold_is_three_polls_by_default(self):
        self.assertEqual(M.READY_STALL_BLIND_POLLS, 3)

    def test_three_blind_polls_say_so_once(self):
        _, sent, blind = self.run_ticks([(None, 0, 0, "ok")] * 3)
        self.assertEqual(sent, [])                      # still no alarm: it does not know
        self.assertEqual(len(blind), 1)
        self.assertTrue(blind[0].startswith("[READY-STALL] blind:"), blind[0])
        self.assertIn("ready list unreadable", blind[0])

    def test_two_blind_polls_stay_quiet(self):
        _, _, blind = self.run_ticks([(None, 0, 0, "ok")] * 2)
        self.assertEqual(blind, [])

    def test_a_long_blind_stretch_is_one_line_not_one_per_cycle(self):
        _, _, blind = self.run_ticks([(None, 0, 0, "ok")] * 20)
        self.assertEqual(len(blind), 1)

    def test_a_healthy_poll_clears_the_episode_and_the_next_one_speaks_again(self):
        _, _, blind = self.run_ticks([(None, 0, 0, "ok")] * 3 + [([], 0, 0, "ok")] + [(None, 0, 0, "ok")] * 3)
        self.assertEqual(len(blind), 2)

    def test_the_streak_must_be_consecutive(self):
        _, _, blind = self.run_ticks([(None, 0, 0, "ok"), (None, 0, 0, "ok"), ([], 0, 0, "ok"), (None, 0, 0, "ok"), (None, 0, 0, "ok")])
        self.assertEqual(blind, [])

    def test_admission_log_unreadable_counts_too(self):
        _, _, blind = self.run_ticks([([3 * H], None, 0, "ok")] * 3)
        self.assertEqual(len(blind), 1)
        self.assertIn("admission log unreadable", blind[0])

    def test_unreadable_ages_count_too_and_say_how_many(self):
        _, _, blind = self.run_ticks([([60], 0, 2, "ok")] * 3)
        self.assertEqual(len(blind), 1)
        self.assertIn("2", blind[0])

    def test_a_stated_pause_does_not_count_as_blind(self):
        _, _, blind = self.run_ticks([([3 * H], 0, 0, "limited")] * 6)
        self.assertEqual(blind, [])

    def test_a_pause_in_the_middle_breaks_the_streak(self):
        _, _, blind = self.run_ticks([(None, 0, 0, "ok"), (None, 0, 0, "ok"), ([3 * H], 0, 0, "limited"), (None, 0, 0, "ok")])
        self.assertEqual(blind, [])

    def test_blind_does_not_touch_the_alarm_flag(self):
        sent, blind, st = [], [], {}
        send = lambda m: (sent.append(m), True)[1]
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", send, blind=blind.append)             # alarm goes out
        for _ in range(4):
            M.ready_stall_tick(st, None, 0, "ok", "on", send, blind=blind.append)            # then blind
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", send, blind=blind.append)             # same episode: no second alarm
        self.assertEqual(len(sent), 1)
        self.assertEqual(len(blind), 1)

    def test_default_sink_is_the_monitors_emit(self):
        st = {}
        with mock.patch.object(M, "emit") as emit:
            for _ in range(3):
                M.ready_stall_tick(st, None, 0, "ok", "on", lambda m: True)
        self.assertEqual(emit.call_count, 1)
        self.assertIn("[READY-STALL] blind", emit.call_args.args[0])

    def test_recovery_after_a_blind_episode_is_logged(self):
        st, blind = {}, []
        with mock.patch("builtins.print") as pr:
            for _ in range(3):
                M.ready_stall_tick(st, None, 0, "ok", "on", lambda m: True, blind=blind.append)
            M.ready_stall_tick(st, [], 0, "ok", "on", lambda m: True, blind=blind.append)
        self.assertTrue(any("sees again" in str(c.args[0]) for c in pr.call_args_list if c.args))

    def test_the_old_call_shape_still_works(self):
        st, sent = {}, []
        self.assertEqual(M.ready_stall_tick(st, [3 * H], 0, "ok", "on", lambda m: (sent.append(m), True)[1]), "alarm")
        self.assertEqual(len(sent), 1)


class Wiring(unittest.TestCase):
    def test_the_live_loop_hands_the_unreadable_count_to_the_tick(self):
        text = SRC.read_text()
        loop = text.index("while True:")
        call = text.index("ready_stall_tick(", loop)
        window = text[loop:call + 600]
        self.assertIn("read_ready_ages()", window)
        self.assertIn("unreadable=", text[call:call + 600],
                      "the loop reads the unreadable count but never gives it to ready_stall_tick")


if __name__ == "__main__":
    unittest.main(verbosity=1)
