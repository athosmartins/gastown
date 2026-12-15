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
# o que o `gate_check` escreve DEPOIS de «Athos está no MBP (presença=» e o que o funil faz com cada sufixo (ga-mxmisls): True = o Athos está nele (o mbp-presence.sh o LEU, ou o operador forçou `uso`), False = não leu (`ilegivel:*`,
# `presence=` vazio que o provider escreve «ilegível», motivo que falta, «?»). O `RECUSAS` de cima só traz o trecho estático: sem esta tabela o sufixo «não li» nunca era exercitado.
SUFIXOS_DA_PRESENCA = {
    "uso, motivo=input_recente)": True, "uso, motivo=tela_em_uso)": True, "uso, motivo=forcado)": True,
    "uso, motivo=ilegivel:tela)": False, "uso, motivo=ilegivel:ociosidade)": False, "uso, motivo=ilegivel:presenca)": False,
    "ilegível, motivo=ilegivel:biblioteca)": False, "ilegível, motivo=?)": False, "uso, motivo=?)": False,
}
# todo `presence_why` literal que chega ao `gate_check` (o mbp-presence.sh que o remoto roda e o cabeçalho remoto do mbp-run.sh: a variante `dedicada` e a de reserva `ilegivel:biblioteca`) e o que o funil faz com ele quando o provider o põe na frase de recusa
# «Athos está no MBP (presença=uso, motivo=<why>)»: True = leitura positiva de «o Athos está nele» (`fora_da_janela`; `forcado` é o operador tirando o MBP do jogo de propósito), False = não leu (`ilegivel:*`),
# None = o motivo de uma presença `livre` ou da máquina dedicada: o provider nem recusa por presença, e uma frase de recusa que o traga é inconsistente, logo «não sei».
PRESENCE_WHY = {"input_recente": True, "tela_em_uso": True, "forcado": True,
                "ilegivel:tela": False, "ilegivel:ociosidade": False, "ilegivel:presenca": False, "ilegivel:biblioteca": False,
                "bloqueada": None, "ocioso": None, "dedicada": None}
FONTES_DO_PRESENCE_WHY = [os.path.join(HERE, "mbp-presence.sh"), os.path.join(HERE, "mbp-run.sh")]


def presence_why_das_fontes():
    """Os `presence_why` com valor literal (`PR_WHY=`, `PRES_WHY=`, `presence_why=`) do mbp-presence.sh e do mbp-run.sh: o vocabulário que o `gate_check` pode ler."""
    # vazio → set() (nenhum valor achado) reprova o teste que compara com a tabela, nunca passa; falhou/ilegível (arquivo ausente ou que não decodifica) → o `open`/`read` levanta e o teste ERRA, nunca lê «sem vocabulário»
    achados = set()
    for caminho in FONTES_DO_PRESENCE_WHY:
        with open(caminho, encoding="utf-8") as f:
            achados.update(re.findall(r"(?:PR_WHY|PRES_WHY|presence_why)=([a-z_]+(?::[a-z_]+)?)(?![\w$])", f.read()))
    return achados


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

    def test_a_frase_de_presenca_so_e_do_athos_com_motivo_positivo(self):
        # o `gate_check` escreve a frase para TODA presença que não é `livre`, também quando a biblioteca NÃO leu (`ilegivel:*`): só o motivo positivo tira o MBP do jogo (ga-mxmisls)
        for sufixo, do_athos in SUFIXOS_DA_PRESENCA.items():
            frase = "Athos está no MBP (presença=" + sufixo
            self.assertEqual(frase.startswith(M.MOTIVOS_DO_ATHOS), do_athos, frase)

    def test_so_o_comeco_da_frase_conta_nunca_o_meio(self):
        # um veto de saúde ou um motivo de arquivo que cita o Athos no meio NÃO é escolha dele
        self.assertFalse("saúde: o Athos está no MBP".startswith(M.MOTIVOS_DO_ATHOS))
        self.assertFalse("sem motivo".startswith(M.MOTIVOS_DO_ATHOS))
        self.assertFalse("motivo ilegível".startswith(M.MOTIVOS_DO_ATHOS))


class TestAntiDerivaDoVocabularioDaPresenca(unittest.TestCase):
    def test_todo_presence_why_da_biblioteca_esta_classificado_aqui(self):
        self.assertEqual(sorted(presence_why_das_fontes()), sorted(PRESENCE_WHY),
                         "um `presence_why` do mbp-presence.sh/mbp-run.sh mudou ou nasceu: classifique-o em PRESENCE_WHY e, se for leitura positiva de «o Athos está nele», em MOTIVOS_DO_ATHOS do production-funnel.py")

    def test_o_funil_trata_cada_presence_why_como_a_tabela_manda(self):
        for why, positivo in PRESENCE_WHY.items():
            frase = "Athos está no MBP (presença=uso, motivo=%s)" % why
            self.assertEqual(frase.startswith(M.MOTIVOS_DO_ATHOS), positivo is True, frase)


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

    def test_presenca_que_nao_se_leu_tem_nota_propria_e_as_outras_recusas_mantem_a_delas(self):
        # a nota de «não li a presença» NÃO diz «não é a presença do Athos» (a recusa É sobre a presença); a das demais recusas segue a genérica. A frase inteira, para o mutante que só estende o texto não passar
        casos = [("Athos está no MBP (presença=uso, motivo=ilegivel:tela)", "notebook: presença do Athos não lida com certeza (%s): não sei se ele está nele, não medido"),
                 ("Athos está no MBP (presença=ilegível, motivo=ilegivel:biblioteca)", "notebook: presença do Athos não lida com certeza (%s): não sei se ele está nele, não medido"),
                 ("Athos está no MBP (presença=uso, motivo=?)", "notebook: presença do Athos não lida com certeza (%s): não sei se ele está nele, não medido"),
                 ("MBP sem saúde ou fora do ar (rc 98)", "notebook: fechado para sessão nova por motivo que não é a presença do Athos (%s): não medido"),
                 # o veto de saúde (`saúde: <texto livre do arquivo>`) pode CITAR a frase da presença: só o começo da recusa conta, nunca o meio (nem para a nota própria, nem para `fora_da_janela`)
                 ("saúde: Athos está no MBP (presença=uso, motivo=input_recente)", "notebook: fechado para sessão nova por motivo que não é a presença do Athos (%s): não medido")]
        for motivo, nota in casos:
            v, subs = self.chamadas([(1, json.dumps({"ok": False, "reason": motivo}))])
            self.assertEqual(v, {"estado": "nao_medido", "cap": 6, "nota": nota % motivo}, motivo)
            self.assertEqual(subs, ["gate"], motivo)   # recusado: não há o que listar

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
