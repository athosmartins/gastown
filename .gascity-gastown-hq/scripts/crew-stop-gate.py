#!/usr/bin/env python3
"""crew-stop-gate — hook Stop do Claude Code: crew com bead PRÓPRIA pendente não encerra o turno calada (ga-gjako09).

## Contents
- Por que existe · O que bloqueia · Escapes · Três estados · Rollout e chaves · Ativação · Uso

Por que existe (Athos, 03/12): a oracle-wa encerrou o turno 2x no mesmo dia prometendo trabalho («I'm working on it now under
wa-uyrplx», «going back to the problem») e ficou parada 34 min e ~2 h até o Athos cobrar. O vigia de crew ociosa
(crew-idle-wake, ga-esorlre.14) não viu: a bead era `open` P0 e ele só olha `in_progress`. Este hook age no MOMENTO em que o turno
acaba, antes de a sessão ficar parada.

O que bloqueia: a sessão (listada no arquivo de config, abaixo) encerra o turno e tem uma bead atribuída a ela em `in_progress`
OU `open` P0/P1 com `exec:auto`. O hook responde `{"decision":"block","reason":...}` com o id da bead e a ordem «continue ou
declare a espera». Beads que esperam OUTRA pessoa ou o gate (`next-action:*`, `waiting-on:*`, `aguarda:*`, `blocked*`,
`gate:queued|reviewing|merging|passed`) NÃO contam como pendentes (mesma regra do crew-idle-wake, mais `aguarda:*`), nem épicos
(contêiner: o trabalho mora nos filhos).

Escapes (o turno encerra sem bloqueio):
  (a) o último tool_use do turno foi AskUserQuestion (há pergunta ao Athos — vez dele). Limite conhecido: se o Athos já respondeu e o
      agente encerra o turno logo depois, só com texto, o último tool_use do turno continua sendo a pergunta e o turno passa;
  (b) há tarefa em segundo plano viva da sessão: uma das 3 últimas linhas não vazias do pane do tmux (o rodapé) tem «·» e
      «N shells/tasks/monitors/agents» com N ≥ 1 (a leitura do crew-idle-wake, ga-esorlre.14, mais `agents` e sem o «0»);
  (c) a bead tem espera declarada e não vencida: metadata `wait.until` (ISO-8601, UTC se sem fuso, ou epoch em segundos) NO FUTURO e
      `wait.reason` não vazio: `bd update <id> --set-metadata wait.until=2026-12-03T18:00:00Z --set-metadata wait.reason="…"`.
      Espera vencida, sem motivo ou com data ilegível NÃO vale (a mensagem do bloqueio diz qual);
  (d) `stop_hook_active` já é true: o hook nunca bloqueia duas vezes seguidas (sem laço).

Três estados (nunca bloqueia sob dúvida): leitura que não respondeu — `bd` ausente, timeout, rc≠0, saída vazia ou JSON ruim; tela do tmux
indisponível; transcript ausente/ilegível; stdin que não é JSON; exceção — vira «nao-sei» e o turno PASSA: sai uma linha
`decisao=liberou motivo=nao-sei:<fonte>` no log, com contador acumulado (`n=`, .gc/state/crew-stop-gate/nao-sei.count). Um store de
beads que falha não apaga a evidência de outro que respondeu: bead pendente achada num store ainda bloqueia; «nenhuma bead» só
vale se TODOS os stores responderam, e bead achada SÓ em espera declarada com um store mudo também é nao-sei (o mudo pode guardar a
pendente). Linha de bead que não dá para ler (não é objeto; prioridade que não é inteira numa bead da sessão) conta como leitura que falhou.

Rollout e chaves: só age em sessão listada em `.gc/crew-stop-gate.sessions` (um alias por linha, `#` comenta; começa com `oracle-wa`;
depois entram os demais crews e o Mayor). Arquivo ausente ou vazio = hook inerte. Pool workers (dog, wa-worker, ps-worker,
revisores) ficam FORA mesmo se listados: têm protocolo próprio de drain. Desligar: `touch .gc/crew-stop-gate.off` (apague para
religar). Log: `.gc/logs/crew-stop-gate.log`, uma linha por decisão de sessão listada (sessão não listada não deixa rastro: o hook
roda em toda sessão e sai antes de olhar qualquer coisa).

Ativação: este arquivo sozinho não liga nada — nenhum settings.json o registra. O registro como hook Stop (crews e raiz da cidade, o
Mayor) vem na fatia 2 (ga-gjako09.2, `scripts/crew-stop-gate-activate.sh`); a sessão só lê o hook novo ao (re)iniciar.
Selftest: crew-stop-gate.selftest.py.

Uso: hook Stop (stdin = JSON do Claude Code). Saída: nada (libera) ou o JSON de bloqueio. Exit 0 sempre.
"""
from __future__ import annotations

import fcntl
import json
import os
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

CITY = Path(os.environ.get("CREW_STOP_GATE_CITY") or os.environ.get("GC_CITY_PATH") or "/Users/athos/gt/.gascity-gastown-hq")
SESSIONS = Path(os.environ.get("CREW_STOP_GATE_SESSIONS") or CITY / ".gc/crew-stop-gate.sessions")
KILL = Path(os.environ.get("CREW_STOP_GATE_OFF") or CITY / ".gc/crew-stop-gate.off")
LOG = Path(os.environ.get("CREW_STOP_GATE_LOG") or CITY / ".gc/logs/crew-stop-gate.log")
STATE = Path(os.environ.get("CREW_STOP_GATE_STATE") or CITY / ".gc/state/crew-stop-gate")
STORES = (os.environ.get("CREW_STOP_GATE_STORES")
          or f"{CITY} /Users/athos/gt/whatsapp_automation /Users/athos/gt/property_scrapers").split()
BD = os.environ.get("CREW_STOP_GATE_BD") or "bd"
TMUX = (os.environ.get("CREW_STOP_GATE_TMUX") or "tmux").split()
BD_TIMEOUT = int(os.environ.get("CREW_STOP_GATE_BD_TIMEOUT") or "20")   # as leituras rodam em paralelo: o pior caso do hook é ~1 timeout
TMUX_TIMEOUT = 10
TRANSCRIPT_TAIL = 1_500_000
MAYORS = ("gastown__mayor", "gastown.mayor", "mayor")   # os 3 grafismos do Mayor (mesma classe do crew-idle-wake / boot-first-turn)
# pool: protocolo próprio de drain, fora do escopo mesmo se alguém listar o alias por engano
POOL_RE = re.compile(r"^(dog|wa-worker|ps-worker|kimi-worker|auto-refiner|gate-reviewer|refino-gate-reviewer|context-check-reviewer)\b|-reviewer\b|-adhoc-")
NAO_PENDENTE_PREFIXOS = ("next-action:", "waiting-on:", "aguarda:", "blocked")
NAO_PENDENTE_EXATOS = {"gate:queued", "gate:reviewing", "gate:merging", "gate:passed"}
# rodapé do Claude Code: «⏵⏵ bypass permissions on · 1 shell · ← 1 agent» (a linha tem «·»); só conta N >= 1
FOOT_RE = re.compile(r"\b[1-9]\d* (?:shells?|bash(?:es)?|tasks?|monitors?|agents?)\b")


# ───────────────────────────── log ─────────────────────────────

def _agora() -> datetime:
    return datetime.now(timezone.utc)


def registrar(alias: str, decisao: str, motivo: str, **extra) -> None:
    """Uma linha por decisão. O log é só auditoria: se não der para gravar, o turno segue igual."""
    campos = " ".join(f"{k}={v}" for k, v in extra.items() if v not in (None, ""))
    linha = f"[{_agora():%Y-%m-%d %H:%M:%S}Z] [crew-stop-gate] alias={alias} decisao={decisao} motivo={motivo}" + (f" {campos}" if campos else "")
    try:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with LOG.open("a", encoding="utf-8") as fh:
            fh.write(linha + "\n")
    except OSError:
        pass


def contar_nao_sei() -> str:
    """Contador acumulado de «nao-sei». Escrita que falha → «?» (o contador é auditoria, nunca decide nada)."""
    try:
        STATE.mkdir(parents=True, exist_ok=True)
        with (STATE / "nao-sei.count").open("a+", encoding="utf-8") as fh:
            fcntl.flock(fh, fcntl.LOCK_EX)
            fh.seek(0)
            bruto = fh.read().strip()
            # vazio → 0 (primeiro «nao-sei»); ilegível → 0 também: o contador só sobe, errar para baixo não muda a decisão
            n = (int(bruto) if bruto.isdigit() else 0) + 1
            fh.seek(0)
            fh.truncate()
            fh.write(str(n))
            return str(n)
    except OSError:
        return "?"


def liberar(alias: str, motivo: str, **extra) -> int:
    if motivo.startswith("nao-sei"):
        extra["n"] = contar_nao_sei()
    registrar(alias, "liberou", motivo, **extra)
    return 0


# ───────────────────────────── identidade e lista ─────────────────────────────

def canonico(nome: str) -> str:
    """`oracle-wa`, `oracle-wa/` e `oracle-wa-gawispXXXX` são a mesma crew; os 3 grafismos do Mayor também."""
    n = (nome or "").strip().rstrip("/")
    n = re.sub(r"-gawisp[a-z0-9]+$", "", n)
    return "mayor" if n in MAYORS else n


def alias_da_sessao() -> str:
    for var in ("GC_ALIAS", "GC_SESSION_NAME", "GC_AGENT"):
        v = (os.environ.get(var) or "").strip()
        if v:
            return canonico(v)
    return ""


def ler_lista():
    """Aliases vigiados. Arquivo ausente → set() (rollout ainda não ligado: hook inerte); vazio → set();
    falhou/ilegível (existe mas não abre) → None (não sei: nao-sei, não bloqueia)."""
    try:
        txt = SESSIONS.read_text(encoding="utf-8")
    except FileNotFoundError:
        return set()
    except (OSError, ValueError):
        return None
    return {canonico(l.split("#", 1)[0]) for l in txt.splitlines() if l.split("#", 1)[0].strip()}


# ───────────────────────────── leituras ─────────────────────────────

def rodar(cmd, timeout):
    """(rc, stdout). Timeout/binário ausente → (None, "") = «não respondeu», nunca «vazio»."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout
    except (subprocess.TimeoutExpired, OSError, ValueError):
        return None, ""


def ler_transcript(caminho: str):
    """Entradas JSON do fim do transcript, em ordem. vazio (arquivo sem linha legível) → None; ausente/ilegível → None
    (nao-sei: sem o transcript não dá para saber se o turno terminou numa pergunta ao Athos)."""
    try:
        with open(caminho, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            tam = fh.tell()
            fh.seek(max(0, tam - TRANSCRIPT_TAIL))
            bruto = fh.read().decode("utf-8", errors="replace")
    except (OSError, ValueError, TypeError):
        return None
    linhas = bruto.split("\n")      # NÃO splitlines(): U+2028/U+2029/U+0085 cru dentro de uma string JSON partiria a linha em duas
    if tam > TRANSCRIPT_TAIL and linhas:
        linhas = linhas[1:]      # a 1ª linha do recorte pode estar cortada ao meio
    entradas = []
    for l in linhas:
        try:
            e = json.loads(l)    # linha corrompida: pula só ela; se NENHUMA abrir, devolve None abaixo
        except ValueError:
            continue
        if isinstance(e, dict):
            entradas.append(e)
    return entradas or None


def _blocos(entrada: dict):
    msg = entrada.get("message")
    cont = msg.get("content") if isinstance(msg, dict) else None
    return cont if isinstance(cont, list) else []


def ultimo_tool_do_turno(entradas):
    """Nome do último tool_use do turno atual (do prompt humano mais recente até o fim). Turno sem tool_use → "".
    Um «user» que só carrega tool_result não abre turno; subagente (isSidechain) não conta."""
    for e in reversed(entradas):
        if e.get("isSidechain"):
            continue
        if e.get("type") == "assistant":
            for b in reversed(_blocos(e)):
                if isinstance(b, dict) and b.get("type") == "tool_use":
                    return str(b.get("name") or "")
        elif e.get("type") == "user":
            blocos = _blocos(e)
            so_resultado = bool(blocos) and all(isinstance(b, dict) and b.get("type") == "tool_result" for b in blocos)
            if not so_resultado:
                return ""        # chegou ao prompt humano sem achar tool_use depois dele
    return ""


def tela_do_pane():
    """Texto do pane desta sessão. pane sem texto → "" ; sem pane/tmux, ou capture-pane falhou → None (nao-sei)."""
    alvo = (os.environ.get("TMUX_PANE") or "").strip()
    if not alvo:
        return None
    rc, out = rodar([*TMUX, "capture-pane", "-p", "-t", alvo, "-S", "-40"], TMUX_TIMEOUT)
    return out if rc == 0 else None


def tarefa_de_fundo(tela: str) -> bool:
    linhas = [x.rstrip() for x in tela.splitlines() if x.strip()]
    return any("·" in x and FOOT_RE.search(x) for x in linhas[-3:])


def listar(store: str, filtros):
    """Beads do store. vazio ([]) → []; falhou/ilegível/saída vazia → None (não sei). O bd imprime «[]» quando não há bead:
    stdout VAZIO com rc 0 é «não sei», nunca «nenhuma»."""
    rc, out = rodar([BD, "-C", store, "list", *filtros, "--limit", "0", "--json"], BD_TIMEOUT)
    if rc != 0 or not (out or "").strip():
        return None
    try:
        dados = json.loads(out)
    except ValueError:
        return None
    return dados if isinstance(dados, list) else None


def ler_beads(alias: str):
    """(candidatas, falhas): beads da sessão (em andamento + abertas P0/P1 exec:auto) de todos os stores, em paralelo.
    `falhas` lista as leituras que não responderam."""
    consultas = [(s, k) for s in STORES for k in ("in_progress", "open")]
    filtros = {"in_progress": ["--status", "in_progress"],
               "open": ["--status", "open", "--priority-max", "1", "--label", "exec:auto"]}
    with ThreadPoolExecutor(max_workers=max(1, len(consultas))) as ex:
        respostas = list(ex.map(lambda sk: listar(sk[0], filtros[sk[1]]), consultas))
    cand, falhas = [], []
    for (store, tipo), lista in zip(consultas, respostas):
        if lista is None:
            falhas.append(f"{Path(store).name}/{tipo}")
            continue
        for b in lista:
            if not isinstance(b, dict):
                r = None                               # linha que não é objeto: não sei, não «não é pendente»
            else:
                r = _candidata(b, alias, tipo)
            if r is None:
                if f"{Path(store).name}/{tipo}:linha" not in falhas:
                    falhas.append(f"{Path(store).name}/{tipo}:linha")
            elif r:
                cand.append(b)
    return cand, falhas


def _candidata(b: dict, alias: str, tipo: str):
    """True = pendente · False = não é · None = linha da sessão que NÃO deu para ler (prioridade que não é inteira)."""
    if canonico(str(b.get("assignee") or "")) != alias:
        return False
    if str(b.get("issue_type") or "") == "epic" or re.match(r"(?i)^(EPIC|ÉPICO)[:\s]", str(b.get("title") or "")):
        return False
    labels = set(b.get("labels") or [])
    if labels & NAO_PENDENTE_EXATOS or any(l.startswith(NAO_PENDENTE_PREFIXOS) for l in labels):
        return False
    if tipo == "open":    # o filtro do bd é a 1ª barreira; a 2ª fica aqui para o caso de o bd ignorar um flag
        pr = b.get("priority")
        if not isinstance(pr, int):
            return None           # não sei se é P0/P1: nunca vira «não é pendente»
        return pr <= 1 and "exec:auto" in labels and str(b.get("status") or "open") == "open"
    return str(b.get("status") or "in_progress") == "in_progress"


# ───────────────────────────── decisões (puras) ─────────────────────────────

def _ate(valor):
    """wait.until → epoch (float) ou None se ilegível. Aceita ISO-8601 (sem fuso = UTC) ou epoch em segundos."""
    s = str(valor).strip()
    if re.fullmatch(r"\d{9,11}(\.\d+)?", s):
        return float(s)
    try:
        d = datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
        return None
    return (d if d.tzinfo else d.replace(tzinfo=timezone.utc)).timestamp()


def espera(b: dict, agora: float):
    """(vale, nota). Espera declarada = wait.until no futuro + wait.reason não vazio. `nota` explica o que falta."""
    meta = b.get("metadata") if isinstance(b.get("metadata"), dict) else {}
    ate, motivo = meta.get("wait.until"), meta.get("wait.reason")
    if ate in (None, "") and motivo in (None, ""):
        return False, ""
    if not str(motivo or "").strip():
        return False, "wait.until sem wait.reason"
    if ate in (None, ""):
        return False, "wait.reason sem wait.until"
    t = _ate(ate)
    if t is None:
        return False, f"wait.until ilegível ({str(ate)[:40]!r})"
    if t <= agora:
        return False, f"espera vencida em {datetime.fromtimestamp(t, timezone.utc):%Y-%m-%dT%H:%MZ}"
    return True, f"{datetime.fromtimestamp(t, timezone.utc):%Y-%m-%dT%H:%MZ}"


def mensagem(ativas) -> str:
    itens = []
    for b, nota in ativas[:3]:
        t = re.sub(r"\s+", " ", str(b.get("title") or ""))[:80]
        itens.append(f"- {b.get('id')} (P{b.get('priority')}, {b.get('status')}): {t}" + (f" [{nota}]" if nota else ""))
    extra = f"\n(+{len(ativas) - 3} bead(s) a mais)" if len(ativas) > 3 else ""
    alvo = ativas[0][0].get("id")
    return (
        "Você encerrou o turno com bead SUA pendente:\n" + "\n".join(itens) + extra + "\n\n"
        "Continue o trabalho nela agora (faça a próxima ação, não anuncie), OU declare a espera no mesmo turno:\n"
        f"  bd update {alvo} --set-metadata wait.until=<ISO-8601 UTC, ex. 2026-12-03T18:00:00Z> --set-metadata wait.reason=\"<o que espera, e de quem>\"\n"
        "Pergunta ao Athos → AskUserQuestion; tarefa em segundo plano viva → pode encerrar. Este aviso vem uma vez por parada: "
        "se encerrar de novo sem nada disso, o hook não bloqueia a segunda vez."
    )


# ───────────────────────────── hook ─────────────────────────────

def decidir() -> int:
    alias = alias_da_sessao()
    if not alias or os.environ.get("GC_SESSION_ORIGIN") == "ephemeral" or POOL_RE.search(alias):
        return 0                       # sem identidade, ou pool: fora do escopo, sem rastro
    lista = ler_lista()
    if lista is None:
        return liberar(alias, "nao-sei:lista-de-sessoes")
    if alias not in lista:
        return 0                       # não vigiada: sai calada (o hook roda em TODA sessão)
    sid = os.environ.get("GC_SESSION_ID") or ""
    if KILL.exists():
        return liberar(alias, "desligado", sessao=sid)
    try:
        entrada = json.loads(sys.stdin.read())
    except (ValueError, OSError):
        entrada = None
    if not isinstance(entrada, dict):
        return liberar(alias, "nao-sei:stdin", sessao=sid)
    if entrada.get("stop_hook_active") is True:
        return liberar(alias, "stop-hook-ativo", sessao=sid)

    # (a) pergunta aberta ao Athos
    entradas = ler_transcript(str(entrada.get("transcript_path") or ""))
    if entradas is None:
        return liberar(alias, "nao-sei:transcript", sessao=sid)
    if ultimo_tool_do_turno(entradas) == "AskUserQuestion":
        return liberar(alias, "pergunta-ao-athos", sessao=sid)

    # (b) tarefa em segundo plano viva
    tela = tela_do_pane()
    if tela is None:
        return liberar(alias, "nao-sei:tela", sessao=sid)
    if tarefa_de_fundo(tela):
        return liberar(alias, "tarefa-em-segundo-plano", sessao=sid)

    # beads pendentes (+ espera declarada)
    cand, falhas = ler_beads(alias)
    if not cand:
        if falhas:
            return liberar(alias, "nao-sei:beads", sessao=sid, falhas=",".join(falhas))
        return liberar(alias, "sem-bead-pendente", sessao=sid)
    agora = time.time()
    avaliadas = [(b, *espera(b, agora)) for b in cand]
    ativas = [(b, nota) for b, vale, nota in avaliadas if not vale]
    if not ativas:
        ids = ",".join(str(b.get("id")) for b, _, _ in avaliadas)
        if falhas:      # um store mudo pode guardar a pendente de verdade: quem NÃO pôde saber não faz o que faz quem sabe
            return liberar(alias, "nao-sei:beads", sessao=sid, bead=ids, falhas=",".join(falhas))
        return liberar(alias, "espera-declarada", sessao=sid, bead=ids)
    registrar(alias, "bloqueou", "bead-pendente", sessao=sid, bead=",".join(str(b.get("id")) for b, _ in ativas),
              falhas=",".join(falhas))
    sys.stdout.write(json.dumps({"decision": "block", "reason": mensagem(ativas)}, ensure_ascii=False))
    sys.stdout.flush()
    return 0


def main() -> int:
    try:
        return decidir()
    except Exception as exc:           # um hook de disciplina nunca derruba o turno: sob erro, libera e conta
        try:
            return liberar(alias_da_sessao() or "?", "nao-sei:excecao", erro=type(exc).__name__)
        except Exception:
            return 0


if __name__ == "__main__":
    sys.exit(main())
