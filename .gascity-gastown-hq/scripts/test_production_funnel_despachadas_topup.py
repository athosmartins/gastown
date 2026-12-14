"""ga-z03ze0m (decisão do Athos 13/12, resto da ga-v6wf8lf): `despachadas` contava só as linhas `Dispatch complete` do Pilot, e o Pilot também abre sessão pelo top-up do pool (ga-93yxc):
a bead que o top-up entrega a um worker NÃO tem `Dispatch complete`. Medido em 13/12: 52 top-ups contra 73 `Dispatch complete`, e boa parte das «enviadas de outro caminho» eram top-ups.

Contrato novo da célula `despachadas` (dia e hora):
- `valor` = BEADS DIFERENTES despachadas na janela, por `Dispatch complete` OU por top-up; a mesma bead nas duas formas (ou duas vezes) conta UMA vez e o resto vai a `reenvios`;
- a célula manda `unidade: "beads"` (o cartão do WA usa a unidade que a célula manda);
- despacho (de qualquer forma) sem id de bead legível NÃO entra em `valor` e NÃO some: `despacho_sem_bead`; o `outro_caminho` vira incontável (a chave some), como antes;
- o que vale como top-up é a linha de SUCESSO `ga-93yxc: pool top-up — <pool> session spawned for <bead>.`; a linha de tentativa `… — spawning.` NÃO conta (o spawn pode falhar: em 13/12 foram 66 tentativas e 54 sessões abertas).

Rode: `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_despachadas_topup.py`.
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, J, V, W  # noqa: E402

P = "[pilot-dispatcher]"


def topup(hora, bead, pool="wa-worker"):
    return "[2026-12-06 %s] %s   ga-93yxc: pool top-up — %s session spawned for %s. [ga-oa004t path=pool-topup pool_live=2/10 global=3/19]" % (hora, P, pool, bead)


def tentativa(hora, bead, pool="wa-worker"):
    return "[2026-12-06 %s] %s   ga-93yxc: pool top-up — %s has free capacity (live=1 < 10) and %s is routed+unassigned with no worker from a prior sweep — spawning." % (hora, P, pool, bead)


PILOT = [
    "[2026-12-05 09:00:00] %s === Pilot sweep start ===" % P,
    "[2026-12-06 10:05:00] %s Dispatch complete (node): bead=ga-a alias=dog-remote-1 (ga-2hd02v.1.14)" % P,
    "[2026-12-06 10:06:00] %s   Dispatch complete (rig-native): bead=ga-b target=wa-worker slot=wa-worker-1 (ga-mfeip)" % P,
    topup("10:07:00", "ga-c"),
    topup("10:08:00", "wa-x.4.2"),  # id com ponto: o ponto final da frase não faz parte dele
]
GATE = [
    J("2026-12-03T12:00:00Z", "gate_lane", x=1),
    J("2026-12-06T13:00:00Z", "guard_queued", bead="ga-a", marker="m-a"),
    J("2026-12-06T13:10:00Z", "guard_queued", bead="ga-c", marker="m-c"),
    J("2026-12-06T13:20:00Z", "guard_queued", bead="ga-d", marker="m-d"),
    J("2026-12-06T13:30:00Z", "guard_queued", bead="wa-x.4.2", marker="m-x"),
]


class Topup(Mundo):
    pilot, gate = PILOT, GATE

    def dia06(self):
        return self.dia(self.rel(dias=2, horas=12), "2026-12-06")

    def com(self, linhas):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join(PILOT + linhas) + "\n")
        return self.dia06()["despachadas"]


class TestValor(Topup):
    def test_o_top_up_entra_na_conta_das_despachadas(self):
        cel = self.dia06()["despachadas"]
        self.assertEqual(cel["valor"], 4)  # ga-a e ga-b por «Dispatch complete», ga-c e wa-x.4.2 pelo top-up

    def test_a_mesma_bead_por_dois_caminhos_ou_duas_vezes_conta_uma_vez(self):
        cel = self.com([
            topup("11:00:00", "ga-a"),                                                    # ga-a já tinha «Dispatch complete»
            topup("11:10:00", "ga-c"),                                                    # e ga-c já tinha o top-up
            "[2026-12-06 11:20:00] %s Dispatch complete: sling_bead=ga-b target=dog slot=dog-1 reuse=0 session_state=none" % P,
        ])
        self.assertEqual((cel["valor"], cel["reenvios"]), (4, 3))

    def test_sem_repeticao_o_reenvio_e_zero_medido_e_sai(self):
        self.assertEqual(self.dia06()["despachadas"]["reenvios"], 0)

    def test_a_linha_de_tentativa_nao_conta_so_a_de_sessao_aberta(self):
        cel = self.com([
            tentativa("11:00:00", "ga-z"),  # tentou e o spawn falhou (ou ainda não deu retorno): nenhuma sessão foi aberta
            tentativa("11:30:00", "ga-c"),
        ])
        self.assertEqual(cel["valor"], 4)
        self.assertNotIn("despacho_sem_bead", cel)  # a tentativa também não vira «despacho sem bead legível»: não é despacho nenhum

    def test_linha_que_so_cita_o_top_up_nao_conta(self):
        cel = self.com([
            "[2026-12-06 11:00:00] %s ga-in9ebr: wa-q QUEUED — routed to wa-worker, pool at session cap (2 active/creating >= 2 max); not claimed (the ga-93yxc pool top-up opens a session once a slot frees)." % P,
            "[2026-12-06 11:01:00] %s ga-9: não é um top-up — ga-93yxc: pool top-up — wa-worker session spawned for ga-q. citado no meio do texto" % P,
        ])
        self.assertEqual(cel["valor"], 4)

    def test_top_up_de_outro_dia_nao_conta_neste(self):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join(PILOT + [topup("11:00:00", "ga-v").replace("2026-12-06", "2026-12-05")]) + "\n")
        self.assertEqual(self.dia06()["despachadas"]["valor"], 4)


class TestUnidade(Topup):
    def test_a_celula_manda_a_unidade_beads(self):
        r = self.rel(dias=2, horas=12)
        self.assertEqual(self.dia(r, "2026-12-06")["despachadas"].get("unidade"), "beads")
        self.assertEqual(r["horas"][-1]["despachadas"].get("unidade"), "beads")

    def test_a_unidade_vai_mesmo_quando_o_pilot_nao_cobre_o_dia(self):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "[2026-12-07 09:00:00] %s === Pilot sweep start ===\n" % P)
        cel = self.dia06()["despachadas"]
        self.assertIsNone(cel["valor"])
        self.assertEqual(cel.get("unidade"), "beads")

    def test_so_a_despachadas_ganha_a_unidade(self):
        d = self.dia06()
        for k in ("enviadas", "revisadas", "mergeadas", "fila"):
            self.assertNotIn("unidade", d[k], k)


class TestSemBead(Topup):
    def test_top_up_sem_bead_legivel_vai_a_despacho_sem_bead_e_fora_do_valor(self):
        cel = self.com(["[2026-12-06 11:00:00] %s   ga-93yxc: pool top-up — wa-worker session spawned for . [ga-oa004t path=pool-topup]" % P])
        self.assertEqual((cel["valor"], cel.get("despacho_sem_bead")), (4, 1))
        self.assertNotIn("outro_caminho", cel)  # não dá para saber de que bead era: nenhum número chutado

    def test_top_up_com_id_que_o_bd_nao_aceita_tambem_e_sem_bead(self):
        cel = self.com(["[2026-12-06 11:00:00] %s   ga-93yxc: pool top-up — wa-worker session spawned for Lixo/ID. [ga-oa004t path=pool-topup]" % P])
        self.assertEqual((cel["valor"], cel.get("despacho_sem_bead")), (4, 1))

    def test_dispatch_complete_sem_bead_deixa_de_inflar_o_valor(self):
        cel = self.com(["[2026-12-06 11:00:00] %s Dispatch complete: target=dog slot=dog-1 reuse=0 session_state=none" % P])
        self.assertEqual((cel["valor"], cel.get("despacho_sem_bead")), (4, 1))

    def test_com_so_despacho_sem_bead_o_valor_e_nao_medido_nunca_zero(self):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join([
            "[2026-12-05 09:00:00] %s === Pilot sweep start ===" % P,
            "[2026-12-06 11:00:00] %s Dispatch complete: target=dog slot=dog-1 reuse=0 session_state=none" % P,
        ]) + "\n")
        cel = self.dia06()["despachadas"]
        self.assertIsNone(cel["valor"])
        self.assertEqual(cel.get("despacho_sem_bead"), 1)

    def test_com_mais_de_10_por_cento_sem_bead_a_celula_perde_o_status(self):
        cel = self.com(["[2026-12-06 11:00:00] %s Dispatch complete: target=dog slot=dog-1 reuse=0 session_state=none" % P])
        self.assertIsNone(cel["status"])  # 1 de 5 despachos (20%) sem bead: cor nenhuma em vez de cor sobre número furado


class TestOutroCaminho(Topup):
    def test_bead_do_top_up_nao_e_outro_caminho(self):
        cel = self.dia06()["despachadas"]
        # enviadas: ga-a (Dispatch complete), ga-c e wa-x.4.2 (top-up), ga-d (ninguém despachou) → só ga-d veio de outro caminho
        self.assertEqual(cel["outro_caminho"], 1)


class TestPlacar(Topup):
    def test_a_linha_do_placar_mostra_os_reenvios_das_despachadas(self):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join(PILOT + [topup("11:00:00", "ga-a")]) + "\n")
        linha = M.linha_placar(self.rel(dias=2, horas=3))
        self.assertIn("desp 4/200", linha)
        self.assertIn("+1 reenvios", linha)


if __name__ == "__main__":
    unittest.main()
