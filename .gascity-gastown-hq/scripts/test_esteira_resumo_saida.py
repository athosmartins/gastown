"""test_esteira_resumo_saida.py (ga-ov8i33a): casos de `resumo_saida` que o teste de reprodução travado não cobre (só avisos, vazio, limite, aviso no meio). Roda: python3 -I scripts/test_esteira_resumo_saida.py"""
import importlib.util, os, sys, unittest  # noqa: E401

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("ED_UNDER_TEST") or os.path.join(HERE, "esteira-destravador.py")
AVISO = 'warning: builtin pack "dolt" on disk differs from the copy embedded in this gc binary'


def modulo():
    spec = importlib.util.spec_from_file_location("esteira_destravador_resumo", SUT)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class TestResumoSaida(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.r = staticmethod(modulo().resumo_saida)

    def test_so_avisos_nao_vira_vazio_e_diz_que_nao_ha_causa(self):
        out = self.r("%s\n%s\n" % (AVISO, AVISO))
        self.assertIn("só avisos", out)
        self.assertIn("2", out)
        self.assertNotIn("builtin pack", out)

    def test_saida_vazia_ou_none_continua_vazia(self):
        self.assertEqual(self.r(""), "")
        self.assertEqual(self.r(None), "")

    def test_aviso_no_meio_sai_e_o_resto_fica_na_ordem(self):
        out = self.r("primeira\n%s\nultima" % AVISO)
        self.assertEqual(out, "primeira | ultima (+1 aviso(s) do gc descartado(s))")

    def test_limite_guarda_o_fim_e_marca_o_corte(self):
        out = self.r("a" * 500 + "FIM", 300)
        self.assertTrue(out.startswith("…"))
        self.assertTrue(out.endswith("FIM"))
        self.assertEqual(len(out), 301)

    def test_maiusculas_do_aviso_tambem_saem(self):
        self.assertNotIn("Warning", self.r("Warning: algo\nErro real"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
