#!/usr/bin/env python3
"""bands_dismiss.selftest.py — hermetic tests of the human side of bands.py (ga-4mzkfj9, slice 2c: ga-7a3sf7u).

## Contents
- What it covers
- How to run

## What it covers
Dismissing an alarm (the episode's points go back into the baseline, only NEW points are judged, σ widens a step, the reason stays in the
ledger, the lock is the run's), the before/after report (the ledger against the fixed rule's own log: what could not be read is "não medido",
never 0), `status`, the command line, and the gaps of the 2a/2b selftests that depend on this slice (dry run WITH a series, the shadow flag
of the ledger events, the actions of would_deliver, an episode id taken in the same minute, an excluded range that expires, the state's
excluded ranges reaching `judge`). Each test works in its own temporary directory: nothing touches the city, the clock or the network.

## How to run
  python3 -I bands_dismiss.selftest.py        (exit 0 = every case passed; the last line counts them)
"""
import contextlib
import datetime
import fcntl
import importlib.util
import io
import json
import os
import re
import shlex
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("bands", os.path.join(HERE, "bands.py"))
bands = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(bands)

H, DAY = 3600.0, 86400.0
BAND2, BAND3 = [96.5, 96.5], [-300.0]   # the tail of an otherwise steady series (mean 100, sigma 1.42)
CFG = """version: 1
silence: "22-07"
metrics:
  gate:
    description: "vazao do gate"
    unit: "/h"
    direction: low
    min_sigma: 1
    fresh_for_h: 2.5
    recover_after_h: 3
%s"""
NO_DELIVERY = (bands.Driver(), None)   # a shadow metric never reaches the adapters: None would fail loudly if one did


def at(h, m=30, day=28):
    return datetime.datetime(2026, 11, day, h, m, tzinfo=bands.BRT).timestamp()


NOW = at(8)


def config(extra="    mode: live\n", recover=3):
    return bands.parse_config_text((CFG % extra).replace("recover_after_h: 3", "recover_after_h: %d" % recover))


def series(now, tail):
    """Hourly points for 15 days that end at the whole hour before `now`: ~100, the last ones `tail`."""
    end = now - now % H
    return [(end - (359 - i) * H, 100.0 + (i % 5) - 2) for i in range(360 - len(tail))] + [(end - (len(tail) - 1 - k) * H, v) for k, v in enumerate(tail)]


def more(pts, values):
    return pts + [(pts[-1][0] + (k + 1) * H, v) for k, v in enumerate(values)]


def ledger(city):
    with open(bands.ledger_path(city), encoding="utf-8") as fh:
        return [json.loads(x) for x in fh]


class Fake:
    """Live adapters that record the calls: (value, why) for diagnose and bead, None for a mail that went."""

    def __init__(self):
        self.calls = []

    def diagnose(self, evidence, ctx):
        self.calls.append("diagnose")
        return "a causa", None

    def bead(self, spec, ctx):
        self.calls.append("bead")
        return "ga-1", None

    def mail(self, subject, body):
        self.calls.append("mail")
        self.last = (subject, body)
        return None


class Dismissal(unittest.TestCase):
    """A human saying "this was normal": the level is accepted, only NEW points are judged, and the band widens a little."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.city, self.cfg, self.ad = self._tmp.name, config(), Fake()

    def tearDown(self):
        self._tmp.cleanup()

    def go(self, pts, now, cfg=None, **kw):
        return bands.process(self.city, "gate", cfg or self.cfg, pts, now, bands.Driver(), self.ad, **kw)

    def st(self):
        return bands.read_state(bands.state_path(self.city, "gate"))[0]

    def dismiss(self, now=NOW + 60, **kw):
        args = dict(reason="manutenção planejada", by="athos", episode_id=None)
        args.update(kw)
        return bands.dismiss(self.city, self.cfg, "gate", args["reason"], args["by"], args["episode_id"], now)[:2]

    def test_dismissing_closes_the_episode_and_the_same_series_is_accepted_not_alarmed_again(self):
        pts = series(NOW, BAND2)
        self.go(pts, NOW)
        eid = self.st()["episode"]["id"]
        ok, msg = self.dismiss()
        self.assertTrue(ok, msg)
        st = self.st()
        self.assertEqual((st["episode"], st["excluded"], len(st["dismissals"]), st["accepted_until"]), (None, [], 1, NOW + 60))
        self.assertEqual((st["history"][-1]["id"], st["history"][-1]["dismissed"]), (eid, True))
        r = self.go(pts, NOW + 120)
        self.assertEqual((r["status"], r["decision"]["band"], r["owed"]), ("ok", 0, []))
        self.assertIsNone(self.st()["episode"], "the data that was dismissed does not open a second episode")
        self.assertEqual(self.ad.calls, ["diagnose", "mail"], "and nothing more is sent")
        ev = [x for x in ledger(self.city) if x["ev"] == "dismiss"]
        self.assertEqual([(x["reason"], x["by"], x["episode"], x["shadow"]) for x in ev], [("manutenção planejada", "athos", eid, False)])

    def test_the_accepted_points_go_back_into_the_baseline_and_sigma_widens(self):
        pts = series(NOW, BAND2)
        before = self.go(pts, NOW, dry=True)["baseline"]
        self.go(pts, NOW)
        self.dismiss()
        after = self.go(pts, NOW + 120, dry=True)["baseline"]
        self.assertEqual((after["n"], after["widen"]), (before["n"] + 8, 0.25), "the eight held-out points are ordinary points of the baseline now")
        self.assertGreaterEqual(after["sigma"], before["sigma"] * 1.25)
        self.assertLess(after["mean"], before["mean"])

    def test_a_point_that_arrives_after_the_dismissal_is_judged_on_its_own(self):
        pts = series(NOW, BAND2)
        self.go(pts, NOW)
        self.dismiss()
        r = self.go(more(pts, [-300.0]), NOW + H)
        self.assertEqual((r["decision"]["band"], r["decision"]["rules"]), (3, ["WE1"]))
        self.assertIsNotNone(self.st()["episode"], "something new is a new alarm")

    def test_widen_is_a_step_per_recent_dismissal_up_to_the_cap_and_the_knobs_are_the_config_s(self):
        m = self.cfg["metrics"]["gate"]
        for n, want in ((0, 0.0), (1, 0.25), (2, 0.5), (4, 1.0), (7, 1.0)):
            st = bands.new_state()
            st["dismissals"] = [[NOW - 60.0 * k, "e%d" % k] for k in range(n)]
            self.assertEqual(bands.widen_of(st, m, NOW), want)
        st = bands.new_state()
        st["dismissals"] = [[NOW - 40 * DAY, "old"], [NOW - 1 * DAY, "new"]]
        self.assertEqual(bands.widen_of(st, m, NOW), 0.25, "a dismissal older than widen_days no longer counts")
        m2 = config("    widen_step: 0.5\n    widen_max: 0.75\n    widen_days: 10\n")["metrics"]["gate"]
        st["dismissals"] = [[NOW - 11 * DAY, "a"], [NOW - 1 * DAY, "b"], [NOW - 2 * DAY, "c"]]
        self.assertEqual(bands.widen_of(st, m2, NOW), 0.75, "two recent steps of 0.5 are capped at widen_max")

    def test_a_closed_episode_is_dismissed_by_id_and_never_accepts_what_exists_only_the_open_one_does(self):
        cfg = config(recover=0)   # the episode closes at the first run in band 0
        self.cfg = cfg
        pts = series(NOW, BAND2)
        self.go(pts, NOW, cfg)
        old = self.st()["episode"]["id"]
        self.go(series(NOW + 3 * H, []), NOW + 3 * H, cfg)
        self.assertEqual((self.st()["episode"], [h["id"] for h in self.st()["history"]]), (None, [old]))
        ok, msg = self.dismiss(now=NOW + 4 * H, episode_id=old)
        self.assertTrue(ok, msg)
        st = self.st()
        self.assertEqual((st["history"][-1]["dismissed"], len(st["dismissals"]), [r for r in st["excluded"] if r[2] == old], st["accepted_until"]), (True, 1, [], None))
        # its points are old: accepting the CURRENT series would mute a pattern that is only now forming (and zero the WE2-WE4 windows)
        # ANOTHER episode open: dismissing the old one must not accept (mute) the points of the one still going on either
        self.go(series(NOW + 5 * H, BAND3), NOW + 5 * H, cfg)
        live = self.st()["episode"]["id"]
        st = self.st()
        st["history"].append({"id": "gate-x", "opened": 1.0, "closed": 2.0, "band_max": 2, "rules": ["WE2"], "bead": None, "dismissed": False, "undelivered": []})
        st["excluded"].append([1.0, 2.0, "gate-x"])
        st["accepted_until"] = None
        self.assertTrue(bands.write_state(bands.state_path(self.city, "gate"), st))
        ok, msg = self.dismiss(now=NOW + 6 * H, episode_id="gate-x")
        self.assertTrue(ok, msg)
        st = self.st()
        self.assertEqual((st["episode"]["id"], st["accepted_until"], [r[2] for r in st["excluded"]]), (live, None, [live]))

    def test_refusals_say_why_and_change_nothing(self):
        self.go(series(NOW, BAND2), NOW)
        snap = json.dumps(self.st(), sort_keys=True)
        for label, kw, needle in (("no reason", dict(reason="  "), "--reason"), ("short reason", dict(reason="ok"), "--reason"), ("dots", dict(reason="..."), "--reason"), ("underscores", dict(reason="___"), "--reason"),
                                  ("the hint's own placeholder", dict(reason=bands.REASON_PLACEHOLDER), "--reason"), ("unknown episode", dict(episode_id="gate-nope"), "não achei")):
            with self.subTest(label):
                ok, msg = self.dismiss(**kw)
                self.assertFalse(ok)
                self.assertIn(needle, msg)
        self.assertEqual(json.dumps(self.st(), sort_keys=True), snap)
        self.assertTrue(self.dismiss()[0])
        ok, msg = self.dismiss()
        self.assertEqual((ok, "nenhum episódio aberto" in msg), (False, True))
        ok, msg = self.dismiss(episode_id=self.st()["history"][-1]["id"])
        self.assertEqual((ok, "já foi dispensado" in msg), (False, True))
        ok, msg, _ = bands.dismiss(self.city, self.cfg, "nosuchmetric", "um motivo qualquer", "x", None, NOW)
        self.assertEqual((ok, "não existe" in msg), (False, True))

    def test_a_state_that_cannot_be_read_or_written_is_not_dismissed(self):
        os.makedirs(bands.state_path(self.city, "gate"))   # a directory where the state file should be: unreadable, not empty
        ok, msg = self.dismiss()
        self.assertEqual((ok, "ilegível" in msg), (False, True))
        os.rmdir(bands.state_path(self.city, "gate"))
        with open(bands.state_path(self.city, "gate"), "w", encoding="utf-8") as fh:
            fh.write("{torn")
        ok, msg = self.dismiss()
        self.assertEqual((ok, "corrompido" in msg), (False, True))
        os.unlink(bands.state_path(self.city, "gate"))
        self.go(series(NOW, BAND2), NOW)
        with mock.patch.object(bands, "write_state", return_value=False):
            ok, msg = self.dismiss()
        self.assertEqual((ok, "não gravou" in msg), (False, True))
        self.assertIsNotNone(self.st()["episode"])
        self.assertFalse(any(x["ev"] == "dismiss" for x in ledger(self.city)), "a dismissal that did not happen leaves no line in the ledger")

    def test_a_state_with_a_dismissal_or_a_history_entry_the_code_cannot_read_is_corrupt_not_half_read(self):
        self.go(series(NOW, BAND2), NOW)
        for label, key, bad in (("dismissal not a pair", "dismissals", ["x"]), ("dismissal time not a number", "dismissals", [["ontem", "e"]]), ("history entry without id", "history", [{}])):
            with self.subTest(label):
                st = self.st()
                st[key] = bad
                self.assertEqual(bands.read_state(bands.state_path(self.city, "gate"))[1], "ok")
                self.assertTrue(bands.write_state(bands.state_path(self.city, "gate"), st))
                self.assertEqual(bands.read_state(bands.state_path(self.city, "gate"))[1], "corrupt")
                r = self.go(series(NOW, BAND2), NOW + 60)   # a run keeps the evidence and starts over: no crash on the widening
                self.assertEqual(r["status"], "ok")
                self.assertTrue(any(".corrupt-" in n for n in os.listdir(bands.state_dir(self.city))))

    def test_a_run_and_a_dismissal_never_hold_the_state_at_the_same_time(self):
        self.go(series(NOW, BAND2), NOW)
        fd = os.open(os.path.join(bands.state_dir(self.city), "gate.lock"), os.O_RDWR | os.O_CREAT)
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            ok, msg = self.dismiss()
            self.assertEqual((ok, "em andamento" in msg), (False, True))
            r = self.go(series(NOW + 600, BAND3), NOW + 600)
            self.assertEqual((r["status"], r["rc"]), ("busy", 0))
        finally:
            os.close(fd)
        self.assertTrue(self.dismiss()[0])

    def test_the_dismissal_names_the_bead_that_stays_open_and_the_ledger_line_carries_it(self):
        self.go(series(NOW, BAND3), NOW)
        self.assertEqual(self.st()["episode"]["bead"], "ga-1")
        ok, msg = self.dismiss()
        self.assertTrue(ok, msg)
        self.assertIn("ga-1", msg)
        self.assertIn("segue aberta", msg, "a human said 'this was normal': the bead of the fix is still there and nothing here closes it")
        self.assertEqual([x.get("bead") for x in ledger(self.city) if x["ev"] == "dismiss"], ["ga-1"])

    def test_a_ledger_that_did_not_take_the_dismissal_is_said_in_the_return_not_only_in_the_text(self):
        self.go(series(NOW, BAND2), NOW)
        with mock.patch.object(bands, "ledger_append", return_value=False):
            ok, msg, noted = bands.dismiss(self.city, self.cfg, "gate", "manutenção planejada", "athos", None, NOW + 60)
        self.assertEqual((ok, noted, "AVISO" in msg), (True, False, True))
        self.assertIsNone(self.st()["episode"], "the state did change: the dismissal happened")
        ok, msg, noted = bands.dismiss(self.city, self.cfg, "gate", "um motivo qualquer", "athos", None, NOW + 120)
        self.assertEqual((ok, noted), (False, None), "a refusal has no ledger question")

    def test_a_city_that_does_not_exist_is_refused_and_nothing_is_created(self):
        nope = os.path.join(self.city, "nao-existe")
        ok, msg, _ = bands.dismiss(nope, self.cfg, "gate", "manutenção planejada", "athos", None, NOW)
        self.assertEqual((ok, "cidade" in msg, os.path.exists(nope)), (False, True, False))

    def test_the_mail_and_the_bead_say_how_to_dismiss_and_the_command_parses(self):
        self.go(series(NOW, BAND3), NOW)
        subject, body = self.ad.last
        hint = bands.dismiss_hint("gate", self.city)
        self.assertIn(hint, body)
        spec = bands.bead_spec(dict(name="gate", city=self.city, m=self.cfg["metrics"]["gate"], cfg=self.cfg, episode={"id": "gate-1", "opened": 1.0}, band=3, diagnosis=None, bead_id=None,
                                    bead_why=None, decision={"rules": ["WE1"], "last": {"ts": 1.0, "value": 5.5, "z": -9.0}}, baseline={"raw_mean": 100.0, "n": 300}),
                               bands.Driver(), self.cfg)
        self.assertIn(hint, spec["description"])
        argv = shlex.split(hint)
        self.assertEqual(argv[:2], ["python3", "-I"])
        args = bands._build_parser().parse_args(argv[3:])
        self.assertEqual((args.cmd, args.metric, args.reason, args.city), ("dismiss", "gate", bands.REASON_PLACEHOLDER, self.city))
        self.assertFalse(bands.dismiss(self.city, self.cfg, "gate", args.reason, "x", None, NOW + 60)[0], "pasted as it stands, the hint dismisses nothing")


def legacy_line(ts, text="MAIL: alarme enviado ao Mayor — Gate abaixo de 8,0/h"):
    return "[%s] %s" % (datetime.datetime.fromtimestamp(ts, bands.BRT).strftime("%Y-%m-%d %H:%M:%S"), text)


class Report(unittest.TestCase):
    """The before/after count of the pilot: the band ledger against what the old fixed rule used to send."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.city = self._tmp.name
        self.cfg = config("    mode: live\n    legacy_log: \".gc/logs/gate-legacy.log\"\n    legacy_pattern: \"MAIL: alarme enviado\"\n")

    def tearDown(self):
        self._tmp.cleanup()

    def ev(self, ts, ev, **kw):
        self.assertTrue(bands.ledger_append(self.city, dict({"ts": ts, "metric": "gate", "ev": ev, "shadow": False}, **kw)))

    def seed(self):
        self.ev(NOW - 20 * DAY, "open", band=2)   # outside the 7-day window, and the FIRST event of the metric: the pivot
        self.ev(NOW - 3 * DAY, "open", band=1, shadow=True)
        self.ev(NOW - 2 * DAY, "open", band=3)
        self.ev(NOW - 2 * DAY, "deliver", band=3)
        self.ev(NOW - 2 * DAY, "bead_open", bead="ga-1")
        self.ev(NOW - 2 * DAY, "diagnose_start")
        self.ev(NOW - 1 * DAY, "deliver", band=2)
        self.ev(NOW - 1 * DAY, "dismiss", reason="x")
        self.ev(NOW - 1 * DAY, "would_deliver", band=2, shadow=True)
        self.ev(NOW - 1 * DAY, "deliver", band=2, shadow=True, ghost=True)   # a shadow flag on a delivery: not a delivery

    def legacy(self, stamps, extra=()):
        os.makedirs(os.path.join(self.city, ".gc", "logs"), exist_ok=True)
        with open(os.path.join(self.city, ".gc", "logs", "gate-legacy.log"), "wb") as fh:
            fh.write(("\n".join([legacy_line(t) for t in stamps] + list(extra)) + "\n").encode("utf-8") + b"[2026-01-01 00:00:00] MAIL: alarme enviado \xff\xfe\n")

    def data(self, cfg=None):
        return bands.report_data(self.city, cfg or self.cfg, 7, NOW)["metrics"]["gate"]

    def test_after_counts_come_from_the_ledger_inside_the_window_only(self):
        self.seed()
        self.assertEqual(self.data()["after"], {"episodes": 2, "deliveries": 2, "beads": 1, "diagnoses": 1, "dismissals": 1, "would_deliver": 1})

    def test_before_counts_the_fixed_rule_in_the_days_up_to_the_first_band_event_and_says_how_much_it_looked_at(self):
        self.seed()
        first = NOW - 20 * DAY
        self.legacy([first - 1 * DAY, first - 2 * DAY, first - 7 * DAY, first - 7 * DAY - 1, first, first + 1 * DAY],
                    extra=[legacy_line(first - DAY, "OK: nada"), "linha sem carimbo MAIL: alarme enviado"])
        d = self.data()
        self.assertEqual(d["pivot"], first)
        self.assertEqual(d["before"]["count"], 3, "the window is [first-7d, first): the start counts, the first event itself and the second before the start do not")
        self.assertEqual((d["before"]["scanned"], d["before"]["first"]), (8, datetime.datetime(2026, 1, 1, tzinfo=bands.BRT).timestamp()), "a zero is only a zero next to this")
        self.assertIsNone(d["before"]["error"])

    def test_with_no_band_event_yet_the_before_window_is_the_last_days_up_to_now(self):
        self.legacy([NOW - 1 * DAY, NOW - 2 * DAY, NOW - 9 * DAY])
        d = self.data()
        self.assertEqual((d["pivot"], d["before"]["count"]), (None, 2))

    def test_what_could_not_be_read_is_not_measured_never_zero(self):
        d = self.data()
        self.assertEqual((d["before"]["count"], "ilegível" in d["before"]["error"]), (None, True), "a log that is not there")
        os.makedirs(os.path.join(self.city, ".gc", "logs", "gate-legacy.log"))
        self.assertIsNone(self.data()["before"]["count"], "a directory where the log should be")
        self.assertIn("não medido", bands.report_text(self.city, self.cfg, 7, NOW))
        os.makedirs(bands.ledger_path(self.city))
        data = bands.report_data(self.city, self.cfg, 7, NOW)
        self.assertEqual((data["metrics"]["gate"]["after"], "ilegível" in data["ledger_error"]), (None, True))
        self.assertIn("LEDGER não medido", bands.report_text(self.city, self.cfg, 7, NOW))
        self.assertIn("antes: não medido", bands.report_text(self.city, self.cfg, 7, NOW), "without the ledger there is no 'first band event' to count back from")

    def test_a_metric_without_a_legacy_log_says_so_and_torn_ledger_lines_are_reported(self):
        cfg = config()
        self.assertIsNone(self.data(cfg)["before"])
        self.assertIn("sem contagem de antes", bands.report_text(self.city, cfg, 7, NOW))
        self.seed()
        with open(bands.ledger_path(self.city), "a", encoding="utf-8") as fh:
            fh.write("garbage\n")
        self.assertEqual(bands.report_data(self.city, cfg, 7, NOW)["torn_lines"], 1)
        self.assertIn("1 linha do ledger ilegível", bands.report_text(self.city, cfg, 7, NOW))

    def test_the_text_carries_the_numbers(self):
        self.seed()
        self.legacy([NOW - 20 * DAY - 1 * DAY])
        text = bands.report_text(self.city, self.cfg, 7, NOW)
        for needle in ("gate (modo live)", "2 episódios", "2 avisos entregues", "1 bead aberta", "1 diagnóstico", "1 dispensa", "1 entrega que teria(m) saído", "antes (regra fixa", "1 aviso "):
            self.assertIn(needle, text)

    def test_by_faixa_says_how_much_the_ledger_covers_and_the_pivot_is_the_first_event_not_the_start_of_the_bands(self):
        text = bands.report_text(self.city, self.cfg, 7, NOW)
        self.assertIn("nenhum evento desta métrica", text, "a quiet run writes nothing: a zero here does not say that any run happened")
        self.seed()
        self.legacy([NOW - 21 * DAY])
        text = bands.report_text(self.city, self.cfg, 7, NOW)
        self.assertIn("1º evento em %s" % bands._when(NOW - 20 * DAY), text)
        self.assertNotIn("nenhum evento desta métrica", text)
        self.assertIn("até o 1º evento das faixas em", text)
        self.assertNotIn("até o início das faixas", text, "the pivot is the first EVENT: a quiet start would make 'início' a lie")

    def test_a_log_that_starts_after_the_window_does_is_said_not_left_to_the_reader(self):
        self.seed()
        first = NOW - 20 * DAY
        os.makedirs(os.path.join(self.city, ".gc", "logs"), exist_ok=True)
        with open(os.path.join(self.city, ".gc", "logs", "gate-legacy.log"), "w", encoding="utf-8") as fh:
            fh.write(legacy_line(first - 2 * DAY) + "\n")   # the window is [first-7d, first): the log only starts 2 days into it
        text = bands.report_text(self.city, self.cfg, 7, NOW)
        self.assertIn("só começa em %s" % bands._when(first - 2 * DAY), text)
        self.legacy([first - 8 * DAY, first - 2 * DAY])
        self.assertNotIn("só começa", bands.report_text(self.city, self.cfg, 7, NOW), "a log that covers the whole window needs no warning")

    def test_the_legacy_keys_go_together_stay_in_the_city_and_the_pattern_compiles(self):
        for extra, needle in (("    legacy_log: \"a.log\"\n", "andam juntos"), ("    legacy_pattern: \"x\"\n", "andam juntos"),
                              ("    legacy_log: \"/etc/a.log\"\n    legacy_pattern: \"x\"\n", "relativo"), ("    legacy_log: \"../a.log\"\n    legacy_pattern: \"x\"\n", "relativo"),
                              ("    legacy_log: \"a.log\"\n    legacy_pattern: \"(\"\n", "expressão regular")):
            with self.subTest(extra):
                with self.assertRaises(bands.ConfigError) as cm:
                    config(extra)
                self.assertIn(needle, str(cm.exception))

    def test_the_shipped_config_counts_the_disk_guards_critical_mails_and_only_those(self):
        m = bands.load_config()["metrics"]["disk_free_delta"]
        self.assertEqual(m["legacy_log"], ".gc/logs/dolt-disk-floor-guard.log")
        sent = "[2026-11-25 12:38:20] CRITICAL sustain confirmed (2/2 consecutive cycles) — mailing Mayor (avail=3GB last-mailed=noneGB)"
        held = "[2026-11-25 13:06:24] CRITICAL sample 1/2 — PENDING, not yet mailing Mayor (single-cycle dip may self-recover; notify above already fired unconditionally)"
        self.assertEqual([bool(re.search(m["legacy_pattern"], l)) for l in (sent, held)], [True, False])


class StatusAndCli(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.city = self._tmp.name
        self.cfg_path = os.path.join(self.city, "bands.yaml")
        with open(self.cfg_path, "w", encoding="utf-8") as fh:
            fh.write(CFG % "    legacy_log: \".gc/logs/g.log\"\n    legacy_pattern: \"MAIL\"\n")

    def tearDown(self):
        self._tmp.cleanup()

    def cli(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = bands.main(list(argv))
        return rc, out.getvalue(), err.getvalue()

    def open_episode(self):   # the metric is in shadow (the default): it opens the episode and sends nothing
        bands.process(self.city, "gate", bands.load_config(self.cfg_path), series(NOW, BAND2), NOW, *NO_DELIVERY)

    def test_status_shows_the_open_episode_the_quiet_metric_and_the_dismissals(self):
        rc, out, _ = self.cli("status", "--city", self.city, "--config", self.cfg_path, "--now", str(NOW))
        self.assertEqual((rc, "sem estado gravado" in out), (0, True))
        self.open_episode()
        rc, out, _ = self.cli("status", "--city", self.city, "--config", self.cfg_path, "--now", str(NOW))
        self.assertEqual(rc, 0)
        for needle in ("gate: episódio gate-", "2σ", "(WE2)", "diagnóstico: ainda não", "bead: ainda não"):
            self.assertIn(needle, out)
        self.assertEqual(self.cli("dismiss", "--city", self.city, "--config", self.cfg_path, "--now", str(NOW + 60), "--metric", "gate", "--reason", "manutenção")[0], 0)
        rc, out, _ = self.cli("status", "--city", self.city, "--config", self.cfg_path, "--now", str(NOW + 120))
        self.assertIn("dispensas: 1 (faixa +25%)", out)

    def write_state(self, **changes):
        st = bands.new_state()
        st.update(changes)
        self.assertTrue(bands.write_state(bands.state_path(self.city, "gate"), st))

    def status(self, now=NOW):
        rc, out, _ = self.cli("status", "--city", self.city, "--config", self.cfg_path, "--now", str(now))
        return rc, out

    def test_status_does_not_judge_the_series_so_no_episode_never_reads_as_in_band(self):
        # a metric that was never measured (no state at all) and, a state with no episode (a collector that stopped, a metric still learning): same honest line
        rc, out = self.status(NOW + 72 * H)
        self.assertEqual(rc, 0)
        for needle in ("sem estado gravado", "não julga a série", "gate-throughput-meter.py --dry-run"):
            self.assertIn(needle, out)   # `gate` is a meter-driven metric here: `tick` skips it, so the hint must name its watcher
        self.assertNotIn("tick --dry-run", out)
        self.assertNotIn("em faixa —", out)
        self.write_state()
        rc, out = self.status(NOW + 72 * H)
        self.assertEqual(rc, 0)
        for needle in ("sem episódio aberto", "não julga a série"):
            self.assertIn(needle, out)
        self.assertNotIn("em faixa —", out, "'no open episode' is what the state says; whether the series is in band is what this command does not know")
        self.assertNotIn("sem estado gravado", out)

    def test_status_shows_why_the_bead_and_the_diagnosis_are_not_there(self):
        self.open_episode()
        st = bands.read_state(bands.state_path(self.city, "gate"))[0]
        st["episode"]["bead_why"] = "bd create saiu com rc=1: connection refused"
        st["episode"]["diagnosis"] = {"ok": False, "text": None, "why": "teto diário de diagnósticos", "at": NOW, "final": True}
        self.assertTrue(bands.write_state(bands.state_path(self.city, "gate"), st))
        rc, out = self.status()
        self.assertEqual(rc, 0)
        for needle in ("connection refused", "teto diário de diagnósticos"):
            self.assertIn(needle, out)
        self.assertNotIn("diagnóstico: não;", out, "a bare 'não' reads the same as 'not needed' and 'not tried yet'")
        self.assertNotIn("bead: —", out)

    def test_status_counts_only_the_dismissals_that_still_widen_the_band(self):
        self.write_state(dismissals=[[NOW - 40 * DAY, "old"]])
        self.assertNotIn("dispensas", self.status()[1], "a dismissal older than widen_days widens nothing: the runbook's 'dispensas que alargam a faixa'")
        self.write_state(dismissals=[[NOW - 40 * DAY, "old"], [NOW - 1 * DAY, "new"]])
        self.assertIn("dispensas: 1 (faixa +25%)", self.status()[1])

    def test_a_city_that_does_not_exist_is_rc_2_for_status_report_and_dismiss_and_nothing_is_created(self):
        nope = os.path.join(self.city, "nao-existe")
        for argv in (["status"], ["report"], ["dismiss", "--metric", "gate", "--reason", "um motivo"]):
            with self.subTest(argv[0]):
                rc, out, _ = self.cli(*(argv + ["--city", nope, "--config", self.cfg_path]))
                self.assertEqual((rc, "cidade" in out, os.path.exists(nope)), (2, True, False))

    def test_a_dismissal_the_ledger_did_not_take_is_rc_3_after_the_state_changed(self):
        self.open_episode()
        with mock.patch.object(bands, "ledger_append", return_value=False):
            rc, out, _ = self.cli("dismiss", "--city", self.city, "--config", self.cfg_path, "--now", str(NOW + 60), "--metric", "gate", "--reason", "manutenção")
        self.assertEqual((rc, "AVISO" in out), (3, True))
        self.assertIsNone(bands.read_state(bands.state_path(self.city, "gate"))[0]["episode"])

    def test_report_days_below_one_is_a_usage_error_not_silently_one(self):
        for days in ("0", "-3"):
            with self.subTest(days):
                self.assertEqual(self.cli("report", "--city", self.city, "--config", self.cfg_path, "--days", days)[0], 64)

    def test_a_state_that_cannot_be_read_is_not_measured_rc_2_never_in_band(self):
        os.makedirs(bands.state_path(self.city, "gate"))
        rc, out, _ = self.cli("status", "--city", self.city, "--config", self.cfg_path)
        self.assertEqual((rc, "não medido" in out, "em faixa" in out), (2, True, False))

    def test_report_prints_rc_0_and_a_broken_ledger_is_rc_2(self):
        rc, out, _ = self.cli("report", "--city", self.city, "--config", self.cfg_path, "--days", "3", "--now", str(NOW))
        self.assertEqual((rc, "últimos 3 dias" in out), (0, True))
        os.makedirs(bands.ledger_path(self.city))
        self.assertEqual(self.cli("report", "--city", self.city, "--config", self.cfg_path)[0], 2)

    def test_dismiss_by_the_cli_and_its_refusals(self):
        self.open_episode()
        base = ("dismiss", "--city", self.city, "--config", self.cfg_path, "--now", str(NOW + 60), "--metric", "gate")
        rc, out, _ = self.cli(*base, "--reason", "manutenção planejada", "--by", "athos")
        self.assertEqual((rc, "dispensado" in out), (0, True), out)
        self.assertEqual([(x["by"], x["reason"]) for x in ledger(self.city) if x["ev"] == "dismiss"], [("athos", "manutenção planejada")])
        rc, out, _ = self.cli(*base, "--reason", "de novo?")
        self.assertEqual((rc, "nenhum episódio aberto" in out), (1, True))
        for argv in (["dismiss", "--city", self.city, "--config", self.cfg_path], ["dismiss", "--metric", "gate"], ["nonsense"], []):
            with self.subTest(argv):
                self.assertEqual(self.cli(*argv)[0], 64)

    def test_a_bad_config_is_rc_2_for_every_command_and_never_all_quiet(self):
        with open(self.cfg_path, "w", encoding="utf-8") as fh:
            fh.write("version: 1\nmetrcs:\n  gate:\n    description: \"t\"\n")
        for cmd in ("status", "report", "dismiss"):
            argv = [cmd, "--city", self.city, "--config", self.cfg_path] + (["--metric", "gate", "--reason", "um motivo"] if cmd == "dismiss" else [])
            with self.subTest(cmd):
                rc, out, _ = self.cli(*argv)
                self.assertEqual((rc, "inertes" in out), (2, True))


class InheritedGaps(unittest.TestCase):
    """What the 2a and 2b selftests left to the slice that adds the human side: each case fails when the code beside it is broken."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.city = self._tmp.name

    def tearDown(self):
        self._tmp.cleanup()

    def test_a_dry_run_with_a_series_judges_and_writes_nothing(self):
        for cfg in (config(), config("")):   # live and shadow
            r = bands.process(self.city, "gate", cfg, series(NOW, BAND3), NOW, bands.Driver(), None, dry=True)
            self.assertEqual((r["status"], r["decision"]["band"], r["rc"]), ("ok", 3, 0), r["lines"])
            self.assertEqual(r["owed"], [3], "the band that WOULD be owed is said")
            self.assertFalse(os.path.exists(bands.state_dir(self.city)), "no state, no ledger, no lock: a dry run leaves no trace")

    def test_the_shadow_flag_of_the_ledger_follows_the_mode_of_the_metric(self):
        bands.process(self.city, "gate", config(""), series(NOW, BAND2), NOW, *NO_DELIVERY)
        self.assertEqual([(r["ev"], r["shadow"]) for r in ledger(self.city)], [("open", True), ("would_deliver", True)])
        # the live side (open, diagnose_start, deliver... all shadow False) is Dismissal.test_dismissing_closes_the_episode...: it reads the dismiss line of a live run
        with tempfile.TemporaryDirectory() as d:
            bands.process(d, "gate", config(), series(NOW, BAND2), NOW, bands.Driver(), Fake())
            self.assertEqual([(r["ev"], r["shadow"]) for r in ledger(d)], [("open", False), ("diagnose_start", False), ("diagnose_done", False), ("deliver", False)])

    def test_would_deliver_names_the_actions_without_log(self):
        for extra, band, want in (("", BAND3, ["diagnose", "mail", "bead"]), ("    actions:\n      band2: [log, mail]\n", BAND2, ["mail"])):
            with self.subTest(extra):
                with tempfile.TemporaryDirectory() as d:
                    bands.process(d, "gate", config(extra), series(NOW, band), NOW, *NO_DELIVERY)
                    self.assertEqual([r["actions"] for r in ledger(d) if r["ev"] == "would_deliver"], [want])

    def test_an_episode_id_taken_in_the_same_minute_gets_a_number_from_history_or_from_excluded(self):
        m, dec = config()["metrics"]["gate"], {"band": 2, "rules": ["WE2"], "window_start": NOW - 8 * H}
        st, ids = bands.new_state(), []
        for _ in range(3):
            st2 = bands.step(st, dec, NOW, m, "gate")[0]
            ep = st2["episode"]
            ids.append(ep["id"])
            st2["history"].append({"id": ep["id"], "opened": NOW, "closed": NOW, "band_max": 2, "rules": ["WE2"], "bead": None, "dismissed": False})
            st2["episode"], st = None, st2
        self.assertEqual(ids, ["gate-20261128-0830", "gate-20261128-0830-2", "gate-20261128-0830-3"])
        only_excluded = dict(bands.new_state(), excluded=[[1.0, 2.0, "gate-20261128-0830"]])
        self.assertEqual(bands.step(only_excluded, dec, NOW, m, "gate")[0]["episode"]["id"], "gate-20261128-0830-2")
        only_history = dict(bands.new_state(), history=[{"id": "gate-20261128-0830", "opened": NOW, "closed": NOW, "band_max": 2, "rules": ["WE2"], "bead": None, "dismissed": False}])
        self.assertEqual(bands.step(only_history, dec, NOW, m, "gate")[0]["episode"]["id"], "gate-20261128-0830-2", "its excluded range may be gone (expired) while the history still has it")

    def test_an_excluded_range_expires_after_baseline_days_unless_its_episode_is_still_open(self):
        m, now = config()["metrics"]["gate"], NOW
        st = dict(bands.new_state(), excluded=[[1.0, now - 15 * DAY, "old"], [1.0, now - 13 * DAY, "recent"], [1.0, None, "open"]])
        kept = [r[2] for r in bands.step(st, {"band": 0, "rules": [], "window_start": now}, now, m, "gate")[0]["excluded"]]
        self.assertEqual(kept, ["recent", "open"], "baseline_days is 14: a range that ended before the window is no use any more")

    def test_the_excluded_ranges_of_the_state_reach_judge_so_a_failure_that_lasts_never_becomes_the_normal(self):
        pts = series(NOW, BAND3 * 2)
        bands.process(self.city, "gate", config(""), pts, NOW, *NO_DELIVERY)
        later = more(pts, [-300.0] * 10)
        r = bands.process(self.city, "gate", config(""), later, NOW + 10 * H, *NO_DELIVERY)
        self.assertEqual((r["status"], r["decision"]["band"]), ("ok", 3))
        self.assertLess(abs(r["baseline"]["raw_mean"] - 100.0), 0.5, "the points of the open episode stay out of the baseline")
        self.assertLess(r["baseline"]["sigma"], 5)


def run():
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    res = unittest.TextTestRunner(verbosity=0, stream=sys.stderr).run(suite)
    bad = len(res.failures) + len(res.errors)
    print("bands_dismiss.selftest: %d ok, %d failed" % (res.testsRun - bad, bad))
    return 0 if res.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(run())
