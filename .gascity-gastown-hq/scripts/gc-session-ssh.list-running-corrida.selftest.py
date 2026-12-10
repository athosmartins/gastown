#!/usr/bin/env python3
"""## Contents
O bug · O que o teste mede · Como rodar

ga-jfk74u7 — o list-running não pode apagar do registro <estado>/<host>/running/ a sessão de um start EM CURSO.

## O bug
`start` marca a sessão em running/ ANTES do ssh (o start leva ~10 s: preparo + abertura) e só no fim a tmux existe. Um `list-running` que pergunta ao host
nessa janela (a pergunta começa DEPOIS do registro e termina ANTES do new-session) recebe uma lista sem a sessão; a guarda antiga só protegia o registro mais
novo que a pergunta (`st_mtime < t0`), então o registro, mais velho que a pergunta, era apagado. O puxador do repasse (remote-shim-pump) olha esse registro,
achou vazio, saiu em 90 s, e a sessão do MBP ficou sem `gate-done` (rc 75) até o motor fechá-la por idle (medido em 10/12: o registro some em 12:30:27Z, o start só termina em 12:30:38Z).

## O que o teste mede
Carrega scripts/gc-session-ssh como módulo e roda `op_list_running` com a resposta do host trocada por uma lista fixa (sem rede, sem tmux):
  1. start em curso (o lock do start está tomado por outro processo) → o registro FICA;
  2. start/stop que correu DURANTE a pergunta (a geração do cache mudou) → o registro FICA;
  3. controle: nada em curso e geração igual → a sessão que o host não tem SAI do registro (o acerto automático continua) e a que ele tem FICA.

## Como rodar
`python3 -I scripts/gc-session-ssh.list-running-corrida.selftest.py` (exit 0 = tudo passou). Sem argumentos, sem rede, escreve só num diretório temporário.
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.path.join(HERE, "gc-session-ssh")
HOST = "m"
HOLDER = ("import fcntl, sys, time\n"
          "f = open(sys.argv[1], 'a')\n"
          "fcntl.flock(f, fcntl.LOCK_EX)\n"
          "print('held', flush=True)\n"
          "time.sleep(60)\n")


def load_module():
    loader = importlib.machinery.SourceFileLoader("gcssh_under_test", SCRIPT)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class ListRunningVsStart(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        cfgfile = os.path.join(self.tmp.name, "session-ssh.json")
        with open(cfgfile, "w") as f:
            json.dump({"default_host": HOST, "hosts": {HOST: {
                "ssh": "fakembp", "remote_root": "/Users/athos/gt-remote", "remote_home": "/Users/athos", "cap": 2, "socket": "gc-remote",
                "list_cache_s": 0}}}, f)
        self.state = os.path.join(self.tmp.name, "state")
        patch = {"GC_SSH_CONFIG": cfgfile, "GC_EXEC_STATE_DIR": self.state}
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
        self.holders = []
        self.addCleanup(self.release_lock)

    # ---- apoio ----
    def register(self, name: str, age_s: float = 60) -> str:
        """Registro de uma sessão nossa, mais VELHO que a pergunta (o start marcou antes de o list-running perguntar)."""
        self.cfg.mark(name, True)
        p = os.path.join(self.running, name)
        old = time.time() - age_s
        os.utime(p, (old, old))
        return p

    def hold_start_lock(self) -> None:
        """Outro processo toma o lock que o start segura do registro ao fim (flock de <estado>/<host>/lock): é o start em curso."""
        lockpath = os.path.join(self.cfg.mkstate(), "lock")
        pr = subprocess.Popen([sys.executable, "-I", "-c", HOLDER, lockpath], stdout=subprocess.PIPE, text=True)
        self.holders.append(pr)
        self.assertEqual(pr.stdout.readline().strip(), "held", "o processo que segura o lock não subiu")

    def release_lock(self) -> None:
        for pr in self.holders:
            pr.kill()
            pr.wait()
            pr.stdout.close()

    def list_running(self, live: list, during_ask=None) -> list:
        """op_list_running com a resposta do host trocada: `live` é o que a tmux do host diz; `during_ask` roda no meio da pergunta (um start/stop que corre ao lado)."""
        def fake_host_live(cfg, dry):
            t0 = time.time()
            if during_ask:
                during_ask()
            return list(live), t0
        self.m.host_live = fake_host_live
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = self.m.op_list_running("", False)
        self.assertEqual(rc, 0)
        return [x for x in buf.getvalue().split("\n") if x]

    # ---- os casos ----
    def test_start_em_curso_nao_perde_o_registro(self):
        p = self.register("w-remote-m-1")
        self.hold_start_lock()  # o start tem o lock desde antes do registro até o fim; a tmux dele ainda não existe
        self.list_running(live=["w-remote-m-0"])
        self.assertTrue(os.path.exists(p), "list-running apagou do registro a sessão de um start EM CURSO (o puxador do repasse acha o registro vazio e sai em 90 s)")

    def test_start_que_correu_durante_a_pergunta_nao_perde_o_registro(self):
        p = self.register("w-remote-m-2")
        # um start/stop que termina entre a pergunta ao host e a poda troca a geração (lr_invalidate); a lista que o host deu é de ANTES dele
        self.list_running(live=["w-remote-m-0"], during_ask=lambda: self.m.lr_invalidate(self.cfg))
        self.assertTrue(os.path.exists(p), "list-running apagou o registro mesmo com um start/stop correndo durante a pergunta (a lista do host é de antes dele)")

    def test_controle_sem_start_em_curso_o_registro_se_corrige_sozinho(self):
        gone = self.register("w-remote-m-3")      # o host já não tem esta (caiu por conta própria)
        alive = self.register("w-remote-m-4")     # o host tem esta
        out = self.list_running(live=["w-remote-m-4"])
        self.assertEqual(out, ["w-remote-m-4"])
        self.assertFalse(os.path.exists(gone), "o acerto automático do registro parou de funcionar: sessão que o host não tem devia sair")
        self.assertTrue(os.path.exists(alive), "sessão que o host tem não pode sair do registro")


if __name__ == "__main__":
    unittest.main(verbosity=2)
