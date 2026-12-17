#!/usr/bin/env python3
"""mini16-janitor.py — zelador de disco do mini 16 (ga-l2v26z2). Roda NO 16, como o dono da casa, por launchd; nunca como root.
Uso: mini16-janitor.py run [--apply | --dry-run] | install [--apply]     Doc: docs/runbooks/mini16-janitor.md

Contents
  O que faz · O que NÃO faz · Como julga um worktree · Os três estados · Caches · Modo e saída · Instalar

O QUE FAZ  Duas passadas independentes, as duas só em raízes de uma lista FECHADA (nada varre a casa):
  1. WORKTREES DE SESSÃO: <GT_REMOTE_GIT>/<rig>/wt/<nome>, os que o node-remote-git.sh cria para cada sessão do provider. O stop do provider (wtclean, em gc-session-ssh) só os recolhe se o commit está no
     origin/main ou na ref worker/<nome>; o dog entrega empurrando `fix/<bead>-…`, que o wtclean não reconhece, então o worktree de quem commitou fica no disco até alguém limpar (lido no código, não medido no nó). Esta passada
     tira do disco o CHECKOUT (~80 MB por worktree segundo o runbook do gc-session-ssh, mais o que o git ignora: build, cache, .env copiado). Os COMMITS ficam no repo.git: toda remoção exige que uma ref do repo
     guarde o HEAD (o branch worker/<nome>, outro branch ou o origin), e o branch worker/<nome> só sai quando o commit dele está publicado.
  2. CACHES REGENERÁVEIS: npm (7 dias), Homebrew e pip (14), restic (30) e os pytest-N do temp do usuário (24 h), por arquivo mais velho que o prazo.
O QUE NÃO FAZ  Não toca em ~/gt (o servidor aposentado), ~/.wa-bridge, ~/.dolt, dado da WA nem em nada fora das raízes acima; não consulta bead (o nó não tem Dolt, e o atalho `bd` só existe no PATH de uma
  sessão: a prova de que nada se perde é do git, do tmux e do lsof); não busca nada na rede (GIT_NO_LAZY_FETCH=1; só lê commits e refs do repo.git); não abre sessão; não apaga transcripts nem scratchpads (não medidos).
COMO JULGA UM WORKTREE  Na ordem, o primeiro que vale mantém: link · não é pasta · dono · nome fora do formato · sessão VIVA no tmux · processo com o cwd dentro (lsof) · sem `.git` (órfã) ·
  `.git` que é pasta ou clone de OUTRO repo (foreign) · git que não lê · trava do git · rebase/merge/cherry-pick a meio · parado há menos de --min-idle-hours (6) · `git status` com alteração, arquivo novo,
  aviso ou falha · HEAD ilegível · HEAD solto que nenhuma ref guarda (a pasta seria o único lugar dele) · NÃO publicado e parado há menos de --min-idle-unpublished-hours (48). Passou: remove
  (`git worktree remove`, SEM --force: o próprio git recusa o que está sujo ou travado). Publicado = o commit está em refs/remotes/origin/* (ou refs/gt/published/*); só então o branch worker/<nome> também sai.
OS TRÊS ESTADOS  tem / não tem / não sei, e o último nunca vira o segundo. Duas famílias. (a) Leitura que vale para a passada INTEIRA (tmux, lsof, a pasta dos clones): sem resposta, a passada de worktrees
  não remove nada, o resultado é NAO-CONSEGUI (rc 2) e o motivo vai a `inert` no resumo. (b) Leitura de UM item (o git de um worktree, os carimbos dele, um diretório de cache): só aquele item fica
  (kept/<motivo>; `worktrees.unknown` conta os worktrees que o git não deixou ler; o erro de cache conta em `errors`) e a passada segue: um worktree quebrado não pode calar o zelador para sempre. O arquivo
  <state>/mode ilegível cai em dry-run, com nota em `mode_note`. Vazio de verdade (tmux «no server running», pasta dos clones ou cache ausente) é «nada a limpar» e não é erro.
CACHES  Arquivo ou link (nunca seguido) cujo max(mtime, ctime) é mais velho que o prazo da raiz; depois as pastas vazias velhas. Nunca a raiz; raiz que é link, não é pasta ou não é do usuário é pulada.
  O mtime no FUTURO conta como novo (nunca apaga). Fica no mesmo dispositivo da raiz. pytest-N: só a árvore inteira, quando o arquivo mais novo dela passa de 24 h (um teste pode estar rodando);
  `pytest-current` e arquivo solto não são tocados.
MODO E SAÍDA  Sem --apply o zelador só RELATA («would_remove»): é o primeiro dia no nó. Liga a remoção: --apply, ou o arquivo <state>/mode com a palavra exata `apply`; --dry-run vence os dois; qualquer outra
  coisa, ou o arquivo ilegível, é dry-run. Log JSONL em <state>/janitor.jsonl (um evento por worktree e por raiz de cache, mais o `sweep` com o resumo, que também sai na stdout; teto de 4 MB, vira .1).
  result: LIMPO | PARCIAL (acabou --max-seconds) | ERROS (algo não saiu) | NAO-CONSEGUI | PULADO (outra instância tem o lock). rc: 0 | 0 | 1 | 2 | 0 (64 = uso errado ou root, 70 = crash).
  Sementes de teste: --now (relógio do zelador), --tmux-bin, --lsof-bin.
INSTALAR  `install` imprime o plist; `install --apply` o grava em ~/Library/LaunchAgents e o carrega (launchctl bootout + bootstrap em gui/<uid>; MINI16_JANITOR_DOMAIN=user/<uid> troca o domínio, não testado no 16).
  O job nasce em dry-run. Recusa o script que mora num worktree de sessão."""
import argparse
import fcntl
import json
import math
import os
import plistlib
import pwd
import re
import socket
import stat
import subprocess
import sys
import tempfile
import time

LABEL = "com.gascity.mini16-janitor"
RE_RIG = re.compile(r"[a-z][a-z0-9_-]{0,40}")      # o RE_RIG do node-remote-git.sh
RE_NAME = re.compile(r"[a-z0-9][a-z0-9._-]{0,60}")  # o RE_BEAD do helper: o nome da sessão vira o nome do worktree e o do branch worker/<nome>
OP_MARKERS = ("rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "sequencer")
CACHES = (("npm", ".npm/_cacache", 7), ("brew", "Library/Caches/Homebrew", 14), ("pip", "Library/Caches/pip", 14), ("pip-xdg", ".cache/pip", 14), ("restic", "Library/Caches/restic", 30))
UNREADABLE = ("git_unreadable", "status_unreadable", "head_unreadable")  # motivos de «kept» que são «não consegui saber», não «vi e deve ficar»: contam em worktrees.unknown
PYTEST_HOURS = 24
LOG_MAX = 4 << 20
SEVERITY = {"LIMPO": 0, "PARCIAL": 1, "ERROS": 2, "NAO-CONSEGUI": 3}
ENV = dict(os.environ, LC_ALL="C", GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1")  # o status do zelador não grava o índice de ninguém, e nada aqui busca na rede


class Inert(Exception):
    """A leitura que decide não respondeu: a passada não remove nada (args: fonte, detalhe)."""


class Budget(Exception):
    """O teto de tempo da passada acabou."""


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
    """JSONL em <state>/janitor.jsonl; melhor esforço: o disco cheio é justamente quando o zelador precisa limpar, então uma falha de escrita não o para (vira `log_errors` no resumo)."""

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
    # vazio (tmux sem servidor, sem socket, ou servidor sem sessão) → conjunto vazio: o tmux respondeu que ninguém vive lá; falhou/ilegível (binário ausente, rc ≠ 0 e ≠ 1, prazo) → Inert('tmux')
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
    # vazio (a pasta dos clones não existe, ou não tem clone) → []: nada a limpar; falhou/ilegível (é arquivo, sem permissão) → Inert('clones')
    try:
        names = sorted(os.listdir(gr))
    except FileNotFoundError:
        return []
    except OSError as e:
        raise Inert("clones", "%s: %s" % (gr, e))
    rigs = []
    for n in names:
        try:
            if RE_RIG.fullmatch(n) and stat.S_ISDIR(os.lstat(os.path.join(gr, n, "repo.git")).st_mode):
                rigs.append(n)
        except OSError:
            continue  # vazio (sem repo.git) ou ilegível → não é um clone que eu prove ser nosso: a pasta é pulada e nada é limpo nela (o lado inerte)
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
    # vazio → n/a; falhou/ilegível (statvfs) → None: o resumo diz null e a limpeza segue (o número do disco não decide nada)
    for p in ("/System/Volumes/Data", os.path.expanduser("~")):
        try:
            v = os.statvfs(p)
            return v.f_bavail * v.f_frsize // 1024
        except OSError:
            continue
    return None


def tree_kb(path, limit=400000):
    # vazio → 0; falhou/ilegível (raiz sem permissão, mais de `limit` entradas) → None: o tamanho é só para o log, nunca decide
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
    # rc 0 → publicado no main; rc 1 → procura em qualquer ref do origin; falhou/ilegível (ref ausente, repo ilegível) → False: o lado inerte (portão de idade maior, branch mantido)
    rc, _, _ = git("-C", repo, "merge-base", "--is-ancestor", sha, "refs/remotes/origin/main")
    if rc == 0:
        return True
    # vazio → False (nenhuma ref do origin guarda o commit); falhou/ilegível → False
    rc, out, _ = git("-C", repo, "for-each-ref", "--contains", sha, "--count=1", "--format=%(refname)", "refs/remotes/origin", "refs/gt/published")
    return rc == 0 and out.strip() != ""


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
    age_h = (ctx["now"] - max(stamps)) / 3600.0  # mtime no futuro dá idade negativa = novo: nunca remove
    if age_h < ctx["idle_h"]:
        return "kept", "young", "%.1f h" % age_h, {}
    # vazio (nada a commitar) → limpo; falhou/ilegível (rc ≠ 0) ou aviso do git em stderr → kept/status_unreadable: «não consegui saber» nunca vira «limpo»
    rc, out, err = git("-C", path, "status", "--porcelain")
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
    if not pub and age_h < ctx["idle_unpub_h"]:
        return "kept", "young_unpublished", "%.1f h" % age_h, {}
    # o branch da sessão: vazio (rc 1, não existe) → nada a apagar; falhou/ilegível → não apaga (só o checkout sai)
    bref = "refs/heads/worker/" + name
    rc, out, _ = git("-C", repo, "rev-parse", "-q", "--verify", bref)
    bsha = out.strip() if rc == 0 and re.fullmatch(r"[0-9a-f]{40,64}", out.strip()) else None
    bpub = (pub if bsha == sha else published(repo, bsha)) if bsha else False
    return "candidate", "published" if pub else "unpublished", None, {"sha": sha, "published": pub, "bref": bref, "bsha": bsha, "bpub": bpub}


def pass_worktrees(a, ctx, res, log):
    w = res["worktrees"]
    live = read_live(a.tmux_bin or "tmux", a.tmux_socket)  # Inert sobe: sem saber quem vive, nenhum worktree é julgado
    ctx["live"] = live | {n.replace(".", "_").replace(":", "_") for n in live}
    ctx["cwds"] = read_cwds(a.lsof_bin or "lsof")
    taken = 0
    for rig in list_rigs(ctx["gr"]):
        repo = os.path.join(ctx["gr"], rig, "repo.git")
        try:
            names = list_wt(os.path.join(ctx["gr"], rig, "wt"))
        except Inert as e:
            res["inert"]["wt:" + rig] = "%s: %s" % e.args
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
                kb = tree_kb(path)
                if taken >= a.max_remove:
                    dec, why, detail = "kept", "cap", "teto de %d por passada" % a.max_remove
                else:
                    taken += 1
                    if res["mode"] != "apply":
                        dec = "would_remove"
                    else:
                        rc, _, err = git("-C", repo, "worktree", "remove", path, timeout=300)
                        if rc != 0 or os.path.lexists(path):
                            dec, why, detail = "kept", "remove_failed", (err or "rc %s" % rc).strip()[:200]
                            res["errors"] += 1
                        else:
                            dec = "removed"
                            ev["branch"] = facts["bref"] if facts["bsha"] else None
                            ev["branch_deleted"] = False
                            if facts["bsha"] and facts["bpub"]:  # só o branch PUBLICADO sai; o que não está no origin fica guardando o commit
                                rc, _, _ = git("-C", repo, "update-ref", "-d", facts["bref"], facts["bsha"])
                                ev["branch_deleted"] = rc == 0
                                w["branches_deleted"] += 1 if rc == 0 else 0
            ev.update(decision=dec, reason=why, detail=detail, kb=kb, published=facts.get("published"), sha=facts["sha"][:12] if facts else None)  # o sha é o que se recupera: o branch worker/<nome> o guarda
            if dec in ("removed", "would_remove"):
                w[dec] += 1
                w["kb"] += kb or 0
            else:
                w["kept"][why] = w["kept"].get(why, 0) + 1
                w["unknown"] += 1 if why in UNREADABLE else 0
            log.emit(ev)


# ---- caches --------------------------------------------------------------------------------------------------------------------------------------------------------------------
def check_root(root, me):
    """(lstat, None) se a raiz é pasta nossa; senão (None, motivo). vazio (ausente) → 'absent'; falhou/ilegível → 'unreadable'."""
    try:
        st = os.lstat(root)
    except FileNotFoundError:
        return None, "absent"
    except OSError:
        return None, "unreadable"
    if stat.S_ISLNK(st.st_mode):
        return None, "root_is_symlink"
    if not stat.S_ISDIR(st.st_mode):
        return None, "not_a_dir"
    if st.st_uid != me:
        return None, "not_mine"
    return st, None


def sweep_tree(root, dev, cut, apply, deadline, ev):
    """Varre `root` em FLUXO (memória por pasta, não por arquivo: um cache de npm passa de 500 mil arquivos): apaga (sem --apply, só conta) o arquivo ou link cujo max(mtime, ctime) é <= cut, e depois as
    pastas velhas que ficaram vazias, nunca a raiz. A idade de uma pasta é a lida ANTES de apagarem os filhos dela (apagar mexe no mtime). Link, mesmo para pasta, é «arquivo»: nunca se desce por ele.
    Outro dispositivo não entra. Levanta Budget quando o prazo acaba. `ev` recebe files, dirs, kb, kept_new e errors."""
    total, gone, dirs, stack = {}, {}, [], [root]  # por pasta: quantos filhos tem / quantos já saíram (ou sairiam)
    while stack:
        d = stack.pop()
        # vazio → pasta sem filhos (total 0); falhou/ilegível → total -1 («não sei»): nada dentro dela conta como vazio e a pasta nunca é removida; o erro é contado
        try:
            entries = list(os.scandir(d))  # a lista inteira ANTES de apagar: apagar durante a iteração do scandir não tem garantia
        except FileNotFoundError:
            total[d] = -1
            continue
        except OSError:
            total[d] = -1
            ev["errors"] += 1
            continue
        n = g = 0
        for e in entries:
            try:
                st = e.stat(follow_symlinks=False)
            except FileNotFoundError:
                continue
            except OSError:
                n += 1  # não li o carimbo: conta como filho que NÃO saiu, e a pasta mãe fica
                ev["errors"] += 1
                continue
            n += 1
            if stat.S_ISDIR(st.st_mode):
                if st.st_dev == dev:
                    dirs.append((e.path, st, d))
                    stack.append(e.path)
                else:
                    ev["errors"] += 1  # montagem dentro do cache: não entro nem apago, e a pasta mãe fica
                continue
            if time.monotonic() >= deadline:
                raise Budget()
            if stamp(st) > cut:  # mtime no futuro também cai aqui: novo
                ev["kept_new"] += 1
                continue
            if apply:
                try:
                    os.unlink(e.path)
                except FileNotFoundError:
                    pass
                except OSError:
                    ev["errors"] += 1
                    continue
            g += 1
            ev["files"] += 1
            ev["kb"] += st.st_blocks * 512 // 1024
        total[d], gone[d] = n, g
    for path, st, parent in reversed(dirs):  # cada pasta é achada depois da mãe: de trás para frente, os filhos antes
        if stamp(st) > cut or total.get(path, -1) != gone.get(path, 0):
            continue
        if apply:
            try:
                os.rmdir(path)
            except OSError:
                continue
        ev["dirs"] += 1
        gone[parent] = gone.get(parent, 0) + 1


def tree_newest(root, dev):
    """(o max(mtime, ctime) mais novo de TUDO na árvore, ilegíveis). Para o pytest decidir pela árvore inteira: um arquivo novo lá no fundo segura a árvore."""
    # vazio → só o carimbo da raiz; falhou/ilegível (lstat da raiz) → (None, 1): quem chama mantém a árvore; subpasta que não abre ou montagem → conta em `bad`
    try:
        newest = stamp(os.lstat(root))
    except OSError:
        return None, 1
    bad, stack = 0, [root]
    while stack:
        d = stack.pop()
        try:
            entries = list(os.scandir(d))
        except FileNotFoundError:
            continue
        except OSError:
            bad += 1
            continue
        for e in entries:
            try:
                st = e.stat(follow_symlinks=False)
            except FileNotFoundError:
                continue
            except OSError:
                bad += 1
                continue
            newest = max(newest, stamp(st))
            if stat.S_ISDIR(st.st_mode):
                if st.st_dev == dev:
                    stack.append(e.path)
                else:
                    bad += 1
    return newest, bad


def fold(c, ev):
    for k in ("files", "dirs", "kb", "kept_new", "errors"):
        c[k] += ev[k]


def sweep_root(key, root, cut, ctx, res, log, apply):
    c = res["caches"]
    ev = {"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": key, "root": root, "mode": res["mode"], "files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0}
    rst, why = check_root(root, ctx["me"])
    if rst is None:
        ev.update(decision="skipped", reason=why)
        c["skipped"][why] = c["skipped"].get(why, 0) + 1
        if why == "unreadable":
            ev["errors"] += 1
            c["errors"] += 1
        log.emit(ev)
        return
    try:
        sweep_tree(root, rst.st_dev, cut, apply, ctx["deadline"], ev)
    except Budget:
        res["partial"] = True
    ev.update(decision="removed" if apply else "would_remove", reason="old")
    fold(c, ev)
    log.emit(ev)


def sweep_pytest(ctx, res, log, apply):
    c = res["caches"]
    # vazio → n/a; falhou/ilegível (uid sem nome no sistema, sem pasta temporária utilizável) → pula a raiz do pytest com o motivo: sem o nome não sei qual pytest-of-<usuário> é o meu
    try:
        user = pwd.getpwuid(ctx["me"]).pw_name
        tmp = tempfile.gettempdir()
    except (KeyError, OSError) as e:
        c["skipped"]["unreadable"] = c["skipped"].get("unreadable", 0) + 1
        log.emit({"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": "pytest", "decision": "skipped", "reason": "unreadable", "detail": str(e)})
        return
    root = os.path.join(tmp, "pytest-of-" + user)
    ev = {"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": "pytest", "root": root, "mode": res["mode"], "files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0}
    rst, why = check_root(root, ctx["me"])
    if rst is None:
        ev.update(decision="skipped", reason=why)
        c["skipped"][why] = c["skipped"].get(why, 0) + 1
        log.emit(ev)
        return
    cut = ctx["now"] - PYTEST_HOURS * 3600
    # vazio → nenhum pytest-N; falhou/ilegível → pula a raiz inteira, com o erro contado
    try:
        names = sorted(os.listdir(root))
    except OSError:
        ev.update(decision="skipped", reason="unreadable", errors=1)
        c["errors"] += 1
        log.emit(ev)
        return
    for n in names:
        if time.monotonic() >= ctx["deadline"]:
            res["partial"] = True
            break
        path = os.path.join(root, n)
        # vazio (sumiu no meio) ou ilegível → pula: não é uma unidade que eu prove velha, e nada é apagado nela
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not re.fullmatch(r"pytest-[0-9]+", n) or not stat.S_ISDIR(st.st_mode) or st.st_uid != ctx["me"]:
            continue  # pytest-current (link), arquivo solto, dono alheio: não é unidade nossa
        newest, bad = tree_newest(path, st.st_dev)
        if newest is None or bad:  # algo que não consegui ler dentro: a árvore inteira fica
            ev["errors"] += 1
            continue
        if newest > cut:  # algo novo lá no fundo segura a árvore inteira (um teste pode estar rodando)
            ev["kept_new"] += 1
            continue
        sub = {"files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0}
        out_of_time = False
        try:
            sweep_tree(path, st.st_dev, float("inf"), apply, ctx["deadline"], sub)  # a árvore inteira já provou ser velha: tudo nela é «velho»
        except Budget:
            out_of_time = res["partial"] = True
        gone_root = False  # a pasta pytest-N em si: só sai (ou sairia, em dry-run) se a varredura terminou sem erro e a tempo
        if not sub["errors"] and not out_of_time:
            gone_root = True
            if apply:
                try:
                    os.rmdir(path)
                except OSError:
                    gone_root = False
                    sub["errors"] += 1
        ev["errors"] += sub["errors"]  # o que a varredura já apagou conta SEMPRE (passada parcial incluída): o log diz o que saiu de verdade
        ev["files"] += sub["files"]
        ev["dirs"] += sub["dirs"] + (1 if gone_root else 0)
        ev["kb"] += sub["kb"]
    ev.update(decision="removed" if apply else "would_remove", reason="old")
    fold(c, ev)
    log.emit(ev)


def pass_caches(a, ctx, res, log):
    apply = res["mode"] == "apply"
    home = os.path.expanduser("~")
    for key, rel, days in CACHES:
        if time.monotonic() >= ctx["deadline"]:
            res["partial"] = True
            return
        sweep_root(key, os.path.join(home, rel), ctx["now"] - days * 86400, ctx, res, log, apply)
    sweep_pytest(ctx, res, log, apply)


# ---- modo, lock, resumo --------------------------------------------------------------------------------------------------------------------------------------------------------
def resolve_mode(a):
    """(modo, nota). --dry-run vence tudo; --apply liga; sem flag vale o arquivo <state>/mode com a palavra EXATA `apply`. Qualquer outra coisa = dry-run."""
    if a.dry_run:
        return "dry-run", None
    if a.apply:
        return "apply", None
    # vazio (sem arquivo) → dry-run; falhou/ilegível (pasta no lugar, sem permissão, bytes inválidos) → dry-run COM nota; palavra diferente de `apply` → dry-run
    try:
        with open(os.path.join(a.state, "mode"), encoding="utf-8") as f:
            word = f.read().strip()
    except FileNotFoundError:
        return "dry-run", None
    except (OSError, UnicodeDecodeError) as e:
        return "dry-run", "mode ilegível (%s): dry-run" % type(e).__name__
    return ("apply", None) if word == "apply" else ("dry-run", None if word in ("", "dry-run") else "mode com palavra que não é «apply»: dry-run")


def positive(x):
    return isinstance(x, float) and 0 < x < math.inf


def cmd_run(a):
    if os.geteuid() == 0:
        print("mini16-janitor: não rodo como root (só apago o que é do dono da casa)", file=sys.stderr)
        return 64
    if not (positive(a.min_idle_hours) and positive(a.min_idle_unpublished_hours) and positive(a.max_seconds) and a.max_remove >= 1):
        print("mini16-janitor: --min-idle-hours, --min-idle-unpublished-hours e --max-seconds têm de ser números finitos > 0 e --max-remove um inteiro >= 1", file=sys.stderr)
        return 64
    if a.now is not None and not math.isfinite(a.now):  # com nan toda comparação de idade dá falso e o carimbo vira «velho demais»: o zelador removeria o que está novo
        print("mini16-janitor: --now tem de ser um número finito", file=sys.stderr)
        return 64
    try:
        os.nice(10)
    except OSError:
        pass
    t0 = time.monotonic()
    now = a.now if a.now is not None else time.time()
    mode, note = resolve_mode(a)
    apply = mode == "apply"
    gr = os.environ.get("GT_REMOTE_GIT") or os.path.join(os.path.expanduser("~"), "gt-remote", "git")
    res = {"v": 1, "ts": iso(now), "event": "sweep", "host": socket.gethostname(), "mode": mode, "mode_note": note, "result": "LIMPO", "secs": 0, "errors": 0, "partial": False,
           "worktrees": {"seen": 0, "removed": 0, "would_remove": 0, "kept": {}, "unknown": 0, "kb": 0, "branches_deleted": 0},
           "caches": {"files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0, "skipped": {}},
           "free_kb_before": free_kb(), "free_kb_after": None, "inert": {}, "skipped": [], "log_errors": 0}
    log = Log(a.state)
    lock = None
    if apply:
        try:  # lock tomado → PULADO; falhou ao criar/abrir o lock (disco sem inode) → segue sem lock: a limpeza é o que libera o disco
            lock = open(os.path.join(a.state, "lock"), "a")
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            res.update(result="PULADO", note="outra instância tem o lock")
            log.emit(res)
            print(json.dumps(res, sort_keys=True))
            return 0
        except OSError:
            lock = None
    ctx = {"gr": gr, "now": now, "me": os.geteuid(), "idle_h": a.min_idle_hours, "idle_unpub_h": a.min_idle_unpublished_hours, "deadline": time.monotonic() + a.max_seconds, "live": set(), "cwds": []}
    for name, fn, skip in (("worktrees", pass_worktrees, a.skip_worktrees), ("caches", pass_caches, a.skip_caches)):
        if skip:
            res["skipped"].append(name)
            continue
        try:
            fn(a, ctx, res, log)
        except Inert as e:
            res["inert"][name] = "%s: %s" % e.args
    # o pior estado vence; log que não grava (nem abriu, ou o disco encheu no meio) conta como ERROS: o que foi removido sem rastro não pode sair como LIMPO
    states = ["LIMPO"] + (["PARCIAL"] if res["partial"] else []) + (["ERROS"] if res["errors"] or res["caches"]["errors"] or log.errors else []) + (["NAO-CONSEGUI"] if res["inert"] else [])
    sev = max(states, key=SEVERITY.get)
    res.update(result=sev, free_kb_after=free_kb(), secs=round(time.monotonic() - t0, 1), log_errors=log.errors)
    log.emit(res)
    if log.errors > res["log_errors"] and SEVERITY[sev] < SEVERITY["ERROS"]:  # o próprio resumo não coube no log
        res.update(result="ERROS", log_errors=log.errors)
        sev = "ERROS"
    print(json.dumps(res, sort_keys=True))
    return {"LIMPO": 0, "PARCIAL": 0, "ERROS": 1}.get(sev, 2)


# ---- instalar ------------------------------------------------------------------------------------------------------------------------------------------------------------------
def cmd_install(a):
    script = os.path.realpath(__file__)
    home = os.path.expanduser("~")
    state = os.path.join(home, "gt-remote", "janitor")
    la = os.environ.get("MINI16_JANITOR_LAUNCHAGENTS") or os.path.join(home, "Library", "LaunchAgents")
    target = os.path.join(la, LABEL + ".plist")
    lc = os.environ.get("MINI16_JANITOR_LAUNCHCTL") or "launchctl"
    uid = os.getuid()
    domain = os.environ.get("MINI16_JANITOR_DOMAIN") or "gui/%d" % uid  # `gui/<uid>` só existe com o dono logado no console; `user/<uid>` é a saída se o 16 não o tiver (não testado no 16)
    if not re.fullmatch(r"(gui|user)/[0-9]+", domain):
        print("mini16-janitor: MINI16_JANITOR_DOMAIN tem de ser gui/<uid> ou user/<uid>: %r" % domain, file=sys.stderr)
        return 64
    plist = {"Label": LABEL, "ProgramArguments": [sys.executable, "-I", script, "run"], "StartInterval": 7200, "RunAtLoad": False, "ThrottleInterval": 300,
             "ProcessType": "Background", "LowPriorityIO": True, "Nice": 10,
             "EnvironmentVariables": {"PATH": "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin", "BEADS_DOLT_AUTO_START": "0"},
             "StandardOutPath": os.path.join(state, "launchd.out"), "StandardErrorPath": os.path.join(state, "launchd.err")}
    xml = plistlib.dumps(plist).decode("utf-8")
    if not a.apply:
        print(xml)
        print("# --apply gravaria %s e rodaria:\n#   %s bootout %s/%s\n#   %s bootstrap %s %s" % (target, lc, domain, LABEL, lc, domain, target))
        return 0
    if os.geteuid() == 0 or "/wt/" in script:
        print("mini16-janitor: recuso instalar: %s" % ("sou root" if os.geteuid() == 0 else "o script mora num worktree de sessão (%s) e some com ele; copie-o para ~/gt-remote/bin/ e instale de lá" % script), file=sys.stderr)
        return 64
    try:  # falhou (sem permissão, disco cheio) → recusa antes do launchctl; o que foi gravado fica para inspeção
        os.makedirs(la, exist_ok=True)
        os.makedirs(state, mode=0o700, exist_ok=True)
        tmp = target + ".tmp.%d" % os.getpid()
        with open(tmp, "wb") as f:
            f.write(xml.encode("utf-8"))
        os.chmod(tmp, 0o644)
        os.replace(tmp, target)
    except OSError as e:
        print("mini16-janitor: não gravei o plist: %s" % e, file=sys.stderr)
        return 3
    # bootout de job que não está carregado falha de propósito: tolerado; o bootstrap é o que vale
    run([lc, "bootout", "%s/%s" % (domain, LABEL)], 60)
    rc, out, err = run([lc, "bootstrap", domain, target], 60)
    if rc != 0:
        print("mini16-janitor: launchctl bootstrap falhou (rc %s): %s; o plist ficou em %s" % (rc, (err or out).strip()[:300], target))
        return 3
    print("instalado: %s (job %s, a cada %d s, nasce em DRY-RUN: só relata)." % (target, LABEL, plist["StartInterval"]))
    print("prova no nó: python3 -I %s run --dry-run | tail -n 1 ; depois: launchctl kickstart %s/%s" % (script, domain, LABEL))
    print("liga a remoção: echo apply > %s/mode   (desliga: apague o arquivo)" % state)
    return 0


class Parser(argparse.ArgumentParser):
    def error(self, message):  # uso errado é 64 (o 2 é «não consegui saber» na saída do run)
        self.print_usage(sys.stderr)
        print("mini16-janitor: %s" % message, file=sys.stderr)
        sys.exit(64)


def main(argv):
    ap = Parser(prog="mini16-janitor", description="zelador de disco do mini 16 (ga-l2v26z2)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run", help="uma passada (worktrees de sessão e caches)")
    r.add_argument("--apply", action="store_true", help="remove de verdade (sem isto, ou o arquivo <state>/mode `apply`, só relata)")
    r.add_argument("--dry-run", action="store_true", help="só relata; vence --apply e o arquivo de modo")
    r.add_argument("--state", default=os.path.join(os.path.expanduser("~"), "gt-remote", "janitor"))
    r.add_argument("--now", type=float, help="relógio do zelador (semente de teste)")
    r.add_argument("--min-idle-hours", type=float, default=6.0)
    r.add_argument("--min-idle-unpublished-hours", type=float, default=48.0)
    r.add_argument("--max-remove", type=int, default=25)
    r.add_argument("--max-seconds", type=float, default=540.0)
    r.add_argument("--tmux-socket", default="gc-remote")
    r.add_argument("--tmux-bin")
    r.add_argument("--lsof-bin")
    r.add_argument("--skip-worktrees", action="store_true")
    r.add_argument("--skip-caches", action="store_true")
    i = sub.add_parser("install", help="imprime o plist; com --apply o grava e carrega no launchd")
    i.add_argument("--apply", action="store_true")
    a = ap.parse_args(argv)
    return {"run": cmd_run, "install": cmd_install}[a.cmd](a)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
    except BaseException as e:  # o excepthook do apport/launchd pode girar CPU em exceção solta: sempre sai por aqui, com o rastro no stderr (o launchd o grava em <state>/launchd.err)
        print("mini16-janitor: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        sys.exit(70)
