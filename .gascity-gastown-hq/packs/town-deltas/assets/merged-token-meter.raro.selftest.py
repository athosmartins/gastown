#!/usr/bin/env python3
"""merged-token-meter.raro.selftest.py — trava de teste da ga-63kd31e (4 achados RARO do gate em ga-nx5cqvk.1: o medidor de tokens por bead mergeada).
TRAVADO pelo repro-lock; mais casos vão em OUTRO arquivo. O selftest geral do medidor é o merged-token-meter.selftest.py.

Os quatro são o mesmo erro: entrada que o medidor aceita como legível e responde com um número que parece medida e não é.
 (1) --from valida com date.fromisoformat (Python 3.11+ aceita AAAAMMDD e data de semana ISO) e JOGA FORA o valor lido: o texto cru é comparado com os dias
     AAAA-MM-DD, "20261217" ordena depois de todo dia, nenhuma bead entra e o texto diz "Beads mergeadas: 0" com exit 0. Irmão do mesmo defeito: --from ""
     lia como "janela não dada" (falso) e devolvia o histórico inteiro, exit 0.
 (2) --since-days 0 lia como "não dado" (0.0 é falso): o histórico inteiro; negativo dava um corte no futuro: "0 mergeadas", exit 0; nan e inf (também -inf)
     estouravam com traceback (exit 1) em vez de erro de uso.
 (3) percent: Infinity passa em `0 <= pct` e vira "no teto semanal" em vez de ilegível; weekly_all falso que não é objeto (0, [], "", false) caía no `or {}` e
     saía "ausente" em vez de "ilegível"; percentual inteiro grande demais para float (10**400) estourava no float(pct) e derrubava o relatório das 4 contas.
 (4) accounts: [] (store legível que não lista nenhuma conta) saía com exit 0 e sumário zerado: quem lê nao_chega == 0 entende "ninguém está acima do ritmo"
     quando nada foi medido. Tem de ser SEM DADO (exit 3, contas null), com a parte das mergeadas ainda saindo.

Controles que já passam hoje: --from AAAA-MM-DD filtra pelo dia; --since-days positivo filtra pela janela; --from torto (17/12, mês 13, texto) é erro de uso; percent
NaN e -Infinity, percent null e weekly_all ausente/null/{} são "não medido" (e os dois últimos ficam "ausente", não "ilegível": vazio e falhou são estados diferentes);
um store com UMA conta segue exit 0.
Uso: python3 -B -I merged-token-meter.raro.selftest.py   (rc 0 = verde; MTM_TOOL=<cópia do script, com o bead-token-meter.py ao lado> roda o teste contra um mutante)
"""
import datetime as dt
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("MTM_TOOL") or HERE / "merged-token-meter.py")
NOW = dt.datetime(2026, 12, 18, 12, 0, 0, tzinfo=dt.timezone.utc)
NOW_ENV = NOW.strftime("%Y-%m-%dT%H:%M:%SZ")
OK, BAD = [0], []


def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print(f"  FAIL {name} {str(extra)[:200]!r}")


def sess(sid, role, bucket, out, claims=(), branches=(), day="2026-12-17"):
    c = dict(inp=0, out=out, cw5=0, cw1=0, cr=0, think=0, msgs=1)
    return dict(sid=sid, alias=f"{role}-{sid}", role=role, first_ts=f"{day}T10:00:00Z", last_ts=f"{day}T11:00:00Z", v=4,
                claims=[dict(bead=b, ok=True, via="claim") for b in claims], branches=list(branches),
                buckets={bucket: {"claude-sonnet-5-5|high": c}}, days={day: {"claude-sonnet-5-5|high": c}})


def gate(ts, bead):
    return dict(ts=ts, event="dispatcher_complete", bead=bead, result="PASS", dry_run="0", branch=f"crew/wa-worker/{bead}", gate_run="ga-x", rig="r", tier="CODE")


# três beads com construtor medido, uma por dia; agora = 18/12 12:00Z
#   wa-A mergeada em 16/12, wa-B em 17/12 10:00 (antes do corte de --since-days 1), wa-C em 18/12 01:00
SESSIONS = [sess(f"s{x}", "wa-worker", f"wa-{x}", 100, claims=[f"wa-{x}"]) for x in "ABC"]
GATE = [gate("2026-12-16T09:00:00Z", "wa-A"), gate("2026-12-17T10:00:00Z", "wa-B"), gate("2026-12-18T01:00:00Z", "wa-C")]
ALL = ["wa-A", "wa-B", "wa-C"]


def iso(d):
    return d.strftime("%Y-%m-%dT%H:%M:%S+00:00")


def acct(label, pct, **kw):
    # meio da janela semanal (50% decorrido): 40% usado projeta 80% = chega
    a = dict(label=label, ok=True, stale=False, error=None, weekly_all=dict(percent=pct, resets_at=iso(NOW + dt.timedelta(days=3.5))))
    a.update(kw)
    return a


def run(tmp, args, accounts=None, store=None, as_json=True):
    led, glog, ust = tmp / "sessions.jsonl", tmp / "gate.jsonl", tmp / "claude_usage.json"
    led.write_text("".join(json.dumps(s) + "\n" for s in SESSIONS))
    glog.write_text("".join(json.dumps(g) + "\n" for g in GATE))
    ust.write_text(store if store is not None else json.dumps(dict(updated_at=NOW_ENV, accounts=[acct("ok", 40)] if accounts is None else accounts)))
    env = dict(os.environ, MTM_NOW=NOW_ENV, BTM_LEDGER=str(led), BTM_GATE_LOG=str(glog), MTM_USAGE_STORE=str(ust), GC_CITY_PATH=str(tmp))
    cmd = [sys.executable, "-B", "-I", str(TOOL), "report", *args] + (["--json"] if as_json else [])
    return subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=120)


def jparse(p):
    # vazio (stdout sem nada: erro de uso) -> None; falhou/ilegível (não é JSON) -> None: o caso que lê isto reprova, nunca lê "nenhuma bead" nem "nenhuma conta"
    try:
        return json.loads(p.stdout)
    except ValueError:
        return None


def beads(j):
    m = j.get("merged") if j else None
    return sorted(m["beads"]) if m else None


def py_accepts(v):
    # AAAAMMDD e data de semana ISO só entram no Python 3.11+: onde o interpretador recusa, o --from vira erro de uso e o defeito não existe
    try:
        dt.date.fromisoformat(v)
        return True
    except ValueError:
        return False


def usage_error(p):
    return p.returncode == 2 and p.stdout.strip() == "" and "Traceback" not in p.stderr


def test_from(tmp):
    print("• --from: o que o Python aceita vale o dia que diz; vazio e torto são erro de uso")
    for v, want in (("2026-12-17", ["wa-B", "wa-C"]),                       # controle: o formato documentado
                    ("20261217", ["wa-B", "wa-C"]), ("20261218", ["wa-C"]), ("2026W515", ["wa-C"]),
                    ("2026-W51-5", ["wa-C"]),                              # sexta-feira da semana 51 = 18/12
                    ("2026-W51", ALL)):                                    # segunda-feira da semana 51 = 14/12
        if not py_accepts(v):
            print(f"  (pulado: este Python não aceita --from {v})")
            continue
        p = run(tmp, ("--from", v))
        j = jparse(p)
        check(f"--from {v} filtra como o dia que ele diz", p.returncode == 0 and beads(j) == want, f"rc={p.returncode} beads={beads(j)} esperado={want}")
    if py_accepts("20261217"):
        j = jparse(run(tmp, ("--from", "20261217")))
        check("--from 20261217: a janela ecoada no JSON é o dia normalizado 2026-12-17", j is not None and j["window"]["from_day"] == "2026-12-17",
              str(j and j.get("window")))
    for v in ("", "17/12", "2026-13-01", "ontem"):                          # só "" falha hoje: o resto é controle
        p = run(tmp, ("--from", v))
        check(f"--from {v!r}: erro de uso (exit 2), nunca relatório", usage_error(p), f"rc={p.returncode} stdout={p.stdout[:80]!r} stderr={p.stderr[-120:]!r}")


def test_since_days(tmp):
    print("• --since-days: só janela positiva e finita; o resto é erro de uso")
    for v, want in (("1", ["wa-C"]), ("3", ALL)):                           # controles
        p = run(tmp, (f"--since-days={v}",))
        j = jparse(p)
        check(f"--since-days {v} filtra pela janela", p.returncode == 0 and beads(j) == want, f"rc={p.returncode} beads={beads(j)} esperado={want}")
    for v in ("0", "-1", "-0.5", "nan", "inf", "-inf"):
        p = run(tmp, (f"--since-days={v}",))
        check(f"--since-days {v}: erro de uso (exit 2), sem relatório e sem traceback", usage_error(p),
              f"rc={p.returncode} stdout={p.stdout[:80]!r} stderr={p.stderr[-120:]!r}")


def test_accounts_values(tmp):
    print("• contas: percentual e weekly_all que o store traz torto")
    accts = [acct("ok", 40),
             acct("inf", float("inf")),
             acct("menos-inf", float("-inf")), acct("nan", float("nan")),      # controles: já são "não medido" hoje
             dict(label="w-zero", ok=True, stale=False, weekly_all=0), dict(label="w-lista", ok=True, stale=False, weekly_all=[]),
             dict(label="w-texto", ok=True, stale=False, weekly_all=""), dict(label="w-false", ok=True, stale=False, weekly_all=False),
             dict(label="w-ausente", ok=True, stale=False), dict(label="w-null", ok=True, stale=False, weekly_all=None),
             dict(label="w-vazio", ok=True, stale=False, weekly_all={})]
    p = run(tmp, ("--from", "2026-12-15"), accounts=accts)
    j = jparse(p)
    by = {x["label"]: x for x in j["accounts"]} if j and j.get("accounts") else {}
    check("o relatório sai (exit 0) com as contas tortas", p.returncode == 0 and len(by) == len(accts), f"rc={p.returncode} {p.stderr[-200:]}")
    check("ok: 40% a meio da janela projeta 80, chega (a conta boa não some junto das tortas)",
          (by.get("ok", {}).get("verdict"), by.get("ok", {}).get("projected_pct")) == ("chega", 80.0), str(by.get("ok")))
    x = by.get("inf", {})
    check("percent Infinity: NÃO MEDIDO, ilegível, sem projeção (nunca 'no teto')",
          (x.get("verdict"), x.get("projected_pct")) == ("nao-medido", None) and "ilegível" in str(x.get("why")), str(x))
    for k in ("menos-inf", "nan"):
        check(f"percent {k}: NÃO MEDIDO", by.get(k, {}).get("verdict") == "nao-medido", str(by.get(k)))
    for k in ("w-zero", "w-lista", "w-texto", "w-false"):
        x = by.get(k, {})
        check(f"weekly_all falso que não é objeto ({k}): NÃO MEDIDO por 'weekly_all ilegível', não 'ausente'",
              x.get("verdict") == "nao-medido" and "weekly_all ilegível" in str(x.get("why")), str(x))
    for k in ("w-ausente", "w-null", "w-vazio"):                           # controles: vazio segue sendo "ausente", não "ilegível"
        x = by.get(k, {})
        check(f"weekly_all vazio ({k}): NÃO MEDIDO por 'ausente' (vazio ≠ ilegível)",
              x.get("verdict") == "nao-medido" and "ausente" in str(x.get("why")) and "ilegível" not in str(x.get("why")), str(x))
    p = run(tmp, ("--from", "2026-12-15"), accounts=[acct("enorme", 10 ** 400), acct("ok", 40)])
    j = jparse(p)
    by = {x["label"]: x for x in j["accounts"]} if j and j.get("accounts") else {}
    check("percentual inteiro grande demais para float (10**400): NÃO MEDIDO, o relatório não cai e a outra conta sai",
          p.returncode == 0 and by.get("enorme", {}).get("verdict") == "nao-medido" and by.get("ok", {}).get("verdict") == "chega",
          f"rc={p.returncode} {p.stderr[-160:]!r}")


def test_empty_store(tmp):
    print("• store legível sem nenhuma conta = SEM DADO")
    p = run(tmp, ("--from", "2026-12-15"), accounts=[])
    j = jparse(p)
    check("accounts: []: exit 3 (SEM DADO), não exit 0 com sumário zerado", p.returncode == 3, f"rc={p.returncode} {p.stdout[-200:]}")
    check("accounts: []: o motivo diz que o store não lista conta", j is not None and any("conta" in str(s) for s in j.get("sem_dado", [])), str(j and j.get("sem_dado")))
    check("accounts: []: contas e sumário saem null (o Pilot não lê 'nao_chega: 0' de uma medida que não existiu)",
          j is not None and j.get("accounts") is None and j.get("accounts_summary") is None, str(j and (j.get("accounts"), j.get("accounts_summary"))))
    check("accounts: []: a parte das mergeadas ainda sai", j is not None and beads(j) == ALL, str(beads(j)))
    p = run(tmp, ("--from", "2026-12-15"), accounts=[], as_json=False)
    check("accounts: [] no texto: diz SEM DADO e não imprime a linha de contagem 'N chegam'", "SEM DADO" in p.stdout and "chegam" not in p.stdout, p.stdout[-300:])
    p = run(tmp, ("--from", "2026-12-15"))
    j = jparse(p)
    check("controle: um store com UMA conta segue exit 0 e o sumário a conta", p.returncode == 0 and j is not None and j["accounts_summary"] == dict(chega=1, nao_chega=0, no_teto=0, nao_medido=0),
          f"rc={p.returncode} {p.stdout[-200:]}")


def main():
    with tempfile.TemporaryDirectory(prefix="mtm-raro-") as d:
        tmp = Path(d)
        test_from(tmp)
        test_since_days(tmp)
        test_accounts_values(tmp)
        test_empty_store(tmp)
    print(f"\n{OK[0]} ok, {len(BAD)} falhas")
    for f in BAD:
        print(f"  FALHOU: {f}")
    return 1 if BAD else 0


if __name__ == "__main__":
    sys.exit(main())
