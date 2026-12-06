#!/usr/bin/env python3
"""
imparavel-check — O teste FALSIFICÁVEL de "está imparável?".

Athos não roda código. Quando ele pergunta "está imparável?", o Mayor roda ISTO
e traz o veredito honesto. Este script NÃO dá opinião — mede a definição:

  IMPARÁVEL (def. A — a única atingível) =
    (1) NENHUMA bead GENUINAMENTE CONSTRUÍVEL da fila do Pilot está parada em silêncio.
        "Fila do Pilot" = pilot-dispatchable.json (~/.gc/pilot-dispatchable.json).
        "Genuinamente construível" = na fila do Pilot SEM label de bloqueio
        (gate:needs-human, story:needs-human, on-device, story:needs-device, blocked,
        story:blocked — esses são PARKED, não falha silenciosa) E que NÃO esteja
        JÁ CONSTRUÍDA / no pipeline do gate (bead com quality-gate-marker aberto
        apontando pra ela, ou label gate:* de ciclo-de-vida) — essa é responsabilidade
        do GATE (check 2), não uma falha silenciosa de dispatch do Pilot.
        Uma construível sem story:in-flight, sem hold legítimo, com pilot vivo = FALHA
        — EXCEÇÃO (ga-wmrr): se o POOL está saturado (0 slots livres em TODAS as
        lanes small/big, lido do log do Pilot), a fila normal atrás de capacidade
        cheia NÃO é FALHA (só falta vaga, não houve skip de dispatch).
    (2) O gate não está travado em silêncio
        (se há marker queued/dispatching, tem que haver progresso: um merge
         recente OU um reviewer vivo. needs-rebase/error = PARKED, não é stall.)
    (3) O pilot (dispatcher) está vivo.
    (4) O Dolt responde.

  Princípio: na dúvida, FLAGA (nunca um ✅ falso). Melhor apontar um não-problema
  que esconder um stall real. Saída: relatório em PT + 'VEREDITO: ...' + exit 0/1/2.

  NOTA CRÍTICA: labels são lidos via `bd show` (plain text), NUNCA com --json.
  `bd show --json` retorna vazio/quebrado neste ambiente — uso plain text + grep LABELS:.
"""
import json, os, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import park_labels

# ga-26us5: reuse the SAME delivery-stall threshold throughput-stall-watchdog.py uses
# (DELIVERY_STALL_HOURS) so this check's "building now" count and the watchdog's
# delivery-stall alarm can never drift apart and disagree — the recurring
# error-and-empty-must-not-produce-the-same-value class, applied to this file itself.
# The watchdog's filename has a hyphen so it isn't a valid module name for a plain
# `import` — load by path, same technique test_production_stall_watchdog.py already
# uses for its hyphenated sibling. A load failure falls back to the watchdog's own
# documented default (3h) and is surfaced as a warning — never a silent guess.
import importlib.util as _importlib_util
_TSW_LOAD_WARN = None
try:
    _tsw_spec = _importlib_util.spec_from_file_location(
        "throughput_stall_watchdog",
        os.path.join(os.path.dirname(os.path.abspath(__file__)), "throughput-stall-watchdog.py"))
    _tsw = _importlib_util.module_from_spec(_tsw_spec)
    _tsw_spec.loader.exec_module(_tsw)
    DELIVERY_STALL_HOURS = _tsw.DELIVERY_STALL_HOURS
except Exception as _tsw_exc:
    DELIVERY_STALL_HOURS = float(os.environ.get("TSW_DELIVERY_STALL_HOURS", "3"))
    _TSW_LOAD_WARN = ("não consegui importar DELIVERY_STALL_HOURS de throughput-stall-watchdog.py"
                       " (%s) — usando default %.0fh, pode divergir" % (str(_tsw_exc)[:80], DELIVERY_STALL_HOURS))

CITY = os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq")
RIGS = [("HQ", CITY),
        ("WA", "/Users/athos/gt/whatsapp_automation"),
        ("PS", "/Users/athos/gt/property_scrapers")]
DISPATCH_LOG = os.path.join(CITY, ".gc/logs/quality-gate-dispatcher.log")
PILOT_LOG = os.path.join(CITY, ".gc/logs/pilot-dispatcher.log")
BD = os.environ.get("BD_BIN", "bd")
GC = os.environ.get("GC_BIN", "gc")
DISPATCHABLE_JSON = os.path.expanduser("~/.gc/pilot-dispatchable.json")

STARVE_MIN = int(os.environ.get("IMP_STARVE_MIN", "20"))
HELD_LOOP_MAX = int(os.environ.get("IMP_HELD_LOOP_MAX", "5"))
GATE_STALL_MIN = int(os.environ.get("IMP_GATE_STALL_MIN", "165"))
PILOT_DEAD_MIN = int(os.environ.get("IMP_PILOT_DEAD_MIN", "20"))
MAX_CLASSIFY = int(os.environ.get("IMP_MAX_CLASSIFY", "40"))  # cap to avoid hanging
# ga-zkxdw attempt 4: cap on how long a genuinely in-flight sweep may downgrade
# a FAIL to a WARN — past this, a hung sweep must escalate, not wait forever.
SWEEP_IN_FLIGHT_BUDGET_MIN = int(os.environ.get("IMP_SWEEP_BUDGET_MIN", "15"))
# ga-in9ebr: pilot-dispatcher.sh logs this marker in a sweep that dispatched NOTHING only because
# every candidate it tried was queued behind full worker capacity (wa-worker/ps-worker session caps,
# or the combined ga-jezvn cap). The sweep-complete line only carries LANE slots, so without the
# marker a busy worker pool is indistinguishable from a silent stall (and, before ga-in9ebr, the
# Pilot hid it by marking those beads falsely in-flight).
POOL_SATURATED_MARK = "ga-in9ebr: POOL-SATURATED sweep"

# Labels that mark a bead as NOT auto-dispatchable right now (not a silent stall).
# A bead carrying ANY of these is parked for a real reason — the Pilot correctly
# won't auto-dispatch it, so it is NOT a "buildable bead silently stuck".
#
# ga-hzt8s: sourced from the canonical park_labels.py vocabulary (shared with
# approved-state-reconciler.py + throughput-stall-watchdog.py) so this list
# can't drift out of sync with the other two the way it did before. "status"
# is imparavel-specific (a synthetic label _bd_show_labels_text() derives from
# the bead's STATUS header, not a real bead label) and stays local.
PARKING_LABELS = tuple(park_labels.PARK_LABELS) + ("status",)

# ga-k5gl8hd: a bead with this label belongs to the Kimi lane (ga-do1ixn.3), NOT to the Pilot's normal
# loop: _pilot_kimi_lane_pass takes every one of them out of both lanes before dispatch and sends at most
# ONE per sweep to the kimi-worker-remote, with the lane open; with the lane closed (no .gc/kimi-lane.on),
# the slot busy, a triage hold, another rig or the attempts spent, it WAITS on purpose. pilot-dispatchable.json
# is written BEFORE that pass, so such a bead is in the snapshot and, without this, read as "buildable and
# silently stuck" — a false ❌ on a lane that is working as designed. Exact match, like the dispatcher's own
# index("lane:kimi"): lane:kimi-not and the like are NOT the Kimi lane (and not in PARKING_LABELS' prefix rule).
KIMI_LANE_LABEL = "lane:kimi"

NOW = time.time()


def _sh(args, timeout=20):
    try:
        # ga-30xi3: errors="replace" — `gc session list`'s table form truncates
        # titles to fit column width, and a cut mid multi-byte UTF-8 char makes
        # stdout invalid UTF-8. text=True decodes INSIDE subprocess.run, so a
        # strict (default) decode raises UnicodeDecodeError there — caught below
        # exactly like a real command failure, collapsing "one line had a bad
        # byte" into the same None a dead command produces. A diagnostic read
        # must never fail closed into "tudo quieto".
        return subprocess.run(args, capture_output=True, text=True, errors="replace", timeout=timeout)
    except Exception:
        return None


def _bd_json(root, label, status="open", include_infra=False):
    """Returns (list_or_None, ok). ok=False on read error (→ flag, never false-pass).

    include_infra (ga-vm20x, Mayor 07/08): pass True for gate-marker/-run
    labels — those beads are born --ephemeral (INFRA), hidden from `bd list`
    by default under bd 1.1.0. Defaults False so non-gate callers (e.g.
    story:approved, never ephemeral) keep their existing query shape."""
    args = [BD, "-C", root, "list", "-l", label, "--status", status, "--json", "-n", "200"]
    if include_infra:
        args.append("--include-infra")
    r = _sh(args)
    if r is None or r.returncode != 0:
        return None, False
    try:
        d = json.loads(r.stdout or "[]")
        return (d if isinstance(d, list) else d.get("issues", d.get("beads", []))), True
    except Exception:
        return None, False


def _age_min(iso):
    """Minutes since an ISO timestamp; None if unparseable (→ caller treats conservatively)."""
    if not iso:
        return None
    s = str(iso).strip().replace("Z", "+00:00")
    try:
        import datetime
        dt = datetime.datetime.fromisoformat(s)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return max(0.0, (NOW - dt.timestamp()) / 60.0)
    except Exception:
        return None


def _labels(b):
    l = b.get("labels", []) or []
    return l if isinstance(l, list) else []


def _load_routes(city=None):
    """Parse the canonical prefix->path map from .beads/routes.jsonl (paths in
    that file are relative to CITY — e.g. {"prefix":"lx","path":"../lexbh"} —
    not to .beads/ itself). Returns {prefix: abs_path}; {} on ANY read/parse
    error, including a missing file (fail-open: _root_for_bead then falls back
    to its hardcoded wa-/ps-/ga- list below, never crashes the whole check).
    A single malformed line is skipped, not fatal to the rest of the file."""
    city = city or CITY
    routes = {}
    try:
        with open(os.path.join(city, ".beads", "routes.jsonl")) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                    prefix, rel = entry.get("prefix"), entry.get("path")
                    if prefix and rel:
                        routes[prefix] = os.path.normpath(os.path.join(city, rel))
                except Exception:
                    continue
    except Exception:
        return {}
    return routes


# Loaded once at import — routes.jsonl is runtime-maintained state, not source,
# same "read once, treat as static config" convention PARKING_LABELS uses above.
_ROUTES = _load_routes()


def _root_for_bead(bead_id, store=None):
    """Return (root_path, rig_name) for a bead: by store field, then by id
    prefix via the canonical .beads/routes.jsonl map (_ROUTES), then by the
    fixed wa-/ps-/ga- list as a last-resort fallback (routes.jsonl missing or
    unreadable).

    Returns (None, None) — NEVER a guessed HQ — when the prefix matches none
    of the above. Before ga-n47qo, any unrecognized prefix (lx-, gt-, ma-,
    dc-, ...) silently fell through to `return CITY, "HQ"`; the subsequent
    `bd -C <HQ> show <id>` then failed (the bead lives in a different store)
    and got misreported as an indistinguishable generic read error — see the
    dedicated no_route bucket in check_approved()/main(), which reports this
    case with its own honest message instead."""
    if store == "whatsapp_automation":
        return "/Users/athos/gt/whatsapp_automation", "WA"
    if store == "property_scrapers":
        return "/Users/athos/gt/property_scrapers", "PS"
    if store == "hq":
        return CITY, "HQ"
    prefix = (bead_id or "").split("-", 1)[0]
    if prefix in _ROUTES:
        root = _ROUTES[prefix]
        return root, ("HQ" if root == CITY else prefix.upper())
    # Fallback (routes.jsonl missing/unreadable): the previously-hardcoded set.
    if bead_id.startswith("wa-"):
        return "/Users/athos/gt/whatsapp_automation", "WA"
    if bead_id.startswith("ps-"):
        return "/Users/athos/gt/property_scrapers", "PS"
    if bead_id.startswith("ga-"):
        return CITY, "HQ"
    return None, None


def _bd_show_labels_text(root, bead_id):
    """Get labels list from `bd show` plain-text output. NEVER uses --json (broken).
    Returns list of label strings, [] if none, or None on read error.
    ALSO synthesizes a 'status:deferred'/'status:blocked' parking label from the bead's
    STATUS — the Pilot won't dispatch a DEFERRED/BLOCKED bead, and status is NOT a label
    (it lives in the header line '... [● P2 · DEFERRED]'), so the check must read it too."""
    r = _sh([BD, "-C", root, "show", bead_id], timeout=15)
    if r is None or r.returncode != 0:
        return None
    labels = []
    upper = r.stdout.upper()
    if "· DEFERRED]" in upper or " DEFERRED]" in upper:
        labels.append("status:deferred")
    if "· BLOCKED]" in upper or " BLOCKED]" in upper:
        labels.append("status:blocked")
    for line in r.stdout.splitlines():
        stripped = line.strip()
        if stripped.startswith("LABELS:"):
            raw = stripped.split("LABELS:", 1)[1].strip()
            labels.extend(l.strip() for l in raw.split(",") if l.strip())
            break
    return labels


def _label_matches(label, base):
    """A label matches a base if it is the base exactly, or a colon-suffixed
    (gate:needs-human:on-device) or dash-suffixed (needs:rehome-property) variant.
    Delegates to the canonical matcher (ga-hzt8s) — kept as a local name since
    every call site in this file already uses it."""
    return park_labels.label_matches(label, base)


def _label_is_parking(label):
    """Returns True if this label means the bead is not auto-dispatchable right now."""
    return any(_label_matches(label, park) for park in PARKING_LABELS)


def _label_is_gate_inflight(label):
    """Returns True if this label means the bead is ALREADY BUILT and in the
    quality-gate pipeline (reviewing / needs-rebase / error / passed / merging /
    queued / dispatching / fix-attempt / …) — i.e. downstream of the Pilot's dispatch,
    NOT a silent buildable stall. That is the GATE's domain (check_gate), so the
    buildable-queue verdict must not double-count it as a Pilot dispatch failure.

    EXCEPTION — gate:needs-fix: the gate bounced the bead back for a code fix, so it
    is a fresh dispatch candidate again (mirrors the Pilot's _filter_built carve-out).
    The caller gates the label path on `bounced` so gate:needs-fix stays eligible to
    be flagged when there is NO active gate run (no open marker) holding it.
    gate:needs-human is handled by PARKING_LABELS above; excluded here defensively.

    EXCEPTION — gate:priority (ga-paum19s): an operator flag the Mayor sets by hand to move a bead
    up the gate queue, no state of the gate (exact name, mirrors the Pilot's _filter_built carve-out).
    A bead that carries only it shows no sign of being in the gate, so it is judged like any other
    buildable bead: read as "in the gate" it hid a stall of exactly the beads the Mayor wants served first."""
    if not (label == "gate" or label.startswith("gate:")):
        return False
    if _label_matches(label, "gate:needs-fix") or _label_matches(label, "gate:needs-human"):
        return False
    if label == "gate:priority":
        return False
    return True


def _gate_source_beads():
    """Set of bead ids that have an OPEN quality-gate-marker (label source-bead:<id>).
    Such a bead is already built and in the gate pipeline — the gate owns it now
    (whether the gate is progressing is check_gate's job), so it is NOT a silent
    Pilot-dispatch stall. Read once per run; returns an EMPTY set on any read error
    so a Dolt hiccup never SUPPRESSES a real stall (fail-open toward flagging)."""
    ids = set()
    markers, ok = _bd_json(CITY, "type:quality-gate-marker", include_infra=True)
    if not ok or not markers:
        return ids
    for m in markers:
        for l in _labels(m):
            s = str(l)
            if s.startswith("source-bead:"):
                bid = s.split("source-bead:", 1)[1].strip()
                if bid:
                    ids.add(bid)
    return ids


def classify_bead(bead_id, labels, gate_source_beads, held_loop_max=HELD_LOOP_MAX):
    """PURE classifier (no I/O — unit-testable). Given a bead's LIVE labels + the set
    of in-gate source-bead ids, return (kind, reason) where kind is one of:
      'parked'  — not a silent stall (parking label, OR already-built/in-gate).
      'flowing' — story:in-flight (building now).
      'held'    — pilot:held-until:* within the loop budget (legit temporary defer).
      'stuck'   — genuinely buildable, not flowing/held → a silent stall (reason set
                  to 'held-loop:Nx' when a held bead exceeded the re-hold budget).
    Precedence: parking-label > active-gate-marker > in-gate-label(non-needs-fix) >
    in-flight > lane:kimi > held > stuck.

    lane:kimi (ga-k5gl8hd) → ('parked', 'kimi-lane'), whether the lane is open or closed: the Kimi pass
    owns the bead and its waiting is on purpose (a Kimi pass FAULT is the Pilot's own pilot_sweep /
    NONQUEUE_FAILS to report, not a silent stall of this queue). It sits AFTER in-flight on purpose: a
    lane:kimi bead the Kimi worker is building now is 'flowing' and keeps the delivery-stall age check
    (classify_in_flight) — only the one that WAITS is parked. It sits BEFORE the held rule so a
    lane:kimi bead can never fall into 'stuck' through it (held-loop), as the normal loop that
    evaluates the hold never sees a lane:kimi bead."""
    if any(_label_is_parking(l) for l in labels):
        return ("parked", "label")
    # An ACTIVE gate marker names it → the gate owns it (gate-stall = check_gate's job),
    # regardless of gate:needs-fix (a re-queued fix-attempt is still in the gate now).
    if bead_id in gate_source_beads:
        return ("parked", "in-gate")
    # No active marker: a gate:* lifecycle label still means already-built/in-gate,
    # UNLESS the gate bounced it back for a fix (needs-fix ⇒ re-dispatchable candidate).
    bounced = any(_label_matches(l, "gate:needs-fix") for l in labels)
    if not bounced and any(_label_is_gate_inflight(l) for l in labels):
        return ("parked", "in-gate")
    if "story:in-flight" in labels:
        return ("flowing", "")
    if KIMI_LANE_LABEL in labels:
        return ("parked", "kimi-lane")
    held = [l for l in labels if l.startswith("pilot:held-until:")]
    if held:
        if len(held) > held_loop_max:
            return ("stuck", "held-loop:%dx" % len(held))
        return ("held", "")
    return ("stuck", "")


def classify_in_flight(age_min, stall_min):
    """PURE classifier (no I/O — unit-testable). A story:in-flight bead only counts
    as 'building' while it shows real recent progress: age_min (minutes since
    updated_at, None if unparseable) within stall_min of now. Beyond that window —
    or when age can't be determined at all — it is 'delivery-stalled': the same
    threshold throughput-stall-watchdog's DELIVERY_STALL_HOURS uses, so the two
    checks can't drift apart and disagree (ga-26us5). Unknown age is treated as
    stalled, never building — an unverifiable timestamp must never stand in for
    confirmed progress (same class this whole file exists to catch)."""
    if age_min is not None and age_min <= stall_min:
        return "building"
    return "delivery-stalled"


# ── CHECK 1: pilot dispatchable queue ────────────────────────────────────────
def check_approved():
    """
    Primary path: reads pilot-dispatchable.json and classifies each bead by real labels
    via `bd show` (plain text). Falls back to story:approved if snapshot is missing/stale.

    Returns dict with keys:
      total, parked_count, buildable_count, flowing_count, held_count,
      stuck (list of {id, rig, title}), read_err (list of bead ids),
      warns (list of warning strings), from_dispatchable (bool), snap_age_min,
      _ok_reasons (fallback only), _total_approved (fallback only)
    """
    warns = []

    # --- load pilot-dispatchable.json ---
    items = None
    snap_age_min = None
    try:
        with open(DISPATCHABLE_JSON) as f:
            snap = json.load(f)
        gen_at = snap.get("generated_at", "")
        ttl = int(snap.get("ttl_seconds", 600))
        snap_age_min = _age_min(gen_at)
        ttl_min = ttl * 2 / 60.0
        if snap_age_min is None or snap_age_min > ttl_min:
            warns.append(
                "snapshot dispatchable desatualizado (%.0fmin > ttl×2=%.0fmin) — usando story:approved como fallback"
                % (snap_age_min if snap_age_min is not None else 9999, ttl_min))
        else:
            items = snap.get("items", [])
    except FileNotFoundError:
        warns.append("~/.gc/pilot-dispatchable.json ausente — usando story:approved como fallback")
    except Exception as exc:
        warns.append("erro ao ler pilot-dispatchable.json (%s) — usando story:approved" % str(exc)[:80])

    if items is None:
        return _check_approved_fallback(warns)

    # --- classify each dispatchable bead (cap at MAX_CLASSIFY) ---
    # Read the in-gate set ONCE (beads with an open quality-gate-marker): an
    # already-built bead awaiting the gate must NEVER count as a silent Pilot stall.
    gate_source_beads = _gate_source_beads()
    parked, buildable, stuck = [], [], []
    flowing_count, held_count, in_gate_count, kimi_lane_count = 0, 0, 0, 0
    read_err = []
    no_route = []

    for item in items[:MAX_CLASSIFY]:
        bead_id = item.get("id", "")
        store = item.get("store", "")
        title = (item.get("title") or "")[:55]
        root, rig = _root_for_bead(bead_id, store)

        if root is None:
            no_route.append(bead_id)
            continue

        labels = _bd_show_labels_text(root, bead_id)
        if labels is None:
            read_err.append(bead_id)
            continue

        kind, reason = classify_bead(bead_id, labels, gate_source_beads)

        # PARKED: parking label OR already-built/in-gate → not a silent stall.
        if kind == "parked":
            parked.append({"id": bead_id, "title": title, "rig": rig, "reason": reason})
            if reason == "in-gate":
                in_gate_count += 1
            elif reason == "kimi-lane":
                kimi_lane_count += 1
            continue

        # GENUINELY BUILDABLE (everything not parked: flowing / held / stuck)
        buildable.append({"id": bead_id, "title": title, "rig": rig,
                          "flowing": kind == "flowing", "held": kind == "held"})
        if kind == "flowing":
            flowing_count += 1
        elif kind == "held":
            held_count += 1
        else:  # 'stuck' (plain, or held-loop — reason carries "held-loop:Nx")
            s = {"id": bead_id, "rig": rig, "title": title}
            lane_label = next((l.split(":", 1)[1] for l in labels if l.startswith("lane:")), None)
            if lane_label:
                s["lane"] = lane_label
            if reason:
                s["reason"] = reason
            stuck.append(s)

    return {
        "total": len(items),
        "parked_count": len(parked),
        "in_gate_count": in_gate_count,
        "kimi_lane_count": kimi_lane_count,
        "buildable_count": len(buildable),
        "flowing_count": flowing_count,
        "held_count": held_count,
        "stuck": stuck,
        "read_err": read_err,
        "no_route": no_route,
        "warns": warns,
        "from_dispatchable": True,
        "snap_age_min": snap_age_min,
    }


def _check_approved_fallback(inherited_warns):
    """Fallback: story:approved-only logic when pilot-dispatchable.json is unavailable."""
    stuck, total = [], 0
    ok_in_flight, ok_held, ok_mayor, ok_fresh, ok_in_gate, ok_kimi = 0, 0, 0, 0, 0, 0
    warns = list(inherited_warns)
    gate_source_beads = _gate_source_beads()

    for name, root in RIGS:
        beads, ok = _bd_json(root, "story:approved")
        if not ok:
            warns.append("não consegui ler story:approved de: %s (Dolt/bd)" % name)
            continue
        for b in beads:
            total += 1
            labs = _labels(b)
            ls = " ".join(labs)
            asg = (b.get("assignee") or "")
            if "story:in-flight" in labs:
                ok_in_flight += 1; continue
            # ga-k5gl8hd: same rule as classify_bead — the Kimi pass owns a waiting lane:kimi bead,
            # so the Pilot's normal loop never touches it; it must not age into a false "stuck" here.
            if KIMI_LANE_LABEL in labs:
                ok_kimi += 1; continue
            if any(l.startswith("pilot:held-until") for l in labs):
                ok_held += 1; continue
            if asg == "mayor":
                ok_mayor += 1; continue
            if any(r in ls for r in ("story:needs-device", "story:needs-human", "story:blocked")):
                continue
            # already-built / in the gate pipeline → the gate owns it, not a silent
            # Pilot stall (open marker is authoritative; gate:* label unless needs-fix).
            if b.get("id") in gate_source_beads:
                ok_in_gate += 1; continue
            if (not any(_label_matches(l, "gate:needs-fix") for l in labs)
                    and any(_label_is_gate_inflight(l) for l in labs)):
                ok_in_gate += 1; continue
            held = [l for l in labs if l.startswith("pilot:held-until:")]
            if held:
                if len(held) > HELD_LOOP_MAX:
                    stuck.append({"rig": name, "id": b.get("id"),
                                  "title": (b.get("title", "") or "")[:55],
                                  "reason": "held-loop:%dx" % len(held)})
                    continue
                future = False
                for l in held:
                    try:
                        if float(l.rsplit(":", 1)[1]) > NOW:
                            future = True; break
                    except Exception:
                        pass
                if future:
                    ok_held += 1; continue
            age = _age_min(b.get("updated_at"))
            if age is not None and age <= STARVE_MIN:
                ok_fresh += 1; continue
            stuck.append({"rig": name, "id": b.get("id"),
                          "title": (b.get("title", "") or "")[:55],
                          "reason": ("%dmin" % round(age)) if age is not None else "idade?"})

    return {
        "total": total,
        "parked_count": ok_held + ok_mayor + ok_in_gate + ok_kimi,
        "in_gate_count": ok_in_gate,
        "kimi_lane_count": ok_kimi,
        "buildable_count": total - len(stuck) - ok_in_flight,
        "flowing_count": ok_in_flight,
        "held_count": ok_held,
        "stuck": stuck,
        "read_err": [],  # already surfaced in warns
        "warns": warns,
        "from_dispatchable": False,
        "snap_age_min": None,
        "_ok_reasons": {"in-flight": ok_in_flight, "held": ok_held,
                        "mayor": ok_mayor, "fresh": ok_fresh, "in-gate": ok_in_gate,
                        "kimi-lane": ok_kimi},
        "_total_approved": total,
    }


# ── CHECK 2: gate silently stalled ───────────────────────────────────────────
def check_gate():
    markers, ok = _bd_json(CITY, "type:quality-gate-marker", include_infra=True)
    if not ok:
        return {"read_err": True}
    active, parked, oldest_active_min = [], [], None
    for m in markers:
        ls = " ".join(_labels(m))
        if "gate-status:queued" in ls or "gate-status:dispatching" in ls:
            active.append(m.get("id"))
            age = _age_min(m.get("updated_at"))
            if age is not None and (oldest_active_min is None or age > oldest_active_min):
                oldest_active_min = age
        elif "gate-status:needs-rebase" in ls or "gate-status:error" in ls:
            parked.append(m.get("id"))
    # last Gate PASSED
    last_pass_min = None
    r = _sh(["tail", "-n", "4000", DISPATCH_LOG])
    if r and r.stdout:
        import re
        for line in reversed(r.stdout.splitlines()):
            if "Gate PASSED:" in line:
                mt = re.match(r"\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]", line)
                if mt:
                    try:
                        import datetime
                        dt = datetime.datetime.strptime(mt.group(1), "%Y-%m-%d %H:%M:%S")
                        last_pass_min = max(0.0, (NOW - dt.timestamp()) / 60.0)
                    except Exception:
                        pass
                break
    # live gate-reviewer?
    rv = _sh([GC, "session", "list"])
    reviewer_alive = bool(rv and rv.stdout and
                          any("gate-reviewer" in ln and ("active" in ln or "awake" in ln)
                              for ln in rv.stdout.splitlines()))
    stalled_by_age = (oldest_active_min is not None and oldest_active_min > GATE_STALL_MIN
                      and not reviewer_alive)
    stalled_by_silence = (len(active) > 0
                          and (last_pass_min is None or last_pass_min > GATE_STALL_MIN)
                          and not reviewer_alive)
    return {"active": active, "parked": parked, "last_pass_min": last_pass_min,
            "reviewer_alive": reviewer_alive, "oldest_active_min": oldest_active_min,
            "stalled": stalled_by_age or stalled_by_silence,
            "stall_reason": ("marker preso há %dmin (reviewer pode estar congelado)" % oldest_active_min
                             if stalled_by_age else
                             "0 merge na janela + nenhum reviewer vivo" if stalled_by_silence else "")}


# ── CHECK 3 & 4: pilot + dolt liveness ───────────────────────────────────────
def _read_pilot_log_tail():
    """The ONE place a verdict touches PILOT_LOG's tail for sweep-segmentation
    purposes. Returns the list of lines (most recent ~500), or None if
    unreadable. main() calls this EXACTLY ONCE per run and threads the SAME
    immutable snapshot into _current_sweep_lines()/_pilot_slots()/
    _pilot_candidates()/_sweep_in_flight() below — none of them may read
    PILOT_LOG on their own.

    GATE-FEEDBACK on ga-zkxdw attempt 2 (reviewer FAIL, 2026-08-03): before this
    seam existed, _pilot_slots() and _pilot_candidates() each called
    _current_sweep_lines() independently, and _sweep_in_flight() did its own
    third independent tail — three live reads of an actively-appended file. If
    a new sweep started between reads, the three signals could each describe a
    DIFFERENT sweep and get silently combined into one verdict — the docstring
    on the old _current_sweep_lines() claimed "both read the SAME segment", but
    "shared" only meant the same *algorithm* ran twice, not the same *snapshot*.
    Same root mistake as attempt 1 (joining two readings by proximity instead of
    by a shared snapshot of one event), one level up. A veredito must be
    computed over a single immutable snapshot; splitting the read from the
    parse (this function vs. the pure functions below) is what makes that
    checkable — see the selftest's instrumentation + mutant-content tests."""
    r = _sh(["tail", "-n", "500", PILOT_LOG])
    if not (r and r.stdout):
        return None
    return r.stdout.splitlines()


def _current_sweep_lines(lines):
    """Given the shared PILOT_LOG snapshot `lines` (see _read_pilot_log_tail —
    read ONCE per verdict, passed in here, never re-fetched), return only the
    lines belonging to the most recent sweep, bounded by the last '=== Pilot
    sweep start' marker. Returns None if `lines` is None, or no start marker is
    visible — a rotated log, or the current sweep has already produced more
    than the tail window's worth of lines before reaching the point being read
    — rather than guess from whatever happens to be in view.

    GATE-FEEDBACK on ga-zkxdw attempt 1: a backward scan with no boundary
    awareness paired the CURRENT sweep's 'Available slots' with an OLDER
    sweep's 'Candidates split' line whenever the current sweep hit the
    zero-candidates early exit — which logs 'Available slots' (unconditional,
    pilot-dispatcher.sh ~L3974) but then exits at ~L4491-4493 without ever
    reaching 'Candidates split' (~L4525). Two readings from different moments,
    joined by nothing but adjacency in the file."""
    if lines is None:
        return None
    for i in range(len(lines) - 1, -1, -1):
        if "=== Pilot sweep start" in lines[i]:
            return lines[i:]
    return None


def _pilot_slots(lines):
    """'Available slots: small=X  big=Y' from the CURRENT sweep only, within the
    shared PILOT_LOG snapshot `lines` (see _read_pilot_log_tail —
    _pilot_candidates()/_sweep_in_flight() must receive the SAME `lines` object
    for a given verdict, so this can never disagree with them about which sweep
    is "current"). Returns {'small': int, 'big': int}, or None if `lines` is
    None, no sweep boundary is visible, or this sweep hasn't reached that line
    yet. Caller must treat None as 'unknown' and fall back to the pre-ga-wmrr
    strict behavior — an unreadable signal must never SUPPRESS a real stall;
    only a POSITIVELY-confirmed 0/0 may downgrade one."""
    seg = _current_sweep_lines(lines)
    if seg is None:
        return None
    import re
    for line in seg:
        mt = re.search(r"Available slots:\s*small=(\d+)\s+big=(\d+)", line)
        if mt:
            return {"small": int(mt.group(1)), "big": int(mt.group(2))}
    return None


def _pilot_candidates(lines):
    """The CURRENT sweep's (within the shared PILOT_LOG snapshot `lines` — see
    _read_pilot_log_tail/_pilot_slots) own per-lane classification of its
    candidate scan (classify_lane: explicit lane:* label, then
    story.size_check==epic, then acceptance-criteria count, default small).
    Reused as-is rather than re-implementing that heuristic here (ga-zkxdw
    DEFEITO 1). Three-way result, not two:
      - 'Candidates split: small=N  big=M' present → {'small': N, 'big': M}.
      - absent, but 'No dispatchable candidates (Tier 1 or Tier 2).' present →
        {'small': 0, 'big': 0}. This is an EXPLICIT zero, not unknown: that
        early exit (pilot-dispatcher.sh ~L4491-4493) happens BEFORE the split
        log line, so its absence here means the sweep had zero candidates, not
        'hasn't gotten there yet'.
      - neither present (sweep still running past 'start', or no sweep boundary
        visible at all) → None = genuinely unknown.
    Caller must treat None the same fail-open way as _pilot_slots() — an
    unreadable signal must never SUPPRESS a real stall, only a
    positively-confirmed reading (a count OR the explicit-zero exit) may."""
    seg = _current_sweep_lines(lines)
    if seg is None:
        return None
    import re
    for line in seg:
        mt = re.search(r"Candidates split:\s*small=(\d+)\s+big=(\d+)", line)
        if mt:
            return {"small": int(mt.group(1)), "big": int(mt.group(2))}
    for line in seg:
        if "No dispatchable candidates (Tier 1 or Tier 2)." in line:
            return {"small": 0, "big": 0}
    return None


def _pool_saturated(slots, candidates):
    """PURE (no I/O — unit-testable). True when NO lane could possibly have
    dispatched anything this sweep — every lane is either out of free slots OR
    has zero candidates wanting it. A 'stuck' bead behind a pool saturated FOR
    ITS OWN LANE is healthy backpressure (ga-wmrr), not a silent stall.

    ga-zkxdw DEFEITO 1: the original check only looked at slots (small<=0 AND
    big<=0 GLOBALLY), so a bead stuck in a full lane read as a real failure
    whenever the OTHER lane had room — even though that room was the wrong
    shape for it (measured live: small=0/big=2 slots, 9 candidates all
    lane:small → false ❌). Mirrors the Pilot's OWN per-lane dispatch-eligibility
    test (pilot-dispatcher.sh: `[ small_slots -gt 0 ] && [ small_count -gt 0 ]`).

    candidates=None (log has no 'Candidates split' line yet) falls back to the
    original both-lanes-empty check — an unreadable signal must never SUPPRESS
    a real stall, so without per-lane demand data only the strictest, most
    conservative case downgrades."""
    if not slots:
        return False
    if candidates:
        lane_could_dispatch = ((slots["small"] > 0 and candidates["small"] > 0)
                               or (slots["big"] > 0 and candidates["big"] > 0))
        return not lane_could_dispatch
    return slots["small"] <= 0 and slots["big"] <= 0


def _pool_cap_saturated(lines):
    """PURE (no I/O — unit-testable). True iff the CURRENT sweep's own log segment (bounded by the
    last '=== Pilot sweep start', same shared snapshot as _pilot_slots()/_pilot_candidates()/
    _sweep_in_flight()) carries the Pilot's POOL-SATURATED marker — i.e. the sweep dispatched
    nothing only because every candidate it tried was queued behind full WORKER capacity. That is
    healthy backpressure, not a silent stall, whatever the LANE slots say (ga-in9ebr).

    Returns None when the segment is unreadable (no snapshot / no sweep-start marker visible):
    an unreadable signal must never SUPPRESS a real stall — only a positively-observed marker may
    (same fail-open convention as _pilot_slots()/_sweep_in_flight())."""
    seg = _current_sweep_lines(lines)
    if seg is None:
        return None
    return any(POOL_SATURATED_MARK in line for line in seg)


def _pool_cap_note(stuck):
    """ℹ️ note text for a _pool_cap_saturated()==True sweep (ga-in9ebr). Names the real cause —
    worker capacity, not lane slots — so the reader is not told slots are full when a lane is free."""
    ids = ", ".join("%s/%s" % (s["rig"], s["id"]) for s in stuck[:6])
    return ("pool de workers (wa-worker/ps-worker) no teto de sessões: neste sweep o Pilot enfileirou"
            " todos os candidatos atrás de capacidade de worker cheia (vaga de LANE livre não ajuda —"
            " falta worker, não lane) — %d construível(is) na fila aguardam um worker, NÃO é falha:"
            " %s" % (len(stuck), ids))


def _saturation_reason(slots, candidates):
    """Classifies WHY _pool_saturated(slots, candidates) is True, so diagnostic
    text can name the actual cause instead of collapsing three distinct causes
    into one claim (ga-zkxdw GATE-FEEDBACK, attempt 5): the two call sites that
    print when pool_saturated=True both said "slots cheios"/"saturado" even
    when Cenário A (small=0 big=2, all-small candidates) or the confirmed-
    zero-candidates fixture (small=2 big=0) had a lane plainly free — the
    printed slot numbers contradicted the prose right next to them.

    Delegates the True/False question to _pool_saturated() itself — never
    re-implements or diverges from it — so a reason can only ever be returned
    when _pool_saturated() agrees the pool IS saturated; this only adds an
    explanation on top. Returns None when not saturated (mirrors
    _pool_saturated exactly, including its `not slots` guard). Otherwise one of:
      'zero_candidates' — this sweep's own scan confirmed 0 candidates in BOTH
          lanes (Pilot's early-exit) — nothing is waiting, whatever slots show.
          Checked FIRST: if nothing is waiting, that explains 0-dispatch on its
          own regardless of what slots happen to read.
      'both_empty'      — both lanes literally have 0 free slots.
      'wrong_lane'      — some lane has a free slot, but this sweep's own
          candidates don't want it — the lane(s) with candidates have none
          free. Backpressure of shape, not capacity.
    """
    if not _pool_saturated(slots, candidates):
        return None
    if candidates and candidates["small"] == 0 and candidates["big"] == 0:
        return "zero_candidates"
    if slots["small"] <= 0 and slots["big"] <= 0:
        return "both_empty"
    return "wrong_lane"


def _starved_lanes(slots, candidates):
    """Names the lane(s) this sweep's own candidates want but have no free slot
    — the concrete fact behind a 'wrong_lane' _saturation_reason. Reads ONLY
    the same slots/candidates dicts _pool_saturated() already consulted — never
    a["stuck"]'s per-bead lane labels, a separate signal (pilot-dispatchable.json)
    that this bug's own history (the stale-snapshot GATE-FEEDBACK Fixture 1)
    already showed can disagree with what a live sweep just measured."""
    return "/".join(lane for lane in ("small", "big")
                    if candidates[lane] > 0 and slots[lane] <= 0) or "?"


def _lane_gap(slots, candidates):
    """PURE (no I/O — unit-testable). Per-lane demand-vs-capacity breakdown for
    THIS sweep, using ONLY the live (slots, candidates) pair _pool_saturated()
    already consults — never a["stuck"]'s per-bead lane labels (same staleness
    concern _starved_lanes' docstring documents: pilot-dispatchable.json can be
    up to snapshot-ttl stale and disagree with what THIS sweep just measured).

    ga-g9o5zm: _pool_saturated() is already lane-aware (ga-zkxdw DEFEITO 1) but
    is a single sweep-wide boolean — it goes False as soon as ANY lane could
    dispatch, even when that lane carries a tiny sliver of demand and another
    lane is carrying the overwhelming majority, fully starved (measured live:
    slots small=0/big=2, candidates small=44/big=1 — small is 44/45 ≈ 98% of
    demand and cannot move, but _pool_saturated()==False because big's 1
    candidate technically could). Treating that as an ordinary, fully-open
    stall overstates the alarm across the WHOLE stuck queue. This function
    exposes the per-lane split so the caller can tell 'open' (room AND
    demand — a real question mark if 0 dispatched) apart from 'starved'
    (demand, no room — healthy backpressure) instead of collapsing both into
    one sweep-wide flag.

    Returns None if slots or candidates is None/falsy (unknown — caller must
    not act on unknown, same fail-open convention as _pool_saturated).
    Otherwise {'open': [...], 'starved': [...], 'idle': [...]} partitioning
    ('small', 'big') by:
      open    — candidates[lane] > 0 and slots[lane] > 0.
      starved — candidates[lane] > 0 and slots[lane] <= 0.
      idle    — candidates[lane] <= 0 (nothing waiting in this lane)."""
    if not slots or not candidates:
        return None
    gap = {"open": [], "starved": [], "idle": []}
    for lane in ("small", "big"):
        if candidates[lane] <= 0:
            gap["idle"].append(lane)
        elif slots[lane] > 0:
            gap["open"].append(lane)
        else:
            gap["starved"].append(lane)
    return gap


def _mixed_lane_demand(slots, candidates):
    """PURE (no I/O — unit-testable). True when _pool_saturated(slots,
    candidates) is False (some lane COULD dispatch) but the demand is
    genuinely MIXED: at least one lane is 'open' (room+demand) AND at least
    one OTHER lane is 'starved' (demand, no room). This is the gap
    _pool_saturated()'s single sweep-wide boolean cannot express — see
    _lane_gap()'s docstring for the measured ga-g9o5zm incident this covers.
    False (not True) when _lane_gap() returns None (unknown slots/candidates)
    — fail-open, never downgrade on an unreadable signal."""
    gap = _lane_gap(slots, candidates)
    return bool(gap and gap["open"] and gap["starved"])


def _saturation_note(reason, slots, candidates, stuck):
    """Builds the pool_saturated ℹ️ note text for the given reason (see
    _saturation_reason) — shared by the inline note and the ✅ summary recap
    below so the two can never disagree (ga-zkxdw attempt 5 GATE-FEEDBACK: the
    two call sites used to hardcode "slots cheios"/"saturado" for ALL three
    causes). Caller must only pass a `reason` obtained from
    _saturation_reason(slots, candidates) — i.e. never None — the same
    pool_saturated-gates-slots-access convention already used at both call
    sites below."""
    ids = ", ".join("%s/%s" % (s["rig"], s["id"]) for s in stuck[:6])
    if reason == "zero_candidates":
        return ("o Pilot não viu candidato algum neste sweep (early-exit de zero"
                " candidatos; slots small=%d big=%d livres) — não há nada"
                " esperando; %d bead(s) do dispatchable podem estar"
                " desatualizados ou já tratados: %s"
                % (slots["small"], slots["big"], len(stuck), ids))
    if reason == "wrong_lane":
        return ("há vaga livre (small=%d big=%d), mas não na lane que este"
                " sweep pede: candidatos small=%d big=%d, sem vaga pra lane %s"
                " — backpressure de FORMA (demanda x capacidade no formato"
                " errado), não falta de capacidade. %d construível(is) na"
                " fila: %s"
                % (slots["small"], slots["big"], candidates["small"], candidates["big"],
                   _starved_lanes(slots, candidates), len(stuck), ids))
    # "both_empty"
    return ("pool cheio: nenhuma vaga em nenhuma lane (small=%d big=%d) — %d"
            " construível(is) normalmente na fila atrás de capacidade cheia,"
            " NÃO é falha: %s"
            % (slots["small"], slots["big"], len(stuck), ids))


def _saturation_summary(reason, slots, candidates):
    """Short phrase for the ✅ success-path recap (main(), 'elif notes:' branch)
    — same 3-way branch as _saturation_note(), terser. ga-zkxdw attempt 5
    GATE-FEEDBACK: this line said "Pool saturado (slots cheios)" unconditionally
    with NO numbers at all — even less checkable than the inline note it
    referred back to. Every branch below carries the numbers it claims. Same
    caller contract as _saturation_note(): `reason` must come from
    _saturation_reason(), never None."""
    if reason == "zero_candidates":
        return ("Zero candidatos neste sweep (slots small=%d big=%d livres)"
                % (slots["small"], slots["big"]))
    if reason == "wrong_lane":
        return ("Vaga na lane errada (slots small=%d big=%d, candidatos"
                " small=%d big=%d)"
                % (slots["small"], slots["big"], candidates["small"], candidates["big"]))
    return "Pool cheio (slots small=%d big=%d)" % (slots["small"], slots["big"])


def _mixed_lane_note(slots, candidates):
    """Builds the ⚠️ warn text for a _mixed_lane_demand()==True sweep (ga-g9o5zm).
    Names ONLY the lane-level facts from (slots, candidates) — the same live,
    same-sweep pair _pool_saturated()/_lane_gap() already consult — never
    a["stuck"]'s per-bead lane labels (staleness risk, see _starved_lanes).
    Caller must only pass a (slots, candidates) pair for which
    _mixed_lane_demand() is True — i.e. _lane_gap() returned at least one
    'open' AND at least one 'starved' lane."""
    gap = _lane_gap(slots, candidates)
    open_desc = ", ".join("%s (slots=%d livre, %d candidato(s))" % (l, slots[l], candidates[l])
                          for l in gap["open"])
    starved_desc = ", ".join("%s (0 vaga, %d candidato(s))" % (l, candidates[l])
                             for l in gap["starved"])
    return ("demanda MISTURADA entre lanes neste sweep: %s tem vaga livre E candidato(s) —"
            " 0 despachado(s) aí é o que fica sem explicação (pode ser falha real, mas"
            " ISOLADA a essa lane); %s está saturada (candidatos sem vaga) — isso é"
            " backpressure saudável, não falha. Não dá pra afirmar ✅ com honestidade, mas"
            " também não é 'toda a fila travada'."
            % (open_desc, starved_desc))


def _last_sweep_boundary(lines):
    """Scan the shared PILOT_LOG snapshot `lines` (see _read_pilot_log_tail)
    backward for the most recent sweep boundary marker. Returns (kind, line)
    with kind 'start' or 'complete', or None if `lines` is None or no boundary
    is visible. Shared by _sweep_in_flight()/_sweep_in_flight_elapsed_min() so
    both agree on exactly which line the current sweep's state comes from —
    scanning the SAME in-memory list twice here is safe (no new file read);
    only re-reading PILOT_LOG itself would reintroduce the TOCTOU attempt 3
    fixed."""
    if lines is None:
        return None
    for line in reversed(lines):
        if "=== Pilot sweep complete" in line:
            return ("complete", line)
        if "=== Pilot sweep start" in line:
            return ("start", line)
    return None


def _sweep_in_flight(lines):
    """True if the shared PILOT_LOG snapshot `lines`' (see _read_pilot_log_tail
    — the SAME snapshot passed to _pilot_slots()/_pilot_candidates() for this
    verdict) most recent sweep boundary marker is a START with no matching
    COMPLETE after it — i.e. a sweep is currently running.

    ga-zkxdw DEFEITO 2: pilot-dispatcher.sh sweeps take ~5-6min end to end. A
    stuck-queue snapshot taken mid-sweep sees 'dispatched=0' simply because the
    sweep hasn't reached those candidates yet, not because anything was skipped
    (measured live: re-checked at 21:38 with the lane fixed by defeito-1's own
    criteria, still false ❌ — the sweep that started 21:34:54 went on to
    dispatch 6 beads by 21:42). Matches ANY of the 3 '=== Pilot sweep complete'
    variants the dispatcher emits (normal / cota-paused / gate-congested-deferred).

    GATE-FEEDBACK on ga-zkxdw attempt 2: this used to do its own independent
    `_sh(tail)` read — a third live read racing the two inside
    _current_sweep_lines(), able to observe a LATER sweep than _pilot_slots()/
    _pilot_candidates() did. Taking `lines` as a parameter instead closes that:
    same snapshot, so this can never disagree with the other two about which
    sweep is "current".

    Returns None if `lines` is None/unreadable — caller must NOT suppress a
    real stall on unknown; only a POSITIVELY-observed in-flight sweep may
    downgrade a fail to a warn (same fail-open convention as _pilot_slots()) —
    AND, per attempt 4, only for as long as that sweep's own elapsed time stays
    within SWEEP_IN_FLIGHT_BUDGET_MIN (see _sweep_in_flight_elapsed_min)."""
    b = _last_sweep_boundary(lines)
    if b is None:
        return None
    return b[0] == "start"


def _sweep_in_flight_elapsed_min(lines):
    """When the current sweep IS in flight (per _last_sweep_boundary — the
    SAME shared `lines` snapshot as _sweep_in_flight()), minutes elapsed since
    ITS OWN '=== Pilot sweep start' timestamp. Returns None when: `lines` is
    None, the most recent boundary is a completion (nothing in flight), no
    boundary is visible at all, or the start line's timestamp can't be parsed
    — caller must treat None as NOT MEASURED, never as "still fresh".

    GATE-FEEDBACK on ga-zkxdw attempt 3 (reviewer FAIL, 2026-08-03):
    _sweep_in_flight() correctly detects WHETHER a sweep is running but never
    checked HOW LONG — a hung sweep (deadlock, stuck subprocess, stuck retry
    loop) that logs 'start' and never reaches 'complete' downgraded every
    subsequent FAIL to WARN forever, trusting "in flight is transient (~5-6min)"
    without checking the timestamp already sitting on the boundary line that
    would falsify it. Deliberately keyed on the START line's OWN timestamp, not
    the tail's last line — pilot-dispatcher.sh keeps emitting incidental
    progress lines (e.g. repeated 'In-flight: ...') during a stuck retry, which
    would otherwise make a hung sweep look perpetually recent to a last-line
    heartbeat check."""
    b = _last_sweep_boundary(lines)
    if b is None or b[0] != "start":
        return None
    import re, datetime
    mt = re.match(r"\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]", b[1])
    if not mt:
        return None
    try:
        dt = datetime.datetime.strptime(mt.group(1), "%Y-%m-%d %H:%M:%S")
        return max(0.0, (NOW - dt.timestamp()) / 60.0)
    except Exception:
        return None


def check_pilot():
    r = _sh(["tail", "-n", "60", PILOT_LOG])
    if not (r and r.stdout):
        return {"alive": None}
    import re, datetime
    last = None
    for line in reversed(r.stdout.splitlines()):
        mt = re.match(r"\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]", line)
        if mt:
            try:
                dt = datetime.datetime.strptime(mt.group(1), "%Y-%m-%d %H:%M:%S")
                last = max(0.0, (NOW - dt.timestamp()) / 60.0)
            except Exception:
                pass
            break
    return {"alive": (last is not None and last < PILOT_DEAD_MIN), "last_sweep_min": last}


def check_dolt():
    t0 = time.time()
    r = _sh([BD, "-C", CITY, "list", "-n", "1", "--json"], timeout=15)
    ms = (time.time() - t0) * 1000
    return {"responsive": bool(r and r.returncode == 0), "latency_ms": round(ms)}


def main():
    a = check_approved()
    g = check_gate()
    p = check_pilot()
    d = check_dolt()
    # ga-zkxdw attempt 2 GATE-FEEDBACK: read PILOT_LOG's tail ONCE here and
    # thread the SAME immutable snapshot into all three sweep-aware signals —
    # they must never each fetch their own reading (see _read_pilot_log_tail).
    pilot_log_lines = _read_pilot_log_tail()
    slots = _pilot_slots(pilot_log_lines)
    candidates = _pilot_candidates(pilot_log_lines)
    sweep_in_flight = _sweep_in_flight(pilot_log_lines)
    sweep_elapsed_min = _sweep_in_flight_elapsed_min(pilot_log_lines)
    pool_cap_saturated = _pool_cap_saturated(pilot_log_lines)   # ga-in9ebr: worker-capacity backpressure

    # REAL building count across ALL stores (HQ+rigs). The dispatchable flowing_count is
    # ~0 by construction (dispatchable = not-yet-dispatched); rig-native builds (ps-/wa-)
    # carry story:in-flight in their OWN store, invisible to an HQ-only view (the same
    # cross-store class that bit the daemons). This is the honest "is the machine
    # producing RIGHT NOW?" signal — without it the check under-reports active builds.
    #
    # ga-26us5: a story:in-flight label alone is NOT proof of progress — a worker can
    # reach a terminal state (device flaky, crashed, abandoned) and leave the label
    # stale. Cross-check each bead's updated_at against the delivery-stall threshold
    # (DELIVERY_STALL_HOURS, imported above) and exclude anything past it from
    # "building now"; name it explicitly instead so it reads as awaiting-human, not
    # phantom progress. Query intentionally unchanged from before (no --status flag
    # at all, so it is NOT subject to _bd_json's status="open" default, which would
    # silently drop the in_progress beads a fresh dispatch normally sits in).
    #
    # ga-g9o5zm DEFEITO 1: computed HERE (before the buildable-queue verdict below)
    # so that verdict can cite the REAL count instead of a hardcoded "0 em build" —
    # moved earlier specifically so building_now exists before it's needed; nothing
    # below depends on fails/warns/notes/a/g/p/d, only on RIGS.
    stall_min = DELIVERY_STALL_HOURS * 60
    building_ids, stalled_ids = [], []
    for _bn_name, _bn_root in RIGS:
        try:
            _bn_out = subprocess.run([BD, "-C", _bn_root, "list", "-l", "story:in-flight", "--json"],
                                     capture_output=True, text=True, timeout=15)
            for _bn_b in json.loads(_bn_out.stdout or "[]"):
                _bn_id = _bn_b.get("id", "")
                if not _bn_id or "wisp" in _bn_id:
                    continue
                _bn_age = _age_min(_bn_b.get("updated_at"))
                if classify_in_flight(_bn_age, stall_min) == "building":
                    building_ids.append("%s/%s" % (_bn_name, _bn_id))
                else:
                    stalled_ids.append("%s/%s" % (_bn_name, _bn_id))
        except Exception:
            pass
    building_now = len(building_ids)

    fails, warns, notes = [], [], []

    if _TSW_LOAD_WARN:
        warns.append(_TSW_LOAD_WARN)

    # --- Buildable queue verdict ---
    for w in a.get("warns", []):
        warns.append(w)
    if a["read_err"]:
        warns.append("não consegui classificar %d bead(s) (bd show falhou): %s"
                     % (len(a["read_err"]), ", ".join(str(x) for x in a["read_err"][:8])))
    if a.get("no_route"):
        warns.append(
            "%d bead(s) com prefixo sem rota conhecida (fora de .beads/routes.jsonl e do "
            "fallback fixo wa-/ps-/ga-): %s"
            % (len(a["no_route"]), ", ".join(str(x) for x in a["no_route"][:8])))

    # ga-wmrr/ga-zkxdw: a construível queued behind a pool saturated FOR ITS OWN
    # LANE has nowhere to go regardless of what the OTHER lane has free — that is
    # healthy high-demand queueing, not a silent stall. Only report a real ❌ when
    # some lane BOTH has room AND has a candidate wanting it, and the queue didn't
    # use it (a genuine skip: empty routed_to, or a dispatch bug) — see
    # _pool_saturated() for the lane-aware logic (ga-zkxdw DEFEITO 1).
    pool_saturated = _pool_saturated(slots, candidates)
    # ga-zkxdw attempt 5 GATE-FEEDBACK: same two inputs, classified ONCE here and
    # threaded into both message sites below (the inline note + the ✅ summary
    # recap), so the two can never name a different cause than pool_saturated's
    # own verdict or than each other.
    saturation_reason = _saturation_reason(slots, candidates)

    # ga-g9o5zm DEFEITO 2: _pool_saturated() above is a single sweep-wide
    # boolean — it goes False as soon as ANY lane could dispatch, even when
    # that lane is a tiny sliver of demand and another lane (fully starved)
    # is carrying nearly all of it. mixed_lane_demand catches that gap: at
    # least one lane genuinely open (room+demand) AND at least one OTHER lane
    # genuinely starved (demand, no room) at the same time — see _lane_gap().
    mixed_lane_demand = _mixed_lane_demand(slots, candidates)

    # ga-zkxdw attempt 4 GATE-FEEDBACK: a positively in-flight sweep may only
    # justify downgrading FAIL->WARN for as long as ITS OWN elapsed time stays
    # within budget — otherwise a hung sweep (deadlock, stuck subprocess) reads
    # as "please wait" forever. sweep_elapsed_min is None whenever the start
    # timestamp can't be read at all — that is NOT MEASURED, never "still
    # fresh", so it expires the wait too (na dúvida, FLAGA).
    sweep_wait_expired = (sweep_in_flight is True) and (
        sweep_elapsed_min is None or sweep_elapsed_min > SWEEP_IN_FLIGHT_BUDGET_MIN)

    if a["stuck"] and (p.get("alive") is not False):
        if pool_saturated:
            notes.append(_saturation_note(saturation_reason, slots, candidates, a["stuck"]))
        elif pool_cap_saturated is True:
            # ga-in9ebr: the sweep's own log positively says it dispatched nothing ONLY because every
            # candidate was queued behind full worker capacity — healthy backpressure, not a stall.
            notes.append(_pool_cap_note(a["stuck"]))
        elif sweep_in_flight and not sweep_wait_expired:
            # ga-zkxdw DEFEITO 2: a sweep takes ~5-6min; a snapshot taken mid-sweep
            # cannot distinguish "skipped" from "not reached yet" — genuinely
            # uncertain, not a confirmed ✅ NOR a confirmed ❌ (bounded by budget,
            # attempt 4 — see sweep_wait_expired above).
            warns.append(
                "%d bead(s) construível(is) na fila, sweep do Pilot AINDA EM VOO"
                " há %.0fmin (dentro do orçamento de %dmin) — aguardando conclusão"
                " antes de julgar stall: %s"
                % (len(a["stuck"]), sweep_elapsed_min, SWEEP_IN_FLIGHT_BUDGET_MIN,
                   ", ".join("%s/%s" % (s["rig"], s["id"]) for s in a["stuck"][:6])))
        elif mixed_lane_demand:
            # ga-g9o5zm DEFEITO 2: neither fully saturated (some lane could
            # dispatch) nor fully open (another lane genuinely can't) — name
            # both facts instead of blaming the WHOLE stuck count as if none
            # of it were explained. WARN not FAIL: honest that ✅ can't be
            # claimed, without the false "aja AGORA" imperative fails carries.
            warns.append(_mixed_lane_note(slots, candidates))
        else:
            reason = ""
            if sweep_wait_expired:
                reason = ((" [sweep em voo há %.0fmin, acima do orçamento de %dmin —"
                          " tratando como stall, não espera]"
                          % (sweep_elapsed_min, SWEEP_IN_FLIGHT_BUDGET_MIN))
                         if sweep_elapsed_min is not None else
                         (" [sweep em voo, mas timestamp do 'sweep start' ilegível —"
                          " não medido; tratando como stall em vez de esperar sem teto]"))
            if a.get("from_dispatchable"):
                # ga-g9o5zm DEFEITO 1: building_now (computed above, before this
                # verdict) is the SAME number the body's "🔨 EM BUILD AGORA" line
                # prints — cite it here instead of a hardcoded "0 em build" that
                # used to contradict the body whenever building_now > 0 (AC4).
                build_now_clause = ("%d em build agora" % building_now) if building_now else "0 em build"
                fails.append(
                    "%d bead(s) CONSTRUÍVEIS na fila do Pilot, %s (pilot vivo)%s: %s"
                    % (len(a["stuck"]), build_now_clause, reason,
                       ", ".join("%s/%s" % (s["rig"], s["id"]) for s in a["stuck"][:6])))
            else:
                # fallback path
                fails.append(
                    "%d bead(s) APROVADA(s) parada(s) em silêncio (pilot vivo, fallback story:approved)%s: %s"
                    % (len(a["stuck"]), reason,
                       ", ".join("%s/%s (%s)" % (s["rig"], s["id"], s.get("reason", "?"))
                                 for s in a["stuck"][:6])))

    # --- Gate check ---
    if g.get("read_err"):
        warns.append("não consegui ler os gate markers — investigar")
    elif g.get("stalled"):
        fails.append("GATE travado: %d marker(s) na fila — %s"
                     % (len(g["active"]), g.get("stall_reason", "sem progresso")))
    if p.get("alive") is False:
        fails.append("PILOT (dispatcher) MORTO: último sweep há %s min" % p.get("last_sweep_min"))
    if not d.get("responsive"):
        fails.append("DOLT não responde (bd query falhou) — coletar diagnóstico antes de reiniciar")

    # --- Report ---
    print("═══ CHECK IMPARÁVEL — %s ═══" % time.strftime("%Y-%m-%d %H:%M %Z"))
    print("")

    if a.get("from_dispatchable"):
        snap_note = ("snapshot %.0fmin atrás" % a["snap_age_min"]) if a.get("snap_age_min") is not None else ""
        print("FILA DO PILOT (dispatchable%s): %d total"
              % ((" — " + snap_note) if snap_note else "", a["total"]))
        if slots:
            cand_note = (("   • candidatos do Pilot: small=%d big=%d" % (candidates["small"], candidates["big"]))
                        if candidates else "")
            print("  • slots do Pilot: small=%d livre(s)   big=%d livre(s)%s"
                  % (slots["small"], slots["big"], cand_note))
        print("  • parked (needs-human/on-device/blocked/já-no-gate/faixa-Kimi): %d"
              " (já-construídas-no-gate: %d, esperando na faixa Kimi: %d)"
              "   • genuinamente construíveis: %d   • em build agora (in-flight): %d   • held: %d"
              % (a["parked_count"], a.get("in_gate_count", 0), a.get("kimi_lane_count", 0),
                 a["buildable_count"], a["flowing_count"], a["held_count"]))
        if a["stuck"]:
            # ga-zkxdw item 3: show each stuck bead's own lane inline — previously
            # the reader had to cross-reference the bead's labels separately to see
            # whether a free slot was even the right shape for it.
            print("  • CONSTRUÍVEIS MAS PARADAS (%d): %s"
                  % (len(a["stuck"]),
                     ", ".join("%s/%s%s" % (s["rig"], s["id"],
                                            "(lane:%s)" % s["lane"] if s.get("lane") else "")
                               for s in a["stuck"][:8])))
    else:
        # Fallback display
        ok_r = a.get("_ok_reasons", {})
        print("APROVADAS (fallback story:approved — snapshot indisponível): %d total"
              % a.get("_total_approved", a["total"]))
        print("  • em build agora (in-flight): %d   • held: %d   • mayor-reservada: %d   • recém-despachada: %d"
              "   • esperando na faixa Kimi: %d"
              % (ok_r.get("in-flight", 0), ok_r.get("held", 0),
                 ok_r.get("mayor", 0), ok_r.get("fresh", 0), ok_r.get("kimi-lane", 0)))

    if g.get("read_err"):
        print("GATE: ilegível")
    else:
        lp = "—" if g.get("last_pass_min") is None else "há %dmin" % g["last_pass_min"]
        oa = g.get("oldest_active_min")
        oa_s = ("" if not g.get("active")
                else " (mais antigo na fila: %s min)" % (round(oa) if oa is not None else "?"))
        print("GATE: %d ativo(s) na fila%s, %d parked (needs-rebase/error, aguardando autor/humano), último merge %s, reviewer vivo=%s"
              % (len(g.get("active", [])), oa_s, len(g.get("parked", [])),
                 lp, g.get("reviewer_alive")))
    last_sw = p.get("last_sweep_min")
    last_sw_s = ("%.1f" % last_sw) if isinstance(last_sw, float) else str(last_sw)
    print("PILOT vivo=%s (último sweep há %s min)   DOLT responde=%s (%sms)"
          % (p.get("alive"), last_sw_s, d.get("responsive"), d.get("latency_ms")))
    if building_now:
        print("🔨 EM BUILD AGORA (real, todos os stores): %d — %s"
              % (building_now, ", ".join(building_ids[:8])))
    if stalled_ids:
        print("⏸️  %d in-flight mas parado(s) > %.0fh sem atualização → aguardando humano, não building: %s"
              % (len(stalled_ids), DELIVERY_STALL_HOURS, ", ".join(stalled_ids[:8])))
    for n in notes:
        print("ℹ️  " + n)
    print("")

    if fails:
        print("VEREDITO: ❌ NÃO IMPARÁVEL")
        for f in fails:
            print("  ✗ " + f)
        for w in warns:
            print("  ⚠ " + w)
        print("")
        print("→ Isto é uma FALHA REAL. O Mayor deve agir AGORA (não só explicar).")
        sys.exit(1)
    elif warns:
        print("VEREDITO: ⚠️  INCERTO (não posso afirmar ✅ com honestidade)")
        for w in warns:
            print("  ⚠ " + w)
        sys.exit(2)
    else:
        print("VEREDITO: ✅ IMPARÁVEL agora")
        if building_now:
            print("  🔨 Construindo %d agora (%s) — a máquina ESTÁ produzindo, não ociosa."
                  % (building_now, ", ".join(building_ids[:6])))
        if a.get("from_dispatchable") and a["buildable_count"] == 0 and a["parked_count"] > 0:
            print("  Fila inflada com needs-human/on-device/blocked/faixa-Kimi, mas 0 genuinamente construível"
                  " → %s (%d parked)."
                  % ("ocioso correto" if not building_now else "fila dispatchable parqueada (mas há build ativo acima)",
                     a["parked_count"]))
        elif notes:
            if saturation_reason is not None:
                print("  %s (ver nota ℹ️ acima). Alta demanda saudável, não travamento."
                      % _saturation_summary(saturation_reason, slots, candidates))
            else:
                # ga-in9ebr: the note came from the worker-capacity branch — never claim lane slots
                # are full (they may well be free) and never index `slots` (it can be None here).
                print("  Pool de workers no teto de sessões (ver nota ℹ️ acima)."
                      " Alta demanda saudável, não travamento.")
        else:
            print("  Nenhuma construível parada em silêncio; gate fluindo ou ocioso-com-fila-vazia;"
                  " pilot e Dolt vivos.")
        print("  (Lembrete honesto: ✅ significa 'nada travado em silêncio AGORA' — não 'sempre construindo'.")
        print("   Quando o backlog construível-por-código está vazio, ocioso é correto, não falha.)")
        sys.exit(0)


if __name__ == "__main__":
    main()
