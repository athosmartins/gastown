#!/usr/bin/env python3
"""Endurecimento de rc-reconnect.py (ga-l7806yz, achados low do gate de ga-sl1osnn), em processo: tmux e notify falsos, relógio na mão. Três casos em que o job não via o que acontecia e agia como se tivesse visto:
(1) o RC voltou e caiu de novo sem passe nenhum ver: a queda de agora é OUTRA desconexão (digita, relógio do alarme novo), não a que já foi digitada;
(3) o `send-keys -l` estourou o prazo (rc None) com o texto já na caixa: o desconhecido não é «não digitado»: o passe seguinte manda o Enter, não espera para sempre;
(5) a linha da queda rolou para fora da janela do pane com a sessão ainda desconectada: nada disse que o RC voltou, o episódio (e o alarme) continua.
Dois controles dizem o que NÃO pode mudar: uma 2ª linha de queda sem «is active» no meio é a MESMA desconexão (senão digitaria a cada passe), e a caixa vazia depois do estouro digita de novo.
Os panes vêm de test_rc_reconnect.py (travado). Rodar: python3 -I scripts/test_rc_reconnect_hardening.py"""
import importlib.util
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name, fname):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, fname))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


rcr, fx = load("rcr", "rc-reconnect.py"), load("fx", "test_rc_reconnect.py")
CREW, DOWN, box, TYPED = fx.CREW, fx.DOWN, fx.box, fx.TYPED
ACTIVE_LINE = fx.SYS + fx.ACTIVE + "\n"
T0 = 1_800_000_000.0


class World(rcr.Job):
    """Job com tmux e notify falsos. `panes` = o texto de cada sessão; `hang` = o `send-keys -l` estoura o prazo (rc None): «lands» com o texto já na caixa, «lost» sem ele."""

    def __init__(self, tmp, panes, hang=False):
        super().__init__({"GC_CITY_PATH": tmp, "RCR_KEY_GAP_S": "0", "RCR_VERIFY_S": "0"})
        self.panes, self.hang, self.calls, self.rings, self.clock = dict(panes), hang, [], [], T0
        self.now = lambda: self.clock

    def run(self, argv, env=None):
        if argv[0] == "notify":
            self.rings.append(argv)
            return 0, "", ""
        self.calls.append(argv)
        verb = argv[3]
        if verb == "list-sessions":
            return 0, "".join("%s\t1700000000\n" % n for n in self.panes), ""
        name = argv[argv.index("-t") + 1].strip("=:")
        if verb == "capture-pane":
            return 0, self.panes[name], ""
        if self.hang and "-l" in argv:
            if self.hang == "lands":
                self.panes[name] = self.panes[name].replace("❯\xa0\n", "❯ %s\n" % argv[-1])  # o texto entrou na caixa...
            return None, "", ""  # ...e o tmux não respondeu a tempo
        return 0, "", ""

    def keys(self):
        return [(c[c.index("-t") + 1].strip("=:"), "-l" in c, c[-1]) for c in self.calls if c[3] == "send-keys"]


class T(unittest.TestCase):
    def world(self, panes, hang=False):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        os.makedirs(os.path.join(d.name, "agents", "oracle-wa"))
        with open(os.path.join(d.name, "agents", "oracle-wa", "agent.toml"), "w") as fh:
            fh.write('max_active_sessions = 1\nwork_dir = "%s/crew/oracle"\n' % fx.RIG)
        return World(d.name, panes, hang)

    def test_back_and_down_again_before_any_pass_saw_it_is_a_new_disconnection(self):
        for minutes in (1, 31):  # com 31 min o relógio do alarme da queda velha já estourou: o erro era um aviso no 1º passe
            with self.subTest(minutes=minutes):
                w = self.world({CREW: DOWN + box()})
                rcr.run_pass(w)  # digitou; ninguém viu o RC voltar
                w.panes[CREW] = DOWN + box() + ACTIVE_LINE + DOWN + box()  # voltou e caiu de novo entre dois passes
                w.clock = T0 + minutes * 60
                rcr.run_pass(w)
                self.assertEqual([k[1:] for k in w.keys()], TYPED * 2, "a queda nova herdou a marca «digitado» da anterior e nunca foi digitada")
                self.assertEqual(w.rings, [], "o alarme de 30 min da queda velha avisou de uma queda de agora")

    def test_a_second_disconnect_line_with_no_return_between_is_the_same_disconnection(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)
        w.panes[CREW] = DOWN + box() + DOWN + box()  # a queda reimpressa (tentativa que falhou), sem nenhum «is active» entre as duas
        w.clock = T0 + 60
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED, "sem volta no meio é a mesma desconexão: digitar de novo viraria um laço a cada passe")

    def test_typing_that_timed_out_with_the_text_in_the_box_is_finished_with_the_enter(self):
        w = self.world({CREW: DOWN + box()}, hang="lands")
        code, c = rcr.run_pass(w)
        self.assertEqual((code, c["digitou"], c["nao-sei"]), (0, 0, 1), "estouro do prazo não é «digitou» nem «falhou»: é nao-sei")
        w.hang = None  # o tmux voltou a responder
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], TYPED, "o texto ficou na caixa: só falta o Enter (digitar de novo o dobraria; esperar nunca o envia)")
        rcr.run_pass(w)
        rcr.run_pass(w)
        self.assertEqual(len(w.keys()), 2, "o Enter vai uma vez só")

    def test_typing_that_timed_out_with_an_empty_box_is_typed_again(self):
        w = self.world({CREW: DOWN + box()}, hang="lost")  # o texto não chegou: sem ele na caixa um Enter às cegas não religa nada
        rcr.run_pass(w)
        w.hang = None
        rcr.run_pass(w)
        self.assertEqual([k[1:] for k in w.keys()], [(True, "/remote-control")] + TYPED, "caixa vazia depois do estouro: o texto não entrou, digita de novo (com o Enter)")

    def test_the_disconnect_line_scrolling_out_of_the_window_does_not_end_the_episode_or_its_alarm(self):
        w = self.world({CREW: DOWN + box()})
        rcr.run_pass(w)  # digitou; o RC não voltou
        w.panes[CREW] = "⏺ saída longa\n" * 30 + box()  # a linha da queda rolou para fora do scrollback; nenhum «is active», nenhum «/rc active»
        for minutes in (10, 31):
            w.clock = T0 + minutes * 60
            rcr.run_pass(w)
        self.assertEqual(len(w.rings), 1, "a sessão segue desconectada há 31 min e o alarme sumiu junto com a linha da queda")
        self.assertEqual(len(w.keys()), 2, "o episódio lembrado não digita de novo")


if __name__ == "__main__":
    unittest.main()
