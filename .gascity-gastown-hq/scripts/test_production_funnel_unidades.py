"""ga-v6wf8lf (decisão do Athos 13/12): os cartões do funil contavam COISAS DIFERENTES sem dizer a unidade, e por isso «não fechavam».

Medido em 13/12 no `.gc/quality-gate.jsonl`: enviadas 142 = 98 BEADS distintas + 44 reenvios (FAIL que voltou, revisão abortada no spawn que volta à fila); revisadas 107 eram
verdicts (tentativas), não beads; despachadas 73 eram só as linhas «Dispatch complete» do Pilot, e 60 das 98 enviadas nem passaram por ele. O contrato novo, na célula de cada dia e de cada hora:

- `enviadas.valor` e `revisadas.valor` = BEADS DIFERENTES (é o que a meta de 200 compara); `reenvios` = os eventos que repetem uma bead já contada na janela (o «+N reenvios»);
- `revisadas.abortadas` = revisões abortadas no spawn (`spawn_abort`), `revisadas.superseded` = `dispatcher_superseded`, `revisadas.sem_veredito` = beads enviadas na janela cujo ÚLTIMO envio ainda não
  tem veredito nem superseded depois dele;
- `despachadas.outro_caminho` = beads enviadas na janela que o Pilot NÃO despachou na mesma janela (crew, Mayor, gate-fix, despacho de outro dia).

TRÊS estados, nunca dois: `guard_queued` sem id de bead legível NÃO entra em `valor` nem em `reenvios` e NÃO some (`bead_ilegivel`); despacho do Pilot sem id de bead legível torna o
`outro_caminho` incontável (a chave some, e `despacho_sem_bead` diz quantos) em vez de chutar um número.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_unidades.py`. Casos extras vão em OUTRO arquivo.
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, J, V, W  # noqa: E402

# O dia local 06/12 (São Paulo, UTC-3) vai de 03:00Z a 03:00Z. As horas locais abaixo são as do log do Pilot.
PILOT = [
    "[2026-12-05 09:00:00] [pilot-dispatcher] === Pilot sweep start ===",
    "[2026-12-05 10:05:00] [pilot-dispatcher] Dispatch complete: sling_bead=ga-c target=dog slot=dog-1 reuse=0 session_state=none",  # ontem: não conta para o dia 06
    "[2026-12-06 10:05:00] [pilot-dispatcher] Dispatch complete (node): bead=ga-a alias=dog-remote-1 (ga-2hd02v.1.14)",
    "[2026-12-06 10:06:00] [pilot-dispatcher]   Dispatch complete (rig-native): bead=ga-b target=wa-worker slot=wa-worker-1 (ga-mfeip)",
]
GATE = [
    J("2026-12-03T12:00:00Z", "gate_lane", x=1),
    J("2026-12-06T13:00:00Z", "guard_queued", bead="ga-a", marker="m-a"),    # 10h locais
    J("2026-12-06T13:10:00Z", "guard_queued", bead="ga-b", marker="m-b"),
    J("2026-12-06T13:20:00Z", "guard_queued", bead="ga-c", marker="m-c"),
    J("2026-12-06T13:30:00Z", "guard_queued", bead="ga-d", marker="m-d"),
    J("2026-12-06T13:40:00Z", "guard_queued", bead="ga-e", marker="m-e"),
    J("2026-12-06T13:45:00Z", "guard_queued", bead="ga-a", marker="m-a"),    # ga-a de novo na MESMA hora: reenvio
    V("2026-12-06T14:00:00Z", "ga-a", "FAIL", "r1"),
    J("2026-12-06T14:10:00Z", "spawn_abort", bead="ga-a", marker="m-a", reviewer="1", consecutive=1),
    J("2026-12-06T14:20:00Z", "dispatcher_superseded", bead="ga-e", marker="m-e", reason="already_merged"),
    V("2026-12-06T15:00:00Z", "ga-c", "FAIL", "r2"),
    V("2026-12-06T15:30:00Z", "ga-b", "PASS", "r3"),
    J("2026-12-06T16:00:00Z", "guard_queued", bead="ga-a", marker="m-a"),    # a 3ª vez de ga-a
    J("2026-12-06T16:30:00Z", "spawn_abort", bead="ga-d", marker="m-d", reviewer="1", consecutive=1),
    V("2026-12-06T16:30:30Z", "ga-a", "PASS", "r4"),
    J("2026-12-06T17:00:00Z", "guard_queued", bead="ga-d", marker="m-d"),    # ga-d volta e nenhum veredito depois: segue sem veredito
]


class Unidades(Mundo):
    pilot, gate = PILOT, GATE

    def dia06(self, **kw):
        return self.dia(self.rel(dias=2, horas=12), "2026-12-06")

    def campos(self, cel, *ks):
        return {k: cel.get(k) for k in ks}


class TestEnviadasEBeadsDistintas(Unidades):
    def test_enviadas_conta_beads_distintas_e_o_resto_vai_em_reenvios(self):
        cel = self.dia06()["enviadas"]
        # 8 eventos guard_queued = 5 beads (a, b, c, d, e) + 3 reenvios (ga-a 2x a mais, ga-d 1x a mais): antes do conserto o valor era 8
        self.assertEqual(self.campos(cel, "valor", "reenvios"), {"valor": 5, "reenvios": 3})

    def test_a_hora_conta_distinto_dentro_da_hora(self):
        h = next(r for r in self.rel(dias=2, horas=12)["horas"] if r["hora"] == "2026-12-06T10")  # 13:00Z..14:00Z
        # 6 eventos na hora: a, b, c, d, e e ga-a de novo = 5 beads + 1 reenvio
        self.assertEqual(self.campos(h["enviadas"], "valor", "reenvios"), {"valor": 5, "reenvios": 1})

    def test_o_dia_nao_e_a_soma_das_horas(self):
        rel = self.rel(dias=2, horas=12)
        horas = [r["enviadas"]["valor"] for r in rel["horas"] if r["enviadas"]["valor"]]
        self.assertGreater(sum(horas), self.dia(rel, "2026-12-06")["enviadas"]["valor"])  # ga-a e ga-d aparecem em mais de uma hora; no dia cada bead conta uma vez

    def test_bead_sem_id_legivel_nao_entra_no_valor_nem_nos_reenvios_e_nao_some(self):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join(GATE + [
            J("2026-12-06T18:00:00Z", "guard_queued", marker="m-x"),                  # sem a chave bead
            J("2026-12-06T18:01:00Z", "guard_queued", bead="  ", marker="m-y"),       # em branco
            J("2026-12-06T18:02:00Z", "guard_queued", bead=["ga-a"], marker="m-z"),   # não é texto
        ]) + "\n")
        cel = self.dia06()["enviadas"]
        self.assertEqual(self.campos(cel, "valor", "reenvios", "bead_ilegivel"), {"valor": 5, "reenvios": 3, "bead_ilegivel": 3})

    def test_sem_bead_ilegivel_a_chave_nem_aparece(self):
        self.assertNotIn("bead_ilegivel", self.dia06()["enviadas"])

    def test_meta_de_200_compara_o_valor_distinto(self):
        cel = self.dia06()["enviadas"]
        self.assertEqual(cel["meta"], 200)
        self.assertEqual(cel["valor"] + cel["reenvios"], 8)  # nenhum evento some: valor + reenvios + bead_ilegivel = os guard_queued da janela


class TestRevisadasEBeadsDistintas(Unidades):
    def test_revisadas_conta_beads_distintas_e_a_revisao_repetida_vai_em_reenvios(self):
        cel = self.dia06()["revisadas"]
        # 4 vereditos (a FAIL, c FAIL, b PASS, a PASS) = 3 beads + 1 reenvio: antes do conserto o valor era 4
        self.assertEqual(self.campos(cel, "valor", "reenvios"), {"valor": 3, "reenvios": 1})

    def test_traz_o_que_abortou_o_que_foi_superseded_e_o_que_ainda_nao_tem_veredito(self):
        cel = self.dia06()["revisadas"]
        # abortadas: 2 spawn_abort · superseded: 1 · sem veredito: só ga-d (o último envio, 17:00Z, não tem veredito depois); ga-a (PASS 16:30Z), ga-b, ga-c e ga-e (superseded) fecharam
        self.assertEqual(self.campos(cel, "abortadas", "superseded", "sem_veredito"), {"abortadas": 2, "superseded": 1, "sem_veredito": 1})

    def test_o_veredito_de_ontem_nao_fecha_o_envio_de_hoje(self):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join([
            J("2026-12-03T12:00:00Z", "gate_lane", x=1),
            V("2026-12-05T20:00:00Z", "ga-q", "FAIL", "r0"),                           # FAIL de ontem
            J("2026-12-06T13:00:00Z", "guard_queued", bead="ga-q", marker="m-q"),      # voltou hoje e ainda não foi revisada
        ]) + "\n")
        self.assertEqual(self.dia06()["revisadas"]["sem_veredito"], 1)

    def test_remerge_e_faixa_rapida_continuam_fora_das_revisadas(self):
        W(self.city + "/.gc/quality-gate.jsonl", "\n".join(GATE + [
            V("2026-12-06T17:30:00Z", "ga-d", "PASS", "r9", remerge="1"),
        ]) + "\n")
        cel = self.dia06()["revisadas"]
        self.assertEqual(self.campos(cel, "valor", "reenvios"), {"valor": 3, "reenvios": 1})  # o remerge não é revisão (nem repetida)
        self.assertEqual(cel["sem_veredito"], 0)  # mas ele É o veredito que fecha o último envio de ga-d


class TestDespachadasEOutroCaminho(Unidades):
    def test_diz_quantas_enviadas_nao_passaram_pelo_pilot_no_dia(self):
        cel = self.dia06()["despachadas"]
        # o Pilot despachou ga-a e ga-b hoje (ga-c foi ontem): das 5 beads enviadas, 3 (c, d, e) vieram de outro caminho; o valor segue sendo o das linhas do Pilot
        self.assertEqual(self.campos(cel, "valor", "outro_caminho"), {"valor": 2, "outro_caminho": 3})

    def test_despacho_sem_bead_legivel_apaga_o_outro_caminho_em_vez_de_chutar(self):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "\n".join(PILOT + [
            "[2026-12-06 11:00:00] [pilot-dispatcher] Dispatch complete: target=dog slot=dog-1 reuse=0 session_state=none",
        ]) + "\n")
        cel = self.dia06()["despachadas"]
        self.assertEqual(cel["valor"], 2)  # ga-z03ze0m: despachadas conta BEADS; a linha sem bead legível não é bead contada e não some (`despacho_sem_bead`)
        self.assertNotIn("outro_caminho", cel)  # mas não dá para saber de que bead era: não existe «3», nem «2», nem «0»
        self.assertEqual(cel.get("despacho_sem_bead"), 1)

    def test_pilot_que_nao_cobre_o_dia_nao_inventa_outro_caminho(self):
        W(self.city + "/.gc/logs/pilot-dispatcher.log", "[2026-12-07 09:00:00] [pilot-dispatcher] === Pilot sweep start ===\n")
        cel = self.dia06()["despachadas"]
        self.assertIsNone(cel["valor"])
        self.assertNotIn("outro_caminho", cel)  # sem leitura do Pilot, «todas vieram de outro caminho» seria falso


class TestPlacar(Unidades):
    def test_a_linha_do_placar_diz_a_unidade_e_o_que_sai_da_conta(self):
        linha = M.linha_placar(self.rel(dias=2, horas=3))
        self.assertIn("(+3 reenvios)", linha)               # enviadas
        self.assertIn("+2 abortadas", linha)                # revisadas
        self.assertIn("1 sem veredito", linha)
        self.assertIn("3 enviadas vieram de outro caminho", linha)  # despachadas


if __name__ == "__main__":
    unittest.main()
