#!/usr/bin/env python3
"""pool-preamble-measure-ga-n63u2k2.repro.selftest.py — reproduz os 4 RAROS que o gate deixou ao aprovar a ga-nx5cqvk.7.1 (bead ga-n63u2k2).
TRAVADO pelo repro-lock; mais casos vão em pool-preamble-measure.selftest.sh, nunca aqui.

Os 4 defeitos são de `tool-usage` (pool-preamble-measure.py) e têm a mesma raiz: «não consegui ler» vira um número que parece medida. O achado do revisor cita UM
gatilho de cada; o teste varre a CLASSE (todo jeito de o mesmo campo vir torto), porque consertar só o exemplo citado deixa o irmão de pé.

  F1  scan_usage joga fora todo registro isSidechain do arquivo do Mayor sem contá-lo como uso do Mayor NEM do subagente. Tool/skill usada só por um subagente INLINE
      (turnos de subagente no próprio transcrito, em vez de <sessão>/subagents/) sai como «zero uso no Mayor E nos subagentes» e vira CANDIDATA A CORTE.
      Contrato: esse uso conta como uso de SUBAGENTE (sub_calls; a tool/skill fica em held_*, nunca em cand_*) e NÃO como uso do Mayor (calls continua 0); vale a janela
      [--since, --until) (--since inclusive, --until exclusivo), e o registro sem data conta e é dito em undated_events.
  F2  scan_usage pula, sem contar, a entrada de tool do api-request-shape que não é objeto ou não tem nome legível, e o registro de shape inteiro que não se lê: o total
      das carregadas fica menor que o real e `tokens_tools_loaded_is_lower_bound` continua false. Entrada de nome não-hasheável (lista/objeto) estoura TypeError; nome
      que não é texto (número) estoura TypeError depois, na ordenação. Contrato: nada estoura; o total das tools LEGÍVEIS segue certo; a flag vira true e o texto diz LIMITE
      INFERIOR. `tools: []` (requisição sem tools) é legítimo e NÃO acende a flag.
  F3  deferred_tools_delta com item não-hasheável em addedNames/removedNames estoura TypeError (a execução inteira morre com traceback, em vez de marcar o transcrito ILEGÍVEL);
      item que não é texto, ou lista que veio como texto, é lido como lixo (addedNames="Lazy" vira as «tools» L, a, z, y; addedLines="xy" vira o custo 2 de cada tool).
      Contrato: nome ilegível = transcrito ILEGÍVEL (rc 2, motivo que cita deferred_tools_delta, nenhuma candidata); addedLines que não é lista = custo «não medi» (None).
  F4  scan_subagents lista a pasta com glob.glob, que engole OSError: pasta que existe e não lista (PermissionError, ou que nem é pasta) lê como «0 arquivos de subagente»,
      isto é, zero uso. Contrato: transcrito ILEGÍVEL (rc 2, motivo que cita subagent); pasta AUSENTE ou vazia segue valendo 0 arquivos.

Caixa-preta: roda o script em subprocesso, com `python3 -I`, numa árvore de transcritos descartável (PPM_PROJECTS). PPM_UNDER_TEST=<cópia do script> roda um mutante.
Os controles (que já passam no código de hoje e têm de continuar passando) estão marcados «controle»: sem eles um conserto que ligasse tudo passaria.
Uso: python3 pool-preamble-measure-ga-n63u2k2.repro.selftest.py   (rc 0 = verde, 1 = o bug está de pé, 2 = o teste não conseguiu montar o cenário)
"""
import datetime as dt
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("PPM_UNDER_TEST") or HERE / "pool-preamble-measure.py")
SINCE, UNTIL = "2026-12-07T00:00:00Z", "2026-12-10T00:00:00Z"
MTIME = dt.datetime(2026, 12, 8, 12, 0, tzinfo=dt.timezone.utc).timestamp()   # dentro da janela, qualquer que seja o relógio da máquina (transcrito com mtime antes de --since nem é aberto)
M = "-Users-athos-gt--gascity-gastown-hq--gc-agents-mayor"                  # o diretório do Mayor: papel pelo diretório e pelo beacon
TRACEBACK = "Traceback (most recent call last)"

RUNS = 0
CASES = 0
FAILED = []
SKIPPED = []


def fatal(msg):
    print("FATAL: " + msg)
    sys.exit(2)


# ---- fixtures: registros mínimos no formato do transcrito do Claude Code (só os campos que o código sob teste lê) ----
def U(ts, text, **kw):
    return dict({"type": "user", "timestamp": ts, "message": {"content": text}}, **kw)


def A(ts, blocks, mid, **kw):
    return dict({"type": "assistant", "timestamp": ts, "message": {"id": mid, "content": blocks}}, **kw)


def TU(i, name, inp=None):
    return {"type": "tool_use", "id": i, "name": name, "input": inp or {}}


def T(name, desc):
    return {"name": name, "description": desc, "input_schema": {"type": "object"}}


def SHAPE(ts, *tools):
    return {"type": "api-request-shape", "timestamp": ts, "shape": {"tools": list(tools)}}


def LISTING(ts, entries):
    return {"type": "attachment", "timestamp": ts, "attachment": {"type": "skill_listing", "isInitial": True, "skillCount": len(entries),
                                                                  "names": [n for n, _ in entries], "content": "".join(l + "\n" for _, l in entries)}}


def DELTA(ts, **a):
    return {"type": "attachment", "timestamp": ts, "attachment": dict({"type": "deferred_tools_delta"}, **a)}


def side(ts, tool="Grep", i="sc1", inp=None):
    """registro de SUBAGENTE inline (isSidechain) no arquivo do Mayor. ts=None = sem timestamp."""
    r = A(ts, [TU(i, tool, inp)], "msg-" + i, isSidechain=True)
    if ts is None:
        del r["timestamp"]
    return r


def tok(tool):
    """o estimador da ferramenta: ceil(caracteres do JSON compacto / 4)."""
    return -(-len(json.dumps(tool, ensure_ascii=False, separators=(",", ":"))) // 4)


BASH, GREP, SKILL = T("Bash", "b" * 40), T("Grep", "g" * 20), T("Skill", "s" * 30)
TOK_ALL = tok(BASH) + tok(GREP) + tok(SKILL)                  # o total CERTO das 3 tools carregadas
IDLE, BUSY = ("idle", "- idle: ninguém usa"), ("busy", "- busy: em uso")
T0 = "2026-12-08T10:00:0"                                        # prefixo dos registros de contexto: …:00:01 shape, …:00:02 listagem, …:00:03 (e :04) o registro do caso


def mayor(*extra, shape=None):
    """o transcrito do Mayor: beacon, schemas das 3 tools (ou o `shape` dado no lugar), listagem de 2 skills, Bash e a Skill `busy` USADAS. Sem nada a mais, as ÚNICAS
    candidatas a corte são a tool Grep e a skill `idle` (zero uso em lugar nenhum) — o que o baseline confere, para que «não é candidata» nos casos abaixo signifique algo."""
    return [U("2026-12-08T10:00:00Z", "[gascity] gastown.mayor • 2026-12-08T10:00:00Z\n\n# ctx"),
            shape or SHAPE(T0 + "1Z", BASH, GREP, SKILL), LISTING(T0 + "2Z", [IDLE, BUSY]),
            A("2026-12-08T10:01:00Z", [TU("b1", "Bash")], "m1"), A("2026-12-08T10:02:00Z", [TU("k1", "Skill", {"skill": "busy"})], "m2")] + list(extra)


def put(root, rows, name="s1.jsonl"):
    d = Path(root) / M
    d.mkdir(parents=True, exist_ok=True)
    f = d / name
    f.write_text("".join((r if isinstance(r, str) else json.dumps(r)) + "\n" for r in rows), encoding="utf-8")
    os.utime(f, (MTIME, MTIME))
    return f


def invoke(root, args=("--json",)):
    global RUNS
    RUNS += 1
    env = {k: v for k, v in os.environ.items() if not k.startswith("PPM_")}   # PPM_GATE_LOG etc. do ambiente não podem desviar o caso
    env["PPM_PROJECTS"] = str(root)
    p = subprocess.run([sys.executable, "-I", "-X", "utf8", str(TOOL), "tool-usage", "--since", SINCE, "--until", UNTIL, "--chars-per-token", "4", *args],
                       env=env, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=120)
    return p.returncode, p.stdout, p.stderr


def go(rows, args=("--json",)):
    """árvore descartável com `rows` como o s1 do Mayor -> (rc, stdout, stderr)."""
    with tempfile.TemporaryDirectory(prefix="ppm-n63u2k2.") as root:
        put(root, rows)
        return invoke(root, args)


def parse(out):
    # vazio (o comando não imprimiu nada: estourou) → None; ilegível (não é um objeto JSON) → None: quem recebe None reprova o caso dizendo isso, nunca o lê como «sem achado»
    try:
        d = json.loads(out)
    except ValueError:
        return None
    return d if isinstance(d, dict) else None


def last_line(txt):
    lines = [ln for ln in txt.strip().splitlines() if ln.strip()]
    return lines[-1] if lines else ""


def names(xs):
    return [x["name"] for x in xs]


def report(label, why):
    global CASES
    CASES += 1
    if why:
        FAILED.append(label)
        print("  FAIL %s: %s" % (label, "; ".join(why)))


def check(label, res, want_rc, extra):
    """traceback e rc primeiro; depois `extra(d)` -> motivos. Um campo que o JSON não traz reprova o caso com o nome do campo (nunca derruba os outros casos)."""
    rc, out, err = res
    why = []
    if TRACEBACK in err:
        why.append("estourou com traceback (%s): o esperado é resultado dito, nunca pilha de Python" % last_line(err))
    d = parse(out)
    if d is None:
        why.append("não imprimiu um JSON legível (rc=%d)" % rc)
        return report(label, why)
    if rc != want_rc:
        why.append("rc=%d, esperado %d" % (rc, want_rc))
    try:
        why += extra(d)
    except (KeyError, TypeError, IndexError) as e:
        why.append("o JSON não traz o que o caso lê (%s: %s)" % (type(e).__name__, e))
    report(label, why)


# ---- baseline ----
def control_baseline():
    """controle positivo: sem nada a mais, Grep e idle são as únicas candidatas, o total é o das 3 tools e a flag de limite inferior está DESLIGADA. Sem isto, uma árvore
    descartável quebrada faria toda falha abaixo parecer o bug (e todo «não é candidata» valer no vácuo)."""
    rc, out, err = go(mayor())
    d = parse(out)
    if d is None or rc != 0:
        fatal("controle positivo: a árvore sem defeito devia sair rc 0 com JSON (rc=%d): %s" % (rc, (err or out)[-400:]))
    got = (d["complete"], d["sessions_read"], names(d["cand_tools"]), names(d["cand_skills"]), names(d["held_tools"]), names(d["held_skills"]),
           d["tokens_tools_loaded"], d["tokens_tools_loaded_is_lower_bound"], d["unreadable_in_scope"], d["undated_events"])
    want = (True, 1, ["Grep"], ["idle"], [], [], TOK_ALL, False, [], 0)
    if got != want:
        fatal("controle positivo: a árvore sem defeito devia dar %r e deu %r — o cenário está errado e nenhuma falha abaixo vale" % (want, got))


# ---- F1: uso por subagente INLINE (isSidechain no arquivo do Mayor) ----
def case_f1(label, extra_rows, held, undated=0):
    def extra(d):
        by = {x["name"]: x for x in d["tools"]}
        why = []
        if held:
            if "Grep" in names(d["cand_tools"]):
                why.append("Grep virou CANDIDATA A CORTE: o uso dela por subagente inline lê como «zero uso no Mayor E nos subagentes»")
            if names(d["held_tools"]) != ["Grep"] or by["Grep"]["sub_calls"] != 1:
                why.append("Grep devia ficar em held_tools com sub_calls=1; veio held=%r sub_calls=%r" % (names(d["held_tools"]), by["Grep"]["sub_calls"]))
        else:
            if names(d["cand_tools"]) != ["Grep"] or d["held_tools"] or by["Grep"]["sub_calls"] != 0:
                why.append("uso fora da janela não conta: Grep devia seguir candidata (sem held, sub_calls=0); veio cand=%r held=%r sub_calls=%r"
                           % (names(d["cand_tools"]), names(d["held_tools"]), by["Grep"]["sub_calls"]))
        if by["Grep"]["calls"] != 0 or by["Grep"]["sessions"] != 0:
            why.append("o uso do subagente foi contado como uso do MAYOR (calls=%r sessions=%r)" % (by["Grep"]["calls"], by["Grep"]["sessions"]))
        if d["undated_events"] != undated:
            why.append("undated_events=%r, esperado %r" % (d["undated_events"], undated))
        return why
    check(label, go(mayor(*extra_rows)), 0, extra)


def case_f1_skill():
    def extra(d):
        sk = {x["name"]: x for x in d["skills"]}
        why = []
        if "idle" in names(d["cand_skills"]):
            why.append("a skill `idle` virou CANDIDATA A CORTE: o uso dela (tool Skill) por subagente inline lê como zero uso")
        if names(d["held_skills"]) != ["idle"] or sk["idle"]["sub_calls"] != 1:
            why.append("`idle` devia ficar em held_skills com sub_calls=1; veio held=%r sub_calls=%r" % (names(d["held_skills"]), sk["idle"]["sub_calls"]))
        if sk["idle"]["calls"] != 0:
            why.append("o uso do subagente foi contado como uso do MAYOR (calls=%r)" % sk["idle"]["calls"])
        if names(d["cand_tools"]) != ["Grep"]:
            why.append("o uso da skill por subagente mexeu nas candidatas de tool: %r" % names(d["cand_tools"]))
        return why
    check("F1 | tool Skill de subagente inline credita a skill: held, não candidata", go(mayor(side("2026-12-08T10:03:00Z", "Skill", "sc2", {"skill": "idle"}))), 0, extra)


# ---- F2: entrada/registro do api-request-shape ilegível ----
BAD_ENTRIES = [("texto", "lixo"), ("número", 5), ("null", None), ("lista", ["Grep"]), ("objeto sem name", {"description": "sem nome"}),
               ("name vazio", {"name": "", "description": "x"}), ("name número", {"name": 5, "description": "x"}),
               ("name lista (não hasheável)", {"name": ["x"], "description": "x"}), ("name objeto (não hasheável)", {"name": {"a": 1}})]
BAD_RECORDS = [("shape texto", {"shape": "lixo"}), ("shape lista", {"shape": []}), ("shape null", {"shape": None}), ("sem shape", {}),
               ("tools número", {"shape": {"tools": 5}}), ("tools texto", {"shape": {"tools": "abc"}}), ("tools objeto", {"shape": {"tools": {"Bash": 1}}})]


def case_f2(label, rows, want_flag):
    def extra(d):
        why = []
        if d["tokens_tools_loaded_is_lower_bound"] is not want_flag:
            why.append("tokens_tools_loaded_is_lower_bound=%r, esperado %r%s" % (d["tokens_tools_loaded_is_lower_bound"], want_flag,
                                                                                 " (uma entrada ilegível ficou de fora e o total se diz exato)" if want_flag else ""))
        if d["tokens_tools_loaded"] != TOK_ALL:
            why.append("tokens_tools_loaded=%r, esperado %r (as tools LEGÍVEIS têm de seguir contadas)" % (d["tokens_tools_loaded"], TOK_ALL))
        return why
    check(label, go(rows), 0, extra)


def case_f2_text():
    rc, out, err = go(mayor(SHAPE(T0 + "3Z", BASH, GREP, SKILL, {"description": "sem nome"})), args=())
    why = []
    if TRACEBACK in err:
        why.append("estourou com traceback (%s)" % last_line(err))
    # vazio (a linha do total não saiu) → reprova dizendo isso; ilegível (saída que não é o relatório de texto) → o mesmo
    m = re.search(r"total das carregadas ([^\n]*)", out)
    if not m:
        why.append("o texto não traz a linha «total das carregadas» (rc=%d)" % rc)
    elif "LIMITE INFERIOR" not in m.group(1):
        why.append("o texto afirma o total como exato com uma entrada de schema ilegível: «total das carregadas %s»" % m.group(1)[:80])
    report("F2 | texto: o total com entrada ilegível diz LIMITE INFERIOR", why)


# ---- F3: deferred_tools_delta torto ----
BAD_DELTAS = [("addedNames: item lista", dict(addedNames=[["x"]], addedLines=["x"])), ("addedNames: item objeto", dict(addedNames=[{"n": 1}], addedLines=["x"])),
              ("addedNames: item número", dict(addedNames=[5], addedLines=["x"])), ("addedNames: item null", dict(addedNames=[None], addedLines=["x"])),
              ("addedNames: item texto vazio", dict(addedNames=[""], addedLines=["x"])), ("addedNames: texto em vez de lista", dict(addedNames="Lazy", addedLines=["Lazy"])),
              ("addedNames: número em vez de lista", dict(addedNames=5)), ("removedNames: item lista", dict(removedNames=[["x"]])),
              ("removedNames: item objeto", dict(removedNames=[{"a": 1}])), ("removedNames: item número", dict(removedNames=[5])),
              ("removedNames: texto em vez de lista", dict(removedNames="Gone"))]


def case_f3(label, fields):
    def extra(d):
        un = d["unreadable_in_scope"]
        why = []
        if d["complete"]:
            why.append("leitura marcada COMPLETA com um deferred_tools_delta ilegível")
        if len(un) != 1 or not re.search(r"deferred_tools_delta", str(un[0][1])):
            why.append("o transcrito devia ser o único ILEGÍVEL no escopo, com motivo que cita deferred_tools_delta; veio %r" % (un,))
        if d["cand_tools"] or d["cand_skills"]:
            why.append("candidatas declaradas apesar da leitura incompleta: %r %r" % (names(d["cand_tools"]), names(d["cand_skills"])))
        return why
    check("F3 | delta torto | %s" % label, go(mayor(DELTA(T0 + "3Z", **fields))), 2, extra)


def case_f3_lines():
    def extra(d):
        by = {x["name"]: x for x in d["tools"]}
        got = [(by[n]["kind"], by[n]["chars"], by[n]["tokens"]) for n in ("mcp__srv__a", "mcp__srv__b")]
        return [] if got == [("adiada", None, None)] * 2 else ["addedLines que não é lista devia deixar o custo «não medi» (kind, chars, tokens = adiada, None, None) em cada tool; deu %r" % (got,)]
    check("F3 | delta: addedLines texto em vez de lista = custo não medido", go(mayor(DELTA(T0 + "3Z", addedNames=["mcp__srv__a", "mcp__srv__b"], addedLines="xy"))), 0, extra)


def case_f3_valid():
    def extra(d):
        by = {x["name"]: x for x in d["tools"]}
        got = (by["mcp__srv__a"]["kind"], by["mcp__srv__a"]["chars"], "Gone" in by)
        return [] if got == ("adiada", 12, False) else ["o delta VÁLIDO devia dar mcp__srv__a adiada com 12 caracteres e Gone fora; deu %r" % (got,)]
    rows = mayor(DELTA(T0 + "3Z", addedNames=["Gone", "mcp__srv__a"], addedLines=["Gone", "mcp__srv__a"]), DELTA(T0 + "4Z", removedNames=["Gone"]))
    check("F3 | controle: delta VÁLIDO (add + remove) segue lido", go(rows), 0, extra)


def case_f3_after_until():
    check("F3 | controle: delta torto DEPOIS de --until está fora do escopo (não derruba)", go(mayor(DELTA("2026-12-10T00:00:01Z", addedNames=[["x"]]))), 0,
          lambda d: [] if d["complete"] and d["unreadable_in_scope"] == [] else ["delta depois de --until tornou o transcrito ILEGÍVEL: %r" % (d["unreadable_in_scope"],)])


# ---- F4: pasta de subagentes que existe e não lista ----
def case_f4(label, make, expect_ilegivel, skip_if_listable=False):
    with tempfile.TemporaryDirectory(prefix="ppm-n63u2k2.") as root:
        put(root, mayor())
        sa = Path(root) / M / "s1" / "subagents"
        undo = make(sa)
        try:
            if skip_if_listable:
                # vazio (a pasta lista: usuário root, ou FS que ignora modo) → o caso é PULADO e dito, nunca contado como verde; falhou (PermissionError) → é o estado do caso: segue
                try:
                    os.listdir(sa)
                except PermissionError:
                    pass
                else:
                    SKIPPED.append(label)
                    print("  SKIP %s: a pasta com modo 000 ainda lista neste ambiente (root?)" % label)
                    return
            res = invoke(root)
        finally:
            if undo:
                undo()                                   # devolve a permissão ANTES de a pasta descartável ser apagada
    def extra(d):
        un = d["unreadable_in_scope"]
        why = []
        if expect_ilegivel:
            if d["complete"] or len(un) != 1 or not re.search(r"subagent", str(un[0][1]), re.I):
                why.append("a pasta de subagentes não lista: o transcrito devia ser o único ILEGÍVEL (motivo que cita subagent) e a leitura incompleta; veio complete=%r e ILEGÍVEIS=%r"
                           % (d["complete"], un))
            if d["cand_tools"] or d["cand_skills"]:
                why.append("candidatas declaradas apesar da leitura incompleta: %r %r" % (names(d["cand_tools"]), names(d["cand_skills"])))
        else:
            if not d["complete"] or un or d["subagent_files_read"] != 0:
                why.append("pasta vazia = 0 arquivos legítimos: devia seguir completa; veio complete=%r ILEGÍVEIS=%r arquivos=%r" % (d["complete"], un, d["subagent_files_read"]))
        return why
    check(label, res, 2 if expect_ilegivel else 0, extra)


def make_unlistable(sa):
    sa.mkdir(parents=True)
    (sa / "agent-x.jsonl").write_text(json.dumps(U("2026-12-08T10:02:00Z", "tarefa", isSidechain=True)) + "\n", encoding="utf-8")
    os.chmod(sa, 0)
    return lambda: os.chmod(sa, 0o700)


def make_regular_file(sa):
    sa.parent.mkdir(parents=True)
    sa.write_text("isto não é uma pasta\n", encoding="utf-8")


def make_empty_dir(sa):
    sa.mkdir(parents=True)


def main():
    if not TOOL.is_file():
        fatal("o script sob teste não existe: %s" % TOOL)
    control_baseline()
    # F1 — o uso de subagente inline é de SUBAGENTE
    case_f1("F1 | tool de subagente inline (dentro da janela) = held, não candidata", [side("2026-12-08T10:03:00Z")], held=True)
    case_f1("F1 | tool de subagente inline EXATAMENTE em --since conta (>=)", [side(SINCE)], held=True)
    case_f1("F1 | tool de subagente inline SEM timestamp conta e é dita em undated_events", [side(None)], held=True, undated=1)
    case_f1("F1 | controle: subagente inline ANTES da janela não conta (Grep segue candidata)", [side("2026-12-06T23:00:00Z")], held=False)
    case_f1("F1 | controle: subagente inline EXATAMENTE em --until fica fora (exclusivo)", [side(UNTIL)], held=False)
    case_f1_skill()
    # F2 — shape ilegível não pode deixar o total parecer exato
    for label, bad in BAD_ENTRIES:
        case_f2("F2 | entrada de tool ilegível | %s" % label, mayor(shape=SHAPE(T0 + "1Z", BASH, GREP, SKILL, bad)), True)
    for label, rec in BAD_RECORDS:
        case_f2("F2 | registro de shape ilegível | %s" % label, mayor(dict({"type": "api-request-shape", "timestamp": T0 + "3Z"}, **rec)), True)
    case_f2("F2 | controle: registro de shape com `tools: []` (requisição sem tools) é legítimo, não acende a flag", mayor(SHAPE(T0 + "3Z")), False)
    case_f2_text()
    # F3 — delta torto = transcrito ILEGÍVEL, nunca traceback nem lixo
    for label, fields in BAD_DELTAS:
        case_f3(label, fields)
    case_f3_lines()
    case_f3_valid()
    case_f3_after_until()
    # F4 — pasta de subagentes que não lista = ILEGÍVEL; ausente ou vazia = 0 arquivos
    case_f4("F4 | subagents/ com modo 000 (PermissionError) = ILEGÍVEL", make_unlistable, True, skip_if_listable=True)
    case_f4("F4 | subagents é um arquivo, não uma pasta = ILEGÍVEL", make_regular_file, True)
    case_f4("F4 | controle: subagents/ existe e está vazia = 0 arquivos, leitura completa", make_empty_dir, False)
    if FAILED:
        print("FALHOU: %d de %d caso(s) (%d execuções do script%s)" % (len(FAILED), CASES, RUNS, ", %d pulado(s)" % len(SKIPPED) if SKIPPED else ""))
        return 1
    print("OK: %d casos, %d execuções do script, nenhum traceback%s" % (CASES, RUNS, ", %d pulado(s): %s" % (len(SKIPPED), "; ".join(SKIPPED)) if SKIPPED else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
