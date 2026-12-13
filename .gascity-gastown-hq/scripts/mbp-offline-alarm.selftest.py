#!/usr/bin/env python3
"""mbp-offline-alarm.selftest.py — ga-h0kb7dg: o vigia que avisa o Mayor quando o MBP não responde e o engine ainda lista sessão dele.

Hermético: gc/bd/notify e a sonda de rede são dublês; só o soquete de loopback e o processo real (no fim) tocam o SO. A falha injetada é REAL onde dá: um DIRETÓRIO no lugar
do `.tmp` do estado (a escrita falha, a leitura segue boa), bytes que não decodificam, o RST de uma porta fechada.
Uso:  python3 mbp-offline-alarm.selftest.py     (rc 0 = verde; MOA_UNDER_TEST=<cópia> roda um mutante)
"""
import contextlib, errno, fcntl, importlib.util, io, json, os, plistlib, re, shutil, socket, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("MOA_UNDER_TEST", os.path.join(HERE, "mbp-offline-alarm.py"))
_spec = importlib.util.spec_from_file_location("moa_under_test", SCRIPT)
W = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(W)

OK, BAD, GROUPS = [0], [], []
TMP = tempfile.mkdtemp(prefix="moa-selftest-")
NOW, ROUND = 1_790_000_000, 331  # ROUND = o StartInterval do plist
W.STATE_PATH, W.LOCK_PATH = os.path.join(TMP, "state.json"), os.path.join(TMP, "lock")
W.GC_BIN, W.BD_BIN, W.NOTIFY_BIN, W.STORE, W.MAYOR, W.DRY_RUN = "gc", "bd", "notify", "/wa", "mayor/", False
BLOCK = W.STATE_PATH + ".tmp"
CFG = os.path.join(TMP, "session-ssh.json")       # o arquivo do PROVIDER (hosts.mbp.ssh): o mundo falso tem o mesmo nome do Tailscale que o mbp-host.sh
with open(CFG, "w") as f:
    json.dump({"hosts": {"mbp": {"ssh": "athos@ts.h"}, "hetzner": {"ssh": "hetzner-teste"}}}, f)
os.environ["GC_SSH_CONFIG"] = CFG
MBP1, MBP2 = "wa-worker-remote-mbp-1", "wa-worker-remote-mbp-2"
DELIVERED, QUEUED = (0, '{"ok": true, "outcome": "delivered"}'), (0, '{"ok": true, "outcome": "queued"}')
STATE0 = dict(since=None, last=None, band=-1, blind=0, blind_notified=False)

def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print("  FAIL %s %s" % (name, extra))

def group(fn):
    GROUPS.append(fn)
    return fn

def row(ident, state="active", **kw):
    """A linha REAL do `gc session list --json`: as 20 chaves (nunca só as que o código lê)."""
    r = dict(agent_name=ident, alias=ident, attached=False, closed=False, command="claude", created_at="2026-12-13T09:00:00Z", id="ga-wisp-" + ident[-4:],
             last_active="2026-12-13T09:30:00Z", last_nudge_delivered_at="", name=ident, provider="claude", resume_flag="--resume", resume_style="flag", rig="whatsapp_automation",
             session_key="k", session_name=ident + "-gawisp1", state=state, template=re.sub(r"-\d$", "", ident), title="t", work_dir="/w")
    r.update(kw)
    return r

def roster(*rows):
    return (0, json.dumps({"schema_version": "1", "filters": {}, "sessions": list(rows), "summary": {"total": len(rows)}}))

def beads(*pairs):
    return (0, json.dumps([{"id": i, "status": "in_progress", "assignee": a} for i, a in pairs]))

class World:
    """gc/bd/notify de mentira. rows = linhas do roster (ou o par (rc, texto) cru, ou None = não rodou); probe = estado das duas sondas (texto, ou {host: estado}); on_send roda em cada nudge/notify."""
    def __init__(self, rows=(), probe="down", bd=None, nudge=DELIVERED, notify=(0, ""), on_send=None):
        self.rows, self.probe, self.nudge, self.notify, self.on_send, self.calls = rows, probe, nudge, notify, on_send, []
        self.bd = beads(("wa-b1", MBP1)) if bd is None else bd

    def __call__(self, argv, timeout):
        self.calls.append(argv)
        if argv[:3] == ["gc", "session", "list"]:
            return self.rows if self.rows is None or isinstance(self.rows, tuple) else roster(*self.rows)
        if argv[0] == "bd":
            return self.bd
        if self.on_send:
            self.on_send()
        return self.nudge if argv[0] == "gc" else self.notify

    def sent(self, prog):
        return [c for c in self.calls if c[0] == prog and (prog != "gc" or "nudge" in c)]

    def out(self):
        return (len(self.sent("gc")), len(self.sent("notify")))

LIVE = [row(MBP1, "asleep"), row(MBP2)]

def fresh():
    for q in (W.STATE_PATH, W.STATE_PATH + ".corrupt"):     # o BLOCK (disco quebrado) é só de break_disk/fix_disk
        if os.path.isdir(q):
            shutil.rmtree(q)
        elif os.path.exists(q):
            os.remove(q)

def put(v):
    """Limpa e grava o arquivo de estado: o JSON de `v`, ou o texto/bytes crus."""
    fresh()
    with open(W.STATE_PATH, "wb" if isinstance(v, bytes) else "w") as f:
        if isinstance(v, (str, bytes)):
            f.write(v)
        else:
            json.dump(v, f)

def state():
    with open(W.STATE_PATH) as f:
        return json.load(f)

def break_disk():
    os.makedirs(BLOCK, exist_ok=True)

def fix_disk():
    if os.path.isdir(BLOCK):
        os.rmdir(BLOCK)

def go(world, k=0):
    W._run, W.HOSTS = world, [("ts", "ts.h"), ("lan", "lan.h")]
    W._probe = lambda h: world.probe if isinstance(world.probe, str) else world.probe[h]
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = W.run_cycle(NOW + k * ROUND)
    return rc, buf.getvalue()

def once(k=0, st="armed", dry=False, **kw):
    """A rodada k. st="armed": episódio aberto há 700 s (a faixa 0 de pé); dict: esse estado; None: o que já está no disco. kw vai para o World (rows=LIVE, probe="down" por padrão)."""
    if st:
        put(dict(STATE0, **(dict(since=NOW - 700, last=NOW - ROUND) if st == "armed" else st)))
    W.DRY_RUN = dry
    w = World(**dict(dict(rows=LIVE), **kw))
    rc, log = go(w, k)
    W.DRY_RUN = False
    return w, rc, log

def txt(w):
    return " ".join(w.sent("gc")[0]) if w.sent("gc") else ""

def feed(res):
    W._run = lambda argv, t: res

@group
def g_pure():
    R, blank = row, dict(alias="", name="", session_name="", agent_name="", template="")
    cases = [("alias do MBP", R(MBP1), True), ("asleep conta: é como o engine lê o ssh que caiu", R(MBP1, "asleep"), True), ("quarantined conta", R(MBP2, "quarantined"), True),
             ("state ausente conta (lado que avisa)", R(MBP1, state=None), True), ("sessão de teste do MBP", R("remote-test-remote-mbp-1"), True),
             ("closed=true fora", R(MBP1, closed=True), False), ("closed truthy (1) fora, como no guard", R(MBP1, closed=1), False), ("state closed fora", R(MBP1, "closed"), False),
             ("state archived fora", R(MBP1, "archived"), False), ("state failed-create fora", R(MBP1, "failed-create"), False), ("FAILED-CREATE em maiúscula também", R(MBP1, "FAILED-CREATE"), False),
             ("Hetzner", R("wa-worker-remote-1"), False), ("dog do Hetzner", R("dog-remote-gawispa4dr67"), False), ("outro host", R("gate-reviewer-remote-mini16-1"), False),
             ("sem delimitador depois de mbp", R("wa-worker-remote-mbpx-1"), False), ("crew local", R("thies-wa"), False), ("prefixo colado (xremote-mbp)", R("xremote-mbp-1"), False)]
    cases += [("só a chave %s identifica (%s)" % (k, v), R("x", **dict(blank, **{k: v})), True) for k in blank for v in ("wa-worker-remote-mbp", "gate-reviewer-remote-mbp-adhoc-0123456789")]
    for d, r, want in cases:
        check("mbp_sessions: " + d, bool(W.mbp_sessions([r])) == want, str(W.mbp_sessions([r])))
    got = W.mbp_sessions([row(MBP2), None, "x", 3, row(MBP1, "ASLEEP")])
    check("mbp_sessions: ordenada por nome, estado normalizado, lixo no roster ignorado", got == [(MBP1, "asleep"), (MBP2, "active")], str(got))
    got = [n for n, _ in W.mbp_sessions([row("wa-worker-remote-mbp-%d" % i) for i in (6, 5, 4, 3, 2, 1)])]
    check("mbp_sessions: 6 sessões em ordem inversa saem ordenadas (set não tem ordem)", got == ["wa-worker-remote-mbp-%d" % i for i in (1, 2, 3, 4, 5, 6)], str(got))
    evil = W.mbp_sessions([row("wa-worker-remote-mbp-1\nFALSO: tudo certo " + "x" * 100)])
    check("mbp_sessions: nome com quebra de linha e 100+ caracteres é saneado antes de entrar em log, estado e aviso", len(evil) == 1 and "\n" not in evil[0][0] and len(evil[0][0]) <= 80, str(evil))
    for age, want in [(-5, -1), (0, -1), (599, -1), (600, 0), (3599, 0), (3600, 1), (21599, 1), (21600, 2), (86399, 2), (86400, 3), (10 ** 9, 3)]:
        check("band_of(%d) = %d" % (age, want), W.band_of(age) == want, str(W.band_of(age)))
    check("os limites do plano: 10 min, 1 h, 6 h, 24 h", tuple(W.BANDS) == (600, 3600, 21600, 86400), str(W.BANDS))
    check("o veredito não é mais «qualquer nome responde»: reach_of não existe (a sonda do provider decide sozinha)", not hasattr(W, "reach_of"))
    for sec, want in [(662, "11 min"), (3599, "59 min"), (3600, "1.0 h"), (3700, "1.0 h"), (90000, "25.0 h")]:
        check("_h(%d) = %s" % (sec, want), W._h(sec) == want, W._h(sec))
    os.environ.pop("MOA_X", None)
    for v, want in [(None, 10), ("", 10), ("abc", 10), ("5", 10), ("-3", 10), ("60", 60), ("700", 700)]:
        if v is not None:
            os.environ["MOA_X"] = v
        check("_int_env(%r): ausente/ilegível/abaixo do mínimo = padrão" % (v,), W._int_env("MOA_X", 10, 60) == want, str(W._int_env("MOA_X", 10, 60)))
    os.environ.pop("MOA_X", None)
    ts, lan = [re.search(r"%s=\$\{%s:-([^}]+)\}" % (k, k), open(os.path.join(HERE, "mbp-host.sh")).read()).group(1).split("@", 1)[-1] for k in ("MBP_TS_HOST", "MBP_LAN_HOST")]
    check("_hosts: os padrões são os do mbp-host.sh (os mesmos nomes que o provider e o mbp-run.sh falam)", W._hosts({}) == [("tailscale", ts), ("lan", lan)], str(W._hosts({})))
    got = W._hosts({"MBP_TS_HOST": "u@a.b", "MBP_LAN_HOST": ""})
    check("_hosts: variável do ambiente vence, user@ cai, vazio volta ao padrão", got == [("tailscale", "a.b"), ("lan", lan)], str(got))
    fb, p2 = (W.HOSTS[0][1], "fallback"), os.path.join(TMP, "p2.json")

    def prov(body, path=p2):
        os.environ["GC_SSH_CONFIG"] = path
        if body is not None:
            with open(path, "wb" if isinstance(body, bytes) else "w") as f:
                f.write(body) if isinstance(body, (str, bytes)) else json.dump(body, f)
        with contextlib.redirect_stdout(io.StringIO()) as buf:
            return W._provider_host(), buf.getvalue()
    for d, body, want in [("hosts.mbp.ssh, user@ cai (o do provider, não o nome do mbp-host.sh)", {"hosts": {"mbp": {"ssh": "athos@prov.h"}, "x": {"ssh": "o@outro"}}}, ("prov.h", "config")), ("sem user@", {"hosts": {"mbp": {"ssh": "prov.h"}}}, ("prov.h", "config")),
                          ("sem o host mbp", {"hosts": {"hetzner": {"ssh": "hetzner-teste"}}}, fb), ("ssh que não é texto", {"hosts": {"mbp": {"ssh": 5}}}, fb), ("ssh vazio", {"hosts": {"mbp": {"ssh": ""}}}, fb),
                          ("ssh «user@» sem host", {"hosts": {"mbp": {"ssh": "athos@"}}}, fb), ("hosts que não é objeto", {"hosts": [1]}, fb), ("raiz que é lista", [1], fb), ("lixo", "{not json", fb),
                          ("bytes que não decodificam", b"\xff\xfe\x00{", fb), ("aninhamento que estoura a recursão", b"[" * 200000, fb)]:
        got, log = prov(body)
        check("_provider_host: %s" % d, got == want and ("WARN" in log) == (want[1] == "fallback"), "%s %s" % (got, log))
    got, log = prov(None, os.path.join(TMP, "naoexiste.json"))
    check("_provider_host: arquivo ausente = fallback no Tailscale, dito no log (nunca «MBP de pé» nem alvo inventado)", got == fb and "WARN" in log and "Tailscale (%s)" % W.HOSTS[0][1] in log, "%s %s" % (got, log))
    os.mkdir(os.path.join(TMP, "dir.json"))
    got, log = prov(None, os.path.join(TMP, "dir.json"))
    check("_provider_host: um diretório no lugar do arquivo (OSError) = fallback, dito no log", got == fb and "WARN" in log, "%s %s" % (got, log))
    city2 = os.path.join(TMP, "city2")
    os.makedirs(os.path.join(city2, ".gc"))
    with open(os.path.join(city2, ".gc", "session-ssh.json"), "w") as f:
        json.dump({"hosts": {"mbp": {"ssh": "athos@viaCidade.h"}}}, f)
    keep_city, W.CITY, os.environ["GC_SSH_CONFIG"] = W.CITY, city2, ""
    got = W._provider_host()
    W.CITY = keep_city
    check("_provider_host: sem GC_SSH_CONFIG (ou vazio) lê <cidade>/.gc/session-ssh.json, o caminho padrão do provider", got == ("viaCidade.h", "config"), str(got))
    os.environ["GC_SSH_CONFIG"] = CFG
    prov_src = open(os.path.join(HERE, "gc-session-ssh")).read()
    check("o arquivo, a chave e a variável são os que o gc-session-ssh lê (hosts.<host>.ssh em GC_SSH_CONFIG ou .gc/session-ssh.json), e o ssh dele termina no cfg.ssh sem proxy nem .local",
          'os.environ.get("GC_SSH_CONFIG") or os.path.join(city, ".gc", "session-ssh.json")' in prov_src and 'self.ssh = self.need(h, "ssh", HOST_RE)' in prov_src and "cfg.ssh_opts + [cfg.ssh]" in prov_src
          and "ProxyJump" not in prov_src and "macbook-pro" not in prov_src, "o provider mudou: reconfira a regra «o provider usa só hosts.mbp.ssh»")
    for d, raw, want in [("objeto", '{"a": 1}', {"a": 1}), ("aviso antes", 'WARN x\nWARN y\n{"a": 1}\n', {"a": 1}), ("aviso que parece lista antes", '[warn] cache frio\n{"a": 1}', {"a": 1}),
                         ("resumo depois", '[1, 2]\nresumo: 2 beads', [1, 2]), ("JSON indentado", '  {"a": 1}', {"a": 1}), ("aninhamento que estoura a recursão", "[" * 200000, None), ("vazio", "", None),
                         ("só espaço", "  \n", None), ("None", None, None), ("cortado", '{"a": ', None), ("lixo", "garbage", None), ("número solto não é lista nem objeto", "3", None)]:
        check("_loads: " + d, W._loads(raw) == want, repr(W._loads(raw)))

@group
def g_state_shape():
    bad = [("não é objeto", [1]), ("falta chave", {k: v for k, v in STATE0.items() if k != "band"}), ("since texto", dict(STATE0, since="5", last=5)), ("since bool", dict(STATE0, since=True, last=5)),
           ("since negativo", dict(STATE0, since=-1, last=5)), ("since float", dict(STATE0, since=5.5, last=5)), ("since sem last", dict(STATE0, since=5)), ("last sem since", dict(STATE0, last=5)),
           ("band -2", dict(STATE0, band=-2)), ("band 4", dict(STATE0, band=4)), ("band bool", dict(STATE0, band=True)), ("blind negativo", dict(STATE0, blind=-1)), ("blind bool", dict(STATE0, blind=True)),
           ("blind_notified 1", dict(STATE0, blind_notified=1)), ("texto JSON que contém os nomes das chaves", "since last band blind blind_notified")]
    for d, v in [("vazio", STATE0), ("episódio aberto", dict(STATE0, since=5, last=9, band=3, blind=2, blind_notified=True)), ("chave extra é ignorada", dict(STATE0, futuro=1))]:
        put(v)
        check("_load_state: " + d, W._load_state() == {k: v[k] for k in STATE0}, str(W._load_state()))
    fresh()
    check("_load_state: arquivo ausente = estado vazio (1ª rodada), não ilegível", W._load_state() == W._empty_state() == STATE0, str(W._load_state()))
    for d, v in bad:
        put(json.dumps(v))
        check("_load_state: forma errada (%s) = ilegível" % d, W._load_state() is None, str(W._load_state()))
    for d, blob in [("lixo", b"{not json"), ("bytes que não decodificam", b"\xff\xfe\x00{"), ("aninhamento que estoura a recursão", b"[" * 200000)]:
        put(blob)
        check("_load_state: %s = ilegível, sem levantar" % d, W._load_state() is None)
    fresh()
    os.mkdir(W.STATE_PATH)
    check("_load_state: um diretório no lugar do arquivo (OSError) = ilegível", W._load_state() is None)
    fresh()

@group
def g_sh():
    check("_sh: devolve (rc, stdout) do processo real", W._sh([sys.executable, "-c", "print(7)"], 20) == (0, "7\n"))
    check("_sh: rc ≠ 0 é resposta, não falha", W._sh([sys.executable, "-c", "import sys; sys.exit(3)"], 20) == (3, ""))
    real = W.subprocess.run
    try:
        for exc in (subprocess.TimeoutExpired("gc", 1), FileNotFoundError("gc"), PermissionError("gc"), OSError("boom")):
            def boom(*a, _e=exc, **k):
                raise _e
            W.subprocess.run, W._run = boom, None
            with contextlib.redirect_stdout(io.StringIO()):
                got = W._sh(["gc"], 1)
            check("_sh: %s = None (não rodou), nunca levanta" % type(exc).__name__, got is None, str(got))
    finally:
        W.subprocess.run = real

@group
def g_probe():
    real, seen = W.socket.create_connection, []

    class Conn:
        closed = 0

        def close(self):
            Conn.closed += 1

    def fake(exc):
        def f(addr, timeout=None, *a, **k):
            seen.append((addr, timeout))
            if exc is not None:
                raise exc
            return Conn()
        return f
    table = [("conectou", None, "up"), ("tempo esgotado", socket.timeout("t"), "down"), ("RST: o host vive, o sshd não responde", ConnectionRefusedError(), "down"), ("nome não resolve", socket.gaierror(-2, "x"), "down"),
             ("sem rota", OSError(errno.EHOSTUNREACH, "x"), "down"), ("rede inalcançável", OSError(errno.ENETUNREACH, "x"), "down"), ("host fora", OSError(errno.EHOSTDOWN, "x"), "down"),
             ("ETIMEDOUT", OSError(errno.ETIMEDOUT, "x"), "down"), ("PermissionError é política local, não prova nada do MBP", PermissionError(errno.EPERM, "x"), "unknown"),
             ("EADDRNOTAVAIL", OSError(errno.EADDRNOTAVAIL, "x"), "unknown"), ("bug do código", RuntimeError("x"), "unknown")]
    try:
        for d, exc, want in table:
            W.socket.create_connection = fake(exc)
            got = W._tcp_probe("h.example")
            check("_tcp_probe: %s = %s" % (d, want), got == want, got)
        check("_tcp_probe: conectou e fechou o soquete (sem vazar)", Conn.closed == 1, str(Conn.closed))
        check("_tcp_probe: fala com host:PORT com o prazo PROBE_S (porta 22, 3 s: o plist e o teto do ciclo contam com eles)", seen[0] == (("h.example", W.PORT), W.PROBE_S) and (W.PORT, W.PROBE_S, W.ROSTER_TIMEOUT, W.CALL_TIMEOUT, W.BD_TIMEOUT) == (22, 3, 150, 40, 60), str(seen[0]))
        check("o pior caso de um run (roster + 2 sondas de 2×PROBE_S + bd + nudge + notify) cabe no StartInterval do plist", W.ROSTER_TIMEOUT + 4 * W.PROBE_S + W.BD_TIMEOUT + 2 * W.CALL_TIMEOUT < ROUND)
        old, W.PROBE_S = W.PROBE_S, 0.2
        W.socket.create_connection = lambda *a, **k: time.sleep(5)
        t0 = time.time()
        got = W._tcp_probe("h.example")
        W.PROBE_S = old
        check("_tcp_probe: resolvedor pendurado = sem resposta no relógio de parede (down), não trava a rodada", got == "down" and time.time() - t0 < 3, "%s %.1fs" % (got, time.time() - t0))
    finally:
        W.socket.create_connection = real
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(1)
    W.PORT = srv.getsockname()[1]
    check("_tcp_probe: soquete de loopback real que escuta = up", W._tcp_probe("127.0.0.1") == "up")
    srv.close()
    check("_tcp_probe: a mesma porta fechada (RST de verdade) = down", W._tcp_probe("127.0.0.1") == "down")
    W.PORT = 22

@group
def g_reads():
    ok, calls = roster(row(MBP1), row("wa-worker-remote-1")), []
    for d, res, n in [("roster", ok, 2), ("aviso antes do JSON", (0, "WARN x\n" + ok[1]), 2), ("lista pura, forma antiga", (0, json.dumps([row(MBP1)])), 1), ("rc 1", (1, ok[1]), None), ("não rodou", None, None),
                      ("vazio", (0, ""), None), ("lixo", (0, "garbage"), None), ("sessions não é lista", (0, '{"sessions": 5}'), None), ("sem nenhuma sessão: cidade viva nunca tem 0", roster(), None),
                      ("só lixo nas linhas", (0, '{"sessions": ["x", 3]}'), None), ("formato que não conheço: nenhuma chave de identidade em texto", roster({"state": "active", "title": "t", "alias": 5}), None),
                      ("uma chave de identidade basta", roster({"session_name": MBP1 + "-g"}), 1)]:
        feed(res)
        got = W._roster()
        check("_roster: " + d, (got is None) if n is None else (isinstance(got, list) and len(got) == n), str(got))
    mine = beads(("wa-b2", "wa-worker-remote-mbp-9"), ("wa-b1", MBP1), ("wa-x", "thies-wa"), ("wa-y", "wa-worker-remote-mbp-12"), ("wa-z", "nwa-worker-remote-mbp-2"), ("wa-w", "wa-worker-remote-mbp-0"), ("wa-v", None))
    W._run = lambda argv, t: calls.append((argv, t)) or ok
    W._roster()
    W._run = lambda argv, t: calls.append((argv, t)) or mine
    check("_beads: só alias wa-worker-remote-mbp-1..9 (a regra do guard), ordenado", W._beads() == [("wa-b1", MBP1), ("wa-b2", "wa-worker-remote-mbp-9")], str(W._beads()))
    check("argv e prazo do roster e do bd (--limit 0: sem ele o bd trunca em 50)", calls[0] == (["gc", "session", "list", "--json"], W.ROSTER_TIMEOUT)
          and calls[1] == (["bd", "-C", "/wa", "list", "--status", "in_progress", "--limit", "0", "--json"], W.BD_TIMEOUT), str(calls))
    feed((0, json.dumps([None, "x", {"id": "wa-1"}, {"assignee": MBP1}, {"id": 5, "assignee": MBP1}, {"id": "wa-ok", "assignee": MBP1}, {"id": "wa-x\ny", "assignee": MBP1}])))
    check("_beads: linha sem id em texto ou sem dono é ignorada; id com quebra de linha é saneado", W._beads() == [("wa-ok", MBP1), ("wa-x?y", MBP1)], str(W._beads()))
    for d, res, want in [("lista vazia é leitura boa: nenhuma segurada", (0, "[]"), []), ("rc 1", (1, "[]"), None), ("não rodou", None, None), ("lixo", (0, "garbage"), None), ("não é lista", (0, "{}"), None)]:
        feed(res)
        check("_beads: " + d, W._beads() == want, str(W._beads()))

@group
def g_message():
    PD = [("provider", "ts.h", "down")]
    FA = lambda age=700, band=0, bd=[], probes=PD: W.format_alarm(age, band, probes, [(MBP1, "active")], bd)
    long_msg, short = W.format_alarm(662, 0, PD + [("lan", "lan.h", "down")], [(MBP1, "asleep"), (MBP2, "active")], [("wa-b1", MBP1)])
    for d, frag in [("título", "MBP FORA DA REDE"), ("idade", "11 min"), ("porta", "a porta 22 não responde"), ("o nome que o provider usa", "ts.h, o alvo do ssh do provider"), ("LAN muda, só contexto", "LAN (lan.h): também sem resposta"), ("sessão com estado", MBP1 + " (asleep)"),
                    ("a outra sessão", MBP2 + " (active)"), ("a bead segurada", "wa-b1"), ("o que fazer", "mbp-node-dispatch.sh release"), ("o guard só avisa em 6 h", "6 h"), ("só detecta", "nada foi alterado")]:
        check("format_alarm: " + d, frag in long_msg, long_msg)
    for d, probes, frag, nofrag in [("LAN responde: diz que o notebook está de pé e só o caminho do provider caiu", PD + [("lan", "lan.h", "up")], "LAN (lan.h): RESPONDE: o notebook está de pé, só o caminho do provider (Tailscale) caiu", "NÃO li"),
                                    ("LAN ilegível: diz que não sabe, nunca «responde» nem «sem resposta»", PD + [("lan", "lan.h", "unknown")], "LAN (lan.h): não consegui saber", "RESPONDE"),
                                    ("sem sonda da LAN: nenhuma frase de LAN", PD, "ts.h", "LAN"), ("alvo do fallback: diz que NÃO leu o hosts.mbp.ssh", [("provider-fallback", "ts.h", "down")], "NÃO li hosts.mbp.ssh", "LAN")]:
        check("format_alarm: " + d, frag in FA(probes=probes)[0] and nofrag not in FA(probes=probes)[0], FA(probes=probes)[0])
    check("format_alarm: o curto traz MBP, a idade, quantas sessões e as beads", all(x in short for x in ("MBP", "11 min", "2 sessão(ões)", "beads: wa-b1")) and len(short) < 200, short)
    check("format_alarm: o curto diz «?» para bead ilegível e «-» para nenhuma", "beads: ?" in FA(bd=None)[1] and "beads: -" in FA()[1])
    check("format_alarm: lista vazia diz «nenhuma»; ilegível (None) diz que não leu, nunca «nenhuma»", "nenhuma bead" in FA()[0] and "NÃO consegui ler" in FA(bd=None)[0] and "nenhuma bead" not in FA(bd=None)[0])
    check("format_alarm: a faixa de 1 h em diante diz a idade em horas", "1.0 h" in FA(3700, 1)[0])

@group
def g_timeline():
    fresh()
    w, rc, log = once(0, st=None)
    check("rodada 0: a condição abre o episódio (since=agora) e nada sai", state()["since"] == NOW and w.out() == (0, 0) and rc == 0, str(state()))
    check("rodada 0: o log mostra o MBP mudo, as sessões e as beads (o registro da medida 2)", all(x in log for x in ("mbp=down", MBP1 + ":asleep", MBP2 + ":active", "wa-b1")), log)
    fired = [k for k in range(1, 263) if once(k, st=None)[0].out()[0]]
    check("avisa 1 vez por faixa, no 1º ciclo com idade >= 10 min, 1 h, 6 h, 24 h", fired == [2, 11, 66, 262] and state()["band"] == 3, "%s %s" % (fired, state()))
    w, rc, log = once(263, st=None, probe="up")
    check("o MBP volta: nada sai, episódio fechado (since/last/band zerados)", w.out() == (0, 0) and state()["since"] is None and state()["last"] is None and state()["band"] == -1, str(state()))
    check("o MBP volta: o log diz o fim do episódio (262 rodadas de 331 s = 86722 s confirmados) e o estado das beads naquela hora (a medida 2)", "EPISODIO-FIM confirmado_por=86722s por=mbp-de-pe beads=wa-b1" in log, log)
    fired = [k for k in range(264, 270) if once(k, st=None)[0].out()[0]]
    check("nova queda: o episódio recomeça do zero e avisa de novo aos 10 min", fired == [266], str(fired))

@group
def g_condition():
    for d, why, kw in [("só o .local mudo (o provider conecta pelo Tailscale)", "mbp-de-pe", dict(probe={"ts.h": "up", "lan.h": "down"})),
                       ("MBP de pé", "mbp-de-pe", dict(probe="up")), ("mudo, mas o roster não tem sessão dele", "sem-sessao", dict(rows=[row("wa-worker-remote-1"), row(MBP1, "closed"), row(MBP1, "failed-create", closed=True)])),
                       ("mudo, roster só com Hetzner e crew", "sem-sessao", dict(rows=[row("thies-wa"), row("dog-remote-gawispa4dr67")])),
                       ("mudo, só sessão asleep e nenhuma bead segurada: nada a perder", "nada-em-jogo", dict(rows=[row(MBP1, "asleep")], bd=beads()))]:
        w, rc, log = once(0, **kw)
        check("sem alarme: %s — o episódio fecha, dizendo por quê" % d, w.out() == (0, 0) and rc == 0 and state()["since"] is None and state()["band"] == -1 and "por=" + why in log, str(state()) + log)
    check("controle: o mesmo estado, com a condição de pé, avisa (os 'sem alarme' acima não passam de graça)", once(0)[0].out() == (1, 0))
    w, _, log = once(0, probe={"ts.h": "down", "lan.h": "up"})
    check("alarma: o Tailscale (o caminho do provider) mudo com o .local respondendo — o caso do gate; o aviso diz que o notebook está de pé e a bead segurada", w.out() == (1, 0) and "LAN (lan.h): RESPONDE" in txt(w) and "mbp=down" in log and "provider:down,lan:up" in log, txt(w) + log)
    w, _, _ = once(0, probe={"ts.h": "down", "lan.h": "unknown"})
    check("alarma: Tailscale mudo e .local que não se leu — o .local nunca decide", w.out() == (1, 0) and "LAN (lan.h): não consegui saber" in txt(w), txt(w))
    w, _, log = once(0, probe="up")
    check("MBP de pé: a LAN nem é sondada (só entra como contexto, com o provider mudo)", "tcp=provider:up " in log and "lan:" not in log, log)
    for d, kw in [("só asleep MAS com bead segurada (o engine lendo o ssh caído)", dict(rows=[row(MBP1, "asleep")])), ("só asleep e bd ilegível: não dá para provar que não há nada a perder", dict(rows=[row(MBP1, "asleep")], bd=(1, ""))),
                  ("sessão active sem nenhuma bead", dict(rows=[row(MBP2)], bd=beads()))]:
        check("alarma: " + d, once(0, **kw)[0].out() == (1, 0))
    for d, st, fires in [("continuidade com 1 rodada perdida (dentro de 1500 s)", dict(since=NOW - 700, last=NOW - 1500), True), ("lacuna de 1501 s: continuidade não provada, relógio recomeça", dict(since=NOW - 700, last=NOW - 1501), False),
                         ("last no futuro (relógio voltou): recomeça", dict(since=NOW - 700, last=NOW + 5), False), ("since no futuro: recomeça", dict(since=NOW + 5000, last=NOW + 5000), False)]:
        w, _, _ = once(0, st=dict(st, band=-1 if fires else 2))
        s = state()
        check("relógio: %s (recomeço zera a faixa e o relógio)" % d, (w.out()[0] == 1) == fires and (s["since"] == st["since"]) == fires and (fires or (s["since"] == NOW and s["band"] == -1)), "%s %s" % (w.out(), s))
    w, _, _ = once(0, st=dict(since=NOW - 700, last=NOW - ROUND, band=3))
    check("a faixa só SOBE: estado já na faixa 3 e idade na faixa 0 (o MOA_MIN_SECS mudou) não avisa de novo", w.out() == (0, 0) and state()["band"] == 3, "%s %s" % (w.out(), state()))
    w, _, _ = once(0, st=dict(since=NOW - 30000, last=NOW - ROUND, band=1))
    check("salto de faixa (rodadas perdidas): UM aviso, na faixa mais alta, com a idade em horas", w.out() == (1, 0) and state()["band"] == 2 and "8.3 h" in txt(w), "%s %s" % (w.out(), state()))
    for d, bd, has, hasnt in [("bd ilegível: o aviso sai mesmo assim e diz que não leu as beads, nunca «nenhuma»", (1, ""), "NÃO consegui ler", "nenhuma bead"), ("bd lido e vazio: diz «nenhuma bead»", beads(), "nenhuma bead", "NÃO consegui")]:
        w, _, _ = once(0, bd=bd)
        check(d, w.out() == (1, 0) and has in txt(w) and hasnt not in txt(w), txt(w))
    fresh()
    w, _, _ = once(0, st=None, probe="up")
    check("rodada normal (MBP de pé, nenhum episódio): não lê o bd", not [c for c in w.calls if c[0] == "bd"], str(w.calls))

@group
def g_blind():
    for d, kw in [("roster rc 1", dict(rows=(1, ""))), ("roster que não rodou", dict(rows=None)), ("roster lixo", dict(rows=(0, "garbage"))), ("roster sem nenhuma sessão", dict(rows=roster())),
                  ("sonda: as duas sem saber", dict(probe="unknown")), ("sonda: uma sem saber, outra muda", dict(probe={"ts.h": "unknown", "lan.h": "down"}))]:
        w, rc, log = once(0, **kw)
        s = state()
        check("cega (%s): nada sai, o episódio aberto NÃO é fechado nem estendido, conta a rodada, o log diz «CEGA» e não «MBP de pé»" % d,
              w.out() == (0, 0) and (s["since"], s["last"], s["band"], s["blind"]) == (NOW - 700, NOW - ROUND, -1, 1) and "CEGA" in log and "mbp=up" not in log, "%s %s" % (s, log))
    fresh()
    w, _, log = once(0, st=None, probe={"ts.h": "unknown", "lan.h": "up"})
    check("o provider sem saber e o .local respondendo = CEGA (o .local nunca decide: não é «MBP de pé») e o .local nem é sondado (só com o provider mudo)", state()["blind"] == 1 and w.out() == (0, 0) and "lan:" not in log, str(state()) + log)
    for d, kw in [("roster ilegível", dict(rows=(1, ""))), ("roster que não rodou", dict(rows=None))]:
        w, rc, log = once(0, **kw, probe="up")
        s = state()
        check("MBP provadamente de pé com %s: decide sem o roster — episódio FECHADO, não é rodada cega, o log diz o fim por mbp-de-pe e sessoes=?" % d,
              w.out() == (0, 0) and rc == 0 and (s["since"], s["last"], s["band"], s["blind"]) == (None, None, -1, 0) and "por=mbp-de-pe" in log and "sessoes=?" in log and "CEGA" not in log, "%s %s" % (s, log))
    once(1, st=dict(since=NOW - 700 - ROUND, last=NOW - ROUND), rows=(1, ""), probe="up")
    w, _, _ = once(2, st=None, probe="down")
    check("a repro do gate: roster ilegível com o MBP de pé ENTRE duas quedas — a 3ª rodada abre episódio NOVO (since=agora), nunca «há 16 min» herdado", state()["since"] == NOW + 2 * ROUND and w.out() == (0, 0), "%s %s" % (state(), w.out()))
    fresh()
    ws = [once(k, st=None, rows=(1, ""))[0] for k in range(1, 6)]
    check("3 rodadas cegas seguidas: 1 aviso (nudge) na 3ª, nenhum na 4ª e 5ª", [x.out() for x in ws] == [(0, 0), (0, 0), (1, 0), (0, 0), (0, 0)], str([x.out() for x in ws]))
    check("o aviso de detector cego diz DETECTOR CEGO, o que não foi lido e onde olhar", all(x in txt(ws[2]) for x in ("DETECTOR CEGO", "roster", "mbp-offline-alarm.out")), txt(ws[2]))
    check("estado lembra que avisou", state()["blind_notified"] is True and state()["blind"] == 5, str(state()))
    once(6, st=None, probe="up")
    check("uma leitura boa zera o contador e o 'já avisei'", state()["blind"] == 0 and state()["blind_notified"] is False, str(state()))
    once(3, st=dict(blind=2), rows=(1, ""), nudge=(1, ""), notify=(1, ""))
    check("cego: nudge e notify falham → NÃO marca «já avisei» (tenta de novo na rodada seguinte)", state()["blind_notified"] is False, str(state()))
    w, _, _ = once(4, st=None, rows=(1, ""))
    check("cego: e a rodada seguinte avisa", w.out()[0] == 1 and state()["blind_notified"] is True, str(w.out()))
    w, _, _ = once(3, st=dict(blind=2), rows=(1, ""), dry=True)
    check("dry-run: o aviso cego não sai", w.out() == (0, 0), str(w.out()))

@group
def g_state():
    fresh()
    break_disk()
    try:
        open(BLOCK, "w")
        raised = None
    except IsADirectoryError as e:
        raised = e
    with contextlib.redirect_stdout(io.StringIO()):
        saved = W._save_state(W._empty_state())
    check("injeção: gravar falha de verdade (IsADirectoryError) e _save_state devolve False; a leitura segue boa", raised is not None and saved is False and W._load_state() == W._empty_state())
    fix_disk()
    keep, W.STATE_PATH = W.STATE_PATH, os.path.join(TMP, "novo", "estado", "s.json")
    with contextlib.redirect_stdout(io.StringIO()):
        saved = W._save_state(W._empty_state())
    made, W.STATE_PATH = saved and os.path.exists(W.STATE_PATH), keep
    check("_save_state: cria a pasta do estado que ainda não existe (1ª rodada numa cidade nova)", made)
    with contextlib.redirect_stdout(io.StringIO()) as buf:
        saved = W._save_state(dict(W._empty_state(), band=99))
    check("_save_state: a escrita passa mas a releitura não confere (forma inválida) = False, e o log diz", saved is False and "não confere" in buf.getvalue(), buf.getvalue())
    for d, blob in [("ilegível", "{not json"), ("forma errada", "[1]")]:
        put(blob)
        w, rc, log = once(0, st=None)
        check("estado %s: nada é enviado, rc 0, arquivo posto de lado (.corrupt), o log diz" % d, w.out() == (0, 0) and rc == 0 and os.path.exists(W.STATE_PATH + ".corrupt") and not os.path.exists(W.STATE_PATH) and "STATE-ERROR" in log, log)
        check("estado %s: a rodada seguinte recomeça limpa" % d, once(1, st=None)[1] == 0 and state()["since"] == NOW + ROUND, str(state()))
    put("garbage")
    os.makedirs(os.path.join(W.STATE_PATH + ".corrupt", "x"))
    w, rc, log = once(0, st=None)
    check("estado ilegível que nem dá para pôr de lado (o .corrupt é um diretório): rc 1, nada enviado, o log diz", rc == 1 and w.out() == (0, 0) and "STATE-ERROR" in log, log)
    put("garbage")
    w, rc, log = once(0, st=None, dry=True)
    check("dry-run com estado ilegível: NÃO mexe no arquivo (nem o põe de lado) e não envia", open(W.STATE_PATH).read() == "garbage" and not os.path.exists(W.STATE_PATH + ".corrupt") and w.out() == (0, 0), log)
    fresh()
    break_disk()
    for b0, d in [(0, "1ª rodada cega"), (2, "3ª rodada cega (a do aviso)")]:
        w, rc, log = once(0, st=dict(blind=b0), rows=(1, ""))
        check("%s com o estado que não grava: nada sai, rc 1, o log diz" % d, w.out() == (0, 0) and rc == 1 and "STATE-ERROR" in log, "%s rc=%s" % (w.out(), rc))
    fix_disk()
    put(dict(STATE0, since=NOW - 700, last=NOW - ROUND))
    break_disk()
    for k in (0, 1, 2):
        w, rc, log = once(k, st=None)
        check("estado que não grava, rodada %d: nada é enviado, rc 1, o log diz" % k, w.out() == (0, 0) and rc == 1 and "STATE-ERROR" in log, "%s rc=%s" % (w.out(), rc))
    fix_disk()
    w, rc, _ = once(3, st=None)
    check("disco de volta: o aviso sai UMA vez (atrasou, não se perdeu), rc 0", w.out() == (1, 0) and rc == 0 and state()["band"] == 0, "%s %s" % (w.out(), rc))
    w, rc, _ = once(4, st=None)
    check("disco de volta: a rodada seguinte cala", rc == 0 and w.out() == (0, 0), str(w.out()))
    w, rc, _ = once(0, on_send=break_disk)
    check("corrida: o disco quebra DURANTE o envio: sai 1 aviso e rc 1 (a gravação final falhou)", w.out() == (1, 0) and rc == 1, "%s rc=%s" % (w.out(), rc))
    w, rc, _ = once(1, st=None)
    check("corrida: a rodada seguinte (disco ainda quebrado) NÃO repete o aviso", w.out() == (0, 0) and rc == 1, str(w.out()))
    fix_disk()
    w, w2 = once(2, st=None)[0], once(3, st=None)[0]
    check("corrida: disco de volta, no máximo UMA duplicata, e a seguinte cala", w.out() == (1, 0) and w2.out() == (0, 0), "%s %s" % (w.out(), w2.out()))
    seen = {}
    w, _, _ = once(0, on_send=lambda: seen.update(state()))
    check("o estado é gravado ANTES do envio, com o relógio e SEM a marca da faixa (prova que dá para deduplicar)", seen.get("since") == NOW - 700 and seen.get("band") == -1 and state()["band"] == 0, str(seen))

@group
def g_send():
    bad = [("rc 1", (1, '{"ok": true, "outcome": "delivered"}')), ("não rodou", None), ("vazio", (0, "")), ("não é JSON", (0, "not json")), ("ok false", (0, '{"ok": false, "outcome": "delivered"}')),
           ("outcome desconhecido", (0, '{"ok": true, "outcome": "dropped"}')), ("sem outcome", (0, '{"ok": true}')), ("ok truthy mas não true", (0, '{"ok": 1, "outcome": "delivered"}')),
           ("lista", (0, '["ok"]')), ("null", (0, "null")), ("texto", (0, '"delivered"'))]
    for d, nudge in bad:
        w, _, _ = once(0, nudge=nudge)
        check("nudge %s: não conta como entregue, o notify cobre e marca a faixa" % d, w.out() == (1, 1) and state()["band"] == 0, "%s %s" % (w.out(), state()))
        _, _, log = once(0, nudge=nudge, notify=(1, ""))
        ok1 = state()["band"] == -1 and "falharam" in log
        once(0, nudge=nudge, notify=None)
        check("nudge %s + notify que falha (rc 1) ou não roda: NENHUM canal entregou → NÃO marca a faixa (a próxima rodada tenta de novo) e o log diz" % d, ok1 and state()["band"] == -1, "%s %s" % (state(), log))
    for d, nudge in [("delivered", DELIVERED), ("queued", QUEUED), ("com aviso antes do JSON", (0, "WARN x\n" + DELIVERED[1]))]:
        w, _, _ = once(0, nudge=nudge)
        check("nudge %s: basta um canal, não manda notify" % d, w.out() == (1, 0) and state()["band"] == 0, str(w.out()))
    w, _, _ = once(0, nudge=(1, ""))
    n, k = w.sent("gc")[0], w.sent("notify")[0]
    check("argv do nudge", n[:3] == ["gc", "session", "nudge"] and n[3] == "mayor/" and n[5:] == ["--delivery", "wait-idle", "--json"] and "MBP FORA DA REDE" in n[4], str(n))
    check("argv do notify", k[:5] == ["notify", "-t", "MBP fora da rede", "-p", "3"] and "MBP" in k[5], str(k))
    w, rc, log = once(0, dry=True)
    check("dry-run: nada sai, a marca da faixa NÃO é gravada, o relógio SIM (senão o dry-run nunca mostraria o alarme)", w.out() == (0, 0) and state()["band"] == -1 and state()["last"] == NOW and "DRY_RUN" in log, "%s %s" % (state(), log))

def proc(env_extra, cdir):
    r = subprocess.run([sys.executable, "-I", SCRIPT], capture_output=True, text=True, timeout=60, env=dict(os.environ, GC_CITY_PATH=cdir, **env_extra))
    return r.returncode, r.stdout, r.stderr

@group
def g_process():
    cdir = os.path.join(TMP, "city")
    sdir = os.path.join(cdir, ".gc", "state")
    sp = os.path.join(sdir, "mbp-offline-alarm.json")
    os.makedirs(sdir)
    rc, out, _ = proc({"MOA_ENABLED": "0"}, cdir)
    check("kill-switch MOA_ENABLED=0: rc 0, a 1ª linha é o batimento `start`, diz kill-switch e não cria estado", rc == 0 and (out.splitlines() or [""])[0].startswith("[mbp-offline] start") and "kill-switch" in out and not os.listdir(sdir), out)
    for var, val, want in [("MOA_MIN_SECS", "5", "min=600s"), ("MOA_MIN_SECS", "abc", "min=600s"), ("MOA_MIN_SECS", "60", "min=60s"), ("MOA_PROBE_S", "0", "probe=3s"), ("MOA_PROBE_S", "2", "probe=2s")]:
        rc, out, _ = proc({"MOA_ENABLED": "0", var: val}, cdir)
        check("%s=%s → %s (abaixo do mínimo ou texto volta ao padrão: erro de digitação nunca encurta o prazo)" % (var, val, want), want in out, out)
    lock = open(os.path.join(cdir, ".gc", "mbp-offline-alarm.lock"), "w")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    rc, out, _ = proc({"MOA_GC": "/nonexistent/gc"}, cdir)
    check("instância única: com o lock tomado sai rc 0 sem rodar nada", rc == 0 and "outra instância" in out and not os.listdir(sdir), out)
    lock.close()
    os.makedirs(os.path.join(TMP, "badcity"))
    open(os.path.join(TMP, "badcity", ".gc"), "w").close()
    rc, out, _ = proc({}, os.path.join(TMP, "badcity"))
    check("sem como criar o lock (.gc é arquivo): rc 1 e diz que NÃO roda sem a trava", rc == 1 and "sem lock" in out, out)
    # ponta a ponta: gc/bd/notify de mentira (executáveis), a porta fechada de loopback, o relógio real
    log, ros = os.path.join(TMP, "stub.log"), os.path.join(TMP, "roster.json")
    open(log, "w").close()
    for name, body in [("gc", 'case "$2" in list) cat "$STUB_ROSTER";; nudge) printf "%s\\n" "$*" >> "$STUB_LOG"; echo \'{"ok": true, "outcome": "delivered"}\';; esac'),
                       ("bd", "echo '[{\"id\":\"wa-e2e\",\"status\":\"in_progress\",\"assignee\":\"wa-worker-remote-mbp-1\"}]'"), ("notify", 'printf "%s\\n" "$*" >> "$STUB_LOG"')]:
        with open(os.path.join(TMP, name), "w") as f:
            f.write("#!/bin/sh\n" + body + "\n")
        os.chmod(os.path.join(TMP, name), 0o755)
    with open(ros, "w") as f:
        f.write(roster(row(MBP1, "asleep"))[1])
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    env = {"MOA_GC": os.path.join(TMP, "gc"), "MOA_BD": os.path.join(TMP, "bd"), "MOA_NOTIFY": os.path.join(TMP, "notify"), "STUB_LOG": log, "STUB_ROSTER": ros,
           "MOA_DRY_RUN": "0", "MOA_PORT": str(port), "MOA_PROBE_S": "1", "MBP_TS_HOST": "u@127.0.0.1", "MBP_LAN_HOST": "u@127.0.0.1", "GC_SSH_CONFIG": os.path.join(TMP, "e2e-ssh.json")}
    with open(env["GC_SSH_CONFIG"], "w") as f:
        json.dump({"hosts": {"mbp": {"ssh": "u@127.0.0.1"}}}, f)
    t = int(time.time())

    def arm():
        with open(sp, "w") as f:
            json.dump(dict(STATE0, since=t - 700, last=t - ROUND), f)

    def nudges():
        with open(log) as f:
            return f.read().count("session nudge mayor/")
    arm()
    rc, out, err = proc(env, cdir)
    with open(log) as f:
        text = f.read()
    check("ponta a ponta: o processo real lê o roster, vê a porta muda e manda UM nudge ao mayor/ com a bead", rc == 0 and nudges() == 1 and "MBP FORA DA REDE" in text and "wa-e2e" in text, "%s\n%s\n%s" % (out, err, text))
    rc, out, _ = proc(env, cdir)
    check("ponta a ponta: a rodada seguinte não repete e o estado ficou na faixa 0", rc == 0 and nudges() == 1 and json.load(open(sp))["band"] == 0, out)
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(5)
    arm()
    before = nudges()
    rc, out, _ = proc(dict(env, MOA_PORT=str(srv.getsockname()[1]), MBP_TS_HOST="u@nao-resolve.invalid", MBP_LAN_HOST="u@nao-resolve.invalid"), cdir)
    check("ponta a ponta: o alvo vem do hosts.mbp.ssh do arquivo (e não dos nomes do mbp-host.sh): porta do provider respondendo = MBP de pé, episódio fechado, nenhum nudge",
          rc == 0 and nudges() == before and "tcp=provider:up" in out and "EPISODIO-FIM" in out and json.load(open(sp))["since"] is None, out)
    srv.close()
    arm()
    rc, out, _ = proc(dict(env, GC_SSH_CONFIG=os.path.join(TMP, "naoexiste.json")), cdir)
    check("ponta a ponta: sem o arquivo do provider cai no nome do Tailscale (MBP_TS_HOST), diz WARN no log e o aviso diz que NÃO leu o hosts.mbp.ssh", rc == 0 and nudges() == before + 1 and "WARN: hosts.mbp.ssh" in out and "tcp=provider-fallback:down" in out
          and "NÃO li hosts.mbp.ssh" in open(log).read(), out)
    for d, extra in [("MOA_DRY_RUN ausente", None), ("MOA_DRY_RUN=false (erro de digitação)", "false"), ("MOA_DRY_RUN vazio", "")]:
        arm()
        before = nudges()
        rc, out, _ = proc({k: v for k, v in env.items() if k != "MOA_DRY_RUN"} if extra is None else dict(env, MOA_DRY_RUN=extra), cdir)
        check("%s: só \"0\" envia, o resto é ensaio (nada sai, o log diz DRY_RUN)" % d, rc == 0 and nudges() == before and "DRY_RUN" in out, out)
    open(sp, "w").write("garbage")
    os.makedirs(os.path.join(sp + ".corrupt", "x"))
    rc, out, _ = proc(env, cdir)
    check("ponta a ponta: main() devolve o rc da rodada (1: estado ilegível que nem dá para pôr de lado)", rc == 1 and "STATE-ERROR" in out, "%s %s" % (rc, out))
    shutil.rmtree(sp + ".corrupt")
    for d, val, runs in [("MOA_ENABLED=0 desliga", "0", False), ("MOA_ENABLED=off (erro de digitação) NÃO desliga o detector", "off", True), ("MOA_ENABLED vazio NÃO desliga", "", True)]:
        rc, out, _ = proc(dict(env, MOA_ENABLED=val), cdir)
        check(d, rc == 0 and ("kill-switch" not in out) == runs, out)

@group
def g_files():
    plist = os.path.join(HERE, "com.gascity.mbp-offline-alarm.plist")

    def interval(p):
        try:
            with open(p, "rb") as f:
                return plistlib.load(f).get("StartInterval")
        except Exception:
            return None
    with open(plist, "rb") as f:
        d = plistlib.load(f)
    env, src = d.get("EnvironmentVariables", {}), open(SCRIPT).read()
    check("plist: Label e o script que ele roda existe", d.get("Label") == "com.gascity.mbp-offline-alarm" and d["ProgramArguments"][0] == "/usr/bin/python3"
          and d["ProgramArguments"][-1].endswith("/scripts/mbp-offline-alarm.py") and os.path.exists(os.path.join(HERE, "mbp-offline-alarm.py")), str(d.get("ProgramArguments")))
    twins = [fn for root, _, files in os.walk(os.path.dirname(HERE)) for fn in files if ".plist" in fn and os.path.join(root, fn) != plist and interval(os.path.join(root, fn)) == ROUND]
    check("plist: StartInterval é o ROUND dos testes e nenhum outro plist do repo usa o mesmo número (jobs que disparam juntos)", d.get("StartInterval") == ROUND and not twins, "%s %s" % (d.get("StartInterval"), twins))
    check("plist: kill-switch ligado, envio ligado, bd sem auto-start, cidade e logs", env.get("MOA_ENABLED") == "1" and env.get("MOA_DRY_RUN") == "0" and env.get("BEADS_DOLT_AUTO_START") == "0"
          and env.get("GC_CITY_PATH") and d.get("StandardOutPath", "").endswith(".gc/logs/mbp-offline-alarm.out") and d.get("StandardErrorPath", "").endswith(".gc/logs/mbp-offline-alarm.err"), str(env))
    check("plist: toda variável MOA_ dele existe no script (erro de digitação no plist não pode virar padrão calado)", all(k in src for k in env if k.startswith("MOA_")), str(env))
    for lint in ("plist-comment-lint.py", "plist-bd-env-lint.py"):
        r = subprocess.run([sys.executable, "-I", os.path.join(HERE, lint), plist], capture_output=True, text=True, timeout=60)
        check("plist: a guarda do pre-push %s passa (rc 0)" % lint, r.returncode == 0, r.stdout + r.stderr)
    guard = open(os.path.join(HERE, "inflight-reclaim-guard.py")).read()
    alias = re.search(r'MBP_NODE_ALIAS_RE = re\.compile\(r"([^"]+)"\)', guard).group(1)
    check("o regex do alias do MBP é o MESMO do inflight-reclaim-guard (não há duas definições de «bead do MBP»)", W.MBP_ALIAS_RE.pattern == alias, "%s != %s" % (W.MBP_ALIAS_RE.pattern, alias))
    check("o aviso do guard que a mensagem cita (6 h) ainda é o padrão dele", 'or "21600"' in guard and "RECLAIM_MBP_HOLD_ALERT_SECS" in guard)

for fn in GROUPS:
    try:
        fn()
    except Exception as e:
        BAD.append(fn.__name__)
        print("  ERRO %s: %r" % (fn.__name__, e))
shutil.rmtree(TMP, ignore_errors=True)
print("OK=%d FAIL=%d" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
