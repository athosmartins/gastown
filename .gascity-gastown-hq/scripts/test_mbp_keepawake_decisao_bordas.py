"""ga-z7wcapj (casos extras; a decisão central está travada em test_mbp_keepawake_decisao.py): as BORDAS do `mbp-keepawake.sh check`.

O que o arquivo travado não cobre: a fronteira exata do prazo da autorização, autorização com data no futuro (relógio do MBP que voltou, arquivo copiado), prazo configurado com lixo,
biblioteca de presença ausente (instalação pela metade), o `PRESENCE_FORCE_USO` do operador, e a garantia de que `check` só DECIDE: não escreve log, não cria lock, não sobe caffeinate.

Rode: `python3 -I .gascity-gastown-hq/scripts/test_mbp_keepawake_decisao_bordas.py`
"""
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_mbp_keepawake_decisao import BASH, IOREG, PLUTIL, PMSET, SCRIPT  # noqa: E402

CAFFEINATE = "#!/usr/bin/env bash\necho \"start $*\" >> \"$STUB_LOG\"\n"   # se o `check` chamasse o caffeinate, ficaria registrado


class Bordas(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = tmp.name
        self.home = os.path.join(self.d, "home")
        self.gt = os.path.join(self.home, "gt-remote")
        self.fake = os.path.join(self.d, "fake")
        self.log = os.path.join(self.d, "caffeinate.log")
        os.makedirs(self.gt)
        os.makedirs(self.fake)
        for nome, corpo in (("ioreg", IOREG), ("plutil", PLUTIL), ("pmset", PMSET), ("caffeinate", CAFFEINATE)):
            p = os.path.join(self.fake, nome)
            with open(p, "w", encoding="utf-8") as f:
                f.write(corpo)
            os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)

    def lease(self, idade_s):
        p = os.path.join(self.gt, "OFFLOAD_LEASE")
        with open(p, "w", encoding="utf-8") as f:
            f.write("origem=teste\n")
        t = time.time() - idade_s
        os.utime(p, (t, t))

    def check(self, script=SCRIPT, **env):
        e = {"PATH": self.fake + ":/usr/bin:/bin", "HOME": self.home, "LC_ALL": "C", "STUB_LOG": self.log, "STUB_LOCKED": "1", "STUB_POWER": "ac"}
        e.update(env)
        p = subprocess.run([BASH, script, "check"], env=e, capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return dict(l.split("=", 1) for l in p.stdout.splitlines() if "=" in l)

    def test_a_fronteira_do_prazo_padrao_de_1800_s(self):
        self.lease(1700)   # 100 s de folga de cada lado: o relógio é o de verdade e uma máquina carregada leva segundos por `check` (load 100+ em 14/12)
        self.assertEqual(self.check()["hold"], "on")
        self.lease(1900)
        r = self.check()
        self.assertEqual((r["hold"], r["why"]), ("off", "lease_vencido"))

    def test_o_prazo_configurado_vale(self):
        self.lease(100)
        self.assertEqual(self.check(KEEPAWAKE_LEASE_TTL_S="600")["hold"], "on")
        self.lease(900)
        self.assertEqual(self.check(KEEPAWAKE_LEASE_TTL_S="600")["hold"], "off")
        self.assertEqual(self.check(KEEPAWAKE_LEASE_TTL_S="600")["lease_ttl_s"], "600")

    def test_prazo_com_lixo_ou_curto_demais_volta_ao_padrao_e_nunca_a_zero(self):
        self.lease(600)   # abaixo do padrão (1800) com folga: sete `check` seguidos numa máquina carregada não vencem a autorização; um prazo de 0/5/59 a venceria
        for lixo in ("abc", "", "-5", "1.5", "5", "0", "59"):   # menos de 60 s também volta ao padrão: um prazo de 0 soltaria o sono a cada batida
            r = self.check(KEEPAWAKE_LEASE_TTL_S=lixo)
            self.assertEqual((r["hold"], r["lease_ttl_s"]), ("on", "1800"), repr(lixo))

    def test_autorizacao_com_data_no_futuro_nao_segura_porque_nao_se_sabe_a_idade(self):
        self.lease(-3600)   # o mtime está 1 h à frente do relógio do MBP: relógio que voltou, ou arquivo copiado de outra máquina
        r = self.check()
        self.assertEqual((r["hold"], r["why"], r["lease_age_s"]), ("off", "lease_ilegivel", ""))   # nunca uma idade negativa lida como «recém-renovada»

    def test_biblioteca_de_presenca_ausente_solta_com_motivo_proprio(self):
        instalado = os.path.join(self.d, "bin")
        os.makedirs(instalado)
        shutil.copy(SCRIPT, instalado)   # só o script: a instalação pela metade, sem o mbp-presence.sh ao lado
        self.lease(60)
        r = self.check(script=os.path.join(instalado, "mbp-keepawake.sh"))
        self.assertEqual((r["hold"], r["why"]), ("off", "sem_biblioteca_de_presenca"))

    def test_o_operador_pode_forcar_em_uso_e_nunca_forcar_livre(self):
        self.lease(60)
        r = self.check(PRESENCE_FORCE_USO="1")
        self.assertEqual((r["hold"], r["why"]), ("off", "em_uso:forcado"))
        r = self.check(STUB_LOCKED="0", STUB_IDLE_S="30", PRESENCE_FORCE_LIVRE="1")
        self.assertEqual(r["hold"], "off")   # não existe forçar «livre»

    def test_o_check_so_decide_nao_escreve_log_nao_cria_lock_nem_sobe_caffeinate(self):
        self.lease(60)
        self.assertEqual(self.check()["hold"], "on")
        self.assertEqual(sorted(os.listdir(self.gt)), ["OFFLOAD_LEASE"])   # nenhum logs/, nenhum run/
        self.assertFalse(os.path.exists(self.log))

    def test_a_saida_traz_todas_as_leituras_que_o_operador_precisa_para_entender(self):
        self.lease(60)
        r = self.check()
        for chave in ("hold", "why", "lease_age_s", "lease_ttl_s", "power", "presence", "presence_why", "paused"):
            self.assertIn(chave, r)
        self.assertEqual((r["power"], r["presence"], r["presence_why"], r["paused"]), ("ac", "livre", "bloqueada", "0"))
        self.assertTrue(r["lease_age_s"].isdigit() and 60 <= int(r["lease_age_s"]) <= 300, r["lease_age_s"])   # ~60 s mais o que a máquina levou para rodar o `check`

    def test_o_motivo_segue_a_ordem_pausa_antes_de_autorizacao_antes_de_presenca_antes_de_tomada(self):
        # tudo falhando de uma vez: o 1º motivo da ordem é o que o operador lê
        with open(os.path.join(self.gt, "PAUSE"), "w", encoding="utf-8") as f:
            f.write("origem=mbp\n")
        self.assertEqual(self.check(STUB_LOCKED="0", STUB_IDLE_S="5", STUB_POWER="battery")["why"], "pausado")
        os.remove(os.path.join(self.gt, "PAUSE"))
        self.assertEqual(self.check(STUB_LOCKED="0", STUB_IDLE_S="5", STUB_POWER="battery")["why"], "sem_lease")
        self.lease(60)
        self.assertEqual(self.check(STUB_LOCKED="0", STUB_IDLE_S="5", STUB_POWER="battery")["why"], "em_uso:input_recente")
        self.assertEqual(self.check(STUB_POWER="battery")["why"], "sem_tomada")


if __name__ == "__main__":
    unittest.main()
