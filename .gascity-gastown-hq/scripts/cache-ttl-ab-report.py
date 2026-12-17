#!/usr/bin/env python3
"""cache-ttl-ab-report.py — ga-evyp9le.4: reader of the prompt-cache TTL A/B (claude-lowprio.sh, `CACHE-TTL-AB` lines). READ-ONLY: it opens no bead, sends nothing, edits nothing and never touches .gc/cache-ttl-ab.conf.

WHY IT EXISTS. 30% of the weighted token spend is cache WRITES and 100% of them are the 1 h tier (2x the input price; the 5 min tier is 1.25x). The A/B gives a share of the enrolled pool sessions
FORCE_PROMPT_CACHING_5M=1 (treat) and leaves the rest as they were (control). A wait longer than 5 min makes a treated session write its whole context again instead of reading it, so the saving is
not obvious: this is the measurement. Two things can make the answer worthless, and the report says them BEFORE any number:
  1. the arm never reached the process (a claude that ignores the variable, a launch path that skips the wrapper): "treat" then looks exactly like "control" and the A/B reads as "no effect";
  2. the arm's price/approval effect is not the effect of the TTL (the 1st-attempt guard below).

SHARED WITH ctx-ab-report.py (loaded from the file next to this one, not copied: ONE definition of "first attempt", of intent-to-treat and of the guard for every A/B reader)
  read_lines, read_ledger, first_verdicts, measure (the by-bead intent-to-treat: an arm is the draw of the earliest enrolled session that BEGAN before the bead's first verdict), guard, cost, the weights.

READS (all three must be readable; any one absent/unreadable -> exit 2, nothing is counted)
  .gc/logs/claude-lowprio.log       one `CACHE-TTL-AB arm=<treat|control> template=<t> ... uuid=<claude session id> ttl=<5m|default>` line per enrolled launch (uuid = ledger `sid`). `SKIP`/`WARN` lines are
                                    launches left OUT of the experiment (their own count); any other CACHE-TTL-AB line, or one whose arm and ttl contradict each other, is `malformed` and counted.
  .gc/token-ledger/sessions.jsonl   per session, buckets[<bead>][<model|effort>] = cr/cw5/cw1/inp/out/msgs. cw5/cw1 are the cache writes the transcript itself put in the 5 min / 1 h tier.
  .gc/quality-gate.jsonl            gate verdicts (first attempt = the first real verdict of a bead).

MEASURES
  CONFORMIDADE         per arm, over the enrolled sessions in the window with >= 3 turns that wrote cache: the share of written tokens that is the 5 min tier. treat must be >= 95%, control <= 5% (integer
                       arithmetic: 95.0% is inside, 94.9% is not). Fewer than 5 such sessions in an arm, or no write at all, is "sem dado" — never "0% 5 min". The meter ASSUMES 5 min when a transcript has no TTL split
                       (bead-token-meter.py msg_usage), so a control that reads "5 min" may be a transcript without the split, and a treat that reads 100% 5 min proves nothing if control does too.
  POR PAPEL x BRAÇO    per template x arm: cache read, cache write and output tokens per turn, the 5 min share of the writes, the weighted cost per turn and the part of it that is writes. Sessions under 3 turns are out.
  POR BEAD, ITT        as ctx-ab-report.py: cost per bead (every ledger session that touched it, the gate reviewer excluded) and approval on the first attempt, by the arm of the session that made the 1st delivery.
  GUARDA               treat minus control in first-attempt approval, two-proportion z. A TTL does not change what the model is shown, so the expectation is ~0; a drop would point at a side effect (slower turns after a cache miss, timeouts) or at the draw, not at the model's answers.
WEIGHTS  price-weighted token units (input = 1): cache read 0.1, write 5 min 1.25, write 1 h 2.0, input 1.0, output 5.0 (the same as the context reader; the meter reads sonnet/opus 5.5 at 0.05, which makes the read that a rewrite replaces even cheaper: check the verdict on the raw tokens per turn too).
EXIT  0 report printed · 2 NÃO SEI: an input is absent, unreadable, or has no usable row, or the log has no enrolled launch · 64 usage · 70 the base reader (ctx-ab-report.py) could not be loaded."""
import argparse
import datetime
import importlib.util
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BASE_PATH = os.path.join(HERE, "ctx-ab-report.py")
USAGE = "uso: cache-ttl-ab-report.py [--since YYYY-MM-DD (padrão: 14 dias atrás)] [--city DIR] [--json]"
COMPLY_PCT = 95                                     # treat must write >= COMPLY_PCT% of its cache tokens in the 5 min tier; control <= 100-COMPLY_PCT%
LOG_RE = re.compile(r"^(\S+) .*CACHE-TTL-AB arm=(\w+) template=(\S+) .*?uuid=(\S+) ttl=(\S+)")
SKIPWARN_RE = re.compile(r"CACHE-TTL-AB (?:SKIP|WARN)\b")
COHERENT = {"treat": "5m", "control": "default"}    # the only (arm, ttl) pairs the launcher writes: anything else is format drift, not a draw


def load_base(path):
    """-> (module, None) or (None, why). The context reader holds the definitions that must stay ONE (first attempt, intent-to-treat, guard)."""
    # vazio → n/a (a missing file is an error, not an empty module); falhou/ilegível → (None, why) and main() exits 70 with the reason: a reader without its base is a deployment bug, never an empty report
    try:
        spec = importlib.util.spec_from_file_location("ctx_ab_report", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod, None
    except Exception as e:  # any failure to load it (missing file, syntax error, bad spec) is the same loud answer
        return None, "%s: %s" % (type(e).__name__, e)


BASE, BASE_ERR = load_base(BASE_PATH)


def read_arms(lines):
    """-> (uuid -> (arm, template), conflicts, seen, malformed, skipped). A uuid seen with a different arm OR template is dropped and counted: its draw is unknowable."""
    # vazio → ({}, 0, 0, 0, 0) and main() says NÃO SEI (a log with no CACHE-TTL-AB line is "the experiment is not running", not "no launches in either arm"); linha sem CACHE-TTL-AB → ignorada (o log tem outras linhas por desenho);
    # SKIP/WARN → skipped (um lançamento FORA do experimento, contado à parte); linha com CACHE-TTL-AB que não casa, ou cujo arm e ttl se contradizem → malformed += 1, nunca ignorada em silêncio
    arms, conflict, seen, malformed, skipped = {}, set(), 0, 0, 0
    for l in lines:
        m = LOG_RE.match(l)
        if m and COHERENT.get(m.group(2)) == m.group(5):
            seen += 1
            u, v = m.group(4), (m.group(2), m.group(3))
            if u in arms and arms[u] != v:
                conflict.add(u)
            arms[u] = v
        elif SKIPWARN_RE.search(l):
            skipped += 1
        elif "CACHE-TTL-AB" in l:
            malformed += 1
    for u in conflict:
        del arms[u]
    return arms, len(conflict), seen, malformed, skipped


def tiers(arms, ledger, since):
    """-> (rows, arm_tot). rows['template|arm']: per-turn figures of the enrolled sessions IN the window (first_ts >= since, >= MIN_TURNS turns);
    arm_tot[arm]: what the ledger saw of the cache TIER of the sessions of that arm that wrote any cache."""
    # vazio → ({}, {}); sessão sem hora → fora (a data é desconhecida, e ctx-ab-report.measure a conta em `untimed`); bucket ou célula que não é dict → ignorado como no leitor de contexto, nunca uma sessão zerada
    per, arm_tot = {}, {}
    for r in ledger:
        a = arms.get(r.get("sid"))
        ft = r.get("first_ts") if isinstance(r.get("first_ts"), str) and r.get("first_ts") else None
        if not a or ft is None or ft < since:
            continue
        turns = cr = cw5 = cw1 = out = 0
        cost = 0.0
        buckets = r.get("buckets") if isinstance(r.get("buckets"), dict) else {}
        for b in buckets.values():
            if not isinstance(b, dict):
                continue
            for v in b.values():
                if not isinstance(v, dict):
                    continue
                turns += v.get("msgs") or 0
                cr += v.get("cr") or 0
                cw5 += v.get("cw5") or 0
                cw1 += v.get("cw1") or 0
                out += v.get("out") or 0
                cost += BASE.cost(v)
        if turns < BASE.MIN_TURNS:
            continue
        x = per.setdefault("%s|%s" % (a[1], a[0]), {"sessions": 0, "turns": 0, "cr": 0, "cw5": 0, "cw1": 0, "out": 0, "cost": 0.0})
        for k, d in (("sessions", 1), ("turns", turns), ("cr", cr), ("cw5", cw5), ("cw1", cw1), ("out", out), ("cost", cost)):
            x[k] += d
        if cw5 + cw1 > 0:       # a session with no cache write says nothing about the TIER: it is neither "5 min" nor "1 h"
            t = arm_tot.setdefault(a[0], {"sessions": 0, "cw5": 0, "cw1": 0, "sessions_with_1h": 0, "sessions_with_5m": 0})
            t["sessions"] += 1
            t["cw5"] += cw5
            t["cw1"] += cw1
            t["sessions_with_1h"] += cw1 > 0
            t["sessions_with_5m"] += cw5 > 0
    rows = {}
    for key, x in sorted(per.items()):
        wr = x["cw5"] + x["cw1"]
        wcost = BASE.W["cw5"] * x["cw5"] + BASE.W["cw1"] * x["cw1"]
        rows[key] = {"sessions": x["sessions"], "turns": x["turns"], "cr_per_turn": round(x["cr"] / x["turns"]), "cw_per_turn": round(wr / x["turns"]), "out_per_turn": round(x["out"] / x["turns"]),
                     "cost_per_turn": round(x["cost"] / x["turns"]), "cw5_share_pct": round(100.0 * x["cw5"] / wr, 1) if wr else None,
                     "write_cost_share_pct": round(100.0 * wcost / x["cost"], 1) if x["cost"] else None, "state": "n<%d" % BASE.MIN_N if x["sessions"] < BASE.MIN_N else "ok"}
    return rows, arm_tot


def compliance(arm_tot):
    """Did each arm do what its name says? treat must write >= COMPLY_PCT% of its cache tokens in the 5 min tier, control <= 100-COMPLY_PCT%."""
    # vazio → "sem dado" (an arm absent, with fewer than MIN_N sessions that wrote cache, or with zero written tokens: "no writes" is not "0% 5 min" and not "100% 1 h"); falhou → n/a (pure arithmetic on counts already read)
    t, c = arm_tot.get("treat"), arm_tot.get("control")
    usable = lambda x: x is not None and x["sessions"] >= BASE.MIN_N and x["cw5"] + x["cw1"] > 0
    if not usable(t) or not usable(c):
        return {"state": "sem dado", "why": "um braço tem menos de %d sessões que escreveram cache, ou nenhuma escrita medida" % BASE.MIN_N}
    tt, ct = t["cw5"] + t["cw1"], c["cw5"] + c["cw1"]
    treat_ok = t["cw5"] * 100 >= COMPLY_PCT * tt                 # integer arithmetic on purpose: 95.0% is inside, 94.9% is not, with no float rounding in between
    control_ok = c["cw5"] * 100 <= (100 - COMPLY_PCT) * ct
    share = lambda x, tot: round(100.0 * x["cw5"] / tot, 1)
    out = {"state": "ok", "treat": dict(t, share5_pct=share(t, tt)), "control": dict(c, share5_pct=share(c, ct))}
    why = []
    if not treat_ok:
        why.append("%d de %d sessões treat escreveram em 1 h; só %.1f%% da escrita do treat foi de 5 min (esperado ≥ %d%%): a variável não chegou ao processo (versão do claude que a ignora? lançamento que não passou pelo wrapper?) e a comparação não vale"
                   % (t["sessions_with_1h"], t["sessions"], out["treat"]["share5_pct"], COMPLY_PCT))
    if not control_ok:
        why.append("%d de %d sessões control escreveram em 5 min; %.1f%% da escrita do control foi de 5 min (esperado ≤ %d%%): o ledger assume 5 min quando o transcrito não traz a divisão de TTL, ou o padrão do claude mudou (conta fora do uso incluído?): a comparação não vale até explicar"
                   % (c["sessions_with_5m"], c["sessions"], out["control"]["share5_pct"], 100 - COMPLY_PCT))
    out["verdict"] = {(True, True): "conforme", (False, True): "treat NÃO aplicado", (True, False): "controle contaminado", (False, False): "treat NÃO aplicado e controle contaminado"}[(treat_ok, control_ok)]
    if why:
        out["why"] = "; ".join(why)
    return out


def render(rep):
    L = ["cache-ttl-ab-report  desde %s  (leitura: %d lançamentos inscritos, %d fora (SKIP/WARN), %d conflito(s), %d sessão(ões) inscrita(s) sem hora, fora das médias)" % (rep["since"], rep["launches"], rep["skipped"], rep["conflicts"], rep["untimed"])]
    L.append("")
    k = rep["compliance"]
    L.append("CONFORMIDADE (escrita de cache que o ledger viu, por braço: treat ≥ %d%% em 5 min e control ≤ %d%%; sem isso o braço não chegou ao processo e NADA abaixo vale)" % (COMPLY_PCT, 100 - COMPLY_PCT))
    if k["state"] != "ok":
        L.append("  sem dado (%s)" % k["why"])
    else:
        for arm, odd_label, odd_key in (("treat", "sessões com escrita de 1 h", "sessions_with_1h"), ("control", "sessões com escrita de 5 min", "sessions_with_5m")):
            x = k[arm]      # each arm shows the sessions that wrote in the tier it should NOT have used: the expected number is 0
            L.append("  %-8s sessões que escreveram=%-4d escrita=%.2fM  5 min=%5.1f%%  %s=%d (esperado 0)" % (arm, x["sessions"], (x["cw5"] + x["cw1"]) / 1e6, x["share5_pct"], odd_label, x[odd_key]))
        L.append("  → %s%s" % (k["verdict"], "" if k["verdict"] == "conforme" else ": " + k["why"]))
    L.append("")
    L.append("POR PAPEL x BRAÇO (por turno: leitura de cache, escrita de cache, saída; custo em unidades de preço, entrada = 1)")
    for key, v in rep["context"].items():
        L.append("  %-22s sess=%-5d turnos=%-7d leitura/turno=%4dk  escrita/turno=%5.1fk (5 min %s)  saída/turno=%4.1fk  custo/turno=%5.1fk  escrita=%s do custo%s" % (
            key, v["sessions"], v["turns"], v["cr_per_turn"] / 1000, v["cw_per_turn"] / 1000, "%.0f%%" % v["cw5_share_pct"] if v["cw5_share_pct"] is not None else "sem escrita", v["out_per_turn"] / 1000,
            v["cost_per_turn"] / 1000, "%.1f%%" % v["write_cost_share_pct"] if v["write_cost_share_pct"] is not None else "sem dado", "  [%s]" % v["state"] if v["state"] != "ok" else ""))
    if not rep["context"]:
        L.append("  sem dado")
    L.append("")
    L.append("POR BEAD, INTENT-TO-TREAT (braço = o da sessão mais antiga da bead; custo = todas as sessões da bead, sem o revisor do gate)")
    for key, v in rep["beads"].items():
        L.append("  %-8s beads=%-5d 1ª tentativa=%5.1f%% (±%.1f)  custo/bead=%.2fM  custo/aprovada-na-1ª=%s%s" % (key, v["beads"], v["pct"], v["ci95"], v["cost_per_bead"] / 1e6, "%.2fM" % (v["cost_per_approved"] / 1e6) if v["cost_per_approved"] else "sem dado", "  [%s]" % v["state"] if v["state"] != "ok" else ""))
    if not rep["beads"]:
        L.append("  sem dado")
    g = rep["guard"]
    L.append("")
    if g["state"] != "ok":
        L.append("GUARDA  sem dado (%s)" % g["why"])
    else:
        L.append("GUARDA  1ª tentativa treat − control = %+.1f pp (z=%+.2f) → %s;  custo/bead %+.1f%%, custo/aprovada-na-1ª %s  (o teto de economia: revisor do gate fora da conta)" % (
            g["delta_pp"], g["z"], g["verdict"], g["cost_per_bead_delta_pct"], "%+.1f%%" % g["cost_per_approved_delta_pct"] if g["cost_per_approved_delta_pct"] is not None else "sem dado"))
    if rep["gaps"]:
        L.append("")
        L.append("LACUNAS  " + "; ".join(rep["gaps"]))
    return "\n".join(L)


def main(argv=None):
    ap = argparse.ArgumentParser(add_help=False)
    ap.add_argument("--since")
    ap.add_argument("--city", default=os.environ.get("GC_CITY_PATH") or os.environ.get("GC_CITY"))
    ap.add_argument("--json", action="store_true")
    try:
        a = ap.parse_args(argv)
    except SystemExit:
        print(USAGE, file=sys.stderr)
        return 64
    if BASE is None:
        print("ERRO: o leitor base ctx-ab-report.py não carregou (%s) — sem ele não há definição de 1ª tentativa; nada foi contado" % BASE_ERR, file=sys.stderr)
        return 70
    city = a.city or BASE.DEFAULT_CITY
    since = a.since or (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=14)).strftime("%Y-%m-%d")
    if not re.fullmatch(r"\d{4}-\d\d-\d\d", since):
        print(USAGE, file=sys.stderr)
        return 64
    paths = {"log": city + "/.gc/logs/claude-lowprio.log", "ledger": city + "/.gc/token-ledger/sessions.jsonl", "gate": city + "/.gc/quality-gate.jsonl"}
    raw = {}
    for k, p in paths.items():
        st, ls = BASE.read_lines(p)
        if st != "ok":
            print("NÃO SEI: %s %s (%s) — nada foi contado" % (k, "ausente" if st == "absent" else "ilegível", p), file=sys.stderr)
            return 2
        raw[k] = ls
    arms, conflicts, launches, malformed, skipped = read_arms(raw["log"])
    ledger, bad_l = BASE.read_ledger(raw["ledger"])
    first, bad_g, unusable = BASE.first_verdicts(raw["gate"])
    if not arms:
        print("NÃO SEI: nenhum lançamento CACHE-TTL-AB inscrito no log (%d SKIP/WARN, %d ilegível(is), %d em conflito): o A/B está desligado (sem .gc/cache-ttl-ab.conf), ou nenhuma sessão inscrita lançou ainda — nada foi contado"
              % (skipped, malformed, conflicts), file=sys.stderr)
        return 2
    if not ledger or not first:
        print("NÃO SEI: entrada sem linha utilizável (lançamentos=%d, sessões=%d, vereditos=%d) — nada foi contado" % (len(arms), len(ledger), len(first)), file=sys.stderr)
        return 2
    _, by_arm, untimed, late = BASE.measure(arms, ledger, first, since)     # its per-template context table is the context reader's; the by-bead part is shared on purpose
    rows, arm_tot = tiers(arms, ledger, since)
    gaps = []
    if bad_l:
        gaps.append("%d linha(s) ilegível(is) no ledger" % bad_l)
    if bad_g:
        gaps.append("%d linha(s) ilegível(is) no log do gate" % bad_g)
    if unusable:
        gaps.append("%d veredito(s) sem bead/hora" % unusable)
    if malformed:
        gaps.append("%d linha(s) CACHE-TTL-AB ilegível(is) no log de lançamentos" % malformed)
    if skipped:
        gaps.append("%d lançamento(s) CACHE-TTL-AB fora do experimento (SKIP/WARN: ambiente já decidia o TTL, ou sem uuid usável)" % skipped)
    if conflicts:
        gaps.append("%d uuid(s) com braço ou template em conflito, fora da conta" % conflicts)
    if late:
        gaps.append("%d bead(s) sem sessão inscrita antes do 1º veredito, fora dos braços" % late)
    rep = {"since": since, "launches": launches, "skipped": skipped, "conflicts": conflicts, "malformed": malformed, "untimed": untimed, "late": late,
           "compliance": compliance(arm_tot), "context": rows, "beads": by_arm, "guard": BASE.guard(by_arm), "gaps": gaps}
    print(json.dumps(rep, ensure_ascii=False, indent=1) if a.json else render(rep))
    return 0


if __name__ == "__main__":
    sys.exit(main())
