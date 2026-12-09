#!/usr/bin/env -S python3 -I
"""machine-health-hourly.py — saúde horária das máquinas: o claude LOGA de verdade, as versões não se afastam, a sessão remota NASCE. Alarme na hora, não silêncio (ga-3gh8dx7.3, épico ga-3gh8dx7). Python 3.9+, só biblioteca padrão.

Contents
  Por quê · O que mede · Estados e alarme · Veto · Segurança · Env · Códigos

POR QUÊ  08/12: o MBP passou o dia com 0 sessões (claude 2.1.143, login expirado, sessões morrendo ao iniciar) e ninguém soube até o Athos perguntar às 18:5x. Este job mede de hora em hora o que a sessão precisa.
O QUE MEDE  o mini (local) e cada host de .gc/session-ssh.json (mbp, mini16, hetzner...). (1) LOGIN: UMA chamada de modelo real (`claude -p`, haiku) com a chave da conta 'current' do pool (a que a sessão leva no host com claude_account; o host sem o bloco recebe a mesma chave e a medida vale para a conta do pool, não para o login local dele; acct_email/acct_key do
  provider); a resposta é classificada pelo classify_probe do hetzner-claude.py (ok · quota · expired · unknown). (2) VERSÃO do `claude --version` contra a MAIOR vista entre as máquinas (só a linha INTEIRA de versão conta; outro texto nunca entra na comparação: «claude não roda» = falha, ou não sei se a chamada de modelo respondeu): igual = ok, até MHH_VERSION_LAG_MAX (30) atrás = aviso,
  mais que isso = falha (o 2.1.143 do MBP contra o 2.1.339 do mini cai aqui). (3) ÚLTIMA TENTATIVA de sessão do host nas últimas 2 h (<estado>/<host>/events.jsonl): `started` que morreu em 5 min com saída de falha, ou recusa de preparo/login,
  = falha; parou em 5 min com o .exit ilegível ou vazio = não sei; sem tentativa = nada a julgar; uma falha já tratada (starts_ack no estado) não pesa duas vezes, senão o veto nunca deixaria o host provar que voltou. (4) PRESENÇA/TETO: o veredito do provider (gate_check/admission_check, SEM o veto
  daqui, para o host poder voltar) diz se o host DEVERIA estar produzindo; host que dorme (o MBP) que o gate recusa não é sondado: `idle`. Vale QUALQUER ok:false do gate, não só a política (Athos nele, pausa, bandeira): «MBP fora do ar», o prazo de 60 s e a checagem que não rodou também (notebook fechado não alarma); idle_streak conta as rodadas seguidas.
ESTADOS E ALARME  healthy · sick (algum item falhou, ou cota) · unknown (sem falha medida, mas algo não se leu) · idle. Três estados por leitura: não lido NUNCA vira ok nem falha. sick novo: bead P0 (1 por host, rótulo machine-health:<host>,
  dedupe pelo rótulo, sem exec:auto: quem decide é o Mayor) e UM notify P4 por rodada, só para host que DEVERIA produzir e nunca por cota (regra da cidade). unknown 3 rodadas seguidas num host que deveria produzir (ou cujo veredito de presença não se leu): notify (cego há 3 h).
  Rodada cega (config ou provider ilegível, ou defeito do job): notify (1 a cada 6 h, contado só se o notify saiu) e exit 1. Recuperou: comentário na bead (quem a fecha é gente: fechar sozinho faria a bead pular em host que oscila). bd que falha: bead_pending, repete na rodada seguinte; comentário de recuperação recusado: recover_pending, idem. Notify que falha: notify_pending, sai na rodada seguinte.
VETO  sick em host do provider (o oráculo do Pilot e a lib de revisores leem `gc-session-ssh gate <host>` no mbp e no mini16, e `hetzner-claude.py gate` no hetzner com claude_account; os dois leem o veto) grava <GC_HEALTH_DIR ou cidade/.gc/machine-health>/veto-<host>.json {until, reason}; o provider
  lê (health_veto) e recusa gate e start; o hetzner-claude.py o lê em current() (host com claude_account). Vale 3 h e a cada rodada o prazo de um veto de host doente renova, até quando ele não se mediu de novo (idle/unknown); healthy o apaga.
SEGURANÇA  a chave vai pela ENTRADA PADRÃO do ssh (`read` no host), nunca argv, arquivo, estado, log, bead ou notify; todo texto de saída passa por KEY_RE. Só o `claude -p` (centavos) e leituras: nada é escrito no host além da pasta da sonda.
Env: GC_HEALTH_DIR (estado e vetos) · GC_SSH_CONFIG (config do provider) · GC_CITY_PATH · MHH_VERSION_LAG_MAX · MHH_PROBE_S · MHH_STARTS_WINDOW_S · de teste: MHH_BD · MHH_NOTIFY · MHH_CLAUDE (o claude do mini).
CÓDIGOS  0 rodou (host doente NÃO muda o código: o alarme é o notify e a bead) · 1 rodada cega · 2 uso.
"""
from __future__ import annotations

import argparse
import calendar
import fcntl
import importlib.machinery
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.realpath(__file__))
CITY = os.environ.get("GC_CITY_PATH") or os.path.dirname(HERE)
OUT = os.environ.get("GC_HEALTH_DIR") or os.path.join(CITY, ".gc", "machine-health")  # pasta e nome do arquivo (veto-<host>.json) são os que o gc-session-ssh lê em health_veto: GC_HEALTH_DIR, senão <cidade>/.gc/machine-health
BD, NOTIFY = os.environ.get("MHH_BD", "bd"), os.environ.get("MHH_NOTIFY", "notify")
MARK, KEY_RE = "@@MHH@@ ", re.compile(r"sk-ant-[A-Za-z0-9_-]+")
VER_RE = re.compile(r"([0-9]{1,6})\.([0-9]{1,6})\.([0-9]{1,6})(?: \(Claude Code\))?")  # a linha INTEIRA do `claude --version` ("2.1.302 (Claude Code)"), só ASCII e sem número gigante: uma tripla no MEIO de um erro (caminho .../v20.11.0/bin/claude) não é versão
FAIL_EXIT = re.compile(r"(saiu com [1-9]|comando não encontrado|zdot ausente)")  # o .exit da sessão que morreu: o texto que o launcher do provider grava
FAIL_REFUSAL = ("preparo do worktree", "gui_agent:")  # recusas que são FALHA do host; as de política (Athos no MBP, pausa, teto, saúde) não são
VETO_TTL, EARLY_S, MINI, HC = 10800, 300, "mini", None


def env_int(name: str, default: int, lo: int = 0) -> int:
    raw = os.environ.get(name, "")  # vazio ou ilegível (não é inteiro, abaixo do mínimo) → o padrão: erro de digitação nunca vira "sem tolerância" nem prazo zero
    return int(raw) if raw.isascii() and raw.isdigit() and int(raw) >= lo else default


LAG_MAX, PROBE_S, WINDOW_S = env_int("MHH_VERSION_LAG_MAX", 30), env_int("MHH_PROBE_S", 150, 5), env_int("MHH_STARTS_WINDOW_S", 7200, 60)


def one(s, n: int = 160) -> str:
    return KEY_RE.sub("sk-ant-***", " ".join(str(s).split()))[:n]


def load(path: str, name: str):
    loader = importlib.machinery.SourceFileLoader(name, path)
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(mod)
    return mod


def sh(argv: list, timeout: int = 90, data: bytes = None):
    """(rc, stdout, stderr); rc None = nem rodou ou estourou o prazo (nunca um rc inventado)."""
    try:
        p = subprocess.run(argv, capture_output=True, timeout=timeout, **({"input": data} if data is not None else {"stdin": subprocess.DEVNULL}))
    except (subprocess.TimeoutExpired, OSError) as e:
        return None, "", f"{e.__class__.__name__}: {one(e, 80)}"
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def notify(title: str, body: str) -> bool:
    """True = o notify saiu (rc 0). Qualquer outro rc (ou prazo, ou binário ausente) diz no stderr e devolve False: quem chama decide repetir, nunca dar o aviso por enviado."""
    rc = sh([NOTIFY, "-t", title, "-p", "4", body], 30)[0]
    if rc != 0:
        print(f"machine-health: o notify falhou (rc {rc}): {one(title + ': ' + body, 140)}", file=sys.stderr)
    return rc == 0


# ---------------------------------------------------------------- a sonda: UMA chamada ao host (ssh) ou ao mini (sh), a chave pela entrada padrão
def probe_cmd(path_extra: list, claude: str, workdir: str) -> str:
    """O texto que roda NO host. A chave é a 1ª linha da entrada padrão (`read`); sem chave (linha vazia) só lê a versão. perl alarm = prazo da chamada (o macOS não tem `timeout`)."""
    dirs = ":".join(list(path_extra) + ["$HOME/.local/bin", "$HOME/go/bin", "/opt/homebrew/bin", "/usr/local/bin"])
    return (f'PATH="{dirs}:$PATH"; export PATH; C={shlex.quote(claude)}; echo "{MARK}ver=$("$C" --version </dev/null 2>&1 | head -n 1)"; '
            f'IFS= read -r CLAUDE_CODE_OAUTH_TOKEN; [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || {{ echo "{MARK}nokey=1"; exit 0; }}; export CLAUDE_CODE_OAUTH_TOKEN; '
            f'd={shlex.quote(workdir)}; mkdir -p "$d" && cd "$d" || exit 125; '
            f'o=$(perl -e \'alarm shift; exec @ARGV or die "exec: $!\\n"\' 90 "$C" -p "Responda apenas: OK" --model haiku --output-format json --no-session-persistence --setting-sources local </dev/null 2>&1); r=$?; '
            f'echo "{MARK}rc=$r"; printf "{MARK}out=%s\\n" "$(printf %s "$o" | head -c 6000 | tr "\\n\\r" "  ")"')


def parse(out: str) -> dict:
    kv: dict = {}
    for ln in out.splitlines():  # linha de banner/ruído do ssh não tem a marca e some; a 1ª ocorrência de cada chave vale
        if ln.startswith(MARK):
            k, _, v = ln[len(MARK):].partition("=")
            kv.setdefault(k, v)
    return kv


def judge_login(kv: dict):
    # vazio (marcadores rc/out ausentes: o script morreu antes da chamada) → unknown; falhou/ilegível (rc que não é inteiro, classificador que não carregou) → unknown, nunca ok
    if "rc" not in kv or "out" not in kv:
        return "unknown", "o host não devolveu o resultado da chamada de modelo"
    if HC is None or not kv["rc"].lstrip("-").isdigit():
        return "unknown", "resultado da chamada de modelo ilegível (rc ou classificador)"
    st, why = HC.classify_probe(int(kv["rc"]), kv["out"])
    return {"ok": ("ok", ""), "quota": ("quota", one(why)), "expired": ("fail", one(why))}.get(st, ("unknown", one(why)))


def pool_key(mod, cfgs: list):
    """(chave, None) | (None, (estado, motivo)). Uma leitura por rodada. A mensagem do provider só traz o rc do `secret`, nunca o que ele escreveu."""
    # vazio (nenhum host com claude_account) → unknown: sem chave a chamada real não roda; falhou: NoKey (conta sem item no cofre) → fail; Fail (cofre fechado, pool ilegível) → unknown
    cfg = next((c for c in cfgs if c is not None and c.acct), None)
    if cfg is None:
        return None, ("unknown", "nenhum host da config segue o pool (claude_account): sem chave para a chamada real")
    try:
        return mod.acct_key(cfg, mod.acct_email(cfg)), None
    except mod.NoKey as e:
        return None, ("fail", one(e))
    except mod.Fail as e:
        return None, ("unknown", one(e))


# ---------------------------------------------------------------- (3) a última tentativa de sessão do host
def last_attempt(state_dir: str, now: float, ack: float):
    """(estado, motivo, ts da última falha). Só `started`/`refused` na janela e depois do `ack` (falha já tratada) contam; a última tentativa decide."""
    path = os.path.join(state_dir, "events.jsonl")
    # vazio (sem arquivo: o provider nunca abriu sessão aí) → none; falhou (arquivo que não abre) → unknown; linha ilegível não derruba a leitura, é pulada (a 1ª pode ter sido cortada pelo tail), mas arquivo SÓ com linhas ilegíveis → unknown
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 262144))
            lines = f.read().decode("utf-8", "replace").splitlines()[1 if size > 262144 else 0:]
    except FileNotFoundError:
        return "none", "sem eventos do provider", 0
    except OSError as e:
        return "unknown", f"events.jsonl ilegível ({e.__class__.__name__})", 0
    starts, stops, tries, good = {}, {}, [], 0
    for ln in lines:
        try:
            o = json.loads(ln)
            ts = calendar.timegm(time.strptime(o["ts"], "%Y-%m-%dT%H:%M:%SZ"))
            kind, name = o["event"], str(o.get("session", ""))
        except (ValueError, KeyError, TypeError):
            continue
        good += 1
        if kind == "stopped":
            stops[name] = (ts, str(o.get("exit", "")))
        elif not (now - WINDOW_S <= ts and ts > ack):
            continue
        elif kind == "started":
            starts[name] = ts
        elif kind == "refused" and str(o.get("reason", "")).startswith(FAIL_REFUSAL):
            tries.append((ts, "recusa: " + one(o.get("reason"), 100), "fail"))
    for name, ts in starts.items():
        sp = stops.get(name)
        early = sp is not None and 0 <= sp[0] - ts <= EARLY_S
        # vazio («sem arquivo .exit»: o lançador só grava o .exit quando registra uma falha; a ausência é «nenhuma falha registrada», que também é o que deixa uma sessão morta à força, e esta sonda não as distingue) → ok; falhou/ilegível (o provider disse «ilegível…» ou achou o .exit vazio, que o lançador nunca grava) → unknown: não se leu por que a sessão parou cedo
        if early and FAIL_EXIT.match(sp[1]):
            tries.append((ts, f"{name} morreu na largada ({one(sp[1], 60)})", "fail"))
        elif early and sp[1].startswith(("ilegível", "arquivo .exit vazio")):
            tries.append((ts, f"{name} parou em até {EARLY_S // 60} min e o .exit não disse por quê ({one(sp[1], 60)})", "unknown"))
        else:
            tries.append((ts, "", "ok"))
    if lines and not good:  # arquivo com conteúdo e NENHUMA linha legível não é «sem tentativa»: não sei
        return "unknown", "events.jsonl sem nenhuma linha legível", 0
    if not tries:
        return "none", "sem tentativa na janela", 0
    ts, why, kind = max(tries)
    when = f"a última tentativa ({int((now - ts) // 60)} min atrás)"
    return ("fail", f"{when} falhou: {why}", ts) if kind == "fail" else ("unknown", f"{when}: {why}", 0) if kind == "unknown" else ("ok", "a última tentativa abriu e ficou de pé", 0)


# ---------------------------------------------------------------- uma máquina
def gate_verdict(mod, cfg):
    """(ok, motivo) do provider SEM o veto daqui. ok None = não consegui saber."""
    # vazio (host sem regra de presença nem freio) → (True, ...): sem regra, deve produzir; falhou/ilegível (exceção do provider, veredito sem `ok` booleano) → (None, motivo): «deve produzir» fica DESCONHECIDO, nunca True
    try:
        v = mod.gate_check(cfg) if cfg.gate else mod.admission_check(cfg) if cfg.admission is not None else {"ok": True, "reason": "sem regra de presença"}
    except Exception as e:  # noqa: BLE001 — qualquer defeito do provider é «não sei», não derruba a rodada
        return None, f"o provider não respondeu o gate ({e.__class__.__name__}: {one(e, 100)})"
    ok = v.get("ok") if isinstance(v, dict) else None
    return (ok if isinstance(ok, bool) else None), one(v.get("reason", "") if isinstance(v, dict) else "")


def new_row(name: str, producing=None) -> dict:
    return {"host": name, "producing": producing, "skip": "", "ver": None, "bad_ts": 0, "veto_ok": False, "checks": {}}


def fill(r: dict, rc, out: str, err: str, key, pool_err, remote: bool) -> None:
    ck = r["checks"]
    if rc is None or (remote and rc == 255):  # prazo, binário ausente ou o próprio ssh (255): o host não respondeu — não sei login nem versão
        ck["login"] = ck["version"] = ("unknown", f"sem resposta do host ({one(err, 100)})")
        return
    kv = parse(out)
    # vazio (marcador ver ausente: o script morreu antes) → None = «versão não lida» (unknown); falhou/ilegível (texto sem versão, ex. «claude: not found») → vcheck diz fail «claude não roda»
    r["ver"] = kv.get("ver")
    ck["login"] = pool_err if pool_err else judge_login(kv) if key else ("unknown", "sem chave do pool")


def probe_host(mod, name: str, cfg, err, key, pool_err, ack: float, now: float) -> dict:
    r = new_row(name)
    ck = r["checks"]
    if cfg is None:  # o provider recusa a config do bloco: o host não abre sessão nenhuma (falha MEDIDA, não host ausente)
        ck["login"] = ck["version"] = ck["starts"] = ck["gate"] = ("fail", f"config do host recusada pelo provider: {one(err)}")
        return r
    ok, why = gate_verdict(mod, cfg)
    r["producing"], r["veto_ok"] = ok, True  # todo host do provider tem consumidor do veto: o provider (gate e start) e, no hetzner com claude_account, o hetzner-claude.py gate
    ck["gate"] = ("ok" if ok else "unknown" if ok is None else "refuse", why)
    if cfg.sleeps and ok is not True:  # notebook: só se sonda com evidência POSITIVA de que o Athos saiu; sem ela nem ssh
        r["skip"] = "idle" if ok is False else "unknown"
        return r
    cmd = probe_cmd(cfg.path_extra, cfg.claude_bin or "claude", cfg.home + "/gt-remote/probe")
    rc, out, e = sh(mod.ssh_argv(cfg) + ["sh -c " + shlex.quote(cmd)], PROBE_S, (key or "").encode() + b"\n")
    fill(r, rc, out, e, key, pool_err, True)
    st, why, r["bad_ts"] = last_attempt(cfg.state, now, ack)
    ck["starts"] = (st, why)
    return r


def probe_mini(key, pool_err) -> dict:
    """O próprio mini: a mesma sonda, por `sh -c` local. Não tem veto (é o degrau final de toda cadeia), nem gate, nem eventos do provider."""
    r = new_row(MINI, True)
    r["checks"]["gate"] = ("ok", "o mini sempre deve produzir")
    rc, out, e = sh(["sh", "-c", probe_cmd([], os.environ.get("MHH_CLAUDE") or "claude", os.path.join(OUT, "probe"))], PROBE_S, (key or "").encode() + b"\n")
    fill(r, rc, out, e, key, pool_err, False)
    return r


def vtuple(s):
    # vazio (None ou texto vazio: o marcador ver não veio, ou o claude não escreveu nada) → None; falhou/ilegível (qualquer linha que não seja a versão INTEIRA: erro de shell, caminho com versão no nome, aviso do node) → None também, nunca uma tripla garimpada do meio do texto: o chamador não a põe no max() nem a compara
    m = VER_RE.fullmatch((s or "").strip())
    return tuple(int(x) for x in m.groups()) if m else None


def vcheck(ver, ref, ran=False):
    if ver is None:
        return "unknown", "versão não lida"
    v = vtuple(ver)
    if v is None:  # a linha não é uma versão. `ran` (a chamada de modelo respondeu): o claude RODA e só a versão não se leu = não sei, nunca veto na frota por um aviso ou um formato novo; sem ela o texto é o erro do host = falha
        return ("unknown", f"versão ilegível, mas o claude respondeu à chamada de modelo: {one(ver, 80)}") if ran else ("fail", f"claude não roda no host: {one(ver, 80) or 'sem saída'}")
    behind = 0 if ref is None or v >= ref else 999 if v[:2] != ref[:2] else ref[2] - v[2]  # outra série (major.minor) conta como «muito atrás»
    if behind == 0:
        return "ok", ".".join(map(str, v))
    return ("fail" if behind > LAG_MAX else "warn"), f"{'.'.join(map(str, v))} está {'muito' if behind == 999 else behind} atrás da maior vista ({'.'.join(map(str, ref))})"


def finalize(rows: list) -> None:
    seen = [v for v in (vtuple(r["ver"]) for r in rows) if v]
    ref = max(seen) if seen else None
    for r in rows:
        ck = r["checks"]
        if r["skip"]:  # host que dorme e não foi sondado: o estado é o dele e o motivo é o do gate
            r["state"], r["reason"] = r["skip"], ck["gate"][1]
            ck.update({k: ("skip", "") for k in ("login", "version", "starts")})
            continue
        ck.setdefault("version", vcheck(r["ver"], ref, ck["login"][0] in ("ok", "quota")))  # só ok e quota valem como prova de que o claude rodou (a API respondeu); fail não serve, porque tanto vem de login expirado quanto da conta sem chave no cofre, onde o claude nem foi chamado
        ck.setdefault("starts", ("none", ""))
        st = [ck[k][0] for k in ("login", "version", "starts")]
        r["state"] = "sick" if "fail" in st or "quota" in st else "unknown" if "unknown" in st else "healthy"
        r["reason"] = "; ".join(f"{k}: {ck[k][1]}" for k in ("login", "version", "starts", "gate") if ck[k][0] in ("fail", "quota", "unknown", "refuse"))


# ---------------------------------------------------------------- efeitos: veto, bead, notify, estado
def veto_path(host: str) -> str:
    return os.path.join(OUT, "veto-" + re.sub(r"[^A-Za-z0-9_.-]", "_", host) + ".json")


def veto_set(host: str, reason: str, now: float) -> bool:
    tmp = veto_path(host) + f".{os.getpid()}.tmp"
    try:
        with open(tmp, "w") as f:
            json.dump({"until": int(now) + VETO_TTL, "reason": one(reason, 200), "by": "machine-health-hourly"}, f)
        os.replace(tmp, veto_path(host))
        return True
    except OSError:
        return False


def veto_clear(host: str) -> bool:
    try:
        os.unlink(veto_path(host))
    except FileNotFoundError:
        pass
    except OSError:
        return False
    return True


def bead_find(host: str):
    """id da bead NÃO fechada do host; "" = não há (lista lida e vazia); None = não sei (bd falhou, ou resposta ilegível): então NÃO se cria, duplicata é pior que esperar a próxima hora."""
    rc, out, _ = sh([BD, "-C", CITY, "list", "--label", "machine-health:" + host, "--limit", "5", "--json"])
    try:
        rows = json.loads(out) if rc == 0 else None
    except ValueError:
        rows = None
    if not isinstance(rows, list):
        return None
    ids = [x["id"] for x in rows if isinstance(x, dict) and isinstance(x.get("id"), str)]
    return ids[0] if ids else ("" if not rows else None)


def bead_raise(host: str, reason: str):
    """id da bead (a aberta, comentada, ou uma nova), ou None se o bd não deixou: o chamador marca bead_pending e repete na hora seguinte."""
    bid = bead_find(host)
    if bid is None:
        return None
    if bid:
        return bid if sh([BD, "-C", CITY, "comment", bid, "machine-health-hourly: " + one(reason, 600)])[0] == 0 else None
    desc = f"A saúde horária mediu falha em {host}: {one(reason, 800)}\n\nMedida pelo machine-health-hourly.py (docs/runbooks/machine-health-hourly.md); estado em {OUT}/state.json. Em host com veto, gate e start recusam até a próxima medida saudável."
    rc, out, _ = sh([BD, "-C", CITY, "create", "--title", f"Máquina {host} doente: {one(reason, 90)}", "--type", "bug", "--priority", "0", "--silent", "--actor", "machine-health-hourly", "--description", desc,
                     "--labels", f"machine-health:{host},origem:machine-health,next-action:mayor"])
    new = out.strip().splitlines()[-1] if rc == 0 and out.strip() else ""
    return new if re.fullmatch(r"[A-Za-z0-9._-]+", new) else None


def apply(rows: list, prev: dict, now: float, dry: bool) -> tuple:
    """(estado novo, linhas do notify, erros). Tudo que escreve fora do estado passa por aqui; --dry-run só calcula."""
    hosts, msgs, errs = {}, [], []
    for r in rows:
        h, st, ck = r["host"], r["state"], r["checks"]
        p = prev.get("hosts", {}).get(h, {})
        was_sick = p.get("state") == "sick"
        sig = ",".join(f"{k}:{ck[k][0]}" for k in ("login", "version", "starts") if ck[k][0] in ("fail", "quota"))  # a assinatura da doença: o texto muda a cada hora ("N min atrás"), ela não
        e = {"state": st, "reason": r["reason"], "sig": sig, "since": p.get("since", now) if p.get("state") == st else now, "bead": p.get("bead"), "bead_pending": "" if st == "healthy" else p.get("bead_pending", ""),
             "unknown_streak": p.get("unknown_streak", 0) + 1 if st == "unknown" else 0, "starts_ack": max(p.get("starts_ack", 0), r["bad_ts"]),
             "idle_streak": p.get("idle_streak", 0) + 1 if st == "idle" else 0, "recover_pending": p.get("recover_pending", "") if st == "healthy" else ""}
        if st in ("idle", "unknown") and was_sick:  # sem medida nova: o estado doente e o veto continuam (um host que dorme não se cura sozinho)
            e.update(state="sick", reason=p.get("reason", ""), sig=p.get("sig", ""), since=p.get("since", now))
            if r["veto_ok"] and not dry and not veto_set(h, e["reason"], now):
                errs.append(f"{h}: não consegui renovar o veto")
        if st == "sick":
            quota_only = ck["login"][0] == "quota" and not any(ck[k][0] == "fail" for k in ("login", "version", "starts"))
            if r["veto_ok"] and not dry and not veto_set(h, r["reason"], now):
                errs.append(f"{h}: NÃO consegui gravar o veto (o host segue recebendo trabalho)")
            if not was_sick and r["producing"] is True and not quota_only:
                msgs.append(f"{h}: {one(r['reason'], 220)}")
            if (not was_sick or e["bead_pending"] or p.get("sig") != sig) and not dry and not quota_only:  # cota é da conta, não da máquina: some sozinha na renovação, bead P0 por ela seria só ruído
                bid = bead_raise(h, r["reason"])
                e["bead"], e["bead_pending"] = bid or e["bead"], "" if bid else "1"
                if not bid:
                    errs.append(f"{h}: o bd não deixou abrir/comentar a bead (repito na próxima rodada)")
        elif st == "healthy" and not dry:
            if r["veto_ok"] and not veto_clear(h):  # sempre, não só quando o estado dizia doente: estado perdido não pode deixar um host medido saudável vetado até o prazo
                errs.append(f"{h}: não consegui apagar o veto (vence sozinho em {VETO_TTL // 3600} h)")
            if (was_sick or e["recover_pending"]) and e["bead"]:  # o comentário que o bd recusou fica pendente: o estado já é saudável e sem isso ninguém o repetiria
                cok = sh([BD, "-C", CITY, "comment", e["bead"], "machine-health-hourly: voltou a medir saudável; a bead segue aberta para quem a fecha."])[0] == 0
                e["recover_pending"] = "" if cok else "1"
                if not cok:
                    errs.append(f"{h}: o bd não deixou comentar a recuperação (repito na próxima rodada)")
        if st == "unknown" and e["unknown_streak"] == 3 and r["producing"] is not False:  # None (o provider não disse se o host deve produzir) conta como «talvez deva»: calar 3 h de cegueira aí é o silêncio que esta bead existe para acabar
            msgs.append(f"{h}: sem leitura há 3 h ({one(r['reason'], 150)})")
        hosts[h] = e
    return {"hosts": hosts, "run_at": int(now)}, msgs, errs


def render(rows: list, state: dict) -> str:
    out = []
    for r in rows:
        ck, h = r["checks"], state["hosts"][r["host"]]
        out.append(f"{r['host']:<8} {r['state']:<8} " + " ".join(f"{k}={ck[k][0]}" for k in ("login", "version", "starts", "gate")) + f" produzir={r['producing']} bead={h['bead'] or '-'}" + (f" idle há {h['idle_streak']} rodadas" if h["idle_streak"] > 1 else ""))
        if r["reason"]:
            out.append(f"         {r['reason']}")
    return "\n".join(out)


def blind(reason: str, prev: dict, now: float, dry: bool) -> int:
    print(f"machine-health: RODADA CEGA: {one(reason, 300)}", file=sys.stderr)
    if not dry and now - prev.get("blind_at", 0) > 21600:  # um aviso a cada 6 h: cego é alarme, mas não metralhadora
        if notify("Saúde das máquinas CEGA", f"A saúde horária não conseguiu ler o provider: {one(reason, 250)}. Silêncio aqui NÃO é saúde."):  # o prazo de 6 h só começa se o aviso saiu: notify que falhou repete na hora seguinte
            try:
                with open(os.path.join(OUT, "state.json"), "w") as f:
                    json.dump(dict(prev, blind_at=int(now)), f)
            except OSError:
                pass
    return 1


def main(argv=None) -> int:
    global HC
    ap = argparse.ArgumentParser(description="saúde horária das máquinas")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--dry-run", action="store_true", help="mede e mostra; não grava veto nem estado, não abre bead, não avisa")
    a = ap.parse_args(argv)
    now = time.time()
    try:
        os.makedirs(OUT, 0o700, exist_ok=True)
        lock = open(os.path.join(OUT, "lock"), "a")
    except OSError as e:
        print(f"machine-health: sem pasta de estado {OUT} ({e.__class__.__name__})", file=sys.stderr)
        return 1
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("machine-health: outra rodada em andamento")
        return 0
    prev: dict = {}
    # vazio (sem state.json: 1ª rodada) → {}; falhou/ilegível (JSON torto, forma errada) → {} também, e diz: pode repetir um alarme, nunca calar um
    try:
        with open(os.path.join(OUT, "state.json")) as f:
            prev = json.load(f)
        if not (isinstance(prev, dict) and isinstance(prev.get("hosts", {}), dict)):
            raise ValueError("forma")
    except FileNotFoundError:
        pass
    except (OSError, ValueError):
        prev = {}
        print("machine-health: state.json ilegível, começo do zero", file=sys.stderr)
    try:
        mod = load(os.path.join(HERE, "gc-session-ssh"), "gc_session_ssh")
        raw = mod.load_config()[2]  # vazio (hosts {}) → só o mini é medido; falhou/ilegível (provider que não carrega, config ausente (Fail) ou torta, hosts que não é objeto) → rodada CEGA, nunca «nenhum host, tudo bem»
        if not isinstance(raw.get("hosts"), dict):
            return blind("a config do provider não tem o objeto hosts", prev, now, a.dry_run)
    except Exception as e:  # noqa: BLE001
        return blind(f"{e.__class__.__name__}: {e}", prev, now, a.dry_run)
    try:
        HC = load(os.path.join(HERE, "hetzner-claude.py"), "hetzner_claude")
    except (Exception, SystemExit):  # o die() do módulo é SystemExit; sem classificador a chamada real vira unknown, nunca ok
        HC = None
    try:
        return run(a, now, prev, mod, raw)
    except Exception as e:  # noqa: BLE001 — defeito do job (uma sonda que levantou): alarme de rodada cega, não traceback calado no .err
        return blind(f"defeito do job: {e.__class__.__name__}: {one(e, 200)}", prev, now, a.dry_run)


def run(a, now: float, prev: dict, mod, raw: dict) -> int:
    cfgs = []
    for n in sorted(raw["hosts"]):
        try:
            cfgs.append((n, mod.Cfg(host=n), None))
        except mod.Fail as e:
            cfgs.append((n, None, e))
    key, pool_err = pool_key(mod, [c for _, c, _ in cfgs])
    old = prev.get("hosts", {})
    with ThreadPoolExecutor(max_workers=len(cfgs) + 1) as ex:
        local = ex.submit(probe_mini, key, pool_err)
        futs = [ex.submit(probe_host, mod, n, c, err, key, pool_err, old.get(n, {}).get("starts_ack", 0), now) for n, c, err in cfgs]
        rows = [local.result()] + [f.result() for f in futs]
    finalize(rows)
    state, msgs, errs = apply(rows, prev, now, a.dry_run)
    if not a.dry_run:
        # vazio ([] ou ausente) → nada a repetir; falhou/ilegível (não é lista, ou item que não é texto) → o item é descartado: pode perder um aviso velho, nunca derruba a rodada
        pend = prev.get("notify_pending")
        msgs = list(dict.fromkeys([x for x in pend if isinstance(x, str)] + msgs)) if isinstance(pend, list) else msgs  # o que não saiu na rodada anterior vai junto, sem repetir
        sent = notify("Saúde das máquinas: " + ("host doente" if msgs else "falha do job"), one("; ".join(msgs + errs), 480)) if msgs or errs else True
        state["notify_pending"] = [] if sent else msgs[-10:]  # notify que falhou: os avisos de host esperam a próxima rodada (os de erro do job voltam sozinhos enquanto durarem)
        tmp = os.path.join(OUT, f"state.json.{os.getpid()}.tmp")
        with open(tmp, "w") as f:
            json.dump(state, f, sort_keys=True)
        os.replace(tmp, os.path.join(OUT, "state.json"))
    print(json.dumps({"rows": [{k: v for k, v in r.items() if k != "bad_ts"} for r in rows], "errors": errs}, ensure_ascii=False, sort_keys=True) if a.json else render(rows, state))
    for er in errs:
        print("machine-health: " + er, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
