#!/usr/bin/env python3
"""## Contents
O achado · O que o teste mede · Como rodar

ga-62olujp — o RARO do gate em ga-kx08xop: `gc-session-ssh list-running` sai rc 0 e mudo para um host `sleeps` (notebook) que não respondeu e não tem sessão nossa registrada, e o oráculo do MBP lia isso como «0 vivas».

## O achado
O silêncio do notebook é o contrato do ENGINE (a lista do servidor não cai porque o MBP dorme). Quem CONTA vagas pela lista precisa saber se o host RESPONDEU: com GC_SSH_LIST_STRICT ligado o provider trata esse host como qualquer outro
(erro, rc 1, o motivo no stderr), e «rc 0 e nada impresso» passa a querer dizer só «o host respondeu e não tem sessão nossa». O teste de PONTA A PONTA (oráculo real, provider real, só o ssh falso) é mbp-node-capacity.host-fora.selftest.sh
(travado); este é o da INTERFACE do provider.

## O que o teste mede
Carrega scripts/gc-session-ssh como módulo (ou o script de GCSSH_UNDER_TEST) e roda op_list_running / main com a resposta do host trocada (host_live): sem rede, sem tmux, escreve só num diretório temporário.
  A. Sem a variável (ausente, vazia ou "0") o silêncio do engine fica como era: rc 0, nada impresso, a linha «não conta» no log quando o ssh foi tentado e nenhuma linha quando a falha veio do fato guardado.
  B. Com a variável (qualquer outro texto: «1», «true», «yes», «2»; erro de digitação cai no lado que recusa) o host que dorme, sem registro, que não respondeu é ERRO (Fail; o fato guardado dá FailCached, sem linha de log), com o motivo
     na frente, e a linha «não conta» NÃO é gravada. O host que RESPONDEU, vazio ou com sessões, segue valendo (estrito não transforma resposta em erro).
  C. Fora do caso, nada muda com a variável: host `sleeps` COM sessão registrada, host que não dorme e Fail que não é «não respondeu» já eram erro e continuam sem o aviso de modo estrito; em vários hosts a lista dos outros sai e o erro é de lista parcial.
  M. Mutantes: cada um troca UMA peça do conserto numa cópia do provider e este mesmo arquivo roda contra ela; tem de reprovar POR ASSERÇÃO (um mutante que não compila ou morre por exceção não conta como morto).

## Como rodar
`python3 -B -I scripts/gc-session-ssh.list-running-estrito.selftest.py` (exit 0 = tudo passou). `GCSSH_UNDER_TEST=<script>` troca o script em teste (e desliga os mutantes). Sem rede.
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.environ.get("GCSSH_UNDER_TEST") or os.path.join(HERE, "gc-session-ssh")
SLEEPS_HOST, PLAIN_HOST = "m", "s"
VAR = "GC_SSH_LIST_STRICT"
NOT_COUNTED = "host sem resposta e sem sessão nossa registrada, não conta"  # a linha de log do silêncio do engine (só quando o ssh foi tentado)
STRICT_TAG = "(modo estrito)"
CAUSE = "ssh para o host m (fakembp) falhou: Operation timed out"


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
            json.dump({"default_host": PLAIN_HOST, "hosts": {
                SLEEPS_HOST: {"ssh": "fakembp", "cap": 2, "remote_root": "/Users/athos/gt-remote", "remote_home": "/Users/athos", "socket": "gc-remote", "mini_home": "/Users/test",
                              "presence_gate": True, "sleeps": True, "gui_agent": True, "session_env": {"path": ["/usr/bin", "/bin"], "claude": "/usr/local/bin/claude"}, "list_cache_s": 0},
                PLAIN_HOST: {"ssh": "fakehost", "cap": 2, "remote_root": "/home/x/gt-remote", "remote_home": "/home/x", "socket": "gc-remote", "list_cache_s": 0}}}, f)
        self.state = os.path.join(self.tmp.name, "state")
        patch = mock.patch.dict(os.environ, {"GC_SSH_CONFIG": cfgfile, "GC_EXEC_STATE_DIR": self.state})
        patch.start()
        self.addCleanup(patch.stop)  # o patch.dict devolve o os.environ inteiro (inclusive o que o teste puser ou tirar)
        for k in (VAR, "GC_SSH_HOST", "GC_SSH_DRYRUN"):
            os.environ.pop(k, None)
        self.m = load_module()

    def fresh(self):
        shutil.rmtree(self.state, ignore_errors=True)

    def register(self, name="wa-worker-remote-m-1"):
        self.m.Cfg(host=SLEEPS_HOST).mark(name, True)

    def log_text(self, host=SLEEPS_HOST) -> str:
        # vazio (sem arquivo) → ""; falhou/ilegível → o teste sobe a exceção, nunca finge «sem linha»
        try:
            with open(os.path.join(self.state, host, "session-ssh.log")) as f:
                return f.read()
        except FileNotFoundError:
            return ""

    def down(self, cached=False):
        """host_live de um host que NÃO respondeu: o ssh falhou (Unreachable) ou o fato «host fora» guardado (UnreachableCached)."""
        def fake(cfg, dry):
            if cached:
                raise self.m.UnreachableCached(f"{CAUSE} [fato guardado há 3s, vale 30s: este ssh nem foi tentado]")
            raise self.m.Unreachable(CAUSE)
        return fake

    def setstrict(self, val):
        if val is None:
            os.environ.pop(VAR, None)
        else:
            os.environ[VAR] = val

    def listing(self, host_live, strict=None, host=SLEEPS_HOST):
        """op_list_running com a pergunta ao host trocada por `host_live`; (stdout, exceção Fail ou None). host=None = todos os hosts da config."""
        self.m.host_live = host_live
        self.setstrict(strict)
        if host:
            os.environ["GC_SSH_HOST"] = host
        buf, exc = io.StringIO(), None
        with contextlib.redirect_stdout(buf):
            try:
                self.assertEqual(self.m.op_list_running("", False), 0)
            except self.m.Fail as e:
                exc = e
        return buf.getvalue(), exc

    def run_main(self, host_live, strict=None):
        """O `main` de verdade (stderr, rc e a linha de log do erro) para o host que dorme."""
        self.m.host_live = host_live
        self.setstrict(strict)
        os.environ["GC_SSH_HOST"] = SLEEPS_HOST
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = self.m.main(["gc-session-ssh", "list-running", ""])
        return rc, out.getvalue(), err.getvalue()


class A_SilencioDoEngine(Base):
    def test_sem_a_variavel_ou_desligada_o_notebook_fora_sai_calado(self):
        for val in (None, "", "0"):
            for cached in (False, True):
                with self.subTest(valor=val, fato_guardado=cached):
                    self.fresh()
                    out, exc = self.listing(self.down(cached), val)
                    self.assertEqual((out, exc), ("", None), "o contrato do engine: rc 0 e nada impresso")
                    self.assertEqual(NOT_COUNTED in self.log_text(), not cached, "a linha só quando o ssh foi tentado (o fato guardado não repete)")


class B_Estrito(Base):
    def test_notebook_fora_sem_registro_vira_erro(self):
        for val in ("1", "true", "yes", "2"):
            with self.subTest(valor=val):
                self.fresh()
                out, exc = self.listing(self.down(), val)
                self.assertEqual(out, "")
                self.assertIs(type(exc), self.m.Fail, "falha fresca: Fail comum (o main a registra no log)")
                self.assertIn(STRICT_TAG, str(exc))
                self.assertIn(CAUSE, str(exc), "a causa do ssh vai junto")

    def test_fato_guardado_vira_erro_sem_linha_de_log(self):
        self.fresh()
        out, exc = self.listing(self.down(cached=True), "1")
        self.assertEqual(out, "")
        self.assertIs(type(exc), self.m.FailCached, "o fato guardado: FailCached (sem linha de log, ga-mswg06s)")
        self.assertIn(STRICT_TAG, str(exc))
        self.assertIn("fato guardado", str(exc))

    def test_main_fresca_registra_a_falha_e_nao_a_linha_de_nao_conta(self):
        self.fresh()
        rc, out, err = self.run_main(self.down(), "1")
        self.assertEqual((rc, out), (1, ""))
        self.assertTrue(err.startswith("gc-session-ssh list-running: " + STRICT_TAG), err)
        log = self.log_text()
        self.assertIn("FALHOU", log)
        self.assertNotIn(NOT_COUNTED, log, "o silêncio do engine não é registrado quando a falha virou erro")

    def test_main_do_fato_guardado_nao_grava_nada_no_log(self):
        self.fresh()
        rc, out, err = self.run_main(self.down(cached=True), "1")
        self.assertEqual((rc, out), (1, ""))
        self.assertIn(STRICT_TAG, err)
        self.assertEqual(self.log_text(), "", "seis pedidos seguidos com o host fora não enchem o log")

    def test_host_que_respondeu_segue_valendo(self):
        for names in ([], ["wa-worker-remote-m-1", "wa-worker-remote-m-2"]):
            with self.subTest(sessoes=len(names)):
                self.fresh()
                out, exc = self.listing(lambda cfg, dry, n=names: (n, None), "1")
                self.assertEqual(out, "".join(x + "\n" for x in names))
                self.assertIsNone(exc, "o modo estrito só muda o silêncio de quem NÃO respondeu: resposta vazia é resposta")


class C_ForaDoCaso(Base):
    def test_com_sessao_registrada_ja_era_erro_e_nao_leva_o_aviso(self):
        for val in (None, "1"):
            with self.subTest(valor=val):
                self.fresh()
                self.register()
                out, exc = self.listing(self.down(), val)
                self.assertEqual(out, "")
                self.assertIs(type(exc), self.m.Fail)
                self.assertNotIn(STRICT_TAG, str(exc), "registro não vazio segue pela regra de sempre")

    def test_host_que_nao_dorme_ja_era_erro_e_nao_leva_o_aviso(self):
        for val in (None, "1"):
            with self.subTest(valor=val):
                self.fresh()
                out, exc = self.listing(self.down(), val, host=PLAIN_HOST)
                self.assertEqual(out, "")
                self.assertIs(type(exc), self.m.Fail)
                self.assertNotIn(STRICT_TAG, str(exc))

    def test_falha_que_nao_e_nao_respondeu_continua_erro(self):
        def truncated(cfg, dry):
            raise self.m.Fail("resposta de m sem marcadores (rc=0): sem mensagem")
        for val in (None, "1"):
            with self.subTest(valor=val):
                self.fresh()
                out, exc = self.listing(truncated, val)
                self.assertEqual(out, "")
                self.assertIs(type(exc), self.m.Fail)
                self.assertNotIn(STRICT_TAG, str(exc))

    def test_varios_hosts_a_lista_dos_outros_sai_e_o_estrito_a_marca_parcial(self):
        def by_host(cfg, dry):
            if cfg.host == PLAIN_HOST:
                return ["pool-1"], None
            raise self.m.Unreachable(CAUSE)
        self.fresh()
        out, exc = self.listing(by_host, None, host=None)
        self.assertEqual((out, exc), ("pool-1\n", None), "engine: o notebook fora não derruba a lista do servidor")
        self.fresh()
        out, exc = self.listing(by_host, "1", host=None)
        self.assertEqual(out, "pool-1\n", "estrito: a lista dos outros hosts sai igual")
        self.assertIs(type(exc), self.m.Fail, "estrito: o notebook que não respondeu faz a lista PARCIAL (rc 1)")


# (nome, trecho do provider, troca): cada um desfaz UMA peça do conserto
MUTANTS = [
    ("estrito-ignorado", "if strict and cfg.sleeps and not cfg.known():", "if False and cfg.sleeps and not cfg.known():"),
    ("estrito-vale-com-registro", "if strict and cfg.sleeps and not cfg.known():", "if strict and cfg.sleeps:"),
    ("estrito-vale-em-host-que-nao-dorme", "if strict and cfg.sleeps and not cfg.known():", "if strict and not cfg.known():"),
    ("estrito-nao-registra-a-falha", 'bad.append(f"(modo estrito) host que dorme, nada registrado: {e}")', "pass"),
    ("fato-guardado-vira-falha-fresca", "bad_fresh |= not isinstance(e, UnreachableCached)", "bad_fresh = True"),
    ("estrito-segue-para-o-silencio", "bad_fresh |= not isinstance(e, UnreachableCached)\n                continue", "bad_fresh |= not isinstance(e, UnreachableCached)"),
    ("so-o-1-liga", 'not in ("", "0")', '== "1"'),
    ("o-zero-liga", 'not in ("", "0")', '!= ""'),
    ("o-vazio-liga", 'not in ("", "0")', 'not in ("0",)'),
]


@unittest.skipIf(os.environ.get("GCSSH_UNDER_TEST"), "mutantes só rodam contra o provider do repositório")
class M_Mutantes(unittest.TestCase):
    def test_cada_mutante_reprova_por_assercao(self):
        with open(SCRIPT, encoding="utf-8") as f:
            src = f.read()
        with tempfile.TemporaryDirectory() as d:
            for name, old, new in MUTANTS:
                with self.subTest(mutante=name):
                    self.assertEqual(src.count(old), 1, f"a âncora do mutante {name} tem de existir exatamente 1 vez no provider")
                    mutated = src.replace(old, new, 1)
                    compile(mutated, name, "exec")  # inválido (não compila) NÃO conta como morto
                    path = os.path.join(d, name)
                    with open(path, "w", encoding="utf-8") as f:
                        f.write(mutated)
                    p = subprocess.run([sys.executable, "-B", "-I", os.path.realpath(__file__)], env=dict(os.environ, GCSSH_UNDER_TEST=path),
                                       capture_output=True, timeout=120, stdin=subprocess.DEVNULL)
                    err = p.stderr.decode("utf-8", "replace")
                    self.assertNotEqual(p.returncode, 0, f"mutante {name} SOBREVIVEU")
                    self.assertIn("FAIL:", err, f"mutante {name} morreu por exceção, não por asserção:\n{err[-600:]}")


if __name__ == "__main__":
    unittest.main()
