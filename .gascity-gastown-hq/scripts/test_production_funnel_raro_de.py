"""ga-dnap4dj.2 (fatia 3 da ga-dnap4dj, decisão do Athos 11/12): conserto de achado raro (rótulo `raro-de:*` na bead mergeada) conta À PARTE, fora da meta de 160 mergeadas/dia.

Hoje o indicador 1 do funil (`mergeadas`) conta todo veredito PASS do gate: 57 das 69 aprovadas de 11/12 eram conserto raro e a meta de 160 era «cumprida» com trabalho que ninguém pediu. O contrato novo, na célula `mergeadas` de cada
dia e de cada hora: `valor` = só as que NÃO são conserto raro (é ele que a meta de 160 compara), `raros` = os consertos raro-de:* (o «+M consertos de achado raro»), `rotulo_ilegivel` = as mergeadas cujo rótulo não deu para
ler. TRÊS estados, nunca dois: ilegível NÃO vira «não é raro» (não entra no valor) e NÃO some (entra na linha própria); bead sem a chave `labels` é «sem nenhum rótulo» (o `bd` a omite quando não há), não ilegível.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_raro_de.py`. Casos extras vão em OUTRO arquivo.
"""
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, T, V, W, J  # noqa: E402

INI = M._utc("2026-12-06T15:00:00Z")  # 12:00 locais do dia 06/12 (o `T` do harness é 19:14 locais: o dia está a 80% e a meta esperada passa de 128)


def row(b, labels=None, **k):
    r = {"id": b, "status": "open"}
    if labels is not None:  # None = sem a chave `labels` (o bd a omite quando a bead não tem rótulo nenhum)
        r["labels"] = labels
    r.update(k)
    return r


def merge(b, i, run=None, **k):
    return V(M.iso(INI + 60 * i), b, "PASS", run or "run-%s-%d" % (b, i), **k)


class TestRaroFicaForaDaMeta(Mundo):
    def mundo(self, gate, hq):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join([J("2026-12-03T12:00:00Z", "gate_lane", x=1)] + gate) + "\n")
        W(self.d + "/beads.json", json.dumps({self.city: hq, self.city + "/wa": []}))

    def merges_e_beads(self, normais, raros):
        ids = ["ga-m%03d" % i for i in range(normais)] + ["ga-r%03d" % i for i in range(raros)]
        gate = [merge(b, i) for i, b in enumerate(ids)]
        hq = [row(b, ["exec:auto", "story:approved"] if b.startswith("ga-m") else ["exec:auto", "raro-de:gate-fonte-%s" % b[-3:]]) for b in ids]
        return gate, hq

    def merg(self, cel):
        return {k: cel.get(k) for k in ("valor", "raros", "rotulo_ilegivel")}

    def test_10_mergeadas_e_4_consertos_raro_mostram_10_mais_4_no_dia_e_na_hora(self):
        gate, hq = self.merges_e_beads(10, 4)
        self.mundo(gate, hq)
        rel = self.rel(dias=2, horas=10)
        self.assertEqual(self.merg(self.dia(rel, "2026-12-06")["mergeadas"]), {"valor": 10, "raros": 4, "rotulo_ilegivel": 0})
        h = next(r for r in rel["horas"] if r["hora"] == "2026-12-06T12")  # as 14 estão entre 12:00 e 12:13 locais
        self.assertEqual(self.merg(h["mergeadas"]), {"valor": 10, "raros": 4, "rotulo_ilegivel": 0})

    def test_a_linha_do_placar_diz_10_e_o_mais_4_a_parte(self):
        gate, hq = self.merges_e_beads(10, 4)
        self.mundo(gate, hq)
        linha = M.linha_placar(self.rel(dias=2, horas=3))
        self.assertIn("merge 10/160", linha)
        self.assertIn("(+4 consertos de achado raro)", linha)
        self.assertNotIn("rótulo ilegível", linha)  # nenhum ilegível: a linha própria não aparece

    def test_a_meta_de_160_compara_so_o_N_e_nao_o_N_mais_os_raros(self):
        gate, hq = self.merges_e_beads(10, 200)  # 210 aprovadas: antes do conserto a célula dizia 210 e ia a verde
        self.mundo(gate, hq)
        cel = self.dia(self.rel(dias=2, horas=3), "2026-12-06")["mergeadas"]
        self.assertEqual(self.merg(cel), {"valor": 10, "raros": 200, "rotulo_ilegivel": 0})
        self.assertEqual(cel["status"], "vermelho")  # 10 de ~128 esperados até agora

    def test_rotulo_ilegivel_nao_vira_nao_raro_nem_some_da_conta(self):
        gate = [merge(b, i) for i, b in enumerate(["ga-ok1", "ga-ok2", "ga-sem", "ga-raro", "ga-nao-voltou", "ga-str", "ga-lixo"])] + [merge("", 7, run="run-sem-id")]
        hq = [row("ga-ok1", ["exec:auto"]), row("ga-ok2", ["story:approved"]),
              row("ga-sem"),                                              # sem a chave `labels`: bead sem rótulo nenhum, NÃO é ilegível
              row("ga-raro", ["raro-de:gate-fonte"]),
              row("ga-str", "raro-de:gate-fonte"),                        # `labels` que não é lista
              row("ga-lixo", ["raro-de:gate-fonte", 7])]                  # lista com elemento que não é texto
        # ga-nao-voltou: o bd não devolveu a bead · a 8ª merge não traz id de bead que o bd aceite
        self.mundo(gate, hq)
        cel = self.dia(self.rel(dias=2, horas=3), "2026-12-06")["mergeadas"]
        self.assertEqual(self.merg(cel), {"valor": 3, "raros": 1, "rotulo_ilegivel": 4})
        self.assertEqual(cel["valor"] + cel["raros"] + cel["rotulo_ilegivel"], 8)  # nenhuma merge some: 8 veredictos PASS = 3 + 1 + 4

    def test_mais_de_10_por_cento_ilegivel_tira_o_status_e_a_linha_do_placar_diz_quantas(self):
        gate = [merge(b, i) for i, b in enumerate(["ga-a", "ga-b", "ga-c", "ga-d"])]
        self.mundo(gate, [row("ga-a"), row("ga-b")])  # ga-c e ga-d o bd não devolveu
        rel = self.rel(dias=2, horas=3)
        cel = self.dia(rel, "2026-12-06")["mergeadas"]
        self.assertEqual((cel["valor"], cel["rotulo_ilegivel"], cel["status"]), (2, 2, None))
        self.assertIn("rótulo ilegível: 2", M.linha_placar(rel))

    def test_nenhum_rotulo_lido_e_nao_medido_nunca_zero_mergeadas(self):
        gate, hq = self.merges_e_beads(3, 0)
        self.mundo(gate, [])  # o bd responde, mas nenhuma das 3 voltou: ninguém foi classificado
        cel = self.dia(self.rel(dias=2, horas=3), "2026-12-06")["mergeadas"]
        self.assertIsNone(cel["valor"])
        self.assertEqual((cel["raros"], cel["rotulo_ilegivel"]), (0, 3))
        self.assertTrue(cel.get("nota"))

    def test_o_mesmo_conserto_raro_mergeado_duas_vezes_conta_duas_vezes_a_parte(self):
        gate = [merge("ga-n", 0), merge("ga-r", 1, run="run-r1"), merge("ga-r", 2, run="run-r2")]
        self.mundo(gate, [row("ga-n"), row("ga-r", ["raro-de:gate-fonte"])])
        cel = self.dia(self.rel(dias=2, horas=3), "2026-12-06")["mergeadas"]
        self.assertEqual(self.merg(cel), {"valor": 1, "raros": 2, "rotulo_ilegivel": 0})  # o indicador 1 sempre contou cada PASS


if __name__ == "__main__":
    unittest.main()
