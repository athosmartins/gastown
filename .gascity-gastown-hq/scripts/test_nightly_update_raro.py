#!/usr/bin/env -S python3 -I
"""test_nightly_update_raro.py — os 7 achados RARO que o gate abriu em ga-3gh8dx7.1 (bead ga-a32iyof): um caso por achado, e cada um REPROVA no código de antes do conserto (trava de teste: este arquivo não muda; casos novos vão em OUTRO arquivo).

Contents
  Casos · Como roda

CASOS  1) quebra NOVA escondida atrás de uma que já havia (a fumaça se compara por NOME de passo) · 2) rede fora na fumaça depois de um upgrade BOM do gh (+ controle: gh que quebra de verdade volta atrás) · 3) a fumaça roda o binário sob o prefixo do brew, não o 1º do PATH · 4) --dry-run não leva o state.json torto embora · 5) os holds são gravados ANTES do log e da linha da manhã · 6) brew que não roda = error, nunca absent · 7) linha de ferramenta perdida no caminho = error.
Como roda: `python3 -I scripts/test_nightly_update_raro.py [Classe.teste ...]` (NU_SCRIPT troca o alvo; o arnês e o stub do brew são os de test_nightly_update.py).
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import sys
import unittest
import unittest.mock

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no caminho de import
from test_nightly_update import NIGHT, Base, load_module, put  # noqa: E402

# smokestep <passo> <ferramenta>: falha SEMPRE se $ST/fail/<passo> existe, e só depois do upgrade se $ST/fail_after/<passo> existe
SMOKESTEP = r'''#!/bin/sh
[ -e "$ST/fail/$1" ] && exit 1
[ -e "$ST/fail_after/$1" ] && [ -e "$ST/upgraded/$2" ] && exit 1
exit 0
'''
# gh de mentira: `auth status` precisa de rede (cai com net_down_after_upgrade), `auth token` e `--version` não; `auth token` imprime um "token"
GH = r'''#!/bin/sh
after=; [ -e "$ST/upgraded/gh" ] && after=1
case "$1" in
  --version) [ -n "$after" ] && [ -e "$ST/gh_broken_after_upgrade" ] && exit 1; exit 0;;
  auth)
    case "$2" in
      token) echo TOKEN-FALSO-DO-TESTE; exit 0;;
      status) [ -n "$after" ] && [ -e "$ST/net_down_after_upgrade" ] && { echo "error connecting to api.github.com" >&2; exit 1; }; exit 0;;
    esac;;
esac
exit 0
'''


class RaroCases(Base):
    def manifest_of(self, *items: dict) -> None:
        put(os.path.join(self.T, "manifest.json"), json.dumps({"brew": list(items)}), 0o644)

    def outputs(self, r) -> str:
        """tudo o que o job deixou escrito (stdout, stderr, log, linha da manhã, estado): para provar que um segredo não foi parar em nenhum"""
        files = [os.path.join(self.out, n) for n in ("nightly-update.jsonl", "morning-line.txt", "state.json")]
        return "\n".join([r.stdout, r.stderr] + [open(p).read() for p in files if os.path.exists(p)])

    # ---- 1) smoke result is aggregated before comparing
    def test_a_new_break_hidden_behind_a_failure_that_was_already_there_is_rolled_back(self):
        put(os.path.join(self.bin, "smokestep"), SMOKESTEP)
        self.manifest_of({"name": "gh", "smoke": [["smokestep", "bin", "gh"], ["smokestep", "auth", "gh"]]})
        self.brew("gh", "2.100", "2.106")
        self.flag("fail/auth")  # o passo `auth` já falhava ANTES da atualização (token inválido)
        self.flag("fail_after/bin")  # e a atualização quebra o passo `bin`, que ia bem
        self.flag("link_heals")  # religar a versão antiga desfaz o estrago do `bin`
        r = self.run_nu()
        self.assertEqual(r.returncode, 0, r.stderr)
        row = self.rows()["gh"]
        self.assertEqual((row["smoke_before"], row["smoke_after"]), ("fail", "fail"))
        self.assertEqual(row["status"], "rolled_back", "um passo NOVO quebrou: não é «já falhava antes»")
        self.assertEqual(self.linked("gh"), "2.100")
        self.assertEqual(self.state()["holds"], {"mini64:gh": "2.106"})

    # ---- 2) a transient network error in `gh auth status` is a hard fail
    def test_network_down_in_the_smoke_after_a_good_upgrade_does_not_roll_gh_back(self):
        put(os.path.join(self.bin, "gh"), GH)
        self.brew("gh", "2.100", "2.106")
        self.flag("net_down_after_upgrade")  # a rede cai justo na fumaça de depois
        self.flag("link_heals")  # e já voltou quando o brew religar a versão antiga
        r = self.run_nu(extra={"NU_MANIFEST": ""})  # o manifest PADRÃO do job
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "updated", "o gh novo é bom: rede fora não é defeito da atualização")
        self.assertEqual(self.linked("gh"), "2.106")
        self.assertEqual(self.state()["holds"], {}, "não retém uma versão boa")
        self.assertNotIn("TOKEN-FALSO-DO-TESTE", self.outputs(r), "a saída de `gh auth token` é segredo: só o rc conta")

    def test_a_gh_that_really_breaks_after_the_upgrade_is_still_rolled_back(self):  # controle: a fumaça sem rede continua pegando binário quebrado
        put(os.path.join(self.bin, "gh"), GH)
        self.brew("gh", "2.100", "2.106")
        self.flag("gh_broken_after_upgrade")
        self.flag("link_heals")
        self.run_nu(extra={"NU_MANIFEST": ""})
        self.assertEqual(self.status("gh"), "rolled_back")
        self.assertEqual(self.linked("gh"), "2.100")

    # ---- 3) the smoke runs commands by bare name, so a binary earlier on the PATH wins
    def test_smoke_runs_the_binary_under_the_brew_prefix_even_with_another_one_first_on_the_path(self):
        decoy = os.path.join(self.T, "usr-bin")
        put(os.path.join(decoy, "smokebrew"), "#!/bin/sh\nexit 0\n")  # como o /usr/bin/git da Apple: passa sempre e não é o keg
        self.brew("gh", "2.100", "2.106", bad="2.106")  # o keg novo está quebrado
        r = self.run_nu(extra={"PATH": f"{decoy}:{self.bin}:/usr/bin:/bin"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.status("gh"), "rolled_back", "a fumaça passou pelo binário do PATH, não pelo do keg")
        self.assertEqual(self.linked("gh"), "2.100")

    # ---- 4) --dry-run mutates state
    def test_dry_run_leaves_a_corrupt_state_where_it_is_so_the_next_real_run_still_warns(self):
        self.brew("gh", "2.100", "2.106")
        torto = os.path.join(self.out, "state.json")
        put(torto, "{ isto nao e json", 0o644)
        r = self.run_nu("--dry-run")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(os.path.exists(torto), "o ensaio levou o state.json embora")
        self.assertFalse(os.path.exists(torto + ".corrupt"), "o ensaio renomeou o state.json")
        self.assertIn("ilegível", r.stderr, "o ensaio tem de avisar")
        r = self.run_nu()  # a rodada de verdade ainda vê o alarme
        self.assertIn("ilegível", r.stderr)
        self.assertIn("isto nao e json", open(torto + ".corrupt").read())

    # ---- 5) state.json (the holds) is written LAST
    def hold_survives_a_failed_write_of(self, blocker: str) -> None:
        self.brew("gh", "2.100", "2.106", bad="2.106")
        os.makedirs(os.path.join(self.out, blocker))  # um DIRETÓRIO onde o job quer abrir um arquivo: a escrita falha
        r = self.run_nu()
        self.assertEqual(r.returncode, 1, "a falha de escrita tem de ser alta")
        self.assertIn("RODADA CEGA", r.stderr)
        self.assertEqual(self.state().get("holds"), {"mini64:gh": "2.106"}, f"sem escrever {blocker} o job voltou atrás e NÃO reteve a versão ruim: a noite seguinte reinstala")

    def test_holds_are_written_even_when_the_log_cannot_be(self):
        self.hold_survives_a_failed_write_of("nightly-update.jsonl")

    def test_holds_are_written_even_when_the_morning_line_cannot_be(self):
        self.hold_survives_a_failed_write_of("morning-line.txt")

    # ---- 6) `brew list` failing with OSError is read as an empty list
    def test_a_brew_that_does_not_run_makes_every_tool_an_error_never_absent(self):
        ns = load_module()
        gone = ns["R"](None, "", "FileNotFoundError: brew", "oserror")  # nenhum comando do brew roda: ele não está na máquina
        ns["sh"] = lambda argv, **kw: gone
        cfg = {"host": "mini64", "now": NIGHT, "manifest_path": os.path.join(self.T, "manifest.json"), "min_free_gb": 0.001}
        self.addCleanup(os.environ.__setitem__, "PATH", os.environ["PATH"])  # o worker mexe no PATH do processo
        out = io.StringIO()
        with unittest.mock.patch.object(sys, "stdin", io.StringIO("\n" + json.dumps(cfg) + "\n")), contextlib.redirect_stdout(out):
            ns["worker"]()
        got = {x["tool"]: x["status"] for x in ns["read_rows"](out.getvalue())[0]}
        self.assertEqual(got, {"gh": "error", "jq": "error"}, "o manifest tem lista brew, então a máquina deveria ter brew: «ausente» esconde o defeito")

    # ---- 7) read_rows skips a torn @@NU@@ line and nobody compares the rows with the manifest
    def test_a_tool_row_lost_on_the_way_is_an_error_not_a_silent_ok(self):
        ns = load_module()

        def feed(*lines: str) -> dict:
            text = "".join(ns["MARK"] + ln + "\n" for ln in lines)
            ns["sh"] = lambda argv, **kw: ns["R"](0, text, "", "")
            return ns["run_machine"]("mini64", {"manifest_path": os.path.join(self.T, "manifest.json")})

        start, end = json.dumps({"machine": True, "status": "start"}), json.dumps({"machine": True, "status": "end"})
        gh = json.dumps({"tool": "gh", "kind": "brew", "status": "updated", "before": "2.100", "after": "2.106"})
        jq = json.dumps({"tool": "jq", "kind": "brew", "status": "current"})
        res = feed(start, gh, jq[:20], end)  # a linha do jq chegou cortada
        self.assertEqual({x["tool"]: x["status"] for x in res["rows"]}, {"gh": "updated", "jq": "error"}, "a linha do jq se perdeu e a máquina ficou ok com uma ferramenta a menos")
        self.assertIn("defeito: mini64/jq", ns["morning_line"]([res], "2026-12-09"))
        res = feed(start, gh, jq, end)  # controle: nada se perdeu
        self.assertEqual({x["tool"]: x["status"] for x in res["rows"]}, {"gh": "updated", "jq": "current"})


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    mod = sys.modules[__name__]
    suite = unittest.defaultTestLoader.loadTestsFromNames(names, mod) if names else unittest.defaultTestLoader.loadTestsFromModule(mod)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
