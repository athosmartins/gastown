#!/usr/bin/env -S python3 -I
"""test_nightly_update_npm_raro.py — os 2 achados RARO que o gate abriu em ga-3gh8dx7.1.3 (bead ga-ynnscvo): 1) a fumaça do servidor MCP tomava por resposta uma mensagem do PRÓPRIO servidor com o id esperado (um pedido dele, ping ou roots/list); 2) a fumaça do browser lia o prazo de abrir do Playwright como defeito (fail). Cada achado REPROVA no código de antes do conserto (trava de teste: este arquivo não muda; casos novos vão em OUTRO arquivo).

Contents
  Casos · Como roda

CASOS  1) só é resposta a mensagem com o id esperado, sem `method` e com `result` ou `error`: o pedido do servidor (ping, roots/list), o «id sozinho» e o híbrido (`method` + `result`) são pulados e a resposta de verdade, que vem depois, ainda vale (ok); sem ela o fim é «calado» (unknown, nunca fail sem prova); o erro do `initialize` atrás de um pedido de id 1 é lido (fail); o erro de verdade e a lista vazia de verdade seguem fail; e o servidor que pede antes de responder não faz a atualização voltar atrás.
  2) o `SMOKE_CHROMIUM` do manifest, rodado no node de verdade contra um playwright-core de mentira: abre e fecha (ok) · «Executable doesn't exist» (fail) · o prazo de abrir do próprio Playwright, o erro de nome TimeoutError (unknown) · o lançamento que não responde até o prazo do passo (unknown). Na atualização, o prazo estourado deixa a versão nova (kept_unknown, sem volta atrás, sem retenção e sem bead) e o executável ausente volta atrás; no pacote já em dia o prazo estourado é kept_unknown, não update_failed com bead P1.
Como roda: `python3 -I scripts/test_nightly_update_npm_raro.py [Classe.teste ...]` (NU_SCRIPT troca o alvo; o arnês é o de test_nightly_update.py e os dublês de npm e de pós-passo são os de test_nightly_update_npm.py). Os casos do browser usam o node de verdade SÓ para rodar o snippet contra o playwright-core de mentira (nada de rede, npm ou chromium); sem node na máquina eles são pulados, com o motivo dito.
"""
from __future__ import annotations

import json
import os
import shlex
import shutil
import sys
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no caminho de import
from test_nightly_update import Base, load_module, put  # noqa: E402
from test_nightly_update_npm import NPM, POST  # noqa: E402  (só os dublês de texto: importar a classe de casos a faria rodar de novo aqui)

# servidor MCP de mentira; o modo vem do argv (teste direto) ou de $ST/mcp_<versão instalada> (atualização). As mensagens que levam o id da resposta e NÃO são ela: ping/roots = PEDIDO do servidor · idonly = só o `id` · hybrid = `method` e `result` juntos · pingonly = o pedido e nunca a resposta · initping = um pedido de id 1 e depois o ERRO do initialize. rpcerr (erro de verdade) e notools (lista vazia de verdade) são as respostas que provam defeito.
MCP = r'''import json, os, sys
def rd(n, d=""):
    try: return open(os.path.join(os.environ.get("ST", ""), n)).read().strip()
    except OSError: return d
ver = ""
try: ver = json.load(open("node_modules/@pw/mcp/package.json"))["version"]
except (OSError, ValueError, KeyError): pass
mode = sys.argv[1] if len(sys.argv) > 1 else rd("mcp_" + ver, "ok")
def out(o): print(json.dumps(dict(o, jsonrpc="2.0")), flush=True)
BEFORE = {"ping": {"method": "ping"}, "pingonly": {"method": "ping"}, "roots": {"method": "roots/list", "params": {}}, "idonly": {}, "hybrid": {"method": "x", "result": {"tools": []}}}
for line in sys.stdin:
    m = json.loads(line)
    if m.get("method") == "initialize":
        if mode == "initping":
            out({"id": 1, "method": "ping"})
            out({"id": 1, "error": {"code": -32603, "message": "boom"}})
            continue
        out({"id": 1, "result": {"protocolVersion": "2024-11-05", "capabilities": {}, "serverInfo": {"name": "stub", "version": ver}}})
    elif m.get("method") == "tools/list":
        if mode in BEFORE: out(dict(BEFORE[mode], id=2))
        if mode == "pingonly": continue
        out({"id": 2, "error": {"code": -32601, "message": "boom"}} if mode == "rpcerr" else {"id": 2, "result": {"tools": [] if mode == "notools" else [{"name": "t1"}, {"name": "t2"}]}})
'''
# playwright-core de mentira (só `chromium.launch`, que é o que o snippet usa): o modo vem de $ST/launch_<versão do @pw/mcp instalada> ou de $ST/launch. timeout = o erro de prazo do Playwright (Error de nome TimeoutError) · missing = executável ausente (Error comum) · hang = não responde (um timer vivo: sem handle o node sai 0 calado) · sem arquivo, abre e fecha
PLAYWRIGHT = r'''const fs = require('fs'), path = require('path');
const rd = (n, d) => { try { return fs.readFileSync(path.join(process.env.ST, n), 'utf8').trim(); } catch (e) { return d; } };
let ver = ''; try { ver = JSON.parse(fs.readFileSync('node_modules/@pw/mcp/package.json', 'utf8')).version; } catch (e) {}
const mode = rd('launch_' + ver, rd('launch', 'ok'));
const err = (name, msg) => Object.assign(new Error(msg), { name });
exports.chromium = { launch: async () => {
  if (mode === 'timeout') throw err('TimeoutError', 'browserType.launch: Timeout 30000ms exceeded.');
  if (mode === 'missing') throw err('Error', "browserType.launch: Executable doesn't exist at /x/chrome");
  if (mode === 'hang') await new Promise(r => setTimeout(r, 600000));
  return { close: async () => {} };
} };
'''


def find_node() -> str:
    """o node de verdade, no PATH de quem roda o teste ou onde o brew e o instalador o põem; vazio = não achei."""
    for c in [shutil.which("node")] + [os.path.join(d, "node") for d in ("/opt/homebrew/bin", "/usr/local/bin", os.path.expanduser("~/.local/bin"))]:
        if c and os.access(c, os.X_OK):
            return c
    return ""


class NpmRaroCases(Base):
    def setUp(self):
        super().setUp()
        put(os.path.join(self.bin, "npm"), NPM)
        put(os.path.join(self.bin, "postcmd"), POST)
        put(os.path.join(self.bin, "mcpstub.py"), MCP, 0o644)
        put(os.path.join(self.st(), "h", "pw", "node_modules", "playwright-core", "index.js"), PLAYWRIGHT, 0o644)
        self.node = find_node()
        if self.node:  # o PATH do job é só <bin do teste>:/usr/bin:/bin: o `node` do manifest tem de estar no <bin do teste>
            put(os.path.join(self.bin, "node"), "#!/bin/sh\nexec %s \"$@\"\n" % shlex.quote(self.node))
        self.manifest["npm"] = [self.item()]
        self.write()

    def need_node(self) -> None:
        if not self.node:
            self.skipTest("node ausente neste PATH e em /opt/homebrew/bin, /usr/local/bin e ~/.local/bin: o snippet do browser não roda")

    def item(self, **kw) -> dict:
        return dict({"name": "@pw/mcp", "dir": "~/pw", "mcp": [sys.executable, os.path.join(self.bin, "mcpstub.py")], "post": [["postcmd"]], "smoke": []}, **kw)

    def write(self) -> None:
        put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)

    def pkg(self, ver: str, latest: str = "") -> None:
        """o @pw/mcp instalado em ~/pw na versão `ver` e o `latest` do registro."""
        put(os.path.join(self.st(), "h", "pw", "node_modules", "@pw", "mcp", "package.json"), json.dumps({"name": "@pw/mcp", "version": ver}), 0o644)
        if latest:
            self.flag("npm_latest", latest)

    def installed(self) -> str:
        with open(os.path.join(self.st(), "h", "pw", "node_modules", "@pw", "mcp", "package.json")) as f:
            return json.load(f)["version"]

    def browser_smoke(self) -> list:
        """o passo de fumaça do browser do manifest de verdade (`@playwright/mcp` do DEFAULT_MANIFEST): o texto que o job roda, não uma cópia."""
        step = next(i for i in load_module()["DEFAULT_MANIFEST"]["npm"] if i["name"] == "@playwright/mcp")["smoke"][0]
        self.assertEqual(step[:2], ["node", "-e"], "o passo do browser é `node -e <snippet>`")
        return step

    def use_browser_smoke(self) -> None:
        self.manifest["npm"] = [self.item(smoke=[self.browser_smoke()])]
        self.write()

    # ---- 1) a mensagem do servidor que leva o id esperado mas não é a resposta
    def test_the_answers_that_prove_a_defect_are_still_read_as_fail(self):
        ns = load_module()
        stub, cwd = os.path.join(self.bin, "mcpstub.py"), os.path.join(self.st(), "h", "pw")
        for mode, want, why in (("ok", "ok", "2 ferramenta(s)"), ("rpcerr", "fail", "respondeu erro ao tools/list"), ("notools", "fail", "sem nenhuma ferramenta")):
            with self.subTest(mode=mode):
                st, detail = ns["mcp_tools"]([sys.executable, stub, mode], cwd=cwd, timeout=8)
                self.assertEqual((st, why in detail), (want, True), f"{mode}: {detail}")

    def test_a_message_from_the_server_with_the_awaited_id_is_never_the_answer(self):
        ns = load_module()
        stub, cwd = os.path.join(self.bin, "mcpstub.py"), os.path.join(self.st(), "h", "pw")
        for mode, want, why, wait in (("ping", "ok", "2 ferramenta(s)", 8), ("roots", "ok", "2 ferramenta(s)", 8), ("idonly", "ok", "2 ferramenta(s)", 8), ("hybrid", "ok", "2 ferramenta(s)", 8),
                                      ("pingonly", "unknown", "calado", 2), ("initping", "fail", "respondeu erro ao initialize", 8)):  # `wait` = o prazo da fumaça: folgado onde a resposta vem na hora (o mini carregado), curto só onde o caso ESPERA o prazo inteiro
            with self.subTest(mode=mode):
                st, detail = ns["mcp_tools"]([sys.executable, stub, mode], cwd=cwd, timeout=wait)
                self.assertEqual((st, why in detail), (want, True), f"{mode}: {detail}")

    def test_a_server_that_asks_before_it_answers_does_not_roll_the_update_back(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("mcp_0.0.87", "ping")
        r = self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed(), self.log("bd.log"), self.state()["holds"]), ("updated", "0.0.87", "", {}), r.stdout + r.stderr)

    # ---- 2) o prazo de abrir o browser é o Playwright dizendo que está lento, não defeito da versão
    def test_the_browser_smoke_tells_a_launch_timeout_from_a_browser_that_cannot_open(self):
        self.need_node()
        ns, step = load_module(), self.browser_smoke()
        for mode, want, why, wait in (("ok", "ok", "", 15), ("missing", "fail", "Executable doesn't exist", 15), ("timeout", "unknown", "Timeout 30000ms", 15), ("hang", "unknown", "sem resposta em 2s", 2)):  # `wait` = o prazo do passo: folgado onde o node responde na hora, 2 s só no que não responde
            with self.subTest(mode=mode):
                self.flag("launch", mode)
                st, detail = ns["run_step"]([self.node] + step[1:], cwd=os.path.join(self.st(), "h", "pw"), env=dict(os.environ, ST=self.st()), timeout=wait)
                self.assertEqual((st, why in detail), (want, True), f"{mode}: {detail}")

    def test_a_launch_that_works_keeps_the_update(self):
        self.need_node()
        self.use_browser_smoke()
        self.pkg("0.0.86", "0.0.87")
        r = self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed(), self.log("bd.log")), ("updated", "0.0.87", ""), r.stdout + r.stderr)

    def test_a_launch_timeout_after_the_update_keeps_the_new_version_without_a_rollback_or_a_bead(self):
        self.need_node()
        self.use_browser_smoke()
        self.pkg("0.0.86", "0.0.87")
        self.flag("launch_0.0.87", "timeout")
        r = self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed(), self.log("bd.log"), self.state()["holds"]), ("kept_unknown", "0.0.87", "", {}), r.stdout + r.stderr)

    def test_a_browser_that_cannot_open_after_the_update_is_still_rolled_back(self):
        self.need_node()
        self.use_browser_smoke()
        self.pkg("0.0.86", "0.0.87")
        self.flag("launch_0.0.87", "missing")
        r = self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed(), self.state()["holds"]), ("rolled_back", "0.0.86", {"mini64:@pw/mcp": "0.0.87"}), r.stdout + r.stderr)
        self.assertIn("nightly-update:mini64:@pw/mcp", self.log("bd.log"))

    def test_a_launch_timeout_on_a_current_package_is_kept_unknown_not_update_failed(self):
        self.need_node()
        self.use_browser_smoke()
        self.pkg("0.0.86", "0.0.86")
        self.flag("launch_0.0.86", "timeout")
        r = self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.log("bd.log")), ("kept_unknown", ""), r.stdout + r.stderr)


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    mod = sys.modules[__name__]
    suite = unittest.defaultTestLoader.loadTestsFromNames(names, mod) if names else unittest.defaultTestLoader.loadTestsFromModule(mod)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
