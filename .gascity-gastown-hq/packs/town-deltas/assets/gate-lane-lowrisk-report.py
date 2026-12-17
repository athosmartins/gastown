#!/usr/bin/env python3
"""gate-lane-lowrisk-report.py — ga-8i21njd: does the gate's low-risk lane let defects escape?

The low-risk lane (gate-lane-lowrisk.lib.sh) merges a small change to a test, a document or an internal panel with NO LLM reviewer, and sends one in five
of the eligible ones (a draw on the bead id) to the reviewer as today. This reads .gc/quality-gate.jsonl (read-only) and says what the sample found:

  gate_lowrisk         one per lane decision (decision granted | sampled | refused, code, marker, bead, rig) — written by gate_lowrisk_record, or by the
                       dispatcher itself when the lib did not load. A DRY_RUN=1 sweep writes the event too, with dry_run=1; it is left out and counted apart.
  dispatcher_complete  one per finished run; carries the PASS / FAIL result and the reason

Headline numbers (window = last --days; the LAST decision per marker, so a marker claimed three times is one change):
  * eligible          = granted + sampled: the changes the lane judged safe to skip the reviewer
  * granted           went (or tried to go) WITHOUT a reviewer: merged = the run ended PASS, failed = the merge side refused (full suite, push), pending = no outcome yet
  * sampled           eligible but drawn for review: PASS | reviewer FAIL | FAIL without a reviewer verdict | merge-failed | pending
  * the FAIL share of the sample = reviewer FAILs / (PASS + reviewer FAILs). This is the number that says whether defects escape: a sampled change the
    reviewer FAILed is a defect the lane would have let through, had the draw not picked it.
    WHICH FAILs are the reviewer's (gate attempt 1, root-class:error-vs-empty — a run that ended FAIL is not always a reviewer's rejection of the code): the
    dispatcher writes a FAIL for about fifteen different reasons and the event keeps the FIRST line of them, so the report reads that line. Only a reason that opens
    with "Reviewer N FAIL:" — the city's own mark of a JUDGED rejection, the one gate-root-class.py audits — is a reviewer's verdict on the code (a reviewer who
    set verdict:FAIL but whose reason could not be read still opens that way, and still counts). Everything else that ended FAIL is NOT a verdict on the code and is
    NOT in the denominator, and it is counted in a bucket of its own (sample_no_verdict, printed): a timeout, a reviewer that died before judging, a reviewer whose
    comments could not be read, a refusal on the MERGE side (branch/bead coherence, a hook that refused the push, a late hold on the bead, a sibling branch, the
    rig's full suite, the REA check, the post-merge integrity check, a SHA an earlier run already rejected), a FAIL with an empty reason or none. A run that ended
    FAIL because the MERGE failed after an all-PASS verdict keeps its own bucket (sample_merge_failed): the reviewers passed it. What this cannot see: a run whose
    FIRST reason line is not a reviewer's but whose later lines hold a reviewer FAIL (the event keeps one line) lands in sample_no_verdict, which is why that
    bucket's size is printed beside the share — a share built on few verdicts and many no-verdicts is a weak measurement, and the text says so.
  * estimated escapes = that share x the granted changes that LANDED. An ESTIMATE, and a noisy one on a small sample: it is printed with its denominator and
    never as a count of real defects. null (unknown) when the sample has no verdict: "no sample" is never "0%".

A window with zero decisions is a valid, quiet report. A log that cannot be read is NOT: exit 2, never "zero decisions". A line that claims to be ours (it opens
with {"ts", or names gate_lowrisk / dispatcher_complete) and cannot be read, inside the window, is counted and WARNED about: the report may be under-counting.

exit 0  tallied
exit 2  could not tally — log missing/unreadable, or a window that is not a positive number of days
"""
import argparse
import datetime as dt
import json
import os
import re
import sys

DEFAULT_CITY = os.environ.get("GC_CITY_PATH") or os.environ.get("GC_CITY") or "/Users/athos/gt/.gascity-gastown-hq"

# A line's own, complete timestamp: the first key of every producer here, compact ({"ts":"…") or spaced ({"ts": "…").
_HEAD = re.compile(r'^\{\s*"ts"\s*:\s*"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)"')
# A line that claims to be one of our records even when its ts cannot be read (cut inside the ts, or garbage there).
_CLAIMS_OURS = re.compile(r'^\{\s*"ts"')
_OUR_EVENTS = ('"gate_lowrisk"', '"dispatcher_complete"')
_MERGE_FAILED = "Merge failed after all-PASS verdict"   # the dispatcher's own words (FAIL_REASONS) when the reviewers passed and the merge did not
# A JUDGED rejection, written the way the city writes it (gate-root-class.py ENTRY_RE): "Reviewer <n> FAIL: <what the reviewer wrote>". It is the ONE mark that a reviewer
# delivered a verdict on the code. "Reviewer 1 verdict:pending: verdict bead closed without explicit PASS ..." (a reviewer that never judged) opens with "Reviewer 1" and does not match.
_REVIEWER_FAIL = re.compile(r"^\s*Reviewer \S+ FAIL:")


def _ts(s):
    return dt.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)


def _is_dry(ev):
    """True only when the event says it came from a DRY_RUN=1 sweep. A missing field is NOT a dry run."""
    return str(ev.get("dry_run", "0")).strip().lower() in ("1", "true")


def _pct(num, den):
    return round(100.0 * num / den, 1) if den else None


def tally(log_path, days, now):
    since = now - dt.timedelta(days=days)
    since_s = since.strftime("%Y-%m-%dT%H:%M:%SZ")
    decisions = {}     # marker -> [(ts, gate_lowrisk event)] in time order; the LAST one is the change's decision
    completes = {}     # marker -> [(ts, dispatcher_complete event)]
    bad = 0            # lines that claim to be ours, cannot be read, and sit in the window: the report may be under-counting
    undatable = 0      # lines in the window that are not ours and carry no ts of their own: information, never damage
    dry = 0            # gate_lowrisk events of a DRY_RUN=1 sweep, left out
    cursor_s = None    # ts of the last line that had a readable one — the log is append-only, so position is time
    n = 0
    with open(log_path, errors="replace") as fh:   # OSError propagates: unreadable != empty
        for line in fh:
            m = _HEAD.match(line)
            if m:
                cursor_s = m.group(1)
                if cursor_s < since_s:   # old: out of the window whatever else is wrong with it (the ts is complete, so the string compare is exact)
                    continue
            else:
                s = line.strip()
                if not s:
                    continue
                if cursor_s is None:
                    undatable += 1   # before any dated line: it cannot be placed at all — say so, do not drop it silently
                    continue
                if cursor_s < since_s:
                    continue   # no ts of its own, and it sits in a stretch before the window: out of the window
                if _CLAIMS_OURS.match(s) or any(k in line for k in _OUR_EVENTS):
                    bad += 1   # ours, in the window by position, and its ts is unreadable (cut short or garbage): a lost record
                else:
                    undatable += 1
                continue
            try:
                ev = json.loads(line)
                t = _ts(ev["ts"])
            except Exception:
                bad += 1   # it has the head of one of our records, in the window, but does not parse: cut short, or interleaved
                continue
            if t < since:
                continue
            kind = ev.get("event")
            if kind == "gate_lowrisk":
                if _is_dry(ev):
                    dry += 1
                    continue
                n += 1
                decisions.setdefault(ev.get("marker") or ev.get("branch") or "?%d" % n, []).append((t, ev))
            elif kind == "dispatcher_complete":
                if _is_dry(ev):
                    continue
                completes.setdefault(ev.get("marker") or "", []).append((t, ev))

    for lst in list(decisions.values()) + list(completes.values()):
        lst.sort(key=lambda te: te[0])   # a stable sort: events with the same second keep their log order

    def outcome(marker, after):
        """The marker's FIRST run that ended PASS or FAIL at or after `after` (its own decision), or None. An earlier round's run is not this decision's."""
        for t, c in completes.get(marker or "", []):
            if t >= after and c.get("result") in ("PASS", "FAIL"):
                return c
        return None

    granted = merged = failed = g_pending = 0
    sampled = s_pass = s_fail = s_merge = s_noverdict = s_pending = 0
    refused, other = 0, 0
    by_code = {}
    rates = set()      # the sample rate the ELIGIBLE decisions of the window carried (1 in N beads): the knob GATE_LOWRISK_SAMPLE_EVERY can change, so the text must not hard-code it
    for marker, lst in decisions.items():
        t, ev = lst[-1]
        what = ev.get("decision")
        if what in ("granted", "sampled"):
            # vazio (no every on the event) → not added, the text says the rate was not recorded; falhou/ilegível (not a whole number above zero) → not added either
            e = ev.get("every")
            if isinstance(e, int) and not isinstance(e, bool) and e > 0:
                rates.add(e)
        if what == "granted":
            granted += 1
            c = outcome(marker, t)
            if c is None:
                g_pending += 1
            elif c.get("result") == "PASS":
                merged += 1
            else:
                failed += 1
        elif what == "sampled":
            sampled += 1
            c = outcome(marker, t)
            if c is None:
                s_pending += 1
            elif c.get("result") == "PASS":
                s_pass += 1
            else:
                # vazio (no reason key, or an empty one) → s_noverdict: nothing says a reviewer judged it; falhou/ilegível (not a string) → str() of it, which no verdict opens with → s_noverdict.
                # Only a reason that OPENS as a reviewer's judged FAIL is the reviewer's; the reviewer's text is tested FIRST so a verdict that merely quotes the merge words is still the reviewer's.
                why = str(c.get("reason") or "").lstrip()
                if _REVIEWER_FAIL.match(why):
                    s_fail += 1
                elif why.startswith(_MERGE_FAILED):
                    s_merge += 1
                else:
                    s_noverdict += 1
        elif what == "refused":
            refused += 1
            code = ev.get("code") or "(sem code)"
            by_code[code] = by_code.get(code, 0) + 1
        else:
            other += 1   # a decision word nobody knows: counted apart, never as refused and never as eligible

    eligible = granted + sampled
    verdicts = s_pass + s_fail
    fail_pct = _pct(s_fail, verdicts)
    return {
        "since": since_s, "days": days, "evaluated": len(decisions),
        "eligible": eligible, "granted": granted, "granted_merged": merged, "granted_failed": failed, "granted_pending": g_pending,
        "sampled": sampled, "sample_pass": s_pass, "sample_fail": s_fail, "sample_merge_failed": s_merge, "sample_no_verdict": s_noverdict, "sample_pending": s_pending,
        "sample_verdicts": verdicts, "sample_share_pct": _pct(sampled, eligible), "sample_every": sorted(rates),
        "sample_fail_pct": fail_pct,
        "estimated_escapes": round(fail_pct / 100.0 * merged, 1) if fail_pct is not None else None,
        "refused": refused, "refused_by_code": by_code, "other_decisions": other,
        "dry_run_left_out": dry, "unreadable_lines": bad, "undatable_lines": undatable,
    }


def _rate_text(r):
    """The sample rate as the events recorded it. The draw is on the BEAD id (cksum mod N), so it is 1 in N beads, not 1 in N changes: every round of a sampled bead is reviewed."""
    ev = r["sample_every"]
    if not ev:
        return "taxa do sorteio não registrada nos eventos"
    if len(ev) == 1:
        return f"1 em {ev[0]} beads"
    return "taxa do sorteio variou na janela: " + ", ".join(f"1 em {n}" for n in ev) + " beads"


def render(r):
    out = [f"Gate low-risk — últimos {r['days']} dias (desde {r['since']}):"]
    if r["unreadable_lines"]:
        out.append(f"  ATENÇÃO: {r['unreadable_lines']} linha(s) que dizem ser da lane não puderam ser lidas (cortadas ou ilegíveis) — o relatório pode estar contando a MENOS")
    if r["undatable_lines"]:
        out.append(f"  ({r['undatable_lines']} linha(s) sem timestamp na janela foram ignoradas: não são registro da lane, não contam como dano)")
    if r["dry_run_left_out"]:
        out.append(f"  ({r['dry_run_left_out']} decisão(ões) de uma varredura DRY_RUN ficaram de fora)")
    if r["evaluated"] == 0:
        out.append("  nenhuma decisão da lane na janela (quieto).")
        return "\n".join(out)
    out.append(f"  mudanças avaliadas: {r['evaluated']} | elegíveis: {r['eligible']} | recusadas: {r['refused']}"
               + (f" | decisão desconhecida: {r['other_decisions']}" if r["other_decisions"] else ""))
    out.append(f"  elegíveis: {r['granted']} sem revisor (concedidas) + {r['sampled']} na amostra ({_rate_text(r)}: o sorteio é pelo id da bead, então toda rodada de uma bead sorteada é revisada)"
               + (f" — a amostra é {r['sample_share_pct']}% dos elegíveis" if r["sample_share_pct"] is not None else ""))
    out.append(f"  concedidas sem revisor: mergeadas {r['granted_merged']} | o merge recusou {r['granted_failed']} | sem desfecho {r['granted_pending']}")
    out.append(f"  amostra (revisada como hoje): PASS {r['sample_pass']} | FAIL do revisor {r['sample_fail']} | "
               f"o merge falhou depois de PASS {r['sample_merge_failed']} | FAIL sem veredito do revisor {r['sample_no_verdict']} | sem desfecho {r['sample_pending']}")
    if r["sample_no_verdict"]:
        out.append(f"  ATENÇÃO: {r['sample_no_verdict']} amostra(s) terminaram em FAIL sem veredito do revisor sobre o código (timeout, revisor que não julgou, recusa do merge, do push ou da coerência, "
                   f"suíte, integridade, motivo ausente): ficam fora do denominador; a % abaixo é calculada só sobre as amostras com veredito do revisor (total: {r['sample_verdicts']})")
    if r["sample_fail_pct"] is None:
        out.append("  % de FAIL na amostra: sem amostra com veredito ainda — NÃO é 0%, é desconhecido")
    else:
        out.append(f"  % de FAIL na amostra: {r['sample_fail_pct']}% ({r['sample_fail']} de {r['sample_verdicts']} com veredito do revisor)"
                   + (" — amostra pequena, leia com cautela" if r["sample_verdicts"] < 20 else ""))
        out.append(f"  estimativa de defeitos que escaparam: ~{r['estimated_escapes']} "
                   f"(= {r['sample_fail_pct']}% x {r['granted_merged']} mergeadas sem revisor; é uma ESTIMATIVA, não uma contagem)")
    if r["refused_by_code"]:
        out.append("  recusas por código:")
        for code, k in sorted(r["refused_by_code"].items(), key=lambda kv: -kv[1]):
            out.append(f"    {k:>4}  {code}")
    return "\n".join(out)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--log", default=os.path.join(DEFAULT_CITY, ".gc", "quality-gate.jsonl"))
    ap.add_argument("--days", default="7")
    ap.add_argument("--now", default=None, help="the clock as YYYY-MM-DDTHH:MM:SSZ (tests pin it)")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    try:
        days = int(a.days)
        if days < 1 or days > 3650:
            raise ValueError
    except ValueError:
        print(f"gate-lane-lowrisk-report: --days must be a number of days between 1 and 3650, got {a.days!r}", file=sys.stderr)
        return 2
    try:
        now = _ts(a.now) if a.now else dt.datetime.now(dt.timezone.utc)
    except ValueError:
        print(f"gate-lane-lowrisk-report: --now must be YYYY-MM-DDTHH:MM:SSZ, got {a.now!r}", file=sys.stderr)
        return 2
    try:
        r = tally(a.log, days, now)
    except OSError as e:
        # unreadable != empty: a log that cannot be read says nothing about the lane, and must never read as "no decisions"
        print(f"gate-lane-lowrisk-report: could not read {a.log}: {e}", file=sys.stderr)
        return 2
    print(json.dumps(r, ensure_ascii=False, sort_keys=True) if a.json else render(r))
    return 0


if __name__ == "__main__":
    sys.exit(main())
