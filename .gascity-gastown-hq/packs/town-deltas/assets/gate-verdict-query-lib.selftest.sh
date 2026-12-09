#!/usr/bin/env bash
# gate-verdict-query-lib.selftest.sh (ga-mvarrlj, 2026-12-09)
#
# Companion of gate-verdict-query-no-list.selftest.sh (the locked repro). That one proves the
# dispatcher block no longer asks `bd list`; THIS one proves the read it asks instead
# (gate_verdict_beads_json, gate-verdict-query.lib.sh) is right, and that it fails closed:
#
#   A. the lib on its own, against a sqlite fixture standing in for Dolt's `labels`:
#      shape, visibility (every status is in `labels`; no 50-row default), exclusion of other
#      runs / run-id prefixes / non-verdict beads, a genuine `[]`, and THE THIRD STATE: every way
#      `bd sql --json` can fail to answer (rc 1 + envelope on stdout, killed after printing `[]`,
#      rc 0 + envelope, rc 0 + rows without the columns) returns rc != 0 with EMPTY stdout, so the
#      caller can never read it as "no verdict beads";
#   B. the wiring: the dispatcher's own `verdict-query-lib-load` block defines the function when the
#      lib is there, says so on stderr when it is not (the slow `bd list` fallback must not pass for
#      the fix being live), and the fallback path rejects a non-array answer;
#   C. mutants: each guard above is removed from a scratch copy and must turn a case RED.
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

echo "== gate-verdict-query-lib.selftest =="
for need in python3 jq; do
  command -v "$need" >/dev/null 2>&1 || { echo "FATAL: $need not found" >&2; exit 2; }
done
[ -f "$DISPATCHER" ] && [ -f "$LIB" ] || { echo "FATAL: dispatcher or lib missing in $SELF_DIR" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-vq-lib-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
DB="$WORK/fixture.db"; HELPER="$WORK/fx.py"; CALLS="$WORK/calls.log"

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
    print(json.dumps([{"id": i, "labels": [r[0] for r in con.execute("SELECT label FROM labels WHERE issue_id = ? ORDER BY label", (i,))]} for i in sorted(ids or [])]))
PYEOF

python3 -I - "$DB" <<'PYEOF'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE labels (issue_id TEXT NOT NULL, label TEXT NOT NULL, PRIMARY KEY (issue_id, label))")
V = "type:quality-gate-verdict"
beads = {
    "vb-closed-1": [V, "gate-run:ga-runA", "reviewer-index:1", "verdict:PASS"],
    "vb-open-2":   [V, "gate-run:ga-runA", "reviewer-index:2", "verdict:pending"],
    "vb-other-run":   [V, "gate-run:ga-runB", "reviewer-index:1"],
    "vb-prefix-run":  [V, "gate-run:ga-runAB", "reviewer-index:1"],
    "marker-same-run": ["type:quality-gate-marker", "gate-run:ga-runA"],
}
# a run with more verdict beads than bd list's default row limit (50): the count decides "died before Step 7"
for n in range(120):
    beads["vb-big-%03d" % n] = [V, "gate-run:ga-runBig", "reviewer-index:%d" % (n + 1)]
for bid, labs in beads.items():
    for lab in labs:
        con.execute("INSERT INTO labels VALUES (?, ?)", (bid, lab))
con.commit()
PYEOF

# lib_case <lib-file> <run-id> <mode>  -> prints RC=<n>, OUT=<stdout>, CALLS=<n bd calls>
# modes: ok | fail (rc 1, error envelope on stdout - what `bd sql --json` really does) | rc1empty (prints [] then rc 1)
#        envelope0 (rc 0, error object) | drift (rc 0, rows without issue_id/label)
lib_case() {
  local lib="$1" run="$2" mode="$3"
  : > "$CALLS"
  "$REAL_BASH" -c '
    set -euo pipefail
    GC_CITY=/fake; LIB="$1"; RUN="$2"; MODE="$3"; DB="$4"; HELPER="$5"; CALLS="$6"
    source "$LIB"
    bd() {
      local a last=""; for a in "$@"; do last="$a"; done
      echo call >> "$CALLS"
      case "$MODE" in
        fail)      echo "{\"error\":\"query error: invalid connection\",\"schema_version\":1}"; return 1 ;;
        rc1empty)  echo "[]"; return 1 ;;
        envelope0) echo "{\"error\":\"not rows\",\"schema_version\":1}"; return 0 ;;
        drift)     echo "[{\"x\":1}]"; return 0 ;;
      esac
      python3 -I "$HELPER" sql "$DB" "$last"
    }
    set +e; OUT=$(gate_verdict_beads_json "$RUN"); RC=$?; set -e
    echo "RC=$RC"; echo "OUT=$OUT"
  ' _ "$lib" "$run" "$mode" "$DB" "$HELPER" "$CALLS" 2>&1
  echo "CALLS=$(wc -l < "$CALLS" | tr -d ' ')"
}
rc_of()  { printf '%s\n' "$1" | sed -n 's/^RC=//p'; }
out_of() { printf '%s\n' "$1" | sed -n 's/^OUT=//p'; }

echo "── A. the lib on its own ──"
R="$(lib_case "$LIB" ga-runA ok)"
if [ "$(rc_of "$R")" = 0 ] && [ "$(out_of "$R" | jq -c 'map(.id)')" = '["vb-closed-1","vb-open-2"]' ]; then
  ok "run A → its 2 verdict beads (closed + open), nothing of run B / run-id prefix AB / the non-verdict marker"
else bad "run A answer wrong: $(printf '%s' "$R" | tr '\n' '|' | cut -c1-200)"; fi
if [ "$(out_of "$R" | jq -c '.[0].labels')" = '["gate-run:ga-runA","reviewer-index:1","type:quality-gate-verdict","verdict:PASS"]' ]; then
  ok "each bead carries ALL its labels (verdict:PASS, reviewer-index, …) - the block sorts and the E5 rehydrate reads them"
else bad "labels of vb-closed-1 incomplete: $(out_of "$R" | jq -c '.[0]')"; fi
R="$(lib_case "$LIB" ga-runBig ok)"
if [ "$(rc_of "$R")" = 0 ] && [ "$(out_of "$R" | jq 'length')" = 120 ]; then
  ok "120 verdict beads → 120 returned (no row limit; bd list's default of 50 would have under-counted, ga-jnajhn)"
else bad "run Big: expected 120 beads, got $(out_of "$R" | jq 'length' 2>/dev/null) rc=$(rc_of "$R")"; fi
R="$(lib_case "$LIB" ga-runC ok)"
if [ "$(rc_of "$R")" = 0 ] && [ "$(out_of "$R")" = '[]' ]; then ok "a run with no verdict beads → rc 0 and []"
else bad "empty run: $(printf '%s' "$R" | tr '\n' '|' | cut -c1-200)"; fi

for mode in fail rc1empty envelope0 drift; do
  R="$(lib_case "$LIB" ga-runA "$mode")"
  if [ "$(rc_of "$R")" != 0 ] && [ -z "$(out_of "$R")" ]; then
    ok "[$mode] → rc $(rc_of "$R"), stdout EMPTY (cannot be read as 'no verdict beads')"
  else bad "[$mode] answered as if it had data: $(printf '%s' "$R" | tr '\n' '|' | cut -c1-200)"; fi
done
for hostile in "ga-x' OR '1'='1" "ga-x y" 'ga-x;DROP' ""; do
  R="$(lib_case "$LIB" "$hostile" ok)"
  if [ "$(rc_of "$R")" = 2 ] && [ "$(printf '%s\n' "$R" | sed -n 's/^CALLS=//p')" = 0 ]; then
    ok "run id [$hostile] → rc 2, bd never called"
  else bad "run id [$hostile] reached bd or answered: $(printf '%s' "$R" | tr '\n' '|' | cut -c1-160)"; fi
done

echo "── B. wiring in the dispatcher ──"
extract_block() { sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1" | sed '1d;$d'; }
LOAD_BLOCK="$(extract_block "$DISPATCHER" verdict-query-lib-load)"
if [ -z "$LOAD_BLOCK" ]; then bad "the dispatcher has no verdict-query-lib-load block"; fi
mkcity() { mkdir -p "$WORK/$1/packs/town-deltas/assets"; }
mkcity city-with; cp "$LIB" "$WORK/city-with/packs/town-deltas/assets/"
mkcity city-without
mkcity city-broken; printf 'return 1\n' > "$WORK/city-broken/packs/town-deltas/assets/gate-verdict-query.lib.sh"
run_load() {
  "$REAL_BASH" -c 'set -euo pipefail; GC_CITY="$1"; '"$LOAD_BLOCK"'
    echo "OK=$GATE_VQ_LIB_OK"; if declare -F gate_verdict_beads_json >/dev/null; then echo FN=yes; else echo FN=no; fi' _ "$WORK/$1" 2>&1
}
O="$(run_load city-with)"
if printf '%s' "$O" | grep -q '^OK=1$' && printf '%s' "$O" | grep -q '^FN=yes$' && ! printf '%s' "$O" | grep -q WARN; then
  ok "lib present → function defined, GATE_VQ_LIB_OK=1, no warning"
else bad "lib present but not loaded cleanly: $(printf '%s' "$O" | tr '\n' '|')"; fi
for c in city-without city-broken; do
  O="$(run_load $c)"
  if printf '%s' "$O" | grep -q '^OK=0$' && printf '%s' "$O" | grep -q '^FN=no$' && printf '%s' "$O" | grep -q 'WARN: gate-verdict-query.lib.sh did not load'; then
    ok "[$c] → not loaded, the dispatcher survives and SAYS the slow bd list is in use"
  else bad "[$c] silent or fatal: $(printf '%s' "$O" | tr '\n' '|')"; fi
done

# fallback path (lib NOT loaded): a non-array `bd list` answer is a failed read, not ZERO verdict beads
phase_c_block() { extract_block "$1" phase-c-verdict-rehydrate; }
run_fallback() {   # <dispatcher-file> <list-output>
  local blk; blk="$(phase_c_block "$1")"
  "$REAL_BASH" -c '
    set -euo pipefail
    GC_CITY=/fake; GATE_RUN_ID=ga-runA; LISTOUT="$1"
    bd() { case " $* " in *" list "*) printf "%s\n" "$LISTOUT" ;; *" show "*) echo "{\"assignee\":\"s\"}" ;; esac; }
    warn() { echo "warn:$*"; }; log() { echo "log:$*"; }
    gate_collect_verdicts() { echo "COLLECT"; }
    for _dummy in 1; do '"$blk"'
    done' _ "$2" 2>&1
}
O="$(run_fallback "$DISPATCHER" 'WARNING: something on stdout')"
if printf '%s' "$O" | grep -q 'failed this sweep' && ! printf '%s' "$O" | grep -q 'ZERO verdict beads'; then
  ok "fallback: a non-array \`bd list\` answer (rc 0) → 'failed this sweep', not 'ZERO verdict beads'"
else bad "fallback read a non-array answer as data: $(printf '%s' "$O" | tr '\n' '|' | cut -c1-200)"; fi
O="$(run_fallback "$DISPATCHER" '[{"id":"vb-1","labels":["reviewer-index:1"]}]')"
printf '%s' "$O" | grep -q '^COLLECT$' && ok "fallback: a real array still reaches collect" || bad "fallback broke the normal path: $(printf '%s' "$O" | tr '\n' '|')"

echo "── C. mutants (each guard removed from a scratch copy must turn a case RED) ──"
mutate_lib() {   # <name> <old> <new>  -> writes $WORK/mut-<name>.lib.sh ; returns 1 when the anchor is not exactly once
  python3 -I - "$LIB" "$WORK/mut-$1.lib.sh" "$2" "$3" <<'PYEOF'
import sys
src, dst, old, new = sys.argv[1:5]
c = open(src).read()
if c.count(old) != 1:
    print("ANCHOR count=%d for %r" % (c.count(old), old), file=sys.stderr); sys.exit(1)
open(dst, "w").write(c.replace(old, new))
PYEOF
}
# M1: drop the exit-code check (a read killed after printing `[]` would pass as "no verdict beads")
if mutate_lib rc 'rows=$(bd -C "$GC_CITY" sql --json "$q" 2>/dev/null) || return 1' 'rows=$(bd -C "$GC_CITY" sql --json "$q" 2>/dev/null) || true'; then
  R="$(lib_case "$WORK/mut-rc.lib.sh" ga-runA rc1empty)"
  [ "$(rc_of "$R")" = 0 ] && ok "mutant 'ignore bd exit code' is caught ([rc1empty] answers [])" || bad "mutant 'ignore bd exit code' SURVIVED"
else bad "could not build mutant 'ignore bd exit code' (lib shape changed?)"; fi
# M2: drop the row-shape check (rows without the columns would become {id:null})
if mutate_lib shape ' and all(.[]; (.issue_id | type == "string") and (.label | type == "string"))' ''; then
  R="$(lib_case "$WORK/mut-shape.lib.sh" ga-runA drift)"
  [ "$(rc_of "$R")" = 0 ] && ok "mutant 'no row-shape check' is caught ([drift] answers a null bead)" || bad "mutant 'no row-shape check' SURVIVED"
else bad "could not build mutant 'no row-shape check'"; fi
# M3: drop the run-id guard
if mutate_lib idguard "''|*[!A-Za-z0-9._-]*) return 2 ;;" "''|__never__) return 2 ;;"; then
  R="$(lib_case "$WORK/mut-idguard.lib.sh" "ga-x y" ok)"
  [ "$(printf '%s\n' "$R" | sed -n 's/^CALLS=//p')" != 0 ] && ok "mutant 'no run-id guard' is caught (bd reached with a bad id)" || bad "mutant 'no run-id guard' SURVIVED"
else bad "could not build mutant 'no run-id guard'"; fi
# M4: drop the verdict-type condition
if mutate_lib notype " AND issue_id IN (SELECT issue_id FROM labels WHERE label = 'type:quality-gate-verdict')" ""; then
  R="$(lib_case "$WORK/mut-notype.lib.sh" ga-runA ok)"
  [ "$(out_of "$R" | jq 'length')" != 2 ] && ok "mutant 'no verdict-type condition' is caught (the marker leaks in)" || bad "mutant 'no verdict-type condition' SURVIVED"
else bad "could not build mutant 'no verdict-type condition'"; fi
# M5: drop the run condition
if mutate_lib norun "issue_id IN (SELECT issue_id FROM labels WHERE label = 'gate-run:\${run_id}') AND " ""; then
  R="$(lib_case "$WORK/mut-norun.lib.sh" ga-runA ok)"
  [ "$(out_of "$R" | jq 'length')" != 2 ] && ok "mutant 'no run condition' is caught (other runs leak in)" || bad "mutant 'no run condition' SURVIVED"
else bad "could not build mutant 'no run condition'"; fi
# M6: prefix match instead of equality
if mutate_lib prefix "label = 'gate-run:\${run_id}'" "label LIKE 'gate-run:\${run_id}%'"; then
  R="$(lib_case "$WORK/mut-prefix.lib.sh" ga-runA ok)"
  [ "$(out_of "$R" | jq 'length')" != 2 ] && ok "mutant 'run id as a prefix' is caught (run AB leaks into run A)" || bad "mutant 'run id as a prefix' SURVIVED"
else bad "could not build mutant 'run id as a prefix'"; fi
# M7: a row limit (bd list's old default)
if mutate_lib limit 'ORDER BY issue_id, label"' 'ORDER BY issue_id, label LIMIT 100"'; then
  R="$(lib_case "$WORK/mut-limit.lib.sh" ga-runBig ok)"
  [ "$(out_of "$R" | jq 'length')" != 120 ] && ok "mutant 'row limit' is caught (120 beads cut to 100)" || bad "mutant 'row limit' SURVIVED"
else bad "could not build mutant 'row limit'"; fi
# M8: the dispatcher's non-array guard on the fallback path
MUT_D="$WORK/mut-dispatcher.sh"
if python3 -I - "$DISPATCHER" "$MUT_D" <<'PYEOF'
import sys
c = open(sys.argv[1]).read()
old = '''if [ "$VB_JSON" != "${VB_SENTINEL:-}" ] && ! printf '%s' "$VB_JSON" | jq -e 'type == "array"' >/dev/null 2>&1; then'''
if c.count(old) != 1:
    print("ANCHOR count=%d" % c.count(old), file=sys.stderr); sys.exit(1)
open(sys.argv[2], "w").write(c.replace(old, "if false; then"))
PYEOF
then
  O="$(run_fallback "$MUT_D" 'WARNING: something on stdout')"
  printf '%s' "$O" | grep -q 'ZERO verdict beads' && ok "mutant 'no non-array guard in the block' is caught (garbage read as ZERO verdict beads)" || bad "mutant 'no non-array guard in the block' SURVIVED"
else bad "could not build mutant 'no non-array guard in the block'"; fi

echo ""
echo "== gate-verdict-query-lib: PASS=$PASS FAIL=$FAIL =="
[ "$FAIL" -eq 0 ]
