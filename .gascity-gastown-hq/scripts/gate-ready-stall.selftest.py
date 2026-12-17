#!/usr/bin/env python3
"""Selftest: gate-health-monitor.py alarms on the EFFECT "ready markers wait, nothing is admitted" (ga-gn8qv3eg, item 2).

THE BUG. 15/12 21:35 to 16/12 21:17 the gate guard died in every round (rc=1, step 0b.1) and 12 markers sat in gate-status:ready for
24 h. Every existing check looked at markers that were queued / claimed / in error, or at a dispatcher log that kept sweeping
("Found 0 queued marker(s)"), so nobody was told. The cause is fixed; this pins the cause-independent alarm: markers have been
gate-status:ready for more than 30 min AND the guard admitted NOTHING (no `guard_queued` event) in those 30 min, with no exhausted quota
and no switch turned off. Sent ONCE per episode (1 mail to the mayor + 1 notify), not on every cycle.

Three states, never collapsed: a list / log that cannot be read is "skip" (inert: no alarm, nothing reset), not "no markers"; a quota or
switch that cannot be read is "unknown" and does not hide an alarm (a pause the gate cannot prove is not a pause).

Run:  python3 gate-ready-stall.selftest.py     Exit 0 = all pass.   GATE_HEALTH_MONITOR_PATH=<other copy> for A/B.
"""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))


def load():
    spec = importlib.util.spec_from_file_location("gate_health_monitor_ready_stall", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


M = load()
H = 3600


def fresh(text):
    """A dispatcher log line written just now. ga-gn8qv3eg.1 (item 3): a `cota=` line only counts as a reading of the quota with a readable, recent
    "[YYYY-MM-DD HH:MM:SS]" stamp; the age rules themselves are pinned in gate-quota-line-age.selftest.py."""
    return time.strftime("[%Y-%m-%d %H:%M:%S] ", time.localtime()) + text


class Decision(unittest.TestCase):
    def d(self, ages, adm, quota="ok", switch="on"):
        return M.ready_stall_decision(ages, adm, quota, switch)[0]

    def test_alarm_when_old_ready_marker_and_zero_admissions(self):
        self.assertEqual(self.d([31 * 60], 0), "alarm")

    def test_oldest_marker_counts_not_the_newest(self):
        self.assertEqual(self.d([2 * 60, 45 * 60, 5 * 60], 0), "alarm")

    def test_young_ready_markers_are_not_a_stall(self):
        self.assertEqual(self.d([29 * 60, 60], 0), "ok")

    def test_an_admission_in_the_window_clears_it(self):
        self.assertEqual(self.d([3 * H], 1), "ok")

    def test_no_ready_markers_is_ok(self):
        self.assertEqual(self.d([], 0), "ok")

    def test_unreadable_ready_list_is_skip_not_ok(self):
        self.assertEqual(self.d(None, 0), "skip")

    def test_unreadable_admission_log_is_skip_not_zero(self):
        self.assertEqual(self.d([3 * H], None), "skip")

    def test_exhausted_quota_is_a_legitimate_pause(self):
        self.assertEqual(self.d([3 * H], 0, quota="limited"), "skip")

    def test_switch_off_is_a_legitimate_pause(self):
        self.assertEqual(self.d([3 * H], 0, switch="off"), "skip")

    def test_unknown_quota_or_switch_does_not_hide_the_alarm(self):
        self.assertEqual(self.d([3 * H], 0, quota="unknown", switch="unknown"), "alarm")


class Tick(unittest.TestCase):
    def test_one_alarm_per_episode_not_per_cycle(self):
        sent = []
        st = {}
        for _ in range(6):
            M.ready_stall_tick(st, [3 * H], 0, "ok", "on", lambda msg: (sent.append(msg), True)[1])
        self.assertEqual(len(sent), 1)

    def test_condition_clearing_starts_a_new_episode(self):
        sent = []
        st = {}
        send = lambda msg: (sent.append(msg), True)[1]
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", send)
        M.ready_stall_tick(st, [3 * H], 5, "ok", "on", send)      # admissions came back
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", send)      # and stopped again
        self.assertEqual(len(sent), 2)

    def test_a_skip_neither_alarms_nor_resets(self):
        sent = []
        st = {}
        send = lambda msg: (sent.append(msg), True)[1]
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", send)
        M.ready_stall_tick(st, None, 0, "ok", "on", send)         # list unreadable this cycle
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", send)
        self.assertEqual(len(sent), 1)

    def test_a_failed_send_is_retried_next_cycle(self):
        calls = []
        st = {}
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", lambda msg: (calls.append(msg), False)[1])
        M.ready_stall_tick(st, [3 * H], 0, "ok", "on", lambda msg: (calls.append(msg), True)[1])
        self.assertEqual(len(calls), 2)

    def test_message_says_what_is_stuck(self):
        sent = []
        M.ready_stall_tick({}, [50 * 60, 3 * 60], 0, "ok", "on", lambda msg: (sent.append(msg), True)[1])
        self.assertIn("2", sent[0])          # how many markers wait
        self.assertIn("50", sent[0])         # the oldest wait, in minutes


class Readers(unittest.TestCase):
    def test_admissions_counts_guard_queued_in_window_only(self):
        now = 1_800_000_000.0
        def ts(sec):
            import datetime
            return datetime.datetime.fromtimestamp(now - sec, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        lines = [
            json.dumps({"ts": ts(10 * 60), "event": "guard_queued", "bead": "a"}),
            json.dumps({"ts": ts(40 * 60), "event": "guard_queued", "bead": "b"}),     # outside 30 min
            json.dumps({"ts": ts(5 * 60), "event": "autorebase_retry", "bead": "c"}),  # not an admission
            "not json",
        ]
        self.assertEqual(M.count_admissions_in_text(lines, 30 * 60, now), 1)

    def test_admissions_file_missing_is_none_not_zero(self):
        self.assertIsNone(M.count_admissions(pathlib.Path(tempfile.gettempdir()) / "no-such-qg.jsonl", 1800))

    def test_quota_from_dispatcher_log_tail(self):
        self.assertEqual(M.quota_from_log_lines([fresh("x cota=ok y"), fresh("Headroom DEFER ... cota=LIMITED / swap")]), "limited")
        self.assertEqual(M.quota_from_log_lines([fresh("Headroom ... cota=LIMITED"), fresh("Headroom ... cota=ok /")]), "ok")
        self.assertEqual(M.quota_from_log_lines([fresh("cota=ilegivel(fail-open)")]), "unknown")
        self.assertEqual(M.quota_from_log_lines([]), "unknown")

    def test_switch_from_launchctl_rc(self):
        self.assertEqual(M.switch_from_launchctl_rc(0), "on")
        self.assertEqual(M.switch_from_launchctl_rc(113), "off")
        self.assertEqual(M.switch_from_launchctl_rc(None), "unknown")
        self.assertEqual(M.switch_from_launchctl_rc(1), "unknown")


class Send(unittest.TestCase):
    def test_one_mail_to_mayor_and_one_notify(self):
        with mock.patch.object(M.subprocess, "run") as run:
            run.return_value = mock.Mock(returncode=0)
            self.assertTrue(M.ready_stall_send("2 marcadores ready ha 50 min"))
        argvs = [c.args[0] for c in run.call_args_list]
        mails = [a for a in argvs if "mail" in a and "send" in a]
        self.assertEqual(len(mails), 1)
        self.assertIn("mayor", mails[0])
        self.assertEqual(len([a for a in argvs if a[0].endswith("notify")]), 1)

    def test_notify_still_goes_when_mail_fails(self):
        def fake(argv, **kw):
            if "mail" in argv:
                raise OSError("no gc")
            return mock.Mock(returncode=0)
        with mock.patch.object(M.subprocess, "run", side_effect=fake):
            self.assertTrue(M.ready_stall_send("x"))

    def test_both_failing_reports_false(self):
        with mock.patch.object(M.subprocess, "run", side_effect=OSError("down")):
            self.assertFalse(M.ready_stall_send("x"))


class Wiring(unittest.TestCase):
    def test_the_live_loop_calls_the_check(self):
        text = SRC.read_text()
        loop = text.index("while True:")
        self.assertGreater(text.index("ready_stall_tick(", loop), loop,
                           "ready_stall_tick is defined but never called from the monitor's main loop")


if __name__ == "__main__":
    unittest.main(verbosity=1)
