#!/usr/bin/env python3
"""mini16-janitor.py — zelador de disco do mini 16 (ga-l2v26z2). Fatia 1/4: RELATA, worktree por worktree, o que uma limpeza tiraria do disco. Não remove NADA: este arquivo não tem caminho de remoção.
Uso: mini16-janitor.py run     Doc: docs/runbooks/mini16-janitor.md

Contents
  O que faz · O que NÃO faz · Como julga um worktree · Os três estados · Saída

O QUE FAZ  Lê os worktrees de sessão, <GT_REMOTE_GIT>/<rig>/wt/<nome> (os que o node-remote-git.sh cria para cada sessão do provider), e diz de cada um se o CHECKOUT seria removível (`would_remove`) ou fica (`kept` + motivo).
  O stop do provider (wtclean, em gc-session-ssh) só recolhe o worktree se o commit está no origin/main ou é o da ref da própria sessão (`worker/<nome>`) no origin; o dog entrega empurrando `fix/<bead>-…`, que o wtclean
  não reconhece, então o worktree de quem commitou fica no disco até alguém limpar (lido no código, não medido no nó). Removível = o CHECKOUT (~80 MB por worktree segundo o runbook do gc-session-ssh, mais o que o git
  ignora: build, cache). Os COMMITS ficam no repo.git: só entra no relatório o worktree cujo HEAD uma ref do repo guarda (o branch worker/<nome>, outro branch ou o origin).
O QUE NÃO FAZ  Não remove nada; não toca em ~/gt (o servidor aposentado), ~/.wa-bridge, ~/.dolt nem em dado da WA; não consulta bead (o nó não tem Dolt, e o atalho `bd` só existe no PATH de uma sessão: a prova de que
  não se perde trabalho (commit ou alteração) é do git, do tmux e do lsof); não busca nada na rede (GIT_NO_LAZY_FETCH=1, que só vale no git ≥ 2.44: em git mais velho a variável é ignorada e a ausência de busca não está provada; a versão do git do nó não foi conferida); não abre sessão; não grava o índice de ninguém (GIT_OPTIONAL_LOCKS=0).
COMO JULGA UM WORKTREE  Na ordem, o primeiro que vale mantém: link · não é pasta · dono · nome fora do formato · sessão VIVA no tmux · processo com o cwd dentro (lsof) · sem `.git` (órfã) ·
  `.git` que é pasta (foreign) · git que não lê · worktree de OUTRO clone (foreign) · trava do git · rebase/merge/cherry-pick a meio · parado há menos de --min-idle-hours (6) · `git status` com alteração, arquivo novo,
  aviso ou falha · HEAD ilegível · HEAD solto que nenhuma ref guarda (a pasta seria o único lugar dele) · NÃO publicado e parado há menos de --min-idle-unpublished-hours (48). Passou: `would_remove`.
  Publicado = o commit está em refs/remotes/origin/* (ou refs/gt/published/*); o zelador NÃO faz fetch, vale o que o clone já tem.
OS TRÊS ESTADOS  tem / não tem / não sei, e o último nunca vira o segundo. Duas famílias. (a) Leitura que vale para a passada INTEIRA (tmux, lsof, a pasta dos clones): sem resposta, nenhum worktree é julgado, o resultado é
  NAO-CONSEGUI (rc 2) e o motivo vai a `inert` no resumo; o `wt/` de UM clone que não abre também vai a `inert` (a passada não sai LIMPO), e os outros clones seguem. (b) Leitura de UM item (o git de um worktree, os carimbos
  dele): só aquele item fica (kept/<motivo>; `worktrees.unknown` conta os que o git não deixou ler) e a passada segue: um worktree quebrado não pode calar o zelador para sempre. Vazio de verdade (tmux «no server running»,
  pasta dos clones ou `wt/` ausente, entrada que não é clone) é «nada a relatar» e não é erro.
SAÍDA  Log JSONL em <state>/janitor.jsonl (um evento por worktree, mais o `sweep` com o resumo, que também sai na stdout; teto de 4 MB, vira .1). result: LIMPO | PARCIAL (acabou --max-seconds) | ERROS (o log não gravou)
  | NAO-CONSEGUI. rc: 0 | 0 | 1 | 2 (64 = uso errado, 70 = crash). Sementes de teste: --now (relógio do zelador), --tmux-bin, --lsof-bin."""
import argparse
import json
import math
import os
import re
import socket
import stat
import subprocess
import sys
import time

RE_RIG = re.compile(r"[a-z][a-z0-9_-]{0,40}")      # o RE_RIG do node-remote-git.sh
RE_NAME = re.compile(r"[a-z0-9][a-z0-9._-]{0,60}")  # o RE_BEAD do helper: o nome da sessão vira o nome do worktree e o do branch worker/<nome>
OP_MARKERS = ("rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "sequencer")
UNREADABLE = ("git_unreadable", "status_unreadable", "head_unreadable", "published_unreadable")  # motivos de «kept» que são «não consegui saber», não «vi e deve ficar»: contam em worktrees.unknown
LOG_MAX = 4 << 20
SEVERITY = {"LIMPO": 0, "PARCIAL": 1, "ERROS": 2, "NAO-CONSEGUI": 3}
ENV = dict(os.environ, LC_ALL="C", GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1")  # o status do zelador não grava o índice de ninguém, e nada aqui busca na rede


class Inert(Exception):
    """A leitura que decide não respondeu: o que depende dela não é julgado (args: fonte, detalhe)."""


def run(argv, timeout):
    # vazio → (0, "", …): saída vazia com rc 0 é uma resposta, e quem chama a interpreta; falhou/ilegível (binário ausente, sem permissão, prazo estourado) → (None, "", motivo), nunca um rc 0 inventado: quem chama trata o None como «não sei»
    try:
        p = subprocess.run(argv, capture_output=True, text=True, errors="replace", timeout=timeout, env=ENV, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, "", "%s: %s" % (type(e).__name__, e)
    return p.returncode, p.stdout, p.stderr


def git(*args, timeout=60):
    return run(["git"] + list(args), timeout)


def stamp(st):
    return max(st.st_mtime, st.st_ctime)


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


class Log:
    """JSONL em <state>/janitor.jsonl; melhor esforço: uma falha de escrita não derruba o relatório (ele sai pela stdout) e vira `log_errors` no resumo, que faz a passada sair ERROS, nunca LIMPO."""

    def __init__(self, state):
        self.errors, self.fh = 0, None
        path = os.path.join(state, "janitor.jsonl")
        try:  # vazio → arquivo novo; falhou (pasta sem permissão, disco cheio) → sem log, contado em log_errors
            os.makedirs(state, mode=0o700, exist_ok=True)
            if os.path.exists(path) and os.path.getsize(path) > LOG_MAX:
                os.replace(path, path + ".1")
            self.fh = open(path, "a", encoding="utf-8")
        except OSError:
            self.errors += 1

    def emit(self, ev):
        if self.fh is None:
            return
        try:
            self.fh.write(json.dumps(ev, sort_keys=True) + "\n")
            self.fh.flush()
        except OSError:
            self.errors += 1


# ---- leituras que decidem ------------------------------------------------------------------------------------------------------------------------------------------------------
def read_live(tmux_bin, sock):
    # vazio (tmux sem servidor, sem socket, ou servidor sem sessão) → conjunto vazio: o tmux respondeu que ninguém vive lá; falhou/ilegível (binário ausente, prazo, rc ≠ 0 e ≠ 1, ou rc 1 com outra mensagem que não «sem servidor») → Inert('tmux')
    rc, out, err = run([tmux_bin, "-L", sock, "list-sessions", "-F", "#{session_name}"], 30)
    if rc == 0:
        return {ln.strip() for ln in out.splitlines() if ln.strip()}
    if rc == 1 and ("no server running" in err or "No such file or directory" in err):
        return set()
    raise Inert("tmux", "rc %s: %s" % (rc, (err or out).strip()[:160]))


def read_cwds(lsof_bin):
    # vazio → impossível (o próprio zelador tem cwd): lista sem o canário = leitura incompleta; falhou/ilegível (binário ausente, rc fora de 0/1, sem a minha linha) → Inert('lsof')
    rc, out, err = run([lsof_bin, "-d", "cwd", "-Fpn"], 90)
    if rc not in (0, 1):
        raise Inert("lsof", "rc %s: %s" % (rc, (err or out).strip()[:160]))
    pid, cwds, canary = None, [], False
    for ln in out.splitlines():
        if ln.startswith("p"):
            pid = ln[1:]
        elif ln.startswith("n") and pid is not None:
            cwds.append(ln[1:])
            canary = canary or pid == str(os.getpid())
    if not canary:
        raise Inert("lsof", "a lista não traz o próprio zelador (pid %d): leitura incompleta" % os.getpid())
    return cwds


def list_rigs(gr):
    # vazio (a pasta dos clones não existe, ou não tem clone) → []: nada a relatar; falhou/ilegível (é arquivo, sem permissão) → Inert('clones')
    try:
        names = sorted(os.listdir(gr))
    except FileNotFoundError:
        return []
    except OSError as e:
        raise Inert("clones", "%s: %s" % (gr, e))
    rigs = []
    for n in names:
        # vazio (sem repo.git, ou a entrada nem é pasta) → não é um clone, pulado; falhou/ilegível (sem permissão, E/S) → Inert('clones'): não sei se é um clone, e a passada não pode sair LIMPO
        try:
            if RE_RIG.fullmatch(n) and stat.S_ISDIR(os.lstat(os.path.join(gr, n, "repo.git")).st_mode):
                rigs.append(n)
        except (FileNotFoundError, NotADirectoryError):
            continue
        except OSError as e:
            raise Inert("clones", "%s: %s" % (os.path.join(gr, n, "repo.git"), e))
    return rigs


def list_wt(wt_root):
    # vazio (sem pasta wt/) → []: nenhum worktree; falhou/ilegível (sem permissão, não é pasta) → Inert('wt')
    try:
        return sorted(os.listdir(wt_root))
    except FileNotFoundError:
        return []
    except OSError as e:
        raise Inert("wt", "%s: %s" % (wt_root, e))


def free_kb():
    # vazio → n/a; falhou/ilegível (statvfs) → None: o resumo diz null e a passada segue (o número do disco não decide nada)
    for p in ("/System/Volumes/Data", os.path.expanduser("~")):
        try:
            v = os.statvfs(p)
            return v.f_bavail * v.f_frsize // 1024
        except OSError:
            continue
    return None


def tree_kb(path, limit=400000):
    # vazio → 0; falhou/ilegível (uma pasta que não abre, mais de `limit` entradas) → None: o tamanho é só para o relatório, nunca decide
    total, seen, stack = 0, 0, [path]
    while stack:
        d = stack.pop()
        try:
            it = os.scandir(d)
        except OSError:
            return None
        with it:
            for e in it:
                seen += 1
                if seen > limit:
                    return None
                try:
                    st = e.stat(follow_symlinks=False)
                except OSError:
                    continue  # sumiu no meio da medida: não conta
                total += st.st_blocks * 512
                if stat.S_ISDIR(st.st_mode):
                    stack.append(e.path)
    return total // 1024


def in_use(path, cwds):
    prefixes = {path, os.path.realpath(path)}  # o lsof diz /private/var/…; o nome que o provider grava pode ser o /var/… (o macOS troca um pelo outro)
    return any(c == p or c.startswith(p + "/") for c in cwds for p in prefixes)


# ---- worktrees -----------------------------------------------------------------------------------------------------------------------------------------------------------------
def published(repo, sha):
    # True (publicado) | False (nenhuma ref do origin guarda o commit) | None (não consegui ler). rc 0 do merge-base → True; qualquer outro rc (1 = não é ancestral; ref ausente ou repo ilegível) → quem decide é a busca em qualquer ref do origin
    rc, _, _ = git("-C", repo, "merge-base", "--is-ancestor", sha, "refs/remotes/origin/main")
    if rc == 0:
        return True
    # vazio (rc 0, sem saída) → False: o git respondeu que nenhuma ref do origin guarda o commit; falhou/ilegível (rc ≠ 0, prazo estourado) → None: nunca False, senão o «não sei» passa do portão de idade como «não publicado»
    rc, out, _ = git("-C", repo, "for-each-ref", "--contains", sha, "--count=1", "--format=%(refname)", "refs/remotes/origin", "refs/gt/published")
    return None if rc != 0 else bool(out.strip())


def held(repo, sha):
    # vazio → False (nenhuma ref guarda o commit: o HEAD solto é o único lugar dele); falhou/ilegível → None (não sei)
    rc, out, _ = git("-C", repo, "for-each-ref", "--contains", sha, "--count=1", "--format=%(refname)")
    if rc != 0:
        return None
    return out.strip() != ""


def judge(ctx, rig, name, path):
    """(decisão, motivo, detalhe, fatos): decisão «kept» ou «candidate». Cada passo barato antes dos caros; o primeiro que mantém, mantém."""
    repo = os.path.join(ctx["gr"], rig, "repo.git")
    # vazio → n/a; falhou/ilegível (lstat) → kept/git_unreadable
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return "kept", "gone", "sumiu no meio da passada", {}
    except OSError as e:
        return "kept", "git_unreadable", "lstat: %s" % e, {}
    if stat.S_ISLNK(st.st_mode):
        return "kept", "symlink", None, {}
    if not stat.S_ISDIR(st.st_mode):
        return "kept", "orphan", "não é pasta", {}
    if st.st_uid != ctx["me"]:
        return "kept", "not_mine", None, {}
    if not RE_NAME.fullmatch(name):
        return "kept", "bad_name", None, {}
    if name in ctx["live"] or name.replace(".", "_").replace(":", "_") in ctx["live"]:  # o tmux troca . e : por _ no nome da sessão
        return "kept", "live", None, {}
    if in_use(path, ctx["cwds"]):
        return "kept", "in_use", None, {}
    # vazio (sem .git) → kept/orphan; falhou/ilegível (lstat que não é «ausente») → kept/git_unreadable
    try:
        gst = os.lstat(os.path.join(path, ".git"))
    except FileNotFoundError:
        return "kept", "orphan", "sem .git", {}
    except OSError as e:
        return "kept", "git_unreadable", ".git: %s" % e, {}
    if not stat.S_ISREG(gst.st_mode):
        return "kept", "foreign", ".git não é o arquivo de um worktree ligado", {}
    # vazio → git_unreadable (duas linhas esperadas); falhou/ilegível → kept/git_unreadable
    rc, out, err = git("-C", path, "rev-parse", "--absolute-git-dir", "--git-common-dir")
    lines = [ln for ln in out.split("\n") if ln]
    if rc != 0 or len(lines) < 2:
        return "kept", "git_unreadable", (err or out).strip()[:160], {}
    adm, common = lines[0], lines[1]
    if not os.path.isabs(common):
        common = os.path.join(path, common)
    if os.path.realpath(common) != os.path.realpath(repo):
        return "kept", "foreign", "o git diz que é worktree de outro clone", {}
    if os.path.lexists(os.path.join(adm, "locked")):
        return "kept", "locked", None, {}
    if any(os.path.lexists(os.path.join(adm, m)) for m in OP_MARKERS):
        return "kept", "op_in_progress", None, {}
    # idade: o mais novo de pasta, .git, HEAD, índice e reflog do worktree (o HEAD é obrigatório; índice e reflog podem não existir). vazio → pula o opcional; falhou/ilegível → kept/git_unreadable
    stamps = [stamp(st), stamp(gst)]
    for rel, required in (("HEAD", True), ("index", False), ("logs/HEAD", False)):
        try:
            stamps.append(stamp(os.lstat(os.path.join(adm, rel))))
        except FileNotFoundError:
            if required:
                return "kept", "git_unreadable", "sem %s no admin do worktree" % rel, {}
        except OSError as e:
            return "kept", "git_unreadable", "%s: %s" % (rel, e), {}
    age_h = (ctx["now"] - max(stamps)) / 3600.0  # mtime no futuro dá idade negativa = novo: nunca entra no relatório
    if age_h < ctx["idle_h"]:
        return "kept", "young", "%.1f h" % age_h, {}
    # vazio (nada a commitar) → limpo; falhou/ilegível (rc ≠ 0) ou aviso do git em stderr → kept/status_unreadable: «não consegui saber» nunca vira «limpo». --untracked-files=all: o status.showUntrackedFiles do ~/.gitconfig do nó não pode esconder arquivo novo
    rc, out, err = git("-C", path, "status", "--porcelain", "--untracked-files=all")
    if rc != 0:
        return "kept", "status_unreadable", (err or "rc %s" % rc).strip()[:160], {}
    if out.strip():
        return "kept", "dirty", "%d caminho(s)" % len([ln for ln in out.split("\n") if ln]), {}
    if err.strip():
        return "kept", "status_unreadable", "o git avisou: %s" % err.strip()[:120], {}
    # vazio → head_unreadable (sem sha); falhou/ilegível → kept/head_unreadable
    rc, out, err = git("-C", path, "rev-parse", "HEAD")
    sha = out.strip()
    if rc != 0 or not re.fullmatch(r"[0-9a-f]{40,64}", sha):
        return "kept", "head_unreadable", (err or out).strip()[:120], {}
    # vazio (rc 1: HEAD solto) → segue para a prova de que uma ref o guarda; falhou/ilegível (rc fora de 0 e 1, prazo estourado) → kept/head_unreadable
    rc, _, _ = git("-C", path, "symbolic-ref", "-q", "HEAD")
    if rc not in (0, 1):
        return "kept", "head_unreadable", "symbolic-ref rc %s" % rc, {}
    if rc == 1:  # HEAD solto: se nenhuma ref guarda o commit, a pasta é o único lugar dele
        h = held(repo, sha)
        if h is None:
            return "kept", "head_unreadable", "não consegui ver se uma ref guarda o HEAD solto", {}
        if not h:
            return "kept", "unreferenced_head", sha[:12], {}
    pub = published(repo, sha)
    if pub is None:
        return "kept", "published_unreadable", "não consegui ver se o origin guarda o commit", {}
    if not pub and age_h < ctx["idle_unpub_h"]:
        return "kept", "young_unpublished", "%.1f h" % age_h, {}
    return "candidate", "published" if pub else "unpublished", None, {"sha": sha, "published": pub}


def pass_worktrees(a, ctx, res, log):
    w = res["worktrees"]
    live = read_live(a.tmux_bin or "tmux", a.tmux_socket)  # Inert sobe: sem saber quem vive, nenhum worktree é julgado
    ctx["live"] = live | {n.replace(".", "_").replace(":", "_") for n in live}
    ctx["cwds"] = read_cwds(a.lsof_bin or "lsof")
    rigs = list_rigs(ctx["gr"])
    res["rigs"] = len(rigs)  # com GT_REMOTE_GIT errado a lista vem vazia e a passada seria LIMPO com seen=0, igual a «nenhum worktree»: o resumo diz onde olhou e quantos clones achou
    for rig in rigs:
        try:
            names = list_wt(os.path.join(ctx["gr"], rig, "wt"))
        except Inert as e:
            res["inert"]["wt:" + rig] = "%s: %s" % e.args  # este clone não é julgado; os outros seguem, e a passada não sai LIMPO
            continue
        for name in names:
            path = os.path.join(ctx["gr"], rig, "wt", name)
            ev = {"v": 1, "ts": iso(ctx["now"]), "event": "worktree", "rig": rig, "name": name, "mode": res["mode"]}
            w["seen"] += 1
            if time.monotonic() >= ctx["deadline"]:
                dec, why, detail, facts = "kept", "deadline", "o teto de tempo acabou antes de julgar", {}
                res["partial"] = True
            else:
                dec, why, detail, facts = judge(ctx, rig, name, path)
            kb = None
            if dec == "candidate":
                dec, kb = "would_remove", tree_kb(path)
            ev.update(decision=dec, reason=why, detail=detail, kb=kb, published=facts.get("published"), sha=facts["sha"][:12] if facts else None)
            if dec == "would_remove":
                w["would_remove"] += 1
                w["kb"] += kb or 0  # kb é um MÍNIMO: o que tree_kb não mediu (None) entra em kb_unmeasured, não vira 0 calado
                w["kb_unmeasured"] += kb is None
            else:
                w["kept"][why] = w["kept"].get(why, 0) + 1
                w["unknown"] += 1 if why in UNREADABLE else 0
            log.emit(ev)


# ---- passada e resumo ----------------------------------------------------------------------------------------------------------------------------------------------------------
def positive(x):
    return isinstance(x, float) and 0 < x < math.inf


def cmd_run(a):
    if not (positive(a.min_idle_hours) and positive(a.min_idle_unpublished_hours) and positive(a.max_seconds)):
        print("mini16-janitor: --min-idle-hours, --min-idle-unpublished-hours e --max-seconds têm de ser números finitos > 0", file=sys.stderr)
        return 64
    if a.now is not None and not math.isfinite(a.now):  # com nan toda comparação de idade dá falso e o carimbo vira «velho demais»: o relatório mandaria remover o que está novo
        print("mini16-janitor: --now tem de ser um número finito", file=sys.stderr)
        return 64
    try:
        os.nice(10)
    except OSError:
        pass
    t0 = time.monotonic()
    now = a.now if a.now is not None else time.time()
    gr = os.environ.get("GT_REMOTE_GIT") or os.path.join(os.path.expanduser("~"), "gt-remote", "git")
    res = {"v": 1, "ts": iso(now), "event": "sweep", "host": socket.gethostname(), "mode": "dry-run", "result": "LIMPO", "secs": 0, "partial": False,
           "gr": gr, "rigs": 0, "worktrees": {"seen": 0, "would_remove": 0, "kept": {}, "unknown": 0, "kb": 0, "kb_unmeasured": 0},
           "free_kb_before": free_kb(), "free_kb_after": None, "inert": {}, "log_errors": 0}
    log = Log(a.state)
    ctx = {"gr": gr, "now": now, "me": os.geteuid(), "idle_h": a.min_idle_hours, "idle_unpub_h": a.min_idle_unpublished_hours, "deadline": time.monotonic() + a.max_seconds, "live": set(), "cwds": []}
    try:
        pass_worktrees(a, ctx, res, log)
    except Inert as e:
        res["inert"]["worktrees"] = "%s: %s" % e.args
    # o pior estado vence; log que não grava (nem abriu, ou o disco encheu no meio) conta como ERROS: um relatório que ninguém vai ler não pode sair como LIMPO
    states = ["LIMPO"] + (["PARCIAL"] if res["partial"] else []) + (["ERROS"] if log.errors else []) + (["NAO-CONSEGUI"] if res["inert"] else [])
    sev = max(states, key=SEVERITY.get)
    res.update(result=sev, free_kb_after=free_kb(), secs=round(time.monotonic() - t0, 1), log_errors=log.errors)
    log.emit(res)
    if log.errors > res["log_errors"] and SEVERITY[sev] < SEVERITY["ERROS"]:  # o próprio resumo não coube no log
        res.update(result="ERROS", log_errors=log.errors)
        sev = "ERROS"
    print(json.dumps(res, sort_keys=True))
    return {"LIMPO": 0, "PARCIAL": 0, "ERROS": 1}.get(sev, 2)


class Parser(argparse.ArgumentParser):
    def error(self, message):  # uso errado é 64 (o 2 é «não consegui saber» na saída do run)
        self.print_usage(sys.stderr)
        print("mini16-janitor: %s" % message, file=sys.stderr)
        sys.exit(64)


def main(argv):
    ap = Parser(prog="mini16-janitor", description="zelador de disco do mini 16 (ga-l2v26z2)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run", help="uma passada: relata o que uma limpeza tiraria do disco (esta fatia não remove nada)")
    r.add_argument("--state", default=os.path.join(os.path.expanduser("~"), "gt-remote", "janitor"))
    r.add_argument("--now", type=float, help="relógio do zelador (semente de teste)")
    r.add_argument("--min-idle-hours", type=float, default=6.0)
    r.add_argument("--min-idle-unpublished-hours", type=float, default=48.0)
    r.add_argument("--max-seconds", type=float, default=540.0)
    r.add_argument("--tmux-socket", default="gc-remote")
    r.add_argument("--tmux-bin")
    r.add_argument("--lsof-bin")
    a = ap.parse_args(argv)
    return {"run": cmd_run}[a.cmd](a)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
    except BaseException as e:  # exceção solta sairia com o rc 1 do Python, que aqui quer dizer ERROS: vira rc 70, com o rastro no stderr
        print("mini16-janitor: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        sys.exit(70)
