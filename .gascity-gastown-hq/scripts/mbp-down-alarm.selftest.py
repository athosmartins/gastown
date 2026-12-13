#!/usr/bin/env python3
"""mbp-down-alarm.selftest.py — selftest do mbp-down-alarm.py (ga-srhemd7).

Funções puras em tabela; run_cycle por um mundo falso (seams `_run` e `_dial`) que FALHA de todo jeito; o script de verdade como subprocesso; e os artefatos
que o script cita (mbp-host.sh, inflight-reclaim-guard.py, mbp-node-capacity.py, o plist). "Não consegui ler" jamais vira "sem sessão", "MBP no ar" nem "alarme enviado".
Uso:  python3 mbp-down-alarm.selftest.py     (rc 0 = verde; MBPDOWN_UNDER_TEST=<copia> roda um mutante)
"""
import errno, fcntl, importlib.util, json, os, plistlib, re, shutil, socket, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("MBPDOWN_UNDER_TEST", os.path.join(HERE, "mbp-down-alarm.py"))
_spec = importlib.util.spec_from_file_location("mbpdown_under_test", SCRIPT)
W = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(W)

NOW = 1_790_000_000
OK, BAD = [0], []
TMP = tempfile.mkdtemp(prefix="mbpdown-selftest-")
W.STATE_PATH = os.path.join(TMP, "state.json")
W.STATE_DIR = os.path.join(TMP, "ss")  # nunca o estado real da cidade
W.HOST, W.AFTER_S = "mbp", 600
LOG = []
W._log = LOG.append  # o log do script vai para a lista: a saída do selftest fica limpa e os casos afirmam sobre ele


def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print("  FAIL %s %s" % (name, extra))


print("== mbp-down-alarm selftest ==")

# ── parse_addr: [usuário@]host[:porta]; o que não é isso é None (a sonda fica cega, nunca "no ar") ──
for s, want in [("athos@athoss-macbook-pro", ("athoss-macbook-pro", 22)), ("mbp.local", ("mbp.local", 22)), ("u@h:2222", ("h", 2222)), ("127.0.0.1:65000", ("127.0.0.1", 65000)), ("h:1", ("h", 1)), ("h:65535", ("h", 65535))]:
    check("parse_addr(%r)" % s, W.parse_addr(s) == want, str(W.parse_addr(s)))
for s in ("", " ", "-oProxyCommand=x", "-h", ".h", "a b", "h:0", "h:99999", "h:abc", "u@", "@h", "h;rm", None, 5):
    check("parse_addr(%r) -> None" % (s,), W.parse_addr(s) is None)

# ── a configuração por ambiente: erro de digitação nunca cala nem dispara; só "0" envia; os nomes são os do mbp-host.sh ──
def load_with(**env):
    names = ("MBP_DOWN_AFTER_S", "MBP_DOWN_ENABLED", "MBP_DOWN_DRY_RUN", "MBP_DOWN_ADDRS", "MBP_DOWN_STORES", "MBP_DOWN_HOST", "MBP_DOWN_MAYOR", "MBP_TS_HOST", "MBP_LAN_HOST", "GC_EXEC_STATE_DIR", "GC_CITY_PATH")
    saved = {k: os.environ.pop(k, None) for k in names}
    os.environ.update({k: v for k, v in env.items() if v is not None})
    try:
        sp = importlib.util.spec_from_file_location("mbpdown_env", SCRIPT)
        m = importlib.util.module_from_spec(sp)
        sp.loader.exec_module(m)
        return m
    finally:
        for k in names:
            os.environ.pop(k, None)
        os.environ.update({k: v for k, v in saved.items() if v is not None})


for raw, want in [(None, 600), ("", 600), ("120", 120), ("60", 60), ("59", 600), ("86400", 86400), ("86401", 600), ("abc", 600), (" 120", 600), ("-5", 600), (chr(0x0666) + chr(0x0660), 600)]:
    check("AFTER_S de %r = %d" % (raw, want), load_with(MBP_DOWN_AFTER_S=raw).AFTER_S == want)
for raw, want in [(None, False), ("0", False), ("", True), ("1", True), ("true", True)]:
    check("DRY_RUN de %r = %s (só '0' envia)" % (raw, want), load_with(MBP_DOWN_DRY_RUN=raw).DRY_RUN is want)
for raw, want in [(None, True), ("1", True), ("0", False), ("", False)]:
    check("ENABLED de %r = %s" % (raw, want), load_with(MBP_DOWN_ENABLED=raw).ENABLED is want)
m = load_with()
check("padrões: host, endereços (os do mbp-host.sh), loja do WA, Mayor", (m.HOST, m.ADDR_LIST, m.STORES, m.MAYOR) == ("mbp", "athos@athoss-macbook-pro,athos@athoss-macbook-pro.local", ["/Users/athos/gt/whatsapp_automation"], "mayor/"))
check("MBP_TS_HOST vale; MBP_LAN_HOST vazio volta ao padrão (como no mbp-host.sh)", load_with(MBP_TS_HOST="x@ts", MBP_LAN_HOST="").ADDR_LIST == "x@ts,athos@athoss-macbook-pro.local")
check("MBP_TS_HOST vazio volta ao padrão e MBP_LAN_HOST vale", load_with(MBP_TS_HOST="", MBP_LAN_HOST="y@lan").ADDR_LIST == "athos@athoss-macbook-pro,y@lan")
check("MBP_DOWN_ADDRS vence os dois", load_with(MBP_DOWN_ADDRS="u@h:22", MBP_TS_HOST="x").ADDR_LIST == "u@h:22")
check("MBP_DOWN_STORES: lista por vírgula, sem vazios", load_with(MBP_DOWN_STORES="/a,,/b").STORES == ["/a", "/b"])
m = load_with(GC_CITY_PATH="/c")
check("estado: sob a cidade; GC_EXEC_STATE_DIR vence", (m.STATE_DIR, m.STATE_PATH, m.LOCK_PATH) == ("/c/.gc/runtime/session-ssh", "/c/.gc/state/mbp-down-alarm.json", "/c/.gc/mbp-down-alarm.lock")
      and load_with(GC_CITY_PATH="/c", GC_EXEC_STATE_DIR="/e").STATE_DIR == "/e")

# ── step: a máquina de estados, pura. 1 aviso por episódio; cego não é "no ar" nem "fora" ──
E = dict(last_ok=None, down_since=None, alerted=None, blind_since=None, blind_alerted=None)


def S(**kw):
    return dict(E, **kw)


A = W.AFTER_S
for name, st, verdict, armed, want_st, want_act in [
    ("sem registro (não armado) zera o episódio e guarda last_ok", S(last_ok=5, down_since=NOW - 9, alerted=NOW - 1, blind_since=NOW - 3, blind_alerted=NOW - 2), "down", False, S(last_ok=5), None),
    ("no ar: last_ok = agora e zera o episódio", S(last_ok=5, down_since=NOW - 9999, alerted=NOW - 100), "up", True, S(last_ok=NOW), None),
    ("1ª leitura sem resposta abre o episódio, sem aviso", E, "down", True, S(down_since=NOW), None),
    ("A-1 s sem resposta: não avisa", S(down_since=NOW - A + 1), "down", True, S(down_since=NOW - A + 1), None),
    ("A s sem resposta: avisa (>=)", S(down_since=NOW - A), "down", True, S(down_since=NOW - A), "down"),
    ("já avisado neste episódio: não repete", S(down_since=NOW - 9999, alerted=NOW - 100), "down", True, S(down_since=NOW - 9999, alerted=NOW - 100), None),
    ("relógio recuou (down_since no futuro): recomeça a conta, sem idade negativa", S(down_since=NOW + 500), "down", True, S(down_since=NOW), None),
    ("cego abre o relógio de cegueira, sem aviso", S(last_ok=7), "blind", True, S(last_ok=7, blind_since=NOW), None),
    ("cego há A s: avisa que não sabe", S(blind_since=NOW - A), "blind", True, S(blind_since=NOW - A), "blind"),
    ("cego já avisado: não repete", S(blind_since=NOW - 9999, blind_alerted=NOW - 5), "blind", True, S(blind_since=NOW - 9999, blind_alerted=NOW - 5), None),
    ("cego com relógio que recuou: recomeça a conta", S(blind_since=NOW + 500), "blind", True, S(blind_since=NOW), None),
    ("cego não fecha nem abre queda", S(down_since=NOW - 100, alerted=NOW - 50), "blind", True, S(down_since=NOW - 100, alerted=NOW - 50, blind_since=NOW), None),
    ("veredito desconhecido vale cego, nunca no ar", S(last_ok=7, down_since=NOW - 9), "lixo", True, S(last_ok=7, down_since=NOW - 9, blind_since=NOW), None),
    ("resposta (mesmo sem resposta do MBP) zera a cegueira", S(blind_since=NOW - 9999, blind_alerted=NOW - 5), "down", True, S(down_since=NOW), None),
]:
    before = dict(st)
    got = W.step(st, verdict, NOW, armed)
    check("step: " + name, got == (want_st, want_act), str(got))
    check("step não muda o estado de entrada: " + name, st == before)
# um episódio inteiro: abre, avisa uma vez, o MBP volta, cai de novo e avisa de novo
s1, a1 = W.step(E, "down", NOW, True)
s2, a2 = W.step(s1, "down", NOW + A, True)
s2["alerted"] = NOW + A  # quem enviou marca
s3, a3 = W.step(s2, "down", NOW + A + 60, True)
s4, a4 = W.step(s3, "up", NOW + A + 120, True)
s5, a5 = W.step(s4, "down", NOW + 2 * A, True)
s6, a6 = W.step(s5, "down", NOW + 3 * A, True)
check("ciclo: 1 aviso por episódio e outro no episódio seguinte", (a1, a2, a3, a4, a5, a6) == (None, "down", None, None, None, "down"), str((a1, a2, a3, a4, a5, a6)))

# ── read_registry: a pasta ausente é VAZIA; ilegível é "não sei" (arma o vigia), nunca "sem sessão" ──
run_d = os.path.join(W.STATE_DIR, "mbp", "running")
check("registro: pasta ausente = vazio", W.read_registry() == ("ok", []), str(W.read_registry()))
os.makedirs(run_d)
check("registro: pasta vazia = vazio", W.read_registry() == ("ok", []))
for n in ("wa-worker-remote-mbp-2", "wa-worker-remote-mbp-1"):
    open(os.path.join(run_d, n), "a").close()
check("registro: nomes ordenados", W.read_registry() == ("ok", ["wa-worker-remote-mbp-1", "wa-worker-remote-mbp-2"]), str(W.read_registry()))
os.rename(run_d, run_d + ".x")
open(run_d, "w").close()  # um ARQUIVO no lugar da pasta: NotADirectoryError
k, why = W.read_registry()
check("registro: arquivo no lugar da pasta = ilegível, com o motivo", k == "ilegivel" and "NotADirectoryError" in why, str((k, why)))
os.unlink(run_d)
os.rename(run_d + ".x", run_d)
if os.geteuid() == 0:
    print("  SKIP registro sem permissão (root lê tudo)")
else:
    os.chmod(run_d, 0)
    k, why = W.read_registry()
    os.chmod(run_d, 0o700)
    check("registro: pasta sem permissão = ilegível (chmod 000)", k == "ilegivel" and "PermissionError" in why, str((k, why)))

# ── load_state / save_state: ausente = estado novo; torto = None (nada é enviado); a gravação é relida ──
check("estado ausente = novo", W.load_state() == E, str(W.load_state()))
good = S(last_ok=NOW, down_since=NOW - 30, alerted=NOW)
check("estado: grava e relê igual", W.save_state(good) is True and W.load_state() == good)
check("estado: chave desconhecida é ignorada, faltante vale None", (open(W.STATE_PATH, "w").write(json.dumps({"down_since": 4, "x": 1})), W.load_state())[1] == S(down_since=4))
for name, raw in [("texto solto", b"{not json"), ("lista", b"[]"), ("tipo errado", b'{"last_ok": "x"}'), ("negativo", b'{"last_ok": -1}'), ("bool", b'{"down_since": true}'),
                  ("float", b'{"down_since": 1.5}'), ("bytes que não decodificam", b"\xff\xfe\x00"), ("aninhado demais", b"[" * 100000 + b"]" * 100000)]:
    open(W.STATE_PATH, "wb").write(raw)
    check("estado torto (%s) = None" % name, W.load_state() is None, str(W.load_state()))
open(W.STATE_PATH, "w").write("{}")
check("estado {} = novo", W.load_state() == E)
if os.geteuid() == 0:
    print("  SKIP estado sem permissão (root lê tudo)")
else:
    os.chmod(W.STATE_PATH, 0)
    check("estado sem permissão de leitura = None (PermissionError)", W.load_state() is None)
    os.chmod(W.STATE_PATH, 0o600)
real_replace = W.os.replace
W.os.replace = lambda a, b: open(b, "w").write("{}")  # a escrita "deu certo" mas o arquivo não é o que foi escrito
check("estado: gravação que não confere na releitura = False", W.save_state(good) is False)
W.os.replace = real_replace
open(os.path.join(TMP, "afile"), "w").close()
w_path, W.STATE_PATH = W.STATE_PATH, os.path.join(TMP, "afile", "sub", "s.json")  # o pai é um arquivo: não dá para gravar
check("estado: pasta não gravável = False (nada é enviado depois)", W.save_state(good) is False)
W.STATE_PATH = os.path.join(TMP, "novo", "fundo", "s.json")
check("estado: cria a pasta que falta", W.save_state(good) is True and W.load_state() == good)
W.STATE_PATH = w_path

# ── _sh: o grupo de processos inteiro morre no prazo (subprocess.run esperaria o neto soltar o pipe) ──
check("_sh: devolve (rc, saída, erro)", W._sh([sys.executable, "-c", "import sys; print('oi'); sys.stderr.write('x'); sys.exit(3)"], 20) == (3, "oi\n", "x"))
check("_sh: comando que não existe = None", W._sh(["/nonexistent/mbp-down-alarm-bin"], 5) is None)
flag, t0 = os.path.join(TMP, "neto-vivo"), time.time()
r = W._sh(["sh", "-c", "(sleep 2; echo vivo > '%s') & sleep 30 & wait" % flag], 1)
took = time.time() - t0
time.sleep(2.5)
check("_sh: prazo estourado (netos segurando o pipe) = None, sem esperar os netos, e os netos MORREM com o grupo", r is None and took < 15 and not os.path.exists(flag), "%.1fs flag=%s" % (took, os.path.exists(flag)))

# ── probe: algum endereço aceita = no ar; todos falham por rede = fora; erro NOSSO = cego (nunca "fora" nem "no ar") ──
DIAL = []


class Sock:
    def close(self):
        pass


def dial_world(plan):
    def dial(addr, timeout):
        DIAL.append(addr)
        what = plan[addr]
        if what == "hang":
            threading.Event().wait(5)  # um getaddrinfo pendurado: o prazo da sonda não pode depender dele
        elif isinstance(what, BaseException):
            raise what
        return Sock()
    return dial


W.PROBE_TIMEOUT, W.ADDR_LIST = 0.3, "u@a:22,u@b:22"
TS, LAN = ("a", 22), ("b", 22)
for name, plan, want_v, want_in in [
    ("um endereço aceita = no ar", {TS: "ok", LAN: socket.timeout()}, "up", ""),
    ("só o 2º aceita = no ar", {TS: ConnectionRefusedError(), LAN: "ok"}, "up", ""),
    ("os dois falham por rede = fora, com o motivo de cada um", {TS: socket.timeout(), LAN: ConnectionRefusedError()}, "down", "a:22 prazo; b:22 recusou"),
    ("nome que não resolve e sem rota = fora", {TS: socket.gaierror(8, "x"), LAN: OSError(errno.EHOSTUNREACH, "No route")}, "down", "não resolve; b:22 EHOSTUNREACH"),
    ("DNS pendurado = fora por prazo", {TS: "hang", LAN: "hang"}, "down", "a:22 prazo; b:22 prazo"),
    ("erro nosso (não é de rede) = cego", {TS: RuntimeError("boom"), LAN: socket.timeout()}, "blind", "RuntimeError"),
    ("erro nosso, mas outro endereço aceita = no ar", {TS: RuntimeError("boom"), LAN: "ok"}, "up", ""),
]:
    W._dial = dial_world(plan)
    t0 = time.time()
    got = W.probe()
    check("probe: " + name, got[0] == want_v and want_in in got[1], str(got))
    check("probe: volta no prazo (%s)" % name, time.time() - t0 < 10, "%.1fs" % (time.time() - t0))
del DIAL[:]
for bad_list in ("u@a:22,bad addr", "", "u@a:22,"):
    W.ADDR_LIST, W._dial = bad_list, dial_world({})
    got = W.probe()
    check("probe: lista de endereços torta (%r) = cego, sem discar" % bad_list, got[0] == "blind" and not DIAL, str((got, DIAL)))
srv = socket.socket()
srv.bind(("127.0.0.1", 0))
srv.listen(1)
W._dial, W.ADDR_LIST = socket.create_connection, "127.0.0.1:%d" % srv.getsockname()[1]
code = ("import importlib.util, threading; sp = importlib.util.spec_from_file_location('m', %r); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); "
        "m.PROBE_TIMEOUT, m.ADDR_LIST, m._dial = 0.2, 'h:22', lambda a, t: threading.Event().wait(20); print(m.probe()[0])" % SCRIPT)
t0 = time.time()
r = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True, timeout=30)
check("probe: DNS pendurado não segura a saída do processo (thread daemon)", r.stdout.strip() == "down" and time.time() - t0 < 12, "%s %.1fs %s" % (r.stdout, time.time() - t0, r.stderr))
check("probe real: porta que aceita = no ar", W.probe()[0] == "up")
srv.close()
got = W.probe()
check("probe real: porta fechada = fora (recusou)", got[0] == "down" and "recusou" in got[1], str(got))

# ── read_holders: beads in_progress de alias do MBP; loja que não li vira NOTA, nunca "nenhuma bead" ──
def world(script):
    calls = []

    def run(argv, timeout):
        calls.append(argv)
        for key, resp in script.items():
            if key in argv:
                return resp
        raise AssertionError("chamada inesperada: %r" % (argv,))
    W._run = run
    return calls


def bead(i, a):
    return {"id": i, "assignee": a, "status": "in_progress"}


W.STORES = ["/s%d" % i for i in range(1, 8)]
calls = world({"/s1": (0, json.dumps([bead("wa-1", "wa-worker-remote-mbp-1"), bead("wa-2", "dog-remote-1"), bead("wa-3", "wa-worker-remote-mbp-2"), bead("wa-4", "wa-worker-remote-mbp-10"),
                                      bead("wa-5", None), {"id": "wa-6"}, {"assignee": "wa-worker-remote-mbp-3"}]), ""),
               "/s2": (0, "[]", ""), "/s3": (1, "", "boom: dolt fora"), "/s4": (0, "{lixo", ""), "/s5": None, "/s6": (0, json.dumps(["x"]), ""), "/s7": (0, json.dumps({"a": 1}), "")})
rows, notes = W.read_holders()
check("holders: só alias do MBP 1..9, das lojas lidas", rows == [("wa-1", "wa-worker-remote-mbp-1"), ("wa-3", "wa-worker-remote-mbp-2")], str(rows))
check("holders: loja [] sem nota; as 5 ilegíveis com nota e motivo", len(notes) == 5 and any("/s3" in n and "rc 1" in n and "dolt fora" in n for n in notes) and not any("/s2" in n for n in notes), str(notes))
check("holders: argv do bd (loja, só in_progress, --limit 0)", calls[0] == [W.BD_BIN, "-C", "/s1", "list", "--status", "in_progress", "--json", "--limit", "0"], str(calls[0]))

# ── nudge: só vale com o gc declarando entregue/enfileirado; qualquer outra coisa = NÃO enviado ──
calls = world({"nudge": (0, json.dumps({"ok": True, "outcome": "delivered"}), "")})
check("nudge: delivered = True, com o argv certo", W.nudge("oi") is True and calls[0] == [W.GC_BIN, "session", "nudge", W.MAYOR, "oi", "--delivery", "wait-idle", "--json"], str(calls))
for name, resp, want in [("queued", (0, json.dumps({"ok": True, "outcome": "queued"}), ""), True), ("outcome desconhecido", (0, json.dumps({"ok": True, "outcome": "refused"}), ""), False),
                         ("sem outcome", (0, json.dumps({"ok": True}), ""), False), ("ok false", (0, json.dumps({"ok": False, "outcome": "delivered"}), ""), False),
                         ("rc 1 com corpo bom", (1, json.dumps({"ok": True, "outcome": "delivered"}), ""), False), ("prazo/não roda", None, False), ("saída vazia", (0, "", ""), False),
                         ("lixo", (0, "{garbage", ""), False), ("lista", (0, "[]", ""), False)]:
    world({"nudge": resp})
    check("nudge: %s = %s" % (name, want), W.nudge("oi") is want)

# ── format_alarm: um texto de UMA linha; o que não li aparece como "NÃO consegui ler", nunca como "nenhuma" ──
ST = S(last_ok=NOW - 900, down_since=NOW - 720)
REG = ("ok", ["wa-worker-remote-mbp-1", "wa-worker-remote-mbp-2"])
msg = W.format_alarm("down", ST, NOW, REG, "a:22 prazo", ([("wa-1", "wa-worker-remote-mbp-1")], []))
for part in ("12 min", "wa-worker-remote-mbp-2", "a:22 prazo", "wa-1 (wa-worker-remote-mbp-1)", "6 h", "Só detecto", "última resposta"):
    check("aviso diz %r" % part, part in msg, msg)
check("aviso: sem última resposta vista diz isso", "nenhuma" in W.format_alarm("down", S(down_since=NOW - 720), NOW, REG, "x", ([], [])))
check("aviso: registro ilegível NÃO diz '0 sessões'", "NÃO consegui ler o registro" in (m := W.format_alarm("down", ST, NOW, ("ilegivel", "PermissionError: x"), "x", ([], []))) and "0 sess" not in m, m)
m = W.format_alarm("down", ST, NOW, REG, "x", ([], ["loja /s3: rc 1"]))
check("aviso: loja ilegível vira nota e NÃO vira 'nenhuma bead'", "NÃO consegui ler: loja /s3: rc 1" in m and "nenhuma bead" not in m, m)
check("aviso: beads lidas e vazias = 'nenhuma'", "nenhuma bead" in W.format_alarm("down", ST, NOW, REG, "x", ([], [])))
dirty = "wa-" + chr(10) + "x" + chr(27) + "[31m" + chr(0x202e)
m = W.format_alarm("down", ST, NOW, ("ok", [dirty]), dirty, ([("wa-9", dirty)], [dirty]))
check("aviso: uma linha, sem controle nem marca bidi vindos de nome de arquivo/bd", "\n" not in m and chr(27) not in m and chr(0x202e) not in m, repr(m))
check("aviso: nomes demais viram '+N'", "+4" in W.format_alarm("down", ST, NOW, ("ok", ["s%d" % i for i in range(12)]), "x", ([], [])))
mb = W.format_alarm("blind", S(blind_since=NOW - 660), NOW, REG, "RuntimeError: boom", ([], []))
check("aviso cego: diz que NÃO sabe e não diz que o MBP caiu", "NÃO SEI" in mb and "11 min" in mb and "RuntimeError: boom" in mb and "sem resposta" not in mb, mb)

# ── run_cycle: mundo falso (registro no disco; sonda, gc e bd por seam). Cada rodada tem hora própria (NOW + t) ──
GCOK, BDOK = (0, json.dumps({"ok": True, "outcome": "delivered"}), ""), (0, json.dumps([bead("wa-77", "wa-worker-remote-mbp-1")]), "")
GCR, BDR, SENT = [GCOK], [BDOK], []
UP, DOWN = {TS: "ok", LAN: "ok"}, {TS: socket.timeout(), LAN: ConnectionRefusedError()}
RUN_D = os.path.join(W.STATE_DIR, "mbp", "running")


def run(argv, timeout):
    if "nudge" in argv:
        SENT.append(argv[4])
        return GCR[0]
    return BDR[0]


def fresh(names=("wa-worker-remote-mbp-1", "wa-worker-remote-mbp-2"), plan=DOWN, state=None):
    for p in (W.STATE_PATH, W.STATE_PATH + ".corrupt", RUN_D):
        if os.path.isfile(p):
            os.unlink(p)
    os.makedirs(RUN_D, exist_ok=True)
    for f in os.listdir(RUN_D):
        os.unlink(os.path.join(RUN_D, f))
    for n in names:
        open(os.path.join(RUN_D, n), "a").close()
    del SENT[:], LOG[:], DIAL[:]
    GCR[0], BDR[0], W.DRY_RUN, W._run, W.ADDR_LIST, W._dial, W.STORES = GCOK, BDOK, False, run, "u@a:22,u@b:22", dial_world(plan), ["/wa"]
    if state:
        W.save_state(state)


def go(t, plan=None):
    if plan is not None:
        W._dial = dial_world(plan)
    return W.run_cycle(NOW + t)


def unreadable_registry():
    os.rmdir(RUN_D)
    open(RUN_D, "w").close()  # um arquivo no lugar da pasta


fresh(names=())
check("quieto: sem sessão registrada não sonda, não grava, não envia", go(0) == 0 and not DIAL and not SENT and not os.path.exists(W.STATE_PATH) and any("quieto" in x for x in LOG), str(LOG))
fresh(plan=UP)
check("armado e no ar: last_ok = agora, sem aviso", go(0) == 0 and W.load_state()["last_ok"] == NOW and not SENT)
fresh()
go(0), go(599)
check("queda: a 1ª leitura e 599 s não avisam", not SENT and W.load_state()["down_since"] == NOW)
go(600)
check("queda: 600 s avisa UMA vez, com sessões, beads e a sonda", len(SENT) == 1 and all(p in SENT[0] for p in ("wa-worker-remote-mbp-2", "wa-77 (wa-worker-remote-mbp-1)", "a:22 prazo", "b:22 recusou", "10 min")), str(SENT))
check("queda: o estado guarda o aviso", W.load_state()["alerted"] == NOW + 600)
go(667), go(1200)
check("queda: não repete no mesmo episódio", len(SENT) == 1)
go(1300, UP)
check("volta: episódio zerado, last_ok guardado", W.load_state() == S(last_ok=NOW + 1300))
go(1400, DOWN), go(2000)
check("outra queda = outro episódio = outro aviso", len(SENT) == 2 and W.load_state()["alerted"] == NOW + 2000)

fresh(state=S(down_since=NOW - 3600))
GCR[0] = (1, "", "boom")  # gc que sai 1
rc1, a1 = go(0), W.load_state()["alerted"]
go(67)
check("nudge que falha: rc 0, não marca, tenta de novo a cada rodada", rc1 == 0 and a1 is None and len(SENT) == 2)
GCR[0] = GCOK
go(134), go(201)
check("nudge que volta a funcionar: marca e para", W.load_state()["alerted"] == NOW + 134 and len(SENT) == 3)

fresh(state=S(down_since=NOW - 3600))
real_save, W.save_state = W.save_state, lambda st: False
rc = go(0)
W.save_state = real_save
check("estado que não grava: NADA é enviado (nudge não se desfaz) e rc 1", rc == 1 and not SENT, str(SENT))
fresh(state=S(down_since=NOW - 3600))
tries = []
W.save_state = lambda st: tries.append(1) or len(tries) == 1  # grava a 1ª vez (antes de enviar) e falha a 2ª (a marca do aviso)
rc = go(0)
W.save_state = real_save
check("marca do aviso que não grava: o aviso já saiu, rc 1", rc == 1 and len(SENT) == 1)

fresh()
open(W.STATE_PATH, "w").write("{not json")
check("estado ilegível: nada enviado, posto de lado, rc 0", go(0) == 0 and not SENT and os.path.exists(W.STATE_PATH + ".corrupt") and not os.path.exists(W.STATE_PATH))
check("... e a rodada seguinte recomeça limpa", go(67) == 0 and W.load_state()["down_since"] == NOW + 67)
fresh()
open(W.STATE_PATH, "w").write("{not json")


def deny(a, b):
    raise PermissionError("negado")


real_replace, W.os.replace = W.os.replace, deny
rc = go(0)
W.os.replace = real_replace
check("estado ilegível que não dá para pôr de lado: rc 1 e nada enviado", rc == 1 and not SENT)

fresh(state=S(down_since=NOW - 3600))
W.DRY_RUN = True
check("dry-run: loga o que avisaria, não envia, não marca", go(0) == 0 and not SENT and W.load_state()["alerted"] is None and any("DRY_RUN" in x for x in LOG), str(LOG))
fresh()
W.DRY_RUN = True
go(0)
check("dry-run: o relógio do episódio é guardado (o ensaio chega ao A s)", W.load_state()["down_since"] == NOW)

fresh(names=(), plan=UP)
real_registry, W.read_registry = W.read_registry, lambda: ("ilegivel", "")
go(0)
W.read_registry = real_registry
check("registro ilegível arma mesmo com o motivo vazio (a regra não depende do texto)", len(DIAL) == 2, str(DIAL))
fresh(names=(), state=S(down_since=NOW - 3600))
unreadable_registry()
check("registro ilegível + MBP fora: AVISA dizendo que não sabe das sessões", go(0) == 0 and len(SENT) == 1 and "NÃO consegui ler o registro" in SENT[0], str(SENT))
fresh(names=(), plan=UP)
unreadable_registry()
check("registro ilegível + MBP no ar: sem aviso e o log diz que não sabe", go(0) == 0 and not SENT and any("registro ilegível" in x for x in LOG), str(LOG))

fresh(names=("s1",))
W.ADDR_LIST = "lixo torto"
go(0), go(600), go(667)
check("sonda cega por A s: UM aviso 'NÃO SEI', e só um", len(SENT) == 1 and "NÃO SEI" in SENT[0], str(SENT))
W.ADDR_LIST = "u@a:22,u@b:22"
go(700, UP)
check("sonda volta a enxergar: cegueira zerada", W.load_state()["blind_since"] is None and W.load_state()["last_ok"] == NOW + 700)

fresh(state=S(down_since=NOW - 3600))
BDR[0] = (1, "", "dolt fora")
go(0)
check("bd que falha não cala o aviso: ele sai dizendo que não leu", len(SENT) == 1 and "NÃO consegui ler" in SENT[0] and "dolt fora" in SENT[0], str(SENT))
fresh(state=S(down_since=NOW + 5000))
check("relógio recuou: sem aviso e a conta recomeça", go(0) == 0 and not SENT and W.load_state()["down_since"] == NOW)
fresh(names=(), state=S(last_ok=NOW - 5, down_since=NOW - 3600, alerted=NOW - 100))
go(0)
check("registro esvaziou: o episódio zera e last_ok fica", W.load_state() == S(last_ok=NOW - 5))

# ── o script de verdade, como subprocesso (gc e bd falsos no PATH): UM aviso por episódio, kill-switch, instância única ──
BIN, CITY, GCLOG = os.path.join(TMP, "bin"), os.path.join(TMP, "city"), os.path.join(TMP, "gc.log")
os.makedirs(BIN)
os.makedirs(os.path.join(CITY, ".gc", "state"))
for nm, body in (("gc", "echo \"$@\" >> '%s'\necho '{\"ok\":true,\"outcome\":\"delivered\"}'\n" % GCLOG), ("bd", "echo '[{\"id\":\"wa-77\",\"assignee\":\"wa-worker-remote-mbp-1\"}]'\n")):
    open(os.path.join(BIN, nm), "w").write("#!/bin/sh\n" + body)
    os.chmod(os.path.join(BIN, nm), 0o755)
srv = socket.socket()
srv.bind(("127.0.0.1", 0))
dead = srv.getsockname()[1]
srv.close()  # porta fechada: recusa na hora
ENV = dict(os.environ, GC_CITY_PATH=CITY, GC_EXEC_STATE_DIR=os.path.join(TMP, "e2e-ss"), GC_BIN=os.path.join(BIN, "gc"), BD_BIN=os.path.join(BIN, "bd"), MBP_DOWN_ADDRS="127.0.0.1:%d" % dead,
           MBP_DOWN_STORES="/wa", MBP_DOWN_AFTER_S="60", MBP_DOWN_ENABLED="1", MBP_DOWN_DRY_RUN="0")
os.makedirs(os.path.join(TMP, "e2e-ss", "mbp", "running"))
open(os.path.join(TMP, "e2e-ss", "mbp", "running", "wa-worker-remote-mbp-1"), "a").close()
json.dump({"down_since": int(time.time()) - 3600}, open(os.path.join(CITY, ".gc", "state", "mbp-down-alarm.json"), "w"))


def spawn(**extra):
    p = subprocess.run([sys.executable, SCRIPT], env=dict(ENV, **extra), capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout + p.stderr


rc, out = spawn()
g = open(GCLOG).read()
check("e2e: queda antiga com sessão registrada = UM nudge ao Mayor, rc 0", rc == 0 and g.count("session nudge mayor/") == 1 and "--delivery wait-idle" in g and "wa-77" in g and "wa-worker-remote-mbp-1" in g, out + g)
check("e2e: a 1ª linha do .out é o batimento", out.startswith("[mbp-down-alarm] start"), out)
rc, out = spawn()
check("e2e: a rodada seguinte não repete", rc == 0 and open(GCLOG).read().count("session nudge") == 1, out)
rc, out = spawn(MBP_DOWN_ENABLED="0")
check("e2e: kill-switch = no-op", rc == 0 and "kill-switch" in out and open(GCLOG).read().count("session nudge") == 1, out)
lock = open(os.path.join(CITY, ".gc", "mbp-down-alarm.lock"), "w")
fcntl.flock(lock, fcntl.LOCK_EX)
rc, out = spawn()
check("e2e: instância única (outra segura o lock)", rc == 0 and "outra instância" in out, out)
lock.close()

# ── os artefatos que o script cita: se o provider, o mbp-host.sh ou o guard mudarem, aqui quebra (a fonte não é o que roda) ──
def rd(rel):
    return open(os.path.join(HERE, rel), encoding="utf-8").read()


src, host_sh, guard_py, prov = open(SCRIPT, encoding="utf-8").read(), rd("mbp-host.sh"), rd("inflight-reclaim-guard.py"), rd("gc-session-ssh")
ts, lan = re.search(r"MBP_TS_HOST=\$\{MBP_TS_HOST:-([^}]+)\}", host_sh), re.search(r"MBP_LAN_HOST=\$\{MBP_LAN_HOST:-([^}]+)\}", host_sh)
check("endereços padrão = os do mbp-host.sh", bool(ts and lan) and (ts.group(1), lan.group(1)) == (W.DEFAULT_TS, W.DEFAULT_LAN))
g = re.search(r'MBP_NODE_ALIAS_RE = re\.compile\(r"([^"]+)"\)', guard_py)
check("alias do MBP = o do inflight-reclaim-guard", bool(g) and all((re.match(g.group(1), x) is not None) == (W.ALIAS_RE.fullmatch(x) is not None) for x in (
    "wa-worker-remote-mbp-1", "wa-worker-remote-mbp-9", "wa-worker-remote-mbp-0", "wa-worker-remote-mbp-10", "wa-worker-remote-4", "dog-remote-1", "x-wa-worker-remote-mbp-1")))
cap_host, own_host = re.search(r'^HOST = "([^"]+)"', rd("mbp-node-capacity.py"), re.M), re.search(r'"MBP_DOWN_HOST", "([^"]+)"', src)
check("host padrão = o HOST do mbp-node-capacity.py (e não o 'm' que a bead escreveu)", bool(cap_host and own_host) and cap_host.group(1) == own_host.group(1) == "mbp")
check("o registro mora onde o provider o grava: <estado>/<host>/running, estado = GC_EXEC_STATE_DIR ou <cidade>/.gc/runtime/session-ssh", 'os.path.join(self.state, "running")' in prov and 'os.environ.get("GC_EXEC_STATE_DIR")' in prov
      and 'os.path.join(self.city_guess, ".gc", "runtime", "session-ssh")' in prov and 'os.path.join(STATE_DIR, HOST, "running")' in src and 'os.path.join(CITY, ".gc", "runtime", "session-ssh")' in src)
PLIST = os.path.join(HERE, "com.gascity.mbp-down-alarm.plist")
pl = plistlib.load(open(PLIST, "rb"))
env = pl["EnvironmentVariables"]
check("plist: label, script e o python3 do sistema", pl["Label"] == "com.gascity.mbp-down-alarm" and pl["ProgramArguments"] == ["/usr/bin/python3", "/Users/athos/gt/.gascity-gastown-hq/scripts/mbp-down-alarm.py"])
check("plist: bd sem Dolt próprio, cidade, armado, sem RunAtLoad", env["BEADS_DOLT_AUTO_START"] == "0" and env["GC_CITY_PATH"] == "/Users/athos/gt/.gascity-gastown-hq" and env["MBP_DOWN_DRY_RUN"] == "0" and "RunAtLoad" not in pl)
check("plist: StartInterval fora das faixas redondas dos outros jobs e menor que A s", pl["StartInterval"] not in (60, 120, 180, 240, 300, 600, 900) and pl["StartInterval"] < W.AFTER_S)
check("plist: o .out é onde o script escreve o batimento", pl["StandardOutPath"].endswith("/.gc/logs/mbp-down-alarm.out"))
for lint in ("plist-comment-lint.py", "plist-bd-env-lint.py"):
    r = subprocess.run([sys.executable, os.path.join(HERE, lint), PLIST], capture_output=True, text=True)
    check("plist: %s rc 0" % lint, r.returncode == 0, r.stdout + r.stderr)
rb = rd("../docs/runbooks/mbp-down-alarm.md")
check("runbook: ## Contents, a receita de carregar e o desligar", "## Contents" in rb and "launchctl bootstrap" in rb and "MBP_DOWN_ENABLED=0" in rb)

shutil.rmtree(TMP, ignore_errors=True)  # a pasta temporária não fica para trás (só uma rodada que quebra a deixa, para olhar)
print("mbp-down-alarm selftest: %d ok, %d falhas" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
