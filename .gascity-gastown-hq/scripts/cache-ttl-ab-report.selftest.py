#!/usr/bin/env python3
"""Selftest for cache-ttl-ab-report.py (ga-evyp9le.4). Run: python3 -I scripts/cache-ttl-ab-report.selftest.py

Every number is worked out by hand from the fixture. Prices (units, input = 1): cache read 0.1, write 5 min 1.25, write 1 h 2.0, output 5.
Fixture shapes (one session each, 4 turns):
  wa-worker treat   cr 400000, cw5 20000, out 4000   -> cost 40000 + 25000 + 20000 = 85000   (x5)
  wa-worker control cr 480000, cw1 12000, out 4000   -> cost 48000 + 24000 + 20000 = 92000   (x5)
  gastown.dog treat cr 200000, cw5 40000, out 4000   -> cost 20000 + 50000 + 20000 = 90000   (x1)
  gastown.dog control cr 240000, cw1 20000, out 4000 -> cost 24000 + 40000 + 20000 = 84000   (x1)
  gastown.dog treat, NO cache write at all (cr 100000, out 4000) -> cost 10000 + 20000 = 30000 (x1): a row of the turn table, but it says nothing about the tier
Left out on purpose: a treat session with 2 turns (launch noise), a control session that began before --since, a treat session with no first_ts
(counted, never averaged), and a uuid that the log gives two templates (a conflict: its draw is unknowable)."""
import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("cache_ttl_ab_report", os.path.join(HERE, "cache-ttl-ab-report.py"))
M = importlib.util.module_from_spec(spec)
spec.loader.exec_module(M)


def bucket(msgs, cr=0, cw5=0, cw1=0, out=0, inp=0):
    return {"claude-sonnet-5-5|xhigh": {"cr": cr, "cw1": cw1, "cw5": cw5, "inp": inp, "out": out, "msgs": msgs, "think": 0}}


def sess(sid, role, first_ts, buckets):
    return {"sid": sid, "role": role, "first_ts": first_ts, "buckets": buckets}


def log_line(ts, arm, tpl, uuid, ttl=None):
    return "%s pid=1 agent=%s CACHE-TTL-AB arm=%s template=%s session=x uuid=%s ttl=%s n=1 pct=50 salt=s" % (ts, tpl, arm, tpl, uuid, ttl or ("5m" if arm == "treat" else "default"))


def verdict(ts, bead, result, **extra):
    d = {"ts": ts, "event": "dispatcher_complete", "bead": bead, "result": result}
    d.update(extra)
    return d


def put(path, text, mode="w"):
    with open(path, mode) as fh:
        fh.write(text)


T0, V0 = "2026-12-03T08:00:00Z", "2026-12-04T10:00:00Z"   # every session starts before its bead's first verdict


def fixture():
    """-> (log lines, ledger rows, gate rows)"""
    log, led, gate = [], [], []
    for i in range(1, 6):
        log += [log_line("2026-12-03T07:00:00Z", "treat", "wa-worker", "wt%d" % i), log_line("2026-12-03T07:00:00Z", "control", "wa-worker", "wc%d" % i)]
        led += [sess("wt%d" % i, "wa-worker", T0, {"BT%d" % i: bucket(4, cr=400000, cw5=20000, out=4000)}),
                sess("wc%d" % i, "wa-worker", T0, {"BC%d" % i: bucket(4, cr=480000, cw1=12000, out=4000)})]
        gate += [verdict(V0, "BT%d" % i, "FAIL" if i == 5 else "PASS"), verdict(V0, "BC%d" % i, "PASS")]
    log += [log_line("2026-12-03T07:00:00Z", "treat", "gastown.dog", "d1"), log_line("2026-12-03T07:00:00Z", "control", "gastown.dog", "d2"), log_line("2026-12-03T07:00:00Z", "treat", "gastown.dog", "d3")]
    led += [sess("d1", "dog", T0, {"X": bucket(4, cr=200000, cw5=40000, out=4000)}), sess("d2", "dog", T0, {"Y": bucket(4, cr=240000, cw1=20000, out=4000)}),
            sess("d3", "dog", T0, {"Z": bucket(4, cr=100000, out=4000)})]
    gate += [verdict(V0, "X", "PASS"), verdict(V0, "Y", "FAIL")]
    # left out of every figure
    log += [log_line("2026-12-03T07:00:00Z", "treat", "wa-worker", "short"), log_line("2026-11-20T07:00:00Z", "control", "wa-worker", "old"),
            log_line("2026-12-03T07:00:00Z", "treat", "wa-worker", "untimed"),
            log_line("2026-12-03T07:00:00Z", "treat", "wa-worker", "cf"), log_line("2026-12-03T07:00:01Z", "treat", "gastown.dog", "cf")]
    led += [sess("short", "wa-worker", T0, {"S": bucket(2, cr=900000, cw5=900000, out=9000)}), sess("old", "wa-worker", "2026-11-20T08:00:00Z", {"O": bucket(9, cr=1, cw1=900000)}),
            sess("untimed", "wa-worker", None, {"U": bucket(5, cr=1000000, cw1=1000000)}), sess("cf", "wa-worker", T0, {"CF": bucket(9, cw1=999999)})]
    # lines the reader must COUNT and not parse as launches
    log += ["2026-12-03T07:00:00Z pid=2 agent=wa-worker CACHE-TTL-AB SKIP template=wa-worker session=x uuid=zz already decided by FORCE_PROMPT_CACHING_5M in the launch environment - left alone",
            "2026-12-03T07:00:00Z pid=3 agent=wa-worker CACHE-TTL-AB WARN template=wa-worker session=x has no usable --session-id/--resume uuid (value of 0 chars) - left alone",
            "2026-12-03T07:00:00Z some other line, not a launch",
            "2026-12-03T07:30:00Z CACHE-TTL-AB arm=treat template=wa-worker (format drift: no uuid, no ttl)",
            log_line("2026-12-03T07:31:00Z", "treat", "wa-worker", "incoherent", ttl="default")]
    return log, led, gate


def build_city(root, rows=None):
    os.makedirs(root + "/.gc/logs")
    os.makedirs(root + "/.gc/token-ledger")
    log, led, gate = rows or fixture()
    for p, data, enc in (("/.gc/logs/claude-lowprio.log", log, str), ("/.gc/token-ledger/sessions.jsonl", led, json.dumps), ("/.gc/quality-gate.jsonl", gate, json.dumps)):
        put(root + p, "\n".join(enc(r) for r in data) + "\n")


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

    # ---- the launcher's log -------------------------------------------------------------------------------------------------
    def test_read_arms_counts_every_kind_of_line(self):
        log, _, _ = fixture()
        arms, conflicts, seen, malformed, skipped = M.read_arms(log)
        self.assertEqual((conflicts, seen, malformed, skipped), (1, 18, 2, 2))   # 18 parsed launches (cf counts twice); 2 malformed (drift, incoherent arm/ttl); SKIP + WARN apart
        self.assertEqual(arms["wt1"], ("treat", "wa-worker"))
        self.assertEqual(arms["wc1"], ("control", "wa-worker"))
        self.assertEqual(arms["d2"], ("control", "gastown.dog"))
        self.assertNotIn("cf", arms)            # one uuid, two templates: its draw is unknowable, out of every figure
        self.assertNotIn("incoherent", arms)    # arm=treat with ttl=default contradicts itself: not trusted as a draw
        self.assertNotIn("zz", arms)            # a SKIP line is not an enrolled launch

    def test_arm_and_ttl_must_agree(self):
        arms, _, seen, malformed, _ = M.read_arms([log_line("t", "control", "wa-worker", "a", ttl="5m"), log_line("t", "treat", "wa-worker", "b", ttl="5m"), log_line("t", "other", "wa-worker", "c", ttl="5m")])
        self.assertEqual((sorted(arms), seen, malformed), (["b"], 1, 2))

    def test_same_uuid_same_arm_twice_is_not_a_conflict(self):
        arms, conflicts, seen, _, _ = M.read_arms([log_line("t1", "treat", "wa-worker", "a"), log_line("t2", "treat", "wa-worker", "a")])   # a --resume logs the same draw again
        self.assertEqual((arms, conflicts, seen), ({"a": ("treat", "wa-worker")}, 0, 2))

    # ---- the table: per template x arm --------------------------------------------------------------------------------------
    def test_per_template_and_arm_numbers(self):
        c = self.rep()["context"]
        self.assertEqual(sorted(c), ["gastown.dog|control", "gastown.dog|treat", "wa-worker|control", "wa-worker|treat"])
        t = c["wa-worker|treat"]
        self.assertEqual((t["sessions"], t["turns"], t["cr_per_turn"], t["cw_per_turn"], t["out_per_turn"], t["cost_per_turn"]), (5, 20, 100000, 5000, 1000, 21250))
        self.assertEqual((t["cw5_share_pct"], t["write_cost_share_pct"], t["state"]), (100.0, 29.4, "ok"))     # 25000 / 85000 of the cost is writes
        k = c["wa-worker|control"]
        self.assertEqual((k["sessions"], k["turns"], k["cr_per_turn"], k["cw_per_turn"], k["out_per_turn"], k["cost_per_turn"]), (5, 20, 120000, 3000, 1000, 23000))
        self.assertEqual((k["cw5_share_pct"], k["write_cost_share_pct"], k["state"]), (0.0, 26.1, "ok"))        # 24000 / 92000
        d = c["gastown.dog|treat"]     # d1 + d3: 8 turns, cr 300000, writes 40000 (all 5 min), out 8000, cost 90000 + 30000 = 120000 (write part 50000)
        self.assertEqual((d["sessions"], d["cr_per_turn"], d["cw_per_turn"], d["cost_per_turn"], d["cw5_share_pct"], d["write_cost_share_pct"], d["state"]), (2, 37500, 5000, 15000, 100.0, 41.7, "n<5"))

    def test_sessions_that_do_not_belong_in_the_window_figures(self):
        r = self.rep()
        c = r["context"]["wa-worker|treat"]
        self.assertEqual(c["sessions"], 5)       # not `short` (2 turns), not `untimed`, not `cf` (conflict); `old` is a control session before --since
        self.assertEqual(r["context"]["wa-worker|control"]["sessions"], 5)
        self.assertEqual((r["untimed"], r["conflicts"], r["malformed"], r["skipped"], r["launches"]), (1, 1, 2, 2, 18))

    def test_no_write_is_not_a_tier(self):
        arms = {"a": ("treat", "t"), "b": ("treat", "t")}
        led = [sess("a", "x", T0, {"B1": bucket(4, cr=100000, out=1000)}), sess("b", "x", T0, {"B2": bucket(4, cr=100000, out=1000)})]
        rows, tot = M.tiers(arms, led, "2026-12-01")
        self.assertEqual((rows["t|treat"]["sessions"], rows["t|treat"]["cw5_share_pct"], rows["t|treat"]["cw_per_turn"]), (2, None, 0))     # the 5 min share of NOTHING written is unknown, not 0%
        self.assertEqual(tot, {})                                                                                                          # and these sessions witness neither tier

    # ---- did the arm reach the process? ------------------------------------------------------------------------------------
    def test_compliance_from_the_fixture(self):
        k = self.rep()["compliance"]
        self.assertEqual((k["state"], k["verdict"]), ("ok", "conforme"))
        self.assertEqual((k["treat"]["sessions"], k["treat"]["cw5"], k["treat"]["cw1"], k["treat"]["share5_pct"], k["treat"]["sessions_with_1h"]), (6, 140000, 0, 100.0, 0))
        self.assertEqual((k["control"]["sessions"], k["control"]["cw5"], k["control"]["cw1"], k["control"]["share5_pct"], k["control"]["sessions_with_5m"]), (6, 0, 80000, 0.0, 0))
        self.assertEqual((k["treat"]["sessions_with_5m"], k["control"]["sessions_with_1h"]), (6, 6))     # the tier each arm is SUPPOSED to use, counted per session

    def arm_tot(self, t5, t1, c5, c1, tn=6, cn=6, t_with_1h=0, c_with_5m=0):
        return {"treat": {"sessions": tn, "cw5": t5, "cw1": t1, "sessions_with_1h": t_with_1h, "sessions_with_5m": tn},
                "control": {"sessions": cn, "cw5": c5, "cw1": c1, "sessions_with_1h": cn, "sessions_with_5m": c_with_5m}}

    def test_compliance_verdicts(self):
        v = lambda *a, **kw: M.compliance(self.arm_tot(*a, **kw))
        self.assertEqual(v(1000, 0, 0, 1000)["verdict"], "conforme")
        k = v(800, 200, 0, 1000, t_with_1h=3)
        self.assertEqual((k["verdict"], k["treat"]["share5_pct"]), ("treat NÃO aplicado", 80.0))      # the variable never reached the process (old claude, wrong name...): the comparison is void
        self.assertIn("3 de 6 sessões treat escreveram em 1 h", k["why"])      # the reason carries the evidence, not just the verdict word
        k = v(1000, 0, 200, 800, c_with_5m=2)
        self.assertEqual((k["verdict"], k["control"]["share5_pct"]), ("controle contaminado", 20.0))   # also what a transcript WITHOUT a TTL split looks like (the meter assumes 5 min there)
        self.assertIn("2 de 6 sessões control escreveram em 5 min", k["why"])
        self.assertEqual(v(800, 200, 200, 800)["verdict"], "treat NÃO aplicado e controle contaminado")

    def test_compliance_thresholds_are_exact(self):
        v = lambda *a: M.compliance(self.arm_tot(*a))["verdict"]
        self.assertEqual(v(950, 50, 50, 950), "conforme")                       # exactly 95% / exactly 5%: inside (integer arithmetic, no float rounding)
        self.assertEqual(v(949, 51, 50, 950), "treat NÃO aplicado")             # 94.9%
        self.assertEqual(v(950, 50, 51, 949), "controle contaminado")           # 5.1%

    def test_compliance_without_data_is_not_a_verdict(self):
        k = M.compliance(self.arm_tot(1000, 0, 0, 1000, tn=4))
        self.assertEqual((k["state"], k.get("verdict")), ("sem dado", None))     # an arm with fewer than 5 sessions that wrote cache
        self.assertEqual(M.compliance(self.arm_tot(0, 0, 0, 1000))["state"], "sem dado")     # 5+ sessions but ZERO writes in an arm: "no writes" is not "0% 5-minute" and not "100% 1-hour"
        self.assertEqual(M.compliance({"control": {"sessions": 9, "cw5": 0, "cw1": 5, "sessions_with_1h": 9}})["state"], "sem dado")      # an arm that is absent altogether
        self.assertEqual(M.compliance({})["state"], "sem dado")

    # ---- the bead side: the SAME definitions as the context reader --------------------------------------------------------
    def test_intent_to_treat_and_guard_are_the_context_readers(self):
        r = self.rep()
        b = r["beads"]
        self.assertEqual((b["treat"]["beads"], b["treat"]["approved"], b["treat"]["cost_per_bead"], b["treat"]["cost_per_approved"]), (6, 5, 85833, 103000))
        self.assertEqual((b["control"]["beads"], b["control"]["approved"], b["control"]["cost_per_bead"], b["control"]["cost_per_approved"]), (6, 5, 90667, 108800))
        g = r["guard"]
        self.assertEqual((g["state"], g["delta_pp"], g["z"], g["verdict"]), ("ok", 0.0, 0.0, "NÃO CONCLUSIVO (n<30)"))
        self.assertEqual((g["cost_per_bead_delta_pct"], g["cost_per_approved_delta_pct"]), (-5.3, -5.3))

    # ---- three states --------------------------------------------------------------------------------------------------------
    def test_input_absent_is_not_zero(self):
        os.remove(self.city + "/.gc/quality-gate.jsonl")
        rc, out, err = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual((rc, out), (2, ""))
        self.assertIn("NÃO SEI: gate ausente", err)

    def test_input_unreadable_is_not_absent(self):
        os.remove(self.city + "/.gc/token-ledger/sessions.jsonl")
        os.mkdir(self.city + "/.gc/token-ledger/sessions.jsonl")
        rc, out, err = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual((rc, out), (2, ""))
        self.assertIn("NÃO SEI: ledger ilegível", err)

    def test_a_log_with_no_launch_says_the_experiment_is_not_running(self):
        put(self.city + "/.gc/logs/claude-lowprio.log", "2026-12-03T07:00:00Z pid=1 agent=x SET ni=0->15\n")
        rc, out, err = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual((rc, out), (2, ""))
        self.assertIn("NÃO SEI", err)
        self.assertIn("nenhum lançamento CACHE-TTL-AB", err)    # not "0 sessions in both arms"

    def test_ledger_or_gate_without_a_usable_row(self):
        for name in ("/.gc/token-ledger/sessions.jsonl", "/.gc/quality-gate.jsonl"):
            tmp = tempfile.TemporaryDirectory()
            city = tmp.name + "/city"
            build_city(city)
            put(city + name, "not json\n")
            rc, out, err = run(["--city", city, "--since", "2026-12-01"])
            self.assertEqual((rc, out), (2, ""))
            self.assertIn("NÃO SEI", err)
            tmp.cleanup()

    def test_unparseable_lines_are_counted_not_dropped(self):
        put(self.city + "/.gc/token-ledger/sessions.jsonl", "{broken\n", "a")
        put(self.city + "/.gc/quality-gate.jsonl", "{broken\n" + json.dumps({"ts": "2026-12-08T13:00:00Z", "event": "dispatcher_complete", "result": "PASS"}) + "\n", "a")
        self.assertEqual(self.rep()["gaps"], ["1 linha(s) ilegível(is) no ledger", "1 linha(s) ilegível(is) no log do gate", "1 veredito(s) sem bead/hora", "2 linha(s) CACHE-TTL-AB ilegível(is) no log de lançamentos",
                                              "2 lançamento(s) CACHE-TTL-AB fora do experimento (SKIP/WARN: ambiente já decidia o TTL, ou sem uuid usável)", "1 uuid(s) com braço ou template em conflito, fora da conta"])

    def test_base_reader_missing_is_loud_and_not_an_empty_report(self):
        saved = M.BASE
        M.BASE = None
        try:
            rc, out, err = run(["--city", self.city, "--since", "2026-12-01"])
        finally:
            M.BASE = saved
        self.assertEqual((rc, out), (70, ""))
        self.assertIn("ctx-ab-report.py", err)

    # ---- presentation ----------------------------------------------------------------------------------------------------------
    def test_text_render_and_usage(self):
        rc, out, _ = run(["--city", self.city, "--since", "2026-12-01"])
        self.assertEqual(rc, 0)
        for s in ("CONFORMIDADE", "conforme", "POR PAPEL x BRAÇO", "wa-worker|control", "INTENT-TO-TREAT", "GUARDA", "NÃO CONCLUSIVO", "LACUNAS", "CACHE-TTL-AB ilegível",
                  "sessões com escrita de 1 h=0 (esperado 0)", "sessões com escrita de 5 min=0 (esperado 0)"):    # each arm shows the sessions in the tier it should NOT have used
            self.assertIn(s, out)
        self.assertEqual(run(["--since", "ontem"])[0], 64)
        self.assertEqual(run(["--bogus"])[0], 64)

    def test_a_broken_arm_is_said_before_any_number(self):
        led = [dict(r) for r in fixture()[1]]
        for r in led:
            if r["sid"].startswith("wt"):
                r["buckets"] = {b: {k: dict(v, cw1=v["cw5"], cw5=0) for k, v in cells.items()} for b, cells in r["buckets"].items()}    # the treated sessions wrote 1 h after all
        log, _, gate = fixture()
        tmp = tempfile.TemporaryDirectory()
        city = tmp.name + "/city"
        build_city(city, (log, led, gate))
        rc, out, _ = run(["--city", city, "--since", "2026-12-01"])
        self.assertEqual(rc, 0)
        self.assertIn("treat NÃO aplicado", out)
        self.assertLess(out.index("CONFORMIDADE"), out.index("POR PAPEL x BRAÇO"))     # the verdict on validity comes FIRST
        tmp.cleanup()


if __name__ == "__main__":
    unittest.main(verbosity=1)
