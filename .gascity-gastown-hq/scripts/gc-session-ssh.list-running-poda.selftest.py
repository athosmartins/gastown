#!/usr/bin/env python3
"""## Contents
Os dois achados · O que o teste mede · Como rodar

ga-jv069r2 — os dois achados RARO do gate em ga-jfk74u7 (a poda que o list-running faz no registro <estado>/<host>/running/ com a lista que o host deu).

## Os dois achados
1. A poda (prune_registry) só sabe que um start correu ao lado da pergunta por duas provas: o lock do start (tomado = em curso) e a geração do cache (lr/gen, que o start troca antes e depois do ssh).
   A geração é auxiliar: lr_invalidate, quando não consegue gravá-la (pasta lr/ sem escrita), só LOGA e o start segue. O start que TERMINA durante a pergunta já soltou o lock e, sem geração nova,
   não deixa prova nenhuma: o registro dele, mais velho que a pergunta e ausente da lista (a tmux só nasceu depois dela), era apagado (o efeito, medido no ga-jfk74u7: o puxador do repasse acha o registro vazio e sai em 90 s).
2. No laço da poda, o os.stat de uma entrada que um stop acabou de apagar levantava OSError e o `except` de fora largava o laço inteiro: as outras entradas velhas ficavam no registro.
   Medido ao escrever este teste: um link quebrado ou em laço no registro (o stat dá ENOENT/ELOOP sempre) larga o laço do mesmo jeito, e como a entrada não some, larga em TODA chamada:
   as entradas que vêm depois dela na listagem nunca são podadas (o fantasma que some sozinho se cura na chamada seguinte).

## O que o teste mede
Carrega scripts/gc-session-ssh como módulo (ou o script de GCSSH_UNDER_TEST) e roda op_list_running com a resposta do host trocada por uma lista fixa (sem rede, sem tmux).
  A. O op_start REAL roda numa thread com o ssh (remote) falso parado na abertura; o list-running pergunta nessa hora e só recebe a resposta quando o start já terminou:
     lr/gen que não troca (sempre, ou só a de depois do ssh) x start que termina bem / ambíguo (o ssh cai depois de o script rodar) → o registro FICA.
     Controles: com lr/ gravável o registro fica; start recusado com clareza sai do registro (a renovação não o ressuscita); um stop que correu ao lado do start não é desfeito;
     start que terminou ANTES da pergunta e sessão que o host não tem → sai (o acerto automático continua).
  B. Laço da poda com a entrada que some entre o listdir e o stat, e com link quebrado / em laço: as outras entradas velhas SAEM, a que o stat não lê FICA (não sei não é «nada lá»).
Como o lr_invalidate falha: o tmp dele (lr/gen.tmp<pid>) vira uma PASTA, então o open(..., "w") dá IsADirectoryError, que ele só loga; vale para qualquer usuário (chmod não vale para root).

## Como rodar
`python3 -B -I scripts/gc-session-ssh.list-running-poda.selftest.py` (exit 0 = tudo passou). `GCSSH_UNDER_TEST=<script>` troca o script em teste. Sem rede; escreve só num diretório temporário.
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.environ.get("GCSSH_UNDER_TEST") or os.path.join(HERE, "gc-session-ssh")
HOST = "m"
NAME = "remote-test-poda"  # casa o TEST_RE do provider: a sessão de teste abre sem a liberação de sessão real e sem o guarda de clone
INVAL_FAIL = "não consegui trocar a geração"  # a linha que o lr_invalidate loga quando não grava lr/gen


def load_module():
    loader = importlib.machinery.SourceFileLoader("gcssh_under_test", SCRIPT)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        cfgfile = os.path.join(self.tmp.name, "session-ssh.json")
        with open(cfgfile, "w") as f:
            json.dump({"default_host": HOST, "hosts": {HOST: {
                "ssh": "fakembp", "remote_root": "/Users/athos/gt-remote", "remote_home": "/Users/athos", "cap": 2, "socket": "gc-remote",
                "list_cache_s": 0}}}, f)
        patch = {"GC_SSH_CONFIG": cfgfile, "GC_EXEC_STATE_DIR": os.path.join(self.tmp.name, "state")}
        saved = {k: os.environ.get(k) for k in list(patch) + ["GC_SSH_HOST"]}
        os.environ.update(patch)
        os.environ.pop("GC_SSH_HOST", None)

        def restore():
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
        self.addCleanup(restore)
        self.m = load_module()
        self.cfg = self.m.Cfg(host=HOST)
        self.running = os.path.join(self.cfg.state, "running")

    def register(self, name: str, age_s: float = 60) -> str:
        """Registro de uma sessão nossa, mais VELHO que a pergunta (o start marcou antes de o list-running perguntar). Idade negativa = mais NOVO que ela."""
        self.cfg.mark(name, True)
        p = os.path.join(self.running, name)
        t = time.time() - age_s
        os.utime(p, (t, t))
        return p

    def list_running(self, host_live) -> list:
        """op_list_running com a pergunta ao host trocada por `host_live(cfg, dry) -> (lista, t0)`."""
        self.m.host_live = host_live
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = self.m.op_list_running("", False)
        self.assertEqual(rc, 0)
        return [x for x in buf.getvalue().split("\n") if x]

    def log_text(self) -> str:
        try:
            with open(os.path.join(self.cfg.state, "session-ssh.log")) as f:
                return f.read()
        except OSError:
            return ""


class StartThatEndsDuringTheAsk(Base):
    def sabotage_lr(self) -> None:
        """A partir daqui o lr_invalidate não grava lr/gen: o tmp dele é uma pasta (o open dá IsADirectoryError, só logado)."""
        os.makedirs(os.path.join(self.cfg.state, "lr"), 0o700, exist_ok=True)
        os.mkdir(os.path.join(self.cfg.state, "lr", f"gen.tmp{os.getpid()}"))

    def scenario(self, lr_break: str = "none", outcome: str = "ok", when: str = "during", stop_during_start: bool = False) -> tuple:
        """O op_start REAL numa thread, parado na abertura (2ª chamada ao host: a tmux ainda não existe), e um list-running cuja pergunta começa nessa hora e devolve a lista de ANTES da tmux.
        lr_break: none | always (lr/gen nunca grava) | after-first (a invalidação de antes do ssh grava, a de depois não). outcome: ok | ambiguous (o ssh cai depois de o script rodar) | refused (rc 1).
        when: during (o start termina DURANTE a pergunta) | before (termina antes de ela começar). Devolve (caminho do registro, resultado do start)."""
        in_open, release = threading.Event(), threading.Event()
        self.addCleanup(release.set)  # uma asserção que falhe no meio nunca deixa a thread presa
        calls, res = [], {}
        entry = os.path.join(self.running, NAME)

        def fake_remote(cfg, body, timeout=0, dry=False):
            calls.append(1)
            if len(calls) == 1:  # o preparo
                if lr_break == "after-first":
                    self.sabotage_lr()  # a invalidação de ANTES do ssh já deu certo; a de DEPOIS não vai
                return 0, "", ""
            in_open.set()  # a abertura
            release.wait(30)
            if stop_during_start:
                self.cfg.mark(NAME, False)  # o fim de um op_stop que correu ao lado do start
            if outcome == "ambiguous":
                raise self.m.Unreachable("ssh caiu depois de o script rodar no host")
            if outcome == "refused":
                return 1, "", "o host recusou"
            return 0, "", ""
        self.m.remote = fake_remote
        if lr_break == "always":
            self.sabotage_lr()

        def run_start():
            try:
                res["rc"] = self.m.op_start(self.cfg, NAME, [], False)
            except Exception as e:  # noqa: BLE001 - o desfecho (Fail/Unreachable) é o que o teste confere
                res["exc"] = e
        req = json.dumps({"work_dir": "/Users/athos/gt-remote/work", "command": "cat", "env": {}})
        with mock.patch.object(sys, "stdin", io.StringIO(req)):
            th = threading.Thread(target=run_start, daemon=True)
            th.start()
            self.assertTrue(in_open.wait(10), f"o start não chegou na abertura: {res}")
        self.assertTrue(os.path.exists(entry), "ponto de partida: o start registra a sessão antes do ssh")

        def finish_start():
            release.set()
            th.join(10)
            self.assertFalse(th.is_alive(), "o start não terminou")
            res["entry_after_start"] = os.path.exists(entry)

        def host_live(cfg, dry):
            t0 = time.time()  # a pergunta começa AQUI, com o start na abertura: o registro é mais velho que ela
            if when == "during":
                time.sleep(0.02)  # o fim do start fica claramente depois de t0, mesmo com a hora de arquivo grosseira
                finish_start()
            return [], t0  # a lista é a de ANTES de a tmux existir: não tem a sessão
        if when == "before":
            finish_start()
            time.sleep(0.05)
        self.list_running(host_live)
        return entry, res

    def inval_failures(self) -> int:
        return self.log_text().count(INVAL_FAIL)

    # ---- as células que o achado descreve: o registro de uma sessão VIVA não pode sair ----
    LOST = ("list-running apagou do registro a sessão de um start que TERMINOU durante a pergunta (lr/gen não trocou: o lr_invalidate não gravou; "
            "efeito medido no ga-jfk74u7: o puxador do repasse acha o registro vazio e sai em 90 s)")

    def test_start_ok_com_a_geracao_que_nunca_troca(self):
        entry, res = self.scenario("always", "ok")
        self.assertEqual(res.get("rc"), 0, res)
        self.assertGreaterEqual(self.inval_failures(), 1, "a sabotagem de lr/gen não pegou: o teste mediria o caso feliz")
        self.assertTrue(os.path.exists(entry), self.LOST)

    def test_start_ambiguo_com_a_geracao_que_nunca_troca(self):
        entry, res = self.scenario("always", "ambiguous")
        self.assertIsInstance(res.get("exc"), self.m.Unreachable, res)
        self.assertGreaterEqual(self.inval_failures(), 1, "a sabotagem de lr/gen não pegou: o teste mediria o caso feliz")
        self.assertTrue(os.path.exists(entry), self.LOST + " — start ambíguo: a sessão pode existir no host")

    def test_start_ok_com_so_a_invalidacao_de_depois_falhando(self):
        entry, res = self.scenario("after-first", "ok")
        self.assertEqual(res.get("rc"), 0, res)
        self.assertEqual(self.inval_failures(), 1, "esperava só a invalidação de DEPOIS do ssh falhando")
        self.assertTrue(os.path.exists(entry), self.LOST)

    def test_start_ambiguo_com_so_a_invalidacao_de_depois_falhando(self):
        entry, res = self.scenario("after-first", "ambiguous")
        self.assertIsInstance(res.get("exc"), self.m.Unreachable, res)
        self.assertEqual(self.inval_failures(), 1, "esperava só a invalidação de DEPOIS do ssh falhando")
        self.assertTrue(os.path.exists(entry), self.LOST + " — start ambíguo: a sessão pode existir no host")

    # ---- controles: já passam hoje, e um conserto torto os quebra ----
    def test_controle_com_lr_gravavel_o_registro_fica(self):
        entry, res = self.scenario("none", "ok")
        self.assertEqual(res.get("rc"), 0, res)
        self.assertEqual(self.inval_failures(), 0)
        self.assertTrue(os.path.exists(entry), "com a geração trocando, o start que terminou durante a pergunta tem de ficar no registro")

    def test_controle_start_recusado_com_clareza_sai_do_registro(self):
        entry, res = self.scenario("always", "refused")
        self.assertIsInstance(res.get("exc"), self.m.Fail, res)
        self.assertFalse(os.path.exists(entry), "start que o host recusou com clareza não pode ficar no registro (a renovação do fim do start não ressuscita nada)")

    def test_controle_stop_que_correu_ao_lado_do_start_nao_e_desfeito(self):
        entry, res = self.scenario("none", "ok", when="before", stop_during_start=True)
        self.assertFalse(res["entry_after_start"], "o fim do start recriou o registro que um stop tinha acabado de tirar")
        self.assertNotIn("não consegui renovar", self.log_text(), "registro que um stop já tirou é o normal, não uma falha da renovação: nada vai para o log")

    def test_controle_start_que_terminou_antes_da_pergunta_e_sessao_que_o_host_nao_tem_saem(self):
        entry, res = self.scenario("always", "ok", when="before")
        self.assertEqual(res.get("rc"), 0, res)
        self.assertTrue(res["entry_after_start"])
        self.assertFalse(os.path.exists(entry), "o acerto automático parou: sessão que o host não tem (o start terminou ANTES da pergunta) tinha de sair")


class PruneLoopVsOddEntries(Base):
    def prune(self, live: list, first=(), ghosts=()) -> None:
        """op_list_running com o host dando `live`; o listdir do registro devolve primeiro os `ghosts` (nomes que estavam na listagem e sumiram antes do stat: um stop os tirou)
        e depois as entradas reais, `first` na frente (a ordem real do listdir depende do sistema de arquivos)."""
        real = os.listdir

        def fake_listdir(p="."):
            if os.fspath(p) == self.running:
                return list(ghosts) + sorted(real(p), key=lambda n: (n not in first, n))
            return real(p)
        with mock.patch.object(os, "listdir", fake_listdir):
            self.list_running(lambda cfg, dry: (list(live), time.time()))

    def entries(self):
        self.gone = [self.register(f"b-gone-{i}") for i in (1, 2, 3)]  # velhas, o host já não tem: têm de SAIR
        self.fresh = self.register("c-fresh", age_s=-5)                # mais nova que a pergunta (start em curso): fica
        self.alive = self.register("d-alive")                          # o host tem: fica

    def assert_pruned_the_rest(self, why: str) -> None:
        for p in self.gone:
            self.assertFalse(os.path.lexists(p), f"{why}: {os.path.basename(p)} era velha e o host não a tem, tinha de sair do registro")
        self.assertTrue(os.path.exists(self.fresh), "registro mais novo que a pergunta não pode sair")
        self.assertTrue(os.path.exists(self.alive), "sessão que o host tem não pode sair")

    def test_entrada_que_sumiu_entre_o_listdir_e_o_stat_nao_para_a_poda(self):
        self.entries()
        self.prune(["d-alive"], ghosts=["a-ghost"])
        self.assert_pruned_the_rest("uma entrada tirada por um stop entre o listdir e o stat parou o laço")

    def test_link_quebrado_nao_para_a_poda_das_outras(self):
        self.entries()
        os.symlink("/nonexistent/alvo", os.path.join(self.running, "a-quebrado"))
        self.prune(["d-alive"], first=["a-quebrado"])
        self.assert_pruned_the_rest("um link quebrado no registro (o stat dá ENOENT sempre) parou o laço")

    def test_laco_de_links_nao_para_a_poda_das_outras(self):
        self.entries()
        os.symlink("a-laco", os.path.join(self.running, "a-laco"))
        self.prune(["d-alive"], first=["a-laco"])
        self.assert_pruned_the_rest("um laço de links no registro (o stat dá ELOOP sempre) parou o laço")

    # ---- controles ----
    def test_controle_sem_entrada_torta_a_poda_tira_as_velhas(self):
        self.entries()
        self.prune(["d-alive"])
        self.assert_pruned_the_rest("controle")

    def test_controle_entrada_que_o_stat_nao_le_fica_no_registro(self):
        self.entries()
        quebrado = os.path.join(self.running, "a-quebrado")
        os.symlink("/nonexistent/alvo", quebrado)
        self.prune(["d-alive"], first=["a-quebrado"])
        self.assertTrue(os.path.lexists(quebrado), "entrada de que não dá para ler a idade não é apagada: não sei não vira «nada lá»")


if __name__ == "__main__":
    unittest.main(verbosity=2)
