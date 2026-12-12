#!/usr/bin/env python3
"""test_athos_questions.py (ga-ow5rrme): hermetic suite for athos-questions.py, the ONE list of product questions waiting for the Athos (ask / list / answer).
World = a FakeIO with a small stateful bd/gc: `bd update` really changes the fake bead, so ask -> list -> answer run end to end; a call nobody planned fails the test.
`python3 -I scripts/test_athos_questions.py` (3.9+); ATHOS_Q_UNDER_TEST=<copy.py> runs it against a mutant."""
import calendar, contextlib, importlib.util, io as _io, json, os, sys, unittest  # noqa: E401

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("athos_questions", os.environ.get("ATHOS_Q_UNDER_TEST") or os.path.join(HERE, "athos-questions.py"))
P = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(P)
NOW = calendar.timegm((2026, 12, 12, 15, 0, 0))
CITY, WA = "/g/city", "/g/wa"
OPS = [("Liberar com canário", "Ganha: 10% dos corretores já recebem; perde: 1 dia de espera pelo resultado"), ("Manter desligado", "Ganha: risco zero; perde: o funil segue em 0%")]
MAYOR, POOL = {"GC_TEMPLATE": "gastown.mayor"}, {"GC_TEMPLATE": "gastown.dog", "GC_AGENT": "dog-remote-3"}


def bead(bid, **kw):
    return dict({"id": bid, "title": "titulo " + bid, "status": "open", "priority": 2, "labels": [], "metadata": {}, "dependent_count": 0, "created_at": "2026-12-12T10:00:00Z", "assignee": ""}, **kw)


def asked(bid, when="2026-12-12T12:00:00Z", ops=OPS, **kw):
    md = {"athos.contexto": "O envio automático ao corretor passa a sair sem revisão humana.", "athos.pergunta": "Libero o envio?", "athos.pergunta_em": when,
          "athos.opcoes": json.dumps([{"opcao": o, "efeito": e} for o, e in ops], ensure_ascii=False)}
    md.update(kw.pop("md", {}))
    return bead(bid, metadata=md, **kw)


class World:
    def __init__(self):
        self.t, self.calls, self.comments, self.nudges = NOW, [], [], []
        self.rigs = {"rigs": [{"name": "hq", "path": CITY, "hq": True}, {"name": "wa", "path": WA}]}
        self.beads = {CITY: [], WA: []}
        self.bad = set()          # stores whose bd list/show cannot be read
        self.garbage = set()      # stores whose bd list answers rc 0 with something that is not JSON
        self.missing_rc = 1       # `bd show` of an unknown id: rc 1 + the error envelope on stdout (measured 12/12); some bd versions answer rc 0 with the same body
        self.fail = set()         # "update" | "comment" | "nudge" | "list-rigs" | "show": the call fails (rc 1)
        self.refuse_labels = False  # the node's shim: no `bd label` at all (rc 77)
        self.stuck = set()        # labels `bd label remove` pretends to remove (rc 0) and leaves on the bead

    def now(self): return self.t

    def find(self, store, bid):
        return next((b for b in self.beads[store or CITY] if b["id"] == bid), None)

    def run(self, argv, timeout):
        self.calls.append(list(argv))
        a = list(argv)
        if a[:3] == ["gc", "rig", "list"]: return (1, "") if "list-rigs" in self.fail else (0, json.dumps(self.rigs))
        if a[:3] == ["gc", "session", "nudge"]:
            if "nudge" in self.fail: return 1, ""
            self.nudges.append((a[3], a[4]))
            return 0, ""
        if a[0] != "bd": raise AssertionError("unplanned call %r" % (a,))
        store = None
        if a[1] == "-C": store, a = a[2], a[:1] + a[3:]
        if (store or CITY) in self.bad and a[1] in ("list", "show"): return 1, ""
        sub = a[1]
        if sub == "list":
            assert a[2:] == ["--limit", "0", "--json"], a
            return (0, "{not json") if (store or CITY) in self.garbage else (0, json.dumps(self.beads[store or CITY]))
        if sub == "show":
            if "show" in self.fail: return 1, ""
            b = self.find(store, a[2])
            if "show-failbody" in self.fail: return 1, json.dumps([b])  # a command that failed may still print a good body: it is not an answer
            return (0, json.dumps([b])) if b else (self.missing_rc, json.dumps({"error": "no issues found matching the provided IDs", "schema_version": 1}))
        if sub == "label":  # bd label add|remove <id> <label>: ONE label per call (a multi-arg remove has been silent before)
            assert len(a) == 5 and a[2] in ("add", "remove"), a
            if self.refuse_labels: return 77, "RECUSADO"
            b = self.find(store, a[3])
            if a[2] == "add" and a[4] not in b["labels"]: b["labels"].append(a[4])
            if a[2] == "remove" and a[4] not in self.stuck and a[4] in b["labels"]: b["labels"].remove(a[4])
            return 0, ""
        b = self.find(store, a[2])
        assert b is not None, a
        if sub == "update":
            if "update" in self.fail: return 1, ""
            for i in range(3, len(a), 2):
                assert a[i] == "--set-metadata", a
                k, _, v = a[i + 1].partition("=")
                b["metadata"][k] = v
            return 0, ""
        if sub == "comment":
            if "comment" in self.fail: return 1, ""
            self.comments.append((a[2], a[3]))
            return 0, ""
        raise AssertionError("unplanned bd call %r" % (a,))

    def go(self, *args, env=None):
        buf = _io.StringIO()
        e = dict({"GC_CITY_PATH": CITY}, **(MAYOR if env is None else env))
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
            rc = P.main(list(args), e, self)
        return rc, buf.getvalue()

    def ask(self, bid="ga-q1", ops=OPS, *extra, **kw):
        args = ["ask", bid, "--contexto", kw.get("contexto", "O envio automático passa a sair sem revisão humana."), "--pergunta", kw.get("pergunta", "Libero o envio?")]
        for o, e in ops: args += ["--opcao", "%s | %s" % (o, e)]
        return self.go(*(args + list(extra)), env=kw.get("env", POOL))

    def writes(self): return [c for c in self.calls if c[:1] == ["bd"] and ("update" in c or "comment" in c or "label" in c)] + [("nudge",)] * len(self.nudges)


class Validate(unittest.TestCase):
    def test_a_good_question_keeps_the_order_so_the_first_option_is_the_recommendation(self):
        ops, err = P.check_question("Contexto de uma linha sobre o impacto.", "Libero?", [{"opcao": o, "efeito": e} for o, e in OPS])
        self.assertIsNone(err)
        self.assertEqual([o["opcao"] for o in ops], ["Liberar com canário", "Manter desligado"])

    def test_every_broken_rule_is_refused_with_its_own_reason(self):
        good = [{"opcao": o, "efeito": e} for o, e in OPS]
        third = {"opcao": "Terceira", "efeito": "Ganha: x muito; perde: y bastante"}
        cases = (("sem pergunta", dict(pergunta=""), "pergunta"), ("sem ?", dict(pergunta="Libero o envio"), "?"), ("contexto em 2 linhas", dict(contexto="a\nb c d e f g h i"), "1 linha"),
                 ("contexto longo", dict(contexto="x" * 241), "contexto"), ("1 opção", dict(opcoes=good[:1]), "2 a 4"), ("5 opções", dict(opcoes=good + [third] * 3), "2 a 4"),
                 ("rótulo longo", dict(opcoes=[dict(good[0], opcao="r" * 41), good[1]]), "rótulo"), ("rótulos iguais", dict(opcoes=[good[0], dict(good[1], opcao="LIBERAR COM CANÁRIO")]), "repetid"),
                 ("sem tradeoff", dict(opcoes=[good[0], dict(good[1], efeito="Faz o que precisa ser feito agora")]), "ganha"), ("efeito vazio", dict(opcoes=[good[0], dict(good[1], efeito="")]), "efeito"),
                 ("só ganha", dict(opcoes=[good[0], dict(good[1], efeito="Ganha: risco zero e muita calma agora")]), "perde"), ("só perde", dict(opcoes=[good[0], dict(good[1], efeito="Perde: o funil segue em zero mais um dia")]), "ganha"))
        for name, over, needle in cases:
            args = dict(contexto="Contexto de uma linha sobre o impacto.", pergunta="Libero?", opcoes=good)
            args.update(over)
            ops, err = P.check_question(args["contexto"], args["pergunta"], args["opcoes"])
            self.assertIsNone(ops, name)
            self.assertIn(needle, err, name)


class Ask(unittest.TestCase):
    def setUp(self):
        self.w = World()
        self.w.beads[CITY] = [bead("ga-q1", status="in_progress", assignee="dog-remote-3")]

    def test_it_writes_the_metadata_then_the_comment_then_the_two_labels_and_leaves_the_wake_up_to_the_relay(self):
        w = self.w
        rc, out = w.ask()
        self.assertEqual(rc, 0, out)
        b = w.beads[CITY][0]
        self.assertEqual(b["metadata"]["athos.pergunta"], "Libero o envio?")
        self.assertEqual(b["metadata"]["athos.resposta"], "")
        self.assertEqual(json.loads(b["metadata"]["athos.opcoes"])[0], {"opcao": OPS[0][0], "efeito": OPS[0][1]})
        self.assertEqual(b["metadata"]["athos.pergunta_em"], "2026-12-12T15:00:00Z")
        self.assertEqual(sorted(b["labels"]), ["aguarda:athos", "next-action:mayor"])
        self.assertEqual(len(w.comments), 1)
        self.assertTrue(w.comments[0][1].startswith("Pergunta:"), w.comments)  # next-action-coordinator-alert quotes the latest comment that starts so
        self.assertIn("1) Liberar com canário (recomendada)", w.comments[0][1])
        kinds = [c[1] if c[1] != "-C" else c[3] for c in w.calls if c[0] == "bd"]
        self.assertEqual(kinds, ["show", "update", "comment", "label", "label"])
        self.assertEqual(w.nudges, [], "the relay nudges a labelled bead within 3 minutes: a second nudge would be noise")

    def test_where_the_node_refuses_labels_the_mayor_is_nudged_by_name_and_the_question_still_stands(self):
        w = self.w
        w.refuse_labels = True
        rc, out = w.ask()
        self.assertEqual(rc, 0, out)
        self.assertEqual(w.beads[CITY][0]["labels"], [])
        self.assertEqual(len(w.nudges), 1)
        self.assertEqual(w.nudges[0][0], "gastown.mayor")
        self.assertIn("ga-q1", w.nudges[0][1])
        self.assertNotIn("\n", w.nudges[0][1])  # a nudge is typed into a terminal: one line
        self.assertIn("rótulos", out)

    def test_nobody_told_is_a_failure_that_says_so_and_keeps_the_question(self):
        w = self.w
        w.refuse_labels = True
        w.fail.add("nudge")
        rc, out = w.ask()
        self.assertEqual(rc, 1)
        self.assertIn("NINGUÉM foi avisado", out)
        self.assertEqual(w.beads[CITY][0]["metadata"]["athos.pergunta"], "Libero o envio?")

    def test_a_bead_that_cannot_be_read_is_missing_or_is_closed_gets_no_write_at_all(self):
        for name, setup, needle in (("unreadable", lambda w: w.fail.add("show"), "NÃO consegui ler"), ("failed with a good body", lambda w: w.fail.add("show-failbody"), "NÃO consegui ler"),
                                    ("missing", lambda w: w.beads[CITY].clear(), "não existe"),
                                    ("closed", lambda w: w.beads[CITY][0].update(status="closed"), "fechada")):
            w = World()
            w.beads[CITY] = [bead("ga-q1")]
            setup(w)
            rc, out = w.ask()
            self.assertEqual(rc, 1, name)
            self.assertIn(needle, out, name)
            self.assertEqual(w.writes(), [], name)

    def test_a_refused_question_writes_nothing_and_says_why(self):
        rc, out = self.w.ask(ops=OPS[:1])
        self.assertEqual(rc, 2)
        self.assertIn("2 a 4", out)
        rc, out = self.w.go("ask", "ga-q1", "--contexto", "Contexto de uma linha sobre o impacto.", "--pergunta", "Libero?", "--opcao", "Sem barra nenhuma", "--opcao", OPS[1][0] + " | " + OPS[1][1], env=POOL)
        self.assertEqual(rc, 2)
        self.assertIn("«|»", out)
        self.assertEqual(self.w.calls, [])

    def test_a_comment_that_fails_is_a_warning_and_the_question_still_stands(self):
        w = self.w
        w.fail.add("comment")
        rc, out = w.ask()
        self.assertEqual(rc, 0, out)
        self.assertIn("AVISO", out)
        self.assertEqual((w.beads[CITY][0]["metadata"]["athos.pergunta"], len(w.beads[CITY][0]["labels"])), ("Libero o envio?", 2))

    def test_the_same_question_again_is_a_no_op_but_a_changed_one_replaces_it_and_clears_an_old_answer(self):
        w = self.w
        w.ask()
        n = len(w.calls)
        rc, out = w.ask()
        self.assertEqual(rc, 0)
        self.assertIn("já registrada", out)
        self.assertEqual([c[1] for c in w.calls[n:] if c[1] in ("update", "comment")], [])  # no 2nd comment; the labels are re-checked on purpose (idempotent: a retry after a failed label step must finish the job)
        w.beads[CITY][0]["metadata"]["athos.resposta"] = "Manter desligado"
        rc, out = w.ask(pergunta="Libero só para a MBE?")
        self.assertEqual(rc, 0, out)
        self.assertEqual(w.beads[CITY][0]["metadata"]["athos.pergunta"], "Libero só para a MBE?")
        self.assertEqual(w.beads[CITY][0]["metadata"]["athos.resposta"], "")

    def test_a_failed_metadata_write_stops_before_the_comment_and_the_labels(self):
        w = self.w
        w.fail.add("update")
        rc, out = w.ask()
        self.assertEqual(rc, 1)
        self.assertIn("metadata", out)
        self.assertEqual((w.comments, w.beads[CITY][0]["labels"], w.nudges), ([], [], []))

    def test_a_bead_of_another_rig_needs_its_store(self):
        w = self.w
        w.beads[WA] = [bead("wa-9")]
        for rc0 in (1, 0):  # the HQ store answers a foreign id with the error envelope, rc 1 or rc 0: missing either way, never "found" and never "unreadable"
            w.missing_rc = rc0
            rc, out = w.ask("wa-9")
            self.assertEqual((rc, w.beads[WA][0]["metadata"]), (1, {}))
            self.assertIn("não existe", out)
        w.missing_rc = 1
        rc, out = w.ask("wa-9", OPS, "--store", WA)
        self.assertEqual(rc, 0, out)
        self.assertEqual(w.beads[WA][0]["metadata"]["athos.pergunta"], "Libero o envio?")


def lst(w, *args):
    rc, out = w.go("list", "--json", *args)
    return rc, json.loads(out)


class Listing(unittest.TestCase):
    def setUp(self):
        self.w = World()

    def lst(self, *args):
        return lst(self.w, *args)

    def test_ready_questions_are_ranked_priority_then_dependents_then_age_and_closed_or_answered_ones_are_left_out(self):
        w = self.w
        w.beads[CITY] = [asked("ga-old", "2026-12-12T10:00:00Z"), asked("ga-new", "2026-12-12T14:00:00Z"), asked("ga-dep", "2026-12-12T13:00:00Z", dependent_count=3), asked("ga-p0", "2026-12-12T14:30:00Z", priority=0),
                         asked("ga-closed", status="closed"), asked("ga-done", md={"athos.resposta": "Manter desligado"}), bead("ga-plain"), asked("ga-nodate", ""), asked("ga-nopr", priority=None)]
        w.beads[WA] = [asked("wa-p1", priority=1)]
        rc, d = self.lst("--top", "9")
        self.assertEqual(rc, 0)
        self.assertEqual([x["id"] for x in d["prontas"]], ["ga-p0", "wa-p1", "ga-dep", "ga-old", "ga-new", "ga-nodate", "ga-nopr"])  # an unknown date or priority never jumps the queue
        self.assertEqual((d["total_prontas"], d["sem_pergunta"], d["nao_conferido"]), (7, [], []))
        self.assertEqual(w.writes(), [], "list only reads")

    def test_top_defaults_to_the_four_a_single_askuserquestion_takes_and_never_cuts_the_defects(self):
        w = self.w
        w.beads[CITY] = [asked("ga-q%d" % i, priority=i) for i in range(6)] + [bead("ga-w1", labels=["aguarda:athos"])]
        rc, d = self.lst()
        self.assertEqual(([x["id"] for x in d["prontas"]], d["total_prontas"], len(d["sem_pergunta"])), (["ga-q0", "ga-q1", "ga-q2", "ga-q3"], 6, 1))
        self.assertEqual([x["id"] for x in self.lst("--top", "1")[1]["prontas"]], ["ga-q0"])
        self.assertEqual(len(self.lst("--top", "1")[1]["sem_pergunta"]), 1)

    def test_the_json_carries_the_askuserquestion_payload_with_the_recommendation_first(self):
        self.w.beads[CITY] = [asked("ga-longidentifier99")]
        a = self.lst()[1]["prontas"][0]["ask"]
        self.assertEqual(a["multiSelect"], False)
        self.assertLessEqual(len(a["header"]), 12)
        self.assertTrue("Libero o envio?" in a["question"] and "sem revisão humana" in a["question"], a["question"])
        self.assertEqual([o["label"] for o in a["options"]], ["Liberar com canário (Recomendada)", "Manter desligado"])
        self.assertEqual(a["options"][1]["description"], OPS[1][1])

    def test_waiting_beads_without_a_ready_question_are_defects_and_never_questions(self):
        w = self.w
        w.beads[CITY] = [bead("ga-w1", labels=["aguarda:athos"]), bead("ga-w2", labels=["next-action:mayor"]), bead("ga-w3", labels=["next-action:athos-decide"]), bead("ga-w4", labels=["story:needs-approval"]),
                         bead("ga-w5", labels=["blocked-reason:decision"]), bead("ga-w6", labels=["exec:manual"]), bead("ga-w7", labels=["exec:manual"], assignee="batista-wa"), bead("ga-plain", labels=["lane:small"]),
                         asked("ga-badjson", md={"athos.opcoes": "{not json"}), asked("ga-one", ops=OPS[:1]), bead("ga-lonely", metadata={"athos.pergunta": "Libero?"}),
                         asked("ga-ok", labels=["aguarda:athos", "next-action:mayor"]), asked("ga-done", labels=["aguarda:athos"], md={"athos.resposta": "Manter desligado"})]
        rc, d = self.lst()
        self.assertEqual([x["id"] for x in d["prontas"]], ["ga-ok"])
        why = {x["id"]: x["motivo"] for x in d["sem_pergunta"]}
        self.assertEqual(sorted(why), ["ga-badjson", "ga-done", "ga-lonely", "ga-one", "ga-w1", "ga-w2", "ga-w3", "ga-w4", "ga-w5", "ga-w6"])
        for bid, needle in (("ga-badjson", "athos.opcoes"), ("ga-lonely", "athos.opcoes"), ("ga-one", "2 a 4"), ("ga-done", "respondida"), ("ga-w3", "sem pergunta pronta")):
            self.assertIn(needle, why[bid], bid)
        self.assertEqual([x["rotulos"] for x in d["sem_pergunta"] if x["id"] == "ga-w3"], [["next-action:athos-decide"]])

    def test_a_store_that_cannot_be_read_is_said_aloud_and_never_reads_as_no_questions(self):
        for name, setup in (("bd fails", lambda w: w.bad.add(WA)), ("garbage", lambda w: w.garbage.add(WA)), ("an item without id", lambda w: w.beads.update({WA: [{"title": "x"}]}))):
            w = World()
            w.beads[CITY] = [asked("ga-q1")]
            setup(w)
            rc, out = w.go("list")
            self.assertEqual(rc, 1, name)
            self.assertTrue("NÃO CONFERI" in out and "wa" in out and "ga-q1" in out, name)
            self.assertEqual(json.loads(w.go("list", "--json")[1])["nao_conferido"], ["wa"], name)
        w = World()
        w.beads[CITY] = [asked("ga-q1")]
        w.fail.add("list-rigs")  # the rig list unread: only the HQ store is known, and it is said
        rc, d = lst(w)
        self.assertEqual((rc, d["nao_conferido"], [x["id"] for x in d["prontas"]]), (1, ["rigs"], ["ga-q1"]))

    def test_nothing_to_ask_is_said_only_when_every_store_was_read(self):
        w = self.w
        rc, out = w.go("list")
        self.assertEqual(rc, 0)
        self.assertIn("Nenhuma pergunta de produto pronta", out)
        w.bad.add(WA)
        rc, out = w.go("list")
        self.assertEqual(rc, 1)
        self.assertNotIn("Nenhuma pergunta de produto pronta", out)
        self.assertIn("NÃO CONFERI", out)

    def test_the_human_view_shows_the_ranking_inputs_the_options_and_the_defects_apart(self):
        w = self.w
        w.beads[CITY] = [asked("ga-p0", priority=0, dependent_count=3), bead("ga-w1", labels=["next-action:mayor"], title="alarme técnico sem pergunta")]
        rc, out = w.go("list")
        self.assertEqual(rc, 0)
        for needle in ("PERGUNTAS DE PRODUTO PRONTAS: 1", "ga-p0", "P0", "destrava 3", "há 3h", "loja hq", "1) Liberar com canário (recomendada)", "2) Manter desligado", "SEM PERGUNTA PRONTA", "ga-w1", "next-action:mayor", "alarme técnico"):
            self.assertIn(needle, out)
        self.assertLess(out.index("PERGUNTAS DE PRODUTO PRONTAS"), out.index("SEM PERGUNTA PRONTA"))


if __name__ == "__main__":
    unittest.main()
