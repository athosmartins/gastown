"""ga-z7wcapj: o MBP dormia entre sessões e sumia da rede (13/12, do ~03:20 ao fim do dia, com o Athos fora e o offload ligado).

A trava de sono da ga-sb2oyz0 (`caffeinate -i -s -w $$` no lançador) só vive ENQUANTO há sessão da cidade no MBP. Entre sessões nada segurava o notebook: ele dormia, saía do
Tailscale e o Pilot não mandava mais nada porque o host não respondia. Ciclo morto.

A regra nova mora NO MBP (`scripts/mbp-keepawake.sh`, que o LaunchAgent roda em laço): segura o sistema acordado quando as QUATRO coisas valem juntas, e solta quando qualquer uma falha.
  1. o mini autorizou: `~/gt-remote/OFFLOAD_LEASE` existe e foi renovado há menos de `KEEPAWAKE_LEASE_TTL_S` (1800 s). É a bandeira de offload do mini, replicada COM PRAZO: se o mini some
     ou o offload é desligado com o MBP fora do ar, a autorização vence sozinha em vez de segurar o notebook para sempre;
  2. o Athos não pausou (`~/gt-remote/PAUSE`);
  3. o Athos está fora: a mesma regra de presença do offload (`mbp-presence.sh`: tela bloqueada, ou 10 min sem teclado/mouse e nenhum app segurando a tela);
  4. o MBP está na tomada (`caffeinate -s` só vale na tomada; na bateria segurar o sono esgotaria o notebook dele).
Toda leitura que falha ou vem ilegível cai em «não segura» (o estado inerte: o sono volta a ser do macOS), nunca em «segura».

`mbp-keepawake.sh check` só DECIDE (imprime `hold=on|off`, `why=<motivo>` e as leituras) e sai 0; quem aplica a decisão (sobe e solta o `caffeinate`) é o comando `run`.

Testes da reprodução (travados por repro-lock): rode `python3 -I .gascity-gastown-hq/scripts/test_mbp_keepawake_decisao.py`. Casos extras vão em OUTRO arquivo.
"""
import os
import stat
import subprocess
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "mbp-keepawake.sh")
BASH = "/bin/bash" if os.path.exists("/bin/bash") else "bash"   # no MBP é o bash 3.2 da Apple: o teste o usa quando existe

# ioreg falso, no formato REAL medido no MBP (o mesmo do selftest do mbp-run: dict raiz com IOConsoleUsers[{CGSSessionScreenIsLocked, kCGSSessionOnConsoleKey}]).
# STUB_LOCKED: 1 bloqueada · 0 sem a marca · fail (ioreg sai 1) · STUB_IDLE_S: segundos · fail · none
IOREG = r"""#!/usr/bin/env bash
lk=${STUB_LOCKED:-1}; idle=${STUB_IDLE_S:-5000}
case "$*" in
  *"-n Root"*)
    [ "$lk" = fail ] && exit 1
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0">\n<dict>\n'
    printf '\t<key>IOConsoleUsers</key>\n\t<array>\n\t\t<dict>\n'
    [ "$lk" = 1 ] && printf '\t\t\t<key>CGSSessionScreenIsLocked</key>\n\t\t\t<true/>\n'
    printf '\t\t\t<key>kCGSSessionIDKey</key>\n\t\t\t<integer>257</integer>\n\t\t\t<key>kCGSSessionOnConsoleKey</key>\n\t\t\t<true/>\n\t\t</dict>\n\t</array>\n</dict>\n</plist>\n' ;;
  *"-c IOHIDSystem"*)
    case "$idle" in fail) exit 1 ;; none) exit 0 ;; esac
    printf '      | |   "HIDIdleTime" = %s000000000\n' "$idle" ;;
esac
"""
# plutil falso: só o que a biblioteca de presença pede (`-extract <caminho> raw -o - -`), lido com o plistlib; caminho que não existe sai 1, como o de verdade
PLUTIL = r"""#!/usr/bin/env python3
import plistlib, sys
a = sys.argv[1:]
if a[:1] != ["-extract"] or a[2:] != ["raw", "-o", "-", "-"]:
    sys.exit(64)
try:
    cur = plistlib.loads(sys.stdin.buffer.read())
    for k in a[1].split("."):
        cur = cur[int(k)] if isinstance(cur, list) else cur[k]
except Exception:
    sys.exit(1)
print(("true" if cur else "false") if isinstance(cur, bool) else len(cur) if isinstance(cur, (list, dict)) else cur)
"""
# pmset falso: `-g assertions` (STUB_HOLD = PreventUserIdleDisplaySleep) e `-g batt` (STUB_POWER ac|battery; STUB_PMSET_FAIL=1 falha)
PMSET = r"""#!/usr/bin/env bash
case "$*" in *assertions*)
  printf 'Assertion status system-wide:\n   BackgroundTask                 0\n   PreventUserIdleDisplaySleep    %s\n   PreventSystemSleep             0\n' "${STUB_HOLD:-0}"
  exit 0 ;;
esac
[ "${STUB_PMSET_FAIL:-0}" = 1 ] && exit 1
if [ "${STUB_POWER:-ac}" = ac ]; then src="AC Power"; else src="Battery Power"; fi
printf "Now drawing from '%s'\n -InternalBattery-0 (id=1)\t%s%%; discharging; 3:00 remaining present: true\n" "$src" "${STUB_BATT:-90}"
"""


class TestDecisaoDeSegurarOSono(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = os.path.join(tmp.name, "home")
        self.gt = os.path.join(self.home, "gt-remote")
        self.fake = os.path.join(tmp.name, "fake")
        os.makedirs(self.gt)
        os.makedirs(self.fake)
        for nome, corpo in (("ioreg", IOREG), ("plutil", PLUTIL), ("pmset", PMSET)):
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

    def check(self, **estado):
        """Roda `mbp-keepawake.sh check` num HOME de teste, com ioreg/plutil/pmset falsos na frente do PATH. Estado padrão: o Athos fora (tela bloqueada) e o MBP na tomada."""
        self.assertTrue(os.path.isfile(SCRIPT), "scripts/mbp-keepawake.sh não existe: nada segura o sono do MBP entre sessões")
        env = {"PATH": self.fake + ":/usr/bin:/bin", "HOME": self.home, "LC_ALL": "C"}
        env.update({"STUB_" + k.upper(): str(v) for k, v in dict(dict(locked=1, idle_s=5000, hold=0, power="ac"), **estado).items()})
        p = subprocess.run([BASH, SCRIPT, "check"], env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        r = dict(l.split("=", 1) for l in p.stdout.splitlines() if "=" in l)
        self.assertIn(r.get("hold"), ("on", "off"), p.stdout)
        return r

    def test_lease_fresco_athos_fora_e_tomada_seguram_o_sono_mesmo_sem_nenhuma_sessao(self):
        self.lease(60)
        self.assertEqual(self.check()["hold"], "on")   # tela bloqueada

    def test_dez_minutos_sem_teclado_nem_mouse_tambem_e_fora(self):
        self.lease(60)
        self.assertEqual(self.check(locked=0, idle_s=600)["hold"], "on")

    def test_o_athos_no_teclado_solta_a_trava(self):
        self.lease(60)
        r = self.check(locked=0, idle_s=30)
        self.assertEqual(r["hold"], "off")
        self.assertIn("uso", r["why"])

    def test_app_segurando_a_tela_acesa_nao_e_fora_mesmo_sem_teclado(self):
        self.lease(60)   # reunião/vídeo: sem tecla há 5000 s, mas a tela está em uso
        self.assertEqual(self.check(locked=0, idle_s=5000, hold=1)["hold"], "off")

    def test_sem_lease_o_mini_nao_autorizou_e_nao_segura(self):
        r = self.check()
        self.assertEqual(r["hold"], "off")
        self.assertIn("lease", r["why"])

    def test_lease_vencido_nao_segura(self):
        self.lease(7200)   # o mini parou de renovar há 2 h (offload desligado com o MBP fora, mini fora do ar): a autorização vence sozinha
        r = self.check()
        self.assertEqual(r["hold"], "off")
        self.assertIn("lease", r["why"])

    def test_pausa_do_athos_nao_segura(self):
        self.lease(60)
        with open(os.path.join(self.gt, "PAUSE"), "w", encoding="utf-8") as f:
            f.write("origem=mbp\n")
        r = self.check()
        self.assertEqual(r["hold"], "off")
        self.assertIn("paus", r["why"])

    def test_na_bateria_nao_segura(self):
        self.lease(60)
        r = self.check(power="battery")
        self.assertEqual(r["hold"], "off")
        self.assertIn("tomada", r["why"])

    def test_tomada_ilegivel_nao_segura(self):
        self.lease(60)
        self.assertEqual(self.check(pmset_fail=1)["hold"], "off")   # `pmset -g batt` falhou: não sei se há tomada

    def test_presenca_ilegivel_nao_segura(self):
        self.lease(60)
        self.assertEqual(self.check(locked="fail", idle_s="fail")["hold"], "off")   # ioreg falhou: não sei se o Athos está aqui


if __name__ == "__main__":
    unittest.main()
