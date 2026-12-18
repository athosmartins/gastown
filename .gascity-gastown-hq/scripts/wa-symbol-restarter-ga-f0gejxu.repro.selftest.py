#!/usr/bin/env python3
"""wa-symbol-restarter-ga-f0gejxu.repro.selftest.py — reproduz os 2 RAROS que o gate deixou ao aprovar a ga-ultd2lp.2.1 (bead ga-f0gejxu).
TRAVADO pelo repro-lock; mais casos vão em wa-symbol-restarter.selftest.py, nunca aqui.

Os dois defeitos são de scripts/wa-symbol-restarter.py e têm o mesmo formato (erro lido como vazio):
  1. load_state() devolvia None num arquivo de estado ilegível SEM pô-lo de lado e a rodada cega (blind) gravava {"blind": 1} POR CIMA dele: os bytes originais
     (cooldown e quarentena de cada serviço) sumiam, e a rodada seguinte lia um estado em branco e podia reiniciar de novo quem estava em quarentena.
     Dois jeitos de «ilegível», com o mesmo conserto de fundo (nunca sobrescrever o que não se consegue ler nem pôr de lado):
       a. bytes que não são UTF-8 (a leitura DEU, o conteúdo é lixo) → o arquivo vai para .corrupt, como o JSON torto já ia;
       b. erro de leitura do SO (permissão, E/S) → o arquivo não é lido nem trocado: continua byte a byte o que era.
  2. blind() ignorava o retorno do 2º save_state() (o do «já avisei», depois do aviso entregue): se o disco enche entre os dois, o travamento nunca persiste e o aviso
     se repete a cada rodada cega SEM uma linha no log. Certo: WARN no log.

Caixa-branca (importa o script; o `sh` e o ranqueamento são falsos; WSR_UNDER_TEST=<cópia> roda um mutante). O erro de leitura é de verdade: `open` do módulo levanta
PermissionError só para o arquivo de estado; o disco que enche é o save_state() devolvendo False na 2ª chamada de dentro do blind.
Uso: python3 scripts/wa-symbol-restarter-ga-f0gejxu.repro.selftest.py   (rc 0 = verde)
"""
import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("WSR_UNDER_TEST", os.path.join(HERE, "wa-symbol-restarter.py"))
os.environ["TZ"] = "UTC"
spec = importlib.util.spec_from_file_location("wsr_repro_f0gejxu", SCRIPT)
W = importlib.util.module_from_spec(spec)
spec.loader.exec_module(W)

TMP = tempfile.mkdtemp(prefix="wsr-repro-ga-f0gejxu-")
W.STATE_DIR, W.STATE_FILE = os.path.join(TMP, "state"), os.path.join(TMP, "state", "s.json")
W.RECHECK_DIR, W.DRY_RUN, W.BLIND_AFTER = os.path.join(TMP, "recheck"), False, 3
os.makedirs(W.STATE_DIR)
W.clock = lambda: 1_797_595_200                                             # 2026-12-18 12:00 UTC: fora da janela, e nenhum cenário chega a agir
FAILS = []
NOTES = []


def check(name, cond, extra=""):
    if not cond:
        FAILS.append(name)
        print("  FAIL %s %s" % (name, extra))


def fake_sh(argv, timeout):
    if os.path.basename(argv[0]) == "notify":
        NOTES.append(argv[1:])
        return 0, ""                                                        # o aviso sai
    return None


W.sh = fake_sh
W.read_advisory = lambda: ("blind", "ranqueamento não rodou (rc 1)")        # toda rodada lê cego: a que interessa chega a blind() com o estado já lido


def cycle():
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = W.run_cycle()
    return rc, buf.getvalue()


def reset():
    for p in (W.STATE_FILE, W.STATE_FILE + ".corrupt", W.STATE_FILE + ".tmp"):
        if os.path.exists(p):
            os.remove(p)
    del NOTES[:]


# o estado que vale ouro: um serviço em quarentena de 6 h e outro com cooldown (é o que a rodada seguinte NÃO pode perder)
GOOD = {"labels": {"com.x.alfa": {"last_ok": 1_797_590_000, "last_try": 1_797_590_000, "fails": 2, "quarantine_until": 1_797_610_000},
                   "com.x.beta": {"last_ok": 1_797_594_000, "last_try": 1_797_594_000, "fails": 0}}}
GOOD_BYTES = json.dumps(GOOD).encode("utf-8")

# ── 1a. bytes que não são UTF-8: o arquivo vai para .corrupt, inteiro; nunca é sobrescrito sem deixar o original ──────────────────────
reset()
raw = b"\xff\xfe" + GOOD_BYTES
open(W.STATE_FILE, "wb").write(raw)
rc, out = cycle()
check("1a: estado não-UTF-8: rodada cega rc 1", rc == 1, out)
kept = W.STATE_FILE + ".corrupt"
check("1a: os bytes originais ficaram em .corrupt (hoje: sumiram, nenhum .corrupt)", os.path.exists(kept) and open(kept, "rb").read() == raw,
      "existe=%s" % os.path.exists(kept))

# ── 1b. erro de leitura do SO: o arquivo NÃO é sobrescrito (continua byte a byte o que era) ─────────────────────────────────────────
reset()
open(W.STATE_FILE, "wb").write(GOOD_BYTES)
real_open = open


def open_negado(path, *a, **k):
    mode = a[0] if a else k.get("mode", "r")
    if path == W.STATE_FILE and not any(c in mode for c in "wax+"):
        raise PermissionError(13, "Permission denied", path)
    return real_open(path, *a, **k)


W.open = open_negado
try:
    rc, out = cycle()
finally:
    del W.open
check("1b: estado sem leitura: rodada cega rc 1", rc == 1, out)
now_bytes = real_open(W.STATE_FILE, "rb").read() if os.path.exists(W.STATE_FILE) else None
check("1b: o arquivo de estado segue byte a byte o que era (hoje: virou {\"blind\": 1})", now_bytes == GOOD_BYTES, repr(now_bytes))

# ── 2. «já avisei» que não grava depois do aviso entregue: WARN no log (a rodada cega não pode calar isso) ──────────────────────────
reset()
open(W.STATE_FILE, "w").write(json.dumps(dict(GOOD, blind=W.BLIND_AFTER - 1)))      # a próxima rodada cega é a 3ª: alerta
real_save, saves = W.save_state, [0]


def save_que_falha_na_ultima(st):
    saves[0] += 1
    return real_save(st) if not NOTES else False                              # o gravo de ANTES do aviso funciona; o de DEPOIS (com o aviso já entregue) falha


W.save_state = save_que_falha_na_ultima
try:
    rc, out = cycle()
finally:
    W.save_state = real_save
check("2: o aviso saiu (1 notify prio 4)", len(NOTES) == 1 and NOTES[0][2:4] == ["-p", "4"], str(NOTES))
check("2: o «já avisei» não gravou e o log diz (hoje: nenhuma linha WARN)", "WARN: estado NÃO gravado" in out, out)

print("repro ga-f0gejxu: %s" % ("FALHAS: %d" % len(FAILS) if FAILS else "OK"))
sys.exit(1 if FAILS else 0)
