#!/usr/bin/env python3
"""Selftest: an OLD `cota=` line in the dispatcher log is not a reading of the quota (ga-gn8qv3eg.1, item 3).

THE BUG. read_quota() (gate-health-monitor.py) takes the LAST `cota=` line of the dispatcher log and trusts it whatever its age. The dispatcher
writes that line only when a queued marker reaches the headroom step. So a guard that dies DURING or AFTER a quota stop leaves `cota=LIMITED` as the
last line for good, and the READY-STALL alarm reads it as "a pause, not an outage" (ready_stall_decision: quota == "limited" -> skip) for as long as
nobody writes a newer one: the very outage the alarm exists for (15-16/12: ready markers waiting 24 h, nobody told) stays mute under a stale pause.

THE CONTRACT. The line carries a timestamp ("[YYYY-MM-DD HH:MM:SS]", local time). Three answers, never collapsed:
  - a readable timestamp, young enough       -> the line's own value ("limited" / "ok");
  - a readable timestamp, TOO OLD            -> "unknown" (the memory of a reading is not a reading);
  - no readable timestamp / in the future    -> "unknown" (a line that cannot say when it was written cannot vouch for now, and "limited" is the
                                                answer that hides the alarm, so it is the one that must never come from a doubt).
"unknown" does not hide the alarm (ready_stall_decision), "limited" does.

Run:  python3 gate-quota-line-age.selftest.py     Exit 0 = all pass.   GATE_HEALTH_MONITOR_PATH=<other copy> for A/B.
"""
import importlib.util
import os
import pathlib
import tempfile
import time
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))
H = 3600


def load():
    spec = importlib.util.spec_from_file_location("gate_health_monitor_quota_age", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


M = load()


def stamp(ago_sec):
    """The dispatcher's log prefix for a line written `ago_sec` seconds ago (negative = in the future)."""
    return time.strftime("[%Y-%m-%d %H:%M:%S]", time.localtime(time.time() - ago_sec))


def headroom(ago_sec, cota, prefix=True):
    """A headroom line as quality-gate-dispatcher.sh writes it (DEFER when the quota is limited, OK otherwise)."""
    verb = "DEFER" if cota == "LIMITED" else "OK"
    body = ("[quality-gate-dispatcher] Headroom %s: gate em 2 runs (Dolt cpu=3%% [ambient; post-janitor=3%%] lat=40ms / cota=%s / swap_free=900MB "
            "mem_pressure=1 disk_free=40000MB) - reason; ceiling=2 reviewers (ga-cw4pm).\n" % (verb, cota))
    return (stamp(ago_sec) + " " + body) if prefix else body


def other(ago_sec):
    """A line of the same log that says nothing about the quota."""
    return "%s [quality-gate-dispatcher] Found 0 queued marker(s)\n" % stamp(ago_sec)


def quota_of(text):
    """What read_quota() answers for a dispatcher log with this content."""
    with tempfile.TemporaryDirectory() as td:
        p = pathlib.Path(td) / "quality-gate-dispatcher.log"
        p.write_text(text)
        with mock.patch.object(M, "DISPATCH_LOG", str(p)):
            return M.read_quota()


class FreshLinesStillDecide(unittest.TestCase):
    """The guard rails: the fix must not turn a live reading into "unknown"."""

    def test_a_fresh_limited_line_is_limited(self):
        self.assertEqual(quota_of(headroom(30, "LIMITED")), "limited")

    def test_a_fresh_ok_line_is_ok(self):
        self.assertEqual(quota_of(headroom(30, "ok")), "ok")

    def test_the_last_line_decides_when_both_are_fresh(self):
        self.assertEqual(quota_of(headroom(120, "LIMITED") + headroom(30, "ok")), "ok")
        self.assertEqual(quota_of(headroom(120, "ok") + headroom(30, "LIMITED")), "limited")

    def test_an_unreadable_checker_line_is_unknown_even_when_fresh(self):
        self.assertEqual(quota_of(headroom(30, "ilegivel(fail-open)")), "unknown")

    def test_no_cota_line_at_all_is_unknown(self):
        self.assertEqual(quota_of(other(30) + other(10)), "unknown")

    def test_a_missing_log_is_unknown(self):
        with mock.patch.object(M, "DISPATCH_LOG", str(pathlib.Path(tempfile.gettempdir()) / "no-such-dispatcher-log-for-quota-age")):
            self.assertEqual(M.read_quota(), "unknown")


class OldLinesAreNotAReading(unittest.TestCase):
    """The bug: each of these returned the line's own value (usually "limited") and so hid the READY-STALL alarm."""

    def test_an_old_limited_line_is_unknown_not_limited(self):
        self.assertEqual(quota_of(headroom(3 * H, "LIMITED")), "unknown")

    def test_an_old_ok_line_is_unknown_not_ok(self):
        self.assertEqual(quota_of(headroom(3 * H, "ok")), "unknown")

    def test_a_fresh_line_about_something_else_does_not_refresh_an_old_cota_line(self):
        self.assertEqual(quota_of(headroom(3 * H, "LIMITED") + other(20)), "unknown")

    def test_a_newer_reading_still_replaces_an_old_one(self):
        self.assertEqual(quota_of(headroom(3 * H, "LIMITED") + headroom(30, "ok")), "ok")


class AStampThatCannotBeTrustedIsNotAnAge(unittest.TestCase):
    def test_a_limited_line_without_a_timestamp_is_unknown(self):
        self.assertEqual(quota_of(headroom(30, "LIMITED", prefix=False)), "unknown")

    def test_a_limited_line_with_a_garbage_timestamp_is_unknown(self):
        self.assertEqual(quota_of("[2026-13-45 99:99:99] " + headroom(0, "LIMITED", prefix=False)), "unknown")

    def test_a_limited_line_from_the_future_is_unknown(self):
        self.assertEqual(quota_of(headroom(-1 * H, "LIMITED")), "unknown")

    def test_a_limited_line_cut_in_the_middle_by_the_tail_read_is_unknown(self):
        # read_quota() reads only the last 200 000 bytes, so the first line it sees may be a fragment with no prefix
        self.assertEqual(quota_of("hr_mem_pressure=1 disk_free=40000MB) - reason; cota=LIMITED ceiling=2\n"), "unknown")


class TheAlarmIsNotMutedByAStalePause(unittest.TestCase):
    """The effect: ready markers waiting 3 h, zero admissions, and the only quota evidence is an old LIMITED line."""

    def decide(self, text):
        return M.ready_stall_decision([3 * H], 0, quota_of(text), "on")[0]

    def test_a_stale_limited_line_no_longer_hides_the_alarm(self):
        self.assertEqual(self.decide(headroom(3 * H, "LIMITED")), "alarm")

    def test_a_fresh_limited_line_is_still_a_legitimate_pause(self):
        self.assertEqual(self.decide(headroom(30, "LIMITED")), "skip")

    def test_a_limited_line_without_a_timestamp_does_not_hide_the_alarm(self):
        self.assertEqual(self.decide(headroom(30, "LIMITED", prefix=False)), "alarm")


if __name__ == "__main__":
    unittest.main(verbosity=1)
