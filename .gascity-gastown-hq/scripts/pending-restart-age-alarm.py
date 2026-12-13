#!/usr/bin/env python3
"""
pending-restart-age-alarm.py — bead do WA mergeada que espera restart há mais de 2 h, e a medida diária "no ar em <= 2 h" (ga-ultd2lp.1.1, .1.2 e .1.3; fatias 1, 2 e 3 de 3 da ga-ultd2lp.1).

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
enquanto durar.

MEDIDA (fatia 3, ga-ultd2lp.1.3): por dia (hoje e ontem, hora local), das beads mergeadas no dia, quantas chegaram ao ar em <= 2 h (meta >= 95%).
Separa delivery:close-retry-exhausted (código no ar, só o fecho falha) de "não no ar". Uma linha por dia em .gc/state/pending-restart-delivery-daily.jsonl.
Leitura ilegível NÃO grava linha (nunca "0 merges"). A medida só LÊ o store: roda também em PRA_DRY_RUN.
Linha do store que a medida não lê (merge sem id ou horário, evento/rótulo/estado torto) nunca some em silêncio nem vira "no ar": vira DESCONHECIDA (fora da taxa) e o log diz quantas (ga-07tku8u). Arquivo diário que não decodifica em UTF-8 é ilegível como o que dá OSError.

TRÊS ESTADOS em toda leitura: tem / não tem / não consegui ler. `bd list` ilegível NÃO é "nenhuma presa": rc 1, nada enviado, estado intacto, e na
3ª rodada seguinte cega o Mayor é avisado (um detector cego em silêncio é o defeito que este script existe para fechar).

PRA_ENABLED=0 → no-op. PRA_DRY_RUN=1 → loga o que alarmaria, não envia nem grava o estado do alarme. PRA_METRIC=0 desliga a medida. Instância única (flock). Estado:
.gc/state/pending-restart-age-alarm.json (ilegível → posto de lado, nada enviado naquela rodada; que NÃO grava → nada é enviado: nudge e notify não
se desfazem, e sem estado gravável o mesmo alarme sairia a cada rodada. ga-v0r8pbl).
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
DAILY_PATH = os.environ.get("PRA_DAILY", os.path.join(CITY, ".gc", "state", "pending-restart-delivery-daily.jsonl"))
LOCK_PATH = os.environ.get("PRA_LOCK", os.path.join(CITY, ".gc", "pending-restart-age-alarm.lock"))
DELIVERY_LOG = os.environ.get("PRA_DELIVERY_LOG", os.path.join(CITY, ".gc", "logs", "story-delivery.log"))

ENABLED = os.environ.get("PRA_ENABLED", "1") == "1"
DRY_RUN = os.environ.get("PRA_DRY_RUN", "0") != "0"                # só "0" envia: "true", "yes", vazio ou erro de digitação ficam no lado inerte (dry-run)
METRIC = os.environ.get("PRA_METRIC", "1") == "1"
LIMIT_SEC = int(os.environ.get("PRA_LIMIT_SEC", "7200"))            # a meta: no ar em até 2 h
BANDS = (LIMIT_SEC, 3 * LIMIT_SEC, 12 * LIMIT_SEC, 36 * LIMIT_SEC)  # >2 h, >6 h, >24 h, >72 h: 1 alarme por bead por faixa
UNKNOWN_REPEAT = int(os.environ.get("PRA_UNKNOWN_REPEAT", str(12 * LIMIT_SEC)))  # idade desconhecida: re-alarma a cada 24 h (sem isto, um único aviso e nunca mais)
SKEW_SEC = int(os.environ.get("PRA_SKEW_SEC", "300"))               # âncora no futuro além desta folga de relógio = lixo (idade DESCONHECIDA), não "idade zero"
META_PCT = float(os.environ.get("PRA_META_PCT", "95"))
BLIND_AFTER = int(os.environ.get("PRA_BLIND_AFTER", "3"))           # rodadas seguidas sem ler o store -> avisa o Mayor
METRIC_STALE_SEC = int(os.environ.get("PRA_METRIC_STALE_SEC", "3600"))  # linha do dia sem leitura boa há mais que isto + leitura falhando = "MEDIDA CEGA" no log
MAX_DETAIL = int(os.environ.get("PRA_MAX_DETAIL", "12"))            # beads por rodada com comentários lidos (1 chamada de bd cada)
MAX_LINES = int(os.environ.get("PRA_MAX_LINES", "10"))              # linhas de bead no nudge
BD_TIMEOUT = int(os.environ.get("PRA_BD_TIMEOUT", "45"))
CALL_TIMEOUT = int(os.environ.get("PRA_CALL_TIMEOUT", "40"))
LOG_TAIL_BYTES = 4 * 1024 * 1024
LABEL = "delivery:pending-restart"
NOT_ON_AIR = ("delivery:partial", "delivery:pending-vm")
CLOSE_RETRY = "delivery:close-retry-exhausted"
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


def _iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def local_day_bounds(now):
    """(início, fim) do dia LOCAL que contém `now`, em ISO UTC — o fim é exclusivo."""
    lt = time.localtime(now)
    start = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, 0, 0, 0, 0, 0, -1))
    end = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday + 1, 0, 0, 0, 0, 0, -1))
    return _iso(start), _iso(end)


def _day_label(now):
    return time.strftime("%Y-%m-%d", time.localtime(now))


def _yesterday_ref(now):
    """Um instante (meio-dia) dentro do dia LOCAL anterior ao de `now`. `now - 86400` erra o dia quando ele tem 23 ou 25 h (troca de horário de verão)."""
    lt = time.localtime(now)
    return time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday - 1, 12, 0, 0, 0, 0, -1))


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


# ── a medida diária: funções puras ───────────────────────────────────────────────
def classify_merged(merged_at, events, cur, now):
    """Uma bead mergeada → on_time | late | not_on_air | open_within_2h | close_retry_exhausted | unknown.
    events: [(add|rm, epoch)] do rótulo pending-restart; cur: {status, closed_at, labels} ou None (estado atual ilegível).
    "No ar" exige PROVA de entrega: a bead FECHADA (o story-delivery só fecha depois de verificar o merge e, se houve hold de restart, de soltá-lo com prova).
    Não achar rótulo de entrega que eu conheço NÃO é prova: a consulta só olha 4 rótulos, e o rótulo de uma bead recém-mergeada demora minutos (até ~13 min) para aparecer.
    Um rm só prova a entrega se nada prendeu a bead de novo depois dele (rótulo ainda ligado ou add mais novo): senão vale o fecho, como em "presa e sem rm" (ga-07tku8u).
    Limite conhecido: outros estados de entrega (deploy-pending, failed...) só são vistos enquanto a bead não fecha; ver o runbook."""
    if cur is None:
        return "unknown"  # não li o estado atual: jamais "no ar"
    labels = cur["labels"]
    age = now - merged_at
    still_off_air = any(l in labels for l in (LABEL,) + NOT_ON_AIR)  # a própria bead diz que o código ainda NÃO está no ar
    if CLOSE_RETRY in labels and not still_off_air:  # o story-delivery só tenta fechar depois de soltar o pending-restart; se ele voltou, o código não está provado
        return CLOSE_RETRY.replace("delivery:", "").replace("-", "_")  # código no ar; só o fecho falha: conta à parte
    if any(l in labels for l in NOT_ON_AIR):
        return "not_on_air" if age > LIMIT_SEC else "open_within_2h"
    status = cur.get("status")
    if not isinstance(status, str) or not status:
        return "unknown"  # não li o status: nem "fechada" nem "não fechada"
    if status != "closed":
        # aberta/em andamento, rótulo ligado OU nenhum rótulo conhecido: sem prova de entrega. Em prazo (<= 2 h) fica fora da conta; depois disso, não no ar.
        # (um "rm" do rótulo sem a bead fechada também não prova: a bead pode ter ido para outro estado de entrega, como delivery:failed)
        return "not_on_air" if age > LIMIT_SEC else "open_within_2h"
    rms = [t for k, t in events if k == "rm" and t >= merged_at]
    # "ficou presa nesta entrega": o rótulo está ligado, ou há add dele a partir do merge (com folga de relógio: add no mesmo segundo do comentário do merge vem "antes"), ou um rm
    held = LABEL in labels or bool(rms) or any(k == "add" and t >= merged_at - SKEW_SEC for k, t in events)
    closed_at = parse_iso(cur.get("closed_at"))
    # rm de ANTES de um hold novo não prova a entrega final: rótulo ainda ligado (fechada à mão com o hold de pé; o story-delivery veta fechar bead presa) ou add mais novo que o rm; sem a prova vale o fecho
    if rms and LABEL not in labels and not any(k == "add" and t > max(rms) for k, t in events):
        delivered = max(rms)
    elif closed_at is None or closed_at < merged_at - SKEW_SEC:
        return "unknown"  # fechada sem data legível, ou fechada ANTES deste merge: não é prova desta entrega
    elif not held:
        # sem hold de restart nesta entrega: nada esperou restart de daemon, então o fecho não mede a chegada ao ar. Ele vem na varredura do reconciler, que roda horas depois
        # (medido em 12/12: 10 beads sem hold fechadas 2-3 h depois do merge); latência de fecho não é latência de entrega.
        return "on_time"
    else:
        delivered = closed_at
    return "on_time" if delivered - merged_at <= LIMIT_SEC else "late"


def day_metric(day, merged, events_by, cur_by, now):
    """merged: {bead: epoch do merge}. A taxa exclui o que ainda está em prazo, o fecho falho e o desconhecido; sem denominador = None."""
    c = dict((k, 0) for k in ("on_time", "late", "not_on_air", "open_within_2h", "close_retry_exhausted", "unknown"))
    for bid, m in merged.items():
        c[classify_merged(m, events_by.get(bid, []), cur_by.get(bid), now)] += 1
    den = c["on_time"] + c["late"] + c["not_on_air"]
    rate = round(100.0 * c["on_time"] / den, 1) if den else None  # só para mostrar: arredondada, ela NÃO decide a meta
    out = {"day": day, "merged": len(merged)}
    out.update(c)
    out["rate_pct"] = rate
    out["meta_ok"] = None if not den else 100 * c["on_time"] >= META_PCT * den  # exato: 113/119 = 94,96% mostra 95,0 e NÃO bate a meta
    return out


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


def who_holds(holders, note, why, log_unread=False):
    """Texto de QUEM segura. A prova é o motivo do reconciler (leu o processo vivo na última varredura que citou a bead); a lista do comentário de hold é só o que o gate
    SUSPEITAVA no merge — vários já reiniciaram desde então —, então ela nunca é chamada de "segura". Sem motivo na mão há dois casos que NÃO se confundem: o log foi LIDO
    e não tem linha da bead (a linha diz só o que foi lido) ou NÃO foi lido (log_unread: "log do reconciler ilegível", nunca "não registrou motivo")."""
    proved, other = stale_from_why(why)
    if proved:
        return "segura (provado pelo reconciler): %s%s" % (_names(proved), "; sem prova: " + _names(other) if other else "")
    if other:
        return "reconciler não provou o restart de: %s" % _names(other)
    if why:
        return "reconciler: %s" % (why if len(why) <= 220 else why[:217] + "...")
    # vazio (log lido, sem motivo desta bead) → com hold nomeado, "o reconciler não registrou motivo nos últimos N MB do log" (só o trecho lido; sem hold nomeado a linha fica com a razão do hold); falhou/ilegível (log_unread) → "log do reconciler ilegível" em toda linha: não li, então não afirmo que ele não registrou
    unread = "log do reconciler ilegível"
    if holders:
        lead = unread if log_unread else "o reconciler não registrou motivo nos últimos %g MB do log" % (LOG_TAIL_BYTES / 1048576.0)
        return "%s; nomeados no hold do merge (podem já ter reiniciado): %s" % (lead, _names(holders, 3))
    return "daemon: %s%s" % (note, "; " + unread if log_unread else "")


def _line(i, holders, note, why, log_unread):
    if i["unknown"]:
        head = "- %s — idade DESCONHECIDA (não consegui ler quando ficou presa; pode ou não passar de %s)" % (i["id"], _h(LIMIT_SEC))
    else:
        head = "- %s — %s [faixa >%s]" % (i["id"], _h(i["age"]), _h(BANDS[i["band"]]))
    return "%s — %s" % (head, who_holds(holders, note, why, log_unread))


def format_alarm(items, details, log_note, log_unread):
    nk = sum(1 for i in items if not i["unknown"])
    head = []
    if nk:
        head.append("%d bead(s) do WA mergeada(s) esperam restart de daemon há mais de %s (meta: no ar em até %s)" % (nk, _h(LIMIT_SEC), _h(LIMIT_SEC)))
    if len(items) > nk:
        head.append("%d bead(s) com idade DESCONHECIDA (não sei se passou de %s)" % (len(items) - nk, _h(LIMIT_SEC)))
    out = ["[pending-restart-age-alarm] %s. SÓ DETECÇÃO, nada foi alterado." % "; ".join(head)]
    for i in items[:MAX_LINES]:
        holders, note, why = details.get(i["id"], (None, "detalhe não lido nesta rodada", None))
        out.append(_line(i, holders, note, why, log_unread))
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
        # vazio (arquivo ausente) → estado vazio, 1ª rodada; falhou/ilegível (OSError, bytes que não decodificam, JSON torto ou aninhado demais para o json)/forma errada → None (nada é enviado; arquivo posto de lado)
        with open(STATE_PATH) as f:
            d = json.load(f)
    except FileNotFoundError:
        return _empty_state()
    except (OSError, ValueError, RecursionError):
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
            # falhou → o aviso NÃO sai nesta rodada: ele não se desfaz, e sem estado gravável sairia a cada rodada cega (ga-v0r8pbl); a próxima rodada cega tenta de novo
            if not _save_state(state):
                _log("STATE-ERROR: o estado não grava — nada é enviado: o aviso de detector cego fica para a próxima rodada")
            elif _send("Detector de restart cego", msg, msg, 4):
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
        # vazio ("" = log lido, sem texto) → log_unread=False: a linha diz só o que foi lido; falhou/ilegível (None) → log_unread=True: cada linha, no nudge e no ALERT do .out, diz "log do reconciler ilegível"
        log_unread = log_text is None
        log_note = None if log_text is not None else "o story-delivery.log não pôde ser lido: sem o motivo do reconciler"
        details = {}
        for i in items[:MAX_DETAIL]:
            hs, note = _holders(i["id"])
            details[i["id"]] = (hs, note, reconciler_why(log_text, i["id"]))
        for i in items:
            hs, note, why = details.get(i["id"], (None, "detalhe não lido nesta rodada", None))
            _log("ALERT %s idade=%s faixa=%d %s" % (i["id"], "desconhecida" if i["unknown"] else _h(i["age"]), i["band"], who_holds(hs, note, why, log_unread)))
        long_msg = format_alarm(items, details, log_note, log_unread)
        short = _short(items)
        if DRY_RUN:
            _log("DRY_RUN: não envia nem grava estado (%d bead(s) alarmariam)" % len(items))
        elif not _save_state(reconcile_state(state, set(held_ids), [], unreadable == 0, now)):
            # falhou → nada é enviado: nudge e notify não se desfazem, e sem estado gravável o mesmo agregado sairia a cada rodada (ga-v0r8pbl); a gravação final abaixo dá o rc
            _log("STATE-ERROR: o estado não grava — nada é enviado nesta rodada (%d bead(s) alarmariam); as beads seguem 'não avisadas'" % len(items))
        elif _send("Entrega WA parada", long_msg, short, 4 if any(i["band"] >= 2 for i in items) else 3):
            sent = items
        else:
            _log("WARN: nudge e notify falharam — as beads seguem 'não avisadas' e entram na próxima rodada")
    _log("held=%d alarmadas=%d desconhecidas=%d registros_sem_id=%d" % (len(held_ids), len(sent), sum(1 for i in items if i["unknown"]), unreadable))
    if DRY_RUN:
        return 0
    # registro sem id legível pode ser uma bead já alarmada: nesta rodada o store só respondeu em parte e ninguém é esquecido (store_ok=False)
    return 0 if _save_state(reconcile_state(state, set(held_ids), sent, unreadable == 0, now)) else 1


# ── a rodada: medida diária ──────────────────────────────────────────────────────
def _measure_day(now_for_day, now):
    start, end = local_day_bounds(now_for_day)
    # vazio → [] (dia sem merge: grava merged=0); falhou/ilegível → None (a linha do dia NÃO é gravada, nunca "0 merges")
    merges = _sql("SELECT issue_id, MIN(created_at) AS at FROM comments WHERE text LIKE 'Quality gate PASSED. Branch %%merged to %%' "
                  "AND created_at >= '%s' AND created_at < '%s' GROUP BY issue_id" % (start, end))
    if merges is None:
        _log("WARN: medida de %s: merges ilegíveis — linha do dia NÃO é gravada (nunca '0 merges')" % _day_label(now_for_day))
        return None
    # vazio → merged={} e nenhuma perdida (dia sem merge); linha que não se lê (sem id, id fora do formato ou horário torto) → a bead EXISTE e não dá para medi-la: conta em merged e em unknown, nunca some (ga-07tku8u)
    merged, lost = {}, []
    for r in merges:
        t = parse_iso(r.get("at"))
        if isinstance(r.get("issue_id"), str) and _ID_RE.match(r["issue_id"]) and t is not None:
            merged[r["issue_id"]] = t
        else:
            lost.append(r)
    events_by, cur_by = {}, {}
    bad, unread = [], set()  # bad: linhas de evento/rótulo/estado que não se leem; unread: beads cuja leitura ficou torta (viram DESCONHECIDAS)
    ids = sorted(merged)
    for k in range(0, len(ids), 150):
        lst, ok = _ids_sql(ids[k:k + 150])
        # vazio → bead sem evento do rótulo (nunca presa); falhou/ilegível → None em evs/iss/lab: a linha do dia NÃO é gravada
        evs = _sql("SELECT issue_id, comment, created_at FROM events WHERE comment IN ('Added label: %s','Removed label: %s') AND issue_id IN (%s) "
                   "ORDER BY created_at" % (LABEL, LABEL, lst))
        iss = _sql("SELECT id, status, closed_at FROM issues WHERE id IN (%s)" % lst)
        lab = _sql("SELECT issue_id, label FROM labels WHERE issue_id IN (%s) AND label IN ('%s','%s','%s','%s')"
                   % (lst, LABEL, NOT_ON_AIR[0], NOT_ON_AIR[1], CLOSE_RETRY))
        if evs is None or iss is None or lab is None:
            _log("WARN: medida de %s: eventos/estado ilegíveis — linha do dia NÃO é gravada" % _day_label(now_for_day))
            return None
        # vazio → bead sem evento (nunca presa); linha que não se lê (sem id, horário torto, texto fora do par add/rm) → a bead dela vira DESCONHECIDA, e se a linha nem diz de quem é o lote inteiro (um add perdido faria bead presa parecer nunca presa)
        for r in evs:
            b, c, t = r.get("issue_id"), r.get("comment"), parse_iso(r.get("created_at"))
            if isinstance(b, str) and t is not None and isinstance(c, str) and c.startswith(("Added label", "Removed label")):
                events_by.setdefault(b, []).append(("add" if c.startswith("Added") else "rm", t))
            else:
                bad.append(r)
                unread.update([b] if b in ok else ok)
        # vazio → bead sem rótulo de entrega; linha sem id ou sem texto de rótulo → o mesmo: DESCONHECIDA, nunca "sem rótulo"
        lbl = {}
        for r in lab:
            b, label = r.get("issue_id"), r.get("label")
            if isinstance(b, str) and isinstance(label, str):
                lbl.setdefault(b, set()).add(label)
            else:
                bad.append(r)
                unread.update([b] if b in ok else ok)
        # vazio → bead sem linha de estado (sai DESCONHECIDA: cur_by.get é None); linha sem id → só é contada, a bead que ela descrevia já sai DESCONHECIDA
        for r in iss:
            if isinstance(r.get("id"), str):
                cur_by[r["id"]] = {"status": r.get("status"), "closed_at": r.get("closed_at"), "labels": lbl.get(r["id"], set())}
            else:
                bad.append(r)
    for b in unread:
        cur_by[b] = None
    m = day_metric(_day_label(now_for_day), merged, events_by, cur_by, now)
    m["merged"] += len(lost)
    m["unknown"] += len(lost)
    if lost or bad:
        _log("WARN: medida de %s: %d merge(s) sem id/horário legível e %d linha(s) de evento/rótulo/estado ilegível(is) — as beads que dependem delas contam como DESCONHECIDA "
             "(fora da taxa), nunca como no ar; 1ª linha: %s" % (_day_label(now_for_day), len(lost), len(bad), repr((lost + bad)[0])[:120]))
    m["at"] = _iso(now)
    return m


def _upsert_daily(row):
    """Uma linha por dia; relê o arquivo, troca a linha do dia, mantém as outras (inclusive as que não consegue ler)."""
    keep = []
    try:
        # vazio/ausente → só a linha nova; falhou/ilegível (OSError ou arquivo que não decodifica em UTF-8) → a linha do dia NÃO é gravada (não apaga o histórico); linha solta que não é JSON (ou aninha demais) fica como está
        with open(DAILY_PATH, encoding="utf-8") as f:
            for line in f:
                line = line.rstrip("\n")
                try:
                    d = json.loads(line)
                    if isinstance(d, dict) and d.get("day") == row["day"]:
                        continue
                except (ValueError, RecursionError):
                    pass
                if line.strip():
                    keep.append(line)
    except FileNotFoundError:
        pass
    except (OSError, UnicodeDecodeError) as e:
        _log("WARN: não consegui ler %s (%r) — a linha de %s NÃO é gravada para não apagar o histórico" % (DAILY_PATH, e, row["day"]))
        return False
    keep.append(json.dumps(row, sort_keys=True))
    tmp = DAILY_PATH + ".tmp"
    try:
        os.makedirs(os.path.dirname(DAILY_PATH), exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as f:
            f.write("\n".join(keep) + "\n")
        os.replace(tmp, DAILY_PATH)
    except OSError as e:
        _log("WARN: não consegui gravar %s: %r" % (DAILY_PATH, e))
        return False
    return True


def _daily_row_at(day):
    """(estado, epoch): ("ok", quando a linha do dia foi gravada | None se o campo "at" não lê) | ("none", None) o arquivo não tem a linha do dia | ("err", None) não li o arquivo."""
    try:
        # vazio/ausente → ("none", None) (nunca medido neste dia); falhou/ilegível (OSError ou arquivo que não decodifica em UTF-8) → ("err", None) (não sei há quanto tempo)
        with open(DAILY_PATH, encoding="utf-8") as f:
            lines = f.read().split("\n")
    except FileNotFoundError:
        return "none", None
    except (OSError, UnicodeDecodeError):
        return "err", None
    found = None
    for line in lines:
        try:
            d = json.loads(line)
        except (ValueError, RecursionError):
            continue
        if isinstance(d, dict) and d.get("day") == day:
            found = d
    if found is None:
        return "none", None
    return "ok", parse_iso(found.get("at"))


def _warn_blind_metric(day, now):
    """A leitura do dia falhou (ou a gravação): a linha antiga fica no arquivo e parece viva. Diz há quanto tempo ela não é atualizada — a falha deixa de ser só um WARN solto."""
    st, at = _daily_row_at(day)
    if st == "ok" and at is not None and 0 <= now - at <= METRIC_STALE_SEC:
        _log("WARN: medida de %s: leitura falhou agora; a linha do dia tem %s (dentro da tolerância de %s)" % (day, _h(now - at), _h(METRIC_STALE_SEC)))
    elif st == "ok" and at is not None:
        _log("WARN: MEDIDA CEGA %s: a linha do dia está parada há %s (última leitura boa %s) — o número no arquivo está VELHO" % (day, _h(max(0, now - at)), _iso(at)))
    elif st == "ok":
        _log("WARN: MEDIDA CEGA %s: a linha do dia existe mas o horário dela não lê — não sei quão velha está" % day)
    elif st == "none":
        _log("WARN: MEDIDA CEGA %s: leitura falhou e o arquivo diário não tem linha deste dia" % day)
    else:
        _log("WARN: MEDIDA CEGA %s: leitura falhou e não consegui ler %s para ver a idade da linha do dia" % (day, DAILY_PATH))


def _metric_part(now):
    for t in (_yesterday_ref(now), now):  # ontem (ainda muda: beads soltas depois da meia-noite) e hoje
        m = _measure_day(t, now)
        if m is not None and _upsert_daily(m):
            _log("MEDIDA %s merged=%d no_ar=%d atrasada=%d nao_no_ar=%d em_prazo=%d fecho_falho=%d desconhecida=%d taxa=%s meta_ok=%s" % (
                m["day"], m["merged"], m["on_time"], m["late"], m["not_on_air"], m["open_within_2h"], m["close_retry_exhausted"], m["unknown"],
                "-" if m["rate_pct"] is None else "%.1f%%" % m["rate_pct"], m["meta_ok"]))
        else:
            _warn_blind_metric(_day_label(t), now)


def run_cycle(now=None):
    now = time.time() if now is None else now
    rc = _alarm_part(now)
    if METRIC:
        try:
            _metric_part(now)
        except Exception as e:  # a medida não derruba o alarme, e o erro aparece no log
            _log("WARN: a medida diária falhou: %r" % (e,))
    return rc


def main():
    # loga SEMPRE primeiro: o daemon-presence-watchdog lê o .out como batimento
    _log("start enabled=%s dry_run=%s metric=%s limite=%ds store=%s" % (ENABLED, DRY_RUN, METRIC, LIMIT_SEC, STORE))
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
