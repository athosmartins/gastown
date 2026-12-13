"""ga-z7wcapj: 📊 Painel › Funil de produção › «Vagas ocupadas» decidia se o MBP conta pelo RELÓGIO (das 20 às 08 h), não pela presença do Athos.

O MBP é o notebook dele. O que vale para o funil é «o Athos está fora e o notebook está liberado para a cidade»: de dia, com ele fora, o MBP é capacidade que deveria estar
ocupada (e o cartão tem de mostrar a ociosidade); à noite, com ele usando o MBP, o MBP não é capacidade nossa (e não pode puxar o cartão para baixo). Pelo relógio, o funil
errava nos dois sentidos: ignorava o MBP livre às 14 h e contava o MBP em uso às 22 h.

A presença vem do `gate` do provider (`gc-session-ssh gate mbp`: exit 0 libera, 1 recusa; é a MESMA regra que decide abrir sessão no MBP). Recusa por evidência positiva de
«o Athos está nele, pausou ou desligou o uso» = notebook fora do jogo (`fora_da_janela`: o nome do estado fica por compatibilidade com o cartão do painel); recusa por MBP sem saúde
ou fora do ar, ou veredito que não se lê = `nao_medido` (conta no total, aparece em «N de M máquinas»): nunca some em silêncio e nunca vira 0%.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_presenca_notebook.py`. Casos extras vão em OUTRO arquivo.
"""
import json
import os
import shlex
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, NOITE_T  # noqa: E402

DIA_T = M._utc("2026-12-06T17:00:00Z")  # 14:00 locais (UTC-3): fora da janela antiga das 20 às 08 h

# os vereditos do `gate mbp` com as frases que o provider de verdade escreve (gc-session-ssh, gate_check)
LIVRE = ({"host": "mbp", "ok": True, "reason": "Athos fora e MBP saudável", "slot_cap": 4, "cap": 6}, 0)
ATHOS = ({"host": "mbp", "ok": False, "reason": "Athos está no MBP (presença=uso, motivo=input_recente)", "slot_cap": None, "cap": 6}, 1)
PAUSA = ({"host": "mbp", "ok": False, "reason": "pausa do Athos ativa", "slot_cap": None, "cap": 6}, 1)
PAUSADO = ({"host": "mbp", "ok": False, "reason": "MBP desligado ou pausado (bandeira ou pausa do Athos)", "slot_cap": None, "cap": 6}, 1)
BANDEIRA = ({"host": "mbp", "ok": False, "reason": "bandeira mbp-offload desligada", "slot_cap": None, "cap": 6}, 1)
FORA_DO_AR = ({"host": "mbp", "ok": False, "reason": "MBP sem saúde ou fora do ar (rc 98)", "slot_cap": None, "cap": 6}, 1)
SAUDE = ({"host": "mbp", "ok": False, "reason": "saúde: disco abaixo do piso", "slot_cap": None, "cap": 6}, 1)


def provider(veredito, lista=""):
    """O provider falso: `list-running` devolve `lista` (rc 0); `gate <host>` devolve o veredito (JSON e exit)."""
    gate, rc = veredito
    return ("case \"$1\" in\n"
            "list-running) printf '%s' " + shlex.quote(lista) + ";;\n"
            "gate) printf '%s\\n' " + shlex.quote(json.dumps(gate, ensure_ascii=False)) + "; exit " + str(rc) + ";;\n"
            "esac\n")


class TestNotebookPorPresenca(Mundo):
    hosts = {"hosts": {"mbp": {"cap": 6, "presence_gate": True, "sleeps": True}}}

    def mbp(self, veredito, quando, lista=""):
        self.prov(provider(veredito, lista))
        return M.ler_vagas(self.city, quando)["mbp"]

    def test_notebook_livre_de_dia_com_sessoes_conta_nas_vagas(self):
        # 14:00 locais, o Athos fora: o relógio dizia «fora da janela» e o MBP, com 3 de 6 vagas ocupadas, sumia do cartão
        self.assertEqual(self.mbp(LIVRE, DIA_T, "a\nb\nc\n"), {"estado": "ok", "vivas": 3, "cap": 6, "pct": 50.0})

    def test_notebook_livre_sem_sessao_e_zero_medido_porque_o_veredito_prova_que_esta_de_pe(self):
        # lista vazia de um notebook (`sleeps`) é ambígua («ligado sem sessão» ou «fora do ar»); o `gate` que acabou de abrir o ssh e ler a presença desfaz a dúvida: 0 de 6 é ociosidade real
        for quando in (DIA_T, NOITE_T):
            self.assertEqual(self.mbp(LIVRE, quando), {"estado": "ok", "vivas": 0, "cap": 6, "pct": 0.0}, quando)

    def test_notebook_com_o_athos_a_noite_nao_conta_mesmo_com_sessao_viva(self):
        # 22:00 locais, o Athos usando o MBP: as 2 sessões (rebaixadas pelo vigia) não são capacidade nossa, e o relógio as contava
        v = self.mbp(ATHOS, NOITE_T, "a\nb\n")
        self.assertEqual(v["estado"], "fora_da_janela")
        self.assertNotIn("pct", v)
        self.assertNotIn("vivas", v)
        self.assertIn("Athos está no MBP", v["nota"])   # o motivo do veredito vai na nota do cartão

    def test_pausa_e_bandeira_desligada_tiram_o_notebook_do_jogo_a_qualquer_hora(self):
        for veredito in (PAUSA, PAUSADO, BANDEIRA):
            v = self.mbp(veredito, NOITE_T, "a\n")
            self.assertEqual(v["estado"], "fora_da_janela", veredito[0]["reason"])
            self.assertNotIn("pct", v, veredito[0]["reason"])

    def test_notebook_fora_do_ar_ou_doente_de_dia_e_nao_medido_e_nunca_zero_nem_some(self):
        for veredito in (FORA_DO_AR, SAUDE):
            v = self.mbp(veredito, DIA_T)
            self.assertEqual((v["estado"], v["cap"]), ("nao_medido", 6), veredito[0]["reason"])
            self.assertNotIn("pct", v, veredito[0]["reason"])
            self.assertIn(veredito[0]["reason"].split(" (")[0], v["nota"])   # a nota diz por que não mediu

    def test_veredito_ilegivel_do_notebook_e_nao_medido_e_nao_decide_nem_livre_nem_em_uso(self):
        for corpo in ("exit 2", "printf 'isto nao e json\\n'", "printf '{\"ok\": null}\\n'; exit 2", "printf '{\"ok\": true}\\n'; exit 1"):
            self.prov("case \"$1\" in list-running) printf 'a\\nb\\n';; gate) " + corpo + ";; esac\n")
            v = M.ler_vagas(self.city, DIA_T)["mbp"]
            self.assertEqual(v["estado"], "nao_medido", corpo)
            self.assertNotIn("pct", v, corpo)

    def test_o_total_de_maquinas_conta_o_notebook_livre_ou_fora_do_ar_e_nao_o_que_esta_com_o_athos(self):
        # o total inclui sempre a máquina local (`local: nao_medido`): 1 + o notebook, quando ele conta
        for veredito, lista, total in ((LIVRE, "a\n", 2), (FORA_DO_AR, "", 2), (ATHOS, "a\n", 1)):
            self.prov(provider(veredito, lista))
            a = M.montar(self.city, DIA_T, 1, 1)["agora"]
            self.assertEqual(a["vagas_total"], total, veredito[0]["reason"])


if __name__ == "__main__":
    unittest.main()
