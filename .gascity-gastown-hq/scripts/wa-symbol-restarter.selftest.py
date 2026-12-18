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


POL = {"sensitive_daemons": ["central_sender.py", "webhook_receiver.py"], "notify_only_locked": ["frota_dashboard.py", "demand_dashboard.py"],
       "restart_guard_scripts": {"central_sender.py": "scripts/cs_safe.py", "inbound_sweep.py": "scripts/is_safe.py"}, "health_ports": {}}


def it(daemon, pid=100, clone="root", label=None, reaches=True):
    return {"daemon": daemon, "label": label or "com.x." + daemon[:-3].replace("_", "-"), "pid": pid, "clone": clone, "stale_h": 3, "reach": {"reaches": reaches}}


class World:
    """launchctl/ps/lsof/git/guardas/notify falsos. Cada botão é um jeito de falhar."""
    def __init__(self, items, pids=None):
        self.items, self.pids, self.kicks, self.notes, self.runs = items, dict(pids or {i["label"]: i["pid"] for i in items}), [], [], []
        self.kick_rc, self.no_new_pid, self.unstable, self.lc_fail, self.git_rc = 0, set(), set(), False, 0
        self.unstable = set()
        self.established, self.lsof_rc, self.guard, self.own_rc, self.adv, self.lsof_weird, self.dead = {}, 0, {}, 0, None, False, set()

    def sh(self, argv, timeout):
        a0 = os.path.basename(argv[0])
        self.runs.append(argv)
        if a0 == "launchctl" and argv[1] == "list":
            for lab in self.unstable & set(self.kicks):
                self.pids[lab] += 1                      # crash-loop: pid novo a cada leitura depois do kick
            return None if self.lc_fail else (0, "".join("%s\t0\t%s\n" % (p if p else "-", l) for l, p in self.pids.items()))
        if a0 == "launchctl":
            lab = argv[3].split("/")[-1]
            self.kicks.append(lab)
            if self.kick_rc == 0 and lab not in self.no_new_pid:
                self.pids[lab] += 1000
            return (self.kick_rc, "")
        if a0 == "ps":
            return (1, "") if int(argv[-1]) in self.dead else (0, "00:05\n")
        if a0 == "lsof":
            pid = int(argv[argv.index("-p") + 1])
            if self.lsof_rc is None:
                return None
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
    W.read_advisory = lambda: world.adv or ("ok", ([i for i in world.items], 0, 0))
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
        rc = W.run_cycle(now)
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
        ("sem estado nem envio", it("getzip_api.py"), "plain")):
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

w = World([A])
W.DRY_RUN = True
rc, out = run(w)
W.DRY_RUN = False
check("dry-run: nada reiniciado, estado e aviso", w.kicks == [] and not w.notes and not os.path.exists(W.STATE_FILE) and "WOULD restart" in out, out)

w = World([it("fronteira.py", 400)])
rc, out = run(w, state={"labels": {"com.x.fronteira": {"last_ok": NOON - 3599}}})
check("cooldown: 3599 s atrás adia", w.kicks == [] and "DEFER" in out)
w = World([it("fronteira.py", 400)])
run(w, state={"labels": {"com.x.fronteira": {"last_ok": NOON - 3600}}})
check("cooldown: 3600 s atrás reinicia", w.kicks == ["com.x.fronteira"])
w = World([A])
run(w, state={"labels": {A["label"]: {"quarantine_until": NOON + 1}}})
check("quarentena vigente: não reinicia", w.kicks == [])
w = World([A])
run(w, state={"labels": {A["label"]: {"quarantine_until": NOON}}})
check("quarentena vencida: reinicia", w.kicks == [A["label"]])

for name, kw in (("checkout atrás de origin/main", {"git_rc": 1}), ("checkout ilegível (git rc 128)", {"git_rc": 128}), ("git não rodou", {"git_rc": None})):
    w = World([A])
    for k, v in kw.items():
        setattr(w, k, v)
    run(w)
    check("adia: " + name, w.kicks == [])
w = World([A])
w.dead = {100}
rc, out = run(w)
check("o processo do ranqueamento já não existe: já reiniciado, não reinicia", w.kicks == [] and "SKIP" in out and "já reiniciado" in out, out)
w = World([it("wrapper_api.py", 100)], pids={"com.x.wrapper-api": 777})        # wrapper .sh: pid do job (777) ≠ pid do .py (100)
run(w)
check("pid do job ≠ pid do .py (wrapper): reinicia e prova o pid novo contra o do job", w.kicks == ["com.x.wrapper-api"] and w.pids["com.x.wrapper-api"] == 1777)
w = World([it("wrapper_api.py", 100)], pids={"com.x.wrapper-api": 777})
w.no_new_pid.add("com.x.wrapper-api")
rc, out = run(w)
check("wrapper cujo kickstart não trocou o pid do job: NÃO vale como reiniciado", rc == 1 and "sem pid novo vivo" in out, out)
w = World([A])
w.lc_fail = True
rc, out = run(w)
check("launchctl list ilegível: adia, nunca reinicia às cegas", w.kicks == [] and rc == 0)
w = World([A], pids={A["label"]: None})
run(w)
check("sem pid vivo (não está rodando): não reinicia", w.kicks == [])

w = World([A])
w.established = {100: 2}
rc, out = run(w)
check("cliente HTTP em voo: adia", w.kicks == [] and "cliente(s) em voo" in out)
w = World([A])
w.lsof_rc = None
run(w)
check("lsof não rodou: adia (não vale «ocioso»)", w.kicks == [])

w = World([A])
w.lsof_weird = True
run(w)
check("lsof rc 1 com saída (contraditório): adia", w.kicks == [])
w = World([A])
rc, out = run(w, pol=dict(POL, health_ports={"getzip_api.py": "8199"}), healthy=False)
check("porta de saúde que não responde: falha e para", rc == 1 and "porta 8199" in out, out)
w = World([A])
run(w, pol=dict(POL, health_ports={"getzip_api.py": "8199"}), healthy=True)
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

w = World([C])
w.guard = {"cs_safe.py": 0}
run(w)
check("guarda rc 0: reinicia", w.kicks == [C["label"]])
for rcg in (1, 2, 7):
    w = World([C])
    w.guard = {"cs_safe.py": rcg}
    run(w)
    check("guarda rc %d: adia" % rcg, w.kicks == [])
W2 = World([C])
W2.guard = {}
run(W2)
check("guarda que não existe/rc 2: adia", W2.kicks == [])

w = World([it("auto_response_v2_listener.py", 500)])
run(w, now=NOON)
check("sender fora da janela: adia", w.kicks == [])
w = World([it("auto_response_v2_listener.py", 500)])
run(w, now=NIGHT)
check("sender na janela, ocioso: reinicia", w.kicks == ["com.x.auto-response-v2-listener"])
w = World([it("auto_response_v2_listener.py", 500)])
w.established = {500: 1}
run(w, now=NIGHT)
check("sender na janela mas com cliente em voo: adia", w.kicks == [])
w = World([it("webhook_receiver.py", 600)])
run(w, now=NIGHT)
check("sensível sem guarda: nem na janela", w.kicks == [])

# ordem: do menos ao mais sensível; um por vez
w = World([it("frota_dashboard.py", 10), it("inbound_sweep.py", 20), it("zeta_api.py", 30), it("alfa_api.py", 40)])
w.guard = {"is_safe.py": 0}
run(w, now=NIGHT)
check("ordem plain(alfa,zeta) < guardado < janela", w.kicks == ["com.x.alfa-api", "com.x.zeta-api", "com.x.inbound-sweep", "com.x.frota-dashboard"], str(w.kicks))

# falha PARA TUDO
for name, setup in (("kickstart rc 1 (falhou)", lambda w: setattr(w, "kick_rc", 1)), ("pid novo nunca aparece", lambda w: w.no_new_pid.add("com.x.alfa-api")), ("pid novo não fica estável", lambda w: w.unstable.add("com.x.alfa-api"))):
    w = World([it("alfa_api.py", 1), it("zeta_api.py", 2)])
    setup(w)
    rc, out = run(w)
    check("falha (%s) para tudo: 1 só tentativa, rc 1, aviso prio 4" % name, rc == 1 and len(w.kicks) == 1 and w.notes and w.notes[-1][3] == "4" and st()["labels"]["com.x.alfa-api"]["fails"] == 1, out)
    check("falha (%s) diz o motivo certo" % name, ("kickstart falhou" in out) == ("falhou)" in name), out)
w = World([it("alfa_api.py", 1), it("zeta_api.py", 2)])
w.no_new_pid.add("com.x.alfa-api")
run(w)
w = World([it("alfa_api.py", 1), it("zeta_api.py", 2)])
w.no_new_pid.add("com.x.alfa-api")
run(w, state=st())
check("2ª falha seguida: quarentena", st()["labels"]["com.x.alfa-api"]["quarantine_until"] == NOON + W.QUARANTINE_SEC)
w = World([it("alfa_api.py", 1), it("zeta_api.py", 2)])
rc, out = run(w, state=st())
check("em quarentena o próximo serviço segue", w.kicks == ["com.x.zeta-api"] and rc == 0)

# guardado próprio do demand_dashboard
D = it("demand_dashboard.py", 700)
for rcd, want_rc in ((0, 0), (3, 0), (4, 0), (5, 0), (1, 1), (None, 1)):
    w = World([D])
    w.own_rc = rcd
    rc, out = run(w)
    f = st()["labels"].get(D["label"], {}).get("fails", 0)
    check("demand guardado rc %s: rc do job %d, sem kickstart direto, falhas=%d" % (rcd, want_rc, want_rc), rc == want_rc and w.kicks == [] and f == want_rc, out)
    check("demand guardado rc %s: %s" % (rcd, "aviso da fila possivelmente pausada" if want_rc else "só adia (3/4/5) ou completo (0)"), bool(want_rc) == any("PAUSADA" in n[-1] for n in w.notes))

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
import contextlib, io
with contextlib.redirect_stdout(io.StringIO()):
    rc = W.run_cycle(NOON)
check("estado corrompido: rc 1, nada reiniciado, posto de lado", rc == 1 and w.kicks == [] and os.path.exists(W.STATE_FILE + ".corrupt"))
os.remove(W.STATE_FILE + ".corrupt")
open(W.STATE_FILE, "w").write("{torto")
W.DRY_RUN = True
with contextlib.redirect_stdout(io.StringIO()):
    W.sh = World([A]).sh
    rc = W.run_cycle(NOON)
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
import fcntl
lk = open(os.path.join(TMP, "l2"), "w")
fcntl.flock(lk, fcntl.LOCK_EX)
r = subprocess.run([sys.executable, SCRIPT], env=dict(os.environ, WSR_LOCK=os.path.join(TMP, "l2")), capture_output=True, text=True, timeout=30)
check("instância única: segunda sai rc 0 sem rodar", r.returncode == 0 and "outra instância" in r.stdout)

print("OK=%d FAIL=%d" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
