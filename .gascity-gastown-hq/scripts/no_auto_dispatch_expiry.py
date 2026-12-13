#!/usr/bin/env python3
"""no_auto_dispatch_expiry.py — a `pilot:no-auto-dispatch` bead with no owner does not stay parked forever (ga-n4iqmbp).

Any worker, dog or crew parks a bead with the label and nothing took it off (264 in Travadas on 12/12). The
approved-state-reconciler runs this step every cycle (`--audit` runs it read-only by hand). An OPEN bead that carries
the label for more than 24 h (newest `label_added` event) is looked at again; the first line that matches wins:
  - younger than 24 h; has an assignee (a dead owner is inflight-reclaim-guard's); has pilot:park-reason:<v> with v in
    PARK_REASONS (an unknown v does not protect); carries a label saying someone else owns the next move -> stays.
  - CODE WORK (bug/feature/task/chore, not an epic, no gate:passed, no open child, no scope:needs-review, no story:*
    state other than story:approved) -> (a) RETURNED: exec:auto + story:approved on, label off, "expirou (24 h sem dono)".
  - anything else -> (b) ASKED: next-action:mayor + ONE comment, deduped per parking by metadata ESCALATED_KEY.

Three answers, never two (E12): an unreadable list/label/assignee/type, a missing or future `label_added`, a failed
children or re-read read -> NOTHING is written and the bead is counted nao_verificado (a store: stores_unreadable).
Write order of (a): labels on, veto off, read back, comment LAST. A write that fails leaves it parked; a read-back that
fails or disagrees is counted write_failed (never returned) and posts no comment; a comment that fails after the proof
leaves it returned and is counted comment_failed.
Write order of (b): comment FIRST, then next-action:mayor + the stamp, read back: a failed comment writes nothing, so the
next cycle asks; a failed label leaves the text posted and the next cycle asks again (one more copy per cycle that fails,
never silence).
The race with a claiming worker is only NARROWED (re-read right before the first write, which also re-checks the
code-work answer; bd's --if-assignee does not cover labels). A ping-pong is bounded to one return per 24 h: the age
restarts at the new label.

    python3 scripts/no_auto_dispatch_expiry.py --audit --root /path/to/store [--root /path/to/other]
    (exit 3 when a store or a bead could not be read: a blind audit is not a clean one)
"""
import json
import os
import re
import subprocess
import sys
import time

import park_labels

LABEL = "pilot:no-auto-dispatch"
EXPIRY_SECONDS = 24 * 3600
FUTURE_SLACK = 600            # an event time more than 10 min ahead of `now` is not a time we can trust
DEFAULT_MAX_FIXES = 10
BD_TIMEOUT = 60
CHUNK = 50
OPEN_CHILD_STATUSES = "open,in_progress,blocked,deferred"

PARK_REASON_PREFIX = "pilot:park-reason:"
PARK_REASONS = frozenset({"decisao-produto", "janela-motor", "hardware", "externo"})

CODE_TYPES = frozenset({"bug", "feature", "task", "chore"})
EPIC_TITLE = re.compile(r"^\s*(EPIC|ÉPICO|EPICO)\b[:\s]", re.I)
EPIC_LABELS = frozenset({"story:epic", "story:epic-split"})
DECISION_LABELS = frozenset({"scope:needs-review"})

# "Somebody else owns the next move, or the pool cannot build this": the bead stays parked. The vocabulary is
# park_labels.py's (imported, not copied), read with its own matcher (base, base:*, base-*). NOT taken wholesale:
# PILOT_HELD_LABELS (it contains THIS label) and FLOWING_OR_DONE_LABELS (story:done is "finished": it gets the question).
_OWNED_BASES = (park_labels.NEEDS_HUMAN_LABELS | park_labels.MANUAL_EXEC_LABELS
                | park_labels.BLOCKED_FAMILY_LABELS | park_labels.NOT_READY_LABELS
                | park_labels.GATE_PARK_LABELS
                | {park_labels.PILOT_HELD_LABEL, "story:in-flight", "pilot:dispatched", "pilot:dispatching"})
# What the ~110 parked beads of 12/12 carried that park_labels does not name:
_OWNED_EXTRA_PREFIXES = (
    "aguarda:", "needs:", "depends-on", "decisao-athos", "autoheal:", "pilot:refused-reason:",
    "pilot:text-veto", "lifecycle:",
    "gt:", "status:", "wa:rig",          # a rig / agent identity bead (gt:rig, status:docked): infrastructure, not work
)
_OWNED_EXTRA_EXACT = frozenset({"engine", "upstream-triage", "story:needs-approval", "story:unrefined",
                                "delivery:partial"})

ESCALATED_KEY = "pilot.noauto_expiry_escalated_for"

_SAFE_TOKEN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")


class _Unreadable(Exception):
    pass


# ── pure pieces ───────────────────────────────────────────────────────────────
def _labels(bead):
    """The labels of a bead (bd omits an empty array: no key = no labels); present but not a list of strings = unreadable."""
    # vazio (chave ausente / null) → []; falhou/ilegível (não é lista de strings) → _Unreadable, nada é escrito
    raw = bead.get("labels")
    if raw is None:
        return []
    if not isinstance(raw, list) or not all(isinstance(x, str) for x in raw):
        raise _Unreadable("labels")
    return list(raw)


def _assignee(bead):
    # vazio (ausente / null / "") → "" (sem dono); falhou/ilegível (não é texto) → _Unreadable
    raw = bead.get("assignee")
    if raw is None:
        return ""
    if not isinstance(raw, str):
        raise _Unreadable("assignee")
    return raw.strip()


def park_reason(labels):
    """The closed-vocabulary value protecting the bead, or None. An unknown value does not protect."""
    for lab in labels:
        if lab.startswith(PARK_REASON_PREFIX) and lab[len(PARK_REASON_PREFIX):] in PARK_REASONS:
            return lab[len(PARK_REASON_PREFIX):]
    return None


def owned_by_other(labels):
    """The label (or None) that says someone else owns the next move / the pool cannot build this."""
    for lab in labels:
        if lab == LABEL:
            continue
        if (park_labels.any_labeled([lab], _OWNED_BASES) or lab in _OWNED_EXTRA_EXACT
                or lab.startswith(_OWNED_EXTRA_PREFIXES)):
            return lab
    return None


def is_epic(bead, labels):
    title = bead.get("title")
    return (bead.get("issue_type") == "epic"
            or bool(EPIC_LABELS & set(labels))
            or (isinstance(title, str) and bool(EPIC_TITLE.match(title))))


def why_not_code_work(bead, labels):
    """None when the bead is code work (path a) before the children read; else the short reason (path b)."""
    # vazio (tipo ausente) → _Unreadable, não "não é código"; falhou/ilegível → idem
    itype = bead.get("issue_type")
    if not isinstance(itype, str) or not itype:
        raise _Unreadable("issue_type")
    if is_epic(bead, labels):
        return "é um epic"
    if itype not in CODE_TYPES:
        return "é do tipo %s, não trabalho de código" % itype
    if "gate:passed" in labels:
        return "já passou o gate (gate:passed)"
    found = sorted(DECISION_LABELS & set(labels))
    if found:
        return "carrega label de decisão (%s)" % ", ".join(found)
    # story:done (already built: story:approved + exec:auto would build it AGAIN) or an unknown story:* state: ask the Mayor
    states = sorted(l for l in labels if l.startswith("story:") and l != "story:approved")
    if states:
        return "carrega o estado de story %s (não é «a construir»)" % ", ".join(states)
    return None


def parse_json(out):
    """Parsed JSON of a bd stdout, or _Unreadable. bd may print a warning line before the payload."""
    text = (out or "").strip()
    if not text:
        raise _Unreadable("empty output")
    try:
        return json.loads(text)
    except Exception:
        pass
    starts = [i for i in (text.find("["), text.find("{")) if i >= 0]
    if not starts:
        raise _Unreadable("not json")
    try:
        return json.loads(text[min(starts):])
    except Exception:
        raise _Unreadable("not json")


def _as_beads(payload):
    """Bead dicts out of a `bd list/show --json` payload; _Unreadable when it is not one."""
    if isinstance(payload, dict):
        payload = [payload]
    if not isinstance(payload, list) or not all(isinstance(b, dict) for b in payload):
        raise _Unreadable("not a bead list")
    return payload


# ── bd access ─────────────────────────────────────────────────────────────────
def _run(bd, root, args):
    """(rc, stdout) or None when bd could not be run at all."""
    try:
        res = bd(root, list(args))
    except Exception:
        return None
    if not (isinstance(res, tuple) and len(res) == 2):
        return None
    return res


def _read_json(bd, root, args):
    # vazio → lista vazia SÓ quando o bd respondeu rc 0 com JSON; falhou/rc≠0/ilegível → _Unreadable
    res = _run(bd, root, args)
    if res is None or res[0] != 0:
        raise _Unreadable("bd %s failed" % args[0])
    return parse_json(res[1])


def _list_parked(bd, root):
    return _as_beads(_read_json(bd, root, ["list", "--status", "open", "--label", LABEL, "--limit", "0", "--json"]))


def _show(bd, root, bead_id):
    beads = _as_beads(_read_json(bd, root, ["show", bead_id, "--json"]))
    if len(beads) != 1 or beads[0].get("id") != bead_id:
        raise _Unreadable("show %s" % bead_id)
    return beads[0]


def _open_children(bd, root, bead_id):
    return _as_beads(_read_json(bd, root, ["list", "--parent", bead_id, "--status", OPEN_CHILD_STATUSES,
                                           "--limit", "0", "--json"]))


def _epoch_sql(ids):
    """Epoch seconds of the NEWEST `label_added` event of LABEL per bead. The session time zone is SYSTEM (UTC-3)
    while created_at is UTC, so a bare UNIX_TIMESTAMP(created_at) is 10800 s too large (a 25 h label would read as
    22 h): the skew UNIX_TIMESTAMP(UTC_TIMESTAMP()) - UNIX_TIMESTAMP(NOW()) is taken out inside the statement.
    That skew is NOT a whole number: UTC_TIMESTAMP() has microseconds, NOW() has none (10800.89, 10800.42... — the part
    after the point is the moment inside the second, so it changes on every call and a ROUND to the second would flip
    between 10800 and 10801). A zone offset is a multiple of 15 minutes, so the skew is rounded to the nearest 900 s:
    the result is 10800 whatever the fraction, and the stamp below no longer depends on the clock's precision."""
    in_list = ",".join("'%s'" % i for i in ids)          # every id passed _SAFE_TOKEN: no bind parameters in bd sql
    return ("SELECT issue_id, MAX(UNIX_TIMESTAMP(created_at) - "
            "ROUND((UNIX_TIMESTAMP(UTC_TIMESTAMP()) - UNIX_TIMESTAMP(NOW())) / 900) * 900) AS ts "
            "FROM events WHERE event_type='label_added' AND comment='Added label: %s' "
            "AND issue_id IN (%s) GROUP BY issue_id" % (LABEL, in_list))


def label_epochs(bd, root, ids, now):
    """{id: epoch} for the ids whose label time could be READ; ids that could not are simply absent (the caller
    counts them `nao_verificado`) — absence is never "old" and never "young"."""
    out = {}
    safe = [i for i in ids if isinstance(i, str) and _SAFE_TOKEN.match(i)]
    for at in range(0, len(safe), CHUNK):
        chunk = safe[at:at + CHUNK]
        # vazio (nenhuma linha) → nenhum id ganha hora; falhou/ilegível (rc≠0, não-JSON) → idem: o chunk inteiro fica sem hora
        res = _run(bd, root, ["sql", "--json", _epoch_sql(chunk)])
        if res is None or res[0] != 0:
            continue
        try:
            rows = parse_json(res[1])
        except _Unreadable:
            continue
        if not isinstance(rows, list):
            continue
        for row in rows:
            if not isinstance(row, dict):
                continue
            bid = row.get("issue_id")
            try:
                ts = float(row.get("ts"))
            except (TypeError, ValueError):
                continue
            if bid not in chunk or ts != ts or ts <= 0 or ts > now + FUTURE_SLACK:
                continue            # NaN, nonsense, or a time in the future: not a time we trust
            out[bid] = ts
    return out


# ── the writes ────────────────────────────────────────────────────────────────
def _write_ok(res):
    return res is not None and res[0] == 0


def _return_to_pool(bd, root, bead_id, age_h):
    """(a). (returned, commented). returned: the bead is back in the pool AND a fresh read proves it (False: not proven,
    and no comment is posted). commented: the comment, written LAST, was posted (a returned bead cannot be taken back)."""
    # falhou em qualquer escrita → (False, False): a bead segue estacionada (o estado inerte), sem comentário
    if not _write_ok(_run(bd, root, ["update", bead_id, "--add-label", "exec:auto", "--add-label", "story:approved"])):
        return False, False
    if not _write_ok(_run(bd, root, ["update", bead_id, "--remove-label", LABEL])):
        return False, False
    try:
        after = _labels(_show(bd, root, bead_id))
    except _Unreadable:
        return False, False                # não confirmei: não afirmo "devolvida" nem comento
    if LABEL in after or "exec:auto" not in after or "story:approved" not in after:
        return False, False
    # falhou o comentário → (True, False): a bead já voltou ao pool; o chamador conta comment_failed (o rastro não existe)
    posted = _run(bd, root, ["comment", bead_id,
                             "expirou (24 h sem dono): %s estava há ~%d h sem dono nem razão do vocabulário fechado "
                             "(pilot:park-reason:{decisao-produto,janela-motor,hardware,externo}) — voltou ao pool com "
                             "exec:auto + story:approved. Se era para ficar parada, ponha uma dessas razões. (ga-n4iqmbp)"
                             % (LABEL, age_h)])
    return True, _write_ok(posted)


def _stamp(label_ts):
    """The dedup stamp of a parking: the epoch second of the label that is on the bead now."""
    return str(int(label_ts))


# Stamps written before ga-l59yjxw are ONE second lower: the skew then had a sub-second part (10800.12) and int() cut the
# extra second. A bead already asked under the old stamp must not be asked again when the query turns exact.
_LEGACY_STAMP_SHIFT = 1


def _already_asked(meta, label_ts):
    """True when the bead's metadata holds the stamp of THIS parking (today's, or the one-second-lower pre-ga-l59yjxw one).
    vazio (sem metadata / sem a chave) → False: ainda não perguntada; metadata que não é dict (ilegível) → False também,
    como já era: a bead é perguntada de novo (uma cópia a mais da pergunta, nunca silêncio)."""
    if not isinstance(meta, dict):
        return False
    stored = str(meta.get(ESCALATED_KEY, ""))
    return stored in (_stamp(label_ts), str(int(label_ts) - _LEGACY_STAMP_SHIFT))


def _ask_mayor(bd, root, bead_id, age_h, why, label_ts):
    """(b). True when the question is posted, next-action:mayor is on the bead and the dedup stamp is written."""
    # falhou em qualquer escrita → False. O comentário vai PRIMEIRO: se ele falha nada mais é escrito e a próxima passada
    # pergunta de novo; o rótulo e o carimbo só vêm depois de a pergunta existir (nunca «perguntada» sem pergunta). Se o
    # rótulo falha depois do comentário, a próxima passada repete o texto: uma cópia a mais por ciclo que falha, nunca silêncio.
    posted = _run(bd, root, ["comment", bead_id,
                             "Pergunta ao Mayor (ga-n4iqmbp): esta bead está com %s há ~%d h, sem dono e sem razão do "
                             "vocabulário fechado, e NÃO é trabalho que o pool pegue sozinho — %s. Decida: (1) devolver ao "
                             "pool (tirar %s e pôr exec:auto + story:approved), (2) registrar a razão de ficar parada com "
                             "pilot:park-reason:{decisao-produto|janela-motor|hardware|externo}, ou (3) fechar. Depois "
                             "remova next-action:mayor. Esta pergunta é feita uma vez só por estacionamento."
                             % (LABEL, age_h, why, LABEL)])
    if not _write_ok(posted):
        return False
    stamp = _stamp(label_ts)
    if not _write_ok(_run(bd, root, ["update", bead_id, "--add-label", "next-action:mayor",
                                     "--set-metadata", "%s=%s" % (ESCALATED_KEY, stamp)])):
        return False
    try:
        after = _labels(_show(bd, root, bead_id))
    except _Unreadable:                    # vazio/falhou/ilegível na releitura → False: não afirmo «perguntada»
        return False
    return "next-action:mayor" in after


# ── the sweep ─────────────────────────────────────────────────────────────────
def _new_counters():
    return {"stores": 0, "stores_unreadable": 0, "parked": 0, "young": 0, "com_dono": 0, "park_reason": 0,
            "outro_dono": 0, "nao_verificado": 0, "race_skipped": 0, "returned": 0, "would_return": 0,
            "escalated": 0, "would_escalate": 0, "already_escalated": 0, "write_failed": 0, "comment_failed": 0,
            "deferred": 0}


def _note_unverified(c, bead_id, log, why):
    c["nao_verificado"] += 1
    log("  no-auto-dispatch expiry: %s NÃO VERIFICADO (%s) — nada escrito" % (bead_id, why))


def sweep(rig_roots, bd, now=None, dry_run=False, log=None, max_fixes=DEFAULT_MAX_FIXES):
    """One pass over every store. `bd(root, args) -> (rc, stdout)` is the only way in or out. Returns counters."""
    log = log or (lambda m: None)
    now = float(now) if now is not None else time.time()
    c = _new_counters()
    spent = 0                                                   # writes made this pass (the cap)
    for root in rig_roots:
        # vazio (nenhuma bead com o label) → loja conta 0 estacionadas; falhou/ilegível → loja pulada e CONTADA
        try:
            parked = _list_parked(bd, root)
        except _Unreadable as exc:
            c["stores_unreadable"] += 1
            log("  [%s] no-auto-dispatch expiry: lista ilegível (%s) — loja pulada, nada escrito" % (root, exc))
            continue
        c["stores"] += 1
        c["parked"] += len(parked)

        # 1) what needs no event read: owner, closed vocabulary, someone else's move
        need_age = []
        for b in parked:
            bid = b.get("id")
            if not isinstance(bid, str) or not bid:
                _note_unverified(c, str(bid), log, "bead sem id")
                continue
            try:
                labels = _labels(b)
                assignee = _assignee(b)
            except _Unreadable as exc:
                _note_unverified(c, bid, log, "campo ilegível: %s" % exc)
                continue
            if assignee:
                c["com_dono"] += 1
            elif park_reason(labels):
                c["park_reason"] += 1
            elif owned_by_other(labels):
                c["outro_dono"] += 1
            else:
                need_age.append((bid, b, labels))

        # 2) the age of the label, from the events table
        epochs = label_epochs(bd, root, [t[0] for t in need_age], now)

        for bid, b, labels in need_age:
            ts = epochs.get(bid)
            # vazio (nenhum evento label_added) → NÃO VERIFICADO, nunca "velha"; falhou/ilegível → idem
            if ts is None:
                _note_unverified(c, bid, log, "sem hora legível do label_added")
                continue
            age = now - ts
            if age < EXPIRY_SECONDS:
                c["young"] += 1
                continue
            age_h = int(age // 3600)

            # the cap comes BEFORE the children read: a deferred bead costs no extra bd call (either path is a write)
            if not dry_run and spent >= max_fixes:
                c["deferred"] += 1
                continue

            # 3) code work or not
            try:
                why_listed = why_not_code_work(b, labels)
                why = why_listed
                if why is None:
                    # vazio (nenhum filho aberto) → é trabalho de código; falhou/ilegível → NÃO VERIFICADO, não "sem filhos"
                    kids = _open_children(bd, root, bid)
                    if kids:
                        why = "tem %d filho(s) aberto(s) (%s)" % (len(kids), ", ".join(str(k.get("id")) for k in kids[:5]))
            except _Unreadable as exc:
                _note_unverified(c, bid, log, "leitura falhou: %s" % exc)
                continue
            path = "b" if why else "a"

            # 4) re-read right before writing: an owner, a closed-vocabulary label, a move or another code-work answer
            # (gate:passed, an epic label...) that appeared since; the path was decided on the list-time copy
            # vazio/falhou/ilegível (incluso tipo ausente na cópia nova) → NÃO VERIFICADO, nada escrito
            try:
                fresh = _show(bd, root, bid)
                f_labels = _labels(fresh)
                f_assignee = _assignee(fresh)
                f_status = fresh.get("status")
                if not isinstance(f_status, str) or not f_status:
                    raise _Unreadable("status")        # sem status legível não é corrida: é NÃO VERIFICADO
                f_why = why_not_code_work(fresh, f_labels)
            except _Unreadable as exc:
                _note_unverified(c, bid, log, "releitura falhou: %s" % exc)
                continue
            if (LABEL not in f_labels or f_assignee or f_status != "open" or park_reason(f_labels)
                    or owned_by_other(f_labels) or f_why != why_listed):
                c["race_skipped"] += 1
                continue

            if path == "a":
                if dry_run:
                    c["would_return"] += 1
                    log("  no-auto-dispatch expiry: %s voltaria ao pool (dry-run, ~%d h)" % (bid, age_h))
                    continue
                spent += 1
                returned, commented = _return_to_pool(bd, root, bid, age_h)
                if not returned:
                    c["write_failed"] += 1
                    log("  no-auto-dispatch expiry: %s escrita falhou ou não confirmou — não afirmo «devolvida» (se a bead "
                        "não voltou, a próxima passada tenta de novo)" % bid)
                    continue
                c["returned"] += 1
                if commented:
                    log("  no-auto-dispatch expiry: %s DEVOLVIDA ao pool (~%d h sem dono)" % (bid, age_h))
                else:
                    c["comment_failed"] += 1
                    log("  no-auto-dispatch expiry: %s DEVOLVIDA ao pool (~%d h sem dono), mas o comentário «expirou» "
                        "NÃO foi gravado" % (bid, age_h))
                continue

            # path b — asked once per parking (the stamp is the epoch of the label that is on the bead now)
            meta = fresh.get("metadata")
            if _already_asked(meta, ts):
                c["already_escalated"] += 1
                continue
            if dry_run:
                c["would_escalate"] += 1
                log("  no-auto-dispatch expiry: %s perguntaria ao Mayor (dry-run, ~%d h: %s)" % (bid, age_h, why))
                continue
            spent += 1
            if _ask_mayor(bd, root, bid, age_h, why, ts):
                c["escalated"] += 1
                log("  no-auto-dispatch expiry: %s -> next-action:mayor (%s)" % (bid, why))
            else:
                c["write_failed"] += 1
                log("  no-auto-dispatch expiry: %s escrita falhou ou não confirmou — o comentário pode já estar na bead; "
                    "a próxima passada reavalia" % bid)
    return c


def summary_line(c):
    return "no-auto-dispatch expiry: " + " ".join("%s=%d" % (k, v) for k, v in c.items() if isinstance(v, int))


def real_bd(root, args, bd_bin=None):
    """The production adapter: (rc, stdout) or None when bd could not be run at all."""
    try:
        p = subprocess.run([bd_bin or os.environ.get("BD_BIN", "bd"), "-C", root] + list(args),
                           capture_output=True, text=True, timeout=BD_TIMEOUT)
    except Exception:
        return None
    return p.returncode, p.stdout


def _main(argv):
    roots = [argv[i + 1] for i, a in enumerate(argv[:-1]) if a == "--root"]
    if "--audit" not in argv or not roots or len(argv) != 1 + 2 * len(roots):
        print(__doc__)
        return 2
    counters = sweep(roots, lambda root, args: real_bd(root, args), dry_run=True, log=lambda m: print(m, file=sys.stderr))
    print(summary_line(counters))
    # nada ilegível → 0; loja ou bead que não deu para ler → 3: uma auditoria cega não sai como limpa
    return 3 if counters["stores_unreadable"] or counters["nao_verificado"] else 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
