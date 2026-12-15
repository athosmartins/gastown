"""ga-mxmisls (RARO do gate em ga-z7wcapj.1): o funil lia «não consegui ler a presença do Athos» como «o Athos está no MBP».

O `gate_check` do provider (scripts/gc-session-ssh) escreve «Athos está no MBP (presença=…, motivo=…)» para TODA presença que não é `livre`. A biblioteca de presença (mbp-presence.sh) cai em `uso`
também quando NÃO conseguiu ler (`ilegivel:tela|ociosidade|presenca`), e o `mbp-run.sh --check` entrega `presence=` vazio quando nem a biblioteca se lê (`ilegivel:biblioteca`), que o provider escreve
«presença=ilegível». O funil casava só o começo da frase e mandava o MBP para `fora_da_janela`: ele saía do total (no cenário daqui, a máquina local e o MBP, o cartão dizia «0 de 1 máquinas» em vez de
«0 de 2») e a nota dizia «enquanto o Athos o usa». «Não sei» tem de ser `nao_medido`, que conta no total.

O teste roda a cadeia de verdade: o `gate_check` REAL do provider (carregado do arquivo) com só o `mbp-run.sh --check` trocado por um script que imprime o k=v da checagem, o veredito em JSON no formato que
o `op_gate` imprime (o `op_gate` em si não roda: é o `gate_check` que escreve a frase) e o funil REAL (`ler_vagas`, `montar`, `linha_placar`). Os resultados esperados estão escritos aqui à mão, não calculados
do que o funil classifica.

Testes da reprodução (travados por repro-lock): `python3 -B -I .gascity-gastown-hq/scripts/test_production_funnel_presenca_ilegivel.py`. Casos extras vão em OUTRO arquivo.
"""
import importlib.machinery
import importlib.util
import json
import os
import shlex
import sys
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import M, Mundo, T  # noqa: E402


def carregar_provider():
    """O `gc-session-ssh` como módulo (o jeito dos selftests Python irmãos do provider); sem `__main__`, só define o que o arquivo define."""
    loader = importlib.machinery.SourceFileLoader("gcssh_funil_presenca_ilegivel", os.path.join(HERE, "gc-session-ssh"))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


PROVIDER = carregar_provider()
# as chaves do k=v do `mbp-run.sh --check` que o `gate_check` lê, numa checagem saudável, menos a presença (cada caso põe a sua)
SAUDAVEL = {"offload_flag": "on", "paused": "0", "paused_local": "0", "slot_cap": "4"}

# (rótulo, linha `presence=`, linha `presence_why=`): None = a linha NÃO existe na saída da checagem, "" = existe e está vazia.
# Cada um é uma saída que NÃO é a leitura positiva de «o Athos está nele» (presença não lida, motivo que falta, que não bate ou que ninguém classificou); os 4 primeiros são os que o achado citou, os demais são da mesma família.
PRESENCA_NAO_LIDA = [
    ("tela ilegível (ioreg/pmset)", "uso", "ilegivel:tela"),
    ("ociosidade ilegível (HIDIdleTime)", "uso", "ilegivel:ociosidade"),
    ("presença ilegível (nada se leu)", "uso", "ilegivel:presenca"),
    ("biblioteca de presença ilegível (presence= vazio)", "", "ilegivel:biblioteca"),
    ("sem a linha presence", None, "ilegivel:presenca"),
    ("sem a linha presence_why", "uso", None),
    ("presence_why vazio", "uso", ""),
    ("sem presence nem presence_why", None, None),
    ("presence que não é uso nem livre", "xyz", "input_recente"),
    ("motivo novo que o funil não conhece", "uso", "motivo_novo_que_ninguem_classificou"),
    ("motivo de livre com a presença em uso", "uso", "bloqueada"),
]
# a leitura POSITIVA de «o Athos está nele» (mbp-presence.sh leu a tela em uso, o input recente, ou o operador forçou `uso`): continua tirando o MBP do jogo
PRESENCA_LIDA_EM_USO = [
    ("input recente", "uso", "input_recente"),
    ("tela em uso por um app", "uso", "tela_em_uso"),
    ("forçado pelo operador", "uso", "forcado"),
]


class TestPresencaQueNaoSeLeu(Mundo):
    hosts = {"hosts": {"mbp": {"cap": 6, "presence_gate": True, "sleeps": True}}}

    def cadeia(self, rc, kv, n):
        """Roda a cadeia inteira com o `--check` falso (rc e k=v dados): devolve (veredito do provider, entrada do mbp no funil, relatório de `montar`)."""
        corpo = "".join("printf '%s\\n' " + shlex.quote("%s=%s" % (k, v)) + "\n" for k, v in kv.items()) + "exit %d\n" % rc
        cmd = "%s/check-%d.sh" % (self.d, n)
        with open(cmd, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\n" + corpo)
        os.chmod(cmd, 0o755)
        v = PROVIDER.gate_check(types.SimpleNamespace(host="mbp", gate_cmd=[cmd]))
        saida = json.dumps(dict(v, cap=6), ensure_ascii=False, sort_keys=True)  # o que `op_gate` imprime
        self.prov("case \"$1\" in\nlist-running) printf 'a\\nb\\n';;\ngate) printf '%s\\n' " + shlex.quote(saida) + "; exit " + ("0" if v["ok"] else "1") + ";;\nesac\n")
        rel = M.montar(self.city, T, 1, 1)
        return v, M.ler_vagas(self.city, T)["mbp"], rel

    @staticmethod
    def presenca(presence, why, **extra):
        kv = dict(SAUDAVEL, **extra)
        if presence is not None:
            kv["presence"] = presence
        if why is not None:
            kv["presence_why"] = why
        return kv

    def test_presenca_que_nao_se_leu_e_nao_medido_e_conta_no_total(self):
        for n, (rotulo, presence, why) in enumerate(PRESENCA_NAO_LIDA):
            with self.subTest(rotulo):
                v, ent, rel = self.cadeia(0, self.presenca(presence, why), n)
                # o provider recusa (o lado que protege o Athos) e fala «Athos está no MBP» também aqui: é o funil que não pode tomar isso por leitura positiva
                self.assertFalse(v["ok"], v["reason"])
                self.assertTrue(v["reason"].startswith("Athos está no MBP ("), v["reason"])
                a = rel["agora"]
                # esperado à mão: o MBP fica `nao_medido`, entra no total (a máquina local + o MBP = 2) e não traz nenhuma medida
                self.assertEqual((ent["estado"], a["vagas_medidas"], a["vagas_total"]), ("nao_medido", 0, 2), v["reason"])

    def test_o_cartao_e_a_nota_dizem_a_verdade_sobre_a_presenca_que_nao_se_leu(self):
        for n, (rotulo, presence, why) in enumerate(PRESENCA_NAO_LIDA):
            with self.subTest(rotulo):
                v, ent, rel = self.cadeia(0, self.presenca(presence, why), 100 + n)
                self.assertEqual(sorted(ent), ["cap", "estado", "nota"], v["reason"])  # sem número de ocupação: não medido nunca vira 0% nem 100%
                self.assertEqual(ent["cap"], 6)
                self.assertIn(v["reason"], ent["nota"])  # a nota leva o motivo do provider
                self.assertNotIn("enquanto o Athos o usa", ent["nota"], v["reason"])  # e não afirma o que ninguém leu
                self.assertTrue(M.linha_placar(rel).endswith("(0 de 2 máquinas)"), v["reason"])

    def test_leitura_positiva_de_que_o_athos_esta_nele_continua_tirando_o_mbp_do_jogo(self):
        for n, (rotulo, presence, why) in enumerate(PRESENCA_LIDA_EM_USO):
            with self.subTest(rotulo):
                v, ent, rel = self.cadeia(0, self.presenca(presence, why), 200 + n)
                a = rel["agora"]
                self.assertEqual((ent["estado"], a["vagas_medidas"], a["vagas_total"]), ("fora_da_janela", 0, 1), v["reason"])
                self.assertTrue(M.linha_placar(rel).endswith("(0 de 1 máquinas)"), v["reason"])

    def test_pausa_bandeira_e_o_resto_das_recusas_do_provider_seguem_como_eram(self):
        # (rótulo, rc do --check, k=v, estado esperado, vagas_total): a presença LIVRE em todos, o que muda é a outra recusa
        casos = [
            ("pausa do Athos no MBP (paused=1)", 0, self.presenca("livre", "ocioso", paused="1"), "fora_da_janela", 1),
            ("pausa na cidade (paused_local=1)", 0, self.presenca("livre", "ocioso", paused_local="1"), "fora_da_janela", 1),
            ("bandeira mbp-offload desligada", 0, self.presenca("livre", "ocioso", offload_flag="off"), "fora_da_janela", 1),
            ("rc 99: MBP desligado ou pausado", 99, self.presenca("livre", "ocioso"), "fora_da_janela", 1),
            ("rc 98: MBP fora do ar", 98, self.presenca("livre", "ocioso"), "nao_medido", 2),
            ("sem o teto de slots", 0, {k: v for k, v in self.presenca("livre", "ocioso").items() if k != "slot_cap"}, "nao_medido", 2),
        ]
        for n, (rotulo, rc, kv, estado, total) in enumerate(casos):
            with self.subTest(rotulo):
                v, ent, rel = self.cadeia(rc, kv, 300 + n)
                self.assertEqual((ent["estado"], rel["agora"]["vagas_total"]), (estado, total), v["reason"])

    def test_athos_fora_e_mbp_saudavel_conta_nas_vagas(self):
        v, ent, rel = self.cadeia(0, self.presenca("livre", "ocioso"), 400)
        self.assertTrue(v["ok"], v["reason"])
        self.assertEqual(ent, {"estado": "ok", "vivas": 2, "cap": 6, "pct": 33.3})
        self.assertEqual((rel["agora"]["vagas_medidas"], rel["agora"]["vagas_total"]), (1, 2))


if __name__ == "__main__":
    unittest.main()
