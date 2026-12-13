#!/usr/bin/env python3
"""
mbp-offline-alarm.py — o MBP não responde e o engine ainda lista sessão da cidade nele: aviso ao Mayor em 10 min, não em 6 h (ga-h0kb7dg, resto da ga-sb2oyz0).

Contents
  Problema · Regra · Três estados · Só detecta

PROBLEMA  Tampa fechada, wifi trocando ou o MBP dormindo: o ssh do provider falha e o inflight-reclaim-guard SEGURA a bead do alias (wa-worker-remote-mbp-1..9), porque a sessão pode estar viva no notebook.
Segurar é certo, mas o único aviso é o `[MBP-HOLD]` dele, só depois de 6 h (RECLAIM_MBP_HOLD_ALERT_SECS): o trabalho do MBP fica parado em silêncio por horas.

REGRA  Por rodada (launchd, 331 s), de pé ao mesmo tempo: (1) o MBP não responde na porta 22 NO NOME QUE O PROVIDER USA (hosts.mbp.ssh do .gc/session-ssh.json, o Tailscale; o gc-session-ssh não tem rota .local nem proxy: se só o .local responde, o
provider não conecta e o guard segura a bead). O .local só entra no aviso, como contexto («o notebook está de pé, o caminho do provider não»), e só quando o do provider está mudo;
(2) o roster (`gc session list --json`, sem `closed`) ainda lista >= 1 sessão `-remote-mbp` (menos closed/archived/failed-create) E há trabalho em jogo: uma sessão que não está `asleep`, ou bead in_progress segurada por alias
do MBP (bd ilegível conta como em jogo). `asleep` sozinha, sem bead, não alarma: não há o que perder. Por >= MOA_MIN_SECS (600) SEGUIDOS (relógio no estado; lacuna > 1500 s entre rodadas decisivas recomeça): UM nudge ao
Mayor com as sessões e as beads, de novo em 1 h, 6 h e 24 h; o notify cobre o nudge que não entrega. O fim do episódio loga a duração e as beads daquela hora (item 2 da bead: cada rodada já loga sessões e beads).

TRÊS ESTADOS  Roster, sondas e bd têm tem / não tem / não consegui ler. Ilegível NUNCA vira «MBP de pé» nem «sem sessão»: a rodada é CEGA (nada sai, o episódio aberto fica como está) e a 3ª seguida avisa «DETECTOR CEGO». Exceção: sonda do provider respondendo = MBP de pé, isso decide sozinho (o episódio fecha, mesmo com o roster ilegível).
Estado que não grava (ou ilegível) = nada é enviado: o aviso não se desfaz, e sem estado gravável sairia a cada rodada (ga-v0r8pbl).

SÓ DETECTA  Não toca bead, sessão, worktree nem o MBP: lê, avisa e grava o próprio estado (.gc/state/mbp-offline-alarm.json). Mergeado ≠ vivo: o plist fica em scripts/, não carregado. Env: MOA_ENABLED (só "0" desliga),
MOA_DRY_RUN (só "0" envia), MOA_MIN_SECS (>= 60), MOA_PROBE_S; GC_SSH_CONFIG (o arquivo do provider, só leitura); MOA_PORT, MOA_GC, MOA_BD e MOA_NOTIFY existem para os testes. Detalhe: docs/runbooks/mbp-offline-alarm.md.
"""
import errno
import fcntl
import json
import os
import re
import socket
import subprocess
import sys
import threading
import time

def _int_env(name, default, lo):
    # vazio/ausente → o padrão; falhou/ilegível (texto, abaixo do mínimo) → o padrão TAMBÉM: erro de digitação nunca encurta o prazo
    try:
        v = int(os.environ.get(name, ""))
    except ValueError:
        return default
    return v if v >= lo else default

CITY = os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
GC_BIN = os.environ.get("MOA_GC", "gc")
BD_BIN = os.environ.get("MOA_BD", "bd")
NOTIFY_BIN = os.environ.get("MOA_NOTIFY", "notify")
MAYOR = "mayor/"
STORE = "/Users/athos/gt/whatsapp_automation"             # as beads que o Pilot manda ao MBP (alias wa-worker-remote-mbp-N) moram no store do WA
STATE_PATH = os.path.join(CITY, ".gc", "state", "mbp-offline-alarm.json")
LOCK_PATH = os.path.join(CITY, ".gc", "mbp-offline-alarm.lock")
ENABLED = os.environ.get("MOA_ENABLED", "1") != "0"      # só "0" desliga: erro de digitação nunca cala o detector
DRY_RUN = os.environ.get("MOA_DRY_RUN", "1") != "0"      # só "0" envia: erro de digitação fica no lado inerte
MIN_SECS = _int_env("MOA_MIN_SECS", 600, 60)
BANDS = tuple(MIN_SECS * m for m in (1, 6, 36, 144))     # 10 min, 1 h, 6 h, 24 h: UM aviso por faixa por episódio
GAP_SECS = 1500                                          # entre duas rodadas decisivas; maior que isto não prova que o MBP ficou mudo o tempo todo
BLIND_AFTER = 3                                          # rodadas cegas seguidas → avisa o Mayor
PROBE_S = _int_env("MOA_PROBE_S", 3, 1)
PORT = _int_env("MOA_PORT", 22, 1)
ROSTER_TIMEOUT = 150                                     # `gc session list` levou 47 s (ga-kx08xop) e de 58 s a mais de 90 s (ga-pdyayy2) com o mini sobrecarregado
CALL_TIMEOUT = 40                                        # nudge e notify
BD_TIMEOUT = 60
DEAD_STATES = frozenset({"closed", "archived", "failed-create"})   # o que PROVA que o engine já deu a sessão por perdida; o resto (asleep, quarantined...) o guard também SEGURA (mbp-wa-node.md, corte 3)
MBP_RE = re.compile(r"-remote-mbp(-|$)")                 # o `-remote-<host>-` do nome (gc-session-ssh): wa-worker-remote-mbp-1, gate-reviewer-remote-mbp-adhoc-…, remote-test-remote-mbp-1
MBP_ALIAS_RE = re.compile(r"^wa-worker-remote-mbp-[1-9]$")   # o MESMO do inflight-reclaim-guard (o selftest confere)
IDENT_KEYS = ("alias", "name", "session_name", "agent_name", "template")
DOWN_ERRNOS = (errno.EHOSTUNREACH, errno.ENETUNREACH, errno.EHOSTDOWN, errno.ETIMEDOUT)

_run = None  # seam de teste: (argv, timeout) -> (rc, stdout) | None

def _hosts(env=None):
    """[(rótulo, host)] dos dois nomes do mbp-host.sh (MBP_TS_HOST e MBP_LAN_HOST, user@host; vazio/ausente → o padrão dele)."""
    env = os.environ if env is None else env
    return [(label, (env.get(key) or dflt).split("@", 1)[-1])
            for label, key, dflt in (("tailscale", "MBP_TS_HOST", "athos@athoss-macbook-pro"), ("lan", "MBP_LAN_HOST", "athos@athoss-macbook-pro.local"))]

HOSTS = _hosts()

def _provider_host():
    """(host, 'config'|'fallback'): o alvo do ssh do PROVIDER, lido do mesmo arquivo que o gc-session-ssh lê ($GC_SSH_CONFIG ou <cidade>/.gc/session-ssh.json, hosts.mbp.ssh, user@ cai)."""
    path = os.environ.get("GC_SSH_CONFIG") or os.path.join(CITY, ".gc", "session-ssh.json")
    # vazio → o nome do Tailscale (sem host mbp, sem ssh ou ssh que não é texto), DITO no log a cada rodada; falhou/ilegível → o mesmo fallback, dito igual (arquivo ausente, lixo, forma errada): o runbook do MBP afirma que o ssh do provider é o Tailscale
    try:
        with open(path) as f:
            ssh = json.load(f)["hosts"]["mbp"]["ssh"]
    except (OSError, ValueError, KeyError, TypeError, RecursionError):
        ssh = None
    host = ssh.split("@", 1)[-1] if isinstance(ssh, str) else ""
    if host:
        return host, "config"
    _log("WARN: hosts.mbp.ssh ilegível ou ausente em %s — o alvo da sonda é o nome do Tailscale (%s), o que o runbook diz que o provider usa" % (path, HOSTS[0][1]))
    return HOSTS[0][1], "fallback"

def _log(msg):
    print("[mbp-offline] %s" % msg, flush=True)

def _sh(argv, timeout):
    """(rc, stdout), ou None quando o comando não rodou / estourou o tempo. Nunca levanta."""
    if _run is not None:
        return _run(argv, timeout)
    try:
        r = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout
    except Exception as e:
        _log("WARN: %s falhou: %r" % (" ".join(str(a) for a in argv[:4]), e))
        return None

def _loads(raw):
    """O objeto/lista JSON do texto (aviso antes dele e resumo depois são tolerados), ou None (vazio, lixo, cortado)."""
    if not isinstance(raw, str):
        return None
    lines = raw.splitlines()
    for i, ln in enumerate(lines):
        if ln.lstrip()[:1] in ("{", "["):
            try:
                return json.JSONDecoder().raw_decode("\n".join(lines[i:]).lstrip())[0]
            except (ValueError, RecursionError):
                continue
    return None

def _safe(x):
    """Nome de sessão/bead entra em log, estado e aviso: só caracteres de id."""
    return re.sub(r"[^\w.:@/-]", "?", str(x))[:80]

def _h(sec):
    return "%d min" % (sec // 60) if sec < 3600 else "%.1f h" % (sec / 3600.0)

# ── leituras ────────────────────────────────────────────────────────────────────
def _tcp_probe(host):
    """'up' (a porta PORT abriu) | 'down' (sem resposta: tempo esgotado, RST, nome que não resolve, sem rota, relógio de parede estourado) | 'unknown' (o que não prova nada do MBP: permissão local, bug)."""
    box = []

    def go():
        # conectou → up; sem resposta → down; falhou por política local (EPERM/EACCES não estão em DOWN_ERRNOS) ou por bug → unknown: nunca «de pé» nem «mudo» por palpite
        try:
            socket.create_connection((host, PORT), timeout=PROBE_S).close()
            box.append("up")
        except (socket.timeout, ConnectionRefusedError, socket.gaierror):
            box.append("down")
        except OSError as e:
            box.append("down" if e.errno in DOWN_ERRNOS else "unknown")
        except Exception:
            box.append("unknown")
    t = threading.Thread(target=go, daemon=True)
    t.start()
    t.join(PROBE_S * 2)       # o getaddrinfo (mDNS) não obedece o prazo do connect: sem resposta no relógio de parede = down, como o mbp-host.sh
    return box[0] if box else "down"

_probe = _tcp_probe  # seam de teste: host -> estado

def _reach():
    """[(rótulo, host, estado)]: o 1º é o alvo do PROVIDER e é o único que DECIDE (o provider não tem outra rota); o .local entra só como contexto do aviso, e só com o do provider mudo."""
    host, src = _provider_host()
    out = [("provider" if src == "config" else "provider-fallback", host, _probe(host))]
    if out[0][2] == "down":
        out.append(("lan", HOSTS[1][1], _probe(HOSTS[1][1])))
    return out

def _roster():
    # lista de linhas; falhou/ilegível/VAZIA → None (cidade viva nunca tem 0 sessões: «ninguém» seria um veredito inventado); nenhuma chave de identidade em texto em NENHUMA linha (formato que não conheço) → None também:
    # com os campos renomeados nenhuma sessão do MBP seria vista e o detector ficaria mudo
    r = _sh([GC_BIN, "session", "list", "--json"], ROSTER_TIMEOUT)
    d = _loads(r[1]) if r and r[0] == 0 else None
    s = d.get("sessions") if isinstance(d, dict) else d
    rows = [x for x in s if isinstance(x, dict)] if isinstance(s, list) else []
    return rows if any(isinstance(x.get(k), str) for x in rows for k in IDENT_KEYS) else None

def mbp_sessions(rows):
    """[(nome, estado)] ordenada: as sessões do MBP que o engine ainda lista. Estado ausente ou ilegível conta (o lado que avisa)."""
    out = set()
    for r in rows:
        if not isinstance(r, dict) or r.get("closed"):
            continue
        st = r.get("state")
        st = st.lower() if isinstance(st, str) else "?"
        if st in DEAD_STATES or not any(isinstance(r.get(k), str) and MBP_RE.search(r[k]) for k in IDENT_KEYS):
            continue
        out.add((_safe(r.get("alias") or r.get("name") or r.get("session_name") or r.get("id") or "?"), st))
    return sorted(out)

def _beads():
    # [(id, dono)] das in_progress do WA com dono = alias do MBP; [] = lido e nenhuma segurada; falhou/ilegível → None (o aviso diz que não leu, nunca «nenhuma»)
    r = _sh([BD_BIN, "-C", STORE, "list", "--status", "in_progress", "--limit", "0", "--json"], BD_TIMEOUT)
    d = _loads(r[1]) if r and r[0] == 0 else None
    if not isinstance(d, list):
        return None
    return sorted((_safe(b["id"]), b["assignee"]) for b in d
                  if isinstance(b, dict) and isinstance(b.get("id"), str) and isinstance(b.get("assignee"), str) and MBP_ALIAS_RE.match(b["assignee"]))

# ── decisão pura ─────────────────────────────────────────────────────────────────
def band_of(age):
    return max([i for i, b in enumerate(BANDS) if age >= b], default=-1)

def _fmt_beads(b):
    return b if isinstance(b, str) else "?" if b is None else ",".join(i for i, _ in b) or "-"

def format_alarm(age, band, probes, live, beads):
    """(texto do nudge, texto curto do notify)."""
    (label, host, _), lan = probes[0], next(((h, s) for l, h, s in probes[1:] if l == "lan"), None)
    hosts = "%s, o alvo do ssh do provider%s" % (host, "" if label == "provider" else " (NÃO li hosts.mbp.ssh do .gc/session-ssh.json: é o nome do Tailscale)")
    # a LAN é contexto, nunca veredito (o provider não tem rota .local)
    ctx = "" if lan is None else " LAN (%s): %s." % (lan[0], "RESPONDE: o notebook está de pé, só o caminho do provider (Tailscale) caiu" if lan[1] == "up" else "também sem resposta" if lan[1] == "down" else "não consegui saber")
    if beads is None:
        held = "NÃO consegui ler as beads in_progress do WA (o bd falhou): confira com `bd -C %s list --status in_progress`" % STORE
    else:
        held = ("beads in_progress seguradas por alias do MBP: " + ", ".join("%s (%s)" % b for b in beads)) if beads else "nenhuma bead in_progress segurada por alias do MBP"
    long_msg = ("MBP FORA DA REDE com sessão da cidade nele há %s (faixa %d): a porta 22 não responde em %s, e o engine ainda lista %d sessão(ões) do MBP: %s. %s.%s "
                "O inflight-reclaim-guard SEGURA essas beads (não as reclama no mini: a sessão pode estar viva no notebook) e só avisa depois de 6 h. Só detecta: nada foi alterado. "
                "Decida: esperar o notebook voltar, ou soltar a bead à mão com `mbp-node-dispatch.sh release <bead>` DEPOIS de conferir que a sessão não existe mais lá (docs/runbooks/mbp-wa-node.md, corte 3)."
                % (_h(age), band, hosts, len(live), ", ".join("%s (%s)" % s for s in live), held, ctx))
    short = "MBP fora da rede há %s com %d sessão(ões) listada(s) no engine; beads: %s" % (_h(age), len(live), _fmt_beads(beads))
    return long_msg, short

# ── estado ───────────────────────────────────────────────────────────────────────
def _empty_state():
    return {"since": None, "last": None, "band": -1, "blind": 0, "blind_notified": False}

def _load_state():
    # ausente → estado vazio (1ª rodada); ilegível, de forma errada ou com bytes que não decodificam → None: sem estado não há como deduplicar, então NADA é enviado
    try:
        with open(STATE_PATH) as f:
            d = json.load(f)
    except FileNotFoundError:
        return _empty_state()
    except (OSError, ValueError, RecursionError):
        return None

    def num(v, lo=0):
        return isinstance(v, int) and not isinstance(v, bool) and v >= lo
    ok = (isinstance(d, dict) and all(k in d for k in _empty_state()) and (d["since"] is None) == (d["last"] is None)
          and all(d[k] is None or num(d[k]) for k in ("since", "last")) and num(d["band"], -1) and d["band"] < len(BANDS)
          and num(d["blind"]) and isinstance(d["blind_notified"], bool))
    return {k: d[k] for k in _empty_state()} if ok else None

def _save_state(st):
    """True só quando o arquivo relido é o que foi escrito (o rc de uma escrita já mentiu antes)."""
    tmp = STATE_PATH + ".tmp"
    try:
        os.makedirs(os.path.dirname(STATE_PATH), exist_ok=True)
        with open(tmp, "w") as f:
            json.dump(st, f, sort_keys=True)
        os.replace(tmp, STATE_PATH)
    except OSError as e:
        _log("STATE-ERROR: não consegui gravar %s: %r" % (STATE_PATH, e))
        return False
    if _load_state() != st:
        _log("STATE-ERROR: %s não confere na releitura" % STATE_PATH)
        return False
    return True

# ── envio ────────────────────────────────────────────────────────────────────────
def _nudge(msg):
    """True só quando o gc declara o outcome entregue/enfileirado."""
    # vazio/ilegível/outcome desconhecido → False (não entregue); falhou (rc ≠ 0, não rodou) → False
    r = _sh([GC_BIN, "session", "nudge", MAYOR, msg, "--delivery", "wait-idle", "--json"], CALL_TIMEOUT)
    if r is None or r[0] != 0:
        return False
    d = _loads(r[1])
    return isinstance(d, dict) and d.get("ok") is True and d.get("outcome") in ("delivered", "queued")

def _notify(title, msg, prio):
    r = _sh([NOTIFY_BIN, "-t", title, "-p", str(prio), msg], CALL_TIMEOUT)
    return r is not None and r[0] == 0

def _send(title, long_msg, short_msg, prio):
    """O nudge ao Mayor é o canal; o notify só cobre o nudge que não entregou (aviso perdido é o defeito que este vigia existe para fechar)."""
    n = _nudge(long_msg)
    k = n or _notify(title, short_msg, prio)
    _log("ENVIO nudge=%s%s" % ("ok" if n else "FALHOU", "" if n else " notify=%s" % ("ok" if k else "FALHOU")))
    return k

# ── a rodada ─────────────────────────────────────────────────────────────────────
def _blind(st, why, tcp):
    st = dict(st, blind=st["blind"] + 1)
    _log("CEGA nº %d: %s (tcp=%s) — NÃO é «MBP de pé» nem «sem sessão»; o episódio aberto fica como está" % (st["blind"], why, tcp))
    if st["blind"] >= BLIND_AFTER and not st["blind_notified"] and not DRY_RUN:
        msg = ("[mbp-offline-alarm] DETECTOR CEGO: %d rodadas seguidas sem ler %s — uma queda do MBP com sessão da cidade nele NÃO estaria sendo avisada. Veja .gc/logs/mbp-offline-alarm.out." % (st["blind"], why))
        # falhou → o aviso NÃO sai nesta rodada: ele não se desfaz, e sem estado gravável sairia a cada rodada cega (ga-v0r8pbl); a próxima rodada cega tenta de novo
        if not _save_state(st):
            _log("STATE-ERROR: o estado não grava — nada é enviado: o aviso de detector cego fica para a próxima rodada")
            return 1
        if _send("Detector do MBP cego", msg, msg, 4):
            st = dict(st, blind_notified=True)
    return 0 if _save_state(st) else 1

def run_cycle(now=None):
    """0 normal; 1 quando o estado não pôde ser gravado (ou nem pôr de lado, se ilegível)."""
    now = int(time.time() if now is None else now)
    st = _load_state()
    if st is None and DRY_RUN:
        _log("STATE-ERROR: %s ilegível — o dry-run não mexe no arquivo e não roda a rodada (sem o relógio não há idade)" % STATE_PATH)
        return 0
    elif st is None:
        try:
            os.replace(STATE_PATH, STATE_PATH + ".corrupt")
        except OSError:
            _log("STATE-ERROR: %s ilegível e não consigo pô-lo de lado — nada é enviado, a cada rodada, até alguém olhar" % STATE_PATH)
            return 1
        _log("STATE-ERROR: %s ilegível — sem deduplicação nada é enviado agora; arquivo posto de lado, a próxima rodada recomeça limpa" % STATE_PATH)
        return 0
    rows, probes = _roster(), _reach()
    mbp, tcp = probes[0][2], ",".join("%s:%s" % (p[0], p[2]) for p in probes)     # só a sonda do provider decide
    # o MBP provadamente de pé fecha o episódio com ou sem roster (o roster só importa com ele mudo); ilegível com o MBP mudo ou sem saber = CEGA
    if mbp == "unknown" or (rows is None and mbp != "up"):
        return _blind(st, "o roster do engine" if rows is None else "a sonda da porta %d" % PORT, tcp)
    live = mbp_sessions(rows) if rows is not None else None      # None só com o MBP de pé: nunca «0 sessões»
    down = mbp == "down" and bool(live)
    was_open = st["since"] is not None
    held = _beads() if (down or was_open) else "n/a"       # só lê o bd com o MBP mudo e sessão listada, ou com episódio aberto: a rodada normal (MBP de pé) não custa um bd
    # em jogo: sessão que pode estar trabalhando (qualquer uma menos asleep) ou bead segurada; bd ilegível (None) conta (o lado que avisa). Só asleep e nenhuma bead: nada a perder, e alarmaria toda noite de tampa fechada
    cond = down and (held is None or bool(held) or any(s != "asleep" for _, s in live))
    _log("mbp=%s tcp=%s sessoes=%s [%s] beads=%s" % (mbp, tcp, "?" if live is None else len(live), ",".join("%s:%s" % s for s in live or ()), _fmt_beads(held)))
    band, age = -1, 0
    if cond:
        if not was_open or not 0 <= now - st["last"] <= GAP_SECS:   # sem continuidade provada (1ª vista, lacuna, relógio que voltou) o relógio recomeça: nunca uma idade inflada
            if was_open:
                _log("EPISODIO-LACUNA: a rodada anterior decisiva foi há %ds — o relógio do episódio recomeça" % (now - st["last"]))
            st = dict(st, since=now, band=-1)
        st = dict(st, last=now)
        age = now - st["since"]
        band = band_of(age)
    else:
        if was_open:
            _log("EPISODIO-FIM confirmado_por=%ds por=%s beads=%s" % (st["last"] - st["since"], "mbp-de-pe" if mbp == "up" else "sem-sessao" if not live else "nada-em-jogo", _fmt_beads(held)))
        st = dict(st, since=None, last=None, band=-1)
    st = dict(st, blind=0, blind_notified=False)
    if band > st["band"]:                                   # a faixa só SOBE no episódio (fora da condição ela é -1: nunca avisa)
        long_msg, short = format_alarm(age, band, probes, live, held)
        if DRY_RUN:
            _log("DRY_RUN: alarmaria na faixa %d (%s) — não envia nem grava a marca da faixa" % (band, _h(age)))
        elif not _save_state(st):
            # falhou → nada é enviado: nudge e notify não se desfazem, e sem estado gravável o mesmo aviso sairia a cada rodada (ga-v0r8pbl)
            _log("STATE-ERROR: o estado não grava — nada é enviado nesta rodada (o aviso da faixa %d fica para a próxima)" % band)
            return 1
        elif _send("MBP fora da rede", long_msg, short, 3):
            st = dict(st, band=band)
        else:
            _log("WARN: nudge e notify falharam — a faixa %d segue «não avisada» e entra na próxima rodada" % band)
    return 0 if _save_state(st) else 1

def main():
    # loga SEMPRE primeiro: o daemon-presence-watchdog lê o .out como batimento
    _log("start enabled=%s dry_run=%s min=%ds probe=%ds hosts=%s porta=%d" % (ENABLED, DRY_RUN, MIN_SECS, PROBE_S, ",".join(h for _, h in HOSTS), PORT))
    if not ENABLED:
        _log("kill-switch MOA_ENABLED=0 — no-op")
        return 0
    try:
        os.makedirs(os.path.dirname(LOCK_PATH), exist_ok=True)
        lock = open(LOCK_PATH, "w")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        _log("outra instância segura o lock — saindo")
        return 0
    except OSError as e:
        _log("WARN: sem lock (%r) — NÃO roda sem a trava de instância única" % e)
        return 1
    t0 = time.time()
    rc = run_cycle()
    _log("elapsed=%.1fs rc=%d" % (time.time() - t0, rc))
    return rc


if __name__ == "__main__":
    sys.exit(main())
