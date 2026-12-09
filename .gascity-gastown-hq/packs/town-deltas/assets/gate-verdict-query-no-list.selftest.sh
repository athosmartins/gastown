#!/usr/bin/env bash
# gate-verdict-query-no-list.selftest.sh (ga-mvarrlj, 2026-12-09)
#
# Proves: Phase C reads a gate run's verdict beads WITHOUT `bd list`.
#
# ROOT CAUSE it guards (measured live 09/12, Dolt `hq`, 59,670 issues / 233,612 labels):
#   `bd list -l A -l B` is not a label lookup. bd wraps it in one hydrate query that
#   LEFT JOINs `leases` and aggregates the WHOLE labels / dependencies / comments tables
#   (GROUP BY issue_id over every row) before the label filter reaches them. With 9
#   wa-workers on the same Dolt that one call took 34.8 s, past the client read_timeout
#   (30 s): "invalid connection", Phase C logs "verdict-bead query ... failed this sweep"
#   and the run is neither opened nor closed. The same label lookup done directly
#   against `labels` (idx_labels_label) answers in 1-5 s on the same server, same minute.
#   Phase C asks that question once per open gate run, every sweep.
#
# What this suite pins (behaviour, not text):
#   1. the per-run verdict read issues NO `bd list` call at all;
#   2. it still finds OPEN and CLOSED verdict beads (a delivered verdict is a closed bead),
#      the E5 extra labels, and orders by reviewer-index;
#   3. it finds ONLY this run's verdict beads (not another run's, not a run whose id merely
#      starts with this one, not a non-verdict bead that carries the run label);
#   4. third state: a failed read is "query failed, retry next sweep", never "ZERO verdict
#      beads" (died before Step 7), also when the read exits 0 but returns no row array;
#      a genuine empty answer still says ZERO;
#   5. a run id that is not a plain bead id never reaches the database (inert, "failed").
#
# Strategy: extract the live "phase-c-verdict-rehydrate" block from the dispatcher and run
# it under `set -euo pipefail` on /bin/bash with a `bd` stub. The stub backs both `list`
# and `sql` with the SAME sqlite fixture and answers `list` CORRECTLY (just slowly in prod),
# so the only thing that can fail assertion 1 is the call itself. `sql` runs the query text
# the production code sent, against the fixture, so assertions 2-3 test what the query
# MEANS. The fast-path lib is sourced when present (the dispatcher sources it the same way).
#
# Exit 0 iff every assertion holds.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
LIB="$SELF_DIR/gate-verdict-query.lib.sh"
REAL_BASH="/bin/bash"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

echo "== gate-verdict-query-no-list.selftest =="

for need in python3 jq; do
  command -v "$need" >/dev/null 2>&1 || { echo "FATAL: $need not found" >&2; exit 2; }
done
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -x "$REAL_BASH" ] || { echo "FATAL: $REAL_BASH not found" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-vq-nolist-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
DB="$WORK/fixture.db"
HELPER="$WORK/fx.py"

# One helper, two faces: `sql <db> <query>` mimics `bd sql --json` (row objects, rc 1 + error
# object on a SQL error); `list <db> -l A -l B ...` mimics the `bd list --json` answer for the
# same labels (id + labels per bead, every status).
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
    want = [sys.argv[i + 1] for i, a in enumerate(sys.argv) if a == "-l"]
    ids = None
    for lab in want:
        s = {r[0] for r in con.execute("SELECT issue_id FROM labels WHERE label = ?", (lab,))}
        ids = s if ids is None else ids & s
    out = []
    for i in sorted(ids or []):
        out.append({"id": i, "status": "x",
                    "labels": [r[0] for r in con.execute("SELECT label FROM labels WHERE issue_id = ? ORDER BY label", (i,))]})
    print(json.dumps(out))
PYEOF

python3 -I - "$DB" <<'PYEOF'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE labels (issue_id TEXT NOT NULL, label TEXT NOT NULL, PRIMARY KEY (issue_id, label))")
con.execute("CREATE INDEX idx_labels_label ON labels (label)")
V = "type:quality-gate-verdict"
beads = {
    # run ga-runA: one delivered (closed) verdict, one pending, one E5 extra
    "vb-closed-1": [V, "gate-run:ga-runA", "reviewer-index:1", "verdict:PASS"],
    "vb-open-2":   [V, "gate-run:ga-runA", "reviewer-index:2", "verdict:pending"],
    "vb-e5-3":     [V, "gate-run:ga-runA", "reviewer-index:3", "e5-extra", "verdict:pending"],
    # noise that must NOT be returned for ga-runA
    "vb-other-run":   [V, "gate-run:ga-runB", "reviewer-index:1"],
    "vb-prefix-run":  [V, "gate-run:ga-runAB", "reviewer-index:1"],
    "marker-same-run": ["type:quality-gate-marker", "gate-run:ga-runA"],
}
for bid, labs in beads.items():
    for lab in labs:
        con.execute("INSERT INTO labels VALUES (?, ?)", (bid, lab))
con.commit()
PYEOF

extract_block() {
  local file="$1" name="$2"
  sed -n "/# SELFTEST-EXTRACT ${name}: BEGIN/,/# SELFTEST-EXTRACT ${name}: END/p" "$file" \
    | sed '1d;$d'
}
BLOCK="$(extract_block "$DISPATCHER" "phase-c-verdict-rehydrate")"
[ -n "$BLOCK" ] || { echo "FATAL: could not extract phase-c-verdict-rehydrate block" >&2; exit 2; }

# run_case <run-id> <sql-mode: ok|fail|notarray|garbage> <log>
# The log gets one line per event: `bd:<subcommand>` for each bd call, `sqltext:<query>`,
# `warn:`/`log:` for the block's own messages, `COLLECT ids=...` when it reaches collect.
run_case() {
  local run_id="$1" mode="$2" log="$3"
  : > "$log"
  "$REAL_BASH" -c '
    set -euo pipefail
    GC_CITY="/fake/city"; GATE_RUN_ID="$1"; LOG="$2"; MODE="$3"; DB="$4"; HELPER="$5"; LIB="$6"
    GATE_E5_LIB_OK=0
    if [ -r "$LIB" ]; then source "$LIB"; fi
    bd() {
      local a sub="" last=""
      for a in "$@"; do
        case "$a" in list|sql|show|create) [ -z "$sub" ] && sub="$a" ;; esac
        last="$a"
      done
      echo "bd:$sub" >> "$LOG"
      case "$sub" in
        list|sql)
          [ "$sub" = sql ] && echo "sqltext:$last" >> "$LOG"
          # the same failure injection for both read paths, so section 4 judges the code
          # under test and not which command it happened to pick
          case "$MODE" in
            fail)     # real bd: `sql --json` puts the error ENVELOPE on stdout (rc 1); `list` fails on stderr
                      if [ "$sub" = sql ]; then echo "{\"error\":\"query error: invalid connection\",\"schema_version\":1}"
                      else echo "invalid connection" >&2; fi
                      return 1 ;;
            notarray) echo "{\"error\":\"not rows\",\"schema_version\":1}"; return 0 ;;
            garbage)  echo "this is not json"; return 0 ;;
          esac
          if [ "$sub" = list ]; then python3 -I "$HELPER" list "$DB" "$@"; else python3 -I "$HELPER" sql "$DB" "$last"; fi ;;
        show) echo "{\"assignee\":\"fake-session\"}" ;;
        *) return 0 ;;
      esac
    }
    warn() { echo "warn:$*" >> "$LOG"; }
    log()  { echo "log:$*" >> "$LOG"; }
    gate_collect_verdicts() { echo "COLLECT ids=${VERDICT_BEAD_IDS[*]}" >> "$LOG"; }
    for _dummy in 1; do
      '"$BLOCK"'
    done
    echo "REACHED_END" >> "$LOG"
    printf "%s" "${GATE_E5_RUN_VB_JSON:-}" > "$LOG.e5json"
  ' _ "$run_id" "$log" "$mode" "$DB" "$HELPER" "$LIB" >/dev/null 2>&1
  return $?
}

echo "── 1. Run with an open, a closed and an E5-extra verdict bead ──"
L1="$WORK/c1.log"
run_case "ga-runA" ok "$L1"; RC=$?
echo "    log: $(tr '\n' '|' < "$L1" | cut -c1-260)"
if grep -q '^bd:list$' "$L1"; then
  bad "the per-run verdict read issued \`bd list\` (34.8 s in prod: bd hydrates the whole labels/deps/comments tables)"
else
  ok "no \`bd list\` call for the per-run verdict read"
fi
if grep -q '^bd:sql$' "$L1"; then ok "the read went through \`bd sql\` (label index)"; else bad "no \`bd sql\` call was made"; fi
[ "$RC" -eq 0 ] && ok "block exits 0" || bad "block exited $RC"
if grep -q '^COLLECT ids=vb-closed-1 vb-open-2 vb-e5-3$' "$L1"; then
  ok "finds the closed, the open and the E5 bead, ordered by reviewer-index (1,2,3)"
else
  bad "wrong verdict set/order, got: $(grep '^COLLECT' "$L1" | head -1)"
fi
if grep -q '^warn:.*ZERO verdict beads' "$L1"; then bad "a run with verdict beads was reported as ZERO verdict beads"; fi
if [ -r "$L1.e5json" ] && jq -e 'any(.[]?; .id=="vb-e5-3" and (.labels|index("e5-extra")))' "$L1.e5json" >/dev/null 2>&1; then
  ok "the run list handed to the E5 rehydrate keeps ids and labels (e5-extra visible)"
else
  bad "the run list handed to the E5 rehydrate lost the e5-extra bead or its labels"
fi

echo "── 2. Only THIS run's verdict beads (not another run, not a prefix run, not a non-verdict bead) ──"
if grep -q '^COLLECT ids=' "$L1" && ! grep '^COLLECT' "$L1" | grep -qE 'vb-other-run|vb-prefix-run|marker-same-run'; then
  ok "other run / run-id prefix / non-verdict bead with the run label are all excluded"
else
  bad "the verdict set leaked a bead of another run or a non-verdict bead: $(grep '^COLLECT' "$L1" | head -1)"
fi

echo "── 3. Genuine empty answer (run with no verdict beads) still means ZERO ──"
L3="$WORK/c3.log"
run_case "ga-runC" ok "$L3"; RC=$?
echo "    log: $(tr '\n' '|' < "$L3" | cut -c1-260)"
if grep -q '^warn:.*ZERO verdict beads' "$L3" && ! grep -q '^COLLECT' "$L3"; then
  ok "empty answer → 'ZERO verdict beads' warning, collect not reached (died-before-Step-7 still detected)"
else
  bad "empty answer was not read as ZERO verdict beads"
fi

echo "── 4. THIRD STATE: a failed read must NOT read as 'ZERO verdict beads' ──"
for mode in fail notarray garbage; do
  LF="$WORK/c4-$mode.log"
  run_case "ga-runA" "$mode" "$LF"; RC=$?
  echo "    [$mode] log: $(tr '\n' '|' < "$LF" | cut -c1-200)"
  if grep -q '^log:.*verdict-bead query for gate-run ga-runA failed this sweep' "$LF" \
     && ! grep -q '^warn:.*ZERO verdict beads' "$LF" && ! grep -q '^COLLECT' "$LF"; then
    ok "[$mode] → 'query failed, will retry', no death claim, collect not reached"
  else
    bad "[$mode] was not treated as a failed read (death claim or collect reached)"
  fi
done

echo "── 5. A run id that is not a plain bead id never reaches the database ──"
for hostile in "ga-x' OR '1'='1" 'ga-x"; DROP TABLE labels; --' "ga-x y" ""; do
  LH="$WORK/c5.log"
  run_case "$hostile" ok "$LH"; RC=$?
  if grep -q '^log:.*failed this sweep' "$LH" && ! grep -q '^COLLECT' "$LH" && ! grep -q '^warn:.*ZERO verdict beads' "$LH" \
     && ! grep -q "^sqltext:.*\(DROP TABLE\|OR '1'\)" "$LH"; then
    ok "run id [$hostile] → inert (read refused as failed, nothing sent)"
  else
    bad "run id [$hostile] was not refused: $(tr '\n' '|' < "$LH" | cut -c1-200)"
  fi
done

echo ""
echo "== gate-verdict-query-no-list: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
