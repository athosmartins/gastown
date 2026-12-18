#!/usr/bin/env python3
"""merged-token-meter.selftest.py — ga-nx5cqvk.1: o medidor de tokens por bead MERGEADA e a projeção semanal das 4 contas têm que estar certos,
senão o Pilot (P0.5) freia o trabalho errado. Hermético: ledger, log do gate e store de uso sintéticos, em diretório temporário.

Cada caso existe por um erro que esta medição teria:
  * "mergeada" = 1º PASS REAL do gate (dry_run 0). Ensaio (dry_run 1) não conta; PASS repetido do mesmo bead (remerge) não conta duas vezes;
    FAIL não é merge. O dia é o do 1º PASS (UTC).
  * "somando todas as rodadas": o custo do bead soma construtor + TODAS as sessões de revisor (uma por rodada) + rework do construtor,
    mesmo as que começaram ANTES da janela. Corte que baixa a 1ª aprovação só vale se o TOTAL por bead cair (decisão 2 do Athos).
  * métrica = tokens "billable" (entrada nova + saída + escrita de cache), a mesma do claude-quota-check; leitura de cache vai em
    coluna à parte. Misturar as duas inflaria o número em ~25x.
  * bead SEM sessão de construtor no ledger = "construtor NÃO MEDIDO": fica fora das médias e é contado (nunca custo zero).
  * sem ledger / sem log do gate = SEM DADO (exit 3), nunca "0 mergeadas".
  * contas: percentual e fim da janela vêm do store de uso. Ritmo = % ÷ fração da janela decorrida; projeção = ritmo; "chega" só se a
    projeção < 100. Percentual null/ilegível (texto, negativo, NaN, ±Infinity, inteiro que não cabe em float), weekly_all que não é objeto, fim da janela null/ilegível, leitura
    velha (stale/ok=false), janela já vencida ou recém aberta (< 5%) = "NÃO MEDIDO" — nunca "chega" por falta de dado. Conta já em 100% = "NO TETO".
  * store legível sem nenhuma conta (`accounts: []`) = SEM DADO (exit 3), nunca "0 chegam": o épico espera as 4 contas, e o sumário todo zerado se leria "ninguém está acima do ritmo".
  * janela inválida (--from que não é data, --since-days <= 0 ou não finito) = erro de uso (exit 2), nunca relatório vazio nem o histórico inteiro. Os casos de borda (AAAAMMDD, semana
    ISO, 0, nan, percent Infinity, weekly_all falso...) moram no merged-token-meter.raro.selftest.py (travado pelo repro-lock, ga-63kd31e); este selftest também o roda.
  * controles de mutação: cada mutante da tabela MUTANTS tem que ser reprovado por pelo menos um caso deste selftest OU do selftest travado.
"""
import datetime as dt
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("MTM_TOOL") or HERE / "merged-token-meter.py")
RARO = HERE / "merged-token-meter.raro.selftest.py"       # a trava de teste da ga-63kd31e: casos de borda da janela e das contas; MTM_TOOL também o aponta para um mutante
NOW = dt.datetime(2026, 12, 18, 12, 0, 0, tzinfo=dt.timezone.utc)
NOW_ENV = NOW.strftime("%Y-%m-%dT%H:%M:%SZ")

FAILS = []
N_OK = 0


def check(name, cond, detail=""):
    global N_OK
    if cond:
        N_OK += 1
        print(f"  ✓ {name}")
    else:
        FAILS.append(name)
        print(f"  ✗ {name} {detail}")


def counters(inp=0, out=0, cw5=0, cw1=0, cr=0):
    return dict(inp=inp, out=out, cw5=cw5, cw1=cw1, cr=cr, think=0, msgs=1)


def session(sid, role, bucket, c, claims=(), branches=(), day="2026-12-17", model="claude-sonnet-5-5", effort="high"):
    return dict(sid=sid, alias=f"{role}-{sid}", role=role, first_ts=f"{day}T10:00:00Z", last_ts=f"{day}T11:00:00Z", v=4,
                claims=[dict(bead=b, ok=True, via="claim") for b in claims], branches=list(branches),
                buckets={bucket: {f"{model}|{effort}": c}}, days={day: {f"{model}|{effort}": c}})


def gate(ts, bead, result, dry="0", branch=None):
    return dict(ts=ts, event="dispatcher_complete", bead=bead, result=result, dry_run=dry, branch=branch or f"crew/wa-worker/{bead}",
                gate_run="ga-x", rig="r", tier="CODE")


def account(label, pct, resets, ok=True, stale=False):
    return dict(email=f"{label}@x.invalid", label=label, ok=ok, stale=stale, error=None,
                weekly_all=dict(percent=pct, resets_at=resets))


def run(tmp, sessions, gate_rows, accounts, *args, expect_rc=None, ledger=True, gatelog=True, store=True):
    led, glog, st = tmp / "sessions.jsonl", tmp / "gate.jsonl", tmp / "claude_usage.json"
    for p in (led, glog, st):
        if p.exists():
            p.unlink()
    if ledger:
        led.write_text("".join(json.dumps(s) + "\n" for s in sessions))
    if gatelog:
        glog.write_text("".join(json.dumps(g) + "\n" for g in gate_rows))
    if isinstance(store, str):
        st.write_text(store)                                  # texto cru: store ilegível
    elif store:
        st.write_text(json.dumps(dict(updated_at=NOW_ENV, accounts=accounts)))
    env = dict(os.environ, MTM_NOW=NOW_ENV, BTM_LEDGER=str(led), BTM_GATE_LOG=str(glog), MTM_USAGE_STORE=str(st), GC_CITY_PATH=str(tmp))
    p = subprocess.run([sys.executable, "-I", str(TOOL), "report", *args], capture_output=True, text=True, env=env, timeout=120)
    if expect_rc is not None and p.returncode != expect_rc:
        print(f"    (rc={p.returncode}, esperado {expect_rc})\n{p.stdout[-600:]}\n{p.stderr[-600:]}")
    return p


def jrun(tmp, *a, **k):
    p = run(tmp, *a, "--json", **k) if False else run(tmp, *a[:3], "--json", *a[3:], **k)
    try:
        return p, json.loads(p.stdout)
    except Exception:
        return p, None


# ------------------------------------------------------------------------------------------------ fixtures
# bead A: construtor wa-worker (1 sessão) + 2 revisões (rodada 1 FAIL, rodada 2 PASS) + rework do construtor numa 2ª sessão ANTES da janela.
#   billable: construtor 1000+500 | rework 300 | revisão r1 200 | revisão r2 100  => 2100 ; cache_read em separado: 7000+50+20+10
# bead B: construtor ps-worker 400 billable, 1 revisão 100 (PASS na 1ª)             => 500
# bead C: SEM sessão de construtor, só revisão 90 (merge de crew)                   => construtor NÃO MEDIDO
# bead D: só ensaio (dry_run 1) PASS                                                  => não é merge
# bead E: FAIL                                                                         => não é merge
# bead F: 2 PASS reais (remerge)                                                       => conta UMA vez, no dia do 1º
SESSIONS = [
    session("sA1", "wa-worker", "wa-A", counters(inp=100, out=500, cw5=900, cr=7000), claims=["wa-A"]),
    session("sA2", "wa-worker", "wa-A", counters(out=100, cw5=200, cr=50), claims=["wa-A"], day="2026-12-10"),
    session("rA1", "gate-reviewer", "_pre", counters(out=50, cw5=150, cr=20), branches=["crew/wa-worker/wa-A"]),
    session("rA2", "gate-reviewer", "_pre", counters(out=40, cw1=60, cr=10), branches=["crew/wa-worker/wa-A"]),
    session("sB1", "ps-worker", "wa-B", counters(out=100, cw5=300, cr=5), claims=["wa-B"]),
    session("rB1", "gate-reviewer", "_pre", counters(out=20, cw5=80), branches=["crew/ps-worker/wa-B"]),
    session("rC1", "gate-reviewer", "_pre", counters(out=30, cw5=60), branches=["crew/oracle/wa-C"]),
]
GATE = [
    gate("2026-12-16T09:00:00Z", "wa-A", "FAIL"),
    gate("2026-12-17T09:00:00Z", "wa-A", "PASS"),
    gate("2026-12-17T10:00:00Z", "wa-B", "PASS", branch="crew/ps-worker/wa-B"),
    gate("2026-12-18T01:00:00Z", "wa-C", "PASS", branch="crew/oracle/wa-C"),
    gate("2026-12-17T11:00:00Z", "wa-D", "PASS", dry="1"),
    gate("2026-12-17T12:00:00Z", "wa-E", "FAIL"),
    gate("2026-12-17T13:00:00Z", "wa-F", "PASS"),
    gate("2026-12-18T02:00:00Z", "wa-F", "PASS"),                 # remerge no dia SEGUINTE: o dia da bead continua o do 1º PASS
]
# o gate-log também precisa da ponte ramo->bead dos revisores: as linhas acima já trazem `branch` e `bead`.
WEEK = dt.timedelta(days=7)


def iso(d):
    return d.strftime("%Y-%m-%dT%H:%M:%S+00:00")


def good_accounts():
    # um store legível com UMA conta boa: `accounts: []` é SEM DADO (exit 3), então o relatório que só confere as mergeadas precisa de um store que não seja vazio
    return [account("ok", 30, iso(NOW + dt.timedelta(days=3.5)))]


def test_merged(tmp):
    print("• bead mergeada: dia, rodadas, billable")
    p, j = jrun(tmp, SESSIONS, GATE, good_accounts(), "--from", "2026-12-17", expect_rc=0)
    check("exit 0 com ledger e log lidos", p.returncode == 0, p.stderr[-300:])
    if j is None:
        check("saída é JSON", False, p.stdout[-300:])
        return
    m = j["merged"]
    beads = m["beads"]
    check("mergeadas = A, B, C, F (D é ensaio, E é FAIL)", sorted(beads) == ["wa-A", "wa-B", "wa-C", "wa-F"], str(sorted(beads)))
    check("F conta UMA vez, no dia do 1º PASS", beads.get("wa-F", {}).get("day") == "2026-12-17")
    a = beads.get("wa-A", {})
    check("A soma construtor + rework (sessão de ANTES da janela) + as 2 rodadas de revisão = 2100 billable",
          a.get("billable") == 2100, str(a))
    check("A: papéis da sessão = wa-worker 1800 (construtor + rework), gate-reviewer 300 (as 2 rodadas)",
          a.get("roles") == {"gate-reviewer": 300.0, "wa-worker": 1800.0}, str(a))
    check("A: leitura de cache à parte, fora do billable", a.get("cache_read") == 7080, str(a))
    check("A: 2 rodadas do gate (FAIL + PASS)", a.get("gate_runs") == 2, str(a))
    b = beads.get("wa-B", {})
    check("B = 500 billable (ps-worker 400 + revisor 100), 1 rodada", (b.get("billable"), b.get("roles"), b.get("gate_runs")) ==
          (500.0, {"gate-reviewer": 100.0, "ps-worker": 400.0}, 1), str(b))
    c = beads.get("wa-C", {})
    check("C (merge de crew, sem construtor no ledger): não medido, billable null (nunca 0 nem o piso de 90), o revisor que achamos fica em roles",
          (c.get("builder_measured"), c.get("billable"), c.get("roles")) == (False, None, {"gate-reviewer": 90.0}), str(c))
    f = beads.get("wa-F", {})
    check("F (nenhuma sessão atribuída): não medido, billable e cache_read null, sem papéis",
          (f.get("builder_measured"), f.get("billable"), f.get("cache_read"), f.get("roles")) == (False, None, None, {}), str(f))
    day17 = m["by_day"].get("2026-12-17", {})
    check("dia 17: 3 mergeadas (A, B, F), 2 com construtor medido",
          (day17.get("merged"), day17.get("measured")) == (3, 2), str(day17))
    check("média do dia 17 só sobre as medidas: (2100+500)/2 = 1300 por bead, F (sem sessão) fora",
          day17.get("billable_per_bead") == 1300, str(day17))
    day18 = m["by_day"].get("2026-12-18", {})
    check("dia 18: 1 mergeada, 0 medidas => média n/a (null), nunca 0",
          (day18.get("merged"), day18.get("measured"), day18.get("billable_per_bead")) == (1, 0, None), str(day18))
    br = {k: v["billable_per_bead"] for k, v in m["by_role"].items()}
    check("por papel da sessão, dividido pelas 2 beads medidas: wa-worker 900, ps-worker 200, gate-reviewer 200 (somam os 1300)",
          br == {"gate-reviewer": 200.0, "ps-worker": 200.0, "wa-worker": 900.0} and sum(br.values()) == 1300, str(br))
    check("cobertura: 4 mergeadas, 2 com construtor medido", (m["coverage"]["merged"], m["coverage"]["measured"]) == (4, 2), str(m["coverage"]))
    check("rodadas médias nas medidas: (2+1)/2 = 1.5", m["coverage"].get("gate_runs_mean_measured") == 1.5, str(m["coverage"]))


def test_window(tmp):
    print("• janela")
    p, j = jrun(tmp, SESSIONS, GATE, good_accounts(), "--from", "2026-12-18", expect_rc=0)
    check("--from 2026-12-18: só a C entra", j is not None and sorted(j["merged"]["beads"]) == ["wa-C"], str(j and sorted(j["merged"]["beads"])))
    p, j = jrun(tmp, SESSIONS, GATE, good_accounts(), "--since-days", "1", expect_rc=0)
    check("--since-days 1 (agora = 18/12 12h): corte 17/12 12h => C e F entram (B, A de manhã ficam fora)",
          j is not None and sorted(j["merged"]["beads"]) == ["wa-C", "wa-F"], str(j and sorted(j["merged"]["beads"])))


def test_third_state(tmp):
    print("• terceiro estado: sem dado ≠ zero")
    p = run(tmp, SESSIONS, GATE, [], "--from", "2026-12-17", ledger=False, expect_rc=3)
    check("sem ledger: exit 3 e texto SEM DADO", p.returncode == 3 and "SEM DADO" in p.stdout + p.stderr, p.stdout[-200:] + p.stderr[-200:])
    check("sem ledger: não imprime '0 mergeadas'", "0 mergeadas" not in p.stdout)
    p = run(tmp, SESSIONS, GATE, [], "--from", "2026-12-17", gatelog=False, expect_rc=3)
    check("sem log do gate: exit 3 e SEM DADO", p.returncode == 3 and "SEM DADO" in p.stdout + p.stderr, p.stdout[-200:] + p.stderr[-200:])
    good = [account("ok", 30, iso(NOW + dt.timedelta(days=3.5)))]
    p, j = jrun(tmp, SESSIONS, [], good, "--from", "2026-12-17", expect_rc=0)
    check("log do gate legível e sem nenhum PASS: exit 0, 0 mergeadas, médias null (medido-e-vazio ≠ não-sei)",
          p.returncode == 0 and j is not None and j["merged"]["coverage"]["merged"] == 0 and j["merged"]["coverage"]["billable_per_bead"] is None
          and j["merged"]["by_day"] == {}, p.stdout[-300:])
    p, j = jrun(tmp, [], GATE, good, "--from", "2026-12-17", expect_rc=3)
    check("ledger legível porém VAZIO: SEM DADO (o colhedor nunca rodou), exit 3 — não '4 mergeadas todas sem construtor'",
          p.returncode == 3 and j["merged"] is None, p.stdout[-300:])
    (tmp / "sessions.jsonl").write_text(json.dumps(SESSIONS[0]) + "\nisto não é json\n[1]\n")
    env = dict(os.environ, MTM_NOW=NOW_ENV, BTM_LEDGER=str(tmp / "sessions.jsonl"), BTM_GATE_LOG=str(tmp / "gate.jsonl"),
               MTM_USAGE_STORE=str(tmp / "claude_usage.json"), GC_CITY_PATH=str(tmp))
    (tmp / "gate.jsonl").write_text("".join(json.dumps(g) + "\n" for g in GATE) + "lixo\n")
    r = subprocess.run([sys.executable, "-I", str(TOOL), "report", "--json"], capture_output=True, text=True, env=env, timeout=120)
    jj = json.loads(r.stdout)
    check("linhas ilegíveis do ledger (2) e do gate (1) são CONTADAS e não derrubam o relatório",
          r.returncode == 0 and jj["unreadable"] == dict(ledger=2, gate=1), r.stdout[-300:] + r.stderr[-300:])
    for var, what in (("BTM_LEDGER", "ledger de sessões"), ("BTM_GATE_LOG", "log do gate")):       # existe mas não abre (é um diretório): SEM DADO com o erro, não traceback
        e2 = dict(env, **{var: str(tmp)})
        r = subprocess.run([sys.executable, "-I", str(TOOL), "report", "--json"], capture_output=True, text=True, env=e2, timeout=120)
        check(f"{what} que existe e não abre: exit 3, SEM DADO com o erro (sem traceback)",
              r.returncode == 3 and "Traceback" not in r.stderr and f"{what} ilegível" in r.stdout, r.stdout[-200:] + r.stderr[-300:])
    r = subprocess.run([sys.executable, "-I", str(TOOL), "report", "--from", "17/12"], capture_output=True, text=True, env=env, timeout=120)
    check("--from torto: erro de uso (exit 2), não relatório vazio", r.returncode == 2, str(r.returncode))


def test_accounts(tmp):
    print("• contas: ritmo semanal")
    end = NOW + dt.timedelta(days=3.5)                       # meio da janela: 50% decorrido
    accts = [
        account("meio-ok", 40, iso(end)),                    # ritmo 80%  => chega
        account("meio-estoura", 60, iso(end)),               # ritmo 120% => NÃO chega, bate 100% em 2,9 d (= 3,5 d * 100/120 = 70 h)...
        account("teto", 100, iso(NOW + dt.timedelta(days=5))),
        account("sem-pct", None, iso(end)),
        account("sem-fim", 30, None),
        account("fim-torto", 30, "amanhã"),
        account("velha", 20, iso(end), stale=True),
        account("falhou", 20, iso(end), ok=False),
        account("vencida", 90, iso(NOW - dt.timedelta(hours=2))),
        account("recem-aberta", 10, iso(NOW + dt.timedelta(days=6.9))),     # 1,4% da janela: 10% "projetaria" 700%
        account("pct-torto", "muito", iso(end)),
        account("pct-negativo", -5, iso(end)),
        account("pct-nan", float("nan"), iso(end)),
        dict(label="sem-ok", weekly_all=dict(percent=30, resets_at=iso(end))),        # nem `ok` nem `stale` no registro: não dá para dizer que a leitura é boa
        dict(label="semanal-torto", ok=True, stale=False, weekly_all="30%"),
    ]
    p, j = jrun(tmp, SESSIONS, GATE, accts, "--from", "2026-12-17", expect_rc=0)
    if j is None:
        check("saída é JSON", False, p.stdout[-300:] + p.stderr[-300:])
        return
    by = {a["label"]: a for a in j["accounts"]}
    check("meio-ok: ritmo 80, projeção 80, CHEGA", (by["meio-ok"].get("projected_pct"), by["meio-ok"].get("verdict")) == (80.0, "chega"), str(by["meio-ok"]))
    e = by["meio-estoura"]
    check("meio-estoura: projeção 120, NÃO CHEGA", (e.get("projected_pct"), e.get("verdict")) == (120.0, "nao-chega"), str(e))
    check("meio-estoura: 60% em 84 h => 0,714 %/h, faltam 40% => bate 100% em 56 h (antes da renovação, que é em 84 h)",
          e.get("hours_to_cap") == 56.0, str(e))
    check("teto: NO TETO, não 'chega'", by["teto"].get("verdict") == "no-teto", str(by["teto"]))
    for k in ("sem-pct", "sem-fim", "fim-torto", "velha", "falhou", "vencida", "recem-aberta", "pct-torto", "pct-negativo", "pct-nan", "sem-ok", "semanal-torto"):
        check(f"{k}: NÃO MEDIDO (nunca 'chega' por falta de dado)", by[k].get("verdict") == "nao-medido" and by[k].get("projected_pct") is None, str(by[k]))
    check("motivo do não medido vem dito", all(by[k].get("why") for k in ("sem-pct", "sem-fim", "fim-torto", "velha", "falhou", "vencida", "recem-aberta", "pct-torto", "pct-negativo", "pct-nan", "sem-ok", "semanal-torto")), str(by))
    check("sumário: 1 chega, 1 não chega, 1 no teto, 12 não medidas",
          j["accounts_summary"] == dict(chega=1, nao_chega=1, no_teto=1, nao_medido=12), str(j.get("accounts_summary")))
    p, j = jrun(tmp, SESSIONS, GATE, [], "--from", "2026-12-17", store=False, expect_rc=3)
    check("sem store de uso: exit 3, SEM DADO, contas null — e a parte das mergeadas ainda sai",
          p.returncode == 3 and "ausente" in j["sem_dado"][0] and j["accounts"] is None and j["merged"]["coverage"]["merged"] == 4, p.stdout[-300:])
    p = run(tmp, SESSIONS, GATE, [], "--from", "2026-12-17", store="{nao é json", expect_rc=3)
    check("store ilegível: exit 3 e o motivo diz ilegível (não vira 'sem contas')", p.returncode == 3 and "ilegível" in p.stdout, p.stdout[-300:])
    p = run(tmp, SESSIONS, GATE, [], "--from", "2026-12-17", store=json.dumps(dict(accounts="x")), expect_rc=3)
    check("store com `accounts` que não é lista: exit 3, ilegível", p.returncode == 3 and "ilegível" in p.stdout, p.stdout[-300:])
    p, j = jrun(tmp, SESSIONS, GATE, [], "--from", "2026-12-17", expect_rc=3)
    check("store legível com 0 contas: exit 3, SEM DADO (o épico espera as 4; sumário zerado leria 'ninguém acima do ritmo'), contas e sumário null, as mergeadas ainda saem",
          p.returncode == 3 and j is not None and j["accounts"] is None and j["accounts_summary"] is None and any("conta" in s for s in j["sem_dado"])
          and j["merged"]["coverage"]["merged"] == 4, p.stdout[-300:])
    p, j = jrun(tmp, SESSIONS, GATE, [account(None, 30, iso(NOW + dt.timedelta(days=3.5)))], "--from", "2026-12-17", expect_rc=0)
    check("conta sem label: sai como conta-1, o e-mail NÃO vaza no JSON nem no texto",
          j["accounts"][0]["label"] == "conta-1" and "invalid" not in p.stdout, p.stdout[-300:])
    p = run(tmp, SESSIONS, GATE, [account(None, 30, iso(NOW + dt.timedelta(days=3.5)))], "--from", "2026-12-17", expect_rc=0)
    check("o texto também não vaza o e-mail", "invalid" not in p.stdout)


def test_text(tmp):
    print("• texto")
    p = run(tmp, SESSIONS, GATE, [account("meio-ok", 40, iso(NOW + dt.timedelta(days=3.5)))], "--from", "2026-12-17", expect_rc=0)
    check("texto traz tabela por dia e a conta", "2026-12-17" in p.stdout and "meio-ok" in p.stdout, p.stdout[-400:])
    check("texto diz que a métrica é billable e que cache_read vai à parte", "billable" in p.stdout and "cache_read" in p.stdout)


def test_raro():
    print("• selftest travado (ga-63kd31e): casos de borda da janela e das contas")
    if os.environ.get("MTM_NO_RARO"):                         # o filho de um mutante já é julgado por ele em test_mutants
        return
    # vazio (arquivo ausente) -> o python sai com rc 2 e o caso reprova, nunca "passou por não ter o que rodar"; falhou/ilegível (rc != 0, estouro de prazo) -> reprova com a saída
    try:
        r = subprocess.run([sys.executable, "-B", "-I", str(RARO)], capture_output=True, text=True, env=dict(os.environ, MTM_TOOL=str(TOOL)), timeout=300)
    except (OSError, subprocess.TimeoutExpired) as e:
        check("selftest travado (merged-token-meter.raro.selftest.py) roda", False, repr(e))
        return
    check("selftest travado (merged-token-meter.raro.selftest.py) verde contra o script", r.returncode == 0 and " 0 falhas" in r.stdout, r.stdout[-300:] + r.stderr[-300:])


MUTANTS = [
    # (nome, trecho do script, troca) — cada um é um erro plausível; o selftest inteiro roda contra a cópia mutada e tem que REPROVAR
    ("remerge sobrescreve o 1º PASS (o dia anda)", 'if r["bead"] in first_pass:', "if False:"),
    ("billable inclui a leitura de cache", 'return c["inp"] + c["out"] + c["cw5"] + c["cw1"]', 'return c["inp"] + c["out"] + c["cw5"] + c["cw1"] + c["cr"]'),
    ("qualquer sessão atribuída conta como construtor medido", 'measured = bool(p and p["builder_ids"])', "measured = bool(p)"),
    ("total de bead não medida vira o piso", 'if measured else None, cache_read', "if p else None, cache_read"),
    ("média de zero beads vira 0", "return (sum(xs) / len(xs)) if xs else None", "return (sum(xs) / len(xs)) if xs else 0"),
    ("--from ignorado", 'if from_day is not None and m["day"] < from_day:', "if False:"),
    ("--since-days ignorado", 'if cutoff is not None and m["ts"] < cutoff:', "if False:"),
    ("ledger vazio vira 'nada mergeado'", "if rows and runs is not None else None", "if runs is not None else None"),
    ("percentual null vira 0%", 'return nm("percentual semanal ausente (null)")', "pct = 0"),
    ("leitura velha vale", 'if a.get("stale") or a.get("ok") is not True:', "if False:"),
    ("percentual negativo, NaN ou Infinity projetam", "and math.isfinite(pct) and pct >= 0", ""),
    ("percentual negativo projeta", "and pct >= 0", ""),
    ("janela vencida vale", "if end <= now:", "if False:"),
    ("conta no teto vira projeção", "if pct >= 100:", "if False:"),
    ("janela recém aberta projeta", "if frac < MIN_ELAPSED:", "if False:"),
    ("conta sem label vaza o e-mail", 'str(a.get("label") or f"conta-{idx + 1}")', 'str(a.get("label") or a.get("email"))'),
    ("store sem nenhuma conta vale como contagem zerada", "if not accts:", "if False:"),
    # os de baixo são reprovados pelo selftest TRAVADO (ga-63kd31e), onde moram os casos de borda; este selftest sozinho não os alcança
    ("percentual Infinity vira 'no teto'", "and math.isfinite(pct) and pct >= 0", "and pct >= 0"),
    ("weekly_all falso (0, [], \"\", false) lê como ausente", '{} if a.get("weekly_all") is None else a["weekly_all"]', 'a.get("weekly_all") or {}'),
    ("inteiro grande demais para float derruba o relatório", "except OverflowError:", "except ZeroDivisionError:"),
    ("--from valida e joga fora o valor lido (sem normalizar)", "a.from_day = dt.date.fromisoformat(a.from_day).isoformat()", "dt.date.fromisoformat(a.from_day)"),
    ("--from vazio lê como janela não dada", "if a.from_day is not None:", "if a.from_day:"),
    ("--since-days 0, negativo ou não finito vale", "not (math.isfinite(a.since_days) and a.since_days > 0)", "False"),
]


def test_mutants(tmp):
    print("• controles de mutação")
    src = TOOL.read_text()
    for name, old, new in MUTANTS:
        if old not in src:
            check(f"mutante '{name}' aplicável (o trecho existe no script)", False, old)
            continue
        mut = tmp / "mutant.py"
        mut.write_text(src.replace(old, new, 1))
        if not (tmp / "bead-token-meter.py").exists():       # o script carrega o medidor por bead IRMÃO dele: a cópia mutada precisa de um ao lado
            (tmp / "bead-token-meter.py").symlink_to(HERE / "bead-token-meter.py")
        # o mutante roda o selftest INTEIRO contra a cópia; precisa reprovar pelo menos um CASO (rc 1 com "FALHOU"), não só quebrar (traceback, rc 1 sem caso).
        # O que este selftest não alcança, o selftest travado (casos de borda da ga-63kd31e) julga contra a mesma cópia.
        env = dict(os.environ, MTM_TOOL=str(mut), MTM_NO_MUTANTS="1", MTM_NO_RARO="1")
        r = subprocess.run([sys.executable, "-I", str(Path(__file__).resolve())], capture_output=True, text=True, env=env, timeout=300)
        if not (r.returncode == 1 and "FALHOU:" in r.stdout):
            r = subprocess.run([sys.executable, "-B", "-I", str(RARO)], capture_output=True, text=True, env=env, timeout=300)
        check(f"mutante '{name}' reprovado por um caso", r.returncode == 1 and "FALHOU:" in r.stdout, r.stdout[-300:] + r.stderr[-300:])


def main():
    with tempfile.TemporaryDirectory(prefix="mtm-selftest-") as d:
        tmp = Path(d)
        test_merged(tmp)
        test_window(tmp)
        test_third_state(tmp)
        test_accounts(tmp)
        test_text(tmp)
        test_raro()
        if not os.environ.get("MTM_NO_MUTANTS"):
            test_mutants(tmp)
    print(f"\n{N_OK} ok, {len(FAILS)} falhas")
    for f in FAILS:
        print(f"  FALHOU: {f}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
