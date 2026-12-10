#!/usr/bin/env python3
"""test_upstream_drift_watch_raro.py (ga-s983rna): the two RARO findings the gate left on ga-3gh8dx7.2 (run ga-1gq63ab), as tests of what the watch DOES. Sibling of test_upstream_drift_watch.py, whose World (fake gh / gc / bd / dolt / notify) it reuses:
`python3 -I scripts/test_upstream_drift_watch_raro.py` (3.11+: tomllib); UDW_UNDER_TEST=<copy that sits beside the real siblings> runs it against a mutant.

1. dolt_ours: «no server found» (dolt_server_pid answers rc 1 and prints nothing) and «could not read the pid» (the lib did not load, bash did not run, dolt_server_pid died) are different answers and the note says which. Only the real shell tells «the lib did not load» from
   «found nothing» (a lib that is not there exits 1 too), so PidLib runs the real `bash -c` over stub libs in the city; Pid covers the rc the script reads.
2. The order is killed at the timeout in its toml and the weekly line is sent at the END of the run: calls that each take almost their own timeout, one after the other, must not outlast it. Budget runs the REAL run() over a fake subprocess.run and a fake clock, so cycle(), act()
   and deliver() are the real ones and only the slow level below them is simulated."""
import importlib.util, os, subprocess, sys, tomllib, types, unittest  # noqa: E401
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("t_udw", os.path.join(HERE, "test_upstream_drift_watch.py"))
T = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(T)
W, rel = T.W, T.rel
REAL_RUN = W.run  # Base patches W.run with the World's for every test; the tests below put the real one back where they need it


class Dolt(T.Base):
    """What the report says about the Dolt component when it falls back to the PATH CLI."""

    def info(self):
        _, rep = self.go()
        d = self.comp(rep, "dolt")
        self.assertIn("CLI do PATH", d["ours"])  # whatever the reason, the fallback is visible, and it is a said fallback, not an unread piece
        self.assertEqual(d["state"], "ok")
        return " | ".join(d["info"])

    def says_no_server(self):
        self.assertIn("nenhum servidor Dolt achado", self.info())

    def says_pid_unread(self):
        n = self.info()
        self.assertIn("não consegui ler o pid do servidor", n)
        self.assertNotIn("nenhum servidor Dolt achado", n)  # the answer the old code gave for everything that was not a pid


class Pid(Dolt):
    def test_no_server_found_is_said_as_that(self):
        self.w.dolt_pid = (1, "")  # dolt_server_pid's own answer when it finds nothing
        self.says_no_server()

    def test_a_bash_that_could_not_run_is_not_no_server(self):
        self.w.dolt_pid = (None, "")
        self.says_pid_unread()

    def test_an_answer_that_is_not_a_pid_is_not_no_server(self):
        self.w.dolt_pid = (0, "oops")  # rc 0 promises a pid
        self.says_pid_unread()


class PidLib(Dolt):
    """The real `bash -c 'source … dolt_server_pid'` over stub libs in the city: only the shell tells «the lib did not load» from «dolt_server_pid found nothing»."""

    def setUp(self):
        super().setUp()
        world = self.w.run  # everything but bash is still the World's
        p = mock.patch.object(W, "run", lambda argv, timeout=90, cwd=None: (REAL_RUN if argv[0] == "bash" else world)(argv, timeout, cwd))
        p.start()
        self.addCleanup(p.stop)

    def lib(self, text):
        os.makedirs(os.path.join(self.city, "scripts"))
        if text is not None:
            with open(os.path.join(self.city, "scripts", "dolt-pid-lib.sh"), "w") as f:
                f.write(text)

    def test_a_lib_that_finds_no_server_is_no_server(self):
        self.lib("dolt_server_pid() { printf ''; return 1; }\n")
        self.says_no_server()

    def test_a_lib_that_finds_the_server_gives_its_pid_and_so_its_binary(self):
        self.lib("dolt_server_pid() { printf '4242'; return 0; }\n")
        _, rep = self.go()
        self.assertIn("servidor vivo", self.comp(rep, "dolt")["ours"])  # 4242 -> the World's lsof -> /opt/dolt/bin/dolt

    def test_a_lib_that_is_not_there_is_not_no_server(self):
        self.lib(None)  # the shell exits 1 for it, exactly like «found nothing»
        self.says_pid_unread()

    def test_a_dolt_server_pid_that_dies_is_not_no_server(self):
        self.lib("dolt_server_pid() { return 7; }\n")
        self.says_pid_unread()


class Budget(T.Base):
    """The REAL run() over a fake subprocess.run and a fake clock. `cost(argv)` is how many seconds the call would take; one that outlasts the timeout it was given is killed at it, as subprocess.run does."""
    START = 1000.0

    def setUp(self):
        super().setUp()
        self.t, self.cost, self.sent_at, world = self.START, (lambda argv: 0.0), [], self.w.run

        def sub(argv, timeout=None, cwd=None, **_):
            if argv[0] == "notify" or argv[:3] == ["gc", "mail", "send"]:
                self.sent_at.append(self.t)  # when the line was tried, whatever came of it
            c = self.cost(argv)
            if c > timeout:
                self.t += timeout
                raise subprocess.TimeoutExpired(argv, timeout)
            self.t += c
            rc, out = world(argv, timeout, cwd)
            return types.SimpleNamespace(returncode=rc, stdout=out)
        for p in (mock.patch.object(W, "run", REAL_RUN), mock.patch("time.monotonic", lambda: self.t), mock.patch("subprocess.run", sub)):
            p.start()
            self.addCleanup(p.stop)

    def order_timeout(self):
        with open(os.path.join(HERE, "..", "packs", "town-deltas", "orders", "upstream-drift-watch.toml"), "rb") as f:
            t = tomllib.load(f)["order"]["timeout"]
        self.assertTrue(t.endswith("s"), t)
        return float(t[:-1])

    def full_pages(self):
        """The worst case for the NUMBER of calls: every releases answer is a full page that never reaches our version or date, so the walker takes all PAGES of them (14 gh calls over the four components)."""
        full = [rel("v9.%d.0" % i, "2026-11-20") for i in range(100)]
        self.w.gh.update({k: (0, full) for k in ("gascity/releases", "beads/releases", "dolt/releases", "gastown/releases")})

    def slow(self, tool, seconds=89.0):
        self.cost = lambda argv: seconds if argv[0] == tool else 0.0

    def delivered_in_time(self):
        self.assertEqual(len(self.sent_at), 2)  # notify and mail were both tried
        self.assertLessEqual(self.t - self.START, self.order_timeout())  # and the run ended before the order is killed
        self.assertLessEqual(self.sent_at[0] - self.START, self.order_timeout() - 2 * W.SEND_TIMEOUT)  # and the work left them room even to hang until each one's own timeout

    def test_slow_github_still_delivers_before_the_order_is_killed(self):
        self.full_pages()
        self.slow("gh")  # near the 90 s timeout on EVERY call, but answering: 14 x 89 s = 1246 s
        self.go("--apply")
        self.delivered_in_time()

    def test_what_the_budget_cut_is_said_and_never_read_as_a_zero(self):
        self.full_pages()
        self.slow("gh")
        rc, rep = self.go("--apply")
        self.assertIn("nao-medido", {c["state"] for c in rep["components"]})
        self.assertFalse(rep["complete"])
        self.assertIn("prazo", rep["message"])
        self.assertNotEqual(rc, 0)

    def test_a_slow_bd_is_cut_too_not_only_github(self):
        self.slow("bd")  # the version read, then lookup + create + lookup for each of the four beads: 1157 s
        self.go("--apply")
        self.delivered_in_time()

    def test_the_call_running_when_the_budget_ends_is_cut_there_so_two_hung_sends_still_fit(self):
        self.full_pages()
        per = min(getattr(W, "RUN_BUDGET", 510), 540) / 6 - 0.1  # six calls fill the budget but 0.6 s: the seventh starts with almost nothing left, and runs its full length unless it is cut there (540: a call is killed at 90 s whatever it costs)
        self.cost = lambda argv: 10000.0 if argv[0] == "notify" or argv[1:3] == ["mail", "send"] else per if argv[0] == "gh" else 0.0
        self.go("--apply")
        self.delivered_in_time()  # and each send, hung, is killed at its own SEND_TIMEOUT: that has to fit after the work

    def test_a_healthy_run_is_not_touched_by_the_budget(self):
        self.slow("gh", 10.0)  # a slow day: 6 gh calls, a minute
        rc, rep = self.go("--apply")
        self.assertTrue(rep["complete"])
        self.assertNotIn("prazo", rep["message"])
        self.assertEqual(rc, 0)


if __name__ == "__main__":
    unittest.main()
