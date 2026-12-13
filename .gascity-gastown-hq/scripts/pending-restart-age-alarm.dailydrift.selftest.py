#!/usr/bin/env python3
"""pending-restart-age-alarm.dailydrift.selftest.py — trava de teste da ga-07tku8u (3 achados RARO do gate em ga-ultd2lp.1.3: a medida diária).

Os três defeitos são o mesmo erro: dado torto que a medida lê como se estivesse tudo bem.
 (1) _measure_day jogava fora em silêncio a linha do store que não sabe ler: um merge sem id ou horário legível sumia da conta (dia com um merge a menos) e um
     evento sem horário legível sumia do histórico da bead (um add perdido faz bead presa parecer nunca presa, e ela lê "no ar").
 (2) classify_merged tomava max(rm) como a entrega mesmo quando um add mais novo, ou o rótulo ainda ligado, mostrava que a bead foi presa de novo depois dele e
     fechada à mão: lia "no ar" pelo primeiro rm.
 (3) _upsert_daily e _daily_row_at pegavam OSError e não UnicodeDecodeError: um arquivo diário que não é UTF-8 escapava como exceção, o run_cycle a engolia
     ("a medida diária falhou") e a linha de hoje nem chegava a ser tentada.

Aqui o run_cycle de verdade roda num mundo falso (bd/gc/notify) e lê o arquivo diário que ele grava; o classify_merged e as funções do arquivo diário também são
chamados direto. Controles que já passam hoje: linha legível de bead de fora é ruído (não envenena o lote), o último rm vale, empate de segundo não é hold novo,
arquivo UTF-8 com acento e linha solta que não é JSON seguem como estão.
Uso: python3 -B -I pending-restart-age-alarm.dailydrift.selftest.py   (rc 0 = verde; PRA_UNDER_TEST=<cópia do script> roda o teste contra um mutante)
"""
import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("PRA_UNDER_TEST", os.path.join(HERE, "pending-restart-age-alarm.py"))
_spec = importlib.util.spec_from_file_location("pra_dailydrift_under_test", SCRIPT)
W = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(W)

H, NOW = 3600, 1_790_000_000
OK, BAD = [0], []
TMP = tempfile.mkdtemp(prefix="pra-dailydrift-")
W.STATE_PATH = os.path.join(TMP, "state.json")
W.DAILY_PATH = os.path.join(TMP, "daily.jsonl")  # nunca o arquivo diário real da cidade
W.DELIVERY_LOG = os.path.join(TMP, "story-delivery.log")
W.BD_BIN, W.GC_BIN, W.NOTIFY_BIN, W.STORE, W.CITY = "bd", "gc", "notify", "/wa", "/c"
W.DRY_RUN = False
TODAY = time.strftime("%Y-%m-%d", time.localtime(NOW))
LBL = "delivery:pending-restart"
BUCKETS = ("on_time", "late", "not_on_air", "open_within_2h", "close_retry_exhausted", "unknown")


def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print("  FAIL %s %s" % (name, extra))


def iso(ago):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - ago))


def fresh():
    for q in (W.STATE_PATH, W.STATE_PATH + ".corrupt", W.DAILY_PATH, W.DAILY_PATH + ".tmp"):
        if os.path.exists(q):
            os.remove(q)


class World:
    """bd/gc/notify falsos: nada preso (bd list vazio), então só a medida diária roda de verdade. `bd sql` responde pela tabela que a consulta lê."""
    def __init__(self, merges, mevents=(), missues=(), mlabels=(), first_events=None):
        self.d = dict(merges=merges, mevents=mevents, missues=missues, mlabels=mlabels)
        self.first_events, self.n_ev = first_events, 0  # first_events: a resposta SÓ da 1ª consulta de eventos de cada medida (o 1º lote de 150)

    def __call__(self, argv, timeout):
        if argv[0] == W.BD_BIN and "list" in argv:
            return (0, "[]")
        if argv[0] == W.BD_BIN and "sql" in argv:
            q = argv[-1]
            if "FROM comments" in q and "merged to" in q:
                self.n_ev = 0
                return (0, json.dumps(self.d["merges"]))
            if "FROM events" in q:
                self.n_ev += 1
                return (0, json.dumps(self.first_events if self.first_events is not None and self.n_ev == 1 else self.d["mevents"]))
            if "FROM issues" in q:
                return (0, json.dumps(self.d["missues"]))
            if "FROM labels" in q:
                return (0, json.dumps(self.d["mlabels"]))
        return None


def cycle(world, seed=None):
    """(a linha de HOJE do arquivo diário ou None, o log da rodada, o rc). `seed`: os bytes que o arquivo diário já tem antes da rodada."""
    fresh()
    if seed is not None:
        with open(W.DAILY_PATH, "wb") as f:
            f.write(seed)
    W._run = world
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = W.run_cycle(NOW)
    rows = []
    if os.path.exists(W.DAILY_PATH):
        try:
            with open(W.DAILY_PATH, "rb") as f:
                rows = [json.loads(l) for l in f.read().decode("utf-8").split("\n") if l.strip()]
        except (UnicodeDecodeError, ValueError, RecursionError):
            rows = []  # arquivo torto: nenhuma linha de hoje para ler
    return next((r for r in rows if isinstance(r, dict) and r.get("day") == TODAY), None), buf.getvalue(), rc


def warn_of(log):
    """As linhas WARN da medida de HOJE que falam de linha ilegível."""
    return [l for l in log.splitlines() if "WARN" in l and "medida de %s" % TODAY in l and "ilegível" in l]


def total_ok(row):
    return row is not None and row["merged"] == sum(row[k] for k in BUCKETS)


def merge(i, ago=20 * H):
    return {"issue_id": i, "at": iso(ago)}


def closed(i, after, ago=20 * H):
    """Estado de uma bead mergeada `ago` atrás e fechada `after` segundos depois do merge."""
    return {"id": i, "status": "closed", "closed_at": iso(ago - after)}


def event(i, comment, after, ago=20 * H):
    return {"issue_id": i, "comment": comment, "created_at": iso(ago - after)}


ADD, RM = "Added label: " + LBL, "Removed label: " + LBL
W1 = [merge("wa-1")]
S1 = [closed("wa-1", 1 * H)]  # wa-1: nunca presa, fechada 1 h depois do merge -> no ar
print("== pending-restart-age-alarm dailydrift selftest ==")

# ── achado 1a: merge que a medida não lê ─────────────────────────────────────────────
# controle: tudo legível -> 1 merge, no ar, e nenhum aviso de linha ilegível
row, log, rc = cycle(World(W1, [], S1))
check("controle: tudo legível -> merged=1 on_time=1 unknown=0 e rc 0", row and (row["merged"], row["on_time"], row["unknown"]) == (1, 1, 0) and rc == 0, "%s rc=%s" % (row, rc))
check("controle: tudo legível -> nenhum WARN de linha ilegível", warn_of(log) == [], str(warn_of(log)))
for name, token, bad in [
    ("id com espaço (fora do formato)", "wa mau id", {"issue_id": "wa mau id", "at": iso(20 * H)}),
    ("id vazio", None, {"issue_id": "", "at": iso(20 * H)}),
    ("id que não é texto (null)", None, {"issue_id": None, "at": iso(20 * H)}),
    ("horário que não é data", "ontem de tarde", {"issue_id": "wa-2", "at": "ontem de tarde"}),
    ("horário null", None, {"issue_id": "wa-2", "at": None}),
]:
    row, log, rc = cycle(World(W1 + [bad], [], S1))
    w = warn_of(log)
    check("achado 1, merge ilegível (%s): a linha do dia é gravada e a soma das categorias fecha" % name, total_ok(row), str(row))
    check("achado 1, merge ilegível (%s): a ilegível CONTA (merged=2) como desconhecida e a boa segue no ar" % name,
          row and (row["merged"], row["unknown"], row["on_time"]) == (2, 1, 1), str(row))
    check("achado 1, merge ilegível (%s): o log diz 1 merge(s) e DESCONHECIDA, numa linha só" % name,
          len(w) == 1 and "1 merge(s)" in w[0] and "DESCONHECIDA" in w[0], str(w))
    if token:
        check("achado 1, merge ilegível (%s): o log mostra a linha" % name, w and token in w[0], str(w))
row, log, rc = cycle(World([{"issue_id": "wa mau id", "at": iso(20 * H)}]))
check("achado 1, dia com SÓ um merge ilegível: grava merged=1 unknown=1 (nunca '0 merges')", total_ok(row) and (row["merged"], row["unknown"]) == (1, 1), str(row))

# ── achado 1b: evento, rótulo e estado que a medida não lê ───────────────────────────
# wa-2: presa (add) e fechada 3 h depois do merge -> atrasada. Se o add some do histórico ela lê "nunca presa" e, fechada, "no ar".
W2 = W1 + [merge("wa-2")]
S2 = S1 + [closed("wa-2", 3 * H)]
row, log, rc = cycle(World(W2, [event("wa-2", ADD, -60)], S2))
check("controle: add legível -> wa-2 atrasada, wa-1 no ar, nada desconhecido", row and (row["late"], row["on_time"], row["unknown"]) == (1, 1, 0), str(row))
check("controle: add legível -> nenhum WARN de linha ilegível", warn_of(log) == [], str(warn_of(log)))
row, log, rc = cycle(World(W2, [event("wa-2", ADD, -60), event("wa-9", ADD, -60)], S2))
check("controle: evento LEGÍVEL de bead que não está no dia é ruído (não envenena o lote, não gera WARN)",
      row and (row["late"], row["on_time"], row["unknown"]) == (1, 1, 0) and warn_of(log) == [], "%s %s" % (row, warn_of(log)))
for name, bad in [
    ("horário que não é data", {"issue_id": "wa-2", "comment": ADD, "created_at": "faz tempo"}),
    ("horário null", {"issue_id": "wa-2", "comment": ADD, "created_at": None}),
    ("texto que não é texto (null)", {"issue_id": "wa-2", "comment": None, "created_at": iso(20 * H + 60)}),
    ("texto fora do par add/rm", {"issue_id": "wa-2", "comment": "Alterado: outra coisa", "created_at": iso(20 * H + 60)}),
]:
    row, log, rc = cycle(World(W2, [bad], S2))
    w = warn_of(log)
    check("achado 1, evento ilegível (%s): a bead dele é DESCONHECIDA, não 'no ar' (o add perdido a faria parecer nunca presa)" % name,
          row and (row["unknown"], row["on_time"], row["late"]) == (1, 1, 0), str(row))
    check("achado 1, evento ilegível (%s): a soma fecha e o log diz 1 linha(s) e DESCONHECIDA" % name,
          total_ok(row) and len(w) == 1 and "1 linha(s)" in w[0] and "DESCONHECIDA" in w[0], "%s %s" % (row, w))
row, log, rc = cycle(World(W2, [event("wa-2", ADD, -60), {"issue_id": "wa-2", "comment": RM, "created_at": "faz tempo"}], S2))
check("achado 1, add legível + rm ilegível: DESCONHECIDA (não 'atrasada pelo fecho' com a metade do histórico)", row and (row["unknown"], row["late"]) == (1, 0), str(row))
row, log, rc = cycle(World(W2, [{"issue_id": None, "comment": ADD, "created_at": iso(20 * H + 60)}], S2))
check("achado 1, evento sem id (não diz de quem é): o lote inteiro vira DESCONHECIDO", row and (row["unknown"], row["on_time"]) == (2, 0), str(row))
big = ["wa-%03d" % i for i in range(152)]  # 152 beads = 1 lote de 150 + 1 de 2
row, log, rc = cycle(World([merge(i) for i in big], [], [closed(i, H) for i in big], first_events=[{"issue_id": None, "comment": ADD, "created_at": iso(20 * H + 60)}]))
check("achado 1, evento sem id no 1º lote de 150: só esse lote vira DESCONHECIDO (o 2º segue no ar)", total_ok(row) and (row["merged"], row["unknown"], row["on_time"]) == (152, 150, 2), str(row))
row, log, rc = cycle(World(W2, [], S2, [{"issue_id": None, "label": LBL}]))
check("achado 1, rótulo sem id: o lote inteiro vira DESCONHECIDO", row and (row["unknown"], row["on_time"]) == (2, 0), str(row))
row, log, rc = cycle(World(W2, [], S2, [{"issue_id": "wa-2", "label": None}]))
check("achado 1, rótulo sem texto: a bead dele vira DESCONHECIDA e a outra segue no ar", row and (row["unknown"], row["on_time"]) == (1, 1), str(row))
row, log, rc = cycle(World(W2, [], S1 + [{"id": None, "status": "closed", "closed_at": iso(20 * H - 3 * H)}]))
w = warn_of(log)
check("achado 1, estado sem id: a bead sem estado é DESCONHECIDA (já era) e o log agora diz 1 linha(s)",
      row and (row["unknown"], row["on_time"]) == (1, 1) and len(w) == 1 and "1 linha(s)" in w[0], "%s %s" % (row, w))

# ── achado 2: o rm só prova a entrega se nada prendeu a bead de novo depois dele ──────
M0 = NOW - 20 * H  # o merge das células puras


def ev(kind, after):
    return (kind, M0 + after)


def cur(status, labels=(), closed_at=None):
    return {"status": status, "closed_at": closed_at, "labels": set(labels)}


def done(after, labels=()):
    return cur("closed", labels, closed_at=iso(20 * H - after))


for name, evs, c, want in [
    ("solta em 1 h, presa de novo em 3 h (add mais novo), fechada à mão em 30 h com o rótulo ligado -> atrasada pelo fecho",
     [ev("add", 60), ev("rm", H), ev("add", 3 * H)], done(30 * H, [LBL]), "late"),
    ("o mesmo sem o rótulo na tabela (só o add mais novo no log) -> atrasada pelo fecho",
     [ev("add", 60), ev("rm", H), ev("add", 3 * H)], done(30 * H), "late"),
    ("solta em 1 h, rótulo LIGADO e nenhum add depois (o rótulo manda), fechada em 30 h -> atrasada pelo fecho",
     [ev("add", 60), ev("rm", H)], done(30 * H, [LBL]), "late"),
    ("add 1 s DEPOIS do rm, sem rótulo, fechada em 30 h -> atrasada pelo fecho (basta 1 s: o empate é que não conta)",
     [ev("add", 60), ev("rm", H), ev("add", H + 1)], done(30 * H), "late"),
    ("presa de novo, fechada à mão em 1 h com o rótulo ligado -> no ar pelo fecho (a regra de 'presa e sem rm')",
     [ev("add", 60), ev("rm", 600), ev("add", 1200)], done(H, [LBL]), "on_time"),
    ("presa de novo, rótulo ligado, fechada SEM closed_at legível -> desconhecida (o rm velho não prova)",
     [ev("add", 60), ev("rm", H), ev("add", 3 * H)], cur("closed", [LBL]), "unknown"),
    ("presa de novo, rótulo ligado, fechada ANTES do merge -> desconhecida",
     [ev("add", 60), ev("rm", H), ev("add", 3 * H)], done(-5 * H, [LBL]), "unknown"),
    ("controle: solta em 1 h, presa de novo em 1 h 10 min e SOLTA outra vez em 1 h 50 min, fechada em 10 h sem rótulo -> no ar (vale o último rm; latência de fecho não é de entrega)",
     [ev("add", 60), ev("rm", H), ev("add", H + 600), ev("rm", 6600)], done(10 * H), "on_time"),
    ("controle: presa e solta em 1 h, fechada em 10 h, sem rótulo -> no ar",
     [ev("add", 60), ev("rm", H)], done(10 * H), "on_time"),
    ("controle: add e rm no MESMO segundo, sem rótulo, fechada em 10 h -> no ar (empate não é hold novo)",
     [ev("add", H), ev("rm", H)], done(10 * H), "on_time"),
    ("controle: solta em 3 h, presa de novo em 4 h e solta em 5 h -> atrasada pelo último rm",
     [ev("add", 60), ev("rm", 3 * H), ev("add", 4 * H), ev("rm", 5 * H)], done(10 * H), "late"),
]:
    got = W.classify_merged(M0, evs, c, NOW)
    check("achado 2: " + name, got == want, "got %r" % (got,))
row, log, rc = cycle(World(W1, [event("wa-1", ADD, -60), event("wa-1", RM, 1 * H), event("wa-1", ADD, 3 * H)], [closed("wa-1", 30 * H)], [{"issue_id": "wa-1", "label": LBL}]))
check("achado 2, ponta a ponta: re-hold + fechada à mão com o rótulo ligado -> atrasada (não 'no ar')", row and (row["late"], row["on_time"]) == (1, 0), str(row))

# ── achado 3: arquivo diário que não é UTF-8 ─────────────────────────────────────────
OLD = json.dumps({"day": "2020-01-01", "merged": 3}).encode("utf-8") + b"\n"
NOT_UTF8 = bytes([0xFF, 0xFE, 0x80]) + b" lixo binario\n"
DEEP = b"[" * 100000 + b"\n"
NEW = {"day": TODAY, "merged": 1, "at": iso(0)}


def raises(exc, fn, *a):
    try:
        fn(*a)
    except exc:
        return True
    except Exception:
        return False
    return False


def put(data):
    fresh()
    with open(W.DAILY_PATH, "wb") as f:
        f.write(data)


def get():
    with open(W.DAILY_PATH, "rb") as f:
        return f.read()


def attempt(fn, *a):
    """(o que devolveu, o que levantou, o que logou): a exceção vira dado do teste em vez de derrubá-lo."""
    buf = io.StringIO()
    try:
        with contextlib.redirect_stdout(buf):
            return fn(*a), None, buf.getvalue()
    except Exception as e:
        return None, e, buf.getvalue()


# as injeções são REAIS: sem isto um Python que decodifica o byte ou aguenta o aninhamento deixaria os casos abaixo passarem de graça
check("injeção: os bytes do arquivo torto NÃO decodificam em UTF-8", raises(UnicodeDecodeError, NOT_UTF8.decode, "utf-8"))
check("injeção: a linha de aninhamento absurdo levanta RecursionError no json", raises(RecursionError, json.loads, DEEP.decode("ascii")))
for name, data in [("bytes inválidos no meio de linhas boas", OLD + NOT_UTF8 + OLD), ("arquivo inteiro binário", bytes([0, 1, 254, 255]) * 64)]:
    put(data)
    ret, exc, out = attempt(W._upsert_daily, NEW)
    check("achado 3, %s: _upsert_daily devolve False (não levanta)" % name, ret is False and exc is None, "ret=%r exc=%r" % (ret, exc))
    check("achado 3, %s: o arquivo fica como estava e o log diz que não conseguiu ler" % name, get() == data and "não consegui ler" in out, out[-160:])
    ret, exc, _ = attempt(W._daily_row_at, TODAY)
    check("achado 3, %s: _daily_row_at devolve ('err', None) (não levanta)" % name, ret == ("err", None) and exc is None, "ret=%r exc=%r" % (ret, exc))
seed = OLD + NOT_UTF8
row, log, rc = cycle(World(W1, [], S1), seed)
blind = [l for l in log.splitlines() if "MEDIDA CEGA" in l]
check("achado 3, ponta a ponta: a medida não vira exceção ('a medida diária falhou')", "a medida diária falhou" not in log, log[-200:])
check("achado 3, ponta a ponta: ontem E hoje dizem MEDIDA CEGA com o motivo (a de hoje não é pulada)", len(blind) == 2 and all("não consegui ler" in l for l in blind), str(blind))
check("achado 3, ponta a ponta: o arquivo fica como estava e o alarme segue (rc 0)", get() == seed and rc == 0, "rc=%s" % rc)
# a linha solta que NÃO é JSON (ou aninha demais) não torna o arquivo ilegível: fica como está, e a linha do dia entra
for name, junk in [("linha solta que não é JSON", b"{isto nao e json\n"), ("linha com aninhamento absurdo", DEEP)]:
    put(OLD + junk)
    ret, exc, out = attempt(W._upsert_daily, NEW)
    mine = json.dumps(NEW, sort_keys=True).encode("utf-8") + b"\n"
    check("%s: _upsert_daily grava a linha do dia e guarda a linha torta como está (não levanta)" % ("achado 3, " + name if junk is DEEP else "controle, " + name),
          ret is True and exc is None and get() == OLD + junk + mine, "ret=%r exc=%r" % (ret, exc))
put(OLD + DEEP)
ret, exc, _ = attempt(W._daily_row_at, TODAY)
check("achado 3, linha com aninhamento absurdo e sem a linha do dia: _daily_row_at pula a torta e diz ('none', None)", ret == ("none", None) and exc is None, "ret=%r exc=%r" % (ret, exc))
attempt(W._upsert_daily, NEW)
ret, exc, _ = attempt(W._daily_row_at, TODAY)
check("achado 3, linha com aninhamento absurdo e a linha do dia: _daily_row_at acha a de hoje ('ok', horário)", ret == ("ok", NOW) and exc is None, "ret=%r exc=%r" % (ret, exc))
# controle: UTF-8 VÁLIDO com acento numa linha solta: a anotação e a linha antiga voltam byte a byte (o conserto não recusa todo arquivo com não-ASCII)
NOTE = "# anotação à mão\n".encode("utf-8")
put(NOTE + OLD)
ret, exc, out = attempt(W._upsert_daily, NEW)
check("controle: arquivo UTF-8 com acento -> grava e devolve as outras linhas byte a byte", ret is True and exc is None and get() == NOTE + OLD + json.dumps(NEW, sort_keys=True).encode("utf-8") + b"\n", "ret=%r exc=%r" % (ret, exc))
ret, exc, _ = attempt(W._daily_row_at, TODAY)
check("controle: arquivo UTF-8 com acento -> _daily_row_at lê ('ok', horário)", ret == ("ok", NOW) and exc is None, "ret=%r exc=%r" % (ret, exc))
fresh()

print("OK=%d FAIL=%d" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
