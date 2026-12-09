#!/usr/bin/env -S python3 -I
"""nightly-update.py — atualização noturna (00-06h) das 3 máquinas, com teste de fumaça e volta atrás (ga-3gh8dx7.1, épico ga-3gh8dx7). Python 3.9+, só biblioteca padrão.

Contents
  Por quê · O que atualiza · Como decide · Estados · Alarme · Segurança · Env · Códigos

POR QUÊ  08/12: o MBP passou o dia parado com o Claude Code 2.1.143 (o mini estava no 2.1.339) e login expirado. Este job mantém o Claude Code NA MESMA VERSÃO, a mais nova, nas 3 máquinas (mini64 = esta, mini16 e MBP por ssh), e põe em dia
  o que é seguro: brew (gh, git, python, bitwarden-cli, cloudflared, tailscale, jq, uv), pacotes MCP (playwright-mcp, mcp-gdrive) e os browsers do Playwright. Roda por um plist (com.gascity.nightly-update, 01:30), nunca no horário de trabalho.
O QUE ATUALIZA  a lista é o MANIFEST deste arquivo (ou NU_MANIFEST, um json). FORA, de propósito, e o job RECUSA o manifest que os traga (NEVER): beads/bd, dolt, gascity/gc, gastown (camada 2: o vigia semanal abre bead, a troca é decisão) e tmux
  (só com a cidade drenada: fica de fora até haver drenagem). Ferramenta não instalada na máquina é `absent`, não erro.
COMO DECIDE  por ferramenta, no worker que roda NA máquina: versão antes → (candidata mais nova; igual = `current`; já reprovada nesta versão = `held`) → fumaça ANTES → atualiza → versão depois → fumaça DEPOIS. Fumaça: o comando mais simples que prova
  que a ferramenta serve (gh auth status, bw status, python importando ssl/sqlite3, jq rodando; claude: UMA chamada real `claude -p` haiku com a chave da conta `current` do pool; servidor MCP: initialize + tools/list com pelo menos 1 ferramenta;
  Playwright: chromium headless abre e fecha). Cada passo dá ok / fail / unknown (OSError e rc≠0 = fail; estouro de prazo = unknown, menos no MCP, que é local: sem resposta = fail). VOLTA ATRÁS só quando a fumaça DEPOIS falha e a de ANTES não tinha
  falhado: se já falhava antes, o defeito não é da atualização (`broken_before`, fica como está e aparece no resumo). A volta é VERIFICADA (versão == a de antes E fumaça de novo); não bateu = `rollback_failed`, o estado mais grave.
  claude: religa o symlink para versions/<antes> (ou `claude install <antes>`); brew: `brew unlink` + o keg novo vai para <Cellar>/.nu-quarantine + `brew link --overwrite` (o `brew link` liga o keg MAIS NOVO, por isso o novo sai do caminho;
  HOMEBREW_NO_INSTALL_CLEANUP=1 mantém o antigo); npm: `npm install <pacote>@<antes>`. A versão reprovada vai para `holds` (state.json): a noite seguinte NÃO a reinstala (`held`) até sair uma versão diferente. claude não tem como saber a
  candidata antes de instalar, então tenta de novo toda noite (cada tentativa é um teste grátis de um release que pode ter sido corrigido).
  Pacote com pós-passo (@playwright/mcp: `playwright install chromium`) que JÁ está na versão mais nova também roda o pós-passo: o browser que falta é o defeito real de 09/12 (o mini tinha o MCP novo sem o chromium que ele pede), e a fumaça de antes falhando + a de depois passando vira `updated`.
ESTADOS (por ferramenta)  updated · current · held · absent · pinned · would_update (--dry-run) · kept_unknown (atualizou, a fumaça DEPOIS não deu para julgar: fica, e aparece com «?») · broken_before · update_failed (o comando de atualizar falhou e a
  ferramenta segue boa) · rolled_back · rollback_failed · deadline (passou das 04:30: não começa item novo, o rebuild do engine é 04:45) · error (defeito do job nesse item: nunca vira ok). Por máquina: ok · asleep (MBP dormindo: esperado, sem bead) ·
  unreachable · skipped_presence (Athos no MBP, ou presença ilegível: só EVIDÊNCIA POSITIVA de «livre» deixa atualizar) · skipped_disk (< NU_MIN_FREE_GB livres) · outside_window · incomplete (o worker morreu no meio: sem a linha final) · error.
  Três estados em toda leitura: não consegui saber nunca vira «ok» nem «falhou» sem dizer qual.
ALARME  rolled_back/update_failed → bead P1; rollback_failed e máquina que não deu para atualizar (unreachable, incomplete, error) → bead P0/P1, 1 por (máquina, ferramenta) pelo rótulo nightly-update:<host>:<ferramenta> (se já há uma aberta, comenta; a bead
  NÃO fecha sozinha: quem a fecha é gente); notify (P3; P4 se rollback_failed). bd que falha: a bead fica em `pending_beads` do state e a rodada seguinte repete. Rodada cega (config ilegível, manifest recusado, defeito do job) = notify + rc 1.
  Todo dia: .gc/logs/nightly-update.jsonl (uma linha por ferramenta e uma de resumo) e .gc/nightly-update/morning-line.txt (a linha do resumo da manhã). `--report` mostra as últimas noites e a sequência de noites boas (meta: 3 seguidas, as 3
  máquinas na mesma versão do Claude Code e zero ferramenta quebrada).
SEGURANÇA  a chave do pool vai pela ENTRADA PADRÃO (linha 1) do worker, nunca por argv, arquivo, log, bead ou notify; todo texto gravado passa por KEY_RE. O worker é enviado ao host como `python3 -I -c <fonte>`: nada fica gravado lá além do que a própria
  atualização muda. Fora de 00:00-06:00 do relógio DA MÁQUINA o worker se recusa (só o --force-window do operador passa). --dry-run não instala nada, não grava log, estado nem resumo e não cria bead/notify; mexe só no índice do `brew update` (nas máquinas) e no arquivo de lock (no mini).
Env: GC_CITY_PATH · GC_SSH_CONFIG · NU_OUT (estado) · NU_MANIFEST · NU_MACHINES (mini64,mini16,mbp) · NU_MIN_FREE_GB (10) · NU_LAST_START (04:30) · NU_MACHINE_TIMEOUT_S (5400) · de teste: NU_NOW ("AAAA-MM-DD HH:MM") · NU_SSH · NU_BD · NU_NOTIFY · NU_PRESENCE_SH · NU_KEY_CMD.
CÓDIGOS  0 rodou (ferramenta que voltou atrás NÃO muda o código: o alarme é a bead e o notify) · 1 rodada cega · 2 uso.
"""
from __future__ import annotations

import argparse
import datetime
import fcntl
import importlib.machinery
import importlib.util
import json
import os
import re
import select
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

SELF = os.path.realpath(__file__) if "__file__" in globals() else ""  # o worker enviado por `-c` não tem arquivo
HERE = os.path.dirname(SELF)
CITY = os.environ.get("GC_CITY_PATH") or (os.path.dirname(HERE) if HERE else os.getcwd())
OUT = os.environ.get("NU_OUT") or os.path.join(CITY, ".gc", "nightly-update")
LOG = os.path.join(OUT, "nightly-update.jsonl") if os.environ.get("NU_OUT") else os.path.join(CITY, ".gc", "logs", "nightly-update.jsonl")
BD, NOTIFY, SSH = os.environ.get("NU_BD", "bd"), os.environ.get("NU_NOTIFY", "notify"), os.environ.get("NU_SSH", "ssh")
MARK, KEY_RE, VER_RE = "@@NU@@ ", re.compile(r"sk-ant-[A-Za-z0-9_-]+"), re.compile(r"\d+\.\d+(?:\.\d+)*")
NEVER = frozenset({"beads", "bd", "dolt", "gascity", "gc", "gastown", "tmux"})  # camada 2 (vigia semanal) e tmux (só com cidade drenada)
QUOTA_RE = re.compile(r"usage limit|rate.?limit|quota|credit balance|overloaded|\b429\b|\b529\b", re.I)
PATH_OK = re.compile(r"[A-Za-z0-9_./@+-]+")
FAIL_STATUS = ("rolled_back", "rollback_failed", "update_failed")  # o que vira bead (e conta contra a «noite boa»)
WINDOW = (0, 6)  # hora local da máquina: [0, 6)
BREW_ENV = {"HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"}

SMOKE_PY = "import ssl, sqlite3, json, urllib.request"
SMOKE_CHROMIUM = ("const {chromium}=require('playwright-core');(async()=>{const b=await chromium.launch({headless:true});await b.close()})()"
                  ".catch(e=>{console.error(e.message);process.exit(1)})")
DEFAULT_MANIFEST = {
    "claude": {"bin": "~/.local/bin/claude", "versions": "~/.local/share/claude/versions"},
    "brew": [
        {"name": "gh", "smoke": [["gh", "--version"], ["gh", "auth", "status"]]},
        {"name": "git", "smoke": [["git", "--version"]]},
        {"name": "python@3.13", "smoke": [["python3.13", "-c", SMOKE_PY]]},
        {"name": "python@3.14", "smoke": [["python3.14", "-c", SMOKE_PY]]},
        {"name": "bitwarden-cli", "smoke": [["bw", "--version"], ["bw", "status"]]},
        {"name": "cloudflared", "smoke": [["cloudflared", "--version"]]},
        {"name": "tailscale", "smoke": [["tailscale", "version"]]},
        {"name": "jq", "smoke": [["jq", "--version"], ["jq", "-n", "1"]]},
        {"name": "uv", "smoke": [["uv", "--version"]]},
    ],
    "npm": [
        {"name": "@playwright/mcp", "dir": "~/.local/share/playwright-mcp", "mcp": ["node", "node_modules/@playwright/mcp/cli.js"],
         "post": [["node", "node_modules/playwright-core/cli.js", "install", "chromium"]], "smoke": [["node", "-e", SMOKE_CHROMIUM]]},
        {"name": "@isaacphi/mcp-gdrive", "global": True, "smoke": [["npm", "ls", "-g", "--depth=0", "@isaacphi/mcp-gdrive"]]},
    ],
}


class Skip(Exception):
    """a ferramenta não entra nesta noite (status em args[0])."""


class Unreadable(Exception):
    """não consegui saber (versão, candidata, lista): vira `error`, nunca «atual» nem «ok»."""


def one(s, n: int = 400) -> str:
    return KEY_RE.sub("sk-ant-***", " ".join(str(s).split()))[:n]


def tail(s: str, n: int = 600) -> str:
    return one(" ".join(str(s).split())[-n:], n)


class R:
    """resultado de um comando: rc None = nem rodou ou estourou o prazo (nunca um rc inventado); why = "" | "timeout" | "oserror"."""

    def __init__(self, rc=None, out="", err="", why=""):
        self.rc, self.out, self.err, self.why = rc, out, err, why

    @property
    def text(self) -> str:
        return (self.out + "\n" + self.err).strip()


def sh(argv: list, timeout: int = 120, data: bytes = None, cwd: str = None, env: dict = None) -> R:
    try:
        p = subprocess.Popen(argv, stdin=subprocess.PIPE if data is not None else subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             cwd=cwd, env=env, start_new_session=True)
    except OSError as e:
        return R(None, "", f"{e.__class__.__name__}: {one(e, 100)}", "oserror")
    try:
        o, e = p.communicate(data, timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        o, e = p.communicate()
        return R(None, o.decode("utf-8", "replace"), e.decode("utf-8", "replace"), "timeout")
    return R(p.returncode, o.decode("utf-8", "replace"), e.decode("utf-8", "replace"))


def ver_of(text: str):
    m = VER_RE.search(text or "")
    return m.group(0) if m else None


def home(p: str) -> str:
    return os.path.expandvars(os.path.expanduser(p))


# ---------------------------------------------------------------- manifest
def load_manifest(path: str = "") -> dict:
    """O manifest do job. Recusa (ValueError) o que traz uma ferramenta de NEVER ou um item torto: manifest ilegível NUNCA vira «nada a fazer»."""
    if path:
        try:
            with open(path) as f:
                man = json.load(f)
        except (OSError, ValueError) as e:
            raise ValueError(f"manifest ilegível em {path}: {e.__class__.__name__}")
    else:
        man = DEFAULT_MANIFEST
    if not isinstance(man, dict):
        raise ValueError("manifest não é um objeto")
    for it in man.get("brew") or []:
        base = str(it.get("name", "")).split("@")[0].lower()
        if not isinstance(it.get("smoke"), list) or not it.get("name") or base in NEVER:
            raise ValueError(f"item de brew recusado: {it.get('name')!r} (sem smoke, sem nome ou em NEVER)")
    for it in man.get("npm") or []:
        if not it.get("name") or not isinstance(it.get("smoke", []), list) or str(it["name"]).split("/")[-1].lower() in NEVER:
            raise ValueError(f"item de npm recusado: {it.get('name')!r}")
        if not it.get("global") and not it.get("dir"):
            raise ValueError(f"item de npm {it['name']!r} sem dir nem global")
    return man


# ---------------------------------------------------------------- fumaça
def judge(rs: list) -> tuple:
    """(estado, motivo) de uma lista de (estado, motivo): fail vence unknown vence ok; lista vazia = unknown (não há o que provar)."""
    if not rs:
        return "unknown", "sem passo de fumaça"
    for st in ("fail", "unknown"):
        for s, why in rs:
            if s == st:
                return st, why
    return "ok", ""


def run_step(argv: list, cwd: str = None, env: dict = None, timeout: int = 90) -> tuple:
    r = sh(argv, timeout=timeout, cwd=cwd, env=env)
    if r.why == "oserror":
        return "fail", f"{argv[0]}: não roda ({tail(r.err, 120)})"
    if r.why == "timeout":
        return "unknown", f"{argv[0]}: sem resposta em {timeout}s"
    return ("ok", "") if r.rc == 0 else ("fail", f"{' '.join(argv[:3])}: rc {r.rc}: {tail(r.text, 200)}")


def mcp_tools(argv: list, cwd: str = None, timeout: int = 45) -> tuple:
    """Fumaça de servidor MCP: initialize + tools/list. (estado, motivo); sem resposta (incluído o prazo) é fail: o servidor é local e responde ao initialize sem rede."""
    try:
        p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, cwd=cwd, start_new_session=True)
    except OSError as e:
        return "fail", f"servidor MCP não sobe: {e.__class__.__name__}"
    buf, deadline = b"", time.time() + timeout

    def send(o: dict) -> None:
        p.stdin.write((json.dumps(o) + "\n").encode())
        p.stdin.flush()

    def recv(want: int):
        nonlocal buf
        while True:
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                try:
                    m = json.loads(line)
                except ValueError:
                    continue  # linha de log do servidor, não é resposta
                if isinstance(m, dict) and m.get("id") == want:
                    return m
            left = deadline - time.time()
            if left <= 0:
                return None
            if select.select([p.stdout], [], [], min(left, 1.0))[0]:
                chunk = os.read(p.stdout.fileno(), 65536)
                if not chunk:
                    return None  # EOF: o servidor morreu
                buf += chunk

    try:
        send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "nightly-update", "version": "1"}}})
        if recv(1) is None:
            return "fail", "servidor MCP sem resposta ao initialize"
        send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        send({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        m = recv(2)
        tools = (m or {}).get("result", {}).get("tools") if isinstance((m or {}).get("result"), dict) else None
        if isinstance(tools, list) and tools:
            return "ok", f"{len(tools)} ferramentas"
        return "fail", "servidor MCP respondeu sem ferramentas" if m else "servidor MCP sem resposta ao tools/list"
    except (OSError, ValueError) as e:
        return "fail", f"servidor MCP quebrou a conversa: {e.__class__.__name__}"
    finally:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        p.wait()


# ---------------------------------------------------------------- ferramentas (uma classe por tipo)
class Tool:
    kind = ""

    def __init__(self, name: str, ctx: dict):
        self.name, self.ctx, self.cand = name, ctx, ""

    def present(self) -> bool: raise NotImplementedError
    def version(self) -> str: raise NotImplementedError
    def candidate(self): raise NotImplementedError  # None = já é a mais nova · "?" = só se sabe instalando · str = a mais nova
    def upgrade(self) -> tuple: raise NotImplementedError  # (ok, saída)
    def smoke(self) -> tuple: raise NotImplementedError
    def rollback(self, before: str, after: str) -> str: raise NotImplementedError  # "" = voltou e conferiu · texto = por que não


class ClaudeTool(Tool):
    kind = "claude"

    def __init__(self, ctx: dict):
        super().__init__("claude", ctx)
        spec = ctx["manifest"]["claude"]
        self.bin, self.vdir = home(spec["bin"]), home(spec["versions"])

    def present(self) -> bool:
        return os.path.exists(self.bin)

    def version(self) -> str:
        # vazio/ilegível (sem número de versão na saída) → Unreadable, o item vira error; falhou (rc≠0, não roda) → o mesmo: nunca «atual»
        r = sh([self.bin, "--version"], timeout=60)
        v = ver_of(r.out) if r.rc == 0 else None
        if v is None:
            raise Unreadable(f"claude --version ilegível (rc {r.rc})")
        return v

    def candidate(self):
        return "?"

    def upgrade(self) -> tuple:
        r = sh([self.bin, "update"], timeout=900)
        return r.rc == 0, tail(r.text)

    def smoke(self) -> tuple:
        r = sh([self.bin, "--version"], timeout=60)
        if r.rc != 0 or ver_of(r.out) is None:
            return "fail", f"claude --version: rc {r.rc} {tail(r.text, 120)}"
        key = self.ctx.get("key")
        if not key:
            return "unknown", "sem chave do pool: chamada real não feita"
        with tempfile.TemporaryDirectory(prefix="nu-claude-") as d:
            env = dict(os.environ, CLAUDE_CODE_OAUTH_TOKEN=key)
            r = sh([self.bin, "-p", "Responda apenas: OK", "--model", "haiku", "--output-format", "json", "--no-session-persistence", "--setting-sources", "local"],
                   timeout=150, cwd=d, env=env)
        if r.why == "timeout":
            return "unknown", "chamada de modelo sem resposta em 150s"
        if r.why == "oserror":
            return "fail", "claude não roda"
        if QUOTA_RE.search(r.text):
            return "unknown", "cota/limite da conta (não é da versão): " + tail(r.text, 100)
        try:
            j = json.loads(r.out)
        except ValueError:
            return "fail", f"resposta ilegível (rc {r.rc}): {tail(r.text, 120)}"
        if r.rc == 0 and isinstance(j, dict) and not j.get("is_error") and str(j.get("result", "")).strip():
            return "ok", ""
        return "fail", f"chamada de modelo falhou (rc {r.rc}): {tail(r.text, 160)}"

    def rollback(self, before: str, after: str) -> str:
        target = os.path.join(self.vdir, before)
        if os.path.isfile(target) and os.path.islink(self.bin):
            tmp = self.bin + ".nu-tmp"
            try:
                if os.path.lexists(tmp):
                    os.unlink(tmp)
                os.symlink(target, tmp)
                os.replace(tmp, self.bin)  # troca atômica do symlink: nunca há um instante sem claude
            except OSError as e:
                return f"não consegui religar o symlink: {e.__class__.__name__}"
        else:
            r = sh([self.bin, "install", before], timeout=900)
            if r.rc != 0:
                return f"versão {before} não está em {self.vdir} e `claude install` falhou: {tail(r.text, 160)}"
        return ""


class BrewTool(Tool):
    kind = "brew"

    def __init__(self, item: dict, ctx: dict):
        super().__init__(item["name"], ctx)
        self.smoke_steps, self.was_linked = item["smoke"], True

    def _brew(self, args: list, timeout: int = 900) -> R:
        return sh(["brew"] + args, timeout=timeout, env=dict(os.environ, **BREW_ENV))

    def _info(self) -> dict:
        # vazio (sem formulae) ou falhou/ilegível (json torto, rc≠0) → Unreadable: o item vira error, nunca «atual» nem «ausente»
        r = self._brew(["info", "--json=v2", self.name], 120)
        try:
            return json.loads(r.out)["formulae"][0]
        except (ValueError, KeyError, IndexError, TypeError):
            raise Unreadable(f"brew info {self.name} ilegível (rc {r.rc})")

    def present(self) -> bool:
        inst = self.ctx.get("brew_installed")
        if inst is None:
            raise Unreadable("lista de fórmulas instaladas ilegível")
        return self.name in inst

    def version(self) -> str:
        i = self._info()
        linked = i.get("linked_keg")
        if not linked:
            vs = [x.get("version") for x in i.get("installed") or [] if x.get("version")]
            if not vs:
                raise Unreadable(f"{self.name}: nenhuma versão instalada na leitura")
            return vs[-1]
        return linked

    def candidate(self):
        out = self.ctx.get("brew_outdated")
        if out is None:
            raise Unreadable("brew outdated ilegível")
        row = out.get(self.name)
        if row is None:
            return None
        if row.get("pinned"):
            raise Skip("pinned")
        return row.get("current_version") or "?"

    def upgrade(self) -> tuple:
        self.was_linked = bool(self._info().get("linked_keg"))
        r = self._brew(["upgrade", "--formula", self.name], 1200)
        return r.rc == 0, tail(r.text)

    def smoke(self) -> tuple:
        return judge([run_step(s, timeout=90) for s in self.smoke_steps])

    def rollback(self, before: str, after: str) -> str:
        cellar = self.ctx.get("cellar")
        if not cellar or not after:
            return "não sei onde fica o Cellar ou qual keg é o novo"
        self._brew(["unlink", self.name], 120)  # unlink de fórmula já desligada devolve rc≠0 sem dano
        newk, qdir = os.path.join(cellar, self.name, after), os.path.join(cellar, ".nu-quarantine")
        if after != before and os.path.isdir(newk):
            try:
                os.makedirs(qdir, exist_ok=True)
                os.rename(newk, os.path.join(qdir, f"{self.name.replace('@', '_')}-{after}-{time.strftime('%Y%m%dT%H%M%S')}"))
            except OSError as e:
                return f"não consegui tirar o keg novo do caminho: {e.__class__.__name__}"
        if self.was_linked:
            r = self._brew(["link", "--overwrite", self.name], 300)
            if r.rc != 0:
                return f"brew link falhou: {tail(r.text, 160)}"
        return ""


class NpmTool(Tool):
    kind = "npm"

    def __init__(self, item: dict, ctx: dict):
        super().__init__(item["name"], ctx)
        self.item = item
        self.dir = home(item["dir"]) if item.get("dir") else None

    def _npm(self, args: list, timeout: int = 600) -> R:
        return sh(["npm"] + args, timeout=timeout, cwd=self.dir)

    def present(self) -> bool:
        # vazio (sem o pacote) → absent; falhou/ilegível (npm ls que não devolve json) → Unreadable, o item vira error: o pacote que existe e não se leu nunca é «ausente»
        if self.dir:
            return os.path.isfile(os.path.join(self.dir, "node_modules", self.name, "package.json"))
        r = self._npm(["ls", "-g", "--depth=0", "--json"], 120)
        try:
            return self.name in (json.loads(r.out).get("dependencies") or {})
        except (ValueError, AttributeError):
            raise Unreadable(f"npm ls -g ilegível (rc {r.rc})")

    def version(self) -> str:
        if self.dir:
            try:
                with open(os.path.join(self.dir, "node_modules", self.name, "package.json")) as f:
                    v = json.load(f).get("version")
            except (OSError, ValueError):
                v = None
        else:
            r = self._npm(["ls", "-g", "--depth=0", "--json"], 120)
            try:
                v = (json.loads(r.out).get("dependencies") or {}).get(self.name, {}).get("version")
            except (ValueError, AttributeError):
                v = None
        if not isinstance(v, str) or ver_of(v) is None:
            raise Unreadable(f"versão de {self.name} ilegível")
        return v

    def candidate(self):
        # vazio/falhou/ilegível (npm view sem versão: rede fora, pacote sumido) → Unreadable: error, nunca «já é a mais nova»
        r = self._npm(["view", self.name, "version"], 120)
        v = ver_of(r.out) if r.rc == 0 else None
        if v is None:
            raise Unreadable(f"npm view {self.name} ilegível (rc {r.rc})")
        return v

    def _install(self, ver: str, post_fatal: bool = True) -> R:
        args = ["install"] + (["-g"] if not self.dir else []) + [f"{self.name}@{ver}", "--no-audit", "--no-fund"]
        r = self._npm(args)
        if r.rc == 0:
            for cmd in self.item.get("post") or []:  # ex.: baixar o chromium do playwright que casa com a versão
                p = sh(cmd, timeout=900, cwd=self.dir)
                if p.rc != 0 and post_fatal:  # na volta o pós-passo (baixar o browser da versão antiga, que em geral já está lá) não é fatal: a fumaça depois da volta decide
                    return R(p.rc if p.rc is not None else 1, p.out, "pós-passo falhou: " + p.text)
        return r

    def upgrade(self) -> tuple:
        r = self._install(self.cand)
        return r.rc == 0, tail(r.text)

    def has_refresh(self) -> bool:
        return bool(self.item.get("post"))

    def refresh(self) -> tuple:
        """Só os pós-passos (ex.: `playwright install chromium`), com o pacote JÁ na versão mais nova: baixar o browser que falta é idempotente e é o que mantém o MCP funcionando. (ok, saída)"""
        for cmd in self.item.get("post") or []:
            p = sh(cmd, timeout=900, cwd=self.dir)
            if p.rc != 0:
                return False, tail(p.text)
        return True, ""

    def smoke(self) -> tuple:
        rs = [run_step(s, cwd=self.dir, timeout=120) for s in self.item.get("smoke") or []]
        if self.item.get("mcp"):
            rs.append(mcp_tools(self.item["mcp"], cwd=self.dir))
        return judge(rs)

    def rollback(self, before: str, after: str) -> str:
        r = self._install(before, post_fatal=False)
        return "" if r.rc == 0 else f"npm install {self.name}@{before} falhou: {tail(r.text, 160)}"


# ---------------------------------------------------------------- um item: antes → atualiza → depois → decide
def process(tool: Tool, host: str, holds: dict, dry: bool) -> dict:
    row = {"tool": tool.name, "kind": tool.kind, "status": "", "before": "", "after": "", "candidate": "", "smoke_before": "", "smoke_after": "", "detail": "", "bad_version": ""}
    try:
        if not tool.present():
            row["status"] = "absent"
            return row
        row["before"] = before = tool.version()
        cand = tool.candidate()
        row["candidate"] = cand or ""
        if cand is None or cand == before:
            row["status"] = "current"
            if not dry and getattr(tool, "has_refresh", lambda: False)():  # o pacote está em dia, mas o browser dele pode faltar (08/12: o mini tinha o playwright-mcp novo sem o chromium que ele pede)
                sb, why_b = tool.smoke()
                row["smoke_before"] = sb
                ok, out = tool.refresh()
                sa, why_a = tool.smoke()
                row["smoke_after"] = sa
                if sa == "fail":
                    row["status"], row["detail"] = "update_failed", ("os pós-passos falharam: " + out if not ok else "") + f" fumaça depois: {one(why_a, 200)}"
                elif sb == "fail" and sa == "ok":
                    row["status"], row["detail"] = "updated", "browsers instalados: a fumaça que falhava passou"
                elif not ok:
                    row["detail"] = "pós-passo falhou, mas a fumaça passa: " + out
            return row
        if cand != "?" and holds.get(f"{host}:{tool.name}") == cand:
            row["status"], row["detail"] = "held", f"{cand} já reprovou nesta máquina; espera uma versão diferente"
            return row
        if dry:
            row["status"] = "would_update"
            row["detail"] = "a candidata só se descobre instalando" if cand == "?" else ""
            return row
        tool.cand = cand
        sb, why_b = tool.smoke()
        row["smoke_before"] = sb
        ok, out = tool.upgrade()
        try:
            row["after"] = after = tool.version()
        except Unreadable:
            row["after"], after = "", ""
        sa, why_a = tool.smoke()
        row["smoke_after"] = sa
        changed = after != before
        if ok and not changed:
            row["status"] = "current"  # o atualizador (claude) não achou nada mais novo
            row["detail"] = "" if sa == "ok" else f"fumaça: {sa} ({one(why_a, 120)})"
            return row
        if not ok and not changed and sa != "fail":
            row["status"], row["detail"] = "update_failed", "o comando de atualizar falhou; a ferramenta segue como estava: " + out
        elif sa == "ok":
            row["status"] = "updated"
            row["detail"] = ("" if sb == "ok" else f"fumaça de antes: {sb} ({one(why_b, 120)}) · ") + ("" if ok else "o comando saiu com erro mas a ferramenta serve: " + out)
        elif sa == "unknown" and ok:
            row["status"], row["detail"] = "kept_unknown", one(why_a, 200)
        elif sa == "fail" and sb == "fail":
            row["status"], row["detail"] = "broken_before", f"já falhava antes da atualização ({one(why_b, 100)}): não é dela, nada foi desfeito"
        else:  # a nova versão não serve (ou o comando de atualizar deixou a ferramenta pela metade) e a anterior servia ou não se sabia: volta atrás e CONFERE
            bad = after or cand
            row["bad_version"] = bad if bad != "?" else ""
            why_fail = one(why_a if sa != "ok" else out, 300)
            err = tool.rollback(before, after)
            back, sback, why_back = "", "", ""
            if not err:
                try:
                    back = tool.version()
                except Unreadable as e:
                    err = f"versão depois da volta ilegível: {e}"
                else:
                    sback, why_back = tool.smoke()
                    if back != before or sback == "fail":
                        err = f"depois da volta: versão {back} (esperava {before}), fumaça {sback} {one(why_back, 100)}"
            row["after"] = back or row["after"]
            row["status"] = "rollback_failed" if err else "rolled_back"
            row["detail"] = f"{why_fail}" + (f" · NÃO VOLTOU: {err}" if err else f" · voltou para {before}")
    except Skip as s:
        row["status"] = str(s)
    except Unreadable as e:
        row["status"], row["detail"] = "error", one(e, 200)
    except Exception as e:  # noqa: BLE001 — defeito do job neste item: o item vira error, a rodada segue
        row["status"], row["detail"] = "error", f"defeito do job: {e.__class__.__name__}: {one(e, 160)}"
    return row


# ---------------------------------------------------------------- o worker: roda NA máquina, devolve linhas @@NU@@ pela saída padrão
def emit(o: dict) -> None:
    print(MARK + json.dumps(o, ensure_ascii=False), flush=True)


def clock(cfg: dict):
    raw = cfg.get("now") or ""
    try:
        return datetime.datetime.strptime(raw, "%Y-%m-%d %H:%M") if raw else datetime.datetime.now()
    except ValueError:
        return datetime.datetime.now()


def hm(s: str, default: int) -> int:
    m = re.fullmatch(r"(\d{1,2}):(\d{2})", s or "")
    return int(m.group(1)) * 60 + int(m.group(2)) if m else default


def worker() -> int:
    key = (sys.stdin.readline() or "").strip()
    try:
        cfg = json.loads(sys.stdin.readline() or "")
    except ValueError:
        emit({"machine": True, "status": "error", "detail": "configuração do worker ilegível"})
        return 1
    host, dry = cfg.get("host", "?"), bool(cfg.get("dry"))
    extra = [p for p in cfg.get("path_extra") or [] if isinstance(p, str) and PATH_OK.fullmatch(p)]
    cur = os.environ.get("PATH", "/usr/bin:/bin").split(":")  # extras da config primeiro (é o /opt/homebrew/bin do mbp/mini16), o PATH herdado depois, os padrões que faltam no fim
    os.environ["PATH"] = ":".join(extra + cur + [d for d in ("/opt/homebrew/bin", "/usr/local/bin", home("~/.local/bin")) if d not in cur and d not in extra])
    now = clock(cfg)
    mins = now.hour * 60 + now.minute
    free_gb = shutil.disk_usage("/").free / 1e9
    emit({"machine": True, "status": "start", "free_gb": round(free_gb, 1), "clock": now.strftime("%H:%M")})
    if not cfg.get("force_window") and not (WINDOW[0] * 60 <= mins < WINDOW[1] * 60):
        emit({"machine": True, "status": "outside_window", "detail": f"{now.strftime('%H:%M')} fora de {WINDOW[0]:02d}-{WINDOW[1]:02d}h"})
        emit({"machine": True, "status": "end"})
        return 0
    if free_gb < float(cfg.get("min_free_gb", 10)):
        emit({"machine": True, "status": "skipped_disk", "detail": f"{free_gb:.1f} GB livres (< {cfg.get('min_free_gb', 10)})"})
        emit({"machine": True, "status": "end"})
        return 0
    last = hm(cfg.get("last_start", "04:30"), 270)
    try:
        man = load_manifest(cfg.get("manifest_path", ""))
    except ValueError as e:
        emit({"machine": True, "status": "error", "detail": one(e, 200)})
        return 1
    ctx = {"manifest": man, "key": key if KEY_RE.fullmatch(key) else ""}
    holds = cfg.get("holds") or {}
    tools: list = []
    if man.get("claude"):
        tools.append(ClaudeTool(ctx))
    brews = man.get("brew") or []
    if brews:
        # vazio → nenhuma fórmula; falhou/ilegível → ctx[...] fica None e cada item vira `error`, nunca «atual»
        u = sh(["brew", "update", "--quiet"], timeout=900, env=dict(os.environ, HOMEBREW_NO_ANALYTICS="1", HOMEBREW_NO_ENV_HINTS="1"))
        if u.rc != 0:
            emit({"machine": True, "status": "brew_update_failed", "detail": tail(u.text, 300)})
        li = sh(["brew", "list", "--formula", "-1"], timeout=120, env=dict(os.environ, **BREW_ENV))
        ctx["brew_installed"] = set(li.out.split()) if li.rc == 0 else (set() if li.why == "oserror" else None)  # sem o brew na máquina: tudo `absent`; brew que roda e falha: `error`
        o = sh(["brew", "outdated", "--formula", "--json=v2"], timeout=300, env=dict(os.environ, **BREW_ENV))
        try:
            ctx["brew_outdated"] = {x["name"]: x for x in json.loads(o.out)["formulae"]} if o.rc == 0 else None
        except (ValueError, KeyError, TypeError):
            ctx["brew_outdated"] = None
        c = sh(["brew", "--cellar"], timeout=60, env=dict(os.environ, **BREW_ENV))
        ctx["cellar"] = c.out.strip() if c.rc == 0 and os.path.isabs(c.out.strip()) else None
        tools += [BrewTool(i, ctx) for i in brews]
    tools += [NpmTool(i, dict(ctx)) for i in man.get("npm") or []]
    for t in tools:
        now = clock(cfg) if cfg.get("now") else datetime.datetime.now()
        if not cfg.get("force_window") and now.hour * 60 + now.minute >= last:
            emit({"tool": t.name, "kind": t.kind, "status": "deadline", "detail": f"passou das {cfg.get('last_start', '04:30')}: não começa item novo"})
            continue
        row = process(t, host, holds, dry)
        row["detail"] = one(row["detail"], 600)
        emit(row)
    emit({"machine": True, "status": "end"})
    return 0


# ---------------------------------------------------------------- o orquestrador: roda no mini, fala com as 3 máquinas
def load_mod(path: str, name: str):
    loader = importlib.machinery.SourceFileLoader(name, path)
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(mod)
    return mod


def pool_key():
    """(chave, motivo). vazio (nenhum host com claude_account) → sem chave, a fumaça do claude fica `unknown`; falhou/ilegível (cofre fechado, conta sem item) → o mesmo, NUNCA «chave boa». O texto do provider não traz a chave."""
    cmd = os.environ.get("NU_KEY_CMD")
    if cmd:
        r = sh(shlex.split(cmd), timeout=30)
        k = r.out.strip()
        return (k, "") if r.rc == 0 and KEY_RE.fullmatch(k) else ("", f"NU_KEY_CMD rc {r.rc}")
    try:
        mod = load_mod(os.path.join(HERE, "gc-session-ssh"), "gc_session_ssh")
        raw = mod.load_config()[2]
        for h in sorted(raw.get("hosts") or {}):
            try:
                cfg = mod.Cfg(h)
            except mod.Fail:
                continue
            if cfg.acct:
                return mod.acct_key(cfg, mod.acct_email(cfg)), ""
        return "", "nenhum host da config segue o pool (claude_account)"
    except Exception as e:  # noqa: BLE001 — Fail, NoKey, SystemExit do provider: tudo é «sem chave»
        return "", f"chave do pool ilegível: {e.__class__.__name__}: {one(e, 140)}"


def read_rows(out: str) -> tuple:
    """(linhas de ferramenta, linhas de máquina, terminou?). Linha sem a marca (banner do ssh) some; JSON torto é pulado."""
    rows, mach, ended = [], [], False
    for ln in out.splitlines():
        if not ln.startswith(MARK):
            continue
        try:
            o = json.loads(ln[len(MARK):])
        except ValueError:
            continue
        if not isinstance(o, dict):
            continue
        if o.get("machine"):
            mach.append(o)
            ended = ended or o.get("status") == "end"
        else:
            rows.append(o)
    return rows, mach, ended


def run_machine(label: str, hostkey: str, raw: dict, key: str, a, base: dict) -> dict:
    """{"host","state","detail","rows","machine"}; state ∈ ok·asleep·unreachable·skipped_presence·skipped_disk·outside_window·incomplete·error."""
    res = {"host": label, "state": "", "detail": "", "rows": [], "machine": []}
    cfg = dict(base, host=label)
    payload = (key + "\n" + json.dumps(cfg) + "\n").encode()
    if hostkey == "local":
        r = sh([sys.executable, "-I", SELF, "--worker"], timeout=int(os.environ.get("NU_MACHINE_TIMEOUT_S", "5400")), data=payload)
    else:
        h = (raw.get("hosts") or {}).get(hostkey)
        if not isinstance(h, dict) or not isinstance(h.get("ssh"), str) or not re.fullmatch(r"[A-Za-z0-9._@-]+", h["ssh"]):
            res.update(state="error", detail=f"host {hostkey!r} ausente ou torto em session-ssh.json")
            return res
        extra = [p for p in h.get("path_extra") or [] if isinstance(p, str) and PATH_OK.fullmatch(p)]
        opts = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=6"] + [str(x) for x in h.get("ssh_opts") or []]
        sleeps = bool(h.get("sleeps"))
        if h.get("presence_gate"):
            ps = os.environ.get("NU_PRESENCE_SH") or os.path.join(HERE, "mbp-presence.sh")
            try:
                with open(ps, "rb") as f:
                    lib = f.read()
            except OSError:
                res.update(state="skipped_presence", detail="mbp-presence.sh ilegível: sem evidência de «livre», não atualiza")
                return res
            # vazio/ilegível (sem a linha presence=) → skipped_presence, o lado que protege o Athos; falhou (ssh 255 ou prazo) → asleep (host que dorme) ou unreachable, nunca «livre»
            pr = sh([SSH] + opts + [h["ssh"], "bash -s"], timeout=90, data=lib + b"\npresence_probe\n")
            kv = dict(x.split("=", 1) for x in pr.out.splitlines() if "=" in x)
            if pr.rc is None or pr.rc == 255:
                res.update(state="asleep" if sleeps else "unreachable", detail=f"ssh não chegou: {tail(pr.err, 120)}")
                return res
            if kv.get("presence") != "livre" or kv.get("paused", "1") != "0":
                res.update(state="skipped_presence", detail=f"presence={kv.get('presence', 'ilegível')} ({kv.get('presence_why', '')}) paused={kv.get('paused', '?')}")
                return res
        rcmd = "PATH=" + ":".join(extra + ['"$PATH"', "$HOME/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]) + "; export PATH; exec python3 -I -c " + shlex.quote(open(SELF).read()) + " --worker"
        cfg["path_extra"] = extra
        payload = (key + "\n" + json.dumps(cfg) + "\n").encode()
        r = sh([SSH] + opts + [h["ssh"], rcmd], timeout=int(os.environ.get("NU_MACHINE_TIMEOUT_S", "5400")), data=payload)
        if r.rc in (255, None) and not read_rows(r.out)[0] and not read_rows(r.out)[1]:
            res.update(state="asleep" if sleeps else "unreachable", detail=f"ssh {'sem resposta' if r.rc is None else 'rc 255'}: {tail(r.err, 140)}")
            return res
    rows, mach, ended = read_rows(r.out)
    res["rows"], res["machine"] = rows, mach
    st = {m.get("status"): m for m in mach}
    for bad in ("skipped_disk", "outside_window"):
        if bad in st:
            res.update(state=bad, detail=st[bad].get("detail", ""))
            return res
    if "error" in st and not rows:
        res.update(state="error", detail=st["error"].get("detail", ""))
        return res
    if not ended:
        res.update(state="incomplete", detail=f"o worker acabou sem a linha final (rc {r.rc}{', prazo' if r.why == 'timeout' else ''}): {tail(r.err, 160)}")
        return res
    res["state"] = "ok"
    if "brew_update_failed" in st:
        res["detail"] = "brew update falhou: o índice pode estar velho (" + one(st["brew_update_failed"].get("detail", ""), 160) + ")"
    return res


def bead_find(label: str):
    """id da bead NÃO fechada do rótulo; "" = não há (lista lida e vazia); None = não sei (bd falhou): então NÃO se cria, duplicata é pior que esperar a noite."""
    r = sh([BD, "-C", CITY, "list", "--label", label, "--limit", "5", "--json"], timeout=90)
    try:
        rows = json.loads(r.out) if r.rc == 0 else None
    except ValueError:
        rows = None
    if not isinstance(rows, list):
        return None
    ids = [x["id"] for x in rows if isinstance(x, dict) and isinstance(x.get("id"), str)]
    return ids[0] if ids else ("" if not rows else None)


def bead_raise(p: dict) -> bool:
    bid = bead_find(p["label"])
    if bid is None:
        return False
    if bid:
        return sh([BD, "-C", CITY, "comment", bid, "nightly-update: " + p["desc"][:900]], timeout=90).rc == 0
    r = sh([BD, "-C", CITY, "create", "--title", p["title"][:200], "--type", "bug", "--priority", str(p["prio"]), "--silent", "--actor", "nightly-update", "--description", p["desc"],
            "--labels", f"{p['label']},origem:nightly-update,next-action:mayor"], timeout=90)
    new = r.out.strip().splitlines()[-1] if r.rc == 0 and r.out.strip() else ""
    return bool(re.fullmatch(r"[A-Za-z0-9._-]+", new))


def beads_for(results: list) -> list:
    """Uma entrada por (máquina, ferramenta) que precisa de gente. Só o que a atualização FEZ ou deixou de fazer; broken_before, kept_unknown e máquina que dorme vão só para o resumo."""
    out = []
    for m in results:
        h = m["host"]
        if m["state"] in ("unreachable", "incomplete", "error"):
            out.append({"label": f"nightly-update:{h}:_machine", "prio": 1, "title": f"Atualização noturna não rodou em {h}: {m['state']}", "desc": f"{h}: {m['state']} — {one(m['detail'], 500)}"})
        for r in m["rows"]:
            if r.get("status") in FAIL_STATUS:
                prio = 0 if r["status"] == "rollback_failed" else 1
                what = {"rolled_back": "revertida", "rollback_failed": "NÃO revertida", "update_failed": "comando de atualizar falhou"}[r["status"]]
                out.append({"label": f"nightly-update:{h}:{r['tool']}", "prio": prio, "title": f"Atualização noturna: {r['tool']} em {h} {what} ({r.get('before', '')} → {r.get('candidate') or r.get('after', '')})",
                            "desc": f"{h}/{r['tool']}: {r['status']}. antes {r.get('before')} · depois {r.get('after')} · candidata {r.get('candidate')}. {one(r.get('detail', ''), 700)}\n\n"
                                    "Medido pelo nightly-update.py (docs/runbooks/nightly-update.md). A versão que reprovou fica retida (state.json, holds) até sair outra; para forçar de novo, apague a chave do hold."})
    return out


def morning_line(results: list, night: str) -> str:
    cl = {}
    for m in results:
        for r in m["rows"]:
            if r.get("tool") == "claude" and r.get("kind") == "claude":
                cl[m["host"]] = r.get("after") or r.get("before") or "?"
    vers = set(v for v in cl.values() if v != "?")
    same = len(vers) == 1 and len(cl) == len(results) and "?" not in cl.values()
    parts = [f"claude {', '.join(f'{h} {v}' for h, v in cl.items()) or 'sem leitura'}" + (" (mesma versão)" if same else " (VERSÕES DIFERENTES)" if len(vers) > 1 else "")]
    cnt: dict = {}
    for m in results:
        for r in m["rows"]:
            cnt.setdefault(r.get("status"), []).append(f"{m['host']}/{r.get('tool')}")
    parts.append("atualizados: " + (", ".join(cnt.get("updated", [])) or "nenhum"))
    bad = [f"{x}({s})" for s in FAIL_STATUS for x in cnt.get(s, [])]
    parts.append("falhas: " + (", ".join(bad) or "0"))
    for s, label in (("kept_unknown", "sem como julgar (?)"), ("broken_before", "já quebradas antes"), ("held", "retidas"), ("error", "defeito")):
        if cnt.get(s):
            parts.append(f"{label}: {', '.join(cnt[s])}")
    for m in results:
        if m["state"] == "ok" and m["detail"]:
            parts.append(f"aviso {m['host']}: {one(m['detail'], 120)}")
    off = [f"{m['host']} ({m['state']})" for m in results if m["state"] != "ok"]
    if off:
        parts.append("NÃO atualizadas: " + ", ".join(off))
    return f"Atualização noturna {night}: " + " · ".join(parts)


def write_json(path: str, obj) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".nu-")
    with os.fdopen(fd, "w") as f:
        json.dump(obj, f, ensure_ascii=False, indent=1)
    os.replace(tmp, path)


def read_state() -> dict:
    # vazio (sem arquivo) → estado novo; falhou/ilegível → estado novo MAS o arquivo torto é guardado e o stderr diz: perder os holds só repete uma tentativa que já falhou uma vez
    try:
        with open(os.path.join(OUT, "state.json")) as f:
            s = json.load(f)
        return s if isinstance(s, dict) else {}
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        try:
            os.replace(os.path.join(OUT, "state.json"), os.path.join(OUT, "state.json.corrupt"))  # guarda o arquivo torto: ele tem os holds e as beads pendentes que esta rodada vai deixar de ver
        except OSError:
            pass
        print("nightly-update: state.json ilegível (guardado em state.json.corrupt), começo sem holds nem beads pendentes", file=sys.stderr)
        return {}


def notify(title: str, msg: str, prio: int) -> None:
    sh([NOTIFY, "-t", title, "-p", str(prio), msg[:900]], timeout=60)


def blind(why: str, dry: bool) -> int:
    print(f"nightly-update: RODADA CEGA: {why}", file=sys.stderr)
    if not dry:
        notify("Atualização noturna: rodada cega", why, 4)
    return 1


def main() -> int:
    ap = argparse.ArgumentParser(description="atualização noturna das 3 máquinas")
    ap.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force-window", action="store_true", help="ensaia fora de 00-06h")
    ap.add_argument("--only", default="", help="máquinas separadas por vírgula")
    ap.add_argument("--report", action="store_true")
    ap.add_argument("--nights", type=int, default=7)
    a = ap.parse_args()
    if a.worker:
        return worker()
    if a.report:
        return report(a.nights)
    now = clock({"now": os.environ.get("NU_NOW", "")})
    night = now.strftime("%Y-%m-%d")
    if not a.force_window and not (WINDOW[0] <= now.hour < WINDOW[1]):
        print(f"nightly-update: PULADO: {now.strftime('%H:%M')} fora de {WINDOW[0]:02d}-{WINDOW[1]:02d}h (use --force-window para ensaiar)")
        return 0
    os.makedirs(OUT, exist_ok=True)
    lock = open(os.path.join(OUT, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("nightly-update: PULADO: outra rodada em curso")
        return 0
    try:
        man_path = os.environ.get("NU_MANIFEST", "")
        load_manifest(man_path)
        cfg_path = os.environ.get("GC_SSH_CONFIG") or os.path.join(CITY, ".gc", "session-ssh.json")
        raw: dict = {}
        wanted = [x for x in (a.only or os.environ.get("NU_MACHINES", "mini64,mini16,mbp")).split(",") if x]
        names = {"mini64": "local", "mini16": "mini16", "mbp": "mbp"}
        try:
            # vazio (hosts {}) → só o mini; falhou/ilegível (arquivo ausente, json torto, sem hosts) → rodada CEGA se alguma máquina remota foi pedida, nunca «não há máquinas remotas»
            with open(cfg_path) as f:
                raw = json.load(f)
            if not isinstance(raw.get("hosts"), dict):
                raise ValueError("sem o objeto hosts")
        except (OSError, ValueError) as e:
            if any(names.get(w, w) != "local" for w in wanted):
                return blind(f"config do provider ilegível ({cfg_path}: {e.__class__.__name__}): não sei alcançar mini16/mbp", a.dry_run)
        key, key_why = ("", "dry-run") if a.dry_run else pool_key()  # dry-run não toca no cofre
        state = read_state()
        base = {"manifest_path": man_path, "holds": state.get("holds") or {}, "dry": a.dry_run, "force_window": a.force_window, "min_free_gb": float(os.environ.get("NU_MIN_FREE_GB", "10")),
                "last_start": os.environ.get("NU_LAST_START", "04:30"), "now": os.environ.get("NU_NOW", "")}
        with ThreadPoolExecutor(max_workers=3) as ex:
            futs = [ex.submit(run_machine, w, names.get(w, w), raw, key, a, base) for w in wanted]
            results = [f.result() for f in futs]
        line = morning_line(results, night) + ("" if key else f" · fumaça do claude sem chamada real ({key_why})")
        for m in results:
            print(f"{m['host']}: {m['state']}{(' — ' + one(m['detail'], 200)) if m['detail'] else ''}")
            for r in m["rows"]:
                if r.get("status") not in ("absent", "current"):
                    print(f"  {r.get('tool')}: {r.get('status')} {r.get('before', '')}→{r.get('after') or r.get('candidate') or ''} {one(r.get('detail', ''), 160)}")
        print(line)
        if a.dry_run:
            return 0
        stamp = now.strftime("%Y-%m-%dT%H:%M:%S")
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a") as f:
            for m in results:
                f.write(json.dumps({"ts": stamp, "night": night, "host": m["host"], "machine_state": m["state"], "detail": one(m["detail"], 300)}, ensure_ascii=False) + "\n")
                for r in m["rows"]:
                    f.write(json.dumps(dict({"ts": stamp, "night": night, "host": m["host"]}, **{k: (one(v, 600) if isinstance(v, str) else v) for k, v in r.items()}), ensure_ascii=False) + "\n")
            f.write(json.dumps({"ts": stamp, "night": night, "summary": True, "morning_line": line, "machines": {m["host"]: m["state"] for m in results}}, ensure_ascii=False) + "\n")
        with open(os.path.join(OUT, "morning-line.txt"), "w") as f:
            f.write(line + "\n")
        holds = dict(state.get("holds") or {})
        for m in results:
            for r in m["rows"]:
                k = f"{m['host']}:{r.get('tool')}"
                if r.get("status") in ("rolled_back", "rollback_failed") and r.get("bad_version"):
                    holds[k] = r["bad_version"]
                elif r.get("status") == "updated":
                    holds.pop(k, None)
        todo, pending = beads_for(results), []
        for p in (state.get("pending_beads") or []) + todo:
            if not bead_raise(p):
                pending.append(p)
        write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": pending[:50], "last_night": night})
        alarms = [r for m in results for r in m["rows"] if r.get("status") in FAIL_STATUS] or []
        sick = [m for m in results if m["state"] in ("unreachable", "incomplete", "error")]
        if alarms or sick:
            worst = 4 if any(r["status"] == "rollback_failed" for r in alarms) else 3
            notify(f"Atualização noturna: {len(alarms)} ferramenta(s), {len(sick)} máquina(s) com problema", line, worst)
        if pending:
            print(f"nightly-update: {len(pending)} bead(s) pendente(s) (bd falhou): a próxima rodada repete", file=sys.stderr)
        return 0
    except Exception as e:  # noqa: BLE001 — defeito do job: alarme de rodada cega, não traceback calado no .err
        return blind(f"defeito do job: {e.__class__.__name__}: {one(e, 200)}", a.dry_run)
    finally:
        lock.close()


# ---------------------------------------------------------------- --report: a sequência de noites boas (critério do épico: 3 seguidas)
def report(nights: int) -> int:
    # vazio (sem log) → «sem noites»; falhou/ilegível → linha torta é pulada, arquivo que não abre é erro (rc 1), nunca «0 noites boas» calado
    by: dict = {}
    try:
        with open(LOG) as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        print("sem noites registradas ainda")
        return 0
    except OSError as e:
        print(f"nightly-update: log ilegível: {e.__class__.__name__}", file=sys.stderr)
        return 1
    for ln in lines:
        try:
            r = json.loads(ln)
        except ValueError:
            continue
        if not isinstance(r, dict) or "night" not in r or r.get("summary"):
            continue
        n = by.setdefault(r["night"], {"claude": {}, "fail": 0, "hosts": {}})
        if "machine_state" in r:
            n["hosts"][r["host"]] = r["machine_state"]
        elif r.get("tool") == "claude" and r.get("kind") == "claude":
            n["claude"][r["host"]] = r.get("after") or r.get("before") or "?"
        if r.get("status") in FAIL_STATUS:
            n["fail"] += 1
    good = {}
    for night, n in sorted(by.items()):
        vs = set(n["claude"].values())
        good[night] = len(n["claude"]) >= 3 and len(vs) == 1 and "?" not in vs and n["fail"] == 0 and all(s == "ok" for s in n["hosts"].values())
        print(f"{night}  claude={dict(n['claude'])}  falhas={n['fail']}  máquinas={dict(n['hosts'])}  {'BOA' if good[night] else 'não'}")
    streak, prev = 0, None
    for night in sorted(good, reverse=True):
        d = datetime.date.fromisoformat(night)
        if not good[night] or (prev is not None and (prev - d).days != 1):
            break
        streak, prev = streak + 1, d
    print(f"sequência de noites boas até a última: {streak} (meta 3)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
