#!/usr/bin/env bash
# reaper-nudge-wisps.selftest.sh — regression test for ga-byzxcno.2 (umbrella ga-byzxcno, peça b).
#
# THE GAP (measured 15/12 on the live hq): 1760 open `gc:nudge` wisps, 1524 of them past their metadata.expires_at
# (661 for more than 24 h, the oldest from 10/11) — nothing closes them, ~440/day come back, and the wisps table is
# the one every session lookup scans. reaper.sh already has a "close expired nudge beads" step, but (a) it only runs
# with GC_REAPER_ISSUE_STEPS (off by design: step 4 closes permanent issues) and (b) it reads `issues` JOIN `labels`,
# while the nudges live in `wisps` JOIN `wisp_labels` (0 in issues, 1760 in wisps). The summary said expired:0.
#
# This runs the REAL scripts/reaper.sh against throwaway local Dolt repos (same harness and fixture schema as
# reaper-orphan-count.selftest.sh, which is NOT edited). REAPER_SH overrides the script under test.
#
# N1  THE decisive scenario (runs first, BAILS on failure): with DEFAULT env (issue steps off) an open wisp labelled
#     gc:nudge whose expires_at is past the grace is closed; the ones inside the grace, still valid, without an
#     expires_at, or carrying another label (gc:extmsg-binding) are left alone; summary expired_nudge_wisps:2.
# N2  permanent ISSUES are never touched by this step (an expired gc:nudge row in issues/labels stays open).
# N3  GC_REAPER_DRY_RUN closes nothing and says how many it would (would_expire_nudge_wisps).
# N4  batch + per-run cap: a backlog bigger than the cap is closed over several runs (nudge_wisps_capped says so).
# N5  three states: a read that failed is NOT "zero expired" — nothing is closed, an anomaly is mailed, the summary
#     says nudge_wisps_unknown, the run still completes.
# N6  an expires_at that cannot be read is skipped (never closed), one anomaly, and does not stop the others.
# N7  GC_REAPER_NUDGE_WISP_EXPIRY=0 switches the step off and the summary says `off`, never 0.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAPER_SH="${REAPER_SH:-$HERE/scripts/reaper.sh}"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

# Fail CLOSED: a missing prerequisite must not read as a green run.
for tool in dolt jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "FAIL: '$tool' is required by this selftest but is not installed"; exit 1; }
done
[ -f "$REAPER_SH" ] || { echo "FAIL: script under test not found: $REAPER_SH"; exit 1; }

# ga-d21b40: the script under test gets a PATH with NO real gc/bd on it (see the lib). Sourced from a
# non-`*.selftest.sh` file so the gate's base-commit check cannot carry the fix onto the base with this file.
_SANDBOX_LIB="$HERE/selftest-sandbox-path.lib.sh"
. "$_SANDBOX_LIB" || { echo "FATAL: cannot load $_SANDBOX_LIB (ga-d21b40) — refusing to run the script under test on a PATH that can reach the real gc" >&2; exit 2; }

T="$(mktemp -d "${TMPDIR:-/tmp}/reaper-nudge-wisps-selftest.XXXXXX")" || exit 1
# chmod first: C9b makes a directory read-only, and a test that dies inside it must not leave an undeletable tree.
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
export DOLT_ROOT_PATH="$T/doltroot"; mkdir -p "$DOLT_ROOT_PATH"
DOLT_ROOT="$T/dolt"; mkdir -p "$DOLT_ROOT"
CITY="$T/city"; mkdir -p "$CITY/.beads" "$CITY/.gc/runtime"
printf '{"dolt_database":"hq"}\n' > "$CITY/.beads/metadata.json"
CALLS="$T/calls.log"; : > "$CALLS"
export SQL_LOG="$T/sql.log"; : > "$SQL_LOG"
SUMLOG="$CITY/.gc/runtime/reaper-summary.log"

# ── the script under test + stubs, side by side (the script sources its siblings) ──
SD="$T/scripts"; mkdir -p "$SD" "$T/bin"
# The child's PATH: stub dir + links to the two harmless tools + system dirs. NO real gc/bd (ga-d21b40).
sandbox_path_init "$T" dolt jq || { echo "FATAL: could not build the sandbox PATH (ga-d21b40)" >&2; exit 2; }
cp "$REAPER_SH" "$SD/reaper.sh"
cat > "$SD/_bd_trace.sh" <<'EOF'
_BD_TRACE_CALLER="${1:-unknown}"
EOF
cat > "$SD/dolt-target.sh" <<'EOF'
#!/usr/bin/env bash
# Test double for the shared connection setup (SOURCED by reaper.sh, i.e. it runs under that script's
# `set -o pipefail`: hence [[ =~ ]] below and no `printf | grep -q`, whose matching grep can report FAILURE when its
# writer catches SIGPIPE — an injected failure or delay would silently not happen, ~1-2% under load; ga-5bxuam).
# Hooks, all driven by env the scenario passes:
#   SQL_LOG   every statement is appended (one line each)
#   FAIL_RE   a statement matching this ERE fails ("context canceled", the shape of Dolt's cutoff) while the
#             counter file FAIL_COUNT is > 0 (decremented per failure). The regex is matched per LINE, so a
#             statement meant to be targeted must be a single line.
#   SLOW_RE   a statement matching this ERE sleeps SLOW_S seconds first
dolt_sql() {
    _q=""
    for _a in "$@"; do _q="$_q $_a"; done
    printf '%s\n' "$_q" | tr '\n' ' ' >> "$SQL_LOG"; echo >> "$SQL_LOG"
    if [ -n "${FAIL_RE:-}" ] && [[ "$_q" =~ $FAIL_RE ]]; then
        _n=$(cat "$FAIL_COUNT" 2>/dev/null || echo 0)
        if [ "$_n" -gt 0 ]; then
            echo $((_n - 1)) > "$FAIL_COUNT"
            echo "error on line 1 for query $_q: context canceled" >&2
            return 1
        fi
    fi
    if [ -n "${SLOW_RE:-}" ] && [[ "$_q" =~ $SLOW_RE ]]; then
        sleep "${SLOW_S:-2}"
    fi
    _rc=0
    ( cd "$DOLT_TEST_ROOT" && dolt sql "$@" ) || _rc=$?
    return $_rc
}
has_wisps_table() (
    db="$1"
    output=$(dolt_sql -r csv -q "SHOW TABLES FROM \`$db\` LIKE 'wisps'" 2>/dev/null) || return 0
    [ "$(printf '%s\n' "$output" | tail -n +2 | head -1 | tr -d '\r')" = "wisps" ]
)
EOF
export DOLT_TEST_ROOT="$DOLT_ROOT"
cat > "$T/bin/gc" <<EOF
#!/bin/bash
echo "gc \$*" >> "$CALLS"
case "\$1 \$2" in
  "session prune") echo '{"count":0}' ;;
esac
exit 0
EOF
cat > "$T/bin/bd" <<EOF
#!/bin/bash
echo "bd \$*" >> "$CALLS"
case "\$1" in
  prune) echo '{"pruned_count":0}' ;;
esac
exit 0
EOF
# `df -Pk <path>` double: free space is whatever the scenario says (default: plenty), so this suite does not
# depend on how full the machine running it happens to be. FAKE_DF_AVAIL_KB=1048576 (1 GiB) is BELOW the sweep's
# default free-disk floor (18 GiB): the sweep is halted, which is the situation the story is about.
cat > "$T/bin/df" <<'EOF'
#!/bin/bash
[ "${FAKE_DF_FAIL:-0}" = "1" ] && exit 1
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/fake 999999999 1000 ${FAKE_DF_AVAIL_KB:-999999999} 1% /"
EOF
chmod +x "$T/bin/gc" "$T/bin/bd" "$T/bin/df"
LOW_DISK=1048576

sql()  { ( cd "$DOLT_ROOT" && dolt sql -r csv -q "USE hq; $1" 2>&1 | tail -n +2 ); }   # rows, no header
scalar() { sql "$1" | tail -1 | tr -d '\r'; }
H() { echo "DATE_SUB(NOW(), INTERVAL $1 HOUR)"; }


new_db() {  # new_db [name] — a fresh fixture database (default hq)
  local dbn="${1:-hq}"
  ( cd "$DOLT_ROOT" && rm -rf "$dbn" && mkdir "$dbn" && cd "$dbn" && dolt init --name t --email t@t.local >/dev/null 2>&1 )
  local cols="id VARCHAR(255) NOT NULL PRIMARY KEY, title TEXT, status VARCHAR(32) NOT NULL DEFAULT 'open',
    issue_type VARCHAR(32) NOT NULL DEFAULT 'task', priority INT NOT NULL DEFAULT 2,
    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
    closed_at DATETIME NULL, metadata JSON NULL"
  ( cd "$DOLT_ROOT" && dolt sql -q "USE $dbn;
    CREATE TABLE wisps ($cols);
    CREATE TABLE issues ($cols);
    CREATE TABLE wisp_dependencies (id CHAR(36) NOT NULL DEFAULT (uuid()) PRIMARY KEY, issue_id VARCHAR(255) NOT NULL,
      depends_on_issue_id VARCHAR(255) NULL, depends_on_wisp_id VARCHAR(255) NULL, depends_on_external VARCHAR(255) NULL,
      type VARCHAR(32) NOT NULL DEFAULT 'blocks',
      KEY fk_wisp_dep_wisp_target (depends_on_wisp_id),
      CONSTRAINT fk_wisp_dep_wisp_target FOREIGN KEY (depends_on_wisp_id) REFERENCES wisps(id) ON DELETE CASCADE);
    CREATE TABLE dependencies (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, issue_id VARCHAR(255) NOT NULL,
      depends_on_issue_id VARCHAR(255) NULL, depends_on_wisp_id VARCHAR(255) NULL, depends_on_external VARCHAR(255) NULL, type VARCHAR(32) NOT NULL);
    CREATE TABLE wisp_labels (issue_id VARCHAR(255) NOT NULL, label VARCHAR(255) NOT NULL, PRIMARY KEY (issue_id, label), KEY idx_wisp_labels_issue_id (issue_id));
    CREATE TABLE wisp_comments (id CHAR(36) NOT NULL DEFAULT (uuid()) PRIMARY KEY, issue_id VARCHAR(255) NOT NULL, text TEXT NOT NULL, KEY idx_wisp_comments_issue (issue_id));
    CREATE TABLE wisp_events (id CHAR(36) NOT NULL DEFAULT (uuid()) PRIMARY KEY, issue_id VARCHAR(255) NOT NULL, event_type VARCHAR(32) NOT NULL DEFAULT 'x', KEY idx_wisp_events_issue (issue_id));
    CREATE TABLE labels (issue_id VARCHAR(255) NOT NULL, label VARCHAR(255) NOT NULL, PRIMARY KEY (issue_id, label));
    CALL DOLT_COMMIT('-Am', 'fixture schema', '--author', 't <t@t.local>');" >/dev/null 2>&1 )
}

# 2 live wisps with their children + orphan children of 2 wisps that no longer exist.
#   orphans: labels 3, comments 2, events 4, dependencies 1
#   live   : labels 3, comments 1, events 3, dependencies 1
# The COUNT covers comments + labels + events (the three tables of the story): 2 + 3 + 4 = 9.
run_reaper() {  # run_reaper [ENV=val ...] ; sets OUT and RC
  local envs=("$@")
  : > "$SQL_LOG"
  # ${envs[@]+...}: macOS bash 3.2 treats an EMPTY array expansion as unbound under `set -u`.
  # /bin/bash, not `bash`: PATH may resolve to Homebrew bash 5.x, but launchd and the gate run the script
  # under the system bash 3.2 — the version whose quirks (empty arrays, [[ =~ ]]) bite.
  OUT="$( cd "$T" && env GC_CITY_PATH="$CITY" GC_CITY="$CITY" PATH="$SANDBOX_PATH" GC_REAPER_PURGE_RETRY_PAUSE_S=0 \
        FAIL_COUNT="$T/failcount" ${envs[@]+"${envs[@]}"} /bin/bash "$SD/reaper.sh" 2>"$T/stderr.log" )"; RC=$?
}
# one summary field: everything after "<name>:" up to the next comma (so "4+", "unknown", "off" come through)
fld() { printf '%s\n' "$OUT" | grep -o "$1:[^,]*" | head -1 | cut -d: -f2 | tr -d ' '; }
mail_count() { grep -c '^gc mail send' "$CALLS" || true; }
sqlcount() { grep -c -E "$1" "$SQL_LOG" || true; }
fresh() {  # fresh — clear per-scenario state: calls, mail dedupe, durable log, injected failures
  : > "$CALLS"; rm -f "$CITY/.gc/runtime/reaper-anomaly-mailed" "$SUMLOG" "$SUMLOG".[0-9]*; echo 0 > "$T/failcount"
}


# ── fixtures ───────────────────────────────────────────────────────────────────
# EXP <seconds from now; negative = past> -> SQL for an RFC3339 UTC "...Z" string, the shape the engine stamps.
EXP() { echo "DATE_FORMAT(DATE_ADD(UTC_TIMESTAMP(), INTERVAL ($1) SECOND),'%Y-%m-%dT%H:%i:%sZ')"; }
# nudge <id> <status> <expires_at SQL expr | NONE | 'literal'> <label> — one wisp + its label
nudge() {
  local id="$1" st="$2" exp="$3" lbl="$4" meta
  case "$exp" in
    NONE)  meta="JSON_OBJECT('kind','x')" ;;
    DATE_*) meta="JSON_OBJECT('expires_at', $exp)" ;;
    *)     meta="JSON_OBJECT('expires_at', '$exp')" ;;
  esac
  local closed="NULL"; [ "$st" = "closed" ] && closed="$(H 1)"
  sql "INSERT INTO wisps (id,status,issue_type,created_at,updated_at,closed_at,metadata)
         VALUES ('$id','$st','task',$(H 80),$(H 80),$closed,$meta);
       INSERT INTO wisp_labels VALUES ('$id','$lbl');
       CALL DOLT_COMMIT('-Am','seed $id','--author','t <t@t.local>');" >/dev/null
}
status_of() { scalar "SELECT status FROM wisps WHERE id='$1'"; }
closed_ids() { sql "SELECT GROUP_CONCAT(id ORDER BY id SEPARATOR ' ') FROM wisps WHERE status='closed'" | tail -1 | tr -d '\r"'; }
open_ids()   { sql "SELECT GROUP_CONCAT(id ORDER BY id SEPARATOR ' ') FROM wisps WHERE status='open'" | tail -1 | tr -d '\r"'; }
seed_mix() {
  nudge n-old     open   "$(EXP -259200)" gc:nudge          # expired 3 days ago      -> closed
  nudge n-old2    open   "$(EXP -7200)"   gc:nudge          # expired 2 h ago (> 1 h grace) -> closed
  nudge n-fresh   open   "$(EXP -600)"    gc:nudge          # expired 10 min ago (inside the grace) -> stays
  nudge n-live    open   "$(EXP 86400)"   gc:nudge          # still valid             -> stays
  nudge n-noexp   open   NONE             gc:nudge          # no expires_at at all    -> stays
  nudge b-old     open   "$(EXP -259200)" gc:extmsg-binding # expired but NOT a nudge -> stays
  nudge n-closed  closed "$(EXP -259200)" gc:nudge          # already closed          -> untouched
}

# ── N1: the decisive scenario ──────────────────────────────────────────────────
echo "N1: default env (issue steps OFF): expired gc:nudge WISPS are closed, everything else is left alone"
new_db; seed_mix; fresh
run_reaper
[ "$RC" -eq 0 ] && ok "N1 reaper runs clean (rc=0)" || nok "N1 rc" "rc=$RC $(tail -3 "$T/stderr.log")"
[ "$(closed_ids)" = "n-closed n-old n-old2" ] && ok "N1 the two wisps expired past the grace were closed (n-old, n-old2)" \
  || nok "N1 expired gc:nudge wisps are still OPEN (the gap: 'closed' should be 'n-closed n-old n-old2')" "closed=[$(closed_ids)] open=[$(open_ids)]"
[ "$(open_ids)" = "b-old n-fresh n-live n-noexp" ] && ok "N1 inside-grace, valid, no-expiry and non-nudge wisps stayed open" \
  || nok "N1 something that must stay open did not" "open=[$(open_ids)]"
[ "$(fld expired_nudge_wisps)" = "2" ] && ok "N1 summary says expired_nudge_wisps:2" || nok "N1 summary" "$OUT"
[ "$(fld issue_steps)" = "off" ] && ok "N1 it did NOT need GC_REAPER_ISSUE_STEPS (issue_steps:off)" || nok "N1 issue_steps" "$OUT"
[ "$FAIL" -eq 0 ] || { echo ""; echo "reaper-nudge-wisps selftest (ga-byzxcno.2): BAIL after N1 — $PASS passed, $FAIL failed"; exit 1; }

# ── N2: permanent issues are never touched ─────────────────────────────────────
echo "N2: an expired gc:nudge row in ISSUES (permanent) is not closed by this step"
new_db; seed_mix; fresh
sql "INSERT INTO issues (id,status,issue_type,created_at,updated_at,metadata) VALUES ('i-nudge','open','task',$(H 80),$(H 80),JSON_OBJECT('expires_at',$(EXP -259200)));
     INSERT INTO labels VALUES ('i-nudge','gc:nudge'); CALL DOLT_COMMIT('-Am','issue','--author','t <t@t.local>');" >/dev/null
run_reaper
[ "$(scalar "SELECT status FROM issues WHERE id='i-nudge'")" = "open" ] && ok "N2 the permanent issue stayed open" || nok "N2 a permanent issue was closed" "$OUT"
[ "$(fld expired_nudge_wisps)" = "2" ] && ok "N2 the wisps were still closed (2)" || nok "N2 wisps" "$OUT"

# ── N3: dry run ────────────────────────────────────────────────────────────────
echo "N3: dry run closes nothing and says how many it would"
new_db; seed_mix; fresh
run_reaper GC_REAPER_DRY_RUN=1
[ "$(closed_ids)" = "n-closed" ] && ok "N3 nothing was closed" || nok "N3 dry run closed wisps" "closed=[$(closed_ids)]"
[ "$(fld would_expire_nudge_wisps)" = "2" ] && ok "N3 would_expire_nudge_wisps:2" || nok "N3 summary" "$OUT"

# ── N4: batch + per-run cap ────────────────────────────────────────────────────
echo "N4: 7 expired nudges, batch 3, cap 5 per run -> 5 now (capped), the other 2 on the next run"
new_db; fresh
for i in 1 2 3 4 5 6 7; do nudge "n-$i" open "$(EXP -259200)" gc:nudge; done
run_reaper GC_REAPER_NUDGE_WISP_BATCH=3 GC_REAPER_NUDGE_WISP_MAX_PER_RUN=5
{ [ "$(fld expired_nudge_wisps)" = "5" ] && [ "$(fld nudge_wisps_capped)" = "1" ] && [ "$(scalar "SELECT COUNT(*) FROM wisps WHERE status='closed'")" = "5" ]; } \
  && ok "N4 exactly 5 closed, nudge_wisps_capped:1" || nok "N4 first run" "$OUT / closed=$(scalar "SELECT COUNT(*) FROM wisps WHERE status='closed'")"
fresh; run_reaper GC_REAPER_NUDGE_WISP_BATCH=3 GC_REAPER_NUDGE_WISP_MAX_PER_RUN=5
{ [ "$(fld expired_nudge_wisps)" = "2" ] && [ "$(fld nudge_wisps_capped)" = "0" ] && [ "$(scalar "SELECT COUNT(*) FROM wisps WHERE status='open'")" = "0" ]; } \
  && ok "N4 second run closes the remaining 2, not capped" || nok "N4 second run" "$OUT"

# ── N5: three states — a failed read is not 'zero expired' ─────────────────────
echo "N5: the candidate read fails -> nothing closed, anomaly mailed, summary says unknown (never a clean 0)"
new_db; seed_mix; fresh; echo 99 > "$T/failcount"
run_reaper FAIL_RE='nudge_wisp_expiry'
[ "$RC" -eq 0 ] && ok "N5 the run still completes (rc=0)" || nok "N5 rc" "rc=$RC"
[ "$(closed_ids)" = "n-closed" ] && ok "N5 nothing was closed on a failed read (inert state)" || nok "N5 closed on a failed read" "closed=[$(closed_ids)]"
{ [ "$(fld nudge_wisps_unknown)" = "1" ] && [ "$(mail_count)" -ge 1 ] && grep -q 'nudge' "$CALLS"; } \
  && ok "N5 nudge_wisps_unknown:1 and the anomaly was mailed" || nok "N5 the failure is silent" "$OUT / mails=$(mail_count)"

# ── N6: unreadable expires_at ──────────────────────────────────────────────────
echo "N6: an expires_at that is not a date is skipped (never closed), flagged once, the rest still closes"
new_db; seed_mix; nudge n-garbage open "not-a-date" gc:nudge; fresh
run_reaper
{ [ "$(status_of n-garbage)" = "open" ] && [ "$(fld expired_nudge_wisps)" = "2" ]; } && ok "N6 n-garbage stayed open, the 2 valid expired ones closed" || nok "N6 garbage handling" "$OUT"
{ [ "$(mail_count)" = "1" ] && grep -q 'unreadable expires_at' "$CALLS"; } && ok "N6 one anomaly, text without counts (mail dedupe works)" || nok "N6 anomaly" "mails=$(mail_count) $(grep '^gc mail send' "$CALLS" | head -2)"

# ── N7: the switch ─────────────────────────────────────────────────────────────
echo "N7: GC_REAPER_NUDGE_WISP_EXPIRY=0 switches the step off and says so"
new_db; seed_mix; fresh
run_reaper GC_REAPER_NUDGE_WISP_EXPIRY=0
{ [ "$(closed_ids)" = "n-closed" ] && [ "$(fld expired_nudge_wisps)" = "off" ]; } && ok "N7 off: nothing closed, expired_nudge_wisps:off (not 0)" || nok "N7" "$OUT closed=[$(closed_ids)]"

echo ""
echo "reaper-nudge-wisps selftest (ga-byzxcno.2): $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
