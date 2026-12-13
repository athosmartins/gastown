#!/usr/bin/env python3
"""pending-restart-age-alarm.selftest.py — selftest do pending-restart-age-alarm.py (ga-ultd2lp.1.1 e .1.2: idade + faixas + nudge/notify + QUEM segura; a medida diária vem em .1.3).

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
W.DELIVERY_LOG = os.path.join(TMP, "story-delivery.log")  # nunca o log real da cidade (85 MB)
W.BD_BIN, W.GC_BIN, W.NOTIFY_BIN, W.STORE, W.CITY = "bd", "gc", "notify", "/wa", "/c"
W.DRY_RUN = False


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
check("plan: mesma faixa já alarmada não repete (a desconhecida tem registro próprio)",
      W.plan_alarms(held, {"alarmed": {"wa-a": 0, "wa-c": 2}, "unknown": {"wa-d": NOW - 60}}, NOW) == [])
again = W.plan_alarms(held, {"alarmed": {"wa-a": 0, "wa-c": 1}, "unknown": {"wa-d": NOW - 60}}, NOW)
check("plan: faixa nova (1 -> 2) alarma de novo, só ela", [i["id"] for i in again] == ["wa-c"], str(again))
check("plan: estado com faixa MAIOR que a atual não alarma", W.plan_alarms(held, {"alarmed": {"wa-a": 3, "wa-c": 3}, "unknown": {"wa-d": NOW}}, NOW) == [])
# idade desconhecida NÃO gasta a faixa >2 h (ga-ultd2lp.1.1, gate 1): "wa-d" avisada como desconhecida, depois com idade legível de 3 h -> alarma a faixa 0
d3 = W.plan_alarms([{"id": "wa-d", "anchor": NOW - 3 * H}], {"alarmed": {}, "unknown": {"wa-d": NOW - 60}}, NOW)
check("plan: desconhecida avisada antes NÃO cala a faixa >2 h quando a idade fica legível", [(i["id"], i["band"], i["unknown"]) for i in d3] == [("wa-d", 0, False)], str(d3))
check("plan: desconhecida avisada há <24 h não repete", W.plan_alarms([{"id": "wa-d", "anchor": None}], {"unknown": {"wa-d": NOW - 23 * H}}, NOW) == [])
check("plan: desconhecida avisada há >=24 h repete", len(W.plan_alarms([{"id": "wa-d", "anchor": None}], {"unknown": {"wa-d": NOW - 24 * H}}, NOW)) == 1)
check("plan: data do último aviso no futuro não cala a desconhecida", len(W.plan_alarms([{"id": "wa-d", "anchor": None}], {"unknown": {"wa-d": NOW + 5 * H}}, NOW)) == 1)
# âncora no futuro: lixo ou relógio torto = DESCONHECIDA (nunca "idade zero" calada); dentro da folga de 300 s é só uma bead recém-chegada
fut = W.plan_alarms([{"id": "wa-f", "anchor": NOW + 86400}], {"alarmed": {}}, NOW)
check("plan: âncora 1 dia no futuro = idade DESCONHECIDA, alarma", [(i["id"], i["unknown"], i["age"]) for i in fut] == [("wa-f", True, None)], str(fut))
check("plan: âncora 60 s no futuro (folga de relógio) = recém-chegada, não alarma", W.plan_alarms([{"id": "wa-f", "anchor": NOW + 60}], {"alarmed": {}}, NOW) == [])
check("plan: âncora 301 s no futuro já é desconhecida", len(W.plan_alarms([{"id": "wa-f", "anchor": NOW + 301}], {"alarmed": {}}, NOW)) == 1)
check("plan: held vazio -> nada", W.plan_alarms([], {"alarmed": {}}, NOW) == [])

# ── reconcile_state ──────────────────────────────────────────────────────────────
st = {"alarmed": {"wa-a": 0, "wa-gone": 1}, "blind": 0}
sent = [{"id": "wa-c", "band": 2, "unknown": False, "age": 30 * H}, {"id": "wa-a", "band": 1, "unknown": False, "age": 7 * H}]
n = W.reconcile_state(st, {"wa-a", "wa-c"}, sent, True, NOW)
check("reconcile: grava a faixa enviada", n["alarmed"] == {"wa-a": 1, "wa-c": 2}, str(n))
check("reconcile: bead que saiu do pending-restart sai do estado (loja legível)", "wa-gone" not in n["alarmed"])
n2 = W.reconcile_state(st, set(), [], False, NOW)
check("reconcile: loja ILEGÍVEL não esquece ninguém", n2["alarmed"] == {"wa-a": 0, "wa-gone": 1}, str(n2))
check("reconcile: não muta o estado de entrada", st["alarmed"] == {"wa-a": 0, "wa-gone": 1})
check("reconcile: nunca BAIXA a faixa", W.reconcile_state({"alarmed": {"wa-a": 3}}, {"wa-a"}, [{"id": "wa-a", "band": 0, "unknown": False}], True, NOW)["alarmed"]["wa-a"] == 3)
nu = W.reconcile_state({"alarmed": {"wa-a": 0}, "unknown": {"wa-gone": 5}}, {"wa-a", "wa-u"}, [{"id": "wa-u", "band": -1, "unknown": True, "age": None}], True, NOW)
check("reconcile: desconhecida enviada vai para 'unknown' com a hora, sem tocar as faixas", nu["unknown"] == {"wa-u": NOW} and nu["alarmed"] == {"wa-a": 0}, str(nu))
check("reconcile: desconhecida que saiu do pending-restart some (loja legível)", "wa-gone" not in nu["unknown"])
nf = W.reconcile_state({"alarmed": {"wa-a": 0}, "unknown": {"wa-gone": 5}}, {"wa-a"}, [], False, NOW)
check("reconcile: loja só em parte legível não esquece ninguém (nem desconhecida)", nf["alarmed"] == {"wa-a": 0} and nf["unknown"] == {"wa-gone": 5}, str(nf))

# ── quem segura: GUARDED_SYMBOL_CONFIRMED > GUARDED > AFFECTED(rodando) ────────────
kv1 = {"GUARDED_SYMBOL_CONFIRMED": "com.whatsapp.clientes-dashboard", "GUARDED": "com.a com.b", "AFFECTED": "com.a com.z"}
check("holders: o confirmado por símbolo vem primeiro", W.holders_from_kv(kv1)[0] == "com.whatsapp.clientes-dashboard", str(W.holders_from_kv(kv1)))
check("holders: sem símbolo, os GUARDED", W.holders_from_kv({"GUARDED_SYMBOL_CONFIRMED": "", "GUARDED": " com.a com.b"}) == ["com.a", "com.b"])
check("holders: sem GUARDED, AFFECTED menos os que nem rodam", W.holders_from_kv({"AFFECTED": "com.a com.z", "AFFECTED_NOT_RUNNING": "com.z"}) == ["com.a"])
check("holders: kv vazio -> [] e kv None -> None (distintos)", W.holders_from_kv({}) == [] and W.holders_from_kv(None) is None)
HOLD = ("Quality gate PASSED and branch fix/x merged to whatsapp_automation/main (sha=%s) (pre_merge_main=%s) — but NOT closing (ga-l7n3v): "
        "daemon verification NEEDS_GUARDED_RESTART — foo\n\nlixo\nVERDICT=NEEDS_GUARDED_RESTART\nGUARDED_SYMBOL_CONFIRMED=com.whatsapp.clientes-dashboard\n"
        "GUARDED=com.a com.b\n[daemon-refresh] GUARDED=com.fake.log\nAFFECTED=com.a\n" % ("a" * 40, "b" * 40))
check("kv_of_comments: só as linhas KEY=VALUE da coluna 0 do ÚLTIMO comentário de hold",
      W.kv_of_comments([{"text": "nota\nGUARDED=com.nao"}, {"text": HOLD}]) ==
      {"VERDICT": "NEEDS_GUARDED_RESTART", "GUARDED_SYMBOL_CONFIRMED": "com.whatsapp.clientes-dashboard", "GUARDED": "com.a com.b", "AFFECTED": "com.a"})
check("kv_of_comments: com dois comentários de hold vale o ÚLTIMO (o gate reavalia)", W.kv_of_comments([{"text": HOLD.replace("com.a com.b", "com.velho")}, {"text": HOLD}])["GUARDED"] == "com.a com.b")
check("kv_of_comments: sem hold -> None (não li), nunca {}; JSON que não é lista -> None",
      W.kv_of_comments([{"text": "oi"}]) is None and W.kv_of_comments({"x": 1}) is None and W.kv_of_comments(None) is None)
REC = "Task reconciler: %s has delivery:pending-restart (daemon verification withheld closure, ga-l7n3v) and the daemons are not proven restarted after the merge (ga-kqdrpdz): %s — NOT closing; checking next candidate.\n"
LOG = ("[x] Task reconciler: wa-jkmaaa has delivery:pending-restart — this sweep already re-checked 6 held bead(s)\n"
       + REC % ("wa-civymy", "hold|com.whatsapp.OLD-daemon: process started 2026-12-11 — still running pre-merge code")
       + REC % ("wa-civymy", "com.whatsapp.procob-api: process started 2026-12-12 — still running pre-merge code"))
why = W.reconciler_why(LOG, "wa-civymy")
check("reconciler_why: a ÚLTIMA linha da bead vence e o motivo vem sem o rabo", why is not None and why.startswith("com.whatsapp.procob-api: process started") and "OLD" not in why and "NOT closing" not in why, str(why))
check("reconciler_why: linha de teto sem motivo, prefixo de outra bead, log vazio/None -> None",
      W.reconciler_why(LOG, "wa-jkmaaa") is None and W.reconciler_why(LOG, "wa-civym") is None and W.reconciler_why("", "wa-civymy") is None and W.reconciler_why(None, "wa-civymy") is None)
check("stale_from_why: separa provados de sem-prova (e tira o prefixo hold|)",
      W.stale_from_why("com.a: process started 1 — still running pre-merge code; com.b: started at epoch 2, git could not compare; hold|com.x: p — still running pre-merge code") == (["com.a", "com.x"], ["com.b"]))
check("stale_from_why: motivo sem daemon, None e vazio -> ([], [])", W.stale_from_why("hold #1 is 'JOB_NOT_INSTALLED', not NEEDS_GUARDED_RESTART — x") == ([], []) and W.stale_from_why(None) == ([], []) == W.stale_from_why(""))
wh = W.who_holds(["com.a", "com.b"], "", "com.whatsapp.frota-dashboard: process started X — still running pre-merge code")
check("who_holds: com prova do reconciler diz 'segura' e cita só o provado", "segura" in wh and "frota-dashboard" in wh and "com.a" not in wh, wh)
wh2 = W.who_holds(["com.a", "com.b"], "", None)
check("who_holds: só a lista do hold NUNCA vira 'segura'", "segura" not in wh2 and "podem já ter reiniciado" in wh2 and "com.a" in wh2, wh2)
check("who_holds: sem nada, diz a razão", "sem comentário de hold do gate" in W.who_holds(None, "sem comentário de hold do gate", None))
wh4 = W.who_holds(["com.a"], "", "hold #1 is 'JOB_NOT_INSTALLED', not NEEDS_GUARDED_RESTART — só manual")
check("who_holds: motivo sem daemon é citado (não é restart)", "JOB_NOT_INSTALLED" in wh4 and "segura" not in wh4, wh4)
wh5 = W.who_holds(None, "", "com.x: could not read; com.y: unknown")
check("who_holds: sem prova de restart não vira 'segura'", "segura" not in wh5 and "com.x" in wh5, wh5)

# ── run_cycle: mundo falso ─────────────────────────────────────────────────────────
class World:
    def __init__(self, **kw):
        self.d = dict(list=(0, "[]"), anchors=(0, "[]"), holds=(0, "[]"), comments=(0, "[]"),
                      nudge=(0, json.dumps({"ok": True, "outcome": "delivered"})), notify=(0, ""))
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
            return None
        if argv[0] == W.GC_BIN and "nudge" in argv:
            return self.d["nudge"]
        if argv[0] == W.NOTIFY_BIN:
            return self.d["notify"]
        return None

    def sent(self):
        return [c for c in self.calls if (c[0] == W.GC_BIN and "nudge" in c) or c[0] == W.NOTIFY_BIN]


def fresh():
    for p in (W.STATE_PATH, W.DELIVERY_LOG):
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
w = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}))
W._run = w
rc = W.run_cycle(NOW)
sent = w.sent()
check("ciclo1: rc 0", rc == 0, str(rc))
check("ciclo1: exatamente 1 nudge e 1 notify (agregados)", len(sent) == 2 and sum(1 for c in sent if "nudge" in c) == 1 and sum(1 for c in sent if c[0] == W.NOTIFY_BIN) == 1, str(sent))
msg = [c for c in sent if "nudge" in c][0]
text = " ".join(msg)
check("ciclo1: o nudge cita as beads velhas e a idade", "wa-a" in text and "wa-c" in text and "30" in text, text[:300])
check("ciclo1: o nudge NÃO cita a bead de 1 h", "wa-b" not in text, text[:300])
check("ciclo1: o nudge cita a faixa", "faixa >2.0 h" in text and "faixa >24.0 h" in text, text[:400])
check("ciclo1: estado grava as faixas enviadas", state()["alarmed"] == {"wa-a": 0, "wa-c": 2}, str(state()))
check("ciclo1: sem hold nos comentários, cada linha diz por que não nomeia daemon", text.count("daemon: sem comentário de hold do gate") == 2, text[:500])
check("ciclo1: sem o log, o texto diz que não leu o motivo do reconciler", "story-delivery.log" in text, text[-400:])
# 1b) hold lido + log do reconciler: o daemon PROVADO aparece como quem segura; o log lido não gera aviso de falta
fresh()
with open(W.DELIVERY_LOG, "w") as f:
    f.write(LOG)
w1b = World(list=beadlist("wa-civymy"), anchors=anchors(**{"wa-civymy": 9 * H}), comments=(0, json.dumps([{"text": HOLD}])))
W._run = w1b
W.run_cycle(NOW)
t1b = " ".join([c for c in w1b.sent() if "nudge" in c][0]) if w1b.sent() else ""
check("ciclo1b: o nudge cita o daemon provado pelo reconciler", "segura (provado pelo reconciler): com.whatsapp.procob-api" in t1b, t1b[:500])
check("ciclo1b: com o log lido, não diz que ele faltou", "story-delivery.log" not in t1b)
# 1c) hold lido, log lido mas sem motivo para a bead: o hold aparece COMO suspeito, nunca como 'segura'
fresh()
with open(W.DELIVERY_LOG, "w") as f:
    f.write(LOG)
w1c = World(list=beadlist("wa-nolog"), anchors=anchors(**{"wa-nolog": 9 * H}), comments=(0, json.dumps([{"text": HOLD}])))
W._run = w1c
W.run_cycle(NOW)
t1c = " ".join([c for c in w1c.sent() if "nudge" in c][0]) if w1c.sent() else ""
check("ciclo1c: sem motivo do reconciler, o hold é citado como suspeito, não como 'segura'", "com.whatsapp.clientes-dashboard" in t1c and "podem já ter reiniciado" in t1c and "segura (provado" not in t1c, t1c[:500])
check("ciclo1c: a consulta de comentários é da bead e usa o store WA", [c for c in w1c.calls if "comments" in c] == [["bd", "-C", "/wa", "comments", "wa-nolog", "--json"]], str(w1c.calls))
# 1d) bd comments falha / não é lista: é "não consegui ler", NUNCA "sem comentário de hold"
for lbl, res in [("rc!=0", (1, "")), ("lixo", (0, "not json")), ("timeout", None), ("objeto, não lista", (0, '{"a":1}'))]:
    fresh()
    wc = World(list=beadlist("wa-c1"), anchors=anchors(**{"wa-c1": 9 * H}), comments=res)
    W._run = wc
    W.run_cycle(NOW)
    tc = " ".join([c for c in wc.sent() if "nudge" in c][0]) if wc.sent() else ""
    check("comments ilegível (%s): alarma e diz 'não consegui ler os comentários'" % lbl, "wa-c1" in tc and "não consegui ler os comentários" in tc and "sem comentário de hold" not in tc, tc[:400])
# 1d2) hold lido que não nomeia daemon nenhum: a linha diz isso, não deixa o campo vazio
fresh()
nohold = HOLD.replace("GUARDED_SYMBOL_CONFIRMED=com.whatsapp.clientes-dashboard\n", "").replace("GUARDED=com.a com.b\n", "").replace("AFFECTED=com.a\n", "")
wn = World(list=beadlist("wa-n1"), anchors=anchors(**{"wa-n1": 9 * H}), comments=(0, json.dumps([{"text": nohold}])))
W._run = wn
W.run_cycle(NOW)
tn1 = " ".join([c for c in wn.sent() if "nudge" in c][0]) if wn.sent() else ""
check("hold sem daemon nomeado: 'o hold não nomeia daemon'", "daemon: o hold não nomeia daemon" in tn1, tn1[:400])
# 1e) mais beads que MAX_DETAIL: a de fora do detalhe diz isso, e o alarme sai inteiro
fresh()
W.MAX_DETAIL = 1
w1e = World(list=beadlist("wa-d1", "wa-d2"), anchors=anchors(**{"wa-d1": 9 * H, "wa-d2": 8 * H}))
W._run = w1e
W.run_cycle(NOW)
t1e = " ".join([c for c in w1e.sent() if "nudge" in c][0]) if w1e.sent() else ""
check("MAX_DETAIL: lê os comentários de 1 bead só; a outra diz 'detalhe não lido nesta rodada'", len([c for c in w1e.calls if "comments" in c]) == 1 and "detalhe não lido nesta rodada" in t1e and "wa-d2" in t1e, t1e[:400])
W.MAX_DETAIL = 12
fresh()
# 2) mesma foto -> silêncio (1 vez por bead por faixa)
w = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}))
W._run = w
W.run_cycle(NOW)  # recria o estado do ciclo 1, que o fresh() acima apagou
w2 = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}))
W._run = w2
W.run_cycle(NOW + 60)
check("ciclo2: mesma situação não repete o alarme", w2.sent() == [], str(w2.sent()))
# 3) o tempo passa: wa-a cruza 6 h -> alarma só ela
w3 = World(list=beadlist("wa-a", "wa-b", "wa-c"), anchors=anchors(**{"wa-a": 3 * H, "wa-b": 1 * H, "wa-c": 30 * H}))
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
check("âncora ilegível: o cabeçalho NÃO afirma 'há mais de 2.0 h' para quem tem idade desconhecida", "há mais de" not in t7 and "DESCONHECIDA" in t7, t7[:300])
check("âncora ilegível: nenhuma faixa é gasta; o aviso fica no registro 'unknown'", state()["alarmed"] == {} and list(state()["unknown"]) == ["wa-x"], str(state()))
check("âncora ilegível: o notify também não afirma '>2.0 h'", all(">2.0 h" not in " ".join(c) for c in w7.sent() if c[0] == W.NOTIFY_BIN), str(w7.sent()))
w7r = World(list=beadlist("wa-x"), anchors=(1, ""), holds=(1, ""))
W._run = w7r
W.run_cycle(NOW + 1207)
check("âncora ilegível: a rodada seguinte (ainda ilegível) não repete", w7r.sent() == [], str(w7r.sent()))
# o caso do gate (ga-9gk84s3): bead de 10 min, bd sql piscou; 3 h depois a idade é legível -> o alarme conhecido sai (a faixa >2 h não foi gasta)
fresh()
wg1 = World(list=beadlist("wa-x"), anchors=(1, ""), holds=(1, ""))
W._run = wg1
W.run_cycle(NOW - 3 * H + 600)  # 10 min depois do rótulo, sql ilegível
wg2 = World(list=beadlist("wa-x"), anchors=anchors(**{"wa-x": 3 * H}))
W._run = wg2
W.run_cycle(NOW)
tg = " ".join([c for c in wg2.sent() if "nudge" in c][0]) if wg2.sent() else ""
check("desconhecida aos 10 min, legível aos 3 h: ALARMA a faixa >2 h (idade 3.0 h)", "wa-x" in tg and "3.0 h" in tg and "DESCONHECIDA" not in tg, tg[:300])
check("desconhecida -> conhecida: estado tem a faixa 0 e guarda o aviso de desconhecida", state()["alarmed"] == {"wa-x": 0} and "wa-x" in state()["unknown"], str(state()))
wg3 = World(list=beadlist("wa-x"), anchors=(1, ""), holds=(1, ""))
W._run = wg3
W.run_cycle(NOW + 1207)
check("conhecida e depois piscou: a desconhecida já avisada não repete em seguida", wg3.sent() == [], str(wg3.sent()))
wg4 = World(list=beadlist("wa-x"), anchors=(1, ""), holds=(1, ""))
W._run = wg4
W.run_cycle(NOW + 24 * H + 1)
check("desconhecida há mais de 24 h sem aviso: repete", len([c for c in wg4.sent() if "nudge" in c]) == 1, str(wg4.sent()))
# mistura: cabeçalho separa conhecida (>2 h) de desconhecida
fresh()
wm = World(list=beadlist("wa-k", "wa-u"), anchors=anchors(**{"wa-k": 5 * H}), holds=(0, "[]"))
W._run = wm
W.run_cycle(NOW)
tm = " ".join([c for c in wm.sent() if "nudge" in c][0]) if wm.sent() else ""
check("mistura: 1 conhecida há mais de 2.0 h e 1 DESCONHECIDA, em frases separadas", "1 bead(s) do WA mergeada(s) esperam restart" in tm and "1 bead(s) com idade DESCONHECIDA" in tm, tm[:400])
tn = [c for c in wm.sent() if c[0] == W.NOTIFY_BIN][0][-1]
check("mistura: o notify separa '>2.0 h: wa-k' de 'DESCONHECIDA: wa-u'", ">2.0 h: wa-k" in tn and "DESCONHECIDA: wa-u" in tn, tn)
# âncora no futuro = desconhecida (não vira idade zero calada)
fresh()
wf = World(list=beadlist("wa-f"), anchors=(0, json.dumps([{"issue_id": "wa-f", "at": iso(-86400)}])))
W._run = wf
W.run_cycle(NOW)
tf = " ".join([c for c in wf.sent() if "nudge" in c][0]) if wf.sent() else ""
check("âncora no futuro: alarma como idade DESCONHECIDA", "wa-f" in tf and "DESCONHECIDA" in tf, tf[:300])
# um canal só ilegível (events ok, comments falhou, e vice-versa) também avisa no log
import contextlib, io
for lbl, kw, want in [("comments", dict(anchors=anchors(**{"wa-a": 3 * H}), holds=(1, "")), "comments ilegível"),
                      ("events", dict(anchors=(1, ""), holds=(0, "[]")), "events ilegível"),
                      ("os dois", dict(anchors=(1, ""), holds=(1, "")), "events e comments ilegível")]:
    fresh()
    W._run = World(list=beadlist("wa-a"), **kw)
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        W.run_cycle(NOW)
    check("WARN quando só %s falha" % lbl, "WARN: " + want in buf.getvalue(), buf.getvalue()[:300])
fresh()
W._run = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), holds=(0, "[]"))
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    W.run_cycle(NOW)
check("sem WARN de âncora quando as duas leituras respondem", "ilegível" not in buf.getvalue(), buf.getvalue()[:300])
# registro sem id legível: o store respondeu só em parte, ninguém é esquecido (a bead alarmada não pode alarmar de novo depois)
fresh()
with open(W.STATE_PATH, "w") as f:
    json.dump({"alarmed": {"wa-a": 0}, "unknown": {"wa-u": NOW}, "blind": 0}, f)
W._run = World(list=(0, json.dumps([{"id": "wa-z"}, {}])), anchors=anchors(**{"wa-z": 1 * H}))
W.run_cycle(NOW + 60)
check("registro sem id legível: estado de quem não apareceu fica intacto", state()["alarmed"] == {"wa-a": 0} and "wa-u" in state()["unknown"], str(state()))
W._run = World(list=(0, json.dumps([{"id": "wa-z"}])), anchors=anchors(**{"wa-z": 1 * H}))
W.run_cycle(NOW + 120)
check("lista inteira legível sem elas: aí sim as que saíram são esquecidas", state()["alarmed"] == {} and state()["unknown"] == {}, str(state()))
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
for badstate in ('{"alarmed": [], "blind": 0}', '{"alarmed": {"wa-a": "x"}, "blind": 0}', '{"alarmed": {}, "blind": "z"}', "[]",
                 '{"alarmed": {}, "unknown": [], "blind": 0}', '{"alarmed": {}, "unknown": {"wa-a": "x"}, "blind": 0}'):
    fresh()
    with open(W.STATE_PATH, "w") as f:
        f.write(badstate)
    wz = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
    W._run = wz
    W.run_cycle(NOW)
    check("estado de forma errada %s: nada enviado" % badstate, wz.sent() == [], str(wz.sent()))

# 12) ids vindos do store entram em SQL: só caracteres de id
fresh()
w12 = World(list=(0, json.dumps([{"id": "wa-ok1", "labels": ["delivery:pending-restart"]}, {"id": "x'; DROP TABLE issues;--", "labels": ["delivery:pending-restart"]}])),
            anchors=anchors(**{"wa-ok1": 3 * H}))
W._run = w12
W.run_cycle(NOW)
sqls = [c[-1] for c in w12.calls if "sql" in c]
check("SQL: id malformado nunca entra na consulta", sqls and all("DROP" not in q and "'; " not in q for q in sqls), str(sqls)[:300])
check("SQL: o id bom entra", any("wa-ok1" in q for q in sqls))
# cada camada de defesa sozinha: _read_held descarta o id ruim, e _ids_sql também (a outra camada não pode mascarar)
W._run = World(list=(0, json.dumps([{"id": "wa-ok1"}, {"id": "x'; DROP"}, {"id": 7}, {}])))
check("_read_held: só ids válidos passam, e diz quantos registros ficaram sem id legível", W._read_held() == (["wa-ok1"], 3), str(W._read_held()))
lst12, ok12 = W._ids_sql(["wa-ok1", "x'; DROP", "wa-ok1", 7, None])
check("_ids_sql: só ids válidos, sem repetição, entre aspas", ok12 == ["wa-ok1"] and lst12 == "'wa-ok1'", "%r %r" % (lst12, ok12))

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

# 16) log do reconciler ilegível (o caminho é um DIRETÓRIO: open() levanta IsADirectoryError): None, e o alarme diz que não leu
fresh()
dl_dir = os.path.join(TMP, "log-is-a-dir")
os.mkdir(dl_dir)
W.DELIVERY_LOG = dl_dir
try:
    open(dl_dir, "rb")
    raised = None
except IsADirectoryError as e:
    raised = e
check("log do reconciler: a leitura realmente falha com IsADirectoryError", raised is not None)
check("log do reconciler ilegível -> None (não '' e não texto inventado)", W._read_log_tail() is None)
W.DELIVERY_LOG = os.path.join(TMP, "nonexistent-dir", "story-delivery.log")
check("log do reconciler ausente -> None", W._read_log_tail() is None)
W.DELIVERY_LOG = dl_dir
w16 = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = w16
W.run_cycle(NOW)
t16 = " ".join([c for c in w16.sent() if "nudge" in c][0]) if w16.sent() else ""
check("log ilegível: o alarme sai e diz que não leu o motivo do reconciler", "story-delivery.log" in t16 and "wa-a" in t16, t16[-300:])
os.rmdir(dl_dir)
W.DELIVERY_LOG = os.path.join(TMP, "story-delivery.log")
with open(W.DELIVERY_LOG, "w") as f:
    pass
check("log do reconciler existe e está vazio -> '' (não None)", W._read_log_tail() == "")
with open(W.DELIVERY_LOG, "w") as f:
    f.write("x" * (W.LOG_TAIL_BYTES + 10) + "\n" + LOG)
check("log maior que o teto: lê só o rabo, e o motivo recente ainda está nele", W.reconciler_why(W._read_log_tail(), "wa-civymy") is not None and len(W._read_log_tail()) <= W.LOG_TAIL_BYTES)
fresh()

# ── processo de verdade: kill-switch e instância única ─────────────────────────────
def spawn(env_extra):
    env = dict(os.environ, PRA_STATE=os.path.join(TMP, "s2.json"), PRA_LOCK=os.path.join(TMP, "l2.lock"),
               PRA_BD=os.path.join(TMP, "nobd"), PRA_GC=os.path.join(TMP, "nogc"), PRA_NOTIFY=os.path.join(TMP, "nonotify"))
    env.update(env_extra)
    return subprocess.run([sys.executable, SCRIPT], capture_output=True, text=True, timeout=60, env=env)
for val, want in [("1", True), ("0", False), ("true", True), ("", True), ("yes", True)]:  # só "0" envia: o erro de digitação cai no lado inerte
    rd = spawn({"PRA_DRY_RUN": val})
    check("PRA_DRY_RUN=%r -> dry_run=%s" % (val, want), ("dry_run=%s" % want) in rd.stdout, rd.stdout[:200])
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
