#!/usr/bin/env bash
# gate-labeled-beads-lib.selftest.sh (ga-nvd46nx.1, 2026-12-09)
#
# Companion of gate-label-reads-no-list.selftest.sh (the locked repro: no `bd list` for the gate's label reads).
# That suite proves WHAT the reads answer; this one proves the lib function behind them and the dispatcher's wiring
# fail CLOSED, and that the safety nets around the fast path hold:
#
#   A. gate_labeled_beads_json refuses what it cannot splice into SQL (rc 2, NO bd call): an unknown state, no label,
#      a label with a quote / space / `;`, an empty label, a closed-after on a state that is not `closed`, a
#      closed-after that is not YYYY-MM-DDTHH:MM:SSZ, and an injection attempt;
#   B. every way `bd sql --json` can fail to answer (rc 1; rc 0 + garbage; rc 0 + error envelope; rc 0 + rows without
#      the columns; a row with a null status) is rc != 0 with EMPTY stdout — never `[]`;
#   C. the dispatcher wiring (_gate_midsweep_read): with the lib loaded a failed read is rc 1 and is NOT retried through
#      `bd list` (that call is the one that times out when Dolt is loaded); without the lib, or with a flag the
#      translation does not know, or a label that is not plain, it takes the old `bd list` path and SAYS so once on
#      stderr — a flag is never dropped silently, and a missing lib cannot pass for the fix being live;
#   D. the watchdog's row reader (_gate_run_rows) refuses a run id that is not a plain bead id without calling bd;
#   E. mutants: each guard above is removed from a scratch copy and must turn a case RED.
#
# Exit 0 iff every assertion holds.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
LIB="$SELF_DIR/gate-verdict-query.lib.sh"
WATCHDOG="$SELF_DIR/../../../scripts/gate-recovery-watchdog.py"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected [$3], got [$2]"; fi; }

echo "== gate-labeled-beads-lib.selftest =="
for need in python3 jq; do
  command -v "$need" >/dev/null 2>&1 || { echo "FATAL: $need not found" >&2; exit 2; }
done
[ -f "$DISPATCHER" ] && [ -f "$LIB" ] && [ -f "$WATCHDOG" ] || { echo "FATAL: dispatcher, lib or watchdog missing" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-labeled-lib-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export TMPDIR="$WORK/tmp"; mkdir -p "$TMPDIR"
DB="$WORK/fixture.db"; HELPER="$WORK/fx.py"; CALLS="$WORK/calls.log"; : > "$CALLS"
export FX_DB="$DB" FX_HELPER="$HELPER" FX_CALLS="$CALLS"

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
    print(json.dumps([{"id": "from-bd-list", "status": "open", "labels": []}]))
PYEOF
python3 -I - "$DB" <<'PYEOF'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
for t in ("labels", "wisp_labels"):
    con.execute("CREATE TABLE %s (issue_id TEXT NOT NULL, label TEXT NOT NULL, PRIMARY KEY (issue_id, label))" % t)
for t in ("issues", "wisps"):
    con.execute("CREATE TABLE %s (id TEXT PRIMARY KEY, status TEXT, assignee TEXT, updated_at TEXT, closed_at TEXT)" % t)
rows = [("b1", "issues", "open", None, ["x:1", "y:2"]), ("b2", "issues", "closed", "2026-12-09T10:00:00Z", ["x:1", "y:2"]),
        ("b3", "wisps", "in_progress", None, ["x:1", "y:2"]), ("b4", "issues", "open", None, ["x:1"])]
for bid, tbl, st, clo, labs in rows:
    con.execute("INSERT INTO %s VALUES (?,?,?,?,?)" % tbl, (bid, st, None, "2026-12-09T09:00:00Z", clo))
    for lab in labs:
        con.execute("INSERT INTO %s VALUES (?,?)" % ("labels" if tbl == "issues" else "wisp_labels"), (bid, lab))
con.commit()
PYEOF

# call_lib <lib-file> <failure mode> <args...>: stdout = rc line, then the output; the bd calls go to $CALLS.
call_lib() {
  local lib="$1" mode="$2"; shift 2
  FX_MODE="$mode" /bin/bash -c '
    set +e
    source "'"$lib"'" || exit 9
    GC_CITY="'"$WORK"'/city"
    bd() {
      while [ "${1:-}" = "-C" ]; do shift 2; done
      echo "bd:${1:-}" >> "$FX_CALLS"
      case "$FX_MODE" in
        fail) return 1 ;;
        garbage) echo "Error: database is locked"; return 0 ;;
        envelope) echo "{\"error\":\"query error\",\"schema_version\":1}"; return 0 ;;
        norows) echo "[{\"x\":1}]"; return 0 ;;
        nullstatus) echo "[{\"issue_id\":\"b1\",\"label\":\"x:1\",\"status\":null}]"; return 0 ;;
      esac
      case "${1:-}" in
        sql) shift; [ "${1:-}" = "--json" ] && shift; python3 -I "$FX_HELPER" sql "$FX_DB" "$1" ;;
        *) return 1 ;;
      esac
    }
    out=$(gate_labeled_beads_json "$@"); rc=$?
    printf "%s\n%s\n" "$rc" "$out"
  ' _ "$@"
}
rc_of()  { echo "$1" | sed -n 1p; }
out_of() { echo "$1" | sed -n '2,$p'; }

# ── positive control: the fixture answers what it should ──────────────────────────────────────────────────
: > "$CALLS"; R=$(call_lib "$LIB" ok open "" x:1 y:2)
eq "control: open + two labels (AND, ephemeral included)" "$(rc_of "$R") $(out_of "$R" | jq -c '[.[].id]' 2>/dev/null)" '0 ["b1","b3"]'
R=$(call_lib "$LIB" ok any "" x:1)
eq "control: any status, one label" "$(out_of "$R" | jq -c '[.[].id]' 2>/dev/null)" '["b1","b2","b3","b4"]'
R=$(call_lib "$LIB" ok closed "2026-12-09T09:30:00Z" x:1)
eq "control: closed on/after the bound" "$(out_of "$R" | jq -c '[.[].id]' 2>/dev/null)" '["b2"]'
R=$(call_lib "$LIB" ok closed "2026-12-09T10:30:00Z" x:1)
eq "control: closed, bound after the close -> a real []" "$(rc_of "$R") $(out_of "$R")" '0 []'

# ── A: refusals, no bd call ───────────────────────────────────────────────────────────────────────────────
refused() {   # $1 = description; rest = args
  local d="$1"; shift; : > "$CALLS"
  local R; R=$(call_lib "$LIB" ok "$@")
  if [ "$(rc_of "$R")" = "2" ] && [ -z "$(out_of "$R")" ] && [ ! -s "$CALLS" ]; then ok "A refused: $d (rc 2, nothing on stdout, no bd call)"; else bad "A refused: $d — rc=$(rc_of "$R") out=[$(out_of "$R")] calls=[$(cat "$CALLS")]"; fi
}
refused "unknown state" bogus "" x:1
refused "no label" open ""
refused "empty label" open "" ""
refused "label with a quote" open "" "x'1"
refused "label with a space" open "" "x 1"
refused "label with a semicolon" open "" "x;1"
refused "SQL injection through a label" open "" "x:1' OR '1'='1"
refused "closed-after on an open read" open "2026-12-09T09:30:00Z" x:1
refused "closed-after on an any read" any "2026-12-09T09:30:00Z" x:1
refused "closed-after that is a date only" closed "2026-12-09" x:1
refused "closed-after with an injection" closed "2026-12-09T09:30:00Z' OR '1'='1" x:1
refused "too few arguments" open

# ── B: unanswered reads ───────────────────────────────────────────────────────────────────────────────────
for m in fail garbage envelope norows nullstatus; do
  R=$(call_lib "$LIB" "$m" open "" x:1)
  if [ "$(rc_of "$R")" != "0" ] && [ -z "$(out_of "$R")" ]; then ok "B ($m): not answered -> rc $(rc_of "$R"), nothing on stdout (never [])"; else bad "B ($m): rc=$(rc_of "$R") out=[$(out_of "$R")]"; fi
done

# ── C: the dispatcher wiring ──────────────────────────────────────────────────────────────────────────────
midsweep() {   # $1 = lib-mode (with|without), $2 = failure mode, rest = args. Prints rc, a marker line, stdout, then stderr after ---
  local lib="$1" mode="$2"; shift 2
  FX_MODE="$mode" FX_LIB="$lib" /bin/bash -c '
    set +e
    export TMPDIR="'"$TMPDIR"'"
    GATE_DISPATCHER_LIB_ONLY=1 source "'"$DISPATCHER"'" >/dev/null 2>&1 || { echo FATAL-source; exit 9; }
    set +e
    unset -f gate_labeled_beads_json
    [ "$FX_LIB" = "with" ] && source "'"$LIB"'"
    GC_CITY="'"$WORK"'/city"; mkdir -p "$GC_CITY"
    warn() { printf "WARN %s\n" "$*" >&2; }
    bd() {
      while [ "${1:-}" = "-C" ]; do shift 2; done
      echo "bd:${1:-}" >> "$FX_CALLS"
      [ "$FX_MODE" = "fail" ] && return 1
      case "${1:-}" in
        sql) shift; [ "${1:-}" = "--json" ] && shift; python3 -I "$FX_HELPER" sql "$FX_DB" "$1" ;;
        list) shift; python3 -I "$FX_HELPER" list "$FX_DB" "$@" ;;
        *) return 1 ;;
      esac
    }
    out=$(_gate_midsweep_read "$@" 2>"'"$WORK"'/err.txt"); rc=$?
    printf "%s\n%s\n---\n" "$rc" "$out"; cat "'"$WORK"'/err.txt"
  ' _ "$@"
}
mrc() { echo "$1" | sed -n 1p; }
mout() { echo "$1" | sed -n '2,/^---$/p' | sed '$d'; }
merr() { echo "$1" | sed -n '/^---$/,$p' | sed '1d'; }

: > "$CALLS"; R=$(midsweep with ok -l x:1 -l y:2)
eq "C lib loaded: the read is answered by bd sql" "$(grep -c '^bd:sql$' "$CALLS") $(grep -c '^bd:list$' "$CALLS")" "1 0"
eq "C lib loaded: rows are {id,status,labels}" "$(mout "$R" | jq -c 'map(keys|join(","))|unique' 2>/dev/null)" '["id,labels,status"]'
eq "C lib loaded: nothing on stderr" "$(merr "$R")" ""

: > "$CALLS"; R=$(midsweep with fail -l x:1)
eq "C lib loaded + sql fails: rc 1, nothing on stdout" "$(mrc "$R") [$(mout "$R")]" "1 []"
eq "C lib loaded + sql fails: NOT retried through bd list" "$(grep -c '^bd:list$' "$CALLS")" "0"

: > "$CALLS"; R=$(midsweep without ok -l x:1)
eq "C lib NOT loaded: falls back to bd list" "$(grep -c '^bd:list$' "$CALLS") $(grep -c '^bd:sql$' "$CALLS")" "1 0"
case "$(merr "$R")" in *"slow \`bd list\`"*"not loaded"*) ok "C lib NOT loaded: says so on stderr" ;; *) bad "C lib NOT loaded: no warning on stderr: [$(merr "$R")]" ;; esac

: > "$CALLS"; R=$(midsweep with ok -l x:1 --limit 5)
eq "C a flag the translation does not know: bd list, not dropped" "$(grep -c '^bd:list$' "$CALLS") $(grep -c '^bd:sql$' "$CALLS")" "1 0"
case "$(merr "$R")" in *"flags this step does not translate: -l x:1 --limit 5"*) ok "C unknown flag: says which flags on stderr" ;; *) bad "C unknown flag: no/other warning: [$(merr "$R")]" ;; esac

: > "$CALLS"; R=$(midsweep with ok -l "x 1")
eq "C a label that is not plain: bd list (never spliced into SQL)" "$(grep -c '^bd:list$' "$CALLS") $(grep -c '^bd:sql$' "$CALLS")" "1 0"
: > "$CALLS"; R=$(midsweep with ok --status open -l x:1)
eq "C --status other than closed: bd list" "$(grep -c '^bd:list$' "$CALLS") $(grep -c '^bd:sql$' "$CALLS")" "1 0"
: > "$CALLS"; R=$(midsweep with ok -l)
eq "C a dangling -l: bd list" "$(grep -c '^bd:list$' "$CALLS") $(grep -c '^bd:sql$' "$CALLS")" "1 0"
: > "$CALLS"; R=$(midsweep with ok --status closed --closed-after 2026-12-09T09:30:00Z -l x:1)
eq "C --status closed --closed-after: answered by bd sql" "$(grep -c '^bd:sql$' "$CALLS") $(mout "$R" | jq -c '[.[].id]' 2>/dev/null)" '1 ["b2"]'

# ── D: the watchdog's row reader ──────────────────────────────────────────────────────────────────────────
D_OUT=$(python3 -I - "$WATCHDOG" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("grw", sys.argv[1]); m = importlib.util.module_from_spec(spec)
sys.argv = ["grw"]; spec.loader.exec_module(m)
seen = []
m.sh = lambda args, timeout=20, stdin=None: seen.append(args)
res = [m._gate_run_rows(x) for x in ("", "ga-x'y", "ga x", "ga;x", "ga-é", None, 5)]
print(res, len(seen))
PYEOF
)
eq "D _gate_run_rows: a run id that is not a plain bead id -> None, no bd call" "$D_OUT" "[None, None, None, None, None, None, None] 0"

# ── E: mutants ────────────────────────────────────────────────────────────────────────────────────────────
MUT="$WORK/mut"; mkdir -p "$MUT"
mutant() {   # $1 = name, $2 = python expression body that edits `s`, $3 = check function name (must go RED)
  local name="$1" edit="$2" check="$3"
  python3 -I - "$LIB" "$MUT/$name.lib.sh" "$edit" <<'PYEOF'
import sys
s = open(sys.argv[1]).read(); o = s
exec(sys.argv[3])
assert s != o, "mutant did not change the lib"
open(sys.argv[2], "w").write(s)
PYEOF
  [ -f "$MUT/$name.lib.sh" ] || { bad "E mutant $name could not be built"; return; }
  if "$check" "$MUT/$name.lib.sh"; then bad "E mutant $name SURVIVED (no case turned red)"; else ok "E mutant $name is caught"; fi
}
chk_shape()  { local R; R=$(call_lib "$1" norows open "" x:1); [ "$(rc_of "$R")" != "0" ] && [ -z "$(out_of "$R")" ]; }
chk_label()  { local R; : > "$CALLS"; R=$(call_lib "$1" ok open "" "x:1' OR '1'='1"); [ "$(rc_of "$R")" = "2" ] && [ ! -s "$CALLS" ]; }
chk_after()  { local R; : > "$CALLS"; R=$(call_lib "$1" ok open "2026-12-09T09:30:00Z" x:1); [ "$(rc_of "$R")" = "2" ] && [ ! -s "$CALLS" ]; }
chk_fmt()    { local R; : > "$CALLS"; R=$(call_lib "$1" ok closed "2026-12-09" x:1); [ "$(rc_of "$R")" = "2" ] && [ ! -s "$CALLS" ]; }
chk_state()  { local R; : > "$CALLS"; R=$(call_lib "$1" ok bogus "" x:1); [ "$(rc_of "$R")" = "2" ] && [ ! -s "$CALLS" ]; }
chk_status() { local R; R=$(call_lib "$1" nullstatus open "" x:1); [ "$(rc_of "$R")" != "0" ] && [ -z "$(out_of "$R")" ]; }
chk_wisp()   { local R; R=$(call_lib "$1" ok open "" x:1 y:2); [ "$(out_of "$R" | jq -c '[.[].id]' 2>/dev/null)" = '["b1","b3"]' ]; }
mutant no-row-shape-check 's = s.replace("printf \x27%s\x27 \"$rows\" | jq -e \x27type == \"array\" and all(.[]; (.issue_id | type == \"string\") and (.label | type == \"string\") and (.status | type == \"string\"))\x27 >/dev/null 2>&1 || return 1", ":", 1)' chk_shape
mutant no-label-guard 's = s.replace("''|*[!A-Za-z0-9._:-]*) return 2 ;;\n    esac\n    sub_a", "*) ;;\n    esac\n    sub_a", 1)' chk_label
mutant after-on-any-state 's = s.replace("[ \"$state\" = \"closed\" ] || return 2", ":", 1)' chk_after
mutant no-after-format-guard 's = s.replace("      *) return 2 ;;\n    esac\n    # Dolt", "      *) ;;\n    esac\n    # Dolt", 1)' chk_fmt
mutant any-state-accepted 's = s.replace("    *)      return 2 ;;\n  esac\n  if [ -n \"$after\" ]", "    *)      cond=\"\" ;;\n  esac\n  if [ -n \"$after\" ]", 1)' chk_state
mutant no-status-check 's = s.replace(" and (.status | type == \"string\")", "", 1)' chk_status
mutant no-wisp-branch 's = s.replace("UNION ALL SELECT l.issue_id AS issue_id, l.label AS label, i.status AS status FROM wisp_labels l JOIN wisps i ON i.id = l.issue_id WHERE 1 = 1${sub_b} ${cond} ", "", 1)' chk_wisp

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
