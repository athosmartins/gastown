"""ga-1dd5hvr: a rodada do launchd (SEM --json) tem de dizer que o estado anterior estava ilegível. É o teste que REPRODUZ o bug, travado antes do conserto (docs/runbooks/repro-lock.md): este arquivo não muda, mais casos vão em OUTRO arquivo (test_production_checkin.py).

Contents
  O defeito · O que cada teste trava · Rodar

O DEFEITO  RARO que o gate achou em ga-nx5cqvk.4.1: um .gc/production-checkin/state.json torto ou editado à mão é lido como «sem estado» (`carregar_estado` devolve {} e uma nota), mas a nota só ia para o JSON de `--json`. O launchd roda SEM `--json`: imprimia só «ok», e a cadência, os cooldowns dos avisos, a bead pendente e a hora examinada voltavam ao início em silêncio (e o arquivo era reescrito, sem deixar pista).
O QUE CADA TESTE TRAVA  (1) estado ilegível, de qualquer forma (JSON torto, arquivo vazio, JSON que não é objeto): a rodada sem `--json` diz isso no stderr e segue com exit 0. (2) estado ausente (a 1ª rodada) e (3) estado lido NÃO fazem barulho: «ausente» e «ilegível» são estados diferentes, e avisar a cada tick de 5 min seria um alarme que ninguém lê.
Rodar: `python3 -B -I .gascity-gastown-hq/scripts/test_production_checkin_estado_ilegivel.py`.
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "production-checkin.py")

# funil falso e SAUDÁVEL: uma hora completa com mergeadas e fila boas, sem `recursos` (máquina = não medido). Nenhuma regra dá anomalia, então a rodada não chama bd nem notify.
FUNIL = {"versao": 1, "dias": [], "horas": [{"hora": "2026-12-18T15", "parcial": False, "decorrido": 1.0,
                                              "mergeadas": {"valor": 8, "meta": 1, "status": "ok"}, "fila": {"valor": 88, "meta": 1, "status": "ok"}}]}
FUNIL_FALSO = "import sys\nsys.stdout.write(%r)\n" % json.dumps(FUNIL)
# bd e notify FALSOS: uma rodada saudável não chama nenhum. Se chamar, fica registrado e o teste reprova; e nada sai de verdade pelo notify do Athos.
FALSO = """#!/bin/sh
echo "$0 $*" >> "$PCI_TEST_DIR/chamadas.log"
exit 99
"""

ESTADOS_ILEGIVEIS = (
    ("JSON torto", "{torto"),
    ("arquivo vazio", ""),
    ("JSON que é lista", "[]"),
    ("JSON null", "null"),
    ("JSON que é número", "42"),
)


class EstadoIlegivelNoQueOLaunchdRegistra(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = self.tmp.name
        self.st = os.path.join(self.d, "st")
        for nome, txt in (("bd", FALSO), ("notify", FALSO), ("funil.py", FUNIL_FALSO)):
            with open(os.path.join(self.d, nome), "w") as f:
                f.write(txt)
            os.chmod(os.path.join(self.d, nome), 0o755)
        self.env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": self.d, "GC_CITY_PATH": self.d, "PCI_TEST_DIR": self.d,
            "PCI_BD": os.path.join(self.d, "bd"), "PCI_NOTIFY": os.path.join(self.d, "notify"), "PCI_FUNNEL": os.path.join(self.d, "funil.py"),
            "PCI_STATE_DIR": self.st, "PCI_PACE_FILE": os.path.join(self.d, "pace.json"), "PCI_DISK_FREE_GB": "400",
        }

    def rodar(self, *args):
        """como o launchd roda: o script real num subprocesso, SEM --json. -> (rc, stdout, stderr)."""
        p = subprocess.run([sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True, env=self.env, timeout=120)
        return p.returncode, p.stdout, p.stderr

    def chamadas(self):
        # vazio (nenhuma chamada: o arquivo nem existe) → []; falhou/ilegível (qualquer outro erro de leitura) → estoura: o teste reprova em vez de contar «nenhuma chamada»
        try:
            with open(os.path.join(self.d, "chamadas.log")) as f:
                return f.read().splitlines()
        except FileNotFoundError:
            return []

    def escrever_estado(self, texto):
        os.makedirs(self.st, exist_ok=True)
        with open(os.path.join(self.st, "state.json"), "w") as f:
            f.write(texto)

    def test_estado_ilegivel_e_dito_no_stderr_da_rodada_sem_json(self):
        for nome, texto in ESTADOS_ILEGIVEIS:
            with self.subTest(estado=nome):
                self.escrever_estado(texto)
                rc, out, err = self.rodar()
                self.assertEqual(rc, 0, err)  # o estado que recomeça do zero não é falha da rodada: ela mede e segue
                self.assertTrue(out.startswith("production-checkin:"), out)
                self.assertIn("estado anterior ilegível", err)
                self.assertIn("recomeçou do zero", err)
                self.assertNotIn("Traceback", err)
                self.assertEqual(self.chamadas(), [])  # a produção saudável não acorda ninguém, nem com o estado perdido

    def test_primeira_rodada_sem_arquivo_de_estado_nao_faz_barulho(self):
        rc, out, err = self.rodar()
        self.assertEqual(rc, 0, err)
        self.assertEqual(err, "")  # estado AUSENTE é a 1ª rodada, não «ilegível»
        self.assertEqual(self.chamadas(), [])

    def test_estado_lido_nao_faz_barulho_nos_ticks_seguintes(self):
        self.assertEqual(self.rodar()[0], 0)  # a 1ª rodada grava o estado
        rc, out, err = self.rodar()  # o tick de 5 min seguinte: lê o estado e vê que ainda não é a hora
        self.assertEqual(rc, 0, err)
        self.assertEqual(err, "")
        self.assertIn("ainda não é a hora", out)  # prova que o estado foi LIDO e honrado, não recomeçado
        self.assertEqual(self.chamadas(), [])


if __name__ == "__main__":
    unittest.main(verbosity=1)
