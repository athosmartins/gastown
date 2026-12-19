#!/usr/bin/env python3
"""mini16-janitor.py — zelador de disco do mini 16 (ga-l2v26z2). Fatia 3/4: duas passadas, as duas só em raízes de uma lista FECHADA — (1) julga, worktree por worktree, o que uma limpeza tiraria do disco e, só com --apply (ou a palavra `apply` em <state>/mode), TIRA o checkout do que julgou removível; (2) o mesmo para os caches regeneráveis velhos. `install` instala o job do launchd (a cada 2 h). Nasce em dry-run.
Uso: mini16-janitor.py run [--apply | --dry-run] | install [--apply]     Doc: docs/runbooks/mini16-janitor.md

Contents
  O que faz · O que NÃO faz · Como julga um worktree · Caches · Os três estados · Modo, remoção e trava · Saída · Instalar

O QUE FAZ  (1) WORKTREES: lê os worktrees de sessão, <GT_REMOTE_GIT>/<rig>/wt/<nome> (os que o node-remote-git.sh cria para cada sessão do provider), e diz de cada um se o CHECKOUT é removível (`would_remove` em dry-run, `removed` em apply) ou fica (`kept` + motivo). (2) CACHES: ver a seção CACHES.
  O stop do provider (wtclean, em gc-session-ssh) só recolhe o worktree se o commit está no origin/main ou é o da ref da própria sessão (`worker/<nome>`) no origin; o dog entrega empurrando `fix/<bead>-…`, que o wtclean
  não reconhece, então o worktree de quem commitou fica no disco até alguém limpar (lido no código, não medido no nó). Removível = o CHECKOUT (~80 MB por worktree segundo o runbook do gc-session-ssh, mais o que o git
  ignora: build, cache). Os COMMITS ficam no repo.git: só é removível o worktree cujo HEAD uma ref do repo guarda (o branch worker/<nome>, outro branch ou o origin).
O QUE NÃO FAZ  Não remove com --force nem nada além do checkout, do branch worker/<nome> publicado e dos caches, lojas e logs da lista fechada; não toca em ~/gt (o servidor aposentado) além da pasta de logs da lista, nem em ~/.wa-bridge, ~/.dolt ou dado da WA; não consulta bead (o nó não tem Dolt, e o atalho `bd` só existe no PATH de uma sessão: a prova de que
  não se perde trabalho (commit ou alteração) é do git, do tmux e do lsof); não busca nada na rede (GIT_NO_LAZY_FETCH=1, que só vale no git ≥ 2.44: em git mais velho a variável é ignorada e a ausência de busca não está provada; a versão do git do nó não foi conferida); não abre sessão; não grava o índice de ninguém (GIT_OPTIONAL_LOCKS=0).
COMO JULGA UM WORKTREE  Na ordem, o primeiro que vale mantém: link · não é pasta · dono · nome fora do formato · sessão VIVA no tmux · processo com o cwd dentro (lsof) · sem `.git` (órfã) ·
  `.git` que é pasta (foreign) · git que não lê · worktree de OUTRO clone (foreign) · trava do git · rebase/merge/cherry-pick a meio · parado há menos de --min-idle-hours (6) · `git status` com alteração, arquivo novo,
  aviso ou falha · HEAD ilegível · HEAD solto que nenhuma ref guarda (a pasta seria o único lugar dele) · NÃO publicado e parado há menos de --min-idle-unpublished-hours (48). Passou: removível.
  Publicado = o commit está em refs/remotes/origin/* (ou refs/gt/published/*); o zelador NÃO faz fetch, vale o que o clone já tem.
CACHES  npm (~/.npm/_cacache, 7 dias), Homebrew (~/Library/Caches/Homebrew, 14), pip (~/Library/Caches/pip e ~/.cache/pip, 14), restic (~/Library/Caches/restic, 30) e os pytest-N de <temp>/pytest-of-<usuário> (24 h). Arquivo ou link (nunca seguido)
  cujo max(mtime, ctime) é mais velho que o prazo da raiz; depois as pastas velhas que ficaram vazias. Nunca a raiz; raiz que é link, não é pasta ou não é do usuário é pulada; o mtime no FUTURO conta como novo; pasta de outro dispositivo não entra.
  pytest-N: só a árvore inteira, quando o arquivo mais novo dela passa de 24 h (um teste pode estar rodando); `pytest-current`, link e arquivo solto não são tocados. Sem apply só conta (`would_remove`). Não depende de tmux nem de lsof: roda
  também quando a passada de worktrees não teve resposta. Mais um cache de arquivo solto, o `pbh` (~/.whatsapp-automation/pbh_auto_cache, 30 dias), no mesmo molde.
  LOJAS DE FERRAMENTA (30 dias): ~/Library/Caches/ms-playwright/<nome>-<n>, ~/go/pkg/mod/golang.org/toolchain@*, ~/.cache/huggingface/{hub,xet}. A UNIDADE sai inteira, e só se NADA na árvore dela foi tocado nem USADO há 30 dias (max de mtime, ctime e atime
  dos arquivos): arquivo velho solto dentro de uma instalação em uso a quebraria. O atime de pasta não conta (listar a pasta o move). As pastas só-leitura do cache de módulos do go ganham o «w» (só dentro da unidade já provada parada) para o unlink caber; se alguma não ganha, a unidade fica INTEIRA (nada é varrido) e o erro conta.
  Um token ou qualquer arquivo solto na raiz não é unidade e não é tocado. Premissa conferida no 16: o volume de dados grava atime (o chrome-headless-shell em uso tem o atime de hoje).
  LOGS MORTOS (14 dias): arquivo SOLTO em ~/shared/logs e em ~/gt/.gascity-gastown-hq/.gc/logs com nome de log (.log, .log.N, .out, .err), do dono, parado há 14 dias (max de mtime e ctime) e SEM processo com ele aberto (lsof +D da raiz, lido antes
  de apagar: lsof sem resposta = a raiz inteira é pulada, com o erro contado). Não desce em pasta, não segue link, e não toca o que não tem nome de log (.jsonl, .json, .csv, .lock, .sh, ledger e undo).
OS TRÊS ESTADOS  tem / não tem / não sei, e o último nunca vira o segundo. Duas famílias. (a) Leitura que vale para a passada INTEIRA (tmux, lsof, a pasta dos clones): sem resposta, nenhum worktree é julgado nem removido, o resultado é
  NAO-CONSEGUI (rc 2) e o motivo vai a `inert` no resumo; o `wt/` de UM clone que não abre também vai a `inert` (a passada não sai LIMPO), e os outros clones seguem. (b) Leitura de UM item (o git de um worktree, os carimbos
  dele, a releitura de tmux e lsof logo antes de remover): só aquele item fica (kept/<motivo>; `worktrees.unknown` conta os que o git ou a releitura não deixaram ler) e a passada segue: um worktree quebrado não pode calar o zelador
  para sempre. Em cache o «não sei» de um item (pasta que não abre, carimbo ilegível, raiz que o lstat não alcança, entrada do pytest que não se alcança, uid sem nome) fica como está e conta em `caches.errors`: a passada sai ERROS. Vazio de verdade (tmux «no server running», pasta dos clones que existe sem clone, `wt/` ausente, entrada que não é clone) é «nada a relatar» e não é erro; a pasta dos clones que NÃO existe é «não sei» (HOME ou GT_REMOTE_GIT errado: a passada seria LIMPO olhando para lugar nenhum).
MODO, REMOÇÃO E TRAVA  Remove só com `--apply` ou com a palavra exata `apply` em <state>/mode; `--dry-run` vence os dois; qualquer outra palavra, ou o arquivo ilegível, é dry-run (nota em `mode_note`). A remoção é `git worktree remove`
  SEM --force (o próprio git recusa o que ficou sujo ou travado depois do julgamento; o que ele ignora, build e cache, sai junto) e vem depois de RELER tmux e lsof e de REPETIR o `git status --untracked-files=all`: a sessão, o processo ou o arquivo
  novo que apareceu depois do retrato do início da passada segura o item (kept/live, in_use, dirty); o remove ainda leva `-c status.showUntrackedFiles=all`, para o gitconfig do nó não esconder arquivo novo do próprio git. O branch worker/<nome> só sai, por `update-ref -d` com o sha julgado, quando o commit dele está publicado; o não publicado fica com o commit. O evento diz o destino do branch em `branch_state`: deleted | delete_failed | kept_unpublished | kept_unknown (não sei se o origin guarda o commit) | unreadable (a leitura do branch falhou) | none (não há branch). Teto de --max-remove (25) worktrees por passada (os caches não têm teto, só o prazo): o resto fica `cap`. Remoção
  que o git recusa (ou que deixa a pasta) = ERROS e o item fica; branch publicado que não sai (a pasta já saiu) também. Em apply, trava de instância única (flock em <state>/lock; ocupado = PULADO); sem conseguir abrir o lock a limpeza segue sem ele e o resumo diz `lock_note` (sem trava o log também não gira). Recusa root (rc 64).
SAÍDA  Log JSONL em <state>/janitor.jsonl (um evento por worktree e por raiz de cache, mais o `sweep` com o resumo, que também sai na stdout; teto de 4 MB, vira .1; só quem tem a trava gira o log: o apply que a tomou, ou o dry-run que a achou livre). result: LIMPO | PARCIAL (acabou --max-seconds) | ERROS (uma remoção
  falhou, um cache não abriu ou não saiu, ou o log não gravou: a limpeza segue, mas a passada não sai LIMPO) | NAO-CONSEGUI | PULADO (outra instância tem o lock). rc: 0 | 0 | 1 | 2 | 0 (64 = uso errado ou root, 70 = crash).
  Sementes de teste: --now (relógio do zelador), --tmux-bin, --lsof-bin.
INSTALAR  `install` imprime o plist do job; `install --apply` o grava em ~/Library/LaunchAgents e o carrega (launchctl bootout + bootstrap em gui/<uid>; MINI16_JANITOR_DOMAIN=user/<uid> troca o domínio, não testado no 16). O job roda `run` SEM
  --apply: nasce em dry-run, e só remove se <state>/mode disser `apply`. Recusa (rc 64), antes de gravar ou chamar o launchctl: o domínio que não é gui/<uid> nem user/<uid> (sempre) e, com --apply, o script que mora num worktree de sessão e root.
  Falha ao gravar o plist ou o bootstrap recusado = rc 3."""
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
UNREADABLE = ("recheck_unreadable", "git_unreadable", "status_unreadable", "head_unreadable", "published_unreadable")  # motivos de «kept» que são «não consegui saber», não «vi e deve ficar»: contam em worktrees.unknown
CACHES = (("npm", ".npm/_cacache", 7), ("brew", "Library/Caches/Homebrew", 14), ("pip", "Library/Caches/pip", 14), ("pip-xdg", ".cache/pip", 14), ("restic", "Library/Caches/restic", 30),
          ("pbh", ".whatsapp-automation/pbh_auto_cache", 30))  # (chave, raiz sob o home, prazo em dias): lista FECHADA, raiz nova só com medida
PYTEST_HOURS = 24
STORE_DAYS = 30
STORES = (("playwright", "Library/Caches/ms-playwright", r"[a-z_]+-[0-9]+"), ("go-toolchain", "go/pkg/mod/golang.org", r"toolchain@.+"), ("hf", ".cache/huggingface", r"hub|xet"))  # (chave, raiz sob o home, nome da UNIDADE que mora direto na raiz): a unidade sai inteira ou não sai
LOGS = (("logs-shared", "shared/logs"), ("logs-gc", "gt/.gascity-gastown-hq/.gc/logs"))  # (chave, raiz sob o home): os logs do servidor aposentado; só arquivo solto na raiz, não desce em pasta
LOG_DAYS = 14
LOG_NAME = r"[^/]+\.(log|out|err)(\.[0-9]+)?"
LOG_MAX = 4 << 20
SEVERITY = {"LIMPO": 0, "PARCIAL": 1, "ERROS": 2, "NAO-CONSEGUI": 3}
ENV = dict(os.environ, LC_ALL="C", GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1")  # o status do zelador não grava o índice de ninguém, e nada aqui busca na rede


class Inert(Exception):
    """A leitura que decide não respondeu: o que depende dela não é julgado nem removido (args: fonte, detalhe)."""


class Budget(Exception):
    """O prazo da passada (--max-seconds) acabou no meio de uma varredura de cache."""


def run(argv, timeout):
    # vazio → (0, "", …): saída vazia com rc 0 é uma resposta, e quem chama a interpreta; falhou/ilegível (binário ausente, sem permissão, prazo estourado) → (None, "", motivo), nunca um rc 0 inventado: quem chama trata o None como «não sei»
    try:
        p = subprocess.run(argv, capture_output=True, text=True, errors="replace", timeout=timeout, env=ENV, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, "", "%s: %s" % (type(e).__name__, e)
    return p.returncode, p.stdout, p.stderr


def git(*args, timeout=60):
    return run(["git"] + list(args), timeout)


def status_all(path):
    # (rc, out, err) do `git status --porcelain --untracked-files=all` do worktree: o judge e a releitura antes do remove usam o MESMO status, que enxerga arquivo novo mesmo com status.showUntrackedFiles=no no gitconfig do nó. Quem chama trata o rc ≠ 0 como «não sei»
    return git("-C", path, "status", "--porcelain", "--untracked-files=all")


def stamp(st):
    return max(st.st_mtime, st.st_ctime)


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


class Log:
    """JSONL em <state>/janitor.jsonl; melhor esforço: uma falha de escrita não derruba o relatório (ele sai pela stdout) nem para a limpeza (o disco cheio é quando ela mais importa) e vira `log_errors` no resumo, que faz a passada sair ERROS, nunca LIMPO."""

    def __init__(self, state):
        self.errors, self.fh = 0, None
        self.path = os.path.join(state, "janitor.jsonl")
        try:  # vazio → arquivo novo; falhou (pasta sem permissão, disco cheio) → sem log, contado em log_errors. NÃO gira aqui: girar é decisão de quem tem a trava (rotate)
            os.makedirs(state, mode=0o700, exist_ok=True)
            self.fh = open(self.path, "a", encoding="utf-8")
        except OSError:
            self.errors += 1

    def rotate(self, state, held):
        """Gira o log acima de LOG_MAX para .1. Só quem tem a trava de instância gira: a instância PULADO (ou um dry-run com a trava ocupada) trocaria o arquivo debaixo de quem está gravando nele (ga-aw625jb).
        `held`: a passada já tem a trava (apply); sem ela (dry-run) toma-se a trava só para girar e solta-se logo. Devolve None, ou o motivo de não ter girado quando a trava não pôde ser lida."""
        if self.fh is None:
            return None
        # vazio (log pequeno) → nada a girar; falhou/ilegível (o tamanho não lê) → não gira, conta em errors: a passada não sai LIMPO
        try:
            if os.path.getsize(self.path) <= LOG_MAX:
                return None
        except OSError:
            self.errors += 1
            return None
        tmp = None
        if not held:
            # trava livre → toma, gira e solta; ocupada (BlockingIOError: outra instância está gravando) → não gira, é o normal e quem a tem gira na passada dela; falhou/ilegível (a trava não abre) → não gira e DIZ, porque sem a trava o log cresce sem teto
            try:
                tmp = open(os.path.join(state, "lock"), "a")
                fcntl.flock(tmp, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                tmp.close()
                return None
            except OSError as e:
                if tmp is not None:
                    tmp.close()
                return "log acima de %d MB não girado: a trava não abre (%s: %s)" % (LOG_MAX >> 20, type(e).__name__, e)
        try:  # falhou (replace ou a reabertura) → o log segue no arquivo que já tem (nenhuma linha se perde) e conta em errors
            os.replace(self.path, self.path + ".1")
            new = open(self.path, "a", encoding="utf-8")
            self.fh.close()
            self.fh = new
        except OSError:
            self.errors += 1
        finally:
            if tmp is not None:
                tmp.close()
        return None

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
    # vazio (a pasta existe e não tem clone) → []: nada a relatar; falhou/ilegível (a pasta NÃO existe — o job do launchd com outro HOME ou GT_REMOTE_GIT olha a pasta errada e não vê clone nenhum —, é arquivo, sem permissão) → Inert('clones'): nunca uma passada LIMPO com rigs=0
    try:
        names = sorted(os.listdir(gr))
    except FileNotFoundError:
        raise Inert("clones", "%s: a pasta dos clones não existe (HOME ou GT_REMOTE_GIT errado?)" % gr)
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
    # vazio → 0; falhou/ilegível (uma pasta que não abre, um OSError no MEIO da leitura dela, mais de `limit` entradas) → None: o tamanho é só para o relatório, nunca decide, e uma falha dele não derruba a passada
    total, seen, stack = 0, 0, [path]
    while stack:
        d = stack.pop()
        try:
            with os.scandir(d) as it:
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
        except OSError:
            return None
    return total // 1024


def in_use(path, cwds):
    prefixes = {path, os.path.realpath(path)}  # o lsof diz /private/var/…; o nome que o provider grava pode ser o /var/… (o macOS troca um pelo outro)
    return any(c == p or c.startswith(p + "/") for c in cwds for p in prefixes)


def read_busy(a, ctx):
    # vazio (o tmux diz que ninguém vive lá, o lsof não lista processo em worktree) → retratos sem ninguém: é o que as leituras responderam; falhou/ilegível (tmux ou lsof sem resposta) → Inert sobe: no início da passada nada é julgado, e antes de uma remoção o item fica
    live = read_live(a.tmux_bin or "tmux", a.tmux_socket)
    ctx["live"] = live | {n.replace(".", "_").replace(":", "_") for n in live}
    ctx["cwds"] = read_cwds(a.lsof_bin or "lsof")


def busy(ctx, name, path):
    """«live» (sessão no tmux com esse nome) | «in_use» (processo com o cwd dentro) | None, pelos retratos que estão em ctx."""
    if name in ctx["live"] or name.replace(".", "_").replace(":", "_") in ctx["live"]:  # o tmux troca . e : por _ no nome da sessão
        return "live"
    if in_use(path, ctx["cwds"]):
        return "in_use"
    return None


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
    why = busy(ctx, name, path)
    if why:
        return "kept", why, None, {}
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
    rc, out, err = status_all(path)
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
    # o branch da sessão, que a remoção apaga se publicado. vazio (rc 1: não existe) → bread «none», nada a apagar; falhou/ilegível (outro rc, prazo, sha ilegível) → bread «unreadable», também nada a apagar (só o checkout sai) mas o evento DIZ que não sei, não que não há
    bref = "refs/heads/worker/" + name
    rc, out, _ = git("-C", repo, "rev-parse", "-q", "--verify", bref)
    bsha = out.strip() if rc == 0 and re.fullmatch(r"[0-9a-f]{40,64}", out.strip()) else None
    bread = "ok" if bsha else ("none" if rc == 1 else "unreadable")
    bpub = (pub if bsha == sha else published(repo, bsha)) if bsha else None  # True só com o branch lido E o commit dele no origin; False (não está no origin) e None (não sei se o origin o guarda; com bsha None, `bread` diz «none» ou «unreadable») deixam o branch; o `branch_state` do evento sai de bread + bpub (remove_wt)
    return "candidate", "published" if pub else "unpublished", None, {"sha": sha, "published": pub, "bref": bref, "bsha": bsha, "bread": bread, "bpub": bpub}


def remove_wt(a, ctx, res, repo, name, path, facts, why, ev):
    """Tira do disco o CHECKOUT de um worktree que o judge liberou → (decisão, motivo, detalhe). SEM --force: o próprio git recusa o que ficou sujo ou travado depois do julgamento."""
    # vazio → retratos novos sem ninguém dentro, a remoção segue; falhou/ilegível (tmux ou lsof sem resposta agora) → kept/recheck_unreadable: não sei se ainda está parado, e o item fica
    try:
        read_busy(a, ctx)
    except Inert as e:
        return "kept", "recheck_unreadable", "%s: %s" % e.args
    now_busy = busy(ctx, name, path)
    if now_busy:
        return "kept", now_busy, "apareceu depois do julgamento"
    # vazio (nada a commitar) → a remoção segue; falhou/ilegível (rc ≠ 0, ou aviso do git em stderr) → kept/status_unreadable: não sei se está limpo, e o item fica; com alteração → kept/dirty (alguém trabalhou nele depois do julgamento: o normal, não é erro). --untracked-files=all pela mesma razão do judge: o status.showUntrackedFiles=no do gitconfig do nó faria o `git worktree remove` levar junto um arquivo novo
    rc, out, err = status_all(path)
    if rc != 0:
        return "kept", "status_unreadable", (err or "rc %s" % rc).strip()[:160]
    if out.strip():
        return "kept", "dirty", "%d caminho(s), apareceram depois do julgamento" % len([ln for ln in out.split("\n") if ln])
    if err.strip():
        return "kept", "status_unreadable", "o git avisou: %s" % err.strip()[:120]
    # o `-c status.showUntrackedFiles=all` é a rede de baixo: o arquivo que nascer entre o status acima e o remove também faz o git recusar, mesmo com showUntrackedFiles=no no gitconfig do nó (a recusa sai como remove_failed, abaixo)
    rc, _, err = git("-C", repo, "-c", "status.showUntrackedFiles=all", "worktree", "remove", path, timeout=300)
    # vazio (FileNotFoundError: a pasta não existe mais) → saiu; falhou/ilegível (rc ≠ 0, prazo estourado, a pasta ainda lá, ou um lstat que não é «ausente») → remove_failed: o item fica e a passada sai ERROS
    try:
        os.lstat(path)
        left = True
    except FileNotFoundError:
        left = False
    except OSError:
        left = True
    if rc != 0 or left:
        res["errors"] += 1
        return "kept", "remove_failed", ((err or "rc %s" % rc) if rc != 0 else "o git saiu com rc 0 e a pasta continua").strip()[:200]
    ev["branch"], ev["branch_deleted"] = facts["bref"] if facts["bsha"] else None, False
    # branch_state diz POR QUE o branch ficou (ou saiu): `branch: null` + `branch_deleted: false` valia para «sem branch», «não consegui ler o branch» e «não sei se o origin guarda o commit dele» (ga-aw625jb). none | unreadable | kept_unpublished | kept_unknown | deleted | delete_failed
    ev["branch_state"] = {"none": "none", "unreadable": "unreadable"}.get(facts["bread"], "kept_unpublished" if facts["bpub"] is False else "kept_unknown")
    if facts["bpub"] is True:  # só o branch PUBLICADO sai, e só se ainda aponta para o sha julgado (update-ref -d <ref> <sha>): o que não está no origin fica guardando o commit
        # vazio → n/a (a saída não é lida); falhou/ilegível (rc ≠ 0: o branch andou depois do julgamento, ou o git não deixou) → o branch fica, branch_state delete_failed e a passada sai ERROS
        rc, _, _ = git("-C", repo, "update-ref", "-d", facts["bref"], facts["bsha"])
        ev["branch_deleted"] = rc == 0
        ev["branch_state"] = "deleted" if rc == 0 else "delete_failed"
        res["worktrees"]["branches_deleted"] += rc == 0
        res["errors"] += rc != 0
    return "removed", why, None


def pass_worktrees(a, ctx, res, log):
    w, taken = res["worktrees"], 0
    read_busy(a, ctx)  # Inert sobe: sem saber quem vive e quem usa a pasta, nenhum worktree é julgado nem removido
    rigs = list_rigs(ctx["gr"])
    res["rigs"] = len(rigs)  # a pasta dos clones que não existe já saiu como Inert em list_rigs; a que existe e está vazia (ou é a errada) daria LIMPO com seen=0, igual a «nenhum worktree»: o resumo diz onde olhou e quantos clones achou
    for rig in rigs:
        repo = os.path.join(ctx["gr"], rig, "repo.git")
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
                if taken >= a.max_remove:  # o teto vale também em dry-run: o relatório mostra o que a passada em apply faria
                    dec, why, detail = "kept", "cap", "teto de %d por passada" % a.max_remove
                else:
                    taken, kb = taken + 1, tree_kb(path)
                    dec, why, detail = ("would_remove", why, None) if res["mode"] != "apply" else remove_wt(a, ctx, res, repo, name, path, facts, why, ev)
            ev.update(decision=dec, reason=why, detail=detail, kb=kb, published=facts.get("published"), sha=facts["sha"][:12] if facts else None)
            if dec in ("removed", "would_remove"):
                w[dec] += 1
                w["kb"] += kb or 0  # kb é um MÍNIMO: o que tree_kb não mediu (None) entra em kb_unmeasured, não vira 0 calado
                w["kb_unmeasured"] += kb is None
            else:
                w["kept"][why] = w["kept"].get(why, 0) + 1
                w["unknown"] += 1 if why in UNREADABLE else 0
            log.emit(ev)


# ---- caches --------------------------------------------------------------------------------------------------------------------------------------------------------------------
def check_root(root, me):
    """(lstat, None) se a raiz é uma pasta nossa; senão (None, motivo)."""
    # vazio (a raiz não existe) → (None, 'absent'): nada a limpar; falhou/ilegível (sem permissão, E/S) → (None, 'unreadable'): não sei se há o que limpar, a raiz é pulada e o erro conta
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
    """Varre `root` em FLUXO (memória por pasta, não por arquivo: um cache pode ter muitos arquivos): apaga (sem apply, só conta) o arquivo ou link cujo max(mtime, ctime) é <= cut, e depois as pastas velhas que ficaram
    vazias, nunca a raiz. A idade de uma pasta é a lida ANTES de apagarem os filhos dela (apagar mexe no mtime). Link, mesmo para pasta, é «arquivo»: nunca se desce por ele. Pasta de outro dispositivo não entra.
    Levanta Budget quando o prazo acaba. `ev` recebe files, dirs, kb, kept_new e errors."""
    total, gone, dirs, stack = {}, {}, [], [root]  # por pasta: quantos filhos tem / quantos já saíram (ou sairiam)
    while stack:
        d = stack.pop()
        # vazio → pasta sem filhos (total 0); falhou/ilegível → total -1 («não sei»): nada dentro dela conta como vazio e ela nunca é removida; o erro é contado (a pasta que sumiu no meio não é erro)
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
            # vazio (sumiu no meio) → não conta; falhou/ilegível (sem o carimbo) → conta como filho que NÃO saiu, e a pasta mãe fica
            try:
                st = e.stat(follow_symlinks=False)  # um link, mesmo para pasta, é «arquivo»: nunca se desce por ele
            except FileNotFoundError:
                continue
            except OSError:
                n += 1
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
                # vazio (sumiu no meio) → já saiu; falhou/ilegível (sem permissão na pasta, flag imutável) → o arquivo fica, o erro é contado e ele não entra em «saiu»
                try:
                    os.unlink(e.path)
                except FileNotFoundError:  # erro-vs-vazio: ok porque o arquivo sumir no meio é o estado que se quer; ele conta como «saiu»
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
            try:  # falhou (não está vazia: algo novo entrou, ou sem permissão) → a pasta fica, sem erro: o que importa já foi decidido arquivo por arquivo
                os.rmdir(path)
            except OSError:
                continue
        ev["dirs"] += 1
        gone[parent] = gone.get(parent, 0) + 1


def tree_newest(root, dev, used=False):
    """(o max(mtime, ctime) mais novo de TUDO na árvore, ilegíveis). Para o pytest decidir pela árvore inteira: um arquivo novo lá no fundo segura a árvore. Com `used`, o atime de cada arquivo regular também conta (o último USO:
    um navegador, uma toolchain ou um modelo instalado há 40 dias e aberto ontem não está parado); o atime de pasta não conta, porque listar a pasta (o próprio zelador) o move."""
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
            if used and stat.S_ISREG(st.st_mode):
                newest = max(newest, st.st_atime)  # vazio (volume que não grava atime: ele fica no dia da instalação) → a unidade parece sem uso; só entra na lista a raiz cujo atime foi conferido no nó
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
    # vazio → n/a; falhou/ilegível (uid sem nome no sistema, sem pasta temporária utilizável) → pula a raiz do pytest com o motivo E conta o erro: sem o nome não sei qual pytest-of-<usuário> é o meu, e a passada não olhou o pytest, então não sai LIMPO
    try:
        user = pwd.getpwuid(ctx["me"]).pw_name
        tmp = tempfile.gettempdir()
    except (KeyError, OSError) as e:
        c["skipped"]["unreadable"] = c["skipped"].get("unreadable", 0) + 1
        c["errors"] += 1
        log.emit({"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": "pytest", "decision": "skipped", "reason": "unreadable", "errors": 1, "detail": str(e)})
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
        # vazio (sumiu no meio) → pula: nada a apagar; falhou/ilegível (a pasta lista mas não deixa chegar na entrada) → pula, nada é apagado nela, e o erro é contado: não provei que ela é velha, e a passada não pode sair LIMPO
        try:
            st = os.lstat(path)
        except FileNotFoundError:
            continue
        except OSError:
            ev["errors"] += 1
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


def make_writable(root, dev):
    """Devolve o «w» das pastas de uma árvore JÁ provada velha (o cache de módulos do go é 0555, e sem «w» na pasta o unlink falha). Só pasta de verdade e do mesmo dispositivo, nunca por link. Devolve quantas não deu."""
    bad, stack = 0, [root]
    while stack:
        d = stack.pop()
        # vazio (sumiu no meio) → nada a fazer; falhou/ilegível (lstat, chmod ou listagem negados) → conta em `bad`: quem chama conta o erro e a unidade não sai pela metade
        try:
            st = os.lstat(d)
            if not stat.S_ISDIR(st.st_mode) or st.st_dev != dev:
                continue
            if not st.st_mode & 0o200:
                os.chmod(d, st.st_mode | 0o700)
            entries = list(os.scandir(d))
        except FileNotFoundError:
            continue
        except OSError:
            bad += 1
            continue
        for e in entries:
            if e.is_dir(follow_symlinks=False):
                stack.append(e.path)
    return bad


def skip_root(key, root, why, ctx, res, log):
    """Registra a raiz pulada (ausente, ilegível, link…): o mesmo evento e a mesma conta de sweep_root."""
    c = res["caches"]
    ev = {"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": key, "root": root, "mode": res["mode"], "files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0, "decision": "skipped", "reason": why}
    c["skipped"][why] = c["skipped"].get(why, 0) + 1
    if why == "unreadable":
        ev["errors"] += 1
        c["errors"] += 1
    log.emit(ev)


def sweep_stores(ctx, res, log, apply):
    """As lojas de ferramenta (navegador do playwright, toolchain do go, modelo do huggingface): a UNIDADE (pasta que mora direto na raiz) sai inteira, e só se NADA nela foi tocado nem usado há STORE_DAYS dias
    (max de mtime, ctime e atime dos arquivos da árvore toda). Arquivo velho solto dentro de uma unidade em uso quebraria a instalação, então não há decisão por arquivo."""
    home, cut = os.path.expanduser("~"), ctx["now"] - STORE_DAYS * 86400
    for key, rel, unit in STORES:
        if time.monotonic() >= ctx["deadline"]:
            res["partial"] = True
            return
        root = os.path.join(home, rel)
        rst, why = check_root(root, ctx["me"])
        if rst is None:
            skip_root(key, root, why, ctx, res, log)
            continue
        ev = {"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": key, "root": root, "mode": res["mode"], "files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0}
        # vazio → nenhuma unidade; falhou/ilegível → pula a raiz inteira, com o erro contado
        try:
            names = sorted(os.listdir(root))
        except OSError:
            skip_root(key, root, "unreadable", ctx, res, log)
            continue
        for n in names:
            if time.monotonic() >= ctx["deadline"]:
                res["partial"] = True
                break
            path = os.path.join(root, n)
            # vazio (sumiu no meio) → pula; falhou/ilegível (lista, mas não deixa chegar na entrada) → a unidade fica e o erro conta: não provei que ela está parada
            try:
                st = os.lstat(path)
            except FileNotFoundError:
                continue
            except OSError:
                ev["errors"] += 1
                continue
            if not re.fullmatch(unit, n) or not stat.S_ISDIR(st.st_mode) or st.st_uid != ctx["me"]:
                continue  # link, arquivo solto (um token do huggingface, por exemplo), dono alheio, nome fora do padrão: não é unidade nossa
            # vazio → só o carimbo da pasta da unidade (nada dentro); falhou/ilegível (algo dentro que não abre, montagem, lstat da raiz da unidade) → a unidade inteira fica e o erro conta
            newest, bad = tree_newest(path, st.st_dev, used=True)
            if newest is None or bad:
                ev["errors"] += 1
                continue
            if newest > cut:  # algo tocado ou usado dentro do prazo (ou com mtime no futuro) segura a unidade inteira
                ev["kept_new"] += 1
                continue
            sub = {"files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0}
            out_of_time = False
            if apply:
                # vazio (0: toda pasta da unidade ganhou o «w» ou já o tinha) → segue para a varredura; falhou (chmod ou listagem negados em alguma pasta) → a unidade fica INTEIRA, sem varrer, e o erro conta por pasta: varrer assim a deixaria pela metade
                bad_w = make_writable(path, st.st_dev)
                if bad_w:
                    ev["errors"] += bad_w
                    continue
            try:
                sweep_tree(path, st.st_dev, float("inf"), apply, ctx["deadline"], sub)  # a unidade inteira já provou estar parada: tudo nela é «velho»
            except Budget:
                out_of_time = res["partial"] = True
            gone_root = False  # a pasta da unidade em si: só sai (ou sairia, em dry-run) se a varredura terminou sem erro e a tempo
            if not sub["errors"] and not out_of_time:
                gone_root = True
                if apply:
                    try:  # falhou (não está vazia: algo novo entrou, ou sem permissão) → a pasta da unidade fica e o erro conta
                        os.rmdir(path)
                    except OSError:
                        gone_root = False
                        sub["errors"] += 1
            ev["errors"] += sub["errors"]  # o que a varredura já apagou conta SEMPRE: o log diz o que saiu de verdade
            ev["files"] += sub["files"]
            ev["dirs"] += sub["dirs"] + (1 if gone_root else 0)
            ev["kb"] += sub["kb"]
        ev.update(decision="removed" if apply else "would_remove", reason="idle")
        fold(res["caches"], ev)
        log.emit(ev)


def read_open(lsof_bin, root):
    """O conjunto dos caminhos (realpath) abertos por algum processo debaixo de `root`, ou None se o lsof não respondeu."""
    # vazio (rc 0 ou 1 sem saída e sem erro: nenhum processo tem arquivo ali aberto; o lsof +D sai com rc 1 mesmo achando — conferido no nó) → conjunto vazio; falhou/ilegível (binário ausente, prazo, rc fora de 0/1, qualquer linha de erro) → None: a raiz é pulada com o erro contado
    rc, out, err = run([lsof_bin, "-nP", "-Fn", "+D", root], 90)
    if rc not in (0, 1) or err.strip():
        return None
    return {os.path.realpath(ln[1:]) for ln in out.splitlines() if ln.startswith("n/")}


def sweep_logs(ctx, res, log, apply):
    """Os logs mortos do servidor aposentado: arquivo SOLTO na raiz, de nome de log (.log, .log.N, .out, .err), parado há LOG_DAYS dias (max de mtime e ctime) e sem processo com ele aberto. Não desce em pasta, não segue link e não
    toca o que não tem nome de log (ledger, undo, json, csv, .lock)."""
    home, cut = os.path.expanduser("~"), ctx["now"] - LOG_DAYS * 86400
    for key, rel in LOGS:
        if time.monotonic() >= ctx["deadline"]:
            res["partial"] = True
            return
        root = os.path.join(home, rel)
        rst, why = check_root(root, ctx["me"])
        if rst is None:
            skip_root(key, root, why, ctx, res, log)
            continue
        ev = {"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": key, "root": root, "mode": res["mode"], "files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "kept_open": 0, "errors": 0}
        # vazio → nenhum arquivo; falhou/ilegível → pula a raiz inteira, com o erro contado
        try:
            entries = list(os.scandir(root))
        except OSError:
            skip_root(key, root, "unreadable", ctx, res, log)
            continue
        opened = read_open(ctx["lsof_bin"], root)
        if opened is None:  # sem saber quem escreve ali, nenhum log sai: apagar o arquivo de um processo vivo o faz gravar no vazio
            skip_root(key, root, "unreadable", ctx, res, log)
            continue
        for e in entries:
            if time.monotonic() >= ctx["deadline"]:
                res["partial"] = True
                break
            # vazio (sumiu no meio) → pula; falhou/ilegível (sem o carimbo) → o arquivo fica e o erro conta
            try:
                st = e.stat(follow_symlinks=False)
            except FileNotFoundError:
                continue
            except OSError:
                ev["errors"] += 1
                continue
            if not stat.S_ISREG(st.st_mode) or st.st_uid != ctx["me"] or not re.fullmatch(LOG_NAME, e.name):
                continue  # pasta, link, dono alheio, nome que não é de log: não é nosso
            if stamp(st) > cut:  # mtime no futuro também cai aqui
                ev["kept_new"] += 1
                continue
            if os.path.realpath(e.path) in opened:
                ev["kept_open"] += 1
                continue
            if apply:
                # vazio (sumiu no meio) → já saiu; falhou/ilegível (sem permissão, flag imutável) → o arquivo fica, o erro conta e ele não entra em «saiu»
                try:
                    os.unlink(e.path)
                except FileNotFoundError:
                    pass
                except OSError:
                    ev["errors"] += 1
                    continue
            ev["files"] += 1
            ev["kb"] += st.st_blocks * 512 // 1024
        ev.update(decision="removed" if apply else "would_remove", reason="old")
        fold(res["caches"], ev)
        log.emit(ev)


def pass_caches(ctx, res, log):
    apply = res["mode"] == "apply"
    home = os.path.expanduser("~")
    for key, rel, days in CACHES:
        if time.monotonic() >= ctx["deadline"]:
            res["partial"] = True
            return
        sweep_root(key, os.path.join(home, rel), ctx["now"] - days * 86400, ctx, res, log, apply)
    sweep_pytest(ctx, res, log, apply)
    sweep_stores(ctx, res, log, apply)
    sweep_logs(ctx, res, log, apply)


# ---- passada e resumo ----------------------------------------------------------------------------------------------------------------------------------------------------------
def resolve_mode(a):
    """(modo, nota). --dry-run vence tudo; --apply liga; sem flag vale o arquivo <state>/mode com a palavra EXATA `apply`. Qualquer outra coisa = dry-run."""
    if a.dry_run:
        return "dry-run", None
    if a.apply:
        return "apply", None
    # vazio (sem arquivo) → dry-run; falhou/ilegível (pasta no lugar, sem permissão, bytes inválidos) → dry-run COM nota, nunca apply; palavra que não é `apply` → dry-run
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
    if os.geteuid() == 0:  # o zelador é do dono da casa; como root o teste `not_mine` (dono da pasta == quem roda) passaria a tratar como dele o que é do root: recusa antes de olhar qualquer coisa
        print("mini16-janitor: não rodo como root (só apago o que é do dono da casa)", file=sys.stderr)
        return 64
    if not (positive(a.min_idle_hours) and positive(a.min_idle_unpublished_hours) and positive(a.max_seconds) and a.max_remove >= 1):
        print("mini16-janitor: --min-idle-hours, --min-idle-unpublished-hours e --max-seconds têm de ser números finitos > 0 e --max-remove um inteiro >= 1", file=sys.stderr)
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
    mode, note = resolve_mode(a)
    res = {"v": 1, "ts": iso(now), "event": "sweep", "host": socket.gethostname(), "mode": mode, "mode_note": note, "lock_note": None, "result": "LIMPO", "secs": 0, "errors": 0, "partial": False,
           "gr": gr, "rigs": 0, "worktrees": {"seen": 0, "removed": 0, "would_remove": 0, "kept": {}, "unknown": 0, "kb": 0, "kb_unmeasured": 0, "branches_deleted": 0},
           "caches": {"files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0, "skipped": {}},
           "free_kb_before": free_kb(), "free_kb_after": None, "inert": {}, "log_errors": 0}
    log = Log(a.state)
    lock = None
    if mode == "apply":
        # vazio (lock livre) → tomado, a passada segue; ocupado (BlockingIOError) → PULADO: outra instância está removendo; falhou/ilegível (a pasta de estado não abre, disco sem inode) → segue SEM lock, porque a limpeza é o que libera o disco e o pior de duas instâncias é um remove_failed (o git recusa o segundo remove); a passada NÃO sai calada: `lock_note` no resumo diz que rodou sem trava (ga-aw625jb)
        try:
            lock = open(os.path.join(a.state, "lock"), "a")
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            res.update(result="PULADO", note="outra instância tem o lock")
            log.emit(res)
            print(json.dumps(res, sort_keys=True))
            return 0
        except OSError as e:
            if lock is not None:
                lock.close()
            lock = None
            res["lock_note"] = "apply rodou SEM a trava de instância (%s: %s): duas instâncias podem remover ao mesmo tempo e o log não gira" % (type(e).__name__, e)
    # o log só gira com a trava na mão: em apply, a que se acabou de tomar (sem ela, não gira); em dry-run, uma trava tomada só para girar (ocupada = não gira)
    if mode == "apply":
        if lock is not None:
            log.rotate(a.state, True)
    else:
        res["lock_note"] = log.rotate(a.state, False)
    ctx = {"gr": gr, "now": now, "me": os.geteuid(), "idle_h": a.min_idle_hours, "idle_unpub_h": a.min_idle_unpublished_hours, "deadline": time.monotonic() + a.max_seconds, "live": set(), "cwds": [], "lsof_bin": a.lsof_bin or "lsof"}
    try:
        pass_worktrees(a, ctx, res, log)
    except Inert as e:
        res["inert"]["worktrees"] = "%s: %s" % e.args
    pass_caches(ctx, res, log)  # independente dos worktrees: não lê tmux nem lsof, então roda também quando aquela passada ficou sem resposta (NAO-CONSEGUI)
    # o pior estado vence; remoção ou cache que falhou, ou log que não grava (nem abriu, ou o disco encheu no meio), conta como ERROS: o que não saiu, ou saiu sem rastro, não pode sair como LIMPO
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
    domain = os.environ.get("MINI16_JANITOR_DOMAIN") or "gui/%d" % os.getuid()  # `gui/<uid>` só existe com o dono logado no console; `user/<uid>` é a saída se o 16 não o tiver (não testado no 16)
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
    # vazio (rc 0) → carregado, a saída não é lida; falhou/ilegível (launchctl ausente ou sem prazo, domínio que não existe, plist recusado: rc ≠ 0 ou None) → rc 3 com a mensagem; nada fica carregado (o bootout acima já tirou o job antigo) e o plist fica gravado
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
    r = sub.add_parser("run", help="uma passada (worktrees de sessão e caches): relata o que uma limpeza tiraria do disco e, com --apply, tira")
    r.add_argument("--apply", action="store_true", help="remove de verdade (sem isto, ou a palavra `apply` em <state>/mode, só relata)")
    r.add_argument("--dry-run", action="store_true", help="só relata; vence --apply e o arquivo de modo")
    r.add_argument("--state", default=os.path.join(os.path.expanduser("~"), "gt-remote", "janitor"))
    r.add_argument("--now", type=float, help="relógio do zelador (semente de teste)")
    r.add_argument("--min-idle-hours", type=float, default=6.0)
    r.add_argument("--min-idle-unpublished-hours", type=float, default=48.0)
    r.add_argument("--max-remove", type=int, default=25, help="teto de remoções de worktree por passada (o resto fica «cap»; os caches não têm teto, só o prazo)")
    r.add_argument("--max-seconds", type=float, default=540.0)
    r.add_argument("--tmux-socket", default="gc-remote")
    r.add_argument("--tmux-bin")
    r.add_argument("--lsof-bin")
    i = sub.add_parser("install", help="imprime o plist do job; com --apply o grava em ~/Library/LaunchAgents e o carrega no launchd")
    i.add_argument("--apply", action="store_true")
    a = ap.parse_args(argv)
    return {"run": cmd_run, "install": cmd_install}[a.cmd](a)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SystemExit:
        raise
    except BaseException as e:  # exceção solta sairia com o rc 1 do Python, que aqui quer dizer ERROS: vira rc 70, com o rastro no stderr
        print("mini16-janitor: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        sys.exit(70)
