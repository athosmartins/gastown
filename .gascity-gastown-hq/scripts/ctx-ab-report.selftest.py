#!/usr/bin/env python3
"""Selftest for ctx-ab-report.py (ga-evyp9le.2). Run: python3 -I scripts/ctx-ab-report.selftest.py
Every number below is worked out by hand from the fixture (cost = 0.1*cr + 5*out; the fixture only uses cr/out/msgs). The beads are built so that each of the report's traps changes the answer:
  A  first draw control, fix attempt drew treat      -> INTENT-TO-TREAT puts it in control (a "same arm in every session" rule would drop it into "mixed")
  D  verdicts written PASS-then-FAIL in the file but FAIL is earlier by ts -> first attempt is FAIL
  E  a dry_run PASS before the real FAIL            -> dry runs are not verdicts
  F  first verdict before --since  ·  G  no enrolled session  ·  H  its only session has a uuid with two arms -> all out
  title-summary bucket on A must not be paid; the gate-reviewer bucket on A must."""
import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("ctx_ab_report", os.path.join(HERE, "ctx-ab-report.py"))
M = importlib.util.module_from_spec(spec)
spec.loader.exec_module(M)


def bucket(cr=0, out=0, msgs=0):
    return {"claude-sonnet-5-5|xhigh": {"cr": cr, "cw1": 0, "cw5": 0, "inp": 0, "out": out, "msgs": msgs, "think": 0}}


def sess(sid, role, first_ts, buckets):
    return {"sid": sid, "role": role, "first_ts": first_ts, "buckets": buckets}


def log_line(ts, arm, tpl, uuid):
    return "%s pid=1 agent=%s CTX-AB arm=%s template=%s session=x uuid=%s window=%s n=1 pct=50 salt=s" % (ts, tpl, arm, tpl, uuid, "200000" if arm == "treat" else "auto")


def verdict(ts, bead, result, **extra):
    d = {"ts": ts, "event": "dispatcher_complete", "bead": bead, "result": result}
    d.update(extra)
    return d


def put(path, text, mode="w"):
    with open(path, mode) as fh:
        fh.write(text)


def build_city(root):
    os.makedirs(root + "/.gc/logs")
    os.makedirs(root + "/.gc/token-ledger")
    log = [log_line("2026-12-02T07:00:00Z", "control", "wa-worker", "u2"), log_line("2026-12-03T07:00:00Z", "treat", "wa-worker", "u1"),
           log_line("2026-12-04T07:00:00Z", "control", "wa-worker", "u3"), log_line("2026-12-06T07:00:00Z", "treat", "wa-worker", "u4"),
           log_line("2026-12-06T07:00:00Z", "treat", "wa-worker", "u5"), log_line("2026-12-06T07:00:01Z", "control", "wa-worker", "u5"),
           log_line("2026-12-06T08:00:00Z", "treat", "gastown.dog", "u6"), "2026-12-06T08:00:00Z some other line, not a launch"]
    led = [sess("u2", "wa-worker", "2026-12-02T08:00:00Z", {"A": bucket(1000000, 1000, 10), "_pre": bucket(200000, 0, 2)}),
           sess("u1", "wa-worker", "2026-12-03T08:00:00Z", {"A": bucket(1000000, 0, 5), "B": bucket(300000, 0, 3)}),
           sess("g1", "gate-reviewer", "2026-12-03T09:00:00Z", {"A": bucket(100000, 0, 4)}),
           sess("t1", "title-summary", "2026-12-03T09:00:00Z", {"A": bucket(999999, 0, 9)}),
           sess("u3", "wa-worker", "2026-12-04T08:00:00Z", {"C": bucket(400000, 0, 4), "F": bucket(100000, 0, 1)}),
           sess("u4", "wa-worker", "2026-12-06T08:00:00Z", {"D": bucket(250000, 0, 5), "E": bucket(100000, 0, 3)}),
           sess("u5", "wa-worker", "2026-12-06T08:00:00Z", {"H": bucket(100000, 0, 3)}),
           sess("u6", "dog", "2026-12-06T08:00:00Z", {"X": bucket(60000, 0, 2)}),
           sess("zz", "wa-worker", "2026-12-08T08:00:00Z", {"G": bucket(100000, 0, 3)})]
    gate = [verdict("2026-12-05T10:00:00Z", "A", "FAIL"), verdict("2026-12-06T10:00:00Z", "A", "PASS"), verdict("2026-12-05T11:00:00Z", "B", "PASS"),
            verdict("2026-12-05T12:00:00Z", "C", "PASS"),
            verdict("2026-12-07T10:00:00Z", "D", "PASS"), verdict("2026-12-06T10:00:00Z", "D", "FAIL"),
            verdict("2026-12-05T10:00:00Z", "E", "PASS", dry_run=1), verdict("2026-12-06T12:00:00Z", "E", "FAIL"),
            verdict("2026-11-20T10:00:00Z", "F", "PASS"), verdict("2026-12-08T10:00:00Z", "G", "PASS"), verdict("2026-12-08T11:00:00Z", "H", "PASS"),
            verdict("2026-12-08T12:30:00Z", "_pre", "PASS"),  # the ledger's "before a claim" pseudo-bucket is not a bead, even if a verdict row names it
            {"ts": "2026-12-08T12:00:00Z", "event": "guard_queued", "bead": "A"}]
    for p, rows, enc in (("/.gc/logs/claude-lowprio.log", log, str), ("/.gc/token-ledger/sessions.jsonl", led, json.dumps), ("/.gc/quality-gate.jsonl", gate, json.dumps)):
        put(root + p, "\n".join(enc(r) for r in rows) + "\n")


def run(argv):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = M.main(argv)
    return rc, out.getvalue(), err.getvalue()


class Report(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.city = self.tmp.name + "/city"
        build_city(self.city)

    def tearDown(self):
        self.tmp.cleanup()

    def rep(self):
        rc, out, err = run(["--city", self.city, "--since", "2026-12-01", "--json"])
        self.assertEqual((rc, err), (0, ""))
        return json.loads(out)

    def test_context_per_turn_by_template_and_arm(self):
        c = self.rep()["context"]
        self.assertEqual(sorted(c), ["wa-worker|control", "wa-worker|treat"])  # u6 has 2 turns -> out; u5 conflict -> out
        self.assertEqual((c["wa-worker|control"]["sessions"], c["wa-worker|control"]["turns"], c["wa-worker|control"]["avg_ctx_per_turn"]), (2, 17, 100000))
        self.assertEqual((c["wa-worker|treat"]["sessions"], c["wa-worker|treat"]["turns"], c["wa-worker|treat"]["avg_ctx_per_turn"]), (2, 16, 103125))

    def test_intent_to_treat_attribution_and_cost(self):
        b = self.rep()["beads"]
        self.assertEqual((b["control"]["beads"], b["control"]["approved"]), (2, 1))  # A (fix attempt drew treat) stays control; naive "mixed" would give 1
        self.assertEqual(b["control"]["cost_per_bead"], 127500)  # A = 105000 + 100000 + 10000 (gate-reviewer yes, title-summary 99999.9 no) ; C = 40000 
        self.assertEqual(b["control"]["cost_per_approved"], 255000)
        self.assertEqual((b["treat"]["beads"], b["treat"]["approved"]), (3, 1))  # B PASS, D first=FAIL, E first real=FAIL (dry run ignored)
        self.assertEqual((b["treat"]["cost_per_bead"], b["treat"]["cost_per_approved"]), (21667, 65000))
        self.assertTrue(all(v["state"] == "n<5" for v in b.values()))

    def test_excluded_beads_leave_no_trace(self):
        b = self.rep()["beads"]
        self.assertEqual(b["control"]["beads"] + b["treat"]["beads"], 5)  # A B C D E; not _pre, F (before --since), G (no enrolled session), H (conflicting uuid)

    def test_guard_states(self):
        self.assertEqual(self.rep()["guard"]["state"], "sem dado")
        mk = lambda n, ok, cost: {"beads": n, "approved": ok, "cost_per_bead": cost, "cost_per_approved": cost * n // max(ok, 1)}
        g = M.guard({"treat": mk(100, 60, 80), "control": mk(100, 80, 100)})
        self.assertEqual((g["delta_pp"], g["z"], g["verdict"]), (-20.0, -3.09, "queda significativa"))
        self.assertEqual(g["cost_per_bead_delta_pct"], -20.0)
        self.assertEqual(M.guard({"treat": mk(100, 80, 80), "control": mk(100, 80, 100)})["verdict"], "sem queda significativa")
        self.assertEqual(M.guard({"treat": mk(10, 2, 80), "control": mk(10, 9, 100)})["verdict"], "NÃO CONCLUSIVO (n<30)")
        self.assertEqual(M.guard({"control": mk(100, 80, 100)})["state"], "sem dado")

    def test_input_absent_is_not_zero(self):
        os.remove(self.city + "/.gc/quality-gate.jsonl")
        rc, out, err = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual((rc, out), (2, ""))
        self.assertIn("NÃO SEI: gate ausente", err)

    def test_input_unreadable_is_not_absent_and_not_zero(self):
        # a directory where the ledger should be: open() fails with something other than ENOENT -> "ilegível", exit 2, nothing counted
        os.remove(self.city + "/.gc/token-ledger/sessions.jsonl")
        os.mkdir(self.city + "/.gc/token-ledger/sessions.jsonl")
        self.assertEqual(M.read_lines(self.city + "/.gc/token-ledger/sessions.jsonl"), ("unreadable", []))
        self.assertEqual(M.read_lines(self.city + "/.gc/token-ledger/nope.jsonl"), ("absent", []))
        rc, out, err = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual((rc, out), (2, ""))
        self.assertIn("NÃO SEI: ledger ilegível", err)

    def test_input_without_usable_row_is_not_zero(self):
        put(self.city + "/.gc/token-ledger/sessions.jsonl", "not json\n")
        rc, out, err = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual((rc, out), (2, ""))
        self.assertIn("NÃO SEI", err)

    def test_unparseable_lines_are_counted_not_dropped(self):
        put(self.city + "/.gc/token-ledger/sessions.jsonl", "{broken\n", "a")
        put(self.city + "/.gc/quality-gate.jsonl", "{broken\n" + json.dumps({"ts": "2026-12-08T13:00:00Z", "event": "dispatcher_complete", "result": "PASS"}) + "\n", "a")
        g = self.rep()["gaps"]
        self.assertEqual(g, ["1 linha(s) ilegível(is) no ledger", "1 linha(s) ilegível(is) no log do gate", "1 veredito(s) sem bead/hora", "1 uuid(s) com dois braços, fora da conta"])

    def test_text_render_and_usage(self):
        rc, out, _ = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual(rc, 0)
        for s in ("INTENT-TO-TREAT", "wa-worker|control", "GUARDA  sem dado", "LACUNAS  1 uuid(s) com dois braços"):
            self.assertIn(s, out)
        self.assertEqual(run(["--since", "ontem"])[0], 64)
        self.assertEqual(run(["--bogus"])[0], 64)


if __name__ == "__main__":
    unittest.main(verbosity=1)
