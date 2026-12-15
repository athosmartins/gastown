"""test_esteira_ordem_log_repro.py (ga-ov8i33a): reproduz o bug «o log do disparo `gc order run esteira-destravador` guarda só os 300 PRIMEIROS caracteres da saída, e esses 300 são sempre os avisos `warning: builtin pack "dolt" on disk differs ...` do gc (stderr); o erro de verdade vem depois do corte e ninguém o vê». Medido em 15/12: 8 de 9 disparos do relógio com rc=1 e nenhum log dizendo por quê. O conserto registra a causa: descarta as linhas `warning:` do gc e, do que sobra, guarda o FIM (não o começo), mantendo o rc.

Roda: python3 -I scripts/test_esteira_ordem_log_repro.py
"""
import json, os, shutil, subprocess, sys, tempfile, unittest  # noqa: E401

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("ED_UNDER_TEST") or os.path.join(HERE, "esteira-destravador.py")
AGORA = 1800000000
# gc de mentira: grava o argv, imprime AVISO_N avisos de ~230 caracteres no stderr (o texto real do pack dolt), depois SAIDA_FIM e sai com FAKE_RC
GC_FALSO = r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_DIR/gc.calls"
i=0
while [ "$i" -lt "${AVISOS:-0}" ]; do
  echo 'warning: builtin pack "dolt" on disk differs from the copy embedded in this gc binary (2 files: commands/restart/run.sh, commands/sql/run.sh), and gc'"'"'s own hash record confirms this is a local edit, not stale content — your edit is preserved.' >&2
  i=$((i + 1))
done
[ -n "$SAIDA_FIM" ] && printf '%s\n' "$SAIDA_FIM" >&2
exit "${FAKE_RC:-0}"
"""
CAUSA = "Error: order esteira-destravador: dolt sql: connection refused (CAUSA-REAL-DO-RC1)"


class Mundo:
    """Cidade, HOME, estado, log e relógio de mentira; o gc é o executável acima."""

    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix="ordem-log-")
        self.city, self.home = os.path.join(self.tmp, "city"), os.path.join(self.tmp, "home")
        self.estado_dir, self.gc, self.log = os.path.join(self.city, ".gc", "esteira"), os.path.join(self.tmp, "gc"), os.path.join(self.tmp, "esteira.log")
        for d in (self.estado_dir, os.path.join(self.home, ".gc")):
            os.makedirs(d)
        with open(self.gc, "w") as f:
            f.write(GC_FALSO)
        os.chmod(self.gc, 0o755)
        with open(os.path.join(self.estado_dir, "state.json"), "w") as f:
            json.dump({"last_start": AGORA - 3 * 3600}, f)  # relógio vencido: o gatilho dispara
        with open(os.path.join(self.home, ".gc", "pilot-dispatchable.json"), "w") as f:
            json.dump({"generated_at": "2027-01-15T07:59:00Z", "ttl_seconds": 1800, "count": 200, "items": []}, f)

    def fecha(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def dispara(self, rc, avisos=0, fim=""):
        """-> (rc do gatilho, a linha do log sobre o `gc order run`)."""
        env = dict(os.environ, GC_CITY_PATH=self.city, HOME=self.home, ESTEIRA_NOW=str(AGORA), FAKE_DIR=self.tmp, ESTEIRA_GC=self.gc, ESTEIRA_LOG=self.log, FAKE_RC=str(rc), AVISOS=str(avisos), SAIDA_FIM=fim)
        p = subprocess.run([sys.executable, "-I", SUT, "gatilho", "--relogio"], env=env, capture_output=True, text=True, timeout=60)
        with open(self.log) as f:
            linhas, dentro = [], False
            for l in f.read().split("\n"):  # o registro do disparo vai da linha com `gc order run` até a próxima linha com carimbo (a saída do gc pode ter várias linhas)
                dentro = ("gc order run" in l) or (dentro and not l.startswith("[20"))
                if dentro:
                    linhas.append(l)
        return p.returncode, "\n".join(linhas)


class TestLogDoDisparo(unittest.TestCase):
    def setUp(self):
        self.m = Mundo()
        self.addCleanup(self.m.fecha)

    def test_erro_depois_de_3_avisos_aparece_no_log(self):
        rc, linha = self.m.dispara(1, avisos=3, fim=CAUSA)
        self.assertEqual(rc, 1)  # o código de saída do gatilho não muda
        self.assertIn("rc=1", linha)
        self.assertIn("CAUSA-REAL-DO-RC1", linha)

    def test_os_avisos_do_pack_nao_ocupam_o_log(self):
        _, linha = self.m.dispara(1, avisos=3, fim=CAUSA)
        self.assertNotIn("builtin pack", linha)

    def test_saida_longa_sem_avisos_guarda_o_fim(self):
        _, linha = self.m.dispara(1, fim="x" * 600 + " " + CAUSA)
        self.assertIn("CAUSA-REAL-DO-RC1", linha)

    def test_controle_saida_curta_sem_avisos_fica_inteira(self):
        rc, linha = self.m.dispara(1, fim=CAUSA)
        self.assertEqual(rc, 1)
        self.assertIn("rc=1", linha)
        self.assertIn("CAUSA-REAL-DO-RC1", linha)

    def test_controle_rc0_com_avisos_registra_rc0_e_last_fire(self):
        rc, linha = self.m.dispara(0, avisos=3)
        self.assertEqual(rc, 0)
        self.assertIn("rc=0", linha)
        with open(os.path.join(self.m.estado_dir, "state.json")) as f:
            self.assertEqual(json.load(f).get("last_fire"), AGORA)


if __name__ == "__main__":
    unittest.main(verbosity=2)
