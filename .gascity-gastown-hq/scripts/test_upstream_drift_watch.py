#!/usr/bin/env python3
"""test_upstream_drift_watch.py (ga-3gh8dx7.2): hermetic suite for scripts/upstream-drift-watch.py. The city, the state file and the silence window (the REAL quiet_hours.py, TZ=BRT3) are real; only the processes are fake: `World` answers gh api / gc / bd / dolt / ps / notify with canned data and
records every call the script makes, so a test can say "no bead was created" by looking at the calls. `python3 -I scripts/test_upstream_drift_watch.py` (3.9+); UDW_UNDER_TEST=<copy that sits beside the real siblings> runs it against a mutant."""
import contextlib, datetime, importlib.util, io, json, os, shutil, sys, tempfile, time, tomllib, unittest  # noqa: E401
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("UDW_UNDER_TEST") or os.path.join(HERE, "upstream-drift-watch.py")
_spec = importlib.util.spec_from_file_location("udw", SUT)
W = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(W)

NOW = "2026-12-14T11:05:00Z"  # a Monday, 08:05 in UTC-3: the first minutes after the 00h-08h silence window
NIGHT = "2026-12-14T05:00:00Z"  # 02:00 local: inside it
ARGS = ["--gh", "gh", "--bd", "bd", "--gc", "gc", "--dolt", "dolt", "--notify", "notify"]


def rel(tag, day, body="", pre=False):
    return {"tag_name": tag, "published_at": day + "T12:00:00Z", "prerelease": pre, "draft": False, "body": body}


def cmp_(lack, since, ours_only=0):
    d = {"ahead_by": lack, "behind_by": ours_only, "commits": []}
    if since:
        d["commits"] = [{"commit": {"committer": {"date": since + "T10:00:00Z"}}}]
    return d


class World:
    """Everything outside the script. `gh` maps a substring of the api path to (rc, object); `fail` is a set of substrings whose call fails."""

    def __init__(self):
        self.calls, self.n = [], 0
        self.gh = {
            "gascity/compare": (0, cmp_(4209, "2026-06-02")),
            "gascity/releases": (0, [rel("v1.5.1", "2026-11-20"), rel("v1.5.2-rc.1", "2026-12-01", pre=True), rel("v1.4.0", "2026-09-01"), rel("v1.2.1", "2026-05-20"), rel("v1.2.0", "2026-04-01")]),
            "beads/compare": (0, cmp_(1099, "2026-08-09")),
            "beads/releases": (0, [rel("v1.3.4", "2026-11-10"), rel("v1.2.0", "2026-09-30"), rel("v1.1.0", "2026-08-01")]),
            "dolt/releases": (0, [rel("v2.8.0", "2026-11-01"), rel("v2.5.0", "2026-10-01"), rel("v2.4.0", "2026-09-02"), rel("v2.3.1", "2026-08-15")]),
            "gastown/compare": (0, cmp_(323, "2026-05-09")),
            "gastown/releases": (0, [rel("v1.2.1", "2026-11-15"), rel("v1.1.0", "2026-04-01")]),
        }
        self.fail, self.beads, self.created, self.comments, self.sent = set(), {}, [], [], []
        self.gc_out = (0, "gc v1.2.1-dev\ncommit: aaaabbbbccccdddd1111\n")
        self.bd_ver = (0, json.dumps({"version": "1.1.0", "build": "861fd98b9deadbeef"}))
        self.dolt_pid, self.dolt_comm = (0, "4242\n"), (0, "/opt/dolt/bin/dolt\n")
        self.dolt_server_v, self.dolt_path_v = (0, "dolt version 2.3.1\n"), (0, "dolt version 2.0.0\n")
        self.rc = {}  # notify / mail / create / comment / list -> (rc, out) override
        self.create_invisible = False

    def run(self, argv, timeout=90, cwd=None):
        self.calls.append(list(argv))
        h = argv[0]
        if h == "gh":
            path = argv[2]
            if any(f in path for f in self.fail):
                return 1, ""
            for k, (rc, obj) in self.gh.items():
                if k in path:
                    return rc, obj if isinstance(obj, str) else json.dumps(obj)
            raise AssertionError("unplanned gh path: %s" % path)
        if h == "gc":
            if argv[1] == "version":
                return self.gc_out
            if argv[1:3] == ["mail", "send"]:
                self.sent.append(("mail", argv))
                return self.rc.get("mail", (0, ""))
        if h == "notify":
            self.sent.append(("notify", argv))
            return self.rc.get("notify", (0, ""))
        if h == "bd":
            return self.bd(argv)
        if h == "bash":
            return self.dolt_pid
        if h == "ps":
            return self.dolt_comm
        if h == "/opt/dolt/bin/dolt":
            return self.dolt_server_v
        if h == "dolt":
            return self.dolt_path_v
        raise AssertionError("unplanned call: %r" % (argv,))

    def bd(self, argv):
        if argv[1] == "version":
            return self.bd_ver
        if argv[1] == "list":
            if "list" in self.rc:
                return self.rc["list"]
            label = argv[argv.index("--label") + 1]
            return 0, json.dumps(self.beads.get(label, []))
        if argv[1] == "create":
            if "create" in self.rc:
                return self.rc["create"]
            self.n += 1
            bid = "ga-new%d" % self.n
            labels = argv[argv.index("-l") + 1].split(",")
            self.created.append({"id": bid, "argv": argv, "labels": labels})
            if not self.create_invisible:
                lab = [x for x in labels if x.startswith("upstream-drift:")][0]
                self.beads.setdefault(lab, []).append({"id": bid, "status": "open"})
            return 0, bid + "\n"
        if argv[1] == "comment":
            self.comments.append(argv)
            return self.rc.get("comment", (0, ""))
        raise AssertionError("unplanned bd call: %r" % (argv,))


class Base(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="udw-")
        self.addCleanup(shutil.rmtree, self.root, True)
        self.city = os.path.join(self.root, "city")
        os.makedirs(self.city)
        old = os.environ.get("TZ")
        os.environ["TZ"] = "BRT3"  # UTC-3 without tzdata
        time.tzset()
        self.addCleanup(lambda: (os.environ.pop("TZ", None) if old is None else os.environ.update(TZ=old), time.tzset()))
        self.w = World()
        p = mock.patch.object(W, "run", self.w.run)
        p.start()
        self.addCleanup(p.stop)

    def go(self, *extra, now=NOW):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = W.entry(["--city", self.city, "--now", now, "--json"] + ARGS + list(extra))
        return rc, json.loads(buf.getvalue()) if buf.getvalue().startswith("{") else buf.getvalue()

    def comp(self, rep, cid):
        return next(c for c in rep["components"] if c["id"] == cid)

    def state_file(self):
        return os.path.join(self.city, ".gc", "upstream-drift-state.json")

    def quiet(self):
        """Within the limits on every component: little behind, recent, no risk words."""
        w = self.w
        w.gh["gascity/compare"] = (0, cmp_(12, "2026-12-10"))
        w.gh["gascity/releases"] = (0, [rel("v1.3.0", "2026-12-01"), rel("v1.2.1", "2026-05-20")])
        w.gh["beads/compare"] = (0, cmp_(7, "2026-12-08"))
        w.gh["beads/releases"] = (0, [rel("v1.2.0", "2026-12-01"), rel("v1.1.0", "2026-08-01")])
        w.gh["dolt/releases"] = (0, [rel("v2.4.0", "2026-12-05"), rel("v2.3.1", "2026-08-15")])
        w.gh["gastown/compare"] = (0, cmp_(3, "2026-12-09"))
        w.gh["gastown/releases"] = (0, [rel("v1.2.0", "2026-12-01"), rel("v1.1.0", "2026-04-01")])


class Measure(Base):
    def test_four_components_measured_from_the_artifacts(self):
        rc, rep = self.go()
        self.assertEqual(rc, 0)
        self.assertTrue(rep["complete"])
        gc, bd, dolt, gt = (self.comp(rep, c) for c in ("gc", "bd", "dolt", "gastown"))
        self.assertEqual((gc["lack"], gc["since"], gc["days"]), (4209, "2026-06-02T10:00:00Z", 195))
        self.assertEqual((gc["base_release"], gc["derived"], gc["latest"], gc["minor_lag"]), ("v1.2.1", True, "v1.5.1", 3))  # the rc is not "latest"
        self.assertEqual((bd["lack"], bd["latest"], bd["minor_lag"], bd["derived"]), (1099, "v1.3.4", 2, False))
        self.assertEqual((dolt["lack"], dolt["since"], dolt["latest"], dolt["minor_lag"], dolt["behind_releases"]), (None, "2026-09-02T12:00:00Z", "v2.8.0", 5, 3))
        self.assertEqual((gt["lack"], gt["days"], gt["base_release"], gt["minor_lag"]), (323, 219, "v1.1.0", 1))
        self.assertIn("servidor vivo", dolt["ours"])

    def test_gc_is_measured_at_the_commit_it_runs(self):
        self.go()
        paths = [c[2] for c in self.w.calls if c[0] == "gh" and "gascity/compare" in c[2]]
        self.assertEqual(paths, ["repos/gastownhall/gascity/compare/aaaabbbbccccdddd1111...main?per_page=1&page=1"])
        paths = [c[2] for c in self.w.calls if c[0] == "gh" and "gastown/compare" in c[2]]
        self.assertEqual(paths, ["repos/athosmartins/gastown/compare/main...gastownhall:main?per_page=1&page=1"])

    def test_dolt_uses_the_server_binary_not_the_path_cli(self):
        _, rep = self.go()
        self.assertEqual(self.comp(rep, "dolt")["minor_lag"], 5)  # 2.3.1 (server), not 2.0.0 (PATH)
        self.w.dolt_pid = (1, "")
        rc, rep = self.go()
        d = self.comp(rep, "dolt")
        self.assertIn("CLI do PATH", d["ours"])
        self.assertTrue(any("pode não ser o que roda" in n for n in d["info"]))
        self.assertEqual(d["state"], "ok")  # said, but a fallback is not an unread piece

    def test_unreadable_lack_is_not_a_zero_and_opens_nothing(self):
        self.w.fail = {"gascity/compare"}
        rc, rep = self.go("--apply")
        gc = self.comp(rep, "gc")
        self.assertIsNone(gc["lack"])
        self.assertNotEqual(gc["state"], "ok")
        self.assertEqual(gc["triggers"], [])
        self.assertFalse(rep["complete"])
        self.assertEqual(rc, 2)
        self.assertNotIn("gc", rep["beads"])
        self.assertFalse([c for c in self.w.created if "upstream-drift:gc" in c["labels"]])
        self.assertIn("NÃO MEDIDO", rep["message"])

    def test_release_list_unreadable_is_partial_not_zero_minors(self):
        self.w.fail = {"beads/releases"}
        rc, rep = self.go()
        bd = self.comp(rep, "bd")
        self.assertEqual((bd["state"], bd["lack"]), ("parcial", 1099))  # the commit distance WAS read and stays
        self.assertIsNone(bd["minor_lag"])  # the unread release lag is not a 0
        self.assertEqual([t["kind"] for t in bd["triggers"]], ["dias"])  # and only what was read can trigger
        self.assertEqual(rc, 2)

    def test_gh_totally_down_every_component_not_measured(self):
        self.w.fail = {"repos/"}
        rc, rep = self.go("--apply")
        self.assertEqual({c["state"] for c in rep["components"]}, {"nao-medido"})
        self.assertEqual(rc, 2)
        self.assertEqual(self.w.created, [])
        self.assertEqual(self.w.comments, [])

    def test_a_failing_component_does_not_stop_the_others(self):
        self.w.gc_out = (1, "")
        rc, rep = self.go()
        self.assertEqual(self.comp(rep, "gc")["state"], "nao-medido")
        self.assertEqual(self.comp(rep, "bd")["state"], "ok")
        self.assertEqual(rc, 2)

    def test_binary_output_unreadable_is_not_measured(self):
        self.w.bd_ver = (0, "not json at all")
        _, rep = self.go()
        self.assertEqual(self.comp(rep, "bd")["state"], "nao-medido")
        self.w.bd_ver = (0, "[1, 2]")  # valid JSON of the wrong shape
        _, rep = self.go()
        self.assertEqual(self.comp(rep, "bd")["state"], "nao-medido")

    def test_since_without_a_date_keeps_the_count_and_says_so(self):
        self.w.gh["gascity/compare"] = (0, {"ahead_by": 50, "behind_by": 0, "commits": [{"commit": {}}]})
        _, rep = self.go()
        gc = self.comp(rep, "gc")
        self.assertEqual(gc["lack"], 50)
        self.assertIsNone(gc["days"])
        self.assertEqual(gc["state"], "parcial")

    def test_second_release_page_failing_does_not_invent_a_latest(self):
        full = [rel("v2.%d.0" % i, "2026-11-%02d" % (i % 28 + 1)) for i in range(1, 101)]
        self.w.gh["beads/releases"] = (0, full)  # a full page that never reaches ours: the walker asks for page 2...
        orig = self.w.run

        def run(argv, timeout=90, cwd=None):
            if argv[0] == "gh" and "beads/releases" in argv[2] and "page=2" in argv[2]:
                self.w.calls.append(list(argv))
                return 1, ""
            return orig(argv, timeout, cwd)
        with mock.patch.object(W, "run", run):
            _, rep = self.go()
        bd = self.comp(rep, "bd")
        self.assertIsNone(bd["latest"])
        self.assertNotEqual(bd["state"], "ok")


class Limits(Base):
    def test_all_four_over_their_limits(self):
        _, rep = self.go()
        kinds = {c["id"]: {t["kind"] for t in c["triggers"]} for c in rep["components"]}
        self.assertEqual(kinds["gc"], {"dias", "minors"})
        self.assertEqual(kinds["bd"], {"dias", "minors"})
        self.assertEqual(kinds["dolt"], {"dias", "minors"})
        self.assertEqual(kinds["gastown"], {"dias"})  # 1 minor is AT the limit, not over it

    def test_within_limits_nothing_opens(self):
        self.quiet()
        rc, rep = self.go("--apply")
        self.assertEqual(rc, 0)
        self.assertEqual([c["triggers"] for c in rep["components"]], [[], [], [], []])
        self.assertEqual(self.w.created, [])
        self.assertIn("0 de 4 acima do limite", rep["message"])

    def test_sixty_days_exactly_is_not_over_sixty_one_is(self):
        self.quiet()
        self.w.gh["gascity/compare"] = (0, cmp_(12, "2026-10-15"))  # NOW - 60 d = 2026-10-15T11:05; commit at 10:00 -> 60 d and a bit
        _, rep = self.go()
        self.assertEqual(self.comp(rep, "gc")["days"], 60)
        self.assertEqual(self.comp(rep, "gc")["triggers"], [])
        self.w.gh["gascity/compare"] = (0, cmp_(12, "2026-10-14"))
        _, rep = self.go()
        self.assertEqual([t["kind"] for t in self.comp(rep, "gc")["triggers"]], ["dias"])

    def test_old_but_nothing_to_pull_is_not_a_trigger(self):
        self.quiet()
        self.w.gh["gascity/compare"] = (0, cmp_(0, None, ours_only=900))
        self.w.gh["gascity/releases"] = (0, [rel("v1.2.1", "2026-05-20")])
        _, rep = self.go()
        gc = self.comp(rep, "gc")
        self.assertEqual((gc["lack"], gc["triggers"]), (0, []))

    def test_security_keyword_in_a_newer_release_triggers_even_when_recent_and_one_minor(self):
        self.quiet()
        self.w.gh["beads/releases"] = (0, [rel("v1.2.0", "2026-12-01", body="### Fixes\n- Fixes CVE-2026-31337 in the sql parser\n"), rel("v1.1.0", "2026-08-01")])
        _, rep = self.go()
        bd = self.comp(rep, "bd")
        self.assertEqual([t["kind"] for t in bd["triggers"]], ["risco"])
        self.assertEqual(bd["risk"][0]["tag"], "v1.2.0")
        self.assertIn("CVE-2026-31337", bd["risk"][0]["line"])
        self.assertIn("confira", bd["triggers"][0]["text"])  # a keyword hint, not a verdict

    def test_data_loss_keyword_but_only_in_releases_newer_than_ours(self):
        self.quiet()
        self.w.gh["dolt/releases"] = (0, [rel("v2.4.0", "2026-12-05", body="plain"), rel("v2.3.1", "2026-08-15", body="fixed data loss on crash")])
        _, rep = self.go()
        self.assertEqual(self.comp(rep, "dolt")["risk"], [])  # ours (2.3.1) already has that fix

    def test_major_behind_is_over_the_minor_limit(self):
        self.quiet()
        self.w.gh["dolt/releases"] = (0, [rel("v3.0.0", "2026-12-05"), rel("v2.3.1", "2026-08-15")])
        _, rep = self.go()
        d = self.comp(rep, "dolt")
        self.assertTrue(d["major_behind"])
        self.assertEqual([t["kind"] for t in d["triggers"]], ["minors"])
        self.assertIn("MAIOR", d["triggers"][0]["text"])

    def test_ahead_of_every_release_has_zero_lag(self):
        self.quiet()
        self.w.gh["dolt/releases"] = (0, [rel("v2.3.0", "2026-07-01")])
        _, rep = self.go()
        d = self.comp(rep, "dolt")
        self.assertEqual((d["minor_lag"], d["behind_releases"], d["triggers"]), (0, 0, []))


class Beads(Base):
    def over(self, *keep):
        """Only these components over their limits (the quiet world, then the live-like numbers for `keep`)."""
        self.quiet()
        live = World().gh
        for cid, keys in {"gc": ("gascity/compare", "gascity/releases"), "bd": ("beads/compare", "beads/releases"), "dolt": ("dolt/releases",), "gastown": ("gastown/compare", "gastown/releases")}.items():
            if cid in keep:
                for k in keys:
                    self.w.gh[k] = live[k]

    def test_dry_run_writes_and_sends_nothing(self):
        rc, rep = self.go()
        self.assertEqual(rep["mode"], "dry-run")
        self.assertIsNone(rep["delivery"])
        self.assertEqual(self.w.created, [])
        self.assertEqual(self.w.sent, [])
        self.assertFalse(os.path.exists(self.state_file()))
        self.assertFalse([c for c in self.w.calls if c[0] == "bd" and c[1] in ("create", "comment")])

    def test_creates_one_parked_p1_bead_per_overlimit_component(self):
        self.over("gc", "dolt")
        rc, rep = self.go("--apply")
        self.assertEqual(rc, 0)
        self.assertEqual(sorted(c["labels"][3] for c in self.w.created), ["upstream-drift:dolt", "upstream-drift:gc"])
        for c in self.w.created:
            a = c["argv"]
            self.assertEqual(a[a.index("-p") + 1], "1")
            self.assertEqual(a[a.index("-t") + 1], "task")
            self.assertIn("pilot:no-auto-dispatch", c["labels"])
            self.assertIn("next-action:mayor", c["labels"])
            self.assertNotIn("gc.routed_to", " ".join(a))  # born parked on the Mayor, not routed to a pool
            self.assertIn("NUNCA atualiza sozinho", a[a.index("-d") + 1])
        self.assertEqual(set(rep["beads"]), {"gc", "dolt"})
        self.assertIn("ga-new", rep["message"])
        self.assertTrue(os.path.exists(self.state_file()))

    def test_second_run_does_not_duplicate_and_does_not_re_comment(self):
        self.over("gc")
        self.go("--apply")
        self.go("--apply")
        self.assertEqual(len(self.w.created), 1)
        self.assertEqual(self.w.comments, [])

    def test_open_bead_gets_a_comment_when_the_picture_changes(self):
        self.over("gc")
        self.go("--apply")
        self.w.gh["gascity/compare"] = (0, cmp_(4400, "2026-06-02"))
        self.go("--apply")
        self.assertEqual(len(self.w.created), 1)
        self.assertEqual(len(self.w.comments), 1)
        self.assertEqual(self.w.comments[0][2], "ga-new1")
        self.assertIn("4400", self.w.comments[0][3])

    def test_days_ticking_alone_does_not_comment(self):
        self.over("gc")
        self.go("--apply")
        self.go("--apply", now="2026-12-21T11:05:00Z")
        self.assertEqual(self.w.comments, [])

    def test_existing_open_bead_without_state_file_is_commented_not_duplicated(self):
        self.over("gc")
        self.w.beads["upstream-drift:gc"] = [{"id": "ga-old1", "status": "open"}]
        self.go("--apply")
        self.assertEqual(self.w.created, [])
        self.assertEqual(self.w.comments[0][2], "ga-old1")

    def test_in_progress_bead_counts_as_open(self):
        self.over("gc")
        self.w.beads["upstream-drift:gc"] = [{"id": "ga-old1", "status": "in_progress"}]
        self.go("--apply")
        self.assertEqual(self.w.created, [])

    def test_recently_closed_bead_is_not_reopened_every_monday(self):
        self.over("gc")
        self.w.beads["upstream-drift:gc"] = [{"id": "ga-old1", "status": "closed", "closed_at": "2026-12-01T10:00:00Z"}]
        rc, rep = self.go("--apply")
        self.assertEqual((self.w.created, self.w.comments), ([], []))
        self.assertIn("não reabro", rep["actions"]["gc"])
        self.assertEqual(rc, 0)

    def test_closed_bead_with_no_readable_date_is_not_reopened(self):
        self.over("gc")
        self.w.beads["upstream-drift:gc"] = [{"id": "ga-old1", "status": "closed"}]
        self.go("--apply")
        self.assertEqual(self.w.created, [])

    def test_long_closed_bead_lets_a_new_one_open(self):
        self.over("gc")
        self.w.beads["upstream-drift:gc"] = [{"id": "ga-old1", "status": "closed", "closed_at": "2026-10-01T10:00:00Z"}]
        self.go("--apply")
        self.assertEqual(len(self.w.created), 1)

    def test_lookup_failure_is_dont_know_and_creates_nothing(self):
        self.over("gc")
        self.w.rc["list"] = (1, "")
        rc, rep = self.go("--apply")
        self.assertEqual(self.w.created, [])
        self.assertEqual(rc, 1)
        self.assertIn("não sei", rep["actions"]["gc"])
        self.assertIn("NÃO aberta/atualizada", rep["message"])

    def test_lookup_garbage_is_dont_know_too(self):
        self.over("gc")
        self.w.rc["list"] = (0, '{"not": "a list"}')
        rc, _ = self.go("--apply")
        self.assertEqual((self.w.created, rc), ([], 1))

    def test_create_that_cannot_be_found_by_its_label_is_reported(self):
        self.over("gc")
        self.w.create_invisible = True
        rc, rep = self.go("--apply")
        self.assertEqual(rc, 1)
        self.assertIn("confira à mão", rep["actions"]["gc"])

    def test_create_failure_is_exit_1_and_the_others_still_run(self):
        self.over("gc", "bd")
        self.w.rc["create"] = (1, "")
        rc, rep = self.go("--apply")
        self.assertEqual(rc, 1)
        self.assertEqual(set(rep["actions"]), {"gc", "bd"})  # both tried

    def test_comment_failure_is_exit_1_and_the_state_is_not_advanced(self):
        self.over("gc")
        self.go("--apply")
        self.w.gh["gascity/compare"] = (0, cmp_(4400, "2026-06-02"))
        self.w.rc["comment"] = (1, "")
        rc, _ = self.go("--apply")
        self.assertEqual(rc, 1)
        self.w.rc.pop("comment")
        rc, _ = self.go("--apply")  # next week it tries again: the signature was not recorded
        self.assertEqual((rc, len(self.w.comments)), (0, 2))

    def test_unreadable_state_file_costs_at_most_a_comment_never_a_bead(self):
        self.over("gc")
        self.go("--apply")
        with open(self.state_file(), "w") as f:
            f.write("{{{ not json")
        rc, rep = self.go("--apply")
        self.assertEqual(len(self.w.created), 1)
        self.assertIn("ilegível", rep["state_note"])
        self.assertEqual(rc, 0)


class Message(Base):
    def test_sent_outside_the_silence_window_by_both_channels(self):
        rc, rep = self.go("--apply")
        self.assertEqual(rep["delivery"], {"notify": "enviado", "mail": "enviado"})
        kinds = [k for k, _ in self.w.sent]
        self.assertEqual(sorted(kinds), ["mail", "notify"])
        mail = next(a for k, a in self.w.sent if k == "mail")
        self.assertEqual(mail[:4], ["gc", "mail", "send", "mayor"])
        self.assertIn("4 de 4 acima do limite", mail[5])
        self.assertEqual(rc, 0)

    def test_held_inside_the_silence_window_but_beads_are_still_opened(self):
        rc, rep = self.go("--apply", now=NIGHT)
        self.assertTrue(rep["silence"]["held"])
        self.assertEqual(self.w.sent, [])
        self.assertIsNone(rep["delivery"])
        self.assertEqual(len(self.w.created), 4)  # beads are not messages
        self.assertEqual(rc, 0)

    def test_window_unreadable_holds_the_line_and_exits_2(self):
        with mock.patch.object(W, "Q", None):
            rc, rep = self.go("--apply")
        self.assertIsNone(rep["silence"]["held"])
        self.assertEqual(self.w.sent, [])
        self.assertEqual(rc, 2)
        with mock.patch.dict(os.environ, {"NIGHT_START_HOUR": "abc"}):
            self.w.sent.clear()
            rc, rep = self.go("--apply")
        self.assertIsNone(rep["silence"]["held"])
        self.assertEqual((self.w.sent, rc), ([], 2))

    def test_one_channel_failing_does_not_stop_the_other(self):
        self.w.rc["notify"] = (1, "")
        rc, rep = self.go("--apply")
        self.assertEqual(rep["delivery"], {"notify": "falhou", "mail": "enviado"})
        self.assertEqual(rc, 1)

    def test_a_channel_that_could_not_run_is_not_called_sent(self):
        orig = self.w.run

        def run(argv, timeout=90, cwd=None):
            return (None, "") if argv[0] == "notify" else orig(argv, timeout, cwd)
        with mock.patch.object(W, "run", run):
            rc, rep = self.go("--apply")
        self.assertEqual(rep["delivery"]["notify"], "nao-rodou")
        self.assertEqual(rc, 1)

    def test_unread_component_is_said_in_the_message_not_dropped(self):
        self.w.gc_out = (1, "")
        _, rep = self.go()
        self.assertIn("gc (gascity): NÃO MEDIDO", rep["message"])
        self.assertIn("1 sem leitura completa", rep["message"])
        self.assertEqual(len(rep["message"].splitlines()), 5)  # head + four components

    def test_human_report_and_dry_run_footer(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = W.entry(["--city", self.city, "--now", NOW] + ARGS)
        out = buf.getvalue()
        self.assertEqual(rc, 0)
        self.assertIn("dry-run: nada foi aberto nem enviado", out)
        self.assertIn("gc (gascity): 4209 commits à frente no upstream desde 02/06 (195 d) · v1.2.1 → v1.5.1 (derivado) · 3 minors", out)


class Edges(Base):
    def test_usage_errors_exit_64(self):
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertEqual(W.entry(["--nope"]), 64)
            self.assertEqual(W.entry(["--now", "ontem"]), 64)
        self.assertIn("uso:", err.getvalue())

    def test_an_unplanned_exception_is_exit_70_with_the_traceback(self):
        err = io.StringIO()
        with mock.patch.object(W, "measure", side_effect=RuntimeError("boom")), contextlib.redirect_stderr(err):
            self.assertEqual(W.entry(["--city", self.city, "--now", NOW] + ARGS), 70)
        self.assertIn("boom", err.getvalue())
        self.assertIn("ERRO INESPERADO", err.getvalue())

    def test_the_binary_that_does_not_exist_is_not_measured_not_a_crash(self):
        def run(argv, timeout=90, cwd=None):
            return None, ""
        with mock.patch.object(W, "run", run):
            rc, rep = self.go()
        self.assertEqual({c["state"] for c in rep["components"]}, {"nao-medido"})
        self.assertEqual(rc, 2)


class Order(unittest.TestCase):
    def test_the_order_points_at_this_script_and_runs_after_the_weekly_summary(self):
        with open(os.path.join(HERE, "..", "packs", "town-deltas", "orders", "upstream-drift-watch.toml"), "rb") as f:
            o = tomllib.load(f)["order"]
        with open(os.path.join(HERE, "..", "packs", "town-deltas", "orders", "auto-melhoria-weekly.toml"), "rb") as f:
            weekly = tomllib.load(f)["order"]
        self.assertEqual(o["trigger"], "cron")
        self.assertTrue(o["exec"].endswith("scripts/upstream-drift-watch.py --apply"))
        self.assertTrue(os.path.exists(os.path.join(HERE, "upstream-drift-watch.py")))
        m, h = o["schedule"].split()[:2], weekly["schedule"].split()[:2]
        self.assertEqual((o["schedule"].split()[2:], int(m[1]), int(m[0]) > int(h[0])), (weekly["schedule"].split()[2:], int(h[1]), True))  # same hour and weekday, later minute


if __name__ == "__main__":
    unittest.main()
