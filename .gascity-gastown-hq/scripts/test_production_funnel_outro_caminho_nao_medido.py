"""ga-dcjlx94 · «outro caminho» NÃO MEDIDO tem de aparecer, não sumir. Com o Pilot cobrindo o dia e o gate NÃO cobrindo, `despachadas` sai medida mas a chave `outro_caminho` some (não dá para
contar as enviadas) e `despacho_sem_bead` também não existe: o cartão desenha «despachos do Pilot» com a lista do que ficou de fora VAZIA, igual a «0 de outro caminho». Terceiro estado
(não medido) caído no segundo (0 medido), em silêncio. O conserto: o script manda o marcador explícito `outro_caminho_nao_medido`; a chave `outro_caminho` continua ausente (nunca 0).
Rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_outro_caminho_nao_medido.py`.
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, J, W  # noqa: E402

DIA = "2026-12-06"
DESPACHO = "[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-a alias=dog-remote-1 (x)"


class OutroCaminhoNaoMedido(Mundo):
    pilot = ["[2026-12-04 08:00:00] [pilot-dispatcher] === Pilot sweep start ==="]
    gate = None  # cada teste escreve o gate que quer

    def com(self, gate, pilot):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join(gate) + "\n")
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join(self.pilot + pilot) + "\n")
        return self.dia(self.rel(dias=2, horas=3), DIA)

    def sem_cobrir_o_dia(self):
        return [J("2026-12-07T09:00:00Z", "gate_lane", x=1)]  # o 1º carimbo do gate é DEPOIS do dia 06: o gate não cobre a janela

    def cobrindo_o_dia(self):
        return [J("2026-12-03T12:00:00Z", "gate_lane", x=1), J("2026-12-06T13:00:00Z", "guard_queued", bead="ga-a", marker="m")]

    def test_pilot_cobre_e_o_gate_nao_marca_o_outro_caminho_como_nao_medido(self):
        cel = self.com(self.sem_cobrir_o_dia(), [DESPACHO])["despachadas"]
        self.assertEqual(cel["valor"], 1)  # despachadas é MEDIDA: o Pilot cobre o dia
        self.assertNotIn("outro_caminho", cel)  # e a conta de «outro caminho» continua impossível: nunca 0
        self.assertIs(cel.get("outro_caminho_nao_medido"), True)  # o que faltava: o cartão precisa saber que a lista vazia é «não medido», não «0 de outro caminho»

    def test_pilot_cobre_sem_nenhum_despacho_e_o_gate_nao_cobre_tambem_marca(self):
        cel = self.com(self.sem_cobrir_o_dia(), [])["despachadas"]
        self.assertEqual(cel["valor"], 0)  # 0 medido: o Pilot cobre o dia e não despachou nada
        self.assertNotIn("outro_caminho", cel)
        self.assertIs(cel.get("outro_caminho_nao_medido"), True)

    def test_gate_que_cobre_o_dia_mede_o_outro_caminho_e_nao_marca(self):
        cel = self.com(self.cobrindo_o_dia(), [DESPACHO])["despachadas"]
        self.assertEqual((cel["valor"], cel["outro_caminho"]), (1, 0))  # 0 MEDIDO: a chave existe
        self.assertNotIn("outro_caminho_nao_medido", cel)

    def test_despacho_sem_bead_ja_explica_a_ausencia_e_nao_ganha_o_marcador(self):
        pilot = ["[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete: sling_bead=Ga_X!! target=dog slot=dog-1", DESPACHO]
        cel = self.com(self.sem_cobrir_o_dia(), pilot)["despachadas"]
        self.assertEqual(cel["despacho_sem_bead"], 1)
        self.assertNotIn("outro_caminho", cel)
        self.assertNotIn("outro_caminho_nao_medido", cel)  # um sinal só: o `despacho_sem_bead` já diz por que a conta não saiu

    def test_pilot_que_nao_cobre_o_dia_deixa_despachadas_sem_valor_e_sem_marcador(self):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join(self.cobrindo_o_dia()) + "\n")
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "[2026-12-07 08:00:00] [pilot-dispatcher] === Pilot sweep start ===\n")  # o log do Pilot começa DEPOIS do dia 06
        cel = self.dia(self.rel(dias=2, horas=3), DIA)["despachadas"]
        self.assertIsNone(cel["valor"])  # já é «não medido» por si: o marcador não repete
        self.assertNotIn("outro_caminho", cel)
        self.assertNotIn("outro_caminho_nao_medido", cel)

    def test_a_linha_do_placar_diz_que_o_outro_caminho_nao_foi_medido(self):
        self.com(self.sem_cobrir_o_dia(), [DESPACHO])
        self.assertIn("outro caminho: não medido", M.linha_placar(self.rel(dias=2, horas=3)))

    def test_a_linha_do_placar_nao_diz_nao_medido_quando_o_gate_cobre(self):
        self.com(self.cobrindo_o_dia(), [DESPACHO])
        # a linha INTEIRA, não uma fatia: o marcador entra como parte própria depois de « · », então qualquer corte no primeiro «·» o deixa de fora e o teste nunca falharia (gate ga-yhgkm6r)
        self.assertNotIn("outro caminho: não medido", M.linha_placar(self.rel(dias=2, horas=3)))


if __name__ == "__main__":
    unittest.main()
