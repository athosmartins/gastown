#!/usr/bin/env bash
# reaper-nudge-wisps-config.selftest.sh — ga-byzxcno.2, the second half of the test, written after the gate's first
# review (attempt 1/3 failed, gate_run ga-8zxdvx2).
#
# reaper-nudge-wisps.selftest.sh (N1-N7) is LOCKED by the repro-lock: it cannot change after its commit, and more cases
# go in ANOTHER file (docs/runbooks/repro-lock.md). This is that file. The gate's first review of the nudge-expiry step
# (expire_nudge_wisps, header note 9 of scripts/reaper.sh) found two defects in how the step reads its six
# GC_REAPER_NUDGE_WISP_* knobs, and N1-N7 never sends a malformed one:
#
#   1  nudge_num() was called as $(nudge_num ...): its record_anomaly ran in a SUBSHELL, so the anomaly was lost. A typo
#      in GRACE_S / BATCH / MAX_PER_RUN / BUDGET_S silently became the default, and the comment above the function
#      ("else the default (and an anomaly)") promised what the code did not do.
#   2  NUDGE_WISP_PAUSE_S had no validation at all (its sibling ORPHAN_PAUSE_S has): `sleep abc` failed under `set -e`
#      in the MIDDLE of the loop, after the first batch was already closed — rc=1, no summary line, no anomaly mail,
#      the other databases and the session prune skipped.
#   (same class, found by sweeping the whole diff) the switch NUDGE_WISP_EXPIRY: any value but 0 meant "on", so `off` or
#   `false` left the step running without a word; and the dry-run summary printed would_expire_nudge_wisps:0 for a step
#   that is switched off, the same "0 that reads as nothing to do" the summary field `off` exists to prevent.
#
# It also reaches two paths of the step the locked test does not: a CLOSE that fails after an earlier batch succeeded,
# and a failed read of the EXPIRED count (N5 fails the FIRST read — the unreadable-expires_at diagnostic — only).
#
# WHY THERE IS NO DOLT HERE: every scenario is about shell control flow (knob validation, an abort in the middle of a
# loop, how a failure is counted). None depends on what the SQL means — N1-N7 prove that against real Dolt. reaper.sh is
# the REAL script; only its connection file (dolt-target.sh) is a double, and it answers the handful of statements the
# run sends from a few counters. So this runs in seconds under load and on a node WITHOUT a working Dolt CLI (the remote
# dog on the 16 is one: its `dolt` is a stub that refuses, so the locked test cannot run there). REAPER_SH overrides the
# script under test.
#
# B0  default env: 5 expired nudges are closed in ONE batch; no anomaly, no mail (the validation never cries wolf)
# K1  a malformed numeric knob falls back to its DEFAULT and raises exactly ONE anomaly, mailed; the run completes and the
#     step still closes everything. GRACE_S, BATCH, MAX_PER_RUN, BUDGET_S — a non-number and, where there is a minimum,
#     a value under it. The default that took over is read off the SQL wherever it is visible there.
# K2  GRACE_S=0 is VALID (its minimum): no anomaly.
# K3  PAUSE_S malformed (abc, -1, ., 1.2.3): the loop does NOT die after its first batch — rc=0, every batch closed, the
#     summary printed and nudged, one anomaly mailed.
# K4  PAUSE_S valid (0, 0.05): no anomaly.
# K5  EXPIRY malformed (off, false, 2): the default (on) takes over WITH one anomaly. EXPIRY=0 switches the step off and
#     the summary says `off` in BOTH places (expired_nudge_wisps and, in a dry run, would_expire_nudge_wisps).
# K6  a CLOSE that fails on the 2nd batch: the 1st batch STAYS closed, the loop stops, nudge_wisps_unknown:1, mailed.
# K7  the EXPIRED count read fails (the diagnostic before it answered): nothing is closed, nudge_wisps_unknown:1, mailed.
# K8  batch + per-run cap, the loop's own accounting (N4's twin without Dolt): 7 expired, batch 3, cap 5 -> 5 now with
#     nudge_wisps_capped:1, the other 2 on the next run.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAPER_SH="${REAPER_SH:-$HERE/scripts/reaper.sh}"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

# Fail CLOSED: a missing prerequisite must not read as a green run.
[ -f "$REAPER_SH" ] || { echo "FAIL: script under test not found: $REAPER_SH"; exit 1; }

# ga-d21b40: the script under test gets a PATH with NO real gc/bd (see the lib). Sourced from a non-`*.selftest.sh`
# file so the gate's base-commit check cannot carry the fix onto the base with this file.
_SANDBOX_LIB="$HERE/selftest-sandbox-path.lib.sh"
# shellcheck source=selftest-sandbox-path.lib.sh
. "$_SANDBOX_LIB" || { echo "FATAL: cannot load $_SANDBOX_LIB (ga-d21b40) — refusing to run the script under test on a PATH that can reach the real gc" >&2; exit 2; }

T="$(mktemp -d "${TMPDIR:-/tmp}/reaper-nudge-wisps-config-selftest.XXXXXX")" || exit 1
# chmod first: a test that dies inside a read-only tree must not leave an undeletable one behind.
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
CITY="$T/city"; mkdir -p "$CITY/.beads" "$CITY/.gc/runtime" "$T/tmp"
CALLS="$T/calls.log"; : > "$CALLS"
export SQL_LOG="$T/sql.log"; : > "$SQL_LOG"
STATE="$T/state"; mkdir -p "$STATE"
SUMLOG="$CITY/.gc/runtime/reaper-summary.log"

# ── the script under test + stubs, side by side (the script sources its siblings) ──
SD="$T/scripts"; mkdir -p "$SD" "$T/bin"
# The child's PATH: the stub dir + the system dirs. NO real gc/bd (ga-d21b40); no tool is linked in (this run needs none:
# without a metadata.json the script never looks for jq or python3).
sandbox_path_init "$T" || { echo "FATAL: could not build the sandbox PATH (ga-d21b40)" >&2; exit 2; }
cp "$REAPER_SH" "$SD/reaper.sh"
cat > "$SD/_bd_trace.sh" <<'EOF'
_BD_TRACE_CALLER="${1:-unknown}"
EOF
cat > "$SD/dolt-target.sh" <<'EOF'
#!/usr/bin/env bash
# Test double for the shared connection setup — NO Dolt. SOURCED by reaper.sh, i.e. it runs under that script's
# `set -euo pipefail` (hence [[ =~ ]] below and no `printf | grep -q`, whose matching grep can report FAILURE when its
# writer catches SIGPIPE — an injected failure would silently not happen, ~1-2% under load; ga-5bxuam).
# One database, hq. It answers what the nudge step asks from three counters and, for everything else a run sends
# (stale-wisp counts, purge candidates, the Dolt commit...), the quietest valid reply: count 0, no rows, success.
#   SQL_LOG      every statement is appended (one line each)
#   FAIL_RE      a statement matching this ERE fails ("context canceled", the shape of Dolt's cutoff) while the counter
#                file FAIL_COUNT is > 0 (decremented per failure). A failed attempt is logged like any other.
#   NUDGE_STATE  dir with the three numbers the step reads and moves (written by the harness's seed() before every run;
#                a missing or unreadable one makes the double FAIL the statement — a message on stderr and return 1 — so
#                the scenario's own assertions fail loudly; it can never read as a quiet zero):
#                  expired     open gc:nudge wisps whose expires_at is past the grace (an UPDATE lowers it by its LIMIT)
#                  unreadable  open gc:nudge wisps whose expires_at does not parse (counted, never closed)
#                  closed      how many wisps the UPDATEs closed in total
dolt_sql() {
    _q=""
    for _a in "$@"; do _q="$_q $_a"; done
    _flat="${_q//$'\n'/ }"
    printf '%s\n' "$_flat" >> "$SQL_LOG"
    if [ -n "${FAIL_RE:-}" ] && [[ "$_flat" =~ $FAIL_RE ]]; then
        # vazio/falhou → 0: nenhuma falha é injetada (fresh() grava o contador antes de cada rodada; um cenário que
        # esperava a falha reprova nas próprias asserções)
        _n=$(cat "$FAIL_COUNT" 2>/dev/null || echo 0)
        if [ "$_n" -gt 0 ]; then
            echo $((_n - 1)) > "$FAIL_COUNT"
            echo "error on line 1 for query $_flat: context canceled" >&2
            return 1
        fi
    fi
    case "$_flat" in
        *"SHOW DATABASES"*)
            printf 'Database\nhq\n'
            ;;
        *"SHOW COLUMNS FROM"*)
            printf 'Field,Type,Null,Key,Default,Extra\nid,char(36),NO,PRI,,\nissue_id,varchar(255),NO,,,\ndepends_on_issue_id,varchar(255),YES,,,\ndepends_on_wisp_id,varchar(255),YES,,,\n'
            ;;
        *"UPDATE "*"nudge_wisp_expiry"*)
            _re='LIMIT ([0-9]+)\) nudge_wisp_candidates'
            if ! [[ "$_flat" =~ $_re ]]; then
                echo "double: a nudge-step UPDATE without its LIMIT: $_flat" >&2
                return 1
            fi
            _want="${BASH_REMATCH[1]}"
            # vazio/falhou → o estado do duplo não está legível: a instrução FALHA (stderr + return 1), nunca vira um zero quieto
            _left=$(cat "$NUDGE_STATE/expired") && _total=$(cat "$NUDGE_STATE/closed") \
                || { echo "double: cannot read its counters in $NUDGE_STATE" >&2; return 1; }
            _done=$_want
            if [ "$_left" -lt "$_done" ]; then _done=$_left; fi
            echo $((_left - _done)) > "$NUDGE_STATE/expired"
            echo $((_total + _done)) > "$NUDGE_STATE/closed"
            printf 'ROW_COUNT()\n%s\n' "$_done"
            ;;
        *"SELECT COUNT(*) /* nudge_wisp_expiry */"*)
            # the unreadable-expires_at diagnostic ends in `IS NULL`; the expired count ends in the grace interval
            _re='IS NULL *$'
            if [[ "$_flat" =~ $_re ]]; then _which=unreadable; else _which=expired; fi
            # vazio/falhou → o contador não está legível: a instrução FALHA (stderr + return 1), nunca um COUNT 0 quieto
            _cnt=$(cat "$NUDGE_STATE/$_which") || { echo "double: cannot read $NUDGE_STATE/$_which" >&2; return 1; }
            printf 'COUNT(*)\n%s\n' "$_cnt"
            ;;
        *"SELECT COUNT("*)
            printf 'COUNT(*)\n0\n'
            ;;
        *)
            :
            ;;
    esac
    return 0
}
has_wisps_table() { return 0; }
EOF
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
chmod +x "$T/bin/gc" "$T/bin/bd"

run_reaper() {  # run_reaper [ENV=val ...] ; sets OUT and RC
  local envs=("$@")
  : > "$SQL_LOG"
  # ${envs[@]+...}: macOS bash 3.2 treats an EMPTY array expansion as unbound under `set -u`.
  # /bin/bash, not `bash`: PATH may resolve to Homebrew bash 5.x, but launchd and the gate run the script under the
  # system bash 3.2 — the version whose quirks (empty arrays, [[ =~ ]]) bite. The orphan sweep and count are off: they
  # are not what this file is about, and the double does not model their tables.
  OUT="$( cd "$T" && env GC_CITY_PATH="$CITY" GC_CITY="$CITY" PATH="$SANDBOX_PATH" TMPDIR="$T/tmp" GC_REAPER_PURGE_RETRY_PAUSE_S=0 \
        GC_REAPER_ORPHAN_SWEEP=0 GC_REAPER_ORPHAN_COUNT=0 FAIL_COUNT="$T/failcount" NUDGE_STATE="$STATE" \
        ${envs[@]+"${envs[@]}"} /bin/bash "$SD/reaper.sh" 2>"$T/stderr.log" )"; RC=$?
}
# one summary field: everything after "<name>:" up to the next comma (so "3", "unknown", "off" come through)
fld() { printf '%s\n' "$OUT" | grep -o "$1:[^,]*" | head -1 | cut -d: -f2 | tr -d ' '; }
mail_count() { grep -c '^gc mail send' "$CALLS" || true; }
sqlcount() { grep -c -E "$1" "$SQL_LOG" || true; }
fresh() {  # fresh — clear per-scenario state: calls, mail dedupe, durable log, injected failures
  : > "$CALLS"; rm -f "$CITY/.gc/runtime/reaper-anomaly-mailed" "$SUMLOG" "$SUMLOG".[0-9]*; echo 0 > "$T/failcount"
}
seed() {  # seed <expired> [<unreadable>] — what the double reports to the nudge step; nothing closed yet
  echo "$1" > "$STATE/expired"; echo "${2:-0}" > "$STATE/unreadable"; echo 0 > "$STATE/closed"
}
closed_total() { cat "$STATE/closed"; }
expired_left() { cat "$STATE/expired"; }

completed() {  # completed <label> — rc=0 AND the summary was printed AND handed to the deacon (the run did not die half-way)
  if [ "$RC" -eq 0 ] && printf '%s\n' "$OUT" | grep -q '^reaper: reaper ' && grep -q '^gc session nudge deacon/ DOG_DONE: ' "$CALLS"; then
    ok "$1 the run completes (rc=0); its summary is printed and nudged"
  else
    nok "$1 the run did NOT complete with its summary" "rc=$RC out=[$(printf '%s' "$OUT" | cut -c1-100)] stderr=[$(tail -n 2 "$T/stderr.log" | tr '\n' '|' | cut -c1-200)]"
  fi
}
anomaly_mailed() {  # anomaly_mailed <label> <text that must be in the mail> — exactly one anomaly, mailed
  if [ "$(fld anomalies)" = "1" ] && [ "$(mail_count)" -ge 1 ] && grep -qF -- "$2" "$CALLS"; then
    ok "$1 exactly one anomaly, and the mail names it ($2)"
  else
    nok "$1 the malformed value did not raise exactly one MAILED anomaly (the silent default)" "anomalies=$(fld anomalies) mails=$(mail_count) want=[$2] mail=[$(grep -A2 '^gc mail send' "$CALLS" | head -3 | tr '\n' '|' | cut -c1-240)]"
  fi
}

# ── B0: the baseline ───────────────────────────────────────────────────────────
echo "B0: default env: 5 expired nudges closed in one batch, no anomaly, no mail (the validation never cries wolf)"
seed 5; fresh
run_reaper
completed "B0"
{ [ "$(closed_total)" = "5" ] && [ "$(fld expired_nudge_wisps)" = "5" ] && [ "$(sqlcount 'UPDATE .*nudge_wisp_expiry')" = "1" ]; } \
  && ok "B0 all 5 closed by one UPDATE; summary expired_nudge_wisps:5" || nok "B0 the step did not close the 5 (the double never drove it?)" "closed=$(closed_total) out=$(fld expired_nudge_wisps) updates=$(sqlcount 'UPDATE .*nudge_wisp_expiry')"
{ [ "$(fld anomalies)" = "0" ] && [ "$(mail_count)" = "0" ] && [ "$(fld nudge_wisps_unknown)" = "0" ] && [ "$(fld nudge_wisps_capped)" = "0" ]; } \
  && ok "B0 anomalies:0, no mail, unknown:0, capped:0" || nok "B0 default values raised something" "anomalies=$(fld anomalies) mails=$(mail_count) unknown=$(fld nudge_wisps_unknown) capped=$(fld nudge_wisps_capped)"
[ "$(sqlcount 'nudge_wisp_expiry')" -ge 3 ] && ok "B0 the step sent its 3 statements (2 counts + the UPDATE): the double drove the real step" || nok "B0 the nudge step sent fewer than 3 statements" "$(sqlcount 'nudge_wisp_expiry')"

# ── K1: a malformed numeric knob = default + ONE anomaly ──────────────────────
echo "K1: a malformed GRACE_S / BATCH / MAX_PER_RUN / BUDGET_S becomes its default AND one mailed anomaly (was: silent)"
knob_case() {  # knob_case <SUFFIX> <value> <text the mail must carry> <ERE the SQL must match | -> [<ENV=val> ...]
  local suffix="$1" val="$2" text="$3" sqlre="$4" label
  shift 4
  label="K1 $suffix='$val'"
  seed 5; fresh
  run_reaper "GC_REAPER_NUDGE_WISP_$suffix=$val" "$@"
  completed "$label"
  anomaly_mailed "$label" "$text"
  { [ "$(closed_total)" = "5" ] && [ "$(fld expired_nudge_wisps)" = "5" ]; } \
    && ok "$label the step still closed all 5 (the default is in force)" || nok "$label the step did not close the 5" "closed=$(closed_total) out=$(fld expired_nudge_wisps)"
  if [ "$sqlre" != "-" ]; then
    [ "$(sqlcount "$sqlre")" -ge 1 ] && ok "$label the SQL carries the DEFAULT ($sqlre)" || nok "$label the default is not what the SQL used" "wanted /$sqlre/ in: $(grep 'nudge_wisp_expiry' "$SQL_LOG" | head -1 | cut -c1-200)"
  fi
}
knob_case GRACE_S 1h      "NUDGE_WISP_GRACE_S='1h'"                        'INTERVAL 3600 SECOND'
knob_case GRACE_S -5      "NUDGE_WISP_GRACE_S='-5'"                        'INTERVAL 3600 SECOND'
knob_case BATCH 2d        "NUDGE_WISP_BATCH='2d'"                          'LIMIT 200\) nudge_wisp_candidates'
knob_case BATCH 0         "NUDGE_WISP_BATCH=0 is below the minimum 1"      'LIMIT 200\) nudge_wisp_candidates'
knob_case MAX_PER_RUN all "NUDGE_WISP_MAX_PER_RUN='all'"                   'LIMIT 1000\) nudge_wisp_candidates' GC_REAPER_NUDGE_WISP_BATCH=5000
knob_case MAX_PER_RUN 0   "NUDGE_WISP_MAX_PER_RUN=0 is below the minimum 1" 'LIMIT 1000\) nudge_wisp_candidates' GC_REAPER_NUDGE_WISP_BATCH=5000
knob_case BUDGET_S 1m     "NUDGE_WISP_BUDGET_S='1m'"                       -
knob_case BUDGET_S 0      "NUDGE_WISP_BUDGET_S=0 is below the minimum 1"   -

# ── K2: the minimum is valid ───────────────────────────────────────────────────
echo "K2: GRACE_S=0 is VALID (its minimum): no anomaly, and the SQL says 0 seconds"
seed 5; fresh
run_reaper GC_REAPER_NUDGE_WISP_GRACE_S=0
completed "K2"
{ [ "$(fld anomalies)" = "0" ] && [ "$(mail_count)" = "0" ] && [ "$(closed_total)" = "5" ] && [ "$(sqlcount 'INTERVAL 0 SECOND')" -ge 1 ]; } \
  && ok "K2 GRACE_S=0 accepted as given (anomalies:0, INTERVAL 0 SECOND, all 5 closed)" || nok "K2 a valid minimum was rejected or ignored" "anomalies=$(fld anomalies) mails=$(mail_count) closed=$(closed_total)"

# ── K3: PAUSE_S malformed must not kill the run in the middle of the loop ──────
echo "K3: a malformed PAUSE_S does not abort the loop after its first batch (was: sleep failed under set -e, rc=1, no summary)"
for bad in abc -1 . 1.2.3; do
  seed 3; fresh
  run_reaper "GC_REAPER_NUDGE_WISP_PAUSE_S=$bad" GC_REAPER_NUDGE_WISP_BATCH=1
  completed "K3 PAUSE_S='$bad'"
  { [ "$(closed_total)" = "3" ] && [ "$(fld expired_nudge_wisps)" = "3" ] && [ "$(sqlcount 'UPDATE .*nudge_wisp_expiry')" = "3" ]; } \
    && ok "K3 PAUSE_S='$bad' all 3 batches ran and closed 3 (not just the first)" || nok "K3 PAUSE_S='$bad' the loop did not finish its batches" "closed=$(closed_total) out=$(fld expired_nudge_wisps) updates=$(sqlcount 'UPDATE .*nudge_wisp_expiry') rc=$RC"
  anomaly_mailed "K3 PAUSE_S='$bad'" "GC_REAPER_NUDGE_WISP_PAUSE_S='$bad'"
done

# ── K4: valid pauses are accepted ──────────────────────────────────────────────
echo "K4: PAUSE_S=0 and 0.05 are VALID: no anomaly"
for good in 0 0.05; do
  seed 3; fresh
  run_reaper "GC_REAPER_NUDGE_WISP_PAUSE_S=$good" GC_REAPER_NUDGE_WISP_BATCH=1
  completed "K4 PAUSE_S=$good"
  { [ "$(fld anomalies)" = "0" ] && [ "$(mail_count)" = "0" ] && [ "$(closed_total)" = "3" ]; } \
    && ok "K4 PAUSE_S=$good accepted (anomalies:0, 3 batches, 3 closed)" || nok "K4 PAUSE_S=$good was rejected or the loop broke" "anomalies=$(fld anomalies) mails=$(mail_count) closed=$(closed_total)"
done

# ── K5: the switch ─────────────────────────────────────────────────────────────
echo "K5: a malformed EXPIRY switch is not 'on' in silence (was: off/false/2 all meant on)"
for bad in off false 2; do
  seed 5; fresh
  run_reaper "GC_REAPER_NUDGE_WISP_EXPIRY=$bad"
  completed "K5 EXPIRY='$bad'"
  anomaly_mailed "K5 EXPIRY='$bad'" "GC_REAPER_NUDGE_WISP_EXPIRY='$bad'"
  { [ "$(closed_total)" = "5" ] && [ "$(fld expired_nudge_wisps)" = "5" ]; } \
    && ok "K5 EXPIRY='$bad' the default (on) took over: 5 closed" || nok "K5 EXPIRY='$bad' the step did not run on the default" "closed=$(closed_total) out=$(fld expired_nudge_wisps)"
done
echo "K5: EXPIRY=0 switches the step off and says so — never a 0"
seed 5; fresh
run_reaper GC_REAPER_NUDGE_WISP_EXPIRY=0
completed "K5 EXPIRY=0"
{ [ "$(closed_total)" = "0" ] && [ "$(fld expired_nudge_wisps)" = "off" ] && [ "$(fld anomalies)" = "0" ] && [ "$(sqlcount 'nudge_wisp_expiry')" = "0" ]; } \
  && ok "K5 off: nothing closed, expired_nudge_wisps:off, anomalies:0, the step sent no statement" || nok "K5 EXPIRY=0" "closed=$(closed_total) out=$(fld expired_nudge_wisps) anomalies=$(fld anomalies) stmts=$(sqlcount 'nudge_wisp_expiry')"
seed 5; fresh
run_reaper GC_REAPER_NUDGE_WISP_EXPIRY=0 GC_REAPER_DRY_RUN=1
{ [ "$(fld expired_nudge_wisps)" = "off" ] && [ "$(fld would_expire_nudge_wisps)" = "off" ]; } \
  && ok "K5 dry run + off: would_expire_nudge_wisps:off too (not a 0 that reads as 'nothing to expire')" || nok "K5 dry run + off still prints a number for a step that is off" "expired=$(fld expired_nudge_wisps) would=$(fld would_expire_nudge_wisps)"
seed 5; fresh
run_reaper GC_REAPER_DRY_RUN=1
{ [ "$(fld would_expire_nudge_wisps)" = "5" ] && [ "$(closed_total)" = "0" ] && [ "$(sqlcount 'UPDATE .*nudge_wisp_expiry')" = "0" ]; } \
  && ok "K5 dry run with the step on still counts (would_expire_nudge_wisps:5) and closes nothing" || nok "K5 dry run broke" "would=$(fld would_expire_nudge_wisps) closed=$(closed_total)"

# ── K6: a CLOSE that fails after an earlier batch succeeded ────────────────────
echo "K6: 7 expired, batch 3, cap 5; the 2nd UPDATE (LIMIT 2) fails -> the 1st batch stays closed, the loop stops, unknown"
seed 7; fresh; echo 1 > "$T/failcount"
run_reaper GC_REAPER_NUDGE_WISP_BATCH=3 GC_REAPER_NUDGE_WISP_MAX_PER_RUN=5 FAIL_RE='UPDATE.*nudge_wisp_expiry.*LIMIT 2\)'
completed "K6"
{ [ "$(closed_total)" = "3" ] && [ "$(expired_left)" = "4" ] && [ "$(fld expired_nudge_wisps)" = "3" ]; } \
  && ok "K6 the first batch (3) stayed closed and is counted: expired_nudge_wisps:3, 4 left" || nok "K6 accounting of the batch that DID close" "closed=$(closed_total) left=$(expired_left) out=$(fld expired_nudge_wisps)"
[ "$(sqlcount 'UPDATE .*nudge_wisp_expiry')" = "2" ] && ok "K6 the loop stopped at the failure (2 UPDATEs sent, no 3rd)" || nok "K6 the loop went on after a failed close" "updates=$(sqlcount 'UPDATE .*nudge_wisp_expiry')"
{ [ "$(fld nudge_wisps_unknown)" = "1" ] && [ "$(fld nudge_wisps_capped)" = "0" ] && [ "$(mail_count)" -ge 1 ] && grep -q 'closing expired nudge wisps failed for hq' "$CALLS"; } \
  && ok "K6 nudge_wisps_unknown:1 (not capped:1), and the failure was mailed" || nok "K6 the failed close is not reported as unknown" "unknown=$(fld nudge_wisps_unknown) capped=$(fld nudge_wisps_capped) mails=$(mail_count)"

# ── K7: the EXPIRED count read fails ───────────────────────────────────────────
echo "K7: the expired-count read fails (the diagnostic before it answered) -> nothing closed, unknown, mailed"
seed 5; fresh; echo 99 > "$T/failcount"
run_reaper FAIL_RE='SELECT COUNT.*nudge_wisp_expiry.*DATE_SUB'
completed "K7"
{ [ "$(closed_total)" = "0" ] && [ "$(sqlcount 'UPDATE .*nudge_wisp_expiry')" = "0" ] && [ "$(fld expired_nudge_wisps)" = "0" ]; } \
  && ok "K7 nothing was closed on a failed read (the inert state)" || nok "K7 a failed read closed rows" "closed=$(closed_total) updates=$(sqlcount 'UPDATE .*nudge_wisp_expiry')"
[ "$(sqlcount 'IS NULL *$')" -ge 1 ] && ok "K7 the diagnostic read DID answer first: this is the second-read branch, not N5's" || nok "K7 the diagnostic was not sent" "$(grep -c nudge_wisp_expiry "$SQL_LOG") nudge statements"
{ [ "$(fld nudge_wisps_unknown)" = "1" ] && [ "$(mail_count)" -ge 1 ] && grep -q 'expired gc:nudge wisp count failed for hq' "$CALLS"; } \
  && ok "K7 nudge_wisps_unknown:1 and the failure was mailed (never a clean 0)" || nok "K7 the failed read is silent" "unknown=$(fld nudge_wisps_unknown) mails=$(mail_count)"

# ── K8: the loop's own accounting, without Dolt (N4 proves it against real Dolt) ───
echo "K8: 7 expired, batch 3, cap 5 per run -> 5 now (capped:1), the other 2 on the next run"
seed 7; fresh
run_reaper GC_REAPER_NUDGE_WISP_BATCH=3 GC_REAPER_NUDGE_WISP_MAX_PER_RUN=5
completed "K8 run 1"
{ [ "$(fld expired_nudge_wisps)" = "5" ] && [ "$(fld nudge_wisps_capped)" = "1" ] && [ "$(fld nudge_wisps_unknown)" = "0" ] && [ "$(closed_total)" = "5" ] && [ "$(expired_left)" = "2" ] && [ "$(sqlcount 'UPDATE .*nudge_wisp_expiry')" = "2" ] && [ "$(fld anomalies)" = "0" ]; } \
  && ok "K8 run 1: 5 closed in 2 batches (3+2), nudge_wisps_capped:1, 2 left, no anomaly" || nok "K8 run 1 accounting" "out=$(fld expired_nudge_wisps) capped=$(fld nudge_wisps_capped) closed=$(closed_total) left=$(expired_left) updates=$(sqlcount 'UPDATE .*nudge_wisp_expiry')"
fresh
run_reaper GC_REAPER_NUDGE_WISP_BATCH=3 GC_REAPER_NUDGE_WISP_MAX_PER_RUN=5
completed "K8 run 2"
{ [ "$(fld expired_nudge_wisps)" = "2" ] && [ "$(fld nudge_wisps_capped)" = "0" ] && [ "$(closed_total)" = "7" ] && [ "$(expired_left)" = "0" ]; } \
  && ok "K8 run 2: the remaining 2 closed, not capped" || nok "K8 run 2 accounting" "out=$(fld expired_nudge_wisps) capped=$(fld nudge_wisps_capped) closed=$(closed_total) left=$(expired_left)"

echo ""
echo "reaper-nudge-wisps-config selftest (ga-byzxcno.2): $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
