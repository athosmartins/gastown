#!/usr/bin/env -S python3 -I
"""hetzner-claude — o Claude Code no servidor Hetzner: instala, leva o bundle, diz se o login vale e segura a abertura de sessão
quando não vale. ga-2hd02v.1.4 (fatia 5), desenho do ga-ukxa3k. Python 3.9+, só biblioteca padrão.

Contents
  Subcomandos · Estado e guarda · Seguir o pool do mini · O que NÃO faz · Configuração · Códigos de saída

SUBCOMANDOS
  gate                      0 só se o login do servidor está POSITIVAMENTE bom; qualquer outra coisa (deslogado, expirado, sem cota,
                            ssh fora, resposta ilegível, estado velho que não deu para renovar, bandeira .off) sai 1 e diz por quê.
                            É o que o provider chama antes de abrir sessão nova (ver docs/runbooks/hetzner-claude-login.md).
  status [--fresh] [--probe]  imprime o estado (JSON) e sai 0 se ok. --fresh ignora o cache; --probe força a chamada de modelo.
  install-claude --installer-sha256 H [--version V]   instala o build nativo (V padrão = o do mini) como o usuário do servidor.
  plugins                   instala no servidor os plugins da lista PLUGINS (iguais aos do mini, sem o github).
  push-bundle --role R --role-dir D --out DIR   monta o bundle da fatia 1, leva ao servidor, confere o hash lá e instala a camada home.
  sync-guard [--check]      o remote-clone-guard.py do servidor tem que ser IGUAL ao do repositório: o provider (gc-session-ssh, real_gate) recusa TODA sessão real quando não é, e um merge nesse
                            arquivo muda o do repositório na hora (a cidade roda in-place) enquanto o do servidor só muda por push-bundle (ga-2w0hiow, 29/10: 2h43 de pool remoto parado, em silêncio).
                            Desacoplado do bundle de propósito: um hook novo sem veredito na POLICY recusa o push-bundle, e o guarda não pode esperar por isso. Compara o sha; igual → "em dia".
                            --check só diz (exit 1 se difere ou falta) e avisa. Sem --check troca: grava ao lado, confere o sha, guarda o anterior em .sync-bak, troca por mv (atômico) e roda o --selfcheck do
                            guarda NOVO contra o settings do servidor; reprovou → REVERTE (exit 1, aviso) e não tenta de novo para o mesmo guarda do repositório antes de 30 min. Três estados:
                            0 em dia/atualizado · 1 difere (--check) ou reprovou/falhou (revertido) · 3 não consegui saber (ssh fora, resposta ilegível, guarda do repositório ilegível ou vazio, symlink no
                            servidor, outra sincronização em andamento): nunca vira "em dia" nem apaga nada. Aviso (`notify`) em 1, quando troca o guarda e quando o 3 dura 30 min SEGUIDOS (detector que não sabe
                            para sempre é silêncio), uma vez por hora por desfecho igual.
                            Estado em <estado>/hetzner-guard-sync.state.json; o job que roda isto a cada 180 s é com.gascity.hetzner-guard-sync (plist em scripts/, instalar é do Mayor).
  canary                   sessão mínima do jeito do provider (--settings do bundle, --dangerously-skip-permissions): responde?
  fingerprint [--save F | --compare F]   impressão da credencial do MINI, só atributos: o hash do oauthAccount DECIDE; o mdat do
                            Keychain só informa (o mini renova o token sozinho, então ele anda sem que ninguém mexa).
  leak-scan PATH...         procura formato de token do claude em arquivos; imprime arquivo e contagem, nunca o texto achado. Symlink para fora do
                            que foi varrido, arquivo que não é comum (FIFO...), ilegível e raiz sem nenhum arquivo lido saem 3, nunca "limpo".

ESTADO E GUARDA
  <estado>/hetzner-claude.state.json: {state, reason, checked_at, probe, login, known, account, reset_at}; probe = a última chamada de modelo {state, reason, at, account[, reset_at]};
  account = a conta do pool do mini que a medida mediu (null no host que não segue o pool, ver SEGUIR O POOL DO MINI);
  known = o último estado MEDIDO (ok/logged-out/expired/quota), que "não consegui saber" não apaga. `quota` inclui o limite SEMANAL e o de 5 h
  ("You've hit your weekly limit · resets Oct 22, 4pm (UTC)", texto MEDIDO em 20/10, ga-2hd02v.7): quando o texto traz o fuso, o horário em que renova vira
  `reset_at` (época) e o `gate` o imprime; passado esse horário a chamada de modelo é repetida na hora, sem esperar os 15 min de retry. state ∈ ok | logged-out | expired | quota |
  unreachable | unknown. TRÊS respostas, não duas: "não consegui saber" (ssh fora, JSON ilegível, tipo errado) é `unreachable` ou
  `unknown`, e o gate trata como bloqueado. `ok` exige `claude auth status` com loggedIn == true E uma chamada de modelo real
  (haiku, 1 turno) com is_error == false e saída 0: a medição de 14/10 mostrou que um servidor DESLOGADO responde subtype "success"
  com is_error true, então subtype não decide nada. A chamada de modelo é repetida a cada PROBE_OK_TTL (1 h) enquanto ok, e a
  cada PROBE_RETRY (15 min) enquanto expired/quota. Aviso visível: linha no log a cada mudança; `notify` só quando o último estado medido era ok e
  agora é logged-out ou expired (nunca por cota: a regra da cidade é não mandar aviso de crédito/cota ao celular do Athos), e só DEPOIS de o estado
  novo estar gravado: gravação que falha bloqueia o gate e não avisa. Quem esperou a trava herda a medida de quem a tinha, em vez de repetir o ssh.
  Bandeira manual: <estado>/hetzner-claude.off (existir = bloqueado), para o Mayor segurar o servidor na hora. Veto da saúde horária (veto-<host>.json, machine-health-hourly.py): bloqueia igual (`unknown`) enquanto vale, no host que segue o pool (`claude_account`: é por esse bloco que o gate acha o provider); sem o bloco, só o provider (`gate <host>` e start) lê o veto.

SEGUIR O POOL DO MINI (ga-2hd02v.7.1, decisão do Athos 20/10: "o hetzner sempre acompanhar a conta do Mini")
  Num host cujo bloco da config do provider (gc-session-ssh: $GC_SSH_CONFIG ou <cidade>/.gc/session-ssh.json, o host com `ssh` == HETZNER_SSH_HOST) tem `claude_account`,
  as sessões do nó nascem na conta 'current' do pool do mini e o gate mede ESSA conta: `claude auth status` e a chamada de modelo levam a chave dela (lida no mini pelo
  `secret`, só por quem vai medir) em CLAUDE_CODE_OAUTH_TOKEN pela ENTRADA PADRÃO do ssh, nunca no argv; auth status tem que dizer authMethod oauth_token, senão `unknown`.
  O cache e a janela da chamada de modelo só valem para a conta gravada em `account`: pool que trocou = medida nova na hora. Conta sem item no cofre = logged-out; pool
  ilegível, cofre fechado, config ou provider que não leem = unknown; nenhum cai no login fixo do nó nem chama o claude do nó sem chave. Sem o bloco, nada disto roda.

O QUE NÃO FAZ
  Não faz o login (OAuth interativo, passo do Athos), não lê nem copia a credencial do mini (Keychain, ~/.claude) nem guarda chave em arquivo (só no host que segue o pool a chave da
  conta atual é lida pelo `secret` e usada na medida), não troca conta (quem troca é o pool do mini; o gate só a acompanha), não toca em wa-base, venv-wa,
  slots, traco-bim, mirror nem ~/shared do servidor, e não roda `go build`, `rm -rf` nem nada com sudo.

CONFIGURAÇÃO (ambiente)  HETZNER_SSH_HOST (hetzner-teste) · HETZNER_REMOTE_HOME (/home/runner) · HETZNER_REMOTE_ROOT (<home>/gt-remote/bundle)
  HETZNER_STATE_DIR (<cidade>/.gc) · HETZNER_STATE_TTL (120) · HETZNER_PROBE_OK_TTL (3600) · HETZNER_PROBE_RETRY (900)
  HETZNER_SSH_TIMEOUT (30) · HETZNER_PROBE_TIMEOUT (120) · HETZNER_LOCK_WAIT (20) · HETZNER_INSTALLER_URL (https://claude.ai/install.sh)
  HETZNER_BUILDER (remote-bundle-build.py ao lado deste script; só o selftest troca) · GC_SSH_CONFIG (a config do provider, <cidade>/.gc/session-ssh.json)
  HETZNER_SESSION_SSH (o provider gc-session-ssh, que este script carrega para ler a conta e a chave; só o selftest troca)
  HETZNER_CLONE_GUARD (o guarda do repositório que o sync-guard leva; padrão: remote-clone-guard.py ao lado deste script, o mesmo que o provider confere; só o selftest troca) · HETZNER_SYNC_TIMEOUT (90)

CÓDIGOS  0 ok · 1 bloqueado / falhou / MUDOU (fingerprint) · 2 uso ou configuração inválida · 3 recusa de segurança, ou "não consegui ler/saber" (nunca vira "limpo" nem "igual")
"""
from __future__ import annotations

import argparse
import fcntl
import hashlib
import importlib.machinery
import importlib.util
import json
import os
import re
import shlex
import stat
import subprocess
import sys
import time
import urllib.request
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.realpath(__file__))
BUILDER = os.environ.get("HETZNER_BUILDER") or os.path.join(HERE, "remote-bundle-build.py")
CITY = os.environ.get("GC_CITY_PATH") or os.path.dirname(HERE)

POOL_ENV = "CLAUDE_CODE_OAUTH_TOKEN"  # a env pela qual a sessão do nó recebe a chave da conta do pool do mini (gc-session-ssh, ga-2hd02v.7.1)
PROVIDER = os.environ.get("HETZNER_SESSION_SSH") or os.path.join(HERE, "gc-session-ssh")  # o provider de sessões: a MESMA leitura da conta e da chave que a sessão faz
KEY_SCRUB = re.compile(r"sk-ant-[A-Za-z0-9_-]+")

HOST_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.@:-]*")
PATH_RE = re.compile(r"/[A-Za-z0-9_./+-]+")  # caminho remoto: absoluto, sem espaço nem aspas (entra em comando de shell)
VER_RE = re.compile(r"\d+\.\d+\.\d+")
SHA_RE = re.compile(r"[0-9a-f]{64}")


def die(code: int, msg: str):
    print(f"hetzner-claude: {msg}", file=sys.stderr)
    sys.exit(code)


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name)
    if raw is None:
        return default
    if not raw.isdigit() or int(raw) < 1:
        die(2, f"{name}={raw!r} não é um inteiro positivo")
    return int(raw)


HOST = os.environ.get("HETZNER_SSH_HOST", "hetzner-teste")
RHOME = os.environ.get("HETZNER_REMOTE_HOME", "/home/runner")
RROOT = os.environ.get("HETZNER_REMOTE_ROOT", RHOME + "/gt-remote/bundle")
STATE_DIR = os.environ.get("HETZNER_STATE_DIR") or os.path.join(CITY, ".gc")
STATE_FILE = os.path.join(STATE_DIR, "hetzner-claude.state.json")
LOCK_FILE = os.path.join(STATE_DIR, "hetzner-claude.lock")
OFF_FILE = os.path.join(STATE_DIR, "hetzner-claude.off")
LOG_FILE = os.path.join(STATE_DIR, "hetzner-claude.log")
INSTALLER_URL = os.environ.get("HETZNER_INSTALLER_URL", "https://claude.ai/install.sh")
TTL = _env_int("HETZNER_STATE_TTL", 120)
PROBE_OK_TTL = _env_int("HETZNER_PROBE_OK_TTL", 3600)
PROBE_RETRY = _env_int("HETZNER_PROBE_RETRY", 900)
SSH_TIMEOUT = _env_int("HETZNER_SSH_TIMEOUT", 30)
PROBE_TIMEOUT = _env_int("HETZNER_PROBE_TIMEOUT", 120)
LOCK_WAIT = _env_int("HETZNER_LOCK_WAIT", 20)

if not HOST_RE.fullmatch(HOST):
    die(2, f"HETZNER_SSH_HOST inválido: {HOST!r}")
for _n, _v in (("HETZNER_REMOTE_HOME", RHOME), ("HETZNER_REMOTE_ROOT", RROOT)):
    if not PATH_RE.fullmatch(_v) or _v.endswith("/") or ".." in _v.split("/"):
        die(2, f"{_n} inválido (absoluto, sem espaço, aspas, '..' nem barra no fim): {_v!r}")
if RHOME.count("/") < 2:
    die(2, f"HETZNER_REMOTE_HOME precisa ter ao menos dois níveis (ex.: /home/runner): {RHOME!r}")

STATES = ("ok", "logged-out", "expired", "quota", "unreachable", "unknown")
KNOWN = STATES[:4]  # medidos; unreachable/unknown são "não consegui saber"
MARKET, MARKET_REPO = "claude-plugins-official", "anthropics/claude-plugins-official"
# security-guidance entra, mas NÃO é idêntico ao do mini (mesma versão 2.0.13, 5 arquivos diferentes: medido 14/10); o runbook diz.
# playwright fica fora: `npx @playwright/mcp@latest` sem versão fixa a cada sessão, precisa de node e de navegador. beads não está
# instalado nem no mini. github é proibido (credencial).
PLUGINS = ("superpowers", "security-guidance", "frontend-design")
PLUGIN_KEYS = ("enabledPlugins", "extraKnownMarketplaces")
OWN_KEYS = ("theme", "agentPushNotifEnabled")  # o próprio claude as grava no settings.json do servidor no 1º uso (tela e notificação, nada de permissão nem hook): o push as mantém em vez de recusar
REMOTE_PATH = 'export PATH="$HOME/.local/bin:$PATH"; '
# Pasta FIXA: o claude cria um projeto em ~/.claude/projects por diretório de trabalho, e um mktemp por chamada deixaria um novo a cada hora.
PROBE_CMD = (REMOTE_PATH + f'd={shlex.quote(RHOME)}/gt-remote/probe; mkdir -p "$d" && cd "$d" || exit 125; '
             'timeout 90 claude -p "Responda apenas: OK" --model haiku --output-format json --no-session-persistence '
             '--setting-sources local </dev/null')
EXPIRED_RE = re.compile(r"not logged in|/login|log in|expired|invalid.{0,20}(token|credential)|unauthori[sz]ed|authentication|\b401\b", re.I)
# "hit your … limit" é o texto MEDIDO do limite (20/10: "You've hit your weekly limit · resets Oct 22, 4pm (UTC)"; o mini mede "session limit"); sem ele o gate dizia `unknown`
QUOTA_RE = re.compile(r"usage limit|limit reached|rate.?limit|quota|too many requests|\b429\b|credit balance|out of (extra )?usage"
                      r"|hit your\b.{0,40}\blimit\b|\b(?:weekly|5-hour|five-hour|session) limit\b", re.I)
# "resets Oct 22, 4pm (UTC)" · "resets Jun 12 at 8pm (America/Sao_Paulo)" · "resets 1:00pm (America/Sao_Paulo)": o fuso entre parênteses é parte do texto, sem ele não há horário
RESET_RE = re.compile(r"\bresets\s+(?:(?P<mon>[A-Za-z]{3})[A-Za-z]*\.?\s+(?P<day>\d{1,2})(?:st|nd|rd|th)?\s*(?:,|\bat\b)?\s*)?"
                      r"(?P<h>\d{1,2})(?::(?P<m>\d{2}))?\s*(?P<ap>[ap])m\b\s*\((?P<tz>[A-Za-z][A-Za-z0-9_+/-]{0,39})\)", re.I)
MONTHS = ("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")
TOKEN_RES = (re.compile(rb"sk-ant-[A-Za-z0-9_-]{16,}"), re.compile(rb'"(?:access|refresh)Token"\s*:\s*"[A-Za-z0-9._-]{16,}"'),
             re.compile(rb"claudeAiOauth"))


def log(msg: str) -> None:
    line = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()) + " " + msg
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        with open(LOG_FILE, "a") as f:
            f.write(line + "\n")
    except OSError as e:
        print(f"hetzner-claude: não consegui gravar o log ({e}): {line}", file=sys.stderr)


class Res:
    def __init__(self, rc, out="", err="", timed_out=False):
        self.rc, self.out, self.err, self.timed_out = rc, out, err, timed_out

    @property
    def conn_failed(self) -> bool:  # ssh não chegou a rodar o comando: 255 é o código do próprio ssh; None = timeout / sem binário
        return self.rc is None or self.rc == 255


def ssh(cmd: str, timeout: int = SSH_TIMEOUT, stdin: bytes | None = None) -> Res:
    argv = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", HOST, cmd]
    kw = {"input": stdin} if stdin is not None else {"stdin": subprocess.DEVNULL}  # sem entrada própria: não herda o stdin do chamador
    try:
        p = subprocess.run(argv, capture_output=True, timeout=timeout, **kw)
    except subprocess.TimeoutExpired:
        return Res(None, timed_out=True)
    except OSError as e:
        return Res(None, err=str(e))
    return Res(p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace"))


def _short(s: str, n: int = 160) -> str:
    return KEY_SCRUB.sub("sk-ant-***", " ".join(s.split()))[:n]  # o texto vira motivo gravado em estado e log: chave que o servidor repita nunca vai junto


# ---------------------------------------------------------------- login: leitura e classificação

def keyed(cmd: str, key):
    """(comando, stdin) de uma chamada ao claude do nó. Com chave (host que segue o pool do mini) ela vai pela ENTRADA PADRÃO do ssh e o servidor a lê com `read`:
    nunca em argv (ps do servidor e do mini), nunca em arquivo. Sem chave, o comando segue como sempre foi."""
    if key is None:
        return cmd, None
    return f"IFS= read -r {POOL_ENV}; export {POOL_ENV}; {cmd}", (key + "\n").encode()


def check_login(key=None):
    """(estado, motivo, login). estado ∈ logged-in | logged-out | unreachable | unknown — nunca 'ok': isso só sai da chamada de modelo.
    Com `key` o claude do nó tem que dizer authMethod oauth_token (medido 21/10 com chave falsa: a env vence até o login guardado); senão a medida não é da conta do pool."""
    cmd, stdin = keyed(REMOTE_PATH + "claude auth status --json", key)
    r = ssh(cmd, stdin=stdin)
    if r.conn_failed:
        return "unreachable", "ssh não chegou ao servidor" + (" (timeout)" if r.timed_out else f" (rc={r.rc} {_short(r.err, 80)})"), None
    try:
        j = json.loads(r.out)
    except ValueError:
        return "unknown", f"claude auth status sem JSON (rc={r.rc}): {_short(r.out or r.err, 100)}", None
    if not isinstance(j, dict) or not isinstance(j.get("loggedIn"), bool):
        return "unknown", "claude auth status sem loggedIn booleano", None
    login = {k: j.get(k) for k in ("loggedIn", "authMethod", "apiProvider") if isinstance(j.get(k), (bool, str))}
    if j["loggedIn"] is False:
        return "logged-out", "servidor sem login (claude auth status: loggedIn=false)", login
    if r.rc != 0:
        return "unknown", f"loggedIn=true mas claude auth status saiu {r.rc}", login
    if key is not None and login.get("authMethod") != "oauth_token":
        return "unknown", f"claude auth status não usou a chave do pool (authMethod={login.get('authMethod')!r}): a medida não seria da conta que as sessões usam", login
    return "logged-in", "", login


def classify_probe(rc, out: str):
    """(estado, motivo) de uma chamada `claude -p --output-format json`. ok só com rc 0, type result e is_error EXATAMENTE False."""
    try:
        j = json.loads(out)
    except ValueError:
        return "unknown", f"chamada de modelo sem JSON (rc={rc}): {_short(out, 100)}"
    if not isinstance(j, dict) or j.get("type") != "result" or not isinstance(j.get("is_error"), bool):
        return "unknown", "chamada de modelo sem type=result / is_error booleano"
    if j["is_error"] is False:
        return ("ok", "") if rc == 0 else ("unknown", f"is_error=false mas o claude saiu {rc}")
    txt = _short(str(j.get("result", "")), 200)
    if QUOTA_RE.search(txt):
        return "quota", f"sem cota: {txt}"
    if EXPIRED_RE.search(txt):
        return "expired", f"login não vale: {txt}"
    return "unknown", f"erro de modelo não reconhecido: {txt}"


def parse_reset(text: str, now: float):
    """Época do horário em que o limite renova, lida do texto do claude ("resets Oct 22, 4pm (UTC)"), ou None quando o texto não deixa saber."""
    # vazio → o texto não tem "resets <hora> (<fuso>)": None; falhou/ilegível → fuso que não é zona, data impossível, hora fora de 1-12, mês que não é mês: None, nunca um horário chutado
    m = RESET_RE.search(text)
    if not m:
        return None
    try:
        tz = timezone.utc if m["tz"].upper() in ("UTC", "GMT") else ZoneInfo(m["tz"])
        hour, minute = int(m["h"]), int(m["m"] or 0)
        if not 1 <= hour <= 12 or minute > 59:
            return None
        hour = hour % 12 + (12 if m["ap"].lower() == "p" else 0)
        ref = datetime.fromtimestamp(now, tz)
        if m["mon"]:
            at = datetime(ref.year, MONTHS.index(m["mon"].lower()) + 1, int(m["day"]), hour, minute, tzinfo=tz)
            if at < ref - timedelta(days=1):  # "Jan 3" lido em dezembro é o ano que vem
                at = at.replace(year=ref.year + 1)
        else:
            at = ref.replace(hour=hour, minute=minute, second=0, microsecond=0)
            if at <= ref:  # só a hora e ela já passou hoje: é a de amanhã
                at += timedelta(days=1)
        return int(at.timestamp())
    except (ValueError, KeyError, OSError, OverflowError):  # ZoneInfoNotFoundError é KeyError; "../x" é ValueError; MONTHS.index falha com ValueError
        return None


def reset_due(pr, now: float) -> bool:
    """A última chamada foi `quota` com horário de renovação e esse horário já passou: não vale esperar a janela de retry."""
    # vazio → sem reset_at (ou a chamada não foi quota): False, vale a janela de PROBE_RETRY; falhou/ilegível → reset_at que não é número: False também (um valor torto não faz medir em laço)
    ra = pr.get("reset_at") if pr and pr["state"] == "quota" else None
    return isinstance(ra, (int, float)) and not isinstance(ra, bool) and now >= ra


def iso(ts) -> str:
    """AAAA-MM-DDTHH:MM:SSZ de uma época, ou "" se não for número / não couber (estado editado à mão)."""
    try:
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts)) if isinstance(ts, (int, float)) and not isinstance(ts, bool) else ""
    except (OverflowError, OSError, ValueError):
        return ""


def probe(cmd: str = PROBE_CMD, key=None):
    cmd, stdin = keyed(cmd, key)
    r = ssh(cmd, PROBE_TIMEOUT, stdin)
    if r.conn_failed:
        return "unreachable", "ssh não chegou ao servidor na chamada de modelo"
    return classify_probe(r.rc, r.out)


# ---------------------------------------------------------------- estado

def read_state():
    try:
        with open(STATE_FILE) as f:
            st = json.load(f)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        log(f"estado ilegível ({e}); vou medir de novo")
        return None
    ok = (isinstance(st, dict) and st.get("state") in STATES and isinstance(st.get("reason"), str)
          and isinstance(st.get("checked_at"), (int, float)) and not isinstance(st.get("checked_at"), bool))
    if not ok:
        log("estado com forma inesperada; vou medir de novo")
        return None
    return st


def write_state(st: dict) -> None:
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = f"{STATE_FILE}.{os.getpid()}.tmp"
    try:
        with open(tmp, "w") as f:
            json.dump(st, f, sort_keys=True)
            f.write("\n")
        os.replace(tmp, STATE_FILE)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def fresh(st, now: float) -> bool:  # data no futuro (relógio, edição à mão) não é "recente": é ilegível
    return st is not None and 0 <= now - st["checked_at"] < TTL


def valid_probe(pr) -> bool:
    return (isinstance(pr, dict) and pr.get("state") in STATES and isinstance(pr.get("reason"), str)
            and isinstance(pr.get("at"), (int, float)) and not isinstance(pr.get("at"), bool))


class Follow:
    """O que o gate sabe sobre seguir o pool do mini (ga-2hd02v.7.1). on=False: este host não segue (a sonda mede o login do próprio nó, como sempre foi).
    on=True: `email` é a conta atual do pool; ou None, com `err` = (estado, motivo), quando não dá para saber qual é — e então o gate bloqueia sem chamar o claude do nó."""

    def __init__(self, on=False, mod=None, cfg=None, email=None, err=None):
        self.on, self.mod, self.cfg, self.email, self.err = on, mod, cfg, email, err


def follow() -> Follow:
    """Lê a config do provider (a mesma do gc-session-ssh) e a conta atual do pool. NÃO abre o cofre: a chave só é lida por quem vai medir (follow_key).
    vazio (sem arquivo de config, ou nenhum host dela com este ssh e `claude_account`: inclusive um JSON que não tem a forma {"hosts": {...}}) → não segue, como sempre foi; falhou
    (config que existe e não lê, bloco `claude_account` do host que o provider não valida, provider que não carrega, arquivo do pool ilegível) → segue SEM conta: bloqueia, nunca vira
    'não segue' (o nó seguiria no login fixo dele enquanto as sessões ou o pool dizem outra coisa). O gate e o provider têm que ler a MESMA config (mesmo $GC_SSH_CONFIG)."""
    path = os.environ.get("GC_SSH_CONFIG") or os.path.join(CITY, ".gc", "session-ssh.json")
    try:
        with open(path) as f:
            raw = json.load(f)
    except FileNotFoundError:
        return Follow()
    except (OSError, ValueError) as e:
        return Follow(True, err=("unknown", f"configuração do provider ilegível em {path} ({type(e).__name__}): não sei se este host segue o pool do mini"))
    hosts = raw.get("hosts") if isinstance(raw, dict) else None
    names = sorted(n for n, h in hosts.items() if isinstance(h, dict) and h.get("ssh") == HOST and h.get("claude_account") is not None) if isinstance(hosts, dict) else []
    if not names:
        return Follow()
    try:
        loader = importlib.machinery.SourceFileLoader("gc_session_ssh", PROVIDER)
        mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("gc_session_ssh", loader))
        loader.exec_module(mod)
    except Exception as e:  # noqa: BLE001 — qualquer falha ao carregar o provider bloqueia, não derruba o gate
        return Follow(True, err=("unknown", f"não consegui carregar o provider {PROVIDER} ({type(e).__name__}): não sei qual conta as sessões usam"))
    os.environ["GC_SSH_CONFIG"] = path  # o Cfg do provider lê daqui: a MESMA validação do bloco claude_account que a sessão faz
    try:
        cfg = mod.Cfg(host=names[0])
        return Follow(True, mod, cfg, email=mod.acct_email(cfg))
    except mod.Fail as e:
        return Follow(True, err=("unknown", str(e)))


def follow_key(fw: Follow):
    """(chave, None) ou (None, (estado, motivo)). Lida pelo `secret` no mini, só por quem mede. Conta sem item no cofre = logged-out; cofre ilegível = unknown; nenhum cai no login do nó."""
    try:
        return fw.mod.acct_key(fw.cfg, fw.email), None
    except fw.mod.NoKey as e:
        return None, ("logged-out", str(e))
    except fw.mod.Fail as e:
        return None, ("unknown", str(e))


def refresh(prev, force_probe: bool = False, fw: Follow | None = None) -> dict:
    now = time.time()
    acct = fw.email if fw is not None and fw.on else None
    key = None
    if acct:  # host que segue o pool: a chave é lida AGORA; sem ela não há o que medir e o claude do nó nem é chamado
        key, err = follow_key(fw)
        if err:
            return {"state": err[0], "reason": f"conta {acct}: {err[1]}", "checked_at": now, "probe": None, "login": None,
                    "known": err[0] if err[0] in KNOWN else last_known(prev), "account": acct}
    verdict, why, login = check_login(key)
    pr = prev.get("probe") if prev else None
    pr = pr if valid_probe(pr) and pr.get("account") == acct else None  # a chamada de modelo guardada é de OUTRA conta (ou de antes do pool): não vale para esta
    if verdict != "logged-in":
        state, reason = verdict, why
        if verdict == "logged-out":  # a credencial sumiu: o veredito da chamada anterior era de OUTRA credencial, o próximo login mede de novo
            pr = None
    else:
        window = PROBE_OK_TTL if pr and pr["state"] == "ok" else PROBE_RETRY
        if force_probe or pr is None or reset_due(pr, now) or not 0 <= now - pr["at"] < window:
            ps, pw = probe(key=key)
            if ps != "unreachable":  # sem resposta não é veredito: o registro da última chamada que respondeu fica como está
                pr = {"state": ps, "reason": pw, "at": now, "account": acct}
                ra = parse_reset(pw, now) if ps == "quota" else None
                if ra is not None:
                    pr["reset_at"] = ra
            state, reason = (ps, pw) if ps == "unreachable" else (pr["state"], pr["reason"])
        else:
            state, reason = pr["state"], pr["reason"]
    if acct and state != "ok":
        reason = f"conta {acct}: {reason}"  # quem lê o bloqueio vê de QUAL conta do pool ele é
    return {"state": state, "reason": reason, "checked_at": now, "probe": pr, "login": login, "known": state if state in KNOWN else last_known(prev), "account": acct,
            "reset_at": pr.get("reset_at") if pr and state == "quota" else None}


def last_known(prev):
    """O último veredito MEDIDO (ok/logged-out/expired/quota). 'Não consegui saber' (ssh fora, resposta ilegível) não apaga o que se sabia."""
    if not prev:
        return None
    k = prev.get("known")
    return k if k in KNOWN else (prev["state"] if prev["state"] in KNOWN else None)


def transition(prev, st: dict) -> None:
    """Só DEPOIS de o estado novo estar gravado: o aviso se apoia no estado em disco para não repetir, então gravação que falha não pode avisar."""
    old, new = (prev["state"] if prev else None), st["state"]
    if old != new:
        log(f"estado {old or '-'} -> {new}: {st['reason']}")
    if last_known(prev) == "ok" and new in ("logged-out", "expired"):
        try:
            subprocess.run(["notify", "-t", "Hetzner claude", f"login do servidor: {new} — sessões novas lá estão seguradas"],
                           capture_output=True, timeout=20, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError) as e:
            log(f"notify falhou: {e}")


class Lock:
    def __enter__(self):
        os.makedirs(STATE_DIR, exist_ok=True)
        self.f, self.got = open(LOCK_FILE, "a"), False
        deadline = time.time() + LOCK_WAIT
        while not self.got:
            try:
                fcntl.flock(self.f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                self.got = True
            except OSError:
                if time.time() >= deadline:
                    break
                time.sleep(0.2)
        return self

    def __exit__(self, *_):
        self.f.close()


def current(fresh_only: bool = False, force_probe: bool = False):
    """(estado, avisos). Cache dentro do TTL; vencido -> mede sob lock; sem lock e vencido -> NÃO devolve o velho como se valesse."""
    if os.path.exists(OFF_FILE):
        return {"state": "unknown", "reason": f"bandeira manual {OFF_FILE} existe (servidor seguro à mão)", "checked_at": time.time()}
    fw = follow()  # a conta que as sessões usam AGORA; o cache e a herança sob trava só valem para ela (o pool do mini pode ter trocado)
    # veto da saúde horária (machine-health-hourly.py, ga-3gh8dx7.3): o MESMO arquivo que o provider lê no `gate <host>` e no start, aqui para quem só pergunta ao hetzner-claude (hetzner-capacity.py, lib de revisores do gate)
    # vazio (host que não segue o pool: sem provider carregado; ou sem veto) → "" e a medida segue; falhou/ilegível (arquivo torto) → o provider devolve VETO (o lado inerte); vencido → ""
    why = fw.mod.health_veto(fw.cfg) if fw.on and fw.cfg is not None else ""
    if why:
        return {"state": "unknown", "reason": f"saúde horária vetou o host: {why}", "checked_at": time.time()}
    if fw.on and fw.email is None:  # segue o pool e não sabe qual é a conta: nenhum cache responde por ela, e o claude do nó nem é chamado
        return {"state": fw.err[0], "reason": fw.err[1], "checked_at": time.time()}
    acct = fw.email if fw.on else None
    st = read_state()
    if not fresh_only and not force_probe and fresh(st, time.time()) and st.get("account") == acct:
        return st
    with Lock() as lk:
        if not lk.got:
            return {"state": "unknown", "reason": f"estado vencido e outro processo o atualiza há mais de {LOCK_WAIT}s", "checked_at": time.time()}
        prev = read_state()
        if not fresh_only and not force_probe and fresh(prev, time.time()) and prev.get("account") == acct:
            return prev  # quem tinha a trava acabou de medir: herda a medida em vez de repetir o ssh
        st = refresh(prev, force_probe, fw)
        write_state(st)
        transition(prev, st)
        return st


def cmd_gate(a) -> int:
    try:
        st = current()
    except Exception as e:  # noqa: BLE001 — falha inesperada NUNCA vira "ok": bloqueia e diz por quê
        print(f"blocked: unknown: erro interno: {type(e).__name__}: {_short(str(e), 120)}")
        return 1
    if st["state"] == "ok":
        print("ok")
        return 0
    back = iso(st.get("reset_at")) if st["state"] == "quota" else ""
    print(f"blocked: {st['state']}: {st['reason']}" + (f" (renova em {back})" if back else ""))
    return 1


def cmd_status(a) -> int:
    st = current(a.fresh or a.probe, a.probe)
    print(json.dumps(st, sort_keys=True, ensure_ascii=False, indent=1))
    return 0 if st["state"] == "ok" else 1


# ---------------------------------------------------------------- instalação

def local_version():
    try:
        p = subprocess.run(["claude", "--version"], capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.SubprocessError):
        return None
    m = re.match(r"(\d+\.\d+\.\d+)", p.stdout.strip())
    return m.group(1) if m else None


def remote_version():
    r = ssh(REMOTE_PATH + "claude --version")
    m = re.match(r"(\d+\.\d+\.\d+)", r.out.strip()) if not r.conn_failed and r.rc == 0 else None
    return m.group(1) if m else None


def cmd_install_claude(a) -> int:
    if not SHA_RE.fullmatch(a.installer_sha256):
        die(2, "--installer-sha256 precisa de 64 hex minúsculos")
    want = a.version or local_version()
    if not want or not VER_RE.fullmatch(want):
        die(2, f"versão inválida ou não consegui ler a do mini: {want!r}")
    have = remote_version()
    if have == want:
        print(f"claude {want} já instalado no servidor")
        return 0
    try:
        with urllib.request.urlopen(INSTALLER_URL, timeout=30) as resp:
            body = resp.read()
    except (OSError, ValueError) as e:
        die(1, f"não consegui baixar o instalador: {e}")
    got = hashlib.sha256(body).hexdigest()
    if got != a.installer_sha256:
        die(3, f"o instalador mudou (sha256 {got}); não rodo um script que ninguém leu — leia o novo e passe o hash")
    script = (f'f=$(mktemp) || exit 125; cat >"$f"; echo "{got}  $f" | sha256sum -c - >/dev/null || {{ rm -f "$f"; exit 126; }}; '
              f'bash "$f" {want}; rc=$?; rm -f "$f"; exit $rc')
    r = ssh(script, 300, body)
    print(_short(r.out[-400:], 400))
    if r.rc != 0:
        die(1, f"instalador saiu {r.rc}: {_short(r.err, 200)}")
    now = remote_version()
    if now != want:
        die(1, f"depois da instalação o servidor diz {now!r}, esperado {want}")
    print(f"claude {want} instalado no servidor")
    return 0


def remote_json(cmd: str):
    r = ssh(REMOTE_PATH + cmd)
    if r.conn_failed or r.rc != 0:
        return None
    try:
        return json.loads(r.out)
    except ValueError:
        return None


def cmd_plugins(a) -> int:
    markets = remote_json("claude plugin marketplace list --json")
    if not isinstance(markets, list):
        die(1, "não consegui listar os marketplaces do servidor")
    if not any(isinstance(m, dict) and m.get("name") == MARKET for m in markets):
        r = ssh(REMOTE_PATH + f"GIT_TERMINAL_PROMPT=0 timeout 120 claude plugin marketplace add {MARKET_REPO}", 150)
        if r.rc != 0:
            die(1, f"marketplace add saiu {r.rc}: {_short(r.out + r.err, 200)}")
    listed = remote_json("claude plugin list --json")
    if not isinstance(listed, list):
        die(1, "não consegui listar os plugins do servidor")
    have = {p.get("id") for p in listed if isinstance(p, dict)}
    for p in PLUGINS:
        if f"{p}@{MARKET}" not in have:
            r = ssh(REMOTE_PATH + f"GIT_TERMINAL_PROMPT=0 timeout 120 claude plugin install {p}@{MARKET}", 150)
            if r.rc != 0:
                die(1, f"install {p} saiu {r.rc}: {_short(r.out + r.err, 200)}")
    again = remote_json("claude plugin list --json")
    if not isinstance(again, list):  # não ler a lista não é "faltam": são respostas diferentes
        die(1, "não consegui reler a lista de plugins do servidor depois de instalar")
    final = {p["id"]: p for p in again if isinstance(p, dict) and "id" in p}
    bad = [p for p in PLUGINS if not (f"{p}@{MARKET}" in final and final[f"{p}@{MARKET}"].get("enabled") is True)]
    for p in PLUGINS:
        e = final.get(f"{p}@{MARKET}", {})
        print(f"{p}@{MARKET}\t{e.get('version', '?')}\tenabled={e.get('enabled', '?')}")
    if bad:
        die(1, f"faltam ou estão desligados no servidor: {', '.join(bad)}")
    return 0


# ---------------------------------------------------------------- bundle

BUNDLE_OUT = "gt-remote/bundle-out"  # cópia verificada do OUT no servidor; só este comando escreve aqui (o único rsync --delete é ali)
# Roda NO servidor (python3 -I - OUT RROOT RHOME MERGED ALLOWED < este texto): instala cada arquivo do manifesto onde manifest.install
# manda e confere o sha256 e o bit de execução depois. NÃO apaga o que o bundle não pôs (RROOT/work é de outras fatias); o único
# apagar é o de arquivo que o bundle ANTERIOR instalou e o novo não tem. role/* fica em OUT: quem monta o diretório da sessão o coloca.
INSTALL_PY = r"""
import hashlib, json, os, sys
out, rroot, rhome, merged, allowed = sys.argv[1:6]
allowed = set(json.loads(allowed))
roots = (os.path.normpath(rroot) + "/city/", os.path.normpath(rhome) + "/.claude/")
def sha(p):
    with open(p, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()
def dest(rel):
    if ".." in rel.split("/"):
        sys.exit("caminho com .. no manifesto: " + rel)
    if rel == "city/settings.json":
        return rroot + "/city/settings.json"
    if rel.startswith("home/.claude/"):
        return rhome + "/.claude/" + rel[len("home/.claude/"):]
    if rel.startswith("role/"):
        return None
    sys.exit("camada desconhecida no manifesto: " + rel)
def inside(d):
    return any(os.path.normpath(d).startswith(r) for r in roots)
def linked(d):
    x = os.path.normpath(d)
    base = next(r for r in roots if x.startswith(r))
    while len(x) >= len(base) - 1:
        if os.path.islink(x):
            return True
        x = os.path.dirname(x)
    return False
m = json.load(open(out + "/manifest.json"))
plan = {}
for rel, info in m["files"].items():
    d = dest(rel)
    if d is None:
        continue
    if not inside(d):
        sys.exit("destino fora das raizes do bundle: " + d)
    if linked(d):
        sys.exit("symlink no destino: " + d)
    plan[d] = (merged if rel == "home/.claude/settings.json" else out + "/" + rel, info["exec"])
sp = rhome + "/.claude/settings.json"
if os.path.lexists(sp):
    try:
        with open(sp) as f:
            cur = json.load(f)
    except (OSError, ValueError) as e:
        sys.exit("settings.json do servidor ilegivel: %s" % e)
    if not isinstance(cur, dict):
        sys.exit("settings.json do servidor nao e um objeto")
    extra = sorted(set(cur) - allowed)
    if extra:
        sys.exit("settings.json do servidor tem chaves que o bundle nao conhece (%s); nao sobrescrevo" % ",".join(extra))
recp = rhome + "/gt-remote/bundle-installed.json"
try:
    with open(recp) as f:
        prev = json.load(f)
    if not isinstance(prev, list) or not all(isinstance(x, str) for x in prev):
        raise ValueError("forma")
except FileNotFoundError:
    prev = []
except (OSError, ValueError):
    prev = None
for d, (src, ex) in sorted(plan.items()):
    os.makedirs(os.path.dirname(d), exist_ok=True)
    with open(src, "rb") as f:
        data = f.read()
    tmp = d + ".bundle-tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.chmod(tmp, 0o755 if ex else 0o644)
    os.replace(tmp, d)
bad = [d for d, (src, ex) in plan.items() if sha(d) != sha(src) or bool(os.stat(d).st_mode & 0o100) != bool(ex)]
if bad:
    sys.exit("depois de copiar, nao batem: " + ", ".join(sorted(bad)))
gone = kept = 0
if prev is None:
    print("registro anterior ilegivel: nada removido")
else:
    for d in sorted(set(prev) - set(plan)):
        if not os.path.lexists(d):
            continue
        if inside(d) and not linked(d) and os.path.isfile(d):  # linked() olha o proprio arquivo e cada pasta acima: um symlink no caminho levaria o remove para fora das raizes
            os.remove(d)
            gone += 1
        else:
            kept += 1  # existe, o bundle anterior o pos, mas nao e arquivo comum dentro das raizes: fica, e conta
tmp = recp + ".tmp"
with open(tmp, "w") as f:
    json.dump(sorted(plan), f)
os.replace(tmp, recp)
print("ok %d arquivos, %d removidos (do bundle anterior)" % (len(plan), gone) + (", %d NAO removidos (fora das raizes, symlink no caminho ou nao e arquivo)" % kept if kept else ""))
"""


def merged_home_settings(path: str) -> dict:
    try:
        with open(path) as f:
            base = json.load(f)
    except (OSError, ValueError) as e:  # ausente, ilegível ou não-JSON: nada a mesclar com segurança → recusa (nunca vira "{}")
        die(3, f"{path} não é JSON legível ({type(e).__name__}): não há settings de casa para levar ao servidor")
    if not isinstance(base, dict):
        die(3, f"{path} não é um objeto JSON")
    clash = [k for k in PLUGIN_KEYS if k in base]
    if clash:
        die(3, f"o bundle já traz {', '.join(clash)}; não sobrescrevo (decida de quem é a chave)")
    base["enabledPlugins"] = {f"{p}@{MARKET}": True for p in PLUGINS}
    base["extraKnownMarketplaces"] = {MARKET: {"source": {"source": "github", "repo": MARKET_REPO}}}
    return base


def run(argv, what: str) -> None:
    p = subprocess.run(argv)
    if p.returncode != 0:
        die(1, f"{what} saiu {p.returncode}")


def cmd_push_bundle(a) -> int:
    out = os.path.realpath(a.out)
    build = [sys.executable, "-I", BUILDER, "build", "--city", CITY, "--claude-home", os.path.expanduser("~/.claude"), "--role", a.role,
             "--role-dir", a.role_dir, "--remote-root", RROOT, "--remote-home", RHOME, "--out", out]
    run(build + (["--skills"] if a.skills else []), "remote-bundle-build build")
    run([sys.executable, "-I", BUILDER, "verify", out], "remote-bundle-build verify (mini)")
    with open(os.path.join(out, "manifest.json")) as f:
        want = json.load(f).get("bundle_hash")
    if not isinstance(want, str) or not SHA_RE.fullmatch(want):
        die(3, "manifest.json sem bundle_hash legível")
    home_settings = os.path.join(out, "home", ".claude", "settings.json")
    merged = merged_home_settings(home_settings)
    with open(home_settings) as f:
        allowed = sorted(set(json.load(f)) | set(PLUGIN_KEYS) | set(OWN_KEYS))  # third-state-waiver: merged_home_settings() acabou de abrir e validar ESTE arquivo (ausente/ilegível/não-JSON já saiu com 3 lá)
    stage, q = f"{RHOME}/{BUNDLE_OUT}", shlex.quote
    # vazio → arquivo ausente (o `[ -e ]` sai 3) ou sem texto: não há nada de seu a preservar; falhou/ilegível → ssh caiu (None/255), o cat não leu (1) ou
    # qualquer outro rc: NÃO sei o que há lá, e o install troca o arquivo — recusa, em vez de mesclar como se estivesse vazio e apagar tema/notificação
    sj = f"{q(RHOME)}/.claude/settings.json"
    r = ssh(f"[ -e {sj} ] || exit 3; cat {sj}")
    if r.rc not in (0, 3):
        die(1, f"não consegui ler o settings.json do servidor (ssh rc={r.rc}{', timeout' if r.timed_out else ''}): {_short(r.err, 120)}; "
               "recuso mesclar às cegas (nada foi instalado)")
    try:
        cur = json.loads(r.out) if r.rc == 0 and r.out.strip() else {}
    except ValueError:
        # texto que não é JSON NÃO é "vazio": mesclar {} apagaria tema/notificação do servidor como se não existissem — recusa aqui, antes do rsync
        die(1, f"settings.json do servidor existe mas não é JSON ({_short(r.out, 80)}): recuso mesclar às cegas (nada foi instalado)")
    merged.update({k: cur[k] for k in OWN_KEYS if isinstance(cur, dict) and k in cur and k not in merged})
    r = ssh(f"mkdir -p {q(stage)} {q(RHOME + '/gt-remote/bin')}")
    if r.rc != 0:
        die(1, f"mkdir no servidor saiu {r.rc}: {_short(r.err, 160)}")
    run(["rsync", "-a", "--delete", "-e", "ssh -o BatchMode=yes -o ConnectTimeout=10", out + "/", f"{HOST}:{stage}/"], "rsync do bundle")
    with open(BUILDER, "rb") as f:
        r = ssh(f"cat > {q(RHOME)}/gt-remote/bin/remote-bundle-build.py && chmod 755 {q(RHOME)}/gt-remote/bin/remote-bundle-build.py", stdin=f.read())
    if r.rc != 0:
        die(1, f"não consegui levar o builder: {_short(r.err, 160)}")
    r = ssh(f"python3 -I {q(RHOME)}/gt-remote/bin/remote-bundle-build.py verify {q(stage)}")
    if r.rc != 0:
        die(1, f"verify NO SERVIDOR saiu {r.rc}: {_short(r.out + r.err, 200)}")
    r = ssh(f"python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[\"bundle_hash\"])' {q(stage)}/manifest.json")
    if r.rc != 0 or r.out.strip() != want:
        die(1, f"bundle_hash do servidor {r.out.strip()[:16]!r} != o do mini {want[:16]}")
    mpath = f"{RHOME}/gt-remote/home-settings.merged.json"
    r = ssh(f"cat > {q(mpath)}", stdin=(json.dumps(merged, indent=2, sort_keys=True) + "\n").encode())
    if r.rc != 0:
        die(1, f"não consegui gravar o settings mesclado: {_short(r.err, 160)}")
    r = ssh(f"python3 -I - {q(stage)} {q(RROOT)} {q(RHOME)} {q(mpath)} {q(json.dumps(allowed))}", stdin=INSTALL_PY.encode())
    if r.rc != 0:
        die(1, f"instalação no servidor saiu {r.rc}: {_short(r.out + r.err, 240)}")
    log(f"bundle {want[:12]} instalado e conferido no servidor: {_short(r.out, 120)}")
    print(f"bundle_hash {want[:12]} no servidor (verify lá = 0); {_short(r.out, 120)}; plugins {', '.join(PLUGINS)} no settings")
    return 0


# ---------------------------------------------------------------- o guarda de clone NO servidor (ga-2w0hiow)

GUARD_NAME = "remote-clone-guard.py"
GUARD_SRC = os.environ.get("HETZNER_CLONE_GUARD") or os.path.join(HERE, GUARD_NAME)  # o do repositório, ao lado deste script: o MESMO arquivo que o provider confere em real_gate; só o selftest troca
GUARD_DEST = f"{RHOME}/.claude/hooks/{GUARD_NAME}"
SYNC_FILE = os.path.join(STATE_DIR, "hetzner-guard-sync.state.json")
SYNC_LOCK = os.path.join(STATE_DIR, "hetzner-guard-sync.lock")
SYNC_NOTIFY_EVERY = 3600  # o mesmo desfecho ruim avisa no máximo uma vez por hora
SYNC_UNKNOWN_ALARM = 1800  # "não consegui saber" por tanto tempo seguido também avisa
SYNC_RETRY = 1800  # guarda que reprovou o --selfcheck do servidor não é reinstalado em laço: espera isto, ou o guarda do repositório mudar
SYNC_TIMEOUT = _env_int("HETZNER_SYNC_TIMEOUT", 90)  # a instalação leva o --selfcheck do guarda no servidor
# Roda NO servidor com o guarda novo na ENTRADA PADRÃO e imprime UMA linha: OK | REVERTIDO <texto> | FALHOU <texto>. Grava ao lado (mesma pasta), confere o sha do que gravou, guarda o anterior em .sync-bak,
# troca por mv (atômico: sessão em andamento segue com o inode velho) e roda o --selfcheck do guarda NOVO contra o settings do servidor; se reprova, devolve o anterior (ou retira o novo se não havia).
SYNC_SH = (
    'set -u; umask 022; g=%(g)s; st=%(st)s; tmp="$g.sync-tmp"; bak="$g.sync-bak"; trap \'rm -f "$tmp"\' EXIT; '
    'mkdir -p "$(dirname "$g")" || { echo "FALHOU mkdir"; exit 0; }; '
    'cat > "$tmp" || { echo "FALHOU gravar"; exit 0; }; chmod 755 "$tmp" || { echo "FALHOU chmod"; exit 0; }; '
    'h=$( { sha256sum "$tmp" || shasum -a 256 "$tmp"; } 2>/dev/null | cut -d" " -f1 ); '
    '[ "$h" = %(want)s ] || { echo "FALHOU o que gravei tem sha ${h:-ilegivel}, nao o do repositorio"; exit 0; }; '
    'had=0; if [ -e "$g" ]; then cp -p "$g" "$bak" || { echo "FALHOU backup"; exit 0; }; had=1; fi; '
    'mv -f "$tmp" "$g" || { echo "FALHOU mv"; exit 0; }; '
    'o=$(python3 -I "$g" --selfcheck "$st" 2>&1); rc=$?; o=$(printf %%s "$o" | tr "\\n" " " | cut -c1-300); '
    'if [ "$rc" = 0 ]; then echo OK; exit 0; fi; '
    'if [ "$had" = 1 ]; then mv -f "$bak" "$g" && echo "REVERTIDO selfcheck rc=$rc: $o" || echo "FALHOU reverter (selfcheck rc=$rc): $o"; '
    'else rm -f "$g" && echo "REVERTIDO (nao havia guarda antes) selfcheck rc=$rc: $o" || echo "FALHOU remover o guarda novo (selfcheck rc=$rc): $o"; fi'
)


class SyncLock:
    """Uma sincronização por vez e SEM esperar: a trava do gate (Lock) espera até LOCK_WAIT s, e uma sincronização lenta o deixaria 'unknown'."""

    def __enter__(self):
        os.makedirs(STATE_DIR, exist_ok=True)
        self.f = open(SYNC_LOCK, "a")
        try:
            fcntl.flock(self.f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.got = True
        except OSError:
            self.got = False
        return self

    def __exit__(self, *_):
        self.f.close()


def guard_src():
    """(bytes, None) do guarda do repositório, ou (None, motivo)."""
    # vazio → (None, "vazio": instalar um guarda vazio tiraria a trava); falhou/ilegível → (None, o erro): nunca vira "igual" nem "ausente"
    try:
        with open(GUARD_SRC, "rb") as f:
            data = f.read()
    except OSError as e:
        return None, f"não consegui ler o guarda do repositório {GUARD_SRC}: {e.strerror or e}"
    if not data.strip():
        return None, f"o guarda do repositório {GUARD_SRC} está vazio"
    return data, None


def guard_on_host():
    """('sha', hex) | ('absent', '') | ('unknown', motivo). Só a linha `SHA <64 hex>` vira sha; ssh fora, rc ≠ 0, linha que não conheço, symlink e sha que não calculou são 'unknown'."""
    # vazio → "unknown" (resposta sem linha não diz que o arquivo falta); falhou/ilegível → "unknown": não é "ausente" (sobrescreveria) nem "igual" (deixaria passar)
    r = ssh('g=' + shlex.quote(GUARD_DEST) + '; [ -L "$g" ] && { echo SYMLINK; exit 0; }; [ -e "$g" ] || { echo ABSENT; exit 0; }; '
            'h=$( { sha256sum "$g" || shasum -a 256 "$g"; } 2>/dev/null | cut -d" " -f1 ); [ "${#h}" = 64 ] && echo "SHA $h" || echo UNREADABLE')
    if r.conn_failed:
        return "unknown", "ssh não chegou ao servidor" + (" (timeout)" if r.timed_out else f" (rc={r.rc} {_short(r.err, 80)})")
    lines = r.out.strip().splitlines()
    if r.rc != 0 or len(lines) != 1:
        return "unknown", f"resposta do servidor que não reconheço (rc={r.rc}): {_short(r.out + r.err, 120)}"
    if lines[0] == "ABSENT":
        return "absent", ""
    m = re.fullmatch(r"SHA ([0-9a-f]{64})", lines[0])
    if m:
        return "sha", m.group(1)
    why = {"SYMLINK": "o guarda do servidor é um symlink: não mexo", "UNREADABLE": "o guarda do servidor existe mas não consegui calcular o sha dele"}
    return "unknown", why.get(lines[0]) or f"linha do servidor que não reconheço: {_short(lines[0], 80)}"


def guard_apply(data: bytes, want: str):
    """('ok', '') | ('reverted', texto) | ('failed', texto) | ('unknown', texto)."""
    script = SYNC_SH % {"g": shlex.quote(GUARD_DEST), "st": shlex.quote(f"{RHOME}/.claude/settings.json"), "want": want}
    r = ssh(script, timeout=SYNC_TIMEOUT, stdin=data)
    # vazio/ilegível → "unknown" (sem a linha esperada não sei se o guarda foi trocado); ssh que cai no meio → "unknown": o servidor pode ter ficado como estava OU trocado, a próxima leitura converge
    if r.conn_failed:
        return "unknown", ("a ssh caiu durante a instalação" + (" (timeout)" if r.timed_out else f" (rc={r.rc})")
                           + ": o guarda do servidor pode ter ficado como estava OU trocado, confira com sync-guard --check")
    lines = r.out.strip().splitlines()
    if r.rc != 0 or len(lines) != 1:
        return "unknown", f"resposta da instalação que não reconheço (rc={r.rc}): {_short(r.out + r.err, 160)}"
    ln = lines[0]
    if ln == "OK":
        return "ok", ""
    if ln.startswith("REVERTIDO "):
        return "reverted", _short(ln[len("REVERTIDO "):], 300)
    if ln.startswith("FALHOU "):
        return "failed", _short(ln[len("FALHOU "):], 300)
    return "unknown", f"resposta da instalação que não reconheço: {_short(ln, 160)}"


def sync_prev():
    """O último desfecho gravado."""
    # vazio/ausente → {} (sem histórico: o aviso pode sair de novo); falhou/ilegível ou que não é objeto → {} (idem: avisar a mais é o lado seguro de um alarme)
    try:
        with open(SYNC_FILE) as f:
            d = json.load(f)
    except (OSError, ValueError):
        return {}
    return d if isinstance(d, dict) else {}


def sync_done(state: str, msg: str, rc: int, want=None, event: bool = False) -> int:
    """Imprime, loga, grava o desfecho e, só DEPOIS de gravar (o aviso se apoia no arquivo para não repetir), avisa. state ∈ ok | stale | failed | unknown.
    Avisam `stale` e `failed` (uma vez por hora por desfecho igual) e `event` (o guarda do servidor foi trocado). `unknown` (ssh fora, resposta ilegível) só avisa depois de
    SYNC_UNKNOWN_ALARM segundos SEGUIDOS sem saber: um detector que não sabe para sempre é silêncio (e o ssh fora de um minuto não vale um aviso)."""
    now = time.time()
    print(f"sync-guard: {state}: {msg}")
    log(f"sync-guard {state}: {msg}")
    prev = sync_prev()
    key = f"{state}:{msg}"
    notified = prev.get("notified_at") if prev.get("key") == key else None
    notified = notified if isinstance(notified, (int, float)) and not isinstance(notified, bool) else None
    since = prev.get("since") if prev.get("state") == state else None  # desde quando o desfecho é este estado (ilegível → agora: o relógio do alarme recomeça)
    since = since if isinstance(since, (int, float)) and not isinstance(since, bool) and since <= now else now
    loud = event or state in ("stale", "failed") or (state == "unknown" and now - since >= SYNC_UNKNOWN_ALARM)
    will = loud and (event or notified is None or now - notified >= SYNC_NOTIFY_EVERY)
    try:
        os.makedirs(STATE_DIR, exist_ok=True)
        with open(SYNC_FILE + ".tmp", "w") as f:
            json.dump({"state": state, "msg": msg, "key": key, "at": now, "since": since, "want": want, "notified_at": now if will else notified}, f)
        os.replace(SYNC_FILE + ".tmp", SYNC_FILE)
    except OSError as e:
        print(f"hetzner-claude: não consegui gravar {SYNC_FILE} ({e}): sem aviso nesta rodada", file=sys.stderr)
        return rc
    if will:
        try:
            subprocess.run(["notify", "-t", "Hetzner guarda", f"guarda de clone do servidor: {state}: {msg}"[:180]], capture_output=True, timeout=20, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError) as e:
            log(f"notify falhou: {e}")
    return rc


def cmd_sync_guard(a) -> int:
    try:
        data, why = guard_src()
        if data is None:
            return sync_done("unknown", why, 3)
        want = hashlib.sha256(data).hexdigest()
        with SyncLock() as lk:
            if not lk.got:
                return sync_done("unknown", "outra sincronização em andamento (a trava do sync-guard está tomada): não espero nem mexo no servidor", 3)
            kind, have = guard_on_host()
            if kind == "unknown":
                return sync_done("unknown", have, 3)
            if kind == "sha" and have == want:
                return sync_done("ok", f"em dia ({want[:12]})", 0, want)
            what = "ausente no servidor" if kind == "absent" else f"servidor {have[:12]} != repositório {want[:12]}"
            if a.check:
                return sync_done("stale", f"desatualizado: {what} (sync-guard sem --check troca; ou push-bundle)", 1, want)
            prev = sync_prev()
            at = prev.get("at")
            if prev.get("state") == "failed" and prev.get("want") == want and isinstance(at, (int, float)) and not isinstance(at, bool) and 0 <= time.time() - at < SYNC_RETRY:
                print(f"sync-guard: failed: o servidor já reprovou este guarda do repositório há {int(time.time() - at)}s ({prev.get('msg')}); "
                      f"não reinstalo em laço: espero {SYNC_RETRY}s ou o guarda do repositório mudar")
                return 1
            how, text = guard_apply(data, want)
            if how == "ok":  # só há .sync-bak quando havia um guarda antes (o script só o cria nesse caso)
                was = f"{have[:12]} -> " if kind == "sha" else "ausente -> "
                kept = f"; o anterior ficou em {GUARD_DEST}.sync-bak" if kind == "sha" else ""
                return sync_done("ok", f"atualizado ({was}{want[:12]}){kept}", 0, want, event=True)
            if how == "reverted":
                return sync_done("failed", f"o --selfcheck do servidor reprovou o guarda novo e ele foi revertido ({text})", 1, want)
            if how == "failed":
                return sync_done("failed", f"a instalação falhou no servidor: {text}", 1, want)
            return sync_done("unknown", text, 3)
    except Exception as e:  # noqa: BLE001 — falha inesperada NUNCA vira "em dia": exit 3 e diz por quê
        return sync_done("unknown", f"erro interno: {type(e).__name__}: {_short(str(e), 120)}", 3)


def cmd_canary(a) -> int:
    cmd = (REMOTE_PATH + f'd={shlex.quote(RHOME)}/gt-remote/canary; mkdir -p "$d" && cd "$d" || exit 125; '
           f'timeout 100 claude -p "Responda apenas: OK" --settings {shlex.quote(RROOT)}/city/settings.json --dangerously-skip-permissions '
           f'--tools "" --model sonnet --output-format json --no-session-persistence </dev/null')  # sem ferramenta nenhuma: o canary só precisa responder
    state, why = probe(cmd)
    print(f"canary: {state}" + (f": {why}" if why else ""))
    return 0 if state == "ok" else 1


# ---------------------------------------------------------------- provas sobre a credencial do mini

INFO_ONLY = "keychain_mdat"


def fingerprint() -> dict:
    fp = {}
    try:
        with open(os.path.expanduser("~/.claude.json")) as f:
            o = json.load(f).get("oauthAccount")
        fp["oauthAccount_sha256_16"] = "absent" if o is None else hashlib.sha256(json.dumps(o, sort_keys=True).encode()).hexdigest()[:16]
    except (OSError, ValueError, AttributeError):
        fp["oauthAccount_sha256_16"] = "unknown"
    fp["keychain_mdat"] = "n/a"
    if sys.platform == "darwin":
        fp["keychain_mdat"] = "unknown"
        try:  # sem -g e sem -w: o macOS devolve só atributos, nunca o segredo
            p = subprocess.run(["security", "find-generic-password", "-s", "Claude Code-credentials"], capture_output=True, text=True, timeout=15, stdin=subprocess.DEVNULL)
            m = re.search(r'"mdat"<timedate>=\S+\s+"(\d{14}Z)', p.stdout)
            if p.returncode == 0 and m:
                fp["keychain_mdat"] = m.group(1)
        except (OSError, subprocess.SubprocessError):
            pass
    return fp


def cmd_fingerprint(a) -> int:
    now = fingerprint()
    if a.save:
        if now["oauthAccount_sha256_16"] == "unknown":  # um "antes" desconhecido só falharia depois, no --compare, sem dizer por quê
            print("hetzner-claude: NÃO SEI o oauthAccount do mini (~/.claude.json ilegível): não gravei o 'antes'", file=sys.stderr)
            return 3
        try:
            with open(a.save, "w") as f:
                json.dump(now, f, sort_keys=True)
        except OSError as e:
            die(3, f"não consegui gravar {a.save}: {e}")
        print(json.dumps(now, sort_keys=True))
        return 0
    if not a.compare:
        print(json.dumps(now, sort_keys=True))
        return 0
    try:
        with open(a.compare) as f:
            before = json.load(f)
    except (OSError, ValueError) as e:
        die(3, f"não consegui ler {a.compare}: {e}")
    if not isinstance(before, dict):  # JSON válido que não é um "antes": sair 1 aqui seria dizer MUDOU
        die(3, f"{a.compare} não é um objeto JSON de impressão")
    rc = 0
    for k in sorted(set(now) | set(before)):
        b, n = before.get(k, "unknown"), now.get(k, "unknown")
        if k == INFO_ONLY:  # o mini renova o próprio token o dia todo: o mdat anda sozinho (medido 14/10: 16:29Z -> 22:32Z em 12 min)
            print(f"{k}: antes={b} depois={n} -> só informa, não decide")
            continue
        verdict = "igual" if b == n and "unknown" not in (b, n) else ("NÃO SEI" if "unknown" in (b, n) else "MUDOU")
        print(f"{k}: antes={b} depois={n} -> {verdict}")
        rc = max(rc, {"igual": 0, "MUDOU": 1, "NÃO SEI": 3}[verdict])
    return rc


def cmd_leak_scan(a) -> int:
    """Tudo que não foi lido é dito, e nada do que não foi lido pode parecer limpo: symlink para fora, não-arquivo, ilegível, raiz que não rendeu nada."""
    hits, unreadable, files, links = [], [], 0, 0
    reals = [os.path.realpath(r) for r in a.paths]

    def covered(p: str) -> bool:  # alvo existente DENTRO de uma raiz varrida: o walk já leu o alvo de verdade
        t = os.path.realpath(p)
        return os.path.exists(t) and any(t == r or t.startswith(r + os.sep) for r in reals)

    def scan(p: str, follow: bool = False) -> None:  # follow: arquivo dado na linha de comando é lido mesmo sendo symlink
        nonlocal files, links
        try:
            st = os.stat(p) if follow else os.lstat(p)
            if stat.S_ISLNK(st.st_mode):
                links += 1
                if not covered(p):
                    unreadable.append(p + " (symlink para fora do que foi varrido, não seguido)")
                return
            if not stat.S_ISREG(st.st_mode):  # FIFO/socket/dispositivo: abrir pendura (FIFO) ou não acaba (/dev/zero)
                unreadable.append(p + " (não é arquivo comum)")
                return
            if st.st_size > 20_000_000:
                unreadable.append(p + " (maior que 20 MB)")
                return
            with open(p, "rb") as f:
                data = f.read()
        except OSError:
            unreadable.append(p)
            return
        files += 1
        n = sum(len(rx.findall(data)) for rx in TOKEN_RES)
        if n:
            hits.append((p, n))

    for root in a.paths:
        before_files, before_bad = files, len(unreadable)
        if os.path.isfile(root):
            scan(root, follow=True)
        else:
            for dp, dn, fn in os.walk(root, onerror=lambda e: unreadable.append(str(e.filename))):
                for d in dn:  # symlink para PASTA vem em dirnames e o walk não entra nele: sem isto ele não era lido nem contado
                    if os.path.islink(os.path.join(dp, d)):
                        scan(os.path.join(dp, d))
                for name in fn:
                    scan(os.path.join(dp, name))
        if files == before_files and len(unreadable) == before_bad:  # raiz que não rendeu arquivo nem erro (pasta vazia): não olhou nada
            unreadable.append(root + " (nenhum arquivo lido)")
    for p, n in hits:
        print(f"ACHOU formato de token: {p} ({n})")
    for p in unreadable:
        print(f"NÃO CONSEGUI LER: {p}")
    print(f"{files} arquivos lidos, {len(hits)} com formato de token, {len(unreadable)} ilegíveis, {links} symlinks não seguidos")
    return 1 if hits else (3 if unreadable or files == 0 else 0)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="hetzner-claude", description=__doc__.split("\n")[0])
    sp = ap.add_subparsers(dest="cmd", required=True)
    sp.add_parser("gate").set_defaults(fn=cmd_gate)
    s = sp.add_parser("status")
    s.add_argument("--fresh", action="store_true")
    s.add_argument("--probe", action="store_true")
    s.set_defaults(fn=cmd_status)
    s = sp.add_parser("install-claude")
    s.add_argument("--installer-sha256", required=True)
    s.add_argument("--version")
    s.set_defaults(fn=cmd_install_claude)
    sp.add_parser("plugins").set_defaults(fn=cmd_plugins)
    s = sp.add_parser("push-bundle")
    s.add_argument("--role", required=True)
    s.add_argument("--role-dir", required=True)
    s.add_argument("--out", required=True)
    s.add_argument("--skills", action="store_true")
    s.set_defaults(fn=cmd_push_bundle)
    s = sp.add_parser("sync-guard")
    s.add_argument("--check", action="store_true")
    s.set_defaults(fn=cmd_sync_guard)
    sp.add_parser("canary").set_defaults(fn=cmd_canary)
    s = sp.add_parser("fingerprint")
    g = s.add_mutually_exclusive_group()
    g.add_argument("--save")
    g.add_argument("--compare")
    s.set_defaults(fn=cmd_fingerprint)
    s = sp.add_parser("leak-scan")
    s.add_argument("paths", nargs="+")
    s.set_defaults(fn=cmd_leak_scan)
    a = ap.parse_args(argv)
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
