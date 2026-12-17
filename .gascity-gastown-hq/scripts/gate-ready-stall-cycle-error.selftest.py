#!/usr/bin/env python3
"""Selftest: a READY-STALL cycle that RAISES is a blind poll, not a silent one (ga-gn8qv3eg.1, item 2).

THE BUG. The monitor's main loop wraps the READY-STALL check in `except Exception` and only prints "check failed this cycle". The detector
built for "nobody knew the guard was dead" then goes mute the same way: an exception on EVERY cycle prints one line per cycle into a log nobody
reads, never reaches the `[READY-STALL] blind:` warning (which counts only the blind SKIPS the tick itself reports, in state["blind_polls"]), and so
looks exactly like a healthy detector. The tick already counts "I could not read the list / the log / the ages"; a cycle that could not even
finish is the same blindness and must count the same, in the same counter, with the same once-per-episode warning and the same recovery line.

WHAT THIS RUNS. The REAL main loop: the text under `if __name__ == "__main__":` is executed inside the monitor module, in a scratch directory, with
every external call faked (subprocess.run answers an empty JSON list, time.sleep ends the run after the scripted number of cycles) and
read_quota() scripted per cycle (an exception instance = that cycle raises). Nothing here names a helper that does not exist yet: the loop is the
unit under test, so the fix is free to choose how it counts.

Run:  python3 gate-ready-stall-cycle-error.selftest.py     Exit 0 = all pass.   GATE_HEALTH_MONITOR_PATH=<other copy> for A/B.
"""
import contextlib
import importlib.util
import io
import os
import pathlib
import tempfile
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))
MAIN_MARK = 'if __name__ == "__main__":'
BLIND_LINE = "[READY-STALL] blind:"
SEES_AGAIN = "[READY-STALL] sees again"
FAILED_LINE = "[READY-STALL] check failed this cycle"


class StopLoop(BaseException):
    """BaseException on purpose: an `except Exception` inside the loop must not be able to swallow the test's stop signal."""


def load():
    spec = importlib.util.spec_from_file_location("gate_health_monitor_cycle_error", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


BOOM = RuntimeError("boom")


def run_loop(script):
    """Run the monitor's real main loop for len(script) cycles. script[i] is what read_quota() does in cycle i: an exception instance = the READY-STALL
    check raises in that cycle; a string = a healthy answer. The scratch directory has a readable, empty quality-gate.jsonl (zero admissions) and
    `gc bd list` answers [] (no ready marker), so a healthy cycle is verdict "ok" and ends any blind streak.
    Returns (stdout, notify_messages): everything the loop printed and the text of every notify call it made."""
    M = load()
    src = SRC.read_text()
    code = compile("if True:" + src[src.index(MAIN_MARK) + len(MAIN_MARK):], str(SRC), "exec")
    notified, sleeps, out = [], [], io.StringIO()

    def fake_run(argv, *a, **kw):
        if "notify" in os.path.basename(str(argv[0])):
            notified.append(str(argv[-1]))
        return mock.Mock(returncode=0, stdout="[]", stderr="")

    def fake_sleep(sec):
        sleeps.append(sec)
        if len(sleeps) >= len(script):
            raise StopLoop()

    with tempfile.TemporaryDirectory() as td, contextlib.ExitStack() as st:
        (pathlib.Path(td) / ".gc").mkdir()
        (pathlib.Path(td) / ".gc" / "quality-gate.jsonl").write_text("")
        here = os.getcwd()
        os.chdir(td)
        st.callback(os.chdir, here)
        st.enter_context(mock.patch.object(M.subprocess, "run", fake_run))
        st.enter_context(mock.patch.object(M.time, "sleep", fake_sleep))
        st.enter_context(mock.patch.object(M, "READY_STALL_POLL_SEC", 0))   # poll the READY-STALL check in every cycle
        st.enter_context(mock.patch.object(M, "_RACE_CHECK", False))        # the two async-start checks are not under test
        st.enter_context(mock.patch.object(M, "read_quota", side_effect=list(script)))
        st.enter_context(contextlib.redirect_stdout(out))
        try:
            exec(code, M.__dict__)
        except StopLoop:
            pass
    return out.getvalue(), notified


def lines_with(out, prefix):
    return [ln for ln in out.splitlines() if ln.startswith(prefix)]


class ACycleThatRaisesIsABlindPoll(unittest.TestCase):
    def test_three_raising_cycles_in_a_row_say_blind_once(self):
        out, notified = run_loop([BOOM] * 3)
        self.assertEqual(len(lines_with(out, BLIND_LINE)), 1, out)
        self.assertEqual(len([m for m in notified if "blind" in m]), 1, notified)

    def test_the_warning_says_what_raised(self):
        out, _ = run_loop([BOOM] * 3)
        blind = lines_with(out, BLIND_LINE)
        self.assertTrue(blind and "RuntimeError" in blind[0], out)

    def test_a_long_run_of_raising_cycles_is_one_warning_not_one_per_cycle(self):
        out, notified = run_loop([BOOM] * 8)
        self.assertEqual(len(lines_with(out, BLIND_LINE)), 1, out)
        self.assertEqual(len([m for m in notified if "blind" in m]), 1, notified)

    def test_the_first_healthy_cycle_after_the_warning_says_it_sees_again(self):
        out, _ = run_loop([BOOM] * 3 + ["ok"])
        self.assertEqual(len(lines_with(out, BLIND_LINE)), 1, out)
        self.assertEqual(len(lines_with(out, SEES_AGAIN)), 1, out)

    def test_a_new_episode_after_recovery_warns_again(self):
        out, _ = run_loop([BOOM] * 3 + ["ok"] + [BOOM] * 3)
        self.assertEqual(len(lines_with(out, BLIND_LINE)), 2, out)


class TheGuardRails(unittest.TestCase):
    """What the fix must not change: these pass on today's code and must keep passing."""

    def test_two_raising_cycles_stay_quiet(self):
        out, notified = run_loop([BOOM] * 2)
        self.assertEqual(lines_with(out, BLIND_LINE), [], out)
        self.assertEqual([m for m in notified if "blind" in m], [])

    def test_a_healthy_cycle_in_between_breaks_the_streak(self):
        out, _ = run_loop([BOOM, BOOM, "ok", BOOM, BOOM])
        self.assertEqual(lines_with(out, BLIND_LINE), [], out)

    def test_every_raising_cycle_still_prints_what_raised(self):
        out, _ = run_loop([BOOM] * 3)
        self.assertEqual(len(lines_with(out, FAILED_LINE)), 3, out)
        self.assertIn("boom", out)

    def test_healthy_cycles_say_nothing(self):
        out, notified = run_loop(["ok"] * 4)
        self.assertEqual(lines_with(out, "[READY-STALL]"), [], out)
        self.assertEqual(notified, [])


if __name__ == "__main__":
    unittest.main(verbosity=1)
