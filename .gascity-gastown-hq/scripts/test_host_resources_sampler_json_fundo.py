"""wa-4ze9a5 (raro do gate de wa-v24hdn): JSON aninhado fundo demais derrubava o amostrador de CPU/RAM (`host-resources-sampler.py`).

`json.load`/`json.loads` num texto de milhares de níveis não levanta `ValueError`: levanta `RecursionError` (é `RuntimeError`; é a lição do wa-0wdqt8, que o `production-funnel.py` já resolveu com `JSON_RUIM`).
As DUAS leituras de JSON do amostrador pegavam só `ValueError`: `ciclo()` lê a `.gc/session-ssh.json` (editada à mão) e `girar()` relê cada linha do `.gc/host-resources.jsonl`. Com aninhamento
absurdo a exceção subia até o `catch-all` do `main`: exit 3 «job falhou: erro interno», nenhuma linha gravada naquela rodada (`ciclo`) ou rotação pulada depois da linha já gravada (`girar`).
O contrato é o de sempre: o que não se consegue ler é «sem leitura» (config ilegível → só o mini local + `nota`; linha ilegível → sai do arquivo como a linha truncada), nunca um crash.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_host_resources_sampler_json_fundo.py`. Casos extras vão em OUTRO arquivo.
"""
import contextlib
import io
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_host_resources_sampler import Ciclo, H, S  # noqa: E402
from test_production_funnel import W  # noqa: E402

N = 1_000_000                          # níveis: passa de qualquer limite de pilha do CPython (o corpo nunca vai na mensagem de falha: 2 MB)
FUNDO = "[" * N + "]" * N              # JSON válido na gramática, fundo demais para o decodificador
FUNDO_OBJ = '{"a":' * N + "1" + "}" * N


class TestPremissa(unittest.TestCase):
    def test_o_texto_de_teste_estoura_a_pilha_do_decodificador(self):
        # a premissa de todos os casos: é RecursionError e NÃO ValueError (se um dia o CPython passar a levantar ValueError, o conserto vira letra morta e este teste avisa)
        for corpo in (FUNDO, FUNDO_OBJ):
            with self.assertRaises(RecursionError):
                json.loads(corpo)
        self.assertFalse(issubclass(RecursionError, ValueError))


class TestConfigDosHostsComJsonFundo(Ciclo):
    def saida(self):
        buf, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(err):
            rc = S.main(["--city", self.city, "--agora", "2026-12-06T22:14:00Z"], rodar=self.rodar())
        return rc, buf.getvalue(), err.getvalue()

    def test_ciclo_mede_so_o_local_e_diz_por_que_nunca_levanta(self):
        for corpo in (FUNDO, FUNDO_OBJ, '{"hosts":' + FUNDO + "}"):
            W(self.city + "/.gc/session-ssh.json", corpo)
            rec = S.ciclo(self.city, 1000, self.rodar())
            self.assertEqual(list(rec["hosts"]), ["mini64"])
            self.assertEqual(rec["hosts"]["mini64"], {"cpu": 14.0, "ram": 59.0})   # o que se mediu está medido; o resto fica SEM registro, nunca com 0
            self.assertIn("config dos hosts ilegível", rec["nota"])

    def test_o_job_grava_a_linha_e_diz_parcial_em_vez_de_cair_com_exit_3(self):
        W(self.city + "/.gc/session-ssh.json", FUNDO)
        rc, saida, erro = self.saida()
        self.assertEqual((rc, erro), (0, ""))   # PARCIAL não é falha do job: o mini local foi medido e está gravado
        self.assertTrue(saida.startswith("host-resources-sampler: PARCIAL"), saida)
        self.assertIn("config dos hosts ilegível", saida)
        with open(self.out, encoding="utf-8") as fh:
            linhas = [json.loads(x) for x in fh if x.strip()]
        self.assertEqual(len(linhas), 1)
        self.assertEqual(list(linhas[0]["hosts"]), ["mini64"])
        self.assertIn("config dos hosts ilegível", linhas[0]["nota"])


class TestRotacaoComLinhaDeJsonFundo(unittest.TestCase):
    AGORA = H("2026-12-06T22:14:00Z")

    def setUp(self):
        import tempfile
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.p = tmp.name + "/host-resources.jsonl"

    def linha(self, ts):
        return json.dumps({"v": 1, "ts": ts, "hosts": {"mini64": {"cpu": 1.0, "ram": 2.0}}})

    def escreve(self, *linhas):
        with open(self.p, "w", encoding="utf-8") as fh:
            fh.write("\n".join(linhas) + "\n")

    def le(self):
        with open(self.p, encoding="utf-8") as fh:
            return fh.read().splitlines()

    def test_linha_funda_sai_como_a_corrompida_e_as_boas_ficam(self):
        boa1, boa2 = self.linha(self.AGORA), self.linha(self.AGORA - 60)
        for funda in (FUNDO, FUNDO_OBJ):
            self.escreve(boa1, funda, boa2)
            S.girar(self.p, self.AGORA, forcar=True)   # não levanta: a rotação nunca derruba o job
            self.assertEqual(self.le(), [boa1, boa2])

    def test_o_job_gira_o_arquivo_mesmo_com_uma_linha_funda_nele(self):
        # o arquivo passa de CHECA_BYTES sozinho (a linha funda tem 2 MB), então a rodada relê e gira sem `forcar`
        import tempfile
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        out = tmp.name + "/.gc/host-resources.jsonl"
        antiga = self.linha(self.AGORA - 3 * 86400)   # anterior a ontem: a rotação a larga
        W(out, "\n".join([antiga, FUNDO, self.linha(self.AGORA - 60)]) + "\n")
        W(tmp.name + "/.gc/session-ssh.json", "{}")
        buf, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(err):
            rc = S.main(["--city", tmp.name, "--agora", "2026-12-06T22:14:00Z"], rodar=lambda argv, entrada, prazo: (0, "os=Darwin\niostat= 8  6 86   2.10   2.40   2.60\nmemfree=41\n", ""))
        self.assertEqual((rc, err.getvalue()), (0, ""))
        with open(out, encoding="utf-8") as fh:
            ts = [json.loads(x)["ts"] for x in fh if x.strip()]
        self.assertEqual(len(ts), 2)                       # a de 3 dias atrás e a funda saíram; ficam a de 1 min atrás e a desta rodada
        self.assertEqual(ts[0], self.AGORA - 60)
        self.assertEqual(ts[1], int(self.AGORA))


if __name__ == "__main__":
    unittest.main()
