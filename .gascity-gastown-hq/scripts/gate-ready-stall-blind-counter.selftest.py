#!/usr/bin/env python3
"""Selftest: ready_stall_note_blind(), the ONE counter of "the READY-STALL detector could not see" (ga-gn8qv3eg.1, item 2).

A blind skip the tick reports (list / log / ages unreadable) and a cycle that RAISED before the tick could finish are the same thing from outside: a
detector that says nothing. They feed one streak in state["blind_polls"], say so once per episode (READY_STALL_BLIND_POLLS in a row), and the first
cycle that is not blind clears it and says "sees again". The behaviour of the REAL main loop is pinned by gate-ready-stall-cycle-error.selftest.py
(locked); this file pins the helper's own contract and how it combines with the tick.

Run:  python3 gate-ready-stall-blind-counter.selftest.py     Exit 0 = all pass.   GATE_HEALTH_MONITOR_PATH=<other copy> for A/B.
"""
import importlib.util
import os
import pathlib
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))


def load():
    spec = importlib.util.spec_from_file_location("gate_health_monitor_blind_counter", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


M = load()
N = M.READY_STALL_BLIND_POLLS
RAISED = "blind: the check raised (RuntimeError: boom)"


def healthy_tick(st, said=None):
    """A cycle that reads everything and finds no ready marker: verdict ok, not blind."""
    return M.ready_stall_tick(st, [], 0, "ok", "on", lambda m: True, blind=(said.append if said is not None else None))


def blind_tick(st, said):
    """A cycle whose ready list could not be read: a blind skip."""
    return M.ready_stall_tick(st, None, 0, "ok", "on", lambda m: True, blind=said.append)


class TheHelper(unittest.TestCase):
    def test_it_stays_quiet_below_the_threshold_and_speaks_once_at_it(self):
        st, said = {}, []
        for _ in range(N - 1):
            M.ready_stall_note_blind(st, RAISED, said.append)
        self.assertEqual(said, [])
        M.ready_stall_note_blind(st, RAISED, said.append)
        self.assertEqual(len(said), 1)
        for _ in range(6):
            M.ready_stall_note_blind(st, RAISED, said.append)
        self.assertEqual(len(said), 1)                       # once per episode, not once per cycle

    def test_the_count_is_in_the_state_the_tick_already_uses(self):
        st = {}
        M.ready_stall_note_blind(st, RAISED, lambda m: None)
        self.assertEqual(st["blind_polls"], 1)

    def test_it_says_what_the_blind_message_says(self):
        st, said = {}, []
        for _ in range(N):
            M.ready_stall_note_blind(st, RAISED, said.append)
        self.assertEqual(said, [M.ready_stall_blind_message(RAISED, N)])
        self.assertTrue(said[0].startswith("[READY-STALL] blind:"), said[0])

    def test_the_default_sink_is_the_monitors_emit(self):
        st = {}
        with mock.patch.object(M, "emit") as emit:
            for _ in range(N):
                M.ready_stall_note_blind(st, RAISED)
        self.assertEqual(emit.call_count, 1)
        self.assertIn("[READY-STALL] blind", emit.call_args.args[0])


class OneStreakForBothKindsOfBlindness(unittest.TestCase):
    def test_blind_skips_then_a_raised_cycle_make_one_streak(self):
        st, said = {}, []
        for _ in range(N - 1):
            blind_tick(st, said)
        self.assertEqual(said, [])
        M.ready_stall_note_blind(st, RAISED, said.append)
        self.assertEqual(len(said), 1)

    def test_raised_cycles_then_a_blind_skip_make_one_streak(self):
        st, said = {}, []
        for _ in range(N - 1):
            M.ready_stall_note_blind(st, RAISED, said.append)
        blind_tick(st, said)
        self.assertEqual(len(said), 1)

    def test_a_healthy_cycle_clears_a_streak_made_of_raised_cycles(self):
        st, said = {}, []
        for _ in range(N - 1):
            M.ready_stall_note_blind(st, RAISED, said.append)
        healthy_tick(st, said)
        self.assertEqual(st["blind_polls"], 0)
        for _ in range(N - 1):
            M.ready_stall_note_blind(st, RAISED, said.append)
        self.assertEqual(said, [])                           # the two short streaks did not add up

    def test_the_recovery_line_follows_an_episode_that_raised(self):
        st, said = {}, []
        for _ in range(N):
            M.ready_stall_note_blind(st, RAISED, said.append)
        with mock.patch("builtins.print") as pr:
            healthy_tick(st, said)
        self.assertTrue(any("sees again" in str(c.args[0]) for c in pr.call_args_list if c.args))
        self.assertFalse(st["blind_said"])

    def test_a_new_episode_after_recovery_speaks_again(self):
        st, said = {}, []
        for _ in range(N):
            M.ready_stall_note_blind(st, RAISED, said.append)
        with mock.patch("builtins.print"):                   # the tick prints its "sees again" line; not under test here
            healthy_tick(st, said)
        for _ in range(N):
            M.ready_stall_note_blind(st, RAISED, said.append)
        self.assertEqual(len(said), 2)

    def test_a_raised_cycle_does_not_touch_the_alarm_flag(self):
        st, sent, said = {}, [], []
        send = lambda m: (sent.append(m), True)[1]
        M.ready_stall_tick(st, [3 * 3600], 0, "ok", "on", send)             # the alarm goes out once
        for _ in range(N + 2):
            M.ready_stall_note_blind(st, RAISED, said.append)
        with mock.patch("builtins.print"):                   # the tick prints its "sees again" line; not under test here
            M.ready_stall_tick(st, [3 * 3600], 0, "ok", "on", send)         # same episode: no second alarm
        self.assertEqual(len(sent), 1)
        self.assertEqual(len(said), 1)


if __name__ == "__main__":
    unittest.main(verbosity=1)
