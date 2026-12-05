#!/usr/bin/env python3
"""Casos de borda de rc-reconnect.py (ga-sl1osnn), em processo: tmux e notify falsos, um teste por estado. O aceite da bead (travado) está em test_rc_reconnect.py, de onde vêm os panes.
Rodar: python3 -I scripts/test_rc_reconnect_edges.py"""
import contextlib
import fcntl
import importlib.util
import io
import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name, fname):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, fname))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


rcr, fx = load("rcr", "rc-reconnect.py"), load("fx", "test_rc_reconnect.py")
CREW, MAYOR, DOWN, box, TYPED = fx.CREW, fx.MAYOR, fx.DOWN, fx.box, fx.TYPED
ACTIVE_LINE = "  ⎿  " + fx.ACTIVE + "\n"
T0 = 1_800_000_000.0
SAID = "Remote Control disconnected — signed-in claude.ai account or organization changed on this machine"


class World(rcr.Job):
    """Job com tmux e notify falsos. `panes` = texto por sessão; `fail` = o que não responde (list=(rc, out, err), nopane=(nomes), text/enter/escape=True)."""

    def __init__(self, tmp, panes, dry=False, env=None, **fail):
        super().__init__(dict({"GC_CITY_PATH": tmp, "RCR_NOTIFY": "notify", "RCR_KEY_GAP_S": "0", "RCR_VERIFY_S": "0"}, **(env or {})), dry)
        self.panes, self.fail, self.calls, self.rings, self.notify_rc, self.react, self.clock, self.created = dict(panes), fail, [], [], 0, None, T0, {}
        self.now = lambda: self.clock

    def run(self, argv, env=None):
        self.calls.append(argv)
        if argv[0] == "notify":
            self.rings.append((argv, env))
            return self.notify_rc, "", ""
        verb = argv[3]
        if verb == "list-sessions":
            return self.fail["list"] if "list" in self.fail else (0, "".join("%s\t%d\n" % (n, self.created.get(n, 1700000000)) for n in self.panes), "")
        name = argv[argv.index("-t") + 1].strip("=:")
        if verb == "capture-pane":
            return (None, "", "") if name in self.fail.get("nopane", ()) else (0, self.panes[name], "")
        if self.fail.get({"Enter": "enter", "Escape": "escape"}.get(argv[-1], "text")):
            return 1, "", "boom"
        if argv[-1] == "Enter" and self.react:
            self.react(self, name)
        return 0, "", ""

    def keys(self):
        return [(c[c.index("-t") + 1].strip("=:"), "-l" in c, c[-1]) for c in self.calls if c[0] != "notify" and c[3] == "send-keys"]


class T(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.tmp = d.name
        for crew, slug in (("oracle-wa", "oracle"), ("peter-wa", "peter"), ("wa-worker", "worker")):
            os.makedirs(os.path.join(self.tmp, "agents", crew))
            with open(os.path.join(self.tmp, "agents", crew, "agent.toml"), "w") as fh:
                fh.write('max_active_sessions = 1\nwork_dir = "%s/crew/%s"\n' % (fx.RIG, slug))

    def world(self, panes, created=1700000000, **kw):
        w = World(self.tmp, panes, **kw)
        w.created.update({CREW: created, MAYOR: created})  # um valor novo por caso: os de um laço não herdam o episódio do anterior
        return w

    def read(self, *path):
        try:
            with open(os.path.join(self.tmp, *path)) as fh:
                return fh.read()
        except FileNotFoundError:
            return None

    def log(self):
        return self.read(".gc", "logs", "rc-reconnect.log") or ""

    def state(self):
        s = self.read(".gc", "rc-reconnect.state.json")
        return json.loads(s) if s else None

    def test_only_the_account_change_reason_is_typed_for(self):
        for i, reason in enumerate(("Claude.ai login expired — run /login, then /remote-control", "OAuth token refresh failed — run /login to re-authenticate",
                                    "Signed out of Claude — run /login, then /remote-control", "Another connection took over this session — run /remote-control only to take it back")):
            w = self.world({CREW: fx.CHAT + "  ⎿  Remote Control disconnected — " + reason + "\n\n" + box()}, 1700000000 + i)
            before = self.log().count("SKIP")
            code, c = rcr.run_pass(w)
            rcr.run_pass(w)
            self.assertEqual((code, w.keys(), c["desconectadas"]), (0, [], 1), reason)  # conta como caída, não digita
            self.assertEqual(self.log().count("SKIP"), before + 1, reason)  # uma linha por motivo, não uma por passe
        self.assertNotIn("─", self.log())  # o motivo para na régua da caixa: o log não leva a régua junto

    def test_a_reason_that_the_terminal_wrapped_over_lines_still_matches(self):
        wrapped = SAID.replace("organization changed", "organization\n  changed") + " — run /remote-control to start a session for\n  the current account, or /login to switch back, then /remote-control\n\n"
        w = self.world({CREW: fx.CHAT + wrapped + box()})
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED)
        w = self.world({CREW: fx.CHAT + "Remote Control disconnected — signed-in claude.ai account or\n" + box() + "  organization changed on this machine\n"}, 1700000009)  # a frase só fecharia depois da caixa
        rcr.run_pass(w)
        self.assertEqual(w.keys(), [])

    def test_a_sentence_that_only_quotes_the_message_is_not_a_disconnection(self):
        for i, quote in enumerate(("⏺ O pane mostrava '" + SAID + "' e eu religuei.\n\n", "❯ " + SAID + "\n\n", "  ⎿  Bash: echo " + SAID + "\n\n", "> " + SAID + "\n\n")):
            w = self.world({CREW: fx.CHAT + quote + box()}, 1700000000 + i)
            code, c = rcr.run_pass(w)
            self.assertEqual((code, w.keys(), c["desconectadas"]), (0, [], 0), quote)

    def test_a_quote_of_the_active_phrase_does_not_hide_a_real_disconnection(self):
        w = self.world({CREW: DOWN + "⏺ Conferi o pane: ainda não vi /remote-control is active por aqui, nem o /rc active no rodapé.\n\n" + box()})
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED)

    def test_unreadable_tmux_list_exits_3_types_nothing_and_keeps_the_episodes(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)
        for answer in ((None, "", ""), (1, "", "error: server exited unexpectedly"), (0, "linha sem tab\n", "")):
            w.fail["list"] = answer
            self.assertEqual(rcr.run_pass(w)[0], 3, answer)
        del w.fail["list"]
        rcr.run_pass(w)
        self.assertEqual(len(w.keys()), 2, "a lista que falhou não pode ter apagado o episódio: digitaria de novo")

    def test_no_tmux_server_is_no_sessions_not_an_error(self):
        for err in ("no server running on /private/tmp/tmux-501/gascity", "error connecting to /private/tmp/tmux-501/gascity (No such file or directory)", "no sessions"):
            code, c = rcr.run_pass(self.world({}, list=(1, "", err)))
            self.assertEqual((code, c["alvos"]), (0, 0), err)

    def test_a_pane_that_cannot_be_read_is_skipped_and_the_others_are_still_served(self):
        w = self.world({CREW: DOWN + box(), MAYOR: DOWN + box()}, nopane=(CREW,))
        code, c = rcr.run_pass(w)
        self.assertEqual((code, c["nao-sei"], [k[0] for k in w.keys()]), (0, 1, [MAYOR, MAYOR]))

    def test_an_unreadable_pane_keeps_the_episode_so_the_next_pass_does_not_type_again(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)
        w.fail["nopane"] = (CREW,)
        rcr.run_pass(w)
        del w.fail["nopane"]
        rcr.run_pass(w)
        self.assertEqual(len(w.keys()), 2)

    def test_empty_pane_or_no_prompt_types_nothing(self):
        for i, pane in enumerate(("", DOWN, DOWN + "  uma tela qualquer, sem o prompt do claude\n")):
            w = self.world({CREW: pane}, 1700000000 + i)
            self.assertEqual((rcr.run_pass(w)[0], w.keys()), (0, []), pane)

    def test_agents_that_cannot_be_read_leave_only_the_mayor(self):
        toml = os.path.join(self.tmp, "agents", "oracle-wa", "agent.toml")
        for i in range(2):
            if i == 0:
                os.remove(toml)
                os.mkdir(toml)  # existe e não abre: não dá para saber quem é crew
            else:
                shutil.rmtree(os.path.join(self.tmp, "agents"))  # agents/ inteira sumiu
            w = self.world({CREW: DOWN + box(), MAYOR: DOWN + box()}, 1700000000 + i)
            code, c = rcr.run_pass(w)
            self.assertEqual(({k[0] for k in w.keys()}, c["nao-sei"]), ({MAYOR}, 1), i)

    def test_only_named_crews_with_a_single_session_are_targets(self):
        os.makedirs(os.path.join(self.tmp, "agents", "crew-pool"))
        with open(os.path.join(self.tmp, "agents", "crew-pool", "agent.toml"), "w") as fh:
            fh.write('max_active_sessions = 3\nwork_dir = "%s/crew/pool"\n' % fx.RIG)
        w = self.world({"crew-pool-gawispxyz": DOWN + box()})
        self.assertEqual((rcr.run_pass(w)[1]["alvos"], w.keys()), (0, []))

    def test_a_placeholder_suggestion_in_an_empty_box_is_not_a_draft(self):
        w = self.world({CREW: DOWN + box().replace("❯ ", '❯ Try "fix lint errors"')})
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED)

    def test_the_pane_is_read_joined_and_with_the_configured_scrollback(self):
        w = self.world({CREW: DOWN + box()}, env={"RCR_SCROLLBACK": "300"})
        rcr.run_pass(w)
        call = next(c for c in w.calls if c[0] != "notify" and c[3] == "capture-pane")
        self.assertEqual(("-J" in call, call[call.index("-S") + 1]), (True, "-300"))  # -J junta o que o terminal quebrou; -S a conversa que já rolou para cima

    def test_the_typed_mark_is_on_disk_before_the_keys_go_out(self):
        w = self.world({CREW: DOWN + box()})
        seen, real = [], w.run

        def spy(argv, env=None):
            if argv[-1] == "/remote-control":
                seen.append(self.state())  # o estado no disco no instante da tecla
            return real(argv, env)
        w.run = spy
        rcr.run_pass(w)
        self.assertTrue(len(seen) == 1 and seen[0] and all(ep["typed"] for ep in seen[0]["eps"].values()), seen)

    def test_state_that_cannot_be_saved_types_nothing(self):
        w = self.world({CREW: DOWN + box()})
        with mock.patch.object(rcr, "save_state", side_effect=OSError("disk full")):
            code, c = rcr.run_pass(w)
        self.assertEqual((code, w.keys(), c["nao-sei"]), (0, [], 1))  # sem a marca gravada repetiria a digitação a cada passe
        self.assertIn("ERROR", self.log())

    def test_typing_that_failed_is_not_recorded_and_is_retried(self):
        w = self.world({CREW: DOWN + box()}, text=True)
        code, c = rcr.run_pass(w)
        self.assertEqual((code, c["digitou"], c["nao-sei"]), (0, 0, 1))
        self.assertEqual([ep["typed"] for ep in self.state()["eps"].values()], [0])  # o episódio (e o relógio do alarme) fica; a marca «digitado» não
        del w.fail["text"]
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], [(True, "/remote-control")] + TYPED)

    def test_enter_that_failed_still_counts_as_typed_and_says_so(self):
        w = self.world({CREW: DOWN + box()}, enter=True)
        self.assertEqual(rcr.run_pass(w)[1]["digitou"], 1)
        rcr.run_pass(w)
        self.assertEqual(len(w.keys()), 2)  # o texto está na caixa: digitar de novo o dobraria
        self.assertIn("Enter falhou", self.log())

    def test_unreadable_state_blinds_one_pass_then_is_healed_and_types_once(self):
        for i, (body, blind) in enumerate((("{corrupt", 1), ("[1, 2]", 1), ('{"eps": "texto"}', 1), ('{"eps": {"x": 5, "y": {"first": "a"}}}', 0))):
            warned = self.log().count("WARN")
            os.makedirs(os.path.join(self.tmp, ".gc"), exist_ok=True)
            with open(os.path.join(self.tmp, ".gc", "rc-reconnect.state.json"), "w") as fh:
                fh.write(body)
            w = self.world({CREW: DOWN + box()}, 1700000100 + i)
            c = rcr.run_pass(w)[1]
            self.assertEqual((c["digitou"], c["nao-sei"]), (1 - blind, blind), body)  # estado ilegível: não sabe o que já digitou, então este passe não digita (e conta nao-sei)
            rcr.run_pass(w)  # o estado foi regravado: o passe seguinte digita (uma vez)
            self.assertEqual(len(w.keys()), 2, body)
            self.assertEqual(list(self.state()["eps"]), ["%s@%d" % (CREW, 1700000100 + i)], body)  # lixo descartado, só o episódio de verdade
            self.assertEqual(self.log().count("WARN") - warned, blind, body)  # estado ilegível avisa; registro ruim dentro de um estado legível só é descartado

    def test_an_episode_ends_with_its_session_and_when_the_rc_is_seen_back_even_on_a_cleared_screen(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)
        self.assertEqual(len(self.state()["eps"]), 1)
        w.panes[CREW] = "⏺ tela limpa\n\n" + box(rc=True)  # a tela foi limpa e o rodapé mostra o indicador: voltou
        rcr.run_pass(w)
        self.assertEqual(self.state()["eps"], {})
        w.panes[CREW] = DOWN + box()
        rcr.run_pass(w)
        self.assertEqual(len(w.keys()), 4)  # outra desconexão, outro episódio
        rcr.run_pass(self.world({}))  # a sessão sumiu da lista do tmux
        self.assertEqual(self.state()["eps"], {})

    def test_a_disconnect_line_that_scrolled_out_is_kept_logged_once_and_typed_when_the_session_goes_idle(self):
        out = "⏺ saída longa\n" * 30
        w = self.world({CREW: DOWN + box(busy=True)})  # ocupada: o episódio nasce sem digitar
        rcr.run_pass(w)
        w.panes[CREW] = out + box(busy=True)  # a queda rolou para fora da janela e o turno segue
        rcr.run_pass(w)
        rcr.run_pass(w)
        self.assertEqual((w.keys(), self.log().count("KEPT"), len(self.state()["eps"])), ([], 1, 1))  # uma linha de log, nenhuma tecla
        w.panes[CREW] = out + box()  # o turno acabou
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED)  # o motivo (troca de conta) foi lembrado
        rcr.run_pass(w)
        self.assertEqual(len(w.keys()), 2)

    def test_a_remembered_episode_never_types_for_a_reason_that_needs_login_and_an_old_one_without_a_reason_is_inert(self):
        login = fx.CHAT + "  ⎿  Remote Control disconnected — Claude.ai login expired — run /login, then /remote-control\n\n"
        w = self.world({CREW: login + box(busy=True)})
        rcr.run_pass(w)
        w.panes[CREW] = "⏺ saída longa\n" * 30 + box()  # a queda rolou para fora e a sessão está ociosa
        rcr.run_pass(w)
        self.assertEqual((w.keys(), len(self.state()["eps"])), ([], 1))
        os.makedirs(os.path.join(self.tmp, ".gc"), exist_ok=True)  # estado de antes de reason/ups/gone, a queda já rolada: sem o motivo gravado não digita
        with open(os.path.join(self.tmp, ".gc", "rc-reconnect.state.json"), "w") as fh:
            json.dump({"v": 1, "eps": {"%s@1700000007" % CREW: {"first": T0, "typed": 0, "alarm": 0, "alarm_try": 0, "why": "working"}}}, fh)
        w = self.world({CREW: "⏺ saída longa\n" * 30 + box()}, 1700000007)
        rcr.run_pass(w)
        self.assertEqual((w.keys(), len(self.state()["eps"])), ([], 1))

    def test_a_state_written_before_reason_ups_and_gone_loads_and_heals_on_the_first_pass_with_the_line_in_sight(self):
        os.makedirs(os.path.join(self.tmp, ".gc"), exist_ok=True)
        with open(os.path.join(self.tmp, ".gc", "rc-reconnect.state.json"), "w") as fh:
            json.dump({"v": 1, "eps": {"%s@1700000000" % CREW: {"name": CREW, "first": T0, "typed": T0, "alarm": 0, "alarm_try": 0, "why": "typed"}}}, fh)
        w = self.world({CREW: ACTIVE_LINE + DOWN + box()})  # o «is active» do início da sessão fica acima da queda
        self.assertEqual((rcr.run_pass(w)[1]["nao-sei"], w.keys()), (0, []))  # lê o estado antigo e não digita de novo (a base «infinita» não vira uma volta falsa)
        ep = self.state()["eps"]["%s@1700000000" % CREW]
        self.assertEqual((ep["ups"], "signed-in" in ep["reason"], ep["gone"]), (1, True, 0))

    def test_an_active_line_with_no_disconnect_line_in_the_window_means_the_rc_is_back(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)
        w.panes[CREW] = ACTIVE_LINE + "⏺ saída longa\n" * 30 + box()  # a janela é o fim da conversa: o «is active» à vista é mais novo que a queda que rolou
        rcr.run_pass(w)
        self.assertEqual(self.state()["eps"], {})
        self.assertIn("CONFIRMED", self.log())

    def test_a_new_disconnection_after_the_old_line_had_scrolled_out_is_a_new_episode(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)
        w.panes[CREW] = "⏺ saída longa\n" * 30 + box()  # o episódio fica lembrado
        rcr.run_pass(w)
        w.panes[CREW] = ACTIVE_LINE + DOWN + box()  # voltou e caiu de novo
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED * 2)

    def test_our_own_command_left_in_the_box_gets_only_the_enter_and_a_look_alike_does_not(self):
        w = self.world({CREW: DOWN + box("/remote-control")}, enter=True)  # o texto já está na caixa e o Enter também falha: a marca é desfeita
        code, c = rcr.run_pass(w)
        self.assertEqual((c["digitou"], c["nao-sei"], [ep["typed"] for ep in self.state()["eps"].values()]), (0, 1, [0]))
        del w.fail["enter"]
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], [(False, "Enter")] * 2)  # só o Enter, nas duas tentativas (o texto já está lá)
        self.assertIn("SUBMITTED", self.log())
        rcr.run_pass(w)
        self.assertEqual(len(w.keys()), 2)  # e uma vez só
        for i, other in enumerate(("/remote-control foo", "/remote-control-x", "vamos /remote-control")):
            w = self.world({CREW: DOWN + box(other)}, 1700000100 + i)
            rcr.run_pass(w)
            self.assertEqual(w.keys(), [], other)  # parecido não é nosso: WAIT, nenhuma tecla
        login = fx.CHAT + "  ⎿  Remote Control disconnected — Claude.ai login expired — run /login, then /remote-control\n\n"
        w = self.world({CREW: login + box("/remote-control")}, 1700000200)
        rcr.run_pass(w)
        self.assertEqual(w.keys(), [])  # o motivo pede /login: nem o Enter
        w = self.world({CREW: DOWN + box("/remote-control")}, 1700000300, dry=True)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            rcr.run_pass(w)
        self.assertEqual(w.keys(), [])
        self.assertIn("WOULD submit " + CREW, out.getvalue())  # o ensaio diz o que faria de verdade: só o Enter

    def test_draft_reads_the_box_in_three_states(self):
        for pane, want in (("sem prompt\n", None), (box(), ""), (box('Try "fix lint errors"'), ""), (box("/remote-control"), "/remote-control")):
            self.assertEqual(rcr.draft([x.rstrip() for x in pane.splitlines() if x.strip()]), want, pane)

    def test_after_typing_the_watcher_confirms_or_stays_pending(self):
        w = self.world({CREW: DOWN + box()})
        w.react = lambda world, name: world.panes.update({name: world.panes[name] + ACTIVE_LINE})
        code, c = rcr.run_pass(w)
        self.assertEqual((c["digitou"], c["confirmou"], self.state()["eps"]), (1, 1, {}))
        self.assertIn("CONFIRMED", self.log())
        w = self.world({CREW: DOWN + box()}, 1700000007)  # o claude não reage: o RC pode levar segundos
        code, c = rcr.run_pass(w)
        self.assertEqual((c["digitou"], c["confirmou"], [k[1:] for k in w.keys()]), (1, 0, TYPED))
        self.assertIn("PENDING", self.log())

    def test_a_dialog_opened_by_our_own_typing_is_closed_with_one_escape(self):
        w = self.world({CREW: DOWN + box()})
        w.react = lambda world, name: world.panes.update({name: DOWN + fx.DIALOG})
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED + [(False, "Escape")])
        self.assertIn("DIALOG", self.log())
        rcr.run_pass(w)  # o diálogo segue lá: não digita e não manda um 2º Esc (só o que a NOSSA digitação abriu)
        self.assertEqual(len(w.keys()), 3)
        w = self.world({CREW: DOWN + box()}, 1700000001, escape=True)  # o tmux recusa o Esc: ERROR e nao-sei, nunca «mandei»
        w.react = lambda world, name: world.panes.update({name: DOWN + fx.DIALOG})
        self.assertEqual((rcr.run_pass(w)[1]["nao-sei"], self.log().count("recusou o Esc"), self.log().count("mandei UM Esc")), (1, 1, 1))

    def test_a_session_that_comes_back_on_its_own_is_logged_but_not_counted_as_confirmed(self):
        w = self.world({CREW: DOWN + box(busy=True)})
        rcr.run_pass(w)
        w.panes[CREW] = DOWN + box(busy=True) + ACTIVE_LINE
        code, c = rcr.run_pass(w)
        self.assertEqual((w.keys(), c["confirmou"], self.state()["eps"]), ([], 0, {}))
        self.assertIn("RECOVERED", self.log())

    def test_the_key_gap_and_the_verify_wait_are_honored(self):
        w = self.world({CREW: DOWN + box()}, env={"RCR_KEY_GAP_S": "2", "RCR_VERIFY_S": "7"})
        with mock.patch.object(rcr.time, "sleep") as sleep:
            rcr.run_pass(w)
        self.assertEqual([c.args[0] for c in sleep.call_args_list], [2.0, 7.0])  # entre o texto e o Enter; antes de reler o pane

    def test_one_notify_after_30_minutes_listing_every_session_still_down(self):
        w = self.world({CREW: DOWN + box(), MAYOR: DOWN + box(busy=True)})  # a crew é digitada e não volta; o Mayor está ocupado
        rcr.run_pass(w)
        for minutes, rings in ((29, 0), (31, 1), (45, 1)):
            w.clock = T0 + minutes * 60
            rcr.run_pass(w)
            self.assertEqual(len(w.rings), rings, minutes)
        argv, env = w.rings[0]
        self.assertEqual((argv[1:3], env.get("NOTIFY_STRICT_EXIT")), (["-p", "3"], "1"))
        self.assertTrue(CREW in argv[-1] and MAYOR in argv[-1] and "/remote-control" in argv[-1], argv[-1])

    def test_a_notify_that_was_not_delivered_is_retried_after_10_minutes_not_every_pass(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)
        for minutes, rc, rings in ((31, 1, 1), (32, 1, 1), (42, 1, 2), (53, 11, 3), (80, 11, 3)):  # rc 11 = dedup do notify: o aviso existe, vale como entregue (a mesma regra do login-rc-restore)
            w.notify_rc, w.clock = rc, T0 + minutes * 60
            rcr.run_pass(w)
            self.assertEqual(len(w.rings), rings, minutes)

    def test_dry_run_reads_everything_and_changes_nothing(self):
        w = self.world({CREW: DOWN + box()}, dry=True)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code, c = rcr.run_pass(w)
        self.assertEqual((c["digitou"], w.keys(), w.rings, self.state(), self.log()), (1, [], [], None, ""))
        self.assertIn("WOULD type " + CREW, out.getvalue())
        os.makedirs(os.path.join(self.tmp, ".gc"), exist_ok=True)  # um episódio velho: o alarme também só diz que MANDARIA
        with open(os.path.join(self.tmp, ".gc", "rc-reconnect.state.json"), "w") as fh:
            json.dump({"v": 1, "eps": {"%s@1700000000" % CREW: {"first": T0 - 7200, "typed": T0 - 7000, "alarm": 0, "alarm_try": 0}}}, fh)
        with contextlib.redirect_stdout(out):
            rcr.run_pass(w)
        self.assertEqual(w.rings, [])
        self.assertIn("WOULD notify", out.getvalue())

    def test_off_switches_and_an_unreadable_off_file_is_off(self):
        job = rcr.Job({"GC_CITY_PATH": self.tmp})
        self.assertFalse(rcr.is_off(job))
        os.makedirs(os.path.dirname(job.off_path), exist_ok=True)
        open(job.off_path, "w").close()
        self.assertTrue(rcr.is_off(job))
        os.remove(job.off_path)
        os.symlink(job.off_path, job.off_path)  # laço de symlink = ilegível = desligado (os.path.exists leria «ausente»)
        self.assertTrue(rcr.is_off(job))
        os.remove(job.off_path)
        self.assertTrue(rcr.is_off(rcr.Job({"GC_CITY_PATH": self.tmp, "RCR_ENABLED": "0"})))

    def test_main_exit_codes_summary_and_the_instance_lock(self):
        w = self.world({CREW: DOWN + box()})
        out = io.StringIO()
        with mock.patch.object(rcr, "Job", lambda env, dry=False: w), contextlib.redirect_stdout(out):
            self.assertEqual(rcr.main([], {}), 0)
            self.assertIn("digitou=1", out.getvalue())
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(rcr.main(["--bogus"], {}), 2)
            self.assertIn("usage", err.getvalue())
            with open(w.lock_path, "a") as fh:
                fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
                self.assertEqual(rcr.main([], {}), 4)
            open(w.off_path, "w").close()
            self.assertEqual(rcr.main([], {}), 0)
            self.assertIn("desligado", out.getvalue())
        self.assertEqual(len(w.keys()), 2)  # nada mais foi digitado depois do 1º passe


if __name__ == "__main__":
    unittest.main()
