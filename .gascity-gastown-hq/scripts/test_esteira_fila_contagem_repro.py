#!/usr/bin/env python3
"""test_esteira_fila_contagem_repro.py (ga-4uabs3g): reproduz o achado RARO que o gate abriu ao aprovar ga-yswd1os em scripts/esteira-destravador.py: `ler_fila` aceita o arquivo da fila do Pilot cujo `count` DISCORDA de len(items). O escritor (_pilot_emit_dispatchable, em pilot-dispatcher.sh) grava count = `jq length` de items, então a discordância tem duas fontes conhecidas: arquivo mexido à mão, ou um `jq length` que falhou (o `|| echo "0"` do escritor grava count 0 ao lado de items cheio). Hoje «count 0 com 30 itens» lê 0 e o gatilho abre uma rodada de dog à toa (fila 0 < 20); «count 30 sem itens» lê 30 («fila ok») e uma fila vazia de verdade passa por cheia; o `status` repete o número torto. O certo é «não sei» (None, «fora do contrato»), que nunca vira 0 nem N.
`python3 -B -I .gascity-gastown-hq/scripts/test_esteira_fila_contagem_repro.py` (ED_UNDER_TEST=<cópia do script> roda contra um mutante). Hoje 9 casos reprovam e 9 controles já passam: o arquivo coerente (inclusive o 0 de verdade) segue valendo, a fila vazia de verdade ainda abre a rodada, e `items` que não é lista segue «fora do contrato» sem exceção (o conserto não pode medir len() antes de olhar o tipo)."""
import contextlib, importlib.util, io, json, os, shutil, sys, tempfile, time, unittest  # noqa: E401
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("ED_UNDER_TEST") or os.path.join(HERE, "esteira-destravador.py")
AGORA = 1800000000
CONTRATO = (None, "arquivo da fila fora do contrato")


def itens(n):
    return [{"id": "ga-%d" % i} for i in range(n)]


class Mundo:
    """Cidade, HOME, estado e relógio de mentira; o script roda em processo, `rodar` (o `gc order run`) só guarda o argv e o painel é um retorno fixo."""

    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix="fila-contagem-")
        self.city, self.home = os.path.join(self.tmp, "city"), os.path.join(self.tmp, "home")
        for d in (os.path.join(self.city, ".gc", "esteira"), os.path.join(self.home, ".gc")):
            os.makedirs(d)
        limpo = {k: v for k, v in os.environ.items() if not k.startswith("ESTEIRA_") and k != "PILOT_DISPATCHABLE_FILE"}  # nenhum botão nem caminho de fora: o teste não lê a fila nem o estado reais da máquina
        self.env, self.disparos = dict(limpo, GC_CITY_PATH=self.city, HOME=self.home, ESTEIRA_NOW=str(AGORA)), []
        with mock.patch.dict(os.environ, self.env, clear=True):
            self.m = importlib.util.module_from_spec(importlib.util.spec_from_file_location("ed", SUT))
            self.m.__spec__.loader.exec_module(self.m)

    def fecha(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def grava(self, caminho, obj):
        with open(caminho, "w") as f:
            json.dump(obj, f)

    def fila(self, count, items):
        self.grava(os.path.join(self.home, ".gc", "pilot-dispatchable.json"), {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(AGORA - 120)), "ttl_seconds": 1800, "count": count, "items": items})

    def estado(self, **kw):
        self.grava(os.path.join(self.city, ".gc", "esteira", "state.json"), kw)

    def main(self, *args):
        """-> (rc, stdout). O `gc order run` não executa: o argv vai para self.disparos e a resposta é rc 0."""
        with mock.patch.dict(os.environ, self.env, clear=True), mock.patch.object(self.m, "rodar", side_effect=lambda argv, prazo: self.disparos.append(argv) or (0, "criado")), mock.patch.object(self.m, "ler_painel", return_value=(None, "painel de mentira")), contextlib.redirect_stdout(io.StringIO()) as out:
            return self.m.main(list(args)), out.getvalue()


class Base(unittest.TestCase):
    def setUp(self):
        self.w = Mundo()
        self.addCleanup(self.w.fecha)


class TestLerFila(Base):
    def le(self, count, items):
        self.w.fila(count, items)
        return self.w.m.ler_fila(AGORA)

    def test_count_que_discorda_dos_itens_e_fora_do_contrato(self):
        for rotulo, count, n in (("count 0 com 30 itens", 0, 30), ("count 30 sem itens", 30, 0), ("count 5 com 7 itens", 5, 7), ("count 7 com 5 itens", 7, 5), ("count 14 com 13 itens", 14, 13), ("count 14 com 15 itens", 14, 15)):
            with self.subTest(rotulo):
                self.assertEqual(self.le(count, itens(n)), CONTRATO)

    def test_controle_arquivo_coerente_segue_valendo(self):
        for rotulo, n in (("0 de verdade", 0), ("14 com 14", 14), ("30 com 30", 30)):
            with self.subTest(rotulo):
                self.assertEqual(self.le(n, itens(n)), (n, None))

    def test_controle_items_que_nao_e_lista_segue_fora_do_contrato_sem_excecao(self):
        for rotulo, items in (("null", None), ("número", 5), ("texto", "x")):  # len(None) e len(5) levantam: o tipo se olha ANTES de contar
            with self.subTest(rotulo):
                self.assertEqual(self.le(3, items), CONTRATO)


class TestGatilho(Base):
    def setUp(self):
        super().setUp()
        self.w.estado(last_start=AGORA - 4000)  # passada 1 h da última rodada: só a fila decide

    def gatilho(self, count, items):
        self.w.fila(count, items)
        return self.w.main("gatilho")[0], len(self.w.disparos)

    def test_count_zero_com_itens_cheios_nao_abre_rodada(self):
        self.assertEqual(self.gatilho(0, itens(30)), (0, 0))

    def test_controle_fila_vazia_de_verdade_abre_rodada(self):
        self.assertEqual(self.gatilho(0, []), (0, 1))

    def test_controle_fila_cheia_e_coerente_nao_abre_rodada(self):
        self.assertEqual(self.gatilho(30, itens(30)), (0, 0))


class TestStatus(Base):
    def status(self, count, items):
        self.w.fila(count, items)
        rc, out = self.w.main("status")
        d = json.loads(out)
        return rc, d["fila"], d["fila_motivo"]

    def test_status_diz_nao_sei_em_vez_do_count_torto(self):
        for rotulo, count, n in (("count 30 sem itens", 30, 0), ("count 0 com 30 itens", 0, 30)):
            with self.subTest(rotulo):
                self.assertEqual(self.status(count, itens(n)), (0, None, CONTRATO[1]))

    def test_controle_status_com_arquivo_coerente_mostra_o_numero(self):
        self.assertEqual(self.status(14, itens(14)), (0, 14, None))


if __name__ == "__main__":
    unittest.main()
