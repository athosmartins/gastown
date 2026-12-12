#!/usr/bin/env python3
"""test_esteira_relogio_repro.py (ga-yswd1os): reproduz o bug «o destravador de 2 h da esteira roda de ~3,5 em ~3,5 h». O relógio dele é uma order `cooldown` servida pelo despachante de orders do motor (no máximo 4 orders por tick e uma olhada por rodízio, ~35 min de mediana medidos em docs/pending-engine-window/ga-ieo0wz1-order-dispatch-cap.README.md; que o rodízio estique com o Dolt lento é inferência, não medição): os 2 h são um piso, o período vira um múltiplo do rodízio e nada no código garante que uma rodada saia até 2 h depois da anterior. O conserto é um relógio de parede que não passa pelo despachante nem pelo histórico de beads: `esteira-destravador.py gatilho --relogio` (launchd) dispara `gc order run esteira-destravador` quando faz >= 2 h desde a última rodada, com a fila que estiver (cheia, vazia ou desconhecida).
`python3 -B -I .gascity-gastown-hq/scripts/test_esteira_relogio_repro.py` (ED_UNDER_TEST=<cópia do script> roda contra um mutante). Hoje 3 casos reprovam (falta o relógio) e 5 controles já passam: são as decisões de NÃO disparar, que um conserto torto (disparar sempre) quebra."""
import json, os, shutil, subprocess, sys, tempfile, unittest  # noqa: E401

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("ED_UNDER_TEST") or os.path.join(HERE, "esteira-destravador.py")
AGORA, DUAS_HORAS = 1800000000, 7200
GC_FALSO = '#!/bin/sh\nprintf "%s\\n" "$*" >> "$FAKE_DIR/gc.calls"\n'


class Mundo:
    """Cidade, HOME, estado e relógio de mentira; o gc é um executável que só grava o argv de cada chamada."""

    def __init__(self):
        self.tmp = tempfile.mkdtemp(prefix="relogio-")
        self.city, self.home = os.path.join(self.tmp, "city"), os.path.join(self.tmp, "home")
        self.estado_dir, self.gc = os.path.join(self.city, ".gc", "esteira"), os.path.join(self.tmp, "gc")
        for d in (self.estado_dir, os.path.join(self.home, ".gc")):
            os.makedirs(d)
        with open(self.gc, "w") as f:
            f.write(GC_FALSO)
        os.chmod(self.gc, 0o755)

    def fecha(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def grava(self, caminho, texto):
        with open(caminho, "w") as f:
            f.write(texto)

    def fila(self, count):
        self.grava(os.path.join(self.home, ".gc", "pilot-dispatchable.json"), json.dumps({"generated_at": "2027-01-15T07:59:00Z", "ttl_seconds": 1800, "count": count, "items": []}))  # 60 s antes de AGORA

    def estado(self, **kw):
        self.grava(os.path.join(self.estado_dir, "state.json"), json.dumps(kw))

    def chamadas_do_gatilho(self, *args):
        env = dict(os.environ, GC_CITY_PATH=self.city, HOME=self.home, ESTEIRA_NOW=str(AGORA), FAKE_DIR=self.tmp, ESTEIRA_GC=self.gc)
        subprocess.run([sys.executable, "-I", SUT, "gatilho"] + list(args), env=env, capture_output=True, text=True, timeout=60)
        try:
            with open(os.path.join(self.tmp, "gc.calls")) as f:
                return f.read().split("\n")[:-1]
        except FileNotFoundError:
            return []


class TestRelogioDoDestravador(unittest.TestCase):
    def setUp(self):
        self.m = Mundo()
        self.addCleanup(self.m.fecha)
        self.disparo = ["--city %s order run esteira-destravador" % self.m.city]

    def test_vencido_com_a_fila_cheia_dispara(self):
        self.m.estado(last_start=AGORA - 3 * 3600), self.m.fila(200)
        self.assertEqual(self.m.chamadas_do_gatilho("--relogio"), self.disparo)

    def test_vencido_com_a_fila_desconhecida_dispara(self):
        self.m.estado(last_start=AGORA - 3 * 3600)  # sem arquivo da fila: «não sei», o relógio não depende dela
        self.assertEqual(self.m.chamadas_do_gatilho("--relogio"), self.disparo)

    def test_exatamente_2h_dispara(self):
        self.m.estado(last_start=AGORA - DUAS_HORAS), self.m.fila(200)
        self.assertEqual(self.m.chamadas_do_gatilho("--relogio"), self.disparo)

    def test_controle_antes_do_prazo_nao_dispara(self):
        self.m.estado(last_start=AGORA - DUAS_HORAS + 1), self.m.fila(200)
        self.assertEqual(self.m.chamadas_do_gatilho("--relogio"), [])

    def test_controle_sem_a_opcao_so_a_fila_decide(self):
        self.m.estado(last_start=AGORA - 3 * 3600), self.m.fila(200)  # a order exec do despachante roda sem --relogio: o relógio é do launchd
        self.assertEqual(self.m.chamadas_do_gatilho(), [])

    def test_controle_desligada_nao_dispara(self):
        self.m.estado(last_start=AGORA - 3 * 3600), self.m.fila(200), self.m.grava(os.path.join(self.m.city, ".gc", "esteira.off"), "")
        self.assertEqual(self.m.chamadas_do_gatilho("--relogio"), [])

    def test_controle_rodada_ativa_nao_dispara(self):
        self.m.estado(last_start=AGORA - 3 * 3600), self.m.fila(200)
        lease = os.path.join(self.m.estado_dir, "rodada.lock")
        os.makedirs(lease), os.utime(lease, (AGORA - 60, AGORA - 60))  # lease com sinal de vida de 1 min atrás
        self.assertEqual(self.m.chamadas_do_gatilho("--relogio"), [])

    def test_controle_tentativa_recente_nao_dispara(self):
        self.m.estado(last_start=AGORA - 3 * 3600, last_try=AGORA - 899), self.m.fila(200)  # depois de uma falha, nova tentativa só em 15 min
        self.assertEqual(self.m.chamadas_do_gatilho("--relogio"), [])


if __name__ == "__main__":
    unittest.main()
