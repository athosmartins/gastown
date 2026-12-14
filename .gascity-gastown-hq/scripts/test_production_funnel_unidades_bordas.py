"""ga-qzosno7 · casos de borda da unidade dos cartões (os da reprodução ficam em test_production_funnel_unidades.py, travado): o que FECHA um envio (`sem_veredito`), as três formas de linha do Pilot,
bead ilegível (três estados: nem no valor, nem nos reenvios, nem some) e o placar. Rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_unidades_bordas.py`.
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, J, V, W  # noqa: E402

DIA = "2026-12-06"
IDX = "2026-12-03T12:00:00Z"


def Q(hhmm, bead, marker="m"):  # guard_queued em 06/12, hora UTC (13:00Z = 10:00 locais)
    return J("2026-12-06T%s:00Z" % hhmm, "guard_queued", bead=bead, marker=marker)


class Bordas(Mundo):
    pilot = ["[2026-12-04 08:00:00] [pilot-dispatcher] === Pilot sweep start ==="]
    gate = [J(IDX, "gate_lane", x=1)]

    def com(self, gate, pilot=None):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join([J(IDX, "gate_lane", x=1)] + gate) + "\n")
        if pilot is not None:
            W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join(self.pilot + pilot) + "\n")
        return self.dia(self.rel(dias=2, horas=12), DIA)


class TestOQueFechaUmEnvio(Bordas):
    def test_veredito_no_mesmo_segundo_do_envio_nao_prova_que_veio_depois(self):
        d = self.com([Q("13:00", "ga-a"), V("2026-12-06T13:00:00Z", "ga-a", "PASS", "r1")])
        self.assertEqual(d["revisadas"]["sem_veredito"], 1)

    def test_veredito_depois_do_envio_fecha(self):
        d = self.com([Q("13:00", "ga-a"), V("2026-12-06T13:00:01Z", "ga-a", "PASS", "r1")])
        self.assertEqual(d["revisadas"]["sem_veredito"], 0)

    def test_dispatcher_complete_que_nao_e_pass_nem_fail_tambem_encerra_o_envio(self):
        d = self.com([Q("13:00", "ga-a"), V("2026-12-06T14:00:00Z", "ga-a", "SKIPPED_BEAD_CLOSED", "r1")])
        self.assertEqual((d["revisadas"]["sem_veredito"], d["revisadas"]["valor"]), (0, 0))  # fecha o envio, mas não é revisão

    def test_o_ensaio_dry_run_nao_encerra_nada(self):
        d = self.com([Q("13:00", "ga-a"), V("2026-12-06T14:00:00Z", "ga-a", "SKIPPED_BEAD_CLOSED", "r1", dry="1"), V("2026-12-06T14:01:00Z", "ga-a", "PASS", "r2", dry="1")])
        self.assertEqual(d["revisadas"]["sem_veredito"], 1)

    def test_a_revisao_abortada_no_spawn_nao_encerra_a_bead_volta_a_fila(self):
        d = self.com([Q("13:00", "ga-a"), J("2026-12-06T14:00:00Z", "spawn_abort", bead="ga-a", marker="m", reviewer="1", consecutive=1)])
        self.assertEqual((d["revisadas"]["sem_veredito"], d["revisadas"]["abortadas"], d["revisadas"]["valor"]), (1, 1, 0))

    def test_vale_o_ULTIMO_envio_da_bead_e_nao_o_primeiro(self):
        d = self.com([Q("13:00", "ga-a"), V("2026-12-06T14:00:00Z", "ga-a", "FAIL", "r1"), Q("16:00", "ga-a")])
        self.assertEqual(d["revisadas"]["sem_veredito"], 1)  # o FAIL fechou o 1º envio; o 2º está aberto
        d = self.com([Q("13:00", "ga-a"), Q("14:00", "ga-a"), V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1")])
        self.assertEqual(d["revisadas"]["sem_veredito"], 0)

    def test_o_remerge_e_a_faixa_rapida_encerram_o_envio_sem_virar_revisada(self):
        d = self.com([Q("13:00", "ga-a"), Q("13:10", "ga-b"), V("2026-12-06T14:00:00Z", "ga-a", "PASS", "r1", remerge="1"),
                      J("2026-12-06T14:05:00Z", "dispatcher_complete", bead="ga-b", result="PASS", gate_run="r2", dry_run="0", remerge="0", reviewers=0)])
        self.assertEqual((d["revisadas"]["sem_veredito"], d["revisadas"]["valor"]), (0, 0))

    def test_a_hora_olha_o_ultimo_envio_dentro_da_hora(self):
        gate = [Q("13:00", "ga-a"), V("2026-12-06T13:30:00Z", "ga-a", "FAIL", "r1"), Q("14:10", "ga-a")]
        self.com(gate)
        horas = {r["hora"]: r["revisadas"] for r in self.rel(dias=2, horas=12)["horas"]}
        self.assertEqual(horas["2026-12-06T10"]["sem_veredito"], 0)  # 13:00Z = 10h locais: o FAIL das 10:30 fechou
        self.assertEqual(horas["2026-12-06T11"]["sem_veredito"], 1)  # 14:10Z = 11h locais: sem veredito depois


class TestBeadIlegivel(Bordas):
    def sem_id(self, n):
        return [J("2026-12-06T18:%02d:00Z" % i, "guard_queued", marker="m-%d" % i) for i in range(n)]

    def test_todos_os_eventos_sem_id_legivel_deixam_o_valor_null_com_nota_e_nunca_0(self):
        cel = self.com(self.sem_id(3))["enviadas"]
        self.assertIsNone(cel["valor"])
        self.assertEqual(cel["bead_ilegivel"], 3)
        self.assertIn("legível", cel["nota"])
        self.assertNotIn("reenvios", cel)
        self.assertIsNone(cel["status"])

    def test_com_mais_de_10_por_cento_ilegivel_a_celula_perde_o_status_e_com_menos_mantem(self):
        beads = [Q("13:%02d" % i, "ga-b%02d" % i) for i in range(20)]
        mantem = self.com(beads + self.sem_id(2))["enviadas"]  # 2 de 22 = 9%
        self.assertEqual((mantem["valor"], mantem["bead_ilegivel"], mantem["status"]), (20, 2, "vermelho"))
        perde = self.com(beads + self.sem_id(3))["enviadas"]  # 3 de 23 = 13%
        self.assertEqual((perde["valor"], perde["bead_ilegivel"], perde["status"]), (20, 3, None))

    def test_sem_id_legivel_o_cartao_diz_no_placar(self):
        self.com([Q("13:00", "ga-a")] + self.sem_id(1))
        self.assertIn("gate sem id de bead legível: 1", M.linha_placar(self.rel(dias=2, horas=3)))

    def test_o_id_em_maiuscula_ou_com_lixo_nao_e_id_de_bead(self):
        cel = self.com([Q("13:00", "GA-A"), Q("13:01", "ga-a;rm"), Q("13:02", "ga-ok")])["enviadas"]
        self.assertEqual((cel["valor"], cel["bead_ilegivel"]), (1, 2))


class TestFormasDoPilot(Bordas):
    def test_as_tres_formas_do_despacho_trazem_a_bead_e_ninguem_vem_de_outro_caminho(self):
        pilot = ["[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete: sling_bead=ga-s target=dog slot=dog-1 reuse=0 session_state=none",
                 "[2026-12-06 10:06:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-n alias=dog-remote-1 (ga-2hd02v.1.14)",
                 "[2026-12-06 10:07:00] [pilot-dispatcher]   Dispatch complete (rig-native): bead=ga-r target=wa-worker slot=wa-worker-1 (ga-mfeip)"]
        cel = self.com([Q("13:00", "ga-s"), Q("13:01", "ga-n"), Q("13:02", "ga-r")], pilot)["despachadas"]
        self.assertEqual((cel["valor"], cel.get("outro_caminho"), "despacho_sem_bead" in cel), (3, 0, False))  # 0 MEDIDO: a chave existe

    def test_despacho_de_bead_que_nao_foi_enviada_nao_entra_na_conta_de_outro_caminho(self):
        pilot = ["[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-x alias=dog-remote-1 (ga-2hd02v.1.14)"]
        cel = self.com([Q("13:00", "ga-a")], pilot)["despachadas"]
        self.assertEqual((cel["valor"], cel["outro_caminho"]), (1, 1))

    def test_a_mesma_bead_despachada_duas_vezes_e_enviada_uma_vez_nao_e_outro_caminho(self):
        pilot = ["[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-a alias=a (x)",
                 "[2026-12-06 10:25:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-a alias=b (x)"]
        cel = self.com([Q("13:00", "ga-a")], pilot)["despachadas"]
        self.assertEqual((cel["valor"], cel["reenvios"], cel["outro_caminho"]), (1, 1, 0))  # ga-z03ze0m: despachadas conta BEADS; a 2ª vez de ga-a é reenvio, não despacho a mais

    def test_bead_do_despacho_que_o_bd_nao_aceitaria_apaga_o_outro_caminho(self):
        pilot = ["[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete: sling_bead=Ga_X!! target=dog slot=dog-1"]
        cel = self.com([Q("13:00", "ga-a")], pilot)["despachadas"]
        self.assertIsNone(cel["valor"])  # ga-z03ze0m: o único despacho não traz bead legível, então nenhuma bead foi contada: «não medido», nunca 0 nem 1
        self.assertNotIn("outro_caminho", cel)
        self.assertEqual(cel["despacho_sem_bead"], 1)

    def test_o_gate_que_nao_cobre_a_janela_tambem_apaga_o_outro_caminho(self):
        W(self.city + "/.gc/quality-gate.jsonl", J("2026-12-07T09:00:00Z", "gate_lane", x=1) + "\n")  # o 1º carimbo é depois do dia 06
        cel = self.dia(self.rel(dias=2, horas=3), DIA)["despachadas"]
        self.assertNotIn("outro_caminho", cel)

    def test_a_linha_do_placar_nao_inventa_outro_caminho_quando_e_0(self):
        pilot = ["[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-a alias=a (x)"]
        self.com([Q("13:00", "ga-a")], pilot)
        self.assertNotIn("outro caminho", M.linha_placar(self.rel(dias=2, horas=3)))


if __name__ == "__main__":
    unittest.main()
