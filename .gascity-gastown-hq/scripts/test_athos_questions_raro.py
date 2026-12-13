#!/usr/bin/env python3
"""test_athos_questions_raro.py (ga-79if9rs): the three RARO findings the gate left on ga-ow5rrme, each one red on the code of the day this was written.
1. next-action-coordinator-alert.sh: an open/in_progress list that is VALID but has no bead ('[]' with rc 0) says nothing about the label: the ledger keeps its keys and nothing alerts again when the store reads normally.
2. athos-questions.py answer: only the Mayor or a terminal answers for the Athos; a session that carries GC_SESSION_* or a name the cleanup empties ("dog/") has no readable name, so it is not a terminal.
3. athos-questions.py ask/answer: a bd update that never answered may have written: the message says it does not know, ask looks at the bead before deciding, and the same answer again resumes what the first run left.
`python3 -B -I scripts/test_athos_questions_raro.py` (3.9+). ATHOS_Q_UNDER_TEST=<copy.py> and ALERT_UNDER_TEST=<copy.sh> run it against a mutant; ALERT_BASH=<bash> runs the alert under another bash (the gate's bash guard targets 3.2.57)."""
import json, os, subprocess, sys, tempfile, unittest  # noqa: E401

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # python3 -I leaves the folder of the script out of sys.path
from test_athos_questions import CITY, OPS, WA, T, World, asked, bead, lst  # noqa: E402

PACK = os.path.normpath(os.path.join(HERE, "..", "packs", "town-deltas", "assets", "scripts"))
ALERT = os.environ.get("ALERT_UNDER_TEST") or os.path.join(PACK, "next-action-coordinator-alert.sh")


class Alert(unittest.TestCase):
    """the REAL script on two fake stores, with the fakes of its own selftest for bd/gc/notify; the fake bd serves list-open,in_progress.json of the store verbatim"""
    GOOD = [{"id": "ga-w", "labels": ["next-action:deacon"]}]

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp, self.s1, self.s2 = tmp.name, os.path.join(tmp.name, "s1"), os.path.join(tmp.name, "s2")
        os.mkdir(self.s1)
        os.mkdir(self.s2)
        self.seen, self.mail = os.path.join(self.tmp, "seen.json"), os.path.join(self.tmp, "mail.log")
        self.put(self.s1, [{"id": "ga-a", "labels": ["next-action:mayor"]}, {"id": "ga-b", "labels": ["area:infra"]}])
        self.put(self.s2, self.GOOD)
        self.run_alert()  # the 1st pass alerts the two labelled beads once each, and the ledger remembers both
        self.assertEqual((self.mails(), len(self.keys())), (2, 2))

    def put(self, store, body):
        with open(os.path.join(store, "list-open,in_progress.json"), "w") as f:
            f.write(body if isinstance(body, str) else json.dumps(body))

    def run_alert(self):
        def fake(n): return os.path.join(PACK, "tests", "next-action-coordinator-alert.fake-" + n)
        env = {"PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin", "HOME": os.environ.get("HOME", "/"), "GC_CITY_PATH": self.s1, "NEXT_ACTION_ALERT_STORES": self.s1 + " " + self.s2,
               "NEXT_ACTION_ALERT_SEEN_FILE": self.seen, "GC_PACK_STATE_DIR": os.path.join(self.tmp, "state"), "BD_BIN": fake("bd"), "GC_BIN": fake("gc"), "NOTIFY_BIN": fake("notify"),
               "MAIL_LOG": self.mail, "MAIL_BODY_LOG": os.path.join(self.tmp, "body.log"), "NOTIFY_LOG": os.path.join(self.tmp, "notify.log"), "BD_LOG": os.path.join(self.tmp, "bd.log")}
        p = subprocess.run([os.environ.get("ALERT_BASH") or "bash", ALERT], env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)

    def keys(self):
        with open(self.seen) as f:
            return sorted(json.load(f))

    def mails(self):
        with open(self.mail) as f:
            return len(f.read().splitlines())

    def storm(self, body):
        """the store answers `body` once and then reads normally again: (the ledger kept every key, nobody was alerted again)"""
        keys, mails = self.keys(), self.mails()
        self.put(self.s2, body)
        self.run_alert()
        kept = self.keys() == keys
        self.put(self.s2, self.GOOD)
        self.run_alert()
        return kept, self.mails() == mails

    def test_a_list_that_is_valid_but_has_no_bead_at_all_says_nothing_about_the_label(self):
        for body in ("[]", "{}", '{"ga-x": {"id": "ga-x", "labels": []}}'):  # valid JSON with rc 0, the last one not even a list (jq would still walk its values): not "no label anywhere", so the ledger stays and nothing storms back
            with self.subTest(body):
                self.assertEqual(self.storm(body), (True, True))

    def test_a_list_with_beads_but_none_labelled_still_ends_the_episode(self):
        self.put(self.s2, [{"id": "ga-x", "labels": ["area:infra"]}])  # ONE bead, none labelled: the label left the only labelled bead of the store
        self.run_alert()
        self.assertEqual([k for k in self.keys() if k.startswith(self.s2 + "|")], [])
        mails = self.mails()
        self.put(self.s2, self.GOOD)
        self.run_alert()
        self.assertEqual(self.mails(), mails + 1)  # the label coming back is a new episode: one alert


class Identity(T):
    def world(self):
        w = World()
        w.beads[CITY] = [asked("ga-q1", labels=["aguarda:athos", "next-action:mayor"], status="in_progress", md={"gc.session_name": "dog-remote-gaabc"})]
        return w

    def test_a_session_without_a_readable_name_is_refused_and_not_taken_for_a_terminal(self):
        for env in ({"GC_SESSION_NAME": "dog-remote-gaabc"}, {"GC_SESSION_ID": "s-1"}, {"GC_SESSION_ORIGIN": "ephemeral"}, {"GC_INSTANCE_TOKEN": "t0k"},
                    {"GC_AGENT": "dog/"}, {"GC_TEMPLATE": "gastown."}, {"GC_ALIAS": "/"}):  # the first four carry a session and no name; the last three are names the old cleanup (last segment, no "gastown.") emptied into "terminal"
            with self.subTest(env):
                w = self.world()
                self.res(w.go("answer", "ga-q1", "--opcao", "1", env=env), 2, "Nº 4")
                self.assertEqual(w.writes(), [])

    def test_the_mayor_and_a_terminal_still_answer_even_with_session_variables(self):
        for env in ({}, {"GC_SESSION_ID": ""}, {"GC_TEMPLATE": "gastown.mayor", "GC_SESSION_NAME": "a-session", "GC_SESSION_ID": "s-9"}, {"GC_AGENT": "gastown.mayor", "GC_INSTANCE_TOKEN": "t0k"}, {"GC_ALIAS": "mayor/"}):  # a session variable set but empty is an unset one
            with self.subTest(env):
                self.res(self.world().go("answer", "ga-q1", "--opcao", "1", env=env), 0)

    def test_the_help_of_answer_does_not_say_a_crew_may_answer(self):
        self.assertNotIn("crew", World().go("-h")[1])


class Lossy(World):
    """a bd update that never answers (RealIO returns None after the timeout): update-lost = it had already written, update-stuck = it had not; drop_empty = a bd that keeps no metadata key whose value is empty"""
    drop_empty = False

    def run(self, argv, timeout):
        a = list(argv)
        if "update-stuck" in self.fail and "update" in a:
            self.calls.append(a)
            return None
        r = super().run(argv, timeout)
        if self.drop_empty and "update" in a:
            for beads in self.beads.values():
                for b in beads:
                    for k in [k for k, v in b["metadata"].items() if v == ""]:
                        del b["metadata"][k]
        return None if "update-lost" in self.fail and "update" in a else r


class Unconfirmed(T):
    def answer_world(self):
        w = Lossy()
        w.beads[CITY] = [asked("ga-q1", labels=["aguarda:athos", "next-action:mayor", "lane:small"], status="in_progress", md={"gc.session_name": "dog-remote-gaabc"})]
        return w, w.beads[CITY][0]

    def test_an_answer_that_may_have_been_written_says_it_does_not_know_and_the_same_answer_again_finishes_the_job(self):
        w, b = self.answer_world()
        w.fail.add("update-lost")
        first = w.go("answer", "ga-q1", "--opcao", "1")
        self.res(first, 1, "NÃO sei se")
        self.assertNotIn("nada foi escrito", first[1])
        self.assertEqual((b["metadata"]["athos.resposta"], len(w.comments), w.nudges, len(b["labels"])), ("Liberar com canário", 0, [], 3))  # it HAD written; nothing after it ran
        w.fail.clear()
        w.t += 600
        calls = len(w.calls)
        self.res(w.go("answer", "ga-q1", "--opcao", "1"), 0, "RETOMADA")
        self.assertEqual((b["labels"], b["metadata"]["athos.resposta_em"], [n[0] for n in w.nudges], len(w.comments)), (["lane:small"], "2026-12-12T15:00:00Z", ["dog-remote-gaabc"], 1))  # the stamp of the 1st run stays
        self.assertEqual([c for c in w.calls[calls:] if "update" in c], [])  # the answer is not written a second time
        self.assertTrue("Liberar com canário" in w.comments[0][1] and "2026-12-12T15:00:00Z" in w.comments[0][1], w.comments)
        self.assertEqual(lst(w)[1]["sem_pergunta"], [])  # and the list no longer shows it as answered but still marked

    def test_a_different_answer_never_replaces_a_stored_one_even_after_an_unconfirmed_write(self):
        w, b = self.answer_world()
        w.fail.add("update-lost")
        w.go("answer", "ga-q1", "--opcao", "1")
        w.fail.clear()
        self.res(w.go("answer", "ga-q1", "--opcao", "2"), 2, "já respondida")
        self.assertEqual((b["metadata"]["athos.resposta"], len(w.comments), w.nudges, len(b["labels"])), ("Liberar com canário", 0, [], 3))

    def test_a_write_the_bd_refused_still_says_nothing_was_written_and_the_repeat_runs_whole(self):
        w, b = self.answer_world()
        w.fail.add("update")
        first = w.go("answer", "ga-q1", "--opcao", "1")
        self.res(first, 1, "FALHOU", "nada foi escrito")
        self.assertNotIn("NÃO sei", first[1])
        w.fail.clear()
        self.res(w.go("answer", "ga-q1", "--opcao", "1"), 0)
        self.assertEqual((b["metadata"]["athos.resposta"], len(w.comments), b["labels"]), ("Liberar com canário", 1, ["lane:small"]))
        self.assertNotIn("RETOMADA", w.comments[0][1])

    def test_the_same_answer_again_on_a_finished_one_adds_only_a_marked_comment_and_wakes_the_worker_again(self):
        w, b = self.answer_world()
        self.res(w.go("answer", "ga-q1", "--opcao", "1"), 0)
        md, labels, calls = dict(b["metadata"]), list(b["labels"]), len(w.calls)
        self.res(w.go("answer", "ga-q1", "--opcao", "1"), 0, "RETOMADA")
        self.assertEqual((b["metadata"], b["labels"], len(w.comments), len(w.nudges), [c for c in w.calls[calls:] if "update" in c]), (md, labels, 2, 2, []))
        self.assertIn("RETOMADA", w.comments[1][1])

    def test_ask_whose_write_got_no_reply_looks_at_the_bead_and_goes_on_when_the_question_is_there(self):
        for store, bid, drop in ((CITY, "ga-q1", False), (WA, "wa-9", False), (CITY, "ga-q1", True)):  # the look is at the store the question was asked for, not at the one bd resolves from here; and a bd that keeps no empty value must not read as "not written"
            with self.subTest((store, drop)):
                w = Lossy()
                w.drop_empty = drop
                w.beads[store] = [bead(bid, status="in_progress", assignee="dog-remote-3")]
                w.fail.add("update-lost")
                self.res(w.ask(bid, OPS, *(["--store", store] if store == WA else [])), 0, "avisado por nudge")
                self.assertEqual((sorted(w.beads[store][0]["labels"]), len(w.comments), [n[0] for n in w.nudges]), (["aguarda:athos", "next-action:mayor"], 1, ["gastown.mayor"]))

    def test_ask_whose_write_got_no_reply_and_cannot_be_checked_says_it_does_not_know_and_does_nothing_else(self):
        for name, fail, dies in (("the re-read fails", "update-lost", 2), ("the re-read shows the old metadata", "update-stuck", 0)):
            with self.subTest(name):
                w = Lossy()
                w.beads[CITY] = [bead("ga-q1", status="in_progress", assignee="dog-remote-3")]
                w.fail.add(fail)
                w.show_dies_from = dies
                got = w.ask()
                self.res(got, 1, "NÃO sei se")
                self.assertNotIn("nada foi gravado", got[1])
                self.assertEqual((w.comments, w.beads[CITY][0]["labels"], w.nudges), ([], [], []))


if __name__ == "__main__":
    unittest.main()
