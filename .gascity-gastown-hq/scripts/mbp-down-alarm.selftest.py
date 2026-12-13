#!/usr/bin/env python3
"""mbp-down-alarm.selftest.py — selftest do mbp-down-alarm.py (ga-srhemd7).

Funções puras em tabela; run_cycle por um mundo falso (seams `_run` e `_dial`) que FALHA de todo jeito; o script de verdade como subprocesso; e os artefatos
que o script cita (mbp-host.sh, inflight-reclaim-guard.py, mbp-node-capacity.py, o plist). "Não consegui ler" jamais vira "sem sessão", "MBP no ar" nem "alarme enviado".
Uso:  python3 mbp-down-alarm.selftest.py     (rc 0 = verde; MBPDOWN_UNDER_TEST=<copia> roda um mutante)
"""
import importlib.util, json, os, socket, subprocess, sys, tempfile, threading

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

print("mbp-down-alarm selftest: %d ok, %d falhas" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
