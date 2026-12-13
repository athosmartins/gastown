#!/usr/bin/env python3
"""Episódio preso do rc-reconnect.py (ga-y2q45fs), em processo: tmux e notify falsos, relógio na mão.
Sintoma da bead: a sessão do Thies ficou fora do app depois da troca de conta de 13/12 e o rc-reconnect.log não tem linha nenhuma dela. O que este arquivo trava é o MECANISMO, reproduzido com o script de verdade;
não é a prova de que foi ele no Thies (log e estado só existem no mini): um episódio já digitado, cujo RC o job nunca viu voltar (ex.: a tela foi limpa antes do «is active» aparecer, ou a linha velha segue no scrollback),
trata a queda NOVA como a mesma desconexão: não digita, não loga e não avisa.
A política de ga-l7806yz segue de pé: uma 2ª linha de queda logo depois da digitação é a MESMA desconexão (a tentativa que falhou reimprime a linha; digitar de novo viraria um laço a cada passe). A queda nova só conta
passada a janela do alarme (RCR_ALARM_S, 30 min) desde a digitação E quando a tela mostra mais linhas de queda do que no último passe.
Vermelhos hoje: queda nova depois da tela limpa, com a linha velha ainda à vista, na fronteira exata dos 30 min, e depois de um estado gravado antes da contagem de linhas. Controles que já passam: 1 s antes da fronteira
e a mesma linha velha por horas (não digita de novo).
Os panes vêm de test_rc_reconnect.py (travado). Rodar: python3 -I scripts/test_rc_reconnect_stale.py"""
import importlib.util
import json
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
T0 = 1_800_000_000.0
WINDOW = 1800  # RCR_ALARM_S: o padrão do job
CLEARED = "⏺ saída longa\n" * 30 + box()  # a tela foi limpa: nem a queda velha nem o «is active» à vista


class World(rcr.Job):
    """Job com tmux e notify falsos e relógio na mão; `panes` = o texto de cada sessão."""

    def __init__(self, tmp, panes):
        super().__init__({"GC_CITY_PATH": tmp, "RCR_KEY_GAP_S": "0", "RCR_VERIFY_S": "0"})
        self.panes, self.calls, self.rings, self.clock = dict(panes), [], [], T0
        self.now = lambda: self.clock

    def run(self, argv, env=None):
        if argv[0] == "notify":
            self.rings.append(argv)
            return 0, "", ""
        self.calls.append(argv)
        verb = argv[3]
        if verb == "list-sessions":
            return 0, "".join("%s\t1700000000\n" % n for n in self.panes), ""
        if verb == "capture-pane":
            return 0, self.panes[argv[argv.index("-t") + 1].strip("=:")], ""
        return 0, "", ""  # send-keys

    def keys(self):
        return [(c[c.index("-t") + 1].strip("=:"), "-l" in c, c[-1]) for c in self.calls if c[3] == "send-keys"]

    def passe(self, seconds, pane=None):
        """um passe, `seconds` depois da primeira digitação (T0), com o pane que a sessão passa a mostrar."""
        if pane is not None:
            self.panes[CREW] = pane
        self.clock = T0 + seconds
        rcr.run_pass(self)

    def log_text(self):
        with open(self.log_path, encoding="utf-8") as fh:
            return fh.read()


class T(unittest.TestCase):
    def world(self, pane):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        os.makedirs(os.path.join(d.name, "agents", "oracle-wa"))
        with open(os.path.join(d.name, "agents", "oracle-wa", "agent.toml"), "w") as fh:
            fh.write('max_active_sessions = 1\nwork_dir = "%s/crew/oracle"\n' % fx.RIG)
        return World(d.name, {CREW: pane})

    def second_line(self, shape, seconds):
        """passe 1 digita (T0); depois chega uma linha de queda a mais, `seconds` depois da digitação: com a tela limpa no meio, ou com a linha velha ainda à vista."""
        w = self.world(DOWN + box())
        w.passe(0)
        if shape == "tela limpa":
            w.passe(600, CLEARED)  # a linha velha saiu da janela e nada diz que o RC voltou: o episódio é lembrado
            w.passe(seconds, DOWN + box())
        else:
            w.passe(seconds, DOWN + box() + DOWN + box())
        return w

    def test_a_new_disconnection_after_the_alarm_window_is_not_swallowed_by_the_stale_episode(self):
        for shape in ("tela limpa", "linha velha à vista"):
            with self.subTest(shape=shape):
                w = self.second_line(shape, WINDOW + 60)
                self.assertEqual([k[1:] for k in w.keys()], TYPED * 2, "a queda nova ficou calada: nem digitou (episódio velho engoliu)")
                self.assertEqual(w.log_text().count("DOWN " + CREW), 2, "a queda nova não foi anunciada no log")
                self.assertEqual(w.rings, [], "o alarme de 30 min da queda VELHA avisou de uma queda de agora")

    def test_the_edge_of_the_alarm_window_one_second_before_is_the_same_disconnection_and_the_edge_is_new(self):
        for shape in ("tela limpa", "linha velha à vista"):
            with self.subTest(shape=shape):
                w = self.second_line(shape, WINDOW - 1)
                self.assertEqual([k[1:] for k in w.keys()], TYPED, "dentro da janela a linha repetida é a MESMA desconexão (digitar de novo viraria laço)")
        w = self.second_line("linha velha à vista", WINDOW)
        self.assertEqual([k[1:] for k in w.keys()], TYPED * 2, "na fronteira exata de 30 min a janela já passou")

    def test_the_same_old_line_for_hours_is_not_a_new_disconnection(self):
        w = self.world(DOWN + box())
        for hours in (0, 3, 6):
            w.passe(hours * 3600)
        self.assertEqual([k[1:] for k in w.keys()], TYPED, "a linha velha, sem linha nova, não é queda nova: digitou de novo")
        self.assertEqual(w.log_text().count("DOWN " + CREW), 1)

    def test_state_written_before_the_line_count_waits_one_pass_and_then_sees_a_new_line(self):
        w = self.world(DOWN + box())
        w.passe(0)
        with open(w.state_path, encoding="utf-8") as fh:
            state = json.load(fh)
        for ep in state["eps"].values():
            ep.pop("downs", None)  # o estado que o job de antes gravava
        with open(w.state_path, "w", encoding="utf-8") as fh:
            json.dump(state, fh)
        w.passe(3 * 3600)  # a mesma linha velha, horas depois: sem contagem anterior, não é queda nova
        self.assertEqual([k[1:] for k in w.keys()], TYPED, "o estado antigo foi lido como «queda nova» e digitou de novo no 1º passe")
        w.passe(4 * 3600, DOWN + box() + DOWN + box())  # agora sim, uma linha a mais
        self.assertEqual([k[1:] for k in w.keys()], TYPED * 2, "depois do 1º passe a contagem existe e a queda nova tem de ser vista")


if __name__ == "__main__":
    unittest.main()
