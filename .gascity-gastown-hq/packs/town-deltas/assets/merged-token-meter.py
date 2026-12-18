#!/usr/bin/env python3
"""merged-token-meter.py — ga-nx5cqvk.1 (épico "Economia de tokens P0", decisões 2 e 7 do Athos, 18/12).

Duas perguntas, uma saída:
  1. QUANTOS TOKENS custa cada bead MERGEADA, por dia e por papel, somando TODAS as rodadas do gate (a 2ª e a 3ª revisão, o rework
     do construtor, a pré-revisão)? A métrica do épico não é "tokens por 1ª aprovação": é tokens por bead que ENTROU.
  2. As 4 contas CHEGAM na renovação semanal neste ritmo? (a base do Pilot que pausa P3, depois P2, acima do ritmo.)

Reusa o medidor por bead (bead-token-meter.py, ga-5c3msy): o MESMO ledger de sessões (`.gc/token-ledger/sessions.jsonl`), o MESMO log do
gate e a MESMA atribuição sessão→bead (`bead_attributions`). Este script só adiciona o corte "mergeada", a soma por dia/papel e a conta
do ritmo semanal; não colhe transcrito nem precifica (a métrica é em TOKENS, não US$).

Definições (cada uma é uma decisão; o selftest trava todas):
  * mergeada = o 1º veredito PASS REAL do gate (dry_run 0) do bead; o dia é o do PASS, em UTC. Ensaio não conta; FAIL não é merge; um PASS
    repetido (remerge) não conta a bead de novo.
  * billable = entrada nova + saída + escrita de cache (a definição do scripts/claude-quota-check.sh). A leitura de cache vai em coluna
    À PARTE (`cache_read`): somá-la inflaria o número ~25x e não é o que pesa no teto semanal.
  * o custo de um bead soma TODAS as sessões atribuídas a ele, mesmo as que começaram antes da janela; as rodadas = todos os veredictos
    reais (PASS+FAIL) do gate nele.
  * bead sem NENHUMA sessão de construtor no ledger (merge de crew sem claim, ledger incompleto) = construtor NÃO MEDIDO: fica fora das
    médias e é contado em `coverage`; o `billable` dele é null (os papéis que achamos ficam em `roles`).
  * conta: ritmo = % usado ÷ fração decorrida da janela semanal; "chega" só se a projeção < 100%.

Uso:  merged-token-meter.py report [--from AAAA-MM-DD | --since-days N] [--json]
  --from aceita o que o Python entende como data ISO (AAAAMMDD, semana ISO) e o normaliza para AAAA-MM-DD; --since-days N tem de ser um número finito > 0.
Saída 0 = lido; 2 = uso errado (--from que não é data, --since-days que não é > 0 e finito); 3 = SEM DADO em alguma fonte (ledger, log do gate ou store de uso,
inclusive um store legível que não lista nenhuma conta) — nunca "0 mergeadas" por falta de arquivo, nem um sumário de contas todo zerado por falta de conta.
Ambiente: BTM_LEDGER, BTM_GATE_LOG (os do medidor por bead), MTM_USAGE_STORE (ou CLAUDE_USAGE_STORE), MTM_NOW (relógio do selftest).
"""
import argparse
import datetime as dt
import importlib.util
import json
import math
import os
import sys
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).resolve().parent
RC_NO_DATA = 3
WEEK_H = 7 * 24
MIN_ELAPSED = 0.05        # janela com < 5% decorrida (~8 h): o ritmo é ruído (10% em 2 h "projeta" 840%), então NÃO MEDIDO
USAGE_STORE = Path(os.environ.get("MTM_USAGE_STORE") or os.environ.get("CLAUDE_USAGE_STORE") or "/Users/athos/shared/data/claude_usage.json")


def _load_btm():
    spec = importlib.util.spec_from_file_location("bead_token_meter", HERE / "bead-token-meter.py")
    mod = importlib.util.module_from_spec(spec)
    sys.modules["bead_token_meter"] = mod
    spec.loader.exec_module(mod)
    return mod


btm = _load_btm()


def now_utc():
    # vazio (sem MTM_NOW) -> relógio real; falhou/ilegível (MTM_NOW torto) -> erro alto: um relógio inventado mentiria a projeção toda
    v = os.environ.get("MTM_NOW")
    return btm.parse_ts(v) if v else dt.datetime.now(dt.timezone.utc)


def billable(c):
    return c["inp"] + c["out"] + c["cw5"] + c["cw1"]


def merged_beads(runs):
    """-> {bead: dict(ts, day, runs)}: o 1º PASS real de cada bead e quantos veredictos reais (PASS+FAIL) ele teve no log inteiro."""
    first_pass, nruns = {}, defaultdict(int)
    for r in runs:                                           # `runs` já vem ordenado por tempo e só com veredito real (dry_run 0)
        nruns[r["bead"]] += 1
        if r["result"] != "PASS":
            continue
        if r["bead"] in first_pass:
            continue                                         # remerge: o bead já entrou no 1º PASS
        first_pass[r["bead"]] = dict(ts=r["_ts"], day=r["_ts"].strftime("%Y-%m-%d"))
    return {b: dict(v, runs=nruns[b]) for b, v in first_pass.items()}


def cost_per_bead(rows, bridge):
    """-> {bead: dict(roles -> billable por papel da SESSÃO, cache_read, builder_ids)}: a atribuição do medidor por bead, em tokens."""
    per = defaultdict(lambda: dict(roles=defaultdict(float), cache_read=0.0, builder_ids=set()))
    unmapped = set()
    for b, part, s, _model, _effort, c, share in btm.bead_attributions(list(rows.values()), bridge, unmapped):
        p = per[b]
        p["roles"][s["role"]] += billable(c) * share
        p["cache_read"] += c["cr"] * share
        if part == "build":
            p["builder_ids"].add(s["sid"])
    return per, unmapped


def mean(xs):
    # vazio -> None (não "0"): média de zero beads é n/a
    return (sum(xs) / len(xs)) if xs else None


def r1(x):
    return None if x is None else round(x, 1)


def merged_report(rows, runs, bridge, cutoff, from_day):
    merged = merged_beads(runs)
    per, unmapped = cost_per_bead(rows, bridge)
    beads = {}
    for b, m in merged.items():
        if from_day is not None and m["day"] < from_day:
            continue
        if cutoff is not None and m["ts"] < cutoff:
            continue
        p = per.get(b)
        measured = bool(p and p["builder_ids"])
        # vazio (nenhuma sessão atribuída ao bead) -> roles {} e billable/cache_read null; sem construtor medido -> billable null (o total seria
        # um piso) e os papéis que ACHAMOS ficam à mostra; falhou/ilegível -> linha ilegível do ledger é só contada (`unreadable`), e o ledger
        # que não abre ou não tem nenhuma linha legível nem chega aqui: cmd_report o declara SEM DADO
        roles = {k: r1(v) for k, v in sorted(p["roles"].items())} if p else {}
        beads[b] = dict(day=m["day"], gate_runs=m["runs"], builder_measured=measured, roles=roles,
                        billable=r1(sum(p["roles"].values())) if measured else None, cache_read=r1(p["cache_read"]) if p else None)
    meas = {b: r for b, r in beads.items() if r["builder_measured"]}
    by_day = {}
    for day in sorted({r["day"] for r in beads.values()}):
        d_all = [r for r in beads.values() if r["day"] == day]
        d_m = [r for r in d_all if r["builder_measured"]]
        by_day[day] = dict(merged=len(d_all), measured=len(d_m), billable_per_bead=r1(mean([r["billable"] for r in d_m])),
                           gate_runs_mean=r1(mean([r["gate_runs"] for r in d_m])))
    # papel da sessão: o que ELE gastou dividido por TODAS as beads medidas (quem não participou de um bead entra com 0 tokens dele): as linhas somam o total
    names = sorted({k for r in meas.values() for k in r["roles"]})
    by_role = {k: dict(billable_per_bead=r1(sum(r["roles"].get(k, 0.0) for r in meas.values()) / len(meas))) for k in names}
    coverage = dict(merged=len(beads), measured=len(meas), unmeasured=len(beads) - len(meas),
                    billable_per_bead=r1(mean([r["billable"] for r in meas.values()])),
                    gate_runs_mean_measured=r1(mean([r["gate_runs"] for r in meas.values()])),
                    unmapped_review_sessions=len(unmapped))
    return dict(beads=beads, by_day=by_day, by_role=by_role, coverage=coverage)


# ------------------------------------------------------------------------------------------------ contas
def project_account(a, now, idx):
    """Um registro do store de uso -> dict(label, verdict, projected_pct, ...). O rótulo é o `label` (nunca o e-mail, que é privado)."""
    label = str(a.get("label") or f"conta-{idx + 1}")
    out = dict(label=label, percent=None, resets_at=None, projected_pct=None, hours_to_cap=None, elapsed_pct=None)

    def nm(why):
        return dict(out, verdict="nao-medido", why=why)

    # vazio (sem `weekly_all`, `null`, ou sem percent/resets_at dentro) -> NÃO MEDIDO "ausente"; falhou/ilegível (`weekly_all` que não é objeto, inclusive os falsos 0, [],
    # "" e false; percentual que não é número finito >= 0 ou que nem cabe num float; fim da janela que não é data) -> NÃO MEDIDO "ilegível"; leitura que não diz
    # `ok: true`, ou `stale`, -> NÃO MEDIDO (pode ser da semana passada)
    w = {} if a.get("weekly_all") is None else a["weekly_all"]
    if not isinstance(w, dict):
        return nm(f"weekly_all ilegível ({w!r})")
    pct, ends = w.get("percent"), w.get("resets_at")
    out["percent"], out["resets_at"] = pct, ends
    if a.get("stale") or a.get("ok") is not True:
        return nm("leitura velha, coleta falhou ou sem `ok` (stale / ok diferente de true)")
    if pct is None:
        return nm("percentual semanal ausente (null)")
    try:    # NaN, ±Infinity, bool, texto e negativo são o mesmo estado: ilegível; `isfinite` estoura (OverflowError) num inteiro que não cabe em float: também ilegível
        pct_ok = not isinstance(pct, bool) and isinstance(pct, (int, float)) and math.isfinite(pct) and pct >= 0
    except OverflowError:
        pct_ok = False
    if not pct_ok:
        return nm(f"percentual semanal ilegível ({pct!r:.60})")
    if ends is None:
        return nm("fim da janela semanal ausente (null)")
    try:
        end = btm.parse_ts(ends)
    except Exception:
        return nm(f"fim da janela semanal ilegível ({ends!r})")
    if end <= now:
        return nm("janela semanal já vencida: o percentual lido é da semana anterior")
    if pct >= 100:
        return dict(out, verdict="no-teto", why="já no teto semanal", projected_pct=float(pct), hours_to_cap=0.0)
    start = end - dt.timedelta(hours=WEEK_H)
    frac = (now - start).total_seconds() / (WEEK_H * 3600.0)
    out["elapsed_pct"] = round(100 * min(max(frac, 0.0), 1.0), 1)
    if frac < MIN_ELAPSED:
        return nm("janela recém aberta (< 5% decorrida): ritmo ainda não é confiável")
    proj = pct / frac
    h_elapsed = frac * WEEK_H
    h_cap = h_elapsed * (100.0 - pct) / pct if pct > 0 else None   # tempo até 100% no ritmo médio da janela (pct 0 -> nunca bate)
    return dict(out, verdict="chega" if proj < 100 else "nao-chega", why=None, projected_pct=round(proj, 1),
                hours_to_cap=None if h_cap is None else round(h_cap, 1))


def load_store(path):
    """-> (accounts|None, motivo). Arquivo ausente, ilegível ou sem nenhuma conta = None (SEM DADO); só uma lista com pelo menos uma conta sai como lista."""
    p = Path(path)
    if not p.exists():
        return None, f"store de uso ausente ({p})"
    # vazio (`accounts: []`) -> None = SEM DADO "sem nenhuma conta": o épico espera as 4 contas, e um sumário todo zerado (0 chega, 0 não chega) se lê como "ninguém está
    # acima do ritmo" quando nada foi medido; falhou/ilegível (não abre, não é JSON, `accounts` não é lista de objetos) -> None = SEM DADO com o motivo
    try:
        d = json.loads(p.read_text())
        accts = d["accounts"]
        if not isinstance(accts, list) or not all(isinstance(x, dict) for x in accts):
            raise ValueError("accounts não é lista de objetos")
    except Exception as e:
        return None, f"store de uso ilegível ({type(e).__name__}: {e})"
    if not accts:
        return None, f"store de uso sem nenhuma conta (accounts: []), nada foi medido ({p})"
    return accts, None


# ------------------------------------------------------------------------------------------------ relatório
def cmd_report(a):
    now = now_utc()
    cutoff = now - dt.timedelta(days=a.since_days) if a.since_days is not None else None
    out = dict(now=now.strftime("%Y-%m-%dT%H:%M:%SZ"), window=dict(from_day=a.from_day, since_days=a.since_days), sem_dado=[])
    # vazio (ledger sem arquivo ou sem linha legível) -> SEM DADO, exit 3 (nunca "0 mergeadas"); falhou/ilegível (não abre) -> SEM DADO com o erro;
    # linha ilegível solta -> só contada em `unreadable`
    rows, bad_ledger, ledger_err = {}, 0, None
    try:
        if Path(btm.LEDGER).exists():
            rows, bad_ledger = btm.load_ledger(btm.LEDGER)
    except OSError as e:
        ledger_err = f"ledger de sessões ilegível ({type(e).__name__}: {e})"
    # vazio (log sem nenhum PASS/FAIL real) -> runs [] = 0 mergeadas, é medida; ausente -> runs None = SEM DADO; falhou/ilegível (não abre) -> SEM DADO
    runs, bridge, bad_gate, gate_err = None, {}, 0, None
    try:
        runs, bridge, bad_gate = btm.load_gate(btm.GATE_LOG)
    except OSError as e:
        gate_err = f"log do gate ilegível ({type(e).__name__}: {e})"
    if ledger_err or not rows:
        out["sem_dado"].append(ledger_err or f"ledger de sessões ausente ou vazio ({btm.LEDGER})")
    if gate_err or runs is None:
        out["sem_dado"].append(gate_err or f"log do gate ausente ({btm.GATE_LOG})")
    out["unreadable"] = dict(ledger=bad_ledger, gate=bad_gate)
    out["merged"] = merged_report(rows, runs, bridge, cutoff, a.from_day) if rows and runs is not None else None
    accts, why = load_store(USAGE_STORE)
    if accts is None:
        out["sem_dado"].append(why)
        out["accounts"], out["accounts_summary"] = None, None
    else:
        out["accounts"] = [project_account(x, now, i) for i, x in enumerate(accts)]
        keys = dict(chega="chega", **{"nao-chega": "nao_chega", "no-teto": "no_teto", "nao-medido": "nao_medido"})
        out["accounts_summary"] = {v: sum(1 for x in out["accounts"] if x["verdict"] == k) for k, v in keys.items()}
    rc = RC_NO_DATA if out["sem_dado"] else 0
    print(json.dumps(out, indent=1, ensure_ascii=False) if a.json else render(out))
    return rc


def fmt(x):
    return "n/a" if x is None else f"{x:,.0f}".replace(",", ".")


def render(o):
    L = [f"merged-token-meter — {o['now']}  (métrica: tokens billable = entrada + saída + escrita de cache; cache_read à parte)"]
    for s in o["sem_dado"]:
        L.append(f"SEM DADO: {s}")
    m = o["merged"]
    if m:
        c = m["coverage"]
        L += ["", f"Beads mergeadas: {c['merged']} ({c['measured']} com construtor medido, {c['unmeasured']} NÃO medido — fora das médias)",
              f"  tokens billable por bead mergeada (medidas): {fmt(c['billable_per_bead'])}   rodadas do gate por bead: {c['gate_runs_mean_measured'] or 'n/a'}",
              "", "  dia          mergeadas medidas   billable/bead  rodadas/bead"]
        for day, d in m["by_day"].items():
            L.append(f"  {day}  {d['merged']:>9} {d['measured']:>7}   {fmt(d['billable_per_bead']):>13}  {d['gate_runs_mean'] or 'n/a':>12}")
        L += ["", "  por papel da sessão (billable por bead medida; as linhas somam o total):"]
        L += [f"    {k:<24} {fmt(v['billable_per_bead']):>12}" for k, v in sorted(m["by_role"].items(), key=lambda kv: -(kv[1]["billable_per_bead"] or 0))]
        if c["unmapped_review_sessions"]:
            L.append(f"  (revisões sem ramo conhecido do gate, fora da conta, no ledger inteiro: {c['unmapped_review_sessions']} sessões)")
    if o["accounts"] is not None:
        sm = o["accounts_summary"]
        L += ["", f"Contas na renovação semanal: {sm['chega']} chegam, {sm['nao_chega']} NÃO chegam, {sm['no_teto']} no teto, {sm['nao_medido']} não medidas"]
        for x in o["accounts"]:
            if x["verdict"] in ("chega", "nao-chega"):
                L.append(f"  {x['label']:<14} {x['percent']}% usado com {x['elapsed_pct']}% da janela → projeta {x['projected_pct']}% — "
                         f"{'CHEGA' if x['verdict'] == 'chega' else 'NÃO CHEGA: bate 100% em ' + format(x['hours_to_cap'], '.0f') + ' h'}")
            else:
                L.append(f"  {x['label']:<14} {x['verdict'].upper().replace('-', ' ')}: {x['why']}")
    u = o["unreadable"]
    if u["ledger"] or u["gate"]:
        L.append(f"\nlinhas ilegíveis (contadas, não derrubam): ledger {u['ledger']}, log do gate {u['gate']}")
    return "\n".join(L)


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("report")
    g = r.add_mutually_exclusive_group()
    g.add_argument("--from", dest="from_day", help="AAAA-MM-DD (UTC): beads cujo 1º PASS real é deste dia em diante")
    g.add_argument("--since-days", type=float, help="beads cujo 1º PASS real é dos últimos N dias (a partir de agora)")
    r.add_argument("--json", action="store_true")
    a = p.parse_args(argv)
    # vazio (só `None` é "janela não dada"; "" e " " são valor dado) -> sem corte; falhou/ilegível (fromisoformat recusa) -> erro de uso, nunca relatório; o valor LIDO
    # (normalizado para AAAA-MM-DD) é o que segue: o Python 3.11+ aceita AAAAMMDD e data de semana ISO, e o texto cru comparado com os dias AAAA-MM-DD excluía todas as beads
    if a.from_day is not None:
        try:
            a.from_day = dt.date.fromisoformat(a.from_day).isoformat()
        except ValueError:
            p.error(f"--from {a.from_day!r}: esperado AAAA-MM-DD")
    # vazio (só `None` é "sem janela"; 0 NÃO é) -> sem corte; falhou/ilegível (0, negativo, nan, ±inf: o corte não existe ou cai no futuro) -> erro de uso, nunca
    # "histórico inteiro" nem "0 mergeadas"
    if a.since_days is not None and not (math.isfinite(a.since_days) and a.since_days > 0):
        p.error(f"--since-days {a.since_days!r}: esperado um número de dias maior que 0")
    return cmd_report(a)


if __name__ == "__main__":
    sys.exit(main())
