#!/usr/bin/env python3
"""no_auto_dispatch_expiry.py — a `pilot:no-auto-dispatch` bead with no owner does not stay parked forever (ga-n4iqmbp).

THE GAP: any worker, dog or crew parks a bead with `pilot:no-auto-dispatch` (a refusal, "no code to
write", a reclaim, a pending decision) and nothing took the label off again — 92 added in Dec/2026,
264 beads in the painel's Travadas on 12/12. This module is the step the approved-state-reconciler runs
every cycle (and `--audit` runs read-only by hand) that gives such a bead a second look once the label
is more than 24 h old.

THE RULE, per OPEN bead that carries the label:
  1. the label is YOUNGER than 24 h                      -> stays (young)
  2. it has an assignee                                  -> stays (com_dono). An owner is never cleared or
                                                            replaced here; a dead owner's bead is reclaimed by
                                                            inflight-reclaim-guard, not by this step.
  3. it carries pilot:park-reason:<v>, v in PARK_REASONS -> stays (park_reason). The closed vocabulary that does
                                                            NOT expire; an unknown <v> does not protect.
  4. it carries a label saying someone else already owns the next move or that the pool cannot build it (the
     park_labels.py vocabulary: needs-human, exec:manual, blocked/waiting-on, ctx:thin, gate pipeline, story:in-flight
     ... plus a few it does not name: aguarda:*, needs:*, gt:* rig beads)        -> stays (outro_dono)
  5. CODE WORK (type bug/feature/task/chore, not an epic, no gate:passed, no open child, no scope:needs-review,
     and no story:* state other than story:approved — story:done is FINISHED, approving it would build it twice)
                                                         -> (a) RETURNED TO THE POOL: exec:auto + story:approved
                                                            on, the label off, comment "expirou (24 h sem dono)"
  6. anything else (epic, ops/decision/spike, gate:passed, story:done, open children, scope:needs-review)
                                                         -> (b) ASKED: next-action:mayor on + ONE comment with the
                                                            question, deduped per bead by metadata
                                                            `pilot.noauto_expiry_escalated_for=<epoch of the label>`

THREE ANSWERS, never two (doctrine E12): every read has a comment saying what "empty" does and what "failed /
unreadable" does, because the action it authorizes is a WRITE. Unreadable list, unreadable label array, a bead
with no `label_added` event, an event time that is not a number or lies in the future, a failed children read ->
NOTHING is written and the bead is counted `nao_verificado` (or the store `stores_unreadable`); a failed read is
never read as "no children", "no owner" or "young".

SAFE ORDER OF WRITES: (a) adds exec:auto/story:approved FIRST (the bead is still vetoed by the label), takes the
veto label off SECOND, reads the bead back THIRD, and writes the comment LAST — a write that fails midway leaves the
bead parked (the inert state; labels already added stay and the next cycle retries, every write is idempotent)
and never produces a duplicate comment. bd's --if-assignee guard does not cover label
edits, so the race with a worker that claims the bead meanwhile is only NARROWED, by re-reading the bead right
before the first write; a claim that still lands inside that window is harmless — the worker finds the bead
already approved, and the assignee is never touched.

SAFETY: kill-switch and cap live in the reconciler (ARC_NO_AUTO_DISPATCH_EXPIRY_ENABLED / _MAX_FIXES); `dry_run`
writes nothing and answers `would_return` / `would_escalate`; a ping-pong (the pool re-parks it) is bounded to one
return per 24 h per bead because the age restarts at the newest `label_added`.

    python3 scripts/no_auto_dispatch_expiry.py --audit --root /path/to/store [--root /path/to/other]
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

# "Somebody else already owns the next move, or the pool cannot build this": the bead stays parked, nothing is
# written. The vocabulary is park_labels.py's (its docstring: import it, do not copy it) — human-in-the-loop,
# manual/device, blocked family, not-ready, in the gate pipeline, held, already flowing — read with its own
# label_matches (base, base:*, base-*). NOT taken wholesale: PILOT_HELD_LABELS (it contains THIS label) and
# FLOWING_OR_DONE_LABELS (story:done is not "someone owns it" — it is "finished", and gets the question, path b).
_OWNED_BASES = (park_labels.NEEDS_HUMAN_LABELS | park_labels.MANUAL_EXEC_LABELS
                | park_labels.BLOCKED_FAMILY_LABELS | park_labels.NOT_READY_LABELS
                | park_labels.GATE_PARK_LABELS
                | {park_labels.PILOT_HELD_LABEL, "story:in-flight", "pilot:dispatched", "pilot:dispatching"})
# What the ~110 parked beads of 12/12 carried that park_labels does not name (prefix / exact):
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
    """The label list of a bead. A bead with no `labels` key is a bead with no labels (bd omits an empty
    array); a `labels` that is present but not a list of strings is unreadable."""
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
    # story:done (already built: story:approved + exec:auto on it would build it AGAIN) or a story:* state this step
    # does not know -> not returned to the pool; the Mayor is asked. Only no story:* label, or story:approved, is "to be built".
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
    """List of bead dicts out of a `bd list/show --json` payload; _Unreadable when it is not one."""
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
    """Epoch seconds of the NEWEST `label_added` event of LABEL per bead. The server's session time zone is
    SYSTEM (UTC-3 here) while created_at is stored in UTC, so a bare UNIX_TIMESTAMP(created_at) is 10800 s too
    large (measured 12/12: ts 1797090586 vs wall clock 1797080070) and a 25 h label would read as 22 h — the
    skew is taken out inside the same statement: UNIX_TIMESTAMP(UTC_TIMESTAMP()) - UNIX_TIMESTAMP(NOW())
    is exactly the zone offset, whatever the zone."""
    in_list = ",".join("'%s'" % i for i in ids)          # every id passed _SAFE_TOKEN: no bind parameters in bd sql
    return ("SELECT issue_id, MAX(UNIX_TIMESTAMP(created_at) - "
            "(UNIX_TIMESTAMP(UTC_TIMESTAMP()) - UNIX_TIMESTAMP(NOW()))) AS ts "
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
    """(a). True when the bead is back in the pool AND a fresh read proves it; False leaves it parked."""
    # falhou em qualquer escrita → False: a bead segue estacionada (o estado inerte), sem comentário
    if not _write_ok(_run(bd, root, ["update", bead_id, "--add-label", "exec:auto", "--add-label", "story:approved"])):
        return False
    if not _write_ok(_run(bd, root, ["update", bead_id, "--remove-label", LABEL])):
        return False
    try:
        after = _labels(_show(bd, root, bead_id))
    except _Unreadable:
        return False                       # não confirmei: não afirmo "devolvida" nem comento
    if LABEL in after or "exec:auto" not in after or "story:approved" not in after:
        return False
    _run(bd, root, ["comment", bead_id,
                    "expirou (24 h sem dono): %s estava há ~%d h sem dono nem razão do vocabulário fechado "
                    "(pilot:park-reason:{decisao-produto,janela-motor,hardware,externo}) — voltou ao pool com "
                    "exec:auto + story:approved. Se era para ficar parada, ponha uma dessas razões. (ga-n4iqmbp)"
                    % (LABEL, age_h)])
    return True


def _ask_mayor(bd, root, bead_id, age_h, why, label_ts):
    """(b). True when next-action:mayor is on the bead and the dedup stamp is written (the comment follows)."""
    stamp = str(int(label_ts))
    if not _write_ok(_run(bd, root, ["update", bead_id, "--add-label", "next-action:mayor",
                                     "--set-metadata", "%s=%s" % (ESCALATED_KEY, stamp)])):
        return False
    try:
        after = _labels(_show(bd, root, bead_id))
    except _Unreadable:                    # vazio/falhou/ilegível na releitura → False: não afirmo «perguntada»
        return False
    if "next-action:mayor" not in after:
        return False
    _run(bd, root, ["comment", bead_id,
                    "Pergunta ao Mayor (ga-n4iqmbp): esta bead está com %s há ~%d h, sem dono e sem razão do "
                    "vocabulário fechado, e NÃO é trabalho que o pool pegue sozinho — %s. Decida: (1) devolver ao "
                    "pool (tirar %s e pôr exec:auto + story:approved), (2) registrar a razão de ficar parada com "
                    "pilot:park-reason:{decisao-produto|janela-motor|hardware|externo}, ou (3) fechar. Depois "
                    "remova next-action:mayor. Esta pergunta é feita uma vez só por estacionamento."
                    % (LABEL, age_h, why, LABEL)])
    return True


# ── the sweep ─────────────────────────────────────────────────────────────────
def _new_counters():
    return {"stores": 0, "stores_unreadable": 0, "parked": 0, "young": 0, "com_dono": 0, "park_reason": 0,
            "outro_dono": 0, "nao_verificado": 0, "race_skipped": 0, "returned": 0, "would_return": 0,
            "escalated": 0, "would_escalate": 0, "already_escalated": 0, "write_failed": 0, "deferred": 0,
            "returned_ids": [], "escalated_ids": [], "nao_verificado_ids": []}


def _note_unverified(c, bead_id, log, why):
    c["nao_verificado"] += 1
    if len(c["nao_verificado_ids"]) < 50:
        c["nao_verificado_ids"].append(bead_id)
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
                why = why_not_code_work(b, labels)
                if why is None:
                    # vazio (nenhum filho aberto) → é trabalho de código; falhou/ilegível → NÃO VERIFICADO, não "sem filhos"
                    kids = _open_children(bd, root, bid)
                    if kids:
                        why = "tem %d filho(s) aberto(s) (%s)" % (len(kids), ", ".join(str(k.get("id")) for k in kids[:5]))
            except _Unreadable as exc:
                _note_unverified(c, bid, log, "leitura falhou: %s" % exc)
                continue
            path = "b" if why else "a"

            # 4) re-read right before writing: an owner, a closed-vocabulary label or a move that appeared since
            # vazio/falhou/ilegível → NÃO VERIFICADO, nada escrito
            try:
                fresh = _show(bd, root, bid)
                f_labels = _labels(fresh)
                f_assignee = _assignee(fresh)
                f_status = fresh.get("status")
            except _Unreadable as exc:
                _note_unverified(c, bid, log, "releitura falhou: %s" % exc)
                continue
            if (LABEL not in f_labels or f_assignee or f_status != "open" or park_reason(f_labels)
                    or owned_by_other(f_labels)):
                c["race_skipped"] += 1
                continue

            if path == "a":
                if dry_run:
                    c["would_return"] += 1
                    log("  no-auto-dispatch expiry: %s voltaria ao pool (dry-run, ~%d h)" % (bid, age_h))
                    continue
                spent += 1
                if _return_to_pool(bd, root, bid, age_h):
                    c["returned"] += 1
                    c["returned_ids"].append(bid)
                    log("  no-auto-dispatch expiry: %s DEVOLVIDA ao pool (~%d h sem dono)" % (bid, age_h))
                else:
                    c["write_failed"] += 1
                    log("  no-auto-dispatch expiry: %s escrita falhou ou não confirmou — segue estacionada" % bid)
                continue

            # path b — asked once per parking (the stamp is the epoch of the label that is on the bead now)
            meta = fresh.get("metadata")
            if isinstance(meta, dict) and str(meta.get(ESCALATED_KEY, "")) == str(int(ts)):
                c["already_escalated"] += 1
                continue
            if dry_run:
                c["would_escalate"] += 1
                log("  no-auto-dispatch expiry: %s perguntaria ao Mayor (dry-run, ~%d h: %s)" % (bid, age_h, why))
                continue
            spent += 1
            if _ask_mayor(bd, root, bid, age_h, why, ts):
                c["escalated"] += 1
                c["escalated_ids"].append(bid)
                log("  no-auto-dispatch expiry: %s -> next-action:mayor (%s)" % (bid, why))
            else:
                c["write_failed"] += 1
                log("  no-auto-dispatch expiry: %s escrita falhou ou não confirmou — segue como estava" % bid)
    return c


def summary_line(c):
    return ("no-auto-dispatch expiry: stores=%d (unreadable=%d) parked=%d young=%d com_dono=%d park_reason=%d "
            "outro_dono=%d returned=%d would_return=%d escalated=%d would_escalate=%d already_escalated=%d "
            "nao_verificado=%d race_skipped=%d write_failed=%d deferred=%d" % (
                c["stores"], c["stores_unreadable"], c["parked"], c["young"], c["com_dono"], c["park_reason"],
                c["outro_dono"], c["returned"], c["would_return"], c["escalated"], c["would_escalate"],
                c["already_escalated"], c["nao_verificado"], c["race_skipped"], c["write_failed"], c["deferred"]))


def real_bd(root, args, bd_bin=None):
    """The production adapter: (rc, stdout) or None when bd could not be run at all."""
    try:
        p = subprocess.run([bd_bin or os.environ.get("BD_BIN", "bd"), "-C", root] + list(args),
                           capture_output=True, text=True, timeout=BD_TIMEOUT)
    except Exception:
        return None
    return p.returncode, p.stdout


def _main(argv):
    roots, i = [], 0
    audit = False
    while i < len(argv):
        if argv[i] == "--audit":
            audit = True
        elif argv[i] == "--root" and i + 1 < len(argv):
            roots.append(argv[i + 1])
            i += 1
        else:
            print(__doc__)
            return 2
        i += 1
    if not audit or not roots:
        print("usage: no_auto_dispatch_expiry.py --audit --root <store> [--root <store> ...]   (read-only)")
        return 2
    counters = sweep(roots, lambda root, args: real_bd(root, args), dry_run=True,
                     log=lambda m: print(m, file=sys.stderr))
    print(summary_line(counters))
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
