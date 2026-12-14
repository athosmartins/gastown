"""wa-2dd69l (raro do gate de wa-0ggd8s): `dry_run` escrito como booleano ou decimal JSON virava veredito de verdade no funil.

O conserto do wa-0ggd8s fez `ler_gate` ler o `dry_run` por `_texto`, que devolve `str(v)` para todo escalar. O `str()` de um BOOLEANO ou de um DECIMAL JSON não é o texto que o gate grava: `true` dá «True» e `1.0` dá «1.0»,
e nenhum dos dois é «1». A linha `dispatcher_complete` PASS|FAIL passava então por veredito de verdade, e entrava em `mergeadas` e `revisadas` mesmo que quem editou o arquivo à mão quisesse dizer «ensaio» (`true`).
O gatilho é o `quality-gate.jsonl` editado à mão ou outro escritor: o gate só grava TEXTO (`jq --arg dry_run "${DRY_RUN:-0}"`), então hoje isso não dispara. O defeito é de leitura, e a leitura que não entende o que lê tem de dizer «não sei».

Contrato (o mesmo dos irmãos do wa-0ggd8s):
  · `dry_run` BOOLEANO ou DECIMAL numa linha PASS|FAIL → não dá para saber se é ensaio: a linha NÃO vira veredito (não inventa merge) e entra em `ilegiveis`, nunca some;
  · fora disso nada muda, e o que o dispatcher entende como ensaio é só o texto exato «1» (`[ "$DRY_RUN" = "1" ]`): o inteiro 1 vale como «1»; «0», 0, nulo e QUALQUER OUTRO TEXTO («true» inclusive) são rodada de verdade
    e seguem contando. Isto trava o conserto largo demais: tornar ilegível todo texto que não seja «0»/«1» jogaria fora o merge real de um `DRY_RUN=true`, que o dispatcher roda e mergeia;
  · linha que não é veredito (`SKIPPED_*`...) com `dry_run` assim NÃO vira `fecho` e entra em `ilegiveis` (ga-rmb4fe5 trocou o «nem contada nem ilegível» daqui: desde o ga-qzosno7 essa linha fecha envio, e o silêncio deixou de ser inofensivo).

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_dry_run_booleano_decimal.py`. Casos extras vão em OUTRO arquivo.
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import GATE, M, Mundo, V, W  # noqa: E402

GATE_JSONL = "/.gc/quality-gate.jsonl"
LIMPA = ("2026-12-06T15:10:00Z", "ga-b", "PASS", "r2")  # um veredito de verdade ao lado, para provar que a leitura segue


class TestDryRunBooleanoEDecimal(Mundo):
    def gate_jsonl(self, *linhas):
        W(self.city + GATE_JSONL, "\n".join(linhas) + "\n")
        return self.city + GATE_JSONL

    def vereditos(self, f):
        return [d["bead"] for _, k, d in f.ev if k == "veredito"]

    def test_dry_run_booleano_ou_decimal_numa_linha_de_veredito_e_ilegivel_e_nao_vira_merge(self):
        for valor in (True, False, 1.0, 0.0, 0.5):
            with self.subTest(dry_run=valor):
                path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1", dry=valor), V(*LIMPA))
                f = M.ler_gate(path)
                self.assertEqual((f.estado, f.ilegiveis, self.vereditos(f)), ("ok", 1, ["ga-b"]))

    def test_dry_run_booleano_ou_decimal_vale_tambem_para_o_fail(self):
        path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "FAIL", "r1", dry=True), V(*LIMPA))
        f = M.ler_gate(path)
        self.assertEqual((f.ilegiveis, self.vereditos(f)), (1, ["ga-b"]))

    def test_dry_run_booleano_numa_linha_que_nao_e_veredito_e_ilegivel_e_nao_fecha(self):
        path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-d", "SKIPPED_BEAD_CLOSED", "r5", dry=True), V("2026-12-06T15:05:00Z", "ga-e", "SKIPPED_BEAD_CLOSED", "r6", dry=0.5))
        f = M.ler_gate(path)
        self.assertEqual((f.estado, f.ilegiveis, f.ev), ("ok", 2, []))

    def test_dry_run_texto_ou_inteiro_segue_como_o_dispatcher_le(self):
        # só o «1» (texto ou inteiro) é ensaio e fica de fora, sem ser ilegível; «0», 0, nulo e outro texto («true» de um DRY_RUN=true que roda e mergeia) são veredito de verdade
        casos = (("ga-a", "1", False), ("ga-b", 1, False), ("ga-c", "0", True), ("ga-d", 0, True), ("ga-e", None, True), ("ga-f", "true", True), ("ga-g", "True", True), ("ga-h", "", True))
        path = self.gate_jsonl(GATE[0], *[V("2026-12-06T15:%02d:00Z" % i, bead, "PASS", "r%d" % i, dry=valor) for i, (bead, valor, _) in enumerate(casos)])
        f = M.ler_gate(path)
        self.assertEqual((f.ilegiveis, self.vereditos(f)), (0, [bead for bead, _, conta in casos if conta]))


class TestNoRelatorio(Mundo):
    # um veredito limpo (ga-a) e um com `dry_run` booleano (ga-c, bead que o fixture conhece sem rótulo): só o ga-a é merge
    gate = [GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1"), V("2026-12-06T15:20:00Z", "ga-c", "PASS", "r3", dry=True)]

    def test_o_relatorio_nao_conta_o_booleano_como_merge_e_mostra_a_linha_em_ilegiveis(self):
        rel = self.rel()
        h = self.dia(rel, "2026-12-06")
        self.assertEqual((rel["fontes"]["gate_jsonl"]["ilegiveis"], h["mergeadas"]["valor"], h["revisadas"]["valor"]), (1, 1, 1))


if __name__ == "__main__":
    unittest.main()
