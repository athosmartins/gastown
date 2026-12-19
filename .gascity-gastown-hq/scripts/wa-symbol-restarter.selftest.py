#!/usr/bin/env python3
"""wa-symbol-restarter.selftest.py — selftest do wa-symbol-restarter.py (ga-ultd2lp.2). A cena mínima do bug está em
wa-symbol-restarter.repro.selftest.py (travada). Aqui: funções puras em tabela e run_cycle num mundo falso (a seam `sh`) cujo launchctl/lsof/guarda/notify
FALHAM de todo jeito. «Não consegui ler» jamais vira «ocioso», «já reiniciado» nem «nada a fazer».
Uso: python3 wa-symbol-restarter.selftest.py   (rc 0 = verde; WSR_UNDER_TEST=<cópia> roda um mutante)"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile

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


class Clock:
    """O relógio da rodada: W.clock() devolve .t. O mundo falso o ADIANTA (ranqueamento, lsof, kickstart levam tempo de verdade)."""
    def __init__(self, t):
        self.t = t

    def __call__(self):
        return self.t


class World:
    """launchctl/ps/lsof/git/guardas/notify falsos. Cada botão é um jeito de falhar."""
    clk = None

    def __init__(self, items, pids=None):
        self.items, self.pids, self.kicks, self.notes, self.runs = items, dict(pids or {i["label"]: i["pid"] for i in items}), [], [], []
        self.kick_rc, self.no_new_pid, self.unstable, self.lc_fail, self.git_rc = 0, set(), set(), False, 0
        self.unstable = set()
        self.established, self.lsof_rc, self.guard, self.own_rc, self.adv, self.lsof_weird, self.dead = {}, 0, {}, 0, None, False, set()
        self.est_rc = 0                                                                     # rc do lsof ESTABLISHED (o LISTEN segue lsof_rc)
        self.notify_rc, self.adv_takes, self.lsof_takes, self.kick_takes = 0, 0, 0, 0       # notify_rc None = não rodou; *_takes = segundos que o passo gasta no relógio
        self.ps_force = {}                              # pid -> [resposta, ...] do ps (None = não rodou): a última vale para sempre; sem entrada, o ps responde pelo `dead`
        self.break_state_on_kick = self.break_state_on_advisory = False   # o disco enche DEPOIS do kickstart / DURANTE o ranqueamento: o gravo seguinte falha com erro de SO de verdade

    def sh(self, argv, timeout):
        a0 = os.path.basename(argv[0])
        self.runs.append(argv)
        if self.clk is not None:
            self.clk.t += {"lsof": self.lsof_takes, "launchctl": self.kick_takes if argv[1] == "kickstart" else 0}.get(a0, 0)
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
                return (self.lsof_rc, "")                 # lsof saiu com rc ≠ 0 e sem saída (ex.: 2 = erro de uso/permissão): NÃO é «sem ouvinte»
            if "-sTCP:LISTEN" in argv:
                if self.lsof_weird:
                    return 1, "n*:8000\n"                 # rc 1 («nada achado») COM saída: lsof contradizendo a si mesmo
                return (0, "n*:8000\n") if pid in self.established else (1, "")
            if self.est_rc:
                return (self.est_rc, "")
            return 0, "".join("n127.0.0.1:8000->127.0.0.1:%d\n" % (50000 + i) for i in range(self.established.get(pid, 0)))
        if a0 == "git":
            return (self.git_rc, "") if self.git_rc is not None else None
        if a0 == "notify":
            self.notes.append(argv[1:])          # ['-t', título, '-p', prio, msg]
            return None if self.notify_rc is None else (self.notify_rc, "")
        if a0 == "bash":
            return None if self.own_rc is None else (self.own_rc, "")
        return (self.guard.get(os.path.basename(argv[1]), 2), "") if argv[1].endswith("_safe.py") else (0, "")


RAW = object()                                       # run(state=RAW): o arquivo de estado já está no disco como o caso o deixou; não o escreve nem o apaga


def run(world, now=NOON, pol=POL, state=None, healthy=True):
    W.sh = world.sh
    world.clk = W.clock = Clock(now)

    def advisory():
        world.clk.t += world.adv_takes                  # o ranqueamento real leva ~16 min de relógio (956 s medidos em 18/12)
        if world.break_state_on_advisory:
            os.makedirs(W.STATE_FILE + ".tmp", exist_ok=True)
        return world.adv or ("ok", ([i for i in world.items], 0, 0, 0))
    W.read_advisory = advisory
    W.load_policy = lambda: pol
    W.healthy = lambda port: healthy
    if state is RAW:
        pass
    elif state is not None:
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
        ("demand_dashboard: notify_only_locked, nunca sozinho (ga-bcldlqu)", it("demand_dashboard.py"), "skip"),
        ("central_sender: guarda emparelhada", it("central_sender.py"), "guarded"),
        ("inbound_sweep: guarda, mesmo sem ser sensível", it("inbound_sweep.py"), "guarded"),
        ("sensível SEM guarda não reinicia", it("webhook_receiver.py"), "skip"),
        ("frota_dashboard: notify_only_locked, nunca sozinho (ga-bcldlqu)", it("frota_dashboard.py"), "skip"),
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
# o piso do código (LOCKED_FLOOR) segura os dois mesmo se a política vier sem a chave/sem o nome (ga-bcldlqu): «vazio» não destrava
for dname in ("frota_dashboard.py", "demand_dashboard.py"):
    check("classe: %s segue trancado mesmo se sumir do yaml" % dname, W.classify(it(dname), dict(POL, notify_only_locked=[]))[0] == "skip")
    check("classe: %s trancado ganha da guarda de envio emparelhada" % dname, W.classify(it(dname), dict(POL, restart_guard_scripts={dname: "scripts/x.py"}))[0] == "skip")
# destravado (piso vazio E fora do yaml — a decisão do Athos, Regra 4): a mecânica de antes volta (demand pelo guardado próprio, frota na janela)
_floor = W.LOCKED_FLOOR
W.LOCKED_FLOOR = ()
try:
    check("classe: demand destravado volta ao guardado próprio", W.classify(it("demand_dashboard.py"), dict(POL, notify_only_locked=[]))[0] == "own")
    check("classe: frota destravada volta a janela", W.classify(it("frota_dashboard.py"), dict(POL, notify_only_locked=[]))[0] == "window")
    check("classe: só o piso destravado não basta, o yaml ainda tranca", W.classify(it("frota_dashboard.py"), POL)[0] == "skip")
finally:
    W.LOCKED_FLOOR = _floor
# fan-out: o símbolo terminal da prova (último elo de reach.path)
def itp(daemon, path, label=None):
    d = it(daemon, label=label)
    d["reach"] = {"reaches": True, "via": "graph", "path": path}
    return d
check("terminal: último elo do path", W.terminal_symbol(itp("a.py", ["x", "y", "z"])) == "z")
for name, bad in (("sem path", None), ("path vazio", []), ("path não é lista", "z"), ("elo não-texto", ["x", 7]), ("elo vazio", ["x", ""])):
    d = it("a.py"); d["reach"] = {"reaches": True, "path": bad} if bad is not None else {"reaches": True}
    check("terminal: %s = None (sem chave de fan-out)" % name, W.terminal_symbol(d) is None)
fan = [itp("d%d.py" % i, ["m", "hub"]) for i in range(W.HUB_MIN)]
check("fan-out: HUB_MIN serviços com o mesmo terminal = hub", W.fanout_hubs(fan) == {"hub": W.HUB_MIN})
check("fan-out: um a menos que HUB_MIN não é hub", W.fanout_hubs(fan[:-1]) == {})
check("fan-out: o mesmo serviço repetido conta uma vez", W.fanout_hubs([fan[0]] * (W.HUB_MIN + 2)) == {})
check("fan-out: itens sem path não contam (nem viram hub)", W.fanout_hubs([it("n%d.py" % i) for i in range(W.HUB_MIN + 3)]) == {})
check("fan-out: terminais diferentes não somam", W.fanout_hubs([itp("e%d.py" % i, ["s%d" % i]) for i in range(W.HUB_MIN + 3)]) == {})
check("fan-out: HUB_MIN tem piso 2", W.HUB_MIN >= 2)
# WSR_HUB_MIN=0/1/negativo não pode virar «tudo é hub» nem «todo símbolo é hub de si mesmo»: o piso vale no import
for raw in ("0", "1", "-5"):
    r = subprocess.run([sys.executable, "-I", "-c", "import importlib.util as u,sys;s=u.spec_from_file_location('w',sys.argv[1]);m=u.module_from_spec(s);s.loader.exec_module(m);print(m.HUB_MIN)", SCRIPT],
                       env=dict(os.environ, WSR_HUB_MIN=raw), capture_output=True, text=True, timeout=60)
    check("fan-out: WSR_HUB_MIN=%s → piso 2 (saiu %r)" % (raw, r.stdout.strip() or r.stderr.strip()[-80:]), r.stdout.strip() == "2")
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
R.sh = lambda a, t: (0, json.dumps({"guarded_symbol_confirmed": [good, dict(good, label="a b"), dict(good, pid="5"), dict(good, reach={"reaches": "yes"}), "x"], "guarded_closure_only": [1, 2, {"reach": {"reaches": False, "note": "SyntaxError no diff"}}, {"reach": {"reaches": False, "via": "x"}}]}))
s_, (items, nclo, nbad, nunp) = R.read_advisory()
check("advisory: só o item íntegro; os 4 tortos contados; closure só contada", s_ == "ok" and len(items) == 1 and nbad == 4 and nclo == 4, str((len(items), nbad, nclo)))
check("advisory: closure SEM PROVA (reach.note) contada à parte: 1 de 4 (o resto é cosmético ou torto)", nunp == 1, str(nunp))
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
w = World([A])
w.adv = ("ok", ([A], 5, 0, 2))
rc, out = run(w)
check("log do ranqueamento separa o closure-only sem prova do cosmético", "5 closure-only" in out and "2 deles SEM PROVA" in out, out)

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
                      ("lsof não rodou", {"lsof_rc": None}, "ilegível"), ("lsof rc 1 com saída (contraditório)", {"lsof_weird": True}, "ilegível")):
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

# ── o RELÓGIO anda durante a rodada (ga-ultd2lp.2, gate 1): a hora que vale é a de decidir e de agir, nunca a do início ──
# o ranqueamento real leva 956 s de relógio (medido 18/12): uma rodada que começa 05:50 decide às 06:06
START_NIGHT = MID + 5 * 3600 + 50 * 60                                    # 05:50:00 UTC (dentro da janela 00-06)
w, rc, out = go([S], now=START_NIGHT, adv_takes=956)
check("relógio passa das 06:00 durante o ranqueamento: sender NÃO reinicia (DEFER fora da janela)", w.kicks == [] and "DEFER" in out and "fora da janela" in out and "RESTARTED" not in out, out)
w, rc, out = go([S], now=START_NIGHT, adv_takes=60)
check("controle: o mesmo sender com o relógio ainda dentro da janela (05:51) reinicia", w.kicks == [S["label"]] and "RESTARTED" in out, out)
# as sondas de «ocioso» também levam tempo: decide em 05:59:40 e o relógio cruza 06:00 antes de agir
w, rc, out = go([S], now=MID + 6 * 3600 - 20, lsof_takes=10)
check("relógio cruza 06:00 durante as sondas de ocioso: NÃO reinicia (DEFER saiu da janela)", w.kicks == [] and "saiu da janela" in out and "RESTARTED" not in out, out)
check("  …e o estado não ganhou last_try nem last_ok de um reinício que não houve", not os.path.exists(W.STATE_FILE) or S["label"] not in st().get("labels", {}))
# o cooldown é contado do relógio de DECIDIR: 3100 s de idade no início, 4056 s depois do ranqueamento = já passou 1 h
w, rc, out = go([FR], state={"labels": {"com.x.fronteira": {"last_ok": NOON - 3100}}}, adv_takes=956)
check("cooldown vence DURANTE o ranqueamento: reinicia (idade lida na hora de decidir)", w.kicks == ["com.x.fronteira"], out)
w, rc, out = go([FR], state={"labels": {"com.x.fronteira": {"last_ok": NOON - 3100}}})
check("controle: sem o ranqueamento demorar, o mesmo cooldown ainda adia", w.kicks == [], out)
# last_ok/last_try/quarentena = hora em que se AGIU / TERMINOU (não a do início da rodada)
w, rc, out = go([FR], adv_takes=956, kick_takes=40)
ls = st()["labels"]["com.x.fronteira"]
check("last_try = hora de agir; last_ok = hora em que o reinício TERMINOU (não o início da rodada)", ls["last_try"] == NOON + 956 and ls["last_ok"] == NOON + 956 + 40, str(ls))
w, rc, out = go([FR], adv_takes=956, kick_takes=40, state={"labels": {"com.x.fronteira": {"fails": 1}}}, no_new_pid={"com.x.fronteira"})
ls = st()["labels"]["com.x.fronteira"]
check("2ª falha: quarantine_until = hora da falha + 6 h (não o início da rodada)", ls["fails"] == 2 and ls["quarantine_until"] == w.clk.t + W.QUARANTINE_SEC and w.clk.t > NOON + 956, str(ls))
# o seam ainda honra WSR_NOW (é como o repro e os mutantes rodam o script como processo)
rn = subprocess.run([sys.executable, "-c", "import importlib.util,sys;s=importlib.util.spec_from_file_location('m',sys.argv[1]);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);print(m.clock())", SCRIPT],
                    env=dict(os.environ, WSR_NOW="1797601200"), capture_output=True, text=True, timeout=30)
check("clock() honra WSR_NOW", rn.stdout.strip() == "1797601200", rn.stdout + rn.stderr)
rn = subprocess.run([sys.executable, "-c", "import importlib.util,sys,time;s=importlib.util.spec_from_file_location('m',sys.argv[1]);m=importlib.util.module_from_spec(s);s.loader.exec_module(m);print(abs(m.clock()-time.time())<5)", SCRIPT],
                    env={k: v for k, v in os.environ.items() if k != "WSR_NOW"}, capture_output=True, text=True, timeout=30)
check("clock() sem WSR_NOW é o relógio real", rn.stdout.strip() == "True", rn.stdout + rn.stderr)
# ENABLED=0 e dry-run: se um mutante deixar passar o WSR_NOW ilegível, nada real roda
rn = subprocess.run([sys.executable, SCRIPT], env=dict(os.environ, WSR_NOW="ontem", WSR_ENABLED="0", WSR_DRY_RUN="1", WSR_LOCK=os.path.join(TMP, "l-now")), capture_output=True, text=True, timeout=30)
check("WSR_NOW ilegível: o job morre antes de agir (rc ≠ 0, nada no stdout de reinício)", rn.returncode != 0 and "RESTARTED" not in rn.stdout, rn.stdout + rn.stderr)

# lsof que sai com rc 2 (erro de uso/permissão) NÃO é «sem ouvinte»: adia como ilegível, em cada uma das duas leituras
w, rc, out = go([A], lsof_rc=2)
check("lsof LISTEN rc 2: ilegível, adia (não vale como «ocioso»)", w.kicks == [] and rc == 0 and "ilegível (LISTEN)" in out, out)
w, rc, out = go([A], established={100: 0}, est_rc=2)
check("lsof ESTABLISHED rc 2: ilegível, adia", w.kicks == [] and rc == 0 and "ilegível (ESTABLISHED)" in out, out)

# ordem: do menos ao mais sensível; um por vez
w, rc, out = go([it("novo_daemon.py", 10), it("inbound_sweep.py", 20), it("zeta_api.py", 30), it("alfa_api.py", 40)], now=NIGHT, guard={"is_safe.py": 0})
check("ordem plain(alfa,zeta) < guardado < janela", w.kicks == ["com.x.alfa-api", "com.x.zeta-api", "com.x.inbound-sweep", "com.x.novo-daemon"], str(w.kicks))
# trancado nunca age, nem de madrugada, nem com o guardado próprio à mão (ga-bcldlqu)
w, rc, out = go([it("frota_dashboard.py", 10), it("demand_dashboard.py", 700), it("alfa_api.py", 40)], now=NIGHT, own_rc=0)
check("trancados (frota, demand) não reiniciam de madrugada; o resto segue", w.kicks == ["com.x.alfa-api"] and not [r for r in w.runs if r and r[0] == "bash"] and rc == 0, "%s runs=%s\n%s" % (w.kicks, w.runs, out))
check("trancado diz o porquê no log", "SKIP com.x.frota-dashboard [skip]: notify_only_locked" in out and "SKIP com.x.demand-dashboard [skip]: notify_only_locked" in out, out)
# trancado que TAMBÉM é terminal de fan-out: o motivo que fica no log é o da trava (mais forte), não o do fan-out
lk = [itp("frota_dashboard.py", ["m", "shared"], label="com.x.frota-dashboard")] + [itp("%s.py" % n, ["m", "shared"], label="com.x.%s" % n) for n in ("aa", "bb", "cc")]
for i, d in enumerate(lk):
    d["pid"] = 900 + i
w, rc, out = go(lk, now=NIGHT)
check("trancado + fan-out: nada reinicia e o log do trancado diz notify_only_locked, não fan-out", w.kicks == [] and "SKIP com.x.frota-dashboard [skip]: notify_only_locked" in out and "SKIP com.x.aa [skip]: a prova que o ranqueamento deu" in out, out)
# fan-out de ponta a ponta: HUB_MIN serviços plain com o mesmo terminal NÃO reiniciam; o de símbolo próprio reinicia
hub_items = [itp("alfa_api.py", ["m", "shared"], label="com.x.alfa-api"), itp("zeta_api.py", ["n", "shared"], label="com.x.zeta-api"),
             itp("fronteira.py", ["o", "shared"], label="com.x.fronteira"), itp("wrapper_api.py", ["p", "shared"], label="com.x.wrapper-api"), itp("chip_kpi_dashboard.py", ["proprio"], label="com.x.chip-kpi")]
for i, d in enumerate(hub_items):
    d["pid"] = 800 + i
w, rc, out = go(hub_items)
check("fan-out: os 4 que só têm o terminal compartilhado não reiniciam; o de símbolo próprio sim", w.kicks == ["com.x.chip-kpi"] and rc == 0, "%s\n%s" % (w.kicks, out))
check("fan-out: o log diz o símbolo, a contagem e que a decisão é do Mayor", "fan-out: «shared» é o terminal da prova de 4 serviços" in out and "reinício em massa é do Mayor" in out, out)
# a contagem do hub é de TODAS as classes: HUB_MIN serviços na fronteira, um deles de classe guardada, ainda é hub (nenhuma classe sai da conta)
edge = [itp("alfa_api.py", ["m", "shared"], label="com.x.alfa-api"), itp("zeta_api.py", ["n", "shared"], label="com.x.zeta-api"),
        itp("fronteira.py", ["o", "shared"], label="com.x.fronteira"), itp("central_sender.py", ["p", "shared"], label="com.x.central-sender")]
for i, d in enumerate(edge):
    d["pid"] = 600 + i
w, rc, out = go(edge, guard={"is_safe.py": 0})
check("fan-out: hub na fronteira com um guardado entre os HUB_MIN: ninguém reinicia", w.kicks == [] and rc == 0 and "fan-out: «shared» é o terminal da prova de 4 serviços" in out, "%s\n%s" % (w.kicks, out))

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

# guardado próprio do demand_dashboard: a mecânica segue testada, mas só com o serviço DESTRAVADO (piso vazio e fora do yaml). Hoje ele está trancado (ga-bcldlqu): nunca roda sozinho
D = it("demand_dashboard.py", 700)
_floor = W.LOCKED_FLOOR
W.LOCKED_FLOOR = ()
POL_DESTRAVADO = dict(POL, notify_only_locked=[])
for rcd, want_rc in ((0, 0), (3, 0), (4, 0), (5, 0), (1, 1), (None, 1)):
    w, rc, out = go([D], own_rc=rcd, pol=POL_DESTRAVADO)
    f = st()["labels"].get(D["label"], {}).get("fails", 0)
    check("demand guardado rc %s: rc do job %d, sem kickstart direto, falhas=%d, aviso de fila pausada só na falha" % (rcd, want_rc, want_rc),
          rc == want_rc and w.kicks == [] and f == want_rc and bool(want_rc) == any("PAUSADA" in n[-1] for n in w.notes), out)
W.LOCKED_FLOOR = _floor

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
W.sh = w.sh
W.clock = Clock(NOON)
import contextlib, io
with contextlib.redirect_stdout(io.StringIO()):
    rc = W.run_cycle()
check("estado corrompido: rc 1, nada reiniciado, posto de lado", rc == 1 and w.kicks == [] and os.path.exists(W.STATE_FILE + ".corrupt"))
os.remove(W.STATE_FILE + ".corrupt")
open(W.STATE_FILE, "w").write("{torto")
W.DRY_RUN = True
with contextlib.redirect_stdout(io.StringIO()):
    W.sh = World([A]).sh
    rc = W.run_cycle()
W.DRY_RUN = False
check("dry-run não move o estado corrompido de lugar", rc == 1 and os.path.exists(W.STATE_FILE) and not os.path.exists(W.STATE_FILE + ".corrupt"))
os.remove(W.STATE_FILE)
os.makedirs(W.STATE_FILE + ".tmp", exist_ok=True)
w = World([A])
rc, out = run(w, state=None)
check("estado que não grava: nada reiniciado", rc == 1 and w.kicks == [] and "STATE-ERROR" in out)
os.rmdir(W.STATE_FILE + ".tmp")

# aviso que NÃO saiu (notify rc ≠ 0 ou não rodou): WARN no log; «já avisei» só trava depois que o aviso sai
w = World([A])
w.adv, w.notify_rc = ("blind", "ranqueamento não rodou"), 1
for i in range(3):
    rc, out = run(w, state=st() if i else None)
check("cego com notify rc 1: WARN no log, NÃO trava o «já avisei»", "WARN: aviso não entregue" in out and not st().get("blind_alerted"), out)
w.notify_rc = 0
rc, out = run(w, state=st())
check("  …a rodada cega seguinte tenta de novo (2 tentativas: a 3ª falhou, a 4ª saiu) e só então trava", st().get("blind_alerted") is True and len([n for n in w.notes if "CEGO" in n[1]]) == 2, str(w.notes))
rc, out = run(w, state=st())
check("  …travado, a 5ª rodada cega não avisa de novo", len([n for n in w.notes if "CEGO" in n[1]]) == 2, str(w.notes))
w = World([A])
w.adv, w.notify_rc = ("blind", "x"), None
for i in range(3):
    rc, out = run(w, state=st() if i else None)
check("cego com notify que não rodou: WARN e sem trava", "notify sem execução" in out and not st().get("blind_alerted"), out)
w2 = World([A])
w2.notify_rc = 1
W.sh = w2.sh
check("notify() devolve False quando o comando falha", W.notify("t", "m", 3) is False)
w2.notify_rc = 0
check("notify() devolve True quando saiu", W.notify("t", "m", 3) is True)

# STATE-ERROR é rodada cega: estado corrompido conta 1 (e se recupera: o arquivo é posto de lado, a próxima rodada lê limpo)
os.makedirs(W.STATE_DIR, exist_ok=True)
open(W.STATE_FILE, "w").write("{torto")
w = World([A])
W.sh = w.sh
W.clock = w.clk = Clock(NOON)
with contextlib.redirect_stdout(io.StringIO()) as _o:
    rc = W.run_cycle()
check("estado corrompido conta como rodada cega (blind=1 no estado novo)", rc == 1 and os.path.exists(W.STATE_FILE) and st().get("blind") == 1, str(st() if os.path.exists(W.STATE_FILE) else None))
for leftover in (W.STATE_FILE + ".corrupt", W.STATE_FILE):
    if os.path.exists(leftover):
        os.remove(leftover)
# estado que NÃO grava: conta e AVISA a cada rodada (não há onde travar o «já avisei»)
os.makedirs(W.STATE_FILE + ".tmp", exist_ok=True)
w = World([A])
rc, out = run(w, state=None)
rc2, out2 = run(w, state=None)
check("estado que não grava: rodada cega com aviso prio 4 a CADA rodada (2 rodadas = 2 avisos)", rc == 1 and rc2 == 1 and len([n for n in w.notes if "CEGO" in n[1] and n[3] == "4"]) == 2 and "WARN: estado não grava" in out, out + str(w.notes))
os.rmdir(W.STATE_FILE + ".tmp")

# estado com forma torta (labels[x] não-dict, campo não numérico, blind não inteiro): ilegível, nunca AttributeError/TypeError no meio da rodada
for name, bad in (("labels[x] = lista", {"labels": {"com.x.getzip-api": [1]}}), ("last_ok texto", {"labels": {"com.x.getzip-api": {"last_ok": "ontem"}}}),
                  ("blind texto", {"labels": {}, "blind": "2"}), ("fails booleano", {"labels": {"com.x.getzip-api": {"fails": True}}}), ("raiz lista", [1, 2])):
    os.makedirs(W.STATE_DIR, exist_ok=True)
    open(W.STATE_FILE, "w").write(json.dumps(bad))
    w = World([A])
    W.sh = w.sh
    W.clock = w.clk = Clock(NOON)
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            rc = W.run_cycle()
        crashed = None
    except Exception as e:  # noqa: BLE001 — é exatamente o que o caso procura
        rc, crashed = None, repr(e)
    check("estado torto (%s): rc 1, nada reiniciado, sem exceção" % name, crashed is None and rc == 1 and w.kicks == [], str(crashed))
    if os.path.exists(W.STATE_FILE + ".corrupt"):
        os.remove(W.STATE_FILE + ".corrupt")
    if os.path.exists(W.STATE_FILE):
        os.remove(W.STATE_FILE)

# ga-f0gejxu — estado que não dá para LER (não só JSON torto): o arquivo guarda cooldown e quarentena, e a rodada cega nunca o sobrescreve sem deixar o original
GOODST = {"labels": {A["label"]: {"last_ok": NOON - 600, "last_try": NOON - 600, "fails": 2, "quarantine_until": NOON + 3600}}}
GOODB = json.dumps(GOODST).encode()


def slurp(path):
    """os bytes do arquivo, ou None se não existe: caso que falha vira FAIL com nome, não um traceback que esconde os outros."""
    try:
        return open(path, "rb").read()
    except OSError:
        return None


def raw_state(b):
    os.makedirs(W.STATE_DIR, exist_ok=True)
    for f in (W.STATE_FILE, W.STATE_FILE + ".corrupt"):
        if os.path.isdir(f):
            os.rmdir(f)
        elif os.path.exists(f):
            os.remove(f)
    open(W.STATE_FILE, "wb").write(b)


def sem_leitura(w, rounds=1):
    """roda `rounds` rodadas com o `open` do módulo levantando PermissionError só para o arquivo de estado (erro de SO de verdade, no lugar do SO)."""
    real_open = open

    def negado(path, *a, **k):
        if path == W.STATE_FILE and not any(c in (a[0] if a else k.get("mode", "r")) for c in "wax+"):
            raise PermissionError(13, "Permission denied", path)
        return real_open(path, *a, **k)
    W.open = negado
    try:
        return [run(w, state=RAW) for _ in range(rounds)]
    finally:
        del W.open


# bytes que não são UTF-8: a leitura DEU (UnicodeDecodeError), o conteúdo é lixo → posto de lado inteiro, conta 1 rodada cega, a rodada seguinte lê limpo
raw_state(b"\xff\xfe" + GOODB)
w = World([A])
rc, out = run(w, state=RAW)
check("estado não-UTF-8: rc 1, nada reiniciado", rc == 1 and w.kicks == [], out)
check("estado não-UTF-8: os bytes originais ficam em .corrupt", slurp(W.STATE_FILE + ".corrupt") == b"\xff\xfe" + GOODB)
check("estado não-UTF-8: conta como rodada cega (blind=1 no estado novo)", st().get("blind") == 1, str(st()))
rc, out = run(World([A]), state=RAW)
check("  …a rodada seguinte lê o estado novo limpo e zera a contagem cega", st().get("blind", 0) == 0 and "STATE-ERROR" not in out, out)
raw_state(b"\xff\xfe" + GOODB)
W.DRY_RUN = True
rc, out = run(World([A]), state=RAW)
W.DRY_RUN = False
check("dry-run não move o estado não-UTF-8", rc == 1 and slurp(W.STATE_FILE) == b"\xff\xfe" + GOODB and not os.path.exists(W.STATE_FILE + ".corrupt"), out)

# erro de leitura do SO (permissão, E/S): o arquivo NÃO é sobrescrito nem posto de lado; nada reinicia; o aviso sai a CADA rodada (não há onde contar nem travar)
raw_state(GOODB)
w = World([A])
(rc, out), (rc2, out2) = sem_leitura(w, rounds=2)
check("estado sem leitura: rc 1, nada reiniciado, os dois avisos prio 4 saíram (um por rodada)", rc == rc2 == 1 and w.kicks == [] and len([n for n in w.notes if "CEGO" in n[1] and n[3] == "4"]) == 2, out + str(w.notes))
check("estado sem leitura: o arquivo segue byte a byte o que era e nada foi posto de lado", slurp(W.STATE_FILE) == GOODB and not os.path.exists(W.STATE_FILE + ".corrupt"))
check("estado sem leitura: o log diz STATE-ERROR e WARN «deixado como está»", "STATE-ERROR" in out and "WARN: estado ilegível deixado como está" in out, out)
rc, out = run(w, state=RAW)
check("  …a leitura volta: a quarentena que o arquivo guardava vale (SKIP, nenhum kickstart)", rc == 0 and w.kicks == [] and "em quarentena" in out and st() == GOODST, out)
w = World([A])
W.DRY_RUN = True
(rc, out), = sem_leitura(w)
W.DRY_RUN = False
check("dry-run com estado sem leitura: rc 1, arquivo intacto, nenhum aviso", rc == 1 and slurp(W.STATE_FILE) == GOODB and w.notes == [], out + str(w.notes))
os.remove(W.STATE_FILE)
os.makedirs(W.STATE_FILE)
check("load_state: um diretório no lugar do arquivo (OSError) não é «vazio» nem «lixo»: KEEP", W.load_state() is getattr(W, "KEEP", "sem KEEP"))
os.rmdir(W.STATE_FILE)
check("load_state: arquivo ausente = {} (1ª rodada), não KEEP", W.load_state() == {})

# conteúdo ruim que NÃO se consegue pôr de lado (.corrupt é um diretório): sem cópia dos bytes não se regrava por cima — mesmo tratamento do estado sem leitura
raw_state(b"{torto")
os.makedirs(W.STATE_FILE + ".corrupt")
w = World([A])
rc, out = run(w, state=RAW)
check("estado torto que não vai para .corrupt: rc 1, nada reiniciado, arquivo intacto, aviso prio 4", rc == 1 and w.kicks == [] and slurp(W.STATE_FILE) == b"{torto" and len([n for n in w.notes if "CEGO" in n[1] and n[3] == "4"]) == 1, out + str(w.notes))
os.rmdir(W.STATE_FILE + ".corrupt")
os.remove(W.STATE_FILE)

# «já avisei» que não grava DEPOIS do aviso entregue: WARN no log, o travamento não ficou, e a rodada cega seguinte avisa de novo
raw_state(json.dumps(dict(GOODST, blind=W.BLIND_AFTER - 1)).encode())
w = World([A])
w.adv = ("blind", "ranqueamento não rodou")
real_save = W.save_state
W.save_state = lambda s: False if w.notes else real_save(s)       # o gravo de ANTES do aviso funciona; o de DEPOIS (aviso já entregue) falha
rc, out = run(w, state=RAW)
W.save_state = real_save
check("«já avisei» que não grava: o aviso saiu uma vez e o log diz WARN", len([n for n in w.notes if "CEGO" in n[1]]) == 1 and "WARN: estado NÃO gravado: o «já avisei» não ficou no arquivo" in out, out + str(w.notes))
check("  …o travamento não ficou no arquivo (blind_alerted ausente)", not st().get("blind_alerted"), str(st()))
rc, out = run(w, state=RAW)
check("  …a rodada cega seguinte avisa de novo e agora trava", len([n for n in w.notes if "CEGO" in n[1]]) == 2 and st().get("blind_alerted") is True, str(w.notes))
os.remove(W.STATE_FILE)

# processo de verdade: kill-switch e instância única
env = dict(os.environ, WSR_ENABLED="0", WSR_LOCK=os.path.join(TMP, "l"))
r = subprocess.run([sys.executable, SCRIPT], env=env, capture_output=True, text=True, timeout=30)
check("kill-switch: no-op rc 0", r.returncode == 0 and "no-op" in r.stdout)
import fcntl
lk = open(os.path.join(TMP, "l2"), "w")
fcntl.flock(lk, fcntl.LOCK_EX)
r = subprocess.run([sys.executable, SCRIPT], env=dict(os.environ, WSR_LOCK=os.path.join(TMP, "l2")), capture_output=True, text=True, timeout=30)
check("instância única: segunda sai rc 0 sem rodar", r.returncode == 0 and "outra instância" in r.stdout)

print("OK=%d FAIL=%d" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
