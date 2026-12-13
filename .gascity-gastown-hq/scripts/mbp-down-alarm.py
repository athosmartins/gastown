#!/usr/bin/env python3
"""mbp-down-alarm.py — o MBP saiu da rede com sessão nossa registrada nele? UM nudge ao Mayor por episódio (ga-srhemd7). Só detecta.

Contents
  Regra · Três estados · Estado · Env
"""
import errno
import fcntl
import json
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time

CITY = os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
HOST = os.environ.get("MBP_DOWN_HOST", "mbp")  # o nome do host na config do gc-session-ssh: o registro de sessões mora em <estado>/<host>/running/
STATE_DIR = os.environ.get("GC_EXEC_STATE_DIR") or os.path.join(CITY, ".gc", "runtime", "session-ssh")  # a mesma regra do provider
STATE_PATH = os.path.join(CITY, ".gc", "state", "mbp-down-alarm.json")
KEYS = ("last_ok", "down_since", "alerted", "blind_since", "blind_alerted")
_ADDR_RE = re.compile(r"(?:[A-Za-z0-9._-]+@)?([A-Za-z0-9][A-Za-z0-9._-]*)(?::([0-9]{1,5}))?")


def _int_env(name, default, lo, hi):
    # vazio (ausente ou vazia) → o padrão; falhou/ilegível (texto, fora de lo..hi) → o padrão também: um erro de digitação nunca cala nem dispara o aviso
    raw = os.environ.get(name, "")
    return int(raw) if raw.isascii() and raw.isdigit() and lo <= int(raw) <= hi else default


AFTER_S = _int_env("MBP_DOWN_AFTER_S", 600, 60, 86400)  # quanto tempo sem resposta, com sessão registrada, antes do aviso (10 min: recomendação da bead)


def _log(msg):
    print("[mbp-down-alarm] %s" % msg, flush=True)


def parse_addr(s):
    """(host, porta) de `[usuário@]host[:porta]`; None se não for isso (o chamador fica cego: config torta nunca vira "no ar" nem "fora")."""
    m = _ADDR_RE.fullmatch(s) if isinstance(s, str) else None
    port = int(m.group(2)) if m and m.group(2) else 22
    return (m.group(1), port) if m and 1 <= port <= 65535 else None


def read_registry():
    """('ok', [nomes]) | ('ilegivel', motivo): as sessões que o provider registrou no MBP e não parou (<estado>/<host>/running/)."""
    # vazio (a pasta não existe: o provider nunca registrou sessão nesse host) → ok, []; falhou/ilegível (sem permissão, não é pasta, E/S) → ilegivel: o vigia NÃO diz "sem sessão"
    try:
        names = sorted(os.listdir(os.path.join(STATE_DIR, HOST, "running")))
    except FileNotFoundError:
        return "ok", []
    except OSError as e:
        return "ilegivel", "%s: %s" % (type(e).__name__, e.strerror or e)
    return "ok", names


def step(st, verdict, now, armed):
    """(novo_estado, ação). Pura, sem I/O. ação: 'down' (avisar a queda) | 'blind' (avisar que não sei) | None. Um aviso por episódio; quem envia marca `alerted`/`blind_alerted`."""
    s = dict(st)
    if not armed or verdict == "up":
        s.update(down_since=None, alerted=None, blind_since=None, blind_alerted=None)
        if armed:
            s["last_ok"] = now
        return s, None
    if verdict == "down":
        s.update(blind_since=None, blind_alerted=None)
        if s["down_since"] is None or s["down_since"] > now:  # 1ª leitura sem resposta do episódio; relógio que recuou recomeça a conta
            s["down_since"] = now
        return s, "down" if now - s["down_since"] >= AFTER_S and s["alerted"] is None else None
    # cego (e qualquer veredito que não conheço): não prova "no ar" nem "fora", então não abre nem fecha queda
    if s["blind_since"] is None or s["blind_since"] > now:
        s["blind_since"] = now
    return s, "blind" if now - s["blind_since"] >= AFTER_S and s["blind_alerted"] is None else None


def load_state():
    """O estado, ou None. ausente → estado novo (1ª rodada); falhou/ilegível (OSError, bytes que não decodificam, JSON torto ou aninhado demais, forma errada) → None: sem estado não há como deduplicar, então NADA é enviado."""
    try:
        with open(STATE_PATH, encoding="utf-8") as f:
            d = json.load(f)
    except FileNotFoundError:
        return dict.fromkeys(KEYS)
    except (OSError, ValueError, RecursionError):  # ValueError cobre JSONDecodeError e UnicodeDecodeError
        return None
    if not isinstance(d, dict) or not all(d.get(k) is None or (isinstance(d[k], int) and not isinstance(d[k], bool) and d[k] >= 0) for k in KEYS):
        return None
    return {k: d.get(k) for k in KEYS}


def save_state(st):
    """True só quando o arquivo relido é o que foi escrito (o rc de uma escrita já mentiu antes)."""
    tmp = STATE_PATH + ".tmp"
    try:
        os.makedirs(os.path.dirname(STATE_PATH), exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(st, f, sort_keys=True)
        os.replace(tmp, STATE_PATH)
    except OSError as e:
        _log("STATE-ERROR: não consegui gravar %s: %r" % (STATE_PATH, e))
        return False
    if load_state() != st:  # releitura ilegível (None) ou diferente do que foi escrito → não confere
        _log("STATE-ERROR: %s não confere na releitura" % STATE_PATH)
        return False
    return True
