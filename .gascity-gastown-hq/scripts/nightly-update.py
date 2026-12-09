#!/usr/bin/env -S python3 -I
"""nightly-update.py — atualização noturna (00-06h) do brew no mini64, com teste de fumaça e volta atrás (ga-3gh8dx7.1, fatia 1; épico ga-3gh8dx7). Python 3.9+, só biblioteca padrão.

Contents
  Por quê · O que atualiza · Como decide · Estados · Saída · Segurança · Fatias seguintes · Env · Códigos

POR QUÊ  08/12: o MBP passou o dia parado com o Claude Code 2.1.143 e o mini estava na 2.1.339: nada mantinha as máquinas em dia. Esta fatia entrega o miolo, no mini64, para o brew (gh, git, python, bitwarden-cli, cloudflared, tailscale, jq, uv); o resto vem nas fatias seguintes.
O QUE ATUALIZA  a lista é o MANIFEST deste arquivo (ou NU_MANIFEST, um json). FORA, de propósito, e o job RECUSA o manifest que os traga (NEVER): beads/bd, dolt, gascity/gc, gastown (camada 2: o vigia semanal abre bead, a troca é decisão) e tmux (só com a cidade
  drenada). Fórmula não instalada é `absent`; fórmula com `brew pin` é `pinned` (o `beads` está pinado de propósito).
COMO DECIDE  o orquestrador roda um worker (este mesmo arquivo, `--worker`; as fatias seguintes o mandam também por ssh) que, por fórmula: versão antes → candidata (igual = `current`; igual à que já reprovou = `held`) → fumaça ANTES → `brew upgrade` → versão depois →
  fumaça DEPOIS. Fumaça = comandos simples que provam que a ferramenta serve (gh auth status, bw status, python importando ssl/sqlite3...); cada passo dá ok / fail / unknown (OSError e rc≠0 = fail; estouro de prazo = unknown). VOLTA ATRÁS só quando a fumaça DEPOIS falha
  e a de ANTES não tinha falhado: se já falhava antes o defeito não é da atualização (`broken_before`, nada é desfeito). A volta é VERIFICADA (versão == a de antes E fumaça de novo); não bateu = `rollback_failed`, o estado mais grave. Brew: `brew unlink` + o keg
  novo vai para <Cellar>/.nu-quarantine + `brew link --overwrite` (o `brew link` liga o keg MAIS NOVO, por isso o novo sai do caminho; HOMEBREW_NO_INSTALL_CLEANUP=1 mantém o antigo). A versão reprovada vai para `holds` (state.json): a noite seguinte NÃO a reinstala
  (`held`) até sair uma versão diferente.
ESTADOS (por fórmula)  updated · current · held · absent · pinned · would_update (--dry-run) · kept_unknown (atualizou, a fumaça DEPOIS não deu para julgar: fica, e aparece com «?») · broken_before · update_failed (o comando de atualizar falhou e a ferramenta segue boa) ·
  rolled_back · rollback_failed · deadline (passou das 04:30: não começa item novo, o rebuild do engine é 04:45) · error (defeito do job nesse item: nunca vira ok). Por máquina: ok · skipped_disk (< NU_MIN_FREE_GB livres) · outside_window · incomplete (o worker morreu
  no meio: sem a linha final) · error. Três estados em toda leitura: não consegui saber nunca vira «ok» nem «falhou» sem dizer qual.
SAÍDA  stdout (uma linha por ferramenta que mudou ou falhou + a linha da manhã), .gc/logs/nightly-update.jsonl (uma linha por ferramenta e uma de resumo), .gc/nightly-update/morning-line.txt e state.json (holds). Rodada cega (manifest recusado, defeito do job) = rc 1 e a mensagem no stderr.
SEGURANÇA  o worker se recusa fora de 00:00-06:00 do relógio DA MÁQUINA (só o --force-window do operador passa). --dry-run não instala nada, não grava log, estado nem resumo; mexe só no índice do `brew update` e no arquivo de lock.
FATIAS SEGUINTES (ga-3gh8dx7.1): alarme por bead P1/P0 e notify · Claude Code na mesma versão · MCP e browsers do Playwright · mini16 e MBP por ssh (com presença), --report, plist e runbook. A implementação completa e testada está em origin/wip/ga-3gh8dx7.1-completo.
Env: GC_CITY_PATH · NU_OUT (estado) · NU_MANIFEST · NU_MIN_FREE_GB (10) · NU_LAST_START (04:30) · NU_MACHINE_TIMEOUT_S (5400) · de teste: NU_NOW ("AAAA-MM-DD HH:MM").
CÓDIGOS  0 rodou (ferramenta que voltou atrás NÃO muda o código) · 1 rodada cega · 2 uso.
"""
from __future__ import annotations

import argparse
import datetime
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

SELF = os.path.realpath(__file__) if "__file__" in globals() else ""  # o worker enviado por `-c` não tem arquivo
HERE = os.path.dirname(SELF)
CITY = os.environ.get("GC_CITY_PATH") or (os.path.dirname(HERE) if HERE else os.getcwd())
OUT = os.environ.get("NU_OUT") or os.path.join(CITY, ".gc", "nightly-update")
LOG = os.path.join(OUT, "nightly-update.jsonl") if os.environ.get("NU_OUT") else os.path.join(CITY, ".gc", "logs", "nightly-update.jsonl")
MARK, KEY_RE, VER_RE = "@@NU@@ ", re.compile(r"sk-ant-[A-Za-z0-9_-]+"), re.compile(r"\d+\.\d+(?:\.\d+)*")
NEVER = frozenset({"beads", "bd", "dolt", "gascity", "gc", "gastown", "tmux"})  # camada 2 (vigia semanal) e tmux (só com cidade drenada)
FAIL_STATUS = ("rolled_back", "rollback_failed", "update_failed")  # o que o resumo conta como falha
WINDOW = (0, 6)  # hora local da máquina: [0, 6)
BREW_ENV = {"HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"}

SMOKE_PY = "import ssl, sqlite3, json, urllib.request"
DEFAULT_MANIFEST = {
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
    sys.stdin.readline()  # 1ª linha: reservada à chave do pool (fatia do Claude Code); a 2ª é a configuração
    try:
        cfg = json.loads(sys.stdin.readline() or "")
    except ValueError:
        emit({"machine": True, "status": "error", "detail": "configuração do worker ilegível"})
        return 1
    host, dry = cfg.get("host", "?"), bool(cfg.get("dry"))
    cur = os.environ.get("PATH", "/usr/bin:/bin").split(":")  # o PATH herdado primeiro (o plist põe o /opt/homebrew/bin na frente), os padrões que faltam no fim
    os.environ["PATH"] = ":".join(cur + [d for d in ("/opt/homebrew/bin", "/usr/local/bin") if d not in cur])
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
    ctx: dict = {}
    holds = cfg.get("holds") or {}
    tools: list = []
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


# ---------------------------------------------------------------- o orquestrador: roda no mini64 e lê o que o worker devolveu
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


def run_machine(label: str, base: dict) -> dict:
    """{"host","state","detail","rows","machine"}; state ∈ ok·skipped_disk·outside_window·incomplete·error."""
    res = {"host": label, "state": "", "detail": "", "rows": [], "machine": []}
    payload = ("\n" + json.dumps(dict(base, host=label)) + "\n").encode()  # 1ª linha reservada à chave do pool
    r = sh([sys.executable, "-I", SELF, "--worker"], timeout=int(os.environ.get("NU_MACHINE_TIMEOUT_S", "5400")), data=payload)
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


def morning_line(results: list, night: str) -> str:
    parts = []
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


def blind(why: str, dry: bool) -> int:
    print(f"nightly-update: RODADA CEGA: {why}", file=sys.stderr)  # sem alarme ativo nesta fatia: o stderr do launchd e o rc 1 são o aviso
    return 1


def main() -> int:
    ap = argparse.ArgumentParser(description="atualização noturna do brew no mini64")
    ap.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force-window", action="store_true", help="ensaia fora de 00-06h")
    a = ap.parse_args()
    if a.worker:
        return worker()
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
        load_manifest(man_path)  # manifest recusado ou ilegível levanta ValueError: rodada cega, nunca «nada a fazer»
        state = read_state()
        base = {"manifest_path": man_path, "holds": state.get("holds") or {}, "dry": a.dry_run, "force_window": a.force_window, "min_free_gb": float(os.environ.get("NU_MIN_FREE_GB", "10")),
                "last_start": os.environ.get("NU_LAST_START", "04:30"), "now": os.environ.get("NU_NOW", "")}
        results = [run_machine("mini64", base)]
        line = morning_line(results, night)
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
        write_json(os.path.join(OUT, "state.json"), {"holds": holds, "last_night": night})
        return 0
    except Exception as e:  # noqa: BLE001 — defeito do job: rodada cega, não traceback calado no .err
        return blind(f"defeito do job: {e.__class__.__name__}: {one(e, 200)}", a.dry_run)
    finally:
        lock.close()


if __name__ == "__main__":
    sys.exit(main())
