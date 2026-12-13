#!/usr/bin/env python3
"""pending-restart-age-alarm.selftest.py — selftest do pending-restart-age-alarm.py (ga-ultd2lp.1.1, .1.2 e .1.3: idade + faixas + nudge/notify + QUEM segura + a medida diária "no ar em <= 2 h").

Funções puras em tabela; run_cycle por um mundo falso (a seam `_run`) cujo `bd`/`gc`/`notify` FALHAM de todo jeito; e o
script de verdade como subprocesso (kill-switch e instância única). "Não consegui ler" jamais vira "nenhuma bead presa",
"idade zero" nem "alarme enviado". A resposta do nudge cláusula a cláusula e o aviso cego que não sai (ga-v0r8pbl) estão aqui; o estado que NÃO
grava (o alarme não repete a cada rodada) fica em pending-restart-age-alarm.savefail.selftest.py.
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
W.DAILY_PATH = os.path.join(TMP, "daily.jsonl")  # nunca o arquivo diário real da cidade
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
wh6 = W.who_holds(["com.a", "com.b"], "", None, True)
check("who_holds: log ilegível diz 'log do reconciler ilegível' e nunca 'não registrou motivo' (ga-c76afs9)",
      "log do reconciler ilegível" in wh6 and "não registrou motivo" not in wh6 and "segura" not in wh6 and "com.a" in wh6 and "podem já ter reiniciado" in wh6, wh6)
wh7 = W.who_holds(None, "sem comentário de hold do gate", None, True)
check("who_holds: sem hold e com o log ilegível, a linha diz a razão do hold E que o log não foi lido", "sem comentário de hold do gate" in wh7 and "log do reconciler ilegível" in wh7, wh7)
check("who_holds: log LIDO (o padrão e o False explícito) nunca diz 'ilegível'",
      "ilegível" not in wh2 and "ilegível" not in W.who_holds(None, "sem comentário de hold do gate", None) and "ilegível" not in W.who_holds(None, "x", None, False))
check("who_holds: log lido sem motivo da bead diz o trecho lido, não que o reconciler nunca registrou", "o reconciler não registrou motivo nos últimos 4 MB do log" in wh2, wh2)
check("who_holds: o texto exato do log ilegível, com hold e sem hold",
      wh6 == "log do reconciler ilegível; nomeados no hold do merge (podem já ter reiniciado): com.a, com.b" and wh7 == "daemon: sem comentário de hold do gate; log do reconciler ilegível", wh6 + " | " + wh7)
check("who_holds: o texto exato do log lido sem motivo da bead", wh2 == "o reconciler não registrou motivo nos últimos 4 MB do log; nomeados no hold do merge (podem já ter reiniciado): com.a, com.b", wh2)
_tail0 = W.LOG_TAIL_BYTES
W.LOG_TAIL_BYTES = 512 * 1024  # o recorte do texto tem de seguir a janela que _read_log_tail de fato lê, não um "4 MB" escrito à mão
try:
    wh8 = W.who_holds(["com.a"], "", None)
finally:
    W.LOG_TAIL_BYTES = _tail0
check("who_holds: o recorte do texto acompanha LOG_TAIL_BYTES (0.5 MB, não '4 MB' fixo)", "nos últimos 0.5 MB do log" in wh8 and "4 MB" not in wh8, wh8)

# ── classify_merged: a medida diária ─────────────────────────────────────────────
# "No ar" exige PROVA de entrega (bead fechada). Bead aberta sem rótulo conhecido NÃO é prova (gate ga-3c4pezp: wa-zyl168 aberta há 6,6 h, delivery:failed,
# contada como no ar). O status é SEMPRE explícito nas fixtures: um default "open" foi o que escondeu isto.
M = NOW - 20 * H
def ev(kind, after):  # evento do rótulo, `after` segundos depois do merge
    return (kind, M + after)
def cur(status, labels=(), closed_at=None):
    return {"status": status, "closed_at": closed_at, "labels": set(labels)}
def done(after, labels=()):  # fechada `after` segundos depois do merge
    return cur("closed", labels, closed_at=iso(20 * H - after))
for name, evs, c, now, want in [
    # ── fechada = prova de entrega
    ("fechada 1 min depois do merge, nunca presa -> no ar", [], done(60), NOW, "on_time"),
    ("fechada em EXATAMENTE 2 h, nunca presa -> no ar (<=)", [], done(2 * H), NOW, "on_time"),
    ("fechada 2 h + 1 s depois, nunca presa -> no ar (o fecho tardio é latência da varredura, não da entrega)", [], done(2 * H + 1), NOW, "on_time"),
    ("fechada 10 h depois, nunca presa -> no ar", [], done(10 * H), NOW, "on_time"),
    ("fechada sem closed_at legível, nunca presa -> desconhecida (não 'no ar')", [], cur("closed"), NOW, "unknown"),
    ("fechada ANTES do merge (fecho de outra rodada) -> desconhecida", [], done(-1 * H), NOW, "unknown"),
    ("fechada 100 s ANTES do merge (folga de relógio) -> no ar", [], done(-100), NOW, "on_time"),
    ("presa e solta em 1 h, fechada -> no ar em 2 h", [ev("add", 60), ev("rm", 1 * H)], done(3 * H), NOW, "on_time"),
    ("solta em EXATAMENTE 2 h, fechada -> no ar (<=)", [ev("add", 60), ev("rm", 2 * H)], done(3 * H), NOW, "on_time"),
    ("solta 2 h + 1 s depois, fechada -> atrasada", [ev("add", 60), ev("rm", 2 * H + 1)], done(3 * H), NOW, "late"),
    ("solta em 10 h, fechada -> atrasada", [ev("add", 60), ev("rm", 10 * H)], done(11 * H), NOW, "late"),
    ("presa, fechada à mão sem tirar o rótulo, em 1 h -> no ar", [ev("add", 60)], done(1 * H, ["delivery:pending-restart"]), NOW, "on_time"),
    ("presa, fechada sem closed_at legível -> desconhecida", [ev("add", 60)], cur("closed"), NOW, "unknown"),
    ("evento de ANTES do merge não conta (merge anterior da mesma bead), fechada em 1 h -> no ar pelo fecho", [("add", M - 5 * H), ("rm", M - 4 * H)], done(1 * H), NOW, "on_time"),
    ("evento de ANTES do merge não conta: não ficou presa NESTA entrega, fechada tarde -> no ar", [("add", M - 5 * H), ("rm", M - 4 * H)], done(9 * H), NOW, "on_time"),
    ("add 10 s ANTES do merge (mesmo segundo, relógio) + fechada em 3 h -> ficou presa -> atrasada", [("add", M - 10)], done(3 * H), NOW, "late"),
    ("add 1 h ANTES do merge + fechada em 3 h -> não é desta entrega -> no ar", [("add", M - 1 * H)], done(3 * H), NOW, "on_time"),
    ("rm de ANTES do merge (entrega anterior) + add desta entrega, fechada em 5 h -> o rm velho não prova nada: atrasada", [("rm", M - 4 * H), ev("add", 60)], done(5 * H), NOW, "late"),
    ("presa (add), sem rm, fechada em 3 h -> atrasada pelo fecho", [ev("add", 60)], done(3 * H), NOW, "late"),
    ("presa (add), sem rm, fechada em 1 h -> no ar pelo fecho", [ev("add", 60)], done(1 * H), NOW, "on_time"),
    ("rótulo ligado, sem evento, fechada em 3 h -> atrasada pelo fecho", [], done(3 * H, ["delivery:pending-restart"]), NOW, "late"),
    ("rótulo ligado, sem evento, bead fechada há 1 h do merge -> no ar", [], done(1 * H, ["delivery:pending-restart"]), NOW, "on_time"),
    # ── NÃO fechada: sem prova -> nunca "no ar" (o caso do gate)
    ("ABERTA, sem rótulo nenhum, merge há 20 h -> NÃO no ar (wa-zyl168: delivery:failed fora da consulta)", [], cur("open"), NOW, "not_on_air"),
    ("EM ANDAMENTO, sem rótulo, merge há 20 h -> NÃO no ar", [], cur("in_progress"), NOW, "not_on_air"),
    ("aberta, sem rótulo, merge há 9 min (o rótulo ainda não apareceu: até ~13 min) -> em prazo", [], cur("in_progress"), M + 9 * 60, "open_within_2h"),
    ("aberta, sem rótulo, merge há EXATAMENTE 2 h -> ainda em prazo", [], cur("open"), M + 2 * H, "open_within_2h"),
    ("aberta, sem rótulo, merge há 2 h + 1 s -> não no ar", [], cur("open"), M + 2 * H + 1, "not_on_air"),
    ("status ilegível (None ou vazio) sem rótulo -> desconhecida (não li se fechou: nem 'no ar' nem 'não no ar')", [], cur(None), NOW, "unknown"),
    ("status vazio -> desconhecida", [], cur(""), NOW, "unknown"),
    ("status ilegível MAS delivery:partial -> não no ar (o rótulo basta)", [], cur(None, ["delivery:partial"]), NOW, "not_on_air"),
    ("aberta, rótulo solto há 1 h (rm) mas nunca fechada -> NÃO no ar (o rm não prova: pode ter ido para delivery:failed)", [ev("add", 60), ev("rm", 1 * H)], cur("open"), NOW, "not_on_air"),
    ("aberta, rótulo solto, merge há 1 h -> em prazo", [ev("add", 60), ev("rm", 30 * 60)], cur("open"), M + 1 * H, "open_within_2h"),
    ("ainda presa, merge há 20 h -> NÃO no ar", [ev("add", 60)], cur("open", ["delivery:pending-restart"]), NOW, "not_on_air"),
    ("ainda presa, merge há 1 h -> ainda em prazo (fora da conta)", [ev("add", 60)], cur("open", ["delivery:pending-restart"]), M + 1 * H, "open_within_2h"),
    ("ainda presa, merge há EXATAMENTE 2 h -> ainda em prazo", [ev("add", 60)], cur("open", ["delivery:pending-restart"]), M + 2 * H, "open_within_2h"),
    ("ainda presa, merge há 2 h + 1 s -> não no ar", [ev("add", 60)], cur("open", ["delivery:pending-restart"]), M + 2 * H + 1, "not_on_air"),
    ("rótulo ligado e NENHUM evento na tabela -> ainda presa (o rótulo manda)", [], cur("open", ["delivery:pending-restart"]), NOW, "not_on_air"),
    ("rótulo ligado, sem evento, merge há 1 h -> em prazo", [], cur("open", ["delivery:pending-restart"]), M + 1 * H, "open_within_2h"),
    # ── rótulos de "não no ar"
    ("delivery:partial -> não no ar (passou de 2 h)", [], cur("open", ["delivery:partial"]), NOW, "not_on_air"),
    ("delivery:pending-vm -> não no ar (passou de 2 h)", [], cur("open", ["delivery:pending-vm"]), NOW, "not_on_air"),
    ("delivery:partial com merge há 1 h -> em prazo", [], cur("open", ["delivery:partial"]), M + 1 * H, "open_within_2h"),
    ("delivery:partial com merge há EXATAMENTE 2 h -> ainda em prazo", [], cur("open", ["delivery:partial"]), M + 2 * H, "open_within_2h"),
    ("delivery:partial com merge há 2 h + 1 s -> não no ar", [], cur("open", ["delivery:partial"]), M + 2 * H + 1, "not_on_air"),
    ("delivery:partial mesmo FECHADA -> não no ar (o rótulo diz que entregou em parte)", [], done(1 * H, ["delivery:partial"]), NOW, "not_on_air"),
    # ── fecho falho: à parte, mas só quando o código está provado no ar
    ("close-retry-exhausted: código no ar, só o fecho falha -> à parte", [], cur("open", ["delivery:close-retry-exhausted"]), NOW, "close_retry_exhausted"),
    ("close-retry-exhausted + pending-restart ligado -> NÃO no ar (o código não está provado; o fecho falho não o tira da conta)", [ev("add", 60)], cur("open", ["delivery:close-retry-exhausted", "delivery:pending-restart"]), NOW, "not_on_air"),
    ("close-retry-exhausted + pending-restart, merge há 1 h -> em prazo", [ev("add", 60)], cur("open", ["delivery:close-retry-exhausted", "delivery:pending-restart"]), M + 1 * H, "open_within_2h"),
    ("close-retry-exhausted + delivery:partial -> NÃO no ar", [], cur("open", ["delivery:close-retry-exhausted", "delivery:partial"]), NOW, "not_on_air"),
    # ── não li
    ("estado atual ilegível (None) -> desconhecida, NUNCA no ar", [], None, NOW, "unknown"),
]:
    got = W.classify_merged(M, evs, c, now)
    check("classify: " + name, got == want, "got %r" % (got,))

# ── day_metric ────────────────────────────────────────────────────────────────────
merged = {"wa-1": M, "wa-2": M, "wa-3": M, "wa-4": M, "wa-5": M, "wa-6": M, "wa-7": M}
evs_by = {"wa-2": [ev("add", 60), ev("rm", 1 * H)], "wa-3": [ev("add", 60), ev("rm", 10 * H)], "wa-4": [ev("add", 60)]}
cur_by = {"wa-1": done(60), "wa-2": done(3 * H), "wa-3": done(11 * H), "wa-4": cur("open", ["delivery:pending-restart"]),
          "wa-5": cur("open", ["delivery:close-retry-exhausted"]), "wa-6": None, "wa-7": cur("open")}
dm = W.day_metric("2026-12-11", merged, evs_by, cur_by, NOW)
check("day_metric: contagens", dm["merged"] == 7 and dm["on_time"] == 2 and dm["late"] == 1 and dm["not_on_air"] == 2 and
      dm["close_retry_exhausted"] == 1 and dm["unknown"] == 1 and dm["open_within_2h"] == 0, json.dumps(dm, sort_keys=True))
check("day_metric: taxa = no ar / (no ar + atrasada + não no ar) — fecho e desconhecida ficam fora", dm["rate_pct"] == 40.0, str(dm.get("rate_pct")))
check("day_metric: meta >=95 -> False aqui", dm["meta_ok"] is False)
dm2 = W.day_metric("2026-12-11", {"wa-1": M}, {}, {"wa-1": done(60)}, NOW)
check("day_metric: 1 de 1 FECHADA no prazo = 100% e meta_ok", dm2["rate_pct"] == 100.0 and dm2["meta_ok"] is True)
dm2b = W.day_metric("2026-12-11", {"wa-1": M}, {}, {"wa-1": cur("open")}, NOW)
check("day_metric: 1 bead ABERTA sem rótulo há 20 h = 0% e meta NÃO (nunca 100%)", dm2b["rate_pct"] == 0.0 and dm2b["meta_ok"] is False and dm2b["not_on_air"] == 1, str(dm2b))
dm3 = W.day_metric("2026-12-11", {"wa-5": M}, {}, {"wa-5": cur("open", ["delivery:close-retry-exhausted"])}, NOW)
check("day_metric: sem denominador -> rate None e meta_ok None (não 0%, não 100%)", dm3["rate_pct"] is None and dm3["meta_ok"] is None, str(dm3))
dm4 = W.day_metric("2026-12-11", {}, {}, {}, NOW)
check("day_metric: dia sem merge -> merged 0, rate None", dm4["merged"] == 0 and dm4["rate_pct"] is None)
exact95 = dict(("wa-%d" % i, M) for i in range(20))
cur95 = dict(("wa-%d" % i, done(60)) for i in range(20))
cur95["wa-0"] = done(10 * H)
evs95 = {"wa-0": [ev("add", 60), ev("rm", 10 * H)]}
check("day_metric: 19/20 = 95% -> meta_ok (>=)", W.day_metric("d", exact95, evs95, cur95, NOW)["meta_ok"] is True)
# a meta decide pela razão EXATA, não pela taxa arredondada para mostrar: 113/119 = 94,958% mostra 95.0 e NÃO bate 95%
m119 = dict(("wa-%d" % i, M) for i in range(119))
c119 = dict(("wa-%d" % i, done(60) if i < 113 else done(10 * H)) for i in range(119))
late_ev = [ev("add", 60), ev("rm", 10 * H)]
e119 = dict(("wa-%d" % i, late_ev) for i in range(113, 119))
d119 = W.day_metric("d", m119, e119, c119, NOW)
check("day_metric: 113/119 mostra 95.0 mas meta_ok é False (não decide pelo arredondado)", d119["rate_pct"] == 95.0 and d119["meta_ok"] is False, str(d119))
m120 = dict(("wa-%d" % i, M) for i in range(120))
c120 = dict(("wa-%d" % i, done(60) if i < 114 else done(10 * H)) for i in range(120))
e120 = dict(("wa-%d" % i, late_ev) for i in range(114, 120))
check("day_metric: 114/120 = 95% exato -> meta_ok", W.day_metric("d", m120, e120, c120, NOW)["meta_ok"] is True)

# ── local_day_bounds ───────────────────────────────────────────────────────────────
s, e = W.local_day_bounds(NOW)
check("local_day_bounds: 24 h entre início e fim (ou 23/25 em troca de horário)", 23 * H <= (W.parse_iso(e) - W.parse_iso(s)) <= 25 * H, "%s %s" % (s, e))
check("local_day_bounds: NOW cai dentro", W.parse_iso(s) <= NOW < W.parse_iso(e))

# ── run_cycle: mundo falso ─────────────────────────────────────────────────────────
class World:
    def __init__(self, **kw):
        self.d = dict(list=(0, "[]"), anchors=(0, "[]"), holds=(0, "[]"), merges=(0, "[]"), mevents=(0, "[]"), missues=(0, "[]"),
                      mlabels=(0, "[]"), comments=(0, "[]"),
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


def nudge_line(world, bead):
    """A linha `- <bead> ...` do nudge que o mundo falso recebeu ('' se não houve nudge ou a bead não está nele)."""
    txt = " ".join([c for c in world.sent() if "nudge" in c][0]) if world.sent() else ""
    return next((l for l in txt.split("\n") if l.startswith("- %s " % bead)), "")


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
check("MAX_DETAIL + log ilegível: a bead de fora do detalhe também diz que o log não foi lido", "log do reconciler ilegível" in nudge_line(w1e, "wa-d2"), nudge_line(w1e, "wa-d2"))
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
# 6a) o aviso de detector cego que NÃO sai (nudge e notify falham) não vira "já avisei": a próxima rodada cega tenta de novo (ga-v0r8pbl)
fresh()
for i in range(3):
    W._run = World(list=(1, ""), nudge=(1, ""), notify=(1, ""))
    W.run_cycle(NOW + i * 60)
check("detector cego: nudge e notify falham na 3ª rodada -> blind_notified segue False", state()["blind_notified"] is False and state()["blind"] == 3, str(state()))
wbn = World(list=(1, ""))
W._run = wbn
W.run_cycle(NOW + 240)
check("detector cego: a rodada seguinte tenta o aviso de novo e marca", len([c for c in wbn.sent() if "nudge" in c]) == 1 and state()["blind_notified"] is True, str(state()))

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
# 6c) dry-run com o contador cego JÁ em 2 no arquivo (como o deixariam 2 rodadas cegas de verdade): a 3ª, em dry-run, não envia o aviso e não muda o arquivo (ga-v0r8pbl)
fresh()
with open(W.STATE_PATH, "w") as f:
    json.dump({"alarmed": {}, "unknown": {}, "blind": 2, "blind_notified": False}, f, sort_keys=True)
with open(W.STATE_PATH) as f:
    before = f.read()
W.DRY_RUN = True
wdc = World(list=(1, ""))
W._run = wdc
W.run_cycle(NOW)
W.DRY_RUN = False
with open(W.STATE_PATH) as f:
    after = f.read()
check("dry-run cego com o contador no limite: nada enviado", wdc.sent() == [], str(wdc.sent()))
check("dry-run cego com o contador no limite: o arquivo de estado não muda", after == before, after)

# 7) âncora ilegível (sql falha) -> alarma como "idade desconhecida", nunca "recente"
fresh()
w7 = World(list=beadlist("wa-x"), anchors=(1, ""), holds=(1, ""))
W._run = w7
W.run_cycle(NOW)
t7 = " ".join([c for c in w7.sent() if "nudge" in c][0]) if w7.sent() else ""
check("âncora ilegível: alarma", t7 != "", str(w7.sent()))
check("âncora ilegível: o texto diz idade DESCONHECIDA", "desconhecida" in t7.lower() and "wa-x" in t7, t7[:300])
check("âncora ilegível + log ilegível: a linha da bead de idade DESCONHECIDA também diz que o log não foi lido", "log do reconciler ilegível" in nudge_line(w7, "wa-x"), nudge_line(w7, "wa-x"))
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
with open(W.DELIVERY_LOG, "w") as f:  # log LIDO: sem ele a linha da bead diz "log do reconciler ilegível" (ga-c76afs9) e a palavra deixaria de provar que não há WARN de âncora
    f.write(LOG)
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
# 8b) a resposta do nudge decide SOZINHA (o notify falha): só ok:true E outcome delivered/queued marca; o resto é "não entregue" (ga-v0r8pbl, RARO do gate em ga-ultd2lp.1.1)
for lbl, reply, want in [
        ("outcome queued (enfileirado)", (0, json.dumps({"ok": True, "outcome": "queued"})), True),
        ("ok:false com outcome delivered", (0, json.dumps({"ok": False, "outcome": "delivered"})), False),
        ("ok:true com outcome desconhecido (dropped)", (0, json.dumps({"ok": True, "outcome": "dropped"})), False),
        ("ok:true sem outcome", (0, json.dumps({"ok": True})), False),
        ("ok como texto 'true'", (0, json.dumps({"ok": "true", "outcome": "delivered"})), False),
        ("ok como número 1", (0, json.dumps({"ok": 1, "outcome": "delivered"})), False),
        ("lista em vez de objeto", (0, json.dumps([{"ok": True, "outcome": "delivered"}])), False),
        ("objeto vazio", (0, "{}"), False),
        ("null", (0, "null"), False),
        ("rc 1 com corpo de entregue", (1, json.dumps({"ok": True, "outcome": "delivered"})), False),
        ("nudge que não rodou (timeout)", None, False)]:
    fresh()
    w8e = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), nudge=reply, notify=(1, ""))
    W._run = w8e
    W.run_cycle(NOW)
    marked = state()["alarmed"] == {"wa-a": 0}
    check("nudge %s: %s" % (lbl, "marca" if want else "NÃO marca"), marked == want and len(w8e.sent()) == 2, "marcou=%s enviou=%d %s" % (marked, len(w8e.sent()), state()))
# basta UM canal, qualquer um: o nudge falha e o notify entrega -> marca (o espelho do caso "só o notify falha")
fresh()
w8f = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), nudge=(1, ""), notify=(0, ""))
W._run = w8f
W.run_cycle(NOW)
check("só o nudge falha: marca (o notify entregou)", state()["alarmed"] == {"wa-a": 0} and len(w8f.sent()) == 2, str(state()))
# 8c) a rodada que MORRE no meio do envio (ga-v0r8pbl): o estado gravado ANTES do envio não esquece ninguém (loja só em parte legível) nem dá a bead nova por avisada
class CrashOnSend(World):
    def __call__(self, argv, timeout):
        if (argv[0] == W.GC_BIN and "nudge" in argv) or argv[0] == W.NOTIFY_BIN:
            raise RuntimeError("morreu no meio do envio")
        return World.__call__(self, argv, timeout)
fresh()
with open(W.STATE_PATH, "w") as f:
    json.dump({"alarmed": {"wa-keep": 1}, "unknown": {}, "blind": 0, "blind_notified": False}, f, sort_keys=True)
W._run = CrashOnSend(list=(0, json.dumps([{"id": "wa-a"}, {}])), anchors=anchors(**{"wa-a": 3 * H}))
try:
    W.run_cycle(NOW)
    died = False
except RuntimeError:
    died = True
check("rodada que morre no envio: o dublê interrompeu a rodada de verdade", died)
check("rodada que morre no envio: o estado em disco guarda quem já foi avisado e NÃO dá a bead nova por avisada", state()["alarmed"] == {"wa-keep": 1}, str(state()))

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
# estado que o json não lê por outro motivo (bytes que não decodificam, aninhamento que estoura a recursão do json) também é "ilegível": a rodada não levanta (ga-07tku8u)
for name10, raw10 in (("com bytes que não decodificam", bytes([0xFF, 0xFE, 0x80]) + b" lixo"), ("com aninhamento absurdo", b"[" * 100000)):
    fresh()
    with open(W.STATE_PATH, "wb") as f:
        f.write(raw10)
    w10c = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
    W._run = w10c
    try:
        rc10c = W.run_cycle(NOW)
    except Exception as e:  # a exceção vira dado do teste: o selftest segue e este caso reprova
        rc10c = "levantou %s" % type(e).__name__
    check("estado %s: a rodada não levanta, nada enviado e o arquivo fica de lado" % name10,
          rc10c == 0 and w10c.sent() == [] and os.path.exists(W.STATE_PATH + ".corrupt") and not os.path.exists(W.STATE_PATH), "rc=%s sent=%s" % (rc10c, w10c.sent()))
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
# ontem E hoje: duas linhas, de dias diferentes (a bead solta depois da meia-noite muda o dia anterior)
fresh()
W._run = World(list=(0, "[]"), merges=mrg, mevents=mev, missues=miss, mlabels=mlab)
W.run_cycle(NOW)
days = sorted(json.loads(l)["day"] for l in open(W.DAILY_PATH))
check("medida: grava ontem e hoje (2 dias distintos)", len(days) == 2 and days[0] < days[1] and days[1] == time.strftime("%Y-%m-%d", time.localtime(NOW)), str(days))
# estado das beads e rótulos ilegíveis: também NÃO grava (cada leitura falha sozinha)
for what, kw in [("issues", dict(missues=(1, ""))), ("labels", dict(mlabels=(1, "")))]:
    fresh()
    base = dict(list=(0, "[]"), merges=mrg, mevents=mev, missues=miss, mlabels=mlab)
    base.update(kw)
    W._run = World(**base)
    W.run_cycle(NOW)
    check("medida: %s ilegível -> nenhuma linha gravada" % what, not os.path.exists(W.DAILY_PATH))
# o falso "no ar" do gate (wa-zyl168): bead ABERTA, sem rótulo que a consulta conheça, mergeada há 7 h, NÃO pode contar como no ar de ponta a ponta
fresh()
mrg_z = (0, json.dumps([{"issue_id": "wa-1", "at": iso(2 * H)}, {"issue_id": "wa-z", "at": iso(7 * H)}, {"issue_id": "wa-y", "at": iso(9 * 60)}]))
miss_z = (0, json.dumps([{"id": "wa-1", "status": "closed", "closed_at": iso(1 * H)}, {"id": "wa-z", "status": "open", "closed_at": None},
                         {"id": "wa-y", "status": "in_progress", "closed_at": None}]))
W._run = World(list=(0, "[]"), merges=mrg_z, mevents=(0, "[]"), missues=miss_z, mlabels=(0, "[]"))
W.run_cycle(NOW)
zr = [r for r in (json.loads(l) for l in open(W.DAILY_PATH)) if r["day"] == today]
check("medida (wa-zyl168): aberta sem rótulo há 7 h = NÃO no ar; em andamento há 9 min = em prazo; fechada = no ar",
      zr and zr[0]["merged"] == 3 and zr[0]["on_time"] == 1 and zr[0]["not_on_air"] == 1 and zr[0]["open_within_2h"] == 1 and zr[0]["meta_ok"] is False, str(zr))

# medida cega: a linha antiga fica no arquivo e parece viva; o log diz há quanto tempo ela está parada (não é só um WARN solto)
def run_logged(world, now):
    out, orig = [], W._log
    W._log = lambda m: out.append(m)
    try:
        W._run = world
        W.run_cycle(now)
    finally:
        W._log = orig
    return "\n".join(out)
good = dict(list=(0, "[]"), merges=mrg, mevents=mev, missues=miss, mlabels=mlab)
bad = dict(list=(0, "[]"), merges=(1, ""), mevents=(1, ""), missues=(1, ""), mlabels=(1, ""))
fresh()
run_logged(World(**good), NOW)
lg = run_logged(World(**bad), NOW + 600)
check("medida cega: leitura falhou 10 min depois da última boa -> dentro da tolerância, sem 'MEDIDA CEGA'", "dentro da tolerância" in lg and "MEDIDA CEGA" not in lg, lg)
lg = run_logged(World(**bad), NOW + 5 * H)
check("medida cega: leitura falha há 5 h -> 'MEDIDA CEGA' com a idade da linha", "MEDIDA CEGA" in lg and "parada há 5.0 h" in lg, lg)
fresh()
lg = run_logged(World(**bad), NOW)
check("medida cega: sem linha do dia no arquivo -> 'MEDIDA CEGA ... não tem linha'", "MEDIDA CEGA" in lg and "não tem linha" in lg, lg)
fresh()
os.makedirs(W.DAILY_PATH)
lg = run_logged(World(**bad), NOW)
os.rmdir(W.DAILY_PATH)
check("medida cega: arquivo diário ilegível -> 'MEDIDA CEGA ... não consegui ler' (não vira 'nada de errado')", "MEDIDA CEGA" in lg and "não consegui ler" in lg, lg)
fresh()
with open(W.DAILY_PATH, "w") as f:
    f.write(json.dumps({"day": today, "merged": 1}) + "\n")  # linha do dia sem o campo "at"
lg = run_logged(World(**bad), NOW)
check("medida cega: linha do dia sem horário legível -> 'MEDIDA CEGA' (não sei quão velha)", "MEDIDA CEGA" in lg and "não lê" in lg, lg)
fresh()
lg = run_logged(World(**good), NOW)
check("medida lida com sucesso -> nenhum 'MEDIDA CEGA'", "MEDIDA CEGA" not in lg and "MEDIDA " in lg, lg)

# "ontem": now - 86400 erra o dia local quando ele tem 23 h (troca de horário). TZ por regra POSIX (não depende do banco de fusos).
_tz0 = os.environ.get("TZ")
try:
    os.environ["TZ"] = "BRT3BRST,M11.1.0/0,M2.3.0/0"  # verão começa no 1º domingo de novembro à 0 h: 04/11/2018 tem 23 h
    time.tzset()
    now_dst = time.mktime((2018, 11, 5, 0, 30, 0, 0, 0, -1))
    check("ontem/DST: pré-condição — o dia 04/11/2018 tem 23 h neste fuso", W.parse_iso(W.local_day_bounds(now_dst - 3600)[1]) - W.parse_iso(W.local_day_bounds(now_dst - 3600)[0]) == 23 * H)
    check("ontem/DST: o jeito antigo (now - 86400) cai em 03/11 — o bug", W._day_label(now_dst - 86400) == "2018-11-03", W._day_label(now_dst - 86400))
    check("ontem/DST: _yesterday_ref cai em 04/11 (o dia certo)", W._day_label(W._yesterday_ref(now_dst)) == "2018-11-04", W._day_label(W._yesterday_ref(now_dst)))
    fresh()
    run_logged(World(**good), now_dst)
    days_dst = sorted(json.loads(l)["day"] for l in open(W.DAILY_PATH))
    check("ontem/DST: a rodada de verdade grava 04/11 e 05/11 (não 03/11)", days_dst == ["2018-11-04", "2018-11-05"], str(days_dst))
    now_normal = time.mktime((2018, 3, 15, 0, 5, 0, 0, 0, -1))
    check("ontem: dia normal -> véspera", W._day_label(W._yesterday_ref(now_normal)) == "2018-03-14")
    now_mes = time.mktime((2018, 12, 1, 0, 5, 0, 0, 0, -1))
    check("ontem: virada de mês -> último dia do mês anterior", W._day_label(W._yesterday_ref(now_mes)) == "2018-11-30", W._day_label(W._yesterday_ref(now_mes)))
    now_ano = time.mktime((2019, 1, 1, 0, 5, 0, 0, 0, -1))
    check("ontem: virada de ano -> 31/12", W._day_label(W._yesterday_ref(now_ano)) == "2018-12-31", W._day_label(W._yesterday_ref(now_ano)))
finally:
    if _tz0 is None:
        os.environ.pop("TZ", None)
    else:
        os.environ["TZ"] = _tz0
    time.tzset()
fresh()

# id vindo do store entra em SQL: o id torto não aparece em nenhuma consulta, mas a bead EXISTE: conta como mergeada e DESCONHECIDA (fora da taxa), nunca some (ga-07tku8u)
fresh()
evil = "x'; DROP TABLE issues;--"
mrg_evil = (0, json.dumps([{"issue_id": "wa-1", "at": iso(2 * H)}, {"issue_id": evil, "at": iso(2 * H)}]))
wev = World(list=(0, "[]"), merges=mrg_evil, mevents=mev, missues=miss, mlabels=mlab)
W._run = wev
W.run_cycle(NOW)
today_rows = [r for r in (json.loads(l) for l in open(W.DAILY_PATH)) if r["day"] == time.strftime("%Y-%m-%d", time.localtime(NOW))]
check("medida: id torto é contado como bead mergeada DESCONHECIDA (não some da conta)", len(today_rows) == 1 and today_rows[0]["merged"] == 2 and today_rows[0]["unknown"] == 1, str(today_rows))
check("medida: id torto não entra em nenhuma consulta SQL", not any("DROP" in " ".join(c) for c in wev.calls))


def today_row():
    return next((r for r in (json.loads(l) for l in open(W.DAILY_PATH)) if r["day"] == time.strftime("%Y-%m-%d", time.localtime(NOW))), None)


# as linhas do store que a medida não lê SOMAM-SE (ga-07tku8u): cada uma conta uma vez e o log diz quantas de cada tipo
fresh()
lg3 = run_logged(World(list=(0, "[]"), missues=(0, json.dumps([{"id": "wa-1", "status": "closed", "closed_at": iso(19 * H)}])),
                       merges=(0, json.dumps([{"issue_id": "wa-1", "at": iso(20 * H)}, {"issue_id": "wa mau id", "at": iso(20 * H)}, {"issue_id": None, "at": iso(20 * H)}, {"issue_id": "wa-2", "at": "ontem"}]))), NOW)
r3 = today_row()
check("medida: 3 merges ilegíveis + 1 legível -> merged=4 unknown=3 on_time=1 (cada ilegível conta UMA vez)", r3 and (r3["merged"], r3["unknown"], r3["on_time"]) == (4, 3, 1), str(r3))
check("medida: o log diz 3 merge(s) ilegível(is), DESCONHECIDA", "3 merge(s)" in lg3 and "DESCONHECIDA" in lg3, lg3)
fresh()
lg3 = run_logged(World(list=(0, "[]"), merges=(0, json.dumps([{"issue_id": "wa-1", "at": iso(20 * H)}, {"issue_id": "wa-2", "at": iso(20 * H)}])),
                       mevents=(0, json.dumps([{"issue_id": "wa-1", "comment": "Added label: delivery:pending-restart", "created_at": "faz tempo"}])),
                       mlabels=(0, json.dumps([{"issue_id": "wa-2", "label": None}])),
                       missues=(0, json.dumps([{"id": b, "status": "closed", "closed_at": iso(19 * H)} for b in ("wa-1", "wa-2", None)]))), NOW)
r3 = today_row()
check("medida: uma linha torta de cada tabela (evento, rótulo, estado) -> o log soma 3 linha(s) e as duas beads dos eventos/rótulos ficam DESCONHECIDAS",
      r3 and (r3["merged"], r3["unknown"]) == (2, 2) and "3 linha(s)" in lg3 and "0 merge(s)" in lg3, "%s | %s" % (r3, lg3))


class WorldLabelsFirstBatch(World):
    """A 1ª consulta de rótulos de cada medida (o 1º lote de 150) devolve uma linha sem id; as seguintes, nada."""
    def __call__(self, argv, timeout):
        q = argv[-1]
        if argv[0] == W.BD_BIN and "sql" in argv and "FROM comments" in q and "merged to" in q:
            self.n_lb = 0
        elif argv[0] == W.BD_BIN and "sql" in argv and "FROM labels" in q:
            self.calls.append(argv)
            self.n_lb += 1
            return (0, json.dumps([{"issue_id": None, "label": "delivery:pending-restart"}])) if self.n_lb == 1 else (0, "[]")
        return World.__call__(self, argv, timeout)


fresh()
big152 = ["wa-%03d" % i for i in range(152)]  # 152 beads = 1 lote de 150 + 1 de 2
run_logged(WorldLabelsFirstBatch(list=(0, "[]"), merges=(0, json.dumps([{"issue_id": b, "at": iso(20 * H)} for b in big152])),
                                 missues=(0, json.dumps([{"id": b, "status": "closed", "closed_at": iso(19 * H)} for b in big152]))), NOW)
r3 = today_row()
check("medida: rótulo sem id no 1º lote de 150 -> só esse lote vira DESCONHECIDO (o de 2 segue no ar)", r3 and (r3["merged"], r3["unknown"], r3["on_time"]) == (152, 150, 2), str(r3))
# a medida quebrar não derruba o alarme: o nudge ainda sai e o rc é 0
fresh()
_orig_md = W._measure_day
def _boom(*a, **k):
    raise RuntimeError("medida quebrou")
W._measure_day = _boom
wbm = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}))
W._run = wbm
rcb = W.run_cycle(NOW)
W._measure_day = _orig_md
check("medida que levanta exceção: o alarme sai (nudge+notify) e rc 0", rcb == 0 and len(wbm.sent()) == 2, "rc=%s sent=%s" % (rcb, len(wbm.sent())))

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
w16 = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), comments=(0, json.dumps([{"text": HOLD}])))  # bead COM hold: é nela que o texto afirmava "o reconciler não registrou motivo"
W._run = w16
buf16 = io.StringIO()
with contextlib.redirect_stdout(buf16):
    W.run_cycle(NOW)
t16 = " ".join([c for c in w16.sent() if "nudge" in c][0]) if w16.sent() else ""
a16 = next((l for l in buf16.getvalue().split("\n") if " ALERT wa-a " in l), "")
check("log ilegível: o alarme sai e diz que não leu o motivo do reconciler", "story-delivery.log" in t16 and "wa-a" in t16, t16[-300:])
check("log ilegível + hold que nomeia daemon: a linha da bead diz 'log do reconciler ilegível' e cita o hold como suspeito, nunca 'não registrou motivo'",
      "log do reconciler ilegível" in nudge_line(w16, "wa-a") and "não registrou motivo" not in nudge_line(w16, "wa-a") and "com.whatsapp.clientes-dashboard" in nudge_line(w16, "wa-a")
      and "segura" not in nudge_line(w16, "wa-a"), nudge_line(w16, "wa-a"))
check("log ilegível: a linha ALERT do .out (o registro durável) diz o mesmo que a do nudge", "log do reconciler ilegível" in a16 and "não registrou motivo" not in a16 and "com.whatsapp.clientes-dashboard" in a16, a16)
os.rmdir(dl_dir)
W.DELIVERY_LOG = os.path.join(TMP, "story-delivery.log")
# o log existe mas a permissão mudou (chmod 000): PermissionError cai no mesmo `except OSError` -> None, e a linha da bead diz que o log é ilegível
with open(W.DELIVERY_LOG, "w") as f:
    f.write(LOG)
os.chmod(W.DELIVERY_LOG, 0)
try:
    try:
        open(W.DELIVERY_LOG, "rb").close()
        unreadable = False
    except PermissionError:
        unreadable = True
    if unreadable:  # root lê tudo: aí o caso não se reproduz e fica de fora, dito
        check("log do reconciler sem permissão de leitura (chmod 000) -> None", W._read_log_tail() is None)
        if os.path.exists(W.STATE_PATH):  # a rodada anterior já gastou a faixa da bead: sem apagar o estado ela não alarma de novo
            os.remove(W.STATE_PATH)
        w16p = World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), comments=(0, json.dumps([{"text": HOLD}])))
        W._run = w16p
        W.run_cycle(NOW)
        check("log sem permissão + hold que nomeia daemon: a linha diz 'log do reconciler ilegível', nunca 'não registrou motivo'",
              "log do reconciler ilegível" in nudge_line(w16p, "wa-a") and "não registrou motivo" not in nudge_line(w16p, "wa-a"), nudge_line(w16p, "wa-a"))
    else:
        print("  (AMBIENTE: chmod 000 não impede a leitura aqui — caso do log sem permissão pulado)")
finally:
    os.chmod(W.DELIVERY_LOG, 0o600)
with open(W.DELIVERY_LOG, "w") as f:
    pass
check("log do reconciler existe e está vazio -> '' (não None)", W._read_log_tail() == "")
with open(W.DELIVERY_LOG, "w") as f:
    f.write("x" * (W.LOG_TAIL_BYTES + 10) + "\n" + LOG)
check("log maior que o teto: lê só o rabo, e o motivo recente ainda está nele", W.reconciler_why(W._read_log_tail(), "wa-civymy") is not None and len(W._read_log_tail()) <= W.LOG_TAIL_BYTES)
# o motivo da bead mais velho que o trecho lido: a linha diz só o que foi lido (o recorte), não que o reconciler nunca registrou motivo
with open(W.DELIVERY_LOG, "w") as f:
    f.write(REC % ("wa-civymy", "com.whatsapp.procob-api: process started 2026-12-12 — still running pre-merge code") + "x" * (W.LOG_TAIL_BYTES + 10) + "\n")
w16b = World(list=beadlist("wa-civymy"), anchors=anchors(**{"wa-civymy": 9 * H}), comments=(0, json.dumps([{"text": HOLD}])))
W._run = w16b
W.run_cycle(NOW)
check("motivo fora do trecho lido do log: a linha diz 'nos últimos 4 MB do log' (log lido, não ilegível, e sem 'segura')",
      "o reconciler não registrou motivo nos últimos 4 MB do log" in nudge_line(w16b, "wa-civymy") and "ilegível" not in nudge_line(w16b, "wa-civymy") and "segura" not in nudge_line(w16b, "wa-civymy"),
      nudge_line(w16b, "wa-civymy"))
fresh()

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
# arquivo diário existe, o diretório é gravável, mas o arquivo não pode ser lido (chmod 000): o histórico NÃO pode ser reescrito sem ele
hist = json.dumps({"day": "2026-12-10", "merged": 3, "rate_pct": 100.0}) + "\n"
with open(W.DAILY_PATH, "w") as f:
    f.write(hist)
os.chmod(W.DAILY_PATH, 0)
try:
    try:
        open(W.DAILY_PATH).close()
        unreadable = False
    except PermissionError:
        unreadable = True
    if unreadable:  # root lê tudo: aí o caso não se reproduz e fica de fora, dito
        check("medida: arquivo diário sem permissão de leitura -> a linha NÃO é gravada", W._upsert_daily({"day": "2026-12-12", "merged": 1}) is False)
    else:
        print("  (AMBIENTE: chmod 000 não impede a leitura aqui — caso do arquivo ilegível num diretório gravável pulado)")
finally:
    os.chmod(W.DAILY_PATH, 0o600)
check("medida: o histórico do arquivo ilegível ficou intacto", open(W.DAILY_PATH).read() == hist)
os.remove(W.DAILY_PATH)
# linha corrompida (JSON ruim) no meio do arquivo diário: é MANTIDA (não some o histórico) e a linha do dia ainda entra, sem duplicar
with open(W.DAILY_PATH, "w") as f:
    f.write(json.dumps({"day": "2026-12-10", "merged": 3}) + "\n{lixo sem fechar\n" + json.dumps({"day": "2026-12-12", "merged": 1}) + "\n")
check("medida: arquivo diário com linha corrompida -> grava a linha do dia", W._upsert_daily({"day": "2026-12-12", "merged": 9}) is True)
lines = open(W.DAILY_PATH).read().splitlines()
check("medida: linha corrompida mantida, dia antigo mantido, dia novo sem duplicar",
      "{lixo sem fechar" in lines and sum(1 for l in lines if '"day": "2026-12-12"' in l) == 1 and any('"2026-12-10"' in l for l in lines) and '"merged": 9' in " ".join(lines), str(lines))
os.remove(W.DAILY_PATH)

# ── processo de verdade: kill-switch e instância única ─────────────────────────────
def spawn(env_extra):
    env = dict(os.environ, PRA_STATE=os.path.join(TMP, "s2.json"), PRA_DAILY=os.path.join(TMP, "d2.jsonl"), PRA_LOCK=os.path.join(TMP, "l2.lock"),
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
