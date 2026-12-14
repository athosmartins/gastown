"""ga-z7wcapj (casos extras; a DECISÃO está travada em test_mbp_keepawake_decisao.py): o laço `mbp-keepawake.sh run` APLICA a decisão de verdade.

O `check` só diz hold=on|off. Quem importa para o bug de 13/12 é o `run`: sobe o `caffeinate -i -s -w <pid do laço>` quando as quatro condições valem, solta quando uma falha (o Athos volta, a
autorização vence, a pausa liga), recria o `caffeinate` que morreu, não deixa duas instâncias, e não deixa processo para trás — nem com o laço morto à força.

O `caffeinate` falso reproduz o que importa do de verdade: registra os argumentos, vive enquanto o pid do `-w` vive (e sai com TERM). `ioreg`/`plutil`/`pmset` são falsos (a biblioteca de presença
roda de verdade); o estado de presença muda NO MEIO da execução por um arquivo (STUB_STATE_FILE). Nada toca o MBP, o Tailscale ou o launchd.

Rode: `python3 -I .gascity-gastown-hq/scripts/test_mbp_keepawake_laco.py`
"""
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no sys.path
from test_mbp_keepawake_decisao import BASH, PLUTIL, PMSET  # noqa: E402

# ioreg falso: o mesmo do teste da decisão, MAIS o estado lido de $STUB_STATE_FILE a cada chamada (muda no meio da execução) e a tampa (AppleClamshellState)
IOREG = r"""#!/usr/bin/env bash
lk=${STUB_LOCKED:-1}; idle=${STUB_IDLE_S:-5000}; lid=${STUB_LID:-No}
if [ -n "${STUB_STATE_FILE:-}" ] && [ -f "$STUB_STATE_FILE" ]; then . "$STUB_STATE_FILE"; lk=${locked:-$lk}; idle=${idle_s:-$idle}; fi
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
  *AppleClamshellState*) printf '    | |   "AppleClamshellState" = %s\n' "$lid" ;;
esac
"""
# caffeinate falso: registra a largada com os argumentos, vive enquanto o pid do -w vive (como o de verdade) e sai com TERM
CAFFEINATE = r"""#!/usr/bin/env bash
echo "start $*" >> "$STUB_LOG"
trap 'echo "term" >> "$STUB_LOG"; exit 0' TERM
w=""; while [ $# -gt 0 ]; do [ "$1" = "-w" ] && w=$2; shift; done
while kill -0 "$w" 2>/dev/null; do sleep 0.1; done
echo "watch-exit" >> "$STUB_LOG"
"""
TAILSCALE = "#!/usr/bin/env bash\necho '100.64.0.7 athoss-macbook-pro athos@ macOS -'\n"


def esperar(cond, prazo=15.0):
    """Espera `cond()` ficar verdadeira, em passos curtos (nunca um sleep fixo: a máquina de teste pode estar com load alto). Devolve o último valor."""
    fim = time.time() + prazo
    v = cond()
    while not v and time.time() < fim:
        time.sleep(0.05)
        v = cond()
    return v


def viva(pid):
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    r = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True)
    return bool(r.stdout.strip()) and not r.stdout.strip().startswith("Z")


class Laco(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = tmp.name
        self.home = os.path.join(self.d, "home")
        self.gt = os.path.join(self.home, "gt-remote")
        self.bin = os.path.join(self.gt, "bin")          # onde o install-mbp põe os arquivos no MBP: o script e a biblioteca lado a lado
        self.fake = os.path.join(self.d, "fake")
        self.log = os.path.join(self.d, "caffeinate.log")
        self.state = os.path.join(self.d, "estado")
        for p in (self.bin, self.fake):
            os.makedirs(p)
        for nome in ("mbp-keepawake.sh", "mbp-presence.sh"):
            shutil.copy(os.path.join(HERE, nome), self.bin)
        self.script = os.path.join(self.bin, "mbp-keepawake.sh")
        for nome, corpo in (("ioreg", IOREG), ("plutil", PLUTIL), ("pmset", PMSET), ("caffeinate", CAFFEINATE), ("tailscale", TAILSCALE)):
            p = os.path.join(self.fake, nome)
            with open(p, "w", encoding="utf-8") as f:
                f.write(corpo)
            os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)
        self.procs = []
        self.addCleanup(self.limpar)
        self.lease(60)

    def limpar(self):
        # TERM primeiro: o trap do laço solta o caffeinate e libera o lock. KILL só se não sair, porque um laço morto à força no meio da batida deixa o subshell do `$(tailscale_line)` órfão,
        # que ainda recria ~/gt-remote/run enquanto o rmtree do teste apaga (flake medido: 2 de 6 rodadas). Depois espera sumir TUDO que cita a pasta do teste.
        for p in self.procs:
            if p.poll() is None:
                p.terminate()
        for p in self.procs:
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
            for f in (p.stdout, p.stderr):
                if f:
                    f.close()
        for pid in self.holders():
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
        esperar(lambda: subprocess.run(["pgrep", "-f", self.d], capture_output=True).returncode == 1, 10)   # pgrep sai 1 quando nada casa

    def lease(self, idade_s):
        p = os.path.join(self.gt, "OFFLOAD_LEASE")
        with open(p, "w", encoding="utf-8") as f:
            f.write("origem=teste\n")
        t = time.time() - idade_s
        os.utime(p, (t, t))

    def estado(self, **kv):
        """Muda a presença/tomada no meio da execução (o ioreg falso relê o arquivo a cada chamada)."""
        with open(self.state, "w", encoding="utf-8") as f:
            f.write("".join("%s=%s\n" % kv_ for kv_ in kv.items()))

    def env(self, **extra):
        e = {"PATH": self.fake + ":/usr/bin:/bin", "HOME": self.home, "LC_ALL": "C", "STUB_LOG": self.log, "STUB_STATE_FILE": self.state, "KEEPAWAKE_TICK_S": "0.25",
             "KEEPAWAKE_TAILSCALE_BIN": os.path.join(self.fake, "tailscale")}
        e.update(extra)
        return e

    def laco(self, script=None, **extra):
        p = subprocess.Popen([BASH, script or self.script, "run"], env=self.env(**extra), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.procs.append(p)
        return p

    def linhas(self, arquivo=None):
        try:
            with open(arquivo or self.log, encoding="utf-8") as f:
                return f.read().splitlines()
        except OSError:
            return []

    def keeplog(self):
        return self.linhas(os.path.join(self.gt, "logs", "keepawake.log"))

    def largadas(self):
        return [l for l in self.linhas() if l.startswith("start ")]

    def holders(self):
        """Os pids de caffeinate que o laço registrou no log dele (`caffeinate_pid=N`)."""
        out = []
        for l in self.keeplog():
            for tok in l.split():
                if tok.startswith("caffeinate_pid=") and tok[15:].isdigit():
                    out.append(int(tok[15:]))
        return out

    def holder(self, n):
        """O pid do n-ésimo caffeinate (1 = o primeiro) que o laço subiu, esperando a linha do log do PRÓPRIO laço: o caffeinate falso loga a largada ANTES de o laço escrever o pid dele (race medido)."""
        self.assertTrue(esperar(lambda: len(self.holders()) >= n), "o laço não registrou o %dº caffeinate: %r" % (n, self.keeplog()))
        return self.holders()[n - 1]

    def test_sobe_o_caffeinate_i_s_preso_ao_pid_do_laco_sem_nenhuma_sessao(self):
        p = self.laco()
        self.assertTrue(esperar(self.largadas), "o caffeinate nunca subiu: %r %r" % (self.linhas(), self.keeplog()))
        self.assertEqual(self.largadas()[0], "start -i -s -w %d" % p.pid)   # -w no pid do LAÇO: morre junto com ele, até se ele for morto à força
        self.assertTrue(viva(self.holder(1)))
        self.assertTrue(any("hold=on why=livre:bloqueada" in l for l in self.keeplog()), self.keeplog())

    def test_solta_quando_o_athos_volta_e_segura_de_novo_quando_ele_sai(self):
        p = self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        h1 = self.holder(1)
        self.estado(locked=0, idle_s=5)   # o Athos mexeu no teclado
        self.assertTrue(esperar(lambda: not viva(h1)), "o caffeinate seguiu vivo com o Athos no teclado")
        self.assertTrue(esperar(lambda: any("hold=off why=em_uso:input_recente" in l for l in self.keeplog())), self.keeplog())
        self.assertIsNone(p.poll())   # o laço segue: só soltou
        self.estado(locked=1, idle_s=5000)   # ele saiu e bloqueou a tela
        self.assertTrue(esperar(lambda: len(self.largadas()) == 2), self.linhas())
        h2 = self.holder(2)
        self.assertNotEqual(h1, h2)
        self.assertTrue(viva(h2))

    def test_autorizacao_que_vence_solta_sozinha_e_a_renovada_segura_de_novo(self):
        self.lease(0)   # fresca, prazo de 60 s
        p = self.laco(KEEPAWAKE_LEASE_TTL_S="60")
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        h1 = self.holder(1)
        # o tempo passa: envelhecer o arquivo é o que 2 min sem renovação fazem (uma margem de 2 s entre a idade e o prazo, medida num teste anterior, reprovava com a máquina carregada)
        velho = time.time() - 120
        os.utime(os.path.join(self.gt, "OFFLOAD_LEASE"), (velho, velho))
        self.assertTrue(esperar(lambda: not viva(h1), 20), "a autorização venceu e o caffeinate seguiu vivo")
        self.assertTrue(esperar(lambda: any("hold=off why=lease_vencido" in l for l in self.keeplog())), self.keeplog())   # o laço mata o caffeinate e SÓ DEPOIS escreve a linha: esperar por ela, não ler uma vez
        self.lease(0)   # o mini renovou
        self.assertTrue(esperar(lambda: len(self.largadas()) == 2))
        self.assertIsNone(p.poll())

    def test_pausa_do_athos_solta_e_liberar_segura(self):
        self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        h1 = self.holder(1)
        pausa = os.path.join(self.gt, "PAUSE")
        with open(pausa, "w", encoding="utf-8") as f:
            f.write("origem=mbp\n")
        self.assertTrue(esperar(lambda: not viva(h1)))
        os.remove(pausa)
        self.assertTrue(esperar(lambda: len(self.largadas()) == 2))

    def test_caffeinate_que_morre_sozinho_e_recriado(self):
        self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        os.kill(self.holder(1), signal.SIGKILL)
        self.assertTrue(esperar(lambda: len(self.largadas()) == 2), self.keeplog())
        self.assertTrue(any("morreu sozinho" in l for l in self.keeplog()))
        self.assertTrue(viva(self.holder(2)))

    def test_so_uma_instancia_a_segunda_fica_de_reserva_e_assume_quando_a_primeira_sai(self):
        # Por que a reserva e não «sai 0»: o LaunchAgent usa KeepAlive/SuccessfulExit=false, e o launchd NÃO relança um exit 0. Com o laço velho morrendo (bootout, cópia nova no disco) e o novo largando
        # antes de o lock ser solto, «sai 0» deixava o MBP sem nenhum laço (achado pelo teste de instalar duas vezes).
        p1 = self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        p2 = self.laco()
        time.sleep(1.5)   # seis batidas do laço: um negativo precisa de tempo para valer
        self.assertIsNone(p2.poll(), "a 2ª instância saiu em vez de ficar de reserva")
        self.assertEqual(len(self.largadas()), 1)   # nenhum 2º caffeinate com o 1º laço vivo
        self.assertIsNone(p1.poll())
        p1.terminate()
        p1.wait(timeout=15)
        self.assertTrue(esperar(lambda: len(self.largadas()) == 2), "a reserva não assumiu depois que o 1º laço saiu: %r" % self.keeplog())
        self.assertEqual(self.largadas()[1], "start -i -s -w %d" % p2.pid)   # o caffeinate novo está preso ao pid da reserva
        p2.terminate()
        _, err = p2.communicate(timeout=15)
        self.assertIn("fico de reserva", err)

    def test_nao_conseguir_criar_o_lock_e_erro_de_verdade_sai_1_para_o_launchd_tentar_de_novo(self):
        with open(os.path.join(self.gt, "run"), "w", encoding="utf-8") as f:   # um ARQUIVO onde devia haver a pasta do lock
            f.write("x")
        p = self.laco()
        _, err = p.communicate(timeout=20)
        self.assertEqual(p.returncode, 1)
        self.assertIn("não consegui criar", err)
        self.assertEqual(self.largadas(), [])

    def test_lock_de_dono_morto_e_retomado(self):
        os.makedirs(os.path.join(self.gt, "run", "keepawake.lock"))
        morto = subprocess.Popen(["/bin/sleep", "0"])
        morto.wait()
        with open(os.path.join(self.gt, "run", "keepawake.lock", "pid"), "w", encoding="utf-8") as f:
            f.write(str(morto.pid))
        self.laco()
        self.assertTrue(esperar(self.largadas), "o lock de um dono morto travou o laço novo")

    def test_laco_morto_a_forca_leva_o_caffeinate_junto(self):
        p = self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        h = self.holder(1)
        os.kill(p.pid, signal.SIGKILL)   # nem o trap roda: só o `-w` segura o resto
        p.wait()
        self.assertTrue(esperar(lambda: not viva(h), 10), "o caffeinate ficou órfão segurando o sono sem laço")

    def test_sigterm_para_limpo_solta_o_caffeinate_e_libera_o_lock(self):
        p = self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        h = self.holder(1)
        p.terminate()
        p.wait(timeout=15)
        self.assertEqual(p.returncode, 143)
        self.assertFalse(viva(h))
        self.assertFalse(os.path.exists(os.path.join(self.gt, "run", "keepawake.lock")))
        self.assertTrue(any(l.endswith("parou pid=%d" % p.pid) for l in self.keeplog()), self.keeplog())

    def test_script_novo_no_disco_faz_o_laco_sair_75_para_o_launchd_relancar(self):
        p = self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        h = self.holder(1)
        t = time.time() + 5
        os.utime(self.script, (t, t))   # o install-mbp/reseed trocou o arquivo
        p.wait(timeout=20)
        self.assertEqual(p.returncode, 75)
        self.assertFalse(viva(h))

    def test_sem_caffeinate_no_host_loga_o_erro_uma_vez_e_o_laco_segue(self):
        # o PATH do teste ainda tem o /usr/bin (e o caffeinate de verdade): o override aponta o binário para um caminho que não existe
        p = self.laco(KEEPAWAKE_MAX_ROUNDS="4", KEEPAWAKE_CAFFEINATE_BIN=os.path.join(self.d, "nao-existe", "caffeinate"))
        p.wait(timeout=20)
        self.assertEqual(p.returncode, 0)
        self.assertEqual(len([l for l in self.keeplog() if "ERRO caffeinate ausente" in l]), 1)
        self.assertEqual(self.largadas(), [])

    def test_biblioteca_de_presenca_ausente_nao_segura(self):
        os.remove(os.path.join(self.bin, "mbp-presence.sh"))
        p = self.laco(KEEPAWAKE_MAX_ROUNDS="3")
        p.wait(timeout=20)
        self.assertEqual(self.largadas(), [])
        self.assertTrue(any("sem_biblioteca_de_presenca" in l for l in self.keeplog()), self.keeplog())

    def test_a_batida_do_log_traz_tomada_tampa_tailscale_e_o_hold(self):
        p = self.laco(KEEPAWAKE_MAX_ROUNDS="3")
        p.wait(timeout=20)
        b = [l for l in self.keeplog() if " batida " in l]
        self.assertTrue(b, self.keeplog())
        for pedaco in ("hold=on", "why=livre:bloqueada", "power=ac", "lid=open", "presence=livre/bloqueada", "ts=100.64.0.7 athoss-macbook-pro"):
            self.assertIn(pedaco, b[0])
        self.estado(locked=0, idle_s=5)
        self.assertEqual(self.check()["hold"], "off")

    def check(self):
        r = subprocess.run([BASH, self.script, "check"], env=self.env(), capture_output=True, text=True, timeout=60)
        return dict(l.split("=", 1) for l in r.stdout.splitlines() if "=" in l)

    def test_o_log_gira_e_guarda_so_um_arquivo_antigo(self):
        p = self.laco(KEEPAWAKE_MAX_ROUNDS="60", KEEPAWAKE_LOG_MAX_BYTES="1024", KEEPAWAKE_HEARTBEAT_S="1", KEEPAWAKE_TICK_S="0.1")
        p.wait(timeout=60)
        log = os.path.join(self.gt, "logs", "keepawake.log")
        self.assertTrue(os.path.exists(log + ".1"), os.listdir(os.path.join(self.gt, "logs")))
        self.assertFalse(os.path.exists(log + ".2"))
        self.assertLess(os.path.getsize(log), 4096)

    def test_status_diz_o_que_o_laco_esta_fazendo(self):
        p = self.laco()
        self.assertTrue(esperar(lambda: len(self.largadas()) == 1))
        r = subprocess.run([BASH, self.script, "status"], env=self.env(), capture_output=True, text=True, timeout=60)
        self.assertIn("hold=on (livre:bloqueada)", r.stdout)
        self.assertIn("laço: rodando (pid %d)" % p.pid, r.stdout)
        p.terminate()
        p.wait(timeout=15)
        r = subprocess.run([BASH, self.script, "status"], env=self.env(), capture_output=True, text=True, timeout=60)
        self.assertIn("NÃO está rodando", r.stdout)

    def test_uso_errado_sai_2(self):
        r = subprocess.run([BASH, self.script, "bogus"], env=self.env(), capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()
