#!/usr/bin/env python3
"""test_esteira_relogio_instalado_repro.py (ga-yswd1os, reaberta 15/12): reproduz «o relógio de 2 h da esteira está no repo e NÃO está no ar».
O código do relógio (`esteira-destravador.py gatilho --relogio`) entrou no merge de 13/12, mas o job launchd que o roda ficou como
docs/runbooks/esteira-destravador-gatilho.plist.example («pronta, NÃO instalada»): `launchctl print gui/501/com.gascity.esteira-destravador-gatilho`
diz «Could not find service» e as rodadas seguem a ~3-4 h de intervalo, presas ao rodízio do despachante de orders. Este teste cobre a parte que
o REPO controla da instalação: o plist em scripts/, a vigia de presença (daemon-presence-watchdog.sh: DPW_CRITICAL + heartbeat) e a camada do mini 64
(scripts/mini64/camadas.tsv). Que o job está CARREGADO no mini é `launchctl print`, não um teste de repo: fica na bead -t ops.
`python3 -B -I .gascity-gastown-hq/scripts/test_esteira_relogio_instalado_repro.py` (HQ_UNDER_TEST=<cópia da cidade> roda contra um mutante)."""
import os, plistlib, re, sys, unittest  # noqa: E401

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
HQ = os.environ.get("HQ_UNDER_TEST") or os.path.dirname(HERE)
LABEL = "com.gascity.esteira-destravador-gatilho"
PLIST = os.path.join(HQ, "scripts", LABEL + ".plist")
EXEMPLO = os.path.join(HQ, "docs", "runbooks", "esteira-destravador-gatilho.plist.example")
DPW = os.path.join(HQ, "scripts", "daemon-presence-watchdog.sh")
CAMADAS = os.path.join(HQ, "scripts", "mini64", "camadas.tsv")


def le(caminho):
    # vazio → "" (arquivo sem conteúdo = sem linha, o teste reprova); falhou/ilegível → o teste ERRA com o motivo (nunca vira "" calado)
    with open(caminho, encoding="utf-8") as f:
        return f.read()


def plist():
    with open(PLIST, "rb") as f:
        return plistlib.load(f)


class RelogioInstalado(unittest.TestCase):
    def test_o_plist_do_relogio_esta_em_scripts_e_nao_so_como_exemplo(self):
        # a vigia de presença só enxerga com.gascity.* em scripts/; um .example em docs/ nunca é carregado por ninguém
        self.assertTrue(os.path.isfile(PLIST), "falta scripts/%s.plist: o relógio de 2 h ficou como .example e nunca foi instalado" % LABEL)
        p = plist()
        self.assertEqual(p.get("Label"), LABEL)
        self.assertEqual(p["ProgramArguments"][-2:], ["gatilho", "--relogio"], "o job tem de rodar `gatilho --relogio` (a perna do relógio de parede)")
        self.assertIsInstance(p.get("StartInterval"), int)

    def test_o_exemplo_saiu_de_docs_runbooks(self):
        # git mv, não cópia: duas versões do mesmo plist envelhecem separadas (o cabeçalho do próprio .example manda mover)
        self.assertFalse(os.path.exists(EXEMPLO), "o .example continua em docs/runbooks: o plist de scripts/ nasce de um git mv, não de uma cópia")

    def test_a_vigia_de_presenca_tem_o_heartbeat_do_log_do_proprio_script(self):
        # o heartbeat é esteira-destravador.log (uma linha por execução), NÃO o .out do plist (que a execução normal nunca escreve: daria WEDGE a cada varredura)
        m = re.search(r"^%s\|\$HQ/\.gc/logs/(\S+)\|(\d+)$" % re.escape(LABEL), le(DPW), re.M)
        self.assertIsNotNone(m, "daemon-presence-watchdog.sh não tem a linha de heartbeat do %s" % LABEL)
        self.assertEqual(m.group(1), "esteira-destravador.log")
        self.assertGreater(int(m.group(2)), 2 * plist()["StartInterval"], "o limite do heartbeat tem de ficar acima de 2x o StartInterval")

    def test_a_vigia_de_presenca_trata_o_relogio_como_critico(self):
        # DPW_CRITICAL: relógio fora do ar sem alarme foi exatamente o que aconteceu (o job nunca existiu e ninguém viu)
        m = re.search(r'^DPW_CRITICAL="\$\{DPW_CRITICAL:-([^}]*)\}"$', le(DPW), re.M)
        self.assertIsNotNone(m, "não achei a lista DPW_CRITICAL (formato mudou?)")
        self.assertIn(LABEL, m.group(1).split(), "o %s não está em DPW_CRITICAL" % LABEL)

    def test_o_mini64_tem_linha_propria_para_o_job(self):
        # regra do camadas.tsv: plist novo de com.gascity.* pede linha própria, senão reprova mini64.selftest.sh (S6)
        linhas = [l.split("\t") for l in le(CAMADAS).splitlines() if l and not l.startswith("#") and not l.startswith("@")]
        proprias = [c for c in linhas if len(c) >= 3 and LABEL.startswith(c[0]) and c[0].startswith("com.gascity.esteira")]
        self.assertTrue(proprias, "scripts/mini64/camadas.tsv não tem linha própria para %s" % LABEL)

    # --- controles: o que JÁ vale hoje e um conserto torto pode quebrar ---
    def test_controle_o_script_do_relogio_existe_e_aceita_a_opcao(self):
        src = le(os.path.join(HQ, "scripts", "esteira-destravador.py"))
        self.assertIn("--relogio", src)

    def test_controle_o_heartbeat_nao_e_o_out_do_plist(self):
        # se o plist (quando existir) apontasse o heartbeat para um .out que o script nunca escreve, a vigia daria WEDGE; este controle fica de pé
        self.assertNotIn("esteira-destravador-gatilho.out|", le(DPW))


if __name__ == "__main__":
    unittest.main(verbosity=2)
