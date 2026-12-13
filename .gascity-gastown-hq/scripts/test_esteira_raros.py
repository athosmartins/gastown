#!/usr/bin/env python3
"""test_esteira_raros.py (ga-jzdvufn): os casos que completam a trava test_esteira_raros_repro.py (que não muda mais) e que ela deixa passar: o aviso de estado ilegível só sai quando o estado é ilegível (não quando o arquivo ainda não existe), só depois de a rodada ter gravado o arquivo e também com --forcar; o dígito que `lote` aceita é só o ASCII; e o erro de disco REAL (a pasta do estado é um arquivo: ENOTDIR, sem injeção) sai como exit 2, não como «OUTRA RODADA ATIVA». Usa o mundo da trava.
`python3 -B -I .gascity-gastown-hq/scripts/test_esteira_raros.py` (ED_UNDER_TEST=<cópia do script> roda contra um mutante)."""
import os, shutil, sys, unittest  # noqa: E401

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # python3 -I não põe a pasta do script no sys.path
from test_esteira_raros_repro import Base  # noqa: E402


class TestAvisoDeEstado(Base):
    def test_sem_arquivo_ou_com_estado_legivel_nao_avisa(self):
        rc, out, _ = self.w.main("start")  # 1ª vez: o state.json não existe, e vazio não é ilegível
        self.assertEqual((rc, "AVISO" in out), (0, False))
        self.novo()
        self.w.grava_estado('{"last_start": 0}')
        rc, out, _ = self.w.main("start")
        self.assertEqual((rc, "AVISO" in out), (0, False))

    def test_aviso_vale_tambem_com_forcar(self):
        self.w.grava_estado("{not json")
        rc, out, _ = self.w.main("start", "--forcar")
        self.assertEqual((rc, "AVISO" in out, "state.json" in out), (0, True, True))

    def test_rodada_que_nao_gravou_nao_diz_que_regravou(self):
        os.makedirs(self.w.estado)  # um diretório onde devia haver o arquivo: ler e gravar falham
        rc, out, _ = self.w.main("start")
        self.assertEqual((rc, "AVISO" in out, os.path.exists(self.w.lease)), (2, False, False))
        self.assertIn("não consegui gravar", out)


class TestDiscoReal(Base):
    def test_pasta_do_estado_que_e_arquivo_e_erro_de_disco_nao_outra_rodada(self):
        pasta = os.path.dirname(self.w.lease)
        shutil.rmtree(pasta)
        with open(pasta, "w"):
            pass
        rc, out, _ = self.w.main("start")
        self.assertEqual(rc, 4, out)  # exit 4 da main para lease que não deu para tomar; o texto é «LEASE ILEGÍVEL», nunca «outra rodada ativa»
        self.assertIn("LEASE ILEGÍVEL", out)
        self.assertNotIn("OUTRA RODADA ATIVA", out)
        self.assertIn("Not a directory", out)


class TestLoteSoDigitoAscii(Base):
    def test_digito_arabe_indico_e_uso(self):
        self.w.lease_com(10)
        self.assertEqual(self.w.main("lote", "travadas", "٣", "--rodada", "111")[0], 64)  # «٣»: o int() a converteria, mas só o dígito ASCII vale


if __name__ == "__main__":
    unittest.main()
