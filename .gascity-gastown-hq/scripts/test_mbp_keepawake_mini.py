"""ga-z7wcapj (casos extras): o lado do MINI da trava de sono — `mbp-run.sh --keepawake …` e `mbp-offload.sh keepawake …` — e a cadeia inteira até o `caffeinate` do MBP.

O «MBP» deste teste é uma pasta: o `ssh` falso tira as opções e o host e EXECUTA o comando remoto de verdade (bash, `bash -s` com o script de stdin) com HOME apontando para ela; o `rsync` falso copia
para lá; o `launchctl` falso modela bootout/bootstrap/print e, no bootstrap, larga o laço de verdade (o `mbp-keepawake.sh` que o `rsync` acabou de copiar). O `plutil -lint` que valida o plist gerado
é o de verdade do macOS (sem ele, os testes de instalação são pulados). Nada toca o MBP verdadeiro, o launchd nem o Tailscale.

O que isto prova que os outros arquivos não provam: que a autorização concedida pelo mini É o que faz o laço do MBP segurar o sono, e que revogá-la (ou desligar o offload) o solta; que a instalação gera um
LaunchAgent válido e idempotente; que sem a bandeira ninguém concede o sono do notebook; e que MBP inalcançável nunca vira «revoguei» nem «instalei».

Rode: `python3 -I .gascity-gastown-hq/scripts/test_mbp_keepawake_mini.py`
"""
import os
import plistlib
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_mbp_keepawake_decisao import BASH, PMSET  # noqa: E402
from test_mbp_keepawake_laco import CAFFEINATE, IOREG, TAILSCALE, esperar, viva  # noqa: E402

RUN = os.path.join(HERE, "mbp-run.sh")
OFFLOAD = os.path.join(HERE, "mbp-offload.sh")
REAL_PLUTIL = "/usr/bin/plutil"

# plutil falso do «MBP»: `-lint` vai ao de verdade (ou aprova, sem ele) e `-extract … raw` é o que a biblioteca de presença pede (lido com o plistlib)
PLUTIL = r"""#!/usr/bin/env python3
import os, plistlib, sys
a = sys.argv[1:]
if a[:1] == ["-lint"]:
    if os.path.exists("/usr/bin/plutil"):
        os.execv("/usr/bin/plutil", ["plutil"] + a)
    sys.exit(0)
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
SSH = r"""#!/usr/bin/env bash
echo "ssh $*" >> "$STUB_SSH_LOG"
[ "${STUB_UNREACHABLE:-0}" = 1 ] && { echo "ssh: connect to host fakembp port 22: Operation timed out" >&2; exit 255; }
while [ $# -gt 0 ]; do
  case "$1" in -o) shift 2 ;; -*) shift ;; *) break ;; esac
done
shift   # o host
cd "$FAKE_MBP_HOME" || exit 255
export HOME="$FAKE_MBP_HOME" PATH="$FAKE_MBP_PATH"
if [ "$#" -ge 1 ] && [ "$1" = bash ]; then exec "$@"; fi
exec bash -c "$*"
"""
RSYNC = r"""#!/usr/bin/env bash
echo "rsync $*" >> "$STUB_SSH_LOG"
[ "${STUB_UNREACHABLE:-0}" = 1 ] && exit 255
args=("$@"); n=${#args[@]}
src=${args[$((n - 2))]}; dst=${args[$((n - 1))]}
rel=${dst#*:}
mkdir -p "$(dirname "$FAKE_MBP_HOME/$rel")" && cp -p "$src" "$FAKE_MBP_HOME/$rel"
"""
LAUNCHCTL = r"""#!/usr/bin/env bash
echo "launchctl $*" >> "$STUB_SSH_LOG"
st="$HOME/.launchd-loaded"
lockpid() { cat "$HOME/gt-remote/run/keepawake.lock/pid" 2>/dev/null; }
case "$1" in
  bootout)
    [ -f "$st" ] || exit 113
    # o bootout de verdade volta antes de o laço morrer (teardown assíncrono): STUB_BOOTOUT_DELAY adia o kill para o teste reproduzir a janela em que o laço velho ainda é dono do lock
    rm -f "$st"; p=$(lockpid)
    if [ -n "$p" ]; then ( sleep "${STUB_BOOTOUT_DELAY:-0}"; kill "$p" 2>/dev/null ) > /dev/null 2>&1 & fi
    exit 0 ;;
  bootstrap)
    [ "${STUB_BOOTSTRAP_FAIL:-0}" = 1 ] && { echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; }
    [ -f "$3" ] || exit 2
    [ -f "$st" ] && exit 5
    : > "$st"
    ( KEEPAWAKE_TICK_S=0.25 KEEPAWAKE_TAILSCALE_BIN="$FAKE_MBP_BIN/tailscale" nohup /bin/bash "$HOME/gt-remote/bin/mbp-keepawake.sh" run > /dev/null 2>&1 & )
    exit 0 ;;
  print)
    [ -f "$st" ] || { echo "Could not find service" >&2; exit 113; }
    printf '\tstate = running\n\tpid = %s\n\tlast exit code = (never exited)\n' "$(lockpid)" ;;
esac
exit 0
"""
FAKE_RUN = r"""#!/usr/bin/env bash
echo "fake-run: $*" >> "$STUB_SSH_LOG"
echo "saida do mbp-run falso para $*"
exit "${STUB_RUN_RC:-0}"
"""


def escreve(path, corpo, exec_=False):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(corpo)
    if exec_:
        os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)


class Mini(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = tmp.name
        self.minihome = os.path.join(self.d, "minihome")   # o HOME do mini (o mbp-run cria ~/.ssh/cm nele)
        self.mbp = os.path.join(self.d, "mbphome")         # o «MBP»
        self.city = os.path.join(self.d, "city")
        self.bin = os.path.join(self.d, "bin")             # ssh/rsync falsos: o que o mini enxerga
        self.mbpbin = os.path.join(self.d, "mbpbin")       # as ferramentas do «MBP»
        self.slog = os.path.join(self.d, "ssh.log")
        self.clog = os.path.join(self.d, "caffeinate.log")
        for p in (self.minihome, self.mbp, os.path.join(self.city, ".gc", "logs")):
            os.makedirs(p)
        for nome, corpo in (("ssh", SSH), ("rsync", RSYNC), ("fake-run", FAKE_RUN)):
            escreve(os.path.join(self.bin, nome), corpo, True)
        for nome, corpo in (("launchctl", LAUNCHCTL), ("ioreg", IOREG), ("plutil", PLUTIL), ("pmset", PMSET), ("caffeinate", CAFFEINATE), ("tailscale", TAILSCALE)):
            escreve(os.path.join(self.mbpbin, nome), corpo, True)
        self.addCleanup(self.limpar)

    # ---- o «MBP» ----------------------------------------------------------------------------------------------------------------------
    def mbp_path(self, *partes):
        return os.path.join(self.mbp, *partes)

    def lock_pid(self):
        try:
            with open(self.mbp_path("gt-remote", "run", "keepawake.lock", "pid"), encoding="utf-8") as f:
                return int(f.read().strip())
        except (OSError, ValueError):
            return None

    def keeplog(self):
        try:
            with open(self.mbp_path("gt-remote", "logs", "keepawake.log"), encoding="utf-8") as f:
                return f.read().splitlines()
        except OSError:
            return []

    def holders(self):
        return [int(t[15:]) for l in self.keeplog() for t in l.split() if t.startswith("caffeinate_pid=") and t[15:].isdigit()]

    def limpar(self):
        p = self.lock_pid()
        if p:
            try:
                os.kill(p, signal.SIGTERM)
            except OSError:
                pass
        esperar(lambda: not (p and viva(p)), 8)
        for h in self.holders():
            try:
                os.kill(h, signal.SIGKILL)
            except OSError:
                pass
        esperar(lambda: subprocess.run(["pgrep", "-f", self.d], capture_output=True).returncode == 1, 10)

    def sshlog(self):
        try:
            with open(self.slog, encoding="utf-8") as f:
                return f.read().splitlines()
        except OSError:
            return []

    def caffeinate_lines(self):
        try:
            with open(self.clog, encoding="utf-8") as f:
                return f.read().splitlines()
        except OSError:
            return []

    # ---- o mini -----------------------------------------------------------------------------------------------------------------------
    def flag(self, ligada=True, pausa=False):
        for nome, existe in (("mbp-offload.on", ligada), ("mbp-offload.pause", pausa)):
            p = os.path.join(self.city, ".gc", nome)
            if existe:
                escreve(p, "x\n")
            elif os.path.exists(p):
                os.remove(p)

    def env(self, **extra):
        e = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.minihome, "LC_ALL": "C", "MBP_CITY": self.city, "MBP_HOST": "test@fakembp", "MBP_SSH": os.path.join(self.bin, "ssh"),
             "MBP_RSYNC": os.path.join(self.bin, "rsync"), "STUB_SSH_LOG": self.slog, "STUB_LOG": self.clog, "FAKE_MBP_HOME": self.mbp, "FAKE_MBP_BIN": self.mbpbin,
             "FAKE_MBP_PATH": self.mbpbin + ":/usr/bin:/bin:/usr/sbin:/sbin"}
        e.update(extra)
        return e

    def mbprun(self, *args, **env):
        return subprocess.run([BASH, RUN, *args], env=self.env(**env), capture_output=True, text=True, timeout=120)

    def offload(self, *args, **env):
        return subprocess.run([BASH, OFFLOAD, *args], env=self.env(**env), capture_output=True, text=True, timeout=120)

    def lease_path(self):
        return self.mbp_path("gt-remote", "OFFLOAD_LEASE")

    # ---- grant / revoke ---------------------------------------------------------------------------------------------------------------
    def test_grant_sem_a_bandeira_ou_com_a_pausa_do_mini_recusa_99_e_nem_fala_com_o_mbp(self):
        for ligada, pausa in ((False, False), (True, True), (False, True)):
            self.flag(ligada, pausa)
            r = self.mbprun("--keepawake", "grant")
            self.assertEqual(r.returncode, 99, (ligada, pausa, r.stderr))
        self.assertEqual(self.sshlog(), [])   # recusou antes de abrir o ssh
        self.assertFalse(os.path.exists(self.lease_path()))

    def test_grant_grava_a_autorizacao_no_mbp_e_cada_grant_renova_a_hora(self):
        self.flag()
        r = self.mbprun("--keepawake", "grant")
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(self.lease_path(), encoding="utf-8") as f:
            self.assertRegex(f.read(), r"^origem=mini desde=\d{4}-\d\d-\d\dT")
        velho = time.time() - 3600
        os.utime(self.lease_path(), (velho, velho))
        self.assertEqual(self.mbprun("--keepawake", "grant").returncode, 0)
        self.assertGreater(os.path.getmtime(self.lease_path()), time.time() - 60)   # o mtime é a hora da renovação: é o que o MBP lê

    def test_grant_com_o_mbp_inalcancavel_e_98_e_nao_cria_nada(self):
        self.flag()
        r = self.mbprun("--keepawake", "grant", STUB_UNREACHABLE="1")
        self.assertEqual(r.returncode, 98)
        self.assertIn("NÃO foi concedida", r.stderr)

    def test_revoke_apaga_ausente_e_ok_e_inalcancavel_nunca_diz_que_revogou(self):
        self.flag()
        self.assertEqual(self.mbprun("--keepawake", "grant").returncode, 0)
        r = self.mbprun("--keepawake", "revoke")
        self.assertEqual((r.returncode, os.path.exists(self.lease_path())), (0, False))
        self.assertIn("revogada", r.stderr)
        r = self.mbprun("--keepawake", "revoke")
        self.assertEqual(r.returncode, 0)
        self.assertIn("não tinha", r.stderr)
        r = self.mbprun("--keepawake", "revoke", STUB_UNREACHABLE="1")
        self.assertEqual(r.returncode, 98)
        self.assertNotIn("autorização de sono revogada no MBP", r.stderr)   # «não sei se foi revogada» não vira «revoguei»
        self.assertIn("não sei se a autorização de sono foi revogada", r.stderr)

    def test_uso_errado_97_e_host_linux_nao_vale(self):
        for args in (("--keepawake",), ("--keepawake", "talvez")):
            self.assertEqual(self.mbprun(*args).returncode, 97, args)
        self.assertEqual(self.mbprun("--host", "linux", "--keepawake", "status").returncode, 97)

    # ---- install / uninstall / status -------------------------------------------------------------------------------------------------
    @unittest.skipUnless(os.path.exists(REAL_PLUTIL), "precisa do plutil do macOS para validar o plist gerado")
    def test_install_copia_os_arquivos_escreve_um_plist_valido_e_o_laco_largou(self):
        r = self.mbprun("--keepawake", "install")
        self.assertEqual(r.returncode, 0, r.stderr)
        for nome in ("mbp-keepawake.sh", "mbp-presence.sh", "gascity-mbp"):
            p = self.mbp_path("gt-remote", "bin", nome)
            self.assertTrue(os.path.isfile(p) and os.access(p, os.X_OK), nome)
        plist = self.mbp_path("Library", "LaunchAgents", "com.gascity.mbp-keepawake.plist")
        with open(plist, "rb") as f:
            d = plistlib.load(f)
        self.assertEqual(d["Label"], "com.gascity.mbp-keepawake")
        self.assertEqual(d["ProgramArguments"], ["/bin/bash", self.mbp_path("gt-remote", "bin", "mbp-keepawake.sh"), "run"])   # caminho ABSOLUTO do home do MBP (launchd não expande ~)
        self.assertIs(d["RunAtLoad"], True)
        self.assertEqual(d["KeepAlive"], {"SuccessfulExit": False})   # relança na queda e no exit 75; NÃO no exit 0 nem no TERM do bootout
        self.assertGreaterEqual(d["ThrottleInterval"], 10)
        self.assertEqual(d["StandardOutPath"], self.mbp_path("gt-remote", "logs", "keepawake.out"))
        self.assertTrue(d["EnvironmentVariables"]["PATH"].startswith("/usr/bin:/bin"))
        self.assertIn("rodando", r.stderr)
        self.assertTrue(esperar(lambda: self.lock_pid() and viva(self.lock_pid())))
        chamadas = [l for l in self.sshlog() if l.startswith("launchctl")]
        self.assertRegex(chamadas[0], r"^launchctl bootout gui/\d+/com\.gascity\.mbp-keepawake$")   # bootout ANTES do bootstrap: idempotente
        self.assertRegex(chamadas[1], r"^launchctl bootstrap gui/\d+ .*com\.gascity\.mbp-keepawake\.plist$")

    @unittest.skipUnless(os.path.exists(REAL_PLUTIL), "precisa do plutil do macOS para validar o plist gerado")
    def test_install_duas_vezes_troca_o_laco_e_nao_deixa_dois(self):
        self.assertEqual(self.mbprun("--keepawake", "install").returncode, 0)
        primeiro = self.lock_pid()
        # o bootout volta 1,5 s ANTES de o laço velho morrer (como o launchd de verdade): o novo largou, achou o lock ocupado e ficou de reserva. O install só pode dizer «carregado» quando o lock mudar de dono
        r = self.mbprun("--keepawake", "install", STUB_BOOTOUT_DELAY="1.5")
        self.assertEqual(r.returncode, 0, r.stderr)
        segundo = self.lock_pid()
        self.assertNotEqual(primeiro, segundo)   # o bootout do 2º install derrubou o 1º laço e o bootstrap largou outro
        self.assertTrue(esperar(lambda: not viva(primeiro)), "o 1º laço seguiu vivo depois do 2º install")
        self.assertTrue(viva(segundo))
        self.assertEqual([n for n in os.listdir(self.mbp_path("gt-remote", "run")) if n.startswith("keepawake.lock")], ["keepawake.lock"])   # um lock só (o ts.<pid> transitório da batida não é lock)

    @unittest.skipUnless(os.path.exists(REAL_PLUTIL), "precisa do plutil do macOS para validar o plist gerado")
    def test_install_sem_sessao_grafica_diz_que_nada_segura_o_sono_e_deixa_o_plist(self):
        r = self.mbprun("--keepawake", "install", STUB_BOOTSTRAP_FAIL="1")
        self.assertEqual(r.returncode, 98)
        self.assertIn("NADA está segurando o sono", r.stderr)
        self.assertIn("sem sessão gráfica do Athos", r.stderr)   # o diagnóstico CERTO (o bootstrap falhou), não o de «carregou mas o laço não largou», que também termina em «NADA está segurando o sono»
        self.assertNotIn("não largou", r.stderr)
        self.assertTrue(os.path.exists(self.mbp_path("Library", "LaunchAgents", "com.gascity.mbp-keepawake.plist")))   # carrega no próximo login

    def test_install_com_o_mbp_inalcancavel_e_98_sem_dizer_que_instalou(self):
        r = self.mbprun("--keepawake", "install", STUB_UNREACHABLE="1")
        self.assertEqual(r.returncode, 98)
        self.assertNotIn("instalada", r.stderr)

    @unittest.skipUnless(os.path.exists(REAL_PLUTIL), "precisa do plutil do macOS para validar o plist gerado")
    def test_uninstall_descarrega_apaga_o_plist_revoga_e_e_idempotente(self):
        self.flag()
        self.assertEqual(self.mbprun("--keepawake", "install").returncode, 0)
        self.assertEqual(self.mbprun("--keepawake", "grant").returncode, 0)
        pid = self.lock_pid()
        r = self.mbprun("--keepawake", "uninstall")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(self.mbp_path("Library", "LaunchAgents", "com.gascity.mbp-keepawake.plist")))
        self.assertFalse(os.path.exists(self.lease_path()))
        self.assertTrue(esperar(lambda: not viva(pid)))
        self.assertEqual(self.mbprun("--keepawake", "uninstall").returncode, 0)   # de novo: nada a tirar, e não é erro
        self.assertEqual(self.mbprun("--keepawake", "uninstall", STUB_UNREACHABLE="1").returncode, 98)

    @unittest.skipUnless(os.path.exists(REAL_PLUTIL), "precisa do plutil do macOS para validar o plist gerado")
    def test_status_mostra_o_hold_a_autorizacao_e_o_launchagent(self):
        self.flag()
        self.assertEqual(self.mbprun("--keepawake", "install").returncode, 0)
        self.assertEqual(self.mbprun("--keepawake", "grant").returncode, 0)
        self.assertTrue(esperar(lambda: self.holders()))
        r = self.mbprun("--keepawake", "status")
        self.assertEqual(r.returncode, 0, r.stderr)
        for pedaco in ("hold=on (livre:bloqueada)", "autorização do mini: renovada há", "plist: presente", "state = running"):
            self.assertIn(pedaco, r.stdout)
        self.assertEqual(self.mbprun("--keepawake", "status", STUB_UNREACHABLE="1").returncode, 98)

    def test_install_tools_agora_leva_tambem_o_script_da_trava_de_sono(self):
        r = self.mbprun("--install-tools")
        self.assertEqual(r.returncode, 0, r.stderr)
        for nome in ("mbp-keepawake.sh", "mbp-presence.sh", "gascity-mbp"):
            self.assertTrue(os.access(self.mbp_path("gt-remote", "bin", nome), os.X_OK), nome)
        self.assertFalse(os.path.exists(self.mbp_path("Library")))   # o reseed e o install-mbp NUNCA carregam o LaunchAgent: isso é um comando explícito

    # ---- mbp-offload.sh keepawake ------------------------------------------------------------------------------------------------------
    def lease_cmd(self, **env):
        r = self.offload("keepawake", "lease", MBP_OFFLOAD_RUN=os.path.join(self.bin, "fake-run"), **env)
        return r, [l for l in self.sshlog() if l.startswith("fake-run")]

    def test_lease_renova_so_com_a_bandeira_sem_pausa_e_sem_a_chave_de_desligar(self):
        self.flag(True, False)
        r, chamadas = self.lease_cmd()
        self.assertEqual((r.returncode, chamadas[-1]), (0, "fake-run: --keepawake grant"))
        self.assertIn("lease: grant rc=0 (offload ligado, sem pausa)", r.stdout)
        for ligada, pausa, off in ((False, False, False), (True, True, False), (True, False, True)):
            self.flag(ligada, pausa)
            ko = os.path.join(self.city, ".gc", "mbp-keepawake.off")
            if off:
                escreve(ko, "x\n")
            elif os.path.exists(ko):
                os.remove(ko)
            r, chamadas = self.lease_cmd()
            self.assertEqual((r.returncode, chamadas[-1]), (0, "fake-run: --keepawake revoke"), (ligada, pausa, off))
            self.assertIn("lease: revoke", r.stdout)

    def test_lease_com_mbp_fora_do_ar_sai_0_e_erro_de_verdade_sai_1(self):
        self.flag()
        for rc, esperado in (("0", 0), ("98", 0), ("99", 0), ("97", 1), ("2", 1)):
            r, _ = self.lease_cmd(STUB_RUN_RC=rc)
            self.assertEqual(r.returncode, esperado, rc)
            self.assertIn("rc=%s" % rc, r.stdout)   # o rc do mbp-run vai na linha do log (o launchd a guarda)

    def test_install_uninstall_e_status_do_offload_repassam_ao_mbp_run_e_status_diz_o_que_o_mini_fara(self):
        self.flag(True, False)
        for sub in ("install", "uninstall"):
            self.assertEqual(self.offload("keepawake", sub, MBP_OFFLOAD_RUN=os.path.join(self.bin, "fake-run")).returncode, 0)
        r = self.offload("keepawake", "status", MBP_OFFLOAD_RUN=os.path.join(self.bin, "fake-run"))
        self.assertIn("o mini RENOVA a autorização", r.stdout)
        self.assertEqual([l for l in self.sshlog() if l.startswith("fake-run")], ["fake-run: --keepawake install", "fake-run: --keepawake uninstall", "fake-run: --keepawake status"])
        self.flag(False, False)
        r = self.offload("keepawake", "status", MBP_OFFLOAD_RUN=os.path.join(self.bin, "fake-run"))
        self.assertIn("o mini REVOGA a autorização (offload desligado", r.stdout)
        self.assertEqual(self.offload("keepawake", "talvez").returncode, 2)

    # ---- a cadeia inteira -------------------------------------------------------------------------------------------------------------
    @unittest.skipUnless(os.path.exists(REAL_PLUTIL), "precisa do plutil do macOS para validar o plist gerado")
    def test_cadeia_completa_o_lease_do_mini_segura_o_sono_no_mbp_sem_sessao_e_desligar_o_offload_o_solta(self):
        self.flag()
        self.assertEqual(self.mbprun("--keepawake", "install").returncode, 0)
        loop = self.lock_pid()
        # instalado e SEM autorização: o laço roda e não segura nada (o mini não pediu)
        self.assertTrue(esperar(lambda: any("batida hold=off why=sem_lease" in l for l in self.keeplog())), self.keeplog())
        self.assertEqual(self.holders(), [])
        # o launchd do mini roda o `keepawake lease`: com a bandeira ligada, o MBP passa a segurar o sono (nenhuma sessão da cidade existe nele)
        r = self.offload("keepawake", "lease")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("lease: grant rc=0", r.stdout)
        self.assertTrue(esperar(self.holders), self.keeplog())
        h = self.holders()[0]
        # o laço escreve `caffeinate_pid=` ANTES de o caffeinate falso gravar a largada dele: esperar pela linha, não ler uma vez
        self.assertTrue(esperar(lambda: "start -i -s -w %d" % loop in self.caffeinate_lines()), self.caffeinate_lines())   # preso ao pid do laço do MBP
        self.assertTrue(viva(h))
        # o Athos desliga o offload: o próximo lease revoga e o MBP solta o sono (o laço segue de pé, pronto para o dia em que o offload voltar)
        self.flag(False, False)
        r = self.offload("keepawake", "lease")
        self.assertIn("lease: revoke rc=0", r.stdout)
        self.assertTrue(esperar(lambda: not viva(h)), "o caffeinate seguiu vivo com o offload desligado")
        self.assertFalse(os.path.exists(self.lease_path()))
        self.assertTrue(viva(loop))


if __name__ == "__main__":
    unittest.main()
