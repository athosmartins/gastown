"""ga-dnap4dj.2 — bordas do rótulo `raro-de:*` no funil (os casos da reprodução travada ficam em test_production_funnel_raro_de.py; casos extras vão aqui).

Rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_raro_de_bordas.py`. Cada caso fecha uma fronteira que um mutante do conserto atravessaria sem que a reprodução reprovasse.
"""
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, T, W, J  # noqa: E402
from test_production_funnel_raro_de import merge, row  # noqa: E402


class TestBordasDoRotulo(Mundo):
    def mundo(self, gate, hq):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join([J("2026-12-03T12:00:00Z", "gate_lane", x=1)] + gate) + "\n")
        W(self.d + "/beads.json", json.dumps({self.city: hq, self.city + "/wa": []}))

    def dia_mergeadas(self):
        return self.dia(self.rel(dias=2, horas=3), "2026-12-06")["mergeadas"]

    def test_rotulo_raro_de_sem_fonte_nao_e_o_rotulo_do_guard_e_labels_null_e_ilegivel(self):
        merges = {b: (T - 3600, "gascity") for b in ("ga-vazio", "ga-null", "ga-raro", "ga-outro", "ga-prefixo")}
        W(self.d + "/beads.json", json.dumps({self.city: [row("ga-vazio", ["raro-de:"]), {"id": "ga-null", "status": "open", "labels": None}, row("ga-raro", ["x", "raro-de:y"]),
                                                          row("ga-outro", ["story:raro-de:y", "RARO-DE:y"]), row("ga-prefixo", [])], self.city + "/wa": []}))
        # `raro-de:` sem nada depois não é o rótulo (o guard exige ≥ 1 caractere); `labels: null` não é «sem rótulo» (a chave existe e não diz nada); o prefixo tem de ser o do começo, em minúsculas
        self.assertEqual(M.ler_entrega_e_rotulos(self.city, merges, T)[2],
                         {"ga-vazio": "normal", "ga-null": "ilegivel", "ga-raro": "raro", "ga-outro": "normal", "ga-prefixo": "normal"})

    def test_rig_sem_store_e_bd_que_falha_deixam_a_bead_ilegivel_nunca_normal(self):
        merges = {"ga-a": (T - 3600, "gascity"), "xx-1": (T - 3600, "rig-que-nao-existe"), "wa-z": (T - 3600, "whatsapp_automation")}
        W(self.d + "/beads.json", json.dumps({self.city: [row("ga-a", ["raro-de:y"])], self.city + "/wa": [row("wa-z")]}))
        self.assertEqual(M.ler_entrega_e_rotulos(self.city, merges, T)[2], {"ga-a": "raro", "xx-1": "ilegivel", "wa-z": "normal"})
        W(self.d + "/fake-bd", "#!/bin/sh\nexit 1\n", 0o755)  # o bd cai: nenhuma bead de nenhum rig é lida
        self.bd = self.d + "/fake-bd"
        from unittest import mock
        with mock.patch.object(M, "BD_BIN", self.bd):
            self.assertEqual(M.ler_entrega_e_rotulos(self.city, merges, T)[2], {"ga-a": "ilegivel", "xx-1": "ilegivel", "wa-z": "ilegivel"})

    def test_a_fronteira_dos_10_por_cento_ilegiveis_e_inclusiva(self):
        for k, status_none in ((1, False), (2, True)):  # 1 de 10 = 10%: ainda tem status; 2 de 10 = 20%: o valor fica, o status não
            ids = ["ga-b%d" % i for i in range(10)]
            self.mundo([merge(b, i) for i, b in enumerate(ids)], [row(b) for b in ids[k:]])
            cel = self.dia_mergeadas()
            self.assertEqual((cel["valor"], cel["rotulo_ilegivel"], cel["status"] is None), (10 - k, k, status_none), "k=%d" % k)

    def test_veredito_de_bead_sem_leitura_ou_sem_id_aceito_pelo_bd_e_ilegivel_nunca_normal(self):
        self.assertEqual(M.estado_rotulo({"bead": "ga-x"}, {}), "ilegivel")                      # valor lido: respeita
        self.assertEqual(M.estado_rotulo({"bead": "ga-x"}, {"ga-x": "raro"}), "raro")
        self.assertEqual(M.estado_rotulo({"bead": "GA X"}, {"GA X": "normal"}), "ilegivel")      # id que o bd não aceita nunca foi consultado: o `rot` não vale para ele
        self.assertEqual(M.estado_rotulo({}, {"ga-x": "normal"}), "ilegivel")

    def test_sem_raro_e_sem_ilegivel_a_linha_do_placar_fica_como_era(self):
        ids = ["ga-c1", "ga-c2"]
        self.mundo([merge(b, i) for i, b in enumerate(ids)], [row(b) for b in ids])
        linha = M.linha_placar(self.rel(dias=2, horas=3))
        self.assertIn("merge 2/160", linha)
        self.assertNotIn("consertos de achado raro", linha)
        self.assertNotIn("rótulo ilegível", linha)

    def test_fonte_do_gate_ausente_deixa_a_celula_sem_valor_sem_raros_e_sem_ilegiveis_e_com_o_motivo(self):
        os.remove(self.city + "/.gc/quality-gate.jsonl")
        cel = self.dia_mergeadas()
        self.assertEqual((cel["valor"], cel["status"], "raros" in cel, "rotulo_ilegivel" in cel), (None, None, False, False))
        self.assertIn("ausente", cel["nota"])  # o motivo da fonte, não o texto de «rótulo ilegível»

    def test_dia_sem_nenhuma_mergeada_e_zero_medido_com_raros_e_ilegiveis_zero(self):
        self.mundo([], [])
        cel = self.dia_mergeadas()
        self.assertEqual((cel["valor"], cel["raros"], cel["rotulo_ilegivel"]), (0, 0, 0))


if __name__ == "__main__":
    unittest.main()
