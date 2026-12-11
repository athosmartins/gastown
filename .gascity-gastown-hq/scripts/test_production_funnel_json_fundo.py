"""wa-0wdqt8 (raro do gate de wa-6dc94z): JSON aninhado fundo demais derrubava o funil inteiro.

`json.loads` num texto de milhares de níveis não levanta `ValueError`: levanta `RecursionError` (é `RuntimeError`, não `ValueError`; medido no Python 3.14: «Stack overflow … while decoding a JSON array»).
Todas as leituras de JSON de fora do `production-funnel.py` pegavam só `ValueError`, então um `gate` do provider, um `gc rig list`, um `bd list`, uma linha do JSONL ou a config dos hosts com
aninhamento absurdo subia como exceção até o `main` e o relatório do Painel › Funil de produção não saía. O contrato é o de sempre: o que não se consegue ler é «sem leitura» (None / nao_medido /
ilegivel), nunca um crash e nunca um número inventado. O revisor citou o `ler_freio`; a CLASSE são as seis leituras abaixo.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_json_fundo.py`. Casos extras vão em OUTRO arquivo.
"""
import json
import os
import sys
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import GATE, M, Mundo, T, V, W  # noqa: E402

N = 1_000_000                       # níveis: passa de qualquer limite de pilha do CPython (o corpo nunca vai na mensagem de falha: 2 MB)
FUNDO = "[" * N + "]" * N           # JSON válido na gramática, fundo demais para o decodificador


class TestJsonFundoNaoDerrubaOFunil(Mundo):
    def cfg_hosts(self, hosts):
        W(self.city + "/.gc/session-ssh.json", json.dumps({"hosts": hosts}))

    def merges(self):
        return {"ga-a": (T - 6 * 3600, "gascity"), "ga-b": (T - 4 * 3600, "gascity")}

    def test_o_texto_de_teste_estoura_a_pilha_do_decodificador(self):
        # a premissa de todos os casos: é RecursionError e NÃO ValueError (se um dia o CPython passar a levantar ValueError, o conserto vira letra morta e este teste avisa)
        with self.assertRaises(RecursionError):
            json.loads(FUNDO)
        self.assertFalse(issubclass(RecursionError, ValueError))

    def test_freio_com_json_fundo_e_veredito_nao_lido_e_nao_decide_nem_aberto_nem_fechado(self):
        for rc in (0, 1):
            with mock.patch.object(M, "run", return_value=(rc, FUNDO)):
                self.assertEqual(M.ler_freio(self.city, "srv"), (None, "gate sem veredito legível (rc %d)" % rc), "rc %d" % rc)

    def test_host_sem_sessao_com_freio_de_json_fundo_e_nao_medido_e_nao_zero_por_cento(self):
        self.cfg_hosts({"srv": {"cap": 4}})
        with mock.patch.object(M, "run", side_effect=[(0, ""), (0, FUNDO)]):   # 0 sessões vivas e o `gate` com o JSON fundo: não se sabe se está ocioso
            v = M.ler_vagas(self.city, T)["srv"]
        self.assertEqual((v["estado"], v["cap"]), ("nao_medido", 4))
        self.assertNotIn("pct", v)
        self.assertIn("gate sem veredito legível (rc 0)", v["nota"])

    def test_objeto_json_fundo_vira_ilegivel_nunca_dicionario(self):
        for corpo in (FUNDO, '{"a":' * N + "1" + "}" * N):   # lista e objeto fundos
            self.assertIsNone(M._json(corpo))

    def test_linha_do_jsonl_do_gate_com_json_fundo_e_contada_como_ilegivel_e_o_resto_segue(self):
        linha_funda = "[" * N + '"guard_queued"' + "]" * N   # tem a palavra-chave: não pode ser omitida, tem de entrar em `ilegiveis`
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join([GATE[0], linha_funda, V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r2")]) + "\n")
        f = M.ler_gate(self.city + "/.gc/quality-gate.jsonl")
        self.assertEqual((f.estado, f.ilegiveis, [k for _, k, _ in f.ev]), ("ok", 1, ["veredito"]))

    def test_gc_rig_list_com_json_fundo_deixa_so_o_hq_e_diz_por_que(self):
        with mock.patch.object(M, "GC_BIN", self.fake("gc2", "sys.stdout.write('[' * %d + ']' * %d)\n" % (N, N))):
            res, nota = M.ler_entrega(self.city, {"ga-b": (T - 4 * 3600, "gascity"), "wa-z": (T - 4 * 3600, "whatsapp_automation")}, T)
        self.assertEqual(res, {"ga-b": "atrasada"})
        self.assertIn("gc rig list sem resposta válida (rc 0)", nota)

    def test_bd_list_com_json_fundo_deixa_o_rig_sem_leitura_nunca_no_prazo(self):
        with mock.patch.object(M, "BD_BIN", self.fake("bd2", "sys.stdout.write('[' * %d + ']' * %d)\n" % (N, N))):
            self.assertEqual(M.ler_entrega(self.city, self.merges(), T), ({}, None))

    def test_config_dos_hosts_com_json_fundo_e_nao_medida_nunca_zero_vagas(self):
        W(self.city + "/.gc/session-ssh.json", FUNDO)
        v = M.ler_vagas(self.city, T)
        self.assertEqual(list(v), ["_config"])
        self.assertEqual(v["_config"]["estado"], "nao_medido")

    def test_config_dos_hosts_com_json_fundo_no_amostrador_cai_nos_hosts_registrados_e_diz_por_que(self):
        W(self.city + "/.gc/session-ssh.json", FUNDO)
        rel = M.ler_recursos(self.city, T)
        self.assertIn("config dos hosts ilegível", rel["nota"])
        self.assertEqual(list(rel["hosts"]), [M.LOCAL_HOST])   # sem a lista dos configurados, só o mini local


if __name__ == "__main__":
    unittest.main()
