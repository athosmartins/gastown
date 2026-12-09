#!/bin/bash
# jsonl-export-heavy-cadence.selftest.sh — ga-nvd46nx: the exporter reads the HEAVY supplemental tables (hq.comments 71k rows, hq.labels 234k, whatsapp_automation.comments 80k) at most once per
# GC_JSONL_HEAVY_MIN_INTERVAL_S, not on every run; every other table, and `issues`, keep the run's cadence.
#
# THE FAILURE (09/12, measured on the live exporter, .gc/logs/jsonl-export.log): the three tables cost 230-340 s of a ~400 s run and the run recurs every ~21 min, so the exporter held Dolt (one
# serialized engine, 0.87 of 18 cores busy, load 120-150) ~30% of the clock with keyed pages `SELECT * FROM <db>.comments WHERE (id) > (...) ORDER BY id LIMIT 10601`, and the gate's `bd list -l`
# reads timed out behind it ("verdict-bead query failed"). On the base commit this file fails: that exporter re-reads every table on every run.
#
# Contents
#   A the heavy table is read once, then spaced, then read again at the interval · B a table that is not on the list keeps the cadence · C interval 0 turns the spacing off · D a stamp that cannot be believed
#   (future, junk state) reads · E a table HEAD has no previous version of is read whatever the stamp says · F a spaced table's dirty tree is put back · G a spacing is not a failure (no partial=, no failed:)
#
# Hermetic: the same stub Dolt as jsonl-export-budget.selftest.sh (one keyed table: <STUB_KEYED_DB>.comments, its pages are logged), the fake clock JEX_CLOCK_FILE, and the epoch JEX_NOW_EPOCH.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/jsonl-export.sh"
ORDER_TOML="$HERE/../../orders/jsonl-export.toml"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }

. "$HERE/../selftest-fail-closed.lib.sh" || { echo "FATAL: cannot source $HERE/../selftest-fail-closed.lib.sh" >&2; exit 2; }
. "$HERE/../selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $HERE/../selftest-sandbox-path.lib.sh" >&2; exit 2; }
[ -r "$SCRIPT" ] || { echo "FATAL: $SCRIPT not readable" >&2; exit 2; }

echo "=== jsonl-export-heavy-cadence.selftest.sh ==="

WORK=$(mktemp -d)
cleanup() { rm -rf "$WORK"; }
selftest_fail_closed_arm cleanup

E2E="$WORK/e2e"
mkdir -p "$E2E/scripts" "$E2E/bin" "$E2E/city" "$E2E/state"
cp "$SCRIPT" "$E2E/scripts/jsonl-export.sh"
export GC_JSONL_SPLIT=0   # ga-e4cbc5s: this suite is about the budget and the single-document layout; the day pieces are tested in jsonl-export.selftest.sh
cp "$HERE/jsonl-archive-repack-window-lib.sh" "$E2E/scripts/jsonl-archive-repack-window-lib.sh"
cp "$HERE/disk-headroom-lib.sh" "$E2E/scripts/disk-headroom-lib.sh"
cat > "$E2E/scripts/dolt-target.sh" <<'STUB'
# Several databases, each with STUB_ROWS issues (the title carries STUB_TAG, so two runs with different tags write different files) and five zero-row supplemental tables with no primary key.
#   STUB_DBS                 the databases, space-separated, in Dolt's order
#   STUB_COST_<db>           what the whole database costs on the fake clock (default 10): 10 s on its issues export and the rest on its LAST table (metadata), so the issues export is
#                            over early and the tables are read before the cutoff, as in a real run where hq's 21 s export is followed by 500 s of tables and scrub
#   STUB_TABLE_COST_<db>     seconds it moves on EACH supplemental table read of that database, on top of that (default 0)
#   STUB_KILL_DB             that database's issues export is the engine's SIGKILL: the exporter dies, no trap runs
stub_var() { local v="$1"; printf '%s' "${!v:-${2:-}}"; }
stub_db() {  # the database a query names: `db`.xxx
  if [[ "$1" =~ \`([A-Za-z0-9_-]+)\`\. ]]; then printf '%s' "${BASH_REMATCH[1]}"; fi
  return 0
}
stub_tick() {  # stub_tick <seconds> — the fake clock moves
  local now
  now=$(cat "$E2E_CLOCK" 2>/dev/null || echo 0)
  printf '%s' "$((now + $1))" > "$E2E_CLOCK"
}
stub_keyed_page() {  # a page of STUB_KEYED_DB.comments: ids r0001..r<STUB_KEYED_ROWS> after the cursor, <LIMIT> of them; a ROWS page costs STUB_PAGE_COST s on the fake clock and is logged with the time it STARTED
  local q="$1" lit="" lim=2000 last=0 first end
  [[ "$q" =~ \>\ \(\'([^\']*)\'\) ]] && lit="${BASH_REMATCH[1]}"
  [[ "$q" =~ LIMIT\ ([0-9]+)$ ]] && lim="${BASH_REMATCH[1]}"
  [ -z "$lit" ] || last=$((10#${lit#r}))
  first=$((last + 1)); end=$((last + lim)); [ "$end" -le "${STUB_KEYED_ROWS:-0}" ] || end="${STUB_KEYED_ROWS:-0}"
  if [[ "$q" == "SELECT *"* ]]; then
    printf 'page from=%s at=%s\n' "$first" "$(cat "$E2E_CLOCK" 2>/dev/null || echo 0)" >> "$E2E_PAGES"
    stub_tick "${STUB_PAGE_COST:-0}"
    jq -n -c --argjson a "$first" --argjson b "$end" --arg tag "${STUB_TAG:-0}" '{rows: [range($a; $b + 1) | {id: ("r" + (("0000" + tostring)[-4:])), text: "row run \($tag)"}]}'
  else
    jq -n -c --argjson a "$first" --argjson b "$end" '{rows: [range($a; $b + 1) | {id: ("r" + (("0000" + tostring)[-4:]))}]}'
  fi
}
dolt_sql() {
  local q="" db cost extra
  while [ $# -gt 0 ]; do
    case "$1" in -q) q="$2"; shift ;; esac
    shift
  done
  case "$q" in
    "SHOW DATABASES") printf 'Database\n'; for db in $STUB_DBS; do printf '%s\n' "$db"; done; return 0 ;;
    *KEY_COLUMN_USAGE*)
      printf 'COLUMN_NAME\n'
      # ga-w1sot98: ONE keyed table (STUB_KEYED_DB.comments, primary key id), so the exporter pages it BY KEY
      case "$q" in *"TABLE_SCHEMA = '${STUB_KEYED_DB:-.none}'"*"TABLE_NAME = 'comments'"*) printf 'id\n' ;; esac
      return 0 ;;
  esac
  db=$(stub_db "$q")
  if [ -n "${STUB_KEYED_DB:-}" ] && [ "$db" = "$STUB_KEYED_DB" ] && [[ "$q" == *'`.`comments`'* ]]; then stub_keyed_page "$q"; return 0; fi
  case "$q" in
    "SELECT COUNT(*) AS row_count FROM \`$db\`.issues"*) printf 'row_count\n%s\n' "$((STUB_ROWS + ${STUB_COUNT_EXTRA:-0}))"; return 0 ;;   # STUB_COUNT_EXTRA: the source holds N rows the export never returns (a short export: the DB is discarded)
    "SELECT COUNT(*)"*) printf 'row_count\n0\n'; return 0 ;;
    "SELECT * FROM \`$db\`.issues"*)
      if [ "${STUB_KILL_DB:-}" = "$db" ]; then kill -9 $$; fi
      cost=$(stub_var "STUB_COST_$db" 10)
      stub_tick "$((cost < 10 ? cost : 10))"
      jq -n -c --arg db "$db" --arg tag "${STUB_TAG:-0}" --argjson n "$STUB_ROWS" '{rows: [range($n) | {id: "\($db)-\(.)", title: "issue \(.) run \($tag)", issue_type: "task"}]}'
      return 0 ;;
    "SELECT * FROM"*)
      extra=0
      case "$q" in *'`.`metadata`'*) cost=$(stub_var "STUB_COST_$db" 10); extra=$((cost > 10 ? cost - 10 : 0)) ;; esac
      stub_tick "$(($(stub_var "STUB_TABLE_COST_$db" 0) + extra))"
      printf '{"rows":[]}\n'; return 0 ;;
  esac
  return 1
}
has_wisps_table() { return 0; }
STUB
cat > "$E2E/bin/gc" <<'STUB'
#!/bin/sh
echo "gc $*" >> "$E2E_GC_LOG"
exit 0
STUB
chmod +x "$E2E/bin/gc"
sandbox_path_init "$E2E" git jq || { echo "FATAL: cannot build the sandbox PATH" >&2; exit 2; }
export DISK_FREE_OVERRIDE_MB=102400   # the disk cadence (ga-j2f5v5) must never skip a case on a host with a low disk

export STUB_ROWS=50
unset STUB_KILL_DB STUB_DBS 2>/dev/null || true
ARCH=""; E2E_STATE=""; SCEN=""; RUN_N=0; TAG_FIXED=""
OUT=""; RC=0

fresh() {  # fresh <name> — a new archive, a new state, a new log, the run counter back to 0
  SCEN="$1"; ARCH="$E2E/archive-$1"; E2E_STATE="$E2E/state-$1"; RUN_N=0; TAG_FIXED=""
  mkdir -p "$E2E_STATE"
  unset STUB_KILL_DB GC_JSONL_BUDGET_SECONDS GC_JSONL_UNKNOWN_COST_SECONDS GC_JSONL_POST_RESERVE_SECONDS STUB_KEYED_DB STUB_KEYED_ROWS STUB_PAGE_COST GC_JSONL_SUPP_CHUNK_ROWS GC_JSONL_SUPP_EXPORT_RETRY_DELAY GC_JSONL_PAGE_STOP_MARGIN_SECONDS
  for v in aa bb cc dd; do unset "STUB_COST_$v" "STUB_TABLE_COST_$v"; done
  export STUB_DBS="aa bb cc dd"
}
run_export() {  # run_export — one run of the whole exporter in the current scenario; sets OUT and RC
  RUN_N=$((RUN_N + 1))
  printf '0' > "$E2E/clock"
  : > "$E2E/gc.log"; : > "$E2E/pages.log"
  OUT=$(
    E2E_PAGES="$E2E/pages.log" E2E_GC_LOG="$E2E/gc.log" E2E_CLOCK="$E2E/clock" JEX_CLOCK_FILE="$E2E/clock" STUB_TAG="${TAG_FIXED:-$RUN_N}" JEX_LOG="$E2E/log-$SCEN" \
    PATH="$SANDBOX_PATH" GC_CITY="$E2E/city" GC_PACK_STATE_DIR="$E2E_STATE" GC_JSONL_ARCHIVE_REPO="$ARCH" \
    bash "$E2E/scripts/jsonl-export.sh" 2>&1
  )
  RC=$?
}
subject() { git -C "$ARCH" log -1 --format=%s 2>/dev/null || echo "?"; }
commits() { git -C "$ARCH" rev-list --count HEAD 2>/dev/null || echo 0; }
in_head() { git -C "$ARCH" cat-file -e "HEAD:$1" 2>/dev/null; }
sum_of() { cksum < "$ARCH/$1/issues.jsonl" 2>/dev/null || echo "none"; }
log_has() { grep -q -- "$1" "$E2E/log-$SCEN" 2>/dev/null; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }   # has <text> <needle>


# ── helpers of this suite ───────────────────────────────────────────────────────────────────────────────────────────────────────────────────
T0=1800000000
fresh_h() {  # fresh_h <name> — fresh + two databases, aa.comments keyed (30 rows, its pages logged), aa.comments the only heavy table, 1800 s between reads
  fresh "$1"
  unset GC_JSONL_HEAVY_TABLES GC_JSONL_HEAVY_MIN_INTERVAL_S JEX_NOW_EPOCH
  export STUB_DBS="aa bb" STUB_KEYED_DB=aa STUB_KEYED_ROWS=30 STUB_PAGE_COST=0
  export GC_JSONL_HEAVY_TABLES="aa.comments" GC_JSONL_HEAVY_MIN_INTERVAL_S=1800
}
at() { export JEX_NOW_EPOCH=$((T0 + $1)); run_export; }   # at <seconds after T0> — one run of the exporter, the wall clock pinned
pages() { wc -l < "$E2E/pages.log" | tr -d ' '; }          # keyed pages of aa.comments read by the last run
sum_c() { cksum < "$ARCH/aa/comments.jsonl" 2>/dev/null || echo "none"; }
state_edit() { local f="$E2E_STATE/jsonl-export-state.json"; jq -c "$1" "$f" > "$f.new" && mv "$f.new" "$f"; }

# ── A: the heavy table is read, spaced, spaced, read, spaced ────────────────────────────────────────────────────────────────────────────────
echo "--- A: a heavy table is read once per interval, issues every run ---"
fresh_h spaced
at 0
[ "$RC" = "0" ] && [ "$(commits)" = "1" ] && ok "run 1 (t=0): exits 0 and commits" || bad "run 1: rc=$RC commits=$(commits): $OUT"
[ "$(pages)" -gt 0 ] && ok "run 1: aa.comments is read (no stamp: the first run reads everything)" || bad "run 1: aa.comments was not read"
in_head aa/comments.jsonl && ok "run 1: aa/comments.jsonl is in HEAD" || bad "run 1: aa/comments.jsonl missing from HEAD"
S1=$(sum_c); I1=$(sum_of aa)
at 900
[ "$RC" = "0" ] && [ "$(commits)" = "2" ] && ok "run 2 (t=900 s): exits 0 and commits" || bad "run 2: rc=$RC commits=$(commits): $OUT"
[ "$(pages)" = "0" ] && ok "run 2: aa.comments is NOT read (900 s since the read, interval 1800 s): zero keyed pages" || bad "run 2: $(pages) page(s) of aa.comments were read 900 s after the last read"
[ "$(sum_c)" = "$S1" ] && in_head aa/comments.jsonl && ok "run 2: aa/comments.jsonl is byte for byte the previous version, still in HEAD" || bad "run 2: aa/comments.jsonl changed or left HEAD"
[ "$(sum_of aa)" != "$I1" ] && ok "run 2: aa/issues.jsonl is exported anyway (issues keep the run's cadence)" || bad "run 2: issues were not re-exported"
has "$(subject)" "partial=" && bad "run 2: a spacing read as partial= (jsonl_hourly.py alerts on it): '$(subject)'" || ok "run 2: the commit subject has no partial= (a spacing is not a stale table)"
has "$(subject)" "failed=" && bad "run 2: a spacing read as failed=: '$(subject)'" || ok "run 2: the commit subject has no failed="
has "$OUT" "failed:" && bad "run 2: the summary calls a spacing a failure: $OUT" || ok "run 2: the run's summary has no 'failed:'"
log_has 'TABLE aa.comments spaced' && ok "run 2: the log says 'TABLE aa.comments spaced' (heavy table, last read 900s ago)" || bad "run 2: no 'TABLE aa.comments spaced' line in the log"
[ -z "$(git -C "$ARCH" status --porcelain)" ] && ok "run 2: the working tree is clean" || bad "run 2: dirty tree: $(git -C "$ARCH" status --porcelain | tr '\n' ' ')"
at 1799
[ "$(pages)" = "0" ] && ok "run 3 (t=1799 s): one second under the interval, still spaced" || bad "run 3: $(pages) page(s) at 1799 s"
at 1800
[ "$(pages)" -gt 0 ] && ok "run 4 (t=1800 s): the interval is due: aa.comments is read" || bad "run 4: not read at exactly the interval"
[ "$(sum_c)" != "$S1" ] && ok "run 4: aa/comments.jsonl has the new content" || bad "run 4: aa/comments.jsonl did not change"
S4=$(sum_c)
at 2700
[ "$(pages)" = "0" ] && [ "$(sum_c)" = "$S4" ] && ok "run 5 (t=2700 s): 900 s after the run-4 read the table is spaced again (the stamp moved with the read)" || bad "run 5: pages=$(pages)"

# ── B: a table that is not on the list keeps the cadence ───────────────────────────────────────────────────────────────────────────────────
echo "--- B: a table off the heavy list is read every run ---"
fresh_h control
export GC_JSONL_HEAVY_TABLES="bb.comments"
at 0; P1=$(pages); S1=$(sum_c)
at 900; P2=$(pages)
[ "$P1" -gt 0 ] && [ "$P2" -gt 0 ] && ok "aa.comments (not heavy) is read on both runs" || bad "aa.comments pages: run1=$P1 run2=$P2"
[ "$(sum_c)" != "$S1" ] && ok "its file has the second run's content" || bad "its file did not change"

# ── C: interval 0 turns the spacing off ────────────────────────────────────────────────────────────────────────────────────────────────────
echo "--- C: GC_JSONL_HEAVY_MIN_INTERVAL_S=0 reads every run ---"
fresh_h off
export GC_JSONL_HEAVY_MIN_INTERVAL_S=0
at 0; P1=$(pages)
at 60; P2=$(pages)
[ "$P1" -gt 0 ] && [ "$P2" -gt 0 ] && ok "interval 0: aa.comments is read on both runs" || bad "interval 0: pages run1=$P1 run2=$P2"
fresh_h junkint
export GC_JSONL_HEAVY_MIN_INTERVAL_S=abc
at 0; at 900
[ "$RC" = "0" ] && [ "$(pages)" = "0" ] && ok "an interval that is not a number falls back to the 1800 s default (spaced, not 'read always' and not a crash)" || bad "junk interval: rc=$RC pages=$(pages)"

# ── D: a stamp that cannot be believed reads ───────────────────────────────────────────────────────────────────────────────────────────────
echo "--- D: a future stamp, a junk stamp, a junk state: the table is read ---"
fresh_h future
at 0
state_edit ".table_reads[\"aa.comments\"] = $((T0 + 5000000))"
at 900
[ "$(pages)" -gt 0 ] && ok "a stamp in the future: read (a clock that went back must not freeze the table)" || bad "future stamp: not read"
at 1800
[ "$(pages)" = "0" ] && ok "…and that read re-stamped it: 900 s later it is spaced" || bad "after the re-stamp: $(pages) page(s)"
state_edit '.table_reads["aa.comments"] = "yesterday"'
at 2700
[ "$(pages)" -gt 0 ] && ok "a stamp that is not a number: read" || bad "text stamp: not read"
state_edit '.table_reads = "junk"'
at 3600
[ "$RC" = "0" ] && [ "$(pages)" -gt 0 ] && ok "table_reads that is not an object: read, rc 0" || bad "junk table_reads: rc=$RC pages=$(pages)"
at 4500
[ "$(pages)" = "0" ] && ok "…and the state was repaired by that read (spaced 900 s later)" || bad "state not repaired: $(pages) page(s)"
state_edit 'del(.table_reads)'
at 5400
[ "$RC" = "0" ] && [ "$(pages)" -gt 0 ] && ok "no table_reads at all (a state from before this change): read" || bad "no table_reads: rc=$RC pages=$(pages)"

# ── E: a table HEAD has no previous version of is read whatever the stamp says ─────────────────────────────────────────────────────────────
echo "--- E: nothing to keep → read ---"
fresh_h nohead
printf '{"table_reads":{"aa.comments":%s}}\n' "$T0" > "$E2E_STATE/jsonl-export-state.json"
at 900
[ "$RC" = "0" ] && [ "$(pages)" -gt 0 ] && in_head aa/comments.jsonl && ok "a fresh archive with a recent stamp in the state: read (there is no previous version to keep)" || bad "no-HEAD: rc=$RC pages=$(pages)"
at 1800
[ "$(pages)" = "0" ] && ok "…then spaced as usual" || bad "no-HEAD follow-up: $(pages) page(s)"
git -C "$ARCH" rm -q --cached aa/comments.jsonl && git -C "$ARCH" commit -q -m "drop aa/comments.jsonl" && rm -f "$ARCH/aa/comments.jsonl"
at 2000
[ "$(pages)" -gt 0 ] && in_head aa/comments.jsonl && ok "HEAD lost the table (stamp 200 s old): read, and it is back in HEAD" || bad "HEAD without the table: pages=$(pages)"

# ── F: a spaced table's dirty tree is put back ─────────────────────────────────────────────────────────────────────────────────────────────
echo "--- F: a killed run's leftover in the table's file does not survive a spaced run ---"
fresh_h dirty
at 0; S1=$(sum_c)
echo '{"id":"leftover from a killed run"}' >> "$ARCH/aa/comments.jsonl"
at 900
[ "$RC" = "0" ] && [ "$(pages)" = "0" ] && [ "$(sum_c)" = "$S1" ] && ok "spaced run: the leftover is gone, the file is HEAD's version again" || bad "dirty: rc=$RC pages=$(pages) sum=$(sum_c) want $S1"
[ -z "$(git -C "$ARCH" status --porcelain)" ] && ok "the tree is clean" || bad "dirty tree: $(git -C "$ARCH" status --porcelain | tr '\n' ' ')"

# ── G: a database discarded after its tables were read leaves no stamp ──────────────────────────────────────────────────────────────────────
echo "--- G: no stamp from a database that was not staged ---"
fresh_h notstaged
at 0; S1=$(sum_c)
STUB_COUNT_EXTRA=10 at 1800
[ "$(pages)" -gt 0 ] && ok "run 2 (t=1800 s, the source holds 10 issues the export lacks: the database is discarded as short): aa.comments was read" || bad "run 2: aa.comments not read at the interval"
[ "$(sum_c)" = "$S1" ] && ok "run 2: the discarded database left aa/comments.jsonl as it was" || bad "run 2: the discarded database changed aa/comments.jsonl"
[ "$(jq -r '.table_reads["aa.comments"]' "$E2E_STATE/jsonl-export-state.json" 2>/dev/null)" = "$T0" ] && ok "run 2: the stamp is still the run-1 read (t=0): a database that is not staged does not stamp" || bad "run 2: stamp is $(jq -c '.table_reads' "$E2E_STATE/jsonl-export-state.json" 2>/dev/null)"
at 1900
[ "$(pages)" -gt 0 ] && ok "run 3 (t=1900 s): 1900 s since the last READ THAT STUCK: read again" || bad "run 3: spaced after a read that was thrown away"

echo "=== RESULT: PASS=$PASS FAIL=$FAIL ==="
selftest_summary_reached
[ "$FAIL" -eq 0 ]
