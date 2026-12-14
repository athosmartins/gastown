"""wa-0ggd8s (raro do gate de wa-0wdqt8): um JSON que DECODIFICA fundo mas estoura depois, no `str()`, derrubava o funil inteiro.

O conserto do wa-0wdqt8 cobriu o decodificador: `json.loads` num texto de milhões de níveis levanta `RecursionError`, e as leituras passaram a pegar `JSON_RUIM`. O irmão que ele deixou fica na
faixa entre o que o decodificador aguenta e o que o `str()` aguenta: no Python 3.14.10 (mini, medido em 11/12) o decodificador chega a ~116 mil níveis e o `str()` de 100 mil estoura. Esse valor
decodifica sem erro, passa por qualquer `try` do decodificador e estoura DEPOIS, quando o código faz `str(valor)`: `RecursionError` sobe até o `main` (exit 3, «erro interno») e o relatório do Painel
› Funil de produção não sai. Custo extra medido: o `str()` de 100 mil níveis gasta ~17 s de CPU antes de estourar e o de 50 mil passa depois de ~10 s, então o bug também queima CPU a cada linha torta.
O gatilho é arquivo editado à mão ou resposta torta do provider (os escritores de verdade emitem escalar). Três leituras tiravam `str()` de um valor de fora sem olhar o tipo:
  · `ler_gate`: `str(d.get("dry_run")) != "1"` (o revisor citou);
  · `ler_freio`: `str(v.get("reason") or "sem motivo")` (o revisor citou);
  · `remerge()`: `str(d.get("remerge")) == "1"` (a mesma CLASSE, que o revisor não citou: toda linha de veredito passa por ela).
O contrato é o de sempre: o que não se consegue ler é «ilegível», nunca um crash e nunca um número inventado. Valor que não é escalar (lista ou objeto, fundo ou raso) nunca entra em `str()`:
  · `dry_run` assim numa linha PASS|FAIL: não dá para saber se é rodada de ensaio, então a linha NÃO vira veredito (não inventa merge) e entra em `ilegiveis`, nunca some;
  · `reason` assim: o veredito (`ok` e o exit) continua lido, só o motivo vira «motivo ilegível» (host fechado continua `fechada`, nunca `nao_medido` nem aberto);
  · `remerge` assim: não é remerge (igual ao campo ausente): a linha segue contando como revisada e como tentativa.

Dois jeitos de provar, porque o aninhamento de verdade só existe onde o decodificador chega a ele (o teste pula, dizendo por quê, num interpretador que não chega):
  · `Bomba`: lista cujo `str()` levanta `RecursionError` na hora, igual em qualquer plataforma e sem gastar 17 s;
  · o aninhamento real de 100 mil níveis, pela leitura e pela linha de comando.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_production_funnel_valor_fundo_decodificavel.py`. Casos extras vão em OUTRO arquivo.
"""
import contextlib
import json
import os
import subprocess
import sys
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_production_funnel import AGORA, GATE, J, M, SCRIPT, Mundo, T, V, W  # noqa: E402

N = 100_000                      # níveis: decodifica (o limite é ~116 mil) e o `str()` do valor estoura depois de ~17 s de CPU (o corpo nunca vai na mensagem de falha: 200 KB)
FUNDO = "[" * N + "]" * N
MOTIVO_ILEGIVEL = "motivo ilegível"
GATE_JSONL = "/.gc/quality-gate.jsonl"
BOMBA = "BOMBA"                  # no texto do JSON; depois de decodificado o valor vira uma `Bomba`


def decodifica_o_fundo():
    try:
        return isinstance(json.loads(FUNDO), list)
    except RecursionError:
        return False


DECODIFICA = decodifica_o_fundo()


class Bomba(list):
    """Uma lista (não escalar) cujo `str()`/`repr()` estoura RecursionError, como o de um valor fundo de verdade, só que na hora e igual em qualquer plataforma. Não vazia: vazia seria falsa."""

    def __str__(self):
        raise RecursionError("str() de um valor fundo")

    __repr__ = __str__


def _troca_bomba(v):
    return {k: Bomba([1]) if x == BOMBA else x for k, x in v.items()} if isinstance(v, dict) else v


@contextlib.contextmanager
def valor_bomba():
    """Dentro do bloco, todo objeto JSON decodificado com o texto «BOMBA» num valor sai com uma `Bomba` no lugar: o resto da leitura é o código de verdade."""
    real = json.loads
    with mock.patch.object(json, "loads", lambda s, *a, **k: _troca_bomba(real(s, *a, **k))):
        yield


class TestNaoEscalarNuncaChegaAoStr(Mundo):
    def gate_jsonl(self, *linhas):
        W(self.city + GATE_JSONL, "\n".join(linhas) + "\n")
        return self.city + GATE_JSONL

    def test_dry_run_nao_escalar_numa_linha_de_veredito_e_ilegivel_e_nao_vira_merge(self):
        path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1", dry=BOMBA), V("2026-12-06T15:10:00Z", "ga-b", "PASS", "r2"))
        with valor_bomba():
            f = M.ler_gate(path)
        self.assertEqual((f.estado, f.ilegiveis, [(k, d["bead"]) for _, k, d in f.ev]), ("ok", 1, [("veredito", "ga-b")]))

    def test_dry_run_nao_escalar_numa_linha_que_nao_e_veredito_e_ilegivel_e_nao_fecha(self):
        path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-d", "SKIPPED_BEAD_CLOSED", "r5", dry=BOMBA))
        with valor_bomba():
            f = M.ler_gate(path)
        self.assertEqual((f.estado, f.ilegiveis, f.ev), ("ok", 1, []))  # ga-rmb4fe5: antes 0 (a linha sumia); desde o ga-qzosno7 ela fecha envio, então ilegível não pode ficar calado

    def test_dry_run_escalar_segue_como_antes(self):
        # 1 (inteiro) é ensaio como "1"; nulo e "0" não são, e o veredito conta; nenhum deles é ilegível. O decimal (0.5) estava aqui como «veredito que conta» e mudou no wa-2dd69l: decimal e booleano são ilegíveis (test_production_funnel_dry_run_booleano_decimal.py)
        path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1", dry=1), V("2026-12-06T15:10:00Z", "ga-b", "PASS", "r2", dry=None),
                               V("2026-12-06T15:20:00Z", "ga-c", "FAIL", "r3", dry="0"), V("2026-12-06T15:30:00Z", "ga-d", "PASS", "r4", dry="1"))
        f = M.ler_gate(path)
        self.assertEqual((f.ilegiveis, [d["bead"] for _, k, d in f.ev if k == "veredito"]), (0, ["ga-b", "ga-c"]))

    def test_freio_com_motivo_nao_escalar_le_o_veredito_e_diz_que_o_motivo_e_ilegivel(self):
        for rc, ok in ((1, False), (0, True)):
            corpo = '{"ok": %s, "reason": "%s"}' % (json.dumps(ok), BOMBA)
            with valor_bomba(), mock.patch.object(M, "run", return_value=(rc, corpo)):
                self.assertEqual(M.ler_freio(self.city, "srv"), (ok, MOTIVO_ILEGIVEL), "rc %d" % rc)

    def test_freio_com_motivo_escalar_segue_como_antes(self):
        for reason, esperado in (("disco  baixo\n", "disco baixo"), (503, "503"), (None, "sem motivo"), ("", "sem motivo")):
            with mock.patch.object(M, "run", return_value=(1, json.dumps({"ok": False, "reason": reason}))):
                self.assertEqual(M.ler_freio(self.city, "srv"), (False, esperado), repr(reason))

    def test_host_sem_sessao_com_freio_fechado_e_motivo_nao_escalar_segue_fechada(self):
        W(self.city + "/.gc/session-ssh.json", json.dumps({"hosts": {"srv": {"cap": 4}}}))
        with valor_bomba(), mock.patch.object(M, "run", side_effect=[(0, ""), (1, '{"ok": false, "reason": "%s"}' % BOMBA)]):   # 0 sessões vivas e o freio fechado, sem motivo legível
            v = M.ler_vagas(self.city, T)["srv"]
        self.assertEqual((v["estado"], v["cap"]), ("fechada", 4))
        self.assertIn(MOTIVO_ILEGIVEL, v["nota"])

    def test_remerge_nao_escalar_nao_e_remerge_e_o_resto_segue_contando_a_tentativa(self):
        self.assertFalse(M.remerge({"remerge": Bomba([1])}))
        path = self.gate_jsonl(GATE[0], V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1", remerge=BOMBA))
        with valor_bomba():
            f = M.ler_gate(path)
            prim = M.primeiras(f)
        self.assertEqual(prim, [(M._utc("2026-12-06T15:00:00Z"), "prim", True)])   # não é remerge: o veredito é a 1ª tentativa do bead

    def test_remerge_escalar_segue_como_antes(self):
        for valor, esperado in (("1", True), (1, True), ("0", False), (None, False), (True, False)):
            self.assertIs(M.remerge({"remerge": valor}), esperado, repr(valor))
        self.assertFalse(M.remerge({}))


class TestValorFundoQueDecodificaDeVerdade(Mundo):
    # um veredito limpo, um com `dry_run` fundo (ilegível: não vira merge) e um com `remerge` fundo (não é remerge: conta)
    gate = [GATE[0], J("2026-12-06T13:00:00Z", "guard_queued", bead="ga-a", marker="m1"),
            V("2026-12-06T15:00:00Z", "ga-a", "PASS", "r1"),
            V("2026-12-06T15:10:00Z", "ga-b", "PASS", "r2", dry="@@").replace('"@@"', FUNDO),
            V("2026-12-06T15:20:00Z", "ga-c", "PASS", "r3", remerge="@@").replace('"@@"', FUNDO)]

    def setUp(self):
        if not DECODIFICA:
            self.skipTest("o decodificador deste interpretador não chega a %d níveis: o valor que decodifica e estoura no str() não existe aqui (os casos da Bomba cobrem)" % N)
        super().setUp()

    def test_o_texto_de_teste_decodifica_como_lista_aninhada_fundo(self):
        # a premissa de todos os casos: DECODIFICA (RecursionError aqui seria o decodificador, a classe do wa-0wdqt8). Que o `str()` estoura fica na docstring: custa ~17 s de CPU, não se paga em todo teste
        self.assertIsInstance(json.loads(FUNDO), list)

    def test_ler_gate_com_dry_run_e_remerge_fundos_le_o_resto_e_conta_a_linha_do_dry_run_como_ilegivel(self):
        f = M.ler_gate(self.city + GATE_JSONL)
        self.assertEqual((f.estado, f.ilegiveis, [d["bead"] for _, k, d in f.ev if k == "veredito"]), ("ok", 1, ["ga-a", "ga-c"]))
        self.assertFalse(M.remerge(next(d for _, k, d in f.ev if k == "veredito" and d["bead"] == "ga-c")))

    def test_freio_com_reason_fundo_le_o_veredito_e_diz_que_o_motivo_e_ilegivel(self):
        with mock.patch.object(M, "run", return_value=(1, '{"ok": false, "reason": %s}' % FUNDO)):
            self.assertEqual(M.ler_freio(self.city, "srv"), (False, MOTIVO_ILEGIVEL))

    def test_pela_linha_de_comando_sai_0_e_nao_3_e_conta_so_o_que_leu(self):
        env = dict(os.environ, TZ="America/Sao_Paulo", BD_BIN=self.bd, GC_BIN=self.gc)
        p = subprocess.run([sys.executable, "-I", SCRIPT, "--city", self.city, "--agora", AGORA, "--json"], env=env, capture_output=True, text=True, timeout=600)
        self.assertEqual(p.returncode, 0, p.stderr[-300:])
        rel = json.loads(p.stdout)
        dia = next(r for r in rel["dias"] if r["dia"] == "2026-12-06")
        # mergeadas e revisadas: o ga-a e o ga-c (o ga-b tem `dry_run` ilegível e fica fora); o ga-b é a 1 linha de `ilegiveis`
        self.assertEqual((rel["fontes"]["gate_jsonl"]["ilegiveis"], dia["mergeadas"]["valor"], dia["revisadas"]["valor"]), (1, 2, 2))


if __name__ == "__main__":
    unittest.main()
