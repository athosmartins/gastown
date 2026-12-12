#!/usr/bin/env -S python3 -I
"""nightly-update.py — atualização noturna (00-06h) das 3 máquinas (mini64, mini16, MBP), com teste de fumaça e volta atrás (ga-3gh8dx7.1, fatias 1 a 5; épico ga-3gh8dx7). Python 3.9+, só biblioteca padrão.

Contents
  Por quê · O que atualiza · Como decide · Estados · Saída · Alarme · Segurança · As 3 máquinas · Env · Códigos

POR QUÊ  08/12: o MBP passou o dia parado com o Claude Code 2.1.143 e o mini estava na 2.1.339: nada mantinha as máquinas em dia. Atualiza o Claude Code, o brew (gh, git, python, bitwarden-cli, cloudflared, tailscale, jq, uv) e os pacotes npm dos servidores MCP (playwright-mcp e o browser dele, mcp-gdrive) nas três máquinas.
O QUE ATUALIZA  a lista é o MANIFEST deste arquivo (ou NU_MANIFEST, um json; o orquestrador o lê UMA vez e o manda no PAYLOAD de cada worker, nunca o caminho: o worker de outra máquina não tem o disco dele, e um `manifest` do payload que não é manifest é erro, nunca o padrão). FORA, de propósito, e o job RECUSA o manifest que os traga (NEVER, também no nome e no escopo de um item npm): beads/bd, dolt, gascity/gc, gastown (camada 2: o vigia semanal abre bead, a troca é decisão) e tmux (só com a cidade
  drenada). Fórmula ou pacote npm não instalado é `absent` (o job nunca instala o que não está lá); fórmula com `brew pin` é `pinned` (o `beads` está pinado de propósito).
COMO DECIDE  o orquestrador roda um worker (este mesmo arquivo, `--worker`; as fatias seguintes o mandam também por ssh) que, por fórmula: versão antes → candidata (igual = `current`; igual à que já reprovou = `held`) → fumaça ANTES → `brew upgrade` → versão depois →
  fumaça DEPOIS. Fumaça = comandos simples, SEM rede, que provam que a ferramenta serve (gh --version e gh auth token, bw status, python importando ssl/sqlite3...), rodados pelo caminho ABSOLUTO sob o prefixo do brew (o git/jq da Apple na frente do PATH não podem passar pelo keg); cada passo dá ok / fail / unknown (OSError e rc≠0 = fail; estouro de prazo = unknown; rc 75 = unknown também: é o passo dizendo «não deu para provar», RC_SEM_PROVA). VOLTA ATRÁS só quando a fumaça DEPOIS falha
  num passo que NÃO falhava na de ANTES (a comparação é por NOME de passo: uma quebra velha não esconde uma nova) (ou quando o comando falhou, a versão mudou e a fumaça não deu para julgar: ferramenta pela metade): se todo passo que falha depois já falhava antes o defeito não é da atualização (`broken_before`, nada é desfeito). A volta é VERIFICADA (versão == a de antes E nenhum passo novo falhando
  na fumaça da volta; fumaça sem resposta depois da volta fica gravada como «não conferida»); não bateu = `rollback_failed`, o estado mais grave. Só vira `updated` o que reúne as QUATRO provas: comando rc 0, versão depois LIDA e diferente, fumaça depois ok. Versão depois ilegível, ou rc 0 sem a
  versão ligada mudar, nunca vira bom: `kept_unknown` (comando ok, fumaça ok, versão ilegível) ou `update_failed`. `decide()` é a tabela, varrida por todas as combinações no teste. Brew: `brew unlink` + o keg
  novo vai para <Cellar>/.nu-quarantine + `brew link --overwrite` (o `brew link` liga o keg MAIS NOVO, por isso o novo sai do caminho; HOMEBREW_NO_INSTALL_CLEANUP=1 mantém o antigo). A versão reprovada vai para `holds` (state.json): a noite seguinte NÃO a reinstala
  (`held`) até sair uma versão diferente. `holds` que não é um objeto é descartado inteiro, com aviso no stderr: a noite começa sem retenções; a entrada cujo valor não é texto é descartada, com aviso (a versão que ela retinha pode voltar a ser instalada), e as legíveis continuam valendo.
  CLAUDE CODE (fatia 3): `claude update` é o comando; a candidata é `?` (só se sabe instalando: versão igual depois com fumaça ok = `current`). Fumaça = `claude --version` + UMA chamada real `claude -p` (haiku) com a chave da conta `current` do pool (gc-session-ssh, ou NU_KEY_CMD),
  entregue SÓ pela entrada padrão do worker e pela env CLAUDE_CODE_OAUTH_TOKEN da chamada: nunca argv, arquivo, log, bead ou notify (`mask()` mascara sk-ant-… no texto INTEIRO, antes de qualquer corte, em todo texto gravado; só entra chave que casa KEY_RE inteira, a mesma regra do orquestrador e do worker). Sem chave ou cota/limite da conta (QUOTA_RE) = `unknown` → `kept_unknown`, nunca ok, e a fumaça sem resposta sozinha não volta atrás: a única volta com ela é a de «ferramenta pela metade» descrita acima (igual à do brew): `claude update` com erro, versão mudada e fumaça sem resposta.
  A volta religa o symlink para <versions>/<antes> (troca atômica; sem o arquivo, `claude install <antes>`). A linha da manhã diz a versão do claude por máquina e se são iguais (só com 2 ou mais máquinas).
  A fumaça é `fail` SÓ com prova de defeito do binário (não roda: ENOENT/EACCES/ENOEXEC; morreu por sinal de falha; `--version` com rc≠0 ou sem versão; saiu 0 sem o JSON do claude); erro de API/rede/chave/cota, falta de recurso no spawn (EAGAIN, ENOMEM), SIGKILL, rc≠0 sem prova e UMA amostra sem texto são `unknown`. Versão igual depois do update com a fumaça falhando não tem o que desfazer: kept_unknown, sem volta atrás.
  RETENÇÃO: a candidata só se descobre instalando, então a noite seguinte reinstala a versão retida, vê que a versão depois É a retida e volta atrás na hora (`held`: sem chamada de modelo NELA e sem bead; a fumaça de antes e a da volta ainda chamam o modelo, na versão de antes; se a volta falhar, rollback_failed/P0).
  NPM (fatia 4): a candidata é `npm view <pacote> version`, SÓ se for mais nova que a instalada (`latest` recuado ou instalação à mão adiante nunca rebaixa); `npm install <pacote>@<candidata>` e depois os PÓS-PASSOS do item (playwright: `install chromium`), e pós-passo com erro é comando com erro. Fumaça = os passos do item, sem rede (chromium headless abre e fecha; `npm ls`), mais o servidor MCP: `initialize` + `tools/list` com pelo menos 1 ferramenta, `fail` SÓ com prova
  (não sobe, morre sem responder, responde erro ou sem ferramenta); calado até o prazo, SIGKILL e falta de recurso no spawn são `unknown`. Só é RESPOSTA a mensagem com o id esperado, sem `method` e com `result` ou `error`: o pedido do próprio servidor (ping, roots/list) leva o mesmo id e é pulado. No browser, o erro de prazo que o próprio Playwright dá ao abrir (TimeoutError; o padrão é 30 s até o Playwright 1.56, que estoura ANTES dos 90 s do prazo do passo, e 3 min na doc da main, onde o prazo do passo estoura primeiro e já era `unknown`) é `unknown` também: o snippet sai com rc 75 só no erro de nome TimeoutError; «Executable doesn't exist» e todo outro erro de abertura seguem rc 1 = `fail`. A volta é `npm install <pacote>@<antes>` (o pós-passo dela não é fatal: a fumaça depois da volta decide). Pacote JÁ em dia com pós-passo roda o pós-passo mesmo assim (o defeito real de 09/12: o mini tinha o MCP novo sem o chromium que ele pede): `updated` só com a fumaça que falhava passando E o pós-passo rc 0; a fumaça que continua falhando é `update_failed`; sem resposta, `kept_unknown`.
ESTADOS (por fórmula)  updated · current (já era a mais nova) · held · absent · pinned · would_update (--dry-run) · kept_unknown (ficou, sem prova inteira: fumaça DEPOIS sem resposta, versão depois ilegível, ou o comando saiu com erro mas a versão mudou e a fumaça passa; aparece com «?») · broken_before · update_failed (o comando falhou,
  ou saiu 0 sem a versão mudar, ou a versão depois é ilegível; a ferramenta serve, mas a atualização não está provada: conta como falha) ·
  rolled_back · rollback_failed · deadline (passou das 04:30: não começa item novo, o rebuild do engine é 04:45; a linha da manhã lista quem ficou sem rodar) · error (defeito do job nesse item, ou a linha dele não chegou do worker: nunca vira ok). Por máquina: ok · skipped_disk (< NU_MIN_FREE_GB livres) · outside_window · asleep (ssh não chega, o host dorme E o ssh deu prova de que ele não respondeu: esperado, sem bead) · unreachable (ssh não chega e o host não dorme: bead P1) · skipped_presence (MBP em uso, pausado ou presença ilegível) ·
  deadline (NENHUMA ferramenta rodou: já passava das 04:30 no 1º item) · incomplete (o worker morreu ou estourou o prazo da máquina no meio: sem a linha final; o item em curso fica dito) · error. Três estados em toda leitura: não consegui saber nunca vira «ok» nem «falhou» sem dizer qual.
SAÍDA  stdout (uma linha por ferramenta que mudou ou falhou + a linha da manhã), .gc/logs/nightly-update.jsonl (uma linha por ferramenta e uma de resumo), .gc/nightly-update/morning-line.txt e state.json (holds e beads pendentes; gravado ANTES do log e da linha: é o estado de segurança). Rodada cega (manifest recusado ou sem lista `brew`, relógio ou horário ilegível, defeito do job) = notify P4, rc 1 e a mensagem no stderr.
ALARME  rolled_back/update_failed → bead P1; rollback_failed → bead P0; máquina `unreachable`/`incomplete`/`error` → bead P1. UMA bead por rótulo nightly-update:<máquina>:<ferramenta> (a máquina inteira usa `_machine`): se já há uma não fechada, comenta nela; a bead NÃO fecha sozinha, quem a fecha é gente.
  `bd list` que falha NÃO cria (duplicata é pior que esperar a noite): a bead fica em `pending_beads` do state.json e a rodada seguinte repete; pendente torta no state.json (item sem forma, prio que não é int de 0 a 4, ou `pending_beads` que não é lista) é descartada com aviso no stderr. Notify P3 (P4 se houve rollback_failed) com a linha da manhã. broken_before, kept_unknown, held e deadline vão só para a linha da manhã, sem bead.
SEGURANÇA  o worker se recusa fora de 00:00-06:00 do relógio DA MÁQUINA (só o --force-window do operador passa). --dry-run não instala nada, não grava log, estado nem resumo (state.json torto só avisa, nunca é renomeado), não cria bead nem notify; mexe só no índice do `brew update` e no arquivo de lock.
AS 3 MÁQUINAS (fatia 5)  mini64 roda o worker local; mini16 e MBP recebem este arquivo por ssh (`python3 -I -c`: nada fica gravado lá; a chave e a config só pela entrada padrão). O PATH vem de `path_extra` do host em session-ssh.json (GC_SSH_CONFIG); entrada de `path_extra` ou de `ssh_opts` que não é texto (ou que não cabe num PATH: espaço, `;`, vazia) e lista que não é lista tornam a máquina `error` com a entrada nomeada (o provider já recusa a config por entrada ruim de `path_extra`); nada some calado. Host que começa com `-` é recusado: o ssh o leria como opção. O MBP só atualiza com presença LIVRE e não pausada (mbp-presence.sh, a mesma do offload), mesmo que a config esqueça a flag `presence_gate`. Num host que dorme (`sleeps`) o ssh que não chega é `asleep` SÓ com prova de que o host não respondeu: o prazo esgotado ou o texto `timed out`, `Timeout, server` ou `No route to host` (SLEEP_ERR). Todo outro texto (recusa de conexão com o Remote Login desligado, rede da origem fora, conexão fechada, nenhum texto) é `unreachable` com bead, e o host que RESPONDEU (NOT_SLEEP: chave recusada, host key, nome que não resolve) também, mesmo com um prazo estourado ao lado.\n  As máquinas rodam em PARALELO, cada uma com o prazo dela; uma que quebra vira `error` (bead) e não derruba as outras. Config do ssh ilegível com máquina remota pedida = rodada cega. `--only mini16,mbp` escolhe; `--report [--nights N]` mostra as noites e a sequência de noites BOAS (as 3 `ok`, o claude na mesma versão nas 3, nenhuma falha; meta 3 seguidas) e a IDADE da última noite registrada.\n  Plist: com.gascity.nightly-update (01:30); runbook: docs/runbooks/nightly-update.md. Mergeado ≠ vivo: o `launchctl bootstrap` é do Mayor.
Env: GC_CITY_PATH · GC_SSH_CONFIG · NU_MACHINES (as máquinas, como --only) · NU_SSH · NU_PRESENCE_SH · NU_OUT (estado) · NU_MANIFEST · NU_BD · NU_NOTIFY · NU_MIN_FREE_GB (10) · NU_LAST_START (04:30) · NU_MACHINE_TIMEOUT_S (5400) · NU_SMOKE_TIMEOUT_S (90) · NU_KEY_CMD (comando que imprime a chave do pool; sem ele, o provider gc-session-ssh) · de teste: NU_NOW ("AAAA-MM-DD HH:MM").
CÓDIGOS  0 rodou (ferramenta que voltou atrás NÃO muda o código: o alarme é a bead e o notify) · 1 rodada cega (--report: log ilegível ou NU_NOW torto) · 2 uso.
"""
from __future__ import annotations

import argparse
import datetime
import errno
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
MARK, KEY_RE, VER_RE = "@@NU@@ ", re.compile(r"sk-ant-[A-Za-z0-9_-]+"), re.compile(r"\d+\.\d+(?:\.\d+)*")
NPM_VER, NPM_NAME = re.compile(r"\d+\.\d+\.\d+"), re.compile(r"(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*")  # versão ESTÁVEL X.Y.Z e nome de pacote npm, sempre com fullmatch: pré-lançamento («1.0.0-beta.1») é ilegível → error, nunca um «1.0.0» tirado dele (instalaria uma versão que não existe) e nada fora do padrão vai para argv ou holds
QUOTA_RE = re.compile(r"usage limit|rate.?limit|quota|credit balance|overloaded|\b429\b|\b529\b", re.I)  # limite da CONTA, não defeito da versão: a fumaça fica `unknown`
CRASH_SIGNALS = frozenset(int(x) for x in (signal.SIGILL, signal.SIGABRT, signal.SIGBUS, signal.SIGFPE, signal.SIGSEGV))  # o binário morreu por defeito dele; SIGKILL/SIGTERM podem ser o sistema (sem memória, prazo)
BROKEN_SPAWN = frozenset({errno.ENOENT, errno.EACCES, errno.ENOEXEC})  # o spawn que prova o BINÁRIO: não está lá, não executa, não tem formato; EAGAIN/ENOMEM/EMFILE (o mini a load 56-64) são a máquina
NEVER = frozenset({"beads", "bd", "dolt", "gascity", "gc", "gastown", "tmux"})  # camada 2 (vigia semanal) e tmux (só com cidade drenada)
BD, NOTIFY = os.environ.get("NU_BD", "bd"), os.environ.get("NU_NOTIFY", "notify")
SSH = os.environ.get("NU_SSH", "ssh")
FLEET = {"mini64": "local", "mini16": "mini16", "mbp": "mbp"}  # rótulo → chave em session-ssh.json («local» = esta máquina, sem ssh); a «noite boa» do --report exige as TRÊS
PATH_OK = re.compile(r"[A-Za-z0-9_./@+-]+")  # só isto entra no PATH do comando remoto
NOT_SLEEP = re.compile(r"Permission denied|Host key verification failed|Could not resolve hostname")  # o host RESPONDEU e recusou a chave ou a host key, ou o nome não existe: config quebrada, não notebook dormindo, mesmo com um prazo estourado ao lado (um endereço que estoura e outro que chega)
SLEEP_ERR = re.compile(r"timed out|Timeout, server|No route to host")  # a ÚNICA prova de sono no texto do ssh: o host não respondeu (prazo do connect em qualquer libc, keepalive sem resposta, ARP ou roteador sem resposta); recusa de conexão (Remote Login desligado), rede da origem fora, conexão fechada e todo texto que o job não conhece NÃO provam sono
FAIL_STATUS = ("rolled_back", "rollback_failed", "update_failed")  # o que vira bead e o que o resumo conta como falha
WINDOW = (0, 6)  # hora local da máquina: [0, 6)
SMOKE_TIMEOUT_S = int(os.environ.get("NU_SMOKE_TIMEOUT_S", "90"))  # por passo de fumaça; estouro = unknown
RC_SEM_PROVA = 75  # EX_TEMPFAIL: o passo de fumaça sai com ele quando ELE diz «não deu para provar» (o prazo do Playwright para abrir o browser): unknown, como o estouro do prazo do passo; todo outro rc ≠ 0 segue fail
BREW_ENV = {"HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1"}

SMOKE_PY = "import ssl, sqlite3, json, urllib.request"
SMOKE_CHROMIUM = ("const {chromium}=require('playwright-core');(async()=>{const b=await chromium.launch({headless:true});await b.close()})()"  # o browser que o MCP pede abre e fecha: o `tools/list` é só uma lista e não o exercita (o defeito de 09/12 foi o chromium não baixado)
                  ".catch(e=>{console.error(e.message);process.exit(e.name==='TimeoutError'?" + str(RC_SEM_PROVA) + ":1)})")  # o erro de prazo do próprio Playwright ao abrir (TimeoutError; o padrão é 30 s até o Playwright 1.56 e 3 min na doc da main, contra os 90 s do prazo do passo) não prova defeito da versão: pode ser a máquina lenta na 1ª abertura do browser recém-baixado (o tempo real NÃO foi medido): sai com RC_SEM_PROVA = unknown; qualquer outro erro de abertura («Executable doesn't exist») segue rc 1 = fail
# a fumaça NÃO usa a rede (rede fora na hora da fumaça não pode virar «a atualização quebrou»): `gh auth token` lê a credencial guardada, offline; só o rc conta (com rc 0 `run_step` descarta a saída, o token, sem gravar; sem credencial ele não imprime token)
DEFAULT_MANIFEST = {
    "claude": {"bin": "~/.local/bin/claude", "versions": "~/.local/share/claude/versions"},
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
    "npm": [  # `dir`: pacote instalado numa pasta (a fumaça e os pós-passos rodam nela) · `global`: `npm -g`. `mcp`: o servidor que a fumaça conversa · `post`: o que baixa o que o pacote precisa
        {"name": "@playwright/mcp", "dir": "~/.local/share/playwright-mcp", "mcp": ["node", "node_modules/@playwright/mcp/cli.js"],
         "post": [["node", "node_modules/playwright-core/cli.js", "install", "chromium"]], "smoke": [["node", "-e", SMOKE_CHROMIUM]]},
        {"name": "@isaacphi/mcp-gdrive", "global": True, "smoke": [["npm", "ls", "-g", "--depth=0", "@isaacphi/mcp-gdrive"]]},
    ],
}


class Skip(Exception):
    """a ferramenta não entra nesta noite (status em args[0])."""


class Unreadable(Exception):
    """não consegui saber (versão, candidata, lista): vira `error`, nunca «atual» nem «ok»."""


def mask(s) -> str:
    """O texto numa linha, com a chave sk-ant-… mascarada. É a ÚNICA máscara e roda no texto INTEIRO, antes de qualquer corte: uma chave cortada ao meio perde o prefixo e o que sobra não casa mais com KEY_RE."""
    return KEY_RE.sub("sk-ant-***", " ".join(str(s).split()))


def one(s, n: int = 400) -> str:
    return mask(s)[:n]


def tail(s: str, n: int = 600) -> str:
    return mask(s)[-n:]


class R:
    """resultado de um comando: rc None = nem rodou ou estourou o prazo (nunca um rc inventado); why = "" | "timeout" | "oserror"; eno = o errno do spawn que falhou (0 = não há)."""

    def __init__(self, rc=None, out="", err="", why="", eno=0):
        self.rc, self.out, self.err, self.why, self.eno = rc, out, err, why, eno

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
        return R(None, "", f"{e.__class__.__name__}: {one(e, 100)}", "oserror", e.errno or 0)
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
    return check_manifest(man)


def manifest_of(cfg: dict) -> dict:
    """O manifest de um payload do worker (ou do `base` do orquestrador). A chave `manifest` (o dict que o orquestrador já leu e validou) vence: o `manifest_path` é caminho do disco DELE, e o worker de outra máquina (mini16, MBP por ssh) não tem esse arquivo. Vazio (sem a chave: o worker chamado à mão, quem só passa o caminho) → o arquivo do caminho, ou o padrão sem caminho; ilegível (a chave vem e o valor não é um manifest válido: null, lista, texto, item torto, ferramenta de NEVER) → ValueError, NUNCA o padrão: o padrão rodaria ferramentas que o orquestrador não pediu."""
    return check_manifest(cfg["manifest"]) if "manifest" in cfg else load_manifest(cfg.get("manifest_path", ""))


def check_manifest(man) -> dict:
    """Valida um manifest já lido (do arquivo, do padrão ou do payload): ValueError no que traz uma ferramenta de NEVER ou um item torto."""
    if not isinstance(man, dict):
        raise ValueError("manifest não é um objeto")
    brews = man.get("brew")
    if not isinstance(brews, list) or not brews:
        raise ValueError("manifest sem lista `brew` (chave errada, vazia ou torta): não é «nada a fazer», é manifest errado")
    cl = man.get("claude")  # ausente → o job não mexe no claude; torto → rodada cega (o worker não pode cair com KeyError no meio da noite)
    if cl is not None and not (isinstance(cl, dict) and all(isinstance(cl.get(k), str) and cl[k] for k in ("bin", "versions"))):
        raise ValueError("item `claude` do manifest recusado (esperava {\"bin\": ..., \"versions\": ...})")
    for it in brews:
        if not isinstance(it, dict):
            raise ValueError(f"item de brew recusado: {it!r} (não é um objeto)")
        base = str(it.get("name", "")).split("/")[-1].split("@")[0].lower()  # `homebrew/core/tmux@3` → `tmux`
        if not isinstance(it.get("smoke"), list) or not it.get("name") or base in NEVER:
            raise ValueError(f"item de brew recusado: {it.get('name')!r} (sem smoke, sem nome ou em NEVER)")
    npms = man.get("npm")  # ausente → o job não mexe em npm; torto (não é lista, item sem forma) → rodada cega, como o `claude`: o worker não pode cair com TypeError no meio da noite
    if npms is not None and not isinstance(npms, list):
        raise ValueError("`npm` do manifest recusado (esperava uma lista de itens)")
    for it in npms or []:
        nm = it.get("name") if isinstance(it, dict) else None
        if not (isinstance(nm, str) and NPM_NAME.fullmatch(nm) and not NEVER.intersection(re.split(r"[@/]", nm)) and bool(it.get("dir")) != bool(it.get("global")) and isinstance(it.get("dir", ""), str)
                and argvs(it.get("smoke")) and argvs(it.get("post", [])) and argvs([it["mcp"]] if "mcp" in it else [])):
            raise ValueError(f"item de npm recusado: {nm!r} (nome fora do padrão npm ou em NEVER, `dir` e `global` juntos ou nenhum, ou smoke/post/mcp que não são comandos)")
    return man


def argvs(x) -> bool:
    """x é uma lista de comandos, cada um uma lista não vazia de textos não vazios: um texto solto no lugar do comando viraria um Popen em cima da string."""
    return isinstance(x, list) and all(isinstance(a, list) and a and all(isinstance(w, str) and w for w in a) for a in x)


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
    if r.rc == RC_SEM_PROVA:  # rc 75 (o passo diz «não deu para provar») → unknown, com o texto dele; qualquer outro rc ≠ 0 → fail (sem rc = não rodou ou prazo: já saiu acima)
        return "unknown", f"{argv[0]}: sem prova (rc {r.rc}): {tail(r.text, 200)}"
    return ("ok", "") if r.rc == 0 else ("fail", f"{' '.join(argv[:3])}: rc {r.rc}: {tail(r.text, 200)}")


def mcp_tools(argv: list, cwd: str = None, timeout: int = SMOKE_TIMEOUT_S) -> tuple:
    """Fumaça de servidor MCP por stdio: `initialize` + `tools/list` com pelo menos 1 ferramenta. (estado, motivo). `fail` SÓ com prova de defeito do servidor: não sobe (ENOENT/EACCES/ENOEXEC), morre sem responder (saiu sozinho ou por sinal de falha), responde com erro ou responde sem ferramenta. Calado até o prazo (o mini a load 56-64 pode só estar lento), falta de recurso no spawn e SIGKILL/SIGTERM são `unknown`: a máquina, não a versão. Só é resposta a mensagem com o id esperado, sem `method` e com `result` ou `error`: o pedido do próprio servidor (ping, roots/list) leva o mesmo id e é pulado."""
    with tempfile.TemporaryFile() as errf:  # o stderr do servidor vai para um arquivo: um cano cheio travaria a conversa, e o fim dele diz por que o servidor morreu
        try:
            p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errf, cwd=cwd, start_new_session=True)
        except OSError as e:
            return ("fail" if e.errno in BROKEN_SPAWN else "unknown"), f"servidor MCP não sobe ({e.__class__.__name__})"
        buf, end = b"", time.monotonic() + timeout

        def send(msg: dict) -> None:
            try:
                p.stdin.write((json.dumps(msg) + "\n").encode())
                p.stdin.flush()
            except OSError:  # cano quebrado: o servidor já fechou a entrada e morreu; o recv() seguinte vê a saída fechar
                pass

        def recv(n: int):
            """dict = a resposta de id `n` · "calado" = nada até o prazo · "morreu" = a saída do servidor fechou."""
            nonlocal buf
            while True:
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    try:
                        m = json.loads(line)
                    except ValueError:
                        continue  # vazio/ilegível (linha de log do servidor, não é resposta) → pula a linha
                    # resposta = id `n`, SEM `method` e com `result` ou `error`: o PEDIDO do servidor (ping, roots/list) leva o mesmo id e não responde nada, e uma linha só com o id também não; vazio/torto (tem `method`, ou nem `result` nem `error`) → pula a linha: a resposta de verdade ainda pode vir, e se não vier o fim é «calado» (unknown), nunca fail sem prova
                    if isinstance(m, dict) and m.get("id") == n and "method" not in m and ("result" in m or "error" in m):
                        return m
                left = end - time.monotonic()
                if left <= 0:
                    return "calado"
                if select.select([p.stdout], [], [], min(left, 1.0))[0]:
                    chunk = os.read(p.stdout.fileno(), 65536)
                    if not chunk:
                        return "morreu"
                    buf += chunk

        def gone(why: str) -> tuple:
            """(estado, motivo) de uma resposta que não veio."""
            if why == "calado":
                return "unknown", f"servidor MCP calado por {timeout}s (a máquina pode estar lenta: não prova defeito da versão)"
            try:
                rc = p.wait(timeout=10)
            except subprocess.TimeoutExpired:
                return "unknown", "servidor MCP fechou a saída mas segue vivo"
            errf.seek(0)
            txt = tail(errf.read().decode("utf-8", "replace"), 160)  # vazio (o servidor não escreveu nada) → texto vazio; falhou (o arquivo não lê) → o OSError sobe e o item vira `error`, nunca um `fail` sem prova
            if rc < 0 and -rc not in CRASH_SIGNALS:
                return "unknown", f"servidor MCP morto pelo sinal {-rc} (pode ser o sistema, não a versão)"
            return "fail", f"servidor MCP morreu sem responder (rc {rc}): {txt}"

        try:
            init = {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "nightly-update", "version": "1"}}}
            for n, msgs in ((1, [init]), (2, [{"jsonrpc": "2.0", "method": "notifications/initialized"}, {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}])):
                for x in msgs:
                    send(x)
                m = recv(n)
                if not isinstance(m, dict):
                    return gone(m)
                if m.get("error") is not None:
                    return "fail", f"servidor MCP respondeu erro ao {'initialize' if n == 1 else 'tools/list'}: {one(m['error'], 120)}"
            res = m.get("result")
            tools = res.get("tools") if isinstance(res, dict) else None  # vazio ([]) e ilegível (sem `result`, ou `tools` que não é lista) → fail: o servidor RESPONDEU e não tem o que a fumaça pede
            return ("ok", f"{len(tools)} ferramenta(s)") if isinstance(tools, list) and tools else ("fail", "servidor MCP respondeu ao tools/list sem nenhuma ferramenta")
        finally:
            if p.poll() is None:  # só mata quem ainda vive: o pid de quem já foi recolhido pode ser de outro processo
                kill_tree(p.pid)
            for f in (p.stdin, p.stdout):
                try:
                    f.close()
                except OSError:  # a entrada com cano quebrado reclama ao descarregar
                    pass
            try:
                p.wait(timeout=10)
            except subprocess.TimeoutExpired:
                pass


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
    def has_refresh(self) -> bool: return False  # só o pacote npm com pós-passo tem o que rodar com a versão já em dia
    def refresh(self) -> tuple: raise NotImplementedError  # (ok, saída) dos pós-passos


class ClaudeTool(Tool):
    kind = "claude"

    def __init__(self, ctx: dict):
        super().__init__("claude", ctx)
        spec = ctx["manifest"]["claude"]
        self.bin, self.vdir = home(spec["bin"]), home(spec["versions"])

    def present(self) -> bool:
        return os.path.lexists(self.bin)  # symlink quebrado existe: vazio = «ausente»; falhou (aponta para o nada) → version() levanta Unreadable e o item vira error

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

    def _ran(self, r: R, what: str, secs: int):
        """None = o processo rodou até o fim (quem chamou lê rc e saída). Senão (estado, motivo) de quem NÃO rodou: só ENOENT/EACCES/ENOEXEC no spawn e sinal de falha (CRASH_SIGNALS) provam defeito do BINÁRIO (`fail`); prazo, falta de recurso no spawn (EAGAIN, ENOMEM, EMFILE) e SIGKILL/SIGTERM podem ser a máquina (`unknown`)."""
        if r.why == "timeout":
            return "unknown", f"{what} sem resposta em {secs}s"
        if r.why == "oserror":
            return ("fail" if r.eno in BROKEN_SPAWN else "unknown"), f"{what} não rodou ({tail(r.err, 120)})"
        if r.rc is not None and r.rc < 0:
            if -r.rc in CRASH_SIGNALS:
                return "fail", f"{what} morreu pelo sinal {-r.rc}: {tail(r.text, 120)}"
            return "unknown", f"{what} foi morto pelo sinal {-r.rc} (pode ser o sistema, não a versão)"
        return None

    def smoke(self) -> tuple:
        """(estado, motivo, NOMES dos passos que falharam), o mesmo contrato do brew: a comparação antes × depois é por NOME de passo (`claude --version`, `claude -p`), então uma quebra velha não esconde uma nova. Só `fail` nomeia passo; ok e unknown devolvem o conjunto vazio."""
        self._step = ""
        st, why = self._smoke()
        return st, why, frozenset({self._step}) if st == "fail" and self._step else frozenset()

    def _smoke(self) -> tuple:
        """ok · fail · unknown. `fail` SÓ com prova de defeito do BINÁRIO: não roda (ENOENT/EACCES/ENOEXEC), morre por sinal de falha, `--version` com rc≠0 ou sem versão, saiu 0 sem o JSON do claude. Todo o resto é `unknown`: prazo, falta de recurso no spawn, SIGKILL/SIGTERM, erro de modelo (API 5xx, rede, chave, cota, proxy) e UMA amostra sem texto (o haiku pode devolver vazio ou recusar) não dizem nada da versão."""
        self._step = "claude --version"
        r = sh([self.bin, "--version"], timeout=60)
        died = self._ran(r, "claude --version", 60)
        if died:
            return died
        if r.rc != 0 or ver_of(r.out) is None:
            return "fail", f"claude --version: rc {r.rc} {tail(r.text, 120)}"
        key = self.ctx.get("key")
        if not key:
            return "unknown", "sem chave do pool: chamada real não feita"
        self._step = "claude -p"
        with tempfile.TemporaryDirectory(prefix="nu-claude-") as d:
            env = dict(os.environ, CLAUDE_CODE_OAUTH_TOKEN=key)
            r = sh([self.bin, "-p", "Responda apenas: OK", "--model", "haiku", "--output-format", "json", "--no-session-persistence", "--setting-sources", "local"],
                   timeout=150, cwd=d, env=env)
        died = self._ran(r, "a chamada de modelo", 150)
        if died:
            return died
        try:
            j = json.loads(r.out)
        except ValueError:
            j = None
        if r.rc == 0 and not isinstance(j, dict):
            return "fail", f"saiu 0 mas a saída não é o JSON do claude: {tail(r.text, 120)}"
        if r.rc == 0 and not j.get("is_error"):
            res = j.get("result")  # vazio (sem o campo, "" ou null) → unknown; falhou/ilegível (não é texto: número, lista) → unknown também, nunca `ok`: str(None) é «None», que é truthy
            return ("ok", "") if isinstance(res, str) and res.strip() else ("unknown", "a API respondeu e o claude não devolveu texto (uma amostra sem texto não prova defeito: recusa ou completion vazia)")
        why = str(j.get("result", "")) if isinstance(j, dict) and j.get("is_error") else r.text  # a cota só se procura no texto do ERRO, nunca num sucesso (429 num campo numérico)
        if QUOTA_RE.search(why):
            return "unknown", "cota/limite da conta (não é da versão): " + tail(why, 100)
        return "unknown", f"a chamada de modelo não completou (API, rede ou chave: não dá para culpar a versão; rc {r.rc}): {tail(r.text, 120)}"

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


class NpmTool(Tool):
    kind = "npm"

    def __init__(self, item: dict, ctx: dict):
        super().__init__(item["name"], ctx)
        self.item = item
        self.dir = home(item["dir"]) if item.get("dir") else None  # None = pacote global (`npm -g`)

    def _npm(self, args: list, timeout: int = 600) -> R:
        return sh(["npm"] + args, timeout=timeout, cwd=self.dir)

    def _pkg_json(self) -> str:
        return os.path.join(self.dir, "node_modules", self.name, "package.json")

    def _deps(self) -> dict:
        # vazio (rc 0 sem `dependencies`) → {} (nenhum pacote global); falhou/ilegível (npm que não roda, saída que não é um objeto JSON, rc≠0 sem `dependencies`: o `{"error": …}` de um npm que falhou) → Unreadable: o item vira error, nunca «ausente». rc≠0 COM `dependencies` é o `npm ls` que acha problema na árvore (peer faltando) e imprime o JSON bom: vale.
        r = self._npm(["ls", "-g", "--depth=0", "--json"], 120)
        try:
            deps = json.loads(r.out).get("dependencies", {} if r.rc == 0 else None)
        except (ValueError, AttributeError):
            deps = None
        if not isinstance(deps, dict):
            raise Unreadable(f"npm ls -g ilegível (rc {r.rc})")
        return deps

    def present(self) -> bool:
        if not self.dir:
            return self.name in self._deps()
        # vazio (sem package.json: não instalado) → False; falhou/ilegível (sem permissão, caminho torto) → Unreadable: error, nunca «ausente»
        try:
            os.stat(self._pkg_json())
            return True
        except (FileNotFoundError, NotADirectoryError):
            return False
        except OSError as e:
            raise Unreadable(f"{self.name} ilegível: {e.__class__.__name__} ao procurar o pacote em {self.dir}")

    def version(self) -> str:
        # vazio (sem `version`) e falhou/ilegível (package.json que não abre ou não é JSON, versão fora do padrão) → Unreadable: o item vira error, nunca «atual»
        if self.dir:
            try:
                with open(self._pkg_json()) as f:
                    v = json.load(f).get("version")
            except (OSError, ValueError, AttributeError):
                v = None
        else:
            d = self._deps().get(self.name)
            v = d.get("version") if isinstance(d, dict) else None
        if not isinstance(v, str) or not NPM_VER.fullmatch(v):
            raise Unreadable(f"versão de {self.name} ilegível")
        return v

    def candidate(self):
        # vazio/falhou/ilegível (npm view sem versão: rede fora, pacote sumido, saída que não é só uma versão) → Unreadable: error, nunca «já é a mais nova»
        r = self._npm(["view", self.name, "version"], 120)
        v = r.out.strip() if r.rc == 0 else ""
        if not NPM_VER.fullmatch(v):
            raise Unreadable(f"npm view {self.name} ilegível (rc {r.rc})")
        num = lambda s: tuple(int(x) for x in s.split("."))  # noqa: E731
        return v if num(v) > num(self.version()) else None  # nunca rebaixa: `latest` recuado ou instalação à mão adiante é «nada mais novo»

    def _install(self, ver: str) -> R:
        return self._npm(["install"] + ([] if self.dir else ["-g"]) + [f"{self.name}@{ver}", "--no-audit", "--no-fund"])

    def _post(self) -> tuple:
        """os pós-passos do item, em ordem: (ok, saída do que falhou). Vazio (item sem `post`) → (True, "")."""
        for cmd in self.item.get("post") or []:
            p = sh(cmd, timeout=900, cwd=self.dir)
            if p.rc != 0:
                return False, "pós-passo falhou: " + tail(p.text)
        return True, ""

    def upgrade(self) -> tuple:
        r = self._install(self.cand)
        return self._post() if r.rc == 0 else (False, tail(r.text))

    def has_refresh(self) -> bool:
        return bool(self.item.get("post"))

    def refresh(self) -> tuple:
        return self._post()

    def smoke(self) -> tuple:
        # vazio (item sem `smoke` nem `mcp`) → judge([]) = unknown: sem passo não há prova, nunca `ok`; falhou → o passo que falha entra nos NOMES, como no brew (a comparação antes × depois é por nome)
        steps = self.item.get("smoke") or []
        rs = [run_step(s, cwd=self.dir, timeout=SMOKE_TIMEOUT_S) for s in steps]
        names = [" ".join(s) for s in steps]
        if self.item.get("mcp"):
            rs.append(mcp_tools(self.item["mcp"], cwd=self.dir))
            names.append("mcp tools/list")
        st, why = judge(rs)
        return st, why, frozenset(n for n, r in zip(names, rs) if r[0] == "fail")

    def rollback(self, before: str, after: str) -> str:
        r = self._install(before)
        if r.rc != 0:
            return f"npm install {self.name}@{before} falhou: {tail(r.text, 160)}"
        self._post()  # o pós-passo da volta (baixar o browser da versão antiga, em geral já baixado) NÃO é fatal: a fumaça depois da volta decide
        return ""


# ---------------------------------------------------------------- um item: antes → atualiza → depois → decide
def decide(ok: bool, before: str, after: str, cand: str, sb: str, sa: str, new_fail: bool = False) -> tuple:
    """(ação, motivo) depois de um `upgrade`. ok = o comando saiu 0 · after "" = versão depois ILEGÍVEL · cand "?" = a candidata só se descobre instalando · sb/sa = fumaça antes/depois (ok·fail·unknown) · new_fail = algum passo que falha depois NÃO falhava antes (só pesa com sa == fail; omitido = nenhum).
    ação ∈ updated · current · update_failed · kept_unknown · broken_before · rollback. Só `updated` reúne as quatro provas (comando 0, versão lida E diferente, fumaça depois ok); tabela completa varrida no teste."""
    changed = bool(after) and after != before
    if sa == "fail":  # fumaça quebrada: a versão ter mudado ou não, e o comando ter saído 0 ou não, não absolve
        if sb == "fail" and not new_fail:  # broken_before só se TODO passo que falha depois já falhava antes
            return "broken_before", ""
        if cand == "?" and after == before:  # claude: candidata «?» e versão igual = nada foi instalado, não há o que desfazer (voltar para a mesma versão só inventaria um rollback_failed)
            return "kept_unknown", "a versão não mudou (nada foi instalado) e a fumaça passou a falhar: não é da atualização, sem volta atrás"
        return "rollback", ""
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


def refresh(tool: Tool, row: dict) -> None:
    """Pacote JÁ na versão mais nova com pós-passo (npm: baixar o browser que a fumaça pede): roda o pós-passo e confere. `row` chega `current` e só muda com prova: `updated` (a fumaça que FALHAVA passa E o pós-passo saiu 0), `update_failed` (a fumaça segue falhando depois do pós-passo), `kept_unknown` (sem como julgar: fumaça sem resposta depois, ou passa mas o pós-passo saiu com erro). A versão não mudou: não há volta atrás."""
    sb, why_b, _ = tool.smoke()
    ok, out = tool.refresh()
    sa, why_a, _ = tool.smoke()
    row["smoke_before"], row["smoke_after"] = sb, sa
    if sa == "fail":
        row["status"], row["detail"] = "update_failed", f"a fumaça segue falhando depois do pós-passo: {one(why_a, 200)}" + ("" if ok else f" · {out}")
    elif sa != "ok":
        row["status"], row["detail"] = "kept_unknown", f"fumaça depois do pós-passo sem resposta: {one(why_a, 200)}" + ("" if ok else f" · {out}")
    elif sb == "fail":
        row["status"], row["detail"] = ("updated", f"pós-passo instalou o que faltava: a fumaça que falhava ({one(why_b, 100)}) passa") if ok else ("kept_unknown", f"a fumaça que falhava passa, mas {out}: ficou, sem prova de instalação inteira")
    elif not ok:
        row["detail"] = f"{out} (a fumaça passa: nada a fazer)"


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
            if not dry and tool.has_refresh():  # em dia, mas o browser do pacote pode faltar (09/12: o mini tinha o playwright-mcp novo sem o chromium que ele pede)
                refresh(tool, row)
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
        held = cand == "?" and bool(after) and after != before and holds.get(f"{host}:{tool.name}") == after  # claude: a candidata só se descobre instalando; se é a que já reprovou, volta atrás na hora (sem chamada de modelo nela e sem bead, salvo se a volta falhar: aí é rollback_failed)
        sa, why_a, fa = ("", "", frozenset()) if held else tool.smoke()
        row["smoke_after"] = sa
        act, why = ("rollback", "") if held else decide(ok, before, after, cand, sb, sa, bool(fa - fb))
        if act == "rollback":  # a nova versão não serve (ou o comando deixou a ferramenta pela metade) e a anterior servia ou não se sabia: volta atrás e CONFERE
            bad = after if after and after != before else cand  # versão igual à de antes: o que reprovou é a candidata (e o que ela puxou), não a instalada
            row["bad_version"] = bad if bad != "?" else ""
            why_fail = f"{after} já reprovou nesta máquina (retida): volta atrás na hora" if held else one(why_a if sa != "ok" else out, 300)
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
            row["status"] = "rollback_failed" if err else "held" if held else "rolled_back"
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
    key = (sys.stdin.readline() or "").strip()  # 1ª linha: a chave do pool (só por aqui: nunca argv/arquivo/log); a 2ª é a configuração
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
        man = manifest_of(cfg)
    except ValueError as e:
        emit({"machine": True, "status": "error", "detail": one(e, 200)})
        return 1
    ctx: dict = {"manifest": man, "key": key if KEY_RE.fullmatch(key) else ""}  # vazio → sem chamada real (fumaça `unknown`); falhou/ilegível (não é sk-ant-…) → o mesmo, nunca «chave boa»
    holds = cfg.get("holds") or {}
    tools: list = [ClaudeTool(ctx)] if man.get("claude") else []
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
    tools += [NpmTool(i, ctx) for i in man.get("npm") or []]  # vazio (sem a chave) → nenhum item npm; torto já foi recusado em load_manifest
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
def load_mod(path: str, name: str):
    loader = importlib.machinery.SourceFileLoader(name, path)
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(mod)
    return mod


def pool_key():
    """(chave, motivo). vazio (nenhum host com claude_account) → sem chave, a fumaça do claude fica `unknown`; falhou/ilegível (cofre fechado, conta sem item, config de host recusada, chave fora de KEY_RE) → o mesmo, NUNCA «chave boa». O texto do provider não traz a chave."""
    cmd = os.environ.get("NU_KEY_CMD")
    if cmd:
        r = sh(shlex.split(cmd), timeout=30)
        k = r.out.strip()
        # vazio (saiu 0 sem imprimir chave) e ilegível (imprimiu algo que não é sk-ant-… inteiro) → sem chave, e o motivo diz que o comando SAIU 0 sem chave («rc 0» parece sucesso e esconde a causa); falhou (rc≠0, não rodou, prazo) → sem chave, o motivo é o rc
        if r.rc == 0 and KEY_RE.fullmatch(k):
            return k, ""
        return "", (f"NU_KEY_CMD rc {r.rc}" if r.rc != 0 else "NU_KEY_CMD saiu 0 mas não imprimiu uma chave sk-ant-[A-Za-z0-9_-]+ inteira")
    try:
        mod = load_mod(os.path.join(HERE, "gc-session-ssh"), "gc_session_ssh")
        raw = mod.load_config()[2]
        bad = []  # hosts cuja config o provider recusou: nenhum → «nenhum host segue o pool» é fato; algum → não sei se o que falhou era o do pool
        for h in sorted(raw.get("hosts") or {}):
            try:
                cfg = mod.Cfg(h)
            except mod.Fail as e:
                bad.append(f"{h}: {one(e, 100)}")
                continue
            if cfg.acct:
                k = mod.acct_key(cfg, mod.acct_email(cfg))
                # vazio/ilegível → o provider levanta e o `except` de fora vira «sem chave»; fora do formato → sem chave e o motivo: o worker e a máscara só cobrem KEY_RE inteira, e uma chave que eles recusariam não pode parecer «chave boa» aqui (a linha da manhã calaria)
                return (k, "") if KEY_RE.fullmatch(k) else ("", "chave do pool fora do formato sk-ant-[A-Za-z0-9_-]+ (a máscara não a cobriria inteira)")
        return "", ("não sei se algum host segue o pool: o provider recusou a config de " + "; ".join(bad) if bad else "nenhum host da config segue o pool (claude_account)")
    except (Exception, SystemExit) as e:  # noqa: BLE001 — Fail, NoKey, SystemExit do provider: tudo é «sem chave» (SystemExit não é Exception: sem o par, um sys.exit do provider derrubaria o orquestrador)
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


def ssh_worker(hostkey: str, raw: dict, payload: bytes, res: dict):
    """O R do ssh que rodou o worker em `hostkey` (o script vai no comando, `python3 -I -c`: nada fica gravado lá; a chave e a config vão SÓ pela entrada padrão), ou None com `res` preenchido: a máquina não rodou (error · skipped_presence · asleep · unreachable)."""
    h = (raw.get("hosts") or {}).get(hostkey)
    # vazio/ilegível (host ausente, `ssh` que não é nome de host, ou que começa com «-»: o ssh o leria como OPÇÃO, não como destino) → error: nunca «ok» e nunca «dormindo»
    if not isinstance(h, dict) or not isinstance(h.get("ssh"), str) or not re.fullmatch(r"[A-Za-z0-9._@][A-Za-z0-9._@-]*", h["ssh"]):
        res.update(state="error", detail=f"host {hostkey!r} ausente ou torto em session-ssh.json")
        return None

    def strs(k: str, ok=None) -> tuple:
        """(aceitas, defeitos) da lista `k` do host; `ok` (um padrão) filtra o texto. vazio (sem a chave, ou null) → ([], []): sem entradas, sem defeito; ilegível (não é lista, ou um elemento que não é texto ou que `ok` recusa) → um defeito que NOMEIA o valor: o provider recusa a config por entrada ruim de `path_extra` (e converte um `ssh_opts` que não é texto com `str()`, o que o job não faz: `-p 2222` com o número viraria `-p` engolindo o host), e calar aqui mudaria o PATH ou o ssh da máquina sem ninguém saber."""
        v = h.get(k)
        if v is None:
            return [], []
        if not isinstance(v, list):
            return [], [f"{k} não é uma lista ({one(repr(v), 40)})"]

        def fit(x) -> bool:
            return isinstance(x, str) and (ok is None or ok.fullmatch(x) is not None)
        return [x for x in v if fit(x)], [f"{k}: entrada recusada {one(repr(x), 40)}" for x in v if not fit(x)]

    extra, bad = strs("path_extra", PATH_OK)
    extra_opts, bad_opts = strs("ssh_opts")
    if bad + bad_opts:  # defeito de config do host: a máquina não roda (o PATH ou o ssh dela mudaria calado); `error` com bead e as outras seguem
        res.update(state="error", detail=f"host {hostkey!r} em session-ssh.json: " + "; ".join(bad + bad_opts))
        return None
    opts = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=6"] + extra_opts

    def down(r: R):  # ssh que não chegou (rc 255, ou None = prazo): host que dorme é esperado e host que não dorme é `unreachable` (bead); o spawn que nem rodou aqui é defeito do JOB
        if r.why == "oserror":
            res.update(state="error", detail=f"não consegui rodar o ssh: {one(r.err, 120)}")
        else:
            # vazio (rc 255 sem texto) → unreachable: sem texto não há prova de sono; prazo esgotado (rc None) ou texto de «não respondeu» (SLEEP_ERR) → asleep, SALVO se o host respondeu (NOT_SLEEP: chave recusada, host key, nome que não resolve); falhou/ilegível (todo outro texto: recusa de conexão com o Remote Login desligado, rede fora, conexão fechada) → unreachable com bead, não «dormindo» para sempre
            asleep = h.get("sleeps") and (r.rc is None or SLEEP_ERR.search(r.err)) and not NOT_SLEEP.search(r.err)
            res.update(state="asleep" if asleep else "unreachable", detail=f"ssh {'sem resposta' if r.rc is None else 'rc 255'}: {tail(r.err, 140)}")
        return None

    if h.get("presence_gate") or hostkey == "mbp":  # a flag é do provider (gc-session-ssh): esquecida lá, o job não pode passar a atualizar o notebook do Athos em uso
        ps = os.environ.get("NU_PRESENCE_SH") or os.path.join(HERE, "mbp-presence.sh")
        # vazio/ilegível (sem o arquivo, sem a linha presence=, «uso» ou «?») → skipped_presence, o lado que protege o Athos: só «livre» positivo atualiza; falhou (ssh 255, prazo) → asleep/unreachable, nunca «livre»
        try:
            with open(ps, "rb") as f:
                lib = f.read()
        except OSError:
            res.update(state="skipped_presence", detail="mbp-presence.sh ilegível: sem evidência de «livre», não atualiza")
            return None
        pr = sh([SSH] + opts + [h["ssh"], "bash -s"], timeout=90, data=lib + b"\npresence_probe\n")
        if pr.rc in (None, 255):
            return down(pr)
        kv = dict(x.split("=", 1) for x in pr.out.splitlines() if "=" in x)
        if kv.get("presence") != "livre" or kv.get("paused", "1") != "0":
            res.update(state="skipped_presence", detail=f"presence={kv.get('presence', 'ilegível')} ({kv.get('presence_why', '')}) paused={kv.get('paused', '?')}")
            return None
    try:
        with open(SELF) as f:
            src = f.read()
    except OSError as e:  # sem o próprio arquivo (nunca no worker) não há o que enviar: defeito do job, a máquina vira `error`
        res.update(state="error", detail=f"não li o script para enviar: {e.__class__.__name__}")
        return None
    rcmd = "PATH=" + ":".join(extra + ['"$PATH"', "$HOME/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]) + "; export PATH; exec python3 -I -c " + shlex.quote(src) + " --worker"
    r = sh([SSH] + opts + [h["ssh"], rcmd], timeout=int(os.environ.get("NU_MACHINE_TIMEOUT_S", "5400")), data=payload)
    if r.rc in (255, None) and not any(read_rows(r.out)[:2]):  # nenhuma linha do worker: o ssh não chegou; com linhas (rc 255 no meio) é worker que caiu, `incomplete`
        return down(r)
    return r


def run_machine(label: str, base: dict, key: str = "", hostkey: str = "local", raw: dict = None) -> dict:
    """{"host","state","detail","rows","machine"}; state ∈ ok·skipped_disk·outside_window·deadline·incomplete·error, e por ssh asleep·unreachable·skipped_presence. hostkey «local» = esta máquina (sem ssh)."""
    res = {"host": label, "state": "", "detail": "", "rows": [], "machine": []}
    payload = (key + "\n" + json.dumps(dict(base, host=label)) + "\n").encode()  # a chave vai só pela entrada padrão do worker
    r = sh([sys.executable, "-I", SELF, "--worker"], timeout=int(os.environ.get("NU_MACHINE_TIMEOUT_S", "5400")), data=payload) if hostkey == "local" else ssh_worker(hostkey, raw or {}, payload, res)
    if r is None:  # a máquina não rodou: `res` já diz por quê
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
        man = manifest_of(base)
        want = {**{i["name"]: "brew" for i in man["brew"]}, **{i["name"]: "npm" for i in man.get("npm") or []}}  # nome → tipo
    except ValueError as e:
        want = {}
        notes.append(f"não conferi as linhas recebidas com o manifest ({one(e, 100)})")
    got = {x.get("tool") for x in rows}  # `rows` é a MESMA lista de res["rows"]: a linha de item perdida (JSON cortado, pulado em read_rows) entra como error
    rows += [{"tool": n, "kind": want[n], "status": "error", "detail": "a linha deste item não chegou do worker (cortada ou perdida): sem prova do que aconteceu com ele"} for n in want if n not in got]
    res["detail"] = " · ".join(notes)
    return res


def run_safe(*args) -> dict:
    try:
        return run_machine(*args)
    except Exception as e:  # noqa: BLE001 — defeito do job nesta máquina: ela vira `error` (bead P1) e as outras seguem; nunca «ok» e nunca rodada inteira perdida
        return {"host": args[0], "state": "error", "detail": f"defeito do job: {e.__class__.__name__}: {one(e, 200)}", "rows": [], "machine": []}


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
        if m["state"] in ("unreachable", "incomplete", "error"):
            out.append({"label": f"nightly-update:{h}:_machine", "prio": 1, "title": f"Atualização noturna não rodou em {h}: {m['state']}", "desc": f"{h}: {m['state']} — {one(m['detail'], 500)}"})
        for r in m["rows"]:
            if r.get("status") in FAIL_STATUS:
                prio = 0 if r["status"] == "rollback_failed" else 1
                what = {"rolled_back": "revertida", "rollback_failed": "NÃO revertida", "update_failed": "comando de atualizar falhou"}[r["status"]]
                bad = one(r.get("bad_version") or "", 40)  # vazio (ausente ou "": update_failed, ou nem a candidata se sabe) → título e descrição como antes, pela candidata/depois; ilegível (não é texto) → o one() o torna texto. A candidata do claude é «?»: sem isto a bead não dizia qual versão reprovou (só o log e o state.json, que quem abre a bead não lê)
                out.append({"label": f"nightly-update:{h}:{r['tool']}", "prio": prio, "title": f"Atualização noturna: {r['tool']} em {h} {what} ({r.get('before', '')} → {bad or r.get('candidate') or r.get('after', '')})",
                            "desc": f"{h}/{r['tool']}: {r['status']}. antes {r.get('before')} · depois {r.get('after')} · candidata {r.get('candidate')}" + (f" · reprovou {bad}" if bad else "") + f". {one(r.get('detail', ''), 700)}\n\n"
                                    "Medido pelo nightly-update.py (docs/runbooks/nightly-update.md). A versão que reprovou fica retida (state.json, holds) até sair outra; para forçar de novo, apague a chave do hold."})
    return out


def morning_line(results: list, night: str) -> str:
    cl = {m["host"]: r.get("after") or r.get("before") or "?" for m in results for r in m["rows"] if r.get("tool") == "claude" and r.get("kind") == "claude"}
    vers = set(v for v in cl.values() if v != "?")
    same = len(cl) >= 2 and len(vers) == 1 and len(cl) == len(results) and "?" not in cl.values()  # uma máquina só não prova «mesma versão» (vale vazio)
    parts = [f"claude {', '.join(f'{h} {v}' for h, v in cl.items()) or 'sem leitura'}" + (" (mesma versão)" if same else " (VERSÕES DIFERENTES)" if len(vers) > 1 else "")]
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
    ap = argparse.ArgumentParser(description="atualização noturna das 3 máquinas (mini64, mini16, mbp)")
    ap.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force-window", action="store_true", help="ensaia fora de 00-06h")
    ap.add_argument("--only", default="", help="máquinas separadas por vírgula (padrão: as três; NU_MACHINES faz o mesmo)")
    ap.add_argument("--report", action="store_true", help="as últimas noites e a sequência de noites boas")
    ap.add_argument("--nights", type=int, default=7, help="com --report: quantas noites mostrar")
    a = ap.parse_args()
    if a.worker:
        return worker()
    if a.report:
        return report(a.nights)
    wanted = list(dict.fromkeys(x for x in (a.only or os.environ.get("NU_MACHINES", "")).split(",") if x)) or list(FLEET)
    if [w for w in wanted if w not in FLEET]:  # nome fora do padrão (typo) é uso errado, não «sem máquinas»
        ap.error(f"máquina desconhecida em {wanted}: use {', '.join(FLEET)}")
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
        man = load_manifest(man_path)  # manifest recusado ou ilegível levanta ValueError: rodada cega, nunca «nada a fazer»
        raw: dict = {}
        if any(FLEET[w] != "local" for w in wanted):
            cfg_path = os.environ.get("GC_SSH_CONFIG") or os.path.join(CITY, ".gc", "session-ssh.json")
            # vazio (hosts {}) → cada máquina remota pedida vira `error` com bead (host ausente), nunca «não há máquinas remotas»; falhou/ilegível (sem arquivo, json torto, sem o objeto hosts) → rodada CEGA: não sei alcançar mini16/mbp
            try:
                with open(cfg_path) as f:
                    raw = json.load(f)
                if not isinstance(raw, dict) or not isinstance(raw.get("hosts"), dict):
                    raise ValueError("sem o objeto hosts")
            except (OSError, ValueError) as e:
                return blind(f"config do provider ilegível ({cfg_path}: {e.__class__.__name__}): não sei alcançar mini16/mbp", a.dry_run)
        key, key_why = pool_key() if man.get("claude") and not a.dry_run else ("", "")  # sem claude no manifest ou em --dry-run (não faz chamada real) o cofre nem é tocado
        state = read_state(a.dry_run)
        # vazio (sem a chave, ou null) → sem holds e sem aviso; ilegível (não é um objeto) → sem holds e o stderr diz: o worker (`holds.get`) e a regravação (`dict(...)`) esperam um objeto
        raw_holds = state.get("holds")
        if raw_holds is not None and not isinstance(raw_holds, dict):
            print(f"nightly-update: holds do state.json com forma ilegível (era {type(raw_holds).__name__}, não um objeto): descartados, começo sem holds", file=sys.stderr)
            state["holds"] = {}
        # vazio (sem entradas) → nada a limpar, sem aviso; ilegível (valor que não é texto: `["2.106"]`, versão sem aspas, null) → a entrada sai do `holds` e o stderr diz: ela nunca igualaria a candidata (`holds.get(...) == cand`) e a versão retida seria reinstalada calada
        bad_holds = {k: v for k, v in (state.get("holds") or {}).items() if not isinstance(v, str)}
        if bad_holds:
            names = ", ".join(f"{k} ({type(v).__name__})" for k, v in bad_holds.items())
            print(f"nightly-update: holds do state.json com valor ilegível (não é texto) em {len(bad_holds)} entrada(s): {one(names, 300)}: descartada(s), a versão que retinham pode voltar a ser instalada", file=sys.stderr)
            state["holds"] = {k: v for k, v in state["holds"].items() if k not in bad_holds}
        # o manifest vai NO payload e não o caminho dele: o worker de mini16/MBP roda noutro disco e não abre um arquivo do mini (ga-9cd9r5k)
        base = {"manifest": man, "holds": state.get("holds") or {}, "dry": a.dry_run, "force_window": a.force_window, "min_free_gb": float(os.environ.get("NU_MIN_FREE_GB", "10")),
                "last_start": os.environ.get("NU_LAST_START", "04:30"), "now": os.environ.get("NU_NOW", "")}
        with ThreadPoolExecutor(max_workers=len(wanted)) as ex:  # as máquinas em paralelo: a noite de uma não espera a da outra (o prazo de cada uma é o dela)
            results = [f.result() for f in [ex.submit(run_safe, w, base, key, FLEET[w], raw) for w in wanted]]
        line = morning_line(results, night) + (f" · fumaça do claude sem chamada real ({key_why})" if man.get("claude") and not key and not a.dry_run else "")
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
        sick = [m for m in results if m["state"] in ("unreachable", "incomplete", "error")]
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


# ---------------------------------------------------------------- --report: a sequência de noites boas (critério do épico: 3 seguidas)
def report(nights: int) -> int:
    """Noite BOA = as 3 máquinas `ok`, o claude na MESMA versão lida nas 3, e nenhuma ferramenta com falha da atualização (FAIL_STATUS) nem `error`. A sequência são as noites boas em dias seguidos até a última registrada; a idade dessa última vai numa linha à parte, para quem lê ver que o job parou (a sequência não a desconta)."""
    # vazio (NU_NOW ausente) → o relógio da máquina; falhou/ilegível (NU_NOW torto) → rc 1 e o stderr diz: sem relógio não se afirma a idade da última noite, e nenhuma é inventada
    try:
        today = clock({"now": os.environ.get("NU_NOW", "")}).date()
    except ValueError as e:
        print(f"nightly-update: {one(e, 200)}", file=sys.stderr)
        return 1
    # vazio (sem log) → «sem noites», rc 0; falhou (o arquivo não abre) → rc 1, nunca «0 noites boas»; ilegível (linha torta, noite que não é data) → a linha é pulada e o stderr diz quantas
    try:
        with open(LOG) as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        print("sem noites registradas ainda")
        return 0
    except OSError as e:
        print(f"nightly-update: log ilegível: {e.__class__.__name__}", file=sys.stderr)
        return 1
    by: dict = {}
    skipped = 0
    for ln in lines:
        try:
            r = json.loads(ln)
            if r.get("summary"):
                continue
            night, host = datetime.date.fromisoformat(r["night"]), str(r["host"])
        except (ValueError, KeyError, TypeError, AttributeError):
            skipped += 1
            continue
        n = by.setdefault(night, {"claude": {}, "bad": 0, "hosts": {}})
        if "machine_state" in r:
            n["hosts"][host] = r["machine_state"]
        elif r.get("tool") == "claude" and r.get("kind") == "claude":
            n["claude"][host] = str(r.get("after") or r.get("before") or "?")
        if r.get("status") in FAIL_STATUS + ("error",):
            n["bad"] += 1
    good = {}
    for night, n in sorted(by.items()):
        vs = set(n["claude"].values())
        good[night] = set(n["claude"]) == set(FLEET) and len(vs) == 1 and "?" not in vs and n["bad"] == 0 and all(n["hosts"].get(h) == "ok" for h in FLEET)
    for night in sorted(by)[-max(nights, 1):]:
        n = by[night]
        print(f"{night}  claude={n['claude']}  falhas={n['bad']}  máquinas={n['hosts']}  {'BOA' if good[night] else 'não'}")
    streak, prev = 0, None
    for night in sorted(good, reverse=True):
        if not good[night] or (prev is not None and (prev - night).days != 1):
            break
        streak, prev = streak + 1, night
    if skipped:
        print(f"nightly-update: {skipped} linha(s) do log ilegível(is): pulada(s)", file=sys.stderr)
    if by:  # sem nenhuma noite legível não há o que datar
        print(f"última noite registrada: {max(by)} (há {(today - max(by)).days} dia(s))")
    print(f"sequência de noites boas até a última: {streak} (meta 3)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
