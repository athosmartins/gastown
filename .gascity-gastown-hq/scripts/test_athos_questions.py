#!/usr/bin/env python3
"""test_athos_questions.py (ga-ow5rrme): hermetic suite for athos-questions.py, the ONE list of product questions waiting for the Athos (ask / list / answer).
World = a FakeIO with a small stateful bd/gc: `bd update` really changes the fake bead, so ask -> list -> answer run end to end; a call nobody planned fails the test.
`python3 -I scripts/test_athos_questions.py` (3.9+); ATHOS_Q_UNDER_TEST=<copy.py> runs it against a mutant."""
import calendar, contextlib, importlib.util, io as _io, json, os, pathlib, sys, unittest  # noqa: E401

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
        self.t, self.calls, self.comments, self.nudges, self.fail = NOW, [], [], [], set()  # fail: "update" | "comment" | "nudge" | "list-rigs" | "show" | "show-failbody": that call fails (rc 1); show-failbody still prints a good body
        self.rigs = {"rigs": [{"name": "hq", "path": CITY, "hq": True}, {"name": "wa", "path": WA}]}
        self.beads = {CITY: [], WA: []}
        self.bad, self.garbage, self.stuck = set(), set(), set()  # stores whose bd list/show fails | whose list answers rc 0 with non-JSON | labels `bd label remove` pretends to remove (rc 0) and leaves on the bead
        self.shows, self.show_dies_from, self.refuse_labels = 0, 0, False  # `bd show` fails from its Nth call on (the re-read that checks a write) | the node's shim has no `bd label` (rc 77)
        self.missing_rc = 1  # `bd show` of an unknown id: rc 1 + the error envelope on stdout (measured 12/12); some bd versions answer rc 0 with the same body

    def now(self): return self.t

    def find(self, store, bid):
        return next((b for b in self.beads[store or CITY] if b["id"] == bid), None)

    def run(self, argv, timeout):
        a = list(argv)
        self.calls.append(a)
        if a[:3] == ["gc", "rig", "list"]: return (1, "") if "list-rigs" in self.fail else (0, json.dumps(self.rigs))
        if a[:3] == ["gc", "session", "nudge"]:
            if "nudge" in self.fail: return 1, ""
            self.nudges.append((a[3], a[4]))
            return 0, ""
        assert a[0] == "bd", a
        store = None
        if a[1] == "-C": store, a = a[2], a[:1] + a[3:]
        sub, s = a[1], store or CITY
        if s in self.bad and sub in ("list", "show"): return 1, ""
        if sub == "list":
            assert a[2:] == ["--limit", "0", "--json"], a
            return (0, "{not json") if s in self.garbage else (0, json.dumps(self.beads[s]))
        if sub == "show":
            self.shows += 1
            b = self.find(store, a[2])
            if "show" in self.fail or (self.show_dies_from and self.shows >= self.show_dies_from): return 1, ""
            if "show-failbody" in self.fail: return 1, json.dumps([b])  # a command that failed may still print a good body: it is not an answer
            return (0, json.dumps([b])) if b else (self.missing_rc, json.dumps({"error": "no issues found matching the provided IDs", "schema_version": 1}))
        if sub == "label":  # bd label add|remove <id> <label>: ONE label per call (a multi-arg remove has been silent before)
            assert len(a) == 5 and a[2] in ("add", "remove"), a
            b = self.find(store, a[3])
            if self.refuse_labels: return 77, "RECUSADO"
            if a[2] == "add" and a[4] not in b["labels"]: b["labels"].append(a[4])
            if a[2] == "remove" and a[4] not in self.stuck and a[4] in b["labels"]: b["labels"].remove(a[4])
            return 0, ""
        b = self.find(store, a[2])
        assert b is not None and sub in ("update", "comment"), a
        if sub in self.fail: return 1, ""
        if sub == "comment": self.comments.append((a[2], a[3]))
        else:
            assert a[3::2] == ["--set-metadata"] * len(a[3::2]), a
            b["metadata"].update(x.partition("=")[::2] for x in a[4::2])
        return 0, ""

    def go(self, *args, env=None):
        buf = _io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
            rc = P.main(list(args), dict({"GC_CITY_PATH": CITY}, **(MAYOR if env is None else env)), self)
        return rc, buf.getvalue()

    def ask(self, bid="ga-q1", ops=OPS, *extra, **kw):
        args = ["ask", bid, "--contexto", "O envio automático passa a sair sem revisão humana.", "--pergunta", kw.get("pergunta", "Libero o envio?")]
        for o, e in ops: args += ["--opcao", "%s | %s" % (o, e)]
        return self.go(*(args + list(extra)), env=POOL)

    def writes(self): return [c for c in self.calls if c[:1] == ["bd"] and ("update" in c or "comment" in c or "label" in c)] + [("nudge",)] * len(self.nudges)


def lst(w, *args):
    rc, out = w.go("list", "--json", *args)
    return rc, json.loads(out)


class T(unittest.TestCase):
    def res(self, got, rc, *needles, msg=""):
        """got = (rc, output) of a command: the exit code and every needle in the output"""
        self.assertEqual(got[0], rc, "%s %s" % (msg, got[1]))
        for n in needles: self.assertIn(n, got[1], msg)


class Validate(T):
    def test_every_broken_rule_is_refused_with_its_own_reason(self):
        good = [{"opcao": o, "efeito": e} for o, e in OPS]
        third = {"opcao": "Terceira", "efeito": "Ganha: x muito; perde: y bastante"}
        cases = (("sem pergunta", dict(pergunta=""), "pergunta"), ("sem ?", dict(pergunta="Libero o envio"), "?"), ("contexto em 2 linhas", dict(contexto="a\nb c d e f g h i"), "1 linha"),
                 ("contexto com marca bidi", dict(contexto="Contexto de uma linha" + chr(0x202e) + " sobre o impacto."), "1 linha"), ("contexto com C1 (NEL)", dict(contexto="Contexto de uma linha" + chr(0x85) + " sobre o impacto."), "1 linha"),
                 ("contexto longo", dict(contexto="x" * 241), "contexto"), ("1 opção", dict(opcoes=good[:1]), "2 a 4"), ("5 opções", dict(opcoes=good + [third] * 3), "2 a 4"),
                 ("rótulo longo", dict(opcoes=[dict(good[0], opcao="r" * 41), good[1]]), "rótulo"), ("rótulos iguais", dict(opcoes=[good[0], dict(good[1], opcao="LIBERAR COM CANÁRIO")]), "repetid"),
                 ("sem tradeoff", dict(opcoes=[good[0], dict(good[1], efeito="Faz o que precisa ser feito agora")]), "ganha"), ("efeito vazio", dict(opcoes=[good[0], dict(good[1], efeito="")]), "efeito"),
                 ("só ganha", dict(opcoes=[good[0], dict(good[1], efeito="Ganha: risco zero e muita calma agora")]), "perde"), ("só perde", dict(opcoes=[good[0], dict(good[1], efeito="Perde: o funil segue em zero mais um dia")]), "ganha"))
        for name, over, needle in cases:
            ops, err = P.check_question(**dict(dict(contexto="Contexto de uma linha sobre o impacto.", pergunta="Libero?", opcoes=good), **over))
            self.assertTrue(ops is None and needle in err, (name, err))


    def test_a_warning_line_before_the_json_is_skipped_even_when_it_starts_with_a_bracket(self):
        for txt in ('[WARN] dolt is slow\n[{"id": 1}]', 'Warning: {x}\n[{"id": 1}]', 'WARN slow\n[{"id": 1}]\n1 issue', 'note: {"a": 1} here\n[{"id": 1}]'):
            self.assertEqual(P.first_json(txt), [{"id": 1}], txt)
        self.assertIsNone(P.first_json("[WARN] only a warning"))

    def test_the_source_carries_no_literal_bidi_or_separator_character(self):  # the CTRL class is written as escapes: a literal copy is invisible in a diff (and U+202A-E / U+2066-9 are the "Trojan Source" set)
        src = pathlib.Path(P.__file__).read_text(encoding="utf-8")
        self.assertEqual([hex(ord(c)) for c in src if ord(c) in (0x2028, 0x2029, 0x200e, 0x200f, 0x61c) or 0x202a <= ord(c) <= 0x202e or 0x2066 <= ord(c) <= 0x2069], [])


class Ask(T):
    def setUp(self):
        self.w = World()
        self.w.beads[CITY] = [bead("ga-q1", status="in_progress", assignee="dog-remote-3")]
        self.b = self.w.beads[CITY][0]

    def test_it_writes_the_metadata_then_the_comment_then_the_two_labels_and_wakes_the_mayor_at_once(self):
        w, md = self.w, self.b["metadata"]
        self.res(w.ask(), 0, "avisado por nudge")
        self.assertEqual((md["athos.pergunta"], md["athos.resposta"], md["athos.pergunta_em"], sorted(self.b["labels"]), len(w.comments), [(n[0], "ga-q1" in n[1]) for n in w.nudges]),
                         ("Libero o envio?", "", "2026-12-12T15:00:00Z", ["aguarda:athos", "next-action:mayor"], 1, [("gastown.mayor", True)]))  # at once: the relay that repeats it from the labels is not proven live
        self.assertEqual(json.loads(md["athos.opcoes"])[0], {"opcao": OPS[0][0], "efeito": OPS[0][1]})
        c = w.comments[0][1]
        self.assertTrue(c.startswith("Pergunta:") and "1) Liberar com canário (recomendada)" in c, c)  # next-action-coordinator-alert quotes the latest comment that starts so
        self.assertEqual([x[1] if x[1] != "-C" else x[3] for x in w.calls if x[0] == "bd"], ["show", "update", "comment", "label", "label"])

    def test_where_the_node_refuses_labels_the_mayor_is_nudged_by_name_and_the_question_still_stands(self):
        w = self.w
        w.refuse_labels = True
        self.res(w.ask(), 0, "rótulos")
        self.assertEqual((self.b["labels"], len(w.nudges), w.nudges[0][0], "ga-q1" in w.nudges[0][1], "\n" in w.nudges[0][1]), ([], 1, "gastown.mayor", True, False))  # a nudge is typed into a terminal: one line

    def test_a_failure_to_tell_anyone_is_a_failure_but_a_failed_nudge_with_labels_or_a_failed_comment_is_only_a_warning(self):
        self.w.refuse_labels = True
        self.w.fail.add("nudge")
        self.res(self.w.ask(), 1, "NINGUÉM foi avisado")
        self.assertEqual(self.b["metadata"]["athos.pergunta"], "Libero o envio?")  # the question stands
        self.setUp()
        self.w.fail.add("nudge")
        self.res(self.w.ask(), 0, "NÃO avisado")  # the labels went: the relay can still tell the Mayor
        self.setUp()
        self.w.fail.add("comment")
        self.res(self.w.ask(), 0, "AVISO")
        self.assertEqual((self.b["metadata"]["athos.pergunta"], len(self.b["labels"])), ("Libero o envio?", 2))

    def test_a_bead_that_cannot_be_read_is_missing_or_is_closed_gets_no_write_at_all(self):
        for name, setup, needle in (("unreadable", lambda w: w.fail.add("show"), "NÃO consegui ler"), ("failed with a good body", lambda w: w.fail.add("show-failbody"), "NÃO consegui ler"),
                                    ("missing", lambda w: w.beads[CITY].clear(), "não existe"), ("closed", lambda w: w.beads[CITY][0].update(status="closed"), "fechada")):
            w = World()
            w.beads[CITY] = [bead("ga-q1")]
            setup(w)
            self.res(w.ask(), 1, needle, msg=name)
            self.assertEqual(w.writes(), [], name)

    def test_a_refused_question_writes_nothing_and_says_why(self):
        self.res(self.w.ask(ops=OPS[:1]), 2, "2 a 4")
        self.res(self.w.go("ask", "ga-q1", "--contexto", "Contexto de uma linha sobre o impacto.", "--pergunta", "Libero?", "--opcao", "Sem barra nenhuma", "--opcao", OPS[1][0] + " | " + OPS[1][1], env=POOL), 2, "«|»")
        self.assertEqual(self.w.calls, [])

    def test_the_same_question_again_is_a_no_op_but_a_changed_one_replaces_it_and_clears_an_old_answer(self):
        w, md = self.w, self.b["metadata"]
        w.ask()
        n = len(w.calls)
        self.res(w.ask(), 0, "já registrada", "sem novo nudge")
        self.assertEqual(([x[1] for x in w.calls[n:] if x[1] in ("update", "comment")], len(w.nudges)), ([], 1))  # no 2nd comment and no 2nd nudge; the labels are re-checked on purpose (a retry after a failed label step must finish the job)
        w.refuse_labels = True
        self.res(w.ask(), 0, "já registrada", "avisado por nudge")  # same question, but the labels cannot go: the nudge is the only way to tell
        self.assertEqual(len(w.nudges), 2)
        w.refuse_labels = False
        md["athos.resposta"] = "Manter desligado"
        self.res(w.ask(pergunta="Libero só para a MBE?"), 0)
        self.assertEqual((md["athos.pergunta"], md["athos.resposta"]), ("Libero só para a MBE?", ""))

    def test_a_failed_metadata_write_stops_before_the_comment_and_the_labels(self):
        self.w.fail.add("update")
        self.res(self.w.ask(), 1, "metadata")
        self.assertEqual((self.w.comments, self.b["labels"], self.w.nudges), ([], [], []))

    def test_a_bead_of_another_rig_needs_its_store(self):
        w = self.w
        w.beads[WA] = [bead("wa-9")]
        for rc0 in (1, 0):  # the HQ store answers a foreign id with the error envelope, rc 1 or rc 0: missing either way, never "found" and never "unreadable"
            w.missing_rc = rc0
            self.res(w.ask("wa-9"), 1, "não existe")
            self.assertEqual(w.beads[WA][0]["metadata"], {})
        w.missing_rc = 1
        self.res(w.ask("wa-9", OPS, "--store", WA), 0)
        self.assertEqual(w.beads[WA][0]["metadata"]["athos.pergunta"], "Libero o envio?")


class Listing(T):
    def setUp(self):
        self.w = World()

    def lst(self, *args): return lst(self.w, *args)

    def test_ready_questions_are_ranked_priority_then_dependents_then_age_and_closed_or_answered_ones_are_left_out(self):
        w = self.w
        w.beads[CITY] = [asked("ga-old", "2026-12-12T10:00:00Z"), asked("ga-new", "2026-12-12T14:00:00Z"), asked("ga-dep", "2026-12-12T13:00:00Z", dependent_count=3), asked("ga-p0", "2026-12-12T14:30:00Z", priority=0),
                         asked("ga-closed", status="closed"), asked("ga-done", md={"athos.resposta": "Manter desligado"}), bead("ga-plain"), asked("ga-nodate", ""), asked("ga-nopr", priority=None)]
        w.beads[WA] = [asked("wa-p1", priority=1)]
        rc, d = self.lst("--top", "9")
        self.assertEqual((rc, [x["id"] for x in d["prontas"]], d["total_prontas"], d["sem_pergunta"], d["nao_conferido"], w.writes()),
                         (0, ["ga-p0", "wa-p1", "ga-dep", "ga-old", "ga-new", "ga-nodate", "ga-nopr"], 7, [], [], []))  # an unknown date or priority never jumps the queue; list only reads

    def test_top_defaults_to_the_four_a_single_askuserquestion_takes_and_never_cuts_the_defects(self):
        self.w.beads[CITY] = [asked("ga-q%d" % i, priority=i) for i in range(6)] + [bead("ga-w1", labels=["aguarda:athos"])]
        d = self.lst()[1]
        self.assertEqual(([x["id"] for x in d["prontas"]], d["total_prontas"], len(d["sem_pergunta"])), (["ga-q0", "ga-q1", "ga-q2", "ga-q3"], 6, 1))
        d = self.lst("--top", "1")[1]
        self.assertEqual(([x["id"] for x in d["prontas"]], len(d["sem_pergunta"])), (["ga-q0"], 1))

    def test_the_json_carries_the_askuserquestion_payload_with_the_recommendation_first(self):
        self.w.beads[CITY] = [asked("ga-longidentifier99")]
        a = self.lst()[1]["prontas"][0]["ask"]
        self.assertEqual((a["multiSelect"], len(a["header"]) <= 12, [o["label"] for o in a["options"]], a["options"][1]["description"]), (False, True, ["Liberar com canário (Recomendada)", "Manter desligado"], OPS[1][1]))
        self.assertTrue("Libero o envio?" in a["question"] and "sem revisão humana" in a["question"], a["question"])

    def test_waiting_beads_without_a_ready_question_are_defects_and_never_questions(self):
        self.w.beads[CITY] = [bead("ga-w1", labels=["aguarda:athos"]), bead("ga-w2", labels=["next-action:mayor"]), bead("ga-w3", labels=["next-action:athos-decide"]), bead("ga-w4", labels=["story:needs-approval"]),
                              bead("ga-w5", labels=["blocked-reason:decision"]), bead("ga-w6", labels=["exec:manual"]), bead("ga-w7", labels=["exec:manual"], assignee="batista-wa"), bead("ga-plain", labels=["lane:small"]),
                              asked("ga-badjson", md={"athos.opcoes": "{not json"}), asked("ga-deep", md={"athos.opcoes": "[" * 20000}), asked("ga-one", ops=OPS[:1]), bead("ga-lonely", metadata={"athos.pergunta": "Libero?"}),
                              asked("ga-ok", labels=["aguarda:athos", "next-action:mayor"]), asked("ga-done", labels=["aguarda:athos"], md={"athos.resposta": "Manter desligado"})]
        d = self.lst()[1]
        why = {x["id"]: x["motivo"] for x in d["sem_pergunta"]}
        self.assertEqual(([x["id"] for x in d["prontas"]], sorted(why)), (["ga-ok"], ["ga-badjson", "ga-deep", "ga-done", "ga-lonely", "ga-one", "ga-w1", "ga-w2", "ga-w3", "ga-w4", "ga-w5", "ga-w6"]))  # ga-deep: nesting deeper than the JSON parser takes is ONE defect, not a crash of the list
        for bid, needle in (("ga-badjson", "athos.opcoes"), ("ga-deep", "ilegível"), ("ga-lonely", "athos.opcoes"), ("ga-one", "2 a 4"), ("ga-done", "respondida"), ("ga-w3", "sem pergunta pronta")):
            self.assertIn(needle, why[bid], bid)
        self.assertEqual([x["rotulos"] for x in d["sem_pergunta"] if x["id"] == "ga-w3"], [["next-action:athos-decide"]])

    def test_a_store_that_cannot_be_read_is_said_aloud_and_never_reads_as_no_questions(self):
        for name, setup in (("bd fails", lambda w: w.bad.add(WA)), ("garbage", lambda w: w.garbage.add(WA)), ("an item without id", lambda w: w.beads.update({WA: [{"title": "x"}]}))):
            w = World()
            w.beads[CITY] = [asked("ga-q1")]
            setup(w)
            self.res(w.go("list"), 1, "NÃO CONFERI", "wa", "ga-q1", msg=name)
            self.assertEqual(json.loads(w.go("list", "--json")[1])["nao_conferido"], ["wa"], name)
        w = World()
        w.beads[CITY] = [asked("ga-q1")]
        w.fail.add("list-rigs")  # the rig list unread: only the HQ store is known, and it is said
        rc, d = lst(w)
        self.assertEqual((rc, d["nao_conferido"], [x["id"] for x in d["prontas"]]), (1, ["rigs"], ["ga-q1"]))

    def test_nothing_to_ask_is_said_only_when_every_store_was_read(self):
        self.res(self.w.go("list"), 0, "Nenhuma pergunta de produto pronta")
        self.w.bad.add(WA)
        got = self.w.go("list")
        self.res(got, 1, "NÃO CONFERI")
        self.assertNotIn("Nenhuma pergunta de produto pronta", got[1])

    def test_the_human_view_shows_the_ranking_inputs_the_options_and_the_defects_apart(self):
        self.w.beads[CITY] = [asked("ga-p0", priority=0, dependent_count=3), bead("ga-w1", labels=["next-action:mayor"], title="alarme técnico sem pergunta")]
        got = self.w.go("list")
        self.res(got, 0, "PERGUNTAS DE PRODUTO PRONTAS: 1", "ga-p0", "P0", "destrava 3", "há 3h", "loja hq", "visto 2026-12-12T12:00:00Z", "1) Liberar com canário (recomendada)", "2) Manter desligado", "SEM PERGUNTA PRONTA", "ga-w1", "next-action:mayor", "alarme técnico")
        self.assertLess(got[1].index("PERGUNTAS DE PRODUTO PRONTAS"), got[1].index("SEM PERGUNTA PRONTA"))


class Answer(T):
    def setUp(self):
        self.w = World()
        self.w.beads[CITY] = [asked("ga-q1", labels=["aguarda:athos", "next-action:mayor", "lane:small"], status="in_progress", md={"gc.session_name": "dog-remote-gaabc"})]
        self.b = self.w.beads[CITY][0]

    def ans(self, *args, **kw): return self.w.go("answer", "ga-q1", *args, **kw)

    def test_a_numbered_answer_is_written_verbatim_with_the_date_the_labels_leave_one_per_call_and_the_worker_is_woken(self):
        w, md = self.w, self.b["metadata"]
        self.res(self.ans("--opcao", "2"), 0)
        self.assertEqual((md["athos.resposta"], md["athos.resposta_em"], self.b["labels"], len([c for c in w.calls if "remove" in c])), ("Manter desligado", "2026-12-12T15:00:00Z", ["lane:small"], 2))
        self.assertTrue(all(x in w.comments[-1][1] for x in ("Resposta do Athos", "2026-12-12T15:00:00Z", "opção 2", "Manter desligado", "Libero o envio?", OPS[1][1])), w.comments)
        self.assertEqual([(n[0], "Manter desligado" in n[1] and "ga-q1" in n[1]) for n in w.nudges], [("dog-remote-gaabc", True)])
        d = lst(w)[1]
        self.assertEqual((d["total_prontas"], d["sem_pergunta"]), (0, []))  # answer and list agree: it left the list and nothing is left half done

    def test_the_option_can_be_named_by_its_label_with_or_without_the_recommended_mark_or_be_free_text(self):
        for arg, want in ((["--opcao", "liberar com canário (Recomendada)"], "Liberar com canário"), (["--opcao", "Manter desligado"], "Manter desligado"), (["--texto", "Libero só para a MBE, com revisão"], "Libero só para a MBE, com revisão")):
            self.setUp()
            self.res(self.ans(*arg), 0, msg=str(arg))
            self.assertEqual(self.b["metadata"]["athos.resposta"], want, arg)
        self.assertIn("texto livre", self.w.comments[-1][1])
        w = World()
        w.beads[CITY] = [asked("ga-n", ops=[("2", "Ganha: a mesma coisa; perde: nada em especial"), ("Outra", "Ganha: algo diferente; perde: algo mais")])]
        self.res(w.go("answer", "ga-n", "--opcao", "2"), 0)
        self.assertEqual(w.beads[CITY][0]["metadata"]["athos.resposta"], "2")  # an exact label wins over the position: the Athos's answer is a label

    def test_a_question_replaced_after_the_mayor_saw_it_is_refused_when_he_names_the_stamp_he_saw(self):
        seen = self.b["metadata"]["athos.pergunta_em"]
        self.res(self.ans("--opcao", "1", "--visto", "2026-12-12T09:00:00Z"), 2, "MUDOU", seen)  # the message names the current stamp
        self.assertEqual(self.w.writes(), [])
        self.res(self.ans("--opcao", "1", "--visto", seen), 0)

    def test_an_option_that_does_not_exist_or_a_bead_without_an_open_question_or_an_answered_one_writes_nothing(self):
        for arg in ("3", "0", "xpto", "²"):  # "²" is a digit that int() refuses: a clean refusal, not a crash
            self.res(self.ans("--opcao", arg), 2, "1) Liberar com canário", "2) Manter desligado", msg=arg)
        self.res(self.ans("--texto", "   "), 2)
        self.assertEqual(self.w.writes(), [])
        w = World()
        w.beads[CITY] = [bead("ga-old", labels=["aguarda:athos"])]
        self.res(w.go("answer", "ga-old", "--opcao", "1"), 2, "--texto")
        self.assertEqual(w.writes(), [])
        self.res(w.go("answer", "ga-old", "--texto", "Segue como está"), 0)  # the old flow (a labelled bead and a comment): free text still records the answer
        self.assertEqual(w.beads[CITY][0]["labels"], [])
        w = World()
        w.beads[CITY] = [asked("ga-q1", md={"athos.resposta": "Manter desligado"})]
        self.res(w.go("answer", "ga-q1", "--texto", "outra coisa"), 2, "já respondida")
        self.assertEqual((w.writes(), w.beads[CITY][0]["metadata"]["athos.resposta"]), ([], "Manter desligado"))

    def test_only_the_mayor_or_a_terminal_can_answer_for_the_athos_and_any_other_identity_is_refused_even_a_role_nobody_listed(self):
        for env in (POOL, {"GC_TEMPLATE": "wa-worker"}, {"GC_AGENT": "dog-remote-1"}, {"GC_ALIAS": "ps-worker-3"}, {"GC_TEMPLATE": "whatsapp_automation/claude-headless"}, {"GC_TEMPLATE": "auto-refiner"}, {"GC_TEMPLATE": "gastown.deacon"},
                    {"GC_TEMPLATE": "sling-worker"}, {"GC_TEMPLATE": "oracle-wa"}):  # an allow-list: under doubt the inert state stays (rule Nº 4), a role that is not in any list included
            self.setUp()
            self.res(self.ans("--opcao", "1", env=env), 2, "Nº 4", msg=str(env))
            self.assertEqual(self.w.writes(), [], env)
        for env in ({}, MAYOR, {"GC_TEMPLATE": "mayor"}, {"GC_TEMPLATE": "gastown/mayor"}, {"GC_TEMPLATE": "gastown.mayor", "GC_AGENT": "dog-remote-1"}):  # the template decides: an incoherent identity follows it
            self.setUp()
            self.res(self.ans("--opcao", "1", env=env), 0, msg=str(env))

    def test_an_answer_lifts_the_labels_of_the_wait_and_leaves_the_other_states_for_the_list_to_show(self):
        w = World()
        w.beads[CITY] = [bead("ga-old", labels=["next-action:athos-decide", "blocked-reason:decision", "story:needs-approval", "exec:manual", "aguarda:athos"])]
        self.res(w.go("answer", "ga-old", "--texto", "Segue como está"), 0)
        self.assertEqual(w.beads[CITY][0]["labels"], ["story:needs-approval", "exec:manual"])  # approving a story is another state machine: the Mayor still applies it
        self.assertEqual([x["id"] for x in lst(w)[1]["sem_pergunta"]], ["ga-old"])

    def test_a_label_that_will_not_leave_is_a_failure_that_names_it_and_the_list_then_shows_the_bead_as_a_defect(self):
        self.w.stuck.add("aguarda:athos")
        self.res(self.ans("--opcao", "1"), 1, "aguarda:athos", "NÃO")
        self.assertIn("aplique a resposta", {x["id"]: x["motivo"] for x in lst(self.w)[1]["sem_pergunta"]}["ga-q1"])  # it does not claim the answer failed: it says what is left to do

    def test_a_failed_metadata_write_leaves_nothing_to_repeat_a_failed_proof_comment_is_a_failure_after_the_rest_is_done_and_a_re_read_that_fails_is_not_a_success(self):
        for step, comments, labels, written in (("update", 0, ["aguarda:athos", "next-action:mayor", "lane:small"], False), ("comment", 0, ["lane:small"], True)):  # metadata first: a retry after a failed update cannot duplicate the proof comment
            self.setUp()
            self.w.fail.add(step)
            self.res(self.ans("--opcao", "1"), 1, "FALHOU", msg=step)
            self.assertEqual((len(self.w.comments), self.b["labels"], self.b["metadata"].get("athos.resposta") == "Liberar com canário"), (comments, labels, written), step)
        self.setUp()
        self.w.show_dies_from = 2
        self.res(self.ans("--opcao", "1"), 1, "NÃO consegui reler")
        self.assertEqual(self.b["metadata"]["athos.resposta"], "Liberar com canário")

    def test_the_worker_that_cannot_be_woken_is_said_aloud_but_the_answer_stands(self):
        self.w.fail.add("nudge")
        self.res(self.ans("--opcao", "1"), 0, "NÃO foi acordado")
        self.assertEqual(self.b["metadata"]["athos.resposta"], "Liberar com canário")
        w = World()
        w.beads[CITY] = [asked("ga-q1", labels=["aguarda:athos"])]  # no session recorded on the bead
        self.res(w.go("answer", "ga-q1", "--opcao", "1"), 0, "sem sessão")
        self.assertEqual(w.nudges, [])

    def test_the_bead_is_found_in_any_store_and_a_store_that_cannot_be_read_is_not_a_no(self):
        w = World()
        w.beads[WA] = [asked("wa-9", labels=["aguarda:athos"])]
        self.res(w.go("answer", "wa-9", "--opcao", "1"), 0)
        self.assertEqual(w.beads[WA][0]["metadata"]["athos.resposta"], "Liberar com canário")
        w = World()
        w.bad.add(WA)
        self.res(w.go("answer", "wa-9", "--opcao", "1"), 1, "NÃO consegui ler: wa")
        self.assertEqual(w.writes(), [])
        self.res(World().go("answer", "ga-none", "--opcao", "1"), 1, "não existe em nenhuma loja")
        w = World()
        w.beads[WA] = [asked("wa-9")]
        w.fail.add("list-rigs")  # the rig list unread: the bead may live in a rig nobody can name, and it is said
        self.res(w.go("answer", "wa-9", "--opcao", "1"), 1, "NÃO consegui ler: rigs")
        self.assertEqual(w.writes(), [])


if __name__ == "__main__":
    unittest.main()
