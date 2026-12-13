#!/usr/bin/env python3
"""pending-restart-age-alarm.logunread.selftest.py — trava de teste da ga-c76afs9 (RARO do gate em ga-ultd2lp.1.2).

O defeito: com o story-delivery.log ILEGÍVEL (arquivo que sumiu, pasta no lugar dele, elo quebrado: tudo cai no mesmo `except OSError` de _read_log_tail), o
texto de cada bead dizia "o reconciler não registrou motivo; nomeados no hold do merge..." (afirma o que NÃO foi lido), e a linha ALERT do .out — o registro
durável — não trazia aviso nenhum do log: só o rodapé do nudge, que é efêmero.

Aqui o run_cycle de verdade roda num mundo falso (bd/gc/notify) com o log em 3 estados ilegíveis x 4 estados do hold, e a saída é lida pelos dois consumidores:
a linha da bead no nudge e a linha ALERT do stdout (= o .out). Cada célula ilegível tem de ver "log do reconciler ilegível" no ALERT e NUNCA "não registrou
motivo"; com hold que nomeia daemon (hd) a linha do nudge também tem de dizer "log do reconciler ilegível".
Controles que já passam hoje: log LIDO (vazio, sem linha da bead, com o motivo) nunca diz "ilegível", e o rodapé do nudge só existe com o log ilegível.
Uso: python3 -B -I pending-restart-age-alarm.logunread.selftest.py   (rc 0 = verde; PRA_UNDER_TEST=<cópia do script> roda o teste contra um mutante)
"""
import contextlib
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("PRA_UNDER_TEST", os.path.join(HERE, "pending-restart-age-alarm.py"))
_spec = importlib.util.spec_from_file_location("pra_logunread_under_test", SCRIPT)
W = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(W)

H, NOW = 3600, 1_790_000_000
TMP = tempfile.mkdtemp(prefix="pra-logunread-")
W.STATE_PATH = os.path.join(TMP, "state.json")
W.DAILY_PATH = os.path.join(TMP, "daily.jsonl")  # nunca o arquivo diário real da cidade
W.METRIC = False  # só a parte do alarme; a medida diária tem o selftest dela
W.BD_BIN, W.GC_BIN, W.NOTIFY_BIN, W.STORE, W.CITY = "bd", "gc", "notify", "/wa", "/c"
W.DRY_RUN = False

BAD = "não registrou motivo"          # o que um log que NÃO foi lido jamais pode afirmar
GOOD = "log do reconciler ilegível"   # o que a linha diz quando o log não foi lido
HOLD = ("Quality gate PASSED and branch fix/x merged to whatsapp_automation/main (sha=%s) (pre_merge_main=%s) — but NOT closing (ga-l7n3v): "
        "daemon verification NEEDS_GUARDED_RESTART — foo\n\nVERDICT=NEEDS_GUARDED_RESTART\nGUARDED_SYMBOL_CONFIRMED=com.whatsapp.clientes-dashboard\n"
        "GUARDED=com.a com.b\nAFFECTED=com.a\n" % ("a" * 40, "b" * 40))
NOHOLDER = HOLD.replace("GUARDED_SYMBOL_CONFIRMED=com.whatsapp.clientes-dashboard\n", "").replace("GUARDED=com.a com.b\n", "").replace("AFFECTED=com.a\n", "")
REC = ("Task reconciler: %s has delivery:pending-restart (daemon verification withheld closure, ga-l7n3v) and the daemons are not proven restarted "
       "after the merge (ga-kqdrpdz): %s — NOT closing; checking next candidate.\n")
OTHER = "[x] Task reconciler: wa-outra has delivery:pending-restart — this sweep already re-checked 6 held bead(s)\n"


class World:
    """bd/gc/notify falsos: 1 bead presa (wa-a) há 9 h; `comments` é a resposta de `bd comments` (o hold)."""

    def __init__(self, comments):
        self.comments = comments
        self.calls = []

    def __call__(self, argv, timeout):
        self.calls.append(argv)
        if argv[0] == W.BD_BIN and "list" in argv:
            return (0, json.dumps([{"id": "wa-a", "status": "open", "labels": ["delivery:pending-restart"]}]))
        if argv[0] == W.BD_BIN and "comments" in argv:
            return self.comments
        if argv[0] == W.BD_BIN and "sql" in argv:
            q = argv[-1]
            if "FROM events" in q and "MAX(created_at)" in q:
                return (0, json.dumps([{"issue_id": "wa-a", "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - 9 * H))}]))
            return (0, "[]")
        if argv[0] == W.GC_BIN and "nudge" in argv:
            return (0, json.dumps({"ok": True, "outcome": "delivered"}))
        if argv[0] == W.NOTIFY_BIN:
            return (0, "")
        return None


LOG = os.path.join(TMP, "story-delivery.log")


def put_log(kind):
    """Põe o log em `kind` e aponta W.DELIVERY_LOG para ele. Ilegíveis: aus (nem a pasta existe), dir (pasta no lugar), elo (elo quebrado). Lidos: vazio,
    outra (só linhas de outra bead), motivo (a bead tem motivo com daemon), semdaemon (motivo que não nomeia daemon)."""
    for p in (LOG, LOG + ".d"):
        if os.path.islink(p) or os.path.isfile(p):
            os.remove(p)
        elif os.path.isdir(p):
            shutil.rmtree(p)
    W.DELIVERY_LOG = LOG
    if kind == "aus":
        W.DELIVERY_LOG = os.path.join(TMP, "nao-existe", "story-delivery.log")
    elif kind == "dir":
        os.mkdir(LOG + ".d")
        W.DELIVERY_LOG = LOG + ".d"
    elif kind == "elo":
        os.symlink(os.path.join(TMP, "alvo-que-nao-existe"), LOG)
    elif kind == "vazio":
        open(LOG, "w").close()
    elif kind == "outra":
        with open(LOG, "w") as f:
            f.write(OTHER)
    elif kind == "motivo":
        with open(LOG, "w") as f:
            f.write(OTHER + REC % ("wa-a", "com.whatsapp.procob-api: process started 2026-12-12 — still running pre-merge code"))
    elif kind == "semdaemon":
        with open(LOG, "w") as f:
            f.write(REC % ("wa-a", "hold #1 is 'JOB_NOT_INSTALLED', not NEEDS_GUARDED_RESTART — só manual"))
    else:
        raise SystemExit("estado de log desconhecido: " + kind)


def run(kind, comments):
    """Um run_cycle com o log em `kind` → (linha da bead no nudge, nudge inteiro, linha ALERT do stdout); None onde a linha não existe."""
    if os.path.exists(W.STATE_PATH):
        os.remove(W.STATE_PATH)
    put_log(kind)
    w = World(comments)
    W._run = w
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        W.run_cycle(NOW)
    nudges = [c[4] for c in w.calls if c[0] == W.GC_BIN and "nudge" in c]
    nudge = nudges[0] if nudges else ""
    line = next((l for l in nudge.split("\n") if l.startswith("- wa-a ")), None)
    alert = next((l for l in buf.getvalue().split("\n") if " ALERT wa-a " in l), None)
    return line, nudge, alert


HOLDS = [("hd", (0, json.dumps([{"text": HOLD}]))),          # hold que nomeia daemon
         ("hn", (0, json.dumps([{"text": NOHOLDER}]))),      # hold que não nomeia daemon
         ("sh", (0, "[]")),                                  # sem comentário de hold
         ("ci", (1, ""))]                                    # bd comments falhou
BAD_IDS, TOTAL = [], 0


def cell(cid, problems):
    """Uma célula passa quando não sobra problema; o motivo vai numa linha só (o --expect do repro-lock lê as 12 últimas)."""
    global TOTAL
    TOTAL += 1
    if problems:
        BAD_IDS.append(cid)
        print("  FAIL %s: %s" % (cid, "; ".join(problems)[:150]))


# 1) log ILEGÍVEL x os 4 estados do hold: a linha ALERT do .out diz que não leu o log e nunca "não registrou motivo"; o nudge idem
for lk in ("aus", "dir", "elo"):
    for hk, comments in HOLDS:
        line, nudge, alert = run(lk, comments)
        why = []
        if alert is None:
            why.append("sem linha ALERT")
        else:
            if GOOD not in alert:
                why.append("ALERT sem '%s'" % GOOD)
            if BAD in alert:
                why.append("ALERT diz '%s'" % BAD)
        if line is None:
            why.append("sem a linha da bead no nudge")
        else:
            if BAD in line:
                why.append("nudge diz '%s'" % BAD)
            if hk == "hd" and GOOD not in line:
                why.append("nudge sem '%s'" % GOOD)
        if "story-delivery.log" not in nudge:
            why.append("nudge sem o rodapé do log")
        cell("%s.%s" % (lk, hk), why)

# 2) controles: log LIDO nunca diz "ilegível" e não tem rodapé (cada um mata o conserto que diz "ilegível" sempre ou lê "" como falha)
HD, SH = HOLDS[0][1], HOLDS[2][1]
for cid, lk, comments, want in (("vazio.hd", "vazio", HD, BAD),                       # log existe sem texto: lido, e o reconciler de fato não registrou
                                ("outra.hd", "outra", HD, BAD),                       # log lido sem linha desta bead
                                ("motivo.hd", "motivo", HD, "segura (provado pelo reconciler): com.whatsapp.procob-api"),
                                ("semdaemon.hd", "semdaemon", HD, "reconciler: hold #1 is 'JOB_NOT_INSTALLED'"),
                                ("vazio.sh", "vazio", SH, "daemon: sem comentário de hold do gate")):
    line, nudge, alert = run(lk, comments)
    why = []
    for nome, txt in (("nudge", line), ("ALERT", alert)):
        if txt is None:
            why.append("sem linha %s" % nome)
        elif want not in txt:
            why.append("%s sem '%s'" % (nome, want))
        elif "ilegível" in txt:
            why.append("%s diz 'ilegível' com o log lido" % nome)
    if "story-delivery.log" in nudge:
        why.append("rodapé do log com o log lido")
    cell(cid, why)

print("RESULTADO falhas=%d de %d: %s" % (len(BAD_IDS), TOTAL, ",".join(BAD_IDS)))
shutil.rmtree(TMP, ignore_errors=True)
sys.exit(1 if BAD_IDS else 0)
