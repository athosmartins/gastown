#!/usr/bin/env python3
"""mbp-down-alarm.py — o MBP saiu da rede com sessão nossa registrada nele? UM nudge ao Mayor por episódio (ga-srhemd7). Só detecta: não toca sessão nem bead.

Contents
  Regra · Três estados · Estado e env

REGRA  Arma com sessão registrada no mini: <estado>/<host>/running/ (o registro do gc-session-ssh) não vazio OU ilegível. Armado, sonda a porta 22 dos dois nomes do mbp-host.sh (Tailscale e .local): algum aceita = no ar;
  nenhum aceita e todos falharam por rede = fora. Sem resposta há MBP_DOWN_AFTER_S (600 s) = UM `gc session nudge mayor/` por episódio, com as sessões registradas, a última resposta que o job viu e as beads
  in_progress de dono wa-worker-remote-mbp-1..9; qualquer resposta do MBP fecha o episódio. Sem sessão registrada o MBP fora é normal: quieto, nem sonda. Como ligar e os limites: docs/runbooks/mbp-down-alarm.md.
TRÊS ESTADOS  Registro, bd ou lista de endereços ilegíveis nunca viram "sem sessão", "nenhuma bead" nem "no ar": o aviso diz "NÃO consegui ler", e a sonda cega por 600 s avisa UMA vez que não sabe. Estado do próprio job
  ilegível = nada é enviado e o arquivo vai para .corrupt; estado que não grava = nada é enviado (o nudge não se desfaz); nudge sem outcome delivered ou queued = o episódio segue "não avisado" e tenta de novo.
ESTADO E ENV  <cidade>/.gc/state/mbp-down-alarm.json (relido depois de gravar), instância única por flock. MBP_DOWN_ENABLED=0 desliga; MBP_DOWN_DRY_RUN (só "0" envia); MBP_DOWN_AFTER_S (60 a 86400); MBP_DOWN_HOST (mbp);
  MBP_DOWN_ADDRS (padrão: MBP_TS_HOST e MBP_LAN_HOST do mbp-host.sh); MBP_DOWN_STORES (lojas de bead, por vírgula); MBP_DOWN_MAYOR (mayor/); GC_EXEC_STATE_DIR; GC_CITY_PATH. rc 0 ok; 1 estado que não leu nem gravou, ou sem lock.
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
LOCK_PATH = os.path.join(CITY, ".gc", "mbp-down-alarm.lock")
ENABLED = os.environ.get("MBP_DOWN_ENABLED", "1") == "1"
DRY_RUN = os.environ.get("MBP_DOWN_DRY_RUN", "0") != "0"  # só "0" envia: "1", "true", vazio ou erro de digitação ficam no lado inerte (dry-run)
KEYS = ("last_ok", "down_since", "alerted", "blind_since", "blind_alerted")
_ADDR_RE = re.compile(r"(?:[A-Za-z0-9._-]+@)?([A-Za-z0-9][A-Za-z0-9._-]*)(?::([0-9]{1,5}))?")


def _int_env(name, default, lo, hi):
    # vazio (ausente ou vazia) → o padrão; falhou/ilegível (texto, fora de lo..hi) → o padrão também: um erro de digitação nunca cala nem dispara o aviso
    raw = os.environ.get(name, "")
    return int(raw) if raw.isascii() and raw.isdigit() and lo <= int(raw) <= hi else default


AFTER_S = _int_env("MBP_DOWN_AFTER_S", 600, 60, 86400)  # quanto tempo sem resposta, com sessão registrada, antes do aviso (10 min: recomendação da bead)
PROBE_TIMEOUT, BD_TIMEOUT, CALL_TIMEOUT = 3, 45, 40
GC_BIN, BD_BIN, MAYOR = os.environ.get("GC_BIN", "gc"), os.environ.get("BD_BIN", "bd"), os.environ.get("MBP_DOWN_MAYOR", "mayor/")
STORES = [s for s in os.environ.get("MBP_DOWN_STORES", "/Users/athos/gt/whatsapp_automation").split(",") if s]  # lojas de bead onde o pool wa-worker-remote-mbp guarda as beads
DEFAULT_TS, DEFAULT_LAN = "athos@athoss-macbook-pro", "athos@athoss-macbook-pro.local"  # os mesmos nomes do mbp-host.sh (que aceita MBP_TS_HOST e MBP_LAN_HOST)
ADDR_LIST = os.environ.get("MBP_DOWN_ADDRS") or "%s,%s" % (os.environ.get("MBP_TS_HOST") or DEFAULT_TS, os.environ.get("MBP_LAN_HOST") or DEFAULT_LAN)
ALIAS_RE = re.compile(r"wa-worker-remote-mbp-[1-9]")  # o alias que o mbp-node-dispatch.sh grava como dono da bead (MBP_NODE_ALIAS_RE do inflight-reclaim-guard.py)
_run = None  # seam de teste: (argv, prazo) -> (rc, saída, erro) | None
_dial = socket.create_connection  # seam de teste: (endereço, prazo) -> socket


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


def _sh(argv, timeout):
    """(rc, saída, erro), ou None quando o comando não rodou ou passou do prazo (o grupo de processos inteiro morre: subprocess.run esperaria o neto soltar o pipe). Não levanta por causa do comando."""
    if _run is not None:
        return _run(argv, timeout)
    try:
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, errors="replace", start_new_session=True)
    except OSError:
        return None
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:  # passou do prazo: o resultado já é None; falhar ao limpar só vai para o log
            os.killpg(p.pid, signal.SIGKILL)
            p.communicate(timeout=5)
        except (OSError, subprocess.TimeoutExpired) as e:
            _log("WARN: não consegui recolher o grupo de processos %d depois do prazo: %r" % (p.pid, e))
        return None
    return p.returncode, out, err


def _dial_one(addr, timeout, out):
    try:
        _dial(addr, timeout).close()
        out[addr] = ("up", "ok")
    except ConnectionRefusedError:
        out[addr] = ("down", "recusou")  # a máquina respondeu na rede; é o ssh que não escuta
    except socket.gaierror:
        out[addr] = ("down", "nome não resolve")
    except socket.timeout:
        out[addr] = ("down", "prazo")
    except OSError as e:
        out[addr] = ("down", errno.errorcode.get(e.errno, type(e).__name__))
    except Exception as e:  # defeito nosso, não da rede
        out[addr] = ("blind", type(e).__name__)


def probe():
    """(veredito, detalhe): 'up' (algum endereço aceitou a conexão TCP) | 'down' (nenhum aceitou e todos falharam por rede) | 'blind' (lista de endereços torta ou erro nosso)."""
    # vazio (nenhum endereço) e ilegível (endereço torto) → blind: config torta nunca vira "no ar" nem "fora"
    addrs = [parse_addr(a.strip()) for a in ADDR_LIST.split(",")]
    if None in addrs:
        return "blind", "lista de endereços ilegível (%r)" % ADDR_LIST
    res = {}
    threads = [threading.Thread(target=_dial_one, args=(a, PROBE_TIMEOUT, res), daemon=True) for a in addrs]
    for t in threads:
        t.start()
    end = time.monotonic() + PROBE_TIMEOUT + 0.5
    for t in threads:
        t.join(max(0.0, end - time.monotonic()))
    got = [(a, res.get(a, ("down", "prazo"))) for a in addrs]  # a thread que não voltou (getaddrinfo pendurado) é "sem resposta no prazo"
    states = [r[0] for _a, r in got]
    return "up" if "up" in states else "blind" if "blind" in states else "down", "; ".join("%s:%d %s" % (a[0], a[1], r[1]) for a, r in got)


def read_holders():
    """([(id, dono)], [notas]): as beads in_progress cujo dono é um alias do MBP, nas lojas de STORES. Só leitura. Loja que não li vira nota (o aviso diz), nunca "nenhuma bead"."""
    rows, notes = [], []
    for store in STORES:
        # vazio (lista []) → nenhuma bead nessa loja; falhou/ilegível (bd que não roda, prazo, rc ≠ 0, JSON torto, forma errada) → nota: a loja NÃO vira "nenhuma bead"
        r = _sh([BD_BIN, "-C", store, "list", "--status", "in_progress", "--json", "--limit", "0"], BD_TIMEOUT)
        if r is None or r[0] != 0:
            notes.append("loja %s: %s" % (store, "bd não rodou ou passou do prazo" if r is None else "rc %d (%s)" % (r[0], " ".join(r[2].split())[:80])))
            continue
        try:
            lst = json.loads(r[1])
        except ValueError:
            lst = None
        if not isinstance(lst, list) or not all(isinstance(b, dict) for b in lst):
            notes.append("loja %s: resposta do bd ilegível" % store)
            continue
        rows += [(b["id"], b["assignee"]) for b in lst if isinstance(b.get("id"), str) and isinstance(b.get("assignee"), str) and ALIAS_RE.fullmatch(b["assignee"])]
    return rows, notes


def nudge(msg):
    """True só quando o gc declara o outcome entregue ou enfileirado."""
    # vazio/ilegível/outcome desconhecido → False (não entregue: o episódio segue "não avisado"); falhou (rc ≠ 0, prazo, gc que não roda) → False
    r = _sh([GC_BIN, "session", "nudge", MAYOR, msg, "--delivery", "wait-idle", "--json"], CALL_TIMEOUT)
    if r is None or r[0] != 0:
        return False
    try:
        d = json.loads(r[1])
    except ValueError:
        return False
    return isinstance(d, dict) and d.get("ok") is True and d.get("outcome") in ("delivered", "queued")


def _clean(s):
    return "".join(c if c.isprintable() else "?" for c in str(s))  # nome de arquivo ou texto do bd nunca leva controle ou marca bidi ao terminal do Mayor


def _hm(t):
    return time.strftime("%H:%MZ", time.gmtime(t))


def _lst(items, n=8):
    return ", ".join(_clean(i) for i in items[:n]) + (" +%d" % (len(items) - n) if len(items) > n else "")


def format_alarm(kind, st, now, reg, detail, holders):
    """O texto do nudge, de UMA linha. kind: 'down' | 'blind'. reg = o que read_registry devolveu; holders = o que read_holders devolveu."""
    sess = ("%d sessão(ões) registrada(s) no mini: %s" % (len(reg[1]), _lst(reg[1]))) if reg[0] == "ok" else "NÃO consegui ler o registro de sessões (%s): não sei se há sessão nele" % _clean(reg[1])
    rows, notes = holders
    beads = "beads in_progress com dono alias do MBP: " + _lst(["%s (%s)" % r for r in rows]) if rows else "beads com dono alias do MBP: não sei" if notes else "nenhuma bead in_progress com dono alias do MBP"
    if notes:
        beads += "; NÃO consegui ler: " + _lst(notes)
    if kind == "blind":
        return ("[mbp-down-alarm] NÃO SEI se o MBP está no ar: a sonda não conseguiu decidir há %d min (%s). %s. Não é «tudo bem» nem «caiu»: é um vigia cego. Só detecto. Um aviso por episódio."
                % ((now - st["blind_since"]) // 60, _clean(detail), sess))
    last = "última resposta vista às %s" % _hm(st["last_ok"]) if st["last_ok"] is not None else "nenhuma resposta vista antes por este vigia"
    return ("[mbp-down-alarm] O MBP está sem resposta há pelo menos %d min (desde %s; %s). %s. Sonda TCP/22: %s. %s. O reclaim guard SEGURA essas beads enquanto o roster tiver a sessão e só avisa depois do teto de 6 h (padrão). "
            "Só detecto: não toquei em sessão nem bead; decida você. Um aviso por episódio." % ((now - st["down_since"]) // 60, _hm(st["down_since"]), last, sess, _clean(detail), beads))


def run_cycle(now=None):
    """0 normal; 1 quando o estado não pôde ser lido nem posto de lado, ou não gravou."""
    now = int(time.time()) if now is None else now
    st = load_state()
    if st is None:  # sem estado não há como deduplicar: nada é enviado nesta rodada
        try:
            os.replace(STATE_PATH, STATE_PATH + ".corrupt")
        except OSError as e:
            _log("STATE-ERROR: %s ilegível e não consigo pô-lo de lado (%r): nada é enviado, a cada rodada, até alguém olhar" % (STATE_PATH, e))
            return 1
        _log("STATE-ERROR: %s ilegível: posto de lado em .corrupt, nada enviado agora; a próxima rodada recomeça limpa" % STATE_PATH)
        return 0
    reg = read_registry()
    armed = reg[0] == "ilegivel" or bool(reg[1])
    verdict, detail = probe() if armed else (None, "")
    if armed:
        _log("armado: %s; sonda=%s (%s)" % ("%d sessão(ões) registrada(s)" % len(reg[1]) if reg[0] == "ok" else "registro ilegível: " + _clean(reg[1]), verdict, _clean(detail)))
    else:
        _log("quieto: nenhuma sessão registrada no MBP")
    new, action = step(st, verdict, now, armed)
    if action is None:
        return 0 if new == st or save_state(new) else 1
    if not save_state(new):  # sem estado gravável o mesmo aviso sairia a cada rodada, e o nudge não se desfaz: nada é enviado
        _log("STATE-ERROR: o estado não grava: nada é enviado nesta rodada (aviso '%s' pendente)" % action)
        return 1
    text = format_alarm(action, new, now, reg, detail, read_holders())
    if DRY_RUN:
        _log("DRY_RUN: avisaria (%s): %s" % (action, text))
        return 0
    if not nudge(text):
        _log("WARN: o nudge não foi entregue: o episódio segue 'não avisado' e entra na próxima rodada")
        return 0
    new["alerted" if action == "down" else "blind_alerted"] = now
    _log("ALERT enviado (%s): %s" % (action, text))
    return 0 if save_state(new) else 1


def main():
    _log("start enabled=%s dry_run=%s after=%ds host=%s" % (ENABLED, DRY_RUN, AFTER_S, HOST))  # loga SEMPRE primeiro: o .out ganha uma linha por rodada, o batimento que o daemon-presence-watchdog lerá quando o job for registrado lá
    if not ENABLED:
        _log("kill-switch MBP_DOWN_ENABLED=0: no-op")
        return 0
    try:
        os.makedirs(os.path.dirname(LOCK_PATH), exist_ok=True)
        lock = open(LOCK_PATH, "w")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        _log("outra instância segura o lock: saindo")
        return 0
    except OSError as e:
        _log("WARN: sem lock (%r): NÃO roda sem a trava de instância única" % e)
        return 1
    return run_cycle()


if __name__ == "__main__":
    sys.exit(main())
