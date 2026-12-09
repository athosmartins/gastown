#!/usr/bin/env bash
# gate-label-reads-no-list.selftest.sh (ga-nvd46nx.1, 2026-12-09) — the REPRO of the bug, locked before the fix.
#
# Proves: the gate's per-run / per-state label reads are NOT asked of `bd list`.
#
# ROOT CAUSE (ga-mvarrlj, measured 09/12 on Dolt `hq`, 59,670 issues / 233,612 labels): `bd list -l A -l B`
# is not a label lookup. bd wraps it in one hydrate query that LEFT JOINs `leases` and GROUP BYs the WHOLE
# labels / dependencies / comments tables before the label filter reaches it: 8-10 s per call on a quiet
# server (re-measured 09/12 22:05: 8.3 s for the running runs, 10.2 s for the open verdict beads, against
# 1.7 s for the same answer straight from `labels`), past the 30 s client read_timeout under 9 wa-workers
# ("verdict-bead query ... failed"). ga-mvarrlj moved ONE read (Phase C's per-run verdict list) off `bd list`;
# the others still ask it, every sweep / every verdict that closes:
#   - the dispatcher's mid-sweep confirm reads (_gate_midsweep_read: open verdicts, closed verdicts since the
#     oldest run, running runs) — twice per closed verdict, plus twice per Phase C with 2+ runs;
#   - the recovery watchdog's per-run verdict reads (_run_verdicts, _run_pending_reviewers,
#     _close_pending_verdicts_for_run) — once per in-flight run per cycle.
#
# What this suite pins (behaviour, not text):
#   A. dispatcher: _gate_midsweep_read issues NO `bd list` call, and still answers right — id + status + labels,
#      the default hiding of closed beads, `--status closed --closed-after`, AND-ed labels, ephemeral (wisp)
#      beads, a genuine `[]`;
#   B. dispatcher third state: a read that FAILS (rc 1, garbage, an error object, rows without the columns)
#      returns rc != 0 with nothing on stdout — never `[]`;
#   C. watchdog: the three per-run verdict reads issue NO list call, and the answers equal what `bd list`
#      gave (names, delivered, total, last delivered; the pending set; the open verdicts of a superseded run);
#   D. watchdog third state: a read that fails is (set(), -1, -1, None) / None / "nothing closed" — never an
#      empty answer.
#
# Strategy: a sqlite fixture backs BOTH faces of a stub `bd` (`sql` runs the query text the production code
# sent; `list` answers CORRECTLY, only "slowly in prod"), so the only thing that can fail A/C is the call itself.
# Exit 0 iff every assertion holds. Seam: QG_LABEL_READS_DISPATCHER / QG_LABEL_READS_WATCHDOG / QG_LABEL_READS_LIB
# point the checks at another copy (the old HEAD must fail).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_LABEL_READS_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
LIB="${QG_LABEL_READS_LIB:-$SELF_DIR/gate-verdict-query.lib.sh}"
WATCHDOG="${QG_LABEL_READS_WATCHDOG:-$SELF_DIR/../../../scripts/gate-recovery-watchdog.py}"

PASS=0; FAIL=0; FAILED=""
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; FAILED="${FAILED}\n  - ${1%%:*}"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected [$3], got [$2]"; fi; }

echo "== gate-label-reads-no-list.selftest =="
for need in python3 jq; do
  command -v "$need" >/dev/null 2>&1 || { echo "FATAL: $need not found" >&2; exit 2; }
done
[ -f "$DISPATCHER" ] && [ -f "$LIB" ] && [ -f "$WATCHDOG" ] || { echo "FATAL: dispatcher, lib or watchdog missing" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-label-reads-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"
DB="$WORK/fixture.db"; HELPER="$WORK/fx.py"; CALLS="$WORK/calls.log"; : > "$CALLS"
export FX_DB="$DB" FX_HELPER="$HELPER" FX_CALLS="$CALLS"

# One helper, two faces. `sql <db> <query>` mimics `bd sql --json`; `list <db> [flags]` mimics `bd list --json`
# for the same labels: closed beads hidden unless --all / --status closed, --closed-after is >=, rows carry
# id, status, assignee, updated_at, labels (ephemeral beads are in `wisps`, and --include-infra shows them).
cat > "$HELPER" <<'PYEOF'
import json, sqlite3, sys
mode, db = sys.argv[1], sys.argv[2]
con = sqlite3.connect(db)
if mode == "sql":
    try:
        cur = con.execute(sys.argv[3])
        cols = [d[0] for d in cur.description]
        print(json.dumps([dict(zip(cols, r)) for r in cur.fetchall()]))
    except sqlite3.Error as e:
        print(json.dumps({"error": "query error: %s" % e, "schema_version": 1}))
        sys.exit(1)
elif mode == "list":
    a = sys.argv[3:]
    want = [a[i + 1] for i, x in enumerate(a) if x == "-l"]
    status = a[a.index("--status") + 1] if "--status" in a else None
    after = a[a.index("--closed-after") + 1] if "--closed-after" in a else None
    show_all = "--all" in a
    out = []
    for lt, it in (("labels", "issues"), ("wisp_labels", "wisps")):
        ids = None
        for lab in want:
            s = {r[0] for r in con.execute("SELECT issue_id FROM %s WHERE label = ?" % lt, (lab,))}
            ids = s if ids is None else ids & s
        for i in sorted(ids or []):
            r = con.execute("SELECT status, assignee, updated_at, closed_at FROM %s WHERE id = ?" % it, (i,)).fetchone()
            if r is None:
                continue
            st, asg, upd, clo = r
            if status and st != status:
                continue
            if not show_all and not status and st == "closed":
                continue
            if after and not (clo and clo.replace("T", " ").rstrip("Z") >= after.replace("T", " ").rstrip("Z")):
                continue
            out.append({"id": i, "status": st, "assignee": asg, "updated_at": upd,
                        "labels": [x[0] for x in con.execute("SELECT label FROM %s WHERE issue_id = ? ORDER BY label" % lt, (i,))]})
    print(json.dumps(out))
PYEOF

python3 -I - "$DB" <<'PYEOF'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
for t in ("labels", "wisp_labels"):
    con.execute("CREATE TABLE %s (issue_id TEXT NOT NULL, label TEXT NOT NULL, PRIMARY KEY (issue_id, label))" % t)
    con.execute("CREATE INDEX idx_%s_label ON %s (label)" % (t, t))
for t in ("issues", "wisps"):
    con.execute("CREATE TABLE %s (id TEXT PRIMARY KEY, status TEXT, assignee TEXT, updated_at TEXT, closed_at TEXT)" % t)
V, R = "type:quality-gate-verdict", "type:quality-gate-run"
# (id, table, status, assignee, updated_at, closed_at, labels)
beads = [
    ("vb-closed-1", "issues", "closed", "rev-a", "2026-12-09T10:00:00Z", "2026-12-09T10:00:00Z", [V, "gate-run:ga-runA", "verdict:PASS"]),
    ("vb-closed-2", "issues", "closed", "rev-b", "2026-12-09T11:30:00Z", "2026-12-09T11:30:00Z", [V, "gate-run:ga-runA", "verdict:FAIL"]),
    ("vb-open-3",   "issues", "in_progress", "rev-c", "2026-12-09T09:00:00Z", None, [V, "gate-run:ga-runA", "verdict:pending"]),
    ("vb-old-4",    "issues", "closed", "rev-d", "2026-12-01T09:00:00Z", "2026-12-01T09:00:00Z", [V, "gate-run:ga-runC", "verdict:PASS"]),
    ("vb-other-5",  "issues", "open", None, "2026-12-09T09:00:00Z", None, [V, "gate-run:ga-runB"]),
    ("vb-prefix-6", "issues", "open", "rev-e", "2026-12-09T09:00:00Z", None, [V, "gate-run:ga-runAB"]),
    ("run-1",       "issues", "open", None, "2026-12-09T09:00:00Z", None, [R, "gate-status:running"]),
    ("run-2",       "issues", "closed", None, "2026-12-09T09:00:00Z", "2026-12-09T09:00:00Z", [R, "gate-status:running"]),
    ("run-3-wisp",  "wisps", "open", None, "2026-12-09T09:00:00Z", None, [R, "gate-status:running"]),
    ("run-4",       "issues", "open", None, "2026-12-09T09:00:00Z", None, [R, "gate-status:queued"]),
]
for bid, tbl, st, asg, upd, clo, labs in beads:
    con.execute("INSERT INTO %s VALUES (?,?,?,?,?)" % tbl, (bid, st, asg, upd, clo))
    for lab in labs:
        con.execute("INSERT INTO %s VALUES (?, ?)" % ("labels" if tbl == "issues" else "wisp_labels"), (bid, lab))
con.commit()
PYEOF

# ── A/B: the dispatcher's mid-sweep read ──────────────────────────────────────────────────────────────────
# A fresh bash per case: lib-only source of the dispatcher, the lib sourced from THIS tree (the dispatcher
# itself sources the one under the live city path), a stub `bd`, then the real _gate_midsweep_read.
run_midsweep() {   # $1 = failure mode (ok|fail|garbage|envelope|norows) ; rest = _gate_midsweep_read args. stdout: rc, then the output.
  local mode="$1"; shift
  FX_MODE="$mode" /bin/bash -c '
    set +e
    export TMPDIR="'"$TMPDIR"'"
    GATE_DISPATCHER_LIB_ONLY=1 source "'"$DISPATCHER"'" >/dev/null 2>&1 || { echo "FATAL-source"; exit 9; }
    set +e
    source "'"$LIB"'" >/dev/null 2>&1
    GC_CITY="'"$WORK"'/city"; mkdir -p "$GC_CITY"
    bd() {
      while [ "${1:-}" = "-C" ]; do shift 2; done
      echo "bd:${1:-}" >> "$FX_CALLS"
      case "$FX_MODE" in
        fail) return 1 ;;
        garbage) echo "Error: database is locked"; return 0 ;;
        envelope) echo "{\"error\":\"query error\",\"schema_version\":1}"; return 0 ;;
        norows) echo "[{\"x\":1}]"; return 0 ;;
      esac
      case "${1:-}" in
        sql)  shift; [ "${1:-}" = "--json" ] && shift; python3 -I "$FX_HELPER" sql "$FX_DB" "$1" ;;
        list) shift; python3 -I "$FX_HELPER" list "$FX_DB" "$@" ;;
        *) return 1 ;;
      esac
    }
    out=$(_gate_midsweep_read "$@"); rc=$?
    printf "%s\n%s\n" "$rc" "$out"
  ' _ "$@"
}
midsweep_ids() { echo "$1" | sed -n '2,$p' | jq -c '[.[] | .id] | sort' 2>/dev/null; }
midsweep_rc()  { echo "$1" | sed -n 1p; }

: > "$CALLS"
R=$(run_midsweep ok -l type:quality-gate-verdict)
eq "A1 open verdicts: rc 0" "$(midsweep_rc "$R")" "0"
eq "A1 open verdicts: every non-closed verdict bead, no closed one" "$(midsweep_ids "$R")" '["vb-open-3","vb-other-5","vb-prefix-6"]'
R=$(run_midsweep ok --status closed --closed-after 2026-12-09T09:30:00Z -l type:quality-gate-verdict)
eq "A2 closed since the oldest run: only closed beads closed on/after the bound" "$(midsweep_ids "$R")" '["vb-closed-1","vb-closed-2"]'
eq "A2 closed since the oldest run: status says closed" "$(echo "$R" | sed -n '2,$p' | jq -c '[.[].status] | unique' 2>/dev/null)" '["closed"]'
R=$(run_midsweep ok -l type:quality-gate-run -l gate-status:running)
eq "A3 running runs: labels are AND-ed, a closed run is hidden, an ephemeral (wisp) run is seen" "$(midsweep_ids "$R")" '["run-1","run-3-wisp"]'
eq "A4 row shape: id + status + labels (sorted)" "$(echo "$R" | sed -n '2,$p' | jq -c '[.[] | select(.id == "run-1")][0] | {id, status, labels}' 2>/dev/null)" '{"id":"run-1","status":"open","labels":["gate-status:running","type:quality-gate-run"]}'
R=$(run_midsweep ok -l gate-status:no-such-state)
eq "A5 a real empty answer is [] with rc 0" "$(midsweep_rc "$R") $(echo "$R" | sed -n '2,$p' | jq -c . 2>/dev/null)" "0 []"
eq "A6 NO 'bd list' call was made by any read above" "$(grep -c '^bd:list$' "$CALLS")" "0"
[ "$(grep -c '^bd:sql$' "$CALLS")" -ge 4 ] && ok "A6 the reads were answered by 'bd sql' (the label index)" || bad "A6 no 'bd sql' call recorded: the reads were answered some other way"

for m in fail garbage envelope norows; do
  R=$(run_midsweep "$m" -l type:quality-gate-verdict)
  rc=$(midsweep_rc "$R"); out=$(echo "$R" | sed -n '2,$p')
  if [ "$rc" != "0" ] && [ -z "$out" ]; then ok "B ($m): the read did not answer -> rc $rc and nothing on stdout (never [])"; else bad "B ($m): rc=$rc stdout=[$out] — an unanswered read must be rc != 0 with empty stdout"; fi
done

# ── C/D: the recovery watchdog's per-run verdict reads ────────────────────────────────────────────────────
python3 -I - "$WATCHDOG" "$HELPER" "$DB" <<'PYEOF'
import datetime, importlib.util, json, subprocess, sys

wd_path, helper, db = sys.argv[1], sys.argv[2], sys.argv[3]
spec = importlib.util.spec_from_file_location("grw", wd_path)
m = importlib.util.module_from_spec(spec)
sys.argv = ["grw"]                      # __name__ != "__main__": main() never runs
spec.loader.exec_module(m)

PASS = FAIL = 0
def ok(msg):
    global PASS; PASS += 1; print("  ✓ %s" % msg)
FAILED = []
def bad(msg):
    global FAIL; FAIL += 1; FAILED.append(msg.split(":")[0]); print("  ✗ %s" % msg)
def safe(f, *a):
    try:
        return f(*a)
    except Exception as e:   # a raise is the answer "crashed", not "empty"
        return "RAISED %s" % type(e).__name__
def eq(msg, got, want):
    ok(msg) if got == want else bad("%s: expected %r, got %r" % (msg, want, got))

class Done:
    def __init__(self, stdout, rc=0):
        self.stdout, self.returncode, self.stderr = stdout, rc, ""

calls, mode = [], {"v": "ok"}
def fake_sh(args, timeout=20, stdin=None):
    a = list(args)
    calls.append(a)
    if mode["v"] == "none":
        return None                                        # sh() returns None on an exception / timeout
    if mode["v"] == "fail":
        return Done("", 1)
    if mode["v"] == "garbage":
        return Done("Error: database is locked", 0)
    if mode["v"] == "envelope":
        return Done('{"error":"query error","schema_version":1}', 0)
    if mode["v"] == "norows":
        return Done('[{"x":1}]', 0)
    if "close" in a or "comment" in a:
        return Done("", 0)
    if "sql" in a:
        p = subprocess.run(["python3", "-I", helper, "sql", db, a[-1]], capture_output=True, text=True)
        return Done(p.stdout, p.returncode)
    if "list" in a:
        p = subprocess.run(["python3", "-I", helper, "list", db] + a[a.index("list") + 1:], capture_output=True, text=True)
        return Done(p.stdout, p.returncode)
    return Done("", 1)
m.sh = fake_sh
m._recovery_ledger = lambda *a, **k: None
m.GRW_ENABLED, m.GRW_SUPERSEDE_RECLAIM_VERDICTS_ENABLED, m.GRW_DRY_RUN = True, True, False

def list_calls():
    return [c for c in calls if "list" in c]
def sql_calls():
    return [c for c in calls if "sql" in c]
def reset(v="ok"):
    calls.clear(); mode["v"] = v

last = datetime.datetime(2026, 12, 9, 11, 30, 0, tzinfo=datetime.timezone.utc).timestamp()

reset()
names, delivered, total, ldv = m._run_verdicts("ga-runA")
eq("C1 _run_verdicts: reviewers, delivered, total, last delivered", (sorted(names), delivered, total, ldv), (["rev-a", "rev-b", "rev-c"], 2, 3, last))
eq("C1 _run_verdicts: NO list call", list_calls(), [])
eq("C1 _run_verdicts: a run id that is only a prefix of another does not leak in", m._run_verdicts("ga-runB")[2], 1)
eq("C1 _run_verdicts: a run with no verdict bead is a real 0, not a failure", m._run_verdicts("ga-none"), (set(), 0, 0, None))
if not sql_calls():
    bad("C1 _run_verdicts: no 'bd sql' call recorded — answered some other way")

reset()
eq("C2 _run_pending_reviewers: the reviewer with a verdict still open", m._run_pending_reviewers("ga-runA"), {"rev-c"})
eq("C2 _run_pending_reviewers: NO list call", list_calls(), [])

reset()
eq("C3 _close_pending_verdicts_for_run: closes only the still-open verdict bead", m._close_pending_verdicts_for_run("ga-runA", "test", "selftest"), ["vb-open-3"])
eq("C3 _close_pending_verdicts_for_run: NO list call", list_calls(), [])

for v in ("none", "fail", "garbage", "envelope", "norows"):
    reset(v)
    eq("D (%s) _run_verdicts: the read did not answer -> (set(), -1, -1, None), never an empty run" % v, safe(m._run_verdicts, "ga-runA"), (set(), -1, -1, None))
    reset(v)
    eq("D (%s) _run_pending_reviewers: -> None, never set()" % v, safe(m._run_pending_reviewers, "ga-runA"), None)
    reset(v)
    eq("D (%s) _close_pending_verdicts_for_run: closes nothing" % v, safe(m._close_pending_verdicts_for_run, "ga-runA", "test", "selftest"), [])
    eq("D (%s) no bd close was attempted" % v, [c for c in calls if "close" in c], [])

print("WATCHDOG PASS=%d FAIL=%d" % (PASS, FAIL))
for f in FAILED:
    print("  - %s" % f)
sys.exit(1 if FAIL else 0)
PYEOF
WRC=$?
[ "$WRC" -eq 0 ] || FAIL=$((FAIL+1))

echo
echo "PASS=$PASS FAIL=$FAIL (watchdog section rc=$WRC)"
[ -n "$FAILED" ] && printf "FAILED dispatcher assertions:%b\n" "$FAILED"
[ "$FAIL" -eq 0 ]
