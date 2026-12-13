#!/usr/bin/env python3
"""Selftest: gate-health-monitor.py asks a bead's HOME store, not HQ (ga-vt8x2xu, P0).

THE BUG. still_queued(bead) ran `gc bd show <bead>` against HQ. The `guard_queued` events carry the SOURCE bead
(wa-/ps-/... ids), and `bd show` does not route by prefix: it misses in HQ, runs bd's partial-id fallback
(`LIKE '%<suffix>%'` over all ~62k HQ issues, 20-33 s, several at once in the hq PROCESSLIST) and answers rc=1 anyway,
because the bead lives in the rig store.

THE FIX. A bead whose prefix $GC_CITY/.beads/routes.jsonl lists at a store other than HQ is asked of that store
(`bd -C <store> show <id>`). Everything else — ga- ids, an unlisted prefix, no/unreadable routes file, a listed directory
that is gone — keeps `gc bd show <id>` exactly as before.

Run:  python3 gate-health-monitor.route.selftest.py     Exit 0 = all pass.
"""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))


def load():
    spec = importlib.util.spec_from_file_location("gate_health_monitor_under_test", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class Fake:
    """subprocess.run stand-in: records argv, answers a fixed stdout."""
    def __init__(self, stdout=""):
        self.calls, self.stdout = [], stdout

    def __call__(self, argv, **kw):
        self.calls.append(list(argv))
        return mock.Mock(stdout=self.stdout, returncode=0)


class RouteTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = pathlib.Path(self.tmp.name).resolve()
        self.city, self.wa = root / "city", root / "wa_rig"
        (self.city / ".beads").mkdir(parents=True)
        self.wa.mkdir()
        self.routes = self.city / ".beads" / "routes.jsonl"
        self.routes.write_text('{"prefix":"ga","path":"."}\n{"prefix":"wa","path":"../wa_rig"}\n')
        env = mock.patch.dict(os.environ, {"GC_CITY": str(self.city)})
        env.start()
        self.addCleanup(env.stop)
        self.m = load()

    def ask(self, bead, stdout=""):
        fake = Fake(stdout)
        with mock.patch.object(self.m.subprocess, "run", fake):
            res = self.m.still_queued(bead)
        return res, fake.calls

    def test_foreign_prefix_goes_to_home_store(self):
        """Catches: wa-x asked of HQ (62k-bead scan, empty answer)."""
        res, calls = self.ask("wa-x", "labels: gate-status:queued")
        self.assertEqual(calls, [["bd", "-C", str(self.wa), "show", "wa-x"]])
        self.assertTrue(res, "the answer of the home store must still decide")

    def test_child_id_with_dots_routes_by_prefix(self):
        _, calls = self.ask("wa-bmmeoz.3.3")
        self.assertEqual(calls, [["bd", "-C", str(self.wa), "show", "wa-bmmeoz.3.3"]])

    def test_ga_id_unchanged(self):
        _, calls = self.ask("ga-x")
        self.assertEqual(calls, [["gc", "bd", "show", "ga-x"]])

    def test_unlisted_prefix_unchanged(self):
        _, calls = self.ask("zz-x")
        self.assertEqual(calls, [["gc", "bd", "show", "zz-x"]])

    def test_no_routes_file_unchanged(self):
        self.routes.unlink()
        _, calls = self.ask("wa-x")
        self.assertEqual(calls, [["gc", "bd", "show", "wa-x"]])

    def test_unreadable_routes_file_unchanged(self):
        self.routes.write_text("not json\n{\n")
        _, calls = self.ask("wa-x")
        self.assertEqual(calls, [["gc", "bd", "show", "wa-x"]])

    def test_listed_directory_gone_unchanged(self):
        self.wa.rmdir()
        _, calls = self.ask("wa-x")
        self.assertEqual(calls, [["gc", "bd", "show", "wa-x"]])

    def test_not_queued_is_false(self):
        res, _ = self.ask("wa-x", "labels: gate-status:dispatching")
        self.assertFalse(res)


if __name__ == "__main__":
    unittest.main(verbosity=2)
