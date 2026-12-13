#!/usr/bin/env python3
"""
pending-restart-age-alarm.py — bead do WA mergeada que espera restart há mais de 2 h (ga-ultd2lp.1.1 e .1.2; fatias 1 e 2 de 3 da ga-ultd2lp.1).

PROBLEMA (medido 12/12, ga-ultd2lp): 9 beads mergeadas esperavam restart de daemon (delivery:pending-restart) por até 42 h. Nenhum detector
media a IDADE desse rótulo: gate-recovery-watchdog, false-executing-watchdog, approved-state-reconciler e merged-bead-janitor só SUPRIMEM
bead que o carrega. A causa medida: nenhuma automação reinicia daemon fora de restart_policy.yaml, então a fila volta a encher em silêncio.

SÓ DETECTA: nenhuma bead é alterada (nem comentário: mexeria em updated_at, que o story-delivery usa como âncora). Por rodada: lê
`bd list --label delivery:pending-restart --limit 0` no store do WA. Idade = agora − o momento em que o rótulo foi posto (evento "Added label"
da tabela events; se faltar, o comentário de hold do gate). Se nem um nem outro der para ler (ou o horário está no futuro), a idade é DESCONHECIDA: a bead alarma assim
mesmo, dizendo isso, num lugar PRÓPRIO do estado ("unknown"), separado das faixas: nunca vira "idade zero" e nunca gasta a faixa >2 h, então quando
a idade passar a ser legível e passar de 2 h o alarme conhecido sai. Passou de 2 h: UM nudge ao Mayor + UM notify, agregados, 1 vez por bead por FAIXA
(>2 h, >6 h, >24 h, >72 h), citando bead, idade e QUAL daemon segura (fatia 2, ga-ultd2lp.1.2: o motivo que o reconciler do story-delivery.log registrou
é a PROVA; a lista do comentário de hold é só o que o gate suspeitava no merge, e nunca é chamada de "segura"); idade desconhecida repete a cada 24 h
enquanto durar. (A medida diária "no ar em <= 2 h": fatia 3, ga-ultd2lp.1.3.)

TRÊS ESTADOS em toda leitura: tem / não tem / não consegui ler. `bd list` ilegível NÃO é "nenhuma presa": rc 1, nada enviado, estado intacto, e na
3ª rodada seguinte cega o Mayor é avisado (um detector cego em silêncio é o defeito que este script existe para fechar).

PRA_ENABLED=0 → no-op. PRA_DRY_RUN=1 → loga o que alarmaria, não envia nem grava o estado do alarme. Instância única (flock). Estado:
.gc/state/pending-restart-age-alarm.json (ilegível → posto de lado, nada enviado naquela rodada).
"""
import calendar
import fcntl
import json
import os
import re
import subprocess
import sys
import time

CITY = os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
STORE = os.environ.get("PRA_STORE", "/Users/athos/gt/whatsapp_automation")
BD_BIN = os.environ.get("PRA_BD", "bd")
GC_BIN = os.environ.get("PRA_GC", "gc")
NOTIFY_BIN = os.environ.get("PRA_NOTIFY", "notify")
MAYOR = os.environ.get("PRA_MAYOR", "mayor/")
STATE_PATH = os.environ.get("PRA_STATE", os.path.join(CITY, ".gc", "state", "pending-restart-age-alarm.json"))
LOCK_PATH = os.environ.get("PRA_LOCK", os.path.join(CITY, ".gc", "pending-restart-age-alarm.lock"))
DELIVERY_LOG = os.environ.get("PRA_DELIVERY_LOG", os.path.join(CITY, ".gc", "logs", "story-delivery.log"))

ENABLED = os.environ.get("PRA_ENABLED", "1") == "1"
DRY_RUN = os.environ.get("PRA_DRY_RUN", "0") != "0"                # só "0" envia: "true", "yes", vazio ou erro de digitação ficam no lado inerte (dry-run)
LIMIT_SEC = int(os.environ.get("PRA_LIMIT_SEC", "7200"))            # a meta: no ar em até 2 h
BANDS = (LIMIT_SEC, 3 * LIMIT_SEC, 12 * LIMIT_SEC, 36 * LIMIT_SEC)  # >2 h, >6 h, >24 h, >72 h: 1 alarme por bead por faixa
UNKNOWN_REPEAT = int(os.environ.get("PRA_UNKNOWN_REPEAT", str(12 * LIMIT_SEC)))  # idade desconhecida: re-alarma a cada 24 h (sem isto, um único aviso e nunca mais)
SKEW_SEC = int(os.environ.get("PRA_SKEW_SEC", "300"))               # âncora no futuro além desta folga de relógio = lixo (idade DESCONHECIDA), não "idade zero"
BLIND_AFTER = int(os.environ.get("PRA_BLIND_AFTER", "3"))           # rodadas seguidas sem ler o store -> avisa o Mayor
MAX_DETAIL = int(os.environ.get("PRA_MAX_DETAIL", "12"))            # beads por rodada com comentários lidos (1 chamada de bd cada)
MAX_LINES = int(os.environ.get("PRA_MAX_LINES", "10"))              # linhas de bead no nudge
BD_TIMEOUT = int(os.environ.get("PRA_BD_TIMEOUT", "45"))
CALL_TIMEOUT = int(os.environ.get("PRA_CALL_TIMEOUT", "40"))
LOG_TAIL_BYTES = 4 * 1024 * 1024
LABEL = "delivery:pending-restart"
_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

_run = None  # seam de teste: (argv, timeout) -> (rc, stdout) | None


def _log(msg):
    print("[pending-restart-alarm] %s" % msg, flush=True)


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
    """JSON → valor, ou None (vazio, lixo). Tolera a linha-resumo que o bd às vezes imprime depois do array."""
    if not isinstance(raw, str) or not raw.strip():
        return None
    try:
        return json.loads(raw)
    except ValueError as e:
        pos = getattr(e, "pos", 0)
        if "Extra data" in str(e) and pos:
            try:
                return json.loads(raw[:pos])
            except ValueError:
                return None
        return None


# ── tempo ───────────────────────────────────────────────────────────────────────
def parse_iso(s):
    """ISO-8601 (Z ou ±HH:MM) → epoch; vazio, lixo, data impossível ou a sentinela zero do Go → None. Nunca 0."""
    if not isinstance(s, str):
        return None
    m = re.match(r"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})?$", s.strip())
    if not m:
        return None
    y, mo, d, hh, mi, ss = (int(x) for x in m.groups()[:6])
    if y < 2000 or not (1 <= mo <= 12 and 1 <= d <= 31 and hh < 24 and mi < 60 and ss < 61):
        return None
    try:
        t = calendar.timegm((y, mo, d, hh, mi, ss, 0, 0, 0))
    except (ValueError, OverflowError):
        return None
    chk = time.gmtime(t)
    if (chk.tm_year, chk.tm_mon, chk.tm_mday) != (y, mo, d):
        return None  # "2026-02-31" normalizaria para março: data impossível, não um instante
    tz = m.group(7)
    if tz and tz != "Z":
        sign = 1 if tz[0] == "+" else -1
        t -= sign * (int(tz[1:3]) * 3600 + int(tz[4:6]) * 60)
    return t


# ── idade e faixas: funções puras ───────────────────────────────────────────────
def pick_anchor(label_added, hold_comment):
    """Momento em que a bead ficou presa: o evento do rótulo; sem ele, o comentário de hold do gate; nenhum legível → None (desconhecida)."""
    return parse_iso(label_added) or parse_iso(hold_comment)


def band_of(age):
    """-1 enquanto não passou de LIMIT_SEC (ESTRITAMENTE maior); senão o índice da maior faixa já cruzada."""
    if age is None or age <= BANDS[0]:
        return -1
    return sum(1 for b in BANDS if age > b) - 1


def plan_alarms(held, state, now):
    """held: [{id, anchor|None}] → itens a alarmar, o mais velho primeiro (idade desconhecida por último). 1 alarme por bead por faixa;
    idade desconhecida tem o seu próprio registro (state["unknown"]: bead → quando avisei) e band -1, abaixo da faixa 0."""
    done = state.get("alarmed", {})
    unk_done = state.get("unknown", {})
    items = []
    for h in held:
        anchor = h.get("anchor")
        # âncora ausente ou no futuro (além da folga de relógio) = idade DESCONHECIDA; nunca "idade zero", que não alarmaria nada
        if anchor is None or anchor > now + SKEW_SEC:
            last = unk_done.get(h["id"])
            if last is None or not (0 <= now - last < UNKNOWN_REPEAT):  # data do último aviso no futuro (relógio torto) não cala o alarme
                items.append({"id": h["id"], "age": None, "band": -1, "unknown": True})
            continue
        age = max(0.0, now - anchor)  # dentro da folga: relógio levemente adiantado, a bead é recém-chegada
        band = band_of(age)
        if band < 0 or band <= done.get(h["id"], -1):
            continue
        items.append({"id": h["id"], "age": age, "band": band, "unknown": False})
    items.sort(key=lambda i: (i["unknown"], -(i["age"] or 0), i["id"]))
    return items


def reconcile_state(state, held_ids, sent, store_ok, now):
    """Estado novo (não muta o de entrada). Quem saiu do pending-restart só some do estado se o store respondeu INTEIRO (store_ok)."""
    def keep(k):
        return (k in held_ids) or not store_ok
    new = dict((k, v) for k, v in state.get("alarmed", {}).items() if keep(k))
    unk = dict((k, v) for k, v in state.get("unknown", {}).items() if keep(k))
    for i in sent:
        if i["unknown"]:
            unk[i["id"]] = int(now)  # idade desconhecida não toca a faixa: a faixa >2 h segue livre para quando a idade for legível
        else:
            new[i["id"]] = max(new.get(i["id"], -1), i["band"])
    out = dict(state)
    out["alarmed"], out["unknown"] = new, unk
    return out


# ── quem segura ──────────────────────────────────────────────────────────────────
_HOLD_HEAD = re.compile(r"^Quality gate PASSED and branch \S+ merged to [^/\s]+/\S+ \(sha=[0-9a-f]{40}\)"
                        r"(?: \(pre_merge_main=[0-9a-f]{40}\))? — but NOT closing \(ga-l7n3v\): daemon verification [A-Z_]+(?: |$)")


def kv_of_comments(comments):
    """KEY=VALUE (coluna 0) do ÚLTIMO comentário de hold do gate. Sem comentário de hold, ou JSON que não é lista → None ("não li")."""
    if not isinstance(comments, list):
        return None
    hold = None
    for c in comments:
        t = c.get("text") if isinstance(c, dict) else None
        if isinstance(t, str) and _HOLD_HEAD.match(t.split("\n")[0]):
            hold = t
    if hold is None:
        return None
    kv = {}
    for line in hold.split("\n"):
        m = re.match(r"^([A-Z_]+)=(.*)$", line)
        if m:
            kv[m.group(1)] = m.group(2).strip()
    return kv


def holders_from_kv(kv):
    """Daemons que provavelmente seguram a bead: o confirmado por símbolo, depois os GUARDED; sem eles, os AFFECTED que rodam. None → não li."""
    if kv is None:
        return None
    first = kv.get("GUARDED_SYMBOL_CONFIRMED", "").split() + kv.get("GUARDED", "").split()
    if first:
        seen, out = set(), []
        for x in first:
            if x not in seen:
                seen.add(x)
                out.append(x)
        return out
    skip = set(kv.get("AFFECTED_NOT_RUNNING", "").split())
    return [x for x in kv.get("AFFECTED", "").split() if x not in skip]


def reconciler_why(log_text, bead_id):
    """Último motivo que o story-delivery registrou para esta bead ("com.x: process started ... still running pre-merge code"), ou None."""
    if not isinstance(log_text, str) or not log_text:
        return None
    needle = "Task reconciler: %s has " % bead_id
    marker = "not proven restarted after the merge (ga-kqdrpdz): "
    for line in reversed(log_text.split("\n")):
        if needle in line and marker in line:
            why = line.split(marker, 1)[1].split(" — NOT closing")[0].strip()
            if why.startswith("hold|"):
                why = why[5:]
            return why or None
    return None


def stale_from_why(why):
    """Do motivo do reconciler → (provados, sem_prova): daemons PROVADOS com código velho ("still running pre-merge code") e os que ele
    não conseguiu provar nem desmentir. Motivo que não nomeia daemon ("hold #1 is 'JOB_NOT_INSTALLED'") → ([], [])."""
    proved, other = [], []
    for piece in (why or "").split("; "):
        m = re.match(r"^(?:hold\|)?([A-Za-z0-9][\w.-]*): ", piece.strip())
        if m:
            (proved if "still running pre-merge code" in piece else other).append(m.group(1))
    return proved, other


def _read_log_tail():
    # vazio → "" (log existe sem texto: sem motivo do reconciler); falhou/ausente/ilegível → None (o alarme diz que não leu o log)
    try:
        with open(DELIVERY_LOG, "rb") as f:
            f.seek(0, os.SEEK_END)
            n = f.tell()
            f.seek(max(0, n - LOG_TAIL_BYTES))
            return f.read().decode("utf-8", "replace")
    except OSError:
        return None


# ── leituras do store ────────────────────────────────────────────────────────────
def _ids_sql(ids):
    ok = sorted(set(i for i in ids if isinstance(i, str) and _ID_RE.match(i)))
    return ",".join("'%s'" % i for i in ok), ok


def _sql(q):
    """linhas (lista de dict), ou None quando falhou/ilegível — [] é "consultei e não há nada"."""
    # vazio → [] ("consultei e não há nada"); falhou/ilegível → None (o chamador nunca lê isto como "nada")
    r = _sh([BD_BIN, "-C", STORE, "sql", "--json", q], BD_TIMEOUT)
    d = _loads(r[1]) if r and r[0] == 0 else None
    return [x for x in d if isinstance(x, dict)] if isinstance(d, list) else None


def _read_held():
    """([id], n_sem_id_legível) das beads com delivery:pending-restart; falhou/ilegível → None (NÃO é 'nenhuma presa')."""
    # vazio → ([], 0) (nenhuma presa, e o estado do alarme é limpo); falhou/ilegível → None (rodada cega: rc 1, estado intacto, nada enviado)
    r = _sh([BD_BIN, "-C", STORE, "list", "--label", LABEL, "--limit", "0", "--json"], BD_TIMEOUT)
    d = _loads(r[1]) if r and r[0] == 0 else None
    if not isinstance(d, list):
        return None
    out, bad = [], 0
    for b in d:
        i = b.get("id") if isinstance(b, dict) else None
        if isinstance(i, str) and _ID_RE.match(i):
            out.append(i)
        else:
            bad += 1
    if bad:
        _log("WARN: %d registro(s) de bead sem id legível ignorado(s)" % bad)
    return out, bad


def _anchors(ids):
    """{bead: epoch|None}. Consulta falhou → tudo None (idade desconhecida; nunca zero)."""
    lst, ok = _ids_sql(ids)
    out = dict((i, None) for i in ok)
    if not ok:
        return out
    # vazio → sem evento (cai no comentário de hold); falhou/ilegível → None (idem, e se os dois falham a idade é DESCONHECIDA, nunca zero)
    ev = _sql("SELECT issue_id, MAX(created_at) AS at FROM events WHERE comment = 'Added label: %s' AND issue_id IN (%s) GROUP BY issue_id" % (LABEL, lst))
    hd = _sql("SELECT issue_id, MAX(created_at) AS at FROM comments WHERE text LIKE 'Quality gate PASSED and branch %%NOT closing (ga-l7n3v)%%' "
              "AND issue_id IN (%s) GROUP BY issue_id" % lst)
    ev_at = dict((r.get("issue_id"), r.get("at")) for r in ev or [])
    hd_at = dict((r.get("issue_id"), r.get("at")) for r in hd or [])
    if ev is None or hd is None:  # um canal só ilegível também tira a rede de segurança do outro: bead sem linha no canal bom fica DESCONHECIDA
        _log("WARN: %s ilegível — bead sem âncora no outro canal fica com idade DESCONHECIDA (%d bead(s) consultada(s))"
             % ("events e comments" if ev is None and hd is None else ("events" if ev is None else "comments"), len(ok)))
    for i in ok:
        out[i] = pick_anchor(ev_at.get(i), hd_at.get(i))
    return out


def _holders(bead_id):
    """(lista de daemons | None, nota). Falhou/ilegível → (None, 'não consegui ler os comentários'); sem hold → (None, 'sem comentário de hold do gate')."""
    # vazio/sem hold → (None, "sem comentário de hold do gate"); falhou/ilegível/não é lista → (None, "não consegui ler os comentários"): o texto só não nomeia daemon
    r = _sh([BD_BIN, "-C", STORE, "comments", bead_id, "--json"], BD_TIMEOUT)
    d = _loads(r[1]) if r and r[0] == 0 else None
    if not isinstance(d, list):
        return None, "não consegui ler os comentários"
    kv = kv_of_comments(d)
    if kv is None:
        return None, "sem comentário de hold do gate"
    h = holders_from_kv(kv)
    return (h, "") if h else (None, "o hold não nomeia daemon")


# ── texto e envio ────────────────────────────────────────────────────────────────
def _h(sec):
    return "%.1f h" % (sec / 3600.0)


def _names(xs, n=4):
    return ", ".join(xs[:n]) + (" +%d" % (len(xs) - n) if len(xs) > n else "")


def who_holds(holders, note, why):
    """Texto de QUEM segura. A prova é o motivo do reconciler (leu o processo vivo na última varredura que citou a bead); a lista do comentário de hold é só o que o gate
    SUSPEITAVA no merge — vários já reiniciaram desde então —, então ela nunca é chamada de "segura"."""
    proved, other = stale_from_why(why)
    if proved:
        return "segura (provado pelo reconciler): %s%s" % (_names(proved), "; sem prova: " + _names(other) if other else "")
    if other:
        return "reconciler não provou o restart de: %s" % _names(other)
    if why:
        return "reconciler: %s" % (why if len(why) <= 220 else why[:217] + "...")
    if holders:
        return "o reconciler não registrou motivo; nomeados no hold do merge (podem já ter reiniciado): %s" % _names(holders, 3)
    return "daemon: %s" % note


def _line(i, holders, note, why):
    if i["unknown"]:
        head = "- %s — idade DESCONHECIDA (não consegui ler quando ficou presa; pode ou não passar de %s)" % (i["id"], _h(LIMIT_SEC))
    else:
        head = "- %s — %s [faixa >%s]" % (i["id"], _h(i["age"]), _h(BANDS[i["band"]]))
    return "%s — %s" % (head, who_holds(holders, note, why))


def format_alarm(items, details, log_note):
    nk = sum(1 for i in items if not i["unknown"])
    head = []
    if nk:
        head.append("%d bead(s) do WA mergeada(s) esperam restart de daemon há mais de %s (meta: no ar em até %s)" % (nk, _h(LIMIT_SEC), _h(LIMIT_SEC)))
    if len(items) > nk:
        head.append("%d bead(s) com idade DESCONHECIDA (não sei se passou de %s)" % (len(items) - nk, _h(LIMIT_SEC)))
    out = ["[pending-restart-age-alarm] %s. SÓ DETECÇÃO, nada foi alterado." % "; ".join(head)]
    for i in items[:MAX_LINES]:
        holders, note, why = details.get(i["id"], (None, "detalhe não lido nesta rodada", None))
        out.append(_line(i, holders, note, why))
    if len(items) > MAX_LINES:
        out.append("  +%d" % (len(items) - MAX_LINES))
    if log_note:
        out.append("(%s)" % log_note)
    out.append("Lista: bd -C %s list --label %s --limit 0. Quem decide o restart é o Mayor: daemon que ENVIA a cliente pede restart guardado (ga-ultd2lp)." % (STORE, LABEL))
    return "\n".join(out)


def _short(items):
    """Texto curto do notify: as conhecidas (há >2 h) e as de idade desconhecida em frases separadas."""
    kn = [i["id"] for i in items if not i["unknown"]]
    un = [i["id"] for i in items if i["unknown"]]

    def ids(l):
        return ", ".join(l[:5]) + (" ..." if len(l) > 5 else "")
    parts = []
    if kn:
        parts.append("%d bead(s) do WA esperam restart há >%s: %s" % (len(kn), _h(LIMIT_SEC), ids(kn)))
    if un:
        parts.append("%d com idade DESCONHECIDA: %s" % (len(un), ids(un)))
    return "; ".join(parts)


def _nudge(msg):
    """True só quando o gc declara o outcome entregue/enfileirado."""
    # vazio/ilegível/outcome desconhecido → False (não entregue: a bead não é marcada); falhou → False
    r = _sh([GC_BIN, "session", "nudge", MAYOR, msg, "--delivery", "wait-idle", "--json"], CALL_TIMEOUT)
    if r is None or r[0] != 0:
        return False
    d = _loads(r[1])
    return isinstance(d, dict) and d.get("ok") is True and d.get("outcome") in ("delivered", "queued")


def _notify(title, msg, prio):
    r = _sh([NOTIFY_BIN, "-t", title, "-p", str(prio), msg], CALL_TIMEOUT)
    return r is not None and r[0] == 0


def _send(title, long_msg, short_msg, prio):
    n, k = _nudge(long_msg), _notify(title, short_msg, prio)
    _log("ENVIO nudge=%s notify=%s" % ("ok" if n else "FALHOU", "ok" if k else "FALHOU"))
    return n or k


# ── estado ───────────────────────────────────────────────────────────────────────
def _empty_state():
    return {"alarmed": {}, "unknown": {}, "blind": 0, "blind_notified": False}


def _load_state():
    # ausente → estado vazio (1ª rodada); ilegível ou de forma errada → None: sem ele não há como deduplicar, então NADA é enviado
    try:
        # vazio (arquivo ausente) → estado vazio, 1ª rodada; falhou/ilegível/forma errada → None (nada é enviado; arquivo posto de lado)
        with open(STATE_PATH) as f:
            d = json.load(f)
    except FileNotFoundError:
        return _empty_state()
    except (OSError, ValueError):
        return None

    def num(v):
        return isinstance(v, int) and not isinstance(v, bool) and v >= 0
    ok = (isinstance(d, dict) and isinstance(d.get("alarmed"), dict) and isinstance(d.get("unknown", {}), dict) and num(d.get("blind", 0))
          and isinstance(d.get("blind_notified", False), bool)
          and all(isinstance(k, str) and num(v) for m in (d["alarmed"], d.get("unknown", {})) for k, v in m.items()))
    if not ok:
        return None
    return {"alarmed": dict(d["alarmed"]), "unknown": dict(d.get("unknown", {})), "blind": d.get("blind", 0),
            "blind_notified": d.get("blind_notified", False)}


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


# ── a rodada: alarme ─────────────────────────────────────────────────────────────
def _alarm_part(now):
    """0 normal; 1 quando o store não pôde ser lido ou o estado não pôde ser gravado."""
    state = _load_state()
    if state is None and DRY_RUN:
        _log("STATE-ERROR: %s ilegível — o dry-run segue com estado vazio e não mexe no arquivo" % STATE_PATH)
        state = _empty_state()
    elif state is None:
        try:
            os.replace(STATE_PATH, STATE_PATH + ".corrupt")
        except OSError:
            _log("STATE-ERROR: %s ilegível e não consigo pô-lo de lado — nada é enviado, a cada rodada, até alguém olhar" % STATE_PATH)
            return 1
        _log("STATE-ERROR: %s ilegível — sem deduplicação nada é enviado agora; arquivo posto de lado, a próxima rodada recomeça limpa" % STATE_PATH)
        return 0
    res = _read_held()
    if res is None:
        state = dict(state, blind=state["blind"] + 1)
        _log("WARN: bd list --label %s falhou/ilegível em %s (rodada cega nº %d) — NÃO é 'nenhuma presa'" % (LABEL, STORE, state["blind"]))
        if state["blind"] >= BLIND_AFTER and not state["blind_notified"] and not DRY_RUN:
            msg = ("[pending-restart-age-alarm] DETECTOR CEGO: não consegui ler o store do WA (%s) em %d rodadas seguidas — beads presas em "
                   "delivery:pending-restart NÃO estão sendo medidas. Veja .gc/logs/pending-restart-age-alarm.out." % (STORE, state["blind"]))
            if _send("Detector de restart cego", msg, msg, 4):
                state["blind_notified"] = True
        if not DRY_RUN:
            _save_state(state)
        return 1
    held_ids, unreadable = res
    state = dict(state, blind=0, blind_notified=False)
    anchors = _anchors(held_ids)
    held = [{"id": i, "anchor": anchors.get(i)} for i in held_ids]
    items = plan_alarms(held, state, now)
    sent = []
    if items:
        log_text = _read_log_tail()
        log_note = None if log_text is not None else "o story-delivery.log não pôde ser lido: sem o motivo do reconciler"
        details = {}
        for i in items[:MAX_DETAIL]:
            hs, note = _holders(i["id"])
            details[i["id"]] = (hs, note, reconciler_why(log_text, i["id"]))
        for i in items:
            hs, note, why = details.get(i["id"], (None, "detalhe não lido nesta rodada", None))
            _log("ALERT %s idade=%s faixa=%d %s" % (i["id"], "desconhecida" if i["unknown"] else _h(i["age"]), i["band"], who_holds(hs, note, why)))
        long_msg = format_alarm(items, details, log_note)
        short = _short(items)
        if DRY_RUN:
            _log("DRY_RUN: não envia nem grava estado (%d bead(s) alarmariam)" % len(items))
        elif _send("Entrega WA parada", long_msg, short, 4 if any(i["band"] >= 2 for i in items) else 3):
            sent = items
        else:
            _log("WARN: nudge e notify falharam — as beads seguem 'não avisadas' e entram na próxima rodada")
    _log("held=%d alarmadas=%d desconhecidas=%d registros_sem_id=%d" % (len(held_ids), len(sent), sum(1 for i in items if i["unknown"]), unreadable))
    if DRY_RUN:
        return 0
    # registro sem id legível pode ser uma bead já alarmada: nesta rodada o store só respondeu em parte e ninguém é esquecido (store_ok=False)
    return 0 if _save_state(reconcile_state(state, set(held_ids), sent, unreadable == 0, now)) else 1


def run_cycle(now=None):
    now = time.time() if now is None else now
    return _alarm_part(now)


def main():
    # loga SEMPRE primeiro: o daemon-presence-watchdog lê o .out como batimento
    _log("start enabled=%s dry_run=%s limite=%ds store=%s" % (ENABLED, DRY_RUN, LIMIT_SEC, STORE))
    if not ENABLED:
        _log("kill-switch PRA_ENABLED=0 — no-op")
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
