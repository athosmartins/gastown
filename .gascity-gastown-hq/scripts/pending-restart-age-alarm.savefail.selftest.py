#!/usr/bin/env python3
"""pending-restart-age-alarm.savefail.selftest.py — ga-v0r8pbl (RARO do gate em ga-ultd2lp.1.1): estado do alarme que NÃO grava não repete o alarme a cada rodada.

O nudge e o notify não se desfazem. Com o envio ANTES da gravação, um disco cheio ou sem permissão deixava o estado velho no lugar e o mesmo agregado
(e o aviso de "DETECTOR CEGO") saía de novo a cada 1207 s. Aqui o estado não grava por um erro REAL do sistema (um DIRETÓRIO no lugar do arquivo temporário:
open() levanta IsADirectoryError, como um arquivo sem permissão) e conta-se o que SAI em cada rodada. A leitura do estado segue boa: a falha é só de escrita.
Uso:  python3 pending-restart-age-alarm.savefail.selftest.py     (rc 0 = verde; PRA_UNDER_TEST=<copia> roda um mutante)
"""
import contextlib, importlib.util, io, json, os, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("PRA_UNDER_TEST", os.path.join(HERE, "pending-restart-age-alarm.py"))
_spec = importlib.util.spec_from_file_location("pra_under_test", SCRIPT)
W = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(W)

H = 3600
NOW = 1_790_000_000
ROUND = 1207  # o StartInterval do plist: o tempo entre duas rodadas
OK, BAD = [0], []
TMP = tempfile.mkdtemp(prefix="pra-savefail-")
W.STATE_PATH = os.path.join(TMP, "state.json")
W.DELIVERY_LOG = os.path.join(TMP, "story-delivery.log")  # ausente: o texto diz que não leu o motivo do reconciler; nunca o log real da cidade
W.BD_BIN, W.GC_BIN, W.NOTIFY_BIN, W.STORE, W.CITY = "bd", "gc", "notify", "/wa", "/c"
W.DRY_RUN = False
BLOCK = W.STATE_PATH + ".tmp"  # o arquivo temporário que _save_state escreve antes do os.replace


def check(name, cond, extra=""):
    if cond:
        OK[0] += 1
    else:
        BAD.append(name)
        print("  FAIL %s %s" % (name, extra))


def iso(ago):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - ago))


class World:
    """bd/gc/notify de mentira. on_send roda quando um nudge ou notify sai: o disco pode quebrar no MEIO da rodada."""
    def __init__(self, on_send=None, **kw):
        self.d = dict(list=(0, "[]"), anchors=(0, "[]"), holds=(0, "[]"), comments=(0, "[]"),
                      nudge=(0, json.dumps({"ok": True, "outcome": "delivered"})), notify=(0, ""))
        self.d.update(kw)
        self.on_send = on_send
        self.calls = []

    def __call__(self, argv, timeout):
        self.calls.append(argv)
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
        if (argv[0] == W.GC_BIN and "nudge" in argv) or argv[0] == W.NOTIFY_BIN:
            if self.on_send:
                self.on_send()
            return self.d["nudge"] if argv[0] == W.GC_BIN else self.d["notify"]
        return None

    def nudges(self):
        return [c for c in self.calls if c[0] == W.GC_BIN and "nudge" in c]

    def out(self):
        """(nudges, notifies) que SAÍRAM nesta rodada."""
        return (len(self.nudges()), len([c for c in self.calls if c[0] == W.NOTIFY_BIN]))


def beadlist(*ids):
    return (0, json.dumps([{"id": i, "status": "open", "labels": ["delivery:pending-restart"]} for i in ids]))


def anchors(**by):
    return (0, json.dumps([{"issue_id": k, "at": iso(v)} for k, v in by.items()]))


def fresh():
    for q in (W.STATE_PATH, W.STATE_PATH + ".corrupt", BLOCK):
        if os.path.isdir(q):
            os.rmdir(q)
        elif os.path.exists(q):
            os.remove(q)


def break_disk():
    if not os.path.isdir(BLOCK):
        os.mkdir(BLOCK)


def fix_disk():
    if os.path.isdir(BLOCK):
        os.rmdir(BLOCK)


def go(world, k):
    """A rodada k (1207 s depois da anterior): (rc, o que o script escreveu no log)."""
    W._run = world
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = W.run_cycle(NOW + k * ROUND)
    return rc, buf.getvalue()


def state():
    with open(W.STATE_PATH) as f:
        return json.load(f)


def agg(**kw):
    """Uma bead de 3 h no pending-restart: alarma na faixa >2 h."""
    return World(list=beadlist("wa-a"), anchors=anchors(**{"wa-a": 3 * H}), **kw)


print("== pending-restart-age-alarm savefail selftest ==")

# 0) a injeção é REAL e só quebra a escrita: se quebrasse a leitura, seria o caminho "estado ilegível" (que já não envia) e os testes passariam de graça
fresh()
break_disk()
try:
    open(BLOCK, "w")
    raised = None
except IsADirectoryError as e:
    raised = e
check("injeção: gravar o arquivo temporário falha de verdade (IsADirectoryError)", raised is not None)
with contextlib.redirect_stdout(io.StringIO()):
    saved = W._save_state(W._empty_state())
check("injeção: _save_state devolve False", saved is False, str(saved))
check("injeção: a LEITURA do estado segue boa (estado vazio, não None)", W._load_state() == W._empty_state(), str(W._load_state()))
fix_disk()
# controle: sem falha injetada a rodada envia 1 nudge + 1 notify e marca a faixa (um mutante que nunca envia passaria nos testes abaixo de graça)
fresh()
w0 = agg()
rc0, _ = go(w0, 0)
check("controle: disco bom, a rodada envia 1 nudge + 1 notify e sai rc 0", w0.out() == (1, 1) and rc0 == 0, "%s rc=%s" % (w0.out(), rc0))
check("controle: disco bom, o estado marca a faixa >2 h", state()["alarmed"] == {"wa-a": 0}, str(state()))

# 1) AGREGADO, estado que não grava: 3 rodadas seguidas e NADA sai (antes do conserto o mesmo agregado saía a cada rodada)
fresh()
break_disk()
for k in (1, 2, 3):
    w = agg()
    rc, log = go(w, k)
    check("agregado, estado não grava, rodada %d: nenhum nudge nem notify" % k, w.out() == (0, 0), "saiu %s" % (w.out(),))
    check("agregado, estado não grava, rodada %d: rc 1" % k, rc == 1, "rc=%s" % rc)
    if k == 1:
        check("agregado, estado não grava: o log diz que nada é enviado", "STATE-ERROR" in log and "nada é enviado" in log, repr(log[-160:]))
# 2) o disco volta: o alarme sai UMA vez (atrasou, não se perdeu) e a rodada seguinte já cala
fix_disk()
w = agg()
rc, _ = go(w, 4)
check("disco de volta: o alarme sai 1 nudge + 1 notify (não se perdeu) e rc 0", w.out() == (1, 1) and rc == 0, "%s rc=%s" % (w.out(), rc))
check("disco de volta: o estado marca a faixa", state()["alarmed"] == {"wa-a": 0}, str(state()))
w = agg()
go(w, 5)
check("disco de volta: a rodada seguinte não repete", w.out() == (0, 0), "saiu %s" % (w.out(),))

# 3) AGREGADO, corrida: o disco quebra DURANTE o envio (depois de qualquer gravação feita antes dele): no máximo 1 duplicata, nunca 1 por rodada
fresh()
w = agg(on_send=break_disk)
rc, _ = go(w, 1)
check("corrida: esta rodada ainda envia 1 nudge + 1 notify e sai rc 1 (a gravação final falhou)", w.out() == (1, 1) and rc == 1, "%s rc=%s" % (w.out(), rc))
w = agg()
rc, _ = go(w, 2)
check("corrida: a rodada seguinte (disco ainda quebrado) NÃO repete o agregado", w.out() == (0, 0), "saiu %s" % (w.out(),))
fix_disk()
w = agg()
rc, _ = go(w, 3)
check("corrida: disco de volta, o alarme sai 1 vez (a duplicata única) e rc 0", w.out() == (1, 1) and rc == 0, "%s rc=%s" % (w.out(), rc))
w = agg()
go(w, 4)
check("corrida: e a rodada depois dela cala", w.out() == (0, 0), "saiu %s" % (w.out(),))


def blind(**kw):
    """bd list falha (rc 1): o store do WA está ilegível, a rodada é CEGA."""
    return World(list=(1, ""), **kw)


# 4) DETECTOR CEGO, estado que não grava: 2 rodadas cegas com disco bom gravam o contador (2); com o disco quebrado a 3ª e a 4ª NÃO enviam o aviso
fresh()
for k in (1, 2):
    w = blind()
    go(w, k)
    check("cego, rodada %d (disco bom): ainda não avisa" % k, w.out() == (0, 0), "saiu %s" % (w.out(),))
check("cego: o contador 2 está gravado", state()["blind"] == 2, str(state()))
break_disk()
for k in (3, 4):
    w = blind()
    rc, _ = go(w, k)
    check("cego, rodada %d, estado não grava: o aviso de detector cego NÃO sai" % k, w.out() == (0, 0), "saiu %s" % (w.out(),))
fix_disk()
w = blind()
rc, _ = go(w, 5)
text = " ".join(w.nudges()[0]) if w.nudges() else ""
check("cego, disco de volta: o aviso sai 1 nudge + 1 notify, e é o de DETECTOR CEGO", w.out() == (1, 1) and "DETECTOR CEGO" in text, "%s %s" % (w.out(), text[:80]))
check("cego, disco de volta: o estado lembra que avisou", state()["blind_notified"] is True, str(state()))
w = blind()
go(w, 6)
check("cego, rodada seguinte: não repete o aviso", w.out() == (0, 0), "saiu %s" % (w.out(),))

# 5) DETECTOR CEGO, corrida: o disco quebra durante o envio do aviso: ele sai 1 vez e a rodada seguinte (disco quebrado) não o repete
fresh()
for k in (1, 2):
    go(blind(), k)
w = blind(on_send=break_disk)
rc, _ = go(w, 3)
check("cego, corrida: o aviso sai 1 nudge + 1 notify e a rodada é rc 1", w.out() == (1, 1) and rc == 1, "%s rc=%s" % (w.out(), rc))
w = blind()
go(w, 4)
check("cego, corrida: a rodada seguinte (disco ainda quebrado) NÃO repete o aviso", w.out() == (0, 0), "saiu %s" % (w.out(),))
fix_disk()
fresh()

print("OK=%d FAIL=%d" % (OK[0], len(BAD)))
sys.exit(1 if BAD else 0)
