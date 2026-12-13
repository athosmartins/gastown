#!/usr/bin/env python3
"""mbp-down-alarm.selftest.py — selftest do mbp-down-alarm.py (ga-srhemd7).

Funções puras em tabela; run_cycle por um mundo falso (seams `_run` e `_dial`) que FALHA de todo jeito; o script de verdade como subprocesso; e os artefatos
que o script cita (mbp-host.sh, inflight-reclaim-guard.py, mbp-node-capacity.py, o plist). "Não consegui ler" jamais vira "sem sessão", "MBP no ar" nem "alarme enviado".
Uso:  python3 mbp-down-alarm.selftest.py     (rc 0 = verde; MBPDOWN_UNDER_TEST=<copia> roda um mutante)
"""
import errno, importlib.util, json, os, socket, subprocess, sys, tempfile, threading, time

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
for s, want in [("athos@athoss-macbook-pro", ("athoss-macbook-pro", 22)), ("mbp.local", ("mbp.local", 22)), ("u@h:2222", ("h", 2222)), ("127.0.0.1:65000", ("127.0.0.1", 65000))]:
    check("parse_addr(%r)" % s, W.parse_addr(s) == want, str(W.parse_addr(s)))
for s in ("", " ", "-oProxyCommand=x", "a b", "h:0", "h:99999", "h:abc", "u@", "@h", "h;rm", None, 5):
    check("parse_addr(%r) -> None" % (s,), W.parse_addr(s) is None)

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
real_replace = W.os.replace
W.os.replace = lambda a, b: open(b, "w").write("{}")  # a escrita "deu certo" mas o arquivo não é o que foi escrito
check("estado: gravação que não confere na releitura = False", W.save_state(good) is False)
W.os.replace = real_replace
open(os.path.join(TMP, "afile"), "w").close()
w_path, W.STATE_PATH = W.STATE_PATH, os.path.join(TMP, "afile", "sub", "s.json")  # o pai é um arquivo: não dá para gravar
check("estado: pasta não gravável = False (nada é enviado depois)", W.save_state(good) is False)
W.STATE_PATH = w_path

# ── _sh: o grupo de processos inteiro morre no prazo (subprocess.run esperaria o neto soltar o pipe) ──
check("_sh: devolve (rc, saída, erro)", W._sh([sys.executable, "-c", "import sys; print('oi'); sys.stderr.write('x'); sys.exit(3)"], 20) == (3, "oi\n", "x"))
check("_sh: comando que não existe = None", W._sh(["/nonexistent/mbp-down-alarm-bin"], 5) is None)
t0 = time.time()
check("_sh: prazo estourado (neto segurando o pipe) = None, sem esperar o neto", W._sh(["sh", "-c", "sleep 30 & wait"], 1) is None and time.time() - t0 < 10, "%.1fs" % (time.time() - t0))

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
    check("probe: volta no prazo (%s)" % name, time.time() - t0 < 3, "%.1fs" % (time.time() - t0))
del DIAL[:]
for bad_list in ("u@a:22,bad addr", "", "u@a:22,"):
    W.ADDR_LIST, W._dial = bad_list, dial_world({})
    got = W.probe()
    check("probe: lista de endereços torta (%r) = cego, sem discar" % bad_list, got[0] == "blind" and not DIAL, str((got, DIAL)))
srv = socket.socket()
srv.bind(("127.0.0.1", 0))
srv.listen(1)
W._dial, W.ADDR_LIST = socket.create_connection, "127.0.0.1:%d" % srv.getsockname()[1]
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
                                      bead("wa-5", None), {"id": "wa-6"}]), ""),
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
check("aviso: loja ilegível aparece como nota", "NÃO consegui ler" in W.format_alarm("down", ST, NOW, REG, "x", ([], ["loja /s3: rc 1"])) and "loja /s3: rc 1" in W.format_alarm("down", ST, NOW, REG, "x", ([], ["loja /s3: rc 1"])))
check("aviso: beads lidas e vazias = 'nenhuma'", "nenhuma bead" in W.format_alarm("down", ST, NOW, REG, "x", ([], [])))
dirty = "wa-" + chr(10) + "x" + chr(27) + "[31m" + chr(0x202e)
m = W.format_alarm("down", ST, NOW, ("ok", [dirty]), dirty, ([("wa-9", dirty)], [dirty]))
check("aviso: uma linha, sem controle nem marca bidi vindos de nome de arquivo/bd", "\n" not in m and chr(27) not in m and chr(0x202e) not in m, repr(m))
check("aviso: nomes demais viram '+N'", "+4" in W.format_alarm("down", ST, NOW, ("ok", ["s%d" % i for i in range(12)]), "x", ([], [])))
mb = W.format_alarm("blind", S(blind_since=NOW - 660), NOW, REG, "RuntimeError: boom", ([], []))
check("aviso cego: diz que NÃO sabe e não diz que o MBP caiu", "NÃO SEI" in mb and "11 min" in mb and "RuntimeError: boom" in mb and "sem resposta" not in mb, mb)

print("mbp-down-alarm selftest: %d ok, %d falhas" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
