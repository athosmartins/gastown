#!/usr/bin/env python3
"""wa-symbol-restarter.selftest.py — selftest do wa-symbol-restarter.py (ga-ultd2lp.2). A cena mínima do bug está em
wa-symbol-restarter.repro.selftest.py (travada). Aqui: funções puras em tabela e run_cycle num mundo falso (a seam `sh`) cujo launchctl/lsof/guarda/notify
FALHAM de todo jeito. «Não consegui ler» jamais vira «ocioso», «já reiniciado» nem «nada a fazer».
Uso: python3 wa-symbol-restarter.selftest.py   (rc 0 = verde; WSR_UNDER_TEST=<cópia> roda um mutante)"""
import contextlib, fcntl, importlib.util, io, json, os, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("WSR_UNDER_TEST", os.path.join(HERE, "wa-symbol-restarter.py"))
os.environ["TZ"] = "UTC"
spec = importlib.util.spec_from_file_location("wsr_under_test", SCRIPT)
W = importlib.util.module_from_spec(spec)
spec.loader.exec_module(W)

OK, BAD = [0], []
REAL_HEALTHY = W.healthy
TMP = tempfile.mkdtemp(prefix="wsr-selftest-")
MID = 1_797_552_000                                  # 2026-12-18 00:00 UTC
NOON, NIGHT = MID + 12 * 3600, MID + 1200            # 12:00 / 00:20 UTC
T = [NOON]                                           # o relógio da rodada: o mundo falso o ADIANTA (ranqueamento, lsof, kickstart levam tempo)
REAL_CLOCK, W.clock = W.clock, lambda: T[0]
for k, v in (("SETTLE_SEC", 0), ("STABLE_SEC", 0), ("VERIFY_TIMEOUT", 0.05), ("POLL_SEC", 0), ("IDLE_POLL_SEC", 0)):
    setattr(W, k, v)
W.WA_DIR, W.STATE_DIR = TMP, os.path.join(TMP, "state")
W.STATE_FILE, W.RECHECK_DIR, W.DRY_RUN = os.path.join(W.STATE_DIR, "s.json"), os.path.join(TMP, "recheck"), False


def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print("  FAIL %s %s" % (name, extra))


POL = {"auto": ["chip_kpi_dashboard.py", "alfa_api.py", "zeta_api.py", "fronteira.py", "wrapper_api.py"], "symbol_restart_plain": ["extra_api.py"], "sensitive_daemons": ["central_sender.py", "webhook_receiver.py"], "notify_only_locked": ["frota_dashboard.py", "demand_dashboard.py"],
       "restart_guard_scripts": {"central_sender.py": "scripts/cs_safe.py", "inbound_sweep.py": "scripts/is_safe.py"}, "health_ports": {}}


def it(daemon, pid=100, clone="root", label=None, reaches=True):
    return {"daemon": daemon, "label": label or "com.x." + daemon[:-3].replace("_", "-"), "pid": pid, "clone": clone, "stale_h": 3, "reach": {"reaches": reaches}}


class World:
    """launchctl/ps/lsof/git/guardas/notify falsos. Cada botão é um jeito de falhar."""
    def __init__(self, items, pids=None):
        self.items, self.pids, self.kicks, self.notes, self.runs = items, dict(pids or {i["label"]: i["pid"] for i in items}), [], [], []
        self.kick_rc, self.no_new_pid, self.unstable, self.lc_fail, self.git_rc = 0, set(), set(), False, 0
        self.established, self.lsof_rc, self.guard, self.own_rc, self.adv, self.lsof_weird, self.dead = {}, 0, {}, 0, None, False, set()
        self.adv_sec = self.tick = 0                    # segundos de relógio que o ranqueamento e cada lsof/kickstart gastam (956 s medidos no ranqueamento, 18/12)
        self.ps_force = {}                              # pid -> [resposta, ...] do ps (None = não rodou): a última vale para sempre; sem entrada, o ps responde pelo `dead`
        self.break_state_on_kick = self.break_state_on_advisory = False   # o disco enche DEPOIS do kickstart / DURANTE o ranqueamento: o gravo seguinte falha com erro de SO de verdade

    def sh(self, argv, timeout):
        a0 = os.path.basename(argv[0])
        self.runs.append(argv)
        T[0] += self.tick if a0 == "lsof" or argv[1:2] == ["kickstart"] else 0
        if a0 == "launchctl" and argv[1] == "list":
            for lab in self.unstable & set(self.kicks):
                self.pids[lab] += 1                      # crash-loop: pid novo a cada leitura depois do kick
            return None if self.lc_fail else (0, "".join("%s\t0\t%s\n" % (p if p else "-", l) for l, p in self.pids.items()))
        if a0 == "launchctl":
            lab = argv[3].split("/")[-1]
            self.kicks.append(lab)
            if self.break_state_on_kick:
                os.makedirs(W.STATE_FILE + ".tmp", exist_ok=True)
            if self.kick_rc == 0 and lab not in self.no_new_pid:
                self.pids[lab] += 1000
            return (self.kick_rc, "")
        if a0 == "ps":
            pid = int(argv[-1])
            if self.ps_force.get(pid):
                f = self.ps_force[pid]
                return f.pop(0) if len(f) > 1 else f[0]
            return (1, "") if pid in self.dead else (0, "00:05\n")
        if a0 == "lsof":
            pid = int(argv[argv.index("-p") + 1])
            if self.lsof_rc is None:
                return None
            if self.lsof_rc:
                return (self.lsof_rc, "")                 # rc ≠ 0 e sem saída (2 = erro de uso/permissão): NÃO é «sem ouvinte»
            if "-sTCP:LISTEN" in argv:
                if self.lsof_weird:
                    return 1, "n*:8000\n"                 # rc 1 («nada achado») COM saída: lsof contradizendo a si mesmo
                return (0, "n*:8000\n") if pid in self.established else (1, "")
            return 0, "".join("n127.0.0.1:8000->127.0.0.1:%d\n" % (50000 + i) for i in range(self.established.get(pid, 0)))
        if a0 == "git":
            return (self.git_rc, "") if self.git_rc is not None else None
        if a0 == "notify":
            self.notes.append(argv[1:])          # ['-t', título, '-p', prio, msg]
            return 0, ""
        if a0 == "bash":
            return None if self.own_rc is None else (self.own_rc, "")
        return (self.guard.get(os.path.basename(argv[1]), 2), "") if argv[1].endswith("_safe.py") else (0, "")


def run(world, now=NOON, pol=POL, state=None, healthy=True):
    W.sh = world.sh
    T[0] = now

    def advisory():
        T[0] += world.adv_sec
        if world.break_state_on_advisory:
            os.makedirs(W.STATE_FILE + ".tmp", exist_ok=True)
        return world.adv or ("ok", ([i for i in world.items], 0, 0))
    W.read_advisory = advisory
    W.load_policy = lambda: pol
    W.healthy = lambda port: healthy
    if state is not None:
        os.makedirs(W.STATE_DIR, exist_ok=True)
        open(W.STATE_FILE, "w").write(json.dumps(state))
    elif os.path.exists(W.STATE_FILE):
        os.remove(W.STATE_FILE)
    import io, contextlib
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = W.run_cycle()
    return rc, buf.getvalue()


def st():
    return json.load(open(W.STATE_FILE))


print("== wa-symbol-restarter selftest ==")
# ── política: o subset do yaml sem PyYAML; ilegível ou sem as chaves de segurança = None ────────────────────────────
pf = os.path.join(TMP, "p.yaml")
open(pf, "w").write("auto_restart_enabled: true\nsensitive_daemons:\n  - central_sender.py   # c\n  # só comentário\nrestart_guard_scripts:\n  central_sender.py: scripts/cs.py   # g\nhealth_ports:\n  a.py: 8199\n")
W.POLICY = pf
p = W.load_policy()
check("policy: lista sem o comentário", p and p["sensitive_daemons"] == ["central_sender.py"], str(p))
check("policy: dict sem o comentário", p and p["restart_guard_scripts"] == {"central_sender.py": "scripts/cs.py"})
check("policy: notify_only_locked ausente = []", p and p["notify_only_locked"] == [])
check("policy: porta como texto", p and p["health_ports"] == {"a.py": "8199"})
W.POLICY = os.path.join(TMP, "nao-existe.yaml")
check("policy ausente = None (não é «sem sensíveis»)", W.load_policy() is None)
open(pf, "w").write("restart_guard_scripts:\n  a.py: b.py\n")
W.POLICY = pf
check("policy sem sensitive_daemons = None", W.load_policy() is None)
open(pf, "wb").write(b"\xff\xfe\x00")
check("policy não-UTF-8 = None", W.load_policy() is None)
real = "/Users/athos/gt/whatsapp_automation/daemons/restart_policy.yaml"
if os.path.exists(real):
    W.POLICY = real
    rp = W.load_policy()
    check("policy REAL: central_sender sensível e com guarda", rp and "central_sender.py" in rp["sensitive_daemons"] and "central_sender.py" in rp["restart_guard_scripts"])
    check("policy REAL: frota e demand em notify_only_locked", rp and {"frota_dashboard.py", "demand_dashboard.py"} <= set(rp["notify_only_locked"]))
# ── classes: a primeira regra que casa; dúvida nunca cai em plain ─────────────────────────────────────────────────
for name, item, want in (
        ("clone de crew não é runtime", it("getzip_api.py", clone="crew/x"), "skip"),
        ("demand_dashboard pelo guardado", it("demand_dashboard.py"), "own"),
        ("central_sender: guarda emparelhada", it("central_sender.py"), "guarded"),
        ("inbound_sweep: guarda, mesmo sem ser sensível", it("inbound_sweep.py"), "guarded"),
        ("sensível SEM guarda não reinicia", it("webhook_receiver.py"), "skip"),
        ("frota_dashboard: janela", it("frota_dashboard.py"), "window"),
        ("auto-response: envia a cliente", it("auto_response_v2_listener.py"), "window"),
        ("call-autoreply-outreach", it("call_autoreply_outreach.py"), "window"),
        ("followup-handler", it("followup_handler.py"), "window"),
        ("referral-outreach", it("referral_outreach.py"), "window"),
        ("plain: nome revisado (PLAIN_OK)", it("getzip_api.py"), "plain"),
        ("plain: `auto` do policy", it("chip_kpi_dashboard.py"), "plain"),
        ("plain: `symbol_restart_plain` do policy", it("extra_api.py"), "plain"),
        ("campanha de voz (KeepAlive, nenhuma lista cita): só madrugada", it("voicebot_campaign.py", label="com.urblink.voicebot-campaign-run"), "window"),
        ("daemon desconhecido: nunca plain", it("novo_daemon.py"), "window")):
    check("classe: " + name, W.classify(item, POL)[0] == want, str(W.classify(item, POL)))
check("classe: frota é janela mesmo se sumir do yaml", W.classify(it("frota_dashboard.py"), dict(POL, notify_only_locked=[]))[0] == "window")
for t, want in ((MID - 1, False), (MID, True), (MID + 3 * 3600, True), (MID + 6 * 3600 - 1, True), (MID + 6 * 3600, False)):
    check("janela 00-06 em %s" % t, W.in_window(t) is want)
check("local_port LISTEN", W.local_port("n*:8095") == "8095")
check("local_port ESTABLISHED v6", W.local_port("n[::1]:8095->[::1]:55012") == "8095")
# ── leitura do ranqueamento: ilegível é cego, nunca «nada a reiniciar» ───────────────────────────────────────────────
spec2 = importlib.util.spec_from_file_location("wsr_fresh", SCRIPT)
R = importlib.util.module_from_spec(spec2)
spec2.loader.exec_module(R)
good = {"daemon": "a.py", "label": "com.x.a", "pid": 5, "clone": "root", "reach": {"reaches": True}}
for name, ret, want in (("falhou (rc 1)", (1, ""), "blind"), ("rc 1 mesmo com JSON válido", (1, '{"guarded_symbol_confirmed": [], "guarded_closure_only": []}'), "blind"), ("não rodou", None, "blind"), ("lixo", (0, "garbage"), "blind"), ("sem a chave", (0, "{}"), "blind"),
                        ("lista torta", (0, '{"guarded_symbol_confirmed": 5, "guarded_closure_only": []}'), "blind"),
                        ("vazio legítimo", (0, '{"guarded_symbol_confirmed": [], "guarded_closure_only": []}'), "ok")):
    R.sh = lambda a, t, r=ret: r
    check("advisory " + name, R.read_advisory()[0] == want)
R.sh = lambda a, t: (0, json.dumps({"guarded_symbol_confirmed": [good, dict(good, label="a b"), dict(good, pid="5"), dict(good, reach={"reaches": "yes"}), "x"], "guarded_closure_only": [1, 2]}))
s_, (items, nclo, nbad) = R.read_advisory()
check("advisory: só o item íntegro; os 4 tortos contados; closure só contada", s_ == "ok" and len(items) == 1 and nbad == 4 and nclo == 2, str((len(items), nbad, nclo)))
# ── ps (ga-2flavjz): TRÊS estados. «Não consegui ler» não é «o processo morreu» (SKIP «já reiniciado») nem «vivo» (prova do pid novo) ───────────────────────
for name, ret, want in (("vivo (rc 0 com a linha)", (0, "00:05\n"), True), ("sem o processo (rc 1, sem saída)", (1, ""), False), ("não rodou / estourou o tempo", None, None), ("rc 2 (erro de uso)", (2, ""), None),
                        ("rc 127", (127, ""), None), ("rc 0 sem linha (contradiz o rc)", (0, ""), None), ("rc 0 só com espaço (contradiz o rc)", (0, " \n"), None), ("rc 1 com linha (contradiz o rc)", (1, "00:05\n"), None)):
    R.sh = lambda a, t, r=ret: r
    check("alive: " + name, R.alive(7) is want, repr(R.alive(7)))
# ── run_cycle ─────────────────────────────────────────────────────────────────────────────────────────────────────
A, B, C = it("getzip_api.py", 100), it("clientes_dashboard.py", 200), it("central_sender.py", 300)
w = World([A])
rc, out = run(w)
check("reinicia o plain ocioso", rc == 0 and w.kicks == [A["label"]] and st()["labels"][A["label"]]["last_ok"] == NOON, out)
check("avisa o que reiniciou", any("getzip" in n[-1] for n in w.notes))

os.makedirs(W.RECHECK_DIR, exist_ok=True)
for f in ("whatsapp_automation__wa-1", "whatsapp_automation__wa-2", "gascity__ga-9"):
    open(os.path.join(W.RECHECK_DIR, f), "w").write("1")
run(World([A]))
check("carimbos do WA apagados; o de outro store fica", sorted(os.listdir(W.RECHECK_DIR)) == ["gascity__ga-9"])
open(os.path.join(W.RECHECK_DIR, "whatsapp_automation__wa-3"), "w").write("1")
run(World([A]), state={"labels": {A["label"]: {"last_ok": NOON - 10}}})
check("sem restart, carimbos ficam", "whatsapp_automation__wa-3" in os.listdir(W.RECHECK_DIR))

def go(items, now=NOON, state=None, pids=None, pol=POL, healthy=True, **knobs):
    w = World(items, pids)
    for k, v in knobs.items():
        setattr(w, k, v)
    rc, out = run(w, now=now, pol=pol, state=state, healthy=healthy)
    return w, rc, out


def go_broken(items, **kw):
    """go() com o disco que enche no meio da rodada (break_state_on_kick / break_state_on_advisory): o .tmp do estado vira DIRETÓRIO e o gravo seguinte falha de verdade."""
    try:
        return go(items, **kw)
    finally:
        if os.path.isdir(W.STATE_FILE + ".tmp"):
            os.rmdir(W.STATE_FILE + ".tmp")


def warn_for(out, *words):
    return any("WARN" in ln and all(x in ln for x in words) for ln in out.splitlines())


W.DRY_RUN = True
w, rc, out = go([A])
W.DRY_RUN = False
check("dry-run: nada reiniciado, estado e aviso", w.kicks == [] and not w.notes and not os.path.exists(W.STATE_FILE) and "WOULD restart" in out, out)

FR = it("fronteira.py", 400)
for age, want in ((3599, []), (3600, ["com.x.fronteira"])):
    w, rc, out = go([FR], state={"labels": {"com.x.fronteira": {"last_ok": NOON - age}}})
    check("cooldown: %d s atrás" % age, w.kicks == want)
for d, want in ((1, []), (0, [A["label"]])):
    w, rc, out = go([A], state={"labels": {A["label"]: {"quarantine_until": NOON + d}}})
    check("quarentena que vence em +%d s" % d, w.kicks == want)
# o que a rodada não sabe ler ADIA (rc 0, nada reiniciado): nunca vale como «ocioso» nem «já reiniciado»
for name, kw, sub in (("checkout atrás de origin/main", {"git_rc": 1}, "atrás"), ("checkout ilegível (git rc 128)", {"git_rc": 128}, "ilegível"), ("git não rodou", {"git_rc": None}, "ilegível"),
                      ("launchctl list ilegível", {"lc_fail": True}, ""), ("cliente HTTP em voo", {"established": {100: 2}}, "cliente(s) em voo"),
                      ("lsof não rodou", {"lsof_rc": None}, "ilegível"), ("lsof rc 1 com saída (contraditório)", {"lsof_weird": True}, "ilegível"), ("lsof rc 2", {"lsof_rc": 2}, "ilegível")):
    w, rc, out = go([A], **kw)
    check("adia: " + name, w.kicks == [] and rc == 0 and sub in out, out)
w, rc, out = go([A], dead={100})
check("o processo do ranqueamento já não existe: já reiniciado, não reinicia", w.kicks == [] and "SKIP" in out and "já reiniciado" in out, out)
w, rc, out = go([A], pids={A["label"]: None})
check("sem pid vivo (não está rodando): não reinicia", w.kicks == [] and "SKIP" in out)
# ps que não responde (ga-2flavjz): ADIA com «ps ilegível», nunca «o processo não existe mais: já reiniciado»; nada é gravado para o serviço
for name, forced in (("ps não rodou", None), ("ps rc 2", (2, "")), ("ps rc 0 sem linha", (0, "")), ("ps rc 1 com linha", (1, "00:05\n"))):
    w, rc, out = go([A], ps_force={100: [forced]})
    check("adia (DEFER «ps ilegível»), não pula: " + name, w.kicks == [] and rc == 0 and "DEFER" in out and "ps ilegível" in out and "SKIP" not in out and "já reiniciado" not in out and A["label"] not in st().get("labels", {}), out)
# a prova do pid novo também lê o ps: ilegível NÃO prova (falha e para tudo, nunca aceita), e o motivo diz o que foi
for name, forced, want_in, want_out in (("ps ilegível ao procurar o pid novo", [None], ("sem pid novo vivo", "ps ilegível"), ()), ("ps diz «sem o processo» ao procurar o pid novo", [(1, "")], ("sem pid novo vivo",), ("ps ilegível",)),
                                        ("ps ilegível ao conferir a estabilidade", [(0, "00:01\n"), None], ("ps ilegível: não provei que o pid novo 1100 ficou estável",), ("sem pid novo vivo",)),
                                        ("ps diz «sem o processo» ao conferir a estabilidade", [(0, "00:01\n"), (1, "")], ("pid novo 1100 não ficou estável",), ("ps ilegível",))):
    w, rc, out = go([A], ps_force={1100: forced})
    ls = st()["labels"][A["label"]]
    check("prova do pid novo: " + name, rc == 1 and len(w.kicks) == 1 and "FAIL" in out and "PARO TUDO" in out and ls["fails"] == 1 and "last_ok" not in ls and w.notes[-1][3] == "4"
          and all(x in out for x in want_in) and not any(x in out for x in want_out), out)
w, rc, out = go([A])
check("estado que grava: nenhum WARN", "WARN" not in out, out)
w, rc, out = go([it("alfa_api.py", 1)], no_new_pid={"com.x.alfa-api"})
check("falha com estado que grava: nenhum WARN", rc == 1 and "FAIL" in out and "WARN" not in out, out)
# o disco enche DEPOIS do gravo de antes do kickstart (ga-2flavjz): o que já aconteceu não se desfaz, e o log AVISA o que a próxima rodada deixa de ver
w, rc, out = go_broken([A], break_state_on_kick=True)
check("reinício ok + disco cheio: o reinício vale (rc 0) e o WARN diz que o cooldown não ficou", w.kicks == [A["label"]] and rc == 0 and "RESTARTED" in out and warn_for(out, A["label"], "cooldown"), out)
w, rc, out = go_broken([it("alfa_api.py", 1)], break_state_on_kick=True, no_new_pid={"com.x.alfa-api"})
check("1ª falha + disco cheio: PARO TUDO como antes e o WARN diz que a contagem de falhas não ficou (ainda sem quarentena a perder)", rc == 1 and "PARO TUDO" in out and warn_for(out, "com.x.alfa-api", "contagem de falhas") and not warn_for(out, "quarentena"), out)
w, rc, out = go_broken([it("alfa_api.py", 1)], break_state_on_kick=True, no_new_pid={"com.x.alfa-api"}, state={"labels": {"com.x.alfa-api": {"fails": 1}}})
check("2ª falha + disco cheio: o WARN diz que a quarentena não ficou", rc == 1 and "PARO TUDO" in out and warn_for(out, "com.x.alfa-api", "quarentena"), out)
w, rc, out = go([A], state={"blind": 2, "blind_alerted": False})
check("leitura boa depois de rodadas cegas, estado que grava: zera sem WARN", st()["blind"] == 0 and "WARN" not in out, out)
w, rc, out = go_broken([A], state={"blind": 2, "blind_alerted": False}, break_state_on_advisory=True)
check("leitura boa depois de rodadas cegas + disco cheio: o WARN diz que a contagem não foi zerada", warn_for(out, "rodadas cegas"), out)
WR = it("wrapper_api.py", 100)                                   # wrapper .sh: pid do job (777) ≠ pid do .py (100)
w, rc, out = go([WR], pids={"com.x.wrapper-api": 777})
check("pid do job ≠ pid do .py (wrapper): reinicia e prova o pid novo contra o do job", w.kicks == ["com.x.wrapper-api"] and w.pids["com.x.wrapper-api"] == 1777)
w, rc, out = go([WR], pids={"com.x.wrapper-api": 777}, no_new_pid={"com.x.wrapper-api"})
check("wrapper cujo kickstart não trocou o pid do job: NÃO vale como reiniciado", rc == 1 and "sem pid novo vivo" in out, out)

HP = dict(POL, health_ports={"getzip_api.py": "8199"})
w, rc, out = go([A], pol=HP, healthy=False)
check("porta de saúde que não responde: falha e para", rc == 1 and "porta 8199" in out, out)
w, rc, out = go([A], pol=HP)
check("porta de saúde que responde: ok", w.kicks == [A["label"]] and st()["labels"][A["label"]]["fails"] == 0)
import urllib.error
import urllib.request
real_urlopen, W.HEALTH_TIMEOUT = urllib.request.urlopen, 0.05


class Resp:
    def __init__(self, status):
        self.status = status


def boom(*a, **k):
    raise urllib.error.URLError("conexão recusada")


for name, fake, want in (("URL fora do ar (exceção)", boom, False), ("HTTP 500", lambda *a, **k: Resp(500), False), ("HTTP 200", lambda *a, **k: Resp(200), True)):
    urllib.request.urlopen = fake
    check("porta de saúde real: " + name, REAL_HEALTHY(8199) is want)
urllib.request.urlopen = real_urlopen
w = World([A])
W.sh, W.DRY_RUN = w.sh, True
W.notify("t", "m", 3)
W.DRY_RUN = False
check("notify em dry-run não chama nada", not w.runs)

for rcg, want in ((0, [C["label"]]), (1, []), (2, []), (7, [])):             # só rc 0 libera; guarda sem resposta cai em rc 2
    w, rc, out = go([C], guard={"cs_safe.py": rcg})
    check("guarda rc %d" % rcg, w.kicks == want)

S = it("auto_response_v2_listener.py", 500)
for name, items_, now_, kw, want in (("sender fora da janela: adia", [S], NOON, {}, []), ("sender na janela, ocioso: reinicia", [S], NIGHT, {}, ["com.x.auto-response-v2-listener"]),
                                     ("sender na janela mas com cliente em voo: adia", [S], NIGHT, {"established": {500: 1}}, []),
                                     ("sensível sem guarda: nem na janela", [it("webhook_receiver.py", 600)], NIGHT, {}, [])):
    w, rc, out = go(items_, now=now_, **kw)
    check(name, w.kicks == want)
# o RELÓGIO anda durante a rodada (gate 1): a hora que vale é a de decidir e de agir, nunca a do início
START = MID + 5 * 3600 + 50 * 60                                          # 05:50 UTC, dentro da janela
w, rc, out = go([S], now=START, adv_sec=956)
check("relógio passa das 06:00 durante o ranqueamento: sender NÃO reinicia (DEFER fora da janela)", w.kicks == [] and "DEFER" in out and "fora da janela" in out, out)
w, rc, out = go([S], now=START, adv_sec=60)
check("controle: relógio ainda dentro da janela (05:51): reinicia", w.kicks == [S["label"]], out)
w, rc, out = go([S], now=MID + 6 * 3600 - 20, tick=10)                    # decide 05:59:40; as leituras de lsof levam o relógio além das 06:00
check("relógio cruza 06:00 durante as sondas de ocioso: NÃO reinicia (DEFER saiu da janela)", w.kicks == [] and "saiu da janela" in out and S["label"] not in st().get("labels", {}), out)
w, rc, out = go([FR], state={"labels": {"com.x.fronteira": {"last_ok": NOON - 3100}}}, adv_sec=956)
check("cooldown vence durante o ranqueamento: reinicia (a idade é lida na hora de decidir)", w.kicks == ["com.x.fronteira"], out)
w, rc, out = go([FR], adv_sec=956, tick=40)
ls = st()["labels"]["com.x.fronteira"]
check("last_try = hora de agir (depois do ranqueamento e das sondas); last_ok = hora em que o reinício TERMINOU", NOON + 956 < ls["last_try"] < ls["last_ok"] == T[0], str(ls))
w, rc, out = go([FR], adv_sec=956, tick=40, state={"labels": {"com.x.fronteira": {"fails": 1}}}, no_new_pid={"com.x.fronteira"})
check("2ª falha: quarantine_until = hora da falha + 6 h", st()["labels"]["com.x.fronteira"]["quarantine_until"] == T[0] + W.QUARANTINE_SEC and T[0] > NOON + 956)
# ordem: do menos ao mais sensível; um por vez
w, rc, out = go([it("frota_dashboard.py", 10), it("inbound_sweep.py", 20), it("zeta_api.py", 30), it("alfa_api.py", 40)], now=NIGHT, guard={"is_safe.py": 0})
check("ordem plain(alfa,zeta) < guardado < janela", w.kicks == ["com.x.alfa-api", "com.x.zeta-api", "com.x.inbound-sweep", "com.x.frota-dashboard"], str(w.kicks))
# falha PARA TUDO
AZ = [it("alfa_api.py", 1), it("zeta_api.py", 2)]
for name, kw in (("kickstart rc 1 (falhou)", {"kick_rc": 1}), ("pid novo nunca aparece", {"no_new_pid": {"com.x.alfa-api"}}), ("pid novo não fica estável", {"unstable": {"com.x.alfa-api"}})):
    w, rc, out = go(AZ, **kw)
    check("falha (%s) para tudo: 1 só tentativa, rc 1, aviso prio 4" % name, rc == 1 and len(w.kicks) == 1 and w.notes and w.notes[-1][3] == "4" and st()["labels"]["com.x.alfa-api"]["fails"] == 1, out)
    check("falha (%s) diz o motivo certo" % name, ("kickstart falhou" in out) == ("falhou)" in name), out)
go(AZ, no_new_pid={"com.x.alfa-api"})
go(AZ, no_new_pid={"com.x.alfa-api"}, state=st())
check("2ª falha seguida: quarentena", st()["labels"]["com.x.alfa-api"]["quarantine_until"] == NOON + W.QUARANTINE_SEC)
w, rc, out = go(AZ, state=st())
check("em quarentena o próximo serviço segue", w.kicks == ["com.x.zeta-api"] and rc == 0)
# guardado próprio do demand_dashboard
D = it("demand_dashboard.py", 700)
for rcd, want_rc in ((0, 0), (3, 0), (4, 0), (5, 0), (1, 1), (None, 1)):
    w, rc, out = go([D], own_rc=rcd)
    f = st()["labels"].get(D["label"], {}).get("fails", 0)
    check("demand guardado rc %s: rc do job %d, sem kickstart direto, falhas=%d, aviso de fila pausada só na falha" % (rcd, want_rc, want_rc),
          rc == want_rc and w.kicks == [] and f == want_rc and bool(want_rc) == any("PAUSADA" in n[-1] for n in w.notes), out)
# cego: 3 rodadas seguidas avisam UMA vez; leitura boa zera
w = World([A])
w.adv = ("blind", "ranqueamento não rodou")
for i in range(4):
    rc, _ = run(w, state=st() if i else None)
check("cego: rc 1 e UM aviso na 3ª (não na 4ª)", rc == 1 and len([n for n in w.notes if "CEGO" in n[1]]) == 1, str(w.notes))
w = World([A])
run(w, state=st())
check("leitura boa zera o contador cego", st()["blind"] == 0 and not st()["blind_alerted"])
# a contagem de rodadas cegas é de rodadas SEGUIDAS: a leitura boa sem restart também zera, e zera no arquivo
w = World([])
w.adv = ("blind", "x")
for i in range(2):
    run(w, state=st() if i else None)
check("2 rodadas cegas contadas", st()["blind"] == 2)
w2 = World([])
rc, _ = run(w2, state=st())
check("leitura boa SEM restart zera a contagem no arquivo", st()["blind"] == 0 and rc == 0)
run(w, state=st())
check("cega depois da boa recomeça em 1: sem alerta de «3 seguidas» falso", st()["blind"] == 1 and not w.notes, str(w.notes))
# estado que para de gravar no meio da rodada: nada é reiniciado (sem gravar não há cooldown)
w = World([it("alfa_api.py", 1), it("zeta_api.py", 2)])
real_save, calls = W.save_state, [0]


def flaky_save(state):
    calls[0] += 1
    return calls[0] <= 1                                 # a checagem do começo grava; a de antes do kickstart falha


W.save_state = flaky_save
rc, out = run(w)
W.save_state = real_save
check("estado que não grava antes do kickstart: não reinicia, rc 1", w.kicks == [] and rc == 1 and "STATE-ERROR sem gravar o estado antes" in out, out)
# estado ilegível ou que não grava: inerte
os.makedirs(W.STATE_DIR, exist_ok=True)
open(W.STATE_FILE, "w").write("{torto")
w = World([A])
W.sh, T[0] = w.sh, NOON
with contextlib.redirect_stdout(io.StringIO()):
    rc = W.run_cycle()
check("estado corrompido: rc 1, nada reiniciado, posto de lado", rc == 1 and w.kicks == [] and os.path.exists(W.STATE_FILE + ".corrupt"))
os.remove(W.STATE_FILE + ".corrupt")
open(W.STATE_FILE, "w").write("{torto")
W.DRY_RUN = True
with contextlib.redirect_stdout(io.StringIO()):
    W.sh, T[0] = World([A]).sh, NOON
    rc = W.run_cycle()
W.DRY_RUN = False
check("dry-run não move o estado corrompido de lugar", rc == 1 and os.path.exists(W.STATE_FILE) and not os.path.exists(W.STATE_FILE + ".corrupt"))
os.remove(W.STATE_FILE)
os.makedirs(W.STATE_FILE + ".tmp", exist_ok=True)
w = World([A])
rc, out = run(w, state=None)
check("estado que não grava: nada reiniciado", rc == 1 and w.kicks == [] and "STATE-ERROR" in out)
os.rmdir(W.STATE_FILE + ".tmp")
# processo de verdade: kill-switch e instância única
env = dict(os.environ, WSR_ENABLED="0", WSR_LOCK=os.path.join(TMP, "l"))
r = subprocess.run([sys.executable, SCRIPT], env=env, capture_output=True, text=True, timeout=30)
check("kill-switch: no-op rc 0", r.returncode == 0 and "no-op" in r.stdout)
r = subprocess.run([sys.executable, SCRIPT], env=dict(env, WSR_NOW="ontem"), capture_output=True, text=True, timeout=30)
check("WSR_NOW ilegível: o job morre na importação (rc≠0), não cai no relógio real", r.returncode != 0 and "ValueError" in r.stderr, r.stderr)
W.NOW_FIXED = 42
c42, W.NOW_FIXED = REAL_CLOCK(), None
check("clock(): WSR_NOW manda; sem ele é o relógio real", c42 == 42 and abs(REAL_CLOCK() - time.time()) < 5)
lk = open(os.path.join(TMP, "l2"), "w")
fcntl.flock(lk, fcntl.LOCK_EX)
r = subprocess.run([sys.executable, SCRIPT], env=dict(os.environ, WSR_LOCK=os.path.join(TMP, "l2")), capture_output=True, text=True, timeout=30)
check("instância única: segunda sai rc 0 sem rodar", r.returncode == 0 and "outra instância" in r.stdout)

print("OK=%d FAIL=%d" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
