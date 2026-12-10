#!/usr/bin/env -S python3 -I
"""nightly-update.py — atualização noturna (00-06h) do brew no mini64, com teste de fumaça e volta atrás (ga-3gh8dx7.1, fatia 1; épico ga-3gh8dx7). Python 3.9+, só biblioteca padrão.

Contents
  Por quê · O que atualiza · Como decide · Estados · Saída · Alarme · Segurança · Fatias seguintes · Env · Códigos

POR QUÊ  08/12: o MBP passou o dia parado com o Claude Code 2.1.143 e o mini estava na 2.1.339: nada mantinha as máquinas em dia. Esta fatia entrega o miolo, no mini64, para o brew (gh, git, python, bitwarden-cli, cloudflared, tailscale, jq, uv); o resto vem nas fatias seguintes.
O QUE ATUALIZA  a lista é o MANIFEST deste arquivo (ou NU_MANIFEST, um json). FORA, de propósito, e o job RECUSA o manifest que os traga (NEVER): beads/bd, dolt, gascity/gc, gastown (camada 2: o vigia semanal abre bead, a troca é decisão) e tmux (só com a cidade
  drenada). Fórmula não instalada é `absent`; fórmula com `brew pin` é `pinned` (o `beads` está pinado de propósito).
COMO DECIDE  o orquestrador roda um worker (este mesmo arquivo, `--worker`; as fatias seguintes o mandam também por ssh) que, por fórmula: versão antes → candidata (igual = `current`; igual à que já reprovou = `held`) → fumaça ANTES → `brew upgrade` → versão depois →
  fumaça DEPOIS. Fumaça = comandos simples, SEM rede, que provam que a ferramenta serve (gh --version e gh auth token, bw status, python importando ssl/sqlite3...), rodados pelo caminho ABSOLUTO sob o prefixo do brew (o git/jq da Apple na frente do PATH não podem passar pelo keg); cada passo dá ok / fail / unknown (OSError e rc≠0 = fail; estouro de prazo = unknown). VOLTA ATRÁS só quando a fumaça DEPOIS falha
  num passo que NÃO falhava na de ANTES (a comparação é por NOME de passo: uma quebra velha não esconde uma nova) (ou quando o comando falhou, a versão mudou e a fumaça não deu para julgar: ferramenta pela metade): se todo passo que falha depois já falhava antes o defeito não é da atualização (`broken_before`, nada é desfeito). A volta é VERIFICADA (versão == a de antes E nenhum passo novo falhando
  na fumaça da volta; fumaça sem resposta depois da volta fica gravada como «não conferida»); não bateu = `rollback_failed`, o estado mais grave. Só vira `updated` o que reúne as QUATRO provas: comando rc 0, versão depois LIDA e diferente, fumaça depois ok. Versão depois ilegível, ou rc 0 sem a
  versão ligada mudar, nunca vira bom: `kept_unknown` (comando ok, fumaça ok, versão ilegível) ou `update_failed`. `decide()` é a tabela, varrida por todas as combinações no teste. Brew: `brew unlink` + o keg
  novo vai para <Cellar>/.nu-quarantine + `brew link --overwrite` (o `brew link` liga o keg MAIS NOVO, por isso o novo sai do caminho; HOMEBREW_NO_INSTALL_CLEANUP=1 mantém o antigo). A versão reprovada vai para `holds` (state.json): a noite seguinte NÃO a reinstala
  (`held`) até sair uma versão diferente. `holds` que não é um objeto é descartado inteiro, com aviso no stderr: a noite começa sem retenções.
ESTADOS (por fórmula)  updated · current (já era a mais nova) · held · absent · pinned · would_update (--dry-run) · kept_unknown (ficou, sem prova inteira: fumaça DEPOIS sem resposta, versão depois ilegível, ou o comando saiu com erro mas a versão mudou e a fumaça passa; aparece com «?») · broken_before · update_failed (o comando falhou,
  ou saiu 0 sem a versão mudar, ou a versão depois é ilegível; a ferramenta serve, mas a atualização não está provada: conta como falha) ·
  rolled_back · rollback_failed · deadline (passou das 04:30: não começa item novo, o rebuild do engine é 04:45; a linha da manhã lista quem ficou sem rodar) · error (defeito do job nesse item, ou a linha dele não chegou do worker: nunca vira ok). Por máquina: ok · skipped_disk (< NU_MIN_FREE_GB livres) · outside_window ·
  deadline (NENHUMA ferramenta rodou: já passava das 04:30 no 1º item) · incomplete (o worker morreu ou estourou o prazo da máquina no meio: sem a linha final; o item em curso fica dito) · error. Três estados em toda leitura: não consegui saber nunca vira «ok» nem «falhou» sem dizer qual.
SAÍDA  stdout (uma linha por ferramenta que mudou ou falhou + a linha da manhã), .gc/logs/nightly-update.jsonl (uma linha por ferramenta e uma de resumo), .gc/nightly-update/morning-line.txt e state.json (holds e beads pendentes; gravado ANTES do log e da linha: é o estado de segurança). Rodada cega (manifest recusado ou sem lista `brew`, relógio ou horário ilegível, defeito do job) = notify P4, rc 1 e a mensagem no stderr.
ALARME  rolled_back/update_failed → bead P1; rollback_failed → bead P0; máquina `incomplete`/`error` → bead P1. UMA bead por rótulo nightly-update:<máquina>:<ferramenta> (a máquina inteira usa `_machine`): se já há uma não fechada, comenta nela; a bead NÃO fecha sozinha, quem a fecha é gente.
  `bd list` que falha NÃO cria (duplicata é pior que esperar a noite): a bead fica em `pending_beads` do state.json e a rodada seguinte repete; pendente torta no state.json (item sem forma, prio que não é int de 0 a 4, ou `pending_beads` que não é lista) é descartada com aviso no stderr. Notify P3 (P4 se houve rollback_failed) com a linha da manhã. broken_before, kept_unknown, held e deadline vão só para a linha da manhã, sem bead.
SEGURANÇA  o worker se recusa fora de 00:00-06:00 do relógio DA MÁQUINA (só o --force-window do operador passa). --dry-run não instala nada, não grava log, estado nem resumo (state.json torto só avisa, nunca é renomeado), não cria bead nem notify; mexe só no índice do `brew update` e no arquivo de lock.
FATIAS SEGUINTES (ga-3gh8dx7.1): Claude Code na mesma versão · MCP e browsers do Playwright · mini16 e MBP por ssh (com presença), --report, plist e runbook. A implementação completa e testada está em origin/wip/ga-3gh8dx7.1-completo.
Env: GC_CITY_PATH · NU_OUT (estado) · NU_MANIFEST · NU_BD · NU_NOTIFY · NU_MIN_FREE_GB (10) · NU_LAST_START (04:30) · NU_MACHINE_TIMEOUT_S (5400) · NU_SMOKE_TIMEOUT_S (90) · de teste: NU_NOW ("AAAA-MM-DD HH:MM").
CÓDIGOS  0 rodou (ferramenta que voltou atrás NÃO muda o código: o alarme é a bead e o notify) · 1 rodada cega · 2 uso.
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
BD, NOTIFY = os.environ.get("NU_BD", "bd"), os.environ.get("NU_NOTIFY", "notify")
FAIL_STATUS = ("rolled_back", "rollback_failed", "update_failed")  # o que vira bead e o que o resumo conta como falha
WINDOW = (0, 6)  # hora local da máquina: [0, 6)
SMOKE_TIMEOUT_S = int(os.environ.get("NU_SMOKE_TIMEOUT_S", "90"))  # por passo de fumaça; estouro = unknown
BREW_ENV = {"HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"}

SMOKE_PY = "import ssl, sqlite3, json, urllib.request"
# a fumaça NÃO usa a rede (rede fora na hora da fumaça não pode virar «a atualização quebrou»): `gh auth token` lê a credencial guardada, offline; só o rc conta (com rc 0 `run_step` descarta a saída, o token, sem gravar; sem credencial ele não imprime token)
DEFAULT_MANIFEST = {
    "brew": [
        {"name": "gh", "smoke": [["gh", "--version"], ["gh", "auth", "token"]]},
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


def descendants(pid: int) -> list:
    """pids de todos os descendentes de `pid` (`ps` lê a tabela inteira): quem se desligou do grupo (setsid) ainda aparece pelo pai. `ps` que falha = lista vazia."""
    try:
        t = subprocess.run(["ps", "-A", "-o", "pid=,ppid="], capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    kids: dict = {}
    for ln in t.splitlines():
        f = ln.split()
        if len(f) == 2 and f[0].isdigit() and f[1].isdigit():
            kids.setdefault(int(f[1]), []).append(int(f[0]))
    out, todo = [], [pid]
    while todo:
        for k in kids.get(todo.pop(), []):
            out.append(k)
            todo.append(k)
    return out


def kill_tree(pid: int) -> None:
    """SIGKILL no filho, em todos os descendentes (lidos ANTES de matar o pai: depois eles viram órfãos do launchd) e no grupo dele."""
    victims = descendants(pid)
    for v in victims + [pid]:
        try:
            os.kill(v, signal.SIGKILL)
        except OSError:
            pass
    try:
        os.killpg(pid, signal.SIGKILL)
    except OSError:
        pass


def sh(argv: list, timeout: int = 120, data: bytes = None, cwd: str = None, env: dict = None) -> R:
    try:
        p = subprocess.Popen(argv, stdin=subprocess.PIPE if data is not None else subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             cwd=cwd, env=env, start_new_session=True)
    except OSError as e:
        return R(None, "", f"{e.__class__.__name__}: {one(e, 100)}", "oserror")
    try:
        o, e = p.communicate(data, timeout=timeout)
    except subprocess.TimeoutExpired:
        kill_tree(p.pid)
        try:
            o, e = p.communicate(timeout=10)
        except subprocess.TimeoutExpired:  # um descendente escapou da árvore e segura o cano: não espero por ele (o estouro de prazo já é o resultado)
            o, e = b"", b""
            for f in (p.stdout, p.stderr):
                if f:
                    f.close()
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
    brews = man.get("brew")
    if not isinstance(brews, list) or not brews:
        raise ValueError("manifest sem lista `brew` (chave errada, vazia ou torta): não é «nada a fazer», é manifest errado")
    for it in brews:
        if not isinstance(it, dict):
            raise ValueError(f"item de brew recusado: {it!r} (não é um objeto)")
        base = str(it.get("name", "")).split("/")[-1].split("@")[0].lower()  # `homebrew/core/tmux@3` → `tmux`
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
    def smoke(self) -> tuple: raise NotImplementedError  # (estado, motivo, NOMES dos passos que falharam)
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
        # vazio/falhou/ilegível (prefixo do brew não lido) → Unreadable: sem saber qual binário exercitar o item vira error ANTES do upgrade (a 1ª fumaça é a de antes)
        bindir = self.ctx.get("bindir")
        if not bindir:
            raise Unreadable("prefixo do brew ilegível: não sei qual binário a fumaça exercita")
        # caminho ABSOLUTO sob o prefixo do brew: com /usr/bin na frente do PATH (o padrão do launchd) o git/jq da Apple passaria sem exercitar o keg
        rs = [run_step(s if "/" in s[0] else [os.path.join(bindir, s[0])] + s[1:], timeout=SMOKE_TIMEOUT_S) for s in self.smoke_steps]
        st, why = judge(rs)
        return st, why, frozenset(" ".join(s) for s, r in zip(self.smoke_steps, rs) if r[0] == "fail")  # os NOMES: comparar só o agregado esconde uma quebra nova atrás de uma que já havia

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
def decide(ok: bool, before: str, after: str, cand: str, sb: str, sa: str, new_fail: bool = False) -> tuple:
    """(ação, motivo) depois de um `upgrade`. ok = o comando saiu 0 · after "" = versão depois ILEGÍVEL · cand "?" = a candidata só se descobre instalando · sb/sa = fumaça antes/depois (ok·fail·unknown) · new_fail = algum passo que falha depois NÃO falhava antes (só pesa com sa == fail; omitido = nenhum).
    ação ∈ updated · current · update_failed · kept_unknown · broken_before · rollback. Só `updated` reúne as quatro provas (comando 0, versão lida E diferente, fumaça depois ok); tabela completa varrida no teste."""
    changed = bool(after) and after != before
    if sa == "fail":  # fumaça quebrada: a versão ter mudado ou não, e o comando ter saído 0 ou não, não absolve
        return ("broken_before", "") if sb == "fail" and not new_fail else ("rollback", "")  # broken_before só se TODO passo que falha depois já falhava antes
    if not after:  # versão depois ilegível: não sei o que está instalado, então nunca `updated` nem `current`
        return ("kept_unknown", "versão depois do comando ilegível; fumaça " + sa) if ok else ("update_failed", "o comando falhou e a versão depois está ilegível; fumaça " + sa)
    if not changed:
        if not ok:
            return "update_failed", "o comando de atualizar falhou; a ferramenta segue como estava"
        if sa != "ok":
            return "kept_unknown", "comando 0, versão igual e fumaça sem resposta"
        if cand == "?":
            return "current", ""  # o atualizador (claude) não achou nada mais novo
        return "update_failed", f"o comando saiu 0 mas a versão não mudou (a candidata era {cand})"
    if sa == "ok":
        return ("updated", "") if ok else ("kept_unknown", "o comando saiu com erro, a versão mudou e a fumaça passa: ficou, sem prova de instalação inteira")
    return ("kept_unknown", "comando 0 e fumaça depois sem resposta") if ok else ("rollback", "")  # sa == unknown: comando com erro + sem como julgar = ferramenta pela metade


def process(tool: Tool, host: str, holds: dict, dry: bool) -> dict:
    row = {"tool": tool.name, "kind": tool.kind, "status": "", "before": "", "after": "", "candidate": "", "smoke_before": "", "smoke_after": "", "smoke_back": "", "detail": "", "bad_version": ""}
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
        sb, why_b, fb = tool.smoke()
        row["smoke_before"] = sb
        ok, out = tool.upgrade()
        try:
            row["after"] = after = tool.version()
        except Unreadable:
            row["after"], after = "", ""
        sa, why_a, fa = tool.smoke()
        row["smoke_after"] = sa
        act, why = decide(ok, before, after, cand, sb, sa, bool(fa - fb))
        if act == "rollback":  # a nova versão não serve (ou o comando deixou a ferramenta pela metade) e a anterior servia ou não se sabia: volta atrás e CONFERE
            bad = after if after and after != before else cand  # versão igual à de antes: o que reprovou é a candidata (e o que ela puxou), não a instalada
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
                    sback, why_back, fk = tool.smoke()
                    if back != before or (sback == "fail" and fk - fb):  # a volta só reprova por passo que NÃO falhava antes: o que já falhava antes do upgrade não é culpa dela
                        err = f"depois da volta: versão {back} (esperava {before}), fumaça {sback} {one(why_back, 100)}"
            row["after"], row["smoke_back"] = back or row["after"], sback
            row["status"] = "rollback_failed" if err else "rolled_back"
            row["detail"] = f"{why_fail}" + (f" · NÃO VOLTOU: {err}" if err else f" · voltou para {before}" + (" (fumaça depois da volta sem resposta: NÃO conferida)" if sback == "unknown" else ""))
            return row
        row["status"] = act
        parts = []
        if sb != "ok" and act != "broken_before":
            parts.append(f"fumaça de antes: {sb} ({one(why_b, 120)})")
        parts.append(f"já falhava antes da atualização ({one(why_b, 100)}): não é dela, nada foi desfeito" if act == "broken_before" else why)
        if act == "kept_unknown" and sa != "ok":
            parts.append(f"fumaça depois: {sa} ({one(why_a, 120)})")
        if act in ("update_failed", "kept_unknown") and not ok and out:
            parts.append(out)
        row["detail"] = " · ".join(x for x in parts if x)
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
    """Agora (ou o NU_NOW de teste). NU_NOW torto = ValueError: cair no relógio de verdade esconderia o teste/ensaio errado e rodaria na hora errada."""
    raw = cfg.get("now") or ""
    if not raw:
        return datetime.datetime.now()
    try:
        return datetime.datetime.strptime(raw, "%Y-%m-%d %H:%M")
    except ValueError:
        raise ValueError(f"NU_NOW ilegível: {raw!r} (esperava AAAA-MM-DD HH:MM)")


def hm(s: str) -> int:
    """«HH:MM» em minutos. Torto = ValueError: um NU_LAST_START errado que virasse 04:30 em silêncio mudaria o prazo sem avisar."""
    m = re.fullmatch(r"(\d{1,2}):(\d{2})", s or "")
    if not m or int(m.group(1)) > 23 or int(m.group(2)) > 59:
        raise ValueError(f"horário ilegível: {s!r} (esperava HH:MM)")
    return int(m.group(1)) * 60 + int(m.group(2))


def worker() -> int:
    sys.stdin.readline()  # 1ª linha: reservada à chave do pool (fatia do Claude Code); a 2ª é a configuração
    try:
        cfg = json.loads(sys.stdin.readline() or "")
    except ValueError:
        emit({"machine": True, "status": "error", "detail": "configuração do worker ilegível"})
        return 1
    host, dry = cfg.get("host", "?"), bool(cfg.get("dry"))
    cur = os.environ.get("PATH", "/usr/bin:/bin").split(":")  # o PATH herdado primeiro (o plist põe o /opt/homebrew/bin na frente), os padrões que faltam no fim: só serve para achar o `brew`, a fumaça roda por caminho absoluto
    os.environ["PATH"] = ":".join(cur + [d for d in ("/opt/homebrew/bin", "/usr/local/bin") if d not in cur])
    try:
        now, last = clock(cfg), hm(cfg.get("last_start") or "04:30")
    except ValueError as e:
        emit({"machine": True, "status": "error", "detail": one(e, 200)})
        return 1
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
    try:
        man = load_manifest(cfg.get("manifest_path", ""))
    except ValueError as e:
        emit({"machine": True, "status": "error", "detail": one(e, 200)})
        return 1
    ctx: dict = {}
    holds = cfg.get("holds") or {}
    tools: list = []
    brews = man["brew"]  # load_manifest garante a lista não vazia
    if brews:
        # vazio → nenhuma fórmula; falhou/ilegível → ctx[...] fica None e cada item vira `error`, nunca «atual»
        u = sh(["brew", "update", "--quiet"], timeout=900, env=dict(os.environ, HOMEBREW_NO_ANALYTICS="1", HOMEBREW_NO_ENV_HINTS="1"))
        if u.rc != 0:
            emit({"machine": True, "status": "brew_update_failed", "detail": tail(u.text, 300)})
        li = sh(["brew", "list", "--formula", "-1"], timeout=120, env=dict(os.environ, **BREW_ENV))
        # vazio (rc 0, nenhuma fórmula) → set(); falhou/ilegível (rc≠0, ou o brew nem roda) → None: o manifest TEM lista brew, então a máquina deve ter brew e todo item vira `error`, nunca `absent`
        ctx["brew_installed"] = set(li.out.split()) if li.rc == 0 else None
        o = sh(["brew", "outdated", "--formula", "--json=v2"], timeout=300, env=dict(os.environ, **BREW_ENV))
        try:
            ctx["brew_outdated"] = {x["name"]: x for x in json.loads(o.out)["formulae"]} if o.rc == 0 else None
        except (ValueError, KeyError, TypeError):
            ctx["brew_outdated"] = None
        c = sh(["brew", "--cellar"], timeout=60, env=dict(os.environ, **BREW_ENV))
        ctx["cellar"] = c.out.strip() if c.rc == 0 and os.path.isabs(c.out.strip()) else None
        p = sh(["brew", "--prefix"], timeout=60, env=dict(os.environ, **BREW_ENV))
        # vazio/falhou/ilegível (rc≠0 ou saída que não é caminho absoluto) → None: a fumaça não sabe qual binário exercitar e o item que ia atualizar vira `error` antes do upgrade
        ctx["bindir"] = os.path.join(p.out.strip(), "bin") if p.rc == 0 and os.path.isabs(p.out.strip()) else None
        tools += [BrewTool(i, ctx) for i in brews]
    for t in tools:
        now = clock(cfg) if cfg.get("now") else datetime.datetime.now()
        if not cfg.get("force_window") and now.hour * 60 + now.minute >= last:
            emit({"tool": t.name, "kind": t.kind, "status": "deadline", "detail": f"passou das {cfg.get('last_start', '04:30')}: não começa item novo"})
            continue
        emit({"machine": True, "status": "item", "tool": t.name})  # se o worker morrer ou estourar o prazo aqui, a linha da manhã diz QUAL item estava em curso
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
    """{"host","state","detail","rows","machine"}; state ∈ ok·skipped_disk·outside_window·deadline·incomplete·error."""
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
        done = {x.get("tool") for x in rows}
        cur = [m.get("tool") for m in mach if m.get("status") == "item" and m.get("tool") not in done]
        res.update(state="incomplete", detail=f"o worker acabou sem a linha final (rc {r.rc}{', prazo' if r.why == 'timeout' else ''})" + (f"; item em curso: {cur[-1]}" if cur else "") + f": {tail(r.err, 160)}")
        return res
    if rows and all(x.get("status") == "deadline" for x in rows):  # já passava do prazo no 1º item: a máquina não atualizou NADA
        res.update(state="deadline", detail=one(rows[0].get("detail", ""), 200))
        return res
    res["state"] = "ok"
    notes = []
    if "brew_update_failed" in st:
        notes.append("brew update falhou: o índice pode estar velho (" + one(st["brew_update_failed"].get("detail", ""), 160) + ")")
    # vazio → manifest sem itens (load_manifest recusa); falhou/ilegível → não sei o que esperar: fica o aviso na máquina, nunca «chegou tudo»
    try:
        want = [i["name"] for i in load_manifest(base.get("manifest_path", ""))["brew"]]
    except ValueError as e:
        want = []
        notes.append(f"não conferi as linhas recebidas com o manifest ({one(e, 100)})")
    got = {x.get("tool") for x in rows}  # `rows` é a MESMA lista de res["rows"]: a linha de item perdida (JSON cortado, pulado em read_rows) entra como error
    rows += [{"tool": n, "kind": "brew", "status": "error", "detail": "a linha deste item não chegou do worker (cortada ou perdida): sem prova do que aconteceu com ele"} for n in want if n not in got]
    res["detail"] = " · ".join(notes)
    return res


def bead_find(label: str):
    """id da bead NÃO fechada do rótulo; "" = não há (lista lida e vazia); None = não sei (bd falhou ou resposta torta): então NÃO se cria, duplicata é pior que esperar a noite."""
    # vazio → "" (cria); falhou/ilegível → None (não cria, fica pendente)
    r = sh([BD, "-C", CITY, "list", "--label", label, "--limit", "5", "--json"], timeout=90)
    try:
        rows = json.loads(r.out) if r.rc == 0 else None
    except ValueError:
        rows = None
    if not isinstance(rows, list):
        return None
    ids = [x["id"] for x in rows if isinstance(x, dict) and isinstance(x.get("id"), str)]
    return ids[0] if ids else ("" if not rows else None)


def bead_ok(p) -> bool:
    # prio ausente ou que não é um int de verdade → False (a pendente é descartada com aviso, nunca reenviada): `in (0, 1, 2, 3, 4)` sozinho compara por igualdade, então True == 1 e 1.0 == 1 passavam e o str() ia no `bd create --priority True`
    return isinstance(p, dict) and isinstance(p.get("label"), str) and isinstance(p.get("title"), str) and isinstance(p.get("desc"), str) and type(p.get("prio")) is int and p["prio"] in (0, 1, 2, 3, 4)


def bead_raise(p: dict) -> bool:
    """True = a bead existe (criada ou comentada); False = não deu: o chamador a guarda em pending_beads."""
    bid = bead_find(p["label"])
    if bid is None:
        return False
    if bid:
        return sh([BD, "-C", CITY, "comment", bid, "nightly-update: " + p["desc"][:900]], timeout=90).rc == 0
    r = sh([BD, "-C", CITY, "create", "--title", p["title"][:200], "--type", "bug", "--priority", str(p["prio"]), "--silent", "--actor", "nightly-update", "--description", p["desc"],
            "--labels", f"{p['label']},origem:nightly-update,next-action:mayor"], timeout=90)
    new = r.out.strip().splitlines()[-1] if r.rc == 0 and r.out.strip() else ""
    return bool(re.fullmatch(r"[A-Za-z0-9._-]+", new))  # `create` que sai 0 sem imprimir um id não prova bead


def beads_for(results: list) -> list:
    """Uma entrada por (máquina, ferramenta) que precisa de gente: só o que a atualização FEZ ou deixou de fazer. broken_before, kept_unknown, held e deadline vão só para a linha da manhã."""
    out = []
    for m in results:
        h = m["host"]
        if m["state"] in ("incomplete", "error"):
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
    parts = []
    cnt: dict = {}
    for m in results:
        for r in m["rows"]:
            cnt.setdefault(r.get("status"), []).append(f"{m['host']}/{r.get('tool')}")
    parts.append("atualizados: " + (", ".join(cnt.get("updated", [])) or "nenhum"))
    bad = [f"{x}({s})" for s in FAIL_STATUS for x in cnt.get(s, [])]
    parts.append("falhas: " + (", ".join(bad) or "0"))
    for s, label in (("kept_unknown", "sem como julgar (?)"), ("broken_before", "já quebradas antes"), ("held", "retidas"), ("deadline", "SEM RODAR (passou do prazo)"), ("error", "defeito")):
        if cnt.get(s):
            parts.append(f"{label}: {', '.join(cnt[s])}")
    for m in results:
        if m["state"] == "ok" and m["detail"]:
            parts.append(f"aviso {m['host']}: {one(m['detail'], 120)}")
    off = [f"{m['host']} ({m['state']})" for m in results if m["state"] not in ("ok", "incomplete")]
    if off:
        parts.append("NÃO atualizadas: " + ", ".join(off))
    inc = [f"{m['host']} ({one(m['detail'], 120)})" for m in results if m["state"] == "incomplete"]
    if inc:  # o worker caiu no meio: o que rodou antes está contado acima, o resto NÃO rodou
        parts.append("NÃO TERMINOU (o que rodou antes está acima, o resto não rodou): " + ", ".join(inc))
    return f"Atualização noturna {night}: " + " · ".join(parts)


def write_json(path: str, obj) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".nu-")
    with os.fdopen(fd, "w") as f:
        json.dump(obj, f, ensure_ascii=False, indent=1)
    os.replace(tmp, path)


def read_state(dry: bool = False) -> dict:
    # vazio (sem arquivo) → estado novo; falhou/ilegível → estado novo MAS o arquivo torto é guardado (no --dry-run só avisa: renomear gastaria o alarme da rodada de verdade) e o stderr diz: perder os holds só repete uma tentativa que já falhou uma vez
    try:
        with open(os.path.join(OUT, "state.json")) as f:
            s = json.load(f)
        return s if isinstance(s, dict) else {}
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        if not dry:
            try:
                os.replace(os.path.join(OUT, "state.json"), os.path.join(OUT, "state.json.corrupt"))  # guarda o arquivo torto: ele tem os holds e as beads pendentes que esta rodada vai deixar de ver
            except OSError:
                pass
        print(f"nightly-update: state.json ilegível ({'ensaio: deixei o arquivo como está' if dry else 'guardado em state.json.corrupt'}), começo sem holds nem beads pendentes", file=sys.stderr)
        return {}


def notify(title: str, msg: str, prio: int) -> None:
    r = sh([NOTIFY, "-t", title, "-p", str(prio), msg[:900]], timeout=60)
    if r.rc != 0:  # notify que falha não pode virar silêncio: o stderr do launchd é o único rastro
        print(f"nightly-update: notify FALHOU (rc {r.rc}{', prazo' if r.why == 'timeout' else ''}): {tail(r.err, 160)}", file=sys.stderr)


def blind(why: str, dry: bool) -> int:
    print(f"nightly-update: RODADA CEGA: {why}", file=sys.stderr)
    if not dry:  # o ensaio não acorda ninguém
        notify("Atualização noturna: rodada cega", why, 4)
    return 1


def main() -> int:
    ap = argparse.ArgumentParser(description="atualização noturna do brew no mini64")
    ap.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force-window", action="store_true", help="ensaia fora de 00-06h")
    a = ap.parse_args()
    if a.worker:
        return worker()
    try:
        now = clock({"now": os.environ.get("NU_NOW", "")})
        hm(os.environ.get("NU_LAST_START", "04:30"))
        float(os.environ.get("NU_MIN_FREE_GB", "10"))
    except ValueError as e:
        return blind(f"configuração ilegível: {one(e, 200)}", a.dry_run)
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
        state = read_state(a.dry_run)
        # vazio (sem a chave, ou null) → sem holds e sem aviso; ilegível (não é um objeto) → sem holds e o stderr diz: o worker (`holds.get`) e a regravação (`dict(...)`) esperam um objeto
        raw_holds = state.get("holds")
        if raw_holds is not None and not isinstance(raw_holds, dict):
            print(f"nightly-update: holds do state.json com forma ilegível (era {type(raw_holds).__name__}, não um objeto): descartados, começo sem holds", file=sys.stderr)
            state["holds"] = {}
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
        holds = dict(state.get("holds") or {})
        for m in results:
            for r in m["rows"]:
                k = f"{m['host']}:{r.get('tool')}"
                if r.get("status") in ("rolled_back", "rollback_failed") and r.get("bad_version"):
                    holds[k] = r["bad_version"]
                elif r.get("status") == "updated":
                    holds.pop(k, None)
        # beads: as pendentes das noites anteriores primeiro, depois as de hoje. Item torto no state.json (legível, forma errada) é descartado com aviso, nunca derruba a rodada antes de gravar os holds.
        prior = state.get("pending_beads")
        # vazio (sem a chave, ou null) → fila vazia, sem aviso; ilegível (não é lista) → fila vazia, o valor inteiro conta como 1 descartado e o stderr diz
        dropped = [] if prior is None or isinstance(prior, list) else [prior]
        prior = prior if isinstance(prior, list) else []
        dropped += [p for p in prior if not bead_ok(p)]
        todo, pending = beads_for(results), []
        queue = [p for p in prior if bead_ok(p)] + todo
        write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": queue[:50], "last_night": night})  # PRIMEIRO, antes do log e da linha: holds e fila são o estado de segurança; se o log ou a linha não gravarem, a versão ruim continua retida e a bead continua devida (e um kill no meio do `bd` não perde nenhuma)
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
        for p in queue:
            try:
                raised = bead_raise(p)
            except Exception:  # noqa: BLE001 — bead que não saiu fica pendente para a noite seguinte (a fila e os holds já estão no disco); uma exceção aqui não vira rodada cega
                raised = False
            if not raised:
                pending.append(p)
        write_json(os.path.join(OUT, "state.json"), {"holds": holds, "pending_beads": pending[:50], "last_night": night})
        alarms = [r for m in results for r in m["rows"] if r.get("status") in FAIL_STATUS]
        sick = [m for m in results if m["state"] in ("incomplete", "error")]
        if alarms or sick:
            worst = 4 if any(r["status"] == "rollback_failed" for r in alarms) else 3
            notify(f"Atualização noturna: {len(alarms)} ferramenta(s), {len(sick)} máquina(s) com problema", line, worst)
        if dropped:
            print(f"nightly-update: {len(dropped)} bead(s) pendente(s) com forma ilegível no state.json: descartada(s)", file=sys.stderr)
        if pending:
            print(f"nightly-update: {len(pending)} bead(s) pendente(s) (bd falhou): a próxima rodada repete", file=sys.stderr)
        if len(pending) > 50:
            print(f"nightly-update: {len(pending) - 50} bead(s) pendente(s) além do limite de 50 NÃO guardada(s)", file=sys.stderr)
        return 0
    except Exception as e:  # noqa: BLE001 — defeito do job: rodada cega, não traceback calado no .err
        return blind(f"defeito do job: {e.__class__.__name__}: {one(e, 200)}", a.dry_run)
    finally:
        lock.close()


if __name__ == "__main__":
    sys.exit(main())
