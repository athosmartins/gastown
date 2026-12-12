#!/usr/bin/env python3
"""esteira_relacoes.py — a bead that waits for something that already happened (ga-btu250l, slice 1: rules 3 and 6).

WHY THIS EXISTS (Travadas = 264 on 12/12): two holds that nobody ever lets go. (3) A bead parked with
`blocked-on:X` / `pool:refused:stacked-on-unmerged-X` keeps the label after X is closed or merged, so the Pilot
never looks at it again. (6) A mother split into slices (`story:epic-split`, the Epic Split Convention) stays
open after every slice is delivered. This is a step of approved-state-reconciler.py: no launchd job of its own.

THE RULES
  3  a blocker label comes off when X is DONE: closed, or merged and still open (`gate:passed` AND
     `delivery:partial` | `delivery:close-retry-exhausted`; the second label alone is no proof, a bead can carry it
     without gate:passed). One `bd label remove <id> <label>` per label (extra args are read as ids and nothing is
     removed), read back, one comment per bead. X is looked up in the bead's own store, then in the others. Only
     open / blocked / deferred beads: an in_progress one has a live owner.
  6  an OPEN split mother with no owner, no wait (aguarda:*, next-action:*, needs-human*, exec:manual, in flight or
     in the gate) and at least one slice, whose slices are ALL closed with proof (`gate:passed` or `story:done`, or a
     split mother that is closed itself), is closed, with the slices named in the reason.

WHAT A READ CAN ANSWER (E12): "found" acts; "not there" is a real answer (a free-text blocker such as
`blocked-on:ata-dedicada`, a mother with no slice) and leaves the bead alone; "could not read" (bd failed, garbled
JSON, an error envelope that is not "no issues found") is COUNTED as unreadable and leaves the bead alone: it never
reads as "not there" or as "done". A labels field that is no list reads as no labels (inert for a held bead, a blocker
and a slice); a split mother whose record does not show the label it was listed by is counted unreadable.

SAFETY: DRY_RUN writes nothing. A write counts only after a read-back shows it (bd's rc has lied before). At most
max_fixes beads per cycle (rules 3 and 6 share it), so a wrong reading cannot mass-release the backlog.

USE: sweep(rig_roots, bd, ...) is what the reconciler calls; bd(root, args) returns (rc, stdout) or None, so a test
injects a fake store. `python3 esteira_relacoes.py --audit [root ...]` is the read-only form: exit 0 only when
nothing is left to do and nothing was unreadable.
"""
import json
import os
import re
import subprocess
import sys

import park_labels

BD_TIMEOUT = 60
DEFAULT_MAX_FIXES = 25
HOLDABLE = "open,blocked,deferred"      # an in_progress bead has a live owner: its labels are not ours
EVERY_STATUS = "open,in_progress,blocked,deferred,closed"
SHELL = "story:epic-split"
_BLOCKER = re.compile(r"^(?:blocked-on:|pool:refused:stacked-on-unmerged-)(?P<ref>[A-Za-z0-9][A-Za-z0-9._-]*)$")
_NOT_HERE = "no issues found matching"
MERGED_AND_OPEN = ("delivery:partial", "delivery:close-retry-exhausted")
SLICE_PROOF = ("gate:passed", "story:done")
WAITING = ("aguarda", "next-action", "gate:needs-human", "story:needs-human", "needs-human", "exec:manual",
           "story:in-flight", "pilot:dispatched", "pilot:dispatching", "gate:queued", "gate:reviewing",
           "gate:needs-fix", "gate:needs-rebase")
_COUNTERS = ("stores", "lists_unreadable", "held", "refs_done", "refs_pending", "refs_unknown", "refs_unreadable",
             "unheld", "labels_removed", "would_unhold", "unhold_failed", "shells", "shells_owned", "shells_waiting",
             "shells_no_slices", "shells_pending", "shells_unproven", "shells_unreadable", "closed", "would_close",
             "close_failed", "deferred")


def _labels(bead):
    # vazio → [] (no key); falhou/ilegível (not a list, or a non-string entry) → [] / skipped: no label is the inert answer
    v = bead.get("labels")
    return [x for x in v if isinstance(x, str)] if isinstance(v, list) else []


def _text(bead, key):
    # vazio → "" (no key); falhou/ilegível (not a string) → "": "" is the inert answer for id and status (no write, not closed)
    v = bead.get(key)
    return v.strip() if isinstance(v, str) else ""


def _show(bd, root, bead_id):
    """-> ("ok", record) | ("missing", None) | ("error", None)."""
    # vazio (the error envelope "no issues found matching ...", whatever the rc) → "missing"; falhou/ilegível → "error", never "missing"
    r = bd(root, ["show", bead_id, "--json"])
    if r is None:
        return "error", None
    try:
        d = json.loads(r[1])
    except (ValueError, TypeError):
        return "error", None
    if isinstance(d, dict) and _NOT_HERE in str(d.get("error", "")):
        return "missing", None
    for x in (d if isinstance(d, list) else [d]):
        if isinstance(x, dict) and x.get("id") == bead_id:
            return ("ok", x) if r[0] == 0 else ("error", None)
    return "error", None


def _list(bd, root, args):
    # vazio ([]) → [] (a real answer: nothing there); falhou/ilegível (rc, JSON, not a list, one entry that is no object) → None, which the caller counts: never "nothing there", never a shorter list
    r = bd(root, ["list"] + args + ["--limit", "0", "--json"])
    if r is None or r[0] != 0:
        return None
    try:
        d = json.loads(r[1])
    except (ValueError, TypeError):
        return None
    return d if isinstance(d, list) and all(isinstance(x, dict) for x in d) else None


def is_done(bead):
    """X no longer blocks: closed, or merged and still open (gate:passed with a delivery label)."""
    labels = set(_labels(bead))
    return _text(bead, "status") == "closed" or ("gate:passed" in labels and bool(labels & set(MERGED_AND_OPEN)))


def _resolver(roots, bd):
    memo = {}

    def resolve(ref, home):
        """-> "done" | "pending" | "unknown" (no store has it) | "unreadable" (a store could not say, and none had it)."""
        if ref not in memo:
            failed, verdict = False, None
            for root in [home] + [r for r in roots if r != home]:
                st, rec = _show(bd, root, ref)
                if st == "ok":
                    verdict = "done" if is_done(rec) else "pending"
                    break
                failed = failed or st == "error"
            memo[ref] = verdict or ("unreadable" if failed else "unknown")
        return memo[ref]

    return resolve


def _unhold(bd, root, bid, labels, c, log):
    """One `bd label remove` per label, then READ THE BEAD BACK: a label counts as gone only if the read shows it gone."""
    for lab in labels:
        r = bd(root, ["label", "remove", bid, lab])
        if r is None or r[0] != 0:
            log("  [%s] %s: bd label remove %s FAILED (rc=%s)" % (root, bid, lab, "none" if r is None else r[0]))
    st, rec = _show(bd, root, bid)
    left = list(labels) if st != "ok" else [x for x in labels if x in _labels(rec)]
    gone = [x for x in labels if x not in left]
    c["labels_removed"] += len(gone)
    c["unheld"] += bool(gone)
    c["unhold_failed"] += bool(left)
    if left:
        log("  [%s] %s: %s still on the bead after the removal (or the read-back failed)" % (root, bid, ", ".join(left)))
    if gone:
        n = bd(root, ["comment", bid, "ga-btu250l (regra 3): tirei %s: a bloqueadora citada ja foi entregue (fechada, ou "
                                      "mergeada e ainda aberta: gate:passed + delivery:*). A bead so volta para a fila se "
                                      "nada mais a segura." % ", ".join(gone)])
        if n is None or n[0] != 0:
            log("  [%s] %s: labels removed, but the explanatory comment did not land" % (root, bid))


def _room(c, max_fixes):
    return c["unheld"] + c["unhold_failed"] + c["closed"] + c["close_failed"] < max_fixes


def _blockers(root, bd, resolve, c, ctl):
    rows = _list(bd, root, ["--status", HOLDABLE])
    if rows is None:
        c["lists_unreadable"] += 1
        ctl["log"]("  [%s] open-bead listing FAILED or unreadable — blocker labels not looked at (counted)" % root)
        return
    for b in rows:
        bid = _text(b, "id")
        held = [(lab, m.group("ref")) for lab in _labels(b) for m in [_BLOCKER.match(lab)] if m]
        if not bid or not held:
            continue
        c["held"] += 1
        stale = []
        for lab, ref in held:
            verdict = "unknown" if ref == bid else resolve(ref, root)       # a bead cannot wait for itself
            c["refs_" + verdict] += 1
            if verdict == "done":
                stale.append(lab)
            elif verdict == "unreadable":
                ctl["unreadable_ids"].append(bid)
        if not stale:
            continue
        ctl["todo_ids"].append(bid)
        if not ctl["apply"]:
            continue
        if ctl["dry_run"]:
            c["would_unhold"] += 1
            ctl["log"]("DRY_RUN: would take %s off %s" % (", ".join(stale), bid))
        elif not _room(c, ctl["max_fixes"]):
            c["deferred"] += 1
        else:
            _unhold(bd, root, bid, stale, c, ctl["log"])


def _proof(bead):
    """A CLOSED slice delivered its work: gate:passed or story:done, or it is a split mother that was itself closed."""
    labels = _labels(bead)
    return any(x in labels for x in SLICE_PROOF) or SHELL in labels


def _close(bd, root, mid, kids, c, log):
    ids = ", ".join(_text(k, "id") for k in kids[:8]) + (" ..." if len(kids) > 8 else "")
    r = bd(root, ["close", mid, "--reason", "ga-btu250l (regra 6): casca story:epic-split sem pendencia; as %d fatias estao "
                                              "fechadas e entregues (%s)." % (len(kids), ids)])
    # vazio → n/a (the mother exists); falhou/ilegível → counted as failed: only a read-back that shows "closed" counts, whatever bd's rc said
    st, rec = _show(bd, root, mid)
    if st != "ok" or _text(rec, "status") != "closed":
        c["close_failed"] += 1
        log("  [%s] %s: the read-back does not show closed (bd close rc=%s)" % (root, mid, "none" if r is None else r[0]))
    else:
        c["closed"] += 1
        log("  [%s] %s: split mother closed (%d slices delivered)" % (root, mid, len(kids)))


def _shells(root, bd, c, ctl):
    rows = _list(bd, root, ["--label", SHELL, "--status", "open"])
    if rows is None:
        c["lists_unreadable"] += 1
        ctl["log"]("  [%s] split-mother listing FAILED or unreadable — mothers not looked at (counted)" % root)
        return
    for m in rows:
        mid = _text(m, "id")
        if not mid:
            continue
        c["shells"] += 1
        if SHELL not in _labels(m):         # listed by this label, yet the record does not show it: garbled, not a mother
            c["shells_unreadable"] += 1
            ctl["unreadable_ids"].append(mid)
        # vazio → not owned; ilegível (any truthy value, even a non-string) → owned: the inert answer
        elif m.get("assignee"):
            c["shells_owned"] += 1
        elif park_labels.any_labeled(_labels(m), WAITING):
            c["shells_waiting"] += 1
        else:
            kids = _list(bd, root, ["--parent", mid, "--status", EVERY_STATUS])
            if kids is None:
                c["shells_unreadable"] += 1
                ctl["unreadable_ids"].append(mid)
            elif not kids:
                c["shells_no_slices"] += 1
            elif any(_text(k, "status") != "closed" for k in kids):
                c["shells_pending"] += 1
            elif not all(_proof(k) for k in kids):
                c["shells_unproven"] += 1
            else:
                ctl["todo_ids"].append(mid)
                if not ctl["apply"]:
                    continue
                if ctl["dry_run"]:
                    c["would_close"] += 1
                    ctl["log"]("DRY_RUN: would close split mother %s (%d slices delivered)" % (mid, len(kids)))
                elif not _room(c, ctl["max_fixes"]):
                    c["deferred"] += 1
                else:
                    _close(bd, root, mid, kids, c, ctl["log"])


def sweep(rig_roots, bd, dry_run=False, log=None, max_fixes=DEFAULT_MAX_FIXES, apply=True):
    """One pass over every store. Returns the counters dict; apply=False is the audit form (classify only, never write)."""
    roots = [r.strip() for r in rig_roots if r.strip()]
    c = dict.fromkeys(_COUNTERS, 0)
    ctl = {"log": log or (lambda m: None), "dry_run": dry_run, "apply": apply, "max_fixes": max_fixes,
           "todo_ids": [], "unreadable_ids": []}
    resolve = _resolver(roots, bd)
    for root in roots:
        c["stores"] += 1
        _blockers(root, bd, resolve, c, ctl)
        _shells(root, bd, c, ctl)
    c["todo_ids"], c["unreadable_ids"] = ctl["todo_ids"], ctl["unreadable_ids"]
    return c


def summary_line(c):
    return ("relacoes: stores=%d lists_unreadable=%d | blockers: held=%d done=%d pending=%d unknown=%d unreadable=%d "
            "unheld=%d labels_removed=%d would=%d failed=%d | shells: open=%d owned=%d waiting=%d no_slices=%d "
            "pending=%d unproven=%d unreadable=%d closed=%d would=%d failed=%d | deferred=%d" % (
                c["stores"], c["lists_unreadable"], c["held"], c["refs_done"], c["refs_pending"], c["refs_unknown"],
                c["refs_unreadable"], c["unheld"], c["labels_removed"], c["would_unhold"], c["unhold_failed"],
                c["shells"], c["shells_owned"], c["shells_waiting"], c["shells_no_slices"], c["shells_pending"],
                c["shells_unproven"], c["shells_unreadable"], c["closed"], c["would_close"], c["close_failed"],
                c["deferred"]))


def real_bd(root, args, bd_bin=None):
    """The production adapter: (rc, stdout), or None when bd could not be run at all (missing, timeout)."""
    try:
        p = subprocess.run([bd_bin or os.environ.get("BD_BIN", "bd"), "-C", root] + list(args),
                           capture_output=True, text=True, timeout=BD_TIMEOUT)
    except Exception:
        return None
    return p.returncode, p.stdout


def _main(argv):
    if not argv or argv[0] != "--audit":
        print(__doc__)
        return 2
    roots = argv[1:] or [r for r in os.environ.get(
        "ARC_RIG_ROOTS",
        "/Users/athos/gt/.gascity-gastown-hq:/Users/athos/gt/whatsapp_automation:/Users/athos/gt/property_scrapers",
    ).split(":") if r]
    c = sweep(roots, real_bd, log=print, apply=False)
    print(summary_line(c))
    print("AUDIT to_do=%d unreadable=%d lists_unreadable=%d" % (
        len(c["todo_ids"]), len(c["unreadable_ids"]), c["lists_unreadable"]))
    for bid in c["todo_ids"]:
        print("  would act on: %s" % bid)
    for bid in c["unreadable_ids"]:
        print("  could not verify: %s" % bid)
    return 0 if not (c["todo_ids"] or c["unreadable_ids"] or c["lists_unreadable"]) else 1


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
