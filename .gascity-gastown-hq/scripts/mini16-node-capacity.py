#!/usr/bin/env python3
"""mini16-node-capacity.py — o oráculo de capacidade do mini 16, no contrato que o wa-node-dispatch.sh lê do hetzner-capacity.py (ga-svly3kb.2.2.2).

Contents
  Contrato · O que decide · Três estados · Env (teste)

CONTRATO  O wa-node-dispatch.sh (modo pilot) roda `python3 -I mini16-node-capacity.py --json verdict` com a entrada fechada e um prazo (45 s) e lê UM JSON; o Pilot (dog) roda o mesmo com
  `--template dog-remote-mini16` e lê também `effective`:
  exit 0  {"verdict": "node", "free": N >= 1, "effective": E >= 1, ...}  o 16 recebe mais uma sessão desse template agora
  exit 1  {"verdict": "local", "reason": ...}                            recusa clara: a bead segue a cadeia (Hetzner, depois o mini)
  exit 2  {"verdict": "unknown", "reason": ...}                          não consegui saber: idem (o despachante lê como 11)
  Qualquer outra coisa (prazo, traceback, JSON ruim, `free` que não é número >= 1 num `node`) o consumidor também lê como "não sei". Só exit 0 + `node` autoriza.

O QUE DECIDE  Três leituras, em paralelo: (1) `gc-session-ssh gate mini16`, o MESMO veredito que o start do provider aplica (disco, memória e job de navegador: o freio `admission`); só `ok true` COM `admission true`
  vale (host sem o bloco libera sem a chave, e freio ausente NÃO é freio que passou), e o JSON traz o `cap` do host; (2) `gc-session-ssh list-running` com GC_SSH_HOST=mini16: as sessões que o host TEM de verdade, de
  TODOS os papéis (o cap é do host inteiro, dividido com o revisor do gate): é a mesma conta que o provider faz no start; (3) o `max_active_sessions` do agente (agents/<template>/agent.toml).
  Vagas = min(cap − vivas do host, teto do template − vivas do template). `effective` = vivas do template + vagas (o teto do template AGORA): é o que o Pilot usa para escolher o alias dog-remote-mini16-<n>.
  Fechada ou dormindo não ocupa (o tmux do host só lista o que roda). O teto do mini 64 e o do Hetzner não entram na conta. A memória que caiu NÃO derruba sessão viva: só segura a PRÓXIMA (o freio).

TRÊS ESTADOS  tem / não tem / não consegui saber: cada leitura abaixo diz, em comentário, o que o código faz no vazio e no que falhou, e falhou NUNCA vira `node`. Gate que RECUSA (ok false) → local, sem esperar a lista.
  Lista vazia com rc 0 é "nenhuma sessão" (vaga cheia); lista com rc ≠ 0, estourada ou com uma linha que não é nome de sessão é "não sei".

Env (teste): MINI16_NODE_GATE_CMD e MINI16_NODE_LIST_CMD (lista JSON de argv que troca `gc-session-ssh gate mini16` / `gc-session-ssh list-running`; texto não-JSON ou lista vazia = unknown, nunca o padrão),
  MINI16_NODE_GATE_TIMEOUT_S (25) e MINI16_NODE_LIST_TIMEOUT_S (25): inteiro de 1 a 40; outro valor volta ao padrão (um erro de digitação não alonga o prazo além de 40 s por leitura;
  com os 5 s de espera da thread o pior caso é 45 s, o prazo do wa-node-dispatch; o padrão fecha em até 30 s, dentro dos 40 s com que o Pilot chama o do dog),
  MINI16_NODE_AGENTS_DIR (a pasta dos agentes; padrão <cidade>/agents). GC_CITY: a cidade.
"""
import argparse
import json
import os
import re
import signal
import subprocess
import sys
import threading

HERE = os.path.dirname(os.path.realpath(__file__))
CITY = os.environ.get("GC_CITY") or os.path.dirname(HERE)
HOST = "mini16"
DEFAULT_TEMPLATE = "wa-worker-remote-mini16"
# Só estes dois templates têm decisão aqui; o revisor do gate (gate-reviewer-remote-mini16) tem a dele na lib do gate. Nome fora da lista = não sei (exit 2), nunca um veredito inventado.
TEMPLATES = ("wa-worker-remote-mini16", "dog-remote-mini16")
SESSION_NAME_RE = re.compile(r"[A-Za-z0-9_.-]+")   # o mesmo corte da lib do gate: linha que não é nome de sessão = lista que não entendo


def timeout_s(name: str, default: int) -> int:
    # vazio (variável ausente ou vazia) → o padrão; ilegível (não é inteiro, fora de 1..40) → o padrão também: um erro de digitação nunca alonga o prazo
    raw = os.environ.get(name, "")
    if raw.isdigit() and raw.isascii() and 1 <= int(raw) <= 40:
        return int(raw)
    return default


def cmd_from_env(name: str, default: list) -> list:
    """argv da leitura. Variável ausente ou vazia → o padrão; presente e ilegível (não é uma lista JSON de textos, ou é vazia) → ValueError, que o chamador lê como `unknown`."""
    raw = os.environ.get(name, "")
    if raw == "":
        return default
    try:
        v = json.loads(raw)
    except ValueError as e:
        raise ValueError(f"{name} não é JSON ({e})")
    if not isinstance(v, list) or not v or not all(isinstance(x, str) and x for x in v):
        raise ValueError(f"{name} tem que ser uma lista JSON não vazia de textos")
    return v


class Job:
    """Um comando com prazo, em thread própria e em grupo de processos próprio (o prazo mata o grupo, não deixa o ssh órfão). Resultado: ('ran', rc, out, err) ou ('unknown', razão, detalhe)."""

    def __init__(self, label: str, cmd: list, timeout: int, env=None):
        self.label, self.cmd, self.timeout, self.env = label, cmd, timeout, env
        self.proc = None
        self.result = None
        self.thread = threading.Thread(target=self._run, daemon=True)

    def start(self):
        self.thread.start()

    def _run(self):
        # não rodou (script ausente, sem permissão, argv com byte NUL → ValueError) → unknown com o motivo certo; rodou → o que ele disse, inclusive rc ≠ 0 (quem lê decide)
        try:
            self.proc = subprocess.Popen(self.cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True, env=self.env)
        except (OSError, ValueError) as e:
            self.result = ("unknown", f"{self.label}_nao_roda", f"{type(e).__name__}: {e}")
            return
        try:
            out, err = self.proc.communicate(timeout=self.timeout)
        except subprocess.TimeoutExpired:
            self.kill()
            try:
                self.proc.communicate(timeout=2)
            except Exception:
                pass
            self.result = ("unknown", f"{self.label}_prazo", f"não respondeu em {self.timeout}s")
            return
        self.result = ("ran", self.proc.returncode, out.decode("utf-8", "replace"), err.decode("utf-8", "replace"))

    def kill(self):
        p = self.proc
        if p is not None and p.poll() is None:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass

    def wait(self):
        self.thread.join(self.timeout + 5)
        if self.result is None:   # a thread nem terminou: prazo estourado por dentro. Não sei.
            self.kill()
            return ("unknown", f"{self.label}_prazo", f"sem resposta em {self.timeout}s")
        return self.result


def one_line(text: str, limit: int = 200) -> str:
    return " ".join(str(text).split())[:limit]


def judge_gate(res):
    """('ok', cap) | ('local', razão) | ('unknown', código, detalhe)."""
    if res[0] == "unknown":
        return res
    _, rc, out, err = res
    # vazio (stdout sem nada) → unknown: o provider SEMPRE imprime o JSON do veredito, até para recusar; falhou/ilegível (host fora da config, config ilegível, texto solto) → unknown também
    try:
        doc = json.loads(out)
    except ValueError:
        doc = None
    if not isinstance(doc, dict):
        return ("unknown", "gate_ilegivel", f"rc={rc}, sem JSON do veredito ({one_line(err or out) or 'saída vazia'})")
    ok = doc.get("ok")
    if rc == 1 and ok is False:
        why = doc.get("reason")
        return ("local", one_line(why) if isinstance(why, str) and why.strip() else "o gate recusou sem dizer o motivo")
    if rc == 0 and ok is True:
        # só um `ok` que diz ter AVALIADO o freio vale: host sem o bloco `admission` libera sem a chave, e freio ausente não é freio que passou
        if doc.get("admission") is not True:
            return ("unknown", "gate_sem_freio", "o gate liberou sem dizer que avaliou o freio (admission não é true: o host está sem o bloco?)")
        if doc.get("host") != HOST:
            return ("unknown", "gate_outro_host", f"o veredito é do host {doc.get('host')!r}, não de {HOST!r}")
        # cap ausente, nulo, texto, booleano ou < 1 → unknown: "ok" sem teto lido não é "livre"
        cap = doc.get("cap")
        if not isinstance(cap, int) or isinstance(cap, bool) or cap < 1:
            return ("unknown", "gate_sem_teto", f"o gate liberou mas cap={cap!r} não é um inteiro >= 1")
        return ("ok", cap)
    return ("unknown", "gate_incoerente", f"rc={rc} e ok={ok!r} não combinam (0 libera com ok true; 1 recusa com ok false)")


def judge_list(res, template):
    """('ok', vivas_do_host, vivas_do_template) | ('unknown', código, detalhe)."""
    if res[0] == "unknown":
        return res
    _, rc, out, err = res
    if rc != 0:
        return ("unknown", "lista_falhou", f"list-running saiu com {rc} ({one_line(err) or 'sem mensagem'})")
    # vazio (rc 0 e nenhuma linha) → 0 vivas, vagas cheias; falhou/ilegível (linha que não é nome de sessão) → unknown, nunca "0 vivas"
    total = mine = 0
    for line in out.splitlines():
        line = line.strip()
        if not line:
            continue
        if not SESSION_NAME_RE.fullmatch(line):
            return ("unknown", "lista_ilegivel", "list-running devolveu uma linha que não é nome de sessão")
        total += 1
        if line.startswith(template + "-"):
            mine += 1
    return ("ok", total, mine)


def template_cap(template):
    """max_active_sessions do agente, ou (None, motivo). Arquivo ausente, linha ausente ou valor que não é inteiro >= 1 → não sei (nunca um teto inventado)."""
    base = os.environ.get("MINI16_NODE_AGENTS_DIR") or os.path.join(CITY, "agents")
    path = os.path.join(base, template, "agent.toml")
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except OSError as e:
        return None, f"{path} não se lê ({type(e).__name__})"
    m = re.search(r"^max_active_sessions\s*=\s*(\d+)\s*(?:#.*)?$", text, re.M)
    if not m or int(m.group(1)) < 1:
        return None, f"{path} sem max_active_sessions inteiro >= 1"
    return int(m.group(1)), ""


def verdict(template) -> tuple:
    """(exit code, documento). Gate primeiro: se ele recusa ou não se sabe, a lista nem é olhada."""
    if template not in TEMPLATES:
        return 2, {"verdict": "unknown", "reason": "template", "detail": f"template {template!r} não é um dos de construtor do 16 ({', '.join(TEMPLATES)})", "free": None}
    ssh = os.path.join(HERE, "gc-session-ssh")
    try:
        gate_cmd = cmd_from_env("MINI16_NODE_GATE_CMD", [ssh, "gate", HOST])
        list_cmd = cmd_from_env("MINI16_NODE_LIST_CMD", [ssh, "list-running"])
    except ValueError as e:
        return 2, {"verdict": "unknown", "reason": "config", "detail": str(e), "free": None}
    tcap, why = template_cap(template)
    if tcap is None:
        return 2, {"verdict": "unknown", "reason": "template_sem_teto", "detail": why, "free": None}
    # o list-running SEM host junta todos os hosts da config: a conta do 16 só vale com GC_SSH_HOST=mini16 (o mesmo cuidado da lib do gate)
    env = dict(os.environ, GC_SSH_HOST=HOST)
    gate = Job("gate", gate_cmd, timeout_s("MINI16_NODE_GATE_TIMEOUT_S", 25), env)
    lst = Job("lista", list_cmd, timeout_s("MINI16_NODE_LIST_TIMEOUT_S", 25), env)
    gate.start()
    lst.start()
    try:
        g = judge_gate(gate.wait())
        if g[0] == "local":
            return 1, {"verdict": "local", "reason": "gate", "detail": g[1], "free": None, "template": template}
        if g[0] == "unknown":
            return 2, {"verdict": "unknown", "reason": g[1], "detail": g[2], "free": None, "template": template}
        cap = g[1]
        s = judge_list(lst.wait(), template)
        if s[0] == "unknown":
            return 2, {"verdict": "unknown", "reason": s[1], "detail": s[2], "free": None, "template": template, "host_cap": cap}
        _, total, mine = s
        # o teto é o MENOR dos dois: o que sobra do cap do host (dividido com o revisor do gate) e o que sobra do teto do template; nenhum SOBE o outro
        free = min(cap - total, tcap - mine)
        effective = mine + max(free, 0)
        base = {"template": template, "host_cap": cap, "template_cap": tcap, "host_live": total, "live": mine, "effective": effective, "free": max(free, 0)}
        if free < 1:
            return 1, dict(base, verdict="local", reason="sem_vaga", detail=f"o 16 tem {total} de {cap} sessões e {mine} de {tcap} do template {template}")
        return 0, dict(base, verdict="node", reason="ok", detail=f"freio do 16 liberou; {free} vaga(s) (host {total}/{cap}, template {mine}/{tcap})")
    finally:
        gate.kill()
        lst.kill()


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="mini16-node-capacity.py", add_help=True)
    ap.add_argument("--json", action="store_true")
    sub = ap.add_subparsers(dest="cmd", required=True)
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--json", action="store_true", default=argparse.SUPPRESS)   # a opção vale antes OU depois do comando
    v = sub.add_parser("verdict", parents=[common])
    v.add_argument("--template", default=os.environ.get("MINI16_NODE_TEMPLATE", "") or DEFAULT_TEMPLATE)
    args = ap.parse_args(argv)
    try:
        rc, doc = verdict(args.template)
    except Exception as e:   # defeito nosso: não sei (2), nunca um veredito inventado
        rc, doc = 2, {"verdict": "unknown", "reason": "interno", "detail": f"{type(e).__name__}: {e}", "free": None}
    if args.json:
        print(json.dumps(doc, ensure_ascii=False, sort_keys=True))
    else:
        print(f"{doc['verdict']} {doc['reason']}: {doc.get('detail', '')}")
    return rc


if __name__ == "__main__":
    sys.exit(main())
