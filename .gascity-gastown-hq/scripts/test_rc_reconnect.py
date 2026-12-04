#!/usr/bin/env python3
"""Aceite de rc-reconnect.py (ga-sl1osnn), em caixa-preta: o script roda de verdade (subprocess) contra um tmux FALSO que serve o pane de um arquivo e anota cada chamada.
O bug: a troca de conta do Claude no mini derruba o Remote Control de todas as crews e do Mayor de uma vez, e nada o religa (login-rc-restore religaria MATANDO a sessão e está desligado).
Aqui: o ACEITE da bead (desconectada + ociosa digita; ocupada, diálogo e já reconectada não) e a regra «uma vez por desconexão». Casos de borda: test_rc_reconnect_edges.py.
Os panes são montados com o chrome REAL do claude 2.1.302 (regra, `❯`+NBSP, regra, rodapé; medido no pane desta sessão em 04/12) e a frase que a doc oficial dá para a troca de conta.
Rodar: python3 -I scripts/test_rc_reconnect.py"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "rc-reconnect.py")
RIG = "/rig/whatsapp_automation"
CREW = "oracle-wa-gawispabc"
MAYOR = "gastown__mayor"
TYPED = [(True, "/remote-control"), (False, "Enter")]  # `send-keys -l <texto>` e, em OUTRA chamada, `send-keys Enter`

# tmux e notify FALSOS: o tmux serve sessions.json e panes/<sessão>.txt e anota toda chamada em calls.jsonl; o notify só anota.
FAKE_TMUX = """import json, os, sys
root = os.environ["FAKE_DIR"]
argv = sys.argv[1:]
with open(os.path.join(root, "calls.jsonl"), "a") as fh:
    fh.write(json.dumps(argv) + "\\n")
if argv[:1] == ["-L"]:
    argv = argv[2:]
verb = argv[0]
name = argv[argv.index("-t") + 1].strip("=:") if "-t" in argv else ""
if verb == "list-sessions":
    fmt = argv[argv.index("-F") + 1] if "-F" in argv else "#{session_name}"
    with open(os.path.join(root, "sessions.json")) as fh:
        for n, created in json.load(fh).items():
            print(fmt.replace("#{session_name}", n).replace("#{session_created}", str(created)))
elif verb == "capture-pane":
    try:
        with open(os.path.join(root, "panes", name + ".txt")) as fh:
            sys.stdout.write(fh.read())
    except OSError:
        sys.stderr.write("can't find pane: " + name + "\\n")
        sys.exit(1)
elif verb != "send-keys":
    sys.stderr.write("unexpected tmux verb: " + verb + "\\n")
    sys.exit(1)
"""
FAKE_NOTIFY = """import json, os, sys
with open(os.path.join(os.environ["FAKE_DIR"], "notify.jsonl"), "a") as fh:
    fh.write(json.dumps(sys.argv[1:]) + "\\n")
"""

RULE = "─" * 80
DISC = ("Remote Control disconnected — signed-in claude.ai account or organization changed on this machine — "
        "run /remote-control to start a session for the current account, or /login to switch back, then /remote-control")
ACTIVE = "/remote-control is active · Code in CLI or at https://claude.ai/code/session_01Aexample"
CHAT = "⏺ Combinado, sigo com a bead.\n\n"
SYS = "  ⎿  "  # o glifo que o claude usa para uma nota de sistema; a frase vale com ou sem ele
DIALOG = "Do you want to proceed?\n ❯ 1. Yes\n   2. No, and tell Claude what to do differently\n\n Enter to select · ↑/↓ to navigate · Esc to cancel\n"
# o mesmo diálogo sem o cursor `❯` na opção (a seleção só na cor) e com a caixa vazia de antes ainda acima: só a leitura do DIÁLOGO o segura (com o cursor, a linha
# `❯ 1. Yes` parece um rascunho e a checagem de rascunho esconderia uma checagem de diálogo que faltasse)
DIALOG_PLAIN = "Do you want to proceed?\n   1. Yes\n   2. No, and tell Claude what to do differently\n\n Enter to select · ↑/↓ to navigate · Esc to cancel\n"


def box(draft="", busy=False, rc=False):
    """a caixa de entrada com o rodapé do claude: `❯`+NBSP quando vazia; `rc` = o indicador «/rc active» do rodapé; `busy` = o «esc to interrupt» do turno rodando."""
    prompt = "❯ " + draft if draft else "❯ "
    foot = "  ⏵⏵ bypass permissions on (shift+tab to cycle)" + (" · /rc active" if rc else "") + (" · esc to interrupt" if busy else "")
    return "%s\n%s\n%s\n  [Opus 5.5] ctx: 22.0%% (220k/1000k)\n%s\n" % (RULE, prompt, RULE, foot)


DOWN = CHAT + SYS + DISC + "\n\n"  # a conversa até a linha da desconexão; a caixa vem depois


class T(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.city, self.fake = os.path.join(d.name, "city"), os.path.join(d.name, "fake")
        os.makedirs(os.path.join(self.fake, "panes"))
        for crew, slug in (("oracle-wa", "oracle"), ("peter-wa", "peter"), ("wa-worker", "worker")):  # wa-worker é pool, não crew nomeada
            os.makedirs(os.path.join(self.city, "agents", crew))
            with open(os.path.join(self.city, "agents", crew, "agent.toml"), "w") as fh:
                fh.write('max_active_sessions = 1\nwork_dir = "%s/crew/%s"\n' % (RIG, slug))
        for prog, body in (("tmux", FAKE_TMUX), ("notify", FAKE_NOTIFY)):
            with open(os.path.join(self.fake, prog), "w") as fh:
                fh.write("#!%s\n%s" % (sys.executable, body))
            os.chmod(os.path.join(self.fake, prog), 0o755)
        self.sessions = {}

    def show(self, name, pane):
        """põe (ou troca) o que o tmux falso mostra no pane da sessão."""
        self.sessions.setdefault(name, 1700000000 + len(self.sessions))
        with open(os.path.join(self.fake, "sessions.json"), "w") as fh:
            json.dump(self.sessions, fh)
        with open(os.path.join(self.fake, "panes", name + ".txt"), "w") as fh:
            fh.write(pane)

    def run_pass(self):
        env = dict(os.environ, GC_CITY_PATH=self.city, FAKE_DIR=self.fake, RCR_TMUX=os.path.join(self.fake, "tmux"),
                   RCR_NOTIFY=os.path.join(self.fake, "notify"), RCR_VERIFY_S="0", RCR_KEY_GAP_S="0")
        p = subprocess.run([sys.executable, "-I", SCRIPT], env=env, cwd=self.fake, capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, "rc-reconnect.py não avaliou o passe:\n" + p.stdout + p.stderr)
        verbs = {c[2] for c in self.calls()}
        self.assertLessEqual(verbs, {"list-sessions", "capture-pane", "send-keys"}, "o vigia só lista, lê e digita: nunca mata")
        return p

    def calls(self):
        try:
            with open(os.path.join(self.fake, "calls.jsonl")) as fh:
                return [json.loads(ln) for ln in fh]
        except FileNotFoundError:
            return []

    def keys(self, name=None):
        """as chamadas send-keys, em ordem: (sessão, literal?, texto)."""
        out = [(c[c.index("-t") + 1].strip("=:"), "-l" in c, c[-1]) for c in self.calls() if c[2] == "send-keys"]
        return [k for k in out if name in (None, k[0])]

    def read(self, name):
        return name in {c[c.index("-t") + 1].strip("=:") for c in self.calls() if c[2] == "capture-pane"}

    def log(self):
        try:
            with open(os.path.join(self.city, ".gc", "logs", "rc-reconnect.log")) as fh:
                return fh.read()
        except FileNotFoundError:
            return ""

    def test_account_switch_drops_rc_and_the_watcher_types_it_back_for_crew_and_mayor_only(self):
        self.show(CREW, DOWN + box())  # crew nomeada, desconectada, ociosa
        self.show(MAYOR, CHAT + DISC + "\n\n" + box())  # o Mayor, a linha sem glifo
        self.show("peter-wa-gawispqrs", DOWN + ACTIVE + "\n\n" + box())  # crew que já voltou
        self.show("wa-worker-gawispzzz", DOWN + box())  # worker de pool: não é alvo
        self.run_pass()
        self.assertEqual(sorted({k[0] for k in self.keys()}), [MAYOR, CREW])
        for name in (MAYOR, CREW):
            self.assertEqual([k[1:] for k in self.keys(name)], TYPED, name)  # texto literal e Enter em chamadas separadas, sem quebra de linha dentro do texto
        self.assertTrue(all(c[:2] == ["-L", "gascity"] for c in self.calls()), "todo o tmux da cidade vive no socket gascity")
        self.assertIn(CREW, self.log())  # «log por decisão»
        self.assertIn(MAYOR, self.log())

    def blocked_then_released(self, blocked):
        self.show(CREW, blocked)
        self.run_pass()
        self.assertEqual(self.keys(), [], "digitou numa sessão que não está ociosa")
        self.assertTrue(self.read(CREW), "o vigia nem leu o pane: o teste passaria sem ele")
        self.assertIn(CREW, self.log())  # a decisão «espera» fica no log
        self.show(CREW, DOWN + box())  # o turno acabou / o diálogo fechou / o rascunho foi enviado
        self.run_pass()
        self.assertEqual([k[1:] for k in self.keys()], TYPED, "na passada seguinte, ociosa, digita")

    def test_busy_session_waits_for_the_next_pass(self):
        self.blocked_then_released(DOWN + "✻ Pensando… (12s · esc to interrupt)\n" + box(busy=True))

    def test_open_dialog_is_never_typed_into(self):
        self.blocked_then_released(DOWN + DIALOG)

    def test_open_dialog_without_a_cursor_line_is_never_typed_into(self):
        self.blocked_then_released(DOWN + box() + DIALOG_PLAIN)

    def test_text_in_the_input_box_is_never_typed_over(self):
        self.blocked_then_released(DOWN + box("vamos executar as be"))

    def test_session_that_is_connected_again_is_left_alone(self):
        for pane in (DOWN + ACTIVE + "\n\n" + box(), DOWN + box(rc=True)):  # a linha «is active» depois da queda; o indicador do rodapé
            self.show(CREW, pane)
            self.run_pass()
            self.assertEqual(self.keys(), [], pane)
            self.assertTrue(self.read(CREW))

    def test_one_typing_per_disconnection_and_a_new_disconnection_types_again(self):
        self.show(CREW, DOWN + box())
        self.run_pass()
        self.assertEqual(len(self.keys()), 2)
        self.run_pass()  # o Remote Control não voltou: a MESMA desconexão não é digitada de novo
        self.run_pass()
        self.assertEqual(len(self.keys()), 2)
        self.show(CREW, DOWN + box() + ACTIVE + "\n\n")  # voltou
        self.run_pass()
        self.assertEqual(len(self.keys()), 2)
        self.show(CREW, DOWN + box() + ACTIVE + "\n\n" + DOWN + box())  # nova troca de conta: nova desconexão
        self.run_pass()
        self.assertEqual([k[1:] for k in self.keys()], TYPED * 2)


if __name__ == "__main__":
    unittest.main()
