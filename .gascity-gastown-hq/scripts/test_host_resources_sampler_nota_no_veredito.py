"""wa-v24hdn (raro do gate de wa-l2qcy7.1): config dos hosts ilegível → o amostrador mede só o mini local e a saída do job dizia «OK 1/1» (exit 0).

`ciclo` já guardava o motivo em `rec["nota"]` («config dos hosts ilegível: <caminho>»), mas só no jsonl: o `veredito` (a linha que o job imprime e o launchd loga) lia só `hosts` e, com o mini local
medido, dizia «OK 1/1» — a leitura de uma máquina só se passava pela leitura das quatro. O contrato do job é o de sempre: a PRIMEIRA palavra da linha é o veredito (OK / PARCIAL), e o que ficou sem
medida aparece nela. PARCIAL sai com 0 (um host calado é normal: o MBP dorme); «job falhou» continua só para o caso de nenhum host medir.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_host_resources_sampler_nota_no_veredito.py`. Casos extras vão em OUTRO arquivo.
"""
import contextlib
import io
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_host_resources_sampler import Ciclo, S  # noqa: E402
from test_production_funnel import W  # noqa: E402

NOTA = "config dos hosts ilegível: /x/.gc/session-ssh.json"


class TestVereditoLeANotaDoRegistro(unittest.TestCase):
    def test_nota_do_registro_vira_parcial_com_o_motivo(self):
        rec = {"v": 1, "ts": 1000, "hosts": {"mini64": {"cpu": 14.0, "ram": 59.0}}, "nota": NOTA}
        n_ok, n, linha = S.veredito(rec)
        self.assertEqual((n_ok, n), (1, 1))   # a contagem é a dos hosts do registro: não inventa os que a config não deixou ler
        self.assertTrue(linha.startswith("PARCIAL"), linha)
        self.assertIn(NOTA, linha)

    def test_nota_e_host_calado_aparecem_os_dois(self):
        rec = {"v": 1, "ts": 1000, "hosts": {"mini64": {"cpu": 14.0, "ram": 59.0}, "mbp": {"erro": "ssh 255"}}, "nota": NOTA}
        _, _, linha = S.veredito(rec)
        self.assertTrue(linha.startswith("PARCIAL 1/2"), linha)
        self.assertIn("mbp", linha)
        self.assertIn(NOTA, linha)

    def test_registro_sem_nota_e_todos_medidos_continua_ok(self):
        rec = {"v": 1, "ts": 1000, "hosts": {"mini64": {"cpu": 14.0, "ram": 59.0}}}
        self.assertTrue(S.veredito(rec)[2].startswith("OK 1/1"))


class TestJobComConfigIlegivel(Ciclo):
    def main(self):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = S.main(["--city", self.city, "--agora", "2026-12-06T22:14:00Z"], rodar=self.rodar())
        return rc, buf.getvalue()

    def test_config_que_nao_e_json_imprime_parcial_e_sai_0(self):
        W(self.city + "/.gc/session-ssh.json", "{isto nao e json")
        rc, saida = self.main()
        self.assertEqual(rc, 0)   # PARCIAL não é falha do job: o que foi medido está gravado
        self.assertTrue(saida.startswith("host-resources-sampler: PARCIAL"), saida)
        self.assertIn("config dos hosts ilegível", saida)

    def test_config_ausente_tambem_imprime_parcial(self):
        os.remove(self.city + "/.gc/session-ssh.json")
        rc, saida = self.main()
        self.assertEqual(rc, 0)
        self.assertIn("PARCIAL", saida)
        self.assertNotIn("OK ", saida)

    def test_config_valida_sem_a_chave_hosts_e_so_o_local_e_continua_ok(self):
        # controle: «{}» é config LIDA sem hosts a medir (vazio), não config ilegível: sem nota, sem aviso
        W(self.city + "/.gc/session-ssh.json", json.dumps({}))
        rc, saida = self.main()
        self.assertEqual(rc, 0)
        self.assertIn("OK 1/1", saida)
        self.assertNotIn("PARCIAL", saida)


if __name__ == "__main__":
    unittest.main()
