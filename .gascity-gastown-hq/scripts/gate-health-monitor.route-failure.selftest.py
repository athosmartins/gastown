#!/usr/bin/env python3
"""gate-health-monitor.py: the routes.jsonl read FAILS -> still_queued() asks `gc bd show <id>` exactly as before (ga-vt8x2xu).

Companion of gate-health-monitor.route.selftest.py (locked by repro-lock, so the failure cases live here). Each case injects one
failure of _bead_home_store's read (open() raising, an unreadable file, a directory, corrupt JSON) and asserts the inert state:
no store is guessed, the call is the old one.

Run:  python3 gate-health-monitor.route-failure.selftest.py     Exit 0 = all pass.
"""
import builtins
import importlib.util
import os
import pathlib
import stat
import tempfile
import unittest
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
SRC = pathlib.Path(os.environ.get("GATE_HEALTH_MONITOR_PATH", HERE / "gate-health-monitor.py"))
OLD = ["gc", "bd", "show", "wa-x"]


def load():
    spec = importlib.util.spec_from_file_location("ghm_route_failure_under_test", SRC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class Fake:
    def __init__(self):
        self.calls = []

    def __call__(self, argv, **kw):
        self.calls.append(list(argv))
        return mock.Mock(stdout="", returncode=0)


class RouteFailureTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = pathlib.Path(self.tmp.name).resolve()
        self.city, self.wa = root / "city", root / "wa_rig"
        (self.city / ".beads").mkdir(parents=True)
        self.wa.mkdir()
        self.routes = self.city / ".beads" / "routes.jsonl"
        self.routes.write_text('{"prefix":"wa","path":"../wa_rig"}\n')
        env = mock.patch.dict(os.environ, {"GC_CITY": str(self.city)})
        env.start()
        self.addCleanup(env.stop)
        self.addCleanup(lambda: os.chmod(self.routes, 0o644) if self.routes.exists() and not self.routes.is_dir() else None)
        self.m = load()

    def ask(self):
        fake = Fake()
        with mock.patch.object(self.m.subprocess, "run", fake):
            self.m.still_queued("wa-x")
        return fake.calls

    def test_control_routes_when_the_read_works(self):
        self.assertEqual(self.ask(), [["bd", "-C", str(self.wa), "show", "wa-x"]])

    def test_open_raises_oserror(self):
        real = builtins.open

        def boom(path, *a, **k):
            if str(path).endswith("routes.jsonl"):
                raise OSError("injected: i/o error")
            return real(path, *a, **k)

        with mock.patch.object(builtins, "open", boom):
            self.assertEqual(self.ask(), [OLD])

    def test_open_raises_permission_error(self):
        os.chmod(self.routes, 0)
        if os.access(self.routes, os.R_OK):
            self.skipTest("running as a user that ignores file modes")
        self.assertEqual(self.ask(), [OLD])

    def test_routes_is_a_directory(self):
        self.routes.unlink()
        self.routes.mkdir()
        self.assertEqual(self.ask(), [OLD])

    def test_corrupt_json_lines(self):
        self.routes.write_text('{"prefix":"wa"\n\x00garbage\n[1,2]\n"wa"\n')
        self.assertEqual(self.ask(), [OLD])

    def test_row_with_a_non_string_path(self):
        self.routes.write_text('{"prefix":"wa","path":7}\n{"prefix":"wa","path":null}\n')
        self.assertEqual(self.ask(), [OLD])

    def test_bead_without_a_prefix(self):
        fake = Fake()
        with mock.patch.object(self.m.subprocess, "run", fake):
            self.m.still_queued("nodash")
        self.assertEqual(fake.calls, [["gc", "bd", "show", "nodash"]])


if __name__ == "__main__":
    unittest.main(verbosity=2)
