#!/usr/bin/env -S python3 -I
"""test_nightly_update_machines_raro.py — os 4 achados RARO que o gate abriu sobre a fatia 5 (ga-3gh8dx7.1.4) na bead ga-9cd9r5k (run ga-2at2niv). Hermético, no arnês de test_nightly_update_machines.py: o ssh é um stub (o deste arquivo, que também pendura e esconde um arquivo) e a presença é um stub; nada toca ssh, máquina ou rede reais.

Contents
  Casos · Como roda

CASOS  (1) «dormindo» só com prova de que o host não respondeu (prazo esgotado, `timed out`, `Timeout, server`, `No route to host`); recusa de conexão, rede da origem fora, conexão fechada, porta torta e rc 255 sem texto são `unreachable` com bead até no MBP; o host que RESPONDEU (chave, host key, nome) segue `unreachable` mesmo com um prazo estourado ao lado · (2) entrada de `path_extra` ou de `ssh_opts` que o job descartaria calado (espaço, vazia, `;`, não-texto) e lista que não é lista = a máquina vira `error` com a entrada nomeada e o ssh nem é tentado; chave ausente, null e lista vazia seguem sem defeito · (3) host que o ssh leria como opção (começa com `-`) nunca chega ao ssh · (4) o manifest (NU_MANIFEST) viaja no PAYLOAD: o worker remoto não abre um caminho do disco do orquestrador, e um `manifest` do payload que não é manifest é erro, nunca o padrão.
Como roda: `python3 -B -I scripts/test_nightly_update_machines_raro.py [Classe.teste ...]` (NU_SCRIPT troca o alvo).
"""
from __future__ import annotations

import json
import os
import shutil
import sys
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no caminho de import
from test_nightly_update import NIGHT, put  # noqa: E402
from test_nightly_update_machines import Fleet  # noqa: E402

# o ssh de mentira, no desenho do arnês irmão (que só tem o 1º modo), com 3 modos por host: ssh_down/<host> = não chega (rc 255; o texto do arquivo vai ao stderr TAL COMO está, e arquivo vazio = nenhum texto) · ssh_hang/<host> = pendura até o prazo da máquina · ssh_hide/<host> = o arquivo que ele nomeia some enquanto o comando remoto roda e volta depois (a «máquina» tem OUTRO disco)
SSH = r'''#!/bin/sh
echo "$@" >> "$ST_ROOT/ssh.log"
while [ "$1" = "-o" ]; do shift 2; done
host="$1"; shift
[ -e "$ST_ROOT/ssh_down/$host" ] && { cat "$ST_ROOT/ssh_down/$host" >&2; exit 255; }
[ -e "$ST_ROOT/ssh_hang/$host" ] && exec sleep 300
ST="$ST_ROOT/$host"; HOME="$ST/h"; export ST HOME
if [ -e "$ST_ROOT/ssh_hide/$host" ]; then
  p="$(cat "$ST_ROOT/ssh_hide/$host")"; mv "$p" "$p.away"; sh -c "$*"; rc=$?; mv "$p.away" "$p"; exit $rc
fi
exec sh -c "$*"
'''
TIMEOUT = "ssh: connect to host mbpt port 22: Operation timed out\n"


class MachinesRaro(Fleet):
    def setUp(self):
        super().setUp()
        put(os.path.join(self.bin, "ssh"), SSH)
        self.base_cfg = json.loads(json.dumps(self.cfg))

    def cell(self, only: str, edit=None, down: dict = None, hang: str = "", hide: dict = None, manifest: dict = None, extra: dict = None):
        """Uma célula limpa: o estado das 3 máquinas de volta ao começo, sem log nem estado da noite, a config do ssh com `edit(hosts)` aplicada e o que o ssh de mentira faz por host. Devolve o processo de `--only <only>`."""
        shutil.rmtree(self.out, True)
        for d in ("ssh_down", "ssh_hang", "ssh_hide"):
            shutil.rmtree(os.path.join(self.root, d), True)
        for f in ("bd.log", "notify.log", "ssh.log"):
            if os.path.exists(os.path.join(self.root, f)):
                os.unlink(os.path.join(self.root, f))
        self.fleet()
        if manifest is not None:
            put(os.path.join(self.T, "manifest.json"), json.dumps(manifest), 0o644)
        self.cfg = json.loads(json.dumps(self.base_cfg))
        if edit:
            edit(self.cfg["hosts"])
        self.write_cfg()
        for h, text in (down or {}).items():
            put(os.path.join(self.root, "ssh_down", h), text, 0o644)
        if hang:
            put(os.path.join(self.root, "ssh_hang", hang), "", 0o644)
        for h, path in (hide or {}).items():
            put(os.path.join(self.root, "ssh_hide", h), path, 0o644)
        return self.run_nu("--only", only, extra=dict(self.env, **(extra or {})))

    @staticmethod
    def line(r, who: str) -> str:
        return next((ln for ln in r.stdout.splitlines() if ln.startswith(who + ":")), "<sem linha de " + who + ">")

    def assert_machine_error(self, r, who: str, *named: str) -> None:
        """a máquina virou `error` com bead, cada trecho de `named` (a entrada recusada, com o nome do campo) está na linha dela e o ssh nem foi tentado."""
        ln = self.line(r, who)
        self.assertTrue(ln.startswith(who + ": error"), ln + r.stderr)
        for n in named:
            self.assertIn(n, ln, "o que foi recusado vem nomeado")
        self.assertIn(f"nightly-update:{who}:_machine", self.log("bd.log"))
        self.assertEqual(self.log("ssh.log"), "", "a máquina nem foi tentada")

    # --- 1) «dormindo» só com prova de que o host não respondeu -------------------------------------------------------------------------
    NO_PROOF = (
        ("recusa de conexão (Remote Login desligado)", "ssh: connect to host mbpt port 22: Connection refused\n"),
        ("rede da origem fora", "ssh: connect to host mbpt port 22: Network is unreachable\n"),
        ("conexão derrubada pelo outro lado", "kex_exchange_identification: read: Connection reset by peer\n"),
        ("conexão fechada", "Connection closed by 100.64.0.9 port 22\n"),
        ("porta torta (um ssh_opts que engoliu o host)", "Bad port 'mbpt'\n"),
        ("rc 255 sem texto nenhum", "\n"),
    )
    NO_ANSWER = (
        ("prazo do connect no macOS, onde o orquestrador roda", TIMEOUT),
        ("prazo do connect no Linux", "ssh: connect to host mbpt port 22: Connection timed out\n"),
        ("prazo da troca de chaves", "Connection timed out during banner exchange\n"),
        ("sem rota (host da LAN que não responde ao ARP)", "ssh: connect to host mbpt port 22: No route to host\n"),
        ("keepalive sem resposta", "Timeout, server mbpt not responding.\n"),
    )
    ANSWERED = (
        ("chave recusada", "Permission denied (publickey).\n"),
        ("host key", "Host key verification failed.\n"),
        ("nome que não resolve", "ssh: Could not resolve hostname mbpt: Name or service not known\n"),
    )

    def test_an_ssh_failure_with_no_proof_of_sleep_is_unreachable_with_a_bead_even_on_the_sleeping_mbp(self):
        for what, text in self.NO_PROOF:
            with self.subTest(what):
                r = self.cell("mbp", down={"mbpt": text})
                self.assertIn("mbp: unreachable", r.stdout, r.stdout + r.stderr)
                self.assertIn("nightly-update:mbp:_machine", self.log("bd.log"), "sem prova de sono é bead, não silêncio")
                self.assertIn("1 máquina(s) com problema", self.log("notify.log"))

    def test_the_texts_of_a_host_that_stopped_answering_are_asleep_without_a_bead(self):
        for what, text in self.NO_ANSWER:
            with self.subTest(what):
                r = self.cell("mbp", down={"mbpt": text})
                self.assertIn("mbp: asleep", r.stdout, r.stdout + r.stderr)
                self.assertNotIn("nightly-update:mbp", self.log("bd.log"), "notebook dormindo é esperado")
                self.assertEqual(self.log("notify.log"), "", "e não alarma")

    def test_a_host_that_answered_is_unreachable_even_beside_a_timeout_of_another_address(self):
        for what, text in self.ANSWERED:  # dual-stack: um endereço estoura o prazo e o outro chega e recusa; o host RESPONDEU, então não dorme
            with self.subTest(what):
                r = self.cell("mbp", down={"mbpt": TIMEOUT + text})
                self.assertIn("mbp: unreachable", r.stdout, r.stdout + r.stderr)
                self.assertIn("nightly-update:mbp:_machine", self.log("bd.log"))

    def test_an_ssh_that_hangs_until_the_machine_deadline_is_asleep_on_a_host_that_sleeps(self):
        # o prazo da MÁQUINA (NU_MACHINE_TIMEOUT_S) só vale para o worker: a leitura de presença do MBP tem prazo fixo de 90 s; por isso é o mini16, marcado `sleeps` e sem a porta de presença, que pendura aqui
        r = self.cell("mini16", edit=lambda hs: hs["mini16"].__setitem__("sleeps", True), hang="mini16t", extra={"NU_MACHINE_TIMEOUT_S": "3"})
        self.assertIn("mini16: asleep", r.stdout, r.stdout + r.stderr)
        self.assertNotIn("nightly-update:mini16", self.log("bd.log"))

    # --- 2) path_extra e ssh_opts: nada some calado ----------------------------------------------------------------------------------
    PATH_ENTRIES = (("com espaço", "/opt/my tools/bin"), ("vazia", ""), ("com `;`, que nunca entra num PATH", "/x;y"), ("que não é texto (número)", 5), ("null no meio da lista", None))
    NOT_LISTS = (("path_extra", "/opt/homebrew/bin"), ("path_extra", {"a": "b"}), ("path_extra", True), ("ssh_opts", "-v"), ("ssh_opts", 5))

    def test_a_path_extra_entry_the_job_would_drop_is_a_machine_error_naming_it(self):
        for what, entry in self.PATH_ENTRIES:
            with self.subTest(what):
                r = self.cell("mini16", edit=lambda hs, e=entry: hs["mini16"].__setitem__("path_extra", [self.bin, e]))
                self.assert_machine_error(r, "mini16", f"path_extra: entrada recusada {entry!r}")

    def test_an_ssh_opts_entry_that_is_not_text_is_a_machine_error_naming_it(self):
        for what, opts, entry in (("a porta como número", ["-p", 2222], 2222), ("null depois do -o", ["-o", None], None)):
            with self.subTest(what):
                r = self.cell("mini16", edit=lambda hs, o=opts: hs["mini16"].__setitem__("ssh_opts", o))
                self.assert_machine_error(r, "mini16", f"ssh_opts: entrada recusada {entry!r}")

    def test_a_path_extra_or_ssh_opts_that_is_not_a_list_is_a_machine_error_naming_it(self):
        for key, value in self.NOT_LISTS:
            with self.subTest(f"{key} = {value!r}"):
                r = self.cell("mini16", edit=lambda hs, k=key, v=value: hs["mini16"].__setitem__(k, v))
                self.assert_machine_error(r, "mini16", f"{key} não é uma lista ({value!r})")

    def test_a_good_missing_null_or_empty_path_extra_and_ssh_opts_still_run(self):
        for what, edit in (("listas boas", lambda hs: hs["mini16"].__setitem__("ssh_opts", ["-o", "ServerAliveInterval=15"])),
                           ("sem as chaves", lambda hs: hs["mini16"].pop("path_extra")),
                           ("null", lambda hs: hs["mini16"].update(path_extra=None, ssh_opts=None)),
                           ("listas vazias", lambda hs: hs["mini16"].update(path_extra=[], ssh_opts=[]))):
            with self.subTest(what):
                r = self.cell("mini16", edit=edit)
                self.assertTrue(self.line(r, "mini16").startswith("mini16: ok"), self.line(r, "mini16") + r.stderr)
                self.assertEqual(self.hstatus("mini16", "gh"), "updated")
                self.assertEqual(self.log("bd.log"), "", "sem defeito não há bead")

    # --- 3) host que o ssh leria como opção ------------------------------------------------------------------------------------------
    def test_a_host_that_ssh_would_read_as_an_option_is_never_handed_to_it(self):
        for host in ("-v", "-N", "-", "--"):
            with self.subTest(host):
                r = self.cell("mini16", edit=lambda hs, h=host: hs["mini16"].__setitem__("ssh", h))
                self.assert_machine_error(r, "mini16")

    def test_a_host_with_a_dash_inside_or_a_user_is_still_handed_to_ssh(self):
        for host in ("mini-16t", "athos@mini16t"):
            with self.subTest(host):
                r = self.cell("mini16", edit=lambda hs, h=host: hs["mini16"].__setitem__("ssh", h))
                self.assertTrue(self.line(r, "mini16").startswith("mini16: ok"), self.line(r, "mini16") + r.stderr)
                self.assertIn(host, self.log("ssh.log"))

    # --- 4) o manifest viaja no payload ----------------------------------------------------------------------------------------------
    ONLY_GH = {"brew": [{"name": "gh", "smoke": [["smokebrew", "gh"]]}]}

    def test_the_remote_worker_gets_the_manifest_in_the_payload_not_a_path_it_cannot_open(self):
        manifest = os.path.join(self.T, "manifest.json")  # o NU_MANIFEST do arnês; a «máquina» do mini16 o perde enquanto roda (o orquestrador o leu antes)
        r = self.cell("mini16", hide={"mini16t": manifest}, manifest=self.ONLY_GH)
        self.assertTrue(self.line(r, "mini16").startswith("mini16: ok"), self.line(r, "mini16") + r.stderr)
        self.assertEqual((self.hstatus("mini16", "gh"), self.at("mini16t", "gh")), ("updated", "2.106"))
        for tool in ("git", "jq", "uv", "claude"):  # o manifest do ORQUESTRADOR (só o gh) manda; o padrão do job (git, jq, uv, claude...) não pode voltar pela porta dos fundos
            self.assertEqual(self.hstatus("mini16", tool), "<sem linha>", tool)

    def worker(self, cfg: dict) -> tuple:
        """o worker chamado direto, como o WindowCases faz (1ª linha da entrada = a chave, vazia; 2ª = a configuração): (rc, as linhas @@NU@@ em JSON)."""
        r = self.run_nu("--worker", input_=("\n" + json.dumps(cfg) + "\n").encode())
        return r.returncode, [json.loads(ln[len("@@NU@@ "):]) for ln in r.stdout.splitlines() if ln.startswith("@@NU@@ ")]

    def test_the_worker_uses_the_manifest_of_its_payload_and_refuses_one_that_is_not_a_manifest(self):
        self.brew("gh", "2.100", "2.106")
        cfg = {"host": "x", "now": NIGHT, "min_free_gb": 0.001}
        with self.subTest("manifest bom no payload, caminho que não existe"):  # a chave vence o caminho
            rc, got = self.worker(dict(cfg, manifest=self.ONLY_GH, manifest_path=os.path.join(self.T, "nao-existe.json")))
            self.assertEqual((rc, [x["tool"] for x in got if not x.get("machine")]), (0, ["gh"]), str(got))
        for what, bad in (("null", None), ("lista", []), ("texto", "x"), ("sem a lista brew", {"npm": []}),
                          ("com uma ferramenta de NEVER", {"brew": [{"name": "tmux", "smoke": [["tmux", "-V"]]}]})):
            with self.subTest(what):  # `manifest` que veio e não é um manifest: erro, nunca o padrão (o padrão rodaria ferramentas que o orquestrador não pediu)
                rc, got = self.worker(dict(cfg, manifest=bad))
                self.assertEqual(rc, 1, str(got))
                self.assertEqual([x.get("status") for x in got if x.get("machine")], ["start", "error"], str(got))
                self.assertEqual([x for x in got if not x.get("machine")], [], "nenhuma ferramenta rodou")


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    mod = sys.modules[__name__]
    suite = unittest.defaultTestLoader.loadTestsFromNames(names, mod) if names else unittest.defaultTestLoader.loadTestsFromModule(mod)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
