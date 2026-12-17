"""ga-g69qn7l — os 5 achados RARO do gate em ga-3wq6wom.1 (host-disk-floor-watch.py). Cada classe reproduz UM achado.

  1. bd/Dolt fora (bead_find None ou bead_criar None) com o disco ABAIXO do piso: a rodada saía 0 só com uma linha de log; o notify não depende do bd e tem de sair (UM, controlado por estado, contado na saída).
  2. estado que não grava depois do `bd create`: nenhum aviso e só exit 1 (e a cada rodada outro comentário «reassumiu»); barulho em vez de silêncio.
  3. OSError do flock que NÃO é «ocupado» (ENOLCK, EBADF...) era tratado como «execução anterior ainda roda»: skip mudo para sempre.
  4. `--city` diferente do ambiente: lia uma cidade e agia (bd -C, gc mail, pasta de estado) em outra.
  5. config session-ssh.json ilegível: a nota só ia para stdout/stderr; sem notify o piso do mini16 cai de 15 para 10 calado.

Rode: `python3 -I .gascity-gastown-hq/scripts/test_host_disk_floor_watch_raros.py`.
"""
import errno
import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "host-disk-floor-watch.py")
spec = importlib.util.spec_from_file_location("host_disk_floor_watch", SCRIPT)
W = importlib.util.module_from_spec(spec)
spec.loader.exec_module(W)

T0 = 1_800_000_000.0  # «agora» fixo das rodadas
MIN = 60.0
SEIS_H = 6 * 3600
# o fake registra a chamada e, no fim da linha, o diretório onde rodou (o mail do vigia roda no cwd da cidade)
FAKE = r"""#!/bin/sh
D="$(dirname "$0")"
printf '%s\n' "$(basename "$0") $(printf '%s' "$*" | tr '\n' ' ') | cwd=$(pwd -P)" >> "$D/calls.log"
case "$(basename "$0")" in
  bd)
    case "$*" in
      *" list "*) [ -f "$D/bd-list.rc" ] && exit "$(cat "$D/bd-list.rc")"; cat "$D/bd-list.json" 2>/dev/null || echo '[]' ;;
      *" create "*) if [ -f "$D/bd-create.rc" ]; then exit "$(cat "$D/bd-create.rc")"; fi; echo "ga-novabead" ;;
      *" comment "*) [ -f "$D/bd-comment.rc" ] && exit "$(cat "$D/bd-comment.rc")"; exit 0 ;;
    esac ;;
  gc) [ -f "$D/gc.rc" ] && exit "$(cat "$D/gc.rc")"; exit 0 ;;
  notify) [ -f "$D/notify.rc" ] && exit "$(cat "$D/notify.rc")"; exit 0 ;;
esac
"""
# roda o script de verdade com o flock trocado por um que sempre falha com o errno de TEST_ERRNO (o resto do script é o real)
LANCADOR = (
    "import fcntl, os, runpy, sys\n"
    "def falha(*a, **k):\n"
    "    raise OSError(int(os.environ['TEST_ERRNO']), 'flock de teste')\n"
    "fcntl.flock = falha\n"
    "sys.argv = sys.argv[1:]\n"
    "runpy.run_path(sys.argv[0], run_name='__main__')\n"
)


def ok(g, **k):
    return dict({"cpu": 10.0, "ram": 40.0, "disco": g}, **k)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        raiz = os.path.realpath(self.tmp.name)
        self.city = os.path.join(raiz, "city")
        self.bin = os.path.join(raiz, "bin")
        self.state = os.path.join(raiz, "state")
        os.makedirs(os.path.join(self.city, ".gc"))
        os.makedirs(self.bin)
        for n in ("bd", "gc", "notify"):
            p = os.path.join(self.bin, n)
            with open(p, "w") as fh:
                fh.write(FAKE)
            os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)
        self.config({"hosts": {"mini16": {"cap": 3, "admission": {"disk_min_gb": 15}}, "mbp": {"cap": 4, "sleeps": True}}})

    # -- montagem
    def config(self, d, city=None):
        with open(os.path.join(city or self.city, ".gc", "session-ssh.json"), "w") as fh:
            json.dump(d, fh)

    def amostras(self, linhas, fim=T0 - MIN, city=None):
        """linhas: lista de {host: leitura}, da mais antiga à mais nova; a última é `fim`, as outras a cada 5 min para trás."""
        n = len(linhas)
        with open(os.path.join(city or self.city, ".gc", "host-resources.jsonl"), "w") as fh:
            for i, hs in enumerate(linhas):
                fh.write(json.dumps({"v": 1, "ts": fim - 300 * (n - 1 - i), "hosts": hs}) + "\n")

    def abaixo(self, depois=0, g=3.1):
        """3 amostras de mini16 abaixo do piso, frescas para a rodada de T0 + depois."""
        self.amostras([{"mini16": ok(g)}] * 3, fim=T0 + depois - MIN)

    def folgado(self, depois=0):
        self.amostras([{"mini16": ok(40.0)}] * 3, fim=T0 + depois - MIN)

    def resp(self, nome, conteudo):
        with open(os.path.join(self.bin, nome), "w") as fh:
            fh.write(str(conteudo))

    def sem_resp(self, nome):
        os.remove(os.path.join(self.bin, nome))

    def calls(self):
        try:
            with open(os.path.join(self.bin, "calls.log")) as fh:
                return fh.read().splitlines()
        except FileNotFoundError:
            return []

    def n(self, prefixo):
        return sum(1 for c in self.calls() if prefixo in c)

    def notifies(self):
        return [c for c in self.calls() if c.startswith("notify ")]

    def env(self, state=True):
        e = dict(os.environ, GC_CITY_PATH=self.city, HDW_BD=os.path.join(self.bin, "bd"), HDW_GC=os.path.join(self.bin, "gc"),
                 HDW_NOTIFY=os.path.join(self.bin, "notify"), PATH="/usr/bin:/bin")
        e.pop("HDW_STATE_DIR", None)
        if state:
            e["HDW_STATE_DIR"] = self.state
        return e

    def rodar(self, agora=T0, *extra, city=None, env=None):
        return subprocess.run([sys.executable, "-I", SCRIPT, "--city", city or self.city, "--agora", str(agora), *extra],
                              capture_output=True, text=True, env=env or self.env(), timeout=120)

    def estado(self, pasta=None):
        with open(os.path.join(pasta or self.state, "state.json")) as fh:
            return json.load(fh)


# ---------------------------------------------------------------- achado 1


class TestBdForaNaoCalaOAlarme(Base):
    """bead_find None / bead_criar None: sem bead não há mail (o mail é uma bead), mas o notify não depende do bd."""

    def test_bd_que_nao_lista_manda_um_notify_sem_bead_e_a_saida_conta(self):
        self.abaixo()
        self.resp("bd-list.rc", 1)
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.n(" create "), 0)  # duplicata é pior que esperar: continua sem criar
        self.assertEqual(self.n("gc mail send"), 0)
        self.assertEqual(len(self.notifies()), 1, self.notifies())
        self.assertIn("mini16", self.notifies()[0])
        self.assertIn("sem bead", self.notifies()[0])
        self.assertIn("sem bead", p.stdout)  # a saída diz que o aviso saiu sem bead

    def test_create_que_falha_manda_um_notify_sem_bead(self):
        self.abaixo()
        self.resp("bd-create.rc", 1)
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(self.notifies()), 1, self.notifies())
        self.assertIn("sem bead", self.notifies()[0])

    def test_create_sem_id_manda_um_notify_sem_bead(self):
        self.abaixo()
        self.resp("bd-create.rc", 0)  # rc 0 e nenhuma saída: o `bd create` não devolveu id
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(self.notifies()), 1, self.notifies())
        self.assertIn("sem bead", self.notifies()[0])

    def test_o_aviso_e_controlado_por_estado_e_lembra_a_cada_6h(self):
        self.abaixo()
        self.resp("bd-list.rc", 1)
        self.rodar()
        for k in (1, 2, 3):  # o bd segue fora por várias rodadas: um aviso só
            self.abaixo(300 * k)
            self.assertEqual(self.rodar(T0 + 300 * k).returncode, 0)
        self.assertEqual(len(self.notifies()), 1, self.notifies())
        self.abaixo(SEIS_H)
        self.rodar(T0 + SEIS_H)
        self.assertEqual(len(self.notifies()), 2, self.notifies())  # lembrete: segue sem bead

    def test_notify_que_falha_repete_na_rodada_seguinte(self):
        self.abaixo()
        self.resp("bd-list.rc", 1)
        self.resp("notify.rc", 1)
        self.rodar()
        self.sem_resp("notify.rc")
        self.abaixo(300)
        self.rodar(T0 + 300)
        self.assertEqual(len(self.notifies()), 2, self.notifies())  # o 1º não saiu: não conta como avisado
        self.abaixo(600)
        self.rodar(T0 + 600)
        self.assertEqual(len(self.notifies()), 2, self.notifies())  # o 2º saiu: agora sim

    def test_bd_que_volta_abre_o_incidente_normal_apesar_do_aviso_sem_bead(self):
        self.abaixo()
        self.resp("bd-list.rc", 1)
        self.rodar()
        self.sem_resp("bd-list.rc")
        self.abaixo(300)
        self.assertEqual(self.rodar(T0 + 300).returncode, 0)
        self.assertEqual(self.n(" create "), 1)
        self.assertEqual(self.n("gc mail send mayor"), 1)
        self.assertEqual(len(self.notifies()), 2, self.notifies())  # o «sem bead» e o do incidente
        self.assertTrue(self.estado()["mini16"]["aberto"])

    def test_controle_bd_inteiro_nao_manda_aviso_sem_bead(self):
        self.abaixo()
        self.rodar()
        self.assertEqual(self.n("sem bead"), 0)
        self.assertEqual(len(self.notifies()), 1)  # o do incidente


# ---------------------------------------------------------------- achado 2


class TestEstadoQueNaoGravaFazBarulho(Base):
    def quebra_o_estado(self):
        os.makedirs(self.state)
        os.makedirs(os.path.join(self.state, "state.json.tmp"))  # o .tmp é uma pasta: o os.replace não tem como gravar

    def test_depois_do_create_o_notify_sai_mesmo_sem_gravar(self):
        self.abaixo()
        self.quebra_o_estado()
        p = self.rodar()
        self.assertEqual(p.returncode, 1)
        self.assertEqual(self.n(" create "), 1)
        self.assertEqual(len(self.notifies()), 1, "silêncio: a bead P0 existe e ninguém foi avisado")
        c = self.notifies()[0]
        for esperado in ("mini16", "ga-novabead", "estado"):
            self.assertIn(esperado, c)
        self.assertEqual(self.n("gc mail send"), 0)  # mail a cada 10 min é uma bead nova por rodada: só o notify faz barulho

    def test_a_cada_rodada_um_aviso_e_nenhum_comentario_reassumiu_falso(self):
        self.abaixo()
        self.quebra_o_estado()
        self.rodar()
        self.resp("bd-list.json", json.dumps([{"id": "ga-novabead"}]))  # a bead da rodada 1 está aberta
        for k in (1, 2):
            self.abaixo(300 * k)
            self.assertEqual(self.rodar(T0 + 300 * k).returncode, 1)
        self.assertEqual(self.n(" create "), 1)
        self.assertEqual(len(self.notifies()), 3, self.notifies())  # barulho a cada rodada, nunca silêncio
        # «mail e notify saem de novo» é o que o comentário promete: sem gravar o estado ele não é verdade, então não é postado
        self.assertEqual(self.n("comment ga-novabead"), 0)

    def test_quando_o_estado_volta_o_incidente_segue_o_caminho_normal(self):
        self.abaixo()
        self.quebra_o_estado()
        self.rodar()
        os.rmdir(os.path.join(self.state, "state.json.tmp"))
        self.resp("bd-list.json", json.dumps([{"id": "ga-novabead"}]))
        self.abaixo(300)
        p = self.rodar(T0 + 300)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.n("gc mail send mayor"), 1)
        self.assertEqual(self.n("comment ga-novabead"), 1)  # agora grava: o «reassumiu» é verdade
        self.assertTrue(self.estado()["mini16"]["aberto"])


# ---------------------------------------------------------------- achado 3


class TestFlockQueFalhaNaoEOcupado(Base):
    def lancar(self, codigo):
        self.abaixo()
        env = self.env()
        env["TEST_ERRNO"] = str(codigo)
        return subprocess.run([sys.executable, "-I", "-c", LANCADOR, SCRIPT, "--city", self.city, "--agora", str(T0)],
                              capture_output=True, text=True, env=env, timeout=120)

    def test_enolck_nao_e_execucao_anterior_ainda_roda(self):
        p = self.lancar(errno.ENOLCK)
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertNotIn("pulei", p.stdout)
        self.assertEqual(len(self.notifies()), 1, self.notifies())
        self.assertIn("FALHOU", self.notifies()[0])

    def test_ebadf_tambem_nao(self):
        p = self.lancar(errno.EBADF)
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertEqual(len(self.notifies()), 1, self.notifies())

    def test_controle_ocupado_de_verdade_segue_pulando_sem_barulho(self):
        p = self.lancar(errno.EAGAIN)  # EWOULDBLOCK: outra instância tem o lock
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("pulei", p.stdout)
        self.assertEqual(self.calls(), [])


# ---------------------------------------------------------------- achado 4


class TestCityAgeOndeLe(Base):
    def test_city_diferente_do_ambiente_abre_a_bead_manda_o_mail_e_grava_o_estado_na_cidade_pedida(self):
        outra = os.path.join(os.path.dirname(self.city), "outra")
        os.makedirs(os.path.join(outra, ".gc"))
        self.amostras([{"mini16": ok(3.1)}] * 3, city=outra)  # só a «outra» tem amostras abaixo do piso
        self.config({"hosts": {"mini16": {"admission": {"disk_min_gb": 15}}}}, city=outra)
        p = self.rodar(city=outra, env=self.env(state=False))  # o ambiente (GC_CITY_PATH) aponta para self.city
        self.assertEqual(p.returncode, 0, p.stderr)
        criar = [c for c in self.calls() if " create " in c]
        self.assertEqual(len(criar), 1, self.calls())
        self.assertIn("bd -C %s create" % outra, criar[0])  # a variável decidida é a agida
        self.assertNotIn("-C %s" % self.city, " ".join(self.calls()))
        mail = [c for c in self.calls() if c.startswith("gc mail send")]
        self.assertEqual(len(mail), 1, self.calls())
        self.assertTrue(mail[0].endswith("| cwd=" + outra), mail[0])  # o `gc mail` roda no cwd da cidade pedida
        self.assertTrue(os.path.exists(os.path.join(outra, ".gc", "host-disk-watch", "state.json")))
        self.assertFalse(os.path.exists(os.path.join(self.city, ".gc", "host-disk-watch")))  # nada na cidade do ambiente

    def test_controle_sem_city_usa_a_do_ambiente(self):
        self.abaixo()
        p = subprocess.run([sys.executable, "-I", SCRIPT, "--agora", str(T0)], capture_output=True, text=True, env=self.env(state=False), timeout=120)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("bd -C %s create" % self.city, next(c for c in self.calls() if " create " in c))
        self.assertTrue(os.path.exists(os.path.join(self.city, ".gc", "host-disk-watch", "state.json")))

    def test_hdw_state_dir_explicito_continua_valendo(self):
        outra = os.path.join(os.path.dirname(self.city), "outra")
        os.makedirs(os.path.join(outra, ".gc"))
        self.amostras([{"mini16": ok(40.0)}] * 3, city=outra)
        p = self.rodar(city=outra)  # HDW_STATE_DIR = self.state, posto de propósito
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(os.path.exists(os.path.join(self.state, "state.json")))


# ---------------------------------------------------------------- achado 5


class TestConfigIlegivelAvisa(Base):
    def quebra_a_config(self):
        with open(os.path.join(self.city, ".gc", "session-ssh.json"), "w") as fh:
            fh.write("{ editada a mão e quebrada")

    def test_config_quebrada_manda_um_notify_e_so_lembra_a_cada_6h(self):
        self.quebra_a_config()
        self.folgado()
        p = self.rodar()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(len(self.notifies()), 1, self.notifies())
        self.assertIn("config", self.notifies()[0])
        for k in (1, 2):
            self.folgado(300 * k)
            self.rodar(T0 + 300 * k)
        self.assertEqual(len(self.notifies()), 1, self.notifies())  # abaixo do período de lembrete: silêncio
        self.folgado(SEIS_H)
        self.rodar(T0 + SEIS_H)
        self.assertEqual(len(self.notifies()), 2, self.notifies())

    def test_piso_torto_tambem_avisa(self):
        self.config({"hosts": {"mini16": {"admission": {"disk_min_gb": 12.5}}}})
        self.folgado()
        self.assertEqual(self.rodar().returncode, 0)
        self.assertEqual(len(self.notifies()), 1, self.notifies())
        self.assertIn("mini16", self.notifies()[0])

    def test_config_ausente_tambem_avisa(self):
        os.remove(os.path.join(self.city, ".gc", "session-ssh.json"))
        self.folgado()
        self.assertEqual(self.rodar().returncode, 0)
        self.assertEqual(len(self.notifies()), 1, self.notifies())

    def test_notify_que_falha_repete_na_rodada_seguinte(self):
        self.quebra_a_config()
        self.folgado()
        self.resp("notify.rc", 1)
        self.rodar()
        self.sem_resp("notify.rc")
        self.folgado(300)
        self.rodar(T0 + 300)
        self.assertEqual(len(self.notifies()), 2, self.notifies())

    def test_config_que_volta_zera_o_relogio(self):
        self.quebra_a_config()
        self.folgado()
        self.rodar()
        self.config({"hosts": {"mini16": {"admission": {"disk_min_gb": 15}}}})
        self.folgado(300)
        self.rodar(T0 + 300)
        self.assertEqual(len(self.notifies()), 1, self.notifies())  # config boa: calado
        self.quebra_a_config()  # outro episódio, 10 min depois: avisa já, não espera as 6 h do anterior
        self.folgado(600)
        self.rodar(T0 + 600)
        self.assertEqual(len(self.notifies()), 2, self.notifies())

    def test_dry_run_nao_avisa(self):
        self.quebra_a_config()
        self.folgado()
        p = self.rodar(T0, "--dry-run")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.calls(), [])

    def test_controle_config_boa_nao_avisa(self):
        self.folgado()
        self.assertEqual(self.rodar().returncode, 0)
        self.assertEqual(self.calls(), [])


if __name__ == "__main__":
    unittest.main()
