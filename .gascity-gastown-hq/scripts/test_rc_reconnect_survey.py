#!/usr/bin/env python3
"""A pesquisa «How is Claude doing this session?» na tela e as bordas do AGAIN (ga-y2q45fs), além do que o teste travado test_rc_reconnect_stale.py reproduz.
A pesquisa: o título da bead dizia que ela escondia a queda do religador. Medido, não suposto: com o texto dela (tirado do binário do claude 2.1.302, o mesmo do mini) acima da caixa, no lugar do rodapé ou abaixo dele, o
veredito não muda (queda + ociosa digita; voltou e sem queda não digitam nem logam). O job NÃO manda «0» para dispensá-la: pelo código do claude ela só reage a dígito e some quando se digita outra coisa (não visto ao vivo), e um «0» perdido ficaria na caixa de entrada.
O AGAIN: o episódio velho só é trocado por uma linha de queda a mais depois da janela e se a digitação aconteceu (episódio que só espera não reinicia o relógio do alarme); só conta linha que COMEÇA com a frase; estado
com a contagem ilegível é o formato antigo. Os panes vêm de test_rc_reconnect.py e o arnês de test_rc_reconnect_stale.py (os dois travados). Rodar: python3 -I scripts/test_rc_reconnect_survey.py"""
import importlib.util
import json
import os
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))


def load(name, fname):
    spec = importlib.util.spec_from_file_location(name, os.path.join(HERE, fname))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


stale = load("stale", "test_rc_reconnect_stale.py")
fx, CREW, DOWN, box, TYPED, T0 = stale.fx, stale.CREW, stale.DOWN, stale.box, stale.TYPED, stale.T0
SURVEY = "● How is Claude doing this session? (optional)\n  " + "".join(x.ljust(10) for x in ("1: Bad", "2: Fine", "3: Good", "0: Dismiss")).rstrip() + "\n"
NO_FOOTER = "\n".join(box().splitlines()[:-1]) + "\n"  # a caixa sem a linha de dicas do rodapé: a pesquisa ocupa o lugar dela
LAYOUTS = {"acima da caixa": lambda conv: conv + SURVEY + box(), "no lugar do rodapé": lambda conv: conv + NO_FOOTER + SURVEY, "abaixo do rodapé": lambda conv: conv + box() + SURVEY}
BUSY = "✻ Pensando… (12s · esc to interrupt)\n"


def log_of(w):
    try:
        return w.log_text()
    except FileNotFoundError:
        return ""


class Survey(unittest.TestCase):
    world = stale.T.world

    def test_the_survey_on_screen_does_not_change_what_the_job_reads_or_types(self):
        for name, layout in LAYOUTS.items():
            with self.subTest(layout=name, estado="queda + ociosa"):
                w = self.world(layout(DOWN))
                w.passe(0)
                self.assertEqual([k[1:] for k in w.keys()], TYPED, "a pesquisa escondeu a queda: não digitou")
                self.assertIn("DOWN " + CREW, log_of(w))
            for estado, conv in (("voltou", DOWN + fx.ACTIVE + "\n\n"), ("sem queda", fx.CHAT)):
                with self.subTest(layout=name, estado=estado):
                    w = self.world(layout(conv))
                    w.passe(0)
                    self.assertEqual(w.keys(), [], "digitou numa sessão sem queda")
                    self.assertEqual(log_of(w), "", "logou uma sessão que não caiu")


class Again(unittest.TestCase):
    world = stale.T.world

    def test_again_says_which_session_how_long_and_when_it_typed(self):
        w = self.world(DOWN + box())
        w.passe(0)
        w.passe(stale.WINDOW + 60, DOWN + box() + DOWN + box())
        line = [x for x in log_of(w).splitlines() if "AGAIN " in x]
        self.assertEqual(len(line), 1)
        self.assertIn("AGAIN %s:" % CREW, line[0])
        self.assertIn("%d min depois de eu digitar (às %s)" % ((stale.WINDOW + 60) // 60, time.strftime("%H:%M", time.localtime(T0))), line[0])

    def test_an_episode_that_only_waits_is_not_restarted_by_a_new_line(self):
        w = self.world(DOWN + BUSY + box(busy=True))
        w.passe(0)  # ocupada: espera, não digitou
        w.passe(stale.WINDOW + 60, DOWN + DOWN + BUSY + box(busy=True))  # outra linha de queda, ainda ocupada
        self.assertNotIn("AGAIN", log_of(w))
        self.assertEqual(w.keys(), [])
        self.assertEqual(len(w.rings), 1, "o relógio do alarme da espera foi reiniciado pela linha nova: sessão caída há 31 min sem aviso")

    def test_a_phrase_quoted_in_the_middle_of_a_line_is_not_a_new_disconnection(self):
        w = self.world(DOWN + box())
        w.passe(0)
        w.passe(stale.WINDOW + 60, DOWN + "⏺ o aviso «Remote Control disconnected — de novo» é só uma citação\n" + box())
        self.assertNotIn("AGAIN", log_of(w))
        self.assertEqual([k[1:] for k in w.keys()], TYPED)

    def test_a_garbled_line_count_in_the_state_is_the_old_format(self):
        w = self.world(DOWN + box())
        w.passe(0)
        with open(w.state_path, encoding="utf-8") as fh:
            state = json.load(fh)
        for ep in state["eps"].values():
            ep["downs"] = "x"  # ilegível: não é número
        with open(w.state_path, "w", encoding="utf-8") as fh:
            json.dump(state, fh)
        w.passe(3 * 3600)
        self.assertEqual([k[1:] for k in w.keys()], TYPED, "o estado ilegível quebrou o passe ou digitou de novo")
        self.assertNotIn("ERROR", log_of(w))


if __name__ == "__main__":
    unittest.main()
