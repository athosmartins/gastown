#!/usr/bin/env -S python3 -I
"""test_nightly_update_npm.py — fatia 4 de ga-3gh8dx7.1 (bead ga-3gh8dx7.1.3): pacotes npm dos servidores MCP e o browser do Playwright. Hermético, no arnês de test_nightly_update.py: o npm, o pós-passo e o servidor MCP são stubs; nada toca o npm, o node, o chromium ou a rede reais.

Contents
  Casos · Mutantes · Como roda

CASOS  atualiza e roda o pós-passo (noite boa não toca bd nem notify) · servidor que morre depois do update volta atrás e a versão ruim fica retida · servidor calado ou morto por SIGKILL = kept_unknown, nunca volta atrás · classificação da fumaça MCP por prova (só sinal de falha, saída sozinha, erro JSON-RPC, sem ferramenta e não sobe = fail) · pacote em dia: o pós-passo baixa o browser que falta (updated só com a fumaça que falhava passando E o pós-passo rc 0; fumaça que segue falhando = update_failed;
  sem resposta ou pós-passo com erro = kept_unknown; browser presente = current) · --dry-run não instala nem o browser · pós-passo com erro depois do update = kept_unknown, e a volta segue com o pós-passo dela falhando · pacote global (atualiza, volta atrás, nunca instala o ausente; `npm ls` rc 1 com JSON bom) · leitura que falha ou vem torta (npm view, package.json, npm ls, pré-lançamento) = error · `latest` mais velho não rebaixa · manifest npm torto ou em NEVER = rodada cega · linha de pacote npm perdida = error.
MUTANTES  os desta fatia (M99 em diante) moram na lista MUTANTS de test_nightly_update.py como «test_nightly_update_npm/NpmCases.teste».
Como roda: `python3 -I scripts/test_nightly_update_npm.py [Classe.teste ...]` (NU_SCRIPT troca o alvo; o arnês e os stubs de brew, bd e notify são os de test_nightly_update.py).
"""
from __future__ import annotations

import errno
import json
import os
import sys
import unittest
import unittest.mock

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)  # `python3 -I` não põe a pasta do script no caminho de import
from test_nightly_update import Base, load_module, put  # noqa: E402

# npm de mentira: `view` imprime $ST/npm_latest · `ls -g` lista $ST/npm_global/<pacote> (o conteúdo é a versão; npm_ls_rc1 = sai 1 com o JSON bom, como o npm com problema na árvore) · `install` grava node_modules/<pacote>/package.json no cwd (ou o arquivo global, com -g)
NPM = r'''#!/bin/sh
echo "$*" >> "$ST/npm.log"
case "$1" in
  view) [ -e "$ST/npm_view_fail" ] && exit 1; cat "$ST/npm_latest";;
  ls)
    [ -e "$ST/npm_ls_garbage" ] && { echo "isto nao e json"; exit 0; }
    [ -e "$ST/npm_ls_error" ] && { echo '{"error":{"code":"EJSONPARSE"}}'; exit 1; }
    set -- $(ls "$ST/npm_global" 2>/dev/null)
    if [ $# -eq 0 ]; then echo '{}'; else printf '{"dependencies":{'; sep=""; for f in "$@"; do printf '%s"%s":{"version":"%s"}' "$sep" "$f" "$(cat "$ST/npm_global/$f")"; sep=","; done; printf '}}\n'; fi
    [ -e "$ST/npm_ls_rc1" ] && exit 1; exit 0;;
  install)
    [ -e "$ST/npm_fail" ] && { echo "npm boom" >&2; exit 1; }
    g=""; spec=""; for a in "$@"; do case "$a" in -g) g=1;; -*|install) ;; *) spec="$a";; esac; done
    name="${spec%@*}"; ver="${spec##*@}"
    if [ -n "$g" ]; then mkdir -p "$ST/npm_global"; echo "$ver" > "$ST/npm_global/$name"
    else h=$(cd "$HOME" 2>/dev/null && pwd -P); p=$(pwd -P)  # caminho FÍSICO dos dois lados: no mac o TMPDIR passa por /var → /private/var, e comparar o $PWD físico com o $HOME simbólico como texto reprova todo install
      case "$h" in "") echo "npm ERR! HOME do teste ilegível: $HOME" >&2; exit 1;; esac  # HOME ilegível = falha, nunca prefixo vazio (que casaria qualquer caminho)
      case "$p" in "$h"/*) ;; *) echo "npm ERR! install fora do HOME do teste: $p" >&2; exit 1;; esac  # um install no cwd errado (a pasta do pacote não foi usada) falha em vez de sujar o repositório
      mkdir -p "node_modules/$name"; printf '{"name":"%s","version":"%s"}' "$name" "$ver" > "node_modules/$name/package.json"; fi;;
esac
'''
# o pós-passo (playwright install chromium): cria o «browser» $ST/browser_ok · post_fail = sai com erro · post_touch_then_fail = cria o browser E sai com erro
POST = r'''#!/bin/sh
echo post >> "$ST/post.log"
[ -e "$ST/post_touch_then_fail" ] && touch "$ST/browser_ok"
[ -e "$ST/post_fail" ] && { echo "post boom" >&2; exit 1; }
touch "$ST/browser_ok"
'''
# servidor MCP de mentira; o modo vem do argv (teste direto) ou de $ST/mcp_<versão instalada> (die · segv · kill · hang · noise · notools · rpcerr; sem o arquivo, responde bem)
MCP = r'''import json, os, signal, sys, time
def rd(n, d=""):
    try: return open(os.path.join(os.environ.get("ST", ""), n)).read().strip()
    except OSError: return d
ver = ""
try: ver = json.load(open("node_modules/@pw/mcp/package.json"))["version"]
except (OSError, ValueError, KeyError): pass
if os.environ.get("ST"): open(os.path.join(os.environ["ST"], "mcp_pid"), "w").write(str(os.getpid()))  # o teste confere que o servidor calado NÃO fica vivo
mode = sys.argv[1] if len(sys.argv) > 1 else rd("mcp_" + ver, "ok")
if mode == "die": print("boom: modulo ausente", file=sys.stderr); sys.exit(3)
if mode in ("segv", "kill"): os.kill(os.getpid(), signal.SIGSEGV if mode == "segv" else signal.SIGKILL)
if mode == "noise": print("log: iniciando", flush=True)
for line in sys.stdin:
    m = json.loads(line)
    if mode == "hang": time.sleep(60)
    if m.get("method") == "initialize": out = {"result": {"protocolVersion": "2024-11-05", "capabilities": {}, "serverInfo": {"name": "stub", "version": ver}}}
    elif m.get("method") == "tools/list": out = {"error": {"code": -32601, "message": "boom"}} if mode == "rpcerr" else {"result": {"tools": [] if mode == "notools" else [{"name": "t1"}, {"name": "t2"}]}}
    else: continue
    print(json.dumps(dict(out, jsonrpc="2.0", id=m["id"])), flush=True)
'''


class NpmCases(Base):
    def setUp(self):
        super().setUp()
        put(os.path.join(self.bin, "npm"), NPM)
        put(os.path.join(self.bin, "postcmd"), POST)
        put(os.path.join(self.bin, "mcpstub.py"), MCP, 0o644)
        self.manifest["npm"] = [self.item()]
        self.write()

    def item(self, **kw) -> dict:
        return dict({"name": "@pw/mcp", "dir": "~/pw", "mcp": [sys.executable, os.path.join(self.bin, "mcpstub.py")], "post": [["postcmd"]], "smoke": []}, **kw)

    def write(self) -> None:
        put(os.path.join(self.T, "manifest.json"), json.dumps(self.manifest), 0o644)

    def pkg_json(self) -> str:
        return os.path.join(self.st(), "h", "pw", "node_modules", "@pw", "mcp", "package.json")

    def pkg(self, ver: str, latest: str = "") -> None:
        """o @pw/mcp instalado em ~/pw na versão `ver` e o `latest` do registro."""
        put(self.pkg_json(), json.dumps({"name": "@pw/mcp", "version": ver}), 0o644)
        if latest:
            self.flag("npm_latest", latest)

    def installed(self) -> str:
        with open(self.pkg_json()) as f:
            return json.load(f)["version"]

    def browser_item(self) -> None:
        """em dia (0.0.86) e a fumaça exige o browser que o pós-passo baixa."""
        self.pkg("0.0.86", "0.0.86")
        self.manifest["npm"] = [self.item(smoke=[["sh", "-c", 'test -e "$ST/browser_ok"']])]
        self.write()

    def test_updated_runs_the_post_step_and_a_good_night_is_quiet(self):
        self.pkg("0.0.86", "0.0.87")
        r = self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed()), ("updated", "0.0.87"), r.stdout + r.stderr)
        self.assertIn("post", self.read("post.log"))
        self.assertEqual((self.log("bd.log"), self.log("notify.log"), self.state()["holds"]), ("", "", {}))

    def test_a_server_that_dies_after_the_update_rolls_back_and_the_bad_version_is_held(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("mcp_0.0.87", "die")
        self.run_nu()
        row = self.rows()["@pw/mcp"]
        self.assertEqual((row["status"], self.installed(), self.state()["holds"]), ("rolled_back", "0.0.86", {"mini64:@pw/mcp": "0.0.87"}))
        self.assertIn("morreu sem responder", row["detail"])
        self.assertIn("nightly-update:mini64:@pw/mcp", self.log("bd.log"))
        n = self.read("npm.log").count("install")
        self.run_nu()  # a mesma candidata na noite seguinte
        self.assertEqual((self.status("@pw/mcp"), self.read("npm.log").count("install")), ("held", n), "versão retida NÃO é reinstalada")

    def test_a_silent_or_killed_server_after_the_update_is_unknown_not_a_rollback(self):
        for mode in ("hang", "kill"):
            self.pkg("0.0.86", "0.0.87")
            self.flag("mcp_0.0.87", mode)
            self.run_nu(extra={"NU_SMOKE_TIMEOUT_S": "2"})
            self.assertEqual((self.status("@pw/mcp"), self.installed(), self.log("bd.log"), self.state()["holds"]), ("kept_unknown", "0.0.87", "", {}), mode)
            with self.assertRaises(ProcessLookupError, msg=f"{mode}: o servidor foi morto e recolhido ao fim da fumaça"):
                os.kill(int(self.read("mcp_pid")), 0)

    def test_a_new_server_break_behind_an_old_smoke_failure_is_rolled_back(self):
        self.manifest["npm"] = [self.item(smoke=[["sh", "-c", "exit 1"]])]  # um defeito velho: este passo já falhava antes do update
        self.write()
        self.pkg("0.0.86", "0.0.87")
        self.flag("mcp_0.0.87", "die")
        self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed()), ("rolled_back", "0.0.86"), "a fumaça se compara por NOME de passo: o servidor é uma quebra NOVA, não «já falhava antes»")

    def test_mcp_smoke_is_fail_only_with_proof_about_the_server(self):
        ns = load_module()
        self.pkg("0.0.86")
        stub, cwd = os.path.join(self.bin, "mcpstub.py"), os.path.join(self.st(), "h", "pw")
        for mode, want in (("ok", "ok"), ("noise", "ok"), ("notools", "fail"), ("rpcerr", "fail"), ("die", "fail"), ("segv", "fail"), ("kill", "unknown"), ("hang", "unknown")):
            st, why = ns["mcp_tools"]([sys.executable, stub, mode], cwd=cwd, timeout=2)
            self.assertEqual(st, want, f"{mode}: {why}")
        self.assertIn("boom: modulo ausente", ns["mcp_tools"]([sys.executable, stub, "die"], cwd=cwd, timeout=2)[1], "o stderr do servidor diz por que ele morreu")
        self.assertIn("respondeu erro ao tools/list", ns["mcp_tools"]([sys.executable, stub, "rpcerr"], cwd=cwd, timeout=2)[1])
        for eno, want in ((errno.ENOENT, "fail"), (errno.EACCES, "fail"), (errno.ENOEXEC, "fail"), (errno.EAGAIN, "unknown"), (errno.ENOMEM, "unknown")):
            with unittest.mock.patch.object(ns["subprocess"], "Popen", side_effect=OSError(eno, "x")):
                self.assertEqual(ns["mcp_tools"](["x"])[0], want, f"spawn com errno {eno}: só o que prova o binário é fail")

    def test_a_current_package_with_a_missing_browser_gets_it_installed(self):
        self.browser_item()
        r = self.run_nu()
        row = self.rows()["@pw/mcp"]
        self.assertEqual((row["status"], row["smoke_before"], row["smoke_after"]), ("updated", "fail", "ok"), r.stdout + r.stderr)
        self.assertNotIn("install", self.read("npm.log"), "o pacote já era o mais novo: só o pós-passo roda")

    def test_a_current_package_whose_browser_cannot_be_installed_is_update_failed(self):
        self.browser_item()
        self.flag("post_fail")
        self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "update_failed")
        self.assertIn("--priority 1", self.log("bd.log"))

    def test_a_current_package_with_the_browser_present_stays_current_even_if_the_post_step_fails(self):
        self.browser_item()
        self.flag("browser_ok")
        self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.log("bd.log"), self.log("notify.log")), ("current", "", ""))
        self.flag("post_fail")
        self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.log("bd.log")), ("current", ""))
        self.assertIn("pós-passo falhou", self.rows()["@pw/mcp"]["detail"])

    def test_a_failing_smoke_that_now_passes_with_a_post_step_that_failed_is_kept_unknown_not_updated(self):
        self.browser_item()
        self.flag("post_touch_then_fail")  # o pós-passo cria o browser e sai com erro: a fumaça passa, mas a instalação não tem prova inteira
        self.flag("post_fail")
        self.run_nu()
        self.assertEqual(self.status("@pw/mcp"), "kept_unknown")

    def test_a_current_package_whose_server_does_not_answer_is_kept_unknown(self):
        self.pkg("0.0.86", "0.0.86")
        self.flag("mcp_0.0.86", "hang")
        self.run_nu(extra={"NU_SMOKE_TIMEOUT_S": "2"})
        self.assertEqual((self.status("@pw/mcp"), self.log("bd.log")), ("kept_unknown", ""))

    def test_dry_run_installs_nothing_not_even_the_browser(self):
        self.browser_item()
        r = self.run_nu("--dry-run")
        self.assertEqual(self.read("post.log"), "", r.stdout + r.stderr)
        self.pkg("0.0.86", "0.0.87")
        r = self.run_nu("--dry-run")
        self.assertIn("would_update", r.stdout)
        self.assertEqual((self.read("post.log"), "install" in self.read("npm.log"), self.installed()), ("", False, "0.0.86"))

    def test_a_post_step_that_fails_after_the_update_is_a_command_error_never_updated(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("post_fail")
        self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed()), ("kept_unknown", "0.0.87"), "comando com erro, versão mudou e fumaça passa: sem prova de instalação inteira")

    def test_the_rollback_goes_on_when_its_own_post_step_fails(self):
        self.pkg("0.0.86", "0.0.87")
        self.flag("mcp_0.0.87", "die")
        self.flag("post_fail")
        self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed()), ("rolled_back", "0.0.86"))

    def test_a_global_package_is_updated_rolled_back_and_never_installed_when_absent(self):
        self.manifest["npm"] = [{"name": "gd", "global": True, "smoke": [["sh", "-c", '! grep -qxF "$(cat "$ST/npm_global/gd")" "$ST/npm_bad" 2>/dev/null']]}]
        self.write()
        self.flag("npm_latest", "1.1.0")
        self.run_nu()
        self.assertEqual((self.status("gd"), "install" in self.read("npm.log")), ("absent", False), "o job nunca instala o que não está lá")
        put(os.path.join(self.st(), "npm_global", "gd"), "1.0.0\n", 0o644)
        self.flag("npm_ls_rc1")  # `npm ls` sai 1 com problema na árvore e imprime o JSON bom: só a saída conta
        self.flag("npm_bad", "1.1.0")
        self.run_nu()
        self.assertEqual((self.status("gd"), self.read("npm_global/gd")), ("rolled_back", "1.0.0"))
        self.assertIn("install -g gd@1.1.0", self.read("npm.log"))
        self.flag("npm_latest", "1.2.0")
        self.run_nu()
        self.assertEqual((self.status("gd"), self.read("npm_global/gd")), ("updated", "1.2.0"))

    def test_unreadable_reads_are_error_never_current_or_absent(self):
        def error(tool: str, why: str) -> None:  # `error` por leitura ilegível, não por exceção do job («defeito do job» também é error)
            self.run_nu()
            row = self.rows()[tool]
            self.assertEqual(row["status"], "error", why)
            self.assertIn("ilegível", row["detail"], why)
        self.pkg("0.0.86", "0.0.87")
        self.flag("npm_view_fail")
        error("@pw/mcp", "npm view que falha não é «já é a mais nova»")
        os.unlink(os.path.join(self.st(), "npm_view_fail"))
        for latest in ("isto nao e versao", "0.0.87\nsegunda linha", "0.0.88-beta.1"):
            self.flag("npm_latest", latest)
            error("@pw/mcp", latest)
        self.pkg("1.0.0-beta.1", "0.0.87")  # pré-lançamento instalado: não vira «1.0.0»
        error("@pw/mcp", "versão instalada de pré-lançamento")
        put(self.pkg_json(), "{ torto", 0o644)
        error("@pw/mcp", "package.json que existe e não se lê não é «ausente»")
        loop = os.path.join(self.st(), "h", "loop")
        os.symlink(loop, loop)  # a pasta do pacote é um laço de symlink: o stat falha com ELOOP (à prova de root), não com «não existe»
        self.manifest["npm"] = [self.item(dir="~/loop")]
        self.write()
        error("@pw/mcp", "pasta que não dá para ler não é «ausente»")
        self.manifest["npm"] = [{"name": "gd", "global": True, "smoke": [["true"]]}]
        self.write()
        self.flag("npm_ls_garbage")
        error("gd", "npm ls sem JSON não é «ausente»")
        os.unlink(os.path.join(self.st(), "npm_ls_garbage"))
        self.flag("npm_ls_error")
        error("gd", "npm ls que falha com o JSON de erro do npm não é «nenhum pacote global»")
        self.assertNotIn("install", self.read("npm.log"), "nenhuma leitura ilegível leva a instalar")

    def test_a_latest_that_is_not_newer_never_downgrades(self):
        self.pkg("0.0.90", "0.0.87")  # o `latest` do registro recuou, ou o pacote foi instalado à mão adiante
        self.run_nu()
        self.assertEqual((self.status("@pw/mcp"), self.installed(), "install" in self.read("npm.log")), ("current", "0.0.90", False))

    def test_malformed_npm_items_are_blind_not_a_worker_crash(self):
        ns = load_module()
        self.assertEqual([(i["name"], bool(i.get("dir"))) for i in ns["load_manifest"]("")["npm"]], [("@playwright/mcp", True), ("@isaacphi/mcp-gdrive", False)])
        ok = self.item()
        bad = [{"npm": "x"}, {"npm": 5}, {"npm": {"name": "x"}}, {"npm": ["@pw/mcp"]}, {"npm": [dict(ok, name="")]}, {"npm": [dict(ok, name="-g")]}, {"npm": [dict(ok, name="UPPER")]}, {"npm": [dict(ok, dir=5)]}, {"npm": [dict(ok, **{"global": True})]},
               {"npm": [{k: v for k, v in ok.items() if k != "dir"}]}, {"npm": [{k: v for k, v in ok.items() if k != "smoke"}]}, {"npm": [dict(ok, smoke="x")]}, {"npm": [dict(ok, post="npx")]}, {"npm": [dict(ok, post=[["a", 1]])]}, {"npm": [dict(ok, mcp="node")]}]
        bad += [{"npm": [dict(ok, name=n)]} for n in ("beads", "tmux", "@gastown/x")]
        for extra in bad:
            put(os.path.join(self.T, "manifest.json"), json.dumps(dict(self.manifest, **extra)), 0o644)
            r = self.run_nu()
            self.assertEqual(r.returncode, 1, extra)
            self.assertIn("RODADA CEGA", r.stderr, extra)
            self.assertIn("recusado", r.stderr, f"{extra}: recusado pelo manifest, não «defeito do job» (que também é rodada cega)")
            self.assertEqual(self.read("npm.log"), "", f"{extra}: o npm nem foi chamado")

    def test_a_lost_npm_row_is_an_error_not_a_silent_ok(self):
        ns = load_module()
        start, end = json.dumps({"machine": True, "status": "start"}), json.dumps({"machine": True, "status": "end"})
        npm = json.dumps({"tool": "@pw/mcp", "kind": "npm", "status": "updated", "before": "0.0.86", "after": "0.0.87"})

        def feed(*lines: str) -> tuple:
            text = "".join(ns["MARK"] + ln + "\n" for ln in lines)
            ns["sh"] = lambda argv, **kw: ns["R"](0, text, "", "")
            res = ns["run_machine"]("mini64", {"manifest_path": os.path.join(self.T, "manifest.json")})
            return next((x["kind"], x["status"]) for x in res["rows"] if x["tool"] == "@pw/mcp")
        self.assertEqual(feed(start, npm[:20], end), ("npm", "error"), "a linha do pacote chegou cortada")
        self.assertEqual(feed(start, npm, end), ("npm", "updated"), "controle: nada se perdeu")


if __name__ == "__main__":
    names = [a for a in sys.argv[1:] if not a.startswith("-")]  # nomes de teste (Classe.metodo): só esses
    sys.argv = [sys.argv[0]]
    mod = sys.modules[__name__]
    suite = unittest.defaultTestLoader.loadTestsFromNames(names, mod) if names else unittest.defaultTestLoader.loadTestsFromModule(mod)
    sys.exit(0 if unittest.TextTestRunner(verbosity=1, stream=sys.stderr).run(suite).wasSuccessful() else 1)
