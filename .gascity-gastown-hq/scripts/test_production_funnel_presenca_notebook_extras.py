"""ga-z7wcapj (casos extras; os travados pelo repro-lock estão em test_production_funnel_presenca_notebook.py): as bordas da regra «o MBP conta pela presença do Athos, não pelo relógio».

1. Anti-deriva do texto do provider. O funil separa «o Athos está nele / pausou / desligou» (`fora_da_janela`) de «sem saúde / fora do ar» (`nao_medido`) pelo INÍCIO da frase de recusa que o
   `gate_check` do `gc-session-ssh` escreve. Se alguém mudar uma frase lá, ou criar uma recusa nova, o funil passaria a classificá-la errado em silêncio (uma recusa do Athos virando «não medido»
   puxa o título do cartão para baixo; uma recusa de saúde virando «fora do jogo» esconde o MBP caído, que é exatamente o defeito da ga-z7wcapj). Este teste lê as recusas do código do provider
   e obriga cada uma a estar classificada aqui.
2. As bordas de `ler_notebook`: quem é perguntado e quando, o que cada falha vira.

Rode: `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_presenca_notebook_extras.py`
"""
import json
import os
import re
import sys
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, T  # noqa: E402
from test_production_funnel_presenca_notebook import ATHOS, FORA_DO_AR, LIVRE, provider  # noqa: E402

PROVIDER = os.path.join(HERE, "gc-session-ssh")
# toda recusa que `gate_check` pode escrever, pelo trecho ESTÁTICO (antes de qualquer `{…}` do f-string), e o que o funil faz com ela: True = escolha do Athos (`fora_da_janela`), False = não medido
RECUSAS = {
    "a checagem de presença do MBP não respondeu em 60s": False,
    "não consegui rodar a checagem de presença (": False,
    "MBP desligado ou pausado (bandeira ou pausa do Athos)": True,
    "MBP sem saúde ou fora do ar (rc ": False,
    "Athos está no MBP (presença=": True,
    "pausa do Athos ativa": True,
    "bandeira mbp-offload desligada": True,
    "teto de slots ilegível ou zero na checagem (slot_cap=": False,
}


def recusas_do_provider():
    """Os trechos estáticos das recusas `no("…")` / `no(f"…")` do `gate_check` de scripts/gc-session-ssh."""
    with open(PROVIDER, encoding="utf-8") as f:
        src = f.read()
    corpo = src[src.index("def gate_check("):src.index("def health_veto(")]
    return [m.group(2).split("{")[0] for m in re.finditer(r'\bno\((f?)"([^"]+)"\)', corpo)]


class TestAntiDerivaDoProvider(unittest.TestCase):
    def test_toda_recusa_do_gate_check_esta_classificada_aqui(self):
        achadas = recusas_do_provider()
        self.assertEqual(len(achadas), len(RECUSAS), "o provider tem recusas que este teste não conhece (ou perdeu alguma): %r" % achadas)
        self.assertEqual(sorted(achadas), sorted(RECUSAS), "o texto de uma recusa do provider mudou: reclassifique aqui e em MOTIVOS_DO_ATHOS do production-funnel.py")

    def test_o_funil_classifica_cada_recusa_como_o_provider_a_escreve(self):
        for trecho, do_athos in RECUSAS.items():
            frase = trecho + ("rc 98)" if trecho.endswith("(rc ") else "uso, motivo=input_recente)" if trecho.endswith("presença=") else "x)" if trecho.endswith(("(", "=")) else "")
            self.assertEqual(frase.startswith(M.MOTIVOS_DO_ATHOS), do_athos, frase)

    def test_so_o_comeco_da_frase_conta_nunca_o_meio(self):
        # um veto de saúde ou um motivo de arquivo que cita o Athos no meio NÃO é escolha dele
        self.assertFalse("saúde: o Athos está no MBP".startswith(M.MOTIVOS_DO_ATHOS))
        self.assertFalse("sem motivo".startswith(M.MOTIVOS_DO_ATHOS))
        self.assertFalse("motivo ilegível".startswith(M.MOTIVOS_DO_ATHOS))


class TestLerNotebook(Mundo):
    hosts = {"hosts": {"mbp": {"cap": 6, "presence_gate": True, "sleeps": True}}}

    def chamadas(self, resposta):
        """Roda `ler_vagas` com `run` substituído; devolve (entrada do mbp, subcomandos chamados em ordem)."""
        with mock.patch.object(M, "run", side_effect=resposta) as r:
            v = M.ler_vagas(self.city, T)["mbp"]
        return v, [c.args[0][1] for c in r.call_args_list]

    def test_o_veredito_e_perguntado_primeiro_e_sempre_mesmo_com_sessao_viva(self):
        v, subs = self.chamadas([(0, json.dumps(LIVRE[0])), (0, "a\nb\n")])
        self.assertEqual(subs, ["gate", "list-running"])
        self.assertEqual((v["estado"], v["vivas"]), ("ok", 2))

    def test_notebook_com_o_athos_nao_gasta_um_ssh_na_lista(self):
        v, subs = self.chamadas([(1, json.dumps(ATHOS[0]))])
        self.assertEqual(subs, ["gate"])   # recusado: não há o que listar, e um ssh a um notebook em uso é custo e ruído para ele
        self.assertEqual(v["estado"], "fora_da_janela")

    def test_gate_que_nao_rodou_ou_estourou_o_prazo_e_nao_medido(self):
        v, subs = self.chamadas([(None, "")])
        self.assertEqual((v["estado"], subs), ("nao_medido", ["gate"]))
        self.assertIn("não li o veredito de presença", v["nota"])

    def test_aberto_mas_a_lista_falha_e_nao_medido_e_nunca_zero(self):
        for rc in (1, 255, None):
            v, _ = self.chamadas([(0, json.dumps(LIVRE[0])), (rc, "")])
            self.assertEqual(v["estado"], "nao_medido", rc)
            self.assertNotIn("pct", v, rc)
            self.assertIn("list-running falhou", v["nota"], rc)

    def test_recusa_sem_motivo_ou_com_motivo_ilegivel_nao_e_escolha_do_athos(self):
        for gate in ({"ok": False}, {"ok": False, "reason": ""}, {"ok": False, "reason": ["Athos está no MBP"]}, {"ok": False, "reason": {"a": 1}}):
            v, _ = self.chamadas([(1, json.dumps(gate))])
            self.assertEqual(v["estado"], "nao_medido", gate)   # lista/objeto/vazio: o motivo não se lê, e «não sei» nunca vira «o Athos está nele»

    def test_o_motivo_vai_na_nota_numa_linha_so(self):
        self.prov(provider(({"host": "mbp", "ok": False, "reason": "MBP sem saúde\n  ou fora do ar (rc 98)", "slot_cap": None}, 1)))
        self.assertIn("(MBP sem saúde ou fora do ar (rc 98))", M.ler_vagas(self.city, T)["mbp"]["nota"])

    def test_a_entrada_do_notebook_que_nao_conta_tem_cap_e_nota_e_nenhum_numero_de_ocupacao(self):
        self.prov(provider(ATHOS, "a\n"))
        v = M.ler_vagas(self.city, T)["mbp"]
        self.assertEqual(sorted(v), ["cap", "estado", "nota"])
        self.assertEqual(v["cap"], 6)

    def test_o_veredito_do_notebook_decide_tambem_no_json_do_cartao(self):
        self.prov(provider(FORA_DO_AR))
        a = M.montar(self.city, T, 1, 1)["agora"]
        self.assertEqual(a["vagas"]["mbp"]["estado"], "nao_medido")
        self.assertEqual((a["vagas_medidas"], a["vagas_total"]), (0, 2))   # o MBP caído conta no total (a linha diz «0 de 2 máquinas»), não some


if __name__ == "__main__":
    unittest.main()
