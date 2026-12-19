#!/usr/bin/env python3
"""pool-preamble-measure.py — ga-aijm2v.6: MEDE (não estima) o efeito do "preâmbulo por papel".

    first-turn        tokens do 1º turno de cada sessão de pool, por papel (transcritos reais). Com --cutover mostra ANTES x DEPOIS
                      com o MESMO script — a medição que o critério de aceite pede.
    denied-attempts   depois do corte: alguma sessão TENTOU usar uma tool que o overlay do papel nega? (sinal de que negamos demais)
    gate-rate         guardrail: taxa de aprovação de 1ª tentativa no gate, N horas antes x depois do corte, com intervalo e veredito.
    tool-usage        ga-nx5cqvk.7.1: uso REAL de cada tool/skill do Mayor numa janela; 3 estados (usada / não usada / ILEGÍVEL); SÓ MEDE e propõe.

Somente leitura. Só stdlib. Um número de "1º turno" = input + cache_creation + cache_read da 1ª resposta do assistente = o contexto que o modelo de fato leu no turno 1.

Papel de uma sessão = alias do beacon `[gascity] <alias> • <ts>` (1ª mensagem), NÃO o diretório do projeto: o diretório mistura revisores, refinadores e dogs (o bucket do HQ tinha 776 revisores + 34 refinadores + ...).

Exemplos:
    pool-preamble-measure.py first-turn --since-hours 24
    pool-preamble-measure.py first-turn --since-hours 96 --cutover 2026-09-26T14:00:00Z
    pool-preamble-measure.py denied-attempts --since-hours 48 --cutover 2026-09-26T14:00:00Z
    pool-preamble-measure.py gate-rate --cutover 2026-09-26T14:00:00Z --window-hours 48
    pool-preamble-measure.py tool-usage --since 2026-12-07T00:00:00Z --roles mayor
"""
import argparse
import datetime as dt
import glob
import json
import math
import os
import re
import statistics
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

PROJECTS = Path(os.environ.get("PPM_PROJECTS") or os.path.expanduser("~/.claude/projects"))
ASSETS = Path(__file__).resolve().parent
MANIFEST = ASSETS / "claude-overlays" / "pool-roles.json"
GATE_LOG = Path(os.environ.get("PPM_GATE_LOG") or "/Users/athos/gt/.gascity-gastown-hq/.gc/quality-gate.jsonl")

ROLE_RES = [  # ordem importa: refino-gate-reviewer antes de gate-reviewer
    (re.compile(r"^gastown\.dog-\d+"), "dog"),
    (re.compile(r"^wa-worker"), "wa-worker"),
    (re.compile(r"^ps-worker"), "ps-worker"),
    (re.compile(r"^refino-gate-reviewer"), "refino-gate-reviewer"),
    (re.compile(r"^gate-reviewer"), "gate-reviewer"),
    (re.compile(r"^auto-refiner"), "auto-refiner"),
    (re.compile(r"^context-check-reviewer"), "context-check-reviewer"),
    (re.compile(r"^gastown\.mayor"), "mayor"),
]
BEACON = re.compile(r"^\[gascity\]\s+(\S+)")
VANISHED = [0]   # transcritos que sumiram durante a varredura: descartados, mas CONTADOS e mostrados (nunca "sem sessão" calado)
NOID = [0]       # tool_use SEM id de bloco: contadas por posição (pode subcontar numa colisão) — o residual fica visível, não calado


def scan_notes():
    n = ""
    if VANISHED[0]:
        n += f"  (transcritos que sumiram durante a varredura e ficaram de fora: {VANISHED[0]})"
    if NOID[0]:
        n += f"  ({NOID[0]} tool_use sem id de bloco: contadas por posição, podem estar subcontadas)"
    return n


def parse_ts(s):
    if s is None:
        return None
    s = str(s).strip()
    if re.fullmatch(r"\d+(\.\d+)?", s):
        return dt.datetime.fromtimestamp(float(s), dt.timezone.utc)
    d = dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
    return d if d.tzinfo else d.replace(tzinfo=dt.timezone.utc)


def role_of(alias):
    if not alias:
        return "unbeaconed"
    for rx, role in ROLE_RES:
        if rx.match(alias):
            return role
    return "other:" + alias.split("-adhoc-")[0][:28]


def first_text(rec):
    c = (rec.get("message") or {}).get("content")
    if isinstance(c, list):
        c = " ".join(x.get("text", "") for x in c if isinstance(x, dict))
    return c or ""


def scan_session(path):
    """-> dict(role, start, first, turns, tools Counter) ou None. Ignora sidechain (subagentes).

    O Claude Code grava UM registro JSONL por bloco de conteúdo (thinking / text / tool_use) e todos levam o MESMO message.id
    (medido nos 1.354 transcritos retidos em 26/09: o dedup por message.id antes de contar via 3.858 dos 35.781 tool_use dos papéis
    de pool, ~11%). Por isso são DUAS contagens com chaves diferentes:
      * tokens / turnos  -> dedup por message.id (o uso se repete em cada registro da mesma mensagem: somar duplicaria)
      * tool_use         -> dedup por id do BLOCO (toolu_...), contado em TODO registro — nunca atrás do dedup de mensagem,
                            senão "nenhuma tentativa de tool negada" passa a significar "não consegui ver as tentativas"."""
    alias = start = first = None
    turns, seen, seen_tools, tools = 0, set(), set(), Counter()
    try:
        fh = open(path, errors="replace")
    except OSError:
        VANISHED[0] += 1
        return None
    with fh:
        for line in fh:
            try:
                r = json.loads(line)
            except Exception:
                continue
            if r.get("isSidechain"):
                continue
            if start is None and r.get("timestamp"):
                try:
                    start = parse_ts(r["timestamp"])
                except Exception:
                    pass
            t = r.get("type")
            if t == "user" and alias is None:
                m = BEACON.match(first_text(r).lstrip())
                alias = m.group(1) if m else ""
            elif t == "assistant":
                msg = r.get("message") or {}
                for i, b in enumerate(msg.get("content") or []):    # tool_use: por BLOCO, antes de qualquer dedup de mensagem
                    if isinstance(b, dict) and b.get("type") == "tool_use":
                        key = b.get("id")
                        if not key:                       # o bloco real sempre traz id (toolu_...); sem ele só resta a posição
                            NOID[0] += 1
                            key = (msg.get("id"), i, b.get("name"))
                        if key not in seen_tools:
                            seen_tools.add(key)
                            tools[b.get("name")] += 1
                if msg.get("id") in seen:
                    continue
                seen.add(msg.get("id"))
                u = msg.get("usage")
                total = sum(int(u.get(k) or 0) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")) if u else 0
                if total == 0:
                    continue                      # mensagem <synthetic> (uso 0) não é um turno de modelo: contá-la como "1º turno = 0" corromperia a cauda baixa
                if first is None:
                    first = total
                turns += 1
    if first is None:
        return None
    return dict(role=role_of(alias), alias=alias, start=start, first=first, turns=turns, tools=tools, path=str(path))


def sessions(since_hours, roles=None):
    if not PROJECTS.is_dir():
        raise SystemExit(f"diretório de transcritos não encontrado: {PROJECTS} (defina PPM_PROJECTS) — sem ele não há como medir, e uma tabela vazia pareceria 'nenhuma sessão'")
    cut = time.time() - since_hours * 3600
    for p in glob.glob(str(PROJECTS / "*" / "*.jsonl")):
        try:
            if os.path.getmtime(p) < cut:
                continue
        except OSError:                       # transcrito apagado entre o glob e o stat (visto ao vivo em 26/09, em transcritos de dog)
            VANISHED[0] += 1
            continue
        s = scan_session(p)
        if s and (not roles or s["role"] in roles):
            yield s


def med(xs):
    return int(statistics.median(xs)) if xs else None


# ----------------------------------------------------------------------------- first-turn
def cmd_first_turn(a):
    roles = set(filter(None, a.roles.split(",")))
    cutover = parse_ts(a.cutover) if a.cutover else None
    by = defaultdict(lambda: {"before": [], "after": []})
    unknown_ts = 0
    for s in sessions(a.since_hours, roles):
        if cutover is None:
            by[s["role"]]["after"].append(s["first"])
        elif s["start"] is None:
            unknown_ts += 1
        else:
            by[s["role"]]["after" if s["start"] >= cutover else "before"].append(s["first"])
    if not by:
        why = (f"{unknown_ts} sessão(ões) de pool existem mas têm timestamp ilegível e não dá pra separar antes/depois do corte" if unknown_ts
               else f"nenhuma sessão de pool com transcrito nas últimas {a.since_hours:g}h" + (f" (papéis: {a.roles})" if roles else ""))
        print(f"SEM AMOSTRA: {why}. Isto NÃO é medição de zero — é ausência de dado." + scan_notes())
        return 2
    out = {}
    for role, d in sorted(by.items()):
        out[role] = {k: {"n": len(v), "median": med(v), "p10": med(sorted(v)[: max(1, len(v) // 10)]) if v else None,
                          "p90": sorted(v)[min(len(v) - 1, math.ceil(len(v) * 0.9) - 1)] if v else None} for k, v in d.items()}
    if a.json:
        json.dump({"cutover": a.cutover, "unknown_ts": unknown_ts, "vanished": VANISHED[0], "tool_use_sem_id": NOID[0], "roles": out}, sys.stdout, indent=2, ensure_ascii=False)
        print()
        return 0
    if cutover is None:
        print(scan_notes().strip() or "(varredura completa: nenhum transcrito sumiu; toda tool_use tinha id)")
        print(f"{'papel':24s} {'n':>5s} {'mediana 1º turno':>17s} {'p10':>9s} {'p90':>9s}")
        for role, d in out.items():
            x = d["after"]
            print(f"{role:24s} {x['n']:5d} {x['median']:17,d} {x['p10']:9,d} {x['p90']:9,d}")
        return 0
    print(f"corte = {a.cutover}   (sessões sem timestamp legível: {unknown_ts})")
    print(scan_notes().strip() or "(varredura completa: nenhum transcrito sumiu; toda tool_use tinha id)")
    print(f"{'papel':24s} {'ANTES n':>8s} {'mediana':>10s} {'DEPOIS n':>9s} {'mediana':>10s} {'delta':>10s} {'%':>6s}")
    for role, d in out.items():
        b, f = d["before"], d["after"]
        if b["n"] and f["n"]:
            delta = f["median"] - b["median"]
            print(f"{role:24s} {b['n']:8d} {b['median']:10,d} {f['n']:9d} {f['median']:10,d} {delta:+10,d} {round(delta * 100 / b['median']):5d}%")
        else:
            print(f"{role:24s} {b['n']:8d} {b['median'] or 0:10,d} {f['n']:9d} {f['median'] or 0:10,d} {'(falta amostra de um dos lados)':>28s}")
    return 0


# ----------------------------------------------------------------------------- denied-attempts
def cmd_denied(a):
    m = json.load(open(MANIFEST, encoding="utf-8"))
    cutover = parse_ts(a.cutover) if a.cutover else None
    deny = {}
    for r in m["roles"].values():
        d = set(m["common"]["deny_tools"]) | set(r.get("deny_tools_extra", []))
        for ag in r["agents"]:
            deny[role_of("gastown.dog-0" if ag == "gastown.dog" else ag)] = d   # o beacon do dog é gastown.dog-N
    hits = defaultdict(Counter); n_sessions = Counter()
    for s in sessions(a.since_hours):
        if cutover and (s["start"] is None or s["start"] < cutover):
            continue
        d = deny.get(s["role"])
        if d is None:
            continue
        n_sessions[s["role"]] += 1
        for tool, c in s["tools"].items():
            if tool in d:
                hits[s["role"]][tool] += c
    print(f"sessões avaliadas (depois do corte): {dict(n_sessions) or 'nenhuma'}" + scan_notes())
    if not n_sessions:
        print("SEM AMOSTRA: nenhuma sessão de papel de pool depois do corte — não dá pra dizer que 'não há tentativas'. Espere spawns novos.")
        return 2
    no_data = sorted(r for r in deny if not n_sessions[r])
    if no_data:
        print(f"SEM DADO (nenhuma sessão na amostra — NÃO é 'sem tentativas'; a lista de deny desse papel não foi testada): {', '.join(no_data)}")
    if not hits:
        print("nenhuma tentativa de tool negada nos papéis com sessão — os cortes não parecem estar fazendo falta." + (" (papéis SEM DADO acima não foram avaliados)" if no_data else ""))
        return 0
    for role, c in hits.items():
        print(f"  ⚠ {role}: tentou tool NEGADA: {dict(c)}  -> reavaliar se essa tool deve sair de deny_tools no manifesto")
    return 1 if a.strict else 0


# ----------------------------------------------------------------------------- gate-rate
def wilson(k, n, z=1.96):
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    den = 1 + z * z / n
    c = (p + z * z / (2 * n)) / den
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / den
    return (max(0.0, c - h), min(1.0, c + h))


def norm_cdf(x):
    return 0.5 * (1 + math.erf(x / math.sqrt(2)))


def classify_fail_reason(reason):
    # ga-w3yvoz: um FAIL "mecânico" (plumbing do próprio gate: timeout de revisor, verdict bead fechado sem
    # PASS/FAIL explícito — qualquer que seja o label: pending/TIMEOUT/ABORTED/REQUEUED/ausente —, merge que
    # quebrou depois de um veredito all-PASS, integridade pós-merge falhou) é um estado DIFERENTE de um FAIL
    # "de revisão" (o revisor leu o diff e achou um defeito real). Os dois viram o MESMO "result": "FAIL" no
    # log — terceiro estado colapsado em booleano (root-class:error-vs-empty) — e por isso um pico de FAILs
    # mecânicos (ex.: gate travado, causa a investigar em outro bead) aparenta "queda de qualidade" pro
    # gate-rate sem ser uma.
    #
    # gate-fix-1 (ga-w3yvoz): a 1ª versão casava o LABEL cru (`"verdict:pending" in reason`), mas
    # quality-gate-dispatcher.sh usa o MESMO texto de label ("Reviewer N ${VERDICT_LABEL}: verdict bead
    # closed without explicit PASS...") tanto pro caso genuinamente mecânico (ninguém julgou — dispatcher.sh
    # ~9945) quanto pro fail-safe de comentário ilegível (ga-w7pm55 fail-safe — dispatcher.sh ~9938), que É
    # revisão real pendente de confirmação e por doutrina fica "code"/blocking. Casar o label cru confundia
    # os dois sempre que VERDICT_LABEL calhava de ser "verdict:pending". A frase abaixo só existe no template
    # genuinamente mecânico — e cabe dentro dos 200 chars que quality-gate-dispatcher.sh:8901 trunca antes de
    # gravar no log (`head -1 | cut -c1-200`), então funciona no dado real truncado, não só no texto completo.
    reason = reason or ""
    if reason.startswith("TIMEOUT"):
        return "mechanical"
    if "No reviewer judgment was recorded" in reason:
        return "mechanical"
    if reason.startswith("Merge failed"):
        return "mechanical"
    if reason.startswith("Post-merge integrity check failed"):
        return "mechanical"
    return "review"


def load_gate():
    runs, bad = [], 0
    if not GATE_LOG.exists():
        raise SystemExit(f"log do gate não encontrado: {GATE_LOG}")
    with open(GATE_LOG, errors="replace") as fh:
        for line in fh:
            try:
                r = json.loads(line)
            except Exception:
                bad += 1
                continue
            if r.get("event") == "dispatcher_complete" and str(r.get("dry_run")) in ("0", "false", "False", "") and r.get("result") in ("PASS", "FAIL"):
                try:
                    r["_ts"] = parse_ts(r["ts"])
                except Exception:
                    bad += 1
                    continue
                runs.append(r)
    return sorted(runs, key=lambda r: r["_ts"]), bad


def cmd_gate_rate(a):
    cut = parse_ts(a.cutover)
    w = dt.timedelta(hours=a.window_hours)
    runs, bad = load_gate()
    first = {}
    for r in runs:                                   # 1ª execução EVER de cada bead (a "1ª tentativa")
        first.setdefault(r["bead"], r)
    now = dt.datetime.now(dt.timezone.utc)
    def bucket(lo, hi, rig=None):
        xs = [r for r in first.values() if lo <= r["_ts"] < hi and (rig is None or r["rig"] == rig)]
        k = sum(1 for r in xs if r["result"] == "PASS")
        return k, len(xs)
    def mech_fails(lo, hi, rig=None):
        fails = [r for r in first.values() if lo <= r["_ts"] < hi and (rig is None or r["rig"] == rig) and r["result"] == "FAIL"]
        m = sum(1 for r in fails if classify_fail_reason(r.get("reason")) == "mechanical")
        return m, len(fails)
    lo_b, hi_b, lo_a, hi_a = cut - w, cut, cut, min(cut + w, now)
    kb, nb = bucket(lo_b, hi_b); ka, na = bucket(lo_a, hi_a)
    rig_names = sorted({r["rig"] for r in first.values() if lo_b <= r["_ts"] < hi_a})
    print(f"corte {a.cutover} | janela {a.window_hours}h antes x {(hi_a - lo_a).total_seconds() / 3600:.0f}h depois (linhas ilegíveis do log ignoradas: {bad})")
    print("métrica: 1ª execução do gate de cada bead == PASS  (TODOS os beads do gate: o log não registra quem construiu — gate.submitted_by vem vazio)\n")
    def line(lbl, k, n):
        lo, hi = wilson(k, n)
        print(f"  {lbl:22s} {k:4d}/{n:<4d} = {100 * k / n:5.1f}%   IC95% [{100 * lo:4.1f}%, {100 * hi:4.1f}%]" if n else f"  {lbl:22s}    0/0")
    line("ANTES", kb, nb); line("DEPOIS", ka, na)
    for rig in rig_names:
        k1, n1 = bucket(lo_b, hi_b, rig); k2, n2 = bucket(lo_a, hi_a, rig)
        if n1 + n2:
            print(f"    rig {rig:22s} antes {k1}/{n1}   depois {k2}/{n2}")
    mb, fb = mech_fails(lo_b, hi_b); ma, fa = mech_fails(lo_a, hi_a)
    if fb or fa:
        print(f"\n  dos FAILs, quantos são MECÂNICOS (timeout de revisor / verdict:pending / merge quebrou após all-PASS — plumbing do gate, não o código revisado): ANTES {mb}/{fb}   DEPOIS {ma}/{fa}")
        print("  mecânico != qualidade: se ele dominar a queda, o alarme abaixo aponta pro código errado — investigue o gate, não o corte de contexto/prompt.")
    if not nb or not na:
        print("\nVEREDITO: SEM AMOSTRA de um dos lados — não dá pra concluir (não é 'ok', é 'não sei'). Espere mais horas.")
        return 2
    # CONTROLE: a taxa do gate muda de regime sozinha (outras mudanças, mistura de beads). Sem ver a variação histórica, um teste de
    # significância dá falso alarme — medido: com um corte ARBITRÁRIO (sem nenhuma mudança) a taxa "caiu" 25 pontos, p~0.
    hist = []
    for i in range(1, a.history_windows + 1):
        h_hi = lo_b - w * (i - 1); h_lo = h_hi - w
        k, n = bucket(h_lo, h_hi)
        if n >= 20:
            hist.append((h_lo, k, n))
    if hist:
        rates = [k / n for _, k, n in hist]
        print(f"\n  histórico ({len(hist)} janelas de {a.window_hours:.0f}h anteriores, n>=20): " + "  ".join(f"{100 * k / n:.0f}%(n={n})" for _, k, n in hist))
        print(f"  faixa histórica: {100 * min(rates):.0f}% a {100 * max(rates):.0f}%")
    pb, pa = kb / nb, ka / na
    pool = (kb + ka) / (nb + na); se = math.sqrt(pool * (1 - pool) * (1 / nb + 1 / na)) or 1e-9
    z = (pa - pb) / se; p_drop = norm_cdf(z)         # P(depois < antes) unilateral sob H0 de igualdade
    print(f"\n  delta = {100 * (pa - pb):+.1f} pontos   (z={z:+.2f}; P(queda por acaso)={p_drop:.2f})")
    small = " [amostra pequena: <40 beads num lado]" if min(nb, na) < 40 else ""
    below_hist = bool(hist) and pa < min(rates)
    if pa >= pb:
        print(f"VEREDITO: OK — sem queda.{small}"); return 0
    if p_drop < 0.10 and below_hist:
        print(f"VEREDITO: ALERTA — queda significativa (p={p_drop:.2f}) E abaixo de TODAS as janelas históricas.{small}\n  Reverta a seção cortada que explica (doctrine.guarded em claude-overlays/pool-roles.json) ou o overlay do papel suspeito, e rode de novo.")
        return 1
    if p_drop < 0.10 and not hist:
        print(f"VEREDITO: SEM CONTROLE HISTÓRICO — queda significativa (p={p_drop:.2f}) mas nenhuma janela histórica com n>=20 pra separar queda real de variação do gate.{small}\n  Não dá pra concluir (não é 'ok', é 'não sei'): aumente --history-windows / --window-hours e meça de novo.")
        return 2
    why = "abaixo do ANTES mas dentro da faixa histórica (o gate varia sozinho)" if hist and not below_hist else "abaixo do ANTES mas sem significância"
    print(f"VEREDITO: {why} (p={p_drop:.2f}).{small}\n  Não reverta ainda: estenda --window-hours e meça de novo; com ~110 beads por janela o ruído é ~±4 pontos.")
    return 0


# ----------------------------------------------------------------------------- tool-usage (ga-nx5cqvk.7.1)
# Uso real de cada tool e de cada skill nas sessões de um papel (o Mayor) numa janela. SÓ MEDE E PROPÕE: nenhum corte, nenhuma config tocada.
# TRÊS estados por transcrito, nunca dois: lido-com-uso / lido-sem-uso (zero) / ILEGÍVEL (não sei). Um transcrito que não se leu nunca vira
# "zero uso": cortar uma tool com base nele esconderia do Mayor algo que ele usa. Por isso candidata a corte = zero uso E leitura COMPLETA.
# O mesmo vale para o que se compara com o uso: tool só é candidata com schema/listagem diferida LIDOS (`tools_measurable`); skill só com listagem medida E todo uso atribuído a uma
# skill dela (`skills_trusted`); custo não lido é 'não medi' e a soma que o contém é LIMITE INFERIOR, nunca zero. Exit: 0 = leitura completa e tools medidas; 2 = leitura incompleta,
# sem amostra ou schemas de tool NÃO medidos (skill não medida/não confiável fica dita no texto e em skills_measurable/skills_trusted do --json, e não muda o exit).
DIR_ROLES = [(re.compile(r"-agents-mayor$"), "mayor")]   # papel pelo diretório do projeto: ÚLTIMO recurso, só quando o beacon falta
SLASH_RE = re.compile(r"<command-name>\s*/?([^<\s]+?)\s*</command-name>")   # /skill digitado pelo usuário (não passa pela tool Skill)
LISTING_RE = re.compile(r"^- (\S+?)(?:\s\(([^)]*)\))?(?::\s|\s\(|$)")      # uma entrada '- nome: descrição', '- nome (apelido): descrição' ou só '- nome'; o grupo 2 é o APELIDO (o nome que o usuário digita: '/ship' para 'ship-local (ship)')
# Comandos NATIVOS do Claude Code (nunca são skill): um uso com um destes nomes que não casa com a listagem não é "skill sem atribuição". Lista conservadora de propósito:
# nome que ficasse de fora só deixa o relatório mais cauteloso (as candidatas de skill saem 'NÃO confiáveis'); nome de skill de verdade posto aqui esconderia um corte errado.
NATIVE_COMMANDS = frozenset({"exit", "quit", "login", "logout", "restart", "compact", "clear", "help", "model", "config", "resume", "cost", "context", "doctor", "memory",
                             "permissions", "mcp", "agents", "hooks", "ide", "vim", "usage", "rewind", "export", "effort", "theme", "add-dir", "plugin", "rename", "copy", "upgrade"})
HARNESS_TOOLS = {"DeferredToolPlaceholder"}              # placeholder do harness ("never call this tool"): não é tool de verdade
MAYOR_SETTINGS = ".gc/agents/mayor/.claude/settings.json (na cidade)"


def dir_role(path):
    d = os.path.basename(os.path.dirname(str(path)))
    for rx, role in DIR_ROLES:
        if rx.search(d):
            return role
    return None


def in_win(ts, since, until):
    return (since is None or ts >= since) and (until is None or ts < until)


def _ts(r):
    # vazio (sem campo) → None; ilegível → None. Quem usa decide o que None significa (aqui: "dentro da janela", a direção que nunca esconde um uso).
    try:
        return parse_ts(r.get("timestamp")) if r.get("timestamp") else None
    except Exception:
        return None


def listing_entries(content, names=None):
    """(sizes, aliases) da listagem de skills do contexto. sizes = {skill: caracteres}; aliases = {skill: [apelidos]} só das entradas '- nome (apelido): …'.
    Linha sem '- nome' continua a entrada anterior; `names` (se vier) barra um '- x' dentro de uma descrição de virar skill falsa.
    Conteúdo vazio → ({}, {}) (a listagem não foi medida, NÃO 'custo zero')."""
    out, ali, cur, ok = {}, {}, None, set(names or [])
    for ln in (content or "").split("\n"):
        m = LISTING_RE.match(ln)
        if m and (not ok or m.group(1) in ok):
            cur = m.group(1)
            out[cur] = len(ln) + 1
            if m.group(2) and m.group(2).strip():
                ali[cur] = [x for x in re.split(r"[,\s]+", m.group(2).strip()) if x]
        elif cur is not None and ln.strip():
            out[cur] += len(ln) + 1
    return out, ali


def listing_sizes(content, names=None):
    return listing_entries(content, names)[0]


def listing_record(a):
    """attachment skill_listing -> (kind, sizes, consistent, aliases). kind: 'I' (isInitial=true: a listagem INTEIRA), 'D' (isInitial=false: SÓ as skills acrescentadas
    desde a anterior) ou '?' (campo ausente/estranho: não dá para saber se é inteira ou parcial). consistent = o que se leu do `content` bate com `names` e
    `skillCount`; sem `names` não há como conferir e vale como NÃO consistente (o parse já perdeu entradas 'nome (apelido): …' uma vez, em silêncio)."""
    # vazio (campo ausente) → kind '?' e/ou NÃO consistente (a listagem não é medida); ilegível (tipo errado) → o mesmo: nunca vira "listagem de 0 skills" nem custo zero
    ini = a.get("isInitial")
    kind = "I" if ini is True else "D" if ini is False else "?"
    names = a.get("names")
    sizes, aliases = listing_entries(a.get("content"), names if isinstance(names, list) else None)
    cnt = a.get("skillCount")
    consistent = isinstance(names, list) and bool(names) and set(sizes) == set(names) and (not isinstance(cnt, int) or isinstance(cnt, bool) or cnt == len(names))
    return kind, sizes, consistent, aliases


def resolve_listing(recs):
    """Registros skill_listing de UMA sessão [(ts, ordem, kind, sizes, consistent, aliases)] -> ((ts, {skill: chars}, {skill: [apelidos]}), None) ou (None, motivo).
    Um registro 'I' REINICIA a listagem (é a inteira); um 'D' ACRESCENTA ao estado; a ordem é a do timestamp (empate: a do arquivo), então um registro
    antigo lido depois de um novo não o sobrescreve. A listagem só é medida se a última 'I' e tudo depois dela forem legíveis e coerentes: delta sem 'I'
    antes, registro de tipo desconhecido ou listagem que não bate com `names` = NÃO medida (nunca uma tabela feita de um pedaço da listagem)."""
    if not recs:
        return None, "nenhum registro skill_listing"
    state, alias, ts_last, ok, why, orphan, unk = None, {}, None, True, None, False, False
    for ts, _, kind, sizes, consistent, ali in sorted(recs, key=lambda x: (x[0], x[1])):
        if kind == "I":
            state, alias, ts_last, ok, why, orphan, unk = dict(sizes), dict(ali), ts, consistent, None if consistent else "listagem inicial não bate com names/skillCount", False, False
        elif kind == "?":
            unk = True
            if state is not None:
                ok, why = False, "registro sem isInitial (inteira ou parcial?)"
                ts_last = ts
        elif state is None:
            orphan = True                        # delta sem listagem inicial antes: não tem sobre o que acrescentar
        else:
            state.update(sizes)
            alias.update(ali)
            if not consistent and ok:
                ok, why = False, "delta não bate com names/skillCount"
            ts_last = ts
    if state is None:
        return None, "registro sem isInitial (inteira ou parcial?), sem listagem inicial" if unk else "só deltas (isInitial=false), sem listagem inicial na sessão" if orphan else "sem listagem inicial"
    return ((ts_last, state, alias), None) if ok else (None, why)


class UnreadableRecord(ValueError):
    """Registro assistant cujo message/content não se lê: não se sabe que tool_use ele traz. Quem chama marca o transcrito ILEGÍVEL (nunca 'sem tool_use', nunca traceback)."""


def tool_uses(r, seen):
    """Blocos tool_use NOVOS de um registro assistant -> [(nome da tool, nome da skill se for a tool Skill)]. Conta por id de BLOCO (como scan_session);
    `seen` = chaves já contadas. Bloco sem id cai em (message.id, posição, nome) e entra no residual NOID; nome ausente vira rótulo explícito (nunca None: não quebra a ordenação).
    Levanta UnreadableRecord se `message` não é objeto, ou `content` não é lista nem texto."""
    # vazio (sem message, sem content, content null/texto/lista vazia) → nenhum bloco (texto puro não carrega tool_use); falhou/ilegível (message que não é objeto, content que não é
    # lista nem texto) → UnreadableRecord: quem chama marca o transcrito ILEGÍVEL (antes: AttributeError/TypeError, ou o content-objeto lido como 'sem blocos')
    msg = r.get("message")
    if msg is not None and not isinstance(msg, dict):
        raise UnreadableRecord("message não é objeto")
    msg = msg or {}
    content = msg.get("content")
    if content is None or isinstance(content, str):
        content = []
    elif not isinstance(content, list):
        raise UnreadableRecord("content não é lista nem texto")
    mid = msg.get("id") if isinstance(msg.get("id"), str) else repr(msg.get("id"))   # message.id que não é texto (lista = não hasheável) vale pelo repr: distinto de outro id, nunca estoura
    out = []
    for i, b in enumerate(content):
        if not (isinstance(b, dict) and b.get("type") == "tool_use"):
            continue
        name = b.get("name") if isinstance(b.get("name"), str) and b.get("name") else "(tool sem nome)"
        key = b.get("id")
        if not key:
            NOID[0] += 1
            key = (mid, i, name)
        elif not isinstance(key, str):
            key = ("id", repr(key))                                                  # id de bloco que não é texto continua sendo a chave (por repr: lista não hasheável não estoura)
        if key in seen:
            continue
        seen.add(key)
        sk = None
        if name == "Skill":
            inp = b.get("input")
            v = inp.get("skill") if isinstance(inp, dict) else None
            sk = v if isinstance(v, str) and v else "(Skill sem nome)"
        out.append((name, sk))
    return out


def jsonl_in(d):
    """Nomes dos *.jsonl de uma pasta, ordenados: os MESMOS que o glob '*.jsonl' listava (nome com ponto na frente fica de fora), mas sem engolir o erro — glob.glob lê como vazia
    a pasta que existe e não lista. vazio (pasta AUSENTE, ou sem *.jsonl) → []; falhou (a pasta existe e não lista: PermissionError, não é pasta, erro de leitura) → o OSError SOBE:
    quem chama diz ILEGÍVEL, nunca 'sem arquivos'."""
    # vazio (a pasta não existe) → []; falhou (qualquer outro OSError: existe e não lista) → sobe para quem chama
    try:
        with os.scandir(d) as it:
            return sorted(e.name for e in it if e.name.endswith(".jsonl") and not e.name.startswith("."))
    except FileNotFoundError:
        return []


def scan_subagents(path, since, until, seen=None):
    """Arquivos <sessão>/subagents/*.jsonl: tools e skills usadas pelos SUBAGENTES do Mayor (o deny que se propõe na config do Mayor chega a eles?
    não verificado — por isso uso de subagente tira a tool/skill da lista de candidatas). -> dict(tools, skill, files, undated) ou dict(bad=motivo).
    Arquivo de subagente ilegível/vazio = a sessão inteira vira ILEGÍVEL (sem ele não se sabe se o subagente usou a tool); pasta AUSENTE = 0 arquivos, pasta que existe e
    não lista (PermissionError, ou que nem é pasta) = ILEGÍVEL. `seen` = chaves de bloco já contadas (scan_usage passa as do uso inline: o mesmo bloco não conta duas vezes)."""
    # vazio (pasta ausente, ou pasta sem *.jsonl) → 0 arquivos, ninguém usou nada pelos subagentes; falhou (a pasta existe e não lista) / ilegível / arquivo sem registro → bad: a sessão
    # vira ILEGÍVEL (nunca zero uso — glob.glob engole o OSError e lia a pasta que não lista como vazia)
    d = os.path.splitext(str(path))[0] + os.sep + "subagents"
    tools, skill, files, undated = Counter(), Counter(), 0, 0
    seen = set() if seen is None else seen
    try:
        found = jsonl_in(d)
    except OSError as e:
        return dict(bad=f"subagentes: pasta existe e não lista ({type(e).__name__})")
    for f in (d + os.sep + n for n in found):
        files += 1
        n_rec = 0
        try:
            with open(f, errors="replace") as fh:
                for line in fh:
                    if not line.strip():
                        continue
                    try:
                        r = json.loads(line)
                    except Exception:
                        return dict(bad=f"subagente {os.path.basename(f)[:24]}: linha JSON ilegível")
                    if not isinstance(r, dict):
                        return dict(bad=f"subagente {os.path.basename(f)[:24]}: registro que não é objeto")
                    n_rec += 1
                    ts = _ts(r)
                    if r.get("type") != "assistant" or not (ts is None or in_win(ts, since, until)):
                        continue
                    # vazio (o registro não traz tool_use) → nada a contar; falhou/ilegível (message/content torto) → bad: a sessão vira ILEGÍVEL (não se sabe o que o subagente usou)
                    try:
                        uses = tool_uses(r, seen)
                    except UnreadableRecord:
                        return dict(bad=f"subagente {os.path.basename(f)[:24]}: registro assistant com message/content ilegível")
                    for name, sk in uses:
                        tools[name] += 1
                        undated += ts is None
                        if sk is not None:
                            skill[sk] += 1
        except OSError as e:
            return dict(bad=f"subagente {os.path.basename(f)[:24]}: não leu ({type(e).__name__})")
        if n_rec == 0:
            return dict(bad=f"subagente {os.path.basename(f)[:24]}: nenhum registro (arquivo vazio)")
    return dict(tools=tools, skill=skill, files=files, undated=undated)


def scan_usage(path, since, until):
    """Um transcrito -> dict. state='unreadable' (+why) OU state='ok' com:
         tools/skill_tool/skill_slash/skill_mention (Counter, só dentro da janela [since, until)), skill_invoked (nomes em invoked_skills: PRESENÇA, não
         contagem), sub_tools/sub_skill (uso dos subagentes da sessão), schemas/listing/deferred (estado de contexto mais recente até `until`: NÃO é
         cortado por `since` — a listagem inicial nasce no começo de uma sessão longa, antes da janela), listing_why (por que a listagem não foi medida),
         ctx_undated (registros de schema/listagem sem data: ignorados, mas contados), shape_skipped (entradas de tool, ou registros de shape inteiros, que não se
         leram: puladas mas CONTADAS), alias, in_window.
    Conta tool_use por id de BLOCO (como scan_session). Um registro isSidechain DENTRO do arquivo é turno de SUBAGENTE: o uso dele conta em sub_tools/sub_skill (nunca como uso do Mayor: a tool
    do subagente não ocupa o contexto do Mayor) e o resto dele (usuário, @menção, schema, listagem) segue ignorado; o uso gravado nos arquivos subagents/ vem de scan_subagents, que não conta
    de novo o bloco que já veio inline. O que não se lê nunca some calado: entrada de schema = shape_skipped (o total vira LIMITE INFERIOR); delta com nome ilegível e registro assistant
    de message/content torto (UnreadableRecord, de tool_uses) = transcrito ILEGÍVEL."""
    droll = dir_role(path)
    # falhou/ilegível → 'unreadable' (NUNCA zero uso); vazio (nenhum registro) → também 'unreadable': arquivo sem registro não prova que nada foi usado
    try:
        fh = open(path, errors="replace")
    except OSError as e:
        return dict(state="unreadable", why=f"não abriu ({type(e).__name__})", dir_role=droll)
    alias, n_rec, bad, bad_chan, bad_delta, bad_msg, undated, in_window, ctx_undated, shape_skipped = None, 0, 0, 0, 0, 0, 0, False, 0, 0
    tools, skill_tool, skill_slash, skill_mention = Counter(), Counter(), Counter(), Counter()
    sub_tools, sub_skill = Counter(), Counter()                  # uso de SUBAGENTE INLINE (registro isSidechain no próprio arquivo do Mayor); soma com o dos arquivos subagents/
    seen_tools, seen_slash, seen_mention, seen_sub, skill_invoked, lrecs = set(), set(), set(), set(), set(), []
    schemas, deferred, first, last = {}, {}, None, None
    try:
        with fh:
            for line in fh:
                if not line.strip():
                    continue
                # falhou → bad (o transcrito vira 'unreadable': uma linha corrompida pode ter sido justo o tool_use que decide o corte)
                try:
                    r = json.loads(line)
                except Exception:
                    bad += 1
                    continue
                if not isinstance(r, dict):
                    bad += 1
                    continue
                n_rec += 1
                t, ts = r.get("type"), _ts(r)
                dentro = ts is None or in_win(ts, since, until)
                if r.get("isSidechain"):
                    # turno de SUBAGENTE gravado dentro do arquivo do Mayor: o uso é do subagente (nunca do Mayor: a tool dele não ocupa o contexto do Mayor), mas existe e vale
                    # como o dos arquivos subagents/ — sem contá-lo, a tool/skill usada só por ele sairia como «zero uso no Mayor E nos subagentes» (candidata a corte errada).
                    # vazio (sidechain que não é 'assistant', ou fora da janela) → nada a contar; sem data → conta como dentro da janela e a sessão também (nunca esconde um uso);
                    # falhou/ilegível (assistant com message/content torto) → bad_msg: o transcrito vira ILEGÍVEL (não se sabe o que o subagente usou), nunca 'sem uso' nem traceback
                    if t == "assistant" and dentro:
                        try:
                            uses = tool_uses(r, seen_sub)
                        except UnreadableRecord:
                            uses = []
                            bad_msg += 1
                        for name, sk in uses:
                            sub_tools[name] += 1
                            if ts is None:
                                undated += 1
                                in_window = True
                            if sk is not None:
                                sub_skill[sk] += 1
                    continue
                if ts is not None and dentro:
                    in_window = True
                    first = ts if first is None or ts < first else first
                    last = ts if last is None or ts > last else last
                if t == "user":
                    txt = first_text(r)
                    if alias is None:
                        m = BEACON.match(txt.lstrip())
                        alias = m.group(1) if m else ""
                    if dentro and "<command-name>" in txt:
                        for m in SLASH_RE.finditer(txt):
                            key = (r.get("uuid"), m.group(1)) if r.get("uuid") else None
                            if key is None or key not in seen_slash:
                                seen_slash.add(key)
                                skill_slash[m.group(1)] += 1
                                if ts is None:
                                    undated += 1
                                    in_window = True      # uso sem data: conta como dentro da janela (nunca esconde um uso), então a sessão também
                elif t == "assistant":
                    if not dentro:
                        continue
                    # vazio (o registro não traz tool_use) → nada a contar; falhou/ilegível (message/content torto) → bad_msg: o transcrito vira ILEGÍVEL (nunca 'sem uso' nem traceback)
                    try:
                        uses = tool_uses(r, seen_tools)
                    except UnreadableRecord:
                        uses = []
                        bad_msg += 1
                    for name, sk in uses:
                        tools[name] += 1
                        if ts is None:
                            undated += 1
                            in_window = True
                        if sk is not None:
                            skill_tool[sk] += 1
                elif ts is None and (t == "api-request-shape" or (t == "attachment" and isinstance(r.get("attachment"), dict) and r["attachment"].get("type") in ("skill_listing", "deferred_tools_delta"))):
                    ctx_undated += 1                    # registro de CONTEXTO (schema/listagem) sem data: não dá para ordenar → fica de fora, mas é CONTADO (não some calado)
                elif t == "api-request-shape" and ts is not None and (until is None or ts < until):
                    # vazio (shape sem `tools`, null ou lista vazia) → nenhuma tool neste registro (o registro não diz nada ilegível: não conta); ilegível (shape que não é objeto, `tools` que não é
                    # lista, entrada que não é objeto ou sem nome em texto) → CONTADA em shape_skipped e o total das carregadas vira LIMITE INFERIOR: nunca uma tool que some calada
                    sh = r.get("shape")
                    tls = sh.get("tools") if isinstance(sh, dict) else None
                    if not isinstance(sh, dict) or not (tls is None or isinstance(tls, list)):
                        shape_skipped += 1
                    for tl in tls if isinstance(tls, list) else []:
                        if not (isinstance(tl, dict) and isinstance(tl.get("name"), str) and tl["name"]):
                            shape_skipped += 1
                        elif tl["name"] not in schemas or ts >= schemas[tl["name"]][0]:
                            schemas[tl["name"]] = (ts, len(json.dumps(tl, ensure_ascii=False, separators=(",", ":"))), bool(tl.get("defer_loading")),
                                                   "type" in tl and "input_schema" not in tl)
                elif t == "attachment" and (until is None or ts is None or ts < until):
                    a = r.get("attachment")
                    if not isinstance(a, dict):
                        continue
                    at = a.get("type")
                    if at == "skill_listing":
                        if ts is not None:               # sem data não dá para ordenar inteira/delta: a listagem some e vira 'não medida' (nunca chute)
                            kind, sizes, consistent, ali = listing_record(a)
                            lrecs.append((ts, n_rec, kind, sizes, consistent, ali))
                    elif at == "skill_mention" and dentro:
                        # vazio (sem skillName) / ilegível (não é texto) → o uso não é atribuível a nenhuma skill: bad_chan, e o transcrito vira ILEGÍVEL (nunca "não usou")
                        sn = a.get("skillName")
                        key = (r.get("uuid"), sn) if r.get("uuid") else None
                        if not (isinstance(sn, str) and sn):
                            bad_chan += 1
                        elif key is None or key not in seen_mention:
                            seen_mention.add(key)
                            skill_mention[sn] += 1
                            if ts is None:
                                undated += 1
                                in_window = True
                    elif at == "invoked_skills":
                        # lista ausente/vazia → nenhuma skill citada (legítimo); lista que não é lista, ou item sem nome legível → bad_chan (ILEGÍVEL), nunca "ninguém citou"
                        lst = a.get("skills")
                        if lst is not None and not isinstance(lst, list):
                            bad_chan += 1
                        for sk in lst if isinstance(lst, list) else []:
                            if isinstance(sk, dict) and isinstance(sk.get("name"), str) and sk["name"]:
                                skill_invoked.add(sk["name"])
                            else:
                                bad_chan += 1
                    elif at == "deferred_tools_delta" and ts is not None:
                        # vazio (sem addedLines) / ilegível (addedLines que não bate com addedNames, ou linha que não é texto) → custo None = 'não medi' (NUNCA o tamanho do nome como se fosse a linha);
                        # a retirada vira marca (ts, False) e vale pela DATA, também entre sessões (uma retirada numa sessão mais nova tira a tool; uma adição mais nova a devolve)
                        # NOMES: vazio (campo ausente/null/lista vazia) → nada a registrar; ilegível (campo que não é lista, ou item que não é texto não vazio — não-hasheável estourava TypeError,
                        # número/null estouravam na ordenação e ''/texto no lugar da lista virava «tool» de nome lixo) → bad_delta: o transcrito vira ILEGÍVEL, nunca uma exceção que derruba a medição inteira nem um nome lido pela metade
                        names, gone, lines = a.get("addedNames"), a.get("removedNames"), a.get("addedLines")
                        names, gone = [] if names is None else names, [] if gone is None else gone
                        if not (isinstance(names, list) and isinstance(gone, list) and all(isinstance(n, str) and n for n in names + gone)):
                            bad_delta += 1
                            continue
                        lines = lines if isinstance(lines, list) else []            # addedLines que não é lista = nenhuma linha lida: custo None para todas (nunca um caractere do texto como a linha)
                        for i, n in enumerate(names):
                            cost = len(lines[i]) + 1 if len(lines) == len(names) and isinstance(lines[i], str) else None
                            if n not in deferred or ts >= deferred[n][0]:
                                deferred[n] = (ts, cost)
                        for n in gone:
                            if n not in deferred or ts >= deferred[n][0]:
                                deferred[n] = (ts, False)
    except OSError as e:
        return dict(state="unreadable", why=f"erro de leitura ({type(e).__name__})", dir_role=droll)
    if bad:
        return dict(state="unreadable", why=f"{bad} linha(s) JSON ilegível(is)", dir_role=droll)
    if bad_chan:
        return dict(state="unreadable", why=f"{bad_chan} registro(s) skill_mention/invoked_skills sem nome legível (uso não atribuível)", dir_role=droll)
    if bad_delta:
        return dict(state="unreadable", why=f"{bad_delta} registro(s) deferred_tools_delta com nome de tool ilegível (a listagem diferida não é atribuível)", dir_role=droll)
    if bad_msg:
        return dict(state="unreadable", why=f"{bad_msg} registro(s) assistant com message/content ilegível (os tool_use dele não se leem)", dir_role=droll)
    if n_rec == 0:
        return dict(state="unreadable", why="nenhum registro (arquivo vazio)", dir_role=droll)
    sub = scan_subagents(path, since, until, seen_sub)
    if "bad" in sub:
        return dict(state="unreadable", why=sub["bad"], dir_role=droll)
    listing, listing_why = resolve_listing(lrecs)
    return dict(state="ok", dir_role=droll, alias=alias or "", in_window=in_window, first=first, last=last, undated=undated + sub["undated"],
                tools=tools, skill_tool=skill_tool, skill_slash=skill_slash, skill_mention=skill_mention, skill_invoked=skill_invoked,
                sub_tools=sub_tools + sub["tools"], sub_skill=sub_skill + sub["skill"], sub_files=sub["files"], schemas=schemas, listing=listing, listing_why=listing_why, deferred=deferred,
                ctx_undated=ctx_undated, shape_skipped=shape_skipped)


def probe_alias(path):
    """Alias do beacon da 1ª mensagem de usuário (fora sidechain), lendo só até ela. '' = sem beacon (ou nenhum registro de usuário).
    Levanta OSError se não abre/não lê — quem chama trata como ILEGÍVEL. Linha corrompida antes da 1ª mensagem é pulada aqui;
    a leitura completa (scan_usage) é quem a conta."""
    # vazio (sem registro de usuário) → '' (cai no papel pelo diretório); falhou (OSError) → sobe: ilegível, nunca '' calado
    with open(path, errors="replace") as fh:
        for line in fh:
            try:
                r = json.loads(line)
            except Exception:
                continue
            if isinstance(r, dict) and r.get("type") == "user" and not r.get("isSidechain"):
                m = BEACON.match(first_text(r).lstrip())
                return m.group(1) if m else ""
    return ""


def note_unreadable(g, roles, droll, label, why):
    """Um transcrito (ou uma pasta de projeto) que não se leu -> o contador certo, pelo papel do DIRETÓRIO (o único que se tem de um transcrito que não se leu inteiro): sem papel conhecido =
    papel NÃO verificável (podia ser do Mayor: a leitura fica incompleta); de outro papel que não está no escopo = contado à parte; do escopo = ILEGÍVEL no escopo."""
    if not droll:
        g["unreadable_unverifiable"].append((label, why))     # sem beacon (não abriu) nem diretório conhecido: papel não verificável
    elif roles and droll not in roles:
        g["unreadable_other"] += 1
    else:
        g["unreadable"].append((label, why))


def collect_usage(since, until, roles):
    """Varre os transcritos com mtime >= since e soma. `roles` vazio = todos. Devolve o agregado + a contabilidade dos três estados."""
    if not PROJECTS.is_dir():
        raise SystemExit(f"diretório de transcritos não encontrado: {PROJECTS} (defina PPM_PROJECTS) — sem ele não há como medir, e uma tabela vazia pareceria 'nenhuma sessão'")
    g = dict(files=0, sessions=0, role_src=Counter(), unreadable=[], unreadable_unverifiable=[], unreadable_other=0, other_roles=0, undecidable=0,
             out_of_window=0, undated=0, first=None, last=None, tool_calls=Counter(), tool_users=defaultdict(set), skill_tool=Counter(),
             skill_slash=Counter(), skill_mention=Counter(), skill_invoked=defaultdict(set), skill_users=defaultdict(set), sub_tools=Counter(), sub_skill=Counter(),
             sub_files=0, schemas={}, listing=None, listing_why=Counter(), deferred={}, ctx_undated=0, shape_skipped=0)
    # vazio (a raiz sem pasta de projeto, ou pasta sem *.jsonl) → files=0 → 'SEM AMOSTRA' (nunca tabela de zeros); falhou (a raiz, ou uma pasta de projeto, existe e não lista — o glob.glob
    # engolia o OSError e lia 'sem transcritos') → a raiz: erro ALTO com a causa; a pasta de projeto: ILEGÍVEL pela triagem de papel do diretório, nunca 'sem sessão'; sumiu no stat → ILEGÍVEL (abaixo)
    try:
        with os.scandir(PROJECTS) as it:
            projs = sorted(e.name for e in it if e.is_dir() and not e.name.startswith("."))     # pasta de projeto = só diretório sem ponto na frente, como o '*' do glob
    except OSError as e:
        raise SystemExit(f"diretório de transcritos não lista: {PROJECTS} ({type(e).__name__}) — sem ele não há como medir, e uma tabela vazia pareceria 'nenhuma sessão'")
    paths = []
    for n in projs:
        try:
            paths += [str(PROJECTS / n / f) for f in jsonl_in(PROJECTS / n)]
        except OSError as e:
            note_unreadable(g, roles, dir_role(str(PROJECTS / n / "x")), f"{n[-24:]}/*", f"pasta de projeto não lista ({type(e).__name__})")
    for p in sorted(paths):
        droll = dir_role(p)
        try:
            old = os.path.getmtime(p) < since.timestamp()
        except OSError:
            old = False                   # sem mtime não dá pra dizer que é velho: entra e vira ILEGÍVEL na leitura (nunca some calado)
        if old:
            continue
        g["files"] += 1
        try:
            alias = probe_alias(p)        # só o beacon: o papel decide ANTES de ler o transcrito inteiro (milhares são de outros papéis)
        except OSError as e:
            res = dict(state="unreadable", why=f"não leu ({type(e).__name__})", dir_role=droll)
        else:
            role, src = role_of(alias), "beacon"
            if role == "unbeaconed":
                role, src = (droll, "diretório") if droll else ("unbeaconed", None)
            if roles and role not in roles:
                g["undecidable" if role == "unbeaconed" else "other_roles"] += 1
                continue
            res = scan_usage(p, since, until)
        label = f"{os.path.basename(os.path.dirname(p))[-24:]}/{os.path.basename(p)[:8]}"
        if res["state"] == "unreadable":
            note_unreadable(g, roles, res["dir_role"], label, res["why"])
            continue
        if not res["in_window"]:
            g["out_of_window"] += 1
            continue
        sid = g["sessions"]
        g["sessions"] += 1
        g["role_src"][src] += 1
        g["undated"] += res["undated"]
        for k in ("first", "last"):
            if res[k] is not None and (g[k] is None or (res[k] < g[k] if k == "first" else res[k] > g[k])):
                g[k] = res[k]
        g["tool_calls"].update(res["tools"])
        for n in res["tools"]:
            g["tool_users"][n].add(sid)
        g["skill_tool"].update(res["skill_tool"])
        g["skill_slash"].update(res["skill_slash"])
        g["skill_mention"].update(res["skill_mention"])
        for n in set(res["skill_tool"]) | set(res["skill_slash"]) | set(res["skill_mention"]):
            g["skill_users"][n].add(sid)
        for n in res["skill_invoked"]:
            g["skill_invoked"][n].add(sid)
        g["sub_tools"].update(res["sub_tools"])
        g["sub_skill"].update(res["sub_skill"])
        g["sub_files"] += res["sub_files"]
        for n, v in res["schemas"].items():
            if n not in g["schemas"] or v[0] >= g["schemas"][n][0]:
                g["schemas"][n] = v
        # a listagem desta sessão foi medida (inicial + deltas) → a MAIS RECENTE entre as sessões vence; não foi → o motivo é contado, nunca um pedaço vira tabela
        if res["listing"] is None:
            g["listing_why"][res["listing_why"]] += 1
        elif g["listing"] is None or res["listing"][0] >= g["listing"][0]:
            g["listing"] = res["listing"]
        for n, v in res["deferred"].items():              # a marca MAIS RECENTE de cada tool vale (adição ou retirada), como nos schemas
            if n not in g["deferred"] or v[0] >= g["deferred"][n][0]:
                g["deferred"][n] = v
        g["ctx_undated"] += res["ctx_undated"]
        g["shape_skipped"] += res["shape_skipped"]
    return g


def skill_credit(listed, used, aliases=None):
    """Nome USADO -> nomes da listagem que ele credita: igual (ou, se não existe, o sufixo após '.' ou ':': uso 'gc-work' credita 'core.gc-work'); e SEMPRE o
    apelido da listagem ('- ship-local (ship): …' credita 'ship-local' quando o usado é 'ship', o nome que o usuário digita). Casar demais só POUPA um corte
    (direção segura); casar de menos cortaria skill em uso — por isso o que não casa com nada nem é comando nativo derruba a confiança nas candidatas (usage_tables)."""
    hits = [used] if used in listed else [n for n in listed if n.endswith("." + used) or n.endswith(":" + used)]
    return hits + [n for n, al in sorted((aliases or {}).items()) if used in al and n in listed and n not in hits]


def usage_tables(g, cpt):
    """Agregado -> linhas de tools e de skills + candidatas. `complete` = nenhum transcrito ILEGÍVEL no escopo, nenhum de papel NÃO verificável (podia ser do
    Mayor) e ≥1 sessão lida. Candidata = zero uso no Mayor E nos subagentes dele E (skill) fora de invoked_skills, com leitura completa; a skill ainda precisa
    de uma listagem MEDIDA (`skills_measurable`) e de todo uso atribuído (`skills_trusted`: nenhum nome usado que não case com a listagem nem seja comando nativo): sem a
    listagem não há tabela nem candidata de skill, e com uso sem atribuição não há candidata. Tool precisa de `tools_measurable` (algum schema ou linha diferida lido)."""
    tok = lambda chars: None if chars is None else math.ceil(chars / cpt)
    complete = not g["unreadable"] and not g["unreadable_unverifiable"] and g["sessions"] > 0
    # retirada (False) = a tool saiu da listagem diferida; custo None = a linha dela não foi lida ('não medi'), nunca o tamanho do nome
    dfl = {n: v[1] for n, v in g["deferred"].items() if v[1] is not False}
    # tools_measurable: pelo menos UM schema (api-request-shape) ou UMA entrada da listagem diferida foi lido; sem nenhum, a tabela só tem as tools que foram CHAMADAS
    # e 'custo 0' / 'nada para cortar' seria o vazio lido como medida
    tools_ok = bool(g["schemas"]) or bool(dfl)
    rows = []
    for n in sorted(set(g["schemas"]) | set(dfl) | set(g["tool_calls"]) | set(g["sub_tools"])):
        if n in HARNESS_TOOLS:
            continue
        sc = g["schemas"].get(n)
        server = bool(sc and sc[3])
        if server:
            kind, chars = "servidor", None            # tool de servidor: o uso não aparece como tool_use, então 'zero' NÃO é medível (nunca candidata)
        elif sc and not sc[2]:
            kind, chars = "carregada", sc[1]          # schema inteiro a cada turno
        elif n in dfl or (sc and sc[2]):
            kind, chars = "adiada", dfl.get(n)   # só a linha da listagem; o schema só entra via ToolSearch
        else:
            kind, chars = "não medida", None
        rows.append(dict(name=n, calls=g["tool_calls"].get(n, 0), sub_calls=g["sub_tools"].get(n, 0), sessions=len(g["tool_users"].get(n, ())), kind=kind, chars=chars, tokens=tok(chars)))
    skills_ok = g["listing"] is not None
    listed = g["listing"][1] if skills_ok else {}
    aliases = g["listing"][2] if skills_ok else {}
    used_names = set(g["skill_tool"]) | set(g["skill_slash"]) | set(g["skill_mention"])
    credit = {u: skill_credit(listed, u, aliases) for u in used_names | set(g["sub_skill"]) | set(g["skill_invoked"])}
    srows = []
    for n, chars in sorted(listed.items()):
        us = [u for u in used_names if n in credit[u]]
        subs = [u for u in g["sub_skill"] if n in credit[u]]
        invs = [u for u in g["skill_invoked"] if n in credit[u]]
        srows.append(dict(name=n, calls=sum(g["skill_tool"].get(u, 0) + g["skill_slash"].get(u, 0) + g["skill_mention"].get(u, 0) for u in us),
                          via_skill=sum(g["skill_tool"].get(u, 0) for u in us), via_slash=sum(g["skill_slash"].get(u, 0) for u in us),
                          via_mention=sum(g["skill_mention"].get(u, 0) for u in us), sub_calls=sum(g["sub_skill"].get(u, 0) for u in subs),
                          invoked_sessions=len(set().union(*[g["skill_invoked"][u] for u in invs])) if invs else 0,
                          sessions=len(set().union(*[g["skill_users"][u] for u in us])) if us else 0, chars=chars, tokens=tok(chars)))
    outside = [dict(name=u, calls=g["skill_tool"].get(u, 0) + g["skill_slash"].get(u, 0) + g["skill_mention"].get(u, 0), sessions=len(g["skill_users"][u]))
               for u in sorted(used_names) if skills_ok and not credit[u]]
    used_unlisted = [dict(name=u, calls=g["skill_tool"].get(u, 0) + g["skill_slash"].get(u, 0) + g["skill_mention"].get(u, 0), sessions=len(g["skill_users"][u]))
                     for u in sorted(used_names) if not skills_ok]
    # uso (Mayor, subagente ou invoked_skills) que não casa com NENHUMA skill da listagem e não é comando nativo: pode ser uma skill listada com outro nome → nenhuma
    # skill pode ser declarada candidata (o 'não casei' não é 'não usou'). Comando nativo conhecido (exit, login…) é só ruído e fica de fora.
    unattr = [dict(name=u, calls=g["skill_tool"].get(u, 0) + g["skill_slash"].get(u, 0) + g["skill_mention"].get(u, 0), sub_calls=g["sub_skill"].get(u, 0),
                   invoked_sessions=len(g["skill_invoked"].get(u, ())), sessions=len(g["skill_users"].get(u, ())))
              for u in sorted(credit) if skills_ok and not credit[u] and u not in NATIVE_COMMANDS]
    skills_trusted = skills_ok and not unattr
    rows.sort(key=lambda x: (x["calls"] > 0, -(x["chars"] or 0), x["name"]))
    srows.sort(key=lambda x: (x["calls"] > 0, -(x["chars"] or 0), x["name"]))
    cut_kind = ("carregada", "adiada")
    cand_t = [x for x in rows if complete and x["calls"] == 0 and x["sub_calls"] == 0 and x["kind"] in cut_kind]
    held_t = [x for x in rows if complete and x["calls"] == 0 and x["sub_calls"] > 0 and x["kind"] in cut_kind]
    cand_s = [x for x in srows if complete and skills_trusted and x["calls"] == 0 and x["sub_calls"] == 0 and not x["invoked_sessions"]]
    held_s = [x for x in srows if complete and x["calls"] == 0 and (x["sub_calls"] > 0 or x["invoked_sessions"])]
    # o total das carregadas só é o total quando TODA tool que ocupa o contexto tem custo lido; tool usada sem schema na lista (não medida) ou de servidor (sem custo lido) = LIMITE INFERIOR;
    # entrada de schema que não se leu (shape_skipped: podia ser uma tool carregada de verdade) também: o custo dela não entra na soma
    unmeasured_loaded = [x["name"] for x in rows if x["kind"] in ("não medida", "servidor")]
    return dict(complete=complete, tools=rows, skills=srows, skills_outside_listing=outside, skills_used_unlisted=used_unlisted, skills_measurable=skills_ok,
                skills_trusted=skills_trusted, skills_unattributed=unattr, tools_measurable=tools_ok,
                cand_tools=cand_t, cand_skills=cand_s, held_tools=held_t, held_skills=held_s,
                tokens_loaded=sum(x["tokens"] or 0 for x in rows if x["kind"] == "carregada"), tokens_loaded_lower_bound=bool(unmeasured_loaded) or g["shape_skipped"] > 0,
                tokens_loaded_unmeasured=unmeasured_loaded, shape_skipped=g["shape_skipped"], tokens_listing=sum(x["tokens"] or 0 for x in srows) if skills_ok else None)


def lever_tool(x):
    why = "tira o schema do contexto" if x["kind"] == "carregada" else "tira só a linha da listagem diferida (o schema já não ocupa contexto)"
    mcp = " [tool MCP: nenhum mcp__ em deny_tools do manifesto, sem precedente medido — validar no corte]" if x["name"].startswith("mcp__") else ""
    return f'permissions.deny += ["{x["name"]}"] — {why}{mcp}'


def lever_skill(x):
    plug = f' (ou enabledPlugins {{"<plugin {x["name"].split(":")[0]}>": false}}: esconde TODAS as skills dele)' if ":" in x["name"] else ""
    return f'skillOverrides["{x["name"]}"] = "off"{plug}'


def mcp_server(n):
    return n.split("__")[1] if n.startswith("mcp__") and n.count("__") >= 2 else None


def cmd_tool_usage(a):
    roles = set(filter(None, a.roles.split(",")))
    now = dt.datetime.now(dt.timezone.utc)
    since = parse_ts(a.since) if a.since else now - dt.timedelta(hours=a.since_hours)
    until = parse_ts(a.until) if a.until else None
    g = collect_usage(since, until, roles)
    T = usage_tables(g, a.chars_per_token)
    un, unv = g["unreadable"], g["unreadable_unverifiable"]
    if a.json:
        json.dump({"since": since.isoformat(), "until": until.isoformat() if until else None, "roles": sorted(roles), "chars_per_token": a.chars_per_token,
                   "complete": T["complete"], "files_in_mtime_window": g["files"], "sessions_read": g["sessions"], "subagent_files_read": g["sub_files"], "role_src": dict(g["role_src"]),
                   "unreadable_in_scope": un, "unreadable_role_unverifiable": unv, "unreadable_other_dirs": g["unreadable_other"],
                   "undecidable_role": g["undecidable"], "other_roles": g["other_roles"], "out_of_window": g["out_of_window"], "undated_events": g["undated"],
                   "first": g["first"].isoformat() if g["first"] else None, "last": g["last"].isoformat() if g["last"] else None,
                   "undated_context_records": g["ctx_undated"], "tools_measurable": T["tools_measurable"],
                   "tokens_tools_loaded": T["tokens_loaded"], "tokens_tools_loaded_is_lower_bound": T["tokens_loaded_lower_bound"], "tokens_tools_loaded_unmeasured": T["tokens_loaded_unmeasured"],
                   "shape_entries_skipped": T["shape_skipped"],
                   "tokens_skill_listing": T["tokens_listing"], "tools": T["tools"], "skills": T["skills"],
                   "skills_measurable": T["skills_measurable"], "skills_trusted": T["skills_trusted"], "skills_unattributed": T["skills_unattributed"], "skill_listing_unmeasured_sessions": dict(g["listing_why"]),
                   "skills_outside_listing": T["skills_outside_listing"], "skills_used_unlisted": T["skills_used_unlisted"],
                   "cand_tools": [dict(x, lever=lever_tool(x)) for x in T["cand_tools"]], "cand_skills": [dict(x, lever=lever_skill(x)) for x in T["cand_skills"]],
                   "held_tools": T["held_tools"], "held_skills": T["held_skills"],
                   "lever_file": MAYOR_SETTINGS, "cut_applied": False}, sys.stdout, indent=2, ensure_ascii=False, default=str)
        print()
        return 0 if T["complete"] and T["tools_measurable"] else 2
    print(f"janela [{since.isoformat()} , {until.isoformat() if until else 'agora'})  papéis: {a.roles or 'todos'}  estimador: tokens ≈ caracteres/{a.chars_per_token:g} (NÃO é a contagem do tokenizer)")
    print(f"transcritos com mtime na janela: {g['files']} | sessões LIDAS no escopo: {g['sessions']} (papel por beacon: {g['role_src'].get('beacon', 0)}, por diretório: {g['role_src'].get('diretório', 0)})"
          f" + {g['sub_files']} arquivo(s) de subagente delas | eventos entre {g['first'] or '-'} e {g['last'] or '-'}")
    print(f"ILEGÍVEIS no escopo: {len(un)}" + ("".join(f"\n    ✗ {l}: {w}" for l, w in un) if un else ""))
    print(f"fora do escopo, só para o leitor saber: outros papéis {g['other_roles']}, sem papel decidível {g['undecidable']} (sem beacon e fora do diretório do Mayor: NÃO contadas), "
          f"sem evento na janela {g['out_of_window']}, ilegíveis de outro diretório {g['unreadable_other']}, ilegíveis de papel NÃO verificável {len(unv)}"
          + (f", eventos sem timestamp contados como dentro da janela {g['undated']}" if g["undated"] else "")
          + (f", registros de schema/listagem sem timestamp IGNORADOS {g['ctx_undated']}" if g["ctx_undated"] else "") + scan_notes())
    if unv:
        print("ILEGÍVEIS de papel NÃO verificável (podiam ser do Mayor; sem eles a leitura é INCOMPLETA): " + "; ".join(f"{l}: {w}" for l, w in unv))
    if not g["sessions"]:
        print("SEM AMOSTRA: nenhuma sessão lida do papel na janela. Isto NÃO é medição de zero uso — é ausência de dado." + (" Há transcritos ILEGÍVEIS acima." if un else ""))
        return 2
    print("usos = tool_use por id de bloco dentro da janela: 'usos' = do Mayor (turno isSidechain dentro do arquivo dele NÃO é do Mayor), 'subag.' = de subagente dele (esses turnos inline + os arquivos subagents/); "
          "skill = tool Skill + /comando digitado + @menção; invoked_skills (presença, sem contagem) só TIRA a skill da lista de candidatas\n")
    def tbl(title, rows, cols):
        print(title)
        print("  " + "  ".join(f"{h:>{w}s}" if i else f"{h:{w}s}" for i, (h, w, _) in enumerate(cols)))
        for x in rows:
            print("  " + "  ".join((f"{f(x):>{w}s}" if i else f"{f(x):{w}s}") for i, (h, w, f) in enumerate(cols)))
    num = lambda v: "não medi" if v is None else f"{v:,d}"
    tk = lambda v: "custo não medi" if v is None else f"~{v:,d} tokens"
    if not T["tools_measurable"]:
        tot = "custo NÃO medido (nenhum schema nem linha da listagem diferida foi lido: só os usos valem; sem total e sem candidata de tool)"
    elif T["tokens_loaded_lower_bound"]:
        unm, nsk = T["tokens_loaded_unmeasured"], T["shape_skipped"]
        skp = f"{nsk} entrada(s) de schema ilegível(is), puladas sem custo lido"
        tot = (f"≥ {T['tokens_loaded']:,d} tokens (LIMITE INFERIOR: {len(unm)} tool(s) sem custo lido — {', '.join(unm[:6])}{', …' if len(unm) > 6 else ''})" + (f" (+ {skp})" if nsk else "")
               if unm else f"≥ {T['tokens_loaded']:,d} tokens (LIMITE INFERIOR: {skp})")
    else:
        tot = f"≈ {T['tokens_loaded']:,d} tokens"
    tbl(f"== TOOLS ({len(T['tools'])}) — zero uso primeiro; ~tokens = schema (carregada) ou linha da listagem (adiada); total das carregadas {tot}", T["tools"],
        [("tool", 46, lambda x: x["name"]), ("usos", 6, lambda x: str(x["calls"])), ("subag.", 7, lambda x: str(x["sub_calls"])), ("sessões", 8, lambda x: str(x["sessions"])),
         ("custo", 11, lambda x: x["kind"]), ("~tokens", 9, lambda x: num(x["tokens"]))])
    print()
    if T["skills_measurable"]:
        tbl(f"== SKILLS na listagem ({len(T['skills'])}) — zero uso primeiro; ~tokens = a linha da skill na listagem; total ≈ {T['tokens_listing']:,d} tokens", T["skills"],
            [("skill", 46, lambda x: x["name"]), ("usos", 6, lambda x: str(x["calls"])), ("via Skill", 10, lambda x: str(x["via_skill"])), ("via /cmd", 9, lambda x: str(x["via_slash"])),
             ("via @", 6, lambda x: str(x["via_mention"])), ("subag.", 7, lambda x: str(x["sub_calls"])), ("invoked", 8, lambda x: str(x["invoked_sessions"])),
             ("sessões", 8, lambda x: str(x["sessions"])), ("~tokens", 9, lambda x: num(x["tokens"]))])
        if T["skills_outside_listing"]:
            print("  usados mas FORA da listagem medida (comando nativo, skill que não está nela ou que ela já não traz — causa NÃO medida): "
                  + ", ".join(f"{x['name']}×{x['calls']}" for x in T["skills_outside_listing"]))
    else:
        print("== SKILLS: listagem NÃO medida — nenhuma sessão lida trouxe a listagem inicial (isInitial=true) inteira e coerente; as parciais (deltas) NÃO viram tabela. "
              "Motivos (sessões): " + "; ".join(f"{w} ×{n}" for w, n in sorted(g["listing_why"].items())) + ". Sem listagem não há custo nem candidata de skill.")
        if T["skills_used_unlisted"]:
            print("  usos de skill medidos (sem custo): " + ", ".join(f"{x['name']}×{x['calls']}" for x in T["skills_used_unlisted"]))
    if T["skills_measurable"] and g["listing_why"]:
        print("  (a listagem vem da sessão mais recente que a trouxe medida; não medida em " + "; ".join(f"{w} ×{n}" for w, n in sorted(g["listing_why"].items())) + ")")
    print()
    if not T["complete"]:
        print(f"CANDIDATAS A CORTE: nenhuma declarada — leitura INCOMPLETA ({len(un)} transcrito(s) ilegível(is) no escopo, {len(unv)} de papel não verificável). "
              "'Zero uso' nas sessões lidas NÃO é 'zero uso': releia depois de resolver.")
        print("NADA FOI CORTADO. Este comando só mede.")
        return 2
    print(f"== CANDIDATAS A CORTE — zero uso no Mayor E nos subagentes dele, em TODAS as {g['sessions']} sessões lidas (+ {g['sub_files']} arquivos de subagente), leitura completa ==")
    print(f"alavanca (arquivo, na cidade): {MAYOR_SETTINGS}; mecânica citada de pool-roles.json/pool-preamble-build.py — NÃO testada no Mayor (este comando só mede)")
    def approx(xs):                      # soma de custos: tool sem custo lido (None) NÃO conta como zero — a soma vira limite inferior e diz quantas faltam
        n = sum(1 for x in xs if x["tokens"] is None)
        t = sum(x["tokens"] or 0 for x in xs)
        return f"≈ {t:,d} tokens" if not n else f"≥ {t:,d} tokens ({n} sem custo medido)"
    if T["tools_measurable"]:
        grp = defaultdict(list)
        solo = []
        for x in T["cand_tools"]:
            (grp[mcp_server(x["name"])] if x["kind"] == "adiada" and mcp_server(x["name"]) else solo).append(x)
        print(f"  tools carregadas/avulsas ({len(solo)}, {approx(solo)}):")
        for x in solo:
            print(f"    - {x['name']} [{x['kind']}, {tk(x['tokens'])}] -> {lever_tool(x)}")
        print(f"  tools MCP adiadas, por servidor ({sum(len(v) for v in grp.values())} tools em {len(grp)} servidores; custo = só a linha da listagem):")
        for srv, xs in sorted(grp.items(), key=lambda kv: -sum(x['tokens'] or 0 for x in kv[1])):
            print(f"    - mcp__{srv}: {len(xs)} tools, {approx(xs)} -> permissions.deny por tool (lista completa no --json) ou a regra de servidor \"mcp__{srv}\" (não testada)")
        if T["held_tools"]:
            print(f"  NÃO candidatas — zero uso no Mayor mas USADAS por subagente dele (o deny na config do Mayor chega a eles? não verificado) ({len(T['held_tools'])}): "
                  + ", ".join(f"{x['name']}×{x['sub_calls']}" for x in T["held_tools"]))
    else:
        print("  tools: schemas NÃO medidos — nenhum api-request-shape nem deferred_tools_delta foi lido nas sessões do escopo, então não há lista do que fica carregado: "
              "nenhuma candidata de tool declarada e nenhum total de tokens (isto NÃO é 'medi e não há nada para cortar').")
    if T["skills_measurable"] and not T["skills_trusted"]:
        un = T["skills_unattributed"]
        print(f"  skills: nenhuma candidata declarada — {sum(x['calls'] + x['sub_calls'] + x['invoked_sessions'] for x in un)} uso(s) sem skill atribuída "
              f"({', '.join(x['name'] + '×' + str(x['calls'] + x['sub_calls'] + x['invoked_sessions']) for x in un)}): candidatas de skill NÃO confiáveis — "
              "um nome usado que não casa com nenhuma skill da listagem (nem é comando nativo) pode ser uma delas por outro nome; sem ele resolvido, 'zero uso' não é medida.")
        if T["held_skills"]:
            print(f"  NÃO candidatas — zero uso no Mayor na janela, mas citadas em invoked_skills (usadas antes da janela?) ou usadas por subagente ({len(T['held_skills'])}): "
                  + ", ".join(f"{x['name']} (invoked em {x['invoked_sessions']} sessões, subag. ×{x['sub_calls']})" for x in T["held_skills"]))
    elif T["skills_measurable"]:
        print(f"  skills ({len(T['cand_skills'])}, ≈ {sum(x['tokens'] or 0 for x in T['cand_skills']):,d} tokens de listagem) -> skillOverrides[\"<skill>\"] = \"off\"; skill 'plugin:nome' também por enabledPlugins:")
        for x in T["cand_skills"]:
            print(f"    - {x['name']} [{tk(x['tokens'])}]")
        if T["held_skills"]:
            print(f"  NÃO candidatas — zero uso no Mayor na janela, mas citadas em invoked_skills (usadas antes da janela?) ou usadas por subagente ({len(T['held_skills'])}): "
                  + ", ".join(f"{x['name']} (invoked em {x['invoked_sessions']} sessões, subag. ×{x['sub_calls']})" for x in T["held_skills"]))
    else:
        print("  skills: nenhuma candidata declarada — a listagem de skills NÃO foi medida (ver acima).")
    print("NADA FOI CORTADO e nenhuma config foi tocada. O corte é do Mayor.")
    return 0 if T["tools_measurable"] else 2


def positive_float(v):
    # ilegível (não é número) ou zero/negativo/NaN/infinito → erro de uso (exit 2), nunca um ZeroDivisionError no meio do relatório nem contagem de tokens negativa
    try:
        x = float(v)
    except ValueError:
        raise argparse.ArgumentTypeError(f"{v!r} não é um número")
    if not (math.isfinite(x) and x > 0):
        raise argparse.ArgumentTypeError(f"{v!r}: precisa ser um número finito maior que zero")
    return x


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("first-turn"); p.add_argument("--since-hours", type=float, default=24); p.add_argument("--cutover"); p.add_argument("--roles", default=""); p.add_argument("--json", action="store_true")
    p = sub.add_parser("denied-attempts"); p.add_argument("--since-hours", type=float, default=48); p.add_argument("--cutover"); p.add_argument("--strict", action="store_true")
    p = sub.add_parser("gate-rate"); p.add_argument("--cutover", required=True); p.add_argument("--window-hours", type=float, default=48); p.add_argument("--history-windows", type=int, default=6)
    p = sub.add_parser("tool-usage"); p.add_argument("--roles", default="mayor"); p.add_argument("--until"); p.add_argument("--chars-per-token", type=positive_float, default=4.0); p.add_argument("--json", action="store_true")
    w = p.add_mutually_exclusive_group(); w.add_argument("--since-hours", type=float, default=24); w.add_argument("--since")
    a = ap.parse_args(argv)
    return {"first-turn": cmd_first_turn, "denied-attempts": cmd_denied, "gate-rate": cmd_gate_rate, "tool-usage": cmd_tool_usage}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
