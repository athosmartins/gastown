#!/usr/bin/env python3
"""upstream-drift-watch.py — ga-3gh8dx7.2 (épico «Infra sempre atualizada», camada 2): the weekly watch of how far the city's core is from its upstreams: gc (gastownhall/gascity), bd (gastownhall/beads), Dolt (dolthub/dolt) and gastown
(gastownhall/gastown). For each one: how many commits / releases behind, and SINCE WHEN. Over a limit -> opens (or updates, never duplicates) ONE P1 bead «atualizar X em cidade de teste», parked on the Mayor. It NEVER updates anything by itself.
Dry-run by default (prints the report, writes nothing); --apply opens/updates the beads, writes the state file and sends the weekly line (notify + mail to the Mayor). Runbook: docs/runbooks/upstream-drift-watch.md.

LIMITS   a component is over when ANY holds: more than 1 minor of release lag · behind for more than 60 days · a release newer than ours whose notes hint at a security fix or data loss (a KEYWORD hint: the bead says so and asks for a human read).
MEASURE  ours = the artifact on disk: `gc version --long` (commit) and `bd version --json` (version + build) are the CLIs on the PATH (the label says so: a supervisor / daemon not restarted after an upgrade still runs the previous one), the live dolt server's own binary (`dolt version` of the process behind dolt_server_pid; the PATH `dolt` only when no server is found or its pid / binary cannot be read, each with its own reason in the report),
         the published main of the gastown fork. Behind = GitHub compare API ours...upstream main: the commits upstream has and ours lacks, and the date of the OLDEST of them = "since when". A component with no commit anchor (Dolt always; bd when its `build` is not a commit: a local build prints "dev", and its `commit` is the HEAD of the repo bd ran in, so neither is ever a compare ref) is measured by releases only: since = the first release newer than ours, and the report says «sem âncora de commit».
         gc and gastown carry no release number of their own: the base release is DERIVED (the newest stable release published on or before the oldest commit we lack) and the report says "derivado".
THREE STATES  each component is measured / parcial (a piece unreadable: said, never a zero) / NÃO MEDIDO (nothing readable). A component that fails does not stop the others. `complete` is false and the exit is 2 whenever something was not measured; an unread piece NEVER opens a bead (inert).
BUDGET   the work (measure + beads) has RUN_BUDGET seconds in all, enforced in run(), where every external call goes through: each call is shortened to what is left and none starts once nothing is left; the order's own timeout (600 s) is only the backstop. What the budget cut stays PARCIAL / NÃO MEDIDO (never a zero)
         and the line says «prazo da rodada esgotado»; the line itself is sent AFTER the budget, on the reserve it left (2 x SEND_TIMEOUT).
BEADS    one per component, found by the label upstream-drift:<id> across ALL statuses: open -> a comment when the picture changed (commits/release/trigger kinds), nothing when it did not · closed less than 28 days ago -> wait (a bead the Mayor closed as «nada a puxar» is not reopened
         every Monday) · none -> create. A lookup that fails is "não sei": nothing is created. Beads are born parked (pilot:no-auto-dispatch + next-action:mayor, no gc.routed_to): swapping a shared engine is the Mayor's window, not a pool worker's.
SILENCE  the weekly line (notify + mail) is not sent from NIGHT_START_HOUR to NIGHT_END_HOUR local (quiet_hours.py, the same window as auto-melhoria-weekly); a window that cannot be read holds it. Beads are not messages: they are opened anyway.
EXIT  0 done and everything measured · 1 a channel or a bead action failed · 2 something not measured, or the window unreadable · 64 usage · 70 an exception nobody planned."""
import argparse
import calendar
import datetime
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
import traceback

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
UTC = datetime.timezone.utc
SCHEMA, SLICE = 1, "ga-3gh8dx7.2"
LIMIT_DAYS, LIMIT_MINORS, QUIET_DAYS, PAGES, CALL_TIMEOUT, SEND_TIMEOUT = 60, 1, 28, 3, 90, 30
RUN_BUDGET = 510  # seconds for the work (measure, open beads): the order is killed at the timeout in its toml (600 s) and the line, sent last, may need 2 x SEND_TIMEOUT more, with 30 s to spare. test_upstream_drift_watch_raro.py reads the toml and fails when this stops fitting
PID_LIB_FAILED = 3  # what PID_SNIPPET exits with when the lib cannot be sourced: bash itself exits 1 for a lib that is not there, which is also what dolt_server_pid answers for «no live server» (a syntax error in the lib exits 2, and 1 in bash 3.2)
PID_SNIPPET = 'source "$1/scripts/dolt-pid-lib.sh" 2>/dev/null || exit %d; dolt_server_pid; exit $?' % PID_LIB_FAILED
DEFAULT_CITY = "/Users/athos/gt/.gascity-gastown-hq"
TITLE, PRIO = "Upstreams: distância do núcleo", "3"
USAGE = "uso: upstream-drift-watch.py [--apply] [--json] [--now AAAA-MM-DDTHH:MM:SSZ] [--city DIR] [--gh BIN] [--bd BIN] [--gc BIN] [--dolt BIN] [--notify BIN] [--mayor ENDEREÇO]"
RISK = re.compile(r"\bCVE-\d{4}-\d{4,}\b|\bsecurity\b|vulnerab|data[- ]?loss|(?:lose|lost|losing) (?:data|writes)|corrupt", re.I)
STABLE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)$")
COMMIT = re.compile(r"[0-9a-f]{7,40}")  # what a git ref we may send to the compare API looks like: a placeholder such as bd's "dev" is not one
SEMVER = re.compile(r"(\d+)\.(\d+)\.(\d+)")
COMPONENTS = [("gc", "gc (gascity)", "gastownhall/gascity"), ("bd", "bd (beads)", "gastownhall/beads"), ("dolt", "Dolt", "dolthub/dolt"), ("gastown", "gastown", "gastownhall/gastown")]


def load(name, path):
    """A sibling as a module, or None (missing, syntax error, anything the import raises): the silence window is then unreadable and the weekly line is held."""
    # vazio → n/a (a file is never "empty" here); falhou/ilegível → None
    try:
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod
    except Exception:  # noqa: BLE001 - any failure to import is the same answer: not usable
        return None


Q = load("quiet_hours", os.path.join(HERE, "quiet_hours.py"))


_RUN = {"deadline": None, "cut": 0}  # main() sets the deadline (time.monotonic) of the work; `cut` counts the calls run() refused (nothing left) or shortened to what was left and then timed out; None = no budget: a call made outside a run keeps only its own timeout


def run(argv, timeout=CALL_TIMEOUT, cwd=None):
    """-> (rc, stdout); (None, "") when the command could not run, timed out, cannot take that argument or the run's budget is spent."""
    # vazio → (rc, ""): it ran and printed nothing; falhou → (None, ""): not run / timed out / a NUL in an argument / no time left in the run's budget (counted in _RUN["cut"] and said in the line): every caller reads it as "could not tell", never as an empty answer
    left = None if _RUN["deadline"] is None else _RUN["deadline"] - time.monotonic()
    if left is not None and left <= 0:
        _RUN["cut"] += 1
        return None, ""
    shortened = left is not None and left < timeout  # then the budget, not the call's own timeout, is what ends it
    try:
        p = subprocess.run(argv, capture_output=True, text=True, errors="replace", timeout=left if shortened else timeout, cwd=cwd)
    except subprocess.TimeoutExpired:
        if shortened:
            _RUN["cut"] += 1
        return None, ""
    except (OSError, ValueError, subprocess.SubprocessError):
        return None, ""
    return p.returncode, p.stdout


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def when(s):
    """An ISO time from GitHub -> aware datetime, or None (absent / unreadable: the caller says "sem data", it does not make one up)."""
    try:
        return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
    except (TypeError, ValueError):
        return None


def local(t, fmt):
    return time.strftime(fmt, time.localtime(calendar.timegm(t.timetuple())))


def semver(s):
    m = SEMVER.search(s) if isinstance(s, str) else None
    return tuple(int(x) for x in m.groups()) if m else None


def gh_json(args, path):
    """-> (object, "") or (None, why). vazio → an empty JSON ({} or []) is a real answer; falhou/ilegível → (None, why): never a zero."""
    rc, out = run([args.gh, "api", path])
    if rc != 0:
        return None, "gh api %s falhou (rc=%s)" % (path.split("?")[0], rc)
    try:
        return json.loads(out), ""
    except ValueError:
        return None, "gh api %s devolveu algo que não é JSON" % path.split("?")[0]


def releases(args, repo, floor_date, floor_ver):
    """-> (stable releases, newest first, ""), or (None, why). Walks up to PAGES pages of 100 and stops once a page reaches back to our date (floor_date) or to our version (floor_ver); with neither, only the newest page."""
    # vazio → [] (a repo with no stable release: a real answer); falhou/ilegível → (None, why), including a later page failing: half a list would invent a "latest"
    out, page = [], 1
    while page <= PAGES:
        d, why = gh_json(args, "repos/%s/releases?per_page=100&page=%d" % (repo, page))
        if not isinstance(d, list):
            return None, why or "lista de releases ilegível"
        here = []
        for r in d:
            m = STABLE.match(str(r.get("tag_name", "")))
            if m and not r.get("draft") and not r.get("prerelease"):
                here.append({"tag": r["tag_name"], "ver": tuple(int(x) for x in m.groups()), "at": when(r.get("published_at")), "body": r.get("body") or ""})
        out += here
        dates = [when(r.get("published_at")) for r in d]
        reached = (floor_date is not None and bool(dates) and all(dates) and min(dates) <= floor_date) or (floor_ver is not None and any(r["ver"] <= floor_ver for r in here))
        if len(d) < 100 or reached or (floor_date is None and floor_ver is None):
            break
        page += 1
    return sorted(out, key=lambda r: r["ver"], reverse=True), ""


def compare(args, repo, base, head):
    """-> ({lack, ours_only, since}, "") or (None, why). lack = commits upstream has and ours lacks; since = the date of the oldest of them (None when lack is 0 or the date is unreadable: `why` says which)."""
    # vazio → lack 0 (identical/behind: nothing to pull, a real answer); falhou/ilegível → (None, why), a lack>0 whose first commit has no readable date keeps lack and says so
    d, why = gh_json(args, "repos/%s/compare/%s...%s?per_page=1&page=1" % (repo, base, head))
    if not isinstance(d, dict) or not isinstance(d.get("ahead_by"), int) or not isinstance(d.get("behind_by"), int):
        return None, why or "compare sem ahead_by/behind_by"
    res = {"lack": d["ahead_by"], "ours_only": d["behind_by"], "since": None}
    if res["lack"] == 0:
        return res, ""
    try:
        res["since"] = when(d["commits"][0]["commit"]["committer"]["date"])
    except (KeyError, IndexError, TypeError):
        pass
    return res, "" if res["since"] else "o commit mais antigo que nos falta veio sem data"


def read_ours(args, cid):
    """-> (label, git ref or None, version tuple or None, note) or (None, ..., why). What runs NOW, from the artifact itself."""
    if cid == "gc":
        rc, out = run([args.gc, "version", "--long"])
        m = re.search(r"commit:\s*([0-9a-f]{7,40})(-dirty)?", out)
        tok = out.split()[0] if out.split() else "?"
        if rc != 0 or not m:
            return None, None, None, "`gc version --long` sem commit legível (rc=%s)" % rc
        # a build with local changes ("-dirty") is measured from its base commit: the report says the build is not the clean upstream one
        return tok + " @ " + m.group(1)[:10] + ("-dirty" if m.group(2) else "") + " (CLI do PATH)", m.group(1), None, "build com alterações locais (-dirty): a distância é medida do commit base" if m.group(2) else ""
    if cid == "bd":
        rc, out = run([args.bd, "version", "--json"], cwd=args.city)
        # vazio → n/a (a JSON with no version is "sem versão", not "version 0"); falhou/ilegível → not measured. `build` is a commit only when it looks like one: a local build prints "dev", and `commit` is the HEAD of the repo bd was RUN in (cwd), never bd's own source: neither is ever a compare ref
        try:
            j = json.loads(out)
            v, build = semver(j.get("version")), j.get("build")
        except (ValueError, AttributeError):
            v, build = None, None
        if rc != 0 or not v:
            return None, None, None, "`bd version --json` sem versão legível (rc=%s)" % rc
        if isinstance(build, str) and COMMIT.fullmatch(build):
            return "bd %d.%d.%d @ %s (CLI do PATH)" % (v + (build[:9],)), build, v, ""
        return "bd %d.%d.%d (CLI do PATH)" % v, None, v, "sem âncora de commit (build=%s não é um commit): a distância e o «desde quando» vêm das releases, não de commits" % json.dumps(build, ensure_ascii=False)[:30]
    if cid == "gastown":
        return "main do fork athosmartins/gastown", "main", None, ""
    return dolt_ours(args)


def server_binary(pid):
    """-> the absolute path of the binary process `pid` runs, or None (the caller falls back and SAYS so). Two sources, never a PATH lookup: `lsof -p <pid> -a -d txt -Fn` (the `n` line whose basename is `dolt`: on macOS `ps -o comm=` prints only the bare name) and, when lsof says nothing, `ps -o comm=` only if it is an absolute path (Linux)."""
    # vazio → lsof with no dolt line is "não sei" (None), not "there is no binary"; falhou/ilegível → the same None, and the output of an lsof that exited non-zero is still read (it exits 1 for any unreadable fd, with the txt line printed): a path we got is a fact, a path we did not get is never guessed
    rc, out = run(["lsof", "-p", pid, "-a", "-d", "txt", "-Fn"], 10)
    for ln in (out if rc is not None else "").splitlines():
        if ln.startswith("n/") and os.path.basename(ln[1:]) == "dolt":
            return ln[1:]
    rc, comm = run(["ps", "-o", "comm=", "-p", pid], 10)
    comm = comm.strip() if rc == 0 else ""
    return comm if comm.startswith("/") else None


def server_pid(args):
    """-> (pid, "") the live server's pid · ("", "") when the lib says it found none · ("", why) when the pid could not be read."""
    # vazio → ("", ""): rc 1 with nothing printed is dolt_server_pid's own «no live server identified»; falhou/ilegível → ("", why): the lib did not load, bash did not run, dolt_server_pid died or printed something that is not a pid: never the answer for «no server»
    rc, out = run(["bash", "-c", PID_SNIPPET, "_", args.city], 15)
    line = out.strip().split("\n")[0]
    if rc == 0 and line.isdigit():
        return line, ""
    if rc == 1 and not out.strip():
        return "", ""
    if rc is None:
        return "", "o bash não rodou ou não respondeu a tempo"
    if rc == PID_LIB_FAILED:
        return "", "a biblioteca dolt-pid-lib.sh não carregou"
    return "", "dolt_server_pid saiu com rc=%s%s" % (rc, "" if rc else " sem um pid na saída")


def dolt_ours(args):
    """The version of the dolt SERVER running now (its own binary, by absolute path), else the PATH CLI with the fallback said. -> same shape as read_ours."""
    # vazio → no server pid: fall back to the PATH `dolt` and SAY so; falhou/ilegível → a pid that could not be read (server_pid says why) and a pid whose binary path or version cannot be read are the same visible fallback, each with its OWN reason in the note ("servidor vivo" is only ever shown for a binary we really ran), never a silent switch
    note, binary = "", args.dolt
    pid, why = server_pid(args)
    if pid:
        path = server_binary(pid)
        if path:
            r3, out3 = run([path, "version"], 15)
            v = semver(out3.split("\n")[0]) if r3 == 0 else None
            if v:
                return "Dolt %d.%d.%d (servidor vivo)" % v, None, v, ""
        note = "servidor Dolt achado (pid %s) mas %s: usei o `dolt` do PATH (pode não ser o que roda)" % (pid, "o binário dele não pôde ser executado para ler a versão" if path else "o caminho do binário dele não pôde ser lido (lsof/ps)")
    else:
        note = ("não consegui ler o pid do servidor Dolt (%s)" % why if why else "nenhum servidor Dolt achado") + ": usei o `dolt` do PATH (pode não ser o que roda)"
    rc, out = run([binary, "version"], 15)
    v = semver(out.split("\n")[0]) if rc == 0 else None
    return (("Dolt %d.%d.%d (CLI do PATH)" % v, None, v, note) if v else (None, None, None, "`dolt version` sem versão legível (rc=%s)" % rc))


def measure(args, now, cid, name, repo):
    """One component -> the measured dict (always the same keys; None = not read, with `notes` saying why)."""
    m = {"id": cid, "name": name, "repo": repo, "state": "ok", "ours": None, "base_release": None, "derived": False, "lack": None, "ours_only": None, "since": None, "days": None,
         "latest": None, "latest_at": None, "minor_lag": None, "major_behind": False, "behind_releases": None, "risk": [], "notes": [], "info": [], "triggers": []}
    label, ref, ours, note = read_ours(args, cid)
    if note and label is None:
        m["notes"].append(note)
    elif note:
        m["info"].append(note)
    if label is None:
        m.update(state="nao-medido")
        return m
    m["ours"] = label
    if ref:
        cmp_, why = compare(args, "athosmartins/gastown", ref, "gastownhall:main") if cid == "gastown" else compare(args, repo, ref, "main")
        if why:
            m["notes"].append(why)
        if cmp_:
            m["lack"], m["ours_only"], m["since"] = cmp_["lack"], cmp_["ours_only"], cmp_["since"]
    rels, why = releases(args, repo, m["since"], ours)
    if rels is None:
        m["notes"].append(why)
        rels = []
    elif rels:
        m["latest"], m["latest_at"] = rels[0]["tag"], rels[0]["at"]
    if ours is None and rels and m["since"]:  # gc / gastown: no release number of their own, derive the base from the date
        older = [r for r in rels if r["at"] and r["at"] <= m["since"]]
        if older:
            ours, m["base_release"], m["derived"] = older[0]["ver"], older[0]["tag"], True
        else:
            m["notes"].append("release-base não achada nas %d páginas lidas (derivação pela data falhou)" % PAGES)
    if ours is not None and rels:
        newer = [r for r in rels if r["ver"] > ours]
        m["behind_releases"] = len(newer)
        if rels[0]["ver"][0] > ours[0]:
            m["major_behind"] = True
        elif rels[0]["ver"] > ours:
            m["minor_lag"] = rels[0]["ver"][1] - ours[1]
        else:
            m["minor_lag"] = 0
        if not ref and newer:  # no commit anchor (Dolt always; bd when its build is not a commit): since = the oldest release newer than ours
            dated = [r["at"] for r in newer if r["at"]]
            m["since"] = min(dated) if dated else None
            if not dated:
                m["notes"].append("releases mais novas que a nossa vieram sem data")
        for r in newer:
            hit = RISK.search(r["body"])  # only the matched keyword and a link leave this function: release notes are untrusted text and are NEVER copied into a bead an agent reads
            if hit:
                m["risk"].append({"tag": r["tag"], "kw": hit.group(0).lower()[:40], "url": "https://github.com/%s/releases/tag/%s" % (repo, r["tag"])})
    if m["since"]:
        m["days"] = max(0, (now - m["since"]).days)
    if m["lack"] is None and (ours is None or not rels):
        m.update(state="nao-medido")
        return m
    if m["notes"]:
        m["state"] = "parcial"
    m["triggers"] = triggers(m)
    return m


def measure_safe(args, now, cid, name, repo):
    """measure() with a net under it: a component whose reading raises (an answer of a shape nobody planned) is NÃO MEDIDO with the exception in `notes`, and the other three are still measured (never an exit 70 for the whole run)."""
    # vazio → n/a; falhou → state nao-medido, nothing counted, no bead (a component with no reading triggers nothing)
    try:
        return measure(args, now, cid, name, repo)
    except Exception as e:  # noqa: BLE001 - one component's surprise must not take the others down
        return {"id": cid, "name": name, "repo": repo, "state": "nao-medido", "ours": None, "base_release": None, "derived": False, "lack": None, "ours_only": None, "since": None, "days": None, "latest": None, "latest_at": None,
                "minor_lag": None, "major_behind": False, "behind_releases": None, "risk": [], "notes": ["leitura abortou: %s: %s" % (type(e).__name__, str(e)[:120])], "info": [], "triggers": []}


def triggers(m):
    """The reasons a component is over its limit, from what WAS read (an unread piece adds nothing: it can only be said, never counted)."""
    t, behind = [], (m["lack"] or 0) > 0 or (m["behind_releases"] or 0) > 0
    if m["days"] is not None and m["days"] > LIMIT_DAYS and behind:
        t.append({"kind": "dias", "text": "atrás há %d dias (limite %d)" % (m["days"], LIMIT_DAYS)})
    if m["major_behind"]:
        t.append({"kind": "minors", "text": "uma versão MAIOR atrás (%s vs %s)" % (m["base_release"] or m["ours"], m["latest"])})
    elif m["minor_lag"] is not None and m["minor_lag"] > LIMIT_MINORS:
        t.append({"kind": "minors", "text": "%d minors de atraso (limite %d)" % (m["minor_lag"], LIMIT_MINORS)})
    if m["risk"]:
        t.append({"kind": "risco", "text": "release(s) com pista de segurança/perda de dado: %s (palavra-chave nas notas: confira o texto)" % ", ".join(r["tag"] for r in m["risk"][:5])})
    return t


def detail(m):
    """What the report says about one component, without its name."""
    if m["state"] == "nao-medido":
        return "NÃO MEDIDO (%s)" % ("; ".join(m["notes"]) or "sem leitura")
    bits = []
    if m["lack"] is not None:
        bits.append("%d commits à frente no upstream" % m["lack"] + (" desde %s (%d d)" % (m["since"].strftime("%d/%m"), m["days"]) if m["since"] and m["days"] is not None else ""))
    elif m["since"] and m["days"] is not None:
        bits.append("atrás desde %s (%d d)" % (m["since"].strftime("%d/%m"), m["days"]))
    if m["latest"]:
        bits.append("%s → %s%s" % (m["base_release"] or m["ours"], m["latest"], " (derivado)" if m["derived"] else "") + (" · %d minors" % m["minor_lag"] if m["minor_lag"] else " · MAJOR" if m["major_behind"] else ""))
    if m["info"]:
        bits.append("obs: " + "; ".join(m["info"]))
    if m["state"] == "parcial":
        bits.append("PARCIAL: " + "; ".join(m["notes"]))
    return "%s%s" % (" · ".join(bits) or "sem número legível", " ⚠ ACIMA DO LIMITE" if m["triggers"] else "")


def brief(m):
    return "%s: %s" % (m["name"], detail(m))


def signature(m):
    """What a comment on an open bead is about: the picture, not the day count (days tick every week and would comment every Monday)."""
    return hashlib.sha1(json.dumps([m["lack"], m["latest"], sorted(t["kind"] for t in m["triggers"]), m["ours"]], sort_keys=True).encode()).hexdigest()[:12]


def bead_text(m):
    why = "\n".join("- " + t["text"] for t in m["triggers"])
    risk = "\n".join("- %s: palavra-chave «%s» · %s" % (r["tag"], r["kw"], r["url"]) for r in m["risk"][:5])
    d = "Aberta pelo vigia semanal upstream-drift-watch (ga-3gh8dx7.2). Ele só mede e abre bead: NUNCA atualiza sozinho.\n\nO que roda aqui: %s\nUpstream: %s (última estável %s)\nDistância: %s\n\nPor que passou do limite (>%d minor, >%d dias, ou release de segurança/perda de dado):\n%s\n" % (
        m["ours"], m["repo"], m["latest"] or "?", detail(m), LIMIT_MINORS, LIMIT_DAYS, why)
    if risk:
        d += "\nReleases cujas notas bateram numa palavra-chave (pista, não veredito; o texto das notas NÃO é copiado para cá: leia pelo link):\n" + risk + "\n"
    return d + "\nO que fazer (Mayor): atualizar NUMA CIDADE DE TESTE, com backup e rodando o conjunto de testes contra o novo; só depois decidir a janela para a produção. Ordem e riscos já levantados: docs/research/upstream-drift-2026-12-08.md. Se a análise concluir «nada a puxar», feche com o motivo: o vigia espera 28 dias antes de reabrir."


def bead_lookup(args, cid):
    """-> (beads, "") or (None, why). vazio → [] (no bead of this component yet: a real answer, create); falhou/ilegível → (None, why): NÃO SEI, nothing is created."""
    rc, out = run([args.bd, "list", "--label", "upstream-drift:" + cid, "--all", "--limit", "0", "--json"], cwd=args.city)
    try:
        d = json.loads(out) if rc == 0 else None
    except ValueError:
        d = None
    return (d, "") if isinstance(d, list) and all(isinstance(b, dict) and isinstance(b.get("id"), str) and b["id"] for b in d) else (None, "`bd list` do rótulo upstream-drift:%s falhou, veio ilegível ou trouxe uma bead sem id (rc=%s)" % (cid, rc))


def act(args, now, m, state):
    """Open or update the bead of ONE over-limit component. -> (status text, bead id or None, ok)."""
    cid = m["id"]
    found, why = bead_lookup(args, cid)
    if found is None:
        return "não sei se já há bead (%s): nada criado" % why, None, False
    live = [b for b in found if b.get("status") != "closed"]
    if live:
        bid, sig = live[0].get("id"), signature(m)
        if state.get(cid, {}).get("sig") == sig:
            return "bead %s aberta, nada mudou" % bid, bid, True
        rc, _ = run([args.bd, "comment", bid, "Vigia semanal (%s): %s\nGatilhos: %s" % (local(now, "%d/%m"), detail(m), "; ".join(t["text"] for t in m["triggers"]))], cwd=args.city)
        if rc != 0:
            return "comentário em %s falhou (rc=%s)" % (bid, rc), bid, False
        state[cid] = {"sig": sig, "bead": bid, "at": iso(now)}
        return "bead %s aberta: comentário com o número novo" % bid, bid, True
    recent = [b for b in found if (when(b.get("closed_at")) is None) or (now - when(b.get("closed_at"))).days < QUIET_DAYS]
    if recent:
        return "bead %s fechada há menos de %d dias (ou sem data legível): não reabro" % (recent[0].get("id"), QUIET_DAYS), recent[0].get("id"), True
    labels = ",".join(["framework", "origem:vigia-upstream", "rig:gascity-gastown-hq", "upstream-drift:" + cid, "pilot:no-auto-dispatch", "next-action:mayor"])
    title = ("Atualizar %s em cidade de teste: %s" % (m["name"], m["triggers"][0]["text"]))[:150]
    rc, out = run([args.bd, "create", "--title", title, "-t", "task", "-p", "1", "-l", labels, "-d", bead_text(m), "--silent"], cwd=args.city)
    bid = out.strip().split("\n")[-1].strip() if rc == 0 else ""
    if not re.match(r"^[a-z][a-z0-9]*-[a-z0-9.]+$", bid):
        if rc is None:  # timed out / could not run: bd may have gone through, so the report does not say it did not
            return "bd create não respondeu a tempo (rc=None): a bead pode ter sido criada; a próxima rodada a acha pelo rótulo upstream-drift:%s" % cid, None, False
        return "bd create falhou ou não devolveu um id (rc=%s)" % rc, None, False
    chk, _ = bead_lookup(args, cid)  # the effect, not the return: the label must find the bead we just made
    if not chk or bid not in [b.get("id") for b in chk]:
        return "criei %s mas o rótulo upstream-drift:%s não a encontra: confira à mão" % (bid, cid), bid, False
    state[cid] = {"sig": signature(m), "bead": bid, "at": iso(now)}
    return "bead %s criada" % bid, bid, True


def state_path(args):
    return os.path.join(args.city, ".gc", "upstream-drift-state.json")


def read_state(args):
    """-> (dict, ""), or ({}, why). vazio → {} (first run); falhou/ilegível → {} + why: the cost is at most one repeated comment, never a missed bead (creation is deduped by label, not by this file)."""
    p = state_path(args)
    if not os.path.exists(p):
        return {}, ""
    try:
        with open(p) as f:
            d = json.load(f)
        return (d["components"], "") if isinstance(d.get("components"), dict) and all(isinstance(v, dict) for v in d["components"].values()) else ({}, "estado sem a chave components (ou com um componente que não é objeto)")
    except (OSError, ValueError, KeyError, AttributeError):
        return {}, "estado ilegível (%s)" % p


def write_state(args, state, now):
    p = state_path(args)
    try:
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p + ".tmp", "w") as f:
            json.dump({"schema": SCHEMA, "at": iso(now), "components": state}, f, ensure_ascii=False, sort_keys=True, indent=1)
        os.replace(p + ".tmp", p)
        return True
    except OSError:
        return False


def silent(now):
    """-> True inside the silence window, False outside, None = NÃO SEI (the caller holds the line)."""
    # vazio → n/a (a clock always answers); falhou/ilegível → None: quiet_hours.py did not load, or NIGHT_START_HOUR / NIGHT_END_HOUR is not a number
    if Q is None:
        return None
    t = calendar.timegm(now.timetuple())
    try:
        return Q.window_overlap_seconds(t, t + 1) > 0
    except ValueError:
        return None


def compose(results, beads, failed, cut=0):
    over = [m for m in results if m["triggers"]]
    unread = [m for m in results if m["state"] != "ok"]
    head = "%d de %d acima do limite (>%d minor, >%d dias, ou release de segurança)%s" % (len(over), len(results), LIMIT_MINORS, LIMIT_DAYS, "; %d sem leitura completa" % len(unread) if unread else "")
    return [head] + [brief(m) + (" → " + beads[m["id"]] if beads.get(m["id"]) else "") for m in results] + (["⚠ bead NÃO aberta/atualizada: %s (a próxima rodada tenta de novo)" % ", ".join(failed)] if failed else []) + (
        ["⚠ prazo da rodada (%d s) esgotado: %d chamada(s) cortada(s) ou nem iniciada(s); o que ficou sem leitura está PARCIAL/NÃO MEDIDO acima e a próxima rodada tenta de novo" % (RUN_BUDGET, cut)] if cut else [])


def deliver(args, subject, body):
    """-> {notify, mail}: enviado | falhou | nao-rodou. Each channel is tried whatever the other did."""
    out = {}
    for ch, argv in (("notify", [args.notify, "-t", TITLE, "-p", PRIO, body]), ("mail", [args.gc, "mail", "send", args.mayor, "-s", subject, "-m", body])):
        rc, _ = run(argv, SEND_TIMEOUT)
        out[ch] = "enviado" if rc == 0 else "nao-rodou" if rc is None else "falhou"
    return out


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError(message)


def main(argv=None):
    ap = Parser(add_help=False)
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--now")
    ap.add_argument("--city", default=os.environ.get("GC_CITY_PATH") or os.environ.get("GC_CITY") or DEFAULT_CITY)
    ap.add_argument("--gh", default=os.environ.get("UDW_GH") or "gh")
    ap.add_argument("--bd", default=os.environ.get("UDW_BD") or "bd")
    ap.add_argument("--gc", default=os.environ.get("UDW_GC") or "gc")
    ap.add_argument("--dolt", default=os.environ.get("UDW_DOLT") or "dolt")
    ap.add_argument("--notify", default=os.environ.get("NOTIFY_BIN") or os.path.expanduser("~/.local/bin/notify"))
    ap.add_argument("--mayor", default="mayor")
    try:
        args = ap.parse_args(argv)
        now = datetime.datetime.strptime(args.now, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC) if args.now else datetime.datetime.now(UTC).replace(microsecond=0)
    except ValueError:
        sys.stderr.write(USAGE + "\n")
        return 64
    _RUN.update(deadline=time.monotonic() + RUN_BUDGET, cut=0)  # the budget starts here; cycle() ends it when the work is over, so the sends keep the reserve RUN_BUDGET left them
    try:
        return cycle(args, now)
    finally:
        _RUN["deadline"] = None  # also when cycle raised: nothing after this run (a test, a REPL) inherits a spent budget


def cycle(args, now):
    """One run: measure the four, (--apply) open/update the beads and write the state, compose the line, (--apply, outside the silence window) send it. -> the exit code."""
    results = [measure_safe(args, now, *c) for c in COMPONENTS]
    state, state_why = read_state(args)
    actions, beads, failed = {}, {}, []
    for m in results:
        if args.apply and m["triggers"]:
            text, bid, ok = act(args, now, m, state)
            actions[m["id"]], beads[m["id"]] = text, bid
            if not ok:
                failed.append(m["name"])
    _RUN["deadline"] = None  # the work is over: the sends below keep their own SEND_TIMEOUT, which RUN_BUDGET left room for
    wrote = write_state(args, state, now) if args.apply and actions else None
    lines = compose(results, beads, failed, _RUN["cut"])
    held = silent(now)
    subject = "Upstreams: %s" % lines[0]
    delivery = deliver(args, subject, "\n".join(lines)) if args.apply and held is False else None
    complete = all(m["state"] == "ok" for m in results)
    rep = {"schema": SCHEMA, "slice": SLICE, "mode": "apply" if args.apply else "dry-run", "now": iso(now), "complete": complete, "silence": {"held": held}, "state_note": state_why or None, "state_written": wrote,
           "components": [dict(m, since=iso(m["since"]) if m["since"] else None, latest_at=iso(m["latest_at"]) if m["latest_at"] else None) for m in results], "actions": actions, "beads": beads, "message": "\n".join(lines), "delivery": delivery}
    if args.json:
        sys.stdout.write(json.dumps(rep, ensure_ascii=False, sort_keys=True, indent=1) + "\n")
    else:
        sys.stdout.write("%s\n%s\n" % (TITLE, "\n".join(lines)) + "".join("  [%s] %s\n" % (k, v) for k, v in sorted(actions.items())) + ("aviso: %s (pode repetir um comentário; nenhuma bead deixa de abrir por isso)\n" % state_why if state_why else "") + (
            "dry-run: nada foi aberto nem enviado; --apply abre/atualiza as beads e manda notify + mail ao Mayor\n" if not args.apply else
            "adiado: não consegui ler a janela de silêncio; a linha NÃO foi enviada\n" if held is None else "adiado: dentro da janela de silêncio; a linha NÃO foi enviada\n" if held else
            "notify %s · mail %s\n" % (delivery["notify"], delivery["mail"])))
    sent_bad = bool(delivery) and set(delivery.values()) != {"enviado"}
    return 1 if failed or sent_bad or wrote is False else 2 if held is None or not complete else 0


def entry(argv=None):
    """main() with a net under it: an exception nobody planned is exit 70 with the traceback on stderr."""
    try:
        return main(argv)
    except Exception:  # noqa: BLE001 - anything unplanned is a bug of this script: say so loudly
        sys.stderr.write("upstream-drift-watch: ERRO INESPERADO (bug do script). Se foi depois de --apply, beads e envio podem ter saído.\n%s" % traceback.format_exc())
        return 70


if __name__ == "__main__":
    sys.exit(entry())
