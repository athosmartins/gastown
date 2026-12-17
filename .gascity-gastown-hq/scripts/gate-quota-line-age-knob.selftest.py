#!/usr/bin/env python3
"""Selftest: the age limit of a `cota=` reading, to the second, and its knob (ga-gn8qv3eg.1, item 3).

gate-quota-line-age.selftest.py (locked) pins the behaviour that matters (old, unstamped and future lines are "unknown", fresh ones decide) with
lines that are obviously old or obviously fresh, through read_quota(). This file pins the edges, which that file deliberately leaves free: the pure
function with an injected clock and limit, "exactly at the limit" counts as fresh, and the default limit / the environment override.

Run:  python3 gate-quota-line-age-knob.selftest.py     Exit 0 = all pass.   GATE_HEALTH_MONITOR_PATH=<other copy> for A/B.
"""
import importlib.util
import os
import pathlib
import time
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))
NOW = 1_800_000_000          # a fixed instant (mid January): the stamps below are built from it, so nothing here depends on the wall clock


def load(env=None):
    with mock.patch.dict(os.environ, env or {}):
        spec = importlib.util.spec_from_file_location("gate_health_monitor_quota_knob", SRC)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
    return mod


M = load()


def line(ago_sec, cota="LIMITED", now=NOW):
    return time.strftime("[%Y-%m-%d %H:%M:%S] ", time.localtime(now - ago_sec)) + "[quality-gate-dispatcher] Headroom DEFER: ... / cota=%s / ..." % cota


class Edges(unittest.TestCase):
    def q(self, ago, limit=600, cota="LIMITED"):
        return M.quota_from_log_lines([line(ago, cota)], now=NOW, max_age=limit)

    def test_a_line_written_this_second_is_a_reading(self):
        self.assertEqual(self.q(0), "limited")

    def test_exactly_at_the_limit_is_still_a_reading(self):
        self.assertEqual(self.q(600), "limited")

    def test_one_second_past_the_limit_is_not(self):
        self.assertEqual(self.q(601), "unknown")

    def test_one_second_in_the_future_is_not_a_reading(self):
        self.assertEqual(self.q(-1), "unknown")

    def test_a_limit_of_zero_accepts_only_this_second(self):
        self.assertEqual(self.q(0, limit=0), "limited")
        self.assertEqual(self.q(1, limit=0), "unknown")

    def test_ok_obeys_the_same_limit(self):
        self.assertEqual(self.q(600, cota="ok"), "ok")
        self.assertEqual(self.q(601, cota="ok"), "unknown")

    def test_the_clock_is_the_one_given_not_the_wall_clock(self):
        # the same line, judged at two instants: fresh at the first, old at the second
        l = line(0)
        self.assertEqual(M.quota_from_log_lines([l], now=NOW + 10, max_age=60), "limited")
        self.assertEqual(M.quota_from_log_lines([l], now=NOW + 3600, max_age=60), "unknown")

    def test_no_line_is_unknown_whatever_the_clock(self):
        self.assertEqual(M.quota_from_log_lines([], now=NOW, max_age=600), "unknown")
        self.assertEqual(M.quota_from_log_lines(["[quality-gate-dispatcher] nothing about the quota"], now=NOW, max_age=600), "unknown")


class TheKnob(unittest.TestCase):
    def test_the_default_limit_is_the_age_at_which_the_monitor_calls_the_dispatcher_log_dead(self):
        self.assertEqual(M.QUOTA_LINE_MAX_AGE_SEC, M.ENGINE_STALL_SEC)

    def test_the_default_limit_is_used_when_none_is_given(self):
        now = time.time()
        fresh = time.strftime("[%Y-%m-%d %H:%M:%S] cota=LIMITED", time.localtime(now - M.QUOTA_LINE_MAX_AGE_SEC + 30))
        stale = time.strftime("[%Y-%m-%d %H:%M:%S] cota=LIMITED", time.localtime(now - M.QUOTA_LINE_MAX_AGE_SEC - 30))
        self.assertEqual(M.quota_from_log_lines([fresh]), "limited")
        self.assertEqual(M.quota_from_log_lines([stale]), "unknown")

    def test_the_environment_moves_the_limit(self):
        m = load({"GATE_QUOTA_LINE_MAX_AGE_SEC": "60"})
        self.assertEqual(m.QUOTA_LINE_MAX_AGE_SEC, 60)
        now = time.time()
        l90 = time.strftime("[%Y-%m-%d %H:%M:%S] cota=LIMITED", time.localtime(now - 90))
        l30 = time.strftime("[%Y-%m-%d %H:%M:%S] cota=LIMITED", time.localtime(now - 30))
        self.assertEqual(m.quota_from_log_lines([l90]), "unknown")
        self.assertEqual(m.quota_from_log_lines([l30]), "limited")


if __name__ == "__main__":
    unittest.main(verbosity=1)
