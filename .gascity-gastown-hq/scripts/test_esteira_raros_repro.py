#!/usr/bin/env python3
"""test_esteira_raros_repro.py (ga-jzdvufn): reproduz três achados RARO que o gate abriu ao aprovar ga-hh035n2 em scripts/esteira-destravador.py. (1) Erro de disco ao tomar a lease (mkdir com ENOSPC; rename ou mkdir do roubo de uma lease morta) sai como «OUTRA RODADA ATIVA», exit 4, sem nenhuma rodada ativa e sem o motivo no log. (2) `start` com state.json ilegível segue sem a memória do último início e só o log sabe: a saída que o dog lê não diz nada. (3) `lote COL <dígito>` aceita um dígito que não é ASCII (`str.isdigit()` é True para «²» e «③»), e o `int()` seguinte estoura: exit 70 «exceção não prevista» em vez do exit 64 de uso.
`python3 -B -I .gascity-gastown-hq/scripts/test_esteira_raros_repro.py` (ED_UNDER_TEST=<cópia do script> roda contra um mutante). O código roda em processo, com cidade e estado de mentira, e o erro de disco é injetado por caminho; o painel é um retorno fixo de ler_painel. Hoje reprovam os casos sem prefixo «controle»; os `test_controle_*` já passam e travam o que um conserto torto quebraria (a rodada realmente ativa, a corrida perdida, a lease morta roubada, o estado legível, o dígito ASCII)."""
import contextlib, errno, importlib.util, io, json, os, shutil, sys, tempfile, time, unittest  # noqa: E401
from unittest import mock

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("ED_UNDER_TEST") or os.path.join(HERE, "esteira-destravador.py")


def injeta(nome, caminho, erro, a_partir_da=1):
    """os.<nome> levanta `erro` na chamada de número `a_partir_da` que recebe `caminho`; as demais vão ao os de verdade."""
    real, n = getattr(os, nome), [0]

    def falso(p, *a, **k):
        if str(p) == caminho:
            n[0] += 1
            if n[0] >= a_partir_da:
                raise erro
        return real(p, *a, **k)

    return mock.patch.object(os, nome, falso)


class Mundo:
    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix="raros-")
        self.city = os.path.join(self.tmp, "city")
        os.makedirs(os.path.join(self.city, ".gc", "esteira"))
        self.agora = int(time.time())
        env = {k: v for k, v in os.environ.items() if not k.startswith("ESTEIRA_")}
        env.update(GC_CITY_PATH=self.city, HOME=self.tmp)
        with mock.patch.dict(os.environ, env, clear=True):  # as constantes do script (LEASE, LOG...) nascem do ambiente no import
            self.m = importlib.util.module_from_spec(importlib.util.spec_from_file_location("ed", SUT))
            self.m.__spec__.loader.exec_module(self.m)
        self.lease, self.estado = self.m.LEASE, self.m.STATE_FILE

    def fecha(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def lease_com(self, idade):
        os.makedirs(self.lease)
        with open(os.path.join(self.lease, "info.json"), "w") as f:
            json.dump({"inicio": 111, "usados": 0}, f)
        os.utime(self.lease, (self.agora - idade,) * 2)

    def grava_estado(self, texto):
        with open(self.estado, "w") as f:
            f.write(texto)

    def painel(self, t):
        p = {n: [] for n, _ in self.m.COLUNAS}
        p["travadas"], p["parcial"], p["hora"] = [{"id": "wa-%d" % i, "title": "T %d" % i} for i in range(3)], [], "10:00"
        return p, None

    def main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), mock.patch.object(self.m, "ler_painel", self.painel):
            rc = self.m.main(list(argv))
        return rc, out.getvalue(), err.getvalue()

    def log(self):
        try:
            with open(self.m.LOG) as f:
                return f.read()
        except FileNotFoundError:
            return ""


class Base(unittest.TestCase):
    def setUp(self):
        self.w = Mundo()
        self.addCleanup(lambda: self.w.fecha())  # fecha o mundo de QUANDO o teste acabou: novo() troca o mundo no meio de um teste

    def novo(self):
        self.w.fecha()
        self.w = Mundo()


class TestErroDeDiscoNaLease(Base):
    def test_mkdir_com_disco_cheio_nao_e_outra_rodada_ativa(self):
        w = self.w
        with injeta("mkdir", w.lease, OSError(errno.ENOSPC, "No space left on device", w.lease)):
            rc, out, _ = w.main("start")
        self.assertEqual(rc, 4, out)  # a main (ga-yswd1os) devolve «LEASE ILEGÍVEL» no mesmo exit 4 da lease que não deu para tomar; o que importa é o texto não dizer «outra rodada ativa»
        self.assertIn("LEASE ILEGÍVEL", out)
        self.assertNotIn("OUTRA RODADA ATIVA", out)
        self.assertIn("No space left on device", out)
        self.assertIn("No space left on device", w.log())
        self.assertFalse(os.path.exists(w.lease))

    def test_rename_negado_no_roubo_nao_e_outra_rodada_ativa(self):
        w = self.w
        w.lease_com(6000)  # morta (> LEASE_S): o start tenta roubá-la
        with injeta("rename", w.lease, PermissionError(errno.EACCES, "Permission denied", w.lease)):
            rc, out, _ = w.main("start")
        self.assertEqual(rc, 4, out)
        self.assertIn("LEASE ILEGÍVEL", out)
        self.assertNotIn("OUTRA RODADA ATIVA", out)
        self.assertIn("Permission denied", w.log())
        self.assertTrue(os.path.isdir(w.lease))  # inerte: a lease morta ficou como estava

    def test_mkdir_com_disco_cheio_depois_do_roubo_nao_e_outra_rodada_ativa(self):
        w = self.w
        w.lease_com(6000)
        with injeta("mkdir", w.lease, OSError(errno.ENOSPC, "No space left on device", w.lease), a_partir_da=2):  # a 1ª chamada é o mkdir que dá FileExistsError; a 2ª, depois do rename e do rmtree
            rc, out, _ = w.main("start")
        self.assertEqual(rc, 4, out)
        self.assertIn("LEASE ILEGÍVEL", out)
        self.assertNotIn("OUTRA RODADA ATIVA", out)
        self.assertIn("No space left on device", w.log())
        self.assertEqual(w.main("start")[0], 0)  # sem o erro, a lease que ficou livre é tomada

    def test_controle_lease_viva_e_outra_rodada_ativa(self):
        w = self.w
        w.lease_com(60)
        rc, out, _ = w.main("start")
        self.assertEqual((rc, "OUTRA RODADA ATIVA (ativa)" in out, os.path.isdir(w.lease)), (4, True, True))

    def test_controle_corrida_do_roubo_perdida_e_outra_rodada_ativa(self):
        w = self.w
        w.lease_com(6000)
        with injeta("rename", w.lease, FileNotFoundError(errno.ENOENT, "No such file or directory", w.lease)):  # outro ladrão já a levou
            rc, out, _ = w.main("start")
        self.assertEqual((rc, "OUTRA RODADA ATIVA (ativa)" in out), (4, True))
        self.novo()
        w = self.w
        w.lease_com(6000)
        with injeta("mkdir", w.lease, FileExistsError(errno.EEXIST, "File exists", w.lease), a_partir_da=2):  # outra rodada abriu a lease entre o rmtree e o mkdir
            rc, out, _ = w.main("start")
        self.assertEqual((rc, "OUTRA RODADA ATIVA (ativa)" in out), (4, True))

    def test_controle_lease_morta_e_roubada(self):
        w = self.w
        w.lease_com(6000)
        rc, out, _ = w.main("start")
        self.assertEqual((rc, "a rodada anterior (início 111) não fechou" in out, os.path.isdir(w.lease)), (0, True, True))


class TestEstadoIlegivelAoDog(Base):
    def test_start_com_estado_ilegivel_avisa_na_saida(self):
        for rotulo, texto in (("json quebrado", "{not json"), ("campo torto", '{"last_start": "ontem"}')):
            with self.subTest(rotulo):
                self.novo()
                self.w.grava_estado(texto)
                rc, out, _ = self.w.main("start")
                self.assertEqual((rc, os.path.isdir(self.w.lease)), (0, True), out)  # a rodada segue e conserta o arquivo
                self.assertIn("AVISO", out)
                self.assertIn("state.json", out)
                with open(self.w.estado) as f:
                    self.assertIsInstance(json.load(f)["last_start"], int)  # o aviso diz que o arquivo foi regravado: foi

    def test_controle_estado_legivel_nao_avisa(self):
        self.w.grava_estado(json.dumps({"last_start": 0}))
        rc, out, _ = self.w.main("start")
        self.assertEqual((rc, "state.json" in out), (0, False))


class TestLoteDigito(Base):
    def test_digito_que_nao_e_ascii_e_uso_e_nao_excecao(self):
        w = self.w
        w.lease_com(10)
        for digito in ("²", "③"):  # «²» e «③»: isdigit() é True, int() levanta ValueError
            with self.subTest(digito):
                rc, out, err = w.main("lote", "travadas", digito, "--rodada", "111")
                self.assertEqual(rc, 64, (out, err))
                self.assertNotIn("EXCEÇÃO", w.log())

    def test_controle_digito_ascii_entrega_e_letra_e_uso(self):
        w = self.w
        w.lease_com(10)
        rc, out, _ = w.main("lote", "travadas", "2", "--rodada", "111")
        self.assertEqual((rc, [ln.split("\t")[0] for ln in out.splitlines()]), (0, ["wa-0", "wa-1"]))
        self.assertEqual(w.main("lote", "travadas", "x", "--rodada", "111")[0], 64)


if __name__ == "__main__":
    unittest.main()
