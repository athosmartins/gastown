#!/usr/bin/env python3
"""pending-restart-age-alarm.selftest.py — selftest do pending-restart-age-alarm.py (ga-ultd2lp.1).

Funções puras em tabela; run_cycle por um mundo falso (a seam `_run`) cujo `bd`/`gc`/`notify` FALHAM de todo jeito; e o
script de verdade como subprocesso (kill-switch e instância única). "Não consegui ler" jamais vira "nenhuma bead presa",
"idade zero" nem "alarme enviado".
Uso:  python3 pending-restart-age-alarm.selftest.py     (rc 0 = verde; PRA_UNDER_TEST=<copia> roda um mutante)
"""
import fcntl, importlib.util, json, os, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("PRA_UNDER_TEST", os.path.join(HERE, "pending-restart-age-alarm.py"))
sys.path.insert(0, HERE)
_spec = importlib.util.spec_from_file_location("pra_under_test", SCRIPT)
W = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(W)

H = 3600
NOW = 1_790_000_000
OK, BAD = [0], []
TMP = tempfile.mkdtemp(prefix="pra-selftest-")
W.STATE_PATH = os.path.join(TMP, "state.json")
W.DAILY_PATH = os.path.join(TMP, "daily.jsonl")
W.DELIVERY_LOG = os.path.join(TMP, "story-delivery.log")
W.BD_BIN, W.GC_BIN, W.NOTIFY_BIN, W.STORE, W.CITY = "bd", "gc", "notify", "/wa", "/c"
W.DRY_RUN, W.METRIC = False, True


def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print("  FAIL %s %s" % (name, extra))


def iso(ago):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - ago))


print("== pending-restart-age-alarm selftest ==")

# ── parse_iso / pick_anchor: ilegível é None, nunca 0 ──────────────────────────────
check("parse_iso Z", W.parse_iso("2026-12-12T20:44:22Z") == 1797108262, str(W.parse_iso("2026-12-12T20:44:22Z")))
check("parse_iso offset -03:00 = mesmo instante", W.parse_iso("2026-12-12T17:44:22-03:00") == W.parse_iso("2026-12-12T20:44:22Z"))
for bad in (None, "", "garbage", 0, "0001-01-01T00:00:00Z", "2026-13-45T00:00:00Z"):
    check("parse_iso(%r) -> None" % (bad,), W.parse_iso(bad) is None)
check("âncora: o evento do rótulo vence o comentário", W.pick_anchor("2026-12-11T06:12:40Z", "2026-12-11T06:13:16Z") == W.parse_iso("2026-12-11T06:12:40Z"))
check("âncora: sem evento, vale o comentário de hold", W.pick_anchor(None, "2026-12-11T06:13:16Z") == W.parse_iso("2026-12-11T06:13:16Z"))
check("âncora: evento ilegível cai no comentário", W.pick_anchor("lixo", "2026-12-11T06:13:16Z") == W.parse_iso("2026-12-11T06:13:16Z"))
check("âncora: nenhuma das duas = None (idade DESCONHECIDA, não zero)", W.pick_anchor(None, None) is None and W.pick_anchor("lixo", "") is None)

# ── band_of: passou de 2 h = ESTRITAMENTE maior ──────────────────────────────────
for age, want in [(0, -1), (2 * H - 1, -1), (2 * H, -1), (2 * H + 1, 0), (6 * H, 0), (6 * H + 1, 1), (24 * H, 1), (24 * H + 1, 2),
                  (72 * H, 2), (72 * H + 1, 3), (900 * H, 3), (-5, -1)]:
    check("band_of(%ds) = %d" % (age, want), W.band_of(age) == want, str(W.band_of(age)))

# ── plan_alarms: 1 vez por bead por faixa; idade desconhecida alarma, não some ──────
held = [{"id": "wa-a", "anchor": NOW - 3 * H}, {"id": "wa-b", "anchor": NOW - 1 * H}, {"id": "wa-c", "anchor": NOW - 30 * H},
        {"id": "wa-d", "anchor": None}]
items = W.plan_alarms(held, {"alarmed": {}}, NOW)
ids = [i["id"] for i in items]
check("plan: <2 h não alarma", "wa-b" not in ids, str(ids))
check("plan: >2 h alarma", "wa-a" in ids and "wa-c" in ids, str(ids))
check("plan: idade desconhecida ALARMA (nunca idade zero)", "wa-d" in ids, str(ids))
d = [i for i in items if i["id"] == "wa-d"][0]
check("plan: idade desconhecida vem marcada e sem número", d["unknown"] is True and d["age"] is None, str(d))
check("plan: faixa da wa-c (30 h) = 2", [i for i in items if i["id"] == "wa-c"][0]["band"] == 2)
check("plan: o mais velho primeiro, o desconhecido por último", ids == ["wa-c", "wa-a", "wa-d"], str(ids))
check("plan: mesma faixa já alarmada não repete",
      W.plan_alarms(held, {"alarmed": {"wa-a": 0, "wa-c": 2, "wa-d": 0}}, NOW) == [])
again = W.plan_alarms(held, {"alarmed": {"wa-a": 0, "wa-c": 1, "wa-d": 0}}, NOW)
check("plan: faixa nova (1 -> 2) alarma de novo, só ela", [i["id"] for i in again] == ["wa-c"], str(again))
check("plan: estado com faixa MAIOR que a atual não alarma", W.plan_alarms(held, {"alarmed": {"wa-a": 3, "wa-c": 3, "wa-d": 3}}, NOW) == [])
check("plan: held vazio -> nada", W.plan_alarms([], {"alarmed": {}}, NOW) == [])

# ── reconcile_state ──────────────────────────────────────────────────────────────
st = {"alarmed": {"wa-a": 0, "wa-gone": 1}, "blind": 0}
sent = [{"id": "wa-c", "band": 2, "unknown": False, "age": 30 * H}, {"id": "wa-a", "band": 1, "unknown": False, "age": 7 * H}]
n = W.reconcile_state(st, {"wa-a", "wa-c"}, sent, True)
check("reconcile: grava a faixa enviada", n["alarmed"] == {"wa-a": 1, "wa-c": 2}, str(n))
check("reconcile: bead que saiu do pending-restart sai do estado (loja legível)", "wa-gone" not in n["alarmed"])
n2 = W.reconcile_state(st, set(), [], False)
check("reconcile: loja ILEGÍVEL não esquece ninguém", n2["alarmed"] == {"wa-a": 0, "wa-gone": 1}, str(n2))
check("reconcile: não muta o estado de entrada", st["alarmed"] == {"wa-a": 0, "wa-gone": 1})
check("reconcile: nunca BAIXA a faixa", W.reconcile_state({"alarmed": {"wa-a": 3}}, {"wa-a"}, [{"id": "wa-a", "band": 0}], True)["alarmed"]["wa-a"] == 3)

# ── quem segura: GUARDED_SYMBOL_CONFIRMED > GUARDED > AFFECTED(rodando) ────────────
kv1 = {"GUARDED_SYMBOL_CONFIRMED": "com.whatsapp.clientes-dashboard", "GUARDED": "com.a com.b", "AFFECTED": "com.a com.z"}
check("holders: o confirmado por símbolo vem primeiro", W.holders_from_kv(kv1)[0] == "com.whatsapp.clientes-dashboard", str(W.holders_from_kv(kv1)))
kv2 = {"GUARDED_SYMBOL_CONFIRMED": "", "GUARDED": " com.a com.b", "AFFECTED": "com.a com.z"}
check("holders: sem símbolo, os GUARDED", W.holders_from_kv(kv2) == ["com.a", "com.b"], str(W.holders_from_kv(kv2)))
kv3 = {"GUARDED": "", "AFFECTED": "com.a com.z", "AFFECTED_NOT_RUNNING": "com.z"}
check("holders: sem GUARDED, AFFECTED menos os que nem rodam", W.holders_from_kv(kv3) == ["com.a"], str(W.holders_from_kv(kv3)))
check("holders: kv vazio -> lista vazia (o texto diz 'não li', não inventa daemon)", W.holders_from_kv({}) == [])
check("holders: kv None (comentário ilegível) -> None, distinto de vazio", W.holders_from_kv(None) is None)

HOLD = ("Quality gate PASSED and branch fix/x merged to whatsapp_automation/main (sha=%s) (pre_merge_main=%s) — but NOT closing (ga-l7n3v): "
        "daemon verification NEEDS_GUARDED_RESTART — foo\n\nlixo\nVERDICT=NEEDS_GUARDED_RESTART\nGUARDED_SYMBOL_CONFIRMED=com.whatsapp.clientes-dashboard\n"
        "[daemon-refresh] GUARDED=com.fake.log\nGUARDED=com.a com.b\nAFFECTED=com.a\n" % ("a" * 40, "b" * 40))
check("kv_of_comments: lê só as linhas KEY=VALUE da coluna 0 do comentário de hold",
      W.kv_of_comments([{"text": "nota qualquer\nGUARDED=com.nao"}, {"text": HOLD}]) ==
      {"VERDICT": "NEEDS_GUARDED_RESTART", "GUARDED_SYMBOL_CONFIRMED": "com.whatsapp.clientes-dashboard", "GUARDED": "com.a com.b", "AFFECTED": "com.a"})
check("kv_of_comments: sem comentário de hold -> None (não li), não {}", W.kv_of_comments([{"text": "oi"}]) is None)
check("kv_of_comments: JSON que não é lista -> None", W.kv_of_comments({"x": 1}) is None and W.kv_of_comments(None) is None)

LOG = ("[2026-12-12 15:41:04] [story-delivery] Task reconciler: wa-jkmaaa has delivery:pending-restart — this sweep already re-checked 6 held bead(s)\n"
       "[2026-12-12 16:11:57] [story-delivery] Task reconciler: wa-civymy has delivery:pending-restart (daemon verification withheld closure, ga-l7n3v) "
       "and the daemons are not proven restarted after the merge (ga-kqdrpdz): hold|com.whatsapp.OLD-daemon: process started 2026-12-11 00:15:01 "
       "(epoch 1797000000) when the runtime checkout was at abc123, which does NOT contain the merge def456 — still running pre-merge code — NOT closing; checking next candidate this sweep.\n"
       "[2026-12-12 17:11:57] [story-delivery] Task reconciler: wa-civymy has delivery:pending-restart (daemon verification withheld closure, ga-l7n3v) "
       "and the daemons are not proven restarted after the merge (ga-kqdrpdz): com.whatsapp.procob-api: process started 2026-12-12 00:15:01 "
       "(epoch 1797000000) when the runtime checkout was at abc123, which does NOT contain the merge def456 — still running pre-merge code — NOT closing; checking next candidate this sweep.\n")
why = W.reconciler_why(LOG, "wa-civymy")
check("reconciler_why: a linha MAIS ANTIGA da bead não vence a última", why is not None and "OLD-daemon" not in why, str(why))
check("reconciler_why: pega a ÚLTIMA linha da bead e o motivo", why is not None and why.startswith("com.whatsapp.procob-api: process started") and "NOT closing" not in why, str(why))
check("reconciler_why: bead só com a linha de teto (sem motivo) -> None", W.reconciler_why(LOG, "wa-jkmaaa") is None)
check("reconciler_why: id de outra bead com prefixo igual não casa", W.reconciler_why(LOG, "wa-civym") is None)
check("reconciler_why: log vazio/None -> None", W.reconciler_why("", "wa-civymy") is None and W.reconciler_why(None, "wa-civymy") is None)

proved, other = W.stale_from_why("com.whatsapp.frota-dashboard: process started 2026-12-08 20:21:53 (epoch 1) when ... — still running pre-merge code; "
                                 "com.whatsapp.referral-outreach: started at epoch 2, git could not compare; hold|com.x: process started ... still running pre-merge code")
check("stale_from_why: separa provados de sem-prova", proved == ["com.whatsapp.frota-dashboard", "com.x"] and other == ["com.whatsapp.referral-outreach"], str((proved, other)))
check("stale_from_why: motivo sem daemon -> ([], [])", W.stale_from_why("hold #1 is 'JOB_NOT_INSTALLED', not NEEDS_GUARDED_RESTART — x") == ([], []))
check("stale_from_why: None/vazio -> ([], [])", W.stale_from_why(None) == ([], []) and W.stale_from_why("") == ([], []))
wh = W.who_holds(["com.a", "com.b"], "", "com.whatsapp.frota-dashboard: process started X — still running pre-merge code")
check("who_holds: com prova do reconciler diz 'segura' e cita só o provado", "segura" in wh and "frota-dashboard" in wh and "com.a" not in wh, wh)
wh2 = W.who_holds(["com.a", "com.b"], "", None)
check("who_holds: só a lista do hold NUNCA vira 'segura'", "segura" not in wh2 and "podem já ter reiniciado" in wh2 and "com.a" in wh2, wh2)
wh3 = W.who_holds(None, "sem comentário de hold do gate", None)
check("who_holds: sem nada, diz a razão", "sem comentário de hold do gate" in wh3, wh3)
wh4 = W.who_holds(["com.a"], "", "hold #1 is 'JOB_NOT_INSTALLED', not NEEDS_GUARDED_RESTART — só manual")
check("who_holds: motivo sem daemon é citado (não é restart)", "JOB_NOT_INSTALLED" in wh4 and "segura" not in wh4, wh4)
wh5 = W.who_holds(None, "", "com.x: could not read; com.y: unknown")
check("who_holds: sem prova de restart não vira 'segura'", "segura" not in wh5 and "com.x" in wh5, wh5)

# ── classify_merged: a medida diária ─────────────────────────────────────────────
M = NOW - 20 * H
def ev(kind, after):  # evento do rótulo, `after` segundos depois do merge
    return (kind, M + after)
def cur(labels=(), status="open", closed_at=None):
    return {"status": status, "closed_at": closed_at, "labels": set(labels)}
for name, evs, c, now, want in [
    ("nunca ficou presa -> no ar", [], cur(), NOW, "on_time"),
    ("presa e solta em 1 h -> no ar em 2 h", [ev("add", 60), ev("rm", 1 * H)], cur(), NOW, "on_time"),
    ("solta em EXATAMENTE 2 h -> no ar (<=)", [ev("add", 60), ev("rm", 2 * H)], cur(), NOW, "on_time"),
    ("solta 2 h + 1 s depois -> atrasada", [ev("add", 60), ev("rm", 2 * H + 1)], cur(), NOW, "late"),
    ("solta em 10 h -> atrasada", [ev("add", 60), ev("rm", 10 * H)], cur(), NOW, "late"),
    ("ainda presa, merge há 20 h -> NÃO no ar", [ev("add", 60)], cur(["delivery:pending-restart"]), NOW, "not_on_air"),
    ("ainda presa, merge há 1 h -> ainda em prazo (fora da conta)", [ev("add", 60)], cur(["delivery:pending-restart"]), M + 1 * H, "open_within_2h"),
    ("ainda presa, merge há EXATAMENTE 2 h -> ainda em prazo", [ev("add", 60)], cur(["delivery:pending-restart"]), M + 2 * H, "open_within_2h"),
    ("ainda presa, merge há 2 h + 1 s -> não no ar", [ev("add", 60)], cur(["delivery:pending-restart"]), M + 2 * H + 1, "not_on_air"),
    ("presa, fechada à mão sem tirar o rótulo, em 1 h -> no ar", [ev("add", 60)], cur(status="closed", closed_at=iso(19 * H)), NOW, "on_time"),
    ("presa, fechada sem closed_at legível -> desconhecida", [ev("add", 60)], cur(status="closed", closed_at=None), NOW, "unknown"),
    ("delivery:partial -> não no ar (passou de 2 h)", [], cur(["delivery:partial"]), NOW, "not_on_air"),
    ("delivery:pending-vm -> não no ar (passou de 2 h)", [], cur(["delivery:pending-vm"]), NOW, "not_on_air"),
    ("delivery:partial com merge há 1 h -> em prazo", [], cur(["delivery:partial"]), M + 1 * H, "open_within_2h"),
    ("delivery:partial com merge há EXATAMENTE 2 h -> ainda em prazo", [], cur(["delivery:partial"]), M + 2 * H, "open_within_2h"),
    ("delivery:partial com merge há 2 h + 1 s -> não no ar", [], cur(["delivery:partial"]), M + 2 * H + 1, "not_on_air"),
    ("close-retry-exhausted: código no ar, só o fecho falha -> à parte", [], cur(["delivery:close-retry-exhausted"]), NOW, "close_retry_exhausted"),
    ("close-retry-exhausted + presa -> à parte (o rótulo de fecho manda)", [ev("add", 60)], cur(["delivery:close-retry-exhausted", "delivery:pending-restart"]), NOW, "close_retry_exhausted"),
    ("estado atual ilegível (None) -> desconhecida, NUNCA no ar", [], None, NOW, "unknown"),
    ("evento de ANTES do merge não conta (merge anterior da mesma bead)", [("add", M - 5 * H), ("rm", M - 4 * H)], cur(), NOW, "on_time"),
    ("add de ANTES do merge sem rm, rótulo já fora -> no ar (o add não é desta entrega)", [("add", M - 5 * H)], cur(), NOW, "on_time"),
    ("rótulo ligado e NENHUM evento na tabela -> ainda presa (o rótulo manda)", [], cur(["delivery:pending-restart"]), NOW, "not_on_air"),
    ("rótulo ligado, sem evento, merge há 1 h -> em prazo", [], cur(["delivery:pending-restart"]), M + 1 * H, "open_within_2h"),
    ("rótulo ligado, sem evento, bead fechada há 1 h do merge -> no ar", [], cur(["delivery:pending-restart"], status="closed", closed_at=iso(19 * H)), NOW, "on_time"),
]:
    got = W.classify_merged(M, evs, c, now)
    check("classify: " + name, got == want, "got %r" % (got,))

# ── day_metric ────────────────────────────────────────────────────────────────────
merged = {"wa-1": M, "wa-2": M, "wa-3": M, "wa-4": M, "wa-5": M, "wa-6": M}
evs_by = {"wa-2": [ev("add", 60), ev("rm", 1 * H)], "wa-3": [ev("add", 60), ev("rm", 10 * H)], "wa-4": [ev("add", 60)]}
cur_by = {"wa-1": cur(), "wa-2": cur(), "wa-3": cur(), "wa-4": cur(["delivery:pending-restart"]), "wa-5": cur(["delivery:close-retry-exhausted"]), "wa-6": None}
dm = W.day_metric("2026-12-11", merged, evs_by, cur_by, NOW)
check("day_metric: contagens", dm["merged"] == 6 and dm["on_time"] == 2 and dm["late"] == 1 and dm["not_on_air"] == 1 and
      dm["close_retry_exhausted"] == 1 and dm["unknown"] == 1 and dm["open_within_2h"] == 0, json.dumps(dm, sort_keys=True))
check("day_metric: taxa = no ar / (no ar + atrasada + não no ar) — fecho e desconhecida ficam fora", dm["rate_pct"] == 50.0, str(dm.get("rate_pct")))
check("day_metric: meta >=95 -> False aqui", dm["meta_ok"] is False)
dm2 = W.day_metric("2026-12-11", {"wa-1": M}, {}, {"wa-1": cur()}, NOW)
check("day_metric: 1 de 1 no ar = 100% e meta_ok", dm2["rate_pct"] == 100.0 and dm2["meta_ok"] is True)
dm3 = W.day_metric("2026-12-11", {"wa-5": M}, {}, {"wa-5": cur(["delivery:close-retry-exhausted"])}, NOW)
check("day_metric: sem denominador -> rate None e meta_ok None (não 0%, não 100%)", dm3["rate_pct"] is None and dm3["meta_ok"] is None, str(dm3))
dm4 = W.day_metric("2026-12-11", {}, {}, {}, NOW)
check("day_metric: dia sem merge -> merged 0, rate None", dm4["merged"] == 0 and dm4["rate_pct"] is None)
exact95 = dict(("wa-%d" % i, M) for i in range(20))
cur95 = dict(("wa-%d" % i, cur()) for i in range(20))
evs95 = {"wa-0": [ev("add", 60), ev("rm", 10 * H)]}
check("day_metric: 19/20 = 95% -> meta_ok (>=)", W.day_metric("d", exact95, evs95, cur95, NOW)["meta_ok"] is True)

# ── local_day_bounds ───────────────────────────────────────────────────────────────
s, e = W.local_day_bounds(NOW)
check("local_day_bounds: 24 h entre início e fim (ou 23/25 em troca de horário)", 23 * H <= (W.parse_iso(e) - W.parse_iso(s)) <= 25 * H, "%s %s" % (s, e))
check("local_day_bounds: NOW cai dentro", W.parse_iso(s) <= NOW < W.parse_iso(e))

# ── run_cycle: mundo falso ─────────────────────────────────────────────────────────
class World:
    def __init__(self, **kw):
        self.d = dict(list=(0, "[]"), anchors=(0, "[]"), holds=(0, "[]"), merges=(0, "[]"), mevents=(0, "[]"), missues=(0, "[]"),
                      mlabels=(0, "[]"), comments=(0, "[]"), nudge=(0, json.dumps({"ok": True, "outcome": "delivered"})), notify=(0, ""))
        self.d.update(kw)
        self.calls = []

    def __call__(self, argv, timeout):
        self.calls.append(argv)
        j = " ".join(argv)
        if argv[0] == W.BD_BIN and "list" in argv:
            return self.d["list"]
        if argv[0] == W.BD_BIN and "comments" in argv:
            return self.d["comments"]
        if argv[0] == W.BD_BIN and "sql" in argv:
            q = argv[-1]
            if "FROM events" in q and "MAX(created_at)" in q:
                return self.d["anchors"]
            if "FROM comments" in q and "NOT closing" in q:
                return self.d["holds"]
            if "FROM comments" in q and "merged to" in q:
                return self.d["merges"]
            if "FROM events" in q:
                return self.d["mevents"]
            if "FROM issues" in q:
                return self.d["missues"]
            if "FROM labels" in q:
                return self.d["mlabels"]
            return None
        if argv[0] == W.GC_BIN and "nudge" in argv:
            return self.d["nudge"]
        if argv[0] == W.NOTIFY_BIN:
            return self.d["notify"]
        return None

    def sent(self):
        return [c for c in self.calls if (c[0] == W.GC_BIN and "nudge" in c) or c[0] == W.NOTIFY_BIN]


def fresh():
    for p in (W.STATE_PATH, W.DAILY_PATH, W.DELIVERY_LOG):
        for q in (p, p + ".corrupt", p + ".tmp"):
            if os.path.exists(q):
                os.remove(q)


def beadlist(*ids):
    return (0, json.dumps([{"id": i, "status": "open", "labels": ["delivery:pending-restart", "gate:passed"]} for i in ids]))


def anchors(**by):
    return (0, json.dumps([{"issue_id": k, "at": iso(v)} for k, v in by.items()]))


def state():
    with open(W.STATE_PATH) as f:
        return json.load(f)


# 1) duas presas há >2 h -> UM nudge + UM notify, estado grava as faixas
fresh()
w = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}),
          comments=(0, json.dumps([{"text": HOLD, "created_at": iso(3 * H)}])))
W._run = w
rc = W.run_cycle(NOW)
sent = w.sent()
check("ciclo1: rc 0", rc == 0, str(rc))
check("ciclo1: exatamente 1 nudge e 1 notify (agregados)", len(sent) == 2 and sum(1 for c in sent if "nudge" in c) == 1 and sum(1 for c in sent if c[0] == W.NOTIFY_BIN) == 1, str(sent))
msg = [c for c in sent if "nudge" in c][0]
text = " ".join(msg)
check("ciclo1: o nudge cita as beads velhas e a idade", "wa-a" in text and "wa-c" in text and "30" in text, text[:300])
check("ciclo1: o nudge NÃO cita a bead de 1 h", "wa-b" not in text, text[:300])
check("ciclo1: sem log do reconciler, cita o hold COMO suspeito (não como 'segura')", "com.whatsapp.clientes-dashboard" in text and "podem já ter reiniciado" in text and "segura (provado" not in text, text[:500])
check("ciclo1: sem o log, o texto diz que não leu o motivo do reconciler", "story-delivery.log" in text, text[-400:])
check("ciclo1: estado grava as faixas enviadas", state()["alarmed"] == {"wa-a": 0, "wa-c": 2}, str(state()))
# 1b) com o log do reconciler: o daemon PROVADO aparece como quem segura
fresh()
with open(W.DELIVERY_LOG, "w") as f:
    f.write(LOG)
w1b = World(list=beadlist("wa-civymy"), anchors=anchors(**{"wa-civymy": 9 * H}), comments=(0, json.dumps([{"text": HOLD, "created_at": iso(9 * H)}])))
W._run = w1b
W.run_cycle(NOW)
t1b = " ".join([c for c in w1b.sent() if "nudge" in c][0]) if w1b.sent() else ""
check("ciclo1b: o nudge cita o daemon provado pelo reconciler", "segura (provado pelo reconciler): com.whatsapp.procob-api" in t1b, t1b[:500])
check("ciclo1b: com o log lido, não diz que ele faltou", "story-delivery.log" not in t1b)
fresh()
# 2) mesma foto -> silêncio (1 vez por bead por faixa)
w = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}),
          comments=(0, json.dumps([{"text": HOLD, "created_at": iso(3 * H)}])))
W._run = w
W.run_cycle(NOW)  # recria o estado do ciclo 1, que o fresh() acima apagou
w2 = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}),
           comments=(0, json.dumps([{"text": HOLD, "created_at": iso(3 * H)}])))
W._run = w2
W.run_cycle(NOW + 60)
check("ciclo2: mesma situação não repete o alarme", w2.sent() == [], str(w2.sent()))
# 3) o tempo passa: wa-a cruza 6 h -> alarma só ela
w3 = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}),
           comments=(0, json.dumps([{"text": HOLD, "created_at": iso(3 * H)}])))
W._run = w3
W.run_cycle(NOW + 4 * H)
t3 = " ".join([c for c in w3.sent() if "nudge" in c][0]) if w3.sent() else ""
check("ciclo3: wa-a (7 h) e wa-b (5 h) cruzaram faixa; wa-c não repete", "wa-a" in t3 and "wa-b" in t3 and "wa-c" not in t3, t3[:300])
# 4) bead sumiu do pending-restart -> sai do estado
w4 = World(list=(0, "[]"))
W._run = w4
rc = W.run_cycle(NOW + 5 * H)
check("ciclo4: lista legível e vazia -> rc 0, nada enviado, estado limpo", rc == 0 and w4.sent() == [] and state()["alarmed"] == {}, str(state()))

# 5) bd list FALHA / lixo / timeout -> nada é "nenhuma presa": rc 1, nada enviado, estado intacto
for label, res in [("rc!=0", (1, "")), ("lixo", (0, "not json")), ("None (timeout)", None), ("objeto, não lista", (0, '{"a":1}'))]:
    fresh()
    with open(W.STATE_PATH, "w") as f:
        json.dump({"alarmed": {"wa-a": 0}, "blind": 0}, f)
    wb = World(list=res)
    W._run = wb
    rc = W.run_cycle(NOW)
    check("loja ilegível (%s): rc 1" % label, rc == 1, str(rc))
    check("loja ilegível (%s): estado preserva quem já foi alarmado" % label, state()["alarmed"] == {"wa-a": 0}, str(state()))
    check("loja ilegível (%s): nada enviado (1ª e 2ª falha)" % label, wb.sent() == [], str(wb.sent()))
# 6) 3 falhas seguidas -> UM aviso de "detector cego"; a 4ª não repete
fresh()
msgs = []
for i in range(4):
    wb = World(list=(1, ""))
    W._run = wb
    W.run_cycle(NOW + i * 60)
    msgs.append(len([c for c in wb.sent() if "nudge" in c]))
check("detector cego: avisa na 3ª falha seguida, uma vez só", msgs == [0, 0, 1, 0], str(msgs))
wb = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = wb
W.run_cycle(NOW + 400)
check("detector cego: leitura boa zera o contador", state()["blind"] == 0, str(state()))

# 6b) dry-run com o store ilegível: nem o contador de rodadas cegas é gravado
fresh()
W.DRY_RUN = True
for i in range(4):
    wd = World(list=(1, ""))
    W._run = wd
    W.run_cycle(NOW + i * 60)
    check("dry-run cego %d: nada enviado" % i, wd.sent() == [], str(wd.sent()))
W.DRY_RUN = False
check("dry-run cego: estado não gravado", not os.path.exists(W.STATE_PATH))

# 7) âncora ilegível (sql falha) -> alarma como "idade desconhecida", nunca "recente"
fresh()
w7 = World(list=beadlist("wa-x"), anchors=(1, ""), holds=(1, ""))
W._run = w7
W.run_cycle(NOW)
t7 = " ".join([c for c in w7.sent() if "nudge" in c][0]) if w7.sent() else ""
check("âncora ilegível: alarma", t7 != "", str(w7.sent()))
check("âncora ilegível: o texto diz idade DESCONHECIDA", "desconhecida" in t7.lower() and "wa-x" in t7, t7[:300])
check("âncora ilegível: estado marca a bead (não repete a cada rodada)", state()["alarmed"] == {"wa-x": 0}, str(state()))
# âncora só pelo comentário de hold
fresh()
w7b = World(list=beadlist("wa-y"), anchors=(0, "[]"), holds=(0, json.dumps([{"issue_id": "wa-y", "at": iso(5 * H)}])))
W._run = w7b
W.run_cycle(NOW)
t7b = " ".join([c for c in w7b.sent() if "nudge" in c][0]) if w7b.sent() else ""
check("âncora pelo comentário de hold: idade conhecida (5 h), não 'desconhecida'", "wa-y" in t7b and "desconhecida" not in t7b.lower() and "5" in t7b, t7b[:300])

# 8) os dois canais falham -> NÃO marca como alarmado (a próxima rodada tenta de novo)
fresh()
w8 = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), nudge=(1, ""), notify=(1, ""))
W._run = w8
rc = W.run_cycle(NOW)
check("canais falham: estado NÃO marca a bead", state()["alarmed"] == {}, str(state()))
w8b = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = w8b
W.run_cycle(NOW + 60)
check("canais falham: a rodada seguinte tenta de novo e marca", len(w8b.sent()) == 2 and state()["alarmed"] == {"wa-a": 0}, str(w8b.sent()))
# só o notify falha -> o nudge basta
fresh()
w8c = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), notify=(1, ""))
W._run = w8c
W.run_cycle(NOW)
check("só o notify falha: marca (o nudge entregou)", state()["alarmed"] == {"wa-a": 0}, str(state()))
# nudge com resposta ilegível conta como NÃO entregue
fresh()
w8d = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), nudge=(0, "ok"), notify=(1, ""))
W._run = w8d
W.run_cycle(NOW)
check("nudge ilegível + notify falho: não marca", state()["alarmed"] == {}, str(state()))

# 9) dry-run: não envia, não grava estado de alarme
fresh()
W.DRY_RUN = True
w9 = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = w9
W.run_cycle(NOW)
W.DRY_RUN = False
check("dry-run: nada enviado", w9.sent() == [], str(w9.sent()))
check("dry-run: estado de alarme não gravado", not os.path.exists(W.STATE_PATH))

# 10) estado corrompido: põe de lado, nada enviado nesta rodada, a próxima recomeça limpa
fresh()
with open(W.STATE_PATH, "w") as f:
    f.write("{lixo")
w10 = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = w10
W.run_cycle(NOW)
check("estado corrompido: nada enviado", w10.sent() == [], str(w10.sent()))
check("estado corrompido: arquivo posto de lado", os.path.exists(W.STATE_PATH + ".corrupt") and not os.path.exists(W.STATE_PATH))
w10b = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = w10b
W.run_cycle(NOW + 60)
check("estado corrompido: a rodada seguinte alarma normalmente", len(w10b.sent()) == 2)
# estado com forma errada também é "ilegível"
for badstate in ('{"alarmed": [], "blind": 0}', '{"alarmed": {"wa-a": "x"}, "blind": 0}', '{"alarmed": {}, "blind": "z"}', "[]"):
    fresh()
    with open(W.STATE_PATH, "w") as f:
        f.write(badstate)
    wz = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
    W._run = wz
    W.run_cycle(NOW)
    check("estado de forma errada %s: nada enviado" % badstate, wz.sent() == [], str(wz.sent()))

# 11) a medida diária: grava 1 linha por dia, atualiza (não duplica), e não escreve ZERO quando a leitura falhou
fresh()
mrg = (0, json.dumps([{"issue_id": "wa-1", "at": iso(2 * H)}, {"issue_id": "wa-2", "at": iso(2 * H)}]))
mev = (0, json.dumps([{"issue_id": "wa-2", "comment": "Added label: delivery:pending-restart", "created_at": iso(2 * H - 60)}]))
miss = (0, json.dumps([{"id": "wa-1", "status": "closed", "closed_at": iso(1 * H)}, {"id": "wa-2", "status": "open", "closed_at": None}]))
mlab = (0, json.dumps([{"issue_id": "wa-2", "label": "delivery:pending-restart"}]))
w11 = World(list=(0, "[]"), merges=mrg, mevents=mev, missues=miss, mlabels=mlab)
W._run = w11
W.run_cycle(NOW)
rows = [json.loads(l) for l in open(W.DAILY_PATH)]
today = time.strftime("%Y-%m-%d", time.localtime(NOW))
tr = [r for r in rows if r["day"] == today]
check("medida: 1 linha para hoje", len(tr) == 1, str(rows))
check("medida: contagem (wa-1 no ar, wa-2 presa ainda em prazo)", tr and tr[0]["merged"] == 2 and tr[0]["on_time"] == 1 and tr[0]["open_within_2h"] == 1, str(tr))
W._run = World(list=(0, "[]"), merges=mrg, mevents=mev, missues=miss, mlabels=mlab)
W.run_cycle(NOW + 120)
rows = [json.loads(l) for l in open(W.DAILY_PATH)]
check("medida: segunda rodada atualiza a linha do dia, não duplica", len([r for r in rows if r["day"] == today]) == 1, str(rows))
before = open(W.DAILY_PATH).read()
W._run = World(list=(0, "[]"), merges=(1, ""), mevents=(1, ""), missues=(1, ""), mlabels=(1, ""))
W.run_cycle(NOW + 240)
check("medida: leitura dos merges FALHOU -> o arquivo não muda (nunca grava '0 merges')", open(W.DAILY_PATH).read() == before)
W._run = World(list=(0, "[]"), merges=mrg, mevents=(1, ""), missues=miss, mlabels=mlab)
W.run_cycle(NOW + 300)
rows = [json.loads(l) for l in open(W.DAILY_PATH)]
check("medida: eventos ilegíveis -> não grava linha 'no ar' inventada (arquivo intocado)", open(W.DAILY_PATH).read() == before, str(rows))
W.METRIC = False
W._run = World(list=(0, "[]"), merges=mrg, mevents=mev, missues=miss, mlabels=mlab)
os.remove(W.DAILY_PATH)
W.run_cycle(NOW + 360)
check("medida: PRA_METRIC=0 não escreve", not os.path.exists(W.DAILY_PATH))
W.METRIC = True
# medida roda mesmo em dry-run (é só leitura + arquivo de medida)
fresh()
W.DRY_RUN = True
W._run = World(list=(0, "[]"), merges=mrg, mevents=mev, missues=miss, mlabels=mlab)
W.run_cycle(NOW)
W.DRY_RUN = False
check("medida: dry-run ainda grava a medida (não alarma, só mede)", os.path.exists(W.DAILY_PATH))

# 12) ids vindos do store entram em SQL: só caracteres de id
fresh()
w12 = World(list=(0, json.dumps([{"id": "wa-ok1", "labels": ["delivery:pending-restart"]}, {"id": "x'; DROP TABLE issues;--", "labels": ["delivery:pending-restart"]}])),
            anchors=anchors(**{"wa-ok1": 3 * H}))
W._run = w12
W.run_cycle(NOW)
sqls = [c[-1] for c in w12.calls if "sql" in c]
check("SQL: id malformado nunca entra na consulta", sqls and all("DROP" not in q and "'; " not in q for q in sqls), str(sqls)[:300])
check("SQL: o id bom entra", any("wa-ok1" in q for q in sqls))

# 13) rótulo ausente em bead listada: bd omite 'labels' = nenhum rótulo; a lista é filtrada por --label, então a bead entra mesmo assim
fresh()
w13 = World(list=(0, json.dumps([{"id": "wa-nol"}])), anchors=anchors(**{"wa-nol": 3 * H}))
W._run = w13
W.run_cycle(NOW)
check("bead sem chave labels (veio do filtro --label) ainda é considerada", state()["alarmed"] == {"wa-nol": 0}, str(state()))

# 14) a consulta do store usa --limit 0 e o rótulo certo (sem --limit 0 o bd trunca em 50 sem avisar)
lc = [c for c in w13.calls if c[0] == W.BD_BIN and "list" in c][0]
check("bd list leva --limit 0", "--limit" in lc and lc[lc.index("--limit") + 1] == "0", str(lc))
check("bd list filtra delivery:pending-restart", "delivery:pending-restart" in lc, str(lc))
check("bd list usa -C do store WA", lc[:3] == ["bd", "-C", "/wa"], str(lc))

# 15) arquivos ilegíveis (o caminho é um DIRETÓRIO: open() levanta IsADirectoryError, como um arquivo sem permissão): estado inerte
fresh()
dl_dir = os.path.join(TMP, "log-is-a-dir")
os.mkdir(dl_dir)
W.DELIVERY_LOG = dl_dir
try:
    open(dl_dir, "rb")
    raised = None
except IsADirectoryError as e:  # a falha injetada é de verdade: o open() do script levanta ESTE erro nesse caminho
    raised = e
check("log do reconciler: a leitura realmente falha com IsADirectoryError", raised is not None)
check("log do reconciler ilegível -> None (não '' e não texto inventado)", W._read_log_tail() is None)
W.DELIVERY_LOG = os.path.join(TMP, "nonexistent-dir", "story-delivery.log")
check("log do reconciler em caminho inexistente -> None", W._read_log_tail() is None)
W.DELIVERY_LOG = dl_dir
w15 = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = w15
W.run_cycle(NOW)
t15 = " ".join([c for c in w15.sent() if "nudge" in c][0]) if w15.sent() else ""
check("log ilegível: o alarme sai e diz que não leu o motivo do reconciler", "story-delivery.log" in t15 and "wa-a" in t15, t15[-300:])
os.rmdir(dl_dir)
W.DELIVERY_LOG = os.path.join(TMP, "story-delivery.log")

st_dir = os.path.join(TMP, "state-is-a-dir")
os.mkdir(st_dir)
W.STATE_PATH = st_dir
try:
    open(st_dir)
    raised = None
except IsADirectoryError as e:
    raised = e
check("estado: a leitura realmente falha com IsADirectoryError", raised is not None)
check("estado ilegível (caminho é diretório) -> None", W._load_state() is None)
w15b = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = w15b
rc15 = W.run_cycle(NOW)
check("estado ilegível: nada enviado nesta rodada", w15b.sent() == [], str(w15b.sent()))
for q in (st_dir, st_dir + ".corrupt"):
    if os.path.isdir(q):
        os.rmdir(q)
W.STATE_PATH = os.path.join(TMP, "state.json")

dy_dir = os.path.join(TMP, "daily-is-a-dir")
os.mkdir(dy_dir)
W.DAILY_PATH = dy_dir
try:
    open(dy_dir)
    raised = None
except IsADirectoryError as e:
    raised = e
check("medida: a leitura do arquivo diário realmente falha com IsADirectoryError", raised is not None)
check("medida: arquivo diário ilegível -> a linha NÃO é gravada (não apaga o histórico)", W._upsert_daily({"day": "2026-12-12", "merged": 1}) is False)
os.rmdir(dy_dir)
W.DAILY_PATH = os.path.join(TMP, "daily.jsonl")

# ── processo de verdade: kill-switch e instância única ─────────────────────────────
def spawn(env_extra):
    env = dict(os.environ, PRA_STATE=os.path.join(TMP, "s2.json"), PRA_DAILY=os.path.join(TMP, "d2.jsonl"), PRA_LOCK=os.path.join(TMP, "l2.lock"),
               PRA_BD=os.path.join(TMP, "nobd"), PRA_GC=os.path.join(TMP, "nogc"), PRA_NOTIFY=os.path.join(TMP, "nonotify"))
    env.update(env_extra)
    return subprocess.run([sys.executable, SCRIPT], capture_output=True, text=True, timeout=60, env=env)
r = spawn({"PRA_ENABLED": "0"})
check("kill-switch PRA_ENABLED=0: rc 0 e diz no log", r.returncode == 0 and "kill-switch" in r.stdout, r.stdout + r.stderr)
check("kill-switch: loga 'start' primeiro (batimento)", r.stdout.lstrip().startswith("[pending-restart-alarm] start"), r.stdout[:200])
lockp = os.path.join(TMP, "l2.lock")
lf = open(lockp, "w")
fcntl.flock(lf, fcntl.LOCK_EX | fcntl.LOCK_NB)
r = spawn({})
check("instância única: com o lock tomado sai com rc 0 sem rodar", r.returncode == 0 and "outra instância" in r.stdout, r.stdout + r.stderr)
fcntl.flock(lf, fcntl.LOCK_UN)
lf.close()
r = spawn({})  # bd inexistente: a loja é ilegível -> rc 1, jamais "nenhuma presa"
check("bd inexistente: rc 1 e nenhuma linha ALERT", r.returncode == 1 and "ALERT" not in r.stdout, "rc=%s %s" % (r.returncode, r.stdout + r.stderr))

print("OK=%d FAIL=%d" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
