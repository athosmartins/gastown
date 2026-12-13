#!/usr/bin/env python3
"""mbp-node-capacity.py — o oráculo de capacidade do MBP, no contrato que o wa-node-dispatch.sh lê do hetzner-capacity.py (ga-w7qwl1.2.1).

Contents
  Contrato · O que decide · Três estados · Env (teste)

CONTRATO  O wa-node-dispatch.sh (modo pilot) roda `python3 -I mbp-node-capacity.py --json verdict` com a entrada fechada e um prazo (45 s) e lê UM JSON:
  exit 0  {"verdict": "node", "free": N >= 1, ...}   o MBP recebe mais uma sessão agora
  exit 1  {"verdict": "local", "reason": ...}        recusa clara: a bead fica no mini
  exit 2  {"verdict": "unknown", "reason": ...}      não consegui saber: a bead fica no mini (o despachante lê como 11)
  Qualquer outra coisa (prazo, traceback, JSON ruim, `free` que não é número >= 1 num `node`) o despachante também lê como "não sei". Só exit 0 + `node` autoriza.

O QUE DECIDE  Duas leituras, em paralelo (cabem no prazo de 45 s do despachante): (1) `gc-session-ssh gate mbp`, o MESMO veredito que o start do provider aplica (bandeira, pausa do Athos, presença, saúde, slot_cap): este oráculo
  não tem regra de presença própria, para não haver duas regras que discordem; (2) `GC_SSH_HOST=mbp GC_SSH_LIST_STRICT=1 gc-session-ssh list-running ""`, as sessões que EXISTEM no próprio MBP (uma por linha, de qualquer papel: worker, revisor de gate...).
  O modo estrito (ga-62olujp) é o que faz «rc 0 e nada impresso» querer dizer «o host RESPONDEU e não tem sessão nossa»: sem ele o provider tira em silêncio da lista o notebook (`sleeps`) que não respondeu e não tem sessão registrada (o contrato do
  engine) e o oráculo o contaria como 0 vivas, `node` com todas as vagas sobre um MBP que não respondeu (ssh 255, prazo ou o fato «host fora» guardado, com o gate «saudável» no mesmo instante); com ele esse caso sai rc 1 e vira `unknown` `sessoes_falhou`.
  A contagem NÃO passa pela lista global do engine (`gc session list --json`, lida no Dolt): com o mini sobrecarregado ela levou 47 s, o oráculo estourava o prazo, dizia `unknown` e o MBP ocioso recusava bead (ga-kx08xop).
  Vagas = teto − vivas, com o teto DINÂMICO (ga-ixr6fh4) = min(cap do host, slot_cap, teto da memória): o teto da memória é SESSIONS_MAX (4) com leitura positiva de memória livre >= 35% (`mem_free_pct`, o
  memory_pressure do MBP que o gate repassa) e SESSIONS_BASE (2, o teto de antes) sem ela; cap e slot_cap só baixam. Athos usando = o gate recusa = nenhuma sessão nova (o "1 quando ele usa" do aceite fica mais protetor: nada novo abre).
  O host só lista sessão que existe (fechada ou dormindo já não aparece); linha que não é nome de sessão = unknown (o lado inerte), nunca 0 vivas. O teto do mini e o do Hetzner não entram na conta. A memória que caiu NÃO derruba sessão viva: só segura a PRÓXIMA.
  Limite conhecido: uma sessão em abertura só aparece no host uns 10 s depois da marca do provider (ga-jfk74u7), então a leitura pode perder a que está abrindo. Quem segura nesse intervalo é o resto da cadeia: o despachante só dá bead a
  um alias -mbp-1..4 sem bead em andamento, e o start do provider recusa acima do cap do host (recusa inerte).

TRÊS ESTADOS  tem / não tem / não consegui saber: cada leitura abaixo diz, em comentário, o que o código faz no vazio e no que falhou, e falhou NUNCA vira `node`. Gate que RECUSA (ok false) → local, sem esperar a lista.
  A memória livre tem os três (`mem_state` no JSON: ok · ausente · ilegivel): só `ok` com >= 35% sobe o teto a 4; ausente e ilegível decidem igual (o teto de antes), e o estado fica no JSON para quem investiga.

Env (teste): MBP_NODE_GATE_CMD e MBP_NODE_HOST_SESSIONS_CMD (lista JSON de argv que troca o `gc-session-ssh gate` / o `gc-session-ssh list-running`, e quem troca garante que «rc 0 e nada impresso» é resposta do host: o modo estrito é do comando padrão; texto não-JSON ou lista vazia = unknown, nunca o padrão),
  MBP_NODE_GATE_TIMEOUT_S (25) e MBP_NODE_HOST_SESSIONS_TIMEOUT_S (25): inteiro de 1 a 40; outro valor volta ao padrão (nunca a um prazo maior que o do despachante).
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
HOST = "mbp"
SESSION_NAME_RE = re.compile(r"[A-Za-z0-9_-]+")        # o NAME_RE do gc-session-ssh: o provider só imprime no list-running nomes deste conjunto (o mesmo que o tmux local aceita)
# O teto DINÂMICO de sessões do MBP (ga-ixr6fh4). SESSIONS_MAX é o max_active_sessions do agente wa-worker-remote-mbp (e o padrão do MBP_NODE_SLOTS na casca): é o que o MBP leva com o Athos fora
# E leitura POSITIVA de memória livre >= MEM_FREE_FOR_MAX_PCT (o `memory_pressure` do MBP, que o gate repassa). SESSIONS_BASE é o teto de ANTES desta mudança (2): vale sempre que essa leitura não é positiva
# (memória abaixo do limiar, ausente ou ilegível), porque o teto maior só sobe com evidência, nunca por falta dela. O SESSIONS_MAX (4) tem que ser o mesmo número do agente, da casca e do Pilot (o selftest da casca confere os quatro arquivos).
SESSIONS_MAX = 4
SESSIONS_BASE = 2
MEM_FREE_FOR_MAX_PCT = 35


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
    """Um comando com prazo, em thread própria e em grupo de processos próprio (o prazo mata o grupo, não deixa o mbp-run.sh órfão). Resultado: ('ran', rc, out, err) ou ('unknown', razão, detalhe)."""

    def __init__(self, label: str, cmd: list, timeout: int):
        self.label, self.cmd, self.timeout = label, cmd, timeout
        self.proc = None
        self.result = None
        self.thread = threading.Thread(target=self._run, daemon=True)

    def start(self):
        self.thread.start()

    def _run(self):
        # não rodou (script ausente, sem permissão) → unknown; rodou → o que ele disse, inclusive rc ≠ 0 (quem lê decide)
        try:
            self.proc = subprocess.Popen(self.cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
        except OSError as e:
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


def read_mem(v):
    """(valor, estado) da memória livre (%) que o gate repassou. estado: `ok` (inteiro de 0 a 100: o único com valor) · `ausente` (campo ausente ou nulo: provider antigo, ou o memory_pressure do MBP não respondeu)
    · `ilegivel` (qualquer outra coisa: texto, booleano, decimal, fora da faixa, lista, objeto). Os dois últimos têm a MESMA decisão (mem_cap abaixo: o teto de antes), e o estado fica no JSON para quem investiga."""
    if v is None:
        return None, "ausente"
    if isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= 100:
        return v, "ok"
    return None, "ilegivel"


def mem_cap(mem):
    """O teto de sessões que a memória livre dá: SESSIONS_MAX com leitura positiva >= MEM_FREE_FOR_MAX_PCT; senão SESSIONS_BASE (mem None = não houve leitura positiva)."""
    return SESSIONS_MAX if mem is not None and mem >= MEM_FREE_FOR_MAX_PCT else SESSIONS_BASE


def judge_gate(res):
    """('ok', cap, slot_cap, mem, estado_da_mem) | ('local', razão) | ('unknown', código, detalhe)."""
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
        # slot_cap e cap ausentes, nulos, texto, booleano ou < 1 → unknown: "ok" sem teto lido não é "livre" (host sem presence_gate devolve ok com slot_cap nulo)
        cap, slot = doc.get("cap"), doc.get("slot_cap")
        for nm, v in (("cap", cap), ("slot_cap", slot)):
            if not isinstance(v, int) or isinstance(v, bool) or v < 1:
                return ("unknown", "gate_sem_teto", f"o gate liberou mas {nm}={v!r} não é um inteiro >= 1 (host sem regra de presença?)")
        if doc.get("host") != HOST:
            return ("unknown", "gate_outro_host", f"o veredito é do host {doc.get('host')!r}, não de {HOST!r}")
        # vazio (campo ausente ou nulo) → mem None, estado `ausente`, e o teto é o de antes (SESSIONS_BASE); falhou/ilegível (texto, booleano, decimal, fora de 0..100) → mem None, estado `ilegivel`, o mesmo teto: só leitura positiva sobe o teto
        mem, mem_state = read_mem(doc.get("mem_free_pct"))
        return ("ok", cap, slot, mem, mem_state)
    return ("unknown", "gate_incoerente", f"rc={rc} e ok={ok!r} não combinam (0 libera com ok true; 1 recusa com ok false)")


def judge_sessions(res):
    """('ok', vivas) | ('unknown', código, detalhe). `res` é a saída do `gc-session-ssh list-running` do MBP: um nome de sessão por linha."""
    if res[0] == "unknown":
        return res
    _, rc, out, err = res
    # falhou (rc ≠ 0: host que não responde, config ilegível, ssh que não roda) → unknown, nunca "0 vivas": o provider trata host que não responde como ERRO, não como lista vazia
    if rc != 0:
        return ("unknown", "sessoes_falhou", f"gc-session-ssh list-running saiu com {rc} ({one_line(err) or 'sem mensagem'})")
    # vazio (rc 0 e nada impresso) → 0 vivas, vagas cheias: o host respondeu e não tem sessão nossa (com GC_SSH_LIST_STRICT=1, o comando padrão, o provider só cala assim depois de o host RESPONDER; o notebook que não respondeu e não tem registro sai rc 1, ga-62olujp); ilegível (linha que não é um nome de sessão: texto solto, JSON, mensagem de erro) → unknown, nunca "0 vivas"
    names = [ln.strip() for ln in out.splitlines() if ln.strip()]
    for ln in names:
        if not SESSION_NAME_RE.fullmatch(ln):
            return ("unknown", "sessoes_ilegiveis", f"list-running devolveu uma linha que não é nome de sessão ({one_line(ln, 80)})")
    return ("ok", len(names))   # cada linha é uma sessão que existe no host (o tmux só lista as vivas)


def verdict() -> tuple:
    """(exit code, documento). Gate primeiro: se ele recusa ou não se sabe, a lista de sessões nem é olhada."""
    try:
        gate_cmd = cmd_from_env("MBP_NODE_GATE_CMD", [os.path.join(HERE, "gc-session-ssh"), "gate", HOST])
        sess_cmd = cmd_from_env("MBP_NODE_HOST_SESSIONS_CMD", ["env", f"GC_SSH_HOST={HOST}", "GC_SSH_LIST_STRICT=1", os.path.join(HERE, "gc-session-ssh"), "list-running", ""])
    except ValueError as e:
        return 2, {"verdict": "unknown", "reason": "config", "detail": str(e), "free": None}
    gate = Job("gate", gate_cmd, timeout_s("MBP_NODE_GATE_TIMEOUT_S", 25))
    sess = Job("sessoes", sess_cmd, timeout_s("MBP_NODE_HOST_SESSIONS_TIMEOUT_S", 25))
    gate.start()
    sess.start()
    try:
        g = judge_gate(gate.wait())
        if g[0] == "local":
            return 1, {"verdict": "local", "reason": "gate", "detail": g[1], "free": None}
        if g[0] == "unknown":
            return 2, {"verdict": "unknown", "reason": g[1], "detail": g[2], "free": None}
        _, cap, slot, mem, mem_state = g
        s = judge_sessions(sess.wait())
        if s[0] == "unknown":
            return 2, {"verdict": "unknown", "reason": s[1], "detail": s[2], "free": None, "host_cap": cap, "slot_cap": slot}
        # o teto é o MENOR dos três: o cap do host (a config do provider), o slot_cap (RAM do mbp-run.sh) e o da memória livre (SESSIONS_MAX só com leitura positiva); nenhum SOBE o outro
        mcap = mem_cap(mem)
        effective = min(cap, slot, mcap)
        free = effective - s[1]
        mem_txt = f"{mem}% livre" if mem_state == "ok" else mem_state
        base = {"host_cap": cap, "slot_cap": slot, "mem_free_pct": mem, "mem_state": mem_state, "mem_cap": mcap, "effective": effective, "live": s[1], "live_source": "host", "free": max(free, 0)}
        if free < 1:
            return 1, dict(base, verdict="local", reason="sem_vaga", detail=f"teto {effective} (cap {cap}, slot_cap {slot}, memória {mem_txt} → {mcap}) e {s[1]} sessão(ões) do MBP viva(s) no host")
        return 0, dict(base, verdict="node", reason="ok", detail=f"Athos fora e MBP saudável; {free} vaga(s) de {effective} (memória {mem_txt} → teto {mcap})")
    finally:
        gate.kill()
        sess.kill()


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="mbp-node-capacity.py", add_help=True)
    ap.add_argument("--json", action="store_true")
    sub = ap.add_subparsers(dest="cmd", required=True)
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--json", action="store_true", default=argparse.SUPPRESS)   # a opção vale antes OU depois do comando
    sub.add_parser("verdict", parents=[common])
    args = ap.parse_args(argv)
    try:
        rc, doc = verdict()
    except Exception as e:   # defeito nosso: não sei (2), nunca um veredito inventado
        rc, doc = 2, {"verdict": "unknown", "reason": "interno", "detail": f"{type(e).__name__}: {e}", "free": None}
    if args.json:
        print(json.dumps(doc, ensure_ascii=False, sort_keys=True))
    else:
        print(f"{doc['verdict']} {doc['reason']}: {doc.get('detail', '')}")
    return rc


if __name__ == "__main__":
    sys.exit(main())
