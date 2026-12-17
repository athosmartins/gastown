#!/usr/bin/env python3
"""ctx-ab-report.py — ga-evyp9le.2: reader of the context-window A/B (ga-55vrxw, claude-ctxcap-ab.sh). READ-ONLY: it opens no bead, sends nothing, edits nothing and never touches .gc/context-ab.conf.

WHY IT EXISTS. The A/B has run since 05/10 with the arm chosen per LAUNCH (treat = `--autocompact <window>`, control = auto) and nobody versioned the reader. The first hand reading (17/12) was biased: it put a bead in an
arm only when ALL its builder sessions shared one, so every bead that needed a fix attempt (a second session, other draw) fell into "mixed" with ~20% approval, and the arms looked 74.6% x 73.1%. Done as
INTENT-TO-TREAT (below) the same data reads 73.0% x 63.9%. This script is that second reading, repeatable.

READS (all three must be readable; any one absent/unreadable -> exit 2, nothing is counted)
  .gc/logs/claude-lowprio.log       one `CTX-AB arm=<treat|control> template=<t> ... uuid=<claude session id> window=<w>` line per enrolled launch. uuid = ledger `sid`.
  .gc/token-ledger/sessions.jsonl   bead-token-meter ledger: per session, buckets[<bead>][<model|effort>] = cr/cw1/cw5/inp/out/msgs. Ctx per turn = cache_read / msgs.
  .gc/quality-gate.jsonl            gate verdicts; first attempt = the FIRST real verdict of a bead (dispatcher_complete, dry_run != 1, PASS|FAIL), same definition as gate-refusal-meter.py.

MEASURES
  per template x arm   sessions, turns, avg ctx per turn, session p50/p90 of avg ctx, weighted cost per turn. Sessions under 3 turns are out (launch noise).
  per arm, by BEAD     INTENT-TO-TREAT: a bead belongs to the arm of the EARLIEST enrolled builder session that touched it (that draw produced the first-attempt submission), whatever arm later sessions drew. ONLY IF that
                       session began BEFORE the bead's first verdict: when the first-attempt session was not enrolled or is not in the ledger, the earliest enrolled one is a later fix session and its draw is NOT the draw
                       that produced the 1st delivery, so the bead is left out and counted in LACUNAS (a session with no first_ts counts as unknowable too). Cost
                       per bead = every ledger session that touched the bead (any role; title-summary excluded), so fix attempts are paid for in the arm that caused them. NOT in the cost: the gate reviewer
                       (the ledger does not bucket it per bead), so the saving is a ceiling: each extra FAIL also costs one more review.
  guard                treat minus control in first-attempt approval, two-proportion z (pooled). `queda significativa` when z <= -1.96; `NÃO CONCLUSIVO` when either arm has n < 30.
WEIGHTS  price-weighted token units (input = 1): cache read 0.1, cache write 5m 1.25, cache write 1h 2.0, input 1.0, output 5.0.
THREE STATES everywhere: measured / "sem dado" (n < 5) / NÃO MEDIDO. In the ledger and the gate log a line that cannot be parsed is counted (`LACUNAS`), never dropped quietly; the lowprio log also carries other lines on purpose, so there only CTX-AB lines count, and a CTX-AB line that does not parse (format drift in claude-ctxcap-ab.sh) is counted too.
TIE-BREAK: two verdicts with the same ts keep the order they have in the file (sort by (ts, line number)), the same as gate-refusal-meter.py, so the two readers pick the same 1st verdict.
EXIT  0 report printed · 2 NÃO SEI: an input is absent, unreadable or has no usable row · 64 usage."""
import argparse
import datetime
import json
import math
import os
import re
import sys

MIN_N, CONCLUSIVE_N, MIN_TURNS = 5, 30, 3
W = {"cr": 0.1, "cw1": 2.0, "cw5": 1.25, "inp": 1.0, "out": 5.0}
DEFAULT_CITY = "/Users/athos/gt/.gascity-gastown-hq"
USAGE = "uso: ctx-ab-report.py [--since YYYY-MM-DD (padrão: 14 dias atrás)] [--city DIR] [--json]"
LOG_RE = re.compile(r"^(\S+) .*CTX-AB arm=(\w+) template=(\S+) .*?uuid=(\S+) window=(\S+)")
UNTIMED = "9999"  # a session with no usable first_ts sorts LAST: it can never be taken as the earliest draw by accident
GATE_TS = r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"  # what the gate writes, and the format gate-refusal-meter.py parses
LEDGER_TS = r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z"


def is_ts(s, shape):
    """True only for a str of that zero-padded shape AND a real date and time: timestamps are ordered as strings here, so anything else would sort wrong."""
    if not isinstance(s, str) or not re.fullmatch(shape, s):
        return False
    try:
        datetime.datetime.strptime(s[:19], "%Y-%m-%dT%H:%M:%S")
    except ValueError:
        return False
    return True


def read_lines(path):
    """-> (state, lines). state ok|absent|unreadable."""
    # vazio → ("ok", []) and the caller says NÃO SEI; falhou/ilegível → "absent" (ENOENT) / "unreadable" (any other error), never an empty list
    try:
        with open(path, "rb") as fh:
            return "ok", fh.read().decode("utf-8", errors="replace").splitlines()
    except FileNotFoundError:
        return "absent", []
    except OSError:
        return "unreadable", []


def read_arms(lines):
    """-> (uuid -> (arm, template), conflicts, seen, malformed). A uuid seen with a different arm OR template is dropped and counted: its draw is unknowable. A line that mentions CTX-AB but does not parse is `malformed`, counted."""
    # vazio → {} (caller: NÃO SEI, a log with no CTX-AB line is not "no launches"); linha sem CTX-AB → ignorada (o log tem outras linhas por desenho); linha com CTX-AB que não casa → malformed += 1, nunca ignorada em silêncio
    arms, conflict, seen, malformed = {}, set(), 0, 0
    for l in lines:
        m = LOG_RE.match(l)
        if not m or m.group(2) not in ("treat", "control"):
            if "CTX-AB" in l:
                malformed += 1
            continue
        seen += 1
        u, v = m.group(4), (m.group(2), m.group(3))
        if u in arms and arms[u] != v:
            conflict.add(u)
        arms[u] = v
    for u in conflict:
        del arms[u]
    return arms, len(conflict), seen, malformed


def read_ledger(lines):
    """-> (sessions, bad). A line that does not parse to a dict is `bad`, counted."""
    # vazio → ([], 0); linha ilegível → bad += 1 (nunca descartada em silêncio, nunca sessão vazia)
    out, bad = [], 0
    for l in lines:
        if not l.strip():
            continue
        try:
            d = json.loads(l)
        except ValueError:
            d = None
        if isinstance(d, dict):
            out.append(d)
        else:
            bad += 1
    return out, bad


def first_verdicts(lines):
    """bead -> (ts, result) of its FIRST real verdict. -> (dict, bad, unusable)."""
    # vazio → ({}, 0, 0); linha ilegível → bad; veredito sem bead ou sem ts válido → unusable (contado, nunca "uma bead anônima" nem "o 1º veredito")
    first, bad, unusable = {}, 0, 0
    rows = []
    for l in lines:
        if not l.strip():
            continue
        try:
            d = json.loads(l)
        except ValueError:
            d = None
        if not isinstance(d, dict):
            bad += 1
            continue
        if d.get("event") != "dispatcher_complete" or str(d.get("dry_run")) == "1" or d.get("result") not in ("PASS", "FAIL"):
            continue
        if not isinstance(d.get("bead"), str) or not d["bead"].strip() or not is_ts(d.get("ts"), GATE_TS):
            unusable += 1
            continue
        rows.append((d["ts"], len(rows), d["bead"], d["result"]))
    rows.sort(key=lambda x: (x[0], x[1]))  # equal ts → file order, as in gate-refusal-meter.py
    for ts, _, b, r in rows:
        first.setdefault(b, (ts, r))
    return first, bad, unusable


def cost(v):
    return sum(W[k] * (v.get(k) or 0) for k in W)


def pct(x):
    return round(100.0 * x, 1)


def quantile(sorted_xs, q):
    return sorted_xs[min(len(sorted_xs) - 1, int(len(sorted_xs) * q))]


def measure(arms, ledger, first, since):
    """-> (ctx, by_arm, untimed, late). `late` = beads of the window whose earliest enrolled session began AFTER their first verdict (or has no hour): the draw behind the 1st delivery is unknown, so they join no arm."""
    sess = {}  # (template, arm) -> list of (turns, cr, cost)
    earliest = {}  # bead -> (first_ts, arm)
    bead_cost = {}  # bead -> weighted cost over EVERY role
    untimed = 0
    for r in ledger:
        role = r.get("role")
        a = arms.get(r.get("sid"))
        buckets = r.get("buckets") if isinstance(r.get("buckets"), dict) else {}
        # vazio/ausente → None (sem hora); ilegível (não é um horário) → None também: se inscrita, conta em `untimed`; nunca passa na frente de uma sessão com hora
        ft = r.get("first_ts") if is_ts(r.get("first_ts"), LEDGER_TS) else None
        if a and ft is None:
            untimed += 1
        turns = cr = c = 0
        for bk, b in buckets.items():
            if not isinstance(b, dict):
                continue
            for v in b.values():
                if not isinstance(v, dict):
                    continue
                turns += v.get("msgs") or 0
                cr += v.get("cr") or 0
                c += cost(v)
                if role != "title-summary":  # "_pre" (work before a claim) piles up here too, but is never a bead: `earliest` below never holds it, so it is never looked up
                    bead_cost[bk] = bead_cost.get(bk, 0.0) + cost(v)
            if a and bk != "_pre":
                t = ft or UNTIMED
                if bk not in earliest or t < earliest[bk][0]:
                    earliest[bk] = (t, a[0])
        if a and turns >= MIN_TURNS and ft is not None and ft >= since:  # no first_ts → its date is unknown, so it is not in the window figures (it is counted in `untimed`)
            sess.setdefault((a[1], a[0]), []).append((turns, cr, c))
    ctx = {}
    for (tpl, arm), L in sorted(sess.items()):
        n, turns = len(L), sum(x[0] for x in L)
        cr = sum(x[1] for x in L)
        per = sorted(x[1] / x[0] for x in L)
        ctx["%s|%s" % (tpl, arm)] = {"sessions": n, "turns": turns, "avg_ctx_per_turn": round(cr / turns), "p50": round(quantile(per, .5)), "p90": round(quantile(per, .9)),
                                     "cost_per_turn": round(sum(x[2] for x in L) / turns), "state": "n<5" if n < MIN_N else "ok"}
    arm_rows, late = {}, 0
    for b, (ts, res) in first.items():
        # bead sem sessão inscrita no ledger → fora (nem treat nem control: "não sei" não vira braço); sem custo lido → fora
        if ts < since or b not in earliest or b not in bead_cost:
            continue
        # a sessão inscrita mais antiga começou DEPOIS do 1º veredito (ou não tem hora: UNTIMED > qualquer ts) → o sorteio da 1ª entrega é desconhecido, não é o desta sessão de correção → fora, contada
        if earliest[b][0] > ts:
            late += 1
            continue
        x = arm_rows.setdefault(earliest[b][1], {"n": 0, "approved": 0, "cost": 0.0})
        x["n"] += 1
        x["approved"] += res == "PASS"
        x["cost"] += bead_cost[b]
    by_arm = {}
    for arm, x in sorted(arm_rows.items()):
        n, ok = x["n"], x["approved"]
        p = ok / n
        by_arm[arm] = {"beads": n, "approved": ok, "pct": pct(p), "ci95": pct(1.96 * math.sqrt(p * (1 - p) / n)), "cost_per_bead": round(x["cost"] / n),
                       "cost_per_approved": round(x["cost"] / ok) if ok else None, "state": "n<5" if n < MIN_N else "ok"}
    return ctx, by_arm, untimed, late


def guard(by_arm):
    t, c = by_arm.get("treat"), by_arm.get("control")
    if not t or not c or t["beads"] < MIN_N or c["beads"] < MIN_N:
        return {"state": "sem dado", "why": "um braço tem menos de %d beads" % MIN_N}
    p1, p2, n1, n2 = t["approved"] / t["beads"], c["approved"] / c["beads"], t["beads"], c["beads"]
    pool = (t["approved"] + c["approved"]) / (n1 + n2)
    se = math.sqrt(pool * (1 - pool) * (1 / n1 + 1 / n2))
    z = 0.0 if se == 0 else (p1 - p2) / se
    if min(n1, n2) < CONCLUSIVE_N:
        verdict = "NÃO CONCLUSIVO (n<%d)" % CONCLUSIVE_N
    else:
        verdict = "queda significativa" if z <= -1.96 else "sem queda significativa"
    return {"state": "ok", "delta_pp": pct(p1 - p2), "z": round(z, 2), "verdict": verdict,
            "cost_per_bead_delta_pct": round(100.0 * (t["cost_per_bead"] / c["cost_per_bead"] - 1), 1) if c["cost_per_bead"] else None,
            "cost_per_approved_delta_pct": round(100.0 * (t["cost_per_approved"] / c["cost_per_approved"] - 1), 1) if t["cost_per_approved"] and c["cost_per_approved"] else None}


def render(rep):
    L = ["ctx-ab-report  desde %s  (leitura: %d lançamentos inscritos, %d conflito(s), %d sessão(ões) inscrita(s) sem hora, fora das médias de contexto)" % (rep["since"], rep["launches"], rep["conflicts"], rep["untimed"])]
    L.append("")
    L.append("POR PAPEL x BRAÇO (contexto relido por turno; custo em unidades de preço, entrada = 1)")
    for k, v in rep["context"].items():
        L.append("  %-22s sess=%-5d turnos=%-7d ctx/turno=%4dk  p50=%4dk p90=%4dk  custo/turno=%5.1fk%s" % (k, v["sessions"], v["turns"], v["avg_ctx_per_turn"] / 1000, v["p50"] / 1000, v["p90"] / 1000, v["cost_per_turn"] / 1000, "  [n<5]" if v["state"] != "ok" else ""))
    if not rep["context"]:
        L.append("  sem dado")
    L.append("")
    L.append("POR BEAD, INTENT-TO-TREAT (braço = o da sessão mais antiga da bead; custo = todas as sessões da bead, sem o revisor do gate)")
    for k, v in rep["beads"].items():
        L.append("  %-8s beads=%-5d 1ª tentativa=%5.1f%% (±%.1f)  custo/bead=%.2fM  custo/aprovada-na-1ª=%s%s" % (k, v["beads"], v["pct"], v["ci95"], v["cost_per_bead"] / 1e6, "%.2fM" % (v["cost_per_approved"] / 1e6) if v["cost_per_approved"] else "sem dado", "  [n<5]" if v["state"] != "ok" else ""))
    if not rep["beads"]:
        L.append("  sem dado")
    g = rep["guard"]
    L.append("")
    if g["state"] != "ok":
        L.append("GUARDA  sem dado (%s)" % g["why"])
    else:
        bead_d, ok_d = ("%+.1f%%" % x if x is not None else "sem dado" for x in (g["cost_per_bead_delta_pct"], g["cost_per_approved_delta_pct"]))  # None = no percentage (nothing to divide by)
        L.append("GUARDA  1ª tentativa treat − control = %+.1f pp (z=%+.2f) → %s;  custo/bead %s, custo/aprovada-na-1ª %s  (o teto de economia: revisor do gate fora da conta)" % (
            g["delta_pp"], g["z"], g["verdict"], bead_d, ok_d))
    if rep["gaps"]:
        L.append("")
        L.append("LACUNAS  " + "; ".join(rep["gaps"]))
    return "\n".join(L)


def main(argv=None):
    ap = argparse.ArgumentParser(add_help=False)
    ap.add_argument("--since")
    ap.add_argument("--city", default=os.environ.get("GC_CITY_PATH") or os.environ.get("GC_CITY") or DEFAULT_CITY)
    ap.add_argument("--json", action="store_true")
    try:
        a = ap.parse_args(argv)
    except SystemExit:
        print(USAGE, file=sys.stderr)
        return 64
    since = a.since or (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=14)).strftime("%Y-%m-%d")
    if not re.fullmatch(r"\d{4}-\d\d-\d\d", since):
        print(USAGE, file=sys.stderr)
        return 64
    paths = {"log": a.city + "/.gc/logs/claude-lowprio.log", "ledger": a.city + "/.gc/token-ledger/sessions.jsonl", "gate": a.city + "/.gc/quality-gate.jsonl"}
    raw = {}
    for k, p in paths.items():
        st, ls = read_lines(p)
        if st != "ok":
            print("NÃO SEI: %s %s (%s) — nada foi contado" % (k, "ausente" if st == "absent" else "ilegível", p), file=sys.stderr)
            return 2
        raw[k] = ls
    arms, conflicts, launches, malformed = read_arms(raw["log"])
    ledger, bad_l = read_ledger(raw["ledger"])
    first, bad_g, unusable = first_verdicts(raw["gate"])
    if not arms or not ledger or not first:
        print("NÃO SEI: entrada sem linha utilizável (lançamentos=%d, sessões=%d, vereditos=%d) — nada foi contado" % (len(arms), len(ledger), len(first)), file=sys.stderr)
        return 2
    ctx, by_arm, untimed, late = measure(arms, ledger, first, since)
    gaps = []
    if bad_l:
        gaps.append("%d linha(s) ilegível(is) no ledger" % bad_l)
    if bad_g:
        gaps.append("%d linha(s) ilegível(is) no log do gate" % bad_g)
    if unusable:
        gaps.append("%d veredito(s) sem bead/hora" % unusable)
    if malformed:
        gaps.append("%d linha(s) CTX-AB ilegível(is) no log de lançamentos" % malformed)
    if conflicts:
        gaps.append("%d uuid(s) com braço ou template em conflito, fora da conta" % conflicts)
    if late:
        gaps.append("%d bead(s) sem sessão inscrita antes do 1º veredito, fora dos braços" % late)
    rep = {"since": since, "launches": launches, "conflicts": conflicts, "malformed": malformed, "untimed": untimed, "late": late, "context": ctx, "beads": by_arm, "guard": guard(by_arm), "gaps": gaps}
    print(json.dumps(rep, ensure_ascii=False, indent=1) if a.json else render(rep))
    return 0


if __name__ == "__main__":
    sys.exit(main())
