"""ga-rmb4fe5 (raro do gate de ga-qzosno7): `dispatcher_complete` que não é PASS|FAIL com `dry_run` ilegível sumia em silêncio em `ler_gate`.

Desde o ga-qzosno7 uma linha `dispatcher_complete` que não é veredito (ex. `SKIPPED_BEAD_CLOSED`) fora do ensaio é um `fecho`: encerra o envio da bead sem ser revisão. A decisão de «fora do ensaio» lê o `dry_run` por `_marca`,
que devolve None (ilegível) para booleano, decimal, lista e objeto, valores que o gate nunca grava (ele só grava TEXTO, `jq --arg dry_run`). Nesses quatro casos a linha não era `fecho`, não era veredito e também NÃO ia para
`fontes.gate_jsonl.ilegiveis`: sumia. A bead seguia em `sem_veredito` (o erro é conservador, conta a mais), mas a linha que a deixou ali ficava invisível. O ramo PASS|FAIL já manda o mesmo caso para `ilegiveis`.

Contrato:
  · `dry_run` BOOLEANO, DECIMAL, LISTA ou OBJETO numa linha que não é veredito → não dá para saber se é ensaio: NÃO vira `fecho` (não encerra o envio por palpite) e entra em `ilegiveis`, uma vez, nunca some;
  · fora disso nada muda: `dry_run` ausente, nulo, «0», 0 e qualquer outro texto são rodada de verdade e a linha segue como `fecho`; «1» (texto ou inteiro) é ensaio e fica de fora sem ser ilegível.

Esta bead troca o que dois testes antigos travavam («linha que não é veredito com `dry_run` assim não é contada nem ilegível», wa-2dd69l e wa-0ggd8s): eles valeram enquanto a linha não-veredito não fazia nada no funil; o `fecho` do ga-qzosno7 a fez fechar envio, e daí
o silêncio deixou de ser inofensivo.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_fecho_dry_run_ilegivel.py`. Casos extras vão em OUTRO arquivo.
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import GATE, J, M, Mundo, V, W  # noqa: E402

GATE_JSONL = "/.gc/quality-gate.jsonl"
LIMPA = ("2026-12-06T15:10:00Z", "ga-b", "PASS", "r2")  # um veredito de verdade ao lado, para provar que a leitura segue
ILEGIVEIS = (True, False, 1.0, 0.5, [], [1], {}, {"a": 1})  # o que o gate nunca grava: `_marca` devolve None


class TestFechoComDryRunIlegivel(Mundo):
    def gate_jsonl(self, *linhas):
        W(self.city + GATE_JSONL, "\n".join(linhas) + "\n")
        return self.city + GATE_JSONL

    def kinds(self, f):
        return [(k, d["bead"]) for _, k, d in f.ev]

    def test_dry_run_ilegivel_numa_linha_que_nao_e_veredito_vai_para_ilegiveis_e_nao_fecha_o_envio(self):
        for valor in ILEGIVEIS:
            with self.subTest(dry_run=valor):
                path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-d", "SKIPPED_BEAD_CLOSED", "r5", dry=valor), V(*LIMPA))
                f = M.ler_gate(path)
                self.assertEqual((f.estado, f.ilegiveis, self.kinds(f)), ("ok", 1, [("veredito", "ga-b")]))

    def test_cada_linha_nao_veredito_ilegivel_conta_uma_vez(self):
        path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-d", "SKIPPED_BEAD_CLOSED", "r5", dry=True), V("2026-12-06T15:05:00Z", "ga-e", "SKIPPED_BEAD_CLOSED", "r6", dry=0.5),
                               V("2026-12-06T15:06:00Z", "ga-f", "SKIPPED_BEAD_CLOSED", "r7", dry=[]))
        f = M.ler_gate(path)
        self.assertEqual((f.estado, f.ilegiveis, f.ev), ("ok", 3, []))

    def test_dry_run_ausente_nulo_ou_texto_segue_como_fecho_e_nao_e_ilegivel(self):
        # «0», 0, nulo, ausente e outro texto («true» de um DRY_RUN=true) são rodada de verdade: o `fecho` continua; só «1» (texto ou inteiro) é ensaio e fica de fora
        casos = (("ga-a", "0", True), ("ga-b", 0, True), ("ga-c", None, True), ("ga-d", "true", True), ("ga-e", "1", False), ("ga-f", 1, False))
        linhas = [V("2026-12-06T15:%02d:00Z" % i, bead, "SKIPPED_BEAD_CLOSED", "r%d" % i, dry=valor) for i, (bead, valor, _) in enumerate(casos)]
        linhas.append(J("2026-12-06T15:30:00Z", "dispatcher_complete", bead="ga-g", result="SKIPPED_BEAD_CLOSED", gate_run="r9"))  # sem a chave `dry_run`
        f = M.ler_gate(self.gate_jsonl(GATE[0], *linhas))
        esperado = [("fecho", bead) for bead, _, conta in casos if conta] + [("fecho", "ga-g")]
        self.assertEqual((f.ilegiveis, self.kinds(f)), (0, esperado))


class TestNoRelatorio(Mundo):
    # um veredito limpo (ga-a) e uma linha de `SKIPPED_BEAD_CLOSED` com `dry_run` booleano (ga-d): a linha não fecha envio algum e aparece em `ilegiveis`
    gate = [GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1"), V("2026-12-06T15:20:00Z", "ga-d", "SKIPPED_BEAD_CLOSED", "r5", dry=True)]

    def test_o_relatorio_mostra_a_linha_em_ilegiveis(self):
        rel = self.rel()
        self.assertEqual(rel["fontes"]["gate_jsonl"]["ilegiveis"], 1)


if __name__ == "__main__":
    unittest.main()
